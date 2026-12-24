//! What was copied, as it lies on the disk: one file for each thing, never changed again, and an index with
//! their order. In memory a thing is the same bytes, so that writing it is only a copy.

const std = @import("std");
const zui = @import("zui");
const sys = zui.os.sys;
const private_file = zui.os.private_file;
const linux = std.os.linux;
const Allocator = std.mem.Allocator;

/// The forms a thing is kept in. `preview` is our own: a small PNG of a picture.
pub const Kind = enum(u8) {
    preview,
    text,
    html,
    /// Files as addresses, one on each line.
    uris,
    /// The same for GNOME's file managers, with "copy" in front.
    files,
    png,
    jpeg,

    /// What apps call it. The first is the best one.
    pub fn names(k: Kind) []const []const u8 {
        return switch (k) {
            .preview => &.{},
            .text => &.{ "text/plain;charset=utf-8", "UTF8_STRING", "text/plain", "TEXT", "STRING" },
            .html => &.{"text/html"},
            .uris => &.{"text/uri-list"},
            .files => &.{"x-special/gnome-copied-files"},
            .png => &.{"image/png"},
            .jpeg => &.{"image/jpeg"},
        };
    }
    pub fn of(name: []const u8) ?Kind {
        for (std.enums.values(Kind)) |k| for (k.names()) |n| if (std.mem.eql(u8, n, name)) return k;
        return null;
    }
};

pub const What = enum(u8) { text, files, picture };

pub const Form = struct { kind: Kind, at: u64, len: u64 };
pub const most_forms = 4;

/// The head of a thing's file.
pub const Facts = struct {
    what: What,
    count: u8,
    /// The first is what it is; the others say the same in other words.
    forms: [most_forms]Form = @splat(.{ .kind = .text, .at = 0, .len = 0 }),
    /// All of the file.
    size: u64,
    /// The dots of a picture.
    px: [2]u32 = .{ 0, 0 },
    /// Two things with the same mark are the same.
    mark: u64,

    pub fn form(f: *const Facts, kind: Kind) ?Form {
        for (f.forms[0..f.count]) |q| if (q.kind == kind) return q;
        return null;
    }
    pub fn same(a: *const Facts, b: *const Facts) bool {
        return a.what == b.what and a.mark == b.mark and a.forms[0].kind == b.forms[0].kind and a.forms[0].len == b.forms[0].len;
    }
};

const magic = "RyoClip1";
pub const head_size = 8 + 8 + 8 + 8 + most_forms * 16 + 8;

pub const Part = struct { kind: Kind, bytes: []const u8 };

/// Puts it together. The first part is what it is.
pub fn pack(gpa: Allocator, what: What, px: [2]u32, parts: []const Part) error{OutOfMemory}![]u8 {
    std.debug.assert(parts.len > 0 and parts.len <= most_forms);
    var size: usize = head_size;
    for (parts) |p| size += p.bytes.len;
    const out = try gpa.alloc(u8, size);
    @memset(out[0..head_size], 0);
    @memcpy(out[0..8], magic);
    out[8] = @backingInt(what);
    out[9] = @intCast(parts.len);
    std.mem.writeInt(u32, out[16..20], px[0], .little);
    std.mem.writeInt(u32, out[20..24], px[1], .little);
    std.mem.writeInt(u64, out[24..32], std.hash.Wyhash.hash(@backingInt(what), parts[0].bytes), .little);
    var at: usize = head_size;
    for (parts, 0..) |p, i| {
        out[32 + i * 16] = @backingInt(p.kind);
        std.mem.writeInt(u64, out[40 + i * 16 ..][0..8], p.bytes.len, .little);
        @memcpy(out[at..][0..p.bytes.len], p.bytes);
        at += p.bytes.len;
    }
    std.mem.writeInt(u64, out[head_size - 8 ..][0..8], std.hash.Wyhash.hash(0, out[0 .. head_size - 8]), .little);
    return out;
}

