//! Tests for disk.zig: loading, the safe save, links, every injected failure, the order of a
//! save's calls, and a torture run that fails or crashes each call of each kind of save. All of it in `std.testing.tmpDir` folders.

const std = @import("std");
const disk = @import("disk.zig");
const Document = @import("Document.zig");

const linux = std.os.linux;
const testing = std.testing;
const gpa = testing.allocator;
const io = testing.io;

fn write(dir: std.Io.Dir, name: []const u8, data: []const u8) !void {
    try dir.writeFile(io, .{ .sub_path = name, .data = data });
}

fn read(dir: std.Io.Dir, name: []const u8) ![]u8 {
    return dir.readFileAlloc(io, name, gpa, .limited(128 << 20));
}

fn expectFile(dir: std.Io.Dir, name: []const u8, want: []const u8) !void {
    const got = try read(dir, name);
    defer gpa.free(got);
    try testing.expectEqualSlices(u8, want, got);
}

fn statOf(dir: std.Io.Dir, name: []const u8) !linux.Statx {
    const z = try gpa.dupeSentinel(u8, name, 0);
    defer gpa.free(z);
    var st: linux.Statx = undefined;
    const rc = linux.statx(dir.handle, z, linux.AT.SYMLINK_NOFOLLOW, .{ .TYPE = true, .MODE = true, .NLINK = true, .INO = true, .UID = true, .SIZE = true, .MTIME = true }, &st);
    if (linux.errno(rc) != .SUCCESS) return error.StatFailed;
    return st;
}

/// Leftover temporary and backup files.
fn leftovers(dir: std.Io.Dir) !usize {
    var d = try dir.openDir(io, ".", .{ .iterate = true });
    defer d.close(io);
    var it = d.iterate();
    var n: usize = 0;
    while (try it.next(io)) |e| {
        if (std.mem.startsWith(u8, e.name, ".folio-")) n += 1;
    }
    return n;
}

/// Loads `name`, makes a document of it, and replaces its text with `text`.
const Loaded = struct {
    opened: disk.Opened,
    doc: Document,

    fn init(dir: std.Io.Dir, name: []const u8, text: []const u8) !Loaded {
        const opened = try disk.load(io, gpa, dir, name);
        errdefer gpa.free(opened.bytes);
        var doc: Document = try .init(gpa, opened.bytes);
        errdefer doc.deinit();
        try doc.replace(.{ .start = 0, .end = doc.len() }, text);
        return .{ .opened = opened, .doc = doc };
    }

    fn deinit(l: *Loaded) void {
        l.doc.deinit();
        gpa.free(l.opened.bytes);
    }
};

fn newDoc(text: []const u8) !Document {
    var d: Document = try .init(gpa, "");
    errdefer d.deinit();
    try d.replace(.{ .start = 0, .end = 0 }, text);
    return d;
}

test "load: bytes, identity and what can't be edited" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const text = "\xEF\xBB\xBFone\r\ntwo\n";
    try write(tmp.dir, "a.md", text);
    const o = try disk.load(io, gpa, tmp.dir, "a.md");
    defer gpa.free(o.bytes);
    try testing.expectEqualStrings(text, o.bytes);
    try testing.expectEqual(@as(?disk.Problem, null), o.problem);
    const st = try statOf(tmp.dir, "a.md");
    try testing.expectEqual(st.ino, o.identity.inode);
    try testing.expectEqual(@as(u64, st.dev_major) << 32 | st.dev_minor, o.identity.device);
    try testing.expect(o.identity.device != 0);
    try testing.expectEqual(@as(u64, text.len), o.identity.size);
    try testing.expectEqual(@as(i96, st.mtime.sec) * std.time.ns_per_s + st.mtime.nsec, o.identity.mtime_ns);
    try testing.expectEqual(disk.hash(&.{text}), o.identity.hash);
    try testing.expectEqual(o.identity, try disk.identify(io, gpa, tmp.dir, "a.md"));

    try write(tmp.dir, "bin", "ab\x00cd");
    const b = try disk.load(io, gpa, tmp.dir, "bin");
    defer gpa.free(b.bytes);
    try testing.expectEqual(@as(?disk.Problem, .binary), b.problem);
    try write(tmp.dir, "latin1", "caf\xe9");
    const l = try disk.load(io, gpa, tmp.dir, "latin1");
    defer gpa.free(l.bytes);
    try testing.expectEqual(@as(?disk.Problem, .not_utf8), l.problem);
    try write(tmp.dir, "empty", "");
    const e = try disk.load(io, gpa, tmp.dir, "empty");
    defer gpa.free(e.bytes);
    try testing.expectEqual(@as(usize, 0), e.bytes.len);

    // Too big: a sparse file, so nothing is really written; it isn't read either.
    {
        var f = try tmp.dir.createFile(io, "big", .{});
        defer f.close(io);
        _ = linux.ftruncate(f.handle, disk.max_bytes + 1);
    }
    const big = try disk.load(io, gpa, tmp.dir, "big");
    defer gpa.free(big.bytes);
    try testing.expectEqual(@as(?disk.Problem, .too_big), big.problem);
    try testing.expectEqual(@as(usize, 0), big.bytes.len);
    try testing.expectEqual(@as(u64, disk.max_bytes + 1), big.identity.size);
}

test "load: errors" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try testing.expectError(error.FileNotFound, disk.load(io, gpa, tmp.dir, "missing"));
    try testing.expectError(error.BadPathName, disk.load(io, gpa, tmp.dir, "a\x00b"));
    try testing.expectError(error.BadPathName, disk.load(io, gpa, tmp.dir, ""));
    try tmp.dir.createDir(io, "sub", .default_dir);
    try testing.expectError(error.IsDir, disk.load(io, gpa, tmp.dir, "sub"));
    try write(tmp.dir, "f", "x");
    try testing.expectError(error.NotDir, disk.load(io, gpa, tmp.dir, "f/x"));
    // A fifo would block a plain read for ever.
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.mknodat(tmp.dir.handle, "fifo", linux.S.IFIFO | 0o600, 0)));
    try testing.expectError(error.NotSupported, disk.load(io, gpa, tmp.dir, "fifo"));
    try tmp.dir.symLink(io, "loop2", "loop1", .{});
    try tmp.dir.symLink(io, "loop1", "loop2", .{});
    try testing.expectError(error.SymLinkLoop, disk.load(io, gpa, tmp.dir, "loop1"));
    if (linux.geteuid() != 0) {
        try write(tmp.dir, "secret", "x");
        _ = linux.fchmodat(tmp.dir.handle, "secret", 0);
        try testing.expectError(error.AccessDenied, disk.load(io, gpa, tmp.dir, "secret"));
    }
    var name: [300]u8 = undefined;
    @memset(&name, 'n');
    try testing.expectError(error.NameTooLong, disk.load(io, gpa, tmp.dir, &name));
    // Through a symlink: the target's bytes.
    try tmp.dir.symLink(io, "f", "to-f", .{});
    const o = try disk.load(io, gpa, tmp.dir, "to-f");
    defer gpa.free(o.bytes);
    try testing.expectEqualStrings("x", o.bytes);
}

