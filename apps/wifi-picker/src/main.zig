//! wifi-picker: the Wi-Fi dropdown of WIFI.md, dropping out of a bar when its Wi-Fi module is
//! clicked. For Waybar:
//!
//!     "network": { …, "on-click": "wifi-picker" }
//!
//! Each run toggles the dropdown. The one that opens it goes on in the background and lives as
//! long as the dropdown is up; later runs hand it their command (`instance.zig`).
//!
//! The dropdown is drawn on a Wayland layer (`layershell`): a transparent sheet over the screen
//! below the bar, above the windows, holding the keyboard while it is up. A click on it outside the
//! panel closes the dropdown, as Escape does; once it has finished closing, the picker exits,
//! killing a scan still running; if a join is running, it takes the layer down and exits when
//! the join ends.
//!
//! `preview.zig` is the same dropdown in an ordinary window, under a stand-in bar.
//!
//! The calls, as a tree: `main.md`.
const std = @import("std");
const dvui = @import("dvui");
const ui = @import("ui_common");
const layershell = @import("layershell");
const Wifi = @import("Wifi.zig");
const picker = @import("picker.zig");
const instance = @import("instance.zig");

const SDLBackend = dvui.backend;
const c = SDLBackend.c;
const log = std.log.scoped(.wifi_picker);

const usage =
    \\Usage: wifi-picker [--right N] [--theme NAME|FILE] [--foreground] [--quit]
    \\
    \\Opens the Wi-Fi dropdown below the bar, or closes it if it is open. The picker runs in the
    \\background while the dropdown is up, logging to $XDG_RUNTIME_DIR/desk_ui-wifi-picker.log.
    \\
    \\  --right N      put the dropdown's right edge N pixels from the screen's right edge
    \\                 (default 8)
    \\  --theme NAME   colours: desk, tokyo-night, gruvbox-dark, catppuccin-mocha, or the path
    \\    or FILE      of a theme file (default: $XDG_CONFIG_HOME/desk_ui/theme.zon, if there is one)
    \\  --foreground   opening, keep the picker in this terminal, logging here
    \\  --quit         close the dropdown and stop the picker at once
    \\
;

/// Names the layer to the compositor, for its rules (blur, no open animation…).
const namespace = "desk_ui.wifi-picker";

const Config = struct {
    /// Logical pixels from the screen's right edge to the dropdown's.
    right: f32 = 8,
    command: instance.Command = .toggle,
    /// Starting the picker, stay in the terminal instead of going to the background.
    foreground: bool = false,
    /// A preset or a theme file, instead of the one in ~/.config.
    theme: ?[]const u8 = null,
};

/// Where the dropdown is drawn: an SDL window on a Wayland layer, and dvui's backend over it.
/// Call `backend.backend()` only once the Screen is where it stays: dvui keeps a pointer to it.
const Screen = struct {
    window: *c.SDL_Window,
    renderer: *c.SDL_Renderer,
    backend: SDLBackend,
    layer: *layershell.Surface,

    fn open(io: std.Io) !Screen {
        // std reads the environment the first time anything goes to stderr (a log line, a
        // panic's trace), and SDL edits it as it starts, after which reading it crashes: have it
        // read now.
        _ = std.debug.lockStderr(&.{});
        std.debug.unlockStderr();

        // Layers are Wayland's.
        _ = c.SDL_SetHint(c.SDL_HINT_VIDEO_DRIVER, "wayland");
        try SDLBackend.initSDL();
        errdefer c.SDL_Quit();
        const window = try createWindow();
        errdefer c.SDL_DestroyWindow(window);
        const renderer = try createRenderer(window);
        errdefer c.SDL_DestroyRenderer(renderer);
        const layer = try createLayer(window);

        var backend = SDLBackend.init(io, window, renderer);
        backend.clear_window_on_begin = true; // to transparent: only the panel shows
        return .{ .window = window, .renderer = renderer, .backend = backend, .layer = layer };
    }

    fn close(self: *Screen) void {
        self.layer.destroy();
        self.backend.deinit();
        c.SDL_DestroyRenderer(self.renderer);
        c.SDL_DestroyWindow(self.window);
        c.SDL_Quit();
    }
};

