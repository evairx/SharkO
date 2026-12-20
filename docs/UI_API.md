# Exact reference of `@import("motor").ui`

Source of truth: `src/motor.zig`, `src/ui/ui.zig`, `src/ui/element.zig`, `src/ui/style.zig`, `src/layout.zig` (each facade re-exports the parts kept in the folder of the same name).

## Standard import in apps

```zig
const std = @import("std");
const motor = @import("motor");
const w = motor.win32;
const ui = motor.ui;
```

`src/motor.zig` exposes: `ui`, `win32`, `window`, `layout`, `font`, `renderer`, `raster`, `cpubackend`, `svg`, `media`, `translator`.
App code uses only `motor.ui` and `motor.win32` (for `w.heap_allocator` and `MessageBoxW`/`ExitProcess` on fatal GUI errors).

## Public constructors (`ui.*`)

| Function | Signature | Description |
|---|---|---|
| `ui.div` | `fn (a: Allocator) !*Element` | Box container (`block` by default). |
| `ui.textNode` | `fn (a: Allocator, s: []const u8) !*Element` | Static text node (inherits its parent's color and font size when they are not set). |
| `ui.textStore` | `fn (comptime T: type, a: Allocator, st: *Store(T), prefix: []const u8, suffix: []const u8) !*Element` | Reactive text node bound to a `Store(T)`. Updates only that node, without relayout, while its width stays the same. |
| `ui.displayStore` | `fn (a: Allocator, e: *Element, st: *Store(bool), when_true: Display, when_false: Display) !void` | Binds `display` to a `Store(bool)` and requests a relayout when it changes. |
| `ui.nativeGlowStore` | `fn (a: Allocator, e: *Element, st: *Store(NativeGlow)) !void` | Binds the native cursor-and-edge effect to an element; changes invalidate only its paint. |
| `ui.menuProgressStore` | `fn (a: Allocator, e: *Element, st: *Store(f32)) !void` | Animates a menu's scale and vertical offset with a `0..1` progress, without recomputing the parent's layout. |
| `ui.motionStore` | `fn (a: Allocator, e: *Element, st: *Store(ui.Motion)) !void` | Binds scale, opacity and (with `move = true`, on `absolute` elements) position to a `Store(ui.Motion)` that an animation thread updates every frame; it only repaints, it does not recompute the layout. |
| `ui.scaleStore` | `fn (a: Allocator, e: *Element, st: *Store(f32)) !void` | Binds the element's draw scale (around its center) to a `Store(f32)`; it does not recompute the layout. |
| `ui.positionStore` | `fn (a: Allocator, e: *Element, st: *Store([2]f32)) !void` | Binds `left`/`top` of an `absolute` element to a `Store([2]f32)` in logical px, like `.moveTo(x, y)`: moves the element and its subtree without recomputing the layout. Also set `.wFull()`/`.hFull()` or a size of its own, because it stops using `right`/`bottom`. |
| `ui.heightStore` | `fn (a: Allocator, e: *Element, st: *Store(f32)) !void` | Binds the element's `height` (px) to a `Store(f32)`; every change relayouts the same frame. Pair it with `flexGrow(0)` and `flexShrink(1)` so a larger value shrinks to the space available. |
| `ui.button` | `fn (a: Allocator, label: []const u8) !*Element` | Clickable button: `flex`, centered (`itemsCenter`, `justifyCenter`), `pointer` cursor. If `label.len > 0` it creates a text child; with `label` set to `""` you can attach your own children (e.g. `ui.svg`). |
| `ui.svg` | `fn (a: Allocator, source: []const u8) !*Element` | SVG vector graphic from inline `<svg>...</svg>`, a file path, `data:image/svg+xml` / base64 or an `https://` URL. Inherits `currentColor` from its ancestor (including `hover`/`active`) and fits the drawing to its box keeping the aspect ratio. Strokes keep their exact width and are never rounded to whole pixels. Drawn smaller than its `viewBox`, `stroke-width` counts in pixels (times the display scale), so a 24-unit icon with `stroke-width="2"` draws 2 px lines at 12, 16, 20 or 24 px; drawn larger, strokes grow with the drawing as on a web page. Horizontal and vertical lines up to 6 px wide put one edge on the pixel grid, so they stay crisp at any width in that range (a 1.5 px line draws one solid pixel row plus a half-covered one); curves and diagonals are anti-aliased as in a browser. |
| `ui.image` | `fn (a: Allocator, source: []const u8) !*Element` | Raster image (PNG, JPEG, BMP, GIF, TIFF, ICO) or SVG from a file path, `data:image/...;base64,...`, base64 or an `https://` URL. Fits the drawing to its box keeping the aspect ratio; supports `.rounded(...)`. An SVG shown this way scales its strokes with the picture, like an `<img>` on a web page. |
| `ui.inputText` | `fn (a: Allocator) !*Element` | Editable UTF-8 text field (multi-line `<textarea>` by default, or one line with `.multiline(false)`). Accepts every chainable style, `ibeam` cursor, selection and Ctrl+C/X/V clipboard. |
| `ui.prepareImageThumbnail` | `fn (a: Allocator, source: []const u8, side_px: u32) !PreparedImage` | Reads and decodes a thumbnail (like `.setImageThumbnail`) **off the UI thread**, for example on a thread of its own, so a large photo does not freeze frames. `prepared.decoded()` says whether it could be read; hand it over with `.setImagePrepared(&prepared)` on the UI thread and, if it is not handed over, release it with `prepared.deinit()`. URLs are not accepted. |
| `ui.prepareImageFit` | `fn (a: Allocator, source: []const u8, max_side_px: u32) !PreparedImage` | Like `ui.prepareImageThumbnail`, but keeps the **whole** picture with its proportions: a raster image is turned upright from its EXIF orientation and, if a side is longer than `max_side_px`, downscaled by area averaging so the longer side is `max_side_px` (never upscaled). SVGs stay vector. Hand it over with `.setImagePrepared(&prepared)` on the UI thread. |
| `ui.stores` | `fn (comptime T: type, a: Allocator, initial: T) Store(T)` | Creates *thread-safe* reactive state. Needs `defer st.deinit();`. |
| `ui.window` | `fn (title: []const u8) Window` | Configures the window (`800x600` by default). Chain `.size(w, h)` and start it with `try win.run(a, root)`. |

## Type and value helpers (`ui.*`)

| Helper | Signature | Use |
|---|---|---|
| `ui.px(v)` | `f32 -> Dim` | Logical pixels. |
| `ui.pct(v)` | `f32 -> Dim` | Percentage (`0..100`) of the parent. |
| `ui.rem(v)` | `f32 -> Dim` | `v * 16` px (`root_font_size = 16`). |
| `ui.vw(v)` / `ui.vh(v)` | `f32 -> Dim` | Percentage of the viewport width/height (updated on resize); `.offsetPx(px)` adds an offset in pixels. |
| `ui.rgb(hex)` / `ui.rgba(hex)` | `u32 -> Rgba` | Color from `0xRRGGBB` (opaque) or `0xAARRGGBB` (when the top byte is not 0). For fully transparent use `.{ .r = 0, .g = 0, .b = 0, .a = 0 }`. |
| `ui.pos(x, y)` | `(f32, f32) -> Pos` | Coordinate for `.draggable(.{ .pos = ui.pos(x, y) })`. |
| `ui.border(w, hex)` | `(f32, u32) -> Border` | Inner CSS border (`border-box`) for `ui.Style` slices (`.focus_within_of`, `.hover_of`, etc.). |
| `ui.outline(w, hex)` | `(f32, u32) -> Outline` | Outer outline for `ui.Style` slices (`.active`, `.hover_of`, etc.). |
| `ui.Shadow` | value type | Native box shadow with offset, blur, spread and color; the blur is approximated with SDF layers. |
| `ui.NativeGlow` | value type | State of the native effect: local cursor coordinates, halo intensity, orbit angle and typing intensity. |
| `ui.TextWord` / `ui.TextSpan` | value types | A measured word and a wrapped line (`Typesetter.wrapInto`), for canvases that lay their own text out; `span.piece(words, i)` is the part of word `i` on the line. |
| `ts.drawRunClipped(rr, s, size_px, pen, baseline, color, x0, y0, x1, y1)` | `Typesetter` method | Draws `s` in a canvas (device px, quarter-pixel positioned like every UI text) clipped to the box and returns where the pen ends. |
| `ui.requestFocus(el)` | `*Element -> void` | Gives keyboard focus to `el` (a `ui.inputText` or a text sink) at the start of the next input step of the frame, before queued keys are delivered. Call it from the UI thread, for example in a click handler. Ignored when `el` is hidden (`display: none`). |

## Chainable `ui.Element` methods

They all return `*Element` (except `add`, `moveTo` and `deinit`), so calls chain fluently.

### Tree and interaction
- `.children(&.{ a, b, c })` — attaches children to the element.
- `.add(child)` (`void`) — attaches a single child.
- `.on_click_fn(fn_ptr, ctx)` — `*const fn (?*anyopaque) void` callback when a click completes. It runs on the render thread: a modal dialog (`GetOpenFileNameW`, `MessageBoxW`) or a long read inside it stops every frame, so those go on a thread of their own (pattern in `src/app/ui/app_state.zig`, `onAttachClick`).
- `.on_hover_fn(fn_ptr, ctx)` — `*const fn (hovered: bool, ctx: ?*anyopaque) void` callback when the cursor enters or leaves.
- `.on_pointer_move_fn(fn_ptr, ctx)` — `*const fn (x: f32, y: f32, ctx: ?*anyopaque) bool` callback while the cursor moves over the element; local coordinates in logical px. Returns `true` if the paint changed.
- `.setImageSource(path)` — replaces the source of a `ui.image`/`ui.svg` element with a local file, updating its size and paint; dynamic URLs are not accepted.
- `.setImageThumbnail(path, side_px) !void` — like `setImageSource`, but a raster image is kept only as a square thumbnail of `side_px` device pixels: it is turned upright from its EXIF orientation, cropped to the central square and downscaled by area averaging. No full-size copy stays in memory (a 3840×2400 photo takes 90 KB instead of 35 MB). SVGs stay vector. `""` releases the image.
- `.setImagePrepared(&prepared) !void` — shows an image from `ui.prepareImageThumbnail` or `ui.prepareImageFit` and takes over its memory (`prepared` is left empty). Call it on the UI thread (callbacks or a canvas paint).
- `.hover_of(&.{ ... })` — list of `ui.Style` applied while the cursor is over the element.
- `.focus_of(&.{ ... })` — list of `ui.Style` applied while the element has focus.
- `.focus_within_of(&.{ ... })` — list of `ui.Style` applied while the element or a descendant has focus.
- `.active_of(&.{ ... })` — list of `ui.Style` applied while it is pressed or being dragged.
- `.draggable(opts: ui.DragOptions)` — enables interactive dragging (see [`INTERACTIVITY.md`](INTERACTIVITY.md)).
- `.solid()` — marks the element as a solid obstacle for draggable siblings.
- `.moveTo(x, y) bool` — moves an `absolute`/`fixed` element without recomputing the parent's layout.
- `.with(s: ui.Style)` — applies any `ui.Style` variant.

### Colors, border and typography
- `.bg(0xRRGGBB)` / `.bg(0xAARRGGBB)` — background color.
- `.bgColor(rgba)` — explicit background color (`ui.Rgba`, useful for `a = 0`).
- `.colorHex(0xRRGGBB)` / `.colorOf(rgba)` — text color (inherited by children).
- `.fontSize(px)` — font size in logical pixels (inherited; `16` by default).
- `.lineHeightMul(mul)` / `.lineHeightPx(px)` — CSS line height (e.g. `leading-relaxed` = `1.625`).
- `.scrollbarColorHex(0xRRGGBB)` — thumb color of the thin scrollbar in `ui.inputText`.
- `.rounded(r)` / `.roundedMd()` (`r = 6`) — uniform corner radius.
- `.border(width, 0xRRGGBB|0xAARRGGBB)` / `.borderColor(width, rgba)` — inner CSS border (`border-box`, composited over the `bg` background).
- `.borderLeft(width, 0xRRGGBB|0xAARRGGBB)` — inner border on the left side only.
- `.with(.{ .shadow = .{ .offset_x, .offset_y, .blur, .spread, .color } })` — native box shadow approximated with SDF layers.
- `.outline(width, 0xRRGGBB)` — outer outline around the box.
- `.scaleBy(f)` — centered visual scale (creates a stacking context when `f != 1`).
- `.opacityBy(f)` — `0..1` opacity of the element and all its content, text and images included (creates a stacking context when `f != 1`).

### Layout, sizes and spacing
- `.flex()` — `display = .flex` (row by default).
- `.flexCol()` — `display = .flex` + `direction = .column`.
- `.flex1()` — same as CSS `flex: 1 1 0%` (`flex_grow = 1`, `flex_shrink = 1`, `flex_basis = 0%`).
- `.flexGrow(v)`, `.flexShrink(v)`, `.flexBasis(dim)` — flex item properties.
- `.justifyCenter()` — `justify = .center`.
- `.itemsCenter()` / `.itemsStart()` — `align_items`.
- `.hiddenOf()` — `display = .none`.
- `.display(value)` — changes `display` without stacking styles; useful to toggle between `.none`, `.block` and `.flex`.
- `.w(dim)` / `.h(dim)` — width / height with `ui.px`, `ui.pct`, `ui.rem`, `ui.vw`, `ui.vh`, or `.{}` (`auto`).
- `.minW(dim)`, `.minH(dim)`, `.maxW(dim)`, `.maxH(dim)` — size limits.
- `.aspectRatio(width / height)` — derives the missing automatic size from the given ratio.
- `.wFull()` (`100%`), `.hFull()` (`100%`), `.hScreen()` (`100vh`).
- `.p(v)`, `.px(v)`, `.py(v)`, `.p2(vert, horiz)`, `.p4(top, right, bottom, left)`, `.padding(edges)`.
- `.mt(v)`, `.mb(v)`, `.margin(edges)`.
- `.gap(v)` — spacing between flex children.

### Positioning, z-index and cursor
- `.static()`, `.relative()`, `.absolute()`, `.fixed()`, `.sticky()`.
- `.top(v)`, `.right(v)`, `.bottom(v)`, `.left(v)`.
- `.inset(v)`, `.insetX(v)`, `.insetY(v)`.
- `.pos(x, y)` — sets `left = x`, `top = y` (and turns `static` into `absolute`).
- `.z(n: i32)` — z-index and stacking context.
- `.zAuto()` — resets z-index to automatic (`null`).
- `.cursorPointer()`, `.cursorGrab()`, `.cursorGrabbing()`, `.cursorIbeam()`.
- Painted canvases can also call `rr.setCursor` with the directional cursors `.ns_resize`, `.ew_resize`, `.nwse_resize`, `.nesw_resize`, `.crosshair` and the corner rotate cursors `.rotate_nw`, `.rotate_ne`, `.rotate_se`, `.rotate_sw` (built once per window in `src/window/cursors.zig`).
- Any element with `on_click_fn` shows the hand on hover automatically (window-sized layers excepted); text inputs show the I-beam. `.cursorArrow()` keeps the plain arrow on a clickable container that is not a button. `.cursorAt(f, ctx)` asks a painted canvas for the cursor at a local point (return `.default` for no opinion).

### Text input (`ui.inputText`)
- `.placeholder(s: []const u8)` — dimmed text while the field is empty.
- `.placeholderColorHex(0xRRGGBB|0xAARRGGBB)` / `.placeholderColor(rgba)` — explicit placeholder color (Tailwind `placeholder:text-*`).
- `.rows(n: u16)` — initial minimum rows (it grows with its content up to `maxH`, then enables vertical scrolling with the mouse wheel and a thin draggable scrollbar).
- `.submitOnEnter(on: bool)` — `true` by default: `Enter` fires `on_submit_fn` without inserting a line break, `Shift+Enter` inserts `\n`.
- `.multiline(on: bool)` — `true` (default, `<textarea>`) or `false` (single-line `<input>`).
- Native selection included: mouse drag, double click (word), triple click (all), `Shift+Click`, `Shift+Arrows`, `Ctrl+Arrows`, `Ctrl+Backspace`, `Ctrl+A/C/X/V`.
- `.value(s: []const u8)` — sets the initial or current text (copies the UTF-8 into the editable buffer).
- `.getValue() []const u8` — returns the current UTF-8 text.
- `.on_change_fn(cb, ctx)` — `*const fn ([]const u8, ?*anyopaque) void` callback when the text changes.
- `.on_submit_fn(cb, ctx)` — `*const fn ([]const u8, ?*anyopaque) void` callback on Enter (single line) or Ctrl+Enter (multi-line).
- `.on_paste_fn(cb, ctx)` — `*const fn (?*anyopaque) bool` runs on Ctrl+V before the clipboard's text is pasted; return `true` when it took the paste itself (the chat uses it to attach a copied picture), and nothing is inserted.

## `ui.Style` variants (for `.with`, `.hover_of`, `.active_of`, `.draggable`)

```zig
pub const Style = union(enum) {
    bg: Rgba,
    color: Rgba,
    placeholder_color: Rgba,
    font_size: f32,
    scale: f32,
    padding: Edges,
    margin: Edges,
    gap: f32,
    display: Display,
    position: Position,
    top: f32,
    right: f32,
    bottom: f32,
    left: f32,
    inset: f32,
    direction: Direction,
    justify: Align,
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
    radius: Radii,
    border: Border,
    border_left: Border,
    shadow: Shadow,
    outline: Outline,
    pos: Pos,
    cursor: Cursor,
    pointer: bool,
    z: ?i32,
};
```

| Variant | Values |
|---|---|
| `padding`, `margin` | `.{ .top = ..., .right = ..., .bottom = ..., .left = ... }` |
| `display` | `.block`, `.flex`, `.none`, `.@"inline"` |
| `position` | `.static`, `.relative`, `.absolute`, `.fixed`, `.sticky` |
| `direction` | `.row`, `.column` |
| `justify`, `align_items`, `align_self` | `.default`, `.start`, `.end`, `.center`, `.stretch`, `.space_between`, `.space_around`, `.space_evenly` |
| `radius` | `.{ .tl = ..., .tr = ..., .br = ..., .bl = ... }` |
| `border` | `ui.border(width, hex)` (inner, `border-box`) |
| `border_left` | inner border on the left side only |
| `shadow` | layered SDF shadow with an approximated blur |
| `outline` | `ui.outline(width, hex)` (outer) |
| `pos` | `ui.pos(x, y)` |
| `cursor` | `.default`, `.pointer`, `.grab`, `.grabbing`, `.ibeam` |
| `z` | an integer, or `null` (auto) |

## Current limits (do NOT invent)

As of today, `motor.ui` does **not** implement yet:
- Native scrolling / `overflow: hidden` / clipping by container (boxes do not clip children that stick out).
- CSS shadows other than the `shadow-2xl` approximation, gradients, animated transitions (`transition-*`) or font weights (`font-bold`, italic).
- Custom global keyboard events outside `ui.inputText` and F1/F2.
