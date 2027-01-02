//! What the tool knows while it is on the screen: the moment that was frozen or the picture that was opened, what is chosen
//! in it, what is drawn on it. Here it is decided what a press or a key is for. The views draw it, `main.zig` lets the news in.
//!
//! While something is drawn or a tool is in the hand, choosing another area by a click beside it would throw that away, so
//! such a click does nothing. The area's edges can be pulled all the same.

const std = @import("std");
const zui = @import("zui");
const choose_mod = @import("choose.zig");
const ink = @import("ink.zig");
const kit = @import("kit.zig");
const look = @import("look.zig");
const signs = @import("signs.zig");
const sketch_mod = @import("sketch.zig");
const shot_view = @import("shot_view.zig");
const Moment = @import("moment.zig").Moment;
const Page = @import("page.zig").Page;
const Choose = choose_mod.Choose;
const Area = choose_mod.Area;
const Sketch = sketch_mod.Sketch;
const Rect = zui.draw.Rect;
const Track = zui.motion.Track;
const Ui = zui.Ui;
const P = [2]f32;

pub const App = struct {
    gpa: std.mem.Allocator,
    fonts: *const zui.text.Fonts,
    pal: look.Pal = .of(.{}),
    signs: signs.Kept,
    /// Nanoseconds of the clock that only goes forward.
    time: u64 = 0,
    /// The screen in units, and pixels to a unit.
    screen: P = .{ 0, 0 },
    scale: f32 = 1,

    /// The one or the other.
    moment: ?*Moment = null,
    page: ?*Page = null,
    /// Its pixels, and their name for the list of what is drawn.
    ground: ?ink.Ground = null,

    choose: Choose = .{},
    sketch: Sketch,
    /// Whether the mouse pointer is in the picture.
    pointer: bool = false,
    mouse: ?P = null,
    shift: bool = false,
    /// What of the wheel is no whole step yet.
    slide_ways: kit.Slide = .{},
    knob: Track = .{},
    bar: Track = .{ .target = 1, .from = 1 },
    shade: Track = .{},
    near: shot_view.Near = .{},

    end: enum { no, leave, take } = .no,
    dirty: bool = true,

    pub fn init(gpa: std.mem.Allocator, fonts: *const zui.text.Fonts) App {
        return .{ .gpa = gpa, .fonts = fonts, .signs = .{ .gpa = gpa }, .sketch = .init(gpa) };
    }
    pub fn deinit(a: *App) void {
        a.sketch.deinit();
        a.signs.deinit();
    }

    /// Something looks different.
    pub fn stir(a: *App) void {
        a.dirty = true;
    }
    pub fn slide(a: *const App, ui: *Ui, track: *Track, target: f32) f32 {
        _ = a;
        if (track.target != target) (if (ui.motion) track.tween(target, look.motion * std.time.ns_per_ms, look.settle, ui.eventTime()) else track.jump(target)) catch {};
        return ui.follow(track).value;
    }

    // ── beginning ────────────────────────────────────────────────────────────────────────────

    /// The frozen screen is there.
    pub fn freeze(a: *App, m: *Moment, way: choose_mod.Way) void {
        a.moment = m;
        a.ground = m.ground();
        a.choose.size = .{ @intCast(m.width), @intCast(m.height) };
        a.choose.windows = m.windows.items;
        a.choose.per = m.scale();
        a.choose.begin(way);
        // The first picture is the finished one: a dark and a bar that begin to come in with it look like nothing at all,
        // and that is as long as starting the program takes.
        a.shade.jump(a.darkness()) catch {};
        a.bar.jump(1) catch {};
        a.knob.jump(if (a.pointer) 1 else 0) catch {};
        a.stir();
    }
    /// The pixels of the screen came.
    pub fn grounded(a: *App) void {
        a.ground = a.moment.?.ground();
        a.stir();
    }
    /// How dark it is around what is chosen.
    pub fn darkness(a: *const App) f32 {
        const c = &a.choose;
        return switch (c.way) {
            .screen, .colour => 0,
            .area => if (c.area == null) 0.28 else 0.5,
            .window => if (c.window == null) 0.28 else 0.5,
        };
    }
    pub fn open(a: *App, page: *Page) void {
        a.page = page;
        a.ground = page.ground;
        // There is nothing else to do on it than to draw.
        a.sketch.tool = .arrow;
        a.fit();
    }
    /// The surface has this size.
    pub fn sized(a: *App, screen: P, scale: f32) void {
        if (std.meta.eql(a.screen, screen) and a.scale == scale) return;
        a.screen = screen;
        a.scale = scale;
        a.fit();
        a.stir();
    }
    fn fit(a: *App) void {
        const s = &a.sketch;
        if (a.page == null) {
            s.view = .{ .by = 1 / a.scale, .per = a.scale };
            return;
        }
        const g = a.ground orelse return;
        const w: f32 = @floatFromInt(g.width);
        const h: f32 = @floatFromInt(g.height);
        // Never larger than it is; smaller if it has to be, with room for the tools.
        const top = 40;
        const room = P{ @max(50, a.screen[0] - 2 * 40), @max(50, a.foot().y - 10 - sketch_mod.row_high - 2 * sketch_mod.beside - top) };
        const by = @min(1 / a.scale, room[0] / w, room[1] / h);
        // On whole pixels of the screen, or a picture in its own size would look soft.
        const at = P{ @round((a.screen[0] - w * by) / 2 * a.scale) / a.scale, @round((top + @max(0, (room[1] - h * by) / 2)) * a.scale) / a.scale };
        s.view = .{ .from = .{ -at[0] / by, -at[1] / by }, .by = by, .per = 1 / by };
        s.setArea(a, .{ .x = 0, .y = 0, .w = w, .h = h }, false);
    }

    // ── places ───────────────────────────────────────────────────────────────────────────────

    /// The bar at the bottom: the ways to take a picture, or what becomes of one that was saved.
    pub fn foot(a: *const App) Rect {
        if (a.page != null) {
            const w = @min(440, a.screen[0] - 12);
            return .{ .x = @round((a.screen[0] - w) / 2), .y = a.screen[1] - 24 - 48, .w = w, .h = 48 };
        }
        return shot_view.rectOf(a);
    }
    /// That bar is out of the way: something is pulled, or a colour may lie behind it.
    pub fn bare(a: *const App) bool {
        return a.page == null and (a.choose.way == .colour or if (a.choose.drag) |d| d.moved else false);
    }
    /// The mouse is on a bar, which has its own buttons.
    pub fn onBar(a: *const App) bool {
        const m = a.mouse orelse return false;
        if (a.sketch.ring != null or a.choose.drag != null) return false;
        return !a.bare() and a.foot().contains(m[0], m[1]) or a.sketch.on() and a.sketch.row(a).contains(m[0], m[1]);
    }
    pub fn toUnits(a: *const App, r: Area) Rect {
        const k = 1 / a.scale;
        return .{ .x = @as(f32, @floatFromInt(r.x0)) * k, .y = @as(f32, @floatFromInt(r.y0)) * k, .w = @as(f32, @floatFromInt(r.width())) * k, .h = @as(f32, @floatFromInt(r.height())) * k };
    }

    pub fn cursor(a: *const App) zui.input.cursor.Shape {
        if (a.onBar()) return .default;
        const s = &a.sketch;
        if (a.page != null or s.hand != .nothing or s.first() or s.on() and a.choose.drag == null and !a.onEdge() and (s.touched() or s.busyWith() and (s.tool != null or !s.place().contains((a.mouse orelse return .default)[0], a.mouse.?[1])))) return s.cursor();
        return a.choose.cursor(a.choose.spot);
    }
    /// The mouse is where an edge of the area is pulled.
    fn onEdge(a: *const App) bool {
        if (a.page != null or a.choose.way != .area) return false;
        const g = a.choose.gripAt(a.choose.spot);
        return g != choose_mod.Sides.none and g != choose_mod.Sides.all;
    }

    /// The area goes to whoever draws on it.
    fn tell(a: *App) void {
        if (a.page != null) return;
        const c = &a.choose;
        a.sketch.setArea(a, if (c.way == .area and c.area != null) .{
            .x = @floatFromInt(c.area.?.x0),
            .y = @floatFromInt(c.area.?.y0),
            .w = @floatFromInt(c.area.?.width()),
            .h = @floatFromInt(c.area.?.height()),
        } else null, if (c.drag) |d| d.moved else false);
    }

    // ── the mouse ────────────────────────────────────────────────────────────────────────────

    /// Where it is, in units. Null: nowhere.
    pub fn point(a: *App, at: ?P) void {
        a.mouse = at;
        const m = at orelse return a.sketch.point(a, null);
        if (a.page == null) {
            var p: [2]i32 = undefined;
            for (&p, m, a.choose.size) |*to, from, most| to.* = std.math.clamp(@as(i32, @intFromFloat(@floor(from * a.scale))), 0, @max(0, most - 1));
            if (a.choose.moved(p, !a.onBar())) {
                a.tell();
                a.stir();
            }
        }
        a.sketch.point(a, m);
    }

    /// The left button. True: it isn't for a button on a bar.
    pub fn press(a: *App) bool {
        if (a.end != .no or a.mouse == null) return true;
        if (a.onBar()) {
            // Words that are being typed are finished by it.
            a.sketch.settle(a);
            return false;
        }
        const s = &a.sketch;
        if (s.on() and !(a.onEdge() and !s.first()) and (a.page != null or s.first() or s.touched() or s.busyWith() and !a.movesArea())) {
            s.press(a);
            return true;
        }
        a.did(a.choose.press(a.time));
        return true;
    }
    /// Without a tool the area itself is moved, also when something is drawn on it.
    fn movesArea(a: *const App) bool {
        const s = &a.sketch;
        return s.tool == null and s.picked == null and a.choose.gripAt(a.choose.spot) == choose_mod.Sides.all;
    }
    pub fn release(a: *App) void {
        a.sketch.release(a);
        a.choose.release();
        a.tell();
        a.stir();
    }
    pub fn secondary(a: *App) void {
        if (a.end != .no or a.onBar()) return;
        const s = &a.sketch;
        if (s.on() and (a.page != null or s.ring != null or s.busyWith())) return s.secondary(a);
        a.did(a.choose.secondary());
    }
    /// The press went to somebody else: nothing comes of it.
    pub fn cancel(a: *App) void {
        _ = a.choose.undo();
        a.release();
    }
    fn did(a: *App, what: choose_mod.Did) void {
        switch (what) {
            .nothing => return,
            .something => {},
            .take => a.take(),
            .leave => a.leave(),
        }
        a.tell();
        a.stir();
    }

    // ── the keys ─────────────────────────────────────────────────────────────────────────────

    pub fn key(a: *App, k: *const zui.input.KeyEvent) sketch_mod.Wants {
        if (k.key == .left_shift or k.key == .right_shift) {
            a.shift = k.down();
            a.sketch.shift = a.shift;
            // It may still be down from the keys that began this: only a new press counts.
            if (a.choose.close != (k.state == .pressed)) {
                a.choose.close = k.state == .pressed;
                a.stir();
            }
            return .nothing;
        }
        if (!k.down() or a.end != .no) return .nothing;
        const again = k.state == .repeated;
        defer a.stir();
        if (a.choose.drag != null) {
            if (k.key == .escape and a.choose.undo()) a.tell();
            return .nothing;
        }
        const wants = a.sketch.key(a, k);
        if (wants != .other) return wants;
        switch (k.key) {
            .escape => if (!again) a.leave(),
            .enter, .kp_enter => if (!again) a.take(),
            .space => if (!again and a.page == null) a.take(),
            .left, .right, .up, .down => if (a.page == null and !k.mods.ctrl and !k.mods.super) a.choose.arrow(k.key, k.mods.shift, k.mods.alt),
            .tab => a.choose.next(k.mods.shift),
            else => if (k.mods.ctrl) {
                // It is copied, which takes it.
                if (k.isKey(.c) and !again) a.take();
                if (a.page != null and !again) {
                    if (k.isKey(.s)) a.take();
                    if (k.isKey(.q) or k.isKey(.w)) a.leave();
                }
            } else if (!k.mods.alt and !k.mods.super and !again and a.page == null) {
                if (k.isKey(.a)) a.go(.area);
                if (k.isKey(.w)) a.go(.window);
                if (k.isKey(.s)) a.go(.screen);
                if (k.isKey(.c)) a.go(.colour);
                if (k.isKey(.p)) a.setPointer(!a.pointer);
            },
        }
        a.tell();
        return .nothing;
    }

    pub fn go(a: *App, way: choose_mod.Way) void {
        a.choose.go(way);
        a.tell();
        a.stir();
    }
    pub fn setPointer(a: *App, on: bool) void {
        a.pointer = on;
        a.stir();
    }

    /// It is given up.
    pub fn leave(a: *App) void {
        a.end = .leave;
    }
    /// It is finished, if there is something to take.
    pub fn take(a: *App) void {
        a.sketch.settle(a);
        if (a.page != null) {
            if (!a.sketch.any()) return;
        } else if (a.choose.drag != null or a.choose.chosen() == null) return;
        a.end = .take;
    }

    /// When something goes by itself.
    pub fn step(a: *App) ?u64 {
        return a.sketch.step(a);
    }
};
