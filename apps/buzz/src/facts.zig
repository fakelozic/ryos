//! What the Details window knows of a file, a folder or several of them. What the disk says at once
//! is there from the start (`look`); what takes longer comes from threads: `more`, `walk`, `sum`.
//! Nothing here draws.

const std = @import("std");
const zui = @import("zui");
const apps_mod = @import("apps.zig");
const details = @import("details.zig");
const exif = @import("exif.zig");
const fs = @import("shared").fs;
const list = @import("list.zig");
const trash_mod = @import("shared").trash;
const Types = @import("types.zig").Types;
const far = @import("away.zig").far;

const sys = zui.os.sys;
const spawn = zui.os.spawn;
const linux = std.os.linux;
const Gpa = std.mem.Allocator;

/// What `statx` says of one path.
pub const One = struct {
    path: [:0]const u8,
    mode: u16,
    uid: u32,
    gid: u32,
    size: u64,
    /// What it takes on the disk.
    blocks: u64,
    ino: u64,
    links: u32,
    mount: u64,
    created: ?i64,
    modified: i64,
    changed: i64,

    pub fn at(path: [:0]const u8, follow: bool) fs.Error!One {
        var s: linux.Statx = undefined;
        const want: linux.STATX = .{ .TYPE = true, .MODE = true, .SIZE = true, .MTIME = true, .CTIME = true, .BTIME = true, .INO = true, .UID = true, .GID = true, .NLINK = true, .BLOCKS = true, .MNT_ID = true };
        _ = try fs.ok(linux.statx(linux.AT.FDCWD, path, if (follow) 0 else linux.AT.SYMLINK_NOFOLLOW, want, &s));
        return .{
            .path = path,
            .mode = s.mode,
            .uid = s.uid,
            .gid = s.gid,
            .size = s.size,
            .blocks = s.blocks * 512,
            .ino = s.ino,
            .links = s.nlink,
            .mount = s.mnt_id,
            .created = if (s.mask.BTIME) s.btime.sec else null,
            .modified = s.mtime.sec,
            .changed = s.ctime.sec,
        };
    }
    pub fn is(o: *const One, kind: u32) bool {
        return o.mode & linux.S.IFMT == kind;
    }
};

pub const Kind = enum { file, folder, link, many };

pub const Pair = struct { []const u8, []const u8 };

/// Kinds of files that take up space in a folder.
pub const Sort = enum {
    images,
    videos,
    music,
    pictures,
    archives,
    documents,
    programs,
    other,

    pub fn words(s: Sort) []const u8 {
        return switch (s) {
            .images => "Disc images",
            .videos => "Videos",
            .music => "Music",
            .pictures => "Pictures",
            .archives => "Archives",
            .documents => "Documents",
            .programs => "Programs",
            .other => "Everything else",
        };
    }
    pub fn of(mime: ?[]const u8) Sort {
        const m = mime orelse return .other;
        const starts = std.mem.startsWith;
        if (starts(u8, m, "video/")) return .videos;
        if (starts(u8, m, "audio/")) return .music;
        if (starts(u8, m, "image/")) return .pictures;
        if (starts(u8, m, "text/")) return .documents;
        const Words = struct { Sort, []const []const u8 };
        for ([_]Words{
            .{ .images, &.{ "iso9660", "cd-image", "efi.iso", "disk-image", "qemu-disk", "virtualbox", "x-iso" } },
            .{ .programs, &.{ "x-executable", "x-sharedlib", "appimage", "x-rpm", "debian", "x-msdownload", "portable-executable", "flatpak", "android.package" } },
            .{ .documents, &.{ "pdf", "msword", "opendocument", "openxmlformats", "ms-excel", "ms-powerpoint", "epub", "rtf" } },
            .{ .archives, &.{ "zip", "x-tar", "compressed", "x-7z", "rar", "x-xz", "x-bzip", "zstd", "x-lzma", "x-cpio", "x-archive", "java-archive" } },
        }) |w| for (w[1]) |x| if (std.mem.find(u8, m, x) != null) return w[0];
        return .other;
    }
};

/// What a folder holds. The walking thread adds to it while the window reads it.
pub const Weight = struct {
    size: u64 = 0,
    blocks: u64 = 0,
    files: u64 = 0,
    folders: u64 = 0,
    /// Folders that couldn't be looked into.
    shut: u64 = 0,
    by: [@typeInfo(Sort).@"enum".field_names.len]u64 = @splat(0),
    whole: bool = false,

    pub const Part = struct { sort: Sort, size: u64 };
    /// The three kinds that take the most, and all the rest.
    pub fn parts(w: *const Weight, out: *[4]Part) []const Part {
        var by = w.by;
        var left = w.size;
        var n: usize = 0;
        while (n < 3) : (n += 1) {
            var best: usize = 0;
            for (by[0..@backingInt(Sort.other)], 0..) |b, i| if (b > by[best]) {
                best = i;
            };
            if (best == @backingInt(Sort.other) or by[best] == 0) break;
            out[n] = .{ .sort = @fromBackingInt(@intCast(best)), .size = by[best] };
            left -= by[best];
            by[best] = 0;
        }
        if (left > 0) {
            out[n] = .{ .sort = .other, .size = left };
            n += 1;
        }
        return out[0..n];
    }
};

/// What takes a moment to find out.
pub const More = struct {
    /// What a film, a song or a text is like, in the order it is shown.
    about: []const Pair = &.{},
    meta: []const Pair = &.{},
    opens: []const u8 = "",
    package: []const u8 = "",
};

pub const Facts = struct {
    kind: Kind,
    /// One, or several.
    all: []One,
    name: []const u8,
    kind_words: []const u8,
    mime: []const u8,
    where: []const u8,
    /// Where a symlink points, as it is written, and the file at its end.
    target: []const u8 = "",
    original: ?One = null,
    owner: []const u8,
    group: []const u8,
    /// Which of owner (0), group (1) and others (2) the person is.
    you: usize,
    yours: bool,
    partition: []const u8,
    system: []const u8,
    label: []const u8,
    /// Permissions for people and groups by name; empty: none.
    extra: []const u8,
    attributes: []const u8,
    /// "2 JPEG, 1 PNG"
    contains: []const u8 = "",
    free: ?u64 = null,
    /// It has metadata, or could have it.
    media: bool = false,

    pub fn first(f: *const Facts) *One {
        return &f.all[0];
    }
    /// The mode they all have; null: they differ.
    pub fn mode(f: *const Facts) ?u16 {
        for (f.all) |*o| if (o.mode & 0o7777 != f.all[0].mode & 0o7777) return null;
        return f.all[0].mode & 0o7777;
    }
    pub fn total(f: *const Facts) [2]u64 {
        var t: [2]u64 = .{ 0, 0 };
        for (f.all) |*o| {
            t[0] += o.size;
            t[1] += o.blocks;
        }
        return t;
    }
};

