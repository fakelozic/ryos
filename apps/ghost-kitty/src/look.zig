//! What ghost-kitty looks like: the tabs as in Folio, the letters, and the menu. It only draws, and
//! says what lies where (`Hit`).

const std = @import("std");
const zui = @import("zui");
const vt = @import("vt");
const Tab = @import("tab.zig").Tab;
const Grid = @import("tab.zig").Grid;

const draw = zui.draw;
const text = zui.text;
const Color = draw.Color;
const Rect = draw.Rect;
const glow = draw.glow.dark;
const window_buttons = zui.ui.window_buttons;
const WindowButtons = zui.ui.WindowButtons;
pub const WindowButton = window_buttons.Button;

// Folio's Glow colours.
/// Over the background: just enough to tell the bar from the letters.
const strip: Color = Color.white.withAlpha(0.016);
/// With the desktop blurred behind it the window is a little see-through. Even over a white one every
/// colour below keeps a contrast of 4.5 (but the grey, which hasn't got it without glass either).
const solid = 0.85;
const ink: Color = .hex(0xdfe3e5);
const muted: Color = .hex(0xb5bcc1);
const faint: Color = .hex(0x858d93);
const picked: Color = .hex(0x343b3f);
const hover: Color = .hex(0x2b3033);
const sel: Color = .hex(0x2a3058);
const curve = 3.3;

pub const bar = WindowButtons.bar;
const pad = 8;
pub const letters = 14;
const small = 13;
const menu_row = 28;

pub const Face = enum(u8) { mono, bold, sans };
pub const roles = [_]text.desktop.Role{ .{ .kind = .mono }, .{ .kind = .mono, .weight = 700 }, .{ .kind = .sans } };

/// The sixteen colours programs name, calm enough to stand beside the others.
const named = [16]u24{
    0x343b3f, 0xff8888, 0x62d5ac, 0xe8c07a, 0x8f9fff, 0xd99be6, 0x74c7d9, 0xcdd2d5,
    0x8a9298, 0xffa8a8, 0x8be5c5, 0xf3d6a0, 0xb0bbff, 0xe8bdf1, 0xa2dcea, 0xf3f5f6,
};

fn rgb(c: u24) vt.color.RGB {
    return .{ .r = @truncate(c >> 16), .g = @truncate(c >> 8), .b = @truncate(c) };
}
fn color(c: vt.color.RGB) Color {
    return .hex(@as(u24, c.r) << 16 | @as(u24, c.g) << 8 | c.b);
}

/// What lies behind everything.
pub fn background(glass: bool) Color {
    return glow.bg.withAlpha(if (glass) solid else 1);
}

pub fn colors() vt.Terminal.Colors {
    var c: vt.Terminal.Colors = .default;
    for (named, 0..) |n, i| c.palette.current[i] = rgb(n);
    c.background = .init(rgb(0x181b1d));
    c.foreground = .init(rgb(0xdfe3e5));
    return c;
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
    /// A letter.
    cell,
    copy,
    paste,
    /// The menu's edge.
    menu,
};

