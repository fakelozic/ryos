//! Tests that files come through everything whole: on this disk, between disks, stopped halfway.

const std = @import("std");
const zui = @import("zui");
const fs = @import("shared").fs;
const jobs = @import("jobs.zig");
const trash_mod = @import("shared").trash;

const linux = std.os.linux;
const testing = std.testing;
const gpa = testing.allocator;
const cwd = linux.AT.FDCWD;

/// A folder to play in, on the disk the project is on or on another one.
const Box = struct {
    arena: std.heap.ArenaAllocator,
    path: [:0]const u8,
    trash: trash_mod.Trash,

    fn init(b: *Box, on: []const u8) !void {
        b.arena = .init(gpa);
        const a = b.arena.allocator();
        var r: [8]u8 = undefined;
        _ = linux.getrandom(&r, 8, 0);
        var here: [4096]u8 = undefined;
        const base = if (on.len > 0) on else try a.print("{s}/.zig-cache", .{try zui.os.sys.currentFolder(&here)});
        b.path = try a.printSentinel("{s}/buzz-test-{x}", .{ base, std.mem.readInt(u64, &r, .little) }, 0);
        _ = try fs.ok(linux.mkdirat(cwd, b.path, 0o755));
        b.trash = .{ .gpa = gpa, .home = try b.at("home/share/Trash") };
    }
    fn deinit(b: *Box) void {
        var p: fs.Progress = .{};
        var t: fs.Trouble = .{};
        var w: fs.Work = .{ .progress = &p, .trouble = &t, .buffer = &.{} };
        // What went into the trash of another disk, and only that.
        if (b.trash.list()) |items| {
            for (items) |i| {
                if (std.mem.startsWith(u8, i.path, b.path) and !std.mem.eql(u8, i.ref.trash, b.trash.home)) b.trash.erase(&w, i.ref) catch {};
                i.free(gpa);
            }
            gpa.free(items);
        } else |_| {}
        fs.erase(&w, cwd, b.path) catch {};
        b.arena.deinit();
    }
    fn at(b: *Box, rel: []const u8) ![:0]const u8 {
        return b.arena.allocator().printSentinel("{s}/{s}", .{ b.path, rel }, 0);
    }
    fn dir(b: *Box, rel: []const u8) !void {
        _ = try fs.ok(linux.mkdirat(cwd, try b.at(rel), 0o755));
    }
    fn file(b: *Box, rel: []const u8, data: []const u8) !void {
        const fd: linux.fd_t = @intCast(try fs.ok(linux.openat(cwd, try b.at(rel), .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true }, 0o644)));
        defer fs.close(fd);
        try zui.os.sys.writeAll(fd, data);
    }
    fn do(b: *Box, job: jobs.Job) jobs.Result {
        var p: fs.Progress = .{};
        return jobs.run(gpa, &b.trash, .empty, job, &p);
    }

    /// What is in `rel`, one line per thing: name, kind, permissions, age and contents.
    fn picture(b: *Box, rel: []const u8) ![]u8 {
        var lines: std.ArrayList([]u8) = .empty;
        defer {
            for (lines.items) |l| gpa.free(l);
            lines.deinit(gpa);
        }
        try look(&lines, try b.at(rel), "");
        std.mem.sort([]u8, lines.items, {}, struct {
            fn less(_: void, x: []u8, y: []u8) bool {
                return std.mem.lessThan(u8, x, y);
            }
        }.less);
        return std.mem.join(gpa, "\n", @ptrCast(lines.items));
    }
};

