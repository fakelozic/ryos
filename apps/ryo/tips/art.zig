//! The picture of each tip: a small piece of the desktop, drawn from the same greys, letters and icons as the real one. So it
//! is dark when the desktop is, and sharp at every size. Lengths are for the small one on a card; the large one over a tip is
//! the same, `k` times as large.

const std = @import("std");
const frame = @import("frame");
const zui = @import("zui");
const draw = zui.draw;
const Frame = frame.Frame;
const Rect = frame.Rect;
const Color = frame.Color;
const Sign = frame.Sign;
const Id = @import("tips.zig").Id;
const style = frame.style;
const round = frame.look.round;

/// How high the small one is. The large one is drawn larger, but not as much as it is higher: it gets some air.
pub const small = 118;
const grows = 0.8;

/// Morning by day, evening by night: what lies behind a desktop's windows.
const day = [_]draw.canvas.Stop{ .{ .at = 0, .color = .hex(0x8fb7d8) }, .{ .at = 0.42, .color = .hex(0xbfd3e4) }, .{ .at = 0.82, .color = .hex(0xecc9b5) }, .{ .at = 1, .color = .hex(0xf6dcb8) } };
const night = [_]draw.canvas.Stop{ .{ .at = 0, .color = .hex(0x3d6285) }, .{ .at = 0.46, .color = .hex(0x7690ad) }, .{ .at = 0.84, .color = .hex(0xc3917f) }, .{ .at = 1, .color = .hex(0xe5b78c) } };

/// Flick, the desktop's own pointer (ryo-cage/parts/pointer), on a field of 20.
const flick = "M2 2L2 17.4L5.75 13.9L8.018 19.059L8.182 19.322L8.39 19.469L8.642 19.501L8.94 19.417L10.26 18.833L10.522 18.669L10.669 18.461L10.701 18.208L10.617 17.91L8.4 12.9L13.6 12.9Z";
comptime {
    std.debug.assert(draw.svgOk(flick));
}

