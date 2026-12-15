//! Tests for disk.zig: loading, the safe save, links, every injected failure, and a torture
//! run of random failures and crashes. All of it in `std.testing.tmpDir` folders.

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

test "save: the folder sync after the rename" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    // EINVAL: this folder can't be synced. Not a failure.
    var f: disk.Faults = .{ .dir_fsync = .INVAL };
    try testing.expectEqual(@as(?disk.SaveError, null), try saveWith(tmp.dir, &f, false));
    // EIO: reported, though the new bytes are already in place.
    var g: disk.Faults = .{ .dir_fsync = .IO };
    try testing.expectEqual(@as(?disk.SaveError, error.InputOutput), try saveWith(tmp.dir, &g, false));
    try expectFile(tmp.dir, "f.md", "new and longer text\n");
    try testing.expectEqual(@as(usize, 0), try leftovers(tmp.dir));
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

/// One torture round: a file (plain, hard-linked or behind a symlink, or none yet), a random
/// failure or crash, then the target must hold the old bytes or the new ones, never a mix.
fn tortureRound(dir: std.Io.Dir, r: std.Random, old: []const u8, new: []const u8) !void {
    const shape = r.uintLessThan(u8, 4); // 0 plain, 1 hard link, 2 symlink, 3 new file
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
    var d: Document = try .init(gpa, "");
    defer d.deinit();
    try d.replace(.{ .start = 0, .end = 0 }, new);

    var f: disk.Faults = .{};
    switch (r.uintLessThan(u8, 4)) {
        0 => f.fail_call = r.uintLessThan(u32, 12),
        1 => f.crash_call = r.uintLessThan(u32, 12),
        2 => f.short_write = r.uintLessThan(u32, 6),
        else => f.full_write = r.uintLessThan(u32, 6),
    }
    f.errno = ([_]linux.E{ .IO, .NOSPC, .DQUOT, .ACCES, .FBIG })[r.uintLessThan(usize, 5)];
    const force = shape == 1;
    const result = disk.save(io, gpa, dir, path, &d, expected, .{ .faults = &f, .force = force });

    const got = read(dir, "t.md") catch |err| switch (err) {
        error.FileNotFound => {
            // Only a new file may still be missing, and only after a failure.
            try testing.expect(shape == 3 and std.meta.isError(result));
            try cleanTemps(dir, f.crashed);
            return;
        },
        else => return err,
    };
    defer gpa.free(got);
    if (result) |_| {
        try testing.expectEqualSlices(u8, new, got);
    } else |_| {
        const is_old = shape != 3 and std.mem.eql(u8, got, old);
        const is_new = std.mem.eql(u8, got, new);
        // A failure after the rename (the folder sync) leaves the new bytes.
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

test "torture: 400 rounds of random failures and crashes, never a mix" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var prng: std.Random.DefaultPrng = .init(0x70a7);
    const r = prng.random();
    var old_buf: [3000]u8 = undefined;
    var new_buf: [3000]u8 = undefined;
    for (0..400) |_| {
        const old = old_buf[0..r.uintLessThan(usize, old_buf.len)];
        const new = new_buf[0..r.uintLessThan(usize, new_buf.len)];
        r.bytes(old);
        r.bytes(new);
        // Never the same, so "old or new" means something.
        if (std.mem.eql(u8, old, new)) continue;
        try tortureRound(tmp.dir, r, old, new);
    }
}
