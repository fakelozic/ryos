//! The services of this PC and of the person's session, as systemd tells them, and how one is
//! stopped or started. Who may do that is systemd's to say: for the PC's own the desktop asks for
//! a password.

const std = @import("std");
const zui = @import("zui");
const Bus = @import("bus.zig").Bus;
const facts = @import("facts.zig");
const sys = zui.os.sys;
const Allocator = std.mem.Allocator;

pub const State = enum {
    running,
    starting,
    stopping,
    failed,
    stopped,

    pub fn words(s: State) []const u8 {
        return switch (s) {
            .running => "Running",
            .starting => "Starting",
            .stopping => "Stopping",
            .failed => "Failed",
            .stopped => "Stopped",
        };
    }
};

pub const Service = struct {
    /// "sshd", without its ".service".
    name: []const u8,
    /// What it says it is.
    words: []const u8 = "",
    state: State,
    /// Of the person's session, not of the whole PC.
    mine: bool = false,

    pub fn id(s: *const Service) u64 {
        return std.hash.Wyhash.hash(@intFromBool(s.mine), s.name) | 1;
    }
    /// Without it the PC or the session isn't one any more: not to be stopped from here.
    pub fn needed(s: *const Service) bool {
        const list: []const []const u8 = if (s.mine)
            &.{ "dbus", "plasma-kwin", "plasma-plasmashell", "plasma-ksmserver", "plasma-kded", "plasma-polkit", "gnome-session", "org.gnome.Shell", "systemd-", "xdg-desktop-portal" }
        else
            &.{ "dbus", "systemd-", "polkit", "plasmalogin", "sddm", "gdm", "lightdm", "display-manager", "greetd", "ly", "user@", "user-runtime-dir@", "getty@", "auditd" };
        for (list) |w| if (std.mem.startsWith(u8, s.name, w) and (w.len > 3 or s.name.len == w.len or !std.ascii.isAlphabetic(s.name[w.len]))) return true;
        return false;
    }
};

const manager = "org.freedesktop.systemd1.Manager";
fn to(member: []const u8) @import("bus.zig").Call {
    return .{ .to = "org.freedesktop.systemd1", .path = "/org/freedesktop/systemd1", .interface = manager, .member = member };
}

