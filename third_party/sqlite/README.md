# SQLite 3.55.0 (amalgamation)

The only third-party code in the project, and only in engine.dll (src/engine/). The exe, the
core and the pak use none of it.

- Version: 3.55.0
- SOURCE_ID: `2026-12-07 14:18:39 c63252be05c68d554991a6c822b67595ea358916c16f2c27d1c611000e56a985`
- Origin: the official SQLite source, tag `version-3.55.0` of https://github.com/sqlite/sqlite
  (the project's own mirror of its Fossil repository).
- Generated with: `./configure --disable-tcl && make sqlite3.c`
- License: public domain (https://sqlite.org/copyright.html).

| File | SHA-256 |
| --- | --- |
| sqlite3.c | d16663a4682aed21b2e595c68d94758b94c1efba655636093cf18f12b4c1df5a |
| sqlite3.h | 40f64c4288bb9ec835d5f8926bfcbb610e715af625d4041a4d82beaaa3945ed6 |

Not modified. build.zig compiles it with the options in `sqlite_flags`: thread-safe, WAL
synchronous NORMAL, and without the features the engine doesn't use (JSON, UTF-16 API, load
extension, shared cache, deprecated API, tracing, progress callback, autoinit; the engine calls
`sqlite3_initialize` itself).

Why the amalgamation and not a Zig wrapper library such as vrischmann/zig-sqlite: its branch
for Zig 0.14 is frozen at SQLite 3.49.2, its current branch needs a newer Zig than the one
this project builds with, and it would add a second third-party dependency on top of SQLite.
The engine's own wrapper (src/engine/db.zig) uses about fifteen SQLite functions.

To update: generate `sqlite3.c` and `sqlite3.h` from the new tag the same way, replace both
files, and update this table.
