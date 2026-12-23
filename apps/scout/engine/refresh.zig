//! Brings the file of names up to date. Runs as its own process, so what it needs in memory is gone
//! when it is done, and a search goes on with the old names meanwhile.
//!
//! A folder that didn't change since the last time isn't read again: to ask for its date takes a
//! fifth of the work.

const std = @import("std");
const os = @import("os");
const names = @import("names.zig");
const sys = os.sys;
const linux = std.os.linux;

/// Few enough to leave room for the search and the rest of the PC.
const workers = 4;
/// How deep below `~/.config` it looks.
const settings_deep = 3;
const too_deep = 60;
/// A folder that changed this short before may change again without getting another date.
const settled = 3;
/// So many folders without a stamp make it worth to write a file again that is the same otherwise.
const most_unsure = 256;
const none = std.math.maxInt(u32);

const skipped: std.StaticStringMap(void) = .initComptime(.{ .{"node_modules"}, .{"__pycache__"}, .{"zig-pkg"}, .{"zig-cache"} });
const low: std.StaticStringMap(void) = .initComptime(.{
    .{"build"},   .{"dist"},     .{"out"},  .{"target"}, .{"vendor"},   .{"third_party"},
    .{"zig-out"}, .{"coverage"}, .{"deps"}, .{"tests"},  .{"fixtures"}, .{"testdata"},
});

/// One folder still to be read.
const Job = struct {
    path: [:0]const u8,
    /// Which one it was in the old file.
    old: u32 = none,
    id: u32 = 0,
    parent: u32,
    /// Where its name is in its parent's entries, counted from the parent's first.
    name: u32,
    name_len: u8,
    depth: u8,
    flags: names.Flags,

    fn before(_: void, a: Job, b: Job) bool {
        return a.name < b.name;
    }
};

/// One folder that was read.
const Piece = struct {
    /// Counted up as folders are found; the ones in one folder are next to each other.
    id: u32,
    parent: u32,
    name: u32,
    name_len: u8,
    depth: u8,
    flags: names.Flags,
    /// Its entries: in the old file, or in `names` of the same `Part`.
    from: enum { old, part },
    start: usize,
    len: usize,
    stamp: u64,
    /// The folders in it that were gone into.
    first: u32 = 0,
    count: u32 = 0,
};

/// What one thread read.
pub const Part = struct {
    names: std.ArrayList(u8) = .empty,
    pieces: std.ArrayList(Piece) = .empty,
    /// How many folders turned out to be different from the old file.
    news: usize = 0,
};

/// The old file, and which folders are in which.
const Old = struct {
    l: names.Layout,
    first: []u32,
    next: []u32,

    fn of(gpa: std.mem.Allocator, b: []const u8, root: []const u8, left_out: u64) !?Old {
        const l = names.Layout.of(b) orelse return null;
        if (l.left_out != left_out or !std.mem.eql(u8, l.b[names.header..][0..l.root_len], root) or !l.whole()) return null;
        const o: Old = .{ .l = l, .first = try gpa.alloc(u32, l.folders), .next = try gpa.alloc(u32, l.folders) };
        @memset(o.first, none);
        var i = l.folders;
        while (i > 1) {
            i -= 1;
            const up = l.folder(i).parent;
            o.next[i] = o.first[up];
            o.first[up] = @intCast(i);
        }
        return o;
    }
    fn child(o: *const Old, in: u32, name: []const u8) u32 {
        if (in == none) return none;
        var i = o.first[in];
        while (i != none) : (i = o.next[i]) if (std.mem.eql(u8, o.l.nameOf(o.l.folder(i)), name)) break;
        return i;
    }
    fn entries(o: *const Old, i: u32) []const u8 {
        const from = o.l.folder(i).start;
        return o.l.b[o.l.names_at + from .. o.l.names_at + o.l.end(i)];
    }
};

