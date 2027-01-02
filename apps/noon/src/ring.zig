//! `noon --ring`: systemd starts it when something is due (see `schedule.zig`). It finds out what,
//! plays, shows the card over everything, and ends once it is answered. `noon --try` does the same
//! for nothing, to hear it.

const std = @import("std");
const zui = @import("zui");
const state_mod = @import("state.zig");
const alarm_mod = @import("alarm.zig");
const app_mod = @import("app.zig");
const words = @import("words.zig");
const civil = @import("shared").civil;
const fonts_mod = @import("fonts.zig");
const card_mod = @import("card.zig");
const Schedule = @import("schedule.zig").Schedule;
const Moment = @import("moment.zig").Moment;
const Sound = @import("sound.zig").Sound;
const zone_mod = @import("shared").zone;
const Zone = zone_mod.Zone;
const Card = card_mod.Card;

const sys = zui.os.sys;
const spawn = zui.os.spawn;
const surface = zui.surface;
const input = zui.input;
const text = zui.text;
const runner = zui.runner;
const linux = std.os.linux;

/// So long it rings before it gives up.
const alarm_rings_ms = 10 * 60_000;
const timer_rings_ms = 5 * 60_000;

pub const What = union(enum) {
    /// The alarm's number, and when it was due.
    alarm: struct { id: u32, at: i64 },
    timer: struct { at: i64 },
    /// Only to hear it.
    trial,
    /// It couldn't ring: the PC was off or asleep, or nobody came.
    missed: struct { id: u32, at: i64, rang: bool },
    missed_timer: struct { at: i64, span: i64, rang: bool },

    fn rings(w: What) bool {
        return switch (w) {
            .alarm, .timer, .trial => true,
            .missed, .missed_timer => false,
        };
    }
};

/// What is due at `now` (milliseconds). What is too late is written down as missed, and told.
pub fn due(store: *state_mod.Store, zone: *const Zone, now: i64) ?What {
    const sec = @divFloor(now, 1000);
    const s = store.begin();
    defer store.commit();
    var missed: ?What = null;
    var best: ?What = null;
    for (s.alarms.items()) |*a| {
        const at = a.due(zone, sec) orelse continue;
        if (sec - at <= alarm_mod.late_s) {
            if (best == null or at < best.?.alarm.at) best = .{ .alarm = .{ .id = a.id, .at = at } };
            continue;
        }
        a.stop(sec);
        a.missed = at;
        if (missed == null or at > missed.?.missed.at) missed = .{ .missed = .{ .id = a.id, .at = at, .rang = false } };
    }
    if (s.timer.due(now)) {
        const end = s.timer.end;
        const span = s.timer.span;
        if (now - end <= alarm_mod.late_s * 1000) return .{ .timer = .{ .at = end } };
        s.timer.reset();
        missed = missed orelse .{ .missed_timer = .{ .at = end, .span = span, .rang = false } };
    }
    return best orelse missed;
}

/// Whether what rings still has to: the window may have switched it off.
fn stillDue(s: *const state_mod.State, zone: *const Zone, what: What, now: i64) bool {
    switch (what) {
        .alarm => |a| for (s.alarms.all()) |*x| {
            if (x.id == a.id) return x.due(zone, @divFloor(now, 1000)) != null;
        } else return false,
        .timer => return s.timer.due(now),
        else => return true,
    }
}

/// How many others should ring now besides `what`.
fn waiting(s: *const state_mod.State, zone: *const Zone, what: What, now: i64) usize {
    const sec = @divFloor(now, 1000);
    var n: usize = 0;
    for (s.alarms.all()) |*a| {
        if (what == .alarm and what.alarm.id == a.id) continue;
        const at = a.due(zone, sec) orelse continue;
        if (sec - at <= alarm_mod.late_s) n += 1;
    }
    if (what != .timer and s.timer.due(now) and now - s.timer.end <= alarm_mod.late_s * 1000) n += 1;
    return n;
}

