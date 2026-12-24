//! Restart, shut down, log out. After the question every window is asked to close, so that an app can still ask about
//! work that isn't saved. When all are gone it happens. If one stays, a small card says which, and nothing is ever
//! forced by itself: only a press does that.

const std = @import("std");
const zui = @import("zui");
const app_mod = @import("app.zig");
const q_ = @import("question.zig");
const fault = @import("fault.zig");
const App = app_mod.App;
const Name = app_mod.Name;
const Way = app_mod.Way;
const Job = @import("job.zig").Job;
const second = std.time.ns_per_s;

/// Most windows are gone much sooner. Only then it is said what is waited for.
const patience = 1500 * std.time.ns_per_ms;

/// What must not be interrupted, by the ones who say so: an update for example.
const look = [_][*:0]const u8{ "systemd-inhibit", "--list", "--mode=block", "--json=short", "--no-pager" };

pub const End = struct {
    way: ?Way = null,
    since: u64 = 0,
    /// Its card is there.
    seen: bool = false,
    /// The windows that were left at the last look, and the one that was brought to the front.
    left: usize = 0,
    front: u32 = 0,
    /// It can't happen, and why.
    failed: Name = .{},
    /// For the question: what isn't done yet.
    busy: Name = .{},
    look_at: u64 = 0,
    doing: enum { nothing, look, go, sleep } = .nothing,
    job: Job = .{},
    moves: q_.Moves = .{},

    pub fn deinit(e: *End, gpa: std.mem.Allocator) void {
        e.job.deinit(gpa);
    }

    /// The question opens: is there something that must be done first?
    pub fn asked(e: *End, app: *App, way: Way) void {
        e.stop();
        e.busy = .{};
        // Whoever logs out leaves the computer on.
        e.look_at = if (way == .leave) 0 else app.time;
    }

    /// Yes: the windows are asked to close.
    pub fn begin(e: *End, app: *App, way: Way) void {
        e.stop();
        e.way = way;
        e.since = app.time;
        for (app.desk.windows.items) |*w| app.desk.close(w.number);
        e.left = app.desk.windows.items.len;
        e.step(app);
    }
    /// Not after all.
    pub fn stop(e: *End) void {
        e.job.stop();
        e.* = .{ .job = e.job, .busy = e.busy, .look_at = e.look_at };
    }

    /// It comes at once, without a question. If it can't be, that is said.
    pub fn sleep(e: *End, app: *App) void {
        app.note("end", "sleep");
        if (!app.live or e.doing == .go) return;
        e.job.stop();
        e.doing = .sleep;
        if (!e.job.start(app.env, &.{ "sh", "-c", "exec systemctl suspend 2>&1" }, "")) e.awake(app, "");
        app.stir();
    }
    fn awake(e: *End, app: *App, said: []const u8) void {
        e.doing = .nothing;
        const why = reason(said);
        app.tell(.moon, "Couldn’t go to sleep", if (std.mem.eql(u8, why, unknown)) "The system refused, and didn’t say why." else why);
    }

    /// Time went by, or a window did.
    pub fn step(e: *End, app: *App) void {
        if (e.job.step(app.gpa)) |good| {
            const what = e.doing;
            e.doing = .nothing;
            if (what == .sleep) {
                if (!good) e.awake(app, e.job.said.items);
            } else if (what == .look) {
                const now: Name = if (good) told(app.gpa, e.job.said.items) else .{};
                if (!std.mem.eql(u8, now.slice(), e.busy.slice())) app.stir();
                e.busy = now;
                e.look_at = app.time + 2 * second;
            } else if (!good and e.way != null) {
                e.failed = .of(reason(e.job.said.items));
                if (!@import("builtin").is_test) std.log.warn("{t} failed: {s}", .{ e.way.?, std.mem.trim(u8, e.job.said.items, " \r\n\t") });
                e.seen = true;
                app.stir();
            }
        }
        if (app.ask) |a| if (a.way()) |w| {
            if (app.live and w != .leave and !e.job.runs() and app.time >= e.look_at) {
                e.doing = .look;
                if (!e.job.start(app.env, &look, "")) e.look_at = app.time + 60 * second;
            }
            return;
        };
        if (e.way == null or e.doing == .go or e.failed.len > 0) return;
        const all = app.desk.windows.items;
        if (all.len == 0) return e.go(app);
        if (all.len != e.left) app.stir();
        e.left = all.len;
        if (!e.seen and app.time < e.since + patience) return;
        if (!e.seen) app.stir();
        e.seen = true;
        // The one that waits for an answer may be on another desktop, or behind others.
        for (all) |*w| if (w.number == e.front) return;
        e.front = all[0].number;
        if (app.desk.active()) |w| {
            e.front = w.number;
            return;
        }
        app.desk.raise(e.front);
    }
    pub fn deadline(e: *const End, app: *const App) ?u64 {
        if (app.ask) |a| if (a.way() != null) return if (e.job.runs() or e.look_at == 0) null else e.look_at;
        return if (e.way != null and !e.seen) e.since + patience else null;
    }

    /// Now, whatever is still open.
    pub fn go(e: *End, app: *App) void {
        const way = e.way orelse return;
        if (e.doing == .go) return;
        e.job.stop();
        e.doing = .go;
        app.note("end", @tagName(way));
        app.stir();
        if (way == .leave) return app.desk.leave();
        if (!app.live) return;
        const words = &[_][*:0]const u8{ "sh", "-c", if (way == .restart) "exec systemctl reboot 2>&1" else "exec systemctl poweroff 2>&1" };
        if (!e.job.start(app.env, words, "")) {
            e.doing = .nothing;
            e.failed = .of(unknown);
            e.seen = true;
        }
    }

    /// Before anything closes.
    pub fn question(e: *const End, app: *App, a: *const app_mod.Ask, b: *[600]u8) q_.Question {
        const way = a.way().?;
        const words = names(way);
        if (e.busy.len > 0) return .{
            .art = .{ .sign = sign(way) },
            .title = words.not_yet,
            .words = e.busy.slice(),
            .yes = words.do,
            .ready = false,
            .on = a.on,
        };
        var n: usize = 0;
        const all = shown(app, &n);
        return .{
            .art = .{ .sign = sign(way) },
            .title = words.ask,
            .words = switch (n) {
                0 => "",
                1 => std.fmt.bufPrint(b, "{s} will close.", .{q_.short(all.list[0].name)}) catch "",
                else => std.fmt.bufPrint(b, "{d} apps will close.", .{n}) catch "",
            },
            .apps = if (n > 1) all else .{},
            .yes = words.do,
            .on = a.on,
        };
    }

    /// Which apps are open, the newest first; each once, however many windows it has. `n`: so many.
    fn shown(app: *App, n: *usize) q_.Shown {
        // Which apps there are, the newest first; each once.
        var all: q_.Shown = .{};
        var ids: [64][]const u8 = undefined;
        const list = app.desk.windows.items;
        var i = list.len;
        windows: while (i > 0) {
            i -= 1;
            const id = app.ownerOf(&list[i]);
            for (ids[0..n.*]) |o| if (std.mem.eql(u8, o, id)) continue :windows;
            if (n.* == ids.len) break;
            ids[n.*] = id;
            n.* += 1;
            if (all.len == all.list.len) {
                all.more += 1;
                continue;
            }
            const known = app.apps.find(id);
            all.list[all.len] = .{ .icon = if (known) |k| k.icon else "", .name = if (known) |k| k.name else id };
            all.len += 1;
        }
        return all;
    }

    /// While it waits, or when it can't happen.
    pub fn card(e: *const End, app: *App, b: *[600]u8) q_.Question {
        const way = e.way.?;
        const words = names(way);
        if (e.failed.len > 0) return .{
            .art = .{ .sign = sign(way) },
            .title = words.failed,
            .words = e.failed.slice(),
            .yes = null,
            .no = "Close",
        };
        const all = app.desk.windows.items;
        const w = for (all) |*w| {
            if (w.number == e.front) break w;
        } else if (all.len > 0) &all[0] else null;
        const id = if (w) |q| app.ownerOf(q) else "";
        const known = app.apps.find(id);
        const name = q_.short(if (known) |k| k.name else id);
        var n: usize = 0;
        _ = shown(app, &n);
        return .{
            .art = .{ .app = .{ .icon = if (known) |k| k.icon else "", .name = name } },
            .title = std.fmt.bufPrint(b, "{s} is still open", .{name}) catch "Still open",
            .words = switch (n) {
                0, 1 => "Check for unsaved work.",
                2 => "Check for unsaved work in both apps.",
                else => std.fmt.bufPrint(b[300..], "Check for unsaved work in all {d} apps.", .{n}) catch "",
            },
            .yes = words.anyway,
            .ready = e.doing != .go,
            .even = true,
        };
    }
};

