# Application architecture (exe, core, engine, pak) and where things live

Reference for AI agents. Read it before you change the launcher, the engine, the build, the release
pipeline or anything that crosses a DLL boundary. Engine internals (layout, raster, renderer
invariants) are in [`ARCHITECTURE_PERFORMANCE.md`](ARCHITECTURE_PERFORMANCE.md).

## One application, one source tree

The repository builds one product. `src/` holds both the engine (our UI framework and renderer,
imported as `@import("motor")`) and the app in `src/app/`. There is no separate app folder and no
demo app. The build name (`-Dname`: `SharkO`, `SharkO-canary`, `SharkO-rc`) names the files in
`bin/`, the data folder under `%LOCALAPPDATA%` and the files a local build loads.

## What ships: four files

| Release asset | Built as (`-Dname=<n>`) | Source | Role |
|---|---|---|---|
| `SharkO-<version>-windows-x64.exe` | `<n>.exe` | `src/launcher/` | Launcher. Creates the window and draws the first frame on the CPU (sea, kelp, sharks), loads `engine.dll`, picks the versions to run, then hands its own window to the core. Carries no engine and no app code. |
| `core.dll` | `<n>.dll` | `src/launcher/app_dll.zig` + `src/app/` + engine | The app. Exports `app_semver` and `app_run`, adopts the exe's `HWND`, runs the UI with the DX11 renderer. |
| `engine.dll` | `<n>.engine.dll` | `src/engine/` + `third_party/sqlite/` | The only code with SQLite. Version cache (`data\cache.db`), update checks (the channel branch's `version.json`) and downloads from GitHub Releases, staging of new versions, and the user's presentations (`data\decks.db`) through the `DeckStore` API. |
| `assets.pak` | `<n>.pak` | `src/launcher/pak.zig`, packed by `src/tools/glbpack.zig` | The app's models (sharks, only the clips in `src/app/models/clips.txt`), Lato fonts as TTF, logos. Deflated. |

Releases rename the built files to the asset names above. A local build (version `0.0.0`) has
updates turned off and loads the files named after itself from next to the exe
(`SharkO-canary.dll` next to `SharkO-canary.exe`), copying them into its own `latest\`. Only
CI's compile checks make such builds; nobody distributes them.

## One app per channel

| Channel      | Branch       | Built as (`-Dname`, `-Dupdate_env`) | Data folder                    | Old data folder (moved) | DevTools |
|--------------|--------------|-------------------------------------|--------------------------------|-------------------------|----------|
| `canary`     | `canary`     | `SharkO-canary`, `canary`           | `%LOCALAPPDATA%\SharkO-canary` | `app-html-canary`       | on       |
| `rc`         | `rc`         | `SharkO-rc`, `rc`                   | `%LOCALAPPDATA%\SharkO-rc`     | `app-html-rc`           | on       |
| `production` | `production` | `SharkO`, `production`              | `%LOCALAPPDATA%\SharkO`        | `app-html`              | off      |

The old folder comes from `-Dupdate_env` (`legacyName` in `build.zig`, launcher option
`legacy_name`) and only acts in builds with updates on (`-Dapp_version` other than `0.0.0`):

- **The exe keeps its download name.** A user downloads `SharkO-<version>-windows-x64.exe` and the
  exe never renames itself (developer, 2026-12-20: renaming broke opening the same file again, above
  all on a OneDrive Desktop). `exe_path` is wherever the file is; an exe update (`latest\app.exe`)
  replaces that same file and `--after` restarts reopen it. 0.1.0-canary.18 to .31 renamed
  themselves to `SharkO Canary.exe`, `SharkO RC.exe` or `SharkO.exe`; those files keep working.
- **Moving the old data folder** (`src/launcher/migrate.zig`), before the new root is created: if
  `%LOCALAPPDATA%\<old name>` exists and the new root does not, the whole folder is renamed (five
  tries, 200 ms apart), so `data\decks.db`, `data\boards\`, `data\codex_auth.bin`, the cache and
  `latest\` move together. Otherwise it creates the new root and moves entry by entry: what the new
  root lacks is moved; the old `latest\`, `old\` and `update\` are deleted when the new root has
  its own; `data\cache.db*` is deleted when the new one exists; anything else that exists on both
  sides is left in the old folder untouched and listed in the new root's `data\migration.log`. The
  old folder is removed only once it is empty.

Each exe reads only its own channel's `version.json` (from the branch of the same name) and updates
only to that channel's releases, so the three can be installed side by side without touching each
other's data. How the updater finds and downloads a version is in "Updates: version.json and GitHub
Releases" below.

Each channel runs one instance at a time (`src/launcher/single.zig`). The first thing the exe does,
before the console, files or window, is create the named shared memory
`Local\<build name>-instance` holding its process id. If it already exists, the new exe finds that
process's visible app window (class `appLauncherWindow`, or `golayoutZigWindow` when the core opened
its own), restores it if minimized, brings it (or its open dialog) to the front and exits with code
0, without an error or a second window. The object dies with the process, so a crash leaves nothing
behind. A restart (`--after <pid>`) waits for the old process to end before it claims the object,
and the three channels never block each other.

The exe also claims the old name's object (`Local\app-html-canary-instance` for canary): an old exe
that is already running gets focused and the new one exits before it moves any data, and an old exe
started later finds the object taken and focuses the new app instead. An old exe older than that
object is found by `single_legacy.find(<old name>)`, which works this way: if `Local\<old name>-update` exists (every exe and
engine of that channel held it), it looks for a visible app window of another process that has a
module loaded from `%LOCALAPPDATA%\<old name>\latest\`, brings that one to the front and exits.

Before the switch the dev app (`app-html-dev`, channel `dev`) updated from `main`; its last
version stays `0.8.7` and it gets no new releases.

## Contracts, not versions

`src/launcher/abi.zig` holds the compatibility numbers. All versions must stay compatible with each
other; compatibility is decided by these numbers only:

- `host_contract` / `min_host_contract`: the `Host` struct the exe passes to `app_run`. Raise
  `host_contract` only with a new exe; a DLL accepts every host from `min_host_contract` up.
- `pak_contract`: core ↔ pak format.
- `engine_contract` / `min_engine_contract`: the engine API (`src/engine/api.zig`, `Api`). A core
  that needs a newer engine than the one installed stages it into `update\` and asks for a restart
  (exit code 22).

Exit codes from `app_run`: 20 bad pak, 21 bad host, 22 needs restart. A change to any extern struct
in `abi.zig` or `src/engine/api.zig` is a contract change: add fields at the end, keep the size
checks (`Api.v2_size`, `hasDecks`), raise the number and the `min_*` only when old peers really can
no longer work.

## Versions

- Semantic Versioning 2.0: `0.1.0-canary.3`, `0.1.0-rc.1`, `0.1.0`. CI computes the number from
  the Conventional Commit types since the last production release
  (`.github/scripts/next_version.py`, rules in `AGENTS.md`); nobody types it.
- The exe, core, engine and pak of one release share its version. The binary `SemVer` in
  `abi.zig` and the pak header keep only `major.minor.patch` (`abi.parse` drops the prerelease
  part); the full text is the app's label (`v0.1.0-canary.3`) and what the updater compares.
- The updater orders versions with `versionKey` (`src/engine/engine_versions.zig`):
  `0.1.0-canary.9 < 0.1.0-rc.1 < 0.1.0 < 0.1.1-canary.1`. It never goes back to an older one.
- Tag `v<version>`, release title = the version. Canary and rc releases are prereleases; a
  production release is GitHub's latest release. Downloadable assets are named
  `SharkO-<version>-<os>-<arch>.<ext>` (today only `-windows-x64.exe`).
- `-Dapp_version` defaults to `0.0.0` = local build, updates off.

## Data on the user's machine

Everything lives under `%LOCALAPPDATA%\<build name>` (`SharkO-canary`, `SharkO-rc`, `SharkO`),
never on the Desktop or next to the exe (the installed exe is the one file outside it, wherever the
user keeps it):

```
latest\       The set in use: app.exe, core.dll, assets.pak, engine.dll, manifest
old\          The previous set (one), kept for rollback
update\       Hidden: a staged set (engine or exe changes) applied on the next start
logs\
  console.log Dev builds: a copy of everything the dev console prints (exe, engine.dll
              through the exe's log callback, core.dll, CommandCode/Codex captures), in
              order. The exe empties it on every start (after the single-instance check)
              and it stays after closing, so the developer can send the last run.
data\
  cache.db    Version cache (disposable, TTL 1 h)
  decks.db    The user's presentations (never deleted; additive migrations only)
  codex_auth.bin  Codex sign-in (access, refresh and id tokens, account id) as JSON sealed
              with DPAPI for the current Windows user; deleted when the refresh is refused
  boards\     Planificación boards: board-<n>.board (JSON), boards.json (file -> name
              shown in the app), last.txt, images\ (imported images by content hash)
```

How `logs\console.log` is written: `src/launcher/console.zig` (`startLog`) creates it empty
right after `sets.init`, writes the lines printed before that, and puts its full path in the
process environment variable `SHARKO_CONSOLE_LOG`; core.dll (`devtrace.log`, called by
`devtrace.mark` and `DevConsole.write`) opens the same file from that variable. Both open it with
append access only and write each line with one `WriteFile`, so lines from both modules stay whole
and in order, and a crash keeps every line already printed. The live "> ..." typing line of the
chat is left out (it is redrawn on every key); the sent message is logged. Under an exe older than
0.1.0-canary.54 (no variable set; the exe only self-updates on an exe contract bump) core.dll
creates the file itself, empty, in `<app>\logs\` found from its own path (`latest\core.dll`), and
sets the variable so a hot-updated core appends instead of emptying it; such a log has the core's
lines only.

The dev console never makes the app wait (`src/console_out.zig`). A Windows console stops reading
while the user selects text in it (Quick Edit), drags its window or pauses it, and every
`WriteConsoleW` made meanwhile blocks its caller; when that caller was the render thread or the
exe's window thread, the whole app froze until the console was released. Now the exe
(`launcher/console.zig`) and core.dll (`devtrace.console`, used by `devtrace.mark` and
`DevConsole`) each copy the text into a 128 KiB queue and wake one writer thread of their own,
the only code that calls the console API (writes, the live "> ..." typing line, its clearing). A
paused console stalls only that thread; text that does not fit the queue is dropped from the
console (never from `logs\console.log`, which is written before queuing) and one line says how many
lines were skipped. Only exit paths and "Presiona Enter" wait for the queue, with a time limit.

Every file and folder name under this root is English. Spanish is only for text shown in the app
(a board's name such as "Pizarra 1" lives inside `boards.json`, never in a file name). Versions up
to dev-0.8.4 wrote `data\planificacion\` (`<name>.plano`, `imagenes\`, `ultima.txt`); on start
the core moves it into `data\boards\` and removes the old folder only once it is empty
(`src/app/ui/board/paths.zig`, with tests). Anything it could not move stays where it was and is
noted in `data\boards\migration.log`.

A new core found at startup is applied in the same window (hot update). Exe and engine changes wait
in `update\` for the next start.

"Exportar" (the presentation's pill in the top bar) drops down a menu: file size (compressed or uncompressed) and format
(PPTX or PDF). It writes nothing under `data\`: it opens the Windows save dialog
(`GetSaveFileNameW`, on the export thread) and writes the file where the user chose. Compressed
PPTX deflates its XML parts; uncompressed stores every ZIP entry as is. PDF pages are the slides
rasterized by our own CPU renderer at 1920 px wide on the UI thread
(`src/app/ui/slides/shell/pdf_pages.zig`), one image per page, written by `src/deck/pdf.zig`
(Flate-compressed images, or raw RGB when uncompressed). The PDF and the agents' screenshot share
one off-screen path, `slides/shell/offscreen.zig`: it records a slide again until every picture is
decoded and draws the last pass, and every pass gives its glyph uploads to the raster (a letter is
uploaded only in the pass that first uses it, so a dropped pass is a slide without its text).

## Release pipeline

| Trigger | Workflow | What it does |
|---|---|---|
| Push to a task branch (anything but `canary`, `rc`, `production`, `main`, `ci-smoke-*`) | `branch-ci.yml` | Windows runner: `zig fmt --check`, `test`, `test-ocean`, `test-d3d11`, `test-engine`, release build, canary launcher build. Publishes nothing, uploads no build, touches no secret. |
| Pull request to `canary`, `rc` or `production` | `pr-title.yml` | Checks the title is a Conventional Commit; `rc` takes only `fix`; `production` takes only `rc`. |
| Push to `canary`, `rc` or `production` | `release.yml` | `plan` (channel, version from `next_version.py`, skips docs-only pushes and the creation of `rc`/`production`), `build` (`-Dname=<channel app> -Dupdate_env=<channel> -Dapp_version=<v>`, GitHub release `v<v>`, notes from `release_notes.py`), `version-json` (writes the release's `version.json` with `.github/scripts/version_json.py` and commits it to the same branch, then checks raw.githubusercontent.com serves it), `prune` (canary and rc keep their newest release + 3 older; production keeps all), `backmerge` (after an rc release, merges `rc` into `canary` and puts back canary's own `version.json`, or opens a PR on conflict). |

`plan` publishes nothing when a push changes only `docs/`, Markdown files, `.github/` or `version.json`. The `version.json` commit is pushed with the workflow's `GITHUB_TOKEN`, which starts no
new workflow run, and its message carries `[skip ci]`, so it never releases again. It is authored as
the commit it describes (the developer) and `release_notes.py` leaves it out of the notes.

## Updates: version.json and GitHub Releases

There is no versions server. Each of `canary`, `rc` and `production` holds a `version.json` at its
root that describes that channel's newest release; the release workflow rewrites it after every
release. Example:

```json
{
  "schema": 1,
  "channel": "canary",
  "version": "0.1.0-canary.17",
  "tag": "v0.1.0-canary.17",
  "commit": "<sha of the released commit>",
  "published_at": "2026-12-19T07:00:00Z",
  "contracts": { "exe_contract": 2, "min_exe": 1, "engine_contract": 2, "min_engine": 1 },
  "assets": [
    { "name": "SharkO-0.1.0-canary.17-windows-x64.exe", "file": "app.exe", "size": 191488, "sha256": "<64 hex>", "url": "https://github.com/evairx/SharkO/releases/download/v0.1.0-canary.17/SharkO-0.1.0-canary.17-windows-x64.exe" },
    { "name": "engine.dll", "file": "engine.dll", "size": 809984, "sha256": "<64 hex>", "url": "..." },
    { "name": "core.dll", "size": 1873408, "sha256": "<64 hex>", "url": "..." },
    { "name": "assets.pak", "size": 1769216, "sha256": "<64 hex>", "url": "..." }
  ]
}
```

`contracts` comes from `src/launcher/abi.zig` (`host_contract`, `min_host_contract`,
`engine_contract`, `min_engine_contract`). A branch with no release yet has `"version": null` and no
assets; the updater treats it as "no versions published".

How the exe and the engine use it (`src/engine/feed.zig`, `src/engine/net.zig`):

- The repository comes from `-Dupdate_repo` (default `evairx/SharkO`) and the channel from
  `-Dupdate_env`. The exe passes the repository to the engine in `Config.host`; an engine that gets
  something that is not `owner/name` (an old exe's server host) falls back to its own
  `-Dupdate_repo`.
- `version.json` is read from
  `https://raw.githubusercontent.com/<repo>/<channel>/version.json`. GitHub's cache can serve the
  previous file for up to 5 minutes after a release. If that read fails for any reason (no route to
  that host, a 404, a 5xx, a cut or unparsable answer), the exe and the engine read the same file
  from GitHub's contents API, `https://api.github.com/repos/<repo>/contents/version.json?ref=<channel>`
  with `Accept: application/vnd.github.raw+json` (`feed.apiVersionUrl`, `feed.api_headers`). A 404
  on both is `NoVersionFile`; only a file whose `version` is null or empty is "no versions
  published". At startup the engine tries both sources twice, 2 s apart, before it falls back.
- A failed or empty answer is never read as "no newer version". With an expired cache and no
  answer, the engine may open `latest\` only if `latest\` is not older than the exe; the background
  check keeps asking every `retry_s`.
- The updater refuses a `version.json` whose `channel` is not its own, or whose version is not of
  its channel (canary takes only `-canary.N`, rc only `-rc.N`, production only final versions), so
  a promotion merge that carries another branch's file never moves an app to another channel.
- Each file is downloaded from
  `https://github.com/<repo>/releases/download/v<version>/<asset>` (the same address as the asset's
  `url`; `app.exe` in `latest\` is the asset `SharkO-<version>-windows-x64.exe`, built by
  `feed.exeAsset`, and `file` says which file of the set an asset is; an asset the updater does not
  know, such as a future `.msi`, is ignored). GitHub answers with a
  redirect to its file host; WinHTTP follows HTTPS redirects (never to plain HTTP, at most 5) and
  the download is checked against `size` and `sha256` before it replaces anything. A 404 there
  (the release was pruned) makes the engine read `version.json` again once.
- The engine converts `version.json` to the plain `name=size sha256` text it keeps in
  `data\cache.db`, so the cache, its 1 hour TTL, hot update and `update\` staging work as before.

### A newer exe never runs an older install

The cache only serves an exe that is not newer than what it describes. Rules (developer's request,
2026-12-20), with the exe's version from `-Dlauncher_version`:

- `engine.dll` reports its version in `Api.version` (built from `-Dapp_version`). The exe refuses a
  `latest\engine.dll` older than itself, or one with no `version` field (every engine up to
  0.1.0-canary.30), and downloads the engine named by the channel's `version.json` instead
  (`openEngine` in `src/launcher/main.zig`). The freshly downloaded engine is accepted even if the
  exe is a few minutes ahead of `version.json`. Reason: an engine up to 0.1.0-canary.16 asks the
  removed Worker, reads its 404 as "no versions" and keeps the old version forever, and a new exe
  that kept loading it never updated.
- The engine ignores a cached version older than the exe, and `peek` never opens a `latest\`
  older than the exe without asking the network.
- If `latest\` (its `manifest`) is older than the exe, the engine does not open it while it cannot
  get a version at least as new as the exe: it waits on the splash ("Actualizando", or "Sin
  conexión para actualizar") and tries again. The one exception is a channel whose `version.json`
  itself is older than the exe (a release still being written): then `latest\` opens.

## Where each part lives in `src/`

The app's own folder, `src/app/`:

```
src/app/
  ui.zig              Entry of the app (runMain): window, stores, screens; the HTML translator's
                      output was its starting point
  motion.zig          Shared tweens and GSAP-style easing; every animation goes through it
  ocean.zig, ocean/   The 3D ocean scene: sharks, intro, swim, transitions, water; tests_*.zig
  ui/
    app_state.zig     AppState: the stores for modes (docx, ppt, board), menus, chat, motion
    view.zig, scene.zig, topbar.zig, panel_anim.zig, effects.zig, fx.zig
                      Screens, the top bar / window pill, panels and effects
    chat.zig, chat_log.zig, chat_list.zig, chat_steps.zig, chat_composer.zig, chat_actions.zig, chat_icons.zig,
    chat_refs.zig, chat_chip.zig,
    chat_fx.zig, chat_scroll.zig, attachments.zig, picker.zig
                      Chat sidebar, attachments and the native file picker. The messages are plain
                      data (`chat_log.zig`: text, files with a small decoded thumbnail, slide
                      element chips, send time, work time; at most 96, the oldest leaves) painted
                      on ONE canvas (`chat_list.zig`), so no element is built per message: the
                      user's bubble on the right with its chips above and, on hover, the time,
                      copy and undo under it: that row takes room only while it shows (its height
                      follows `Message.reveal`, a critically damped spring), so the reply below
                      glides down when it opens and back up when it hides. The agent's turn on
                      the left is a short timeline, like the step list in the reference picture the
                      developer sent (`chat_steps.zig` groups, `chat_list.zig` draws): "Trabajó
                      durante N s" with a thin line on top of the turn (it rises in on
                      `Message.worked_in` when the turn ends), then its steps on a rail: each note
                      the agent wrote to the user is a step with a check (muted text) or, while it
                      is the step at work, a spinner and bold white text. Actions are never drawn
                      (developer, 2026-12-20: "solo el círculo cargando"). Once the agent has its
                      plan (both prompts make it read the deck and send the complete plan once
                      before changing anything), the plan's steps are the timeline: the whole
                      list at once, the step at work with the spinner and bold text, done ones
                      with a check, waiting ones with a faint ring. Each note the agent writes
                      once it has its plan shows under the plan step that was at work when it
                      was written (`Step.plan_at`, set by `codex_live.sync` from
                      `chat_steps.planItemNow`; `planTalk` draws it), so the agent talks as it
                      goes (developer, 2026-12-20: "que se sienta vivo"). Under the step at work
                      of a running turn, the words being written type in at that same place
                      (they stay there once they become a note), and under them the status
                      ("Trabajando", "Pensando", "Editando") always shimmers, from the moment
                      the list shows (it used to wait for the edits); the status gets a row of its own
                      only while no step is at work. The label says where the turn stands
                      (`codex_chat.thinkingLabel` / `composingLabel`): "Armando el plan" while it
                      reasons with the deck read and no plan, "Diseñando: <step>" while it
                      reasons on a step, "Preparando los cambios" while it writes a step's
                      calls; the reasoning's own newest bold title wins over them. A new label
                      rises in over the old one, which rises away as it fades (`Status.blend`,
                      320 ms, power3 out). The
                      final message (every step done) or the words of a turn that ended are the
                      answer. The notes it writes
                      before its plan or its first change (reading aside) are the turn's opening
                      words: plain text at the top of the turn, kept when it ends, never a step
                      that comes and goes (`introCount`). While the turn runs, what the agent is writing is one more
                      step (so it never reads as the end while the agent still works), and past
                      4 steps the older ones fold into "N pasos anteriores" (`Message.older`,
                      opens on a click; the line's only mark is its arrow, on the rail). When
                      the turn ends every step folds into "N pasos" and only the answer shows: plain text on the background, never in a
                      bubble or card, with copy and the time under it.
                      A turn with no step yet types its answer out as plain text with no spinner
                      beside it. While the agent thinks, or works before writing a step, the
                      status is the step at work ("Pensando" until it has done something in the
                      app, then "Trabajando",
                      "Editando" or its reasoning heading), with no seconds beside it; a turn
                      stopped with the stop button ends with "Detuviste la respuesta". Steps
                      are agent-agnostic data in `chat_log.zig`, so other agents fill the same
                      rows. Relative times are short: "hace 5 s", "hace 14 m", "hace 2 h",
                      "hace 3 d"; the work time "12 s", "2 m 5 s", "1 h 3 m". Over empty space
                      the canvas asks for the arrow cursor (it takes clicks, so the framework
                      would show the hand). Text is laid out by the canvas with
                      the Typesetter (Lato from the pak) and cached per message until its text or
                      the width changes. `chat_actions.zig` holds copy (clipboard), undo (drops the
                      message and everything after it from the chat and from Codex's history and
                      puts its text, files and chips back in the message box) and regenerate (drops
                      the reply and asks the question before it again). `chat_icons.zig` holds the
                      Tabler icons and rasterizes them once per size. `chat_scroll.zig` scrolls the
                      list with the Codex app's reading contract (`Follow`, unit-tested): it follows
                      the newest message on a critically damped spring while a reply streams (any
                      agent: it only reads the canvas's content height); a wheel turn up hands the
                      list to the reader at once, mid-reply too, and new text then arrives below
                      without moving what they read; back at the bottom, the round "back to the
                      newest" button the canvas draws (a dot on it when something new arrived) or a
                      sent message follow again. `chat_fx.zig` runs the sidebar's opening cascade
                      for the message box and tells the canvas each message's pose. The framework
                      has no container clipping, so the canvas clips itself: nothing above
                      `chat_list_mask_h` (under the top bar's pill) and nothing below its own
                      bottom (`clipBox` cuts boxes; text, icons and images are drawn clipped). The
                      sidebar keeps ONE solid background (its first child): an extra layer of the
                      same color fades in darker while the panel fades, which looked like a
                      delayed background. `chat_composer.zig` is the message box true to the
                      Codex desktop app's, the same in the sidebar and at the whole window (tall,
                      sea blue in place of its grey; the openai/codex repository has only the
                      terminal client, so it follows a picture of the desktop app), with nothing
                      above it but the files waiting to go, as small
                      squares on the right: text on top, then a bare "+"
                      (attach), the agent's logo and model (`agent_badge.zig`) and one round
                      button that sends (a light disc, faint and inert
                      with nothing to send) and turns into stop while the agent works (a white
                      square on a see-through dark blue disc with a light arc running round its
                      border; the arc lets the pointer through, so the hand shows on it);
                      stop ends the turn where it is (`chat.stopReply`, Codex and CommandCode).
                      While the agent works and the user has written something, the button sends
                      again (arrow, arc still running): see `chat_steer.zig`. The
                      sidebar opens with the workspace (closing the slide strip). In dev builds
                      the dev console prints the RAM at each startup stage (`devtrace.ram`)
    chat_steer.zig    The user never waits for the agent (developer, 2026-12-21), with Codex,
                      CommandCode and Antigravity alike. A message sent while a turn runs shows
                      at once above the agent's live turn (`Log.insertBeforeLast`, marked
                      `waiting`, `starts_turn = false`) and goes into `CodexUi.steer`. All three
                      agents reach the slides through Codex's bridge (`codex_chat.drainTools`),
                      so the next slide tool reply of any of them carries it as
                      "new_user_message" (the prompts, the attached files, `user_slide`, and a
                      note: do it first, then finish the work, same conversation); the skill's
                      "The user works beside you" says the same. A turn that ends before another
                      tool call sends the waiting messages as the next message of the same
                      conversation (`chat.pump`). The turn's element scope
                      (`chat_refs.turnScope`) is the union of the refs of the message that
                      started it and those sent during it, and no limit once one of them has none.
                      The editor keeps two slides: `SlidesState.current` (the user's view) and
                      `SlidesState.agent` (where the tools act, `Exec.current`). The view follows
                      the agent (`agent_follow`) only while the user stays with it: moving to
                      another slide turns following off, coming back to the agent's slide turns
                      it on (`codex_deck_host.following`). A user who does not follow keeps
                      their slide (found again by id after the agent adds, moves or deletes
                      slides), their selection and their text editing; only text being typed on
                      a slide the agent just changed is closed. History steps of the agent's
                      edits are recorded on the agent's slide.
    chat_refs.zig     "Asistente" on a slide element's bar: every selected element becomes a chip
                      INSIDE the message text, at the caret ("hazlo como [Título] con la
                      [Imagen 1]"). A chip is one Private Use character (U+E000 + slot): the
                      text input lays it out as one letter as wide as the chip (`ui.InputAtoms`,
                      set with `Element.atoms`), so arrows step over it and Backspace removes it;
                      a slot whose character is gone leaves the message. The chip shows the
                      element's own SVG drawing for an SVG element, the Tabler text icon for
                      text, the Tabler photo icon for images (chat_chip.zig, shared with the
                      bubble). On send (`compose`) the chips are numbered in the order the text
                      names them: the bubble keeps them inline (atom k = the message's ref k,
                      drawn by chat_list), the prompt gets "[element N]" in their place inside
                      `<user_message>` tags (user's language), then a `<selected_elements>` block
                      in English: an instruction to change only those elements and
                      `{"selected_elements":[{"ref":N,"slide":N,"element":{...}}]}` with every
                      property (`codex_deck_read.writeElement`). Copy gives "[label]"; undo puts
                      text and chips back. Everything the agent reads besides the user's own
                      words is English; the dev console prints exactly what is sent
    chat_resize.zig   The chat sidebar's left edge: it follows the hand from the first pixel,
                      from a 120 px sliver to the whole window, and never closes or changes mode
                      while held, however fast; letting go decides (`releaseFor`): pulled or
                      flung far right it closes, under 300 px it springs back to 300, up to half
                      it stays, and past half the glass and the slide's
                      fade follow how far it is toward the whole window, live (`glassAt`). Let go
                      past half, it springs to the whole window or back to half, whichever is
                      nearer once the flick's speed is counted (`settlesFull`), the spring
                      starting at the hand's speed; at the whole window it follows the window's
                      width, and a chat across the whole window always has its glass. At the whole window the chat turns to frosted
                      glass over its column only (the message box's width, centered; its sides
                      fade over 120 px, tint and blur together, to the clear ocean,
                      `Glass.feather_x`; `glass_tint` at 55% over a smooth 44 px blur; the solid
                      backing fades out), the modes' layer
                      (slide, document, board) fades out behind it so only the ocean and its
                      sharks show (`attachModes`, eased on the glass as the chat reaches the
                      whole window), the user's bubble takes the
                      top bar's navy (`topbar.pill_bg`) and opening or closing the chat there
                      is a fade, not a slide (`panel_anim.Panel.fade_only`): the room it takes from
                      the layout is given up the moment it starts to fade out and taken only once
                      it has faded in, while the slide is hidden, so the slide never jumps (also
                      when the slide strip's button closes it). Frosted glass (`style.Glass.frost`) is a gaussian of 5x5
                      taps on a mip of the backdrop (the DX11 backdrop copy has a mip chain,
                      rebuilt with GenerateMips for frosted quads), and every repaint that meets
                      it repaints all it samples (`damage.growForFrost`), so last frame's glass
                      never gets blurred again. The glass chat lies over the slide, which keeps
                      the room it had at half, hidden (`panel_anim.Panel.setLayoutCap`). The messages and the message box keep
                      to one column `chat_content_max` (640 px) wide, centered when the chat is
                      wider (`chat_list.column`), like the Codex app; the deck pill fades out
                      when the chat pushes it into the bar's left (`topbar.deckOpacity`)
    attachment_preview.zig
                      A file waiting in the chat: a 52 px square above the message box, on the
                      right, like the first screen's 56 px cards: the picture (decoded once when
                      attached, adopted by the image element) or the Tabler file icon alone, and
                      a round remove button on its corner. `shortenMiddle` (start, ellipsis,
                      extension; UTF-8 safe) still names the file where a name is shown
    agents.zig        Agent picker (Antigravity, Codex, Claude...; logos from the pak); every
                      card has a "Seleccionar" button
    codex_chat.zig    Codex glue on the render thread: sign-in spinner on the Codex card, sign-in
                      errors under the cards, the agent's live reply in the chat as plain text
                      (only the user's messages sit in bubbles), pumped from scene.zig
                      `paintOcean` every frame; in dev builds it writes the plan, the model, the
                      system prompt, the tool list, every tool call with its result and every
                      error to the dev console. `pump` also answers the tool batches of the worker
                      thread (see "Codex tools on Presentaciones" below)
    agy_chat.zig      Antigravity glue on the render thread (see "Antigravity over ACP"): the
                      "Seleccionar" or "Instalar" label and the sign-in check on its card, and
                      its turns, which render through the same live state and `codex_chat.pump`
    agent_badge.zig   The chosen agent's logo and model name (never the effort) at the bottom right
                      of both message boxes, the first screen's and the chat's, the same for every
                      agent. Codex's model follows the account's plan, CommandCode's is fixed and
                      Antigravity's is the one the CLI reports (`agy/model_name.zig`)
    home_composer.zig The first screen's message box: the same box, "+", logo, model and round
                      button as the chat's (`chat_composer.buildBox`, `buildPlus`, `buildRight`),
                      plus the mode menu as plain text with a chevron. It is a plain,
                      soft glass with a light running along the border (`composer_glow`); keep it
                      minimal
    drop_menu.zig     The first screen's mode menu, a drop of slime: it leaves the chevron stuck by
                      a neck (`Renderer.frostedSlime`), swells into the menu on two springs and
                      pours back when it closes; a pill flows from the chosen row to the hovered
                      one. Plain frosted glass with a hairline, never a shine or a bright rim
    agy_sign_in.zig   The window that says how to sign in to Antigravity from the terminal
    cmdc_chat.zig     CommandCode glue on the render thread (see "CommandCode over its CLI"): the
                      "Seleccionar" or "Instalar" label and the spinner on its card, the sign-in
                      with `cmdc login`, and its turns, which render through the same live state
                      and `codex_chat.pump` as Codex's
    codex_deck_host.zig, codex_deck_tools.zig, codex_deck_exec.zig, codex_deck_slides.zig,
    codex_deck_elements.zig, codex_deck_read.zig, codex_deck_args.zig, codex_deck_view.zig,
    picture_cutout.zig, picture_layer.zig
                      Codex's hands on the slide editor. host binds the tool executor to
                      `SlidesState` (undo record, repaint through `changed()`, text refit,
                      selection, image store, slide screenshot, Windows font list, picture
                      cut-out); tools is the dispatcher and the tests over an in-memory deck; exec
                      holds `Exec` (one batch) and `Hooks`; slides and elements are the tool
                      bodies; read writes `get_deck`; view answers `get_slide_screenshot` and
                      writes get_deck's fonts; args types the JSON arguments and parses colors;
                      picture_cutout makes the flat backdrop of a generated picture transparent
                      and picture_layer turns a full-slide effect into a transparent layer (see
                      "Cut-out pictures" and "Effect layers")
    deck_share.zig    The presentation shared by the user and the assistant (developer, 2026-12-21),
                      for every agent. `chat.startTurn` adds a `<shared_presentation>` block to
                      each message (`codex_deck_host.sharedPrompt`): slide count, the slide the
                      user is on, their selection and the slides they changed since the agent last
                      looked. While the agent works, `sharedReply` adds "shared_presentation" to
                      every `get_deck` reply, and to any tool reply after the user edited, with
                      `user_changed_slides` and a warning when slide numbers changed.
                      `slides/user_edits.zig` keeps those changes (`SlidesState.changed` while
                      `agent_acting` is false), and the agent's slide is followed by its id
                      (`SlidesState.agent_id`) when the user adds, moves or deletes slides
    codex_live.zig    The turn being run: copies the engine's steps (new ones and changed ones, by
                      revision) into the message, resets the open text when the engine sealed it
                      as a note (`reply_gen`), shows the status row while nothing is being
                      written, and types the received text in smoothly (exponential catch-up with
                      a minimum speed, never splitting a UTF-8 character)
    agent_questions.zig
                      The agent's compact question card on top of the message box (one canvas
                      between the list and the box, its height a spring through `heightStore`,
                      so the list glides up as it grows; inset from the box's sides, its bottom
                      edge hidden behind the box). One question at a time, like Antigravity:
                      header row (Tabler help icon, the agent's short header, "1/3" pager with
                      chevron arrows, a fold chevron and a close X), the question, tight numbered
                      option rows (label, description cut to one line, "Recomendada" pill for
                      the option marked "(Recommended)"), and a last row "Otra respuesta" (focuses
                      the message box) with "Omitir" and "Continuar" ("Enviar" when nothing else
                      is left). Every icon is Tabler's (`chat_icons.zig`). Folding springs the
                      card down to its header row, which then shows the question on one line.
                      The pager goes back to a question already answered (its row shows picked);
                      answering moves to the next unanswered question, and the answers go when
                      none is left; the X sends them with what is left skipped. The card rises
                      from behind the box while it fades in and its pieces come in one after
                      another (the slide element menu's stagger); a picked row lights up and its
                      number pops, then the next question slides in from its side, or the card
                      sinks back and closes. While it shows, what the user sends from the message
                      box (or "Continuar" with text in the box) answers it (a lone number picks
                      that option) and the placeholder reads "Escribe tu respuesta...". If the
                      chat sidebar is closed when a question arrives it opens. Agent-agnostic: it answers any `ask.Ask`
    agent_actions.zig What a tool call did, in Spanish ("Agregó el texto «Hola» en la diapositiva
                      2"), with its icon, from the tool name and JSON arguments; and update_plan's
                      arguments as plan items
    codex_status.zig  The "Pensando" / "Resumiendo" status: a light band sweeps across the letters
                      (per-letter opacity eased with motion.zig, painted by chat_list.zig); a new
                      label rises in over the one before (`setLabel`, `blend`, `settle`)
  codex.zig, codex/   Codex over ChatGPT OAuth, like the Codex CLI and openclaude. oauth.zig (PKCE,
                      authorize URL, code exchange and refresh at auth.openai.com, client
                      app_EMoamEEZ73f0CkXaXp7hrann, account id from the JWT), loopback.zig (ws2_32
                      listener on 127.0.0.1 and ::1 port 1455, /auth/callback, 5 min timeout),
                      login.zig (login thread; opens the default browser with ShellExecuteW),
                      http.zig (winhttp POST with streaming and cancel), wire.zig (Responses API
                      body and SSE events), turn.zig (one chat turn on a worker thread: POST
                      https://chatgpt.com/backend-api/codex/responses with Bearer token and
                      chatgpt-account-id, refresh 60 s before expiry, retry once after 401),
                      compact.zig (openclaude's auto-compact thresholds: 222k tokens of a 272k
                      window, 3-failure breaker with 5 min cooldown; the Codex CLI's compaction
                      prompt and summary prefix). Model by plan, from the JWT claim
                      chatgpt_plan_type: free and go (or no plan) use gpt-6-luna, plus and higher
                      use gpt-6.1-terra. The system prompt (`codex/prompt.zig`) is the Codex CLI's
                      base instructions adapted to SharkO (Apache-2.0, notice in
                      `third_party/openai-codex/`): SharkO's assistant, preambles, planning with
                      update_plan, task execution on the slides, progress updates and a plain-text
                      final message; `prompt.chat` without the editor, `prompt.deck` with the
                      slide tools. bridge.zig is the mutex and
                      condition queue between the worker thread and the UI thread, and tools.zig
                      holds the tool schemas (see below).
                      vault.zig keeps data\codex_auth.bin. attach.zig turns the attached files of
                      a message into wire.Part values on the worker thread: images go out as
                      input_image data URLs (PNG or JPEG up to 2048 px kept as is, otherwise
                      decoded with GDI+, scaled and re-encoded as PNG), text files (txt, md, csv,
                      json, code...) as an extra input_text part capped at 100 KB, other files as
                      a short note with the name. wire.Message owns its parts (deinit frees
                      them) and an image counts as a fixed 1500 tokens in the compaction estimate
  agy.zig, agy/       Antigravity over ACP: `agy acp` kept alive, sessions, sign-in and turns (see
                      "Antigravity over ACP")
  cmdc.zig, cmdc/     CommandCode over its CLI: probe, login and turns (see "CommandCode over its CLI")
  mcp.zig, mcp/       SharkO's MCP server on 127.0.0.1 with a per-run token: the slide tools for the
                      CLI agents (see "CommandCode over its CLI")
  skills/             SharkO's own design skills, written for the native tools (no HTML). slides.zig
                      is the presentation skill: `master` (short: what the tools can do, the
                      12-column grid, type scale, color, depth without shadows, composition,
                      bans, working method) and seven guides in slides/ (covers, layouts, data,
                      palettes, typography, decoration, icons) with exact coordinates and SVG
                      markup that the tests parse. The master goes only to agents on the
                      Presentaciones screen (developer, 2026-12-21): appended to `prompt.deck` for
                      Codex (in `instructions`, so it is cached and survives compaction) and to
                      the AGENTS.md CommandCode reads when the editor is open
                      (`cmdc/prompt.instructions_slides`, picked by `workspace.prepare` from
                      `with_slides`). The guides are read on demand with the `get_design_guide`
                      tool (topic enum), answered at once by `skills/slides.reply` for Codex
                      (`codex/turn.zig`) and over MCP (`mcp/calls.zig`, kind `guide`); reading
                      a guide is not an edit. Documento and
                      Planificación will get their own skill files here.
    slides.zig, slides/   Presentaciones mode (state, paint, input, overlay, text edit, toolbar, shell)
                          Top bar pill (`shell/top.zig`), left of the window pill and always
                          outside the chat (`TopBar.followChat`: the chat's edge pushes it,
                          then a spring lands it): layers (`shell/layers.zig`, the slide's
                          elements front to back with a picture each; click selects, drag
                          reorders, eye to hide or show, lock), Fondo (`shell/background.zig`: icon plus a circle of
                          the slide's color; drops down the element bar's color picker, drawn
                          in its own canvas with `SlidesState.bgbar`, plus picture and "all
                          slides"), play (`shell/present.zig`, F5: the deck fills the window,
                          arrows/click go forward, only the bar's X or Esc leave), undo/redo
                          and Exportar. Its menus
                          live in a layer over the window (`Anchor.below_in`). The bottom bar
                          keeps only text, shapes, image and QR.
                          QR (`shell/qr.zig`, Tabler qrcode icon): a menu over the bar with one
                          field (link, email, phone or text, told apart as typed by
                          `motor.qr.content`; a chip shows the kind), module, eye frame and eye
                          center shapes, colors through the same picker (`shell/qr_color.zig`,
                          `SlidesState.qrbar`, gradient on the modules), no background, eyes in
                          the body's color, and mirrored eyes. Drawn by our own encoder and
                          styles (`motor.qr`, no internet); the first text puts a 300 px SVG
                          element on the slide and every change after that redraws it (typing
                          merges into one undo step). The SVG keeps settings and text in a
                          `<!--sharko-qr:1;...-->` comment, so the menu opened on a selected QR
                          edits it. A selected QR is its own kind in the element bar
                          (`Kind.qr`, `qr.isQr`): size, Editar QR (opens the menu on it), the
                          modules' color or gradient and the background, through the same
                          picker. Closing the menu gives the keys back to the slide, and the
                          hidden field no longer changes the QR.
                          Background: only from the Fondo button (a click on the empty slide
                          shows no bar; `bg_open` stays false).
                          Lock: the bar's lock button or Ctrl+Shift+L; a locked element can be
                          selected (to unlock it) but not moved, resized, edited or deleted, and
                          marquees skip it. Hidden layer (`Element.hidden`, the eye in the
                          layers panel): stays in the deck and its panel row, but `paintSlide`
                          skips it (editor, strip, play, PDF, the agents' screenshot), and so do
                          clicks, marquees, Tab, Ctrl+A and snapping; hiding deselects it. The
                          PPTX keeps it with `hidden="1"` (the closed eye of PowerPoint's
                          selection pane). Ctrl+V (`input/clip.zig`): the app's own copied
                          elements while the Windows clipboard is unchanged, otherwise Explorer
                          files, PNG, CF_DIBV5/CF_DIB (to PNG), SVG markup as an SVG element,
                          plain text, or the first <img> of copied HTML (downloaded in the
                          background).
      toolbar.zig, toolbar/  Floating element toolbar, painted immediate-mode on the canvas after the
                      overlay: bar.zig/bar_items.zig (rows per element kind, text paging), menus.zig
                      (font, list, align, layer), popovers.zig (border, radius), picker.zig and
                      picker_grad.zig (color picker, gradients), tip.zig (tooltip), cell.zig (table
                      row delete), fields.zig/field.zig (inline text fields), input.zig (pointer,
                      wheel, Escape), anim.zig (GSAP-style timing), gfx.zig (drawing context and hit
                      list), icons.zig (Tabler SVG icons), theme.zig (ocean palette and metrics)
    doc.zig, doc/         Documento mode (model, layout, paint, input, styles, fonts, find, índice)
    board.zig, board/     Planificación mode (model, paint, input, library, images, export, file,
                          paths: on-disk names and the move from the old Spanish folder)
    dev_console.zig   Dev console lines (dev builds only)
  fonts/              Lato 400/700/900 (packed into assets.pak as TTF)
  logos/              Agent logos (packed into assets.pak)
  models/             Shark .glb files; clips.txt lists the clips the app plays
  ui.backup.zig       Previous interface kept for reference
```

The engine `src/engine/`:

```
src/engine/
  engine.zig          engine.dll root; exports the Api
  api.zig             Extern API shared with exe and core (Config, Plan, Api, DeckStore, file names)
  db.zig              Thin SQLite wrapper
  engine_versions.zig, engine_update.zig, net.zig, feed.zig, files.zig
                      Version cache, update plans, version.json parsing and URLs (feed.zig),
                      downloads over WinHTTP with redirects (net.zig), file moves
  decks.zig           DeckStore over data\decks.db; decks_test.zig
```

The full module map of the rest of `src/`:

```
src/                  The whole application: the Zig UI and rendering engine (imported as
                      `@import("motor")`) and the app itself in src/app/
                      A file that outgrew 500 lines is a facade: it keeps its public names and its
                      parts live in the folder of the same name next to it (layout/, raster/,
                      renderer/, cpubackend/, d3d11_backend/, model3d/, svg/, media/, font/,
                      win32/, window/, shark_outline/, ui/{element,store,run,text_input,interact,
                      render_tree,profiler}/, translator/{parser,tailwind,codegen}/,
                      tests/{ui_test,raster_test}/; app/ocean/ and app/ui/). In launcher/
                      and engine/ the parts are siblings: splash_*.zig, engine_*.zig
  motor.zig           Root module exposing ui, win32, window, layout, font, renderer, raster, cpubackend
  win32.zig           Win32 externs, UTF-16 helpers and the project heap allocator
  window.zig          Window creation, message loop, timers, expose/damage plumbing
  layout.zig          Block + flexbox layout engine (incremental, arena scratch)
  font.zig            TrueType reader and glyph rasterizer (mapped system font)
  renderer.zig        Frame recorder: quads, ops, atlas, damage and window state
  raster.zig          CPU rasterizer: SDF rounded boxes, occlusion culling, bands
  shark_outline.zig   Shark silhouettes measured on the .glb meshes (body stations, fin sections,
                      tail outline) and their exact-coverage fill, shared by the exe's first frame
                      and the app's loading ocean, so the handoff to the 3D sharks has no jump
  cpubackend.zig      Amortized DIB, damage diff, partial clip splitting, GDI blit
  console_out.zig     Dev console queue and writer thread (exe and core.dll each instantiate it),
                      so a paused console never blocks the app
  d3d11_backend.zig   CPU-first Direct3D 11 backend; shaders embedded as bytecode by the build
  svg.zig             Pure-Zig SVG parser (paths, arcs, shapes, currentColor) and AA CPU rasterizer
  qr.zig, qr/         QR codes from the public standard (ISO/IEC 18004): encode.zig (byte mode,
                      versions 1 to 40, four levels, Reed-Solomon, masks; matches a reference
                      library module for module), style.zig (our module and eye shapes, colors,
                      gradient as bands of solid color, mirrored eyes, icons, the settings
                      comment), content.zig (link, email, phone, Wi-Fi... and the scheme each gets)
  media.zig           Inline/file/base64/HTTPS loader (winhttp.dll) and GDI+ image decoder (gdiplus.dll)
  ui/
    ui.zig            Public chained API (div, textNode, textStore, button, svg, image, inputText, stores, window)
    element.zig       Element tree, style application, caching, z-order
    media_elem.zig    SVG/image element state, zero-alloc hover re-tint cache, async HTTPS binding
    text_input.zig    Editable UTF-8 text input / textarea with caret, selection, clipboard
    style.zig         Property declarations, units, positioning, dimensions
    color.zig         Color parsing and premultiplied conversion
    text.zig          Typesetter: wrapping, measuring, glyph layout
    interact.zig      Hit testing, hover/active, drag and click routing
    store.zig         Reactive state with per-element bindings
    render_tree.zig   Style resolution and paint recording
    run.zig           App loop: layout, partial paint, HUD/DevTools, profiling
    hud.zig           F1 overlay: FPS, CPU, API/device
    profiler.zig      F2 Components panel and CSV profiler
    perflog.zig       Buffered, allocation-free performance log
  translator/
    html2zig.zig      CLI translating HTML <body> + Tailwind classes into editable Zig UI
    parser.zig        Minimal HTML parser extracting <body>...</body>
    tailwind.zig      Tailwind utility class parser mapped to motor UI styles
    codegen.zig       Zig source generator targeting @import("motor").ui (preserves HTML ids)
  launcher/
    main.zig          Launcher exe (`-Dlauncher`): only the app's first frame; it carries no
                      engine.dll (the first run downloads it into latest\). With a whole set in
                      latest\ the app opens at once and the engine checks versions in the
                      background; the main thread starts the app in the exe's own window; dev
                      builds log each step
    splash.zig        The exe's window: app title/size, ocean + label drawn on the CPU, spinner on its
                      own thread (smooth during drags); the app takes this window over (window.zig
                      `Launcher`), so there is only ever one window
    console.zig       Dev console the exe and then the app write to
    single.zig        One instance per channel: a second exe brings the open window to the front
                      and exits silently
    single_legacy.zig Finds an open instance of an old app-html exe that has no instance object
    migrate.zig       Moves the old app-html data folder into the SharkO one on first start
    single_window.zig Finding, restoring and raising the app's window
    app_dll.zig       DLL root: wraps the app's own entry file, reads the pak, exports
                      app_semver/app_run; checks the host and pak contracts
    abi.zig           host_contract (Host layout, raise only with a new exe; DLLs accept from
                      min_host_contract up) and pak_contract (DLL <-> pak). DLL/pak version from
                      CI's -Dapp_version; the exe carries the same (-Dlauncher_version, default app_version)
    pak.zig           <app>.pak format (models with their textures, and the app's fonts as plain TTF, deflated)
    pak_models.zig    @import("models") of launcher builds: models and fonts found in the pak
    loader_text.bin   "Actualizando" masks the exe embeds (zig build loader-text)
  tools/
    glbpack.zig       Build-time host tool: packs an app's models/*.glb (only the clips in
                      models/clips.txt, unused data dropped, deflated) and its fonts/* (WOFF2
                      unpacked to plain TTF on the Windows host, so the app needs no DirectWrite)
                      into @import("models") or, with --pak, into <app>.pak
    loadertext.zig    Build-time host tool: draws the launcher's label into launcher/loader_text.bin
    blobpack.zig      Build-time host tool: packs the labels the launcher exe embeds (16 levels, empty runs counted)
    hlslpack.zig      Build-time host tool: compiles the joined src/shaders/dx11/*.hlsl with the
                      host's d3dcompiler_47.dll into @import("d3d11_shaders") (bytecode the app embeds)
  packed_asset.zig    Inflates those packed models once at startup (std.compress.flate)
  deck.zig            motor.deck: presentation documents. deck/model.zig (Deck/Slide/Element on a
                      1280x720 canvas), json/ (manifest + per-slide texts and skeleton, split like the
                      reference cloud project), ops/ (edits by element id), history.zig (undo/redo
                      snapshots), store.zig (app side of engine.dll's DeckStore), pptx/ (our own OOXML
                      + ZIP writer: shapes, text runs, tables, images, SVG as PNG, embedded EOT fonts),
                      pdf.zig (PDF writer: one image per page)
  engine/             engine.dll: updater, data\cache.db (disposable) and decks.zig, the user's
                      presentations in data\decks.db (never deleted; additive migrations only)
  tests/              Unit tests (layout, font, raster, ui, translator, deck)
  shaders/dx11/       Handwritten HLSL, one part per concern. build.zig joins them with "\n" in the
                      order of `d3d11_shader_parts` into one source (no #include, so the runtime
                      fallback compiles the same text):
    resources.hlsl    Quad instance buffer, glyph atlas, image texture, Frame constants
    quad_vs.hlsl      vsMain (quads)
    sdf.hlsl          Rounded-box distance, rotation, analytic box shadow
    ocean_common.hlsl Underwater palette, still ocean, caustics (shared with psMesh)
    quad_ps_*.hlsl    psMain in order: shapes (opening + glyph/image/gradients/circle/ellipse),
                      ocean (+ wake), swipe, glass, shadow_letter (shadow + water letter), box
                      (rect/radial/edge/ring and the closing brace)
    mesh_vs.hlsl      Mesh vertex buffer, MeshFrame/MeshMaterial constants, vsMesh
    mesh_ps.hlsl      acesFilmic, psMesh
```

## Codex tools on Presentaciones

Codex edits the open presentation through Responses API function calling, like the Codex CLI. This
is on only when the user is on the Presentaciones screen (`codex_deck_host.available`: `is_ppt` and
the slide editor built); on Documento and Planificación Codex stays a plain chat whose only tool is `request_user_input`
(see "Questions" below).

- **Request.** `wire.Settings.tools` is the raw JSON array from `codex/tools.zig` (`tools_json`,
  built at compile time from `tools.defs`: `{"type":"function","name","description","strict":false,
  "parameters"}`, plus the Codex CLI's `update_plan`, `request_user_input` and SharkO's
  `get_design_guide`), `instructions` becomes
  `codex.instructions_deck`, and `parallel_tool_calls` stays false. Like the Codex CLI the request
  asks for reasoning summaries (`"reasoning":{"summary":"auto"}`) and the encrypted reasoning items
  (`"include":["reasoning.encrypted_content"]`); if the backend refuses that, the session asks
  without it (`Codex.reasoning_off`). Summaries (compaction) and chats that already hold tool
  items but run with tools off send the list with `tool_choice:"none"`.
- **Stream.** `response.output_item.done` with `item.type == "function_call"` becomes a
  `wire.Event.call` (`call_id`, `name`, `arguments` as a JSON string). Messages are tracked one by
  one (`message_added`, `message_done` with the item's `phase`, `commentary` or `final_answer`):
  a message marked commentary, a message followed by another one, or a message followed by a tool
  call is a note (`Codex.sealNote` turns the open text into a step and the next message starts
  empty); the last message of a response without calls is the answer. Reasoning summary deltas
  give the status heading (the first **bold** text, as the Codex CLI's status line); each tool
  call is an action step, running until its result comes back; `update_plan` is answered by the
  engine itself ("Plan updated") and replaces the turn's plan step. The turn collects the calls
  of one response, and `turn.converse` loops: run the batch, append the round to the history, send
  again, until a response has no calls (cap `tools.max_rounds` = 24 per user message; at the cap the
  chat gets a notice and the unanswered calls are dropped). With `store:false` the whole item list is
  sent every time.
- **History.** `wire.Message.role` is `user`, `assistant`, `tool_call`, `tool_output` or
  `reasoning`; the tool kinds carry `call_id` (and `name` for calls) next to `text` (arguments /
  result); assistant messages carry their phase and are echoed with it; reasoning items are kept as
  `{"type":"reasoning","summary":[...],"encrypted_content":"..."}` (no id) and sent back only while
  reasoning is on. A round is appended atomically after the UI answered, in the response's own
  order (reasoning, notes, each call followed by its output), so a call never lacks its output. Items are echoed as `{"type":"function_call","call_id","name",
  "arguments"}` and `{"type":"function_call_output","call_id","output"}` (no item ids). Compaction
  summarizes everything before the last user message and keeps the current turn's items untouched.
  Token estimates add call arguments, names and outputs.
- **Threads.** The worker never touches the deck. It calls `Bridge.submit(calls)` (phase
  `.editing`, status "Editando") and sleeps on a condition variable; `codex_chat.pump` on the
  render thread calls `Bridge.take()`, runs the batch through `codex_deck_host.execute` and answers
  with `Bridge.complete(results)`. `stopTurn` (cancel, restart, sign-in, shutdown) calls
  `Bridge.abort()` before joining, which wakes the worker with `error.Canceled`; `send` resets it.
  `pump` drains the bridge even when no live reply is shown, so the worker cannot wait forever.
- **Edits.** `codex_deck_exec.Exec` runs one batch on `SlidesState`: the first mutating call records
  one undo snapshot (`SlidesState.record(0)`), edits go through `motor.deck.ops`, and the end of the
  batch calls `SlidesState.changed()` once (dirty flag, autosave, toolbar and strip sync, repaint). So
  Ctrl+Z undoes a whole batch. Text boxes are refit with `text_layout.fit` (a new box is auto width:
  it hugs its longest line up to `w`, `Text.auto_width`; dragging its width or giving `w` in
  `update_element` fixes the width); images go to
  `data\decks.db` through `store.putAsset` like the file picker.
- **Questions.** `request_user_input` is the Codex CLI's question tool (same name and schema,
  up to five options; `src/app/ask.zig`, Apache-2.0 notice in `third_party/openai-codex/`), offered
  on every screen (without the editor it is the only tool: `tools.chat_tools_json`). SharkO only
  asks, never for permission. The worker parses the arguments (`ask.parse`: one to three questions,
  each with options; the "(Recommended)" mark becomes a flag), adds an action step ("Te pregunta
  «…»"), sets phase `.asking` (status "Esperando tu respuesta") and waits in `Ask.submit`;
  `codex_chat.pump` takes a copy (`Ask.take`), shows it in `ui/agent_questions.zig` and opens the
  chat; the answer comes back with `Ask.complete` as the Codex CLI's result
  (`{"answers":{"<id>":{"answers":["<label>" | "user_note: <text>"]}}}`, empty lists when skipped)
  and the step becomes "Preguntó «…» · Respondiste «…»" (kept in `Message.steps`, not drawn in the
  chat list). `stopTurn` calls `Ask.abort` and the card
  leaves. Every agent may ask in any turn. A turn whose user message carries a
  `<selected_elements>` block may change only those existing elements: `Exec.scope`, filled by
  `chat_refs.turnScope`, makes `update_element`, `delete_element` and `reorder_element` refuse any
  other element.
- **Tools.** `get_deck`, `get_slide_screenshot`, `add_slide`, `delete_slide`, `duplicate_slide`,
  `move_slide`, `select_slide`, `set_slide_background`, `add_text`, `add_shape`, `add_svg`,
  `add_image` (local path or `data:` URL), `copy_element`, `update_element`, `delete_element`,
  `reorder_element`,
  `undo`, `redo`. Slides are 1280 x 720 units (`Deck.canvas_w/h`), origin top-left, y down; slide
  numbers are 1-based; colors are `#RRGGBB` or `#RRGGBBAA`. Every result is `{"ok":true,...}` or
  `{"ok":false,"error":"..."}`. To add a tool: add a `tools.Def`, a handler in
  `codex_deck_tools.table` and a test.
- **Everything about the deck in get_deck** (developer, 2026-12-21). Besides every slide and
  element (text boxes with font, size, styles, align, anchor and line height), `get_deck` gives the
  canvas (size, origin, axis ranges, center) and, when it reads the whole deck, `fonts`: SharkO's
  own (`Lato`) and the families installed in Windows (`SlidesState.fonts.reg`, at most 800,
  `windows_loading` while Windows' fonts are still being read). A text box draws any of those
  names; another name draws as Lato.
- **Slide screenshot** (developer, 2026-12-21). `get_slide_screenshot` draws one slide off screen
  exactly as the editor does, without selection or editing marks (`slides/shell/snapshot.zig`, over
  the PDF export's `offscreen.zig`), one pixel per slide
  unit up to 1280 wide, as a PNG (`pptx.raster.encodePng`). The result ends with the PNG in base64
  (`codex/shot.zig`, field `png_base64`): the MCP server sends the rest as text plus an `image`
  content block, and Codex keeps it in the history as a `function_call_output` whose output is an
  array (`input_text` + `input_image`); only the two newest screenshots keep their picture there
  (`shot.dropOld`, the history is resent with every request). Every agent's instructions (the
  design skill's "Check every slide", Codex's "Validating your work") ask it to take a screenshot
  after each slide, fix what is off and take another one, up to three rounds, before the next
  slide.
- **The plan is ticked by the agent** (developer, 2026-12-21). A step is completed only once its
  slide's screenshot is right, so every agent ticks its own plan with `update_plan` (in the reply
  that starts the next step); SharkO no longer moves the plan when the model comes back after an
  edit. A turn that ends well still shows every step completed.
- **The plan is always the whole list** (developer, 2026-12-21). The chat shows every step from the
  first call, a spinner on the one at work and a check on the ones done. `codex/plan.zig` reads each
  call for the three agents: it takes the list however the agent shapes it (`plan`, `steps`, a bare
  array, a text with that JSON or one step per line), merges a call that names only some steps into
  the plan at work, and marks the first pending step at work when none is. A call with no readable
  step changes nothing and answers with the exact shape expected (over MCP as an error), so the
  agent sends it again. The agent's own task list (ACP `plan` updates, CommandCode's `todo_write`)
  goes through `Codex.offerPlan`: it shows only while `update_plan` has given no plan, and only with
  two steps or more.
- **Backgrounds and locks.** `set_slide_background` sets `Slide.bg` directly (color, `color2` +
  `angle` gradient, `image_path` / `image_data_url` picture, `all_slides`); the prompt forbids
  faking a background with a full-slide rectangle. `Element.locked` (Figma's lock) makes every
  edit tool refuse the element (`Exec.editable`) unless `update_element` gets `locked:false` in
  the same call; the add tools and `update_element` take `locked:true` to lock.
  `Element.hidden` reads as `"hidden":true` in `get_deck` and is set with `update_element`.

## CommandCode over its CLI

CommandCode is the fourth card of the agent picker (`agents.zig`, index 3). It is not an API client:
it runs the `cmdc` CLI headless, always with model `deepseek/deepseek-v4.1-flash` (DeepSeek V4.1
Flash (latest), the developer's pick, 2026-12-20, never changed) and `--effort max` (the model takes
off, low, high and max). If the CLI refuses the effort before doing anything, the turn runs again
without it. Three parts make it:
`cmdc.zig` (`cmdc/`) runs the CLI, `mcp.zig` (`mcp/`) is the MCP server and `ui/cmdc_chat.zig` is
the glue on the render thread.

- **Probe.** While the picker shows, the app checks the CLI in the background (`Probe`: idle,
  checking, missing, signed out, ready). A missing CLI shows "Instalar", which opens
  `cmdc.install_url` in the default browser; after that press the app checks again every 3 s, and
  the card reads "Seleccionar" once the CLI is found. Pressing "Seleccionar" while the CLI is being
  checked waits for the answer and chooses the card when it is ready.
- **Login.** `cmdc login` runs in the background and opens the browser. The card shows a spinner
  until it ends; a failure is written under the cards (`codex_chat.showCardError`).
- **Turn.** `send` starts `node` on the CLI's `index.mjs` with `-p --output-format json`, from the
  workspace folder, and writes the prompt on stdin. The NDJSON events fill the shared
  `codex.Codex` live state (text, notes, plan, status), so `codex_chat.pump` draws the
  turn like a Codex turn, questions and failures included. To feel like Codex:
  - Text before a tool call, and text of an earlier round with the model (`message_start`,
    `model_request_start`, `thinking_start`), becomes a note, so two rounds never glue together.
  - The status says what the model really does: "Pensando" (or its reasoning's title, or "Armando
    el plan" / "Diseñando: <step>") only between `thinking_start` and `thinking_end`,
    "Trabajando" (`Phase.working`) while it is busy without reasoning (the turn starting, a new
    round), "Preparando los cambios" (`Phase.composing`) while it writes its tool calls after its
    reasoning, "Editando" while the slide edits land. The prompt asks DeepSeek to open its
    reasoning and each new idea with a short bold title in the user's language
    (**Eligiendo la paleta**); `cmdc/thinking.zig` takes the newest finished one as it streams and
    the chat shows it live; the rest of the reasoning is never shown. The CLI does not stream a
    tool call while the model writes it: after 1.2 s with nothing on stdout following text
    (`proc.Lines.poll`) the phase is `composing`, and
    for every agent `codex_live.frame` brings the status back under text that has been typed out
    and still for 0.9 s while the turn runs, so the chat never sits still. The text stays open,
    so a final answer still ends the turn as the answer.
  - The CLI's own tools (`codemode`, `search_tools`, reading files...) get no row in the chat; only
    the slide tools (rows added by the MCP server) and the plan show. `todo_write` and
    `update_plan` both set the plan; a turn that ends well shows every plan step completed.
  - The model ticks the plan itself with `update_plan` once a step's screenshot is right (see
    "The plan is ticked by the agent").
  - Slide edits keep Codex's beat (`codex_pace.zig`: 160 ms after an element edit, 320 ms after a
    slide change) also between MCP calls, which arrive one per batch, and an edit for another
    slide first takes the editor there (`follow_ms`, 260 ms), so every change lands in view.
  - `AGENTS.md` (`cmdc/prompt.zig`) asks for one reply per step (one slide) with all of its calls
    together (each model round trip resends the whole conversation, so 80 single calls took most
    of a turn), no codemode for the slides and no emoji. The model talks as it goes: the reply
    after reading the deck only decides the steps, with a few lines of reasoning (no slide
    designed yet; at `--effort max` DeepSeek may still design it all there: one Christmas slide
    took 191 s of reasoning before its plan, then 10 to 25 s per step), says in one sentence that the plan is ready
    and calls `update_plan` once; every later reply opens with one sentence (what the step before
    left done and what it does now); a slide's screenshot and fixes come in the replies after the one
    that builds it. The CLI runs a reply's
    calls at once; the MCP server (`mcp/calls.zig` `Order`) runs them one at a time in JSON-RPC id
    order, which is the order the model wrote them, so what sits behind is drawn first.
- **Dev console.** In dev builds every raw line the CLI writes during a turn (each stdout event
  line and its stderr), the command line and the message sent are printed under `[commandcode]`
  (`state.Capture`, drained on the render thread by `cmdc_chat.pump`), each with `[+N ms]` since
  the turn started; a line over 6000 bytes is cut with the count of bytes left out. Each turn keeps its CLI session id:
  undo and regenerate resume it with `--resume` and `--fork-session` to cut the conversation back.
- **Workspace.** `data\commandcode\` (under the build's data folder) holds the `AGENTS.md` the CLI
  reads (with SharkO's design skill appended when the slide editor is open, see `skills/`), the `.mcp.json` that names the MCP server, `.commandcode\settings.json` (project settings
  that only runs in this folder read) and `.sharko\guard.ts` (the guard mod). The app rewrites them
  before every run. A message with `<selected_elements>` gets its own app context and AGENTS.md
  rule: edit those elements right away from the slide and data given, without `get_deck`. The MCP
  token goes in the CLI's environment only; no file holds it.
- **Agent lock (strict).** A headless agent works on the presentation through SharkO's MCP and
  nothing else: no internet, no git, no shell, no file reads or writes. The lock uses only what
  Command Code documents (developer, 2026-12-20: stay inside its terms; nothing undocumented, no
  reading the CLI's code), in `src/app/cmdc/`:
  1. *Harness rules* (`workspace.zig`, enforced by Command Code's permission engine, not the
     model; docs: commandcode.ai/docs/permissions and its headless guide): no `--yolo`;
     `--permission-mode dont-ask` (anything not allowed is denied, never asked);
     `disableBypass`; `allow` only `mcp__sharko` (and `VISION`); `deny` every shell (`Shell`,
     `Bash`, `PowerShell`), file change (`Edit`, `Write`, `NotebookEdit`), listing and search
     (`read_directory`, `glob`, `grep`, `read_multiple_files`) and web tool (`WebFetch`,
     `WebSearch`) plus codemode, schedulers, worktrees, artifacts, session messaging and the
     rest of the built-ins; `--no-skills` and `--no-plugins`. Deny rules win in every mode.
  2. *Guard mod* (`workspace.guard_ts`, loaded with `--mod`; docs: commandcode.ai/docs/mods):
     its `beforeToolCall` blocks every tool call that is not `mcp__sharko__*`, the
     deferred-tool loader (`search_tools`), `VISION`, or a `read_file` of one of this message's
     pictures, so a built-in the rules do not name, or another MCP server the user set up, is
     refused too. The picture list is written into the mod on every run (`workspace.guardTs`).
  3. *SharkO's own tools*: `add_image` and `set_slide_background` read a picture by path only
     when the user attached that file in this chat (`Exec.attached`, from
     `chat_refs.attachedPaths`); any other path is refused. This holds for Codex too.
  The app does not touch the CLI's processes (an OS-level watch was tried in 0.1.0-canary.42 and
  removed because Command Code does not document it). Attachments: the app inlines a text file's content in the message.
  A picture is copied into `data\commandcode\attachments\` (emptied each run,
  `workspace.stagePictures`) so the model can see it with `read_file` (Command Code's docs: a
  vision model gets the image itself, see commandcode.ai/docs/vision); `dont-ask` refuses any
  read outside the CLI's folder and the guard allows only those copies. `add_image` gets the
  original path. `AGENTS.md` (`prompt.zig`) also tells the model it has no internet, shell or
  files. Every future headless harness (Claude Code, Copilot CLI...) gets the same lock through
  what that harness documents: its own deny/allow config with only SharkO's MCP allowed, and its
  own pre-tool hook if it has one. Antigravity is the exception (see "Antigravity over ACP").
- **Process.** The CLI runs in a Windows job object, so it ends with the app.
- **MCP server.** HTTP on `127.0.0.1`, on a port chosen at start, with a token per run. Slide tool
  calls go to `engine.bridge` and questions to `engine.questions`, and are answered on the render
  thread as Codex's are; `get_design_guide` is answered on the request thread with the guide's
  text. The turn gets the slide tools only on Presentaciones (`with_slides`).
  The CLI sends a reply's calls at once, one connection each, and every connection stays open
  while its call waits in `Order`: the server keeps up to `Order.max_waiting` (256) connections, each a
  thread that only waits its turn, and the listen backlog is Windows' largest (`SOMAXCONN`), so no
  headless agent's CLI is held back (with 16, a reply of 25 edits lost 9 of them as "fetch failed").

## Antigravity over ACP

Antigravity is the first card of the agent picker (`agents.zig`, index 0). SharkO runs the official
Antigravity CLI (`agy`, found at `%LOCALAPPDATA%\agy\bin\agy.exe` or on `PATH`) unmodified as
`agy acp` and speaks its documented Agent Client Protocol (JSON-RPC lines on stdin and stdout,
protocol version 1), with the user's own Antigravity account and settings. Antigravity's terms allow
exactly this ("wrapping it with a third-party user interface (e.g., via agent client protocol)" and
configuring it through MCP servers and rules); SharkO never uses the CLI's credentials itself,
never calls Google's APIs and never changes or reads the CLI's code. `agy.zig` (`agy/`) runs it and
`ui/agy_chat.zig` is the glue on the render thread.

- **Card.** Without `agy.exe` the card reads "Instalar" and opens `agy.install_url`. With it,
  "Seleccionar" checks the sign-in first (`agy/auth.zig`, a spinner on the button): a `session/new`
  over ACP in a process of its own, ended right after. An answer other than "Authentication
  required", or none in 20 s, chooses the card.
- **Sign-in** (developer, 2026-12-21). SharkO never signs in for the user. With no sign-in, on the
  card or when a turn finds it gone, a window (`ui/agy_sign_in.zig`) says how: close SharkO, run
  `agy` in the terminal, sign in and open SharkO again. "Cerrar SharkO" closes the app and "Volver"
  goes back; pressing the card again checks again.
- **Process** (`agy/conn.zig`). One `agy acp` process, started on the first turn in
  `data\antigravity` and kept alive between turns, in a Windows job object (it ends with the app).
  A reader thread takes every line: answers wake the waiting request, `session/update`
  notifications go to the running turn (`agy/events.zig`), and the agent's
  `session/request_permission` is answered with its allow-once option. The client offers no files
  and no terminal (`clientCapabilities`), so any other request gets "Method not found".
- **No lock (developer, 2026-12-21).** Antigravity runs with the user's own Antigravity permissions;
  SharkO adds no hook or guard for it and grants every permission request. `AGENTS.md` asks the
  model to work only through SharkO's tools and `generate_image`.
- **Workspace** (`agy/workspace.zig`, rewritten before every turn). `AGENTS.md`: the rules the CLI
  loads from its working folder (`agy/prompt.zig`; with the slide editor open, the pictures section
  and SharkO's design skill are appended). `.agents\mcp_config.json`: SharkO's MCP server for this
  run (`serverUrl` on 127.0.0.1, `Authorization: Bearer <token>`, `timeoutSeconds` 3600) with every
  tool set `eager`, so the model sees them as `mcp_sharko_<tool>` with their schemas. The agent's
  `initialize` reply offers no MCP capability, so `session/new` sends `mcpServers: []`.
- **The tools are there before the message** (`agy/tools_wait.zig`). The CLI connects its MCP servers
  in the background, so a prompt sent as soon as the session opens could reach a model with no
  slide tools ("no tengo acceso al editor"). SharkO's MCP server counts the `tools/list` calls it
  answers (`calls.Gate.listed`); with the slide editor open, the first message of each process
  waits for that count to grow (at most 10 s, plus 300 ms to settle; the stop button ends the
  wait). If a turn still ends without the CLI ever asking for the tools, SharkO starts the process
  again, loads the same session and repeats the request once (`prompt.retry_tools`); without tools
  even then, the chat says so and the next message starts the CLI again. A running process keeps
  the rules and MCP config it read, so a new chat, or a turn whose `AGENTS.md` or
  `mcp_config.json` changed (another screen), starts a new process and loads the same session
  there (`turn.needsNewProcess`). Every message about slides also tells the model to reach the
  tools with the CLI's `call_mcp_tool` when it loads them on demand, and pictures through its
  `image-generator` subagent when it has no `generate_image` (`prompt.reach_note`).
- **One session per chat** (developer, 2026-12-21; `agy/conversation.zig`). Every message of a
  chat goes on in the same ACP session: no `session/fork`, no new session per message. The process
  that opened it keeps prompting it as it is; when the process was restarted (`Conn.generation`
  changed), the turn sends `session/load` of it first. Only a new chat (`Agy.reset`), or an agent
  that cannot load it, starts a `session/new`. Undo, edit and regenerate leave the session as it
  is and the next message opens with a note that the user took back their last N messages; a
  turn that showed nothing counts as taken back too.
- **Stop.** The stop button sends ACP's `session/cancel` notification: the agent ends the running
  prompt with `stopReason` `cancelled` and the process and the session stay, so the next message
  goes on in the same conversation. A turn still opening its session, or an agent that does not
  end the prompt within 3 s, has its process ended instead (its job object); the next message
  loads the same session again.
- **Turn** (`agy/turn.zig`). On a session it opens or loads, the app sets Gemini Helium with the
  deepest reasoning the CLI offers (developer, 2026-12-21: always the maximum): through the
  session's `model` option (the Helium variant whose name ranks deepest: Max, then Extra or xhigh,
  then High...) and its `thought_level` option (the deepest named level, else the last of the
  list), or `session/set_model` on the older model list (`agy/session.zig`). The dev console logs
  the model and level it set. Then `session/prompt` carries the app context and the message,
  attached pictures as image blocks and attached text as text blocks. `stopReason` ends the turn
  (`end_turn`, `max_tokens`/`max_turn_requests`, `cancelled`, `refusal`).
- **Events.** `agent_message_chunk` is the reply, `agent_thought_chunk` the reasoning (its newest
  bold title is the heading), `tool_call` seals the text as a note, and
  `plan` entries become the chat's plan. The model ticks its own
  plan with `update_plan` once a slide's screenshot is right.
- **Pictures in layers** (developer, 2026-12-21). Every slide is built in layers so each piece stays
  its own selectable element (`agy/prompt.pictures`, placed after the design skill so it wins over
  it). Back to front: the background, one solid color, never a picture or a gradient; several
  effect layers (3 to 5 on covers, 2 or 3 on content slides, 6 at most, so the editor stays fluid):
  full-slide ones (haze, light rays, particles) and local ones (a burst or a swirl, with x, y and
  w), each its own picture painted on pure black (light effects) or pure white (dark effects) and
  placed with `"layer": "effect"`, which covers the slide when it gets no box; then each subject (a shark, a diver, a coral...)
  as its own picture on a flat backdrop the subject does not use; then native text and icons. A
  slide with pictures takes two replies: the `generate_image` calls first, then the slide's calls
  with the paths they returned. `set_slide_background` refuses a generated picture.
  The model makes pictures with Antigravity's own
  `generate_image` (Nano Banana), which saves a JPEG in the CLI's
  `%USERPROFILE%\.gemini\antigravity-cli\brain\<conversation>\`. Each session SharkO uses adds that
  folder to `Agy.granted`, and `add_image` and `set_slide_background` also take a PNG or JPEG
  straight inside one of those folders (`Exec.generated`, `Exec.isGenerated`).
- **Pictures are spared** (developer, 2026-12-21: the image quota ran out on repeated bubbles).
  `copy_element` copies any element (its picture asset is shared, nothing is generated or stored
  again) to the same slide, right above its original, or to another one (`from_slide` to `slide`),
  with its own position, size, turn, opacity and lock. The design skill ("Make it once, copy the
  rest"), shared by every agent, and Antigravity's pictures section ask for one piece of
  everything that repeats or looks alike and copies of it, and always SVG for silhouettes, bubbles
  and anything small or simple. Richness comes from recycling (developer, 2026-12-22): 3 to 5
  effect pictures for the whole deck, mixed differently on each slide, and before it generates one
  the model compares the screenshots of the slides that exist and copies what serves. A copy
  shares its picture in memory, in `decks.db` and in the PPTX (`Media.add` keeps one per hash).
- **No SVG in place of a picture unasked** (developer, 2026-12-21). When `generate_image` fails or
  its quota ran out, the model leaves the slide as it is and asks with `request_user_input`
  whether to draw an SVG or leave it, also when the message hands over selected elements. Skipping
  the question means leaving it. The rule is in the shared design skill ("Ask the user"), so every
  agent follows it for anything it cannot do as asked.
- **Cut-out pictures** (developer, 2026-12-21). A JPEG has no transparency and the generator never
  paints the exact backdrop hex, so `add_image` cuts every generated picture out before it stores
  it (`Hooks.cut_out`, `codex_deck_host.cutOut`, `ui/picture_cutout.zig`): GDI+ decodes it (at
  most 2048 px on its long side), the backdrop is the per-channel median of the border pixels, and
  the cut only runs when at least 60 % of the border is that color and the border is still opaque.
  Everything of that color reached from the border, plus enclosed patches of it larger than
  1/500 of the picture (the hole of a ring), becomes transparent; colors between `clear` and
  `solid` (RMS distance 24 and 64) fade. The pixels up to two away from the cut are then read as a
  mix of the backdrop and the most distinct solid color within three pixels, which sets their
  alpha, and every partly transparent pixel loses the backdrop's tint (unmixing), so no pale or
  dark halo stays. The empty margins are cropped and the result is stored as PNG. It changes
  nothing (and stores the original) when the picture has no flat backdrop, would lose under 1 %
  or all of it. The reply adds `layer` and `background_removed`; `"layer": "whole"` keeps a
  picture as it is. Pictures the user attached are never changed.
- **Effect layers** (developer, 2026-12-21). `"layer": "effect"` (`Cut.effect`,
  `ui/picture_layer.zig`) turns a full-slide effect painted on black or white into a transparent
  layer without cutting it: the backdrop is black when the border's mean gray is at most 48,
  white when it is at least 207, else nothing changes. Each pixel gets the least alpha that, over
  that backdrop, gives back its color (unmultiplying: for black, alpha is the brightest channel
  and the color is divided by it), less a noise floor of 10 for the JPEG's noise, so glows and
  haze keep every shade of their fade. The picture keeps its size, and without x, y, w and h it
  is placed over the whole slide (fit cover) and locked unless the call says `"locked": false`.
- **Layers and locks** (developer, 2026-12-21). The design skill (`skills/slides.zig`, "Layers
  and locks"), shared by every agent, builds each slide as separate layers and creates the
  scenery (effect layers, glows, decorative shapes and SVG art) locked, with its opacity, in the
  same add call, so the user's clicks reach the content. `add_shape`, `add_svg` and `add_image`
  take `opacity` and `locked`; `add_image` answers `"locked": true` when it locked the picture.
- **Dev console.** Every line to and from `agy acp` and its stderr, with the time since the turn
  started, and the model and effort the turn asked for.

