//! Drawing notifications: the pop-ups top right (prototype `.toast`: 290 wide, 14 from the
//! corner, bold title over grey text) and the bell's list above the panel. Each has the
//! sender's icon on its left (the prototype has none; 24 px in a pop-up, 20 in the list):
//! the image-data hint, else image-path or app_icon, else the desktop entry's Icon=, else the
//! app's letter.

const std = @import("std");
const draw = @import("draw.zig");
const font = @import("font.zig");
const theme = @import("theme.zig");
const ui = @import("ui.zig");
const notify = @import("notify.zig");
const appicon = @import("appicon.zig");
const apps_mod = @import("apps.zig");

pub const toast_namespace = "ryos-toast";
pub const menu_namespace = "ryos-menu";

/// Logical pixels (prototype CSS).
pub const toast_w = 290;
pub const toast_margin = 14;
const toast_pad_x = 14;
const toast_pad_y = 12;
const toast_gap = 8;
const title_px = 12.5;
const body_px = 12;
const line_h = 16;
const body_lines = 3;
const toast_icon = 24;
const menu_icon = 20;
const icon_gap = 10;

pub const menu_w = 340;
const menu_pad = 8;
const head_h = 34;
const item_pad = 10;
const item_lines = 2;
pub const menu_items = 6;

const Fonts = ui.Fonts;

/// Where notification icons come from. Any part may be missing (tests): then letters.
pub const Icons = struct {
    set: ?*appicon.Set = null,
    center: ?*const notify.Center = null,
    apps: ?*const apps_mod.Apps = null,

    /// The note's icon at `px` buffer pixels, if it has one.
    fn get(src: Icons, n: *const notify.Note, px: u32) ?appicon.Icon {
        const set = src.set orelse return null;
        if (n.image != 0) {
            var kb: [32]u8 = undefined;
            // A NUL can't be in an icon name, so this never meets a real one.
            const key = std.fmt.bufPrint(&kb, "\x00note-image:{d}", .{n.image}) catch unreachable;
            if (set.peek(key, px)) |cached| return cached;
            if (src.center) |c| if (c.image(n.image)) |img| {
                set.remember(key, px, appicon.fromRaw(set.gpa, img.data(), img.width, img.height, img.stride, img.alpha, px) catch null);
                if (set.peek(key, px)) |kept| if (kept) |icon| return icon;
            };
        }
        if (n.icon_len > 0) if (set.get(n.iconText(), px)) |icon| return icon;
        if (src.apps) |a| {
            const entry = a.find(n.entryText()) orelse a.forAppId(n.entryText()) orelse a.forAppId(n.appText());
            if (entry) |e| if (set.get(a.iconFor(e, ""), px)) |icon| return icon;
        }
        return null;
    }

    fn paint(src: Icons, canvas: *draw.Canvas, fonts: *const Fonts, t: *const theme.Theme, n: *const notify.Note, box: draw.Box, letter_px: f32) void {
        const px: u32 = @intFromFloat(@max(@round(box.w), 1));
        if (src.get(n, px)) |icon| return appicon.blit(canvas, icon, box.x, box.y);
        const who = if (n.app_len > 0) n.appText() else n.title();
        ui.letterIcon(canvas, fonts, t, box, who, who, letter_px);
    }
};

fn bodyLines(fonts: *const Fonts, n: *const notify.Note, width: f32, most: usize) usize {
    var lines: [body_lines][]const u8 = undefined;
    return ui.wrap(&fonts.ui, n.bodyText(), body_px, width, lines[0..most]);
}

/// The text column of a pop-up: right of the icon.
const toast_text_w = toast_w - 2 * toast_pad_x - toast_icon - icon_gap;

fn toastHeight(fonts: *const Fonts, n: *const notify.Note) u32 {
    const lines = bodyLines(fonts, n, toast_text_w, body_lines);
    const body: u32 = if (lines > 0) @intCast(3 + lines * line_h) else 0;
    return 2 * toast_pad_y + @max(line_h + body, toast_icon);
}

