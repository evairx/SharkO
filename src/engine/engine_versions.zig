const std = @import("std");
const w = @import("win32");
const files = @import("files");
const net = @import("net.zig");
const feed = @import("feed.zig");
const engine = @import("engine.zig");
const latestMatches = engine.latestMatches;
const exeOutdated = engine.exeOutdated;

pub const versionKey = feed.versionKey;

pub fn validVersion(text: []const u8) bool {
    return versionKey(text) != null;
}

const file_count = files.set_files.len;
pub const i_engine = 0;
pub const i_core = 1;
pub const i_pak = 2;
pub const i_exe = 3;

pub const Latest = struct {
    m: files.Manifest = .{},
    exe_contract: u16 = 0,
    engine_contract: u16 = 0,
    min_exe: u16 = 0,
    min_engine: u16 = 0,

    pub fn parse(text: []const u8) ?Latest {
        var l: Latest = .{ .m = files.Manifest.parse(text) orelse return null };
        if (!validVersion(l.m.ver())) return null;
        var lines = std.mem.splitScalar(u8, text, '\n');
        while (lines.next()) |raw| {
            const line = std.mem.trim(u8, raw, " \t\r");
            const eq = std.mem.indexOfScalar(u8, line, '=') orelse continue;
            const v = std.fmt.parseInt(u16, line[eq + 1 ..], 10) catch continue;
            const key = line[0..eq];
            if (std.mem.eql(u8, key, "exe_contract")) l.exe_contract = v;
            if (std.mem.eql(u8, key, "engine_contract")) l.engine_contract = v;
            if (std.mem.eql(u8, key, "min_exe")) l.min_exe = v;
            if (std.mem.eql(u8, key, "min_engine")) l.min_engine = v;
        }
        if (!l.m.entries[i_core].present or !l.m.entries[i_pak].present) return null;
        return l;
    }
};

pub const TextSink = struct {
    buf: [8192]u8 = undefined,
    len: usize = 0,
    pub const WriteError = error{TooLarge};

    pub fn write(self: *TextSink, bytes: []const u8) WriteError!void {
        if (self.len + bytes.len > self.buf.len) return error.TooLarge;
        @memcpy(self.buf[self.len..][0..bytes.len], bytes);
        self.len += bytes.len;
    }
};

pub const FetchError = net.Error || error{ TooLarge, NoVersions, WrongChannel, NoVersionFile };

pub fn describe(err: anyerror) []const u8 {
    return switch (err) {
        error.Offline => "sin conexión con GitHub",
        error.HttpUnavailable => "Windows no tiene WinHTTP",
        error.NotFound => "la release no tiene ese archivo",
        error.NoVersions => "el canal no tiene versiones publicadas",
        error.NoVersionFile => "no encontré version.json en la rama del canal (404 en GitHub y en su API)",
        error.WrongChannel => "el version.json de la rama es de otro canal",
        error.Gone => "la release ya no está (salió otra versión mientras descargaba)",
        error.HttpStatus => "GitHub respondió con un error",
        error.BadAnswer, error.TooLarge => "el version.json no es válido",
        error.WriteFailed => "no pude escribir en update",
        error.SizeMismatch => "la descarga se cortó o llegó con otro tamaño",
        error.HashMismatch => "el archivo llegó dañado (SHA-256 distinto)",
        error.CopyFailed => "no pude copiar un archivo de latest a update",
        error.PathTooLong => "la ruta de la carpeta es demasiado larga",
        else => @errorName(err),
    };
}

pub const Needs = struct {
    file: [file_count]bool = [_]bool{false} ** file_count,

    pub fn any(self: Needs) bool {
        for (self.file) |b| if (b) return true;
        return false;
    }

    pub fn list(self: Needs, out: []u8) []const u8 {
        var n: usize = 0;
        for (files.set_files, self.file) |name, b| {
            if (!b) continue;
            if (n != 0 and n + 2 <= out.len) {
                @memcpy(out[n..][0..2], ", ");
                n += 2;
            }
            if (n + name.len > out.len) break;
            @memcpy(out[n..][0..name.len], name);
            n += name.len;
        }
        return out[0..n];
    }
};

pub fn computeNeeds(l: *const Latest) Needs {
    var n: Needs = .{};
    inline for (.{ i_engine, i_core, i_pak }) |i| {
        const e = l.m.entries[i];
        if (e.present) n.file[i] = !latestMatches(files.set_files[i], e);
    }
    n.file[i_exe] = exeOutdated(l);
    return n;
}

pub const StageError = net.Error || error{ HashMismatch, CopyFailed, PathTooLong };

pub const FileSink = struct {
    h: w.HANDLE,
    hasher: std.crypto.hash.sha2.Sha256 = std.crypto.hash.sha2.Sha256.init(.{}),
    total: u64 = 0,
    limit: u64,
    pub const WriteError = error{ SizeMismatch, WriteFailed };

    pub fn write(self: *FileSink, bytes: []const u8) WriteError!void {
        self.total += bytes.len;
        if (self.total > self.limit) return error.SizeMismatch;
        self.hasher.update(bytes);
        if (!files.writeAll(self.h, bytes)) return error.WriteFailed;
    }
};
