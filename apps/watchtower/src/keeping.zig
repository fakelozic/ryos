//! The switch "Keep recording when closed": the recorder (`recorder.zig`) as a service of the person's
//! own systemd, which starts it at once and whenever they log in. Turning it on writes one small file into
//! ~/.config/systemd/user, turning it off takes that away again. The menu asks how things really are:
//! the service can be stopped from elsewhere.

const std = @import("std");
const zui = @import("zui");
const Bus = @import("bus.zig").Bus;
const keeper = @import("keeper.zig");
const past = @import("past.zig");
const recorder = @import("recorder.zig");
const units = @import("units.zig");
const sys = zui.os.sys;
const linux = std.os.linux;
const Allocator = std.mem.Allocator;

/// `scripts/install.sh` knows it too.
pub const service = "watchtower-recorder.service";
/// The desktop's own. Where it is used, the recorder starts with it and knows what the desktop knows,
/// like the folders the apps' names are in.
const desktop = "graphical-session.target";
/// Where it isn't.
const at_login = "default.target";

pub const Job = enum {
    look,
    on,
    off,
    /// It is an earlier Watchtower's: the one that is installed now takes its place.
    renew,
};
pub const Is = struct {
    running: bool = false,
    /// It starts when the person logs in.
    at_login: bool = false,
    /// It ended and nobody asked it to.
    broke: bool = false,
};
pub const Outcome = struct {
    /// Null when nobody answers.
    is: ?Is = null,
    /// What was asked for wasn't done.
    refused: bool = false,
};

/// What the menu shows and what the person wants, on the drawing thread.
pub const Switch = struct {
    is: ?Is = null,
    /// Asked, and nobody answered.
    silent: bool = false,
    /// What was last asked for couldn't be done.
    failed: ?Job = null,
    /// What the person wants, until it is so.
    wish: ?bool = null,
    /// What is being done.
    doing: ?Job = null,
    /// When it was last looked at.
    at: u64 = 0,

    /// How often it is looked at while the menu is open.
    const often = 2 * std.time.ns_per_s;

    /// Where the knob is; null before the first answer.
    pub fn on(s: *const Switch) ?bool {
        return s.wish orelse (s.is orelse return if (s.silent) false else null).running;
    }
    pub fn flip(s: *Switch) void {
        s.wish = !(s.on() orelse return);
        s.failed = null;
    }
    /// What it does, or what is wrong.
    pub fn words(s: *const Switch) struct { []const u8, bool } {
        if (s.wish == null) {
            if (s.failed) |f| return .{ if (f == .on) "It couldn’t be started, so it is off again." else "It couldn’t be stopped.", true };
            if (s.silent) return .{ "Linux doesn’t answer, so this can’t be turned on right now.", true };
            if (s.is) |i| if (!i.running and i.broke) return .{ "It stopped by itself. Turn it on to try again.", true };
            if (s.is) |i| if (!i.running and i.at_login) return .{ "It was stopped. It starts again when you log in.", false };
            if (s.is) |i| if (i.running and !i.at_login) return .{ "It runs now, but won’t start again when you log in.", false };
        }
        return .{ "The graphs are already filled when you open Watchtower. Keeps the last hour in memory, never on the disk.", false };
    }
    /// What is to be done now, if anything. `open`: the menu shows it.
    pub fn next(s: *Switch, open: bool, now: u64) ?Job {
        if (s.doing != null) return null;
        s.doing = if (s.wish) |w| (if (w) .on else .off) else if (open and (s.at == 0 or now -| s.at >= often)) .look else return null;
        return s.doing;
    }
    pub fn done(s: *Switch, came: Outcome, now: u64) void {
        const job = s.doing orelse return;
        s.doing = null;
        s.at = now;
        s.is = came.is;
        s.silent = came.is == null;
        // It may have been pressed again meanwhile: then that is done next.
        const wish = s.wish orelse return;
        if (job != .on and job != .off) return;
        if (wish != (job == .on)) return;
        s.wish = null;
        s.failed = if (came.refused) job else null;
    }
    /// When to look again while the menu is open.
    pub fn wake(s: *const Switch) u64 {
        return s.at + often;
    }
};

