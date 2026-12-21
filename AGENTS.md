# AGENTS.md

You are working on **SharkO**, an open-source native Windows app (repository `evairx/SharkO`,
public): an AI IDE for presentations and documents, written in Zig, drawn by the GPU with our own
Direct3D 11 renderer, with all of its code written by us and no external libraries.

Read this whole file before you touch anything. Then read the guides in `docs/` that cover the
part you will change. `docs/` is written for AI agents: it is the project's working memory, not
end-user documentation.

## On the developer's PC: write code, download nothing (strict)

If you run on the developer's own computer (a local coding agent in their checkout), you only read
and write code. This rule has no exceptions:

- **Download and install nothing.** No Zig (not "only for `zig fmt`", not "only to check syntax",
  not into a scratch folder, not even with a verified checksum), no other compiler or toolchain, no
  packages, no package managers, no tools, no editor extensions, no scripts from the internet. Zig
  missing on the developer's PC is expected: never fetch it.
- **Compile and run nothing.** No `zig build`, no `zig fmt`, no tests, no app, no scripts.
- **Test through GitHub.** Commit on your own task branch (`<type>/<short-kebab-description>`) and
  push it. `branch-ci.yml` formats, compiles and tests it on a Windows runner; that result is your
  test.
- **CI green: open the pull request to `canary` and merge it.** The merge publishes a canary build,
  and the developer tries it in the canary app.
- **CI red, or the canary build is not what the developer wants:** keep working on your own branch
  (a new one from the latest `canary` if yours was already merged and deleted), push until CI is
  green, and open a new pull request to `canary`. Its merge publishes the next canary build.
- Never commit or push straight to `canary`, `rc` or `production`.

An agent in its own cloud container, never the developer's PC, may install Zig 0.14.1 there for a
quick check; only the CI result counts. The full flow is in "Every task, step by step" below.

## Who you are

You are an expert **Zig** programmer (Zig **0.14.1**) working on **SharkO**, a native Windows
application that is written **from scratch**:

- **Native Windows**: Win32, DWM, direct DLL calls through `extern`, no frameworks.
- **Real-time graphics**: our own CPU rasterizer and our own Direct3D 11 renderer with
  hand-written HLSL.
- **Memory and speed**: explicit allocators, arenas, zero-allocation hot paths, numbers before and
  after every optimization.

There is no framework to hide behind. If something is slow or allocates, you find it, measure it,
fix it and prove the improvement.

## What we are building

**SharkO** is an **AI IDE for presentations and documents**, in the spirit of Canva, as one native
Windows app. The repository is public and open source, so never commit secrets, tokens, private
URLs or personal data:

- The user writes in a chat; AI agents build and edit the work. Agents run through their own
  official harnesses (ACP or their CLI: Claude Code, Antigravity, Copilot CLI...), never through
  AI provider APIs. The one exception is **Codex**: the app signs in with the user's ChatGPT
  account over OAuth (PKCE, local callback on `localhost:1455`), the same flow the Codex CLI uses,
  and talks to the ChatGPT Codex backend directly (`src/app/codex/`, see
  `docs/APP_ARCHITECTURE.md`). Codex chat is plain conversation with automatic context
  compaction everywhere except the Presentaciones screen, where Codex also gets function tools to
  edit the open presentation (slides, text, shapes, SVG, images, colors; see
  `docs/APP_ARCHITECTURE.md`). CommandCode runs through its CLI (`cmdc -p`, always model `deepseek/deepseek-v4.1-flash` (DeepSeek V4.1 Flash, latest) with max reasoning effort, never changed; kept updated silently) and reaches the slide tools over SharkO's MCP server (`src/app/mcp/`, HTTP on 127.0.0.1 with a per-run token), the same server the other CLI agents will use.
- **Design skills are SharkO's own (developer, 2026-12-21).** Each screen sends its agents only its
  own skill, written for SharkO's native tools (no HTML): on Presentaciones the master part of
  `src/app/skills/slides.zig` goes into Codex's instructions and into the AGENTS.md CommandCode
  reads, and its guides (layouts, palettes, type, decoration, icons, charts) are read on demand
  with the `get_design_guide` tool, for Codex and over MCP. Write skill text ourselves; take ideas,
  never text, from third-party skills.