/// Reads the head of a file that is `size` long. Null: it isn't one of ours, or not all of it is there.
pub fn facts(b: []const u8, size: u64) ?Facts {
    if (b.len < head_size or !std.mem.eql(u8, b[0..8], magic)) return null;
    if (std.mem.readInt(u64, b[head_size - 8 ..][0..8], .little) != std.hash.Wyhash.hash(0, b[0 .. head_size - 8])) return null;
    var f: Facts = .{
        .what = std.enums.fromInt(What, b[8]) orelse return null,
        .count = b[9],
        .size = size,
        .px = .{ std.mem.readInt(u32, b[16..20], .little), std.mem.readInt(u32, b[20..24], .little) },
        .mark = std.mem.readInt(u64, b[24..32], .little),
    };
    if (f.count == 0 or f.count > most_forms) return null;
    var at: u64 = head_size;
    for (f.forms[0..f.count], 0..) |*q, i| {
        const len = std.mem.readInt(u64, b[40 + i * 16 ..][0..8], .little);
        if (len > size) return null;
        q.* = .{ .kind = std.enums.fromInt(Kind, b[32 + i * 16]) orelse return null, .at = at, .len = len };
        at += len;
    }
    return if (at == size) f else null;
}

// ── what is seen of it ───────────────────────────────────────────────────────────────────────

/// So much of a text is looked through and shown.
pub const most_words = 16 << 10;

/// The words of a thing: a text in one line, or the names of files. From `gpa`.
pub fn wordsOf(gpa: Allocator, what: What, bytes: []const u8) error{OutOfMemory}![]const u8 {
    var out: Words = .{ .gpa = gpa };
    errdefer out.list.deinit(gpa);
    switch (what) {
        .picture => {},
        .text => try out.add(bytes, false),
        .files => {
            var lines = std.mem.tokenizeAny(u8, bytes, "\r\n");
            while (lines.next()) |line| if (line[0] != '#') {
                if (out.list.items.len > 0) try out.list.appendSlice(gpa, ", ");
                if (std.mem.cutPrefix(u8, line, "file://")) |place| {
                    const path = std.mem.trimEnd(u8, place, "/");
                    try out.add(if (path.len == 0) "/" else path[if (std.mem.findScalarLast(u8, path, '/')) |i| i + 1 else 0..], true);
                } else try out.add(line, false);
                if (out.list.items.len >= most_words) break;
            };
        },
    }
    while (out.list.items.len > 0 and out.list.items[out.list.items.len - 1] == ' ') _ = out.list.pop();
    return out.list.toOwnedSlice(gpa);
}

const Words = struct {
    gpa: Allocator,
    list: std.ArrayList(u8) = .empty,

    /// `coded`: "%20" stands for a space.
    fn add(w: *Words, bytes: []const u8, coded: bool) !void {
        var i: usize = 0;
        while (i < bytes.len and w.list.items.len < most_words) {
            // One letter, which can be made of up to four such bytes.
            var b: [4]u8 = undefined;
            var ends: [4]usize = undefined;
            var n: usize = 0;
            var at = i;
            while (n < 4 and at < bytes.len) : (n += 1) {
                if (coded and bytes[at] == '%' and at + 2 < bytes.len) {
                    if (std.fmt.parseInt(u8, bytes[at + 1 ..][0..2], 16)) |v| {
                        b[n] = v;
                        at += 3;
                    } else |_| {
                        b[n] = '%';
                        at += 1;
                    }
                } else {
                    b[n] = bytes[at];
                    at += 1;
                }
                ends[n] = at;
            }
            const len = std.unicode.utf8ByteSequenceLength(b[0]) catch 0;
            const code: ?u21 = if (len == 0 or len > n) null else std.unicode.utf8Decode(b[0..len]) catch null;
            i = ends[if (code != null) len - 1 else 0];
            switch (code orelse 0xfffd) {
                '\t', '\n', '\r', 0x0b, 0x0c, ' ', 0xa0, 0x2028, 0x2029 => {
                    if (w.list.items.len > 0 and w.list.items[w.list.items.len - 1] != ' ') try w.list.append(w.gpa, ' ');
                },
                // What can't be seen, or turns the letters around it.
                0...8, 0x0e...0x1f, 0x7f...0x9f, 0x200b, 0x200e, 0x200f, 0x202a...0x202e, 0x2060...0x2069, 0xfeff => {},
                0xfffd => try w.list.appendSlice(w.gpa, "\u{fffd}"),
                else => try w.list.appendSlice(w.gpa, b[0..len]),
            }
        }
    }
};

