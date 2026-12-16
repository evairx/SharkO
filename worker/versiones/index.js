// Worker "versiones": serves the app's released files from the R2 bucket `storage`, folder
// `versions/<env>/<version>/`, and says which version is the latest. Turso (the versions database
// the release workflow writes) decides what "latest" is: the environment's current deployment.
//
// One endpoint, GET /, driven by headers:
//   v: latest | lastest | <x.y.z>   which version (default latest)
//   f: core.dll | assets.pak | app.exe | engine.dll   a file of that version to download (none =
//                                   describe it)
//   env: dev | prod                 environment (default dev). Each one counts its own versions.
//   Accept: text/plain              the description as key=value lines (what the exe reads);
//                                   JSON otherwise.
// The description also carries the version's contracts (src/launcher/abi.zig), which the engine
// uses to tell whether this exe and engine can run it: exe_contract, min_exe, engine_contract,
// min_engine. Older clients ignore lines they don't know.
// Only the latest version can be downloaded. Older versions answer 410 with the latest one's
// number: their files stay in R2 and their rows in Turso as history.
//
// Secrets: TURSO_URL (libsql:// or https://), TURSO_TOKEN (a read-only token is enough).
// Bindings: BUCKET (R2 bucket `storage`). Vars: ENVS (comma list of allowed environments).

// Each file by its name in R2 and, for artifacts recorded with their GitHub download, the end of
// that file's name in the release.
const FILES = {
  "core.dll": { release: /^(?!.*\.engine\.dll$).*\.dll$/, type: "application/octet-stream" },
  "assets.pak": { release: /\.pak$/, type: "application/octet-stream" },
  "app.exe": { release: /\.exe$/, type: "application/vnd.microsoft.portable-executable" },
  "engine.dll": { release: /\.engine\.dll$/, type: "application/octet-stream" },
};
const CONTRACTS = ["exe_contract", "min_exe", "engine_contract", "min_engine"];
const VERSION_RE = /^\d+\.\d+\.\d+$/;
const CACHE_MS = 15_000;

/** The latest version per environment, kept a few seconds so a burst of clients asks Turso once. */
const cache = new Map();

export default {
  async fetch(request, env) {
    try {
      return await handle(request, env);
    } catch (err) {
      console.error("versiones:", err && err.stack ? err.stack : String(err));
      return json({ error: "error_interno", mensaje: "No pude leer las versiones. Intenta de nuevo." }, 503);
    }
  },
};

async function handle(request, env) {
  const url = new URL(request.url);
  if (request.method !== "GET" && request.method !== "HEAD") {
    return json({ error: "metodo", mensaje: "Solo GET." }, 405, { Allow: "GET, HEAD" });
  }
  if (url.pathname !== "/") return json({ error: "ruta", mensaje: "Usa GET / con los headers v, f y env." }, 404);

  const h = request.headers;
  const deployEnv = (h.get("env") || "dev").trim().toLowerCase();
  const allowed = (env.ENVS || "dev").split(",").map((s) => s.trim()).filter(Boolean);
  if (!allowed.includes(deployEnv)) {
    return json({ error: "env", mensaje: `El entorno «${deployEnv}» no existe. Usa: ${allowed.join(", ")}.` }, 400);
  }
  let asked = (h.get("v") || "latest").trim().toLowerCase();
  if (asked === "lastest") asked = "latest";
  if (asked !== "latest" && !VERSION_RE.test(asked)) {
    return json({ error: "version", mensaje: "El header v va como latest o x.y.z." }, 400);
  }
  const file = (h.get("f") || "").trim().toLowerCase();
  if (file && !FILES[file]) {
    return json({ error: "archivo", mensaje: `El header f va como ${Object.keys(FILES).join(", ")}.` }, 400);
  }

  const latest = await latestVersion(env, deployEnv);
  if (!latest) {
    return json({ error: "sin_versiones", mensaje: `${deployEnv} todavía no tiene versiones publicadas.`, env: deployEnv }, 404);
  }
  if (asked !== "latest" && asked !== latest.version) {
    return json({
      error: "version_antigua",
      mensaje: `La versión ${asked} ya no se descarga; la última de ${deployEnv} es ${latest.version}.`,
      env: deployEnv,
      ultima: latest.version,
    }, 410);
  }

  if (!file) return describe(request, latest);

  const art = latest.files[file];
  if (!art) return json({ error: "archivo", mensaje: `La versión ${latest.version} no tiene ${file}.` }, 404);
  const key = `versions/${deployEnv}/${latest.version}/${file}`;
  const obj = request.method === "HEAD" ? await env.BUCKET.head(key) : await env.BUCKET.get(key);
  if (!obj) return json({ error: "no_en_r2", mensaje: `${file} de ${latest.version} no está en el almacenamiento.` }, 404);
  const headers = new Headers({
    "Content-Type": FILES[file].type,
    "Content-Length": String(obj.size),
    "Content-Disposition": `attachment; filename="${file}"`,
    "Cache-Control": "no-store",
    ETag: obj.httpEtag,
    "X-Version": latest.version,
    "X-Env": deployEnv,
    "X-Sha256": art.sha256,
  });
  return new Response(request.method === "HEAD" ? null : obj.body, { status: 200, headers });
}

