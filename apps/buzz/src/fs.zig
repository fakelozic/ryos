//! Copying, moving and deleting, so that no file is ever lost or half there:
//!   - a copy is made under a hidden temporary name beside its place and only then gets its real
//!     one, so something stopped halfway never looks finished;
//!   - nothing is ever written over: a taken name gives `error.Exists`, or a free name is found;
//!   - a move to another disk deletes a file only after its copy is on that disk, whole, and the
//!     same size and age as the original is now.

const std = @import("std");
const zui = @import("zui");

const linux = std.os.linux;
const fd_t = linux.fd_t;

pub const Error = error{
    NotFound,
    Denied,
    Exists,
    NoRoom,
    ReadOnly,
    OtherDisk,
    Busy,
    NotEmpty,
    BadName,
    IntoItself,
    TooManyOpen,
    TooBig,
    Changed,
    Special,
    Stopped,
    OutOfMemory,
    Failed,
};

/// The end of "Couldn't copy x: …".
pub fn say(err: anyerror) []const u8 {
    return switch (err) {
        error.NotFound => "the path no longer exists",
        error.Denied => "you don't have permission",
        error.Exists => "that name is already in use",
        error.NoRoom => "there isn’t enough free space",
        error.ReadOnly => "the disk is read-only",
        error.OtherDisk => "it's on another disk",
        error.Busy => "the item is in use",
        error.NotEmpty => "it isn't empty",
        error.BadName => "the name is too long or invalid",
        error.IntoItself => "a folder can't go inside itself",
        error.TooBig => "the file exceeds the size limit",
        error.Changed => "the item changed during the operation",
        error.Special => "this file type isn’t supported",
        error.OutOfMemory => "not enough memory",
        error.TooManyOpen => "too many files are open",
        else => "the file operation failed",
    };
}

fn errorOf(e: linux.E) Error {
    return switch (e) {
        .NOENT, .NOTDIR => error.NotFound,
        .ACCES, .PERM => error.Denied,
        .EXIST => error.Exists,
        .NOSPC, .DQUOT => error.NoRoom,
        .ROFS => error.ReadOnly,
        .XDEV => error.OtherDisk,
        .BUSY, .TXTBSY => error.Busy,
        .NOTEMPTY => error.NotEmpty,
        .NAMETOOLONG, .ILSEQ => error.BadName,
        .MFILE, .NFILE => error.TooManyOpen,
        .FBIG => error.TooBig,
        .NOMEM => error.OutOfMemory,
        else => error.Failed,
    };
}

pub fn ok(rc: usize) Error!usize {
    const e = linux.errno(rc);
    return if (e == .SUCCESS) rc else errorOf(e);
}

pub fn close(fd: fd_t) void {
    _ = linux.close(fd);
}

pub const Z = [:0]const u8;

/// What's needed of a file's details. Links aren't followed.
pub const Info = struct {
    mode: u16,
    size: u64,
    mtime: linux.statx_timestamp,
    atime: linux.statx_timestamp,
    dev: u64,
    ino: u64,
    mnt: u64,
    uid: u32,

    pub fn is(i: Info, kind: u32) bool {
        return i.mode & linux.S.IFMT == kind;
    }
    pub fn isDir(i: Info) bool {
        return i.is(linux.S.IFDIR);
    }
    fn same(a: Info, b: Info) bool {
        return a.dev == b.dev and a.ino == b.ino;
    }
};

const everything: linux.STATX = .{ .TYPE = true, .MODE = true, .SIZE = true, .MTIME = true, .ATIME = true, .INO = true, .UID = true, .MNT_ID = true };

pub fn infoAt(dir: fd_t, name: [*:0]const u8, flags: u32) Error!Info {
    var s: linux.Statx = undefined;
    _ = try ok(linux.statx(dir, name, flags, everything, &s));
    return .{
        .mode = s.mode,
        .size = s.size,
        .mtime = s.mtime,
        .atime = s.atime,
        .dev = @as(u64, s.dev_major) << 32 | s.dev_minor,
        .ino = s.ino,
        .mnt = s.mnt_id,
        .uid = s.uid,
    };
}

pub fn info(dir: fd_t, name: [*:0]const u8) Error!Info {
    return infoAt(dir, name, linux.AT.SYMLINK_NOFOLLOW);
}

fn infoOf(fd: fd_t) Error!Info {
    return infoAt(fd, "", linux.AT.EMPTY_PATH);
}

