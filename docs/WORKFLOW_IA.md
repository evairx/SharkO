# Flujo de trabajo para agentes de IA (HTML UI → `ui.zig` → Interactividad)

Este documento define cómo debe operar un agente de IA en este repositorio cuando el usuario diseña una interfaz en HTML + Tailwind y luego pide darle vida en Zig.

## Principio central

- **HTML (`app-html/index.html`) = solo UI visual.** Contiene únicamente el árbol dentro de `<body>...</body>`, clases Tailwind y atributos `id="..."`. Nunca debe contener JavaScript, lógica de estado ni handlers.
- **`ui.zig` (`app-html/ui.zig`) = UI traducida y editable en Zig.** `html2zig` traduce el HTML a código Zig limpio usando `@import("motor").ui` sin compilar un `.exe`.
- **La IA da vida al `.zig`.** Una vez el usuario aprueba la apariencia visual compilando/previsualizando `ui.zig`, el agente IA edita directamente ese `.zig` para añadir comportamiento: `draggable`, colisiones `.solid()`, `ui.stores`, `ui.textStore`, `on_click_fn`, estados `hover_of`/`active_of`, cambios de `z-index`, etc.

## Ciclo paso a paso

```text
1. Usuario diseña UI       -> app-html/index.html     (solo <body> + Tailwind + id="...")
2. Traducción (sin .exe)   -> .\build.bat translate   (o zig build html-to-zig) -> app-html/ui.zig
3. Preview del usuario     -> zig build run-html      (o .\build.bat "./app-html" -> bin\app-html.exe)
4. Aprobación visual       -> Usuario pide a la IA: "agrega drag / contador / clicks / colisiones"
5. IA edita app-html/ui.zig-> Usando las APIs reales de docs/UI_API.md y docs/INTERACTIVIDAD.md
6. Compilación final       -> .\build.bat "./app-html" -> bin\app-html.exe
```

## Reglas críticas para la IA

1. **Nunca sobrescribas un `ui.zig` que ya tiene lógica interactiva.**
   - Ejecutar `build.bat translate` o `zig build html-to-zig` sobrescribe `app-html/ui.zig`.
   - Si el usuario ya pidió lógica sobre `app-html/ui.zig` y luego pide un cambio visual pequeño, edita `app-html/ui.zig` directamente (o confirma antes de regenerar desde HTML).
   - Si una vista va a regenerarse seguido desde HTML, usa `--module` (`zig build html-to-zig -Dmodule=true -Dout=app-html/vista.zig`) para separar la vista pura del archivo `main.zig` que contiene la lógica.
2. **Usa `id="..."` en HTML cuando ayudes al usuario a maquetar.**
   - `html2zig` convierte cada `id` en un identificador Zig válido y único (`id="tarjeta-azul"` → `const tarjeta_azul = ...`).
   - Esto evita buscar nodos por índices frágiles (`div_4`, `btn_2`).
3. **No inventes APIs.**
   - Consulta [`UI_API.md`](UI_API.md) y [`INTERACTIVIDAD.md`](INTERACTIVIDAD.md) antes de escribir código.
   - Si una capacidad no existe todavía en `src/ui/`, no la finjas: o bien impleméntala limpiamente si el usuario lo pide, o infórmalo con precisión.
4. **Respeta ownership explícito y cero globales ocultos.**
   - Todo estado reactivo (`ui.Store(T)`) se inicializa con el allocator `a` en `runMain()` y se libera con `defer st.deinit();`.
   - El árbol `root` siempre se libera con:
     ```zig
     defer {
         root.deinit();
         a.destroy(root);
     }
     ```
   - El orden de `defer` importa: libera `root` **antes** que los `Store`s a los que están enlazados sus `textStore`, para que los `BindingCleanup` de `root.deinit()` se desuscriban antes de `st.deinit()` (en Zig los `defer` se ejecutan en orden LIFO, así que declara los `Store` + `defer st.deinit()` **antes** de construir `root` + `defer { root.deinit(); a.destroy(root); }`).
5. **Mantén el hot path sin asignaciones.**
   - Los callbacks (`on_click_fn`, `on_drag`) deben mutar `Store`s o llamar `moveTo`/`restyle` sin asignar memoria por frame ni imprimir con `std.debug.print` en rutas de producción.
6. **Verifica antes de entregar.**
   - Ejecuta `zig fmt --check`, `zig build test` y `.\build.bat "./app-html"` (y `.\build.bat "./app-html" dev` si aplica).
   - Si haces cambios arriesgados en `/src`, trabaja primero en una copia aislada según `AGENTS.md`.

## Cómo pasar de un `ui.zig` generado a un `ui.zig` interactivo

Un `app-html/ui.zig` recién traducido tiene esta estructura:

```zig
pub fn buildUi(a: std.mem.Allocator) !*ui.Element {
    const p_1 = try ui.textNode(a, "Hola desde APP");
    _ = p_1.colorHex(0xFFFFFF);

    const root = try ui.div(a);
    _ = root.wFull().hScreen().bg(0x000000)
        .children(&.{p_1});

    return root;
}
```

Cuando agregues estado (`Store`), callbacks o drag:

- Si solo agregas `.draggable(...)`, `.solid()`, `.hover_of(...)`, `.active_of(...)` sin estado externo: hazlo directamente dentro de `buildUi(a)`.
- Si agregas `Store(T)` y `on_click_fn`: declara un `const AppState = struct { ... };` en `runMain()`, inicializa los `Store` con `defer` **antes** de `buildUi(a, &state)`, y pasa `state: *AppState` a `buildUi(a, &state)`.
- Consulta los ejemplos completos y compilables en [`INTERACTIVIDAD.md`](INTERACTIVIDAD.md).
