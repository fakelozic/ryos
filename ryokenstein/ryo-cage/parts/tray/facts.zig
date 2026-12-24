//! What an app in the background says of itself (`org.kde.StatusNotifierItem`): all of it is read at once, and
//! replaced at once.

const std = @import("std");
const zui = @import("zui");
const words = @import("words.zig");
const markup = @import("markup");
const pictures = @import("pictures");
const wire = zui.dbus.wire;
const eql = std.mem.eql;

/// A picture an app gives: by a name, or as points, which have a number (words.zig).
pub const Picture = struct { name: []const u8 = "", number: u64 = 0, points: []const u32 = &.{} };

pub const Facts = struct {
    arena: std.heap.ArenaAllocator,
    id: []const u8 = "",
    title: []const u8 = "",
    tip: []const u8 = "",
    status: words.Status = .active,
    /// Where it keeps its pictures.
    folder: []const u8 = "",
    usual: Picture = .{},
    alert: Picture = .{},
    over: Picture = .{},
    /// How large they are.
    px: u16,
    /// Where its menu is, if it has one.
    menu: []const u8 = "",
    only_menu: bool = false,

    pub fn deinit(f: *Facts) void {
        f.arena.deinit();
    }
    /// What it is called, the best first.
    pub fn name(f: *const Facts) []const u8 {
        for ([_][]const u8{ f.title, f.tip, f.id }) |n| if (n.len > 0) return n;
        return "";
    }
    /// Nothing to see, and nothing to know.
    pub fn empty(f: *const Facts) bool {
        return f.id.len == 0 and f.title.len == 0 and f.usual.name.len == 0 and f.usual.number == 0;
    }
    /// Whether it looks and works the same.
    pub fn same(f: *const Facts, g: *const Facts) bool {
        inline for (.{ "id", "title", "tip", "folder", "menu" }) |n| if (!eql(u8, @field(f, n), @field(g, n))) return false;
        inline for (.{ "usual", "alert", "over" }) |n| {
            if (!eql(u8, @field(f, n).name, @field(g, n).name) or @field(f, n).number != @field(g, n).number) return false;
        }
        return f.status == g.status and f.only_menu == g.only_menu and f.px == g.px;
    }
    pub fn picture(f: *const Facts, number: u64) ?[]const u32 {
        for ([_]*const Picture{ &f.usual, &f.alert, &f.over }) |p| if (p.number == number) return p.points;
        return null;
    }
};

/// Reads the answer to `GetAll`. `px`: how large its pictures are to be.
pub fn read(gpa: std.mem.Allocator, m: *const wire.Message, px: u16) !Facts {
    if (!eql(u8, m.signature, "a{sv}")) return error.BadMessage;
    var f: Facts = .{ .arena = .init(gpa), .px = px };
    errdefer f.deinit();
    const a = f.arena.allocator();
    var r = m.body();
    const end = try r.arrayEnd(8);
    while (r.pos < end) {
        try r.alignTo(8);
        const key = try r.string();
        const sig = try r.variant();
        if (eql(u8, sig, "s")) {
            const v = try r.string();
            if (eql(u8, key, "Id")) f.id = try markup.plain(a, v, 120) else if (eql(u8, key, "Title")) f.title = try markup.plain(a, v, 120) else if (eql(u8, key, "Status")) {
                f.status = if (eql(u8, v, "Passive")) .passive else if (eql(u8, v, "NeedsAttention")) .attention else .active;
            } else if (v.len <= 1024) {
                if (eql(u8, key, "IconName")) f.usual.name = try a.dupe(u8, v) else if (eql(u8, key, "AttentionIconName")) f.alert.name = try a.dupe(u8, v) else if (eql(u8, key, "OverlayIconName")) f.over.name = try a.dupe(u8, v) else if (eql(u8, key, "IconThemePath")) f.folder = try a.dupe(u8, v);
            }
        } else if (eql(u8, sig, "o")) {
            const v = try r.objectPath();
            if (eql(u8, key, "Menu") and v.len > 1 and v.len <= 255 and !eql(u8, v, "/NO_DBUSMENU")) f.menu = try a.dupe(u8, v);
        } else if (eql(u8, sig, "b")) {
            const v = try r.boolean();
            if (eql(u8, key, "ItemIsMenu")) f.only_menu = v;
        } else if (eql(u8, sig, "a(iiay)")) {
            const which: ?*Picture = if (eql(u8, key, "IconPixmap")) &f.usual else if (eql(u8, key, "AttentionIconPixmap")) &f.alert else if (eql(u8, key, "OverlayIconPixmap")) &f.over else null;
            const best = try pixmap(&r, px);
            if (which) |p| if (p.number == 0) if (best) |q| {
                const got = pictures.named.fit(gpa, q.data, q.w, q.h, q.w * 4, 4, .argb, px) orelse continue;
                defer gpa.free(got);
                p.points = try a.dupe(u32, got);
                p.number = numberOf(got);
            };
        } else if (eql(u8, sig, "(sa(iiay)ss)") and eql(u8, key, "ToolTip")) {
            try r.alignTo(8);
            _ = try r.string();
            try r.skip("a(iiay)");
            f.tip = try markup.plain(a, try r.string(), 120);
            _ = try r.string();
        } else try r.skip(sig);
    }
    return f;
}

