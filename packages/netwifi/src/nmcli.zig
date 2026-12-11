//! The Linux backend: NetworkManager, driven through `nmcli` in terse mode (`-t`).
//!
//! Terse output is one record per line, fields joined by ':'. A ':' inside a field comes out as
//! "\:" and a '\' as "\\" (nmcli's default `--escape yes`), which `parseLine` undoes.
//!
//! Known limits of going through the CLI rather than NetworkManager's D-Bus API (WIFI.md, phase 2):
//! * A new network's password is passed to nmcli as an argument, so for the second it runs it is
//!   visible in the process list (`ps`) to other users on this machine.
//! * "Known" means a saved Wi-Fi profile *named* like the SSID. NetworkManager names profiles after
//!   the SSID by default, but a renamed profile is not recognised.
//! * nmcli's messages are localised; outcomes are read from its exit codes, and its text is only
//!   ever shown, never parsed.
const std = @import("std");
const root = @import("root.zig");

const Network = root.Network;
const ScanResult = root.ScanResult;
const ScanError = root.ScanError;

/// Seconds nmcli waits for a connection to come up before giving up (exit 3).
const connect_wait = "30";

pub fn scan(gpa: std.mem.Allocator, io: std.Io, opts: root.ScanOptions) ScanError!ScanResult {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    errdefer arena.deinit();
    const a = arena.allocator();

    const list_argv = [_][]const u8{ "-t", "-f", "IN-USE,SSID,SIGNAL,SECURITY", "device", "wifi", "list", "--rescan" };
    // Not "auto": that rescans whenever the list is over 30 s old, which makes "instant" take
    // seconds at random.
    const list = runOk(a, io, &(list_argv ++ [_][]const u8{if (opts.rescan) "yes" else "no"})) catch |err| switch (err) {
        // NetworkManager refuses a forced scan too soon after the last one: its recent list is
        // as good as it gets right now.
        error.BackendFailed => if (opts.rescan)
            try runOk(a, io, &(list_argv ++ [_][]const u8{"no"}))
        else
            return err,
        else => |e| return e,
    };

    // Without the saved profiles every network just reads as new: worth showing anyway.
    const profiles = runOk(a, io, &.{ "-t", "-f", "NAME,TYPE", "connection", "show" }) catch |err| switch (err) {
        error.Canceled, error.OutOfMemory => |e| return e,
        else => "",
    };
    const known = try parseKnown(a, profiles);

    return .{ .arena = arena, .networks = try parseWifiList(a, list, known) };
}

pub fn connect(gpa: std.mem.Allocator, io: std.Io, req: root.ConnectRequest) root.ConnectResult {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();

    var argv: std.ArrayList([]const u8) = .empty;
    if (req.known) {
        if (req.password) |pw| {
            // The saved password was wrong (the network's changed): replace it, then join.
            const r = run(a, io, &.{ "connection", "modify", "id", req.ssid, "wifi-sec.psk", pw }) catch |err| return failed(err);
            if (!r.ok()) return resultFrom(r, req);
        }
        argv.appendSlice(a, &.{ "-w", connect_wait, "connection", "up", "id", req.ssid }) catch return failed(error.OutOfMemory);
    } else {
        argv.appendSlice(a, &.{ "-w", connect_wait, "device", "wifi", "connect", req.ssid }) catch return failed(error.OutOfMemory);
        if (req.password) |pw| argv.appendSlice(a, &.{ "password", pw }) catch return failed(error.OutOfMemory);
    }

    const r = run(a, io, argv.items) catch |err| return failed(err);
    const result = resultFrom(r, req);

    // A failed `device wifi connect` still leaves a profile behind, holding the wrong password,
    // which would make the network read as known next time. Remove it; there was none before.
    if (result.outcome != .connected and !req.known) {
        _ = run(a, io, &.{ "connection", "delete", "id", req.ssid }) catch {};
    }
    return result;
}

const Run = struct {
    term: std.process.Child.Term,
    stdout: []const u8,
    stderr: []const u8,

    fn ok(r: Run) bool {
        return r.term.success();
    }

    fn exitCode(r: Run) ?u8 {
        return switch (r.term) {
            .exited => |c| c,
            else => null,
        };
    }
};

/// Runs `nmcli <args>`, always with colours off: CLICOLOR_FORCE in the environment (`zig build run`
/// sets it, for one) makes nmcli colour even into a pipe, and the escape codes end up in the SSIDs.
fn run(a: std.mem.Allocator, io: std.Io, args: []const []const u8) ScanError!Run {
    const argv = try std.mem.concat(a, []const u8, &.{ &.{ "nmcli", "--colors", "no" }, args });
    // Canceled: std kills the child on the way out.
    const r = std.process.run(a, io, .{ .argv = argv }) catch |err| return switch (err) {
        error.FileNotFound => error.BackendMissing,
        error.OutOfMemory => error.OutOfMemory,
        error.Canceled => error.Canceled,
        else => error.BackendFailed,
    };
    return .{ .term = r.term, .stdout = r.stdout, .stderr = r.stderr };
}

/// Stdout of a run that succeeded.
fn runOk(a: std.mem.Allocator, io: std.Io, args: []const []const u8) ScanError![]const u8 {
    const r = try run(a, io, args);
    if (!r.ok()) return error.BackendFailed;
    return r.stdout;
}

fn failed(err: ScanError) root.ConnectResult {
    var res: root.ConnectResult = .{ .outcome = .failed };
    res.setDetail(switch (err) {
        error.BackendMissing => "nmcli not found: is NetworkManager installed?",
        error.OutOfMemory => "Out of memory",
        else => "nmcli failed to run",
    });
    return res;
}

