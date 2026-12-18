const std = @import("std");
const motor = @import("motor");
const model = @import("model.zig");
const file_mod = @import("file.zig");
const paths = @import("paths.zig");
const export_mod = @import("export.zig");
const anim_mod = @import("anim.zig");
const ui = motor.ui;
const Item = model.Item;
const Vec = model.Vec;
const Box = model.Box;

pub const Tool = enum(u8) { select, hand, rect, diamond, ellipse, arrow, line, draw, text, image, eraser };
pub const tool_count = @typeInfo(Tool).@"enum".fields.len;

pub const Drag = enum(u8) { none, pan, create, draw, move, resize, rotate, point, band, erase };

pub const stroke_colors = [_]u32{ 0xFF1B2A3A, 0xFFE03131, 0xFF2F9E44, 0xFF1971C2, 0xFFF08C00 };
/// The last one is see-through, to paint a zone over a block of cells.
pub const fill_colors = [_]u32{ 0, 0xFFFFC9C9, 0xFFB2F2BB, 0xFFA5D8FF, 0xFFFFEC99, 0x667048E8 };
pub const widths = [_]f32{ 1, 2, 4 };
pub const font_sizes = [_]f32{ 16, 20, 28, 36 };
pub const grid_sizes = [_]f32{ 8, 10, 16, 20, 24, 32, 40, 48, 64 };
pub const min_zoom: f32 = 0.1;
pub const max_zoom: f32 = 10;

pub const zoom_names = blk: {
    @setEvalBranchQuota(400_000);
    var out: [1001][]const u8 = undefined;
    for (0..1001) |i| out[i] = std.fmt.comptimePrint("{d}%", .{i});
    break :blk out;
};

pub const grid_names = blk: {
    @setEvalBranchQuota(40_000);
    var out: [65][]const u8 = undefined;
    for (0..65) |i| out[i] = std.fmt.comptimePrint("{d} px", .{i});
    break :blk out;
};

pub const What = enum(u8) { tool, stroke, fill, width, stroke_style, edge, font };

pub const PickCtx = struct { state: *BoardState, what: What, idx: u8 };

/// A button's name and shortcut, shown while the pointer is over it.
pub const Tip = struct {
    s: *BoardState,
    text: []const u8,
};

pub const Drawer = anim_mod.Drawer;

/// The number fields of the properties panel.
pub const Prop = enum(u8) { x, y, w, h, rot, radius, opacity };
pub const prop_count = @typeInfo(Prop).@"enum".fields.len;

pub const PropCtx = struct { state: *BoardState, prop: Prop };

pub const BoardImage = struct {
    img: motor.renderer.Image,
    bgra: []u8,
    /// File name in the board's image folder ("" when it could not be copied).
    file: []u8 = &.{},
};

