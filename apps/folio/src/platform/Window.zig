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
//! painted into the buffer and sent to the compositor as damage.
//!
//! `handleDisplay` and `handleSeat` are the two halves of `handle`. The app passes every message
//! to both; tests run the window and the seat on two scripted compositors (each connection
//! numbers its objects from the same start) and route each connection's messages to its half.

const std = @import("std");
const zui = @import("zui");
const App = @import("../App.zig");
const chrome = @import("chrome.zig");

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
/// Measuring: keys, commits and keyboard focus the window was given.
keys_seen: u32 = 0,
commits_seen: u32 = 0,
focused: bool = false,
/// Pixels painted (device), over all frames: tests check what a change repaints.
painted: u64 = 0,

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
    var buf: [300]u8 = undefined;
    try w.toplevel.init(display, .{
        .title = app.title(&buf),
        .app_id = "folio",
        .size = options.size,
        .min_size = least_size,
        .decorations = chrome.decorations,
        .surface = .{ .format = .argb8888 },
    });
}

pub fn deinit(w: *Window) void {
    w.toplevel.deinit();
    w.damage.deinit();
    w.list.deinit();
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
    switch (event) {
        .key => |*k| {
            w.keys_seen += 1;
            if (w.trace != null) std.debug.print("folio: key {d} {s} on surface {d}\n", .{ @backingInt(k.key), @tagName(k.state), k.surface });
            if (k.surface == w.toplevel.surface.id) w.app.key(k);
        },
        .pointer => |*f| try w.pointer(f),
        .focus => |f| {
            if (w.trace != null) std.debug.print("folio: keyboard focus {s} surface {d} (window {d})\n", .{ if (f.in) "in" else "out", f.surface, w.toplevel.surface.id });
            if (f.surface == w.toplevel.surface.id) w.focused = f.in;
        },
        .keymap => |mode| if (w.trace != null) std.debug.print("folio: keymap: keys read {s}\n", .{@tagName(mode)}),
        else => {},
    }
}

fn pointer(w: *Window, f: *const input.pointer.Frame) !void {
    const window = w.toplevel.surface.id;
    if (f.left == window) w.edge = 0;
    if (f.surface == window) w.edge = chrome.edgeAt(&w.toplevel, f.x, f.y);
    if (f.target() != window) return;
    // The edges resize before anything inside sees the press.
    for (f.buttons()) |b| {
        if (!b.pressed or b.code != input.pointer.button.left) continue;
        if (w.edge != 0) return w.toplevel.resize(w.seat.id, b.serial, w.edge);
        switch (w.app.press(b.x, b.y)) {
            .none => {},
            .move => try w.toplevel.move(w.seat.id, b.serial),
        }
    }
    if (f.moved or f.entered) w.app.hover(f.x, f.y);
    if (f.surface == window) {
        const want: input.cursor.Shape = chrome.cursor(w.edge) orelse
            if (w.app.prompt == null and w.app.view.editorRect().contains(f.x, f.y)) .text else .default;
        if (f.entered or w.shape != want) {
            _ = try w.seat.setCursor(want);
            w.shape = want;
        }
    }
    const s = f.scroll;
    if (s.steps120[1] != 0 or s.dy != 0) w.app.wheel(s.steps120[1], s.dy);
}

/// After every pass's messages: key repeats, then a frame if one is due and something changed.
pub fn update(w: *Window, loop: *surface.Loop) !void {
    const now = sys.monoNs();
    while (w.seat.repeat(now)) |event| {
        try w.take(event);
        w.takeCommits();
    }
    if (w.app.quit) return loop.stop();
    const s = &w.toplevel.surface;
    _ = s.check(now);
    const round = chrome.rounded(&w.toplevel);
    if (w.rounded != round) {
        w.rounded = round;
        s.damageAll();
    }
    try w.build();
    if (w.toplevel.wantsFrame()) if (try w.toplevel.begin()) |frame| {
        var canvas = frame.canvas();
        const redraw = frame.redraw.items();
        draw.replay(&canvas, &w.list, redraw, .{ .text = w.renderer.textRenderer() });
        chrome.finish(&w.toplevel, frame.pixels, frame.width, frame.height, frame.scale, redraw);
        for (redraw) |r| w.painted += r.area();
        try w.toplevel.present(&frame);
        w.frames += 1;
        if (w.first_frame_ns == null) {
            const at = sys.monoNs();
            w.first_frame_ns = at;
            if (w.trace) |t| std.debug.print("folio: first frame presented {d:.1} ms after start\n", .{@as(f64, @floatFromInt(at - t)) / 1e6});
        }
    };
    loop.wakeAt(s.deadline());
    loop.wakeAt(w.seat.deadline());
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
        w.app.resize(@floatFromInt(size[0]), @floatFromInt(size[1]));
        w.damage.invalidate();
        s.damageAll();
    }
    if (!fresh and !w.app.changed) return;
    try w.app.paint(&w.list);
    w.app.changed = false;
    w.built = .{ size[0], size[1], scale.per120 };
    const device = try s.bufferSize();
    const region = try w.damage.compute(&w.list, scale, device[0], device[1]);
    s.damageRegion(&region);
}