const Answer = enum { later, stop, nobody };

/// Writes down what was answered. What there is to tell after that, if anything.
fn answered(store: *state_mod.Store, what: What, how: Answer, now: i64) ?What {
    const sec = @divFloor(now, 1000);
    switch (what) {
        .alarm => |w| {
            const s = store.begin();
            defer store.commit();
            const a = s.alarm(w.id) orelse return null;
            switch (how) {
                .later => a.sleepOn(sec),
                .stop => {
                    a.stop(sec);
                    a.missed = 0;
                },
                .nobody => {
                    a.stop(sec);
                    a.missed = w.at;
                    return .{ .missed = .{ .id = w.id, .at = w.at, .rang = true } };
                },
            }
        },
        .timer => |w| {
            const t = &store.begin().timer;
            defer store.commit();
            const span = t.span;
            if (how == .later) t.more(now) else t.reset();
            if (how == .nobody) return .{ .missed_timer = .{ .at = w.at, .span = span, .rang = true } };
        },
        else => {},
    }
    return null;
}

const Ring = struct {
    gpa: std.mem.Allocator,
    env: sys.Environ,
    app: *app_mod.App,
    card: Card,
    sound: Sound = .{},
    what: What,
    /// When it began, monotonic: a clock that is set doesn't make it ring longer.
    since: u64 = 0,
    name: alarm_mod.Name = .{},
    big: [24]u8 = undefined,
    small: [96]u8 = undefined,
    more: [40]u8 = undefined,
    awake: ?spawn.pid_t = null,
    /// Wakes it when the next one is due.
    moment: Moment = .{},
    /// The card's words are others now.
    fresh: bool = false,

    /// Takes up `what`: its words, and its sound.
    fn begin(r: *Ring, what: What) void {
        r.what = what;
        r.since = sys.monoNs();
        r.fresh = true;
        const app = r.app;
        const c = &r.card;
        c.answer = null;
        c.small = "";
        c.stop = "Stop";
        c.later = "";
        c.light = !app.isDark();
        c.tint = app.tint();
        const clock = struct {
            fn f(a: *const app_mod.App, t: i64, buf: []u8) []const u8 {
                const m = civil.secondOf(a.home.local(t)) / 60;
                return words.clock(m / 60, m % 60, a.twelve(), buf);
            }
        }.f;
        var b: [24]u8 = undefined;
        switch (what) {
            .alarm => |a| {
                r.nameOf(a.id);
                c.big = clock(app, a.at, &r.big);
                c.later = "Snooze 10 minutes";
            },
            .trial => {
                r.name = .from("This is how an alarm sounds");
                c.big = clock(app, @divFloor(app.wall, 1000), &r.big);
            },
            .timer => {
                c.big = "Time is up";
                r.name = .from(std.fmt.bufPrint(&r.small, "{s} timer", .{words.length(app.state().timer.span, &b)}) catch "");
                c.later = "5 more minutes";
            },
            .missed => |m| {
                r.nameOf(m.id);
                c.big = clock(app, m.at, &r.big);
                c.small = if (m.rang) "It rang for 10 minutes." else "You missed it: the PC was off or asleep.";
                c.stop = "OK";
            },
            .missed_timer => |m| {
                c.big = clock(app, @divFloor(m.at, 1000), &r.big);
                r.name = .from(std.fmt.bufPrint(&r.small, "{s} timer", .{words.length(m.span, &b)}) catch "");
                c.small = if (m.rang) "It rang for 5 minutes." else "It ended while the PC was off or asleep.";
                c.stop = "OK";
            },
        }
        c.name = r.name.slice();
        if (what.rings()) {
            r.sound.start(r.env, if (what == .timer) .timer else .alarm);
            if (what != .trial) r.stayAwake();
        } else r.quiet();
    }
    fn nameOf(r: *Ring, id: u32) void {
        r.name = if (r.app.store.state.alarm(id)) |a| a.name else .{};
    }
    fn quiet(r: *Ring) void {
        r.sound.stop();
        if (r.awake) |pid| {
            spawn.signalGroup(pid, .TERM);
            _ = spawn.wait(pid) catch {};
        }
        r.awake = null;
    }

    /// The PC doesn't fall asleep again while it rings, and KDE's screen comes on.
    fn stayAwake(r: *Ring) void {
        if (r.awake != null) return;
        if (spawn.onPath(r.env, "systemd-inhibit")) |p| {
            r.awake = spawn.spawn(p.z(), &.{ "systemd-inhibit", "--what=sleep:idle", "--who=Clock", "--why=An alarm is ringing", "--mode=block", "--no-ask-password", "sleep", "660" }, .{ .environ = r.env, .own_group = true }) catch null;
        }
        if (spawn.onPath(r.env, "kscreen-doctor")) |p| {
            // Nobody waits for it: it is gone when this program is.
            _ = spawn.spawn(p.z(), &.{ "kscreen-doctor", "--dpms", "on" }, .{ .environ = r.env, .own_group = true }) catch {};
        }
    }

    /// Goes on with what comes after `how`. False when there is nothing more.
    fn next(r: *Ring, how: Answer) bool {
        r.app.wall = wallMs();
        if (r.what == .trial) return false;
        const told = answered(&r.app.store, r.what, how, r.app.wall);
        const what = told orelse due(&r.app.store, &r.app.home, r.app.wall) orelse return false;
        r.begin(what);
        return true;
    }

    /// Whether to go on, after whatever may have happened. `how` is what was pressed.
    fn step(r: *Ring) bool {
        r.app.wall = wallMs();
        if (r.card.answer) |a| {
            r.card.answer = null;
            return r.next(if (a == .later) .later else .stop);
        }
        if (r.deadline()) |t| if (sys.monoNs() >= t) return r.next(.nobody);
        if (!stillDue(r.app.state(), &r.app.home, r.what, r.app.wall)) return r.next(.stop);
        r.moment.arm(r.app.nextAt());
        const more = waiting(r.app.state(), &r.app.home, r.what, r.app.wall);
        if (r.what.rings() and r.what != .trial) {
            const words_ = if (more == 0) "" else if (more == 1) "One more is waiting." else std.fmt.bufPrint(&r.more, "{d} more are waiting.", .{more}) catch "";
            if (!std.mem.eql(u8, words_, r.card.small)) r.fresh = true;
            r.card.small = words_;
            return true;
        }
        if (more == 0) return true;
        // Something rings now. For that a trial ends, and the real one comes; what was missed is
        // written down, and makes room.
        if (r.what == .trial) return false;
        r.begin(due(&r.app.store, &r.app.home, r.app.wall) orelse return true);
        return true;
    }
    /// `moment` woke it. If the clock was set, what runs is moved and written down.
    fn woke(r: *Ring) void {
        if (!r.moment.heard()) return;
        _ = r.app.begin();
        r.app.end(false);
    }
    /// When it gives up.
    fn deadline(r: *const Ring) ?u64 {
        const ms: u64 = switch (r.what) {
            .alarm => alarm_rings_ms,
            .timer => timer_rings_ms,
            .trial => 60_000,
            .missed, .missed_timer => return null,
        };
        return r.since + ms * std.time.ns_per_ms;
    }
};

