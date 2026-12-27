//! The services of this PC and of the person's session, as systemd tells them, and how one is
//! stopped or started. Who may do that is systemd's to say: for the PC's own the desktop asks for
//! a password.

const std = @import("std");
const zui = @import("zui");
pub const Bus = @import("shared").bus.Bus;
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
/// Asks systemd itself.
pub fn to(member: []const u8) @import("shared").bus.Call {
    return .{ .to = "org.freedesktop.systemd1", .path = "/org/freedesktop/systemd1", .interface = manager, .member = member };
}

/// Lists them. What isn't running is found in systemd's files, which it takes a while to look
/// through: only once a minute.
pub const Units = struct {
    gpa: Allocator,
    system: *Bus,
    session: Bus,
    /// Those that could be started, the memory they are in, and when they were looked for.
    idle: [2][]Service = .{ &.{}, &.{} },
    arenas: [2]std.heap.ArenaAllocator,
    idle_at: [2]u64 = .{ 0, 0 },
    /// Milliseconds the PC took to start, or 0.
    boot: u64 = 0,
    /// Of the last list, the PC's and the session's: nobody answered, so there is nothing of it.
    silent: [2]bool = .{ false, false },
    /// The last list took long: those that could be started were looked for too.
    searched: bool = false,

    pub fn init(gpa: Allocator, env: ?sys.Environ, system: *Bus) Units {
        return .{ .gpa = gpa, .system = system, .session = .{ .gpa = gpa, .env = env, .which = .session }, .arenas = .{ .init(gpa), .init(gpa) } };
    }
    pub fn deinit(u: *Units) void {
        u.session.close();
        for (&u.arenas) |*x| x.deinit();
    }

    pub fn list(u: *Units, a: Allocator) error{OutOfMemory}![]Service {
        const now = sys.monoNs();
        u.searched = false;
        var out: std.ArrayList(Service) = .empty;
        for ([_]*Bus{ u.system, &u.session }, &u.idle, &u.arenas, &u.idle_at, &u.silent, 0..) |b, *idle, *arena, *at, *silent, i| {
            const from = out.items.len;
            silent.* = !try loaded(a, b, i == 1, &out);
            // Which of them run isn't known then.
            if (silent.*) continue;
            if (at.* == 0 or now - at.* > std.time.ns_per_min) {
                at.* = now;
                u.searched = true;
                _ = arena.reset(.free_all);
                idle.* = try startable(arena.allocator(), b, i == 1);
            }
            for (idle.*) |s| {
                for (out.items[from..]) |*o| {
                    if (!std.mem.eql(u8, o.name, s.name)) continue;
                    break;
                } else try out.append(a, .{ .name = try a.dupe(u8, s.name), .words = try a.dupe(u8, s.words), .state = .stopped, .mine = s.mine });
            }
        }
        sort(out.items);
        return out.items;
    }

    /// How many run and have failed, the PC's and the session's together. Null when neither answers.
    pub fn count(u: *Units, a: Allocator) error{OutOfMemory}!?struct { running: u32, failed: u32 } {
        var all: std.ArrayList(Service) = .empty;
        const pc = try loaded(a, u.system, false, &all);
        const mine = try loaded(a, &u.session, true, &all);
        if (!pc and !mine) return null;
        var n: [2]u32 = .{ 0, 0 };
        for (all.items) |s| {
            n[0] += @intFromBool(s.state == .running);
            n[1] += @intFromBool(s.state == .failed);
        }
        return .{ .running = n[0], .failed = n[1] };
    }

    /// One that failed first, then what runs, then the rest.
    pub fn sort(all: []Service) void {
        std.mem.sort(Service, all, {}, struct {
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
    }

    /// Those that systemd has at hand. False when it didn't say.
    fn loaded(a: Allocator, b: *Bus, mine: bool, out: *std.ArrayList(Service)) error{OutOfMemory}!bool {
        const none: []const []const u8 = &.{};
        const m = b.call(to("ListUnitsByPatterns"), "asas", .{ none, @as([]const []const u8, &.{"*.service"}) }) catch return false;
        if (!std.mem.eql(u8, m.signature, "a(ssssssouso)")) return false;
        var r = m.body();
        units(a, &r, mine, out) catch |e| if (e == error.OutOfMemory) return error.OutOfMemory;
        return true;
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
        u.boot = (v[0] +| v[1]) / 1000;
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
        d.thread = std.Thread.spawn(.{ .stack_size = 512 << 10 }, run, .{d}) catch return false;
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

const testing = std.testing;
const Systemd = @import("fake.zig").Systemd;

test "what the unit files say" {
    try testing.expectEqualStrings("sshd", nameOf("sshd.service").?);
    try testing.expectEqualStrings("getty@tty1", nameOf("getty@tty1.service").?);
    try testing.expect(nameOf("getty@.service") == null);
    try testing.expect(nameOf("cups.socket") == null);
    try testing.expectEqualStrings("A web server", wordsIn("[Unit]\r\nDescription=A web server\r\n[Service]\nType=simple\n").?);
    try testing.expectEqualStrings("", wordsIn("[Service]\nExecStart=/bin/x\n").?);
    try testing.expect(wordsIn("[Unit]\nDescription=Once\n[Service]\n Type=oneshot \n") == null);
    try testing.expect(wordsIn("[Unit]\nRefuseManualStart=yes\n") == null);
}

test "what the PC can't do without" {
    const S = struct {
        fn needed(name: []const u8, mine: bool) bool {
            return Service.needed(&.{ .name = name, .state = .running, .mine = mine });
        }
    };
    for ([_][]const u8{ "dbus-broker", "systemd-logind", "ly", "ly@tty2", "user@1000", "polkit" }) |n| try testing.expect(S.needed(n, false));
    for ([_][]const u8{ "sshd", "lyrics", "cups", "NetworkManager", "plasma-kwin_wayland" }) |n| try testing.expect(!S.needed(n, false));
    for ([_][]const u8{ "plasma-kwin_wayland", "dbus-broker" }) |n| try testing.expect(S.needed(n, true));
    try testing.expect(!S.needed("pipewire", true));
}

/// Both buses, with a made-up systemd on each.
const Pair = struct {
    pc: *Systemd,
    mine: *Systemd,
    env: [2:null]?[*:0]const u8,

    fn start() !Pair {
        const pc = try Systemd.start(testing.allocator, "SYSTEM");
        errdefer pc.deinit();
        const mine = try Systemd.start(testing.allocator, "SESSION");
        return .{ .pc = pc, .mine = mine, .env = .{ pc.variable(), mine.variable() } };
    }
    fn play(p: *Pair) !void {
        try p.pc.play();
        try p.mine.play();
    }
    fn deinit(p: *Pair) void {
        p.pc.deinit();
        p.mine.deinit();
    }
};

test "the list: both buses, their order, what isn't a service of use, and one that says nothing" {
    const dir = zui.os.private_file.testing_dir;
    const root = try dir.make("watchtower-units");
    defer dir.removeTree(root.slice()) catch {};
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const texts = [_][3][]const u8{
        .{ "web.service", "enabled", "[Unit]\nDescription=Web pages\n" },
        .{ "backup.service", "disabled", "[Unit]\nDescription=Copies\n[Service]\nType=oneshot\n" },
        .{ "sshd.service", "enabled", "[Unit]\nDescription=Not what it says itself\n" },
        .{ "help.service", "static", "[Unit]\nDescription=Helps\n" },
        .{ "off.service", "masked", "" },
        .{ "vm@.service", "disabled", "[Unit]\nDescription=Many\n" },
        .{ "systemd-x.service", "disabled", "[Unit]\nDescription=Its own\n" },
    };
    var files: [texts.len + 1][2][]const u8 = undefined;
    for (texts, files[0..texts.len]) |t, *f| {
        f.* = .{ try std.fs.path.join(a, &.{ root.slice(), t[0] }), t[1] };
        try zui.os.private_file.replaceQuick(f[0], t[2]);
    }
    files[texts.len] = .{ try std.fs.path.join(a, &.{ root.slice(), "lost.service" }), "enabled" };

    var p: Pair = try .start();
    defer p.deinit();
    p.pc.files = &files;
    p.pc.units = &.{
        .{ .name = "sshd.service", .words = "Remote login" },
        .{ .name = "Alpha.service", .words = "First", .active = "reloading", .sub = "reload" },
        .{ .name = "once.service", .sub = "exited" },
        .{ .name = "broken.service", .words = "Falls over", .active = "failed", .sub = "failed" },
        .{ .name = "slow.service", .active = "activating", .sub = "start" },
        .{ .name = "bye.service", .active = "deactivating", .sub = "stop-sigterm" },
        .{ .name = "dead.service", .active = "inactive", .sub = "dead" },
        .{ .name = "nowhere.service", .load = "not-found" },
        .{ .name = "cups.socket" },
        .{ .name = "app-x.service", .words = "The PC's own may be called so" },
    };
    p.mine.units = &.{ .{ .name = "sshd.service", .words = "Mine" }, .{ .name = "app-notes.service" }, .{ .name = "dbus-:1.2-x.service" } };
    p.pc.firmware = 9_000_000;
    p.pc.finish = 23_800_000;
    try p.play();

    var system: Bus = .{ .gpa = testing.allocator, .env = .{ .block = &p.env }, .which = .system, .patience = 300 * std.time.ns_per_ms };
    defer system.close();
    var u: Units = .init(testing.allocator, .{ .block = &p.env }, &system);
    u.session.patience = system.patience;
    defer u.deinit();
    const S = struct {
        fn is(al: Allocator, list: []const Service, want: []const u8) !void {
            var out: std.ArrayList(u8) = .empty;
            for (list) |s| try out.print(al, "{s}{s}:{t} ", .{ if (s.mine) "~" else "", s.name, s.state });
            try testing.expectEqualStrings(want, out.items);
        }
    };
    const all = "broken:failed Alpha:running app-x:running bye:stopping slow:starting sshd:running ~sshd:running web:stopped ";
    try S.is(a, try u.list(a), all);
    const first = try u.list(a);
    try S.is(a, first, all);
    try testing.expectEqualStrings("Remote login", first[5].words);
    try testing.expectEqualStrings("Mine", first[6].words);
    try testing.expectEqualStrings("Web pages", first[7].words);
    try testing.expectEqual([2]bool{ false, false }, u.silent);
    try testing.expectEqual(@as(u64, 32_800), u.bootTime());
    // One that is silent: nothing of its, and it is known why.
    p.pc.answer.store(.mute, .release);
    try S.is(a, try u.list(a), "~sshd:running ");
    try testing.expectEqual([2]bool{ true, false }, u.silent);
    p.pc.answer.store(.yes, .release);
    try S.is(a, try u.list(a), all);
    try testing.expectEqual([2]bool{ false, false }, u.silent);
}

fn comes(d: *Doer) !Outcome {
    const until = sys.monoNs() + 5 * std.time.ns_per_s;
    while (sys.monoNs() < until) : (sys.sleepNs(std.time.ns_per_ms)) if (d.take()) |o| return o;
    return error.NeverComes;
}

test "an order goes to the right bus with the right words, and what comes of it" {
    var p: Pair = try .start();
    defer p.deinit();
    try p.play();
    var d: Doer = try .init(testing.allocator, .{ .block = &p.env });
    defer d.deinit();
    const sshd: Service = .{ .name = "sshd", .state = .running };
    const sound: Service = .{ .name = "sound", .state = .stopped, .mine = true };
    try testing.expect(d.begin(Order.of(&sshd, false).?));
    // One at a time.
    try testing.expect(!d.begin(Order.of(&sound, true).?));
    try testing.expectEqual(Outcome.done, try comes(&d));
    try testing.expectEqualStrings("StopUnit sshd.service replace!", p.pc.order);
    try testing.expect(d.begin(Order.of(&sound, true).?));
    try testing.expectEqual(Outcome.done, try comes(&d));
    try testing.expectEqualStrings("StartUnit sound.service replace!", p.mine.order);
    for ([_]Systemd.Answer{ .denied, .dismissed, .gone }, [_]Outcome{ .refused, .refused, .failed }) |answer, want| {
        p.pc.answer.store(answer, .release);
        try testing.expect(d.begin(Order.of(&sshd, false).?));
        try testing.expectEqual(want, try comes(&d));
    }
    try testing.expectEqual(sshd.id(), Order.of(&sshd, false).?.id());
    try testing.expect(sshd.id() != (Service{ .name = "sshd", .state = .running, .mine = true }).id());
    try testing.expect(Order.of(&.{ .name = &@as([257]u8, @splat('x')), .state = .running }, false) == null);
}

test "an order with nobody there fails, and quitting doesn't wait for a password" {
    const nobody = [_:null]?[*:0]const u8{"DBUS_SYSTEM_BUS_ADDRESS=unix:abstract=watchtower-nobody-here"};
    var d: Doer = try .init(testing.allocator, .{ .block = &nobody });
    try testing.expect(d.begin(Order.of(&.{ .name = "x", .state = .running }, false).?));
    try testing.expectEqual(Outcome.failed, try comes(&d));
    d.deinit();

    var p: Pair = try .start();
    defer p.deinit();
    p.pc.answer.store(.mute, .release);
    try p.play();
    d = try .init(testing.allocator, .{ .block = &p.env });
    try testing.expect(d.begin(Order.of(&.{ .name = "x", .state = .running }, false).?));
    const until = sys.monoNs() + 5 * std.time.ns_per_s;
    while (p.pc.calls.load(.acquire) == 0 and sys.monoNs() < until) sys.sleepNs(std.time.ns_per_ms);
    // It waits, longer than for an ordinary answer.
    sys.sleepNs(250 * std.time.ns_per_ms);
    try testing.expect(d.take() == null);
    const from = sys.monoNs();
    d.deinit();
    try testing.expect(sys.monoNs() - from < std.time.ns_per_s);
}