// ── Tests ──

const testing = std.testing;
const core = @import("core");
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
        const gpa = testing.allocator;
        r.keymap = try input.testing.keymapOrSkip(gpa, "us");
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
        try r.app.init(gpa, io, r.tmp.dir, "note.md", opened.bytes, opened.identity, &r.fonts, "JetBrains Mono");
        errdefer r.app.deinit();

        r.comp.frames = frames;
        r.comp.toplevel_size = .{ 920, 724 };
        const conn = try r.comp.start();
        try r.display.initConn(conn);
        r.seat_h.comp.keymap = .{ .bytes = r.keymap };
        try r.seat_h.start(.{ .compose = .named("C") });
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
        return r.app.doc.copy(testing.allocator, .{ .start = 0, .end = r.app.doc.len() });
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
    try testing.expect(!r.app.doc.dirty());
    try testing.expectEqual(@as(usize, 0), r.comp.problem_count);
}

test "a burst over 4 KiB while frame callbacks are held arrives once each, in order" {
    var r: Rig = .{};
    try r.start("", .held);
    defer r.stop();
    try r.typeAscii("i");
    const frames_before = r.window.frames;
    const alphabet = "abcdefghijklmnopqrstuvwxyz0123456789 ";
    var expect: std.ArrayList(u8) = .empty;
    defer expect.deinit(testing.allocator);
    // 4,500 keys in batches, with an update after each batch as the loop would do. No frame
    // callback comes, so no frame after the first can be drawn.
    const Ev = p.wl_keyboard.Event;
    var batch: [300]Ev = undefined;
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
    const l = v.lineLayout(&r.app.doc, 1);
    try testing.expect(l.rows.items.len >= 2);
    // The second row's fourth cluster, by the layout the view draws.
    const row = l.rows.items[1];
    const s = l.stops.items[row.first + 3];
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
    const start = r.app.doc.lineRange(1).start;
    try testing.expectEqual(start + l.rowBytes(row)[0] + 3, r.app.ed.cursor);
    // One wheel notch down: three rows, the cursor stays.
    const cursor = r.app.ed.cursor;
    const top_before = v.top_y;
    try r.seat_h.send(post, .{Ev{ .axis_source = .{ .axis_source = p.wl_pointer.AxisSource.wheel } }});
    try r.seat_h.send(post, .{Ev{ .axis_value120 = .{ .axis = p.wl_pointer.Axis.vertical_scroll, .value120 = 120 } }});
    try r.seat_h.send(post, .{Ev{ .axis = .{ .time = 3, .axis = p.wl_pointer.Axis.vertical_scroll, .value = .fromFloat(15) } }});
    try r.seat_h.send(post, .{Ev{ .frame = .{} }});
    try r.pumpSeat();
    try testing.expectEqual(cursor, r.app.ed.cursor);
    try testing.expect(v.top_line > 0 or v.top_y < top_before);
    try r.pump();
}

test "the compositor's close on a dirty document asks; Cancel keeps the window" {
    var r: Rig = .{};
    try r.start("abc\n", .on_commit);
    defer r.stop();
    try r.typeAscii("ix");
    try r.comp.send(&r.display.conn, surface.testing.Compositor.askClose, .{});
    try r.pump();
    try testing.expect(r.app.prompt != null and !r.app.quit);
    try r.typeAscii("c");
    try r.pump();
    try testing.expect(r.app.prompt == null and !r.app.quit);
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
    const id = r.window.toplevel.surface.id;
    try r.comp.sync(&r.display.conn);
    const size = r.comp.bufferSize(id).?;
    const w: usize = @intCast(size[0]);
    const h: usize = @intCast(size[1]);
    // Everything drawn again from the same list, into fresh pixels.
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
