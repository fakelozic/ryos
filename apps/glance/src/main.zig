//! glance: a small picture viewer. The window is the picture; everything else is on the keys,
//! the wheel and the pointer, and shows itself only when it is needed.

const std = @import("std");
const zui = @import("zui");
const decode = @import("decode.zig");
const files_mod = @import("files.zig");
const loader_mod = @import("loader.zig");
const recent = @import("shared").recent;
const paint = @import("paint.zig");
const view_mod = @import("view.zig");

const draw = zui.draw;
const text = zui.text;
const surface = zui.surface;
const input = zui.input;
const sys = zui.os.sys;
const Anim = zui.ui.anim.Anim;
const Loaded = loader_mod.Loaded;
const View = view_mod.View;
const ms = std.time.ns_per_ms;

/// Less memory in every thread (see `zui.os.signal_stack_size`).
pub const std_options: std.Options = .{ .enable_segfault_handler = false, .allow_stack_tracing = false, .signal_stack_size = zui.os.signal_stack_size };

const ink: draw.Color = .hex(0x0c0d10);
/// Around the picture in a window: glass, blurred by the compositor.
const glass = ink.withAlpha(0.62);
/// Around it in fullscreen.
const night: draw.Color = .hex(0x08090b);
const paper: draw.Color = .hex(0xf1f1f3);
const quiet: draw.Color = .hexAlpha(0xf1f1f3, 0.56);

const least_window = [2]f64{ 240, 120 };
const fade_time = 130 * ms;
const zoom_time = 170 * ms;
const caption_stays = 1500 * ms;
/// How wide the strip at each side is that a click turns the page in.
const side_width = 64;

const WindowButton = zui.ui.window_buttons.Button;