pub const BoardState = struct {
    a: std.mem.Allocator = undefined,
    inited: bool = false,
    ts: ?*ui.Typesetter = null,
    scene: model.Scene = .{},
    history: model.History = .{},
    clipboard: std.ArrayListUnmanaged(Item) = .{},

    scroll_x: f32 = -60,
    scroll_y: f32 = -40,
    zoom: f32 = 1,
    view_w: f32 = 0,
    view_h: f32 = 0,
    mouse: Vec = .{ 0, 0 },
    focused: bool = false,
    blink_ns: i64 = 0,

    tool: Tool = .select,
    locked: bool = false,
    style: model.Style = .{},
    grid_on: bool = false,
    grid: f32 = 20,

    drag: Drag = .none,
    start: Vec = .{ 0, 0 },
    last_screen: Vec = .{ 0, 0 },
    applied: Vec = .{ 0, 0 },
    handle: model.Handle = .none,
    point_index: usize = 0,
    active_id: u32 = 0,
    orig: ?Item = null,
    orig_box: Box = .{ .x0 = 0, .y0 = 0, .x1 = 0, .y1 = 0 },
    before: ?model.Scene = null,
    band: ?Box = null,
    /// Smart guides shown while moving or resizing, in board units.
    guide_x: ?f32 = null,
    guide_y: ?f32 = null,
    rot_start: f32 = 0,
    /// When the selection last changed, for the handles' pop-in.
    sel_ns: i64 = 0,
    alt_dup: bool = false,
    sel_sig: u64 = 0,
    /// A typed property change in progress, kept as one undo step.
    prop_before: ?model.Scene = null,

    edit_id: ?u32 = null,
    edit_before: ?model.Scene = null,

    images: std.ArrayListUnmanaged(*BoardImage) = .{},
    picked_mutex: std.Thread.Mutex = .{},
    picked: ?ui.PreparedImage = null,
    picked_file: ?[]u8 = null,
    /// Something changed since the last save to the .plano file.
    dirty: bool = false,
    loaded: bool = false,
    board_bufs: [2][80]u8 = undefined,
    board_flip: u1 = 0,
    board_len: usize = 0,
    /// Side drawer drawn on the board: imported images or the list of boards.
    drawer: Drawer = .none,
    drawer_scroll: f32 = 0,
    boards: ?[][]u8 = null,
    library_scanned: bool = false,
    /// Tab the side panel shows when it opens again.
    side_tab: Drawer = .boards,
    /// Inline rename of a page in the side panel.
    renaming: bool = false,
    rename_buf: [80]u8 = undefined,
    rename_len: usize = 0,
    rename_from: [80]u8 = undefined,
    rename_from_len: usize = 0,
    /// Motion of the painted content (selection, drawer, grid, new images).
    anim: anim_mod.Anim = .{},

    export_mutex: std.Thread.Mutex = .{},
    export_thread: ?std.Thread = null,
    export_busy: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    export_path: ?[]u8 = null,
    export_format: export_mod.Format = .png,

    toast_buf: [200]u8 = undefined,
    toast_len: usize = 0,
    toast_at: i64 = 0,
    picker_thread: ?std.Thread = null,
    picker_busy: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    image_at: Vec = .{ 0, 0 },

    tool_on: [tool_count]ui.Store(bool) = undefined,
    lock_on: ui.Store(bool) = undefined,
    grid_store: ui.Store(bool) = undefined,
    panel_shown: ui.Store(bool) = undefined,
    stroke_on: [stroke_colors.len]ui.Store(bool) = undefined,
    fill_on: [fill_colors.len]ui.Store(bool) = undefined,
    width_on: [widths.len]ui.Store(bool) = undefined,
    style_on: [3]ui.Store(bool) = undefined,
    edge_on: [2]ui.Store(bool) = undefined,
    font_on: [font_sizes.len]ui.Store(bool) = undefined,
    zoom_label: ui.Store([]const u8) = undefined,
    grid_label: ui.Store([]const u8) = undefined,
    info_shown: ui.Store(bool) = undefined,
    info_label: ui.Store([]const u8) = undefined,
    tip_shown: ui.Store(bool) = undefined,
    board_label: ui.Store([]const u8) = undefined,
    drawer_images: ui.Store(bool) = undefined,
    drawer_boards: ui.Store(bool) = undefined,
    /// Side panel open (top bar button lit) and its painted width so far.
    side_on: ui.Store(bool) = undefined,
    side_w: ui.Store(f32) = undefined,
    tip_label: ui.Store([]const u8) = undefined,
    props_shown: ui.Store(bool) = undefined,
    font_shown: ui.Store(bool) = undefined,
    group_label: ui.Store([]const u8) = undefined,
    prop_store: [prop_count]ui.Store([]const u8) = undefined,
    prop_buf: [prop_count][2][24]u8 = undefined,
    prop_flip: [prop_count]bool = [_]bool{false} ** prop_count,
    prop_ctx: [prop_count]PropCtx = undefined,
    info_buf: [2][160]u8 = undefined,
    info_flip: bool = false,

    tool_ctx: [tool_count]PickCtx = undefined,
    stroke_ctx: [stroke_colors.len]PickCtx = undefined,
    fill_ctx: [fill_colors.len]PickCtx = undefined,
    width_ctx: [widths.len]PickCtx = undefined,
    style_ctx: [3]PickCtx = undefined,
    edge_ctx: [2]PickCtx = undefined,
    font_ctx: [font_sizes.len]PickCtx = undefined,

    pub fn init(self: *BoardState, a: std.mem.Allocator) !void {
        self.a = a;
        for (&self.tool_on, 0..) |*st, i| st.* = ui.stores(bool, a, i == 0);
        self.lock_on = ui.stores(bool, a, false);
        self.grid_store = ui.stores(bool, a, false);
        self.panel_shown = ui.stores(bool, a, false);
        for (&self.stroke_on, 0..) |*st, i| st.* = ui.stores(bool, a, i == 0);
        for (&self.fill_on, 0..) |*st, i| st.* = ui.stores(bool, a, i == 0);
        for (&self.width_on, 0..) |*st, i| st.* = ui.stores(bool, a, i == 1);
        for (&self.style_on, 0..) |*st, i| st.* = ui.stores(bool, a, i == 0);
        for (&self.edge_on, 0..) |*st, i| st.* = ui.stores(bool, a, i == 1);
        for (&self.font_on, 0..) |*st, i| st.* = ui.stores(bool, a, i == 1);
        self.zoom_label = ui.stores([]const u8, a, zoom_names[100]);
        self.grid_label = ui.stores([]const u8, a, grid_names[20]);
        self.info_shown = ui.stores(bool, a, false);
        self.info_label = ui.stores([]const u8, a, "");
        self.tip_shown = ui.stores(bool, a, false);
        self.board_label = ui.stores([]const u8, a, "Pizarra 1");
        self.drawer_images = ui.stores(bool, a, false);
        self.drawer_boards = ui.stores(bool, a, false);
        self.side_on = ui.stores(bool, a, false);
        self.side_w = ui.stores(f32, a, 0);
        self.tip_label = ui.stores([]const u8, a, "");
        self.props_shown = ui.stores(bool, a, false);
        self.font_shown = ui.stores(bool, a, false);
        self.group_label = ui.stores([]const u8, a, "");
        for (&self.prop_store, 0..) |*st, i| {
            st.* = ui.stores([]const u8, a, "");
            self.prop_ctx[i] = .{ .state = self, .prop = @enumFromInt(i) };
        }
        initCtx(self, &self.tool_ctx, .tool);
        initCtx(self, &self.stroke_ctx, .stroke);
        initCtx(self, &self.fill_ctx, .fill);
        initCtx(self, &self.width_ctx, .width);
        initCtx(self, &self.style_ctx, .stroke_style);
        initCtx(self, &self.edge_ctx, .edge);
        initCtx(self, &self.font_ctx, .font);
        // Boards saved under the old Spanish folder move to data\boards now,
        // at start, whether or not Planificación is opened this time.
        file_mod.migrate(a);
        self.inited = true;
    }

    fn initCtx(self: *BoardState, ctxs: []PickCtx, what: What) void {
        for (ctxs, 0..) |*c, i| c.* = .{ .state = self, .what = what, .idx = @intCast(i) };
    }

    pub fn deinit(self: *BoardState) void {
        if (!self.inited) return;
        if (self.picker_thread) |t| t.join();
        self.picker_thread = null;
        if (self.export_thread) |t| t.join();
        self.export_thread = null;
        if (self.export_path) |p| self.a.free(p);
        self.export_path = null;
        self.scene.deinit(self.a);
        self.history.deinit(self.a);
        for (self.clipboard.items) |*it| it.deinit(self.a);
        self.clipboard.deinit(self.a);
        self.dropOrig();
        if (self.before) |*b| b.deinit(self.a);
        self.before = null;
        if (self.edit_before) |*b| b.deinit(self.a);
        self.edit_before = null;
        if (self.dirty) file_mod.save(self) catch {};
        for (self.images.items) |im| {
            self.a.free(im.bgra);
            self.a.free(im.file);
            self.a.destroy(im);
        }
        if (self.boards) |l| file_mod.freeList(self.a, l);
        self.boards = null;
        if (self.picked_file) |f| self.a.free(f);
        self.picked_file = null;
        self.images.deinit(self.a);
        if (self.picked) |*p| p.deinit();
        self.picked = null;
        for (&self.tool_on) |*st| st.deinit();
        self.lock_on.deinit();
        self.grid_store.deinit();
        self.panel_shown.deinit();
        for (&self.stroke_on) |*st| st.deinit();
        for (&self.fill_on) |*st| st.deinit();
        for (&self.width_on) |*st| st.deinit();
        for (&self.style_on) |*st| st.deinit();
        for (&self.edge_on) |*st| st.deinit();
        for (&self.font_on) |*st| st.deinit();
        self.zoom_label.deinit();
        self.grid_label.deinit();
        self.info_shown.deinit();
        self.info_label.deinit();
        self.tip_shown.deinit();
        self.board_label.deinit();
        self.drawer_images.deinit();
        self.drawer_boards.deinit();
        self.side_on.deinit();
        self.side_w.deinit();
        self.tip_label.deinit();
        self.props_shown.deinit();
        self.font_shown.deinit();
        self.group_label.deinit();
        for (&self.prop_store) |*st| st.deinit();
        if (self.prop_before) |*b| b.deinit(self.a);
        self.prop_before = null;
        self.inited = false;
    }

    pub fn ready(self: *BoardState) bool {
        return self.inited and self.ts != null;
    }

    pub fn boardName(self: *const BoardState) []const u8 {
        if (self.board_len == 0) return "Pizarra 1";
        return self.board_bufs[self.board_flip][0..self.board_len];
    }

    fn setBoardName(self: *BoardState, name: []const u8) void {
        // Written into the other buffer: the label store compares contents,
        // so it must not see its own text change under it.
        const next = self.board_flip +% 1;
        const n = @min(name.len, self.board_bufs[next].len);
        @memcpy(self.board_bufs[next][0..n], name[0..n]);
        self.board_flip = next;
        self.board_len = n;
        self.board_label.set(self.boardName());
    }

    /// Picks the board to open at start: the one used last, else the newest.
    pub fn loadFirst(self: *BoardState) void {
        if (file_mod.lastBoard(self.a)) |name| {
            defer self.a.free(name);
            self.setBoardName(name);
        } else if (file_mod.listBoards(self.a)) |list| {
            defer file_mod.freeList(self.a, list);
            if (list.len > 0) self.setBoardName(list[0]) else self.setBoardName("Pizarra 1");
        } else |_| self.setBoardName("Pizarra 1");
        self.loaded = false;
        _ = file_mod.load(self) catch false;
        self.loaded = true;
        self.dirty = false;
        self.sync();
        self.dirty = false;
    }

    /// Saves the board in use, then shows `name` (empty for a new one).
    pub fn openBoard(self: *BoardState, name: ?[]const u8) void {
        self.finishEdit();
        self.cancelDrag();
        if (self.dirty) file_mod.save(self) catch {};
        self.dirty = false;
        var buf: [80]u8 = undefined;
        const target = name orelse file_mod.freshName(self.a, &buf);
        if (std.mem.eql(u8, target, self.boardName()) and name != null) return;
        self.scene.deinit(self.a);
        self.scene = .{};
        self.history.deinit(self.a);
        self.history = .{};
        self.zoom = 1;
        self.scroll_x = -@round(self.view_w / 2 / self.grid) * self.grid;
        self.scroll_y = -@round(self.view_h / 3 / self.grid) * self.grid;
        self.setBoardName(target);
        self.loaded = false;
        const found = file_mod.load(self) catch false;
        self.loaded = true;
        file_mod.rememberBoard(self.a, self.boardName());
        self.sync();
        // A new board gets its file right away, so it shows in the list.
        self.dirty = !found;
        self.refreshBoards();
    }

    pub fn refreshBoards(self: *BoardState) void {
        if (self.boards) |l| file_mod.freeList(self.a, l);
        self.boards = file_mod.listBoards(self.a) catch null;
    }

    /// Loads every image in the board's image folder, so the drawer shows
    /// what was imported on other boards too.
    pub fn scanLibrary(self: *BoardState) void {
        if (self.library_scanned) return;
        self.library_scanned = true;
        const dir_path = file_mod.folder(self.a) catch return;
        defer self.a.free(dir_path);
        const img_path = std.fmt.allocPrint(self.a, "{s}\\" ++ paths.images_name, .{dir_path}) catch return;
        defer self.a.free(img_path);
        var dir = std.fs.openDirAbsolute(img_path, .{ .iterate = true }) catch return;
        defer dir.close();
        var it = dir.iterate();
        var count: usize = 0;
        while (it.next() catch null) |e| {
            if (e.kind != .file or std.mem.endsWith(u8, e.name, ".tmp")) continue;
            _ = self.imageForFile(e.name);
            count += 1;
            if (count >= 200) break;
        }
    }

    pub fn toggleDrawer(self: *BoardState, d: Drawer) void {
        self.drawer = if (self.drawer == d) .none else d;
        self.drawer_scroll = 0;
        if (self.drawer == .images) self.scanLibrary();
        if (self.drawer == .boards) self.refreshBoards();
        self.drawer_images.set(self.drawer == .images);
        self.drawer_boards.set(self.drawer == .boards);
        if (self.drawer != .none) self.side_tab = self.drawer;
        self.side_on.set(self.drawer != .none);
        if (self.drawer != .boards) self.renaming = false;
    }

    /// Top bar button: opens the side panel on its last tab, or closes it.
    pub fn toggleSide(self: *BoardState) void {
        self.toggleDrawer(if (self.drawer == .none) self.side_tab else self.drawer);
    }

    /// Switches the open side panel to `d` (a click on its tab).
    pub fn showTab(self: *BoardState, d: Drawer) void {
        if (self.drawer == d) return;
        self.toggleDrawer(d);
    }

    pub fn renameText(self: *const BoardState) []const u8 {
        return self.rename_buf[0..self.rename_len];
    }

    pub fn renamingName(self: *const BoardState) []const u8 {
        return self.rename_from[0..self.rename_from_len];
    }

    /// Starts editing a page name in the side panel.
    pub fn startRename(self: *BoardState, name: []const u8) void {
        self.blink_ns = motor.win32.clockNow();
        const n = @min(name.len, self.rename_buf.len);
        @memcpy(self.rename_buf[0..n], name[0..n]);
        @memcpy(self.rename_from[0..n], name[0..n]);
        self.rename_len = n;
        self.rename_from_len = n;
        self.renaming = true;
    }

    pub fn renameType(self: *BoardState, bytes: []const u8) void {
        self.blink_ns = motor.win32.clockNow();
        if (self.rename_len + bytes.len > 60) return;
        @memcpy(self.rename_buf[self.rename_len..][0..bytes.len], bytes);
        self.rename_len += bytes.len;
    }

    pub fn renameBack(self: *BoardState) void {
        self.blink_ns = motor.win32.clockNow();
        var n = self.rename_len;
        if (n == 0) return;
        n -= 1;
        while (n > 0 and (self.rename_buf[n] & 0xC0) == 0x80) n -= 1;
        self.rename_len = n;
    }

    /// Ends the rename; with `commit` the board file takes the new name.
    pub fn finishRename(self: *BoardState, keep: bool) void {
        if (!self.renaming) return;
        self.renaming = false;
        if (!keep) return;
        const new = std.mem.trim(u8, self.renameText(), " ");
        const old = self.renamingName();
        if (new.len == 0 or std.mem.eql(u8, new, old)) return;
        const current = std.mem.eql(u8, old, self.boardName());
        if (current and self.dirty) {
            file_mod.save(self) catch {};
            self.dirty = false;
        }
        file_mod.renameBoard(self.a, old, new) catch |err| {
            self.toast(switch (err) {
                error.NameTaken => "Ya hay una página con ese nombre",
                error.BadName => "Ese nombre no sirve: quita \\ / : * ? \" < > |",
                else => "No pude cambiar el nombre",
            });
            return;
        };
        if (current) {
            var tmp: [80]u8 = undefined;
            const n = @min(new.len, tmp.len);
            @memcpy(tmp[0..n], new[0..n]);
            self.setBoardName(tmp[0..n]);
            file_mod.rememberBoard(self.a, self.boardName());
        }
        self.refreshBoards();
    }

    /// A short note shown at the bottom of the board for a few seconds.
    pub fn toast(self: *BoardState, msg: []const u8) void {
        const n = @min(msg.len, self.toast_buf.len);
        @memcpy(self.toast_buf[0..n], msg[0..n]);
        self.toast_len = n;
        self.toast_at = motor.win32.clockNow();
    }

    pub fn toastText(self: *const BoardState) ?[]const u8 {
        if (self.toast_len == 0) return null;
        if (motor.win32.clockNow() - self.toast_at > 4 * std.time.ns_per_s) return null;
        return self.toast_buf[0..self.toast_len];
    }

    pub fn touch(self: *BoardState) void {
        self.blink_ns = motor.win32.clockNow();
    }

    // ---- coordinates -------------------------------------------------

    pub fn toWorld(self: *const BoardState, lx: f32, ly: f32) Vec {
        return .{ self.scroll_x + lx / self.zoom, self.scroll_y + ly / self.zoom };
    }

    pub fn snapOn(self: *const BoardState) bool {
        return self.grid_on;
    }

    pub fn snapV(self: *const BoardState, v: f32) f32 {
        return if (self.grid_on) model.snap(v, self.grid) else v;
    }

    pub fn snapP(self: *const BoardState, p: Vec) Vec {
        return .{ self.snapV(p[0]), self.snapV(p[1]) };
    }

    pub fn zoomAt(self: *BoardState, lx: f32, ly: f32, nz_in: f32) void {
        const nz = std.math.clamp(nz_in, min_zoom, max_zoom);
        const wp = self.toWorld(lx, ly);
        self.zoom = nz;
        self.scroll_x = wp[0] - lx / nz;
        self.scroll_y = wp[1] - ly / nz;
        self.sync();
    }

    pub fn zoomStep(self: *BoardState, in: bool) void {
        const steps = [_]f32{ 0.1, 0.25, 0.5, 0.75, 1, 1.25, 1.5, 2, 3, 4, 6, 8, 10 };
        var nz = self.zoom;
        if (in) {
            for (steps) |st| if (st > self.zoom + 0.001) {
                nz = st;
                break;
            };
        } else {
            var i = steps.len;
            while (i > 0) {
                i -= 1;
                if (steps[i] < self.zoom - 0.001) {
                    nz = steps[i];
                    break;
                }
            }
        }
        self.zoomAt(self.view_w / 2, self.view_h / 2, nz);
    }

    pub fn zoomReset(self: *BoardState) void {
        self.zoomAt(self.view_w / 2, self.view_h / 2, 1);
    }

    /// Fits every item in view (Shift+1).
    pub fn zoomFit(self: *BoardState) void {
        var bb: ?Box = null;
        for (self.scene.items.items) |*it| {
            const b = it.box();
            bb = if (bb) |o| o.join(b) else b;
        }
        const b = bb orelse return;
        if (self.view_w <= 0 or self.view_h <= 0) return;
        const pad: f32 = 60;
        const zx = (self.view_w - pad * 2) / @max(b.w(), 1);
        const zy = (self.view_h - pad * 2) / @max(b.h(), 1);
        self.zoom = std.math.clamp(@min(zx, zy), min_zoom, 2);
        self.scroll_x = (b.x0 + b.x1) / 2 - self.view_w / 2 / self.zoom;
        self.scroll_y = (b.y0 + b.y1) / 2 - self.view_h / 2 / self.zoom;
        self.sync();
    }

    pub fn viewCenter(self: *const BoardState) Vec {
        // The side panel covers the left part of the view: centre on the rest.
        const left = @constCast(&self.side_w).get();
        return self.toWorld((left + self.view_w) / 2, self.view_h / 2);
    }

    // ---- history -----------------------------------------------------

    pub fn snapshot(self: *BoardState) ?model.Scene {
        return self.scene.clone(self.a) catch null;
    }

    pub fn commit(self: *BoardState, before: ?model.Scene) void {
        self.dirty = true;
        const b = before orelse return;
        self.history.push(self.a, b);
    }

    /// Runs a change as one undo step.
    pub fn changed(self: *BoardState) ?model.Scene {
        return self.snapshot();
    }

    pub fn undo(self: *BoardState, back: bool) void {
        self.endPropEdit();
        self.finishEdit();
        self.cancelDrag();
        _ = self.history.step(self.a, &self.scene, back);
        self.sync();
    }

    fn dropOrig(self: *BoardState) void {
        if (self.orig) |*o| o.deinit(self.a);
        self.orig = null;
    }

    pub fn cancelDrag(self: *BoardState) void {
        self.dropOrig();
        if (self.before) |*b| b.deinit(self.a);
        self.before = null;
        self.band = null;
        self.guide_x = null;
        self.guide_y = null;
        self.drag = .none;
        for (self.scene.items.items) |*it| it.erasing = false;
    }

    pub fn setOrig(self: *BoardState, it: *const Item) void {
        self.dropOrig();
        self.orig = it.clone(self.a) catch null;
    }

    // ---- tools -------------------------------------------------------

    pub fn setTool(self: *BoardState, t: Tool) void {
        self.finishEdit();
        if (t == .image) {
            self.image_at = self.viewCenter();
            @import("image.zig").start(self);
            self.tool = .select;
            self.sync();
            return;
        }
        // A shape appears at once in the middle of the view, selected and
        // ready to edit. With the lock on the tool stays armed for drawing
        // by dragging instead.
        if (!self.locked) switch (t) {
            .rect, .diamond, .ellipse, .line, .arrow => return self.createAtCenter(t),
            .text => {
                self.tool = .select;
                self.scene.clearSelection();
                const c = self.viewCenter();
                self.newText(self.snapP(.{ c[0] - 40, c[1] - self.style.font_size / 2 }));
                return;
            },
            else => {},
        };
        self.tool = t;
        if (t != .select) self.scene.clearSelection();
        self.sync();
    }

    fn occupied(self: *const BoardState, x: f32, y: f32) bool {
        for (self.scene.items.items) |*it| {
            const b = it.box();
            if (@abs(b.x0 - x) < 2 and @abs(b.y0 - y) < 2) return true;
        }
        return false;
    }

    /// Adds a shape of a sensible size in the middle of the view, selected,
    /// and goes back to the select tool.
    pub fn createAtCenter(self: *BoardState, t: Tool) void {
        const kind: model.Kind = switch (t) {
            .rect => .rect,
            .diamond => .diamond,
            .ellipse => .ellipse,
            .line => .line,
            else => .arrow,
        };
        var sw: f32 = switch (kind) {
            .ellipse => 140,
            else => 160,
        };
        var sh: f32 = switch (kind) {
            .rect, .diamond => 120,
            .ellipse => 140,
            else => 0,
        };
        if (self.grid_on) {
            sw = @max(1, @round(sw / self.grid)) * self.grid;
            if (sh > 0) sh = @max(1, @round(sh / self.grid)) * self.grid;
        }
        const c = self.viewCenter();
        var x = self.snapV(c[0] - sw / 2);
        var y = self.snapV(c[1] - sh / 2);
        const step: f32 = if (self.grid_on) self.grid else 20;
        var tries: u32 = 0;
        while (tries < 30 and self.occupied(x, y)) : (tries += 1) {
            x += step;
            y += step;
        }
        const before = self.snapshot();
        self.scene.clearSelection();
        var item = Item{ .kind = kind, .x = x, .y = y, .w = sw, .h = sh, .style = self.style, .selected = true };
        if (item.isPath()) {
            item.w = 0;
            item.h = 0;
            item.style.fill = 0;
            item.style.arrow_end = kind == .arrow;
            item.points.append(self.a, .{ 0, 0 }) catch {};
            item.points.append(self.a, .{ sw, 0 }) catch {};
        }
        _ = self.scene.add(self.a, item) catch {
            item.deinit(self.a);
        };
        self.commit(before);
        self.tool = .select;
        self.sync();
    }

    pub fn afterDraw(self: *BoardState) void {
        if (!self.locked) self.tool = .select;
    }

    pub fn toggleLock(self: *BoardState) void {
        self.locked = !self.locked;
        self.sync();
    }

    pub fn toggleGrid(self: *BoardState) void {
        self.grid_on = !self.grid_on;
        self.sync();
    }

    pub fn gridStep(self: *BoardState, bigger: bool) void {
        var i: usize = 0;
        while (i < grid_sizes.len and grid_sizes[i] < self.grid) : (i += 1) {}
        if (bigger) {
            if (i + 1 < grid_sizes.len) i += 1;
        } else if (i > 0) i -= 1;
        self.grid = grid_sizes[@min(i, grid_sizes.len - 1)];
        self.grid_on = true;
        self.sync();
    }

    // ---- style -------------------------------------------------------

    /// The style the properties panel shows: the first selected item's, or
    /// the one new items get.
    pub fn shownStyle(self: *BoardState) model.Style {
        if (self.scene.firstSelected()) |it| return it.style;
        return self.style;
    }

    pub fn pick(self: *BoardState, what: What, idx: u8) void {
        if (what == .tool) return self.setTool(@enumFromInt(idx));
        const sel = self.scene.selectedCount() > 0;
        const before = if (sel) self.snapshot() else null;
        applyPick(&self.style, what, idx);
        for (self.scene.items.items) |*it| {
            if (!it.selected) continue;
            applyPick(&it.style, what, idx);
            if (it.kind == .text) self.measureText(it);
        }
        self.commit(before);
        self.sync();
    }

    fn applyPick(st: *model.Style, what: What, idx: u8) void {
        switch (what) {
            .tool => {},
            .stroke => st.stroke = stroke_colors[idx],
            .fill => st.fill = fill_colors[idx],
            .width => st.width = widths[idx],
            .stroke_style => st.stroke_style = @enumFromInt(idx),
            .edge => {
                st.round = idx == 1;
                st.radius = -1;
            },
            .font => st.font_size = font_sizes[idx],
        }
    }

    // ---- edits -------------------------------------------------------

    pub fn deleteSelected(self: *BoardState) void {
        if (self.scene.selectedCount() == 0) return;
        const before = self.snapshot();
        _ = self.scene.removeWhere(self.a, "selected");
        self.commit(before);
        self.sync();
    }

    pub fn duplicate(self: *BoardState) void {
        if (self.scene.selectedCount() == 0) return;
        const before = self.snapshot();
        const step: f32 = if (self.grid_on) self.grid else 10;
        self.cloneSelection(step);
        self.commit(before);
        self.sync();
    }

    /// Copies the selected items `offset` away and selects the copies.
    /// Copies of a group form a new group of their own.
    pub fn cloneSelection(self: *BoardState, offset: f32) void {
        const n = self.scene.items.items.len;
        var remap: [16][2]u32 = undefined;
        var remap_n: usize = 0;
        var next_group = self.scene.newGroupId();
        var i: usize = 0;
        while (i < n) : (i += 1) {
            if (!self.scene.items.items[i].selected) continue;
            var c = self.scene.items.items[i].clone(self.a) catch continue;
            c.x += offset;
            c.y += offset;
            if (c.group != 0) {
                var found: ?u32 = null;
                for (remap[0..remap_n]) |m| {
                    if (m[0] == c.group) found = m[1];
                }
                if (found == null and remap_n < remap.len) {
                    remap[remap_n] = .{ c.group, next_group };
                    remap_n += 1;
                    found = next_group;
                    next_group += 1;
                }
                c.group = found orelse 0;
            }
            self.scene.items.items[i].selected = false;
            _ = self.scene.add(self.a, c) catch {
                c.deinit(self.a);
                continue;
            };
        }
    }

    pub fn groupSelection(self: *BoardState) void {
        if (self.scene.selectedCount() < 2) return self.toast("Selecciona dos o más elementos para agruparlos.");
        const before = self.snapshot();
        const g = self.scene.newGroupId();
        for (self.scene.items.items) |*it| {
            if (it.selected) it.group = g;
        }
        self.commit(before);
        self.sync();
    }

    pub fn ungroupSelection(self: *BoardState) void {
        var any = false;
        for (self.scene.items.items) |it| {
            if (it.selected and it.group != 0) any = true;
        }
        if (!any) return;
        const before = self.snapshot();
        for (self.scene.items.items) |*it| {
            if (it.selected) it.group = 0;
        }
        self.commit(before);
        self.sync();
    }

    // ---- properties panel --------------------------------------------

    fn setProp(self: *BoardState, prop: Prop, text: []const u8) void {
        self.prop_flip[@intFromEnum(prop)] = !self.prop_flip[@intFromEnum(prop)];
        const buf = &self.prop_buf[@intFromEnum(prop)][@intFromBool(self.prop_flip[@intFromEnum(prop)])];
        const n = @min(text.len, buf.len);
        @memcpy(buf[0..n], text[0..n]);
        self.prop_store[@intFromEnum(prop)].set(buf[0..n]);
    }

    fn setPropNum(self: *BoardState, prop: Prop, v: f32) void {
        var tmp: [24]u8 = undefined;
        const r = @round(v * 10) / 10;
        const txt = if (r == @round(r))
            std.fmt.bufPrint(&tmp, "{d}", .{@as(i64, @intFromFloat(std.math.clamp(r, -1e9, 1e9)))}) catch ""
        else
            std.fmt.bufPrint(&tmp, "{d:.1}", .{r}) catch "";
        self.setProp(prop, txt);
    }

    fn syncProps(self: *BoardState) void {
        const n = self.scene.selectedCount();
        self.props_shown.set(n > 0 and self.edit_id == null);
        if (n == 0) return;
        const b = self.scene.selectionBox() orelse return;
        const first = self.scene.firstSelected().?;
        if (n == 1) {
            const fb = first.box();
            self.setPropNum(.x, fb.x0);
            self.setPropNum(.y, fb.y0);
            self.setPropNum(.w, fb.w());
            self.setPropNum(.h, fb.h());
        } else {
            self.setPropNum(.x, b.x0);
            self.setPropNum(.y, b.y0);
            self.setPropNum(.w, b.w());
            self.setPropNum(.h, b.h());
        }
        if (n == 1 and first.canRotate()) self.setPropNum(.rot, std.math.radiansToDegrees(first.rot)) else self.setProp(.rot, "–");
        if (first.kind == .rect) self.setPropNum(.radius, first.cornerRadius()) else self.setProp(.radius, "–");
        self.setPropNum(.opacity, first.style.opacity * 100);
    }

    fn parseNum(text: []const u8) ?f32 {
        var buf: [32]u8 = undefined;
        var n: usize = 0;
        for (text) |c| {
            if (n >= buf.len) break;
            switch (c) {
                '0'...'9', '.', '-' => {
                    buf[n] = c;
                    n += 1;
                },
                ',' => {
                    buf[n] = '.';
                    n += 1;
                },
                else => {},
            }
        }
        if (n == 0) return null;
        const v = std.fmt.parseFloat(f32, buf[0..n]) catch return null;
        if (!std.math.isFinite(v)) return null;
        return v;
    }

    /// A number typed in the properties panel. Every keystroke shows at once;
    /// the whole typing counts as one undo step.
    pub fn typedProp(self: *BoardState, prop: Prop, text: []const u8) void {
        const v = parseNum(text) orelse return;
        const n = self.scene.selectedCount();
        if (n == 0) return;
        if (self.prop_before == null) self.prop_before = self.snapshot();
        const sb = self.scene.selectionBox() orelse return;
        switch (prop) {
            .x => self.scene.moveSelected(v - (if (n == 1) self.scene.firstSelected().?.box().x0 else sb.x0), 0),
            .y => self.scene.moveSelected(0, v - (if (n == 1) self.scene.firstSelected().?.box().y0 else sb.y0)),
            .w, .h => {
                if (v < 1) return;
                for (self.scene.items.items) |*it| {
                    if (!it.selected) continue;
                    const ob = it.box();
                    const nw = if (prop == .w) (if (n == 1) v else ob.w() * v / @max(sb.w(), 1)) else ob.w();
                    const nh = if (prop == .h) (if (n == 1) v else ob.h() * v / @max(sb.h(), 1)) else ob.h();
                    if (n > 1) {
                        // Scale the group from its top-left corner.
                        const kx = if (prop == .w) v / @max(sb.w(), 1) else 1;
                        const ky = if (prop == .h) v / @max(sb.h(), 1) else 1;
                        scaleItem(it, ob, .{ .x0 = sb.x0 + (ob.x0 - sb.x0) * kx, .y0 = sb.y0 + (ob.y0 - sb.y0) * ky, .x1 = sb.x0 + (ob.x0 - sb.x0) * kx + nw, .y1 = sb.y0 + (ob.y0 - sb.y0) * ky + nh });
                    } else {
                        scaleItem(it, ob, .{ .x0 = ob.x0, .y0 = ob.y0, .x1 = ob.x0 + nw, .y1 = ob.y0 + nh });
                    }
                    if (it.kind == .text) self.measureText(it);
                }
            },
            .rot => {
                for (self.scene.items.items) |*it| {
                    if (it.selected and it.canRotate()) it.rot = std.math.degreesToRadians(@mod(v, 360));
                }
            },
            .radius => {
                for (self.scene.items.items) |*it| {
                    if (it.selected and it.kind == .rect) it.style.radius = @max(v, 0);
                }
            },
            .opacity => {
                const o = std.math.clamp(v, 0, 100) / 100;
                for (self.scene.items.items) |*it| {
                    if (it.selected) it.style.opacity = o;
                }
            },
        }
        self.dirty = true;
        self.syncInfo();
    }

    /// Closes a typed property change as one undo step.
    pub fn endPropEdit(self: *BoardState) void {
        const before = self.prop_before orelse return;
        self.prop_before = null;
        self.commit(before);
        self.sync();
    }

    // ---- selection ---------------------------------------------------

    /// Turns a click into a pick: a grouped item brings its whole group.
    pub fn pickItem(self: *BoardState, it: *Item, add: bool) void {
        if (add) {
            self.scene.setSelected(it, !it.selected);
        } else if (!it.selected) {
            self.scene.clearSelection();
            self.scene.setSelected(it, true);
        }
    }

    pub fn copy(self: *BoardState, cut: bool) void {
        if (self.scene.selectedCount() == 0) return;
        for (self.clipboard.items) |*it| it.deinit(self.a);
        self.clipboard.clearRetainingCapacity();
        for (self.scene.items.items) |*it| {
            if (!it.selected) continue;
            const c = it.clone(self.a) catch continue;
            self.clipboard.append(self.a, c) catch {
                var cc = c;
                cc.deinit(self.a);
            };
        }
        if (cut) self.deleteSelected();
    }

    pub fn paste(self: *BoardState) void {
        if (self.clipboard.items.len == 0) return;
        var bb: ?Box = null;
        for (self.clipboard.items) |*it| {
            const b = it.box();
            bb = if (bb) |o| o.join(b) else b;
        }
        const b = bb.?;
        const at = self.snapP(self.toWorld(self.mouse[0], self.mouse[1]));
        const dx = at[0] - b.x0;
        const dy = at[1] - b.y0;
        const before = self.snapshot();
        self.scene.clearSelection();
        for (self.clipboard.items) |*it| {
            var c = it.clone(self.a) catch continue;
            c.x += dx;
            c.y += dy;
            c.selected = true;
            _ = self.scene.add(self.a, c) catch {
                c.deinit(self.a);
                continue;
            };
        }
        self.tool = .select;
        self.commit(before);
        self.sync();
    }

    pub fn restack(self: *BoardState, front: bool) void {
        if (self.scene.selectedCount() == 0) return;
        const before = self.snapshot();
        self.scene.restack(self.a, front) catch {};
        self.commit(before);
        self.sync();
    }

    pub fn nudge(self: *BoardState, dx: f32, dy: f32) void {
        if (self.scene.selectedCount() == 0) return;
        const before = self.snapshot();
        self.scene.moveSelected(dx, dy);
        self.commit(before);
        self.sync();
    }

    pub fn selectAll(self: *BoardState) void {
        self.finishEdit();
        self.tool = .select;
        self.scene.selectAll();
        self.sync();
    }

    // ---- text --------------------------------------------------------

    pub fn editing(self: *BoardState) ?*Item {
        const id = self.edit_id orelse return null;
        return self.scene.byId(id);
    }

    pub fn startEdit(self: *BoardState, it: *Item, before: ?model.Scene) void {
        self.finishEdit();
        self.edit_before = before orelse self.snapshot();
        self.edit_id = it.id;
        self.scene.clearSelection();
        it.selected = true;
        self.touch();
        self.sync();
    }

    pub fn newText(self: *BoardState, at: Vec) void {
        const before = self.snapshot();
        var item = Item{ .kind = .text, .x = at[0], .y = at[1], .style = self.style };
        item.style.fill = 0;
        const it = self.scene.add(self.a, item) catch {
            if (before) |b| {
                var bb = b;
                bb.deinit(self.a);
            }
            return;
        };
        self.measureText(it);
        self.startEdit(it, before);
    }

    pub fn finishEdit(self: *BoardState) void {
        const id = self.edit_id orelse return;
        self.edit_id = null;
        const before = self.edit_before;
        self.edit_before = null;
        if (self.scene.byId(id)) |it| {
            if (it.kind == .text and it.text.items.len == 0) self.scene.removeId(self.a, id);
        }
        if (before) |b| {
            if (sameScene(&b, &self.scene)) {
                var bb = b;
                bb.deinit(self.a);
            } else self.commit(b);
        }
        self.sync();
    }

    fn sameScene(a: *const model.Scene, b: *const model.Scene) bool {
        if (a.items.items.len != b.items.items.len) return false;
        for (a.items.items, b.items.items) |x, y| {
            if (x.id != y.id or x.kind != y.kind) return false;
            if (x.x != y.x or x.y != y.y or x.w != y.w or x.h != y.h) return false;
            if (!std.mem.eql(u8, x.text.items, y.text.items)) return false;
        }
        return true;
    }

    pub fn typeText(self: *BoardState, bytes: []const u8) void {
        const it = self.editing() orelse return;
        it.text.appendSlice(self.a, bytes) catch return;
        self.measureText(it);
        self.touch();
    }

    pub fn backspace(self: *BoardState) void {
        const it = self.editing() orelse return;
        const t = it.text.items;
        if (t.len == 0) return;
        var i = t.len - 1;
        while (i > 0 and (t[i] & 0xC0) == 0x80) i -= 1;
        it.text.shrinkRetainingCapacity(i);
        self.measureText(it);
        self.touch();
    }

    pub fn measureText(self: *BoardState, it: *Item) void {
        if (it.kind != .text) return;
        const ts = self.ts orelse return;
        const prev = ts.useWeight(400);
        defer ts.restoreFace(prev);
        const size = it.style.font_size;
        var widest: f32 = 0;
        var lines: f32 = 0;
        var rest: []const u8 = it.text.items;
        while (true) {
            const nl = std.mem.indexOfScalar(u8, rest, '\n');
            const line = if (nl) |n| rest[0..n] else rest;
            widest = @max(widest, ts.width(line, size));
            lines += 1;
            if (nl) |n| rest = rest[n + 1 ..] else break;
        }
        it.w = @max(widest, size * 0.5);
        it.h = lines * ts.lineHeight(size);
    }

    // ---- images ------------------------------------------------------

    pub fn image(self: *BoardState, idx: u16) ?*BoardImage {
        if (idx == 0 or idx > self.images.items.len) return null;
        return self.images.items[idx - 1];
    }

    /// Adds a decoded image to the board's image list and returns its
    /// 1-based index (0 on failure). Takes ownership of bmp.bgra and file.
    fn keepImage(self: *BoardState, bmp: motor.media.DecodedBitmap, file: []u8) u16 {
        const im = self.a.create(BoardImage) catch {
            self.a.free(bmp.bgra);
            self.a.free(file);
            return 0;
        };
        im.* = .{ .img = .{ .id = ui.newImageId(), .w = bmp.w, .h = bmp.h, .bgra = bmp.bgra }, .bgra = bmp.bgra, .file = file };
        self.images.append(self.a, im) catch {
            self.a.free(bmp.bgra);
            self.a.free(file);
            self.a.destroy(im);
            return 0;
        };
        return @intCast(self.images.items.len);
    }

    /// Image index for a saved file name, loading it from the board's image
    /// folder the first time. A missing file keeps a grey stand-in so the
    /// name survives the next save.
    pub fn imageForFile(self: *BoardState, name: []const u8) u16 {
        for (self.images.items, 0..) |im, i| {
            if (std.mem.eql(u8, im.file, name)) return @intCast(i + 1);
        }
        const owned = self.a.dupe(u8, name) catch return 0;
        if (file_mod.imagePath(self.a, name)) |path| {
            defer self.a.free(path);
            if (ui.prepareImageFit(self.a, path, 1400)) |prepared_const| {
                var prepared = prepared_const;
                if (prepared.content.bitmap) |bmp| {
                    prepared.content.bitmap = null;
                    prepared.deinit();
                    return self.keepImage(bmp, owned);
                }
                prepared.deinit();
            } else |_| {}
        } else |_| {}
        const grey = self.a.alloc(u8, 4) catch {
            self.a.free(owned);
            return 0;
        };
        @memset(grey, 0xC8);
        return self.keepImage(.{ .w = 1, .h = 1, .bgra = grey }, owned);
    }

    pub fn addImage(self: *BoardState, bmp: motor.media.DecodedBitmap, file: []u8) void {
        const index = self.keepImage(bmp, file);
        if (index == 0) return;
        self.placeImage(index);
    }

    /// Puts another copy of an image already on the list in the middle of the view.
    pub fn placeImage(self: *BoardState, index: u16) void {
        const im = self.image(index) orelse return;
        const bw: f32 = @floatFromInt(@max(im.img.w, 1));
        const bh: f32 = @floatFromInt(@max(im.img.h, 1));
        const fit = @min(1.0, @min(240 / bw, 240 / bh));
        var iw = @round(bw * fit);
        var ih = @round(bh * fit);
        if (self.grid_on) {
            iw = @max(1, @round(iw / self.grid)) * self.grid;
            ih = @max(1, @round(ih / self.grid)) * self.grid;
        }
        const before = self.snapshot();
        self.scene.clearSelection();
        const item = Item{
            .kind = .image,
            .x = self.snapV(self.image_at[0] - iw / 2),
            .y = self.snapV(self.image_at[1] - ih / 2),
            .w = iw,
            .h = ih,
            .image = index,
            .selected = true,
        };
        const added = self.scene.add(self.a, item) catch null;
        if (added) |it| self.anim.landed(it.id);
        self.commit(before);
        self.tool = .select;
        self.sync();
    }

    // ---- toolbar stores ----------------------------------------------

    pub fn sync(self: *BoardState) void {
        if (!self.inited) return;
        if (self.loaded) self.dirty = true;
        for (&self.tool_on, 0..) |*st, i| st.set(@intFromEnum(self.tool) == i);
        self.lock_on.set(self.locked);
        self.grid_store.set(self.grid_on);
        const drawing = switch (self.tool) {
            .rect, .diamond, .ellipse, .arrow, .line, .draw, .text => true,
            else => false,
        };
        self.panel_shown.set(drawing or self.scene.selectedCount() > 0);
        var has_text = self.tool == .text;
        var grouped = false;
        for (self.scene.items.items) |it| {
            if (!it.selected) continue;
            if (it.kind == .text) has_text = true;
            if (it.group != 0) grouped = true;
        }
        self.font_shown.set(has_text);
        self.group_label.set(if (grouped) "Desagrupar" else "Agrupar");
        self.syncProps();
        self.noteSelection();
        const st = self.shownStyle();
        for (&self.stroke_on, 0..) |*s, i| s.set(stroke_colors[i] == st.stroke);
        for (&self.fill_on, 0..) |*s, i| s.set(fill_colors[i] == st.fill);
        for (&self.width_on, 0..) |*s, i| s.set(widths[i] == st.width);
        for (&self.style_on, 0..) |*s, i| s.set(@intFromEnum(st.stroke_style) == i);
        self.edge_on[0].set(!st.round);
        self.edge_on[1].set(st.round);
        for (&self.font_on, 0..) |*s, i| s.set(font_sizes[i] == st.font_size);
        const pct: usize = @intFromFloat(std.math.clamp(@round(self.zoom * 100), 0, 1000));
        self.zoom_label.set(zoom_names[pct]);
        const g: usize = @intFromFloat(std.math.clamp(self.grid, 0, 64));
        self.grid_label.set(grid_names[g]);
        self.syncInfo();
    }

    /// Remembers when the set of selected items changed, so the handles can
    /// grow in smoothly.
    fn noteSelection(self: *BoardState) void {
        var h = std.hash.Wyhash.init(0);
        for (self.scene.items.items) |it| {
            if (it.selected) h.update(std.mem.asBytes(&it.id));
        }
        const sig = h.final();
        if (sig != self.sel_sig) {
            self.sel_sig = sig;
            self.sel_ns = motor.win32.clockNow();
        }
    }

    pub fn cell(self: *const BoardState, v: f32) i32 {
        return @intFromFloat(std.math.clamp(@floor(v / self.grid), -1e6, 1e6));
    }

    /// Live refresh during a drag: the info line and the property fields.
    pub fn syncLive(self: *BoardState) void {
        self.syncInfo();
        self.syncProps();
    }

    /// The line under the board that names the selection and its centre cell.
    pub fn syncInfo(self: *BoardState) void {
        const n = self.scene.selectedCount();
        self.info_shown.set(n > 0 and self.edit_id == null);
        if (n == 0) return;
        const b = self.scene.selectionBox() orelse return;
        const cx = self.cell((b.x0 + b.x1) / 2);
        const cy = self.cell((b.y0 + b.y1) / 2);
        self.info_flip = !self.info_flip;
        const buf = &self.info_buf[@intFromBool(self.info_flip)];
        var name: []const u8 = "Varios elementos";
        var label: []const u8 = "";
        if (n == 1) {
            const it = self.scene.firstSelected().?;
            name = kindName(it.kind);
            if (it.kind != .text) label = it.text.items;
        }
        if (label.len > 40) label = label[0..40];
        const text = if (label.len > 0)
            std.fmt.bufPrint(buf, "{s} «{s}» · Centro ({d}, {d})", .{ name, label, cx, cy }) catch ""
        else
            std.fmt.bufPrint(buf, "{s} · Centro ({d}, {d})", .{ name, cx, cy }) catch "";
        self.info_label.set(text);
    }

    pub fn kindName(kind: model.Kind) []const u8 {
        return switch (kind) {
            .rect => "Rectángulo",
            .diamond => "Rombo",
            .ellipse => "Elipse",
            .line => "Línea",
            .arrow => "Flecha",
            .draw => "Trazo",
            .text => "Texto",
            .image => "Imagen",
        };
    }
};

/// Fits an item into a new frame `nb` from its frame `ob`: boxes take it
/// directly, paths stretch their points, text follows its height.
pub fn scaleItem(it: *Item, ob: Box, nb: Box) void {
    const sx = if (ob.w() > 0.001) nb.w() / ob.w() else 1;
    const sy = if (ob.h() > 0.001) nb.h() / ob.h() else 1;
    switch (it.kind) {
        .draw, .line, .arrow => {
            for (it.points.items) |*pt| {
                const a = Vec{ pt[0] + it.x, pt[1] + it.y };
                pt.* = .{ nb.x0 + (a[0] - ob.x0) * sx, nb.y0 + (a[1] - ob.y0) * sy };
            }
            it.x = 0;
            it.y = 0;
        },
        .text => {
            it.style.font_size = std.math.clamp(it.style.font_size * sy, 4, 400);
            it.x = nb.x0;
            it.y = nb.y0;
        },
        else => {
            it.x = nb.x0;
            it.y = nb.y0;
            it.w = @max(nb.w(), 1);
            it.h = @max(nb.h(), 1);
        },
    }
}
