//! The menu of an app in the background, as it sends it (`com.canonical.dbusmenu`): rows, some with rows of
//! their own under them.

const std = @import("std");
const zui = @import("zui");
const words = @import("words.zig");
const numberOf = @import("facts.zig").numberOf;
const markup = @import("markup");
const pictures = @import("pictures");
const wire = zui.dbus.wire;
const eql = std.mem.eql;

const most_deep = 8;
/// So many points all pictures of a menu may have together before they are fitted: some 50 ms of reading.
const most_points = 4 << 20;

pub const Rows = struct {
    arena: std.heap.ArenaAllocator,
    list: []One = &.{},

    pub const One = struct {
        row: words.Row,
        points: []const u32 = &.{},
        hidden: bool = false,
        separator: bool = false,
    };

    pub fn deinit(r: *Rows) void {
        r.arena.deinit();
    }
    pub fn picture(r: *const Rows, number: u64) ?[]const u32 {
        for (r.list) |*q| if (q.row.points == number) return q.points;
        return null;
    }
};

/// Reads the answer to `GetLayout`. `px`: how large its pictures are.
pub fn read(gpa: std.mem.Allocator, m: *const wire.Message, px: u32) !Rows {
    if (!eql(u8, m.signature, "u(ia{sv}av)")) return error.BadMessage;
    var rows: Rows = .{ .arena = .init(gpa) };
    errdefer rows.deinit();
    var r = m.body();
    _ = try r.uint32();
    var s: Reading = .{ .gpa = gpa, .a = rows.arena.allocator(), .px = px };
    try s.node(&r, null, 0);
    // Only those that are seen, with the lines between them: never above the first one, and never two.
    var n: usize = 0;
    for (s.list.items, 0..) |one, i| {
        if (one.hidden or one.separator) continue;
        var line = false;
        var k = i;
        const above = while (k > 0) {
            k -= 1;
            const q = &s.list.items[k];
            if (q.row.parent != one.row.parent or q.hidden) continue;
            if (!q.separator) break true;
            line = true;
        } else false;
        s.seen.appendAssumeCapacity(one);
        s.seen.items[n].row.line = line and above;
        n += 1;
    }
    rows.list = s.seen.items;
    return rows;
}

const Reading = struct {
    gpa: std.mem.Allocator,
    a: std.mem.Allocator,
    px: u32,
    list: std.ArrayList(Rows.One) = .empty,
    seen: std.ArrayList(Rows.One) = .empty,
    left: usize = most_points,

    fn node(s: *Reading, r: *wire.Reader, parent: ?i32, deep: usize) !void {
        try r.alignTo(8);
        var one: Rows.One = .{ .row = .{ .id = try r.int32(), .parent = parent orelse 0 } };
        const row = &one.row;
        const props = try r.arrayEnd(8);
        while (r.pos < props) {
            try r.alignTo(8);
            const key = try r.string();
            const sig = try r.variant();
            if (eql(u8, sig, "s")) {
                const v = try r.string();
                if (eql(u8, key, "label")) row.words = try label(s.a, v) else if (eql(u8, key, "type")) one.separator = eql(u8, v, "separator") else if (eql(u8, key, "toggle-type")) {
                    if (v.len > 0 and row.mark == .none) row.mark = .off;
                } else if (eql(u8, key, "children-display")) row.sub = eql(u8, v, "submenu") else if (eql(u8, key, "icon-name") and v.len <= 256) row.icon = try s.a.dupe(u8, v);
            } else if (eql(u8, sig, "b")) {
                const v = try r.boolean();
                if (eql(u8, key, "enabled")) row.off = !v else if (eql(u8, key, "visible")) one.hidden = !v;
            } else if (eql(u8, sig, "i")) {
                const v = try r.int32();
                if (eql(u8, key, "toggle-state") and v == 1) row.mark = .on;
            } else if (eql(u8, sig, "ay") and eql(u8, key, "icon-data")) {
                const end = try r.arrayEnd(1);
                const data = r.data[r.pos..end];
                r.pos = end;
                if (data.len > 0 and data.len <= 64 << 10 and one.points.len == 0) if (s.picture(data)) |points| {
                    one.points = points;
                    row.points = numberOf(points);
                };
            } else try r.skip(sig);
        }
        // The first is the menu itself.
        if (parent != null) {
            try s.list.append(s.a, one);
            try s.seen.ensureTotalCapacity(s.a, s.list.items.len);
        }
        const children = try r.arrayEnd(1);
        while (r.pos < children) {
            const sig = try r.variant();
            if (!eql(u8, sig, "(ia{sv}av)")) {
                try r.skip(sig);
                continue;
            }
            if (deep == most_deep or s.list.items.len >= words.most_rows) {
                r.pos = children;
                break;
            }
            try s.node(r, row.id, deep + 1);
        }
    }

    fn picture(s: *Reading, data: []const u8) ?[]const u32 {
        const cost = pictures.named.points(data);
        if (cost > s.left) return null;
        s.left -= cost;
        const out = s.a.alloc(u32, s.px * s.px) catch return null;
        return if (pictures.named.decodeSmall(s.gpa, data, s.px, out)) out else null;
    }
};

/// Without the "_" in front of the letter that is a key: "_Quit" is "Quit", "a__b" is "a_b".
fn label(a: std.mem.Allocator, raw: []const u8) ![]const u8 {
    const out = try a.alloc(u8, raw.len);
    var n: usize = 0;
    var i: usize = 0;
    while (i < raw.len) : (i += 1) {
        if (raw[i] == '_') {
            if (i + 1 < raw.len and raw[i + 1] == '_') i += 1 else continue;
        }
        out[n] = raw[i];
        n += 1;
    }
    return markup.plain(a, out[0..n], 200);
}