/// "#e07040": its colour.
pub fn colorOf(words: []const u8) ?u24 {
    if (words.len != 7 or words[0] != '#') return null;
    for (words[1..]) |c| if (!std.ascii.isHex(c)) return null;
    return std.fmt.parseInt(u24, words[1..], 16) catch null;
}

// ── the index ────────────────────────────────────────────────────────────────────────────────

pub const Entry = struct { number: u64, at: i64 };
pub const Index = struct {
    /// The newest one is what was on the clipboard.
    there: bool = false,
    /// The last time it was emptied from Settings (`Prefs.clip.cleared`).
    cleared: u64 = 0,
    /// The newest first.
    list: []const Entry = &.{},
};
pub const most_entries = 1000;
const index_magic = "RyoClipI";

pub fn packIndex(gpa: Allocator, x: Index) error{OutOfMemory}![]u8 {
    const n: usize = @min(x.list.len, most_entries);
    const out = try gpa.alloc(u8, 32 + n * 16);
    @memcpy(out[0..8], index_magic);
    std.mem.writeInt(u32, out[8..12], @intCast(n), .little);
    std.mem.writeInt(u32, out[12..16], @intFromBool(x.there), .little);
    std.mem.writeInt(u64, out[16..24], x.cleared, .little);
    for (x.list[0..n], 0..) |e, i| {
        std.mem.writeInt(u64, out[24 + i * 16 ..][0..8], e.number, .little);
        std.mem.writeInt(i64, out[32 + i * 16 ..][0..8], e.at, .little);
    }
    const end = out.len - 8;
    std.mem.writeInt(u64, out[end..][0..8], std.hash.Wyhash.hash(0, out[0..end]), .little);
    return out;
}
pub fn readIndex(gpa: Allocator, b: []const u8) error{OutOfMemory}!?Index {
    if (b.len < 32 or b.len % 16 != 0 or !std.mem.eql(u8, b[0..8], index_magic)) return null;
    const end = b.len - 8;
    if (std.mem.readInt(u64, b[end..][0..8], .little) != std.hash.Wyhash.hash(0, b[0..end])) return null;
    const n = std.mem.readInt(u32, b[8..12], .little);
    if (n > most_entries or b.len != 32 + @as(usize, n) * 16) return null;
    const list = try gpa.alloc(Entry, n);
    for (list, 0..) |*e, i| e.* = .{
        .number = std.mem.readInt(u64, b[24 + i * 16 ..][0..8], .little),
        .at = std.mem.readInt(i64, b[32 + i * 16 ..][0..8], .little),
    };
    return .{ .there = std.mem.readInt(u32, b[12..16], .little) & 1 != 0, .cleared = std.mem.readInt(u64, b[16..24], .little), .list = list };
}

// ── the folder ───────────────────────────────────────────────────────────────────────────────

/// Where it all lies. Only this account can look in.
pub fn folderOf(env: sys.Environ) ?sys.Path {
    const state = (sys.appFolder(env, "XDG_STATE_HOME", ".local/state", "ryo") catch return null) orelse return null;
    return sys.Path.join(&.{ state.slice(), "clipboard" }) catch null;
}
pub fn pathOf(folder: *const sys.Path, number: u64) ?sys.Path {
    var b: [16]u8 = undefined;
    return sys.Path.join(&.{ folder.slice(), std.fmt.bufPrint(&b, "{x:0>16}", .{number}) catch unreachable }) catch null;
}
fn indexPath(folder: *const sys.Path) ?sys.Path {
    return sys.Path.join(&.{ folder.slice(), "index" }) catch null;
}

