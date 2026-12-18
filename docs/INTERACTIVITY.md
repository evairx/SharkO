# Interactivity recipes to bring `ui.zig` to life

A practical guide with real, compilable patterns from `src/ui/` to add behavior to an `src/app/ui.zig` generated from HTML.

---

## 1. Drag & drop + solid collisions + raising `z-index`

`ui.DragOptions` (exported by `src/ui/element.zig`, defined in `src/ui/element/types.zig`):

```zig
pub const DragOptions = struct {
    pos: ?style.Pos = null,
    bounds: DragBounds = .parent,
    axis: DragAxis = .both,
    collide: bool = true,
    active: []const style.Style = &.{},
    on_collide: []const style.Style = &.{},
    on_drag: ?DragCallback = null,
    ctx: ?*anyopaque = null,
};
```

| Field | Meaning |
|---|---|
| `pos` | Initial position inside the containing block. |
| `bounds` | `.parent` (clamped to the parent) or `.none` (free). |
| `axis` | `.both`, `.x` or `.y`. |
| `collide` | Collides with siblings marked with `.solid()`. |
| `active` | Styles while dragging (e.g. a high `z` + an outline). |
| `on_collide` | Styles while colliding. |
| `on_drag` | `fn (x: f32, y: f32, colliding: bool, ctx: ?*anyopaque) void`. |
| `ctx` | Pointer passed to `on_drag`. |

Example on nodes generated from HTML (`id="wall"`, `id="card"`):

```zig
_ = wall.solid();

_ = card.draggable(.{
    .pos = ui.pos(80, 60),
    .bounds = .parent,
    .axis = .both,
    .collide = true,
    .active = &.{
        .{ .z = 500 },
        .{ .outline = ui.outline(2, 0x2C3E50) },
    },
    .on_collide = &.{
        .{ .bg = ui.rgb(0xE74C3C) },
    },
});
```

**Key notes:**
- `.draggable(...)` sets the `.grab` cursor at rest and `.grabbing` while dragging, and `.absolute` positioning if the element was not `.absolute`/`.fixed`.
- If the element already had `.left(x).top(y)` (from Tailwind `left-* top-*`), you can leave `.pos` out of `DragOptions` and it keeps those initial coordinates.
- Dragging uses `moveTo(x, y)` and partial repaint: it **does not trigger a relayout of the parent**.
- `.solid()` collisions are checked against **direct siblings** (same `parent`) with an AABB sweep in X and then in Y (so an element slides along walls without passing through them, even when the mouse moves fast).

---

## 2. Reactive state (`Store(T)`) + `textStore` + clicks (`on_click_fn`)

Never use mutable global variables with hidden state. Group the state in a `struct` on the stack of `runMain()` and pass its pointer as `ctx: ?*anyopaque`.

```zig
const AppState = struct {
    counter: ui.Store(i32),

    fn increment(ctx: ?*anyopaque) void {
        const st: *AppState = @ptrCast(@alignCast(ctx.?));
        st.counter.set(st.counter.get() + 1);
    }

    fn reset(ctx: ?*anyopaque) void {
        const st: *AppState = @ptrCast(@alignCast(ctx.?));
        st.counter.set(0);
    }
};
```

In `buildUi(a, state)`:
- Replace the counter's static `ui.textNode` with `ui.textStore(i32, a, &state.counter, "Clics: ", "")`.
- Wire `.on_click_fn(AppState.increment, state)` on the button.

In `runMain()` — **respect the `defer` order (LIFO)**: declare the stores and their `defer` first, so they are destroyed after `root`; then build `root` and its `defer`, so it is destroyed before the stores.

```zig
fn runMain() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer if (builtin.mode == .Debug) {
        if (gpa.deinit() == .leak) @panic("memory leak detected");
    };
    const a = if (builtin.mode == .Debug) gpa.allocator() else w.heap_allocator;

    var state = AppState{
        .counter = ui.stores(i32, a, 0),
    };
    defer state.counter.deinit();

    const root = try buildUi(a, &state);
    defer {
        root.deinit();
        a.destroy(root);
    }

    var win = ui.window("Mi App Interactiva");
    _ = win.size(900, 600);
    try win.run(a, root);
}
```

**Types supported by `ui.textStore`:** signed and unsigned integers (`i32`, `u32`, `i64`, `usize`, etc.), `f32`/`f64`, `bool` and `[]const u8`.

---

## 3. `hover_of` and `active_of` states

*Paint-only* changes (`bg`, `color`, `outline`, `radius`, `scale`, `z`, `cursor`) do **not** trigger a relayout and only repaint the element's rectangle:

```zig
_ = btn_save
    .hover_of(&.{
        .{ .bg = ui.rgb(0x2563EB) },
        .{ .scale = 1.03 },
    })
    .active_of(&.{
        .{ .bg = ui.rgb(0x1D4ED8) },
        .{ .scale = 0.97 },
    });
```

---

## 4. Full example: before (`html2zig` output) vs after (the AI brings it to life)

### HTML input (a sketch the developer hands over; the repository keeps no HTML)
```html
<body>
  <div class="w-full h-dvh bg-slate-950 relative">
    <div id="wall" class="absolute left-[360px] top-[60px] w-6 h-64 bg-slate-700 z-10"></div>
    <div id="card" class="w-40 h-28 rounded-lg bg-blue-500 flex items-center justify-center z-20">
      <p id="lbl_counter" class="text-white text-sm">Clicks: 0</p>
    </div>
    <button id="btn_add" class="fixed bottom-4 right-4 px-4 py-2 rounded-lg bg-emerald-600 hover:bg-emerald-500 text-white z-50">Sumar</button>
  </div>
</body>
```

### After the AI brings `src/app/ui.zig` to life

The static counter text becomes a reactive `textStore`:

```zig
const AppState = struct {
    clicks: ui.Store(i32),

    fn onAdd(ctx: ?*anyopaque) void {
        const self: *AppState = @ptrCast(@alignCast(ctx.?));
        self.clicks.set(self.clicks.get() + 1);
    }
};

pub fn buildUi(a: std.mem.Allocator, state: *AppState) !*ui.Element {
    const wall = try ui.div(a);
    _ = wall.absolute().top(60).left(360).z(10).w(ui.px(24)).h(ui.px(256)).bg(0x334155)
        .solid();

    const lbl_counter = try ui.textStore(i32, a, &state.clicks, "Clicks: ", "");
    _ = lbl_counter.colorHex(0xFFFFFF).fontSize(14);

    const card = try ui.div(a);
    _ = card.z(20).w(ui.px(160)).h(ui.px(112)).flex().justifyCenter().itemsCenter().rounded(8).bg(0x3B82F6)
        .children(&.{lbl_counter})
        .draggable(.{
            .pos = ui.pos(40, 80),
            .active = &.{ .{ .z = 500 }, .{ .outline = ui.outline(2, 0xFFFFFF) } },
            .on_collide = &.{.{ .bg = ui.rgb(0xEF4444) }},
        });

    const btn_add = try ui.button(a, "Sumar");
    _ = btn_add.fixed().bottom(16).right(16).z(50).py(8).px(16).rounded(8).bg(0x059669).colorHex(0xFFFFFF)
        .hover_of(&.{.{ .bg = ui.rgb(0x10B981) }})
        .on_click_fn(AppState.onAdd, state);

    const root = try ui.div(a);
    _ = root.relative().wFull().hScreen().bg(0x020617)
        .children(&.{ wall, card, btn_add });

    return root;
}
```