test "save: edit, save, reload: the same bytes, BOM and CRLF kept, a fresh identity" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try write(tmp.dir, "a.md", "\xEF\xBB\xBFhi\r\nthere\n");
    var l: Loaded = try .init(tmp.dir, "a.md", "hi!\r\nthere\n");
    defer l.deinit();
    const id = try disk.save(io, gpa, tmp.dir, "a.md", &l.doc, l.opened.identity, .{});
    try expectFile(tmp.dir, "a.md", "\xEF\xBB\xBFhi!\r\nthere\n");
    try testing.expectEqual(try disk.identify(io, gpa, tmp.dir, "a.md"), id);
    try testing.expect(id.inode != l.opened.identity.inode);
    try testing.expectEqual(@as(usize, 0), try leftovers(tmp.dir));
    // Saving again against the new identity works; against the old one it doesn't.
    try l.doc.replace(.{ .start = 0, .end = 0 }, ">");
    try testing.expectError(error.ChangedOnDisk, disk.save(io, gpa, tmp.dir, "a.md", &l.doc, l.opened.identity, .{}));
    _ = try disk.save(io, gpa, tmp.dir, "a.md", &l.doc, id, .{});
    try expectFile(tmp.dir, "a.md", "\xEF\xBB\xBF>hi!\r\nthere\n");
}

test "save: changed, deleted or created on disk is refused unless forced" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try write(tmp.dir, "a.md", "one\n");
    var l: Loaded = try .init(tmp.dir, "a.md", "mine\n");
    defer l.deinit();
    // Changed by someone else, same size: only the hash can tell.
    try write(tmp.dir, "a.md", "two\n");
    try testing.expectError(error.ChangedOnDisk, disk.save(io, gpa, tmp.dir, "a.md", &l.doc, l.opened.identity, .{}));
    try expectFile(tmp.dir, "a.md", "two\n");
    try testing.expectEqual(@as(usize, 0), try leftovers(tmp.dir));
    _ = try disk.save(io, gpa, tmp.dir, "a.md", &l.doc, l.opened.identity, .{ .force = true });
    try expectFile(tmp.dir, "a.md", "mine\n");
    // The disk holds what was read no longer, even though it is exactly the new text.
    try testing.expectError(error.ChangedOnDisk, disk.save(io, gpa, tmp.dir, "a.md", &l.doc, l.opened.identity, .{}));
    // Deleted.
    try tmp.dir.deleteFile(io, "a.md");
    try testing.expectError(error.ChangedOnDisk, disk.save(io, gpa, tmp.dir, "a.md", &l.doc, l.opened.identity, .{}));
    try testing.expectError(error.FileNotFound, tmp.dir.access(io, "a.md", .{}));
    _ = try disk.save(io, gpa, tmp.dir, "a.md", &l.doc, l.opened.identity, .{ .force = true });
    try expectFile(tmp.dir, "a.md", "mine\n");
    // A new document (no identity) where a file appeared.
    var d = try newDoc("new\n");
    defer d.deinit();
    try testing.expectError(error.ChangedOnDisk, disk.save(io, gpa, tmp.dir, "a.md", &d, null, .{}));
    try expectFile(tmp.dir, "a.md", "mine\n");
}

test "save: a new file is created, with the usual permissions; a missing folder is an error" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var d = try newDoc("fresh\n");
    defer d.deinit();
    const id = try disk.save(io, gpa, tmp.dir, "new.md", &d, null, .{});
    try expectFile(tmp.dir, "new.md", "fresh\n");
    try testing.expectEqual(@as(u64, 6), id.size);
    const st = try statOf(tmp.dir, "new.md");
    // 0666 less the umask, which never takes the owner's read and write.
    try testing.expect(st.mode & 0o600 == 0o600 and st.mode & 0o111 == 0);
    try testing.expectError(error.FileNotFound, disk.save(io, gpa, tmp.dir, "nope/new.md", &d, null, .{}));
    try tmp.dir.createDir(io, "sub", .default_dir);
    _ = try disk.save(io, gpa, tmp.dir, "sub/deep.md", &d, null, .{});
    try expectFile(tmp.dir, "sub/deep.md", "fresh\n");
    try testing.expectError(error.IsDir, disk.save(io, gpa, tmp.dir, "sub", &d, null, .{ .force = true }));
    try testing.expectError(error.IsDir, disk.save(io, gpa, tmp.dir, "sub/", &d, null, .{ .force = true }));
    try testing.expectError(error.BadPathName, disk.save(io, gpa, tmp.dir, "", &d, null, .{}));
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.mknodat(tmp.dir.handle, "fifo", linux.S.IFIFO | 0o600, 0)));
    try testing.expectError(error.NotSupported, disk.save(io, gpa, tmp.dir, "fifo", &d, null, .{ .force = true }));
    try write(tmp.dir, "plain", "x");
    try testing.expectError(error.NotDir, disk.save(io, gpa, tmp.dir, "plain/x", &d, null, .{}));
}

test "save: permission bits and extended attributes are kept" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try write(tmp.dir, "a.sh", "old");
    _ = linux.fchmodat(tmp.dir.handle, "a.sh", 0o751);
    // A user attribute on the file, if the filesystem takes them.
    const z = try tmp.dir.realPathFileAlloc(io, "a.sh", gpa);
    defer gpa.free(z);
    const xattr = linux.errno(linux.setxattr(z, "user.folio", "kept", 4, 0)) == .SUCCESS;
    var l: Loaded = try .init(tmp.dir, "a.sh", "new");
    defer l.deinit();
    _ = try disk.save(io, gpa, tmp.dir, "a.sh", &l.doc, l.opened.identity, .{});
    const st = try statOf(tmp.dir, "a.sh");
    try testing.expectEqual(@as(u16, 0o751), st.mode & 0o7777);
    try testing.expectEqual(linux.getuid(), st.uid);
    if (xattr) {
        var value: [16]u8 = undefined;
        const n = linux.getxattr(z, "user.folio", &value, value.len);
        try testing.expectEqual(linux.E.SUCCESS, linux.errno(n));
        try testing.expectEqualStrings("kept", value[0..n]);
    }
}

