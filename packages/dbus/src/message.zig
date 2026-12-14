//! Whole messages: a fixed header, the header fields, padding to 8, then the body.
//!
//!     signature of the header: yyyyuua(yv)
//!     endian ('l'), type, flags, version (1), body length, serial, header fields
//!
//! The first 16 bytes give the whole length (`totalLength`), so a reader knows how much to read.
//! Errors are not logged here: the step that read or sends the bytes logs them.
const std = @import("std");
const signature = @import("signature.zig");
const names = @import("names.zig");
const Encoder = @import("Encoder.zig");
const Decoder = @import("Decoder.zig");

/// The spec's limit on a whole message.
pub const max_message_len = 128 * 1024 * 1024;
/// Enough bytes for `totalLength`.
pub const fixed_header_len = 16;

const header_signature = "yyyyuua(yv)";

pub const Type = enum(u8) {
    method_call = 1,
    method_return = 2,
    error_reply = 3,
    signal = 4,
    /// The spec says to ignore types we do not know.
    _,
};

pub const Flags = packed struct(u8) {
    no_reply_expected: bool = false,
    no_auto_start: bool = false,
    allow_interactive_authorization: bool = false,
    _unused: u5 = 0,
};

pub const Header = struct {
    type: Type,
    flags: Flags = .{},
    /// Not zero. The sender picks it; a reply names it in `reply_serial`.
    serial: u32,
    path: ?[]const u8 = null,
    interface: ?[]const u8 = null,
    member: ?[]const u8 = null,
    error_name: ?[]const u8 = null,
    reply_serial: ?u32 = null,
    destination: ?[]const u8 = null,
    sender: ?[]const u8 = null,
    /// The body's signature. Empty when there is no body.
    signature: []const u8 = "",
};

/// A decoded message. Its strings and body are slices into the bytes it was decoded from.
pub const Message = struct {
    header: Header,
    body: []const u8,

    /// A decoder for the body. The body was checked against its signature by `decode`.
    pub fn bodyDecoder(self: *const Message) Decoder {
        return Decoder.init(self.body, self.header.signature) catch unreachable;
    }
};

pub const EncodeError = error{
    /// A required header field is missing, or a field or the body's signature is not valid.
    InvalidHeader,
    /// The message would be over `max_message_len`.
    TooLong,
} || std.mem.Allocator.Error;

pub const DecodeError = error{
    /// Big-endian messages are valid D-Bus, but we only read little-endian.
    UnsupportedEndian,
    /// The bytes break the format.
    InvalidMessage,
};

/// The codes of the header fields, from the spec.
const Field = enum(u8) {
    path = 1,
    interface = 2,
    member = 3,
    error_name = 4,
    reply_serial = 5,
    destination = 6,
    sender = 7,
    signature = 8,
    unix_fds = 9,
    _,
};

/// The whole message as bytes. `body` must be encoded for `header.signature`, from offset 0.
/// The caller frees the bytes.
pub fn encode(gpa: std.mem.Allocator, header: Header, body: []const u8) EncodeError![]u8 {
    if (!isValidHeader(header)) return error.InvalidHeader;
    if (body.len > max_message_len) return error.TooLong;

    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    encodeHeader(gpa, &out, header, @intCast(body.len)) catch |err| return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.TooLong => error.TooLong,
        // isValidHeader checked every value the encoder checks.
        error.SignatureMismatch, error.InvalidValue => unreachable,
    };
    try out.appendNTimes(gpa, 0, std.mem.alignForward(usize, out.items.len, 8) - out.items.len);
    if (out.items.len + body.len > max_message_len) return error.TooLong;
    try out.appendSlice(gpa, body);
    return out.toOwnedSlice(gpa);
}

/// The length of the whole message, from its first 16 bytes.
pub fn totalLength(first: *const [fixed_header_len]u8) DecodeError!usize {
    switch (first[0]) {
        'l' => {},
        'B' => return error.UnsupportedEndian,
        else => return error.InvalidMessage,
    }
    if (first[3] != 1) return error.InvalidMessage;
    const body_len = std.mem.readInt(u32, first[4..8], .little);
    const fields_len = std.mem.readInt(u32, first[12..16], .little);
    if (fields_len > Encoder.max_array_len) return error.InvalidMessage;
    const total = std.mem.alignForward(usize, fixed_header_len + fields_len, 8) + body_len;
    if (total > max_message_len) return error.InvalidMessage;
    return total;
}