fn look(lines: *std.ArrayList([]u8), path: []const u8, rel: []const u8) !void {
    const z = try gpa.dupeSentinel(u8, path, 0);
    defer gpa.free(z);
    const fd = try fs.openDir(cwd, z, false);
    defer fs.close(fd);
    var names: fs.Names = .{ .fd = fd };
    while (try names.next()) |e| {
        const i = try fs.info(fd, e.name);
        const full = try fs.joinPath(gpa, path, e.name);
        defer gpa.free(full);
        const r = try gpa.print("{s}/{s}", .{ rel, e.name });
        defer gpa.free(r);
        var hash: u64 = 0;
        var buf: [4096]u8 = undefined;
        if (i.is(linux.S.IFREG)) {
            const f: linux.fd_t = @intCast(try fs.ok(linux.openat(fd, e.name, .{}, 0)));
            defer fs.close(f);
            var h: std.hash.Wyhash = .init(0);
            while (true) {
                const n = try fs.ok(linux.read(f, &buf, buf.len));
                if (n == 0) break;
                h.update(buf[0..n]);
            }
            hash = h.final();
        } else if (i.is(linux.S.IFLNK)) {
            hash = std.hash.Wyhash.hash(0, buf[0..try fs.ok(linux.readlinkat(fd, e.name, &buf, buf.len))]);
        }
        // A folder's own time changes with what goes in and out of it.
        const age: i64 = if (i.isDir()) 0 else i.mtime.sec;
        try lines.append(gpa, try gpa.print("{s} {o} {d} {d} {x}", .{ r, i.mode, if (i.isDir()) 0 else i.size, age, hash }));
        if (i.isDir()) try look(lines, full, r);
    }
}

fn same(want: []const u8, got: []u8) !void {
    defer gpa.free(got);
    try testing.expectEqualStrings(want, got);
}

/// Another disk than the project's, for moves between disks.
const other_disk = "/dev/shm";

fn fill(b: *Box) !void {
    try b.dir("a");
    try b.dir("a/deep");
    try b.dir("a/deep/er");
    try b.dir("b");
    try b.file("a/one.txt", "one");
    try b.file("a/empty", "");
    try b.file("a/deep/naïve – name\nwith a line.txt", "two");
    const big = try gpa.alloc(u8, 3 << 20);
    defer gpa.free(big);
    var rng: std.Random.DefaultPrng = .init(7);
    rng.random().bytes(big);
    try b.file("a/deep/er/big.bin", big);
    _ = try fs.ok(linux.symlinkat("../one.txt", cwd, try b.at("a/deep/link")));
    _ = try fs.ok(linux.symlinkat("/nowhere at all", cwd, try b.at("a/broken")));
    _ = try fs.ok(linux.mknodat(cwd, try b.at("a/pipe"), linux.S.IFIFO | 0o600, 0));
    // A hole in the middle, and at the end.
    const fd: linux.fd_t = @intCast(try fs.ok(linux.openat(cwd, try b.at("a/holes"), .{ .ACCMODE = .WRONLY, .CREAT = true }, 0o755)));
    defer fs.close(fd);
    _ = try fs.ok(linux.pwrite(fd, "start", 5, 0));
    _ = try fs.ok(linux.pwrite(fd, "middle", 6, 40 << 20));
    _ = try fs.ok(linux.ftruncate(fd, 90 << 20));
    _ = linux.fsetxattr(fd, "user.note", "kept", 4, 0);
    const old = [2]linux.timespec{ .{ .sec = 1_000_000_000, .nsec = 5 }, .{ .sec = 1_000_000_000, .nsec = 5 } };
    _ = try fs.ok(linux.futimens(fd, &old));
    _ = try fs.ok(linux.fchmodat(cwd, try b.at("a/one.txt"), 0o400));
    _ = try fs.ok(linux.fchmodat(cwd, try b.at("a/deep/er"), 0o500));
}

test "names" {
    var buf: [256]u8 = undefined;
    const cases = [_][3][]const u8{
        .{ "photo.jpg", "photo (2).jpg", "" },   .{ "photo (2).jpg", "photo (3).jpg", "" }, .{ "Chapter 1", "Chapter 1 (2)", "" },
        .{ "a.tar.gz", "a (2).tar.gz", "" },     .{ ".bashrc", ".bashrc (2)", "" },         .{ "v1.2 notes", "v1.2 notes (2)", "" },
        .{ "Photos (9)", "Photos (10)", "" },    .{ "(2)", "(2) (2)", "" },                 .{ "my.folder", "my.folder (2)", "d" },
        .{ "x (01).txt", "x (01) (2).txt", "" }, .{ "report.", "report. (2)", "" },         .{ "f(x).txt", "f(x) (2).txt", "" },
    };
    for (cases) |c| try testing.expectEqualStrings(c[1], fs.nextName(&buf, c[0], c[2].len > 0));
    var long: [255]u8 = undefined;
    for (&long, 0..) |*c, i| c.* = if (i % 2 == 0) 0xc3 else 0xa9;
    @memcpy(long[251..], ".txt");
    const n = fs.nextName(&buf, &long, false);
    try testing.expect(n.len <= 255 and std.unicode.utf8ValidateSlice(n[0 .. n.len - 8]));
    try testing.expectEqualStrings("b", fs.baseName("/a/b/"));
    try testing.expectEqualStrings("/", fs.baseName("/"));
    try testing.expectEqualStrings("/", fs.parentPath("/a").?);
    try testing.expectEqual(null, fs.parentPath("/"));
    for ([_][]const u8{ "", ".", "..", "a/b", "a\x00b", &@as([256]u8, @splat('a')) }) |bad| try testing.expect(!fs.goodName(bad));
}

