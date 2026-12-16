const std = @import("std");
const abi = @import("src/launcher/abi.zig");

pub fn build(b: *std.Build) void {
    // Executables run on other machines than the one that builds them (CI runners have newer
    // CPUs, AVX-512 among them), so the CPU defaults to the x86-64 baseline instead of `native`.
    // `-Dcpu=native` still builds for the machine at hand.
    const target = b.standardTargetOptions(.{ .default_target = .{ .cpu_model = .baseline } });
    const optimize = b.standardOptimizeOption(.{});

    // Both release and dev app builds may use -Dgui to avoid a console window.
    // Release also compiles out HUD/DevTools and performance logging.
    const gui = b.option(bool, "gui", "Build windowed app with no console (Windows subsystem)") orelse false;
    const devtools = b.option(bool, "devtools", "Include F1 HUD and F2 DevTools panel") orelse true;
    const perflog_opt = b.option(bool, "perflog", "Write golayout.log performance log (never in launcher builds)") orelse devtools;

    // Single app target selected by path (directory or .zig entry file).
    const app_path = b.option([]const u8, "app", "App directory or .zig entry file (default: app-zig/main.zig)") orelse "app-zig/main.zig";
    const app_name_opt = b.option([]const u8, "name", "Optional output executable name override");
    // Launcher mode: `<name>.exe` is only the app's first frame (its window, the still ocean and
    // "Actualizando", drawn on the CPU); the app is `<name>.dll` and its models `<name>.pak`, which
    // the exe loads from its folder (src/launcher/main.zig).
    const launcher = b.option(bool, "launcher", "Build the app as <name>.exe (first frame) + <name>.dll + <name>.pak") orelse false;
    // A launcher build's app runs from %LOCALAPPDATA%\<app>\latest\ and writes no log file there.
    const perflog = perflog_opt and !launcher;
    // The launcher's window copies the app's: same title and client size (app-html's by default).
    const launcher_title = b.option([]const u8, "launcher_title", "Window title of the launcher exe (the app's)") orelse "Crear un documento";
    const launcher_width = b.option(i32, "launcher_width", "Client width of the launcher window in logical px") orelse 1240;
    const launcher_height = b.option(i32, "launcher_height", "Client height of the launcher window in logical px") orelse 680;
    // The launcher exe asks this host's Worker "versiones" (worker/versiones/) for the latest
    // version of its environment and downloads the DLL and pak from it. Empty: no updates.
    // Local builds (app_version 0.0.0) never update, whatever this says.
    const update_host = b.option([]const u8, "update_host", "Host of the Worker the launcher updates from (empty = no updates)") orelse "versiones.akongamer14.workers.dev";
    const update_env = b.option([]const u8, "update_env", "Environment the launcher asks the Worker for (dev or prod; default dev for -Ddevtools builds, prod otherwise)") orelse (if (devtools) "dev" else "prod");
    const app_version = b.option([]const u8, "app_version", "Version of a launcher build's DLL and pak, major.minor.patch (CI reads it from the versions database; 0.0.0 = local build)") orelse "0.0.0";
    if (!isVersion(app_version)) std.debug.panic("-Dapp_version must be major.minor.patch, got \"{s}\"", .{app_version});
    // CI gives the exe the release version in which its code last changed (see
    // .github/workflows/windows-dev-release.yml); a local build takes the app's.
    const launcher_version = b.option([]const u8, "launcher_version", "Version of the launcher exe, major.minor.patch (default: -Dapp_version)") orelse app_version;
    if (!isVersion(launcher_version)) std.debug.panic("-Dlauncher_version must be major.minor.patch, got \"{s}\"", .{launcher_version});
    // Contracts (src/launcher/abi.zig; 0 = that file's number). Tests build exes and engines with
    // other numbers to try the update paths; releases keep the defaults.
    const exe_contract = b.option(u16, "exe_contract", "Host contract the exe runs (0 = abi.zig's)") orelse 0;
    const engine_contract = b.option(u16, "engine_contract", "Contract engine.dll reports (0 = abi.zig's)") orelse 0;
    const min_engine_contract = b.option(u16, "min_engine_contract", "Oldest engine contract the core runs with (0 = abi.zig's)") orelse 0;
    // Makes engine.dll's bytes different without changing its code (update tests).
    const engine_salt = b.option([]const u8, "engine_salt", "Extra text exported by engine.dll (tests)") orelse "";
    // How long the engine trusts its cached version before asking the Worker again.
    const cache_ttl_s = b.option(u32, "cache_ttl", "Seconds the cached latest version stays fresh") orelse 3 * 60 * 60;
    const retry_s = b.option(u32, "retry", "Seconds between tries when a check or download fails") orelse 30;

    // HTML -> Zig UI translator options (`zig build html-to-zig` / `zig build emit-html`).
    const html_path = b.option([]const u8, "html", "HTML input file for html-to-zig / emit-html") orelse "app-html/index.html";
    const out_zig = b.option([]const u8, "out", "Zig UI output path for html-to-zig") orelse "app-html/ui.zig";
    const module_only = b.option(bool, "module", "Emit only buildUi(a) without main() in html-to-zig") orelse false;
    const html_title = b.option([]const u8, "title", "Optional window title override for html-to-zig");
    const html_width = b.option(i32, "width", "Optional window width override for html-to-zig");
    const html_height = b.option(i32, "height", "Optional window height override for html-to-zig");

    const opts = b.addOptions();
    opts.addOption(bool, "devtools", devtools);
    opts.addOption(bool, "perflog", perflog);
    opts.addOption(bool, "gui", gui);
    const d3d11_shader_source = std.fs.cwd().readFileAlloc(
        b.allocator,
        "shaders/dx11/d3d11.hlsl",
        std.math.maxInt(usize),
    ) catch @panic("unable to read shaders/dx11/d3d11.hlsl");
    opts.addOption([]const u8, "d3d11_shader_source", d3d11_shader_source);
    const build_opts_mod = opts.createModule();

    // The DX11 shaders as bytecode (`@import("d3d11_shaders")`): compiled here once, with the
    // build host's d3dcompiler_47.dll (src/tools/hlslpack.zig), so the app doesn't compile them at
    // every start. A host without it leaves them for the app to compile, as before.
    const hlslpack = b.addExecutable(.{
        .name = "hlslpack",
        .root_source_file = b.path("src/tools/hlslpack.zig"),
        .target = b.graph.host,
        .optimize = .ReleaseSafe,
    });
    const hlsl_run = b.addRunArtifact(hlslpack);
    const hlsl_dir = hlsl_run.addOutputDirectoryArg("d3d11_shaders");
    hlsl_run.addFileArg(b.path("shaders/dx11/d3d11.hlsl"));
    const shaders_mod = b.createModule(.{ .root_source_file = hlsl_dir.path(b, "shaders.zig") });

    // 1. Shared engine module (`src/`, imported as `@import("motor")`).
    const motor_mod = b.createModule(.{
        .root_source_file = b.path("src/motor.zig"),
        .target = target,
        .optimize = optimize,
    });
    motor_mod.addImport("build_options", build_opts_mod);
    motor_mod.addImport("d3d11_shaders", shaders_mod);

    // 2. Internal host translator tool (`src/translator/html2zig.zig`).
    // Never installed into bin/; only invoked by `html-to-zig` / `emit-html`
    // and cached under `.zig-out/tools/` when translating.
    const html2zig_host = b.addExecutable(.{
        .name = "html2zig",
        .root_source_file = b.path("src/translator/html2zig.zig"),
        .target = b.graph.host,
        .optimize = .ReleaseSafe,
    });
    configureOptimize(html2zig_host, .ReleaseSafe);

    const cache_html2zig = b.addInstallArtifact(html2zig_host, .{
        .dest_dir = .{ .override = .{ .custom = "tools" } },
    });

    // Step: translate HTML <body> + Tailwind into an editable `.zig` UI file (NO `.exe` in bin/).
    const translate_html = b.addRunArtifact(html2zig_host);
    translate_html.addFileArg(resolvePath(b, html_path));
    translate_html.addArg(out_zig);
    appendTranslatorFlags(b, translate_html, module_only, html_title, html_width, html_height);
    const html_to_zig_step = b.step("html-to-zig", "Translate -Dhtml into editable Zig UI at -Dout (no exe)");
    html_to_zig_step.dependOn(&translate_html.step);
    html_to_zig_step.dependOn(&cache_html2zig.step);

    // Step: print translated Zig UI to stdout without writing any file.
    const emit_html = b.addRunArtifact(html2zig_host);
    emit_html.addFileArg(resolvePath(b, html_path));
    appendTranslatorFlags(b, emit_html, module_only, html_title, html_width, html_height);
    b.step("emit-html", "Print translated Zig UI for -Dhtml to stdout").dependOn(&emit_html.step);

    // Internal host model packer (`src/tools/glbpack.zig`): an app with a `models/` folder gets
    // its .glb files slimmed (only the clips in `models/clips.txt`) and deflated at build time,
    // embedded through the generated `@import("models")`.
    const glbpack_host = b.addExecutable(.{
        .name = "glbpack",
        .root_source_file = b.path("src/tools/glbpack.zig"),
        .target = b.graph.host,
        .optimize = .ReleaseSafe,
    });
    glbpack_host.root_module.addImport("pak", b.createModule(.{ .root_source_file = b.path("src/launcher/pak.zig") }));
    glbpack_host.root_module.addImport("font", b.createModule(.{ .root_source_file = b.path("src/font.zig") }));
    configureOptimize(glbpack_host, .ReleaseSafe);

    // Internal host tool (`src/tools/loadertext.zig`): draws the launcher's "Actualizando" label
    // into src/launcher/loader_text.bin, which the exe embeds. Run `zig build loader-text` after
    // changing the label's font, size or text. WOFF2 needs a Windows host; elsewhere pass a TTF
    // with -Dloader_font.
    const loader_font = b.option([]const u8, "loader_font", "Font for zig build loader-text") orelse "app-html/fonts/Lato-Bold.woff2";
    const loadertext_host = b.addExecutable(.{
        .name = "loadertext",
        .root_source_file = b.path("src/tools/loadertext.zig"),
        .target = b.graph.host,
        .optimize = .ReleaseSafe,
    });
    loadertext_host.root_module.addImport("font", b.createModule(.{ .root_source_file = b.path("src/font.zig") }));
    const draw_label = b.addRunArtifact(loadertext_host);
    draw_label.addArg(b.pathFromRoot("src/launcher/loader_text.bin"));
    draw_label.addFileArg(resolvePath(b, loader_font));
    draw_label.addArgs(&.{ "13", "Actualizando" });
    const loader_text_step = b.step("loader-text", "Redraw the launcher's labels (src/launcher/*_text.bin)");
    loader_text_step.dependOn(&draw_label.step);
    for ([_][2][]const u8{
        .{ "offline_text.bin", "Sin conexión para actualizar" },
        .{ "restart_text.bin", "Reinicia para terminar de actualizar" },
        .{ "button_text.bin", "Reiniciar" },
    }) |label| {
        const draw = b.addRunArtifact(loadertext_host);
        draw.addArg(b.pathFromRoot(b.fmt("src/launcher/{s}", .{label[0]})));
        draw.addFileArg(resolvePath(b, loader_font));
        draw.addArgs(&.{ "13", label[1] });
        loader_text_step.dependOn(&draw.step);
    }

    // 3. Selected application executable (ONE app per build).
    const app_step = b.step("app", "Build the selected -Dapp executable");
    const run_step = b.step("run", "Build and run the selected -Dapp");

    switch (resolveAppTarget(b, app_path, app_name_opt)) {
        .ok => |resolved| if (launcher) {
            const parts = addLauncherApp(b, resolved.name, resolved.entry, resolved.dir, target, optimize, motor_mod, build_opts_mod, glbpack_host, gui, devtools, app_version, launcher_version, .{
                .title = launcher_title,
                .width = launcher_width,
                .height = launcher_height,
            }, .{
                .host = update_host,
                .env = update_env,
                .exe_contract = if (exe_contract != 0) exe_contract else abi.host_contract,
                .engine_contract = if (engine_contract != 0) engine_contract else abi.engine_contract,
                .min_engine_contract = if (min_engine_contract != 0) min_engine_contract else abi.min_engine_contract,
                .engine_salt = engine_salt,
                .cache_ttl_s = cache_ttl_s,
                .retry_s = retry_s,
            });
            const install_exe = b.addInstallArtifact(parts.exe, .{});
            const install_dll = b.addInstallArtifact(parts.dll, .{ .implib_dir = .disabled, .pdb_dir = .disabled, .h_dir = .disabled });
            const install_pak = b.addInstallFileWithDir(parts.pak, .bin, b.fmt("{s}.pak", .{resolved.name}));
            // The exe carries its own copy; this one is what the release uploads.
            const install_engine = b.addInstallFileWithDir(parts.engine.getEmittedBin(), .bin, b.fmt("{s}.engine.dll", .{resolved.name}));
            for ([_]*std.Build.Step{ b.getInstallStep(), app_step }) |step| {
                step.dependOn(&install_engine.step);
                step.dependOn(&install_exe.step);
                step.dependOn(&install_dll.step);
                step.dependOn(&install_pak.step);
            }
            const run_app = b.addRunArtifact(parts.exe);
            run_app.step.dependOn(&install_dll.step);
            run_app.step.dependOn(&install_pak.step);
            run_step.dependOn(&run_app.step);
        } else {
            const app_exe = addMotorApp(b, resolved.name, resolved.entry, target, optimize, motor_mod, build_opts_mod, gui);
            addAppModels(b, app_exe.root_module, glbpack_host, resolved.dir);
            const install_app = b.addInstallArtifact(app_exe, .{});
            b.getInstallStep().dependOn(&install_app.step);
            app_step.dependOn(&install_app.step);

            const run_app = b.addRunArtifact(app_exe);
            run_step.dependOn(&run_app.step);
        },
        .err => |msg| {
            const fail = b.addFail(msg);
            b.getInstallStep().dependOn(&fail.step);
            app_step.dependOn(&fail.step);
            run_step.dependOn(&fail.step);
        },
    }

    // Convenience shortcut to preview `app-html/ui.zig` without installing extra binaries.
    const preview_html = addMotorApp(b, "app-html", b.path("app-html/ui.zig"), target, optimize, motor_mod, build_opts_mod, gui);
    addAppModels(b, preview_html.root_module, glbpack_host, "app-html");
    const run_html = b.addRunArtifact(preview_html);
    b.step("run-html", "Build and run app-html/ui.zig").dependOn(&run_html.step);

    // 4. Unit tests (`src/tests.zig`: layout, font, raster, ui, translator).
    const tests = b.addTest(.{
        .root_source_file = b.path("src/tests.zig"),
        .target = target,
        .optimize = optimize,
    });
    tests.root_module.addImport("build_options", build_opts_mod);
    tests.root_module.addImport("d3d11_shaders", shaders_mod);
    linkWin(tests);
    const run_tests = b.addRunArtifact(tests);
    b.step("test", "Run unit tests").dependOn(&run_tests.step);

    // App scene tests (`app-html/ocean.zig`): run with `zig build test-ocean`.
    const ocean_tests = b.addTest(.{
        .root_source_file = b.path("app-html/ocean.zig"),
        .target = target,
        .optimize = optimize,
    });
    ocean_tests.root_module.addImport("motor", motor_mod);
    ocean_tests.root_module.addImport("build_options", build_opts_mod);
    addAppModels(b, ocean_tests.root_module, glbpack_host, "app-html");
    linkWin(ocean_tests);
    const run_ocean_tests = b.addRunArtifact(ocean_tests);
    b.step("test-ocean", "Run app-html scene tests").dependOn(&run_ocean_tests.step);

    // Optional hardware smoke test; kept separate so unit tests do not require a GPU.
    const dx11_tests = b.addTest(.{
        .root_source_file = b.path("src/d3d11_smoke_test.zig"),
        .target = target,
        .optimize = optimize,
    });
    dx11_tests.root_module.addImport("build_options", build_opts_mod);
    dx11_tests.root_module.addImport("d3d11_shaders", shaders_mod);
    linkWin(dx11_tests);
    const run_dx11_tests = b.addRunArtifact(dx11_tests);
    b.step("test-d3d11", "Run hidden-window Direct3D 11 smoke test").dependOn(&run_dx11_tests.step);
}

