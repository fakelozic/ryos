//! What ghost-kitty looks like: the tabs as in Folio, the letters, and the menu. It only draws, and
//! says what lies where (`Hit`).

const std = @import("std");
const zui = @import("zui");
const vt = @import("vt");
const Tab = @import("tab.zig").Tab;
const Grid = @import("tab.zig").Grid;
const theme = @import("theme.zig");
const fonts_mod = @import("fonts.zig");
const find = @import("find.zig");

const draw = zui.draw;
const text = zui.text;
const Color = draw.Color;
const Rect = draw.Rect;
const Face = fonts_mod.Face;
const Letters = fonts_mod.Letters;
const window_buttons = zui.ui.window_buttons;
const WindowButtons = zui.ui.WindowButtons;
pub const WindowButton = window_buttons.Button;

/// How solid the window is over the desktop's blur, if the settings don't say. Even over a white window
/// every colour of Glow keeps a contrast of 4.5 (but the grey, which hasn't got it without glass either).
pub const solid = 0.85;
const curve = 3.3;

pub const bar = WindowButtons.bar;
const pad = 8;
/// The words of the bar and the menu.
const small = 13;
const hint = 11;
const menu_row = 28;
/// A tab is this wide, whatever it says, until there are too many for that.
const tab_w = 140;
/// The most letters in a row.
const most_cols = 2000;
/// A new tab grows, and the others make room, in this time.
const moving_ns = 160 * std.time.ns_per_ms;

fn color(c: vt.color.RGB) Color {
    return .hex(@as(u24, c.r) << 16 | @as(u24, c.g) << 8 | c.b);
}

/// What the mouse is on.
pub const Hit = union(enum) {
    none,
    tab: usize,
    tab_close: usize,
    plus,
    /// The empty part of the bar.
    bar,
    button: WindowButton,
    /// The button that opens the list of themes, and a row of it: 0 is "Config".
    themes,
    theme: usize,
    /// A letter.
    cell,
    copy,
    paste,
    find,
    /// The menu's edge, or a question's.
    menu,
    finder: Finder.Part,
    yes,
    no,
    notice,
};

/// Something to be answered before it goes on.
pub const Question = struct {
    title: []const u8,
    detail: []const u8,
    /// The words it is about.
    quote: ?[]const u8 = null,
    yes: []const u8,
};

/// The list of themes: first what the settings say, then every theme there is.
pub const Themes = struct {
    own: *const theme.Scheme,
    /// Which row is in use, and which one the arrow keys or the pointer are at.
    now: usize,
    at: usize,

    pub const rows = 1 + theme.all.len;
};

/// The box in which one says what to look for.
pub const Finder = struct {
    field: *const zui.Field,
    typing: bool,
    /// Which hit it is at, and of how many.
    count: []const u8,
    /// At the lower edge.
    low: bool,

    pub const Part = enum { box, field, older, newer, close };
};