/// Does one job at a time, on a thread of its own.
pub const Doer = struct {
    gpa: Allocator,
    env: sys.Environ,
    ready: zui.os.sync.Bell,
    thread: ?std.Thread = null,
    stop: std.atomic.Value(bool) = .init(false),
    job: Job = .look,
    outcome: Outcome = .{},
    /// How long starting and stopping may take.
    patience: u64 = 3 * std.time.ns_per_s,

    pub fn init(gpa: Allocator, env: sys.Environ) !Doer {
        return .{ .gpa = gpa, .env = env, .ready = try .open() };
    }
    pub fn deinit(d: *Doer) void {
        d.stop.store(true, .release);
        if (d.thread) |t| t.join();
        d.ready.close();
    }
    /// False while the last one isn't done.
    pub fn begin(d: *Doer, job: Job) bool {
        if (d.thread != null) return false;
        d.job = job;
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
        var b: Bus = .{ .gpa = d.gpa, .env = d.env, .which = .session };
        defer b.close();
        // A window that closes lets it finish what it began: half of it would be neither on nor off.
        if (d.job == .look) b.stop = &d.stop;
        var refused = false;
        switch (d.job) {
            .look => {},
            .on => d.turnOn(&b) catch {
                refused = true;
                d.turnOff(&b) catch {};
            },
            .off => d.turnOff(&b) catch {
                refused = true;
            },
            .renew => {
                // Not one start too many, whoever started it before.
                _ = b.call(units.to("ResetFailedUnit"), "s", .{service}) catch {};
                _ = b.call(units.to("TryRestartUnit"), "ss", .{ service, "replace" }) catch {};
            },
        }
        d.outcome = .{ .is = look(&b), .refused = refused };
        d.ready.ring();
    }

    fn turnOn(d: *Doer, b: *Bus) !void {
        var link: [4096]u8 = undefined;
        var text: [6 << 10]u8 = undefined;
        const with_desktop = if (stateOf(b, desktop)) |s| std.mem.eql(u8, s.active, "active") else false;
        const file = try fileOf(d.env);
        try sys.makePath(std.fs.path.dirname(file.slice()).?, 0o755);
        try zui.os.private_file.replaceQuick(file.slice(), try unitText(&text, try keeper.program(&link), with_desktop));
        const all: []const []const u8 = &.{service};
        // Taken over from before, whatever it was wanted by.
        _ = try b.call(units.to("EnableUnitFiles"), "asbb", .{ all, false, true });
        _ = try b.call(units.to("Reload"), "", .{});
        // One that failed too often isn't started again without that.
        _ = b.call(units.to("ResetFailedUnit"), "s", .{service}) catch {};
        _ = try b.call(units.to("RestartUnit"), "ss", .{ service, "replace" });
        // It is on when it answers.
        const until = sys.monoNs() + d.patience;
        while (true) {
            switch (past.ask(d.gpa, d.env)) {
                .all => |bytes| return d.gpa.free(bytes),
                else => {},
            }
            if (sys.monoNs() >= until) return error.NotThere;
            sys.sleepNs(30 * std.time.ns_per_ms);
        }
    }

    /// Does all of it, though a part may fail: as little as can be is left behind.
    fn turnOff(d: *Doer, b: *Bus) !void {
        // Systemd says no when it isn't there any more, which is as good. What counts is how it is after.
        var failed: ?anyerror = null;
        _ = b.call(units.to("StopUnit"), "ss", .{ service, "replace" }) catch |e| if (e != error.Refused) {
            failed = e;
        };
        const all: []const []const u8 = &.{service};
        _ = b.call(units.to("DisableUnitFiles"), "asb", .{ all, false }) catch |e| if (e != error.Refused) {
            failed = e;
        };
        const file = try fileOf(d.env);
        // The links stay when the file was already gone.
        for ([_][]const u8{ desktop, at_login }) |target| {
            var name: [64]u8 = undefined;
            const wants = try sys.Path.join(&.{ std.fs.path.dirname(file.slice()).?, std.fmt.bufPrint(&name, "{s}.wants", .{target}) catch unreachable });
            try sys.removeIfThere((try sys.Path.join(&.{ wants.slice(), service })).z());
            _ = linux.rmdir(wants.z());
        }
        try sys.removeIfThere(file.z());
        // Its folders too, unless there is something else in them.
        var folder = std.fs.path.dirname(file.slice());
        for (0..2) |_| {
            if (sys.check(linux.rmdir((try sys.Path.from(folder.?)).z()))) |_| {} else |_| break;
            folder = std.fs.path.dirname(folder.?);
        }
        if (failed) |e| return e;
        const until = sys.monoNs() + d.patience;
        while (if (stateOf(b, service)) |s| s.lives() else false) {
            if (sys.monoNs() >= until) return error.StillThere;
            sys.sleepNs(30 * std.time.ns_per_ms);
        }
        _ = try b.call(units.to("Reload"), "", .{});
        // Nothing is left of one that had failed.
        _ = b.call(units.to("ResetFailedUnit"), "s", .{service}) catch {};
    }
};