/// The pop-ups' surface: all of them stacked, gaps between.
pub fn toastsHeight(fonts: *const Fonts, shown: []const *const notify.Note) u32 {
    var h: u32 = 0;
    for (shown, 0..) |n, i| {
        if (i > 0) h += toast_gap;
        h += toastHeight(fonts, n);
    }
    return h;
}

/// The notification under logical `y` on the pop-ups' surface.
pub fn toastAt(fonts: *const Fonts, shown: []const *const notify.Note, y: f32) ?u32 {
    var top: f32 = 0;
    for (shown) |n| {
        const h: f32 = @floatFromInt(toastHeight(fonts, n));
        if (y >= top and y < top + h) return n.id;
        top += h + toast_gap;
    }
    return null;
}

pub fn paintToasts(canvas: *draw.Canvas, s: f32, fonts: *const Fonts, t: *const theme.Theme, alpha: f32, shown: []const *const notify.Note, icons: Icons) void {
    var top: f32 = 0;
    for (shown) |n| {
        const h: f32 = @floatFromInt(toastHeight(fonts, n));
        const frame: draw.Box = .{ .x = 0, .y = top * s, .w = toast_w * s, .h = h * s };
        ui.glass(canvas, frame, 14 * s, s, t, alpha);
        // Critical ones get an accent edge on the left.
        if (n.urgency == .critical) canvas.box(.{ .x = frame.x + 5 * s, .y = frame.y + 12 * s, .w = 2.5 * s, .h = frame.h - 24 * s }, 1.2 * s, theme.Theme.c(t.accent, 1), null, 0);
        const ix = frame.x + toast_pad_x * s;
        const iy = frame.y + toast_pad_y * s;
        icons.paint(canvas, fonts, t, n, .{ .x = ix, .y = iy, .w = toast_icon * s, .h = toast_icon * s }, 11 * s);
        noteText(canvas, s, fonts, t, n, ix + (toast_icon + icon_gap) * s, iy, toast_text_w * s, body_lines, null);
        top += h + toast_gap;
    }
}

/// Title, then the body wrapped to `most` lines. `age` goes right of the title.
fn noteText(canvas: *draw.Canvas, s: f32, fonts: *const Fonts, t: *const theme.Theme, n: *const notify.Note, x: f32, y: f32, w: f32, most: usize, when: ?[]const u8) void {
    const tpx = title_px * s;
    var title_w = w;
    if (when) |a| {
        const apx = 11 * s;
        const aw = font.textWidth(&fonts.ui, a, apx / fonts.ui.units_per_em);
        _ = canvas.text(&fonts.ui, a, x + w - aw, y + line_h * s / 2 + apx * 0.36, apx, theme.Theme.c(t.ink2, 1));
        title_w -= aw + 10 * s;
    }
    _ = ui.label(canvas, &fonts.bold, n.title(), x, y + line_h * s / 2 + tpx * 0.36, tpx, title_w, theme.Theme.c(t.ink, 1));
    var lines: [body_lines][]const u8 = undefined;
    const count = ui.wrap(&fonts.ui, n.bodyText(), body_px, w / s, lines[0..most]);
    const bpx = body_px * s;
    for (lines[0..count], 0..) |line, i| {
        const base = y + (line_h + 3 + @as(f32, @floatFromInt(i)) * line_h) * s + line_h * s / 2 + bpx * 0.36;
        _ = ui.label(canvas, &fonts.ui, line, x, base, bpx, w, theme.Theme.c(t.ink2, 1));
    }
}

// ---- the bell's list ----

const item_text_w = menu_w - 2 * menu_pad - 2 * item_pad - menu_icon - icon_gap;

fn itemHeight(fonts: *const Fonts, n: *const notify.Note) u32 {
    const lines = bodyLines(fonts, n, item_text_w, item_lines);
    const body: u32 = if (lines > 0) @intCast(3 + lines * line_h) else 0;
    return 2 * item_pad + @max(line_h + body, menu_icon);
}