/// nmcli's exit codes: 0 ok, 3 timed out, 4 activation failed, 10 no such network or profile.
fn resultFrom(r: Run, req: root.ConnectRequest) root.ConnectResult {
    var res: root.ConnectResult = .{ .outcome = switch (r.exitCode() orelse 255) {
        0 => .connected,
        3 => .timed_out,
        4 => if (req.secured) .bad_password else .failed,
        10 => .not_found,
        else => .failed,
    } };
    if (res.outcome != .connected) res.setDetail(firstLine(r.stderr));
    return res;
}

/// The first line of nmcli's message, without its "Error: " prefix.
fn firstLine(text: []const u8) []const u8 {
    var line = std.mem.trim(u8, text, " \t\r\n");
    if (std.mem.indexOfScalar(u8, line, '\n')) |i| line = line[0..i];
    if (std.mem.startsWith(u8, line, "Error: ")) line = line["Error: ".len..];
    return line;
}

/// The `n` fields of one terse line, unescaped. Fields past the n-th stay joined in the last.
pub fn parseLine(a: std.mem.Allocator, line: []const u8, comptime n: usize) std.mem.Allocator.Error![n][]const u8 {
    var fields: [n][]const u8 = @splat("");
    var buf: std.ArrayList(u8) = .empty;
    var field: usize = 0;
    var i: usize = 0;
    while (i < line.len) : (i += 1) {
        const c = line[i];
        if (c == '\\' and i + 1 < line.len) {
            i += 1;
            try buf.append(a, line[i]);
        } else if (c == ':' and field + 1 < n) {
            fields[field] = try buf.toOwnedSlice(a);
            field += 1;
        } else {
            try buf.append(a, c);
        }
    }
    fields[field] = try buf.toOwnedSlice(a);
    return fields;
}

/// Names of the saved Wi-Fi profiles, from `connection show -t -f NAME,TYPE`.
pub fn parseKnown(a: std.mem.Allocator, text: []const u8) std.mem.Allocator.Error!std.StringHashMapUnmanaged(void) {
    var known: std.StringHashMapUnmanaged(void) = .empty;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        const f = try parseLine(a, line, 2);
        if (std.mem.eql(u8, f[1], "802-11-wireless")) try known.put(a, f[0], {});
    }
    return known;
}

/// The networks of `device wifi list -t -f IN-USE,SSID,SIGNAL,SECURITY`: hidden networks
/// (no SSID) dropped, one entry per SSID (its strongest access point, active if any is), sorted.
pub fn parseWifiList(a: std.mem.Allocator, text: []const u8, known: std.StringHashMapUnmanaged(void)) std.mem.Allocator.Error![]Network {
    var list: std.ArrayList(Network) = .empty;
    var lines = std.mem.splitScalar(u8, text, '\n');
    next_line: while (lines.next()) |line| {
        if (line.len == 0) continue;
        const f = try parseLine(a, line, 4);
        const ssid = f[1];
        if (ssid.len == 0) continue;
        const net: Network = .{
            .ssid = ssid,
            .signal = @min(std.fmt.parseInt(u8, f[2], 10) catch 0, 100),
            .secured = !(f[3].len == 0 or std.mem.eql(u8, f[3], "--")),
            .security = if (std.mem.eql(u8, f[3], "--")) "" else f[3],
            .active = std.mem.eql(u8, f[0], "*"),
            .known = known.contains(ssid),
        };
        for (list.items) |*seen| {
            if (!std.mem.eql(u8, seen.ssid, ssid)) continue;
            if (net.signal > seen.signal) {
                seen.signal = net.signal;
                seen.security = net.security;
            }
            seen.active = seen.active or net.active;
            continue :next_line;
        }
        try list.append(a, net);
    }
    std.mem.sort(Network, list.items, {}, before);
    return list.items;
}

fn before(_: void, x: Network, y: Network) bool {
    if (x.active != y.active) return x.active;
    if (x.signal != y.signal) return x.signal > y.signal;
    return std.mem.lessThan(u8, x.ssid, y.ssid);
}

test parseLine {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const f = try parseLine(a, "*:Cafe\\: Guest\\\\5G:72:WPA2", 4);
    try std.testing.expectEqualStrings("*", f[0]);
    try std.testing.expectEqualStrings("Cafe: Guest\\5G", f[1]);
    try std.testing.expectEqualStrings("72", f[2]);
    try std.testing.expectEqualStrings("WPA2", f[3]);

    const short = try parseLine(a, ":home", 4);
    try std.testing.expectEqualStrings("home", short[1]);
    try std.testing.expectEqualStrings("", short[3]);
}

test parseWifiList {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const known = try parseKnown(a,
        \\home:802-11-wireless
        \\Wired connection 1:802-3-ethernet
        \\
    );
    const nets = try parseWifiList(a,
        \\:home:40:WPA2
        \\:cafe:80:
        \\*:home:65:WPA2
        \\::90:WPA2
        \\:office:55:WPA3
        \\
    , known);

    try std.testing.expectEqual(3, nets.len);
    // Active first, carrying its strongest access point; then by signal.
    try std.testing.expectEqualStrings("home", nets[0].ssid);
    try std.testing.expect(nets[0].active and nets[0].known and nets[0].secured);
    try std.testing.expectEqual(65, nets[0].signal);
    try std.testing.expectEqualStrings("cafe", nets[1].ssid);
    try std.testing.expect(!nets[1].secured and !nets[1].known);
    try std.testing.expectEqualStrings("office", nets[2].ssid);
}

test firstLine {
    try std.testing.expectEqualStrings(
        "Connection activation failed: Secrets were required, but not provided.",
        firstLine("Error: Connection activation failed: Secrets were required, but not provided.\nhint\n"),
    );
}
