//! Noon: the clock. The world's times, alarms, a timer and a stopwatch. This file is the window: its
//! loop, keys, wheel and edges. With the window closed nothing of it runs: systemd starts
//! `noon --ring` (`ring.zig`) when something is due.

const std = @import("std");
const zui = @import("zui");
const build_options = @import("build_options");
const view = @import("view.zig");
const app_mod = @import("app.zig");
const words = @import("words.zig");
const fonts_mod = @import("fonts.zig");
const ring = @import("ring.zig");
const Schedule = @import("schedule.zig").Schedule;
const Moment = @import("moment.zig").Moment;
const zone_mod = @import("shared").zone;

const text = zui.text;
const draw = zui.draw;
const surface = zui.surface;
const input = zui.input;
const sys = zui.os.sys;
const spawn = zui.os.spawn;
const runner = zui.runner;
const linux = std.os.linux;
const POLL = linux.POLL;

/// Less memory in every thread (see `zui.os.signal_stack_size`).
pub const std_options: std.Options = .{ .enable_segfault_handler = false, .allow_stack_tracing = false, .signal_stack_size = zui.os.signal_stack_size };

/// systemd is told once nothing was changed for so long.
const settle_ns = 400 * std.time.ns_per_ms;
/// So long it has to start what is due. Then the window does.
const patience_ns = 1500 * std.time.ns_per_ms;
/// What went wrong is tried again.
const again_save_ns = 5 * std.time.ns_per_s;
/// When only the other program was in the way.
const again_busy_ns = std.time.ns_per_s / 2;
const again_plan_ns = 60 * std.time.ns_per_s;
/// The most of a paste that is looked at.
const most_pasted = 1 << 16;

