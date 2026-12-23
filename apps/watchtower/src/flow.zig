//! What a page or a window is written with, from the top down: a row of numbers, a heading, a name
//! with its value, words from a machine. `b` is a body: `ui`, `app`, `pal`, from `x` to `right`, `y`
//! where the next thing goes, `clip` what is in sight, `n` counting, and `called`, its own name.

const std = @import("std");
const zui = @import("zui");
const look = @import("look.zig");

const Rect = zui.draw.Rect;
const put = look.put;
const style = look.style;

pub const mono: zui.text.Style = .{ .face = look.Face.mono.id(), .size = 12 };

/// Whether any of the next `h` is in sight.
pub fn shows(b: anytype, h: f32) bool {
    return b.y < b.clip.bottom() and b.y + h > b.clip.y;
}
pub fn element(b: anytype) void {
    look.elementN(b.ui, b.called, b.n);
    b.n += 1;
}

pub const Touch = struct { hit: bool = false, over: bool = false, held: bool = false };
/// Something to press, as far as it is in sight.
pub fn touch(b: anytype, name: []const u8, n: u64, r: Rect) Touch {
    const top = @max(r.y, b.clip.y);
    const end = @min(r.bottom(), b.clip.bottom());
    if (end <= top) return .{};
    const part: Rect = .{ .x = r.x, .y = top, .w = r.w, .h = end - top };
    const h = look.handleN(b.ui, name, n, part);
    const hit = look.clicked(b.ui, h, part);
    return .{ .hit = hit, .over = h.hovered or h.held, .held = h.held };
}
pub fn plate(b: anytype, t: Touch, r: Rect) void {
    if (t.over) look.box(b.ui, r, .{ .radius = 6, .fill = if (t.held) b.pal.track.withAlpha(0.55) else b.pal.fade });
}

/// A button at the right end, as far as it is in sight.
pub fn key(b: anytype, id: []const u8, w: []const u8, mid: f32) struct { hit: bool, left: f32 } {
    const st = style(.medium, 12.5);
    const wide = @ceil(look.wide(b.ui, st, w)) + 22;
    const r: Rect = .{ .x = b.right - wide, .y = mid - 14, .w = wide, .h = 28 };
    const t = touch(b, id, 0, r);
    if (r.y < b.clip.bottom() and r.bottom() > b.clip.y) {
        element(b);
        look.box(b.ui, r, .{ .radius = 7, .fill = if (t.held) b.pal.track.withAlpha(0.55) else if (t.over) b.pal.fade else b.pal.track.withAlpha(0), .border = .{ .width = 1, .color = if (t.over) b.pal.track else b.pal.hair } });
        _ = put(b.ui, st, w, r.x + wide / 2, mid, .middle, null, if (t.over) b.pal.ink else b.pal.txt);
    }
    return .{ .hit = t.hit, .left = r.x };
}

/// Small words with a big one under each, three in a row.
pub fn specs(b: anytype, list: []const [2][]const u8) void {
    const each = (b.right - b.x + 22) / 3;
    for (list, 0..) |s, i| {
        const col = i % 3;
        if (shows(b, 60)) {
            if (col == 0) element(b);
            const x = b.x + each * @as(f32, @floatFromInt(col));
            _ = put(b.ui, style(.text, 12), s[0], x, b.y + 17, .left, each - 22, b.pal.sub);
            _ = put(b.ui, style(.medium, 14), s[1], x, b.y + 40, .left, each - 22, b.pal.ink);
        }
        if (col == 2 or i + 1 == list.len) b.y += 60;
    }
}

pub fn title(b: anytype, w: []const u8, aside: []const u8) void {
    if (shows(b, 32)) {
        element(b);
        const tw = put(b.ui, style(.strong, 13.5), w, b.x, b.y + 17, .left, null, b.pal.ink);
        _ = put(b.ui, style(.text, 12), aside, b.right, b.y + 17, .right, b.right - b.x - tw - 16, b.pal.sub);
    }
    b.y += 32;
}

