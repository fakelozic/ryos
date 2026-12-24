//! The wallpapers as they are shown here: ours, painted or photos that come with RyOS, and the person's own.
//! A picture that is added is copied, at most as large as a large screen, with a small one beside it to look at.

const std = @import("std");
const zui = @import("zui");
const png = @import("../png.zig");
const walls = @import("walls.zig");
const Name = @import("../app.zig").Name;
const sys = zui.os.sys;
const linux = std.os.linux;
const private_file = zui.os.private_file;
const Image = zui.draw.canvas.Image;
const Allocator = std.mem.Allocator;

/// How a wallpaper of the person's own is called in the settings.
pub const own = "own:";
/// And a photo of ours: its file is called "02-landscape-Blue hour.png". The number is its place among all
/// of ours, the painted ones included.
pub const ours = "ryo:";
const small_end = ".small.png";
const small: [2]u32 = .{ 512, 320 };
const largest: [2]u32 = .{ 3840, 2400 };
const most_file = 96 << 20;

pub fn folder(env: sys.Environ) ?sys.Path {
    if (env.folder("XDG_DATA_HOME")) |d| return sys.Path.join(&.{ d, "ryo/walls" }) catch null;
    return sys.Path.join(&.{ env.folder("HOME") orelse return null, ".local/share/ryo/walls" }) catch null;
}
/// Where the photos are that come with RyOS.
pub fn shipped(env: sys.Environ) ?sys.Path {
    var dirs = std.mem.splitScalar(u8, env.get("XDG_DATA_DIRS") orelse "/usr/local/share:/usr/share", ':');
    while (dirs.next()) |d| {
        if (d.len == 0 or d[0] != '/') continue;
        const at = sys.Path.join(&.{ d, "ryo/wallpapers" }) catch continue;
        if (sys.stat(at.z(), true)) |_| return at else |_| {}
    }
    return null;
}

pub const Kind = enum { own, landscape, abstract, illustration, plain };
/// One wallpaper: what it is called in the settings, and among which others it is.
pub const Wall = struct {
    name: Name,
    kind: Kind,

    pub fn slice(w: *const Wall) []const u8 {
        return w.name.slice();
    }
};

/// Where the painted ones are among ours.
fn place(n: walls.Name) u8 {
    return switch (n) {
        .afterglow => 1,
        .fold => 6,
        .glow => 7,
        .dawn => 13,
        .side => 14,
        .two => 15,
        .deep => 16,
        .horizon => 18,
        .plain => 99,
    };
}
/// "02-landscape-Blue hour.png": 2, and .landscape. Null: it isn't called as it should be.
fn sorted(file: []const u8) ?struct { u8, Kind } {
    if (file.len < 4 or file[2] != '-') return null;
    const n = std.fmt.parseInt(u8, file[0..2], 10) catch return null;
    const end = std.mem.findScalarPos(u8, file, 3, '-') orelse return null;
    const kind = std.meta.stringToEnum(Kind, file[3..end]) orelse return null;
    return if (kind == .own or kind == .plain) null else .{ n, kind };
}