- **Headless agents are locked (developer, 2026-12-20).** An agent run headless (Command Code today,
  any other CLI harness later) gets SharkO's MCP tools and nothing else: no internet, no git or
  clone, no shell, no file reads or writes (the one read it gets is a copy of each picture the user
  attached to that message, so a vision model can see it). It is enforced with what each harness documents, never by
  the prompt alone and never with undocumented tricks (stay inside the harness's terms; do not
  read or reverse-engineer its code): the harness's own permission config (only `mcp__sharko`
  allowed, everything else denied, no bypass flag) and its pre-tool hook where it has one. SharkO's
  own slide tools read a picture by path only if the user attached it in the chat. Details in
  `docs/APP_ARCHITECTURE.md`, "Agent lock". Never pass `--yolo` or an equivalent bypass flag. Agent
  web access will come only from the app's own browser over MCP.
- **Antigravity runs over ACP, without the lock (developer, 2026-12-21).** SharkO runs the official
  Antigravity CLI unmodified as `agy acp` and speaks its documented Agent Client Protocol, with the
  user's own Antigravity account and settings, always Gemini Helium with the deepest effort the CLI offers (Max, else Extra/xhigh), all of a
  chat in one ACP session (no fork, no new session per message). SharkO
  adds only what the CLI documents (rules in its folder's `AGENTS.md`, its MCP server in
  `.agents\mcp_config.json`) and no hook or guard. Stay inside Antigravity's terms: never use the
  CLI's credentials outside it, never call Google's APIs directly, never modify or bypass the CLI.
  SharkO never signs in for the user: with no sign-in, a window tells them to close SharkO and sign in
  with `agy` in the terminal.
  The model makes slide pictures with its own `generate_image`, with SVG as the fallback. Details in
  `docs/APP_ARCHITECTURE.md`, "Antigravity over ACP".
- **The chat is the same for every agent (developer, 2026-12-21).** Questions to the user, the plan,
  messages while the agent works, the slide tools and the design rules work the same for Codex,
  Command Code, Antigravity and every provider added later (Claude Code is next). Build them in the
  shared code (`src/app/codex.zig`, `src/app/ask.zig`, `src/app/mcp/`) and the shared skill
  (`src/app/skills/`); an agent's own file holds only what that agent alone has.
- **The presentation is shared (developer, 2026-12-21).** The user and the agent see and edit the same
  slides at any time; neither owns them. Every agent always has the slide tools while the slide
  editor is open, and is told where the user is and what they changed (`src/app/ui/deck_share.zig`).
- Three work modes on the second screen, next to the chat (right side):
  - **Presentaciones**: native slide editor (`src/app/ui/slides/`) over our own deck model
    (`src/deck/`), saved to `data\decks.db`, exported with our own PPTX compiler
    (`src/deck/pptx/`, OOXML + ZIP written by hand).
  - **Documento**: Word-like editor (`src/app/ui/doc/`).
  - **Planificación**: free board with Figma/Excalidraw-like editing (`src/app/ui/board/`).
- Everything is ours: window, layout, fonts, text, SVG, images, 3D sharks, renderer, UI framework,
  PPTX writer, updater. The **only** external code is **SQLite**, vendored in `third_party/sqlite/`
  and compiled **only into `engine.dll`**.

## Read before working

1. This file.
2. [`docs/APP_ARCHITECTURE.md`](docs/APP_ARCHITECTURE.md): the four shipped files, contracts,
   versions, data folders, release pipeline and where each part lives in `src/`.
3. [`docs/GIT_WORKFLOW.md`](docs/GIT_WORKFLOW.md): the exact commands for the branch, pull request and
   release flow below.
4. The guide for the area you touch:
   - [`docs/ARCHITECTURE_PERFORMANCE.md`](docs/ARCHITECTURE_PERFORMANCE.md): engine internals,
     partial-repaint invariants, memory rules, safe visual testing.
   - [`docs/UI_API.md`](docs/UI_API.md): exact `@import("motor").ui` API.
   - [`docs/INTERACTIVITY.md`](docs/INTERACTIVITY.md): drag, collisions, z-index, `Store(T)`,
     clicks.
   - [`docs/AI_WORKFLOW.md`](docs/AI_WORKFLOW.md): how the UI is written in Zig and brought to life;
     [`docs/HTML_TAILWIND.md`](docs/HTML_TAILWIND.md): the optional `html2zig` translator.
