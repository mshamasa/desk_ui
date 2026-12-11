const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // No "dvui" import here: the consumer adds the one it builds with (see src/root.zig).
    _ = b.addModule("ui_common", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });

    // What runs without dvui. The rest is exercised by the apps.
    const spring_tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("src/Spring.zig"),
        .target = target,
        .optimize = optimize,
    }) });
    b.step("test", "Run ui_common's tests").dependOn(&b.addRunArtifact(spring_tests).step);
}
