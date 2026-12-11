//! layershell: a Wayland surface as a layer of the desktop (wlr-layer-shell), the way bars, docks,
//! launchers and a bar's dropdowns are made. Unlike a window, a layer is placed by its anchors to
//! the screen's edges, stays above (or below) the windows, and is laid out around the bar.
//!
//! It gives the layer role to a `wl_surface` that someone else made and draws into — for us SDL's,
//! from a window created with SDL's "custom surface role" property — using that connection, on an
//! event queue of its own, so neither sees the other's events.
//!
//!     const layer = try layershell.Surface.create(wl_display, wl_surface);
//!     try layer.show(.{ .namespace = "my-menu", .anchor = .all, .keyboard = .exclusive });
//!     // size the drawing to layer.state().width/height, draw, present; each frame:
//!     _ = layer.dispatch();
//!     layer.hide();
//!
//! Wayland only, on compositors that offer the protocol (wlroots-based ones such as sway, Hyprland,
//! river, mango; KDE; not GNOME).

pub const Layer = enum(u32) { background = 0, bottom = 1, top = 2, overlay = 3 };

pub const Anchor = packed struct(u32) {
    top: bool = false,
    bottom: bool = false,
    left: bool = false,
    right: bool = false,
    _: u28 = 0,

    /// Stretched across the screen: the compositor gives it all the room the bar leaves.
    pub const all: Anchor = .{ .top = true, .bottom = true, .left = true, .right = true };
};

pub const Keyboard = enum(u32) {
    none = 0,
    /// Takes the keyboard while it is up (the top and overlay layers only).
    exclusive = 1,
    /// Gets the keyboard when clicked, like a window.
    on_demand = 2,
};

pub const Margin = struct { top: i32 = 0, right: i32 = 0, bottom: i32 = 0, left: i32 = 0 };

pub const ShowOptions = struct {
    /// Names the layer to the compositor, for its rules (blur, animations…).
    namespace: [:0]const u8,
    layer: Layer = .overlay,
    anchor: Anchor,
    /// 0 for a side anchored to both edges: the compositor fills it in.
    width: u32 = 0,
    height: u32 = 0,
    margin: Margin = .{},
    /// 0: keep clear of other layers' exclusive zones (sit below the bar) and claim none.
    exclusive_zone: i32 = 0,
    keyboard: Keyboard = .none,
};

/// Read with `state()`; `dispatch` updates it.
pub const State = extern struct {
    /// The size the compositor gave the layer, in surface (logical) pixels.
    width: u32,
    height: u32,
    configured: i32,
    /// The size changed since `takeResized` last said so.
    resized: i32,
    /// The compositor took the layer down (its screen went away, say): `hide`, then `show` again.
    closed: i32,
};

pub const Surface = opaque {
    pub const CreateError = error{
        /// The compositor does not offer wlr-layer-shell (GNOME), or the connection failed.
        NoLayerShell,
    };

    /// `display` is a `wl_display *`, `surface` a `wl_surface *` with no role yet.
    pub fn create(display: *anyopaque, surface: *anyopaque) CreateError!*Surface {
        return dk_layer_new(display, surface) orelse error.NoLayerShell;
    }

    pub fn destroy(self: *Surface) void {
        dk_layer_free(self);
    }

    /// Maps the layer and waits for its size (`state()`). Draw and present right after, and keep
    /// drawing at the size `state()` has: the layer shows from the first frame presented.
    pub fn show(self: *Surface, opts: ShowOptions) error{ShowFailed}!void {
        const o: Options = .{
            .namespace = opts.namespace.ptr,
            .layer = @intFromEnum(opts.layer),
            .anchor = @bitCast(opts.anchor),
            .width = opts.width,
            .height = opts.height,
            .margin_top = opts.margin.top,
            .margin_right = opts.margin.right,
            .margin_bottom = opts.margin.bottom,
            .margin_left = opts.margin.left,
            .exclusive_zone = opts.exclusive_zone,
            .keyboard = @intFromEnum(opts.keyboard),
        };
        if (dk_layer_show(self, &o) != 0) return error.ShowFailed;
    }

    /// Unmaps the layer. Do not present to the surface again until the next `show`.
    pub fn hide(self: *Surface) void {
        dk_layer_hide(self);
    }

    pub fn state(self: *Surface) *State {
        return dk_layer_state(self);
    }

    /// Handles what the compositor sent the layer since the connection was last read (the
    /// display's owner reads it; SDL does in its event pump). False if the connection failed.
    pub fn dispatch(self: *Surface) bool {
        return dk_layer_dispatch(self) >= 0;
    }

    /// The new size, once, after the compositor changed it.
    pub fn takeResized(self: *Surface) ?struct { w: u32, h: u32 } {
        const s = self.state();
        if (s.resized == 0) return null;
        s.resized = 0;
        return .{ .w = s.width, .h = s.height };
    }
};

const Options = extern struct {
    namespace: [*:0]const u8,
    layer: u32,
    anchor: u32,
    width: u32,
    height: u32,
    margin_top: i32,
    margin_right: i32,
    margin_bottom: i32,
    margin_left: i32,
    exclusive_zone: i32,
    keyboard: u32,
};

extern fn dk_layer_new(display: *anyopaque, surface: *anyopaque) ?*Surface;
extern fn dk_layer_free(l: *Surface) void;
extern fn dk_layer_state(l: *Surface) *State;
extern fn dk_layer_show(l: *Surface, o: *const Options) c_int;
extern fn dk_layer_hide(l: *Surface) void;
extern fn dk_layer_dispatch(l: *Surface) c_int;