/// An attribute of the file `name` in `dir`, or null.
fn attribute(dir: std.Io.Dir, name: []const u8, key: [*:0]const u8, buf: []u8) !?[]const u8 {
    const z = try dir.realPathFileAlloc(io, name, gpa);
    defer gpa.free(z);
    const n = linux.getxattr(z, key, buf.ptr, buf.len);
    return if (linux.errno(n) == .SUCCESS) buf[0..n] else null;
}
fn setAttribute(dir: std.Io.Dir, name: []const u8, key: [*:0]const u8, value: []const u8) !void {
    const z = try dir.realPathFileAlloc(io, name, gpa);
    defer gpa.free(z);
    // Not every filesystem takes them, or ones as long.
    if (linux.errno(linux.setxattr(z, key, value.ptr, value.len, 0)) != .SUCCESS) return error.SkipZigTest;
}

test "save: a long extended attribute is kept, and so are many of them" {
    const long = try gpa.alloc(u8, 64 << 10);
    defer gpa.free(long);
    const buf = try gpa.alloc(u8, 64 << 10);
    defer gpa.free(buf);
    for (long, 0..) |*c, i| c.* = @truncate(i *% 31 +% i / 251);
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    for ([_]usize{ 4095, 4096, 4097, 8192, 15_000, 64 << 10 }, 0..) |len, at| {
        try write(tmp.dir, "a.md", "old");
        // The longest are more than some filesystems take.
        setAttribute(tmp.dir, "a.md", "user.folio", long[0..len]) catch |err| if (at < 3) return err else break;
        var l: Loaded = try .init(tmp.dir, "a.md", "new");
        defer l.deinit();
        var report: disk.Report = .{};
        _ = try disk.save(io, gpa, tmp.dir, "a.md", &l.doc, l.opened.identity, .{ .report = &report });
        try expectFile(tmp.dir, "a.md", "new");
        try testing.expectEqualSlices(u8, long[0..len], (try attribute(tmp.dir, "a.md", "user.folio", buf)).?);
        try testing.expect(!report.bare);
        try tmp.dir.deleteFile(io, "a.md");
    }
    // Names that together are longer than 4 KB.
    try write(tmp.dir, "b.md", "old");
    var key: [200]u8 = undefined;
    const many = 30;
    for (0..many) |i| try setAttribute(tmp.dir, "b.md", try std.fmt.bufPrintSentinel(&key, "user.{d:0>180}", .{i}, 0), &.{@intCast(i)});
    var l: Loaded = try .init(tmp.dir, "b.md", "new");
    defer l.deinit();
    _ = try disk.save(io, gpa, tmp.dir, "b.md", &l.doc, l.opened.identity, .{});
    for (0..many) |i| try testing.expectEqualSlices(u8, &.{@intCast(i)}, (try attribute(tmp.dir, "b.md", try std.fmt.bufPrintSentinel(&key, "user.{d:0>180}", .{i}, 0), buf)).?);
}

test "save: an attribute that can't be kept is a warning, the save stands" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try write(tmp.dir, "a.md", "old");
    try setAttribute(tmp.dir, "a.md", "user.folio", "kept");
    var l: Loaded = try .init(tmp.dir, "a.md", "new");
    defer l.deinit();
    var f: disk.Faults = .{ .attribute = .NOSPC };
    var report: disk.Report = .{};
    const id = try disk.save(io, gpa, tmp.dir, "a.md", &l.doc, l.opened.identity, .{ .faults = &f, .report = &report });
    try testing.expect(report.bare);
    try expectFile(tmp.dir, "a.md", "new");
    // Nothing is left to lose: the next save has nothing to say.
    _ = try disk.save(io, gpa, tmp.dir, "a.md", &l.doc, id, .{ .report = &report });
    try testing.expect(!report.bare);
}

test "save: through a symlink the link stays a link and its target changes" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDir(io, "notes", .default_dir);
    try write(tmp.dir, "notes/real.md", "old\n");
    try tmp.dir.symLink(io, "notes/real.md", "rel-link", .{});
    try tmp.dir.symLink(io, "rel-link", "chain", .{});
    try tmp.dir.symLink(io, "real.md", "notes/inner", .{});
    var l: Loaded = try .init(tmp.dir, "chain", "new\n");
    defer l.deinit();
    _ = try disk.save(io, gpa, tmp.dir, "chain", &l.doc, l.opened.identity, .{});
    try expectFile(tmp.dir, "notes/real.md", "new\n");
    try testing.expectEqual(linux.S.IFLNK, (try statOf(tmp.dir, "chain")).mode & linux.S.IFMT);
    try testing.expectEqual(linux.S.IFLNK, (try statOf(tmp.dir, "rel-link")).mode & linux.S.IFMT);
    // A link inside a folder is read relative to that folder.
    try l.doc.replace(.{ .start = 0, .end = 0 }, "+");
    _ = try disk.save(io, gpa, tmp.dir, "notes/inner", &l.doc, null, .{ .force = true });
    try expectFile(tmp.dir, "notes/real.md", "+new\n");
    try testing.expectEqual(linux.S.IFLNK, (try statOf(tmp.dir, "notes/inner")).mode & linux.S.IFMT);
    // An absolute link.
    var abs_buf: [std.fs.max_path_bytes]u8 = undefined;
    const n = try tmp.dir.realPathFile(io, "notes/real.md", &abs_buf);
    try tmp.dir.symLink(io, abs_buf[0..n], "abs", .{});
    _ = try disk.save(io, gpa, tmp.dir, "abs", &l.doc, null, .{ .force = true });
    try testing.expectEqual(linux.S.IFLNK, (try statOf(tmp.dir, "abs")).mode & linux.S.IFMT);
    // A dangling link: its target is created.
    try tmp.dir.symLink(io, "notes/later.md", "dangling", .{});
    var d = try newDoc("later\n");
    defer d.deinit();
    _ = try disk.save(io, gpa, tmp.dir, "dangling", &d, null, .{});
    try expectFile(tmp.dir, "notes/later.md", "later\n");
    // A loop.
    try tmp.dir.symLink(io, "loop-b", "loop-a", .{});
    try tmp.dir.symLink(io, "loop-a", "loop-b", .{});
    try testing.expectError(error.SymLinkLoop, disk.save(io, gpa, tmp.dir, "loop-a", &d, null, .{ .force = true }));
    try testing.expectEqual(@as(usize, 0), try leftovers(tmp.dir));
}

test "save: hard links are refused, and a forced save writes in place" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try write(tmp.dir, "a.md", "shared\n");
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.linkat(tmp.dir.handle, "a.md", tmp.dir.handle, "b.md", 0)));
    var l: Loaded = try .init(tmp.dir, "a.md", "changed in place\n");
    defer l.deinit();
    try testing.expectError(error.HardLinked, disk.save(io, gpa, tmp.dir, "a.md", &l.doc, l.opened.identity, .{}));
    try expectFile(tmp.dir, "a.md", "shared\n");
    const id = try disk.save(io, gpa, tmp.dir, "a.md", &l.doc, l.opened.identity, .{ .force = true });
    try expectFile(tmp.dir, "a.md", "changed in place\n");
    try expectFile(tmp.dir, "b.md", "changed in place\n");
    try testing.expectEqual(l.opened.identity.inode, id.inode);
    try testing.expectEqual(@as(u32, 2), (try statOf(tmp.dir, "a.md")).nlink);
    try testing.expectEqual(@as(usize, 0), try leftovers(tmp.dir));
    try testing.expectEqual(try disk.identify(io, gpa, tmp.dir, "b.md"), id);
}

