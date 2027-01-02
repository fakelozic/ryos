//! Zip files and other archives. They come from anywhere, so they are read as pictures are: by libarchive, in a process
//! of its own that is shut in (`cage.zig`). It gets the open file, and out of it come only names and bytes. What those
//! may become is decided on this side (`unpack.zig`).

const std = @import("std");
const zui = @import("zui");
const cage = @import("cage.zig");
const fs = @import("shared").fs;
const helper = @import("helper.zig");
const list = @import("list.zig");
const Types = @import("types.zig").Types;

const Gpa = std.mem.Allocator;
const linux = std.os.linux;
const sys = zui.os.sys;
const cwd = linux.AT.FDCWD;

/// What Buzz is started with to be the reader.
pub const argument = "--read-archive";
/// The program that calls `serve` when it is started with `argument`: Buzz itself. Set once, at the start.
pub var program: [:0]const u8 = "";

/// More things in one archive than this are more than anybody looks through, and would eat the memory.
const most_things = 1_000_000;
const most_name = 32 << 10;
pub const most_password = 256;
/// No size was given.
const unknown = std.math.maxInt(u64);

// ── Which files are archives ──

pub const Sort = enum {
    no,
    /// It has files and folders in it.
    many,
    /// One file made smaller: "notes.txt.gz".
    one,
};

pub fn sortOf(kind: ?[]const u8) Sort {
    const k = kind orelse return .no;
    for ([_][]const u8{
        "application/zip",                   "application/x-7z-compressed",       "application/vnd.rar",               "application/x-rar",
        "application/x-tar",                 "application/x-compressed-tar",      "application/x-bzip-compressed-tar", "application/x-bzip2-compressed-tar",
        "application/x-xz-compressed-tar",   "application/x-zstd-compressed-tar", "application/x-lzma-compressed-tar", "application/x-lz4-compressed-tar",
        "application/x-lzip-compressed-tar", "application/x-tarz",
    }) |x| if (std.mem.eql(u8, k, x)) return .many;
    for ([_][]const u8{ "application/gzip", "application/x-bzip", "application/bzip2", "application/x-bzip2", "application/x-xz", "application/zstd", "application/x-lzma", "application/x-lz4" }) |x| if (std.mem.eql(u8, k, x)) return .one;
    return .no;
}

/// An archive, and a place in it: "" is its top.
pub const Spot = struct { file: []const u8, in: []const u8 };

/// Whether `path` leads into an archive: "…/release.zip/assets". Both parts are pieces of `path`.
pub fn split(types: *const Types, path: []const u8) ?Spot {
    var at = path;
    while (at.len > 1) {
        const z = std.posix.toPosixPath(at) catch return null;
        if (fs.infoAt(cwd, &z, 0)) |i| {
            if (!i.is(linux.S.IFREG) or sortOf(types.of(fs.baseName(at))) == .no) return null;
            return .{ .file = at, .in = std.mem.trim(u8, path[at.len..], "/") };
        } else |err| if (err != error.NotFound) return null;
        at = fs.parentPath(at) orelse return null;
    }
    return null;
}

/// What an archive is called without its ending: "release-1.4" for "release-1.4.tar.gz".
pub fn stem(name: []const u8) []const u8 {
    const s = name[0..fs.stemEnd(name)];
    return if (s.len == 0) name else s;
}

// ── What goes between the two processes ──

const What = enum(u32) { names, files };
const Ask = extern struct { what: What, sort: u32, wanted: u32, password_len: u32 = 0, password: [most_password]u8 = undefined };

pub const Kind = enum(u32) { folder, file, link, hard, special, end, damaged, password, secret, memory, _ };
const Head = extern struct { size: u64, mtime: i64, at: u64, kind: Kind, mode: u32, name: u32, link: u32 };

/// In place of how many bytes come next.
const broken_here = std.math.maxInt(u32);
const wrong_password = broken_here - 1;

// ── Buzz's side ──

/// One thing in an archive. Its words live until the next one is asked for.
pub const Thing = struct {
    kind: Kind,
    name: []const u8,
    link: []const u8,
    /// Null: it isn't said.
    size: ?u64,
    mtime: i64,
    mode: u32,
    /// How far in the archive this is, in its own bytes.
    at: u64,
};

