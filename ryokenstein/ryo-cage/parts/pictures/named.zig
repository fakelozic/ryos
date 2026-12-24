//! Pictures that apps name in messages and in the background: a file, or a name in a folder of their own.
//! Anything may be behind such a name, so a thread of its own reads them, only plain files of a sane size,
//! and only a few are kept. The apps' own pictures are in icons.zig.

const std = @import("std");
const zui = @import("zui");
const png = @import("png.zig");
const icons = @import("icons.zig");
const theme = @import("icon_theme.zig");
const sys = zui.os.sys;
const load = zui.os.load;
const Allocator = std.mem.Allocator;
const Image = zui.draw.canvas.Image;

/// So many are kept.
pub const most = 64;
const most_bytes = 12 << 20;
const most_svg = 1 << 20;
const most_px = 256;
/// As wide and as tall a picture from an app may be: what the notification portal allows too. A few KB can say
/// that they are 4096 × 4096, and reading that takes a quarter of a second.
const most_side = 512;

const jpeg = load.Library(struct {
    tjInitDecompress: *const fn () callconv(.c) ?*anyopaque,
    tjDestroy: *const fn (*anyopaque) callconv(.c) c_int,
    tjDecompressHeader3: *const fn (*anyopaque, [*]const u8, c_ulong, *c_int, *c_int, *c_int, *c_int) callconv(.c) c_int,
    tjDecompress2: *const fn (*anyopaque, [*]const u8, c_ulong, [*]u8, c_int, c_int, c_int, c_int, c_int) callconv(.c) c_int,
}, "libturbojpeg.so.0");

/// What is asked for. `folder`: where the app keeps pictures of its own. `tint`: the colour of one that is
/// only a shape, 0 for its own colours.
const Ask = struct {
    folder: []const u8,
    name: []const u8,
    px: u32,
    tint: u32,

    fn same(a: Ask, b: Ask) bool {
        return a.px == b.px and a.tint == b.tint and std.mem.eql(u8, a.name, b.name) and std.mem.eql(u8, a.folder, b.folder);
    }
};
const Entry = struct {
    ask: Ask,
    /// Holds the words of `ask`.
    words: []u8,
    state: enum { coming, none, there } = .coming,
    pixels: []u32 = &.{},
    id: u64 = 0,
    used: u64 = 0,
};

var ids: u64 = 0;
/// A number no other picture has.
pub fn newId() u64 {
    ids += 1;
    return 0x4e00_0000_0000_0000 | ids;
}

