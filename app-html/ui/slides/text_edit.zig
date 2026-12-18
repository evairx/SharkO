const motor = @import("motor");
const state = @import("state.zig");
const SlidesState = state.SlidesState;

pub fn onChar(s: *SlidesState, cp: u21) void {
    _ = s;
    _ = cp;
}

pub fn onKey(s: *SlidesState, k: motor.window.KeyEvent) bool {
    _ = s;
    _ = k;
    return false;
}