/// The number a picture is asked for by: always the same for the same points, and never 0.
pub fn numberOf(points: []const u32) u64 {
    return @max(1, std.hash.Wyhash.hash(0, std.mem.sliceAsBytes(points)));
}

const Pixmap = struct { w: u32, h: u32, data: []const u8 };
/// The smallest that is large enough, or else the largest.
fn pixmap(r: *wire.Reader, px: u32) wire.Error!?Pixmap {
    var best: ?Pixmap = null;
    const end = try r.arrayEnd(8);
    while (r.pos < end) {
        try r.alignTo(8);
        const w = try r.int32();
        const h = try r.int32();
        const last = try r.arrayEnd(1);
        const data = r.data[r.pos..last];
        r.pos = last;
        if (w <= 0 or h <= 0 or w > 1024 or h > 1024 or data.len < @as(usize, @intCast(w)) * @as(usize, @intCast(h)) * 4) continue;
        const q: Pixmap = .{ .w = @intCast(w), .h = @intCast(h), .data = data };
        const b = best orelse {
            best = q;
            continue;
        };
        const mine = @max(q.w, q.h);
        const its = @max(b.w, b.h);
        if (if (its >= px) mine >= px and mine < its else mine > its) best = q;
    }
    return best;
}

const t = std.testing;

test "of several sizes the smallest that is large enough is taken" {
    var buf: [32 << 10]u8 = undefined;
    for ([_]struct { sizes: []const i32, px: u32, best: ?u32 }{
        .{ .sizes = &.{ 16, 48, 32 }, .px = 22, .best = 32 },
        .{ .sizes = &.{ 16, 8 }, .px = 22, .best = 16 },
        .{ .sizes = &.{ 22, 64 }, .px = 22, .best = 22 },
        .{ .sizes = &.{ 0, -3 }, .px = 22, .best = null },
        .{ .sizes = &.{}, .px = 22, .best = null },
    }) |c| {
        var w: wire.Writer = .{ .buf = &buf };
        wire.begin(&w, .reply, 0, 1, .{ .reply_serial = 1, .signature = "a(iiay)" });
        const all = w.beginArray(8);
        for (c.sizes) |s| {
            w.beginStruct();
            w.int32(s);
            w.int32(s);
            const bytes = w.beginArray(1);
            for (0..@intCast(@max(0, s * s * 4))) |_| w.byte(9);
            w.endArray(bytes);
        }
        w.endArray(all);
        wire.finish(&w);
        const m = try wire.parse(w.buf[0..w.len]);
        var r = m.body();
        const best = try pixmap(&r, c.px);
        try t.expectEqual(c.best, if (best) |b| b.w else null);
    }
    // One that says it is larger than what came with it, or larger than any is.
    for ([_][3]u32{ .{ 32, 32, 32 * 32 * 4 - 1 }, .{ 1025, 1, 1025 * 4 }, .{ 1 << 30, 1 << 30, 16 } }) |c| {
        var w: wire.Writer = .{ .buf = &buf };
        wire.begin(&w, .reply, 0, 1, .{ .reply_serial = 1, .signature = "a(iiay)" });
        const all = w.beginArray(8);
        w.beginStruct();
        w.int32(@intCast(c[0]));
        w.int32(@intCast(c[1]));
        const bytes = w.beginArray(1);
        for (0..c[2]) |_| w.byte(9);
        w.endArray(bytes);
        w.endArray(all);
        wire.finish(&w);
        const m = try wire.parse(w.buf[0..w.len]);
        var r = m.body();
        try t.expectEqual(null, try pixmap(&r, 22));
    }
}