/// What the threads share.
const Walk = struct {
    gpa: std.mem.Allocator,
    far: []const []const u8,
    old: ?Old,
    /// When it began, in seconds since 1970.
    now: i64,
    lock: os.Mutex = .{},
    jobs: std.ArrayList(Job) = .empty,
    /// Goes up when there is a job, or no more will come. Threads sleep on it.
    news: u32 = 0,
    idle: u32 = 0,
    left: u32 = 1,
    ids: u32 = 1,
    parts: [workers]Part = @splat(.{}),
    failed: bool = false,

    fn give(w: *Walk, j: Job) !void {
        w.lock.lock();
        defer w.lock.unlock();
        try w.jobs.append(w.gpa, j);
        w.ring(1);
    }
    fn ring(w: *Walk, most: u32) void {
        _ = @atomicRmw(u32, &w.news, .Add, 1, .release);
        _ = linux.futex_3arg(&w.news, .{ .cmd = .WAKE, .private = true }, most);
    }
    /// Waits for a job. Null when all is read.
    fn take(w: *Walk) ?Job {
        _ = @atomicRmw(u32, &w.idle, .Add, 1, .acq_rel);
        defer _ = @atomicRmw(u32, &w.idle, .Sub, 1, .acq_rel);
        while (true) {
            const seen = @atomicLoad(u32, &w.news, .acquire);
            w.lock.lock();
            const job = w.jobs.pop();
            w.lock.unlock();
            if (job) |j| return j;
            if (@atomicLoad(u32, &w.left, .acquire) == 0) return null;
            _ = linux.futex_4arg(&w.news, .{ .cmd = .WAIT, .private = true }, seen, null);
        }
    }

    fn work(w: *Walk, part: *Part) void {
        w.run(part) catch {
            @atomicStore(bool, &w.failed, true, .release);
            @atomicStore(u32, &w.left, 0, .release);
            w.ring(workers);
        };
    }
    fn run(w: *Walk, part: *Part) !void {
        var own: std.ArrayList(Job) = .empty;
        defer own.deinit(w.gpa);
        while (own.pop() orelse w.take()) |job| {
            const before = own.items.len;
            const p = try part.pieces.addOne(w.gpa);
            p.* = .{ .id = job.id, .parent = job.parent, .name = job.name, .name_len = job.name_len, .depth = job.depth, .flags = job.flags, .from = .part, .start = 0, .len = 0, .stamp = 0 };
            if (!try w.takeOver(job, p, &own)) try w.readFolder(job, p, part, &own);
            const new = own.items.len - before;
            // Numbers for the folders in it, in their order.
            p.first = @atomicRmw(u32, &w.ids, .Add, @intCast(new), .monotonic);
            p.count = @intCast(new);
            for (own.items[before..], p.first..) |*n, id| {
                n.id = @intCast(id);
                // The ".git" may have come last.
                n.flags.in_project = p.flags.in_project;
            }
            _ = @atomicRmw(u32, &w.left, .Add, @intCast(new), .acq_rel);
            for (0..new) |_| {
                if (@atomicLoad(u32, &w.idle, .monotonic) == 0) break;
                try w.give(own.pop().?);
            }
            if (@atomicRmw(u32, &w.left, .Sub, 1, .acq_rel) == 1) w.ring(workers);
        }
    }

    /// Takes a folder's entries from the old file. False when it is new or changed since.
    fn takeOver(w: *Walk, job: Job, p: *Piece, next: *std.ArrayList(Job)) !bool {
        if (job.old == none) return false;
        const o = &w.old.?;
        const stamp = o.l.stamp(job.old);
        if (stamp == 0 or stamp != stampOf(linux.AT.FDCWD, job.path, w.now)) return false;
        const was = o.l.folder(job.old);
        p.stamp = stamp;
        p.from = .old;
        p.start = was.start;
        p.len = o.l.end(job.old) - was.start;
        if (was.flags.project) {
            p.flags.project = true;
            p.flags.in_project = true;
        }
        const first = next.items.len;
        var in_order = true;
        var i = o.first[job.old];
        while (i != none) : (i = o.next[i]) {
            const f = o.l.folder(i);
            if (next.items.len > first and f.name - was.start < next.items[next.items.len - 1].name) in_order = false;
            const name = o.l.nameOf(f);
            try next.append(w.gpa, child(job, try w.joinedPath(job.path, name), @intCast(f.name - was.start), name, i));
        }
        // In the old file they are by their flags first, and those may be others now.
        if (!in_order) std.sort.pdq(Job, next.items[first..], {}, Job.before);
        return true;
    }

    fn child(job: Job, path: [:0]const u8, at: u32, name: []const u8, old: u32) Job {
        var f = job.flags;
        f.project = false;
        if (name[0] == '.') f.settings = true;
        if (low.has(name)) f.low = true;
        return .{ .path = path, .old = old, .parent = job.id, .name = at, .name_len = @intCast(name.len), .depth = job.depth + 1, .flags = f };
    }

    /// Reads a folder: adds its entries to `part`, and the folders to go into to `next`.
    fn readFolder(w: *Walk, job: Job, p: *Piece, part: *Part, next: *std.ArrayList(Job)) !void {
        const start = part.names.items.len;
        const first = next.items.len;
        p.start = start;
        // Only the home folder itself may be a link.
        if (sys.open(job.path, .{ .ACCMODE = .RDONLY, .DIRECTORY = true, .NOFOLLOW = job.depth > 0 }, 0)) |fd| {
            defer sys.close(fd);
            // Before it is read: what changes after that gives it another date.
            p.stamp = stampOf(fd, "", w.now);
            var buf: [32 << 10]u8 align(8) = undefined;
            // A folder that stops being readable half way keeps what was read of it.
            reading: while (true) {
                const n = sys.check(linux.getdents64(fd, &buf, buf.len)) catch {
                    p.stamp = 0;
                    break;
                };
                if (n == 0) break;
                var at: usize = 0;
                while (at < n) {
                    const e: *const linux.dirent64 = @ptrCast(@alignCast(buf[at..]));
                    at += e.reclen;
                    const z: [*:0]const u8 = @ptrCast(&e.name);
                    const name = std.mem.span(z);
                    if (name[0] == '.') {
                        if (std.mem.eql(u8, name, ".git")) {
                            p.flags.project = true;
                            p.flags.in_project = true;
                        }
                        if (job.depth > 0 or name.len == 1 or std.mem.eql(u8, name, "..")) continue;
                    } else if (std.mem.eql(u8, name, "CACHEDIR.TAG") or std.mem.eql(u8, name, "pyvenv.cfg")) {
                        part.names.items.len = start;
                        next.items.len = first;
                        break :reading;
                    }
                    const folder = sys.entryKind(fd, z, e.type) == .directory;
                    const own: u32 = @intCast(part.names.items.len + 1 - start);
                    try part.names.ensureUnusedCapacity(w.gpa, name.len + 1);
                    part.names.appendAssumeCapacity(if (folder) '/' else 0);
                    part.names.appendSliceAssumeCapacity(name);
                    if (folder) if (try w.inside(job, name)) |path|
                        try next.append(w.gpa, child(job, path, own, name, if (w.old) |*o| o.child(job.old, name) else none));
                }
            }
        } else |_| {}
        p.len = part.names.items.len - start;
        if (w.old) |*o| {
            const same = job.old != none and o.l.folder(job.old).flags == p.flags and std.mem.eql(u8, o.entries(job.old), part.names.items[start..]);
            if (!same) part.news += 1;
        }
    }

    /// The path of the folder `name` in `job`'s, or null for one not to go into.
    fn inside(w: *Walk, job: Job, name: []const u8) !?[:0]const u8 {
        if (job.depth >= too_deep or (job.flags.settings and job.depth >= settings_deep)) return null;
        if (name[0] == '.' and !std.mem.eql(u8, name, ".config")) return null;
        if (skipped.has(name)) return null;
        // Go keeps the source of everything it ever fetched in ~/go/pkg.
        if (job.depth == 1 and std.mem.eql(u8, name, "pkg") and std.mem.endsWith(u8, job.path, "/go")) return null;
        const path = try w.joinedPath(job.path, name);
        for (w.far) |f| if (std.mem.eql(u8, f, path)) return null;
        return path;
    }
    fn joinedPath(w: *Walk, dir: []const u8, name: []const u8) ![:0]const u8 {
        const path = try w.gpa.allocSentinel(u8, dir.len + 1 + name.len, 0);
        @memcpy(path[0..dir.len], dir);
        path[dir.len] = '/';
        @memcpy(path[dir.len + 1 ..], name);
        return path;
    }
};