pub const Pictures = struct {
    gpa: Allocator,
    list: std.ArrayList(*Entry) = .empty,
    /// Still in the last picture of a surface.
    dead: std.ArrayList([]u32) = .empty,
    turn: u64 = 1,
    /// One had to go: what is drawn must be drawn anew.
    went: bool = false,
    env: sys.Environ,
    maker: ?*Maker = null,
    failed: bool = false,

    pub const Answer = union(enum) { coming, none, image: Image };

    pub fn deinit(s: *Pictures) void {
        if (s.maker) |m| m.stop();
        for (s.list.items) |e| s.free(e);
        for (s.dead.items) |p| s.gpa.free(p);
        s.list.deinit(s.gpa);
        s.dead.deinit(s.gpa);
    }
    fn free(s: *Pictures, e: *Entry) void {
        s.gpa.free(e.words);
        s.gpa.free(e.pixels);
        s.gpa.destroy(e);
    }

    /// Between two pictures.
    pub fn bury(s: *Pictures) void {
        for (s.dead.items) |p| s.gpa.free(p);
        s.dead.clearRetainingCapacity();
        s.turn += 1;
    }
    /// Pixels that aren't needed any more, but may still be in a picture.
    pub fn drop(s: *Pictures, pixels: []const u32) void {
        if (pixels.len == 0) return;
        s.dead.append(s.gpa, @constCast(pixels)) catch {};
        s.went = true;
    }

    pub fn fd(s: *const Pictures) sys.fd_t {
        return if (s.maker) |m| m.done.fd else -1;
    }

    pub fn get(s: *Pictures, folder: []const u8, name: []const u8, px: u32, tint: u32) Answer {
        if (s.failed or name.len == 0 or name.len > 1024 or folder.len > 1024 or px == 0 or px > most_px) return .none;
        const ask: Ask = .{ .folder = folder, .name = name, .px = px, .tint = tint };
        for (s.list.items) |e| if (e.ask.same(ask)) {
            e.used = s.turn;
            return switch (e.state) {
                .coming => .coming,
                .none => .none,
                .there => .{ .image = .{ .pixels = e.pixels, .width = px, .height = px, .id = e.id } },
            };
        };
        s.begin(ask) catch return .none;
        return .coming;
    }

    /// The file may be another one now, as a player writes each cover over the last: it is read again.
    pub fn renew(s: *Pictures, file: []const u8) void {
        if (file.len == 0 or file[0] != '/') return;
        var i = s.list.items.len;
        while (i > 0) {
            i -= 1;
            const e = s.list.items[i];
            if (e.state != .coming and std.mem.eql(u8, e.ask.name, file)) s.lose(i);
        }
    }
    fn lose(s: *Pictures, i: usize) void {
        const e = s.list.swapRemove(i);
        s.drop(e.pixels);
        e.pixels = &.{};
        s.free(e);
    }

    fn begin(s: *Pictures, ask: Ask) !void {
        if (s.list.items.len >= most) {
            var oldest: ?usize = null;
            for (s.list.items, 0..) |e, i| {
                if (e.state != .coming and e.used < s.turn and (oldest == null or e.used < s.list.items[oldest.?].used)) oldest = i;
            }
            s.lose(oldest orelse return error.Full);
        }
        if (s.maker == null) s.maker = Maker.start(s.gpa, s.env) catch |err| {
            s.failed = true;
            return err;
        };
        const words = try std.mem.concat(s.gpa, u8, &.{ ask.folder, ask.name });
        errdefer s.gpa.free(words);
        const e = try s.gpa.create(Entry);
        errdefer s.gpa.destroy(e);
        e.* = .{ .words = words, .used = s.turn, .ask = .{ .folder = words[0..ask.folder.len], .name = words[ask.folder.len..], .px = ask.px, .tint = ask.tint } };
        try s.list.append(s.gpa, e);
        errdefer _ = s.list.pop();
        try s.maker.?.want(e);
    }

    /// Takes in what is done. True: there is something new to see.
    pub fn take(s: *Pictures) bool {
        const m = s.maker orelse return false;
        _ = m.done.take();
        m.lock.lock();
        defer m.lock.unlock();
        defer m.made.clearRetainingCapacity();
        for (m.made.items) |q| {
            // Its place is still there: one that is coming is never let go.
            q.entry.pixels = q.pixels;
            q.entry.id = newId();
            q.entry.state = if (q.pixels.len > 0) .there else .none;
        }
        return m.made.items.len > 0;
    }
    pub fn waits(s: *const Pictures) bool {
        for (s.list.items) |e| if (e.state == .coming) return true;
        return false;
    }
};