/// Commands from other runs, handed over by the listener thread.
const Inbox = struct {
    win: *dvui.Window,
    /// A `Command`, or 0 for none.
    pending: std.atomic.Value(u8) = .init(0),

    fn put(self: *Inbox, cmd: instance.Command) void {
        self.pending.store(@backingInt(cmd), .release);
    }

    fn take(self: *Inbox) ?instance.Command {
        return std.enums.fromInt(instance.Command, self.pending.swap(0, .acquire));
    }

    /// Starts the listener thread. It runs until the process ends.
    fn startListening(self: *Inbox, io: std.Io, server: *std.Io.net.Server) !void {
        const listener = try std.Thread.spawn(.{}, listen, .{ self, io, server });
        listener.detach(); // blocked in accept until the process ends
    }

    fn listen(self: *Inbox, io: std.Io, server: *std.Io.net.Server) void {
        while (true) {
            const cmd = instance.accept(io, server) catch |err| {
                log.err("listening for clicks stopped: {t}", .{err});
                return;
            } orelse continue;
            self.put(cmd);
            // Wakes the main loop (safe from another thread).
            dvui.refresh(self.win, @src(), null);
        }
    }
};

const App = struct {
    wifi: *Wifi,
    layer: *layershell.Surface,
    window: *c.SDL_Window,
    right: f32,
    state: picker.State = .{},
    /// The layer is up.
    shown: bool = false,

    /// The picker's loop. Returns on `--quit`, when SDL is told to quit, or when the dropdown has
    /// closed with no join left to see through.
    fn run(self: *App, inbox: *Inbox, win: *dvui.Window, backend: *SDLBackend, running: *const bool) !void {
        var interrupted = false;
        while (running.*) {
            if (inbox.take()) |cmd| {
                if (!self.applyCommand(cmd)) return;
            }

            if (!self.shown) {
                // Closed. Done, unless a join is still running: NetworkManager would finish it
                // without us, but a failed one leaves a profile behind to clean up (netwifi does).
                if (!self.joining()) return;
                // Out of sight until it ends (or another click opens the dropdown again).
                if (!sleepUntilEvent()) return;
                interrupted = true;
                continue;
            }

            if (!self.layerChanges()) continue;
            interrupted = try self.drawAndWait(win, backend, interrupted);
        }
    }

    /// Does what another run asked. False for `.quit`.
    fn applyCommand(self: *App, cmd: instance.Command) bool {
        switch (cmd) {
            .toggle => if (self.state.open) self.close() else self.open(),
            .open => self.open(),
            .close => self.close(),
            .quit => return false,
        }
        return true;
    }

    /// Draws one frame, then waits for the next event or animation step. True if an event ended
    /// the wait early. Once the dropdown has closed and finished animating, takes the layer down
    /// instead of waiting.
    fn drawAndWait(self: *App, win: *dvui.Window, backend: *SDLBackend, interrupted: bool) !bool {
        const nstime = win.beginWait(interrupted);
        try win.begin(nstime);
        try backend.addAllEvents(win);
        const up = self.frame();
        const end_micros = try win.end(.{});
        if (!up) {
            // Closed and done animating: take the (now empty) layer down.
            self.hide();
            return interrupted;
        }
        return try backend.waitEventTimeout(win.waitTime(end_micros));
    }

    fn open(self: *App) void {
        if (self.state.open) return;
        if (!self.shown) {
            self.layer.show(.{
                .namespace = namespace,
                .layer = .overlay,
                .anchor = .all,
                .keyboard = .exclusive,
            }) catch |err| {
                log.err("cannot put the dropdown on screen: {t}", .{err});
                return;
            };
            self.shown = true;
            self.fitWindow();
        }
        self.state.open = true;
        // The last list shows at once; a fresh scan replaces it in a few seconds.
        self.wifi.startScan(true);
    }

    fn close(self: *App) void {
        self.state.open = false;
    }

    fn joining(self: *App) bool {
        self.wifi.lock();
        defer self.wifi.unlock();
        return self.wifi.joining != null;
    }

    fn hide(self: *App) void {
        // Whatever comes next (exit, or a join seen through), a fresh list is of use to no one.
        self.wifi.cancelScan();
        self.layer.hide();
        self.shown = false;
        self.state.open = false;
    }

    /// Follows what the compositor did to the layer. False if it took the layer down.
    fn layerChanges(self: *App) bool {
        if (!self.layer.dispatch() or self.layer.state().closed != 0) {
            self.hide();
            return false;
        }
        self.fitWindow();
        return true;
    }

    /// SDL is not told the size the compositor gave the layer: pass it on.
    fn fitWindow(self: *App) void {
        if (self.layer.takeResized()) |size|
            _ = c.SDL_SetWindowSize(self.window, @intCast(size.w), @intCast(size.h));
    }

    /// One frame of the dropdown. False once it has closed.
    fn frame(self: *App) bool {
        var actions: picker.Actions = .{};
        self.wifi.lock();
        const up = picker.dropdown(&self.state, self.wifi, &actions, self.anchor());
        self.wifi.unlock();
        picker.apply(&actions, self.wifi);
        return up;
    }

    /// Where the dropdown grows from: the bar's module, which is just above the layer (the layer
    /// starts where the bar ends). Only its right edge and height are known, and enough.
    fn anchor(self: *App) dvui.Rect.Physical {
        const s = dvui.windowNaturalScale();
        const r = dvui.windowRectPixels();
        const w = 140 * s;
        const h = 30 * s;
        return .{ .x = r.x + r.w - self.right * s - w, .y = r.y - h, .w = w, .h = h };
    }
};

