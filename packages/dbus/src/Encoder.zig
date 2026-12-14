//! Writes values in the D-Bus wire format (little-endian), with the padding the format needs.
//! Each write is checked against a signature, so a wrong type is an error here, not bad bytes on
//! the wire.
//!
//! Padding is counted from the start of `out`, so start a body (or a message) at offset 0.
const Encoder = @This();

const std = @import("std");
const signature = @import("signature.zig");
const names = @import("names.zig");

/// The spec's limit on the data of one array.
pub const max_array_len = 64 * 1024 * 1024;

gpa: std.mem.Allocator,
out: *std.ArrayList(u8),
/// What this encoder writes: a body's signature, or the inside of a container.
sig: []const u8,
/// The next type to write, as an index into `sig`.
pos: usize = 0,

pub const Error = error{
    /// The value is not the next type in the signature, or the signature has no next type.
    SignatureMismatch,
    /// A string with a nul byte or bad UTF-8, a bad object path, or a bad signature.
    InvalidValue,
    /// An array over `max_array_len`.
    TooLong,
} || std.mem.Allocator.Error;

pub fn init(gpa: std.mem.Allocator, out: *std.ArrayList(u8), sig: []const u8) signature.Error!Encoder {
    try signature.validate(sig);
    return .{ .gpa = gpa, .out = out, .sig = sig };
}

/// Checks that every type in the signature was written.
pub fn finish(self: *const Encoder) Error!void {
    if (self.pos != self.sig.len) return error.SignatureMismatch;
}

pub fn byte(self: *Encoder, v: u8) Error!void {
    try self.expect('y');
    try self.out.append(self.gpa, v);
}

pub fn boolean(self: *Encoder, v: bool) Error!void {
    try self.fixed('b', u32, @intFromBool(v));
}

pub fn int16(self: *Encoder, v: i16) Error!void {
    try self.fixed('n', i16, v);
}

pub fn uint16(self: *Encoder, v: u16) Error!void {
    try self.fixed('q', u16, v);
}

pub fn int32(self: *Encoder, v: i32) Error!void {
    try self.fixed('i', i32, v);
}

pub fn uint32(self: *Encoder, v: u32) Error!void {
    try self.fixed('u', u32, v);
}

pub fn int64(self: *Encoder, v: i64) Error!void {
    try self.fixed('x', i64, v);
}

pub fn uint64(self: *Encoder, v: u64) Error!void {
    try self.fixed('t', u64, v);
}

pub fn double(self: *Encoder, v: f64) Error!void {
    try self.fixed('d', u64, @bitCast(v));
}

pub fn string(self: *Encoder, v: []const u8) Error!void {
    try self.expect('s');
    if (!isValidString(v)) return error.InvalidValue;
    try self.stringBody(v);
}

pub fn objectPath(self: *Encoder, v: []const u8) Error!void {
    try self.expect('o');
    if (!names.isObjectPath(v)) return error.InvalidValue;
    try self.stringBody(v);
}

/// A value of type `g`: a signature, sent as data.
pub fn typeSignature(self: *Encoder, v: []const u8) Error!void {
    try self.expect('g');
    try self.signatureBody(v);
}

/// An array being written. Call `next` for each element, then `end`.
pub const Array = struct {
    /// Writes the current element. `next` resets it.
    elem: Encoder,
    /// The element's signature, for example `{sv}` or `s`.
    elem_sig: []const u8,
    /// Where the array's byte length goes, when `end` knows it.
    len_pos: usize,
    /// Where the first element starts (after the padding for the element type).
    start: usize,
    count: usize = 0,

    /// The encoder for the next element. A struct or dict entry is already open: write its fields.
    pub fn next(self: *Array) Error!*Encoder {
        if (self.count > 0) try self.elem.finish();
        self.count += 1;
        self.elem.pos = 0;
        if (self.elem_sig[0] == '(' or self.elem_sig[0] == '{') {
            try self.elem.pad(8);
            self.elem.sig = self.elem_sig[1 .. self.elem_sig.len - 1];
        } else {
            self.elem.sig = self.elem_sig;
        }
        return &self.elem;
    }

    /// Checks the last element, and writes the array's length.
    pub fn end(self: *Array) Error!void {
        if (self.count > 0) try self.elem.finish();
        const len = self.elem.out.items.len - self.start;
        if (len > max_array_len) return error.TooLong;
        std.mem.writeInt(u32, self.elem.out.items[self.len_pos..][0..4], @intCast(len), .little);
    }
};

pub fn beginArray(self: *Encoder) Error!Array {
    if (!self.at('a')) return error.SignatureMismatch;
    const elem_sig = self.containerSig(1);
    self.pos += 1 + elem_sig.len;

    try self.pad(4);
    const len_pos = self.out.items.len;
    try self.out.appendNTimes(self.gpa, 0, 4);
    try self.pad(signature.alignment(elem_sig[0]));
    return .{
        .elem = .{ .gpa = self.gpa, .out = self.out, .sig = elem_sig },
        .elem_sig = elem_sig,
        .len_pos = len_pos,
        .start = self.out.items.len,
    };
}

/// The encoder for the struct's fields. Call `finish` on it when they are written.
pub fn beginStruct(self: *Encoder) Error!Encoder {
    if (!self.at('(')) return error.SignatureMismatch;
    const whole = self.containerSig(0);
    self.pos += whole.len;
    try self.pad(8);
    return .{ .gpa = self.gpa, .out = self.out, .sig = whole[1 .. whole.len - 1] };
}

