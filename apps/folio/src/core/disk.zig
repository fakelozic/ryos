//! Reading files and writing them back safely (PLAN.md §3, "Disk, conflicts and recovery").
//!
//! A save never leaves a half-written file under the real name:
//!   1. It finds the real file: a symlink is followed, so the link stays a link and its target
//!      gets the new bytes. A path that doesn't exist yet is created.
//!   2. Unless forced, it checks the file is still what was read (`expected`): its bytes (size
//!      and hash) must match. Size first, so a changed size costs no read.
//!   3. It writes every byte to a hidden temporary file in the same folder, made exclusively,
//!      gives it the file's owner, group, permission bits and extended attributes (the SELinux
//!      label too), and syncs it. If the owner can't be kept, it writes in place (below).
//!   4. It looks at the file once more, renames the temporary file over it, then syncs the
//!      folder. Any failure before the rename removes the temporary file and leaves the
//!      original exactly as it was.
//!
//! Some files can't be replaced by a rename, and are written in place instead, as Vim does with
//! backupcopy=auto: a backup copy goes beside the file first, and the original is put back if
//! the write fails.
//!   - Other hard links: a rename would split them. Saving refuses (`HardLinked`); `:w!` writes
//!     in place.
//!   - Someone else's file (only its owner, or root, can give the new file the old owner and
//!     group): a rename would hand it to whoever saved it. Saving writes in place, unasked.
//!   - A folder we can't create files in (`FolderNotWritable`): `:w!` writes in place, with the
//!     backup only in memory, as none can be made there.
//!   - A disk with room for the new text but not for a second copy (`NoSpaceLeft`, `DiskQuota`):
//!     `:w!` writes in place, the backup only in memory, as Vim's `:w!` does when its backup
//!     can't be written. A write that runs out of room puts the original back from memory.
//! A file we may not write (`0444`, say) is refused (`ReadOnlyFile`, Vim's E505) unless forced.
//!
//! The check-to-rename race: between the last look (step 4) and the rename, another program
//! can still change the file, and its change would be lost. Nothing in Linux renames only if
//! the target is unchanged. The window is a few system calls long. A new file is safe:
//! `renameat2(RENAME_NOREPLACE)` refuses to replace a file that appeared meanwhile.
//!
//! This file calls Linux directly (`std.os.linux`), not `std.Io`: each errno gets its own error,
//! the device number is there (statx), and tests can inject failures (`Faults`). Folio is a
//! Linux program; `io` is taken for the interface and not used.

const std = @import("std");
const Io = std.Io;
const linux = std.os.linux;
const Document = @import("Document.zig");

/// The biggest file folio opens for editing.
pub const max_bytes: usize = 64 << 20;

/// What a file was when it was read or written: enough to notice someone else changed it.
pub const Identity = struct {
    /// The filesystem's device (major << 32 | minor). With `inode`, which file this is.
    device: u64 = 0,
    inode: u64,
    size: u64,
    mtime_ns: i96,
    /// Hash of the bytes as on disk (`hash`).
    hash: u64,
};

/// Why a file opens read-only.
pub const Problem = enum { not_utf8, binary, too_big };

pub const Opened = struct {
    /// The whole file, owned by the caller (free with the allocator given to `load`). Empty
    /// when the file is `too_big`: it isn't read at all then.
    bytes: []u8,
    identity: Identity,
    /// Set when the file can only be shown, not edited.
    problem: ?Problem = null,
};

pub const SaveOptions = struct {
    /// `:w!`: write even if the disk changed since `expected` or the file is read-only, and
    /// write in place a hard-linked file or one whose folder is read-only.
    force: bool = false,
    /// Tests only: make system calls fail (see `Faults`).
    faults: ?*Faults = null,
    /// Where `save` tells what an error or an identity can't: see `Report`.
    report: ?*Report = null,
};

/// What a save has to say besides its result.
pub const Report = struct {
    /// The save worked, but syncing the folder after the rename failed (EIO): the new bytes
    /// are in place and read back, yet may not survive a power cut.
    unsynced: bool = false,
    /// The save worked, but not all of the file's extended attributes could be copied to the new
    /// one: a tag, or the list of who else may read it, is gone.
    bare: bool = false,
    /// A write in place failed and putting the old bytes back failed too: they are in this
    /// file beside it (`.folio-<hex>.bak`), kept for the person to recover.
    backup_buf: [32]u8 = undefined,
    backup_len: u8 = 0,

    pub fn backup(r: *const Report) ?[]const u8 {
        return if (r.backup_len == 0) null else r.backup_buf[0..r.backup_len];
    }
};

pub const LoadError = error{
    /// No file at that path (or a folder on the way is missing).
    FileNotFound,
    /// No permission to read it, or to look in a folder on the way.
    AccessDenied,
    /// It is a folder.
    IsDir,
    /// Not a regular file (a device, a fifo, a socket).
    NotSupported,
    /// A part of the path is a file, not a folder.
    NotDir,
    NameTooLong,
    /// Too many symlinks in a row (a loop).
    SymLinkLoop,
    /// The disk failed to read.
    InputOutput,
    /// Too many open files, or the kernel ran out of memory.
    SystemResources,
    /// The path holds a NUL byte.
    BadPathName,
    OutOfMemory,
    /// Any other errno.
    Unexpected,
};