const Main = struct {
    gpa: std.mem.Allocator,
    env: sys.Environ,
    display: *surface.Display,
    seat: *input.Seat,
    window: surface.Toplevel = undefined,
    ui: zui.Ui,
    renderer: text.Renderer,
    app: *app_mod.App,
    schedule: Schedule,
    schedule_slot: ?usize = null,
    clipboard: input.Clipboard,
    clipboard_slot: usize = 0,
    pasted: ?input.clipboard.Reading = null,
    paste_slot: ?usize = null,
    desk: zui.dbus.look.Follow,
    desk_slot: ?usize = null,
    notify_slot: ?usize = null,
    /// Tells when something is due, the PC's clock is set, or it wakes up.
    moment: Moment = .{},
    moment_slot: ?usize = null,
    /// When systemd is told of the changes.
    tell_at: ?u64 = null,
    plan_again: ?u64 = null,
    save_again: ?u64 = null,
    /// When the window starts the ringing itself, and how often it did.
    ring_at: ?u64 = null,
    rung: u8 = 0,
    /// `noon --ring` or `--try`, started from here.
    child: ?spawn.pid_t = null,
    late_fonts: text.desktop.Late = .{},
    chrome: surface.Chrome = .{},
    edge: u32 = 0,
    built: [3]u32 = .{ 0, 0, 0 },
    rounded: ?bool = null,
    closing: bool = false,

    pub fn handle(m: *Main, msg: zui.wl.Message) !void {
        _ = try m.display.handle(msg);
        if (try m.window.handle(msg)) |event| switch (event) {
            .close => m.closing = true,
            else => {},
        };
        if (try m.seat.handle(msg)) |event| try m.take(event);
        try m.clipboard.handle(msg);
    }

    fn take(m: *Main, event: input.Event) !void {
        const at = runner.stamp(event, sys.monoNs());
        switch (event) {
            .key => |*k| m.key(k),
            .pointer => |*f| {
                const window = m.window.surface.id;
                if (f.left != 0) m.edge = 0;
                if (f.surface == window) m.edge = m.chrome.edgeAt(&m.window, f.x, f.y);
                // The edges resize before anything inside sees the press.
                if (m.edge != 0 and f.pressed(input.pointer.button.left)) return m.window.resize(m.seat.id, m.seat.lastSerial(), m.edge);
                if (f.surface == window or f.entered) _ = try m.seat.setCursor(input.Shape.forEdge(m.edge) orelse .default);
                m.feed(event, at);
            },
            else => m.feed(event, at),
        }
    }
    fn feed(m: *Main, event: input.Event, at: u64) void {
        var buf: [runner.max_events]zui.ui.Event = undefined;
        for (runner.translate(event, m.window.surface.id, &buf)) |e| _ = m.ui.inputAt(e, at);
    }

    fn key(m: *Main, k: *const input.KeyEvent) void {
        if (k.surface != m.window.surface.id or !k.down()) return;
        const held = k.state == .repeated;
        if (k.mods.super or k.mods.alt) return;
        const app = m.app;
        app.wall = wallMs();
        defer m.ui.refresh();
        if (k.mods.ctrl and !held) {
            if (k.isKey(.q) or k.isKey(.w)) m.closing = true;
            if (k.key == .tab) {
                app.menu = null;
                app.closeEdit();
                _ = app.key(if (k.mods.shift) .back_tab else .tab);
                return;
            }
        }
        if (app.field()) |f| {
            if (k.mods.ctrl and !held) {
                if (k.isKey(.v)) return m.paste();
                if (k.isKey(.c) or k.isKey(.x)) {
                    if (f.picked().len == 0) return;
                    m.clipboard.copy(.{ .text = f.picked() }, m.seat.lastSerial()) catch return;
                    if (k.isKey(.x)) {
                        f.put(m.gpa, "");
                        app.fieldTyped();
                    }
                    return;
                }
            }
            switch (k.key) {
                .tab, .enter, .kp_enter, .escape, .up, .down => {},
                else => return app.fieldKey(f, k),
            }
        } else if (!k.mods.ctrl and k.text().len > 0 and app.type_(k.text())) return;
        if (k.mods.ctrl) return;
        const what: app_mod.Key = switch (k.key) {
            .left => .left,
            .right => .right,
            .up => .up,
            .down => .down,
            .page_up => .page_up,
            .page_down => .page_down,
            else => blk: {
                if (held) return;
                break :blk switch (k.key) {
                    .tab => if (k.mods.shift) .back_tab else .tab,
                    .enter, .kp_enter => .enter,
                    .escape => .escape,
                    .space => .space,
                    .backspace => .backspace,
                    .home => .home,
                    .end => .end,
                    else => if (k.isKey(.l)) .lap else return,
                };
            },
        };
        _ = app.key(what);
    }

    fn paste(m: *Main) void {
        m.dropPaste();
        switch (m.clipboard.paste(.text, most_pasted) catch .none) {
            .none => {},
            .now => |s| {
                defer m.gpa.free(s);
                m.pastedText(s);
            },
            .reading => |r| m.pasted = r,
        }
    }
    fn pastedText(m: *Main, s: []const u8) void {
        const f = m.app.field() orelse return;
        f.paste(m.gpa, s);
        m.app.fieldTyped();
        m.ui.refresh();
    }
    fn dropPaste(m: *Main) void {
        if (m.pasted) |*r| r.deinit();
        m.pasted = null;
    }
    /// Takes what has come of it, and has the loop wait for the rest.
    fn pasting(m: *Main, loop: *surface.Loop, now: u64) !void {
        if (m.paste_slot) |i| loop.remove(i);
        m.paste_slot = null;
        const r = if (m.pasted) |*r| r else return;
        if (r.step(now)) |whole| {
            if (!whole) {
                m.paste_slot = try loop.add(r.fd, POLL.IN);
                return loop.wakeAt(r.until);
            }
            m.pastedText(r.got.items);
        } else |_| {}
        m.dropPaste();
    }

    /// Has the card come up: the real one, or one to try.
    fn startRing(m: *Main, word: [*:0]const u8) void {
        if (m.child) |pid| {
            // Still there: not another one.
            if ((spawn.tryWait(pid) catch null) == null) return;
            m.child = null;
        }
        const p = sys.Path.from(m.schedule.program) catch return;
        m.child = spawn.spawn(p.z(), &.{ p.z(), word }, .{ .environ = m.env, .stderr = 2, .own_session = true }) catch null;
    }

    /// Keeps systemd knowing what rings when.
    fn plan(m: *Main, loop: *surface.Loop) !void {
        const app = m.app;
        const s = &m.schedule;
        if (m.schedule_slot) |i| if (loop.ready(i) != 0 and s.reap()) s.update(app.state(), &app.home, app.wall);
        const now = sys.monoNs();
        if (!s.works and s.child == null) {
            // It may have been busy, or only just started.
            if (m.plan_again) |t| {
                if (now >= t) app.rings_changed = true;
            } else m.plan_again = now + again_plan_ns;
        } else m.plan_again = null;
        if (app.rings_changed) {
            app.rings_changed = false;
            m.plan_again = null;
            m.tell_at = now + settle_ns;
        }
        if (m.tell_at) |t| if (now >= t) {
            m.tell_at = null;
            s.update(app.state(), &app.home, app.wall);
        };
        loop.wakeAt(m.tell_at);
        loop.wakeAt(m.plan_again);
        if (m.schedule_slot) |i| loop.remove(i);
        m.schedule_slot = if (s.child_fd >= 0) try loop.add(s.child_fd, POLL.IN) else null;
        if (s.child == null and (app.rings_closed != s.works or app.can_wake == s.no_wake)) {
            app.rings_closed = s.works;
            app.can_wake = !s.no_wake;
            m.ui.refresh();
        }
        // What is due and wasn't rung is rung from here: systemd may know nothing of it, or have
        // been told a moment too late.
        if (!app.anyDue()) {
            m.ring_at = null;
            m.rung = 0;
            return m.moment.arm(app.nextAt());
        }
        const at = m.ring_at orelse if (s.works) now + patience_ns else now;
        m.ring_at = at;
        if (m.rung == 2) return;
        if (now >= at) {
            m.startRing("--ring");
            m.rung += 1;
            m.ring_at = now + 30 * std.time.ns_per_s;
        }
        loop.wakeAt(m.ring_at);
    }

    pub fn update(m: *Main, loop: *surface.Loop) !void {
        if (m.closing) return loop.stop();
        const now = sys.monoNs();
        const app = m.app;
        app.wall = wallMs();
        if (m.desk_slot) |i| if (loop.ready(i) != 0 and m.desk.again()) {
            app.desk = m.desk.now;
            m.ui.setMotion(!app.desk.still);
            m.ui.refresh();
        };
        if (m.notify_slot) |i| if (loop.ready(i) != 0 and app.heard()) m.ui.refresh();
        if (m.moment_slot) |i| if (loop.ready(i) != 0 and m.moment.heard()) {
            // If the clock was set, what runs moves with it.
            const ahead = app.state().ahead;
            _ = app.begin();
            app.end(app.state().ahead != ahead);
            m.ui.refresh();
        };
        if (!app.store.failed) m.save_again = null else if (m.save_again) |t| {
            if (now >= t) {
                m.save_again = null;
                _ = app.begin();
                app.end(true);
                m.ui.refresh();
            }
        } else m.save_again = now + @as(u64, if (app.store.busy) again_busy_ns else again_save_ns);
        loop.wakeAt(m.save_again);
        if (loop.ready(m.clipboard_slot) != 0) m.clipboard.step(now);
        if (m.late_fonts.count > 0) _ = m.late_fonts.reap();
        while (m.seat.repeat(now)) |event| try m.take(event);
        try m.pasting(loop, now);
        _ = m.window.surface.check(now);
        const s = &m.window.surface;
        const scale = s.wanted();
        const round = surface.Chrome.rounded(&m.window);
        if (m.rounded != round) {
            m.rounded = round;
            m.ui.invalidate();
        }
        // Its buttons are paler while another window is in use.
        const shown: app_mod.Window = .{ .active = m.window.states.activated, .maximized = m.window.states.maximized };
        if (!std.meta.eql(shown, app.window)) {
            app.window = shown;
            m.ui.refresh();
        }
        const size = m.window.size();
        const fresh = size[0] != m.built[0] or size[1] != m.built[1] or scale.per120 != m.built[2];
        const ready = s.configured and size[0] > 0 and size[1] > 0 and !m.window.states.suspended and !s.waiting();
        if (ready and (fresh or m.ui.needsFrameAt(now))) {
            // Somebody may have moved to another time zone.
            if (app.findHome()) app.rings_changed = true;
            for (0..m.ui.buildLimit()) |_| {
                m.ui.beginFrame(.{ .size = size, .scale = scale, .now = now });
                view.view(&m.ui, app);
                const out = m.ui.endFrame() catch |err| {
                    if (err == error.DuplicateId) std.log.err("two things have the id of \"{s}\"", .{m.ui.duplicate()});
                    return err;
                };
                m.window.surface.damageChange(&out.change, m.chrome.edges(&m.window));
                if (!m.ui.needs) break;
            }
            m.built = .{ size[0], size[1], scale.per120 };
        }
        if (app.move_asked) {
            app.move_asked = false;
            try m.window.move(m.seat.id, m.seat.lastSerial());
        }
        if (app.button_asked) |which| {
            app.button_asked = null;
            switch (which) {
                .minimize => try m.window.minimize(),
                .maximize => try m.window.setMaximized(!m.window.states.maximized),
                .close => {
                    m.closing = true;
                    return loop.stop();
                },
            }
        }
        if (app.try_asked) {
            app.try_asked = false;
            m.startRing("--try");
        }
        s.animate(m.ui.animating);
        if (m.window.wantsFrame()) if (try m.window.begin()) |frame| {
            var canvas = frame.canvas();
            const redraw = frame.redraw.items();
            draw.replay(&canvas, &m.ui.list, redraw, .{ .background = app.bg, .text = m.renderer.textRenderer() });
            m.chrome.finish(&m.window, frame.pixels, frame.width, frame.height, frame.scale, redraw);
            try m.window.present(&frame);
        };
        // After the picture: a press is seen before systemd hears of it.
        try m.plan(loop);
        loop.wakeAt(s.deadline());
        loop.wakeAt(m.seat.deadline());
        // Nobody sees a hidden window tick.
        if (!m.window.states.suspended) if (m.ui.deadline()) |t| if (t > now) loop.wakeAt(t);
    }
};

