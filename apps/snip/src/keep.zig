//! Keeps what was taken: as a PNG, in the folder for screenshots, under a name nothing else has. A thread of its own does it,
//! since it takes longer than a picture on the screen may.

const std = @import("std");
const zui = @import("zui");
const Cut = @import("cut.zig").Cut;
const png_write = @import("write.zig");
const sys = zui.os.sys;
const linux = std.os.linux;

/// The small one in the message is never larger, in pixels to a side.
const small_side = 256;

pub const Job = struct {
    cut: Cut,
    folder: ?sys.Path,
    when: Local,
    done: zui.os.sync.Bell,
    thread: ?std.Thread = null,
    /// `png` and `small` can be looked at when it is `ready`, the rest when it is `over`.
    state: std.atomic.Value(enum(u8) { works, ready, over }) = .init(.works),
    /// Empty: there was no memory for it. From the system's pages.
    png: []const u8 = "",
    small: ?Small = null,
    saved: ?sys.Path = null,
    wrong: enum { none, full, folder } = .none,

    /// It takes the picture.
    pub fn start(j: *Job) !void {
        j.thread = try std.Thread.spawn(.{ .stack_size = 2 << 20 }, run, .{j});
    }
    pub fn deinit(j: *Job) void {
        if (j.thread) |thread| thread.join();
        std.heap.page_allocator.free(j.png);
    }
    pub fn run(j: *Job) void {
        j.pack() catch {};
        // It can be pasted before it is on the disk.
        j.state.store(.ready, .release);
        j.done.ring();
        if (j.png.len > 0) j.save();
        j.state.store(.over, .release);
        j.done.ring();
    }
    fn pack(j: *Job) !void {
        defer j.cut.deinit();
        const pages = std.heap.page_allocator;
        const rgba = std.mem.sliceAsBytes(j.cut.pixels);
        const solid = straighten(std.mem.bytesAsSlice([4]u8, rgba));
        j.png = try png_write.encode(pages, pages, j.cut.width, j.cut.height, rgba, solid);
        j.small = Small.of(rgba, j.cut.width, j.cut.height);
    }
    fn save(j: *Job) void {
        const folder = &(j.folder orelse {
            j.wrong = .folder;
            return;
        });
        j.saved = write(folder, j.when, j.png) catch {
            j.wrong = if (sys.last == .NOSPC or sys.last == .DQUOT) .full else .folder;
            return;
        };
    }
};

/// From blue, green, red and alpha, multiplied, to red, green, blue and alpha, not multiplied. True: nothing
/// in it is see-through.
fn straighten(pixels: [][4]u8) bool {
    var solid = true;
    for (pixels) |*d| {
        const p = d.*;
        if (p[3] == 255) {
            d.* = .{ p[2], p[1], p[0], 255 };
            continue;
        }
        solid = false;
        const a: u32 = p[3];
        d.* = if (a == 0) @splat(0) else .{ back(p[2], a), back(p[1], a), back(p[0], a), p[3] };
    }
    return solid;
}
fn back(v: u32, a: u32) u8 {
    return @intCast(@min(255, (v * 255 + a / 2) / a));
}

/// The same, small: red, green, blue and alpha, not multiplied, as a message carries it.
pub const Small = struct {
    width: u32,
    height: u32,
    buf: [small_side * small_side * 4]u8,

    pub fn bytes(s: *const Small) []const u8 {
        return s.buf[0 .. @as(usize, s.width) * s.height * 4];
    }
    fn of(rgba: []const u8, w: u32, h: u32) Small {
        const long = @max(w, h);
        var s: Small = .{ .width = w, .height = h, .buf = undefined };
        if (long > small_side) {
            s.width = @max(1, @as(u32, @intCast(@as(u64, w) * small_side / long)));
            s.height = @max(1, @as(u32, @intCast(@as(u64, h) * small_side / long)));
        }
        for (0..s.height) |y| for (0..s.width) |x| {
            // The average of what it covers.
            const x0 = x * w / s.width;
            const y0 = y * h / s.height;
            const x1 = @max(x0 + 1, (x + 1) * w / s.width);
            const y1 = @max(y0 + 1, (y + 1) * h / s.height);
            var sum: [4]u64 = @splat(0);
            for (y0..y1) |j| for (x0..x1) |i| {
                const p = rgba[(j * w + i) * 4 ..][0..4];
                for (sum[0..3], p[0..3]) |*to, v| to.* += @as(u64, v) * p[3];
                sum[3] += p[3];
            };
            const many = (x1 - x0) * (y1 - y0);
            const to = s.buf[(y * s.width + x) * 4 ..][0..4];
            to.* = .{ 0, 0, 0, @intCast(sum[3] / many) };
            if (sum[3] > 0) for (to[0..3], sum[0..3]) |*o, v| {
                o.* = @intCast(v / sum[3]);
            };
        };
        return s;
    }
};