/// Each error `save` returns. In all of them the document is untouched and the app still has
/// every byte; unless the comment says otherwise, the file on disk is untouched too.
pub const SaveError = error{
    /// The file on disk is not what was read (`expected`): changed, deleted, or created when
    /// `expected` was null. Nothing was written. `force` writes anyway.
    ChangedOnDisk,
    /// The file has other hard links, so replacing it would split them. Nothing was written.
    /// `force` writes in place.
    HardLinked,
    /// The file's permissions don't let us write it (Vim's E505). Nothing was written. `force`
    /// replaces it anyway, keeping its permissions.
    ReadOnlyFile,
    /// The file is writable but its folder isn't, so no temporary file can go beside it.
    /// Nothing was written. `force` writes in place.
    FolderNotWritable,
    /// No permission to write the file or its folder.
    AccessDenied,
    /// The disk is full. Nothing was written. `force` writes in place, when there is a file.
    NoSpaceLeft,
    /// The disk quota is used up. As `NoSpaceLeft`.
    DiskQuota,
    /// The path is a folder.
    IsDir,
    /// Not a regular file, or the filesystem can't do what a safe save needs (permissions on
    /// the temporary file, a rename).
    NotSupported,
    /// A folder on the way doesn't exist.
    FileNotFound,
    /// A part of the path is a file, not a folder.
    NotDir,
    NameTooLong,
    /// Too many symlinks in a row (a loop).
    SymLinkLoop,
    ReadOnlyFileSystem,
    /// The file would be bigger than the filesystem allows.
    FileTooBig,
    /// The disk failed. (A failed folder sync after the rename isn't this: the save worked, and
    /// `Report.unsynced` says so.)
    InputOutput,
    /// Too many open files, or the kernel ran out of memory.
    SystemResources,
    /// The file is busy (a running program).
    FileBusy,
    /// The path holds a NUL byte.
    BadPathName,
    OutOfMemory,
    /// Any other errno.
    Unexpected,
};

/// Failure injection for tests: which system calls of a save fail, and how. Counters count from
/// 0 and keep counting across one save.
pub const Faults = struct {
    /// Write number `n` writes only half of what it was given (at least one byte).
    short_write: ?u32 = null,
    /// Write number `n` fails with ENOSPC.
    full_write: ?u32 = null,
    /// Creating the temporary file fails with this errno.
    create: ?linux.E = null,
    /// Syncing the temporary file (or the file, in place) fails with this errno.
    fsync: ?linux.E = null,
    /// The rename fails with this errno.
    rename: ?linux.E = null,
    /// Syncing the folder after the rename fails with this errno.
    dir_fsync: ?linux.E = null,
    /// Giving the temporary file the original's owner and group fails with this errno (as
    /// EPERM does for anyone but the owner and root).
    chown: ?linux.E = null,
    /// Copying an extended attribute fails with this errno (as ENOSPC does).
    attribute: ?linux.E = null,
    /// After a failed write in place, putting the original back fails too (EIO).
    restore_fails: bool = false,
    /// Runs once, just after the rename: tests delete or replace the file here.
    after_rename: ?Hook = null,
    /// Runs once, after the check and before the last look (the rename's, or the read of a
    /// write in place that must still find the expected bytes): tests change the file here.
    before_rename: ?Hook = null,
    /// Call number `n` of any kind (create, write, truncate, chmod, fsync, rename) fails with
    /// `errno`.
    fail_call: ?u32 = null,
    errno: linux.E = .IO,
    /// Stop at call number `n`, as if the program died there: no cleaning up.
    crash_call: ?u32 = null,

    writes: u32 = 0,
    calls: u32 = 0,
    crashed: bool = false,
    /// The calls that went ahead, in order, as far as there is room: tests check that every
    /// file is synced before it replaces or overwrites anything.
    log: [64]Call = undefined,
    logged: u32 = 0,

    pub const Hook = struct { ctx: *anyopaque, run: *const fn (ctx: *anyopaque) void };

    pub const Step = enum { create, write, chown, sync, truncate, rename, sync_folder };
    /// A step on a file (`fd`): the file written, synced, truncated or renamed into place. A
    /// create has no file yet (-1).
    pub const Call = struct { step: Step, fd: linux.fd_t };

    pub fn trace(f: *const Faults) []const Call {
        return f.log[0..@min(f.logged, f.log.len)];
    }

    fn beforeLastLook(f: *Faults) void {
        const hook = f.before_rename orelse return;
        f.before_rename = null;
        hook.run(hook.ctx);
    }

    /// The injected outcome of the next call, if any. A call with none is logged.
    fn next(f: *Faults, step: Step, fd: linux.fd_t, specific: ?linux.E) ?linux.E {
        const n = f.calls;
        f.calls += 1;
        if (f.crash_call == n) {
            f.crashed = true;
            return .IO;
        }
        if (f.fail_call == n) return f.errno;
        if (specific == null) {
            if (f.logged < f.log.len) f.log[f.logged] = .{ .step = step, .fd = fd };
            f.logged += 1;
        }
        return specific;
    }
};

