//! The look shared by every app here, as numbers: one place to change it. WIFI.md (apps/wifi-picker)
//! shows them in use; `theme` turns the colours into a dvui theme.
const dvui = @import("dvui");

// ---- colour -------------------------------------------------------------------------------------

/// The window behind everything.
pub const base: dvui.Color = .{ .r = 0x16, .g = 0x18, .b = 0x1d };
/// Raised surfaces: controls, fields.
pub const surface: dvui.Color = .{ .r = 0x24, .g = 0x27, .b = 0x30 };
pub const text: dvui.Color = .{ .r = 0xe8, .g = 0xe9, .b = 0xee };
pub const text_dim: dvui.Color = .{ .r = 0x9a, .g = 0x9e, .b = 0xac };
/// Accent: selection, the network you are on, the primary button.
pub const accent: dvui.Color = .{ .r = 0x2f, .g = 0xb3, .b = 0x87 };
pub const danger: dvui.Color = .{ .r = 0xe5, .g = 0x6b, .b = 0x6f };

// ---- glass: floating panels (dropdowns, popovers) -----------------------------------------------

/// The panel's fill. Translucent: what is behind shows through. With no blur behind it yet
/// (WIFI.md, "Later: frost") it stays fairly opaque so text over a busy background still reads;
/// once there is blur it can drop to about a third.
pub const glass_fill: dvui.Color = .{ .r = 0x1c, .g = 0x1f, .b = 0x27, .a = 178 };
/// A hairline round the panel, lighter than it: the lit edge of the glass.
pub const glass_edge: dvui.Color = .{ .r = 0xff, .g = 0xff, .b = 0xff, .a = 22 };
/// A row under the pointer.
pub const row_hover: dvui.Color = .{ .r = 0xff, .g = 0xff, .b = 0xff, .a = 16 };
/// Separators inside a panel.
pub const hairline: dvui.Color = .{ .r = 0xff, .g = 0xff, .b = 0xff, .a = 18 };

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
