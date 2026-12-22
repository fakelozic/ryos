//! Watchtower: what your PC is doing, in plain words and one picture. `read.zig` takes the numbers
//! once a second on a thread of its own, `view.zig` draws them, and this file is the window: its
//! loop, keys, wheel, edges, and the desktop's light or dark colours.

const std = @import("std");
const zui = @import("zui");
const build_options = @import("build_options");
const view = @import("view.zig");
const read = @import("read.zig");
const stop = @import("stop.zig");
const words = @import("words.zig");
const names = @import("names.zig");
const dark_mod = @import("dark.zig");
const fonts_mod = @import("fonts.zig");
const Icons = @import("icons.zig").Icons;

const text = zui.text;
const draw = zui.draw;
const surface = zui.surface;
const input = zui.input;
const sys = zui.os.sys;
const runner = zui.runner;
const Ui = zui.Ui;

/// Less memory in every thread (see `zui.os.signal_stack_size`).
pub const std_options: std.Options = .{ .signal_stack_size = zui.os.signal_stack_size };

/// How far one notch of the wheel moves the list: a row and a half.
const wheel_step: f32 = 63;

const Main = struct {
    gpa: std.mem.Allocator,
    display: *surface.Display,
    seat: *input.Seat,
    window: surface.Toplevel = undefined,
    ui: Ui,
    renderer: text.Renderer,
    app: *view.App,
    worker: *read.Worker,
    worker_slot: usize = 0,
    dark: dark_mod.Watch,
    dark_slot: ?usize = null,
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
                if (f.target() == window and (f.scroll.dy != 0 or f.scroll.steps120[1] != 0)) {
                    const dy = if (f.scroll.steps120[1] != 0) @as(f32, @floatFromInt(f.scroll.steps120[1])) / 120 * wheel_step else f.scroll.dy;
                    if (m.app.wheel(f.x, f.y, dy)) m.ui.refresh();
                }
                m.feed(event, at);
                // The picture follows the pointer: every place in it shows something else.
                if (f.surface == window) m.ui.refresh();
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
        if (k.mods.ctrl) {
            if (!held and (k.isKey(.q) or k.isKey(.w))) m.closing = true;
            return;
        }
        const what: view.Key = switch (k.key) {
            .up => .up,
            .down => .down,
            else => blk: {
                if (held) return;
                break :blk switch (k.key) {
                    .left => .left,
                    .right => .right,
                    .enter, .kp_enter => .enter,
                    .escape => .escape,
                    .delete => .close,
                    .digit_1 => return m.tab(.cpu),
                    .digit_2 => return m.tab(.mem),
                    .digit_3 => return m.tab(.gpu),
                    .digit_4 => return m.tab(.disk),
                    .digit_5 => return m.tab(.net),
                    else => if (k.isKey(.l)) .look else if (k.isKey(.a)) .view else return,
                };
            },
        };
        m.app.key(what);
        m.ui.refresh();
    }

    fn tab(m: *Main, metric: @import("model.zig").Metric) void {
        m.app.setMetric(metric);
        m.ui.refresh();
    }

    /// Ends what the person asked to be ended.
    fn end(m: *Main) void {
        const e = m.app.end orelse return;
        m.app.end = null;
        const item = m.app.model.byId(e.id) orelse return;
        var arena: std.heap.ArenaAllocator = .init(m.gpa);
        defer arena.deinit();
        const list = stop.targets(&m.app.model, item, e.force, arena.allocator()) catch return;
        var told = false;
        for (list) |p| {
            if (stop.tell(p, e.force)) told = true else |_| {}
        }
        if (!told) {
            m.app.ending = null;
            m.app.say(6, "Linux didn’t let Watchtower close {s}.", .{item.name});
        }
        m.ui.refresh();
    }

    pub fn update(m: *Main, loop: *surface.Loop) !void {
        if (m.closing) return loop.stop();
        const now = sys.monoNs();
        if (m.dark_slot) |i| if (loop.ready(i) != 0 and m.dark.again()) {
            m.app.dark = m.dark.dark;
            m.ui.refresh();
        };
        if (loop.ready(m.worker_slot) != 0 and m.worker.ready.take()) {
            m.worker.mutex.lock();
            defer m.worker.mutex.unlock();
            try m.app.take(&m.worker.front, now);
            m.ui.refresh();
        }
        if (m.late_fonts.count > 0) _ = m.late_fonts.reap();
        while (m.seat.repeat(now)) |event| try m.take(event);
        _ = m.window.surface.check(now);
        const s = &m.window.surface;
        const scale = s.wanted();
        const round = surface.Chrome.rounded(&m.window);
        if (m.rounded != round) {
            m.rounded = round;
            m.ui.invalidate();
        }
        const size = m.window.size();
        const fresh = size[0] != m.built[0] or size[1] != m.built[1] or scale.per120 != m.built[2];
        const ready = s.configured and size[0] > 0 and size[1] > 0 and !m.window.states.suspended and !s.waiting();
        if (ready and (fresh or m.ui.needsFrameAt(now))) {
            try m.build(size, scale, now);
            m.built = .{ size[0], size[1], scale.per120 };
        }
        m.end();
        if (m.app.move_asked) {
            m.app.move_asked = false;
            try m.window.move(m.seat.id, m.seat.lastSerial());
        }
        s.animate(m.ui.animating);
        if (m.window.wantsFrame()) if (try m.window.begin()) |frame| {
            var canvas = frame.canvas();
            const redraw = frame.redraw.items();
            draw.replay(&canvas, &m.ui.list, redraw, .{ .background = m.app.bg, .text = m.renderer.textRenderer() });
            m.chrome.finish(&m.window, frame.pixels, frame.width, frame.height, frame.scale, redraw);
            try m.window.present(&frame);
        };
        loop.wakeAt(s.deadline());
        loop.wakeAt(m.seat.deadline());
        // Nobody sees a hidden window slide.
        if (!m.window.states.suspended) if (m.ui.deadline()) |t| if (t > now) loop.wakeAt(t);
    }

    fn build(m: *Main, size: [2]u32, scale: draw.Scale, now: u64) !void {
        for (0..m.ui.buildLimit()) |_| {
            m.ui.beginFrame(.{ .size = size, .scale = scale, .now = now });
            view.view(&m.ui, m.app);
            const out = m.ui.endFrame() catch |err| {
                if (err == error.DuplicateId) std.log.err("two things have the id of \"{s}\"", .{m.ui.duplicate()});
                return err;
            };
            m.window.surface.damageRegion(&out.damage);
            if (!m.ui.needs) break;
        }
    }
};

