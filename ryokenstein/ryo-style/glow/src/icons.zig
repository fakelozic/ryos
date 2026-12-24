//! From Watchtower. The apps' own pictures: no icon theme may change them. Each is drawn once at the exact
//! size and kept in ~/.cache/ryo, so later starts only read it.

const std = @import("std");
const zui = @import("zui");
const png = @import("png.zig");
const theme = @import("icon_theme.zig");
const sys = zui.os.sys;
const load = zui.os.load;
const Image = zui.draw.canvas.Image;

const Box = extern struct { x: f64, y: f64, w: f64, h: f64 };
const rsvg = load.Library(struct {
    rsvg_handle_new_from_data: *const fn ([*]const u8, usize, ?*?*anyopaque) callconv(.c) ?*anyopaque,
    rsvg_handle_render_document: *const fn (*anyopaque, *anyopaque, *const Box, ?*?*anyopaque) callconv(.c) c_int,
}, "librsvg-2.so.2");
const cairo = load.Library(struct {
    cairo_image_surface_create_for_data: *const fn ([*]u8, c_int, c_int, c_int, c_int) callconv(.c) *anyopaque,
    cairo_create: *const fn (*anyopaque) callconv(.c) *anyopaque,
    cairo_destroy: *const fn (*anyopaque) callconv(.c) void,
    cairo_surface_flush: *const fn (*anyopaque) callconv(.c) void,
    cairo_surface_destroy: *const fn (*anyopaque) callconv(.c) void,
}, "libcairo.so.2");
const gobject = load.Library(struct {
    g_object_unref: *const fn (*anyopaque) callconv(.c) void,
}, "libgobject-2.0.so.0");

pub fn renderSvg(data: []const u8, px: u32, out: []u32) bool {
    const r = rsvg.get() catch return false;
    const c = cairo.get() catch return false;
    const g = gobject.get() catch return false;
    const handle = r.rsvg_handle_new_from_data(data.ptr, data.len, null) orelse return false;
    defer g.g_object_unref(handle);
    @memset(out, 0);
    const n: c_int = @intCast(px);
    const surface = c.cairo_image_surface_create_for_data(@ptrCast(out.ptr), 0, n, n, n * 4);
    defer c.cairo_surface_destroy(surface);
    const cr = c.cairo_create(surface);
    defer c.cairo_destroy(cr);
    const good = r.rsvg_handle_render_document(handle, cr, &.{ .x = 0, .y = 0, .w = @floatFromInt(px), .h = @floatFromInt(px) }, null) != 0;
    c.cairo_surface_flush(surface);
    return good;
}

/// KDE draws some of its icons in one colour and leaves it to the desktop which: they say so with a style of this name.
/// Theirs is almost black. This grey is seen on dark and on light.
fn tinted(svg: []u8) void {
    const from = std.mem.find(u8, svg, "\"current-color-scheme\"") orelse return;
    const to = std.mem.findPos(u8, svg, from, "</style>") orelse return;
    for ([_][]const u8{ "#232629", "#fcfcfc", "#eff0f1" }) |c| {
        var at = from;
        while (std.mem.findPos(u8, svg[0..to], at, c)) |i| : (at = i + c.len) @memcpy(svg[i..][0..c.len], "#8a90a3");
    }
}

/// A "-symbolic" icon is a shape in one colour, almost black, that GTK gives the colour of the words beside it. Where an
/// app has nothing else it stands alone, and gets the same grey.
fn shaped(px: []u32) void {
    for (px) |*p| {
        const a = p.* >> 24;
        p.* = a << 24 | (0x8a * a + 127) / 255 << 16 | (0x90 * a + 127) / 255 << 8 | (0xa3 * a + 127) / 255;
    }
}

