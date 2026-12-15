//! One connection to a D-Bus bus: open it (auth, then `Hello`), make method calls, close it.
//!
//! One call at a time: a Connection is not thread-safe. After a call fails with `Timeout`,
//! `Canceled` or `ConnectionLost`, a read may have stopped inside a message, so the connection is
//! broken: later calls return `ConnectionLost`. Close it and open a new one.
const Connection = @This();

const std = @import("std");
const Io = std.Io;
const Stream = Io.net.Stream;
const address = @import("address.zig");
const auth = @import("auth.zig");
const message = @import("message.zig");
const Decoder = @import("Decoder.zig");
const SocketReader = @import("SocketReader.zig");

const log = std.log.scoped(.dbus);

/// Bytes for each of the read and write buffers.
const buffer_len = 4096;

/// How long a call waits for its reply when the caller does not say (libdbus's default).
pub const default_timeout: Io.Duration = .fromSeconds(25);

const bus_name = "org.freedesktop.DBus";
const bus_path = "/org/freedesktop/DBus";

gpa: std.mem.Allocator,
io: Io,
stream: Stream,
/// Heap buffers, so the reader and writer stay valid when the Connection moves.
read_buf: []u8,
write_buf: []u8,
reader: SocketReader,
writer: Stream.Writer,
guid: auth.Guid,
/// Our name on the bus, from `Hello`, for example `:1.42`. Owned.
unique_name: []u8,
/// The serial of the last message we sent. The next one is one more.
serial: u32 = 0,
/// A read or write stopped part way: later calls fail with `ConnectionLost`.
broken: bool = false,

pub const OpenError = error{
    /// No socket at the bus's path, or nothing listens on it.
    BusMissing,
    /// The socket is there, but connecting failed (for example, no permission).
    ConnectFailed,
    AuthFailed,
    /// The bus answered `Hello` with an error.
    HelloFailed,
} || address.Error || CallError;

/// A method call. `body` must be encoded for `signature` (see Encoder.zig), from offset 0.
pub const Call = struct {
    destination: []const u8,
    path: []const u8,
    interface: ?[]const u8 = null,
    member: []const u8,
    signature: []const u8 = "",
    body: []const u8 = "",
    flags: message.Flags = .{},
};

pub const CallOptions = struct {
    timeout: Io.Duration = default_timeout,
};

pub const CallError = error{
    /// The connection broke, the bus closed it, or it was broken by an earlier failure.
    ConnectionLost,
    /// No reply before the timeout.
    Timeout,
    /// The bus sent bytes that break the format.
    InvalidMessage,
    /// The call's names, path or signature are not valid.
    InvalidCall,
} || std.mem.Allocator.Error || Io.Cancelable;

/// The reply to a call: a method return, or a D-Bus error. Owns its bytes; `deinit` frees them.
pub const Reply = struct {
    gpa: std.mem.Allocator,
    bytes: []u8,
    /// Slices into `bytes`.
    message: message.Message,

    pub fn deinit(self: *Reply) void {
        self.gpa.free(self.bytes);
        self.* = undefined;
    }

    /// The D-Bus error's name when the call failed, for example
    /// `org.freedesktop.DBus.Error.UnknownMethod`. Null when it worked.
    pub fn errorName(self: *const Reply) ?[]const u8 {
        if (self.message.header.type != .error_reply) return null;
        return self.message.header.error_name;
    }

    /// The error's text, when the error reply has one (its first value, a string).
    pub fn errorMessage(self: *const Reply) ?[]const u8 {
        if (self.errorName() == null) return null;
        if (!std.mem.startsWith(u8, self.message.header.signature, "s")) return null;
        var d = self.bodyDecoder();
        return d.string() catch null;
    }

    pub fn bodyDecoder(self: *const Reply) Decoder {
        return self.message.bodyDecoder();
    }
};

/// `env_value` is `DBUS_SYSTEM_BUS_ADDRESS`, or null when it is not set. The caller reads it,
/// because the environment may not be safe to read here (see netwifi's root.zig).
pub fn openSystem(gpa: std.mem.Allocator, io: Io, env_value: ?[]const u8) OpenError!Connection {
    const path = try address.systemBusPath(env_value);
    return open(gpa, io, path.slice());
}

