# golayout

Motor nativo de UI y renderizado 2D para Windows escrito desde cero en **Zig** (sin librerías externas, sin navegador, sin Electron). Compila interfaces nativas en ejecutables mínimos (~120 KB en release) con cero asignaciones de memoria por frame en el bucle de renderizado.

## Estructura del proyecto

```text
/bin          Solo los ejecutables finales compilados (ej. app-html.exe, app-zig.exe)
/src          Motor en Zig (@import("motor")): Win32, layout, fuente TTF, rasterizador CPU, shaders HLSL (src/shaders), UI y traductor html2zig.
              Cada archivo de más de 500 líneas es una fachada con sus partes en la carpeta del mismo nombre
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
.\build.bat dev "./app-html" launcher             :: exe + DLL + pak -> bin\app-html-dev.exe, .dll y .pak

:: Ejecutar y probar
zig build run -Dapp=app-zig                       :: ejecuta app-zig
zig build run-html                                :: ejecuta app-html (desde app-html/ui.zig)
zig build test                                    :: corre todos los tests unitarios (layout, font, raster, ui, traductor)
```

## Launcher: exe, DLL y pak

Con `launcher` (así compila CI cada release dev), la app queda en cuatro archivos:

- `<nombre>.exe`: solo el primer cuadro. Abre la ventana de la app (mismo título y tamaño), dibuja por CPU el océano con un poco de movimiento en 2D (luz bajo la superficie, algas que se mecen, tiburones lejanos nadando con su sombra en el fondo, con la silueta medida de sus modelos 3D) y el spinner abajo a la derecha, al refresco de la pantalla hasta 120 Hz, y no trae nada de la app. "Actualizando" aparece junto al spinner solo mientras de verdad busca o baja una versión.
- `<nombre>.dll`: Direct3D 11 y toda la app.
- `<nombre>.pak`: los modelos 3D con sus texturas, que la DLL carga al iniciar.
- `<nombre>.engine.dll`: la base local (SQLite) y las actualizaciones. El exe no lo trae: lo baja la primera vez.

Cómo arranca:

- El exe busca la `.dll` y el `.pak` en su misma carpeta. Si falta alguno, la DLL no carga o la app dice que no, se queda en "Actualizando" y revisa cada 2 s; vuelve a intentar apenas cambia alguno de los dos archivos.
- El exe no trae `engine.dll`. La primera vez (sin nada en `%LOCALAPPDATA%\<app>\latest`) baja `engine.dll` del servidor de versiones, comprobado con su tamaño y SHA-256, y el engine baja el core y el pak; esa vez dice "Actualizando".
- Las siguientes veces, antes del primer cuadro el exe carga `engine.dll` y mira `latest\`, sin red. Si `latest\` tiene una versión completa (manifiesto y archivos intactos), el primer cuadro muestra solo el spinner y el core carga enseguida, aunque la caché de versiones haya vencido. Unos segundos después de abrir, el engine pregunta al servidor en segundo plano; si hay una versión nueva la deja en `update\` y se aplica al abrir la próxima vez.
- Los shaders de DX11 se compilan una sola vez, en el build (`src/tools/hlslpack.zig`), y la app los trae listos; DX11 prepara el dispositivo mientras la CPU dibuja los primeros cuadros.
- Una versión más vieja que el propio exe nunca es la meta: si la caché la nombra, el engine pregunta al servidor; si el servidor la nombra, la app abre lo que ya tiene sin volver atrás.
- Hay una sola ventana: la app toma la del exe y dibuja en ella, primero por CPU y después con DX11. No se cierra ni se abre otra.
- El spinner lo dibuja un hilo propio, así que sigue fluido aunque arrastres o redimensiones la ventana.
- El exe no revisa versiones: la DLL decide si corre en ese exe y con ese pak (`src/launcher/abi.zig`: `host_contract` para el exe, `pak_contract` para el pak). Si dice que no, el exe se queda en "Actualizando". Así el exe puede quedarse igual por muchos releases; una DLL nueva sigue aceptando los exes viejos desde `min_host_contract`.
- Versiones: la DLL y el pak llevan la del release. CI la pide a Turso antes de compilar: la última de ese ambiente más uno, empezando en 0.0.1 y contando 0.0.9, 0.1.0 ... 0.9.9, 1.0.0. Dev y prod cuentan por separado. En builds locales es 0.0.0, o la que pases con `APP_VERSION`. El exe lleva la misma versión que la DLL y el pak de su release. Todas las versiones son compatibles hacia atrás: un exe anterior (por ejemplo 0.0.1) carga cualquier DLL y pak más nuevos; solo el primer cuadro por CPU del exe necesita el exe nuevo para verse. En builds locales el exe usa `LAUNCHER_VERSION` si la pasas (por defecto la de la app).
- Para vaciar la base de versiones: workflow "Turso reset" en Actions, escribiendo `BORRAR TODO`. El próximo push a main vuelve a 0.0.1.
- En `dev`, la consola dev muestra cada paso del launcher (`[launcher] ...`): qué archivos encontró, sus versiones, cada error y cuándo abre la app. La app sigue escribiendo en la misma consola. No se escribe ningún archivo de log en `%LOCALAPPDATA%\<app>` (los builds con launcher no llevan perflog).
- El texto "Actualizando" del exe viene de `src/launcher/loader_text.bin`; se regenera con `zig build loader-text` (en Windows lee el WOFF2 de Lato; en otros sistemas pasa un TTF con `-Dloader_font`).

## Teclas y variables en modo `dev`

- **F1**: HUD en pantalla con tres líneas: FPS, ms por cuadro y API de render.
- **VSync** siempre activo: los FPS siguen el refresco del monitor (60 Hz → 60, 75 Hz → 75), con tope de 120.
- **F2**: Ventana independiente de componentes estilo DevTools (layout/paint por elemento).
- **Consola de registro** (`app-html`): se abre detrás de la app y muestra cada envío del input: primero los archivos adjuntos como `[nombre.extensión](ruta completa)` y luego el mensaje.
- `GOLAYOUT_LOG`: ruta del archivo de log de rendimiento (por defecto junto al `.exe`).
- `GOLAYOUT_PROFILE_CSV`: escribe una fila CSV por frame con tiempos por fase en ms.

## Documentación para agentes de IA (`/docs`)

- [`docs/WORKFLOW_IA.md`](docs/WORKFLOW_IA.md) — Cómo trabajar el flujo HTML (solo UI) → `ui.zig` → agregar interactividad en Zig.
- [`docs/UI_API.md`](docs/UI_API.md) — Referencia completa y exacta de `@import("motor").ui`, `Element` y `Style`.
- [`docs/INTERACTIVIDAD.md`](docs/INTERACTIVIDAD.md) — Recetas compilables de drag, colisiones sólidas, `z-index`, `Store(T)`, `textStore` y clicks.
- [`docs/HTML_TAILWIND.md`](docs/HTML_TAILWIND.md) — Referencia del traductor `html2zig` y clases Tailwind soportadas.
- [`docs/ARQUITECTURA_RENDIMIENTO.md`](docs/ARQUITECTURA_RENDIMIENTO.md) — Arquitectura interna de `/src`, reglas de memoria, repintado parcial y pruebas seguras en Windows.
