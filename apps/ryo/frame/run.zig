//! One window for one app: its loop, its keys and its edges, until it is closed. An app is a struct with
//!
//!     pub fn view(a: *App, f: *Frame) void          what is in the window
//!     pub fn step(a: *App, f: *Frame, w: *Waits) !void   (if it has one) what came from elsewhere, before each picture
//!
//! AFTER ZUI 0.5.0: `zui.run` does this.

const std = @import("std");
const zui = @import("zui");
const shared = @import("shared");
const frame_mod = @import("frame.zig");
const look = @import("look.zig");
const Opening = @import("opening.zig").Opening;
const Frame = frame_mod.Frame;

const text = zui.text;
const draw = zui.draw;
const surface = zui.surface;
const input = zui.input;
const sys = zui.os.sys;
const runner = zui.runner;
const POLL = std.os.linux.POLL;

/// The most of a paste that is looked at. A field holds less.
const most_pasted = 1 << 16;

pub const Options = struct {
    /// What the desktop knows it by, and its `.desktop` file is called.
    id: []const u8,
    /// What people call it.
    name: []const u8,
    /// A square PNG.
    logo: []const u8,
    size: [2]u32,
    min_size: [2]u32 = .{ 480, 360 },
    /// How wide the list at its left is. 0: it has none.
    rail: f32 = 204,
    /// It shows other apps' icons.
    icons: bool = false,
};

/// What an app waits for besides the window: files to read from, and times.
pub const Waits = struct {
    loop: *surface.Loop,
    slots: [8]?usize = @splat(null),
    fds: [8]i32 = @splat(-1),

    /// Whether something came at `fd`, the `n`-th an app waits for. From then on the loop waits for it, as long as it
    /// is asked each time. -1: for none.
    pub fn came(w: *Waits, n: usize, fd: i32) bool {
        const got = if (w.slots[n]) |i| w.fds[n] == fd and w.loop.ready(i) != 0 else false;
        if (w.fds[n] != fd or w.slots[n] == null) {
            if (w.slots[n]) |i| w.loop.remove(i);
            w.slots[n] = if (fd >= 0) w.loop.add(fd, POLL.IN) catch null else null;
            w.fds[n] = fd;
            // It may have come before.
            if (fd >= 0) w.loop.wakeAt(sys.monoNs());
            return fd >= 0;
        }
        return got;
    }
    /// At that time of `sys.monoNs()` it is asked again.
    pub fn until(w: *Waits, at: ?u64) void {
        w.loop.wakeAt(at);
    }
};

