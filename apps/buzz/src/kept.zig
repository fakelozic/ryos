//! How files were last shown, for the next window: "grid size back 96 alone" in `$XDG_CONFIG_HOME/buzz/view`.

const std = @import("std");
const list = @import("list.zig");
const layout = @import("layout.zig");
const View = layout.View;

pub const Kept = struct {
    view: View = .list,
    sort: list.Sort = .{},
    /// How large a grid's icons are.
    art: f32 = layout.usual,
    /// A file picked in a place shows its preview; "alone" when not.
    preview: bool = true,

    pub fn write(k: Kept, buf: *[32]u8) []const u8 {
        return std.fmt.bufPrint(buf, "{s} {s}{s} {d}{s}\n", .{ @tagName(k.view), @tagName(k.sort.key), if (k.sort.back) " back" else "", k.art, if (k.preview) "" else " alone" }) catch unreachable;
    }

    /// What `bytes` say; a word it doesn't know changes nothing.
    pub fn read(bytes: []const u8) Kept {
        var k: Kept = .{};
        var words = std.mem.tokenizeAny(u8, bytes, " \n");
        while (words.next()) |w| {
            if (std.meta.stringToEnum(View, w)) |v| k.view = v;
            if (std.meta.stringToEnum(list.Sort.Key, w)) |s| k.sort.key = s;
            if (std.mem.eql(u8, w, "back")) k.sort.back = true;
            if (std.mem.eql(u8, w, "alone")) k.preview = false;
            const n = std.fmt.parseInt(u16, w, 10) catch continue;
            for (layout.stops) |stop| if (stop == @as(f32, @floatFromInt(n))) {
                k.art = stop;
            };
        }
        return k;
    }
};

test "the view and the order come back" {
    var buf: [32]u8 = undefined;
    for (std.enums.values(View)) |v| for (std.enums.values(list.Sort.Key)) |key| for ([_]bool{ false, true }) |back| {
        for (layout.stops) |art| for ([_]bool{ false, true }) |preview| {
            const k: Kept = .{ .view = v, .sort = .{ .key = key, .back = back }, .art = art, .preview = preview };
            try std.testing.expectEqual(k, Kept.read(k.write(&buf)));
        };
    };
    try std.testing.expectEqual(Kept{}, Kept.read(""));
    try std.testing.expectEqual(Kept{ .view = .grid }, Kept.read("grid upside down 67"));
    // As the first version wrote it.
    try std.testing.expectEqual(Kept{ .view = .grid, .sort = .{ .key = .size, .back = true } }, Kept.read("grid size back\n"));
}
