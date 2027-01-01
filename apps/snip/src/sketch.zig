//! Drawing on a picture: on the chosen area while the screen is frozen, before it is taken, or later on one that was
//! saved ("Draw" in its message). What each thing looks like is in ink.zig, the tools are drawn by sketch_view.zig.
//!
//! From Flameshot: the tools stay beside the area, a letter takes each, the wheel makes it thicker, the right button
//! brings the colours to the mouse. From Spectacle: one tidy row, and what was drawn can be taken again, moved and
//! changed. Here a click does that, whichever tool is in the hand.
//!
//! What a press or a key is for, this or choosing (choose.zig), is decided in app.zig.

const std = @import("std");
const zui = @import("zui");
const ink = @import("ink.zig");
const App = @import("app.zig").App;
const Ground = ink.Ground;
const Rect = zui.draw.Rect;
const Thing = ink.Thing;
const Tool = ink.Tool;
const P = [2]f32;

pub const colours = [_]u24{ 0xf2793d, 0xe5484d, 0xf5c542, 0x58b368, 0x7ab3e6 };
/// The ones round the mouse: white too.
pub const ring_colours = colours ++ [_]u24{0xffffff};
/// How far they are from the mouse, and how large, in units.
pub const ring_far = 44;
pub const ring_round = 15;
pub const thicks = [_]f32{ 2, 4, 7 };

/// The row of tools, and how far it stays from the area.
pub const row_wide = 674;
pub const row_high = 44;
pub const beside = 13;
/// The area's size stands on a small plate this high above it, or below if there is no room.
const plate_room = 35;

/// So many steps can be taken back.
const most_steps = 200;
/// And so many things drawn.
const most_things = 1000;
const twice = 400 * std.time.ns_per_ms;

const Hand = union(enum) {
    nothing,
    /// The newest thing is being drawn.
    new,
    /// The picked one goes along. `went`: it was really moved, and can be taken back.
    move: struct { last: P, from: P, went: bool = false },
    grip: struct { what: ink.Grip.What, went: bool = false },
};

/// What a key was for.
pub const Wants = enum {
    /// Not for this.
    other,
    nothing,
    /// What only the clipboard can do.
    paste,
    copy,
    cut,
};

