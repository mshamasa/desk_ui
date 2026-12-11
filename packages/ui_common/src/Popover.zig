//! A floating glass panel that springs open out of the control that opened it — a dropdown, a
//! menu, a status-bar popover.
//!
//! * **Grows out of its anchor.** Its rect is carried from the anchor's to its own on a `Spring`,
//!   pinned to the anchor's corner (the right one with `.end`), swinging a little past full size
//!   before it settles. Its corners carry the anchor's roundness into the panel's.
//! * **Content arrives second.** The panel fades in fast; its rows fade in over the back half of
//!   the opening, once there is room for them (`style.content_fade_*`). Closing runs it backwards,
//!   on a spring with no swing.
//! * **Glass.** A translucent fill, a lit hairline edge and a soft shadow (`style.glass_*`).
//! * **Dismissal.** Escape, or a click outside both the panel and its anchor, sets `open` false.
//!   The anchor's own click is the caller's to handle (usually a toggle).
//!
//! Built on dvui's `FloatingWidget`, given a rect we choose each frame, so the panel's subwindow
//! — what clicks hit — is the rect being drawn, mid-animation included. dvui's `FloatingMenu`
//! places itself, which is why this is not one.
//!
//!     if (ui.popover(@src(), .{ .anchor = button_rect, .open = &open }, .{})) |pop| {
//!         defer pop.deinit();
//!         // rows…
//!     }
const std = @import("std");
const dvui = @import("dvui");
const Spring = @import("Spring.zig");
const style = @import("style.zig");

const Rect = dvui.Rect;
const Popover = @This();

pub const Align = enum {
    /// Left edges line up; grows right and down.
    start,
    /// Right edges line up; grows left and down. For controls at the right of a bar.
    end,
};

pub const InitOptions = struct {
    /// The control that opens it (its border rect, physical pixels).
    anchor: Rect.Physical,
    /// Open or closed. Set false here on Escape or a click outside.
    open: *bool,
    /// Natural pixels. Its height is its content's.
    width: f32 = 320,
    @"align": Align = .end,
};

fw: dvui.FloatingWidget = undefined,
box: *dvui.BoxWidget = undefined,
id: dvui.Id,
open: *bool,
anchor: Rect.Physical,
prev_alpha: f32,
prev_clip: Rect.Physical = undefined,

/// The panel, while open or still closing; null once it has closed. Call `deinit` on it.
pub fn popover(src: std.builtin.SourceLocation, init_opts: InitOptions, opts: dvui.Options) ?*Popover {
    // The same id the FloatingWidget below gets: its data and ours live and die together.
    const id = dvui.parentGet().extendId(src, opts.idExtra());
    const open = init_opts.open.*;
    const target: f32 = if (open) 1 else 0;

    var spring = dvui.dataGet(null, id, "_spring", Spring) orelse Spring{};
    if (!open and spring.pos <= 0.001) return null;
    const opening = open and spring.pos <= 0.001 and spring.vel == 0;

    spring.step(target, dvui.secondsSinceLastFrame(), if (open) .open else .close);
    if (!open) spring.pos = @max(spring.pos, 0);
    if (spring.resting(target)) spring.snap(target) else dvui.refresh(null, @src(), id);
    dvui.dataSet(null, id, "_spring", spring);
    if (!open and spring.pos <= 0.001) return null;

    const self = dvui.widgetAlloc(Popover);
    self.* = .{ .id = id, .open = init_opts.open, .anchor = init_opts.anchor, .prev_alpha = dvui.currentWindow().alpha };
    self.init(src, init_opts, opts, spring.pos, opening);
    return self;
}

