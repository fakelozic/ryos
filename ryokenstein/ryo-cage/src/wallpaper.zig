//! The desktop's picture: one of ours, painted (walls.zig) or a photo, or one of the person's own. It is made once
//! for a screen, and that takes a tenth of a second: so a new one is made beside all else, and then the
//! old one fades into it.

const std = @import("std");
const zui = @import("zui");
const sys = zui.os.sys;
const linux = std.os.linux;
const Track = zui.motion.Track;
const Allocator = std.mem.Allocator;
const Plate = @import("objects.zig").Plate;
const Card = @import("card.zig").Card;
const walls = @import("walls");
const png = @import("pictures").png;

/// Which one.
pub const Wish = struct {
    name: walls.Name = .afterglow,
    look: walls.Look = .{},
    /// A file's name in that folder, or empty. One that can't be read: `name`.
    file: [256]u8 = @splat(0),
    from: Folder = .own,

    pub fn fileNamed(w: *Wish, from: Folder, name: []const u8) void {
        w.file = @splat(0);
        w.from = from;
        // It is a name in that folder and nothing else.
        if (name.len >= w.file.len or std.mem.findAny(u8, name, "/\x00") != null) return;
        @memcpy(w.file[0..name.len], name);
    }
};

pub const Folder = enum(u1) {
    /// The person's own pictures.
    own,
    /// The photos that come with RyOS.
    ours,
};
pub const Folders = std.enums.EnumArray(Folder, ?sys.Path);

/// Where they are for this person.
pub fn foldersOf(env: sys.Environ) Folders {
    var f: Folders = .initFill(null);
    if (sys.appFolder(env, "XDG_DATA_HOME", ".local/share", "ryo") catch null) |at| f.set(.own, sys.Path.join(&.{ at.slice(), "walls" }) catch null);
    var dirs = std.mem.splitScalar(u8, env.get("XDG_DATA_DIRS") orelse "/usr/local/share:/usr/share", ':');
    while (dirs.next()) |d| {
        if (d.len == 0 or d[0] != '/') continue;
        const at = sys.Path.join(&.{ d, "ryo/wallpapers" }) catch continue;
        if (sys.stat(at.z(), true)) |_| {
            f.set(.ours, at);
            break;
        } else |_| {}
    }
    return f;
}

/// A picture being made by a thread of its own.
const Job = struct {
    plate: Plate,
    wish: Wish,
    folders: Folders,
    gpa: Allocator,
    thread: std.Thread,
    ready: std.atomic.Value(bool) = .init(false),
    /// Written to when it is ready.
    bell: sys.fd_t,

    fn work(job: *Job) void {
        make(job.gpa, &job.plate, &job.wish, &job.folders);
        job.ready.store(true, .release);
        const one: u64 = 1;
        _ = linux.write(job.bell, std.mem.asBytes(&one), 8);
    }
};

pub const Wallpaper = struct {
    gpa: Allocator,
    folders: Folders = .initFill(null),
    /// Rings when a new one is ready; -1: all are made at once, and the caller waits.
    bell: sys.fd_t = -1,

    plate: ?Plate = null,
    is: ?Wish = null,
    /// The one before, while it fades away.
    old: ?Plate = null,
    seen: Track = .{},
    job: ?*Job = null,
    /// Which of two keys the newest has.
    turn: u1 = 0,

    const fade: zui.motion.Spring = .{ .duration = 260 * std.time.ns_per_ms };

    /// From now on nobody waits for a new one.
    pub fn aside(w: *Wallpaper) void {
        const flags = linux.EFD.CLOEXEC | linux.EFD.NONBLOCK;
        w.bell = @intCast(sys.check(linux.eventfd(0, flags)) catch return);
    }

    pub fn deinit(w: *Wallpaper) void {
        w.drop();
        if (w.bell >= 0) sys.close(w.bell);
    }

    /// Lets go of all pictures.
    pub fn drop(w: *Wallpaper) void {
        if (w.job) |job| {
            job.thread.join();
            job.plate.deinit(w.gpa);
            w.gpa.destroy(job);
            w.job = null;
        }
        for ([_]*?Plate{ &w.plate, &w.old }) |at| if (at.*) |*plate| {
            plate.deinit(w.gpa);
            at.* = null;
        };
        w.is = null;
    }

    /// The bell rang.
    pub fn heard(w: *Wallpaper) void {
        var count: u64 = 0;
        _ = linux.read(w.bell, std.mem.asBytes(&count), 8);
    }

    /// Whatever was asked for is on the screen, whole.
    pub fn resting(w: *const Wallpaper) bool {
        return w.job == null and w.old == null;
    }

    /// Sees to it that `plate` is there, and is or will be what is wished for. `lively`: changes may be seen.
    pub fn settle(w: *Wallpaper, wish: *const Wish, total: *usize, width: u32, height: u32, card: ?*const Card, lively: bool, now: u64) Allocator.Error!void {
        if (w.old != null and (!lively or w.seen.sample(now).next == .rest)) {
            w.old.?.deinit(w.gpa);
            w.old = null;
        }
        if (w.job) |job| if (job.ready.load(.acquire)) {
            job.thread.join();
            w.job = null;
            defer w.gpa.destroy(job);
            if (w.old) |*old| old.deinit(w.gpa);
            w.old = w.plate;
            w.plate = job.plate;
            w.is = job.wish;
            w.turn = 1 - w.turn;
            w.seen = .{ .spring = fade };
            w.seen.to(1, now) catch {};
            if (!lively or w.lost(&w.old, card)) if (w.old) |*old| {
                old.deinit(w.gpa);
                w.old = null;
            };
        };
        const gone = w.lost(&w.plate, card);
        if (!gone and w.is != null and std.meta.eql(w.is.?, wish.*)) return;
        if (!gone and w.job != null) return;
        if (!gone and w.bell >= 0) if (w.start(wish, total, width, height)) |_| return else |_| {};
        if (w.plate) |*plate| plate.deinit(w.gpa);
        w.plate = null;
        w.plate = try .init(w.gpa, total, width, height, true);
        make(w.gpa, &w.plate.?, wish, &w.folders);
        w.is = wish.*;
    }

    /// There is none, or the card started again and its pixels are gone.
    fn lost(_: *const Wallpaper, at: *const ?Plate, card: ?*const Card) bool {
        const pic = if (at.*) |*plate| &plate.picture else return true;
        if (pic.pixels.len > 0) return false;
        return pic.copy == null or pic.copy.?.texture.generation != (card orelse return true).generation;
    }

    fn start(w: *Wallpaper, wish: *const Wish, total: *usize, width: u32, height: u32) !void {
        const job = try w.gpa.create(Job);
        errdefer w.gpa.destroy(job);
        job.* = .{ .plate = try .init(w.gpa, total, width, height, true), .wish = wish.*, .folders = w.folders, .gpa = w.gpa, .bell = w.bell, .thread = undefined };
        errdefer job.plate.deinit(w.gpa);
        job.thread = try .spawn(.{ .stack_size = 1 << 20 }, Job.work, .{job});
        w.job = job;
    }
};

