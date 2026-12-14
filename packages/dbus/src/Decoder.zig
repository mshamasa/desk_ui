//! Reads values in the D-Bus wire format (little-endian). Each read is checked against the
//! signature, and every byte is treated as hostile: bounds, padding, nul bytes, UTF-8, lengths
//! and nesting depth are all checked.
//!
//! Strings come back as slices into the bytes; nothing is allocated. Errors are not logged here:
//! the step that read the bytes logs them.
//!
//! Padding is counted from the start of `bytes`: give it a whole message, or a body (which starts
//! on an 8-byte boundary in its message, so the padding is the same).
const Decoder = @This();

const std = @import("std");
const signature = @import("signature.zig");
const names = @import("names.zig");
const Encoder = @import("Encoder.zig");

/// The spec's limit on containers inside containers, variants included.
pub const max_depth = 64;

bytes: []const u8,
/// The next byte to read.
pos: usize = 0,
/// Reads stop here: the end of `bytes`, or of the element or value this decoder is for.
end: usize,
/// What this decoder reads: a body's signature, or the inside of a container.
sig: []const u8,
/// The next type to read, as an index into `sig`.
sig_pos: usize = 0,
/// How many containers are around this decoder.
depth: u8 = 0,

pub const Error = error{
    /// The read is not the next type in the signature, or the signature has no next type.
    SignatureMismatch,
    /// The bytes break the format.
    InvalidMessage,
};

pub fn init(bytes: []const u8, sig: []const u8) signature.Error!Decoder {
    try signature.validate(sig);
    return .{ .bytes = bytes, .end = bytes.len, .sig = sig };
}

/// True when every type in the signature was read.
pub fn done(self: *const Decoder) bool {
    return self.sig_pos == self.sig.len;
}

/// The type of the next value, for example `s` or `a{sv}`.
pub fn nextType(self: *const Decoder) ?[]const u8 {
    if (self.done()) return null;
    return self.containerSig(0);
}

pub fn byte(self: *Decoder) Error!u8 {
    try self.expect('y');
    return (try self.take(1))[0];
}

pub fn boolean(self: *Decoder) Error!bool {
    const v = try self.fixed('b', u32);
    if (v > 1) return error.InvalidMessage;
    return v == 1;
}

pub fn int16(self: *Decoder) Error!i16 {
    return self.fixed('n', i16);
}

pub fn uint16(self: *Decoder) Error!u16 {
    return self.fixed('q', u16);
}

pub fn int32(self: *Decoder) Error!i32 {
    return self.fixed('i', i32);
}

pub fn uint32(self: *Decoder) Error!u32 {
    return self.fixed('u', u32);
}

pub fn int64(self: *Decoder) Error!i64 {
    return self.fixed('x', i64);
}

pub fn uint64(self: *Decoder) Error!u64 {
    return self.fixed('t', u64);
}

pub fn double(self: *Decoder) Error!f64 {
    return @bitCast(try self.fixed('d', u64));
}

pub fn string(self: *Decoder) Error![]const u8 {
    try self.expect('s');
    return self.stringBody();
}

pub fn objectPath(self: *Decoder) Error![]const u8 {
    try self.expect('o');
    const v = try self.stringBody();
    if (!names.isObjectPath(v)) return error.InvalidMessage;
    return v;
}

/// A value of type `g`: a signature, sent as data.
pub fn typeSignature(self: *Decoder) Error![]const u8 {
    try self.expect('g');
    return self.signatureBody();
}

/// An array being read. `next` gives each element.
pub const Array = struct {
    /// Walks the elements.
    cursor: Decoder,
    /// The element's signature, for example `{sv}` or `s`.
    elem_sig: []const u8,
    /// The decoder `next` gave last.
    current: Decoder = undefined,

    /// The decoder for the next element, or null after the last. A struct or dict entry is
    /// already open: read its fields. Fields you do not read are skipped.
    pub fn next(self: *Array) Error!?*Decoder {
        if (self.cursor.pos == self.cursor.end) return null;
        self.cursor.sig_pos = 0;
        if (self.elem_sig[0] == '(' or self.elem_sig[0] == '{') {
            self.current = try self.cursor.openStruct();
        } else {
            self.current = self.cursor;
            try self.cursor.skipValue();
            self.current.end = self.cursor.pos;
        }
        return &self.current;
    }
};

