//! The window: a zui toplevel without a title bar (`chrome.zig`), the seat's keys, typed text
//! and pointer, and the frames. `surface.Loop` drives it: each pass hands out every Wayland
//! message (`handle`), then `update` draws if something changed, then the loop sleeps in `poll`.
//!
//! **Typed text never waits for a frame.** The seat's commits are taken after every message
//! (`handleSeat`) and after every key repeat, and go straight to the editor. Frames only show
//! the result: while the compositor holds frame callbacks back, text still arrives, once each,
//! in order, and the next frame shows all of it.
//!
//! **Nothing runs while idle.** There is no blink timer and no polling: the loop wakes for
//! Wayland messages, a held key's repeat (`Seat.deadline`) and the surface's own deadline.
//!
//! **Drawing.** When the app says something changed, the view is drawn into a draw list again
//! and zui's damage tracker compares it with the last one by element; only what changed is
//! painted into the buffer and sent to the compositor as damage. When the text scrolls, its pixels
//! are moved instead (`Surface.damageChange`).
//!
//! **A frame that fails is skipped, not fatal.** Out of memory while drawing, or a buffer the
//! compositor's memory can't give, skips the frame: the next one draws everything again, retried
//! after `retry_ns` and at any message. Only frames failing for `give_up_ns` end the loop, and
//! then main writes a rescue copy of unsaved changes (`rescue.zig`). A pointer request that
//! fails (cursor shape, move, resize) is dropped. A stop signal (`watchStops`) ends the loop too.
//!
//! `handleDisplay` and `handleSeat` are the two halves of `handle`. The app passes every message
//! to both; tests run the window and the seat on two scripted compositors (each connection
//! numbers its objects from the same start) and route each connection's messages to its half.

const std = @import("std");
const zui = @import("zui");
const Times = @import("Times.zig");
const App = @import("../App.zig");
const chrome = @import("chrome.zig");
const core = @import("core");

const draw = zui.draw;
const text = zui.text;
const surface = zui.surface;
const input = zui.input;
const sys = zui.os.sys;

const Window = @This();

/// The window's size before the compositor says otherwise (PLAN.md §6 measures at 1280×800).
pub const first_size: [2]u32 = .{ 1280, 800 };
/// The smallest size: the status bar and one tab still fit.
pub const least_size: [2]u32 = .{ 420, 280 };
/// After a failed frame, the next try (unless a message comes first).
pub const retry_ns: u64 = 100 * std.time.ns_per_ms;
/// Presses this close in time and place are a double or a triple click (GTK's and Qt's 400 ms).
const multi_ms: u32 = 400;
const multi_px: f32 = 4;
/// Frames failing this long end the loop.
pub const give_up_ns: u64 = 5 * std.time.ns_per_s;

gpa: std.mem.Allocator,
display: *surface.Display,
seat: *input.Seat,
app: *App,
toplevel: surface.Toplevel = undefined,
list: draw.List,
damage: draw.Damage,
renderer: text.Renderer,
/// The logical size and scale (120ths) the list was last drawn for.
built: [3]u32 = .{ 0, 0, 0 },
/// The window edge under the pointer (`xdg_toplevel.ResizeEdge`), or 0.
edge: u32 = 0,
/// Whether the corners were cut in the last frame: when that changes the whole window is drawn
/// again.
rounded: ?bool = null,
/// The cursor shape last asked for.
shape: ?input.cursor.Shape = null,
/// Measuring: when the window was made, when its first frame was presented, how many frames.
started_ns: u64 = 0,
first_frame_ns: ?u64 = null,
frames: u64 = 0,
/// With `FOLIO_TRACE`: when the process started (monotonic ns), to say when the first frame
/// went out.
trace: ?u64 = null,
/// With `FOLIO_TRACE` too.
times: Times = .{},
/// Measuring: keys, commits and keyboard focus the window was given.
keys_seen: u32 = 0,
commits_seen: u32 = 0,
focused: bool = false,
/// Pixels painted (device), over all frames: tests check what a change repaints.
painted: u64 = 0,
/// How many times the view was drawn into the list (`build`): tests check that nothing is built
/// that can't be shown.
builds: u64 = 0,
/// The title the window has (`App.title`), and how often it was set again since the window opened
/// (tests check it is sent only on a change).
titled: [300]u8 = undefined,
titled_len: usize = 0,
retitles: u64 = 0,
/// Since when frames have been failing (monotonic ns), and how many failed in all.
failing_since: ?u64 = null,
failed_frames: u64 = 0,
/// How long frames may fail before the loop ends (tests shorten it).
give_up_after: u64 = give_up_ns,
/// The stop signals' descriptor and its slot in the loop (`watchStops`).
stops: ?struct { fd: sys.fd_t, slot: usize } = null,
/// The stop signal that ended the loop.
stopped_by: ?u32 = null,
/// Tells when the desktop looks different (`watchDesk`).
desk: ?struct { it: *zui.dbus.look.Follow, slot: usize } = null,

/// Tells when a folder or an open file changed (`watchFiles`).
files: ?struct { fd: sys.fd_t, slot: usize } = null,
/// The clipboard, and the text on its way from another app (`useClipboard`).
clip: ?struct { it: *input.Clipboard, loop: *surface.Loop, slot: usize, reading: ?struct { it: input.clipboard.Reading, slot: usize } = null } = null,
/// The last left press, to count the clicks in one place.
last_press: ?struct { time: u32, x: f32, y: f32, count: u8 } = null,
/// The top bar is held: the window moves once the pointer does. At once would take the second press
/// of a double click away from us.
held_bar: ?struct { serial: u32, x: f32, y: f32 } = null,
/// One of the window's own buttons is held down.
held_button: ?zui.ui.window_buttons.Button = null,

pub const Options = struct {
    size: [2]u32 = first_size,
};

/// Makes the window in place (don't move it after). `seat` may live on another connection than
/// `display` (tests).
pub fn init(w: *Window, gpa: std.mem.Allocator, display: *surface.Display, seat: *input.Seat, app: *App, cache: *text.GlyphCache, options: Options) !void {
    w.* = .{
        .gpa = gpa,
        .display = display,
        .seat = seat,
        .app = app,
        .list = .init(gpa),
        .damage = .init(gpa),
        .renderer = .{ .fonts = app.view.fonts, .cache = cache },
        .started_ns = sys.monoNs(),
    };
    errdefer w.list.deinit();
    errdefer w.damage.deinit();
    w.titled_len = app.title(&w.titled).len;
    try w.toplevel.init(display, .{
        .title = w.titled[0..w.titled_len],
        .app_id = "folio",
        .size = options.size,
        .min_size = least_size,
        .decorations = chrome.decorations,
        .surface = .{ .format = .argb8888 },
    });
}

pub fn deinit(w: *Window) void {
    w.dropReading();
    w.app.clip = null;
    w.toplevel.deinit();
    w.damage.deinit();
    w.list.deinit();
}

/// Ends the loop when a stop signal comes: `fd` is from `zui.os.signals.block`.
pub fn watchStops(w: *Window, loop: *surface.Loop, fd: sys.fd_t) !void {
    const slot = try loop.add(fd, std.os.linux.POLL.IN);
    w.stops = .{ .fd = fd, .slot = slot };
}

/// Hears from the desktop how it looks.
pub fn watchDesk(w: *Window, loop: *surface.Loop, desk: *zui.dbus.look.Follow) !void {
    if (desk.fd < 0) return;
    const slot = try loop.add(desk.fd, std.os.linux.POLL.IN);
    w.desk = .{ .it = desk, .slot = slot };
}

/// Hears from the app's watch over folders and files, if it has one.
pub fn watchFiles(w: *Window, loop: *surface.Loop) !void {
    const fd = if (w.app.watch) |watch| watch.fd orelse return else return;
    const slot = try loop.add(fd, std.os.linux.POLL.IN);
    w.files = .{ .fd = fd, .slot = slot };
}

/// Copies to and pastes from `clipboard`, which is on the seat's connection.
pub fn useClipboard(w: *Window, loop: *surface.Loop, clipboard: *input.Clipboard) !void {
    const slot = try loop.add(clipboard.fd, std.os.linux.POLL.IN);
    w.clip = .{ .it = clipboard, .loop = loop, .slot = slot };
    w.app.clip = .{ .ctx = w, .copy = copyText, .paste = pasteText, .drop = dropPaste };
}

fn copyText(ctx: *anyopaque, words: []const u8) anyerror!void {
    const w: *Window = @ptrCast(@alignCast(ctx));
    try w.clip.?.it.copy(.{ .text = words }, w.seat.lastSerial());
}

fn pasteText(ctx: *anyopaque) anyerror!App.Clip.Pasted {
    const w: *Window = @ptrCast(@alignCast(ctx));
    const c = &w.clip.?;
    w.dropReading();
    switch (try c.it.paste(.text, core.disk.max_bytes)) {
        .none => return .none,
        // It is from `gpa`, the app's too.
        .now => |words| return .{ .now = words },
        .reading => |got| {
            var reading = got;
            errdefer reading.deinit();
            const slot = try c.loop.add(reading.fd, std.os.linux.POLL.IN);
            c.reading = .{ .it = reading, .slot = slot };
            return .later;
        },
    }
}

