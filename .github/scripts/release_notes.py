#!/usr/bin/env python3
import hashlib
import json
import os
import re
import subprocess
import sys

SHARED = ["engine.dll", "core.dll", "assets.pak"]
ARCH_NAMES = {"x64": "x64 (64 bits)", "arm64": "ARM64"}
KIND_NAMES = {"exe": "", "msi": "instalador", "AppImage": "AppImage", "dmg": "imagen de disco"}
PACKAGE = re.compile(r"^SharkO-.+-(windows|linux|macos)-(x64|arm64)\.(exe|msi|AppImage|dmg)$")
OS_NAMES = {"windows": "Windows", "linux": "Linux", "macos": "macOS"}
CHANNEL_TAGS = {
    "canary": re.compile(r"^v\d+\.\d+\.\d+-canary\.\d+$"),
    "rc": re.compile(r"^v\d+\.\d+\.\d+-rc\.\d+$"),
    "production": re.compile(r"^v\d+\.\d+\.\d+$"),
}


def run(*args):
    return subprocess.run(args, check=True, capture_output=True, text=True).stdout


def scope(name):
    if name in SHARED:
        return "Todos los exe"
    m = PACKAGE.match(name)
    if m:
        osname, arch, kind = m.groups()
        text = f"{OS_NAMES[osname]} {ARCH_NAMES[arch]}"
        return f"{text}, {KIND_NAMES[kind]}" if KIND_NAMES[kind] else text
    return ""


def order(name):
    return (0, name) if PACKAGE.match(name) else (1 + SHARED.index(name), name) if name in SHARED else (9, name)


def previous_tag(repo, channel, tag):
    releases = []
    page = 1
    while True:
        out = run("gh", "api", f"repos/{repo}/releases?per_page=100&page={page}")
        batch = json.loads(out)
        if not batch:
            break
        releases.extend(batch)
        page += 1
    mine = [r for r in releases
            if CHANNEL_TAGS[channel].match(r["tag_name"]) and r["tag_name"] != tag and not r["draft"]]
    mine.sort(key=lambda r: r["created_at"], reverse=True)
    for r in mine:
        try:
            run("git", "rev-parse", "--verify", "--quiet", r["tag_name"] + "^{commit}")
            return r["tag_name"]
        except subprocess.CalledProcessError:
            continue
    return None


def commits(since, sha):
    rng = f"{since}..{sha}" if since else f"-1 {sha}"
    out = run("git", "log", "--no-merges", "--pretty=format:%H%x1f%an%x1f%ad%x1f%s",
              "--date=short", *rng.split())
    rows = [line.split("\x1f") for line in out.splitlines() if line.strip()]
    rows = [r for r in rows if not r[3].startswith("chore(release): version.json")]
    if not rows:
        out = run("git", "log", "-1", "--pretty=format:%H%x1f%an%x1f%ad%x1f%s", "--date=short", sha)
        rows = [out.split("\x1f")]
    return rows


def size_text(n):
    return f"{n / 1024:,.0f} KB".replace(",", ".") if n < 1024 * 1024 else f"{n / 1024 / 1024:.2f} MB"


def main():
    if len(sys.argv) != 4:
        sys.exit("uso: release_notes.py <carpeta de archivos> <notas.md> <titulo.txt>")
    folder, notes_path, title_path = sys.argv[1:]
    version = os.environ["VERSION"]
    channel = os.environ["CHANNEL"]
    tag = os.environ["TAG"]
    zig = os.environ["ZIG_VERSION"]
    repo = os.environ["GITHUB_REPOSITORY"]
    sha = os.environ["GITHUB_SHA"]
    server = os.environ.get("GITHUB_SERVER_URL", "https://github.com")
    base = f"{server}/{repo}"

    title = version
    prev = previous_tag(repo, channel, tag)
    log = commits(prev, sha)

    lines = ["## Novedades", ""]
    lines += [f"- {subject}" for _, _, _, subject in log]
    lines += ["", "## Cambios", ""]
    for full, author, date, subject in log:
        lines.append(f"- [`{full[:7]}`]({base}/commit/{full}) {subject} ({author}, {date})")
    if prev:
        lines += ["", f"Comparación completa: [{prev}...{tag}]({base}/compare/{prev}...{tag})"]
    else:
        lines += ["", "Primera release de este canal: solo va el commit de esta versión."]

    lines += [
        "", "## Información", "",
        "| | |", "|---|---|",
        f"| Versión | `{version}` |",
        f"| Canal | {channel} |",
        f"| Tag | `{tag}` |",
        f"| Commit | [`{sha[:7]}`]({base}/commit/{sha}) |",
        f"| Lenguaje | `zig-{zig}` |",
        "", "## Archivos", "",
        "| Archivo | Para | Tamaño | SHA-256 |", "|---|---|---|---|",
    ]
    names = sorted(os.listdir(folder), key=order)
    for name in names:
        path = os.path.join(folder, name)
        with open(path, "rb") as f:
            digest = hashlib.sha256(f.read()).hexdigest()
        lines.append(f"| `{name}` | {scope(name)} | {size_text(os.path.getsize(path))} | `{digest}` |")
    lines += ["", "Basta con el exe de tu sistema: la primera vez baja engine, core y pak, "
              "y después se actualiza solo. core.dll, engine.dll y assets.pak son los mismos "
              "para todos los exe."]

    with open(notes_path, "w", encoding="utf-8") as f:
        f.write("\n".join(lines) + "\n")
    with open(title_path, "w", encoding="utf-8") as f:
        f.write(title)
    print(f"Título: {title}; release anterior de {channel}: {prev or 'ninguna'}; commits: {len(log)}")


if __name__ == "__main__":
    main()