pub const Reader = struct {
    gpa: Gpa,
    pipe: sys.fd_t,
    socket: sys.fd_t,
    process: sys.fd_t,
    /// Ends the wait.
    stop: *const std.atomic.Value(bool),
    buf: []u8,
    at: usize = 0,
    end: usize = 0,
    words: std.ArrayList(u8) = .empty,
    /// The one told last is a file whose bytes haven't all been taken.
    open: bool = false,
    /// How many bytes of it come before the next word on it.
    left: u32 = 0,

    pub const Options = struct {
        sort: Sort = .many,
        password: ?[]const u8 = null,
        /// Only these, with what is in them; empty: everything. Names alone come where `names`.
        wanted: []const []const u8 = &.{},
        names: bool = false,
    };

    pub fn init(gpa: Gpa, file: sys.fd_t, o: Options, stop: *const std.atomic.Value(bool)) fs.Error!Reader {
        return start(gpa, file, o, stop) catch |err| if (err == error.OutOfMemory) error.OutOfMemory else error.Failed;
    }
    fn start(gpa: Gpa, file: sys.fd_t, o: Options, stop: *const std.atomic.Value(bool)) !Reader {
        if (program.len == 0) return error.NoReader;
        const buf = try gpa.alloc(u8, 256 << 10);
        errdefer gpa.free(buf);
        var ends: [2]linux.fd_t = undefined;
        _ = try sys.check(linux.socketpair(linux.AF.UNIX, linux.SOCK.SEQPACKET | linux.SOCK.CLOEXEC, 0, &ends));
        defer sys.close(ends[1]);
        errdefer sys.close(ends[0]);
        var pipe: [2]linux.fd_t = undefined;
        _ = try sys.check(linux.pipe2(&pipe, .{ .CLOEXEC = true }));
        defer sys.close(pipe[1]);
        errdefer sys.close(pipe[0]);
        // More in one go, where it is allowed.
        _ = linux.fcntl(pipe[1], linux.F.SETPIPE_SZ, 1 << 20);
        const pid = try zui.os.spawn.spawn(program, &.{ "buzz", argument }, .{ .environ = .empty, .stdin = ends[1], .stdout = pipe[1], .stderr = 2 });
        const process = zui.os.spawn.exitFd(pid) catch |err| {
            zui.os.spawn.kill(pid);
            _ = zui.os.spawn.wait(pid) catch {};
            return err;
        };
        var r: Reader = .{ .gpa = gpa, .pipe = pipe[0], .socket = ends[0], .process = process, .stop = stop, .buf = buf };
        errdefer r.kill();
        var ask: Ask = .{ .what = if (o.names) .names else .files, .sort = @backingInt(o.sort), .wanted = @intCast(o.wanted.len) };
        defer std.crypto.secureZero(u8, &ask.password);
        if (o.password) |p| {
            if (p.len > ask.password.len) return error.Password;
            @memcpy(ask.password[0..p.len], p);
            ask.password_len = @intCast(p.len);
        }
        try helper.send(r.socket, std.mem.asBytes(&ask), file);
        for (o.wanted) |w| if (w.len > most_name or linux.errno(linux.sendto(r.socket, w.ptr, w.len, linux.MSG.NOSIGNAL, null, 0)) != .SUCCESS) return error.Failed;
        return r;
    }
    pub fn deinit(r: *Reader) void {
        r.kill();
        sys.close(r.socket);
        sys.close(r.pipe);
        r.words.deinit(r.gpa);
        r.gpa.free(r.buf);
    }
    fn kill(r: *Reader) void {
        _ = linux.pidfd_send_signal(r.process, .KILL, null, 0);
        var info: linux.siginfo_t = undefined;
        while (linux.errno(linux.waitid(.PIDFD, r.process, &info, linux.W.EXITED, null)) == .INTR) {}
        sys.close(r.process);
    }

    /// The next thing; null after the last. A failure is of the whole archive.
    pub fn next(r: *Reader) fs.Error!?Thing {
        while (r.open) _ = r.data() catch |err| switch (err) {
            // Only that file.
            error.Damaged, error.Password => {},
            else => return err,
        };
        var head: Head = undefined;
        try r.take(std.mem.asBytes(&head));
        switch (head.kind) {
            .folder, .file, .link, .hard, .special => {},
            .end => return null,
            .password => return error.Password,
            .secret => return error.Secret,
            .memory => return error.OutOfMemory,
            else => return error.Damaged,
        }
        if (head.name > most_name or head.link > most_name) return error.Damaged;
        r.words.clearRetainingCapacity();
        try r.words.resize(r.gpa, head.name + head.link);
        try r.take(r.words.items);
        r.open = head.kind == .file;
        return .{
            .kind = head.kind,
            .name = r.words.items[0..head.name],
            .link = r.words.items[head.name..],
            .size = if (head.size == unknown) null else head.size,
            .mtime = head.mtime,
            .mode = head.mode,
            .at = head.at,
        };
    }
    /// The next bytes of the file told last, good until anything else is asked; empty after the last of them.
    pub fn data(r: *Reader) fs.Error![]const u8 {
        if (!r.open) return "";
        if (r.left == 0) {
            var n: u32 = undefined;
            try r.take(std.mem.asBytes(&n));
            if (n == 0 or n >= wrong_password) r.open = false;
            if (n == wrong_password) return error.Password;
            if (n == broken_here) return error.Damaged;
            if (n == 0) return "";
            r.left = n;
        }
        if (r.at == r.end) try r.fill();
        const n = @min(r.left, r.end - r.at);
        defer r.at += n;
        r.left -= @intCast(n);
        return r.buf[r.at..][0..n];
    }
    fn take(r: *Reader, out: []u8) fs.Error!void {
        var n: usize = 0;
        while (n < out.len) {
            if (r.at == r.end) try r.fill();
            const more = @min(out.len - n, r.end - r.at);
            @memcpy(out[n..][0..more], r.buf[r.at..][0..more]);
            r.at += more;
            n += more;
        }
    }
    fn fill(r: *Reader) fs.Error!void {
        while (true) {
            if (r.stop.load(.monotonic)) return error.Stopped;
            var fds = [_]linux.pollfd{.{ .fd = r.pipe, .events = linux.POLL.IN, .revents = 0 }};
            sys.poll(&fds, 100 * std.time.ns_per_ms) catch return error.Failed;
            if (fds[0].revents != 0) break;
        }
        const n = try fs.ok(linux.read(r.pipe, r.buf.ptr, r.buf.len));
        // It crashed over what it read, or was ended for it.
        if (n == 0) return error.Damaged;
        r.at = 0;
        r.end = n;
    }
};