/// A number for a folder as it is now: which one it is and when something in it changed last. 0 when
/// that was just now, or it can't be told.
fn stampOf(fd: linux.fd_t, path: [*:0]const u8, now: i64) u64 {
    var s: linux.Statx = undefined;
    const flags: u32 = if (path[0] == 0) linux.AT.EMPTY_PATH else linux.AT.SYMLINK_NOFOLLOW | linux.AT.NO_AUTOMOUNT;
    _ = sys.check(linux.statx(fd, path, flags, .{ .INO = true, .CTIME = true }, &s)) catch return 0;
    if (s.ctime.sec > now - settled) return 0;
    var sum: names.Sum = .{};
    for ([_]u64{ s.ino, @as(u64, s.dev_major) << 32 | s.dev_minor, @bitCast(s.ctime.sec), s.ctime.nsec }, &sum.lanes) |x, *l| l.* ^= x;
    return @max(1, sum.done());
}

/// The kinds of file systems that are another machine's, a phone's, or some program's: reading them
/// may take minutes, or never end.
fn isFar(kind: []const u8) bool {
    if (std.mem.eql(u8, kind, "fuseblk")) return false;
    for ([_][]const u8{ "fuse", "nfs", "smb" }) |x| if (std.mem.startsWith(u8, kind, x)) return true;
    for ([_][]const u8{ "cifs", "9p", "autofs", "ceph", "afs", "davfs" }) |x| if (std.mem.eql(u8, kind, x)) return true;
    return false;
}