fn fileOf(env: sys.Environ) !sys.Path {
    const folder = try sys.appFolder(env, "XDG_CONFIG_HOME", ".config", "systemd/user") orelse return error.NoHome;
    return sys.Path.join(&.{ folder.slice(), service });
}

/// What is written for systemd. `program` is a full path: ~/.local/bin isn't on everybody's PATH.
fn unitText(buf: []u8, program: []const u8, with_desktop: bool) ![]const u8 {
    // Signs that mean something else there, in no path that anybody has.
    for (program) |c| if (c < ' ' or c == '"' or c == '\\' or c == '$') return error.OddPath;
    var w: std.Io.Writer = .fixed(buf);
    try w.writeAll("# Watchtower wrote this: \"Keep recording when closed\" is on. Turning that off takes it away.\n[Unit]\nDescription=Keeps the last hour for Watchtower’s graphs, in memory only\n");
    if (with_desktop) try w.writeAll("PartOf=" ++ desktop ++ "\nAfter=" ++ desktop ++ "\n");
    // One that can't start is left alone after a few times: each is a line in the journal. Starts that go
    // well are counted too.
    try w.writeAll("StartLimitIntervalSec=5min\nStartLimitBurst=6\n\n[Service]\nType=exec\nExecStart=\"");
    for (program) |c| try w.writeAll(if (c == '%') "%%" else &.{c});
    // Nothing of it goes to the disk: neither its memory, when that is short, nor a line whenever it starts
    // and ends. Only what went wrong is written down.
    try w.writeAll("\" " ++ recorder.word ++ "\nRuntimeDirectory=watchtower\nRuntimeDirectoryMode=0700\nMemorySwapMax=0\nLogLevelMax=warning\nSyslogLevel=warning\nRestart=on-failure\nRestartSec=30\n\n[Install]\nWantedBy=");
    try w.writeAll(if (with_desktop) desktop ++ "\n" else at_login ++ "\n");
    return w.buffered();
}