/// Reads the whole file at `sub_path` (relative to `dir`) and what it is.
pub fn load(io: Io, gpa: std.mem.Allocator, dir: Io.Dir, sub_path: []const u8) LoadError!Opened {
    _ = io;
    const path = try pathZ(gpa, sub_path);
    defer gpa.free(path);
    const fd = try openRead(dir.handle, path, true);
    defer close(fd);
    var st: linux.Statx = undefined;
    try loadOk(linux.statx(fd, "", linux.AT.EMPTY_PATH, stat_mask, &st));
    switch (st.mode & linux.S.IFMT) {
        linux.S.IFREG => {},
        linux.S.IFDIR => return error.IsDir,
        else => return error.NotSupported,
    }
    var identity = identityOf(&st, 0);
    if (st.size > max_bytes) return .{ .bytes = try gpa.alloc(u8, 0), .identity = identity, .problem = .too_big };
    const data = try readAll(gpa, fd, st.size);
    errdefer gpa.free(data);
    if (data.len > max_bytes) {
        gpa.free(data);
        return .{ .bytes = try gpa.alloc(u8, 0), .identity = identity, .problem = .too_big };
    }
    identity.size = data.len;
    identity.hash = hash(&.{data});
    var problem: ?Problem = null;
    if (std.mem.findScalar(u8, data, 0) != null) {
        problem = .binary;
    } else if (!std.unicode.utf8ValidateSlice(data)) {
        problem = .not_utf8;
    }
    return .{ .bytes = data, .identity = identity, .problem = problem };
}

/// What the file at `sub_path` is now (its bytes read and hashed), to check it against an
/// earlier identity: it changed when `size` or `hash` differ.
pub fn identify(io: Io, gpa: std.mem.Allocator, dir: Io.Dir, sub_path: []const u8) LoadError!Identity {
    const opened = try load(io, gpa, dir, sub_path);
    gpa.free(opened.bytes);
    return opened.identity;
}

/// A quick look, without reading: the file at `sub_path` is still the one `id` was taken from, and as
/// far as its size and time tell nobody wrote to it.
pub fn untouched(gpa: std.mem.Allocator, dir: Io.Dir, sub_path: []const u8, id: *const Identity) LoadError!bool {
    const path = try pathZ(gpa, sub_path);
    defer gpa.free(path);
    var st: linux.Statx = undefined;
    try loadOk(linux.statx(dir.handle, path, 0, stat_mask, &st));
    const now = identityOf(&st, id.hash);
    return std.meta.eql(now, id.*);
}

/// The hash `Identity.hash` holds, of bytes given in pieces.
pub fn hash(parts: []const []const u8) u64 {
    var h: std.hash.Wyhash = .init(0);
    for (parts) |p| h.update(p);
    return h.final();
}

/// Writes `doc` (with its BOM) to `sub_path` and returns the new identity. With `expected`, the
/// file must still be that one unless `options.force`; with `expected` null there must be no
/// file yet. On error the document is unchanged and the caller still has every byte.
pub fn save(io: Io, gpa: std.mem.Allocator, dir: Io.Dir, sub_path: []const u8, doc: *const Document, expected: ?Identity, options: SaveOptions) SaveError!Identity {
    _ = io;
    var no_faults: Faults = .{};
    const faults = options.faults orelse &no_faults;
    var no_report: Report = .{};
    const report = options.report orelse &no_report;
    report.* = .{};
    const body = doc.bytes(.{ .start = 0, .end = doc.len() });
    const parts = [3][]const u8{ if (doc.bom) "\xEF\xBB\xBF" else "", body[0], body[1] };

    var target = try resolve(gpa, dir.handle, sub_path);
    defer target.deinit(gpa);
    const before = try target.look();
    if (before) |st| switch (st.mode & linux.S.IFMT) {
        linux.S.IFREG => {},
        linux.S.IFDIR => return error.IsDir,
        else => return error.NotSupported,
    };
    if (!options.force) {
        if (before != null and !target.writable()) return error.ReadOnlyFile;
        try check(gpa, &target, before, expected);
    }
    // In place, the bytes read there must still be the ones expected (unless forced).
    const want = if (options.force) null else expected;
    if (before) |st| if (st.nlink > 1) {
        if (!options.force) return error.HardLinked;
        return inPlace(gpa, &target, &parts, faults, report, .{});
    };
    return replaceFile(&target, before, &parts, faults, report, !options.force) catch |err| switch (err) {
        error.OwnerNotKept => inPlace(gpa, &target, &parts, faults, report, .{ .expected = want }),
        error.FolderNotWritable => if (options.force)
            inPlace(gpa, &target, &parts, faults, report, .{ .backup = false })
        else
            error.FolderNotWritable,
        // No room for the temporary file: in place needs room only for what the text grew by.
        error.NoSpaceLeft, error.DiskQuota => |e| if (options.force and before != null)
            inPlace(gpa, &target, &parts, faults, report, .{ .backup = false })
        else
            e,
        else => |e| e,
    };
}

/// What `writeCopy` can return: a save's errors, and every name taken.
pub const CopyError = SaveError || error{AllNamesTaken};

/// Writes a private copy of `doc` (with its BOM) in `dir`, for when folio must stop with unsaved
/// changes, under the first free name of `base`, `base.2`, ... `base.<max>`: an earlier copy is
/// never replaced, as Vim moves on to .swo when a .swp is there. Readable by the owner only
/// (0600), written to a temporary file and synced once, then renamed to a free name (a name
/// that appears meanwhile, or a symlink there, is left alone); then the folder is synced.
/// Returns the name used, in `name_buf`.
pub fn writeCopy(dir: Io.Dir, base: []const u8, max: u32, doc: *const Document, name_buf: *[linux.NAME_MAX + 1]u8) CopyError![]const u8 {
    if (base.len == 0 or std.mem.findScalar(u8, base, '/') != null) return error.BadPathName;
    if (base.len > linux.NAME_MAX) return error.NameTooLong;
    const body = doc.bytes(.{ .start = 0, .end = doc.len() });
    const parts = [3][]const u8{ if (doc.bom) "\xEF\xBB\xBF" else "", body[0], body[1] };
    var none: Faults = .{};
    var tmp_buf: [32]u8 = undefined;
    const tmp, const fd = try createTemp(dir.handle, &tmp_buf, 0o600, "tmp", &none);
    defer close(fd);
    var renamed = false;
    errdefer if (!renamed) {
        _ = linux.unlinkat(dir.handle, tmp, 0);
    };
    try writeAll(fd, 0, &parts, &none);
    try sync(fd, null, &none);
    var n: u32 = 1;
    const name: [:0]const u8 = while (n <= max) : (n += 1) {
        const z = (if (n == 1)
            std.fmt.bufPrintSentinel(name_buf, "{s}", .{base}, 0)
        else
            std.fmt.bufPrintSentinel(name_buf, "{s}.{d}", .{ base, n }, 0)) catch return error.NameTooLong;
        if (z.len > linux.NAME_MAX) return error.NameTooLong;
        if (try renameFree(dir.handle, tmp, z)) break z;
    } else return error.AllNamesTaken;
    renamed = true;
    syncDir(dir.handle, &none) catch {};
    return name;
}

