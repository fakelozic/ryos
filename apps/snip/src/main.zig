//! Screenshots. RyOS's window program starts this at the press of a key and hands it the screen as it was then: here the person
//! chooses what of it they want, draws on it, and gets it. Started with a picture that was saved, it is drawn on again.
//!
//!     snip [--answer]     only from the window program: choosing on the frozen screen
//!     snip FILE           drawing on a picture
//!
//! With --answer another app asked for it (over the portal): it gets a line on standard output (`after.zig`), and when it
//! closes that, it doesn't want it any more.

const std = @import("std");
const zui = @import("zui");
const build_options = @import("build_options");
const after_mod = @import("after.zig");
const cut = @import("cut.zig");
const fonts_mod = @import("fonts.zig");
const last = @import("last.zig");
const look = @import("look.zig");
const view = @import("view.zig").view;
const After = after_mod.After;
const App = @import("app.zig").App;
const Hand = @import("hand.zig").Hand;
const Page = @import("page.zig").Page;
const Still = @import("still.zig").Still;
const News = @import("still.zig").News;
const Wanted = @FieldType(News, "wanted");

const text = zui.text;
const draw = zui.draw;
const surface = zui.surface;
const input = zui.input;
const sys = zui.os.sys;
const wl = zui.wl;
const POLL = std.os.linux.POLL;

/// Less memory in every thread (see `zui.os.signal_stack_size`).
pub const std_options: std.Options = .{ .enable_segfault_handler = false, .allow_stack_tracing = false, .signal_stack_size = zui.os.signal_stack_size };

/// A window's own picture that doesn't come: what was seen of it is taken then.
const face_ns = std.time.ns_per_s;
/// The moment itself. Without it there is nothing to show.
const moment_ns = 5 * std.time.ns_per_s;
/// The screen lights up for a picture that was taken at once.
const flash_ms = 220;
/// The most of a paste that is looked at.
const most_pasted = 1 << 16;