// ── where, and under which name ──────────────────────────────────────────────────────────────

/// Half a picture is never left behind.
fn write(folder: *const sys.Path, when: Local, png: []const u8) !sys.Path {
    try sys.makePath(folder.slice(), 0o755);
    var b: [80]u8 = undefined;
    for (1..100) |n| {
        const path = sys.Path.join(&.{ folder.slice(), try nameOf(&b, when, n) }) catch {
            sys.last = .NAMETOOLONG;
            return error.Failed;
        };
        const fd = sys.open(path.z(), .{ .ACCMODE = .WRONLY, .CREAT = true, .EXCL = true }, 0o644) catch |err| switch (err) {
            error.AlreadyExists => continue,
            else => return err,
        };
        defer sys.close(fd);
        sys.writeAll(fd, png) catch |err| {
            const why = sys.last;
            sys.unlink(path.z()) catch {};
            sys.last = why;
            return err;
        };
        return path;
    }
    return error.AlreadyExists;
}
fn nameOf(b: []u8, w: Local, n: usize) ![]const u8 {
    var end: [8]u8 = undefined;
    return std.fmt.bufPrint(b, "Screenshot {d:0>4}-{d:0>2}-{d:0>2} {d:0>2}-{d:0>2}-{d:0>2}{s}.png", .{
        @as(u32, @intCast(@max(0, w.year))),                          w.month, w.day, w.hour, w.minute, w.second,
        if (n == 1) "" else try std.fmt.bufPrint(&end, "-{d}", .{n}),
    });
}

/// "Screenshots" in the person's folder for pictures, which may have another name (`user-dirs.dirs`).
pub fn folderOf(gpa: std.mem.Allocator, env: sys.Environ) ?sys.Path {
    const home = env.folder("HOME") orelse return null;
    const said: ?sys.Path = blk: {
        const file = (sys.appFolder(env, "XDG_CONFIG_HOME", ".config", "user-dirs.dirs") catch break :blk null) orelse break :blk null;
        const bytes = zui.os.private_file.readAlloc(gpa, file.z(), 64 << 10, null) catch break :blk null;
        defer gpa.free(bytes);
        break :blk picturesIn(bytes, home);
    };
    const in = said orelse sys.Path.join(&.{ home, "Pictures" }) catch return null;
    return sys.Path.join(&.{ in.slice(), "Screenshots" }) catch null;
}
/// Null: nothing, or the home folder, which means that there is none.
fn picturesIn(bytes: []const u8, home: []const u8) ?sys.Path {
    const key = "XDG_PICTURES_DIR=\"";
    var lines = std.mem.splitScalar(u8, bytes, '\n');
    var got: ?sys.Path = null;
    while (lines.next()) |l| {
        const line = std.mem.trim(u8, l, " \t\r");
        if (!std.mem.startsWith(u8, line, key) or line.len < key.len + 1 or line[line.len - 1] != '"') continue;
        const said = std.mem.trimEnd(u8, line[key.len .. line.len - 1], "/");
        got = if (std.mem.startsWith(u8, said, "$HOME/"))
            sys.Path.join(&.{ home, said[6..] }) catch null
        else if (std.mem.startsWith(u8, said, "/") and !std.mem.eql(u8, said, std.mem.trimEnd(u8, home, "/")))
            sys.Path.from(said) catch null
        else
            null;
    }
    return got;
}

/// The time where this PC is.
pub const Local = struct {
    year: i32,
    month: u8,
    day: u8,
    hour: u8,
    minute: u8,
    second: u8,

    const Tm = extern struct { sec: c_int, min: c_int, hour: c_int, mday: c_int, mon: c_int, year: c_int, wday: c_int, yday: c_int, isdst: c_int, gmtoff: c_long, zone: ?[*:0]const u8 };
    extern "c" fn localtime_r(t: *const i64, out: *Tm) ?*Tm;
    extern "c" fn tzset() void;

    pub fn now() Local {
        const s: i64 = @intCast(sys.wallNs() / std.time.ns_per_s);
        var tm: Tm = undefined;
        tzset();
        if (localtime_r(&s, &tm) == null) return .{ .year = 1970, .month = 1, .day = 1, .hour = 0, .minute = 0, .second = 0 };
        return .{ .year = tm.year + 1900, .month = @intCast(tm.mon + 1), .day = @intCast(tm.mday), .hour = @intCast(tm.hour), .minute = @intCast(tm.min), .second = @intCast(tm.sec) };
    }
};

