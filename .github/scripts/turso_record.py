#!/usr/bin/env python3
"""Records a release in the versions database (Turso), then reads it back.

Used by .github/workflows/dev-release.yml after each push to main. One transaction:
  - creates the tables if they are missing (turso_schema.sql, all IF NOT EXISTS);
  - adds the lookup rows it uses (environments, sources, statuses, platforms, the actor) if missing;
  - the version (its tag) and one artifact per released file (URL, sha256, size, platform);
  - the version's contracts (version_contracts), read from src/launcher/abi.zig;
  - a deployment of that version to the environment, with its git ref (commit, branch, CI run),
    an "active" status entry, a "superseded" entry for the deployment it replaces, and the
    environment's current deployment.
A rerun of the same CI run adds no second deployment. Nothing is printed of the URL or the token.
Each environment has its own versions: dev's 0.0.1 and prod's 0.0.1 are two rows, each with its
own artifacts.

`--next` instead prints the version the next build of DEPLOY_ENV gets, read from the database: one
more than the highest version deployed to that environment, 0.0.1 when it has none. Each
environment counts on its own. Minor and patch go 0 to 9 and then carry, so 0.0.9 is followed by
0.1.0, 0.9.9 by 1.0.0, and the major has no limit. A rerun of a CI run that already has a deployment
gets that deployment's version back.

`--reset` empties the database and creates the tables again from turso_schema.sql: it drops every
table of that schema (children first) and prints how many rows each had. It runs only with
RESET_CONFIRM="BORRAR TODO". Tables that are not part of the schema are listed and left alone.

Environment:
  TURSO_URL, TURSO_TOKEN   the database (libsql://... or https://...) and its token
  DEPLOY_ENV               environment code, default "dev"
  CI_RUN_ID                the GitHub Actions run (both modes)
  VERSION_TAG              e.g. 0.0.7 (the one --next printed)
  RELEASE_TAG              e.g. dev-0.0.7 (the GitHub release the files are attached to)
  R2_BUCKET                when set, the files are in that R2 bucket under versions/<env>/<version>/
                           (app.exe, core.dll, assets.pak, engine.dll) and each artifact's url
                           says so
  GITHUB_REPOSITORY, COMMIT_SHA, BRANCH, REASON
Arguments: the released files, `--next` or `--reset`. `--sqlite <db>` first uses a local SQLite file instead
(dry run).
"""
import re
import hashlib
import json
import os
import sqlite3
import sys
import urllib.error
import urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
ACTOR = "github-actions[bot]"
SOURCE = "github_actions"
PLATFORM = "windows"

LOOKUPS = [
    ("environments", "code", ["dev", "prod"]),
    ("sources", "code", ["human_admin", "ai", "github_actions"]),
    ("statuses", "code", ["active", "superseded"]),
    ("platforms", "code", ["windows", "linux", "macos"]),
    ("actors", "identifier", [ACTOR]),
]


class QueryError(Exception):
    pass


# The database's address and token in every form the script uses them. Anything printed through
# fail() has them replaced, because GitHub masks only the secret exactly as stored: the https://
# form of the URL or its bare host (which an error from Turso or the network can repeat) would
# show in the log.
SECRETS = []


def redact(text):
    for s in sorted(SECRETS, key=len, reverse=True):
        text = text.replace(s, "***")
    return text


def fail(msg):
    print(f"ERROR: {redact(str(msg))}", file=sys.stderr)
    sys.exit(1)


# --- Database access: Turso's HTTP API (Hrana over HTTP, /v2/pipeline) or a local SQLite file.

def to_arg(v):
    if v is None:
        return {"type": "null"}
    if isinstance(v, int):
        return {"type": "integer", "value": str(v)}
    return {"type": "text", "value": str(v)}


def from_value(v):
    t = v.get("type")
    if t == "null":
        return None
    if t == "integer":
        return int(v["value"])
    if t == "float":
        return float(v["value"])
    return v.get("value")