/// Saves "new" over a file holding "original" with `faults`; returns the error, if any.
fn saveWith(dir: std.Io.Dir, faults: *disk.Faults, force: bool) !?disk.SaveError {
    try write(dir, "f.md", "original\n");
    var l: Loaded = try .init(dir, "f.md", "new and longer text\n");
    defer l.deinit();
    const result = disk.save(io, gpa, dir, "f.md", &l.doc, l.opened.identity, .{ .faults = faults, .force = force });
    if (result) |_| return null else |err| return @as(?disk.SaveError, err);
}

test "save: each injected failure before the rename leaves the original and no temporary file" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const cases = [_]struct { disk.Faults, disk.SaveError }{
        .{ .{ .full_write = 0 }, error.NoSpaceLeft },
        .{ .{ .create = .ACCES }, error.AccessDenied },
        .{ .{ .create = .NOSPC }, error.NoSpaceLeft },
        .{ .{ .create = .ROFS }, error.ReadOnlyFileSystem },
        .{ .{ .fsync = .IO }, error.InputOutput },
        .{ .{ .fsync = .NOSPC }, error.NoSpaceLeft },
        .{ .{ .rename = .IO }, error.InputOutput },
        .{ .{ .rename = .DQUOT }, error.DiskQuota },
        .{ .{ .fail_call = 2, .errno = .PERM }, error.AccessDenied }, // the chmod
        .{ .{ .fail_call = 1, .errno = .FBIG }, error.FileTooBig }, // the write
    };
    for (cases) |c| {
        var f = c[0];
        try testing.expectEqual(@as(?disk.SaveError, c[1]), try saveWith(tmp.dir, &f, false));
        try expectFile(tmp.dir, "f.md", "original\n");
        try testing.expectEqual(@as(usize, 0), try leftovers(tmp.dir));
    }
}

test "save: a full disk refuses :w; :w! writes in place, or puts the original back (review F1-final 2)" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    // No room for the temporary file: refused, nothing left behind.
    var f: disk.Faults = .{ .full_write = 0 };
    try testing.expectEqual(@as(?disk.SaveError, error.NoSpaceLeft), try saveWith(tmp.dir, &f, false));
    try expectFile(tmp.dir, "f.md", "original\n");
    try testing.expectEqual(@as(usize, 0), try leftovers(tmp.dir));
    for ([_]linux.E{ .NOSPC, .DQUOT }) |e| {
        // Forced: the same file (in place, same inode), with the new text, no backup file.
        const before = try disk.identify(io, gpa, tmp.dir, "f.md");
        f = .{ .create = e };
        try testing.expectEqual(@as(?disk.SaveError, null), try saveWith(tmp.dir, &f, true));
        try expectFile(tmp.dir, "f.md", "new and longer text\n");
        try testing.expectEqual(before.inode, (try disk.identify(io, gpa, tmp.dir, "f.md")).inode);
        try testing.expectEqual(@as(usize, 0), try leftovers(tmp.dir));
    }
    // Forced, and the write in place runs out of room too: the original is put back.
    // Calls: 0 create, 1 the temporary's write (full), 2 truncate, 3 the write in place.
    f = .{ .full_write = 0, .fail_call = 3, .errno = .NOSPC };
    try testing.expectEqual(@as(?disk.SaveError, error.NoSpaceLeft), try saveWith(tmp.dir, &f, true));
    try expectFile(tmp.dir, "f.md", "original\n");
    try testing.expectEqual(@as(usize, 0), try leftovers(tmp.dir));
    // A new file has nothing to write in place: refused even when forced.
    var l: Loaded = try .init(tmp.dir, "f.md", "x\n");
    defer l.deinit();
    f = .{ .full_write = 0 };
    try testing.expectError(error.NoSpaceLeft, disk.save(io, gpa, tmp.dir, "new.md", &l.doc, null, .{ .faults = &f, .force = true }));
    try testing.expectError(error.FileNotFound, tmp.dir.statFile(io, "new.md", .{}));
}

test "save: short writes are finished" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var f: disk.Faults = .{ .short_write = 0 };
    try testing.expectEqual(@as(?disk.SaveError, null), try saveWith(tmp.dir, &f, false));
    try expectFile(tmp.dir, "f.md", "new and longer text\n");
    try testing.expect(f.writes >= 2);
    // Every write short, on a bigger file with a BOM, in pieces around the gap.
    var d: Document = try .init(gpa, "\xEF\xBB\xBF");
    defer d.deinit();
    var big: [5000]u8 = undefined;
    for (&big, 0..) |*b, i| b.* = 'a' + @as(u8, @intCast(i % 26));
    try d.replace(.{ .start = 0, .end = 0 }, &big);
    try d.replace(.{ .start = 100, .end = 100 }, "\r\n");
    var want: std.ArrayList(u8) = .empty;
    defer want.deinit(gpa);
    try want.appendSlice(gpa, "\xEF\xBB\xBF");
    for (d.bytes(.{ .start = 0, .end = d.len() })) |p| try want.appendSlice(gpa, p);
    for (0..30) |i| {
        var g: disk.Faults = .{ .short_write = @intCast(i) };
        _ = try disk.save(io, gpa, tmp.dir, "big.md", &d, null, .{ .faults = &g, .force = true });
        try expectFile(tmp.dir, "big.md", want.items);
    }
}