/// `name` as a path below a folder, whatever the archive says: no way up, nothing twice, no root. Null: it can't be one.
pub fn clean(a: Gpa, name: []const u8) error{OutOfMemory}!?[]const u8 {
    if (std.mem.findScalar(u8, name, 0) != null) return null;
    var out: std.ArrayList(u8) = .empty;
    var parts = std.mem.tokenizeScalar(u8, name, '/');
    while (parts.next()) |p| {
        if (std.mem.eql(u8, p, ".")) continue;
        if (std.mem.eql(u8, p, "..")) return null;
        if (out.items.len > 0) try out.append(a, '/');
        try out.appendSlice(a, p);
    }
    return if (out.items.len == 0) null else out.items;
}

/// What is in an archive, read once and kept while it is shown.
pub const Index = struct {
    /// Not the window's: a thread may end after it.
    const gpa = std.heap.smp_allocator;

    refs: std.atomic.Value(u32) = .init(1),
    arena: std.heap.ArenaAllocator,
    path: [:0]const u8,
    mtime: i64 = 0,
    size: u64 = 0,
    ino: u64 = 0,
    entries: []const Entry = &.{},

    pub const Entry = struct { name: []const u8, folder: bool, link: bool, size: u64, mtime: i64 };

    /// Reads the archive at `path`. Whoever gets it calls `release`.
    pub fn load(path: []const u8, sort: Sort, stop: *const std.atomic.Value(bool)) fs.Error!*Index {
        const x = try gpa.create(Index);
        x.* = .{ .arena = .init(gpa), .path = "" };
        errdefer x.release();
        const a = x.arena.allocator();
        x.path = try a.dupeSentinel(u8, path, 0);
        const fd: linux.fd_t = @intCast(try fs.ok(linux.open(x.path, .{ .CLOEXEC = true, .NOCTTY = true }, 0)));
        defer fs.close(fd);
        const i = try fs.infoAt(fd, "", linux.AT.EMPTY_PATH);
        x.mtime = i.mtime.sec;
        x.size = i.size;
        x.ino = i.ino;
        var r: Reader = try .init(gpa, fd, .{ .sort = sort, .names = true }, stop);
        defer r.deinit();
        var out: std.ArrayList(Entry) = .empty;
        defer out.deinit(gpa);
        while (try r.next()) |t| {
            if (out.items.len == most_things) return error.TooBig;
            const name = if (sort == .one) try a.dupe(u8, stem(fs.baseName(path))) else try clean(a, t.name) orelse continue;
            try out.append(gpa, .{ .name = name, .folder = t.kind == .folder, .link = t.kind == .link, .size = t.size orelse 0, .mtime = t.mtime });
        }
        x.entries = try a.dupe(Entry, out.items);
        return x;
    }
    pub fn hold(x: *Index) *Index {
        _ = x.refs.fetchAdd(1, .monotonic);
        return x;
    }
    pub fn release(x: *Index) void {
        if (x.refs.fetchSub(1, .acq_rel) > 1) return;
        x.arena.deinit();
        gpa.destroy(x);
    }
    /// Whether the file is still the one that was read.
    pub fn fresh(x: *const Index) bool {
        const i = fs.infoAt(cwd, x.path, 0) catch return false;
        return i.mtime.sec == x.mtime and i.size == x.size and i.ino == x.ino;
    }

    /// The part of `name` below the folder `in`.
    fn below(name: []const u8, in: []const u8) ?[]const u8 {
        if (in.len == 0) return name;
        const rest = std.mem.cutPrefix(u8, name, in) orelse return null;
        return if (rest.len > 1 and rest[0] == '/') rest[1..] else null;
    }
    /// The folder `in` of it, as a folder of the disk is read.
    pub fn listing(x: *const Index, to: Gpa, types: *const Types, in: []const u8) !list.Listing {
        var l: list.Listing = .{ .arena = .init(to), .path = "", .mtime = x.mtime };
        errdefer l.arena.deinit();
        const a = l.arena.allocator();
        l.path = if (in.len == 0) try a.dupe(u8, x.path) else try a.print("{s}/{s}", .{ x.path, in });
        var items: std.ArrayList(list.Item) = .empty;
        var known: std.StringHashMapUnmanaged(usize) = .empty;
        var counted: std.StringHashMapUnmanaged(void) = .empty;
        var there = in.len == 0;
        for (x.entries) |*e| {
            if (std.mem.eql(u8, e.name, in) and e.folder) there = true;
            const rest = below(e.name, in) orelse continue;
            there = true;
            const end = std.mem.findScalar(u8, rest, '/') orelse rest.len;
            const deeper = end < rest.len;
            const got = try known.getOrPut(a, rest[0..end]);
            if (!got.found_existing) {
                got.value_ptr.* = items.items.len;
                const name = try a.dupeSentinel(u8, rest[0..end], 0);
                try items.append(a, .{ .name = name, .shown = try list.showable(a, name), .folder = false, .link = false, .plain = false, .runs = false, .size = 0, .when = 0, .mtime = 0, .kind = types.of(name) });
            }
            const i = &items.items[got.value_ptr.*];
            // Some archives name only the files, and their folders by the way.
            if (deeper) {
                i.folder = true;
                const next = std.mem.findScalarPos(u8, rest, end + 1, '/') orelse rest.len;
                if (!(try counted.getOrPut(a, rest[0..next])).found_existing) i.inside = (i.inside orelse 0) + 1;
                if (i.mtime == 0) i.mtime = e.mtime;
            } else {
                i.folder = i.folder or e.folder;
                i.link = e.link;
                i.size = if (e.folder) 0 else e.size;
                i.mtime = e.mtime;
                if (e.folder and i.inside == null) i.inside = 0;
            }
            i.when = i.mtime;
        }
        if (!there) l.err = error.NotFound;
        l.items = items.items;
        return l;
    }
    /// How many bytes `picks` unpack to.
    pub fn weigh(x: *const Index, picks: []const []const u8) u64 {
        var sum: u64 = 0;
        for (x.entries) |*e| if (wants(picks, e.name)) {
            sum +|= e.size;
        };
        return sum;
    }
};