const ResolvedApp = union(enum) {
    ok: struct {
        name: []const u8,
        entry: std.Build.LazyPath,
        /// Folder of the app, where an optional `models/` folder lives.
        dir: []const u8,
    },
    err: []const u8,
};

fn resolveAppTarget(b: *std.Build, raw: []const u8, name_opt: ?[]const u8) ResolvedApp {
    var norm = raw;
    while (norm.len > 2 and norm[0] == '.' and (norm[1] == '/' or norm[1] == '\\')) {
        norm = norm[2..];
    }
    while (norm.len > 1 and (norm[norm.len - 1] == '/' or norm[norm.len - 1] == '\\')) {
        if (norm.len == 3 and norm[1] == ':') break;
        norm = norm[0 .. norm.len - 1];
    }
    if (norm.len == 0) {
        return .{ .err = "empty -Dapp path" };
    }

    if (std.ascii.endsWithIgnoreCase(norm, ".zig")) {
        const stem = std.fs.path.stem(norm);
        const derived = blk: {
            if (std.ascii.eqlIgnoreCase(stem, "main") or std.ascii.eqlIgnoreCase(stem, "ui")) {
                if (std.fs.path.dirname(norm)) |parent| {
                    const parent_base = std.fs.path.basename(parent);
                    if (parent_base.len > 0 and !std.mem.eql(u8, parent_base, ".")) {
                        break :blk parent_base;
                    }
                }
            }
            break :blk stem;
        };
        return .{ .ok = .{
            .name = name_opt orelse derived,
            .entry = resolvePath(b, norm),
            .dir = std.fs.path.dirname(norm) orelse ".",
        } };
    }

    var dir = (if (std.fs.path.isAbsolute(norm))
        std.fs.openDirAbsolute(norm, .{ .iterate = true })
    else
        b.build_root.handle.openDir(norm, .{ .iterate = true })) catch |err| switch (err) {
        error.NotDir => return .{ .err = b.fmt("'{s}' is not a directory or .zig file", .{raw}) },
        else => return .{ .err = b.fmt("app path not found: '{s}'", .{raw}) },
    };
    defer dir.close();

    const entry_file: []const u8 = blk: {
        if (dir.access("main.zig", .{})) |_| {
            break :blk "main.zig";
        } else |_| {}

        if (dir.access("ui.zig", .{})) |_| {
            break :blk "ui.zig";
        } else |_| {}

        var it = dir.iterate();
        var count: usize = 0;
        var single_name: []const u8 = "";
        while (it.next() catch null) |ent| {
            if (ent.kind == .file and std.ascii.endsWithIgnoreCase(ent.name, ".zig")) {
                count += 1;
                if (count == 1) {
                    single_name = b.allocator.dupe(u8, ent.name) catch @panic("OOM");
                }
            }
        }
        if (count == 1) break :blk single_name;
        if (count == 0) {
            return .{ .err = b.fmt("no .zig entry file (main.zig or ui.zig) found in '{s}'", .{raw}) };
        }
        return .{ .err = b.fmt("multiple .zig files in '{s}'; specify the .zig file directly via -Dapp", .{raw}) };
    };

    const joined = std.fs.path.join(b.allocator, &.{ norm, entry_file }) catch @panic("OOM");
    const base = std.fs.path.basename(norm);
    const derived = if (base.len > 0 and !std.mem.eql(u8, base, ".")) base else "app";

    return .{ .ok = .{
        .name = name_opt orelse derived,
        .entry = resolvePath(b, joined),
        .dir = norm,
    } };
}

