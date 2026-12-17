#!/usr/bin/env python3
"""Writes the title and the Markdown notes of a GitHub release.

Used by .github/workflows/dev-release.yml before it publishes a release.
  - Title: the version alone for prod ("0.1.8"), with "-dev" after it for dev ("0.1.8-dev").
    The channel goes only in the title and the notes, never in the released files' names.
  - Notes: "Novedades" (the commits since the previous release of the same channel, one line
    each), "Cambios" (the same commits with their hash, author and date, and the comparison with
    that release), "Información" (version, channel, tag, commit, language with its version) and
    "Archivos" (each released file, what it is for, its size and SHA-256).
The previous release of the channel is the newest published release whose tag starts with
"<channel>-" and isn't this one. When there is none (or its tag isn't in this clone), only this
commit is listed.

Environment:
  VERSION        e.g. 0.1.8
  CHANNEL        dev or prod
  TAG            this release's tag, e.g. dev-0.1.8
  ZIG_VERSION    e.g. 0.14.1 (shown as zig-0.14.1)
  GITHUB_REPOSITORY, GITHUB_SHA, GITHUB_SERVER_URL
Arguments: the folder with the released files, the file to write the notes to, and the file to
write the title to.
"""
import hashlib
import json
import os
import subprocess
import sys

# Who each released file is for. The exe is the only file built per OS and CPU
# (app-<arch>-<os>.exe); core, engine and pak are the same for every exe. The table lists the
# files in this order: exe first, then engine, core and pak.
SHARED = ["engine.dll", "core.dll", "assets.pak"]
ARCH_NAMES = {"x86_64": "x86_64 (64 bits)", "aarch64": "ARM64"}
OS_NAMES = {"windows": "Windows", "linux": "Linux", "macos": "macOS"}


def run(*args):
    return subprocess.run(args, check=True, capture_output=True, text=True).stdout


def scope(name):
    if name in SHARED:
        return "Todos los exe"
    if name.startswith("app-") and name.endswith(".exe"):
        parts = name[len("app-"):-len(".exe")].rsplit("-", 1)
        if len(parts) == 2:
            arch, osname = parts
            return f"{OS_NAMES.get(osname, osname)} {ARCH_NAMES.get(arch, arch)}"
    return ""


def order(name):
    return (0, name) if name.endswith(".exe") else (1 + SHARED.index(name), name) if name in SHARED else (9, name)


def previous_tag(repo, channel, tag):
    """The newest published release of the channel that isn't this one, by creation date."""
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
            if r["tag_name"].startswith(channel + "-") and r["tag_name"] != tag and not r["draft"]]
    mine.sort(key=lambda r: r["created_at"], reverse=True)
    for r in mine:
        try:
            run("git", "rev-parse", "--verify", "--quiet", r["tag_name"] + "^{commit}")
            return r["tag_name"]
        except subprocess.CalledProcessError:
            continue  # tag not in this clone: try an older one
    return None


def commits(since, sha):
    rng = f"{since}..{sha}" if since else f"-1 {sha}"
    out = run("git", "log", "--no-merges", "--pretty=format:%H%x1f%an%x1f%ad%x1f%s",
              "--date=short", *rng.split())
    rows = [line.split("\x1f") for line in out.splitlines() if line.strip()]
    if not rows:  # rerun on the same commit as the previous release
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
    channel = os.environ.get("CHANNEL", "dev")
    tag = os.environ["TAG"]
    zig = os.environ["ZIG_VERSION"]
    repo = os.environ["GITHUB_REPOSITORY"]
    sha = os.environ["GITHUB_SHA"]
    server = os.environ.get("GITHUB_SERVER_URL", "https://github.com")
    base = f"{server}/{repo}"

    title = version if channel == "prod" else f"{version}-{channel}"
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