fn init(self: *Popover, src: std.builtin.SourceLocation, init_opts: InitOptions, opts: dvui.Options, p: f32, opening: bool) void {
    const t = std.math.clamp(p, 0, 1);
    const inset = style.panel_padding + 1; // padding and the hairline border
    const anchor = init_opts.anchor.toNatural();

    // Its content's size, as last frame laid it out. Unknown on the first frame of an opening:
    // then it opens to the anchor's size, invisibly, and knows by the next.
    const content: ?dvui.Size = if (dvui.dataGet(null, self.id, "_content", dvui.Id)) |cid| dvui.minSizeGet(cid) else null;

    var full: Rect.Natural = .{
        .x = switch (init_opts.@"align") {
            .start => anchor.x,
            .end => anchor.x + anchor.w - init_opts.width,
        },
        .y = anchor.y + anchor.h + style.popover_gap,
        .w = init_opts.width,
        .h = if (content) |c| c.h + 2 * inset else anchor.h,
    };
    full = dvui.placeOnScreen(dvui.windowRect(), .{}, .none, full);

    // Size follows the spring past 1 (the swing); position stops at full, so the swing grows the
    // panel away from its anchor instead of shifting it.
    const w = lerp(anchor.w, full.w, p);
    const h = lerp(anchor.h, full.h, p);
    const top = lerp(anchor.y, full.y, t);
    const x = switch (init_opts.@"align") {
        .start => lerp(anchor.x, full.x, t),
        .end => lerp(anchor.x + anchor.w, full.x + full.w, t) - w,
    };
    const radius = lerp(@min(anchor.w, anchor.h) / 2, style.radius_panel, t);

    const panel_alpha = std.math.clamp(p * 2.5, 0, 1);
    const content_alpha = if (content == null) 0 else std.math.clamp((p - style.content_fade_start) / style.content_fade_span, 0, 1);

    dvui.alphaSet(self.prev_alpha * panel_alpha);
    self.fw.init(src, .{}, (dvui.Options{
        .background = true,
        .color_fill = .{ .color = style.glass_fill },
        .border = .all(1),
        .color_border = .{ .color = style.glass_edge },
        .corners = .round(radius),
        .box_shadow = style.glassShadow(1),
        .padding = .all(style.panel_padding),
    }).override(opts).override(.{ .rect = .{ .x = x, .y = top, .w = w, .h = h } }));

    // Keys go to the focused subwindow, and dvui's plain floating widget never takes focus: take
    // it when opening (so Escape works at once) and on a click inside (so typing reaches a field).
    const fw_id = self.fw.data().id;
    if (opening) dvui.focusSubwindow(fw_id, null);
    const rs = self.fw.data().rectScale();
    for (dvui.events()) |*e| {
        if (e.evt == .mouse and e.evt.mouse.action == .focus and dvui.eventMatch(e, .{ .id = fw_id, .r = rs.r }))
            dvui.focusSubwindow(fw_id, e.num);
    }

    // Rows keep their full width while the panel grows, pinned to the side it grows from, and
    // are cut off at its edge rather than squeezed.
    self.prev_clip = dvui.clip(self.fw.data().borderRectScale().r);
    dvui.alphaSet(self.prev_alpha * content_alpha);
    const cw = full.w - 2 * inset;
    const avail = w - 2 * inset;
    self.box = dvui.box(@src(), .{ .dir = .vertical }, .{
        .rect = .{
            .x = switch (init_opts.@"align") {
                .start => 0,
                .end => avail - cw,
            },
            .y = 0,
            .w = cw,
            .h = if (content) |c| c.h else 0,
        },
    });
    dvui.dataSet(null, self.id, "_content", self.box.data().id);
}

/// Start closing, as Escape would: after choosing something from it, say.
pub fn close(self: *Popover) void {
    if (!self.open.*) return;
    self.open.* = false;
    dvui.refresh(null, @src(), self.id);
}

pub fn deinit(self: *Popover) void {
    defer if (dvui.widgetIsAllocated(self)) dvui.widgetFree(self);
    defer self.* = undefined;

    self.box.deinit();
    dvui.clipSet(self.prev_clip);

    // After the rows, so a click or key they took is not taken again here.
    const panel = self.fw.data().borderRectScale().r;
    for (dvui.events()) |*e| {
        switch (e.evt) {
            .mouse => |m| if (m.action == .focus and !panel.contains(m.p) and !self.anchor.contains(m.p)) self.close(),
            .key => |k| if (!e.handled and k.code == .escape and k.action == .down) {
                e.handle(@src(), self.fw.data());
                self.close();
            },
            else => {},
        }
    }

    self.fw.deinit();
    dvui.alphaSet(self.prev_alpha);
}

fn lerp(a: f32, b: f32, t: f32) f32 {
    return a + (b - a) * t;
}
