# Engine architecture, performance and testing (`/src`)

Internal reference for AI agents that need to change the engine or diagnose rendering, layout or memory bugs.

## Module map of `/src`

Every file that outgrew 500 lines is a facade: it keeps its public names and its parts live in the folder of the same name next to it (for example `layout.zig` + `layout/`, `ui/element.zig` + `ui/element/`).

```text
src/
  motor.zig           Root module exported as `@import("motor")`
  win32.zig           Win32 extern declarations, UTF-16 helpers and `heap_allocator`
  window.zig          Win32 window, message loop + dedicated render thread (0% CPU when idle)
  layout.zig          CSS block + flexbox engine (incremental, arena scratch, `moveAbsolute`)
  font.zig            TrueType (TTF) reader and glyph rasterizer (memory-mapped font)
                      font/fallback.zig: when the cmap has no glyph, `Font.glyphIndex` maps NBSP and
                      other spaces to a space, full-width ASCII to ASCII, typographic marks and emoji to
                      ASCII lookalikes, and zero-width characters to `Font.no_glyph` (advance 0, no bitmap);
                      `.notdef` (0) is the last resort. Measure and draw share `glyphIndex`, so wrapping matches.
  renderer.zig        Immutable frame recorder: quads (24 f32), ops, atlas, partial clips
  raster.zig          CPU rasterizer: SDF rounded corners, occlusion culling, parallel bands
  cpubackend.zig      Amortized DIB (1.25x growth aligned to 256), multiset diff and partial BitBlt
  d3d11_backend.zig   Direct3D 11 backend: swapchain, buffers, atlas, images and fallback
  ui/
    ui.zig            Public chained API
    element.zig       Element tree, base/hover/active/collide styles, paint caches and z-order
    style.zig         `Style` union, units (`px`, `pct`, `vw`, `vh`) and how they apply to `Props`
    color.zig         Color parsing and premultiplication
    text.zig          Typesetter: word splitting, wrapping and a per-element quad cache. Glyphs of UI
                      text (`drawRun`, `drawLineClipped`, `drawRunClipped`) are placed with
                      quarter-pixel positioning (`subpixel`, `cachedSmooth`), so letters keep Lato's
                      own spacing; a word longer than the line is broken by character when drawn, so
                      a definite available width never makes its box wider than the room
    interact.zig      Hit testing (reverse paint order with z-index), hover/active, drag and collisions
    store.zig         Thread-safe `Store(T)` and the dirty-bindings queue
    render_tree.zig   Inherited text resolution, `vis_bounds`, `paint` and `paintClipped`
    run.zig           App loops: incremental layout, partial clips, HUD, separate DevTools and perflog
    hud.zig           F1 overlay (compiled out with `-Ddevtools=false`)
    profiler.zig      F2 components window and CSV profiler (compiled out with `-Ddevtools=false`)
    perflog.zig       Buffered, allocation-free log (compiled out with `-Dperflog=false`)
  translator/         HTML `<body>` + Tailwind -> `.zig` UI translator (`html2zig`)
  tests/              Unit tests (layout, font, raster, ui, translator)
  shaders/dx11/       Hand-written HLSL, one part per concern; build.zig joins them in order
```

## Rendering boundary and critical invariants