fn dropPaste(ctx: *anyopaque) void {
    const w: *Window = @ptrCast(@alignCast(ctx));
    w.dropReading();
}

fn dropReading(w: *Window) void {
    const c = if (w.clip) |*c| c else return;
    if (c.reading) |*reading| {
        c.loop.remove(reading.slot);
        reading.it.deinit();
        c.reading = null;
    }
}

/// What the clipboard has to do now: bytes for other apps, and the text coming in.
fn stepClipboard(w: *Window, now: u64) void {
    const c = if (w.clip) |*c| c else return;
    c.it.step(now);
    const reading = if (c.reading) |*r| r else return;
    const whole = reading.it.step(now) catch |err| {
        w.dropReading();
        return w.app.pasteFailed(err);
    };
    if (!whole) return c.loop.wakeAt(reading.it.until);
    // What was typed since may paste again, so this one ends first.
    var it = reading.it;
    c.loop.remove(reading.slot);
    c.reading = null;
    defer it.deinit();
    w.app.pasteArrived(it.got.items);
}

/// One Wayland message, on the one connection both the window and the seat use.
pub fn handle(w: *Window, m: zui.wl.Message) !void {
    try w.handleDisplay(m);
    try w.handleSeat(m);
}

/// A message for the display and the window.
pub fn handleDisplay(w: *Window, m: zui.wl.Message) !void {
    _ = try w.display.handle(m);
    if (try w.toplevel.handle(m)) |event| switch (event) {
        .close => w.app.closeAsked(),
        else => {},
    };
}

/// A message for the seat, then the text it committed.
pub fn handleSeat(w: *Window, m: zui.wl.Message) !void {
    if (w.clip) |c| try c.it.handle(m);
    if (try w.seat.handle(m)) |event| try w.take(event);
    w.takeCommits();
}

/// Gives the app every commit waiting, as `Seat.takeCommit` asks: after every message and
/// every repeat, whatever they returned.
fn takeCommits(w: *Window) void {
    while (w.seat.takeCommit()) |c| {
        w.commits_seen += 1;
        if (c.surface == w.toplevel.surface.id) w.app.typed(c.text(), c.serial);
    }
}

fn take(w: *Window, event: input.Event) !void {
    if (w.trace != null) w.times.wake(sys.monoNs());
    switch (event) {
        .key => |*k| {
            w.keys_seen += 1;
            if (w.trace != null) std.debug.print("folio: key {d} {s} on surface {d}\n", .{ @backingInt(k.key), @tagName(k.state), k.surface });
            if (k.surface == w.toplevel.surface.id) w.app.key(k);
        },
        // A request that couldn't be sent is dropped; a lost connection shows on the next read.
        .pointer => |*f| w.pointer(f) catch |err| {
            if (w.trace != null) std.debug.print("folio: pointer request failed: {s}\n", .{@errorName(err)});
        },
        .focus => |f| {
            if (w.trace != null) std.debug.print("folio: keyboard focus {s} surface {d} (window {d})\n", .{ if (f.in) "in" else "out", f.surface, w.toplevel.surface.id });
            if (f.surface == w.toplevel.surface.id) {
                w.focused = f.in;
                if (f.in) w.app.lookAround();
            }
        },
        .keymap => |mode| if (w.trace != null) std.debug.print("folio: keymap: keys read {s}\n", .{@tagName(mode)}),
        else => {},
    }
}

fn pointer(w: *Window, f: *const input.pointer.Frame) !void {
    const window = w.toplevel.surface.id;
    if (f.left == window) {
        w.edge = 0;
        w.held_bar = null;
        w.app.pointAway();
    }
    if (f.surface == window) w.edge = chrome.edgeAt(&w.toplevel, f.x, f.y);
    if (f.target() != window) return;
    // The edges resize before anything inside sees the press.
    for (f.buttons()) |b| {
        if (b.code == input.pointer.button.middle and b.pressed and w.edge == 0) w.app.pressMiddle(b.x, b.y);
        if (b.code == input.pointer.button.right and b.pressed and w.edge == 0) w.app.pressRight(b.x, b.y);
        if (b.code != input.pointer.button.left) continue;
        w.held_bar = null;
        const held = w.held_button;
        w.held_button = null;
        if (!b.pressed) {
            w.app.release();
            if (held) |which| if (w.app.onButton(which, b.x, b.y)) switch (which) {
                .minimize => try w.toplevel.minimize(),
                .maximize => try w.toplevel.setMaximized(!w.toplevel.states.maximized),
                .close => w.app.closeAsked(),
            };
            continue;
        }
        if (w.edge != 0) return w.toplevel.resize(w.seat.id, b.serial, w.edge);
        switch (w.app.press(b.x, b.y, .{ .count = w.clicks(f.time, b.x, b.y), .shift = w.seat.keyboard.mods.shift })) {
            .none => {},
            .move => w.held_bar = .{ .serial = b.serial, .x = b.x, .y = b.y },
            .maximize => try w.toplevel.setMaximized(!w.toplevel.states.maximized),
            .button => |which| w.held_button = which,
        }
    }
    if (f.cancelled) {
        w.held_bar = null;
        w.held_button = null;
        w.app.dropPress();
    }
    if (w.held_bar) |h| if (f.moved and (@abs(f.x - h.x) > multi_px or @abs(f.y - h.y) > multi_px)) {
        w.held_bar = null;
        // The window goes along with the pointer, so the next press is at the same place in it.
        w.last_press = null;
        try w.toplevel.move(w.seat.id, h.serial);
    };
    if (f.moved or f.entered) w.app.pointTo(f.x, f.y);
    if (f.moved) w.app.dragTo(f.x, f.y);
    if (f.surface == window) {
        // The I-beam only where a click places the cursor.
        const want: input.cursor.Shape = chrome.cursor(w.edge) orelse
            if (w.app.placesCursor(f.x, f.y)) .text else if (w.app.opensLink(f.x, f.y)) .pointer else .default;
        if (f.entered or w.shape != want) {
            _ = try w.seat.setCursor(want);
            w.shape = want;
        }
    }
    // Where the wheel turned decides what scrolls (review A12). `x` and `y` are on the window:
    // with one surface, a frame for it is over it (a drag's points may lie outside), and a leave
    // frame, the one other kind, never scrolls.
    const s = f.scroll;
    if (s.steps120[1] != 0 or s.dy != 0) w.app.wheel(f.x, f.y, s.steps120[1], s.dy);
}

/// The how manieth press in one place this is: 1, 2, 3, then 1 again.
fn clicks(w: *Window, time: u32, x: f32, y: f32) u8 {
    var count: u8 = 1;
    if (w.last_press) |l| {
        if (time -% l.time <= multi_ms and @abs(x - l.x) <= multi_px and @abs(y - l.y) <= multi_px and l.count < 3) count = l.count + 1;
    }
    w.last_press = .{ .time = time, .x = x, .y = y, .count = count };
    return count;
}

/// After every pass's messages: a stop signal, key repeats, then a frame if one is due and
/// something changed.
pub fn update(w: *Window, loop: *surface.Loop) !void {
    if (w.stops) |st| if (loop.ready(st.slot) != 0) {
        if (zui.os.signals.take(st.fd)) |sig| {
            w.stopped_by = sig;
            return loop.stop();
        }
    };
    const now = sys.monoNs();
    w.times.wake(now);
    defer w.times.began = 0;
    while (w.seat.repeat(now)) |event| {
        try w.take(event);
        w.takeCommits();
    }
    w.stepClipboard(now);
    if (w.files) |f| if (loop.ready(f.slot) != 0) w.app.watchTold(now);
    if (w.desk) |d| if (loop.ready(d.slot) != 0 and d.it.again()) w.app.follow(d.it.now);
    if (w.app.quit) return loop.stop();
    loop.wakeAt(w.app.tick(now));
    // The connection is lost then; the next read says so.
    w.retitle() catch {};
    const s = &w.toplevel.surface;
    _ = s.check(now);
    w.app.windowIs(w.toplevel.states.activated, w.toplevel.states.maximized);
    if (w.drawFrame()) |_| {
        w.failing_since = null;
    } else |err| {
        const since = w.failing_since orelse now;
        w.failing_since = since;
        w.failed_frames += 1;
        if (w.trace != null) std.debug.print("folio: frame failed: {s}\n", .{@errorName(err)});
        if (now - since >= w.give_up_after) return err;
        // Nothing to undo: the view is still marked changed (`build` clears that last), the
        // damage tracker starts over after a failure, and zui keeps a skipped frame's damage.
        loop.wakeAt(now + retry_ns);
    }
    loop.wakeAt(s.deadline());
    loop.wakeAt(w.seat.deadline());
}

