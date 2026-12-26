//! The trash every other program here uses too (freedesktop.org Trash spec 1.0): one in the home
//! folder, and one at the top of every other disk, so that throwing away never copies.

const std = @import("std");
const fs = @import("fs.zig");

const linux = std.os.linux;
const fd_t = linux.fd_t;
const Error = fs.Error;
const cwd = linux.AT.FDCWD;

/// One thing in a trash: which trash, and its name in there.
pub const Ref = struct {
    trash: [:0]u8,
    name: [:0]u8,

    pub fn free(r: Ref, gpa: std.mem.Allocator) void {
        gpa.free(r.trash);
        gpa.free(r.name);
    }
    pub fn dupe(r: Ref, gpa: std.mem.Allocator) error{OutOfMemory}!Ref {
        const t = try gpa.dupeSentinel(u8, r.trash, 0);
        errdefer gpa.free(t);
        return .{ .trash = t, .name = try gpa.dupeSentinel(u8, r.name, 0) };
    }
};

const Open = struct {
    files: fd_t,
    info: fd_t,

    fn close(o: Open) void {
        fs.close(o.files);
        fs.close(o.info);
    }

    fn at(path: [*:0]const u8, make: bool) Error!Open {
        if (make) _ = linux.mkdirat(cwd, path, 0o700);
        const dir = try fs.openDir(cwd, path, true);
        defer fs.close(dir);
        if (make) {
            _ = linux.mkdirat(dir, "files", 0o700);
            _ = linux.mkdirat(dir, "info", 0o700);
        }
        const files = try fs.openDir(dir, "files", true);
        errdefer fs.close(files);
        return .{ .files = files, .info = try fs.openDir(dir, "info", true) };
    }
};

extern "c" fn localtime_r(t: *const i64, out: *Tm) callconv(.c) ?*Tm;
pub const Tm = extern struct { sec: c_int, min: c_int, hour: c_int, mday: c_int, mon: c_int, year: c_int, wday: c_int, yday: c_int, isdst: c_int, gmtoff: c_long, zone: ?[*:0]const u8 };

pub fn localTime(sec: i64) Tm {
    var tm: Tm = std.mem.zeroes(Tm);
    _ = localtime_r(&sec, &tm);
    return tm;
}

fn makeParents(path: []const u8) void {
    var buf: [linux.PATH_MAX]u8 = undefined;
    if (path.len >= buf.len) return;
    var i: usize = 1;
    while (i <= path.len) : (i += 1) if (i == path.len or path[i] == '/') {
        @memcpy(buf[0..i], path[0..i]);
        buf[i] = 0;
        _ = linux.mkdirat(cwd, buf[0..i :0], 0o700);
    };
}

