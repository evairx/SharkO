# Git workflow for AI agents: branch, CI, developer test, main

The rules are in [`AGENTS.md`](../AGENTS.md) ("Git workflow (strict)"). This guide gives the exact
steps. Several agents work in parallel; follow every step so nobody's work collides with yours.

## 0. Before the first commit

```bash
git config user.name        # must print: evairx
git config user.email       # the developer's address already used in the history
```

Never add `Co-Authored-By` or any mention of an AI, an agent or an assistant to commit messages,
branch names, tags or release notes. Commit messages are in Spanish, one line, saying what changed
for the user. Look at `git log --oneline -20` and match it.

## 1. Start: a new branch from the latest main

```bash
git fetch origin main
git switch -c feat/slide-strip-left origin/main
```

- Prefixes: `feat/`, `fix/`, `perf/`, `docs/`, `ci/`, `refactor/`, then a short task name in
  English (`fix/doc-caret-jump`).
- Check the name is free: `git ls-remote --heads origin <branch>` must print nothing. An existing
  branch belongs to someone else.
- One task per branch. Branch names starting with `ci-smoke-` are reserved for one-off visual smoke
  runs and do not run the branch build.

## 2. Work and push

Commit small steps and push the branch whenever you want a build:

```bash
git push -u origin feat/slide-strip-left
```

Every push runs **Branch build** (`.github/workflows/branch-ci.yml`) on `windows-latest`:

1. `zig fmt --check src build.zig`
2. `zig build test`
3. `zig build test-ocean`
4. `zig build test-d3d11`
5. `zig build test-engine -Dlauncher=true`
6. release build (`ReleaseSmall`, no devtools)
7. dev launcher build named `app-html-branch`, uploaded as the artifact `build-<branch>-<sha7>`

A newer push to the same branch cancels the older run. Do not build or run tests on the developer's
PC; if you work in your own cloud sandbox you may compile there (Zig 0.14.1) for quick feedback, but
only CI counts.

## 3. Read the result

```bash
gh api "repos/evairx/app-mi-novia/actions/runs?branch=feat/slide-strip-left&per_page=1" \
  --jq '.workflow_runs[0] | [.id, .head_sha, .status, .conclusion, .html_url] | @tsv'
```

- `head_sha` must equal `git rev-parse HEAD`. A run for an older commit says nothing about yours.
- Failed? Read the log of the failed step:
  `gh api repos/evairx/app-mi-novia/actions/runs/<run_id>/jobs --jq '.jobs[0].id'`, then
  `gh api repos/evairx/app-mi-novia/actions/jobs/<job_id>/logs`. Fix, commit, push, repeat.

## 4. Hand the build to the developer

When the run is green, get the artifact:

```bash
gh api repos/evairx/app-mi-novia/actions/runs/<run_id>/artifacts \
  --jq '.artifacts[0] | [.id, .name] | @tsv'
```

The download link is `https://github.com/evairx/app-mi-novia/actions/runs/<run_id>/artifacts/<artifact_id>`
(the run's summary page shows the same link). Send it to the developer in Spanish with:

- what changed and what to try, in a few lines;
- that the zip holds `app-html-branch.exe` plus three files that must stay next to it;
- that this build does not update itself and keeps its data apart, in
  `%LOCALAPPDATA%\app-html-branch` (their dev install and its presentations are not touched).

Then wait. Do not merge until the developer says the build works.

## 5. Merge to main (after the developer's yes)

```bash
git fetch origin main
git rebase origin/main
```

- Conflicts: keep the other agents' changes and fit yours around them. Never resolve a conflict by
  deleting or reverting work you did not write. If you cannot fit both, stop and ask the developer.
- Push the rebased branch and wait for a green run on the new `HEAD`:

```bash
git push --force-with-lease origin feat/slide-strip-left
```

  In a single-branch clone the lease has no remote-tracking ref and fails with `stale info`: give
  the expected remote commit explicitly,
  `git push --force-with-lease=feat/slide-strip-left:$(git ls-remote origin refs/heads/feat/slide-strip-left | cut -f1) origin feat/slide-strip-left`.

- Fast-forward `main` to exactly that commit:

```bash
git push origin HEAD:main
```

  If it is rejected (`non-fast-forward`), someone merged first: repeat step 5 from the top. Never use
  `--force` on `main`, never merge a branch whose current `HEAD` is not green.
- If the rebase changed behavior the developer tested, send the new build link and wait for a new
  yes before pushing to `main`.

The push to `main` starts **Dev release** (`.github/workflows/dev-release.yml`): it publishes
`dev-<version>` and every installed dev copy updates to it. Tell the developer the version once the
release exists (`gh api repos/evairx/app-mi-novia/releases?per_page=1 --jq '.[0].tag_name'`).

## 6. Clean up

```bash
git push origin --delete feat/slide-strip-left
```

Delete only your own branch. Never delete other branches, tags or releases; old dev releases are
pruned by the release workflow.

## Working in parallel without collisions

- Keep branches short-lived: hours, not days. The longer a branch lives, the more it conflicts.
- Rebase on `origin/main` often while you work, not only at the end.
- Do not reformat or move files you are not otherwise changing; that creates conflicts for everyone.
- Shared interfaces (`src/launcher/abi.zig`, `src/engine/api.zig`, the deck model, public UI API)
  land first in their own small branch with compiling stubs; dependent work rebases on it.
- Contract and data changes need extra care: additive only, `data\decks.db` migrations never drop
  data, and old exes/cores must keep working (see `APP_ARCHITECTURE.md`).
- If you find another agent's half-done work on `main` that breaks the build, do not "fix" it by
  reverting: report it to the developer.