/// Sets the title again when it is another now: another file, or saved or not (review A13). Once a
/// change, not once a key. A request that fails is tried again on the next pass.
fn retitle(w: *Window) !void {
    var buf: [300]u8 = undefined;
    const now = w.app.title(&buf);
    if (std.mem.eql(u8, now, w.titled[0..w.titled_len])) return;
    try w.toplevel.setTitle(now);
    @memcpy(w.titled[0..now.len], now);
    w.titled_len = now.len;
    w.retitles += 1;
}

/// Draws and presents a frame if one is due and something changed.
fn drawFrame(w: *Window) !void {
    const s = &w.toplevel.surface;
    const round = chrome.rounded(&w.toplevel);
    if (w.rounded != round) {
        w.rounded = round;
        s.damageAll();
    }
    // Built only for a frame that can go up now (review A9): till then the app's changes keep
    // (`App.changed`) for the frame the callback brings, and nothing is painted twice.
    if (!w.drawable()) return;
    try w.build();
    if (w.toplevel.wantsFrame()) if (try w.toplevel.begin()) |frame| {
        var canvas = frame.canvas();
        const redraw = frame.redraw.items();
        draw.replay(&canvas, &w.list, redraw, .{ .text = w.renderer.textRenderer() });
        chrome.finish(&w.toplevel, frame.pixels, frame.width, frame.height, frame.scale, redraw);
        for (redraw) |r| w.painted += r.area();
        try w.toplevel.present(&frame);
        if (w.trace != null) w.times.done(sys.monoNs());
        // Clicks now go by this frame (review A10); a failed one leaves the last good layout.
        w.app.presented();
        w.frames += 1;
        if (w.first_frame_ns == null) {
            const at = sys.monoNs();
            w.first_frame_ns = at;
            if (w.trace) |t| std.debug.print("folio: first frame presented {d:.1} ms after start\n", .{@as(f64, @floatFromInt(at - t)) / 1e6});
        }
    };
}

/// Whether a frame could go up now: no frame callback still out (one is out between frames, and
/// stays out while the compositor isn't showing the window) unless a configure must be answered,
/// and not suspended. `Toplevel.wantsFrame` without its "something changed", which only a build
/// can tell.
fn drawable(w: *const Window) bool {
    const t = &w.toplevel;
    if (t.surface.waiting()) return false;
    if (t.states.suspended and !t.surface.must_commit) return false;
    return true;
}

/// Draws the view into the list again when the app changed or the window did, and marks what
/// differs from the last list as damage.
fn build(w: *Window) !void {
    const s = &w.toplevel.surface;
    const size = w.toplevel.size();
    if (!s.configured or size[0] == 0 or size[1] == 0) return;
    const scale = s.wanted();
    const fresh = size[0] != w.built[0] or size[1] != w.built[1] or scale.per120 != w.built[2];
    if (fresh) {
        w.app.scale = scale;
        w.app.resize(@floatFromInt(size[0]), @floatFromInt(size[1]));
        w.damage.invalidate();
        s.damageAll();
    }
    if (!fresh and !w.app.changed) return;
    w.builds += 1;
    try w.app.paint(&w.list);
    const device = try s.bufferSize();
    const change = try w.damage.changes(&w.list, scale, device[0], device[1]);
    s.damageChange(&change, chrome.edges(&w.toplevel));
    // Only now: a failure above leaves the view to be drawn again.
    w.app.changed = false;
    w.app.shown = true;
    w.built = .{ size[0], size[1], scale.per120 };
}

// ── Tests ──

const testing = std.testing;
const test_fonts = @import("../test_fonts.zig");
const p = zui.wl.protocol;

/// The window on one scripted compositor, the seat on another, and an app on a temporary file.
const Rig = struct {
    comp: surface.testing.Compositor = .{},
    display: surface.Display = undefined,
    seat_h: input.testing.Harness = .{},
    keymap: []u8 = &.{},
    fonts: text.Fonts = undefined,
    cache: text.GlyphCache = undefined,
    tmp: testing.TmpDir = undefined,
    app: App = undefined,
    window: Window = undefined,
    loop: surface.Loop = undefined,
    serial: u32 = 100,

    fn start(r: *Rig, bytes: []const u8, frames: surface.testing.Frames) !void {
        return r.startOn(bytes, frames, .{}, .named("C"));
    }

    /// With the keyboard layout `layout` and the Compose sequences of `compose`.
    fn startOn(r: *Rig, bytes: []const u8, frames: surface.testing.Frames, layout: input.testing.RuleNames, compose: input.compose.Source) !void {
        const gpa = testing.allocator;
        r.keymap = try input.testing.keymapNamesOrSkip(gpa, layout);
        errdefer gpa.free(r.keymap);
        r.fonts = test_fonts.fonts();
        r.cache = try .init(gpa, .{});
        errdefer r.cache.deinit();
        r.tmp = testing.tmpDir(.{});
        errdefer r.tmp.cleanup();
        const io = testing.io;
        try r.tmp.dir.writeFile(io, .{ .sub_path = "note.md", .data = bytes });
        const opened = try core.disk.load(io, gpa, r.tmp.dir, "note.md");
        defer gpa.free(opened.bytes);
        try r.app.init(gpa, io, r.tmp.dir, "note.md", opened.bytes, opened.identity, &r.fonts);
        errdefer r.app.deinit();

        r.comp.frames = frames;
        r.comp.toplevel_size = .{ 920, 724 };
        const conn = try r.comp.start();
        try r.display.initConn(conn);
        r.seat_h.comp.keymap = .{ .bytes = r.keymap };
        try r.seat_h.start(.{ .compose = compose });
        try r.window.init(gpa, &r.display, &r.seat_h.seat, &r.app, &r.cache, .{ .size = .{ 920, 724 } });
        r.loop = .init(&r.display.conn);
        // The first configure, then the first frame.
        try r.pump();
        try r.pump();
        // The keyboard and the pointer enter the window.
        try r.seat_h.send(input.testing.Compositor.postKeyboard, .{p.wl_keyboard.Event{ .enter = .{ .serial = r.next(), .surface = r.window.toplevel.surface.id, .keys = .{ .bytes = &.{} } } }});
        try r.pumpSeat();
    }

    fn stop(r: *Rig) void {
        const gpa = testing.allocator;
        r.window.deinit();
        r.seat_h.finish() catch {};
        r.display.deinit();
        r.comp.join() catch {};
        r.app.deinit();
        r.tmp.cleanup();
        r.cache.deinit();
        gpa.free(r.keymap);
    }

    fn next(r: *Rig) u32 {
        r.serial += 1;
        return r.serial;
    }

    /// The window's messages, then one update (no sleeping).
    fn pump(r: *Rig) !void {
        try r.comp.sync(&r.display.conn);
        while (try r.display.conn.next()) |m| try r.window.handleDisplay(m);
        try r.window.update(&r.loop);
        try r.comp.sync(&r.display.conn);
        while (try r.display.conn.next()) |m| try r.window.handleDisplay(m);
    }

    /// The seat's messages, each straight to the window (and its commits to the app).
    fn pumpSeat(r: *Rig) !void {
        while (true) {
            try r.seat_h.comp.sync(&r.seat_h.conn);
            while (try r.seat_h.conn.next()) |m| try r.window.handleSeat(m);
            if (r.seat_h.conn.out_len == 0) break;
        }
    }

    /// Posts a key's press and release (evdev code `code`).
    fn tap(r: *Rig, code: u32) !void {
        const Ev = p.wl_keyboard.Event;
        try r.seat_h.send(input.testing.Compositor.postKeyboard, .{Ev{ .key = .{ .serial = r.next(), .time = 0, .key = code, .state = 1 } }});
        try r.seat_h.send(input.testing.Compositor.postKeyboard, .{Ev{ .key = .{ .serial = r.next(), .time = 0, .key = code, .state = 0 } }});
    }

    /// Holds or lets go of a modifier: sends `modifiers` with the depressed mask.
    fn mods(r: *Rig, depressed: u32) !void {
        try r.seat_h.send(input.testing.Compositor.postKeyboard, .{p.wl_keyboard.Event{ .modifiers = .{ .serial = r.next(), .mods_depressed = depressed, .mods_latched = 0, .mods_locked = 0, .group = 0 } }});
    }

    /// Types `words` (lower-case letters, digits, space, ':' and '!'), one key at a time.
    fn typeAscii(r: *Rig, words: []const u8) !void {
        for (words) |c| {
            const shifted = c == ':' or c == '!';
            if (shifted) try r.mods(shift_mask);
            try r.tap(codeOf(c));
            if (shifted) try r.mods(0);
        }
        try r.pumpSeat();
    }

    fn onDisk(r: *Rig) ![]u8 {
        return r.tmp.dir.readFileAlloc(testing.io, "note.md", testing.allocator, .limited(1 << 20));
    }

    fn docText(r: *Rig) ![]u8 {
        return r.app.tab.doc.copy(testing.allocator, .{ .start = 0, .end = r.app.tab.doc.len() });
    }

    /// The compositor shows exactly the list drawn whole into fresh pixels: whatever was redrawn
    /// in part, or skipped and tried again, adds up to the full view.
    fn expectShownIsWhole(r: *Rig) !void {
        const id = r.window.toplevel.surface.id;
        try r.comp.sync(&r.display.conn);
        const size = r.comp.bufferSize(id).?;
        const w: usize = @intCast(size[0]);
        const h: usize = @intCast(size[1]);
        const full = try testing.allocator.alloc(u32, w * h);
        defer testing.allocator.free(full);
        @memset(full, 0);
        var canvas: draw.Canvas = .init(full, w, h, .argb8888, .whole(1));
        draw.replay(&canvas, &r.window.list, &.{draw.DeviceRect.whole(w, h)}, .{ .text = r.window.renderer.textRenderer() });
        chrome.finish(&r.window.toplevel, full, w, h, .whole(1), &.{draw.DeviceRect.whole(w, h)});
        var differ: usize = 0;
        for (0..h) |y| for (0..w) |x| {
            if (r.comp.pixel(id, x, y).? != full[y * w + x]) differ += 1;
        };
        try testing.expectEqual(@as(usize, 0), differ);
    }
};

