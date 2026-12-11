const std = @import("std");

/// Needs `wayland-scanner` on the PATH and libwayland-client (pkg-config `wayland-client`).
pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const xml = b.path("protocol/wlr-layer-shell-unstable-v1.xml");
    const header = b.addSystemCommand(&.{ "wayland-scanner", "client-header" });
    header.addFileArg(xml);
    const header_file = header.addOutputFileArg("wlr-layer-shell-unstable-v1-client-protocol.h");
    const code = b.addSystemCommand(&.{ "wayland-scanner", "private-code" });
    code.addFileArg(xml);
    const code_file = code.addOutputFileArg("wlr-layer-shell-unstable-v1-protocol.c");

    const mod = b.addModule("layershell", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    mod.addIncludePath(header_file.dirname());
    // The protocol's `get_popup` names xdg-shell's popup interface. We never make popups, and the
    // program's SDL carries its own private copy of xdg-shell, so point it at a stub (layer.c).
    mod.addCSourceFile(.{ .file = code_file, .flags = &.{"-Dxdg_popup_interface=dk_layer_xdg_popup_stub"} });
    mod.addCSourceFile(.{ .file = b.path("src/layer.c"), .flags = &.{ "-std=c11", "-Wall", "-Wextra" } });
    mod.linkSystemLibrary("wayland-client", .{});
}
