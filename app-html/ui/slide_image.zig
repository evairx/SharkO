const std = @import("std");
const motor = @import("motor");
const app_state = @import("app_state.zig");
const attachments = @import("attachments.zig");
const picker = @import("picker.zig");
const slide = @import("slide.zig");
const slide_place = @import("slide_place.zig");
const w = motor.win32;
const ui = motor.ui;
const AppState = app_state.AppState;

pub const image_decode_px: u32 = 2 * @as(u32, @intFromFloat(slide_place.image_w));

pub const image_filter = blk: {
    var images: []const u8 = "";
    for (attachments.attachment_types) |t| {
        if (t.kind != .image and t.kind != .svg) continue;
        images = images ++ (if (images.len > 0) ";" else "") ++ "*" ++ t.ext;
    }
    @setEvalBranchQuota(20_000);
    break :blk std.unicode.utf8ToUtf16LeStringLiteral("Imágenes\x00" ++ images ++ "\x00\x00");
};

pub fn startImagePicker(state: *AppState) void {
    if (state.picker_busy.load(.acquire)) return;
    if (state.picker_thread) |thread| thread.join();
    state.picker_thread = null;
    state.picker_busy.store(true, .release);
    state.picker_thread = std.Thread.spawn(.{}, pickImage, .{ state, picker.appWindow() }) catch {
        state.picker_busy.store(false, .release);
        return;
    };
}

fn pickImage(state: *AppState, owner: ?w.HWND) void {
    defer state.picker_busy.store(false, .release);
    state.picker_thread_id.store(w.GetCurrentThreadId(), .release);
    const a = state.a;
    const path = openImagePicker(a, owner) catch {
        warn(a, owner, "No se pudo leer la imagen elegida.");
        return;
    } orelse return;
    defer a.free(path);
    var prepared = prepareImage(a, path) catch |err| {
        refuse(a, owner, attachments.baseName(path), err);
        return;
    };
    if (!queueImage(state, prepared)) prepared.deinit();
}

fn prepareImage(a: std.mem.Allocator, path: []const u8) !ui.PreparedImage {
    const kind = attachments.attachmentType(attachments.baseName(path)) orelse return error.AttachmentTypeNotAllowed;
    if (kind.kind != .image and kind.kind != .svg) return error.AttachmentTypeNotAllowed;
    {
        const bytes = try picker.readAttachment(a, path);
        defer a.free(bytes);
        try picker.checkAttachmentContent(kind.kind, bytes);
    }
    var prepared = try ui.prepareImageFit(a, path, image_decode_px);
    errdefer prepared.deinit();
    if (!prepared.decoded()) return error.AttachmentUnreadable;
    return prepared;
}

fn queueImage(state: *AppState, prepared: ui.PreparedImage) bool {
    state.picked_mutex.lock();
    defer state.picked_mutex.unlock();
    if (state.slide.picked != null) return false;
    state.slide.picked = prepared;
    return true;
}

pub fn showPickedImage(state: *AppState) void {
    state.picked_mutex.lock();
    defer state.picked_mutex.unlock();
    var prepared = state.slide.picked orelse return;
    state.slide.picked = null;
    defer prepared.deinit();
    const item = slide.firstHidden(&state.slide.images) orelse return;
    item.elem.setImagePrepared(&prepared) catch return;
    const media_state = item.elem.media_state orelse return;
    const size = slide_place.imageSize(media_state.nat_w, media_state.nat_h);
    _ = item.elem.setBaseStyle(.{ .width = ui.px(size[0]) }) catch {};
    slide.place(state, item, size[0], size[1]);
}

fn refuse(a: std.mem.Allocator, owner: ?w.HWND, name: []const u8, err: anyerror) void {
    const text = switch (err) {
        error.AttachmentTypeNotAllowed => std.fmt.allocPrint(a, "«{s}» no es una imagen. Se admiten PNG, JPG, GIF, BMP, TIFF y SVG.", .{name}),
        error.AttachmentContentMismatch => std.fmt.allocPrint(a, "«{s}» no es lo que dice su extensión, así que se bloqueó por seguridad.", .{name}),
        error.AttachmentTooLarge => std.fmt.allocPrint(a, "«{s}» pesa más de 25 MB.", .{name}),
        error.AttachmentEmpty => std.fmt.allocPrint(a, "«{s}» está vacío.", .{name}),
        else => std.fmt.allocPrint(a, "No se pudo leer la imagen «{s}».", .{name}),
    } catch return;
    defer a.free(text);
    warn(a, owner, text);
}

fn warn(a: std.mem.Allocator, owner: ?w.HWND, text: []const u8) void {
    const text_w = std.unicode.utf8ToUtf16LeAllocZ(a, text) catch return;
    defer a.free(text_w);
    _ = w.MessageBoxW(owner, text_w, w.utf16z("Agregar imagen"), w.MB_OK | w.MB_ICONWARNING);
}

fn openImagePicker(a: std.mem.Allocator, owner: ?w.HWND) !?[]u8 {
    const filter: [*:0]const u16 = image_filter;
    var file_path = [_]u16{0} ** 4096;
    var dialog = w.OPENFILENAMEW{
        .lStructSize = @sizeOf(w.OPENFILENAMEW),
        .hwndOwner = owner,
        .hInstance = null,
        .lpstrFilter = filter,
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