/// Whether `name` is one of `picks`, or in one. Without any, everything is.
pub fn wants(picks: []const []const u8, name: []const u8) bool {
    if (picks.len == 0) return true;
    for (picks) |p| if (fs.isIn(name, p)) return true;
    return false;
}

// ── The reader's side ──

const lib = zui.os.load.Library(struct {
    archive_read_new: *const fn () callconv(.c) ?*anyopaque,
    archive_read_support_filter_all: *const fn (*anyopaque) callconv(.c) c_int,
    archive_read_support_format_zip: *const fn (*anyopaque) callconv(.c) c_int,
    archive_read_support_format_tar: *const fn (*anyopaque) callconv(.c) c_int,
    archive_read_support_format_7zip: *const fn (*anyopaque) callconv(.c) c_int,
    archive_read_support_format_rar: *const fn (*anyopaque) callconv(.c) c_int,
    archive_read_support_format_rar5: *const fn (*anyopaque) callconv(.c) c_int,
    archive_read_support_format_raw: *const fn (*anyopaque) callconv(.c) c_int,
    archive_read_add_passphrase: *const fn (*anyopaque, [*:0]const u8) callconv(.c) c_int,
    archive_read_open_fd: *const fn (*anyopaque, c_int, usize) callconv(.c) c_int,
    archive_read_next_header: *const fn (*anyopaque, *?*anyopaque) callconv(.c) c_int,
    archive_read_data: *const fn (*anyopaque, [*]u8, usize) callconv(.c) isize,
    archive_read_has_encrypted_entries: *const fn (*anyopaque) callconv(.c) c_int,
    archive_filter_bytes: *const fn (*anyopaque, c_int) callconv(.c) i64,
    archive_errno: *const fn (*anyopaque) callconv(.c) c_int,
    archive_error_string: *const fn (*anyopaque) callconv(.c) ?[*:0]const u8,
    archive_entry_pathname_utf8: *const fn (*anyopaque) callconv(.c) ?[*:0]const u8,
    archive_entry_pathname: *const fn (*anyopaque) callconv(.c) ?[*:0]const u8,
    archive_entry_symlink_utf8: *const fn (*anyopaque) callconv(.c) ?[*:0]const u8,
    archive_entry_symlink: *const fn (*anyopaque) callconv(.c) ?[*:0]const u8,
    archive_entry_hardlink_utf8: *const fn (*anyopaque) callconv(.c) ?[*:0]const u8,
    archive_entry_hardlink: *const fn (*anyopaque) callconv(.c) ?[*:0]const u8,
    archive_entry_filetype: *const fn (*anyopaque) callconv(.c) c_uint,
    archive_entry_perm: *const fn (*anyopaque) callconv(.c) c_uint,
    archive_entry_size: *const fn (*anyopaque) callconv(.c) i64,
    archive_entry_size_is_set: *const fn (*anyopaque) callconv(.c) c_int,
    archive_entry_mtime: *const fn (*anyopaque) callconv(.c) c_long,
    archive_entry_is_data_encrypted: *const fn (*anyopaque) callconv(.c) c_int,
}, "libarchive.so.13");

