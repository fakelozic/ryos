//! The card that comes up when something rings: what it is, and "Snooze" and "Stop".

const std = @import("std");
const zui = @import("zui");
const look = @import("look.zig");
const shape = @import("shared").shape;
const glow = @import("glow.zig");

const Ui = zui.Ui;
const Rect = zui.draw.Rect;
const Pal = look.Pal;
const put = look.put;
const style = look.style;

/// Of the card alone.
pub const size: [2]u32 = .{ 340, 290 };
/// Room round it for its shadow.
pub const margin = 40;

pub const Card = struct {
    painter: glow.Painter,
    painted: u64 = 0,
    light: bool = false,
    tint: look.Tint = .orange,
    /// "7:00 AM", its name, and a line under that when there is more to say.
    big: []const u8 = "",
    name: []const u8 = "",
    small: []const u8 = "",
    /// What the button beside "Stop" says, or nothing.
    later: []const u8 = "",
    stop: []const u8 = "Stop",
    /// It stands on the desktop by itself, with a shadow; or it is a window's whole inside.
    floats: bool = true,
    /// What was pressed.
    answer: ?enum { later, stop } = null,
    move_asked: bool = false,

    pub fn deinit(c: *Card) void {
        c.painter.deinit();
    }

    pub fn view(ui: *Ui, c: *Card) void {
        const pal: Pal = .of(c.light, c.tint);
        const all: [2]f32 = .{ @floatFromInt(ui.info.size[0]), @floatFromInt(ui.info.size[1]) };
        ui.column(.{});
        defer ui.end();
        _ = ui.place(all[0], all[1]);
        const m: f32 = if (c.floats) margin else 0;
        const r: Rect = .{ .x = m, .y = m, .w = all[0] - 2 * m, .h = all[1] - 2 * m };
        const radius: f32 = if (c.floats) shape.window else 0;
        const h = ui.handle("card", r);
        while (ui.dragged(h)) |d| if (d.phase == .grab) {
            c.move_asked = true;
        };
        look.element(ui, "card");
        ui.list.box(r, .{ .radius = radius, .exponent = shape.curve, .fill = pal.bg }, if (c.floats) .{ .dy = 10, .blur = 30, .color = zui.draw.Color.black.withAlpha(if (pal.light) 0.25 else 0.5) } else null) catch |e| ui.fail(e);
        c.picture(ui, &pal, .{ .x = r.x, .y = r.bottom() - 190, .w = r.w, .h = 190 }, radius);
        look.element(ui, "frame");
        look.box(ui, r, .{ .radius = radius, .exponent = shape.curve, .fill = pal.bg.withAlpha(0), .border = .{ .width = if (c.floats) 1 else 0, .color = pal.track } });

        const mid = r.x + r.w / 2;
        look.element(ui, "big");
        const digits = c.big.len > 0 and std.ascii.isDigit(c.big[0]);
        const s: zui.text.Style = .{ .face = look.Face.display.id(), .size = 46, .spacing = -2.3, .tabular = true };
        const base = r.y + 26 + 41;
        if (digits) {
            // "AM" is smaller.
            const t, const half = std.mem.cutScalar(u8, c.big, ' ') orelse .{ c.big, "" };
            const s2: zui.text.Style = .{ .face = look.Face.medium.id(), .size = 23, .spacing = -0.3 };
            const w = look.wide(ui, s, t);
            const gap: f32 = if (half.len > 0) 8 else 0;
            const x = mid - (w + gap + look.wide(ui, s2, half)) / 2;
            _ = look.stand(ui, s, t, x, base, .left, pal.ink);
            if (half.len > 0) _ = look.stand(ui, s2, half, x + w + gap, base, .left, pal.sub);
        } else _ = look.stand(ui, s, c.big, mid, base, .middle, pal.ink);
        look.element(ui, "name");
        _ = put(ui, style(.medium, 14), c.name, mid, r.y + 26 + 64, .middle, r.w - 48, pal.txt);
        if (c.small.len > 0) _ = put(ui, style(.text, 12.5), c.small, mid, r.y + 26 + 85, .middle, r.w - 48, pal.sub);

        const y = r.bottom() - 18 - 38;
        if (c.later.len > 0) {
            const w = (r.w - 36 - 8) / 2;
            if (button(ui, &pal, "later", c.later, .{ .x = r.x + 18, .y = y, .w = w, .h = 38 }, false)) c.answer = .later;
            if (button(ui, &pal, "stop", c.stop, .{ .x = r.x + 18 + w + 8, .y = y, .w = w, .h = 38 }, true)) c.answer = .stop;
        } else if (button(ui, &pal, "stop", c.stop, .{ .x = r.x + 18, .y = y, .w = r.w - 36, .h = 38 }, true)) c.answer = .stop;
    }

    fn picture(c: *Card, ui: *Ui, pal: *const Pal, r: Rect, radius: f32) void {
        const scale = ui.info.scale;
        const d = r.snap(scale);
        var pic: glow.Picture = .{ .width = d.width(), .height = d.height(), .scale = scale.factor(), .light = pal.light, .tint = pal.tint, .steps = 40, .side = 0, .full = true, .base = 0, .top = 30, .line = false };
        for (0..40) |i| {
            const wave = @sin((@as(f32, @floatFromInt(i)) + 0.5) / 40 * 3.1);
            pic.all[i] = 0.55 + 0.3 * wave;
            pic.one[i] = 0.42 * wave;
        }
        const now = std.hash.Wyhash.hash(1, std.mem.asBytes(&[_]u32{ pic.width, pic.height, scale.per120, @intFromBool(pic.light), pic.tint.key() })) | 1;
        if (now != c.painted) {
            c.painter.paint(&pic) catch return;
            c.painted = now;
        }
        look.element(ui, "picture");
        ui.list.image(.{ .rect = r, .radius = radius, .exponent = shape.curve, .image = .{ .pixels = c.painter.pixels, .width = pic.width, .height = pic.height, .id = now } }) catch |e| ui.fail(e);
    }
};

fn button(ui: *Ui, pal: *const Pal, id: []const u8, words: []const u8, r: Rect, solid: bool) bool {
    const h = ui.handle(id, r);
    const hit = look.clicked(ui, h, r);
    look.element(ui, id);
    const over = h.hovered or h.held;
    look.box(ui, r, .{
        .radius = 9,
        .fill = if (solid) (if (h.held) pal.ink.mix(pal.bg, 0.2) else if (over) pal.ink.mix(pal.bg, 0.12) else pal.ink) else if (h.held) pal.track else if (over) pal.elev else pal.flat,
        .border = .{ .width = if (solid) 0 else 1, .color = if (over) pal.track else pal.hair },
    });
    _ = put(ui, style(.medium, 13), words, r.x + r.w / 2, r.y + r.h / 2, .middle, r.w - 12, if (solid) pal.bg else if (over) pal.ink else pal.txt);
    return hit;
}
