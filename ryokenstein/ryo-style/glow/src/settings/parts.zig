//! What pages are made of: words, and everything that can be pressed, slid or typed in. All of it can be
//! reached with the keys as well: each tells the state where it is (`Settings.stop`).
//!
//! Nothing changes while a picture is being made: what was done is kept in `View.todo` until the end.

const std = @import("std");
const zui = @import("zui");
const look = @import("../look.zig");
const kit = @import("../kit.zig");
const App = @import("../app.zig").App;
const pal = @import("pal.zig");
const pages = @import("pages.zig");
const state = @import("state.zig");
const Settings = state.Settings;
const Id = state.Id;
const Act = state.Act;
const Value = state.Value;

const draw = zui.draw;
const text = zui.text;
const Ui = zui.Ui;
const Rect = draw.Rect;
const Color = draw.Color;
const Style = text.Style;

fn face(f: kit.Face, size: f32, spacing: f32) Style {
    return .{ .face = f.id(), .size = size, .spacing = spacing };
}
pub const faces = struct {
    pub const label = face(.medium, 14, -0.098);
    pub const plain = face(.text, 14, -0.098);
    /// Its numbers are all as wide as each other: they change while they are looked at.
    pub const number = blk: {
        var s = face(.text, 14, -0.098);
        s.tabular = true;
        break :blk s;
    };
    pub const help = face(.text, 13.3, -0.098);
    pub const choice = face(.medium, 13.44, -0.098);
    pub const nav = face(.medium, 15.12, -0.1512);
    pub const search = face(.text, 15, -0.07);
    pub const window = face(.bold, 15, -0.07);
    pub const title = face(.bold, 23, -0.874);
    pub const crumb = face(.text, 18, -0.36);
    pub const head = face(.bold, 14.84, -0.1484);
    pub const count = face(.medium, 15, -0.098);
    pub const brand = face(.bold, 25.2, -1.008);
    pub const wall = face(.medium, 13.5, -0.07);
    pub const key = face(.medium, 13, -0.098);
    pub const link = face(.medium, 13.44, -0.07);
    pub const ask = face(.bold, 18, -0.36);
    pub const said = face(.text, 15, -0.07);
    pub const body = face(.text, 14, -0.07);
    pub const strong = face(.medium, 14, -0.07);
    pub const small = face(.text, 13.3, -0.07);
    pub const big = face(.bold, 24, -0.07);
    pub const page = face(.bold, 18, -0.27);
    pub const code: Style = .{ .face = @import("fonts.zig").mono, .size = 15 };
    pub const many = blk: {
        var s = face(.text, 13.5, -0.07);
        s.tabular = true;
        break :blk s;
    };
};

/// All that open a list are as wide as each other, so they stand in one line.
pub const select_wide = 232;

/// In a choice where none is chosen yet.
const nothing = "Choose…";

/// What was done to something, for when the picture is finished.
pub const Todo = union(enum) {
    set: struct { id: Id, v: Value },
    slid: struct { id: Id, v: f32, let: bool },
    nudged: struct { id: Id, v: f32 },
    go: pages.Page,
    travel: i2,
    hit: usize,
    /// The list of a choice opens, or closes.
    menu: ?Id,
    answer: bool,
    enter: Id,
    /// Another wallpaper seen large, this one taken (0), or enough of it (null).
    look: ?i32,
    /// Another part of all wallpapers.
    shelf: state.Shelf,
};

pub const Press = struct { over: bool = false, down: bool = false, hit: bool = false, act: ?Act = null };