pub const Pictures = struct {
    gpa: Allocator,
    env: sys.Environ,
    /// All there are: the person's own first, the newest of them before the others.
    walls: std.ArrayList(Wall) = .empty,
    /// How many of them are the person's own.
    mine: usize = 0,
    /// One that was taken away a moment ago, and can still come back.
    hidden: ?Name = null,
    ready: bool = false,
    have: std.AutoHashMapUnmanaged(Key, Kept) = .empty,
    /// Goes up with every picture of the window.
    round: u32 = 0,
    look: walls.Look = .{},
    adding: ?*Adding = null,
    /// Files that were chosen while others are still being copied.
    waiting: std.ArrayList(sys.Path) = .empty,
    making: ?*Making = null,

    const Key = struct { name: u64, w: u32, h: u32 };
    const Kept = struct { image: Image, round: u32 };

    pub fn deinit(s: *Pictures) void {
        if (s.adding) |a| a.end(s.gpa);
        s.waiting.deinit(s.gpa);
        if (s.making) |m| s.gpa.free(m.end(s.gpa));
        s.drop();
        s.have.deinit(s.gpa);
        if (s.hidden != null) s.sweep();
        s.walls.deinit(s.gpa);
    }
    fn drop(s: *Pictures) void {
        var it = s.have.valueIterator();
        while (it.next()) |k| s.gpa.free(k.image.pixels);
        s.have.clearRetainingCapacity();
    }

    /// A new picture of the window begins: those that weren't in the last one go. While the window is made
    /// larger, every one is another size.
    pub fn turn(s: *Pictures) void {
        s.round +%= 1;
        if (s.have.count() < 40) {
            // The large ones would soon fill the memory.
            var it = s.have.iterator();
            while (it.next()) |e| if (e.key_ptr.w > 700 and s.round -% e.value_ptr.round > 1) break s.lose(e.key_ptr);
            return;
        }
        var old: [64]Key = undefined;
        var n: usize = 0;
        var it = s.have.iterator();
        while (it.next()) |e| if (s.round -% e.value_ptr.round > 1 and n < old.len) {
            old[n] = e.key_ptr.*;
            n += 1;
        };
        for (old[0..n]) |*k| s.lose(k);
    }
    fn lose(s: *Pictures, key: *const Key) void {
        const k = s.have.fetchRemove(key.*) orelse return;
        s.gpa.free(k.value.image.pixels);
    }

    pub fn all(s: *Pictures) []const Wall {
        if (!s.ready) {
            s.ready = true;
            s.gather() catch {};
        }
        return s.walls.items;
    }
    fn gather(s: *Pictures) !void {
        s.walls.clearRetainingCapacity();
        s.mine = 0;
        if (folder(s.env)) |at| s.read(&at, true) catch {};
        // Their names begin with when they came.
        std.mem.sort(Wall, s.walls.items, {}, struct {
            fn less(_: void, a: Wall, b: Wall) bool {
                return std.mem.lessThan(u8, b.slice(), a.slice());
            }
        }.less);
        s.mine = s.walls.items.len;
        if (shipped(s.env)) |at| s.read(&at, false) catch {};
        for (std.enums.values(walls.Name)) |n| try s.walls.append(s.gpa, .{ .name = .of(@tagName(n)), .kind = if (n == .plain) .plain else .abstract });
        std.mem.sort(Wall, s.walls.items[s.mine..], {}, struct {
            fn at(w: *const Wall) u8 {
                if (walls.Name.of(w.slice())) |n| return place(n);
                return (sorted(w.slice()[ours.len..]) orelse return 98)[0];
            }
            fn less(_: void, a: Wall, b: Wall) bool {
                return at(&a) < at(&b);
            }
        }.less);
    }
    fn read(s: *Pictures, at: *const sys.Path, mine: bool) !void {
        const dir = sys.open(at.z(), .{ .ACCMODE = .RDONLY, .DIRECTORY = true, .CLOEXEC = true }, 0) catch return;
        defer sys.close(dir);
        var buf: [4096]u8 align(8) = undefined;
        while (true) {
            const n = try sys.check(linux.getdents64(dir, &buf, buf.len));
            if (n == 0) break;
            var i: usize = 0;
            while (i < n) {
                const e: *align(1) linux.dirent64 = @ptrCast(&buf[i]);
                const name = std.mem.sliceTo(@as([*:0]const u8, @ptrCast(&buf[i + @offsetOf(linux.dirent64, "name")])), 0);
                i += e.reclen;
                if (name[0] == '.' or name.len > 200 or !std.mem.endsWith(u8, name, ".png") or std.mem.endsWith(u8, name, small_end)) continue;
                const kind: Kind = if (mine) .own else (sorted(name) orelse continue)[1];
                var b: [300]u8 = undefined;
                try s.walls.append(s.gpa, .{ .name = .of(try std.fmt.bufPrint(&b, "{s}{s}", .{ if (mine) own else ours, name })), .kind = kind });
            }
        }
    }

    /// A wallpaper so many dots large. Null: there is no such picture any more.
    pub fn get(s: *Pictures, name: []const u8, look: *const walls.Look, w: u32, h: u32) ?Image {
        if (w == 0 or h == 0 or w > 8192 or h > 8192) return null;
        s.wear(look);
        const key = keyOf(name, w, h);
        if (s.have.getPtr(key)) |k| {
            k.round = s.round;
            return k.image;
        }
        const pixels = s.gpa.alloc(u32, @as(usize, w) * h) catch return null;
        if (!into(s.gpa, s.env, name, look, pixels, w, h)) {
            s.gpa.free(pixels);
            return null;
        }
        return s.keep(key, look, pixels);
    }
    /// Other colours: they are all painted anew when they are seen.
    fn wear(s: *Pictures, look: *const walls.Look) void {
        if (std.meta.eql(look.*, s.look)) return;
        s.drop();
        s.look = look.*;
    }
    fn keyOf(name: []const u8, w: u32, h: u32) Key {
        return .{ .name = std.hash.Wyhash.hash(1, name), .w = w, .h = h };
    }
    /// Takes the pixels.
    fn keep(s: *Pictures, key: Key, look: *const walls.Look, pixels: []u32) ?Image {
        const w = key.w;
        const h = key.h;
        const image: Image = .{ .pixels = pixels, .width = w, .height = h, .id = std.hash.Wyhash.hash(std.hash.Wyhash.hash(3, std.mem.asBytes(&key.name)), std.mem.asBytes(&[_]u32{ w, h, @intFromBool(look.light), @backingInt(look.scheme), look.plain })) | 1 };
        s.have.put(s.gpa, key, .{ .image = image, .round = s.round }) catch {
            s.gpa.free(pixels);
            return null;
        };
        return image;
    }
    /// False: there is no such picture any more.
    fn into(gpa: Allocator, env: sys.Environ, name: []const u8, look: *const walls.Look, pixels: []u32, w: u32, h: u32) bool {
        const mine = std.mem.startsWith(u8, name, own);
        if (mine or std.mem.startsWith(u8, name, ours)) {
            fileInto(gpa, if (mine) folder(env) else shipped(env), name[own.len..], w > small[0] or h > small[1], pixels, w, h) catch return false;
        } else walls.paint(pixels, w, h, walls.Name.of(name) orelse .afterglow, look);
        for (pixels) |*p| p.* |= 0xff000000;
        return true;
    }
    fn fileInto(gpa: Allocator, where: ?sys.Path, file: []const u8, large: bool, out: []u32, w: u32, h: u32) !void {
        const at = where orelse return error.NoFolder;
        if (std.mem.findScalar(u8, file, '/') != null) return error.NoName;
        var b: [300]u8 = undefined;
        const p = try sys.Path.join(&.{ at.slice(), if (large) file else try std.fmt.bufPrint(&b, "{s}" ++ small_end, .{stem(file)}) });
        const data = try private_file.readAlloc(gpa, p.z(), most_file, null);
        defer gpa.free(data);
        var got = try png.decode(gpa, data);
        defer got.deinit(gpa);
        cover(got.rgba, got.width, got.height, out, w, h);
    }

    /// One as large as the screen takes a tenth of a second: it is made beside all else. True: it is there, and
    /// `get` gives it at once. False: `stepped` tells when to ask again.
    pub fn fetch(s: *Pictures, name: []const u8, look: *const walls.Look, w: u32, h: u32) bool {
        if (w == 0 or h == 0 or w > 8192 or h > 8192) return true;
        if (s.making != null) return false;
        s.wear(look);
        if (s.have.getPtr(keyOf(name, w, h))) |k| {
            k.round = s.round;
            return true;
        }
        const m = s.gpa.create(Making) catch return true;
        m.* = .{ .name = .of(name), .look = look.*, .env = s.env, .w = w, .h = h, .pixels = &.{}, .done = zui.os.sync.Bell.open() catch {
            s.gpa.destroy(m);
            return true;
        }, .thread = undefined };
        m.pixels = s.gpa.alloc(u32, @as(usize, w) * h) catch {
            m.done.close();
            s.gpa.destroy(m);
            return true;
        };
        m.thread = std.Thread.spawn(.{ .stack_size = 1 << 20 }, Making.work, .{m}) catch {
            s.gpa.free(m.pixels);
            m.done.close();
            s.gpa.destroy(m);
            return true;
        };
        s.making = m;
        return false;
    }
    pub fn makingFd(s: *const Pictures) sys.fd_t {
        return if (s.making) |m| m.done.fd else -1;
    }
    /// True: what `fetch` began is done.
    pub fn stepped(s: *Pictures) bool {
        const m = s.making orelse return false;
        if (!m.done.take()) return false;
        s.making = null;
        const key = keyOf(m.name.slice(), m.w, m.h);
        const good = m.good and std.meta.eql(m.look, s.look);
        const pixels = m.end(s.gpa);
        if (good and !s.have.contains(key)) _ = s.keep(key, &s.look, pixels) else s.gpa.free(pixels);
        return true;
    }

    // ── adding and removing ──────────────────────────────────────────────────────────────────

    /// Copies pictures, in a thread of its own. `news` tells when they are there.
    pub fn add(s: *Pictures, files: []const sys.Path) void {
        s.waiting.appendSlice(s.gpa, files) catch return;
        s.begin() catch {};
    }
    fn begin(s: *Pictures) !void {
        if (s.adding != null or s.waiting.items.len == 0) return;
        const at = folder(s.env) orelse return s.waiting.clearRetainingCapacity();
        const a = try s.gpa.create(Adding);
        errdefer s.gpa.destroy(a);
        a.* = .{ .from = &.{}, .folder = at, .done = try zui.os.sync.Bell.open(), .thread = undefined };
        errdefer a.done.close();
        a.from = try s.waiting.toOwnedSlice(s.gpa);
        errdefer s.gpa.free(a.from);
        a.thread = try std.Thread.spawn(.{ .stack_size = 2 << 20 }, Adding.work, .{a});
        s.adding = a;
    }
    pub fn fd(s: *const Pictures) sys.fd_t {
        return if (s.adding) |a| a.done.fd else -1;
    }
    /// Null: not yet.
    pub fn news(s: *Pictures) ?Added {
        const a = s.adding orelse return null;
        if (!a.done.take()) return null;
        const got = a.got;
        a.end(s.gpa);
        s.adding = null;
        s.ready = false;
        s.begin() catch {};
        return got;
    }
    /// Our copy goes; what it was copied from stays where it is. Until `sweep` it can come back.
    pub fn remove(s: *Pictures, file: []const u8) bool {
        s.sweep();
        if (!s.move(file, true)) return false;
        s.hidden = .of(file);
        return true;
    }
    /// The one that went last is there again. Gives back its file.
    pub fn restore(s: *Pictures) ?Name {
        const file = s.hidden orelse return null;
        if (!s.move(file.slice(), false)) return null;
        s.hidden = null;
        return file;
    }
    /// What is hidden has a dot before its name.
    fn move(s: *Pictures, file: []const u8, away: bool) bool {
        if (std.mem.findScalar(u8, file, '/') != null) return false;
        const at = folder(s.env) orelse return false;
        s.ready = false;
        for ([_][]const u8{ small_end, ".png" }) |end| {
            var b: [2][300]u8 = undefined;
            const open = sys.Path.join(&.{ at.slice(), std.fmt.bufPrint(&b[0], "{s}{s}", .{ stem(file), end }) catch return false }) catch return false;
            const shut = sys.Path.join(&.{ at.slice(), std.fmt.bufPrint(&b[1], ".{s}{s}", .{ stem(file), end }) catch return false }) catch return false;
            sys.rename((if (away) &open else &shut).z(), (if (away) &shut else &open).z()) catch if (std.mem.eql(u8, end, ".png")) return false;
        }
        return true;
    }
    /// What went is gone for good, and what an earlier run left behind.
    pub fn sweep(s: *Pictures) void {
        s.hidden = null;
        const at = folder(s.env) orelse return;
        const dir = sys.open(at.z(), .{ .ACCMODE = .RDONLY, .DIRECTORY = true, .CLOEXEC = true }, 0) catch return;
        defer sys.close(dir);
        var buf: [4096]u8 align(8) = undefined;
        while (true) {
            const n = sys.check(linux.getdents64(dir, &buf, buf.len)) catch return;
            if (n == 0) return;
            var i: usize = 0;
            while (i < n) {
                const e: *align(1) linux.dirent64 = @ptrCast(&buf[i]);
                const name = std.mem.sliceTo(@as([*:0]const u8, @ptrCast(&buf[i + @offsetOf(linux.dirent64, "name")])), 0);
                i += e.reclen;
                // Only what `move` calls so.
                if (name.len < 3 or name[0] != '.' or !std.ascii.isDigit(name[1]) or !std.mem.endsWith(u8, name, ".png")) continue;
                const p = sys.Path.join(&.{ at.slice(), name }) catch continue;
                sys.removeIfThere(p.z()) catch {};
            }
        }
    }
};

