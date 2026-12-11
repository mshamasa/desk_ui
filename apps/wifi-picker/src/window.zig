//! What the window shows each frame: a wallpaper, and a bar with the Wi-Fi control. Shared by the
//! app (main.zig) and the UI tests (ui_test.zig), which draw it over fake Wi-Fi state.
const dvui = @import("dvui");
const ui = @import("ui_common");
const Wifi = @import("Wifi.zig");
const picker = @import("picker.zig");

/// Draws the window; what the user asked for lands in `actions` (`picker.apply` starts it).
pub fn draw(state: *picker.State, wifi: *Wifi, actions: *picker.Actions) void {
    wallpaper();

    var bar = dvui.box(@src(), .{ .dir = .horizontal }, .{
        .expand = .horizontal,
        .background = true,
        .color_fill = .{ .color = ui.style.base.opacity(0.7) },
        .padding = .{ .x = 14, .y = 4, .w = 8, .h = 4 },
    });
    defer bar.deinit();
    dvui.labelNoFmt(@src(), "desk_ui", .{}, .{ .gravity_y = 0.5, .expand = .horizontal, .color_text = .{ .color = ui.style.text_dim } });

    wifi.lock();
    defer wifi.unlock();
    picker.draw(state, wifi, actions);
}

/// Soft colour behind everything, so there is something for the glass to show through.
fn wallpaper() void {
    const r = dvui.windowRectPixels();
    r.fill(.{}, .{ .color = .{ .color = ui.style.base } });
    const size = @min(r.w, r.h);
    const blobs = [_]struct { x: f32, y: f32, radius: f32, color: dvui.Color }{
        .{ .x = 0.78, .y = 0.30, .radius = 0.30, .color = ui.style.accent.opacity(0.55) },
        .{ .x = 0.25, .y = 0.70, .radius = 0.34, .color = (dvui.Color{ .r = 0x6c, .g = 0x4a, .b = 0xd6 }).opacity(0.45) },
        .{ .x = 0.62, .y = 0.92, .radius = 0.22, .color = (dvui.Color{ .r = 0xef, .g = 0x7d, .b = 0x57 }).opacity(0.40) },
    };
    for (blobs) |b| {
        const rad = b.radius * size;
        const blob: dvui.Rect.Physical = .{ .x = r.x + b.x * r.w - rad, .y = r.y + b.y * r.h - rad, .w = 2 * rad, .h = 2 * rad };
        blob.fill(.round(rad), .{ .color = .{ .color = b.color }, .fade = rad * 0.9 });
    }
}
