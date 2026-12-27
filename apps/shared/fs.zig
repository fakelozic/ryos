//! Copying, moving and deleting, so that no file is ever lost or half there:
//!   - a copy is made under a hidden temporary name beside its place and only then gets its real
//!     one, so something stopped halfway never looks finished;
//!   - nothing is ever written over: a taken name gives `error.Exists`, or a free name is found;
//!   - a move to another disk deletes a file only after its copy is on that disk, whole, and only
//!     if the original is still just as it was when it was copied: its size, and to the
//!     nanosecond when it was last written and changed.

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
    /// A phone didn't do it, and phones don't say why.
    Refused,
    /// An archive isn't what it should be; wants a password, or another one; or is locked in a way nobody here can open.
    Damaged,
    Password,
    Secret,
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
        error.Refused => "the phone didn't accept it",
        error.Damaged => "the archive is damaged",
        error.Password => "it needs a password",
        error.Secret => "this kind of encryption isn't supported",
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
    /// When anything about it changed. Unlike `mtime`, no program can set it.
    ctime: linux.statx_timestamp,
    /// When it was made, or 0 where the disk doesn't say.
    btime: linux.statx_timestamp,
    nlink: u32,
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
    pub fn id(i: Info) Id {
        return .{ .dev = i.dev, .ino = i.ino, .sec = i.btime.sec, .nsec = i.btime.nsec };
    }
};

/// Which file it is, whatever it is called. Disks give a deleted file's number to a new one, so
/// when it was made counts too.
pub const Id = struct {
    dev: u64,
    ino: u64,
    sec: i64,
    nsec: u32,

    pub fn eql(a: Id, b: Id) bool {
        return std.meta.eql(a, b);
    }
};

const everything: linux.STATX = .{ .TYPE = true, .MODE = true, .SIZE = true, .MTIME = true, .ATIME = true, .CTIME = true, .BTIME = true, .NLINK = true, .INO = true, .UID = true, .MNT_ID = true };