pub const Trash = struct {
    gpa: std.mem.Allocator,
    /// ~/.local/share/Trash
    home: [:0]const u8,
    /// Knows only the trash at home, none of other disks: a test must not see what lies on this computer.
    alone: bool = false,

    /// Puts the thing at `path` (from the root) into the trash of its disk.
    pub fn put(t: *const Trash, path: []const u8) Error!Ref {
        const parent = fs.parentPath(path) orelse return error.Denied;
        const name = try t.gpa.dupeSentinel(u8, fs.baseName(path), 0);
        defer t.gpa.free(name);
        const parent_z = try t.gpa.dupeSentinel(u8, parent, 0);
        defer t.gpa.free(parent_z);
        const dir = try fs.openDir(cwd, parent_z, true);
        defer fs.close(dir);
        const i = try fs.info(dir, name);

        if (fs.parentPath(t.home)) |p| makeParents(p);
        if (t.putIn(t.home, null, dir, name, path, i.isDir())) |ref| return ref else |err| if (err != error.OtherDisk) return err;

        const top = try t.topOf(dir, parent_z);
        defer t.gpa.free(top);
        const uid = linux.getuid();
        // One the administrator made for everybody: only when it is the kind the spec trusts.
        var buf: [32]u8 = undefined;
        const shared = try fs.joinPath(t.gpa, top, ".Trash");
        defer t.gpa.free(shared);
        if (fs.info(cwd, shared)) |s| {
            if (s.isDir() and s.mode & 0o1000 != 0) {
                const mine = try fs.joinPath(t.gpa, shared, std.fmt.bufPrint(&buf, "{d}", .{uid}) catch unreachable);
                defer t.gpa.free(mine);
                if (t.putIn(mine, top, dir, name, path, i.isDir())) |ref| return ref else |_| {}
            }
        } else |_| {}
        const own = try fs.joinPath(t.gpa, top, std.fmt.bufPrint(&buf, ".Trash-{d}", .{uid}) catch unreachable);
        defer t.gpa.free(own);
        // Not through a link somebody else may have put there.
        if (fs.info(cwd, own)) |s| {
            if (!s.isDir()) return error.OtherDisk;
        } else |_| {}
        return t.putIn(own, top, dir, name, path, i.isDir());
    }

    /// The folder the disk that holds `path` is mounted at.
    fn topOf(t: *const Trash, dir: fd_t, path: []const u8) Error![:0]u8 {
        // Through links first: what counts is where the folder really is.
        var proc: [32]u8 = undefined;
        var real: [linux.PATH_MAX]u8 = undefined;
        const link = std.fmt.bufPrintSentinel(&proc, "/proc/self/fd/{d}", .{dir}, 0) catch unreachable;
        const n = fs.ok(linux.readlinkat(cwd, link, &real, real.len)) catch 0;
        var at: []const u8 = if (n > 0) real[0..n] else path;
        const mnt = (try fs.infoAt(dir, "", linux.AT.EMPTY_PATH)).mnt;
        while (fs.parentPath(at)) |up| {
            const z = try t.gpa.dupeSentinel(u8, up, 0);
            defer t.gpa.free(z);
            const i = fs.infoAt(cwd, z, 0) catch break;
            if (i.mnt != mnt) break;
            at = up;
        }
        return try t.gpa.dupeSentinel(u8, at, 0);
    }

    fn putIn(t: *const Trash, trash: [:0]const u8, top: ?[]const u8, dir: fd_t, name: [:0]const u8, path: []const u8, folder: bool) Error!Ref {
        const o = try Open.at(trash, true);
        defer o.close();
        // Paths on other disks are kept relative to the disk, which may be mounted elsewhere next time.
        var kept = path;
        if (top) |x| if (std.mem.startsWith(u8, path, x)) {
            kept = std.mem.trimStart(u8, path[x.len..], "/");
        };
        var note: std.Io.Writer.Allocating = .init(t.gpa);
        defer note.deinit();
        const w = &note.writer;
        write: {
            w.writeAll("[Trash Info]\nPath=") catch break :write;
            escape(w, kept) catch break :write;
            const tm = localTime(@intCast(@import("zui").os.sys.wallNs() / std.time.ns_per_s));
            w.print("\nDeletionDate={d:0>4}-{d:0>2}-{d:0>2}T{d:0>2}:{d:0>2}:{d:0>2}\n", .{
                @as(u32, @intCast(tm.year + 1900)), @as(u32, @intCast(tm.mon + 1)), @as(u32, @intCast(tm.mday)),
                @as(u32, @intCast(tm.hour)),        @as(u32, @intCast(tm.min)),     @as(u32, @intCast(tm.sec)),
            }) catch break :write;
        }

        var buf: [256]u8 = undefined;
        // Room for ".trashinfo" after it.
        var want: []const u8 = name;
        if (want.len > 230) {
            var n: usize = 230;
            while (n > 0 and want[n] & 0xc0 == 0x80) n -= 1;
            want = want[0..n];
        }
        @memcpy(buf[0..want.len], want);
        buf[want.len] = 0;
        var got: [:0]const u8 = buf[0..want.len :0];
        var tries: usize = 0;
        while (tries < 100_000) : (tries += 1) {
            var info_buf: [300]u8 = undefined;
            const info = std.fmt.bufPrintSentinel(&info_buf, "{s}.trashinfo", .{got}, 0) catch return error.BadName;
            // The note comes first: it is what claims the name.
            if (fs.ok(linux.openat(o.info, info, .{ .ACCMODE = .WRONLY, .CREAT = true, .EXCL = true, .CLOEXEC = true }, 0o600))) |rc| {
                const fd: fd_t = @intCast(rc);
                const n = fs.ok(linux.write(fd, note.written().ptr, note.written().len));
                fs.close(fd);
                // Without the note nobody would know where it came from.
                if ((n catch 0) != note.written().len) {
                    _ = linux.unlinkat(o.info, info, 0);
                    _ = try n;
                    return error.NoRoom;
                }
                if (fs.rename(dir, name, o.files, got)) {
                    const z = try t.gpa.dupeSentinel(u8, trash, 0);
                    errdefer t.gpa.free(z);
                    return .{ .trash = z, .name = try t.gpa.dupeSentinel(u8, got, 0) };
                } else |err| {
                    _ = linux.unlinkat(o.info, info, 0);
                    if (err != error.Exists) return err;
                }
            } else |err| if (err != error.Exists) return err;
            var last: [256]u8 = undefined;
            @memcpy(last[0..got.len], got);
            got = fs.nextName(&buf, last[0..got.len], folder);
        }
        return error.Exists;
    }

    /// Takes a thing out again, to `path`, or beside it when that name is taken. Returns where to.
    pub fn restore(t: *const Trash, w: *fs.Work, ref: Ref, path: []const u8) Error![:0]u8 {
        const o = try Open.at(ref.trash, false);
        defer o.close();
        const parent = fs.parentPath(path) orelse return error.BadName;
        makeParents(parent);
        const parent_z = try t.gpa.dupeSentinel(u8, parent, 0);
        defer t.gpa.free(parent_z);
        const dir = try fs.openDir(cwd, parent_z, true);
        defer fs.close(dir);
        var buf: [256]u8 = undefined;
        const got = try fs.move(w, o.files, ref.name, dir, fs.baseName(path), true, &buf);
        dropNote(o, ref.name);
        return fs.joinPath(t.gpa, parent, got);
    }

    /// Deletes a thing in the trash for good.
    pub fn erase(t: *const Trash, w: *fs.Work, ref: Ref) Error!void {
        _ = t;
        const o = try Open.at(ref.trash, false);
        defer o.close();
        fs.erase(w, o.files, ref.name) catch |err| if (err != error.NotFound) return err;
        dropNote(o, ref.name);
    }

    fn dropNote(o: Open, name: []const u8) void {
        var buf: [300]u8 = undefined;
        const info = std.fmt.bufPrintSentinel(&buf, "{s}.trashinfo", .{name}, 0) catch return;
        _ = linux.unlinkat(o.info, info, 0);
    }

    pub const Item = struct {
        ref: Ref,
        /// Where it was.
        path: [:0]u8,
        /// When it was thrown away, in seconds of local time since 1970 (0: not known).
        when: i64,
        info: fs.Info,

        pub fn free(i: Item, gpa: std.mem.Allocator) void {
            i.ref.free(gpa);
            gpa.free(i.path);
        }
    };

    /// Everything in every trash of this user.
    pub fn list(t: *const Trash) error{OutOfMemory}![]Item {
        var out: std.ArrayList(Item) = .empty;
        errdefer {
            for (out.items) |i| i.free(t.gpa);
            out.deinit(t.gpa);
        }
        try t.listOne(t.home, null, &out);
        if (t.alone) return out.toOwnedSlice(t.gpa);
        const tops = try mounts(t.gpa);
        defer {
            for (tops) |m| t.gpa.free(m);
            t.gpa.free(tops);
        }
        var buf: [32]u8 = undefined;
        for (tops) |top| {
            for ([_][]const u8{ ".Trash/{d}", ".Trash-{d}" }, 0..) |_, k| {
                const name = if (k == 0)
                    std.fmt.bufPrint(&buf, ".Trash/{d}", .{linux.getuid()}) catch unreachable
                else
                    std.fmt.bufPrint(&buf, ".Trash-{d}", .{linux.getuid()}) catch unreachable;
                const path = try fs.joinPath(t.gpa, top, name);
                defer t.gpa.free(path);
                if (!std.mem.eql(u8, path, t.home)) try t.listOne(path, top, &out);
            }
        }
        return out.toOwnedSlice(t.gpa);
    }

    fn listOne(t: *const Trash, trash: [:0]const u8, top: ?[]const u8, out: *std.ArrayList(Item)) error{OutOfMemory}!void {
        const o = Open.at(trash, false) catch return;
        defer o.close();
        var names: fs.Names = .{ .fd = o.files };
        while (names.next() catch null) |e| {
            const i = fs.info(o.files, e.name) catch continue;
            var path: ?[:0]u8 = null;
            var when: i64 = 0;
            var buf: [300]u8 = undefined;
            if (std.fmt.bufPrintSentinel(&buf, "{s}.trashinfo", .{e.name}, 0)) |info| {
                if (readNote(t.gpa, o.info, info)) |note| {
                    defer t.gpa.free(note);
                    var lines = std.mem.tokenizeAny(u8, note, "\r\n");
                    while (lines.next()) |line| {
                        if (std.mem.cutPrefix(u8, line, "Path=")) |p| if (path == null) {
                            const plain = try unescape(t.gpa, p);
                            defer t.gpa.free(plain);
                            if (plain.len == 0 or std.mem.findScalar(u8, plain, 0) != null) continue;
                            path = if (plain[0] == '/') try t.gpa.dupeSentinel(u8, plain, 0) else try fs.joinPath(t.gpa, top orelse "/", plain);
                        };
                        if (std.mem.cutPrefix(u8, line, "DeletionDate=")) |d| when = parseDate(d) orelse 0;
                    }
                }
            } else |_| {}
            errdefer if (path) |p| t.gpa.free(p);
            // A note that got lost: home is as good a place as any.
            if (path == null) path = try fs.joinPath(t.gpa, if (top) |x| x else fs.parentPath(fs.parentPath(fs.parentPath(t.home) orelse "/") orelse "/") orelse "/", e.name);
            const z = try t.gpa.dupeSentinel(u8, trash, 0);
            errdefer t.gpa.free(z);
            const name = try t.gpa.dupeSentinel(u8, e.name, 0);
            errdefer t.gpa.free(name);
            try out.append(t.gpa, .{ .ref = .{ .trash = z, .name = name }, .path = path.?, .when = when, .info = i });
        }
    }
};