fn stem(file: []const u8) []const u8 {
    return if (std.mem.endsWith(u8, file, ".png")) file[0 .. file.len - 4] else file;
}
/// What a wallpaper is called for people.
pub fn titleOf(wall: []const u8) []const u8 {
    if (std.mem.startsWith(u8, wall, own)) return title(wall[own.len..]);
    if (std.mem.startsWith(u8, wall, ours)) {
        const t = stem(wall[ours.len..]);
        const end = std.mem.findScalarPos(u8, t, @min(3, t.len), '-') orelse return t;
        return t[end + 1 ..];
    }
    return (walls.Name.of(wall) orelse walls.Name.afterglow).title();
}
/// "1766590000-My picture.png": "My picture".
fn title(file: []const u8) []const u8 {
    const t = stem(file);
    const i = std.mem.findScalar(u8, t, '-') orelse return t;
    for (t[0..i]) |c| if (!std.ascii.isDigit(c)) return t;
    return if (i + 1 < t.len) t[i + 1 ..] else t;
}

/// What came of some that were chosen: the file of the last one, how many are there now, and how many couldn't
/// be read.
pub const Added = struct { last: Name = .{}, good: u32 = 0, bad: u32 = 0 };

/// One as large as the screen, while it is made.
const Making = struct {
    name: Name,
    look: walls.Look,
    env: sys.Environ,
    w: u32,
    h: u32,
    pixels: []u32,
    good: bool = false,
    done: zui.os.sync.Bell,
    thread: std.Thread,

    /// Gives back the pixels.
    fn end(m: *Making, gpa: Allocator) []u32 {
        m.thread.join();
        m.done.close();
        const pixels = m.pixels;
        gpa.destroy(m);
        return pixels;
    }
    fn work(m: *Making) void {
        m.good = Pictures.into(std.heap.page_allocator, m.env, m.name.slice(), &m.look, m.pixels, m.w, m.h);
        m.done.ring();
    }
};