const Maker = struct {
    gpa: Allocator,
    arena: std.heap.ArenaAllocator,
    lock: zui.os.Mutex = .{},
    wanted: std.ArrayList(*Entry) = .empty,
    made: std.ArrayList(Made) = .empty,
    quit: bool = false,
    more: zui.os.sync.Bell,
    done: zui.os.sync.Bell,
    thread: std.Thread = undefined,
    own: theme.Own = undefined,

    const Made = struct { entry: *Entry, pixels: []u32 };

    fn start(gpa: Allocator, env: sys.Environ) !*Maker {
        const m = try gpa.create(Maker);
        errdefer gpa.destroy(m);
        const more: zui.os.sync.Bell = try .open();
        errdefer more.close();
        const done: zui.os.sync.Bell = try .open();
        errdefer done.close();
        m.* = .{ .gpa = gpa, .arena = .init(gpa), .more = more, .done = done };
        errdefer m.arena.deinit();
        m.own = .init(gpa, try .fromEnv(m.arena.allocator(), env.folder("HOME"), env.folder("XDG_DATA_HOME"), env.get("XDG_DATA_DIRS")));
        m.thread = try std.Thread.spawn(.{ .stack_size = 8 << 20 }, work, .{m});
        return m;
    }
    fn stop(m: *Maker) void {
        @atomicStore(bool, &m.quit, true, .release);
        m.more.ring();
        m.thread.join();
        for (m.made.items) |q| m.gpa.free(q.pixels);
        m.made.deinit(m.gpa);
        m.wanted.deinit(m.gpa);
        m.own.deinit();
        m.more.close();
        m.done.close();
        m.arena.deinit();
        m.gpa.destroy(m);
    }
    fn want(m: *Maker, e: *Entry) !void {
        m.lock.lock();
        defer m.lock.unlock();
        try m.wanted.append(m.gpa, e);
        // Room for the answer: it must never get lost.
        try m.made.ensureTotalCapacity(m.gpa, most + 1);
        m.more.ring();
    }

    fn work(m: *Maker) void {
        while (true) {
            m.more.wait() catch return;
            while (true) {
                if (@atomicLoad(bool, &m.quit, .acquire)) return;
                m.lock.lock();
                const next: ?*Entry = if (m.wanted.items.len > 0) m.wanted.orderedRemove(0) else null;
                m.lock.unlock();
                const e = next orelse break;
                // The words and the size of an entry never change.
                const pixels: []u32 = m.make(e.ask) orelse &.{};
                m.lock.lock();
                m.made.appendAssumeCapacity(.{ .entry = e, .pixels = pixels });
                m.lock.unlock();
                m.done.ring();
            }
        }
    }

    fn make(m: *Maker, ask: Ask) ?[]u32 {
        const path = m.find(ask) orelse return null;
        const pixels = m.gpa.alloc(u32, ask.px * ask.px) catch return null;
        if (!read(m.gpa, path, ask.px, pixels)) {
            m.gpa.free(pixels);
            return null;
        }
        if (ask.tint != 0) paint(pixels, ask.tint);
        return pixels;
    }

    fn find(m: *Maker, ask: Ask) ?sys.Path {
        if (ask.name[0] == '/') return sys.Path.from(ask.name) catch null;
        if (!theme.validName(ask.name)) return null;
        if (ask.folder.len > 0 and ask.folder[0] == '/') {
            // Most have the picture right there; some keep a whole theme in it.
            for ([_][]const u8{ "", "hicolor/scalable/apps", "hicolor/scalable/status", "hicolor/48x48/apps", "hicolor/32x32/apps", "hicolor/24x24/apps", "hicolor/22x22/apps", "hicolor/22x22/status", "hicolor/16x16/apps" }) |below| for ([_][]const u8{ "svg", "png" }) |end| {
                var b: [4096]u8 = undefined;
                const p = std.fmt.bufPrint(&b, "{s}/{s}{s}{s}.{s}", .{ ask.folder, below, if (below.len > 0) "/" else "", ask.name, end }) catch continue;
                const path = sys.Path.from(p) catch continue;
                if (sys.versionAt(path.z()) == .file) return path;
            };
        }
        return (m.own.find(ask.name, ask.px) orelse return null).path;
    }
};

/// Reads the picture in a file, whatever its kind, and fits it into `px` × `px`.
fn read(gpa: Allocator, path: sys.Path, px: u32, out: []u32) bool {
    const data = plainFile(gpa, path.z()) orelse return false;
    defer gpa.free(data);
    return decode(gpa, data, px, out, 4096);
}

fn decode(gpa: Allocator, data: []const u8, px: u32, out: []u32, side: u32) bool {
    if (std.mem.startsWith(u8, data, "\x89PNG")) {
        var p = png.decodeUpTo(gpa, data, side) catch return false;
        defer p.deinit(gpa);
        icons.shrink(gpa, p.rgba, p.width, p.height, px, out) catch return false;
        return true;
    }
    if (std.mem.startsWith(u8, data, "\xff\xd8\xff")) return photo(gpa, data, px, out, side);
    if (data.len > most_svg) return false;
    if (std.mem.find(u8, data[0..@min(data.len, 4096)], "<svg") == null) return false;
    return icons.renderSvg(data, px, out);
}

