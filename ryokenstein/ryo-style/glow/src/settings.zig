//! Settings: what the panel, the windows and this PC do, and how they look. `ryo-settings [page]` opens it, or
//! brings the one that is open to that page; `ryo-settings walls` is the window with all wallpapers. settings/state.zig knows what there is, settings/view.zig draws it,
//! and this file is the window: its loop, its glass, and all it hears from outside.

const std = @import("std");
const zui = @import("zui");
const wire = @import("desk");
const clock = @import("clock.zig");
const net = @import("net.zig");
const state = @import("settings/state.zig");
const pages = @import("settings/pages.zig");
const apps_mod = @import("apps.zig");
const book = @import("settings/book.zig");
const view = @import("settings/view.zig");
const hands = @import("settings/hands.zig");
const fonts_mod = @import("settings/fonts.zig");
const all_fonts = @import("fonts.zig");
const Loaded = all_fonts.Loaded;
const pictures = @import("settings/pictures.zig");
const Screen = @import("settings/screens.zig").Screen;
const Talk = @import("settings/talk.zig").Talk;
const one_mod = @import("settings/one.zig");
const Icons = @import("icons.zig").Icons;
const Pulse = @import("pulse.zig").Pulse;
const Settings = state.Settings;

const text = zui.text;
const draw = zui.draw;
const surface = zui.surface;
const input = zui.input;
const runner = zui.runner;
const sys = zui.os.sys;
const p = zui.wl.protocol;
const Ui = zui.Ui;
const POLL = std.os.linux.POLL;
/// Our window's own corners; what it draws at its edge is its own too.
const own: surface.Chrome = .{ .outline = null, .radius = @import("look.zig").window, .exponent = @import("look.zig").exponent };
const ms = std.time.ns_per_ms;
const second = std.time.ns_per_s;

/// Less memory in every thread (see `zui.os.signal_stack_size`).
pub const std_options: std.Options = .{ .signal_stack_size = zui.os.signal_stack_size };

const app_id = "ryo-settings";
/// The most of a paste that is looked at.
const most_pasted = 1 << 16;
const button = struct {
    const left = 0x110;
    const right = 0x111;
    const back = 0x113;
    const forward = 0x114;
};

/// The glass behind the window, as it was asked for last.
const Glass = struct { on: bool = false, size: [2]u32 = .{ 0, 0 }, round: bool = false, light: bool = false };