fn addMotorApp(
    b: *std.Build,
    name: []const u8,
    entry: std.Build.LazyPath,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
    motor_mod: *std.Build.Module,
    build_opts_mod: *std.Build.Module,
    gui: bool,
) *std.Build.Step.Compile {
    const exe = b.addExecutable(.{
        .name = name,
        .root_source_file = entry,
        .target = target,
        .optimize = optimize,
    });
    exe.root_module.addImport("motor", motor_mod);
    exe.root_module.addImport("build_options", build_opts_mod);
    linkWin(exe);
    if (gui) exe.subsystem = .Windows;
    configureOptimize(exe, optimize);
    return exe;
}

const LauncherApp = struct {
    exe: *std.Build.Step.Compile,
    dll: *std.Build.Step.Compile,
    engine: *std.Build.Step.Compile,
    pak: std.Build.LazyPath,
};

const LauncherWindow = struct {
    title: []const u8,
    width: i32,
    height: i32,
};

/// Where the launcher updates from and the contracts it builds with (src/engine/).
const LauncherUpdate = struct {
    host: []const u8,
    env: []const u8,
    exe_contract: u16,
    engine_contract: u16,
    min_engine_contract: u16,
    engine_salt: []const u8,
    cache_ttl_s: u32,
    retry_s: u32,
};