/// Lists them. What isn't running is found in systemd's files, which it takes a while to look
/// through: only once a minute.
pub const Units = struct {
    gpa: Allocator,
    system: *Bus,
    session: Bus,
    /// Those that could be started, and its memory.
    idle: [2][]Service = .{ &.{}, &.{} },
    arena: std.heap.ArenaAllocator,
    idle_at: u64 = 0,
    /// Milliseconds the PC took to start, or 0.
    boot: u64 = 0,

    pub fn init(gpa: Allocator, env: ?sys.Environ, system: *Bus) Units {
        return .{ .gpa = gpa, .system = system, .session = .{ .gpa = gpa, .env = env, .which = .session }, .arena = .init(gpa) };
    }
    pub fn deinit(u: *Units) void {
        u.session.close();
        u.arena.deinit();
    }

    pub fn list(u: *Units, a: Allocator) error{OutOfMemory}![]Service {
        const now = sys.monoNs();
        if (u.idle_at == 0 or now - u.idle_at > std.time.ns_per_min) {
            u.idle_at = now;
            _ = u.arena.reset(.free_all);
            for (&u.idle, [_]*Bus{ u.system, &u.session }, 0..) |*o, b, i| o.* = try startable(u.arena.allocator(), b, i == 1);
        }
        var out: std.ArrayList(Service) = .empty;
        for ([_]*Bus{ u.system, &u.session }, u.idle, 0..) |b, idle, i| {
            const from = out.items.len;
            try loaded(a, b, i == 1, &out);
            for (idle) |s| {
                for (out.items[from..]) |*o| {
                    if (!std.mem.eql(u8, o.name, s.name)) continue;
                    break;
                } else try out.append(a, .{ .name = try a.dupe(u8, s.name), .words = try a.dupe(u8, s.words), .state = .stopped, .mine = s.mine });
            }
        }
        // One that failed first, then what runs, then the rest.
        std.mem.sort(Service, out.items, {}, struct {
            fn before(_: void, x: Service, y: Service) bool {
                const px = place(x.state);
                const py = place(y.state);
                if (px != py) return px < py;
                const c = std.ascii.orderIgnoreCase(x.name, y.name);
                return if (c != .eq) c == .lt else @intFromBool(x.mine) < @intFromBool(y.mine);
            }
            fn place(s: State) u8 {
                return switch (s) {
                    .failed => 0,
                    .running, .starting, .stopping => 1,
                    .stopped => 2,
                };
            }
        }.before);
        return out.items;
    }

    fn loaded(a: Allocator, b: *Bus, mine: bool, out: *std.ArrayList(Service)) error{OutOfMemory}!void {
        const none: []const []const u8 = &.{};
        const m = b.call(to("ListUnitsByPatterns"), "asas", .{ none, @as([]const []const u8, &.{"*.service"}) }) catch return;
        if (!std.mem.eql(u8, m.signature, "a(ssssssouso)")) return;
        var r = m.body();
        units(a, &r, mine, out) catch |e| if (e == error.OutOfMemory) return error.OutOfMemory;
    }

    fn units(a: Allocator, r: *zui.dbus.wire.Reader, mine: bool, out: *std.ArrayList(Service)) !void {
        const end = try r.arrayEnd(8);
        while (r.pos < end) {
            try r.alignTo(8);
            const unit = try r.string();
            const words = try r.string();
            const load = try r.string();
            const active = try r.string();
            const sub = try r.string();
            for ([_][]const u8{ "s", "o", "u", "s", "o" }) |s| try r.skip(s);
            if (!std.mem.eql(u8, load, "loaded")) continue;
            const name = nameOf(unit) orelse continue;
            // The apps' own, and what the desktop's bus started: they stand under "Activity".
            if (mine and (std.mem.startsWith(u8, name, "app-") or std.mem.startsWith(u8, name, "dbus-:"))) continue;
            const state: State = if (std.mem.eql(u8, active, "active") or std.mem.eql(u8, active, "reloading"))
                // Those that did one thing and are done aren't running.
                (if (std.mem.eql(u8, sub, "exited")) continue else .running)
            else if (std.mem.eql(u8, active, "activating")) .starting else if (std.mem.eql(u8, active, "deactivating")) .stopping else if (std.mem.eql(u8, active, "failed")) .failed else continue;
            try out.append(a, .{ .name = try a.dupe(u8, name), .words = try a.dupe(u8, words), .state = state, .mine = mine });
        }
    }

    /// The services that a person may start: they have a file, and keep running.
    fn startable(a: Allocator, b: *Bus, mine: bool) error{OutOfMemory}![]Service {
        const none: []const []const u8 = &.{};
        const m = b.call(to("ListUnitFilesByPatterns"), "asas", .{ none, @as([]const []const u8, &.{"*.service"}) }) catch return &.{};
        if (!std.mem.eql(u8, m.signature, "a(ss)")) return &.{};
        var out: std.ArrayList(Service) = .empty;
        var r = m.body();
        files(a, &r, mine, &out) catch |e| if (e == error.OutOfMemory) return error.OutOfMemory;
        return out.items;
    }

    fn files(a: Allocator, r: *zui.dbus.wire.Reader, mine: bool, out: *std.ArrayList(Service)) !void {
        var buf: [16 << 10]u8 = undefined;
        const end = try r.arrayEnd(8);
        while (r.pos < end) {
            try r.alignTo(8);
            const path = try r.string();
            const state = try r.string();
            // "static" ones are started by others, "masked" ones not at all.
            if (!std.mem.eql(u8, state, "enabled") and !std.mem.eql(u8, state, "disabled")) continue;
            const name = nameOf(std.fs.path.basename(path)) orelse continue;
            if (mine and std.mem.startsWith(u8, name, "app-")) continue;
            if (std.mem.endsWith(u8, name, "getty") or std.mem.eql(u8, name, "debug-shell") or std.mem.startsWith(u8, name, "systemd-")) continue;
            const words = wordsIn(facts.slurp(&buf, "{s}", .{path}) orelse continue) orelse continue;
            try out.append(a, .{ .name = try a.dupe(u8, name), .words = try a.dupe(u8, words), .state = .stopped, .mine = mine });
        }
    }

    /// How long the PC took from the button to the desktop, ms.
    pub fn bootTime(u: *Units) u64 {
        if (u.boot != 0) return u.boot;
        var v: [2]u64 = .{ 0, 0 };
        for (&v, [_][]const u8{ "FirmwareTimestampMonotonic", "FinishTimestampMonotonic" }) |*x, name| {
            var r = u.system.property("org.freedesktop.systemd1", "/org/freedesktop/systemd1", manager, name, "t") orelse return 0;
            x.* = r.uint64() catch return 0;
        }
        // It hasn't finished yet.
        if (v[1] == 0) return 0;
        u.boot = (v[0] + v[1]) / 1000;
        return u.boot;
    }
};