pub const View = struct {
    ui: *Ui,
    s: *Settings,
    app: *App,
    p: *const look.Pal,
    t: *const pal.Tint,
    w: f32,
    h: f32,
    rail: f32,
    left: f32,
    right: f32,
    /// How much of the words in the list is seen: none in a narrow window.
    words: f32 = 1,
    /// How far the search box is open there.
    search: f32 = 0,
    /// What can't be used now is seen less.
    dim: f32 = 1,
    todo: ?Todo = null,
    /// Where the row is that was found.
    found: ?Rect = null,

    pub fn does(v: *View, t: Todo) void {
        v.todo = t;
    }
    pub fn c(v: *const View, color: Color) Color {
        return if (v.dim == 1) color else color.fade(v.dim);
    }

    // ── words and grounds ────────────────────────────────────────────────────────────────────

    /// One line, as `kit.put`, but its letters stand where a browser puts them, as in the design: what is
    /// above and below the line are whole numbers first. Gives back its width.
    pub fn put(v: *View, s: Style, words: []const u8, x: f32, mid: f32, side: kit.Side, room: ?f32, color: Color) f32 {
        const f = v.ui.fonts.get(s.face);
        const size = kit.sized(s).size;
        const above = f.ascent(size);
        const high = f.lineHeight(size);
        const whole = (@round(above) - @round(high - above)) / 2;
        return kit.put(v.ui, s, words, x, mid + whole - above + high / 2, side, room, v.c(color));
    }
    pub fn wide(v: *View, s: Style, words: []const u8) f32 {
        return kit.wide(v.ui, s, words);
    }
    /// Words over as many lines as they need, `high` apart. Gives back how many there are.
    pub fn lines(v: *View, s: Style, words: []const u8, x: f32, y: f32, room: f32, high: f32, color: Color) usize {
        var out: [12][]const u8 = undefined;
        const n = @min(out.len, kit.wrap(v.ui.fonts, s, words, room, &out));
        for (out[0..n], 0..) |l, i| _ = v.put(s, l, x, y + high * (@as(f32, @floatFromInt(i)) + 0.5), .left, room + 0.5, color);
        return n;
    }
    pub fn box(v: *View, r: Rect, radius: f32, fill: Color, edge: ?Color) void {
        kit.box(v.ui, r, .{ .radius = radius, .exponent = look.exponent, .fill = v.c(fill), .border = if (edge) |e| .{ .width = kit.thin(v.ui), .color = v.c(e) } else .{} });
    }
    pub fn line(v: *View, x: f32, y: f32, w: f32) void {
        kit.level(v.ui, x, y, w, v.t.rule);
    }
    pub fn sign(v: *View, name: kit.Sign, x: f32, mid: f32, ink: Color) void {
        kit.signWith(v.ui, v.app, name, x, mid, v.c(ink), v.c(v.p.cool));
    }

    // ── pressing ─────────────────────────────────────────────────────────────────────────────

    /// Something that is pressed, with the mouse or with the keys.
    pub fn press(v: *View, id: Id, r: Rect) Press {
        const act = v.s.stop(id, r);
        const k = v.touch(id, r);
        return .{ .over = k.over, .down = k.down, .hit = k.hit or act == .press, .act = act };
    }
    /// Only with the mouse.
    pub fn touch(v: *View, id: Id, r: Rect) Press {
        const k = kit.pressN(v.ui, @tagName(id.what), id.n, kit.seen(v.app, r));
        kit.elementN(v.ui, @tagName(id.what), id.n);
        if (k.hit) v.s.take(id);
        return .{ .over = k.over, .down = k.down, .hit = k.hit };
    }
    /// Round what the keys are on.
    pub fn ring(v: *View, id: Id, r: Rect, radius: f32) void {
        if (v.s.ringed and v.s.focused(id)) v.outline(r, radius, 0, v.p.cool);
    }
    /// A line 2 wide round something, `away` from it.
    pub fn outline(v: *View, r: Rect, radius: f32, away: f32, color: Color) void {
        const d = away + 2;
        kit.box(v.ui, .{ .x = r.x - d, .y = r.y - d, .w = r.w + 2 * d, .h = r.h + 2 * d }, .{ .radius = radius + d, .exponent = look.exponent, .border = .{ .width = 2, .color = color } });
    }

    // ── controls: each ends at `right`, its middle at `mid` ──────────────────────────────────

    pub fn toggle(v: *View, id: Id, right: f32, mid: f32, on: bool, off: bool) void {
        const r: Rect = .{ .x = right - 36, .y = mid - 10.5, .w = 36, .h = 21 };
        if (off) kit.elementN(v.ui, @tagName(id.what), id.n) else if (v.press(id, r).hit) v.does(.{ .set = .{ .id = id, .v = .{ .on = !on } } });
        const w = v.s.widget(id);
        if (!w.ready) w.track.jump(if (on) 1 else 0) catch {};
        w.ready = true;
        const t = v.app.slide(v.ui, &w.track, if (on) 1 else 0);
        const is = v.p.switched(t);
        kit.box(v.ui, r, .{ .radius = 10.5, .exponent = draw.circle_exponent, .fill = v.c(is[0]) });
        kit.circle(v.ui, r.x + 10.5 + 15 * t, mid, 7.5, v.c(is[1]));
        v.ring(id, r, 10.5);
    }

    /// Choices beside each other. The plate under the choice slides, and can be slid by hand.
    pub fn segmented(v: *View, id: Id, right: f32, mid: f32, names: []const []const u8, icons: ?[]const kit.Sign, now: ?usize, off: bool) void {
        const pad: f32 = 13;
        const extra: f32 = if (icons != null) 27 else 0;
        var place: [8][2]f32 = undefined;
        var all: f32 = 6 + 2 * @as(f32, @floatFromInt(names.len - 1));
        for (names, 0..) |n, i| {
            place[i][1] = v.wide(faces.choice, n) + extra + 2 * pad;
            all += place[i][1];
        }
        const r: Rect = .{ .x = right - all, .y = mid - 17.5, .w = all, .h = 35 };
        var x = r.x + 3;
        for (place[0..names.len]) |*q| {
            q[0] = x;
            x += q[1] + 2;
        }
        const s = &v.s.widget(id).slide;
        var new: ?usize = null;
        if (off) {
            kit.elementN(v.ui, @tagName(id.what), id.n);
            s.held = null;
        } else {
            if (v.s.stop(id, r)) |a| new = switch (a) {
                .less => (now orelse 1) -| 1,
                .more => @min(names.len - 1, if (now) |n| n + 1 else 0),
                .first => 0,
                .last => names.len - 1,
                else => null,
            };
            const h = kit.handleN(v.ui, @tagName(id.what), id.n, kit.seen(v.app, r));
            new = dragged(v, h, s, r, place[0..names.len], now) orelse new;
            kit.elementN(v.ui, @tagName(id.what), id.n);
            if (h.held) v.s.take(id);
        }
        const under = plateOf(s, place[0..names.len], now);
        const near = if (under) |u| u.near else null;
        v.box(r, pal.card, v.p.flat, null);
        if (under) |u| {
            const plate: Rect = .{ .x = v.app.slideIn(v.ui, &s.x, u.to[0], 1.4), .y = r.y + 3, .w = v.app.slideIn(v.ui, &s.w, u.to[1], 1.4), .h = 29 };
            v.ui.list.box(plate, .{ .radius = look.inner, .exponent = look.exponent, .fill = v.c(v.t.plate) }, .{ .dy = 1, .blur = 3, .color = v.c(Color.black.withAlpha(0.13)) }) catch |e| v.ui.fail(e);
            v.box(plate, look.inner, .transparent, v.p.flat);
        }
        for (names, 0..) |n, i| {
            const ink = if (near == i) v.p.ink else v.p.sub;
            if (icons) |k| v.sign(k[i], place[i][0] + pad + 10, mid, ink);
            _ = v.put(faces.choice, n, place[i][0] + pad + extra, mid - 0.4, .left, null, ink);
        }
        v.ring(id, r, pal.card);
        if (new) |n| if (n != now) v.does(.{ .set = .{ .id = id, .v = .{ .pick = n } } });
    }

    /// Two circles of colour before each name. They stand apart, and have an edge each.
    pub fn colors(v: *View, id: Id, right: f32, mid: f32, names: []const []const u8, now: ?usize) void {
        const pairs = [_][2]u24{ .{ 0x6179ff, 0xff8045 }, .{ 0x6179ff, 0xfa519c }, .{ 0x0f9c6d, 0x6ff5bd } };
        var all: f32 = 6 * @as(f32, @floatFromInt(names.len - 1));
        for (names) |n| all += v.wide(faces.choice, n) + 58;
        const whole: Rect = .{ .x = right - all, .y = mid - 16, .w = all, .h = 32 };
        if (v.s.stop(id, whole)) |a| {
            const k = now orelse 0;
            const next = switch (a) {
                .less => k -| 1,
                .more => @min(names.len - 1, k + 1),
                .first => 0,
                .last => names.len - 1,
                else => k,
            };
            if (next != k) v.does(.{ .set = .{ .id = id, .v = .{ .pick = next } } });
        }
        var x = whole.x;
        for (names, 0..) |n, i| {
            const r: Rect = .{ .x = x, .y = whole.y, .w = v.wide(faces.choice, n) + 58, .h = 32 };
            x += r.w + 6;
            const k = kit.pressN(v.ui, "colour", i, kit.seen(v.app, r));
            kit.elementN(v.ui, "colour", i);
            if (k.hit) {
                v.s.take(id);
                if (now != i) v.does(.{ .set = .{ .id = id, .v = .{ .pick = i } } });
            }
            const on = now == i;
            v.box(r, 8, if (on) v.p.flat else if (k.over) v.p.over else .transparent, if (on) v.p.hot else v.t.rule);
            for (pairs[i], 0..) |q, j| kit.circle(v.ui, r.x + 21 + 8 * @as(f32, @floatFromInt(j)), mid, 7, .hex(q));
            _ = v.put(faces.choice, n, r.x + 44, mid - 0.4, .left, null, if (on or k.over) v.p.ink else v.p.sub);
            if (on) v.ring(id, r, 6);
        }
    }

    pub fn buttonWidth(v: *View, words: []const u8, mark: bool) f32 {
        return v.wide(faces.choice, words) + 24 + @as(f32, if (mark) 23 else 0);
    }
    /// `x`: where it begins. True: it was pressed.
    pub fn button(v: *View, id: Id, x: f32, mid: f32, high: f32, words: []const u8, mark: ?kit.Sign, ready: bool) bool {
        return v.buttonOn(id, x, mid, high, words, mark, ready, false);
    }
    /// `full`: brighter, and without an edge, where it stands alone on a plain ground.
    pub fn buttonOn(v: *View, id: Id, x: f32, mid: f32, high: f32, words: []const u8, mark: ?kit.Sign, ready: bool, full: bool) bool {
        const r: Rect = .{ .x = x, .y = mid - high / 2, .w = v.buttonWidth(words, mark != null), .h = high };
        const k: Press = if (ready) v.press(id, r) else .{};
        if (!ready) kit.elementN(v.ui, @tagName(id.what), id.n);
        const was = v.dim;
        if (!ready) v.dim *= 0.4;
        defer v.dim = was;
        const over = k.over or k.down;
        v.box(r, pal.button, if (full) (if (over) v.p.track else v.p.on) else if (over) v.p.on else v.p.flat, if (full) null else v.t.rule);
        if (mark) |m| v.sign(m, x + 20, mid, v.p.ink);
        _ = v.put(faces.choice, words, x + 12 + @as(f32, if (mark != null) 23 else 0), mid - 0.4, .left, null, v.p.ink);
        v.ring(id, r, pal.button);
        return k.hit;
    }
    /// The one a question is about.
    pub fn solid(v: *View, id: Id, x: f32, mid: f32, high: f32, words: []const u8, ready: bool) bool {
        const r: Rect = .{ .x = x, .y = mid - high / 2, .w = v.buttonWidth(words, false), .h = high };
        const k: Press = if (ready) v.press(id, r) else .{};
        if (!ready) kit.elementN(v.ui, @tagName(id.what), id.n);
        const was = v.dim;
        if (!ready) v.dim *= 0.4;
        defer v.dim = was;
        v.box(r, pal.button, if (k.over or k.down) v.p.hot.mix(v.p.ink, 0.12) else v.p.hot, null);
        _ = v.put(faces.choice, words, x + 12, mid - 0.4, .left, null, v.p.hot_ink);
        v.ring(id, r, pal.button);
        return k.hit;
    }

    /// Words that lead somewhere, with a sign before or after them. Their ground reaches 8 further.
    pub fn link(v: *View, id: Id, right: f32, mid: f32, words: []const u8, before: ?kit.Sign, after: ?kit.Sign) bool {
        const w = v.wide(faces.link, words);
        const lead: f32 = if (before != null) 23 else 0;
        const tail: f32 = if (after != null) 20 else 0;
        const r: Rect = .{ .x = right - w - lead - tail - 16, .y = mid - 14, .w = w + lead + tail + 16, .h = 28 };
        const k = v.press(id, r);
        if (k.over or k.down) v.box(r, look.inner, v.p.over, null);
        if (before) |b| v.sign(b, r.x + 16, mid, v.t.link);
        _ = v.put(faces.link, words, r.x + 8 + lead, mid, .left, null, v.t.link);
        if (after) |a| v.sign(a, r.right() - 16, mid, v.t.link);
        v.ring(id, r, look.inner);
        return k.hit;
    }

    /// One of many: what is chosen, and a small arrow. The list opens over the page (`menu` in view.zig).
    pub fn select(v: *View, id: Id, right: f32, mid: f32, names: []const []const u8, now: ?usize, off: bool, width: f32) void {
        const r: Rect = .{ .x = right - width, .y = mid - 16, .w = width, .h = 32 };
        const k: Press = if (off) .{} else v.press(id, r);
        if (off) kit.elementN(v.ui, @tagName(id.what), id.n);
        const open = if (v.s.menu) |*m| m.id.eql(id) else false;
        if (open) {
            // Hundreds of names are measured once, not for every picture.
            const w = v.s.widget(id);
            var sum: u64 = names.len << 32 | kit.type_now.version;
            for (names) |n| sum +%= n.len << 40;
            if (w.measured != sum) {
                w.measured = sum;
                w.wide = 0;
                for (names) |n| w.wide = @max(w.wide, v.wide(faces.choice, n));
            }
        }
        if (open) v.s.menu.?.r = r;
        if (k.hit) v.does(.{ .menu = if (open) null else id });
        v.box(r, pal.button, if (k.over or k.down or open) v.p.on else v.p.flat, v.t.rule);
        _ = v.put(faces.choice, if (now) |n| names[n] else nothing, r.x + 12, mid - 0.4, .left, width - 42, if (now == null) v.p.dim else v.p.ink);
        v.sign(.down, r.right() - 16, mid, if (v.p.light) v.p.dim.fade(0.7) else v.p.dim);
        v.ring(id, r, pal.button);
    }

    /// A line to slide along. Gives back nothing: it says what was done itself.
    pub fn slider(v: *View, id: Id, x: f32, mid: f32, w: f32, low: f32, high: f32, step: f32, value: f32, quiet: bool, off: bool, full: ?f32) void {
        var over: f32 = 0;
        const r: Rect = .{ .x = x, .y = mid - 12, .w = w, .h = 24 };
        var at = value;
        if (off) kit.elementN(v.ui, @tagName(id.what), id.n) else {
            if (v.s.stop(id, .{ .x = x, .y = mid - 8, .w = w, .h = 16 })) |a| {
                const by = @max(step, 1);
                const next = std.math.clamp(switch (a) {
                    .less, .down => value - by,
                    .more, .up => value + by,
                    .first => low,
                    .last => high,
                    .press => value,
                }, low, high);
                if (next != value) v.does(.{ .nudged = .{ .id = id, .v = next } });
                at = next;
            }
            const h = kit.handleN(v.ui, @tagName(id.what), id.n, kit.seen(v.app, r));
            while (v.ui.dragged(h)) |d| {
                if (d.phase == .grab) v.s.take(id);
                if (d.phase != .cancel) {
                    at = low + @round(kit.part(d.x, x, w) * (high - low) / step) * step;
                }
                v.does(.{ .slid = .{ .id = id, .v = at, .let = d.phase == .release or d.phase == .cancel } });
            }
            over = v.app.grip.of(v.ui, v.app, kit.hash(@tagName(id.what)) +% id.n, h.hovered or h.held);
            kit.elementN(v.ui, @tagName(id.what), id.n);
        }
        const up = kit.rail(v.ui, v.p, .{ .x = x, .mid = mid, .w = w, .at = (at - low) / (high - low), .full = full, .quiet = quiet, .over = over, .seen = v.dim });
        v.ring(id, up, 2);
    }

    /// A field on a page. Its words are typed into `Settings.edit` while it has the keys.
    pub fn field(v: *View, id: Id, right: f32, mid: f32, words: []const u8, hint: []const u8) void {
        const width = @min(240, (v.right - v.left) * 0.45);
        const r: Rect = .{ .x = right - width, .y = mid - 16, .w = width, .h = 32 };
        _ = v.s.stop(id, r);
        const on = v.s.editing != null and v.s.editing.?.eql(id);
        if (!on) {
            const k = v.touch(id, r);
            if (k.down or k.hit) v.does(.{ .enter = id });
        } else kit.elementN(v.ui, @tagName(id.what), id.n);
        v.box(r, pal.button, if (on) v.t.content else v.p.flat, if (on) v.p.cool else v.t.rule);
        if (on) {
            v.typing("words", r, 12, 12, faces.choice, &v.s.edit, hint, true);
        } else _ = v.put(faces.choice, if (words.len > 0) words else hint, r.x + 12, mid - 0.4, .left, width - 24, if (words.len > 0) v.p.ink else v.p.dim);
    }

    /// Words that are being typed, with the caret and what is selected. `on`: it has the keys.
    pub fn typing(v: *View, name: []const u8, r: Rect, in: f32, out: f32, s: Style, f: *zui.Field, hint: []const u8, on: bool) void {
        const words = f.text();
        const room: Rect = .{ .x = r.x + in, .y = r.y + 1, .w = r.w - in - out, .h = r.h - 2 };
        // The end that is typed at is always in sight.
        const x = room.x - if (on) @max(0, v.wide(s, words[0..f.caret]) - room.w + 3) else 0;
        const h = v.ui.handle(name, kit.seen(v.app, r));
        if (h.hovered or h.held) v.s.over_words = true;
        while (v.ui.dragged(h)) |d| if (d.phase == .grab or d.phase == .move) {
            if (d.phase == .grab and !on) v.does(.{ .enter = .{ .what = .search } });
            caretTo(v, s, f, d.x - x, d.phase == .move);
            v.ui.refresh();
        };
        kit.element(v.ui, name);
        kit.clip(v.ui, room);
        defer kit.unclip(v.ui);
        const mid = r.y + r.h / 2;
        const q = f.range();
        if (on and q[0] != q[1]) {
            const a = v.wide(s, words[0..q[0]]);
            v.box(.{ .x = x + a, .y = mid - 10, .w = v.wide(s, words[0..q[1]]) - a, .h = 20 }, 3, v.p.cool.withAlpha(0.35), null);
        }
        _ = v.put(s, if (words.len > 0) words else hint, x, mid, .left, null, if (words.len > 0) v.p.ink else v.p.sub);
        if (on and q[0] == q[1]) kit.box(v.ui, .{ .x = kit.onPixel(v.ui, x + v.wide(s, words[0..f.caret])), .y = mid - 9, .w = 2 * kit.thin(v.ui), .h = 18 }, .{ .fill = v.p.hot });
    }

    /// 1 to 10: up to the choice they are bright.
    pub fn count(v: *View, id: Id, right: f32, mid: f32, now: u8, off: bool) void {
        const r: Rect = .{ .x = right - 318, .y = mid - 16, .w = 318, .h = 32 };
        if (!off) if (v.s.stop(id, r)) |a| {
            const next: u8 = switch (a) {
                .less => @max(1, now - 1),
                .more => @min(10, now + 1),
                .first => 1,
                .last => 10,
                else => now,
            };
            if (next != now) v.does(.{ .set = .{ .id = id, .v = .{ .pick = next - 1 } } });
        };
        for (0..10) |i| {
            const q: Rect = .{ .x = r.x + 32 * @as(f32, @floatFromInt(i)), .y = r.y, .w = 30, .h = 32 };
            const k: kit.Press = if (off) .{ .over = false, .down = false, .hit = false } else kit.pressN(v.ui, "count", i, kit.seen(v.app, q));
            kit.elementN(v.ui, "count", i);
            if (k.hit) {
                v.s.take(id);
                if (i + 1 != now) v.does(.{ .set = .{ .id = id, .v = .{ .pick = i } } });
            }
            if (i + 1 == now) v.box(q, look.inner, v.p.on, null) else if (k.over or k.down) v.box(q, look.inner, v.p.over, null);
            var b: [3]u8 = undefined;
            _ = v.put(faces.count, std.fmt.bufPrint(&b, "{d}", .{i + 1}) catch "", q.x + 15, mid, .middle, null, if (i < now) v.p.ink else v.p.dim);
            if (i + 1 == now) v.ring(id, q, look.inner);
        }
    }

    /// A shortcut, each of its keys on a plate of its own.
    pub fn keys(v: *View, id: Id, right: f32, mid: f32, words: []const u8) void {
        var all: f32 = 4;
        var it = std.mem.splitSequence(u8, words, " + ");
        while (it.next()) |w| all += v.wide(faces.key, w) + 20;
        const r: Rect = .{ .x = right - all, .y = mid - 16, .w = all, .h = 32 };
        const k = v.press(id, r);
        if (k.hit) v.does(.{ .set = .{ .id = id, .v = .press } });
        if (k.over or k.down) v.box(r, look.inner, v.p.on, null);
        _ = v.caps(r.x + 4, mid, words);
        v.ring(id, r, look.inner);
    }
    /// The keys alone. Gives back how wide they are.
    pub fn caps(v: *View, x0: f32, mid: f32, words: []const u8) f32 {
        var x = x0;
        var it = std.mem.splitSequence(u8, words, " + ");
        while (it.next()) |w| {
            const q: Rect = .{ .x = x, .y = mid - 12, .w = v.wide(faces.key, w) + 16, .h = 24 };
            // Their lower edge.
            kit.level(v.ui, q.x + 3, q.bottom(), q.w - 6, v.c(v.p.track));
            v.box(q, look.inner, v.p.flat, null);
            _ = v.put(faces.key, w, q.x + 8, mid, .left, null, v.p.txt);
            x += q.w + 4;
        }
        return x - 4 - x0;
    }
};