test "save: a change between the check and the rename is caught" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const Meddler = struct {
        dir: std.Io.Dir,
        fn run(ctx: *anyopaque) void {
            const m: *@This() = @ptrCast(@alignCast(ctx));
            // In place, as another editor might, so the inode stays the same.
            var file = m.dir.openFile(io, "f.md", .{ .mode = .write_only }) catch unreachable;
            defer file.close(io);
            _ = linux.pwrite(file.handle, "ORIGINAL", 8, 0);
        }
    };
    var m: Meddler = .{ .dir = tmp.dir };
    var f: disk.Faults = .{ .before_rename = .{ .ctx = &m, .run = Meddler.run } };
    try testing.expectEqual(@as(?disk.SaveError, error.ChangedOnDisk), try saveWith(tmp.dir, &f, false));
    try expectFile(tmp.dir, "f.md", "ORIGINAL\n");
    try testing.expectEqual(@as(usize, 0), try leftovers(tmp.dir));
    // A new file that someone else creates meanwhile is not replaced.
    const Creator = struct {
        dir: std.Io.Dir,
        fn run(ctx: *anyopaque) void {
            const c: *@This() = @ptrCast(@alignCast(ctx));
            c.dir.writeFile(io, .{ .sub_path = "n.md", .data = "theirs" }) catch unreachable;
        }
    };
    var c: Creator = .{ .dir = tmp.dir };
    var g: disk.Faults = .{ .before_rename = .{ .ctx = &c, .run = Creator.run } };
    var d = try newDoc("mine");
    defer d.deinit();
    try testing.expectError(error.ChangedOnDisk, disk.save(io, gpa, tmp.dir, "n.md", &d, null, .{ .faults = &g }));
    try expectFile(tmp.dir, "n.md", "theirs");
    try testing.expectEqual(@as(usize, 0), try leftovers(tmp.dir));
    // Forced, it is replaced.
    try tmp.dir.deleteFile(io, "n.md");
    var h: disk.Faults = .{ .before_rename = .{ .ctx = &c, .run = Creator.run } };
    _ = try disk.save(io, gpa, tmp.dir, "n.md", &d, null, .{ .faults = &h, .force = true });
    try expectFile(tmp.dir, "n.md", "mine");
    try testing.expectEqual(@as(usize, 0), try leftovers(tmp.dir));
}

test "save: the folder sync after the rename: EIO is a warning, the save stands (review C11)" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    // EINVAL: this folder can't be synced. Not even a warning.
    var f: disk.Faults = .{ .dir_fsync = .INVAL };
    try write(tmp.dir, "f.md", "original\n");
    var l: Loaded = try .init(tmp.dir, "f.md", "new and longer text\n");
    defer l.deinit();
    var report: disk.Report = .{};
    _ = try disk.save(io, gpa, tmp.dir, "f.md", &l.doc, l.opened.identity, .{ .faults = &f, .report = &report });
    try testing.expect(!report.unsynced);
    // EIO: the new bytes are in place and the identity is theirs, so the next save works.
    try write(tmp.dir, "f.md", "original\n");
    var l2: Loaded = try .init(tmp.dir, "f.md", "new and longer text\n");
    defer l2.deinit();
    var g: disk.Faults = .{ .dir_fsync = .IO };
    const id = try disk.save(io, gpa, tmp.dir, "f.md", &l2.doc, l2.opened.identity, .{ .faults = &g, .report = &report });
    try testing.expect(report.unsynced);
    try expectFile(tmp.dir, "f.md", "new and longer text\n");
    try testing.expectEqual(try disk.identify(io, gpa, tmp.dir, "f.md"), id);
    try l2.doc.replace(.{ .start = 0, .end = 0 }, "+");
    _ = try disk.save(io, gpa, tmp.dir, "f.md", &l2.doc, id, .{ .report = &report });
    try testing.expect(!report.unsynced); // each save starts a fresh report
    try testing.expectEqual(@as(usize, 0), try leftovers(tmp.dir));
}

test "save: the identity is the file written, even if it is gone by name right after (review C9)" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const Remove = struct {
        dir: std.Io.Dir,
        fn run(ctx: *anyopaque) void {
            const r: *@This() = @ptrCast(@alignCast(ctx));
            r.dir.deleteFile(io, "f.md") catch unreachable;
        }
    };
    var remove: Remove = .{ .dir = tmp.dir };
    try write(tmp.dir, "f.md", "original\n");
    var l: Loaded = try .init(tmp.dir, "f.md", "new\n");
    defer l.deinit();
    var f: disk.Faults = .{ .after_rename = .{ .ctx = &remove, .run = Remove.run } };
    const id = try disk.save(io, gpa, tmp.dir, "f.md", &l.doc, l.opened.identity, .{ .faults = &f });
    try testing.expectEqual(@as(u64, 4), id.size);
    try testing.expectEqual(disk.hash(&.{"new\n"}), id.hash);
    try testing.expect(id.inode != l.opened.identity.inode);
}

test "save: in place, a failed write puts the original back and removes the backup" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    for ([_]disk.Faults{
        .{ .full_write = 1 }, // the first write to the file (write 0 is the backup)
        .{ .fsync = .IO }, // the backup's sync: the file is never touched
        .{ .fail_call = 3, .errno = .IO }, // the truncate
        .{ .create = .ACCES }, // no room for a backup: nothing happens
    }) |faults| {
        try write(tmp.dir, "a.md", "original\n");
        _ = linux.unlinkat(tmp.dir.handle, "b.md", 0);
        try testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.linkat(tmp.dir.handle, "a.md", tmp.dir.handle, "b.md", 0)));
        var l: Loaded = try .init(tmp.dir, "a.md", "new\n");
        defer l.deinit();
        var f = faults;
        try testing.expect(std.meta.isError(disk.save(io, gpa, tmp.dir, "a.md", &l.doc, l.opened.identity, .{ .force = true, .faults = &f })));
        try expectFile(tmp.dir, "a.md", "original\n");
        try expectFile(tmp.dir, "b.md", "original\n");
        try testing.expectEqual(@as(usize, 0), try leftovers(tmp.dir));
    }
}

test "save: a read-only file is refused unless forced, which keeps it read-only (review C3)" {
    if (linux.geteuid() == 0) return error.SkipZigTest; // root may write anything
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try write(tmp.dir, "ro.md", "protected\n");
    _ = linux.fchmodat(tmp.dir.handle, "ro.md", 0o444);
    var l: Loaded = try .init(tmp.dir, "ro.md", "overwritten\n");
    defer l.deinit();
    try testing.expectError(error.ReadOnlyFile, disk.save(io, gpa, tmp.dir, "ro.md", &l.doc, l.opened.identity, .{}));
    try expectFile(tmp.dir, "ro.md", "protected\n");
    // Vim's :w! writes it and leaves its permissions as they were.
    _ = try disk.save(io, gpa, tmp.dir, "ro.md", &l.doc, l.opened.identity, .{ .force = true });
    try expectFile(tmp.dir, "ro.md", "overwritten\n");
    try testing.expectEqual(@as(u16, 0o444), (try statOf(tmp.dir, "ro.md")).mode & 0o7777);
    try testing.expectEqual(@as(usize, 0), try leftovers(tmp.dir));
}