class Turso:
    def __init__(self, url, token):
        SECRETS.extend(v for v in (url, url.strip(), token, token.strip()) if v)
        url = url.strip().rstrip("/")
        SECRETS.append(url)
        host = url.split("://", 1)[-1].split("/", 1)[0]
        if host:
            SECRETS.append(host)
        if url.startswith("libsql://"):
            url = "https://" + url[len("libsql://"):]
        if not url.startswith("https://"):
            fail("TURSO_URL debe empezar con libsql:// o https://")
        self.endpoint = url + "/v2/pipeline"
        SECRETS.extend([url, self.endpoint])
        self.token = token.strip()

    def _post(self, requests):
        body = json.dumps({"requests": requests + [{"type": "close"}]}).encode()
        req = urllib.request.Request(self.endpoint, data=body, method="POST", headers={
            "Authorization": "Bearer " + self.token,
            "Content-Type": "application/json",
        })
        try:
            with urllib.request.urlopen(req, timeout=60) as resp:
                data = json.load(resp)
        except urllib.error.HTTPError as e:
            detail = e.read().decode(errors="replace")[:500]
            fail(f"Turso respondió HTTP {e.code}: {detail}")
        except urllib.error.URLError as e:
            fail(f"no pude conectar con Turso: {e.reason}")
        return data["results"]

    @staticmethod
    def _rows(result):
        cols = [c["name"] for c in result["cols"]]
        return [dict(zip(cols, (from_value(v) for v in row))) for row in result["rows"]]

    def query(self, sql, args=()):
        res = self._post([{"type": "execute", "stmt": {"sql": sql, "args": [to_arg(a) for a in args]}}])[0]
        if res["type"] != "ok":
            raise QueryError(res["error"].get("message"))
        return self._rows(res["response"]["result"])

    def transaction(self, stmts):
        """Runs `stmts` in one transaction: each step runs only if the one before it worked, and
        the whole batch rolls back on the first error."""
        steps = [{"stmt": {"sql": "BEGIN"}}]
        for i, (sql, args) in enumerate(stmts):
            steps.append({"stmt": {"sql": sql, "args": [to_arg(a) for a in args]},
                          "condition": {"type": "ok", "step": i}})
        n = len(steps)
        steps.append({"stmt": {"sql": "COMMIT"}, "condition": {"type": "ok", "step": n - 1}})
        steps.append({"stmt": {"sql": "ROLLBACK"},
                      "condition": {"type": "not", "cond": {"type": "ok", "step": n}}})
        res = self._post([{"type": "batch", "batch": {"steps": steps}}])[0]
        if res["type"] != "ok":
            fail(f"la transacción falló: {res['error'].get('message')}")
        batch = res["response"]["result"]
        for i, err in enumerate(batch["step_errors"]):
            if err is not None and i < n + 1:
                what = "BEGIN" if i == 0 else ("COMMIT" if i == n else stmts[i - 1][0].split("\n")[0][:80])
                fail(f"la transacción se deshizo; falló «{what}»: {err.get('message')}")
        if batch["step_results"][n] is None:
            fail("la transacción no llegó al COMMIT")


class Local:
    """Same interface on a local SQLite file, to try the statements without Turso."""

    def __init__(self, path):
        self.db = sqlite3.connect(path, isolation_level=None)
        self.db.row_factory = sqlite3.Row

    def query(self, sql, args=()):
        try:
            return [dict(r) for r in self.db.execute(sql, args).fetchall()]
        except sqlite3.Error as e:
            raise QueryError(str(e))

    def transaction(self, stmts):
        self.db.execute("BEGIN")
        try:
            for sql, args in stmts:
                self.db.execute(sql, args)
        except sqlite3.Error as e:
            self.db.execute("ROLLBACK")
            fail(f"la transacción se deshizo: {e}")
        self.db.execute("COMMIT")


# --- The record.

# The schema's tables, children before the tables they point to (the order --reset drops them in).
SCHEMA_TABLES = [
    "version_contracts", "environment_current_deployments", "deployment_status_logs", "deployment_git_refs", "deployments",
    "artifacts", "version_notes", "versions", "note_categories", "platforms", "statuses", "actors",
    "sources", "environments",
]


