# golayout

Motor nativo de UI y renderizado 2D para Windows escrito desde cero en **Zig** (sin librerías externas, sin navegador, sin Electron). Compila interfaces nativas en ejecutables mínimos (~120 KB en release) con cero asignaciones de memoria por frame en el bucle de renderizado.

## Estructura del proyecto

```text
/bin          Solo los ejecutables finales compilados (ej. app-html.exe, app-zig.exe)
/src          Motor en Zig (@import("motor")): Win32, layout, fuente TTF, rasterizador CPU, UI y traductor html2zig
/app-zig      Aplicación demo escrita directamente en Zig usando @import("motor")
/app-html     Flujo UI-en-HTML: maquetado en index.html -> traducción a ui.zig editable -> vida agregada en Zig
/docs         Documentación técnica en Markdown diseñada para agentes de IA
AGENTS.md     Reglas no negociables y guía de referencia rápida para agentes de IA
build.zig     Sistema de compilación Zig por app seleccionada
build.bat     Atajos de compilación por ruta para Windows
```

## Flujo de trabajo: HTML → `ui.zig` → IA → `.exe`

El HTML se usa **únicamente para diseñar la UI visual** (estructura, layout, colores, tamaños y `id="..."`). El comportamiento y la interactividad viven en Zig sobre `ui.zig`.

1. **Maquetar la UI en HTML + Tailwind** dentro de `app-html/index.html` (solo `<body>...</body>`). Usa atributos `id="..."` en los elementos que luego serán interactivos:
   ```html
   <body>
     <div class="w-full h-dvh bg-black p-6 flex flex-col gap-4">
       <div id="tarjeta" class="w-40 h-32 rounded-lg bg-blue-500 flex items-center justify-center">
         <p class="text-white">Arrástrame</p>
       </div>
       <button id="btn_accion" class="px-4 py-2 rounded-md bg-emerald-600 text-white">Acción</button>
     </div>
   </body>
   ```
2. **Traducir HTML a `.zig` (sin compilar `.exe`)**:
   ```bat
   build.bat translate
   ```
   Esto genera `app-html/ui.zig` con código Zig limpio usando `@import("motor").ui` y conservando los `id` como nombres de variable (`tarjeta`, `btn_accion`).
3. **Previsualizar y validar el diseño**:
   ```bat
   zig build run-html
   ```
   O compilar a `bin\app-html.exe`:
   ```bat
   .\build.bat "./app-html"
   ```
   Si quieres ajustar el diseño visual, edita `app-html/index.html`, vuelve a correr `.\build.bat translate` y vuelve a previsualizar.
4. **Darle vida a `app-html/ui.zig` con un agente IA**:
   Cuando la UI te guste, pídele al agente IA que edite `app-html/ui.zig` para agregar `draggable`, colisiones `.solid()`, estado reactivo `ui.stores`, `ui.textStore`, `on_click_fn`, lógica o animaciones.
   > `.\build.bat "./app-html"` **nunca sobrescribe** `app-html/ui.zig`; solo `.\build.bat translate` o `zig build html-to-zig` regeneran desde HTML.
5. **Compilar el `.exe` final** en `bin\`:
   ```bat
   .\build.bat "./app-html"
   ```

## Comandos rápidos

```bat
:: Traducir HTML -> Zig UI (NO compila .exe ni ensucia bin/)
.\build.bat translate                             :: app-html\index.html -> app-html\ui.zig
.\build.bat translate "./app-html"                :: detecta index.html -> ui.zig en esa carpeta
.\build.bat translate vista.html salida.zig       :: rutas personalizadas
zig build html-to-zig -Dhtml=a.html -Dout=b.zig   :: equivalente con zig build
zig build emit-html                               :: imprime el .zig en consola sin escribir archivo

:: Compilar UNA app elegida por ruta en bin/ (carpeta o archivo .zig)
.\build.bat "./app-html"                          :: release: app-html\ui.zig   -> bin\app-html.exe
.\build.bat "./app-zig"                           :: release: app-zig\main.zig  -> bin\app-zig.exe
.\build.bat "./app-html" dev                      :: dev:     consola de registro + F1/F2 -> bin\app-html-dev.exe
.\build.bat dev "./app-zig"                       :: dev:     sin consola + F1/F2 -> bin\app-zig-dev.exe
.\build.bat "app-html/ui.zig"                     :: archivo .zig directo       -> bin\app-html.exe
.\build.bat dev "./app-html" launcher             :: la app como DLL + launcher -> bin\app-html-dev.exe y bin\app-html-dev.dll

:: Ejecutar y probar
zig build run -Dapp=app-zig                       :: ejecuta app-zig
zig build run-html                                :: ejecuta app-html (desde app-html/ui.zig)
zig build test                                    :: corre todos los tests unitarios (layout, font, raster, ui, traductor)
```

## Launcher: la app como DLL

Con `launcher` (así compila CI cada release dev), la app queda en `<nombre>.dll` y `<nombre>.exe` es un launcher chico que trae esa DLL adentro:

- Al abrir el exe, busca `<nombre>.dll` en su misma carpeta. Si está y es igual o más nueva que la que trae adentro, carga esa.
- Si no está, es más vieja o no carga, escribe la DLL que trae junto al exe (o en `%TEMP%` si esa carpeta no se puede escribir) y carga esa.
- Para probar una versión nueva sin cambiar el exe: baja solo la `.dll` del release nuevo, ponla junto al exe viejo y ábrelo.
- La versión es el número del run de CI (`dev-<n>`); los builds locales son la versión 0 y siempre usan la DLL que traen.
- En `dev`, la consola dev muestra cada paso del launcher (`[launcher] ...`): qué DLL encontró, si la extrajo, qué versión cargó y cualquier error. La app sigue escribiendo en la misma consola.
- Si cambia el contrato entre exe y DLL (`src/launcher/abi.zig`), hace falta el exe de esa misma release.

## Teclas y variables en modo `dev`

- **F1**: HUD en pantalla (FPS, uso de CPU, backend).
- **F2**: Ventana independiente de componentes estilo DevTools (layout/paint por elemento).
- **F3**: Alternar VSync.
- **Consola de registro** (`app-html`): se abre detrás de la app y muestra cada envío del input: primero los archivos adjuntos como `[nombre.extensión](ruta completa)` y luego el mensaje.
- `GOLAYOUT_LOG`: ruta del archivo de log de rendimiento (por defecto junto al `.exe`).
- `GOLAYOUT_PROFILE_CSV`: escribe una fila CSV por frame con tiempos por fase en ms.

## Documentación para agentes de IA (`/docs`)

- [`docs/WORKFLOW_IA.md`](docs/WORKFLOW_IA.md) — Cómo trabajar el flujo HTML (solo UI) → `ui.zig` → agregar interactividad en Zig.
- [`docs/UI_API.md`](docs/UI_API.md) — Referencia completa y exacta de `@import("motor").ui`, `Element` y `Style`.
- [`docs/INTERACTIVIDAD.md`](docs/INTERACTIVIDAD.md) — Recetas compilables de drag, colisiones sólidas, `z-index`, `Store(T)`, `textStore` y clicks.
- [`docs/HTML_TAILWIND.md`](docs/HTML_TAILWIND.md) — Referencia del traductor `html2zig` y clases Tailwind soportadas.
- [`docs/ARQUITECTURA_RENDIMIENTO.md`](docs/ARQUITECTURA_RENDIMIENTO.md) — Arquitectura interna de `/src`, reglas de memoria, repintado parcial y pruebas seguras en Windows.
