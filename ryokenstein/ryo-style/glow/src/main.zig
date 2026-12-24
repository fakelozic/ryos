//! The panel of RyOS, first design: the bar, the launcher and all else that opens from it. The window
//! program (ryo-cage --panel) starts it, and tells it of windows and keys.

const std = @import("std");
const zui = @import("zui");
const look = @import("look.zig");
const clock = @import("clock.zig");
const wire = @import("desk");
const desk = @import("desk.zig");
const hands = @import("hands.zig");
const view_mod = @import("view.zig");
const app_mod = @import("app.zig");
const fonts_mod = @import("fonts.zig");
const outside = @import("outside.zig");
const sheet_mod = @import("sheet.zig");
const Icons = @import("pictures").icons.Icons;
const gpu = @import("gpu.zig");
const Stats = @import("stats.zig").Stats;
const Admin = @import("admin.zig").Admin;
const Agent = @import("polkit.zig").Agent;
const Scopes = @import("scopes.zig").Scopes;
const net = @import("net.zig");
const sound = @import("sound");
const tray = @import("tray");
const Bus = @import("notify_bus.zig").Bus;
const Tickets = @import("notify_ticket.zig").Tickets;
const notify_file = @import("notify_file.zig");
const clip_file = @import("clip_file.zig");
const ClipLine = @import("clip_line.zig").Line;

const App = app_mod.App;
const Sheet = sheet_mod.Sheet;
const Kind = sheet_mod.Kind;
const surface = zui.surface;
const input = zui.input;
const runner = zui.runner;
const text = zui.text;
const sys = zui.os.sys;
const POLL = std.os.linux.POLL;

/// Less memory in every thread (see `zui.os.signal_stack_size`).
pub const std_options: std.Options = .{ .signal_stack_size = zui.os.signal_stack_size };

/// The most of a paste that is looked at.
const most_pasted = 1 << 16;
const second = std.time.ns_per_s;