/// Fits straight-alpha RGBA into `px` × `px`. Edges stay as clear as they can be on so few pixels, without lines beside
/// them that were never there: Catmull and Rom's curve, first along the rows, then down.
pub fn shrink(gpa: std.mem.Allocator, rgba: []const u8, w: u32, h: u32, px: u32, out: []u32) error{OutOfMemory}!void {
    @memset(out, 0);
    if (w == 0 or h == 0) return;
    const step = @as(f32, @floatFromInt(@max(w, h))) / @as(f32, @floatFromInt(px));
    const wide: u32 = @intFromFloat(std.math.clamp(@round(@as(f32, @floatFromInt(w)) / step), 1, @as(f32, @floatFromInt(px))));
    const tall: u32 = @intFromFloat(std.math.clamp(@round(@as(f32, @floatFromInt(h)) / step), 1, @as(f32, @floatFromInt(px))));
    const rows = try gpa.alloc(V, @as(usize, wide) * h);
    defer gpa.free(rows);
    for (0..wide) |x| {
        const q: Reach = .of(x, w, wide);
        for (0..h) |y| {
            var sum: V = @splat(0);
            for (q.from..q.to) |i| {
                const p: V = @floatFromInt(@as(@Vector(4, u8), rgba[(y * w + i) * 4 ..][0..4].*));
                sum += p * V{ p[3], p[3], p[3], 255 } * @as(V, @splat(q.weight(i) / 255));
            }
            rows[y * wide + x] = sum / @as(V, @splat(q.all));
        }
    }
    const left = (px - wide) / 2;
    const top = (px - tall) / 2;
    for (0..tall) |y| {
        const q: Reach = .of(y, h, tall);
        for (0..wide) |x| {
            var sum: V = @splat(0);
            for (q.from..q.to) |i| sum += rows[i * wide + x] * @as(V, @splat(q.weight(i)));
            const v = @round(sum / @as(V, @splat(q.all)));
            const a = std.math.clamp(v[3], 0, 255);
            // No colour is brighter than there is of it.
            const c: [4]u8 = @as(@Vector(4, u8), @intFromFloat(@min(@max(v, @as(V, @splat(0))), @as(V, @splat(a)))));
            out[(top + y) * px + left + x] = @as(u32, c[3]) << 24 | @as(u32, c[0]) << 16 | @as(u32, c[1]) << 8 | c[2];
        }
    }
}
const V = @Vector(4, f32);

/// Which pixels one of the new ones is made from, and how much each counts.
const Reach = struct {
    from: usize,
    to: usize,
    mid: f32,
    step: f32,
    all: f32,

    fn of(i: usize, have: u32, want: u32) Reach {
        const step = @max(1, @as(f32, @floatFromInt(have)) / @as(f32, @floatFromInt(want)));
        const mid = (@as(f32, @floatFromInt(i)) + 0.5) * @as(f32, @floatFromInt(have)) / @as(f32, @floatFromInt(want)) - 0.5;
        var r: Reach = .{
            .from = @intFromFloat(@max(0, @ceil(mid - 2 * step))),
            .to = @min(have, @as(usize, @intFromFloat(@floor(mid + 2 * step))) + 1),
            .mid = mid,
            .step = step,
            .all = 0,
        };
        for (r.from..r.to) |k| r.all += r.weight(k);
        return r;
    }
    fn weight(r: *const Reach, i: usize) f32 {
        const t = @abs(@as(f32, @floatFromInt(i)) - r.mid) / r.step;
        if (t >= 2) return 0;
        return if (t < 1) (1.5 * t - 2.5) * t * t + 1 else ((2.5 - 0.5 * t) * t - 4) * t + 2;
    }
};

/// The icons asked for, made by a thread of their own: finding and drawing one takes longer than a
/// picture may.
pub const Icons = struct {
    gpa: std.mem.Allocator,
    maker: Maker,
    /// What was asked for, and what came of it.
    have: std.StringHashMapUnmanaged(Slot) = .empty,
    keys: std.heap.ArenaAllocator,
    /// Counts the pictures of the window.
    turn: u32 = 0,
    /// How many are still to come.
    coming: usize = 0,
    thread: ?std.Thread = null,
    failed: bool = false,

    const Slot = struct { done: bool = false, image: ?Image = null };
    pub const Answer = union(enum) { coming, none, image: Image };

    pub fn init(gpa: std.mem.Allocator, env: sys.Environ) !Icons {
        return .{ .gpa = gpa, .keys = .init(gpa), .maker = try .init(gpa, env) };
    }

    pub fn deinit(s: *Icons) void {
        if (s.thread) |t| {
            @atomicStore(bool, &s.maker.quit, true, .release);
            s.maker.more.ring();
            t.join();
        }
        s.have.deinit(s.gpa);
        s.keys.deinit();
        s.maker.deinit();
    }

    /// Woken when some are done.
    pub fn fd(s: *const Icons) sys.fd_t {
        return s.maker.done.fd;
    }

    pub fn frame(s: *Icons) void {
        s.turn +%= 1;
    }

    /// By the picture's name, or the path of its file.
    pub fn get(s: *Icons, name: []const u8, px: u32) Answer {
        if (s.failed or px == 0 or px > 512 or name.len > 4096 or name.len == 0) return .none;
        var buf: [4200]u8 = undefined;
        const key = std.fmt.bufPrint(&buf, "{s}@{d}", .{ name, px }) catch return .none;
        if (s.have.get(key)) |slot| return if (!slot.done) .coming else if (slot.image) |i| .{ .image = i } else .none;
        const kept = s.keys.allocator().dupe(u8, key) catch return .none;
        s.have.put(s.gpa, kept, .{}) catch return .none;
        // The thread has the key too, and nobody changes it.
        s.maker.lock.lock();
        const good = s.maker.wanted.append(s.gpa, .{ .key = kept, .name = kept[0..name.len], .px = px, .turn = s.turn });
        s.maker.lock.unlock();
        good catch return .none;
        if (s.thread == null) s.thread = std.Thread.spawn(.{ .stack_size = 8 << 20 }, Maker.work, .{&s.maker}) catch {
            s.failed = true;
            return .none;
        };
        s.coming += 1;
        s.maker.more.ring();
        return .coming;
    }

    /// Takes in what is done. True when something is.
    pub fn take(s: *Icons) bool {
        _ = s.maker.done.take();
        s.maker.lock.lock();
        defer s.maker.lock.unlock();
        defer s.maker.made.clearRetainingCapacity();
        for (s.maker.made.items) |m| {
            if (s.have.getPtr(m.key)) |slot| slot.* = .{ .done = true, .image = m.image };
            s.coming -= 1;
        }
        return s.maker.made.items.len > 0;
    }
};