const Adding = struct {
    from: []const sys.Path,
    folder: sys.Path,
    got: Added = .{},
    done: zui.os.sync.Bell,
    thread: std.Thread,

    fn end(a: *Adding, gpa: Allocator) void {
        a.thread.join();
        a.done.close();
        gpa.free(a.from);
        gpa.destroy(a);
    }
    fn work(a: *Adding) void {
        for (a.from) |f| {
            // Much memory for a moment, and all of it goes back.
            if (copy(std.heap.page_allocator, f, a.folder)) |name| {
                a.got.last = name;
                a.got.good += 1;
            } else |_| a.got.bad += 1;
        }
        a.done.ring();
    }
};

fn copy(gpa: Allocator, from: sys.Path, to: sys.Path) !Name {
    const data = try private_file.readAlloc(gpa, from.z(), most_file, null);
    defer gpa.free(data);
    var p = try decode(gpa, data);
    defer gpa.free(p.rgba);
    try sys.makePath(to.slice(), 0o700);
    const base = std.fs.path.stem(from.slice());
    var b: [220]u8 = undefined;
    var short = base[0..@min(base.len, 120)];
    while (short.len > 0 and !std.unicode.utf8ValidateSlice(short)) short = short[0 .. short.len - 1];
    // Finer than any two that come one after the other.
    const name = try std.fmt.bufPrint(&b, "{d}-{s}", .{ sys.wallNs() / std.time.ns_per_us, short });
    // The small one first: whoever finds the large one finds both.
    try write(gpa, &p, small, to, name, small_end, true);
    try write(gpa, &p, largest, to, name, ".png", false);
    var out: [230]u8 = undefined;
    return .of(try std.fmt.bufPrint(&out, "{s}.png", .{name}));
}

