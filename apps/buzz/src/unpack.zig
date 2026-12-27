//! Takes files out of an archive, and puts files into a new one.
//!
//! What an archive says is a wish, not an order: its names stay below the folder they are to go to, nothing goes through a
//! link that came out of it, nothing gets rights of its own, and nothing that is there is written over.

const std = @import("std");
const zui = @import("zui");
const archive = @import("archive.zig");
const fs = @import("shared").fs;

const Gpa = std.mem.Allocator;
const linux = std.os.linux;
const sys = zui.os.sys;
const cwd = linux.AT.FDCWD;

pub const From = struct {
    file: [:0]const u8,
    sort: archive.Sort,
    /// These, with what is in them, each without the folders above it; empty: everything.
    picks: []const []const u8 = &.{},
    password: ?[]const u8 = null,
    /// How many bytes come out, where that is known: then they are what is counted, else how far in the archive it is.
    bytes: ?u64 = null,
};

/// Puts all of it into the folder `to`, which is empty and nobody else's.
pub fn extract(gpa: Gpa, w: *fs.Work, from: From, to: linux.fd_t) fs.Error!void {
    const p = w.progress;
    const fd: linux.fd_t = @intCast(try fs.ok(linux.open(from.file, .{ .CLOEXEC = true, .NOCTTY = true }, 0)));
    defer fs.close(fd);
    const all = try fs.infoAt(fd, "", linux.AT.EMPTY_PATH);
    if (!all.is(linux.S.IFREG)) return error.Special;
    p.total.store(from.bytes orelse all.size, .monotonic);
    const one = from.sort == .one;
    var r: archive.Reader = try .init(gpa, fd, .{ .sort = from.sort, .password = from.password, .wanted = if (one) &.{} else from.picks }, &p.stop);
    defer r.deinit();
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    // A folder is as old as it was only once all is in it.
    const Folder = struct { name: [:0]const u8, mtime: i64, mode: u32 };
    var folders: std.ArrayList(Folder) = .empty;
    var damaged = false;
    while (r.next() catch |err| end: {
        // What came out before is whole, and more than they would have otherwise.
        if (err != error.Damaged) return err;
        if (!damaged) w.trouble.add(from.file, err);
        break :end null;
    }) |t| {
        try p.check();
        const full = if (one) archive.stem(fs.baseName(from.file)) else try archive.clean(a, t.name) orelse {
            // "./" stands for the whole.
            if (std.mem.trim(u8, t.name, "./").len > 0) w.trouble.add(t.name, error.BadName);
            continue;
        };
        const name = try a.dupeSentinel(u8, if (one) full else short(from.picks, full) orelse continue, 0);
        if (from.bytes == null) p.done.store(@min(t.at, all.size), .monotonic);
        const went: fs.Error!void = switch (t.kind) {
            .folder => blk: {
                try folders.append(a, .{ .name = name, .mtime = t.mtime, .mode = t.mode });
                const d = makeFolders(to, name) catch |err| break :blk err;
                fs.close(d);
            },
            .file => file(&r, w, from.bytes != null, to, name, &t),
            .link => link(a, to, name, t.link),
            .hard => blk: {
                const was = try archive.clean(a, t.link) orelse break :blk error.BadName;
                break :blk hard(to, name, try a.dupeSentinel(u8, short(from.picks, was) orelse break :blk error.NotFound, 0));
            },
            else => error.Special,
        };
        went catch |err| {
            if (fs.Work.ends(err) or err == error.Password) return err;
            damaged = damaged or err == error.Damaged;
            w.trouble.add(name, err);
        };
    }
    var i = folders.items.len;
    while (i > 0) {
        i -= 1;
        const f = folders.items[i];
        const d = openIn(to, f.name) catch continue;
        defer fs.close(d);
        if (f.mode != 0) _ = linux.fchmod(d, f.mode & 0o777 | 0o700);
        age(d, f.mtime);
    }
}

/// `name` from the last folder on that all of its pick has in common: "assets/x" for "release/assets/x" where
/// "release/assets" was picked.
fn short(picks: []const []const u8, name: []const u8) ?[]const u8 {
    if (picks.len == 0) return name;
    for (picks) |p| if (fs.isIn(name, p)) return name[if (std.mem.findScalarLast(u8, p, '/')) |i| i + 1 else 0..];
    return null;
}