/// Mod1 is Shift in the standard keymaps.
const shift_mask: u32 = 1;
const ctrl_mask: u32 = 4;

/// The evdev code of the US key that types `c` (shifted for ':' and '!').
fn codeOf(c: u8) u32 {
    const K = input.keys.Key;
    const key: K = switch (c) {
        'a'...'z' => std.meta.stringToEnum(K, &.{c}).?,
        '0' => .digit_0,
        '1'...'9' => @fromBackingInt(@intCast(@backingInt(K.digit_1) + (c - '1'))),
        ' ' => .space,
        ':' => .semicolon,
        '!' => .digit_1,
        '\n' => .enter,
        0x1b => .escape,
        else => unreachable,
    };
    return @backingInt(key);
}

test "typing through the seat, :w, and the file has exactly the new bytes" {
    var r: Rig = .{};
    try r.start("pines\n", .on_commit);
    defer r.stop();
    try r.typeAscii("i");
    try r.typeAscii("tall ");
    try r.tap(codeOf(0x1b));
    try r.typeAscii(":w");
    try r.tap(codeOf('\n'));
    try r.pumpSeat();
    try r.pump();
    const back = try r.onDisk();
    defer testing.allocator.free(back);
    try testing.expectEqualStrings("tall pines\n", back);
    try testing.expect(!r.app.tab.doc.dirty());
    try testing.expectEqual(@as(usize, 0), r.comp.problem_count);
}

test "a burst over 4 KiB while frame callbacks are held arrives once each, in order (review A2)" {
    var r: Rig = .{};
    try r.start("", .held);
    defer r.stop();
    try r.typeAscii("i");
    const frames_before = r.window.frames;
    const alphabet = "abcdefghijklmnopqrstuvwxyz0123456789 ";
    var expect: std.ArrayList(u8) = .empty;
    defer expect.deinit(testing.allocator);
    // 4,500 keys in batches, with an update after each batch as the loop would do. No frame
    // callback comes, so no frame after the first can be drawn. Each batch types more than one
    // commit holds (`Commit.max`) in one dispatch: text taken only at the update would lose some.
    const Ev = p.wl_keyboard.Event;
    var batch: [1200]Ev = undefined;
    comptime std.debug.assert(batch.len / 2 > input.Commit.max);
    var i: usize = 0;
    while (i < 4500) {
        var n: usize = 0;
        while (n < batch.len and i < 4500) : (i += 1) {
            const c = alphabet[i % alphabet.len];
            batch[n] = .{ .key = .{ .serial = r.next(), .time = 0, .key = codeOf(c), .state = 1 } };
            batch[n + 1] = .{ .key = .{ .serial = r.next(), .time = 0, .key = codeOf(c), .state = 0 } };
            n += 2;
            try expect.append(testing.allocator, c);
        }
        try r.seat_h.send(input.testing.Compositor.keyboardEvents, .{@as([]const Ev, batch[0..n])});
        try r.pumpSeat();
        try r.pump();
    }
    try testing.expect(expect.items.len > 4096);
    const got = try r.docText();
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(expect.items, got);
    // At most the one frame already asked for went out while the callbacks were held.
    try testing.expect(r.window.frames <= frames_before + 1);
    // The callbacks come back: the next frame shows everything.
    try r.comp.send(&r.display.conn, surface.testing.Compositor.sendFrames, .{@as(u32, 0)});
    try r.pump();
    try testing.expect(r.window.frames > frames_before);
}

test "Ctrl chords don't type their letter" {
    var r: Rig = .{};
    try r.start("abc\n", .on_commit);
    defer r.stop();
    try r.typeAscii("i");
    try r.mods(ctrl_mask);
    try r.tap(codeOf('r'));
    try r.tap(codeOf('w'));
    try r.mods(0);
    try r.pumpSeat();
    const got = try r.docText();
    defer testing.allocator.free(got);
    try testing.expectEqualStrings("abc\n", got);
}

test "a click on a wrapped line, and the wheel, go where the drawing says" {
    var r: Rig = .{};
    var long: [400]u8 = undefined;
    for (&long, 0..) |*c, i| c.* = if (i % 6 == 5) ' ' else 'w';
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(testing.allocator);
    try bytes.appendSlice(testing.allocator, "first\n");
    try bytes.appendSlice(testing.allocator, &long);
    try bytes.appendSlice(testing.allocator, "\n");
    for (0..80) |_| try bytes.appendSlice(testing.allocator, "more\n");
    try r.start(bytes.items, .on_commit);
    defer r.stop();
    const v = &r.app.view;
    const l = v.lineLayout(&r.app.tab.doc, 1);
    try testing.expect(l.rows.items.len >= 2);
    // The second row's fourth cluster, by the layout the view draws.
    const row = l.rows.items[1];
    const s = l.pieceOf(row).stops.items[row.first + 3];
    const x = v.gutter.width + s.x - l.rowX(row) + 1;
    // Line 0 is one row; line 1's second row is the third row down.
    const y = v.m.editorTop() + v.top_y + v.m.line_h * 2.5;
    const Ev = p.wl_pointer.Event;
    const id = r.window.toplevel.surface.id;
    const post = input.testing.Compositor.postPointer;
    try r.seat_h.send(post, .{Ev{ .enter = .{ .serial = r.next(), .surface = id, .surface_x = .fromFloat(x), .surface_y = .fromFloat(y) } }});
    try r.seat_h.send(post, .{Ev{ .frame = .{} }});
    try r.seat_h.send(post, .{Ev{ .button = .{ .serial = r.next(), .time = 1, .button = input.pointer.button.left, .state = p.wl_pointer.ButtonState.pressed } }});
    try r.seat_h.send(post, .{Ev{ .frame = .{} }});
    try r.seat_h.send(post, .{Ev{ .button = .{ .serial = r.next(), .time = 2, .button = input.pointer.button.left, .state = p.wl_pointer.ButtonState.released } }});
    try r.seat_h.send(post, .{Ev{ .frame = .{} }});
    try r.pumpSeat();
    const start = r.app.tab.doc.lineRange(1).start;
    try testing.expectEqual(start + l.rowBytes(row)[0] + 3, r.app.tab.ed.cursor);
    // One wheel notch down: three rows, the cursor stays.
    const cursor = r.app.tab.ed.cursor;
    const top_before = v.top_y;
    try r.seat_h.send(post, .{Ev{ .axis_source = .{ .axis_source = p.wl_pointer.AxisSource.wheel } }});
    try r.seat_h.send(post, .{Ev{ .axis_value120 = .{ .axis = p.wl_pointer.Axis.vertical_scroll, .value120 = 120 } }});
    try r.seat_h.send(post, .{Ev{ .axis = .{ .time = 3, .axis = p.wl_pointer.Axis.vertical_scroll, .value = .fromFloat(15) } }});
    try r.seat_h.send(post, .{Ev{ .frame = .{} }});
    try r.pumpSeat();
    try testing.expectEqual(cursor, r.app.tab.ed.cursor);
    try testing.expect(v.top_line > 0 or v.top_y < top_before);
    try r.pump();
}

test "the compositor's close on a dirty document asks when no copy can be kept; Cancel keeps the window" {
    var r: Rig = .{};
    try r.start("abc\n", .on_commit);
    defer r.stop();
    try r.typeAscii("ix");
    try r.comp.send(&r.display.conn, surface.testing.Compositor.askClose, .{});
    try r.pump();
    try testing.expect(r.app.asked() != null and !r.app.quit);
    try r.typeAscii("c");
    try r.pump();
    try testing.expect(r.app.asked() == null and !r.app.quit);
    // The "c" that cancelled typed nothing.
    const got = try r.docText();
    defer testing.allocator.free(got);
    try testing.expectEqualStrings("xabc\n", got);
}