pub const App = struct {
    display: *surface.Display,
    seat: *input.Seat,
    renderer: *text.Renderer,
    fonts: *const text.Fonts,
    files: *const files_mod.Files,
    loader: *loader_mod.Loader,
    bell: usize = 0,
    window: surface.Toplevel = undefined,
    closing: bool = false,
    /// The picture somebody opened, until that is written down, and the folder we were started in.
    opened: ?[]const u8 = null,
    started_in: []const u8 = "/",
    env: zui.os.Environ = .empty,
    drawn: bool = false,
    /// The window edge under the pointer (`xdg_toplevel.ResizeEdge`), or 0.
    edge: u32 = 0,
    /// The window's round corners, its blur and its resizing edges.
    chrome: surface.Chrome = .{},
    /// Lookups of the desktop's fonts that were too slow to wait for, still running.
    late: text.desktop.Late = .{},

    // The picture.
    /// The one on the screen, and the one asked for.
    shown: usize = 0,
    want: usize = 0,
    heading: isize = 1,
    pic: ?Loaded = null,
    failed: ?decode.Error = null,
    spare: ?loader_mod.Result = null,
    still: usize = 0,
    still_until: u64 = 0,

    // Where it is.
    view: View = .{},
    from: View = .{},
    zoom: Anim = .at(1),
    fitted: bool = true,
    /// Until then it is drawn fast; afterwards once more, sharp.
    moving_until: u64 = 0,

    // What is drawn.
    size: [2]usize = .{ 0, 0 },
    scale: draw.Scale = .one,
    base: []u32 = &.{},
    base_is: enum { stale, rough, sharp } = .stale,
    old: []u32 = &.{},
    fade: Anim = .at(1),
    /// Whether the picture was last drawn over the whole window, opaque (`drawBase`).
    solid: bool = false,

    // What lies over it.
    caption: Anim = .at(0),
    caption_until: u64 = 0,
    sides: [2]Anim = .{ .at(0), .at(0) },
    /// Minimize, maximize and close: there while the pointer moves over the picture. The one it is on is lit.
    own: Anim = .at(0),
    own_lit: ?WindowButton = null,
    own_shown: struct { active: bool = true, maximized: bool = false } = .{},
    own_held: ?WindowButton = null,

    // The pointer, in logical pixels.
    pointer: ?[2]f32 = null,
    pointed: bool = false,
    press: ?struct { at: [2]f32, last: [2]f32, serial: u32, moved: bool = false } = null,
    clicked: u64 = 0,
    clicked_at: [2]f32 = .{ 0, 0 },
    pointer_rests: u64 = 0,

    pub fn handle(app: *App, m: zui.wl.Message) !void {
        _ = try app.display.handle(m);
        if (try app.window.handle(m)) |event| switch (event) {
            .close => app.closing = true,
            else => {},
        };
        if (try app.seat.handle(m)) |event| try app.take(event);
    }

    fn take(app: *App, event: input.Event) !void {
        switch (event) {
            .key => |*e| if (e.down()) try app.key(e),
            .pointer => |*f| try app.point(f),
            .devices => |d| if (d.pointer_left != 0 or d.cancelled) {
                app.pointer = null;
                app.press = null;
                app.hover();
            },
            else => {},
        }
    }

    pub fn key(app: *App, e: *const input.KeyEvent) !void {
        const held = e.state == .repeated;
        if (e.mods.ctrl or e.mods.alt or e.mods.super) {
            if (!held and e.mods.ctrl and (e.isKey(.q) or e.isKey(.w))) app.closing = true;
            // Ctrl with + and - zooms too, as in a browser, and Ctrl+0 fits.
            if (e.mods.ctrl and !e.mods.alt and !e.mods.super) {
                if (zoomKey(e)) |way| return app.zoomBy(if (way == .in) 1.25 else 0.8, .{ 0, 0 }, true);
                if (!held and (e.key == .digit_0 or e.key == .kp_0)) return app.zoomTo(app.fitView(), true);
            }
            return;
        }
        if (zoomKey(e)) |way| return app.zoomBy(if (way == .in) 1.25 else 0.8, .{ 0, 0 }, true);
        switch (e.key) {
            .right, .down, .space, .page_down, .n => app.go(1),
            .left, .up, .backspace, .page_up, .p => app.go(-1),
            .home => app.goTo(0, 1),
            .end => app.goTo(app.files.paths.items.len -| 1, -1),
            else => if (!held) switch (e.key) {
                .digit_0, .kp_0 => app.zoomTo(app.fitView(), true),
                .digit_1, .kp_1 => app.zoomTo(view_mod.zoomAt(app.view, 1, .{ 0, 0 }), false),
                .r => try app.turn(if (e.mods.shift) 3 else 1),
                .f, .f11, .enter => try app.window.setFullscreen(!app.window.states.fullscreen),
                .escape => if (app.window.states.fullscreen) try app.window.setFullscreen(false) else {
                    app.closing = true;
                },
                .q => app.closing = true,
                .i => app.caption_until = if (app.caption_until == std.math.maxInt(u64)) sys.monoNs() else std.math.maxInt(u64),
                else => {},
            },
        }
    }

    fn point(app: *App, f: *const input.Frame) !void {
        const now = sys.monoNs();
        if (f.left != 0) app.edge = 0;
        if (f.surface != 0) app.edge = app.chrome.edgeAt(&app.window, f.x, f.y);
        if (app.edge != 0 and f.pressed(input.pointer.button.left)) {
            app.press = null;
            return app.window.resize(app.seat.id, app.seat.last_press_serial, app.edge);
        }
        if (f.left != 0) app.pointer = null;
        if (f.surface != 0) {
            if (f.entered or f.moved) app.pointer_rests = now + 1800 * ms;
            app.pointer = .{ f.x, f.y };
            // A window that opens under the pointer wasn't pointed at.
            if (f.entered) app.pointed = false else if (f.moved) app.pointed = true;
        }
        if (f.cancelled) app.press = null;
        if (f.scroll.any()) app.wheel(&f.scroll);
        if (f.pressed(input.pointer.button.left)) {
            app.own_held = app.ownUnder(.{ f.x, f.y });
            if (app.own_held == null) app.press = .{ .at = .{ f.x, f.y }, .last = .{ f.x, f.y }, .serial = app.seat.last_press_serial };
        }
        if (f.pressed(input.pointer.button.side) or f.pressed(input.pointer.button.back)) app.go(-1);
        if (f.pressed(input.pointer.button.extra) or f.pressed(input.pointer.button.forward)) app.go(1);
        if (f.moved) if (app.press) |*press| {
            if (!press.moved and @abs(f.x - press.at[0]) + @abs(f.y - press.at[1]) > 4) press.moved = true;
            if (press.moved) {
                if (app.roams()) {
                    const k: f64 = app.scale.factor();
                    var v = app.viewAt(now);
                    v.c[0] -= (f.x - press.last[0]) * k / v.s;
                    v.c[1] -= (f.y - press.last[1]) * k / v.s;
                    app.put(v, now);
                    press.last = .{ f.x, f.y };
                } else if (!app.window.states.fullscreen) {
                    // Nothing to pan: the picture is the handle of its window.
                    try app.window.move(app.seat.id, press.serial);
                    app.press = null;
                }
            }
        };
        if (f.released(input.pointer.button.left) or f.cancelled) {
            const held = app.own_held;
            app.own_held = null;
            if (held) |which| if (!f.cancelled and app.ownUnder(.{ f.x, f.y }) == which) switch (which) {
                .minimize => try app.window.minimize(),
                .maximize => if (app.window.states.fullscreen) try app.window.setFullscreen(false) else try app.window.setMaximized(!app.window.states.maximized),
                .close => app.closing = true,
            };
            if (app.press) |press| if (!press.moved) app.click(press.at, now);
            app.press = null;
        }
        app.hover();
        try app.cursor(now);
    }

    fn click(app: *App, at: [2]f32, now: u64) void {
        if (app.sideAt(at)) |side| return app.go(if (side == 0) -1 else 1);
        const near = @abs(at[0] - app.clicked_at[0]) + @abs(at[1] - app.clicked_at[1]) < 8;
        if (near and now - app.clicked < 350 * ms) {
            app.clicked = 0;
            if (@abs(app.view.s - 1) < 1e-6 and app.fitView().s < 0.999) return app.zoomTo(app.fitView(), true);
            return app.zoomTo(view_mod.zoomAt(app.view, 1, app.fromMiddle(at)), false);
        }
        app.clicked = now;
        app.clicked_at = at;
    }

    fn wheel(app: *App, s: *const input.Scroll) void {
        const at = app.fromMiddle(app.pointer orelse return);
        if (s.steps120[1] != 0) {
            const notches = @as(f64, @floatFromInt(s.steps120[1])) / 120;
            app.zoomBy(std.math.pow(f64, 1.25, -notches), at, true);
        } else if (s.dy != 0) {
            app.zoomBy(@exp(-s.dy * 0.006), at, false);
        }
    }

    /// A logical point as device pixels from the window's middle.
    fn fromMiddle(app: *const App, at: [2]f32) [2]f64 {
        const k: f64 = app.scale.factor();
        return .{ at[0] * k - app.windowSize()[0] / 2, at[1] * k - app.windowSize()[1] / 2 };
    }

    fn windowSize(app: *const App) [2]f64 {
        return .{ @floatFromInt(app.size[0]), @floatFromInt(app.size[1]) };
    }

    fn pictureSize(app: *const App) [2]f64 {
        return if (app.pic) |*p| p.size() else .{ 1, 1 };
    }

    fn fitView(app: *const App) View {
        return view_mod.fit(app.pictureSize(), app.windowSize());
    }

    /// The view right now, partway through a zoom too.
    fn viewAt(app: *const App, at: u64) View {
        return view_mod.between(app.from, app.view, app.zoom.value(at));
    }

    /// Bigger than the window, so there is something to pan.
    fn roams(app: *const App) bool {
        const p = app.pictureSize();
        const w = app.windowSize();
        return app.pic != null and (p[0] * app.view.s > w[0] + 1.5 or p[1] * app.view.s > w[1] + 1.5);
    }

    fn put(app: *App, v: View, at: u64) void {
        app.view = view_mod.clamp(v, app.pictureSize(), app.windowSize());
        app.zoom = .at(1);
        app.fitted = false;
        app.moved(at + 90 * ms);
    }

    fn moved(app: *App, until: u64) void {
        app.moving_until = @max(app.moving_until, until);
        app.base_is = .stale;
        app.window.surface.damageAll();
    }

    fn zoomBy(app: *App, k: f64, at: [2]f64, eased: bool) void {
        if (app.pic == null) return;
        const least = app.fitView().s;
        const s = view_mod.step(app.view.s, k, least);
        if (s == app.view.s) return app.tell();
        const v = view_mod.zoomAt(app.view, s, at);
        if (eased) return app.zoomTo(v, s == least);
        app.put(v, sys.monoNs());
        app.fitted = s == least;
        app.tell();
    }

    fn zoomTo(app: *App, v: View, fitted: bool) void {
        if (app.pic == null) return;
        const at = sys.monoNs();
        app.from = app.viewAt(at);
        app.view = view_mod.clamp(v, app.pictureSize(), app.windowSize());
        app.fitted = fitted;
        app.zoom = .at(0);
        app.zoom.set(1, at, zoom_time);
        app.moved(at + zoom_time);
        app.tell();
        app.hover();
    }

    /// Shows the caption for a moment.
    fn tell(app: *App) void {
        const at = sys.monoNs();
        app.caption.set(1, at, 90 * ms);
        if (app.caption_until != std.math.maxInt(u64)) app.caption_until = at + caption_stays;
        app.damageCaption();
    }

    fn go(app: *App, by: isize) void {
        const n = app.files.paths.items.len;
        if (n < 2) return app.tell();
        const to = @as(isize, @intCast(app.want)) + by;
        // Round the end and on.
        app.goTo(@intCast(@mod(to, @as(isize, @intCast(n)))), by);
    }

    fn goTo(app: *App, index: usize, heading: isize) void {
        if (index >= app.files.paths.items.len) return;
        app.heading = heading;
        app.want = index;
        if (app.spare) |s| if (s.index == index) {
            app.spare = null;
            return app.show(s);
        };
        app.fetch();
    }

    /// The one after `want`, the way they are going.
    fn following(app: *const App) ?usize {
        const n = app.files.paths.items.len;
        if (n < 2) return null;
        const i: usize = @intCast(@mod(@as(isize, @intCast(app.want)) + app.heading, @as(isize, @intCast(n))));
        return if (i == app.want) null else i;
    }

    /// Asks for what isn't here yet. Without a thread everything still works, one at a time.
    fn fetch(app: *App) void {
        var ahead = app.following();
        if (app.spare) |s| {
            // Not the next one any more: its memory goes back now.
            if (ahead == s.index) ahead = null else app.keep(null);
        }
        const want: ?usize = if (app.want == app.shown) null else app.want;
        if (want == null and ahead == null) return;
        app.loader.ask(want, ahead) catch {
            if (want) |w| app.show(.{ .index = w, .loaded = Loaded.open(app.files.paths.items[w], decode.max_pixels) });
        };
    }

    fn arrived(app: *App, r: loader_mod.Result) void {
        // Held down, the key runs ahead of the decoding: show what comes on the way.
        const on_the_way = app.want != app.shown and r.index != app.following();
        if (r.index == app.want and app.want != app.shown or on_the_way) return app.show(r);
        app.keep(r);
    }

    fn keep(app: *App, r: ?loader_mod.Result) void {
        // Asked for twice: once ahead of time, once for real.
        if (r) |new| if (new.index == app.shown) {
            if (new.loaded) |l| {
                var twice = l;
                twice.deinit();
            } else |_| {}
            return;
        };
        if (app.spare) |*s| if (s.loaded) |*l| l.deinit() else |_| {};
        app.spare = r;
    }

    fn show(app: *App, r: loader_mod.Result) void {
        const at = sys.monoNs();
        app.remember(at);
        if (app.pic) |*p| p.deinit();
        app.pic = null;
        app.failed = null;
        app.shown = r.index;
        if (r.loaded) |l| app.pic = l else |err| app.failed = err;
        app.still = 0;
        app.still_until = 0;
        app.view = app.fitView();
        app.zoom = .at(1);
        app.fitted = true;
        app.moving_until = 0;
        app.base_is = .stale;
        app.window.surface.damageAll();
        app.window.setTitle(app.name()) catch {};
        app.tell();
        app.hover();
        app.fetch();
    }

    /// Keeps what is on the screen, to fade from.
    fn remember(app: *App, at: u64) void {
        if (app.base.len == 0 or app.base_is == .stale) return;
        // Still fading from the last one (a key held down): no new fade, just the picture.
        if (app.fade.moving(at)) {
            app.fade = .at(1);
            return;
        }
        if (app.old.len != app.base.len) {
            decode.pages.free(app.old);
            app.old = &.{};
            app.old = decode.pages.alloc(u32, app.base.len) catch return;
        }
        @memcpy(app.old, app.base);
        app.fade = .at(0);
        app.fade.set(1, at, fade_time);
    }

    fn turn(app: *App, quarters: usize) !void {
        if (app.pic == null) return;
        app.remember(sys.monoNs());
        for (0..quarters) |_| app.pic.?.turn() catch |err| {
            app.pic.?.deinit();
            app.pic = null;
            app.failed = err;
            break;
        };
        app.still = 0;
        app.still_until = 0;
        app.view = app.fitView();
        app.zoom = .at(1);
        app.fitted = true;
        app.base_is = .stale;
        app.window.surface.damageAll();
    }

    fn name(app: *const App) []const u8 {
        const paths = app.files.paths.items;
        return if (app.shown < paths.len) files_mod.baseName(paths[app.shown]) else "glance";
    }

    // ── The sides ──

    /// Which side of the window a click there turns the page: 0 left, 1 right.
    fn sideAt(app: *const App, at: [2]f32) ?usize {
        if (app.files.paths.items.len < 2 or app.roams() or app.ownUnder(at) != null) return null;
        const w: f32 = @floatFromInt(app.window.size()[0]);
        const wide = @min(side_width, w / 4);
        return if (at[0] < wide) 0 else if (at[0] >= w - wide) 1 else null;
    }

    fn hover(app: *App) void {
        const at = sys.monoNs();
        const side = if (app.pointed) (if (app.pointer) |p| app.sideAt(p) else null) else null;
        for (&app.sides, 0..) |*a, i| {
            const to: f32 = if (side == i) 1 else 0;
            if (a.to == to) continue;
            a.set(to, at, 120 * ms);
            app.window.surface.damageRect(app.sideRect(i).cover(app.scale, 2));
        }
    }

    // ── The window's own buttons ──

    fn ownAt(app: *const App) zui.ui.WindowButtons {
        return .{ .width = @floatFromInt(app.window.size()[0]) };
    }
    fn ownUnder(app: *const App, at: [2]f32) ?WindowButton {
        return if (app.pointed or app.own.to == 1) app.ownAt().under(at[0], at[1]) else null;
    }
    fn damageOwn(app: *App) void {
        const b = app.ownAt();
        app.window.surface.damageRect((draw.Rect{ .x = b.width - b.room() - 4, .y = 0, .w = b.room() + 4, .h = b.high }).cover(app.scale, 1));
    }
    /// They come with the pointer and go once it rests, but never from under it.
    fn followOwn(app: *App, at: u64) void {
        const lit = if (app.pointer) |p| app.ownUnder(p) else null;
        const to: f32 = if (app.pointer != null and app.pointed and (at < app.pointer_rests or lit != null)) 1 else 0;
        const states = app.window.states;
        const same = app.own_shown.active == states.activated and app.own_shown.maximized == states.maximized;
        if (app.own.to == to and app.own_lit == lit and same) return;
        if (app.own.to != to) app.own.set(to, at, 120 * ms);
        app.own_lit = lit;
        app.own_shown = .{ .active = states.activated, .maximized = states.maximized };
        app.damageOwn();
    }
    fn drawOwn(app: *App, canvas: *draw.Canvas, at: u64) void {
        const k = app.own.value(at);
        if (k > 0.004) ownPlate(canvas, app.ownAt(), k, app.own_lit, app.own_shown.active, app.own_shown.maximized);
    }

    fn sideRect(app: *const App, i: usize) draw.Rect {
        const w: f32 = @floatFromInt(app.window.size()[0]);
        const h: f32 = @floatFromInt(app.window.size()[1]);
        const d = 32;
        return .{ .x = if (i == 0) 14 else w - 14 - d, .y = @round((h - d) / 2), .w = d, .h = d };
    }

    fn cursor(app: *App, at: u64) !void {
        if (app.pointer == null) return;
        const rests = app.window.states.fullscreen and at >= app.pointer_rests;
        const shape: input.Shape = input.Shape.forEdge(app.edge) orelse if (rests) .hidden else if (app.roams()) (if (app.press != null) .grabbing else .grab) else .default;
        _ = try app.seat.setCursor(shape);
    }

    // ── Drawing ──

    /// The one somebody opened, not those beside it: in the list of files used lately, which all programs share.
    fn tellOpened(app: *App, path: []const u8) void {
        const gpa = std.heap.c_allocator;
        const whole = std.fs.path.resolvePosix(gpa, &.{ app.started_in, path }) catch return;
        defer gpa.free(whole);
        recent.add(gpa, app.env, .{ .id = "glance", .exec = "glance" }, &.{whole}, decode.kindOf(path));
    }

    pub fn update(app: *App, loop: *surface.Loop) !void {
        if (app.closing) return loop.stop();
        const at = sys.monoNs();
        // The picture is on the screen: now there is time to write down that it was opened.
        if (app.opened) |path| if (app.drawn) {
            app.opened = null;
            app.tellOpened(path);
        };
        _ = app.late.reap();
        _ = app.window.surface.check(at);
        while (app.seat.repeat(at)) |event| try app.take(event);
        if (app.loader.done.take()) {}
        while (app.loader.take()) |r| app.arrived(r);
        try app.measure();

        if (app.pic) |*p| if (p.picture.frames.len > 1 and app.window.visible()) {
            if (app.still_until == 0) app.still_until = at + stays(&p.picture.frames[0]);
            if (at >= app.still_until) {
                app.still = (app.still + 1) % p.picture.frames.len;
                const f = &p.picture.frames[app.still];
                p.pyramid.set(f.pixels);
                app.still_until = after(app.still_until, at, f);
                app.base_is = .stale;
                app.window.surface.damageAll();
            }
            loop.wakeAt(app.still_until);
        };
        if (app.base_is == .rough) {
            if (at >= app.moving_until and app.press == null) {
                app.base_is = .stale;
                app.window.surface.damageAll();
            } else if (app.press == null) loop.wakeAt(app.moving_until);
        }
        if (app.caption.to == 1) {
            if (at >= app.caption_until and app.failed == null) {
                app.caption.set(0, at, 260 * ms);
                app.damageCaption();
            } else if (app.caption_until != std.math.maxInt(u64) and app.failed == null) loop.wakeAt(app.caption_until);
        } else if (app.caption_until == std.math.maxInt(u64)) app.tell();
        // A key can change what the pointer would do; the same shape again sends nothing.
        try app.cursor(at);
        app.followOwn(at);
        if (app.pointer != null and at < app.pointer_rests) loop.wakeAt(app.pointer_rests);

        // The corners come or go: everything again, cut to the new shape. The opaque region
        // follows the size, the states and the scale too.
        if (try app.chrome.blur(&app.window)) app.window.surface.damageAll();
        try app.chrome.markOpaque(&app.window, app.solid);
        const s = &app.window.surface;
        if (app.zoom.moving(at)) app.base_is = .stale;
        if (app.zoom.moving(at) or app.fade.moving(at)) s.damageAll();
        if (app.caption.moving(at)) app.damageCaption();
        if (app.own.moving(at)) app.damageOwn();
        for (app.sides, 0..) |a, i| if (a.moving(at)) s.damageRect(app.sideRect(i).cover(app.scale, 2));

        if (app.window.wantsFrame()) if (try app.window.begin()) |frame| {
            try app.drawFrame(&frame, at);
            try app.window.present(&frame);
            app.drawn = true;
            // What moved gets one more frame, to land exactly where it is going.
            if (app.zoom.moving(at)) app.moved(at);
            if (app.fade.moving(at)) s.damageAll();
            if (app.caption.moving(at)) app.damageCaption();
            if (app.own.moving(at)) app.damageOwn();
            for (app.sides, 0..) |a, i| if (a.moving(at)) s.damageRect(app.sideRect(i).cover(app.scale, 2));
        };
        loop.wakeAt(app.seat.deadline());
        loop.wakeAt(s.deadline());
    }

    /// Follows the window's size.
    fn measure(app: *App) !void {
        const s = &app.window.surface;
        const b = s.bufferSize() catch return;
        if (b[0] == 0 or b[1] == 0 or (b[0] == app.size[0] and b[1] == app.size[1])) return;
        app.size = .{ b[0], b[1] };
        app.scale = s.wanted();
        decode.pages.free(app.base);
        app.base = &.{};
        app.base = try decode.pages.alloc(u32, app.size[0] * app.size[1]);
        decode.pages.free(app.old);
        app.old = &.{};
        app.fade = .at(1);
        app.zoom = .at(1);
        app.view = if (app.fitted) app.fitView() else view_mod.clamp(app.view, app.pictureSize(), app.windowSize());
        app.base_is = .stale;
        s.damageAll();
    }

    fn drawFrame(app: *App, frame: *const surface.Frame, at: u64) !void {
        const w = @min(frame.width, app.size[0]);
        const h = @min(frame.height, app.size[1]);
        if (app.base_is == .stale) try app.drawBase(at);
        const t = app.fade.value(at);
        const mixing = t < 1 and app.old.len == app.base.len;
        var canvas = frame.canvas();
        for (frame.redraw.items()) |r| {
            const x0: usize = @intCast(@max(r.x0, 0));
            const x1: usize = @min(@as(usize, @intCast(@max(r.x1, 0))), w);
            if (x1 <= x0) continue;
            for (@intCast(@max(r.y0, 0))..@max(@min(@as(usize, @intCast(@max(r.y1, 0))), h), @as(usize, @intCast(@max(r.y0, 0))))) |y| {
                const out = frame.pixels[y * frame.width ..][x0..x1];
                const base = app.base[y * app.size[0] ..][x0..x1];
                if (mixing) paint.mixRow(out, app.old[y * app.size[0] ..][x0..x1], base, @trunc(t * 256)) else @memcpy(out, base);
            }
            canvas.clip = r;
            app.drawSides(&canvas, at);
            app.drawCaption(&canvas, at);
            app.drawOwn(&canvas, at);
        }
        canvas.clip = canvas.whole();
        app.chrome.finish(&app.window, frame.pixels, frame.width, frame.height, frame.scale, frame.redraw.items());
    }

    fn drawBase(app: *App, at: u64) !void {
        const full = app.window.states.fullscreen;
        const around = (if (full) night else glass).premultiplied().pixel();
        var covered = false;
        if (app.pic) |*p| {
            const busy = at < app.moving_until or app.press != null and app.press.?.moved or p.picture.frames.len > 1;
            const square: usize = @max(1, @as(usize, @trunc(@round(app.scale.px(8)))));
            covered = try paint.paint(.{ .pixels = app.base, .w = app.size[0], .h = app.size[1] }, &p.pyramid, app.viewAt(at), if (busy) .rough else .sharp, .{ .around = around, .squares = square });
            app.base_is = if (busy and p.picture.frames.len == 1) .rough else .sharp;
        } else {
            @memset(app.base, around);
            app.base_is = .sharp;
            app.drawTrouble();
        }
        // Nothing behind a window that can't be seen through needs drawing or blurring: all of
        // it, but for the corners cut while it floats (`Chrome.markOpaque`).
        app.solid = (covered or full) and !app.fade.moving(at);
        try app.chrome.markOpaque(&app.window, app.solid);
    }

    fn drawTrouble(app: *App) void {
        var canvas: draw.Canvas = .init(app.base, app.size[0], app.size[1], .argb8888, app.scale);
        const size = app.window.size();
        const w: f32 = @floatFromInt(size[0]);
        const h: f32 = @floatFromInt(size[1]);
        const what = if (app.files.paths.items.len == 0) "No pictures here" else switch (app.failed orelse error.Broken) {
            error.Unreadable => "This file can't be read",
            error.Unsupported => "This kind of picture can't be shown",
            error.Broken => "This picture is damaged",
            error.TooBig => "This picture is too big",
            error.NoDecoder => "The library for this picture is missing",
            error.OutOfMemory => "Not enough memory for this picture",
        };
        const style: text.Style = .{ .face = 0, .size = 14 };
        const wide = @min(text.measure(app.fonts, style, what), w - 32);
        _ = app.renderer.drawText(&canvas, style, (w - wide) / 2, @round(h / 2 - 9), quiet, what, w - 32);
    }

    fn drawSides(app: *App, canvas: *draw.Canvas, at: u64) void {
        for (app.sides, 0..) |a, i| {
            const k = a.value(at);
            if (k <= 0.004) continue;
            const r = app.sideRect(i);
            canvas.box(r, .{ .radius = 7, .fill = ink.withAlpha(0.6 * k) });
            const x: f32 = if (i == 0) 18.5 else 13.5;
            const tip: f32 = if (i == 0) 13 else 19;
            canvas.stroke(r, .{ 32, 32 }, &.{ .{ x, 10.5 }, .{ tip, 16 }, .{ x, 21.5 } }, &.{3}, false, 1.6, paper.withAlpha(0.92 * k));
        }
    }

    const caption_h = 28;
    const name_style: text.Style = .{ .face = 0, .size = 12.5 };
    const data_style: text.Style = .{ .face = 1, .size = 11.5 };

    fn captionData(app: *const App, buf: []u8) []const u8 {
        var out: std.Io.Writer = .fixed(buf);
        const n = app.files.paths.items.len;
        if (n > 1) out.print("{d}/{d}", .{ app.shown + 1, n }) catch {};
        if (app.pic) |*p| {
            out.print("{s}{d}\u{d7}{d}", .{ if (n > 1) "  " else "", p.picture.width, p.picture.height }) catch {};
            if (@abs(app.view.s - 1) > 1e-6) {
                const percent = app.view.s * 100;
                if (percent < 10) out.print("  {d:.1}%", .{percent}) catch {} else out.print("  {d:.0}%", .{percent}) catch {};
            }
        }
        return out.buffered();
    }

    fn damageCaption(app: *App) void {
        const h: f32 = @floatFromInt(app.window.size()[1]);
        const w: f32 = @floatFromInt(app.window.size()[0]);
        const r: draw.Rect = .{ .x = 0, .y = h - caption_h - 16, .w = w, .h = caption_h + 16 };
        app.window.surface.damageRect(r.cover(app.scale, 1));
    }

    fn drawCaption(app: *App, canvas: *draw.Canvas, at: u64) void {
        const k = app.caption.value(at);
        if (k <= 0.004 or app.files.paths.items.len == 0) return;
        const size = app.window.size();
        var buf: [96]u8 = undefined;
        captionPlate(canvas, app.renderer, app.fonts, .{ @floatFromInt(size[0]), @floatFromInt(size[1]) }, app.name(), app.captionData(&buf), k);
    }
};