def schema_statements():
    with open(os.path.join(HERE, "turso_schema.sql"), encoding="utf-8") as f:
        text = f.read()
    lines = [l for l in text.splitlines() if not l.strip().startswith("--")]
    return [(s.strip(), ()) for s in "\n".join(lines).split(";") if s.strip()]


# Names of the released files in R2 (versions/<env>/<version>/<name>), by their name in the
# release (app-x86_64-windows.exe, core.dll, engine.dll, assets.pak; older releases named them
# app-html-dev.exe, .dll, .engine.dll, .pak). The release workflow uploads them under these names
# and the Worker "versiones" serves them. The first match wins, so engine.dll comes before core.dll.
R2_NAMES = [(".engine.dll", "engine.dll"), (".exe", "app.exe"), (".dll", "core.dll"), (".pak", "assets.pak")]


def r2_name(name):
    low = "." + name.lower()  # so "engine.dll" ends with ".engine.dll" too
    for end, r2 in R2_NAMES:
        if low.endswith(end):
            return r2
    return None


ABI = os.path.join(HERE, "..", "..", "src", "launcher", "abi.zig")


def contracts():
    """The contracts this commit's files were built with (src/launcher/abi.zig)."""
    with open(ABI, encoding="utf-8") as f:
        text = f.read()
    found = dict(re.findall(r"^pub const (\w+_contract): u16 = (\d+);", text, re.M))
    keys = {"exe_contract": "host_contract", "min_exe": "min_host_contract",
            "engine_contract": "engine_contract", "min_engine": "min_engine_contract"}
    missing = [v for v in keys.values() if v not in found]
    if missing:
        fail("no encuentro en abi.zig: " + ", ".join(missing))
    return {k: int(found[v]) for k, v in keys.items()}


def file_info(path, repo, release_tag, r2_base=None):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    name = os.path.basename(path)
    if r2_base:
        r2 = r2_name(name)
        if not r2:
            fail(f"{name} no es un .exe, .dll, .engine.dll ni .pak: no sé su nombre en R2")
        url = f"{r2_base}/{r2}"
    else:
        url = f"https://github.com/{repo}/releases/download/{release_tag}/{name}"
    return {
        "name": name,
        "url": url,
        "sha256": h.hexdigest(),
        "size": os.path.getsize(path),
    }


# --- Versions: major.minor.patch, minor and patch from 0 to 9.

VERSION_RE = re.compile(r"^(\d+)\.(\d+)\.(\d+)$")


def version_number(tag):
    """0.0.1 -> 1, 0.1.0 -> 10, 1.0.0 -> 100; None for a tag that is not major.minor.patch."""
    m = VERSION_RE.match(tag or "")
    if not m:
        return None
    major, minor, patch = (int(x) for x in m.groups())
    return major * 100 + minor * 10 + patch


def version_tag(n):
    return f"{n // 100}.{n // 10 % 10}.{n % 10}"


def run_version(db, run_id, deploy_env):
    """The version this CI run already deployed to the environment, if it did."""
    try:
        rows = db.query(
            "SELECT v.tag FROM deployment_git_refs g JOIN deployments d ON d.id = g.deployment_id "
            "JOIN versions v ON v.id = d.version_id JOIN environments e ON e.id = d.environment_id "
            "WHERE g.ci_run_id = ? AND e.code = ? ORDER BY d.id DESC LIMIT 1", (run_id, deploy_env))
    except QueryError:
        return None  # the tables don't exist yet
    return rows[0]["tag"] if rows else None


def deployed_tags(db, deploy_env):
    try:
        rows = db.query(
            "SELECT DISTINCT v.tag FROM deployments d JOIN versions v ON v.id = d.version_id "
            "JOIN environments e ON e.id = d.environment_id WHERE e.code = ? AND v.environment_id = e.id", (deploy_env,))
    except QueryError:
        return []
    return [r["tag"] for r in rows]