/// Null for a pattern of many ("getty@.service").
fn nameOf(unit: []const u8) ?[]const u8 {
    const n = std.mem.cutSuffix(u8, unit, ".service") orelse return null;
    return if (std.mem.endsWith(u8, n, "@")) null else n;
}

/// The description in a unit's file; null for one that does a thing and ends.
fn wordsIn(t: []const u8) ?[]const u8 {
    var words: []const u8 = "";
    var lines = std.mem.splitScalar(u8, t, '\n');
    while (lines.next()) |raw| {
        const l = std.mem.trim(u8, raw, " \t\r");
        if (std.mem.eql(u8, l, "Type=oneshot") or std.mem.eql(u8, l, "RefuseManualStart=yes") or std.mem.eql(u8, l, "RefuseManualStart=true")) return null;
        if (std.mem.cutPrefix(u8, l, "Description=")) |w| words = w;
    }
    return words;
}

/// What the person asked of a service.
pub const Order = struct {
    name_buf: [256]u8 = undefined,
    name_len: usize = 0,
    mine: bool = false,
    start: bool = false,

    pub fn of(s: *const Service, start: bool) ?Order {
        var o: Order = .{ .name_len = s.name.len, .mine = s.mine, .start = start };
        if (s.name.len > o.name_buf.len) return null;
        @memcpy(o.name_buf[0..s.name.len], s.name);
        return o;
    }
    pub fn name(o: *const Order) []const u8 {
        return o.name_buf[0..o.name_len];
    }
    pub fn id(o: *const Order) u64 {
        const s: Service = .{ .name = o.name(), .state = .stopped, .mine = o.mine };
        return s.id();
    }
};
pub const Outcome = enum { done, refused, failed };

/// Passes one order on, on a thread of its own: the person may take their time with the password.
pub const Doer = struct {
    gpa: Allocator,
    env: sys.Environ,
    ready: zui.os.sync.Bell,
    thread: ?std.Thread = null,
    stop: std.atomic.Value(bool) = .init(false),
    order: Order = .{},
    outcome: Outcome = .failed,

    pub fn init(gpa: Allocator, env: sys.Environ) !Doer {
        return .{ .gpa = gpa, .env = env, .ready = try .open() };
    }
    pub fn deinit(d: *Doer) void {
        d.stop.store(true, .release);
        if (d.thread) |t| t.join();
        d.ready.close();
    }
    /// False while the last one isn't done.
    pub fn begin(d: *Doer, o: Order) bool {
        if (d.thread != null) return false;
        d.order = o;
        d.thread = std.Thread.spawn(.{ .stack_size = 256 << 10 }, run, .{d}) catch return false;
        return true;
    }
    /// After `ready`: what came of it.
    pub fn take(d: *Doer) ?Outcome {
        if (!d.ready.take()) return null;
        (d.thread orelse return null).join();
        d.thread = null;
        return d.outcome;
    }

    fn run(d: *Doer) void {
        var b: Bus = .{ .gpa = d.gpa, .env = d.env, .which = if (d.order.mine) .session else .system, .stop = &d.stop };
        defer b.close();
        d.outcome = pass(&b, &d.order);
        d.ready.ring();
    }

    fn pass(b: *Bus, o: *const Order) Outcome {
        var name: [300]u8 = undefined;
        const unit = std.fmt.bufPrint(&name, "{s}.service", .{o.name()}) catch return .failed;
        var c = to(if (o.start) "StartUnit" else "StopUnit");
        c.asks = true;
        _ = b.call(c, "ss", .{ unit, "replace" }) catch |e| {
            if (e == error.NoBus) return .failed;
            return if (std.mem.endsWith(u8, b.why, "AccessDenied") or std.mem.endsWith(u8, b.why, "AuthorizationRequired")) .refused else .failed;
        };
        return .done;
    }
};
