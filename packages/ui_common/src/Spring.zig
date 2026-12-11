//! A value that follows a target on a damped spring: the motion every panel here opens and closes
//! with. Unlike an animation curve keyed to a start time, a spring keeps its velocity when its
//! target changes mid-flight, so a panel closed while still opening turns round smoothly.
//!
//! Stepped by hand once a frame (`step`) with the frame's time.
const std = @import("std");

const Spring = @This();

pos: f32 = 0,
vel: f32 = 0,

pub const Tune = struct {
    /// Natural frequency, hertz: how quick it is before damping.
    hz: f32,
    /// Damping ratio: under 1 swings past the target and back, 1 arrives without overshoot.
    damping: f32,

    /// Opening: quick, with a small swing past full size that gives the panel weight.
    pub const open: Tune = .{ .hz = 3.4, .damping = 0.62 };
    /// Closing: quicker, and no swing — overshooting on the way to nothing reads as a glitch.
    pub const close: Tune = .{ .hz = 5.5, .damping = 1 };
};

/// Integration step, seconds: small enough to stay stable at any frame rate.
const max_h: f32 = 1.0 / 240.0;
/// A frame longer than this (a stall, the first frame after idling) counts as this long, so the
/// spring does not jump to its end.
const max_dt: f32 = 1.0 / 20.0;

pub fn step(s: *Spring, target: f32, dt: f32, tune: Tune) void {
    const w = 2 * std.math.pi * tune.hz;
    var left = std.math.clamp(dt, 0, max_dt);
    while (left > 0) {
        const h = @min(left, max_h);
        const acc = -w * w * (s.pos - target) - 2 * tune.damping * w * s.vel;
        s.vel += acc * h;
        s.pos += s.vel * h;
        left -= h;
    }
}

/// Close enough to `target`, and slow enough, to stop drawing frames for it.
pub fn resting(s: Spring, target: f32) bool {
    return @abs(s.pos - target) < 0.002 and @abs(s.vel) < 0.02;
}

pub fn snap(s: *Spring, target: f32) void {
    s.* = .{ .pos = target };
}

fn settle(tune: Tune) struct { peak: f32, frames: usize } {
    var s: Spring = .{};
    var peak: f32 = 0;
    var frames: usize = 0;
    while (!s.resting(1) and frames < 600) : (frames += 1) {
        s.step(1, 1.0 / 60.0, tune);
        peak = @max(peak, s.pos);
    }
    return .{ .peak = peak, .frames = frames };
}

test "open swings past and settles within a second" {
    const r = settle(Tune.open);
    try std.testing.expect(r.peak > 1.02);
    try std.testing.expect(r.frames < 60);
}

test "close never overshoots" {
    const r = settle(Tune.close);
    try std.testing.expect(r.peak <= 1.0);
    try std.testing.expect(r.frames < 60);
}

test "a long stall does not jump to the end" {
    var s: Spring = .{};
    s.step(1, 5.0, Tune.open);
    try std.testing.expect(s.pos < 0.9);
}