/// The message in `bytes`, which must be exactly one whole message. Checks the header and the
/// body against its signature.
pub fn decode(bytes: []const u8) DecodeError!Message {
    if (bytes.len < fixed_header_len) return error.InvalidMessage;
    if (try totalLength(bytes[0..fixed_header_len]) != bytes.len) return error.InvalidMessage;

    const fields_len = std.mem.readInt(u32, bytes[12..16], .little);
    const fields_end = fixed_header_len + fields_len;
    const header = decodeHeader(bytes[0..fields_end]) catch return error.InvalidMessage;
    if (!isValidHeader(header)) return error.InvalidMessage;

    const body_start = std.mem.alignForward(usize, fields_end, 8);
    for (bytes[fields_end..body_start]) |b| if (b != 0) return error.InvalidMessage;
    const body = bytes[body_start..];
    try checkBody(body, header.signature);
    return .{ .header = header, .body = body };
}

/// Required fields for each type, and valid names, paths and signature.
fn isValidHeader(h: Header) bool {
    if (h.serial == 0) return false;
    if (h.reply_serial) |s| if (s == 0) return false;
    switch (h.type) {
        .method_call => if (h.path == null or h.member == null) return false,
        .method_return => if (h.reply_serial == null) return false,
        .error_reply => if (h.error_name == null or h.reply_serial == null) return false,
        .signal => if (h.path == null or h.interface == null or h.member == null) return false,
        _ => {},
    }
    if (h.path) |v| if (!names.isObjectPath(v)) return false;
    if (h.interface) |v| if (!names.isInterface(v)) return false;
    if (h.member) |v| if (!names.isMember(v)) return false;
    if (h.error_name) |v| if (!names.isInterface(v)) return false;
    if (h.destination) |v| if (!names.isBusName(v)) return false;
    if (h.sender) |v| if (!names.isBusName(v)) return false;
    signature.validate(h.signature) catch return false;
    return true;
}

fn encodeHeader(gpa: std.mem.Allocator, out: *std.ArrayList(u8), h: Header, body_len: u32) Encoder.Error!void {
    var e = Encoder.init(gpa, out, header_signature) catch unreachable;
    try e.byte('l');
    try e.byte(@backingInt(h.type));
    try e.byte(@bitCast(h.flags));
    try e.byte(1);
    try e.uint32(body_len);
    try e.uint32(h.serial);

    var fields = try e.beginArray();
    if (h.path) |v| try putField(&fields, .path, "o", .{ .text = v });
    if (h.interface) |v| try putField(&fields, .interface, "s", .{ .text = v });
    if (h.member) |v| try putField(&fields, .member, "s", .{ .text = v });
    if (h.error_name) |v| try putField(&fields, .error_name, "s", .{ .text = v });
    if (h.reply_serial) |v| try putField(&fields, .reply_serial, "u", .{ .number = v });
    if (h.destination) |v| try putField(&fields, .destination, "s", .{ .text = v });
    if (h.sender) |v| try putField(&fields, .sender, "s", .{ .text = v });
    if (h.signature.len > 0) try putField(&fields, .signature, "g", .{ .text = h.signature });
    try fields.end();
    try e.finish();
}

const FieldValue = union(enum) { text: []const u8, number: u32 };

/// One `(yv)` entry: the field's code, then its value in a variant of type `sig`.
fn putField(fields: *Encoder.Array, code: Field, comptime sig: []const u8, value: FieldValue) Encoder.Error!void {
    const entry = try fields.next();
    try entry.byte(@backingInt(code));
    var v = try entry.beginVariant(sig);
    switch (sig[0]) {
        'o' => try v.objectPath(value.text),
        's' => try v.string(value.text),
        'g' => try v.typeSignature(value.text),
        'u' => try v.uint32(value.number),
        else => comptime unreachable,
    }
    try v.finish();
}

