# Referencia exacta de `@import("motor").ui`

Fuente de verdad: `src/motor.zig`, `src/ui/ui.zig`, `src/ui/element.zig`, `src/ui/style.zig`, `src/layout.zig`.

## Importación estándar en aplicaciones

```zig
const std = @import("std");
const motor = @import("motor");
const w = motor.win32;
const ui = motor.ui;
```

`src/motor.zig` expone: `ui`, `win32`, `window`, `layout`, `font`, `renderer`, `raster`, `cpubackend`, `svg`, `media`, `translator`.
Para código de aplicación usa únicamente `motor.ui` y `motor.win32` (para `w.heap_allocator` y `MessageBoxW`/`ExitProcess` en errores fatales GUI).

## Constructores públicos (`ui.*`)

| Función | Firma | Descripción |
|---|---|---|
| `ui.div` | `fn (a: Allocator) !*Element` | Contenedor de caja (`block` por defecto). |
| `ui.textNode` | `fn (a: Allocator, s: []const u8) !*Element` | Nodo de texto estático (hereda color y tamaño de fuente del padre si no se fijan). |
| `ui.textStore` | `fn (comptime T: type, a: Allocator, st: *Store(T), prefix: []const u8, suffix: []const u8) !*Element` | Nodo de texto reactivo enlazado a `Store(T)`. Actualiza solo ese nodo sin relayout si mantiene su ancho. |
| `ui.displayStore` | `fn (a: Allocator, e: *Element, st: *Store(bool), when_true: Display, when_false: Display) !void` | Enlaza `display` a un `Store(bool)` y solicita relayout al cambiar. |
| `ui.nativeGlowStore` | `fn (a: Allocator, e: *Element, st: *Store(NativeGlow)) !void` | Enlaza el efecto de cursor y borde nativo a un elemento; los cambios invalidan solo su pintura. |
| `ui.menuProgressStore` | `fn (a: Allocator, e: *Element, st: *Store(f32)) !void` | Anima escala y desplazamiento vertical de un menú con progreso `0..1`, sin recalcular el layout padre. |
| `ui.motionStore` | `fn (a: Allocator, e: *Element, st: *Store(ui.Motion)) !void` | Enlaza escala, opacidad y (con `move = true`, en elementos `absolute`) posición a un `Store(ui.Motion)` que un hilo de animación actualiza cada frame; solo repinta, no recalcula el layout. |
| `ui.scaleStore` | `fn (a: Allocator, e: *Element, st: *Store(f32)) !void` | Enlaza la escala de dibujo del elemento (sobre su centro) a un `Store(f32)`; no recalcula el layout. |
| `ui.positionStore` | `fn (a: Allocator, e: *Element, st: *Store([2]f32)) !void` | Enlaza `left`/`top` de un elemento `absolute` a un `Store([2]f32)` en px lógicos, como `.moveTo(x, y)`: mueve el elemento y su subárbol sin recalcular el layout. Fija también `.wFull()`/`.hFull()` o un tamaño propio, porque deja de usar `right`/`bottom`. |
| `ui.button` | `fn (a: Allocator, label: []const u8) !*Element` | Botón clickable: `flex`, centrado (`itemsCenter`, `justifyCenter`), cursor `pointer`. Si `label.len > 0` crea hijo de texto; si `label` es `""` permite adjuntar hijos propios (ej. `ui.svg`). |
| `ui.svg` | `fn (a: Allocator, source: []const u8) !*Element` | Gráfico vectorial SVG desde `<svg>...</svg>` inline, ruta de archivo, `data:image/svg+xml` / base64 o URL `https://`. Hereda `currentColor` del ancestro (incluye `hover`/`active`) y ajusta el dibujo a su caja conservando la proporción. |
| `ui.image` | `fn (a: Allocator, source: []const u8) !*Element` | Imagen raster (PNG, JPEG, BMP, GIF, TIFF, ICO) o SVG desde ruta de archivo, `data:image/...;base64,...`, base64 o URL `https://`. Ajusta el dibujo a su caja conservando la proporción; soporta `.rounded(...)`. |
| `ui.inputText` | `fn (a: Allocator) !*Element` | Campo de texto editable UTF-8 (`<textarea>` multilínea por defecto o una línea con `.multiline(false)`). Acepta todos los estilos encadenables, cursor `ibeam`, selección y portapapeles Ctrl+C/X/V. |
| `ui.prepareImageThumbnail` | `fn (a: Allocator, source: []const u8, lado_px: u32) !PreparedImage` | Lee y decodifica una miniatura (como `.setImageThumbnail`) **fuera del hilo de UI**, por ejemplo en un hilo propio, para que una foto grande no congele los frames. `prepared.decoded()` indica si se pudo leer; se entrega con `.setImagePrepared(&prepared)` en el hilo de UI y, si no se entrega, se libera con `prepared.deinit()`. No admite URLs. |
| `ui.stores` | `fn (comptime T: type, a: Allocator, initial: T) Store(T)` | Crea un estado reactivo *thread-safe*. Requiere `defer st.deinit();`. |
| `ui.window` | `fn (title: []const u8) Window` | Configura ventana (por defecto `800x600`). Encadena `.size(w, h)` y lanza `try win.run(a, root)`. |

