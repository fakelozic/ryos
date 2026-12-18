//! Rescue copies: when folio must stop with unsaved changes (the window is gone, the frames keep
//! failing, or the session asks it to stop with SIGTERM, SIGHUP or SIGINT), the text is written
//! to a copy first, so nothing typed is lost.
//!
//! This is Emacs's emergency auto-save. When Emacs loses its display or gets SIGHUP or SIGTERM,
//! it writes each changed buffer to `#name#` beside the file. Where it can't write there, it
//! uses its own folder, with the file's absolute path in the name and each `/` turned into `!`.
//! Folio does the same, with its own folder in `$XDG_STATE_HOME/folio/rescued` (usually
//! `~/.local/state/folio/rescued`). The copy is readable by its owner only.
//!
//! A rescue copy is never replaced: when `#name#` is there, the next one is `#name#.2`, then
//! `.3`, up to `max_copies` (Vim moves on from .swp to .swo the same way). Emacs replaces its
//! `#name#`, which loses the first text when folio stops twice before it is looked at.
//!
//! When the file is opened again and a rescue copy newer than the file is found, the status bar
//! names the newest and says how many there are. Folio never deletes a rescue copy: the user
//! compares it with the file, then deletes it.

const std = @import("std");
const zui = @import("zui");
const core = @import("core");

const Io = std.Io;
const linux = std.os.linux;
const sys = zui.os.sys;
const disk = core.disk;
const Document = core.Document;

/// The most rescue copies of one file in one place: `#name#` and `#name#.2` to `#name#.99`.
pub const max_copies = 99;
/// What a number adds to a name, at most (".99").
const number_room = 3;

/// A path to a rescue copy, in a fixed buffer.
pub const Copy = struct {
    buf: [4096]u8 = undefined,
    len: usize = 0,

    pub fn path(c: *const Copy) []const u8 {
        return c.buf[0..c.len];
    }

    fn set(c: *Copy, parts: []const []const u8) error{NameTooLong}!void {
        c.len = 0;
        for (parts) |part| {
            if (c.len + part.len > c.buf.len) return error.NameTooLong;
            @memcpy(c.buf[c.len..][0..part.len], part);
            c.len += part.len;
        }
    }
};

/// The folder part of `path` ("." when there is none) and its last part.
fn split(path: []const u8) struct { []const u8, []const u8 } {
    const trimmed = std.mem.trimEnd(u8, path, "/");
    const slash = std.mem.findScalarLast(u8, trimmed, '/') orelse return .{ ".", trimmed };
    return .{ if (slash == 0) "/" else trimmed[0..slash], trimmed[slash + 1 ..] };
}

/// `#name#`, the copy's name beside the file. Null when it would be too long for one name.
pub fn besideName(path: []const u8, buf: *[linux.NAME_MAX]u8) ?[]const u8 {
    const name = split(path)[1];
    return std.fmt.bufPrint(buf, "#{s}#", .{name}) catch null;
}

/// The copy's name in folio's own folder: the absolute path with each `/` as `!`, between `#`s
/// ("#!home!me!notes!a.md#"). A path too long for one name keeps its end, after a hash of the
/// whole path so two long paths never share a copy; room is left for a number (`max_copies`).
pub fn stateName(absolute: []const u8, buf_whole: *[linux.NAME_MAX]u8) []const u8 {
    const buf = buf_whole[0 .. buf_whole.len - number_room];
    if (absolute.len + 2 <= buf.len) {
        buf[0] = '#';
        for (absolute, buf[1..][0..absolute.len]) |c, *o| o.* = if (c == '/') '!' else c;
        buf[absolute.len + 1] = '#';
        return buf[0 .. absolute.len + 2];
    }
    const head = std.fmt.bufPrint(buf, "#{x:0>16}", .{std.hash.Wyhash.hash(0, absolute)}) catch unreachable;
    const room = buf.len - head.len - 1;
    const tail = absolute[absolute.len - room ..];
    for (tail, buf[head.len..][0..room]) |c, *o| o.* = if (c == '/') '!' else c;
    buf[buf.len - 1] = '#';
    return buf[0..];
}

