pub const colors = [_]u32{
    0,          0xFFFFFFFF, 0xFFE2E8F0, 0xFF94A3B8, 0xFF475569, 0xFF0F172A,
    0xFFEF4444, 0xFFF97316, 0xFFF59E0B, 0xFF22C55E, 0xFF14B8A6, 0xFF0EA5E9,
    0xFF2563EB, 0xFF7C3AED, 0xFFDB2777, 0xFFFDE68A, 0xFFBAE6FD, 0xFFFBCFE8,
};

pub const gradients = [_][2]u32{
    .{ 0xFF0284C7, 0xFF22D3EE },
    .{ 0xFFF97316, 0xFFEC4899 },
    .{ 0xFF16A34A, 0xFFA3E635 },
    .{ 0xFF0F172A, 0xFF334155 },
    .{ 0xFF7C3AED, 0xFFDB2777 },
    .{ 0xFFF59E0B, 0xFFFDE68A },
};

pub const widths = [_]f32{ 0, 1, 3, 6 };
pub const width_labels = [_][]const u8{ "0", "1", "3", "6" };

pub fn mix(a: u32, b: u32) u32 {
    var out: u32 = 0xFF000000;
    var sh: u5 = 0;
    while (sh < 24) : (sh += 8) {
        const ca = (a >> sh) & 0xFF;
        const cb = (b >> sh) & 0xFF;
        out |= ((ca + cb) / 2) << sh;
    }
    return out;
}