test "a partial redraw paints the same pixels as a full one" {
    var r: Rig = .{};
    try r.start("one\ntwo\nthree\n", .on_commit);
    defer r.stop();
    try r.typeAscii("jl");
    try r.pump();
    try r.expectShownIsWhole();
}

test "a frame that fails is skipped and drawn again, right, on the next try (review A1)" {
    var r: Rig = .{};
    try r.start("one\ntwo\n", .on_commit);
    defer r.stop();
    const gpa = testing.allocator;
    // Drawing runs out of memory: the list can't grow.
    var failing: std.testing.FailingAllocator = .init(gpa, .{ .fail_index = 0 });
    r.window.list.deinit();
    r.window.list = .init(failing.allocator());
    try r.typeAscii("ix");
    const frames = r.window.frames;
    r.loop.deadline = null;
    try r.pump();
    try testing.expectEqual(frames, r.window.frames);
    try testing.expect(r.window.failing_since != null and r.window.failed_frames >= 1);
    try testing.expect(r.app.changed);
    // A retry is asked for, soon.
    try testing.expect(r.loop.deadline.? <= sys.monoNs() + retry_ns);
    // Memory is back: the next try draws, and what is shown is the whole view, right.
    r.window.list.deinit();
    r.window.list = .init(gpa);
    try r.pump();
    try testing.expect(r.window.frames > frames);
    try testing.expect(r.window.failing_since == null);
    try r.expectShownIsWhole();
    // The text typed while frames failed is all there.
    const got = try r.docText();
    defer gpa.free(got);
    try testing.expectEqualStrings("xone\ntwo\n", got);
}

test "a frame whose damage can't be worked out is drawn on the next try (review A1)" {
    var r: Rig = .{};
    try r.start("one\ntwo\n", .on_commit);
    defer r.stop();
    const gpa = testing.allocator;
    var failing: std.testing.FailingAllocator = .init(gpa, .{ .fail_index = 0 });
    r.window.damage.deinit();
    r.window.damage = .init(failing.allocator());
    try r.typeAscii("ix");
    const frames = r.window.frames;
    try r.pump();
    try testing.expectEqual(frames, r.window.frames);
    try testing.expect(r.window.failing_since != null);
    r.window.damage.deinit();
    r.window.damage = .init(gpa);
    try r.pump();
    try testing.expect(r.window.frames > frames);
    // What is shown is the view with the "x" in it.
    try r.expectShownIsWhole();
}

test "frames that keep failing end the loop with the error, for main to rescue the text (review A1)" {
    var r: Rig = .{};
    try r.start("one\n", .on_commit);
    defer r.stop();
    var failing: std.testing.FailingAllocator = .init(testing.allocator, .{ .fail_index = 0 });
    r.window.list.deinit();
    r.window.list = .init(failing.allocator());
    defer {
        r.window.list.deinit();
        r.window.list = .init(testing.allocator);
    }
    r.window.give_up_after = 0;
    try r.typeAscii("ix");
    try testing.expectError(error.OutOfMemory, r.pump());
}

test "a stop signal ends the loop and says which (review A1)" {
    var r: Rig = .{};
    try r.start("one\n", .on_commit);
    defer r.stop();
    const linux = std.os.linux;
    // Blocked in this thread only, and the old mask put back.
    var old: linux.sigset_t = undefined;
    _ = linux.sigprocmask(linux.SIG.BLOCK, null, &old);
    defer _ = linux.sigprocmask(linux.SIG.SETMASK, &old, null);
    const fd = try zui.os.signals.block();
    defer sys.close(fd);
    try r.window.watchStops(&r.loop, fd);
    // Nothing yet: the loop goes on.
    r.loop.wakeAt(sys.monoNs());
    try r.loop.wait();
    try r.window.update(&r.loop);
    try testing.expect(!r.loop.stopped and r.window.stopped_by == null);
    _ = linux.tkill(linux.gettid(), .TERM);
    r.loop.wakeAt(sys.monoNs());
    try r.loop.wait();
    try r.window.update(&r.loop);
    try testing.expect(r.loop.stopped);
    try testing.expectEqual(@as(?u32, @backingInt(linux.SIG.TERM)), r.window.stopped_by);
}

test "a held key repeats at the deadline the window asks for, and stops on release (review A3)" {
    var r: Rig = .{};
    try r.start("\n", .on_commit);
    defer r.stop();
    try r.typeAscii("i");
    const Ev = p.wl_keyboard.Event;
    const post = input.testing.Compositor.postKeyboard;
    // 100 a second after 30 ms, so the test is quick.
    try r.seat_h.send(post, .{Ev{ .repeat_info = .{ .rate = 100, .delay = 30 } }});
    try r.seat_h.send(post, .{Ev{ .key = .{ .serial = r.next(), .time = 0, .key = codeOf('a'), .state = 1 } }});
    try r.pumpSeat();
    r.loop.deadline = null;
    try r.pump();
    try testing.expectEqual(@as(usize, 1), countA(&r));
    // The loop is told when the repeat is due: the press plus the delay, not sooner.
    const now = sys.monoNs();
    const due = r.loop.deadline orelse return error.NoDeadline;
    try testing.expect(due > now and due <= now + 30 * std.time.ns_per_ms);
    // Each wake at the deadline asked for gives one more "a", and asks for the next.
    for (2..7) |n| {
        const at = r.loop.deadline.?;
        const t = sys.monoNs();
        if (at > t) sys.sleepNs(at - t);
        r.loop.deadline = null;
        try r.pump();
        try testing.expectEqual(n, countA(&r));
        // Not by the clock: a busy computer may have taken longer than a repeat to get here.
        try testing.expect(r.loop.deadline.? > at);
    }
    // Let go: no more repeats, and nothing to wake for.
    try r.seat_h.send(post, .{Ev{ .key = .{ .serial = r.next(), .time = 0, .key = codeOf('a'), .state = 0 } }});
    try r.pumpSeat();
    r.loop.deadline = null;
    try r.pump();
    try testing.expectEqual(@as(?u64, null), r.loop.deadline);
    sys.sleepNs(50 * std.time.ns_per_ms);
    try r.pump();
    try testing.expectEqual(@as(usize, 6), countA(&r));
}

fn countA(r: *Rig) usize {
    var n: usize = 0;
    for (0..r.app.tab.doc.len()) |i| n += @intFromBool(r.app.tab.doc.byteAt(i) == 'a');
    return n;
}

test "idle, the loop has nothing to wake for (review A3)" {
    var r: Rig = .{};
    try r.start("one\n", .on_commit);
    defer r.stop();
    try r.typeAscii("jx");
    try r.pump();
    r.loop.deadline = null;
    try r.pump();
    try testing.expectEqual(@as(?u64, null), r.loop.deadline);
}

test "while a frame callback is out, typing builds nothing; the frame it brings shows it all (review A9)" {
    var r: Rig = .{};
    try r.start("one\n", .held);
    defer r.stop();
    const builds = r.window.builds;
    const frames = r.window.frames;
    try testing.expect(r.window.toplevel.surface.waiting());
    for ("iabcdef") |c| {
        try r.typeAscii(&.{c});
        try r.pump();
    }
    try testing.expectEqual(builds, r.window.builds);
    try testing.expectEqual(frames, r.window.frames);
    // Late: the window counts as unseen, and still nothing is built.
    sys.sleepNs(surface.surface.unseen_ns + 50 * std.time.ns_per_ms);
    try r.pump();
    try testing.expect(!r.window.toplevel.surface.seen);
    try r.typeAscii("gh");
    try r.pump();
    try testing.expectEqual(builds, r.window.builds);
    const got = try r.docText();
    defer testing.allocator.free(got);
    try testing.expectEqualStrings("abcdefghone\n", got);
    // The callback comes: one build, one frame, and it shows everything typed.
    try r.comp.send(&r.display.conn, surface.testing.Compositor.sendFrames, .{@as(u32, 0)});
    try r.pump();
    try testing.expectEqual(builds + 1, r.window.builds);
    try testing.expectEqual(frames + 1, r.window.frames);
    try r.expectShownIsWhole();
}

test "a resize while the frame callback is out is drawn at once (review A9)" {
    var r: Rig = .{};
    try r.start("one\n", .held);
    defer r.stop();
    const id = r.window.toplevel.surface.id;
    const builds = r.window.builds;
    try r.typeAscii("ix");
    try r.pump();
    try testing.expectEqual(builds, r.window.builds);
    // A configure must be answered with a frame of its size, callback or not.
    try r.comp.send(&r.display.conn, surface.testing.Compositor.configureToplevel, .{ id, 700, 500 });
    try r.pump();
    try testing.expectEqual(builds + 1, r.window.builds);
    try testing.expectEqual([2]i32{ 700, 500 }, r.comp.bufferSize(id).?);
    try r.expectShownIsWhole();
}

