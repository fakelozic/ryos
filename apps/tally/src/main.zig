//! tally: the calculator. A window without a title bar (`surface.Chrome`): the history on the left,
//! the sum and its answer at the top, the keys under it. Click or type; the answer is there as
//! you go. `screen.zig` draws it with zui.Ui; this file is its loop, which zui.run's would be but
//! for what tally adds: its own corners and edges, the zoom (Ctrl + − 0), the modes (Ctrl+1
//! Basic, Ctrl+2 Science, which change the window's width), the clipboard, the wheel over the
//! history and the last sums, and the desktop's light or dark colours.
//!
//! `tally "340+15%"` opens with that sum already in it.

const std = @import("std");
const zui = @import("zui");
const screen = @import("screen.zig");
const history = @import("history.zig");
const shared_mod = @import("shared.zig");
const fonts_mod = @import("fonts.zig");
const engine = @import("engine.zig");

const text = zui.text;
const draw = zui.draw;
const surface = zui.surface;
const input = zui.input;
const sys = zui.os.sys;
const runner = zui.runner;
const Ui = zui.Ui;

/// Less memory in every thread (see `zui.os.signal_stack_size`).
pub const std_options: std.Options = .{ .enable_segfault_handler = false, .allow_stack_tracing = false, .signal_stack_size = zui.os.signal_stack_size };

/// How far one notch of a mouse wheel moves the history or the last sums, in its own pixels: a little under two
/// of its rows, as GTK's `pow(page, 2/3)` gives for a list this tall.
const wheel_step: f32 = 48;