fn readNote(gpa: std.mem.Allocator, dir: fd_t, name: [*:0]const u8) ?[]u8 {
    const fd: fd_t = @intCast(fs.ok(linux.openat(dir, name, .{ .CLOEXEC = true, .NOFOLLOW = true, .NONBLOCK = true }, 0)) catch return null);
    defer fs.close(fd);
    const buf = gpa.alloc(u8, 16384) catch return null;
    defer gpa.free(buf);
    const n = fs.ok(linux.read(fd, buf.ptr, buf.len)) catch return null;
    return gpa.dupe(u8, buf[0..n]) catch null;
}

/// Seconds since 1970 of "2026-12-13T08:30:00", taken as if it were UTC.
pub fn parseDate(s: []const u8) ?i64 {
    if (s.len < 19 or s[4] != '-' or s[7] != '-' or s[10] != 'T' or s[13] != ':' or s[16] != ':') return null;
    const n = struct {
        fn n(x: []const u8) ?i64 {
            return std.fmt.parseInt(i64, x, 10) catch null;
        }
    }.n;
    const y = n(s[0..4]) orelse return null;
    const m = n(s[5..7]) orelse return null;
    const d = n(s[8..10]) orelse return null;
    if (m < 1 or m > 12 or d < 1 or d > 31) return null;
    return dayNumber(y, m, d) * 86400 + (n(s[11..13]) orelse return null) * 3600 + (n(s[14..16]) orelse return null) * 60 + (n(s[17..19]) orelse return null);
}

