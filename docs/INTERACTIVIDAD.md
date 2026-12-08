# Recetas de interactividad para dar vida a `ui.zig`

Guía práctica con patrones reales y compilables de `src/ui/` para agregar comportamiento a un `app-html/ui.zig` generado desde HTML.

---

## 1. Drag & Drop + colisiones sólidas + elevación de `z-index`

`ui.DragOptions` (definido en `src/ui/element.zig`):

```zig
pub const DragOptions = struct {
    pos: ?style.Pos = null,             // posición inicial dentro del containing block
    bounds: DragBounds = .parent,       // .parent (clamp al padre) | .none (libre)
    axis: DragAxis = .both,             // .both | .x | .y
    collide: bool = true,               // choca contra hermanos marcados con .solid()
    active: []const style.Style = &.{}, // estilos mientras se arrastra (ej: z alto + outline)
    on_collide: []const style.Style = &.{}, // estilos mientras colisiona
    on_drag: ?DragCallback = null,      // fn (x: f32, y: f32, colliding: bool, ctx: ?*anyopaque) void
    ctx: ?*anyopaque = null,
};
```

Ejemplo sobre nodos generados desde HTML (`id="muro"`, `id="tarjeta"`):

```zig
_ = muro.solid();

_ = tarjeta.draggable(.{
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

**Notas clave:**
- `.draggable(...)` pone automáticamente cursor `.grab` en reposo y `.grabbing` al arrastrar, y posicionamiento `.absolute` si el elemento no era `.absolute`/`.fixed`.
- Si el elemento ya tenía `.left(x).top(y)` (desde Tailwind `left-* top-*`), puedes omitir `.pos` en `DragOptions` y heredará esas coordenadas iniciales.
- Arrastrar usa `moveTo(x, y)` y repintado parcial: **no dispara relayout del padre**.
- Las colisiones `.solid()` se evalúan contra **hermanos directos** (mismo `parent`) mediante AABB barrido en X y luego en Y (permite deslizar sobre muros sin atravesarlos aunque el ratón se mueva rápido).

---

## 2. Estado reactivo (`Store(T)`) + `textStore` + clicks (`on_click_fn`)

Nunca uses variables globales mutables con estado oculto. Agrupa el estado en un `struct` en el stack de `runMain()` y pasa su puntero como `ctx: ?*anyopaque`.

```zig
const AppState = struct {
    contador: ui.Store(i32),

    fn incrementar(ctx: ?*anyopaque) void {
        const st: *AppState = @ptrCast(@alignCast(ctx.?));
        st.contador.set(st.contador.get() + 1);
    }

    fn reiniciar(ctx: ?*anyopaque) void {
        const st: *AppState = @ptrCast(@alignCast(ctx.?));
        st.contador.set(0);
    }
};
```

En `buildUi(a, state)`:
- Reemplaza el `ui.textNode` estático del contador por `ui.textStore(i32, a, &state.contador, "Clics: ", "")`.
- Conecta `.on_click_fn(AppState.incrementar, state)` en el botón.

En `runMain()` — **respeta el orden de `defer` (LIFO)**:

```zig
fn runMain() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer if (builtin.mode == .Debug) {
        if (gpa.deinit() == .leak) @panic("memory leak detected");
    };
    const a = if (builtin.mode == .Debug) gpa.allocator() else w.heap_allocator;

    // 1. Declara stores y sus defer PRIMERO (se destruyen DESPUÉS de root).
    var state = AppState{
        .contador = ui.stores(i32, a, 0),
    };
    defer state.contador.deinit();

    // 2. Construye root y su defer DESPUÉS (se destruye ANTES que los stores).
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

**Tipos soportados por `ui.textStore`:** enteros con/sin signo (`i32`, `u32`, `i64`, `usize`, etc.), `f32`/`f64`, `bool` y `[]const u8`.

---

## 3. Estados `hover_of` y `active_of`

Los cambios *paint-only* (`bg`, `color`, `outline`, `radius`, `scale`, `z`, `cursor`) **no** disparan relayout y solo repintan el rectángulo del elemento:

```zig
_ = btn_guardar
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

## 4. Ejemplo completo: antes (salida de `html2zig`) vs después (IA da vida)

### Entrada HTML (`app-html/index.html`)
```html
<body>
  <div class="w-full h-dvh bg-slate-950 relative">
    <div id="muro" class="absolute left-[360px] top-[60px] w-6 h-64 bg-slate-700 z-10"></div>
    <div id="tarjeta" class="w-40 h-28 rounded-lg bg-blue-500 flex items-center justify-center z-20">
      <p id="lbl_contador" class="text-white text-sm">Clicks: 0</p>
    </div>
    <button id="btn_sumar" class="fixed bottom-4 right-4 px-4 py-2 rounded-lg bg-emerald-600 hover:bg-emerald-500 text-white z-50">Sumar</button>
  </div>
</body>
```

### Después de que la IA le da vida a `app-html/ui.zig`
```zig
const AppState = struct {
    clicks: ui.Store(i32),

    fn onSumar(ctx: ?*anyopaque) void {
        const self: *AppState = @ptrCast(@alignCast(ctx.?));
        self.clicks.set(self.clicks.get() + 1);
    }
};

pub fn buildUi(a: std.mem.Allocator, state: *AppState) !*ui.Element {
    const muro = try ui.div(a);
    _ = muro.absolute().top(60).left(360).z(10).w(ui.px(24)).h(ui.px(256)).bg(0x334155)
        .solid();

    // Texto estático reemplazado por textStore reactivo:
    const lbl_contador = try ui.textStore(i32, a, &state.clicks, "Clicks: ", "");
    _ = lbl_contador.colorHex(0xFFFFFF).fontSize(14);

    const tarjeta = try ui.div(a);
    _ = tarjeta.z(20).w(ui.px(160)).h(ui.px(112)).flex().justifyCenter().itemsCenter().rounded(8).bg(0x3B82F6)
        .children(&.{lbl_contador})
        .draggable(.{
            .pos = ui.pos(40, 80),
            .active = &.{ .{ .z = 500 }, .{ .outline = ui.outline(2, 0xFFFFFF) } },
            .on_collide = &.{.{ .bg = ui.rgb(0xEF4444) }},
        });

    const btn_sumar = try ui.button(a, "Sumar");
    _ = btn_sumar.fixed().bottom(16).right(16).z(50).py(8).px(16).rounded(8).bg(0x059669).colorHex(0xFFFFFF)
        .hover_of(&.{.{ .bg = ui.rgb(0x10B981) }})
        .on_click_fn(AppState.onSumar, state);

    const root = try ui.div(a);
    _ = root.relative().wFull().hScreen().bg(0x020617)
        .children(&.{ muro, tarjeta, btn_sumar });

    return root;
}
```