/// Minimize, maximize and close on a dark plate of their own, readable over every picture, `k` of the way in.
pub fn ownPlate(canvas: *draw.Canvas, where: zui.ui.WindowButtons, k: f32, lit: ?WindowButton, active: bool, maximized: bool) void {
    const first = where.at(.minimize).?;
    const last = where.at(.close).?;
    canvas.box(.{ .x = first.x - 2, .y = first.y - 2, .w = last.right() - first.x + 4, .h = first.h + 4 }, .{ .radius = caption_radius, .fill = ink.withAlpha(0.6 * k) });
    for (std.enums.values(WindowButton)) |which|
        zui.ui.window_buttons.draw(canvas, which, where.at(which).?, .{ .ink = paper.withAlpha(0.92 * k), .lit = paper.withAlpha(k), .plate = paper.withAlpha(0.16 * k), .active = active, .maximized = maximized, .over = if (lit == which) 1 else 0 }) catch {};
}

/// How far the caption sits from the window's left and bottom edges, in logical px.
pub const caption_inset = 10;
/// The radius of the caption's corners: the box's, at zui's G2 exponent; the path (`plate`)
/// rounds its three corners 1.35 times as wide, at exponent 2.9.
pub const caption_radius = 7;

/// Where the caption's plate goes in a window `size` (logical px), `width` wide.
pub fn captionRect(size: [2]f32, width: f32) draw.Rect {
    return .{ .x = caption_inset, .y = size[1] - caption_inset - App.caption_h, .w = width, .h = App.caption_h };
}