pub const Look = struct {
    letters: *Letters,
    scheme: theme.Scheme,
    /// One letter's size, whole pixels.
    w: f32 = 8,
    h: f32 = 17,
    px: f32 = 14,
    menu_w: f32 = 0,
    /// What a letter of the plain and the bold face lacks to fill its cell; null if they aren't all alike, and
    /// each must be put in its place by itself.
    gaps: [2]?f32 = .{ null, null },
    size: [2]f32 = .{ 0, 0 },
    /// Where the tabs are, and after them the button for a new one.
    places: [max_tabs + 1]Place = undefined,
    tabs: usize = 0,
    /// When the tabs began to move, while they do.
    began: ?u64 = null,

    /// One waits at each for its program; the window's loop has room for so many.
    pub const max_tabs = 12;
    const gap = 2;
    const starts = 6;
    const slot = bar - 10;
    const icon = 1.1 * small;
    const plus_w = 1.26 * small + 16;

    /// A place on its way from one to another.
    const Place = struct {
        id: u64,
        x: f32,
        w: f32,
        from: [2]f32,
        to: [2]f32,
    };

    pub fn init(letters: *Letters, scheme: theme.Scheme, px: f32) Look {
        var l: Look = .{ .letters = letters, .scheme = scheme };
        l.measure(px);
        return l;
    }

    /// Works out the sizes that come from the font, at `px`.
    pub fn measure(l: *Look, px: f32) void {
        const fonts = &l.letters.fonts;
        l.px = px;
        l.w = @max(@ceil(text.measure(fonts, .{ .size = px }, "M")), 1);
        // Without a gap, so that lines drawn with letters meet.
        l.h = @max(@ceil(fonts.get(0).lineHeight(px)), 1);
        for (&l.gaps, 0..) |*lack, face| lack.* = l.gapOf(@intCast(face));
        // As wide as its words.
        var words = [_]f32{ 0, 0 };
        for (menu_rows) |row| for (&words, row, [_]f32{ small, hint }) |*most, word, size| {
            most.* = @max(most.*, @ceil(l.width(size, word)));
        };
        l.menu_w = words[0] + 26 + words[1] + 2 * 10 + 2 * 5;
    }

    fn gapOf(l: *const Look, face: text.FaceId) ?f32 {
        const all = comptime blk: {
            var out: [95]u8 = undefined;
            for (&out, ' '..) |*c, i| c.* = @intCast(i);
            break :blk out;
        };
        const fonts = &l.letters.fonts;
        const one = text.measure(fonts, .{ .face = face, .size = l.px }, "M");
        for (0..all.len) |i| if (@abs(text.measure(fonts, .{ .face = face, .size = l.px }, all[i..][0..1]) - one) > 0.001) return null;
        // Pairs that stand closer in many fonts.
        const pairs = "AVAToTeLTYaPAWa";
        if (@abs(text.measure(fonts, .{ .face = face, .size = l.px }, pairs) - one * pairs.len) > 0.01) return null;
        return l.w - one;
    }

    fn width(l: *const Look, size: f32, words: []const u8) f32 {
        return text.measure(&l.letters.fonts, .{ .face = @backingInt(Face.sans), .size = size }, words);
    }

    pub fn grid(l: *const Look, size: [2]u32) Grid {
        const w = @as(f32, @floatFromInt(size[0])) - 2 * pad;
        const h = @as(f32, @floatFromInt(size[1])) - bar - 2 * pad;
        return .{
            .cols = @intFromFloat(std.math.clamp(@floor(w / l.w), 2, most_cols)),
            .rows = @intFromFloat(std.math.clamp(@floor(h / l.h), 1, 1000)),
            .w = @intFromFloat(l.w),
            .h = @intFromFloat(l.h),
        };
    }

    /// The place among the letters, from the first one's corner.
    pub fn inside(_: *const Look, x: f32, y: f32) [2]f32 {
        return .{ x - pad, y - bar - pad };
    }

    pub fn menuBox(l: *const Look, at: [2]f32) Rect {
        const w = l.menu_w;
        const h = menu_rows.len * menu_row + 10;
        return .{ .x = @max(@min(@round(at[0]), l.size[0] - w - 6), 0), .y = @max(@min(@round(at[1]), l.size[1] - h - 6), 0), .w = w, .h = h };
    }

    /// A question's box and its two buttons: yes, no.
    fn questionBox(l: *const Look, q: *const Question) [3]Rect {
        const w = @min(360, l.size[0] - 24);
        const h: f32 = if (q.quote == null) 116 else 152;
        const box: Rect = .{ .x = @round((l.size[0] - w) / 2), .y = @round(@max((l.size[1] - h) * 0.4, bar)), .w = w, .h = h };
        const yes_w = @ceil(l.width(small, q.yes)) + 28;
        const no_w = @ceil(l.width(small, cancel)) + 28;
        const y = box.y + h - 18 - button_h;
        const yes: Rect = .{ .x = box.right() - 18 - yes_w, .y = y, .w = yes_w, .h = button_h };
        return .{ box, yes, .{ .x = yes.x - 8 - no_w, .y = y, .w = no_w, .h = button_h } };
    }
    const cancel = "Cancel";
    const button_h = 28;

    fn noticeBox(l: *const Look, words: []const u8) Rect {
        const w = @min(@ceil(l.width(small, words)) + 12 + 14 + icon + 10, l.size[0] - 20);
        return .{ .x = 10, .y = l.size[1] - 10 - 32, .w = w, .h = 32 };
    }

    /// What is open over the letters.
    fn themeButton(l: *const Look) Rect {
        const own: WindowButtons = .{ .width = l.size[0] };
        return .{ .x = l.size[0] - own.room() - 4 - plus_w, .y = 5, .w = plus_w, .h = slot };
    }

    fn themesBox(l: *const Look) struct { box: Rect, row: f32 } {
        const w = 230;
        const y = bar + 4;
        // In a window too low for them the rows stand closer.
        const row = @max(@min(menu_row, @floor((l.size[1] - y - 6 - 10) / Themes.rows)), 9);
        return .{ .box = .{ .x = @max(l.themeButton().right() - w, 6), .y = y, .w = w, .h = Themes.rows * row + 10 }, .row = row };
    }

    pub const Above = struct { menu: ?[2]f32 = null, themes: ?Themes = null, question: ?*const Question = null, notice: ?[]const u8 = null, finder: ?Finder = null };

    const FinderAt = struct { box: Rect, field: Rect, older: Rect, newer: Rect, close: Rect };
    const finder_h = 36;

    fn finderAt(l: *const Look, count: []const u8, low: bool) FinderAt {
        const w = @min(340, l.size[0] - 24);
        const box: Rect = .{ .x = l.size[0] - 12 - w, .y = if (low) l.size[1] - 12 - finder_h else bar + pad, .w = w, .h = finder_h };
        // Six from the edge all around, so that its corner follows the box's.
        const close: Rect = .{ .x = box.right() - 6 - 24, .y = box.y + 6, .w = 24, .h = 24 };
        const newer: Rect = .{ .x = close.x - 4 - 24, .y = close.y, .w = 24, .h = 24 };
        const older: Rect = .{ .x = newer.x - 24, .y = close.y, .w = 24, .h = 24 };
        const x = box.x + 10 + icon + 8;
        const counted = if (count.len > 0) @ceil(l.width(small, count)) + 10 else 0;
        return .{ .box = box, .field = .{ .x = x, .y = box.y, .w = @max(older.x - 8 - counted - x, 0), .h = box.h }, .older = older, .newer = newer, .close = close };
    }

    /// The first letter and the first row that the box leaves free at the upper edge.
    pub fn clear(l: *const Look) find.Spot {
        const box = l.finderAt("", false).box;
        const from = l.inside(box.x, box.y + box.h);
        return .{ .x = @intFromFloat(@max(@floor(from[0] / l.w), 0)), .y = @intFromFloat(@ceil(from[1] / l.h)) };
    }

    /// How far left its words are pushed, so that the caret stays in the field.
    fn fieldLeft(l: *const Look, d: *const Finder, r: Rect) f32 {
        return r.x - @max(0, l.width(small, d.field.text()[0..d.field.caret]) - r.w + 2);
    }

    /// Where in its words a click at `x` puts the caret.
    pub fn caretAt(l: *const Look, d: *const Finder, x: f32) usize {
        const s = d.field.text();
        const left = l.fieldLeft(d, l.finderAt(d.count, d.low).field);
        var best: usize = 0;
        var near = std.math.inf(f32);
        var i: usize = 0;
        while (true) {
            const far = @abs(left + l.width(small, s[0..i]) - x);
            if (far < near) {
                near = far;
                best = i;
            }
            if (i >= s.len) return best;
            i += 1;
            while (i < s.len and s[i] & 0xc0 == 0x80) i += 1;
        }
    }

    pub fn hit(l: *const Look, x: f32, y: f32, above: Above) Hit {
        if (above.question) |q| {
            const box, const yes, const no = l.questionBox(q);
            return if (yes.contains(x, y)) .yes else if (no.contains(x, y)) .no else if (box.contains(x, y)) .menu else .none;
        }
        if (above.menu) |at| {
            const box = l.menuBox(at);
            if (!box.contains(x, y)) return .none;
            const row = (y - box.y - 5) / menu_row;
            return if (row < 0 or row >= menu_rows.len) .menu else if (row < 1) .copy else if (row < 2) .paste else .find;
        }
        if (above.themes != null) {
            const at = l.themesBox();
            if (at.box.contains(x, y)) {
                const row = (y - at.box.y - 5) / at.row;
                return if (row < 0 or row >= Themes.rows) .menu else .{ .theme = @intFromFloat(row) };
            }
            return if (l.themeButton().contains(x, y)) .themes else .none;
        }
        if (above.notice) |words| if (l.noticeBox(words).contains(x, y)) return .notice;
        if (above.finder) |*d| {
            const at = l.finderAt(d.count, d.low);
            for ([_]Rect{ at.older, at.newer, at.close }, [_]Finder.Part{ .older, .newer, .close }) |r, part| if (r.contains(x, y)) return .{ .finder = part };
            if (at.box.contains(x, y)) return .{ .finder = if (x < at.older.x - 4) .field else .box };
        }
        if (y >= bar) return .cell;
        if (WindowButtons.under(&.{ .width = l.size[0] }, x, y)) |b| return .{ .button = b };
        if (l.themeButton().contains(x, y)) return .themes;
        if (l.tabs == 0) return .bar;
        for (l.places[0..l.tabs], 0..) |*p, i| if (x >= p.x and x < p.x + p.w)
            return if (x > p.x + p.w - 10 - icon - 4) .{ .tab_close = i } else .{ .tab = i };
        const plus = &l.places[l.tabs];
        return if (x >= plus.x and x < plus.x + plus.w) .plus else .bar;
    }

    pub const Scene = struct {
        tabs: []const *Tab,
        front: usize,
        /// Whose letters are seen: the one in front, or the one before it until that has something to show.
        shown: ?*Tab,
        over: Hit,
        above: Above,
        active: bool,
        maximized: bool,
        now: u64,
    };

    pub fn paint(l: *Look, list: *draw.List, size: [2]u32, s: *const Scene) !void {
        const c = &l.scheme;
        const w: f32 = @floatFromInt(size[0]);
        const resized = w != l.size[0];
        l.size = .{ w, @floatFromInt(size[1]) };
        list.reset();
        try list.element(key(.bar, 0));
        // Just enough to tell the bar from the letters.
        try list.box(.{ .x = 0, .y = 0, .w = w, .h = bar }, .{ .fill = if (c.light()) Color.black.withAlpha(0.03) else Color.white.withAlpha(0.016) }, null);
        const own: WindowButtons = .{ .width = w };
        for (std.enums.values(WindowButton), 1..) |which, i| {
            const r = own.at(which) orelse continue;
            try list.element(key(.bar, i));
            const over = s.over == .button and s.over.button == which;
            try window_buttons.draw(list, which, r, .{ .ink = c.muted(), .lit = .hex(c.accent), .plate = c.picked(), .active = s.active, .maximized = s.maximized, .over = if (over) 1 else 0 });
        }
        {
            const r = l.themeButton();
            const on = s.over == .themes or s.above.themes != null;
            try list.element(key(.bar, 8));
            if (on) try curved(list, r, 5, c.picked());
            try svg(list, if (c.light()) sun else moon, r.x + 8, r, 1.26 * small, if (on) .hex(c.accent) else c.muted());
        }
        l.arrange(s.tabs, w - starts - own.room() - 40 - 2 * plus_w, resized, s.now);
        try l.paintTabs(list, s);
        const elsewhere = s.above.question != null or if (s.above.finder) |*d| d.typing else false;
        if (s.shown) |tab| try l.paintLetters(list, tab, s.active and !elsewhere);
        if (s.above.finder) |*d| try l.paintFinder(list, d, s.over, s.active and s.above.question == null);
        if (s.above.notice) |words| try l.paintNotice(list, words, s.over == .notice);
        if (s.above.menu) |at| try l.paintMenu(list, at, s.over, s.tabs[s.front].t.screens.active.selection != null);
        if (s.above.themes) |*d| try l.paintThemes(list, d);
        if (s.above.question) |q| try l.paintQuestion(list, q, s.over);
    }

    /// Says where each tab belongs, and moves it there: a new one grows, and the others make room. Only a
    /// tab that came or went moves them; a window that gets another size has them in place at once.
    fn arrange(l: *Look, tabs: []const *Tab, room: f32, resized: bool, now: u64) void {
        const n = tabs.len;
        const w = std.math.clamp(@floor(room / f(n)) - gap, 20 + 2 * icon, tab_w);
        var next: [max_tabs + 1]Place = undefined;
        var same = l.tabs == n;
        var x: f32 = starts;
        var drawn: f32 = starts;
        for (next[0 .. n + 1], 0..) |*p, i| {
            const id = if (i < n) tabs[i].id else 0;
            const to: [2]f32 = .{ x, if (i < n) w else plus_w };
            const old: ?*const Place = for (l.places[0..if (l.tabs == 0) 0 else l.tabs + 1]) |*o| {
                if (o.id == id) break o;
            } else null;
            const from: [2]f32 = if (old) |o| .{ o.x, o.w } else .{ drawn, 0 };
            p.* = .{ .id = id, .x = from[0], .w = from[1], .from = from, .to = to };
            if (old == null or !std.meta.eql(old.?.to, to)) same = false;
            drawn = from[0] + from[1] + gap;
            x += w + gap;
        }
        if (!same) {
            l.began = if (l.tabs == 0 or resized) null else now;
            l.places = next;
            l.tabs = n;
        } else if (resized) l.began = null;
        const t = if (l.began) |b| @min(f(now -| b) / f(moving_ns), 1) else 1;
        const done = 1 - (1 - t) * (1 - t) * (1 - t);
        for (l.places[0 .. n + 1]) |*p| {
            p.x = @round(p.from[0] + (p.to[0] - p.from[0]) * done);
            p.w = @round(p.from[1] + (p.to[1] - p.from[1]) * done);
        }
        if (t == 1) l.began = null;
    }

    fn paintTabs(l: *Look, list: *draw.List, s: *const Scene) !void {
        const c = &l.scheme;
        const hot: Color = .hex(c.accent);
        for (s.tabs, l.places[0..s.tabs.len], 0..) |tab, *p, i| {
            const r: Rect = .{ .x = p.x, .y = 5, .w = p.w, .h = slot };
            const front = i == s.front;
            const on_close = s.over == .tab_close and s.over.tab_close == i;
            const on = on_close or (s.over == .tab and s.over.tab == i);
            try list.element(key(.tab, tab.id));
            if (r.w < 1) continue;
            if (front or on) try curved(list, r, 5, if (front) c.picked() else c.hover());
            // What is in it doesn't move while it grows: more of it is seen.
            try list.pushClip(r);
            const full: Rect = .{ .x = r.x, .y = r.y, .w = p.to[1], .h = r.h };
            // Where there is little room the name has it: no sign, and × only where it may be wanted.
            const narrow = full.w < 100;
            if (!narrow) try svg(list, "M5 7l5 5-5 5M12.5 17H19", r.x + 10, r, icon, if (front) hot else .hex(c.quiet));
            const crossed = !narrow or front or on;
            const close_x = full.right() - 10 - icon;
            const name_x: f32 = r.x + 10 + @as(f32, if (narrow) 0 else icon + 7);
            const name_end = if (crossed) close_x - 6 else full.right() - 8;
            _ = try l.put(list, name_x, r, small, if (on and !on_close) hot else if (front) c.ink() else c.muted(), tab.label(), name_end - name_x);
            if (crossed) try svg(list, "M7 7l10 10M17 7 7 17", close_x, r, icon, if (on_close) hot else if (front or on) c.muted() else c.faint());
            try list.popClip();
        }
        const p = &l.places[s.tabs.len];
        const r: Rect = .{ .x = p.x, .y = 5, .w = plus_w, .h = slot };
        try list.element(key(.bar, 9));
        if (s.over == .plus) try curved(list, r, 5, c.picked());
        try svg(list, "M12 5v14M5 12h14", r.x + 8, r, 1.26 * small, if (s.over == .plus) hot else c.muted());
    }

    const menu_rows = [_][2][]const u8{ .{ "Copy", "Ctrl+Shift+C" }, .{ "Paste", "Ctrl+Shift+V" }, .{ "Find", "Ctrl+Shift+F" } };

    fn sheet(l: *const Look, list: *draw.List, box: Rect) !void {
        try list.box(box, .{ .radius = 11, .exponent = curve, .fill = l.scheme.sheet(), .border = .{ .width = 1, .color = l.scheme.line() } }, .{ .dy = 8, .blur = 24, .color = Color.black.withAlpha(if (l.scheme.light()) 0.18 else 0.4) });
    }

    fn paintMenu(l: *const Look, list: *draw.List, at: [2]f32, over: Hit, can_copy: bool) !void {
        const c = &l.scheme;
        const box = l.menuBox(at);
        try list.element(key(.menu, 0));
        try l.sheet(list, box);
        const can = [_]bool{ can_copy, true, true };
        const under = [_]bool{ over == .copy, over == .paste, over == .find };
        for (menu_rows, can, under, 0..) |row, able, here, i| {
            const r: Rect = .{ .x = box.x + 5, .y = box.y + 5 + menu_row * f(i), .w = box.w - 10, .h = menu_row };
            const on = able and here;
            try list.element(key(.menu, i + 1));
            if (on) try curved(list, r, 5, c.picked());
            _ = try l.put(list, r.x + 10, r, small, if (!able) c.faint().fade(0.7) else if (on) .hex(c.accent) else c.ink(), row[0], null);
            _ = try l.put(list, r.right() - 10 - l.width(hint, row[1]), r, hint, c.faint().fade(if (able) 0.85 else 0.6), row[1], null);
        }
    }

    const sun = "M16.5 12a4.5 4.5 0 1 1-9 0 4.5 4.5 0 1 1 9 0M12 2.25v1.5M12 20.25v1.5M2.25 12h1.5M20.25 12h1.5M5.1 5.1l1.1 1.1M17.8 17.8l1.1 1.1M5.1 18.9l1.1-1.1M17.8 6.2l1.1-1.1";
    const moon = "M20.7 14.1A9 9 0 0 1 9.9 3.3a9 9 0 1 0 10.8 10.8z";

    /// As Text Editor's: the one in use has a line in front, and each shows four of its colours.
    fn paintThemes(l: *const Look, list: *draw.List, d: *const Themes) !void {
        const c = &l.scheme;
        const at = l.themesBox();
        try list.element(key(.themes, 0));
        try l.sheet(list, at.box);
        for (0..Themes.rows) |i| {
            const s = if (i == 0) d.own else &theme.all[i - 1];
            const r: Rect = .{ .x = at.box.x + 5, .y = at.box.y + 5 + at.row * f(i), .w = at.box.w - 10, .h = at.row };
            const mid = r.y + r.h / 2;
            try list.element(key(.themes, i + 1));
            if (d.at == i) try curved(list, r, 5, c.hover());
            if (d.now == i) try list.box(.{ .x = r.x, .y = mid - 8, .w = 2, .h = 16 }, .{ .radius = 1, .fill = .hex(c.accent) }, null);
            _ = try l.put(list, r.x + 12, r, small, if (d.now == i) .hex(c.accent) else c.ink(), if (i == 0) "Config" else s.name, null);
            for ([_]u24{ s.accent, s.ansi[5], s.ansi[6], s.quiet }, 0..) |one, k|
                try list.box(.{ .x = r.right() - 10 - 9 * f(4 - k) + 2, .y = mid - 5, .w = 7, .h = 10 }, .{ .radius = 1, .fill = .hex(one) }, null);
        }
    }

    fn paintQuestion(l: *const Look, list: *draw.List, q: *const Question, over: Hit) !void {
        const c = &l.scheme;
        const box, const yes, const no = l.questionBox(q);
        try list.element(key(.question, 0));
        try list.box(.{ .x = 0, .y = 0, .w = l.size[0], .h = l.size[1] }, .{ .fill = Color.black.withAlpha(0.22) }, null);
        try l.sheet(list, box);
        const room = box.w - 40;
        _ = try l.put(list, box.x + 20, .{ .x = box.x, .y = box.y + 16, .w = box.w, .h = 20 }, 14, c.ink(), q.title, room);
        _ = try l.put(list, box.x + 20, .{ .x = box.x, .y = box.y + 38, .w = box.w, .h = 18 }, small, c.muted(), q.detail, room);
        if (q.quote) |words| {
            const r: Rect = .{ .x = box.x + 18, .y = box.y + 66, .w = box.w - 36, .h = 26 };
            try curved(list, r, 5, .hex(c.background));
            const face = l.letters.fonts.get(0);
            _ = try text.render.addText(list, &l.letters.fonts, .{ .size = 12.5 }, r.x + 9, r.y + @round((r.h - face.lineHeight(12.5)) / 2), c.ink(), words, r.w - 18);
        }
        for ([_]Rect{ yes, no }, [_][]const u8{ q.yes, cancel }, [_]bool{ over == .yes, over == .no }, 0..) |r, words, here, i| {
            try list.element(key(.question, i + 1));
            // The one Enter means is marked.
            if (i == 0 or here) try curved(list, r, 5, if (here) c.line() else c.picked());
            _ = try l.put(list, r.x + 14, r, small, if (i == 0) .hex(c.accent) else c.ink(), words, null);
        }
    }

    fn paintNotice(l: *const Look, list: *draw.List, words: []const u8, over: bool) !void {
        const c = &l.scheme;
        const r = l.noticeBox(words);
        try list.element(key(.notice, 0));
        try list.box(r, .{ .radius = 8, .exponent = curve, .fill = c.sheet(), .border = .{ .width = 1, .color = c.line() } }, .{ .dy = 4, .blur = 14, .color = Color.black.withAlpha(0.25) });
        const x = r.right() - 10 - icon;
        _ = try l.put(list, r.x + 12, r, small, c.ink(), words, x - 8 - r.x - 12);
        try svg(list, "M7 7l10 10M17 7 7 17", x, r, icon, if (over) .hex(c.accent) else c.muted());
    }

    fn paintFinder(l: *const Look, list: *draw.List, d: *const Finder, over: Hit, active: bool) !void {
        const c = &l.scheme;
        const at = l.finderAt(d.count, d.low);
        const part: ?Finder.Part = if (over == .finder) over.finder else null;
        try list.element(key(.finder, 0));
        try list.box(at.box, .{ .radius = 11, .exponent = curve, .fill = c.sheet(), .border = .{ .width = 1, .color = c.line() } }, .{ .dy = 4, .blur = 14, .color = Color.black.withAlpha(0.25) });
        try svg(list, "M10.5 4a6.5 6.5 0 1 0 0 13 6.5 6.5 0 0 0 0-13M15.3 15.3 20 20", at.box.x + 10, at.box, icon, c.muted());

        try list.element(key(.finder, 1));
        const on = d.typing and active;
        const r = at.field;
        const s = d.field.text();
        try list.pushClip(.{ .x = r.x - 1, .y = r.y, .w = r.w + 2, .h = r.h });
        if (s.len == 0) _ = try l.put(list, r.x + 2, r, small, c.faint(), "Find", null);
        const left = l.fieldLeft(d, r);
        const picked = d.field.range();
        const from = left + l.width(small, s[0..picked[0]]);
        const mid = r.y + r.h / 2;
        if (on and picked[0] != picked[1]) try list.box(.{ .x = from, .y = mid - 9, .w = left + l.width(small, s[0..picked[1]]) - from, .h = 18 }, .{ .radius = 2, .fill = Color.hex(c.accent).withAlpha(0.32) }, null);
        _ = try l.put(list, left, r, small, c.ink(), s, null);
        if (on and picked[0] == picked[1]) try list.box(.{ .x = @round(from), .y = mid - 8, .w = 1, .h = 16 }, .{ .fill = c.ink() }, null);
        try list.popClip();
        if (d.count.len > 0) _ = try l.put(list, r.right() + 10, r, small, c.muted(), d.count, null);

        for ([_]Rect{ at.older, at.newer, at.close }, [_]Finder.Part{ .older, .newer, .close }, [_][]const u8{ "M6 15l6-6 6 6", "M6 9l6 6 6-6", "M7 7l10 10M17 7 7 17" }, 2..) |b, which, path, i| {
            try list.element(key(.finder, i));
            if (part == which) try curved(list, b, 5, c.picked());
            try svg(list, path, b.x + (b.w - icon) / 2, b, icon, if (part == which) .hex(c.accent) else c.muted());
        }
    }

    /// Words in the middle of a row.
    fn put(l: *const Look, list: *draw.List, x: f32, r: Rect, size: f32, c: Color, words: []const u8, most: ?f32) !f32 {
        if (most) |m| if (m <= 0) return 0;
        const face = @backingInt(Face.sans);
        const fonts = &l.letters.fonts;
        return text.render.addText(list, fonts, .{ .face = face, .size = size }, x, r.y + @round((r.h - fonts.get(face).lineHeight(size)) / 2), c, words, most);
    }

    // ── The letters ──

    /// Letters next to each other that look alike, written in one go: a line of text is one or a few of them
    /// instead of a hundred.
    const Run = struct {
        buf: [256]u8 = undefined,
        len: usize = 0,
        /// Without the spaces at its end.
        ink: usize = 0,
        x: f32 = 0,
        face: Face = .mono,
        color: Color = undefined,

        fn add(r: *Run, l: *const Look, list: *draw.List, x: f32, top: f32, c: u8, face: Face, fg: Color) !void {
            if (r.len == r.buf.len or r.len > 0 and (r.face != face or !std.meta.eql(r.color, fg))) try r.end(l, list, top);
            if (r.len == 0) {
                r.x = x;
                r.face = face;
                r.color = fg;
            }
            r.buf[r.len] = c;
            r.len += 1;
            r.ink = r.len;
        }

        fn space(r: *Run) void {
            if (r.len == 0 or r.len == r.buf.len) return;
            r.buf[r.len] = ' ';
            r.len += 1;
        }

        fn end(r: *Run, l: *const Look, list: *draw.List, top: f32) !void {
            defer r.len = 0;
            if (r.len == 0) return;
            const style: text.Style = .{ .face = @backingInt(r.face), .size = l.px, .spacing = l.gaps[@backingInt(r.face)].? };
            // Every letter begins on a whole pixel, and what is lost in adding up must not put one before it.
            _ = try text.render.addMeasured(list, &l.letters.fonts, style, r.x + 1.0 / 64.0, top, r.color, r.buf[0..r.ink], l.w * f(r.ink), null);
        }
    };

    fn paintLetters(l: *const Look, list: *draw.List, tab: *Tab, active: bool) !void {
        const s = &tab.state;
        var room: [most_cols]Over = undefined;
        for (s.row_data.items(.cells), s.row_data.items(.selection), s.row_data.items(.highlights), 0..) |cells, marked, *hits, y| {
            try list.element(key(.row, y));
            const raw = cells.items(.raw);
            const row: Row = .{ .l = l, .s = s, .raw = raw, .styles = cells.items(.style), .overs = overOf(&room, raw, marked, hits.items), .y = y, .top = bar + pad + l.h * f(y) };
            try row.grounds(list);
            try row.letters(list, cells.items(.grapheme), active);
        }
        // How far back this is; at the end there is nothing to say.
        const sb = tab.t.screens.active.pages.scrollbar();
        if (sb.offset + sb.len < sb.total) {
            const all = l.size[1] - bar - 8;
            const h = @max(all * f(sb.len) / f(sb.total), 24);
            try list.element(key(.scroll, 0));
            try list.box(.{ .x = l.size[0] - 6, .y = bar + 4 + (all - h) * f(sb.offset) / f(sb.total - sb.len), .w = 3, .h = h }, .{ .radius = 1.5, .fill = l.scheme.faint().fade(0.6) }, null);
        }
    }
};