const State = struct {
    active: []const u8,
    sub: []const u8 = "",

    fn lives(s: State) bool {
        return !std.mem.eql(u8, s.active, "inactive") and !std.mem.eql(u8, s.active, "failed");
    }
};
/// How a unit is, as systemd says, good until the next call; null when it doesn't know it.
fn stateOf(b: *Bus, unit: []const u8) ?State {
    const none: []const []const u8 = &.{};
    const m = b.call(units.to("ListUnitsByPatterns"), "asas", .{ none, @as([]const []const u8, &.{unit}) }) catch return null;
    if (!std.mem.eql(u8, m.signature, "a(ssssssouso)")) return null;
    var r = m.body();
    if ((r.arrayEnd(8) catch return null) == r.pos) return null;
    r.alignTo(8) catch return null;
    var words: [5][]const u8 = undefined;
    for (&words) |*w| w.* = r.string() catch return null;
    return .{ .active = words[3], .sub = words[4] };
}

fn look(b: *Bus) ?Is {
    var is: Is = .{};
    if (stateOf(b, service)) |s| {
        // Between two tries it is as good as off.
        is.broke = std.mem.eql(u8, s.active, "failed") or std.mem.eql(u8, s.sub, "auto-restart");
        is.running = s.lives() and !is.broke;
    }
    const m = b.call(units.to("GetUnitFileState"), "s", .{service}) catch |e| {
        // There is no such file, or nobody there.
        return if (e == error.Refused) is else null;
    };
    var r = m.body();
    is.at_login = std.mem.eql(u8, m.signature, "s") and std.mem.eql(u8, r.string() catch "", "enabled");
    return is;
}

const testing = std.testing;
const Systemd = @import("fake.zig").Systemd;

test "what is written for systemd" {
    var b: [2048]u8 = undefined;
    const all = try unitText(&b, "/home/sam/My 100% apps/watchtower", true);
    try testing.expectEqualStrings(
        \\# Watchtower wrote this: "Keep recording when closed" is on. Turning that off takes it away.
        \\[Unit]
        \\Description=Keeps the last hour for Watchtower’s graphs, in memory only
        \\PartOf=graphical-session.target
        \\After=graphical-session.target
        \\StartLimitIntervalSec=5min
        \\StartLimitBurst=6
        \\
        \\[Service]
        \\Type=exec
        \\ExecStart="/home/sam/My 100%% apps/watchtower" --recorder
        \\RuntimeDirectory=watchtower
        \\RuntimeDirectoryMode=0700
        \\MemorySwapMax=0
        \\LogLevelMax=warning
        \\SyslogLevel=warning
        \\Restart=on-failure
        \\RestartSec=30
        \\
        \\[Install]
        \\WantedBy=graphical-session.target
        \\
    , all);
    const other = try unitText(&b, "/opt/watchtower", false);
    try testing.expect(std.mem.endsWith(u8, other, "WantedBy=default.target\n"));
    try testing.expect(std.mem.find(u8, other, "graphical") == null);
    for ([_][]const u8{ "/a\nExecStart=/b", "/a\"b", "/a\\b", "/a$HOME" }) |p| try testing.expectError(error.OddPath, unitText(&b, p, true));
}

