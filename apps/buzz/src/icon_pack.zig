//! The icons the first pictures needed, ready to draw, in one file: ~/.cache/buzz/icons. Finding them
//! in the icon theme means reading its list of folders and looking through many of them, some 3 ms
//! at every start; this takes about 0.1.
//!
//! The file is mapped, not read: windows share its memory. It counts only while the theme is the
//! same one and nothing it came from has changed: the folders themes are in, and each theme's own
//! folder, index.theme and icon-theme.cache (which installing icons writes anew). And for a day at
//! most, for what that doesn't show. A damaged file is as good as none, and deleting it is safe.

const std = @import("std");
const zui = @import("zui");
const theme = @import("shared").icon_theme;

const sys = zui.os.sys;
const Image = zui.draw.canvas.Image;
const Hash = std.hash.Wyhash;
const day = std.time.ns_per_day;

/// The most the file holds. The newest icons stay.
const max_bytes = 512 * 1024;
const mark: u64 = 0x32_6e6f_6369_7a7a; // "zzicon2"

/// The file starts with this; the watched paths, each ended by a 0, and the icons follow.
const Head = extern struct {
    mark: u64 = mark,
    /// Of everything after it.
    check: u64 = 0,
    /// The theme's name and where themes are looked for.
    question: u64,
    /// The versions of the watched paths.
    stamp: u64,
    /// When the oldest icon was looked up (wall clock).
    since: u64,
    /// The watched paths' length, filled up to 8.
    watched: u64,
};
/// Before each icon's pixels. `px` 0: the theme has none by that name.
const Entry = extern struct { id: u64, px: u32, pad: u32 = 0 };

