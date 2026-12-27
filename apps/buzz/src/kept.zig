//! How files were last shown, for the next window: "grid size back 96 alone rows=32 preview=300" in
//! `$XDG_CONFIG_HOME/buzz/view`. The last ones stand there only when they aren't as usual.

const std = @import("std");
const list = @import("list.zig");
const layout = @import("layout.zig");
const View = layout.View;
const places = @import("places.zig");

pub const Kept = struct {
    view: View = .list,
    sort: list.Sort = .{},
    /// How large a grid's icons are, and a list's.
    art: f32 = layout.usual,
    row_art: f32 = layout.usual_row,
    /// A file picked in a place shows its preview; "alone" when not.
    preview: bool = true,
    /// How wide the preview was made; null: as it usually is.
    info: ?f32 = null,
    /// The places at the side that are hidden.
    hidden: places.Hidden = .empty,

    pub const Buffer = [200]u8;

    pub fn write(k: Kept, buf: *Buffer) []const u8 {
        var w: std.Io.Writer = .fixed(buf);
        k.print(&w) catch unreachable;
        return w.buffered();
    }
    fn print(k: Kept, w: *std.Io.Writer) !void {
        try w.print("{t} {t}{s} {d}{s}", .{ k.view, k.sort.key, if (k.sort.back) " back" else "", k.art, if (k.preview) "" else " alone" });
        if (k.row_art != layout.usual_row) try w.print(" rows={d}", .{k.row_art});
        if (k.info) |i| try w.print(" preview={d}", .{i});
        var hidden = k.hidden.iterator();
        var first = true;
        while (hidden.next()) |h| : (first = false) try w.print("{s}{t}", .{ if (first) " hidden=" else ",", h });
        try w.writeByte('\n');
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
            if (among(&layout.stops, w)) |stop| k.art = stop;
            const name, const value = std.mem.cutScalar(u8, w, '=') orelse continue;
            if (std.mem.eql(u8, name, "rows")) if (among(&layout.row_stops, value)) |stop| {
                k.row_art = stop;
            };
            if (std.mem.eql(u8, name, "hidden")) {
                var all = std.mem.splitScalar(u8, value, ',');
                while (all.next()) |one| if (std.meta.stringToEnum(places.Own, one)) |h| k.hidden.insert(h);
            }
            if (std.mem.eql(u8, name, "preview")) if (number(value)) |n| {
                k.info = n;
            };
        }
        return k;
    }
    fn number(word: []const u8) ?f32 {
        return @floatFromInt(std.fmt.parseInt(u16, word, 10) catch return null);
    }
    fn among(stops: []const f32, word: []const u8) ?f32 {
        return stops[std.mem.findScalar(f32, stops, number(word) orelse return null) orelse return null];
    }
};

test "the view and the order come back" {
    var buf: Kept.Buffer = undefined;
    for (std.enums.values(View)) |v| for (std.enums.values(list.Sort.Key)) |key| for ([_]bool{ false, true }) |back| {
        for (layout.stops) |art| for ([_]bool{ false, true }) |preview| {
            for (layout.row_stops) |row_art| for ([_]?f32{ null, 110, 65535 }) |info| {
                const k: Kept = .{ .view = v, .sort = .{ .key = key, .back = back }, .art = art, .preview = preview, .row_art = row_art, .info = info };
                try std.testing.expectEqual(k, Kept.read(k.write(&buf)));
            };
        };
    };
    const some: Kept = .{ .hidden = .initMany(&.{ .music, .recent }) };
    try std.testing.expectEqualStrings("list name 66 hidden=recent,music\n", some.write(&buf));
    try std.testing.expectEqual(some, Kept.read("list name hidden=music,,rubbish,recent"));
    try std.testing.expect((Kept{ .hidden = .full, .info = 65535, .row_art = 48, .preview = false, .sort = .{ .back = true } }).write(&buf).len > 100);
    try std.testing.expectEqual(Kept{}, Kept.read(""));
    try std.testing.expectEqual(Kept{ .view = .grid }, Kept.read("grid upside down 67"));
    try std.testing.expectEqual(Kept{}, Kept.read("rows=27 rows= preview=-4 preview=wide preview=70000 rows preview = 66=rows\n"));
    // As the versions before wrote it: a plain number is a grid's.
    try std.testing.expectEqual(Kept{ .view = .grid, .sort = .{ .key = .size, .back = true } }, Kept.read("grid size back\n"));
    try std.testing.expectEqual(Kept{ .art = 80 }, Kept.read("list name 80\n"));
    try std.testing.expectEqual(Kept{ .view = .grid, .sort = .{ .key = .size, .back = true }, .art = 128, .preview = false }, Kept.read("grid size back 128 alone\n"));
    // What it doesn't need to say it leaves out, so that they can read it too.
    try std.testing.expectEqualStrings("grid size back 128 alone\n", (Kept{ .view = .grid, .sort = .{ .key = .size, .back = true }, .art = 128, .preview = false }).write(&buf));
    try std.testing.expectEqualStrings("list name 80 rows=48 preview=300\n", (Kept{ .art = 80, .row_art = 48, .info = 300 }).write(&buf));
}