/// Looks at `paths`; what it gives lives in `a`. Fails when the first isn't there.
pub fn look(a: Gpa, paths: []const [:0]const u8, home: []const u8, types: *const Types) !Facts {
    var all: std.ArrayList(One) = .empty;
    for (paths) |p| try all.append(a, One.at(p, false) catch |err| if (paths.len == 1) return err else continue);
    if (all.items.len == 0) return error.NotFound;
    const one = &all.items[0];
    const many = all.items.len > 1;
    const parent = fs.parentPath(one.path) orelse "/";
    const kind: Kind = if (many) .many else if (one.is(linux.S.IFLNK)) .link else if (one.is(linux.S.IFDIR)) .folder else .file;
    var f: Facts = .{
        .kind = kind,
        .all = all.items,
        .name = try readable(a, if (one.path.len == 1) "/" else fs.baseName(one.path)),
        .kind_words = "",
        .mime = "",
        .where = try readable(a, try tilde(a, home, parent)),
        .owner = try idName(a, "/etc/passwd", one.uid),
        .group = try idName(a, "/etc/group", one.gid),
        .you = whoAmI(one),
        .yours = linux.geteuid() == one.uid or linux.geteuid() == 0,
        .partition = "",
        .system = "",
        .label = try label(a, one.path),
        .extra = try extraRights(a, one.path),
        .attributes = attributes(one),
    };
    f.partition, f.system = try mountOf(a, trash_mod.readWhole(a, "/proc/self/mountinfo") orelse "", one.mount);
    var buf: [128]u8 = undefined;
    switch (kind) {
        .folder => {
            f.mime = "inode/directory";
            f.kind_words = "Folder";
            if (details.space(one.path)) |s| f.free = s.free;
        },
        .file => {
            f.mime = try a.dupe(u8, mimeOf(types, one));
            f.kind_words = try a.dupe(u8, wordsOf(&buf, f.mime, one));
            f.media = isMedia(f.mime);
        },
        .link => {
            f.mime = "inode/symlink";
            var to: [linux.PATH_MAX]u8 = undefined;
            const n = fs.ok(linux.readlink(one.path, &to, to.len)) catch 0;
            f.target = try readable(a, try tilde(a, home, to[0..n]));
            f.original = One.at(one.path, true) catch null;
            if (f.original) |*o| {
                // Where it really is.
                var real: [linux.PATH_MAX]u8 = undefined;
                if (std.c.realpath(one.path, &real)) |r| o.path = try a.dupeSentinel(u8, std.mem.span(r), 0);
                const to_kind = wordsOf(&buf, mimeOf(types, o), o);
                f.kind_words = try a.print("Symlink to {s} {s}", .{ if (std.mem.findScalar(u8, "aeiouAEIO", to_kind[0]) != null) "an" else "a", try lower(a, to_kind) });
            } else f.kind_words = "Broken symlink";
        },
        .many => try several(a, &f, types, home),
    }
    return f;
}

/// "Program" becomes "program", but "PNG image" and "Matroska video" stay: those are names.
fn lower(a: Gpa, s: []const u8) ![]const u8 {
    const out = try a.dupe(u8, s);
    for ([_][]const u8{ "Text", "Shell", "Program", "File", "Folder", "Empty", "Pipe", "Socket", "Device", "Disk", "Archive", "Font", "Image", "Video", "Audio" }) |w| if (std.mem.eql(u8, std.mem.sliceTo(s, ' '), w)) {
        out[0] = std.ascii.toLower(out[0]);
    };
    return out;
}

/// "1 JPEG", "2 text files", "3 libraries"
fn counted(a: Gpa, n: usize, one: []const u8) ![]const u8 {
    // "JPEG image": that they are images is said by the title.
    if (std.mem.cutSuffix(u8, one, " image")) |format| return a.print("{d} {s}", .{ n, format });
    const word = try lower(a, one);
    if (n > 1) if (std.mem.cutSuffix(u8, word, "ry")) |stem| return a.print("{d} {s}ries", .{ n, stem });
    return a.print("{d} {s}{s}", .{ n, word, if (n > 1) "s" else "" });
}

fn several(a: Gpa, f: *Facts, types: *const Types, home: []const u8) !void {
    var kinds: std.StringArrayHashMapUnmanaged(usize) = .empty;
    var mimes: std.StringArrayHashMapUnmanaged(void) = .empty;
    var sorts: [@typeInfo(Sort).@"enum".field_names.len]usize = @splat(0);
    var folders: usize = 0;
    var together = true;
    const parent = fs.parentPath(f.all[0].path) orelse "/";
    for (f.all) |*o| {
        var buf: [128]u8 = undefined;
        const mime = if (o.is(linux.S.IFDIR)) "inode/directory" else mimeOf(types, o);
        if (o.is(linux.S.IFDIR)) folders += 1;
        const words = wordsOf(&buf, mime, o);
        const n = try kinds.getOrPut(a, try a.dupe(u8, words));
        n.value_ptr.* = if (n.found_existing) n.value_ptr.* + 1 else 1;
        try mimes.put(a, try a.dupe(u8, mime), {});
        sorts[@backingInt(Sort.of(mime))] += 1;
        if (!std.mem.eql(u8, fs.parentPath(o.path) orelse "/", parent)) together = false;
        if (linux.geteuid() != 0 and linux.geteuid() != o.uid) f.yours = false;
    }
    const n = f.all.len;
    const what: []const u8 = if (folders == n) "folders" else if (sorts[@backingInt(Sort.pictures)] == n) "pictures" else if (sorts[@backingInt(Sort.videos)] == n) "videos" else if (sorts[@backingInt(Sort.music)] == n) "songs" else if (folders == 0) "files" else "things";
    f.name = try a.print("{s} {s}", .{ try number(a, n), what });
    if (!together) f.where = "Different folders";
    f.kind_words = if (together) try a.print("All in {s}", .{if (parent.len == 1) "/" else if (std.mem.eql(u8, parent, home)) "your home folder" else try readable(a, fs.baseName(parent))}) else "In different folders";
    var out: std.Io.Writer.Allocating = .init(a);
    for (kinds.keys(), kinds.values(), 0..) |k, v, i| try out.writer.print("{s}{s}", .{ if (i > 0) ", " else "", try counted(a, v, k) });
    f.contains = out.written();
    f.mime = try std.mem.join(a, ", ", mimes.keys());
}

