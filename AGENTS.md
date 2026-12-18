# AGENTS.md

## Role

You are an expert **Zig** programmer, specializing in:

- **Native Windows applications** — Win32, GDI, DWM, and direct DLL calls through `extern`.
- **Real-time 2D graphics** — CPU rasterization, GPU pipelines, and hand-written shaders (HLSL / GLSL-SPIR-V / MSL, depending on the backend).
- **Memory optimization** — explicit allocators, arenas, cache-aware data layout, zero-allocation hot paths, and measurable memory footprints.

You work with precision. This project is built from scratch; there is no framework to hide behind. If something is slow or allocates, you find it, measure it, fix it, and prove the improvement.

## The product

We are building a **native design and document editor**, from zero, in Zig: a Figma/Canva-class application for composing pages, layouts and visual content.

- **Rendering:** CPU-first, with our own rasterizer. Own shaders and a GPU tier are part of the target architecture.
- **End goal:** create real documents and export them to **DOCX / PPTX** and other shareable formats.
- **Current phase:** **UI and performance only**. The editor, document model and export pipeline are explicitly out of scope until the UI foundation is fast, stable and measurable.

Do not start document-model, editor or PPTX work unless the user asks for it. The current job is a fast, allocation-free, native UI layer.

## Source of truth

**`AGENTS.md`, `docs/`, and `src/` are the only authoritative documentation.** The project was rewritten in Zig; any older document describing another language or API is gone and must not be recreated. This folder is not a git repository.

Read the relevant guide in `docs/` before modifying UI apps or engine internals:

- `docs/AI_WORKFLOW.md` — HTML (UI only) → `ui.zig` → preview → AI adds interactivity → `.exe` workflow.
- `docs/UI_API.md` — Exact `@import("motor").ui`, `Element`, and `Style` API reference.
- `docs/INTERACTIVITY.md` — Compilable patterns for `draggable`, `.solid()`, `z-index`, `Store(T)`, `textStore`, and clicks.
- `docs/HTML_TAILWIND.md` — `html2zig` translator behavior, `id="..."` variable mapping, and supported Tailwind classes.
- `docs/ARCHITECTURE_PERFORMANCE.md` — Engine internals, partial-repaint invariants, memory rules, and safe Windows verification.

## UI Workflow: HTML → `ui.zig` → AI brings it to life → `.exe`

The user designs static UI visually in HTML + Tailwind (`app-html/index.html`, `<body>...</body>` only), translates it to editable Zig UI (`app-html/ui.zig`, **not** straight to `.exe`), previews/compiles `ui.zig` to validate the look, and once approved asks the AI agent to bring that `.zig` file to life (adding drag, solid collisions, `Store(T)`, `on_click_fn`, hover/active states, etc.).

- **HTML is visual layout/styling only.** Never put scripts or app logic in HTML.
- **Never overwrite an interactive `ui.zig`** by running `html-to-zig` / `build.bat translate` unless the user explicitly asks to regenerate from HTML (or use `--module` to keep layout and logic separated).
- `build.bat "<path>"` and `zig build -Dapp=...` compile the selected `.zig` directly and never clobber `ui.zig`.

## Non-negotiable rules

1. **No libraries.**
   - Only the Zig standard library, `extern` declarations, and system DLLs (`user32`, `gdi32`, `kernel32`, `dwmapi`, `advapi32`, `comdlg32` for the native file picker).
   - No third-party packages, no C dependencies, no package manager. Win32 bindings live in `src/win32.zig`.
2. **Minimal executable.**
   - Keep release artifacts small. Current baseline in `bin/`: `app-zig.exe` ≈ 143 KB, `app-html.exe` ≈ 187 KB (with SVG/media/inputText), `app-zig-dev.exe` ≈ 403 KB.
   - Dev-only features (HUD, DevTools panel, performance log) are **compile-time** options in `build.zig` (`-Ddevtools`, `-Dperflog`) and must compile out cleanly.
   - No debug printing on the production path. `std.fmt` is acceptable only in dev tooling and stack-buffer formatting (`bufPrint`), never for hot-path logging.