pub fn exists(dir: fd_t, name: [*:0]const u8) bool {
    _ = info(dir, name) catch |err| return err != error.NotFound;
    return true;
}

/// Opens a folder, for reading it and working in it.
pub fn openDir(dir: fd_t, name: [*:0]const u8, follow: bool) Error!fd_t {
    return @intCast(try ok(linux.openat(dir, name, .{ .DIRECTORY = true, .CLOEXEC = true, .NOFOLLOW = !follow }, 0)));
}

/// The names in a folder, `.` and `..` left out.
pub const Names = struct {
    fd: fd_t,
    at: usize = 0,
    end: usize = 0,
    buf: [8192]u8 align(8) = undefined,

    pub const Entry = struct { name: Z, type: u8 };

    pub fn next(n: *Names) Error!?Entry {
        while (true) {
            if (n.at >= n.end) {
                n.end = try ok(linux.getdents64(n.fd, &n.buf, n.buf.len));
                n.at = 0;
                if (n.end == 0) return null;
            }
            const d: *align(1) linux.dirent64 = @ptrCast(&n.buf[n.at]);
            const name: [*:0]const u8 = @ptrCast(&n.buf[n.at + @offsetOf(linux.dirent64, "name")]);
            n.at += d.reclen;
            const s = std.mem.span(name);
            if (std.mem.eql(u8, s, ".") or std.mem.eql(u8, s, "..")) continue;
            return .{ .name = s, .type = d.type };
        }
    }
};

/// How far a job is, for another thread to watch, and the way to stop it.
pub const Progress = struct {
    stop: std.atomic.Value(bool) = .init(false),
    done: std.atomic.Value(u64) = .init(0),
    total: std.atomic.Value(u64) = .init(0),

    fn check(p: *const Progress) Error!void {
        if (p.stop.load(.monotonic)) return error.Stopped;
    }
    fn add(p: *Progress, n: u64) void {
        _ = p.done.fetchAdd(n, .monotonic);
    }
};

/// What went wrong: how many things, and the first of them.
pub const Trouble = struct {
    count: usize = 0,
    err: Error = error.Failed,
    name_buf: [256]u8 = undefined,
    name_len: usize = 0,

    pub fn add(t: *Trouble, path: []const u8, err: Error) void {
        if (t.count == 0) {
            const n = baseName(path);
            t.err = err;
            t.name_len = @min(n.len, t.name_buf.len);
            @memcpy(t.name_buf[0..t.name_len], n[0..t.name_len]);
        }
        t.count += 1;
    }
    pub fn name(t: *const Trouble) []const u8 {
        return t.name_buf[0..t.name_len];
    }
};

pub const Work = struct {
    progress: *Progress,
    trouble: *Trouble,
    buffer: []u8,

    /// Stopping and a full disk end the whole job; anything else only that file.
    fn ends(err: Error) bool {
        return switch (err) {
            error.Stopped, error.NoRoom, error.OutOfMemory, error.ReadOnly => true,
            else => false,
        };
    }
};

// ── Paths and names ──

pub fn baseName(path: []const u8) []const u8 {
    const p = if (path.len > 1) std.mem.trimEnd(u8, path, "/") else path;
    const i = std.mem.findScalarLast(u8, p, '/') orelse return p;
    return if (p.len == 1) p else p[i + 1 ..];
}

pub fn parentPath(path: []const u8) ?[]const u8 {
    const p = std.mem.trimEnd(u8, path, "/");
    if (p.len == 0) return null;
    const i = std.mem.findScalarLast(u8, p, '/') orelse return null;
    return if (i == 0) "/" else p[0..i];
}

/// Whether `path` is the folder `in`, or somewhere in it.
pub fn isIn(path: []const u8, in: []const u8) bool {
    const rest = std.mem.cutPrefix(u8, path, std.mem.trimEnd(u8, in, "/")) orelse return false;
    return rest.len == 0 or rest[0] == '/';
}

pub fn joinPath(gpa: std.mem.Allocator, dir: []const u8, name: []const u8) error{OutOfMemory}![:0]u8 {
    return std.mem.concatWithSentinel(gpa, u8, &.{ dir, if (std.mem.endsWith(u8, dir, "/")) "" else "/", name }, 0);
}

/// Whether a file can have this name.
pub fn goodName(name: []const u8) bool {
    return name.len > 0 and name.len <= 255 and std.mem.findAny(u8, name, "/\x00") == null and
        !std.mem.eql(u8, name, ".") and !std.mem.eql(u8, name, "..");
}

