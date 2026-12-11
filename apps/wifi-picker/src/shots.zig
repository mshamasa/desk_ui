//! `zig build shots`: a PNG of each state of the Wi-Fi dropdown, of its opening and closing frame
//! by frame, and of it in each colour preset, in zig-out/shots. The quickest way to look at a
//! design change: no clicking and no real networks (fixture.zig). Needs a display, but its window
//! stays hidden.
//!
//! A test only because dvui's harness is test-only.
const std = @import("std");
const dvui = @import("dvui");
const netwifi = @import("netwifi");
const ui = @import("ui_common");
const f = @import("fixture.zig");

const out_dir = "zig-out/shots";

test "shots" {
    const io = std.testing.io;
    var t = try f.start(io, std.testing.allocator);
    defer f.finish(&t);
    var dir = try std.Io.Dir.cwd().createDirPathOpen(io, out_dir, .{});
    defer dir.close(io);

    try shot(dir, "01-closed.png");

    // The opening, frame by frame: each harness frame is 100 ms, which the spring takes as 50.
    try dvui.testing.moveTo("wifi-control");
    try dvui.testing.click(.left);
    var name_buf: [32]u8 = undefined;
    for (0..12) |i| try shot(dir, try std.fmt.bufPrint(&name_buf, "02-opening-{d:0>2}.png", .{i}));
    try dvui.testing.settle(f.frame);
    try shot(dir, "03-open.png");

    try dvui.testing.moveTo("wifi-row-3");
    try dvui.testing.settle(f.frame);
    try shot(dir, "04-hover.png");

    try dvui.testing.moveTo("wifi-row-2");
    try dvui.testing.click(.left);
    try dvui.testing.settle(f.frame);
    try dvui.testing.writeText("hunter2!");
    try dvui.testing.settle(f.frame);
    try shot(dir, "05-password.png");

    f.wifi.joining = .init("Studio 5G");
    try shot(dir, "06-joining.png");

    f.wifi.joining = null;
    f.wifi.last = .{ .ssid = .init("Studio 5G"), .result = .{ .outcome = .bad_password }, .seq = 1 };
    try dvui.testing.settle(f.frame);
    try shot(dir, "07-wrong-password.png");

    var failed: netwifi.ConnectResult = .{ .outcome = .failed };
    failed.setDetail("Connection activation failed: (7) Secrets were required, but not provided.");
    f.wifi.last = .{ .ssid = .init("Cafe Guest"), .result = failed, .seq = 2 };
    f.state.asking = null;
    try dvui.testing.settle(f.frame);
    try shot(dir, "08-failed.png");

    f.wifi.scanning = true;
    try shot(dir, "09-scanning.png");
    f.wifi.scanning = false;

    try dvui.testing.pressKey(.escape, .none);
    for (0..6) |i| try shot(dir, try std.fmt.bufPrint(&name_buf, "10-closing-{d:0>2}.png", .{i}));
}

test "theme shots" {
    // The dropdown in each preset: open, the password panel showing (field, buttons, accent).
    defer ui.style.apply(ui.Palette.default);
    const io = std.testing.io;
    var dir = try std.Io.Dir.cwd().createDirPathOpen(io, out_dir, .{});
    defer dir.close(io);
    var name_buf: [64]u8 = undefined;
    inline for (comptime std.meta.fieldNames(ui.Palette.Preset)) |name| {
        ui.style.apply(ui.Palette.preset(@field(ui.Palette.Preset, name)));
        var t = try f.start(io, std.testing.allocator);
        defer f.finish(&t);
        try f.clickOn("wifi-control");
        try f.clickOn("wifi-row-2");
        try dvui.testing.writeText("hunter2!");
        try dvui.testing.moveTo("wifi-row-3");
        try dvui.testing.settle(f.frame);
        try shot(dir, try std.fmt.bufPrint(&name_buf, "11-theme-{s}.png", .{name}));
    }
}

fn shot(dir: std.Io.Dir, name: []const u8) !void {
    const file = try dir.createFile(dvui.io, name, .{});
    defer file.close(dvui.io);
    var buf: [4096]u8 = undefined;
    var writer = file.writer(dvui.io, &buf);
    try dvui.testing.capturePng(f.frame, null, &writer.interface);
    try writer.end();
}