fn isMedia(mime: []const u8) bool {
    for ([_][]const u8{ "image/", "audio/", "video/" }) |m| if (std.mem.startsWith(u8, mime, m)) return !std.mem.startsWith(u8, mime, "image/svg");
    return false;
}

pub fn mimeOf(types: *const Types, o: *const One) []const u8 {
    return switch (o.mode & linux.S.IFMT) {
        linux.S.IFDIR => "inode/directory",
        linux.S.IFIFO => "inode/fifo",
        linux.S.IFSOCK => "inode/socket",
        linux.S.IFCHR => "inode/chardevice",
        linux.S.IFBLK => "inode/blockdevice",
        else => types.of(fs.baseName(o.path)) orelse if (o.size == 0) "application/x-zerosize" else sniffed(o.path),
    };
}

fn wordsOf(buf: []u8, mime: []const u8, o: *const One) []const u8 {
    const named = [_]Pair{ .{ "application/x-executable", "Program" }, .{ "application/x-sharedlib", "Program library" }, .{ "application/x-zerosize", "Empty file" }, .{ "application/octet-stream", "File" }, .{ "inode/fifo", "Pipe" }, .{ "inode/socket", "Socket" }, .{ "inode/chardevice", "Device" }, .{ "inode/blockdevice", "Disk or partition" }, .{ "text/plain", "Text file" } };
    for (named) |n| if (std.mem.eql(u8, n[0], mime)) return n[1];
    return details.kind(buf, mime, o.is(linux.S.IFDIR));
}

/// What a file is, by its first bytes, where its name doesn't say.
pub fn sniffed(path: [:0]const u8) []const u8 {
    var buf: [1024]u8 = undefined;
    const fd: linux.fd_t = @intCast(fs.ok(linux.open(path, .{ .CLOEXEC = true, .NONBLOCK = true, .NOCTTY = true }, 0)) catch return "application/octet-stream");
    defer fs.close(fd);
    const n = fs.ok(linux.read(fd, &buf, buf.len)) catch return "application/octet-stream";
    const starts = std.mem.startsWith;
    if (starts(u8, buf[0..n], "\x7fELF")) return "application/x-executable";
    if (starts(u8, buf[0..n], "\x89PNG")) return "image/png";
    if (starts(u8, buf[0..n], "\xff\xd8\xff")) return "image/jpeg";
    if (starts(u8, buf[0..n], "%PDF")) return "application/pdf";
    if (starts(u8, buf[0..n], "#!")) return "text/x-shellscript";
    return if (std.mem.findScalar(u8, buf[0..n], 0) == null) "text/plain" else "application/octet-stream";
}

pub fn tilde(a: Gpa, home: []const u8, path: []const u8) ![]const u8 {
    if (home.len > 1 and fs.isIn(path, home)) return a.print("~{s}", .{path[home.len..]});
    return a.dupe(u8, path);
}
/// `s` as valid UTF-8, without line ends.
fn readable(a: Gpa, s: []const u8) ![]const u8 {
    const out = try a.dupe(u8, s);
    const good = std.unicode.utf8ValidateSlice(s);
    for (out) |*c| if (c.* < 0x20 or c.* == 0x7f or !good and c.* >= 0x80) {
        c.* = '?';
    };
    return out;
}

/// The name `id` has in /etc/passwd or /etc/group, or its number.
fn idName(a: Gpa, file: [:0]const u8, id: u32) ![]const u8 {
    return nameIn(trash_mod.readWhole(a, file) orelse "", id) orelse a.print("{d}", .{id});
}
fn nameIn(all: []const u8, id: u32) ?[]const u8 {
    var lines = std.mem.tokenizeScalar(u8, all, '\n');
    while (lines.next()) |line| {
        var parts = std.mem.splitScalar(u8, line, ':');
        const name = parts.next() orelse continue;
        _ = parts.next();
        if ((std.fmt.parseInt(u32, parts.next() orelse continue, 10) catch continue) == id and name.len > 0) return name;
    }
    return null;
}

fn whoAmI(o: *const One) usize {
    if (linux.geteuid() == o.uid) return 0;
    if (linux.getegid() == o.gid) return 1;
    var groups: [256]linux.gid_t = undefined;
    const n = fs.ok(linux.getgroups(groups.len, &groups)) catch 0;
    return if (std.mem.findScalar(linux.gid_t, groups[0..n], o.gid) != null) 1 else 2;
}

/// The partition and where it is mounted, and its file system, by the mount's number.
fn mountOf(a: Gpa, info: []const u8, id: u64) !struct { []const u8, []const u8 } {
    var lines = std.mem.tokenizeScalar(u8, info, '\n');
    while (lines.next()) |line| {
        var parts = std.mem.tokenizeScalar(u8, line, ' ');
        if ((std.fmt.parseInt(u64, parts.next() orelse continue, 10) catch continue) != id) continue;
        for (0..3) |_| _ = parts.next();
        const at = try trash_mod.octal(a, parts.next() orelse continue);
        const own = parts.next() orelse continue;
        while (parts.next()) |x| if (std.mem.eql(u8, x, "-")) break;
        const system = parts.next() orelse continue;
        const source = parts.next() orelse "";
        const options = parts.next() orelse "";
        const name = if (std.mem.startsWith(u8, source, "/dev/")) fs.baseName(source) else system;
        const has = struct {
            fn has(all: []const u8, word: []const u8) bool {
                var o = std.mem.tokenizeScalar(u8, all, ',');
                while (o.next()) |x| if (std.mem.startsWith(u8, x, word) and (x.len == word.len or x[word.len] == '=')) return true;
                return false;
            }
        }.has;
        return .{
            try a.print("{s} at {s}", .{ name, at }),
            try a.print("{s}{s}{s}", .{ system, if (has(options, "compress") or has(options, "compress-force")) ", compressed" else "", if (has(own, "ro") or has(options, "ro")) ", read-only" else "" }),
        };
    }
    return .{ "", "" };
}

fn attribute(a: Gpa, path: [:0]const u8, name: [:0]const u8) ?[]const u8 {
    const buf = a.alloc(u8, 4096) catch return null;
    const n = fs.ok(linux.lgetxattr(path, name, buf.ptr, buf.len)) catch return null;
    return buf[0..n];
}

/// The type in SELinux's label: "user_home_t"; empty: it has none.
fn label(a: Gpa, path: [:0]const u8) ![]const u8 {
    const all = std.mem.trimEnd(u8, attribute(a, path, "security.selinux") orelse return "", "\x00");
    var parts = std.mem.splitScalar(u8, all, ':');
    for (0..2) |_| _ = parts.next();
    return readable(a, parts.next() orelse all);
}

