# Arquitectura del motor, rendimiento y pruebas (`/src`)

Referencia interna para agentes de IA que necesiten modificar el motor o diagnosticar bugs de renderizado, layout o memoria.

## Mapa de módulos en `/src`

```text
src/
  motor.zig           Módulo raíz exportado como `@import("motor")`
  win32.zig           Declaraciones extern de Win32, helpers UTF-16 y `heap_allocator`
  window.zig          Ventana Win32, loop de mensajes + hilo dedicado de render (0% CPU en reposo)
  layout.zig          Motor CSS block + flexbox (incremental, arena scratch, `moveAbsolute`)
  font.zig            Lector TrueType (TTF) y rasterizador de glifos (fuente mapeada con mmap)
  renderer.zig        Grabador de frame inmutable: quads (24 f32), ops, atlas, partial clips
  raster.zig          Rasterizador CPU: SDF esquinas redondeadas, occlusion culling, bandas paralelas
  cpubackend.zig      DIB amortizado (crecimiento 1.25x alineado a 256), diff multiset y BitBlt parcial
  d3d11_backend.zig   Backend Direct3D 11: swapchain, buffers, atlas, imágenes y fallback
  ui/
    ui.zig            API pública encadenada
    element.zig       Árbol de elementos, estilos base/hover/active/collide, cachés de pintura y z-order
    style.zig         Unión `Style`, unidades (`px`, `pct`, `vw`, `vh`) y aplicación a `Props`
    color.zig         Parseo de colores y premultiplicación
    text.zig          Typesetter: partición por palabras, wrapping y caché de quads por elemento
    interact.zig      Hit-testing (orden inverso de pintura con z-index), hover/active, drag y colisiones
    store.zig         `Store(T)` thread-safe y cola de bindings sucios
    render_tree.zig   Resolución heredada de texto, `vis_bounds`, `paint` y `paintClipped`
    run.zig           Loops de aplicación: layout incremental, clips parciales, HUD, DevTools independiente y perflog
    hud.zig           Overlay F1 (se compila fuera con `-Ddevtools=false`)
    profiler.zig      Ventana F2 de componentes y profiler CSV (se compila fuera con `-Ddevtools=false`)
    perflog.zig       Log buffered sin asignaciones (se compila fuera con `-Dperflog=false`)
  translator/         Traductor HTML `<body>` + Tailwind -> `.zig` UI (`html2zig`)
  tests/              Tests unitarios (layout, font, raster, ui, translator)
  shaders/dx11/       Shaders HLSL propios, una parte por tema; build.zig las une en orden
```

## Frontera de renderizado e invariantes críticos

1. **Renderer agnóstico de backend (`renderer.zig`)**:
   - Solo graba quads (`24` floats: rect, padded rect, size/mode, radii, fill premult, border premult), subidas al atlas de glifos y ops.
   - El backend CPU (`cpubackend.zig` + `raster.zig`) conserva el repintado parcial y sirve de referencia; DX11 (`d3d11_backend.zig`) consume el mismo frame con shaders HLSL propios.
   - Modos solo-GPU (el rasterizador CPU los salta): 12 (`mode_wake`), 15 (`mode_water_letter`) y 16 (`panSwipe`/`panSwipeLight`, barrido del paneo de cámara). La op `.backdrop` copia el back buffer a una textura y dibuja un quad que la muestrea (vidrio, modo 13, y pasada de imagen del barrido: desenfoque de movimiento con 10 muestras, oleaje del agua, onda-lente que dobla la imagen al paso de la hoja de luz, franjas cromáticas, viñeta). La pasada de luz del barrido (estelas de nieve marina en tres profundidades, burbujas, cintas cáusticas y hoja de luz) se suma con alfa 0 sobre lo ya dibujado, sin copia (test `DX11 pan swipe smears the picture drawn before it along the pan`). El modo 15 (`waterLetterPulse`, onda de cada letra escrita) recibe en `radii` los bordes del quad recortado y se desvanece cerca de ellos, así no deja cortes rectos (test `DX11 typed-letter ripple shows a ring, fades at the cut edge and ends clean`).
   - El brillo de borde (`edgeGlow`, modo 4) solo ilumina un anillo de `ring_width` junto al borde: el rasterizador salta en cada fila el interior donde su opacidad es exactamente 0. Debe seguir siendo bit-idéntico a evaluar todos los píxeles (test `edge glow skips only the dark interior` en `src/tests/raster_test.zig`).
