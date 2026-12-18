# `html2zig` translator reference (HTML `<body>` + Tailwind → Zig UI)

Implementation: `src/translator/` (`parser.zig`, `tailwind.zig`, `codegen.zig`, `html2zig.zig`).

## Usage and commands

The repository keeps no HTML files and has no local build scripts. The translator is an optional
tool for an HTML + Tailwind sketch the developer hands over; run it in your own cloud sandbox, never
on the developer's PC. `-Dhtml` is required: without it both steps fail with a message.

```bat
zig build html-to-zig -Dhtml=sketch.html -Dout=src/app/view.zig -Dtitle="Mi App" -Dwidth=1000 -Dheight=700
zig build html-to-zig -Dhtml=sketch.html -Dmodule=true -Dout=src/app/view.zig    :: emits only buildUi(a), no main()
zig build emit-html -Dhtml=sketch.html                                          :: prints the .zig to stdout without writing a file
```

Never overwrite an interactive `src/app/ui.zig` with the translator unless the developer asks.

## HTML rules

- **Only `<body>...</body>`**: accepts a `<body>...</body>` fragment or a whole HTML document (it ignores `<!DOCTYPE>`, `<head>`, `<style>`, `<script>` and `<!-- ... -->` comments). Without `<body>` it fails with `MissingBodyTag`.
- **Optional window metadata**:
  - `<title>Mi App</title>` (in a whole document) or `<body data-title="Mi App" data-width="1100" data-height="680">`.
  - The CLI flags `--title`, `--width` and `--height` take priority over the HTML.
- **`id="..."` attribute**:
  - Sanitized into valid Zig `snake_case` (`id="btn-save"` → `const btn_save = ...`).
  - Duplicates get a suffix (`_2`, `_3`); Zig keywords (`var`, `type`, etc.) get `_el`.
- **Tag mapping**:
  - `<div>`, `<section>`, `<main>`, `<header>`, `<footer>`, `<nav>`, `<aside>`, `<article>`, `<ul>`, `<ol>`, `<li>`, `<form>` → `ui.div(a)`.
  - `<p>`, `<span>`, `<h1>`..`<h6>`, `<a>`, `<label>`, `<strong>`, `<b>`, `<em>`, `<i>`, `<small>`, `<code>`, `<pre>` (when they hold only text/`<br>` and are not flex containers) → `ui.textNode(a, "...")`.
  - `<button>` with plain text → `ui.button(a, "...")`; with nested HTML children (e.g. `<svg>`) → `ui.button(a, "")` + `.children(&.{ ... })`.
  - `<svg ...>...</svg>` → captured whole as `ui.svg(a, "<svg ...>...</svg>")` (its `<path>`/`<g>` are not turned into `div`s), inheriting `currentColor` from its parent.
  - `<img src="..." width="..." height="...">` → `ui.image(a, "...")` (supports a file path, `data:image/...;base64,...`, base64 or an `https://` URL).
  - `<textarea placeholder="...">value</textarea>` → `ui.inputText(a)` (multi-line by default) with `.placeholder(...)`, `.value(...)` and all its Tailwind styles.
  - `<input placeholder="..." value="...">` → `ui.inputText(a)` with `.multiline(false)`, `.placeholder(...)`, `.value(...)` and Tailwind styles.
  - `<hr>` → a `1px`-high `ui.div(a)` (`wFull().h(ui.px(1)).bg(0xE5E7EB)` by default).
  - `<br>` inside text → `\n`.
  - Decoded entities: `&amp;`, `&lt;`, `&gt;`, `&quot;`, `&apos;`, `&nbsp;`, `&#NNN;`, `&#xHHH;`.
- **Unwrapping `<body>`**:
  - If `<body>` has no `class` and exactly one child element, that child becomes `root` directly.
  - If `<body>` has a `class` or several children, `<body>` is emitted as `root` (`ui.div(a)`) with `.wFull().hScreen()` by default when it sets no size.

## Supported Tailwind CSS classes