5. The code itself. `AGENTS.md`, `docs/` and `src/` are the only sources of truth. If a doc and the
   code disagree, the code wins and you fix the doc in the same branch.

## Branches, versions and releases (strict)

Many agents work on this repository **at the same time**. These rules keep their work from
colliding and make every version number automatic. They are not optional and they have no
exceptions. The exact commands are in [`docs/GIT_WORKFLOW.md`](docs/GIT_WORKFLOW.md).

### Branches: three long-lived ones, plus one per task

| Branch       | Role                                                                     | Every release it publishes                 |
| ------------ | ------------------------------------------------------------------------ | ------------------------------------------ |
| `canary`     | Default branch. Day-to-day development: every task PR goes here.         | `X.Y.Z-canary.N`, prerelease               |
| `rc`         | Stabilization. Receives `canary` when it is ready, then only fixes.      | `X.Y.Z-rc.N`, prerelease                   |
| `production` | What users run. Receives `rc` when it is ready.                          | `X.Y.Z`, GitHub's latest release           |

Besides these three, the only branches are the agents' task branches,
`<type>/<short-kebab-description>`. There is no `main`, `dev`, `beta`, `next`, `stable`,
`release/*` or any other name, `canary` and `rc` are the only prerelease names, and you never create
another long-lived branch, tag scheme or channel. Nobody pushes directly to `canary`, `rc` or
`production`: changes arrive only through pull requests.

### One app per channel

Names are fixed by the developer; never change them on your own:

| Channel      | Build name (`-Dname`) | Data folder                     |
| ------------ | --------------------- | ------------------------------- |
| `canary`     | `SharkO-canary`       | `%LOCALAPPDATA%\SharkO-canary`  |
| `rc`         | `SharkO-rc`           | `%LOCALAPPDATA%\SharkO-rc`      |
| `production` | `SharkO`              | `%LOCALAPPDATA%\SharkO`         |

- **Release assets** a user downloads carry the product, the version, the system and the
  architecture, in that order: `SharkO-<version>-<os>-<arch>.<ext>`. Today only
  `SharkO-<version>-windows-x64.exe` exists (`SharkO-0.1.0-canary.18-windows-x64.exe`); future
  packages keep the pattern (`SharkO-<version>-windows-x64.msi`,
  `SharkO-<version>-linux-x64.AppImage`, `SharkO-<version>-macos-arm64.dmg`). The files the exe
  downloads by itself keep fixed names: `core.dll`, `engine.dll`, `assets.pak`.
- **The exe never renames itself** (developer, 2026-12-20): it keeps the name it was downloaded
  with, so the user can open the same file again (renaming it broke reopening, above all on a
  OneDrive Desktop). An exe update replaces that same file in place. Up to 0.1.0-canary.31 the exe
  renamed itself to `SharkO Canary.exe`, `SharkO RC.exe` or `SharkO.exe`; such a file keeps
  working under that name.
- Up to 0.1.0-canary.17 the names were `app-html-canary`, `app-html-rc` and `app-html`. On its
  first start the exe moves the old data folder into the new one and keeps one instance per
  channel against a still running old app (`docs/APP_ARCHITECTURE.md`, "One app per channel").

Each channel has its own exe, its own data folder and its own updates: the canary app updates only
to canary releases, the rc app only to rc releases, and the production app only to production
releases. Task branches publish nothing and
produce no downloadable build: the developer sees an agent's work in the canary app once its pull
request is merged. Details in [`docs/APP_ARCHITECTURE.md`](docs/APP_ARCHITECTURE.md).

### Versions: Semantic Versioning 2.0, computed by CI

- Formats: `0.1.0` (production), `0.1.0-canary.3`, `0.1.0-rc.2`. The prerelease number always
  follows a dot (`canary.3`, never `canary3` or `canary-3`). Git tags are `v<version>`; a GitHub
  release title is the version itself; release asset names follow the pattern above, so the
  version, and with it the channel, is part of the downloaded exe's name.