fn write(gpa: Allocator, p: *const Raw, most: [2]u32, to: sys.Path, name: []const u8, end: []const u8, fill: bool) !void {
    var w = p.width;
    var h = p.height;
    if (fill) {
        w = most[0];
        h = most[1];
    } else if (w > most[0] or h > most[1]) {
        // Large enough to fill the largest screen, and no larger.
        const k = @max(@as(f64, @floatFromInt(most[0])) / @as(f64, @floatFromInt(w)), @as(f64, @floatFromInt(most[1])) / @as(f64, @floatFromInt(h)));
        if (k < 1) {
            w = @max(1, @as(u32, @intFromFloat(@round(@as(f64, @floatFromInt(w)) * k))));
            h = @max(1, @as(u32, @intFromFloat(@round(@as(f64, @floatFromInt(h)) * k))));
        }
    }
    // A very wide one loses its ends: png.zig reads no more than this.
    w = @min(w, 4096);
    h = @min(h, 4096);
    const pixels = try gpa.alloc(u32, @as(usize, w) * h);
    defer gpa.free(pixels);
    cover(p.rgba, p.width, p.height, pixels, w, h);
    // From how pictures are drawn to how PNG has them.
    for (pixels) |*q| q.* = std.mem.nativeToBig(u32, q.* << 8 | 0xff);
    const file = try zui.draw.png.encode(gpa, w, h, std.mem.sliceAsBytes(pixels));
    defer gpa.free(file);
    var b: [260]u8 = undefined;
    const at = try sys.Path.join(&.{ to.slice(), try std.fmt.bufPrint(&b, "{s}{s}", .{ name, end }) });
    try private_file.replace(at.slice(), file);
}

/// Fills `out` with the middle of a picture, each dot the mean of what lies under it.
fn cover(rgba: []const u8, sw: u32, sh: u32, out: []u32, w: u32, h: u32) void {
    const f = struct {
        fn of(v: anytype) f64 {
            return @floatFromInt(v);
        }
    }.of;
    const step = @min(f(sw) / f(w), f(sh) / f(h));
    const x0 = (f(sw) - step * f(w)) / 2;
    const y0 = (f(sh) - step * f(h)) / 2;
    for (0..h) |y| {
        const top = y0 + step * f(y);
        const y1: usize = @min(sh - 1, @as(usize, @intFromFloat(@max(0, top))));
        const y2: usize = @min(sh, @max(y1 + 1, @as(usize, @intFromFloat(@max(0, top + step)))));
        for (0..w) |x| {
            const from = x0 + step * f(x);
            const x1: usize = @min(sw - 1, @as(usize, @intFromFloat(@max(0, from))));
            const x2: usize = @min(sw, @max(x1 + 1, @as(usize, @intFromFloat(@max(0, from + step)))));
            var sum: [3]u64 = .{ 0, 0, 0 };
            for (y1..y2) |j| for (x1..x2) |i| {
                const p = rgba[(j * sw + i) * 4 ..][0..4];
                // What is clear in it lies over black.
                for (&sum, p[0..3]) |*s, c| s.* += @as(u32, c) * p[3] / 255;
            };
            const n = (y2 - y1) * (x2 - x1);
            var v: u32 = 0xff;
            for (sum) |s| v = v << 8 | @as(u32, @intCast((s + n / 2) / n));
            out[y * w + x] = v;
        }
    }
}

// ── reading them ─────────────────────────────────────────────────────────────────────────────

const Raw = struct { width: u32, height: u32, rgba: []u8 };
/// More dots than any camera makes.
const most_dots = 120_000_000;

const turbo = zui.os.load.Library(struct {
    tjInitDecompress: *const fn () callconv(.c) ?*anyopaque,
    tjDecompressHeader3: *const fn (*anyopaque, [*]const u8, c_ulong, *c_int, *c_int, *c_int, *c_int) callconv(.c) c_int,
    tjDecompress2: *const fn (*anyopaque, [*]const u8, c_ulong, [*]u8, c_int, c_int, c_int, c_int, c_int) callconv(.c) c_int,
    tjGetErrorCode: *const fn (*anyopaque) callconv(.c) c_int,
    tjDestroy: *const fn (*anyopaque) callconv(.c) c_int,
}, "libturbojpeg.so.0");