/// Renames `from` to `to` in `dir` unless `to` exists (false then).
fn renameFree(dir: linux.fd_t, from: [:0]const u8, to: [:0]const u8) SaveError!bool {
    const rc = linux.renameat2(dir, from, dir, to, .{ .NOREPLACE = true });
    switch (linux.errno(rc)) {
        .SUCCESS => return true,
        .EXIST => return false,
        // Filesystems without renameat2 flags: look first (a name taken in between is replaced).
        .INVAL, .NOSYS, .OPNOTSUPP => {
            var st: linux.Statx = undefined;
            if (linux.errno(linux.statx(dir, to, linux.AT.SYMLINK_NOFOLLOW, .{ .TYPE = true }, &st)) != .NOENT) return false;
            _ = try saveOk(linux.renameat(dir, from, dir, to));
            return true;
        },
        else => |e| return saveError(e),
    }
}

/// A user-facing sentence for an error from `load` or `save`.
pub fn describe(err: anyerror) []const u8 {
    return switch (err) {
        error.ChangedOnDisk => "The file changed on disk since it was read (:w! overwrites it)",
        error.HardLinked => "The file has other hard links (:w! writes it in place)",
        error.ReadOnlyFile => "The file is read-only (:w! overwrites it)",
        error.FolderNotWritable => "The file's folder is read-only (:w! writes the file in place)",
        error.AccessDenied => "Permission denied",
        error.NoSpaceLeft => "The disk is full",
        error.DiskQuota => "The disk quota is used up",
        error.IsDir => "That is a folder",
        error.NotSupported => "Not a regular file, or this disk can't save it safely",
        error.FileNotFound => "No such file or folder",
        error.NotDir => "A part of the path is not a folder",
        error.NameTooLong => "The name is too long",
        error.SymLinkLoop => "Too many symlinks",
        error.ReadOnlyFileSystem => "The disk is read-only",
        error.FileTooBig => "The file is too big for this disk",
        error.InputOutput => "The disk reported an error",
        error.SystemResources => "Out of system resources",
        error.FileBusy => "The file is busy",
        error.BadPathName => "The name isn't valid",
        error.OutOfMemory => "Out of memory",
        else => "Unexpected error",
    };
}

// ── Inside ──

const stat_mask: linux.STATX = .{ .TYPE = true, .MODE = true, .NLINK = true, .UID = true, .GID = true, .MTIME = true, .CTIME = true, .INO = true, .SIZE = true };

fn identityOf(st: *const linux.Statx, h: u64) Identity {
    return .{
        .device = @as(u64, st.dev_major) << 32 | st.dev_minor,
        .inode = st.ino,
        .size = st.size,
        .mtime_ns = @as(i96, st.mtime.sec) * std.time.ns_per_s + st.mtime.nsec,
        .hash = h,
    };
}

/// The same file, unchanged in every way a writer leaves a trace.
fn sameStat(a: *const linux.Statx, b: *const linux.Statx) bool {
    return a.dev_major == b.dev_major and a.dev_minor == b.dev_minor and a.ino == b.ino and
        a.size == b.size and a.mtime.sec == b.mtime.sec and a.mtime.nsec == b.mtime.nsec and
        a.ctime.sec == b.ctime.sec and a.ctime.nsec == b.ctime.nsec;
}

fn pathZ(gpa: std.mem.Allocator, p: []const u8) error{ OutOfMemory, BadPathName }![:0]u8 {
    if (std.mem.findScalar(u8, p, 0) != null or p.len == 0) return error.BadPathName;
    return gpa.dupeSentinel(u8, p, 0);
}

fn close(fd: linux.fd_t) void {
    _ = linux.close(fd);
}

fn saveError(e: linux.E) SaveError {
    return switch (e) {
        .ACCES, .PERM => error.AccessDenied,
        .NOSPC => error.NoSpaceLeft,
        .DQUOT => error.DiskQuota,
        .ISDIR => error.IsDir,
        .NOENT => error.FileNotFound,
        .NOTDIR => error.NotDir,
        .NAMETOOLONG => error.NameTooLong,
        .LOOP => error.SymLinkLoop,
        .ROFS => error.ReadOnlyFileSystem,
        .FBIG => error.FileTooBig,
        .IO => error.InputOutput,
        .MFILE, .NFILE, .NOMEM => error.SystemResources,
        .TXTBSY, .BUSY => error.FileBusy,
        .OPNOTSUPP, .NOSYS, .INVAL, .XDEV => error.NotSupported,
        else => error.Unexpected,
    };
}

