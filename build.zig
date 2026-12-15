const std = @import("std");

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
    const perflog = b.option(bool, "perflog", "Write golayout.log performance log") orelse devtools;

    // Single app target selected by path (directory or .zig entry file).
    const app_path = b.option([]const u8, "app", "App directory or .zig entry file (default: app-zig/main.zig)") orelse "app-zig/main.zig";
    const app_name_opt = b.option([]const u8, "name", "Optional output executable name override");
    // Launcher mode: the app becomes `<name>.dll` and `<name>.exe` is a small launcher that carries
    // it, writes it next to itself when missing and loads it (src/launcher/main.zig).
    const launcher = b.option(bool, "launcher", "Build the app as <name>.dll plus a launcher <name>.exe") orelse false;
    const app_version = b.option(u32, "app_version", "Build number of the app (CI run number; 0 = local build)") orelse 0;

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

    // 1. Shared engine module (`src/`, imported as `@import("motor")`).
    const motor_mod = b.createModule(.{
        .root_source_file = b.path("src/motor.zig"),
        .target = target,
        .optimize = optimize,
    });
    motor_mod.addImport("build_options", build_opts_mod);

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
    configureOptimize(glbpack_host, .ReleaseSafe);

    // 3. Selected application executable (ONE app per build).
    const app_step = b.step("app", "Build the selected -Dapp executable");
    const run_step = b.step("run", "Build and run the selected -Dapp");

    switch (resolveAppTarget(b, app_path, app_name_opt)) {
        .ok => |resolved| if (launcher) {
            const parts = addLauncherApp(b, resolved.name, resolved.entry, resolved.dir, target, optimize, motor_mod, build_opts_mod, glbpack_host, gui, devtools, app_version);
            const install_exe = b.addInstallArtifact(parts.exe, .{});
            const install_dll = b.addInstallArtifact(parts.dll, .{ .implib_dir = .disabled, .pdb_dir = .disabled, .h_dir = .disabled });
            for ([_]*std.Build.Step{ b.getInstallStep(), app_step }) |step| {
                step.dependOn(&install_exe.step);
                step.dependOn(&install_dll.step);
            }
            const run_app = b.addRunArtifact(parts.exe);
            run_app.step.dependOn(&install_dll.step);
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
};

/// The app as `<name>.dll` (src/launcher/app_dll.zig around the app's own entry file) and the
/// launcher `<name>.exe` that carries it (src/launcher/main.zig).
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
    app_version: u32,
) LauncherApp {
    const launcher_opts = b.addOptions();
    launcher_opts.addOption([]const u8, "app_name", name);
    launcher_opts.addOption(u32, "version", app_version);
    launcher_opts.addOption(bool, "devtools", devtools);
    const launcher_opts_mod = launcher_opts.createModule();

    const app_mod = b.createModule(.{ .root_source_file = entry, .target = target, .optimize = optimize });
    app_mod.addImport("motor", motor_mod);
    app_mod.addImport("build_options", build_opts_mod);
    addAppModels(b, app_mod, glbpack, app_dir);

    const dll = b.addSharedLibrary(.{
        .name = name,
        .root_source_file = b.path("src/launcher/app_dll.zig"),
        .target = target,
        .optimize = optimize,
    });
    dll.root_module.addImport("app", app_mod);
    dll.root_module.addImport("launcher_options", launcher_opts_mod);
    linkWin(dll);
    configureOptimize(dll, optimize);

    // The launcher embeds the DLL as it is: the DLL is mostly already-compressed fonts and
    // models, and deflating it saved less than the inflater added to the exe.
    const payload_files = b.addWriteFiles();
    _ = payload_files.addCopyFile(dll.getEmittedBin(), "app.dll");
    const payload_src = payload_files.add("payload.zig",
        \\//! Generated by build.zig: the app DLL the launcher carries.
        \\pub const data = @embedFile("app.dll");
        \\
    );

    const win32_mod = b.createModule(.{ .root_source_file = b.path("src/win32.zig"), .target = target, .optimize = optimize });
    const exe = b.addExecutable(.{
        .name = name,
        .root_source_file = b.path("src/launcher/main.zig"),
        .target = target,
        .optimize = optimize,
    });
    exe.root_module.addImport("win32", win32_mod);
    exe.root_module.addImport("launcher_options", launcher_opts_mod);
    exe.root_module.addAnonymousImport("payload", .{ .root_source_file = payload_src });
    exe.linkSystemLibrary("kernel32");
    exe.linkSystemLibrary("user32");
    if (gui) exe.subsystem = .Windows;
    configureOptimize(exe, optimize);
    return .{ .exe = exe, .dll = dll };
}

/// When `<app_dir>/models` holds .glb files, packs them with `glbpack` and adds the generated
/// `@import("models")` to `module`. Apps without models are left as they are.
fn addAppModels(b: *std.Build, module: *std.Build.Module, glbpack: *std.Build.Step.Compile, app_dir: []const u8) void {
    const models_dir = std.fs.path.join(b.allocator, &.{ app_dir, "models" }) catch @panic("OOM");
    var dir = (if (std.fs.path.isAbsolute(models_dir))
        std.fs.openDirAbsolute(models_dir, .{ .iterate = true })
    else
        b.build_root.handle.openDir(models_dir, .{ .iterate = true })) catch return;
    defer dir.close();

    var names = std.ArrayList([]const u8).init(b.allocator);
    var it = dir.iterate();
    while (it.next() catch null) |ent| {
        if (ent.kind == .file and std.ascii.endsWithIgnoreCase(ent.name, ".glb")) {
            names.append(b.allocator.dupe(u8, ent.name) catch @panic("OOM")) catch @panic("OOM");
        }
    }
    if (names.items.len == 0) return;
    // A fixed order keeps the packed output, and the build cache, stable.
    std.mem.sort([]const u8, names.items, {}, struct {
        fn lessThan(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.lessThan(u8, x, y);
        }
    }.lessThan);

    const run = b.addRunArtifact(glbpack);
    const out_dir = run.addOutputDirectoryArg("models");
    if (dir.access("clips.txt", .{})) |_| {
        run.addArg("--clips");
        run.addFileArg(resolvePath(b, b.pathJoin(&.{ models_dir, "clips.txt" })));
    } else |_| {}
    for (names.items) |name| run.addFileArg(resolvePath(b, b.pathJoin(&.{ models_dir, name })));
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