pub fn paint(f: *Frame, id: Id, r: Rect) void {
    f.clip(r);
    defer f.unclip();
    var stops: [draw.canvas.max_stops]draw.canvas.Stop = if (f.pal.light) day else night;
    _ = &stops;
    f.ui.list.gradient(.{ .rect = r, .radius = round.card, .exponent = round.curve, .angle = 125, .stops = stops, .stop_count = stops.len }) catch |e| f.ui.fail(e);
    const a: Art = .{ .f = f, .r = r, .k = @max(1, 1 + (r.h / small - 1) * grows), .x = r.x + r.w / 2, .y = r.y + r.h / 2 };
    switch (id) {
        .find_pointer => {
            // The way the mouse went, shaken.
            const many = 20;
            for (0..many) |i| {
                const t = @as(f32, @floatFromInt(i)) / (many - 1);
                a.dot(-62 + 74 * t, -2 + 15 * @sin(t * 4 * std.math.pi), 1.3, Color.white.withAlpha(0.25 + 0.5 * t));
            }
            a.pointer(14, -42, 78);
        },
        .type_less => {
            a.plate(-86, -22, 172, 44);
            const x = a.words(-72, 0, "addr", 14, .text, f.pal.dim);
            a.line(-73, 1, x + 1, 1, 1.2, f.pal.dim);
            const end = a.words(x + 10, 0, "12 Long Road", 14, .text, f.pal.ink);
            a.bar(end + 3, -9, 1.5, 18, f.pal.hot);
        },
        .file_in_dock => {
            a.plate(12, -46, 72, 26);
            a.mid(48, -33, "letter.pdf", 12, .text, f.pal.ink);
            a.plate(-78, 6, 156, 42);
            for ([_]struct { []const u8, Sign }{ .{ "buzz", .folder }, .{ "firefox", .globe }, .{ "folio", .documents } }, 0..) |x, i| a.icon(x[0], x[1], -56 + 36 * @as(f32, @floatFromInt(i)), 27, 28);
            a.bar(40, 15, 1, 24, f.pal.line);
            a.sign(.documents, 58, 27, 24, f.pal.hot);
        },
        .side_by_side => {
            const half = r.w / 2 / a.k - 14;
            a.window(-half - 4, -49, half, 98);
            a.pane(4, -49, half, 98, f.pal.hot.withAlpha(0.55));
        },
        .screenshot => {
            a.shade();
            a.cut(-44, -36, 128, 72);
        },
        .whole_screen => {
            f.box(r, .{ .radius = round.card, .exponent = round.curve, .fill = Color.white.withAlpha(0.16) });
            a.window(-70, -34, 84, 56);
            a.window(-20, -20, 84, 56);
            a.edge(r.w / 2 / a.k - 8, small / 2 - 8);
        },
        .draw_on_it => {
            a.shade();
            a.cut(-74, -40, 148, 80);
            const pen = Color.hex(0xff8a4c);
            a.line(-50, 22, -8, -8, 3, pen);
            a.line(-8, -8, -22, -7, 3, pen);
            a.line(-8, -8, -11, 6, 3, pen);
            a.hollow(8, -26, 50, 30, 2.5, pen);
        },
        .quiet => {
            a.plate(-75, -21, 150, 42);
            a.sign(.moon, -54, 0, 18, f.pal.hot);
            _ = a.words(-37, 0, "Do not disturb", 13, .text, f.pal.ink);
        },
        .missed => {
            for (0..3) |i| {
                const y = -44 + 30 * @as(f32, @floatFromInt(i));
                a.plate(-80, y, 160, 26);
                a.dot(-66, y + 13, 5, if (i == 0) f.pal.hot else f.pal.dim);
                a.bar(-53, y + 7, @as(f32, if (i == 1) 52 else 66), 4, f.pal.sub);
                a.bar(-53, y + 15, @as(f32, if (i == 1) 104 else 88), 3, f.pal.track);
            }
        },
        .overview => {
            for (0..4) |i| {
                const x: f32 = if (i % 2 == 0) -84 else 6;
                const y: f32 = if (i < 2) -48 else 4;
                a.window(x, y, 78, 44);
                if (i == 1) a.hollow(x - 2.5, y - 2.5, 83, 49, 2, f.pal.hot);
            }
            a.pointer(46, -26, 26);
        },
        .move_anywhere => {
            a.pane(-82, -44, 96, 62, f.pal.pop.withAlpha(0.3));
            a.window(-36, -16, 96, 62);
            a.pointer(16, 10, 26);
            a.cap(-82, 28, "Super");
        },
        .workspaces => {
            a.plate(-62, -16, 124, 32);
            a.bar(-46, -4, 24, 8, f.pal.hot);
            for (0..5) |i| a.dot(-10 + 13 * @as(f32, @floatFromInt(i)), 0, 2.6, f.pal.sub);
        },
        .pin_window => {
            a.window(-84, -46, 104, 70);
            a.window(-30, -24, 104, 70);
            a.dot(74, -24, 13, f.pal.hot);
            a.sign(.pin, 74, -24, 15, f.pal.hot_ink);
        },
        .hanging => {
            a.window(-70, -44, 140, 88);
            for (0..3) |i| a.dot(-14 + 14 * @as(f32, @floatFromInt(i)), 6, 3.5, f.pal.dim);
            a.pointer(30, 4, 30);
            a.dot(66, 38, 9, frame.look.Pal.danger);
            a.sign(.close, 66, 38, 10, .white);
        },
        .clipboard => {
            a.plate(-70, -48, 140, 96);
            for (0..3) |i| {
                const y = -40 + 28 * @as(f32, @floatFromInt(i));
                if (i == 1) a.pane(-64, y, 128, 24, f.pal.hot.withAlpha(0.2));
                a.bar(-54, y + 10, @as(f32, if (i == 0) 86 else if (i == 1) 62 else 98), 4, if (i == 1) f.pal.ink else f.pal.sub);
            }
            a.pointer(32, -2, 26);
        },
        .take_colour => {
            a.plate(-50, -19, 100, 38);
            a.dot(-31, 0, 9, .hex(0xdfae42));
            _ = a.words(-14, 0, "#dfae42", 13, .text, f.pal.ink);
            a.pointer(50, -44, 26);
        },
        .middle_paste => {
            a.plate(-84, -42, 112, 30);
            a.pane(-74, -36, 54, 18, f.pal.hot.withAlpha(0.3));
            _ = a.words(-71, -27, "a few words", 12.5, .text, f.pal.ink);
            a.plate(-28, 10, 112, 30);
            _ = a.words(-18, 25, "a few", 12.5, .text, f.pal.ink);
            a.sign(.mouse, 62, 25, 20, f.pal.hot);
        },
        .look_first => {
            a.plate(-66, -50, 132, 74);
            a.sign(.pictures, 0, -13, 42, f.pal.hot);
            a.cap(-34, 30, "Space");
        },
        .two_folders => {
            a.window(-86, -48, 172, 96);
            a.bar(0, -36, 1, 84, f.pal.line);
            a.sign(.folder, -44, 6, 34, f.pal.sub);
            a.sign(.folder, 46, 6, 34, f.pal.hot);
            a.sign(.forward, 1, 6, 22, f.pal.ink);
        },
        .into_zip => {
            a.plate(-74, -26, 64, 72);
            a.sign(.compress, -42, 2, 34, f.pal.hot);
            a.mid(-42, 33, "zip", 12, .strong, f.pal.sub);
            for (0..2) |i| {
                const y = -48 + 46 * @as(f32, @floatFromInt(i));
                a.plate(22, y, 50, 42);
                a.sign(if (i == 0) .documents else .pictures, 47, y + 21, 24, f.pal.txt);
            }
        },
        .undo_files => {
            a.plate(-58, -32, 46, 62);
            a.sign(.documents, -35, -1, 28, f.pal.txt);
            a.dot(28, -1, 24, f.pal.hot);
            a.sign(.restore, 28, -1, 24, f.pal.hot_ink);
        },
        .wheel_volume => {
            a.plate(-76, -18, 152, 36);
            a.sign(.sound, -54, 0, 20, f.pal.hot);
            a.slider(-34, 0, 94, 0.62);
        },
        .one_app_quieter => {
            a.plate(-86, -42, 172, 84);
            for ([_]struct { []const u8, Sign, f32 }{ .{ "firefox", .globe, 0.28 }, .{ "tape", .videos, 0.8 } }, 0..) |x, i| {
                const y = -19 + 38 * @as(f32, @floatFromInt(i));
                a.icon(x[0], x[1], -64, y, 24);
                a.slider(-42, y, 110, x[2]);
            }
        },
        .focus_sounds => {
            a.plate(-84, -26, 168, 52);
            a.sign(.music, -62, 0, 22, f.pal.hot);
            // A sound, as a picture of it: it ends as it begins.
            const many = 24;
            for (0..many) |i| {
                const t = @as(f32, @floatFromInt(i)) / (many - 1);
                const h = 5 + 12 * @abs(@sin(t * 3 * std.math.pi)) * (0.55 + 0.45 * @cos(t * 14 * std.math.pi));
                a.bar(-40 + 4.7 * @as(f32, @floatFromInt(i)), -h / 2 - 1, 2.4, h + 2, if (i < 9) f.pal.hot else f.pal.dim);
            }
        },
    }
}

