const rpc = @import("mcp/rpc.zig");
const server = @import("mcp/server.zig");

pub const server_name = rpc.server_name;
pub const tool_prefix = "mcp__" ++ server_name ++ "__";
pub const Server = server.Server;

test {
    _ = rpc;
    _ = @import("mcp/http.zig");
    _ = @import("mcp/calls.zig");
    _ = server;
}
