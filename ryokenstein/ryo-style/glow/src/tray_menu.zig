//! The menu of an app in the background, as it sends it (`com.canonical.dbusmenu`): rows, some with rows of
//! their own under them. menu.zig draws it as it does ours.

const std = @import("std");
const zui = @import("zui");
const words = @import("notify_words.zig");
const pictures = @import("notify_pictures.zig");
const wire = zui.dbus.wire;
const eql = std.mem.eql;
const Image = zui.draw.canvas.Image;

pub const most_rows = 200;
const most_deep = 8;

pub const Row = struct {
    id: i32,
    parent: i32,
    words: []const u8 = "",
    off: bool = false,
    hidden: bool = false,
    separator: bool = false,
    /// Whether it can be on, and whether it is.
    mark: enum { none, off, on } = .none,
    sub: bool = false,
    icon: ?Image = null,
    icon_name: []const u8 = "",
};

pub const Rows = struct {
    arena: std.heap.ArenaAllocator,
    list: []const Row = &.{},

    pub fn deinit(r: *Rows) void {
        r.arena.deinit();
    }

    /// Row `i` of those under `parent` that are seen, and whether a line is above it.
    pub fn at(r: *const Rows, parent: i32, i: usize) ?struct { *const Row, bool } {
        var n: usize = 0;
        var line = false;
        for (r.list) |*q| {
            if (q.parent != parent or q.hidden) continue;
            if (q.separator) {
                // Never above the first one, and never two.
                line = n > 0;
                continue;
            }
            if (n == i) return .{ q, line };
            n += 1;
            line = false;
        }
        return null;
    }
    pub fn find(r: *const Rows, id: i32) ?*const Row {
        for (r.list) |*q| if (q.id == id) return q;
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
    rows.list = s.list.items;
    return rows;
}

const Reading = struct {
    gpa: std.mem.Allocator,
    a: std.mem.Allocator,
    px: u32,
    list: std.ArrayList(Row) = .empty,

    fn node(s: *Reading, r: *wire.Reader, parent: ?i32, deep: usize) !void {
        try r.alignTo(8);
        var row: Row = .{ .id = try r.int32(), .parent = parent orelse 0 };
        const props = try r.arrayEnd(8);
        while (r.pos < props) {
            try r.alignTo(8);
            const key = try r.string();
            const sig = try r.variant();
            if (eql(u8, sig, "s")) {
                const v = try r.string();
                if (eql(u8, key, "label")) row.words = try label(s.a, v) else if (eql(u8, key, "type")) row.separator = eql(u8, v, "separator") else if (eql(u8, key, "toggle-type")) {
                    if (v.len > 0 and row.mark == .none) row.mark = .off;
                } else if (eql(u8, key, "children-display")) row.sub = eql(u8, v, "submenu") else if (eql(u8, key, "icon-name") and v.len <= 256) row.icon_name = try s.a.dupe(u8, v);
            } else if (eql(u8, sig, "b")) {
                const v = try r.boolean();
                if (eql(u8, key, "enabled")) row.off = !v else if (eql(u8, key, "visible")) row.hidden = !v;
            } else if (eql(u8, sig, "i")) {
                const v = try r.int32();
                if (eql(u8, key, "toggle-state") and v == 1) row.mark = .on;
            } else if (eql(u8, sig, "ay") and eql(u8, key, "icon-data")) {
                const end = try r.arrayEnd(1);
                const data = r.data[r.pos..end];
                r.pos = end;
                if (data.len > 0 and data.len <= 64 << 10) row.icon = s.picture(data);
            } else try r.skip(sig);
        }
        // Only a mark that can be there is.
        if (parent != null) try s.list.append(s.a, row);
        const children = try r.arrayEnd(1);
        while (r.pos < children) {
            const sig = try r.variant();
            if (!eql(u8, sig, "(ia{sv}av)")) {
                try r.skip(sig);
                continue;
            }
            if (deep == most_deep or s.list.items.len >= most_rows) {
                r.pos = children;
                break;
            }
            try s.node(r, row.id, deep + 1);
        }
    }

    fn picture(s: *Reading, data: []const u8) ?Image {
        const out = s.a.alloc(u32, s.px * s.px) catch return null;
        if (!pictures.decodeSmall(s.gpa, data, s.px, out)) return null;
        return .{ .pixels = out, .width = s.px, .height = s.px, .id = pictures.newId() };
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
    return words.plain(a, out[0..n], 200);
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
            put(q, 2, &.{ .{ "label", .{ .s = "More" } }, .{ "children-display", .{ .s = "submenu" } } }, &.{three});
        }
        fn three(q: *wire.Writer) void {
            put(q, 3, &.{ .{ "label", .{ .s = "Loud" } }, .{ "toggle-type", .{ .s = "checkmark" } }, .{ "toggle-state", .{ .i = 1 } } }, &.{});
        }
        fn hidden(q: *wire.Writer) void {
            put(q, 4, &.{.{ "visible", .{ .b = false } }}, &.{});
        }
    };
    put(&w, 0, &.{}, &.{ F.line, F.one, F.line, F.line, F.hidden, F.two, F.line });
    wire.finish(&w);
    const m = try wire.parse(w.buf[0..w.len]);
    var rows = try read(t.allocator, &m, 16);
    defer rows.deinit();
    const a, const above = rows.at(0, 0).?;
    try t.expect(a.off and !above and eql(u8, a.words, "Show"));
    const b, const line = rows.at(0, 1).?;
    try t.expect(b.sub and line and b.id == 2);
    try t.expect(rows.at(0, 2) == null);
    try t.expectEqual(.on, rows.at(2, 0).?[0].mark);
}
