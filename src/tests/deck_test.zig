comptime {
    _ = @import("../deck/model.zig");
    _ = @import("deck_test/ops_test.zig");
    _ = @import("deck_test/history_test.zig");
    _ = @import("deck_test/json_test.zig");
    _ = @import("deck_test/store_test.zig");
    _ = @import("deck_test/pptx_test.zig");
    _ = @import("deck_test/roundtrip_test.zig");
    _ = @import("../deck/pdf.zig");
}