def next_version(db, run_id, deploy_env):
    again = run_version(db, run_id, deploy_env)
    if again:
        print(f"La corrida {run_id} ya desplegó {again} en {deploy_env}: la repito con esa versión.", file=sys.stderr)
        return again
    tags = deployed_tags(db, deploy_env)
    nums = [n for n in (version_number(t) for t in tags) if n is not None]
    if not nums:
        print(f"{deploy_env} no tiene versiones: empiezo en 0.0.1.", file=sys.stderr)
        return version_tag(1)
    last = max(nums)
    print(f"La última versión de {deploy_env} es {version_tag(last)}.", file=sys.stderr)
    return version_tag(last + 1)


def check_schema(db):
    """Fails when versions is still the old table without environment_id."""
    cols = [r["name"] for r in db.query("SELECT name FROM pragma_table_info('versions')")]
    if cols and "environment_id" not in cols:
        fail("la tabla versions es del esquema viejo (sin environment_id): vacía la base con --reset")


def table_names(db):
    rows = db.query(
        "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%' "
        "AND name NOT LIKE 'libsql_%' AND name NOT LIKE '_litestream%' ORDER BY name")
    return [r["name"] for r in rows]


def reset(db):
    if os.environ.get("RESET_CONFIRM") != "BORRAR TODO":
        fail('--reset borra toda la base: corre solo con RESET_CONFIRM="BORRAR TODO"')
    before = table_names(db)
    total = 0
    for t in before:
        n = db.query(f'SELECT COUNT(*) AS n FROM "{t}"')[0]["n"]
        total += n
        mark = "" if t in SCHEMA_TABLES else "  (no es del esquema: no la toco)"
        print(f"antes: {t}: {n} filas{mark}")
    stmts = [(f'DROP TABLE IF EXISTS "{t}"', ()) for t in SCHEMA_TABLES] + schema_statements()
    db.transaction(stmts)
    print(f"Borré {sum(1 for t in before if t in SCHEMA_TABLES)} tablas ({total} filas en total) y las creé de nuevo vacías.")
    after = table_names(db)
    for t in after:
        n = db.query(f'SELECT COUNT(*) AS n FROM "{t}"')[0]["n"]
        print(f"después: {t}: {n} filas")
        if t in SCHEMA_TABLES and n != 0:
            fail(f"{t} quedó con {n} filas")
    missing = [t for t in SCHEMA_TABLES if t not in after]
    if missing:
        fail("faltan tablas después de crearlas: " + ", ".join(missing))
    check_schema(db)
    print("OK: la base está vacía; el próximo push a main será 0.0.1.")


def open_db(sqlite_path):
    if sqlite_path:
        return Local(sqlite_path)
    env = os.environ
    if not env.get("TURSO_URL") or not env.get("TURSO_TOKEN"):
        fail("faltan los secrets URL y TOKEN del environment TURSO")
    return Turso(env["TURSO_URL"], env["TURSO_TOKEN"])


