//! One connection to the D-Bus system bus: the socket, its buffers, and the server's GUID.
//!
//! For now it only opens and authenticates. Messages come next (PLAN.md 1.2, 1.3).
const Connection = @This();

const std = @import("std");
const Io = std.Io;
const Stream = Io.net.Stream;
const address = @import("address.zig");
const auth = @import("auth.zig");

const log = std.log.scoped(.dbus);

/// Bytes for each of the read and write buffers.
const buffer_len = 4096;

gpa: std.mem.Allocator,
io: Io,
stream: Stream,
/// Heap buffers, so the reader and writer stay valid when the Connection moves.
read_buf: []u8,
write_buf: []u8,
reader: Stream.Reader,
writer: Stream.Writer,
guid: auth.Guid,

pub const OpenError = error{
    /// No socket at the bus's path, or nothing listens on it.
    BusMissing,
    /// The socket is there, but connecting failed (for example, no permission).
    ConnectFailed,
    /// The connection broke during auth.
    ConnectionLost,
} || address.Error || error{AuthFailed} || std.mem.Allocator.Error || Io.Cancelable;

/// `env_value` is `DBUS_SYSTEM_BUS_ADDRESS`, or null when it is not set. The caller reads it,
/// because the environment may not be safe to read here (see netwifi's root.zig).
pub fn openSystem(gpa: std.mem.Allocator, io: Io, env_value: ?[]const u8) OpenError!Connection {
    const path = try address.systemBusPath(env_value);
    const stream = try connectSocket(io, path.slice());
    errdefer stream.close(io);

    const read_buf = try gpa.alloc(u8, buffer_len);
    errdefer gpa.free(read_buf);
    const write_buf = try gpa.alloc(u8, buffer_len);
    errdefer gpa.free(write_buf);

    var reader = stream.reader(io, read_buf);
    var writer = stream.writer(io, write_buf);
    const guid = try handshake(&reader, &writer);
    return .{
        .gpa = gpa,
        .io = io,
        .stream = stream,
        .read_buf = read_buf,
        .write_buf = write_buf,
        .reader = reader,
        .writer = writer,
        .guid = guid,
    };
}

pub fn deinit(self: *Connection) void {
    self.stream.close(self.io);
    self.gpa.free(self.read_buf);
    self.gpa.free(self.write_buf);
    self.* = undefined;
}

fn connectSocket(io: Io, path: []const u8) error{ BusMissing, ConnectFailed, Canceled }!Stream {
    // SocketPath is never longer than max_len.
    const unix_address = Io.net.UnixAddress.init(path) catch unreachable;
    return unix_address.connect(io) catch |err| switch (err) {
        error.Canceled => error.Canceled,
        error.FileNotFound, error.ConnectionRefused => {
            log.warn("no system bus at {s} ({t})", .{ path, err });
            return error.BusMissing;
        },
        else => {
            log.warn("cannot connect to the system bus at {s}: {t}", .{ path, err });
            return error.ConnectFailed;
        },
    };
}

/// The auth exchange over the socket. A read or write failure becomes the stream's own error.
fn handshake(reader: *Stream.Reader, writer: *Stream.Writer) (error{ AuthFailed, ConnectionLost } || Io.Cancelable)!auth.Guid {
    return auth.authenticate(&reader.interface, &writer.interface, std.os.linux.getuid()) catch |err| switch (err) {
        error.AuthFailed => error.AuthFailed,
        error.ReadFailed => streamFailed(reader.err.?),
        error.WriteFailed => streamFailed(writer.err.?),
    };
}

fn streamFailed(err: anyerror) error{ ConnectionLost, Canceled } {
    if (err == error.Canceled) return error.Canceled;
    log.warn("the system bus connection failed during auth: {t}", .{err});
    return error.ConnectionLost;
}

test "openSystem: authenticates on the real system bus" {
    const io = std.testing.io;
    // No bus in a build sandbox: nothing to test there.
    Io.Dir.accessAbsolute(io, "/run/dbus/system_bus_socket", .{}) catch return error.SkipZigTest;

    var conn = try openSystem(std.testing.allocator, io, null);
    defer conn.deinit();
    for (conn.guid) |c| try std.testing.expect(std.ascii.isHex(c));
}