/// The same for one that came over the bus, at once: only what is read quickly.
pub fn decodeSmall(gpa: Allocator, data: []const u8, px: u32, out: []u32) bool {
    return (std.mem.startsWith(u8, data, "\x89PNG") or std.mem.startsWith(u8, data, "\xff\xd8\xff")) and decode(gpa, data, px, out, most_side);
}
/// How many points `decodeSmall` would have to read: what a picture costs, before it is read.
pub fn points(data: []const u8) usize {
    if (!std.mem.startsWith(u8, data, "\x89PNG") or data.len < 24) return most_side * most_side;
    return @as(usize, @min(most_side, std.mem.readInt(u32, data[16..20], .big))) * @min(most_side, std.mem.readInt(u32, data[20..24], .big));
}

fn photo(gpa: Allocator, data: []const u8, px: u32, out: []u32, side: u32) bool {
    const j = jpeg.get() catch return false;
    const h = j.tjInitDecompress() orelse return false;
    defer _ = j.tjDestroy(h);
    var w: c_int = 0;
    var tall: c_int = 0;
    var kind: [2]c_int = undefined;
    if (j.tjDecompressHeader3(h, data.ptr, data.len, &w, &tall, &kind[0], &kind[1]) != 0) return false;
    if (w <= 0 or tall <= 0 or w > side or tall > side or @as(i64, w) * tall > 16 << 20) return false;
    // It can be read at a half, a quarter or an eighth.
    var part: c_int = 1;
    while (part < 8 and @divFloor(@max(w, tall), part * 2) >= 2 * @as(c_int, @intCast(px))) part *= 2;
    const small = [2]c_int{ @divFloor(w + part - 1, part), @divFloor(tall + part - 1, part) };
    const rgba = gpa.alloc(u8, @as(usize, @intCast(small[0])) * @as(usize, @intCast(small[1])) * 4) catch return false;
    defer gpa.free(rgba);
    const as_rgba = 7;
    if (j.tjDecompress2(h, data.ptr, data.len, rgba.ptr, small[0], small[0] * 4, small[1], as_rgba, 0) != 0) return false;
    icons.shrink(gpa, rgba, @intCast(small[0]), @intCast(small[1]), px, out) catch return false;
    return true;
}

/// A plain file, never a device or a pipe: those could hold us up for ever.
fn plainFile(gpa: Allocator, path: [*:0]const u8) ?[]u8 {
    const fd = sys.open(path, .{ .ACCMODE = .RDONLY, .CLOEXEC = true, .NONBLOCK = true, .NOCTTY = true }, 0) catch return null;
    defer sys.close(fd);
    const st = sys.fstat(fd) catch return null;
    if (st.kind != .file or st.size == 0 or st.size > most_bytes) return null;
    const buf = gpa.alloc(u8, st.size) catch return null;
    var n: usize = 0;
    while (n < buf.len) {
        const got = sys.read(fd, buf[n..]) catch break;
        if (got == 0) break;
        n += got;
    }
    if (n < buf.len) {
        gpa.free(buf);
        return null;
    }
    return buf;
}

/// Only the shape is kept.
fn paint(pixels: []u32, color: u32) void {
    for (pixels) |*p| {
        const a = p.* >> 24;
        var o: u32 = a << 24;
        inline for (.{ 16, 8, 0 }) |k| o |= ((color >> k & 0xff) * a + 127) / 255 << k;
        p.* = o;
    }
}

/// Pixels that came over the bus, fitted into `px` × `px`. `stride`: from one row to the next.
pub fn fit(gpa: Allocator, data: []const u8, w: u32, h: u32, stride: usize, channels: u32, order: enum { rgba, argb }, px: u32) ?[]u32 {
    if (w == 0 or h == 0 or w > 2048 or h > 2048 or channels < 3 or channels > 4 or px == 0 or px > most_px) return null;
    if (stride < @as(usize, w) * channels or stride > data.len or (stride * (h - 1)) + @as(usize, w) * channels > data.len) return null;
    // A large one first loses whole rows and columns: that costs little, and a few hundred are plenty.
    const skip: u32 = @max(1, @max(w, h) / (px * 6));
    const sw = (w + skip - 1) / skip;
    const sh = (h + skip - 1) / skip;
    const rgba = gpa.alloc(u8, @as(usize, sw) * sh * 4) catch return null;
    defer gpa.free(rgba);
    for (0..sh) |y| {
        const row = data[y * skip * stride ..];
        for (0..sw) |x| {
            const p = row[x * skip * channels ..][0..channels];
            const o = rgba[(y * sw + x) * 4 ..][0..4];
            o.* = switch (order) {
                .rgba => .{ p[0], p[1], p[2], if (channels == 4) p[3] else 255 },
                .argb => .{ p[1], p[2], p[channels - 1], p[0] },
            };
        }
    }
    const out = gpa.alloc(u32, px * px) catch return null;
    icons.shrink(gpa, rgba, sw, sh, px, out) catch {
        gpa.free(out);
        return null;
    };
    return out;
}