/// All that lives while something is on the screen.
const Main = struct {
    gpa: std.mem.Allocator,
    env: sys.Environ,
    display: *surface.Display,
    seat: *input.Seat,
    clip: *input.Clipboard,
    after: *After,
    still: ?*Still,
    app: *App,
    ui: zui.Ui,
    renderer: text.Renderer,
    late_fonts: text.desktop.Late = .{},
    desk: *zui.dbus.look.Follow,
    desk_slot: ?usize = null,
    /// Who asked for it is gone when this is.
    answer_slot: ?usize = null,
    page_slot: ?usize = null,

    /// Over everything where the desktop can do that, else a window as large as the screen.
    on: union(enum) { nothing, layer: surface.LayerSurface, window: surface.Toplevel } = .nothing,
    chrome: surface.Chrome = .{},
    built: [3]u32 = .{ 0, 0, 0 },
    started: u64,

    wanted: ?Wanted = null,
    have: bool = false,
    /// It is taken as soon as the window's own picture is there.
    taking: ?u64 = null,
    flash: ?zui.motion.Track = null,
    /// It goes off the screen once what was drawn can be pasted: a window without the keyboard may not copy.
    saving: bool = false,
    hand: Hand = .{},
    pasted: ?input.clipboard.Reading = null,
    paste_slot: ?usize = null,
    closing: bool = false,

    fn surfaceOf(m: *Main) ?*surface.Surface {
        return switch (m.on) {
            .nothing => null,
            .layer => |*l| &l.surface,
            .window => |*w| &w.surface,
        };
    }
    /// `light`: it only lights up, and the person goes on with what is below.
    fn show(m: *Main, light: bool) !void {
        if (m.display.layer_shell != 0) {
            m.on = .{ .layer = undefined };
            errdefer m.on = .nothing;
            try m.on.layer.init(m.display, .{
                .layer = .overlay,
                .namespace = "screenshot",
                .anchor = .all,
                .exclusive_zone = -1,
                .keyboard = if (light) .none else .exclusive,
                .input = if (light) &.{} else null,
                // Over the frozen screen only what we add to it. A picture out of a file has nothing below it.
                .surface = .{ .format = if (m.app.page == null) .argb8888 else .xrgb8888 },
            });
        } else {
            m.on = .{ .window = undefined };
            errdefer m.on = .nothing;
            try m.on.window.init(m.display, .{ .title = "Screenshots", .app_id = "snip", .size = .{ 1000, 700 }, .decorations = .client, .surface = .{ .format = .xrgb8888 } });
            try m.on.window.setFullscreen(true);
        }
    }
    fn hide(m: *Main) void {
        switch (m.on) {
            .nothing => {},
            .layer => |*l| l.deinit(),
            .window => |*w| w.deinit(),
        }
        m.on = .nothing;
    }

    // ── what comes in ────────────────────────────────────────────────────────────────────────

    pub fn handle(m: *Main, msg: wl.Message) !void {
        _ = try m.display.handle(msg);
        switch (m.on) {
            .nothing => {},
            .layer => |*l| {
                _ = try l.handle(msg);
                if (l.closed) m.closing = true;
            },
            .window => |*w| if (try w.handle(msg)) |event| if (event == .close) {
                m.closing = true;
            },
        }
        if (m.still) |s| if (try s.handle(msg)) |news| try m.hear(s, news);
        if (try m.seat.handle(msg)) |event| try m.take(event);
        try m.after.handle(msg);
    }

    fn hear(m: *Main, s: *Still, news: News) !void {
        switch (news) {
            .wanted => |w| {
                if (!m.have) m.wanted = w else if (!w.at_once and m.app.end == .no) m.app.go(w.way);
            },
            .ready => {
                if (m.have) return;
                m.have = true;
                const w = m.wanted orelse Wanted{ .way = .area, .at_once = false };
                if (s.failed or s.moment.width == 0 or s.moment.height == 0) return m.fails();
                m.app.freeze(&s.moment, w.way);
                if (!w.at_once) return m.show(false);
                s.bring();
                // Without a window it is the whole screen.
                if (w.way == .window and m.app.choose.window == null) m.app.go(.screen);
                m.app.take();
            },
            .face => m.app.stir(),
            .screen => if (s.moment.screen != null) m.app.grounded() else m.fails(),
            .over => m.closing = true,
        }
    }
    fn fails(m: *Main) void {
        m.after.fail();
        m.closing = true;
    }

    fn take(m: *Main, event: input.Event) !void {
        const s = m.surfaceOf() orelse return;
        const app = m.app;
        const at = zui.runner.stamp(event, sys.monoNs());
        app.time = at;
        switch (event) {
            .key => |*k| if (k.surface == s.id and !m.saving) switch (app.key(k)) {
                .other, .nothing => {},
                .paste => m.paste(),
                .copy, .cut => |how| {
                    const f = &app.sketch.field;
                    m.clip.copy(.{ .text = f.picked() }, m.seat.lastSerial()) catch return;
                    if (how == .cut) {
                        f.put(m.gpa, "");
                        app.sketch.typedIn(app);
                    }
                },
            },
            .pointer => |*f| if (f.target() == s.id) m.pointer(f, at),
            .devices => |d| if (d.pointer_left == s.id) {
                if (d.cancelled) m.hand.cancel(app, &m.ui, at);
                m.hand.leave(app, &m.ui, at);
            },
            else => {},
        }
        _ = try m.seat.setCursor(app.cursor());
    }
    fn pointer(m: *Main, f: *const input.pointer.Frame, at: u64) void {
        const app = m.app;
        const button = input.pointer.button;
        if (f.cancelled) m.hand.cancel(app, &m.ui, at);
        if (f.left != 0) return m.hand.leave(app, &m.ui, at);
        if (!m.saving) for (f.buttons()) |b| {
            if (b.code == button.right and b.pressed) m.hand.right(app, &m.ui, b.x, b.y, at);
            if (b.code == button.left) if (b.pressed) m.hand.press(app, &m.ui, b.x, b.y, at) else m.hand.release(app, &m.ui, b.x, b.y, at);
        };
        if (f.entered or f.moved) m.hand.move(app, &m.ui, f.x, f.y, at);
        if (f.scroll.steps120[1] != 0 or f.scroll.dy != 0) app.sketch.wheel(app, f.scroll.steps120[1], f.scroll.dy);
    }

    fn paste(m: *Main) void {
        m.dropPaste();
        switch (m.clip.paste(.text, most_pasted) catch .none) {
            .none => {},
            .now => |s| {
                defer m.gpa.free(s);
                m.pastedText(s);
            },
            .reading => |r| m.pasted = r,
        }
    }
    fn pastedText(m: *Main, s: []const u8) void {
        const app = m.app;
        if (app.sketch.typing == null) return;
        app.sketch.field.paste(m.gpa, s);
        app.sketch.typedIn(app);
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

    // ── what comes of it ─────────────────────────────────────────────────────────────────────

    fn takes(m: *Main, loop: *surface.Loop, now: u64) !void {
        const app = m.app;
        const way = app.choose.way;
        // Somebody was quicker than 14 MB. It goes on when they are there.
        if (app.ground == null) return m.still.?.bring();
        if (m.still) |s| if (way == .window) if (app.choose.window) |i| {
            s.ask(i);
            if (s.moment.faces.items[i] == .asked) {
                m.taking = m.taking orelse now + face_ns;
                if (now < m.taking.?) return loop.wakeAt(m.taking.?);
            }
        };
        app.end = .no;
        // The person went over to something else with a key: that is theirs, and the app gets nothing.
        if (m.after.theirs and (m.wanted.?.way == .colour) != (way == .colour)) {
            after_mod.answer(.cancelled);
            m.after.theirs = false;
        }
        if (app.page == null and way == .colour) {
            m.after.takeColour(cut.colour(app));
            m.closing = true;
            return;
        }
        if (cut.of(app, &m.renderer)) |c| m.after.take(c) else |_| m.after.fail();
        if (app.page != null) {
            m.saving = true;
            return;
        }
        if (!m.ui.motion or !(m.wanted orelse return).at_once) {
            m.closing = true;
            return;
        }
        m.hide();
        // Somebody may press the key again while this one still flashes.
        m.still.?.release();
        m.still = null;
        m.flash = .{ .target = 1, .from = 1 };
        try m.show(true);
    }

    pub fn update(m: *Main, loop: *surface.Loop) !void {
        const now = sys.monoNs();
        const app = m.app;
        app.time = now;
        if (m.answer_slot) |i| if (loop.ready(i) != 0) {
            m.closing = true;
        };
        if (m.desk_slot) |i| if (loop.ready(i) != 0 and m.desk.again()) m.looks();
        if (m.page_slot) |i| if (loop.ready(i) != 0) {
            _ = app.page.?.done.take();
            loop.remove(i);
            m.page_slot = null;
        };
        if (app.page) |p| if (m.on == .nothing and !m.closing) switch (p.state.load(.acquire)) {
            .reads => {},
            .failed => {
                m.after.told = true;
                m.after.say(.{ .title = "Picture not opened", .body = "It is broken, too large, or not a PNG.", .passing = false });
                m.closing = true;
            },
            .ready => {
                app.open(p);
                try m.show(false);
            },
        };
        if (m.still != null and !m.have) {
            if (now >= m.started + moment_ns) m.closing = true;
            loop.wakeAt(m.started + moment_ns);
        }
        if (m.late_fonts.count > 0) _ = m.late_fonts.reap();
        while (m.seat.repeat(now)) |event| try m.take(event);
        try m.pasting(loop, now);
        loop.wakeAt(app.step());
        if (m.still) |s| if (app.choose.way == .window and m.have) if (app.choose.window) |i| s.ask(i);
        switch (app.end) {
            .no => {},
            .leave => m.closing = true,
            .take => if (!m.saving) try m.takes(loop, now),
        }
        try m.after.step(loop, now);
        if (m.saving and m.after.ready()) m.closing = true;
        const end = app.end;
        if (!m.closing) try m.paint(now);
        // That a button on a bar was pressed is only known once it is painted, and maybe nothing else comes that wakes us.
        if (app.end != end) loop.wakeAt(now);
        if (m.closing) return loop.stop();
        if (m.surfaceOf()) |s| loop.wakeAt(s.deadline());
        loop.wakeAt(m.seat.deadline());
        if (m.ui.deadline()) |t| if (t > now) loop.wakeAt(t);
    }

    fn looks(m: *Main) void {
        m.app.pal = .of(m.desk.now);
        m.ui.setMotion(!m.desk.now.still);
        m.app.stir();
    }

    fn paint(m: *Main, now: u64) !void {
        const app = m.app;
        const s = m.surfaceOf() orelse return;
        _ = s.check(now);
        const size = switch (m.on) {
            .nothing => unreachable,
            .layer => |*l| l.size(),
            .window => |*w| w.size(),
        };
        const scale = s.wanted();
        const fresh = size[0] != m.built[0] or size[1] != m.built[1] or scale.per120 != m.built[2];
        if (app.dirty) m.ui.refresh();
        if (s.configured and size[0] > 0 and size[1] > 0 and !s.waiting() and (fresh or m.ui.needsFrameAt(now))) {
            app.sized(.{ @floatFromInt(size[0]), @floatFromInt(size[1]) }, scale.factor());
            for (0..m.ui.buildLimit()) |_| {
                app.dirty = false;
                m.ui.beginFrame(.{ .size = size, .scale = scale, .now = now });
                if (m.flash) |*f| m.flashes(f, size) else view(&m.ui, app);
                const out = try m.ui.endFrame();
                s.damageChange(&out.change, .{});
                if (app.dirty) m.ui.refresh();
                if (!m.ui.needs) break;
            }
            m.built = .{ size[0], size[1], scale.per120 };
        }
        s.animate(m.ui.animating);
        switch (m.on) {
            .nothing => unreachable,
            inline else => |*on| if (on.wantsFrame()) if (try on.begin()) |frame| {
                var canvas = frame.canvas();
                draw.replay(&canvas, &m.ui.list, frame.redraw.items(), .{ .background = .transparent, .text = m.renderer.textRenderer() });
                try on.present(&frame);
                // Now that there is something to see.
                if (m.still) |still| still.bring();
            },
        }
    }
    fn flashes(m: *Main, f: *zui.motion.Track, size: [2]u32) void {
        const ui = &m.ui;
        if (f.target == 1) f.tween(0, flash_ms * std.time.ns_per_ms, look.settle, ui.eventTime()) catch {};
        const much = ui.follow(f).value;
        if (much == 0) m.closing = true;
        ui.column(.{});
        defer ui.end();
        const r: draw.Rect = .{ .x = 0, .y = 0, .w = @floatFromInt(size[0]), .h = @floatFromInt(size[1]) };
        _ = ui.place(r.w, r.h);
        ui.list.box(r, .{ .fill = draw.Color.white.withAlpha(0.3 * much) }, null) catch |e| ui.fail(e);
    }
};

/// Everything that is on the screen, until it is off again.
fn choosing(gpa: std.mem.Allocator, env: sys.Environ, display: *surface.Display, seat: *input.Seat, clip: *input.Clipboard, after: *After, still: ?*Still, page: ?*Page) !void {
    var desk: zui.dbus.look.Follow = .init(gpa, env);
    defer desk.deinit();
    var fonts: text.Fonts = .{};
    const loaded = try fonts_mod.desktop(&fonts, env);
    fonts.emoji = text.desktop.emoji(env);
    var cache: text.GlyphCache = try .init(gpa, .{});
    defer cache.deinit();
    var app: App = .init(gpa, &fonts);
    defer app.deinit();
    last.read(&app, env);
    app.page = page;
    var m: Main = .{
        .gpa = gpa,
        .env = env,
        .display = display,
        .seat = seat,
        .clip = clip,
        .after = after,
        .still = still,
        .app = &app,
        .ui = .init(gpa, .{ .fonts = &fonts, .theme = &zui.ui.Theme.dark }),
        .renderer = .{ .fonts = &fonts, .cache = &cache },
        .late_fonts = loaded.late,
        .desk = &desk,
        .started = sys.monoNs(),
    };
    defer m.ui.deinit();
    defer m.hide();
    defer m.dropPaste();
    desk.settle(zui.dbus.look.limit_ns);
    m.looks();
    var loop: surface.Loop = .init(&display.conn);
    if (desk.fd >= 0) m.desk_slot = try loop.add(desk.fd, POLL.IN);
    if (after.theirs) m.answer_slot = try loop.add(1, 0);
    if (page) |p| m.page_slot = try loop.add(p.done.fd, POLL.IN);
    try after.join(&loop);
    try loop.run(&m);
    last.write(&app, env);
}

/// Nothing is on the screen any more: the picture is saved, pasted, and its message clicked.
const Rest = struct {
    after: *After,
    display: *surface.Display,
    seat: *input.Seat,

    pub fn handle(r: *Rest, msg: wl.Message) !void {
        _ = try r.display.handle(msg);
        _ = try r.seat.handle(msg);
        try r.after.handle(msg);
    }
    pub fn update(r: *Rest, loop: *surface.Loop) !void {
        const now = sys.monoNs();
        try r.after.step(loop, now);
        if (r.after.over(now)) loop.stop();
    }
};

extern "c" fn malloc_trim(keep: usize) c_int;

const usage = "Usage: snip FILE\nDraws on a picture (PNG) and saves it as a new one.\nFor a screenshot press the Print key: RyOS starts this then.\n";

pub fn main(init: std.process.Init.Minimal) !void {
    const gpa = std.heap.c_allocator;
    const env: sys.Environ = .of(init.environ);
    var args = init.args.iterate();
    _ = args.skip();
    var theirs = false;
    var file: ?sys.Path = null;
    while (args.next()) |a| {
        if (std.mem.eql(u8, a, "--version")) return sys.writeAll(1, "snip " ++ build_options.version ++ "\n");
        if (std.mem.eql(u8, a, "--help")) return sys.writeAll(1, usage);
        if (std.mem.eql(u8, a, "--answer")) theirs = true else if (a.len > 0 and a[0] != '-' and file == null) file = try .from(a) else {
            try sys.writeAll(2, usage);
            std.process.exit(2);
        }
    }
    var display: surface.Display = undefined;
    try display.init(env);
    defer display.deinit();
    var seat: input.Seat = undefined;
    try seat.init(&display.conn, &display.globals, .{ .keymap = .on_focus });
    defer seat.deinit();
    var clip: input.Clipboard = try .init(gpa, &display.conn, &display.globals, seat.id);
    defer clip.deinit();
    const done: zui.os.sync.Bell = try .open();
    defer done.close();
    var after: After = .{ .gpa = gpa, .env = env, .clip = &clip, .seat = &seat, .done = done, .theirs = theirs };
    defer after.deinit();
    {
        const page: ?*Page = if (file) |p| try .start(gpa, p, done) else null;
        defer if (page) |p| p.destroy();
        var still: ?Still = if (file == null) try .init(gpa, &display.conn, &display.globals) else null;
        defer if (still) |*s| s.deinit();
        if (page == null and still == null) {
            // The desk is not to wait for us, nor to end us before that was read.
            if (try Still.turnDown(&display.conn, &display.globals)) after.older() else {
                try sys.writeAll(2, usage);
                std.process.exit(2);
            }
        } else try choosing(gpa, env, &display, &seat, &clip, &after, if (still) |*s| s else null, page);
        if (after.theirs and after.job == null and !after.told) after_mod.answer(.cancelled);
    }
    if (after.job == null and !after.told) return;
    _ = malloc_trim(0);
    var rest: Rest = .{ .after = &after, .display = &display, .seat = &seat };
    var loop: surface.Loop = .init(&display.conn);
    try after.join(&loop);
    try loop.run(&rest);
}

test {
    _ = @import("choose.zig");
    _ = @import("ink.zig");
    _ = @import("signs.zig");
    _ = @import("write.zig");
    _ = @import("keep.zig");
    _ = last;
    _ = @import("open.zig");
}