pub fn say(b: anytype, w: []const u8) void {
    const st = style(.text, 12);
    var lines: [4][]const u8 = undefined;
    const n = zui.text.layout.wrap(b.ui.fonts, st, w, b.right - b.x, &lines);
    for (lines[0..n]) |l| {
        if (shows(b, 18)) {
            element(b);
            _ = put(b.ui, st, std.mem.trim(u8, l, " "), b.x, b.y + 9, .left, b.right - b.x, b.pal.sub);
        }
        b.y += 18;
    }
}

pub fn rule(b: anytype) void {
    element(b);
    look.hair(b.ui, b.x, b.y, b.right - b.x, b.pal.hair);
    b.y += 10;
}

/// Words at the left, what they are at the right.
pub fn line(b: anytype, name: []const u8, value: []const u8) void {
    if (shows(b, 30)) {
        element(b);
        const nw = put(b.ui, style(.text, 13), name, b.x, b.y + 15, .left, null, b.pal.sub);
        _ = put(b.ui, style(.medium, 13), if (value.len > 0) value else "—", b.right, b.y + 15, .right, b.right - b.x - nw - 16, b.pal.ink);
    }
    b.y += 30;
}

/// The same for an address, to press. Whether it was. `name` with `n` is no other one's; the name may
/// be a program's, as long as it likes.
pub fn place(b: anytype, name: []const u8, value: []const u8, n: u64) bool {
    var hit = false;
    if (shows(b, 26)) {
        const room = b.right - b.x - 66;
        const vw = @min(room, look.wide(b.ui, mono, value));
        const r: Rect = .{ .x = b.right - vw - 8, .y = b.y + 1, .w = vw + 16, .h = 24 };
        const t = touch(b, "place", std.hash.Wyhash.hash(n, name), r);
        hit = t.hit;
        element(b);
        plate(b, t, r);
        _ = put(b.ui, style(.text, 13), name, b.x, b.y + 13, .left, null, b.pal.sub);
        _ = put(b.ui, mono, value, b.right, b.y + 13, .right, room, if (t.over) b.pal.ink else b.pal.txt);
    }
    b.y += 26;
    return hit;
}

/// Words from a machine, all of them, in a frame. Whether it was pressed, when it can be.
pub fn path(b: anytype, name: []const u8, w: []const u8, live: bool) bool {
    var lines: [240][]const u8 = undefined;
    const room = b.right - b.x - 20;
    const n = zui.text.layout.wrap(b.ui.fonts, mono, w, room, &lines);
    const step = 20;
    const r: Rect = .{ .x = b.x, .y = b.y, .w = b.right - b.x, .h = @as(f32, @floatFromInt(@max(1, n))) * step + 16 };
    const t: Touch = if (live) touch(b, name, 0, r) else .{};
    if (shows(b, r.h)) {
        element(b);
        look.box(b.ui, r, .{ .radius = 6, .fill = if (t.held) b.pal.track.withAlpha(0.55) else b.pal.fade, .border = .{ .width = 1, .color = if (t.over) b.pal.track else b.pal.track.withAlpha(0) } });
        const from: usize = @intFromFloat(@max(0, (b.clip.y - r.y - 8) / step));
        for (lines[@min(from, n)..n], @min(from, n)..) |l, i| {
            const mid = r.y + 8 + step * (@as(f32, @floatFromInt(i)) + 0.5);
            if (mid - step > b.clip.bottom()) break;
            _ = put(b.ui, mono, std.mem.trim(u8, l, " "), b.x + 10, mid, .left, room, b.pal.txt);
        }
        if (n == 0) _ = put(b.ui, mono, "—", b.x + 10, r.y + 18, .left, room, b.pal.sub);
    }
    b.y += r.h;
    return t.hit;
}