/// The app in three files (src/launcher/abi.zig has the contract between them):
///   - `<name>.exe` (src/launcher/main.zig): the app's window and first frame, drawn on the CPU,
///     which loads the other two from its folder; it carries no part of the app;
///   - `<name>.dll` (src/launcher/app_dll.zig around the app's own entry file): Direct3D 11 and
///     the whole app;
///   - `<name>.pak`: the app's models, packed by glbpack, which the DLL reads at startup.
/// The DLL and the pak carry `app_version`; the exe carries `launcher_version`, which is
/// `app_version` unless set on its own. Any exe loads any newer DLL and pak (host contract).
fn addLauncherApp(
    b: *std.Build,
    name: []const u8,
    entry: std.Build.LazyPath,
    app_dir: []const u8,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
    motor_mod: *std.Build.Module,
    build_opts_mod: *std.Build.Module,
    glbpack: *std.Build.Step.Compile,
    gui: bool,
    devtools: bool,
    app_version: []const u8,
    launcher_version: []const u8,
    window: LauncherWindow,
    update: LauncherUpdate,
) LauncherApp {
    // The DLL's options and the exe's are apart, so changing the exe's version rebuilds the exe only.
    const dll_opts = b.addOptions();
    dll_opts.addOption([]const u8, "version", app_version);
    dll_opts.addOption(u16, "min_engine_contract", update.min_engine_contract);
    dll_opts.addOption(u16, "host_contract", update.exe_contract);
    const dll_opts_mod = dll_opts.createModule();

    const launcher_opts = b.addOptions();
    launcher_opts.addOption([]const u8, "app_name", name);
    launcher_opts.addOption([]const u8, "launcher_version", launcher_version);
    // Local builds (0.0.0) never update.
    launcher_opts.addOption(bool, "update_enabled", update.host.len != 0 and !std.mem.eql(u8, app_version, "0.0.0"));
    launcher_opts.addOption(bool, "devtools", devtools);
    launcher_opts.addOption([]const u8, "window_title", window.title);
    launcher_opts.addOption(i32, "window_width", window.width);
    launcher_opts.addOption(i32, "window_height", window.height);
    launcher_opts.addOption([]const u8, "update_host", update.host);
    launcher_opts.addOption([]const u8, "update_env", update.env);
    launcher_opts.addOption(u16, "exe_contract", update.exe_contract);
    launcher_opts.addOption(u32, "cache_ttl_s", update.cache_ttl_s);
    const launcher_opts_mod = launcher_opts.createModule();

    // One models module for the app and the DLL entry, so the pak the entry installs is the one
    // the app finds.
    const models_mod = b.createModule(.{ .root_source_file = b.path("src/launcher/pak_models.zig"), .target = target, .optimize = optimize });
    const app_mod = b.createModule(.{ .root_source_file = entry, .target = target, .optimize = optimize });
    app_mod.addImport("motor", motor_mod);
    app_mod.addImport("build_options", build_opts_mod);
    app_mod.addImport("models", models_mod);

    const dll = b.addSharedLibrary(.{
        .name = name,
        .root_source_file = b.path("src/launcher/app_dll.zig"),
        .target = target,
        .optimize = optimize,
    });
    dll.root_module.addImport("app", app_mod);
    dll.root_module.addImport("motor", motor_mod);
    dll.root_module.addImport("models", models_mod);
    dll.root_module.addImport("launcher_options", dll_opts_mod);
    linkWin(dll);
    configureOptimize(dll, optimize);

    const pak = addAppPak(b, glbpack, app_dir, name, app_version);

    const win32_mod = b.createModule(.{ .root_source_file = b.path("src/win32.zig"), .target = target, .optimize = optimize });
    const api_mod = b.createModule(.{ .root_source_file = b.path("src/engine/api.zig"), .target = target, .optimize = optimize });
    const files_mod = b.createModule(.{ .root_source_file = b.path("src/engine/files.zig"), .target = target, .optimize = optimize });
    files_mod.addImport("win32", win32_mod);
    files_mod.addImport("engine_api", api_mod);
    const engine = addEngine(b, target, optimize, win32_mod, api_mod, files_mod, update);
    // The engine's own tests (Worker answers, manifests, the SQLite cache): `zig build test-engine`
    // with -Dlauncher=true, on Windows.
    const engine_tests = b.addTest(.{ .root_source_file = b.path("src/engine/engine.zig"), .target = target, .optimize = optimize });
    addEngineDeps(b, engine_tests, win32_mod, api_mod, files_mod, update);
    b.step("test-engine", "Run engine.dll's tests (needs -Dlauncher=true)").dependOn(&b.addRunArtifact(engine_tests).step);

    // The labels the exe draws, packed (src/launcher/blob.zig). It carries no engine.dll: the
    // first run downloads it.
    const blobpack = b.addExecutable(.{
        .name = "blobpack",
        .root_source_file = b.path("src/tools/blobpack.zig"),
        .target = b.graph.host,
        .optimize = .ReleaseSafe,
    });
    const pack = b.addRunArtifact(blobpack);
    const blob_dir = pack.addOutputDirectoryArg("launcher_blobs");
    inline for (.{ "loader_text", "offline_text", "restart_text", "button_text" }) |label| {
        pack.addArg(label);
        pack.addFileArg(b.path("src/launcher/" ++ label ++ ".bin"));
    }
    const blobs_mod = b.createModule(.{ .root_source_file = blob_dir.path(b, "blobs.zig") });

    const ocean_mod = b.createModule(.{ .root_source_file = b.path("src/ocean_backdrop.zig"), .target = target, .optimize = optimize });
    const outline_mod = b.createModule(.{ .root_source_file = b.path("src/shark_outline.zig"), .target = target, .optimize = optimize });
    const exe = b.addExecutable(.{
        .name = name,
        .root_source_file = b.path("src/launcher/main.zig"),
        .target = target,
        .optimize = optimize,
    });
    exe.root_module.addImport("win32", win32_mod);
    exe.root_module.addImport("ocean_backdrop", ocean_mod);
    exe.root_module.addImport("shark_outline", outline_mod);
    exe.root_module.addImport("launcher_options", launcher_opts_mod);
    exe.root_module.addImport("engine_api", api_mod);
    exe.root_module.addImport("files", files_mod);
    exe.root_module.addImport("engine_net", b.createModule(.{ .root_source_file = b.path("src/engine/net.zig"), .target = target, .optimize = optimize }));
    exe.root_module.addImport("launcher_blobs", blobs_mod);
    exe.linkSystemLibrary("kernel32");
    exe.linkSystemLibrary("user32");
    exe.linkSystemLibrary("gdi32");
    exe.linkSystemLibrary("dwmapi");
    exe.linkSystemLibrary("advapi32");
    if (gui) exe.subsystem = .Windows;
    configureOptimize(exe, optimize);
    return .{ .exe = exe, .dll = dll, .engine = engine, .pak = pak };
}