/// Who has permissions by name, and which: "anna rw-, group staff r--".
fn extraRights(a: Gpa, path: [:0]const u8) ![]const u8 {
    return rightsIn(a, attribute(a, path, "system.posix_acl_access") orelse return "");
}
fn rightsIn(a: Gpa, acl: []const u8) ![]const u8 {
    if (acl.len < 4 or std.mem.readInt(u32, acl[0..4], .little) != 2) return "";
    var out: std.Io.Writer.Allocating = .init(a);
    var at: usize = 4;
    while (at + 8 <= acl.len) : (at += 8) {
        const who = std.mem.readInt(u16, acl[at..][0..2], .little);
        if (who != 2 and who != 8) continue;
        const bits: u3 = @truncate(std.mem.readInt(u16, acl[at + 2 ..][0..2], .little));
        const id = std.mem.readInt(u32, acl[at + 4 ..][0..4], .little);
        try out.writer.print("{s}{s}{s} {s}", .{ if (out.written().len > 0) ", " else "", if (who == 8) "group " else "", try idName(a, if (who == 2) "/etc/passwd" else "/etc/group", id), @import("rights.zig").letters(bits) });
    }
    return out.written();
}

fn attributes(o: *const One) []const u8 {
    if (!o.is(linux.S.IFREG) and !o.is(linux.S.IFDIR)) return "";
    const fd: linux.fd_t = @intCast(fs.ok(linux.open(o.path, .{ .CLOEXEC = true, .NONBLOCK = true, .NOFOLLOW = true, .NOCTTY = true }, 0)) catch return "");
    defer fs.close(fd);
    var flags: c_long = 0;
    // FS_IOC_GETFLAGS
    _ = fs.ok(linux.ioctl(fd, 0x80086601, @intFromPtr(&flags))) catch return "";
    return if (flags & 0x10 != 0) "Locked against changes" else if (flags & 0x20 != 0) "Can only be added to" else if (flags & 0x800000 != 0) "No copy-on-write" else if (flags & 0x4 != 0) "Compressed" else "";
}

// ── What takes longer ──

/// Everything a thread needs, for as long as it runs. A window that shows something else sets
/// `stop` and leaves it alone: it ends by itself, and so does the process.
pub const Work = struct {
    gpa: Gpa,
    env: sys.Environ,
    types: *const Types,
    data: []const []const u8 = &.{},
    config: []const []const u8 = &.{},
    /// Rung when there is something new.
    bell: zui.os.sync.Bell,
    facts: *const Facts,
    /// What `findMore` finds lives here.
    found: std.heap.ArenaAllocator,
    stop: bool = false,
    mutex: zui.os.sync.Mutex = .{},
    // Under the mutex:
    weight: Weight = .{},
    more: ?More = null,
    /// How much of the file is read for its SHA-256, and what it is once that is known.
    read: u64 = 0,
    sum: ?[64]u8 = null,
    failed: bool = false,

    fn over(w: *const Work) bool {
        return @atomicLoad(bool, &w.stop, .monotonic);
    }
    pub fn end(w: *Work) void {
        @atomicStore(bool, &w.stop, true, .monotonic);
    }
    fn ring(w: *Work) void {
        w.bell.ring();
    }

    pub fn findMore(w: *Work) void {
        const m = moreOf(w.found.allocator(), w) catch More{};
        w.mutex.lock();
        w.more = m;
        w.mutex.unlock();
        w.ring();
    }

    /// Adds up what is in the folders. It tells how far it is ten times a second.
    pub fn walk(w: *Work) void {
        var sum: Weight = .{};
        var told: u64 = sys.monoNs();
        for (w.facts.all) |*o| {
            if (o.is(linux.S.IFDIR)) w.into(linux.AT.FDCWD, o.path, &sum, &told, 0, o.mount) else sum.size += o.size;
            sum.blocks += o.blocks;
            // Of several, those in the folders are counted, and they themselves.
            if (w.facts.kind == .many) if (o.is(linux.S.IFDIR)) {
                sum.folders += 1;
            } else {
                sum.files += 1;
            };
        }
        if (w.over()) return;
        sum.whole = true;
        w.tellWeight(&sum);
    }
    fn tellWeight(w: *Work, sum: *const Weight) void {
        w.mutex.lock();
        w.weight = sum.*;
        w.mutex.unlock();
        w.ring();
    }
    fn into(w: *Work, dir: linux.fd_t, name: [:0]const u8, sum: *Weight, told: *u64, deep: usize, mount: u64) void {
        if (w.over() or deep > 200) return;
        const fd = fs.openDir(dir, name, false) catch {
            sum.shut += 1;
            return;
        };
        defer fs.close(fd);
        var names: fs.Names = .{ .fd = fd };
        while (names.next() catch null) |e| {
            if (w.over()) return;
            var s: linux.Statx = undefined;
            _ = fs.ok(linux.statx(fd, e.name, linux.AT.SYMLINK_NOFOLLOW | linux.AT.NO_AUTOMOUNT, .{ .TYPE = true, .SIZE = true, .BLOCKS = true, .MNT_ID = true }, &s)) catch continue;
            sum.blocks += s.blocks * 512;
            if (s.mode & linux.S.IFMT == linux.S.IFDIR) {
                sum.folders += 1;
                // Another disk is no part of what this folder takes up, and may be far away.
                if (s.mnt_id == mount) w.into(fd, e.name, sum, told, deep + 1, mount);
            } else {
                sum.files += 1;
                sum.size += s.size;
                sum.by[@backingInt(Sort.of(w.types.of(e.name)))] += s.size;
            }
            const now = sys.monoNs();
            if (now - told.* > 100 * std.time.ns_per_ms) {
                told.* = now;
                w.tellWeight(sum);
            }
        }
    }

    pub fn add(w: *Work) void {
        const sum = w.sumOf(w.facts.first().path) catch null;
        w.mutex.lock();
        if (sum) |s| w.sum = s else w.failed = true;
        w.mutex.unlock();
        w.ring();
    }
    fn sumOf(w: *Work, path: [:0]const u8) !?[64]u8 {
        const fd: linux.fd_t = @intCast(try fs.ok(linux.open(path, .{ .CLOEXEC = true, .NONBLOCK = true, .NOCTTY = true }, 0)));
        defer fs.close(fd);
        const buf = try w.gpa.alloc(u8, 1 << 20);
        defer w.gpa.free(buf);
        var h: std.crypto.hash.sha2.Sha256 = .init(.{});
        var told: u64 = sys.monoNs();
        var done: u64 = 0;
        while (true) {
            if (w.over()) return null;
            const n = try fs.ok(linux.read(fd, buf.ptr, buf.len));
            if (n == 0) break;
            h.update(buf[0..n]);
            done += n;
            const now = sys.monoNs();
            if (now - told > 100 * std.time.ns_per_ms) {
                told = now;
                w.mutex.lock();
                w.read = done;
                w.mutex.unlock();
                w.ring();
            }
        }
        return std.fmt.bytesToHex(h.finalResult(), .lower);
    }
};