/// The folder `name` below `to`, made if need be. Links on the way are never followed: they came out of the archive.
fn makeFolders(to: linux.fd_t, name: []const u8) fs.Error!linux.fd_t {
    var at = try fs.openDir(to, ".", false);
    errdefer fs.close(at);
    var parts = std.mem.tokenizeScalar(u8, name, '/');
    while (parts.next()) |part| {
        const z = std.posix.toPosixPath(part) catch return error.BadName;
        _ = fs.ok(linux.mkdirat(at, &z, 0o755)) catch |err| if (err != error.Exists) return err;
        const next = try fs.openDir(at, &z, false);
        fs.close(at);
        at = next;
    }
    return at;
}
fn openIn(to: linux.fd_t, name: []const u8) fs.Error!linux.fd_t {
    var at = try fs.openDir(to, ".", false);
    errdefer fs.close(at);
    var parts = std.mem.tokenizeScalar(u8, name, '/');
    while (parts.next()) |part| {
        const z = std.posix.toPosixPath(part) catch return error.BadName;
        const next = try fs.openDir(at, &z, false);
        fs.close(at);
        at = next;
    }
    return at;
}
fn above(name: []const u8) []const u8 {
    return name[0 .. std.mem.findScalarLast(u8, name, '/') orelse 0];
}
fn age(fd: linux.fd_t, mtime: i64) void {
    if (mtime <= 0) return;
    const t: linux.timespec = .{ .sec = @intCast(mtime), .nsec = 0 };
    _ = linux.futimens(fd, &.{ t, t });
}

fn file(r: *archive.Reader, w: *fs.Work, count: bool, to: linux.fd_t, name: [:0]const u8, t: *const archive.Thing) fs.Error!void {
    const dir = try makeFolders(to, above(name));
    defer fs.close(dir);
    const last = name[name.len - fs.baseName(name).len ..];
    const mtime = t.mtime;
    const mode = t.mode;
    // An archive may have one name twice: the later one counts, as everywhere.
    _ = linux.unlinkat(dir, last, 0);
    const out: linux.fd_t = @intCast(try fs.ok(linux.openat(dir, last, .{ .ACCMODE = .WRONLY, .CREAT = true, .EXCL = true, .NOFOLLOW = true, .CLOEXEC = true }, 0o600)));
    defer fs.close(out);
    errdefer _ = linux.unlinkat(dir, last, 0);
    while (true) {
        const bytes = try r.data();
        if (bytes.len == 0) break;
        try w.progress.check();
        var n: usize = 0;
        while (n < bytes.len) n += try fs.ok(linux.write(out, bytes[n..].ptr, bytes.len - n));
        if (count) _ = w.progress.done.fetchAdd(bytes.len, .monotonic);
    }
    // Some were packed where nothing is known of rights.
    _ = linux.fchmod(out, if (mode & 0o777 == 0) 0o644 else mode & 0o777 | 0o600);
    age(out, mtime);
}
fn link(a: Gpa, to: linux.fd_t, name: [:0]const u8, target: []const u8) fs.Error!void {
    if (target.len == 0 or std.mem.findScalar(u8, target, 0) != null) return error.BadName;
    const dir = try makeFolders(to, above(name));
    defer fs.close(dir);
    const last = name[name.len - fs.baseName(name).len ..];
    _ = linux.unlinkat(dir, last, 0);
    _ = try fs.ok(linux.symlinkat(try a.dupeSentinel(u8, target, 0), dir, last));
}
/// One more name for a file that came out before.
fn hard(to: linux.fd_t, name: [:0]const u8, was: [:0]const u8) fs.Error!void {
    const from = try openIn(to, above(was));
    defer fs.close(from);
    const dir = try makeFolders(to, above(name));
    defer fs.close(dir);
    _ = try fs.ok(linux.linkat(from, was[was.len - fs.baseName(was).len ..], dir, name[name.len - fs.baseName(name).len ..], 0));
}

// ── Making one ──

const Api = struct {
    archive_write_new: *const fn () callconv(.c) ?*anyopaque,
    archive_write_set_format_zip: *const fn (*anyopaque) callconv(.c) c_int,
    archive_write_set_bytes_in_last_block: *const fn (*anyopaque, c_int) callconv(.c) c_int,
    archive_write_open_fd: *const fn (*anyopaque, c_int) callconv(.c) c_int,
    archive_write_header: *const fn (*anyopaque, *anyopaque) callconv(.c) c_int,
    archive_write_data: *const fn (*anyopaque, [*]const u8, usize) callconv(.c) isize,
    archive_write_finish_entry: *const fn (*anyopaque) callconv(.c) c_int,
    archive_write_close: *const fn (*anyopaque) callconv(.c) c_int,
    archive_write_free: *const fn (*anyopaque) callconv(.c) c_int,
    archive_errno: *const fn (*anyopaque) callconv(.c) c_int,
    archive_entry_new: *const fn () callconv(.c) ?*anyopaque,
    archive_entry_clear: *const fn (*anyopaque) callconv(.c) *anyopaque,
    archive_entry_free: *const fn (*anyopaque) callconv(.c) void,
    archive_entry_set_pathname: *const fn (*anyopaque, [*:0]const u8) callconv(.c) void,
    archive_entry_set_symlink: *const fn (*anyopaque, [*:0]const u8) callconv(.c) void,
    archive_entry_set_size: *const fn (*anyopaque, i64) callconv(.c) void,
    archive_entry_set_filetype: *const fn (*anyopaque, c_uint) callconv(.c) void,
    archive_entry_set_perm: *const fn (*anyopaque, c_uint) callconv(.c) void,
    archive_entry_set_mtime: *const fn (*anyopaque, c_long, c_long) callconv(.c) void,
};
const lib = zui.os.load.Library(Api, "libarchive.so.13");