/// The fixed part and the fields. `bytes` ends where the fields end.
fn decodeHeader(bytes: []const u8) Decoder.Error!Header {
    var d = Decoder.init(bytes, header_signature) catch unreachable;
    _ = try d.byte(); // endian: checked by totalLength
    var h: Header = .{ .type = @fromBackingInt(@intCast(try d.byte())), .flags = @bitCast(try d.byte()), .serial = 0 };
    _ = try d.byte(); // version: checked by totalLength
    _ = try d.uint32(); // body length: checked by totalLength
    h.serial = try d.uint32();

    var fields = try d.array();
    while (try fields.next()) |entry| {
        const code: Field = @fromBackingInt(@intCast(try entry.byte()));
        var v = try entry.variant();
        try readField(&h, code, &v);
    }
    if (d.pos != bytes.len) return error.InvalidMessage;
    return h;
}

/// Stores the field in `h`. A known field with the wrong type is an error; an unknown field is
/// skipped, as the spec says.
fn readField(h: *Header, code: Field, v: *Decoder) Decoder.Error!void {
    const value_type = v.nextType().?;
    const want: []const u8 = switch (code) {
        .path => "o",
        .interface, .member, .error_name, .destination, .sender => "s",
        .reply_serial, .unix_fds => "u",
        .signature => "g",
        _ => return,
    };
    if (!std.mem.eql(u8, value_type, want)) return error.InvalidMessage;
    switch (code) {
        .path => h.path = try v.objectPath(),
        .interface => h.interface = try v.string(),
        .member => h.member = try v.string(),
        .error_name => h.error_name = try v.string(),
        .reply_serial => h.reply_serial = try v.uint32(),
        .destination => h.destination = try v.string(),
        .sender => h.sender = try v.string(),
        .signature => h.signature = try v.typeSignature(),
        // We never ask for Unix file descriptors, so a message must not carry any.
        .unix_fds => if (try v.uint32() != 0) return error.InvalidMessage,
        _ => unreachable,
    }
}

/// The body must hold exactly the values its signature names.
fn checkBody(body: []const u8, sig: []const u8) DecodeError!void {
    var d = Decoder.init(body, sig) catch return error.InvalidMessage;
    d.skipRest() catch return error.InvalidMessage;
    if (d.pos != body.len) return error.InvalidMessage;
}

const testing = std.testing;

const hello: Header = .{
    .type = .method_call,
    .serial = 1,
    .path = "/org/freedesktop/DBus",
    .interface = "org.freedesktop.DBus",
    .member = "Hello",
    .destination = "org.freedesktop.DBus",
};

test "round trip: a method call with no body" {
    const bytes = try encode(testing.allocator, hello, "");
    defer testing.allocator.free(bytes);
    try testing.expectEqual(0, bytes.len % 8);
    try testing.expectEqual(bytes.len, try totalLength(bytes[0..fixed_header_len]));

    const m = try decode(bytes);
    try testing.expectEqual(.method_call, m.header.type);
    try testing.expectEqual(1, m.header.serial);
    try testing.expectEqualStrings("/org/freedesktop/DBus", m.header.path.?);
    try testing.expectEqualStrings("org.freedesktop.DBus", m.header.interface.?);
    try testing.expectEqualStrings("Hello", m.header.member.?);
    try testing.expectEqualStrings("org.freedesktop.DBus", m.header.destination.?);
    try testing.expectEqual(null, m.header.sender);
    try testing.expectEqualStrings("", m.header.signature);
    try testing.expectEqual(0, m.body.len);
}

/// An error reply with every string field, flags, and a body `su`.
fn encodeErrorReply(gpa: std.mem.Allocator) ![]u8 {
    var body: std.ArrayList(u8) = .empty;
    defer body.deinit(gpa);
    var e = try Encoder.init(gpa, &body, "su");
    try e.string("no such thing");
    try e.uint32(7);
    try e.finish();
    return encode(gpa, .{
        .type = .error_reply,
        .flags = .{ .no_reply_expected = true },
        .serial = 9,
        .path = "/a/b",
        .interface = "x.y",
        .member = "M",
        .error_name = "org.freedesktop.DBus.Error.Failed",
        .reply_serial = 3,
        .destination = ":1.5",
        .sender = "org.example.Thing",
        .signature = "su",
    }, body.items);
}

