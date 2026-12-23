//! A path on one line of a file: `%` and two digits for a byte that isn't plain, as in an address.

const std = @import("std");

pub const Escaped = struct {
    bytes: []const u8,

    pub fn format(e: Escaped, w: *std.Io.Writer) !void {
        for (e.bytes) |c| if (c > ' ' and c < 0x7f and c != '%') try w.writeByte(c) else try w.print("%{X:0>2}", .{c});
    }
};

pub fn unescape(gpa: std.mem.Allocator, text: []const u8) error{ OutOfMemory, Damaged }![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    var i: usize = 0;
    while (i < text.len) : (i += 1) {
        if (text[i] != '%') {
            try out.append(gpa, text[i]);
            continue;
        }
        if (i + 2 >= text.len) return error.Damaged;
        try out.append(gpa, std.fmt.parseInt(u8, text[i + 1 ..][0..2], 16) catch return error.Damaged);
        i += 2;
    }
    return out.toOwnedSlice(gpa);
}

test "any bytes come back from one plain line" {
    const gpa = std.testing.allocator;
    var all: [256]u8 = undefined;
    for (&all, 0..) |*b, i| b.* = @intCast(i);
    const line = try std.fmt.allocPrint(gpa, "{f}", .{Escaped{ .bytes = &all }});
    defer gpa.free(line);
    for (line) |c| try std.testing.expect(c > ' ' and c < 0x7f);
    const back = try unescape(gpa, line);
    defer gpa.free(back);
    try std.testing.expectEqualSlices(u8, &all, back);
    try std.testing.expectError(error.Damaged, unescape(gpa, "a%4"));
    try std.testing.expectError(error.Damaged, unescape(gpa, "a%zz"));
}