fn make(gpa: Allocator, plate: *Plate, wish: *const Wish, folders: *const Folders) void {
    const pic = &plate.picture;
    if (wish.file[0] != 0) if (folders.getPtrConst(wish.from).*) |*f| {
        const name = std.mem.sliceTo(&wish.file, 0);
        if (photo(gpa, pic.pixels, pic.width, pic.height, f, name)) return else |err| {
            if (!@import("builtin").is_test) std.debug.print("ryo-cage: the wallpaper {s} can't be shown: {s}\n", .{ name, @errorName(err) });
        }
    };
    walls.paint(pic.pixels, pic.width, pic.height, wish.name, &wish.look);
}

/// A picture fills the screen; what doesn't fit is cut, the same on both sides.
fn photo(gpa: Allocator, pixels: []u32, width: u32, height: u32, folder: *const sys.Path, name: []const u8) !void {
    const path = try sys.Path.join(&.{ folder.slice(), name });
    const bytes = try zui.os.private_file.readAlloc(gpa, path.z(), 128 << 20, null);
    defer gpa.free(bytes);
    var pic = try png.decode(gpa, bytes);
    defer pic.deinit(gpa);
    const from = try gpa.alloc(u32, @as(usize, pic.width) * pic.height);
    defer gpa.free(from);
    for (from, 0..) |*o, i| {
        const c = pic.rgba[i * 4 ..][0..4];
        // On black, where it can be seen through.
        const a = @as(u32, c[3]);
        o.* = 0xff000000 | (c[0] * a / 255) << 16 | (c[1] * a / 255) << 8 | c[2] * a / 255;
    }
    const cut = cover(.{ pic.width, pic.height }, .{ width, height });
    try zui.draw.resize.resize(gpa, pixels, width, height, .{ .pixels = from[cut[1] * pic.width + cut[0] ..], .stride = pic.width, .width = cut[2], .height = cut[3] }, 0.5);
    for (pixels) |*o| o.* |= 0xff000000;
}

/// The middle part of a picture that has the screen's shape: x, y, width, height.
fn cover(pic: [2]u32, screen: [2]u32) [4]u32 {
    const w: u64 = pic[0];
    const h: u64 = pic[1];
    const wide: u32 = @intCast(@max(1, @min(w, h * screen[0] / screen[1])));
    const high: u32 = @intCast(@max(1, @min(h, w * screen[1] / screen[0])));
    return .{ (pic[0] - wide) / 2, (pic[1] - high) / 2, wide, high };
}

test "a picture is cut to the screen's shape around its middle" {
    const t = std.testing;
    try t.expectEqual([4]u32{ 0, 0, 1600, 900 }, cover(.{ 1600, 900 }, .{ 1920, 1080 }));
    try t.expectEqual([4]u32{ 0, 150, 1600, 900 }, cover(.{ 1600, 1200 }, .{ 1920, 1080 }));
    try t.expectEqual([4]u32{ 311, 0, 177, 100 }, cover(.{ 800, 100 }, .{ 1920, 1080 }));
    try t.expectEqual([4]u32{ 0, 0, 1, 1 }, cover(.{ 1, 1 }, .{ 1920, 1080 }));
}