/// The room between a floating window's edge and its caption, round the caption's bottom-left
/// corner, in device pixels: along the two sides, the least anywhere round the corner (each
/// point's nearest distance to the window's edge, `draw.corner.clearance`), and at 45°.
pub const CaptionGap = struct { side_x: f64, side_y: f64, least: f64, diagonal: f64 };

/// `CaptionGap` in a window of logical `size` at `scale`, for the plate drawn as a path (`path`:
/// its points placed as `Canvas.path` places them, not snapped) or as a box (snapped, as
/// `Canvas.box` snaps it).
pub fn captionGap(size: [2]u32, scale: draw.Scale, path: bool) CaptionGap {
    const window = (surface.Chrome{}).shapeAt(size, scale);
    const left: f64 = window.cx - window.hw;
    const bottom: f64 = window.cy + window.hh;
    const r = captionRect(.{ @floatFromInt(size[0]), @floatFromInt(size[1]) }, 200);
    const s = scale.factor();
    var least = std.math.inf(f64);
    var inner: draw.canvas.Shape = undefined;
    if (path) {
        // `Canvas.path`'s mapping (zui `canvas.mapping`), for a view the plate's own size.
        const sx = r.w * s / r.w;
        const sy = r.h * s / r.h;
        const ox = r.x * s;
        const oy = r.y * s;
        var points: [64][2]f32 = undefined;
        const n = plate(&points, r.w, r.h, caption_radius, 8);
        // Straight between its points: inside the window, which is convex, a straight line is
        // nearest the edge at one of its ends.
        for (points[0..n]) |p| least = @min(least, draw.corner.clearance(window, ox + p[0] * sx - left, bottom - (oy + p[1] * sy)));
        // Its round corners' points lie on this curve; the one at 45° is one of them.
        inner = .{ .cx = ox + r.w * sx / 2, .cy = oy + r.h * sy / 2, .hw = r.w * sx / 2, .hh = r.h * sy / 2, .r = caption_radius * 1.35 * s, .e = 2.9 };
    } else {
        inner = .init(r.snap(scale), scale.px(caption_radius), draw.g2_exponent);
        // The curve, closely sampled; past it the sides run straight, nearest the window's edge
        // at the curve's ends (as above).
        const steps = 720;
        const ir: f64 = inner.r;
        const ie: f64 = inner.e;
        const su: f64 = (inner.cx - inner.hw) - left;
        const sv: f64 = bottom - (inner.cy + inner.hh);
        for (0..steps + 1) |i| {
            const t = std.math.pi / 2.0 * @as(f64, @floatFromInt(i)) / steps;
            const u = su + ir - ir * std.math.pow(f64, @max(@cos(t), 0), 2 / ie);
            const v = sv + ir - ir * std.math.pow(f64, @max(@sin(t), 0), 2 / ie);
            least = @min(least, draw.corner.clearance(window, u, v));
        }
    }
    const b = draw.corner.band(window, inner, .bottom_left);
    return .{ .side_x = b.side_x, .side_y = b.side_y, .least = least, .diagonal = b.diagonal };
}