test "a copy is the same in every way, here and on another disk" {
    for ([_][]const u8{ "", other_disk }) |disk| {
        var b: Box = undefined;
        try b.init("");
        defer b.deinit();
        var c: Box = undefined;
        try c.init(disk);
        defer c.deinit();
        try fill(&b);
        const before = try b.picture("a");
        defer gpa.free(before);
        var r = b.do(.{ .copy = .{ .from = &.{try b.at("a")}, .to = c.path } });
        defer r.deinit();
        try testing.expectEqual(0, r.trouble.count);
        try same(before, try b.picture("a"));
        try same(before, try c.picture("a"));
        // The hole takes no room.
        var s: linux.Statx = undefined;
        _ = try fs.ok(linux.statx(cwd, try c.at("a/holes"), 0, .{ .BLOCKS = true }, &s));
        try testing.expect(s.blocks * 512 < 8 << 20);
        var note: [8]u8 = undefined;
        if (disk.len == 0) try testing.expectEqual(4, try fs.ok(linux.getxattr(try c.at("a/holes"), "user.note", &note, 8)));
        // Once more, next to the first; then into itself.
        var r2 = b.do(.{ .copy = .{ .from = &.{try b.at("a")}, .to = c.path } });
        defer r2.deinit();
        try testing.expectEqualStrings("a (2)", fs.baseName(r2.places[0]));
        try same(before, try c.picture("a (2)"));
        var r3 = b.do(.{ .copy = .{ .from = &.{try b.at("a")}, .to = try b.at("a/deep") } });
        defer r3.deinit();
        try testing.expectEqual(error.IntoItself, r3.trouble.err);
        try same(before, try b.picture("a"));
    }
}

test "a move takes everything along, here and to another disk, and back" {
    for ([_][]const u8{ "", other_disk }) |disk| {
        var b: Box = undefined;
        try b.init("");
        defer b.deinit();
        var c: Box = undefined;
        try c.init(disk);
        defer c.deinit();
        try fill(&b);
        _ = try fs.ok(linux.fchmodat(cwd, try b.at("a/deep/er"), 0o700));
        const before = try b.picture("a");
        defer gpa.free(before);
        var r = b.do(.{ .move = .{ .from = &.{try b.at("a")}, .to = c.path } });
        defer r.deinit();
        try testing.expectEqual(0, r.trouble.count);
        try testing.expect(!fs.exists(cwd, try b.at("a")));
        try same(before, try c.picture("a"));
        var u = b.do(.{ .undo = .{ .steps = r.steps, .again = false } });
        defer u.deinit();
        try testing.expectEqual(0, u.trouble.count);
        try same(before, try b.picture("a"));
        try same("", try c.picture("."));
    }
}