const t = std.testing;

test "names in a menu" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    for ([_][2][]const u8{ .{ "_Quit", "Quit" }, .{ "a__b_", "a_b" }, .{ "Open\nnow", "Open now" }, .{ "", "" } }) |c| try t.expectEqualStrings(c[1], try label(arena.allocator(), c[0]));
}

/// Writes a row and what is under it, for the tests.
pub fn put(w: *wire.Writer, id: i32, props: []const struct { []const u8, union(enum) { s: []const u8, b: bool, i: i32 } }, under: []const *const fn (*wire.Writer) void) void {
    w.beginStruct();
    w.int32(id);
    const a = w.beginArray(8);
    for (props) |p| switch (p[1]) {
        .s => |v| w.entry(p[0], "s", v),
        .b => |v| w.entry(p[0], "b", v),
        .i => |v| w.entry(p[0], "i", v),
    };
    w.endArray(a);
    const c = w.beginArray(1);
    for (under) |f| {
        w.variant("(ia{sv}av)");
        f(w);
    }
    w.endArray(c);
}

test "rows, lines between them, marks, and rows under rows" {
    var buf: [4096]u8 = undefined;
    var w: wire.Writer = .{ .buf = &buf };
    wire.begin(&w, .reply, 0, 1, .{ .reply_serial = 1, .signature = "u(ia{sv}av)" });
    w.uint32(3);
    const F = struct {
        fn line(q: *wire.Writer) void {
            put(q, 9, &.{.{ "type", .{ .s = "separator" } }}, &.{});
        }
        fn one(q: *wire.Writer) void {
            put(q, 1, &.{ .{ "label", .{ .s = "_Show" } }, .{ "enabled", .{ .b = false } } }, &.{});
        }
        fn two(q: *wire.Writer) void {
            put(q, 2, &.{ .{ "label", .{ .s = "More" } }, .{ "children-display", .{ .s = "submenu" } } }, &.{ three, line, five });
        }
        fn three(q: *wire.Writer) void {
            put(q, 3, &.{ .{ "label", .{ .s = "Loud" } }, .{ "toggle-type", .{ .s = "checkmark" } }, .{ "toggle-state", .{ .i = 1 } } }, &.{});
        }
        fn hidden(q: *wire.Writer) void {
            put(q, 4, &.{.{ "visible", .{ .b = false } }}, &.{});
        }
        fn five(q: *wire.Writer) void {
            put(q, 5, &.{ .{ "label", .{ .s = "Quiet" } }, .{ "toggle-type", .{ .s = "radio" } } }, &.{});
        }
        fn six(q: *wire.Writer) void {
            put(q, 6, &.{.{ "label", .{ .s = "Next to it" } }}, &.{});
        }
    };
    put(&w, 0, &.{}, &.{ F.line, F.one, F.line, F.line, F.hidden, F.two, F.six, F.line });
    wire.finish(&w);
    const m = try wire.parse(w.buf[0..w.len]);
    var rows = try read(t.allocator, &m, 16);
    defer rows.deinit();
    const want = [_]words.Row{
        .{ .id = 1, .parent = 0, .words = "Show", .off = true },
        .{ .id = 2, .parent = 0, .words = "More", .line = true, .sub = true },
        .{ .id = 3, .parent = 2, .words = "Loud", .mark = .on },
        .{ .id = 5, .parent = 2, .words = "Quiet", .line = true, .mark = .off },
        .{ .id = 6, .parent = 0, .words = "Next to it" },
    };
    try t.expectEqual(want.len, rows.list.len);
    for (want, rows.list) |a, b| try t.expectEqualDeep(a, b.row);
}

test "pictures cost no more than a menu is worth" {
    const side = 512;
    const all = try t.allocator.alloc(u8, 4 * side * side);
    defer t.allocator.free(all);
    @memset(all, 255);
    const data = try zui.draw.png.encode(t.allocator, side, side, all);
    defer t.allocator.free(data);
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    var s: Reading = .{ .gpa = t.allocator, .a = arena.allocator(), .px = 16 };
    var read_ones: usize = 0;
    for (0..50) |_| read_ones += @intFromBool(s.picture(data) != null);
    try t.expectEqual(most_points / (side * side), read_ones);
}

test "a menu without end is cut" {
    const Deep = struct {
        fn Row(comptime n: i32) type {
            return struct {
                fn it(q: *wire.Writer) void {
                    put(q, n, &.{.{ "label", .{ .s = "Deeper" } }}, if (n < 12) &.{Row(n + 1).it} else &.{});
                }
            };
        }
        fn many(q: *wire.Writer) void {
            put(q, 7, &.{.{ "label", .{ .s = "Another" } }}, &.{});
        }
    };
    const buf = try t.allocator.alloc(u8, 64 << 10);
    defer t.allocator.free(buf);
    for ([_]struct { under: []const *const fn (*wire.Writer) void, rows: usize }{
        .{ .under = &.{Deep.Row(1).it}, .rows = most_deep },
        .{ .under = &@as([300]*const fn (*wire.Writer) void, @splat(Deep.many)), .rows = words.most_rows },
    }) |c| {
        var w: wire.Writer = .{ .buf = buf };
        wire.begin(&w, .reply, 0, 1, .{ .reply_serial = 1, .signature = "u(ia{sv}av)" });
        w.uint32(1);
        put(&w, 0, &.{}, c.under);
        wire.finish(&w);
        const m = try wire.parse(w.buf[0..w.len]);
        var rows = try read(t.allocator, &m, 16);
        defer rows.deinit();
        try t.expectEqual(c.rows, rows.list.len);
    }
}
