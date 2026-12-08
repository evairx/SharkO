# Referencia del traductor `html2zig` (HTML `<body>` + Tailwind → Zig UI)

Implementación: `src/translator/` (`parser.zig`, `tailwind.zig`, `codegen.zig`, `html2zig.zig`).

## Uso y comandos

```bat
:: Traducir app-html/index.html -> app-html/ui.zig (NO compila .exe ni ensucia bin/)
.\build.bat translate
.\build.bat translate "./app-html"
.\build.bat translate ruta\vista.html ruta\ui.zig

:: Con zig build (el traductor vive en src/translator/ y corre como herramienta interna)
zig build html-to-zig
zig build html-to-zig -Dhtml=app-html/index.html -Dout=app-html/ui.zig -Dtitle="Mi App" -Dwidth=1000 -Dheight=700
zig build html-to-zig -Dmodule=true -Dout=app-html/vista.zig   :: emite solo buildUi(a), sin main()
zig build emit-html                                           :: imprime el .zig a stdout sin escribir archivo
```

## Reglas de HTML

- **Solo `<body>...</body>`**: acepta un fragmento `<body>...</body>` o un documento HTML completo (ignora `<!DOCTYPE>`, `<head>`, `<style>`, `<script>` y comentarios `<!-- ... -->`). Si falta `<body>`, falla con `MissingBodyTag`.
- **Metadatos opcionales de ventana**:
  - `<title>Mi App</title>` (si viene documento completo) o `<body data-title="Mi App" data-width="1100" data-height="680">`.
  - Los flags CLI `--title`, `--width`, `--height` tienen prioridad sobre el HTML.
- **Atributo `id="..."`**:
  - Se sanitiza a `snake_case` válido en Zig (`id="btn-guardar"` → `const btn_guardar = ...`).
  - Duplicados reciben sufijo (`_2`, `_3`); palabras reservadas de Zig (`var`, `type`, etc.) reciben `_el`.
- **Mapeo de etiquetas**:
  - `<div>`, `<section>`, `<main>`, `<header>`, `<footer>`, `<nav>`, `<aside>`, `<article>`, `<ul>`, `<ol>`, `<li>`, `<form>` → `ui.div(a)`.
  - `<p>`, `<span>`, `<h1>`..`<h6>`, `<a>`, `<label>`, `<strong>`, `<b>`, `<em>`, `<i>`, `<small>`, `<code>`, `<pre>` (si contienen solo texto/`<br>` y no son contenedores flex) → `ui.textNode(a, "...")`.
  - `<button>` con texto plano → `ui.button(a, "...")`; con hijos HTML anidados (ej. `<svg>`) → `ui.button(a, "")` + `.children(&.{ ... })`.
  - `<svg ...>...</svg>` → se captura íntegramente como `ui.svg(a, "<svg ...>...</svg>")` (sin convertir `<path>`/`<g>` en `div`), heredando `currentColor` del padre.
  - `<img src="..." width="..." height="...">` → `ui.image(a, "...")` (soporta ruta de archivo, `data:image/...;base64,...`, base64 o URL `https://`).
  - `<textarea placeholder="...">valor</textarea>` → `ui.inputText(a)` (multilínea por defecto) con `.placeholder(...)`, `.value(...)` y todos sus estilos Tailwind.
  - `<input placeholder="..." value="...">` → `ui.inputText(a)` con `.multiline(false)`, `.placeholder(...)`, `.value(...)` y estilos Tailwind.
  - `<hr>` → `ui.div(a)` de `1px` de alto (`wFull().h(ui.px(1)).bg(0xE5E7EB)` por defecto).
  - `<br>` dentro de texto → `\n`.
  - Entidades decodificadas: `&amp;`, `&lt;`, `&gt;`, `&quot;`, `&apos;`, `&nbsp;`, `&#NNN;`, `&#xHHH;`.
- **Desenvoltura de `<body>`**:
  - Si `<body>` no tiene `class` y contiene exactamente un elemento hijo, ese hijo se convierte directamente en `root`.
  - Si `<body>` tiene `class` o múltiples hijos, `<body>` se emite como `root` (`ui.div(a)`) con `.wFull().hScreen()` por defecto si no especifica tamaño.

## Clases Tailwind CSS soportadas