fn wallMs() i64 {
    return @intCast(sys.wallNs() / std.time.ns_per_ms);
}

/// The card on the screen: over everything where the desktop can do that, or as a small window.
const Shown = struct {
    r: *Ring,
    display: *surface.Display,
    seat: *input.Seat,
    layer: surface.LayerSurface = undefined,
    window: surface.Toplevel = undefined,
    floats: bool,
    ui: zui.Ui,
    renderer: text.Renderer,
    late_fonts: text.desktop.Late = .{},
    chrome: surface.Chrome = .{},
    built: [3]u32 = .{ 0, 0, 0 },
    notify_slot: ?usize = null,
    moment_slot: ?usize = null,
    going: bool = true,

    fn surfaceOf(m: *Shown) *surface.Surface {
        return if (m.floats) &m.layer.surface else &m.window.surface;
    }

    pub fn handle(m: *Shown, msg: zui.wl.Message) !void {
        _ = try m.display.handle(msg);
        if (m.floats) {
            _ = try m.layer.handle(msg);
            // The screen it was on is gone, say: a new one, on another.
            if (m.layer.closed) return error.CardGone;
        } else if (try m.window.handle(msg)) |event| if (event == .close) {
            m.r.card.answer = .stop;
        };
        if (try m.seat.handle(msg)) |event| {
            const at = runner.stamp(event, sys.monoNs());
            switch (event) {
                // Not Enter or Space: a window may take the keys from somebody who is typing.
                .key => |*k| if (k.state == .pressed and k.surface == m.surfaceOf().id and k.key == .escape) {
                    m.r.card.answer = .stop;
                },
                .pointer => |*f| if (f.surface == m.surfaceOf().id or f.entered) {
                    _ = try m.seat.setCursor(.default);
                },
                else => {},
            }
            var buf: [runner.max_events]zui.ui.Event = undefined;
            for (runner.translate(event, m.surfaceOf().id, &buf)) |e| _ = m.ui.inputAt(e, at);
        }
    }

    pub fn update(m: *Shown, loop: *surface.Loop) !void {
        const now = sys.monoNs();
        const app = m.r.app;
        if (m.notify_slot) |i| if (loop.ready(i) != 0) {
            _ = app.heard();
        };
        if (m.late_fonts.count > 0) _ = m.late_fonts.reap();
        if (m.moment_slot) |i| if (loop.ready(i) != 0) m.r.woke();
        if (!m.r.step()) {
            m.going = false;
            return loop.stop();
        }
        if (m.r.fresh) m.ui.refresh();
        m.r.fresh = false;
        const s = m.surfaceOf();
        _ = s.check(now);
        const size = if (m.floats) m.layer.size() else m.window.size();
        const scale = s.wanted();
        const fresh = size[0] != m.built[0] or size[1] != m.built[1] or scale.per120 != m.built[2];
        if (s.configured and size[0] > 0 and size[1] > 0 and !s.waiting() and (fresh or m.ui.needsFrameAt(now))) {
            for (0..m.ui.buildLimit()) |_| {
                m.ui.beginFrame(.{ .size = size, .scale = scale, .now = now });
                Card.view(&m.ui, &m.r.card);
                const out = try m.ui.endFrame();
                s.damageRegion(&out.damage);
                if (!m.ui.needs) break;
            }
            m.built = .{ size[0], size[1], scale.per120 };
        }
        if (m.r.card.move_asked) {
            m.r.card.move_asked = false;
            if (!m.floats) try m.window.move(m.seat.id, m.seat.lastSerial());
        }
        s.animate(m.ui.animating);
        if (if (m.floats) m.layer.wantsFrame() else m.window.wantsFrame()) {
            if (if (m.floats) try m.layer.begin() else try m.window.begin()) |frame| {
                var canvas = frame.canvas();
                const redraw = frame.redraw.items();
                zui.draw.replay(&canvas, &m.ui.list, redraw, .{ .background = .transparent, .text = m.renderer.textRenderer() });
                if (m.floats) try m.layer.present(&frame) else {
                    m.chrome.finish(&m.window, frame.pixels, frame.width, frame.height, frame.scale, redraw);
                    try m.window.present(&frame);
                }
            }
        }
        // A button was pressed in this very frame.
        if (m.r.card.answer != null) loop.wakeAt(now);
        loop.wakeAt(s.deadline());
        loop.wakeAt(m.seat.deadline());
        loop.wakeAt(m.r.deadline());
        if (m.ui.deadline()) |t| if (t > now) loop.wakeAt(t);
    }
};