pub fn writeThing(folder: *const sys.Path, number: u64, bytes: []const u8) !void {
    const path = pathOf(folder, number) orelse return error.NameTooLong;
    try sys.makePath(folder.slice(), 0o700);
    try private_file.replaceQuick(path.slice(), bytes);
}
/// The one that has to be right after a power cut, so it waits for the disk.
pub fn writeIndex(folder: *const sys.Path, bytes: []const u8) !void {
    const path = indexPath(folder) orelse return error.NameTooLong;
    try sys.makePath(folder.slice(), 0o700);
    try private_file.replace(path.slice(), bytes);
}

/// Opens a thing. It stays readable when its file is taken away meanwhile.
pub fn openThing(folder: *const sys.Path, number: u64) !sys.fd_t {
    const path = pathOf(folder, number) orelse return error.NameTooLong;
    const fd = try sys.open(path.z(), .{ .ACCMODE = .RDONLY, .CLOEXEC = true, .NOFOLLOW = true, .NONBLOCK = true }, 0);
    errdefer sys.close(fd);
    if ((try sys.fstat(fd)).kind != .file) return error.NotFound;
    return fd;
}

/// Reads at a place of a file: so much that `out` is full, or all there is.
pub fn readAt(fd: sys.fd_t, out: []u8, at: u64) !usize {
    var n: usize = 0;
    while (n < out.len) {
        const got = sys.check(linux.pread(fd, out[n..].ptr, out.len - n, @intCast(at + n))) catch |e| switch (e) {
            error.Interrupted => continue,
            else => return e,
        };
        if (got == 0) break;
        n += got;
    }
    return n;
}

/// The numbers of the files there, and what else of ours was left lying about is taken away.
fn numbers(gpa: Allocator, folder: *const sys.Path) !std.ArrayList(u64) {
    var list: std.ArrayList(u64) = .empty;
    errdefer list.deinit(gpa);
    const dir = sys.open(folder.z(), .{ .ACCMODE = .RDONLY, .DIRECTORY = true, .CLOEXEC = true }, 0) catch |e| return if (e == error.NotFound) list else e;
    defer sys.close(dir);
    var buf: [8192]u8 align(8) = undefined;
    while (true) {
        const n = try sys.check(linux.getdents64(dir, &buf, buf.len));
        if (n == 0) return list;
        var i: usize = 0;
        while (i < n) {
            const e: *align(1) linux.dirent64 = @ptrCast(&buf[i]);
            const name = std.mem.sliceTo(@as([*:0]const u8, @ptrCast(&buf[i + @offsetOf(linux.dirent64, "name")])), 0);
            i += e.reclen;
            if (name.len == 16) {
                try list.append(gpa, std.fmt.parseInt(u64, name, 16) catch continue);
            } else if (std.mem.find(u8, name, ".tmp.") != null) {
                // We ended in the middle of writing it.
                const path = sys.Path.join(&.{ folder.slice(), name }) catch continue;
                sys.removeIfThere(path.z()) catch {};
            }
        }
    }
}

pub fn removeThing(folder: *const sys.Path, number: u64) void {
    const path = pathOf(folder, number) orelse return;
    sys.removeIfThere(path.z()) catch {};
}
/// Everything goes: first the things, last the index.
pub fn wipe(gpa: Allocator, folder: *const sys.Path) void {
    var list = numbers(gpa, folder) catch return;
    defer list.deinit(gpa);
    for (list.items) |n| removeThing(folder, n);
    if (indexPath(folder)) |p| sys.removeIfThere(p.z()) catch {};
}

