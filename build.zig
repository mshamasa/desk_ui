//! desk_ui: the packages in `packages/` and the apps in `apps/` that use them.
//!
//!     zig build                    build every app into zig-out/bin
//!     zig build run-wifi-picker    run one (run-wifi-picker-preview: the dropdown in a window)
//!     zig build test               every test: packages, and the apps' UI tests
//!     zig build shots              PNGs of every state of the Wi-Fi dropdown, in zig-out/shots
const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const dbus = b.dependency("dbus", .{ .target = target, .optimize = optimize }).module("dbus");
    const netwifi_dep = b.dependency("netwifi", .{ .target = target, .optimize = optimize });
    const netwifi = netwifi_dep.module("netwifi");
    const ui_common_dep = b.dependency("ui_common", .{ .target = target, .optimize = optimize });
    const layershell = b.dependency("layershell", .{ .target = target, .optimize = optimize }).module("layershell");

    // dvui on SDL3 for the apps, and on dvui's testing backend (draws nothing, needs no display)
    // for their UI tests. ui_common is built against each.
    const dvui = b.dependency("dvui", .{ .target = target, .optimize = optimize, .backend = .sdl3 }).module("dvui_sdl3");
    const dvui_testing = b.dependency("dvui", .{ .target = target, .optimize = optimize, .backend = .testing }).module("dvui_testing");

    const ui_common = ui_common_dep.module("ui_common");
    ui_common.addImport("dvui", dvui);
    const ui_common_testing = b.createModule(.{
        .root_source_file = ui_common_dep.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "dvui", .module = dvui_testing }},
    });

    const test_step = b.step("test", "Run every test: the packages' and the apps' UI tests");
    const test_roots = [_]*std.Build.Module{
        dbus,
        netwifi,
        // with dvui's testing backend: Spring, Palette, widgets
        ui_common_testing,
    };
    for (test_roots) |mod| test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = mod })).step);

    // ---- apps/wifi-picker -----------------------------------------------------------------------

    const wifi_picker_imports: []const std.Build.Module.Import = &.{
        .{ .name = "dvui", .module = dvui },
        .{ .name = "netwifi", .module = netwifi },
        .{ .name = "ui_common", .module = ui_common },
    };

    const widget_imports: []const std.Build.Module.Import = &.{
        .{ .name = "dvui", .module = dvui },
        .{ .name = "netwifi", .module = netwifi },
        .{ .name = "ui_common", .module = ui_common },
        .{ .name = "layershell", .module = layershell },
    };

    // The dropdown on its own, out of a bar (Waybar's on-click), and the same in a window.
    const apps = [_]struct { name: []const u8, root: []const u8, what: []const u8, imports: []const std.Build.Module.Import }{
        .{ .name = "wifi-picker", .root = "apps/wifi-picker/src/main.zig", .what = "Toggle the Wi-Fi dropdown below the bar", .imports = widget_imports },
        .{ .name = "wifi-picker-preview", .root = "apps/wifi-picker/src/preview.zig", .what = "Show the Wi-Fi dropdown in a window, under a stand-in bar", .imports = wifi_picker_imports },
    };
    for (apps) |app| {
        const exe = b.addExecutable(.{
            .name = app.name,
            .root_module = b.createModule(.{
                .root_source_file = b.path(app.root),
                .target = target,
                .optimize = optimize,
                .imports = app.imports,
            }),
        });
        addRuntimeRPaths(b, exe.root_module);
        b.installArtifact(exe);

        const run = b.addRunArtifact(exe);
        run.step.dependOn(b.getInstallStep());
        b.step(b.fmt("run-{s}", .{app.name}), app.what).dependOn(&run.step);
    }

    const wifi_picker_ui_tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("apps/wifi-picker/src/ui_test.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "dvui", .module = dvui_testing },
            .{ .name = "netwifi", .module = netwifi },
            .{ .name = "ui_common", .module = ui_common_testing },
        },
    }) });
    const run_ui_tests = b.addRunArtifact(wifi_picker_ui_tests);
    b.step("test-ui", "Run the apps' UI tests").dependOn(&run_ui_tests.step);
    test_step.dependOn(&run_ui_tests.step);

    // Screenshots need pixels, so SDL: a hidden window on the desktop's display. (SDL's
    // off-screen driver would need no display, but has no mouse cursors and logs an error
    // each time a button asks for one, which fails a test.)
    const wifi_picker_shots = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("apps/wifi-picker/src/shots.zig"),
        .target = target,
        .optimize = optimize,
        .imports = wifi_picker_imports,
    }) });
    const run_shots = b.addRunArtifact(wifi_picker_shots);
    run_shots.setCwd(b.path("."));
    run_shots.has_side_effects = true;
    b.step("shots", "Save a PNG of each state of the Wi-Fi dropdown to zig-out/shots").dependOn(&run_shots.step);
}

/// The directories SDL loads the display and GPU libraries from at run time, baked into the
/// program: Waybar starts it outside the dev shell, where nothing points at them. shell.nix lists
/// them in DESK_UI_RPATH; elsewhere the system's usual paths serve and this adds nothing.
fn addRuntimeRPaths(b: *std.Build, mod: *std.Build.Module) void {
    const dirs = b.graph.environ_map.get("DESK_UI_RPATH") orelse return;
    var it = std.mem.tokenizeScalar(u8, dirs, ':');
    while (it.next()) |dir| mod.addRPath(.{ .cwd_relative = dir });
}
