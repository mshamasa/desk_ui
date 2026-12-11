//! The look shared by every app here, as numbers: one place to change it. WIFI.md (apps/wifi-picker)
//! shows them in use; `theme` turns the colours into a dvui theme.
const dvui = @import("dvui");
const Palette = @import("Palette.zig");

// ---- colour -------------------------------------------------------------------------------------
//
// Set from the user's palette at start-up (`apply`, before building the dvui theme), then read
// each frame. Until then: the default palette.

/// The window behind everything.
pub var base: dvui.Color = Palette.default.base;
/// Raised surfaces: controls, fields.
pub var surface: dvui.Color = Palette.default.surface;
pub var text: dvui.Color = Palette.default.text;
pub var text_dim: dvui.Color = Palette.default.text_dim;
/// Accent: selection, the network you are on, the primary button.
pub var accent: dvui.Color = Palette.default.accent;
/// Text on `accent`.
pub var on_accent: dvui.Color = Palette.default.on_accent;
pub var danger: dvui.Color = Palette.default.danger;

// ---- glass: floating panels (dropdowns, popovers) -----------------------------------------------

/// The panel's fill. Translucent: what is behind shows through. With no blur behind it yet
/// (WIFI.md, "Later: frost") it stays fairly opaque so text over a busy background still reads;
/// once there is blur it can drop to about a third.
pub var glass_fill: dvui.Color = glassFill(Palette.default);
/// A hairline round the panel, lighter than it: the lit edge of the glass.
pub var glass_edge: dvui.Color = Palette.default.text.opacity(edge_alpha);
/// A row under the pointer.
pub var row_hover: dvui.Color = Palette.default.text.opacity(hover_alpha);
/// Separators inside a panel.
pub var hairline: dvui.Color = Palette.default.text.opacity(hairline_alpha);

const glass_alpha = 0.70;
// The washes are the text colour, faint: white-ish on a dark palette, ink on a light one.
const edge_alpha = 0.09;
const hover_alpha = 0.065;
const hairline_alpha = 0.07;

fn glassFill(p: Palette) dvui.Color {
    return p.panel.opacity(glass_alpha);
}

/// Puts `p` into effect. Call before `theme.dark()`, which reads these.
pub fn apply(p: Palette) void {
    base = p.base;
    surface = p.surface;
    text = p.text;
    text_dim = p.text_dim;
    accent = p.accent;
    on_accent = p.on_accent;
    danger = p.danger;
    glass_fill = glassFill(p);
    glass_edge = p.text.opacity(edge_alpha);
    row_hover = p.text.opacity(hover_alpha);
    hairline = p.text.opacity(hairline_alpha);
}

pub fn glassShadow(alpha: f32) dvui.Options.BoxShadow {
    return .{ .color = .black, .offset = .{ .x = 0, .y = 6 }, .fade = 18, .alpha = 0.45 * alpha };
}

// ---- shape --------------------------------------------------------------------------------------

/// Corner radii, natural pixels.
pub const radius_panel: f32 = 12;
pub const radius_control: f32 = 8;
pub const radius_row: f32 = 7;

/// Inset from a panel's edge to its rows.
pub const panel_padding: f32 = 6;
/// Inside a row.
pub const row_padding: dvui.Rect = .{ .x = 10, .y = 7, .w = 10, .h = 7 };
/// Between a control and the panel it opens.
pub const popover_gap: f32 = 6;

// ---- motion -------------------------------------------------------------------------------------

/// Where in its opening (0…1 of the spring) a panel's content starts to fade in, and how much
/// of the way it takes: the panel grows first, its rows arrive once there is room for them.
pub const content_fade_start: f32 = 0.45;
pub const content_fade_span: f32 = 0.4;
