const std = @import("std");
const motor = @import("motor");
const model = motor.deck.model;
const store = motor.deck.store;
const pptx = motor.deck.pptx;
const wire = @import("../codex/wire.zig");
const app_state = @import("app_state.zig");
const picker = @import("picker.zig");
const chat_refs = @import("chat_refs.zig");
const tools = @import("codex_deck_tools.zig");
const text_layout = @import("slides/text_layout.zig");
const files = @import("slides/shell/files.zig");
const snapshot_mod = @import("slides/shell/snapshot.zig");
const slides_state = @import("slides/state.zig");
const cutout = @import("picture_cutout.zig");
const picture_layer = @import("picture_layer.zig");
const deck_share = @import("deck_share.zig");
const UserEdits = @import("slides/user_edits.zig").UserEdits;

const AppState = app_state.AppState;
const SlidesState = slides_state.SlidesState;

pub const unavailable_reply = "{\"ok\":false,\"error\":\"The slide editor is not open, so the presentation cannot be edited from this screen.\"}";

fn of(ctx: ?*anyopaque) *SlidesState {
    return @ptrCast(@alignCast(ctx.?));
}

fn record(ctx: ?*anyopaque) void {
    const s = of(ctx);
    if (s.agent_follow) s.stopEditing();
    s.hist.record(&s.doc, s.agent, 0, motor.win32.clockNow()) catch {};
}

fn changed(ctx: ?*anyopaque) void {
    of(ctx).changed();
}

fn fit(ctx: ?*anyopaque, e: *model.Element) void {
    text_layout.fit(of(ctx), e);
}

fn fitWithin(ctx: ?*anyopaque, e: *model.Element, max_w: f32) bool {
    return text_layout.fitWithin(of(ctx), e, max_w);
}

fn goTo(ctx: ?*anyopaque, index: usize) void {
    const s = of(ctx);
    if (s.agent_follow) s.goTo(index);
}

fn deselect(ctx: ?*anyopaque) void {
    const s = of(ctx);
    if (!s.agent_follow) return;
    s.sel.clearRetainingCapacity();
    s.editing = null;
    s.selectionChanged();
}

fn select(ctx: ?*anyopaque, id: u32) void {
    const s = of(ctx);
    if (s.agent_follow) s.selectOnly(id);
}

fn readFile(_: ?*anyopaque, a: std.mem.Allocator, path: []const u8) ?[]u8 {
    return picker.readAttachment(a, path) catch null;
}

fn putImage(ctx: ?*anyopaque, bytes: []const u8) ?tools.ImageAsset {
    const s = of(ctx);
    if (!store.available()) return null;
    const size = pptx.raster.imageSize(bytes) orelse return null;
    const mime = pptx.raster.mimeOf(bytes);
    var id_buf: [40]u8 = undefined;
    const id = files.newId(&s.frame.files, &id_buf);
    var name_buf: [48]u8 = undefined;
    const name = std.fmt.bufPrint(&name_buf, "img-{s}.{s}", .{ id[1..], pptx.raster.extOf(mime) }) catch return null;
    store.putAsset(s.doc.id.slice(), name, pptx.raster.mimeText(mime), bytes) catch return null;
    return .{ .name = model.AssetName.of(name), .w = @floatFromInt(size[0]), .h = @floatFromInt(size[1]) };
}

fn cutOut(_: ?*anyopaque, a: std.mem.Allocator, bytes: []const u8, how: tools.Cut) ?[]u8 {
    const bmp = motor.media.decodeRasterFit(a, bytes, cutout.max_side) catch return null;
    defer a.free(bmp.bgra);
    if (bmp.w <= 0 or bmp.h <= 0) return null;
    cutout.fromPremultipliedBgra(bmp.bgra);
    const img = cutout.Image{ .w = @intCast(bmp.w), .h = @intCast(bmp.h), .rgba = bmp.bgra };
    if (how == .effect) {
        _ = picture_layer.effect(img) orelse return null;
        return pptx.raster.encodePng(a, img.rgba, img.w, img.h) catch null;
    }
    const box = (cutout.cut(a, img, .{}) catch return null) orelse return null;
    const rgba = cutout.crop(a, img, box) catch return null;
    defer a.free(rgba);
    return pptx.raster.encodePng(a, rgba, box.w, box.h) catch null;
}

fn undoStep(ctx: ?*anyopaque) bool {
    return historyStep(of(ctx), false);
}

