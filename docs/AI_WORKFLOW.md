# Workflow for AI agents (`ui.zig` → interactivity)

This document defines how an AI agent writes and changes the app's UI in Zig.

## Core principle

- **The UI lives in Zig.** `src/app/ui.zig` (entry) and `src/app/ui/` hold the whole interface, written with `@import("motor").ui`. The repository keeps no HTML files.
- **Optional HTML sketch.** If the developer hands over an HTML + Tailwind sketch (only `<body>...</body>`, Tailwind classes and `id="..."`, no JavaScript), `html2zig` can translate it into a starting `.zig` file: `zig build html-to-zig -Dhtml=<file> -Dout=<file.zig>` (see [`HTML_TAILWIND.md`](HTML_TAILWIND.md)). The sketch is not committed.
- **The AI brings the `.zig` to life.** The agent edits the `.zig` directly to add behavior: `draggable`, `.solid()` collisions, `ui.stores`, `ui.textStore`, `on_click_fn`, `hover_of`/`active_of` states, `z-index` changes, etc.
- **Nothing is downloaded, installed or built on the developer's PC** (not even Zig for `zig fmt`). Every build and test runs in GitHub Actions; the developer tries the work in the canary app once its pull request is merged.

## Step by step

```text
1. Developer asks for a screen or change   -> in words, or with an HTML sketch to translate
2. AI edits src/app/ui.zig / src/app/ui/   -> using the real APIs in docs/UI_API.md and docs/INTERACTIVITY.md
3. AI pushes its branch                    -> GitHub Actions: format, tests, builds (docs/GIT_WORKFLOW.md)
4. CI green: AI opens a PR to canary       -> Conventional Commit title, Spanish summary
5. AI squash-merges it                     -> release.yml publishes the next canary
6. Developer tries it in the canary app    -> it updates itself to the new version
7. Not right? AI keeps working on a branch -> green CI, new PR to canary, next canary build
```

## Critical rules for the AI

1. **Never overwrite a `ui.zig` that already has interactive logic.**
   - Running `zig build html-to-zig` with `-Dout=src/app/ui.zig` overwrites it.
   - For a visual change to an interactive file, edit the `.zig` directly (or confirm before regenerating from HTML).
   - If a view will be regenerated from HTML often, use `--module` (`zig build html-to-zig -Dhtml=<file> -Dmodule=true -Dout=src/app/view.zig`) to keep the pure view apart from the `main.zig` file that holds the logic.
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
   - Push your branch: GitHub Actions runs `zig fmt --check`, every test and the builds (`docs/GIT_WORKFLOW.md`). Never download, install, build or test anything on the developer's PC.
   - Open the pull request to `canary` when CI is green and squash-merge it; the developer tries the new canary build.

## From a generated `ui.zig` to an interactive `ui.zig`

A freshly translated `src/app/ui.zig` looks like this:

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