/// What lies over a letter's own ground.
const Over = enum { nothing, hit, selected, current };

/// That of each letter in a row: `hits` are what was found in it, `marked` the first and the last that are
/// selected. Null: nothing lies over any of them, as in most rows.
fn overOf(room: *[most_cols]Over, raw: []const vt.Cell, marked: ?[2]u16, hits: []const vt.RenderState.Highlight) ?[]const Over {
    if (hits.len == 0 and marked == null) return null;
    const overs = room[0..@min(raw.len, room.len)];
    @memset(overs, .nothing);
    for (hits) |h| {
        const what: Over = switch (@as(find.Mark, @fromBackingInt(h.tag))) {
            .hit => .hit,
            .current => .current,
        };
        const first = @min(h.range[0], overs.len);
        const end = @min(@as(usize, h.range[1]) + 1, overs.len);
        // The second half of a wide letter goes with the first.
        const last = if (end < overs.len and end > first and raw[end].wide == .spacer_tail) end + 1 else end;
        for (overs[first..@max(first, last)]) |*o| if (o.* != .current) {
            o.* = what;
        };
    }
    if (marked) |m| for (overs[@min(m[0], overs.len)..@min(@as(usize, m[1]) + 1, overs.len)]) |*o| if (o.* != .current) {
        o.* = .selected;
    };
    return overs;
}