/// The newest notifications, newest first, at most `menu_items`.
pub fn recent(center: *const notify.Center, out: *[menu_items]*const notify.Note) usize {
    var n: usize = 0;
    var i = center.count;
    while (i > 0 and n < menu_items) {
        i -= 1;
        out[n] = &center.notes[i];
        n += 1;
    }
    return n;
}

pub fn menuHeight(fonts: *const Fonts, items: []const *const notify.Note) u32 {
    var h: u32 = menu_pad + head_h;
    if (items.len == 0) return h + 44 + menu_pad;
    for (items) |n| h += itemHeight(fonts, n) + 2;
    return h + menu_pad;
}

pub const MenuHit = union(enum) { none, clear, note: u32 };

pub fn menuAt(fonts: *const Fonts, items: []const *const notify.Note, x: f32, y: f32) MenuHit {
    if (y < menu_pad + head_h) {
        return if (items.len > 0 and x > menu_w - menu_pad - 90) .clear else .none;
    }
    var top: f32 = menu_pad + head_h;
    for (items) |n| {
        const h: f32 = @floatFromInt(itemHeight(fonts, n));
        if (y >= top and y < top + h) return .{ .note = n.id };
        top += h + 2;
    }
    return .none;
}

pub fn paintMenu(canvas: *draw.Canvas, s: f32, fonts: *const Fonts, t: *const theme.Theme, alpha: f32, items: []const *const notify.Note, hover: MenuHit, now_wall: i64, icons: Icons) void {
    const frame: draw.Box = .{ .x = 0, .y = 0, .w = @floatFromInt(canvas.width), .h = @floatFromInt(canvas.height) };
    ui.glass(canvas, frame, 14 * s, s, t, alpha);
    const px = 13 * s;
    const head_y = (menu_pad + head_h / 2) * s;
    _ = canvas.text(&fonts.bold, "Notifications", (menu_pad + item_pad) * s, head_y + px * 0.36, px, theme.Theme.c(t.ink, 1));
    if (items.len > 0) {
        const cpx = 11.5 * s;
        const label = "Clear all";
        const cw = font.textWidth(&fonts.ui, label, cpx / fonts.ui.units_per_em);
        const bx = frame.w - (menu_pad + item_pad) * s - cw;
        if (std.meta.eql(hover, MenuHit.clear)) canvas.box(.{ .x = bx - 8 * s, .y = head_y - 12 * s, .w = cw + 16 * s, .h = 24 * s }, 8 * s, theme.Theme.c(t.hl, 0.08), null, 0);
        _ = canvas.text(&fonts.ui, label, bx, head_y + cpx * 0.36, cpx, theme.Theme.c(t.accent, 1));
    }
    var top: f32 = menu_pad + head_h;
    if (items.len == 0) {
        _ = canvas.text(&fonts.ui, "No notifications", (menu_pad + item_pad) * s, (top + 22) * s + 12 * s * 0.36, 12 * s, theme.Theme.c(t.ink2, 1));
        return;
    }
    for (items) |n| {
        const h: f32 = @floatFromInt(itemHeight(fonts, n));
        const row: draw.Box = .{ .x = menu_pad * s, .y = top * s, .w = (menu_w - 2 * menu_pad) * s, .h = h * s };
        const hovered = switch (hover) {
            .note => |id| id == n.id,
            else => false,
        };
        canvas.box(row, 10 * s, theme.Theme.c(t.hl, if (hovered) 0.09 else 0.04), null, 0);
        var age_buf: [24]u8 = undefined;
        const ix = row.x + item_pad * s;
        const iy = row.y + item_pad * s;
        icons.paint(canvas, fonts, t, n, .{ .x = ix, .y = iy, .w = menu_icon * s, .h = menu_icon * s }, 10 * s);
        noteText(canvas, s, fonts, t, n, ix + (menu_icon + icon_gap) * s, iy, item_text_w * s, item_lines, age(now_wall - n.at, &age_buf));
        top += h + 2;
    }
}