/// Packs what is at `paths` into a zip file, written to `out`. What can't be read is noted and left out.
pub fn pack(gpa: Gpa, w: *fs.Work, paths: []const [:0]const u8, out: linux.fd_t) fs.Error!void {
    const api = lib.get() catch return error.Failed;
    _ = archive.inUtf8();
    const x = api.archive_write_new() orelse return error.OutOfMemory;
    defer _ = api.archive_write_free(x);
    _ = api.archive_write_set_format_zip(x);
    _ = api.archive_write_set_bytes_in_last_block(x, 1);
    const entry = api.archive_entry_new() orelse return error.OutOfMemory;
    defer api.archive_entry_free(entry);
    if (api.archive_write_open_fd(x, out) != 0) return error.Failed;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var k: Packer = .{ .api = api, .x = x, .entry = entry, .w = w };
    for (paths) |p| {
        const dir = fs.openDir(cwd, try arena.allocator().dupeSentinel(u8, fs.parentPath(p) orelse return error.Denied, 0), true) catch |err| {
            w.trouble.add(p, err);
            continue;
        };
        defer fs.close(dir);
        const name = try arena.allocator().dupeSentinel(u8, fs.baseName(p), 0);
        try k.add(arena.allocator(), dir, name, name);
    }
    if (api.archive_write_close(x) != 0) return k.failed();
}
const Packer = struct {
    api: *const Api,
    x: *anyopaque,
    entry: *anyopaque,
    w: *fs.Work,

    /// The disk is full, or something as bad.
    fn failed(k: *Packer) fs.Error {
        return switch (k.api.archive_errno(k.x)) {
            @backingInt(linux.E.NOSPC), @backingInt(linux.E.DQUOT) => error.NoRoom,
            @backingInt(linux.E.NOMEM) => error.OutOfMemory,
            else => error.Failed,
        };
    }
    /// An error ends it all; what is wrong with one file is only noted.
    fn add(k: *Packer, a: Gpa, dir: linux.fd_t, name: [:0]const u8, called: []const u8) fs.Error!void {
        try k.w.progress.check();
        const i = fs.info(dir, name) catch |err| return k.w.trouble.add(name, err);
        const api = k.api;
        _ = api.archive_entry_clear(k.entry);
        api.archive_entry_set_perm(k.entry, i.mode & 0o777);
        api.archive_entry_set_mtime(k.entry, @intCast(i.mtime.sec), i.mtime.nsec);
        api.archive_entry_set_filetype(k.entry, i.mode & linux.S.IFMT);
        switch (i.mode & linux.S.IFMT) {
            linux.S.IFDIR => {
                api.archive_entry_set_pathname(k.entry, try a.printSentinel("{s}/", .{called}, 0));
                try k.head();
                const in = fs.openDir(dir, name, false) catch |err| return k.w.trouble.add(name, err);
                defer fs.close(in);
                var names: fs.Names = .{ .fd = in };
                while (names.next() catch null) |e| {
                    const inner = try a.dupeSentinel(u8, e.name, 0);
                    try k.add(a, in, inner, try a.print("{s}/{s}", .{ called, inner }));
                }
            },
            linux.S.IFLNK => {
                var target: [linux.PATH_MAX]u8 = undefined;
                const n = fs.ok(linux.readlinkat(dir, name, &target, target.len - 1)) catch |err| return k.w.trouble.add(name, err);
                target[n] = 0;
                api.archive_entry_set_pathname(k.entry, try a.dupeSentinel(u8, called, 0));
                api.archive_entry_set_symlink(k.entry, target[0..n :0]);
                try k.head();
            },
            linux.S.IFREG => {
                const in: linux.fd_t = @intCast(fs.ok(linux.openat(dir, name, .{ .CLOEXEC = true, .NOFOLLOW = true, .NOCTTY = true, .NONBLOCK = true }, 0)) catch |err| return k.w.trouble.add(name, err));
                defer fs.close(in);
                api.archive_entry_set_pathname(k.entry, try a.dupeSentinel(u8, called, 0));
                api.archive_entry_set_size(k.entry, @intCast(i.size));
                try k.head();
                var done: u64 = 0;
                while (done < i.size) {
                    try k.w.progress.check();
                    const n = fs.ok(linux.read(in, k.w.buffer.ptr, @min(k.w.buffer.len, i.size - done))) catch |err| {
                        k.w.trouble.add(name, err);
                        break;
                    };
                    if (n == 0) {
                        k.w.trouble.add(name, error.Changed);
                        break;
                    }
                    if (api.archive_write_data(k.x, k.w.buffer.ptr, n) != n) return k.failed();
                    done += n;
                    _ = k.w.progress.done.fetchAdd(n, .monotonic);
                }
                if (api.archive_write_finish_entry(k.x) < -20) return k.failed();
            },
            else => k.w.trouble.add(name, error.Special),
        }
    }
    fn head(k: *Packer) fs.Error!void {
        if (k.api.archive_write_header(k.x, k.entry) < -20) return k.failed();
    }
};