/// engine.dll (src/engine/engine.zig): the app's local database, built on the official SQLite
/// amalgamation in third_party/sqlite (the one third-party library, and only in this DLL).
fn addEngine(
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
    win32_mod: *std.Build.Module,
    api_mod: *std.Build.Module,
    files_mod: *std.Build.Module,
    update: LauncherUpdate,
) *std.Build.Step.Compile {
    const engine = b.addSharedLibrary(.{
        .name = "engine",
        .root_source_file = b.path("src/engine/engine.zig"),
        .target = target,
        .optimize = optimize,
    });
    addEngineDeps(b, engine, win32_mod, api_mod, files_mod, update);
    configureOptimize(engine, optimize);
    return engine;
}

fn addEngineDeps(
    b: *std.Build,
    step: *std.Build.Step.Compile,
    win32_mod: *std.Build.Module,
    api_mod: *std.Build.Module,
    files_mod: *std.Build.Module,
    update: LauncherUpdate,
) void {
    const engine_opts = b.addOptions();
    engine_opts.addOption(u16, "contract", update.engine_contract);
    engine_opts.addOption([]const u8, "salt", update.engine_salt);
    engine_opts.addOption(u32, "retry_s", update.retry_s);
    step.root_module.addImport("win32", win32_mod);
    step.root_module.addImport("engine_api", api_mod);
    step.root_module.addImport("files", files_mod);
    step.root_module.addImport("engine_options", engine_opts.createModule());
    step.addIncludePath(b.path("third_party/sqlite"));
    step.addCSourceFile(.{ .file = b.path("third_party/sqlite/sqlite3.c"), .flags = &sqlite_flags });
    step.linkLibC();
    step.linkSystemLibrary("kernel32");
}

