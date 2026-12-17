# Native UI and 2D rendering engine in Zig

The project does not have a name yet.

A native UI and 2D rendering engine for Windows, written from scratch in **Zig** (no external libraries, no browser, no Electron). It compiles native interfaces into minimal executables (~120 KB in release) with zero memory allocations per frame in the render loop.

## Project layout

```text
/bin          Final built executables only (e.g. app-html.exe, app-zig.exe)
/src          Zig engine (@import("motor")): Win32, layout, TTF fonts, CPU rasterizer, HLSL shaders (src/shaders), UI and the html2zig translator.
              Every file longer than 500 lines is a facade with its parts in the folder of the same name
/app-zig      Demo app written directly in Zig with @import("motor")
/app-html     UI-in-HTML flow: layout in index.html -> translation to an editable ui.zig -> behavior added in Zig
/docs         Technical documentation in Markdown, written for AI agents
AGENTS.md     Non-negotiable rules and quick reference for AI agents
build.zig     Zig build script, one selected app per build
build.bat     Path-based build shortcuts for Windows
```

## Workflow: HTML → `ui.zig` → AI → `.exe`

HTML is used **only to design the visual UI** (structure, layout, colors, sizes and `id="..."`). Behavior and interactivity live in Zig, in `ui.zig`.

1. **Lay out the UI in HTML + Tailwind** in `app-html/index.html` (only `<body>...</body>`). Put `id="..."` on the elements that will become interactive:
   ```html
   <body>
     <div class="w-full h-dvh bg-black p-6 flex flex-col gap-4">
       <div id="card" class="w-40 h-32 rounded-lg bg-blue-500 flex items-center justify-center">
         <p class="text-white">Arrástrame</p>
       </div>
       <button id="btn_action" class="px-4 py-2 rounded-md bg-emerald-600 text-white">Acción</button>
     </div>
   </body>
   ```
2. **Translate the HTML to `.zig` (no `.exe` is built)**:
   ```bat
   build.bat translate
   ```
   This writes `app-html/ui.zig`: clean Zig code using `@import("motor").ui` that keeps the `id`s as variable names (`card`, `btn_action`).
3. **Preview and check the design**:
   ```bat
   zig build run-html
   ```
   Or build `bin\app-html.exe`:
   ```bat
   .\build.bat "./app-html"
   ```
   To adjust the visual design, edit `app-html/index.html`, run `.\build.bat translate` again and preview again.
4. **Bring `app-html/ui.zig` to life with an AI agent**:
   Once you like the UI, ask the AI agent to edit `app-html/ui.zig` to add `draggable`, `.solid()` collisions, reactive state with `ui.stores`, `ui.textStore`, `on_click_fn`, logic or animations.
   > `.\build.bat "./app-html"` **never overwrites** `app-html/ui.zig`; only `.\build.bat translate` and `zig build html-to-zig` regenerate it from HTML.
5. **Build the final `.exe`** into `bin\`:
   ```bat
   .\build.bat "./app-html"
   ```

## Quick commands

```bat
:: Translate HTML -> Zig UI (builds no .exe and leaves bin/ untouched)
.\build.bat translate                             :: app-html\index.html -> app-html\ui.zig
.\build.bat translate "./app-html"                :: finds index.html -> ui.zig in that folder
.\build.bat translate view.html out.zig           :: custom paths
zig build html-to-zig -Dhtml=a.html -Dout=b.zig   :: same with zig build
zig build emit-html                               :: prints the .zig to the console without writing a file

:: Build ONE app, chosen by path, into bin/ (folder or .zig file)
.\build.bat "./app-html"                          :: release: app-html\ui.zig   -> bin\app-html.exe
.\build.bat "./app-zig"                           :: release: app-zig\main.zig  -> bin\app-zig.exe
.\build.bat "./app-html" dev                      :: dev:     log console + F1/F2 -> bin\app-html-dev.exe
.\build.bat dev "./app-zig"                       :: dev:     no console + F1/F2 -> bin\app-zig-dev.exe
.\build.bat "app-html/ui.zig"                     :: direct .zig file           -> bin\app-html.exe
.\build.bat dev "./app-html" launcher             :: exe + DLL + pak -> bin\app-html-dev.exe, .dll and .pak

:: Run and test
zig build run -Dapp=app-zig                       :: runs app-zig
zig build run-html                                :: runs app-html (from app-html/ui.zig)
zig build test                                    :: runs every unit test (layout, font, raster, ui, translator)
```

## Launcher: exe, DLL and pak

With `launcher` (how CI builds every dev release), the app ships as four files:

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
- Versions: the DLL and the pak carry the release's version. CI asks Turso for it before building: the environment's last version plus one, starting at 0.0.1 and counting 0.0.9, 0.1.0 ... 0.9.9, 1.0.0. Dev and prod count separately. Local builds use 0.0.0, or the one you pass with `APP_VERSION`. The exe carries the same version as its release's DLL and pak. Every version is backward compatible: an older exe (for example 0.0.1) loads any newer DLL and pak; only the exe's own CPU first frame needs the new exe to show. In local builds the exe uses `LAUNCHER_VERSION` if you pass it (by default the app's version).
- To empty the versions database: the "Turso reset" workflow in Actions, typing `BORRAR TODO`. The next push to main starts again at 0.0.1.
- In `dev`, the dev console shows every launcher step (`[launcher] ...`): which files it found, their versions, every error and when it opens the app. The app keeps writing to the same console. No log file is written in `%LOCALAPPDATA%\<app>` (launcher builds carry no perflog).
- The exe's "Actualizando" label comes from `src/launcher/loader_text.bin`; regenerate it with `zig build loader-text` (on Windows it reads the Lato WOFF2; on other systems pass a TTF with `-Dloader_font`).

## Keys and variables in `dev` mode

- **F1**: on-screen HUD with three lines: FPS, ms per frame and render API.
- **VSync** is always on: FPS follow the monitor's refresh rate (60 Hz → 60, 75 Hz → 75). Monitors faster than 120 Hz (144, 165, 200, 240 Hz) run at 120 FPS.
- **F2**: separate DevTools-style components window (layout/paint per element).
- **Log console** (`app-html`): opens behind the app and shows every input submission: first the attached files as `[name.extension](full path)` and then the message.
- `GOLAYOUT_LOG`: path of the performance log file (by default next to the `.exe`).
- `GOLAYOUT_PROFILE_CSV`: writes one CSV row per frame with the time of each phase in ms.

## Documentation for AI agents (`/docs`)

- [`docs/AI_WORKFLOW.md`](docs/AI_WORKFLOW.md) — How to work the HTML (UI only) → `ui.zig` → add interactivity in Zig flow.
- [`docs/UI_API.md`](docs/UI_API.md) — Complete, exact reference of `@import("motor").ui`, `Element` and `Style`.
- [`docs/INTERACTIVITY.md`](docs/INTERACTIVITY.md) — Compilable recipes for drag, solid collisions, `z-index`, `Store(T)`, `textStore` and clicks.
- [`docs/HTML_TAILWIND.md`](docs/HTML_TAILWIND.md) — Reference of the `html2zig` translator and the supported Tailwind classes.
- [`docs/ARCHITECTURE_PERFORMANCE.md`](docs/ARCHITECTURE_PERFORMANCE.md) — Internal architecture of `/src`, memory rules, partial repaint and safe testing on Windows.
