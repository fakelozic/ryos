//! The answer in round dots, like the desktop's clock: 5 by 7, always a whole number of screen
//! pixels apart, so it is as sharp small as it is big.

const std = @import("std");
const draw = @import("zui").draw;

const rows = 7;
const Glyph = struct { cols: u8 = 5, rows: [rows + 1]u8 };

fn glyph(c: u8) ?Glyph {
    return switch (c) {
        '0' => .{ .rows = .{ 0b01110, 0b10001, 0b10011, 0b10101, 0b11001, 0b10001, 0b01110, 0 } },
        '1' => .{ .rows = .{ 0b00100, 0b01100, 0b00100, 0b00100, 0b00100, 0b00100, 0b01110, 0 } },
        '2' => .{ .rows = .{ 0b01110, 0b10001, 0b00001, 0b00110, 0b01000, 0b10000, 0b11111, 0 } },
        '3' => .{ .rows = .{ 0b01110, 0b10001, 0b00001, 0b00110, 0b00001, 0b10001, 0b01110, 0 } },
        '4' => .{ .rows = .{ 0b00010, 0b00110, 0b01010, 0b10010, 0b11111, 0b00010, 0b00010, 0 } },
        '5' => .{ .rows = .{ 0b11111, 0b10000, 0b11110, 0b00001, 0b00001, 0b10001, 0b01110, 0 } },
        '6' => .{ .rows = .{ 0b00110, 0b01000, 0b10000, 0b11110, 0b10001, 0b10001, 0b01110, 0 } },
        '7' => .{ .rows = .{ 0b11111, 0b00001, 0b00010, 0b00100, 0b01000, 0b01000, 0b01000, 0 } },
        '8' => .{ .rows = .{ 0b01110, 0b10001, 0b10001, 0b01110, 0b10001, 0b10001, 0b01110, 0 } },
        '9' => .{ .rows = .{ 0b01110, 0b10001, 0b10001, 0b01111, 0b00001, 0b00010, 0b01100, 0 } },
        '-' => .{ .cols = 4, .rows = .{ 0, 0, 0, 0b1111, 0, 0, 0, 0 } },
        'e' => .{ .cols = 4, .rows = .{ 0, 0, 0b0110, 0b1001, 0b1111, 0b1000, 0b0111, 0 } },
        '.' => .{ .cols = 1, .rows = .{ 0, 0, 0, 0, 0, 0, 1, 0 } },
        ',' => .{ .cols = 1, .rows = .{ 0, 0, 0, 0, 0, 0, 1, 1 } },
        else => null,
    };
}

fn columns(s: []const u8) i32 {
    var n: i32 = 0;
    for (s) |c| n += (glyph(c) orelse continue).cols + 1;
    return @max(n - 1, 0);
}

/// The biggest step between dots that fits `s` into `room` device pixels, `most` at most.
pub fn step(s: []const u8, room: i32, most: i32) i32 {
    var p = most;
    while (p > 2 and columns(s) * p > room) p -= 1;
    return p;
}

/// Which dots come first, so a new answer gathers like dust in the light.
const order = [4][4]u8{ .{ 0, 8, 2, 10 }, .{ 12, 4, 14, 6 }, .{ 3, 11, 1, 9 }, .{ 15, 7, 13, 5 } };

/// `s` ending at device pixel `right`, its digits standing on `base`. `come` (0 to 1) is how far
/// the new answer has gathered, from its left end on.
pub fn write(canvas: *draw.Canvas, s: []const u8, right: i32, base: i32, p: i32, color: draw.Color, come: f32) void {
    const k = canvas.scale.factor();
    const wide = columns(s);
    const r = (@as(f32, @floatFromInt(p)) * 0.46) / k;
    var col: i32 = 0;
    for (s) |c| {
        const g = glyph(c) orelse continue;
        for (g.rows, 0..) |bits, y| for (0..g.cols) |x| {
            if (bits >> @intCast(g.cols - 1 - x) & 1 == 0) continue;
            const at = col + @as(i32, @intCast(x));
            const x0 = right - (wide - at) * p;
            const y0 = base - (rows - @as(i32, @intCast(y))) * p;
            if (come < 1) {
                const along = @as(f32, @floatFromInt(at)) / @as(f32, @floatFromInt(@max(wide, 1)));
                const late = @as(f32, @floatFromInt(order[y & 3][@as(usize, @intCast(at)) & 3])) / 16;
                if (come < along * 0.55 + late * 0.45) continue;
            }
            if (p <= 3) {
                // Too small to be round: whole pixels.
                canvas.fillRect(.{ .x0 = x0, .y0 = y0, .x1 = x0 + p - 1, .y1 = y0 + p - 1 }, color);
                continue;
            }
            const half = @as(f32, @floatFromInt(p)) / 2;
            canvas.circle((@as(f32, @floatFromInt(x0)) + half) / k, (@as(f32, @floatFromInt(y0)) + half) / k, r, color);
        };
        col += g.cols + 1;
    }
}

test "every character an answer has can be drawn, and any answer fits" {
    const eval = @import("eval.zig");
    var buf: [eval.longest]u8 = undefined;
    for ([_]f128{ 0, -1234567.89, 1e300, -1.23456789012345e-300, 999999999999999999999, 0.00000012345 }) |v| {
        const s = eval.write(&buf, v, true);
        for (s) |c| try std.testing.expect(glyph(c) != null);
        const p = step(s, 240, 5);
        try std.testing.expect(p >= 2);
        if (s.len <= 20) try std.testing.expect(columns(s) * p <= 244);
    }
    try std.testing.expectEqual(5, step("391", 240, 5));
}
