//! Where the windows of each app were last, so a new one opens there: `~/.local/state/ryo/places.zon`.
//! It is read when a window opens and written when one closes somewhere else than before; nothing is
//! kept in memory. So whoever deletes the file (Settings, "Forget all") makes us forget.

const std = @import("std");
const zui = @import("zui");
const sys = zui.os.sys;
const private_file = zui.os.private_file;
const Allocator = std.mem.Allocator;

pub const Place = struct {
    app: []const u8,
    x: i32,
    y: i32,
    w: i32 = 0,
    h: i32 = 0,

    /// Another window of the same app, such as a small one with details, has its own place.
    fn alike(a: Place, b: Place) bool {
        return std.mem.eql(u8, a.app, b.app) and near(a.w, b.w) and near(a.h, b.h);
    }

    fn near(a: i32, b: i32) bool {
        const most: i64 = @max(a, b);
        return (most - @min(a, b)) * 4 <= most;
    }
};

pub const Places = struct {
    path: sys.Path,

    /// The apps used last. The others are forgotten.
    const most = 200;
    const most_bytes = 64 << 10;

    /// Null: this person has no folder for such things.
    pub fn find(env: sys.Environ) ?Places {
        const folder = (sys.appFolder(env, "XDG_STATE_HOME", ".local/state", "ryo") catch return null) orelse return null;
        return .{ .path = sys.Path.join(&.{ folder.slice(), "places.zon" }) catch return null };
    }

    /// The left upper corner of the last window of this app that was about so large; or of any, if there
    /// was only one. In units.
    pub fn of(p: *const Places, gpa: Allocator, app: []const u8, size: [2]i32) ?[2]i32 {
        if (app.len == 0) return null;
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const new: Place = .{ .app = app, .x = 0, .y = 0, .w = size[0], .h = size[1] };
        var only: ?Place = null;
        var count: usize = 0;
        for (p.read(arena.allocator())) |one| {
            if (new.alike(one)) return .{ one.x, one.y };
            if (!std.mem.eql(u8, one.app, app)) continue;
            only = one;
            count += 1;
        }
        return if (count == 1) .{ only.?.x, only.?.y } else null;
    }

    pub fn keep(p: *const Places, gpa: Allocator, app: []const u8, at: [2]i32, size: [2]i32) void {
        if (app.len == 0 or app.len > 200) return;
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        p.add(arena.allocator(), .{ .app = app, .x = at[0], .y = at[1], .w = size[0], .h = size[1] }) catch {};
    }

    fn add(p: *const Places, a: Allocator, new: Place) !void {
        var list: std.ArrayList(Place) = .empty;
        for (p.read(a)) |one| {
            // Nothing new: nothing to write.
            if (one.alike(new)) if (one.x == new.x and one.y == new.y) return else continue;
            try list.append(a, one);
        }
        try list.append(a, new);
        var out: std.Io.Writer.Allocating = .init(a);
        try std.zon.stringify.serialize(list.items[list.items.len -| most..], .{}, &out.writer);
        const text = out.written();
        const name = p.path.slice();
        try sys.makePath(name[0..std.mem.findScalarLast(u8, name, '/').?], 0o700);
        try private_file.replace(name, text);
    }

    /// Lies in `a`. A file that can't be read is an empty one.
    fn read(p: *const Places, a: Allocator) []const Place {
        const text = private_file.readAlloc(a, p.path.z(), most_bytes, null) catch return &.{};
        const whole = a.dupeSentinel(u8, text, 0) catch return &.{};
        var wrong: std.zon.parse.Diagnostics = undefined;
        return std.zon.parse.fromSlice([]const Place, .{ .gpa = a, .arena = a, .source = whole, .diagnostics = &wrong }) catch &.{};
    }
};

test "a place is kept, the newest counts, and a deleted file is forgotten" {
    const t = std.testing;
    const dir = try private_file.testing_dir.make("ryo-places");
    defer private_file.testing_dir.removeTree(dir.slice()) catch {};
    const p: Places = .{ .path = try .join(&.{ dir.slice(), "state/places.zon" }) };
    const a = t.allocator;
    const large = [2]i32{ 900, 600 };
    const small = [2]i32{ 300, 400 };
    try t.expectEqual(null, p.of(a, "buzz", large));
    p.keep(a, "buzz", .{ 10, -20 }, large);
    p.keep(a, "a \"b\"\n", .{ 1, 2 }, small);
    p.keep(a, "buzz", .{ 30, 40 }, .{ 1000, 650 });
    p.keep(a, "", .{ 5, 5 }, small);
    try t.expectEqual([2]i32{ 30, 40 }, p.of(a, "buzz", large).?);
    try t.expectEqual([2]i32{ 1, 2 }, p.of(a, "a \"b\"\n", small).?);
    // Its first small window has no better place; from then on each kind has its own.
    try t.expectEqual([2]i32{ 30, 40 }, p.of(a, "buzz", small).?);
    p.keep(a, "buzz", .{ 500, 100 }, small);
    try t.expectEqual([2]i32{ 500, 100 }, p.of(a, "buzz", small).?);
    try t.expectEqual([2]i32{ 30, 40 }, p.of(a, "buzz", large).?);
    try t.expectEqual(null, p.of(a, "buzz", .{ 100, 100 }));
    var name: [32]u8 = undefined;
    for (0..Places.most) |i| p.keep(a, try std.fmt.bufPrint(&name, "app{d}", .{i}), .{ @intCast(i), 0 }, small);
    try t.expectEqual(null, p.of(a, "buzz", small));
    try t.expectEqual([2]i32{ 0, 0 }, p.of(a, "app0", small).?);
    // Settings empties it.
    for ([_][]const u8{ "not zon", ".{}" }) |text| {
        try private_file.replace(p.path.slice(), text);
        try t.expectEqual(null, p.of(a, "app1", small));
        p.keep(a, "app1", .{ 7, 7 }, small);
        try t.expectEqual([2]i32{ 7, 7 }, p.of(a, "app1", small).?);
    }
    // Closed where it already was: nothing is written.
    const mine = ".{.{ .app = \"app1\", .x = 7, .y = 7, .w = 300, .h = 400 }} // as I left it";
    try private_file.replace(p.path.slice(), mine);
    p.keep(a, "app1", .{ 7, 7 }, small);
    const still = try private_file.readAlloc(a, p.path.z(), 1000, null);
    defer a.free(still);
    try t.expectEqualStrings(mine, still);
}
