const std = @import("std");
const ui = @import("../../ui/ui.zig");
const layout = @import("../../layout.zig");
const font_mod = @import("../../font.zig");
const text = @import("../../ui/text.zig");
const rt = @import("../../ui/render_tree.zig");

fn loadLato(a: std.mem.Allocator) ![]u8 {
    const woff2 = std.fs.cwd().readFileAlloc(a, "src/app/fonts/Lato-Regular.woff2", 4 << 20) catch return error.SkipZigTest;
    defer a.free(woff2);
    return font_mod.unpackWoff(a, woff2) catch error.SkipZigTest;
}

test "a word longer than its bubble wraps inside it and the bubble grows with every line" {
    const a = std.testing.allocator;
    layout.initScratch(a);
    defer layout.deinitScratch();
    const ttf = try loadLato(a);
    defer a.free(ttf);
    var f = try font_mod.Font.parse(ttf);
    defer f.deinit();
    var ts = text.Typesetter.init(a, &f);
    defer ts.deinit();

    const msg = try ui.textNode(a, "sdkamdskalsdkasdmaskdmaklsdmasdsdkamdskalsdkasdmaskdmaklsdmasd");
    _ = msg.fontSize(15);
    const bubble = try ui.div(a);
    _ = bubble.maxW(ui.pct(85)).px(16).py(10).children(&.{msg});
    const column = try ui.div(a);
    _ = column.wFull().flexCol().with(.{ .align_items = .end }).children(&.{bubble});
    const root = try ui.div(a);
    defer {
        root.deinit();
        a.destroy(root);
    }
    _ = root.w(ui.px(340)).h(ui.px(600)).flexCol().children(&.{column});
    rt.resolve(&ts, root, rt.default_color, rt.default_font_size);
    layout.compute(root.node, 340, 600);

    const br = bubble.node.getRect();
    const mr = msg.node.getRect();
    ts.wrapInto(&ts.lines, msg.words.items, msg.space_w, mr.w + 1, msg.used_size);
    const drawn_h = @as(f32, @floatFromInt(ts.lines.items.len)) * ts.lineHeight(15);
    try std.testing.expect(ts.lines.items.len >= 2);
    try std.testing.expect(br.w <= 340 * 0.85 + 0.5);
    try std.testing.expect(mr.w <= br.w);
    try std.testing.expect(br.h + 0.5 >= drawn_h + 20);
}
