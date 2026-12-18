const std = @import("std");
const model = @import("model.zig");
const state_mod = @import("state.zig");
const DocState = state_mod.DocState;
const Pos = model.Pos;
const sizes = state_mod.sizes;

pub fn clearPending(self: *DocState) void {
    self.pending_kind = null;
    self.pending_align = null;
    self.pending_list = null;
}

pub fn hasPending(self: *DocState) bool {
    return self.pending_kind != null or self.pending_align != null or self.pending_list != null;
}

pub fn takePending(self: *DocState, split_first: bool) void {
    if (!self.hasPending()) return;
    if (split_first and self.doc.block(self.caret.block).len() > 0) {
        const p = self.doc.split(self.caret) catch self.caret;
        self.caret = p;
        self.anchor = p;
    }
    const bi = self.caret.block;
    if (self.pending_kind) |k| {
        self.doc.setKind(bi, bi, k);
        self.typing = null;
    }
    if (self.pending_align) |al| self.doc.setAlign(bi, bi, al);
    if (self.pending_list) |l| setListOn(self, bi, bi, l);
    self.clearPending();
}

fn flipped(change: model.Change, on: bool) model.Change {
    return switch (change) {
        .bold => .{ .bold = on },
        .italic => .{ .italic = on },
        .underline => .{ .underline = on },
        .strike => .{ .strike = on },
        else => change,
    };
}

pub fn toggle(self: *DocState, change: model.Change) void {
    if (self.hasSel()) {
        const r = self.sel();
        const all = self.doc.allHave(r[0], r[1], change);
        self.record(.format);
        self.doc.applyChange(r[0], r[1], flipped(change, !all));
    } else {
        const at = self.currentAttr();
        self.typing = model.applyTo(at, flipped(change, !model.hasFlag(at, change)));
    }
    self.touch();
    self.syncToolbar();
}

pub fn setInline(self: *DocState, change: model.Change) void {
    if (self.hasSel()) {
        const r = self.sel();
        self.record(.format);
        self.doc.applyChange(r[0], r[1], change);
        self.typing = null;
    } else {
        self.typing = model.applyTo(self.currentAttr(), change);
    }
    self.touch();
    self.syncToolbar();
}

pub fn stepSize(self: *DocState, up: bool) void {
    const cur = self.currentAttr().size;
    var next: u8 = cur;
    if (up) {
        for (sizes) |s| if (s > cur) {
            next = s;
            break;
        };
    } else {
        var i: usize = sizes.len;
        while (i > 0) {
            i -= 1;
            if (sizes[i] < cur) {
                next = sizes[i];
                break;
            }
        }
    }
    if (next == cur) return;
    setInline(self, .{ .size = next });
}

fn paragraphTarget(self: *DocState) ?[2]usize {
    if (self.hasSel()) return self.blockRange();
    if (self.doc.block(self.caret.block).len() == 0) return .{ self.caret.block, self.caret.block };
    return null;
}

pub fn setKind(self: *DocState, kind: model.Kind) void {
    if (paragraphTarget(self)) |r| {
        self.record(.format);
        self.doc.setKind(r[0], r[1], kind);
        self.typing = null;
        self.pending_kind = null;
    } else {
        self.pending_kind = if (self.pending_kind == kind) null else kind;
    }
    self.touch();
    self.syncToolbar();
}

pub fn setAlign(self: *DocState, al: model.Align) void {
    if (paragraphTarget(self)) |r| {
        self.record(.format);
        self.doc.setAlign(r[0], r[1], al);
        self.pending_align = null;
    } else {
        self.pending_align = if (self.pending_align == al) null else al;
    }
    self.touch();
    self.syncToolbar();
}

fn setListOn(self: *DocState, b0: usize, b1: usize, l: model.List) void {
    var bi = b0;
    while (bi <= b1) : (bi += 1) self.doc.block(bi).list = l;
    self.doc.version += 1;
}

pub fn setList(self: *DocState, l: model.List) void {
    if (paragraphTarget(self)) |r| {
        var all = true;
        var bi = r[0];
        while (bi <= r[1]) : (bi += 1) {
            if (self.doc.block(bi).list != l) all = false;
        }
        self.record(.format);
        setListOn(self, r[0], r[1], if (all) .none else l);
        self.pending_list = null;
    } else {
        const cur = self.doc.block(self.caret.block).list;
        self.pending_list = if (self.pending_list == l or (self.pending_list == null and cur == l)) null else l;
    }
    self.touch();
    self.syncToolbar();
}

pub fn changeIndent(self: *DocState, more: bool) void {
    const r = self.blockRange();
    self.record(.format);
    var bi = r[0];
    while (bi <= r[1]) : (bi += 1) {
        const b = self.doc.block(bi);
        if (more and b.indent < model.max_indent) b.indent += 1;
        if (!more and b.indent > 0) b.indent -= 1;
    }
    self.doc.version += 1;
    self.touch();
    self.syncToolbar();
}

pub fn cycleSpacing(self: *DocState) void {
    const r = self.blockRange();
    const cur = self.doc.block(r[0]).spacing;
    const next: u2 = if (cur == 3) 0 else cur + 1;
    self.record(.format);
    var bi = r[0];
    while (bi <= r[1]) : (bi += 1) self.doc.block(bi).spacing = next;
    self.doc.version += 1;
    self.touch();
    self.syncToolbar();
}
