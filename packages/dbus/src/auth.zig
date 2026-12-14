//! The auth handshake that starts every D-Bus connection: text lines, before any message.
//!
//! We use `EXTERNAL`: the server reads our uid from the socket itself (`SO_PEERCRED`), so the uid
//! we send only says which user we claim to be. We do not ask for Unix file descriptors.
const std = @import("std");
const Io = std.Io;

const log = std.log.scoped(.dbus);

/// The server's GUID: 32 hex digits.
pub const Guid = [32]u8;

pub const Error = error{
    /// The server said no, closed the connection, or said something we do not understand.
    AuthFailed,
    /// The reader or writer failed: its implementation holds the cause (`Io.Reader` convention).
    ReadFailed,
    WriteFailed,
};

pub fn authenticate(r: *Io.Reader, w: *Io.Writer, uid: std.posix.uid_t) Error!Guid {
    try sendAuthExternal(w, uid);
    const guid = try guidFromReply(try readReply(r));
    try sendBegin(w);
    return guid;
}

/// A nul byte (the spec needs it first), then `AUTH EXTERNAL` with the uid's decimal digits in hex.
fn sendAuthExternal(w: *Io.Writer, uid: std.posix.uid_t) error{WriteFailed}!void {
    var digits: [10]u8 = undefined;
    const decimal = std.fmt.bufPrint(&digits, "{d}", .{uid}) catch unreachable;
    try w.writeByte(0);
    try w.print("AUTH EXTERNAL {x}\r\n", .{decimal});
    try w.flush();
}

/// One reply line, without its `\r\n`.
fn readReply(r: *Io.Reader) error{ AuthFailed, ReadFailed }![]const u8 {
    const line = r.takeDelimiterInclusive('\n') catch |err| switch (err) {
        error.ReadFailed => return error.ReadFailed,
        error.EndOfStream => {
            log.warn("the bus closed the connection during auth", .{});
            return error.AuthFailed;
        },
        error.StreamTooLong => {
            log.warn("auth reply from the bus is too long", .{});
            return error.AuthFailed;
        },
    };
    return std.mem.trimEnd(u8, line, "\r\n");
}

/// The GUID from `OK <guid>`. Any other reply is a failure.
fn guidFromReply(line: []const u8) error{AuthFailed}!Guid {
    if (std.mem.startsWith(u8, line, "REJECTED")) {
        log.warn("the bus rejected EXTERNAL auth ({s})", .{line});
        return error.AuthFailed;
    }
    const hex = if (std.mem.startsWith(u8, line, "OK ")) line["OK ".len..] else "";
    if (hex.len != @sizeOf(Guid) or !allHex(hex)) {
        log.warn("unexpected auth reply from the bus: {s}", .{line});
        return error.AuthFailed;
    }
    return hex[0..@sizeOf(Guid)].*;
}

fn allHex(s: []const u8) bool {
    for (s) |c| if (!std.ascii.isHex(c)) return false;
    return true;
}

fn sendBegin(w: *Io.Writer) error{WriteFailed}!void {
    try w.writeAll("BEGIN\r\n");
    try w.flush();
}

const testing = std.testing;
const test_guid = "0123456789abcdef0123456789abcdef";

/// Runs `authenticate` against a canned server reply; gives what we sent, or the error.
fn authAgainst(reply: []const u8, sent_buf: []u8) ![]const u8 {
    var r: Io.Reader = .fixed(reply);
    var w: Io.Writer = .fixed(sent_buf);
    const guid = try authenticate(&r, &w, 1000);
    try testing.expectEqualStrings(test_guid, &guid);
    return w.buffered();
}

test "authenticate: OK gives the GUID, and we send AUTH then BEGIN" {
    var buf: [64]u8 = undefined;
    const sent = try authAgainst("OK " ++ test_guid ++ "\r\n", &buf);
    try testing.expectEqualStrings("\x00AUTH EXTERNAL 31303030\r\nBEGIN\r\n", sent);
}

test "authenticate: uid 0" {
    var r: Io.Reader = .fixed("OK " ++ test_guid ++ "\r\n");
    var buf: [64]u8 = undefined;
    var w: Io.Writer = .fixed(&buf);
    _ = try authenticate(&r, &w, 0);
    try testing.expectStringStartsWith(w.buffered(), "\x00AUTH EXTERNAL 30\r\n");
}

test "authenticate: REJECTED fails" {
    testing.log_level = .err; // the warnings are expected
    defer testing.log_level = .warn;
    var buf: [64]u8 = undefined;
    try testing.expectError(error.AuthFailed, authAgainst("REJECTED EXTERNAL\r\n", &buf));
}

test "authenticate: garbage fails" {
    testing.log_level = .err; // the warnings are expected
    defer testing.log_level = .warn;
    const zs: [32]u8 = @splat('z');
    var buf: [64]u8 = undefined;
    try testing.expectError(error.AuthFailed, authAgainst("HELLO\r\n", &buf));
    try testing.expectError(error.AuthFailed, authAgainst("OK 0123\r\n", &buf));
    try testing.expectError(error.AuthFailed, authAgainst("OK " ++ zs ++ "\r\n", &buf));
}

test "authenticate: the server closes before it replies" {
    testing.log_level = .err; // the warnings are expected
    defer testing.log_level = .warn;
    var buf: [64]u8 = undefined;
    try testing.expectError(error.AuthFailed, authAgainst("", &buf));
    try testing.expectError(error.AuthFailed, authAgainst("OK " ++ test_guid, &buf));
}