/// SQLite's compile options: only what the engine uses (third_party/sqlite/README.md).
const sqlite_flags = [_][]const u8{
    "-DSQLITE_DQS=0",
    "-DSQLITE_THREADSAFE=1",
    "-DSQLITE_DEFAULT_MEMSTATUS=0",
    "-DSQLITE_DEFAULT_WAL_SYNCHRONOUS=1",
    "-DSQLITE_LIKE_DOESNT_MATCH_BLOBS",
    "-DSQLITE_MAX_EXPR_DEPTH=0",
    "-DSQLITE_OMIT_DECLTYPE",
    "-DSQLITE_OMIT_DEPRECATED",
    "-DSQLITE_OMIT_PROGRESS_CALLBACK",
    "-DSQLITE_OMIT_SHARED_CACHE",
    "-DSQLITE_USE_ALLOCA",
    "-DSQLITE_OMIT_AUTOINIT",
    "-DSQLITE_STRICT_SUBTYPE=1",
    "-DSQLITE_OMIT_LOAD_EXTENSION",
    "-DSQLITE_OMIT_JSON",
    "-DSQLITE_OMIT_UTF16",
    "-DSQLITE_OMIT_COMPLETE",
    "-DSQLITE_OMIT_GET_TABLE",
    "-DSQLITE_OMIT_TRACE",
    "-DSQLITE_WIN32_MALLOC",
    "-DSQLITE_OMIT_SEH",
    "-Os",
    "-ffunction-sections",
    "-fdata-sections",
    "-fno-asynchronous-unwind-tables",
    "-fno-unwind-tables",
};