pub fn main(init: std.process.Init) !u8 {
    const gpa = init.gpa;
    const io = init.io;
    const environ = init.environ_map;

    const config = parseArgs(init.minimal.args) catch |err| return printUsage(err);

    var path_buf: [256]u8 = undefined;
    const path = instance.socketPath(&path_buf, environ) catch |err| {
        log.err("no socket path: {t}", .{err});
        return 1;
    };
    var server = (claimInstance(io, path, config.command) catch return 1) orelse return 0;

    // Only the run that becomes the picker loads the theme: the others just hand over a command.
    // Before going to the background, so a mistake in the theme is reported here.
    ui.style.apply(ui.Palette.load(gpa, io, environ, config.theme));

    if (!config.foreground) goToBackground(environ) catch return 1;
    defer std.Io.Dir.deleteFileAbsolute(io, path) catch {};

    var wifi_io = try wifiIo(gpa, init.arena.allocator(), environ);
    defer wifi_io.deinit();

    var screen = Screen.open(io) catch return 1;
    defer screen.close();

    var running = true;
    var win = try dvui.Window.init(@src(), gpa, screen.backend.backend(), .{ .theme = ui.theme.dark(), .open_flag = &running });
    defer win.deinit();

    var wifi: Wifi = .{ .io = wifi_io.io(), .win = &win };
    // The list is there the moment the dropdown first opens.
    wifi.startScan(false);

    var inbox: Inbox = .{ .win = &win };
    inbox.put(config.command);
    try inbox.startListening(io, &server);

    var app: App = .{ .wifi = &wifi, .layer = screen.layer, .window = screen.window, .right = config.right };
    try app.run(&inbox, &win, &screen.backend, &running);

    // Leave nothing behind: stop a scan (and its nmcli) no one will see, free the socket for the
    // next click's picker, and go without waiting on the rest.
    wifi.cancelScan();
    std.Io.Dir.deleteFileAbsolute(io, path) catch {};
    std.process.exit(0);
}

fn parseArgs(args: std.process.Args) !Config {
    var config: Config = .{};
    var it = args.iterate();
    _ = it.skip();
    while (it.next()) |arg| {
        if (std.mem.eql(u8, arg, "--quit")) {
            config.command = .quit;
        } else if (std.mem.eql(u8, arg, "--theme")) {
            config.theme = it.next() orelse return error.MissingValue;
        } else if (std.mem.eql(u8, arg, "--foreground")) {
            config.foreground = true;
        } else if (std.mem.eql(u8, arg, "--right")) {
            const n = it.next() orelse return error.MissingValue;
            config.right = std.fmt.parseFloat(f32, n) catch return error.BadNumber;
        } else if (std.mem.eql(u8, arg, "--help") or std.mem.eql(u8, arg, "-h")) {
            return error.Help;
        } else {
            return error.UnknownArgument;
        }
    }
    return config;
}

/// Prints the usage, after the error unless it is `--help`. The exit code: 0 for `--help`,
/// else 2.
fn printUsage(err: anyerror) u8 {
    if (err != error.Help) std.debug.print("wifi-picker: {t}\n\n", .{err});
    std.debug.print("{s}", .{usage});
    return if (err == error.Help) 0 else 2;
}

/// The socket later runs send their commands to: this run becomes the picker. Null if there is
/// nothing more to do: a running picker took `command`, or none is running to close or quit.
fn claimInstance(io: std.Io, path: []const u8, command: instance.Command) !?std.Io.net.Server {
    if (instance.send(io, path, command)) return null;
    if (command == .quit or command == .close) return null; // none running
    return instance.listen(io, path) catch |err| {
        log.err("cannot listen on {s}: {t}", .{ path, err });
        return err;
    };
}

/// Hands the shell (or Waybar) back its prompt: the parent exits here, and the child carries on,
/// logging to a file. Already listening, so a click that comes in meanwhile waits in the
/// socket's queue.
fn goToBackground(environ: *const std.process.Environ.Map) !void {
    var log_buf: [256]u8 = undefined;
    const log_path = instance.logPath(&log_buf, environ) catch |err| {
        log.err("no log path: {t}", .{err});
        return err;
    };
    switch (instance.detach(log_path) catch |err| {
        log.err("cannot start in the background: {t}", .{err});
        return err;
    }) {
        // Exit without running this process's cleanup: the socket is the child's now.
        .parent => std.process.exit(0),
        .child => {},
    }
}