/// One row of letters.
const Row = struct {
    l: *const Look,
    s: *const vt.RenderState,
    raw: []const vt.Cell,
    /// Only there for cells that have one.
    styles: []const vt.Style,
    /// What lies over each, if anything does over any.
    overs: ?[]const Over,
    y: usize,
    top: f32,

    fn style(r: *const Row, x: usize) vt.Style {
        return if (r.raw[x].style_id == 0) .{} else r.styles[x];
    }

    fn at(r: *const Row, x: usize) f32 {
        return pad + r.l.w * f(x);
    }

    inline fn over(r: *const Row, x: usize) Over {
        const overs = r.overs orelse return .nothing;
        return if (x < overs.len) overs[x] else .nothing;
    }

    /// The colour of it.
    fn ground(r: *const Row, what: Over) ?Color {
        return switch (what) {
            .nothing => null,
            .hit => r.l.scheme.found(),
            .selected => .hex(r.l.scheme.selection),
            .current => .hex(r.l.scheme.accent),
        };
    }

    /// What a program wrote on a ground of its own may not be seen on this one.
    fn inkOver(r: *const Row, what: Over, own: Color) Color {
        if (what == .current) return .hex(r.l.scheme.background);
        return if (draw.color.contrast(own, r.ground(what).?) < 2.5) r.l.scheme.ink() else own;
    }

    /// The backgrounds, one box for all that are alike. They come first: letters may reach over their cell.
    fn grounds(r: *const Row, list: *draw.List) !void {
        var x: usize = 0;
        while (x < r.raw.len) {
            const own = r.groundOf(x);
            const from = x;
            x += 1;
            while (x < r.raw.len and std.meta.eql(r.groundOf(x), own)) x += 1;
            if (own) |c| try list.box(.{ .x = r.at(from), .y = r.top, .w = r.l.w * f(x - from), .h = r.l.h }, .{ .fill = c }, null);
        }
    }

    fn groundOf(r: *const Row, x: usize) ?Color {
        if (r.ground(r.over(x))) |c| return c;
        const c = &r.raw[x];
        // Most have none.
        if (c.style_id == 0 and c.content_tag != .bg_color_palette and c.content_tag != .bg_color_rgb) return null;
        const st = r.style(x);
        const colors = &r.s.colors;
        if (st.flags.inverse) return color(st.fg(.{ .default = colors.foreground, .palette = &colors.palette }));
        return if (st.bg(c, &colors.palette)) |b| color(b) else null;
    }

    fn inkOf(r: *const Row, x: usize, st: *const vt.Style) Color {
        const colors = &r.s.colors;
        var fg = color(st.fg(.{ .default = colors.foreground, .palette = &colors.palette }));
        if (st.flags.inverse) fg = color(st.bg(&r.raw[x], &colors.palette) orelse colors.background);
        return if (st.flags.faint) fg.fade(0.6) else fg;
    }

    fn letters(r: *const Row, list: *draw.List, graphemes: []const []const u21, active: bool) !void {
        const l = r.l;
        const s = r.s;
        var run: Look.Run = .{};
        // What the last style came to: most are like the one before.
        var known: vt.Style = .{};
        var known_id: @TypeOf(r.raw[0].style_id) = 0;
        var ink = r.inkOf(0, &known);
        // And what became of that ink under what lies there.
        var under: struct { over: Over = .nothing, own: Color = undefined, ink: Color = undefined } = .{};
        const cursor: ?usize = if (s.cursor.viewport) |v| (if (s.cursor.visible and v.y == r.y) v.x else null) else null;
        for (r.raw, 0..) |*c, x| {
            // A cell's own ground may be in it, so one that is turned around is asked each time.
            if (c.style_id != known_id or known.flags.inverse) {
                known_id = c.style_id;
                known = r.style(x);
                ink = r.inkOf(x, &known);
            }
            var fg = ink;
            const cell: Rect = .{ .x = r.at(x), .y = r.top, .w = if (c.wide == .wide) 2 * l.w else l.w, .h = l.h };
            const what = r.over(x);
            if (what != .nothing) {
                if (under.over != what or !std.meta.eql(under.own, fg)) under = .{ .over = what, .own = fg, .ink = r.inkOver(what, fg) };
                fg = under.ink;
            }
            if (cursor == x) try r.paintCursor(list, cell, active, &fg);
            if (known.flags.underline != .none) try list.box(.{ .x = cell.x, .y = cell.y + cell.h - 2, .w = cell.w, .h = 1 }, .{ .fill = fg }, null);
            if (known.flags.strikethrough) try list.box(.{ .x = cell.x, .y = cell.y + @round(cell.h / 2), .w = cell.w, .h = 1 }, .{ .fill = fg }, null);
            const letter = if (c.content_tag == .codepoint or c.content_tag == .codepoint_grapheme) c.content.codepoint.data else 0;
            const face: Face = if (known.flags.bold) .bold else .mono;
            if (letter <= ' ' or known.flags.invisible) {
                run.space();
            } else if (letter < 0x7f and c.content_tag == .codepoint and l.gaps[@backingInt(face)] != null) {
                try run.add(l, list, cell.x, r.top, @intCast(letter), face, fg);
            } else {
                run.space();
                if (!try joined(list, cell, letter, fg)) try r.single(list, cell, letter, if (c.content_tag == .codepoint_grapheme) graphemes[x] else &.{}, face, fg);
            }
        }
        try run.end(l, list, r.top);
    }

    /// The cursor, and in what colour the letter in it is seen.
    fn paintCursor(r: *const Row, list: *draw.List, cell: Rect, active: bool, fg: *Color) !void {
        const c = &r.s.colors;
        const sign = color(c.cursor orelse c.foreground);
        switch (if (active) r.s.cursor.visual_style else .block_hollow) {
            .block => {
                try list.box(cell, .{ .radius = 2, .fill = sign }, null);
                fg.* = color(c.background);
            },
            .block_hollow => try list.box(cell, .{ .radius = 2, .border = .{ .width = 1, .color = r.l.scheme.faint() } }, null),
            .bar => try list.box(.{ .x = cell.x, .y = cell.y, .w = 2, .h = cell.h }, .{ .fill = sign }, null),
            .underline => try list.box(.{ .x = cell.x, .y = cell.y + cell.h - 2, .w = cell.w, .h = 2 }, .{ .fill = sign }, null),
        }
    }

    /// A letter by itself, with the marks on it.
    fn single(r: *const Row, list: *draw.List, cell: Rect, letter: u21, marks: []const u21, face: Face, fg: Color) !void {
        const l = r.l;
        const fonts = &l.letters.fonts;
        var words: [64]u8 = undefined;
        var n: usize = std.unicode.utf8Encode(letter, &words) catch return;
        for (marks) |more| {
            if (n + 4 > words.len) break;
            n += std.unicode.utf8Encode(more, words[n..]) catch break;
        }
        const from = l.letters.faceFor(face, letter) orelse return;
        // A letter of another font stands on the same line as the others.
        const down = if (from == @backingInt(face)) 0 else fonts.get(@backingInt(face)).ascent(l.px) - fonts.get(from).ascent(l.px);
        _ = try text.render.addText(list, fonts, .{ .face = from, .size = l.px }, cell.x, cell.y + down, fg, words[0..n], null);
    }
};

