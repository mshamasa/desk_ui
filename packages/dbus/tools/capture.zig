//! Saves real messages from the system bus as test data for message.zig.
//!
//!     zig build capture                (in packages/dbus) → src/testdata/*.bin
//!     zig build capture -Dcapture-dir=<dir>   → <dir>/*.bin (a relative <dir> is from packages/dbus)
//!
//! It sends `Hello`, then NetworkManager's `Properties.GetAll` on its root object. Both only read:
//! nothing on the system changes. It needs no root: the bus sends the replies to us.
//!
//! Check the files before you commit them (it prints what they hold). The GetAll reply holds your
//! NetworkManager version, device paths and settings such as the connectivity-check URL.
const std = @import("std");
const Io = std.Io;
const dbus = @import("dbus");

const log = std.log.scoped(.capture);

/// A message we sent, and what came back before its reply.
const Exchange = struct {
    gpa: std.mem.Allocator,
    reply: []u8,
    /// The first signal that came while we waited, if any (after Hello: NameAcquired).
    signal: ?[]u8,

    fn deinit(self: *Exchange) void {
        self.gpa.free(self.reply);
        if (self.signal) |s| self.gpa.free(s);
        self.* = undefined;
    }
};

const nm_name = "org.freedesktop.NetworkManager";

pub fn main(init: std.process.Init) !u8 {
    const gpa = init.gpa;
    const io = init.io;

    const out_path = outDirPath(init.minimal.args) orelse {
        log.err("usage: dbus-capture <output dir>", .{});
        return 2;
    };
    var out_dir = Io.Dir.cwd().createDirPathOpen(io, out_path, .{}) catch |err| {
        log.err("cannot open {s}: {t}", .{ out_path, err });
        return 1;
    };
    defer out_dir.close(io);

    var conn = dbus.Connection.openSystem(gpa, io, init.environ_map.get("DBUS_SYSTEM_BUS_ADDRESS")) catch return 1;
    defer conn.deinit();

    var hello = try call(gpa, &conn, helloHeader(), "");
    defer hello.deinit();
    var get_all_body = try getAllBody(gpa);
    defer get_all_body.deinit(gpa);
    var get_all = try call(gpa, &conn, getAllHeader(), get_all_body.items);
    defer get_all.deinit();

    try save(io, out_dir, "hello_reply.bin", hello.reply);
    if (hello.signal orelse get_all.signal) |s| try save(io, out_dir, "name_acquired.bin", s);
    try save(io, out_dir, "nm_get_all_reply.bin", get_all.reply);

    std.debug.print("\nSaved in {s}. What nm_get_all_reply.bin holds:\n", .{out_path});
    try printProperties(get_all.reply);
    return 0;
}

/// The last argument: the build step gives src/testdata, or the `-Dcapture-dir` value.
fn outDirPath(args: std.process.Args) ?[]const u8 {
    var it = args.iterate();
    _ = it.skip();
    var last: ?[]const u8 = null;
    while (it.next()) |arg| last = arg;
    return last;
}

fn helloHeader() dbus.message.Header {
    return .{
        .type = .method_call,
        .serial = 1,
        .path = "/org/freedesktop/DBus",
        .interface = "org.freedesktop.DBus",
        .member = "Hello",
        .destination = "org.freedesktop.DBus",
    };
}

fn getAllHeader() dbus.message.Header {
    return .{
        .type = .method_call,
        .serial = 2,
        .path = "/org/freedesktop/NetworkManager",
        .interface = "org.freedesktop.DBus.Properties",
        .member = "GetAll",
        .destination = nm_name,
        .signature = "s",
    };
}

/// GetAll's one argument: the interface whose properties we want.
fn getAllBody(gpa: std.mem.Allocator) !std.ArrayList(u8) {
    var body: std.ArrayList(u8) = .empty;
    errdefer body.deinit(gpa);
    var e = try dbus.Encoder.init(gpa, &body, "s");
    try e.string(nm_name);
    try e.finish();
    return body;
}

/// Sends the call, then reads messages until its reply. Step 1.3 replaces this with the real
/// call API; this is only enough for a tool that makes two calls.
fn call(gpa: std.mem.Allocator, conn: *dbus.Connection, header: dbus.message.Header, body: []const u8) !Exchange {
    const bytes = try dbus.message.encode(gpa, header, body);
    defer gpa.free(bytes);
    const w = &conn.writer.interface;
    try w.writeAll(bytes);
    try w.flush();

    var signal: ?[]u8 = null;
    errdefer if (signal) |s| gpa.free(s);
    while (true) {
        const msg_bytes = try readMessage(gpa, conn);
        const msg = dbus.message.decode(msg_bytes) catch |err| {
            log.err("bad message from the bus: {t}", .{err});
            gpa.free(msg_bytes);
            return err;
        };
        if (msg.header.reply_serial == header.serial) {
            if (msg.header.type == .error_reply) {
                log.err("{s} failed: {s}", .{ header.member.?, msg.header.error_name.? });
                gpa.free(msg_bytes);
                return error.CallFailed;
            }
            return .{ .gpa = gpa, .reply = msg_bytes, .signal = signal };
        }
        if (msg.header.type == .signal and signal == null) signal = msg_bytes else gpa.free(msg_bytes);
    }
}

/// One whole message, as bytes the caller frees.
fn readMessage(gpa: std.mem.Allocator, conn: *dbus.Connection) ![]u8 {
    const r = &conn.reader.interface;
    const first = try r.peek(dbus.message.fixed_header_len);
    const len = try dbus.message.totalLength(first[0..dbus.message.fixed_header_len]);
    return r.readAllocAll(gpa, len);
}

fn save(io: Io, dir: Io.Dir, name: []const u8, bytes: []const u8) !void {
    try dir.writeFile(io, .{ .sub_path = name, .data = bytes });
    std.debug.print("{s}: {d} bytes\n", .{ name, bytes.len });
}

/// Each property's name, type, and a short form of its value, so you can check the file.
fn printProperties(reply: []const u8) !void {
    const msg = try dbus.message.decode(reply);
    var d = msg.bodyDecoder();
    var props = try d.array();
    while (try props.next()) |entry| {
        const key = try entry.string();
        var v = try entry.variant();
        const value_type = v.nextType().?;
        std.debug.print("  {s} ({s}): ", .{ key, value_type });
        try printValue(&v, value_type);
        std.debug.print("\n", .{});
    }
}

fn printValue(v: *dbus.Decoder, value_type: []const u8) !void {
    switch (value_type[0]) {
        's' => std.debug.print("\"{s}\"", .{try v.string()}),
        'o' => std.debug.print("{s}", .{try v.objectPath()}),
        'b' => std.debug.print("{}", .{try v.boolean()}),
        'u' => std.debug.print("{d}", .{try v.uint32()}),
        'i' => std.debug.print("{d}", .{try v.int32()}),
        'a' => {
            var items = try v.array();
            var n: usize = 0;
            std.debug.print("[", .{});
            while (try items.next()) |item| : (n += 1) {
                if (n > 0) std.debug.print(", ", .{});
                try printValue(item, value_type[1..]);
            }
            std.debug.print("]", .{});
        },
        else => {
            std.debug.print("…", .{});
            try v.skip();
        },
    }
}