pub fn array(self: *Decoder) Error!Array {
    if (!self.at('a')) return error.SignatureMismatch;
    const elem_sig = self.containerSig(1);
    self.sig_pos += 1 + elem_sig.len;
    if (self.depth == max_depth) return error.InvalidMessage;

    try self.alignTo(4);
    const len = try self.rawInt(u32);
    if (len > Encoder.max_array_len) return error.InvalidMessage;
    try self.alignTo(signature.alignment(elem_sig[0]));
    const start = self.pos;
    _ = try self.take(len);
    return .{
        .cursor = .{ .bytes = self.bytes, .pos = start, .end = self.pos, .sig = elem_sig, .depth = self.depth + 1 },
        .elem_sig = elem_sig,
    };
}

/// The decoder for the struct's fields.
pub fn structure(self: *Decoder) Error!Decoder {
    if (!self.at('(')) return error.SignatureMismatch;
    return self.openStruct();
}

/// The decoder for the variant's one value, with the variant's own signature.
pub fn variant(self: *Decoder) Error!Decoder {
    try self.expect('v');
    if (self.depth == max_depth) return error.InvalidMessage;
    const value_sig = try self.signatureBody();
    signature.validateSingle(value_sig) catch return error.InvalidMessage;
    return self.openValue(value_sig);
}

/// Skips the next value, whatever its type.
pub fn skip(self: *Decoder) Error!void {
    if (self.done()) return error.SignatureMismatch;
    try self.skipValue();
}

/// Skips every value not read yet.
pub fn skipRest(self: *Decoder) Error!void {
    while (!self.done()) try self.skipValue();
}

fn at(self: *const Decoder, code: u8) bool {
    return self.sig_pos < self.sig.len and self.sig[self.sig_pos] == code;
}

fn expect(self: *Decoder, code: u8) Error!void {
    if (!self.at(code)) return error.SignatureMismatch;
    self.sig_pos += 1;
}

/// The complete type that starts `offset` bytes after `sig_pos`.
fn containerSig(self: *const Decoder, offset: usize) []const u8 {
    const rest = self.sig[self.sig_pos + offset ..];
    // `sig` was validated: `init` checks it, and containers only hand out parts of it.
    return rest[0..signature.validatedTypeLen(rest)];
}

/// Opens the struct or dict entry at `sig_pos`, moves this decoder past it, and gives a decoder
/// for its fields.
fn openStruct(self: *Decoder) Error!Decoder {
    const whole = self.containerSig(0);
    self.sig_pos += whole.len;
    if (self.depth == max_depth) return error.InvalidMessage;
    try self.alignTo(8);
    return self.openValue(whole[1 .. whole.len - 1]);
}

/// A decoder for values of `sig` at `pos`. This decoder moves past them; the new one ends there.
fn openValue(self: *Decoder, sig: []const u8) Error!Decoder {
    var reader: Decoder = .{ .bytes = self.bytes, .pos = self.pos, .end = self.end, .sig = sig, .depth = self.depth + 1 };
    var walker = reader;
    try walker.skipRest();
    self.pos = walker.pos;
    reader.end = walker.pos;
    return reader;
}

/// Reads the next value and drops it. Containers are walked once: opening them walks them.
fn skipValue(self: *Decoder) Error!void {
    switch (self.sig[self.sig_pos]) {
        'y' => _ = try self.byte(),
        'b' => _ = try self.boolean(),
        'n' => _ = try self.int16(),
        'q' => _ = try self.uint16(),
        'i' => _ = try self.int32(),
        'u' => _ = try self.uint32(),
        'x' => _ = try self.int64(),
        't' => _ = try self.uint64(),
        'd' => _ = try self.double(),
        's' => _ = try self.string(),
        'o' => _ = try self.objectPath(),
        'g' => _ = try self.typeSignature(),
        'v' => _ = try self.variant(),
        '(', '{' => _ = try self.openStruct(),
        'a' => {
            var a = try self.array();
            while (try a.next()) |_| {}
        },
        else => unreachable, // validated signatures have no other codes
    }
}

fn fixed(self: *Decoder, code: u8, comptime T: type) Error!T {
    try self.expect(code);
    try self.alignTo(@sizeOf(T));
    return self.rawInt(T);
}

fn rawInt(self: *Decoder, comptime T: type) Error!T {
    return std.mem.readInt(T, (try self.take(@sizeOf(T)))[0..@sizeOf(T)], .little);
}

/// Moves to the next multiple of `n`. The padding must be zeros.
fn alignTo(self: *Decoder, n: usize) Error!void {
    const padding = try self.take(std.mem.alignForward(usize, self.pos, n) - self.pos);
    for (padding) |b| if (b != 0) return error.InvalidMessage;
}

