const std = @import("std");
const motor = @import("motor");
const app_state = @import("app_state.zig");
const attachments = @import("attachments.zig");
const chat_icons = @import("chat_icons.zig");
const ui_file = @import("../ui.zig");
const w = motor.win32;
const ui = motor.ui;
const AppState = app_state.AppState;
const attachment_thumb_px = attachments.attachment_thumb_px;
const attachment_max_bytes = attachments.attachment_max_bytes;
const firstFreeAttachment = attachments.firstFreeAttachment;
const AttachmentKind = attachments.AttachmentKind;
const picker_filter = attachments.picker_filter;
const attachmentType = attachments.attachmentType;
const baseName = attachments.baseName;
const PickedAttachment = attachments.PickedAttachment;
const attachment_count = ui_file.attachment_count;
const showChatFile = ui_file.showChatFile;

pub fn appWindow() ?w.HWND {
    const fg = w.GetForegroundWindow() orelse return null;
    var pid: u32 = 0;
    _ = w.GetWindowThreadProcessId(fg, &pid);
    return if (pid == w.GetCurrentProcessId()) fg else null;
}

pub fn startPicker(state: *AppState, for_chat: bool) void {
    if (state.picker_busy.load(.acquire)) return;
    if (state.picker_thread) |thread| thread.join();
    state.picker_thread = null;
    state.picker_busy.store(true, .release);
    state.picker_thread = std.Thread.spawn(.{}, pickAttachments, .{ state, appWindow(), for_chat }) catch {
        state.picker_busy.store(false, .release);
        return;
    };
}

pub fn pickAttachments(state: *AppState, owner: ?w.HWND, for_chat: bool) void {
    defer state.picker_busy.store(false, .release);
    state.picker_thread_id.store(w.GetCurrentThreadId(), .release);
    const a = state.a;
    const picked = openFilePicker(a, owner) catch |err| {
        const text: []const u8 = if (err == error.TooManyFiles)
            "Puedes elegir como máximo cuatro archivos a la vez."
        else
            "No se pudieron leer los archivos elegidos.";
        showWarning(a, owner, text);
        return;
    } orelse return;
    defer picked.deinit(a);

    var report = std.ArrayListUnmanaged(u8){};
    defer report.deinit(a);
    for (picked.paths[0..picked.count]) |path| {
        var item = prepareAttachment(a, path, for_chat) catch |err| {
            appendRefusal(a, &report, baseName(path), err);
            continue;
        };
        if (!queuePicked(state, item)) {
            item.deinit(a);
            appendReportLine(a, &report, "Solo caben cuatro archivos adjuntos; el resto no se añadió.", .{});
            break;
        }
    }
    if (report.items.len > 0) showWarning(a, owner, report.items);
}

pub fn prepareAttachment(a: std.mem.Allocator, path: []const u8, for_chat: bool) !PickedAttachment {
    const name = baseName(path);
    const kind = attachmentType(name) orelse return error.AttachmentTypeNotAllowed;
    {
        const bytes = try readAttachment(a, path);
        defer a.free(bytes);
        try checkAttachmentContent(kind.kind, bytes);
    }

    var image: ?ui.PreparedImage = null;
    if (kind.kind == .image or kind.kind == .svg) {
        var prepared = try ui.prepareImageThumbnail(a, path, attachment_thumb_px);
        if (!prepared.decoded()) {
            prepared.deinit();
            return error.AttachmentUnreadable;
        }
        image = prepared;
    }
    errdefer if (image) |*prepared| prepared.deinit();

    const stem_end = std.mem.lastIndexOfScalar(u8, name, '.') orelse name.len;
    const short_name = try shortenedFileName(a, name[0..stem_end]);
    errdefer a.free(short_name);
    return .{
        .kind = kind,
        .short_name = short_name,
        .path = try a.dupe(u8, path),
        .image = image,
        .for_chat = for_chat,
    };
}