fn loadError(e: linux.E) LoadError {
    return switch (e) {
        .ACCES, .PERM => error.AccessDenied,
        .NOENT => error.FileNotFound,
        .ISDIR => error.IsDir,
        .NOTDIR => error.NotDir,
        .NAMETOOLONG => error.NameTooLong,
        .LOOP => error.SymLinkLoop,
        .IO => error.InputOutput,
        .MFILE, .NFILE, .NOMEM => error.SystemResources,
        .NXIO, .NODEV, .OPNOTSUPP => error.NotSupported,
        else => error.Unexpected,
    };
}

fn saveOk(rc: usize) SaveError!usize {
    const e = linux.errno(rc);
    return if (e == .SUCCESS) rc else saveError(e);
}

fn loadOk(rc: usize) LoadError!void {
    const e = linux.errno(rc);
    if (e != .SUCCESS) return loadError(e);
}

/// Opens for reading without blocking on a fifo; `follow`: through a final symlink.
fn openRead(dirfd: linux.fd_t, path: [*:0]const u8, follow: bool) LoadError!linux.fd_t {
    while (true) {
        const rc = linux.openat(dirfd, path, .{ .ACCMODE = .RDONLY, .CLOEXEC = true, .NONBLOCK = true, .NOCTTY = true, .NOFOLLOW = !follow }, 0);
        switch (linux.errno(rc)) {
            .SUCCESS => return @intCast(rc),
            .INTR => continue,
            else => |e| return loadError(e),
        }
    }
}

/// The whole of `fd`, expecting about `size` bytes; stops past `max_bytes`.
fn readAll(gpa: std.mem.Allocator, fd: linux.fd_t, size: u64) LoadError![]u8 {
    var buf = try gpa.alloc(u8, @min(size, max_bytes) + 1);
    errdefer gpa.free(buf);
    var n: usize = 0;
    while (true) {
        if (n == buf.len) {
            if (buf.len > max_bytes) break;
            buf = try gpa.realloc(buf, @min(buf.len * 2, max_bytes + 1));
        }
        const rc = linux.read(fd, buf.ptr + n, buf.len - n);
        switch (linux.errno(rc)) {
            .SUCCESS => {},
            .INTR => continue,
            .AGAIN => return error.NotSupported,
            else => |e| return loadError(e),
        }
        if (rc == 0) break;
        n += rc;
    }
    if (gpa.resize(buf, n)) return buf[0..n];
    const exact = try gpa.dupe(u8, buf[0..n]);
    gpa.free(buf);
    return exact;
}

/// The file a save writes: a folder and a name in it, symlinks followed to their end.
const Target = struct {
    dir: linux.fd_t,
    name: [:0]u8,

    fn deinit(t: *Target, gpa: std.mem.Allocator) void {
        close(t.dir);
        gpa.free(t.name);
    }

    /// Whether we may write the file, by its permissions and our effective ids (Vim checks the
    /// same before a write: E505).
    fn writable(t: *const Target) bool {
        return linux.errno(linux.faccessat(t.dir, t.name, w_ok, at_eaccess)) == .SUCCESS;
    }

    /// Whether we may create files in the folder.
    fn folderWritable(t: *const Target) bool {
        return linux.errno(linux.faccessat(t.dir, ".", w_ok | x_ok, at_eaccess)) == .SUCCESS;
    }

    const w_ok = 2;
    const x_ok = 1;
    /// faccessat2: check with the effective ids, as open does.
    const at_eaccess = 0x200;

    /// The file now, or null when there is none.
    fn look(t: *const Target) SaveError!?linux.Statx {
        var st: linux.Statx = undefined;
        const rc = linux.statx(t.dir, t.name, linux.AT.SYMLINK_NOFOLLOW, stat_mask, &st);
        switch (linux.errno(rc)) {
            .SUCCESS => return st,
            .NOENT => return null,
            else => |e| return saveError(e),
        }
    }
};

/// Follows `sub_path` through symlinks to the file to write: at most 40, as the kernel does, and
/// as the kernel's protected_symlinks does, not a link someone else left in a shared folder.
fn resolve(gpa: std.mem.Allocator, dirfd: linux.fd_t, sub_path: []const u8) SaveError!Target {
    var path: [:0]u8 = try pathZ(gpa, sub_path);
    defer gpa.free(path);
    var hops: usize = 0;
    while (true) : (hops += 1) {
        var st: linux.Statx = undefined;
        const rc = linux.statx(dirfd, path, linux.AT.SYMLINK_NOFOLLOW, .{ .TYPE = true, .UID = true }, &st);
        switch (linux.errno(rc)) {
            .SUCCESS => {},
            .NOENT => break,
            else => |e| return saveError(e),
        }
        if (st.mode & linux.S.IFMT != linux.S.IFLNK) break;
        if (hops == 40) return error.SymLinkLoop;
        // The folder the link is in: a sticky one anyone may write to (/tmp) lets others plant
        // links there, so follow only ours or the folder owner's.
        const parent_of_link = try gpa.dupeSentinel(u8, std.fs.path.dirnamePosix(path) orelse ".", 0);
        defer gpa.free(parent_of_link);
        var dst: linux.Statx = undefined;
        _ = try saveOk(linux.statx(dirfd, parent_of_link, 0, .{ .MODE = true, .UID = true }, &dst));
        if (!followAllowed(st.uid, dst.mode, dst.uid, linux.geteuid())) return error.AccessDenied;
        var buf: [linux.PATH_MAX]u8 = undefined;
        const n = try saveOk(linux.readlinkat(dirfd, path, &buf, buf.len));
        const link = buf[0..n];
        // A relative link is read from the folder the link is in.
        const parent = if (link.len > 0 and link[0] == '/') null else std.fs.path.dirnamePosix(path);
        const next = if (parent) |dir|
            try std.mem.concatWithSentinel(gpa, u8, &.{ dir, "/", link }, 0)
        else
            try gpa.dupeSentinel(u8, link, 0);
        gpa.free(path);
        path = next;
    }
    if (path.len == 0 or path[path.len - 1] == '/') return error.IsDir;
    const base = std.fs.path.basenamePosix(path);
    if (base.len == 0 or std.mem.eql(u8, base, ".") or std.mem.eql(u8, base, "..")) return error.IsDir;
    const parent_z = try gpa.dupeSentinel(u8, std.fs.path.dirnamePosix(path) orelse ".", 0);
    defer gpa.free(parent_z);
    const name = try gpa.dupeSentinel(u8, base, 0);
    errdefer gpa.free(name);
    const rc = linux.openat(dirfd, parent_z, .{ .ACCMODE = .RDONLY, .DIRECTORY = true, .CLOEXEC = true }, 0);
    const fd: linux.fd_t = @intCast(try saveOk(rc));
    return .{ .dir = fd, .name = name };
}