pub const Pack = struct {
    file: ?sys.Path = null,
    question: u64 = 0,
    since: u64 = 0,
    mapped: ?zui.text.system.Mapped = null,
    /// The part of `mapped` that has the icons.
    icons: []const u8 = "",
    /// What was asked for since the start, in order.
    used: std.ArrayList(Used) = .empty,
    /// One of them wasn't in the file.
    missed: bool = false,

    const Used = struct { id: u64, image: ?Image };

    /// `folder`: ~/.cache/buzz, or null to keep nothing.
    pub fn open(folder: ?[]const u8, bases: theme.Bases, name: []const u8, now: u64) Pack {
        var p: Pack = .{ .since = now };
        p.file = sys.Path.join(&.{ folder orelse return p, "icons" }) catch return p;
        var h: Hash = .init(1);
        h.update(name);
        for ([_][]const []const u8{ bases.dirs, bases.pixmaps }) |dirs| for (dirs) |dir| {
            h.update("\n");
            h.update(dir);
        };
        p.question = h.final();
        const mapped = zui.text.system.map(p.file.?.z()) orelse return p;
        if (p.read(mapped.data, now)) |icons| {
            p.mapped = mapped;
            p.icons = icons;
        } else mapped.unmap();
        return p;
    }

    fn read(p: *Pack, all: []const u8, now: u64) ?[]const u8 {
        if (all.len < @sizeOf(Head) or all.len > max_bytes) return null;
        const head: *const Head = @ptrCast(@alignCast(all.ptr));
        const rest = all[@sizeOf(Head)..];
        if (head.mark != mark or head.check != checkOf(all) or head.question != p.question) return null;
        if (head.since > now or now - head.since > day or head.watched > rest.len) return null;
        const watched = rest[0..@intCast(head.watched)];
        if (stampOf(watched) != head.stamp) return null;
        p.since = head.since;
        return rest[watched.len..];
    }

    fn checkOf(all: []const u8) u64 {
        return Hash.hash(2, all[@offsetOf(Head, "question")..]);
    }

    /// The versions of the paths in `watched`, each ended by a 0.
    pub fn stampOf(watched: []const u8) u64 {
        var h: Hash = .init(3);
        var paths = std.mem.tokenizeScalar(u8, watched, 0);
        while (paths.next()) |text| {
            const path = sys.Path.from(text) catch continue;
            const v: [4]u64 = switch (sys.versionAt(path.z())) {
                .file => |f| .{ f.ino, f.size, @bitCast(f.mtime_ns), @bitCast(f.ctime_ns) },
                else => @splat(0),
            };
            h.update(std.mem.asBytes(&v));
        }
        return h.final();
    }

    pub fn deinit(p: *Pack, gpa: std.mem.Allocator) void {
        p.used.deinit(gpa);
        if (p.mapped) |m| m.unmap();
        p.* = .{};
    }

    fn idOf(name: []const u8, px: u32) u64 {
        return Hash.hash(px, name);
    }

    /// The icon, if the file has it: null inside when the theme has none by that name.
    pub fn get(p: *const Pack, name: []const u8, px: u32) ??Image {
        return find(p.icons, idOf(name, px));
    }

    fn find(icons: []const u8, id: u64) ??Image {
        var it: Walk = .{ .left = icons };
        while (it.next()) |u| if (u.id == id) return u.image;
        return null;
    }

    const Walk = struct {
        left: []const u8,

        fn next(w: *Walk) ?Used {
            if (w.left.len < @sizeOf(Entry)) return null;
            const e: *const Entry = @ptrCast(@alignCast(w.left.ptr));
            const body = w.left[@sizeOf(Entry)..];
            if (e.px > 1024 or room(e.px) > body.len) return null;
            w.left = body[room(e.px)..];
            const pixels: []align(4) const u8 = @alignCast(body[0 .. @as(usize, e.px) * e.px * 4]);
            return .{ .id = e.id, .image = if (e.px == 0) null else .{ .pixels = std.mem.bytesAsSlice(u32, pixels), .width = e.px, .height = e.px } };
        }
    };

    /// Pixels take this much, so that the next entry starts at a multiple of 8.
    fn room(px: u32) usize {
        return std.mem.alignForward(usize, @as(usize, px) * px * 4, 8);
    }

    /// Remembers that an icon was asked for, and whether the file had it. `image` stays as it is
    /// until `write`.
    pub fn use(p: *Pack, gpa: std.mem.Allocator, name: []const u8, px: u32, image: ?Image, had: bool) void {
        if (p.file == null) return;
        if (!had) p.missed = true;
        p.used.append(gpa, .{ .id = idOf(name, px), .image = image }) catch {};
    }

    /// Writes the file anew if it lacked something: what was used now, then what it had. `watched`:
    /// the paths the icons depend on, each ended by a 0, and `stamp` their versions before the
    /// first icon was looked for.
    pub fn write(p: *Pack, gpa: std.mem.Allocator, watched: []const u8, stamp: u64) void {
        const file = p.file orelse return;
        if (!p.missed) return;
        p.missed = false;
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(gpa);
        p.fill(gpa, &out, watched, stamp) catch return;
        const head: *Head = @ptrCast(@alignCast(out.items.ptr));
        head.check = checkOf(out.items);
        sys.makePath(file.parent().?, 0o700) catch return;
        zui.os.private_file.replaceQuick(file.slice(), out.items) catch {};
    }

    fn fill(p: *const Pack, gpa: std.mem.Allocator, out: *std.ArrayList(u8), watched: []const u8, stamp: u64) !void {
        // Room for all of it at once: the start stays where it is, aligned.
        try out.ensureTotalCapacityPrecise(gpa, max_bytes);
        const length = std.mem.alignForward(usize, watched.len, 8);
        if (@sizeOf(Head) + length > max_bytes) return error.TooLong;
        const head: Head = .{ .question = p.question, .stamp = stamp, .since = p.since, .watched = length };
        out.appendSliceAssumeCapacity(std.mem.asBytes(&head));
        out.appendSliceAssumeCapacity(watched);
        out.appendNTimesAssumeCapacity(0, length - watched.len);
        const start = out.items.len;
        for (p.used.items) |u| add(out, start, u);
        var old: Walk = .{ .left = p.icons };
        while (old.next()) |u| add(out, start, u);
    }

    fn add(out: *std.ArrayList(u8), start: usize, u: Used) void {
        const px: u32 = if (u.image) |i| i.width else 0;
        if (px > 1024 or out.items.len + @sizeOf(Entry) + room(px) > max_bytes) return;
        if (find(out.items[start..], u.id) != null) return;
        const e: Entry = .{ .id = u.id, .px = px };
        out.appendSliceAssumeCapacity(std.mem.asBytes(&e));
        const bytes = if (u.image) |i| std.mem.sliceAsBytes(i.pixels[0 .. @as(usize, px) * px]) else "";
        out.appendSliceAssumeCapacity(bytes);
        out.appendNTimesAssumeCapacity(0, room(px) - bytes.len);
    }
};