pub const Loaded = struct {
    there: bool = false,
    cleared: ?u64 = null,
    list: []One = &.{},

    pub const One = struct { number: u64, at: i64, facts: Facts, words: []const u8 };

    pub fn deinit(l: *Loaded, gpa: Allocator) void {
        for (l.list) |o| gpa.free(o.words);
        gpa.free(l.list);
        l.* = .{};
    }
};

/// What was kept. Files that aren't in the index any more are taken away; what can't be read is left out.
pub fn load(gpa: Allocator, folder: *const sys.Path) !Loaded {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const have = try numbers(a, folder);
    const index: ?Index = if (indexPath(folder)) |p| (if (private_file.readAlloc(a, p.z(), 64 << 10, null)) |b| try readIndex(a, b) else |_| null) else null;
    var order: []const Entry = undefined;
    if (index) |x| {
        order = x.list;
        for (have.items) |n| {
            for (x.list) |e| {
                if (e.number == n) break;
            } else removeThing(folder, n);
        }
    } else {
        // Without its index: by their numbers, which only grow.
        std.mem.sort(u64, have.items, {}, std.sort.desc(u64));
        const list = try a.alloc(Entry, @min(have.items.len, most_entries));
        for (list, 0..) |*e, i| e.* = .{ .number = have.items[i], .at = 0 };
        order = list;
    }
    var out: std.ArrayList(Loaded.One) = .empty;
    errdefer {
        for (out.items) |o| gpa.free(o.words);
        out.deinit(gpa);
    }
    try out.ensureTotalCapacity(gpa, order.len);
    const buf = try a.alloc(u8, head_size + most_words);
    for (order) |e| {
        const f, const words = readHead(gpa, folder, e.number, buf) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => {
                removeThing(folder, e.number);
                continue;
            },
        };
        out.appendAssumeCapacity(.{ .number = e.number, .at = e.at, .facts = f, .words = words });
    }
    const x = index orelse Index{};
    return .{ .there = x.there, .cleared = if (index != null) x.cleared else null, .list = try out.toOwnedSlice(gpa) };
}

fn readHead(gpa: Allocator, folder: *const sys.Path, number: u64, buf: []u8) !struct { Facts, []const u8 } {
    const fd = try openThing(folder, number);
    defer sys.close(fd);
    const got = buf[0..try readAt(fd, buf, 0)];
    const f = facts(got, (try sys.fstat(fd)).size) orelse return error.Broken;
    const main = got[head_size..][0..@intCast(@min(f.forms[0].len, got.len - head_size))];
    // After a power cut a file may have its length but not what was in it.
    switch (f.what) {
        .picture => if (f.forms[0].len < 8 or std.mem.allEqual(u8, main[0..8], 0)) return error.Broken,
        else => if (f.forms[0].len == main.len and std.hash.Wyhash.hash(@backingInt(f.what), main) != f.mark) return error.Broken,
    }
    return .{ f, try wordsOf(gpa, f.what, main) };
}

const t = std.testing;

fn expectWords(what: What, bytes: []const u8, want: []const u8) !void {
    const w = try wordsOf(t.allocator, what, bytes);
    defer t.allocator.free(w);
    try t.expectEqualStrings(want, w);
}