/// Whether the kernel's protected_symlinks would follow a link owned by `link_uid` in a folder
/// with `dir_mode` owned by `dir_uid`, for `euid`: anywhere but a sticky, world-writable folder;
/// there only a link of ours or of the folder's owner.
fn followAllowed(link_uid: u32, dir_mode: u16, dir_uid: u32, euid: u32) bool {
    const sticky_and_shared = dir_mode & linux.S.ISVTX != 0 and dir_mode & 0o002 != 0;
    return !sticky_and_shared or link_uid == euid or link_uid == dir_uid;
}

test followAllowed {
    const me = 1000;
    const other = 1001;
    try std.testing.expect(followAllowed(other, 0o040755, other, me)); // an ordinary folder
    try std.testing.expect(followAllowed(other, 0o040777, other, me)); // shared, not sticky
    try std.testing.expect(followAllowed(other, 0o041755, other, me)); // sticky, not shared
    try std.testing.expect(followAllowed(me, 0o041777, 0, me)); // /tmp, our link
    try std.testing.expect(followAllowed(0, 0o041777, 0, me)); // /tmp, the folder owner's link
    try std.testing.expect(!followAllowed(other, 0o041777, 0, me)); // /tmp, someone else's link
}

/// The file must still hold the bytes `expected` describes.
fn check(gpa: std.mem.Allocator, t: *const Target, now: ?linux.Statx, expected: ?Identity) SaveError!void {
    const want = expected orelse {
        if (now != null) return error.ChangedOnDisk;
        return;
    };
    const st = now orelse return error.ChangedOnDisk;
    if (st.size != want.size) return error.ChangedOnDisk;
    const fd = openRead(t.dir, t.name, false) catch |err| return switch (err) {
        error.FileNotFound => error.ChangedOnDisk,
        error.SymLinkLoop => error.ChangedOnDisk, // it became a link
        error.OutOfMemory => error.OutOfMemory,
        error.AccessDenied => error.AccessDenied,
        error.IsDir => error.IsDir,
        error.NotSupported => error.NotSupported,
        error.NotDir => error.NotDir,
        error.NameTooLong => error.NameTooLong,
        error.InputOutput => error.InputOutput,
        error.SystemResources => error.SystemResources,
        error.BadPathName => error.BadPathName,
        error.Unexpected => error.Unexpected,
    };
    defer close(fd);
    const data = readAll(gpa, fd, st.size) catch |err| return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.InputOutput => error.InputOutput,
        error.NotSupported => error.NotSupported,
        else => error.Unexpected,
    };
    defer gpa.free(data);
    if (data.len != want.size or hash(&.{data}) != want.hash) return error.ChangedOnDisk;
}

/// What `replaceFile` can return besides a `SaveError`: the file is someone else's, and only
/// a write in place keeps its owner and group.
const ReplaceError = SaveError || error{OwnerNotKept};

/// The safe way: a temporary file, synced, renamed over the target, the folder synced.
fn replaceFile(t: *const Target, before: ?linux.Statx, parts: []const []const u8, faults: *Faults, report: *Report, recheck: bool) ReplaceError!Identity {
    var name_buf: [32]u8 = undefined;
    const tmp, const fd = createTemp(t.dir, &name_buf, if (before != null) 0o600 else 0o666, "tmp", faults) catch |err| {
        // A file we may write in a folder we can't create files in.
        if (err == error.AccessDenied and before != null and t.writable() and !t.folderWritable()) return error.FolderNotWritable;
        return err;
    };
    var renamed = false;
    errdefer if (!renamed and !faults.crashed) {
        _ = linux.unlinkat(t.dir, tmp, 0);
    };
    defer close(fd);
    try writeAll(fd, 0, parts, faults);
    if (before) |st| try copyMeta(fd, &st, t, faults, report);
    try sync(fd, faults.fsync, faults);
    faults.beforeLastLook();
    // The last look: the window after it is the race the header describes.
    const now = try t.look();
    if (recheck) {
        if ((before == null) != (now == null)) return error.ChangedOnDisk;
        if (before) |*b| if (!sameStat(b, &now.?)) return error.ChangedOnDisk;
    }
    if (faults.next(.rename, fd, faults.rename)) |e| return saveError(e);
    if (now == null) {
        // A new file: never over one that appeared meanwhile.
        const rc = linux.renameat2(t.dir, tmp, t.dir, t.name, .{ .NOREPLACE = true });
        switch (linux.errno(rc)) {
            .SUCCESS => {},
            .EXIST => {
                if (recheck) return error.ChangedOnDisk;
                // Forced: over it, as `:w!` asks.
                _ = try saveOk(linux.renameat(t.dir, tmp, t.dir, t.name));
            },
            // Filesystems without renameat2 flags.
            .INVAL, .NOSYS, .OPNOTSUPP => _ = try saveOk(linux.renameat(t.dir, tmp, t.dir, t.name)),
            else => |e| return saveError(e),
        }
    } else {
        _ = try saveOk(linux.renameat(t.dir, tmp, t.dir, t.name));
    }
    renamed = true;
    if (faults.after_rename) |hook| {
        faults.after_rename = null;
        hook.run(hook.ctx);
    }
    // From the file we wrote, still open: by name it might already be someone else's.
    var st: linux.Statx = undefined;
    _ = try saveOk(linux.statx(fd, "", linux.AT.EMPTY_PATH, stat_mask, &st));
    // The bytes are in place: a folder that won't sync is a warning, not a failed save.
    syncDir(t.dir, faults) catch {
        report.unsynced = true;
    };
    return identityOf(&st, hash(parts));
}