test "a move to another disk that can't take everything leaves the original whole" {
    var b: Box = undefined;
    try b.init("");
    defer b.deinit();
    var c: Box = undefined;
    try c.init(other_disk);
    defer c.deinit();
    try fill(&b);
    _ = try fs.ok(linux.fchmodat(cwd, try b.at("a/deep/er"), 0o700));
    // Not even its owner may read this one.
    try b.file("a/deep/secret", "x");
    _ = try fs.ok(linux.fchmodat(cwd, try b.at("a/deep/secret"), 0));
    var r = b.do(.{ .move = .{ .from = &.{try b.at("a")}, .to = c.path } });
    defer r.deinit();
    try testing.expectEqual(1, r.trouble.count);
    try testing.expectEqualStrings("secret", r.trouble.name());
    try testing.expectEqual(error.Denied, r.trouble.err);
    try testing.expectEqual(0, r.worked);
    try same("", try c.picture("."));
    try testing.expect(fs.exists(cwd, try b.at("a/deep/er/big.bin")));
    // A copy brings all the rest, and says what is missing.
    var r2 = b.do(.{ .copy = .{ .from = &.{try b.at("a")}, .to = c.path } });
    defer r2.deinit();
    try testing.expectEqual(1, r2.trouble.count);
    try testing.expect(fs.exists(cwd, try c.at("a/deep/er/big.bin")));
}

test "the trash: in, listed, out again, gone" {
    var b: Box = undefined;
    try b.init("");
    defer b.deinit();
    try fill(&b);
    const before = try b.picture("a");
    defer gpa.free(before);
    var r = b.do(.{ .discard = &.{ try b.at("a"), try b.at("b") } });
    defer r.deinit();
    try testing.expectEqual(2, r.worked);
    try testing.expect(!fs.exists(cwd, try b.at("a")));
    try b.file("a", "a new thing with the old name");
    const items = try b.trash.list();
    defer {
        for (items) |i| i.free(gpa);
        gpa.free(items);
    }
    var mine: usize = 0;
    for (items) |i| if (std.mem.eql(u8, i.ref.trash, b.trash.home)) {
        mine += 1;
        try testing.expect(std.mem.eql(u8, i.path, try b.at("a")) or std.mem.eql(u8, i.path, try b.at("b")));
        try testing.expect(i.when > 1_700_000_000);
    };
    try testing.expectEqual(2, mine);
    // The name is taken now: it comes back beside it, and nothing is written over.
    var u = b.do(.{ .undo = .{ .steps = r.steps, .again = false } });
    defer u.deinit();
    try testing.expectEqual(0, u.trouble.count);
    try same(before, try b.picture("a (2)"));
    try testing.expect(fs.exists(cwd, try b.at("b")));
    try same("", try b.picture("home/share/Trash/files"));
    try same("", try b.picture("home/share/Trash/info"));
    // For good.
    var d = b.do(.{ .discard = &.{try b.at("a (2)")} });
    defer d.deinit();
    var e = b.do(.{ .erase = &.{d.steps[0].discarded.ref} });
    defer e.deinit();
    try testing.expectEqual(0, e.trouble.count);
    try same("", try b.picture("home/share/Trash/files"));
    try same("", try b.picture("home/share/Trash/info"));
}

test "deleting doesn't follow links" {
    var b: Box = undefined;
    try b.init("");
    defer b.deinit();
    try b.dir("keep");
    try b.file("keep/x", "x");
    try b.dir("go");
    _ = try fs.ok(linux.symlinkat("../keep", cwd, try b.at("go/link")));
    var d = b.do(.{ .discard = &.{try b.at("go")} });
    defer d.deinit();
    var e = b.do(.{ .erase = &.{d.steps[0].discarded.ref} });
    defer e.deinit();
    try testing.expectEqual(0, e.trouble.count);
    try testing.expect(fs.exists(cwd, try b.at("keep/x")));
}