fn f(n: usize) f32 {
    return @floatFromInt(n);
}

fn key(kind: enum(u8) { bar, tab, menu, row, scroll, question, notice, finder, themes }, n: u64) u64 {
    return @as(u64, @backingInt(kind)) << 48 | n;
}

fn curved(list: *draw.List, r: Rect, radius: f32, fill: Color) !void {
    try list.box(r, .{ .radius = radius, .exponent = curve, .fill = fill }, null);
}

fn svg(list: *draw.List, d: []const u8, x: f32, r: Rect, size: f32, c: Color) !void {
    try list.svg(.{ .x = x, .y = r.y + (r.h - size) / 2, .w = size, .h = size }, .{ 24, 24 }, d, .{ .stroke = c, .stroke_width = 1.7 });
}

/// The arms of a line drawn with letters: left, right, up, down.
fn arms(c: u21) ?[4]bool {
    return switch (c) {
        '─', '━' => .{ true, true, false, false },
        '│', '┃' => .{ false, false, true, true },
        '┌', '┏' => .{ false, true, false, true },
        '┐', '┓' => .{ true, false, false, true },
        '└', '┗' => .{ false, true, true, false },
        '┘', '┛' => .{ true, false, true, false },
        '├', '┣' => .{ false, true, true, true },
        '┤', '┫' => .{ true, false, true, true },
        '┬', '┳' => .{ true, true, false, true },
        '┴', '┻' => .{ true, true, true, false },
        '┼', '╋' => .{ true, true, true, true },
        else => null,
    };
}