/// "major.minor.patch", digits only.
fn isVersion(text: []const u8) bool {
    var dots: usize = 0;
    var digits: usize = 0;
    for (text) |c| {
        if (c == '.') {
            if (digits == 0) return false;
            dots += 1;
            digits = 0;
        } else if (c >= '0' and c <= '9') {
            digits += 1;
            if (digits > 5) return false;
        } else return false;
    }
    return dots == 2 and digits > 0;
}

/// The app's `<name>.pak`: its models/*.glb and fonts/*, packed by glbpack. An app without them
/// gets an empty pak, so the files always ship together.
fn addAppPak(b: *std.Build, glbpack: *std.Build.Step.Compile, app_dir: []const u8, name: []const u8, version: []const u8) std.Build.LazyPath {
    const found = appModels(b, app_dir);
    const run = b.addRunArtifact(glbpack);
    _ = run.addOutputDirectoryArg("models");
    if (found.clips) |c| {
        run.addArg("--clips");
        run.addFileArg(c);
    }
    run.addArg("--pak");
    const pak = run.addOutputFileArg(b.fmt("{s}.pak", .{name}));
    run.addArg(version);
    for (found.files) |f| run.addFileArg(f);
    for (found.fonts) |f| run.addFileArg(f);
    return pak;
}

const AppModels = struct {
    files: []const std.Build.LazyPath = &.{},
    clips: ?std.Build.LazyPath = null,
    fonts: []const std.Build.LazyPath = &.{},
};