def main():
    args = sys.argv[1:]
    sqlite_path = None
    if len(args) >= 2 and args[0] == "--sqlite":
        sqlite_path, args = args[1], args[2:]
    if not args:
        fail("faltan los archivos del release")

    env = os.environ
    if args == ["--reset"]:
        reset(open_db(sqlite_path))
        return
    if args == ["--next"]:
        if not env.get("CI_RUN_ID"):
            fail("falta la variable CI_RUN_ID")
        print(next_version(open_db(sqlite_path), env["CI_RUN_ID"], env.get("DEPLOY_ENV", "dev")))
        return

    need = ["VERSION_TAG", "RELEASE_TAG", "GITHUB_REPOSITORY", "COMMIT_SHA", "BRANCH", "CI_RUN_ID", "REASON"]
    missing = [k for k in need if not env.get(k)]
    if missing:
        fail("faltan variables: " + ", ".join(missing))
    tag = env["VERSION_TAG"]
    if version_number(tag) is None or version_tag(version_number(tag)) != tag:
        fail(f"la versión {tag} no es major.minor.patch con minor y patch de 0 a 9")
    deploy_env = env.get("DEPLOY_ENV", "dev")
    commit, branch, run_id, reason = env["COMMIT_SHA"], env["BRANCH"], env["CI_RUN_ID"], env["REASON"]

    db = open_db(sqlite_path)
    check_schema(db)

    # A version goes to an environment once. Two runs never get the same one (the workflow runs one
    # at a time and each asks --next after the last was recorded), so this only stops a mistake.
    again = run_version(db, run_id, deploy_env)
    if again and again != tag:
        fail(f"la corrida {run_id} ya desplegó {again} en {deploy_env}, no {tag}")
    if not again and tag in deployed_tags(db, deploy_env):
        fail(f"{tag} ya está desplegada en {deploy_env} por otra corrida: pide la versión con --next")

    # With R2_BUCKET set, each artifact's url is where the release workflow put the file in R2
    # (r2://<bucket>/versions/<env>/<version>/<name>); otherwise its GitHub release download.
    r2_base = None
    if env.get("R2_BUCKET"):
        r2_base = f"r2://{env['R2_BUCKET']}/versions/{deploy_env}/{tag}"
    files = [file_info(p, env["GITHUB_REPOSITORY"], env["RELEASE_TAG"], r2_base) for p in args]
    for f in files:
        print(f"artefacto {f['name']}: {f['size']} bytes, sha256 {f['sha256']}")

    stmts = schema_statements()
    for table, col, values in LOOKUPS:
        for v in values:
            stmts.append((f"INSERT INTO {table} ({col}) SELECT ? WHERE NOT EXISTS (SELECT 1 FROM {table} WHERE {col} = ?)", (v, v)))
    stmts.append((
        "INSERT INTO versions (tag, environment_id) SELECT ?, e.id FROM environments e WHERE e.code = ? "
        "AND NOT EXISTS (SELECT 1 FROM versions v WHERE v.tag = ? AND v.environment_id = e.id)",
        (tag, deploy_env, tag)))
    for f in files:
        stmts.append((
            "INSERT INTO artifacts (version_id, platform_id, url, checksum_sha256, size_bytes) "
            "SELECT v.id, p.id, ?, ?, ? FROM versions v, environments e, platforms p "
            "WHERE v.tag = ? AND v.environment_id = e.id AND e.code = ? AND p.code = ? "
            "AND NOT EXISTS (SELECT 1 FROM artifacts x WHERE x.version_id = v.id AND x.platform_id = p.id AND x.checksum_sha256 = ?)",
            (f["url"], f["sha256"], f["size"], tag, deploy_env, PLATFORM, f["sha256"])))

    con = contracts()
    print("contratos: " + json.dumps(con))
    stmts.append((
        "INSERT INTO version_contracts (version_id, exe_contract, min_exe, engine_contract, min_engine) "
        "SELECT v.id, ?, ?, ?, ? FROM versions v, environments e WHERE v.tag = ? AND v.environment_id = e.id AND e.code = ? "
        "ON CONFLICT (version_id) DO UPDATE SET exe_contract = excluded.exe_contract, min_exe = excluded.min_exe, "
        "engine_contract = excluded.engine_contract, min_engine = excluded.min_engine",
        (con["exe_contract"], con["min_exe"], con["engine_contract"], con["min_engine"], tag, deploy_env)))

    # One deployment per CI run: a rerun of the same run only fills in what is missing above.
    if again:
        print(f"La corrida {run_id} ya tiene su despliegue de {tag} en {deploy_env}: no agrego otro.")
    else:
        new_dep = "(SELECT MAX(id) FROM deployments)"
        env_id = "(SELECT id FROM environments WHERE code = ?)"
        stmts += [
            ("INSERT INTO deployments (version_id, environment_id, source_id, actor_id, reason) "
             "SELECT v.id, e.id, s.id, a.id, ? FROM versions v, environments e, sources s, actors a "
             "WHERE v.tag = ? AND v.environment_id = e.id AND e.code = ? AND s.code = ? AND a.identifier = ?",
             (reason, tag, deploy_env, SOURCE, ACTOR)),
            (f"INSERT INTO deployment_git_refs (deployment_id, commit_sha, branch, ci_run_id) VALUES ({new_dep}, ?, ?, ?)",
             (commit, branch, run_id)),
            ("INSERT INTO deployment_status_logs (deployment_id, status_id, actor_id, reason) "
             "SELECT c.deployment_id, st.id, a.id, ? FROM environment_current_deployments c, statuses st, actors a "
             f"WHERE c.environment_id = {env_id} AND st.code = 'superseded' AND a.identifier = ?",
             (f"Reemplazado por {tag}", deploy_env, ACTOR)),
            ("INSERT INTO deployment_status_logs (deployment_id, status_id, actor_id, reason) "
             f"SELECT {new_dep}, st.id, a.id, ? FROM statuses st, actors a WHERE st.code = 'active' AND a.identifier = ?",
             (f"Publicado en {deploy_env} por GitHub Actions", ACTOR)),
            ("INSERT INTO environment_current_deployments (environment_id, deployment_id, updated_at) "
             f"VALUES ({env_id}, {new_dep}, CURRENT_TIMESTAMP) "
             "ON CONFLICT (environment_id) DO UPDATE SET deployment_id = excluded.deployment_id, updated_at = excluded.updated_at",
             (deploy_env,)),
        ]

    db.transaction(stmts)
    print(f"Escribí {len(stmts)} sentencias en una transacción.")

    # Read back what the database now says, and check it is this release.
    cur = db.query(
        "SELECT v.tag, d.id AS deployment, e.code AS env, s.code AS source, a.identifier AS actor, d.reason, "
        "d.deployed_at, g.commit_sha, g.branch, g.ci_run_id "
        "FROM environment_current_deployments c JOIN deployments d ON d.id = c.deployment_id "
        "JOIN versions v ON v.id = d.version_id JOIN environments e ON e.id = c.environment_id "
        "JOIN sources s ON s.id = d.source_id JOIN actors a ON a.id = d.actor_id "
        "LEFT JOIN deployment_git_refs g ON g.deployment_id = d.id WHERE e.code = ?", (deploy_env,))
    if not cur:
        fail(f"no hay despliegue actual en {deploy_env}")
    row = cur[0]
    print(f"Despliegue actual en {deploy_env}: " + json.dumps(row, ensure_ascii=False))
    arts = db.query(
        "SELECT a.url, a.checksum_sha256, a.size_bytes, p.code AS platform FROM artifacts a "
        "JOIN versions v ON v.id = a.version_id JOIN platforms p ON p.id = a.platform_id "
        "JOIN environments e ON e.id = v.environment_id WHERE v.tag = ? AND e.code = ? ORDER BY a.id", (tag, deploy_env))
    for a in arts:
        print("  artefacto: " + json.dumps(a, ensure_ascii=False))
    logs = db.query(
        "SELECT l.deployment_id, st.code AS status, l.reason, l.changed_at FROM deployment_status_logs l "
        "JOIN statuses st ON st.id = l.status_id ORDER BY l.id DESC LIMIT 3")
    for l in logs:
        print("  estado: " + json.dumps(l, ensure_ascii=False))

    got_con = db.query(
        "SELECT c.exe_contract, c.min_exe, c.engine_contract, c.min_engine FROM version_contracts c "
        "JOIN versions v ON v.id = c.version_id JOIN environments e ON e.id = v.environment_id "
        "WHERE v.tag = ? AND e.code = ?", (tag, deploy_env))
    print("  contratos guardados: " + json.dumps(got_con[0] if got_con else None))
    if not got_con or {k: int(got_con[0][k]) for k in con} != con:
        fail("los contratos guardados no son los de este commit")
    have = {(a["checksum_sha256"], a["size_bytes"]) for a in arts}
    for f in files:
        if (f["sha256"], f["size"]) not in have:
            fail(f"falta el artefacto {f['name']} en la base de datos")
    if again and row["tag"] != tag:
        # A rerun of an older run: its deployment is there, a newer one is current.
        print(f"OK: {tag} ya estaba desplegada en {deploy_env} por esta corrida; la actual es {row['tag']}.")
        return
    if row["tag"] != tag or row["commit_sha"] != commit:
        fail(f"el despliegue actual es {row['tag']} ({row['commit_sha']}), no {tag} ({commit})")
    print(f"OK: {tag} es el despliegue actual de {deploy_env}, con {len(files)} artefactos.")


if __name__ == "__main__":
    try:
        main()
    except QueryError as e:
        fail(f"consulta falló: {e}")
