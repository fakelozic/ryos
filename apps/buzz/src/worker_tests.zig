//! Several jobs at once: which begin, which wait, and what pausing and stopping do.

const std = @import("std");
const drag = @import("drag_tests.zig");
const draw_mod = @import("draw.zig");
const jobs = @import("jobs.zig");
const fs = @import("shared").fs;
const tests = @import("app_tests.zig");
const sys = @import("zui").os.sys;

const Room = tests.Room;
const Worker = jobs.Worker;
const linux = std.os.linux;
const testing = std.testing;
const expect = testing.expect;
const expectEqual = testing.expectEqual;

/// Waits until `ok` says yes, 5 seconds at most.
fn until(w: *Worker, comptime ok: fn (*Worker) bool) !void {
    for (0..5000) |_| {
        if (ok(w)) return;
        sys.sleepNs(std.time.ns_per_ms);
    }
    return error.Slow;
}
fn idle(w: *Worker) bool {
    return !w.busy();
}
/// Has `h` look as if it copied on the disks `disks` already, without a thread.
fn stand(w: *Worker, a: std.mem.Allocator, paths: []const []const u8, reads: usize, disks: ?[]const u64) !*Worker.Held {
    const h = try a.create(Worker.Held);
    w.last += 1;
    h.* = .{ .id = w.last, .arena = .init(testing.allocator), .job = .{ .copy = .{ .from = &.{}, .to = "/" } }, .paths = paths, .reads = reads, .disks = disks };
    try w.held.append(testing.allocator, h);
    return h;
}

test "one disk copies one thing at a time, another begins at once, and names change meanwhile" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var w: Worker = .{ .gpa = testing.allocator, .trash = undefined, .wake = -1, .io = undefined };
    defer w.held.deinit(testing.allocator);
    const first = try stand(&w, a, &.{ "/a/film", "/b/film" }, 1, &.{ 1, 2 });
    const same = try stand(&w, a, &.{ "/a/song", "/b/song" }, 1, &.{ 1, 2 });
    const other = try stand(&w, a, &.{ "/c/x", "/d/x" }, 1, &.{ 3, 4 });
    const unknown = try stand(&w, a, &.{ "/e/x", "/f/x" }, 1, null);
    const name = try stand(&w, a, &.{ "/a/letter", "/a/note" }, 0, &.{});
    name.job = .{ .rename = .{ .path = "/a/letter", .name = "note" } };
    const second_name = try stand(&w, a, &.{"/a/New folder"}, 0, &.{});
    second_name.job = .{ .folder = .{ .in = "/a", .name = "New folder" } };
    try expect(w.may(first) and !w.may(same) and w.may(other) and !w.may(unknown) and w.may(name) and !w.may(second_name));
    // Asked for, or while the first one is paused, the second goes on as well.
    same.eager = true;
    try expect(w.may(same));
    same.eager = false;
    first.progress.hold(true);
    try expect(w.may(same));
}

test "what touches the same files waits, however much one hurries" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var w: Worker = .{ .gpa = testing.allocator, .trash = undefined, .wake = -1, .io = undefined };
    defer w.held.deinit(testing.allocator);
    _ = try stand(&w, a, &.{ "/a/photos", "/b/photos" }, 1, &.{ 1, 2 });
    // One folder is read twice: that disturbs nobody.
    const twice = try stand(&w, a, &.{ "/a/photos", "/c/photos" }, 1, &.{3});
    try expect(w.may(twice));
    for ([_][]const u8{ "/a/photos", "/a/photos/one.jpg", "/a", "/b/photos/new" }) |path| {
        const h = try stand(&w, a, &.{path}, 0, &.{});
        h.eager = true;
        try expect(!w.may(h));
        _ = w.held.pop();
    }
    const beside = try stand(&w, a, &.{"/a/photos 2"}, 0, &.{});
    try expect(w.may(beside));
}