test "a text is shown in one line, files by their names" {
    try expectWords(.text, "  fn main() void {\n\t  return;\r\n}\n", "fn main() void { return; }");
    try expectWords(.text, "\n \t", "");
    try expectWords(.text, "Gr\u{fc}\u{df}e \u{1f600}\x00\x07!", "Gr\u{fc}\u{df}e \u{1f600}!");
    try expectWords(.text, "a\xffb\xe2\x82", "a\u{fffd}b\u{fffd}\u{fffd}");
    try expectWords(.text, "x\u{202e}gpj.exe", "xgpj.exe");
    try expectWords(.files, "file:///home/me/My%20notes.txt\r\nfile:///home/me/Gr%C3%BC%C3%9Fe/\r\n", "My notes.txt, Gr\u{fc}\u{df}e");
    try expectWords(.files, "# comment\nfile:///\nfile:///a/50%25%zz%4", "/, 50%%zz%4");
    try expectWords(.files, "https://example.org/a%20b", "https://example.org/a%20b");
    // Never more than is looked at, and never half a letter.
    const long = try t.allocator.alloc(u8, 3 * most_words);
    defer t.allocator.free(long);
    for (0..most_words) |i| @memcpy(long[i * 3 ..][0..3], "\u{20ac}");
    const w = try wordsOf(t.allocator, .text, long);
    defer t.allocator.free(w);
    try t.expect(w.len >= most_words and w.len < most_words + 4 and std.unicode.utf8ValidateSlice(w));
}

test "a colour is a # and six digits, and nothing else" {
    try t.expectEqual(0xe07040, colorOf("#e07040").?);
    try t.expectEqual(0xABCDEF, colorOf("#ABCDEF").?);
    for ([_][]const u8{ "", "#e0704", "#e070400", "e070400", "#e0704g", "#+07040", "#1_0000" }) |w| try t.expectEqual(null, colorOf(w));
}

test "what was kept is there again, in its order, and what is broken is left out" {
    const gpa = t.allocator;
    var home = try private_file.testing_dir.make("clip-file");
    defer private_file.testing_dir.removeTree(home.slice()) catch {};
    const folder = try sys.Path.join(&.{ home.slice(), "clipboard" });
    var none = try load(gpa, &folder);
    try t.expect(none.list.len == 0 and none.cleared == null);
    none.deinit(gpa);

    const parts = [_][]const Part{
        &.{ .{ .kind = .text, .bytes = "hello" }, .{ .kind = .html, .bytes = "<b>hello</b>" } },
        &.{.{ .kind = .uris, .bytes = "file:///a/b.txt" }},
        &.{ .{ .kind = .png, .bytes = "\x89PNG\r\n\x1a\n and more" }, .{ .kind = .preview, .bytes = "small" } },
    };
    for (parts, 0..) |q, i| {
        const b = try pack(gpa, @fromBackingInt(@intCast(i)), .{ 3, 4 }, q);
        defer gpa.free(b);
        try writeThing(&folder, i + 1, b);
    }
    // One with zeros instead of its words, one cut short, one that isn't in the index, one half written.
    const zeros = try pack(gpa, .text, .{ 0, 0 }, parts[0]);
    defer gpa.free(zeros);
    @memset(zeros[head_size..], 0);
    try writeThing(&folder, 4, zeros);
    try writeThing(&folder, 5, zeros[0 .. zeros.len - 1]);
    try writeThing(&folder, 6, zeros);
    const half = try sys.Path.join(&.{ folder.slice(), "0000000000000009.tmp.12" });
    try private_file.replaceQuick(half.slice(), "x");
    const list = [_]Entry{ .{ .number = 3, .at = 30 }, .{ .number = 5, .at = 25 }, .{ .number = 1, .at = 20 }, .{ .number = 4, .at = 15 }, .{ .number = 7, .at = 12 }, .{ .number = 2, .at = 10 } };
    const x = try packIndex(gpa, .{ .there = true, .cleared = 77, .list = &list });
    defer gpa.free(x);
    try writeIndex(&folder, x);
    {
        var l = try load(gpa, &folder);
        defer l.deinit(gpa);
        try t.expect(l.there and l.cleared.? == 77);
        try t.expectEqual(3, l.list.len);
        for (l.list, [_]u64{ 3, 1, 2 }, [_][]const u8{ "", "hello", "b.txt" }) |o, n, w| {
            try t.expectEqual(n, o.number);
            try t.expectEqualStrings(w, o.words);
        }
        try t.expectEqual([2]u32{ 3, 4 }, l.list[0].facts.px);
        const small = l.list[0].facts.form(.preview).?;
        const fd = try openThing(&folder, 3);
        defer sys.close(fd);
        var b: [5]u8 = undefined;
        try t.expectEqual(5, try readAt(fd, &b, small.at));
        try t.expectEqualStrings("small", &b);
    }
    for ([_]u64{ 4, 5, 6 }) |n| try t.expectEqual(.absent, std.meta.activeTag(sys.versionAt(pathOf(&folder, n).?.z())));
    try t.expectEqual(.absent, std.meta.activeTag(sys.versionAt(half.z())));
    // Nobody else can read them.
    try t.expectEqual(0o600, (try sys.stat(pathOf(&folder, 1).?.z(), false)).mode & 0o777);
    try t.expectEqual(0o700, (try sys.stat(folder.z(), false)).mode & 0o777);
    // Without the index nothing is lost but the times.
    try sys.unlink(indexPath(&folder).?.z());
    {
        var l = try load(gpa, &folder);
        defer l.deinit(gpa);
        try t.expectEqual(3, l.list.len);
        try t.expect(l.list[0].number == 3 and l.list[2].number == 1 and !l.there);
    }
    wipe(gpa, &folder);
    var gone = try load(gpa, &folder);
    defer gone.deinit(gpa);
    try t.expectEqual(0, gone.list.len);
}

