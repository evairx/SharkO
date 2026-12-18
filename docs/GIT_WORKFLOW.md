# Git workflow for AI agents: branches, pull requests and automatic versions

The rules are in [`AGENTS.md`](../AGENTS.md) ("Branches, versions and releases"). This guide gives
the exact steps. Several agents work in parallel; follow every step so nobody's work collides with
yours.

> **Status: target flow.** It is active as soon as `canary` exists on GitHub:
>
> ```bash
> git ls-remote --heads origin canary    # prints a line once the switch is done
> ```
>
> If it prints nothing, the switch has not happened yet: follow "Until the switch" at the end.

## Branch model

```
 task branches                 long-lived branches              releases
 feat/slide-strip-left -+
 fix/doc-caret-jump  ---+-PR (squash)-> canary ---------------> 0.2.0-canary.1, canary.2 ...
 perf/raster-span ------+                 |  ^
                                          |  +-- rc merged back after every rc release
                          PR (merge commit, developer)
                                          v
 fix/export-crash ------PR (squash)-----> rc ------------------> 0.2.0-rc.1, rc.2 ...
                                          |
                          PR (merge commit, developer)
                                          v
                                      production --------------> 0.2.0
```

- `canary` is the default branch. `rc` and `production` only move by pull request.
- There is no `main` and no other long-lived branch. The only prerelease names are `canary` and
  `rc`.

## How the version is computed

Nobody writes a version. On every release the workflow:

1. Finds the base: the last production tag (`vX.Y.Z`), or, on `canary`, the version waiting on `rc`
   if it is newer. With no production release yet, the target is `0.1.0`.
2. Reads the commit subjects on the branch since that base. Task pull requests are squash-merged,
   so each subject is a pull request title.
3. Applies the highest bump:

   | Subject                                                     | Bump                                      |
   | ----------------------------------------------------------- | ----------------------------------------- |
   | `type!:` or a `BREAKING CHANGE:` footer                     | minor while MAJOR is 0, major from 1.0.0  |
   | `feat`                                                      | minor                                     |
   | `fix`, `perf`                                               | patch                                     |
   | `refactor`, `docs`, `test`, `ci`, `build`, `chore`, `style` | none (next patch if nothing else bumps)   |

4. Adds the prerelease part: `-canary.N` on `canary`, `-rc.N` on `rc`, nothing on `production`.
   `N` starts at 1 for each target and grows by one per release of that target.

Examples, starting from production `0.1.4`:

| Merged into `canary`, in order                  | Release           |
| ----------------------------------------------- | ----------------- |
| `fix(slides): el contador ya no se superpone`   | `0.1.5-canary.1`  |
| `perf(raster): menos memoria al exportar`       | `0.1.5-canary.2`  |
| `feat(board): exportar la selección a PNG`      | `0.2.0-canary.1`  |
| `docs: explicar el flujo de ramas`              | nothing published |

`canary` merged into `rc` then gives `0.2.0-rc.1`; a fix merged into `rc` gives `0.2.0-rc.2`;
`rc` merged into `production` gives `0.2.0`. Merges that change only `docs/`, Markdown files or
`.github/` publish nothing. Version order follows Semantic Versioning 2.0:
`0.2.0-canary.9 < 0.2.0-rc.1 < 0.2.0 < 0.2.1-canary.1`.

## 0. Before the first commit

```bash
git config user.name        # must print: evairx
git config user.email       # the developer's address already used in the history
```

Never add `Co-Authored-By` or any mention of an AI, an agent or an assistant to commit messages,
branch names, tags, pull requests or release notes.

## 1. Decide the type

Read the request and the code it touches, then choose one type yourself (the table in
`AGENTS.md`). Never ask the developer to choose it. Quick test:

- The user will notice something new: `feat`.
- Something that was wrong now works: `fix`.
- Same behavior, measurably faster or smaller: `perf` (numbers in the pull request).
- Same behavior, different structure: `refactor`.
- Only docs, tests, workflows, build script or housekeeping: `docs`, `test`, `ci`, `build`,
  `chore`.

Two unrelated changes are two branches. Add `!` (`feat(engine)!: ...`) when the change breaks a
contract in `src/launcher/abi.zig`, the engine API or the user's data compatibility.

## 2. Start: a new branch from the latest canary

```bash
git fetch origin canary
git ls-remote --heads origin feat/slide-strip-left    # must print nothing
git switch -c feat/slide-strip-left origin/canary
```

- Name: `<type>/<short-kebab-description>`, English, lowercase, a few words.
- A fix for the release that is on `rc` starts from `rc` instead
  (`git fetch origin rc && git switch -c fix/export-crash origin/rc`); only `fix` goes to `rc`.
  Everything else goes to `canary` and ships in the next version.
- Branch names starting with `ci-smoke-` are reserved for one-off visual smoke runs and do not run
  the branch build.

## 3. Commit

Conventional Commits, scope optional, description in Spanish, one line, saying what changed for
the user:

```bash
git commit -m "feat(slides): la tira de diapositivas se abre a la izquierda"
git commit -m "fix(doc): el cursor ya no salta al escribir tildes"
git commit -m "perf(raster): el borde de las formas se dibuja sin memoria extra"
```

Scopes: `slides`, `doc`, `board`, `chat`, `launcher`, `engine`, `updater`, `renderer`, `ui`,
`deck`, `window`, `ci`, `docs`.

## 4. Push and let CI build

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

A newer push to the same branch cancels the older run. Never build or run tests on the developer's
PC; in your own cloud sandbox you may compile (Zig 0.14.1) for quick feedback, but only CI counts.

Read the result:

```bash
gh api "repos/evairx/app-mi-novia/actions/runs?branch=feat/slide-strip-left&per_page=1" \
  --jq '.workflow_runs[0] | [.id, .head_sha, .status, .conclusion, .html_url] | @tsv'
```

- `head_sha` must equal `git rev-parse HEAD`. A run for an older commit says nothing about yours.
- Failed? `gh api repos/evairx/app-mi-novia/actions/runs/<run_id>/jobs --jq '.jobs[0].id'`, then
  `gh api repos/evairx/app-mi-novia/actions/jobs/<job_id>/logs`. Fix, commit, push, repeat.

## 5. Open the pull request

When the run is green, open the pull request against `canary` (or `rc` for a release fix). The
title is a Conventional Commit: it becomes the squash commit and decides the next version.

```bash
gh api repos/evairx/app-mi-novia/pulls \
  -f title="feat(slides): la tira de diapositivas se abre a la izquierda" \
  -f head=feat/slide-strip-left -f base=canary \
  -f body="Qué cambia y qué probar, en español. Build: <artifact link>" \
  --jq '[.number, .html_url] | @tsv'
```

A check refuses a title that is not `<type>(<scope>)!: <description>` (scope and `!` optional)
with one of the listed types. Fix the title, never the check:
`gh api -X PATCH repos/evairx/app-mi-novia/pulls/<n> -f title="fix(doc): ..."`.

## 6. Hand the build to the developer

```bash
gh api repos/evairx/app-mi-novia/actions/runs/<run_id>/artifacts \
  --jq '.artifacts[0] | [.id, .name] | @tsv'
```

The download link is `https://github.com/evairx/app-mi-novia/actions/runs/<run_id>/artifacts/<artifact_id>`.
Send it to the developer in Spanish with:

- what changed and what to try, in a few lines, and the pull request link;
- that the zip holds `app-html-branch.exe` plus three files that must stay next to it;
- that this build does not update itself and keeps its data apart, in
  `%LOCALAPPDATA%\app-html-branch` (their installed copy and its presentations are not touched).

Then wait. Do not merge until the developer says the build works.

## 7. Merge (after the developer's yes)

```bash
git fetch origin canary
git rebase origin/canary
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

- If the rebase changed behavior the developer tested, send the new build link and wait for a new
  yes.
- Squash-merge the pull request at exactly that green commit:

```bash
gh api -X PUT repos/evairx/app-mi-novia/pulls/<n>/merge \
  -f merge_method=squash -f sha="$(git rev-parse HEAD)" \
  -f commit_title="feat(slides): la tira de diapositivas se abre a la izquierda (#<n>)"
```

  If GitHub refuses because the base moved, repeat this step from the top. Never push directly to
  `canary`, `rc` or `production`, and never merge a branch whose current `HEAD` is not green.

The merge starts the release workflow of that branch. Tell the developer the version once the
release exists (`gh api repos/evairx/app-mi-novia/releases?per_page=1 --jq '.[0].tag_name'`).

## 8. Clean up

```bash
git push origin --delete feat/slide-strip-left
```

Delete only your own branch. Never delete other branches, tags or releases; old prereleases are
pruned by the release workflow.

## Promotions (the developer decides)

Promotions are pull requests the developer approves and merges. Open one only when the developer
asks, and never merge it yourself.

```bash
gh api repos/evairx/app-mi-novia/pulls -f title="Pasar canary a rc" -f head=canary -f base=rc
gh api repos/evairx/app-mi-novia/pulls -f title="Pasar rc a production" -f head=rc -f base=production
```

They are merged with a **merge commit** (`merge_method=merge`), never squash: the version script
must still see every `feat`/`fix` subject, and `rc` must be able to flow back into `canary`. After
every `rc` release the workflow merges `rc` into `canary`; on a conflict it opens a pull request,
which is resolved like any other (keep both sides' work).

Checklists, from `AGENTS.md`: `canary` goes to `rc` when the version's milestone is complete, no
serious bug is open and the latest canary ran a couple of days without crashing. `rc` goes to
`production` after 3 to 7 days on the same rc with no new bugs, when the last rc brought no fixes
and the basics (open, create, save, export, update) were tried end to end.

## Working in parallel without collisions

- Keep branches short-lived: hours, not days. The longer a branch lives, the more it conflicts.
- Rebase on the target branch often while you work, not only at the end.
- Do not reformat or move files you are not otherwise changing; that creates conflicts for everyone.
- Shared interfaces (`src/launcher/abi.zig`, `src/engine/api.zig`, the deck model, public UI API)
  land first in their own small pull request with compiling stubs; dependent work rebases on it.
- Contract and data changes need extra care: additive only, `data\decks.db` migrations never drop
  data, and old exes/cores must keep working (see `APP_ARCHITECTURE.md`).
- If you find another agent's half-done work that breaks the build, do not "fix" it by reverting:
  report it to the developer.

## Until the switch

While `git ls-remote --heads origin canary` prints nothing, `main` is the only long-lived branch and
a push to it runs `.github/workflows/dev-release.yml` (version from Turso, prerelease
`dev-<version>`). Use everything above (type, branch name, Conventional Commits, CI, build link,
developer approval) with these differences:

1. Branch from `main`: `git fetch origin main && git switch -c <type>/<short-kebab-description> origin/main`.
2. No pull request is needed. After the developer's yes: `git fetch origin main`,
   `git rebase origin/main`, push the rebased branch with `--force-with-lease`, wait for green on
   that exact commit, then fast-forward `main`: `git push origin HEAD:main`. Never `--force` to
   `main`; if the push is rejected, `main` moved: rebase again.
3. Delete your branch after the merge.