/// The caption: the picture's `name` and `data` on a dark plate at the bottom left of a window
/// `size` (logical px), `k` of the way in.
pub fn captionPlate(canvas: *draw.Canvas, renderer: *text.Renderer, fonts: *const text.Fonts, size: [2]f32, name: []const u8, data: []const u8, k: f32) void {
    const w = size[0];
    const data_w = text.measure(fonts, App.data_style, data);
    const gap: f32 = if (data.len > 0) 12 else 0;
    const room = @min(w - 20, 480) - 22 - gap - data_w;
    const name_w = if (room < 40) 0 else @min(text.measure(fonts, App.name_style, name), room);
    const r = captionRect(size, @ceil(22 + name_w + (if (name_w > 0) gap else 0) + data_w));
    // Tight curves, and one corner cut straight.
    var points: [64][2]f32 = undefined;
    const n = plate(&points, r.w, r.h, caption_radius, 8);
    // The canvas's scale, the one this frame is drawn at: `App.scale` is only taken when the
    // buffer's size changes, so it lags a new scale that keeps the buffer the same size.
    if (canvas.scale.px(r.w) < 508) {
        canvas.path(r, .{ r.w, r.h }, points[0..n], &.{@intCast(n)}, ink.withAlpha(0.74 * k));
    } else canvas.box(r, .{ .radius = caption_radius, .fill = ink.withAlpha(0.74 * k) });
    var x = r.x + 11;
    if (name_w > 0) {
        _ = renderer.drawText(canvas, App.name_style, x, r.y + 6, paper.withAlpha(k), name, name_w + 0.5);
        x += name_w + gap;
    }
    _ = renderer.drawText(canvas, App.data_style, x, r.y + 7, paper.withAlpha(0.6 * k), data, null);
}

