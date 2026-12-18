const std = @import("std");
const api = @import("engine_api");
const model = @import("model.zig");
const json = @import("json.zig");

pub var table: ?*const api.DeckStore = null;

pub const Error = error{ Unavailable, NotFound, Failed, BadJson, OutOfMemory, PathTooLong };

pub const DeckInfo = struct {
    id: model.DeckId = .{},
    title: model.Name(128) = .{},
    updated_at: i64 = 0,
    slides: u32 = 0,
};

pub fn available() bool {
    return table != null;
}

pub fn dataDir(a: std.mem.Allocator) Error![]u8 {
    _ = a;
    return error.Unavailable;
}

pub fn exportsDir(a: std.mem.Allocator) Error![]u8 {
    _ = a;
    return error.Unavailable;
}

pub fn listDecks(a: std.mem.Allocator) Error![]DeckInfo {
    _ = a;
    return error.Unavailable;
}

pub fn loadDeck(a: std.mem.Allocator, id: []const u8) Error!model.Deck {
    _ = a;
    _ = id;
    return error.Unavailable;
}

pub fn saveDeck(a: std.mem.Allocator, deck: *const model.Deck) Error!void {
    _ = a;
    _ = deck;
    return error.Unavailable;
}

pub fn deleteDeck(id: []const u8) Error!void {
    _ = id;
    return error.Unavailable;
}

pub fn putAsset(deck_id: []const u8, name: []const u8, mime: []const u8, bytes: []const u8) Error!void {
    _ = deck_id;
    _ = name;
    _ = mime;
    _ = bytes;
    return error.Unavailable;
}

pub fn getAsset(a: std.mem.Allocator, deck_id: []const u8, name: []const u8) Error!?[]u8 {
    _ = a;
    _ = deck_id;
    _ = name;
    return error.Unavailable;
}