test "the switch: what it shows, and what is done next" {
    const s_ns = std.time.ns_per_s;
    var s: Switch = .{};
    // Nothing is asked while nobody looks.
    try testing.expectEqual(null, s.next(false, 5));
    try testing.expectEqual(null, s.on());
    s.flip();
    try testing.expectEqual(null, s.wish);
    try testing.expectEqual(.look, s.next(true, 5).?);
    try testing.expectEqual(null, s.next(true, 6));
    s.done(.{ .is = .{} }, 7);
    try testing.expectEqual(false, s.on().?);
    try testing.expectEqual(null, s.next(true, 8));
    try testing.expectEqual(.look, s.next(true, 7 + 2 * s_ns).?);
    // Pressed while that is on its way: at once where it should be, and done after it.
    s.flip();
    try testing.expectEqual(true, s.on().?);
    s.done(.{ .is = .{} }, 9);
    try testing.expectEqual(true, s.on().?);
    // Though the menu has closed.
    try testing.expectEqual(.on, s.next(false, 10).?);
    // Off again before it was on.
    s.flip();
    s.done(.{ .is = .{ .running = true, .at_login = true } }, 11);
    try testing.expectEqual(false, s.on().?);
    try testing.expectEqual(.off, s.next(false, 12).?);
    s.done(.{ .is = .{} }, 13);
    try testing.expectEqual(false, s.on().?);
    try testing.expectEqual(null, s.next(false, 14));
    try testing.expectEqual(false, s.words()[1]);
    // It can't be started: back to off, and it says so until the next try.
    s.flip();
    _ = s.next(false, 15);
    s.done(.{ .is = .{}, .refused = true }, 16);
    try testing.expectEqual(false, s.on().?);
    try testing.expectEqual(true, s.words()[1]);
    s.flip();
    try testing.expectEqual(false, s.words()[1]);
    _ = s.next(false, 17);
    s.done(.{ .is = .{ .running = true, .at_login = true } }, 18);
    // Can't be stopped: still on.
    s.flip();
    _ = s.next(false, 19);
    s.done(.{ .is = .{ .running = true }, .refused = true }, 20);
    try testing.expectEqual(true, s.on().?);
    try testing.expectEqual(true, s.words()[1]);
    // Stopped from elsewhere, taken away, and broken.
    for ([_]Is{ .{ .at_login = true }, .{}, .{ .at_login = true, .broke = true } }, [_]bool{ false, false, true }) |is, wrong| {
        s = .{ .is = .{ .running = true }, .doing = .look };
        s.done(.{ .is = is }, 21);
        try testing.expectEqual(false, s.on().?);
        try testing.expectEqual(wrong, s.words()[1]);
    }
    // Turned off for the next login only, or its file is gone.
    s = .{ .is = .{ .running = true } };
    try testing.expectEqual(true, s.on().?);
    try testing.expect(std.mem.find(u8, s.words()[0], "won’t start again") != null);
    // Nobody answers.
    s = .{ .doing = .look };
    s.done(.{}, 22);
    try testing.expectEqual(false, s.on().?);
    try testing.expectEqual(true, s.words()[1]);
}

/// A made-up systemd, folders of its own, and maybe a recorder.
const Rig = struct {
    systemd: *Systemd,
    own: Systemd.Own = .{ .name = service },
    root: sys.Path,
    line: [4096:0]u8 = @splat(0),
    runtime: recorder.Runtime = undefined,
    env: [3:null]?[*:0]const u8 = @splat(null),
    doer: Doer,

    fn start(r: *Rig) !void {
        const root = try zui.os.private_file.testing_dir.make("wt-keep");
        r.* = .{ .systemd = try .start(testing.allocator, "SESSION"), .root = root, .doer = undefined };
        _ = try r.runtime.make();
        _ = try std.fmt.bufPrint(&r.line, "XDG_CONFIG_HOME={s}/config", .{root.slice()});
        r.env = .{ r.systemd.variable(), &r.runtime.line, &r.line };
        r.systemd.own = &r.own;
        r.doer = try .init(testing.allocator, .{ .block = &r.env });
        r.doer.patience = 300 * std.time.ns_per_ms;
        try r.systemd.play();
    }
    fn deinit(r: *Rig) void {
        r.doer.deinit();
        r.systemd.deinit();
        r.runtime.deinit();
        zui.os.private_file.testing_dir.removeTree(r.root.slice()) catch {};
    }
    fn does(r: *Rig, job: Job) !Outcome {
        try testing.expect(r.doer.begin(job));
        const until = sys.monoNs() + 10 * std.time.ns_per_s;
        while (sys.monoNs() < until) : (sys.sleepNs(std.time.ns_per_ms)) if (r.doer.take()) |o| return o;
        return error.NeverComes;
    }
    fn written(r: *Rig) !bool {
        const file = try fileOf(r.doer.env);
        return if (sys.stat(file.z(), true)) |_| true else |_| false;
    }
};