const Main = struct {
    gpa: std.mem.Allocator,
    display: *surface.Display,
    seat: *input.Seat,
    clip: input.Clipboard,
    window: surface.Toplevel = undefined,
    ui: Ui,
    renderer: text.Renderer,
    app: *screen.App,
    desk: zui.dbus.look.Follow,
    /// The dark watch's place in the loop.
    watched: ?usize = null,
    /// The data folder's watch, for another window's saves (`shared.zig`), and its place in the
    /// loop.
    shared: shared_mod.Watch = .{},
    shared_slot: ?usize = null,
    /// A paste from another app on its way (Ctrl+V), and its place in the loop. A new Ctrl+V
    /// replaces it.
    pasting: ?input.clipboard.Reading = null,
    pasting_slot: ?usize = null,
    closing: bool = false,
    /// Font lookups that didn't answer in time and still run (`text.desktop`).
    late_fonts: text.desktop.Late = .{},
    /// The window's round corners and resizing edges.
    chrome: surface.Chrome = .{},
    /// The window edge under the pointer (`xdg_toplevel.ResizeEdge`), or 0.
    edge: u32 = 0,
    /// The size, scale and zoom (in hundredths) the last build was for.
    built: [4]u32 = .{ 0, 0, 0, 0 },
    /// The smallest size last given to the window (null: give it again).
    least: ?[2]u32 = null,
    /// Whether the corners were cut in the last frame: when that changes every pixel is drawn
    /// again, so the corners come or go everywhere.
    rounded: ?bool = null,

    fn zoom(m: *const Main) f32 {
        return m.app.saved.settings.zoom;
    }

    pub fn handle(m: *Main, msg: zui.wl.Message) !void {
        _ = try m.display.handle(msg);
        if (try m.window.handle(msg)) |event| switch (event) {
            .close => m.closing = true,
            else => {},
        };
        try m.clip.handle(msg);
        if (try m.seat.handle(msg)) |event| try m.take(event);
    }

    fn take(m: *Main, event: input.Event) !void {
        const now = sys.monoNs();
        const at = runner.stamp(event, now);
        switch (event) {
            .key => |*k| try m.key(k, at),
            .pointer => |*f| {
                const window = m.window.surface.id;
                if (f.left != 0) m.edge = 0;
                if (f.surface == window) m.edge = m.chrome.edgeAt(&m.window, f.x, f.y);
                // The edges resize before anything inside sees the press.
                if (m.edge != 0 and f.pressed(input.pointer.button.left)) {
                    return m.window.resize(m.seat.id, m.seat.lastSerial(), m.edge);
                }
                if (f.surface == window or f.entered) _ = try m.seat.setCursor(input.Shape.forEdge(m.edge) orelse .default);
                const z = m.zoom();
                if (f.target() == window and (f.scroll.dy != 0 or f.scroll.steps120[1] != 0)) {
                    const dy = if (f.scroll.steps120[1] != 0)
                        @as(f32, @floatFromInt(f.scroll.steps120[1])) / 120 * wheel_step
                    else
                        f.scroll.dy / z;
                    if (m.app.wheel(f.x / z, f.y / z, dy)) m.ui.refresh();
                }
                // The view is drawn at the zoom: it sees the pointer in its own pixels.
                var g = f.*;
                g.x /= z;
                g.y /= z;
                for (g.buttons_buf[0..g.button_count]) |*b| {
                    b.x /= z;
                    b.y /= z;
                }
                m.feed(.{ .pointer = g }, at);
            },
            else => m.feed(event, at),
        }
    }

    fn feed(m: *Main, event: input.Event, at: u64) void {
        var buf: [runner.max_events]zui.ui.Event = undefined;
        for (runner.translate(event, m.window.surface.id, &buf)) |e| _ = m.ui.inputAt(e, at);
    }

    fn key(m: *Main, k: *const input.KeyEvent, at: u64) !void {
        if (k.surface != m.window.surface.id or !k.down()) return;
        const held = k.state == .repeated;
        const app = m.app;
        if (k.mods.ctrl and !k.mods.alt) {
            if (k.key == .backspace) {
                app.queue(.erase, at);
            } else if (held) {
                return;
            } else if (k.isKey(.c) or k.isKey(.x)) {
                if (m.copy()) m.ui.refresh();
                return;
            } else if (k.isKey(.v)) {
                m.stopPaste();
                // Another app's text comes later, through the loop (`pasteStep`): waiting for it
                // here would hold up every event and frame.
                switch (m.clip.paste(.text, max_paste) catch .none) {
                    .none => return,
                    .now => |s| {
                        defer m.gpa.free(s);
                        app.paste(trimmed(s), at);
                    },
                    .reading => |r| {
                        m.pasting = r;
                        return;
                    },
                }
            } else if (k.isKey(.q) or k.isKey(.w)) {
                m.closing = true;
                return;
            } else if (k.key == .equal or k.key == .kp_plus) {
                try m.zoomBy(1);
                return;
            } else if (k.key == .minus or k.key == .kp_minus) {
                try m.zoomBy(-1);
                return;
            } else if (k.key == .digit_0 or k.key == .kp_0) {
                try m.zoomBy(0);
                return;
            } else if (k.key == .digit_1 or k.key == .kp_1) {
                app.setKeys(.basic);
            } else if (k.key == .digit_2 or k.key == .kp_2) {
                app.setKeys(.science);
            } else return;
            m.ui.refresh();
            return;
        }
        if (k.mods.super) return;
        switch (k.key) {
            .enter, .kp_enter => if (!held) app.queue(.enter, at),
            .escape => if (!held) app.queue(.escape, at),
            .backspace => app.queue(.back, at),
            .delete => app.queue(.erase, at),
            else => {
                // Alt with a key that types nothing is someone else's shortcut.
                const s = k.text();
                if (s.len == 0) return;
                app.paste(s, at);
            },
        }
        m.ui.refresh();
    }

    /// Puts the number on screen on the clipboard (Ctrl+C, or a click on the answer). True if
    /// it went: the view then says "Copied" under the answer.
    fn copy(m: *Main) bool {
        var buf: [engine.max_text]u8 = undefined;
        const s = m.app.copyText(&buf) orelse return false;
        m.clip.copy(.{ .text = s }, m.seat.lastSerial()) catch return false;
        m.app.copied = true;
        return true;
    }

    /// One step bigger (1), smaller (-1), or back to 1 (0).
    fn zoomBy(m: *Main, step: i32) !void {
        const z = &m.app.saved.settings.zoom;
        const zooms = history.zooms;
        var i: usize = std.mem.findScalar(f32, &zooms, z.*) orelse std.mem.findScalar(f32, &zooms, 1).?;
        if (step == 0) {
            i = std.mem.findScalar(f32, &zooms, 1).?;
        } else if (step > 0) {
            i = @min(i + 1, zooms.len - 1);
        } else i -|= 1;
        if (zooms[i] == z.*) return;
        z.* = zooms[i];
        m.app.save();
        m.least = null;
        try m.giveLeast(z.*);
        m.ui.invalidate();
    }

    /// Drops the paste on its way, if there is one.
    fn stopPaste(m: *Main) void {
        if (m.pasting) |*r| r.deinit();
        m.pasting = null;
    }

    /// Takes what has arrived of the paste, and pastes it once it is all there. Its place in
    /// the loop is made afresh each time: a new Ctrl+V may have put another pipe in its place.
    fn pasteStep(m: *Main, loop: *surface.Loop, now: u64) void {
        if (m.pasting_slot) |i| loop.remove(i);
        m.pasting_slot = null;
        const r = if (m.pasting) |*r| r else return;
        const done = r.step(now) catch return m.stopPaste();
        if (done) {
            m.app.paste(trimmed(r.got.items), now);
            m.stopPaste();
            m.ui.refresh();
            return;
        }
        m.pasting_slot = loop.add(r.fd, std.os.linux.POLL.IN) catch return m.stopPaste();
        loop.wakeAt(r.until);
    }

    pub fn update(m: *Main, loop: *surface.Loop) !void {
        if (m.closing or m.app.close_asked) return loop.stop();
        const now = sys.monoNs();
        if (m.watched) |i| if (loop.ready(i) != 0 and m.desk.again()) m.ui.refresh();
        if (m.shared_slot) |i| if (loop.ready(i) != 0 and m.shared.again(m.app)) m.ui.refresh();
        m.pasteStep(loop, now);
        m.clip.step(now);
        if (m.late_fonts.count > 0) _ = m.late_fonts.reap();
        while (m.seat.repeat(now)) |event| try m.take(event);
        _ = m.window.surface.check(now);
        const s = &m.window.surface;
        const scale = s.wanted();
        const z = m.zoom();
        const z100: u32 = @intFromFloat(@round(z * 100));
        const round = surface.Chrome.rounded(&m.window);
        if (m.rounded != round) {
            m.rounded = round;
            m.ui.invalidate();
        }
        // Its buttons are paler while another window is in use.
        const look = .{ m.window.states.activated, m.window.states.maximized };
        if (look[0] != m.app.window.active or look[1] != m.app.window.maximized) {
            m.app.window = .{ .active = look[0], .maximized = look[1] };
            m.ui.refresh();
        }
        // While the keys change mode the view asks for a width each frame; the window takes it,
        // and the view is built again at it before anything is drawn.
        for (0..2) |_| {
            const size = m.window.size();
            const fresh = size[0] != m.built[0] or size[1] != m.built[1] or scale.per120 != m.built[2] or z100 != m.built[3];
            const ready = s.configured and size[0] > 0 and size[1] > 0 and !m.window.states.suspended and !s.waiting();
            if (ready and (fresh or m.ui.needsFrameAt(now))) {
                // The view's pixels are the window's divided by the zoom; drawn at the scale
                // times the zoom they fill the window.
                const view_size: [2]u32 = .{
                    @intFromFloat(@ceil(@as(f32, @floatFromInt(size[0])) / z)),
                    @intFromFloat(@ceil(@as(f32, @floatFromInt(size[1])) / z)),
                };
                const view_scale: draw.Scale = .{ .per120 = @intFromFloat(@round(@as(f32, @floatFromInt(scale.per120)) * z)) };
                try m.build(view_size, view_scale, now);
                m.built = .{ size[0], size[1], scale.per120, z100 };
            }
            const w = m.app.width_asked orelse break;
            m.app.width_asked = null;
            // Maximized or tiled, the compositor's size stands, and the keys fit in it; while
            // the person drags an edge, theirs does.
            if (!m.window.states.floating() or m.window.states.resizing) break;
            // The height stays as the person left it.
            const want: u32 = @intFromFloat(@round(w * z));
            if (!m.window.resizeTo(.{ want, m.window.windowSize()[1] })) break;
        }
        if (m.app.button_asked) |which| {
            m.app.button_asked = null;
            switch (which) {
                .minimize => try m.window.minimize(),
                .maximize => try m.window.setMaximized(!m.window.states.maximized),
                .close => return loop.stop(),
            }
        }
        if (m.app.move_asked) {
            m.app.move_asked = false;
            try m.window.move(m.seat.id, m.seat.lastSerial());
        }
        s.animate(m.ui.animating);
        if (m.window.wantsFrame()) if (try m.window.begin()) |frame| {
            var canvas = frame.canvas();
            canvas.scale = .{ .per120 = @intFromFloat(@round(@as(f32, @floatFromInt(frame.scale.per120)) * z)) };
            const redraw = frame.redraw.items();
            draw.replay(&canvas, &m.ui.list, redraw, .{
                .background = m.app.bg,
                .text = m.renderer.textRenderer(),
            });
            m.chrome.finish(&m.window, frame.pixels, frame.width, frame.height, frame.scale, redraw);
            try m.window.present(&frame);
        };
        loop.wakeAt(s.deadline());
        loop.wakeAt(m.seat.deadline());
        if (m.ui.deadline()) |t| if (t > now) loop.wakeAt(t);
    }

    /// Gives the window its smallest size at the zoom (`screen.least`), if it changed.
    fn giveLeast(m: *Main, z: f32) !void {
        const least = scaled(screen.least(), z);
        if (m.least) |l| if (std.meta.eql(l, least)) return;
        try m.window.setMinSize(least);
        m.least = least;
    }

    fn build(m: *Main, size: [2]u32, scale: draw.Scale, now: u64) !void {
        const look = &m.desk.now;
        const env: screen.Env = .{ .dark = look.dark, .own = if (look.colors) |c| .from(c) else zui.draw.glow.softBlue(look.dark) };
        for (0..m.ui.buildLimit()) |_| {
            m.ui.beginFrame(.{ .size = size, .scale = scale, .now = now });
            screen.view(&m.ui, m.app, env);
            const out = m.ui.endFrame() catch |err| {
                if (err == error.DuplicateId) std.log.err("two things have the id of \"{s}\"", .{m.ui.duplicate()});
                return err;
            };
            m.window.surface.damageRegion(&out.damage);
            // A click on the answer: copied now, and built again to say so in this frame.
            const copied = m.app.copy_asked and m.copy();
            m.app.copy_asked = false;
            if (!m.ui.needs and !copied) break;
        }
    }
};

