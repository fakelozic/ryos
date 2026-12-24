//! A screen: a size, a scale, a beat, and a picture nobody sees until it is written to a file, or
//! handed to a real screen (real.zig). The processor draws it, or the graphics card.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Rect = @import("region.zig").Rect;
const Pace = @import("pace.zig").Pace;
const Painter = @import("paint.zig").Painter;
const Card = @import("card.zig").Card;

/// Something the monitor can show.
pub const Mode = struct { width: u32, height: u32, mhz: u32, best: bool = false };

/// All that may change while it is in use.
pub const Shape = struct { width: u32, height: u32, scale: u32, mhz: u32 };

pub const Options = struct {
    /// In pixels.
    width: u32 = 2560,
    height: u32 = 1440,
    /// In 120ths: 120 is 1x, 150 is 1.25x.
    scale: u32 = 120,
    /// Pictures a second, times 1000.
    mhz: u32 = 144_000,
    background: u32 = 0xff0b0e14,
    /// What apps are told. Both must outlive the screen.
    name: []const u8 = "MEM-1",
    about: []const u8 = "A screen in memory",
    /// What else it can show; for whoever lets a person choose. It outlives the screen.
    modes: []const Mode = &.{},
    /// What draws, with its canvases, or null for the processor. It outlives the screen.
    card: ?*Card = null,
};

pub const Screen = struct {
    name: []const u8,
    about: []const u8,
    modes: []const Mode,
    width: u32,
    height: u32,
    scale: u32,
    /// Pictures a second, times 1000, and the nanoseconds from one to the next.
    mhz: u32,
    period: u64,
    pace: Pace = .{},
    painter: Painter,
    card: ?*Card,

    pub fn init(gpa: Allocator, o: Options) Allocator.Error!Screen {
        return .{
            .name = o.name,
            .about = o.about,
            .modes = o.modes,
            .width = o.width,
            .height = o.height,
            .scale = o.scale,
            .mhz = o.mhz,
            .period = periodOf(o.mhz),
            .painter = try .init(gpa, o.width, o.height, o.scale, o.background, o.card == null),
            .card = o.card,
        };
    }

    pub fn deinit(s: *Screen) void {
        s.painter.deinit();
    }

    fn periodOf(mhz: u32) u64 {
        return 1_000_000_000_000 / @as(u64, mhz);
    }

    pub fn shape(s: *const Screen) Shape {
        return .{ .width = s.width, .height = s.height, .scale = s.scale, .mhz = s.mhz };
    }

    /// Another size, and an empty picture. The card's canvases have it already. After an error all is as before.
    pub fn become(s: *Screen, to: Shape) Allocator.Error!void {
        const old = &s.painter;
        const painter: Painter = try .init(old.gpa, to.width, to.height, to.scale, old.background, s.card == null);
        old.deinit();
        s.painter = painter;
        // Whatever was on its way is gone.
        s.pace = .{ .wanted = true };
        s.width = to.width;
        s.height = to.height;
        s.scale = to.scale;
        s.mhz = to.mhz;
        s.period = periodOf(to.mhz);
    }

    /// Its size in units: what windows are measured in.
    pub fn logical(s: *const Screen) Rect {
        return .of(0, 0, @intCast(s.width * 120 / s.scale), @intCast(s.height * 120 / s.scale));
    }

    /// The scale for apps that only know whole ones: the next larger.
    pub fn wholeScale(s: *const Screen) i32 {
        return @intCast((s.scale + 119) / 120);
    }
};

/// Pixels as a PNG file. The caller frees it.
pub fn png(gpa: Allocator, width: u32, height: u32, pixels: []const u32) ![]u8 {
    const rgba = try gpa.alloc(u8, pixels.len * 4);
    defer gpa.free(rgba);
    for (pixels, 0..) |pixel, i| {
        rgba[i * 4 ..][0..4].* = .{ @truncate(pixel >> 16), @truncate(pixel >> 8), @truncate(pixel), 255 };
    }
    return @import("zui").draw.png.encode(gpa, width, height, rgba);
}