fn Main(comptime App: type) type {
    return struct {
        const Self = @This();
        gpa: std.mem.Allocator,
        display: *surface.Display,
        seat: *input.Seat,
        window: surface.Toplevel = undefined,
        ui: zui.Ui,
        renderer: text.Renderer,
        app: *App,
        frame: *Frame,
        clipboard: input.Clipboard,
        clipboard_slot: usize = 0,
        pasted: ?input.clipboard.Reading = null,
        paste_slot: ?usize = null,
        desk: zui.dbus.look.Follow,
        desk_slot: ?usize = null,
        late_fonts: text.desktop.Late,
        waits: Waits = undefined,
        icons_slot: ?usize = null,
        chrome: surface.Chrome = .{ .radius = shared.shape.window, .exponent = shared.shape.curve },
        opening: Opening,
        edge: u32 = 0,
        built: [3]u32 = .{ 0, 0, 0 },
        rounded: ?bool = null,

        pub fn handle(m: *Self, msg: zui.wl.Message) !void {
            _ = try m.display.handle(msg);
            if (try m.window.handle(msg)) |event| switch (event) {
                .close => m.frame.window.close = true,
                .token => |t| m.opened(m.opening.start(t)),
                else => {},
            };
            if (try m.seat.handle(msg)) |event| try m.take(event);
            m.letters();
            try m.clipboard.handle(msg);
        }
        /// `missing`: what couldn't be opened.
        fn opened(m: *Self, missing: ?[]const u8) void {
            const name = missing orelse return;
            std.log.err("can't open \"{s}\"", .{name});
            m.frame.say("It couldn’t be opened.");
            m.ui.refresh();
        }
        fn letters(m: *Self) void {
            const c = m.seat.takeCommit() orelse return;
            if (c.surface != m.window.surface.id) return;
            m.frame.put_(.{ .text = c });
            m.ui.refresh();
        }
        fn take(m: *Self, event: input.Event) !void {
            switch (event) {
                .key => |k| if (k.surface == m.window.surface.id and k.down()) {
                    m.frame.put_(.{ .key = k });
                    m.ui.refresh();
                },
                .pointer => |*f| {
                    const window = m.window.surface.id;
                    if (f.left != 0) m.edge = 0;
                    if (f.surface == window) m.edge = m.chrome.edgeAt(&m.window, f.x, f.y);
                    // The edges resize before anything inside sees the press.
                    if (m.edge != 0 and f.pressed(input.pointer.button.left)) return m.window.resize(m.seat.id, m.seat.lastSerial(), m.edge);
                    if (f.surface == window or f.entered) _ = try m.seat.setCursor(input.Shape.forEdge(m.edge) orelse .default);
                    m.feed(event);
                },
                else => m.feed(event),
            }
        }
        fn feed(m: *Self, event: input.Event) void {
            var buf: [runner.max_events]zui.ui.Event = undefined;
            const at = runner.stamp(event, sys.monoNs());
            for (runner.translate(event, m.window.surface.id, &buf)) |e| _ = m.ui.inputAt(e, at);
        }

        /// What the last picture asked for.
        fn asked(m: *Self, now: u64) !void {
            const w = &m.frame.window;
            if (w.move) {
                w.move = false;
                try m.window.move(m.seat.id, m.seat.lastSerial());
            }
            if (w.button) |which| {
                w.button = null;
                switch (which) {
                    .minimize => try m.window.minimize(),
                    .maximize => try m.window.setMaximized(!m.window.states.maximized),
                    .close => w.close = true,
                }
            }
            if (w.copy) |words| {
                w.copy = null;
                defer m.gpa.free(words);
                m.clipboard.copy(.{ .text = words }, m.seat.lastSerial()) catch |e| std.log.warn("can't copy: {t}", .{e});
            }
            if (w.open.len > 0) {
                defer w.open.len = 0;
                if (m.opening.want(&w.open, now)) try m.window.requestToken(.{ .serial = m.seat.lastSerial(), .seat = m.seat.id }, null);
            }
            if (w.paste) {
                w.paste = false;
                m.dropPaste();
                switch (m.clipboard.paste(.text, most_pasted) catch .none) {
                    .none => {},
                    .now => |s| m.pastedText(s),
                    .reading => |r| m.pasted = r,
                }
            }
        }
        fn pastedText(m: *Self, s: []u8) void {
            m.frame.put_(.{ .pasted = s });
            m.ui.refresh();
        }
        fn dropPaste(m: *Self) void {
            if (m.pasted) |*r| r.deinit();
            m.pasted = null;
        }
        /// Takes what has come of it, and has the loop wait for the rest.
        fn pasting(m: *Self, loop: *surface.Loop, now: u64) !void {
            if (m.paste_slot) |i| loop.remove(i);
            m.paste_slot = null;
            const r = if (m.pasted) |*r| r else return;
            if (r.step(now)) |whole| {
                if (!whole) {
                    m.paste_slot = try loop.add(r.fd, POLL.IN);
                    return loop.wakeAt(r.until);
                }
                if (m.gpa.dupe(u8, r.got.items)) |s| m.pastedText(s) else |_| {}
            } else |_| {}
            m.dropPaste();
        }

        pub fn update(m: *Self, loop: *surface.Loop) !void {
            const f = m.frame;
            if (f.window.close) return loop.stop();
            const now = sys.monoNs();
            if (m.desk_slot) |i| if (loop.ready(i) != 0 and m.desk.again()) m.dress();
            if (loop.ready(m.clipboard_slot) != 0) m.clipboard.step(now);
            if (m.late_fonts.count > 0) _ = m.late_fonts.reap();
            while (m.seat.repeat(now)) |event| {
                try m.take(event);
                m.letters();
            }
            try m.pasting(loop, now);
            m.opened(m.opening.late(now));
            f.clock = wall();
            f.window.hidden = m.window.states.suspended;
            if (m.icons_slot) |i| if (loop.ready(i) != 0 and m.frame.icons.?.take()) m.ui.refresh();
            if (@hasDecl(App, "step")) try m.app.step(f, &m.waits);
            const s = &m.window.surface;
            _ = s.check(now);
            const scale = s.wanted();
            const round = surface.Chrome.rounded(&m.window);
            if (m.rounded != round) {
                m.rounded = round;
                m.ui.invalidate();
            }
            // Its name and its buttons are paler while another window is in use.
            const states = &m.window.states;
            if (f.window.active != states.activated or f.window.maximized != states.maximized) {
                f.window.active = states.activated;
                f.window.maximized = states.maximized;
                m.ui.refresh();
            }
            const size = m.window.size();
            const fresh = size[0] != m.built[0] or size[1] != m.built[1] or scale.per120 != m.built[2];
            const ready = s.configured and size[0] > 0 and size[1] > 0 and !states.suspended and !s.waiting();
            if (ready and (fresh or m.ui.needsFrameAt(now))) {
                for (0..m.ui.buildLimit()) |_| {
                    m.ui.beginFrame(.{ .size = size, .scale = scale, .now = now });
                    m.app.view(f);
                    const out = m.ui.endFrame() catch |err| {
                        if (err == error.DuplicateId) std.log.err("two things have the id of \"{s}\"", .{m.ui.duplicate()});
                        return err;
                    };
                    s.damageChange(&out.change, m.chrome.edges(&m.window));
                    if (!m.ui.needs) break;
                }
                m.built = .{ size[0], size[1], scale.per120 };
            }
            try m.asked(now);
            if (f.window.close) return loop.stop();
            s.animate(m.ui.animating);
            if (m.window.wantsFrame()) if (try m.window.begin()) |frame| {
                var canvas = frame.canvas();
                const redraw = frame.redraw.items();
                draw.replay(&canvas, &m.ui.list, redraw, .{ .background = f.pal.bg, .text = m.renderer.textRenderer() });
                m.chrome.finish(&m.window, frame.pixels, frame.width, frame.height, frame.scale, redraw);
                try m.window.present(&frame);
            };
            loop.wakeAt(m.opening.until);
            loop.wakeAt(s.deadline());
            loop.wakeAt(m.seat.deadline());
            // Nobody sees a hidden window move.
            if (!states.suspended) if (m.ui.deadline()) |t| if (t > now) loop.wakeAt(t);
        }
        fn dress(m: *Self) void {
            m.frame.pal = .of(m.desk.now);
            m.ui.setMotion(!m.desk.now.still);
            m.ui.invalidate();
            m.ui.refresh();
        }
    };
}

