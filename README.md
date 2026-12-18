# Native AI IDE for presentations and documents, in Zig

The project does not have a name yet.

A native Windows app, written from scratch in **Zig 0.14.1** (no browser, no Electron, no libraries; the only external code is SQLite, inside `engine.dll`): an AI IDE where the user creates presentations, documents and plans with AI agents, with our own UI framework, our own Direct3D 11 renderer, a native slide editor and our own PPTX compiler.

AI agents working on this repository start with [`AGENTS.md`](AGENTS.md). Every change goes through its own branch and a pull request to `canary`: GitHub Actions builds and tests it, and once merged it reaches the canary app. `canary` then moves to `rc` and `production` (see [`docs/GIT_WORKFLOW.md`](docs/GIT_WORKFLOW.md)).

## Project layout

```text
/src          The whole application, engine and app together. Engine (@import("motor")): Win32, layout, TTF fonts,
              CPU rasterizer, HLSL shaders (src/shaders), UI and the html2zig translator.
              Every file longer than 500 lines is a facade with its parts in the folder of the same name
/src/app      The app itself: ui.zig (entry), ui/ (screens and modes), plus its fonts, models and logos
/docs         Technical documentation in Markdown, written for AI agents
/third_party  SQLite 3.55.0 amalgamation (engine.dll only)
/worker       Cloudflare Worker that serves versions to the launcher
/.github      Branch checks, PR title check and the canary/rc/production release workflow
AGENTS.md     Rules, architecture and the strict branch workflow for AI agents
build.zig     Zig build script for the app (src/app/ui.zig), run only by GitHub Actions
```

## How the app is built

Nothing is compiled on the developer's PC. There are no local build scripts: every build and every test runs in GitHub Actions on Windows runners.

- **Every task branch** (`.github/workflows/branch-ci.yml`): `zig fmt --check`, every test, a release build and a canary launcher build. Nothing is uploaded or published.
- **`canary`, `rc`, `production`** (`.github/workflows/release.yml`): computes the Semantic Versioning number from the Conventional Commit types (`0.1.0-canary.3`, `0.1.0-rc.1`, `0.1.0`), builds that channel's app and publishes it as the release `v<version>`. Each channel has its own exe and data folder (`app-html-canary`, `app-html-rc`, `app-html`), and each updates only to its own channel's releases.

The UI is written directly in Zig, in `src/app/ui.zig` and `src/app/ui/`, with `@import("motor").ui`. The repository keeps no HTML files. The `html2zig` translator (`src/translator/`) remains as an optional tool for an HTML + Tailwind sketch the developer hands over: `zig build html-to-zig -Dhtml=<file> -Dout=<file.zig>` (see [`docs/HTML_TAILWIND.md`](docs/HTML_TAILWIND.md)).

## What CI runs

These are listed so agents know what CI does; run them only in your own cloud sandbox, never on the developer's PC.

```bat
zig fmt --check src build.zig
zig build test                                    :: every unit test (layout, font, raster, ui, translator, deck)
zig build test-ocean                              :: the app's scene tests
zig build test-d3d11                              :: hidden-window Direct3D 11 test
zig build test-engine -Dlauncher=true             :: engine.dll tests

zig build -Dname=app-html -Doptimize=ReleaseSmall -Dgui -Ddevtools=false -Dperflog=false
zig build -Dname=app-html-canary -Dlauncher=true -Dupdate_env=canary -Dapp_version=<v> -Doptimize=ReleaseSmall -Dgui -Ddevtools=true -Dperflog=true
```

## Launcher: exe, DLL and pak

With `launcher` (how CI builds every release), the app ships as four files:

- `<name>.exe`: only the first frame. It opens the app's window (same title, maximized), draws on the CPU the ocean with a little 2D motion (light under the surface, swaying kelp, distant sharks swimming with their shadow on the seafloor, using the silhouette measured on their 3D models) and the spinner at the bottom right, at the screen's refresh rate up to 120 Hz, and carries nothing of the app. "Actualizando" shows next to the spinner only while it really is looking for or downloading a version.
- `<name>.dll`: Direct3D 11 and the whole app.
- `<name>.pak`: the 3D models with their textures, which the DLL loads at startup.
- `<name>.engine.dll`: the local database (SQLite) and updates. The exe does not carry it: it downloads it the first time.

How it starts:

- The exe looks for the `.dll` and the `.pak` in its own folder. If either is missing, the DLL does not load or the app says no, it stays on "Actualizando" and checks again every 2 s; it retries as soon as either file changes.
- The exe does not carry `engine.dll`. The first time (nothing in `%LOCALAPPDATA%\<app>\latest`) it downloads `engine.dll` from the versions server, checked against its size and SHA-256, and the engine downloads the core and the pak; that time it shows "Actualizando".
- On later runs, before the first frame the exe loads `engine.dll` and looks at `latest\` and the versions cache, without the network. The cache lasts 1 hour (`-Dcache_ttl`, and the engine never keeps it longer, whatever an older exe asks). If the cache is fresh and `latest\` holds that same version, complete and intact, the first frame shows only the spinner and the core loads right away; the engine asks the server again in the background when the cache expires, and a newer version found then waits in `update\` and is applied the next time the app opens.
- If the cache has expired, is missing or names another version, the window opens with only the spinner and the engine asks the server before loading anything. If there is a newer version, "Actualizando" shows at the bottom right while it downloads (checked against size and SHA-256), `update\` becomes `latest\` (the previous one goes to `old\`) and the new core loads into the same window, without closing the exe. A new exe is downloaded too when its contract changes, and takes its place the next time the app opens. With no connection, the app opens what `latest\` has.
- The DX11 shaders are compiled once, at build time (`src/tools/hlslpack.zig`), and the app ships them ready; DX11 prepares the device while the CPU draws the first frames.
- A version older than the exe itself is never the target: if the cache names one, the engine asks the server; if the server names one, the app opens what it already has without going back.
- There is a single window: the app takes over the exe's window and draws into it, first on the CPU and then with DX11. Nothing closes and no other window opens.
- The spinner is drawn by its own thread, so it stays smooth while you drag or resize the window.
- The exe does not check versions: the DLL decides whether it runs on that exe and with that pak (`src/launcher/abi.zig`: `host_contract` for the exe, `pak_contract` for the pak). If it says no, the exe stays on "Actualizando". That way the exe can stay the same for many releases; a new DLL keeps accepting old exes from `min_host_contract` up.
- Versions: the DLL and the pak carry the release's version. CI computes it before building (`-Dapp_version`, `.github/scripts/next_version.py`): Semantic Versioning from the commit types since the last production release, with `-canary.N` or `-rc.N` on those channels. The updater orders `canary < rc < final` for the same number and never goes back. Builds without a version use 0.0.0, which turns updates off. The exe carries the same version as its release's DLL and pak (`-Dlauncher_version` overrides it). Every version is backward compatible: an older exe (for example 0.0.1) loads any newer DLL and pak; only the exe's own CPU first frame needs the new exe to show.
- To empty the versions database: the "Turso reset" workflow in Actions, typing `BORRAR TODO`. Version numbers come from the git tags, so emptying it does not change them.
- In canary and rc builds (DevTools on), the dev console shows every launcher step (`[launcher] ...`): which files it found, their versions, every error and when it opens the app. The app keeps writing to the same console. No log file is written in `%LOCALAPPDATA%\<app>` (launcher builds carry no perflog).
- The exe's "Actualizando" label comes from `src/launcher/loader_text.bin`; regenerate it with `zig build loader-text` (on Windows it reads the Lato WOFF2; on other systems pass a TTF with `-Dloader_font`).

## Keys and variables in canary and rc builds

- **F1**: on-screen HUD: FPS, ms per frame, render API, RAM and the version.
- **VSync** is always on: FPS follow the monitor's refresh rate (60 Hz → 60, 75 Hz → 75). Monitors faster than 120 Hz (144, 165, 200, 240 Hz) run at 120 FPS.
- **F2**: separate DevTools-style components window (layout/paint per element).
- **Log console** (the app): opens behind the app and shows every input submission: first the attached files as `[name.extension](full path)` and then the message.
- `GOLAYOUT_LOG`: path of the performance log file (by default next to the `.exe`).
- `GOLAYOUT_PROFILE_CSV`: writes one CSV row per frame with the time of each phase in ms.

## Documentation for AI agents (`/docs`)

- [`docs/APP_ARCHITECTURE.md`](docs/APP_ARCHITECTURE.md) — The four shipped files, contracts, versions, data folders, release pipeline and the map of `src/`.
- [`docs/GIT_WORKFLOW.md`](docs/GIT_WORKFLOW.md) — Task branches, pull requests to `canary`, automatic versions, promotions to `rc` and `production`: exact steps.
- [`docs/AI_WORKFLOW.md`](docs/AI_WORKFLOW.md) — How the UI is written in Zig (`ui.zig`) and brought to life.
- [`docs/UI_API.md`](docs/UI_API.md) — Complete, exact reference of `@import("motor").ui`, `Element` and `Style`.
- [`docs/INTERACTIVITY.md`](docs/INTERACTIVITY.md) — Compilable recipes for drag, solid collisions, `z-index`, `Store(T)`, `textStore` and clicks.
- [`docs/HTML_TAILWIND.md`](docs/HTML_TAILWIND.md) — Reference of the optional `html2zig` translator and the supported Tailwind classes.
- [`docs/ARCHITECTURE_PERFORMANCE.md`](docs/ARCHITECTURE_PERFORMANCE.md) — Internal architecture of `/src`, memory rules, partial repaint and safe testing on Windows.