fn wallMs() i64 {
    return @intCast(sys.wallNs() / std.time.ns_per_ms);
}

const usage = "Usage: noon [--next | --timer WORD | --version]\nThe clock: the world's times, alarms, a timer and a stopwatch.\n--next: your cities, the next alarm and the timer, as text.\n--timer pause, go, more or stop: what the timer does now. \"more\" gives it another minute.\n";

pub fn main(init: std.process.Init.Minimal) !void {
    const gpa = std.heap.c_allocator;
    const env: sys.Environ = .of(init.environ);
    const folder = sys.appFolder(env, "XDG_DATA_HOME", ".local/share", "noon") catch null;
    // Where this program is, for systemd to start it. A newer one may lie there by now.
    var exe_buf: [4096]u8 = undefined;
    const len = sys.check(linux.readlink("/proc/self/exe", &exe_buf, exe_buf.len)) catch 0;
    const program = std.mem.cutSuffix(u8, exe_buf[0..len], " (deleted)") orelse exe_buf[0..len];
    var args = init.args.iterate();
    _ = args.skip();
    while (args.next()) |a| {
        if (std.mem.eql(u8, a, "--version")) return sys.writeAll(1, "noon " ++ build_options.version ++ "\n");
        if (std.mem.eql(u8, a, "--next")) {
            var buf: [8 << 10]u8 = undefined;
            var w: std.Io.Writer = .fixed(&buf);
            var home = zone_mod.Zone.at(gpa, zone_mod.home_path) catch zone_mod.Zone.utc;
            defer home.deinit(gpa);
            // More than fits: the panel shows only the first ones anyway.
            @import("soon.zig").write(gpa, folder, &home, @divFloor(wallMs(), 1000), &w) catch {};
            return sys.writeAll(1, w.buffered());
        }
        if (std.mem.eql(u8, a, "--timer")) {
            const soon = @import("soon.zig");
            const word = std.meta.stringToEnum(soon.Word, args.next() orelse "") orelse {
                try sys.writeAll(2, usage);
                std.process.exit(2);
            };
            var store: @import("state.zig").Store = .init(gpa, folder);
            defer store.deinit();
            if (!soon.timer(&store, word, wallMs())) return error.NotSaved;
            var home = zone_mod.Zone.at(gpa, zone_mod.home_path) catch zone_mod.Zone.utc;
            defer home.deinit(gpa);
            var schedule: Schedule = .init(gpa, env, program);
            defer schedule.deinit();
            schedule.update(&store.state, &home, wallMs());
            return schedule.finish(&store.state, &home, wallMs());
        }
        if (std.mem.eql(u8, a, "--ring")) return ring.main(gpa, env, folder, program, false);
        if (std.mem.eql(u8, a, "--try")) return ring.main(gpa, env, folder, program, true);
        try sys.writeAll(if (std.mem.eql(u8, a, "--help")) 1 else 2, usage);
        if (std.mem.eql(u8, a, "--help")) return;
        std.process.exit(2);
    }

    const desk: zui.dbus.look.Follow = .init(gpa, env);
    var fonts: text.Fonts = .{};
    const loaded = try fonts_mod.desktop(&fonts, env);
    var cache: text.GlyphCache = try .init(gpa, .{});
    defer cache.deinit();
    var app: app_mod.App = .init(gpa, folder);
    defer app.deinit();
    app.wall = wallMs();
    app.desk_twelve = @import("shared").when.twelveHours(gpa, env, @import("shared").when.hurry);
    _ = app.findHome();
    // Its files may be gone, or name an older place of this program.
    app.rings_changed = true;

    var display: surface.Display = undefined;
    try display.init(env);
    defer display.deinit();
    var seat: input.Seat = undefined;
    try seat.init(&display.conn, &display.globals, .{ .keymap = .on_focus });
    defer seat.deinit();
    var m: Main = .{
        .gpa = gpa,
        .env = env,
        .display = &display,
        .seat = &seat,
        .ui = .init(gpa, .{ .fonts = &fonts, .theme = &zui.ui.Theme.dark }),
        .renderer = .{ .fonts = &fonts, .cache = &cache },
        .app = &app,
        .schedule = .init(gpa, env, program),
        .clipboard = try .init(gpa, &display.conn, &display.globals, seat.id),
        .desk = desk,
        .late_fonts = loaded.late,
    };
    defer m.ui.deinit();
    defer m.schedule.deinit();
    defer m.clipboard.deinit();
    defer m.dropPaste();
    defer m.desk.deinit();
    // Asked for before the fonts were: by now it has come.
    m.desk.settle(zui.dbus.look.limit_ns);
    app.desk = m.desk.now;
    m.ui.setMotion(!app.desk.still);
    app.ours = m.desk.ours;
    try m.window.init(&display, .{
        .title = "Clock",
        .app_id = "noon",
        .size = view.start_size,
        .min_size = view.min_size,
        .decorations = .client,
        .surface = .{ .format = .argb8888 },
    });
    defer m.window.deinit();
    var loop: surface.Loop = .init(&display.conn);
    m.clipboard_slot = try loop.add(m.clipboard.fd, POLL.IN);
    if (m.desk.fd >= 0) m.desk_slot = try loop.add(m.desk.fd, POLL.IN);
    app.store.listen();
    if (app.store.notify >= 0) m.notify_slot = try loop.add(app.store.notify, POLL.IN);
    m.moment = .init();
    defer m.moment.deinit();
    if (m.moment.fd >= 0) m.moment_slot = try loop.add(m.moment.fd, POLL.IN);
    try @import("shared").ended.by("noon", env, loop.run(&m));
    // What was typed last still gets its name, and systemd its times.
    app.wall = wallMs();
    app.closeEdit();
    m.schedule.again = m.schedule.again or app.rings_changed or m.tell_at != null or !m.schedule.works;
    m.schedule.finish(app.state(), &app.home, app.wall);
    // It came due while that went on, and nobody else will ring it.
    app.wall = wallMs();
    if (app.anyDue() and m.rung == 0) m.startRing("--ring");
}

test {
    _ = @import("alarm.zig");
    _ = @import("state.zig");
    _ = @import("schedule.zig");
    _ = @import("soon.zig");
    _ = @import("moment.zig");
    _ = @import("sun.zig");
    _ = @import("cities.zig");
    _ = @import("sound.zig");
    _ = @import("clip.zig");
    _ = @import("level.zig");
    _ = @import("glow.zig");
    _ = @import("words.zig");
    _ = @import("symbols.zig");
    _ = app_mod;
    _ = ring;
    _ = view;
    _ = @import("scenes.zig");
    _ = @import("tests.zig");
}
