//! How files were last shown, for the next window: "grid size back" in `$XDG_CONFIG_HOME/buzz/view`.

const std = @import("std");
const list = @import("list.zig");
const View = @import("layout.zig").View;

pub const Kept = struct {
    view: View = .list,
    sort: list.Sort = .{},

    pub fn write(k: Kept, buf: *[32]u8) []const u8 {
        return std.fmt.bufPrint(buf, "{s} {s}{s}\n", .{ @tagName(k.view), @tagName(k.sort.key), if (k.sort.back) " back" else "" }) catch unreachable;
    }

    /// What `bytes` say; a word it doesn't know changes nothing.
    pub fn read(bytes: []const u8) Kept {
        var k: Kept = .{};
        var words = std.mem.tokenizeAny(u8, bytes, " \n");
        while (words.next()) |w| {
            if (std.meta.stringToEnum(View, w)) |v| k.view = v;
            if (std.meta.stringToEnum(list.Sort.Key, w)) |s| k.sort.key = s;
            if (std.mem.eql(u8, w, "back")) k.sort.back = true;
        }
        return k;
    }
};

test "the view and the order come back" {
    var buf: [32]u8 = undefined;
    for (std.enums.values(View)) |v| for (std.enums.values(list.Sort.Key)) |key| for ([_]bool{ false, true }) |back| {
        const k: Kept = .{ .view = v, .sort = .{ .key = key, .back = back } };
        try std.testing.expectEqual(k, Kept.read(k.write(&buf)));
    };
    try std.testing.expectEqual(Kept{}, Kept.read(""));
    try std.testing.expectEqual(Kept{ .view = .grid }, Kept.read("grid upside down"));
}