test "round trip: every header field, and a body" {
    const bytes = try encodeErrorReply(testing.allocator);
    defer testing.allocator.free(bytes);

    const m = try decode(bytes);
    try testing.expectEqual(.error_reply, m.header.type);
    try testing.expect(m.header.flags.no_reply_expected);
    try testing.expectEqual(9, m.header.serial);
    try testing.expectEqualStrings("/a/b", m.header.path.?);
    try testing.expectEqualStrings("x.y", m.header.interface.?);
    try testing.expectEqualStrings("M", m.header.member.?);
    try testing.expectEqualStrings("org.freedesktop.DBus.Error.Failed", m.header.error_name.?);
    try testing.expectEqual(3, m.header.reply_serial.?);
    try testing.expectEqualStrings(":1.5", m.header.destination.?);
    try testing.expectEqualStrings("org.example.Thing", m.header.sender.?);
    try testing.expectEqualStrings("su", m.header.signature);

    var d = m.bodyDecoder();
    try testing.expectEqualStrings("no such thing", try d.string());
    try testing.expectEqual(7, try d.uint32());
}

test "encode: missing or bad header fields are errors" {
    const gpa = testing.allocator;
    try testing.expectError(error.InvalidHeader, encode(gpa, .{ .type = .method_call, .serial = 1, .path = "/a" }, ""));
    try testing.expectError(error.InvalidHeader, encode(gpa, .{ .type = .method_return, .serial = 1 }, ""));
    try testing.expectError(error.InvalidHeader, encode(gpa, .{ .type = .signal, .serial = 1, .path = "/a", .member = "M" }, ""));
    var bad = hello;
    bad.serial = 0;
    try testing.expectError(error.InvalidHeader, encode(gpa, bad, ""));
    bad = hello;
    bad.path = "/a/";
    try testing.expectError(error.InvalidHeader, encode(gpa, bad, ""));
    bad = hello;
    bad.member = "a.b";
    try testing.expectError(error.InvalidHeader, encode(gpa, bad, ""));
    bad = hello;
    bad.signature = "a";
    try testing.expectError(error.InvalidHeader, encode(gpa, bad, ""));
}

test "totalLength: endian, version and limits" {
    var first: [fixed_header_len]u8 = .{ 'l', 1, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0 };
    try testing.expectEqual(16, try totalLength(&first));
    first[0] = 'B';
    try testing.expectError(error.UnsupportedEndian, totalLength(&first));
    first[0] = 'x';
    try testing.expectError(error.InvalidMessage, totalLength(&first));
    first[0] = 'l';
    first[3] = 2;
    try testing.expectError(error.InvalidMessage, totalLength(&first));
    first[3] = 1;
    first[7] = 0x10; // body of 256 MiB
    try testing.expectError(error.InvalidMessage, totalLength(&first));
}

test "decode: bad messages are errors" {
    const gpa = testing.allocator;
    const bytes = try encodeErrorReply(gpa);
    defer gpa.free(bytes);

    // Too short, too long, or cut.
    try testing.expectError(error.InvalidMessage, decode(bytes[0..10]));
    try testing.expectError(error.InvalidMessage, decode(bytes[0 .. bytes.len - 1]));
    const longer = try std.mem.concat(gpa, u8, &.{ bytes, "x" });
    defer gpa.free(longer);
    try testing.expectError(error.InvalidMessage, decode(longer));

    // A body that does not match its signature: the `u` at the end becomes too short.
    const copy = try gpa.dupe(u8, bytes);
    defer gpa.free(copy);
    std.mem.writeInt(u32, copy[4..8], std.mem.readInt(u32, copy[4..8], .little) - 1, .little);
    try testing.expectError(error.InvalidMessage, decode(copy[0 .. copy.len - 1]));
}

test "decode: an unknown header field is skipped" {
    const gpa = testing.allocator;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    var e = try Encoder.init(gpa, &out, header_signature);
    for ("l\x02\x00\x01") |b| try e.byte(b);
    try e.uint32(0);
    try e.uint32(4);
    var fields = try e.beginArray();
    try putField(&fields, .reply_serial, "u", .{ .number = 1 });
    try putField(&fields, @fromBackingInt(@intCast(200)), "s", .{ .text = "future" });
    try fields.end();
    try e.finish();
    try out.appendNTimes(gpa, 0, std.mem.alignForward(usize, out.items.len, 8) - out.items.len);

    const m = try decode(out.items);
    try testing.expectEqual(.method_return, m.header.type);
    try testing.expectEqual(1, m.header.reply_serial.?);
}

