//! The apps' own icons: from the desktop's icon theme, or the file a .desktop file names. Each is
//! drawn once at the exact size and kept in ~/.cache/watchtower, so later starts only read it.

const std = @import("std");
const zui = @import("zui");
const theme = @import("icon_theme.zig");
const sys = zui.os.sys;
const load = zui.os.load;
const linux = std.os.linux;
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

/// Fits straight-alpha RGBA in the middle of `px` × `px`, as sharp as it can be that small.
fn fit(gpa: std.mem.Allocator, rgba: []const u8, w: u32, h: u32, px: u32, out: []u32) error{OutOfMemory}!void {
    @memset(out, 0);
    if (w == 0 or h == 0) return;
    const from = try gpa.alloc(u32, @as(usize, w) * h);
    defer gpa.free(from);
    for (from, 0..) |*o, i| {
        const p = rgba[i * 4 ..][0..4];
        const a: u32 = p[3];
        o.* = a << 24 | (p[0] * a + 127) / 255 << 16 | (p[1] * a + 127) / 255 << 8 | (p[2] * a + 127) / 255;
    }
    const long: u64 = @max(w, h);
    const wide: u32 = @intCast(@max(1, (@as(u64, w) * px + long / 2) / long));
    const tall: u32 = @intCast(@max(1, (@as(u64, h) * px + long / 2) / long));
    const small = try gpa.alloc(u32, @as(usize, wide) * tall);
    defer gpa.free(small);
    try zui.draw.resize.resize(gpa, small, wide, tall, .{ .pixels = from, .width = w, .height = h }, zui.draw.resize.crisp);
    const left = (px - wide) / 2;
    const top = (px - tall) / 2;
    for (0..tall) |y| @memcpy(out[(y + top) * px + left ..][0..wide], small[y * wide ..][0..wide]);
}