const webp = zui.os.load.Library(struct {
    WebPGetInfo: *const fn ([*]const u8, usize, *c_int, *c_int) callconv(.c) c_int,
    WebPDecodeRGBAInto: *const fn ([*]const u8, usize, [*]u8, usize, c_int) callconv(.c) ?[*]u8,
}, "libwebp.so.7");

fn decode(gpa: Allocator, data: []const u8) !Raw {
    if (std.mem.startsWith(u8, data, "\x89PNG")) {
        const p = try png.decode(gpa, data);
        return .{ .width = p.width, .height = p.height, .rgba = p.rgba };
    }
    var w: c_int = 0;
    var h: c_int = 0;
    if (std.mem.startsWith(u8, data, "\xff\xd8")) {
        const l = try turbo.get();
        const t = l.tjInitDecompress() orelse return error.OutOfMemory;
        defer _ = l.tjDestroy(t);
        var a: c_int = 0;
        var b: c_int = 0;
        if (l.tjDecompressHeader3(t, data.ptr, data.len, &w, &h, &a, &b) != 0) return error.Corrupt;
        const out = try room(gpa, w, h);
        errdefer gpa.free(out);
        const as_rgba = 7;
        // A file with a small mistake still gives a picture: only a real stop counts.
        const only_warned = 0;
        if (l.tjDecompress2(t, data.ptr, data.len, out.ptr, w, 0, h, as_rgba, 0) != 0 and l.tjGetErrorCode(t) != only_warned) return error.Corrupt;
        return turned(gpa, .{ .width = @intCast(w), .height = @intCast(h), .rgba = out }, orientation(data));
    }
    if (data.len > 12 and std.mem.eql(u8, data[0..4], "RIFF") and std.mem.eql(u8, data[8..12], "WEBP")) {
        const l = try webp.get();
        if (l.WebPGetInfo(data.ptr, data.len, &w, &h) == 0) return error.Corrupt;
        const out = try room(gpa, w, h);
        errdefer gpa.free(out);
        if (l.WebPDecodeRGBAInto(data.ptr, data.len, out.ptr, out.len, w * 4) == null) return error.Corrupt;
        return .{ .width = @intCast(w), .height = @intCast(h), .rgba = out };
    }
    return error.Unknown;
}
fn room(gpa: Allocator, w: c_int, h: c_int) ![]u8 {
    if (w <= 0 or h <= 0 or @as(i64, w) * h > most_dots) return error.TooLarge;
    return gpa.alloc(u8, @as(usize, @intCast(w)) * @as(usize, @intCast(h)) * 4);
}

/// How the camera was held, 1 to 8 as EXIF counts. 1: upright.
fn orientation(data: []const u8) u8 {
    var i: usize = 2;
    while (i + 4 <= data.len and data[i] == 0xff) {
        const len = std.mem.readInt(u16, data[i + 2 ..][0..2], .big);
        const end = @min(data.len, i + 2 + len);
        if (data[i + 1] == 0xda) return 1;
        const p = data[@min(end, i + 4)..end];
        i = end;
        if (p.len < 14 or !std.mem.startsWith(u8, p, "Exif\x00\x00")) continue;
        const x = p[6..];
        const order: std.lang.Endian = if (x[0] == 'I') .little else .big;
        const at = std.mem.readInt(u32, x[4..8], order);
        if (at > x.len or x.len - at < 2) return 1;
        const n = std.mem.readInt(u16, x[at..][0..2], order);
        for (0..n) |k| {
            const e = at + 2 + k * 12;
            if (e + 12 > x.len) return 1;
            if (std.mem.readInt(u16, x[e..][0..2], order) != 0x112) continue;
            const v = std.mem.readInt(u16, x[e + 8 ..][0..2], order);
            return if (v >= 1 and v <= 8) @intCast(v) else 1;
        }
        return 1;
    }
    return 1;
}
fn turned(gpa: Allocator, p: Raw, how: u8) !Raw {
    if (how == 1) return p;
    errdefer gpa.free(p.rgba);
    const side = how >= 5;
    const w = if (side) p.height else p.width;
    const h = if (side) p.width else p.height;
    const out = try gpa.alloc(u8, p.rgba.len);
    for (0..h) |y| for (0..w) |x| {
        const mx = p.width - 1;
        const my = p.height - 1;
        const from: [2]usize = switch (how) {
            2 => .{ mx - x, y },
            3 => .{ mx - x, my - y },
            4 => .{ x, my - y },
            5 => .{ y, x },
            6 => .{ y, my - x },
            7 => .{ mx - y, my - x },
            8 => .{ mx - y, x },
            else => .{ x, y },
        };
        @memcpy(out[(y * w + x) * 4 ..][0..4], p.rgba[(from[1] * p.width + from[0]) * 4 ..][0..4]);
    };
    gpa.free(p.rgba);
    return .{ .width = w, .height = h, .rgba = out };
}