test "save: a writable file in a read-only folder: its own error; forced, written in place (review C4)" {
    if (linux.geteuid() == 0) return error.SkipZigTest;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDir(io, "ro", .default_dir);
    try write(tmp.dir, "ro/f.md", "old\n");
    var l: Loaded = try .init(tmp.dir, "ro/f.md", "new and longer\n");
    defer l.deinit();
    _ = linux.fchmodat(tmp.dir.handle, "ro", 0o555);
    defer _ = linux.fchmodat(tmp.dir.handle, "ro", 0o755);
    try testing.expectError(error.FolderNotWritable, disk.save(io, gpa, tmp.dir, "ro/f.md", &l.doc, l.opened.identity, .{}));
    try expectFile(tmp.dir, "ro/f.md", "old\n");
    const id = try disk.save(io, gpa, tmp.dir, "ro/f.md", &l.doc, l.opened.identity, .{ .force = true });
    try expectFile(tmp.dir, "ro/f.md", "new and longer\n");
    try testing.expectEqual(l.opened.identity.inode, id.inode);
    try testing.expectEqual(try disk.identify(io, gpa, tmp.dir, "ro/f.md"), id);
    var sub = try tmp.dir.openDir(io, "ro", .{});
    defer sub.close(io);
    try testing.expectEqual(@as(usize, 0), try leftovers(sub));
    // A new file there still can't be made: plain "permission denied".
    var d = try newDoc("x\n");
    defer d.deinit();
    try testing.expectError(error.AccessDenied, disk.save(io, gpa, tmp.dir, "ro/new.md", &d, null, .{ .force = true }));
}

test "save: when the owner can't be kept, the file is written in place and stays theirs (review C2)" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    // EPERM from fchown is what anyone but the owner and root gets (probed for real in
    // zui-stress/folio-f1-fix with a user namespace); here it is injected.
    var f: disk.Faults = .{ .chown = .PERM };
    try write(tmp.dir, "f.md", "theirs\n");
    _ = linux.fchmodat(tmp.dir.handle, "f.md", 0o664);
    var l: Loaded = try .init(tmp.dir, "f.md", "edited, and longer\n");
    defer l.deinit();
    const id = try disk.save(io, gpa, tmp.dir, "f.md", &l.doc, l.opened.identity, .{ .faults = &f });
    try expectFile(tmp.dir, "f.md", "edited, and longer\n");
    try testing.expectEqual(l.opened.identity.inode, id.inode); // the same file: owner, group, label kept
    try testing.expectEqual(@as(u16, 0o664), (try statOf(tmp.dir, "f.md")).mode & 0o7777);
    try testing.expectEqual(try disk.identify(io, gpa, tmp.dir, "f.md"), id);
    try testing.expectEqual(@as(usize, 0), try leftovers(tmp.dir));

    // Changed by someone else just before the write in place: refused, and nothing written.
    const Change = struct {
        dir: std.Io.Dir,
        fn run(ctx: *anyopaque) void {
            const c: *@This() = @ptrCast(@alignCast(ctx));
            write(c.dir, "f.md", "their edit\n") catch unreachable;
        }
    };
    var change: Change = .{ .dir = tmp.dir };
    var l2: Loaded = try .init(tmp.dir, "f.md", "mine\n");
    defer l2.deinit();
    var g: disk.Faults = .{ .chown = .PERM, .before_rename = .{ .ctx = &change, .run = Change.run } };
    try testing.expectError(error.ChangedOnDisk, disk.save(io, gpa, tmp.dir, "f.md", &l2.doc, l2.opened.identity, .{ .faults = &g }));
    try expectFile(tmp.dir, "f.md", "their edit\n");
    try testing.expectEqual(@as(usize, 0), try leftovers(tmp.dir));
}

test "save: the SELinux label is kept (review C5)" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try write(tmp.dir, "a.md", "old\n");
    const z = try tmp.dir.realPathFileAlloc(io, "a.md", gpa);
    defer gpa.free(z);
    // Relabel the file to another type we may set (as `chcon -t user_tmp_t` does). Without
    // SELinux, or where that isn't allowed, there is nothing to test.
    var label: [256]u8 = undefined;
    const n = linux.getxattr(z, "security.selinux", &label, label.len);
    if (linux.errno(n) != .SUCCESS) return error.SkipZigTest;
    const old = std.mem.trimEnd(u8, label[0..n], "\x00");
    var fields = std.mem.splitScalar(u8, old, ':');
    const user = fields.next() orelse return error.SkipZigTest;
    const role = fields.next() orelse return error.SkipZigTest;
    const kind = fields.next() orelse return error.SkipZigTest;
    const other = if (std.mem.eql(u8, kind, "user_tmp_t")) "user_home_t" else "user_tmp_t";
    var want_buf: [256]u8 = undefined;
    const want = try std.fmt.bufPrint(&want_buf, "{s}:{s}:{s}:{s}", .{ user, role, other, fields.rest() });
    if (linux.errno(linux.setxattr(z, "security.selinux", want.ptr, want.len, 0)) != .SUCCESS) return error.SkipZigTest;
    var l: Loaded = try .init(tmp.dir, "a.md", "new\n");
    defer l.deinit();
    const id = try disk.save(io, gpa, tmp.dir, "a.md", &l.doc, l.opened.identity, .{});
    try testing.expect(id.inode != l.opened.identity.inode); // a rename, not a write in place
    const m = linux.getxattr(z, "security.selinux", &label, label.len);
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(m));
    try testing.expectEqualStrings(want, std.mem.trimEnd(u8, label[0..m], "\x00"));
}

test "save: in place, when putting the original back fails too, the backup is kept and named (review C8)" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try write(tmp.dir, "a.md", "original\n");
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.linkat(tmp.dir.handle, "a.md", tmp.dir.handle, "b.md", 0)));
    var l: Loaded = try .init(tmp.dir, "a.md", "new\n");
    defer l.deinit();
    var f: disk.Faults = .{ .full_write = 1, .restore_fails = true };
    var report: disk.Report = .{};
    try testing.expectError(error.NoSpaceLeft, disk.save(io, gpa, tmp.dir, "a.md", &l.doc, l.opened.identity, .{ .force = true, .faults = &f, .report = &report }));
    const name = report.backup() orelse return error.TestExpectedBackup;
    try testing.expect(std.mem.startsWith(u8, name, ".folio-") and std.mem.endsWith(u8, name, ".bak"));
    try expectFile(tmp.dir, name, "original\n");
    try testing.expectEqual(@as(usize, 1), try leftovers(tmp.dir));
    // Whatever went well, a new save says nothing of an old backup.
    try tmp.dir.deleteFile(io, name);
    try write(tmp.dir, "c.md", "c\n");
    var l2: Loaded = try .init(tmp.dir, "c.md", "c2\n");
    defer l2.deinit();
    _ = try disk.save(io, gpa, tmp.dir, "c.md", &l2.doc, l2.opened.identity, .{ .report = &report });
    try testing.expectEqual(@as(?[]const u8, null), report.backup());
}