/// The thread's side.
const Maker = struct {
    gpa: std.mem.Allocator,
    lock: zui.os.Mutex = .{},
    wanted: std.ArrayList(Wanted) = .empty,
    made: std.ArrayList(Made) = .empty,
    quit: bool = false,
    more: zui.os.sync.Bell,
    done: zui.os.sync.Bell,

    // Only the thread's, once it runs.
    arena: std.heap.ArenaAllocator,
    own: theme.Own,
    cache: ?sys.Path,
    /// By the icon's own name: many files have the same.
    known: std.StringHashMapUnmanaged(?Image) = .empty,
    count: u64 = 0,

    const Wanted = struct { key: []const u8, name: []const u8, px: u32, turn: u32 };
    const Made = struct { key: []const u8, image: ?Image };

    fn init(gpa: std.mem.Allocator, env: sys.Environ) !Maker {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        errdefer arena.deinit();
        const a = arena.allocator();
        const bases: theme.Bases = try .fromEnv(a, env.folder("HOME"), env.folder("XDG_DATA_HOME"), env.get("XDG_DATA_DIRS"));
        const cache = sys.appFolder(env, "XDG_CACHE_HOME", ".cache", "ryo") catch null;
        const more: zui.os.sync.Bell = try .open();
        errdefer more.close();
        return .{ .gpa = gpa, .more = more, .done = try .open(), .arena = arena, .own = .init(gpa, bases), .cache = cache };
    }
    fn deinit(m: *Maker) void {
        m.more.close();
        m.done.close();
        m.own.deinit();
        m.wanted.deinit(m.gpa);
        m.made.deinit(m.gpa);
        m.known.deinit(m.gpa);
        m.arena.deinit();
    }

    fn work(m: *Maker) void {
        while (true) {
            m.more.wait() catch return;
            while (true) {
                if (@atomicLoad(bool, &m.quit, .acquire)) return;
                const w = m.next() orelse break;
                const image = m.named(w.name, w.px);
                m.lock.lock();
                m.made.append(m.gpa, .{ .key = w.key, .image = image }) catch {};
                m.lock.unlock();
                m.done.ring();
            }
        }
    }
    /// What the newest picture asked for comes first, from the top down.
    fn next(m: *Maker) ?Wanted {
        m.lock.lock();
        defer m.lock.unlock();
        var best: ?usize = null;
        for (m.wanted.items, 0..) |w, i| if (best == null or w.turn != m.wanted.items[best.?].turn and w.turn -% m.wanted.items[best.?].turn < 1 << 31) {
            best = i;
        };
        return m.wanted.orderedRemove(best orelse return null);
    }

    fn named(m: *Maker, name: []const u8, px: u32) ?Image {
        if (name.len == 0) return null;
        var buf: [4200]u8 = undefined;
        const key = std.fmt.bufPrint(&buf, "{s}@{d}", .{ name, px }) catch return null;
        if (m.known.get(key)) |i| return i;
        const i = m.make(name, px);
        const kept = m.arena.allocator().dupe(u8, key) catch return i;
        m.known.put(m.gpa, kept, i) catch {};
        return i;
    }

    fn make(m: *Maker, name: []const u8, px: u32) ?Image {
        const found: theme.Found = if (name[0] == '/') .{
            .path = sys.Path.from(name) catch return null,
            .format = theme.formatOf(name),
        } else m.own.find(name, px) orelse return null;
        const pixels = m.arena.allocator().alloc(u32, px * px) catch return null;
        const bytes = std.mem.sliceAsBytes(pixels);
        m.count += 1;
        const image: Image = .{ .pixels = pixels, .width = px, .height = px, .id = m.count };

        // Kept under the file it came from, that file's version, and the size.
        const version = sys.versionAt(found.path.z());
        // Another number whenever the same file is drawn differently.
        const way = 4;
        var h: std.hash.Wyhash = .init(@as(u64, way) << 32 | px);
        h.update(found.path.slice());
        switch (version) {
            .file => |f| for ([_]u64{ f.ino, f.size, @bitCast(f.mtime_ns) }) |v| h.update(std.mem.asBytes(&v)),
            else => return null,
        }
        var hex: [20]u8 = undefined;
        const leaf = std.fmt.bufPrint(&hex, "{x}", .{h.final()}) catch unreachable;
        const kept: ?sys.Path = if (m.cache) |*c| (sys.Path.join(&.{ c.slice(), leaf }) catch null) else null;
        if (kept) |*k| if (zui.os.private_file.read(k.z(), bytes)) |got| {
            if (got.len == bytes.len) return image;
        } else |_| {};

        const data = theme.readAlloc(m.gpa, found.path.z(), 8 << 20) orelse return null;
        defer m.gpa.free(data);
        switch (found.format) {
            .svg => {
                tinted(data);
                if (!renderSvg(data, px, pixels)) return null;
            },
            .png => {
                var p = png.decode(m.gpa, data) catch return null;
                defer p.deinit(m.gpa);
                shrink(m.gpa, p.rgba, p.width, p.height, px, pixels) catch return null;
            },
            .other => return null,
        }
        if (std.mem.endsWith(u8, std.fs.path.stem(found.path.slice()), "-symbolic")) shaped(pixels);
        if (kept) |*k| {
            sys.makePath(m.cache.?.slice(), 0o700) catch {};
            zui.os.private_file.replaceQuick(k.slice(), bytes) catch {};
        }
        return image;
    }
};

