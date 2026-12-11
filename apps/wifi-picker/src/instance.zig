//! One picker at a time. The `wifi-picker` that opens the dropdown listens on a socket in
//! $XDG_RUNTIME_DIR while it runs; later ones hand it their command and exit. That is how a Waybar
//! on-click closes the dropdown it opened.
const std = @import("std");

const UnixAddress = std.Io.net.UnixAddress;

pub const Command = enum(u8) {
    toggle = 't',
    open = 'o',
    close = 'c',
    /// Close, and stop the running picker.
    quit = 'q',
};

/// `$XDG_RUNTIME_DIR/desk_ui-wifi-picker.sock`, into `buf`.
pub fn socketPath(buf: []u8, environ: *const std.process.Environ.Map) error{ NoRuntimeDir, NameTooLong }![]const u8 {
    const path = try runtimePath(buf, environ, "sock");
    if (path.len > UnixAddress.max_len) return error.NameTooLong;
    return path;
}

/// `$XDG_RUNTIME_DIR/desk_ui-wifi-picker.log`, into `buf`: where a detached picker writes.
pub fn logPath(buf: []u8, environ: *const std.process.Environ.Map) error{ NoRuntimeDir, NameTooLong }![:0]const u8 {
    const path = try runtimePath(buf[0 .. buf.len - 1], environ, "log");
    buf[path.len] = 0;
    return buf[0..path.len :0];
}

fn runtimePath(buf: []u8, environ: *const std.process.Environ.Map, ext: []const u8) error{ NoRuntimeDir, NameTooLong }![]const u8 {
    const dir = environ.get("XDG_RUNTIME_DIR") orelse return error.NoRuntimeDir;
    return std.fmt.bufPrint(buf, "{s}/desk_ui-wifi-picker.{s}", .{ dir, ext }) catch error.NameTooLong;
}

/// Leaves the terminal (or Waybar): the picker carries on in a child process, in a session of its
/// own, with its output going to `log_path`; the caller, in the parent, should exit at once.
/// Call before starting any thread: only the calling one survives into the child.
pub fn detach(log_path: [*:0]const u8) error{ForkFailed}!enum { parent, child } {
    const pid = std.c.fork();
    if (pid < 0) return error.ForkFailed;
    if (pid > 0) return .parent;

    _ = std.c.setsid();
    const null_fd = std.c.open("/dev/null", .{ .ACCMODE = .RDONLY });
    if (null_fd >= 0) {
        _ = std.c.dup2(null_fd, 0);
        if (null_fd > 2) _ = std.c.close(null_fd);
    }
    const log_fd = std.c.open(log_path, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true, .CLOEXEC = true }, @as(std.c.mode_t, 0o600));
    if (log_fd >= 0) {
        _ = std.c.dup2(log_fd, 1);
        _ = std.c.dup2(log_fd, 2);
        if (log_fd > 2) _ = std.c.close(log_fd);
    }
    return .child;
}

/// Hands `cmd` to the running picker. False if none is running.
pub fn send(io: std.Io, path: []const u8, cmd: Command) bool {
    const addr = UnixAddress.init(path) catch return false;
    const stream = addr.connect(io) catch return false;
    defer stream.close(io);
    var buf: [1]u8 = undefined;
    var w = stream.writer(io, &buf);
    w.interface.writeByte(@intFromEnum(cmd)) catch return false;
    w.interface.flush() catch return false;
    return true;
}

/// Becomes the running picker: listens at `path`, replacing a socket file left by one that died.
/// Call after `send` found none.
pub fn listen(io: std.Io, path: []const u8) UnixAddress.ListenError!std.Io.net.Server {
    const addr = UnixAddress.init(path) catch unreachable; // socketPath checked the length
    return addr.listen(io, .{}) catch |err| switch (err) {
        error.AddressInUse => {
            std.Io.Dir.deleteFileAbsolute(io, path) catch {};
            return addr.listen(io, .{});
        },
        else => |e| return e,
    };
}

/// The next command a client sends, or null if one connected and sent nothing valid. Blocks.
pub fn accept(io: std.Io, server: *std.Io.net.Server) std.Io.net.Server.AcceptError!?Command {
    const stream = try server.accept(io);
    defer stream.close(io);
    var buf: [16]u8 = undefined;
    var r = stream.reader(io, &buf);
    const byte = r.interface.takeByte() catch return null;
    return std.enums.fromInt(Command, byte);
}