const InPlace = struct {
    /// The bytes found must be these (their size and hash), or nothing is written.
    expected: ?Identity = null,
    /// A backup copy beside the file before it is touched. Without one (a read-only folder)
    /// the original is kept only in memory, to put back after a failed write.
    backup: bool = true,
};

/// Writes in place: a backup copy first, then truncate, write and sync. A failure puts the
/// original bytes back from memory; only when that fails too is the backup left beside the
/// file (`.folio-<hex>.bak`).
fn inPlace(gpa: std.mem.Allocator, t: *const Target, parts: []const []const u8, faults: *Faults, report: *Report, how: InPlace) SaveError!Identity {
    if (how.expected != null) faults.beforeLastLook();
    const fd: linux.fd_t = while (true) {
        const rc = linux.openat(t.dir, t.name, .{ .ACCMODE = .RDWR, .CLOEXEC = true, .NOFOLLOW = true, .NONBLOCK = true }, 0);
        switch (linux.errno(rc)) {
            .SUCCESS => break @intCast(rc),
            .INTR => continue,
            else => |e| return saveError(e),
        }
    };
    defer close(fd);
    var st: linux.Statx = undefined;
    _ = try saveOk(linux.statx(fd, "", linux.AT.EMPTY_PATH, stat_mask, &st));
    if (st.mode & linux.S.IFMT != linux.S.IFREG) return error.NotSupported;
    if (st.size > max_bytes) return error.NotSupported;
    const original = readAll(gpa, fd, st.size) catch |err| return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.InputOutput => error.InputOutput,
        else => error.Unexpected,
    };
    defer gpa.free(original);
    if (how.expected) |want| {
        if (original.len != want.size or hash(&.{original}) != want.hash) return error.ChangedOnDisk;
    }

    // The backup, whole and synced, before the file is touched.
    var name_buf: [32]u8 = undefined;
    var bak: ?[:0]const u8 = null;
    var keep_backup = false;
    defer if (bak) |b| if (!keep_backup and !faults.crashed) {
        _ = linux.unlinkat(t.dir, b, 0);
    };
    if (how.backup) {
        const name, const bfd = try createTemp(t.dir, &name_buf, 0o600, "bak", faults);
        bak = name;
        defer close(bfd);
        try writeAll(bfd, 0, &.{original}, faults);
        try sync(bfd, faults.fsync, faults);
    }

    writeOver(fd, parts, faults) catch |err| {
        if (faults.crashed) return err;
        // Put the original back; without faults this time, as the disk had room for it.
        var none: Faults = .{ .fail_call = if (faults.restore_fails) 0 else null };
        writeOver(fd, &.{original}, &none) catch {
            keep_backup = true;
            if (bak) |b| {
                @memcpy(report.backup_buf[0..b.len], b);
                report.backup_len = @intCast(b.len);
            }
        };
        return err;
    };
    _ = try saveOk(linux.statx(fd, "", linux.AT.EMPTY_PATH, stat_mask, &st));
    return identityOf(&st, hash(parts));
}

fn writeOver(fd: linux.fd_t, parts: []const []const u8, faults: *Faults) SaveError!void {
    if (faults.next(.truncate, fd, null)) |e| return saveError(e);
    _ = try saveOk(linux.ftruncate(fd, 0));
    try writeAll(fd, 0, parts, faults);
    try sync(fd, faults.fsync, faults);
}

/// A new hidden file in `dir`, made exclusively: `.folio-<16 hex digits>.<suffix>`, `tmp` for
/// what a rename will replace the file with, `bak` for a backup copy.
fn createTemp(dir: linux.fd_t, buf: *[32]u8, mode: linux.mode_t, comptime suffix: []const u8, faults: *Faults) SaveError!struct { [:0]const u8, linux.fd_t } {
    var tries: usize = 0;
    while (true) : (tries += 1) {
        var r: [8]u8 = undefined;
        _ = linux.getrandom(&r, r.len, 0);
        const name = std.fmt.bufPrintSentinel(buf, ".folio-{x:0>16}." ++ suffix, .{std.mem.readInt(u64, &r, .little)}, 0) catch unreachable;
        if (faults.next(.create, -1, faults.create)) |e| return saveError(e);
        const rc = linux.openat(dir, name, .{ .ACCMODE = .WRONLY, .CREAT = true, .EXCL = true, .CLOEXEC = true, .NOFOLLOW = true }, mode);
        switch (linux.errno(rc)) {
            .SUCCESS => return .{ name, @intCast(rc) },
            .EXIST => if (tries < 16) continue else return error.Unexpected,
            .INTR => continue,
            else => |e| return saveError(e),
        }
    }
}

