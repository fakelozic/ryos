//! Watchtower: what your PC is doing, in plain words and one picture. `read.zig` takes the numbers
//! once a second on a thread of its own, `view.zig` draws them, and this file is the window: its
//! loop, keys, wheel, edges, and the desktop's light or dark colours.

const std = @import("std");
const zui = @import("zui");
const build_options = @import("build_options");
const view = @import("view.zig");
const app_mod = @import("app.zig");
const settings = @import("settings.zig");
const read = @import("read.zig");
const detail = @import("detail.zig");
const facts = @import("facts.zig");
const stop = @import("stop.zig");
const keeper = @import("keeper.zig");
const recorder = @import("recorder.zig");
const csv = @import("csv.zig");
const units = @import("units.zig");
const services = @import("services.zig");
const autostart = @import("autostart.zig");
const startup = @import("startup.zig");
const keeping = @import("keeping.zig");
const words = @import("words.zig");
const names = @import("names.zig");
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
pub const std_options: std.Options = .{ .enable_segfault_handler = false, .allow_stack_tracing = false, .signal_stack_size = zui.os.signal_stack_size };

/// How far one notch of the wheel moves a list.
const wheel_step: f32 = 60;

const Main = struct {
    gpa: std.mem.Allocator,
    env: sys.Environ,
    display: *surface.Display,
    seat: *input.Seat,
    window: surface.Toplevel = undefined,
    ui: Ui,
    renderer: text.Renderer,
    app: *app_mod.App,
    worker: *read.Worker,
    worker_slot: usize = 0,
    /// Reads what the window about one process shows.
    closer: *detail.Worker,
    closer_slot: usize = 0,
    /// What it gives comes in here.
    fresh: detail.Look,
    /// Stops and starts services.
    doer: *units.Doer,
    doer_slot: usize = 0,
    /// Turns the recorder on and off.
    recording: *keeping.Doer,
    recording_slot: usize = 0,
    folders: *const autostart.Folders,
    clipboard: input.Clipboard,
    clipboard_slot: usize = 0,
    /// Pasted from another app, which may take its time.
    pasted: ?input.clipboard.Reading = null,
    paste_slot: ?usize = null,
    desk: zui.dbus.look.Follow,
    desk_slot: ?usize = null,
    late_fonts: text.desktop.Late = .{},
    chrome: surface.Chrome = .{},
    edge: u32 = 0,
    built: [3]u32 = .{ 0, 0, 0 },
    rounded: ?bool = null,
    closing: bool = false,
    /// There was no memory for the last picture.
    undrawn: bool = false,
    /// Held down: the wheel moves sideways.
    shift: bool = false,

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
                if (f.target() == window) {
                    const sideways = m.shift;
                    const dx = notches(f.scroll.steps120[0], f.scroll.dx);
                    const dy = notches(f.scroll.steps120[1], f.scroll.dy);
                    if ((dx != 0 or dy != 0) and m.app.wheel(f.x, f.y, if (sideways) dx + dy else dx, if (sideways) 0 else dy)) m.ui.refresh();
                    if (f.pressed(input.pointer.button.right)) {
                        m.app.rightAt(f.x, f.y);
                    }
                }
                m.feed(event, at);
                // The picture follows the pointer: every place in it shows something else.
                if (f.surface == window) m.ui.refresh();
            },
            else => m.feed(event, at),
        }
    }

    fn notches(steps: i32, smooth: f32) f32 {
        return if (steps != 0) @as(f32, @floatFromInt(steps)) / 120 * wheel_step else smooth;
    }

    fn feed(m: *Main, event: input.Event, at: u64) void {
        var buf: [runner.max_events]zui.ui.Event = undefined;
        for (runner.translate(event, m.window.surface.id, &buf)) |e| _ = m.ui.inputAt(e, at);
    }

    fn key(m: *Main, k: *const input.KeyEvent) void {
        if (k.key == .left_shift or k.key == .right_shift) m.shift = k.down();
        if (k.surface != m.window.surface.id or !k.down()) return;
        const held = k.state == .repeated;
        if (k.mods.super or k.mods.alt) return;
        const app = m.app;
        defer m.ui.refresh();
        if (k.mods.ctrl and !held) {
            if (k.isKey(.q) or k.isKey(.w)) m.closing = true;
            if (k.isKey(.f)) return app.key(.find);
        }
        const free = app.menu == null and app.dialog == null;
        if (app.typing and free) {
            if (k.mods.ctrl and !held) {
                if (k.isKey(.v)) return m.paste();
                if (k.isKey(.c) or k.isKey(.x)) return app.copyPicked(k.isKey(.x));
            }
            if (app.fieldKey(k)) return;
        }
        if (k.mods.ctrl) return;
        const what: app_mod.Key = switch (k.key) {
            .up => .up,
            .down => .down,
            .left => .left,
            .right => .right,
            .page_up => .up_page,
            .page_down => .down_page,
            else => blk: {
                if (held) return;
                break :blk switch (k.key) {
                    .home => .home,
                    .end => .end,
                    .enter, .kp_enter => .enter,
                    .escape => .escape,
                    .delete => .delete,
                    .space => .space,
                    .digit_1, .digit_2, .digit_3, .digit_4, .digit_5 => {
                        const metric: @import("model.zig").Metric = switch (k.key) {
                            .digit_1 => .cpu,
                            .digit_2 => .mem,
                            .digit_3 => .gpu,
                            .digit_4 => .disk,
                            else => .net,
                        };
                        if (free) if (app.page == .overview) app.openDevice(metric) else app.setMetric(metric);
                        return;
                    },
                    else => if (std.mem.eql(u8, k.text(), "/")) .find else if (std.mem.eql(u8, k.text(), "?")) .help else if (k.isKey(.l)) .look else if (k.isKey(.g)) .graph else return,
                };
            },
        };
        app.key(what);
    }

    /// The most bytes looked at; the search takes only the first of them.
    const most_pasted = 1 << 20;

    fn paste(m: *Main) void {
        m.dropPaste();
        switch (m.clipboard.paste(.text, most_pasted) catch .none) {
            .none => {},
            .now => |s| {
                defer m.gpa.free(s);
                m.app.paste(s);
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
        if (m.paste_slot) |i| loop.remove(i);
        m.paste_slot = null;
        const r = if (m.pasted) |*r| r else return;
        // The search was left: nobody waits for it.
        if (m.app.typing) if (r.step(now)) |whole| {
            if (!whole) {
                m.paste_slot = try loop.add(r.fd, std.os.linux.POLL.IN);
                return loop.wakeAt(r.until);
            }
            m.app.paste(r.got.items);
            m.ui.refresh();
        } else |_| {};
        m.dropPaste();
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
            m.app.say(6, "Linux didn’t let System Monitor close {s}.", .{item.name});
        }
        m.ui.refresh();
    }

    /// Holds still, wakes, or gives another priority to whom the person said.
    fn change(m: *Main) void {
        const c = m.app.change orelse return;
        m.app.change = null;
        const item = m.app.model.byId(c.id) orelse return;
        var arena: std.heap.ArenaAllocator = .init(m.gpa);
        defer arena.deinit();
        m.app.changed(c, stop.change(&m.app.model, item, c.what, arena.allocator()) catch return);
        m.ui.refresh();
    }

    /// Passes on what the page "Services" was asked for.
    fn order(m: *Main) void {
        const o = m.app.order_asked orelse return;
        m.app.order_asked = null;
        if (!m.doer.begin(o)) services.served(m.app, .failed, sys.monoNs());
        m.ui.refresh();
    }

    /// Has done what the switch for the recorder asks for, and looks how it is while the menu shows it.
    fn record(m: *Main, loop: *surface.Loop, now: u64) void {
        const s = &m.app.recording;
        if (loop.ready(m.recording_slot) != 0) if (m.recording.take()) |came| {
            s.done(came, now);
            m.ui.refresh();
        };
        const open = if (m.app.menu) |x| x == .more else false;
        // One of an earlier Watchtower is replaced, once.
        if (s.doing == null and m.worker.outdated.swap(false, .acquire)) s.doing = .renew else if (s.next(open, now) == null) {
            if (open and s.doing == null) loop.wakeAt(s.wake());
            return;
        }
        if (!m.recording.begin(s.doing.?)) s.done(.{ .is = s.is, .refused = true }, now);
    }

    pub fn update(m: *Main, loop: *surface.Loop) !void {
        if (m.closing) return loop.stop();
        const now = sys.monoNs();
        if (m.desk_slot) |i| if (loop.ready(i) != 0 and m.desk.again()) {
            m.app.desk = m.desk.now;
            m.ui.refresh();
        };
        if (loop.ready(m.worker_slot) != 0 and m.worker.ready.take()) {
            m.worker.mutex.lock();
            defer m.worker.mutex.unlock();
            // Without memory for it, what is shown stands still for a second.
            if (m.worker.past) |p| {
                m.worker.past = null;
                m.app.begin(p, now) catch {};
            }
            if (m.worker.waits) {
                m.worker.waits = false;
                m.app.take(&m.worker.front, now) catch {};
            }
            m.ui.refresh();
        }
        if (loop.ready(m.closer_slot) != 0 and m.closer.ready.take() and m.closer.take(&m.fresh)) {
            m.app.learn(&m.fresh);
            m.ui.refresh();
        }
        if (loop.ready(m.doer_slot) != 0) if (m.doer.take()) |came| {
            services.served(m.app, came, now);
            m.ui.refresh();
        };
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
        if (s.entered_len > 0) if (m.display.output(s.entered[0])) |o| {
            m.app.screen = .{ @intCast(@max(0, o.mode[0])), @intCast(@max(0, o.mode[1])) };
        };
        // Its buttons are paler while another window is in use.
        const shown: app_mod.Window = .{ .active = m.window.states.activated, .maximized = m.window.states.maximized };
        if (!std.meta.eql(shown, m.app.window)) {
            m.app.window = shown;
            m.ui.refresh();
        }
        const size = m.window.size();
        const fresh = size[0] != m.built[0] or size[1] != m.built[1] or scale.per120 != m.built[2];
        const ready = s.configured and size[0] > 0 and size[1] > 0 and !m.window.states.suspended and !s.waiting();
        if (ready and (fresh or m.ui.needsFrameAt(now))) {
            m.undrawn = false;
            if (m.build(size, scale, now)) |_| {
                m.built = .{ size[0], size[1], scale.per120 };
            } else |e| {
                if (e != error.OutOfMemory) return e;
                // The last picture stays, and it tries again.
                m.undrawn = true;
                m.ui.refresh();
                loop.wakeAt(now + std.time.ns_per_s / 2);
            }
        }
        m.end();
        m.change();
        m.order();
        if (csv.ready(m.app)) {
            csv.save(m.app, m.env);
            m.ui.refresh();
        }
        if (startup.write(m.app, m.folders)) {
            m.app.startup.written = sys.monoNs();
            m.app.again_asked = true;
            m.ui.refresh();
        }
        if (m.app.again_asked) {
            m.app.again_asked = false;
            m.closer.again();
        }
        // Nothing for a window that nobody sees.
        m.closer.want(if (m.window.states.suspended) null else m.app.wants()) catch {};
        if (m.app.clip_asked) {
            m.app.clip_asked = false;
            m.clipboard.copy(.{ .text = m.app.clip.items }, m.seat.lastSerial()) catch m.app.say(4, "It couldn’t be copied.", .{});
        }
        m.record(loop, now);
        if (m.app.settings_changed) {
            m.app.settings_changed = false;
            settings.save(m.env, m.app.settings);
        }
        m.worker.sampler.extras.store(m.app.wantsExtra(), .monotonic);
        if (m.app.unlock_asked) {
            m.app.unlock_asked = false;
            m.worker.unlock();
        }
        const rights = m.worker.sampler.keeper.state.load(.acquire);
        if (rights != m.app.rights) {
            m.app.setRights(rights);
            if (rights == .on) if (m.worker.sampler.keeper.takeNear()) |fd| m.closer.give(fd);
            m.ui.refresh();
        }
        if (m.app.move_asked) {
            m.app.move_asked = false;
            try m.window.move(m.seat.id, m.seat.lastSerial());
        }
        if (m.app.button_asked) |which| {
            m.app.button_asked = null;
            switch (which) {
                .minimize => try m.window.minimize(),
                .maximize => try m.window.setMaximized(!m.window.states.maximized),
                .close => {
                    m.closing = true;
                    return loop.stop();
                },
            }
        }
        s.animate(m.ui.animating);
        if (!m.undrawn and m.window.wantsFrame()) if (try begin(&m.window, loop, now)) |frame| {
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

    /// What the next picture is drawn into. A new size needs a file of its own from Linux, which may
    /// have none to spare: the last picture stays, and it tries again.
    fn begin(window: *surface.Toplevel, loop: *surface.Loop, now: u64) !?surface.Frame {
        return window.begin() catch |e| switch (e) {
            error.Failed, error.WouldBlock, error.Interrupted => {
                loop.wakeAt(now + std.time.ns_per_s / 2);
                return null;
            },
            else => return e,
        };
    }

    fn build(m: *Main, size: [2]u32, scale: draw.Scale, now: u64) !void {
        for (0..m.ui.buildLimit()) |_| {
            m.ui.beginFrame(.{ .size = size, .scale = scale, .now = now });
            view.view(&m.ui, m.app);
            const out = m.ui.endFrame() catch |err| {
                if (err == error.DuplicateId) std.log.err("two things have the id of \"{s}\"", .{m.ui.duplicate()});
                return err;
            };
            m.window.surface.damageChange(&out.change, m.chrome.edges(&m.window));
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
    } else if (std.mem.eql(u8, a, keeper.word)) std.process.exit(keeper.main(gpa, env)) else if (std.mem.eql(u8, a, recorder.word)) std.process.exit(recorder.main(gpa, env));

    var names_arena: std.heap.ArenaAllocator = .init(gpa);
    defer names_arena.deinit();
    var worker: read.Worker = try .init(gpa, .{ .folders = try names.Folders.fromEnv(names_arena.allocator(), env), .home = env.folder("HOME") orelse "/", .desktop = try facts.desktop(env, names_arena.allocator()) });
    defer worker.deinit();
    worker.env = env;
    try worker.start();

    const folders: autostart.Folders = try .fromEnv(names_arena.allocator(), env);
    var closer: detail.Worker = try .init(gpa, .{});
    defer closer.deinit();
    closer.env = env;
    closer.startup = &folders;

    var doer: units.Doer = try .init(gpa, env);
    defer doer.deinit();

    var recording: keeping.Doer = try .init(gpa, env);
    defer recording.deinit();

    const desk: zui.dbus.look.Follow = .init(gpa, env);
    var fonts: text.Fonts = .{};
    const loaded = try fonts_mod.desktop(&fonts, env);
    fonts.emoji = text.desktop.emoji(env);
    var cache: text.GlyphCache = try .init(gpa, .{});
    defer cache.deinit();
    var icons: Icons = try .init(gpa, env);
    defer icons.deinit();
    var app: app_mod.App = try .init(gpa);
    defer app.deinit();
    app.icons = &icons;
    app.settings = settings.load(env);
    app.twelve = @import("shared").when.twelveHours(gpa, env, @import("shared").when.hurry);
    app.me = @intCast(std.os.linux.getpid());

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
        .worker = &worker,
        .closer = &closer,
        .doer = &doer,
        .recording = &recording,
        .folders = &folders,
        .fresh = .{ .arena = .init(gpa) },
        .clipboard = try .init(gpa, &display.conn, &display.globals, seat.id),
        .desk = desk,
        .late_fonts = loaded.late,
    };
    defer m.ui.deinit();
    defer m.clipboard.deinit();
    defer m.dropPaste();
    defer m.fresh.arena.deinit();
    defer m.desk.deinit();
    // Asked for before the fonts were: by now it has come.
    m.desk.settle(zui.dbus.look.limit_ns);
    app.desk = m.desk.now;
    app.ours = m.desk.ours;
    try m.window.init(&display, .{
        .title = "System Monitor",
        .app_id = "watchtower",
        .size = view.start_size,
        .min_size = view.min_size,
        .decorations = .client,
        .surface = .{ .format = .argb8888 },
    });
    defer m.window.deinit();
    var loop: surface.Loop = .init(&display.conn);
    m.worker_slot = try loop.add(worker.ready.fd, std.os.linux.POLL.IN);
    m.closer_slot = try loop.add(closer.ready.fd, std.os.linux.POLL.IN);
    m.doer_slot = try loop.add(doer.ready.fd, std.os.linux.POLL.IN);
    m.recording_slot = try loop.add(recording.ready.fd, std.os.linux.POLL.IN);
    m.clipboard_slot = try loop.add(m.clipboard.fd, std.os.linux.POLL.IN);
    if (m.desk.fd >= 0) m.desk_slot = try loop.add(m.desk.fd, std.os.linux.POLL.IN);
    try @import("shared").ended.by("watchtower", env, loop.run(&m));
}

test "no file to spare for a picture of a new size: the window stays, and draws when there is one" {
    const testing = std.testing;
    const linux = std.os.linux;
    var comp: surface.testing.Compositor = .{};
    var display: surface.Display = undefined;
    try display.initConn(try comp.start());
    defer comp.join() catch {};
    defer display.deinit();
    var window: surface.Toplevel = undefined;
    try window.init(&display, .{ .title = "", .app_id = "", .size = .{ 300, 200 }, .surface = .{ .format = .argb8888 } });
    defer window.deinit();
    try comp.sync(&display.conn);
    while (try display.next()) |msg| {
        _ = try display.handle(msg);
        _ = try window.handle(msg);
    }
    try testing.expect(window.wantsFrame());
    var loop: surface.Loop = .init(&display.conn);
    var was: linux.rlimit = undefined;
    _ = try sys.check(linux.prlimit(0, .NOFILE, null, &was));
    _ = try sys.check(linux.prlimit(0, .NOFILE, &.{ .cur = 0, .max = was.max }, null));
    const none = Main.begin(&window, &loop, 5);
    _ = try sys.check(linux.prlimit(0, .NOFILE, &was, null));
    try testing.expectEqual(null, try none);
    try testing.expect(window.wantsFrame());
    try testing.expect(try Main.begin(&window, &loop, 5) != null);
}

test {
    _ = @import("model.zig");
    _ = names;
    _ = words;
    _ = stop;
    _ = read;
    _ = view;
    _ = @import("icons.zig");
    _ = @import("scenes.zig");
    _ = facts;
    _ = @import("dots.zig");
    _ = @import("net.zig");
    _ = @import("tidy.zig");
    _ = @import("gpu.zig");
    _ = @import("columns.zig");
    _ = @import("detail.zig");
    _ = @import("inspect.zig");
    _ = @import("wire.zig");
    _ = @import("symbols.zig");
    _ = settings;
    _ = keeper;
    _ = recorder;
    _ = @import("past.zig");
    _ = @import("bus_tests.zig");
    _ = @import("board.zig");
    _ = csv;
    _ = units;
    _ = services;
    _ = autostart;
    _ = keeping;
}