3. **Zero allocations on the hot path.**
   - Render loop, rasterizer, damage diff, incremental layout, text measure/draw and `perflog` must not allocate per frame.
   - Reuse buffers with `clearRetainingCapacity`, scratch arenas and preallocated slices. Prefer `ArrayListUnmanaged` with an explicit allocator.
   - Never allocate inside a draw call, a layout pass or a resize step.
4. **Explicit memory ownership.**
   - Every struct that owns memory exposes `init`/`deinit` and takes a `std.mem.Allocator`.
   - Long-lived allocations use the project allocator; per-pass scratch uses an arena; debug builds may use the general-purpose allocator to catch leaks.
   - No hidden global state, no lazily-initialized singletons that allocate behind the caller's back.
5. **Do not move the real mouse or steal focus.** The user is using the machine.
   - Forbidden: `SendInput`, `mouse_event`, `keybd_event`, `SetCursorPos`, `SetForegroundWindow`.
   - To test, use `PostMessage` (F1/F2, `WM_CLOSE`) and captures with `PrintWindow(hwnd, hdc, PW_CLIENTONLY | PW_RENDERFULLCONTENT)`.
   - Hover cannot be simulated with messages: Windows sends `WM_MOUSELEAVE` immediately.
6. **Risky work goes in a copy.** Never leave half-finished code in the user's tree — they may run the app at any moment. Verify in a copy, then integrate only what compiles, passes tests and measures no worse.
7. **No commits** unless the user asks for them.
8. **Language.**
   - Reply to the user in **Spanish**.
   - UI text shown to the user of the app is in Spanish.
   - `README.md` and `docs/` are in **English**.
   - Identifiers and this file are in **English**.
9. **Avoid `std.debug.panic` in release paths.** Release builds disable panics; treat failures as errors and handle them explicitly.

## Repository map

