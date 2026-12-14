//! The system bus's socket path, from `DBUS_SYSTEM_BUS_ADDRESS` or the default.
//!
//! An address is `transport:key=value,key=value`, and a list of them is separated by `;`. We use
//! the first `unix:path=` one. A value can escape a byte as `%XX`.
const std = @import("std");

const log = std.log.scoped(.dbus);

/// The address when the environment does not give one (the D-Bus spec's default).
pub const default_system_bus_address = "unix:path=/run/dbus/system_bus_socket";

pub const SocketPath = struct {
    buf: [std.Io.net.UnixAddress.max_len]u8 = undefined,
    len: usize = 0,

    pub fn slice(self: *const SocketPath) []const u8 {
        return self.buf[0..self.len];
    }
};

pub const Error = error{
    /// No address in the list is a `unix:path=` one we can use.
    UnsupportedAddress,
};

/// `env_value` is `DBUS_SYSTEM_BUS_ADDRESS`, or null when it is not set.
pub fn systemBusPath(env_value: ?[]const u8) Error!SocketPath {
    const value = if (env_value) |v| (if (v.len > 0) v else default_system_bus_address) else default_system_bus_address;
    var addresses = std.mem.splitScalar(u8, value, ';');
    while (addresses.next()) |address| {
        const escaped = unixPathValue(address) orelse continue;
        return unescape(escaped) catch {
            log.warn("bad path in D-Bus address, skipped: {s}", .{address});
            continue;
        };
    }
    log.warn("no unix:path= address in DBUS_SYSTEM_BUS_ADDRESS: {s}", .{value});
    return error.UnsupportedAddress;
}

/// The value of `path=` in a `unix:` address, still escaped, or null for any other address.
fn unixPathValue(address: []const u8) ?[]const u8 {
    if (!std.mem.startsWith(u8, address, "unix:")) return null;
    var keys = std.mem.splitScalar(u8, address["unix:".len..], ',');
    while (keys.next()) |kv| {
        if (std.mem.startsWith(u8, kv, "path=")) return kv["path=".len..];
    }
    return null;
}

/// `escaped` with each `%XX` changed to its byte.
fn unescape(escaped: []const u8) error{BadPath}!SocketPath {
    var path: SocketPath = .{};
    var i: usize = 0;
    while (i < escaped.len) {
        if (path.len == path.buf.len) return error.BadPath;
        var byte = escaped[i];
        i += 1;
        if (byte == '%') {
            if (i + 2 > escaped.len) return error.BadPath;
            const hi = std.fmt.charToDigit(escaped[i], 16) catch return error.BadPath;
            const lo = std.fmt.charToDigit(escaped[i + 1], 16) catch return error.BadPath;
            byte = hi * 16 + lo;
            i += 2;
        }
        path.buf[path.len] = byte;
        path.len += 1;
    }
    if (path.len == 0) return error.BadPath;
    return path;
}

const testing = std.testing;

test "systemBusPath: the default when the variable is not set or empty" {
    try testing.expectEqualStrings("/run/dbus/system_bus_socket", (try systemBusPath(null)).slice());
    try testing.expectEqualStrings("/run/dbus/system_bus_socket", (try systemBusPath("")).slice());
}

test "systemBusPath: unix:path= with other keys" {
    const path = try systemBusPath("unix:guid=0123,path=/tmp/bus");
    try testing.expectEqualStrings("/tmp/bus", path.slice());
}

test "systemBusPath: the first usable address in a list" {
    const path = try systemBusPath("tcp:host=localhost,port=1;unix:abstract=x;unix:path=/tmp/bus;unix:path=/other");
    try testing.expectEqualStrings("/tmp/bus", path.slice());
}

test "systemBusPath: %XX escapes" {
    const path = try systemBusPath("unix:path=/tmp/a%20b%2c");
    try testing.expectEqualStrings("/tmp/a b,", path.slice());
}

test "systemBusPath: a bad path is skipped" {
    testing.log_level = .err; // the warnings are expected
    defer testing.log_level = .warn;
    const path = try systemBusPath("unix:path=/tmp/%zz;unix:path=/tmp/bus");
    try testing.expectEqualStrings("/tmp/bus", path.slice());
}

test "systemBusPath: no usable address" {
    testing.log_level = .err; // the warnings are expected
    defer testing.log_level = .warn;
    try testing.expectError(error.UnsupportedAddress, systemBusPath("tcp:host=localhost,port=1"));
    try testing.expectError(error.UnsupportedAddress, systemBusPath("unix:abstract=x"));
    try testing.expectError(error.UnsupportedAddress, systemBusPath("unix:path=/tmp/%2"));
    try testing.expectError(error.UnsupportedAddress, systemBusPath("unix:path="));
}

test "systemBusPath: a path longer than a socket path can be" {
    testing.log_level = .err; // the warnings are expected
    defer testing.log_level = .warn;
    const a_s: [std.Io.net.UnixAddress.max_len]u8 = @splat('a');
    const long = "unix:path=/" ++ a_s;
    try testing.expectError(error.UnsupportedAddress, systemBusPath(long));
}