fn redoStep(ctx: ?*anyopaque) bool {
    return historyStep(of(ctx), true);
}

fn historyStep(s: *SlidesState, forward: bool) bool {
    if (!(if (forward) s.hist.canRedo() else s.hist.canUndo())) return false;
    if (!s.agent_follow) return s.historyStep(forward, &s.agent);
    s.stopEditing();
    _ = s.historyStep(forward, &s.current);
    s.agent = s.current;
    return true;
}

fn appeared(ctx: ?*anyopaque, id: u32) void {
    const s = of(ctx);
    s.appear.add(s.agent, id, motor.win32.clockNow());
    s.touch();
}

fn snapshot(ctx: ?*anyopaque, a: std.mem.Allocator, index: usize) ?[]u8 {
    return snapshot_mod.png(a, of(ctx), index) catch null;
}

/// The most Windows font families get_deck lists.
const max_fonts: usize = 800;

fn writeFonts(ctx: ?*anyopaque, a: std.mem.Allocator, out: *std.ArrayListUnmanaged(u8)) error{OutOfMemory}!bool {
    const s = of(ctx);
    if (!s.fonts.ready()) return false;
    const reg = &s.fonts.reg;
    const n = @min(reg.count(), max_fonts);
    for (0..n) |i| {
        if (i > 0) try out.append(a, ',');
        try wire.writeJsonString(out, a, reg.familyName(i));
    }
    return true;
}

pub fn available(state: *AppState) bool {
    return state.is_ppt.get() and state.slides.inited and state.slides.frame.inited;
}

pub fn execute(state: *AppState, calls: []const wire.Call, scope: []const tools.Scoped) std.mem.Allocator.Error![][]u8 {
    const s = &state.slides;
    if (!s.frame.files.started) files.start(s);
    const attached = try chat_refs.attachedPaths(state, state.a);
    defer state.a.free(attached);
    var arena = std.heap.ArenaAllocator.init(state.a);
    defer arena.deinit();
    const generated = try state.agy_ui.engine.granted.copy(arena.allocator());
    var ex = tools.Exec{
        .a = state.a,
        .deck = &s.doc,
        .current = &s.agent,
        .scope = scope,
        .attached = attached,
        .generated = generated,
        .hooks = hooks(s),
    };
    defer ex.deinit();
    const view = beginCall(s);
    defer endCall(s, view);
    return tools.runBatch(&ex, calls);
}

/// One call of the model's batch, as its own edit (its own undo step).
pub fn executeOne(state: *AppState, call: wire.Call, scope: []const tools.Scoped) std.mem.Allocator.Error![]u8 {
    const s = &state.slides;
    if (!s.frame.files.started) files.start(s);
    const attached = try chat_refs.attachedPaths(state, state.a);
    defer state.a.free(attached);
    var arena = std.heap.ArenaAllocator.init(state.a);
    defer arena.deinit();
    const generated = try state.agy_ui.engine.granted.copy(arena.allocator());
    var ex = tools.Exec{
        .a = state.a,
        .deck = &s.doc,
        .current = &s.agent,
        .scope = scope,
        .attached = attached,
        .generated = generated,
        .hooks = hooks(s),
    };
    defer ex.deinit();
    const view = beginCall(s);
    defer endCall(s, view);
    const reply = try tools.run(&ex, call.name, call.arguments);
    ex.finish();
    return reply;
}

/// Whether the user goes along with the assistant: decided again only when
/// the user moved since the last look (to the assistant's slide: yes; to
/// another one: no).
pub fn following(s: *SlidesState) bool {
    findAgentSlide(s);
    if (s.current != s.agent_seen) {
        s.agent_follow = s.current == s.agent;
        s.agent_seen = s.current;
    }
    return s.agent_follow;
}

/// Before a call: the slide the user stays on when they do not follow.
fn beginCall(s: *SlidesState) ?model.SlideId {
    s.agent_acting = true;
    s.user_edits.beforeAssistant(&s.doc);
    const len = s.doc.slides.items.len;
    if (len > 0 and s.agent >= len) s.agent = len - 1;
    if (following(s) or s.current >= len) return null;
    return s.doc.slides.items[s.current].id;
}

