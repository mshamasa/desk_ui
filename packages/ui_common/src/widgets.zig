//! Small widgets and option sets shared by the apps.
const std = @import("std");
const dvui = @import("dvui");
const style = @import("style.zig");

/// A row inside a panel: no fill until the pointer is over it, then a rounded wash. The label
/// keeps its colour under the pointer — a row that lights up *and* recolours its text reads as
/// two things happening.
pub fn rowOptions() dvui.Options {
    return .{
        .expand = .horizontal,
        .corners = .round(style.radius_row),
        .padding = style.row_padding,
        .margin = .{},
        .border = .{},
        .background = true,
        .color_fill = .{ .color = .transparent },
        .color_fill_hover = .{ .color = style.row_hover },
        .color_fill_press = .{ .color = style.row_hover.opacity(1.6) },
        .color_text = .{ .color = style.text },
        .color_text_hover = .{ .color = style.text },
    };
}

/// A hairline between groups of rows in a panel.
pub fn hairline(src: std.builtin.SourceLocation, opts: dvui.Options) void {
    _ = dvui.separator(src, (dvui.Options{
        .expand = .horizontal,
        .min_size_content = .{ .h = 1 },
        .margin = .{ .x = 4, .y = 4, .w = 4, .h = 4 },
        .color_fill = .{ .color = style.hairline },
    }).override(opts));
}

/// Four bars rising left to right, lit up to `strength` (0…100): Wi-Fi, cellular, any signal.
/// Lit bars take `opts.color_text` (default the theme's text), unlit ones a faint version of it.
pub fn signalBars(src: std.builtin.SourceLocation, strength: u8, opts: dvui.Options) void {
    var wd = dvui.WidgetData.init(src, .{}, (dvui.Options{
        .min_size_content = .{ .w = 16, .h = 12 },
        .gravity_y = 0.5,
    }).override(opts));
    wd.register();

    const lit_color = if (opts.color_text) |c| c.toColor() else dvui.themeGet().text;
    const rs = wd.contentRectScale();
    const r = rs.r;
    const gap = @round(1.5 * rs.s);
    const bar_w = (r.w - 3 * gap) / 4;
    const lit = barsLit(strength);
    for (0..4) |i| {
        const fi: f32 = @floatFromInt(i);
        const bh = r.h * (0.34 + 0.22 * fi);
        const bar: dvui.Rect.Physical = .{ .x = r.x + fi * (bar_w + gap), .y = r.y + r.h - bh, .w = bar_w, .h = bh };
        const c = if (i < lit) lit_color else lit_color.opacity(0.25);
        bar.fill(.round(@min(bar_w / 2, 1.5 * rs.s)), .{ .color = .{ .color = c } });
    }

    wd.minSizeSetAndRefresh();
    wd.minSizeReportToParent();
}

/// How many of four bars a signal of `strength` (0…100) lights: at least one for anything heard.
pub fn barsLit(strength: u8) usize {
    if (strength == 0) return 0;
    if (strength >= 75) return 4;
    if (strength >= 50) return 3;
    if (strength >= 25) return 2;
    return 1;
}

test barsLit {
    try std.testing.expectEqual(0, barsLit(0));
    try std.testing.expectEqual(1, barsLit(10));
    try std.testing.expectEqual(2, barsLit(25));
    try std.testing.expectEqual(4, barsLit(100));
}