/// Shows the card until everything is answered. Fails when there is no desktop to show it on.
fn show(r: *Ring, env: sys.Environ) !void {
    const gpa = r.gpa;
    var display: surface.Display = undefined;
    try display.init(env);
    defer display.deinit();
    var seat: input.Seat = undefined;
    try seat.init(&display.conn, &display.globals, .{ .keymap = .on_focus });
    defer seat.deinit();
    var fonts: text.Fonts = .{};
    const loaded = try fonts_mod.desktop(&fonts, env);
    var cache: text.GlyphCache = try .init(gpa, .{});
    defer cache.deinit();
    var m: Shown = .{
        .r = r,
        .display = &display,
        .seat = &seat,
        .floats = display.layer_shell != 0,
        .ui = .init(gpa, .{ .fonts = &fonts, .theme = &zui.ui.Theme.dark }),
        .renderer = .{ .fonts = &fonts, .cache = &cache },
        .late_fonts = loaded.late,
    };
    defer m.ui.deinit();
    r.card.floats = m.floats;
    const margin = card_mod.margin;
    const inside = card_mod.size;
    if (m.floats) try m.layer.init(&display, .{
        .layer = .overlay,
        .namespace = "noon-alarm",
        .size = .{ inside[0] + 2 * margin, inside[1] + 2 * margin },
        .exclusive_zone = -1,
        // Whoever is typing goes on typing where they were. It is answered with the pointer.
        .keyboard = .none,
        .input = &.{.{ margin, margin, inside[0], inside[1] }},
        .surface = .{ .format = .argb8888 },
    }) else try m.window.init(&display, .{
        .title = "Clock",
        .app_id = "noon",
        .size = inside,
        .min_size = inside,
        .max_size = inside,
        .decorations = .client,
        .surface = .{ .format = .argb8888 },
    });
    defer if (m.floats) m.layer.deinit() else m.window.deinit();
    var loop: surface.Loop = .init(&display.conn);
    if (r.app.store.notify >= 0) m.notify_slot = try loop.add(r.app.store.notify, linux.POLL.IN);
    if (r.moment.fd >= 0) m.moment_slot = try loop.add(r.moment.fd, linux.POLL.IN);
    try @import("shared").ended.by("noon", env, loop.run(&m));
    if (m.going) return error.CardGone;
}