test "save: 40 symlinks in a row are followed, 41 are a loop, as when the kernel opens it (review C10)" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try write(tmp.dir, "end.md", "x\n");
    var name_buf: [16]u8 = undefined;
    var to_buf: [16]u8 = undefined;
    // l1 -> end.md, l2 -> l1, ... l41 -> l40.
    for (1..42) |i| {
        const name = try std.fmt.bufPrint(&name_buf, "l{d}", .{i});
        const to = if (i == 1) "end.md" else try std.fmt.bufPrint(&to_buf, "l{d}", .{i - 1});
        try tmp.dir.symLink(io, to, name, .{});
    }
    var d = try newDoc("y\n");
    defer d.deinit();
    // The kernel opens through 40 and not 41: load agrees, and so must save.
    const ok = try disk.load(io, gpa, tmp.dir, "l40");
    gpa.free(ok.bytes);
    try testing.expectError(error.SymLinkLoop, disk.load(io, gpa, tmp.dir, "l41"));
    _ = try disk.save(io, gpa, tmp.dir, "l40", &d, null, .{ .force = true });
    try expectFile(tmp.dir, "end.md", "y\n");
    try testing.expectError(error.SymLinkLoop, disk.save(io, gpa, tmp.dir, "l41", &d, null, .{ .force = true }));
}

test "describe: a sentence for every save and load error" {
    inline for (comptime @typeInfo(disk.SaveError).error_set.error_names.?) |name| {
        const err = @field(anyerror, name);
        if (err != error.Unexpected) try testing.expect(!std.mem.eql(u8, disk.describe(err), "Unexpected error"));
    }
    inline for (comptime @typeInfo(disk.LoadError).error_set.error_names.?) |name| {
        const err = @field(anyerror, name);
        if (err != error.Unexpected) try testing.expect(!std.mem.eql(u8, disk.describe(err), "Unexpected error"));
    }
}

/// A document holding `text` with its gap in the middle, so a save writes it in two pieces.
fn splitDoc(text: []const u8) !Document {
    const h = text.len / 2;
    var d: Document = try .init(gpa, "");
    errdefer d.deinit();
    try d.replace(.{ .start = 0, .end = 0 }, text[h..]);
    try d.replace(.{ .start = 0, .end = 0 }, text[0..h]);
    return d;
}

/// `fd` was synced after its last change (write, chown or truncate) in `t`: a sync of `fd`
/// comes after them all.
fn syncedIn(t: []const disk.Faults.Call, fd: linux.fd_t) bool {
    var changed: ?usize = null;
    var synced: ?usize = null;
    for (t, 0..) |c, i| if (c.fd == fd) switch (c.step) {
        .write, .chown, .truncate => changed = i,
        .sync => synced = i,
        else => {},
    };
    const s = synced orelse return false;
    return if (changed) |w| s > w else true;
}

/// What a power cut may leave, judged from the calls a save made: a file is synced before it
/// is renamed into place; the backup is written and synced before the file is truncated; a
/// save that succeeds made exactly one of those two steps, synced what it wrote, and (unless it
/// reported otherwise) synced the folder after a rename.
fn expectPowerCutSafe(f: *const disk.Faults, ok: bool, report: *const disk.Report) !void {
    try testing.expect(f.logged <= f.log.len);
    const t = f.trace();
    var replaced: ?usize = null;
    for (t, 0..) |c, i| switch (c.step) {
        .rename => {
            try testing.expect(syncedIn(t[0..i], c.fd));
            replaced = i;
        },
        .truncate => {
            // The backup is the file written first after the last create.
            const k = std.mem.lastIndexOfScalar(disk.Faults.Step, steps(t[0..i]).slice(), .create) orelse
                return error.TestUnexpectedResult;
            // An empty original makes an empty backup: nothing written, nothing to sync.
            const w = for (t[k..i]) |o| {
                if (o.step == .write) break o.fd;
            } else null;
            if (w) |fd| try testing.expect(fd != c.fd and syncedIn(t[0..i], fd));
            replaced = i;
        },
        else => {},
    };
    if (!ok) return;
    var n: usize = 0;
    for (t) |c| n += @intFromBool(c.step == .rename or c.step == .truncate);
    try testing.expectEqual(@as(usize, 1), n);
    const at = replaced.?;
    try testing.expect(syncedIn(t, t[at].fd));
    if (t[at].step == .rename and !report.unsynced) {
        for (t[at..]) |c| {
            if (c.step == .sync_folder) break;
        } else return error.TestUnexpectedResult;
    }
}

const Steps = struct {
    buf: [64]disk.Faults.Step = undefined,
    len: usize = 0,
    fn slice(s: *const Steps) []const disk.Faults.Step {
        return s.buf[0..s.len];
    }
};

fn steps(t: []const disk.Faults.Call) Steps {
    var s: Steps = .{};
    for (t) |c| {
        s.buf[s.len] = c.step;
        s.len += 1;
    }
    return s;
}

test "save: the calls in order: written, synced, renamed, folder synced; in place the backup first (review C6)" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var d = try splitDoc("new text, written in two pieces\n");
    defer d.deinit();
    var report: disk.Report = .{};

    // Over a file: its owner kept, then synced, then renamed.
    try write(tmp.dir, "a.md", "old\n");
    var f: disk.Faults = .{};
    _ = try disk.save(io, gpa, tmp.dir, "a.md", &d, try disk.identify(io, gpa, tmp.dir, "a.md"), .{ .faults = &f, .report = &report });
    try testing.expectEqualSlices(disk.Faults.Step, &.{ .create, .write, .write, .chown, .sync, .rename, .sync_folder }, steps(f.trace()).slice());
    for (f.trace()[1..6]) |c| try testing.expectEqual(f.trace()[1].fd, c.fd);
    try testing.expect(f.trace()[6].fd != f.trace()[1].fd);
    try expectPowerCutSafe(&f, true, &report);

    // A new file: nothing to take the owner from.
    f = .{};
    _ = try disk.save(io, gpa, tmp.dir, "b.md", &d, null, .{ .faults = &f, .report = &report });
    try testing.expectEqualSlices(disk.Faults.Step, &.{ .create, .write, .write, .sync, .rename, .sync_folder }, steps(f.trace()).slice());
    try expectPowerCutSafe(&f, true, &report);

    // In place (a hard link): the backup written and synced, then the file truncated, written, synced.
    try write(tmp.dir, "c.md", "old\n");
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.linkat(tmp.dir.handle, "c.md", tmp.dir.handle, "c2.md", 0)));
    f = .{};
    _ = try disk.save(io, gpa, tmp.dir, "c.md", &d, null, .{ .faults = &f, .report = &report, .force = true });
    try testing.expectEqualSlices(disk.Faults.Step, &.{ .create, .write, .sync, .truncate, .write, .write, .sync }, steps(f.trace()).slice());
    const t = f.trace();
    try testing.expect(t[1].fd == t[2].fd and t[3].fd == t[4].fd and t[4].fd == t[5].fd and t[5].fd == t[6].fd);
    try testing.expect(t[1].fd != t[3].fd);
    try expectPowerCutSafe(&f, true, &report);
    try expectFile(tmp.dir, "c2.md", "new text, written in two pieces\n");
    try testing.expectEqual(@as(usize, 0), try leftovers(tmp.dir));
}