/// `path` made absolute against the current folder.
fn absolutePath(path: []const u8, buf: *[4096]u8) ![]const u8 {
    if (path.len > 0 and path[0] == '/') return path;
    var cwd_buf: [4096]u8 = undefined;
    const cwd = sys.currentFolder(&cwd_buf) catch return error.NoCurrentFolder;
    return std.fmt.bufPrint(buf, "{s}/{s}", .{ cwd, path }) catch error.NameTooLong;
}

/// folio's own folder for rescue copies, made if missing (owner only).
fn stateFolder(env: sys.Environ) !sys.Path {
    const base = try sys.appFolder(env, "XDG_STATE_HOME", ".local/state", "folio") orelse return error.NoHome;
    const folder = try sys.Path.join(&.{ base.slice(), "rescued" });
    sys.makePath(folder.slice(), 0o700) catch return error.CantMakeFolder;
    return folder;
}

/// What became of the text.
pub const Saved = union(enum) {
    /// Written; the path is in the `Copy`.
    written,
    /// Neither place took it: the error from beside the file, then from folio's folder.
    lost: struct { beside: anyerror, state: anyerror },
};

/// Writes `doc` to a rescue copy for the file at `path` (relative to the current folder, or
/// absolute): `#name#` beside it, else in folio's own folder. `out` gets the copy's absolute path.
pub fn save(io: Io, path: []const u8, doc: *const Document, env: sys.Environ, out: *Copy) Saved {
    var abs_buf: [4096]u8 = undefined;
    const abs = absolutePath(path, &abs_buf) catch |err| return .{ .lost = .{ .beside = err, .state = err } };
    const beside_err = if (besideCopy(io, abs, doc, out)) |_| return .written else |err| err;
    stateCopy(io, abs, doc, env, out) catch |err| return .{ .lost = .{ .beside = beside_err, .state = err } };
    return .written;
}

fn besideCopy(io: Io, abs: []const u8, doc: *const Document, out: *Copy) !void {
    var name_buf: [linux.NAME_MAX]u8 = undefined;
    const name = besideName(abs, &name_buf) orelse return error.NameTooLong;
    const folder = split(abs)[0];
    var dir = try Io.Dir.cwd().openDir(io, folder, .{});
    defer dir.close(io);
    var used_buf: [linux.NAME_MAX + 1]u8 = undefined;
    const used = try disk.writeCopy(dir, name, max_copies, doc, &used_buf);
    try out.set(&.{ folder, if (std.mem.eql(u8, folder, "/")) "" else "/", used });
}

fn stateCopy(io: Io, abs: []const u8, doc: *const Document, env: sys.Environ, out: *Copy) !void {
    const folder = try stateFolder(env);
    var name_buf: [linux.NAME_MAX]u8 = undefined;
    const name = stateName(abs, &name_buf);
    var dir = try Io.Dir.cwd().openDir(io, folder.slice(), .{});
    defer dir.close(io);
    var used_buf: [linux.NAME_MAX + 1]u8 = undefined;
    const used = try disk.writeCopy(dir, name, max_copies, doc, &used_buf);
    try out.set(&.{ folder.slice(), "/", used });
}

/// The rescue copies for the file at `path` newer than the file (all, when the file doesn't
/// exist), beside it and in folio's folder: how many, and the newest one's absolute path in `out`.
pub fn find(io: Io, path: []const u8, env: sys.Environ, out: *Copy) usize {
    var abs_buf: [4096]u8 = undefined;
    const abs = absolutePath(path, &abs_buf) catch return 0;
    const file_time: ?i96 = if (Io.Dir.cwd().statFile(io, abs, .{})) |st| st.mtime.nanoseconds else |_| null;
    var found: Found = .{ .out = out, .file_time = file_time };
    var name_buf: [linux.NAME_MAX]u8 = undefined;
    if (besideName(abs, &name_buf)) |name| found.scan(io, split(abs)[0], name);
    const base = (sys.appFolder(env, "XDG_STATE_HOME", ".local/state", "folio") catch return found.count) orelse return found.count;
    var folder: Copy = .{};
    folder.set(&.{ base.slice(), "/rescued" }) catch return found.count;
    found.scan(io, folder.path(), stateName(abs, &name_buf));
    return found.count;
}

