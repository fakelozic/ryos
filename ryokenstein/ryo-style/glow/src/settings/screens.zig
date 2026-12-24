//! The displays: what each can do, as the window program says it, and how a mode is called.

const std = @import("std");
const zui = @import("zui");
const Name = @import("../app.zig").Name;
const Display = @import("../prefs.zig").Prefs.Display;
const p = zui.wl.protocol;
const Allocator = std.mem.Allocator;

pub const Mode = struct {
    width: u16,
    height: u16,
    /// Pictures in a thousand seconds.
    rate: u32,

    fn less(_: void, a: Mode, b: Mode) bool {
        const x = @as(u32, a.width) * a.height;
        const y = @as(u32, b.width) * b.height;
        return if (x != y) x > y else if (a.width != b.width) a.width > b.width else a.rate > b.rate;
    }
};

pub const Screen = struct {
    id: u32,
    /// The desktop's own number for it, to know it by when it goes.
    global: u32 = 0,
    /// The connector: "DP-1".
    name: Name = .{},
    modes: std.ArrayList(Mode) = .empty,
    now: ?Mode = null,
    best: ?Mode = null,

    pub fn deinit(s: *Screen, gpa: Allocator) void {
        s.modes.deinit(gpa);
    }

    /// Something the display said of itself. True: it has said all of it.
    pub fn hear(s: *Screen, gpa: Allocator, e: p.wl_output.Event) bool {
        switch (e) {
            .name => |n| s.name = .of(n.name),
            .mode => |m| {
                if (m.width <= 0 or m.height <= 0 or m.width > 65535 or m.height > 65535 or m.refresh < 0) return false;
                const one: Mode = .{ .width = @intCast(m.width), .height = @intCast(m.height), .rate = @intCast(m.refresh) };
                if (m.flags & 1 != 0) s.now = one;
                if (m.flags & 2 != 0) s.best = one;
                for (s.modes.items) |o| if (std.meta.eql(o, one)) return false;
                s.modes.append(gpa, one) catch return false;
                std.mem.sort(Mode, s.modes.items, {}, Mode.less);
            },
            .done => return true,
            else => {},
        }
        return false;
    }

    /// How it is, or would be with `choice`.
    pub fn mode(s: *const Screen, choice: ?*const Display) Mode {
        const own = s.now orelse s.best orelse if (s.modes.items.len > 0) s.modes.items[0] else Mode{ .width = 1920, .height = 1080, .rate = 60000 };
        const c = choice orelse return own;
        const start = if (c.width == 0) s.best orelse own else own;
        const size: [2]u16 = if (c.width > 0 and c.height > 0) .{ c.width, c.height } else .{ start.width, start.height };
        var best: ?Mode = null;
        for (s.modes.items) |m| {
            if (m.width != size[0] or m.height != size[1]) continue;
            if (c.rate != 0 and m.rate == c.rate) return m;
            if (best == null) best = m;
        }
        return best orelse own;
    }

    /// Every size once, the largest first.
    pub fn sizes(s: *const Screen, a: Allocator) []const [2]u16 {
        var out: std.ArrayList([2]u16) = .empty;
        for (s.modes.items) |m| {
            const one: [2]u16 = .{ m.width, m.height };
            if (out.items.len == 0 or !std.meta.eql(out.items[out.items.len - 1], one)) out.append(a, one) catch break;
        }
        return out.items;
    }
    pub fn rates(s: *const Screen, a: Allocator, size: [2]u16) []const u32 {
        var out: std.ArrayList(u32) = .empty;
        for (s.modes.items) |m| if (m.width == size[0] and m.height == size[1]) out.append(a, m.rate) catch break;
        return out.items;
    }
};

/// "60 Hz". Where two rates would be called the same, each says more: "59.94 Hz".
pub fn hertz(a: Allocator, rate: u32, all: []const u32) []const u8 {
    const whole = (rate + 500) / 1000;
    var same: usize = 0;
    for (all) |r| same += @intFromBool((r + 500) / 1000 == whole);
    if (same < 2) return a.print("{d} Hz", .{whole}) catch "";
    const part = (rate + 5) / 10;
    return a.print("{d}.{d:0>2} Hz", .{ part / 100, part % 100 }) catch "";
}
pub fn dots(a: Allocator, size: [2]u16) []const u8 {
    return a.print("{d} × {d}", .{ size[0], size[1] }) catch "";
}

test "what a display can do, and what it is asked for" {
    const t = std.testing;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var s: Screen = .{ .id = 1 };
    const list = [_][4]i32{ .{ 0, 1280, 720, 60000 }, .{ 1, 1920, 1080, 59940 }, .{ 2, 2560, 1440, 143981 }, .{ 0, 1920, 1080, 60000 }, .{ 0, 2560, 1440, 60000 }, .{ 0, 1920, 1080, 60000 } };
    for (list) |m| try t.expect(!s.hear(a, .{ .mode = .{ .flags = @intCast(m[0]), .width = m[1], .height = m[2], .refresh = m[3] } }));
    _ = s.hear(a, .{ .name = .{ .name = "DP-1" } });
    try t.expect(s.hear(a, .{ .done = .{} }));
    try t.expectEqualStrings("DP-1", s.name.slice());
    const sizes = s.sizes(a);
    try t.expectEqual(3, sizes.len);
    try t.expectEqualStrings("2560 × 1440", dots(a, sizes[0]));
    const r = s.rates(a, .{ 1920, 1080 });
    try t.expectEqual(2, r.len);
    try t.expectEqualStrings("60.00 Hz", hertz(a, r[0], r));
    try t.expectEqualStrings("59.94 Hz", hertz(a, r[1], r));
    try t.expectEqualStrings("144 Hz", hertz(a, 143981, s.rates(a, .{ 2560, 1440 })));
    try t.expectEqual(1920, s.mode(null).width);
    // Nothing chosen: what it likes best.
    try t.expectEqual(2560, s.mode(&.{ .name = "DP-1" }).width);
    // A rate it doesn't have at that size: the quickest there is.
    try t.expectEqual(60000, s.mode(&.{ .name = "DP-1", .width = 1280, .height = 720, .rate = 143981 }).rate);
}
