//! dbus: a small D-Bus client for the system bus. Only the transport: it does not know about
//! Wi-Fi or any other service.
//!
//! Linux only. Unix socket transport only, little-endian only, no Unix file descriptors.
const std = @import("std");
const builtin = @import("builtin");

pub const Connection = @import("Connection.zig");
pub const Encoder = @import("Encoder.zig");
pub const Decoder = @import("Decoder.zig");
pub const message = @import("message.zig");
pub const signature = @import("signature.zig");
pub const names = @import("names.zig");
pub const address = @import("address.zig");
pub const auth = @import("auth.zig");

comptime {
    if (builtin.os.tag != .linux) @compileError("dbus is Linux-only");
}

test {
    std.testing.refAllDecls(@This());
}