/// The path in a `file://` address, or the path itself; null if it is neither.
pub fn pathOf(a: Allocator, name: []const u8) ?[]const u8 {
    if (name.len > 0 and name[0] == '/') return name;
    const rest = if (std.mem.startsWith(u8, name, "file://localhost/")) name["file://localhost".len..] else if (std.mem.startsWith(u8, name, "file:///")) name["file://".len..] else return null;
    const out = a.alloc(u8, rest.len) catch return null;
    var n: usize = 0;
    var i: usize = 0;
    while (i < rest.len) : (n += 1) {
        if (rest[i] == '%' and i + 2 < rest.len) if (std.fmt.parseInt(u8, rest[i + 1 ..][0..2], 16)) |c| {
            if (c == 0) return null;
            out[n] = c;
            i += 3;
            continue;
        } else |_| {};
        out[n] = rest[i];
        i += 1;
    }
    return out[0..n];
}

const t = std.testing;

test "pixels from the bus: too few, too large or too narrow is nothing, and colours are where they belong" {
    const gpa = t.allocator;
    const two = [_]u8{ 1, 2, 3, 255, 1, 2, 3, 255, 1, 2, 3, 255, 1, 2, 3, 255 };
    const good = fit(gpa, &two, 2, 2, 8, 4, .rgba, 2).?;
    defer gpa.free(good);
    try t.expectEqual(0xff010203, good[0]);
    const other = fit(gpa, &two, 2, 1, 8, 4, .argb, 2).?;
    defer gpa.free(other);
    // Its colours are weaker by its own opacity.
    try t.expectEqual(0x01, other[0] >> 24);
    try t.expect(fit(gpa, two[0..15], 2, 2, 8, 4, .rgba, 2) == null);
    try t.expect(fit(gpa, &two, 2, 2, 7, 4, .rgba, 2) == null);
    try t.expect(fit(gpa, &two, 0, 2, 8, 4, .rgba, 2) == null);
    try t.expect(fit(gpa, &two, 4000, 1, 16000, 4, .rgba, 2) == null);
    try t.expect(fit(gpa, &two, 2, 2, std.math.maxInt(usize) / 2, 4, .rgba, 2) == null);
    try t.expect(fit(gpa, &two, 2, 2, 8, 1, .rgba, 2) == null);
    const big = try gpa.alloc(u8, 2048 * 2048 * 3);
    defer gpa.free(big);
    @memset(big, 200);
    const small = fit(gpa, big, 2048, 2048, 2048 * 3, 3, .rgba, 36).?;
    defer gpa.free(small);
    for (small) |p| try t.expect(p >> 24 >= 254 and p & 0xff >= 198 and p & 0xff <= 201);
}

test "a picture from an app is no larger than an app's picture needs to be" {
    const all = try t.allocator.alloc(u8, 4 * (most_side + 1) * 8);
    defer t.allocator.free(all);
    @memset(all, 255);
    var out: [16 * 16]u32 = undefined;
    for ([_]struct { u32, bool }{ .{ most_side, true }, .{ most_side + 1, false } }) |c| for ([_][2]u32{ .{ c[0], 8 }, .{ 8, c[0] } }) |size| {
        const data = try zui.draw.png.encode(t.allocator, size[0], size[1], all[0 .. 4 * c[0] * 8]);
        defer t.allocator.free(data);
        try t.expectEqual(c[1], decodeSmall(t.allocator, data, 16, &out));
        try t.expectEqual(most_side * 8, points(data));
        // One of ours, in a file, may be.
        try t.expect(decode(t.allocator, data, 16, &out, 4096));
    };
}