pub const Sketch = struct {
    gpa: std.mem.Allocator,
    /// What was drawn stays where it is until all of it goes: the steps back lead to it.
    kept: std.heap.ArenaAllocator,
    /// The part of the picture that is drawn on, in its pixels. Null: there is nothing to draw on.
    area: ?Rect = null,
    /// Its edges are moved just now, and the tools are out of the way.
    busy: bool = false,
    /// From places on the screen to pixels.
    view: ink.View = .{},

    tool: ?Tool = null,
    ways: std.enums.EnumArray(Tool, u8) = .initFill(0),
    colour: u24 = colours[0],
    /// A marker is mostly yellow, whatever the rest is.
    marker: u24 = colours[2],
    thick: f32 = 3,

    things: std.ArrayList(Thing) = .empty,
    undone: std.ArrayList([]const Thing) = .empty,
    steps: std.ArrayList([]const Thing) = .empty,
    keys_given: u32 = 0,
    picked: ?usize = null,
    hand: Hand = .nothing,
    trail: std.ArrayList(P) = .empty,
    /// Words are typed into the picked thing. `new`: it wasn't there before.
    typing: ?struct { new: bool } = null,
    field: zui.Field = .{},
    clicked: ?struct { at: u64, key: u32 } = null,

    /// The colours are round this place.
    ring: ?P = null,
    /// The next press takes a colour from the picture.
    pipette: bool = false,
    mouse: ?P = null,
    shift: bool = false,
    /// Until then the mouse shows how thick it is.
    thick_until: u64 = 0,
    /// Escape was pressed once, and would throw away what is drawn.
    warned: bool = false,
    /// Which tool's kinds the row shows, and where the plate on them is.
    kinds_of: ?Tool = null,
    kind: zui.motion.Track = .{},
    pub fn init(gpa: std.mem.Allocator) Sketch {
        return .{ .gpa = gpa, .kept = .init(gpa) };
    }
    pub fn deinit(s: *Sketch) void {
        s.kept.deinit();
        s.things.deinit(s.gpa);
        s.steps.deinit(s.gpa);
        s.undone.deinit(s.gpa);
        s.trail.deinit(s.gpa);
        s.field.deinit(s.gpa);
    }

    pub fn any(s: *const Sketch) bool {
        return s.things.items.len > 0;
    }
    /// There is something to draw on.
    pub fn on(s: *const Sketch) bool {
        return s.area != null;
    }

    /// What is chosen is that. Null: nothing, or not an area.
    pub fn setArea(s: *Sketch, app: *App, area: ?Rect, busy: bool) void {
        s.busy = busy;
        if (std.meta.eql(s.area, area)) return;
        s.area = area;
        if (area == null) {
            // Another way to take a picture: what was drawn waits, but nothing is in the hand.
            s.settle(app);
            s.tool = null;
            s.picked = null;
            s.ring = null;
            s.pipette = false;
            s.warned = false;
        }
        app.stir();
    }

    // ── places ───────────────────────────────────────────────────────────────────────────────

    /// The area on the screen, in units.
    pub fn place(s: *const Sketch) Rect {
        return s.view.rectTo(s.area orelse .{});
    }

    /// Where the tools are: below the area, or above it, or in it.
    pub fn row(s: *const Sketch, app: *const App) Rect {
        const a = s.place();
        const w = @min(row_wide, app.screen[0] - 12);
        const x = std.math.clamp(@round(a.x + a.w / 2 - w / 2), 6, @max(6, app.screen[0] - w - 6));
        const limit = app.foot().y - 10 - row_high;
        // The plate with the area's size is above it if there is room.
        const above = app.page == null and a.y >= plate_room + 9;
        const y = y: {
            const low = a.y + a.h + beside + if (app.page == null and !above) @as(f32, plate_room) else 0;
            if (low <= limit) break :y low;
            const high = a.y - beside - row_high - if (above) @as(f32, plate_room) else 0;
            if (high >= 6) break :y high;
            break :y @min(limit, a.y + a.h - beside - row_high);
        };
        return .{ .x = x, .y = @round(y), .w = w, .h = row_high };
    }
    pub fn cursor(s: *const Sketch) zui.input.cursor.Shape {
        const m = s.mouse orelse return .default;
        if (s.area == null) return .default;
        switch (s.hand) {
            .nothing => {},
            .new => return .crosshair,
            .move => return .move,
            .grip => return .grabbing,
        }
        if (s.ring != null) return .default;
        if (s.pipette) return .crosshair;
        const p = s.view.back(m);
        if (s.gripAt(p) != null) return .grab;
        if (s.thingAt(p)) |i| return if (s.typing != null and s.picked == i) .text else .move;
        if (!s.place().contains(m[0], m[1])) return .default;
        return if (s.tool) |t| if (t == .words) .text else .crosshair else .default;
    }
    fn thingAt(s: *const Sketch, p: P) ?usize {
        var i = s.things.items.len;
        while (i > 0) {
            i -= 1;
            if (s.things.items[i].touches(p, s.view.per)) return i;
        }
        return null;
    }
    /// Something drawn is under the mouse, or a grip of what is picked.
    pub fn touched(s: *const Sketch) bool {
        const p = s.view.back(s.mouse orelse return false);
        return s.place().contains(s.mouse.?[0], s.mouse.?[1]) and s.thingAt(p) != null;
    }
    pub fn gripped(s: *const Sketch) bool {
        return s.gripAt(s.view.back(s.mouse orelse return false)) != null;
    }
    /// The next press is for this, wherever it is.
    pub fn first(s: *const Sketch) bool {
        return s.ring != null or s.pipette or s.typing != null or s.gripped();
    }
    /// It wouldn't be good to lose sight of it: something is in the hand, or drawn.
    pub fn busyWith(s: *const Sketch) bool {
        return s.tool != null or s.picked != null or s.any();
    }

    fn gripAt(s: *const Sketch, p: P) ?ink.Grip.What {
        const t = &s.things.items[s.picked orelse return null];
        if (s.typing != null) return null;
        var buf: [4]ink.Grip = undefined;
        for (t.grips(&buf)) |g| if (ink.length(ink.minus(g.at, p)) <= 9 * s.view.per) return g.what;
        return null;
    }

    // ── steps ────────────────────────────────────────────────────────────────────────────────

    /// What there is now can be come back to. Without memory it is done without a way back.
    fn mark(s: *Sketch) void {
        s.warned = false;
        s.undone.clearRetainingCapacity();
        const copy = s.kept.allocator().dupe(Thing, s.things.items) catch return;
        if (s.steps.items.len >= most_steps) _ = s.steps.orderedRemove(0);
        s.steps.append(s.gpa, copy) catch {};
    }
    fn unmark(s: *Sketch) void {
        _ = s.steps.pop();
    }
    pub fn undo(s: *Sketch, app: *App) void {
        s.go(app, &s.steps, &s.undone);
    }
    pub fn redo(s: *Sketch, app: *App) void {
        s.go(app, &s.undone, &s.steps);
    }
    fn go(s: *Sketch, app: *App, from: *std.ArrayList([]const Thing), to: *std.ArrayList([]const Thing)) void {
        if (s.hand != .nothing) return;
        s.settle(app);
        const then = from.last() orelse return;
        const copy = s.kept.allocator().dupe(Thing, s.things.items) catch return;
        to.ensureUnusedCapacity(s.gpa, 1) catch return;
        s.things.ensureTotalCapacity(s.gpa, then.len) catch return;
        to.appendAssumeCapacity(copy);
        _ = from.pop();
        s.things.clearRetainingCapacity();
        s.things.appendSliceAssumeCapacity(then);
        s.picked = null;
        app.stir();
    }

    // ── tools ────────────────────────────────────────────────────────────────────────────────

    /// Takes a tool, or puts it away if it is in the hand.
    pub fn take(s: *Sketch, app: *App, t: Tool) void {
        s.settle(app);
        s.ring = null;
        s.pipette = false;
        s.picked = null;
        s.warned = false;
        s.tool = if (s.tool == t) null else t;
        app.stir();
    }
    /// What the tools show: of the thing that is picked, or of the one that comes next.
    pub fn shown(s: *const Sketch) struct { tool: Tool, way: u8, colour: u24, thick: f32, held: bool } {
        if (s.picked) |i| {
            const t = &s.things.items[i];
            return .{ .tool = t.tool, .way = t.way, .colour = t.colour, .thick = t.thick, .held = true };
        }
        const t = s.tool orelse .arrow;
        return .{ .tool = t, .way = s.ways.get(t), .colour = if (t == .marker) s.marker else s.colour, .thick = s.thick, .held = s.tool != null };
    }
    pub fn setWay(s: *Sketch, app: *App, way: u8) void {
        const t = s.shown().tool;
        if (s.picked) |i| {
            s.markUnlessTyping();
            s.things.items[i].way = way;
        }
        s.ways.set(t, way);
        app.stir();
    }
    pub fn setColour(s: *Sketch, app: *App, c: u24) void {
        s.ring = null;
        s.pipette = false;
        if (s.picked) |i| {
            s.markUnlessTyping();
            s.things.items[i].colour = c;
        } else if (s.tool == .marker) s.marker = c else s.colour = c;
        app.stir();
    }
    pub fn setThick(s: *Sketch, app: *App, to: f32) void {
        const v = std.math.clamp(to, ink.thinnest, ink.thickest);
        if (s.picked) |i| {
            const t = &s.things.items[i];
            if (t.thick == v) return;
            s.markUnlessTyping();
            t.thick = v;
            s.widen(app, t, if (s.typing != null) s.field.text() else t.words);
        } else s.thick = v;
        app.stir();
    }
    /// Typing is one step back, whatever is changed meanwhile.
    fn markUnlessTyping(s: *Sketch) void {
        if (s.typing == null) s.mark();
    }
    pub fn pick(s: *Sketch, app: *App) void {
        s.settle(app);
        s.ring = null;
        s.pipette = !s.pipette;
        app.stir();
    }

    fn widen(s: *Sketch, app: *App, t: *Thing, words: []const u8) void {
        if (t.tool == .words) t.wide = ink.measure(app.fonts, t, words, s.view.per);
    }
    fn write(s: *Sketch, app: *App, i: usize, new: bool) void {
        s.picked = i;
        s.typing = .{ .new = new };
        const words = s.things.items[i].words;
        s.field.set(s.gpa, words, words.len);
        app.stir();
    }
    /// Words that are being typed are finished.
    pub fn settle(s: *Sketch, app: *App) void {
        const how = s.typing orelse return;
        s.typing = null;
        const i = s.picked orelse return;
        const t = &s.things.items[i];
        const typed = std.mem.trim(u8, s.field.text(), " ");
        if (typed.len == 0) {
            // Nothing was typed: nothing happened. All of it was wiped out: it is gone, and can come back.
            _ = s.things.orderedRemove(i);
            if (how.new) s.unmark();
            s.picked = null;
        } else if (s.kept.allocator().dupe(u8, typed)) |words| {
            t.words = words;
            s.widen(app, t, words);
            if (how.new) s.picked = null;
        } else |_| {}
        s.field.set(s.gpa, "", 0);
        app.stir();
    }
    /// The field's words are others.
    pub fn typedIn(s: *Sketch, app: *App) void {
        const i = s.picked orelse return;
        s.widen(app, &s.things.items[i], s.field.text());
        app.stir();
    }
    fn remove(s: *Sketch, app: *App) void {
        const i = s.picked orelse return;
        s.mark();
        _ = s.things.orderedRemove(i);
        s.picked = null;
        app.stir();
    }

    fn nextNumber(s: *const Sketch) u32 {
        var n: u32 = 0;
        for (s.things.items) |*t| n = @max(n, t.number);
        return n +| 1;
    }
    fn add(s: *Sketch, t: Thing) ?*Thing {
        if (s.things.items.len >= most_things) return null;
        s.things.ensureUnusedCapacity(s.gpa, 1) catch return null;
        s.mark();
        s.keys_given += 1;
        const new = s.things.addOneAssumeCapacity();
        new.* = t;
        new.key = s.keys_given;
        return new;
    }

    // ── the mouse ────────────────────────────────────────────────────────────────────────────

    pub fn point(s: *Sketch, app: *App, at: ?P) void {
        const before = s.mouse;
        s.mouse = at;
        const m = at orelse {
            if (before != null and (s.pipette or s.thick_until > app.time)) app.stir();
            return;
        };
        if (before != null and std.meta.eql(before.?, m)) return;
        if (s.pipette or s.thick_until > app.time) app.stir();
        if (s.hand == .nothing) return;
        const p = s.view.back(m);
        switch (s.hand) {
            .nothing => unreachable,
            .new => {
                const t = &s.things.items[s.things.items.len - 1];
                switch (t.tool) {
                    .pen, .marker => if (s.shift or t.tool == .marker and t.way == @backingInt(ink.ways.marker.straight)) {
                        s.trail.shrinkRetainingCapacity(1);
                        s.trail.append(s.gpa, ink.tidy(t.tool, s.trail.items[0], p)) catch {};
                        t.points = s.trail.items;
                    } else if (ink.length(ink.minus(s.trail.last().?, p)) >= 1.5 * s.view.per) {
                        s.trail.append(s.gpa, p) catch {};
                        t.points = s.trail.items;
                    },
                    else => t.b = if (s.shift) ink.tidy(t.tool, t.a, p) else p,
                }
            },
            .move => |*h| {
                if (!h.went) {
                    if (ink.length(ink.minus(p, h.from)) < 3 * s.view.per) return;
                    h.went = true;
                    s.mark();
                }
                s.things.items[s.picked.?].move(ink.minus(p, h.last));
                h.last = p;
            },
            .grip => |*h| {
                if (!h.went) s.mark();
                h.went = true;
                s.things.items[s.picked.?].take(h.what, p);
            },
        }
        app.stir();
    }

    /// The left button goes down, and not on a bar.
    pub fn press(s: *Sketch, app: *App) void {
        const m = s.mouse orelse return;
        if (s.area == null or s.hand != .nothing) return;
        defer app.stir();
        if (s.ring) |c| {
            s.ring = null;
            for (ring_colours, 0..) |x, i| if (ink.length(ink.minus(ringPlace(c, i), m)) <= ring_round + 3) s.setColour(app, x);
            return;
        }
        const p = s.view.back(m);
        if (s.pipette) {
            if (app.ground) |g| s.setColour(app, g.at(p[0], p[1]));
            return;
        }
        if (s.typing != null) {
            const inside = s.picked != null and s.things.items[s.picked.?].touches(p, s.view.per);
            if (inside) {
                s.caretTo(app, p);
                return;
            }
            // A click beside them only ends them.
            s.settle(app);
            return;
        }
        if (s.gripAt(p)) |g| {
            s.hand = .{ .grip = .{ .what = g } };
            return;
        }
        const last = s.clicked;
        s.clicked = null;
        if (s.thingAt(p)) |i| {
            const t = &s.things.items[i];
            s.picked = i;
            if (t.tool == .words) if (last) |l| if (l.key == t.key and app.time -% l.at < twice) {
                s.mark();
                s.write(app, i, false);
                s.caretTo(app, p);
                return;
            };
            s.clicked = .{ .at = app.time, .key = t.key };
            s.hand = .{ .move = .{ .last = p, .from = p } };
            return;
        }
        const had = s.picked != null;
        s.picked = null;
        if (!s.place().contains(m[0], m[1])) return;
        const tool = s.tool orelse return;
        // With words a click beside what was picked only lets go of it.
        if (had and tool == .words) return;
        const new: Thing = .{ .tool = tool, .way = s.ways.get(tool), .colour = if (tool == .marker) s.marker else s.colour, .thick = s.thick, .a = p, .b = p };
        switch (tool) {
            .number => (s.add(new) orelse return).number = s.nextNumber(),
            .words => if (s.add(new) != null) s.write(app, s.things.items.len - 1, true),
            .pen, .marker => {
                s.trail.clearRetainingCapacity();
                s.trail.append(s.gpa, p) catch return;
                const t = s.add(new) orelse return;
                t.points = s.trail.items;
                s.hand = .new;
            },
            else => if (s.add(new) != null) {
                s.hand = .new;
            },
        }
    }
    pub fn release(s: *Sketch, app: *App) void {
        const was = s.hand;
        s.hand = .nothing;
        if (was != .new or s.things.items.len == 0) return;
        defer app.stir();
        const t = &s.things.items[s.things.items.len - 1];
        if (!t.nothing(s.view.per)) {
            if (t.points.len == 0) return;
            if (s.kept.allocator().dupe(P, t.points)) |points| {
                t.points = points;
                return;
            } else |_| {}
        }
        _ = s.things.pop();
        s.unmark();
    }
    fn caretTo(s: *Sketch, app: *App, p: P) void {
        const t = &s.things.items[s.picked orelse return];
        const words = s.field.text();
        const x = p[0] - t.a[0];
        var before: f32 = 0;
        s.field.place(0, false);
        while (s.field.caret < words.len) {
            const at = s.field.caret;
            s.field.move(.on, .letter, false);
            const after = ink.measure(app.fonts, t, words[0..s.field.caret], s.view.per);
            if (x < (before + after) / 2) return s.field.place(at, false);
            before = after;
        }
    }

    pub fn ringPlace(c: P, i: usize) P {
        const a = @as(f32, @floatFromInt(i)) / ring_colours.len * 2 * std.math.pi - std.math.pi / 2.0;
        return .{ c[0] + ring_far * @cos(a), c[1] + ring_far * @sin(a) };
    }
    pub fn secondary(s: *Sketch, app: *App) void {
        const m = s.mouse orelse return;
        if (s.hand != .nothing) return;
        s.pipette = false;
        // All of it stays on the screen.
        const far = ring_far + ring_round + 4;
        s.ring = if (s.ring != null) null else .{ std.math.clamp(m[0], far, @max(far, app.screen[0] - far)), std.math.clamp(m[1], far, @max(far, app.screen[1] - far)) };
        app.stir();
    }
    /// `steps`: 120 for each notch.
    pub fn wheel(s: *Sketch, app: *App, steps: i32, far: f32) void {
        if (s.area == null or s.tool == null and s.picked == null) return;
        const by: f32 = if (steps != 0) -@as(f32, @floatFromInt(steps)) / 120 else -far / 15;
        s.thick_until = app.time + 800 * std.time.ns_per_ms;
        s.setThick(app, s.shown().thick + by);
        app.stir();
    }
    /// When something goes by itself.
    pub fn step(s: *Sketch, app: *App) ?u64 {
        if (s.thick_until == 0) return null;
        if (app.time < s.thick_until) return s.thick_until;
        s.thick_until = 0;
        app.stir();
        return null;
    }

    // ── the keys ─────────────────────────────────────────────────────────────────────────────

    const letters = .{ .arrow = zui.input.Key.a, .box = zui.input.Key.b, .pen = zui.input.Key.p, .marker = zui.input.Key.m, .words = zui.input.Key.t, .number = zui.input.Key.n, .cover = zui.input.Key.h };

    /// A key that goes down. While there is nothing drawn and nothing in the hand, most are for choosing.
    pub fn key(s: *Sketch, app: *App, k: *const zui.input.KeyEvent) Wants {
        if (s.area == null) return .other;
        defer app.stir();
        const again = k.state == .repeated;
        if (k.key == .escape) {
            if (again) return .nothing;
            if (s.typing != null) {
                s.settle(app);
                return .nothing;
            }
            return if (s.back()) .nothing else .other;
        }
        const enter = k.key == .enter or k.key == .kp_enter;
        if (s.typing != null) {
            if (enter) {
                if (!again) s.settle(app);
                return .nothing;
            }
            if (k.mods.ctrl and !again) {
                if (k.isKey(.v)) return .paste;
                if (k.isKey(.c) or k.isKey(.x)) return if (s.field.picked().len == 0) .nothing else if (k.isKey(.x)) .cut else .copy;
            }
            const before = s.field.changes;
            _ = zui.runner.fieldKey(&s.field, s.gpa, k);
            if (s.field.changes != before) s.typedIn(app);
            return .nothing;
        }
        if (s.hand != .nothing) return .nothing;
        if (k.mods.super or k.mods.alt or enter) return .other;
        if (k.mods.ctrl) {
            if (k.isKey(.z)) {
                if (k.mods.shift) s.redo(app) else s.undo(app);
            } else if (k.isKey(.y)) s.redo(app) else return .other;
            return .nothing;
        }
        switch (k.key) {
            .delete, .backspace => s.remove(app),
            .left, .right, .up, .down => if (s.picked) |i| {
                const far = (if (k.mods.shift) @as(f32, 1) else 10 * s.view.per);
                if (!again) s.mark();
                s.things.items[i].move(switch (k.key) {
                    .left => .{ -far, 0 },
                    .right => .{ far, 0 },
                    .up => .{ 0, -far },
                    else => .{ 0, far },
                });
            } else return .other,
            else => inline for (comptime std.enums.values(Tool)) |t| {
                if (k.isKey(@field(letters, @tagName(t)))) {
                    if (!again) s.take(app, t);
                    return .nothing;
                }
            } else return .other,
        }
        return .nothing;
    }
    pub fn letterOf(t: Tool) u8 {
        return switch (t) {
            inline else => |x| std.ascii.toUpper(@tagName(@field(letters, @tagName(x)))[0]),
        };
    }

    /// Escape: one thing at a time. What is drawn goes only with a second press. False: there was nothing to take back.
    fn back(s: *Sketch) bool {
        if (s.ring != null or s.pipette) {
            s.ring = null;
            s.pipette = false;
        } else if (s.hand == .new) {
            s.hand = .nothing;
            _ = s.things.pop();
            s.unmark();
        } else if (s.hand != .nothing) {
            s.hand = .nothing;
        } else if (s.picked != null) {
            s.picked = null;
        } else if (s.tool != null) {
            s.tool = null;
        } else if (s.any() and !s.warned) {
            s.warned = true;
        } else return false;
        return true;
    }
};