const t_ = std.testing;

test "a photo whose end is missing is taken, one without a picture in it isn't" {
    const hex =
        "ffd8ffe000104a46494600010100000100010000ffdb00430050373c463c32504641465a55505f78c882786e6e78f5afb991c8ffffffff" ++
        "ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffc0000b080020002001011100ffc4001800000301" ++
        "010000000000000000000000000103040205ffc4001f10000201030501000000000000000000000001021321310304113281a1ffda0008" ++
        "010100003f0096361f1b0e8d87c6c73a9b96380d452c26594dcb1c06a2961325ebe8";
    var buf: [hex.len / 2]u8 = undefined;
    const data = try std.fmt.hexToBytes(&buf, hex);
    _ = turbo.get() catch return error.SkipZigTest;
    const p = try decode(t_.allocator, data);
    defer t_.allocator.free(p.rgba);
    try t_.expect(p.width == 32 and p.height == 32);
    try t_.expectError(error.Corrupt, decode(t_.allocator, data[0..80]));
}

test "a picture is copied, seen small and large, and goes again" {
    const dirs = private_file.testing_dir;
    const dir = try dirs.make("ryo-pictures");
    defer dirs.removeTree(dir.slice()) catch {};
    var line: [300]u8 = undefined;
    const block = [_:null]?[*:0]const u8{(try std.fmt.bufPrintSentinel(&line, "XDG_DATA_HOME={s}", .{dir.slice()}, 0)).ptr};
    var s: Pictures = .{ .gpa = t_.allocator, .env = .{ .block = &block } };
    defer s.deinit();
    const painted = std.enums.values(walls.Name).len;
    try t_.expectEqual(painted, s.all().len);
    // Red at the left, blue at the right, and very wide: the middle is taken.
    const w = 400;
    const h = 40;
    var rgba: [w * h * 4]u8 = undefined;
    for (0..w * h) |i| rgba[i * 4 ..][0..4].* = if (i % w < w / 2) .{ 200, 0, 0, 255 } else .{ 0, 0, 200, 255 };
    const file = try zui.draw.png.encode(t_.allocator, w, h, &rgba);
    defer t_.allocator.free(file);
    const from = try sys.Path.join(&.{ dir.slice(), "My picture.png" });
    try private_file.replace(from.slice(), file);
    s.add(&.{from});
    const name = while (true) {
        if (s.news()) |n| break n.last;
        sys.sleepNs(std.time.ns_per_ms);
    };
    try t_.expectEqualStrings("My picture", title(name.slice()));
    try t_.expect(s.all().len == painted + 1 and s.mine == 1 and s.all()[0].kind == .own);
    var b: [300]u8 = undefined;
    const called = try std.fmt.bufPrint(&b, own ++ "{s}", .{name.slice()});
    const look: walls.Look = .{};
    for ([_]u32{ 200, 900 }) |wide| {
        const i = s.get(called, &look, wide, wide / 2).?;
        const mid = wide / 4 * wide;
        try t_.expectEqual(0xffc80000, i.pixels[mid + 4]);
        try t_.expectEqual(0xff0000c8, i.pixels[mid + wide - 4]);
    }
    try t_.expect(!s.remove("../x"));
    try t_.expect(s.remove(name.slice()));
    try t_.expect(s.all().len == painted and s.mine == 0);
    // It can come back, until it is swept away.
    try t_.expectEqualStrings(name.slice(), s.restore().?.slice());
    try t_.expectEqual(1, s.all().len - painted);
    try t_.expectEqual(0xffc80000, s.get(called, &look, 100, 50).?.pixels[100 * 25 + 2]);
    try t_.expect(s.remove(name.slice()));
    s.sweep();
    try t_.expectEqual(null, s.restore());
    try t_.expectEqual(0, s.all().len - painted);
    try t_.expect(sys.stat(from.z(), true) != error.NotFound);
    // Several, and one of them isn't a picture. More are chosen before those are done.
    const words = try sys.Path.join(&.{ dir.slice(), "words.png" });
    try private_file.replace(words.slice(), "words");
    s.add(&.{ from, words, from });
    s.add(&.{words});
    var got: [2]Added = undefined;
    for (&got) |*o| o.* = while (true) {
        if (s.news()) |n| break n;
        sys.sleepNs(std.time.ns_per_ms);
    };
    try t_.expect(got[0].good == 2 and got[0].bad == 1 and got[1].good == 0 and got[1].bad == 1 and s.adding == null);
    try t_.expect(s.mine == 0 and s.all().len == painted + 2);
    try t_.expectEqualStrings(got[0].last.slice(), s.all()[0].slice()[own.len..]);
}