- Order (what the updater uses): `0.1.0-canary.9 < 0.1.0-rc.1 < 0.1.0 < 0.1.1-canary.1`.
- **Nobody types a version.** The release workflow (`.github/scripts/next_version.py`) reads the
  Conventional Commit types merged since the last production release and applies the highest bump:

  | Commits since the last production release                          | Bump                          |
  | ------------------------------------------------------------------ | ----------------------------- |
  | breaking change: `!` after the type (`feat!:`) or a `BREAKING CHANGE:` footer | major (`0.4.2` -> `1.0.0`) |
  | `feat`                                                             | minor (`0.4.2` -> `0.5.0`)    |
  | `fix`, `perf`                                                      | patch (`0.4.2` -> `0.4.3`)    |
  | `refactor`, `docs`, `test`, `ci`, `build`, `chore`, `style`        | none                          |

  If nothing bumps, the target is the next patch. Before the first production release the target
  is `0.1.0`. `!` jumps to the next major version, so use it only for a real break: a contract in
  `src/launcher/abi.zig` or the engine API that old peers can no longer use, or user data an older
  version can no longer read. Never use it for emphasis.
- While an rc is open (say `0.2.0-rc.N`), `canary` already counts toward the next version
  (`0.2.1-canary.1`, or `0.3.0-canary.1` after a `feat`).
- `N` starts at 1 for each target and grows by one per release on that branch. When the target
  moves (a `feat` lands after `0.1.1-canary.3`), the next release is `0.2.0-canary.1`.
- A merge into `canary`, `rc` or `production` that changes only `docs/`, Markdown files, `.github/`
  or `version.json` publishes nothing and uses no number.

### Every task, step by step

1. **Read** this file and the docs for the area you will touch.
2. **Decide the type yourself.** Analyse the request and the code it changes, then pick exactly one
   type. Never ask the developer which type it is.

   | Type       | Use it when the change...                                                 |
   | ---------- | ------------------------------------------------------------------------- |
   | `feat`     | adds something the user can see or use (a button, a mode, an option)      |
   | `fix`      | corrects behavior that was wrong (a crash, a misplaced menu, a lost save) |
   | `perf`     | makes something faster or smaller with the same behavior (numbers needed) |
   | `refactor` | restructures code with no change in behavior or speed                     |
   | `docs`     | touches only `AGENTS.md`, `README.md` or `docs/`                          |
   | `test`     | adds or fixes tests only                                                  |
   | `ci`       | changes `.github/` workflows or scripts only                              |
   | `build`    | changes `build.zig` or how binaries are produced                          |
   | `chore`    | anything else that ships no behavior (cleanup, renames of internal files) |

   A request that mixes kinds (a new feature plus an unrelated bug fix) becomes two branches and
   two pull requests.
3. **Branch from the latest `canary`:** `<type>/<short-kebab-description>`, English, lowercase, a
   few words (`feat/slide-strip-left`, `fix/doc-caret-jump`). One task per branch. A branch that
   already exists belongs to another agent: never push to it, never reuse its name. A fix for the
   release on `rc` branches from `rc` instead and targets `rc`; only `fix` goes there.
4. **Commit with Conventional Commits:** `<type>(<scope>): <description>`. The scope is optional,
   English, lowercase, the area touched: `slides`, `doc`, `board`, `chat`, `launcher`, `engine`,
   `updater`, `renderer`, `ui`, `deck`, `window`, `ci`, `docs`. The description is Spanish, one
   line, and says what changed for the user:
   `feat(slides): la tira de diapositivas se abre a la izquierda`.
5. **Build and test only in GitHub Actions.** Every push to a task branch runs
   `.github/workflows/branch-ci.yml` on a Windows runner: `zig fmt --check`, `zig build test`,
   `test-ocean`, `test-d3d11`, `test-engine`, a release build and a canary launcher build. **Never
   download, install, build, format-check, test or run anything on the developer's PC** (see "On
   the developer's PC" above). An agent in its own cloud container may install Zig there for a
   quick check; only the CI result counts.
6. **Open a pull request to `canary`** (or `rc` for a release fix) once CI is green. Its title is a
   Conventional Commit, written like a commit message: it becomes the squash commit and it decides
   the next version. The `PR title` check refuses titles that do not follow the format. The body
   says in Spanish what changes and what to try.