/// libarchive goes by the language of the process for names, and only in UTF-8 can it say all of them. True: it is now,
/// for this thread.
pub fn inUtf8() bool {
    const c = struct {
        extern "c" fn newlocale(mask: c_int, name: [*:0]const u8, base: ?*anyopaque) ?*anyopaque;
        extern "c" fn uselocale(new: ?*anyopaque) ?*anyopaque;
    };
    // LC_CTYPE_MASK
    return c.uselocale(c.newlocale(1, "C.UTF-8", null) orelse return false) != null;
}

/// What the process does: reads the one archive it is given, and ends.
pub fn serve() noreturn {
    tell() catch linux.exit_group(1);
    linux.exit_group(0);
}

const retry = -10;
const warn = -20;

fn put(bytes: []const u8) !void {
    try sys.writeAll(1, bytes);
}
fn putHead(head: Head, name: []const u8, link: []const u8) !void {
    try put(std.mem.asBytes(&head));
    try put(name);
    try put(link);
}

fn tell() !void {
    const gpa = std.heap.c_allocator;
    // Large files are packed with as much as 1.5 GB in view.
    try cage.lock("buzz-archive", 3 << 30);
    var ask: Ask = undefined;
    const file = try helper.receive(0, std.mem.asBytes(&ask)) orelse return;
    const wanted = try gpa.alloc([]const u8, ask.wanted);
    for (wanted) |*w| {
        const buf = try gpa.alloc(u8, most_name);
        w.* = buf[0..try sys.read(0, buf)];
    }
    const api = try lib.get();
    _ = inUtf8();
    const x = api.archive_read_new() orelse return error.OutOfMemory;
    _ = api.archive_read_support_filter_all(x);
    if (ask.sort == @backingInt(Sort.one)) {
        _ = api.archive_read_support_format_raw(x);
    } else {
        _ = api.archive_read_support_format_zip(x);
        _ = api.archive_read_support_format_tar(x);
        _ = api.archive_read_support_format_7zip(x);
        _ = api.archive_read_support_format_rar(x);
        _ = api.archive_read_support_format_rar5(x);
    }
    const password = ask.password_len > 0;
    if (password) {
        var z: [most_password + 1]u8 = @splat(0);
        const n = @min(ask.password_len, most_password);
        @memcpy(z[0..n], ask.password[0..n]);
        _ = api.archive_read_add_passphrase(x, z[0..n :0]);
    }
    const nothing: Head = .{ .size = 0, .mtime = 0, .at = 0, .kind = .end, .mode = 0, .name = 0, .link = 0 };
    const failed = struct {
        fn failed(l: @TypeOf(api), h: *anyopaque) Kind {
            const why = std.mem.span(l.archive_error_string(h) orelse "");
            if (std.mem.find(u8, why, "passphrase") != null) return .password;
            if (l.archive_read_has_encrypted_entries(h) == 1 or std.mem.find(u8, why, "ncrypt") != null) return .secret;
            return if (l.archive_errno(h) == @backingInt(linux.E.NOMEM)) .memory else .damaged;
        }
    }.failed;
    var last = nothing;
    if (api.archive_read_open_fd(x, file, 256 << 10) < warn) {
        last.kind = failed(api, x);
        return putHead(last, "", "");
    }
    const buf = try gpa.alloc(u8, 256 << 10);
    while (true) {
        var entry: ?*anyopaque = null;
        const rc = api.archive_read_next_header(x, &entry);
        if (rc == 1) break;
        if (rc == retry) continue;
        if (rc < warn) {
            last.kind = failed(api, x);
            return putHead(last, "", "");
        }
        const e = entry.?;
        const text = struct {
            fn text(nice: ?[*:0]const u8, raw: ?[*:0]const u8) []const u8 {
                const s = std.mem.span(nice orelse raw orelse return "");
                return if (s.len > most_name) "" else s;
            }
        }.text;
        const name = text(api.archive_entry_pathname_utf8(e), api.archive_entry_pathname(e));
        if (!wants(wanted, std.mem.trim(u8, std.mem.cutPrefix(u8, name, "./") orelse name, "/"))) continue;
        const hard = text(api.archive_entry_hardlink_utf8(e), api.archive_entry_hardlink(e));
        const kind: Kind = if (hard.len > 0) .hard else switch (api.archive_entry_filetype(e)) {
            linux.S.IFREG, 0 => .file,
            linux.S.IFDIR => .folder,
            linux.S.IFLNK => .link,
            else => .special,
        };
        const link = if (kind == .hard) hard else if (kind == .link) text(api.archive_entry_symlink_utf8(e), api.archive_entry_symlink(e)) else "";
        try putHead(.{
            .size = if (api.archive_entry_size_is_set(e) != 0) @intCast(@max(0, api.archive_entry_size(e))) else unknown,
            .mtime = api.archive_entry_mtime(e),
            .at = @intCast(@max(0, api.archive_filter_bytes(x, -1))),
            .kind = kind,
            .mode = api.archive_entry_perm(e),
            .name = @intCast(name.len),
            .link = @intCast(link.len),
        }, name, link);
        if (kind != .file) continue;
        var over: u32 = 0;
        if (ask.what == .files) {
            if (!password and api.archive_entry_is_data_encrypted(e) != 0) over = wrong_password else while (true) {
                const n = api.archive_read_data(x, buf.ptr, buf.len);
                if (n == 0) break;
                if (n == retry) continue;
                if (n < 0) {
                    over = if (failed(api, x) == .password) wrong_password else broken_here;
                    break;
                }
                try put(std.mem.asBytes(&@as(u32, @intCast(n))));
                try put(buf[0..@intCast(n)]);
            }
        }
        try put(std.mem.asBytes(&over));
    }
    try putHead(last, "", "");
}