/// The end of a path says what it is: a long one loses its start.
pub fn tail(b: anytype, s: []const u8, room: f32) []const u8 {
    if (look.wide(b.ui, mono, s) <= room) return s;
    const left = room - look.wide(b.ui, mono, "…");
    var low: usize = 0;
    var high = s.len;
    while (low < high) {
        var mid = (low + high) / 2;
        while (mid < high and s[mid] & 0xc0 == 0x80) mid += 1;
        if (look.wide(b.ui, mono, s[mid..]) <= left) {
            if (mid == high) break;
            high = mid;
        } else low = mid + 1;
    }
    while (high < s.len and s[high] & 0xc0 == 0x80) high += 1;
    return b.app.fmt("…{s}", .{s[high..]});
}

/// How full something is.
pub fn stripe(b: anytype, part: f32) void {
    if (shows(b, 13)) {
        element(b);
        const r: Rect = .{ .x = b.x, .y = b.y + 2, .w = b.right - b.x, .h = 5 };
        look.box(b.ui, r, .{ .radius = 2.5, .fill = b.pal.track });
        const w = r.w * std.math.clamp(if (std.math.isNan(part)) 0 else part, 0, 1);
        if (w > 0) look.box(b.ui, .{ .x = r.x, .y = r.y, .w = @max(5, w), .h = 5 }, .{ .radius = 2.5, .fill = if (part > 0.9) b.pal.hot else b.pal.cool });
    }
    b.y += 13;
}

/// The strip that moves what is scrolled; `tall` is all of it.
pub fn bar(ui: *zui.Ui, pal: *const look.Pal, name: []const u8, clip: Rect, tall: f32, scroll: *f32, most: f32) void {
    if (most <= 0) return;
    const track: Rect = .{ .x = clip.right() - 8, .y = clip.y + 4, .w = 5, .h = clip.h - 14 };
    const size = @max(28, track.h * clip.h / tall);
    const grip = ui.handle(name, .{ .x = clip.right() - 13, .y = track.y, .w = 13, .h = track.h });
    while (ui.dragged(grip)) |d| switch (d.phase) {
        .grab, .move => {
            scroll.* = std.math.clamp((d.y - size / 2 - track.y) / @max(1, track.h - size), 0, 1) * most;
            ui.refresh();
        },
        else => {},
    };
    look.element(ui, name);
    const y = track.y + (track.h - size) * scroll.* / most;
    look.box(ui, .{ .x = track.x, .y = y, .w = 5, .h = size }, .{ .radius = 2.5, .exponent = zui.draw.circle_exponent, .fill = if (grip.hovered or grip.held) pal.dim else pal.track });
}

/// What Linux keeps back, with a lock, and the button for the password while there is a way to give
/// it. Whether that was pressed.
pub fn locked(b: anytype, words: []const u8) bool {
    b.y += 4;
    const mid = b.y + 17;
    var end = b.right;
    var hit = false;
    switch (b.app.rights) {
        .off, .refused => {
            const k = key(b, "unlock here", "Show with password", mid);
            hit = k.hit;
            end = k.left - 12;
        },
        .asking => if (shows(b, 34)) {
            element(b);
            end -= put(b.ui, style(.text, 12.5), "Waiting for your password …", b.right, mid, .right, null, b.pal.sub) + 12;
        },
        .on, .missing => {},
    }
    note(b, .lock, words, end);
    return hit;
}

/// A line that explains, a symbol before it.
pub fn note(b: anytype, symbol: look.Symbol, words: []const u8, end: f32) void {
    const mid = b.y + 17;
    if (shows(b, 34)) {
        element(b);
        look.symbol(b.ui, symbol, b.x, mid, 15, b.pal.sub);
        _ = put(b.ui, style(.text, 12.5), words, b.x + 23, mid, .left, end - b.x - 23, b.pal.txt);
    }
    b.y += 38;
}