fn names(way: Way) struct { ask: []const u8, do: []const u8, anyway: []const u8, not_yet: []const u8, failed: []const u8 } {
    return switch (way) {
        .restart => .{ .ask = "Restart?", .do = "Restart", .anyway = "Restart anyway", .not_yet = "Can’t restart yet", .failed = "Couldn’t restart" },
        .off => .{ .ask = "Shut down?", .do = "Shut down", .anyway = "Shut down anyway", .not_yet = "Can’t shut down yet", .failed = "Couldn’t shut down" },
        .leave, .sleep => .{ .ask = "Log out?", .do = "Log out", .anyway = "Log out anyway", .not_yet = "Can’t log out yet", .failed = "Couldn’t log out" },
    };
}

pub fn sign(way: Way) @import("kit.zig").Sign {
    return switch (way) {
        .sleep => .moon,
        .restart => .again,
        .off => .power,
        .leave => .leave,
    };
}

/// "pacman is still working: Installing updates", from what `look` prints.
fn told(gpa: std.mem.Allocator, said: []const u8) Name {
    const One = struct { who: []const u8 = "", what: []const u8 = "", why: []const u8 = "" };
    const all = std.json.parseFromSlice([]const One, gpa, said, .{ .ignore_unknown_fields = true }) catch return .{};
    defer all.deinit();
    for (all.value) |o| {
        var parts = std.mem.splitScalar(u8, o.what, ':');
        while (parts.next()) |w| if (std.mem.eql(u8, w, "shutdown")) {
            var b: [220]u8 = undefined;
            const cut = struct {
                fn cut(s: []const u8) []const u8 {
                    var n = @min(s.len, 90);
                    while (n < s.len and n > 0 and s[n] & 0xc0 == 0x80) n -= 1;
                    return s[0..n];
                }
            }.cut;
            return .of(std.fmt.bufPrint(&b, "{s} is still working: {s}", .{ cut(o.who), cut(o.why) }) catch "Something is still working.");
        };
    }
    return .{};
}
/// Why systemctl couldn't. What it says itself is for the log.
fn reason(said: []const u8) []const u8 {
    if (fault.wantsPassword(said)) return "It needs root.";
    if (std.mem.find(u8, said, "nhibit") != null) return "Another program is still working.";
    return unknown;
}
const unknown = "The computer is still on.";

