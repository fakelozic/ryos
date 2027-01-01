//! All that is seen, from the back to the front.

const zui = @import("zui");
const kit = @import("kit.zig");
const shot_view = @import("shot_view.zig");
const sketch_view = @import("sketch_view.zig");
const App = @import("app.zig").App;

pub fn view(ui: *zui.Ui, app: *App) void {
    const w: f32 = @floatFromInt(ui.info.size[0]);
    const h: f32 = @floatFromInt(ui.info.size[1]);
    ui.column(.{});
    defer ui.end();
    _ = ui.place(w, h);
    if (app.page) |p| {
        // The same dark by day and by night: it says nothing about the colours on it.
        kit.element(ui, "page");
        kit.box(ui, .{ .x = 0, .y = 0, .w = w, .h = h }, .{ .fill = .hex(0x15181a) });
        kit.element(ui, "picture");
        kit.image(ui, app.sketch.place(), .{ .pixels = p.pixels, .width = p.ground.width, .height = p.ground.height, .id = 1 }, 0);
    } else shot_view.view(ui, app);
    if (app.page == null) shot_view.bar(ui, app);
    sketch_view.view(ui, app, &app.sketch);
    shot_view.near(ui, app);
}