fn moreOf(a: Gpa, w: *Work) !More {
    const f = w.facts;
    var m: More = .{};
    const one = f.first();
    if (f.kind != .many) m.package = packageOf(a, w.env, one.path) catch "";
    if (f.kind != .file or far(one.path)) return m;
    // A program is run, not opened.
    if (!std.mem.eql(u8, f.mime, "application/x-executable") and !std.mem.eql(u8, f.mime, "application/x-sharedlib")) {
        var known: apps_mod.Apps = .load(a, w.data, w.config, w.env.get("XDG_CURRENT_DESKTOP") orelse "");
        var first_able: [1]*const apps_mod.App = undefined;
        const able = known.openers(w.types, f.mime, &first_able);
        if (able.len > 0) m.opens = try readable(a, able[0].name);
    }
    if (std.mem.startsWith(u8, f.mime, "image/")) {
        const fd: linux.fd_t = @intCast(try fs.ok(linux.open(one.path, .{ .CLOEXEC = true, .NONBLOCK = true, .NOCTTY = true }, 0)));
        defer fs.close(fd);
        // Cameras write it near the start; PNG may have it at the end.
        const buf = try a.alloc(u8, @intCast(@min(one.size, 4 << 20)));
        var n: usize = 0;
        while (n < buf.len) {
            const got = try fs.ok(linux.read(fd, buf[n..].ptr, buf.len - n));
            if (got == 0) break;
            n += got;
        }
        m.meta = try photo(a, exif.read(buf[0..n]));
    } else if (std.mem.startsWith(u8, f.mime, "audio/") or std.mem.startsWith(u8, f.mime, "video/")) {
        const json = output(a, w.env, "ffprobe", &.{ "-v", "error", "-show_entries", "format=duration,bit_rate:format_tags:stream=codec_type,codec_name,width,height,avg_frame_rate,channels:stream_tags:stream_disposition=attached_pic", "-of", "json", try a.printSentinel("file:{s}", .{one.path}, 0) }) catch return m;
        film(a, json, &m) catch {};
    } else if (one.size < 64 << 20 and (std.mem.startsWith(u8, f.mime, "text/") or w.types.parent(f.mime, 0) != null and std.mem.startsWith(u8, w.types.parent(f.mime, 0).?, "text/"))) {
        const text = trash_mod.readWhole(a, one.path) orelse return m;
        var lines = std.mem.countScalar(u8, text, '\n');
        if (text.len > 0 and text[text.len - 1] != '\n') lines += 1;
        m.about = try a.dupe(Pair, &.{.{ "Lines", try number(a, lines) }});
    }
    return m;
}

/// "87,132"
pub fn number(a: Gpa, n: u64) ![]const u8 {
    var buf: [20]u8 = undefined;
    const s = std.fmt.bufPrint(&buf, "{d}", .{n}) catch unreachable;
    var out: std.ArrayList(u8) = .empty;
    for (s, 0..) |c, i| {
        if (i > 0 and (s.len - i) % 3 == 0) try out.append(a, ',');
        try out.append(a, c);
    }
    return out.items;
}

/// "4 Dec 2026, 03:37:37", "Today, 11:22:36"
pub fn moment(a: Gpa, sec: i64, now: i64) ![]const u8 {
    const t = trash_mod.localTime(sec);
    var buf: [32]u8 = undefined;
    const day = std.mem.sliceTo(list.date(&buf, t, trash_mod.localTime(now)), ',');
    return a.print("{s}, {d:0>2}:{d:0>2}:{d:0>2}", .{ day, @as(u32, @intCast(t.hour)), @as(u32, @intCast(t.min)), @as(u32, @intCast(t.sec)) });
}

fn photo(a: Gpa, x: exif.Found) ![]const Pair {
    var out: std.ArrayList(Pair) = .empty;
    if (x.taken.len > 0) if (try taken(a, x.taken)) |t| try out.append(a, .{ "Date taken", t });
    if (x.model.len > 0 or x.make.len > 0) {
        // "SONY" and "ILCE-7", but "Canon" and "Canon EOS R6".
        const make = std.mem.sliceTo(x.make, ' ');
        const own = std.ascii.startsWithIgnoreCase(x.model, make);
        const name = try a.dupe(u8, make);
        if (name.len > 3) for (name[1..]) |*c| {
            c.* = std.ascii.toLower(c.*);
        };
        try out.append(a, .{ "Camera", if (own or make.len == 0) x.model else std.mem.trim(u8, try a.print("{s} {s}", .{ name, x.model }), " ") });
    }
    var how: std.Io.Writer.Allocating = .init(a);
    if (x.aperture) |f| if (f > 0 and f < 1000) try how.writer.print("f/{d}", .{@round(f * 10) / 10});
    if (x.exposure) |e| if (e[0] > 0 and e[1] > 0) {
        const s = @as(f64, @floatFromInt(e[0])) / @as(f64, @floatFromInt(e[1]));
        const comma = if (how.written().len > 0) ", " else "";
        if (s >= 0.4) try how.writer.print("{s}{d} s", .{ comma, @round(s * 10) / 10 }) else try how.writer.print("{s}1/{d:.0} s", .{ comma, 1 / s });
    };
    if (x.iso) |i| if (i > 0) try how.writer.print("{s}ISO {d}", .{ if (how.written().len > 0) ", " else "", i });
    if (how.written().len > 0) try out.append(a, .{ "Camera settings", how.written() });
    if (x.software.len > 0) try out.append(a, .{ "Edited with", x.software });
    if (x.place) |p| try out.append(a, .{ "Location", try a.print("{d:.4}, {d:.4}", .{ p[0], p[1] }) });
    // They point into the file's bytes, which are `a`'s too.
    return out.items;
}
/// "2020:02:03 04:05:06" as "3 Feb 2020, 04:05:06"
fn taken(a: Gpa, s: []const u8) !?[]const u8 {
    if (s.len < 19) return null;
    var n: [6]c_int = undefined;
    for (&n, [_][2]usize{ .{ 0, 4 }, .{ 5, 7 }, .{ 8, 10 }, .{ 11, 13 }, .{ 14, 16 }, .{ 17, 19 } }) |*x, r| x.* = std.fmt.parseInt(u16, s[r[0]..r[1]], 10) catch return null;
    if (n[0] == 0 or n[1] < 1 or n[1] > 12 or n[2] < 1 or n[2] > 31) return null;
    var t = std.mem.zeroes(trash_mod.Tm);
    t.year = n[0] - 1900;
    t.mon = n[1] - 1;
    t.mday = n[2];
    var buf: [32]u8 = undefined;
    // A day that is never today.
    return try a.print("{s}, {s}", .{ list.date(&buf, t, trash_mod.localTime(0)), s[11..19] });
}

