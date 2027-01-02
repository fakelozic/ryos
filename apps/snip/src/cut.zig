//! What is taken, as a picture of its own: cut out of the frozen screen or out of a window, with the mouse pointer and all
//! that was drawn.

const std = @import("std");
const zui = @import("zui");
const choose = @import("choose.zig");
const ink = @import("ink.zig");
const App = @import("app.zig").App;
const Area = choose.Area;
const canvas = zui.draw.canvas;

pub const Cut = struct {
    /// Blue, green, red and alpha, multiplied. From the system's pages.
    pixels: []u32,
    width: u32,
    height: u32,

    pub fn deinit(c: Cut) void {
        std.heap.page_allocator.free(c.pixels);
    }
};

/// The colour that is chosen. The pixels of the screen have to be there, here and below.
pub fn colour(app: *const App) u24 {
    const p = app.choose.spot;
    return app.ground.?.at(@floatFromInt(p[0]), @floatFromInt(p[1]));
}

pub fn of(app: *App, renderer: *zui.text.Renderer) error{OutOfMemory}!Cut {
    const pages = std.heap.page_allocator;
    const s = &app.sketch;
    if (app.page) |p| {
        const c: Cut = .{ .pixels = try pages.dupe(u32, p.pixels), .width = p.ground.width, .height = p.ground.height };
        errdefer c.deinit();
        try ink.into(app.gpa, renderer, c.pixels, c.width, c.height, .{ 0, 0 }, s.view.per, s.things.items, &app.ground.?);
        return c;
    }
    const m = app.moment.?;
    // A window is whole, also where it goes over the edge of the screen.
    const face = if (app.choose.way == .window) m.pictureOf(app.choose.window.?) else null;
    const r = if (face != null) app.choose.windows[app.choose.window.?].place else app.choose.chosen().?;
    const w: u32 = @intCast(r.width());
    const h: u32 = @intCast(r.height());
    const c: Cut = .{ .pixels = try pages.alloc(u32, @as(usize, w) * h), .width = w, .height = h };
    errdefer c.deinit();
    const from: []const u32, const wide: usize = if (face) |f| .{ f.pixels, f.width } else .{ m.screen.?.pixels(), m.width };
    const x0: usize = if (face == null) @intCast(r.x0) else 0;
    const y0: usize = if (face == null) @intCast(r.y0) else 0;
    for (0..h) |y| @memcpy(c.pixels[y * w ..][0..w], from[(y0 + y) * wide + x0 ..][0..w]);
    if (app.pointer) if (m.pointer) |*p| over(c, r, p.picture.pixels(), p.place);
    if (app.choose.way == .area) try ink.into(app.gpa, renderer, c.pixels, w, h, .{ @floatFromInt(r.x0), @floatFromInt(r.y0) }, s.view.per, s.things.items, &app.ground.?);
    return c;
}

/// Lays a picture over that part of the screen.
fn over(c: Cut, r: Area, pixels: []const u32, place: Area) void {
    const q = r.meet(place);
    if (q.empty()) return;
    const n: usize = @intCast(q.width());
    var y = q.y0;
    while (y < q.y1) : (y += 1) {
        const to = @as(usize, @intCast(y - r.y0)) * c.width + @as(usize, @intCast(q.x0 - r.x0));
        const at = @as(usize, @intCast(y - place.y0)) * @as(usize, @intCast(place.width())) + @as(usize, @intCast(q.x0 - place.x0));
        canvas.overRow(.argb8888, c.pixels[to..][0..n], pixels[at..][0..n]);
    }
}
