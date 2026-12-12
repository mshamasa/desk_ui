//! The Wi-Fi control and its dropdown, as WIFI.md describes them, drawn each frame from `Wifi`.
//!
//! Drawing happens under `Wifi`'s lock, so what the user asks for is collected in `Actions` and
//! carried out after it is released (`apply`): starting a job takes the lock too.
const std = @import("std");
const dvui = @import("dvui");
const ui = @import("ui_common");
const netwifi = @import("netwifi");
const Wifi = @import("Wifi.zig");

const style = ui.style;

/// What the UI remembers between frames.
pub const State = struct {
    open: bool = false,
    /// The network whose password field is showing.
    asking: ?Wifi.Ssid = null,
    /// The field just appeared: empty it and give it focus.
    asking_fresh: bool = false,
    /// Show the password as typed.
    reveal: bool = false,
    /// The last join attempt already acted on (`Wifi.Attempt.seq`).
    seen_attempt: u32 = 0,

    fn ask(self: *State, ssid: Wifi.Ssid) void {
        self.asking = ssid;
        self.asking_fresh = true;
        self.reveal = false;
    }
};

pub const Actions = struct {
    scan: ?struct { rescan: bool } = null,
    join: ?Wifi.JoinRequest = null,
    /// Backing for `join.password`, wiped by `apply`.
    password_buf: [64]u8 = undefined,
};

/// The bar's Wi-Fi control and, while open, its dropdown. Call with `wifi` locked.
pub fn draw(state: *State, wifi: *Wifi, actions: *Actions) void {
    const anchor = control(state, wifi, actions);
    _ = dropdown(state, wifi, actions, anchor);
}

/// The dropdown alone, growing out of `anchor` (physical pixels): for when the control is someone
/// else's, like a Waybar module. False once it has closed and finished animating. Call with `wifi`
/// locked.
pub fn dropdown(state: *State, wifi: *Wifi, actions: *Actions, anchor: dvui.Rect.Physical) bool {
    react(state, wifi);
    defer if (!state.open) {
        state.asking = null;
    };
    const pop = ui.popover(@src(), .{ .anchor = anchor, .open = &state.open, .width = 340 }, .{ .tag = "wifi-dropdown" }) orelse return false;
    defer pop.deinit();
    content(state, wifi, actions);
    return true;
}

/// Starts what the frame asked for. Call with `wifi` unlocked.
pub fn apply(actions: *Actions, wifi: *Wifi) void {
    defer std.crypto.secureZero(u8, &actions.password_buf);
    if (actions.scan) |s| wifi.startScan(s.rescan);
    if (actions.join) |j| wifi.startJoin(j);
}

/// Act on a join that just finished: a password that did not work asks again, success puts the
/// field away.
fn react(state: *State, wifi: *Wifi) void {
    const last = wifi.last orelse return;
    if (last.seq == state.seen_attempt) return;
    state.seen_attempt = last.seq;
    switch (last.result.outcome) {
        .connected => state.asking = null,
        .bad_password => if (state.asking == null or !state.asking.?.eql(last.ssid.slice())) state.ask(last.ssid),
        else => {},
    }
}

/// The control in the bar: signal bars and the network's name. Returns its rect, which the
/// dropdown grows out of.
fn control(state: *State, wifi: *Wifi, actions: *Actions) dvui.Rect.Physical {
    const active = if (wifi.scan) |*s| s.active() else null;

    var bw: dvui.ButtonWidget = undefined;
    bw.init(@src(), .{}, ui.rowOptions().override(.{
        .tag = "wifi-control",
        .expand = .none,
        .gravity_y = 0.5,
        .corners = .round(style.radius_control),
        .padding = .{ .x = 10, .y = 6, .w = 10, .h = 6 },
        .color_fill = .{ .color = if (state.open) style.row_hover else .transparent },
    }));
    bw.processEvents();
    bw.drawBackground();
    {
        var row = dvui.box(@src(), .{ .dir = .horizontal }, .{});
        defer row.deinit();
        ui.signalBars(@src(), if (active) |n| n.signal else 0, .{ .margin = .{ .w = 8 } });
        const name = if (active) |n| n.ssid else if (wifi.scan == null and wifi.scan_error == null) "Wi-Fi" else "Not connected";
        dvui.labelNoFmt(@src(), name, .{}, .{ .gravity_y = 0.5, .padding = .{} });
    }
    if (bw.clicked()) {
        state.open = !state.open;
        // The list from the last scan shows at once; a fresh one replaces it in a few seconds.
        if (state.open) actions.scan = .{ .rescan = true };
    }
    bw.drawFocus();
    const rect = bw.data().borderRectScale().r;
    bw.deinit();
    return rect;
}

