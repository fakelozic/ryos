//! What passes between the service and the window it opens: one "key value" line each, the value
//! written as in an address, so any name goes through.

const std = @import("std");
const app_mod = @import("app.zig");
const trash = @import("shared").trash;

const Gpa = std.mem.Allocator;

pub const Request = struct {
    kind: @FieldType(app_mod.Choose, "kind") = .open,
    title: []const u8 = "",
    accept: []const u8 = "",
    name: []const u8 = "",
    folder: []const u8 = "",
    /// The window of the app that asks, as it names it.
    parent: []const u8 = "",
    filters: []const app_mod.Filter = &.{},
    filter: usize = 0,
};

fn line(w: *std.Io.Writer, key: []const u8, value: []const u8) !void {
    try w.print("{s} ", .{key});
    try trash.escape(w, value);
    try w.writeByte('\n');
}

pub fn write(w: *std.Io.Writer, r: Request) !void {
    try line(w, "kind", @tagName(r.kind));
    try line(w, "title", r.title);
    try line(w, "accept", r.accept);
    try line(w, "name", r.name);
    try line(w, "folder", r.folder);
    try line(w, "parent", r.parent);
    for (r.filters) |f| {
        try line(w, "filter", f.name);
        for (f.globs) |g| try line(w, "glob", g);
        for (f.kinds) |k| try line(w, "type", k);
    }
    try w.print("current {d}\n", .{r.filter});
}

pub fn read(a: Gpa, text: []const u8) !Request {
    var r: Request = .{};
    var filters: std.ArrayList(app_mod.Filter) = .empty;
    var globs: std.ArrayList([]const u8) = .empty;
    var kinds: std.ArrayList([]const u8) = .empty;
    const close = struct {
        fn close(fs: *std.ArrayList(app_mod.Filter), g: *std.ArrayList([]const u8), k: *std.ArrayList([]const u8)) void {
            if (fs.items.len == 0) return;
            fs.items[fs.items.len - 1].globs = g.items;
            fs.items[fs.items.len - 1].kinds = k.items;
            g.* = .empty;
            k.* = .empty;
        }
    }.close;
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    while (lines.next()) |l| {
        const kv = std.mem.cutScalar(u8, l, ' ') orelse continue;
        const v = try trash.unescape(a, kv[1]);
        const is = std.mem.eql;
        if (is(u8, kv[0], "kind")) r.kind = std.meta.stringToEnum(@TypeOf(r.kind), v) orelse .open;
        if (is(u8, kv[0], "title")) r.title = v;
        if (is(u8, kv[0], "accept")) r.accept = v;
        if (is(u8, kv[0], "name")) r.name = v;
        if (is(u8, kv[0], "folder")) r.folder = v;
        if (is(u8, kv[0], "parent")) r.parent = v;
        if (is(u8, kv[0], "filter")) {
            close(&filters, &globs, &kinds);
            try filters.append(a, .{ .name = v });
        }
        if (is(u8, kv[0], "glob")) try globs.append(a, v);
        if (is(u8, kv[0], "type")) try kinds.append(a, v);
        if (is(u8, kv[0], "current")) r.filter = std.fmt.parseInt(usize, v, 10) catch 0;
    }
    close(&filters, &globs, &kinds);
    r.filters = filters.items;
    return r;
}

pub const Answer = struct { paths: []const []const u8 = &.{}, filter: usize = 0 };

pub fn writeAnswer(w: *std.Io.Writer, r: Answer) !void {
    for (r.paths) |p| try line(w, "path", p);
    try w.print("filter {d}\nok\n", .{r.filter});
}

/// Null: closed without choosing (or cut short).
pub fn readAnswer(a: Gpa, text: []const u8) !?Answer {
    if (!std.mem.endsWith(u8, text, "\nok\n")) return null;
    var r: Answer = .{};
    var paths: std.ArrayList([]const u8) = .empty;
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    while (lines.next()) |l| {
        const kv = std.mem.cutScalar(u8, l, ' ') orelse continue;
        if (std.mem.eql(u8, kv[0], "path")) try paths.append(a, try trash.unescape(a, kv[1]));
        if (std.mem.eql(u8, kv[0], "filter")) r.filter = std.fmt.parseInt(usize, kv[1], 10) catch 0;
    }
    if (paths.items.len == 0) return null;
    r.paths = paths.items;
    return r;
}

test "there and back" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var w: std.Io.Writer.Allocating = .init(a);
    try write(&w.writer, .{ .kind = .save, .title = "Save “x”\nnow", .name = "a b%20\n.txt", .folder = "/h ü", .parent = "wayland:a1", .filter = 1, .filters = &.{ .{ .name = "All", .globs = &.{"*"} }, .{ .name = "Pictures", .kinds = &.{ "image/*", "x/y" } } } });
    const r = try read(a, w.written());
    try std.testing.expectEqualStrings("a b%20\n.txt", r.name);
    try std.testing.expectEqualStrings("Save “x”\nnow", r.title);
    try std.testing.expectEqualStrings("wayland:a1", r.parent);
    try std.testing.expectEqual(2, r.filters.len);
    try std.testing.expectEqualStrings("*", r.filters[0].globs[0]);
    try std.testing.expectEqualStrings("x/y", r.filters[1].kinds[1]);
    var o: std.Io.Writer.Allocating = .init(a);
    try writeAnswer(&o.writer, .{ .paths = &.{ "/a\nb", "/c" }, .filter = 1 });
    try std.testing.expectEqualStrings("/a\nb", (try readAnswer(a, o.written())).?.paths[0]);
    try std.testing.expectEqual(null, try readAnswer(a, "path /a\n"));
}