| Categoría | Clases soportadas |
|---|---|
| **Display y Flex** | `block`, `inline`, `inline-block`, `flex`, `inline-flex`, `hidden`, `flex-row`, `flex-col`, `flex-wrap`, `flex-nowrap`, `flex-1`, `flex-auto`, `flex-initial`, `flex-none`, `grow`, `grow-0`, `shrink`, `shrink-0`, `basis-*` |
| **Alineación** | `justify-start`, `justify-end`, `justify-center`, `justify-between`, `justify-around`, `justify-evenly`, `items-start`, `items-end`, `items-center`, `items-stretch`, `self-start`, `self-end`, `self-center`, `self-stretch` |
| **Dimensiones** | `w-*`, `h-*`, `size-*`, `min-w-*`, `min-h-*`, `max-w-*`, `max-h-*`: `full`, `screen`, `dvh`/`svh`/`lvh`, `dvw`/`svw`/`lvw`, `auto`, `px`, escala numérica (`n * 4px`, incl. `0.5`/`1.5`/etc.), fracciones (`1/2`, `2/3`, `5/12`...), anchos nominales (`w-3xs`..`w-7xl`), arbitrarios `[120px]`, `[50%]`, `[20rem]`, `[80dvh]`, `[50vw]`, y `calc(<viewport-height> +/- <px|rem>)` |
| **Relación de aspecto** | `aspect-video`, `aspect-square`, `aspect-[width/height]` |
| **Sombra** | `shadow-2xl` (SDF en capas; aproximación CPU nativa) |
| **Espaciado** | `p-*`, `px-*`, `py-*`, `pt-*`, `pr-*`, `pb-*`, `pl-*`, `m-*`, `mx-*`, `my-*`, `mt-*`, `mr-*`, `mb-*`, `ml-*` (incl. negativos `-mt-2`), `gap-*` (escala `n * 4px`, `px`, `[...]`) |
| **Posicionamiento** | `static`, `relative`, `absolute`, `fixed`, `sticky`, `top-*`, `right-*`, `bottom-*`, `left-*`, `inset-*`, `inset-x-*`, `inset-y-*` (incl. negativos y `[...]`) |
| **Z-index** | `z-auto`, `z-<entero>`, `-z-<entero>`, `z-[<entero>]` |
| **Colores** | `bg-*`, `text-*`, `placeholder:text-*`, `border-*`, `outline-*`, `ring-*`: `black`, `white`, `transparent`, las 22 familias Tailwind (`slate`, `gray`, `zinc`, `neutral`, `stone`, `red`, `orange`, `amber`, `yellow`, `lime`, `green`, `emerald`, `teal`, `cyan`, `sky`, `blue`, `indigo`, `violet`, `purple`, `fuchsia`, `pink`, `rose`) en tonos `50..950`, hex arbitrario `[#RGB]`/`[#RRGGBB]`/`[#RRGGBBAA]`, y opacidad `/0`..`/100` o `/[0.35]` |
| **Tipografía** | `text-xs` (12) hasta `text-9xl` (128) (ignora sufijo `/line-height` como `text-sm/6`), arbitrario `text-[13px]` / `text-[1.02rem]` (con prioridad de cascada Tailwind sobre utilidades estáticas); interlineado `leading-none`/`tight`/`snug`/`normal`/`relaxed`/`loose`, `leading-<n>`, `leading-[...]` |
| **Radio** | `rounded`, `rounded-none`, `rounded-xs`/`sm`/`md`/`lg`/`xl`/`2xl`/`3xl`/`full`, `rounded-[...]`, y por lado/esquina (`rounded-t-*`, `rounded-tl-*`, etc.) |
| **Borde y contorno** | `border`, `border-<n>`, `border-[...]`, `border-<color>`, `border-l`, `border-l-<n>` → bordes interiores; `outline*`, `ring*` → `Element.outline` (exterior) |
| **Escala, scroll y cursor** | `scale-0`..`scale-200`, `scale-[1.15]`, `cursor-pointer`, `cursor-grab`, `cursor-grabbing`, `cursor-default`, `resize-none`, `box-border`, `[scrollbar-width:thin]`, `[scrollbar-color:#RRGGBB_transparent]`; `overflow-y-auto`/`overflow-auto` en `<textarea>` |
| **Estados** | Prefijos `hover:*`, `focus:*`, `focus-within:*`, `active:*` sobre colores, tamaño de fuente, escala, radio, borde, contorno, dimensiones, gap, `z-*`, cursor y display |

## Clases no soportadas

Las clases que aún no tienen equivalente en `motor.ui` (por ejemplo `shadow-lg`, `font-bold`, `transition-*`, y el clipping/scroll de contenedores) **no rompen** la traducción: se documentan como comentario `// unsupported classes: ...` justo encima del elemento generado para que el agente IA o el usuario las vean de inmediato. El overflow interno de `ui.inputText` sí se maneja por el control nativo.