fn content(state: *State, wifi: *Wifi, actions: *Actions) void {
    header(wifi, actions);
    ui.hairline(@src(), .{});

    const scan = if (wifi.scan) |*s| s else {
        if (wifi.scan_error) |err| {
            message(@src(), switch (err) {
                error.BackendMissing => "NetworkManager (nmcli) was not found.",
                else => "Could not list networks. Is Wi-Fi on?",
            }, style.danger);
        } else {
            message(@src(), "Looking for networks…", style.text_dim);
        }
        return;
    };
    if (scan.networks.len == 0) {
        message(@src(), "No networks in range.", style.text_dim);
        return;
    }

    // No background of its own: the rows sit on the glass.
    var scroll = dvui.scrollArea(@src(), .{ .horizontal = .none }, .{ .expand = .horizontal, .max_size_content = .height(380), .background = false });
    defer scroll.deinit();

    // A click is seen as its row is drawn: one on a row below an open panel moves the panel after it
    // was drawn this frame. Draw the moved one next frame, not a second one now.
    var panel_drawn = false;
    for (scan.networks, 0..) |*net, i| {
        const joining = if (wifi.joining) |j| j.eql(net.ssid) else false;
        if (networkRow(i, net, joining)) {
            if (net.active or joining) {
                // Already on it, or on the way.
            } else if (net.secured and !net.known) {
                const asking_this = if (state.asking) |a| a.eql(net.ssid) else false;
                if (asking_this) state.asking = null else state.ask(.init(net.ssid));
            } else {
                state.asking = null;
                actions.join = .{ .ssid = .init(net.ssid), .known = net.known, .secured = net.secured };
            }
            dvui.refresh(null, @src(), null);
        }
        if (state.asking) |a| if (!panel_drawn and a.eql(net.ssid)) {
            passwordPanel(state, wifi, net, joining, actions);
            panel_drawn = true;
        };
    }

    if (wifi.last) |last| switch (last.result.outcome) {
        .connected, .bad_password => {},
        .not_found => message(@src(), "That network is out of range.", style.danger),
        .timed_out => message(@src(), "Joining took too long. Try again closer to the router.", style.danger),
        .failed => message(@src(), if (last.result.detail().len > 0) last.result.detail() else "Could not join.", style.danger),
    };
}

fn header(wifi: *Wifi, actions: *Actions) void {
    var hb = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal, .padding = .{ .x = 10, .y = 6, .w = 4, .h = 2 } });
    defer hb.deinit();

    dvui.labelNoFmt(@src(), "Wi-Fi", .{}, .{ .font = .theme(.heading), .gravity_y = 0.5, .expand = .horizontal, .padding = .{} });
    if (wifi.scanning) {
        dvui.spinner(@src(), .{ .min_size_content = .{ .w = 16, .h = 16 }, .gravity_y = 0.5, .margin = .{ .x = 6, .y = 6, .w = 6, .h = 6 }, .color_text = .{ .color = style.text_dim } });
    } else if (dvui.buttonIcon(@src(), "Scan again", dvui.entypo.cycle, .{}, .{ .fill_color = .{ .color = style.text_dim } }, ui.rowOptions().override(.{
        .expand = .none,
        .gravity_y = 0.5,
        .padding = .all(6),
        .min_size_content = .{ .h = 14 },
    }))) {
        actions.scan = .{ .rescan = true };
    }
}

/// Names the first rows, for tests to find them (`dvui.tagGet`).
const row_tags = [_][]const u8{ "wifi-row-0", "wifi-row-1", "wifi-row-2", "wifi-row-3", "wifi-row-4", "wifi-row-5" };

/// One network: signal, name, and what state it is in. True when clicked.
fn networkRow(i: usize, net: *const netwifi.Network, joining: bool) bool {
    var bw: dvui.ButtonWidget = undefined;
    bw.init(@src(), .{}, ui.rowOptions().override(.{ .id_extra = i, .tag = if (i < row_tags.len) row_tags[i] else null }));
    bw.processEvents();
    bw.drawBackground();
    {
        var row = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal });
        defer row.deinit();

        const tint: dvui.Color = if (net.active) style.accent else style.text;
        ui.signalBars(@src(), net.signal, .{ .color_text = .{ .color = tint }, .margin = .{ .w = 12 } });
        dvui.labelNoFmt(@src(), net.ssid, .{}, .{
            .expand = .horizontal,
            .gravity_y = 0.5,
            .padding = .{},
            .color_text = .{ .color = tint },
            .font = if (net.active) .theme(.heading) else null,
        });

        const icon_opts: dvui.Options = .{ .gravity_y = 0.5, .min_size_content = .{ .h = 13 }, .margin = .{ .x = 8 } };
        if (joining) {
            dvui.spinner(@src(), .{ .min_size_content = .{ .w = 14, .h = 14 }, .gravity_y = 0.5, .margin = .{ .x = 8 }, .color_text = .{ .color = style.accent } });
        } else if (net.active) {
            dvui.icon(@src(), "Connected", dvui.entypo.check, .{ .fill_color = .{ .color = style.accent } }, icon_opts);
        }
        if (net.secured) {
            dvui.icon(@src(), "Secured", dvui.entypo.lock, .{ .fill_color = .{ .color = style.text_dim } }, icon_opts.override(.{ .min_size_content = .{ .h = 11 } }));
        }
    }
    const clicked = bw.clicked();
    bw.drawFocus();
    bw.deinit();
    return clicked;
}