test "replacing puts the old one in the trash" {
    var b: Box = undefined;
    try b.init("");
    defer b.deinit();
    try b.dir("a");
    try b.dir("b");
    try b.file("a/x.txt", "new");
    try b.file("b/x.txt", "old");
    const before = try b.picture("b");
    defer gpa.free(before);
    for ([_]bool{ false, true }) |moving| {
        const t: jobs.Job.Transfer = .{ .from = &.{try b.at("a/x.txt")}, .to = try b.at("b"), .clash = .replace };
        var r = b.do(if (moving) .{ .move = t } else .{ .copy = t });
        defer r.deinit();
        try testing.expectEqual(0, r.trouble.count);
        try testing.expectEqualStrings("x.txt", fs.baseName(r.places[0]));
        try testing.expectEqual(moving, !fs.exists(cwd, try b.at("a/x.txt")));
        try testing.expectEqual(3, (try fs.info(cwd, try b.at("b/x.txt"))).size);
        var u = b.do(.{ .undo = .{ .steps = r.steps, .again = false } });
        defer u.deinit();
        try testing.expectEqual(0, u.trouble.count);
        try same(before, try b.picture("b"));
        try testing.expect(fs.exists(cwd, try b.at("a/x.txt")));
        // A folder that holds the thing itself can't be replaced by it.
    }
    try b.dir("c");
    try b.dir("c/c");
    var r = b.do(.{ .move = .{ .from = &.{try b.at("c/c")}, .to = b.path, .clash = .replace } });
    defer r.deinit();
    try testing.expectEqual(error.IntoItself, r.trouble.err);
    try testing.expect(fs.exists(cwd, try b.at("c/c")));
}

test "rename and new folder" {
    var b: Box = undefined;
    try b.init("");
    defer b.deinit();
    try b.file("x", "1");
    try b.file("y", "22");
    var r = b.do(.{ .rename = .{ .path = try b.at("x"), .name = "y" } });
    defer r.deinit();
    try testing.expectEqual(error.Exists, r.trouble.err);
    var r2 = b.do(.{ .rename = .{ .path = try b.at("x"), .name = "X" } });
    defer r2.deinit();
    try testing.expectEqual(0, r2.trouble.count);
    for ([_][]const u8{ "New folder", "New folder (2)", "New folder (3)" }) |want| {
        var f = b.do(.{ .folder = .{ .in = b.path, .name = "New folder" } });
        defer f.deinit();
        try testing.expectEqualStrings(want, fs.baseName(f.places[0]));
    }
}

const Stopper = struct {
    p: *fs.Progress,
    after: u64,
    fn go(s: Stopper) void {
        zui.os.sys.sleepNs(s.after);
        s.p.stop.store(true, .monotonic);
    }
};

test "stopped halfway: nothing half, nothing lost" {
    var b: Box = undefined;
    try b.init("");
    defer b.deinit();
    var c: Box = undefined;
    try c.init(other_disk);
    defer c.deinit();
    try fill(&b);
    _ = try fs.ok(linux.fchmodat(cwd, try b.at("a/deep/er"), 0o700));
    const before = try b.picture("a");
    defer gpa.free(before);
    var cut: usize = 0;
    for (0..60) |k| {
        var p: fs.Progress = .{};
        const t = try std.Thread.spawn(.{}, Stopper.go, .{Stopper{ .p = &p, .after = k * 100_000 }});
        const tr: jobs.Job.Transfer = .{ .from = &.{try b.at("a")}, .to = c.path };
        var r = jobs.run(gpa, &b.trash, .empty, if (k % 2 == 0) .{ .move = tr } else .{ .copy = tr }, &p);
        defer r.deinit();
        t.join();
        if (r.worked == 0) {
            cut += 1;
            try same(before, try b.picture("a"));
            try same("", try c.picture("."));
        } else {
            try same(before, try c.picture("a"));
            var u = b.do(.{ .undo = .{ .steps = r.steps, .again = false } });
            defer u.deinit();
            try testing.expectEqual(0, u.trouble.count);
            if (k % 2 == 1) {
                // The copy went to the trash of its own disk: out of the way.
                for (u.steps) |s| if (s == .discarded) {
                    var e = b.do(.{ .erase = &.{s.discarded.ref} });
                    e.deinit();
                };
            }
            try same(before, try b.picture("a"));
        }
    }
    try testing.expect(cut > 3);
}

