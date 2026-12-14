const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const mod = b.addModule("dbus", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });

    const tests = b.addTest(.{ .root_module = mod });
    b.step("test", "Run dbus's tests").dependOn(&b.addRunArtifact(tests).step);

    // A dev tool: saves real replies from the system bus as test data (see tools/capture.zig).
    const capture = b.addExecutable(.{
        .name = "dbus-capture",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/capture.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "dbus", .module = mod }},
        }),
    });
    const run_capture = b.addRunArtifact(capture);
    run_capture.has_side_effects = true;
    run_capture.setCwd(b.path("."));
    run_capture.addArg(b.option([]const u8, "capture-dir", "Where `capture` saves (default: src/testdata)") orelse "src/testdata");
    b.step("capture", "Save real system-bus replies as test data (see tools/capture.zig)").dependOn(&run_capture.step);
}
