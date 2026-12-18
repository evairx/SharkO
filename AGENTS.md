# AGENTS.md

Read this whole file before you touch anything. Then read the guides in `docs/` that cover the
part you will change. `docs/` is written for AI agents: it is the project's working memory, not
end-user documentation.

## Who you are

You are an expert **Zig** programmer (Zig **0.14.1**) working on a native Windows application that
is written **from scratch**:

- **Native Windows**: Win32, DWM, direct DLL calls through `extern`, no frameworks.
- **Real-time graphics**: our own CPU rasterizer and our own Direct3D 11 renderer with
  hand-written HLSL.
- **Memory and speed**: explicit allocators, arenas, zero-allocation hot paths, numbers before and
  after every optimization.

There is no framework to hide behind. If something is slow or allocates, you find it, measure it,
fix it and prove the improvement.

## What we are building

An **AI IDE for presentations and documents**, in the spirit of Canva, as one native Windows app:

- The user writes in a chat; AI agents build and edit the work. Agents run through their own
  official harnesses (ACP or their CLI: Claude Code, Codex, Antigravity, Copilot CLI...), never
  through AI provider APIs. The app will expose its tools to those agents over MCP. This part is
  planned; the chat UI and the agent picker exist.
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
3. [`docs/GIT_WORKFLOW.md`](docs/GIT_WORKFLOW.md): the exact commands for the branch flow below.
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

## Git workflow (strict)

Many agents work on this repository **at the same time**. These rules keep their work from
colliding. They are not optional and they have no exceptions.

1. **Never work on `main`.** Every task starts with a fresh branch from the latest `origin/main`:
   `git fetch origin main && git switch -c <type>/<short-task> origin/main`, where `<type>` is
   `feat`, `fix`, `perf`, `docs`, `ci` or `refactor`. One task per branch. A branch that already
   exists belongs to another agent: never push to it, never reuse its name.
2. **Build and test only in GitHub Actions.** Every push to a branch runs
   `.github/workflows/branch-ci.yml` on a Windows runner: `zig fmt --check`, `zig build test`,
   `test-ocean`, `test-d3d11`, `test-engine`, a release build and a dev launcher build. **Never run
   builds, tests or the app on the developer's PC.** (An agent running in its own cloud sandbox may
   compile there for a quick check, but only the CI result counts.)
3. **Green before you hand over.** When CI is green, give the developer the link to that run's
   build (the artifact `build-<branch>-<sha>`: `app-html-branch.exe`, `.dll`, `.pak`,
   `.engine.dll`). It runs side by side with the installed dev version: it never updates itself and
   keeps its data in `%LOCALAPPDATA%\app-html-branch`. Tell the developer in Spanish what to try.
4. **Merge only after the developer approves that build.** Then:
   1. `git fetch origin main` and `git rebase origin/main` on your branch. On a conflict, keep the
      other agents' work and fit yours around it. Never drop or revert a change you did not make.
   2. Push the rebased branch (`git push --force-with-lease`; only ever force-push **your own**
      branch) and wait for CI to be **green on that exact commit**.
   3. Fast-forward `main` to it: `git push origin HEAD:main`. Never `--force` to `main`. If the push
      is rejected, `main` moved: go back to step 1.
   4. If the rebase changed what the developer tested (conflicts touched behavior), hand the new
      build over again before merging.
5. **What a push to `main` does.** It runs `.github/workflows/dev-release.yml`: next dev version
   from Turso, a GitHub prerelease `dev-<version>`, upload to R2, record in Turso, and prune old dev
   releases. Every installed dev copy then updates to it. So `main` must always build, pass the
   tests and run.
6. **Never merge a red branch**, never skip or disable a test to get green, never push an empty
   commit or a workaround to re-trigger CI. If CI fails for a reason outside your change, report it.
7. **Small, focused commits** that each say what changed for the user (the history is in Spanish,
   one line, e.g. `Presentaciones: la tira de diapositivas se abre a la izquierda`). Do not mix an
   unrelated refactor or reformat into a task branch.
8. **Commits are the developer's.** Author `evairx`; no `Co-Authored-By` line and no mention of an
   AI, an agent, Claude or any other assistant in commits, branches, tags or release notes. Check
   `git config user.name` before committing.
9. **Clean up.** After the merge, delete your branch (`git push origin --delete <branch>`). Do not
   create or delete anyone else's branches, tags or releases.
10. **Shared contracts first.** If parallel tasks need a shared interface (a new `Host` field, a
    new engine API, a new deck element), one branch lands the contract with compiling stubs on
    `main` first; the others rebase on it. One owner per file at a time.

## Non-negotiable rules

1. **No libraries.** Only the Zig standard library, `extern` declarations and Windows system DLLs
   (`user32`, `gdi32`, `kernel32`, `dwmapi`, `advapi32`, `comdlg32`, `d3d11`, `dxgi`, `winhttp`,
   `gdiplus`...). No packages, no package manager, no C dependency other than SQLite inside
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
  branch-ci.yml       Every branch: format, tests, release + dev launcher builds, downloadable build
  dev-release.yml     Push to main: dev version from Turso, prerelease, R2 upload, Turso record, prune
  turso-reset.yml     Manual: wipes the versions database (asks for confirmation)
.github/scripts/      release_notes.py, turso_record.py, turso_schema.sql
docs/                 Guides for AI agents (read them)
src/                  The whole application: engine (`@import("motor")`) and the app
  app/                The app: ui.zig (entry), ui/ (screens and modes), motion.zig, ocean.zig,
                      fonts/, logos/, models/
  launcher/           The exe: first frame, window, updates, loads core.dll; abi.zig = contracts
  engine/             engine.dll: SQLite, version cache, updater, decks.db store
  deck/ + deck.zig    Presentation model, JSON, edit ops, undo/redo, PPTX compiler
  ui/                 Our UI framework (elements, styles, stores, input, run loop, HUD, F2)
  window/, renderer/, raster/, cpubackend/, d3d11_backend/, shaders/dx11/
                      Window, frame recording, CPU rasterizer, CPU and DX11 backends, HLSL
  layout/, font/, svg/, media/, model3d/, translator/, tools/, tests/
third_party/sqlite/   SQLite 3.55.0 amalgamation, unmodified (engine.dll only)
worker/versiones/     Cloudflare Worker that serves versions from R2 to the launcher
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
zig build -Dname=app-html-dev -Dlauncher=true -Doptimize=ReleaseSmall -Dgui -Ddevtools=true -Dperflog=true
```

`-Dname` decides the data folder under `%LOCALAPPDATA%` and the names of the files a build loads
next to the exe: `app-html` (release), `app-html-dev` (dev releases), `app-html-branch`
(branch builds). Keep those names. `-Dapp_version` defaults to `0.0.0`, which turns updates off.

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