test "a suspended window builds nothing until it comes back (review A9)" {
    var r: Rig = .{};
    try r.start("one\n", .on_commit);
    defer r.stop();
    const id = r.window.toplevel.surface.id;
    const size = r.window.toplevel.size();
    const w: i32 = @intCast(size[0]);
    const h: i32 = @intCast(size[1]);
    try r.comp.sync(&r.display.conn);
    const commits = r.comp.surface(id).?.commits;
    // xdg_toplevel's `suspended` state (9): the compositor shows it nowhere.
    // Resized too: a configure of a new size needs a frame of it, suspended or not (zui answers
    // one that changes nothing with a bare commit by itself).
    r.comp.states[0] = 9;
    r.comp.state_count = 1;
    try r.comp.send(&r.display.conn, surface.testing.Compositor.configureToplevel, .{ id, w - 100, h - 100 });
    try r.pump();
    try r.pump();
    try testing.expect(r.window.toplevel.states.suspended);
    try r.comp.sync(&r.display.conn);
    const st = r.comp.surface(id).?;
    try testing.expectEqual(st.sent_serial, st.acked_serial);
    try testing.expect(st.commits > commits);
    try testing.expectEqual([2]i32{ w - 100, h - 100 }, r.comp.bufferSize(id).?);
    const builds = r.window.builds;
    try r.typeAscii("iabc");
    try r.pump();
    try testing.expectEqual(builds, r.window.builds);
    r.comp.state_count = 0;
    try r.comp.send(&r.display.conn, surface.testing.Compositor.configureToplevel, .{ id, w - 100, h - 100 });
    try r.pump();
    try testing.expect(!r.window.toplevel.states.suspended);
    try testing.expectEqual(builds + 1, r.window.builds);
    try r.expectShownIsWhole();
}

test "a window the compositor stopped drawing doesn't make the loop spin (review A3)" {
    var r: Rig = .{};
    try r.start("one\n", .held);
    defer r.stop();
    // A frame goes out and its callback never comes: the window is hidden or minimised.
    try r.typeAscii("ix");
    try r.pump();
    // Until it is late, the loop wakes when it will be.
    r.loop.deadline = null;
    try r.pump();
    try testing.expect(r.loop.deadline.? > sys.monoNs());
    sys.sleepNs(surface.surface.unseen_ns + 50 * std.time.ns_per_ms);
    // Late now: the window counts as unseen, and the loop sleeps until something happens, never
    // on a deadline already past.
    r.loop.deadline = null;
    try r.pump();
    const now = sys.monoNs();
    if (r.loop.deadline) |d| try testing.expect(d > now);
    try testing.expect(!r.window.toplevel.surface.seen);
}

test "Enter held on the close prompt's Cancel types nothing once it closes, through the seat (review A4)" {
    var r: Rig = .{};
    try r.start("abc\n", .on_commit);
    defer r.stop();
    try r.typeAscii("ix");
    try r.comp.send(&r.display.conn, surface.testing.Compositor.askClose, .{});
    try r.pump();
    try testing.expect(r.app.asked() != null);
    const Ev = p.wl_keyboard.Event;
    const post = input.testing.Compositor.postKeyboard;
    try r.seat_h.send(post, .{Ev{ .repeat_info = .{ .rate = 100, .delay = 30 } }});
    try r.tap(@backingInt(input.keys.Key.up));
    try r.pumpSeat();
    try testing.expect(r.app.asked().? == .cancel);
    // Enter down and held well past the repeat delay.
    try r.seat_h.send(post, .{Ev{ .key = .{ .serial = r.next(), .time = 0, .key = codeOf('\n'), .state = 1 } }});
    try r.pumpSeat();
    try r.pump();
    try testing.expect(r.app.asked() == null and !r.app.quit);
    var repeats: usize = 0;
    for (0..8) |_| {
        const at = r.loop.deadline orelse break;
        const t = sys.monoNs();
        if (at > t) sys.sleepNs(at - t);
        r.loop.deadline = null;
        const keys_before = r.window.keys_seen;
        try r.pump();
        repeats += r.window.keys_seen - keys_before;
    }
    try testing.expect(repeats >= 5);
    const got = try r.docText();
    defer testing.allocator.free(got);
    try testing.expectEqualStrings("xabc\n", got);
    // Let go, then Enter is Enter again.
    try r.seat_h.send(post, .{Ev{ .key = .{ .serial = r.next(), .time = 0, .key = codeOf('\n'), .state = 0 } }});
    try r.tap(codeOf('\n'));
    try r.pumpSeat();
    const after_enter = try r.docText();
    defer testing.allocator.free(after_enter);
    try testing.expectEqualStrings("x\nabc\n", after_enter);
}

test "the pointer is an I-beam only where a click places the cursor: not while a : command is typed (review A5)" {
    var r: Rig = .{};
    try r.start("one\ntwo\n", .on_commit);
    defer r.stop();
    const v = &r.app.view;
    const x = v.gutter.width + 20;
    const y = v.m.editorTop() + v.m.line_h * 0.5;
    const Ev = p.wl_pointer.Event;
    const post = input.testing.Compositor.postPointer;
    const id = r.window.toplevel.surface.id;
    try r.seat_h.send(post, .{Ev{ .enter = .{ .serial = r.next(), .surface = id, .surface_x = .fromFloat(x), .surface_y = .fromFloat(y) } }});
    try r.seat_h.send(post, .{Ev{ .frame = .{} }});
    try r.pumpSeat();
    try testing.expectEqual(input.cursor.Shape.text, r.window.shape.?);
    try r.typeAscii(":");
    try r.seat_h.send(post, .{Ev{ .motion = .{ .time = 1, .surface_x = .fromFloat(x + 1), .surface_y = .fromFloat(y) } }});
    try r.seat_h.send(post, .{Ev{ .frame = .{} }});
    try r.pumpSeat();
    try testing.expectEqual(input.cursor.Shape.default, r.window.shape.?);
    try r.tap(codeOf(0x1b));
    try r.seat_h.send(post, .{Ev{ .motion = .{ .time = 2, .surface_x = .fromFloat(x + 2), .surface_y = .fromFloat(y) } }});
    try r.seat_h.send(post, .{Ev{ .frame = .{} }});
    try r.pumpSeat();
    try testing.expectEqual(input.cursor.Shape.text, r.window.shape.?);
}

/// Clicks the left button at window point (`x`, `y`) through the seat, the pointer already in
/// the window: it moves there, presses and lets go.
fn clickAt(r: *Rig, x: f32, y: f32) !void {
    const Ev = p.wl_pointer.Event;
    const post = input.testing.Compositor.postPointer;
    try r.seat_h.send(post, .{Ev{ .motion = .{ .time = 1, .surface_x = .fromFloat(x), .surface_y = .fromFloat(y) } }});
    try r.seat_h.send(post, .{Ev{ .frame = .{} }});
    try r.seat_h.send(post, .{Ev{ .button = .{ .serial = r.next(), .time = 2, .button = input.pointer.button.left, .state = p.wl_pointer.ButtonState.pressed } }});
    try r.seat_h.send(post, .{Ev{ .frame = .{} }});
    try r.seat_h.send(post, .{Ev{ .button = .{ .serial = r.next(), .time = 3, .button = input.pointer.button.left, .state = p.wl_pointer.ButtonState.released } }});
    try r.seat_h.send(post, .{Ev{ .frame = .{} }});
    try r.pumpSeat();
}

/// One wheel notch per `notches`, down, through the seat.
fn wheelDown(r: *Rig, notches: i32) !void {
    const Ev = p.wl_pointer.Event;
    const post = input.testing.Compositor.postPointer;
    try r.seat_h.send(post, .{Ev{ .axis_source = .{ .axis_source = p.wl_pointer.AxisSource.wheel } }});
    try r.seat_h.send(post, .{Ev{ .axis_value120 = .{ .axis = p.wl_pointer.Axis.vertical_scroll, .value120 = 120 * notches } }});
    try r.seat_h.send(post, .{Ev{ .axis = .{ .time = 4, .axis = p.wl_pointer.Axis.vertical_scroll, .value = .fromFloat(15 * @as(f64, @floatFromInt(notches))) } }});
    try r.seat_h.send(post, .{Ev{ .frame = .{} }});
    try r.pumpSeat();
}