/// Which way key `e` zooms, if it is a zoom key: the keypad's + and -, and the keys that type + and
/// - in the person's layout (a German or Spanish + key, the Swedish + key where US has -). `=`
/// zooms in too when it is typed without Shift, for layouts where + needs Shift (US, French);
/// German Shift+0 types `=` and stays fit. Without a keysym (no libxkbcommon, or no keymap) the
/// keys go by their US positions, as `=` and `-`. Digits are left to their positions, so 0 and 1
/// keep working where they need Shift (French); on a layout whose 1 key types + (Czech), that
/// key zooms and Shift+1 is 100 %. Ghostty also binds both `=` and `+`
/// (`src/config/Config.zig`, for German keyboards).
pub fn zoomKey(e: *const input.KeyEvent) ?enum { in, out } {
    switch (e.key) {
        .kp_plus => return .in,
        .kp_minus => return .out,
        else => {},
    }
    if (e.sym == input.keys.keysym.none) return switch (e.key) {
        .equal => .in,
        .minus => .out,
        else => null,
    };
    return switch (e.sym) {
        '+', kp_add => .in,
        '-', kp_subtract => .out,
        '=' => if (e.mods.shift) null else .in,
        // Shift and the US minus key (`_`): zoomed out before glance read keysyms, and still does.
        '_' => if (e.key == .minus) .out else null,
        else => null,
    };
}

