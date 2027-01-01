//! A picture that was saved, to draw on: read from its file by a thread of its own.

const std = @import("std");
const zui = @import("zui");
const Ground = @import("ink.zig").Ground;
const sys = zui.os.sys;
const Allocator = std.mem.Allocator;

pub const Page = struct {
    gpa: Allocator,
    path: sys.Path,
    ground: Ground = .{ .pixels = &.{}, .width = 0, .height = 0 },
    pixels: []u32 = &.{},
    thread: ?std.Thread = null,
    done: zui.os.sync.Bell,
    state: std.atomic.Value(enum(u8) { reads, ready, failed }) = .init(.reads),

    /// No side is longer: a screen isn't.
    const longest = 16384;
    const largest = 512 << 20;

    pub fn start(gpa: Allocator, path: sys.Path, done: zui.os.sync.Bell) !*Page {
        const p = try gpa.create(Page);
        errdefer gpa.destroy(p);
        p.* = .{ .gpa = gpa, .path = path, .done = done };
        p.thread = try std.Thread.spawn(.{ .stack_size = 2 << 20 }, run, .{p});
        return p;
    }
    pub fn destroy(p: *Page) void {
        if (p.thread) |t| t.join();
        std.heap.page_allocator.free(p.pixels);
        p.gpa.destroy(p);
    }
    fn run(p: *Page) void {
        const ok = if (p.read()) |_| true else |_| false;
        p.state.store(if (ok) .ready else .failed, .release);
        p.done.ring();
    }
    fn read(p: *Page) !void {
        // What is needed for a moment goes back to the system at once.
        const pages = std.heap.page_allocator;
        const data = try zui.os.private_file.readAlloc(pages, p.path.z(), largest, null);
        defer pages.free(data);
        var pic = try zui.draw.png.decodeUpTo(pages, data, longest);
        defer pic.deinit(pages);
        if (pic.width == 0 or pic.height == 0) return error.Corrupt;
        p.pixels = try pages.alloc(u32, @as(usize, pic.width) * pic.height);
        for (p.pixels, std.mem.bytesAsSlice([4]u8, pic.rgba)) |*o, c| o.* = if (c[3] == 255) 0xff000000 | @as(u32, c[0]) << 16 | @as(u32, c[1]) << 8 | c[2] else zui.draw.Color.rgba(c[0], c[1], c[2], @as(f32, @floatFromInt(c[3])) / 255).pixel();
        p.ground = .{ .pixels = p.pixels, .width = pic.width, .height = pic.height };
    }
};