1. **Backend-agnostic renderer (`renderer.zig`)**:
   - It only records quads (`24` floats: rect, padded rect, size/mode, radii, premultiplied fill, premultiplied border), glyph atlas uploads and ops.
   - The CPU backend (`cpubackend.zig` + `raster.zig`) keeps partial repaint and is the reference; DX11 (`d3d11_backend.zig`) consumes the same frame with our own HLSL shaders.
   - GPU-only modes (the CPU rasterizer skips them): 12 (`mode_wake`), 15 (`mode_water_letter`) and 16 (`panSwipe`/`panSwipeLight`, the camera pan swipe). The `.backdrop` op copies the back buffer into a texture and draws a quad that samples it (glass, mode 13, and the swipe's image pass: motion blur with 10 samples, water swell, a lens wave that bends the picture as the light sheet passes, chromatic fringes, vignette). The swipe's light pass (marine snow trails at three depths, bubbles, caustic ribbons and the light sheet) is added with alpha 0 over what is already drawn, with no copy (test `DX11 pan swipe smears the picture drawn before it along the pan`). Mode 15 (`waterLetterPulse`, the ripple of each typed letter) receives the clipped quad's edges in `radii` and fades out near them, so it leaves no straight cuts (test `DX11 typed-letter ripple shows a ring, fades at the cut edge and ends clean`).
   - The edge glow (`edgeGlow`, mode 4) only lights a `ring_width` ring along the edge: on every row the rasterizer skips the interior where its opacity is exactly 0. It must stay bit-identical to evaluating every pixel (test `edge glow skips only the dark interior` in `src/tests/raster_test/edge_glow_test.zig`).
   - SVG fills (`src/svg/raster.zig`) take 16 samples per pixel. Each sample row finds where the edges cross it once (skipping subpaths whose rows it misses), sorts the crossings and sweeps the row, instead of testing every edge at every sample: a 600 px QR code drawn as one path went from 27 s to 0.2 s. It must stay bit-identical to the reference fill (test `the scanline fill matches the reference fill bit for bit`); a shape too large for its fixed buffers uses the reference fill.
2. **Hybrid CPU → DX11 startup**:
   - The window stays hidden until the CPU renders the first frame. Then it is shown and repainted from the DIB on `WM_PAINT`; only then is the DX11 swap chain created. The device, its shaders (bytecode compiled at build time from `src/shaders/dx11/*.hlsl`, or the same source compiled at start when the build host had no `d3dcompiler_47.dll`) and the pipeline are created earlier by a worker: in launcher builds it starts with the app DLL, in parallel with reading the pak (`src/window/gpu_prewarm.zig`); otherwise it starts with the render loop.
   - The switch happens at a frame boundary, only after the first CPU frame is confirmed and DX11 is available. Switching or resetting the atlas requests a full repaint. If it fails, the window goes back to the CPU backend.
   - The runtime and the HLSL compiler are loaded from System32; the compiler is unloaded after the shaders are compiled. After the first DX11 present the CPU DIB/backend is released, and it is rebuilt only if the GPU fails. The atlas is never cleared in bulk: only regions uploaded in the frame are sampled. Every draw sets the base quad in the cbuffer because `SV_InstanceID` restarts at zero on each call. `zig build test-d3d11` checks the pixels of quad and image batches, plus init/resize, with a hidden window.
   - **Live resize (corner/edge):** DWM stretches the previous frame until the new client is presented, and Windows also copies the old bits to the new size (`SWP_NOCOPYBITS` in `WM_WINDOWPOSCHANGING` prevents that). During `WM_ENTERSIZEMOVE` the window thread does not return from `WM_SIZE` until the render thread presents that size (50 ms timeout). In that stretch the DX11 present uses interval 0, there is no `DwmFlush`, and the swap chain is flip-discard with `DXGI_SCALING_NONE` (if that fails, it falls back to the legacy bitblt). A frame whose size no longer matches the client is not presented.
   - **Frame pacing (`window/pacing.zig`, `FramePacer`):** while a window of the process itself is in the foreground (the app, F2 or its dialogs), frames follow the monitor refresh up to 120 FPS (`targetHz`: 60 Hz → 60, 75 Hz → 75, 144/165/200/240 Hz → 120); with another program in focus the app runs at 30 FPS and keeps animating. On DX11 every present waits for the vertical blank (`Present(1)`). Up to 120 Hz the frame-latency waitable object of the swap chain sets the pace; above 120 Hz the waitable timer first holds the frame to 1/120 s and then the swap chain waits for the next refresh. The CPU backend and the background are paced by the timer alone. Measured with `GOLAYOUT_PROFILE_CSV` on a hidden desktop: 120.0 → 30.0 FPS and CPU from 10.9% → 2.3–3.3% of one core in the background.
3. **Partial repaint invariant (`run.zig` + `cpubackend.zig`)**:
   - When `rr.partial == true`, `rt.paintClipped` only emits quads that intersect `app.logical_clips`.
   - **Inviolable rule**: the backend can **never** grow `rr.partial_clips` with wasted area or collapse them into one global bounding box (that is what `cpubackend.resolvePartialClips` is for: it only merges with `waste == 0` and splits overlaps into strictly disjoint rectangles).
   - Also, `run.zig` computes `toDevClips` (`@floor`/`@ceil`) **before** `rt.paintClipped` and aligns `logical_clips` with `fromDevClips`, which guarantees exact parity even at 125%/150% DPI.
   - Any change on this path must stay **bit-identical** to full-frame painting (checked by the test `partial drag repaint is bit-identical to full-frame reference across diagonal moves` in `src/tests/ui_test/paint_order_test.zig`).
4. **Incremental layout (`layout.zig` + `element.zig`)**:
   - *Paint-only* changes (color, z-order, outline, drag `moveTo`) must not trigger a relayout.
   - Text changes that keep the measured width must not trigger a relayout.
   - An in-place relayout (`computeSubtree`, `computeFlexTailItem`) also repositions the `absolute`/`fixed` descendants of the subtree: every node keeps in `oof_cb`/`oof_viewport` the containing block of its absolute children (noted by the out-of-flow pass), and the relayout repeats that pass from the subtree's root. Without it, an absolute element revealed by going from `display: none` to visible stayed at 0×0 until the next resize (test `subtree relayout lays out absolute descendants revealed from display none`).
   - F2 opens a second `App`/`HWND` with its own renderer and interactions. Each tree routes its `Store` bindings to its own queue; the frame callback is serialized while `layout` and `element.viewW/viewH` are still shared state. The inspector thread is closed and joined before the shared tree is released.
5. **Zero allocations on the hot path**:
   - `clearRetainingCapacity`, scratch arenas in `layout.zig` and preallocated buffers in `App`, `Backend`, `Raster` and `PerfLog`.
   - Never allocate in `draw`, `paint`, `raster`, `diff` or `perflog`.

## Memory and binary size policy

- **Release (`ReleaseSmall -Dgui -Ddevtools=false -Dperflog=false`)**:
  - Uses `w.heap_allocator` (Win32 `GetProcessHeap`), no console, `strip = true`, `unwind_tables = .none`, `omit_frame_pointer = true`, `error_tracing = false`, `std.debug.no_panic`.
  - Keep the release `SharkO.exe` around ~120–130 KB.
- **Debug / tests**:
  - The app (`src/app`) uses `GeneralPurposeAllocator` in `.Debug` mode (it panics on leaks at exit).
  - Every unit test uses `std.testing.allocator` to guarantee zero leaks on every change.

## Safe verification and visual testing on Windows

- All builds and tests run in GitHub Actions on Windows runners (`.github/workflows/branch-ci.yml` for every branch), never on the developer's PC. Visual smoke runs, when a task needs pictures, go in their own `ci-smoke-<task>` branch; the runner draws at a few FPS, so UI clicks there need a hold of about 450 ms, and pictures can be printed into the log as base64 when the artifacts cannot be downloaded.
- Moving the real cursor or stealing the user's focus is **forbidden** (`SendInput`, `mouse_event`, `keybd_event`, `SetCursorPos`, `SetForegroundWindow`).
- For automated window tests:
  - Launch the `.exe` and find its visible `HWND` by PID (`EnumWindows` + `GetWindowThreadProcessId` + `IsWindowVisible`).
  - Capture its client area with `PrintWindow(hwnd, hdc, PW_CLIENTONLY | PW_RENDERFULLCONTENT)` (`flags = 3`).
  - Send keys or close only with `PostMessage` (F1/F2, `WM_CLOSE = 0x0010`).
- For deterministic tests of dragging, collisions, z-index or partial repaint: use the unit tests in `src/tests/ui_test/`, driving `interact.Interaction` + `raster.Raster` over `[]u32` buffers and comparing bit for bit against the reference frame.
