//! The bar at the bottom of the frozen screen: which way to take a picture, whether the pointer is in it, and
//! what to do now. Its ground isn't glass: what is behind it is a picture already. Nothing in it moves when
//! the way is another one.

const std = @import("std");
const zui = @import("zui");
const kit = @import("kit.zig");
const look = @import("look.zig");
const Way = @import("shot.zig").Way;
const App = @import("app.zig").App;
const Rect = zui.draw.Rect;
const Ui = zui.Ui;
const put = kit.put;
const style = kit.style;

const high = 48;
const pad = 9;
/// Beside the lines between its parts.
const gap = 12;
const names = [_][]const u8{ "Area", "Window", "Screen" };
const hints = [_][]const u8{ "Drag to choose an area", "Click a window", "Click anywhere" };
const pointer = "Show pointer";

const Sizes = struct { ways: f32, pointer: f32, slot: f32, all: f32 };

fn sizes(fonts: *const zui.text.Fonts) Sizes {
    const wide = kit.measure;
    var s: Sizes = .{ .ways = 4 + 2 * (names.len - 1), .pointer = @ceil(wide(fonts, style(.text, 14), pointer)) + 10 + 36, .slot = 0, .all = 0 };
    for (names) |n| s.ways += wide(fonts, style(.medium, 13.5), n) + 2 * gap;
    s.ways = @ceil(s.ways);
    for (hints) |h| s.slot = @max(s.slot, @ceil(wide(fonts, style(.text, 14), h)));
    s.all = pad + s.ways + 2 * gap + s.pointer + 2 * gap + s.slot + gap + 28 + pad;
    return s;
}

/// Where it is on the screen: over the panel, if that is at the bottom.
pub fn rectOf(app: *const App) Rect {
    const w = sizes(app.fonts.?).all;
    // The dock is only in the frozen picture if it was there.
    const foot = if (app.docked() and !app.dock.here) 0 else app.foot();
    const below: f32 = if (foot > 0) foot + 16 else 24;
    return .{ .x = @round((app.screen[0] - w) / 2), .y = app.screen[1] - below - high, .w = w, .h = high };
}

pub fn view(ui: *Ui, app: *App) void {
    const all: [2]f32 = .{ @floatFromInt(ui.info.size[0]), @floatFromInt(ui.info.size[1]) };
    ui.column(.{});
    defer ui.end();
    _ = ui.place(all[0], all[1]);
    const r: Rect = .{ .x = look.margin, .y = look.margin, .w = all[0] - 2 * look.margin, .h = all[1] - 2 * look.margin };
    const p = &app.pal;
    const s = &app.shots;
    kit.groundOf(ui, app, r, look.near, p.pop);
    const q = sizes(ui.fonts);
    const mid = r.y + r.h / 2;
    var x = r.x + pad;
    const now: usize = switch (s.now.way) {
        .none, .area => 0,
        .window => 1,
        .screen => 2,
    };
    if (kit.segmented(ui, app, "way", x + q.ways, mid, &names, gap, now, &s.slide)) |i| app.desk.capture(([_]Way{ .area, .window, .screen })[i]);
    x += q.ways + gap;
    line(ui, app, x, mid);
    x += gap;
    // The words belong to the switch.
    const both: Rect = .{ .x = x, .y = mid - 15, .w = q.pointer - 36, .h = 30 };
    const said = kit.press(ui, "words", both).hit;
    kit.element(ui, "words");
    _ = put(ui, style(.text, 14), pointer, x, mid, .left, null, p.txt);
    if (kit.toggle(ui, app, "pointer", x + q.pointer - 36, mid, &s.knob, s.now.pointer) or said) app.desk.capturePointer(!s.now.pointer);
    x += q.pointer + gap;
    line(ui, app, x, mid);
    x += gap;
    const slot: Rect = .{ .x = x, .y = mid - 15, .w = q.slot, .h = 30 };
    kit.element(ui, "now");
    if (s.now.way == .area and s.now.ready) {
        const h = kit.press(ui, "take", slot);
        kit.plate(ui, slot, p.hot);
        _ = put(ui, style(.medium, 13.5), "Capture", slot.x + slot.w / 2, mid, .middle, null, p.hot_ink);
        if (h.hit) app.desk.takePicture();
    } else _ = put(ui, style(.text, 14), hints[now], slot.x + slot.w / 2, mid, .middle, null, p.sub);
    if (kit.small(ui, app, "close", .close, r.right() - pad - 28, mid, null)) app.desk.capture(.none);
}
fn line(ui: *Ui, app: *App, x: f32, mid: f32) void {
    kit.box(ui, .{ .x = kit.onPixel(ui, x), .y = mid - 10, .w = kit.thin(ui), .h = 20 }, .{ .fill = app.pal.hair });
}