/// The most bytes a paste takes.
const max_paste = 1 << 12;

/// Pasted text without the spaces and line ends round it.
fn trimmed(s: []const u8) []const u8 {
    return std.mem.trim(u8, s, " \t\r\n");
}

/// A logical size at the zoom.
fn scaled(v: [2]u32, zoom: f32) [2]u32 {
    return .{
        @intFromFloat(@round(@as(f32, @floatFromInt(v[0])) * zoom)),
        @intFromFloat(@round(@as(f32, @floatFromInt(v[1])) * zoom)),
    };
}

pub fn main(init: std.process.Init.Minimal) !void {
    const gpa = std.heap.c_allocator;
    const env: sys.Environ = .of(init.environ);
    const desk: zui.dbus.look.Follow = .init(gpa, env);
    var fonts: text.Fonts = .{};
    const loaded = try fonts_mod.desktop(&fonts, env);
    var cache: text.GlyphCache = try .init(gpa, .{});
    defer cache.deinit();

    var app: screen.App = .init(gpa);
    defer app.deinit();
    const data = history.folder(env);
    if (data) |*d| app.load(d.slice());

    // tally "340+15%" opens with that already in it.
    var args = init.args.iterate();
    _ = args.skip();
    while (args.next()) |a| app.paste(a, 0);

    var display: surface.Display = undefined;
    try display.init(env);
    defer display.deinit();
    var seat: input.Seat = undefined;
    try seat.init(&display.conn, &display.globals, .{ .keymap = .on_focus });
    defer seat.deinit();

    var m: Main = .{
        .gpa = gpa,
        .display = &display,
        .seat = &seat,
        .clip = try .init(gpa, &display.conn, &display.globals, seat.id),
        .ui = .init(gpa, .{ .fonts = &fonts, .theme = &zui.ui.Theme.dark }),
        .renderer = .{ .fonts = &fonts, .cache = &cache },
        .app = &app,
        .desk = desk,
        .late_fonts = loaded.late,
    };
    defer m.clip.deinit();
    defer m.ui.deinit();
    defer m.desk.deinit();
    // Asked for before the fonts were: by now it has come.
    m.desk.settle(zui.dbus.look.limit_ns);
    defer m.stopPaste();
    m.shared = .init(app.data_dir);
    defer m.shared.deinit();

    const z = app.saved.settings.zoom;
    const keys = app.saved.settings.keys;
    try m.window.init(&display, .{
        .title = "Calculator",
        .app_id = "tally",
        .size = scaled(screen.sizeFor(keys), z),
        .min_size = scaled(screen.least(), z),
        .decorations = .client,
        .surface = .{ .format = .argb8888 },
    });
    defer m.window.deinit();
    m.least = scaled(screen.least(), z);
    var loop: surface.Loop = .init(&display.conn);
    if (m.desk.fd >= 0) m.watched = try loop.add(m.desk.fd, std.os.linux.POLL.IN);
    if (m.shared.fd >= 0) m.shared_slot = try loop.add(m.shared.fd, std.os.linux.POLL.IN);
    // Readable when an app that is taking what was copied can take more.
    _ = try loop.add(m.clip.fd, std.os.linux.POLL.IN);
    try loop.run(&m);
    // Another window may have saved since the loop last looked: take that first, so this
    // window's save keeps it.
    _ = m.shared.again(&app);
    app.save();
}

test {
    _ = shared_mod;
    _ = engine;
    _ = history;
    _ = @import("theme.zig");
    _ = screen;
    _ = @import("scenes.zig");
    _ = @import("centre.zig");
}