test "anything at all, then undone step by step" {
    const rounds = 40;
    for (0..rounds) |seed| {
        var rng_state: std.Random.DefaultPrng = .init(seed);
        const rng = rng_state.random();
        var b: Box = undefined;
        try b.init("");
        defer b.deinit();
        var c: Box = undefined;
        try c.init(other_disk);
        defer c.deinit();
        const a = b.arena.allocator();
        try b.dir("w");
        try c.dir("w");
        const roots = [2][:0]const u8{ try b.at("w"), try c.at("w") };
        const names = [_][]const u8{ "a", "b", "c.txt", "c (2).txt", "d.tar.gz" };
        // A few files and folders to start with.
        for (0..14) |k| {
            const in = try pick(a, rng, &roots, true) orelse continue;
            const path = try fs.joinPath(a, in, names[rng.uintLessThan(usize, names.len)]);
            if (rng.boolean()) _ = linux.mkdirat(cwd, path, 0o755) else {
                const fd = fs.ok(linux.openat(cwd, path, .{ .ACCMODE = .WRONLY, .CREAT = true, .EXCL = true }, 0o644)) catch continue;
                defer fs.close(@intCast(fd));
                try zui.os.sys.writeAll(@intCast(fd), try a.print("file {d} of {d}", .{ k, seed }));
            }
        }
        var done: std.ArrayList(jobs.Result) = .empty;
        defer {
            for (done.items) |*r| r.deinit();
            done.deinit(gpa);
        }
        var before: std.ArrayList([]u8) = .empty;
        defer {
            for (before.items) |p| gpa.free(p);
            before.deinit(gpa);
        }
        const both = struct {
            fn of(x: *Box, y: *Box) ![]u8 {
                const p = try x.picture("w");
                defer gpa.free(p);
                const q = try y.picture("w");
                defer gpa.free(q);
                return gpa.print("{s}\n===\n{s}", .{ p, q });
            }
        }.of;
        for (0..12) |_| {
            var from: std.ArrayList([:0]const u8) = .empty;
            for (0..rng.intRangeAtMost(usize, 1, 3)) |_| {
                const p = try pick(a, rng, &roots, false) orelse continue;
                const twice = for (from.items) |o| {
                    if (std.mem.eql(u8, o, p)) break true;
                } else false;
                if (!twice) try from.append(a, p);
            }
            const to = (try pick(a, rng, &roots, true)).?;
            const t: jobs.Job.Transfer = .{ .from = from.items, .to = to, .clash = if (rng.boolean()) .both else .replace };
            const job: jobs.Job = switch (rng.uintLessThan(u8, 6)) {
                0 => .{ .copy = t },
                1, 2 => .{ .move = t },
                3 => .{ .discard = from.items },
                4 => .{ .folder = .{ .in = to, .name = names[rng.uintLessThan(usize, names.len)] } },
                else => if (from.items.len > 0) .{ .rename = .{ .path = from.items[0], .name = names[rng.uintLessThan(usize, names.len)] } } else continue,
            };
            try before.append(gpa, try both(&b, &c));
            try done.append(gpa, b.do(job));
            for (done.items[0 .. done.items.len - 1]) |*o| jobs.Step.follow(o.steps, done.last().?.steps);
        }
        try before.append(gpa, try both(&b, &c));
        var i = done.items.len;
        while (i > 0) {
            i -= 1;
            var u = b.do(.{ .undo = .{ .steps = done.items[i].steps, .again = false } });
            defer u.deinit();
            try testing.expectEqual(0, u.trouble.count);
            try testing.expect(!u.unsure);
            for (done.items) |*o| jobs.Step.follow(o.steps, u.steps);
            try same(before.items[i], try both(&b, &c));
            // Done again and undone again, now and then.
            if (rng.uintLessThan(u8, 3) == 0) {
                var again = b.do(.{ .undo = .{ .steps = u.steps, .again = true } });
                defer again.deinit();
                try testing.expectEqual(0, again.trouble.count);
                for (done.items) |*o| jobs.Step.follow(o.steps, again.steps);
                try same(before.items[i + 1], try both(&b, &c));
                var off = b.do(.{ .undo = .{ .steps = again.steps, .again = false } });
                defer off.deinit();
                for (done.items) |*o| jobs.Step.follow(o.steps, off.steps);
                try same(before.items[i], try both(&b, &c));
            }
        }
    }
}

/// A random thing below `roots`, or a folder (which may be a root itself).
fn pick(a: std.mem.Allocator, rng: std.Random, roots: []const [:0]const u8, folder: bool) !?[:0]const u8 {
    var all: std.ArrayList([:0]const u8) = .empty;
    if (folder) try all.appendSlice(a, roots);
    for (roots) |r| try gather(a, r, folder, &all);
    return if (all.items.len == 0) null else all.items[rng.uintLessThan(usize, all.items.len)];
}

