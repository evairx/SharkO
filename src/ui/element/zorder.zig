const element = @import("../element.zig");
const Element = element.Element;

pub fn isStackingContext(self: *const Element) bool {
    return self.parent == null or self.has_z or self.scale != 1 or self.opacity != 1;
}

pub fn propagateHasZ(self: *Element) void {
    var cur: ?*Element = self;
    while (cur) |e| : (cur = e.parent) {
        e.has_z_subtree = true;
        e.z_dirty = true;
    }
}

pub fn markZDirty(self: *Element) void {
    var cur: ?*Element = self;
    while (cur) |e| : (cur = e.parent) {
        e.z_dirty = true;
        if (e != self and e.isStackingContext()) break;
    }
}

pub fn syncZLayers(self: *Element) void {
    if (!self.z_dirty) return;
    self.z_dirty = false;
    self.z_neg.clearRetainingCapacity();
    self.z_pos.clearRetainingCapacity();
    if (!self.has_z_subtree) return;
    self.collectZChildren(self);
    if (self.z_neg.items.len > 1) sortZStable(self.z_neg.items);
    if (self.z_pos.items.len > 1) sortZStable(self.z_pos.items);
}

pub fn collectZChildren(root_sc: *Element, parent: *Element) void {
    for (parent.kids.items) |c| {
        if (c.hidden) continue;
        if (c.has_z) {
            if (c.z_index < 0) {
                root_sc.z_neg.append(root_sc.a, c) catch {};
            } else {
                root_sc.z_pos.append(root_sc.a, c) catch {};
            }
            continue;
        }
        if (c.scale != 1 or c.opacity != 1) continue;
        if (c.has_z_subtree) root_sc.collectZChildren(c);
    }
}

fn sortZStable(items: []*Element) void {
    var i: usize = 1;
    while (i < items.len) : (i += 1) {
        const key = items[i];
        var j = i;
        while (j > 0 and items[j - 1].z_index > key.z_index) : (j -= 1) {
            items[j] = items[j - 1];
        }
        items[j] = key;
    }
}
