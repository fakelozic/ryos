//! The month, from the clock.

const std = @import("std");
const zui = @import("zui");
const kit = @import("kit.zig");
const look = @import("look.zig");
const clock = @import("clock.zig");
const App = @import("app.zig").App;
const Rect = zui.draw.Rect;
const put = kit.put;
const style = kit.style;

const wide = 304;
pub fn sizeOf(_: *const App) [2]f32 {
    return .{ wide, 44 + 7 * 36 + 6 * 2 + 8 };
}

pub fn view(ui: *zui.Ui, app: *App, r: Rect) void {
    const p = &app.pal;
    const year, const month = clock.monthFrom(app.now.year, app.now.month, app.month);
    var buf: [48]u8 = undefined;
    kit.element(ui, "month");
    _ = put(ui, style(.bold, 15), std.fmt.bufPrint(&buf, "{s} {d}", .{ clock.months[month - 1], year }) catch "", r.x + 16, r.y + 22, .left, null, p.ink);
    if (kit.small(ui, app, "before", .before, r.right() - 8 - 58, r.y + 22, null)) app.month -= 1;
    if (kit.small(ui, app, "after", .after, r.right() - 8 - 28, r.y + 22, null)) app.month += 1;
    const cell = (r.w - 16) / 7;
    kit.elementN(ui, "days", @bitCast(@as(i64, app.month)));
    for (clock.weekdays, 0..) |d, i| _ = put(ui, style(.text, 13), d, r.x + 8 + cell * (@as(f32, @floatFromInt(i)) + 0.5), r.y + 44 + 18, .middle, null, p.sub);
    for (clock.weeks(year, month), 0..) |d, i| {
        const x = r.x + 8 + cell * (@as(f32, @floatFromInt(i % 7)) + 0.5);
        const y = r.y + 44 + 38 * @as(f32, @floatFromInt(1 + i / 7)) + 18;
        const today = d.year == app.now.year and d.month == app.now.month and d.day == app.now.day and d.month == month;
        if (today) kit.plate(ui, .{ .x = x - 18, .y = y - 18, .w = 36, .h = 36 }, p.hot);
        _ = put(ui, style(if (today) .bold else .text, 14), std.fmt.bufPrint(&buf, "{d}", .{d.day}) catch "", x, y, .middle, null, if (today) p.hot_ink else if (d.month == month) p.txt else p.dim);
    }
}