/// The folders below `root` where such a one is, from the text of /proc/self/mounts: on each line
/// what it is, where, and of which kind, a space in a name written as \040.
pub fn farPlaces(a: std.mem.Allocator, mounts: []const u8, root: []const u8) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var lines = std.mem.tokenizeScalar(u8, mounts, '\n');
    while (lines.next()) |line| {
        var words = std.mem.splitScalar(u8, line, ' ');
        _ = words.next();
        const where = words.next() orelse continue;
        if (!isFar(words.next() orelse continue)) continue;
        var path: std.ArrayList(u8) = .empty;
        var i: usize = 0;
        while (i < where.len) : (i += 1) {
            if (where[i] == '\\' and i + 3 < where.len) if (std.fmt.parseInt(u8, where[i + 1 ..][0..3], 8)) |c| {
                try path.append(a, c);
                i += 3;
                continue;
            } else |_| {};
            try path.append(a, where[i]);
        }
        const rest = std.mem.cutPrefix(u8, path.items, root) orelse continue;
        if (rest.len > 1 and rest[0] == '/') try out.append(a, path.items);
    }
    return out.items;
}

/// One number for all of them: with other places left out the old file is of no use.
pub fn numberOf(far: []const []const u8) u64 {
    var x: u64 = 0;
    for (far) |f| {
        var s: names.Sum = .{};
        s.add(f);
        x +%= s.done();
    }
    return x;
}