function describe(request, latest) {
  const accept = request.headers.get("accept") || "";
  if (accept.includes("text/plain")) {
    const lines = [`version=${latest.version}`, `env=${latest.env}`];
    for (const [name, a] of Object.entries(latest.files)) lines.push(`${name}=${a.size} ${a.sha256}`);
    for (const k of CONTRACTS) if (latest.contracts[k] != null) lines.push(`${k}=${latest.contracts[k]}`);
    return new Response(lines.join("\n") + "\n", {
      headers: { "Content-Type": "text/plain; charset=utf-8", "Cache-Control": "no-store" },
    });
  }
  return json({
    version: latest.version,
    env: latest.env,
    publicada: latest.deployedAt,
    archivos: Object.fromEntries(Object.entries(latest.files).map(([n, a]) => [n, { bytes: a.size, sha256: a.sha256 }])),
    contratos: latest.contracts,
  });
}

/** The environment's current deployment and its files, from Turso. Null when it has none. */
async function latestVersion(env, deployEnv) {
  const hit = cache.get(deployEnv);
  if (hit && Date.now() - hit.at < CACHE_MS) return hit.value;
  const rows = await turso(env,
    "SELECT v.id AS version_id, v.tag, d.deployed_at, a.id, a.url, a.checksum_sha256, a.size_bytes " +
    "FROM environment_current_deployments c " +
    "JOIN environments e ON e.id = c.environment_id " +
    "JOIN deployments d ON d.id = c.deployment_id " +
    "JOIN versions v ON v.id = d.version_id " +
    "LEFT JOIN artifacts a ON a.version_id = v.id " +
    "WHERE e.code = ? ORDER BY a.id", [deployEnv]);
  let value = null;
  if (rows.length) {
    value = { version: rows[0].tag, env: deployEnv, deployedAt: rows[0].deployed_at, files: {}, contracts: {} };
    for (const r of rows) {
      if (!r.url) continue;
      const url = String(r.url).split("?")[0].toLowerCase();
      const base = url.slice(url.lastIndexOf("/") + 1);
      // In R2 the file has its own name; a GitHub download ends like the release's file.
      // A rerun can add a newer artifact of the same kind: the later row wins.
      const name = FILES[base] && url.startsWith("r2://") ? base
        : Object.keys(FILES).find((n) => FILES[n].release.test(base));
      if (name) value.files[name] = { sha256: r.checksum_sha256, size: Number(r.size_bytes) };
    }
    value.contracts = await versionContracts(env, rows[0].version_id);
  }
  cache.set(deployEnv, { at: Date.now(), value });
  return value;
}

/** The version's contracts, from version_contracts. Empty for versions recorded before it existed. */
async function versionContracts(env, versionId) {
  let rows;
  try {
    rows = await turso(env, "SELECT exe_contract, min_exe, engine_contract, min_engine FROM version_contracts WHERE version_id = ?", [versionId]);
  } catch (err) {
    // The table comes with the first release that records it.
    if (String(err && err.message).includes("no such table")) return {};
    throw err;
  }
  if (!rows.length) return {};
  return Object.fromEntries(CONTRACTS.map((k) => [k, rows[0][k] == null ? null : Number(rows[0][k])]));
}

/** One read query on Turso's HTTP API (Hrana over HTTP, /v2/pipeline). */
async function turso(env, sql, args) {
  if (!env.TURSO_URL || !env.TURSO_TOKEN) throw new Error("faltan los secrets TURSO_URL y TURSO_TOKEN");
  let base = env.TURSO_URL.trim().replace(/\/+$/, "");
  if (base.startsWith("libsql://")) base = "https://" + base.slice("libsql://".length);
  const res = await fetch(base + "/v2/pipeline", {
    method: "POST",
    headers: { Authorization: "Bearer " + env.TURSO_TOKEN.trim(), "Content-Type": "application/json" },
    body: JSON.stringify({
      requests: [
        { type: "execute", stmt: { sql, args: args.map((a) => ({ type: "text", value: String(a) })) } },
        { type: "close" },
      ],
    }),
  });
  if (!res.ok) throw new Error(`Turso HTTP ${res.status}`);
  const data = await res.json();
  const r = data.results[0];
  if (r.type !== "ok") throw new Error("Turso: " + (r.error && r.error.message));
  const result = r.response.result;
  const cols = result.cols.map((c) => c.name);
  return result.rows.map((row) => Object.fromEntries(row.map((v, i) => [cols[i], v.type === "null" ? null : v.value])));
}

function json(body, status = 200, extra = {}) {
  return new Response(JSON.stringify(body, null, 2) + "\n", {
    status,
    headers: { "Content-Type": "application/json; charset=utf-8", "Cache-Control": "no-store", ...extra },
  });
}
