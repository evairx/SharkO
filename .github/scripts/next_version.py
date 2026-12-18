#!/usr/bin/env python3
import re
import subprocess
import sys

CHANNELS = ("canary", "rc", "production")
TAG_RE = re.compile(r"^v(\d+)\.(\d+)\.(\d+)(?:-(canary|rc)\.([1-9]\d*))?$")
SUBJECT_RE = re.compile(r"^(\w+)(\([^)]*\))?(!)?: \S")
BREAKING_RE = re.compile(r"^BREAKING[ -]CHANGE: ", re.M)
FIRST = (0, 1, 0)


def git(*args):
    return subprocess.run(["git", *args], check=True, capture_output=True, text=True).stdout


def parse(tag):
    m = TAG_RE.match(tag)
    if not m:
        return None
    core = tuple(int(x) for x in m.group(1, 2, 3))
    return core, m.group(4), int(m.group(5)) if m.group(5) else 0


def show(core, pre=None, n=0):
    text = ".".join(str(x) for x in core)
    return f"{text}-{pre}.{n}" if pre else text


def tags():
    out = git("tag", "--list", "v*")
    return [t for t in (parse(line.strip()) for line in out.splitlines()) if t]


def bump_of(rng):
    out = git("log", "--format=%s%n%b%x00", *rng)
    level = 0
    for entry in out.split("\x00"):
        entry = entry.strip()
        if not entry:
            continue
        subject = entry.splitlines()[0]
        m = SUBJECT_RE.match(subject)
        if m and (m.group(3) or BREAKING_RE.search(entry)):
            return 3
        if not m:
            continue
        kind = m.group(1)
        if kind == "feat":
            level = max(level, 2)
        elif kind in ("fix", "perf"):
            level = max(level, 1)
    return level


def bumped(core, level):
    major, minor, patch = core
    if level == 3:
        return (major + 1, 0, 0)
    if level == 2:
        return (major, minor + 1, 0)
    return (major, minor, patch + 1)


def target(rng, base, have_final):
    level = bump_of(rng)
    if not have_final and base is None:
        return (1, 0, 0) if level == 3 else FIRST
    return bumped(base, level)


def reachable(core, all_tags):
    for c, p, n in all_tags:
        if c == core and p == "rc":
            done = subprocess.run(["git", "merge-base", "--is-ancestor", f"v{show(c, p, n)}", "HEAD"])
            if done.returncode == 0:
                return True
    return False


def next_number(all_tags, core, pre):
    used = [n for c, p, n in all_tags if c == core and p == pre]
    return max(used, default=0) + 1


def main():
    if len(sys.argv) != 2 or sys.argv[1] not in CHANNELS:
        sys.exit("uso: next_version.py canary|rc|production")
    channel = sys.argv[1]
    all_tags = tags()
    finals = sorted(c for c, p, _ in all_tags if p is None)
    last_final = finals[-1] if finals else None
    since_final = [f"v{show(last_final)}..HEAD"] if last_final else ["HEAD"]

    if channel == "canary":
        open_rc = sorted(c for c, p, _ in all_tags if p == "rc" and (last_final is None or c > last_final))
        if open_rc:
            base = open_rc[-1]
            rc_tag = f"v{show(base, 'rc', next_number(all_tags, base, 'rc') - 1)}"
            core = bumped(base, bump_of([f"{rc_tag}..HEAD"]))
            print(f"rc abierta en {show(base)}: canary apunta a {show(core)}", file=sys.stderr)
        else:
            core = target(since_final, last_final, last_final is not None)
        version = show(core, "canary", next_number(all_tags, core, "canary"))
    elif channel == "rc":
        core = target(since_final, last_final, last_final is not None)
        version = show(core, "rc", next_number(all_tags, core, "rc"))
    else:
        cut = sorted(c for c, p, _ in all_tags if p == "rc" and (last_final is None or c > last_final) and reachable(c, all_tags))
        core = cut[-1] if cut else target(since_final, last_final, last_final is not None)
        version = show(core)
        if any(c == core and p is None for c, p, _ in all_tags):
            sys.exit(f"la versión {version} ya está publicada en production")

    print(f"Última versión de production: {show(last_final) if last_final else 'ninguna'}; "
          f"esta versión de {channel}: {version}", file=sys.stderr)
    print(version)


if __name__ == "__main__":
    main()