fn gather(a: std.mem.Allocator, path: [:0]const u8, folder: bool, all: *std.ArrayList([:0]const u8)) !void {
    const fd = try fs.openDir(cwd, path, false);
    defer fs.close(fd);
    var names: fs.Names = .{ .fd = fd };
    while (try names.next()) |e| {
        const p = try fs.joinPath(a, path, e.name);
        const d = (try fs.info(fd, e.name)).isDir();
        if (d or !folder) try all.append(a, p);
        if (d) try gather(a, p, folder, all);
    }
}

/// What Folio, Vim and others do to save: a new file takes the old one's name.
fn saveOver(b: *Box, name: []const u8, data: []const u8) !void {
    try b.file("saving", data);
    _ = try fs.ok(linux.renameat(cwd, try b.at("saving"), cwd, try b.at(name)));
}

test "an undo asks before it touches another thing under the same name, and then does it" {
    var b: Box = undefined;
    try b.init("");
    defer b.deinit();
    try b.file("x", "original");
    try b.dir("sub");
    const jobs_: [3]jobs.Job = .{
        .{ .rename = .{ .path = try b.at("x"), .name = "y" } },
        .{ .copy = .{ .from = &.{try b.at("x")}, .to = try b.at("sub") } },
        .{ .move = .{ .from = &.{try b.at("x")}, .to = try b.at("sub") } },
    };
    for (jobs_, [_][]const u8{ "y", "sub/x", "sub/x" }, 0..) |job, new, n| {
        var r = b.do(job);
        defer r.deinit();
        try testing.expectEqual(0, r.trouble.count);
        // The one it was goes elsewhere, and another comes.
        try fs.rename(cwd, try b.at(new), cwd, try b.at("away"));
        try b.file(new, "unrelated");
        const before = try b.picture(".");
        defer gpa.free(before);
        var u = b.do(.{ .undo = .{ .steps = r.steps, .again = false } });
        defer u.deinit();
        try testing.expect(u.unsure and u.trouble.count == 0 and u.worked == 0 and u.places.len == 0);
        try testing.expectEqualStrings(fs.baseName(new), u.name);
        try same(before, try b.picture("."));
        // Asked again, it goes ahead.
        var sure = b.do(.{ .undo = .{ .steps = u.steps, .again = false } });
        defer sure.deinit();
        try testing.expect(!sure.unsure and sure.trouble.count == 0 and sure.worked == 1);
        try testing.expect(!fs.exists(cwd, try b.at(new)));
        // As it was, for the next.
        if (n != 1) _ = try fs.ok(linux.renameat(cwd, try b.at("away"), cwd, try b.at("x"))) else _ = try fs.ok(linux.unlinkat(cwd, try b.at("away"), 0));
    }
}

test "an undo of two things that took one name in turn asks nothing" {
    var b: Box = undefined;
    try b.init("");
    defer b.deinit();
    for ([_][]const u8{ "p", "q", "to" }) |n| try b.dir(n);
    try b.file("p/x", "one");
    try b.file("q/x", "two");
    var r = b.do(.{ .move = .{ .from = &.{ try b.at("p/x"), try b.at("q/x") }, .to = try b.at("to"), .clash = .replace } });
    defer r.deinit();
    try testing.expectEqual(3, r.steps.len);
    var u = b.do(.{ .undo = .{ .steps = r.steps, .again = false } });
    defer u.deinit();
    try testing.expect(!u.unsure and u.trouble.count == 0);
    for ([_][]const u8{ "p/x", "q/x" }) |n| try testing.expect(fs.exists(cwd, try b.at(n)));
}

test "an undo goes ahead when the thing was only written to, or is gone" {
    var b: Box = undefined;
    try b.init("");
    defer b.deinit();
    try b.file("x", "original");
    var r = b.do(.{ .rename = .{ .path = try b.at("x"), .name = "y" } });
    defer r.deinit();
    try b.file("y", "written in place");
    var u = b.do(.{ .undo = .{ .steps = r.steps, .again = false } });
    defer u.deinit();
    try testing.expect(!u.unsure and u.worked == 1 and fs.exists(cwd, try b.at("x")));
    _ = try fs.ok(linux.unlinkat(cwd, try b.at("x"), 0));
    var again = b.do(.{ .undo = .{ .steps = u.steps, .again = true } });
    defer again.deinit();
    try testing.expect(!again.unsure and again.trouble.count == 1 and again.trouble.err == error.NotFound);
}

