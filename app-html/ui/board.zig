const state = @import("board/state.zig");
const view = @import("board/view.zig");

pub const BoardState = state.BoardState;
pub const buildBoardView = view.build;
/// The top bar's pages and images button.
pub const onSide = @import("board/input.zig").onSide;
