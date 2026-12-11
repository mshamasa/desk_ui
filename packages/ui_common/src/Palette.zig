//! The colours of a desk_ui app: a preset, with any of its colours replaced. `load` reads the user's
//! choice from `$XDG_CONFIG_HOME/desk_ui/theme.zon` (or a preset or file named on the command
//! line); `style.apply` puts it into effect.
//!
//!     .{
//!         .preset = "tokyo-night", // desk (the default), tokyo-night, gruvbox-dark, catppuccin-mocha
//!         .accent = "#ff9e64",     // any colour below, as "#rrggbb" or "#rrggbbaa"
//!     }
const std = @import("std");
const dvui = @import("dvui");

const Color = dvui.Color;
const Palette = @This();
const log = std.log.scoped(.theme);

/// Behind everything: the preview window's wallpaper. (A dropdown on its own draws no background.)
base: Color,
/// Raised surfaces: buttons, text fields.
surface: Color,
/// A floating panel's glass, before it is made translucent.
panel: Color,
text: Color,
text_dim: Color,
/// Selection, the network you are on, the primary button.
accent: Color,
/// Text on `accent` (the primary button's label).
on_accent: Color,
/// Errors.
danger: Color,

pub const Preset = enum { desk, @"tokyo-night", @"gruvbox-dark", @"catppuccin-mocha" };

pub const default = preset(.desk);

pub fn preset(p: Preset) Palette {
    return switch (p) {
        .desk => .{
            .base = rgb(0x16181d),
            .surface = rgb(0x242730),
            .panel = rgb(0x1c1f27),
            .text = rgb(0xe8e9ee),
            .text_dim = rgb(0x9a9eac),
            .accent = rgb(0x2fb387),
            .on_accent = rgb(0xffffff),
            .danger = rgb(0xe56b6f),
        },
        // folke/tokyonight.nvim, "night"
        .@"tokyo-night" => .{
            .base = rgb(0x1a1b26),
            .surface = rgb(0x292e42),
            .panel = rgb(0x1f2335),
            .text = rgb(0xc0caf5),
            .text_dim = rgb(0x737aa2),
            .accent = rgb(0x7aa2f7),
            .on_accent = rgb(0x1a1b26),
            .danger = rgb(0xf7768e),
        },
        // morhetz/gruvbox, dark, medium contrast
        .@"gruvbox-dark" => .{
            .base = rgb(0x282828),
            .surface = rgb(0x3c3836),
            .panel = rgb(0x32302f),
            .text = rgb(0xebdbb2),
            .text_dim = rgb(0xa89984),
            .accent = rgb(0xb8bb26),
            .on_accent = rgb(0x282828),
            .danger = rgb(0xfb4934),
        },
        // catppuccin, "mocha", mauve accent
        .@"catppuccin-mocha" => .{
            .base = rgb(0x1e1e2e),
            .surface = rgb(0x313244),
            .panel = rgb(0x181825),
            .text = rgb(0xcdd6f4),
            .text_dim = rgb(0xa6adc8),
            .accent = rgb(0xcba6f7),
            .on_accent = rgb(0x1e1e2e),
            .danger = rgb(0xf38ba8),
        },
    };
}

/// The preset names, comma-separated, for messages.
pub const preset_names = blk: {
    var names: []const u8 = "";
    for (std.meta.fieldNames(Preset), 0..) |name, i| names = names ++ (if (i > 0) ", " else "") ++ name;
    break :blk names;
};

pub const ParseError = error{
    /// Not ZON, or fields that a theme file does not have (`problem` says which).
    ParseZon,
    UnknownPreset,
    /// A colour that is not "#rrggbb" or "#rrggbbaa" (`problem` names the field).
    BadColor,
    OutOfMemory,
};

/// What went wrong, for a message.
pub const Problem = struct {
    field: []const u8 = "",
    diagnostics: std.zon.parse.Diagnostics = .{ .errors = &.{} },
};

/// A theme file's contents: every field optional.
const File = struct {
    preset: ?[]const u8 = null,
    base: ?[]const u8 = null,
    surface: ?[]const u8 = null,
    panel: ?[]const u8 = null,
    text: ?[]const u8 = null,
    text_dim: ?[]const u8 = null,
    accent: ?[]const u8 = null,
    on_accent: ?[]const u8 = null,
    danger: ?[]const u8 = null,
};

/// A theme file's palette. `arena` holds what `problem` points to.
pub fn parse(gpa: std.mem.Allocator, arena: std.mem.Allocator, source: [:0]const u8, problem: *Problem) ParseError!Palette {
    const file = std.zon.parse.fromSlice(File, .{
        .gpa = gpa,
        .arena = arena,
        .source = source,
        .diagnostics = &problem.diagnostics,
    }) catch |err| return err;

    var p: Palette = default;
    if (file.preset) |name| {
        problem.field = "preset";
        p = preset(std.meta.stringToEnum(Preset, name) orelse return error.UnknownPreset);
    }
    inline for (comptime std.meta.fieldNames(Palette)) |name| {
        if (@field(file, name)) |hex| {
            problem.field = name;
            @field(p, name) = parseColor(hex) orelse return error.BadColor;
        }
    }
    return p;
}