/// Where the ending starts: "notes|.txt", "lull-1.2|.tar.gz", ".bashrc|".
pub fn stemEnd(name: []const u8) usize {
    const dot = std.mem.findScalarLast(u8, name, '.') orelse return name.len;
    if (dot == 0 or dot + 1 == name.len or name.len - dot > 12) return name.len;
    if (std.mem.findScalar(u8, name[dot..], ' ') != null) return name.len;
    if (std.mem.endsWith(u8, name[0..dot], ".tar") and dot > 4) return dot - 4;
    return dot;
}

/// The next name to try when `name` is taken: "photo.jpg", "photo (2).jpg", "photo (3).jpg".
/// In brackets, so that a copy of "Chapter 1" never calls itself "Chapter 2".
pub fn nextName(buf: *[256]u8, name: []const u8, folder: bool) Z {
    const end = if (folder) name.len else stemEnd(name);
    var stem = name[0..end];
    const ending = name[end..];
    var n: u32 = 2;
    if (std.mem.endsWith(u8, stem, ")")) if (std.mem.findLast(u8, stem, " (")) |i| {
        const digits = stem[i + 2 .. stem.len - 1];
        const all = for (digits) |c| {
            if (!std.ascii.isDigit(c)) break false;
        } else digits.len > 0 and digits.len < 7 and digits[0] != '0';
        if (i > 0 and all) {
            n = (std.fmt.parseInt(u32, digits, 10) catch 1) + 1;
            stem = stem[0..i];
        }
    };
    var num_buf: [16]u8 = undefined;
    const num = std.fmt.bufPrint(&num_buf, " ({d})", .{n}) catch unreachable;
    var room = 255 - num.len - ending.len;
    if (stem.len > room) {
        // Not through the middle of a letter.
        while (room > 0 and stem[room] & 0xc0 == 0x80) room -= 1;
        stem = stem[0..room];
    }
    return std.fmt.bufPrintSentinel(buf, "{s}{s}{s}", .{ stem, num, ending }, 0) catch unreachable;
}

fn tempName(buf: *[32]u8) Z {
    var r: [8]u8 = undefined;
    _ = linux.getrandom(&r, r.len, 0);
    return std.fmt.bufPrintSentinel(buf, ".buzz-{x}.part", .{std.mem.readInt(u64, &r, .little)}, 0) catch unreachable;
}

/// Renames, never over something that is there.
pub fn rename(from: fd_t, old: [*:0]const u8, to: fd_t, new: [*:0]const u8) Error!void {
    const rc = linux.renameat2(from, old, to, new, .{ .NOREPLACE = true });
    switch (linux.errno(rc)) {
        .SUCCESS => return,
        .EXIST => {
            // "readme" to "README" on a disk that takes them for the same name.
            const a = try info(from, old);
            const b = try info(to, new);
            if (a.same(b) and !std.mem.eql(u8, std.mem.span(old), std.mem.span(new)) and std.ascii.eqlIgnoreCase(std.mem.span(old), std.mem.span(new)) and (try infoOf(from)).same(try infoOf(to)) and !a.isDir() and (try links(from, old)) == 1) {
                _ = try ok(linux.renameat(from, old, to, new));
                return;
            }
            return error.Exists;
        },
        // Some network and FUSE disks don't know the safe way: look first, then rename.
        .INVAL, .NOSYS, .OPNOTSUPP => {
            if (exists(to, new)) return error.Exists;
            const e = linux.errno(linux.renameat(from, old, to, new));
            if (e == .INVAL) return error.IntoItself;
            if (e != .SUCCESS) return errorOf(e);
        },
        else => |e| return errorOf(e),
    }
}

fn links(dir: fd_t, name: [*:0]const u8) Error!u32 {
    var s: linux.Statx = undefined;
    _ = try ok(linux.statx(dir, name, linux.AT.SYMLINK_NOFOLLOW, .{ .NLINK = true }, &s));
    return s.nlink;
}

/// Gives `old` the name `name` in `to`, or the next free one after it. Returns the name it got.
pub fn settle(from: fd_t, old: [*:0]const u8, to: fd_t, name: []const u8, folder: bool, both: bool, out: *[256]u8) Error!Z {
    if (!goodName(name)) return error.BadName;
    @memcpy(out[0..name.len], name);
    out[name.len] = 0;
    var got: Z = out[0..name.len :0];
    var tries: usize = 0;
    while (true) : (tries += 1) {
        rename(from, old, to, got) catch |err| {
            if (err != error.Exists or !both or tries > 10_000) return err;
            var last: [256]u8 = undefined;
            @memcpy(last[0..got.len], got);
            got = nextName(out, last[0..got.len], folder);
            continue;
        };
        return got;
    }
}