## Helpers de tipos y valores (`ui.*`)

| Helper | Firma | Uso |
|---|---|---|
| `ui.px(v)` | `f32 -> Dim` | Píxeles lógicos. |
| `ui.pct(v)` | `f32 -> Dim` | Porcentaje (`0..100`) del padre. |
| `ui.rem(v)` | `f32 -> Dim` | `v * 16` px (`root_font_size = 16`). |
| `ui.vw(v)` / `ui.vh(v)` | `f32 -> Dim` | Porcentaje del ancho/alto del viewport (se actualiza en resize); `.offsetPx(px)` suma un desplazamiento en píxeles. |
| `ui.rgb(hex)` / `ui.rgba(hex)` | `u32 -> Rgba` | Color desde `0xRRGGBB` (opaco) o `0xAARRGGBB` (si el byte superior != 0). Para transparente puro usa `.{ .r = 0, .g = 0, .b = 0, .a = 0 }`. |
| `ui.pos(x, y)` | `(f32, f32) -> Pos` | Coordenada para `.draggable(.{ .pos = ui.pos(x, y) })`. |
| `ui.border(w, hex)` | `(f32, u32) -> Border` | Borde CSS interior (`border-box`) para slices de `ui.Style` (`.focus_within_of`, `.hover_of`, etc.). |
| `ui.outline(w, hex)` | `(f32, u32) -> Outline` | Contorno exterior para slices de `ui.Style` (`.active`, `.hover_of`, etc.). |
| `ui.Shadow` | tipo de valor | Sombra de caja nativa con desplazamiento, blur, spread y color; el blur se aproxima con capas SDF. |
| `ui.NativeGlow` | tipo de valor | Estado del efecto nativo: coordenadas locales del cursor, intensidad del halo, ángulo orbital e intensidad de escritura. |

## Métodos encadenables de `ui.Element`

Todos devuelven `*Element` (salvo `add`, `moveTo` y `deinit`), permitiendo encadenamiento fluido.

### Árbol e interacción
- `.children(&.{ a, b, c })` — adjunta hijos al elemento.
- `.add(child)` (`void`) — adjunta un hijo individual.
- `.on_click_fn(fn_ptr, ctx)` — callback `*const fn (?*anyopaque) void` al completar click. Corre en el hilo de render: un diálogo modal (`GetOpenFileNameW`, `MessageBoxW`) o una lectura larga dentro detiene todos los frames, así que van en un hilo propio (patrón en `app-html/ui.zig`, `onAttachClick`).
- `.on_hover_fn(fn_ptr, ctx)` — callback `*const fn (hovered: bool, ctx: ?*anyopaque) void` al entrar/salir el cursor.
- `.on_pointer_move_fn(fn_ptr, ctx)` — callback `*const fn (x: f32, y: f32, ctx: ?*anyopaque) bool` mientras el cursor se mueve sobre el elemento; coordenadas locales en px lógicos. Devuelve `true` si cambió el pintado.
- `.setImageSource(path)` — reemplaza el origen de un elemento `ui.image`/`ui.svg` con un archivo local, actualizando su tamaño y pintura; no admite URLs dinámicas.
- `.setImageThumbnail(path, lado_px) !void` — como `setImageSource`, pero una imagen raster se guarda solo como miniatura cuadrada de `lado_px` píxeles de dispositivo: se endereza según su orientación EXIF, se recorta al cuadrado central y se reduce promediando áreas. No queda copia a tamaño completo en memoria (una foto de 3840×2400 ocupa 90 KB en vez de 35 MB). Los SVG siguen siendo vectoriales. `""` libera la imagen.
- `.setImagePrepared(&prepared) !void` — muestra una miniatura de `ui.prepareImageThumbnail` y toma su memoria (`prepared` queda vacío). Llamar en el hilo de UI (callbacks o pintado de un canvas).
- `.hover_of(&.{ ... })` — lista de `ui.Style` aplicada mientras el cursor está encima.
- `.focus_of(&.{ ... })` — lista de `ui.Style` aplicada mientras el elemento tiene foco.
- `.focus_within_of(&.{ ... })` — lista de `ui.Style` aplicada mientras el elemento o un descendiente tiene foco.
- `.active_of(&.{ ... })` — lista de `ui.Style` aplicada mientras está presionado o arrastrándose.
- `.draggable(opts: ui.DragOptions)` — habilita arrastre interactivo (ver [`INTERACTIVIDAD.md`](INTERACTIVIDAD.md)).
- `.solid()` — marca el elemento como obstáculo sólido contra hermanos arrastrables.
- `.moveTo(x, y) bool` — mueve un elemento `absolute`/`fixed` sin recalcular el layout del padre.
- `.with(s: ui.Style)` — aplica cualquier variante de `ui.Style`.

