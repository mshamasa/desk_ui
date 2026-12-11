//! The dvui theme built from `style`: dvui's Adwaita Dark with our colours and corners, so dvui's
//! own widgets (buttons, text entries, scrollbars) match the ones drawn here.
const dvui = @import("dvui");
const style = @import("style.zig");

pub fn dark() dvui.Theme {
    var t = dvui.Theme.builtin.adwaita_dark;
    t.name = "Desk Dark";
    t.focus = style.accent;
    t.text = style.text;
    t.fill = style.surface;
    t.border = style.hairline;
    t.text_select = style.accent.opacity(0.45);
    t.corner = .round(style.radius_control);

    t.window = .{ .fill = style.base, .text = style.text };
    t.control = .{
        .fill = style.surface,
        .fill_hover = style.surface.lerp(.white, 0.06),
        .fill_press = style.surface.lerp(.white, 0.1),
        .text = style.text,
        .border = style.hairline,
    };
    t.highlight = .{
        .fill = style.accent,
        .fill_hover = style.accent.lerp(.white, 0.12),
        .fill_press = style.accent.lerp(.black, 0.12),
        .text = style.on_accent,
        .border = style.accent,
    };
    return t;
}