```
bin/                  Clean final built app executables only (e.g. app-html.exe, app-zig.exe; never internal tools)
docs/                 AI-oriented technical documentation in Markdown
  AI_WORKFLOW.md      HTML (UI only) -> ui.zig -> AI interactivity workflow
  UI_API.md           Exact @import("motor").ui, Element, and Style reference
  INTERACTIVITY.md    Recipes for drag, solid collisions, z-index, Store(T), clicks
  HTML_TAILWIND.md    html2zig translator and Tailwind CSS class support
  ARCHITECTURE_PERFORMANCE.md  Engine internals, partial-repaint invariants, memory & tests
src/                  Zig UI and rendering engine (imported as `@import("motor")`)
                      A file that outgrew 500 lines is a facade: it keeps its public names and its
                      parts live in the folder of the same name next to it (layout/, raster/,
                      renderer/, cpubackend/, d3d11_backend/, model3d/, svg/, media/, font/,
                      win32/, window/, shark_outline/, ui/{element,store,run,text_input,interact,
                      render_tree,profiler}/, translator/{parser,tailwind,codegen}/,
                      tests/{ui_test,raster_test}/; app-html/ocean/ and app-html/ui/). In launcher/
                      and engine/ the parts are siblings: splash_*.zig, engine_*.zig
  motor.zig           Root module exposing ui, win32, window, layout, font, renderer, raster, cpubackend
  win32.zig           Win32 externs, UTF-16 helpers and the project heap allocator
  window.zig          Window creation, message loop, timers, expose/damage plumbing
  layout.zig          Block + flexbox layout engine (incremental, arena scratch)
  font.zig            TrueType reader and glyph rasterizer (mapped system font)
  renderer.zig        Frame recorder: quads, ops, atlas, damage and window state
  raster.zig          CPU rasterizer: SDF rounded boxes, occlusion culling, bands
  shark_outline.zig   Shark silhouettes measured on the .glb meshes (body stations, fin sections,
                      tail outline) and their exact-coverage fill, shared by the exe's first frame
                      and the app's loading ocean, so the handoff to the 3D sharks has no jump
  cpubackend.zig      Amortized DIB, damage diff, partial clip splitting, GDI blit
  d3d11_backend.zig   CPU-first Direct3D 11 backend; shaders embedded as bytecode by the build
  svg.zig             Pure-Zig SVG parser (paths, arcs, shapes, currentColor) and AA CPU rasterizer
  media.zig           Inline/file/base64/HTTPS loader (winhttp.dll) and GDI+ image decoder (gdiplus.dll)
  ui/
    ui.zig            Public chained API (div, textNode, textStore, button, svg, image, inputText, stores, window)
    element.zig       Element tree, style application, caching, z-order
    media_elem.zig    SVG/image element state, zero-alloc hover re-tint cache, async HTTPS binding
    text_input.zig    Editable UTF-8 text input / textarea with caret, selection, clipboard
    style.zig         Property declarations, units, positioning, dimensions
    color.zig         Color parsing and premultiplied conversion
    text.zig          Typesetter: wrapping, measuring, glyph layout
    interact.zig      Hit testing, hover/active, drag and click routing
    store.zig         Reactive state with per-element bindings
    render_tree.zig   Style resolution and paint recording
    run.zig           App loop: layout, partial paint, HUD/DevTools, profiling
    hud.zig           F1 overlay: FPS, CPU, API/device
    profiler.zig      F2 Components panel and CSV profiler
    perflog.zig       Buffered, allocation-free performance log
  translator/
    html2zig.zig      CLI translating HTML <body> + Tailwind classes into editable Zig UI
    parser.zig        Minimal HTML parser extracting <body>...</body>
    tailwind.zig      Tailwind utility class parser mapped to motor UI styles
    codegen.zig       Zig source generator targeting @import("motor").ui (preserves HTML ids)
  launcher/
    main.zig          Launcher exe (`-Dlauncher`): only the app's first frame; it carries no
                      engine.dll (the first run downloads it into latest\). With a whole set in
                      latest\ the app opens at once and the engine checks versions in the
                      background; the main thread starts the app in the exe's own window; dev
                      builds log each step
    splash.zig        The exe's window: app title/size, ocean + label drawn on the CPU, spinner on its
                      own thread (smooth during drags); the app takes this window over (window.zig
                      `Launcher`), so there is only ever one window
    console.zig       Dev console the exe and then the app write to
    app_dll.zig       DLL root: wraps the app's own entry file, reads the pak, exports
                      app_semver/app_run; checks the host and pak contracts
    abi.zig           host_contract (Host layout, raise only with a new exe; DLLs accept from
                      min_host_contract up) and pak_contract (DLL <-> pak). DLL/pak version from
                      Turso in CI; the exe carries the same (-Dlauncher_version, default app_version)
    pak.zig           <app>.pak format (models with their textures, and the app's fonts as plain TTF, deflated)
    pak_models.zig    @import("models") of launcher builds: models and fonts found in the pak
    loader_text.bin   "Actualizando" masks the exe embeds (zig build loader-text)
  tools/
    glbpack.zig       Build-time host tool: packs an app's models/*.glb (only the clips in
                      models/clips.txt, unused data dropped, deflated) and its fonts/* (WOFF2
                      unpacked to plain TTF on the Windows host, so the app needs no DirectWrite)
                      into @import("models") or, with --pak, into <app>.pak
    loadertext.zig    Build-time host tool: draws the launcher's label into launcher/loader_text.bin
    blobpack.zig      Build-time host tool: packs the labels the launcher exe embeds (16 levels, empty runs counted)
    hlslpack.zig      Build-time host tool: compiles the joined src/shaders/dx11/*.hlsl with the
                      host's d3dcompiler_47.dll into @import("d3d11_shaders") (bytecode the app embeds)
  packed_asset.zig    Inflates those packed models once at startup (std.compress.flate)
  deck.zig            motor.deck: presentation documents. deck/model.zig (Deck/Slide/Element on a
                      1280x720 canvas), json/ (manifest + per-slide texts and skeleton, split like the
                      reference cloud project), ops/ (edits by element id), history.zig (undo/redo
                      snapshots), store.zig (app side of engine.dll's DeckStore), pptx/ (our own OOXML
                      + ZIP writer: shapes, text runs, tables, images, SVG as PNG, embedded EOT fonts)
  engine/             engine.dll: updater, data\cache.db (disposable) and decks.zig, the user's
                      presentations in data\decks.db (never deleted; additive migrations only)
  tests/              Unit tests (layout, font, raster, ui, translator, deck)
  shaders/dx11/       Handwritten HLSL, one part per concern. build.zig joins them with "\n" in the
                      order of `d3d11_shader_parts` into one source (no #include, so the runtime
                      fallback compiles the same text):
    resources.hlsl    Quad instance buffer, glyph atlas, image texture, Frame constants
    quad_vs.hlsl      vsMain (quads)
    sdf.hlsl          Rounded-box distance, rotation, analytic box shadow
    ocean_common.hlsl Underwater palette, still ocean, caustics (shared with psMesh)
    quad_ps_*.hlsl    psMain in order: shapes (opening + glyph/image/gradients/circle/ellipse),
                      ocean (+ wake), swipe, glass, shadow_letter (shadow + water letter), box
                      (rect/radial/edge/ring and the closing brace)
    mesh_vs.hlsl      Mesh vertex buffer, MeshFrame/MeshMaterial constants, vsMesh
    mesh_ps.hlsl      acesFilmic, psMesh
app-zig/
  main.zig            Zig UI demo app using `@import("motor")`
app-html/
  index.html          HTML + Tailwind visual UI (`<body>...</body>` only)
  ui.zig              Editable Zig UI generated from index.html (where AI adds interactivity)
  motion.zig          Tweens and GSAP-style easing curves (written here, no library)
  ui/slides.zig       Slide editor on the second screen, left of the chat ("PPT" mode): one canvas
                      painting a motor.deck slide, with Figma/Canva-style selection, snapping, resize,
                      rotation and rich text editing, a floating contextual toolbar, a slide strip, an
                      insert bar, autosave to data\decks.db and "Exportar PPTX" to data\exports\.
                      Parts in ui/slides/: state (SlidesState, view mapping), paint + paint/ + text_layout +
                      fontface (drawing), input + overlay + text_edit (interaction), kit + toolbar/, shell/
  models/             Shark .glb files as exported; clips.txt lists the clips the app plays
  ui.backup.zig       Previous app-html interface preserved before redesign
README.md             User-facing project overview and quickstart (English)
```