const Main = struct {
    gpa: std.mem.Allocator,
    env: sys.Environ,
    display: *surface.Display,
    seat: *input.Seat,
    window: surface.Toplevel = undefined,
    ui: Ui,
    renderer: text.Renderer,
    s: *Settings,
    icons: ?*Icons,
    talk: Talk,
    one: one_mod.One,
    clipboard: input.Clipboard,
    pasted: ?input.clipboard.Reading = null,
    /// Listens to the sound server from when somebody looks at the page of it.
    pulse: ?*Pulse = null,
    late_fonts: text.desktop.Late,
    fonts: *text.Fonts,
    loaded: Loaded,
    cache: *text.GlyphCache,
    /// Where the kernel says that the connection changed, or -1.
    links: sys.fd_t = -1,
    frosts: u32 = 0,
    frost: u32 = 0,
    glass: Glass = .{},
    /// It was asked to be as large as the screen, for a wallpaper.
    whole: bool = false,
    /// Lets every key come here while a shortcut is chosen.
    all_keys: u32 = 0,
    all_keys_on: u32 = 0,
    chrome: surface.Chrome = own,
    edge: u32 = 0,
    shape: input.Shape = .default,
    built: [3]u32 = .{ 0, 0, 0 },
    seen: u64 = 0,
    /// Files of apps come one after the other while something is being installed.
    apps_at: ?u64 = null,
    slots: struct {
        store: ?usize = null,
        apps: ?usize = null,
        icons: ?usize = null,
        sound: ?usize = null,
        net: ?usize = null,
        bus: ?usize = null,
        talk: ?usize = null,
        adding: ?usize = null,
        making: ?usize = null,
        one: ?usize = null,
        clipboard: ?usize = null,
        paste: ?usize = null,
    } = .{},

    // ── what the desktop says ────────────────────────────────────────────────────────────────

    pub fn handle(m: *Main, msg: zui.wl.Message) !void {
        // The last turn may be long ago, and what is done now is timed from now.
        m.s.app.time = sys.monoNs();
        if (m.frosts != 0 and msg.id == m.frosts) {
            switch (try msg.decode(wire.ryo_frost_manager_v1)) {
                .can => |e| m.s.app.soft = e.on != 0,
            }
            return m.s.stir();
        }
        for (m.s.screens.items) |*o| if (o.id == msg.id) {
            if (o.hear(m.gpa, try msg.decode(p.wl_output))) m.s.stir();
            return;
        };
        if (msg.id == m.display.globals.registry) switch (try msg.decode(p.wl_registry)) {
            .global => |g| if (std.mem.eql(u8, g.interface, p.wl_output.name)) try m.plug(g.name, g.version),
            .global_remove => |g| m.unplug(g.name),
        };
        _ = try m.display.handle(msg);
        if (try m.window.handle(msg)) |event| switch (event) {
            .close => m.s.asks.close = true,
            .token => |t| m.openWalls(t),
            else => {},
        };
        if (try m.seat.handle(msg)) |event| try m.take(event);
        try m.clipboard.handle(msg);
    }

    /// The window with all wallpapers is this program once more. `token` lets it come to the front.
    fn openWalls(m: *Main, token: []const u8) void {
        var b: [std.os.linux.PATH_MAX]u8 = undefined;
        const n = sys.check(std.os.linux.readlink("/proc/self/exe", &b, b.len)) catch return;
        const path = sys.Path.from(b[0..n]) catch return;
        const pid = apps_mod.runWith(m.env, &.{ path.z(), "walls" }, "", token) orelse return m.s.say("The window couldn’t be opened.", .{});
        m.s.app.started(pid, app_id);
    }

    /// A display: all it can do is told to one that asks for itself.
    fn plug(m: *Main, global: u32, version: u32) !void {
        const c = &m.display.conn;
        const id = try p.wl_registry.bind(c, m.display.globals.registry, p.wl_output, @min(version, 4), global);
        try m.s.screens.append(m.gpa, .{ .id = id, .global = global });
    }
    fn unplug(m: *Main, global: u32) void {
        for (m.s.screens.items, 0..) |*o, i| if (o.global == global) {
            p.wl_output.release(&m.display.conn, o.id) catch {};
            o.deinit(m.gpa);
            _ = m.s.screens.orderedRemove(i);
            return m.s.stir();
        };
    }

    fn take(m: *Main, event: input.Event) !void {
        const s = m.s;
        const window = m.window.surface.id;
        switch (event) {
            .key => |*k| {
                if (k.surface == window) m.key(k);
                return;
            },
            .pointer => |*f| {
                if (f.left != 0) m.edge = 0;
                if (f.surface == window) m.edge = m.chrome.edgeAt(&m.window, f.x, f.y);
                if (f.moved) s.pointed = true;
                if (f.entered) m.shape = .hidden;
                // The edges resize before anything inside sees the press.
                if (m.edge != 0 and f.pressed(button.left)) return m.window.resize(m.seat.id, m.seat.lastSerial(), m.edge);
                if (f.target() == window) {
                    hands.wheel(s, f.x, f.y, f.scroll.steps120[1], f.scroll.dy);
                    if (f.pressed(button.back)) hands.travel(s, -1);
                    if (f.pressed(button.forward)) hands.travel(s, 1);
                    if (f.pressed(button.right) and f.y < view.head and s.dialog == null) try m.window.showMenu(m.seat.id, m.seat.lastSerial(), @intFromFloat(f.x), @intFromFloat(f.y));
                }
            },
            .focus => s.recount(),
            else => {},
        }
        var buf: [runner.max_events]zui.ui.Event = undefined;
        const at = runner.stamp(event, sys.monoNs());
        for (runner.translate(event, window, &buf)) |e| _ = m.ui.inputAt(e, at);
    }

    /// An arrow for an edge, a caret over words that can be typed.
    fn point(m: *Main) !void {
        const want: input.Shape = input.Shape.forEdge(m.edge) orelse if (m.s.over_words) .text else .default;
        if (want == m.shape) return;
        m.shape = want;
        _ = try m.seat.setCursor(want);
    }

    fn key(m: *Main, k: *const input.KeyEvent) void {
        switch (hands.key(m.s, k)) {
            .nothing => {},
            .paste => m.paste(),
            .copy, .cut => |what| {
                const f = hands.typed(m.s) orelse return;
                m.clipboard.copy(.{ .text = f.picked() }, m.seat.lastSerial()) catch return;
                if (what == .cut) hands.cut(m.s);
            },
        }
    }

    fn paste(m: *Main) void {
        m.dropPaste();
        switch (m.clipboard.paste(.text, most_pasted) catch .none) {
            .none => {},
            .now => |words| {
                defer m.gpa.free(words);
                hands.paste(m.s, words);
            },
            .reading => |r| m.pasted = r,
        }
    }
    fn dropPaste(m: *Main) void {
        if (m.pasted) |*r| r.deinit();
        m.pasted = null;
    }
    /// Takes what has come of it, and has the loop wait for the rest.
    fn pasting(m: *Main, loop: *surface.Loop, now: u64) !void {
        try listen(loop, &m.slots.paste, -1, 0);
        const r = if (m.pasted) |*r| r else return;
        if (r.step(now)) |whole| {
            if (!whole) {
                loop.wakeAt(r.until);
                return listen(loop, &m.slots.paste, r.fd, POLL.IN);
            }
            hands.paste(m.s, r.got.items);
        } else |_| {}
        m.dropPaste();
    }

    // ── one turn ─────────────────────────────────────────────────────────────────────────────

    fn came(loop: *surface.Loop, slot: ?usize) i16 {
        return loop.ready(slot orelse return 0);
    }
    /// From now on the loop waits for this one there, or for nothing (-1).
    fn listen(loop: *surface.Loop, slot: *?usize, fd: sys.fd_t, events: i16) !void {
        if (slot.*) |i| loop.remove(i);
        slot.* = if (fd >= 0) try loop.add(fd, events) else null;
    }

    pub fn update(m: *Main, loop: *surface.Loop) !void {
        const s = m.s;
        const now = sys.monoNs();
        s.tick(now);
        try m.heard(loop, now);
        while (m.seat.repeat(now)) |event| try m.take(event);
        try m.pasting(loop, now);
        s.step();
        s.job.wait(loop);
        s.families.job.wait(loop);
        s.app.reap();
        try m.asked(loop, now);
        if (s.asks.close) return loop.stop();

        const f = &m.window.surface;
        _ = f.check(now);
        const states = m.window.states;
        if (s.whole != states.fullscreen) {
            s.whole = states.fullscreen;
            if (!s.whole) s.leaving = null;
            s.stir();
        }
        if (states.activated and !s.active) s.pictures.ready = false;
        const square = !surface.Chrome.rounded(&m.window);
        if (s.maximized != states.maximized or s.square != square or s.active != states.activated) {
            if (s.square != square) m.ui.invalidate();
            s.maximized = states.maximized;
            s.square = square;
            s.active = states.activated;
            s.stir();
        }
        const scale = f.wanted();
        const size = m.window.size();
        // Another font was chosen, here or elsewhere.
        const want: Loaded = .of(&s.choices().text);
        if (!std.meta.eql(want, m.loaded) and !f.waiting()) {
            m.loaded = want;
            if (all_fonts.exchange(m.fonts, m.cache, m.env, &s.choices().text, fonts_mod.desktop)) |late| m.late_fonts = late;
            m.ui.invalidate();
            s.stir();
        }
        const fresh = size[0] != m.built[0] or size[1] != m.built[1] or scale.per120 != m.built[2];
        if (s.app.version != m.seen) m.ui.refresh();
        const ready = f.configured and size[0] > 0 and size[1] > 0 and !states.suspended and !f.waiting();
        const before = s.app.version;
        if (ready and (fresh or m.ui.needsFrameAt(now))) {
            if (m.build(size, scale, now)) |_| {
                m.built = .{ size[0], size[1], scale.per120 };
                try m.pour(size);
            } else |e| {
                if (e != error.OutOfMemory) return e;
                // The last picture stays, and it tries again.
                m.ui.refresh();
                loop.wakeAt(now + second / 2);
            }
        }
        try m.point();
        f.animate(m.ui.animating);
        if (m.window.wantsFrame()) if (try begin(&m.window, loop, now)) |frame| {
            var canvas = frame.canvas();
            const redraw = frame.redraw.items();
            draw.replay(&canvas, &m.ui.list, redraw, .{ .background = .transparent, .text = m.renderer.textRenderer() });
            m.chrome.finish(&m.window, frame.pixels, frame.width, frame.height, frame.scale, redraw);
            try m.window.present(&frame);
        };
        // What was done in a view counts at once, not with the next event: it is seen already when the view
        // was made in several rounds, but `step` hasn't had its turn.
        if (s.app.version != before) loop.wakeAt(now);
        if (s.app.version != m.seen and !states.suspended and !f.waiting()) loop.wakeAt(now);
        if (s.asks.any()) loop.wakeAt(now);
        loop.wakeAt(f.deadline());
        loop.wakeAt(m.seat.deadline());
        loop.wakeAt(s.deadline());
        if (!states.suspended) if (m.ui.deadline()) |t| if (t > now) loop.wakeAt(t);
    }

    /// News from everything but the desktop.
    fn heard(m: *Main, loop: *surface.Loop, now: u64) !void {
        const s = m.s;
        const app = &s.app;
        if (came(loop, m.slots.one) != 0) if (m.one.hear()) |w| {
            if (std.meta.stringToEnum(pages.Page, w.page.slice())) |page| if (s.dialog == null and pages.there(s, page)) {
                s.viewer = null;
                s.go(page);
            };
            if (w.token.len > 0) try m.window.activate(w.token.slice());
        };
        if (came(loop, m.slots.store) != 0 and app.store.again()) {
            // The other window may have added one.
            s.pictures.ready = false;
            s.dress();
        }
        if (came(loop, m.slots.apps) != 0 and app.apps.stirred()) m.apps_at = now + 300 * ms;
        if (m.apps_at) |at| if (now >= at) {
            m.apps_at = null;
            app.apps.load();
            s.defaults.stale();
            s.starts.ready = false;
            s.stir();
        } else loop.wakeAt(at);
        if (came(loop, m.slots.icons) != 0 and m.icons.?.take()) s.stir();
        if (came(loop, m.slots.clipboard) != 0) m.clipboard.step(now);
        if (m.late_fonts.count > 0) _ = m.late_fonts.reap();

        if (m.pulse == null and (s.page == .sound or s.field.text().len > 0)) if (Pulse.start(m.gpa) catch null) |q| {
            m.pulse = q;
            app.sound.line = &q.line;
            m.slots.sound = try loop.add(q.line.done.fd, POLL.IN);
        };
        if (came(loop, m.slots.sound) != 0 and app.sound.take()) s.stir();

        const open = s.online();
        const i = &app.internet;
        if (came(loop, m.slots.net) != 0) {
            net.drain(m.links);
            if (i.changed(open)) {
                if (open) s.next_net = .look;
                s.stir();
            }
        }
        i.step(app, now, open and !m.window.states.suspended);
        i.job.wait(loop);
        if (!m.window.states.suspended) loop.wakeAt(i.deadline(now, open));

        if (s.bus.step(came(loop, m.slots.bus), now)) s.stir();
        if (s.bus.trouble) |words| {
            s.bus.trouble = null;
            s.say("{s}", .{words});
        }
        try listen(loop, &m.slots.bus, if (s.bus.conn) |*c| c.fd else -1, if (s.bus.conn) |*c| c.pollEvents() else 0);
        loop.wakeAt(s.bus.deadline());

        if (came(loop, m.slots.adding) != 0) if (s.pictures.news()) |got| s.added(&got);

        // By day and by night it looks different then.
        if (s.choices().mode == .auto) {
            const wall: u64 = @intCast(@max(0, sys.wallNs()));
            const was = app.now.hour;
            app.now = clock.local(@intCast(wall / second));
            if (app.now.hour != was) s.dress();
            loop.wakeAt(now + (60 * @as(u64, 60 - app.now.minute)) * second);
        }
    }

    /// What the pages want of the window, and of the session's bus.
    fn asked(m: *Main, loop: *surface.Loop, now: u64) !void {
        const s = m.s;
        const a = s.asks;
        s.asks = .{ .close = a.close };
        if (a.minimize) try m.window.minimize();
        if (a.maximize) try m.window.setMaximized(!m.window.states.maximized);
        if (a.move) try m.window.move(m.seat.id, m.seat.lastSerial());
        if (a.walls) {
            if (m.display.activation == 0) m.openWalls("") else try m.window.requestToken(.{ .serial = m.seat.lastSerial(), .seat = m.seat.id }, app_id);
        }
        if (m.whole != (s.viewer != null)) {
            m.whole = s.viewer != null;
            try m.window.setFullscreen(m.whole);
        }
        if (s.screens.items.len > 0) if (s.screens.items[0].now) |mode| {
            s.dots = .{ @intCast(mode.width), @intCast(mode.height) };
        };
        if (a.again) {
            // The window program shows how a window opens: with this one.
            const size = m.window.size();
            m.hide();
            try m.show(if (m.window.states.maximized) m.room() else size);
        }
        if (a.note and !m.talk.send(m.env, now)) s.say("Nothing here shows notifications.", .{});
        if (a.choose) m.talk.choose(m.env);
        const revents = came(loop, m.slots.talk);
        while (m.talk.step(m.env, if (m.talk.conn != null) revents else 0, now)) |n| switch (n) {
            .sent => |good| if (!good) s.say("Nothing here shows notifications.", .{}) else if (s.choices().notify.quiet or pages.has(s.choices().notify.muted, app_id)) s.say("Banner muted. Check Notifications on the panel.", .{}),
            .chosen => if (m.talk.picked.items.len > 0) {
                const n_ = m.talk.picked.items.len;
                s.pictures.add(m.talk.picked.items);
                m.talk.picked.clearAndFree(m.gpa);
                // Until they are there.
                if (n_ == 1) s.sayFor(600, "Adding the image…", .{}) else s.sayFor(600, "Adding {d} images…", .{n_});
            },
            .unable => s.say("No window to choose an image could be opened.", .{}),
        };
        try listen(loop, &m.slots.talk, if (m.talk.conn) |*c| c.fd else -1, if (m.talk.conn) |*c| c.pollEvents() else 0);
        try listen(loop, &m.slots.adding, s.pictures.fd(), POLL.IN);
        try listen(loop, &m.slots.making, s.pictures.makingFd(), POLL.IN);
        m.talk.job.wait(loop);
        loop.wakeAt(m.talk.deadline());

        const all = if (s.dialog) |*d| d.what == .keys else false;
        if (all and m.all_keys != 0 and m.all_keys_on == 0) {
            m.all_keys_on = try wire.zwp_keyboard_shortcuts_inhibit_manager_v1.inhibit_shortcuts(&m.display.conn, m.all_keys, m.window.surface.id, m.seat.id);
        } else if (!all) try m.letKeys();
    }
    fn letKeys(m: *Main) !void {
        if (m.all_keys_on == 0) return;
        try wire.zwp_keyboard_shortcuts_inhibitor_v1.destroy(&m.display.conn, m.all_keys_on);
        m.all_keys_on = 0;
    }

    // ── the window ───────────────────────────────────────────────────────────────────────────

    /// How large it opens: as designed, or as the smallest display has room for beside the panel.
    fn room(m: *Main) [2]u32 {
        if (m.s.window == .walls) {
            // Room for many pictures, but the desktop is still seen round it.
            var size = book.largest;
            for (m.display.outputs()) |*o| {
                if (o.width > 0) size[0] = @min(size[0], @as(u32, @intCast(o.width)) * 92 / 100);
                if (o.height > 0) size[1] = @min(size[1], @as(u32, @intCast(o.height)) * 86 / 100);
            }
            return .{ @max(size[0], book.min_size[0]), @max(size[1], book.min_size[1]) };
        }
        var size = view.start_size;
        for (m.display.outputs()) |*o| {
            if (o.width > 0) size[0] = @min(size[0], @as(u32, @intCast(o.width)) -| 40);
            if (o.height > 0) size[1] = @min(size[1], @as(u32, @intCast(o.height)) -| 100);
        }
        return .{ @max(size[0], view.min_size[0]), @max(size[1], view.min_size[1]) };
    }
    fn show(m: *Main, size: [2]u32) !void {
        const walls = m.s.window == .walls;
        try m.window.init(m.display, .{
            .title = if (walls) "Wallpapers" else "Settings",
            .app_id = app_id,
            .size = size,
            .min_size = if (walls) book.min_size else view.min_size,
            // It gets higher, never wider.
            .max_size = if (walls) .{ 0, 0 } else .{ view.start_size[0], 0 },
            .decorations = .client,
            .surface = .{ .format = .argb8888 },
        });
        if (m.frosts != 0) m.frost = try wire.ryo_frost_manager_v1.get_frost(&m.display.conn, m.frosts, m.window.surface.id);
        m.glass = .{};
        m.chrome = own;
        m.built = .{ 0, 0, 0 };
        m.edge = 0;
        m.ui.invalidate();
    }
    fn hide(m: *Main) void {
        m.letKeys() catch {};
        if (m.frost != 0) wire.ryo_frost_v1.destroy(&m.display.conn, m.frost) catch {};
        m.frost = 0;
        m.window.deinit();
    }

    /// The glass, as the settings are now. It counts with the next picture.
    fn pour(m: *Main, size: [2]u32) !void {
        const app = &m.s.app;
        // The window with the pictures is solid: their colours are to be seen as they are.
        const glass = app.glass() and m.s.window == .settings;
        try m.chrome.markOpaque(&m.window, !glass);
        if (m.frost == 0) return;
        const want: Glass = .{ .on = glass, .size = size, .round = !m.s.square, .light = app.pal.light };
        if (std.meta.eql(want, m.glass)) return;
        m.glass = want;
        const F = wire.ryo_frost_v1;
        const c = &m.display.conn;
        m.window.surface.damageAll();
        if (!want.on) return F.set_shape(c, m.frost, 0, 0, 0, 0, .fromFloat(0), .fromFloat(2));
        const film = m.s.tint.film;
        try F.set_shape(c, m.frost, 0, 0, @intCast(size[0]), @intCast(size[1]), .fromFloat(if (want.round) m.chrome.radius else 0), .fromFloat(m.chrome.exponent));
        // What lies behind other windows too: it is the desktop that shines through.
        try F.set_glass(c, m.frost, .fromFloat(film.blur), .fromFloat(film.saturation), .fromFloat(film.brightness), 1);
        try F.set_bounds(c, m.frost, .fromFloat(film.least), .fromFloat(film.most));
    }

    fn build(m: *Main, size: [2]u32, scale: draw.Scale, now: u64) !void {
        m.ui.setMotion(m.s.choices().motion > 0);
        for (0..m.ui.buildLimit()) |_| {
            m.seen = m.s.app.version;
            m.ui.beginFrame(.{ .size = size, .scale = scale, .now = now });
            view.build(&m.ui, m.s);
            const out = m.ui.endFrame() catch |err| {
                if (err == error.DuplicateId) std.log.err("two things have the id of \"{s}\"", .{m.ui.duplicate()});
                return err;
            };
            m.window.surface.damageChange(&out.change, m.chrome.edges(&m.window));
            if (!m.ui.needs) break;
        }
    }

    /// What the next picture is drawn into. A new size needs a file of its own from Linux, which may
    /// have none to spare: the last picture stays, and it tries again.
    fn begin(window: *surface.Toplevel, loop: *surface.Loop, now: u64) !?surface.Frame {
        return window.begin() catch |e| switch (e) {
            error.Failed, error.WouldBlock, error.Interrupted => {
                loop.wakeAt(now + second / 2);
                return null;
            },
            else => return e,
        };
    }
};