test "a new one is made beside all else, and fades in; the last wish wins" {
    const t = std.testing;
    var w: Wallpaper = .{ .gpa = t.allocator };
    defer w.deinit();
    w.aside();
    var total: usize = 0;
    var now: u64 = 1;
    var wish: Wish = .{ .name = .plain, .look = .{ .plain = 0x102030 } };
    try w.settle(&wish, &total, 64, 40, null, true, now);
    try t.expect(w.resting());
    try t.expectEqual(@as(u32, 0xff102030), w.plate.?.picture.pixels[99]);
    // Two wishes while the first is being made.
    wish.look.plain = 0x405060;
    try w.settle(&wish, &total, 64, 40, null, true, now);
    wish.look.plain = 0x708090;
    try w.settle(&wish, &total, 64, 40, null, true, now);
    for (0..2) |_| {
        try t.expect(w.job != null);
        var fds = [_]linux.pollfd{.{ .fd = w.bell, .events = linux.POLL.IN, .revents = 0 }};
        try sys.poll(&fds, 5 * std.time.ns_per_s);
        try t.expect(fds[0].revents != 0);
        w.heard();
        now += std.time.ns_per_ms;
        try w.settle(&wish, &total, 64, 40, null, true, now);
        try t.expect(w.old != null);
    }
    try t.expectEqual(@as(u32, 0xff708090), w.plate.?.picture.pixels[0]);
    try w.settle(&wish, &total, 64, 40, null, true, now + std.time.ns_per_s);
    try t.expect(w.resting());
    try t.expectEqual(64 * 40, total);
}

test "a person's own picture fills the screen, and one that is gone gives ours" {
    const t = std.testing;
    const dir = try zui.os.private_file.testing_dir.make("ryo-walls");
    defer zui.os.private_file.testing_dir.removeTree(dir.slice()) catch {};
    var rgba: [8 * 4 * 4]u8 = undefined;
    for (0..32) |i| rgba[i * 4 ..][0..4].* = if (i % 8 < 2 or i % 8 > 5) .{ 0, 0, 255, 255 } else .{ 255, 0, 0, 255 };
    const bytes = try zui.draw.png.encode(t.allocator, 8, 4, &rgba);
    defer t.allocator.free(bytes);
    try zui.os.private_file.replace((try sys.Path.join(&.{ dir.slice(), "a b.png" })).slice(), bytes);
    var total: usize = 0;
    var w: Wallpaper = .{ .gpa = t.allocator };
    defer w.deinit();
    w.folders.set(.own, dir);
    var wish: Wish = .{ .name = .plain, .look = .{ .plain = 0x010203 } };
    wish.fileNamed(.own, "a b.png");
    // Its blue sides don't fit on a square screen.
    try w.settle(&wish, &total, 40, 40, null, false, 1);
    for (w.plate.?.picture.pixels) |c| try t.expect(c >> 16 & 0xff > 0xf0);
    wish.fileNamed(.own, "../a b.png");
    try t.expectEqual(0, wish.file[0]);
    wish.fileNamed(.own, "gone.png");
    try w.settle(&wish, &total, 40, 40, null, false, 1);
    try t.expectEqual(@as(u32, 0xff010203), w.plate.?.picture.pixels[0]);
    // The same name is another picture in the other folder, and there is none there yet.
    wish.fileNamed(.ours, "a b.png");
    try w.settle(&wish, &total, 40, 40, null, false, 1);
    try t.expectEqual(@as(u32, 0xff010203), w.plate.?.picture.pixels[0]);
    w.folders.set(.ours, dir);
    w.is = null;
    try w.settle(&wish, &total, 40, 40, null, false, 1);
    try t.expect(w.plate.?.picture.pixels[0] >> 16 & 0xff > 0xf0);
}

test "our photos are in the first of the system's folders that has any" {
    const t = std.testing;
    const dir = try zui.os.private_file.testing_dir.make("ryo-photos");
    defer zui.os.private_file.testing_dir.removeTree(dir.slice()) catch {};
    for ([_][]const u8{ "b", "b/ryo", "b/ryo/wallpapers", "c", "c/ryo", "c/ryo/wallpapers" }) |d| _ = try sys.check(linux.mkdir((try sys.Path.join(&.{ dir.slice(), d })).z(), 0o700));
    var buf: [3000]u8 = undefined;
    const dirs = try std.fmt.bufPrintSentinel(&buf, "XDG_DATA_DIRS=::x:{0s}/a:{0s}/b:{0s}/c", .{dir.slice()}, 0);
    const f = foldersOf(.{ .block = &.{ "HOME=/h", dirs } });
    try t.expectEqualStrings("/h/.local/share/ryo/walls", f.get(.own).?.slice());
    try t.expectEqualStrings((try sys.Path.join(&.{ dir.slice(), "b/ryo/wallpapers" })).slice(), f.get(.ours).?.slice());
    try t.expectEqual(null, foldersOf(.{ .block = &.{"XDG_DATA_DIRS=/nowhere"} }).get(.ours));
}