### Colores, borde y tipografía
- `.bg(0xRRGGBB)` / `.bg(0xAARRGGBB)` — color de fondo.
- `.bgColor(rgba)` — color de fondo explícito (`ui.Rgba`, útil para `a = 0`).
- `.colorHex(0xRRGGBB)` / `.colorOf(rgba)` — color de texto (heredable a hijos).
- `.fontSize(px)` — tamaño de fuente en píxeles lógicos (heredable; por defecto `16`).
- `.lineHeightMul(mul)` / `.lineHeightPx(px)` — altura de línea CSS (ej. `leading-relaxed` = `1.625`).
- `.scrollbarColorHex(0xRRGGBB)` — color del thumb del scrollbar fino en `ui.inputText`.
- `.rounded(r)` / `.roundedMd()` (`r = 6`) — radio uniforme de esquinas.
- `.border(width, 0xRRGGBB|0xAARRGGBB)` / `.borderColor(width, rgba)` — borde CSS interior (`border-box`, compuesto sobre el fondo `bg`).
- `.borderLeft(width, 0xRRGGBB|0xAARRGGBB)` — borde interior solo en el lado izquierdo.
- `.with(.{ .shadow = .{ .offset_x, .offset_y, .blur, .spread, .color } })` — sombra de caja nativa aproximada mediante capas SDF.
- `.outline(width, 0xRRGGBB)` — contorno exterior alrededor de la caja.
- `.scaleBy(f)` — escala visual centrada (crea contexto de apilamiento si `f != 1`).
- `.opacityBy(f)` — opacidad `0..1` del elemento y todo su contenido, texto e imágenes incluidos (crea contexto de apilamiento si `f != 1`).

### Layout, dimensiones y espaciado
- `.flex()` — `display = .flex` (fila por defecto).
- `.flexCol()` — `display = .flex` + `direction = .column`.
- `.flex1()` — equivale a CSS `flex: 1 1 0%` (`flex_grow = 1`, `flex_shrink = 1`, `flex_basis = 0%`).
- `.flexGrow(v)`, `.flexShrink(v)`, `.flexBasis(dim)` — propiedades de ítem flex.
- `.justifyCenter()` — `justify = .center`.
- `.itemsCenter()` / `.itemsStart()` — `align_items`.
- `.hiddenOf()` — `display = .none`.
- `.display(value)` — cambia `display` sin acumular estilos; útil para alternar `.none`, `.block` y `.flex`.
- `.w(dim)` / `.h(dim)` — ancho / alto con `ui.px`, `ui.pct`, `ui.rem`, `ui.vw`, `ui.vh`, o `.{}` (`auto`).
- `.minW(dim)`, `.minH(dim)`, `.maxW(dim)`, `.maxH(dim)` — límites de dimensión.
- `.aspectRatio(width / height)` — deriva la dimensión automática faltante a partir de la relación indicada.
- `.wFull()` (`100%`), `.hFull()` (`100%`), `.hScreen()` (`100vh`).
- `.p(v)`, `.px(v)`, `.py(v)`, `.p2(vert, horiz)`, `.p4(top, right, bottom, left)`, `.padding(edges)`.
- `.mt(v)`, `.mb(v)`, `.margin(edges)`.
- `.gap(v)` — separación entre hijos flex.

