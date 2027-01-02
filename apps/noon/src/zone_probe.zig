//! For `tools/zones.py`: reads "ZONE SECONDS" lines, answers with the offset at that second, and
//! when the clocks there show that time.

const std = @import("std");
const zui = @import("zui");
const Zone = @import("shared").zone.Zone;

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    var in_buf: [64 << 10]u8 = undefined;
    var out_buf: [64 << 10]u8 = undefined;
    var in = std.Io.File.stdin().reader(init.io, &in_buf);
    var out = std.Io.File.stdout().writer(init.io, &out_buf);
    var name: std.ArrayList(u8) = .empty;
    defer name.deinit(gpa);
    var zone: Zone = .utc;
    defer zone.deinit(gpa);
    while (try in.interface.takeDelimiter('\n')) |line| {
        const n, const t = std.mem.cutScalar(u8, line, ' ') orelse continue;
        if (!std.mem.eql(u8, n, name.items)) {
            zone.deinit(gpa);
            zone = try .named(gpa, n);
            name.clearRetainingCapacity();
            try name.appendSlice(gpa, n);
        }
        const at = try std.fmt.parseInt(i64, t, 10);
        const i = zone.instant(at);
        try out.interface.print("{d} {d} {d}\n", .{ zone.offsetAt(at), i.t, @intFromBool(i.skipped) });
    }
    try out.interface.flush();
}
