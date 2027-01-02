//! Search: type a few letters, and the apps, files and folders called that are there. This file is
//! the card: its loop, keys and wheel. Looking is done by `scout-engine` (`engine.zig`); with the
//! card closed, nothing of either runs.

const std = @import("std");
const zui = @import("zui");
const build_options = @import("build_options");
const view = @import("view.zig");
const app_mod = @import("app.zig");
const engine_mod = @import("engine.zig");
const fonts_mod = @import("fonts.zig");
const open = @import("open.zig");
const copies_mod = @import("copies.zig");
const Icons = @import("shared").icons.Icons;

const text = zui.text;
const draw = zui.draw;
const surface = zui.surface;
const input = zui.input;
const sys = zui.os.sys;
const runner = zui.runner;
const wl = zui.wl;
const linux = std.os.linux;
const POLL = linux.POLL;

/// Less memory in every thread (see `zui.os.signal_stack_size`).
pub const std_options: std.Options = .{ .enable_segfault_handler = false, .allow_stack_tracing = false, .signal_stack_size = zui.os.signal_stack_size };

/// Rows a notch of the wheel moves.
const notch = 3;
/// The keys may go away for a moment and come back. After this they are somebody else's.
const away_ns = 80 * std.time.ns_per_ms;
/// So long the desktop has to say that the new window may come to the front.
const token_ns = 150 * std.time.ns_per_ms;
/// The most of a paste that is looked at.
const most_pasted = 1 << 16;
/// It is started again this often.
const most_ends = 3;