pub fn queuePicked(state: *AppState, item: PickedAttachment) bool {
    state.picked_mutex.lock();
    defer state.picked_mutex.unlock();
    if (state.picked_count == attachment_count) return false;
    var taken: usize = 0;
    for (state.picked[0..state.picked_count]) |waiting| {
        if (waiting.for_chat == item.for_chat) taken += 1;
    }
    const shown_slots = if (item.for_chat) &state.chat_file_visible else &state.attachment_visible;
    for (shown_slots) |*shown| {
        if (shown.get()) taken += 1;
    }
    if (taken >= attachment_count) return false;
    state.picked[state.picked_count] = item;
    state.picked_count += 1;
    return true;
}

pub fn showPickedAttachments(state: *AppState) void {
    state.picked_mutex.lock();
    defer state.picked_mutex.unlock();
    for (state.picked[0..state.picked_count]) |*item| {
        if (item.for_chat) {
            showChatFile(state, item) catch item.deinit(state.a);
            continue;
        }
        const slot = firstFreeAttachment(state) orelse {
            item.deinit(state.a);
            continue;
        };
        showAttachment(state, slot, item) catch item.deinit(state.a);
    }
    state.picked_count = 0;
}

pub fn showAttachment(state: *AppState, index: usize, item: *PickedAttachment) !void {
    const image = state.attachment_images[index];
    const shows_image = item.image != null;
    if (item.image) |*prepared| {
        try image.setImagePrepared(prepared);
    } else {
        try image.setImageThumbnail("", attachment_thumb_px);
        try state.attachment_doc_icons[index].setImageSource(chat_icons.file_svg);
    }

    if (state.attachment_owned_names[index]) |old| state.a.free(old);
    state.attachment_owned_names[index] = item.short_name;
    if (state.attachment_paths[index]) |old| state.a.free(old);
    state.attachment_paths[index] = item.path;
    state.attachment_names[index].set(item.short_name);
    state.attachment_letters[index].set(item.kind.letter);
    state.attachment_is_image[index].set(shows_image);
    state.attachment_visible[index].set(true);
}

pub fn stopPicker(state: *AppState) void {
    const thread = state.picker_thread orelse return;
    var tries: usize = 0;
    while (state.picker_busy.load(.acquire)) : (tries += 1) {
        if (tries == 150) {
            thread.detach();
            state.picker_thread = null;
            return;
        }
        const id = state.picker_thread_id.load(.acquire);
        if (id != 0) _ = w.EnumThreadWindows(id, closeShownWindow, 0);
        std.Thread.sleep(20 * std.time.ns_per_ms);
    }
    thread.join();
    state.picker_thread = null;
    for (state.picked[0..state.picked_count]) |*item| item.deinit(state.a);
    state.picked_count = 0;
}

pub fn closeShownWindow(hwnd: w.HWND, _: w.LPARAM) callconv(.winapi) i32 {
    if (w.IsWindowVisible(hwnd) != 0) _ = w.PostMessageW(hwnd, w.WM_CLOSE, 0, 0);
    return 1;
}

pub fn readAttachment(a: std.mem.Allocator, path: []const u8) ![]u8 {
    const path_w = try std.unicode.utf8ToUtf16LeAllocZ(a, path);
    defer a.free(path_w);
    const raw = w.CreateFileW(path_w, w.GENERIC_READ, w.FILE_SHARE_READ | w.FILE_SHARE_WRITE, null, w.OPEN_EXISTING, w.FILE_ATTRIBUTE_NORMAL, null);
    if (raw == w.INVALID_HANDLE_VALUE) return error.AttachmentOpenFailed;
    const file: w.HANDLE = @ptrFromInt(@as(usize, @bitCast(raw)));
    defer _ = w.CloseHandle(file);
    var file_size: w.LARGE_INTEGER = undefined;
    if (w.GetFileSizeEx(file, &file_size) == 0 or file_size.QuadPart < 0) return error.AttachmentOpenFailed;
    if (file_size.QuadPart == 0) return error.AttachmentEmpty;
    if (file_size.QuadPart > attachment_max_bytes) return error.AttachmentTooLarge;

    const total: usize = @intCast(file_size.QuadPart);
    const bytes = try a.alloc(u8, total);
    errdefer a.free(bytes);
    var done: usize = 0;
    while (done < total) {
        var got: u32 = 0;
        const chunk: u32 = @intCast(@min(total - done, 1 << 24));
        if (w.ReadFile(file, bytes.ptr + done, chunk, &got, null) == 0 or got == 0) return error.AttachmentOpenFailed;
        done += got;
    }
    return bytes;
}

