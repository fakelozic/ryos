//! The page "Hardware".

const zui = @import("zui");
const app_mod = @import("app.zig");
const look = @import("look.zig");
const page = @import("page.zig");
const view_mod = @import("view.zig");

pub fn view(ui: *zui.Ui, app: *app_mod.App, pal: *const look.Pal, W: f32, H: f32) void {
    var b: page.Body = .begin(ui, app, pal, W, view_mod.bar_height, H);
    b.heading("Hardware", "");
    b.end();
}