const testing = std.testing;
const Icons = @import("icons.zig").Icons;

/// A theme and a cache folder of its own.
const Room = struct {
    f: theme.Fixture,
    base: sys.Path,
    cache: sys.Path,
    dirs: [1][]const u8,

    fn init(r: *Room, tag: []const u8) !void {
        r.f = try .create(tag);
        try r.f.file("icons/T/index.theme", "[Icon Theme]\nName=T\nDirectories=s\n[s]\nSize=48\nMinSize=8\nMaxSize=512\nType=Scalable\n");
        try r.f.file("icons/T/s/one.svg", svg("ff0000"));
        try r.f.file("icons/T/s/two.svg", svg("0000ff"));
        r.base = try .join(&.{ r.f.root.slice(), "icons" });
        r.cache = try .join(&.{ r.f.root.slice(), "cache" });
        r.dirs = .{r.base.slice()};
    }

    fn svg(comptime colour: []const u8) []const u8 {
        return "<svg xmlns='http://www.w3.org/2000/svg' width='48' height='48'><rect width='48' height='48' fill='#" ++ colour ++ "'/></svg>";
    }

    fn icons(r: *Room) !Icons {
        return .init(testing.allocator, .{ .dirs = &r.dirs }, "T", try testing.allocator.dupeSentinel(u8, r.cache.slice(), 0));
    }

    fn done(i: *Icons) void {
        testing.allocator.free(i.cache.?);
        i.deinit();
    }

    /// Asks a new window for `names` at 20 pixels: whether the theme had to be read, and the
    /// colour of the last one.
    fn ask(r: *Room, names: []const []const u8) !struct { bool, u32 } {
        var i = try r.icons();
        defer done(&i);
        var colour: u32 = 0;
        for (names) |n| colour = if (i.get(&.{n}, 20)) |image| image.pixels[210] else 0;
        const read_theme = i.lookup != null;
        i.keepFirst();
        return .{ read_theme, colour };
    }
};

test "the second start doesn't read the theme, and shows the same icons" {
    var r: Room = undefined;
    try r.init("pack-second");
    defer r.f.destroy();
    const first = try r.ask(&.{ "one", "none", "two" });
    if (first[1] == 0) return error.SkipZigTest; // no librsvg here
    try testing.expect(first[0]);
    try testing.expectEqual(0xff0000ff, first[1]);
    for ([_][]const u8{ "one", "two", "none" }, [_]u32{ 0xffff0000, 0xff0000ff, 0 }) |name, colour| {
        const again = try r.ask(&.{name});
        try testing.expect(!again[0]);
        try testing.expectEqual(colour, again[1]);
    }
    // One it didn't have joins the others.
    try testing.expect((try r.ask(&.{ "one", "other" }))[0]);
    try testing.expect(!(try r.ask(&.{ "other", "none", "one", "two" }))[0]);
}