test "decode: random changes to a good message never crash" {
    const gpa = testing.allocator;
    const good = try encodeErrorReply(gpa);
    defer gpa.free(good);
    const buf = try gpa.alloc(u8, good.len);
    defer gpa.free(buf);

    var prng: std.Random.DefaultPrng = .init(0x5eed);
    const random = prng.random();
    for (0..20_000) |_| {
        @memcpy(buf, good);
        for (0..random.intRangeAtMost(usize, 1, 4)) |_| buf[random.uintLessThan(usize, buf.len)] = random.int(u8);
        const len = if (random.boolean()) buf.len else random.uintLessThan(usize, buf.len);
        if (decode(buf[0..len])) |m| {
            var d = m.bodyDecoder();
            d.skipRest() catch return error.TestUnexpectedResult; // decode checked the body
        } else |_| {}
    }
}

test "decode: random bytes never crash" {
    var prng: std.Random.DefaultPrng = .init(0xb17e5);
    const random = prng.random();
    var buf: [256]u8 = undefined;
    for (0..20_000) |_| {
        random.bytes(&buf);
        // A plausible fixed header, so the rest gets parsed.
        buf[0] = 'l';
        buf[3] = 1;
        std.mem.writeInt(u32, buf[4..8], random.uintLessThan(u32, 64), .little);
        std.mem.writeInt(u32, buf[12..16], random.uintLessThan(u32, 128), .little);
        const len = totalLength(buf[0..fixed_header_len]) catch continue;
        if (len <= buf.len) _ = decode(buf[0..len]) catch {};
    }
}

// Real messages, saved by `zig build capture` (tools/capture.zig). The checks hold on any
// machine, so the files can be captured again.

test "decode: a real Hello reply" {
    const m = try decode(@embedFile("testdata/hello_reply.bin"));
    try testing.expectEqual(.method_return, m.header.type);
    try testing.expectEqual(1, m.header.reply_serial.?);
    try testing.expectEqualStrings("org.freedesktop.DBus", m.header.sender.?);
    try testing.expectEqualStrings("s", m.header.signature);

    // The body is our unique name, which the reply is also sent to.
    var d = m.bodyDecoder();
    const name = try d.string();
    try testing.expect(name[0] == ':' and names.isBusName(name));
    try testing.expectEqualStrings(name, m.header.destination.?);
}

test "decode: a real NameAcquired signal" {
    const m = try decode(@embedFile("testdata/name_acquired.bin"));
    try testing.expectEqual(.signal, m.header.type);
    try testing.expectEqualStrings("org.freedesktop.DBus", m.header.interface.?);
    try testing.expectEqualStrings("NameAcquired", m.header.member.?);
    var d = m.bodyDecoder();
    try testing.expect(names.isBusName(try d.string()));
}

test "decode: a real GetAll reply from NetworkManager" {
    const m = try decode(@embedFile("testdata/nm_get_all_reply.bin"));
    try testing.expectEqual(.method_return, m.header.type);
    try testing.expectEqual(2, m.header.reply_serial.?);
    try testing.expectEqualStrings("a{sv}", m.header.signature);

    var d = m.bodyDecoder();
    var props = try d.array();
    var found: usize = 0;
    while (try props.next()) |entry| {
        const key = try entry.string();
        var v = try entry.variant();
        if (std.mem.eql(u8, key, "Version")) {
            try testing.expect((try v.string()).len > 0);
            found += 1;
        } else if (std.mem.eql(u8, key, "WirelessEnabled")) {
            _ = try v.boolean();
            found += 1;
        } else if (std.mem.eql(u8, key, "State")) {
            _ = try v.uint32();
            found += 1;
        } else if (std.mem.eql(u8, key, "Devices")) {
            var devices = try v.array();
            while (try devices.next()) |device| _ = try device.objectPath();
            found += 1;
        }
    }
    try testing.expectEqual(4, found);
    try testing.expect(d.done());
}
