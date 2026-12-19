const std = @import("std");
const motor = @import("motor");
const codex = @import("../codex.zig");
const oauth = @import("oauth.zig");
const loopback = @import("loopback.zig");
const vault = @import("vault.zig");
const w = motor.win32;

const login_timeout_ms: u64 = 5 * 60 * 1000;

const ShellExecute = *const fn (?*anyopaque, [*:0]const u16, [*:0]const u16, ?[*:0]const u16, ?[*:0]const u16, i32) callconv(.winapi) usize;

pub const msg_port_busy = "Codex necesita el puerto 1455 de este equipo. Cierra la app que lo está usando y vuelve a intentarlo.";
pub const msg_browser = "No se pudo abrir el navegador para iniciar sesión en Codex.";
pub const msg_timeout = "El inicio de sesión de Codex tardó demasiado. Vuelve a intentarlo.";
pub const msg_failed = "No se pudo iniciar sesión en Codex. Vuelve a intentarlo.";
pub const msg_network = "No hay conexión con OpenAI. Revisa tu internet y vuelve a intentarlo.";

fn openBrowser(a: std.mem.Allocator, url: []const u8) bool {
    const wide = std.unicode.utf8ToUtf16LeAllocZ(a, url) catch return false;
    defer a.free(wide);
    const dll = w.LoadLibraryW(w.utf16z("shell32.dll")) orelse return false;
    const shell_execute: ShellExecute = @ptrCast(w.GetProcAddress(dll, "ShellExecuteW") orelse return false);
    const apartment = w.Apartment.enter();
    defer apartment.leave();
    return shell_execute(null, w.utf16z("open"), wide.ptr, null, null, 1) > 32;
}

pub fn run(self: *codex.Codex) void {
    const outcome = attempt(self);
    self.login_message = switch (outcome) {
        .ok, .canceled => "",
        .port_busy => msg_port_busy,
        .browser => msg_browser,
        .timeout => msg_timeout,
        .network => msg_network,
        .failed => msg_failed,
    };
    self.login_result.store(switch (outcome) {
        .ok => .ok,
        .canceled => .canceled,
        else => .failed,
    }, .release);
}

const Outcome = enum { ok, canceled, port_busy, browser, timeout, network, failed };

fn attempt(self: *codex.Codex) Outcome {
    const a = self.a;
    var listener = loopback.Listener.open() catch |err| return switch (err) {
        error.PortBusy => .port_busy,
        else => .failed,
    };
    defer listener.close();
    const pkce = oauth.Pkce.generate();
    const url = oauth.authorizeUrl(a, &pkce) catch return .failed;
    defer a.free(url);
    if (!openBrowser(a, url)) return .browser;

    const callback = listener.waitForCode(a, &pkce.state, &self.login_canceled, login_timeout_ms) catch |err| return switch (err) {
        error.Canceled => .canceled,
        error.TimedOut => .timeout,
        else => .failed,
    };
    defer a.free(callback.code);
    var tokens = oauth.exchangeCode(a, &self.login_http, callback.code, &pkce.verifier) catch |err| {
        listener.finish(callback.client, false);
        return switch (err) {
            error.Canceled => .canceled,
            error.Network, error.HttpUnavailable => .network,
            else => .failed,
        };
    };
    listener.finish(callback.client, true);
    if (self.login_canceled.load(.acquire)) {
        tokens.deinit(a);
        return .canceled;
    }
    vault.save(a, &tokens) catch {};
    self.setTokens(tokens);
    return .ok;
}