const Main = struct {
    gpa: std.mem.Allocator,
    display: *surface.Display,
    seat: *input.Seat,
    app: *App,
    renderer: text.Renderer,
    frosts: u32,
    sheets: std.enums.EnumArray(Kind, ?*Sheet) = .initFill(null),
    clipboard: input.Clipboard,
    pasted: ?input.clipboard.Reading = null,
    paste_slot: ?usize = null,
    stats: *Stats,
    admin: *Admin,
    agent: *Agent,
    /// What GTK was told last.
    dressed: ?bool = null,
    scopes: *Scopes,
    messages: *Bus,
    tickets: *Tickets,
    slots: struct { store: ?usize = null, apps: ?usize = null, icons: ?usize = null, clipboard: usize = 0, stats: usize = 0, admin: ?usize = null, agent: [2]?usize = .{ null, null }, bus: ?usize = null, net: ?usize = null, ping: ?usize = null, messages: ?usize = null, helpers: ?usize = null, end: ?usize = null } = .{},
    /// The threads for pictures and for the clipboard, and the parts, in one place: the loop has only so many.
    /// -1: none.
    helpers: sys.fd_t = -1,
    pictures: bool = false,
    /// Where the kernel says that the connection changed, or -1.
    links: sys.fd_t = -1,
    /// A key for the volume that is held: which way, and when it counts again.
    held: ?struct { by: i32, at: u64 } = null,
    late_fonts: text.desktop.Late,
    fonts: *text.Fonts,
    loaded: fonts_mod.Loaded,
    cache: *text.GlyphCache,
    /// The next whole second.
    tick: u64 = 0,
    /// Files of apps come one after the other while something is being installed.
    apps_at: ?u64 = null,
    minute: u8 = 99,
    moved: clock.Moved = .{},
    cursor: input.cursor.Shape = .default,

    pub fn handle(m: *Main, msg: zui.wl.Message) !void {
        const app = m.app;
        // The last turn may be long ago, and what a key shows is timed from now.
        app.time = sys.monoNs();
        if (try app.desk.handle(msg)) |news| {
            switch (news) {
                .changed => {
                    app.notes.looked(app);
                    app.stir();
                },
                .elsewhere => app.close(),
                .emptied => app.clip.emptied = true,
                .woke => {
                    _ = app.internet.net.look();
                    m.minute = 99;
                    m.ticked(app.time);
                },
                .capture => |c| app.shots.told(app, c),
                .captured => |c| app.shots.take(app, c),
                .key => |k| if (!k.down) {
                    m.held = null;
                } else switch (k.press) {
                    .louder, .quieter => {
                        const by: i32 = if (k.press == .louder) 5 else -5;
                        app.louder(by);
                        m.held = .{ .by = by, .at = sys.monoNs() + 250 * std.time.ns_per_ms };
                    },
                    .mute => app.mute(),
                    .mute_mic => app.muteMic(true),
                    .news => app.toggle(.bell, app.bar.bell),
                    .launcher => app.toggle(.launcher, app.bar.start),
                    .settings => app.settings(null),
                    .clipboard => app.toggle(.clipboard, app.bar.clip),
                    .search => {
                        app.close();
                        app.run(&.{"scout"});
                    },
                    else => {},
                },
            }
            return;
        }
        if (m.frosts != 0 and msg.id == m.frosts) {
            switch (try msg.decode(wire.ryo_frost_manager_v1)) {
                .can => |e| app.soft = e.on != 0,
            }
            return app.stir();
        }
        _ = try m.display.handle(msg);
        for (std.enums.values(Kind)) |k| if (m.sheets.get(k)) |s| {
            _ = try s.layer.handle(msg);
        };
        try m.tickets.handle(msg);
        if (try app.clip.line.handle(msg)) |e| return app.clip.heard(app, e);
        if (try m.seat.handle(msg)) |event| try m.take(event);
        try m.clipboard.handle(msg);
    }

    fn take(m: *Main, event: input.Event) !void {
        const app = m.app;
        const at = runner.stamp(event, sys.monoNs());
        if (event == .key) return m.key(&event.key);
        if (event == .pointer) {
            const f = &event.pointer;
            hands.point(app, m.kindOf(f.surface), f.x, f.y);
            for (f.buttons()) |b| if (b.pressed) if (m.kindOf(f.surface)) |k| {
                if (b.code == right_button) hands.secondary(app, k, b.x, b.y);
                if (b.code == middle_button) hands.middle(app, k, b.x, b.y);
                if (b.code == left_button and hands.primary(app, k)) return;
            };
            if (f.scroll.dy != 0 or f.scroll.steps120[1] != 0) if (m.kindOf(f.surface)) |k| hands.wheel(app, k, f.x, f.scroll.steps120[1], f.scroll.dy);
        }
        for (std.enums.values(Kind)) |k| if (m.sheets.get(k)) |s| {
            var buf: [runner.max_events]zui.ui.Event = undefined;
            for (runner.translate(event, s.id(), &buf)) |e| _ = s.ui.inputAt(e, at);
        };
        if (event == .pointer) {
            const want: input.cursor.Shape = if (app.held != null) .grabbing else .default;
            if (event.pointer.entered or want != m.cursor) {
                m.cursor = want;
                _ = try m.seat.setCursor(want);
            }
        }
    }

    const left_button = 0x110;
    const right_button = 0x111;
    const middle_button = 0x112;

    fn kindOf(m: *Main, id: u32) ?Kind {
        for (std.enums.values(Kind)) |k| if (m.sheets.get(k)) |s| if (s.id() == id) return k;
        return null;
    }

    fn key(m: *Main, k: *const input.KeyEvent) void {
        switch (hands.key(m.app, k)) {
            .nothing => {},
            .paste => m.paste(),
            .copy, .cut => |what| {
                const f = m.app.field() orelse return;
                m.clipboard.copy(.{ .text = f.picked() }, m.seat.lastSerial()) catch return;
                if (what == .copy) return;
                f.put(m.gpa, "");
                m.app.typed();
            },
        }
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
        if (m.app.ask) |a| {
            a.add(std.mem.trim(u8, s, "\r\n"));
            return m.app.stir();
        }
        const f = m.app.field() orelse return;
        f.paste(m.gpa, s);
        m.app.typed();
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

    fn came(loop: *surface.Loop, slot: ?usize) bool {
        return loop.ready(slot orelse return false) != 0;
    }

    pub fn update(m: *Main, loop: *surface.Loop) !void {
        const app = m.app;
        const now = sys.monoNs();
        app.time = now;
        // Nothing is being drawn here, so what was in the last pictures can go.
        app.notes.bury();
        app.tray.bury();
        app.clip.bury();
        if (app.pictures.went) {
            app.pictures.went = false;
            app.stir();
        }
        if (m.held) |*h| {
            if (now >= h.at) {
                app.louder(h.by);
                h.at = now + 60 * std.time.ns_per_ms;
            }
            loop.wakeAt(h.at);
        }
        if (app.quick.until > now) loop.wakeAt(app.quick.until);
        if (app.dock.step(app)) |at| loop.wakeAt(at);
        // The session ends: what isn't on the disk yet is written on the way out.
        if (came(loop, m.slots.end)) return loop.stop();
        if (app.sound.line) |l| {
            if (app.sound.take(now)) app.stir();
            loop.wakeAt(l.deadline());
        }
        app.tray.take(app);
        loop.wakeAt(app.tray.deadline());
        m.connected(loop, now);
        if (came(loop, m.slots.store) and app.store.again()) m.chosen();
        if (came(loop, m.slots.apps) and app.apps.stirred()) m.apps_at = now + 300 * std.time.ns_per_ms;
        if (m.apps_at) |at| if (now >= at) {
            m.apps_at = null;
            app.apps.load();
            app.launcher.search(app);
        } else loop.wakeAt(at);
        if (came(loop, m.slots.icons) and app.icons.?.take()) app.stir();
        if (came(loop, m.slots.helpers)) {
            if (m.moved.take()) {
                m.minute = 99;
                m.tick = now;
                app.stir();
            }
            if (app.pictures.take()) app.stir();
            if (app.clip.take(app)) app.stir();
            app.shots.step(app);
        }
        if (app.clip.step(app)) |at| loop.wakeAt(at);
        if (app.asking()) |at| loop.wakeAt(at);
        app.end.job.wait(loop);
        m.messages.step(app, loop, &m.slots.messages);
        if (app.notes.step(app)) |at| loop.wakeAt(at);
        notify_file.step(app, m.messages.before.slice(), false);
        if (came(loop, m.slots.stats)) {
            app.memory.more = m.stats.take();
            app.stir();
        }
        if (came(loop, m.slots.clipboard)) m.clipboard.step(now);
        try m.admin.step(app, loop, &m.slots.admin);
        m.agent.step(app, loop, &m.slots.agent);
        m.dressOthers();
        m.scopes.step(app, loop, &m.slots.bus);
        if (m.late_fonts.count > 0) _ = m.late_fonts.reap();
        while (m.seat.repeat(now)) |event| try m.take(event);
        try m.pasting(loop, now);
        if (now >= m.tick) m.ticked(now);
        loop.wakeAt(m.tick);
        app.reap();
        if (app.running.next(now)) |at| loop.wakeAt(at);

        m.stats.want(app.open == .memory);
        app.sound.listen(app.open == .sound);
        const before = app.version;
        _ = try m.arrange();
        for (std.enums.values(Kind)) |k| if (m.sheets.get(k)) |s| try s.step(app, &m.display.conn, &m.renderer, loop, now);
        if (app.copy) |*c| {
            m.clipboard.copy(.{ .text = c.slice() }, m.seat.lastSerial()) catch {};
            app.copy = null;
        }
        // What a view did may open or close something: at once, not with the next event.
        if (try m.arrange()) for (std.enums.values(Kind)) |k| if (m.sheets.get(k)) |s| try s.step(app, &m.display.conn, &m.renderer, loop, now);
        for (std.enums.values(Kind)) |k| if (m.sheets.get(k)) |s| if (s.version != app.version and !s.layer.surface.waiting()) loop.wakeAt(now);
        // A view may have begun something that is to be waited for from now on.
        if (app.version != before) loop.wakeAt(now);
        // What was pressed goes out now.
        if (m.messages.due()) |at| loop.wakeAt(at);
        loop.wakeAt(app.tray.due(app));
        if (m.messages.works) m.messages.conn.flush() catch {};
        for (std.enums.values(Kind)) |k| if (view_mod.deckOf(k)) |i| if (m.sheets.get(k)) |s| try s.keys(app.notes.typing == i);
        // Its thread begins with the first picture.
        if (!m.pictures and app.pictures.fd() >= 0) {
            m.pictures = true;
            try m.hear(app.pictures.fd());
        }
        loop.wakeAt(m.seat.deadline());
    }

    /// Waits for one more helper too.
    fn hear(m: *Main, fd: sys.fd_t) !void {
        var event: std.os.linux.epoll_event = .{ .events = std.os.linux.EPOLL.IN, .data = .{ .fd = fd } };
        _ = try sys.check(std.os.linux.epoll_ctl(m.helpers, std.os.linux.EPOLL.CTL_ADD, fd, &event));
    }

    /// The internet: news of it, and what is asked while its window is open.
    fn connected(m: *Main, loop: *surface.Loop, now: u64) void {
        const app = m.app;
        const i = &app.internet;
        const open = app.open == .internet;
        if (came(loop, m.slots.net)) {
            net.drain(m.links);
            if (i.changed(open)) app.stir();
        }
        if (came(loop, m.slots.ping)) i.ping.hear(now);
        i.step(app, now, open);
        i.job.wait(loop);
        i.trial_job.wait(loop);
        if (m.slots.ping) |s| loop.remove(s);
        m.slots.ping = if (i.ping.fd >= 0) loop.add(i.ping.fd, POLL.IN) catch null else null;
        if (i.deadline(now, open)) |at| loop.wakeAt(at);
    }

    /// The settings are others now.
    fn chosen(m: *Main) void {
        const app = m.app;
        app.dress();
        app.clip.chosen(app);
        if (app.desk.count != app.choices().spaces.count) app.desk.setCount(app.choices().spaces.count);
        const t = &app.choices().text;
        const want: fonts_mod.Loaded = .of(t);
        if (!std.meta.eql(want, m.loaded)) {
            m.loaded = want;
            if (fonts_mod.exchange(m.fonts, m.cache, app.env, t, fonts_mod.desktop)) |late| m.late_fonts = late;
            for (std.enums.values(Kind)) |k| if (m.sheets.get(k)) |s| s.ui.invalidate();
        }
        m.tellOthers();
    }
    /// Programs that aren't ours.
    fn tellOthers(m: *Main) void {
        if (outside.tell(m.app.env, &m.app.choices().text)) |pid| m.app.started(pid, "gsettings");
    }

    /// Light or dark, which may come with the hour.
    fn dressOthers(m: *Main) void {
        const light = m.app.pal.light;
        if (m.dressed == light) return;
        m.dressed = light;
        if (outside.dress(m.app.env, light)) |pid| m.app.started(pid, "gsettings");
    }

    /// A second went by, or a minute if nobody could see the seconds.
    fn ticked(m: *Main, now: u64) void {
        const app = m.app;
        const wall = sys.wallNs();
        const c = app.choices().panel;
        const step: u64 = if (c.seconds or c.memory != .off or app.open == .memory or app.open == .internet) second else 60 * second;
        const w: u64 = @intCast(@max(0, wall));
        m.tick = now + step - w % step;
        app.now = clock.local(@intCast(w / second));
        app.wall = @intCast(w / second);
        if (app.now.minute != m.minute) {
            m.minute = app.now.minute;
            clock.settle();
            app.now = clock.local(@intCast(w / second));
            if (app.choices().mode == .auto) app.dress();
        }
        if (c.memory != .off or app.open == .memory) {
            var buf: [4096]u8 = undefined;
            if (sys.open("/proc/meminfo", .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0)) |fd| {
                defer sys.close(fd);
                app.memory.second(buf[0 .. sys.read(fd, &buf) catch 0]);
            } else |_| {}
        }
        if (!app.internet.testing()) {
            app.internet.net.count(now);
            app.internet.ping.ask(now);
        }
        app.stir();
    }

    // ── the surfaces ─────────────────────────────────────────────────────────────────────────

    /// The surfaces that should be there. True: some came or went.
    fn arrange(m: *Main) !bool {
        const app = m.app;
        for (m.display.outputs()) |*o| if (o.width > 0) {
            const size: [2]f32 = .{ @floatFromInt(o.width), @floatFromInt(o.height) };
            if (!std.meta.eql(size, app.screen)) {
                app.screen = size;
                app.close();
            }
            break;
        };
        if (m.sheets.get(.bar)) |s| {
            const scale = s.layer.surface.wanted().factor();
            if (scale != app.scale) {
                app.scale = scale;
                app.stir();
            }
        }
        var any = false;
        for (std.enums.values(Kind)) |k| {
            const w = view_mod.wanted(app, m.renderer.fonts, k);
            const have = m.sheets.get(k);
            if (have) |s| if (w == null or w.?.what != s.what or s.layer.closed) {
                s.deinit(m.display);
                m.gpa.destroy(s);
                m.sheets.set(k, null);
                any = true;
            };
            const q = w orelse continue;
            if (m.sheets.get(k)) |s| {
                if (k == .dock) try s.settle(app, q.place) else if (k != .bar) try s.moveTo(q.place, app.screen);
                continue;
            }
            const s = try m.gpa.create(Sheet);
            errdefer m.gpa.destroy(s);
            try s.init(m.gpa, m.display, m.renderer.fonts, m.frosts, k, q.what, q.place, app, app.desk.covered(), app.screen);
            m.sheets.set(k, s);
            any = true;
        }
        return any;
    }

    fn deinit(m: *Main) void {
        for (std.enums.values(Kind)) |k| if (m.sheets.get(k)) |s| {
            s.deinit(m.display);
            m.gpa.destroy(s);
        };
        m.dropPaste();
        m.clipboard.deinit();
        if (m.links >= 0) sys.close(m.links);
        if (m.helpers >= 0) sys.close(m.helpers);
        m.moved.deinit();
    }
};

pub fn main(init: std.process.Init.Minimal) !void {
    const gpa = std.heap.c_allocator;
    const env: sys.Environ = .of(init.environ);
    var words = init.args.iterate();
    _ = words.next();
    if (words.next()) |w| if (std.mem.eql(u8, w, gpu.helper_word)) return gpu.help();
    // Before the first thread, so that none of them is ended by it.
    const end: ?sys.fd_t = zui.os.signals.block() catch null;
    defer if (end) |fd| sys.close(fd);
    var app: App = try .init(gpa, env);
    defer app.deinit();
    app.live = true;
    var fonts: text.Fonts = .{};
    const loaded = try fonts_mod.desktop(&fonts, env, &app.choices().text);
    fonts.emoji = text.desktop.emoji(env);
    var cache: text.GlyphCache = try .init(gpa, .{});
    defer cache.deinit();
    var icons: ?Icons = Icons.init(gpa, env) catch null;
    defer if (icons) |*i| i.deinit();
    if (icons) |*i| app.icons = i;

    var display: surface.Display = undefined;
    try display.init(env);
    defer display.deinit();
    var seat: input.Seat = undefined;
    try seat.init(&display.conn, &display.globals, .{ .keymap = .on_focus });
    defer seat.deinit();
    var stats: Stats = try .init(gpa, env);
    defer stats.deinit();
    var loud: sound.Client = try .init(gpa, env, "sound");
    defer loud.deinit();
    app.sound.line = &loud;
    var admin: Admin = .{};
    defer admin.deinit();
    var agent: Agent = undefined;
    agent.init(gpa, env);
    defer agent.deinit();
    agent.app = &app;
    var scopes: Scopes = .init(gpa, env);
    defer scopes.deinit();
    var tickets: Tickets = .{ .display = &display, .seat = &seat };
    var behind: tray.Client = try .init(gpa, env, "tray");
    defer behind.deinit();
    app.tray.line = &behind;
    app.tray.tickets = &tickets;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    const before = notify_file.load(&app, arena.allocator());
    var messages: Bus = undefined;
    messages.init(gpa, env);
    defer messages.deinit();
    messages.app = &app;
    messages.tickets = &tickets;
    messages.before = .of(before);
    arena.deinit();
    // What was there when we end is there again when we begin.
    defer notify_file.step(&app, messages.before.slice(), true);
    app.settings_at = beside(env);
    var m: Main = .{
        .gpa = gpa,
        .display = &display,
        .seat = &seat,
        .app = &app,
        .renderer = .{ .fonts = &fonts, .cache = &cache },
        .frosts = try display.bindRange(wire.ryo_frost_manager_v1, 2, 2) orelse 0,
        .clipboard = try .init(gpa, &display.conn, &display.globals, seat.id),
        .stats = &stats,
        .admin = &admin,
        .agent = &agent,
        .scopes = &scopes,
        .messages = &messages,
        .tickets = &tickets,
        .late_fonts = loaded.late,
        .fonts = &fonts,
        .loaded = .of(&app.choices().text),
        .cache = &cache,
    };
    defer m.deinit();
    if (try display.bindRange(wire.ryo_desk_v1, 1, 5)) |id| {
        app.desk.id = id;
        app.desk.conn = &display.conn;
        app.desk.setCount(app.choices().spaces.count);
    }
    app.time = sys.monoNs();
    _ = app.internet.net.look();
    m.ticked(app.time);
    m.tellOthers();
    var loop: surface.Loop = .init(&display.conn);
    m.slots.clipboard = try loop.add(m.clipboard.fd, POLL.IN);
    m.slots.stats = try loop.add(stats.done.fd, POLL.IN);
    if (net.watch()) |fd| {
        m.links = fd;
        m.slots.net = try loop.add(fd, POLL.IN);
    } else |_| {}
    m.helpers = @intCast(try sys.check(std.os.linux.epoll_create1(std.os.linux.EPOLL.CLOEXEC)));
    m.slots.helpers = try loop.add(m.helpers, POLL.IN);
    m.moved = .init("/etc");
    if (m.moved.fd >= 0) try m.hear(m.moved.fd);
    try app.shots.start();
    try m.hear(app.shots.done.fd);
    // Only the window program that started us has this line.
    const line: ClipLine = try .init(&display, seat.id, app.desk.id);
    if (line.conn != null) {
        app.clip.start(clip_file.folderOf(env), line) catch {};
        if (app.clip.work) |w| try m.hear(w.done.fd);
    }
    for ([_]sys.fd_t{ loud.fd, behind.fd }) |fd| try m.hear(fd);
    if (end) |fd| m.slots.end = try loop.add(fd, POLL.IN);
    // Not again when only the panel had to be started anew.
    if (std.mem.eql(u8, env.get("RYO_JUST_BEGAN") orelse "", "1")) _ = @import("apps").begin(gpa, env, &app);
    if (app.store.fd >= 0) m.slots.store = try loop.add(app.store.fd, POLL.IN);
    if (app.apps.fd >= 0) m.slots.apps = try loop.add(app.apps.fd, POLL.IN);
    if (icons) |*i| m.slots.icons = try loop.add(i.fd(), POLL.IN);
    try loop.run(&m);
}

/// The Settings app: beside this program, or where programs are.
fn beside(env: sys.Environ) ?sys.Path {
    var buf: [4096]u8 = undefined;
    const got = std.os.linux.readlink("/proc/self/exe", &buf, buf.len);
    if (std.os.linux.errno(got) == .SUCCESS) if (std.fs.path.dirname(buf[0..got])) |dir| if (sys.Path.join(&.{ dir, "ryo-settings" })) |p| {
        if (std.os.linux.errno(std.os.linux.access(p.z(), std.os.linux.X_OK)) == .SUCCESS) return p;
    } else |_| {};
    return zui.os.spawn.onPath(env, "ryo-settings");
}

test {
    _ = @import("fonts.zig");
    _ = @import("entries.zig");
    _ = outside;
    _ = @import("notify_words.zig");
    _ = @import("notify_file.zig");
    _ = @import("starts.zig");
    _ = @import("deeds.zig");
    _ = @import("notify_portal.zig");
    _ = @import("looks_portal.zig");
    _ = @import("notify_ticket.zig");
    _ = @import("notify_bus.zig");
    _ = @import("notify_tests.zig");
    _ = @import("clip.zig");
    _ = @import("clip_file.zig");
    _ = @import("clip_picture.zig");
    _ = @import("clip_work.zig");
    _ = @import("clip_view.zig");
    _ = @import("shot.zig");
    _ = @import("shot_view.zig");
    _ = @import("tray.zig");
    _ = @import("tray_tests.zig");
    _ = @import("awake.zig");
    _ = @import("signs.zig");
    _ = @import("look.zig");
    _ = @import("prefs.zig");
    _ = @import("desk.zig");
    _ = @import("clock.zig");
    _ = @import("memory.zig");
    _ = @import("stats.zig");
    _ = @import("sound.zig");
    _ = @import("net.zig");
    _ = @import("job.zig");
    _ = @import("internet.zig");
    _ = @import("gpu.zig");
    _ = @import("launcher.zig");
    _ = @import("admin.zig");
    _ = @import("polkit.zig");
    _ = @import("polkit_words.zig");
    _ = @import("fault.zig");
    _ = @import("polkit_tests.zig");
    _ = @import("scopes.zig");
    _ = @import("scenes.zig");
}