// ── tests ────────────────────────────────────────────────────────────────────────────────────

const t = std.testing;
const private_file = zui.os.private_file;

fn cutOf(w: u32, h: u32, clear: bool) !Cut {
    const px = try std.heap.page_allocator.alloc(u32, @as(usize, w) * h);
    for (px, 0..) |*p, i| p.* = 0xff000000 | @as(u32, @intCast(i % w * 255 / w)) << 16 | @as(u32, @intCast(i / w * 255 / h)) << 8 | 40;
    if (clear) px[0] = 0x64643200;
    return .{ .pixels = px, .width = w, .height = h };
}
fn job(folder: ?sys.Path, cut: Cut) !Job {
    return .{ .cut = cut, .folder = folder, .when = .{ .year = 2027, .month = 1, .day = 2, .hour = 3, .minute = 4, .second = 5 }, .done = try .open() };
}

test "what is saved is what was taken, and two in one second don't take each other's place" {
    const home = try private_file.testing_dir.make("snip-keep");
    defer private_file.testing_dir.removeTree(home.slice()) catch {};
    const folder = try sys.Path.join(&.{ home.slice(), "Pictures", "Screenshots" });
    for ([_][]const u8{ "Screenshot 2027-01-02 03-04-05.png", "Screenshot 2027-01-02 03-04-05-2.png" }, [_]bool{ false, true }) |name, clear| {
        var j = try job(folder, try cutOf(300, 200, clear));
        defer j.done.close();
        defer j.deinit();
        try j.start();
        while (j.state.load(.acquire) != .over) sys.sleepNs(std.time.ns_per_ms);
        try t.expectEqualStrings(name, std.fs.path.basename(j.saved.?.slice()));
        const back_again = try private_file.readAlloc(t.allocator, j.saved.?.z(), 1 << 20, null);
        defer t.allocator.free(back_again);
        try t.expectEqualSlices(u8, j.png, back_again);
        var p = try zui.draw.png.decode(t.allocator, back_again);
        defer p.deinit(t.allocator);
        try t.expectEqual([2]u32{ 300, 200 }, .{ p.width, p.height });
        try t.expectEqual([4]u8{ 149 * 255 / 300, 99 * 255 / 200, 40, 255 }, p.rgba[(99 * 300 + 149) * 4 ..][0..4].*);
        try t.expectEqual(if (clear) [4]u8{ 255, 128, 0, 100 } else .{ 0, 0, 40, 255 }, p.rgba[0..4].*);
        const s = &j.small.?;
        try t.expectEqual([2]u32{ 256, 170 }, .{ s.width, s.height });
    }
}

test "a folder that can't be written to is told, and the picture is there all the same" {
    for ([_]?sys.Path{ null, try .from("/proc/nowhere") }) |folder| {
        var j = try job(folder, try cutOf(3, 1, false));
        defer j.done.close();
        defer j.deinit();
        j.run();
        try t.expect(j.saved == null and j.wrong == .folder and j.png.len > 0);
        try t.expectEqual([2]u32{ 3, 1 }, .{ j.small.?.width, j.small.?.height });
    }
}

test "the person's folder for pictures" {
    for ([_]struct { []const u8, ?[]const u8 }{
        .{ "XDG_PICTURES_DIR=\"$HOME/Pictures\"", "/home/a/Pictures" },
        .{ "# x\nXDG_MUSIC_DIR=\"$HOME/Music\"\n XDG_PICTURES_DIR=\"$HOME/Bilder/\"\n", "/home/a/Bilder" },
        .{ "XDG_PICTURES_DIR=\"/data/pictures\"", "/data/pictures" },
        .{ "XDG_PICTURES_DIR=\"$HOME/\"", null },
        .{ "XDG_PICTURES_DIR=\"/home/a\"", null },
        .{ "XDG_PICTURES_DIR=\"", null },
        .{ "XDG_PICTURES_DIR=\"relative\"", null },
        .{ "", null },
    }) |c| {
        const got = picturesIn(c[0], "/home/a");
        if (c[1]) |want| try t.expectEqualStrings(want, got.?.slice()) else try t.expect(got == null);
    }
}
