//! The spec's rules for object paths, interface and member names, and bus names.
const std = @import("std");

/// The longest interface, member, error or bus name the spec allows.
pub const max_name_len = 255;

/// `/`, or `/` then elements of `[A-Za-z0-9_]+` separated by `/`, with no `/` at the end.
pub fn isObjectPath(s: []const u8) bool {
    if (s.len == 0 or s[0] != '/') return false;
    if (s.len == 1) return true;
    var elements = std.mem.splitScalar(u8, s[1..], '/');
    while (elements.next()) |e| {
        if (e.len == 0) return false;
        for (e) |c| if (!isWordChar(c)) return false;
    }
    return true;
}

/// Two or more elements separated by `.`; each is `[A-Za-z_][A-Za-z0-9_]*`. Error names follow
/// the same rule.
pub fn isInterface(s: []const u8) bool {
    if (s.len == 0 or s.len > max_name_len) return false;
    var count: usize = 0;
    var elements = std.mem.splitScalar(u8, s, '.');
    while (elements.next()) |e| : (count += 1) if (!isMember(e)) return false;
    return count >= 2;
}

/// One element: `[A-Za-z_][A-Za-z0-9_]*`.
pub fn isMember(s: []const u8) bool {
    if (s.len == 0 or s.len > max_name_len or std.ascii.isDigit(s[0])) return false;
    for (s) |c| if (!isWordChar(c)) return false;
    return true;
}

/// A unique name (`:1.42`) or a well-known name (`org.freedesktop.NetworkManager`).
pub fn isBusName(s: []const u8) bool {
    if (s.len == 0 or s.len > max_name_len) return false;
    const unique = s[0] == ':';
    var count: usize = 0;
    var elements = std.mem.splitScalar(u8, if (unique) s[1..] else s, '.');
    while (elements.next()) |e| : (count += 1) {
        if (e.len == 0) return false;
        // Only unique names may have an element that starts with a digit.
        if (!unique and std.ascii.isDigit(e[0])) return false;
        for (e) |c| if (!isWordChar(c) and c != '-') return false;
    }
    return count >= 2;
}

fn isWordChar(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_';
}

const testing = std.testing;

test "isObjectPath" {
    for ([_][]const u8{ "/", "/org", "/org/freedesktop/NetworkManager/Devices/3", "/a_b/C9" }) |s| try testing.expect(isObjectPath(s));
    for ([_][]const u8{ "", "org", "/org/", "//", "/a//b", "/a-b", "/a.b" }) |s| try testing.expect(!isObjectPath(s));
}

test "isInterface" {
    for ([_][]const u8{ "org.freedesktop.DBus", "a.b", "_a.b_9" }) |s| try testing.expect(isInterface(s));
    for ([_][]const u8{ "", "org", "org.", ".org", "org..x", "org.9x", "org.a-b" }) |s| try testing.expect(!isInterface(s));
}

test "isMember" {
    for ([_][]const u8{ "Hello", "_x", "GetAll2" }) |s| try testing.expect(isMember(s));
    for ([_][]const u8{ "", "9x", "a.b", "a-b" }) |s| try testing.expect(!isMember(s));
}

test "isBusName" {
    for ([_][]const u8{ ":1.42", ":1.0", "org.freedesktop.NetworkManager", "a-b.c" }) |s| try testing.expect(isBusName(s));
    for ([_][]const u8{ "", ":", ":1", "org", "org.9x", "a..b", "a.b c" }) |s| try testing.expect(!isBusName(s));
}