pub fn checkAttachmentContent(kind: AttachmentKind, bytes: []const u8) !void {
    switch (kind) {
        .image => if (!isRasterImage(bytes)) return error.AttachmentContentMismatch,
        .svg => if (!motor.media.looksLikeSvgBytes(bytes)) return error.AttachmentContentMismatch,
        .pdf => {
            if (std.mem.indexOf(u8, bytes[0..@min(bytes.len, 1024)], "%PDF-") == null) return error.AttachmentContentMismatch;
            for ([_][]const u8{ "/JavaScript", "/JS", "/Launch", "/EmbeddedFile" }) |name| {
                if (hasPdfName(bytes, name)) return error.AttachmentActiveContent;
            }
        },
        .office => {
            if (!std.mem.startsWith(u8, bytes, "PK\x03\x04")) return error.AttachmentContentMismatch;
            if (std.ascii.indexOfIgnoreCase(bytes, "vbaProject.bin") != null) return error.AttachmentHasMacros;
        },
        .text => {
            const utf16 = std.mem.startsWith(u8, bytes, "\xFF\xFE") or std.mem.startsWith(u8, bytes, "\xFE\xFF");
            if (!utf16 and std.mem.indexOfScalar(u8, bytes[0..@min(bytes.len, 64 * 1024)], 0) != null) {
                return error.AttachmentContentMismatch;
            }
        },
    }
}

pub fn isRasterImage(bytes: []const u8) bool {
    const signatures = [_][]const u8{
        "\x89PNG\r\n\x1a\n", "\xFF\xD8\xFF", "GIF87a", "GIF89a", "BM", "II*\x00", "MM\x00*",
    };
    for (signatures) |signature| {
        if (std.mem.startsWith(u8, bytes, signature)) return true;
    }
    return false;
}

pub fn hasPdfName(bytes: []const u8, name: []const u8) bool {
    var from: usize = 0;
    while (std.mem.indexOfPos(u8, bytes, from, name)) |at| {
        const next = at + name.len;
        if (next >= bytes.len or !std.ascii.isAlphanumeric(bytes[next])) return true;
        from = next;
    }
    return false;
}

pub fn shortenedFileName(a: std.mem.Allocator, name: []const u8) ![]u8 {
    var index: usize = 0;
    var chars: usize = 0;
    while (index < name.len and chars < 11) : (chars += 1) {
        index += 1;
        while (index < name.len and name[index] & 0xC0 == 0x80) : (index += 1) {}
    }
    if (index == name.len) return a.dupe(u8, name);
    return std.fmt.allocPrint(a, "{s}…", .{name[0..index]});
}

pub fn appendReportLine(a: std.mem.Allocator, report: *std.ArrayListUnmanaged(u8), comptime fmt: []const u8, args: anytype) void {
    if (report.items.len > 0) report.appendSlice(a, "\n\n") catch return;
    report.writer(a).print(fmt, args) catch {};
}

