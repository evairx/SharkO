#!/usr/bin/env python3
import hashlib
import json
import os
import re
import sys
from datetime import datetime, timezone

HERE = os.path.dirname(os.path.abspath(__file__))
ABI = os.path.join(HERE, "..", "..", "src", "launcher", "abi.zig")
PRODUCT = "SharkO"
EXE_PLATFORM = "windows-x64"
SHARED = ["engine.dll", "core.dll", "assets.pak"]
CONTRACTS = {"exe_contract": "host_contract", "min_exe": "min_host_contract",
             "engine_contract": "engine_contract", "min_engine": "min_engine_contract"}
VERSION_RE = re.compile(r"^(\d+)\.(\d+)\.(\d+)(?:-(canary|rc)\.([1-9]\d*))?$")
CHANNEL_OF = {"canary": "canary", "rc": "rc", None: "production"}


def key(version):
    m = VERSION_RE.match(version or "")
    if not m:
        return None
    pre = {"canary": 0, "rc": 1, None: 2}[m.group(4)]
    return (int(m.group(1)), int(m.group(2)), int(m.group(3)), pre, int(m.group(5) or 0))


def contracts():
    with open(ABI, encoding="utf-8") as f:
        found = dict(re.findall(r"^pub const (\w+_contract): u16 = (\d+);", f.read(), re.M))
    missing = [v for v in CONTRACTS.values() if v not in found]
    if missing:
        sys.exit("no encuentro en abi.zig: " + ", ".join(missing))
    return {k: int(found[v]) for k, v in CONTRACTS.items()}


def exe_asset(version):
    return f"{PRODUCT}-{version}-{EXE_PLATFORM}.exe"


def assets_of(version):
    return [(exe_asset(version), "app.exe")] + [(name, name) for name in SHARED]


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""):
            h.update(block)
    return h.hexdigest()


def main():
    if len(sys.argv) == 3 and sys.argv[1] == "--exe":
        if not VERSION_RE.match(sys.argv[2]):
            sys.exit(f"versión no válida: {sys.argv[2]}")
        print(exe_asset(sys.argv[2]))
        return
    if len(sys.argv) != 3:
        sys.exit("uso: version_json.py <carpeta de archivos de la release> <version.json> | --exe <versión>")
    folder, out = sys.argv[1:]
    channel = os.environ["CHANNEL"]
    version = os.environ["VERSION"]
    tag = os.environ["TAG"]
    repo = os.environ["GITHUB_REPOSITORY"]
    commit = os.environ["GITHUB_SHA"]
    server = os.environ.get("GITHUB_SERVER_URL", "https://github.com")
    m = VERSION_RE.match(version)
    if not m or CHANNEL_OF[m.group(4)] != channel or tag != f"v{version}":
        sys.exit(f"la versión {version} (tag {tag}) no es del canal {channel}")

    if os.path.exists(out):
        with open(out, encoding="utf-8") as f:
            try:
                current = json.load(f)
            except ValueError:
                current = {}
        have = key(current.get("version")) if current.get("channel") == channel else None
        if have and have > key(version):
            print(f"version.json ya dice {current['version']}, más nueva que {version}: no lo piso")
            return

    assets = []
    for name, file in assets_of(version):
        path = os.path.join(folder, name)
        if not os.path.isfile(path):
            sys.exit(f"falta {name} en {folder}")
        assets.append({
            "name": name,
            "file": file,
            "size": os.path.getsize(path),
            "sha256": sha256(path),
            "url": f"{server}/{repo}/releases/download/{tag}/{name}",
        })

    doc = {
        "schema": 1,
        "channel": channel,
        "version": version,
        "tag": tag,
        "commit": commit,
        "published_at": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "contracts": contracts(),
        "assets": assets,
    }
    with open(out, "w", encoding="utf-8", newline="\n") as f:
        json.dump(doc, f, indent=2)
        f.write("\n")
    print(f"version.json de {channel}: {version}")
    for a in assets:
        print(f"  {a['name']}: {a['size']} bytes, sha256 {a['sha256']}")


if __name__ == "__main__":
    main()
