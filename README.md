# SharkO

SharkO is an open-source **AI IDE for presentations and documents**, in the spirit of Canva, built
as one native Windows app. You write in a chat, AI agents build and edit the work, and you keep
editing it by hand in a native slide editor, a Word-like document editor or a free planning board.

Everything is written from scratch in **Zig 0.14.1**: no browser, no Electron, no frameworks and no
libraries. The window, layout, fonts, text, SVG, images, 3D sharks, UI framework, CPU rasterizer,
**Direct3D 11 renderer** with hand-written HLSL, PPTX compiler and updater are our own code. The only
external code is SQLite, vendored in `third_party/sqlite/` and compiled only into `engine.dll`.

**AI agents:** start with [`AGENTS.md`](AGENTS.md). It holds the rules that every change must
follow (branches, Conventional Commits, versions, what never to do on the developer's PC) and points
to the guides in [`docs/`](docs/).

## What the app does

- **Chat** on the right: the user talks to AI agents. Agents run through their own official
  harnesses (ACP or their CLI). Codex is the one exception: the app signs in with the user's ChatGPT
  account and, in Presentaciones, gives Codex tools to edit the open presentation.
- **Presentaciones**: native slide editor over our own deck model, saved in `data\decks.db`,
  exported to PPTX by our own compiler (OOXML + ZIP written by hand) or to PDF.
- **Documento**: Word-like editor.
- **Planificación**: free board with Figma/Excalidraw-like editing.

## Repository layout

```text
src/                The whole application, engine and app together
  app/              The app: ui.zig (entry), ui/ (screens and modes), codex/, motion.zig,
                    ocean.zig, fonts/ (Lato), logos/, models/ (3D sharks)
  launcher/         The exe: first frame on the CPU, window, single instance, loads core.dll;
                    abi.zig holds the contracts between the shipped files
  engine/           engine.dll: SQLite, version cache, updater, the user's presentations
  deck/ + deck.zig  Presentation model, JSON, edit ops, undo/redo, PPTX and PDF writers
  ui/               Our UI framework (elements, styles, stores, input, run loop, HUD, DevTools)
  window/, renderer/, raster/, cpubackend/, d3d11_backend/, shaders/dx11/
                    Window, frame recording, CPU rasterizer, CPU and Direct3D 11 backends, HLSL
  layout/, font/, svg/, media/, model3d/, translator/, tools/, tests/
docs/               Technical guides, written for AI agents and useful for humans
third_party/sqlite/ SQLite amalgamation, unmodified (engine.dll only)
.github/            Branch checks, PR title check and the release workflow
version.json        The newest release of this branch's channel (written by CI)
AGENTS.md           Rules for AI agents (humans should read it too)
build.zig           Build script, run by GitHub Actions
```

Every source file over 500 lines is a facade: its public names stay in the file and its parts live
in the folder of the same name next to it (`src/svg.zig` + `src/svg/`).

## What ships

Each release has four files:

| File | Role |
|---|---|
| `SharkO-<version>-windows-x64.exe` | Launcher: opens the window, draws the first frame on the CPU, picks the version to run and hands the window to the app. |
| `core.dll` | The app itself, drawn with Direct3D 11. |
| `engine.dll` | SQLite: version cache, updates and the user's presentations. |
| `assets.pak` | 3D models, Lato fonts and logos. |

The user only downloads the exe of their system. Downloadable files are named
`SharkO-<version>-<os>-<arch>.<ext>` (today `SharkO-0.1.0-canary.18-windows-x64.exe`; later also
`.msi`, `-linux-x64.AppImage` and `-macos-arm64.dmg` with the same pattern). On its first start the
exe renames itself to a fixed name per channel (`SharkO Canary.exe`, `SharkO RC.exe`,
`SharkO.exe`), so shortcuts and taskbar pins keep working, then downloads the other three files;
after that the app updates itself, checking every file's size and SHA-256. Each channel installs
into its own folder under `%LOCALAPPDATA%` (`SharkO-canary`, `SharkO-rc`, `SharkO`), so the three
can live side by side. Architecture details: [`docs/APP_ARCHITECTURE.md`](docs/APP_ARCHITECTURE.md).

## Branches, versions and releases

| Branch | Role | Releases |
|---|---|---|
| `canary` | Default branch, day-to-day development. Every pull request goes here. | `X.Y.Z-canary.N` (prerelease) |
| `rc` | Stabilization: receives `canary` when it is ready, then only fixes. | `X.Y.Z-rc.N` (prerelease) |
| `production` | What users run: receives `rc` when it is ready. | `X.Y.Z` (latest release) |

- Versions follow Semantic Versioning 2.0 and nobody types them: CI computes them from the
  Conventional Commit types merged since the last production release (`feat` = minor, `fix`/`perf`
  = patch, `!` or `BREAKING CHANGE` = major).
- Every push to one of the three branches builds that channel's app on a Windows runner and
  publishes it as the GitHub release `v<version>`. Pushes that change only docs, Markdown,
  `.github/` or `version.json` publish nothing.
- After publishing, CI writes the release into `version.json` at the root of the same branch. The
  app of each channel reads `version.json` from its own branch
  (`https://raw.githubusercontent.com/evairx/SharkO/<channel>/version.json`) and downloads the files
  from GitHub Releases. There is no other server.
- Promotions (`canary` -> `rc` -> `production`) are pull requests the maintainer merges.

Exact steps: [`docs/GIT_WORKFLOW.md`](docs/GIT_WORKFLOW.md).

## Contributing

1. Read [`AGENTS.md`](AGENTS.md) and the guide in [`docs/`](docs/) for the part you will touch.
2. Branch from the latest `canary`: `<type>/<short-kebab-description>` (`fix/doc-caret-jump`).
3. Commit with Conventional Commits: `<type>(<scope>): <description>`. Types: `feat`, `fix`,
   `perf`, `refactor`, `docs`, `test`, `ci`, `build`, `chore`, `style`.
4. Push. `branch-ci.yml` runs `zig fmt --check`, every test and the release builds on Windows.
5. Open a pull request to `canary` with a Conventional Commit title once CI is green. Its squash
   merge publishes the next canary build.

Rules that always hold: no libraries, zero allocations on the hot path, explicit memory ownership,
no comments in code, files of 500 lines or fewer, and the user's data is never deleted. Text shown in
the app is Spanish; code, `AGENTS.md`, `README.md` and `docs/` are English.

## Building

Builds and tests run in GitHub Actions. Contributors with Windows and Zig 0.14.1 can run the same
commands CI runs (the maintainer never builds on their own PC, and agents working there never
download or compile anything):

```bat
zig fmt --check src build.zig
zig build test
zig build test-ocean
zig build test-d3d11
zig build test-engine -Dlauncher=true

zig build -Dname=SharkO-canary -Dlauncher=true -Dupdate_env=canary -Dapp_version=<version> -Doptimize=ReleaseSmall -Dgui -Ddevtools=true -Dperflog=true
```

A build without `-Dapp_version` is version `0.0.0`, which turns updates off.

Keys in canary and rc builds: **F1** HUD (FPS, ms per frame, render API, RAM, version), **F2**
components panel.

## Documentation

- [`docs/APP_ARCHITECTURE.md`](docs/APP_ARCHITECTURE.md): the four shipped files, contracts,
  versions, `version.json`, data folders, release pipeline and the map of `src/`.
- [`docs/GIT_WORKFLOW.md`](docs/GIT_WORKFLOW.md): branches, pull requests, versions and promotions,
  step by step.
- [`docs/ARCHITECTURE_PERFORMANCE.md`](docs/ARCHITECTURE_PERFORMANCE.md): engine internals, memory
  rules, partial repaint, safe testing on Windows.
- [`docs/UI_API.md`](docs/UI_API.md): the `@import("motor").ui` API.
- [`docs/INTERACTIVITY.md`](docs/INTERACTIVITY.md): drag, collisions, z-index, stores, clicks.
- [`docs/AI_WORKFLOW.md`](docs/AI_WORKFLOW.md): how the UI is written in Zig.
- [`docs/HTML_TAILWIND.md`](docs/HTML_TAILWIND.md): the optional `html2zig` translator.