pub fn appendRefusal(a: std.mem.Allocator, report: *std.ArrayListUnmanaged(u8), name: []const u8, err: anyerror) void {
    switch (err) {
        error.AttachmentTypeNotAllowed => appendReportLine(a, report, "«{s}» no se puede adjuntar. Solo se admiten imágenes (PNG, JPG, GIF, BMP, TIFF, SVG), PDF, Word, PowerPoint, Excel y texto (TXT, MD, CSV).", .{name}),
        error.AttachmentContentMismatch => appendReportLine(a, report, "«{s}» no es lo que dice su extensión, así que se bloqueó por seguridad.", .{name}),
        error.AttachmentHasMacros => appendReportLine(a, report, "«{s}» contiene macros, así que se bloqueó por seguridad.", .{name}),
        error.AttachmentActiveContent => appendReportLine(a, report, "«{s}» contiene código que se ejecuta solo o archivos incrustados, así que se bloqueó por seguridad.", .{name}),
        error.AttachmentTooLarge => appendReportLine(a, report, "«{s}» pesa más de 25 MB.", .{name}),
        error.AttachmentEmpty => appendReportLine(a, report, "«{s}» está vacío.", .{name}),
        error.AttachmentUnreadable => appendReportLine(a, report, "No se pudo leer la imagen «{s}».", .{name}),
        else => appendReportLine(a, report, "No se pudo abrir «{s}».", .{name}),
    }
}

pub fn showWarning(a: std.mem.Allocator, owner: ?w.HWND, text: []const u8) void {
    const text_w = std.unicode.utf8ToUtf16LeAllocZ(a, text) catch return;
    defer a.free(text_w);
    _ = w.MessageBoxW(owner, text_w, w.utf16z("Adjuntar archivos"), w.MB_OK | w.MB_ICONWARNING);
}

pub const PickedFiles = struct {
    paths: [attachment_count][]u8 = undefined,
    count: usize = 0,

    pub fn deinit(self: *const PickedFiles, a: std.mem.Allocator) void {
        for (self.paths[0..self.count]) |path| a.free(path);
    }
};

pub fn openFilePicker(a: std.mem.Allocator, owner: ?w.HWND) !?PickedFiles {
    const filter: [*:0]const u16 = picker_filter;
    var file_path = [_]u16{0} ** 16384;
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
        .lpstrTitle = w.utf16z("Adjuntar archivos"),
        .Flags = w.OFN_FILEMUSTEXIST | w.OFN_PATHMUSTEXIST | w.OFN_NOCHANGEDIR | w.OFN_EXPLORER | w.OFN_ALLOWMULTISELECT,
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

    var picked = PickedFiles{};
    errdefer picked.deinit(a);
    const first_end = std.mem.indexOfScalar(u16, &file_path, 0) orelse return error.InvalidFileDialogResult;
    if (first_end == 0) return error.InvalidFileDialogResult;
    const multi = first_end + 1 < file_path.len and file_path[first_end + 1] != 0;
    if (!multi) {
        picked.paths[0] = try std.unicode.utf16LeToUtf8Alloc(a, file_path[0..first_end]);
        picked.count = 1;
        return picked;
    }

    const directory = file_path[0..first_end];
    var cursor = first_end + 1;
    while (cursor < file_path.len and file_path[cursor] != 0) {
        if (picked.count == attachment_count) return error.TooManyFiles;
        const name_end = cursor + (std.mem.indexOfScalar(u16, file_path[cursor..], 0) orelse return error.InvalidFileDialogResult);
        var full_path = std.ArrayListUnmanaged(u16){};
        defer full_path.deinit(a);
        try full_path.appendSlice(a, directory);
        if (directory.len > 0 and directory[directory.len - 1] != '\\' and directory[directory.len - 1] != '/') {
            try full_path.append(a, '\\');
        }
        try full_path.appendSlice(a, file_path[cursor..name_end]);
        picked.paths[picked.count] = try std.unicode.utf16LeToUtf8Alloc(a, full_path.items);
        picked.count += 1;
        cursor = name_end + 1;
    }
    if (picked.count == 0) return error.InvalidFileDialogResult;
    return picked;
}
