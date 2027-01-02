//! How much fits on a disk, in words, and how full one is.

const std = @import("std");
const zui = @import("zui");
const sys = zui.os.sys;
const linux = std.os.linux;

/// A part of some disks is kept for root: it is neither free for the person nor in use.
pub const Space = struct { free: u64, total: u64, used: u64 };

/// What is free for the person on the disk that `path` is on, and what there is in all. A place far away may take its time.
pub fn space(path: [:0]const u8) ?Space {
    // struct statfs on 64-bit Linux.
    const Info = extern struct { type: i64, block: i64, blocks: u64, free: u64, available: u64, files: u64, files_free: u64, id: [2]i32, name: i64, fragment: i64, flags: i64, spare: [4]i64 };
    comptime std.debug.assert(@sizeOf(Info) == 120);
    var i: Info = undefined;
    _ = sys.check(linux.syscall2(.statfs, @intFromPtr(path.ptr), @intFromPtr(&i))) catch return null;
    const unit: u64 = @intCast(if (i.fragment > 0) i.fragment else i.block);
    if (i.blocks == 0) return null;
    return .{ .free = i.available *| unit, .total = i.blocks *| unit, .used = (i.blocks -| i.free) *| unit };
}

/// "612 GB", "1.9 TB": as it stands on the box, in thousands. A tenth only where it says something. 16 letters are enough.
pub fn disk(buf: []u8, bytes: u64) []const u8 {
    var v: f64 = @floatFromInt(bytes);
    const units = [_][]const u8{ "bytes", "kB", "MB", "GB", "TB", "PB" };
    for (units, 0..) |unit, i| {
        if (v < 999.5 or i == units.len - 1) return (if (v < 9.95 and i > 1 and @abs(v - @round(v)) > 0.05) std.fmt.bufPrint(buf, "{d:.1} {s}", .{ v, unit }) else std.fmt.bufPrint(buf, "{d:.0} {s}", .{ v, unit })) catch "";
        v /= 1000;
    }
    unreachable;
}

test "sizes are round, and tenths stand only where they say something" {
    const t = std.testing;
    var b: [16]u8 = undefined;
    for ([_]struct { u64, []const u8 }{ .{ 0, "0 bytes" }, .{ 999, "999 bytes" }, .{ 629_145_600, "629 MB" }, .{ 999_999_999, "1 GB" }, .{ 1_500_000_000, "1.5 GB" }, .{ 61_530_000_000, "62 GB" }, .{ 1_000_204_886_016, "1 TB" }, .{ 1_920_000_000_000, "1.9 TB" }, .{ 30_917_686_784_000, "31 TB" } }) |x| try t.expectEqualStrings(x[1], disk(&b, x[0]));
}
test "every disk says how full it is, and a place that isn't there says nothing" {
    const s = space("/").?;
    try std.testing.expect(s.total > 0 and s.free <= s.total and s.used + s.free <= s.total);
    try std.testing.expectEqual(null, space("/no/such/place"));
}
