//! The table on "Services" and "Startup": four columns, their titles, which stay, and the rows
//! under them, which scroll. Only the rows in sight are drawn.

const std = @import("std");
const zui = @import("zui");
const look = @import("look.zig");
const page = @import("page.zig");
const flow = @import("flow.zig");

const Rect = zui.draw.Rect;
const put = look.put;
const style = look.style;

pub const row_height = 53;
const head_height = 31;

pub const Listing = struct {
    /// The part that scrolls.
    rows: page.Body,
    /// Where the first column's words start, and how much room they have.
    left: f32,
    room: f32,
    /// Where the words of the others end.
    ends: [3]f32,
    top: f32,

    /// Goes on where `b` is, down to `bottom`. `end` closes it.
    pub fn begin(b: *page.Body, W: f32, bottom: f32, titles: [4][]const u8) Listing {
        const w = b.right - b.x;
        const st = style(.medium, 12.5);
        const mid = b.y + 15;
        const ends: [3]f32 = .{ b.x + w * 0.59 - 9, b.x + w * 0.81 - 9, b.right - 6 };
        b.element();
        _ = put(b.ui, st, titles[0], b.x + 5, mid, .left, null, b.pal.sub);
        for (ends, titles[1..]) |x, t| _ = put(b.ui, st, t, x, mid, .right, null, b.pal.sub);
        b.y += head_height;
        look.hair(b.ui, b.x, b.y - 1, w, b.pal.hair);
        var rows: page.Body = .begin(b.ui, b.app, b.pal, W, b.y, bottom);
        rows.n = b.n;
        return .{ .rows = rows, .left = b.x + 5, .room = w * 0.39 - 14, .ends = ends, .top = rows.y };
    }

    /// `count` rows in all.
    pub fn end(l: *Listing, count: usize) void {
        l.rows.y = l.top + row_height * @as(f32, @floatFromInt(count));
        l.rows.end();
    }

    /// The first of `count` rows that shows, and the one after the last.
    pub fn sight(l: *const Listing, count: usize) [2]usize {
        const c = l.rows.clip;
        const to: usize = @intFromFloat(@ceil(@max(0, c.bottom() - l.top) / row_height));
        const from: usize = @intFromFloat(@max(0, c.y - l.top) / row_height);
        return .{ @min(from, count), @min(to, count) };
    }
    pub fn row(l: *const Listing, i: usize) Rect {
        const b = &l.rows;
        return .{ .x = b.x, .y = l.top + row_height * @as(f32, @floatFromInt(i)), .w = b.right - b.x, .h = row_height };
    }
    /// The row's ground, lit when the pointer is on it, and the line under it.
    pub fn ground(l: *const Listing, r: Rect, name: []const u8, id: u64, lit: bool) void {
        const b = &l.rows;
        look.elementN(b.ui, name, id);
        // A little air to the lines.
        if (lit) look.box(b.ui, .{ .x = r.x, .y = r.y + 1, .w = r.w, .h = r.h - 3 }, .{ .radius = 6, .fill = b.pal.fade });
        look.hair(b.ui, r.x, r.bottom() - 1, r.w, b.pal.hair);
    }

    /// Words where the rows would be.
    pub fn nothing(l: *Listing, words: []const u8) void {
        const b = &l.rows;
        b.element();
        _ = put(b.ui, style(.text, 13), words, (b.x + b.right) / 2, l.top + 68, .middle, b.right - b.x, b.pal.sub);
    }
};