const Fault = union(enum) { fail: u32, crash: u32, short: u32, full: u32 };

/// One torture round: a file (plain, hard-linked or behind a symlink, or none yet) and one
/// fault. The target must then hold the old bytes or the new ones, never a mix; the calls made
/// must be safe against a power cut; and a fault that fired is never quietly ignored.
fn tortureRound(dir: std.Io.Dir, shape: u8, old: []const u8, new: []const u8, fault: ?Fault) !disk.Faults {
    _ = linux.unlinkat(dir.handle, "t.md", 0);
    _ = linux.unlinkat(dir.handle, "other", 0);
    _ = linux.unlinkat(dir.handle, "link", 0);
    if (shape != 3) try write(dir, "t.md", old);
    if (shape == 1) _ = linux.linkat(dir.handle, "t.md", dir.handle, "other", 0);
    if (shape == 2) try dir.symLink(io, "t.md", "link", .{});
    const path = if (shape == 2) "link" else "t.md";

    var expected: ?disk.Identity = null;
    if (shape != 3) {
        const o = try disk.load(io, gpa, dir, path);
        gpa.free(o.bytes);
        expected = o.identity;
    }
    var d = try splitDoc(new);
    defer d.deinit();

    var f: disk.Faults = .{};
    if (fault) |which| switch (which) {
        .fail => |n| {
            f.fail_call = n;
            f.errno = ([_]linux.E{ .IO, .NOSPC, .DQUOT, .ACCES, .FBIG })[n % 5];
        },
        .crash => |n| f.crash_call = n,
        .short => |k| f.short_write = k,
        .full => |k| f.full_write = k,
    };
    var report: disk.Report = .{};
    const force = shape == 1;
    const result = disk.save(io, gpa, dir, path, &d, expected, .{ .faults = &f, .force = force, .report = &report });

    // The fault fired, and an error came of it, but for a short write (finished) and the
    // folder sync (a warning).
    if (fault) |which| switch (which) {
        .fail => |n| {
            try testing.expect(f.calls > n);
            if (!std.meta.isError(result)) try testing.expect(report.unsynced);
        },
        // What a dead program returns doesn't matter; what it left on disk does.
        .crash => try testing.expect(f.crashed),
        .short => |k| {
            try testing.expect(f.writes > k);
            _ = try result;
        },
        .full => |k| {
            try testing.expect(f.writes > k);
            try testing.expect(std.meta.isError(result));
        },
    };
    try expectPowerCutSafe(&f, !std.meta.isError(result) and !f.crashed, &report);

    const got = read(dir, "t.md") catch |err| switch (err) {
        error.FileNotFound => {
            // Only a new file may still be missing, and only after a failure.
            try testing.expect(shape == 3 and std.meta.isError(result));
            try cleanTemps(dir, f.crashed);
            return f;
        },
        else => return err,
    };
    defer gpa.free(got);
    if (!std.meta.isError(result) and !f.crashed) {
        try testing.expectEqualSlices(u8, new, got);
    } else {
        const is_old = shape != 3 and std.mem.eql(u8, got, old);
        const is_new = std.mem.eql(u8, got, new);
        try testing.expect(is_old or is_new or (shape == 1 and f.crashed and try backupHolds(dir, old)));
    }
    if (shape == 2) try testing.expectEqual(linux.S.IFLNK, (try statOf(dir, "link")).mode & linux.S.IFMT);
    if (shape == 1) {
        // Both names still see one file.
        const other = try read(dir, "other");
        defer gpa.free(other);
        try testing.expectEqualSlices(u8, got, other);
    }
    try cleanTemps(dir, f.crashed);
    return f;
}

fn backupHolds(dir: std.Io.Dir, want: []const u8) !bool {
    var d = try dir.openDir(io, ".", .{ .iterate = true });
    defer d.close(io);
    var it = d.iterate();
    while (try it.next(io)) |e| {
        if (!std.mem.startsWith(u8, e.name, ".folio-")) continue;
        const b = try read(dir, e.name);
        defer gpa.free(b);
        if (std.mem.eql(u8, b, want)) return true;
    }
    return false;
}

/// No temporary file is left unless the save "crashed"; then remove them for the next round.
fn cleanTemps(dir: std.Io.Dir, crashed: bool) !void {
    var d = try dir.openDir(io, ".", .{ .iterate = true });
    defer d.close(io);
    var it = d.iterate();
    var names: std.ArrayList([]u8) = .empty;
    defer {
        for (names.items) |n| gpa.free(n);
        names.deinit(gpa);
    }
    while (try it.next(io)) |e| {
        if (std.mem.startsWith(u8, e.name, ".folio-")) try names.append(gpa, try gpa.dupe(u8, e.name));
    }
    if (!crashed) try testing.expectEqual(@as(usize, 0), names.items.len);
    for (names.items) |n| try dir.deleteFile(io, n);
}

test "torture: every call of every kind of save fails, crashes, or writes short (review C6)" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var prng: std.Random.DefaultPrng = .init(0x70a7);
    const r = prng.random();
    var old_buf: [3000]u8 = undefined;
    var new_buf: [3000]u8 = undefined;
    r.bytes(&old_buf);
    r.bytes(&new_buf);
    const pairs = [_][2][]const u8{
        .{ old_buf[0..2999], new_buf[0..1234] },
        .{ old_buf[0..10], new_buf[0..3000] },
        .{ "", new_buf[0..500] },
        .{ old_buf[0..700], "" },
    };
    var rounds: usize = 0;
    var faulted: usize = 0;
    for (0..4) |s| for (pairs) |p| {
        const shape: u8 = @intCast(s);
        // A clean save first: how many calls and writes this kind of save makes.
        const clean = try tortureRound(tmp.dir, shape, p[0], p[1], null);
        try testing.expect(clean.calls >= 3);
        for (0..clean.calls) |n| {
            _ = try tortureRound(tmp.dir, shape, p[0], p[1], .{ .fail = @intCast(n) });
            _ = try tortureRound(tmp.dir, shape, p[0], p[1], .{ .crash = @intCast(n) });
            faulted += 2;
        }
        for (0..clean.writes) |k| {
            _ = try tortureRound(tmp.dir, shape, p[0], p[1], .{ .short = @intCast(k) });
            _ = try tortureRound(tmp.dir, shape, p[0], p[1], .{ .full = @intCast(k) });
            faulted += 2;
        }
        rounds += 1;
    };
    try testing.expectEqual(@as(usize, 16), rounds);
    // Each of these rounds checked that its fault fired.
    try testing.expectEqual(@as(usize, 252), faulted);
}