// ── Copying ──

const FICLONE = 0x40049409;
const seek_data = 3;
const seek_hole = 4;

/// The bytes of `from` into the empty `to`. Holes stay holes. Returns how many bytes long it is.
fn copyData(w: *Work, from: fd_t, to: fd_t, size: u64) Error!u64 {
    if (size > 0 and linux.errno(linux.ioctl(to, FICLONE, @intCast(from))) == .SUCCESS) {
        w.progress.add(size);
        return size;
    }
    // Files that don't say how long they are (in /proc) are read to their end.
    if (size == 0) return copyPlain(w, from, to, 0, std.math.maxInt(i64));
    var at: u64 = 0;
    while (at < size) {
        var data = at;
        var hole = size;
        const rc = linux.lseek(from, @intCast(at), seek_data);
        switch (linux.errno(rc)) {
            .SUCCESS => {
                data = @min(rc, size);
                const h = linux.lseek(from, @intCast(data), seek_hole);
                if (linux.errno(h) == .SUCCESS and h > data) hole = @min(h, size);
            },
            // Only a hole left.
            .NXIO => data = size,
            else => {},
        }
        w.progress.add(data - at);
        if (data < size) {
            const end = try copySome(w, from, to, data, hole);
            // It got shorter while we read.
            if (end < hole) return error.Changed;
        }
        at = if (data < size) hole else size;
    }
    _ = try ok(linux.ftruncate(to, @intCast(size)));
    return size;
}

/// In the kernel when it can, through `w.buffer` when it can't. Returns where it stopped.
fn copySome(w: *Work, from: fd_t, to: fd_t, start: u64, end: u64) Error!u64 {
    var at = start;
    while (at < end) {
        try w.progress.check();
        var in: linux.off_t = @intCast(at);
        var out: linux.off_t = @intCast(at);
        const rc = linux.copy_file_range(from, &in, to, &out, @min(end - at, 8 << 20), 0);
        switch (linux.errno(rc)) {
            .SUCCESS => {
                if (rc == 0) return copyPlain(w, from, to, at, end);
                at += rc;
                w.progress.add(rc);
            },
            .INTR => continue,
            .NOSPC, .DQUOT => return error.NoRoom,
            // Not between these two, or not here: the plain way gives the true error if it fails too.
            else => return copyPlain(w, from, to, at, end),
        }
    }
    return at;
}

fn copyPlain(w: *Work, from: fd_t, to: fd_t, start: u64, end: u64) Error!u64 {
    var at = start;
    while (at < end) {
        try w.progress.check();
        const rc = linux.pread(from, w.buffer.ptr, @min(w.buffer.len, end - at), @intCast(at));
        if (linux.errno(rc) == .INTR) continue;
        const n = try ok(rc);
        if (n == 0) return at;
        var wrote: usize = 0;
        while (wrote < n) {
            const r = linux.pwrite(to, w.buffer.ptr + wrote, n - wrote, @intCast(at + wrote));
            if (linux.errno(r) == .INTR) continue;
            wrote += try ok(r);
        }
        at += n;
        w.progress.add(n);
    }
    return at;
}

/// Notes other programs left on the file (where it was downloaded from, tags). Not every disk
/// keeps them, and a copy without them is still the file.
fn copyNotes(from: fd_t, to: fd_t) void {
    var list: [4096]u8 = undefined;
    const n = ok(linux.flistxattr(from, &list, list.len)) catch return;
    var names = std.mem.tokenizeScalar(u8, list[0..n], 0);
    while (names.next()) |name| {
        if (!std.mem.startsWith(u8, name, "user.")) continue;
        var value: [4096]u8 = undefined;
        const z: [*:0]const u8 = @ptrCast(name.ptr);
        const len = ok(linux.fgetxattr(from, z, &value, value.len)) catch continue;
        _ = linux.fsetxattr(to, z, &value, len, 0);
    }
}

fn times(i: Info) [2]linux.timespec {
    return .{ .{ .sec = @intCast(i.atime.sec), .nsec = @intCast(i.atime.nsec) }, .{ .sec = @intCast(i.mtime.sec), .nsec = @intCast(i.mtime.nsec) } };
}

