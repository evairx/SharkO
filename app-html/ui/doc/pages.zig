const std = @import("std");
const model = @import("model.zig");
const state_mod = @import("state.zig");
const DocState = state_mod.DocState;
const Pos = model.Pos;

pub fn addPage(self: *DocState) void {
    const p = self.doc.appendPage() catch return;
    self.caret = p;
    self.anchor = p;
    self.typing = null;
    self.goal_x = null;
    self.touch();
    self.syncToolbar();
}

pub fn pageBreak(self: *DocState) void {
    _ = self.deleteSel();
    const p = self.doc.insertPageBreak(self.caret) catch return;
    self.caret = p;
    self.anchor = p;
    self.goal_x = null;
    self.touch();
}

pub fn emptyPage(self: *DocState) ?u32 {
    if (self.lay.pages < 2 or self.lay.lines.items.len == 0) return null;
    const mine = self.lay.lines.items[self.lay.lineOf(self.caret)].page;
    if (self.lay.pageEmpty(mine)) return mine;
    var p = self.lay.pages;
    while (p > 0) {
        p -= 1;
        if (self.lay.pageEmpty(p)) return p;
    }
    return null;
}

pub fn refreshPageButtons(self: *DocState) void {
    const ok = self.emptyPage() != null and self.anim.removing == null;
    self.remove_ok.set(ok);
    self.remove_off.set(!ok);
}

/// Starts taking out an empty page: it fades and shrinks first, then
/// `paint` calls `removePageAt` and the pages below close the gap.
pub fn removePage(self: *DocState) void {
    self.ensureLayout();
    if (self.anim.removing != null) return;
    const page = self.emptyPage() orelse return;
    self.anim.startRemove(page, self.doc.version);
}

/// Removes `page` now if it is still empty. True when it was removed.
pub fn removePageAt(self: *DocState, page: u32) bool {
    self.ensureLayout();
    if (page >= self.lay.pages or !self.lay.pageEmpty(page)) return false;
    const r = self.lay.pageBlocks(page) orelse return false;
    self.doc.removeBlocks(r[0], r[1]);
    const p: Pos = if (r[0] > 0) .{ .block = r[0] - 1, .off = self.doc.block(r[0] - 1).len() } else .{};
    self.caret = p;
    self.anchor = p;
    self.typing = null;
    self.goal_x = null;
    self.touch();
    self.syncToolbar();
    return true;
}
