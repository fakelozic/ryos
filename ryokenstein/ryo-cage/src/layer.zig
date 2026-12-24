//! Layers: what belongs to the desktop and not to an app's window. A panel at an edge of the screen,
//! its pop-ups, a notification, a lock over everything (`zwlr_layer_surface_v1`).
//!
//! A layer is a `Window` of its own kind: it has menus, a picture and motion like any other. But it
//! hangs on edges of the screen instead of having a place, nobody drags it, and it is never "in use".
//! It may keep an edge for itself: then the windows get what is left (`Server.work`).

const std = @import("std");
const p = @import("zui").wl.protocol;
const Rect = @import("region.zig").Rect;
const Edges = @import("arrange.zig").Edges;
const Window = @import("window.zig").Window;
const Goal = @import("window.zig").Goal;

/// From the bottom to the top. The windows lie between `bottom` and `top`.
pub const Level = enum(u2) { background, bottom, top, overlay };

/// All that its app says about it. It counts with the next commit.
pub const State = struct {
    level: Level = .top,
    /// 0: from edge to edge.
    size: [2]i32 = .{ 0, 0 },
    /// The edges it hangs on. On none, or on two opposite ones, it is in the middle.
    on: Edges = .{},
    /// So far from them: top, right, bottom, left.
    margin: [4]i32 = @splat(0),
    /// It keeps so much of its edge for itself. 0: it goes where others leave room. Less: it doesn't care.
    zone: i32 = 0,
    /// While it is shown it has the keys.
    keys: bool = false,

    /// Null: a size of 0 needs both edges.
    pub fn complete(s: *const State) bool {
        return (s.size[0] > 0 or (s.on.left and s.on.right)) and (s.size[1] > 0 or (s.on.top and s.on.bottom));
    }

    /// The edge that `zone` counts from: the one it hangs on alone, or with both beside it.
    pub fn edge(s: *const State) ?Edges {
        const on: u4 = @bitCast(s.on);
        const wide: u4 = @bitCast(Edges{ .left = true, .right = true });
        const high: u4 = @bitCast(Edges{ .top = true, .bottom = true });
        for ([_]Edges{ .{ .top = true }, .{ .bottom = true }, .{ .left = true }, .{ .right = true } }, [_]u4{ wide, wide, high, high }) |one, both| {
            const bit: u4 = @bitCast(one);
            if (on == bit or on == bit | both) return one;
        }
        return null;
    }

    /// Its size in `room`, or what it should be if it has none yet.
    pub fn sizeIn(s: *const State, room: Rect) [2]i32 {
        return .{
            if (s.size[0] > 0) s.size[0] else @max(1, room.width() -| s.margin[3] -| s.margin[1]),
            if (s.size[1] > 0) s.size[1] else @max(1, room.height() -| s.margin[0] -| s.margin[2]),
        };
    }

    /// Where it goes in `room` if it is so large.
    pub fn place(s: *const State, room: Rect, size: [2]i32) Rect {
        const x = along(room.x0, room.x1, size[0], s.on.left, s.on.right, s.margin[3], s.margin[1]);
        const y = along(room.y0, room.y1, size[1], s.on.top, s.on.bottom, s.margin[0], s.margin[2]);
        return .of(x, y, size[0], size[1]);
    }

    fn along(from: i32, to: i32, size: i32, first: bool, last: bool, before: i32, after: i32) i32 {
        if (first and !last) return from +| before;
        if (last and !first) return to -| after -| size;
        const a = if (first) from +| before else from;
        const b = if (last) to -| after else to;
        return a +| @divFloor(b -| a -| size, 2);
    }

    /// What is left of `room`.
    pub fn leaves(s: *const State, room: Rect) Rect {
        const side = s.edge() orelse return room;
        if (s.zone <= 0) return room;
        const margin = if (side.top) s.margin[0] else if (side.right) s.margin[1] else if (side.bottom) s.margin[2] else s.margin[3];
        // Pushed off the screen by a margin below zero it gives room back, but never more than there was.
        const kept = std.math.clamp(s.zone +| margin, 0, if (side.top or side.bottom) room.height() else room.width());
        var r = room;
        if (side.top) r.y0 += kept;
        if (side.bottom) r.y1 -= kept;
        if (side.left) r.x0 += kept;
        if (side.right) r.x1 -= kept;
        return r;
    }
};