test "a move of two of one name, one from another disk, is undone and done again" {
    var b: Box = undefined;
    try b.init("");
    defer b.deinit();
    var c: Box = undefined;
    try c.init(other_disk);
    defer c.deinit();
    try b.file("x", "from here");
    try c.dir("d");
    try c.file("d/x", "from there");
    var r = b.do(.{ .move = .{ .from = &.{ try b.at("x"), try c.at("d/x") }, .to = c.path, .clash = .replace } });
    defer r.deinit();
    try testing.expectEqual(0, r.trouble.count);
    const after = try c.picture("");
    defer gpa.free(after);
    var u = b.do(.{ .undo = .{ .steps = r.steps, .again = false } });
    defer u.deinit();
    try testing.expect(!u.unsure and u.trouble.count == 0);
    try testing.expect(fs.exists(cwd, try b.at("x")) and fs.exists(cwd, try c.at("d/x")) and !fs.exists(cwd, try c.at("x")));
    // The first of them is a new file now that it went to the other disk and back.
    var again = b.do(.{ .undo = .{ .steps = u.steps, .again = true } });
    defer again.deinit();
    try testing.expect(!again.unsure and again.trouble.count == 0);
    try same(after, try c.picture(""));
}

test "an undo knows a thing that went to another disk and back" {
    var b: Box = undefined;
    try b.init("");
    defer b.deinit();
    var c: Box = undefined;
    try c.init(other_disk);
    defer c.deinit();
    try b.file("x", "original");
    try b.dir("d");
    try b.file("d/in", "inside");
    var first = b.do(.{ .rename = .{ .path = try b.at("x"), .name = "y" } });
    defer first.deinit();
    var inside = b.do(.{ .rename = .{ .path = try b.at("d/in"), .name = "out" } });
    defer inside.deinit();
    var away = b.do(.{ .move = .{ .from = &.{ try b.at("y"), try b.at("d") }, .to = c.path } });
    defer away.deinit();
    for ([_]*jobs.Result{ &first, &inside }) |k| jobs.Step.follow(k.steps, away.steps);
    var home = b.do(.{ .undo = .{ .steps = away.steps, .again = false } });
    defer home.deinit();
    try testing.expect(!home.unsure and home.trouble.count == 0 and home.worked == 2);
    for ([_]*jobs.Result{ &first, &inside }) |k| jobs.Step.follow(k.steps, home.steps);
    for ([_]*jobs.Result{ &inside, &first }, [_][]const u8{ "d/in", "x" }) |k, was| {
        var u = b.do(.{ .undo = .{ .steps = k.steps, .again = false } });
        defer u.deinit();
        try testing.expect(!u.unsure and u.trouble.count == 0 and fs.exists(cwd, try b.at(was)));
    }
    // It still knows it from another.
    var r = b.do(.{ .rename = .{ .path = try b.at("x"), .name = "y" } });
    defer r.deinit();
    try saveOver(&b, "y", "saved");
    var u = b.do(.{ .undo = .{ .steps = r.steps, .again = false } });
    defer u.deinit();
    try testing.expect(u.unsure and fs.exists(cwd, try b.at("y")));
}

test "what a job brought is known after the job itself is forgotten, also of what was there already" {
    var b: Box = undefined;
    try b.init("");
    defer b.deinit();
    try b.file("x", "original");
    // The job's own memory, as it is with the thread: gone once it is done.
    const path = try gpa.dupeSentinel(u8, try b.at("x"), 0);
    var r = b.do(.{ .move = .{ .from = &.{path}, .to = try b.at(".") } });
    defer r.deinit();
    gpa.free(path);
    try testing.expectEqual(1, r.places.len);
    try testing.expectEqualStrings(try b.at("x"), r.places[0]);
}