/// Under the network's row: a password field and Join, opened in place rather than in a dialog
/// so the list stays where it was.
fn passwordPanel(state: *State, wifi: *Wifi, net: *const netwifi.Network, joining: bool, actions: *Actions) void {
    var panel = dvui.box(@src(), .{ .dir = .vertical }, .{
        .expand = .horizontal,
        .margin = .{ .x = 6, .y = 2, .w = 6, .h = 8 },
        .padding = .all(8),
        .background = true,
        .corners = .round(style.radius_control),
        .color_fill = .{ .color = style.row_hover },
    });
    defer panel.deinit();

    const wrong = if (wifi.last) |last| last.result.outcome == .bad_password and last.ssid.eql(net.ssid) and !state.asking_fresh else false;

    var submitted = false;
    // What is typed, copied out of the field before it goes; wiped when this returns.
    var typed_buf: [64]u8 = undefined;
    defer std.crypto.secureZero(u8, &typed_buf);
    var typed: []const u8 = "";
    {
        var hb = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal });
        defer hb.deinit();

        var te = dvui.textEntry(@src(), .{
            .text = .{ .internal = .{ .limit = 63 } },
            .placeholder = "Password",
            .password_char = if (state.reveal) null else "•",
        }, .{ .expand = .horizontal, .gravity_y = 0.5, .tag = "wifi-password" });
        if (state.asking_fresh) {
            te.textSet("", false);
            dvui.focusWidget(te.data().id, null, null);
            state.asking_fresh = false;
        }
        submitted = te.enter_pressed;
        const text = te.getText();
        @memcpy(typed_buf[0..text.len], text);
        typed = typed_buf[0..text.len];
        te.deinit();

        if (dvui.buttonIcon(@src(), if (state.reveal) "Hide password" else "Show password", if (state.reveal) dvui.entypo.eye_with_line else dvui.entypo.eye, .{}, .{ .fill_color = .{ .color = style.text_dim } }, ui.rowOptions().override(.{
            .expand = .none,
            .gravity_y = 0.5,
            .padding = .all(7),
            .margin = .{ .x = 4 },
            .min_size_content = .{ .h = 14 },
        }))) state.reveal = !state.reveal;
    }

    if (wrong) message(@src(), "That password didn't work. Try again.", style.danger);

    {
        var hb = dvui.box(@src(), .{ .dir = .horizontal }, .{ .gravity_x = 1, .margin = .{ .y = 8 } });
        defer hb.deinit();
        // Both buttons get the same box (a margin given here replaces dvui's default on all four
        // sides) and the same width, so they line up.
        const button: dvui.Options = .{ .margin = .{ .x = 6 }, .gravity_y = 0.5, .min_size_content = .{ .w = 52 } };
        if (dvui.button(@src(), "Cancel", .{}, button)) state.asking = null;
        if (joining) {
            dvui.spinner(@src(), .{ .min_size_content = .{ .w = 16, .h = 16 }, .gravity_y = 0.5, .margin = .{ .x = 6 + 24, .w = 24 }, .color_text = .{ .color = style.accent } });
        } else if (dvui.button(@src(), "Join", .{}, button.override(.{ .style = .highlight, .tag = "wifi-join" }))) {
            submitted = true;
        }
    }

    if (submitted and !joining and typed.len > 0) {
        @memcpy(actions.password_buf[0..typed.len], typed);
        actions.join = .{
            .ssid = .init(net.ssid),
            .known = net.known,
            .secured = net.secured,
            .password = actions.password_buf[0..typed.len],
        };
    }
}

fn message(src: std.builtin.SourceLocation, text: []const u8, color: dvui.Color) void {
    var tl = dvui.textLayout(src, .{}, .{ .expand = .horizontal, .background = false, .padding = .{ .x = 10, .y = 6, .w = 10, .h = 6 }, .color_text = .{ .color = color } });
    tl.addText(text, .{});
    tl.deinit();
}
