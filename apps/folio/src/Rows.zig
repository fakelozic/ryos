//! The rows of a list to pick from: which one is picked, and which are in view.

const std = @import("std");
const Shell = @import("view/Shell.zig");

const Rows = @This();

items: std.ArrayList(Shell.Over.Line) = .empty,
picked: usize = 0,
/// The first one in view.
first: usize = 0,
/// How much of a row a touchpad scrolled on.
scrolled: f32 = 0,

pub fn deinit(r: *Rows, gpa: std.mem.Allocator) void {
    r.items.deinit(gpa);
}

pub fn clear(r: *Rows) void {
    r.items.clearRetainingCapacity();
    r.picked = 0;
    r.first = 0;
    r.scrolled = 0;
}

/// Moves the picked row, keeping it among the `room` in view.
pub fn move(r: *Rows, by: isize, room: usize) void {
    const n = r.items.items.len;
    if (n == 0) return;
    const last: isize = @intCast(n - 1);
    r.picked = @intCast(std.math.clamp(@as(isize, @intCast(r.picked)) + by, 0, last));
    if (r.picked < r.first) r.first = r.picked;
    if (r.picked >= r.first + room) r.first = r.picked + 1 - room;
}

/// Scrolls by `by` rows, or a part of one. False when that shows nothing else.
pub fn scroll(r: *Rows, by: f32, room: usize) bool {
    const most = r.items.items.len -| room;
    const to = @as(f32, @floatFromInt(r.first)) + r.scrolled + by;
    const first: usize = @intFromFloat(std.math.clamp(@floor(to), 0, @as(f32, @floatFromInt(most))));
    r.scrolled = if (to < 0 or first == most) 0 else to - @floor(to);
    if (first == r.first) return false;
    r.first = first;
    return true;
}
