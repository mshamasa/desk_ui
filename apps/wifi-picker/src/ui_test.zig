//! The picker driven like a person would, over made-up networks (fixture.zig). Runs on dvui's
//! testing backend, which draws nothing: no display, no SDL. `zig build test-ui` runs these.
const std = @import("std");
const dvui = @import("dvui");
const f = @import("fixture.zig");

fn start() !dvui.testing {
    return f.start(std.testing.io, std.testing.allocator);
}

test "the control opens the dropdown, which lists the networks and asks for a fresh scan" {
    var t = try start();
    defer f.finish(&t);

    try std.testing.expect(dvui.tagGet("wifi-dropdown") == null);
    try f.clickOn("wifi-control");

    try std.testing.expect(f.state.open);
    try dvui.testing.expectVisible("wifi-row-0");
    try dvui.testing.expectVisible("wifi-row-5");
    try std.testing.expectEqual(1, f.scans_asked);
}

test "a secured network it has not seen asks for a password, and Join hands it over" {
    var t = try start();
    defer f.finish(&t);
    try f.clickOn("wifi-control");

    try f.clickOn("wifi-row-2"); // Studio 5G
    try dvui.testing.expectVisible("wifi-password");
    try dvui.testing.expectFocused("wifi-password");
    try std.testing.expect(f.joined == null);

    try dvui.testing.writeText("hunter2!");
    try dvui.testing.settle(f.frame);
    try f.clickOn("wifi-join");

    const j = f.joined orelse return error.TestExpectedJoin;
    try std.testing.expectEqualStrings("Studio 5G", j.ssid.slice());
    try std.testing.expectEqualStrings("hunter2!", j.password.?);
    try std.testing.expect(!j.known);
}

test "Enter in the password field joins too" {
    var t = try start();
    defer f.finish(&t);
    try f.clickOn("wifi-control");
    try f.clickOn("wifi-row-4"); // Library

    try dvui.testing.writeText("correct horse");
    try dvui.testing.pressKey(.enter, .none);
    try dvui.testing.settle(f.frame);

    try std.testing.expectEqualStrings("correct horse", f.joined.?.password.?);
}

test "asking for another network's password, further down the list, moves the one panel there" {
    var t = try start();
    defer f.finish(&t);
    try f.clickOn("wifi-control");
    try f.clickOn("wifi-row-2"); // Studio 5G
    try dvui.testing.writeText("for studio");
    try dvui.testing.settle(f.frame);

    // Library's row is below Studio 5G's panel: one panel, never two (dvui logs duplicate ids).
    try f.clickOn("wifi-row-4");
    try dvui.testing.writeText("for library");
    try dvui.testing.pressKey(.enter, .none);
    try dvui.testing.settle(f.frame);

    try std.testing.expectEqualStrings("Library", f.joined.?.ssid.slice());
    try std.testing.expectEqualStrings("for library", f.joined.?.password.?);
}

test "open and saved networks join at once, without asking" {
    var t = try start();
    defer f.finish(&t);
    try f.clickOn("wifi-control");

    try f.clickOn("wifi-row-1"); // Cafe Guest: open
    try std.testing.expectEqualStrings("Cafe Guest", f.joined.?.ssid.slice());
    try std.testing.expect(f.joined.?.password == null);

    try f.clickOn("wifi-row-3"); // Office: saved
    try std.testing.expectEqualStrings("Office", f.joined.?.ssid.slice());
    try std.testing.expect(f.joined.?.password == null and f.joined.?.known);
    try std.testing.expect(dvui.tagGet("wifi-password") == null);
}

test "a saved password that no longer works asks for a new one" {
    var t = try start();
    defer f.finish(&t);
    try f.clickOn("wifi-control");

    f.wifi.last = .{ .ssid = .init("Office"), .result = .{ .outcome = .bad_password }, .seq = 1 };
    try dvui.testing.settle(f.frame);
    try dvui.testing.expectVisible("wifi-password");
}

test "Escape closes it, and so does a click outside" {
    var t = try start();
    defer f.finish(&t);

    try f.clickOn("wifi-control");
    try dvui.testing.pressKey(.escape, .none);
    try dvui.testing.settle(f.frame);
    try std.testing.expect(!f.state.open);
    try std.testing.expect(dvui.tagGet("wifi-dropdown") == null);

    try f.clickOn("wifi-control");
    try std.testing.expect(f.state.open);
    try f.clickAt(100, 400);
    try std.testing.expect(!f.state.open);
}