/// Copies whatever `name` is. Trouble with something inside a folder is noted and the rest still
/// copied; an error means `name` itself couldn't be, or that the job ends.
fn copyTree(w: *Work, from: fd_t, name: [*:0]const u8, to: fd_t, new: [*:0]const u8) Error!void {
    try w.progress.check();
    const i = try info(from, name);
    switch (i.mode & linux.S.IFMT) {
        linux.S.IFREG => {
            const in: fd_t = @intCast(try ok(linux.openat(from, name, .{ .CLOEXEC = true, .NOFOLLOW = true, .NONBLOCK = true }, 0)));
            defer close(in);
            const before = try infoOf(in);
            if (!before.is(linux.S.IFREG)) return error.Changed;
            const out: fd_t = @intCast(try ok(linux.openat(to, new, .{ .ACCMODE = .WRONLY, .CREAT = true, .EXCL = true, .CLOEXEC = true, .NOFOLLOW = true }, 0o600)));
            defer close(out);
            _ = try copyData(w, in, out, before.size);
            const after = try infoOf(in);
            if (after.size != before.size or !std.meta.eql(after.mtime, before.mtime)) return error.Changed;
            copyNotes(in, out);
            // Some disks know nothing of permissions or keep coarser times.
            _ = linux.fchmod(out, before.mode & 0o777);
            _ = linux.futimens(out, &times(before));
        },
        linux.S.IFDIR => {
            const in = try openDir(from, name, false);
            defer close(in);
            _ = try ok(linux.mkdirat(to, new, 0o700));
            const out = try openDir(to, new, false);
            defer close(out);
            var names: Names = .{ .fd = in };
            while (try names.next()) |e| {
                copyTree(w, in, e.name, out, e.name) catch |err| {
                    if (Work.ends(err)) return err;
                    w.trouble.add(e.name, err);
                };
            }
            copyNotes(in, out);
            _ = linux.fchmod(out, i.mode & 0o777);
            _ = linux.futimens(out, &times(i));
        },
        linux.S.IFLNK => {
            var target: [linux.PATH_MAX]u8 = undefined;
            const n = try ok(linux.readlinkat(from, name, &target, target.len - 1));
            target[n] = 0;
            _ = try ok(linux.symlinkat(target[0..n :0], to, new));
            _ = linux.utimensat(to, new, &times(i), linux.AT.SYMLINK_NOFOLLOW);
        },
        linux.S.IFIFO => {
            _ = try ok(linux.mknodat(to, new, linux.S.IFIFO | @as(u32, i.mode & 0o777), 0));
            _ = linux.utimensat(to, new, &times(i), linux.AT.SYMLINK_NOFOLLOW);
        },
        else => return error.Special,
    }
}

/// How many bytes a copy of `name` will take, for the progress line.
pub fn weigh(progress: *const Progress, dir: fd_t, name: [*:0]const u8) u64 {
    if (progress.stop.load(.monotonic)) return 0;
    const i = info(dir, name) catch return 0;
    if (i.is(linux.S.IFREG)) return i.size;
    if (!i.isDir()) return 0;
    const fd = openDir(dir, name, false) catch return 0;
    defer close(fd);
    var names: Names = .{ .fd = fd };
    var sum: u64 = 0;
    while (names.next() catch null) |e| sum +|= weigh(progress, fd, e.name);
    return sum;
}

/// Whether the folder `dir` is `of` or somewhere inside it.
pub fn within(dir: fd_t, of: Info) Error!bool {
    var fd: fd_t = try openDir(dir, ".", false);
    defer close(fd);
    while (true) {
        const here = try infoOf(fd);
        if (here.same(of)) return true;
        const up = try openDir(fd, "..", false);
        close(fd);
        fd = up;
        if ((try infoOf(up)).same(here)) return false;
    }
}

/// Copies `name` into `to`, as `want` or (with `both`) the next free name. Returns that name.
pub fn copy(w: *Work, from: fd_t, name: [*:0]const u8, to: fd_t, want: []const u8, both: bool, out: *[256]u8) Error!Z {
    const i = try info(from, name);
    if (i.isDir() and try within(to, i)) return error.IntoItself;
    var buf: [32]u8 = undefined;
    const temp = tempName(&buf);
    copyTree(w, from, name, to, temp) catch |err| {
        dropTemp(to, temp);
        return err;
    };
    return settle(to, temp, to, want, i.isDir(), both, out) catch |err| {
        dropTemp(to, temp);
        return err;
    };
}

