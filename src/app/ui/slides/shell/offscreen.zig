const std = @import("std");
const motor = @import("motor");
const ui = motor.ui;
const gpu = motor.renderer;
const raster = motor.raster;
const paint = @import("../paint.zig");
const state = @import("../state.zig");
const SlidesState = state.SlidesState;

const max_passes: usize = 16;
const white = gpu.Color{ .r = 1, .g = 1, .b = 1, .a = 1 };

/// Draws slides off screen with the CPU raster, exactly as the editor draws
/// them and without its marks: the PDF export and the agents' screenshot.
/// It has its own fonts atlas and picture cache, so the window's stay as
/// they are.
pub const Canvas = struct {
    a: std.mem.Allocator,
    s: *SlidesState,
    main_ts: *ui.Typesetter,
    ts: ui.Typesetter,
    rr: gpu.Renderer,
    rs: raster.Raster,
    painter: paint.PaintState = .{},
    px: []u32,
    w: i32,
    h: i32,

    pub fn init(self: *Canvas, a: std.mem.Allocator, s: *SlidesState, w: i32, h: i32) !void {
        const main_ts = s.ts orelse return error.NoFonts;
        const px = try a.alloc(u32, @intCast(w * h));
        errdefer a.free(px);
        self.* = .{
            .a = a,
            .s = s,
            .main_ts = main_ts,
            .ts = ui.Typesetter.init(a, main_ts.faces[0] orelse main_ts.font),
            .rr = gpu.Renderer.init(a),
            .rs = raster.Raster.init(a),
            .px = px,
            .w = w,
            .h = h,
        };
        if (main_ts.faces[1]) |f| self.ts.setFace(.bold, f);
        if (main_ts.faces[2]) |f| self.ts.setFace(.black, f);
        self.rs.setTarget(px, w, h, w);
        errdefer {
            self.rs.deinit();
            self.rr.deinit();
            self.ts.deinit();
        }
        try self.painter.init(a);
    }

    pub fn deinit(self: *Canvas) void {
        self.painter.deinit();
        self.rs.deinit();
        self.rr.deinit();
        self.ts.deinit();
        self.a.free(self.px);
    }

    /// Slide `index`, complete: its pixels are in `px` until the next call.
    pub fn draw(self: *Canvas, index: usize) void {
        std.mem.swap(paint.PaintState, &self.painter, &self.s.painter);
        defer {
            std.mem.swap(paint.PaintState, &self.painter, &self.s.painter);
            self.s.ts = self.main_ts;
        }
        var job = Slide{ .canvas = self, .index = index };
        settle(&self.rr, &self.rs, self.w, self.h, &job);
    }

    const Slide = struct {
        canvas: *Canvas,
        index: usize,

        fn record(self: *Slide, rr: *gpu.Renderer) void {
            const c = self.canvas;
            const fw: f32 = @floatFromInt(c.w);
            const fh: f32 = @floatFromInt(c.h);
            c.s.painter.tick(rr);
            paint.thumbnail(rr, &c.ts, c.s, self.index, 0, 0, fw, fh, 1, .{ .x0 = 0, .y0 = 0, .x1 = fw, .y1 = fh });
        }
    };
};

/// Records the picture until nothing asks for another pass (pictures decode
/// a few per pass) and draws the last one. A letter is uploaded only in the
/// pass that first uses it, so every pass gives its uploads to the raster:
/// dropping an early pass whole loses the text.
fn settle(rr: *gpu.Renderer, rs: *raster.Raster, w: i32, h: i32, job: anytype) void {
    const full = [_]raster.irect{.{ .x0 = 0, .y0 = 0, .x1 = w, .y1 = h }};
    var pass: usize = 1;
    while (true) : (pass += 1) {
        rr.begin(w, h, 1);
        rr.clearColor(white);
        job.record(rr);
        rr.flush();
        const last = !rr.want_redraw or pass >= max_passes;
        rs.imgs = if (last) rr.imgs.items else &.{};
        rs.frame(white, rr.verts.items, rr.ops.items, rr.stage.items, if (last) &full else &.{});
        rs.imgs = &.{};
        if (last) return;
    }
}

const Fake = struct {
    passes: usize,
    done: usize = 0,
    region: ?gpu.AtlasRegion = null,

    fn record(self: *Fake, rr: *gpu.Renderer) void {
        self.done += 1;
        if (self.region == null) self.region = rr.upload(4, 4, &([_]u8{0xFF} ** 16));
        rr.glyphClipped(2, 2, self.region.?, .{ .r = 0, .g = 0, .b = 0, .a = 1 }, 0, 0, 16, 16);
        if (self.done < self.passes) rr.redraw();
    }
};

test "text uploaded in an early pass is still drawn in the last one" {
    const a = std.testing.allocator;
    for ([_]usize{ 1, 2, 5 }) |passes| {
        var rr = gpu.Renderer.init(a);
        defer rr.deinit();
        var rs = raster.Raster.init(a);
        defer rs.deinit();
        var px = [_]u32{0} ** (16 * 16);
        rs.setTarget(&px, 16, 16, 16);
        var fake = Fake{ .passes = passes };
        settle(&rr, &rs, 16, 16, &fake);
        try std.testing.expectEqual(passes, fake.done);
        try std.testing.expectEqual(@as(u32, 0), px[3 * 16 + 3] & 0xFFFFFF);
        try std.testing.expectEqual(@as(u32, 0xFFFFFF), px[10 * 16 + 10] & 0xFFFFFF);
    }
}
