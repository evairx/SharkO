//! CLI tool: translates an HTML `<body>...</body>` with Tailwind CSS classes
//! into a Zig source file built on `@import("motor").ui`.
//!
//! Usage:
//!   html2zig <input.html> [output.zig] [--module] [--title <t>] [--width <w>] [--height <h>]
const std = @import("std");
const builtin = @import("builtin");
const parser = @import("parser.zig");
const codegen = @import("codegen.zig");

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer if (builtin.mode == .Debug) {
        if (gpa.deinit() == .leak) @panic("html2zig: memory leak detected");
    };
    const a = gpa.allocator();

    const args = try std.process.argsAlloc(a);
    defer std.process.argsFree(a, args);

    var input_path: ?[]const u8 = null;
    var output_path: ?[]const u8 = null;
    var opts = codegen.Options{};

    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        if (std.mem.eql(u8, arg, "-h") or std.mem.eql(u8, arg, "--help")) {
            try printUsage(std.io.getStdOut().writer());
            return;
        } else if (std.mem.eql(u8, arg, "--module")) {
            opts.mode = .module;
        } else if (std.mem.eql(u8, arg, "--title")) {
            i += 1;
            if (i >= args.len) return fail("falta valor para --title");
            opts.title = args[i];
        } else if (std.mem.eql(u8, arg, "--width")) {
            i += 1;
            if (i >= args.len) return fail("falta valor para --width");
            opts.width = std.fmt.parseInt(i32, args[i], 10) catch return fail("valor invalido para --width");
        } else if (std.mem.eql(u8, arg, "--height")) {
            i += 1;
            if (i >= args.len) return fail("falta valor para --height");
            opts.height = std.fmt.parseInt(i32, args[i], 10) catch return fail("valor invalido para --height");
        } else if (std.mem.startsWith(u8, arg, "-")) {
            return failFmt("opcion desconocida: {s}", .{arg});
        } else if (input_path == null) {
            input_path = arg;
        } else if (output_path == null) {
            output_path = arg;
        } else {
            return fail("demasiados argumentos posicionales");
        }
    }

    const in_path = input_path orelse {
        try printUsage(std.io.getStdErr().writer());
        std.process.exit(2);
    };

    const html_bytes = std.fs.cwd().readFileAlloc(a, in_path, 16 << 20) catch |err| {
        return failFmt("no se pudo leer '{s}': {s}", .{ in_path, @errorName(err) });
    };
    defer a.free(html_bytes);

    var doc = parser.parse(a, html_bytes) catch |err| {
        return failFmt("error al parsear '{s}': {s}", .{ in_path, @errorName(err) });
    };
    defer doc.deinit();

    opts.source_name = std.fs.path.basename(in_path);
    const zig_src = try codegen.generate(a, &doc, opts);
    defer a.free(zig_src);

    if (output_path) |out_path| {
        if (std.fs.path.dirname(out_path)) |dir| {
            if (dir.len > 0 and !std.fs.path.isAbsolute(dir)) {
                std.fs.cwd().makePath(dir) catch {};
            }
        }
        const file = std.fs.cwd().createFile(out_path, .{}) catch |err| {
            return failFmt("no se pudo escribir '{s}': {s}", .{ out_path, @errorName(err) });
        };
        defer file.close();
        try file.writeAll(zig_src);
    } else {
        try std.io.getStdOut().writeAll(zig_src);
    }
}

fn printUsage(w: anytype) !void {
    try w.writeAll(
        \\uso: html2zig <entrada.html> [salida.zig] [opciones]
        \\
        \\opciones:
        \\  --module          emite solo buildUi(a) sin main()
        \\  --title <texto>   titulo de la ventana
        \\  --width <px>      ancho inicial de la ventana (defecto: 800)
        \\  --height <px>     alto inicial de la ventana (defecto: 600)
        \\
    );
}

fn fail(msg: []const u8) noreturn {
    std.io.getStdErr().writer().print("html2zig: {s}\n", .{msg}) catch {};
    std.process.exit(1);
}

fn failFmt(comptime fmt: []const u8, args: anytype) noreturn {
    std.io.getStdErr().writer().print("html2zig: " ++ fmt ++ "\n", args) catch {};
    std.process.exit(1);
}
