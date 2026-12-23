//! The five numbers to choose from, side by side: on "Activity" and on "Hardware".

const std = @import("std");
const zui = @import("zui");
const app_mod = @import("app.zig");
const Metric = @import("model.zig").Metric;
const look = @import("look.zig");
const words = @import("words.zig");
const edgeOf = @import("view.zig").edgeOf;

const Ui = zui.Ui;
const Rect = zui.draw.Rect;
const App = app_mod.App;
const put = look.put;
const style = look.style;

pub fn metricName(m: Metric) []const u8 {
    return switch (m) {
        .cpu => "Processor",
        .mem => "Memory",
        .gpu => "Graphics",
        .disk => "Disk",
        .net => "Network",
    };
}
pub fn metricSymbol(m: Metric) look.Symbol {
    return switch (m) {
        .cpu => .cpu,
        .mem => .mem,
        .gpu => .gpu,
        .disk => .disk,
        .net => .net,
    };
}

pub const Metrics = struct {
    W: f32,
    top: f32,
    pad: f32,
    left: f32,
    each: f32,
    over: [Metric.count]bool = @splat(false),

    const gap = 6;
    pub const height = 73;

    pub fn of(W: f32, top: f32) Metrics {
        const pad = std.math.clamp(W * 0.015, 8, 14);
        const left = edgeOf(W) - pad;
        return .{ .W = W, .top = top, .pad = pad, .left = left, .each = (W - 2 * left - 4 * gap) / 5 };
    }

    /// Before anything that shows what is chosen. Only what lies in `clip` can be pressed.
    pub fn press(t: *Metrics, ui: *Ui, app: *App, clip: ?Rect) void {
        for (std.enums.values(Metric), &t.over, 0..) |m, *o, i| {
            var r: Rect = .{ .x = t.at(i), .y = t.top, .w = t.each, .h = height };
            if (clip) |c| {
                const end = @min(r.bottom(), c.bottom());
                r.y = @max(r.y, c.y);
                r.h = end - r.y;
                if (r.h <= 0) continue;
            }
            const h = ui.handle(@tagName(m), r);
            if (look.clicked(ui, h, r)) app.setMetric(m);
            o.* = h.hovered or h.held;
        }
    }

    fn at(t: *const Metrics, i: usize) f32 {
        return t.left + @as(f32, @floatFromInt(i)) * (t.each + gap);
    }

    pub fn draw(t: *const Metrics, ui: *Ui, app: *App, pal: *const look.Pal) void {
        const W = t.W;
        const y = t.top;
        look.element(ui, "tabs");
        look.hair(ui, t.left, y + 72, W - 2 * t.left, pal.hair);
        for (std.enums.values(Metric), t.over, 0..) |m, o, i| {
            const on = m == app.metric;
            const x = t.at(i);
            if (o and !on) look.box(ui, .{ .x = x, .y = y, .w = t.each, .h = 71 }, .{ .radius = 7, .fill = pal.fade });
            const mid = x + t.each / 2;
            const st = style(.medium, 13);
            const name = metricName(m);
            const show = W > 650;
            const wide = look.wide(ui, st, name) + @as(f32, if (show) 22 else 0);
            if (show) look.symbol(ui, metricSymbol(m), mid - wide / 2, y + 19, 16, if (on or o) pal.ink else pal.sub);
            _ = put(ui, st, name, mid + wide / 2, y + 19, .right, null, if (on or o) pal.ink else pal.sub);
            var b: [32]u8 = undefined;
            const v = words.amount(m, app.model.total(m, app.at()), &b);
            const n, const unit = std.mem.cutScalar(u8, v, ' ') orelse .{ v, "" };
            const size = std.math.clamp(W * 0.029, 19, 25);
            const big: zui.text.Style = .{ .face = look.Face.display.id(), .size = size, .spacing = -0.03 * size, .tabular = true };
            const small = style(.medium, size * 0.65);
            const nw = look.wide(ui, big, n);
            const uw = if (unit.len > 0) look.wide(ui, small, unit) + 4 else 0;
            const ink = if (on or o) pal.ink else pal.txt;
            const from = mid - (nw + uw) / 2;
            _ = put(ui, big, n, from, y + 46, .left, null, ink);
            if (unit.len > 0) _ = put(ui, small, unit, from + nw + 4, y + 47.5, .left, null, ink);
            if (on) look.box(ui, .{ .x = x + t.pad, .y = y + 72, .w = t.each - 2 * t.pad, .h = 2 }, .{ .radius = 1, .fill = pal.hot });
        }
    }
};