/// systemd may have started before the desktop did, and then doesn't know its name.
fn withDisplay(env: sys.Environ, arena: std.mem.Allocator) sys.Environ {
    if (env.get("WAYLAND_DISPLAY") != null or env.get("WAYLAND_SOCKET") != null) return env;
    const run = env.folder("XDG_RUNTIME_DIR") orelse return env;
    for (0..10) |i| {
        const name = std.fmt.allocPrint(arena, "wayland-{d}", .{i}) catch return env;
        const p = sys.Path.join(&.{ run, name }) catch return env;
        if (sys.versionAt(p.z()) != .file) continue;
        var list: std.ArrayList(?[*:0]const u8) = .empty;
        for (env.block) |v| list.append(arena, v) catch return env;
        list.append(arena, (std.fmt.allocPrintSentinel(arena, "WAYLAND_DISPLAY={s}", .{name}, 0) catch return env).ptr) catch return env;
        list.append(arena, null) catch return env;
        return .{ .block = list.items[0 .. list.items.len - 1 :null] };
    }
    return env;
}

pub fn main(gpa: std.mem.Allocator, env: sys.Environ, folder: ?sys.Path, program: []const u8, trial: bool) !void {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    // One at a time: the one that rings looks for what comes after it. A trial only looks whether
    // one rings, and never keeps a real one from it.
    var alone: sys.fd_t = -1;
    if (folder) |*f| {
        sys.makePath(f.slice(), 0o700) catch {};
        const p = try sys.Path.join(&.{ f.slice(), "ringing" });
        if (zui.os.private_file.forLock(p.z())) |fd| {
            alone = fd;
            if (!(sys.tryLock(fd) catch true)) return;
            if (trial) {
                sys.close(fd);
                alone = -1;
            }
        } else |_| {}
    }
    defer if (alone >= 0) sys.close(alone);

    var app: app_mod.App = .init(gpa, folder);
    defer app.deinit();
    // Nobody waits for this one to draw, and an alarm that was stopped must not ring again.
    app.store.patience_ms = 3000;
    app.wall = wallMs();
    _ = app.findHome();
    app.desk_twelve = @import("shared").when.twelveHours(gpa, env);
    var desk: zui.dbus.look.Follow = .init(gpa, env);
    defer desk.deinit();
    desk.settle(zui.dbus.look.limit_ns);
    app.desk = desk.now;
    app.ours = desk.ours;
    var schedule: Schedule = .init(gpa, env, program);
    defer schedule.deinit();

    var r: Ring = .{ .gpa = gpa, .env = env, .app = &app, .card = .{ .painter = .{ .gpa = gpa } }, .what = .trial };
    defer r.card.deinit();
    defer r.quiet();
    r.moment = .init();
    defer r.moment.deinit();
    if (trial) r.begin(.trial) else {
        // A moment early is no reason to go home.
        const what = due(&app.store, &app.home, wallMs()) orelse blk: {
            sys.sleepNs(300 * std.time.ns_per_ms);
            break :blk due(&app.store, &app.home, wallMs());
        } orelse {
            schedule.update(app.state(), &app.home, wallMs());
            return schedule.finish(app.state(), &app.home, wallMs());
        };
        r.begin(what);
    }
    app.store.listen();
    while (true) {
        untilAnswered(&r, env, arena);
        r.quiet();
        if (trial) return;
        schedule.update(app.state(), &app.home, wallMs());
        schedule.finish(app.state(), &app.home, wallMs());
        // systemd doesn't start this program again while it still runs: what came due just now is
        // rung from here.
        r.begin(due(&app.store, &app.home, wallMs()) orelse return);
    }
}