/// All folders below `root`. What it takes is given back when the program ends.
pub const Read = struct {
    root: [:0]const u8,
    left_out: u64,
    parts: []const Part,
    old: ?names.Layout,

    /// `before`: the old file, or nothing. `now`: seconds since 1970.
    pub fn all(gpa: std.mem.Allocator, root: [:0]const u8, far: []const []const u8, before: []const u8, now: i64) !Read {
        const w = try gpa.create(Walk);
        const left_out = numberOf(far);
        w.* = .{ .gpa = gpa, .far = far, .old = try .of(gpa, before, root, left_out), .now = now };
        try w.jobs.append(gpa, .{ .path = root, .old = if (w.old != null) 0 else none, .parent = 0, .name = 0, .name_len = 0, .depth = 0, .flags = .{} });
        var threads: [workers - 1]?std.Thread = undefined;
        for (&threads, w.parts[1..]) |*t, *p| t.* = std.Thread.spawn(.{ .stack_size = 1 << 20 }, Walk.work, .{ w, p }) catch null;
        w.work(&w.parts[0]);
        for (threads) |t| if (t) |x| x.join();
        return if (w.failed) error.OutOfMemory else .{ .root = root, .left_out = left_out, .parts = &w.parts, .old = if (w.old) |o| o.l else null };
    }

    /// Whether the old file says the same.
    pub fn same(r: *const Read) bool {
        const old = r.old orelse return false;
        var folders: usize = 0;
        var unsure: usize = 0;
        for (r.parts) |*p| {
            if (p.news > 0) return false;
            folders += p.pieces.items.len;
            for (p.pieces.items) |*x| unsure += @intFromBool(x.stamp != 0 and x.from == .part);
        }
        return folders == old.folders and unsure < most_unsure;
    }

    /// Writes the file to `fd`, and says how long it is.
    pub fn write(r: *const Read, gpa: std.mem.Allocator, fd: linux.fd_t) !usize {
        var folders: usize = 0;
        for (r.parts) |*p| folders += p.pieces.items.len;
        if (folders == 0 or folders > 0xffff_0000) return error.TooMany;
        const Which = struct { p: *const Piece, part: *const Part };
        const by_id = try gpa.alloc(Which, folders);
        for (r.parts) |*part| for (part.pieces.items) |*p| {
            by_id[p.id] = .{ .p = p, .part = part };
        };
        // Depth by depth, those with the same flags together, else as the folders they are in.
        const order = try gpa.alloc(Which, folders);
        const starts = try gpa.alloc(u32, folders);
        const parents = try gpa.alloc(u32, folders);
        order[0] = by_id[0];
        parents[0] = 0;
        var n: usize = 1;
        var level: usize = 0;
        while (level < n) {
            const until = n;
            var there: u8 = 0;
            for (order[level..until]) |x| for (by_id[x.p.first..][0..x.p.count]) |c| {
                there |= @as(u8, 1) << c.p.flags.place();
            };
            while (there != 0) : (there &= there - 1) for (level..until) |i| {
                const x = order[i].p;
                for (by_id[x.first..][0..x.count]) |c| if (c.p.flags.place() == @ctz(there)) {
                    order[n] = c;
                    parents[n] = @intCast(i);
                    n += 1;
                };
            };
            level = until;
        }
        var names_len: usize = 0;
        for (order, starts) |x, *s| {
            s.* = std.math.cast(u32, names_len) orelse return error.TooMany;
            names_len += x.p.len;
        }
        if (names_len > 0xffff_0000) return error.TooMany;

        var out: Out = .{ .fd = fd, .buf = try gpa.alignedAlloc(u8, .@"64", 256 << 10) };
        try out.add(names.magic);
        for ([_]u64{ folders, names_len, r.root.len, r.left_out, 0, 0, 0 }) |v| try out.int(u64, v);
        try out.add(r.root);
        try out.zeros(names.padded(r.root.len) - r.root.len);
        for (order, starts, parents, 0..) |x, start, parent, i| {
            try out.int(u32, start);
            try out.int(u32, parent);
            try out.int(u32, if (i == 0) 0 else starts[parent] + x.p.name);
            try out.add(&.{ x.p.name_len, x.p.depth, @bitCast(x.p.flags), 0 });
        }
        for (order) |x| try out.add(if (x.p.from == .old) r.old.?.b[r.old.?.names_at..][x.p.start..][0..x.p.len] else x.part.names.items[x.p.start..][0..x.p.len]);
        try out.zeros(names.pad);
        for (order) |x| try out.int(u64, x.p.stamp);
        // A power cut may leave it cut short or empty; the sum shows that.
        out.sum.add(out.buf[0..out.len]);
        const sum = out.sum.done();
        try sys.writeAll(fd, out.buf[0..out.len]);
        try sys.writeAll(fd, std.mem.asBytes(&std.mem.nativeToLittle(u64, sum)));
        return out.sum.len + 8;
    }
};