/// Days since 1970 (Howard Hinnant's days_from_civil).
pub fn dayNumber(year: i64, m: i64, d: i64) i64 {
    const y = if (m <= 2) year - 1 else year;
    const era = @divFloor(y, 400);
    const yoe = y - era * 400;
    const doy = @divFloor(153 * (if (m > 2) m - 3 else m + 9) + 2, 5) + d - 1;
    return era * 146097 + yoe * 365 + @divFloor(yoe, 4) - @divFloor(yoe, 100) + doy - 719468;
}

/// A path as in an address: letters, digits and a few signs stay, the rest becomes %20.
pub fn escape(w: *std.Io.Writer, path: []const u8) std.Io.Writer.Error!void {
    for (path) |c| {
        if (std.ascii.isAlphanumeric(c) or std.mem.findScalar(u8, "/-_.!~*'()", c) != null) try w.writeByte(c) else try w.print("%{X:0>2}", .{c});
    }
}

pub fn unescape(gpa: std.mem.Allocator, s: []const u8) error{OutOfMemory}![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    var i: usize = 0;
    while (i < s.len) : (i += 1) {
        if (s[i] == '%' and i + 2 < s.len) if (std.fmt.parseInt(u8, s[i + 1 ..][0..2], 16)) |c| {
            try out.append(gpa, c);
            i += 2;
            continue;
        } else |_| {};
        try out.append(gpa, s[i]);
    }
    return out.toOwnedSlice(gpa);
}