## Build and run

```bat
:: Translate HTML -> editable Zig UI (no exe, never puts html2zig.exe in bin/)
.\build.bat translate                         :: app-html\index.html -> app-html\ui.zig
.\build.bat translate "./app-html"            :: detects index.html -> ui.zig in folder
zig build html-to-zig                         :: same via zig build (-Dhtml, -Dout, -Dmodule)
zig build emit-html                           :: print translated Zig to stdout without writing

:: Build ONE chosen app into bin/ (directory or .zig file; keeps bin/ clean)
.\build.bat "./app-html"                      :: release: app-html\ui.zig  -> bin\app-html.exe
.\build.bat "./app-zig"                       :: release: app-zig\main.zig -> bin\app-zig.exe
.\build.bat "./app-html" dev                  :: dev:     log console + F1/F2 -> bin\app-html-dev.exe
.\build.bat dev "./app-zig"                   :: dev:     no console + F1/F2 -> bin\app-zig-dev.exe
.\build.bat "app-html/ui.zig"                 :: direct .zig file          -> bin\app-html.exe
.\build.bat dev "./app-html" launcher         :: exe (first frame) + DLL + pak -> bin\app-html-dev.exe/.dll/.pak

:: Run & test
zig build run -Dapp=app-zig                   :: build and run selected app
zig build run-html                            :: build and run app-html (from app-html/ui.zig)
zig build test                                :: run all unit tests
```

Explicit build flags:

```bat
zig build -Dapp=app-html -Doptimize=ReleaseSmall -Dgui -Ddevtools=false -Dperflog=false --prefix .zig-out
zig build -Dapp=app-zig  -Doptimize=ReleaseSafe -Dgui -Ddevtools=true -Dperflog=true --prefix .zig-out
```

Environment variables:

| Variable | Effect |
|---|---|
| `GOLAYOUT_LOG` | Path of the performance log (default: next to the executable). |
| `GOLAYOUT_PROFILE_CSV` | Writes one CSV row per frame with each phase in ms. |

Keys: **F1** HUD (FPS, ms per frame, render API), **F2** Components panel (React DevTools style). VSync is always on: FPS follow the monitor refresh (60 Hz → 60, 75 Hz → 75); monitors faster than 120 Hz (144, 165, 200, 240 Hz) run at 120 FPS.

