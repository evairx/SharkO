const std = @import("std");
const build_options = @import("build_options");
const layout = @import("../layout.zig");
const gpu = @import("../renderer.zig");
const element = @import("element.zig");
const text = @import("text.zig");
const rt = @import("render_tree.zig");
const win32 = @import("../win32.zig");

const hud_refresh_every_ns: i64 = 250 * std.time.ns_per_ms;
const hud_idle_after_ns: i64 = 1200 * std.time.ns_per_ms;
const ram_refresh_every_ns: i64 = 1000 * std.time.ns_per_ms;

const col_value: u32 = 0xFFFFFF;

/// The app may say where the HUD goes, so it never covers app content.
/// The function returns a free spot in layout pixels; the HUD draws its one
/// row at the spot's left edge, centred on its height. Null (or a null
/// result) keeps the default place at the top left.
pub const AnchorFn = *const fn (ctx: ?*anyopaque) ?layout.Rect;
pub var anchor_fn: ?AnchorFn = null;
pub var anchor_ctx: ?*anyopaque = null;

/// Text for the HUD's last line (the app's version). Empty or null hides it.
pub var version_text: ?[]const u8 = null;

fn currentAnchor() ?layout.Rect {
    const f = anchor_fn orelse return null;
    return f(anchor_ctx);
}

const default_top: f32 = 48;
const default_left: f32 = 8;