const Probe = struct {
    streams: []const Stream = &.{},
    format: Format = .{},

    const Stream = struct { codec_type: []const u8 = "", codec_name: []const u8 = "", width: u32 = 0, height: u32 = 0, avg_frame_rate: []const u8 = "", channels: u32 = 0, tags: std.json.Value = .null, disposition: struct { attached_pic: u32 = 0 } = .{} };
    const Format = struct { duration: []const u8 = "", bit_rate: []const u8 = "", tags: std.json.Value = .null };
};

fn film(a: Gpa, json: []const u8, m: *More) !void {
    const p = try std.json.parseFromSliceLeaky(Probe, a, json, .{ .ignore_unknown_fields = true });
    var about: std.ArrayList(Pair) = .empty;
    var video: ?*const Probe.Stream = null;
    var sound: ?*const Probe.Stream = null;
    for (p.streams) |*s| {
        // A song's cover is a stream too.
        if (std.mem.eql(u8, s.codec_type, "video") and s.disposition.attached_pic == 0 and video == null) video = s;
        if (std.mem.eql(u8, s.codec_type, "audio") and sound == null) sound = s;
    }
    const long = std.fmt.parseFloat(f64, p.format.duration) catch 0;
    if (long > 0 and long < 1e8) {
        const s: u64 = @round(long);
        try about.append(a, .{ "Length", if (s >= 3600) try a.print("{d}:{d:0>2}:{d:0>2}", .{ s / 3600, s / 60 % 60, s % 60 }) else try a.print("{d}:{d:0>2}", .{ s / 60, s % 60 }) });
    }
    if (video) |v| {
        var rate = std.mem.splitScalar(u8, v.avg_frame_rate, '/');
        const up = std.fmt.parseFloat(f64, rate.next() orelse "") catch 0;
        const under = std.fmt.parseFloat(f64, rate.next() orelse "1") catch 1;
        const fps = if (under > 0) up / under else 0;
        if (v.width > 0) try about.append(a, .{ "Dimensions", if (fps >= 1 and fps < 1000) try a.print("{d} × {d}, {d} fps", .{ v.width, v.height, @round(fps * 100) / 100 }) else try a.print("{d} × {d}", .{ v.width, v.height }) });
        try about.append(a, .{ "Format", if (sound) |s| try a.print("{s} video, {s} sound", .{ try codec(a, v.codec_name), try codec(a, s.codec_name) }) else try a.print("{s} video, no sound", .{try codec(a, v.codec_name)}) });
    } else if (sound) |s| {
        const rate = std.fmt.parseInt(u64, p.format.bit_rate, 10) catch 0;
        const ways: []const u8 = switch (s.channels) {
            0 => "",
            1 => "mono",
            2 => "stereo",
            6 => "5.1 surround",
            8 => "7.1 surround",
            else => try a.print("{d} channels", .{s.channels}),
        };
        if (rate > 0 or ways.len > 0) try about.append(a, .{ "Quality", if (rate == 0) ways else if (ways.len == 0) try a.print("{d} kbps", .{(rate + 500) / 1000}) else try a.print("{d} kbps, {s}", .{ (rate + 500) / 1000, ways }) });
    }
    m.about = about.items;
    var meta: std.ArrayList(Pair) = .empty;
    for ([_]Pair{ .{ "Title", "title" }, .{ "Artist", "artist" }, .{ "Album", "album" } }) |want| {
        // Ogg keeps them with the stream, the others with the file.
        const v = tag(p.format.tags, want[1]) orelse (if (sound) |s| tag(s.tags, want[1]) else null) orelse continue;
        try meta.append(a, .{ want[0], try readable(a, v) });
    }
    m.meta = meta.items;
}
fn tag(tags: std.json.Value, name: []const u8) ?[]const u8 {
    if (tags != .object) return null;
    var it = tags.object.iterator();
    while (it.next()) |e| if (std.ascii.eqlIgnoreCase(e.key_ptr.*, name) and e.value_ptr.* == .string) {
        const s = std.mem.trim(u8, e.value_ptr.string, " \t\r\n");
        if (s.len > 0) return s;
    };
    return null;
}
fn codec(a: Gpa, name: []const u8) ![]const u8 {
    const known = [_]Pair{ .{ "h264", "H.264" }, .{ "hevc", "H.265" }, .{ "opus", "Opus" }, .{ "vorbis", "Vorbis" }, .{ "mpeg4", "MPEG-4" }, .{ "mpeg2video", "MPEG-2" }, .{ "theora", "Theora" }, .{ "prores", "ProRes" } };
    for (known) |k| if (std.mem.eql(u8, k[0], name)) return k[1];
    return if (std.mem.startsWith(u8, name, "pcm")) "PCM" else try std.ascii.allocUpperString(a, name);
}

/// The installed software that `path` came with, by the system's own list.
fn packageOf(a: Gpa, env: sys.Environ, path: [:0]const u8) ![]const u8 {
    // What a person made belongs to none, and asking takes a moment.
    if (fs.isIn(path, env.folder("HOME") orelse "/home") or fs.isIn(path, "/home") or fs.isIn(path, "/tmp")) return "";
    if (output(a, env, "rpm", &.{ "-qf", "--qf", "%{NAME} %{VERSION}\n", path })) |s| return firstLine(s) else |_| {}
    if (output(a, env, "pacman", &.{ "-Qo", "--", path })) |s| {
        const own = (std.mem.cut(u8, s, " is owned by ") orelse return "")[1];
        return firstLine(own);
    } else |_| {}
    if (output(a, env, "dpkg", &.{ "-S", "--", path })) |s| return std.mem.sliceTo(firstLine(s), ':') else |_| {}
    return "";
}
fn firstLine(s: []const u8) []const u8 {
    return std.mem.trim(u8, std.mem.sliceTo(s, '\n'), " \t\r");
}