/// Opens the bus at the socket `path`: connect, auth, then `Hello`.
pub fn open(gpa: std.mem.Allocator, io: Io, path: []const u8) OpenError!Connection {
    const stream = try connectSocket(io, path);
    errdefer stream.close(io);

    const read_buf = try gpa.alloc(u8, buffer_len);
    errdefer gpa.free(read_buf);
    const write_buf = try gpa.alloc(u8, buffer_len);
    errdefer gpa.free(write_buf);

    var conn: Connection = .{
        .gpa = gpa,
        .io = io,
        .stream = stream,
        .read_buf = read_buf,
        .write_buf = write_buf,
        .reader = .init(io, stream, read_buf),
        .writer = stream.writer(io, write_buf),
        .guid = undefined,
        .unique_name = &.{},
    };
    conn.guid = try handshake(&conn.reader, &conn.writer);
    conn.unique_name = try conn.hello();
    return conn;
}

/// Sends the call and waits for its reply. Messages that are not the reply are dropped.
pub fn call(self: *Connection, c: Call, options: CallOptions) CallError!Reply {
    if (self.broken) {
        log.warn("{s}: the connection is broken by an earlier failure", .{c.member});
        return error.ConnectionLost;
    }
    const serial = self.nextSerial();
    try self.send(c, serial);

    self.reader.deadline = (Io.Timeout{ .duration = .{ .raw = options.timeout, .clock = .awake } }).toDeadline(self.io);
    defer self.reader.deadline = .none;
    while (true) {
        const bytes = try self.readMessage(c.member);
        errdefer self.gpa.free(bytes);
        const msg = message.decode(bytes) catch |err| {
            log.warn("{s}: bad message from the bus: {t}", .{ c.member, err });
            self.broken = true;
            return error.InvalidMessage;
        };
        if (isReplyTo(msg, serial)) return .{ .gpa = self.gpa, .bytes = bytes, .message = msg };
        log.debug("{s}: skipped a message ({t}, serial {d})", .{ c.member, msg.header.type, msg.header.serial });
        self.gpa.free(bytes);
    }
}

pub fn deinit(self: *Connection) void {
    self.stream.close(self.io);
    self.gpa.free(self.read_buf);
    self.gpa.free(self.write_buf);
    self.gpa.free(self.unique_name);
    self.* = undefined;
}

fn connectSocket(io: Io, path: []const u8) error{ BusMissing, ConnectFailed, Canceled }!Stream {
    const unix_address = Io.net.UnixAddress.init(path) catch {
        log.warn("bus socket path too long: {s}", .{path});
        return error.ConnectFailed;
    };
    return unix_address.connect(io) catch |err| switch (err) {
        error.Canceled => error.Canceled,
        error.FileNotFound, error.ConnectionRefused => {
            log.warn("no bus at {s} ({t})", .{ path, err });
            return error.BusMissing;
        },
        else => {
            log.warn("cannot connect to the bus at {s}: {t}", .{ path, err });
            return error.ConnectFailed;
        },
    };
}

/// The auth exchange over the socket. A read or write failure becomes the stream's own error.
fn handshake(reader: *SocketReader, writer: *Stream.Writer) (error{ AuthFailed, ConnectionLost } || Io.Cancelable)!auth.Guid {
    return auth.authenticate(&reader.interface, &writer.interface, std.os.linux.getuid()) catch |err| switch (err) {
        error.AuthFailed => error.AuthFailed,
        error.ReadFailed => authStreamFailed(reader.err.?),
        error.WriteFailed => authStreamFailed(writer.err.?),
    };
}

fn authStreamFailed(err: anyerror) error{ ConnectionLost, Canceled } {
    if (err == error.Canceled) return error.Canceled;
    log.warn("the bus connection failed during auth: {t}", .{err});
    return error.ConnectionLost;
}

/// Our unique name. The bus needs `Hello` before any other call.
fn hello(self: *Connection) OpenError![]u8 {
    var reply = try self.call(.{ .destination = bus_name, .path = bus_path, .interface = bus_name, .member = "Hello" }, .{});
    defer reply.deinit();
    if (reply.errorName()) |name| {
        log.warn("Hello failed: {s}", .{name});
        return error.HelloFailed;
    }
    if (!std.mem.eql(u8, reply.message.header.signature, "s")) {
        log.warn("Hello reply has the wrong type: {s}", .{reply.message.header.signature});
        return error.InvalidMessage;
    }
    var d = reply.bodyDecoder();
    return self.gpa.dupe(u8, d.string() catch unreachable); // decode checked the body
}