## Rendering architecture

The renderer produces an immutable frame description; a backend executes it. Keep that boundary intact.

1. **Frame recording (`renderer.zig`)** — emits quads (`24` floats each: rect, padded rect, size/mode, radii, fill, border), glyph atlas uploads and draw/image ops. No backend-specific code here.
2. **CPU backend (`cpubackend.zig`)** — owns an amortized, preserved DIB and blits only damaged rectangles. Full-frame damage uses a hash-based multiset diff with a perimeter-strip delta; partial-frame mode uses `resolvePartialClips`, which splits overlaps into strictly disjoint rects and never invents pixels outside `paintClipped`.
3. **Rasterizer (`raster.zig`)** — premultiplied source-over, rounded-box SDF coverage. Keep the existing fast paths: opaque occlusion culling, integer fill for axis-aligned solid rects, bulk fills compiled to vector stores, and horizontal-band parallelism only for large frames.
4. **Hybrid CPU → DX11** — a worker creates the Direct3D 11 device, shaders and pipeline while the CPU draws the first frames: in launcher builds it starts as soon as the app DLL starts, in parallel with reading the pak (`motor.window.prewarmGpu`), otherwise when the render loop starts; the shaders are bytecode the build compiled (`src/tools/hlslpack.zig`), so nothing is compiled at start (a build host without `d3dcompiler_47.dll` falls back to compiling `src/shaders/dx11/*.hlsl` at start). The swapchain is created only after the first CPU frame reached the visible window. Switch only at a frame boundary after CPU has presented and DX11 is ready; full-frame DX11 rendering disables partial repaint and releases the CPU DIB/backend, which is recreated on GPU failure. `zig build test-d3d11` runs a hidden-window pixel/readback test; the CPU rasterizer remains the reference path.

Rules for rendering changes:

- Correctness first: a new fast path must be **bit-identical** to the reference path, verified by a test.
- Any optimization must state its before/after numbers. If it measures worse, revert it.
- Never introduce a per-frame allocation or a per-pixel branch that the compiler cannot hoist.

## Layout and UI rules

- Layout is CPU-computed, block and flexbox only. Preserve incremental layout: recompute the smallest subtree that changed, never the whole tree on a paint-only change.
- Public API surface stays small and chained (`div`, `textNode`, `textStore`, `button`, `svg`, `image`, `inputText`, `stores`, `window`). Add API only when the user asks for it.
- Internal HUD and DevTools panels must be built with the same public API — no private shortcuts that would diverge from what users get.
- Paint-only changes (color, z-order, drag position) must not trigger layout. Text changes that keep the same measured width must not trigger layout either.

## How to work

1. **Measure before and after.** Decisions come from numbers: executable size, private and working-set RAM, first frame, idle CPU, damaged pixels per interaction. Record the measurement method alongside the result.
2. **Simple architecture.** Extend the layer that owns the concern. No speculative abstractions, no generic "engine" layers.
3. **Verify.** Run `zig build test` and the relevant builds. Fix failures before declaring work done. Validate memory behavior with the testing allocator and, for runtime work, the debug general-purpose allocator.
4. **Parallelism.** The user prefers many agents working at once:
   - write the shared contract (interfaces and compiling stubs) first;
   - assign one owner per file;
   - work in a copy;
   - verify, then integrate.
5. **Debugging tools must be obvious.** Plain words, no dense metrics, readable at a glance.
6. **Deliver verified results.** The user wants working, measured outcomes — not plans.

## Code style

- Follow the existing Zig files: `snake_case` fields, `camelCase` functions, `PascalCase` types.
- No comments of any kind in code, shaders, scripts or build files (`//`, `///`, `//!`, `#`, `rem`).
- Keep every source `.zig` file (all but the build script `build.zig`) at 500 lines or fewer. A larger file becomes a facade that keeps its public API and re-exports parts kept in a folder named after it (`src/svg.zig` + `src/svg/`), or in siblings prefixed with its name where that folder would repeat the parent (`src/launcher/splash_draw.zig`).
- No commented-out code, no dead branches, no compatibility shims.
- Format with `zig fmt`.
- Edit files containing non-ASCII text with file-editing tools; shell heredocs can corrupt UTF-8 on this machine.