test "ours are painted once for each size and look" {
    var s: Pictures = .{ .gpa = t_.allocator, .env = .{ .block = &[_:null]?[*:0]const u8{} } };
    defer s.deinit();
    const a = s.get("glow", &.{}, 60, 30).?;
    try t_.expectEqual(a.pixels.ptr, s.get("glow", &.{}, 60, 30).?.pixels.ptr);
    const id = a.id;
    try t_.expect(s.get("glow", &.{ .light = true }, 60, 30).?.id != id);
    try t_.expectEqual(null, s.get("own:gone.png", &.{}, 60, 30));
}

test "a photo is turned the way it was taken" {
    const tiff = "II*\x00\x08\x00\x00\x00\x01\x00\x12\x01\x03\x00\x01\x00\x00\x00\x06\x00\x00\x00\x00\x00\x00\x00";
    try t_.expectEqual(6, orientation("\xff\xd8\xff\xe1\x00\x22Exif\x00\x00" ++ tiff ++ "\xff\xda\x00\x02"));
    try t_.expectEqual(1, orientation("\xff\xd8\xff\xda\x00\x02"));
    try t_.expectEqual(1, orientation("\xff\xd8\xff\xe1\x00\x10Exif\x00\x00II*\x00"));
    // Two dots beside each other, taken with the camera on its side: now above each other.
    const p: Raw = .{ .width = 2, .height = 1, .rgba = try t_.allocator.dupe(u8, &.{ 1, 1, 1, 1, 2, 2, 2, 2 }) };
    const q = try turned(t_.allocator, p, 6);
    defer t_.allocator.free(q.rgba);
    try t_.expect(q.width == 1 and q.height == 2 and q.rgba[0] == 1 and q.rgba[4] == 2);
    const r = try turned(t_.allocator, .{ .width = 2, .height = 1, .rgba = try t_.allocator.dupe(u8, &.{ 1, 1, 1, 1, 2, 2, 2, 2 }) }, 8);
    defer t_.allocator.free(r.rgba);
    try t_.expect(r.rgba[0] == 2);
}

test "the photos that come with RyOS lie among the painted ones" {
    const dirs = private_file.testing_dir;
    const dir = try dirs.make("ryo-shipped");
    defer dirs.removeTree(dir.slice()) catch {};
    var line: [2][300]u8 = undefined;
    const block = [_:null]?[*:0]const u8{ (try std.fmt.bufPrintSentinel(&line[0], "XDG_DATA_DIRS=/nowhere:{s}", .{dir.slice()}, 0)).ptr, (try std.fmt.bufPrintSentinel(&line[1], "XDG_DATA_HOME={s}/home", .{dir.slice()}, 0)).ptr };
    var s: Pictures = .{ .gpa = t_.allocator, .env = .{ .block = &block } };
    defer s.deinit();
    const at = try sys.Path.join(&.{ dir.slice(), "ryo/wallpapers" });
    try sys.makePath(at.slice(), 0o700);
    const file = try zui.draw.png.encode(t_.allocator, 2, 1, &.{ 9, 8, 7, 255, 9, 8, 7, 255 });
    defer t_.allocator.free(file);
    // Two as they should be, and some that aren't.
    for ([_][]const u8{ "02-landscape-Blue hour", "02-landscape-Blue hour.small", "05-illustration-A-B", "notes", "77-own-Mine", "1-abstract-X" }) |n| {
        var b: [100]u8 = undefined;
        try private_file.replace((try sys.Path.join(&.{ at.slice(), try std.fmt.bufPrint(&b, "{s}.png", .{n}) })).slice(), file);
    }
    const all = s.all();
    try t_.expectEqual(std.enums.values(walls.Name).len + 2, all.len);
    for ([_][]const u8{ "Afterglow", "Blue hour", "A-B", "Fold" }, all[0..4]) |name, *w| try t_.expectEqualStrings(name, titleOf(w.slice()));
    try t_.expect(all[1].kind == .landscape and all[2].kind == .illustration and all[all.len - 1].kind == .plain);
    try t_.expectEqual(0xff090807, s.get(all[1].slice(), &.{}, 20, 10).?.pixels[5]);
    try t_.expectEqual(null, s.get("ryo:../../x.png", &.{}, 20, 10));
}

test "a large one is made beside all else, and is there when it is asked for again" {
    var s: Pictures = .{ .gpa = t_.allocator, .env = .{ .block = &[_:null]?[*:0]const u8{} } };
    defer s.deinit();
    const look: walls.Look = .{};
    try t_.expect(!s.fetch("glow", &look, 900, 500));
    // Another one is only begun when this is done.
    try t_.expect(!s.fetch("deep", &look, 900, 500));
    while (!s.stepped()) sys.sleepNs(std.time.ns_per_ms);
    try t_.expect(s.fetch("glow", &look, 900, 500));
    const n = s.have.count();
    try t_.expect(s.get("glow", &look, 900, 500) != null and s.have.count() == n);
    // One that isn't there any more isn't waited for a second time.
    try t_.expect(!s.fetch("own:gone.png", &look, 900, 500));
    while (!s.stepped()) sys.sleepNs(std.time.ns_per_ms);
    try t_.expectEqual(null, s.get("own:gone.png", &look, 900, 500));
}