/// Every byte of `parts` at `offset` on: short writes go on where they stopped.
fn writeAll(fd: linux.fd_t, offset: u64, parts: []const []const u8, faults: *Faults) SaveError!void {
    var at = offset;
    for (parts) |part| {
        var done: usize = 0;
        while (done < part.len) {
            const n = @min(part.len - done, 1 << 20);
            const k = faults.writes;
            faults.writes += 1;
            if (faults.next(.write, fd, if (faults.full_write == k) .NOSPC else null)) |e| return saveError(e);
            // A short write: the kernel takes less than asked, as it may near a full disk.
            const take = if (faults.short_write == k) @max(1, n / 2) else n;
            const rc = linux.pwrite(fd, part.ptr + done, take, @intCast(at));
            switch (linux.errno(rc)) {
                .SUCCESS => {},
                .INTR, .AGAIN => continue,
                else => |e| return saveError(e),
            }
            // A write that takes nothing would loop forever.
            if (rc == 0) return error.InputOutput;
            done += rc;
            at += rc;
        }
    }
}

fn sync(fd: linux.fd_t, fault: ?linux.E, faults: *Faults) SaveError!void {
    if (faults.next(.sync, fd, fault)) |e| return saveError(e);
    _ = try saveOk(linux.fsync(fd));
}

/// After the rename. EINVAL means the folder can't be synced at all, not that the sync failed.
fn syncDir(dir: linux.fd_t, faults: *Faults) SaveError!void {
    const e = faults.next(.sync_folder, dir, faults.dir_fsync) orelse linux.errno(linux.fsync(dir));
    switch (e) {
        .SUCCESS, .INVAL => {},
        else => return saveError(e),
    }
}

/// The original's owner and group, permission bits and extended attributes, on `fd`. Only
/// root may give a file away, and only to a group we're in: when that fails the new file
/// would be ours, so `OwnerNotKept` (the caller writes in place instead).
fn copyMeta(fd: linux.fd_t, st: *const linux.Statx, t: *const Target, faults: *Faults, report: *Report) ReplaceError!void {
    const rc = linux.fchown(fd, st.uid, st.gid);
    if (faults.next(.chown, fd, null)) |e| return saveError(e);
    if (faults.chown != null or linux.errno(rc) != .SUCCESS) return error.OwnerNotKept;
    // After chown, which clears setuid and setgid.
    _ = try saveOk(linux.fchmod(fd, st.mode & 0o7777));
    if (!copyAttributes(t, fd, faults)) report.bare = true;
}

/// Linux lets neither one attribute nor the list of all their names be longer (XATTR_SIZE_MAX,
/// XATTR_LIST_MAX).
const max_attribute = 64 << 10;

/// User attributes, the access ACL and the SELinux label, as far as the filesystem keeps them
/// and we may set them (a rename would otherwise give the file its folder's default label).
/// False if one of them was lost.
fn copyAttributes(t: *const Target, to: linux.fd_t, faults: *const Faults) bool {
    const from = openRead(t.dir, t.name, false) catch return false;
    defer close(from);
    var list: [max_attribute]u8 = undefined;
    const rc = linux.flistxattr(from, &list, list.len);
    switch (linux.errno(rc)) {
        .SUCCESS => {},
        .OPNOTSUPP, .NOSYS => return true, // no file here has any
        else => return false,
    }
    var all = true;
    var value: [max_attribute]u8 = undefined;
    var names = std.mem.tokenizeScalar(u8, list[0..rc], 0);
    while (names.next()) |name| {
        // The label: often only the system may set it, and a new file has its folder's.
        const label = std.mem.eql(u8, name, "security.selinux");
        if (!label and !std.mem.startsWith(u8, name, "user.") and !std.mem.eql(u8, name, "system.posix_acl_access")) continue;
        const z: [*:0]const u8 = @ptrCast(name.ptr);
        const n = linux.fgetxattr(from, z, &value, value.len);
        switch (linux.errno(n)) {
            .SUCCESS => {},
            .NODATA => continue, // taken off meanwhile
            else => {
                if (!label) all = false;
                continue;
            },
        }
        const e = faults.attribute orelse linux.errno(linux.fsetxattr(to, z, &value, n, 0));
        if (e != .SUCCESS and !label) all = false;
    }
    return all;
}

test "skeleton: load, edit, save, reload the same bytes" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "a.md", .data = "\xEF\xBB\xBFhi\r\n" });
    const opened = try load(io, gpa, tmp.dir, "a.md");
    defer gpa.free(opened.bytes);
    var doc: Document = try .init(gpa, opened.bytes);
    defer doc.deinit();
    try doc.replace(.{ .start = 2, .end = 2 }, "!");
    _ = try save(io, gpa, tmp.dir, "a.md", &doc, opened.identity, .{});
    const back = try tmp.dir.readFileAlloc(io, "a.md", gpa, .limited(100));
    defer gpa.free(back);
    try std.testing.expectEqualStrings("\xEF\xBB\xBFhi!\r\n", back);
    try std.testing.expectError(error.ChangedOnDisk, save(io, gpa, tmp.dir, "a.md", &doc, opened.identity, .{}));
}