fn dropTemp(dir: fd_t, temp: [*:0]const u8) void {
    var p: Progress = .{};
    var t: Trouble = .{};
    var w: Work = .{ .progress = &p, .trouble = &t, .buffer = &.{} };
    erase(&w, dir, temp) catch {};
}

/// Moves `name` into `to`, as `want` or (with `both`) the next free name. Returns that name.
pub fn move(w: *Work, from: fd_t, name: [*:0]const u8, to: fd_t, want: []const u8, both: bool, out: *[256]u8) Error!Z {
    const i = try info(from, name);
    if (i.isDir() and try within(to, i)) return error.IntoItself;
    return settle(from, name, to, want, i.isDir(), both, out) catch |err| {
        if (err != error.OtherDisk) return err;
        // Moving to another disk: copy, make sure of it, then take the original away.
        const had = w.trouble.count;
        var buf: [32]u8 = undefined;
        const temp = tempName(&buf);
        errdefer dropTemp(to, temp);
        try copyTree(w, from, name, to, temp);
        // Something inside couldn't be copied (and is noted): then all of it stays where it was.
        if (w.trouble.count != had) return error.Failed;
        _ = try ok(linux.syncfs(to));
        const got = try settle(to, temp, to, want, i.isDir(), both, out);
        takeAway(w, from, name, to, got) catch |e| w.trouble.add(std.mem.span(name), e);
        return got;
    };
}

fn sameAge(a: Info, b: Info) bool {
    // Disks round times: FAT to two seconds.
    return @abs(a.mtime.sec - b.mtime.sec) <= 2;
}

/// Deletes what `copied` has a true copy of, and leaves anything that came or changed since.
fn takeAway(w: *Work, dir: fd_t, name: [*:0]const u8, copied: fd_t, new: [*:0]const u8) Error!void {
    const a = try info(dir, name);
    const b = info(copied, new) catch return error.Changed;
    if (a.mode & linux.S.IFMT != b.mode & linux.S.IFMT) return error.Changed;
    if (!a.isDir()) {
        if (a.is(linux.S.IFREG) and (a.size != b.size or !sameAge(a, b))) return error.Changed;
        _ = try ok(linux.unlinkat(dir, name, 0));
        return;
    }
    {
        const x = try openDir(dir, name, false);
        defer close(x);
        const y = try openDir(copied, new, false);
        defer close(y);
        var names: Names = .{ .fd = x };
        while (try names.next()) |e| takeAway(w, x, e.name, y, e.name) catch |err| w.trouble.add(e.name, err);
    }
    _ = ok(linux.unlinkat(dir, name, linux.AT.REMOVEDIR)) catch |err| return if (err == error.NotEmpty) error.Changed else err;
}

/// Deletes `name` for good. Links are deleted, never followed; another disk mounted inside is left.
pub fn erase(w: *Work, dir: fd_t, name: [*:0]const u8) Error!void {
    const i = try info(dir, name);
    return eraseOn(w, dir, name, i, i.mnt);
}

fn eraseOn(w: *Work, dir: fd_t, name: [*:0]const u8, i: Info, mnt: u64) Error!void {
    try w.progress.check();
    if (!i.isDir()) {
        _ = try ok(linux.unlinkat(dir, name, 0));
        return;
    }
    if (i.mnt != mnt) return error.OtherDisk;
    // A folder of ours that was made read-only (Go's and Nix's caches) can still go.
    if (i.mode & 0o700 != 0o700 and i.uid == linux.getuid()) _ = linux.fchmodat(dir, name, (i.mode & 0o777) | 0o700);
    const fd = try openDir(dir, name, false);
    {
        defer close(fd);
        // A folder that loses names while it is read may skip some: until a round finds none.
        var rounds: usize = 0;
        while (rounds < 64) : (rounds += 1) {
            _ = linux.lseek(fd, 0, linux.SEEK.SET);
            var names: Names = .{ .fd = fd };
            var gone: usize = 0;
            const had = w.trouble.count;
            while (try names.next()) |e| {
                const child = info(fd, e.name) catch continue;
                eraseOn(w, fd, e.name, child, mnt) catch |err| {
                    if (err == error.Stopped) return err;
                    w.trouble.add(e.name, err);
                    continue;
                };
                gone += 1;
            }
            if (gone == 0 or w.trouble.count != had) break;
        }
    }
    _ = try ok(linux.unlinkat(dir, name, linux.AT.REMOVEDIR));
}