/// Which quarters of the cell are filled: above and below, left and right.
fn quarters(c: u21) ?[2][2]bool {
    const no = [2]bool{ false, false };
    const left = [2]bool{ true, false };
    const right = [2]bool{ false, true };
    const both = [2]bool{ true, true };
    return switch (c) {
        '▖' => .{ no, left },
        '▗' => .{ no, right },
        '▘' => .{ left, no },
        '▙' => .{ left, both },
        '▚' => .{ left, right },
        '▛' => .{ both, left },
        '▜' => .{ both, right },
        '▝' => .{ right, no },
        '▞' => .{ right, left },
        '▟' => .{ right, both },
        else => null,
    };
}

/// Lines and blocks must meet those of the next cell, which a font's own don't always do. False: a letter.
fn joined(list: *draw.List, r: Rect, c: u21, fg: Color) !bool {
    if (c < 0x2500 or c > 0x259f) return false;
    const mx = r.x + @floor(r.w / 2);
    const my = r.y + @floor(r.h / 2);
    if (arms(c)) |a| {
        const t: f32 = switch (c) {
            '━', '┃', '┏', '┓', '┗', '┛', '┣', '┫', '┳', '┻', '╋' => 2,
            else => 1,
        };
        if (a[0] or a[1]) {
            const x0 = if (a[0]) r.x else mx;
            const x1 = if (a[1]) r.right() else mx + t;
            try list.box(.{ .x = x0, .y = my, .w = x1 - x0, .h = t }, .{ .fill = fg }, null);
        }
        if (a[2] or a[3]) {
            const y0 = if (a[2]) r.y else my;
            const y1 = if (a[3]) r.y + r.h else my + t;
            try list.box(.{ .x = mx, .y = y0, .w = t, .h = y1 - y0 }, .{ .fill = fg }, null);
        }
        return true;
    }
    // The middle of the line beside it, and a round corner from there.
    const cx = @floor(r.w / 2) + 0.5;
    const cy = @floor(r.h / 2) + 0.5;
    const o = @min(cx, r.w - cx) - 0.5;
    var buf: [96]u8 = undefined;
    const d: std.fmt.BufPrintError![]u8 = switch (c) {
        '╭' => std.fmt.bufPrint(&buf, "M{d} {d}V{d}Q{d} {d} {d} {d}H{d}", .{ cx, r.h, cy + o, cx, cy, cx + o, cy, r.w }),
        '╮' => std.fmt.bufPrint(&buf, "M{d} {d}V{d}Q{d} {d} {d} {d}H0", .{ cx, r.h, cy + o, cx, cy, cx - o, cy }),
        '╰' => std.fmt.bufPrint(&buf, "M{d} 0V{d}Q{d} {d} {d} {d}H{d}", .{ cx, cy - o, cx, cy, cx + o, cy, r.w }),
        '╯' => std.fmt.bufPrint(&buf, "M{d} 0V{d}Q{d} {d} {d} {d}H0", .{ cx, cy - o, cx, cy, cx - o, cy }),
        else => buf[0..0],
    };
    const path = d catch return false;
    if (path.len > 0) {
        try list.svg(r, .{ r.w, r.h }, path, .{ .stroke = fg, .stroke_width = 1 });
        return true;
    }
    if (c < 0x2580) return false;
    if (quarters(c)) |q| {
        // Halves as in the blocks below, so that they meet them.
        const half_w = @round(r.w / 2);
        const half_h = @round(r.h / 2);
        for (q, [_]f32{ r.y, r.y + r.h - half_h }) |row, y| {
            const x0 = if (row[0]) r.x else r.x + half_w;
            const x1 = if (row[1]) r.right() else r.x + half_w;
            if (x1 > x0) try list.box(.{ .x = x0, .y = y, .w = x1 - x0, .h = half_h }, .{ .fill = fg }, null);
        }
        return true;
    }
    const block: Rect = switch (c) {
        0x2580 => .{ .x = r.x, .y = r.y, .w = r.w, .h = @round(r.h / 2) },
        0x2581...0x2588 => blk: {
            const h = @round(r.h * f(c - 0x2580) / 8);
            break :blk .{ .x = r.x, .y = r.y + r.h - h, .w = r.w, .h = h };
        },
        0x2589...0x258f => .{ .x = r.x, .y = r.y, .w = @round(r.w * f(0x2590 - c) / 8), .h = r.h },
        0x2590 => .{ .x = r.x + @round(r.w / 2), .y = r.y, .w = r.w - @round(r.w / 2), .h = r.h },
        0x2591...0x2593 => r,
        0x2594 => .{ .x = r.x, .y = r.y, .w = r.w, .h = @round(r.h / 8) },
        0x2595 => .{ .x = r.right() - @round(r.w / 8), .y = r.y, .w = @round(r.w / 8), .h = r.h },
        else => return false,
    };
    try list.box(block, .{ .fill = if (c >= 0x2591 and c <= 0x2593) fg.fade(f(c - 0x2590) / 4) else fg }, null);
    return true;
}