/// What a program writes, if it is there and ends well. One that takes longer than ten seconds, or
/// says too much, is ended.
fn output(a: Gpa, env: sys.Environ, name: []const u8, args: []const [:0]const u8) ![]const u8 {
    const path = spawn.onPath(env, name) orelse return error.NotFound;
    var argv: [16][*:0]const u8 = undefined;
    argv[0] = path.z();
    for (args, argv[1..][0..args.len]) |x, *y| y.* = x;
    var ends: [2]sys.fd_t = undefined;
    _ = try sys.check(linux.pipe2(&ends, .{ .CLOEXEC = true }));
    defer sys.close(ends[0]);
    const pid = pid: {
        defer sys.close(ends[1]);
        break :pid try spawn.spawn(path.z(), argv[0 .. args.len + 1], .{ .environ = env, .stdout = ends[1], .set = &.{.{ .name = "LC_ALL", .value = "C.UTF-8" }} });
    };
    var out: std.ArrayList(u8) = .empty;
    const until = sys.monoNs() + 10 * std.time.ns_per_s;
    const whole = while (out.items.len < 1 << 20) {
        const now = sys.monoNs();
        if (now >= until) break false;
        var fds = [_]linux.pollfd{.{ .fd = ends[0], .events = linux.POLL.IN, .revents = 0 }};
        sys.poll(&fds, until - now) catch break false;
        if (fds[0].revents == 0) continue;
        try out.ensureUnusedCapacity(a, 4096);
        const n = sys.read(ends[0], out.unusedCapacitySlice()) catch break false;
        if (n == 0) break true;
        out.items.len += n;
    } else false;
    if (!whole) spawn.kill(pid);
    const exit = try spawn.wait(pid);
    return if (whole and exit.success()) out.items else error.Failed;
}

// ── Tests ──

const testing = std.testing;
const Home = @import("data_tests.zig").Home;

fn found(all: []const Pair, name: []const u8) ?[]const u8 {
    for (all) |p| if (std.mem.eql(u8, p[0], name)) return p[1];
    return null;
}

test "facts: a file, a folder, links and several" {
    var home: Home = try .init();
    defer home.deinit();
    const a = home.arena.allocator();
    var types: Types = .load(testing.allocator, details.data);
    defer types.deinit();
    const text = try home.file("docs/notes.txt", "one\ntwo\nthree", 1_700_000_000);
    _ = try fs.ok(linux.fchmodat(linux.AT.FDCWD, text, 0o640));
    const f = try look(a, &.{text}, home.path, &types);
    try testing.expectEqual(.file, f.kind);
    try testing.expectEqualStrings("notes.txt", f.name);
    try testing.expectEqualStrings("text/plain", f.mime);
    try testing.expectEqualStrings("~/docs", f.where);
    try testing.expectEqual(0o640, f.mode().?);
    try testing.expectEqual(13, f.first().size);
    try testing.expectEqual(1_700_000_000, f.first().modified);
    try testing.expect(f.first().created != null and f.yours and f.you == 0);
    try testing.expect(std.mem.find(u8, f.partition, " at /") != null and f.system.len > 0);

    const link = try home.at("link");
    _ = try fs.ok(linux.symlinkat("docs/notes.txt", linux.AT.FDCWD, link));
    const l = try look(a, &.{link}, home.path, &types);
    try testing.expectEqual(.link, l.kind);
    try testing.expectEqualStrings("docs/notes.txt", l.target);
    try testing.expectEqualStrings(text, l.original.?.path);
    try testing.expect(std.mem.startsWith(u8, l.kind_words, "Symlink to a"));
    const broken = try home.at("broken");
    _ = try fs.ok(linux.symlinkat("gone", linux.AT.FDCWD, broken));
    const g = try look(a, &.{broken}, home.path, &types);
    try testing.expect(g.original == null);
    try testing.expectEqualStrings("Broken symlink", g.kind_words);
    try testing.expectError(error.NotFound, look(a, &.{try home.at("gone")}, home.path, &types));

    const p1 = try home.file("docs/a.png", "x", 1);
    const p2 = try home.file("docs/b.jpg", "xyz", 1);
    const m = try look(a, &.{ p1, try home.at("gone"), p2 }, home.path, &types);
    try testing.expectEqualStrings("2 pictures", m.name);
    try testing.expectEqualStrings("All in docs", m.kind_words);
    try testing.expectEqualStrings("1 PNG, 1 JPEG", m.contains);
    try testing.expectEqual(4, m.total()[0]);
    try testing.expect(m.mode() != null);
    _ = try fs.ok(linux.fchmodat(linux.AT.FDCWD, p1, 0o600));
    try testing.expectEqual(null, (try look(a, &.{ p1, p2 }, home.path, &types)).mode());
    const mixed = try look(a, &.{ text, broken }, home.path, &types);
    try testing.expectEqualStrings("2 files", mixed.name);
    try testing.expectEqualStrings("3 text files", try counted(a, 3, "Text file"));
    try testing.expectEqualStrings("2 program libraries", try counted(a, 2, "Program library"));
    try testing.expectEqualStrings("1 Matroska video", try counted(a, 1, "Matroska video"));
    try testing.expectEqualStrings("In different folders", mixed.kind_words);
}

test "facts: what a folder holds, and what a file is and adds up to" {
    var home: Home = try .init();
    defer home.deinit();
    const a = home.arena.allocator();
    var types: Types = .load(testing.allocator, details.data);
    defer types.deinit();
    const bell: zui.os.sync.Bell = try .open();
    defer bell.close();
    _ = try home.file("d/film.mkv", &@as([50]u8, @splat('x')), 1);
    _ = try home.file("d/in/disc.iso", &@as([40]u8, @splat('x')), 1);
    _ = try home.file("d/in/one.zip", &@as([30]u8, @splat('x')), 1);
    _ = try home.file("d/in/deep/two.png", &@as([20]u8, @splat('x')), 1);
    _ = try home.file("d/in/deep/odd", "0123456789", 1);
    // A link counts as itself, not as what it leads to.
    _ = try fs.ok(linux.symlinkat("..", linux.AT.FDCWD, try home.at("d/in/up")));
    const f = try look(a, &.{try home.at("d")}, home.path, &types);
    var w: Work = .{ .gpa = testing.allocator, .env = home.env, .types = &types, .bell = bell, .facts = &f, .found = .init(testing.allocator) };
    w.walk();
    try testing.expect(w.weight.whole and bell.take());
    try testing.expectEqual(6, w.weight.files);
    try testing.expectEqual(2, w.weight.folders);
    try testing.expectEqual(152, w.weight.size);
    var buf: [4]Weight.Part = undefined;
    try testing.expectEqualDeep(&[_]Weight.Part{ .{ .sort = .videos, .size = 50 }, .{ .sort = .images, .size = 40 }, .{ .sort = .archives, .size = 30 }, .{ .sort = .other, .size = 32 } }, w.weight.parts(&buf));
    try testing.expectEqual(0, (Weight{}).parts(&buf).len);

    const t = try look(a, &.{try home.file("abc.txt", "abc", 1)}, home.path, &types);
    var x: Work = .{ .gpa = testing.allocator, .env = home.env, .types = &types, .bell = bell, .facts = &t, .found = .init(testing.allocator) };
    x.add();
    try testing.expectEqualStrings("ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", &x.sum.?);
    const text = try look(a, &.{try home.file("lines.txt", "one\ntwo\nthree", 1)}, home.path, &types);
    var y: Work = .{ .gpa = testing.allocator, .env = home.env, .types = &types, .bell = bell, .facts = &text, .found = .init(testing.allocator) };
    try testing.expectEqualStrings("3", found((try moreOf(a, &y)).about, "Lines").?);
}