/// `XK_KP_Add`, `XK_KP_Subtract`: the keypad's signs on any key that types them.
const kp_add: input.Keysym = 0xffab;
const kp_subtract: input.Keysym = 0xffad;

/// A rectangle with three round corners and the top right one cut straight.
pub fn plate(out: *[64][2]f32, w: f32, h: f32, radius: f32, cut: f32) usize {
    const steps = 12;
    out[0] = .{ w - cut, 0 };
    out[1] = .{ w, cut };
    var n: usize = 2;
    // Bottom right, bottom left, top left; a superellipse like zui's boxes, so they match.
    const corners = [3][4]f32{ .{ w, h, 1, 1 }, .{ 0, h, -1, 1 }, .{ 0, 0, -1, -1 } };
    const r = radius * 1.35;
    for (corners, 0..) |c, i| {
        for (0..steps + 1) |j| {
            const a = std.math.pi / 2.0 * @as(f32, @floatFromInt(j)) / steps;
            // Around the rectangle the corners alternate which axis they start on.
            // The cosine of a right angle comes out a hair below 0, which has no power.
            const u = @max(if (i == 1) @sin(a) else @cos(a), 0);
            const v = @max(if (i == 1) @cos(a) else @sin(a), 0);
            const e = 2.0 / 2.9;
            out[n] = .{ c[0] - c[2] * r * (1 - std.math.pow(f32, u, e)), c[1] - c[3] * r * (1 - std.math.pow(f32, v, e)) };
            n += 1;
        }
    }
    return n;
}

/// The window for a picture: exactly its size, or as much of the screen as still looks like a
/// window. In logical pixels.
fn windowFor(display: *surface.Display, pic: ?*const Loaded) [2]u32 {
    var screen = [2]f64{ 1280, 720 };
    var scale: f64 = 1;
    const outputs = display.outputs();
    if (outputs.len > 0 and outputs[0].width > 0 and outputs[0].height > 0) {
        const o = outputs[0];
        screen = .{ @floatFromInt(o.width), @floatFromInt(o.height) };
        const long: f64 = @floatFromInt(@max(o.mode[0], o.mode[1]));
        if (long > 0) scale = @max(long / @max(screen[0], screen[1]), 0.5);
    }
    const p = if (pic) |l| l.size() else return .{ 420, 260 };
    const natural = [2]f64{ p[0] / scale, p[1] / scale };
    const k = @min(1, screen[0] * 0.8 / natural[0], screen[1] * 0.84 / natural[1]);
    var out: [2]u32 = undefined;
    for (&out, 0..) |*o, i| o.* = @trunc(@round(@max(natural[i] * k, @min(least_window[i], screen[i]))));
    return out;
}

