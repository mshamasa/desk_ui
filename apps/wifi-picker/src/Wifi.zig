//! The picker's Wi-Fi state: the last scan, and the scan and join running in the background (a
//! scan as a task of `io`, so it can be canceled; a join on a thread, always seen through).
//!
//! netwifi's calls block for seconds, so they never run on the UI thread. The UI reads this each
//! frame under `lock`; a worker writes it under the same lock, then wakes the window with
//! `dvui.refresh(window, …)` — the form of refresh that is safe from another thread.
//!
//! The calls, as a tree: `Wifi.md`.
const std = @import("std");
const dvui = @import("dvui");
const netwifi = @import("netwifi");

const Wifi = @This();
const log = std.log.scoped(.wifi);

/// Workers allocate (scan results, nmcli's output) and the UI frees: a thread-safe allocator.
const gpa = std.heap.smp_allocator;

/// An SSID by value, so a job or the UI can hold one past the scan it came from.
pub const Ssid = struct {
    buf: [netwifi.max_ssid_len]u8 = undefined,
    len: u8 = 0,

    pub fn init(s: []const u8) Ssid {
        var ssid: Ssid = .{ .len = @intCast(@min(s.len, netwifi.max_ssid_len)) };
        @memcpy(ssid.buf[0..ssid.len], s[0..ssid.len]);
        return ssid;
    }

    pub fn slice(self: *const Ssid) []const u8 {
        return self.buf[0..self.len];
    }

    pub fn eql(self: *const Ssid, s: []const u8) bool {
        return std.mem.eql(u8, self.slice(), s);
    }
};

pub const Attempt = struct {
    ssid: Ssid,
    result: netwifi.ConnectResult,
    /// Counts attempts, so the UI can tell a new result from one it has already acted on.
    seq: u32,
};

pub const JoinRequest = struct {
    ssid: Ssid,
    known: bool,
    secured: bool,
    /// Null to join as it is (open, or saved). Copied; the caller may wipe its own.
    password: ?[]const u8 = null,
};

io: std.Io,
win: *dvui.Window,
mutex: std.Io.Mutex = .init,

scanning: bool = false,
/// A fresh scan was asked for while another ran: run one when it ends.
rescan_queued: bool = false,
scan: ?netwifi.ScanResult = null,
scan_error: ?netwifi.ScanError = null,
/// The scan job, running or done but not yet collected.
scan_task: ?std.Io.Future(void) = null,

/// The network being joined, while there is a join running.
joining: ?Ssid = null,
/// How the last join went.
last: ?Attempt = null,
attempts: u32 = 0,

pub fn lock(self: *Wifi) void {
    self.mutex.lockUncancelable(self.io);
}

pub fn unlock(self: *Wifi) void {
    self.mutex.unlock(self.io);
}

/// Scan: `rescan` false reads the system's list (instant), true asks the radio (seconds). While a
/// scan runs, another plain one is dropped and a rescan waits for it. Call without the lock.
pub fn startScan(self: *Wifi, rescan: bool) void {
    self.lock();
    defer self.unlock();
    if (self.scanning) {
        if (rescan) self.rescan_queued = true;
        return;
    }
    // The last scan's task has ended (or is just returning): collect it.
    if (self.scan_task) |*done| _ = done.await(self.io);
    self.scan_task = null;
    self.scanning = true;
    // A task of `io` rather than a thread, so `cancelScan` can stop it, nmcli and all.
    self.scan_task = self.io.concurrent(scanJob, .{ self, rescan }) catch |err| {
        self.scanning = false;
        log.err("cannot start a scan: {t}", .{err});
        return;
    };
}

/// Stops the scan running, if any, killing the program it waits on; its result is dropped. For
/// when no one will look at it (the dropdown closed). Call without the lock.
pub fn cancelScan(self: *Wifi) void {
    var task = blk: {
        self.lock();
        defer self.unlock();
        self.rescan_queued = false;
        const task = self.scan_task orelse return;
        self.scan_task = null;
        break :blk task;
    };
    // Outside the lock: the task takes it on its way out.
    task.cancel(self.io);
}

/// Join a network, unless a join is running. Call without the lock.
pub fn startJoin(self: *Wifi, req: JoinRequest) void {
    self.lock();
    defer self.unlock();
    if (self.joining != null) return;

    var job = req;
    if (req.password) |pw| job.password = gpa.dupe(u8, pw) catch return;
    self.joining = req.ssid;
    const thread = std.Thread.spawn(.{}, joinJob, .{ self, job }) catch |err| {
        self.joining = null;
        if (job.password) |pw| wipe(@constCast(pw));
        log.err("cannot start joining: {t}", .{err});
        return;
    };
    thread.detach();
}

fn scanJob(self: *Wifi, first_rescan: bool) void {
    var rescan = first_rescan;
    while (true) {
        const result = netwifi.scan(gpa, self.io, .{ .rescan = rescan });
        if (result) |r| log.debug("scan (rescan={}): {d} networks", .{ rescan, r.networks.len }) else |err| switch (err) {
            error.Canceled => {
                log.debug("scan canceled", .{});
                self.lock();
                defer self.unlock();
                self.scanning = false;
                self.rescan_queued = false;
                return;
            },
            else => log.warn("scan failed: {t}", .{err}),
        }

        self.lock();
        if (result) |r| {
            if (self.scan) |*old| old.deinit();
            self.scan = r;
            self.scan_error = null;
        } else |err| {
            self.scan_error = err;
        }
        const again = self.rescan_queued;
        self.rescan_queued = false;
        if (!again) self.scanning = false;
        self.unlock();

        dvui.refresh(self.win, @src(), null);
        if (!again) return;
        rescan = true;
    }
}

fn joinJob(self: *Wifi, req: JoinRequest) void {
    defer if (req.password) |pw| wipe(@constCast(pw));

    const result = netwifi.connect(gpa, self.io, .{
        .ssid = req.ssid.slice(),
        .password = req.password,
        .known = req.known,
        .secured = req.secured,
    });
    {
        self.lock();
        defer self.unlock();
        self.joining = null;
        self.attempts += 1;
        self.last = .{ .ssid = req.ssid, .result = result, .seq = self.attempts };
    }
    // Which network is active (and which are saved) changed: read the list again.
    self.startScan(false);
    dvui.refresh(self.win, @src(), null);
}

fn wipe(pw: []u8) void {
    std.crypto.secureZero(u8, pw);
    gpa.free(pw);
}