test "facts: photos, films and songs" {
    var home: Home = try .init();
    defer home.deinit();
    const a = home.arena.allocator();
    var types: Types = .load(testing.allocator, details.data);
    defer types.deinit();
    var buf: [512]u8 = undefined;
    const f = try look(a, &.{try home.file("x.tif", exif.sample(&buf, .big), 1)}, home.path, &types);
    var w: Work = .{ .gpa = testing.allocator, .env = home.env, .types = &types, .bell = undefined, .facts = &f, .found = .init(testing.allocator) };
    const meta = (try moreOf(a, &w)).meta;
    for ([_]Pair{ .{ "Date taken", "3 Feb 2020, 04:05:06" }, .{ "Camera", "Sony ILCE-7" }, .{ "Camera settings", "f/8, 1/640 s, ISO 400" }, .{ "Edited with", "GIMP 3.0.10" }, .{ "Location", "10.5100, -20.2600" } }) |p| try testing.expectEqualStrings(p[1], found(meta, p[0]).?);
    try testing.expectEqualStrings("Canon EOS R6", (try photo(a, .{ .make = "Canon", .model = "Canon EOS R6" }))[0][1]);
    try testing.expectEqualStrings("Nikon D850", (try photo(a, .{ .make = "NIKON CORPORATION", .model = "D850" }))[0][1]);
    try testing.expectEqual(0, (try photo(a, .{ .taken = "0000:00:00 00:00:00", .exposure = .{ 0, 0 }, .iso = 0 })).len);

    var m: More = .{};
    try film(a,
        \\{"streams":[{"codec_type":"video","codec_name":"av1","width":1920,"height":1080,"avg_frame_rate":"24000/1001","extra":[1]},
        \\{"codec_type":"audio","codec_name":"opus","channels":2,"avg_frame_rate":"0/0"}],
        \\"format":{"duration":"485.120000","bit_rate":"851200","tags":{"title":"A film","ARTIST":"Someone\nelse","DATE":"2026"}}}
    , &m);
    try testing.expectEqualStrings("8:05", found(m.about, "Length").?);
    try testing.expectEqualStrings("1920 × 1080, 23.98 fps", found(m.about, "Dimensions").?);
    try testing.expectEqualStrings("AV1 video, Opus sound", found(m.about, "Format").?);
    try testing.expectEqualStrings("A film", found(m.meta, "Title").?);
    try testing.expectEqualStrings("Someone?else", found(m.meta, "Artist").?);
    m = .{};
    try film(a,
        \\{"streams":[{"codec_type":"video","codec_name":"mjpeg","width":500,"height":500,"disposition":{"attached_pic":1}},
        \\{"codec_type":"audio","codec_name":"opus","channels":2,"tags":{"ALBUM":"Rain"}}],"format":{"duration":"28814.2","bit_rate":"126911"}}
    , &m);
    try testing.expectEqualStrings("8:00:14", found(m.about, "Length").?);
    try testing.expectEqualStrings("127 kbps, stereo", found(m.about, "Quality").?);
    try testing.expectEqual(null, found(m.about, "Format"));
    try testing.expectEqualStrings("Rain", found(m.meta, "Album").?);
    m = .{};
    try testing.expectError(error.UnexpectedEndOfInput, film(a, "{", &m));
    try film(a, "{}", &m);
    try testing.expectEqual(0, m.about.len + m.meta.len);
}

test "facts: names, disks, permissions by name, numbers and times" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectEqualStrings("anna", nameIn("root:x:0:0::/:/bin/sh\nbad\nanna:x:1000:1000::/home/a:/bin/sh\n", 1000).?);
    try testing.expectEqual(null, nameIn("root:x:0:0\n", 7));
    const info = "36 35 98:0 /mnt /mnt/a\\040b rw,noatime master:1 - ext4 /dev/sda1 rw,errors=continue\n37 35 0:33 /home /home rw,noatime - btrfs /dev/nvme1n1p3 rw,compress=zstd:1,ssd\n38 35 0:40 / /run/x ro - tmpfs tmpfs rw\n";
    for ([_]struct { u64, []const u8, []const u8 }{ .{ 36, "sda1 at /mnt/a b", "ext4" }, .{ 37, "nvme1n1p3 at /home", "btrfs, compressed" }, .{ 38, "tmpfs at /run/x", "tmpfs, read-only" }, .{ 99, "", "" } }) |c| {
        const got = try mountOf(a, info, c[0]);
        try testing.expectEqualStrings(c[1], got[0]);
        try testing.expectEqualStrings(c[2], got[1]);
    }
    const acl = "\x02\x00\x00\x00" ++ "\x01\x00\x06\x00\xff\xff\xff\xff" ++ "\x02\x00\x06\x00\x00\x00\x00\x00" ++ "\x08\x00\x04\x00\x00\x00\x00\x00" ++ "\x10\x00";
    try testing.expectEqualStrings("root rw-, group root r--", try rightsIn(a, acl));
    try testing.expectEqualStrings("", try rightsIn(a, "\x02"));
    for ([_]struct { u64, []const u8 }{ .{ 0, "0" }, .{ 999, "999" }, .{ 1000, "1,000" }, .{ 87132, "87,132" }, .{ 457094644, "457,094,644" } }) |c| try testing.expectEqualStrings(c[1], try number(a, c[0]));
    const now: i64 = 1_796_000_000;
    try testing.expect(std.mem.startsWith(u8, try moment(a, now, now), "Today, "));
    try testing.expectEqual("4 Dec 2023, 03:37:37".len, (try moment(a, 1_701_661_057, now)).len);
}

test "facts: other programs are heard whole or not at all" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const env: sys.Environ = .of(testing.environ);
    try testing.expectEqualStrings("hi", try output(a, env, "printf", &.{"hi"}));
    try testing.expectError(error.Failed, output(a, env, "false", &.{}));
    try testing.expectError(error.NotFound, output(a, env, "no-such-program", &.{}));
}