fn take(self: *Decoder, n: usize) Error![]const u8 {
    if (n > self.end - self.pos) return error.InvalidMessage;
    defer self.pos += n;
    return self.bytes[self.pos..][0..n];
}

/// Length (u32), bytes, nul: the body of `s` and `o`.
fn stringBody(self: *Decoder) Error![]const u8 {
    try self.alignTo(4);
    const len = try self.rawInt(u32);
    if (len == std.math.maxInt(u32)) return error.InvalidMessage;
    const with_nul = try self.take(len + 1);
    if (with_nul[len] != 0) return error.InvalidMessage;
    const v = with_nul[0..len];
    if (!Encoder.isValidString(v)) return error.InvalidMessage;
    return v;
}

/// Length (u8), bytes, nul: the body of `g`, and a variant's signature.
fn signatureBody(self: *Decoder) Error![]const u8 {
    const len = (try self.take(1))[0];
    const with_nul = try self.take(@as(usize, len) + 1);
    if (with_nul[len] != 0) return error.InvalidMessage;
    const v = with_nul[0..len];
    signature.validate(v) catch return error.InvalidMessage;
    return v;
}

const testing = std.testing;

test "round trip: every basic type" {
    const gpa = testing.allocator;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    const sig = "ybnqiuxtdsog";
    var e = try Encoder.init(gpa, &out, sig);
    try e.byte(0xfe);
    try e.boolean(true);
    try e.int16(-2);
    try e.uint16(65000);
    try e.int32(-70000);
    try e.uint32(4_000_000_000);
    try e.int64(-(1 << 40));
    try e.uint64(1 << 63);
    try e.double(-1.5);
    try e.string("héllo");
    try e.objectPath("/org/freedesktop/NetworkManager");
    try e.typeSignature("a{sv}");
    try e.finish();

    var d = try init(out.items, sig);
    try testing.expectEqual(0xfe, try d.byte());
    try testing.expectEqual(true, try d.boolean());
    try testing.expectEqual(-2, try d.int16());
    try testing.expectEqual(65000, try d.uint16());
    try testing.expectEqual(-70000, try d.int32());
    try testing.expectEqual(4_000_000_000, try d.uint32());
    try testing.expectEqual(-(1 << 40), try d.int64());
    try testing.expectEqual(1 << 63, try d.uint64());
    try testing.expectEqual(-1.5, try d.double());
    try testing.expectEqualStrings("héllo", try d.string());
    try testing.expectEqualStrings("/org/freedesktop/NetworkManager", try d.objectPath());
    try testing.expectEqualStrings("a{sv}", try d.typeSignature());
    try testing.expect(d.done());
    try testing.expectEqual(out.items.len, d.pos);
}

/// `a{sv}` with a string, a nested `as`, a struct, and an empty array of structs; then a `u`.
fn encodeNested(gpa: std.mem.Allocator, out: *std.ArrayList(u8)) !void {
    var e = try Encoder.init(gpa, out, "a{sv}u");
    var props = try e.beginArray();
    {
        const entry = try props.next();
        try entry.string("Name");
        var v = try entry.beginVariant("s");
        try v.string("home");
        try v.finish();
    }
    {
        const entry = try props.next();
        try entry.string("Tags");
        var v = try entry.beginVariant("as");
        var tags = try v.beginArray();
        try (try tags.next()).string("a");
        try (try tags.next()).string("bc");
        try tags.end();
        try v.finish();
    }
    {
        const entry = try props.next();
        try entry.string("Pair");
        var v = try entry.beginVariant("(yt)");
        var s = try v.beginStruct();
        try s.byte(1);
        try s.uint64(2);
        try s.finish();
        try v.finish();
    }
    {
        const entry = try props.next();
        try entry.string("None");
        var v = try entry.beginVariant("a(ii)");
        var none = try v.beginArray();
        try none.end();
        try v.finish();
    }
    try props.end();
    try e.uint32(99);
    try e.finish();
}