pub fn main(init: std.process.Init.Minimal) !void {
    const gpa = std.heap.c_allocator;
    var files: files_mod.Files = .init();
    const a = files.arena.allocator();

    var args: std.ArrayList([:0]const u8) = .empty;
    var it = init.args.iterate();
    _ = it.skip();
    while (it.next()) |arg| try args.append(a, arg);
    const env: zui.os.Environ = .of(init.environ);
    if (args.items.len == 0) {
        const home = env.get("HOME") orelse ".";
        try args.append(a, try std.mem.joinZ(a, "/", &.{ home, "Pictures" }));
    }
    try files.take(args.items);

    const paths = files.paths.items;
    var first: ?decode.Error!Loaded = if (paths.len > 0) Loaded.open(paths[files.first], decode.max_pixels) else null;

    var fonts: text.Fonts = .{};
    const loaded = try text.desktop.load(&fonts, env, &.{ .{}, .{ .kind = .mono } }, text.desktop.limit_ns);
    fonts.emoji = text.desktop.emoji(env);
    var cache: text.GlyphCache = try .init(gpa, .{});
    var renderer: text.Renderer = .{ .fonts = &fonts, .cache = &cache };

    var display: surface.Display = undefined;
    try display.init(env);
    defer display.deinit();
    var seat: input.Seat = undefined;
    // libxkbcommon (loaded with dlopen, if it is there) says which keys type + and -: they
    // aren't where US has them on German, Spanish or Swedish keyboards. Without it, US positions.
    try seat.init(&display.conn, &display.globals, .{ .keymap = .on_focus });
    defer seat.deinit();
    var loader: loader_mod.Loader = try .init(paths);

    var app: App = .{ .display = &display, .seat = &seat, .renderer = &renderer, .fonts = &fonts, .files = &files, .loader = &loader, .late = loaded.late };
    app.shown = files.first;
    app.want = files.first;
    if (first) |*f| {
        if (f.*) |l| app.pic = l else |err| app.failed = err;
    }
    app.env = env;
    var here: [4096]u8 = undefined;
    const length = std.os.linux.getcwd(&here, here.len);
    app.started_in = if (std.os.linux.errno(length) == .SUCCESS and length > 1) here[0 .. length - 1] else "/";
    // Not for a folder: nobody chose the picture it begins with.
    if (app.pic != null) for (args.items) |arg| if (std.mem.eql(u8, arg, paths[files.first])) {
        app.opened = arg;
    };
    try app.window.init(&display, .{
        .title = app.name(),
        .app_id = "glance",
        .size = windowFor(&display, if (app.pic) |*p| p else null),
        .min_size = .{ 120, 90 },
        .decorations = .client,
        .surface = .{ .format = .argb8888 },
    });
    defer app.window.deinit();
    app.tell();

    var loop: surface.Loop = .init(&display.conn);
    app.bell = try loop.add(loader.done.fd, std.os.linux.POLL.IN);
    app.fetch();
    try @import("shared").ended.by("glance", env, loop.run(&app));
}

test "the caption's plate is whole" {
    var points: [64][2]f32 = undefined;
    for (points[0..plate(&points, 200, 28, 7, 8)]) |p| {
        try std.testing.expect(p[0] >= 0 and p[0] <= 200 and p[1] >= 0 and p[1] <= 28);
    }
}

test "the window's corner comes no nearer the caption than the sides do, and leaves it more at 45°" {
    // Float error only: f32 coordinates of a few thousand device px are good to about 2e-4.
    const tolerance = 1e-3;
    for ([_][2]u32{ .{ 640, 427 }, .{ 641, 427 }, .{ 240, 120 }, .{ 1280, 853 }, .{ 900, 1201 } }) |size| {
        for ([_]draw.Scale{ .one, .{ .per120 = 150 }, .{ .per120 = 180 }, .whole(2) }) |scale| {
            // As `captionPlate` draws it: a path while it is under 508 device px wide, a box
            // past that. Both everywhere, as a window can be any size.
            for ([_]bool{ true, false }) |path| {
                const g = captionGap(size, scale, path);
                // Along the sides the band is the caption's inset. Round its corner it may be
                // wider, never narrower, and at 45° it is at least as wide as either side's.
                const near = g.least - @min(g.side_x, g.side_y);
                const diagonal = g.diagonal - @max(g.side_x, g.side_y);
                const ok = near >= -tolerance and diagonal >= -tolerance;
                if (!ok) std.debug.print("{d}x{d} at {d}, caption {s}: sides {d:.3}, {d:.3}; nearest {d:.4} ({d:.4}), at 45° {d:.4} ({d:.4})\n", .{ size[0], size[1], scale.factor(), if (path) "path" else "box", g.side_x, g.side_y, g.least, near, g.diagonal, diagonal });
                try std.testing.expect(ok);
            }
        }
    }
}

test {
    _ = decode;
    _ = files_mod;
    _ = loader_mod;
    _ = paint;
    _ = view_mod;
    _ = @import("gif.zig");
    _ = @import("exif.zig");
    _ = @import("key_tests.zig");
}

/// How long a picture of a film stays, in ns: past four seconds that is more than a u32 holds.
fn stays(f: *const decode.Frame) u64 {
    return @as(u64, f.delay) * ms;
}

/// When the picture after `f` is due, if `f` was due at `due` and it is `at` now: on time, unless
/// that is already past.
fn after(due: u64, at: u64, f: *const decode.Frame) u64 {
    return @max(due, at -| stays(f)) + stays(f);
}

test "a film whose pictures stay for five seconds each" {
    const pause = "\x21\xf9\x04\x00\xf4\x01\x00\x00";
    const picture = "\x2c\x00\x00\x00\x00\x01\x00\x01\x00\x00\x02\x02\x44\x01\x00";
    var pic = try @import("gif.zig").decode("GIF89a\x01\x00\x01\x00\x80\x00\x00\x00\x00\x00\xff\xff\xff" ++ pause ++ picture ++ pause ++ picture ++ "\x3b");
    defer pic.deinit();
    const f = &pic.frames[1];
    try std.testing.expectEqual(5000, f.delay);
    try std.testing.expectEqual(5000 * ms, stays(f));
    const at = 40_000_000 * ms;
    try std.testing.expectEqual(at + 5000 * ms, after(at, at, f));
    // A little late: the next one is still on time. Very late (it was hidden): from now on.
    try std.testing.expectEqual(at + 5000 * ms, after(at, at + 100 * ms, f));
    try std.testing.expectEqual(at + 60_000 * ms, after(at, at + 60_000 * ms, f));
    // The first that a u32 can't hold, the last it can, and the longest there is.
    for ([_]u32{ 4294, 4295, std.math.maxInt(u32) }) |d| try std.testing.expectEqual(@as(u64, d) * 1_000_000, stays(&.{ .pixels = &.{}, .delay = d }));
}