const Found = struct {
    out: *Copy,
    file_time: ?i96,
    count: usize = 0,
    newest: ?i96 = null,

    /// `base`, `base.2`, ... in `folder`: every number, as the person may have deleted some.
    fn scan(f: *Found, io: Io, folder: []const u8, base: []const u8) void {
        var n: u32 = 1;
        while (n <= max_copies) : (n += 1) {
            var num_buf: [8]u8 = undefined;
            const number = if (n == 1) "" else std.fmt.bufPrint(&num_buf, ".{d}", .{n}) catch unreachable;
            var copy: Copy = .{};
            copy.set(&.{ folder, if (std.mem.eql(u8, folder, "/")) "" else "/", base, number }) catch return;
            const st = Io.Dir.cwd().statFile(io, copy.path(), .{ .follow_symlinks = false }) catch continue;
            if (st.kind != .file) continue;
            // The same time counts: timestamps come from a coarse clock, and a notice too many is
            // better than a rescue copy nobody hears of.
            if (f.file_time) |t| if (st.mtime.nanoseconds < t) continue;
            f.count += 1;
            if (f.newest == null or st.mtime.nanoseconds >= f.newest.?) {
                f.newest = st.mtime.nanoseconds;
                f.out.* = copy;
            }
        }
    }
};

// ── Tests ──

const testing = std.testing;

test "names: #name# beside the file; the absolute path with ! in folio's folder; a hash when too long" {
    var buf: [linux.NAME_MAX]u8 = undefined;
    try testing.expectEqualStrings("#a.md#", besideName("a.md", &buf).?);
    try testing.expectEqualStrings("#binsar.md#", besideName("journal/binsar.md", &buf).?);
    try testing.expectEqualStrings("#binsar.md#", besideName("/home/me/journal/binsar.md", &buf).?);
    try testing.expectEqualStrings(".", split("a.md")[0]);
    try testing.expectEqualStrings("/", split("/a.md")[0]);
    try testing.expectEqualStrings("journal", split("journal/a.md")[0]);
    // A name of 254 bytes has no room for two more.
    const long_name: [254]u8 = @splat('n');
    try testing.expect(besideName(&long_name, &buf) == null);

    try testing.expectEqualStrings("#!home!me!notes!a.md#", stateName("/home/me/notes/a.md", &buf));
    // Long paths: 255 bytes, a hash first, the end of the path kept, different for different paths.
    const deep: [500]u8 = @splat('d');
    var a_buf: [600]u8 = undefined;
    var b_buf: [600]u8 = undefined;
    const a = std.fmt.bufPrint(&a_buf, "/{s}/x/note.md", .{&deep}) catch unreachable;
    const b = std.fmt.bufPrint(&b_buf, "/{s}/y/note.md", .{&deep}) catch unreachable;
    const na = stateName(a, &buf);
    // Room is left for a number: ".99".
    try testing.expectEqual(@as(usize, linux.NAME_MAX - 3), na.len);
    try testing.expect(std.mem.endsWith(u8, na, "!x!note.md#"));
    try testing.expect(na[0] == '#' and std.mem.findScalar(u8, na[1..17], '!') == null);
    const keep = try testing.allocator.dupe(u8, na);
    defer testing.allocator.free(keep);
    try testing.expect(!std.mem.eql(u8, keep, stateName(b, &buf)));
}

/// A document whose text is `t`, with unsaved changes.
fn dirtyDoc(t: []const u8) !Document {
    var d: Document = try .init(testing.allocator, "");
    errdefer d.deinit();
    try d.replace(.{ .start = 0, .end = 0 }, t);
    return d;
}

fn tmpPath(tmp: *testing.TmpDir, name: []const u8, buf: *[4096]u8) ![]const u8 {
    var dir_buf: [4096]u8 = undefined;
    const n = try tmp.dir.realPath(testing.io, &dir_buf);
    return std.fmt.bufPrint(buf, "{s}/{s}", .{ dir_buf[0..n], name });
}

