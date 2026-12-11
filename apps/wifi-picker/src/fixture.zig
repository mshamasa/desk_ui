//! The picker's real window (`window.draw`) over made-up networks, in dvui's test harness, with
//! mouse and keys injected like a person's. Shared by the UI tests (ui_test.zig) and the
//! screenshots (shots.zig). Nothing here scans or joins: a Join is only recorded (`joined`).
const std = @import("std");
const dvui = @import("dvui");
const ui = @import("ui_common");
const netwifi = @import("netwifi");
const Wifi = @import("Wifi.zig");
const picker = @import("picker.zig");
const window = @import("window.zig");

pub const networks = [_]netwifi.Network{
    .{ .ssid = "Home", .signal = 82, .secured = true, .security = "WPA2", .active = true, .known = true },
    .{ .ssid = "Cafe Guest", .signal = 64, .secured = false, .security = "", .active = false, .known = false },
    .{ .ssid = "Studio 5G", .signal = 58, .secured = true, .security = "WPA3", .active = false, .known = false },
    .{ .ssid = "Office", .signal = 41, .secured = true, .security = "WPA2", .active = false, .known = true },
    .{ .ssid = "Library", .signal = 22, .secured = true, .security = "WPA2", .active = false, .known = false },
    .{ .ssid = "Neighbour", .signal = 9, .secured = true, .security = "WPA2", .active = false, .known = false },
};

pub var wifi: Wifi = undefined;
pub var state: picker.State = .{};
/// The last join the UI asked for.
pub var joined: ?Wifi.JoinRequest = null;
var joined_password: [64]u8 = undefined;
pub var scans_asked: usize = 0;

pub fn frame() !dvui.App.Result {
    var actions: picker.Actions = .{};
    window.draw(&state, &wifi, &actions);
    if (actions.scan != null) scans_asked += 1;
    if (actions.join) |j| {
        joined = j;
        if (j.password) |pw| {
            @memcpy(joined_password[0..pw.len], pw);
            joined.?.password = joined_password[0..pw.len];
        }
    }
    return .ok;
}

/// A window showing the bar over `networks`, dropdown closed. `finish` it.
pub fn start(io: std.Io, gpa: std.mem.Allocator) !dvui.testing {
    var t = try dvui.testing.init(.{ .io = io, .allocator = gpa, .window_size = .{ .w = 760, .h = 520 } });
    t.window.themeSet(ui.theme.dark());

    var arena: std.heap.ArenaAllocator = .init(gpa);
    const list = try arena.allocator().dupe(netwifi.Network, &networks);
    wifi = .{ .io = io, .win = t.window };
    wifi.scan = .{ .arena = arena, .networks = list };
    state = .{};
    joined = null;
    scans_asked = 0;

    try dvui.testing.settle(frame);
    return t;
}

pub fn finish(t: *dvui.testing) void {
    if (wifi.scan) |*s| s.deinit();
    t.deinit();
}

pub fn clickOn(tag: []const u8) !void {
    try dvui.testing.moveTo(tag);
    try dvui.testing.click(.left);
    try dvui.testing.settle(frame);
}

pub fn clickAt(x: f32, y: f32) !void {
    _ = try dvui.currentWindow().addEventMouseMotion(.{ .pt = .{ .x = x, .y = y } });
    try dvui.testing.click(.left);
    try dvui.testing.settle(frame);
}