/// A plate taken by hand. Gives back where it was let go.
fn dragged(v: *View, h: zui.ui.drag.Handle, s: *state.Slide, r: Rect, place: []const [2]f32, now: ?usize) ?usize {
    var new: ?usize = null;
    while (v.ui.dragged(h)) |d| switch (d.phase) {
        .grab => s.from = if (now) |n| (if (d.x >= place[n][0] and d.x < place[n][0] + place[n][1]) d.x - middle(place[n]) else 0) else 0,
        .move => if (s.held != null or @abs(d.dx) >= 4) {
            s.held = std.math.clamp(d.x - s.from, middle(place[0]), middle(place[place.len - 1]));
        },
        .release => {
            const at = s.held orelse d.x;
            if (s.held != null or r.contains(d.x, d.y)) new = nearest(place, at);
            s.held = null;
        },
        .cancel => s.held = null,
    };
    return new;
}
/// Where the plate is to be: under the choice, or in the hand; and which one it is nearest to.
fn plateOf(s: *state.Slide, place: []const [2]f32, now: ?usize) ?struct { near: usize, to: [2]f32 } {
    if (s.held) |at| {
        var i: usize = 0;
        while (i + 2 < place.len and at > middle(place[i + 1])) i += 1;
        const j = @min(i + 1, place.len - 1);
        const long = middle(place[j]) - middle(place[i]);
        const w = zui.motion.mix(place[i][1], place[j][1], if (long > 0) (at - middle(place[i])) / long else 0);
        const to: [2]f32 = .{ at - w / 2, w };
        s.x.jump(to[0]) catch {};
        s.w.jump(to[1]) catch {};
        s.chosen = null;
        return .{ .near = nearest(place, at), .to = to };
    }
    const n = now orelse {
        s.ready = false;
        return null;
    };
    // Only another choice makes it slide. When the window gets wider it is there at once.
    if (!s.ready or (s.chosen == n and s.x.target != place[n][0])) {
        s.x.jump(place[n][0]) catch {};
        s.w.jump(place[n][1]) catch {};
        s.ready = true;
    }
    s.chosen = n;
    return .{ .near = n, .to = place[n] };
}
fn middle(q: [2]f32) f32 {
    return q[0] + q[1] / 2;
}
fn nearest(place: []const [2]f32, at: f32) usize {
    var best: usize = 0;
    for (place, 0..) |q, i| if (@abs(middle(q) - at) < @abs(middle(place[best]) - at)) {
        best = i;
    };
    return best;
}

/// Puts the caret where `x` means: between two letters, never inside one.
fn caretTo(v: *View, s: Style, f: *zui.Field, x: f32, pick: bool) void {
    const words = f.text();
    var before: f32 = 0;
    f.place(0, pick);
    while (f.caret < words.len) {
        const at = f.caret;
        f.move(.on, .letter, pick);
        const after = v.wide(s, words[0..f.caret]);
        if (x < (before + after) / 2) return f.place(at, pick);
        before = after;
    }
}