/// "#rrggbb" or "#rrggbbaa" (the "#" optional).
pub fn parseColor(s: []const u8) ?Color {
    const hex = if (std.mem.startsWith(u8, s, "#")) s[1..] else s;
    if (hex.len != 6 and hex.len != 8) return null;
    var bytes: [4]u8 = .{ 0, 0, 0, 0xff };
    for (0..hex.len / 2) |i| bytes[i] = std.fmt.parseInt(u8, hex[2 * i ..][0..2], 16) catch return null;
    return .{ .r = bytes[0], .g = bytes[1], .b = bytes[2], .a = bytes[3] };
}

/// The palette the user asked for: `choice` (a preset name, or the path of a theme file) if given,
/// else their theme file if they have one, else `default`. Problems are logged, and give `default`.
pub fn load(gpa: std.mem.Allocator, io: std.Io, environ: *const std.process.Environ.Map, choice: ?[]const u8) Palette {
    if (choice) |name| {
        if (std.meta.stringToEnum(Preset, name)) |p| return preset(p);
        if (!isPath(name)) {
            log.err("no theme called \"{s}\" (there are {s}); using the default", .{ name, preset_names });
            return default;
        }
        return loadFile(gpa, io, name, true);
    }
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const path = configPath(&buf, environ) orelse return default;
    return loadFile(gpa, io, path, false);
}

/// `$XDG_CONFIG_HOME/desk_ui/theme.zon`, or `~/.config/desk_ui/theme.zon`.
pub fn configPath(buf: []u8, environ: *const std.process.Environ.Map) ?[]const u8 {
    if (environ.get("XDG_CONFIG_HOME")) |dir| if (dir.len > 0)
        return std.fmt.bufPrint(buf, "{s}/desk_ui/theme.zon", .{dir}) catch null;
    const home = environ.get("HOME") orelse return null;
    return std.fmt.bufPrint(buf, "{s}/.config/desk_ui/theme.zon", .{home}) catch null;
}

fn isPath(name: []const u8) bool {
    return std.mem.indexOfScalar(u8, name, '/') != null or std.mem.endsWith(u8, name, ".zon");
}

/// `must_exist`: a file named on the command line, as opposed to the optional one in ~/.config.
fn loadFile(gpa: std.mem.Allocator, io: std.Io, path: []const u8, must_exist: bool) Palette {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const source = std.Io.Dir.cwd().readFileAllocOptions(io, path, arena, .limited(64 * 1024), .of(u8), 0) catch |err| {
        if (err != error.FileNotFound or must_exist) log.err("cannot read {s}: {t}; using the default theme", .{ path, err });
        return default;
    };
    var problem: Problem = .{};
    return parse(gpa, arena, source, &problem) catch |err| {
        switch (err) {
            error.ParseZon => problem.diagnostics.log(path),
            error.UnknownPreset => log.err("{s}: no preset called that (there are {s})", .{ path, preset_names }),
            error.BadColor => log.err("{s}: .{s} is not a colour: write it \"#rrggbb\" or \"#rrggbbaa\"", .{ path, problem.field }),
            error.OutOfMemory => log.err("{s}: out of memory", .{path}),
        }
        log.err("using the default theme", .{});
        return default;
    };
}

fn rgb(comptime hex: u24) Color {
    return .{ .r = hex >> 16, .g = (hex >> 8) & 0xff, .b = hex & 0xff };
}

test parseColor {
    try std.testing.expectEqual(Color{ .r = 0xff, .g = 0x9e, .b = 0x64 }, parseColor("#ff9e64").?);
    try std.testing.expectEqual(Color{ .r = 0x12, .g = 0x34, .b = 0x56, .a = 0x80 }, parseColor("12345680").?);
    try std.testing.expectEqual(null, parseColor("#fff"));
    try std.testing.expectEqual(null, parseColor("#gg0000"));
}

test "a theme file: a preset with a colour replaced" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var problem: Problem = .{};
    const p = try parse(std.testing.allocator, arena.allocator(),
        \\.{ .preset = "gruvbox-dark", .accent = "#fabd2f" }
    , &problem);
    try std.testing.expectEqual(preset(.@"gruvbox-dark").text, p.text);
    try std.testing.expectEqual(parseColor("#fabd2f").?, p.accent);
}

test "a theme file with no preset starts from the default" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var problem: Problem = .{};
    const p = try parse(std.testing.allocator, arena.allocator(), ".{ .danger = \"#ff0000\" }", &problem);
    try std.testing.expectEqual(default.accent, p.accent);
    try std.testing.expectEqual(parseColor("#ff0000").?, p.danger);
}

test "a theme file's mistakes are named" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var problem: Problem = .{};
    try std.testing.expectError(error.BadColor, parse(std.testing.allocator, arena.allocator(), ".{ .accent = \"blue\" }", &problem));
    try std.testing.expectEqualStrings("accent", problem.field);
    try std.testing.expectError(error.UnknownPreset, parse(std.testing.allocator, arena.allocator(), ".{ .preset = \"solarized\" }", &problem));
    try std.testing.expectError(error.ParseZon, parse(std.testing.allocator, arena.allocator(), ".{ .acent = \"#ffffff\" }", &problem));
}
