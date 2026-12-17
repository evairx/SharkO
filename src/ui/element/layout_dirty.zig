const element = @import("../element.zig");
const Element = element.Element;

pub fn hasDefiniteWidth(self: *const Element) bool {
    if (self.parent == null) return true;
    const st = &self.node.style;
    if (st.width.unit == .px) return true;
    if (st.width.unit == .percent) return self.parent.?.hasDefiniteWidth();
    return self.parent.?.node.style.display == .block and self.parent.?.hasDefiniteWidth();
}

pub fn hasDefiniteHeight(self: *const Element) bool {
    if (self.parent == null) return true;
    const st = &self.node.style;
    if (st.height.unit == .px) return true;
    if (st.height.unit == .percent) return self.parent.?.hasDefiniteHeight();
    return false;
}

pub fn isRelayoutBoundary(self: *const Element) bool {
    if (self.parent == null) return true;
    if (!self.node.hasLayout()) return false;
    if (!self.hasDefiniteWidth() or !self.hasDefiniteHeight()) return false;
    const pst = &self.parent.?.node.style;
    if (pst.display == .flex) {
        const st = &self.node.style;
        const sz = self.node.getSize();
        if (pst.direction == .row and st.width.unit == .px and sz.w < st.width.v) return false;
        if (pst.direction == .column and st.height.unit == .px and sz.h < st.height.v) return false;
    }
    return true;
}

pub fn markLayoutDirty(self: *Element) void {
    self.layout_dirty = true;
    var cur: ?*Element = self;
    while (cur) |e| : (cur = e.parent) {
        e.node.markDirty();
        if (e != self and e.isRelayoutBoundary()) return;
    }
}

pub fn relayoutRoot(self: *Element) *Element {
    var cur: *Element = self;
    while (true) {
        if (cur != self and cur.isRelayoutBoundary()) return cur;
        if (cur.parent) |p_el| {
            cur = p_el;
        } else {
            return cur;
        }
    }
}

pub fn isFlexTailCandidate(self: *const Element) bool {
    const p_el = self.parent orelse return false;
    if (!p_el.isRelayoutBoundary()) return false;
    const pst = &p_el.node.style;
    if (pst.display != .flex or pst.wrap) return false;
    if (pst.justify != .default and pst.justify != .start) return false;
    return p_el.kids.items.len > 0 and p_el.kids.items[p_el.kids.items.len - 1] == self;
}

pub fn flexTailTarget(self: *Element, root: *Element) ?*Element {
    var cur: ?*Element = self;
    while (cur) |e| : (cur = e.parent) {
        if (e == root) break;
        if (e != self and e.isRelayoutBoundary()) return null;
        if (e.isFlexTailCandidate()) return e;
    }
    return null;
}