test "only what holds up a restart counts, and it is said who and why" {
    const t = std.testing;
    try t.expectEqualStrings("", told(t.allocator, "").slice());
    try t.expectEqualStrings("", told(t.allocator, "[]").slice());
    try t.expectEqualStrings("", told(t.allocator,
        \\[{"who":"T3 Code","uid":1000,"what":"sleep","why":"Agents","mode":"block"},{"who":"P","what":"handle-power-key:handle-lid-switch","why":"x"}]
    ).slice());
    try t.expectEqualStrings("pacman is still working: Installing updates", told(t.allocator,
        \\[{"who":"a","what":"sleep","why":"b"},{"who":"pacman","pid":7,"what":"sleep:shutdown","why":"Installing updates","mode":"block"}]
    ).slice());
    // Far too long, with a letter of three bytes where it is cut.
    var b: [900]u8 = undefined;
    const long = try std.fmt.bufPrint(&b, "[{{\"who\":\"{s}€€\",\"what\":\"shutdown\",\"why\":\"{s}\"}}]", .{ @as([]const u8, &@as([89]u8, @splat('w'))), @as([]const u8, &@as([400]u8, @splat('y'))) });
    try t.expect(std.unicode.utf8ValidateSlice(told(t.allocator, long).slice()));
    try t.expectEqualStrings("It needs root.", reason("Call to Reboot failed: Interactive authentication required."));
    try t.expectEqualStrings("Another program is still working.", reason("Operation inhibited by \"pacman\" (PID 7)"));
    // What it can't tell it doesn't guess.
    try t.expectEqualStrings("The computer is still on.", reason("\nSomething else\nmore\n"));
}
