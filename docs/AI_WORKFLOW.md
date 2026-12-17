# Workflow for AI agents (HTML UI → `ui.zig` → interactivity)

This document defines how an AI agent works in this repository when the user designs an interface in HTML + Tailwind and then asks to bring it to life in Zig.

## Core principle

- **HTML (`app-html/index.html`) = visual UI only.** It holds only the tree inside `<body>...</body>`, Tailwind classes and `id="..."` attributes. It must never contain JavaScript, state logic or handlers.
- **`ui.zig` (`app-html/ui.zig`) = the translated, editable UI in Zig.** `html2zig` translates the HTML into clean Zig code using `@import("motor").ui`, without building an `.exe`.
- **The AI brings the `.zig` to life.** Once the user approves the look by building or previewing `ui.zig`, the AI agent edits that `.zig` directly to add behavior: `draggable`, `.solid()` collisions, `ui.stores`, `ui.textStore`, `on_click_fn`, `hover_of`/`active_of` states, `z-index` changes, etc.

## Step by step

```text
1. User designs the UI      -> app-html/index.html     (only <body> + Tailwind + id="...")
2. Translation (no .exe)    -> .\build.bat translate   (or zig build html-to-zig) -> app-html/ui.zig
3. User preview             -> zig build run-html      (or .\build.bat "./app-html" -> bin\app-html.exe)
4. Visual approval          -> The user asks the AI: "add drag / a counter / clicks / collisions"
5. AI edits app-html/ui.zig -> Using the real APIs in docs/UI_API.md and docs/INTERACTIVITY.md
6. Final build              -> .\build.bat "./app-html" -> bin\app-html.exe
```

## Critical rules for the AI

1. **Never overwrite a `ui.zig` that already has interactive logic.**
   - Running `build.bat translate` or `zig build html-to-zig` overwrites `app-html/ui.zig`.
   - If the user already asked for logic in `app-html/ui.zig` and then asks for a small visual change, edit `app-html/ui.zig` directly (or confirm before regenerating from HTML).
   - If a view will be regenerated from HTML often, use `--module` (`zig build html-to-zig -Dmodule=true -Dout=app-html/view.zig`) to keep the pure view apart from the `main.zig` file that holds the logic.
2. **Use `id="..."` in HTML when you help the user lay out a UI.**
   - `html2zig` turns every `id` into a valid, unique Zig identifier (`id="blue-card"` → `const blue_card = ...`).
   - This avoids finding nodes through fragile indices (`div_4`, `btn_2`).
3. **Do not invent APIs.**
   - Read [`UI_API.md`](UI_API.md) and [`INTERACTIVITY.md`](INTERACTIVITY.md) before writing code.
   - If a capability does not exist yet in `src/ui/`, do not fake it: either implement it cleanly if the user asks for it, or report it precisely.
4. **Respect explicit ownership and no hidden globals.**
   - All reactive state (`ui.Store(T)`) is initialized with the allocator `a` in `runMain()` and released with `defer st.deinit();`.
   - The `root` tree is always released with:
     ```zig
     defer {
         root.deinit();
         a.destroy(root);
     }
     ```
   - The order of `defer` matters: release `root` **before** the `Store`s its `textStore`s are bound to, so the `BindingCleanup`s of `root.deinit()` unsubscribe before `st.deinit()`. In Zig `defer`s run in LIFO order, so declare the `Store`s + `defer st.deinit()` **before** building `root` + `defer { root.deinit(); a.destroy(root); }`.
5. **Keep the hot path allocation-free.**
   - Callbacks (`on_click_fn`, `on_drag`) must mutate `Store`s or call `moveTo`/`restyle` without allocating memory per frame or printing with `std.debug.print` on production paths.
6. **Verify before delivering.**
   - Run `zig fmt --check`, `zig build test` and `.\build.bat "./app-html"` (and `.\build.bat "./app-html" dev` when it applies).
   - For risky changes in `/src`, work in an isolated copy first, as `AGENTS.md` says.

## From a generated `ui.zig` to an interactive `ui.zig`

A freshly translated `app-html/ui.zig` looks like this:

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

When you add state (`Store`), callbacks or drag:

- If you only add `.draggable(...)`, `.solid()`, `.hover_of(...)` or `.active_of(...)` with no outside state: do it directly inside `buildUi(a)`.
- If you add `Store(T)` and `on_click_fn`: declare a `const AppState = struct { ... };` used by `runMain()`, initialize the `Store`s with their `defer` **before** `buildUi(a, &state)`, and pass `state: *AppState` to `buildUi(a, &state)`.
- See the complete, compilable examples in [`INTERACTIVITY.md`](INTERACTIVITY.md).