test "round trip: a{sv} with nested containers" {
    const gpa = testing.allocator;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    try encodeNested(gpa, &out);

    var d = try init(out.items, "a{sv}u");
    var props = try d.array();
    var seen: usize = 0;
    while (try props.next()) |entry| : (seen += 1) {
        const key = try entry.string();
        var v = try entry.variant();
        if (std.mem.eql(u8, key, "Name")) {
            try testing.expectEqualStrings("home", try v.string());
        } else if (std.mem.eql(u8, key, "Tags")) {
            var tags = try v.array();
            try testing.expectEqualStrings("a", try (try tags.next()).?.string());
            try testing.expectEqualStrings("bc", try (try tags.next()).?.string());
            try testing.expectEqual(null, try tags.next());
        } else if (std.mem.eql(u8, key, "Pair")) {
            var s = try v.structure();
            try testing.expectEqual(1, try s.byte());
            try testing.expectEqual(2, try s.uint64());
        } else if (std.mem.eql(u8, key, "None")) {
            try testing.expectEqualStrings("a(ii)", v.nextType().?);
            var none = try v.array();
            try testing.expectEqual(null, try none.next());
        } else return error.TestUnexpectedResult;
    }
    try testing.expectEqual(4, seen);
    // The values above were read in part or skipped; the array still ends where it should.
    try testing.expectEqual(99, try d.uint32());
    try testing.expectEqual(out.items.len, d.pos);
}

test "fields you do not read are skipped" {
    const gpa = testing.allocator;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    try encodeNested(gpa, &out);

    var d = try init(out.items, "a{sv}u");
    var props = try d.array();
    var keys: usize = 0;
    while (try props.next()) |entry| : (keys += 1) _ = try entry.string();
    try testing.expectEqual(4, keys);
    try testing.expectEqual(99, try d.uint32());
}

test "skip and skipRest" {
    const gpa = testing.allocator;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    try encodeNested(gpa, &out);

    var d = try init(out.items, "a{sv}u");
    try d.skip();
    try testing.expectEqual(99, try d.uint32());

    var d2 = try init(out.items, "a{sv}u");
    try d2.skipRest();
    try testing.expectEqual(out.items.len, d2.pos);
    try testing.expectError(error.SignatureMismatch, d2.skip());
}

test "wrong types are errors" {
    var d = try init(&.{ 1, 0, 0, 0 }, "u");
    try testing.expectError(error.SignatureMismatch, d.string());
    try testing.expectError(error.SignatureMismatch, d.array());
    try testing.expectError(error.SignatureMismatch, d.variant());
    try testing.expectEqual(1, try d.uint32());
    try testing.expectError(error.SignatureMismatch, d.uint32());
}

fn expectInvalid(bytes: []const u8, sig: []const u8) !void {
    var d = try init(bytes, sig);
    try testing.expectError(error.InvalidMessage, d.skipRest());
}

test "bad bytes are errors" {
    try expectInvalid(&.{ 1, 0, 0 }, "u"); // truncated
    try expectInvalid(&.{ 2, 0, 0, 0 }, "b"); // a boolean that is not 0 or 1
    try expectInvalid(&.{ 1, 1, 0, 0, 5, 0, 0, 0 }, "yu"); // padding that is not zero
    try expectInvalid(&.{ 2, 0, 0, 0, 'h', 'i', 'x' }, "s"); // no nul at the end
    try expectInvalid(&.{ 3, 0, 0, 0, 'h', 0, 'i', 0 }, "s"); // a nul inside
    try expectInvalid(&.{ 1, 0, 0, 0, 0xff, 0 }, "s"); // bad UTF-8
    try expectInvalid(&.{ 0xff, 0xff, 0xff, 0xff }, "s"); // length past the end
    try expectInvalid(&.{ 2, 0, 0, 0, 'a', 'b', 0 }, "o"); // not an object path
    try expectInvalid(&.{ 1, 'a', 0 }, "g"); // not a signature
    try expectInvalid(&.{ 2, 's', 's', 0 }, "v"); // a variant with two types
    try expectInvalid(&.{ 0xff, 0xff, 0xff, 0xff }, "ay"); // array longer than the data
    try expectInvalid(&.{ 0, 0, 0, 5, 0, 0, 0, 0 }, "ay"); // array over 64 MiB
    try expectInvalid(&.{ 5, 0, 0, 0, 1, 0, 0, 0, 7 }, "au"); // an element across the array's end
}

/// `n` variants, each holding the next; the last holds a byte.
fn nestedVariants(comptime n: usize) [n * 3 + 1]u8 {
    var bytes: [n * 3 + 1]u8 = undefined;
    for (0..n - 1) |i| bytes[i * 3 ..][0..3].* = .{ 1, 'v', 0 };
    bytes[(n - 1) * 3 ..][0..4].* = .{ 1, 'y', 0, 42 };
    return bytes;
}

test "variants nest up to the depth limit, and no further" {
    var ok = try init(&nestedVariants(max_depth), "v");
    try ok.skipRest();
    try expectInvalid(&nestedVariants(max_depth + 1), "v");
}