/// Seconds since 1970.
pub fn wall() i64 {
    return @intCast(sys.wallNs() / std.time.ns_per_s);
}

/// Opens the window, and comes back when it is closed.
pub fn run(comptime App: type, gpa: std.mem.Allocator, env: sys.Environ, app: *App, f: *Frame, o: Options) !void {
    // Asked first: it answers while the fonts are read.
    const desk: zui.dbus.look.Follow = .init(gpa, env);
    var fonts: text.Fonts = .{};
    const loaded = try look.fontsOf(&fonts, env);
    var cache: text.GlyphCache = try .init(gpa, .{});
    defer cache.deinit();
    var logo: ?shared.logo.Logo = shared.logo.Logo.init(gpa, o.logo) catch |e| none: {
        std.log.err("can't read its own icon: {t}", .{e});
        break :none null;
    };
    defer if (logo) |*l| l.deinit();
    if (logo) |*l| f.logo = l;
    var icons: ?shared.icons.Icons = if (o.icons) shared.icons.Icons.init(gpa, env, o.id) catch null else null;
    defer if (icons) |*i| i.deinit();
    if (icons) |*i| f.icons = i;
    var display: surface.Display = undefined;
    try display.init(env);
    defer display.deinit();
    var seat: input.Seat = undefined;
    try seat.init(&display.conn, &display.globals, .{ .keymap = .on_focus, .compose = .of(env) });
    defer seat.deinit();
    var m: Main(App) = .{
        .gpa = gpa,
        .display = &display,
        .seat = &seat,
        .ui = .init(gpa, .{ .fonts = &fonts, .theme = &zui.ui.Theme.dark }),
        .renderer = .{ .fonts = &fonts, .cache = &cache },
        .app = app,
        .frame = f,
        .clipboard = try .init(gpa, &display.conn, &display.globals, seat.id),
        .desk = desk,
        .opening = .{ .env = env },
        .late_fonts = loaded.late,
    };
    defer m.ui.deinit();
    defer m.clipboard.deinit();
    defer m.dropPaste();
    defer m.desk.deinit();
    f.ui = &m.ui;
    f.clock = wall();
    m.desk.settle(zui.dbus.look.limit_ns);
    m.dress();
    try m.window.init(&display, .{ .title = o.name, .app_id = o.id, .size = o.size, .min_size = o.min_size, .decorations = .client, .surface = .{ .format = .argb8888 } });
    defer m.window.deinit();
    var loop: surface.Loop = .init(&display.conn);
    m.waits = .{ .loop = &loop };
    m.clipboard_slot = try loop.add(m.clipboard.fd, POLL.IN);
    if (m.desk.fd >= 0) m.desk_slot = try loop.add(m.desk.fd, POLL.IN);
    if (icons) |*i| m.icons_slot = try loop.add(i.fd(), POLL.IN);
    try shared.ended.by(o.id, env, loop.run(&m));
}

/// `--version` and `--help` on the command line: true when that was all.
pub fn told(args: std.process.Args, comptime id: []const u8, version: []const u8, comptime usage: []const u8) !bool {
    var it = args.iterate();
    _ = it.skip();
    while (it.next()) |a| {
        if (std.mem.eql(u8, a, "--version")) {
            try sys.writeAll(1, id ++ " ");
            try sys.writeAll(1, version);
            try sys.writeAll(1, "\n");
            return true;
        }
        if (std.mem.eql(u8, a, "--help")) {
            try sys.writeAll(1, usage);
            return true;
        }
    }
    return false;
}
