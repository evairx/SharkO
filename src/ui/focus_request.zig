const element = @import("element.zig");

var pending: ?*element.Element = null;

pub fn request(e: *element.Element) void {
    pending = e;
}

pub fn take() ?*element.Element {
    const p = pending;
    pending = null;
    return p;
}
