//! Where the mouse's news goes: to a button on a bar, or to the picture. Never to both.

const zui = @import("zui");
const App = @import("app.zig").App;
const Ui = zui.Ui;

pub const Hand = struct {
    /// The button went down on the picture.
    pressed: bool = false,

    pub fn move(h: *const Hand, app: *App, ui: *Ui, x: f32, y: f32, at: u64) void {
        app.point(.{ x, y });
        // What is pulled over a bar doesn't light up its buttons.
        if (!h.pressed) _ = ui.inputAt(.{ .pointer_move = .{ .x = x, .y = y } }, at);
    }
    pub fn press(h: *Hand, app: *App, ui: *Ui, x: f32, y: f32, at: u64) void {
        h.move(app, ui, x, y, at);
        h.pressed = app.press();
        if (!h.pressed) _ = ui.inputAt(.{ .pointer_press = .{ .x = x, .y = y, .button = .left } }, at);
    }
    pub fn release(h: *Hand, app: *App, ui: *Ui, x: f32, y: f32, at: u64) void {
        h.move(app, ui, x, y, at);
        if (h.pressed) app.release() else _ = ui.inputAt(.{ .pointer_release = .{ .x = x, .y = y, .button = .left } }, at);
        h.pressed = false;
        h.move(app, ui, x, y, at);
    }
    pub fn right(h: *const Hand, app: *App, ui: *Ui, x: f32, y: f32, at: u64) void {
        h.move(app, ui, x, y, at);
        app.secondary();
    }
    pub fn cancel(h: *Hand, app: *App, ui: *Ui, at: u64) void {
        app.cancel();
        h.pressed = false;
        _ = ui.inputAt(.pointer_cancel, at);
    }
    pub fn leave(_: *const Hand, app: *App, ui: *Ui, at: u64) void {
        app.point(null);
        _ = ui.inputAt(.pointer_leave, at);
    }
};