pub fn infoAt(dir: fd_t, name: [*:0]const u8, flags: u32) Error!Info {
    var s: linux.Statx = undefined;
    _ = try ok(linux.statx(dir, name, flags, everything, &s));
    return .{
        .mode = s.mode,
        .size = s.size,
        .mtime = s.mtime,
        .atime = s.atime,
        .ctime = s.ctime,
        .btime = if (s.mask.BTIME) s.btime else std.mem.zeroes(linux.statx_timestamp),
        .nlink = s.nlink,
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
    /// 1 while it is to wait: the thread sleeps between two pieces of its work until this changes.
    pause: std.atomic.Value(u32) = .init(0),

    /// Waits while it is to wait; an error once it is stopped.
    pub fn check(p: *Progress) Error!void {
        while (true) {
            if (p.stop.load(.monotonic)) return error.Stopped;
            if (p.pause.load(.monotonic) == 0) return;
            _ = linux.futex_4arg(&p.pause.raw, .{ .cmd = .WAIT, .private = true }, 1, null);
        }
    }
    fn add(p: *Progress, n: u64) void {
        _ = p.done.fetchAdd(n, .monotonic);
    }
    /// Has it wait, or go on.
    pub fn hold(p: *Progress, wait: bool) void {
        p.pause.store(@intFromBool(wait), .monotonic);
        if (!wait) _ = linux.futex_3arg(&p.pause.raw, .{ .cmd = .WAKE, .private = true }, 1);
    }
    /// Ends it for good, also while it waits.
    pub fn end(p: *Progress) void {
        p.stop.store(true, .monotonic);
        p.hold(false);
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
    /// A move to another disk notes here what it copies.
    seen: ?*Seen = null,
    /// Where `copyTree` and `takeAway` are, below what is moved: a hash of the path.
    at: u64 = 0,

    /// Goes to `name` in the folder it is at. Returns where it was, to go back there.
    fn enter(w: *Work, name: [*:0]const u8) u64 {
        const up = w.at;
        w.at = std.hash.Wyhash.hash(up, std.mem.span(name));
        return up;
    }

    /// Stopping and a full disk end the whole job; anything else only that file.
    pub fn ends(err: Error) bool {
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

pub fn tempName(buf: *[32]u8) Z {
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

/// Linux lets neither one note nor the list of all their names be longer (XATTR_SIZE_MAX,
/// XATTR_LIST_MAX).
const max_note = 64 << 10;

/// Notes other programs left on the file (where it was downloaded from, tags). Not every disk
/// keeps them, and a copy without them is still the file.
fn copyNotes(from: fd_t, to: fd_t) void {
    var list: [max_note]u8 = undefined;
    const n = ok(linux.flistxattr(from, &list, list.len)) catch return;
    var value: [max_note]u8 = undefined;
    var names = std.mem.tokenizeScalar(u8, list[0..n], 0);
    while (names.next()) |name| {
        if (!std.mem.startsWith(u8, name, "user.")) continue;
        const z: [*:0]const u8 = @ptrCast(name.ptr);
        const len = ok(linux.fgetxattr(from, z, &value, value.len)) catch continue;
        _ = linux.fsetxattr(to, z, &value, len, 0);
    }
}

/// What was copied, as it was then: a move deletes only that.
const Seen = struct {
    /// By `Work.at`.
    marks: std.AutoHashMapUnmanaged(u64, u64) = .empty,
    /// Files with more names, one of which is deleted. That changed their `ctime`.
    links: std.AutoHashMapUnmanaged([2]u64, Link) = .empty,

    const Link = struct { was: linux.statx_timestamp, now: linux.statx_timestamp };
    const gpa = std.heap.page_allocator;

    fn deinit(s: *Seen) void {
        s.marks.deinit(gpa);
        s.links.deinit(gpa);
    }
    fn mark(i: Info, ctime: linux.statx_timestamp) u64 {
        const all = [_]i64{ i.mode & linux.S.IFMT, @bitCast(i.size), i.mtime.sec, i.mtime.nsec, ctime.sec, ctime.nsec };
        return std.hash.Wyhash.hash(0, std.mem.asBytes(&all));
    }
    fn note(s: *Seen, at: u64, i: Info) Error!void {
        try s.marks.put(gpa, at, mark(i, i.ctime));
    }
    /// Whether nothing touched it since it was copied.
    fn still(s: *const Seen, at: u64, i: Info) bool {
        const m = s.marks.get(at) orelse return false;
        if (m == mark(i, i.ctime)) return true;
        const l = s.links.get(.{ i.dev, i.ino }) orelse return false;
        return std.meta.eql(l.now, i.ctime) and m == mark(i, l.was);
    }
    /// Deletes one name of `i`, which has others.
    fn unlink(s: *Seen, dir: fd_t, name: [*:0]const u8, i: Info) Error!void {
        const fd: fd_t = @intCast(try ok(linux.openat(dir, name, .{ .PATH = true, .NOFOLLOW = true, .CLOEXEC = true }, 0)));
        defer close(fd);
        const l = try s.links.getOrPut(gpa, .{ i.dev, i.ino });
        if (!l.found_existing) l.value_ptr.* = .{ .was = i.ctime, .now = i.ctime };
        _ = try ok(linux.unlinkat(dir, name, 0));
        l.value_ptr.now = (try infoOf(fd)).ctime;
    }
};

fn times(i: Info) [2]linux.timespec {
    // A phone doesn't say how old its folders are: a copy of one is as old as it is.
    if (i.mtime.sec == 0) return @splat(linux.UTIME.OMIT);
    return .{ .{ .sec = @intCast(i.atime.sec), .nsec = @intCast(i.atime.nsec) }, .{ .sec = @intCast(i.mtime.sec), .nsec = @intCast(i.mtime.nsec) } };
}

/// Copies whatever `name` is. Trouble with something inside a folder is noted and the rest still
/// copied; an error means `name` itself couldn't be, or that the job ends.
fn copyTree(w: *Work, from: fd_t, name: [*:0]const u8, to: fd_t, new: [*:0]const u8) Error!void {
    try w.progress.check();
    const up = w.enter(name);
    defer w.at = up;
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
            if (w.seen) |s| try s.note(w.at, before);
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
            if (w.seen) |s| try s.note(w.at, i);
        },
        linux.S.IFIFO => {
            _ = try ok(linux.mknodat(to, new, linux.S.IFIFO | @as(u32, i.mode & 0o777), 0));
            _ = linux.utimensat(to, new, &times(i), linux.AT.SYMLINK_NOFOLLOW);
            if (w.seen) |s| try s.note(w.at, i);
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

pub fn dropTemp(dir: fd_t, temp: [*:0]const u8) void {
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
        var seen: Seen = .{};
        defer seen.deinit();
        w.seen = &seen;
        defer w.seen = null;
        try copyTree(w, from, name, to, temp);
        // Something inside couldn't be copied (and is noted): then all of it stays where it was.
        if (w.trouble.count != had) return error.Failed;
        _ = try ok(linux.syncfs(to));
        const got = try settle(to, temp, to, want, i.isDir(), both, out);
        takeAway(w, from, name, to, got) catch |e| w.trouble.add(std.mem.span(name), e);
        return got;
    };
}

/// Deletes what `copied` has a true copy of, and leaves anything that came or changed since.
fn takeAway(w: *Work, dir: fd_t, name: [*:0]const u8, copied: fd_t, new: [*:0]const u8) Error!void {
    const up = w.enter(name);
    defer w.at = up;
    const a = try info(dir, name);
    const b = info(copied, new) catch return error.Changed;
    if (a.mode & linux.S.IFMT != b.mode & linux.S.IFMT) return error.Changed;
    if (!a.isDir()) {
        const seen = w.seen orelse return error.Changed;
        if (!seen.still(w.at, a) or (a.is(linux.S.IFREG) and a.size != b.size)) return error.Changed;
        if (a.nlink > 1) return seen.unlink(dir, name, a);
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

const testing = std.testing;

/// A folder here and one on another disk, for a move whose two halves the tests run themselves:
/// what happens between them is what counts.
const Halves = struct {
    here: testing.TmpDir,
    there: fd_t,
    name: [32]u8,
    progress: Progress = .{},
    trouble: Trouble = .{},
    buffer: [4096]u8 = undefined,
    seen: Seen = .{},
    w: Work = undefined,

    const other_disk = "/dev/shm";

    fn init(h: *Halves) !void {
        h.* = .{ .here = testing.tmpDir(.{}), .there = undefined, .name = undefined };
        errdefer h.here.cleanup();
        const z = tempName(&h.name);
        _ = ok(linux.mkdirat(linux.AT.FDCWD, try h.path(z), 0o700)) catch return error.SkipZigTest;
        h.there = try openDir(linux.AT.FDCWD, try h.path(z), false);
        if ((try infoOf(h.there)).dev == (try infoOf(h.dir())).dev) return error.SkipZigTest;
        h.w = .{ .progress = &h.progress, .trouble = &h.trouble, .buffer = &h.buffer, .seen = &h.seen };
    }
    fn path(h: *Halves, z: Z) ![:0]const u8 {
        return std.fmt.bufPrintSentinel(&h.buffer, other_disk ++ "/{s}", .{z}, 0);
    }
    fn deinit(h: *Halves) void {
        close(h.there);
        h.seen.deinit();
        dropTemp(linux.AT.FDCWD, h.path(std.mem.span(@as([*:0]const u8, @ptrCast(&h.name)))) catch unreachable);
        h.here.cleanup();
    }
    fn dir(h: *const Halves) fd_t {
        return h.here.dir.handle;
    }
    fn write(h: *Halves, name: []const u8, data: []const u8) !void {
        try h.here.dir.writeFile(testing.io, .{ .sub_path = name, .data = data });
    }
    fn holds(h: *Halves, name: []const u8, want: []const u8) !void {
        var buf: [64]u8 = undefined;
        try testing.expectEqualStrings(want, try h.here.dir.readFile(testing.io, name, &buf));
    }
    fn copyIt(h: *Halves, name: Z) !void {
        try copyTree(&h.w, h.dir(), name, h.there, name);
    }
    fn takeIt(h: *Halves, name: Z) !void {
        try takeAway(&h.w, h.dir(), name, h.there, name);
    }
};

test "a move leaves a file that was written after it was copied, however soon and however alike" {
    var h: Halves = undefined;
    try h.init();
    defer h.deinit();
    // As long as before, and within the same second.
    try h.write("f", "version 1");
    try h.copyIt("f");
    try h.write("f", "version 2");
    try testing.expectError(error.Changed, h.takeIt("f"));
    try h.holds("f", "version 2");
    // Another file took its name, with the old one's time.
    try h.write("g", "version 1");
    const old = try info(h.dir(), "g");
    try h.copyIt("g");
    try h.write("new", "version 2");
    _ = try ok(linux.utimensat(h.dir(), "new", &times(old), 0));
    try rename(h.dir(), "g", h.dir(), "was");
    try rename(h.dir(), "new", h.dir(), "g");
    try testing.expectError(error.Changed, h.takeIt("g"));
    try h.holds("g", "version 2");
    // Nothing was noted: nothing goes.
    try h.write("k", "x");
    h.w.seen = null;
    try h.copyIt("k");
    try testing.expectError(error.Changed, h.takeIt("k"));
    try h.holds("k", "x");
}

test "a move leaves what came or changed in a folder, and takes the rest" {
    var h: Halves = undefined;
    try h.init();
    defer h.deinit();
    try h.here.dir.createDirPath(testing.io, "d/in/deep");
    for ([_][]const u8{ "d/a", "d/in/a", "d/in/deep/a", "d/in/deep/b" }) |n| try h.write(n, "12345");
    _ = try ok(linux.symlinkat("a", h.dir(), "d/link"));
    _ = try ok(linux.mknodat(h.dir(), "d/pipe", linux.S.IFIFO | 0o600, 0));
    // One file under three names.
    for ([_]Z{ "d/one", "d/in/two", "d/in/three" }) |n| {
        if (exists(h.dir(), "d/one")) _ = try ok(linux.linkat(h.dir(), "d/one", h.dir(), n, 0)) else try h.write(n, "linked");
    }
    try h.copyIt("d");
    try h.write("d/in/deep/b", "54321");
    try h.write("d/in/new", "came");
    try testing.expectError(error.Changed, h.takeIt("d"));
    try h.holds("d/in/deep/b", "54321");
    try h.holds("d/in/new", "came");
    for ([_]Z{ "d/a", "d/in/a", "d/in/deep/a", "d/link", "d/pipe", "d/one", "d/in/two", "d/in/three" }) |n| try testing.expect(!exists(h.dir(), n));
}

test "a move leaves a file with more names that was written after it was copied" {
    var h: Halves = undefined;
    try h.init();
    defer h.deinit();
    try h.here.dir.createDirPath(testing.io, "d");
    try h.write("d/one", "version 1");
    _ = try ok(linux.linkat(h.dir(), "d/one", h.dir(), "d/two", 0));
    try h.copyIt("d");
    try h.write("d/two", "version 2");
    try testing.expectError(error.Changed, h.takeIt("d"));
    try h.holds("d/one", "version 2");
    try h.holds("d/two", "version 2");
}

test "a copy keeps long notes, and many" {
    var box = testing.tmpDir(.{});
    defer box.cleanup();
    const dir = box.dir.handle;
    try box.dir.writeFile(testing.io, .{ .sub_path = "f", .data = "x" });
    const f: fd_t = @intCast(try ok(linux.openat(dir, "f", .{ .ACCMODE = .RDWR }, 0)));
    defer close(f);
    const long: [8192]u8 = @splat('a');
    // Not every disk takes them.
    if (linux.errno(linux.fsetxattr(f, "user.long", &long, long.len, 0)) != .SUCCESS) return error.SkipZigTest;
    var key: [200]u8 = undefined;
    for (0..30) |n| _ = try ok(linux.fsetxattr(f, try std.fmt.bufPrintSentinel(&key, "user.{d:0>180}", .{n}, 0), &.{@intCast(n)}, 1, 0));
    var p: Progress = .{};
    var t: Trouble = .{};
    var w: Work = .{ .progress = &p, .trouble = &t, .buffer = &.{} };
    var out: [256]u8 = undefined;
    const g: fd_t = @intCast(try ok(linux.openat(dir, try copy(&w, dir, "f", dir, "g", false, &out), .{}, 0)));
    defer close(g);
    var back: [max_note]u8 = undefined;
    try testing.expectEqualSlices(u8, &long, back[0..try ok(linux.fgetxattr(g, "user.long", &back, back.len))]);
    for (0..30) |n| {
        try testing.expectEqual(1, try ok(linux.fgetxattr(g, try std.fmt.bufPrintSentinel(&key, "user.{d:0>180}", .{n}, 0), &back, back.len)));
        try testing.expectEqual(n, back[0]);
    }
}