/// Where real disks are mounted (not /proc and the like).
pub fn mounts(gpa: std.mem.Allocator) error{OutOfMemory}![][:0]u8 {
    var out: std.ArrayList([:0]u8) = .empty;
    errdefer {
        for (out.items) |m| gpa.free(m);
        out.deinit(gpa);
    }
    const text = readWhole(gpa, "/proc/self/mountinfo") orelse return out.toOwnedSlice(gpa);
    defer gpa.free(text);
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    while (lines.next()) |line| {
        // id parent major:minor root mountpoint options … - type source options
        const halves = std.mem.cut(u8, line, " - ") orelse continue;
        var front = std.mem.tokenizeScalar(u8, halves[0], ' ');
        for (0..4) |_| _ = front.next();
        const where = front.next() orelse continue;
        const kind = std.mem.sliceTo(halves[1], ' ');
        const not_disks = [_][]const u8{ "proc", "sysfs", "cgroup", "cgroup2", "devtmpfs", "devpts", "securityfs", "debugfs", "tracefs", "configfs", "pstore", "bpf", "mqueue", "hugetlbfs", "autofs", "binfmt_misc", "efivarfs", "fusectl", "ramfs", "squashfs", "nsfs", "selinuxfs", "rpc_pipefs", "fuse.portal", "fuse.gvfsd-fuse", "overlay", "erofs", "composefs" };
        const skip = for (not_disks) |n| {
            if (std.mem.eql(u8, kind, n)) break true;
        } else false;
        if (skip) continue;
        const path = try octal(gpa, where);
        errdefer gpa.free(path);
        const twice = for (out.items) |m| {
            if (std.mem.eql(u8, m, path)) break true;
        } else false;
        if (twice) gpa.free(path) else try out.append(gpa, path);
    }
    return out.toOwnedSlice(gpa);
}

/// The kernel writes a space in a path as \040.
pub fn octal(gpa: std.mem.Allocator, s: []const u8) error{OutOfMemory}![:0]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    var i: usize = 0;
    while (i < s.len) : (i += 1) {
        if (s[i] == '\\' and i + 3 < s.len) if (std.fmt.parseInt(u8, s[i + 1 ..][0..3], 8)) |c| {
            try out.append(gpa, c);
            i += 3;
            continue;
        } else |_| {};
        try out.append(gpa, s[i]);
    }
    return out.toOwnedSliceSentinel(gpa, 0);
}

/// A whole (small) file, or null.
pub fn readWhole(gpa: std.mem.Allocator, path: [*:0]const u8) ?[]u8 {
    const fd: fd_t = @intCast(fs.ok(linux.openat(cwd, path, .{ .CLOEXEC = true }, 0)) catch return null);
    defer fs.close(fd);
    var out: std.ArrayList(u8) = .empty;
    while (out.items.len < 16 << 20) {
        out.ensureUnusedCapacity(gpa, 16384) catch break;
        const room = out.unusedCapacitySlice();
        const n = fs.ok(linux.read(fd, room.ptr, room.len)) catch break;
        if (n == 0) return out.toOwnedSlice(gpa) catch break;
        out.items.len += n;
    }
    out.deinit(gpa);
    return null;
}