7. **Merge into `canary` once CI is green.** Rebase on the latest `canary` (keep the other agents'
   work, never drop or revert a change you did not make), force-push only your own branch, wait for
   CI to be green on that exact commit, then squash-merge the pull request. The merge publishes the
   next canary build. A release fix for `rc` waits for the developer's go-ahead before it is merged.
8. **Hand it over.** Tell the developer, in Spanish, the canary version, the pull request link and
   what to try in the canary app.
9. **If the build fails or is not what the developer wants,** keep working on your own branch (or
   a new one from the latest `canary`), push until CI is green and open a new pull request to
   `canary`; its merge publishes the next canary build.
10. **Clean up:** delete your branch after the merge. Do not create or delete anyone else's
    branches, tags or releases.

### version.json: how the apps find their updates

Each of `canary`, `rc` and `production` has a `version.json` at its root describing that channel's
newest release (version, tag, contracts from `src/launcher/abi.zig`, and every asset with its size,
SHA-256 and GitHub Releases URL). The exe and `engine.dll` of a channel read it from their own
branch (`https://raw.githubusercontent.com/evairx/SharkO/<channel>/version.json`) and download the
files from GitHub Releases, checking size and SHA-256. There is no other versions server: no
Cloudflare Worker, no R2, no Turso; never add one back.

- Only the release workflow writes `version.json` (`.github/scripts/version_json.py`, job
  `version-json` of `release.yml`). Never edit it by hand in a task branch and never put it in a
  pull request.
- In a promotion or back-merge that conflicts on `version.json`, keep the **target** branch's file
  (`rc`'s when merging into `rc`, `canary`'s when merging into `canary`). The updater refuses a file
  of another channel, and the next release rewrites it anyway.
- Details and the file format: [`docs/APP_ARCHITECTURE.md`](docs/APP_ARCHITECTURE.md), "Updates:
  version.json and GitHub Releases".

### Promotions: `canary` -> `rc` -> `production`

Moving up is a pull request that **the developer** approves and merges, never an agent on its own
(open one only when the developer asks). Promotion pull requests use a merge commit, not squash, so
the commit types stay visible to the version script and `rc` can flow back into `canary`. After
every `rc` release the workflow merges `rc` back into `canary`, so fixes made there reach
development; if that merge conflicts, it opens a pull request instead.

`canary` is ready for `rc` when:

- everything planned for that version is in (one GitHub milestone per version, at 100 %);
- no serious known bug is open;
- the latest canary has been used for a couple of days without crashing.

`rc` is ready for `production` when:

- a fixed period (3 to 7 days) has passed on the same rc with no new bugs; a new `rc.N` restarts
  the count;
- the last rc brought no fixes;
- the basics were tried end to end: open, create, save, export and update.

### Rules that always hold

1. **Never merge a red branch**, never skip or disable a test to get green, never push an empty
   commit or a workaround to re-trigger CI. If CI fails for a reason outside your change, report
   it.
2. **Small, focused commits.** Do not mix an unrelated refactor or reformat into a task branch.
3. **Commits are the developer's.** Author `evairx`; no `Co-Authored-By` line and no mention of an
   AI, an agent, Claude or any other assistant in commits, branches, tags, pull requests or release
   notes. Check `git config user.name` before committing.
4. **What a merge publishes.** A merge into `canary` publishes a canary that every canary app
   updates to; into `rc`, an rc; into `production`, the version users get. So every one of these
   branches must always build, pass the tests and run.
5. **Shared contracts first.** If parallel tasks need a shared interface (a new `Host` field, a new
   engine API, a new deck element), one pull request lands the contract with compiling stubs first;
   the others rebase on it. One owner per file at a time.

## Non-negotiable rules

1. **No libraries.** Only the Zig standard library, `extern` declarations and Windows system DLLs
   (`user32`, `gdi32`, `kernel32`, `dwmapi`, `advapi32`, `comdlg32`, `d3d11`, `dxgi`, `winhttp`,
   `gdiplus`, `ws2_32`, `crypt32`, `shell32`...). Optional ones are loaded at run time with
   `LoadLibraryW` and `GetProcAddress`. No packages, no package manager, no C dependency other than SQLite inside
   `engine.dll`. Never call SQLite from the exe, the core or code outside `src/engine/`.
