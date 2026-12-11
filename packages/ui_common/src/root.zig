//! ui_common: the look and the shared widgets of every desk_ui app, on dvui.
//!
//! The consumer supplies dvui: `ui_common.addImport("dvui", dvui_module)` in its build.zig, so the
//! app and this package draw with the one dvui (and the one backend) the app picked.
pub const style = @import("style.zig");
pub const theme = @import("theme.zig");
pub const Palette = @import("Palette.zig");
pub const Spring = @import("Spring.zig");
pub const Popover = @import("Popover.zig");
pub const popover = Popover.popover;

const widgets = @import("widgets.zig");
pub const rowOptions = widgets.rowOptions;
pub const hairline = widgets.hairline;
pub const signalBars = widgets.signalBars;
pub const barsLit = widgets.barsLit;

test {
    _ = Spring;
    _ = Palette;
    _ = widgets;
}