/// netwifi's own Io, over a copy of the environment taken now: SDL unsets variables as it
/// starts, and std reads an Io's environment when it first spawns a process (nmcli).
fn wifiIo(gpa: std.mem.Allocator, arena: std.mem.Allocator, environ: *const std.process.Environ.Map) !std.Io.Threaded {
    const env = try environ.createPosixBlock(arena, .{});
    return .init(gpa, .{ .environ = .{ .block = env } });
}

/// An SDL window whose Wayland surface has no role: the layer gives it one.
fn createWindow() !*c.SDL_Window {
    const props = c.SDL_CreateProperties();
    defer c.SDL_DestroyProperties(props);
    _ = c.SDL_SetStringProperty(props, c.SDL_PROP_WINDOW_CREATE_TITLE_STRING, "Wi-Fi");
    _ = c.SDL_SetBooleanProperty(props, c.SDL_PROP_WINDOW_CREATE_WAYLAND_SURFACE_ROLE_CUSTOM_BOOLEAN, true);
    // SDL handles the screen's scale; sizes given to it are logical.
    _ = c.SDL_SetBooleanProperty(props, c.SDL_PROP_WINDOW_CREATE_HIGH_PIXEL_DENSITY_BOOLEAN, true);
    _ = c.SDL_SetBooleanProperty(props, c.SDL_PROP_WINDOW_CREATE_TRANSPARENT_BOOLEAN, true);
    _ = c.SDL_SetNumberProperty(props, c.SDL_PROP_WINDOW_CREATE_WIDTH_NUMBER, 640);
    _ = c.SDL_SetNumberProperty(props, c.SDL_PROP_WINDOW_CREATE_HEIGHT_NUMBER, 480);
    return c.SDL_CreateWindowWithProperties(props) orelse {
        log.err("cannot create the window: {s}", .{c.SDL_GetError()});
        return error.CreateWindow;
    };
}

/// As dvui's SDL backend makes its own: vsync, premultiplied-alpha blending.
fn createRenderer(window: *c.SDL_Window) !*c.SDL_Renderer {
    const props = c.SDL_CreateProperties();
    defer c.SDL_DestroyProperties(props);
    _ = c.SDL_SetPointerProperty(props, c.SDL_PROP_RENDERER_CREATE_WINDOW_POINTER, window);
    _ = c.SDL_SetNumberProperty(props, c.SDL_PROP_RENDERER_CREATE_PRESENT_VSYNC_NUMBER, 1);
    const renderer = c.SDL_CreateRendererWithProperties(props) orelse {
        log.err("cannot create the renderer: {s}", .{c.SDL_GetError()});
        return error.CreateRenderer;
    };
    const pma = c.SDL_ComposeCustomBlendMode(c.SDL_BLENDFACTOR_ONE, c.SDL_BLENDFACTOR_ONE_MINUS_SRC_ALPHA, c.SDL_BLENDOPERATION_ADD, c.SDL_BLENDFACTOR_ONE, c.SDL_BLENDFACTOR_ONE_MINUS_SRC_ALPHA, c.SDL_BLENDOPERATION_ADD);
    _ = c.SDL_SetRenderDrawBlendMode(renderer, pma);
    return renderer;
}

/// The layer that gives the window's Wayland surface its role.
fn createLayer(window: *c.SDL_Window) !*layershell.Surface {
    const props = c.SDL_GetWindowProperties(window);
    const display = c.SDL_GetPointerProperty(props, c.SDL_PROP_WINDOW_WAYLAND_DISPLAY_POINTER, null) orelse {
        log.err("the window has no Wayland display", .{});
        return error.NoWaylandDisplay;
    };
    const surface = c.SDL_GetPointerProperty(props, c.SDL_PROP_WINDOW_WAYLAND_SURFACE_POINTER, null) orelse {
        log.err("the window has no Wayland surface", .{});
        return error.NoWaylandSurface;
    };
    return layershell.Surface.create(display, surface) catch |err| {
        log.err("{t}: the compositor does not offer wlr-layer-shell, which the dropdown needs", .{err});
        return err;
    };
}

/// Sleeps until SDL has an event: a command from another run, or news from the join. False if
/// SDL was told to quit.
fn sleepUntilEvent() bool {
    _ = c.SDL_WaitEvent(null);
    var quit = false;
    var e: c.SDL_Event = undefined;
    while (c.SDL_PollEvent(&e)) {
        if (e.type == c.SDL_EVENT_QUIT) quit = true;
    }
    return !quit;
}