test "a picture that shrinks keeps its colours, its edges and its shape" {
    const t = std.testing;
    // White on the left, clear on the right, and only half as high as it is wide.
    var from: [64 * 32 * 4]u8 = undefined;
    for (0..64 * 32) |i| from[i * 4 ..][0..4].* = if (i % 64 < 32) .{ 255, 200, 0, 255 } else .{ 9, 9, 9, 0 };
    var out: [16 * 16]u32 = undefined;
    try shrink(t.allocator, &from, 64, 32, 16, &out);
    for (0..16) |y| for (0..16) |x| {
        const p = out[y * 16 + x];
        if (y < 4 or y >= 12) try t.expectEqual(0, p) else if (x < 6) try t.expectEqual(0xffffc800, p) else if (x > 9) try t.expectEqual(0, p);
        for ([_]u5{ 0, 8, 16 }) |c| try t.expect(p >> c & 255 <= p >> 24);
    };
    // The edge takes no more than the pixels beside it.
    try t.expect(out[8 * 16 + 7] >> 24 > 200 and out[8 * 16 + 8] >> 24 < 55);
}

test "an icon in the desktop's colour gets one, and no other icon is touched" {
    var one = "<svg><style id=\"current-color-scheme\">.ColorScheme-Text{color:#232629}</style><path fill=\"#232629\"/></svg>".*;
    tinted(&one);
    try std.testing.expectEqualStrings("<svg><style id=\"current-color-scheme\">.ColorScheme-Text{color:#8a90a3}</style><path fill=\"#232629\"/></svg>", &one);
    var other = "<svg><path fill=\"#232629\"/></svg>".*;
    const was = other;
    tinted(&other);
    try std.testing.expectEqualStrings(&was, &other);
}

test "a shape becomes grey, as clear as it was" {
    var px = [_]u32{ 0, 0xff000000, 0x80102030, 0xffffffff };
    shaped(&px);
    try std.testing.expectEqualSlices(u32, &.{ 0, 0xff8a90a3, 0x80454852, 0xff8a90a3 }, &px);
}