/// Places are counted from the middle of the picture.
const Art = struct {
    f: *Frame,
    r: Rect,
    k: f32,
    x: f32,
    y: f32,

    fn at(a: Art, x: f32, y: f32, w: f32, h: f32) Rect {
        const f = a.f;
        const left = f.snap(a.x + x * a.k);
        const top = f.snap(a.y + y * a.k);
        return .{ .x = left, .y = top, .w = @max(f.thin(), f.snap(w * a.k)), .h = @max(f.thin(), f.snap(h * a.k)) };
    }
    /// What lies over the desktop: a card with a soft shadow.
    fn plate(a: Art, x: f32, y: f32, w: f32, h: f32) void {
        const shadow: draw.Shadow = .{ .dy = 2 * a.k, .blur = 9 * a.k, .color = .hexAlpha(0, 0.24) };
        a.f.ui.list.box(a.at(x, y, w, h), .{ .radius = 6 * a.k, .exponent = round.curve, .fill = a.f.pal.pop }, shadow) catch |e| a.f.ui.fail(e);
    }
    /// The same flat, in any colour.
    fn pane(a: Art, x: f32, y: f32, w: f32, h: f32, c: Color) void {
        a.f.box(a.at(x, y, w, h), .{ .radius = 5 * a.k, .exponent = round.curve, .fill = c });
    }
    fn window(a: Art, x: f32, y: f32, w: f32, h: f32) void {
        a.plate(x, y, w, h);
        const r = a.at(x, y + 12, w, 1);
        a.f.box(.{ .x = r.x, .y = r.y, .w = r.w, .h = a.f.thin() }, .{ .fill = a.f.pal.line });
        for (0..3) |i| a.dot(x + w - 7 - 7 * @as(f32, @floatFromInt(i)), y + 6.2, 1.5, a.f.pal.dim);
    }
    fn bar(a: Art, x: f32, y: f32, w: f32, h: f32, c: Color) void {
        const r = a.at(x, y, w, h);
        a.f.box(r, .{ .radius = @min(r.w, r.h) / 2, .exponent = draw.circle_exponent, .fill = c });
    }
    fn dot(a: Art, x: f32, y: f32, r: f32, c: Color) void {
        a.f.circle(a.x + x * a.k, a.y + y * a.k, r * a.k, c);
    }
    fn sign(a: Art, n: Sign, x: f32, y: f32, size: f32, c: Color) void {
        a.f.sign(n, a.x + x * a.k, a.y + y * a.k, size * a.k, c);
    }
    fn icon(a: Art, name: []const u8, instead: Sign, x: f32, y: f32, size: f32) void {
        a.f.icon(name, instead, a.x + x * a.k, a.y + y * a.k, size * a.k, a.f.pal.txt);
    }
    /// Gives where they end.
    fn words(a: Art, x: f32, y: f32, text: []const u8, size: f32, face: frame.Face, c: Color) f32 {
        return x + a.f.put(style(face, size * a.k), text, a.x + x * a.k, a.y + y * a.k, .left, null, c) / a.k;
    }
    fn mid(a: Art, x: f32, y: f32, text: []const u8, size: f32, face: frame.Face, c: Color) void {
        _ = a.f.put(style(face, size * a.k), text, a.x + x * a.k, a.y + y * a.k, .middle, null, c);
    }
    /// A key of the keyboard.
    fn cap(a: Art, x: f32, y: f32, text: []const u8) void {
        const w = a.f.wide(style(.strong, 11.5 * a.k), text) / a.k + 18;
        a.plate(x, y, w, 22);
        a.mid(x + w / 2, y + 11, text, 11.5, .strong, a.f.pal.ink);
    }
    fn slider(a: Art, x: f32, y: f32, w: f32, part: f32) void {
        a.bar(x, y - 1.5, w, 3, a.f.pal.track);
        a.bar(x, y - 1.5, w * part, 3, a.f.pal.hot);
        a.dot(x + w * part, y, 6, a.f.pal.hot);
    }
    fn line(a: Art, x: f32, y: f32, to_x: f32, to_y: f32, thick: f32, c: Color) void {
        const from = [2]f32{ a.x + x * a.k - a.r.x, a.y + y * a.k - a.r.y };
        const to = [2]f32{ a.x + to_x * a.k - a.r.x, a.y + to_y * a.k - a.r.y };
        a.f.ui.list.path(a.r, .{ a.r.w, a.r.h }, &.{&.{ from, to }}, .{ .stroke = c, .stroke_width = thick * a.k }) catch |e| a.f.ui.fail(e);
    }
    fn hollow(a: Art, x: f32, y: f32, w: f32, h: f32, thick: f32, c: Color) void {
        a.f.box(a.at(x, y, w, h), .{ .radius = 4 * a.k, .exponent = round.curve, .border = .{ .width = thick * a.k, .color = c } });
    }
    /// The screen stands still, and is darker.
    fn shade(a: Art) void {
        a.f.box(a.r, .{ .radius = round.card, .exponent = round.curve, .fill = .hexAlpha(0, 0.42) });
    }
    /// A part of it that was chosen.
    fn cut(a: Art, x: f32, y: f32, w: f32, h: f32) void {
        a.f.box(a.at(x, y, w, h), .{ .radius = 3 * a.k, .exponent = round.curve, .fill = Color.white.withAlpha(0.22), .border = .{ .width = 1.5 * a.k, .color = .white } });
    }
    fn edge(a: Art, half_w: f32, half_h: f32) void {
        a.f.box(a.at(-half_w, -half_h, 2 * half_w, 2 * half_h), .{ .radius = 4 * a.k, .exponent = round.curve, .border = .{ .width = 1.5 * a.k, .color = .white } });
    }
    /// Its tip is at (x, y).
    fn pointer(a: Art, x: f32, y: f32, size: f32) void {
        const unit = size * a.k / 20;
        const r: Rect = .{ .x = a.x + x * a.k - 2 * unit, .y = a.y + y * a.k - 2 * unit, .w = 20 * unit, .h = 20 * unit };
        const list = &a.f.ui.list;
        const field = [2]f32{ 20, 20 };
        const black: Color = .black;
        const shadow: Rect = .{ .x = r.x + 0.5 * unit, .y = r.y + unit, .w = r.w, .h = r.h };
        list.svg(shadow, field, flick, .{ .fill = black.withAlpha(0.28), .stroke = black.withAlpha(0.28), .stroke_width = 2 * unit, .closed = true }) catch |e| a.f.ui.fail(e);
        list.svg(r, field, flick, .{ .fill = .black, .stroke = .black, .stroke_width = 2 * unit, .closed = true }) catch |e| a.f.ui.fail(e);
        list.svg(r, field, flick, .{ .fill = .white }) catch |e| a.f.ui.fail(e);
    }
};
