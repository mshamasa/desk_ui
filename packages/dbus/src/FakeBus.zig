//! A fake bus for tests: a Unix socket in a temp dir, served by a task of `testing.io`.
//!
//! It answers the auth and `Hello` (with `unique_name`). When the next call comes, it sends the
//! messages in `Script.after_call`, as they are. Then it closes the connection, or keeps it open
//! until the client closes it.
const FakeBus = @This();

const std = @import("std");
const Io = std.Io;
const testing = std.testing;
const message = @import("message.zig");
const Encoder = @import("Encoder.zig");

/// The name the fake bus gives the client in its reply to `Hello`.
pub const unique_name = ":1.7";
const guid = "0123456789abcdef0123456789abcdef";

tmp: testing.TmpDir,
path_buf: [Io.net.UnixAddress.max_len]u8,
path_len: usize,
server: Io.net.Server,
task: Io.Future(anyerror!void),

pub const Script = struct {
    /// Bytes to send when the first call after `Hello` comes.
    after_call: []const []const u8,
    /// Close the connection after them. Otherwise keep it open until the client closes it.
    close: bool = false,
};

/// Listens, and starts serving one client. `script` must stay valid until `stop`.
pub fn start(script: Script) !*FakeBus {
    const io = testing.io;
    const bus = try testing.allocator.create(FakeBus);
    errdefer testing.allocator.destroy(bus);

    bus.tmp = testing.tmpDir(.{});
    errdefer bus.tmp.cleanup();
    var dir_buf: [Io.Dir.max_path_bytes]u8 = undefined;
    const dir_len = try bus.tmp.dir.realPath(io, &dir_buf);
    const socket_path = try std.fmt.bufPrint(&bus.path_buf, "{s}/bus", .{dir_buf[0..dir_len]});
    bus.path_len = socket_path.len;

    const unix_address = try Io.net.UnixAddress.init(socket_path);
    bus.server = try unix_address.listen(io, .{});
    errdefer bus.server.deinit(io);
    bus.task = try io.concurrent(serve, .{ io, &bus.server, script });
    return bus;
}

pub fn path(self: *const FakeBus) []const u8 {
    return self.path_buf[0..self.path_len];
}

/// Stops the task (it may still wait for a client or a call), and removes the socket.
pub fn stop(self: *FakeBus) void {
    // The task's errors are not the test's: a client that stops early ends the task with one.
    self.task.cancel(testing.io) catch {};
    self.server.deinit(testing.io);
    self.tmp.cleanup();
    testing.allocator.destroy(self);
}

fn serve(io: Io, server: *Io.net.Server, script: Script) anyerror!void {
    const stream = try server.accept(io);
    defer stream.close(io);
    var read_buf: [4096]u8 = undefined;
    var write_buf: [4096]u8 = undefined;
    var stream_reader = stream.reader(io, &read_buf);
    var stream_writer = stream.writer(io, &write_buf);
    const r = &stream_reader.interface;
    const w = &stream_writer.interface;

    try answerAuth(r, w);
    try sendHelloReply(w, try readCallSerial(r));
    _ = try readCallSerial(r);
    for (script.after_call) |bytes| try w.writeAll(bytes);
    try w.flush();
    if (script.close) return;
    _ = r.discardRemaining() catch {};
}

fn answerAuth(r: *Io.Reader, w: *Io.Writer) !void {
    if (try r.takeByte() != 0) return error.BadAuth;
    if (!std.mem.startsWith(u8, try r.takeDelimiterInclusive('\n'), "AUTH EXTERNAL ")) return error.BadAuth;
    try w.writeAll("OK " ++ guid ++ "\r\n");
    try w.flush();
    if (!std.mem.eql(u8, try r.takeDelimiterInclusive('\n'), "BEGIN\r\n")) return error.BadAuth;
}

/// Reads one method call; gives its serial.
fn readCallSerial(r: *Io.Reader) !u32 {
    const first = try r.peek(message.fixed_header_len);
    const len = try message.totalLength(first[0..message.fixed_header_len]);
    const msg = try message.decode(try r.take(len));
    if (msg.header.type != .method_call) return error.NotACall;
    return msg.header.serial;
}

fn sendHelloReply(w: *Io.Writer, hello_serial: u32) !void {
    const gpa = testing.allocator;
    var body: std.ArrayList(u8) = .empty;
    defer body.deinit(gpa);
    var e = try Encoder.init(gpa, &body, "s");
    try e.string(unique_name);
    try e.finish();
    const bytes = try message.encode(gpa, .{
        .type = .method_return,
        .serial = 1,
        .reply_serial = hello_serial,
        .sender = "org.freedesktop.DBus",
        .destination = unique_name,
        .signature = "s",
    }, body.items);
    defer gpa.free(bytes);
    try w.writeAll(bytes);
    try w.flush();
}
