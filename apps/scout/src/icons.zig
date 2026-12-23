//! From Watchtower. The apps' own icons, and those of folders and files: from the desktop's icon theme, or the file a .desktop file names. Each is
//! drawn once at the exact size and kept in ~/.cache/scout, so later starts only read it.

const std = @import("std");
const zui = @import("zui");
const theme = @import("icon_theme.zig");
const sys = zui.os.sys;
const load = zui.os.load;
const Types = @import("types.zig").Types;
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

fn renderSvg(data: []const u8, px: u32, out: []u32) bool {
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

/// Shrinks straight-alpha RGBA to fit `px` × `px`, each pixel the average of what it covers.
fn shrink(rgba: []const u8, w: u32, h: u32, px: u32, out: []u32) void {
    @memset(out, 0);
    if (w == 0 or h == 0) return;
    const step = @as(f32, @floatFromInt(@max(w, h))) / @as(f32, @floatFromInt(px));
    const wide = @as(f32, @floatFromInt(w)) / step;
    const tall = @as(f32, @floatFromInt(h)) / step;
    const left = @floor((@as(f32, @floatFromInt(px)) - wide) / 2);
    const top = @floor((@as(f32, @floatFromInt(px)) - tall) / 2);
    for (0..px) |y| for (0..px) |x| {
        const sx = (@as(f32, @floatFromInt(x)) - left) * step;
        const sy = (@as(f32, @floatFromInt(y)) - top) * step;
        const x0 = std.math.clamp(sx, 0, @as(f32, @floatFromInt(w)));
        const x1 = std.math.clamp(sx + step, 0, @as(f32, @floatFromInt(w)));
        const y0 = std.math.clamp(sy, 0, @as(f32, @floatFromInt(h)));
        const y1 = std.math.clamp(sy + step, 0, @as(f32, @floatFromInt(h)));
        if (x1 <= x0 or y1 <= y0) continue;
        var sum: [4]f32 = @splat(0);
        var j: usize = @intFromFloat(@floor(y0));
        while (j < h and @as(f32, @floatFromInt(j)) < y1) : (j += 1) {
            const jf: f32 = @floatFromInt(j);
            const down = @min(y1, jf + 1) - @max(y0, jf);
            var i: usize = @intFromFloat(@floor(x0));
            while (i < w and @as(f32, @floatFromInt(i)) < x1) : (i += 1) {
                const f: f32 = @floatFromInt(i);
                const k = down * (@min(x1, f + 1) - @max(x0, f));
                const p = rgba[(j * w + i) * 4 ..][0..4];
                const a = @as(f32, @floatFromInt(p[3])) / 255 * k;
                for (0..3) |c| sum[c] += @as(f32, @floatFromInt(p[c])) * a;
                sum[3] += 255 * a;
            }
        }
        const all = step * step;
        var v: [4]u32 = undefined;
        for (&v, sum) |*o, s| o.* = @intFromFloat(@min(255, s / all + 0.5));
        out[y * px + x] = v[3] << 24 | @min(v[0], v[3]) << 16 | @min(v[1], v[3]) << 8 | @min(v[2], v[3]);
    };
}

/// What a row is, for its icon.
pub const Kind = enum {
    /// By the icon's name or a file's path.
    app,
    folder,
    /// By its own name.
    file,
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

    pub fn get(s: *Icons, kind: Kind, name_in: []const u8, px: u32) Answer {
        const name = if (kind == .folder) "" else name_in;
        if (s.failed or px == 0 or px > 512 or name.len > 4096 or (kind != .folder and name.len == 0)) return .none;
        var buf: [4200]u8 = undefined;
        const key = std.fmt.bufPrint(&buf, "{d}{s}@{d}", .{ @backingInt(kind), name, px }) catch return .none;
        if (s.have.get(key)) |slot| return if (!slot.done) .coming else if (slot.image) |i| .{ .image = i } else .none;
        const kept = s.keys.allocator().dupe(u8, key) catch return .none;
        s.have.put(s.gpa, kept, .{}) catch return .none;
        // The thread has the key too, and nobody changes it.
        s.maker.lock.lock();
        const good = s.maker.wanted.append(s.gpa, .{ .key = kept, .kind = kind, .name = kept[1..][0..name.len], .px = px, .turn = s.turn });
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
    bases: theme.Bases,
    name: []const u8,
    lookup: ?theme.Lookup = null,
    types: ?Types = null,
    cache: ?sys.Path,
    /// By the icon's own name: many files have the same.
    known: std.StringHashMapUnmanaged(?Image) = .empty,
    count: u64 = 0,

    const Wanted = struct { key: []const u8, kind: Kind, name: []const u8, px: u32, turn: u32 };
    const Made = struct { key: []const u8, image: ?Image };

    fn init(gpa: std.mem.Allocator, env: sys.Environ) !Maker {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        errdefer arena.deinit();
        const a = arena.allocator();
        const bases: theme.Bases = try .fromEnv(a, env.folder("HOME"), env.folder("XDG_DATA_HOME"), env.get("XDG_DATA_DIRS"));
        const name = themeName(a, env) orelse theme.defaultTheme(bases);
        const cache = sys.appFolder(env, "XDG_CACHE_HOME", ".cache", "scout") catch null;
        const more: zui.os.sync.Bell = try .open();
        errdefer more.close();
        return .{ .gpa = gpa, .more = more, .done = try .open(), .arena = arena, .bases = bases, .name = name, .cache = cache };
    }
    fn deinit(m: *Maker) void {
        m.more.close();
        m.done.close();
        if (m.lookup) |*l| l.deinit();
        if (m.types) |*t| t.deinit();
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
                const image = m.find(&w);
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

    fn find(m: *Maker, w: *const Wanted) ?Image {
        switch (w.kind) {
            .app => return m.named(w.name, w.px),
            .folder => return m.named("folder", w.px) orelse m.named("inode-directory", w.px),
            .file => {
                if (m.types == null) m.types = .load(m.gpa, &.{"/usr/share"});
                var b: [256]u8 = undefined;
                for (m.types.?.iconNames(m.types.?.of(w.name) orelse "text/plain", &b)) |n| if (m.named(n, w.px)) |i| return i;
                return null;
            },
        }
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
            .format = if (std.mem.endsWith(u8, name, ".svg")) .svg else if (std.mem.endsWith(u8, name, ".png")) .png else return null,
        } else blk: {
            if (m.lookup == null) m.lookup = .init(m.gpa, m.bases, m.name);
            break :blk m.lookup.?.find(name, px) orelse return null;
        };
        const pixels = m.arena.allocator().alloc(u32, px * px) catch return null;
        const bytes = std.mem.sliceAsBytes(pixels);
        m.count += 1;
        const image: Image = .{ .pixels = pixels, .width = px, .height = px, .id = m.count };

        // Kept under the file it came from, that file's version, and the size.
        const version = sys.versionAt(found.path.z());
        var h: std.hash.Wyhash = .init(px);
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
            .svg => if (!renderSvg(data, px, pixels)) return null,
            .png => {
                var p = zui.draw.png.decode(m.gpa, data) catch return null;
                defer p.deinit(m.gpa);
                shrink(p.rgba, p.width, p.height, px, pixels);
            },
            .other => return null,
        }
        if (kept) |*k| {
            sys.makePath(m.cache.?.slice(), 0o700) catch {};
            zui.os.private_file.replaceQuick(k.slice(), bytes) catch {};
        }
        return image;
    }
};

/// KDE's icon theme.
fn themeName(a: std.mem.Allocator, env: sys.Environ) ?[]const u8 {
    const p = blk: {
        if (env.folder("XDG_CONFIG_HOME")) |c| break :blk sys.Path.join(&.{ c, "kdeglobals" }) catch return null;
        break :blk sys.Path.join(&.{ env.folder("HOME") orelse return null, ".config/kdeglobals" }) catch return null;
    };
    const t = theme.readAlloc(a, p.z(), 256 << 10) orelse return null;
    var lines = std.mem.splitScalar(u8, t, '\n');
    var ours = false;
    while (lines.next()) |raw| {
        const l = std.mem.trim(u8, raw, " \t\r");
        if (l.len > 0 and l[0] == '[') ours = std.mem.eql(u8, l, "[Icons]");
        if (ours) if (std.mem.cutPrefix(u8, l, "Theme=")) |n| return if (n.len > 0 and theme.validName(n)) n else null;
    }
    return null;
}

test "a picture shrinks to its average, its sides kept clear when it isn't square" {
    var from: [4 * 2 * 4]u8 = @splat(255);
    for (0..8) |i| from[i * 4] = if (i % 2 == 0) 0 else 200;
    var out: [4]u32 = undefined;
    shrink(&from, 4, 2, 2, &out);
    try std.testing.expectEqual(@as(u32, 0xff64ffff), out[0]);
    try std.testing.expectEqual(out[0], out[1]);
    try std.testing.expectEqual(@as(u32, 0), out[2] >> 24);
}