/// Writes the variant's signature; gives the encoder for its one value. Call `finish` on it.
/// `value_sig` must stay valid until then.
pub fn beginVariant(self: *Encoder, value_sig: []const u8) Error!Encoder {
    try self.expect('v');
    signature.validateSingle(value_sig) catch return error.InvalidValue;
    try self.signatureBody(value_sig);
    return .{ .gpa = self.gpa, .out = self.out, .sig = value_sig };
}

fn at(self: *const Encoder, code: u8) bool {
    return self.pos < self.sig.len and self.sig[self.pos] == code;
}

fn expect(self: *Encoder, code: u8) Error!void {
    if (!self.at(code)) return error.SignatureMismatch;
    self.pos += 1;
}

/// The complete type that starts `offset` bytes after `pos` in the signature.
fn containerSig(self: *const Encoder, offset: usize) []const u8 {
    const rest = self.sig[self.pos + offset ..];
    // `sig` was validated: `init` checks it, and containers only hand out parts of it.
    return rest[0..signature.validatedTypeLen(rest)];
}

fn fixed(self: *Encoder, code: u8, comptime T: type, v: T) Error!void {
    try self.expect(code);
    try self.pad(@sizeOf(T));
    var bytes: [@sizeOf(T)]u8 = undefined;
    std.mem.writeInt(T, &bytes, v, .little);
    try self.out.appendSlice(self.gpa, &bytes);
}

fn pad(self: *Encoder, n: usize) Error!void {
    const len = self.out.items.len;
    try self.out.appendNTimes(self.gpa, 0, std.mem.alignForward(usize, len, n) - len);
}

/// Length (u32), bytes, nul: the body of `s` and `o`.
fn stringBody(self: *Encoder, v: []const u8) Error!void {
    if (v.len > std.math.maxInt(u32)) return error.TooLong;
    try self.pad(4);
    var len: [4]u8 = undefined;
    std.mem.writeInt(u32, &len, @intCast(v.len), .little);
    try self.out.appendSlice(self.gpa, &len);
    try self.out.appendSlice(self.gpa, v);
    try self.out.append(self.gpa, 0);
}

/// Length (u8), bytes, nul: the body of `g`, and a variant's signature.
fn signatureBody(self: *Encoder, v: []const u8) Error!void {
    signature.validate(v) catch return error.InvalidValue;
    try self.out.append(self.gpa, @intCast(v.len));
    try self.out.appendSlice(self.gpa, v);
    try self.out.append(self.gpa, 0);
}

/// Valid UTF-8 with no nul byte: what the spec allows in a string.
pub fn isValidString(v: []const u8) bool {
    return std.mem.indexOfScalar(u8, v, 0) == null and std.unicode.utf8ValidateSlice(v);
}

const testing = std.testing;

/// Encodes with `write`, then checks the bytes.
fn expectBytes(sig: []const u8, expected: []const u8, write: fn (*Encoder) Error!void) !void {
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(testing.allocator);
    var e = try init(testing.allocator, &out, sig);
    try write(&e);
    try e.finish();
    try testing.expectEqualSlices(u8, expected, out.items);
}

test "padding between fixed values" {
    try expectBytes("yuyt", &.{ 0x2a, 0, 0, 0, 1, 0, 0, 0, 7, 0, 0, 0, 0, 0, 0, 0, 9, 0, 0, 0, 0, 0, 0, 0 }, struct {
        fn f(e: *Encoder) Error!void {
            try e.byte(0x2a);
            try e.uint32(1);
            try e.byte(7);
            try e.uint64(9);
        }
    }.f);
}

test "string and signature" {
    try expectBytes("sg", &.{ 2, 0, 0, 0, 'h', 'i', 0, 2, 'a', 's', 0 }, struct {
        fn f(e: *Encoder) Error!void {
            try e.string("hi");
            try e.typeSignature("as");
        }
    }.f);
}

test "an empty array of structs still pads to 8" {
    try expectBytes("ya(ii)", &.{ 1, 0, 0, 0, 0, 0, 0, 0 }, struct {
        fn f(e: *Encoder) Error!void {
            try e.byte(1);
            var a = try e.beginArray();
            try a.end();
        }
    }.f);
}

test "a{sv}: the array length leaves out the padding after it" {
    try expectBytes("a{sv}", &.{ 10, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 'k', 0, 1, 'y', 0, 5 }, struct {
        fn f(e: *Encoder) Error!void {
            var a = try e.beginArray();
            const entry = try a.next();
            try entry.string("k");
            var v = try entry.beginVariant("y");
            try v.byte(5);
            try v.finish();
            try a.end();
        }
    }.f);
}

test "wrong types are errors" {
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(testing.allocator);
    var e = try init(testing.allocator, &out, "s");
    try testing.expectError(error.SignatureMismatch, e.uint32(1));
    try testing.expectError(error.SignatureMismatch, e.beginArray());
    try testing.expectError(error.SignatureMismatch, e.finish());
    try e.string("x");
    try testing.expectError(error.SignatureMismatch, e.string("too many"));
}

test "bad values are errors" {
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(testing.allocator);
    var e = try init(testing.allocator, &out, "ssogv");
    try testing.expectError(error.InvalidValue, e.string("a\x00b"));
    e.pos = 1;
    try testing.expectError(error.InvalidValue, e.string("\xff"));
    e.pos = 2;
    try testing.expectError(error.InvalidValue, e.objectPath("/a/"));
    e.pos = 3;
    try testing.expectError(error.InvalidValue, e.typeSignature("a"));
    e.pos = 4;
    try testing.expectError(error.InvalidValue, e.beginVariant("ss"));
}