fn nextSerial(self: *Connection) u32 {
    // Serials must not be 0. A connection that sends 4 billion messages starts again at 1.
    self.serial = if (self.serial == std.math.maxInt(u32)) 1 else self.serial + 1;
    return self.serial;
}

fn send(self: *Connection, c: Call, serial: u32) CallError!void {
    const bytes = message.encode(self.gpa, .{
        .type = .method_call,
        .flags = c.flags,
        .serial = serial,
        .path = c.path,
        .interface = c.interface,
        .member = c.member,
        .destination = c.destination,
        .signature = c.signature,
    }, c.body) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidHeader, error.TooLong => {
            log.warn("{s}: not a valid call ({t})", .{ c.member, err });
            return error.InvalidCall;
        },
    };
    defer self.gpa.free(bytes);

    const w = &self.writer.interface;
    w.writeAll(bytes) catch return self.streamFailed(c.member, self.writer.err.?);
    w.flush() catch return self.streamFailed(c.member, self.writer.err.?);
}

/// One whole message, as bytes the caller frees.
fn readMessage(self: *Connection, member: []const u8) CallError![]u8 {
    const r = &self.reader.interface;
    const first = r.peek(message.fixed_header_len) catch |err| return self.readFailed(member, err);
    const len = message.totalLength(first[0..message.fixed_header_len]) catch |err| {
        log.warn("{s}: bad message header from the bus: {t}", .{ member, err });
        self.broken = true;
        return error.InvalidMessage;
    };
    return r.readAllocAll(self.gpa, len) catch |err| switch (err) {
        // The buffer is allocated before the read, so the stream is still whole.
        error.OutOfMemory => error.OutOfMemory,
        error.ReadFailed, error.EndOfStream => |e| self.readFailed(member, e),
    };
}

fn readFailed(self: *Connection, member: []const u8, err: error{ ReadFailed, EndOfStream }) CallError {
    if (err == error.EndOfStream) {
        log.warn("{s}: the bus closed the connection", .{member});
        self.broken = true;
        return error.ConnectionLost;
    }
    return self.streamFailed(member, self.reader.err.?);
}

/// Marks the connection broken, and gives the error for the stream's failure.
fn streamFailed(self: *Connection, member: []const u8, err: anyerror) CallError {
    self.broken = true;
    if (err == error.Canceled) return error.Canceled;
    if (err == error.Timeout) {
        log.warn("{s}: no reply in time", .{member});
        return error.Timeout;
    }
    log.warn("{s}: the bus connection failed: {t}", .{ member, err });
    return error.ConnectionLost;
}

fn isReplyTo(msg: message.Message, serial: u32) bool {
    const is_reply = msg.header.type == .method_return or msg.header.type == .error_reply;
    return is_reply and msg.header.reply_serial == serial;
}

// ---- tests on the real system bus (skipped without one) ----------------------------------------

const testing = std.testing;
const Encoder = @import("Encoder.zig");

/// The real system bus, or null when there is none (for example, in a build sandbox).
fn openRealBus() !?Connection {
    Io.Dir.accessAbsolute(testing.io, "/run/dbus/system_bus_socket", .{}) catch return null;
    return try openSystem(testing.allocator, testing.io, null);
}

test "real bus: open gives a unique name" {
    var conn = (try openRealBus()) orelse return error.SkipZigTest;
    defer conn.deinit();
    try testing.expect(conn.unique_name[0] == ':');
    for (conn.guid) |c| try testing.expect(std.ascii.isHex(c));
}

test "real bus: ListNames holds the bus itself" {
    var conn = (try openRealBus()) orelse return error.SkipZigTest;
    defer conn.deinit();
    var reply = try conn.call(.{ .destination = bus_name, .path = bus_path, .interface = bus_name, .member = "ListNames" }, .{});
    defer reply.deinit();
    try testing.expectEqual(null, reply.errorName());

    var d = reply.bodyDecoder();
    var list = try d.array();
    var found_bus = false;
    var found_us = false;
    while (try list.next()) |item| {
        const name = try item.string();
        found_bus = found_bus or std.mem.eql(u8, name, bus_name);
        found_us = found_us or std.mem.eql(u8, name, conn.unique_name);
    }
    try testing.expect(found_bus and found_us);
}