test "addresses of files" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("/a b/\u{e9}.png", pathOf(a, "file:///a%20b/%C3%A9.png").?);
    try t.expectEqualStrings("/x%zz", pathOf(a, "file:///x%zz").?);
    try t.expectEqualStrings("/x", pathOf(a, "/x").?);
    for ([_][]const u8{ "", "x", "http://a/b", "file://other/x", "file:///a%00b" }) |bad| try t.expect(pathOf(a, bad) == null);
}

fn waitFor(s: *Pictures, folder: []const u8, name: []const u8, px: u32, color: u32) !Pictures.Answer {
    for (0..3000) |_| {
        const a = s.get(folder, name, px, color);
        if (a != .coming) return a;
        sys.sleepNs(std.time.ns_per_ms);
        _ = s.take();
    }
    return error.TooLong;
}

test "files: a picture, no picture, a pipe, a device, and no more than a few kept" {
    const dirs = zui.os.private_file.testing_dir;
    const dir = try dirs.make("ryo-pictures");
    defer dirs.removeTree(dir.slice()) catch {};
    var pixels: [8 * 8]u32 = @splat(0xff336699);
    var c: zui.draw.Canvas = .init(&pixels, 8, 8, .argb8888, .one);
    const rgba = try zui.draw.golden.toRgba(t.allocator, &c);
    defer t.allocator.free(rgba);
    const data = try zui.draw.png.encode(t.allocator, 8, 8, rgba);
    defer t.allocator.free(data);
    var b: [600]u8 = undefined;
    try zui.os.private_file.replace(try std.fmt.bufPrint(&b, "{s}/face-symbolic.png", .{dir.slice()}), data);
    try zui.os.private_file.replace(try std.fmt.bufPrint(&b, "{s}/ryo-bad.png", .{dir.slice()}), "\x89PNG nothing");
    const pipe = try sys.Path.join(&.{ dir.slice(), "ryo-pipe.png" });
    _ = std.os.linux.mknod(pipe.z(), std.os.linux.S.IFIFO | 0o600, 0);
    var s: Pictures = .{ .gpa = t.allocator, .env = .{ .block = &[_:null]?[*:0]const u8{} } };
    defer s.deinit();
    const good = try waitFor(&s, dir.slice(), "face-symbolic", 8, 0);
    try t.expectEqual(0xff336699, good.image.pixels[9]);
    const shape = try waitFor(&s, dir.slice(), "face-symbolic", 8, 0xffff0000);
    try t.expectEqual(0xffff0000, shape.image.pixels[9]);
    for ([_][]const u8{ "ryo-bad", "ryo-pipe", "ryo-none", "../face-symbolic", "/dev/zero", "/dev/tty", "/", "/proc/self/mem" }) |name| try t.expectEqual(.none, std.meta.activeTag(try waitFor(&s, dir.slice(), name, 8, 0)));
    // Written over, it is read again when somebody says so.
    const other: [8 * 8]u32 = @splat(0xff102030);
    pixels = other;
    const next = try zui.draw.golden.toRgba(t.allocator, &c);
    defer t.allocator.free(next);
    const over = try zui.draw.png.encode(t.allocator, 8, 8, next);
    defer t.allocator.free(over);
    const file = try std.fmt.bufPrint(&b, "{s}/face-symbolic.png", .{dir.slice()});
    const full = try waitFor(&s, "", file, 8, 0);
    try t.expectEqual(0xff336699, full.image.pixels[9]);
    try zui.os.private_file.replace(file, over);
    try t.expectEqual(0xff336699, (try waitFor(&s, "", file, 8, 0)).image.pixels[9]);
    s.renew(file);
    try t.expectEqual(0xff102030, (try waitFor(&s, "", file, 8, 0)).image.pixels[9]);
    for (0..3 * most) |i| {
        s.bury();
        _ = try waitFor(&s, dir.slice(), "face-symbolic", @intCast(1 + i % 200), 0);
        try t.expect(s.list.items.len <= most);
    }
}