test "a rescue copy goes beside the file, private, BOM kept, and is found when the file opens again" {
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "a.md", .data = "old\n" });
    var path_buf: [4096]u8 = undefined;
    const path = try tmpPath(&tmp, "a.md", &path_buf);
    var d = try dirtyDoc("typed for an hour\n");
    defer d.deinit();
    d.bom = true;

    var out: Copy = .{};
    try testing.expect(save(io, path, &d, .empty, &out) == .written);
    try testing.expect(std.mem.endsWith(u8, out.path(), "/#a.md#"));
    const back = try tmp.dir.readFileAlloc(io, "#a.md#", testing.allocator, .limited(100));
    defer testing.allocator.free(back);
    try testing.expectEqualStrings("\xEF\xBB\xBFtyped for an hour\n", back);
    const st = try tmp.dir.statFile(io, "#a.md#", .{});
    try testing.expectEqual(@as(u32, 0o600), @as(u32, @intCast(st.permissions.toMode() & 0o777)));
    // Only the copy: the file and the folder are as they were.
    const file = try tmp.dir.readFileAlloc(io, "a.md", testing.allocator, .limited(100));
    defer testing.allocator.free(file);
    try testing.expectEqualStrings("old\n", file);

    var found: Copy = .{};
    try testing.expectEqual(@as(usize, 1), find(io, path, .empty, &found));
    try testing.expectEqualStrings(out.path(), found.path());
    // Once the file is newer (saved after), the copy is old news.
    const later: Io.Timestamp = .{ .nanoseconds = st.mtime.nanoseconds + std.time.ns_per_s };
    try tmp.dir.setTimestamps(io, "a.md", .{ .modify_timestamp = .{ .new = later } });
    try testing.expectEqual(@as(usize, 0), find(io, path, .empty, &found));
}

test "a symlink planted at #name# is left alone, not followed: the copy takes the next name" {
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "precious", .data = "keep me\n" });
    try tmp.dir.symLink(io, "precious", "#a.md#", .{});
    var path_buf: [4096]u8 = undefined;
    const path = try tmpPath(&tmp, "a.md", &path_buf);
    var d = try dirtyDoc("rescued\n");
    defer d.deinit();
    var out: Copy = .{};
    try testing.expect(save(io, path, &d, .empty, &out) == .written);
    try testing.expect(std.mem.endsWith(u8, out.path(), "/#a.md#.2"));
    const precious = try tmp.dir.readFileAlloc(io, "precious", testing.allocator, .limited(100));
    defer testing.allocator.free(precious);
    try testing.expectEqualStrings("keep me\n", precious);
    const st = try tmp.dir.statFile(io, "#a.md#", .{ .follow_symlinks = false });
    try testing.expectEqual(Io.File.Kind.sym_link, st.kind);
}

test "a second stop keeps the first rescue copy: #name#.2, and the newest is found (review F1-final 1)" {
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "a.md", .data = "old\n" });
    var path_buf: [4096]u8 = undefined;
    const path = try tmpPath(&tmp, "a.md", &path_buf);
    var first = try dirtyDoc("first draft\n");
    defer first.deinit();
    var second = try dirtyDoc("second\n");
    defer second.deinit();
    var out: Copy = .{};
    try testing.expect(save(io, path, &first, .empty, &out) == .written);
    try testing.expect(save(io, path, &second, .empty, &out) == .written);
    try testing.expect(std.mem.endsWith(u8, out.path(), "/#a.md#.2"));
    for ([_][2][]const u8{ .{ "#a.md#", "first draft\n" }, .{ "#a.md#.2", "second\n" } }) |c| {
        const back = try tmp.dir.readFileAlloc(io, c[0], testing.allocator, .limited(100));
        defer testing.allocator.free(back);
        try testing.expectEqualStrings(c[1], back);
    }
    // The newer of the two is named, and both are counted. (Same timestamps: the higher number.)
    const later: Io.Timestamp = .{ .nanoseconds = (try tmp.dir.statFile(io, "#a.md#", .{})).mtime.nanoseconds + std.time.ns_per_s };
    try tmp.dir.setTimestamps(io, "#a.md#.2", .{ .modify_timestamp = .{ .new = later } });
    var found: Copy = .{};
    try testing.expectEqual(@as(usize, 2), find(io, path, .empty, &found));
    try testing.expectEqualStrings(out.path(), found.path());
    // A copy deleted in the middle: the next stop fills the gap, and the others still count.
    try tmp.dir.deleteFile(io, "#a.md#");
    try testing.expectEqual(@as(usize, 1), find(io, path, .empty, &found));
    try testing.expect(save(io, path, &first, .empty, &out) == .written);
    try testing.expect(std.mem.endsWith(u8, out.path(), "/#a.md#"));
    try testing.expectEqual(@as(usize, 2), find(io, path, .empty, &found));
}