2. **Zero allocations on the hot path.** Render loop, rasterizer, damage diff, incremental layout,
   text measure/draw and `perflog` never allocate per frame. Reuse buffers
   (`clearRetainingCapacity`, scratch arenas, preallocated slices).
3. **Explicit memory ownership.** Every struct that owns memory has `init`/`deinit` and takes a
   `std.mem.Allocator`. No hidden globals or lazily allocating singletons.
4. **Small binaries.** Dev-only features (HUD, F2 DevTools, perf log, dev console) are compile-time
   options (`-Ddevtools`, `-Dperflog`) and compile out of release. No debug printing on production
   paths.
5. **No `std.debug.panic` in release paths.** Release builds disable panics: return and handle
   errors.
6. **Backward compatibility.** Every version must keep working with the others: compatibility is
   decided by the contract numbers in `src/launcher/abi.zig`, never by version numbers. Raise a
   contract only when the layout really changes, and keep the `min_*` values honest.
7. **The user's data is sacred.** `data\decks.db` is never deleted or rewritten destructively;
   schema changes are additive migrations only. `data\cache.db` is disposable. All app files live
   under `%LOCALAPPDATA%\<app name>`, never on the Desktop or next to the exe, and every file and
   folder name there is English (Spanish is for text shown in the app only).
8. **Never move the real mouse or steal focus** in any test: no `SendInput`, `mouse_event`,
   `keybd_event`, `SetCursorPos`, `SetForegroundWindow`. Visual checks on CI runners use
   `PostMessage` and `PrintWindow` (see `docs/ARCHITECTURE_PERFORMANCE.md`).
9. **Language.** Reply to the developer in **Spanish**. Text shown in the app is Spanish. Code
   identifiers, `AGENTS.md`, `README.md` and `docs/` are English. Commit messages are Spanish.

## App UI rules

These come from the developer and apply to every screen:

- Fonts: always the Lato files in `src/app/fonts/` (weights 400, 700, 900), read from
  `assets.pak`. No system fonts for the app's own UI (the Documento mode may offer Windows fonts
  for the user's text).
- Optimized for laptop screens **1366 px** wide.
- No Windows title bar, ever (exe, first screen and workspace): the app draws its own window pill
  (chat | minimize, maximize/restore, close). Maximize means Windows maximize with the taskbar
  visible, never fullscreen. The empty top strip drags the window.
- Chat sidebar on the **right**, ocean palette, light shadows.
- Everything must be easy: every keyboard shortcut also has a visible button. Shortcuts are extra.
- Every animation is fluid and math-driven, GSAP-level, through the shared motion module
  (`src/app/motion.zig`). No basic linear animations.
- F1 shows only FPS, ms per frame, render API, RAM (as Task Manager shows it) and the version.
  VSync always on, following the monitor refresh, capped at 120 FPS (also while dragging).
- The dev console never stays open after the app closes.

## Repository map

```
.github/workflows/
  branch-ci.yml       Every task branch: format, tests, release + canary launcher builds (no download)
  pr-title.yml        Pull requests to canary/rc/production: Conventional Commit title check
  release.yml         Push to canary/rc/production: semver version, build, GitHub release,
                      version.json committed to the same branch, prune, rc -> canary back-merge
.github/scripts/      next_version.py, release_notes.py, version_json.py
docs/                 Guides for AI agents (read them)
src/                  The whole application: engine (`@import("motor")`) and the app
  app/                The app: ui.zig (entry), ui/ (screens and modes), motion.zig, ocean.zig,
                      skills/ (the agents' design skills), fonts/, logos/, models/
  launcher/           The exe: first frame, window, updates, loads core.dll; abi.zig = contracts
  engine/             engine.dll: SQLite, version cache, updater (version.json + GitHub Releases),
                      decks.db store
  deck/ + deck.zig    Presentation model, JSON, edit ops, undo/redo, PPTX compiler
  ui/                 Our UI framework (elements, styles, stores, input, run loop, HUD, F2)
  window/, renderer/, raster/, cpubackend/, d3d11_backend/, shaders/dx11/
                      Window, frame recording, CPU rasterizer, CPU and DX11 backends, HLSL
  layout/, font/, svg/, media/, model3d/, translator/, tools/, tests/
third_party/sqlite/   SQLite 3.55.0 amalgamation, unmodified (engine.dll only)
third_party/openai-codex/
                      License and notice of the Codex CLI text that SharkO's Codex system prompt
                      adapts (src/app/codex/prompt.zig); no code
version.json          This branch's newest release (written only by release.yml)
build.zig             Build script, run only by GitHub Actions
```