pub const Icons = struct {
    gpa: std.mem.Allocator,
    arena: std.heap.ArenaAllocator,
    bases: theme.Bases,
    name: []const u8,
    lookup: ?theme.Lookup = null,
    cache: ?sys.Path,
    have: std.StringHashMapUnmanaged(?Image) = .empty,
    count: u64 = 0,
    /// One is drawn a frame, so the window never waits for all of them.
    drew: bool = false,
    /// Some are still to come: another frame, please.
    more: bool = false,

    pub fn init(gpa: std.mem.Allocator, env: sys.Environ) !Icons {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        errdefer arena.deinit();
        const a = arena.allocator();
        const bases: theme.Bases = try .fromEnv(a, env.folder("HOME"), env.folder("XDG_DATA_HOME"), env.get("XDG_DATA_DIRS"));
        const name = themeName(a, env) orelse theme.named(a, try theme.configFolders(a, env), bases) orelse theme.defaultTheme(bases);
        const cache = sys.appFolder(env, "XDG_CACHE_HOME", ".cache", "watchtower") catch null;
        return .{ .gpa = gpa, .arena = arena, .bases = bases, .name = name, .cache = cache };
    }

    pub fn deinit(s: *Icons) void {
        if (s.lookup) |*l| l.deinit();
        s.have.deinit(s.gpa);
        s.arena.deinit();
    }

    pub fn frame(s: *Icons) void {
        s.drew = false;
        s.more = false;
    }

    /// `name` (an icon's name or a file's path) `px` pixels wide; null while it isn't there, or
    /// never is.
    pub fn get(s: *Icons, name: []const u8, px: u32) ?Image {
        if (name.len == 0 or px == 0 or px > 512) return null;
        var buf: [600]u8 = undefined;
        const key = std.fmt.bufPrint(&buf, "{s}@{d}", .{ name, px }) catch return null;
        if (s.have.get(key)) |i| return i;
        if (s.drew) {
            s.more = true;
            return null;
        }
        s.drew = true;
        const i = s.make(name, px);
        const kept = s.arena.allocator().dupe(u8, key) catch return i;
        s.have.put(s.gpa, kept, i) catch {};
        return i;
    }

    /// Watchtower's own, from the program itself.
    pub fn own(s: *Icons, px: u32) ?Image {
        if (px > 512) return null;
        var buf: [16]u8 = undefined;
        const key = std.fmt.bufPrint(&buf, "\x00own@{d}", .{px}) catch return null;
        if (s.have.get(key)) |i| return i;
        const a = s.arena.allocator();
        const pixels = a.alloc(u32, px * px) catch return null;
        const good = renderSvg(@embedFile("watchtower.svg"), px, pixels);
        s.count += 1;
        const i: ?Image = if (good) .{ .pixels = pixels, .width = px, .height = px, .id = s.count } else null;
        s.have.put(s.gpa, a.dupe(u8, key) catch return i, i) catch {};
        return i;
    }

    fn make(s: *Icons, name: []const u8, px: u32) ?Image {
        const found: theme.Found = if (name[0] == '/') .{
            .path = sys.Path.from(name) catch return null,
            .format = if (std.mem.endsWith(u8, name, ".svg")) .svg else if (std.mem.endsWith(u8, name, ".png")) .png else return null,
        } else blk: {
            if (s.lookup == null) s.lookup = .init(s.gpa, s.bases, s.name);
            break :blk s.lookup.?.find(name, px) orelse return null;
        };
        const pixels = s.arena.allocator().alloc(u32, px * px) catch return null;
        const bytes = std.mem.sliceAsBytes(pixels);
        s.count += 1;
        const image: Image = .{ .pixels = pixels, .width = px, .height = px, .id = s.count };

        // Kept under the file it came from, that file's version, and the size.
        const version = sys.versionAt(found.path.z());
        var h: std.hash.Wyhash = .init(px);
        h.update(found.path.slice());
        // Not those kept from when they were made less sharp.
        if (found.format == .png) h.update("sharp");
        switch (version) {
            .file => |f| for ([_]u64{ f.ino, f.size, @bitCast(f.mtime_ns) }) |v| h.update(std.mem.asBytes(&v)),
            else => return null,
        }
        var hex: [20]u8 = undefined;
        const leaf = std.fmt.bufPrint(&hex, "{x}", .{h.final()}) catch unreachable;
        const kept: ?sys.Path = if (s.cache) |*c| (sys.Path.join(&.{ c.slice(), leaf }) catch null) else null;
        if (kept) |*k| if (zui.os.private_file.read(k.z(), bytes)) |got| {
            if (got.len == bytes.len) return image;
        } else |_| {};

        const data = theme.readAlloc(s.gpa, found.path.z(), 8 << 20) orelse return null;
        defer s.gpa.free(data);
        switch (found.format) {
            .svg => if (!renderSvg(data, px, pixels)) return null,
            .png => {
                var p = zui.draw.png.decode(s.gpa, data) catch return null;
                defer p.deinit(s.gpa);
                fit(s.gpa, p.rgba, p.width, p.height, px, pixels) catch return null;
            },
            .other => return null,
        }
        if (kept) |*k| {
            sys.makePath(s.cache.?.slice(), 0o700) catch {};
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

test "a picture shrinks as light as it was, its sides kept clear when it isn't square" {
    var from: [4 * 2 * 4]u8 = @splat(255);
    for (0..8) |i| from[i * 4] = if (i % 2 == 0) 0 else 200;
    var out: [4]u32 = undefined;
    try fit(std.testing.allocator, &from, 4, 2, 2, &out);
    // Red is 100 between them, and the rest as it was.
    for (out[0..2]) |p| try std.testing.expectEqual(@as(u32, 0xff00ffff), p & 0xff00ffff);
    try std.testing.expectApproxEqAbs(200, @as(f32, @floatFromInt((out[0] >> 16 & 0xff) + (out[1] >> 16 & 0xff))), 2);
    try std.testing.expectEqual(@as(u32, 0), out[2] >> 24);
}