/// The .glb files of `<app_dir>/models`, sorted, its clips.txt if there is one, and the fonts of
/// `<app_dir>/fonts`, sorted.
fn appModels(b: *std.Build, app_dir: []const u8) AppModels {
    const models_dir = std.fs.path.join(b.allocator, &.{ app_dir, "models" }) catch @panic("OOM");
    var found: AppModels = .{ .fonts = appFiles(b, app_dir, "fonts", &.{ ".ttf", ".otf", ".woff", ".woff2" }) };
    found.files = appFiles(b, app_dir, "models", &.{".glb"});
    var dir = (if (std.fs.path.isAbsolute(models_dir))
        std.fs.openDirAbsolute(models_dir, .{})
    else
        b.build_root.handle.openDir(models_dir, .{})) catch return found;
    defer dir.close();
    if (dir.access("clips.txt", .{})) |_| {
        found.clips = resolvePath(b, b.pathJoin(&.{ models_dir, "clips.txt" }));
    } else |_| {}
    return found;
}

/// The files of `<app_dir>/<sub>` ending in one of `exts`, sorted (a fixed order keeps the packed
/// output, and the build cache, stable).
fn appFiles(b: *std.Build, app_dir: []const u8, sub: []const u8, exts: []const []const u8) []const std.Build.LazyPath {
    const sub_dir = std.fs.path.join(b.allocator, &.{ app_dir, sub }) catch @panic("OOM");
    var dir = (if (std.fs.path.isAbsolute(sub_dir))
        std.fs.openDirAbsolute(sub_dir, .{ .iterate = true })
    else
        b.build_root.handle.openDir(sub_dir, .{ .iterate = true })) catch return &.{};
    defer dir.close();

    var names = std.ArrayList([]const u8).init(b.allocator);
    var it = dir.iterate();
    while (it.next() catch null) |ent| {
        if (ent.kind != .file) continue;
        for (exts) |ext| {
            if (std.ascii.endsWithIgnoreCase(ent.name, ext)) {
                names.append(b.allocator.dupe(u8, ent.name) catch @panic("OOM")) catch @panic("OOM");
                break;
            }
        }
    }
    std.mem.sort([]const u8, names.items, {}, struct {
        fn lessThan(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.lessThan(u8, x, y);
        }
    }.lessThan);
    const files = b.allocator.alloc(std.Build.LazyPath, names.items.len) catch @panic("OOM");
    for (names.items, files) |n, *f| f.* = resolvePath(b, b.pathJoin(&.{ sub_dir, n }));
    return files;
}

/// When `<app_dir>/models` holds .glb files or `<app_dir>/fonts` holds fonts, packs them with
/// `glbpack` and adds the generated `@import("models")` to `module`. Apps without either are left
/// as they are.
fn addAppModels(b: *std.Build, module: *std.Build.Module, glbpack: *std.Build.Step.Compile, app_dir: []const u8) void {
    const found = appModels(b, app_dir);
    if (found.files.len == 0 and found.fonts.len == 0) return;
    const run = b.addRunArtifact(glbpack);
    const out_dir = run.addOutputDirectoryArg("models");
    if (found.clips) |c| {
        run.addArg("--clips");
        run.addFileArg(c);
    }
    for (found.files) |f| run.addFileArg(f);
    for (found.fonts) |f| run.addFileArg(f);
    module.addAnonymousImport("models", .{ .root_source_file = out_dir.path(b, "models.zig") });
}

fn resolvePath(b: *std.Build, p: []const u8) std.Build.LazyPath {
    if (std.fs.path.isAbsolute(p)) {
        return .{ .cwd_relative = p };
    }
    return b.path(p);
}

fn appendTranslatorFlags(
    b: *std.Build,
    run: *std.Build.Step.Run,
    module_only: bool,
    title: ?[]const u8,
    width: ?i32,
    height: ?i32,
) void {
    if (module_only) run.addArg("--module");
    if (title) |t| run.addArgs(&.{ "--title", t });
    if (width) |w| run.addArgs(&.{ "--width", b.fmt("{d}", .{w}) });
    if (height) |h| run.addArgs(&.{ "--height", b.fmt("{d}", .{h}) });
}

fn configureOptimize(exe: *std.Build.Step.Compile, optimize: std.builtin.OptimizeMode) void {
    if (optimize != .Debug) {
        exe.root_module.strip = true;
        exe.build_id = .none;
    }
    if (optimize == .ReleaseSmall) {
        exe.root_module.unwind_tables = .none;
        exe.root_module.omit_frame_pointer = true;
        exe.root_module.error_tracing = false;
    }
}

fn linkWin(step: *std.Build.Step.Compile) void {
    step.linkSystemLibrary("user32");
    step.linkSystemLibrary("gdi32");
    step.linkSystemLibrary("kernel32");
    step.linkSystemLibrary("dwmapi");
    step.linkSystemLibrary("advapi32");
    step.linkSystemLibrary("comdlg32");
}