test "a click goes by the frame presented: not a scroll still waiting, nor a frame that failed (review A10)" {
    var r: Rig = .{};
    var bytes: [300 * 5]u8 = undefined;
    for (0..300) |i| _ = try std.fmt.bufPrint(bytes[i * 5 ..][0..5], "L{d:0>3}\n", .{i});
    try r.start(&bytes, .held);
    defer r.stop();
    const gpa = testing.allocator;
    const v = &r.app.view;
    const x = v.gutter.width + 1;
    // The third and the fifth line on screen, as first drawn.
    const y2 = v.m.editorTop() + v.top_y + v.m.line_h * 2.5;
    const y4 = v.m.editorTop() + v.top_y + v.m.line_h * 4.5;
    const line = struct {
        fn of(rig: *Rig) usize {
            return rig.app.tab.doc.lineOf(rig.app.tab.ed.cursor);
        }
    }.of;

    // The pointer comes in at the first click's place.
    const Ev = p.wl_pointer.Event;
    try r.seat_h.send(input.testing.Compositor.postPointer, .{Ev{ .enter = .{ .serial = r.next(), .surface = r.window.toplevel.surface.id, .surface_x = .fromFloat(x), .surface_y = .fromFloat(y2) } }});
    try r.seat_h.send(input.testing.Compositor.postPointer, .{Ev{ .frame = .{} }});
    try r.pumpSeat();

    // The wheel scrolls while the frame callback is out: no frame shows it, so a click means
    // what is still on screen.
    try wheelDown(&r, 10);
    try r.pump();
    try testing.expect(v.top_line > 20);
    try clickAt(&r, x, y2);
    try testing.expectEqual(@as(usize, 2), line(&r));

    // Scrolled again; the callback comes but the frame fails (the list can't grow): still the
    // old frame on screen.
    try wheelDown(&r, 10);
    var failing: std.testing.FailingAllocator = .init(gpa, .{ .fail_index = 0 });
    r.window.list.deinit();
    r.window.list = .init(failing.allocator());
    try r.comp.send(&r.display.conn, surface.testing.Compositor.sendFrames, .{@as(u32, 0)});
    const frames = r.window.frames;
    try r.pump();
    try testing.expectEqual(frames, r.window.frames);
    try clickAt(&r, x, y4);
    try testing.expectEqual(@as(usize, 4), line(&r));

    // Scrolled again, and the frame goes up: the click means what that frame shows.
    r.window.list.deinit();
    r.window.list = .init(gpa);
    try wheelDown(&r, 10);
    try r.pump();
    try testing.expectEqual(frames + 1, r.window.frames);
    const want = r.app.tab.doc.lineOf(v.hit(&r.app.tab.doc, x, y4));
    try testing.expect(want > 20);
    try clickAt(&r, x, y4);
    try testing.expectEqual(want, line(&r));
}

test "the wheel over the top bar scrolls nothing, over the text it does; not once the pointer has gone (review A12)" {
    var r: Rig = .{};
    var bytes: [300 * 5]u8 = undefined;
    for (0..300) |i| _ = try std.fmt.bufPrint(bytes[i * 5 ..][0..5], "L{d:0>3}\n", .{i});
    try r.start(&bytes, .on_commit);
    defer r.stop();
    const v = &r.app.view;
    const Ev = p.wl_pointer.Event;
    const post = input.testing.Compositor.postPointer;
    const id = r.window.toplevel.surface.id;
    const x = v.m.width / 2;
    try r.seat_h.send(post, .{Ev{ .enter = .{ .serial = r.next(), .surface = id, .surface_x = .fromFloat(x), .surface_y = .fromFloat(v.m.bar_h / 2) } }});
    try r.seat_h.send(post, .{Ev{ .frame = .{} }});
    try r.pumpSeat();
    try wheelDown(&r, 3);
    try testing.expectEqual(@as(usize, 0), v.top_line);
    // Over the text.
    try r.seat_h.send(post, .{Ev{ .motion = .{ .time = 1, .surface_x = .fromFloat(x), .surface_y = .fromFloat(v.m.editorTop() + 40) } }});
    try r.seat_h.send(post, .{Ev{ .frame = .{} }});
    try r.pumpSeat();
    try wheelDown(&r, 3);
    const moved = v.top_line;
    try testing.expect(moved > 0);
    // Drawn, so the press below goes by this place (review A10).
    try r.pump();
    // A press held here, then the pointer leaves: a wheel then isn't over the text (its place
    // would be on another surface).
    try r.seat_h.send(post, .{Ev{ .button = .{ .serial = r.next(), .time = 2, .button = input.pointer.button.left, .state = p.wl_pointer.ButtonState.pressed } }});
    try r.seat_h.send(post, .{Ev{ .frame = .{} }});
    try r.seat_h.send(post, .{Ev{ .leave = .{ .serial = r.next(), .surface = id } }});
    try r.seat_h.send(post, .{Ev{ .frame = .{} }});
    try r.pumpSeat();
    try wheelDown(&r, 3);
    try testing.expectEqual(moved, v.top_line);
}

test "the title is set again when the text becomes unsaved or saved, not on every key (review A13)" {
    var r: Rig = .{};
    try r.start("abc\n", .on_commit);
    defer r.stop();
    try testing.expectEqual(0, r.window.retitles);
    try r.pump();
    try testing.expectEqual(0, r.window.retitles);
    try r.typeAscii("ix");
    try r.pump();
    try testing.expectEqual(1, r.window.retitles);
    try testing.expectEqualStrings("note.md * \u{2014} Text Editor", r.window.titled[0..r.window.titled_len]);
    try r.typeAscii("yz");
    try r.pump();
    try testing.expectEqual(1, r.window.retitles);
    // Escape, :w, Enter: saved.
    try r.tap(1);
    try r.typeAscii(":w");
    try r.tap(28);
    try r.pumpSeat();
    try r.pump();
    try testing.expect(!r.app.tab.doc.dirty());
    try testing.expectEqual(2, r.window.retitles);
    try testing.expectEqualStrings("note.md \u{2014} Text Editor", r.window.titled[0..r.window.titled_len]);
    // Undo: unsaved again.
    try r.typeAscii("u");
    try r.pump();
    try testing.expectEqual(3, r.window.retitles);
    try testing.expectEqualStrings("note.md * \u{2014} Text Editor", r.window.titled[0..r.window.titled_len]);
}

test "the clipboard over the wire: another app's text comes in pieces while typing goes on, and ours goes out" {
    var r: Rig = .{};
    try r.start("[]\n", .on_commit);
    defer r.stop();
    const gpa = testing.allocator;
    const C = input.testing.Compositor;
    var clipboard: input.Clipboard = try .init(gpa, &r.seat_h.conn, &r.seat_h.globals, r.seat_h.seat.id);
    defer clipboard.deinit();
    try r.window.useClipboard(&r.loop, &clipboard);
    defer {
        r.window.dropReading();
        r.window.clip = null;
        r.app.clip = null;
    }
    try r.pumpSeat();
    try r.seat_h.send(C.offerSelection, .{&[_][]const u8{"text/plain;charset=utf-8"}});
    try r.pumpSeat();
    try r.typeAscii("a");
    try r.mods(ctrl_mask);
    try r.tap(codeOf('v'));
    try r.mods(0);
    try r.pumpSeat();
    try testing.expect(r.app.waiting != null);
    try r.seat_h.comp.sync(&r.seat_h.conn);
    const other = r.seat_h.comp.takeAsked() orelse return error.NothingAsked;
    try sys.writeAll(other, "from ");
    try r.typeAscii("xy");
    try r.pump();
    try testing.expect(r.app.waiting != null);
    try sys.writeAll(other, "afar ");
    sys.close(other);
    try r.pump();
    try testing.expect(r.app.waiting == null);
    const got = try r.docText();
    defer gpa.free(got);
    try testing.expectEqualStrings("[from afar xy]\n", got);
    // Copied here, another app reads it.
    try r.tap(codeOf(0x1b));
    try r.pumpSeat();
    r.app.typed("\"+yy", 0);
    var ends: [2]sys.fd_t = undefined;
    _ = try sys.check(std.os.linux.pipe2(&ends, .{ .CLOEXEC = true }));
    defer sys.close(ends[0]);
    try r.seat_h.send(C.askSource, .{ "text/plain;charset=utf-8", ends[1] });
    try r.pumpSeat();
    try r.pump();
    var buf: [64]u8 = undefined;
    try testing.expectEqualStrings("[from afar xy]\n", buf[0..try sys.read(ends[0], &buf)]);
}