test "all 99 names taken beside the file: folio's own folder" {
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var path_buf: [4096]u8 = undefined;
    const path = try tmpPath(&tmp, "a.md", &path_buf);
    for (1..max_copies + 1) |n| {
        var name_buf: [16]u8 = undefined;
        const name = if (n == 1) "#a.md#" else try std.fmt.bufPrint(&name_buf, "#a.md#.{d}", .{n});
        try tmp.dir.writeFile(io, .{ .sub_path = name, .data = "older\n" });
    }
    var state_buf: [4096]u8 = undefined;
    const state = try tmpPath(&tmp, "state", &state_buf);
    var entry_buf: [4200]u8 = undefined;
    const entry = try std.fmt.bufPrintSentinel(&entry_buf, "XDG_STATE_HOME={s}", .{state}, 0);
    const block = [_:null]?[*:0]const u8{entry.ptr};
    const env: sys.Environ = .{ .block = &block };
    var d = try dirtyDoc("rescued\n");
    defer d.deinit();
    var out: Copy = .{};
    try testing.expect(save(io, path, &d, env, &out) == .written);
    try testing.expect(std.mem.startsWith(u8, out.path(), state));
    var found: Copy = .{};
    // No file: every copy counts.
    try testing.expectEqual(@as(usize, max_copies + 1), find(io, path, env, &found));
}

test "a folder that won't take it: folio's own folder; neither: lost, with both reasons" {
    const io = testing.io;
    if (linux.geteuid() == 0) return error.SkipZigTest;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDir(io, "ro", .default_dir);
    try tmp.dir.writeFile(io, .{ .sub_path = "ro/a.md", .data = "old\n" });
    try tmp.dir.setFilePermissions(io, "ro", .fromMode(0o555), .{});
    defer tmp.dir.setFilePermissions(io, "ro", .fromMode(0o755), .{}) catch {};
    var path_buf: [4096]u8 = undefined;
    const path = try tmpPath(&tmp, "ro/a.md", &path_buf);
    var state_buf: [4096]u8 = undefined;
    const state = try tmpPath(&tmp, "state", &state_buf);
    var entry_buf: [4200]u8 = undefined;
    const entry = try std.fmt.bufPrintSentinel(&entry_buf, "XDG_STATE_HOME={s}", .{state}, 0);
    const block = [_:null]?[*:0]const u8{entry.ptr};
    const env: sys.Environ = .{ .block = &block };
    var d = try dirtyDoc("rescued\n");
    defer d.deinit();

    var out: Copy = .{};
    try testing.expect(save(io, path, &d, env, &out) == .written);
    var want_buf: [4096]u8 = undefined;
    var name_buf: [linux.NAME_MAX]u8 = undefined;
    const want = try std.fmt.bufPrint(&want_buf, "{s}/folio/rescued/{s}", .{ state, stateName(path, &name_buf) });
    try testing.expectEqualStrings(want, out.path());
    const back = try Io.Dir.cwd().readFileAlloc(io, out.path(), testing.allocator, .limited(100));
    defer testing.allocator.free(back);
    try testing.expectEqualStrings("rescued\n", back);
    // Its folder is the owner's only.
    var folder_buf: [4096]u8 = undefined;
    const folder = try std.fmt.bufPrint(&folder_buf, "{s}/folio/rescued", .{state});
    const fst = try Io.Dir.cwd().statFile(io, folder, .{});
    try testing.expectEqual(@as(u32, 0o700), @as(u32, @intCast(fst.permissions.toMode() & 0o777)));
    var found: Copy = .{};
    try testing.expectEqual(@as(usize, 1), find(io, path, env, &found));
    try testing.expectEqualStrings(out.path(), found.path());

    // No home for folio's folder either.
    const r = save(io, path, &d, .empty, &out);
    try testing.expect(r == .lost);
    try testing.expectEqual(error.AccessDenied, r.lost.beside);
    try testing.expectEqual(error.NoHome, r.lost.state);
}