test "real bus: an unknown method gives a D-Bus error, and the connection still works" {
    var conn = (try openRealBus()) orelse return error.SkipZigTest;
    defer conn.deinit();
    var reply = try conn.call(.{ .destination = bus_name, .path = bus_path, .interface = bus_name, .member = "NoSuchMethod" }, .{});
    defer reply.deinit();
    try testing.expectEqualStrings("org.freedesktop.DBus.Error.UnknownMethod", reply.errorName().?);
    try testing.expect(reply.errorMessage().?.len > 0);

    var again = try conn.call(.{ .destination = bus_name, .path = bus_path, .interface = bus_name, .member = "GetId" }, .{});
    defer again.deinit();
    try testing.expectEqual(null, again.errorName());
    var d = again.bodyDecoder();
    try testing.expectEqual(32, (try d.string()).len); // the bus's GUID
}

// ---- tests on a fake bus -----------------------------------------------------------------------

const FakeBus = @import("FakeBus.zig");

/// A message from the bus to us. `reply_serial` null makes it a signal.
fn busMessage(serial: u32, reply_serial: ?u32, body_string: []const u8) ![]u8 {
    const gpa = testing.allocator;
    var body: std.ArrayList(u8) = .empty;
    defer body.deinit(gpa);
    var e = try Encoder.init(gpa, &body, "s");
    try e.string(body_string);
    try e.finish();
    var header: message.Header = .{ .type = .method_return, .serial = serial, .reply_serial = reply_serial, .sender = bus_name, .signature = "s" };
    if (reply_serial == null) {
        header.type = .signal;
        header.path = bus_path;
        header.interface = bus_name;
        header.member = "NameOwnerChanged";
    }
    return message.encode(gpa, header, body.items);
}

const ping: Call = .{ .destination = "org.example.Thing", .path = "/", .interface = "org.example.Thing", .member = "Ping" };

test "fake bus: a signal and another call's reply come first; they are skipped" {
    const gpa = testing.allocator;
    const signal = try busMessage(100, null, "signal");
    defer gpa.free(signal);
    const other = try busMessage(101, 99, "not ours");
    defer gpa.free(other);
    const ours = try busMessage(102, 2, "ours"); // serial 1 was Hello
    defer gpa.free(ours);

    const bus = try FakeBus.start(.{ .after_call = &.{ signal, other, ours } });
    defer bus.stop();
    var conn = try open(gpa, testing.io, bus.path());
    defer conn.deinit();
    try testing.expectEqualStrings(FakeBus.unique_name, conn.unique_name);

    var reply = try conn.call(ping, .{});
    defer reply.deinit();
    var d = reply.bodyDecoder();
    try testing.expectEqualStrings("ours", try d.string());
}

test "fake bus: no reply is a timeout, and the connection is then broken" {
    testing.log_level = .err; // the warnings are expected
    defer testing.log_level = .warn;
    const bus = try FakeBus.start(.{ .after_call = &.{} });
    defer bus.stop();
    var conn = try open(testing.allocator, testing.io, bus.path());
    defer conn.deinit();

    try testing.expectError(error.Timeout, conn.call(ping, .{ .timeout = .fromMilliseconds(50) }));
    try testing.expectError(error.ConnectionLost, conn.call(ping, .{}));
}

test "fake bus: the bus closes in the middle of a message" {
    testing.log_level = .err; // the warnings are expected
    defer testing.log_level = .warn;
    const ours = try busMessage(102, 2, "cut short");
    defer testing.allocator.free(ours);

    const bus = try FakeBus.start(.{ .after_call = &.{ours[0 .. ours.len / 2]}, .close = true });
    defer bus.stop();
    var conn = try open(testing.allocator, testing.io, bus.path());
    defer conn.deinit();
    try testing.expectError(error.ConnectionLost, conn.call(ping, .{}));
}

fn callPing(conn: *Connection) CallError!void {
    var reply = try conn.call(ping, .{ .timeout = .fromSeconds(10) });
    reply.deinit();
}

test "fake bus: a canceled call returns Canceled" {
    const bus = try FakeBus.start(.{ .after_call = &.{} });
    defer bus.stop();
    var conn = try open(testing.allocator, testing.io, bus.path());
    defer conn.deinit();

    var task = try testing.io.concurrent(callPing, .{&conn});
    try testing.expectError(error.Canceled, task.cancel(testing.io));
    try testing.expect(conn.broken);
}