test "an index of any length is read as it was written, and never more than there may be" {
    const gpa = t.allocator;
    var list: [most_entries + 5]Entry = undefined;
    for (&list, 0..) |*e, i| e.* = .{ .number = i * 7, .at = -@as(i64, @intCast(i)) };
    for ([_]usize{ 0, 1, 63, 64, 100, 500, most_entries, list.len }) |n| {
        const b = try packIndex(gpa, .{ .list = list[0..n] });
        defer gpa.free(b);
        const x = (try readIndex(gpa, b)).?;
        defer gpa.free(x.list);
        try t.expectEqualSlices(Entry, list[0..@min(n, most_entries)], x.list);
    }
}

test "a changed byte anywhere never does harm" {
    const gpa = t.allocator;
    const b = try pack(gpa, .text, .{ 0, 0 }, &.{ .{ .kind = .text, .bytes = "hello" }, .{ .kind = .html, .bytes = "x" } });
    defer gpa.free(b);
    const x = try packIndex(gpa, .{ .there = true, .cleared = 5, .list = &.{ .{ .number = 1, .at = 2 }, .{ .number = 3, .at = -4 } } });
    defer gpa.free(x);
    var random: std.Random.DefaultPrng = .init(t.random_seed);
    const r = random.random();
    for (0..head_size) |i| {
        const was = b[i];
        b[i] ^= @as(u8, 1) << r.int(u3);
        try t.expectEqual(null, facts(b, b.len));
        b[i] = was;
    }
    try t.expect(facts(b, b.len) != null and facts(b, b.len + 1) == null and facts(b[0..50], b.len) == null);
    for (0..x.len) |i| {
        const was = x[i];
        x[i] ^= @as(u8, 1) << r.int(u3);
        try t.expectEqual(null, try readIndex(gpa, x));
        x[i] = was;
        try t.expectEqual(null, try readIndex(gpa, x[0..i]));
    }
    // Even with a sum that fits.
    for (0..2000) |_| {
        var c: [head_size]u8 = b[0..head_size].*;
        for (0..r.uintLessThan(usize, 6)) |_| c[8 + r.uintLessThan(usize, head_size - 16)] = r.int(u8);
        std.mem.writeInt(u64, c[head_size - 8 ..], std.hash.Wyhash.hash(0, c[0 .. head_size - 8]), .little);
        if (facts(&c, b.len)) |f| {
            var sum: u64 = head_size;
            for (f.forms[0..f.count]) |q| {
                try t.expectEqual(sum, q.at);
                sum += q.len;
            }
            try t.expectEqual(b.len, sum);
        }
    }
}
