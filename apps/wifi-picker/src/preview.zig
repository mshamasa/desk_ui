//! wifi-picker-preview: the dropdown of WIFI.md in an ordinary window, under a stand-in bar whose
//! Wi-Fi control opens it. For working on the dropdown; the real thing is `main.zig`, which drops
//! it out of Waybar.
const std = @import("std");
const dvui = @import("dvui");
const ui = @import("ui_common");
const Wifi = @import("Wifi.zig");
const picker = @import("picker.zig");
const window = @import("window.zig");

pub const dvui_app: dvui.App = .{
    .config = .{
        .options = .{
            .size = .{ .w = 760, .h = 560 },
            .min_size = .{ .w = 420, .h = 360 },
            .title = "Wi-Fi",
            .app = "wifi-picker",
            .org = "dev.desk-ui.wifi-picker",
        },
    },
    .frameFn = frame,
    .initFn = init,
};
pub const main = dvui.App.main;
pub const panic = dvui.App.panic;
pub const std_options: std.Options = .{ .logFn = dvui.App.logFn };

var wifi: Wifi = undefined;
var state: picker.State = .{};
/// The Wi-Fi workers' own Io, over a copy of the environment as the program started with it. std
/// reads an Io's environment the first time it spawns a process (nmcli); by then SDL has unset
/// variables in the live one, and reading that crashes.
var wifi_io: std.Io.Threaded = undefined;

fn init(win: *dvui.Window) !void {
    const gpa = std.heap.smp_allocator;
    const main_init = dvui.App.main_init.?;
    // The user's theme, as `wifi-picker` uses it; WIFI_PICKER_THEME=<preset or file> to try another.
    const choice: ?[]const u8 = if (std.c.getenv("WIFI_PICKER_THEME")) |t| std.mem.span(t) else null;
    ui.style.apply(ui.Palette.load(gpa, main_init.io, main_init.environ_map, choice));
    win.themeSet(ui.theme.dark());
    const env = try main_init.environ_map.createPosixBlock(gpa, .{});
    wifi_io = .init(gpa, .{ .environ = .{ .block = env } });
    wifi = .{ .io = wifi_io.io(), .win = win };
    // Fill the bar's control before anyone opens the dropdown.
    wifi.startScan(false);
    // WIFI_PICKER_OPEN=1: start with the dropdown open, for working on its look.
    if (std.c.getenv("WIFI_PICKER_OPEN") != null) state.open = true;
}

fn frame() !dvui.App.Result {
    var actions: picker.Actions = .{};
    window.draw(&state, &wifi, &actions);
    picker.apply(&actions, &wifi);
    return .ok;
}