/// After a call: a user away from the assistant stays on their slide; text
/// they were typing on a slide the assistant just changed is closed.
fn endCall(s: *SlidesState, view: ?model.SlideId) void {
    if (view) |id| {
        s.keepView(id);
        if (s.current == s.agent) s.stopEditing();
    }
    s.agent_seen = s.current;
    s.agent_acting = false;
    s.user_edits.afterAssistant(&s.doc);
    holdAgentSlide(s);
}

/// The user added, moved or deleted slides: the assistant stays on its own
/// slide, wherever that is now.
fn findAgentSlide(s: *SlidesState) void {
    const index = s.doc.slideIndex(s.agent_id.slice()) orelse return;
    if (index == s.agent) return;
    s.agent = index;
    s.agent_follow = s.current == index;
    s.agent_seen = s.current;
}

/// Remembers which slide the assistant is on.
pub fn holdAgentSlide(s: *SlidesState) void {
    if (s.agent < s.doc.slides.items.len) s.agent_id = s.doc.slides.items[s.agent].id;
}

/// A new turn starts on the slide the user is looking at.
pub fn startTurn(state: *AppState) void {
    const s = &state.slides;
    if (!s.inited) return;
    s.agent = s.current;
    s.agent_seen = s.current;
    s.agent_follow = true;
    holdAgentSlide(s);
}

/// The user's message with the shared presentation's state after it, for
/// every agent; null without the editor (or memory).
pub fn sharedPrompt(state: *AppState, prompt: []const u8) ?[]u8 {
    if (!available(state)) return null;
    var buf: [UserEdits.max]usize = undefined;
    const s = &state.slides;
    const text = deck_share.promptAlloc(state.a, prompt, shareView(s, &buf)) catch return null;
    s.user_edits.seen(&s.doc);
    return text;
}

/// A slide tool's reply (freed here when replaced) with what the user is
/// doing: always in get_deck's, in the others when the user changed slides.
pub fn sharedReply(state: *AppState, a: std.mem.Allocator, name: []const u8, result: []u8) []u8 {
    if (!available(state)) return result;
    const s = &state.slides;
    const reading = std.mem.eql(u8, name, "get_deck");
    if (!reading and s.user_edits.isEmpty(&s.doc)) return result;
    var buf: [UserEdits.max]usize = undefined;
    var view = shareView(s, &buf);
    // Following the assistant, the selection is the one it made.
    if (s.agent_follow) view.selected = &.{};
    const out = deck_share.replyAlloc(a, result, view) catch return result;
    a.free(result);
    s.user_edits.seen(&s.doc);
    return out;
}

fn shareView(s: *SlidesState, buf: *[UserEdits.max]usize) deck_share.View {
    return .{
        .slide = s.current + 1,
        .count = s.doc.slides.items.len,
        .selected = s.selected(),
        .changed = s.user_edits.numbers(&s.doc, buf),
        .many_changed = s.user_edits.many,
        .renumbered = s.user_edits.renumbered(&s.doc),
    };
}

/// The slide the user is looking at, 1-based (0 without the editor).
pub fn userSlide(state: *AppState) usize {
    if (!available(state)) return 0;
    return state.slides.current + 1;
}

fn hooks(s: *SlidesState) tools.Hooks {
    return .{
        .ctx = s,
        .record = record,
        .changed = changed,
        .fit = fit,
        .fit_within = fitWithin,
        .go_to = goTo,
        .deselect = deselect,
        .select = select,
        .read_file = readFile,
        .put_image = putImage,
        .undo = undoStep,
        .redo = redoStep,
        .appeared = appeared,
        .snapshot = snapshot,
        .write_fonts = writeFonts,
        .cut_out = cutOut,
    };
}

pub fn refuse(a: std.mem.Allocator, count: usize) std.mem.Allocator.Error![][]u8 {
    const results = try a.alloc([]u8, count);
    var done: usize = 0;
    errdefer {
        for (results[0..done]) |r| a.free(r);
        a.free(results);
    }
    while (done < count) : (done += 1) results[done] = try a.dupe(u8, unavailable_reply);
    return results;
}

test "refusing every call of a batch gives one json error each" {
    const a = std.testing.allocator;
    const results = try refuse(a, 3);
    defer {
        for (results) |r| a.free(r);
        a.free(results);
    }
    try std.testing.expectEqual(@as(usize, 3), results.len);
    const parsed = try std.json.parseFromSlice(std.json.Value, a, results[2], .{});
    defer parsed.deinit();
    try std.testing.expect(!parsed.value.object.get("ok").?.bool);
}
