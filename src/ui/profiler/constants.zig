const std = @import("std");

pub const flash_layout: u8 = 0;
pub const flash_paint: u8 = 1;

pub const hist_len = 240;
pub const fps_window_ns: i64 = 500 * std.time.ns_per_ms;
pub const flash_for_ns: i64 = 1200 * std.time.ns_per_ms;
pub const label_refresh_ns: i64 = 250 * std.time.ns_per_ms;
pub const value_runes: usize = 20;
pub const panel_page_size: usize = 12;
pub const panel_label_capacity: usize = 192;

pub const col_name: u32 = 0x61DAFB;
pub const col_good: u32 = 0x98C379;
pub const col_panel: u32 = 0x181A20;
pub const col_panel_hover: u32 = 0x262A33;
pub const col_panel_selected: u32 = 0x202B3A;
pub const col_panel_border: u32 = 0x343944;