pub fn main(init: std.process.Init.Minimal) !void {
    const gpa = std.heap.c_allocator;
    const env: sys.Environ = .of(init.environ);
    var words = init.args.iterate();
    _ = words.skip();
    var walls = false;
    const page: ?pages.Page = if (words.next()) |w| if (std.mem.eql(u8, w, "walls")) blk: {
        walls = true;
        break :blk null;
    } else std.meta.stringToEnum(pages.Page, w) orelse {
        try sys.writeAll(2, "usage: ryo-settings [page]\npages: walls");
        for (std.enums.values(pages.Page)) |q| {
            try sys.writeAll(2, " ");
            try sys.writeAll(2, @tagName(q));
        }
        try sys.writeAll(2, "\n");
        std.process.exit(2);
    } else null;

    var one = switch (one_mod.One.start(env, if (walls) "-walls" else "", &.{ .page = .of(if (page) |q| @tagName(q) else ""), .token = .of(env.get("XDG_ACTIVATION_TOKEN") orelse "") })) {
        .told => return,
        .first => |o| o,
    };
    defer one.deinit();

    var display: surface.Display = undefined;
    try display.init(env);
    defer display.deinit();
    var seat: input.Seat = undefined;
    try seat.init(&display.conn, &display.globals, .{ .keymap = .on_focus });
    defer seat.deinit();

    var fonts: text.Fonts = .{};
    var cache: text.GlyphCache = try .init(gpa, .{});
    defer cache.deinit();
    const s = try gpa.create(Settings);
    defer gpa.destroy(s);
    try s.init(gpa, env);
    defer s.deinit();
    s.app.live = true;
    const loaded = try fonts_mod.desktop(&fonts, env, &s.choices().text);
    fonts.emoji = text.desktop.emoji(env);
    if (walls) {
        s.window = .walls;
        s.columns = 1;
        s.pictures.sweep();
        // What is chosen is in sight.
        s.reveal = true;
        s.focus = .{ .what = .wall, .n = @import("kit.zig").hash(s.choices().wall.name) };
    }
    s.app.time = sys.monoNs();
    var icons: ?Icons = Icons.init(gpa, env) catch null;
    defer if (icons) |*i| i.deinit();
    if (icons) |*i| s.app.icons = i;
    s.bus.start(env);
    _ = s.app.internet.net.look();

    var m: Main = .{
        .gpa = gpa,
        .env = env,
        .display = &display,
        .seat = &seat,
        .ui = .init(gpa, .{ .fonts = &fonts, .theme = &zui.ui.Theme.dark }),
        .renderer = .{ .fonts = &fonts, .cache = &cache },
        .s = s,
        .icons = if (icons) |*i| i else null,
        .talk = .init(gpa),
        .one = one,
        .clipboard = try .init(gpa, &display.conn, &display.globals, seat.id),
        .late_fonts = loaded.late,
        .fonts = &fonts,
        .loaded = .of(&s.choices().text),
        .cache = &cache,
        .frosts = try display.bindRange(wire.ryo_frost_manager_v1, 2, 2) orelse 0,
        .all_keys = try display.bindRange(wire.zwp_keyboard_shortcuts_inhibit_manager_v1, 1, 1) orelse 0,
    };
    defer m.ui.deinit();
    defer m.clipboard.deinit();
    defer m.dropPaste();
    defer m.talk.deinit();
    defer if (m.links >= 0) sys.close(m.links);
    // Its thread is done before what it tells of goes.
    defer if (m.pulse) |q| {
        s.app.sound.line = null;
        q.stop();
    };
    for (display.globals.list[0..display.globals.count]) |*g| if (std.mem.eql(u8, g.interface(), p.wl_output.name)) try m.plug(g.name, g.version);
    if (page) |q| {
        s.page = q;
        s.trail[0] = q;
    }
    s.go(s.page);
    try m.show(m.room());
    defer m.hide();

    var loop: surface.Loop = .init(&display.conn);
    m.slots.clipboard = try loop.add(m.clipboard.fd, POLL.IN);
    if (net.watch()) |fd| {
        m.links = fd;
        m.slots.net = try loop.add(fd, POLL.IN);
    } else |_| {}
    if (one.fd >= 0) m.slots.one = try loop.add(one.fd, POLL.IN);
    if (s.app.store.fd >= 0) m.slots.store = try loop.add(s.app.store.fd, POLL.IN);
    if (s.app.apps.fd >= 0) m.slots.apps = try loop.add(s.app.apps.fd, POLL.IN);
    if (icons) |*i| m.slots.icons = try loop.add(i.fd(), POLL.IN);
    try loop.run(&m);
    // A display that is only tried out doesn't stay.
    if (s.choices().trial != null) s.answer(false);
}

test {
    _ = state;
    _ = pages;
    _ = view;
    _ = hands;
    _ = pictures;
    _ = one_mod;
    _ = @import("settings/search.zig");
    _ = @import("settings/fonts.zig");
    _ = @import("settings/families.zig");
    _ = @import("settings/pal.zig");
    _ = @import("settings/files.zig");
    _ = @import("settings/pc.zig");
    _ = @import("settings/bus.zig");
    _ = @import("settings/talk.zig");
    _ = @import("settings/screens.zig");
    _ = @import("settings/walls.zig");
    _ = @import("settings/scenes.zig");
    _ = @import("settings/tests.zig");
}
