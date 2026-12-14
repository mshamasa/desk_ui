//! Type signatures: the strings, such as `a{sv}`, that say what a body or a variant holds.
//!
//! We support every type except `h` (Unix file descriptors).
const std = @import("std");

/// The longest signature the spec allows.
pub const max_len = 255;
/// The spec's limits on container nesting. A dict entry counts as a struct.
pub const max_array_depth = 32;
pub const max_struct_depth = 32;

pub const Error = error{InvalidSignature};

/// Zero or more complete types, such as a message body's signature.
pub fn validate(sig: []const u8) Error!void {
    if (sig.len > max_len) return error.InvalidSignature;
    var i: usize = 0;
    while (i < sig.len) i += try completeTypeLen(sig[i..]);
}

/// Exactly one complete type, such as a variant's signature.
pub fn validateSingle(sig: []const u8) Error!void {
    if (sig.len == 0 or sig.len > max_len) return error.InvalidSignature;
    if (try completeTypeLen(sig) != sig.len) return error.InvalidSignature;
}

/// The length of the complete type at the start of `sig`, for example 5 for `a{sv}s`.
pub fn completeTypeLen(sig: []const u8) Error!usize {
    return typeLen(sig, 0, 0);
}

/// The length of the type at the start of an already validated signature. Unlike
/// `completeTypeLen`, it also takes a dict entry (`{sv}`), as found inside an `a`.
pub fn validatedTypeLen(sig: []const u8) usize {
    if (sig[0] != '{') return completeTypeLen(sig) catch unreachable;
    var depth: usize = 0;
    for (sig, 0..) |c, i| switch (c) {
        '(', '{' => depth += 1,
        ')', '}' => {
            depth -= 1;
            if (depth == 0) return i + 1;
        },
        else => {},
    };
    unreachable; // validated signatures are balanced
}

/// The padding boundary for a value of the type that starts with `code`.
pub fn alignment(code: u8) u8 {
    return switch (code) {
        'y', 'g', 'v' => 1,
        'n', 'q' => 2,
        'b', 'i', 'u', 's', 'o', 'a' => 4,
        'x', 't', 'd', '(', '{' => 8,
        else => unreachable, // only called on validated signatures
    };
}

pub fn isBasic(code: u8) bool {
    return std.mem.indexOfScalar(u8, "ybnqiuxtdsog", code) != null;
}

fn typeLen(sig: []const u8, array_depth: usize, struct_depth: usize) Error!usize {
    if (sig.len == 0) return error.InvalidSignature;
    const code = sig[0];
    if (isBasic(code) or code == 'v') return 1;
    switch (code) {
        'a' => {
            if (array_depth == max_array_depth) return error.InvalidSignature;
            if (sig.len > 1 and sig[1] == '{') return 1 + try dictEntryLen(sig[1..], array_depth + 1, struct_depth);
            return 1 + try typeLen(sig[1..], array_depth + 1, struct_depth);
        },
        '(' => {
            if (struct_depth == max_struct_depth) return error.InvalidSignature;
            var i: usize = 1;
            while (i < sig.len and sig[i] != ')') i += try typeLen(sig[i..], array_depth, struct_depth + 1);
            // An empty struct `()` is not allowed.
            if (i == sig.len or i == 1) return error.InvalidSignature;
            return i + 1;
        },
        else => return error.InvalidSignature,
    }
}

/// `{kv}`: a basic key, one complete value, then `}`. Only valid right after an `a`.
fn dictEntryLen(sig: []const u8, array_depth: usize, struct_depth: usize) Error!usize {
    if (struct_depth == max_struct_depth) return error.InvalidSignature;
    if (sig.len < 4 or !isBasic(sig[1])) return error.InvalidSignature;
    const value_len = try typeLen(sig[2..], array_depth, struct_depth + 1);
    const close = 2 + value_len;
    if (close >= sig.len or sig[close] != '}') return error.InvalidSignature;
    return close + 1;
}

const testing = std.testing;

test "validate: good signatures" {
    for ([_][]const u8{ "", "y", "ybnqiuxtdsogv", "as", "a{sv}", "a{sa{sv}}", "(ii)", "a(oa{sv})", "aaai", "(i(s))" }) |sig| {
        validate(sig) catch |err| {
            std.debug.print("rejected: {s}\n", .{sig});
            return err;
        };
    }
}

test "validate: bad signatures" {
    for ([_][]const u8{ "h", "a", "()", "(i", "i)", "{sv}", "a{vs}", "a{s}", "a{svs}", "a{sv", "a{(i)s}", "z", "(", "a(" }) |sig| {
        if (validate(sig)) |_| {
            std.debug.print("accepted: {s}\n", .{sig});
            return error.TestUnexpectedResult;
        } else |_| {}
    }
}

test "validate: nesting limits" {
    const arrays_ok: [32]u8 = @splat('a');
    try validate(&arrays_ok ++ "i");
    const arrays_bad: [33]u8 = @splat('a');
    try testing.expectError(error.InvalidSignature, validate(&arrays_bad ++ "i"));

    const opens_ok: [32]u8 = @splat('(');
    const closes_ok: [32]u8 = @splat(')');
    try validate(&opens_ok ++ "i" ++ &closes_ok);
    try testing.expectError(error.InvalidSignature, validate("(" ++ &opens_ok ++ "i" ++ &closes_ok ++ ")"));
}

test "validate: too long" {
    const long: [256]u8 = @splat('i');
    try testing.expectError(error.InvalidSignature, validate(&long));
}

test "validateSingle" {
    try validateSingle("a{sv}");
    try testing.expectError(error.InvalidSignature, validateSingle(""));
    try testing.expectError(error.InvalidSignature, validateSingle("ss"));
}

test "completeTypeLen" {
    try testing.expectEqual(5, try completeTypeLen("a{sv}s"));
    try testing.expectEqual(4, try completeTypeLen("(ii)u"));
    try testing.expectEqual(1, try completeTypeLen("s"));
}