const Main = struct {
    gpa: std.mem.Allocator,
    env: sys.Environ,
    display: *surface.Display,
    seat: *input.Seat,
    layer: surface.LayerSurface = undefined,
    window: surface.Toplevel = undefined,
    floats: bool,
    ui: zui.Ui,
    renderer: text.Renderer,
    app: *app_mod.App,
    engine: *engine_mod.Engine,
    engine_slot: ?usize = null,
    copies: *copies_mod.Copies,
    copies_slot: ?usize = null,
    /// The engine has answered, and until then it waits for what was copied.
    answer_until: ?u64 = null,
    reader_slot: ?usize = null,
    /// Whether the folders were looked at again since it opened.
    read: bool = false,
    clipboard: input.Clipboard,
    clipboard_slot: usize = 0,
    pasted: ?input.clipboard.Reading = null,
    paste_slot: ?usize = null,
    desk: zui.dbus.look.Follow,
    desk_slot: ?usize = null,
    /// Another `scout` was started: that means close.
    door_slot: ?usize = null,
    icons_slot: ?usize = null,
    late_fonts: text.desktop.Late = .{},
    chrome: surface.Chrome = .{},
    built: [3]u32 = .{ 0, 0, 0 },
    /// Whether it ever had the keys, and when they went.
    had_keys: bool = false,
    away_since: ?u64 = null,
    /// Part of a row the wheel moved.
    rolled: f32 = 0,
    /// What is being opened, and until when a token is waited for.
    opening: ?struct { pick: app_mod.Pick, until: u64 } = null,
    token_id: u32 = 0,
    token: std.ArrayList(u8) = .empty,
    closing: bool = false,

    fn surfaceOf(m: *Main) *surface.Surface {
        return if (m.floats) &m.layer.surface else &m.window.surface;
    }

    pub fn handle(m: *Main, msg: wl.Message) !void {
        if (m.token_id != 0 and msg.id == m.token_id and msg.is(wl.protocol.xdg_activation_token_v1)) {
            switch (try msg.decode(wl.protocol.xdg_activation_token_v1)) {
                .done => |e| m.token.appendSlice(m.gpa, e.token) catch {},
            }
            wl.protocol.xdg_activation_token_v1.destroy(&m.display.conn, m.token_id) catch {};
            m.token_id = 0;
            return;
        }
        _ = try m.display.handle(msg);
        if (m.floats) {
            _ = try m.layer.handle(msg);
            // The screen it was on is gone.
            if (m.layer.closed) m.closing = true;
        } else if (try m.window.handle(msg)) |event| if (event == .close) {
            m.closing = true;
        };
        if (try m.seat.handle(msg)) |event| try m.take(event);
        try m.clipboard.handle(msg);
    }

    fn take(m: *Main, event: input.Event) !void {
        const own = m.surfaceOf().id;
        const at = runner.stamp(event, sys.monoNs());
        switch (event) {
            .key => |*k| return m.key(k),
            .focus => |f| if (f.in and f.surface == own) {
                m.had_keys = true;
                m.away_since = null;
            } else if (m.had_keys) {
                m.away_since = m.away_since orelse sys.monoNs();
            },
            .pointer => |*f| {
                if (f.surface == own or f.entered) _ = try m.seat.setCursor(if (view.isField(f.x, f.y, m.floats)) .text else .default);
                if (f.target() == own) m.roll(&f.scroll);
            },
            else => {},
        }
        var buf: [runner.max_events]zui.ui.Event = undefined;
        for (runner.translate(event, own, &buf)) |e| _ = m.ui.inputAt(e, at);
    }

    fn roll(m: *Main, s: anytype) void {
        m.rolled += if (s.steps120[1] != 0) @as(f32, @floatFromInt(s.steps120[1])) / 120 * notch else s.dy / view.step;
        const whole = @trunc(m.rolled);
        if (whole == 0) return;
        m.rolled -= whole;
        if (m.app.wheel(std.math.lossyCast(i32, whole))) m.ui.refresh() else m.rolled = 0;
    }

    fn key(m: *Main, k: *const input.KeyEvent) void {
        if (k.surface != m.surfaceOf().id or !k.down()) return;
        const held = k.state == .repeated;
        const app = m.app;
        // It is on its way already.
        if (m.opening != null or k.mods.super or k.mods.alt) return;
        defer m.ui.refresh();
        switch (k.key) {
            .escape => m.closing = m.closing or !held,
            .enter, .kp_enter => if (!held) app.key(if (k.mods.ctrl) .show else .enter),
            .up => app.key(.up),
            .down => app.key(.down),
            .tab => app.key(if (k.mods.shift) .up else .down),
            .page_up => app.key(.page_up),
            .page_down => app.key(.page_down),
            else => {
                const f = &app.field;
                if (k.mods.ctrl and !held) {
                    if (k.isKey(.q) or k.isKey(.w)) {
                        m.closing = true;
                        return;
                    }
                    if (k.isKey(.v)) return m.paste();
                    if (k.isKey(.c) or k.isKey(.x)) {
                        if (f.picked().len == 0) return;
                        m.clipboard.copy(.{ .text = f.picked() }, m.seat.lastSerial()) catch return;
                        if (k.isKey(.x)) {
                            f.put(m.gpa, "");
                            m.typed();
                        }
                        return;
                    }
                }
                if (app.fieldKey(k)) m.typed();
            },
        }
    }

    fn typed(m: *Main) void {
        m.app.typed();
        // Whatever stopped it may have been about the old words.
        if (m.app.state == .broken) {
            m.app.state = .fine;
            m.engine.ended = most_ends - 1;
        }
        m.ui.refresh();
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
        m.app.field.paste(m.gpa, s);
        m.typed();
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

    /// Asks what has to be asked, and takes the answers.
    fn talk(m: *Main, loop: *surface.Loop, now: u64) !void {
        const app = m.app;
        const e = m.engine;
        if (m.engine_slot) |i| if (loop.ready(i) != 0) {
            if (e.take()) {
                e.ended = 0;
                m.answer_until = now + copies_mod.patience;
            }
            // It stopped, and what was asked last has no answer.
            if (!e.works() and !app.current) app.changed = true;
        };
        if (m.reader_slot) |i| if (loop.ready(i) != 0) {
            const new = e.reap();
            if (e.reader == null) {
                if (new) app.again() else if (app.state == .first_time) app.said = "Your folders couldn't be read.";
                if (app.state == .first_time) app.state = .fine;
                m.ui.refresh();
            }
        };
        const c = m.copies;
        if (m.copies_slot) |i| {
            if (c.take(loop.ready(i)) and m.answer_until == null and app.current) {
                app.late(c.rows);
                m.ui.refresh();
            }
            loop.remove(i);
            m.copies_slot = null;
        }
        if (m.answer_until) |until| if (!c.waits() or now >= until) {
            m.answer_until = null;
            app.answered(e.adopt(), if (c.waits()) &.{} else c.rows);
            m.ui.refresh();
        } else loop.wakeAt(until);
        while (app.changed and app.state != .broken) {
            if (!e.works()) {
                if (e.ended < most_ends) e.start() catch {
                    e.ended = most_ends;
                };
                if (!e.works()) {
                    app.state = .broken;
                    app.waiting = null;
                    m.ui.refresh();
                    break;
                }
            }
            const words = app.question().?;
            m.answer_until = null;
            c.ask(words);
            e.ask(words);
            if (!e.works()) app.changed = true;
        }
        if (m.engine_slot) |i| loop.remove(i);
        m.engine_slot = if (e.fd >= 0) try loop.add(e.fd, POLL.IN) else null;
        if (m.reader_slot) |i| loop.remove(i);
        m.reader_slot = if (e.reader_fd >= 0) try loop.add(e.reader_fd, POLL.IN) else null;
        if (c.fd()) |f| m.copies_slot = try loop.add(f[0], f[1]);
    }

    /// Opens what was picked: first the desktop is asked for a token, so that the new window comes
    /// to the front.
    fn opens(m: *Main, loop: *surface.Loop, now: u64) !void {
        const app = m.app;
        if (app.want) |w| {
            app.want = null;
            if (m.opening == null and w.kind == .copied) {
                if (m.copies.choose(w.path())) m.closing = true else app.said = "This couldn't be pasted.";
                m.ui.refresh();
            } else if (m.opening == null) {
                m.opening = .{ .pick = w, .until = now + token_ns };
                m.token.clearRetainingCapacity();
                try m.askToken();
            }
        }
        const o = m.opening orelse return;
        if (m.token_id != 0 and now < o.until) return loop.wakeAt(o.until);
        const token = m.token.items;
        const path = o.pick.path();
        const good = switch (o.pick.kind) {
            .thing => open.thing(m.gpa, m.env, path, token),
            .app => if (o.pick.how == .show) open.show(m.env, path, token) else open.app(m.gpa, m.env, path, "", token),
            else => if (o.pick.how == .show) open.show(m.env, path, token) else open.file(m.env, path, token),
        };
        m.opening = null;
        if (good) {
            m.engine.opened(path);
            m.closing = true;
        } else {
            app.said = if (o.pick.kind == .app or o.pick.kind == .thing) "This app couldn't be started." else "This couldn't be opened.";
            m.ui.refresh();
        }
    }
    fn askToken(m: *Main) !void {
        const p = wl.protocol;
        const c = &m.display.conn;
        if (m.display.activation == 0 or m.token_id != 0) return;
        m.token_id = try p.xdg_activation_v1.get_activation_token(c, m.display.activation);
        try p.xdg_activation_token_v1.set_serial(c, m.token_id, m.seat.lastSerial(), m.seat.id);
        try p.xdg_activation_token_v1.set_surface(c, m.token_id, m.surfaceOf().id);
        try p.xdg_activation_token_v1.commit(c, m.token_id);
    }

    pub fn update(m: *Main, loop: *surface.Loop) !void {
        const now = sys.monoNs();
        const app = m.app;
        if (m.door_slot) |i| if (loop.ready(i) != 0) {
            m.closing = true;
        };
        if (m.away_since) |t| {
            if (now >= t + away_ns and m.opening == null) m.closing = true;
            loop.wakeAt(t + away_ns);
        }
        app.now = @intCast(sys.wallNs() / std.time.ns_per_s);
        if (m.desk_slot) |i| if (loop.ready(i) != 0 and m.desk.again()) {
            app.desk = m.desk.now;
            m.ui.refresh();
        };
        if (m.icons_slot) |i| if (loop.ready(i) != 0 and app.icons.?.take()) m.ui.refresh();
        if (loop.ready(m.clipboard_slot) != 0) m.clipboard.step(now);
        if (m.late_fonts.count > 0) _ = m.late_fonts.reap();
        while (m.seat.repeat(now)) |event| try m.take(event);
        try m.pasting(loop, now);
        try m.talk(loop, now);
        const s = m.surfaceOf();
        _ = s.check(now);
        const size = if (m.floats) m.layer.size() else m.window.size();
        const scale = s.wanted();
        const fresh = size[0] != m.built[0] or size[1] != m.built[1] or scale.per120 != m.built[2];
        if (s.configured and size[0] > 0 and size[1] > 0 and !s.waiting() and (fresh or m.ui.needsFrameAt(now))) {
            for (0..m.ui.buildLimit()) |_| {
                m.ui.beginFrame(.{ .size = size, .scale = scale, .now = now });
                view.view(&m.ui, app);
                const out = try m.ui.endFrame();
                s.damageChange(&out.change, if (m.floats) .{} else m.chrome.edges(&m.window));
                if (!m.ui.needs) break;
            }
            m.built = .{ size[0], size[1], scale.per120 };
        }
        try m.opens(loop, now);
        if (m.closing) return loop.stop();
        s.animate(m.ui.animating);
        if (if (m.floats) m.layer.wantsFrame() else m.window.wantsFrame()) {
            if (if (m.floats) try m.layer.begin() else try m.window.begin()) |frame| {
                var canvas = frame.canvas();
                const redraw = frame.redraw.items();
                draw.replay(&canvas, &m.ui.list, redraw, .{ .background = .transparent, .text = m.renderer.textRenderer() });
                if (m.floats) try m.layer.present(&frame) else {
                    m.chrome.finish(&m.window, frame.pixels, frame.width, frame.height, frame.scale, redraw);
                    try m.window.present(&frame);
                }
                // The card is up; now there is time to see what is new in the folders.
                if (!m.read) {
                    m.read = true;
                    m.engine.read();
                    if (m.engine.reader_fd >= 0) m.reader_slot = try loop.add(m.engine.reader_fd, POLL.IN);
                }
            }
        }
        loop.wakeAt(s.deadline());
        loop.wakeAt(m.seat.deadline());
        if (m.ui.deadline()) |t| if (t > now) loop.wakeAt(t);
    }
};

/// One card per desktop. The first one listens; null when there was one, which now closes.
fn door(env: sys.Environ) ?sys.fd_t {
    var a: linux.sockaddr.un = .{ .path = @splat(0) };
    const name = std.fmt.bufPrint(a.path[1..], "scout-{d}-{s}", .{ linux.getuid(), env.get("WAYLAND_DISPLAY") orelse "" }) catch return -1;
    const len: linux.socklen_t = @intCast(@offsetOf(linux.sockaddr.un, "path") + 1 + name.len);
    const fd: sys.fd_t = @intCast(sys.check(linux.socket(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC | linux.SOCK.NONBLOCK, 0)) catch return -1);
    _ = sys.check(linux.bind(fd, @ptrCast(&a), len)) catch {
        const there = sys.check(linux.connect(fd, @ptrCast(&a), len));
        sys.close(fd);
        return if (there) |_| null else |_| -1;
    };
    _ = sys.check(linux.listen(fd, 1)) catch {};
    return fd;
}

const usage = "Usage: scout [--version]\nSearch: finds apps, files, settings and what you copied. Started again, it closes.\n";

pub fn main(init: std.process.Init.Minimal) !void {
    const gpa = std.heap.c_allocator;
    const env: sys.Environ = .of(init.environ);
    var args = init.args.iterate();
    _ = args.skip();
    while (args.next()) |a| {
        if (std.mem.eql(u8, a, "--version")) return sys.writeAll(1, "scout " ++ build_options.version ++ "\n");
        try sys.writeAll(if (std.mem.eql(u8, a, "--help")) 1 else 2, usage);
        if (std.mem.eql(u8, a, "--help")) return;
        std.process.exit(2);
    }
    const listening = door(env) orelse return;
    defer if (listening >= 0) sys.close(listening);

    var exe_buf: [4096]u8 = undefined;
    const len = sys.check(linux.readlink("/proc/self/exe", &exe_buf, exe_buf.len)) catch 0;
    var engine: engine_mod.Engine = try .init(gpa, env, std.fs.path.dirname(exe_buf[0..len]) orelse "/");
    defer engine.deinit();
    var copies: copies_mod.Copies = .init(gpa, env);
    defer copies.deinit();
    var app: app_mod.App = .init(gpa, engine.home);
    defer app.deinit();
    if (!engine.knows()) app.state = .first_time;
    // It gets going while the fonts are read and the desktop answers.
    if (engine.start()) engine.ask(app.question().?) else |_| {}

    const desk: zui.dbus.look.Follow = .init(gpa, env);
    var fonts: text.Fonts = .{};
    const loaded = try fonts_mod.desktop(&fonts, env);
    fonts.emoji = text.desktop.emoji(env);
    var cache: text.GlyphCache = try .init(gpa, .{});
    defer cache.deinit();
    var icons: ?Icons = Icons.init(gpa, env, "scout") catch null;
    defer if (icons) |*i| i.deinit();
    if (icons) |*i| app.icons = i;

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
        .floats = display.layer_shell != 0,
        .ui = .init(gpa, .{ .fonts = &fonts, .theme = &zui.ui.Theme.dark }),
        .renderer = .{ .fonts = &fonts, .cache = &cache },
        .app = &app,
        .copies = &copies,
        .engine = &engine,
        .clipboard = try .init(gpa, &display.conn, &display.globals, seat.id),
        .desk = desk,
        .late_fonts = loaded.late,
    };
    defer m.ui.deinit();
    defer m.clipboard.deinit();
    defer m.dropPaste();
    defer m.desk.deinit();
    // Asked for before the fonts were: by now it has come.
    m.desk.settle(zui.dbus.look.limit_ns);
    defer m.token.deinit(gpa);
    app.desk = m.desk.now;
    app.floats = m.floats;
    const inside = view.size;
    const margin = view.margin;
    if (m.floats) try m.layer.init(&display, .{
        .layer = .overlay,
        .namespace = "scout",
        .size = .{ inside[0] + 2 * margin, inside[1] + 2 * margin },
        .exclusive_zone = -1,
        .keyboard = .exclusive,
        .input = &.{.{ margin, margin, inside[0], inside[1] }},
        .surface = .{ .format = .argb8888 },
    }) else try m.window.init(&display, .{
        .title = "Search",
        .app_id = "scout",
        .size = inside,
        .min_size = inside,
        .max_size = inside,
        .decorations = .client,
        .surface = .{ .format = .argb8888 },
    });
    defer if (m.floats) m.layer.deinit() else m.window.deinit();
    var loop: surface.Loop = .init(&display.conn);
    m.clipboard_slot = try loop.add(m.clipboard.fd, POLL.IN);
    if (m.desk.fd >= 0) m.desk_slot = try loop.add(m.desk.fd, POLL.IN);
    if (listening >= 0) m.door_slot = try loop.add(listening, POLL.IN);
    if (icons) |*i| m.icons_slot = try loop.add(i.fd(), POLL.IN);
    if (engine.fd >= 0) m.engine_slot = try loop.add(engine.fd, POLL.IN);
    try @import("shared").ended.by("scout", env, loop.run(&m));
}

test {
    _ = @import("glow.zig");
    _ = @import("words.zig");
    _ = @import("symbols.zig");
    _ = open;
    _ = engine_mod;
    _ = app_mod;
    _ = copies_mod;
    _ = view;
    _ = @import("scenes.zig");
    _ = @import("tests.zig");
}