test "a paused copy waits, goes on where it was, and a stopped one ends though it waits" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    const w = &r.b.worker;
    var p: fs.Progress = .{};
    // Paused before it began, by hand: `add` would be too quick.
    p.hold(true);
    const Run = struct {
        fn go(trash: *const @import("shared").trash.Trash, job: jobs.Job, on: *fs.Progress, out: *jobs.Result) void {
            out.* = jobs.run(std.heap.smp_allocator, trash, .empty, job, on);
        }
    };
    var out: jobs.Result = undefined;
    const job: jobs.Job = .{ .copy = .{ .from = &.{try r.at("notes.txt")}, .to = try r.at("music") } };
    const t = try std.Thread.spawn(.{}, Run.go, .{ w.trash, job, &p, &out });
    sys.sleepNs(30 * std.time.ns_per_ms);
    try expect(!r.has("music/notes.txt"));
    p.hold(false);
    t.join();
    try expect(r.has("music/notes.txt") and out.worked == 1);
    out.deinit();

    var q: fs.Progress = .{};
    q.hold(true);
    const job2: jobs.Job = .{ .copy = .{ .from = &.{try r.at("photo 2.jpg")}, .to = try r.at("music") } };
    const t2 = try std.Thread.spawn(.{}, Run.go, .{ w.trash, job2, &q, &out });
    sys.sleepNs(30 * std.time.ns_per_ms);
    q.end();
    t2.join();
    try expect(out.stopped and !r.has("music/photo 2.jpg"));
    out.deinit();
}

test "many jobs at once end as if they had come one by one" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    const w = &r.b.worker;
    const a = r.arena.allocator();
    for (0..40) |i| {
        const name = try a.print("n{d}", .{i});
        try r.file(name, name);
        try w.add(.{ .copy = .{ .from = &.{try r.at(name)}, .to = try r.at("docs") } });
        try w.add(.{ .rename = .{ .path = try r.at(try a.print("docs/n{d}", .{i})), .name = try a.print("m{d}", .{i}) } });
        try w.add(.{ .move = .{ .from = &.{try r.at(try a.print("docs/m{d}", .{i}))}, .to = try r.at("music") } });
    }
    try until(w, idle);
    var n: usize = 0;
    while (w.take()) |x| : (n += 1) {
        var y = x;
        defer y.deinit();
        try expectEqual(0, y.trouble.count);
        try expectEqual(1, y.worked);
    }
    try expectEqual(120, n);
    for (0..40) |i| {
        try expect(r.has(try a.print("music/m{d}", .{i})) and r.has(try a.print("n{d}", .{i})));
        try expect(!r.has(try a.print("docs/n{d}", .{i})) and !r.has(try a.print("docs/m{d}", .{i})));
    }
}

test "the card: pause, go on, begin at once and stop, and nothing under it is touched" {
    var r: Room = undefined;
    try r.init();
    defer r.deinit();
    const b = &r.b;
    const w = &b.worker;
    const a = r.arena.allocator();
    // Two that seem to go on, and never end by themselves.
    const one = try stand(w, a, &.{ "/a/film", "/b/film" }, 1, &.{1});
    const two = try stand(w, a, &.{ "/a/song", "/b/song" }, 1, &.{1});
    defer w.held.clearRetainingCapacity();
    one.since = b.app.now;
    one.progress.total.raw = 100;
    try expect(draw_mod.find(&b.app, .transfers) == null);
    b.app.now += std.time.ns_per_s;
    try drag.paint(b);
    _ = b.clickOn(.transfers);
    try expect(b.app.transfers.open);
    for ([_][2]f32{ .{ 1400, 900 }, .{ 958, 600 }, .{ 656, 400 }, .{ 360, 300 } }) |size| {
        b.app.sized(size);
        try b.apart();
        try drag.paint(b);
    }
    b.app.sized(.{ 958, 600 });
    _ = b.clickOn(.{ .pause = one.id });
    try expectEqual(1, one.progress.pause.raw);
    try drag.paint(b);
    _ = b.clickOn(.{ .carry_on = one.id });
    try expectEqual(0, one.progress.pause.raw);
    _ = b.clickOn(.{ .hurry = two.id });
    try expect(two.eager);
    try drag.paint(b);
    // A press between its words picks no file, and opens no menu.
    const s = draw_mod.find(&b.app, .{ .stop = one.id }).?;
    b.press(0x110, s.x - 150, s.y + 4);
    b.press(0x111, s.x - 150, s.y + 4);
    try expect(b.app.picked() == 0 and b.app.menu == null and b.app.hover == null);
    _ = b.clickOn(.{ .stop = one.id });
    try expect(one.progress.stop.raw and !two.progress.stop.raw);
    // Escape puts the card away, and stops nothing.
    b.key(.escape, false);
    try expect(!b.app.transfers.open and !two.progress.stop.raw);
}
