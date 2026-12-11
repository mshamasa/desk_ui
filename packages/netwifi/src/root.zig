//! netwifi: list the Wi-Fi networks in range and join one, behind one small API.
//!
//! Linux only. It talks to NetworkManager through its CLI, `nmcli` (`nmcli.zig`), so it needs
//! NetworkManager running and `nmcli` on the PATH; without them `scan` returns
//! `error.BackendMissing` / `error.BackendFailed`.
//!
//! Every call blocks (a forced rescan takes seconds, joining a network up to 30), so call them off
//! the UI thread.
//!
//! Helper programs are spawned through the `io` you pass, and std reads that `Io`'s environment
//! the first time it spawns one. If anything in the program edits the environment before then
//! (SDL unsets variables as it starts), that read crashes: give netwifi an `Io.Threaded` over its
//! own copy of the environment (apps/wifi-picker/src/main.zig does).
const std = @import("std");
const builtin = @import("builtin");

pub const nmcli = @import("nmcli.zig");

/// An SSID is at most 32 bytes (IEEE 802.11).
pub const max_ssid_len = 32;

pub const Network = struct {
    ssid: []const u8,
    /// 0…100.
    signal: u8,
    /// Needs a password (or more) to join.
    secured: bool,
    /// What the network says it uses, for display: "WPA2", "WPA1 WPA2", "WPA3", "" when open.
    security: []const u8,
    /// The network this machine is connected to now.
    active: bool,
    /// The system has a saved profile for it, so joining needs no password.
    known: bool,
};

/// The networks in range, strongest first (the active one before all), one entry per SSID.
/// Owns its memory: `deinit` frees it all.
pub const ScanResult = struct {
    arena: std.heap.ArenaAllocator,
    networks: []Network,

    pub fn deinit(self: *ScanResult) void {
        self.arena.deinit();
        self.* = undefined;
    }

    pub fn active(self: *const ScanResult) ?*const Network {
        for (self.networks) |*n| if (n.active) return n;
        return null;
    }
};

pub const ScanOptions = struct {
    /// False: the list the system already has (instant, up to a couple of minutes old).
    /// True: ask the radio for a fresh scan first (seconds).
    rescan: bool = false,
};

pub const ScanError = error{
    /// The backend's program or service is not there (e.g. no `nmcli`).
    BackendMissing,
    /// The backend ran and failed (NetworkManager not running, Wi-Fi off, …).
    BackendFailed,
} || std.Io.Cancelable || std.mem.Allocator.Error;

/// Cancelable: run it as a task of `io` (`io.concurrent`) and cancel that, and the program it is
/// waiting on (nmcli) is killed and it returns `error.Canceled`.
pub fn scan(gpa: std.mem.Allocator, io: std.Io, opts: ScanOptions) ScanError!ScanResult {
    return nmcli.scan(gpa, io, opts);
}

pub const ConnectRequest = struct {
    ssid: []const u8,
    /// Null joins an open or known network as it is. Given for a known network, it replaces the
    /// saved one (the network's password changed).
    password: ?[]const u8 = null,
    known: bool = false,
    secured: bool = true,
};

pub const Outcome = enum {
    connected,
    /// Joining a secured network failed: almost always a wrong password.
    bad_password,
    /// The network is no longer in range.
    not_found,
    timed_out,
    failed,
};

pub const ConnectResult = struct {
    outcome: Outcome,
    /// The backend's own message when it failed, for display.
    detail_buf: [256]u8 = undefined,
    detail_len: usize = 0,

    pub fn detail(self: *const ConnectResult) []const u8 {
        return self.detail_buf[0..self.detail_len];
    }

    pub fn setDetail(self: *ConnectResult, msg: []const u8) void {
        const n = @min(msg.len, self.detail_buf.len);
        @memcpy(self.detail_buf[0..n], msg[0..n]);
        self.detail_len = n;
    }
};

pub fn connect(gpa: std.mem.Allocator, io: std.Io, req: ConnectRequest) ConnectResult {
    return nmcli.connect(gpa, io, req);
}

comptime {
    if (builtin.os.tag != .linux) @compileError("netwifi is Linux-only");
}

test {
    std.testing.refAllDecls(@This());
}
