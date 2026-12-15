#!/usr/bin/env python3
"""Records a release in the versions database (Turso), then reads it back.

Used by .github/workflows/windows-dev-release.yml after each push to main. One transaction:
  - creates the tables if they are missing (turso_schema.sql, all IF NOT EXISTS);
  - adds the lookup rows it uses (environments, sources, statuses, platforms, the actor) if missing;
  - the version (its tag) and one artifact per released file (URL, sha256, size, platform);
  - a deployment of that version to the environment, with its git ref (commit, branch, CI run),
    an "active" status entry, a "superseded" entry for the deployment it replaces, and the
    environment's current deployment.
A rerun of the same CI run adds no second deployment. Nothing is printed of the URL or the token.

Environment:
  TURSO_URL, TURSO_TOKEN   the database (libsql://... or https://...) and its token
  VERSION_TAG              e.g. 1.0.42
  RELEASE_TAG              e.g. dev-42 (the GitHub release the files are attached to)
  GITHUB_REPOSITORY, COMMIT_SHA, BRANCH, CI_RUN_ID, REASON
  DEPLOY_ENV               environment code, default "dev"
Arguments: the released files. `--sqlite <db>` writes to a local SQLite file instead (dry run).
"""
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


def fail(msg):
    print(f"ERROR: {msg}", file=sys.stderr)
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
        url = url.strip().rstrip("/")
        if url.startswith("libsql://"):
            url = "https://" + url[len("libsql://"):]
        if not url.startswith("https://"):
            fail("TURSO_URL debe empezar con libsql:// o https://")
        self.endpoint = url + "/v2/pipeline"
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

def schema_statements():
    with open(os.path.join(HERE, "turso_schema.sql"), encoding="utf-8") as f:
        text = f.read()
    lines = [l for l in text.splitlines() if not l.strip().startswith("--")]
    return [(s.strip(), ()) for s in "\n".join(lines).split(";") if s.strip()]


def file_info(path, repo, release_tag):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    name = os.path.basename(path)
    return {
        "name": name,
        "url": f"https://github.com/{repo}/releases/download/{release_tag}/{name}",
        "sha256": h.hexdigest(),
        "size": os.path.getsize(path),
    }


def main():
    args = sys.argv[1:]
    sqlite_path = None
    if len(args) >= 2 and args[0] == "--sqlite":
        sqlite_path, args = args[1], args[2:]
    if not args:
        fail("faltan los archivos del release")

    env = os.environ
    need = ["VERSION_TAG", "RELEASE_TAG", "GITHUB_REPOSITORY", "COMMIT_SHA", "BRANCH", "CI_RUN_ID", "REASON"]
    missing = [k for k in need if not env.get(k)]
    if missing:
        fail("faltan variables: " + ", ".join(missing))
    tag = env["VERSION_TAG"]
    deploy_env = env.get("DEPLOY_ENV", "dev")
    commit, branch, run_id, reason = env["COMMIT_SHA"], env["BRANCH"], env["CI_RUN_ID"], env["REASON"]

    if sqlite_path:
        db = Local(sqlite_path)
    else:
        if not env.get("TURSO_URL") or not env.get("TURSO_TOKEN"):
            fail("faltan los secrets URL y TOKEN del environment TURSO")
        db = Turso(env["TURSO_URL"], env["TURSO_TOKEN"])

    files = [file_info(p, env["GITHUB_REPOSITORY"], env["RELEASE_TAG"]) for p in args]
    for f in files:
        print(f"artefacto {f['name']}: {f['size']} bytes, sha256 {f['sha256']}")

    stmts = schema_statements()
    for table, col, values in LOOKUPS:
        for v in values:
            stmts.append((f"INSERT INTO {table} ({col}) SELECT ? WHERE NOT EXISTS (SELECT 1 FROM {table} WHERE {col} = ?)", (v, v)))
    stmts.append(("INSERT INTO versions (tag) SELECT ? WHERE NOT EXISTS (SELECT 1 FROM versions WHERE tag = ?)", (tag, tag)))
    for f in files:
        stmts.append((
            "INSERT INTO artifacts (version_id, platform_id, url, checksum_sha256, size_bytes) "
            "SELECT v.id, p.id, ?, ?, ? FROM versions v, platforms p WHERE v.tag = ? AND p.code = ? "
            "AND NOT EXISTS (SELECT 1 FROM artifacts x WHERE x.version_id = v.id AND x.platform_id = p.id AND x.checksum_sha256 = ?)",
            (f["url"], f["sha256"], f["size"], tag, PLATFORM, f["sha256"])))

    # One deployment per CI run: a rerun of the same run only fills in what is missing above.
    try:
        already = db.query(
            "SELECT g.deployment_id FROM deployment_git_refs g JOIN deployments d ON d.id = g.deployment_id "
            "JOIN environments e ON e.id = d.environment_id WHERE g.ci_run_id = ? AND e.code = ?",
            (run_id, deploy_env))
    except QueryError:
        already = []  # the tables don't exist yet

    if already:
        print(f"La corrida {run_id} ya tiene el despliegue {already[0]['deployment_id']} en {deploy_env}: no agrego otro.")
    else:
        new_dep = "(SELECT MAX(id) FROM deployments)"
        env_id = "(SELECT id FROM environments WHERE code = ?)"
        stmts += [
            ("INSERT INTO deployments (version_id, environment_id, source_id, actor_id, reason) "
             "SELECT v.id, e.id, s.id, a.id, ? FROM versions v, environments e, sources s, actors a "
             "WHERE v.tag = ? AND e.code = ? AND s.code = ? AND a.identifier = ?",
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
        "JOIN versions v ON v.id = a.version_id JOIN platforms p ON p.id = a.platform_id WHERE v.tag = ? ORDER BY a.id", (tag,))
    for a in arts:
        print("  artefacto: " + json.dumps(a, ensure_ascii=False))
    logs = db.query(
        "SELECT l.deployment_id, st.code AS status, l.reason, l.changed_at FROM deployment_status_logs l "
        "JOIN statuses st ON st.id = l.status_id ORDER BY l.id DESC LIMIT 3")
    for l in logs:
        print("  estado: " + json.dumps(l, ensure_ascii=False))

    if row["tag"] != tag or row["commit_sha"] != commit:
        fail(f"el despliegue actual es {row['tag']} ({row['commit_sha']}), no {tag} ({commit})")
    have = {(a["checksum_sha256"], a["size_bytes"]) for a in arts}
    for f in files:
        if (f["sha256"], f["size"]) not in have:
            fail(f"falta el artefacto {f['name']} en la base de datos")
    print(f"OK: {tag} es el despliegue actual de {deploy_env}, con {len(files)} artefactos.")


if __name__ == "__main__":
    try:
        main()
    except QueryError as e:
        fail(f"consulta falló: {e}")
