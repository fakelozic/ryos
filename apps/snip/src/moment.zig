//! The screen as it was at one moment: all of it, the mouse pointer, and its windows each alone. The window program keeps
//! it when the key is pressed, and hands it over as shared memory (`still.zig`), so nothing of it is copied.

const std = @import("std");
const zui = @import("zui");
const choose = @import("choose.zig");
const ink = @import("ink.zig");
const look = @import("look.zig");
const sys = zui.os.sys;
const linux = std.os.linux;
const Area = choose.Area;
const Image = zui.draw.canvas.Image;

/// No screen and no window is larger, in pixels to a side.
const longest = 32768;

/// Blue, green, red and alpha, multiplied, in memory that somebody else filled.
pub const Picture = struct {
    bytes: []align(std.heap.page_size_min) u8,
    width: u32,
    height: u32,

    /// Takes the file, whatever comes of it.
    pub fn of(fd: sys.fd_t, width: u32, height: u32) !Picture {
        defer sys.close(fd);
        if (width == 0 or height == 0 or width > longest or height > longest) return error.Refused;
        const len = @as(usize, width) * height * 4;
        // Shorter than it was said to be, reading it would end us.
        if ((try sys.fstat(fd)).size < len) return error.Refused;
        const at = try sys.check(linux.mmap(null, len, .{ .READ = true }, .{ .TYPE = .SHARED }, fd, 0));
        return .{ .bytes = @as([*]align(std.heap.page_size_min) u8, @ptrFromInt(at))[0..len], .width = width, .height = height };
    }
    pub fn deinit(p: Picture) void {
        sys.unmap(p.bytes);
    }
    pub fn pixels(p: Picture) []const u32 {
        return std.mem.bytesAsSlice(u32, p.bytes);
    }
};

pub const Moment = struct {
    gpa: std.mem.Allocator,
    screen: ?Picture = null,
    width: u32 = 0,
    height: u32 = 0,
    /// 120 pixels are so many units.
    per120: u32 = 120,
    /// What panel and dock leave free.
    room: Area = .{},
    pointer: ?struct {
        place: Area,
        picture: Picture,

        pub fn image(p: *const @This()) Image {
            return .{ .pixels = p.picture.pixels(), .width = p.picture.width, .height = p.picture.height, .id = 3 };
        }
    } = null,
    /// From the back to the front.
    windows: std.ArrayList(choose.Window) = .empty,
    /// Each alone, in the same order, once it was asked for.
    faces: std.ArrayList(Face) = .empty,

    pub const Face = union(enum) { unknown, asked, none, here: Picture };

    pub fn deinit(m: *Moment) void {
        if (m.screen) |p| p.deinit();
        if (m.pointer) |p| p.picture.deinit();
        for (m.faces.items) |f| if (f == .here) f.here.deinit();
        m.windows.deinit(m.gpa);
        m.faces.deinit(m.gpa);
    }

    pub fn add(m: *Moment, w: choose.Window) !void {
        try m.faces.ensureUnusedCapacity(m.gpa, 1);
        try m.windows.append(m.gpa, w);
        m.faces.appendAssumeCapacity(.unknown);
    }
    pub fn indexOf(m: *const Moment, number: u32) ?usize {
        for (m.windows.items, 0..) |w, i| if (w.number == number) return i;
        return null;
    }

    pub fn image(m: *const Moment) Image {
        return .{ .pixels = m.screen.?.pixels(), .width = m.width, .height = m.height, .id = 2 };
    }
    pub fn ground(m: *const Moment) ink.Ground {
        return .{ .pixels = m.screen.?.pixels(), .width = m.width, .height = m.height };
    }
    pub fn scale(m: *const Moment) f32 {
        return @as(f32, @floatFromInt(m.per120)) / 120;
    }
    /// How round a window's corners are, in units.
    pub fn round(_: *const Moment) f32 {
        return look.window_round;
    }
    pub fn pictureOf(m: *const Moment, i: usize) ?Image {
        const f = m.faces.items[i];
        if (f != .here) return null;
        return .{ .pixels = f.here.pixels(), .width = f.here.width, .height = f.here.height, .id = 16 + i };
    }
};
