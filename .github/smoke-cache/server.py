"""Stand-in for the Worker "versiones" in the cache smoke test (.github/smoke-cache.ps1).

Serves sets/<version>/{app.exe,core.dll,assets.pak,engine.dll} the way the Worker does: GET /
with the headers v, env, f; text/plain description with the version's contracts; 410 for older
versions. state.json (rewritten by the test) says which version is current, its contracts, which
files to cut off halfway once (an interrupted download), and whether to answer at all. Every
request is appended to requests.log.
"""
import hashlib, json, os, sys, threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

ROOT = os.path.dirname(os.path.abspath(sys.argv[1]))
STATE = sys.argv[1]
LOG = os.path.join(ROOT, "requests.log")
lock = threading.Lock()
NAMES = ["engine.dll", "core.dll", "assets.pak", "app.exe"]


def state():
    with open(STATE, encoding="utf-8") as f:
        return json.load(f)


def log(line):
    with lock:
        with open(LOG, "a", encoding="utf-8") as f:
            f.write(line + "\n")


class H(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def send(self, code, body, ctype="text/plain"):
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        st = state()
        v = (self.headers.get("v") or "latest").strip()
        f = (self.headers.get("f") or "").strip()
        log(f"v={v} f={f or '-'} env={self.headers.get('env')}")
        if st.get("down"):
            self.close_connection = True
            return
        cur = st["current"]
        d = os.path.join(ROOT, "sets", cur)
        if v != "latest" and v != cur:
            return self.send(410, b'{"error":"version_antigua"}', "application/json")
        if not f:
            lines = [f"version={cur}", "env=dev"]
            for n in NAMES:
                p = os.path.join(d, n)
                if os.path.exists(p):
                    data = open(p, "rb").read()
                    lines.append(f"{n}={len(data)} {hashlib.sha256(data).hexdigest()}")
            for k, val in st.get("contracts", {}).items():
                lines.append(f"{k}={val}")
            return self.send(200, ("\n".join(lines) + "\n").encode())
        p = os.path.join(d, f)
        if f not in NAMES or not os.path.exists(p):
            return self.send(404, b"{}", "application/json")
        data = open(p, "rb").read()
        if f in st.get("cut", []):
            # Cut off halfway, once.
            st["cut"].remove(f)
            with open(STATE, "w", encoding="utf-8") as out:
                json.dump(st, out)
            log(f"cut {f}")
            self.send_response(200)
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data[: len(data) // 2])
            self.wfile.flush()
            self.close_connection = True
            return
        self.send(200, data, "application/octet-stream")


ThreadingHTTPServer(("127.0.0.1", 8765), H).serve_forever()
