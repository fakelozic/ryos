//! Icons in their own colours, from the desktop's icon theme. They are SVG files, drawn once at the
//! exact size by the system's librsvg and then kept in ~/.cache/buzz, so most starts never load it.

const std = @import("std");
const zui = @import("zui");
const theme = @import("icon_theme.zig");
const trash = @import("trash.zig");
const fs = @import("fs.zig");

const linux = std.os.linux;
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

fn render(data: []const u8, px: u32, out: []u32) bool {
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

pub const Icons = struct {
    gpa: std.mem.Allocator,
    arena: std.heap.ArenaAllocator,
    lookup: theme.Lookup,
    /// ~/.cache/buzz, or null to keep nothing.
    cache: ?[:0]const u8,
    /// By "name@size".
    have: std.StringHashMapUnmanaged(?Image) = .empty,

    pub fn init(gpa: std.mem.Allocator, bases: theme.Bases, name: []const u8, cache: ?[:0]const u8) Icons {
        return .{ .gpa = gpa, .arena = .init(gpa), .lookup = .init(gpa, bases, name), .cache = cache };
    }
    pub fn deinit(s: *Icons) void {
        s.lookup.deinit();
        s.have.deinit(s.gpa);
        s.arena.deinit();
    }

    /// The first of `names` the theme has, `px` pixels wide.
    pub fn get(s: *Icons, names: []const []const u8, px: u32) ?Image {
        for (names) |n| if (n.len > 0) if (s.one(n, px)) |i| return i;
        return null;
    }

    fn one(s: *Icons, name: []const u8, px: u32) ?Image {
        var buf: [300]u8 = undefined;
        const key = std.fmt.bufPrint(&buf, "{s}@{d}", .{ name, px }) catch return null;
        if (s.have.get(key)) |i| return i;
        const i = s.make(name, px);
        const kept = s.arena.allocator().dupe(u8, key) catch return i;
        s.have.put(s.gpa, kept, i) catch {};
        return i;
    }

    fn make(s: *Icons, name: []const u8, px: u32) ?Image {
        const found = s.lookup.find(name, px) orelse return null;
        if (found.format != .svg) return null;
        const pixels = s.arena.allocator().alloc(u32, px * px) catch return null;
        const image: Image = .{ .pixels = pixels, .width = px, .height = px };
        const bytes = std.mem.sliceAsBytes(pixels);
        // Kept under the file it came from, its age and the size.
        var buf: [4096]u8 = undefined;
        const i = fs.infoAt(linux.AT.FDCWD, found.path.z(), 0) catch return null;
        var h: std.hash.Wyhash = .init(px);
        h.update(found.path.slice());
        h.update(std.mem.asBytes(&i.mtime.sec));
        const kept: ?[:0]const u8 = if (s.cache) |c| std.fmt.bufPrintSentinel(&buf, "{s}/{x}", .{ c, h.final() }, 0) catch null else null;
        if (kept) |k| if (fs.ok(linux.open(k, .{ .CLOEXEC = true }, 0)) catch null) |rc| {
            const fd: linux.fd_t = @intCast(rc);
            defer fs.close(fd);
            if (fs.ok(linux.read(fd, bytes.ptr, bytes.len)) catch 0 == bytes.len) return image;
        };
        const svg = trash.readWhole(s.gpa, found.path.z()) orelse return null;
        defer s.gpa.free(svg);
        if (!render(svg, px, pixels)) return null;
        if (kept) |k| keep(s.cache.?, k, bytes);
        return image;
    }

    fn keep(dir: [:0]const u8, path: [:0]const u8, bytes: []const u8) void {
        var buf: [4200]u8 = undefined;
        const temp = std.fmt.bufPrintSentinel(&buf, "{s}.{d}", .{ path, linux.getpid() }, 0) catch return;
        zui.os.sys.makePath(dir, 0o700) catch return;
        const fd: linux.fd_t = @intCast(fs.ok(linux.open(temp, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true, .CLOEXEC = true }, 0o600)) catch return);
        defer fs.close(fd);
        if (zui.os.sys.writeAll(fd, bytes)) zui.os.sys.rename(temp, path) catch {} else |_| zui.os.sys.unlink(temp) catch {};
    }
};