pub const Look = struct {
    fonts: *const text.Fonts,
    /// One letter's size, whole pixels.
    w: f32,
    h: f32,
    menu_w: f32,
    size: [2]f32 = .{ 0, 0 },
    tabs: usize = 0,
    /// Each tab's right edge.
    ends: [max_tabs]f32 = @splat(0),
    starts: f32 = 6,

    /// One waits at each for its program; the window's loop has room for so many.
    pub const max_tabs = 12;
    const gap = 2;
    const slot = bar - 10;
    const plus_w = 1.26 * small + 16;

    pub fn init(fonts: *const text.Fonts) Look {
        var words = [_]f32{ 0, 0 };
        for (menu_rows) |row| for (&words, row) |*most, word| {
            most.* = @max(most.*, @ceil(text.measure(fonts, .{ .face = @backingInt(Face.sans), .size = small }, word)));
        };
        return .{
            .fonts = fonts,
            // As wide as its words.
            .menu_w = words[0] + 22 + words[1] + 2 * 10 + 2 * 5,
            .w = @ceil(text.measure(fonts, .{ .size = letters }, "M")),
            // Without a gap, so that lines drawn with letters meet.
            .h = @ceil(fonts.get(0).lineHeight(letters)),
        };
    }

    pub fn grid(l: *const Look, size: [2]u32) Grid {
        const w = @as(f32, @floatFromInt(size[0])) - 2 * pad;
        const h = @as(f32, @floatFromInt(size[1])) - bar - 2 * pad;
        return .{
            .cols = @intFromFloat(std.math.clamp(@floor(w / l.w), 2, 2000)),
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
        const h = 2 * menu_row + 10;
        return .{ .x = @max(@min(@round(at[0]), l.size[0] - w - 6), 0), .y = @max(@min(@round(at[1]), l.size[1] - h - 6), 0), .w = w, .h = h };
    }

    fn plusBox(l: *const Look) Rect {
        const x = if (l.tabs == 0) l.starts else l.ends[l.tabs - 1] + gap;
        return .{ .x = x, .y = 5, .w = plus_w, .h = slot };
    }

    pub fn hit(l: *const Look, x: f32, y: f32, menu: ?[2]f32) Hit {
        if (menu) |at| {
            const box = l.menuBox(at);
            if (!box.contains(x, y)) return .none;
            const row = (y - box.y - 5) / menu_row;
            return if (row < 0 or row >= 2) .menu else if (row < 1) .copy else .paste;
        }
        if (y >= bar) return .cell;
        if (WindowButtons.under(&.{ .width = l.size[0] }, x, y)) |b| return .{ .button = b };
        var from = l.starts;
        for (l.ends[0..l.tabs], 0..) |end, i| {
            if (x >= from and x < end) return if (x > end - 10 - small - 4) .{ .tab_close = i } else .{ .tab = i };
            from = end + gap;
        }
        return if (l.plusBox().contains(x, y)) .plus else .bar;
    }

    pub const Scene = struct {
        tabs: []const *Tab,
        front: usize,
        over: Hit,
        menu: ?[2]f32,
        active: bool,
        maximized: bool,
    };

    pub fn paint(l: *Look, list: *draw.List, size: [2]u32, s: *const Scene) !void {
        l.size = .{ @floatFromInt(size[0]), @floatFromInt(size[1]) };
        list.reset();
        try list.element(key(.bar, 0));
        try list.box(.{ .x = 0, .y = 0, .w = l.size[0], .h = bar }, .{ .fill = strip }, null);
        const own: WindowButtons = .{ .width = l.size[0] };
        for (std.enums.values(WindowButton), 1..) |which, i| {
            const r = own.at(which) orelse continue;
            try list.element(key(.bar, i));
            const over = s.over == .button and s.over.button == which;
            try window_buttons.draw(list, which, r, .{ .ink = muted, .lit = glow.hot, .plate = picked, .active = s.active, .maximized = s.maximized, .over = if (over) 1 else 0 });
        }
        try l.paintTabs(list, s, own.room());
        try l.paintLetters(list, s.tabs[s.front], s.active);
        if (s.menu) |at| try l.paintMenu(list, at, s.over, s.tabs[s.front].t.screens.active.selection != null);
    }

    fn paintTabs(l: *Look, list: *draw.List, s: *const Scene, taken: f32) !void {
        l.tabs = s.tabs.len;
        const n: f32 = @floatFromInt(s.tabs.len);
        // They share the room; none is wider than its title or a third of the window.
        const most = @min(0.3 * l.size[0], (l.size[0] - l.starts - taken - 40 - plus_w) / n - gap);
        const icon = 1.1 * small;
        var x = l.starts;
        for (s.tabs, 0..) |tab, i| {
            const words = tab.title();
            const w = @max(@min(@ceil(20 + 2 * icon + 16 + text.measure(l.fonts, .{ .face = @backingInt(Face.sans), .size = small }, words)), most), 20 + 2 * icon);
            const r: Rect = .{ .x = x, .y = 5, .w = w, .h = slot };
            l.ends[i] = r.right();
            x = r.right() + gap;
            const front = i == s.front;
            const on_close = s.over == .tab_close and s.over.tab_close == i;
            const on = on_close or (s.over == .tab and s.over.tab == i);
            try list.element(key(.tab, tab.id));
            if (front or on) try curved(list, r, 5, if (front) picked else hover);
            try svg(list, "M5 7l5 5-5 5M12.5 17H19", r.x + 10, r, icon, if (front) glow.hot else glow.cool);
            const close_x = r.right() - 10 - icon;
            const name_x = r.x + 10 + icon + 8;
            _ = try l.put(list, name_x, r, if (on and !on_close) glow.hot else if (front) ink else muted, words, close_x - 6 - name_x);
            try svg(list, "M6 6l12 12M18 6 6 18", close_x, r, icon, if (on_close) glow.hot else if (front) ink else muted);
        }
        try list.element(key(.bar, 9));
        const r = l.plusBox();
        if (s.over == .plus) try curved(list, r, 5, picked);
        try svg(list, "M12 5v14M5 12h14", r.x + 8, r, 1.26 * small, if (s.over == .plus) glow.hot else muted);
    }

    const menu_rows = [_][2][]const u8{ .{ "Copy", "Ctrl Shift C" }, .{ "Paste", "Ctrl Shift V" } };

    fn paintMenu(l: *const Look, list: *draw.List, at: [2]f32, over: Hit, can_copy: bool) !void {
        const box = l.menuBox(at);
        try list.element(key(.menu, 0));
        try list.box(box, .{ .radius = 11, .exponent = curve, .fill = glow.pop, .border = .{ .width = 1, .color = .hex(0x3a4044) } }, .{ .dy = 8, .blur = 24, .color = Color.black.withAlpha(0.4) });
        const can = [_]bool{ can_copy, true };
        const under = [_]bool{ over == .copy, over == .paste };
        for (menu_rows, can, under, 0..) |row, able, here, i| {
            const r: Rect = .{ .x = box.x + 5, .y = box.y + 5 + menu_row * @as(f32, @floatFromInt(i)), .w = box.w - 10, .h = menu_row };
            const on = able and here;
            try list.element(key(.menu, i + 1));
            if (on) try curved(list, r, 5, picked);
            _ = try l.put(list, r.x + 10, r, if (!able) faint.fade(0.7) else if (on) glow.hot else ink, row[0], null);
            const w = text.measure(l.fonts, .{ .face = @backingInt(Face.sans), .size = small }, row[1]);
            _ = try l.put(list, r.right() - 10 - w, r, faint, row[1], null);
        }
    }

    /// Words in the middle of a row.
    fn put(l: *const Look, list: *draw.List, x: f32, r: Rect, c: Color, words: []const u8, most: ?f32) !f32 {
        if (most) |m| if (m <= 0) return 0;
        const face = @backingInt(Face.sans);
        return text.render.addText(list, l.fonts, .{ .face = face, .size = small }, x, r.y + @round((r.h - l.fonts.get(face).lineHeight(small)) / 2), c, words, most);
    }

    // ── The letters ──

    fn paintLetters(l: *const Look, list: *draw.List, tab: *Tab, active: bool) !void {
        if (!tab.settled) return;
        const s = &tab.state;
        const left = pad;
        const back = color(s.colors.background);
        const front = color(s.colors.foreground);
        for (s.row_data.items(.cells), s.row_data.items(.selection), 0..) |cells, marked, y| {
            const top = bar + pad + l.h * @as(f32, @floatFromInt(y));
            const raw = cells.items(.raw);
            const styles = cells.items(.style);
            try list.element(key(.row, y));
            // The backgrounds first, one box for all that are alike: letters may reach over their cell.
            var x: usize = 0;
            while (x < raw.len) {
                const bg = l.backOf(s, &raw[x], styles, marked, x) orelse {
                    x += 1;
                    continue;
                };
                const from = x;
                x += 1;
                while (x < raw.len) : (x += 1) if (!std.meta.eql(l.backOf(s, &raw[x], styles, marked, x), @as(?Color, bg))) break;
                try list.box(.{ .x = left + l.w * f(from), .y = top, .w = l.w * f(x - from), .h = l.h }, .{ .fill = bg }, null);
            }
            for (raw, 0..) |*c, i| {
                const st: vt.Style = if (c.style_id == 0) .{} else styles[i];
                const cell: Rect = .{ .x = left + l.w * f(i), .y = top, .w = if (c.wide == .wide) 2 * l.w else l.w, .h = l.h };
                var fg = color(st.fg(.{ .default = s.colors.foreground, .palette = &s.colors.palette }));
                if (st.flags.inverse) fg = if (st.bg(c, &s.colors.palette)) |b| color(b) else back;
                if (st.flags.faint) fg = fg.fade(0.6);
                if (s.cursor.viewport) |v| if (s.cursor.visible and v.y == y and v.x == i) {
                    switch (if (active) s.cursor.visual_style else .block_hollow) {
                        .block => {
                            try list.box(cell, .{ .radius = 2, .fill = front }, null);
                            fg = back;
                        },
                        .block_hollow => try list.box(cell, .{ .radius = 2, .border = .{ .width = 1, .color = faint } }, null),
                        .bar => try list.box(.{ .x = cell.x, .y = cell.y, .w = 2, .h = cell.h }, .{ .fill = front }, null),
                        .underline => try list.box(.{ .x = cell.x, .y = cell.y + cell.h - 2, .w = cell.w, .h = 2 }, .{ .fill = front }, null),
                    }
                };
                if (st.flags.underline != .none) try list.box(.{ .x = cell.x, .y = cell.y + cell.h - 2, .w = cell.w, .h = 1 }, .{ .fill = fg }, null);
                if (st.flags.strikethrough) try list.box(.{ .x = cell.x, .y = cell.y + @round(cell.h / 2), .w = cell.w, .h = 1 }, .{ .fill = fg }, null);
                if (c.content_tag != .codepoint and c.content_tag != .codepoint_grapheme) continue;
                const first = c.content.codepoint.data;
                if (first <= ' ' or st.flags.invisible) continue;
                if (try joined(list, cell, first, fg)) continue;
                var words: [64]u8 = undefined;
                var n: usize = std.unicode.utf8Encode(first, &words) catch continue;
                if (c.content_tag == .codepoint_grapheme) for (cells.items(.grapheme)[i]) |more| {
                    if (n + 4 > words.len) break;
                    n += std.unicode.utf8Encode(more, words[n..]) catch break;
                };
                _ = try text.render.addText(list, l.fonts, .{ .face = @backingInt(if (st.flags.bold) Face.bold else Face.mono), .size = letters }, cell.x, cell.y, fg, words[0..n], null);
            }
        }
        // How far back this is; at the end there is nothing to say.
        const sb = tab.t.screens.active.pages.scrollbar();
        if (sb.offset + sb.len < sb.total) {
            const all = l.size[1] - bar - 8;
            const h = @max(all * f(sb.len) / f(sb.total), 24);
            try list.element(key(.scroll, 0));
            try list.box(.{ .x = l.size[0] - 6, .y = bar + 4 + (all - h) * f(sb.offset) / f(sb.total - sb.len), .w = 3, .h = h }, .{ .radius = 1.5, .fill = faint.fade(0.6) }, null);
        }
    }

    fn backOf(_: *const Look, s: *const vt.RenderState, c: *const vt.Cell, styles: []const vt.Style, marked: ?[2]u16, x: usize) ?Color {
        if (marked) |m| if (x >= m[0] and x <= m[1]) return sel;
        const st: vt.Style = if (c.style_id == 0) .{} else styles[x];
        if (st.flags.inverse) return color(st.fg(.{ .default = s.colors.foreground, .palette = &s.colors.palette }));
        return if (st.bg(c, &s.colors.palette)) |b| color(b) else null;
    }
};

fn f(n: usize) f32 {
    return @floatFromInt(n);
}

fn key(kind: enum(u8) { bar, tab, menu, row, scroll }, n: u64) u64 {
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
    const block: Rect = switch (c) {
        0x2580 => .{ .x = r.x, .y = r.y, .w = r.w, .h = @round(r.h / 2) },
        0x2581...0x2588 => blk: {
            const h = @round(r.h * f(c - 0x2580) / 8);
            break :blk .{ .x = r.x, .y = r.y + r.h - h, .w = r.w, .h = h };
        },
        0x2589...0x258f => .{ .x = r.x, .y = r.y, .w = @round(r.w * f(0x2590 - c) / 8), .h = r.h },
        0x2590 => .{ .x = r.x + @round(r.w / 2), .y = r.y, .w = r.w - @round(r.w / 2), .h = r.h },
        0x2591...0x2593 => r,
        else => return false,
    };
    try list.box(block, .{ .fill = if (c >= 0x2591 and c <= 0x2593) fg.fade(f(c - 0x2590) / 4) else fg }, null);
    return true;
}