test "a drag through the seat selects, and a double click takes a word" {
    var r: Rig = .{};
    try r.start("one two three\nfour\n", .on_commit);
    defer r.stop();
    const v = &r.app.view;
    const Ev = p.wl_pointer.Event;
    const post = input.testing.Compositor.postPointer;
    const id = r.window.toplevel.surface.id;
    const l = v.lineLayout(&r.app.tab.doc, 0);
    const x4 = v.gutter.width + l.caret(4).x + 1;
    const x9 = v.gutter.width + l.caret(9).x + 1;
    const y = v.m.editorTop() + v.top_y + v.m.line_h * 0.5;
    try r.seat_h.send(post, .{Ev{ .enter = .{ .serial = r.next(), .surface = id, .surface_x = .fromFloat(x4), .surface_y = .fromFloat(y) } }});
    try r.seat_h.send(post, .{Ev{ .frame = .{} }});
    const button = struct {
        fn send(rig: *Rig, down: bool, time: u32) !void {
            try rig.seat_h.send(post, .{Ev{ .button = .{ .serial = rig.next(), .time = time, .button = input.pointer.button.left, .state = if (down) p.wl_pointer.ButtonState.pressed else p.wl_pointer.ButtonState.released } }});
            try rig.seat_h.send(post, .{Ev{ .frame = .{} }});
        }
    }.send;
    try button(&r, true, 1);
    try r.seat_h.send(post, .{Ev{ .motion = .{ .time = 5, .surface_x = .fromFloat(x9), .surface_y = .fromFloat(y) } }});
    try r.seat_h.send(post, .{Ev{ .frame = .{} }});
    try button(&r, false, 9);
    try r.pumpSeat();
    const doc = &r.app.tab.doc;
    try testing.expectEqualStrings("two th", doc.slice(r.app.tab.ed.selection().?));
    try testing.expect(r.app.drag == null);
    // Two quick presses; a third long after is a plain click.
    try button(&r, true, 1000);
    try button(&r, false, 1050);
    try button(&r, true, 1200);
    try button(&r, false, 1250);
    try r.pumpSeat();
    try testing.expectEqualStrings("three", doc.slice(r.app.tab.ed.selection().?));
    try button(&r, true, 3000);
    try button(&r, false, 3050);
    try r.pumpSeat();
    try testing.expect(r.app.tab.ed.selection() == null);
}

/// Mod5: AltGr in the standard keymaps.
const altgr_mask: u32 = 1 << 7;

test "a German keyboard: AltGr and a dead key type in Insert, are commands in Normal, and chords go by the letter" {
    var r: Rig = .{};
    try r.startOn("a [b]\n", .on_commit, .{ .layout = "de" }, .text(
        \\<dead_acute> <e> : "é"
        \\<Multi_key> <o> <c> : "©"
        \\
    ));
    defer r.stop();
    const K = input.keys.Key;
    const e_acute = @backingInt(K.equal); // the dead ´
    try r.tap(codeOf('i'));
    try r.mods(altgr_mask);
    try r.tap(codeOf('q'));
    try r.tap(codeOf('e'));
    try r.tap(codeOf('7'));
    try r.mods(0);
    try r.tap(e_acute);
    try r.tap(codeOf('e'));
    // The keys marked Z and Y have changed places.
    try r.tap(codeOf('y'));
    try r.tap(@backingInt(K.left_bracket));
    try r.tap(codeOf(0x1b));
    try r.pumpSeat();
    var got = try r.docText();
    try testing.expectEqualStrings("@€{ézüa [b]\n", got);
    testing.allocator.free(got);
    // f[ and di[, with AltGr+8 for the bracket.
    try r.tap(codeOf('f'));
    try r.mods(altgr_mask);
    try r.tap(codeOf('8'));
    try r.mods(0);
    try r.typeAscii("di");
    try r.mods(altgr_mask);
    try r.tap(codeOf('8'));
    try r.mods(0);
    try r.pumpSeat();
    got = try r.docText();
    try testing.expectEqualStrings("@€{ézüa []\n", got);
    testing.allocator.free(got);
    // Keys with no meaning there (ü, a composed é) change nothing.
    try r.tap(@backingInt(K.left_bracket));
    try r.tap(e_acute);
    try r.tap(codeOf('e'));
    try r.typeAscii("u");
    try r.pumpSeat();
    got = try r.docText();
    try testing.expectEqualStrings("@€{ézüa [b]\n", got);
    testing.allocator.free(got);
    // With the Vim keys off Ctrl+Z is the key marked Z: where a US keyboard has Y.
    r.app.toggleVim();
    try r.tap(codeOf('b'));
    try r.pumpSeat();
    try r.mods(ctrl_mask);
    try r.tap(codeOf('y'));
    try r.mods(0);
    try r.pumpSeat();
    got = try r.docText();
    defer testing.allocator.free(got);
    try testing.expectEqualStrings("@€{ézüa [b]\n", got);
}

test "losing the keyboard's focus ends a held key, and keeps the mode and what is half typed" {
    var r: Rig = .{};
    try r.start("\n", .on_commit);
    defer r.stop();
    const Ev = p.wl_keyboard.Event;
    const post = input.testing.Compositor.postKeyboard;
    try r.seat_h.send(post, .{Ev{ .repeat_info = .{ .rate = 100, .delay = 20 } }});
    try r.typeAscii("i");
    try r.seat_h.send(post, .{Ev{ .key = .{ .serial = r.next(), .time = 0, .key = codeOf('a'), .state = 1 } }});
    const id = r.window.toplevel.surface.id;
    try r.seat_h.send(post, .{Ev{ .leave = .{ .serial = r.next(), .surface = id } }});
    try r.pumpSeat();
    sys.sleepNs(60 * std.time.ns_per_ms);
    try r.pump();
    try testing.expectEqual(1, countA(&r));
    // Back, with Ctrl held from elsewhere, then let go.
    try r.seat_h.send(post, .{Ev{ .enter = .{ .serial = r.next(), .surface = id, .keys = .{ .bytes = &.{} } } }});
    try r.mods(ctrl_mask);
    try r.mods(0);
    try r.typeAscii("a");
    try testing.expectEqual(2, countA(&r));
    try testing.expectEqual(.insert, r.app.tab.ed.mode);
    try r.tap(codeOf(0x1b));
    try r.typeAscii(":w");
    try r.seat_h.send(post, .{Ev{ .leave = .{ .serial = r.next(), .surface = id } }});
    try r.seat_h.send(post, .{Ev{ .enter = .{ .serial = r.next(), .surface = id, .keys = .{ .bytes = &.{} } } }});
    try r.tap(codeOf('\n'));
    try r.pumpSeat();
    const back = try r.onDisk();
    defer testing.allocator.free(back);
    try testing.expectEqualStrings("aa\n", back);
}

test "a paste of 1 MiB over the wire goes in whole, once, and one u takes it out" {
    var r: Rig = .{};
    try r.start("\n", .on_commit);
    defer r.stop();
    const gpa = testing.allocator;
    var clipboard: input.Clipboard = try .init(gpa, &r.seat_h.conn, &r.seat_h.globals, r.seat_h.seat.id);
    defer clipboard.deinit();
    try r.window.useClipboard(&r.loop, &clipboard);
    defer {
        r.window.dropReading();
        r.window.clip = null;
        r.app.clip = null;
    }
    try r.pumpSeat();
    try r.seat_h.send(input.testing.Compositor.offerSelection, .{&[_][]const u8{"text/plain;charset=utf-8"}});
    try r.pumpSeat();
    const big = try gpa.alloc(u8, 1 << 20);
    defer gpa.free(big);
    for (big, 0..) |*c, i| c.* = if (i % 71 == 70) '\n' else 'b' + @as(u8, @intCast(i % 23));
    r.app.typed("\"+P", 0);
    try r.seat_h.comp.sync(&r.seat_h.conn);
    const other = r.seat_h.comp.takeAsked() orelse return error.NothingAsked;
    // As much as the pipe takes at a time.
    const flags = try sys.check(std.os.linux.fcntl(other, std.os.linux.F.GETFL, 0));
    _ = try sys.check(std.os.linux.fcntl(other, std.os.linux.F.SETFL, flags | @as(u32, @bitCast(std.os.linux.O{ .NONBLOCK = true }))));
    var at: usize = 0;
    while (at < big.len) {
        at += sys.write(other, big[at..]) catch 0;
        try r.pump();
    }
    sys.close(other);
    try r.pump();
    const got = try r.docText();
    defer gpa.free(got);
    try testing.expectEqual(big.len + 1, got.len);
    try testing.expect(std.mem.eql(u8, big, got[0..big.len]));
    try r.typeAscii("u");
    try testing.expectEqual(1, r.app.tab.doc.len());
}

test "at 150% a click still goes to the letter under it" {
    var r: Rig = .{};
    r.comp.fractional_scale = 180;
    try r.start("one two three\nfour\n", .on_commit);
    defer r.stop();
    const v = &r.app.view;
    const Ev = p.wl_pointer.Event;
    try r.seat_h.send(input.testing.Compositor.postPointer, .{Ev{ .enter = .{ .serial = r.next(), .surface = r.window.toplevel.surface.id, .surface_x = .fromFloat(300), .surface_y = .fromFloat(300) } }});
    try r.seat_h.send(input.testing.Compositor.postPointer, .{Ev{ .frame = .{} }});
    for ([_]u32{ 0, 5, 12 }) |at| {
        const c = v.lineLayout(&r.app.tab.doc, 0).caret(at);
        try clickAt(&r, v.gutter.width + c.x + 1.5, v.m.editorTop() + v.top_y + 0.5 * v.m.line_h);
        try testing.expectEqual(at, r.app.tab.ed.cursor);
        try r.pump();
    }
    try testing.expectEqual(draw.Scale{ .per120 = 180 }, r.window.toplevel.surface.scale);
}