pub const Hud = if (!build_options.devtools) struct {
    visible: bool = false,
    pub fn init(_: std.mem.Allocator, _: *text.Typesetter) !Hud {
        return .{};
    }
    pub fn deinit(_: *Hud) void {}
    pub fn toggle(_: *Hud) void {}
    pub fn markActive(_: *Hud, _: i64) void {}
    pub fn countFrame(_: *Hud) void {}
    pub fn needsRedraw(_: *const Hud, _: i64) bool {
        return false;
    }
    pub fn box(_: *const Hud) layout.Rect {
        return .{};
    }
    pub fn collectDirtyClips(_: *Hud, _: *std.ArrayListUnmanaged(layout.Rect), _: std.mem.Allocator, _: *const gpu.Renderer, _: i64) void {}
    pub fn frame(_: *Hud, _: *gpu.Renderer, _: *text.Typesetter, _: f32, _: f32, _: f32, _: i64, _: bool) bool {
        return false;
    }
} else struct {
    a: std.mem.Allocator,
    root: *element.Element,
    fps_el: *element.Element,
    ms_el: *element.Element,
    api_el: *element.Element,
    ram_el: *element.Element,
    ver_el: *element.Element,
    ram_since_ns: i64 = 0,

    frames: i32 = 0,
    since_ns: i64 = 0,
    last_active_ns: i64 = 0,
    started: bool = false,
    visible: bool = false,
    paused: bool = false,
    resumed: bool = false,
    gen: i32 = -1,

    dirty: bool = false,
    lw: f32 = 0,
    lh: f32 = 0,
    prev_visible: bool = false,
    prev_box: layout.Rect = .{},
    anchor_at: ?layout.Rect = null,
    laid_out: bool = false,

    fn makeLine(a: std.mem.Allocator, hex: u32) !*element.Element {
        const t = try element.Element.create(a, .text);
        t.text = "";
        _ = t.colorHex(hex);
        const box_el = try element.Element.create(a, .div);
        _ = box_el.children(&.{t});
        return box_el;
    }

    pub fn init(a: std.mem.Allocator, ts: *text.Typesetter) !Hud {
        const l_fps = try makeLine(a, col_value);
        const l_ms = try makeLine(a, col_value);
        const l_api = try makeLine(a, col_value);
        const l_ram = try makeLine(a, col_value);
        const l_ver = try makeLine(a, col_value);

        const panel = try element.Element.create(a, .div);
        _ = panel.flex().itemsCenter().gap(10).p2(2, 8).rounded(6).bg(0xB4000000).children(&.{ l_fps, l_ms, l_api, l_ram, l_ver });

        const root = try element.Element.create(a, .div);
        _ = root.flex().itemsStart().p4(default_top, 0, 0, default_left).fontSize(12).children(&.{panel});

        rt.resolve(ts, root, rt.default_color, rt.default_font_size);

        return .{
            .a = a,
            .root = root,
            .fps_el = l_fps.kids.items[0],
            .ms_el = l_ms.kids.items[0],
            .api_el = l_api.kids.items[0],
            .ram_el = l_ram.kids.items[0],
            .ver_el = l_ver.kids.items[0],
        };
    }

    pub fn deinit(self: *Hud) void {
        self.root.deinit();
        self.a.destroy(self.root);
    }

    pub fn toggle(self: *Hud) void {
        self.visible = !self.visible;
        self.started = false;
        self.paused = false;
        self.resumed = false;
        self.frames = 0;
        self.last_active_ns = 0;
    }

    pub fn markActive(self: *Hud, now_ns: i64) void {
        self.last_active_ns = now_ns;
        if (self.paused) {
            self.paused = false;
            self.resumed = true;
            self.frames = 0;
            self.since_ns = now_ns;
        }
    }

    pub fn countFrame(self: *Hud) void {
        if (self.visible and self.started and !self.paused) {
            self.frames += 1;
        }
    }

    pub fn needsRedraw(self: *const Hud, now_ns: i64) bool {
        if (!self.visible or self.paused) return false;
        return !self.started or self.last_active_ns == 0 or (now_ns - self.last_active_ns) < hud_idle_after_ns;
    }

    pub fn box(self: *const Hud) layout.Rect {
        return self.root.kids.items[0].node.getRect();
    }

    pub fn collectDirtyClips(self: *Hud, dst: *std.ArrayListUnmanaged(layout.Rect), a: std.mem.Allocator, rr: *const gpu.Renderer, now_ns: i64) void {
        if (!self.visible) {
            if (self.prev_visible) {
                if (self.prev_box.w > 0 and self.prev_box.h > 0) {
                    dst.append(a, rt.expandRect(self.prev_box, 2)) catch {};
                }
                self.prev_visible = false;
            }
            return;
        }
        const toggled_on = !self.prev_visible;
        if (toggled_on) self.prev_visible = true;
        if (self.laid_out and self.followAnchor()) {
            const old = self.prev_box;
            self.relayout(self.lw, self.lh);
            const b = self.box();
            if (old.w > 0 and old.h > 0) dst.append(a, rt.expandRect(old, 2)) catch {};
            if (b.w > 0 and b.h > 0) dst.append(a, rt.expandRect(b, 2)) catch {};
        }
        const entering_pause = !self.paused and self.last_active_ns != 0 and (now_ns - self.last_active_ns) >= hud_idle_after_ns;
        const needs_update = toggled_on or !self.started or self.resumed or self.dirty or entering_pause or
            rr.atlasGeneration() != self.gen or
            (!self.paused and (now_ns - self.since_ns) >= hud_refresh_every_ns);
        if (needs_update) {
            const b = self.box();
            if (b.w > 0 and b.h > 0) {
                dst.append(a, rt.expandRect(b, 2)) catch {};
            } else {
                dst.append(a, .{ .x = 0, .y = 0, .w = 1, .h = 1 }) catch {};
            }
            if (self.prev_box.w > 0 and self.prev_box.h > 0) {
                dst.append(a, rt.expandRect(self.prev_box, 2)) catch {};
            }
        }
    }

    pub fn frame(self: *Hud, rr: *gpu.Renderer, ts: *text.Typesetter, vw: f32, vh: f32, s: f32, now_ns: i64, count_frame: bool) bool {
        if (!self.visible) return false;
        self.prev_visible = true;

        const g = rr.atlasGeneration();
        if (!self.started or g != self.gen) {
            self.gen = g;
            self.setStatic(ts, self.api_el, rr.getInfo().api);
            self.setStatic(ts, self.ver_el, version_text orelse "");
        }

        var just_started = false;
        if (!self.started) {
            self.setStatic(ts, self.fps_el, "… FPS");
            self.setStatic(ts, self.ms_el, "… ms");
            self.frames = 0;
            self.since_ns = now_ns;
            self.started = true;
            self.resumed = false;
            just_started = true;
            if (self.last_active_ns == 0) self.last_active_ns = now_ns;
        }

        if (self.last_active_ns != 0 and (now_ns - self.last_active_ns) >= hud_idle_after_ns) {
            if (!self.paused) {
                self.paused = true;
                self.resumed = false;
                self.frames = 0;
            }
        } else {
            self.paused = false;
            if (self.resumed) {
                self.resumed = false;
            } else if (count_frame and !just_started) {
                self.frames += 1;
            }

            const elapsed = now_ns - self.since_ns;
            if (elapsed >= hud_refresh_every_ns and self.frames > 0) {
                const elapsed_s = @as(f64, @floatFromInt(elapsed)) / 1_000_000_000.0;
                const fps = @as(f64, @floatFromInt(self.frames)) / elapsed_s;
                var buf: [32]u8 = undefined;
                self.setOwned(ts, self.fps_el, std.fmt.bufPrint(&buf, "{d:.0} FPS", .{fps}) catch "0 FPS");
                self.setOwned(ts, self.ms_el, std.fmt.bufPrint(&buf, "{d:.2} ms", .{1000.0 / fps}) catch "0 ms");
                self.frames = 0;
                self.since_ns = now_ns;
            }
        }

        if (just_started or now_ns - self.ram_since_ns >= ram_refresh_every_ns) {
            self.ram_since_ns = now_ns;
            self.updateRam(ts);
        }

        if (self.followAnchor()) self.dirty = true;
        if (self.dirty or !self.laid_out or vw != self.lw or vh != self.lh) {
            self.relayout(vw, vh);
        }
        rt.paint(rr, ts, self.root, s);
        const cur_box = self.box();
        const resized = !element.rectEql(cur_box, self.prev_box);
        self.prev_box = cur_box;
        return resized;
    }

    /// The app's memory as Task Manager's Processes tab shows it (private
    /// working set), in MB with one decimal and a decimal comma.
    fn updateRam(self: *Hud, ts: *text.Typesetter) void {
        const bytes = win32.privateWorkingSetBytes() orelse {
            self.setStatic(ts, self.ram_el, "");
            return;
        };
        const tenths: u64 = (bytes * 10 + 512 * 1024) / (1024 * 1024);
        var buf: [32]u8 = undefined;
        self.setOwned(ts, self.ram_el, std.fmt.bufPrint(&buf, "{d},{d} MB", .{ tenths / 10, tenths % 10 }) catch "");
    }

    /// Picks up a new spot from the app. True when it moved.
    fn followAnchor(self: *Hud) bool {
        const want = currentAnchor();
        const same = if (self.anchor_at) |cur|
            (if (want) |w| element.rectEql(cur, w) else false)
        else
            want == null;
        if (same) return false;
        self.anchor_at = want;
        return true;
    }

    fn relayout(self: *Hud, vw: f32, vh: f32) void {
        const pad: layout.Edges = if (self.anchor_at) |r|
            .{ .top = r.y, .right = 0, .bottom = 0, .left = r.x }
        else
            .{ .top = default_top, .right = 0, .bottom = 0, .left = default_left };
        _ = self.root.setBaseStyle(.{ .padding = pad }) catch {};
        layout.compute(self.root.node, vw, vh);
        rt.syncLayoutRects(self.root, null, self.a);
        if (self.anchor_at) |r| {
            const ph = self.box().h;
            if (ph > 0 and r.h > ph) {
                var centred = pad;
                centred.top = @round(r.y + (r.h - ph) * 0.5);
                _ = self.root.setBaseStyle(.{ .padding = centred }) catch {};
                layout.compute(self.root.node, vw, vh);
                rt.syncLayoutRects(self.root, null, self.a);
            }
        }
        self.dirty = false;
        self.laid_out = true;
        self.lw = vw;
        self.lh = vh;
    }

    fn setStatic(self: *Hud, ts: *text.Typesetter, leaf: *element.Element, txt: []const u8) void {
        if (std.mem.eql(u8, leaf.text, txt)) return;
        if (leaf.text_owned) {
            self.a.free(leaf.text);
            leaf.text_owned = false;
        }
        leaf.text = txt;
        ts.prepare(leaf);
        leaf.invalidatePaint();
        self.dirty = true;
    }

    fn setOwned(self: *Hud, ts: *text.Typesetter, leaf: *element.Element, txt: []const u8) void {
        if (std.mem.eql(u8, leaf.text, txt)) return;
        const duped = self.a.dupe(u8, txt) catch return;
        leaf.replaceTextSlice(duped);
        ts.prepare(leaf);
        leaf.invalidatePaint();
        self.dirty = true;
    }
};