/// Without a desktop it only sounds, and looks for one each second.
fn untilAnswered(r: *Ring, env: sys.Environ, arena: std.mem.Allocator) void {
    const patience = sys.monoNs() + 20 * std.time.ns_per_min;
    while (true) {
        show(r, withDisplay(env, arena)) catch {
            sys.sleepNs(std.time.ns_per_s);
            _ = r.app.heard();
            r.woke();
            if (!r.step()) return;
            if (!r.what.rings() and sys.monoNs() > patience) return;
            continue;
        };
        return;
    }
}

// ── tests ───────────────────────────────────────────────────────────────────────────────────

const testing = std.testing;

test "what is due, what comes after it, and what was missed" {
    var store: state_mod.Store = .init(testing.allocator, null);
    const z: Zone = .utc;
    const day = 1_800_057_600; // midnight, a Saturday
    const seven = (day + 7 * 3600) * 1000;
    const s = &store.state;
    _ = s.alarms.add(.{ .id = 1, .hour = 7, .min = 0, .days = 0b1111111, .done = day, .name = .from("Up") });
    _ = s.alarms.add(.{ .id = 2, .hour = 7, .min = 5, .date = day / 86400, .done = day, .name = .from("Bus") });
    try testing.expect(due(&store, &z, seven - 1) == null);
    const first = due(&store, &z, seven + 20).?;
    try testing.expectEqual(@as(u32, 1), first.alarm.id);
    // Nobody answers for six minutes: then the first one still, and the other after it.
    const later = seven + 6 * 60_000;
    try testing.expectEqual(@as(u32, 1), due(&store, &z, later).?.alarm.id);
    try testing.expect(answered(&store, first, .later, later) == null);
    const second = due(&store, &z, later).?;
    try testing.expectEqual(@as(u32, 2), second.alarm.id);
    try testing.expect(stillDue(s, &z, second, later));
    s.alarms.buf[1].on = false;
    try testing.expect(!stillDue(s, &z, second, later));
    s.alarms.buf[1].on = true;
    const told = answered(&store, second, .nobody, later + alarm_rings_ms).?;
    try testing.expect(told.missed.rang and !told.rings());
    try testing.expect(!s.alarms.buf[1].on);
    // The snoozed one, ten minutes on.
    try testing.expectEqual(@as(u32, 1), due(&store, &z, later + 600_000).?.alarm.id);
    try testing.expect(answered(&store, first, .stop, later + 600_000) == null);
    try testing.expect(due(&store, &z, later + 700_000) == null);
    // The PC sleeps till ten the next day: told once, and not rung.
    const ten = seven + 27 * 3_600_000;
    const missed = due(&store, &z, ten).?;
    try testing.expectEqual(@as(i64, day + 31 * 3600), missed.missed.at);
    try testing.expect(!missed.missed.rang);
    try testing.expect(due(&store, &z, ten) == null);
    try testing.expectEqual(@as(i64, day + 31 * 3600), s.alarms.buf[0].missed);
    // A timer.
    s.timer.set(60_000);
    s.timer.start(ten);
    try testing.expect(due(&store, &z, ten + 59_999) == null);
    const t = due(&store, &z, ten + 60_000).?;
    try testing.expect(answered(&store, t, .later, ten + 61_000) == null);
    try testing.expectEqual(ten + 361_000, s.timer.end);
    try testing.expect(!stillDue(s, &z, t, ten + 62_000));
    try testing.expect(due(&store, &z, ten + 361_000 + 31 * 60_000).?.missed_timer.at == ten + 361_000);
    try testing.expectEqual(@as(i64, 60_000), s.timer.left);
}