/// What a `Window` needs to be one.
pub const Layer = struct {
    next: State = .{},
    state: State = .{},
    /// The size its app was told last.
    told: ?[2]i32 = null,
    /// The part of the screen it hangs in.
    room: Rect = .{},
};

/// Finds each one's place, the highest level first, and returns what is left for windows. No layer
/// can take more than half of that away.
pub fn arrange(layers: []const *Window, screen: Rect) Rect {
    var left = screen;
    for ([_]bool{ true, false }) |keeps| for ([_]Level{ .overlay, .top, .bottom, .background }) |level| for (layers) |w| {
        const s = &w.layer.state;
        if (s.level != level or (s.zone > 0) != keeps) continue;
        w.layer.room = if (s.zone < 0) screen else left;
        if (w.shown) {
            const r = s.place(w.layer.room, .{ w.inner().width(), w.inner().height() });
            w.x = r.x0;
            w.y = r.y0;
            const rest = s.leaves(left);
            if (rest.width() * 2 >= screen.width() and rest.height() * 2 >= screen.height()) left = rest;
        }
        if (w.layer.told) |told| if (!std.meta.eql(told, s.sizeIn(w.layer.room))) w.tell();
    };
    return left;
}

/// Tells its app how large it should be, if that is news.
pub fn configure(w: *Window) std.mem.Allocator.Error!void {
    const client = w.surface.client;
    const size = w.layer.state.sizeIn(w.layer.room);
    if (w.layer.told) |told| if (std.meta.eql(told, size)) return;
    const goal: Goal = .{ .serial = client.server.nextSerial() };
    try w.noteSent(.{ .goal = goal });
    w.layer.told = size;
    client.conn.send(p.zwlr_layer_surface_v1, w.toplevel_id, .{ .configure = .{ .serial = goal.serial, .width = @intCast(size[0]), .height = @intCast(size[1]) } });
}

test "a layer hangs on its edges, and keeps one for itself" {
    const t = std.testing;
    const room: Rect = .of(0, 0, 1000, 600);
    const panel: State = .{ .size = .{ 0, 36 }, .on = .{ .left = true, .right = true, .bottom = true }, .zone = 36 };
    try t.expect(panel.complete());
    try t.expectEqual([2]i32{ 1000, 36 }, panel.sizeIn(room));
    try t.expectEqual(Rect.of(0, 564, 1000, 36), panel.place(room, panel.sizeIn(room)));
    const left = panel.leaves(room);
    try t.expectEqual(Rect.of(0, 0, 1000, 564), left);
    const pop: State = .{ .size = .{ 340, 200 }, .on = .{ .right = true, .bottom = true }, .margin = .{ 0, 10, 8, 0 }, .zone = 40 };
    try t.expectEqual(Rect.of(650, 356, 340, 200), pop.place(left, pop.size));
    // A corner is no edge.
    try t.expectEqual(left, pop.leaves(left));
    const middle: State = .{ .size = .{ 101, 100 } };
    try t.expectEqual(Rect.of(449, 250, 101, 100), middle.place(room, middle.size));
    const none: State = .{ .size = .{ 0, 100 }, .on = .{ .left = true } };
    try t.expect(!none.complete());
    const side: State = .{ .size = .{ 50, 0 }, .on = .{ .left = true }, .margin = .{ 0, 0, 0, 5 }, .zone = 50 };
    try t.expectEqual(Rect.of(55, 0, 945, 600), side.leaves(room));
    // Numbers at the end of what fits.
    const far: State = .{ .size = .{ 0, 0 }, .on = .{ .left = true, .right = true, .top = true, .bottom = true }, .margin = @splat(std.math.maxInt(i32)) };
    try t.expectEqual([2]i32{ 1, 1 }, far.sizeIn(room));
    _ = far.place(room, .{ 1, 1 });
    // Whatever the numbers are, what is left lies inside of what there was.
    const top: Edges = .{ .left = true, .right = true, .top = true };
    for ([_]i32{ std.math.minInt(i32), -36, 0, std.math.maxInt(i32) }, [_]i32{ 600, 600, 564, 0 }) |margin, height| {
        const odd: State = .{ .size = .{ 0, 36 }, .on = top, .margin = .{ margin, 0, 0, 0 }, .zone = 36 };
        try t.expectEqual(height, odd.leaves(room).height());
        try t.expectEqual(room.y1, odd.leaves(room).y1);
    }
}