test "on and off, for real but for systemd" {
    var r: Rig = undefined;
    try r.start();
    defer r.deinit();
    try testing.expectEqual(Outcome{ .is = .{} }, try r.does(.look));
    const door: recorder.Door = try .open(r.doer.env);
    var stop: zui.os.sync.Bell = try .open();
    defer stop.close();
    const S = struct {
        fn record(d: *const recorder.Door, bell: zui.os.sync.Bell) void {
            recorder.run(testing.allocator, .{ .proc = "/nowhere", .sys = "/nowhere", .folders = .{ .dirs = &.{} }, .gpu = false, .net = false, .in_memory = &.{} }, d, bell) catch {};
        }
    };
    const thread = try std.Thread.spawn(.{}, S.record, .{ &door, stop });
    defer door.close();
    defer thread.join();
    defer stop.ring();

    try testing.expectEqual(Outcome{ .is = .{ .running = true, .at_login = true } }, try r.does(.on));
    try testing.expectEqualStrings("ELFR", r.own.told());
    try testing.expect(try r.written());
    try testing.expectEqual(Outcome{ .is = .{ .running = true, .at_login = true } }, try r.does(.renew));
    try testing.expectEqualStrings("FT", r.own.told());
    // Stopped from elsewhere.
    r.own.active.store(.gone, .release);
    try testing.expectEqual(Outcome{ .is = .{ .at_login = true } }, try r.does(.look));
    // One that isn't running isn't started by a window that finds it old.
    try testing.expectEqual(Outcome{ .is = .{ .at_login = true } }, try r.does(.renew));
    _ = r.own.told();
    try testing.expectEqual(Outcome{ .is = .{} }, try r.does(.off));
    try testing.expectEqualStrings("SDLF", r.own.told());
    // Neither the file nor the folders that were made for it.
    const config = try sys.Path.join(&.{ r.root.slice(), "config" });
    try testing.expectError(error.NotFound, sys.stat((try sys.Path.join(&.{ config.slice(), "systemd" })).z(), true));
    try testing.expect((try sys.stat(config.z(), true)).kind == .directory);
    // Twice is no harm.
    try testing.expectEqual(Outcome{ .is = .{} }, try r.does(.off));
}

test "one that doesn't start leaves nothing behind, one that doesn't stop is still on" {
    var r: Rig = undefined;
    try r.start();
    defer r.deinit();
    // Systemd says that it runs, but nobody is there to be asked.
    try testing.expectEqual(Outcome{ .is = .{}, .refused = true }, try r.does(.on));
    try testing.expect(!try r.written());
    r.own.starts = .activating;
    r.own.stops = .failed;
    try testing.expectEqual(Outcome{ .is = .{}, .refused = true }, try r.does(.on));
    r.own.active.store(.activating, .release);
    try testing.expectEqual(Outcome{ .is = .{ .broke = true } }, try r.does(.look));
    r.own.active.store(.active, .release);
    r.own.enabled.store(true, .release);
    r.own.stops = .active;
    // But it won't come back at login.
    try testing.expectEqual(Outcome{ .is = .{ .running = true }, .refused = true }, try r.does(.off));
    // Nobody answers at all.
    r.systemd.answer.store(.denied, .release);
    try testing.expectEqual(Outcome{ .is = .{}, .refused = true }, try r.does(.on));
    try testing.expect(!try r.written());
    const nobody = [_:null]?[*:0]const u8{ "DBUS_SESSION_BUS_ADDRESS=unix:abstract=watchtower-nobody-here", &r.runtime.line, &r.line };
    var d: Doer = try .init(testing.allocator, .{ .block = &nobody });
    defer d.deinit();
    for ([_]Job{ .look, .on, .off }) |job| {
        try testing.expect(d.begin(job));
        while (d.thread != null) : (sys.sleepNs(std.time.ns_per_ms)) if (d.take()) |o| {
            try testing.expectEqual(Outcome{ .refused = job != .look }, o);
        };
    }
    try testing.expect(!try r.written());
}