test "a changed theme is read again: an icon installed, the list of folders, another theme's folder" {
    var r: Room = undefined;
    try r.init("pack-changed");
    defer r.f.destroy();
    if ((try r.ask(&.{"one"}))[1] == 0) return error.SkipZigTest;
    try testing.expect(!(try r.ask(&.{"one"}))[0]);
    try r.f.file("icons/T/s/one.svg", Room.svg("00ff00"));
    try r.f.file("icons/T/icon-theme.cache", "new");
    const now = try r.ask(&.{"one"});
    try testing.expect(now[0]);
    try testing.expectEqual(0xff00ff00, now[1]);
    try testing.expect(!(try r.ask(&.{"one"}))[0]);
    try r.f.file("icons/hicolor/index.theme", "[Icon Theme]\nName=H\n");
    try testing.expect((try r.ask(&.{"one"}))[0]);
    try testing.expect(!(try r.ask(&.{"one"}))[0]);
    // Another theme of the same folders.
    var other: Icons = .init(testing.allocator, .{ .dirs = &r.dirs }, "hicolor", try testing.allocator.dupeSentinel(u8, r.cache.slice(), 0));
    defer Room.done(&other);
    try testing.expect(other.pack.icons.len == 0);
}

test "a damaged, foreign or old file is as good as none" {
    var r: Room = undefined;
    try r.init("pack-damaged");
    defer r.f.destroy();
    if ((try r.ask(&.{ "one", "none" }))[1] != 0) return error.TestUnexpectedResult;
    const bases: theme.Bases = .{ .dirs = &r.dirs };
    const folder = r.cache.slice();
    const path = try sys.Path.join(&.{ folder, "icons" });
    const good = @import("shared").trash.readWhole(testing.allocator, path.z()) orelse return error.SkipZigTest;
    defer testing.allocator.free(good);
    const now = sys.wallNs();
    const opens = struct {
        fn f(dir: []const u8, b: theme.Bases, at: u64) bool {
            var p: Pack = .open(dir, b, "T", at);
            defer p.deinit(testing.allocator);
            return p.icons.len > 0;
        }
    }.f;
    try testing.expect(opens(folder, bases, now));
    try testing.expect(!opens(folder, bases, now + day));
    try testing.expect(!opens(folder, bases, now - day));
    var i: usize = 0;
    while (i < good.len) : (i += if (i < 200) 1 else 61) {
        good[i] ^= 4;
        try zui.os.private_file.replaceQuick(path.slice(), good);
        good[i] ^= 4;
        try testing.expect(!opens(folder, bases, now));
        try zui.os.private_file.replaceQuick(path.slice(), good[0..i]);
        try testing.expect(!opens(folder, bases, now));
    }
    try zui.os.private_file.replaceQuick(path.slice(), good);
    try testing.expect(opens(folder, bases, now));
}

test "a full file keeps the icons asked for last" {
    var r: Room = undefined;
    try r.init("pack-full");
    defer r.f.destroy();
    var pixels: [200 * 200]u32 = @splat(0xff112233);
    const image: Image = .{ .pixels = &pixels, .width = 200, .height = 200 };
    const bases: theme.Bases = .{ .dirs = &r.dirs };
    const now = sys.wallNs();
    for ([_][]const u8{ "a", "b", "c", "d", "e" }) |name| {
        var p: Pack = .open(r.cache.slice(), bases, "T", now);
        defer p.deinit(testing.allocator);
        p.use(testing.allocator, name, 200, image, false);
        p.write(testing.allocator, "/usr\x00", Pack.stampOf("/usr\x00"));
    }
    var p: Pack = .open(r.cache.slice(), bases, "T", now);
    defer p.deinit(testing.allocator);
    try testing.expect(p.get("a", 200) == null and p.get("b", 200) == null);
    for ([_][]const u8{ "c", "d", "e" }) |name| try testing.expectEqualSlices(u32, &pixels, p.get(name, 200).?.?.pixels);
}