fn around(a: Rect, b: Rect) Rect {
    const x = @min(a.x, b.x);
    const y = @min(a.y, b.y);
    return .{ .x = x, .y = y, .w = @max(a.right(), b.right()) - x, .h = @max(a.y + a.h, b.y + b.h) - y };
}

test "every line and block is drawn here, and meets the next cell" {
    var list: draw.List = .init(std.testing.allocator);
    defer list.deinit();
    const cell: Rect = .{ .x = 9, .y = 34, .w = 9, .h = 17 };
    for ('▀'..'▟' + 1) |c| {
        list.reset();
        try std.testing.expect(try joined(&list, cell, @intCast(c), .white));
        var all: Rect = list.commands.items[0].box.rect;
        for (list.commands.items) |command| {
            const r = command.box.rect;
            // On whole pixels, and never outside.
            for ([_]f32{ r.x, r.y, r.right(), r.y + r.h }) |edge| try std.testing.expectEqual(@round(edge), edge);
            try std.testing.expect(r.x >= cell.x and r.y >= cell.y and r.right() <= cell.right() and r.y + r.h <= cell.y + cell.h);
            all = around(all, r);
        }
        // Whatever fills three or two opposite quarters reaches all four edges.
        if (quarters(@intCast(c))) |q| if (q[0][0] != q[0][1] and q[1][0] != q[1][1] and q[0][0] != q[1][0]) try std.testing.expectEqual(cell, all);
    }
    try std.testing.expect(!try joined(&list, cell, 'a', .white));
}