test "what else is due is counted, and never what rings already" {
    var s: state_mod.State = .{};
    const z: Zone = .utc;
    const day = 1_800_057_600;
    const seven = day + 7 * 3600;
    for (1..5) |i| _ = s.alarms.add(.{ .id = @intCast(i), .hour = 7, .min = @intCast(i), .days = 0b1111111, .done = day });
    const what: What = .{ .alarm = .{ .id = 1, .at = seven + 60 } };
    try testing.expectEqual(0, waiting(&s, &z, what, (seven + 61) * 1000));
    try testing.expectEqual(1, waiting(&s, &z, what, (seven + 121) * 1000));
    try testing.expectEqual(3, waiting(&s, &z, what, (seven + 300) * 1000));
    try testing.expectEqual(4, waiting(&s, &z, .trial, (seven + 300) * 1000));
    s.timer.set(60_000);
    s.timer.start(seven * 1000);
    try testing.expectEqual(4, waiting(&s, &z, what, (seven + 300) * 1000));
    // Too late to ring.
    try testing.expectEqual(0, waiting(&s, &z, what, (seven + 3 * 3600) * 1000));
}

test "a desktop nobody told systemd about is found" {
    const dir = try zui.os.private_file.testing_dir.make("noon-run");
    defer zui.os.private_file.testing_dir.removeTree(dir.slice()) catch {};
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const block = [_:null]?[*:0]const u8{ "HOME=/x", (try a.printSentinel("XDG_RUNTIME_DIR={s}", .{dir.slice()}, 0)).ptr };
    const env: sys.Environ = .{ .block = &block };
    try testing.expect(withDisplay(env, a).get("WAYLAND_DISPLAY") == null);
    try zui.os.private_file.replaceQuick((try sys.Path.join(&.{ dir.slice(), "wayland-1" })).slice(), "");
    const with = withDisplay(env, a);
    try testing.expectEqualStrings("wayland-1", with.get("WAYLAND_DISPLAY").?);
    try testing.expectEqualStrings("/x", with.get("HOME").?);
}