/// Writes in large pieces.
const Out = struct {
    fd: linux.fd_t,
    buf: []align(64) u8,
    len: usize = 0,
    sum: names.Sum = .{},

    fn add(o: *Out, given: []const u8) !void {
        var b = given;
        while (b.len > o.buf.len - o.len) {
            const n = o.buf.len - o.len;
            @memcpy(o.buf[o.len..], b[0..n]);
            b = b[n..];
            o.sum.add(o.buf);
            try sys.writeAll(o.fd, o.buf);
            o.len = 0;
        }
        @memcpy(o.buf[o.len..][0..b.len], b);
        o.len += b.len;
    }
    inline fn int(o: *Out, comptime T: type, v: T) !void {
        try o.add(std.mem.asBytes(&std.mem.nativeToLittle(T, v)));
    }
    fn zeros(o: *Out, n: usize) !void {
        const z: [names.pad]u8 = @splat(0);
        try o.add(z[0..n]);
    }
};

/// Removes what others that were stopped while they wrote have left: `file`, a dot, and the number of
/// a process that is gone.
fn clear(gpa: std.mem.Allocator, file: []const u8) !void {
    const cut = std.mem.findScalarLast(u8, file, '/') orelse return;
    const fd = try sys.open(try gpa.dupeSentinel(u8, file[0..cut], 0), .{ .ACCMODE = .RDONLY, .DIRECTORY = true }, 0);
    defer sys.close(fd);
    var buf: [4 << 10]u8 align(8) = undefined;
    while (true) {
        const n = try sys.check(linux.getdents64(fd, &buf, buf.len));
        if (n == 0) return;
        var at: usize = 0;
        while (at < n) {
            const e: *const linux.dirent64 = @ptrCast(@alignCast(buf[at..]));
            at += e.reclen;
            const name = std.mem.span(@as([*:0]const u8, @ptrCast(&e.name)));
            const rest = std.mem.cutPrefix(u8, name, file[cut + 1 ..]) orelse continue;
            if (rest.len < 2 or rest[0] != '.') continue;
            const pid = std.fmt.parseInt(u31, rest[1..], 10) catch continue;
            if (sys.versionAt(try gpa.printSentinel("/proc/{d}", .{pid}, 0)) == .absent) try sys.removeIfThere(try gpa.printSentinel("{s}.{d}", .{ file, pid }, 0));
        }
    }
}

/// Brings `file` up to date. False when nothing had changed.
pub fn refresh(gpa: std.mem.Allocator, root: [:0]const u8, far: []const []const u8, file: [:0]const u8) !bool {
    // When home can't be read, the old file is better than an empty one.
    sys.close(try sys.open(root, .{ .ACCMODE = .RDONLY, .DIRECTORY = true }, 0));
    const before = names.mapped(file);
    const r: Read = try .all(gpa, root, far, before, @intCast(sys.wallNs() / std.time.ns_per_s));
    if (r.same()) return false;
    clear(gpa, file) catch {};
    const temp = try gpa.printSentinel("{s}.{d}", .{ file, linux.getpid() }, 0);
    try sys.removeIfThere(temp);
    const fd = try sys.open(temp, .{ .ACCMODE = .WRONLY, .CREAT = true, .EXCL = true }, 0o600);
    defer sys.close(fd);
    errdefer sys.removeIfThere(temp) catch {};
    _ = try r.write(gpa, fd);
    try sys.rename(temp, file);
    return true;
}
