const std = @import("std");
const motor = @import("motor");
const attachments = @import("../attachments.zig");
const picker = @import("../picker.zig");
const state_mod = @import("state.zig");
const file_mod = @import("file.zig");
const w = motor.win32;
const ui = motor.ui;
const BoardState = state_mod.BoardState;

const decode_px: u32 = 1400;

const filter = blk: {
    var images: []const u8 = "";
    for (attachments.attachment_types) |t| {
        if (t.kind != .image) continue;
        images = images ++ (if (images.len > 0) ";" else "") ++ "*" ++ t.ext;
    }
    @setEvalBranchQuota(20_000);
    break :blk std.unicode.utf8ToUtf16LeStringLiteral("Imágenes\x00" ++ images ++ "\x00\x00");
};

pub fn start(s: *BoardState) void {
    if (s.picker_busy.load(.acquire)) return;
    if (s.picker_thread) |t| t.join();
    s.picker_thread = null;
    s.picker_busy.store(true, .release);
    s.picker_thread = std.Thread.spawn(.{}, pick, .{ s, picker.appWindow() }) catch {
        s.picker_busy.store(false, .release);
        return;
    };
}

fn pick(s: *BoardState, owner: ?w.HWND) void {
    defer s.picker_busy.store(false, .release);
    const a = s.a;
    const path = openDialog(a, owner) catch {
        warn(a, owner, "No se pudo leer la imagen elegida.");
        return;
    } orelse return;
    defer a.free(path);
    const stored: []u8 = blk: {
        const bytes = picker.readAttachment(a, path) catch break :blk &.{};
        defer a.free(bytes);
        break :blk file_mod.storeImage(a, bytes, attachments.baseName(path)) catch &.{};
    };
    var prepared = prepare(a, path) catch {
        a.free(stored);
        const text = std.fmt.allocPrint(a, "No se pudo agregar «{s}». Se admiten PNG, JPG, GIF, BMP y TIFF de hasta 25 MB.", .{attachments.baseName(path)}) catch return;
        defer a.free(text);
        warn(a, owner, text);
        return;
    };
    s.picked_mutex.lock();
    defer s.picked_mutex.unlock();
    if (s.picked != null) {
        prepared.deinit();
        a.free(stored);
        return;
    }
    s.picked = prepared;
    s.picked_file = stored;
}

fn prepare(a: std.mem.Allocator, path: []const u8) !ui.PreparedImage {
    const kind = attachments.attachmentType(attachments.baseName(path)) orelse return error.AttachmentTypeNotAllowed;
    if (kind.kind != .image) return error.AttachmentTypeNotAllowed;
    {
        const bytes = try picker.readAttachment(a, path);
        defer a.free(bytes);
        try picker.checkAttachmentContent(kind.kind, bytes);
    }
    var prepared = try ui.prepareImageFit(a, path, decode_px);
    errdefer prepared.deinit();
    if (prepared.content.bitmap == null) return error.AttachmentUnreadable;
    return prepared;
}

pub fn takePicked(s: *BoardState) void {
    if (!s.picked_mutex.tryLock()) return;
    defer s.picked_mutex.unlock();
    var prepared = s.picked orelse return;
    s.picked = null;
    const stored = s.picked_file orelse &.{};
    s.picked_file = null;
    const bmp = prepared.content.bitmap.?;
    prepared.content.bitmap = null;
    prepared.deinit();
    s.addImage(bmp, @constCast(stored));
}

fn warn(a: std.mem.Allocator, owner: ?w.HWND, text: []const u8) void {
    const text_w = std.unicode.utf8ToUtf16LeAllocZ(a, text) catch return;
    defer a.free(text_w);
    _ = w.MessageBoxW(owner, text_w, w.utf16z("Agregar imagen"), w.MB_OK | w.MB_ICONWARNING);
}

fn openDialog(a: std.mem.Allocator, owner: ?w.HWND) !?[]u8 {
    const f: [*:0]const u16 = filter;
    var file_path = [_]u16{0} ** 4096;
    var dialog = w.OPENFILENAMEW{
        .lStructSize = @sizeOf(w.OPENFILENAMEW),
        .hwndOwner = owner,
        .hInstance = null,
        .lpstrFilter = f,
        .lpstrCustomFilter = null,
        .nMaxCustFilter = 0,
        .nFilterIndex = 1,
        .lpstrFile = file_path[0..].ptr,
        .nMaxFile = @intCast(file_path.len),
        .lpstrFileTitle = null,
        .nMaxFileTitle = 0,
        .lpstrInitialDir = null,
        .lpstrTitle = w.utf16z("Agregar imagen"),
        .Flags = w.OFN_FILEMUSTEXIST | w.OFN_PATHMUSTEXIST | w.OFN_NOCHANGEDIR | w.OFN_EXPLORER,
        .nFileOffset = 0,
        .nFileExtension = 0,
        .lpstrDefExt = null,
        .lCustData = 0,
        .lpfnHook = null,
        .lpTemplateName = null,
        .pvReserved = null,
        .dwReserved = 0,
        .FlagsEx = 0,
    };
    if (w.GetOpenFileNameW(&dialog) == 0) return null;
    const end = std.mem.indexOfScalar(u16, &file_path, 0) orelse return error.InvalidFileDialogResult;
    if (end == 0) return error.InvalidFileDialogResult;
    return try std.unicode.utf16LeToUtf8Alloc(a, file_path[0..end]);
}