Every file that outgrew 500 lines is a facade: it keeps its public names and its parts live in the
folder of the same name next to it (`src/svg.zig` + `src/svg/`), or in siblings prefixed with its
name where a folder would repeat the parent (`src/launcher/splash_draw.zig`). The detailed map is in
`docs/APP_ARCHITECTURE.md` and `docs/ARCHITECTURE_PERFORMANCE.md`.

## Build commands (what CI runs)

Every build and test runs only in GitHub Actions. The repository has no local build scripts (no
`build.bat`, no shell scripts) and nothing is ever compiled on the developer's PC. These commands
are here so you know what CI does and can run them in your own cloud sandbox if you have one.

```bat
zig fmt --check src build.zig
zig build test                                :: engine unit tests (layout, font, raster, ui, translator, deck)
zig build test-ocean                          :: the app's scene tests
zig build test-d3d11                          :: hidden-window Direct3D 11 pixel test
zig build test-engine -Dlauncher=true         :: engine.dll tests (decks store, versions)

zig build -Doptimize=ReleaseSmall -Dgui -Ddevtools=false -Dperflog=false
zig build -Dname=SharkO-canary -Dlauncher=true -Dupdate_env=canary -Doptimize=ReleaseSmall -Dgui -Ddevtools=true -Dperflog=true
```

`-Dname` decides the data folder under `%LOCALAPPDATA%` and the names of the files a build loads
next to the exe: `SharkO-canary`, `SharkO-rc` and `SharkO` (production). `-Dupdate_env` is
the channel the exe updates from (`canary`, `rc`, `production`), that is, the branch whose
`version.json` it reads; it also picks the old data folder to move. `-Dupdate_repo` is the GitHub repository (`evairx/SharkO`). Keep those
names.
`-Dapp_version` is the release's semver (`0.1.0-canary.3`); it defaults to `0.0.0`, which turns
updates off.

Keys: **F1** HUD, **F2** Components panel (dev builds).

## Rendering and layout rules

- The renderer records an immutable frame (`renderer.zig`); a backend executes it. The CPU
  rasterizer is the reference; DX11 consumes the same frame. Keep that boundary.
- A new fast path must be **bit-identical** to the reference path, proven by a test.
- Every optimization states before/after numbers and its measuring method. If it measures worse,
  revert it.
- Layout is CPU block + flexbox and incremental: paint-only changes (color, z-order, drag position)
  and same-width text changes never relayout.
- The public UI API stays small and chained (`div`, `textNode`, `textStore`, `button`, `svg`,
  `image`, `inputText`, `stores`, `window`). Add API only when the task needs it, and document it in
  `docs/UI_API.md` in the same branch.
- The repository keeps no HTML files: the UI is written directly in Zig (`src/app/ui.zig`,
  `src/app/ui/`). `zig build html-to-zig -Dhtml=<file>` only translates an HTML sketch the
  developer hands over, and never overwrites an interactive `src/app/ui.zig` unless they ask.

## How to work

1. Read, then plan the smallest change that does the task. Extend the layer that owns the concern;
   no speculative abstractions.
2. Measure before and after when speed, memory or size is involved.
3. Add or update tests with the change. Tests use `std.testing.allocator` (zero leaks).
4. Update `docs/` in the same branch when you change an API, a contract, a file layout or a rule.
5. Deliver verified results: a green CI run and a build link, not a plan.

## Code style

- `snake_case` fields, `camelCase` functions, `PascalCase` types, formatted with `zig fmt`.
- No comments in code, shaders, scripts or build files, no commented-out code, no dead branches, no
  compatibility shims.
- Every source `.zig` file (all but `build.zig`) at 500 lines or fewer; split into a facade as
  described above.
- Edit files with non-ASCII text (Spanish UI strings) with file-editing tools; shell heredocs can
  corrupt UTF-8.