### Posicionamiento, z-index y cursor
- `.static()`, `.relative()`, `.absolute()`, `.fixed()`, `.sticky()`.
- `.top(v)`, `.right(v)`, `.bottom(v)`, `.left(v)`.
- `.inset(v)`, `.insetX(v)`, `.insetY(v)`.
- `.pos(x, y)` — fija `left = x`, `top = y` (y pasa `static` a `absolute`).
- `.z(n: i32)` — z-index y contexto de apilamiento.
- `.zAuto()` — restablece z-index a automático (`null`).
- `.cursorPointer()`, `.cursorGrab()`, `.cursorGrabbing()`, `.cursorIbeam()`.

### Entrada de texto (`ui.inputText`)
- `.placeholder(s: []const u8)` — texto atenuado cuando el campo está vacío.
- `.placeholderColorHex(0xRRGGBB|0xAARRGGBB)` / `.placeholderColor(rgba)` — color explícito del placeholder (Tailwind `placeholder:text-*`).
- `.rows(n: u16)` — filas mínimas iniciales (crece automáticamente con el contenido hasta `maxH`, luego habilita scroll vertical con rueda del mouse y scrollbar fino arrastrable).
- `.submitOnEnter(on: bool)` — por defecto `true`: `Enter` dispara `on_submit_fn` sin insertar salto de línea, `Shift+Enter` inserta `\n`.
- `.multiline(on: bool)` — `true` (defecto, `<textarea>`) o `false` (`<input>` de una línea).
- Selección nativa incluida: arrastre con mouse, doble click (palabra), triple click (todo), `Shift+Click`, `Shift+Flechas`, `Ctrl+Flechas`, `Ctrl+Backspace`, `Ctrl+A/C/X/V`.
- `.value(s: []const u8)` — establece el texto inicial o actual (copia UTF-8 en el buffer editable).
- `.getValue() []const u8` — devuelve el texto UTF-8 actual.
- `.on_change_fn(cb, ctx)` — callback `*const fn ([]const u8, ?*anyopaque) void` al modificar el texto.
- `.on_submit_fn(cb, ctx)` — callback `*const fn ([]const u8, ?*anyopaque) void` con Enter (una línea) o Ctrl+Enter (multilínea).

## Variantes de `ui.Style` (para `.with`, `.hover_of`, `.active_of`, `.draggable`)

```zig
pub const Style = union(enum) {
    bg: Rgba,
    color: Rgba,
    placeholder_color: Rgba,
    font_size: f32,
    scale: f32,
    padding: Edges,          // .{ .top = ..., .right = ..., .bottom = ..., .left = ... }
    margin: Edges,
    gap: f32,
    display: Display,        // .block | .flex | .none | .@"inline"
    position: Position,      // .static | .relative | .absolute | .fixed | .sticky
    top: f32,
    right: f32,
    bottom: f32,
    left: f32,
    inset: f32,
    direction: Direction,    // .row | .column
    justify: Align,          // .default | .start | .end | .center | .stretch | .space_between | .space_around | .space_evenly
    align_items: Align,
    align_self: Align,
    wrap: bool,
    flex_grow: f32,
    flex_shrink: f32,
    flex_basis: Dim,
    width: Dim,
    height: Dim,
    min_width: Dim,
    min_height: Dim,
    max_width: Dim,
    max_height: Dim,
    aspect_ratio: f32,
    radius: Radii,           // .{ .tl = ..., .tr = ..., .br = ..., .bl = ... }
    border: Border,          // ui.border(width, hex) (interior, border-box)
    border_left: Border,     // borde interior solo en el lado izquierdo
    shadow: Shadow,          // sombra SDF en capas, con blur aproximado
    outline: Outline,        // ui.outline(width, hex) (exterior)
    pos: Pos,                // ui.pos(x, y)
    cursor: Cursor,          // .default | .pointer | .grab | .grabbing | .ibeam
    pointer: bool,
    z: ?i32,                 // entero o null (auto)
};
```

## Límites actuales (NO inventar)

A fecha actual, `motor.ui` **no** implementa todavía:
- Scroll nativo / `overflow: hidden` / clipping por contenedor (las cajas no recortan hijos salientes).
- Sombras CSS distintas de la aproximación `shadow-2xl`, gradientes, transiciones animadas (`transition-*`) ni pesos de fuente (`font-bold`, cursiva).
- Eventos de teclado globales personalizados fuera de `ui.inputText` y F1/F2/F3.