| Category | Supported classes |
|---|---|
| **Display and flex** | `block`, `inline`, `inline-block`, `flex`, `inline-flex`, `hidden`, `flex-row`, `flex-col`, `flex-wrap`, `flex-nowrap`, `flex-1`, `flex-auto`, `flex-initial`, `flex-none`, `grow`, `grow-0`, `shrink`, `shrink-0`, `basis-*` |
| **Alignment** | `justify-start`, `justify-end`, `justify-center`, `justify-between`, `justify-around`, `justify-evenly`, `items-start`, `items-end`, `items-center`, `items-stretch`, `self-start`, `self-end`, `self-center`, `self-stretch` |
| **Sizes** | `w-*`, `h-*`, `size-*`, `min-w-*`, `min-h-*`, `max-w-*`, `max-h-*`: `full`, `screen`, `dvh`/`svh`/`lvh`, `dvw`/`svw`/`lvw`, `auto`, `px`, numeric scale (`n * 4px`, incl. `0.5`/`1.5`/etc.), fractions (`1/2`, `2/3`, `5/12`...), named widths (`w-3xs`..`w-7xl`), arbitrary `[120px]`, `[50%]`, `[20rem]`, `[80dvh]`, `[50vw]`, and `calc(<viewport-height> +/- <px|rem>)` |
| **Aspect ratio** | `aspect-video`, `aspect-square`, `aspect-[width/height]` |
| **Shadow** | `shadow-2xl` (layered SDF; native CPU approximation) |
| **Spacing** | `p-*`, `px-*`, `py-*`, `pt-*`, `pr-*`, `pb-*`, `pl-*`, `m-*`, `mx-*`, `my-*`, `mt-*`, `mr-*`, `mb-*`, `ml-*` (incl. negatives such as `-mt-2`), `gap-*` (scale `n * 4px`, `px`, `[...]`) |
| **Positioning** | `static`, `relative`, `absolute`, `fixed`, `sticky`, `top-*`, `right-*`, `bottom-*`, `left-*`, `inset-*`, `inset-x-*`, `inset-y-*` (incl. negatives and `[...]`) |
| **Z-index** | `z-auto`, `z-<integer>`, `-z-<integer>`, `z-[<integer>]` |
| **Colors** | `bg-*`, `text-*`, `placeholder:text-*`, `border-*`, `outline-*`, `ring-*`: `black`, `white`, `transparent`, the 22 Tailwind families (`slate`, `gray`, `zinc`, `neutral`, `stone`, `red`, `orange`, `amber`, `yellow`, `lime`, `green`, `emerald`, `teal`, `cyan`, `sky`, `blue`, `indigo`, `violet`, `purple`, `fuchsia`, `pink`, `rose`) in shades `50..950`, arbitrary hex `[#RGB]`/`[#RRGGBB]`/`[#RRGGBBAA]`, and opacity `/0`..`/100` or `/[0.35]` |
| **Typography** | `text-xs` (12) up to `text-9xl` (128) (ignores a `/line-height` suffix such as `text-sm/6`), arbitrary `text-[13px]` / `text-[1.02rem]` (with Tailwind's cascade priority over static utilities); line height `leading-none`/`tight`/`snug`/`normal`/`relaxed`/`loose`, `leading-<n>`, `leading-[...]` |
| **Radius** | `rounded`, `rounded-none`, `rounded-xs`/`sm`/`md`/`lg`/`xl`/`2xl`/`3xl`/`full`, `rounded-[...]`, and per side/corner (`rounded-t-*`, `rounded-tl-*`, etc.) |
| **Border and outline** | `border`, `border-<n>`, `border-[...]`, `border-<color>`, `border-l`, `border-l-<n>` → inner borders; `outline*`, `ring*` → `Element.outline` (outer) |
| **Scale, scroll and cursor** | `scale-0`..`scale-200`, `scale-[1.15]`, `cursor-pointer`, `cursor-grab`, `cursor-grabbing`, `cursor-default`, `resize-none`, `box-border`, `[scrollbar-width:thin]`, `[scrollbar-color:#RRGGBB_transparent]`; `overflow-y-auto`/`overflow-auto` on `<textarea>` |
| **States** | `hover:*`, `focus:*`, `focus-within:*`, `active:*` prefixes on colors, font size, scale, radius, border, outline, sizes, gap, `z-*`, cursor and display |

## Unsupported classes

Classes with no equivalent in `motor.ui` yet (for example `shadow-lg`, `font-bold`, `transition-*`, and container clipping/scrolling) **do not break** the translation: the generated code lists them in a `// unsupported classes: ...` line right above the element, so the AI agent or the user sees them at once. Internal overflow of `ui.inputText` is handled by the native control.