/// "now", "5 min", "2 h", "3 d".
pub fn age(seconds: i64, buf: []u8) []const u8 {
    if (seconds < 60) return "now";
    if (seconds < 3600) return std.fmt.bufPrint(buf, "{d} min", .{@divTrunc(seconds, 60)}) catch "";
    if (seconds < 86400) return std.fmt.bufPrint(buf, "{d} h", .{@divTrunc(seconds, 3600)}) catch "";
    return std.fmt.bufPrint(buf, "{d} d", .{@divTrunc(seconds, 86400)}) catch "";
}

test "ages read like a person would say them" {
    var b: [24]u8 = undefined;
    try std.testing.expectEqualStrings("now", age(5, &b));
    try std.testing.expectEqualStrings("5 min", age(300, &b));
    try std.testing.expectEqualStrings("2 h", age(7300, &b));
    try std.testing.expectEqualStrings("3 d", age(3 * 86400 + 5, &b));
}

test "wrapping keeps words whole and puts the rest on the last line" {
    const fonts = try Fonts.init();
    var lines: [3][]const u8 = undefined;
    const n = ui.wrap(&fonts.ui, "one two three four five six seven eight nine ten eleven twelve", 12, 80, &lines);
    try std.testing.expectEqual(@as(usize, 3), n);
    try std.testing.expect(std.mem.startsWith(u8, lines[0], "one"));
    // The third line has the rest (it is cut with "…" when drawn).
    try std.testing.expect(std.mem.endsWith(u8, lines[2], "twelve"));
    for (lines[0..2]) |l| try std.testing.expect(font.textWidth(&fonts.ui, l, 12 / fonts.ui.units_per_em) <= 80);
}

test "notification icons: image-data before app_icon, else the letter; heights fit the icon" {
    const gpa = std.testing.allocator;
    const fonts = try Fonts.init();
    var center: notify.Center = .{};
    defer for (&center.images) |*im| if (im.buf.len > 0) std.heap.page_allocator.free(im.buf);
    var set: appicon.Set = .init(gpa, .{ .dirs = &.{} }, "hicolor");
    defer set.deinit();
    // A note with a red 1x1 image-data and an app_icon that doesn't exist.
    var n: notify.Note = .{ .id = 1, .showing = true };
    @memcpy(n.icon[0..7], "missing");
    n.icon_len = 7;
    center.images[0] = .{ .serial = 5, .width = 1, .height = 1, .stride = 3, .alpha = false, .buf = try std.heap.page_allocator.alloc(u8, 3), .len = 3 };
    @memcpy(center.images[0].buf[0..3], &[_]u8{ 255, 0, 0 });
    n.image = 5;
    const src: Icons = .{ .set = &set, .center = &center };
    const icon = src.get(&n, 24).?;
    try std.testing.expectEqual(@as(u32, 0xffff0000), icon.pixels[12 * 24 + 12]);
    // Without the image: nothing found, so the caller draws a letter.
    n.image = 0;
    try std.testing.expect(src.get(&n, 24) == null);
    // A pop-up with no body is still as tall as its icon plus padding.
    try std.testing.expect(toastHeight(&fonts, &n) >= 2 * toast_pad_y + toast_icon);
    try std.testing.expect(itemHeight(&fonts, &n) >= 2 * item_pad + menu_icon);
    // Painting with and without icon sources doesn't trip.
    const shown = [_]*const notify.Note{&n};
    const w = toast_w;
    const h = toastsHeight(&fonts, &shown);
    const px = try gpa.alloc(u32, w * h);
    defer gpa.free(px);
    const mask = try gpa.alloc(f32, w * h);
    defer gpa.free(mask);
    const acc = try gpa.alloc(f32, (w + 2) * h);
    defer gpa.free(acc);
    var c: draw.Canvas = .{ .pixels = px, .width = w, .height = h, .mask = mask, .acc = acc };
    @memset(px, 0);
    paintToasts(&c, 1, &fonts, &theme.doomsday, 0.62, &shown, .{});
    n.image = 5;
    @memset(px, 0);
    paintToasts(&c, 1, &fonts, &theme.doomsday, 0.62, &shown, src);
    try std.testing.expectEqual(@as(u32, 0xffff0000), px[(toast_pad_y + 12) * w + toast_pad_x + 12]);
}