pub fn main(init: std.process.Init.Minimal) !void {
    const gpa = std.heap.c_allocator;
    const env: sys.Environ = .of(init.environ);
    var args = init.args.iterate();
    _ = args.skip();
    while (args.next()) |a| if (std.mem.eql(u8, a, "--version")) {
        try sys.writeAll(1, "watchtower " ++ build_options.version ++ "\n");
        return;
    };

    var names_arena: std.heap.ArenaAllocator = .init(gpa);
    defer names_arena.deinit();
    var worker: read.Worker = try .init(gpa, .{ .folders = try names.Folders.fromEnv(names_arena.allocator(), env) });
    defer worker.deinit();
    try worker.start();

    var fonts: text.Fonts = .{};
    const loaded = try fonts_mod.desktop(&fonts, env);
    var cache: text.GlyphCache = try .init(gpa, .{});
    defer cache.deinit();
    var icons: Icons = try .init(gpa, env);
    defer icons.deinit();
    var app: view.App = .init(gpa);
    defer app.deinit();
    app.icons = &icons;
    app.twelve = words.twelveHours();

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
        .ui = .init(gpa, .{ .fonts = &fonts, .theme = &zui.ui.Theme.dark }),
        .renderer = .{ .fonts = &fonts, .cache = &cache },
        .app = &app,
        .worker = &worker,
        .dark = .init(env),
        .late_fonts = loaded.late,
    };
    defer m.ui.deinit();
    defer m.dark.deinit();
    app.dark = m.dark.dark;
    try m.window.init(&display, .{
        .title = "Watchtower",
        .app_id = "watchtower",
        .size = view.start_size,
        .min_size = view.min_size,
        .decorations = .client,
        .surface = .{ .format = .argb8888 },
    });
    defer m.window.deinit();
    var loop: surface.Loop = .init(&display.conn);
    m.worker_slot = try loop.add(worker.ready.fd, std.os.linux.POLL.IN);
    if (m.dark.fd >= 0) m.dark_slot = try loop.add(m.dark.fd, std.os.linux.POLL.IN);
    try loop.run(&m);
}

test {
    _ = @import("model.zig");
    _ = names;
    _ = words;
    _ = stop;
    _ = read;
    _ = view;
    _ = dark_mod;
    _ = @import("icon_theme.zig");
    _ = @import("icons.zig");
    _ = @import("glow.zig");
    _ = @import("scenes.zig");
}