2. **Arranque híbrido CPU → DX11**:
   - La ventana permanece oculta hasta que el CPU renderiza el primer frame. Después se muestra y se repinta desde el DIB en respuesta a `WM_PAINT`; solo entonces un hilo crea el dispositivo/swapchain DX11 y compila `src/shaders/dx11/*.hlsl`.
   - El cambio ocurre en el límite de un frame solo después de confirmar el primer frame CPU y la disponibilidad de DX11. Cambiar/resetear el atlas solicita un repintado completo. Si falla, la ventana vuelve al backend CPU.
   - El runtime y el compilador HLSL se cargan desde System32; el compilador se descarga tras compilar los shaders. Tras el primer present DX11 se libera el DIB/backend CPU y se reconstruye solo si GPU falla. El atlas no se borra en bloque: solo se muestrean regiones subidas en el frame. Cada draw fija el quad base en el cbuffer porque `SV_InstanceID` vuelve a cero en cada llamada. `zig build test-d3d11` verifica píxeles de lotes de quads e imágenes, además de init/resize, con una ventana oculta.
   - **Resize en vivo (esquina/borde):** DWM estira el frame anterior hasta que el cliente nuevo está presentado, y Windows además copia los bits viejos al nuevo tamaño (`SWP_NOCOPYBITS` en `WM_WINDOWPOSCHANGING` lo impide). El hilo de ventana no vuelve de `WM_SIZE` durante `WM_ENTERSIZEMOVE` hasta que el hilo de render presenta ese tamaño (timeout 50 ms). En ese tramo el present DX11 va con intervalo 0, no hay `DwmFlush`, y el swap chain es flip-discard con `DXGI_SCALING_NONE` (si falla, cae al bitblt legacy). Un frame cuyo tamaño ya no coincide con el cliente no se presenta.
   - **Ritmo de frames (`window.zig`, `FramePacer`):** 120 FPS mientras una ventana del propio proceso está en primer plano (la app, F2 o sus diálogos) y 30 FPS cuando otro programa tiene el foco; la app sigue animando. Medido con `GOLAYOUT_PROFILE_CSV` en un escritorio oculto: 120,0 → 30,0 FPS y CPU de 10,9 % → 2,3–3,3 % de un núcleo en segundo plano.
3. **Invariante del repintado parcial (`run.zig` + `cpubackend.zig`)**:
   - Cuando `rr.partial == true`, `rt.paintClipped` solo emite quads que intersectan `app.logical_clips`.
   - **Regla inviolable**: el backend **nunca** puede expandir `rr.partial_clips` con área de desperdicio ni colapsarlos en una bounding box global (para eso existe `cpubackend.resolvePartialClips`, que solo fusiona con `waste == 0` y parte solapamientos en rectángulos estrictamente disjuntos).
   - Además, `run.zig` calcula `toDevClips` (`@floor`/`@ceil`) **antes** de `rt.paintClipped` y alinea `logical_clips` mediante `fromDevClips`, garantizando paridad exacta incluso en 125%/150% DPI.
   - Cualquier cambio en esta ruta debe permanecer **bit-idéntico** al pintado de frame completo (verificado por el test `partial drag repaint is bit-identical to full-frame reference across diagonal moves` en `src/tests/ui_test.zig`).
3. **Layout incremental (`layout.zig` + `element.zig`)**:
   - Cambios *paint-only* (color, z-order, outline, `moveTo` de drag) no deben disparar relayout.
   - Cambios de texto que conservan el ancho medido no deben disparar relayout.
   - Un relayout en sitio (`computeSubtree`, `computeFlexTailItem`) también recoloca los descendientes `absolute`/`fixed` del subárbol: cada nodo guarda en `oof_cb`/`oof_viewport` el bloque contenedor de sus hijos absolutos (lo anota la pasada out-of-flow), y el relayout repite esa pasada desde la raíz del subárbol. Sin ella, un elemento absoluto que aparece al pasar de `display: none` a visible se quedaba en 0×0 hasta el siguiente resize (test `subtree relayout lays out absolute descendants revealed from display none`).
   - F2 abre un segundo `App`/`HWND` con su propio renderer e interacciones. Cada árbol enruta sus `Store` bindings a una cola propia; el frame callback se serializa mientras `layout` y `element.viewW/viewH` sigan siendo estado compartido. El hilo inspector se cierra y se une antes de liberar el árbol compartido.
4. **Cero asignaciones en el hot path**:
   - `clearRetainingCapacity`, arenas scratch en `layout.zig` y buffers preasignados en `App`, `Backend`, `Raster` y `PerfLog`.
   - Nunca asignar en `draw`, `paint`, `raster`, `diff` o `perflog`.

## Política de memoria y tamaño de binario

- **Release (`ReleaseSmall -Dgui -Ddevtools=false -Dperflog=false`)**:
  - Usa `w.heap_allocator` (Win32 `GetProcessHeap`), sin consola, `strip = true`, `unwind_tables = .none`, `omit_frame_pointer = true`, `error_tracing = false`, `std.debug.no_panic`.
  - Mantener `bin\app-zig.exe` y `bin\app-html.exe` cerca de ~120–130 KB.
- **Debug / Tests**:
  - `app-zig` y `app-html` usan `GeneralPurposeAllocator` en modo `.Debug` (paniquea si hay fugas al cerrar).
  - Todos los tests unitarios usan `std.testing.allocator` para garantizar cero fugas en cada cambio.

## Verificación y pruebas visuales seguras en Windows

- **Prohibido** mover el cursor real o robar el foco del usuario (`SendInput`, `mouse_event`, `keybd_event`, `SetCursorPos`, `SetForegroundWindow`).
- Para pruebas automatizadas de ventana:
  - Lanza el `.exe`, localiza su `HWND` visible por PID (`EnumWindows` + `GetWindowThreadProcessId` + `IsWindowVisible`).
  - Captura su contenido cliente con `PrintWindow(hwnd, hdc, PW_CLIENTONLY | PW_RENDERFULLCONTENT)` (`flags = 3`).
  - Envía teclas/cierre únicamente con `PostMessage` (F1/F2, `WM_CLOSE = 0x0010`).
- Para pruebas deterministas de arrastre, colisiones, z-index o repintado parcial: usa tests unitarios en `src/tests/ui_test.zig` conduciendo `interact.Interaction` + `raster.Raster` sobre buffers `[]u32` y comparando bit a bit contra el frame de referencia.