test "what lies over each letter: the hit it is at before the selection, and that before the other hits" {
    var raw: [8]vt.Cell = @splat(.{});
    // Two wide letters, at 3 and 5.
    for ([_]usize{ 3, 5 }) |x| {
        raw[x].wide = .wide;
        raw[x + 1].wide = .spacer_tail;
    }
    var room: [most_cols]Over = undefined;
    const Case = struct { hits: []const [2]u16 = &.{}, current: ?[2]u16 = null, marked: ?[2]u16 = null, want: []const u8 };
    for ([_]Case{
        .{ .marked = .{ 1, 2 }, .want = ".ss....." },
        .{ .hits = &.{ .{ 0, 0 }, .{ 2, 2 }, .{ 7, 7 } }, .want = "h.h....h" },
        // To the last letter's second half, though the hit ends with its first.
        .{ .hits = &.{.{ 3, 5 }}, .want = "...hhhh." },
        .{ .hits = &.{ .{ 0, 1 }, .{ 3, 3 } }, .current = .{ 3, 3 }, .marked = .{ 1, 7 }, .want = "hssccsss" },
        // The library may name a letter past the end while the window gets another size.
        .{ .hits = &.{.{ 6, 90 }}, .marked = .{ 40, 50 }, .want = "......hh" },
    }) |c| {
        var hits: [4]vt.RenderState.Highlight = undefined;
        for (c.hits, hits[0..c.hits.len]) |range, *h| h.* = .{ .tag = @backingInt(find.Mark.hit), .range = range };
        var n = c.hits.len;
        if (c.current) |range| {
            hits[n] = .{ .tag = @backingInt(find.Mark.current), .range = range };
            n += 1;
        }
        const overs = overOf(&room, &raw, c.marked, hits[0..n]).?;
        var got: [8]u8 = undefined;
        for (overs, &got) |o, *g| g.* = ".hsc"[@backingInt(o)];
        try std.testing.expectEqualStrings(c.want, &got);
    }
    try std.testing.expectEqual(null, overOf(&room, &raw, null, &.{}));
}
