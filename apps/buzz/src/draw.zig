//! How the file manager looks, and what is where in the bar and the strip.

const std = @import("std");
const zui = @import("zui");
const app_mod = @import("app.zig");
const list = @import("list.zig");
const fs = @import("fs.zig");
const trash_mod = @import("trash.zig");
const look = @import("look.zig");

const App = app_mod.App;
const Field = @import("field.zig").Field;
const draw = zui.draw;
const text = zui.text;
const ms = std.time.ns_per_ms;
const pad = app_mod.pad;
const bar_h = app_mod.bar_h;
const row_h = app_mod.row_h;

const name_style: text.Style = .{ .size = 14 };
const small: text.Style = .{ .size = 12.5 };
pub const menu_style: text.Style = .{ .size = 13.5 };
pub const hint_style: text.Style = .{ .size = 12 };

fn width(app: *const App, style: text.Style, s: []const u8) f32 {
    return text.measure(app.fonts, style, s);
}

/// Writes `s` with its middle at `y`.
fn write(app: *App, canvas: *draw.Canvas, style: text.Style, x: f32, y: f32, color: draw.Color, s: []const u8, room: ?f32) void {
    _ = app.renderer.drawText(canvas, style, x, @round(y - app.fonts.get(style.face).lineHeight(style.size) / 2), color, s, room);
}

// ── The bar ──

const Crumb = struct { words: []const u8, end: usize, x: f32 = 0, w: f32 = 0 };
const gap = 15;

/// The parts of the path that fit, the last ones first to stay.
fn crumbs(app: *const App, buf: *[24]Crumb) []Crumb {
    const path = app.listing.path;
    var n: usize = 0;
    var from: usize = 0;
    if (app.inTrash()) {
        buf[0] = .{ .words = "Trash", .end = path.len };
        n = 1;
        from = path.len;
    } else if (std.mem.startsWith(u8, path, app.home) and (path.len == app.home.len or path[app.home.len] == '/')) {
        buf[0] = .{ .words = "Home", .end = app.home.len };
        n = 1;
        from = app.home.len + 1;
    } else {
        buf[0] = .{ .words = "Computer", .end = 1 };
        n = 1;
        from = 1;
    }
    while (from < path.len) {
        const end = std.mem.findScalarPos(u8, path, from, '/') orelse path.len;
        if (n == buf.len) {
            std.mem.copyForwards(Crumb, buf[0 .. n - 1], buf[1..n]);
            n -= 1;
        }
        buf[n] = .{ .words = path[from..end], .end = end };
        n += 1;
        from = end + 1;
    }
    var sum: f32 = 0;
    for (buf[0..n]) |*c| {
        c.w = @min(width(app, name_style, c.words), 220);
        sum += c.w + gap;
    }
    const find_w: f32 = if (app.find.items.len > 0) @min(width(app, name_style, app.find.items) + 30, 160) else 0;
    const room = app.size[0] - 40 - sortWidth(app) - 24 - find_w - newWidth(app);
    var skip: usize = 0;
    while (sum > room and skip + 1 < n) : (skip += 1) sum -= buf[skip].w + gap;
    var x: f32 = 40;
    for (buf[skip..n]) |*c| {
        if (n - skip == 1) c.w = @min(c.w, @max(40, room));
        c.x = x;
        x += c.w + gap;
    }
    return buf[skip..n];
}

fn sortWord(app: *const App) []const u8 {
    return switch (app.sort) {
        .name => "A to Z",
        .newest => "Newest",
        .largest => "Largest",
    };
}
fn sortWidth(app: *const App) f32 {
    return width(app, small, sortWord(app));
}

/// Saving somewhere often means a new folder first: a word for it, when there is room.
const new_words = "New folder";
fn newWidth(app: *const App) f32 {
    const c = app.choosing orelse return 0;
    if (c.kind == .open or c.kind == .many or app.size[0] < 420 or app.inTrash()) return 0;
    return width(app, small, new_words) + 22;
}

pub const Hit = union(enum) { places, crumb: usize, sort, new_folder };

pub fn barAt(app: *const App, p: [2]f32) ?Hit {
    if (p[1] >= bar_h) return null;
    if (p[0] < 34) return .places;
    if (app.editing == .path) return null;
    const sort_at = app.size[0] - pad - sortWidth(app) - 14;
    if (p[0] >= sort_at) return .sort;
    if (p[0] >= sort_at - newWidth(app)) return .new_folder;
    var buf: [24]Crumb = undefined;
    for (crumbs(app, &buf)) |c| if (p[0] >= c.x - gap / 2 and p[0] < c.x + c.w + gap / 2) return .{ .crumb = c.end };
    return null;
}

fn field(app: *App, canvas: *draw.Canvas, f: *const Field, on: bool, style: text.Style, x: f32, y: f32, w: f32) void {
    const keep = canvas.clip;
    defer canvas.clip = keep;
    canvas.clip = canvas.bounds((draw.Rect{ .x = x - 1, .y = y - 14, .w = w + 2, .h = 28 }).cover(canvas.scale, 0));
    const s = f.words.items;
    const at = width(app, style, s[0..f.caret]);
    const left = x - @max(0, at - w + 4);
    const r = f.range();
    if (on and r[0] != r[1]) {
        const a = left + width(app, style, s[0..r[0]]);
        canvas.box(.{ .x = a, .y = y - 10, .w = left + width(app, style, s[0..r[1]]) - a, .h = 20 }, .{ .radius = 3, .fill = look.sun.withAlpha(0.28) });
    }
    write(app, canvas, style, left, y, look.paper, s, null);
    if (on and r[0] == r[1]) caret(canvas, left + at + 0.5, y);
}

fn caret(canvas: *draw.Canvas, x: f32, y: f32) void {
    const k = canvas.scale.factor();
    const x0: i32 = @trunc(@round(x * k));
    canvas.fillRect(.{ .x0 = x0, .y0 = @trunc(@round((y - 9) * k)), .x1 = x0 + @as(i32, @trunc(@max(1, @round(1.5 * k)))), .y1 = @trunc(@round((y + 9) * k)) }, look.sun);
}

fn bar(app: *App, canvas: *draw.Canvas) void {
    const y = bar_h / 2;
    const over = if (app.menu == null) if (app.pointer) |p| barAt(app, p) else null else null;
    // The circle, as in the taskbar: places.
    const lit = over != null and over.? == .places;
    canvas.box(.{ .x = 13, .y = y - 7, .w = 14, .h = 14 }, .{ .radius = 7, .exponent = draw.canvas.circle_exponent, .border = .{ .width = 2, .color = if (lit) look.sun else look.quiet } });
    if (app.editing == .path) return field(app, canvas, &app.field, true, name_style, 40, y, app.size[0] - 40 - pad);

    var buf: [24]Crumb = undefined;
    const all = crumbs(app, &buf);
    for (all, 0..) |c, i| {
        const last = i + 1 == all.len;
        const on = over != null and over.? == .crumb and over.?.crumb == c.end;
        write(app, canvas, name_style, c.x, y, if (on) look.sun else if (last) look.paper else look.quiet, c.words, c.w + 1);
        if (!last) canvas.stroke(.{ .x = c.x + c.w + 4, .y = y - 5, .w = 6, .h = 12 }, .{ 6, 12 }, &.{ .{ 4.5, 1.5 }, .{ 1.5, 10.5 } }, &.{2}, false, 1.2, look.faint.withAlpha(0.8));
    }
    if (app.find.items.len > 0) {
        const c = all[all.len - 1];
        const x = c.x + c.w + gap + 2;
        const w = width(app, name_style, app.find.items);
        write(app, canvas, name_style, x, y, look.sun, app.find.items, null);
        caret(canvas, x + w + 1.5, y);
    }
    if (newWidth(app) > 0) write(app, canvas, small, app.size[0] - pad - 4 - sortWidth(app) - newWidth(app), y, if (over != null and over.? == .new_folder) look.sun else look.quiet, new_words, null);
    write(app, canvas, small, app.size[0] - pad - 4 - sortWidth(app), y, if (over != null and over.? == .sort) look.sun else look.faint, sortWord(app), null);
}

// ── The rows ──

pub fn thumb(app: *const App) ?struct { y: f32, h: f32 } {
    const room = app.floor() - bar_h;
    const all = @as(f32, @floatFromInt(app.order.items.len)) * row_h + pad;
    if (all <= room) return null;
    const track = room - 6;
    const h = @max(28, track * room / all);
    const deep = @max(1, all - room);
    return .{ .y = bar_h + 3 + (track - h) * @min(1, app.top() / deep), .h = h };
}

fn iconOf(app: *App, i: *const list.Item, buf: *[256]u8) [4][]const u8 {
    if (i.folder) {
        if (!app.inTrash()) for (app.places) |p| if (std.mem.startsWith(u8, p.path, app.listing.path) and std.mem.eql(u8, fs.baseName(p.path), i.name) and std.mem.eql(u8, fs.parentPath(p.path) orelse "", app.listing.path)) {
            return .{ p.icon[0], "folder", "", "" };
        };
        return .{ "folder", "inode-directory", "", "" };
    }
    if (i.kind) |k| return app.types.iconNames(k, buf);
    if (i.runs) return .{ "application-x-executable", "text-x-script", "", "" };
    return .{ "text-x-generic", "", "", "" };
}

fn drawIcon(app: *App, canvas: *draw.Canvas, names: []const []const u8, x: f32, y: f32, alpha: f32) void {
    const px: u32 = @trunc(@round(app_mod.icon_px * canvas.scale.factor()));
    const r: draw.Rect = .{ .x = x, .y = y, .w = app_mod.icon_px, .h = app_mod.icon_px };
    if (app.icons.get(names, px)) |image| return canvas.image(r, 0, 2, image, alpha);
    // No theme: a plain sheet, or a folder.
    const folder = std.mem.startsWith(u8, names[0], "folder");
    canvas.box(if (folder) .{ .x = x + 2, .y = y + 5, .w = 18, .h = 13 } else .{ .x = x + 5, .y = y + 3, .w = 12, .h = 16 }, .{ .radius = 2, .fill = (if (folder) look.sun else look.quiet).withAlpha(0.8 * alpha) });
}

fn rows(app: *App, canvas: *draw.Canvas, now: u64) void {
    const keep = canvas.clip;
    defer canvas.clip = keep;
    canvas.clip = canvas.bounds((draw.Rect{ .x = 0, .y = bar_h, .w = app.size[0], .h = (if (app.strip() == .none) app.floor() else stripRect(app).y - 6) - bar_h }).cover(canvas.scale, 0));
    const n = app.order.items.len;
    if (n == 0) {
        const s = if (app.listing.err) |e| fs.say(e) else if (app.find.items.len > 0) "Nothing by that name here" else if (app.inTrash()) "The trash is empty" else "Nothing here yet";
        return write(app, canvas, name_style, (app.size[0] - width(app, name_style, s)) / 2, app.size[1] / 2, look.faint, s, null);
    }
    const top = app.top();
    const tm = trash_mod.localTime(@intCast(zui.os.sys.wallNs() / std.time.ns_per_s));
    const wide = app.size[0] > 460;
    const sized = app.size[0] > 340;
    const right = app.size[0] - pad - 6;
    const date_w: f32 = if (wide) 78 else 0;
    const size_w: f32 = if (sized) 66 else 0;
    var r: usize = @trunc(top / row_h);
    while (r < n) : (r += 1) {
        var y = @round(bar_h + @as(f32, @floatFromInt(r)) * row_h - top);
        if (y > app.size[1]) break;
        const i = app.item(r);
        // Rows open out from where the folder was clicked.
        var k: f32 = 1;
        const age = now -| app.enter.when;
        if (age < 320 * ms) {
            const far = @min(1, @abs(y + row_h / 2 - app.enter.y) / @max(app.size[1], 1));
            const late = far * 130;
            k = zui.ui.anim.easeOut(std.math.clamp((@as(f32, @floatFromInt(age)) / ms - late) / 150, 0, 1));
            y += (app.enter.y - y) * 0.05 * (1 - k);
        }
        const prev = r > 0 and app.item(r - 1).picked;
        const next = r + 1 < n and app.item(r + 1).picked;
        if (i.picked) {
            // Picked rows in a row are one shape.
            const plate: draw.Rect = .{ .x = 6, .y = y, .w = app.size[0] - 12, .h = row_h };
            const c = canvas.clip;
            canvas.clip = canvas.bounds(plate.cover(canvas.scale, 0).meet(c));
            canvas.box(.{ .x = plate.x, .y = if (prev) y - 12 else y, .w = plate.w, .h = row_h + @as(f32, if (prev) 12 else 0) + @as(f32, if (next) 12 else 0) }, .{ .radius = 7, .fill = draw.Color.white.withAlpha(0.105 * k) });
            canvas.clip = c;
        } else if (app.hover == r and app.sweep == null) canvas.box(.{ .x = 6, .y = y, .w = app.size[0] - 12, .h = row_h }, .{ .radius = 7, .fill = draw.Color.white.withAlpha(0.05 * k) });
        if (app.cursor == r and app.picked() > 1) canvas.fillRect((draw.Rect{ .x = 6, .y = y + 9, .w = 2, .h = 12 }).snap(canvas.scale), look.sun);

        const dim: f32 = if (app.isCut(i)) 0.45 else if (i.name[0] == '.') 0.7 else 1;
        var buf: [256]u8 = undefined;
        const names = iconOf(app, i, &buf);
        drawIcon(app, canvas, &names, 16, y + (row_h - app_mod.icon_px) / 2, k * dim);
        const mid = y + row_h / 2;
        const x: f32 = 46;
        const room = right - date_w - size_w - x - 10;
        if (app.editing == .name and app.cursor == r) {
            canvas.box(.{ .x = x - 7, .y = y + 2, .w = room + 12, .h = row_h - 4 }, .{ .radius = 6, .fill = look.ink.withAlpha(0.75), .border = .{ .width = 1, .color = look.sun.withAlpha(0.55) } });
            field(app, canvas, &app.field, true, name_style, x, mid, room);
        } else {
            write(app, canvas, name_style, x, mid, look.paper.withAlpha(k * dim), i.shown, room);
            if (i.link) {
                const w = @min(width(app, name_style, i.shown), room - 14);
                canvas.stroke(.{ .x = x + w + 6, .y = mid - 4, .w = 8, .h = 8 }, .{ 8, 8 }, &.{ .{ 1, 7 }, .{ 7, 1 }, .{ 2.5, 1 }, .{ 7, 1 }, .{ 7, 5.5 } }, &.{ 2, 5 }, false, 1.2, look.faint.withAlpha(k));
            }
        }
        var b: [32]u8 = undefined;
        if (sized and !i.folder) {
            const s = list.size(&b, i.size);
            write(app, canvas, small, right - date_w - width(app, small, s), mid, look.quiet.withAlpha(0.8 * k * dim), s, null);
        }
        if (wide and i.when > 0) {
            const t = if (i.ref != null) utc(i.when) else trash_mod.localTime(i.when);
            const s = list.date(&b, t, tm);
            write(app, canvas, small, right - width(app, small, s), mid, look.faint.withAlpha(k * dim), s, null);
        }
    }
    if (app.sweep) |from| if (app.pointer) |p| {
        const y = from[1] - top;
        const box = draw.Rect.fromCorners(@min(from[0], p[0]), @min(y, p[1]), @max(from[0], p[0]), @max(y, p[1]));
        if (box.h > 4) canvas.box(box, .{ .radius = 3, .fill = look.sun.withAlpha(0.07), .border = .{ .width = 1, .color = look.sun.withAlpha(0.4) } });
    };
    if (thumb(app)) |t| {
        const on = app.grab != null or if (app.pointer) |p| p[0] > app.size[0] - 14 else false;
        const w: f32 = if (on) 5 else 3;
        canvas.box(.{ .x = app.size[0] - 2 - w, .y = t.y, .w = w, .h = t.h }, .{ .radius = w / 2, .fill = draw.Color.white.withAlpha(if (on) 0.3 else 0.14) });
    }
}

/// The trash keeps local time as it was: read back as it stands.
fn utc(sec: i64) trash_mod.Tm {
    var tm = std.mem.zeroes(trash_mod.Tm);
    const e: std.time.epoch.EpochSeconds = .{ .secs = @intCast(@max(0, sec)) };
    const yd = e.getEpochDay().calculateYearDay();
    const md = yd.calculateMonthDay();
    tm.year = @as(c_int, yd.year) - 1900;
    tm.mon = @as(c_int, @intCast(@backingInt(md.month))) - 1;
    tm.mday = @as(c_int, md.day_index) + 1;
    tm.wday = @intCast(@mod(@divFloor(sec, 86400) + 4, 7));
    tm.hour = e.getDaySeconds().getHoursIntoDay();
    tm.min = e.getDaySeconds().getMinutesIntoHour();
    return tm;
}

// ── The strip ──

fn stripRect(app: *const App) draw.Rect {
    return .{ .x = 8, .y = app.floor() - app_mod.strip_h - 8, .w = app.size[0] - 16, .h = app_mod.strip_h };
}

pub fn stripAt(app: *const App, p: [2]f32) bool {
    return app.strip() != .none and stripRect(app).contains(p[0], p[1]);
}

const Word = struct { words: []const u8, act: app_mod.Act, x: f32 = 0, w: f32 = 0 };

/// The words in the strip that can be clicked, from the right.
fn stripWords(app: *const App, buf: *[4]Word) []Word {
    var n: usize = 0;
    switch (app.strip()) {
        .ask => for (app.ask.?.answers, 0..) |a, i| {
            buf[n] = .{ .words = a, .act = .{ .answer = @intCast(i) } };
            n += 1;
        },
        .busy => {
            buf[0] = .{ .words = "Stop", .act = .stop };
            n = 1;
        },
        .note => if (app.note_undo) {
            buf[0] = .{ .words = "Undo", .act = .undo };
            n = 1;
        },
        else => {},
    }
    const r = stripRect(app);
    var x = r.right() - 14;
    var i = n;
    while (i > 0) {
        i -= 1;
        buf[i].w = width(app, menu_style, buf[i].words);
        x -= buf[i].w;
        buf[i].x = x;
        x -= 20;
    }
    return buf[0..n];
}

pub fn stripAct(app: *const App, p: [2]f32) ?app_mod.Act {
    if (!stripAt(app, p)) return null;
    var buf: [4]Word = undefined;
    for (stripWords(app, &buf)) |w| if (p[0] >= w.x - 10 and p[0] < w.x + w.w + 10) return w.act;
    return null;
}

fn strip(app: *App, canvas: *draw.Canvas) void {
    const what = app.strip();
    if (what == .none) return;
    const r = stripRect(app);
    canvas.box(r, .{ .radius = 8, .fill = look.solid, .border = .{ .width = 1, .color = draw.Color.white.withAlpha(0.08) } });
    const mid = r.y + r.h / 2;
    var buf: [4]Word = undefined;
    const words = stripWords(app, &buf);
    var end = r.right() - 14;
    for (words, 0..) |w, i| {
        const on = if (app.pointer) |p| if (stripAct(app, p)) |a| std.meta.eql(a, w.act) else false else false;
        write(app, canvas, menu_style, w.x, mid, if (on) look.paper else if (i == 0) look.sun else look.quiet, w.words, null);
        end = @min(end, w.x - 16);
    }
    var b: [200]u8 = undefined;
    var size_buf: [32]u8 = undefined;
    const s: []const u8 = switch (what) {
        .ask => app.ask.?.words[0..app.ask.?.len],
        .note => app.note[0..app.note_len],
        .picked => blk: {
            var sum: u64 = 0;
            for (app.listing.items) |i| if (i.picked and !i.folder) {
                sum += i.size;
            };
            break :blk (if (sum > 0) std.fmt.bufPrint(&b, "{d} things, {s}", .{ app.picked(), list.size(&size_buf, sum) }) else std.fmt.bufPrint(&b, "{d} things", .{app.picked()})) catch "";
        },
        .busy => blk: {
            const now = app.worker.now() orelse break :blk "";
            if (now.total > 0) progress(canvas, r, @min(1, @as(f32, @floatFromInt(now.done)) / @as(f32, @floatFromInt(now.total))));
            const verb = switch (now.kind) {
                .copy => "Copying",
                .move => "Moving",
                .discard => "Into the trash",
                .erase => "Deleting",
                .restore => "Putting back",
                .undo => "Undoing",
                else => "Working",
            };
            if ((now.kind == .copy or now.kind == .move) and now.total > 0) {
                var two: [32]u8 = undefined;
                break :blk std.fmt.bufPrint(&b, "{s}   {s} of {s}", .{ verb, list.size(&size_buf, @min(now.done, now.total)), list.size(&two, now.total) }) catch verb;
            }
            break :blk verb;
        },
        .none => unreachable,
    };
    write(app, canvas, menu_style, r.x + 14, mid, look.paper, s, end - r.x - 14);
}

/// How far it is, in sunlit pixels that thin out towards the front.
fn progress(canvas: *draw.Canvas, r: draw.Rect, done: f32) void {
    const k = canvas.scale.factor();
    const cell: i32 = @trunc(@max(@round(2 * k), 1));
    const bayer = [4][4]f32{ .{ 0, 8, 2, 10 }, .{ 12, 4, 14, 6 }, .{ 3, 11, 1, 9 }, .{ 15, 7, 13, 5 } };
    const d = r.inset(1).snap(canvas.scale);
    const wide: f32 = @floatFromInt(d.width());
    const edge = wide * done;
    const keep = canvas.clip;
    defer canvas.clip = keep;
    canvas.clip = canvas.bounds(d);
    var iy: usize = 0;
    var y = d.y0;
    while (y < d.y1) : ({
        y += cell;
        iy += 1;
    }) {
        var ix: usize = 0;
        var x = d.x0 + 4;
        while (x < d.x1 - 4) : ({
            x += cell;
            ix += 1;
        }) {
            const at: f32 = @floatFromInt(x - d.x0);
            if (at > edge) break;
            const light = @min(1, (edge - at) / (60 * k)) * 0.62;
            if (light <= (bayer[iy & 3][ix & 3] + 0.5) / 16) continue;
            canvas.fillRect(.{ .x0 = x, .y0 = y, .x1 = x + cell, .y1 = @min(y + cell, d.y1) }, look.sun.withAlpha(0.2));
        }
    }
}

// ── The buttons, when an app asks for a file ──

pub const Foot = enum { accept, cancel, filter, name };
const FootAt = struct { accept: draw.Rect, cancel: draw.Rect, name: draw.Rect };

fn footRects(app: *const App) FootAt {
    const c = &app.choosing.?;
    const y = app.floor() + 8;
    const h = app_mod.foot_h - 18;
    const w = @round(width(app, menu_style, c.accept)) + 30;
    const accept: draw.Rect = .{ .x = app.size[0] - 10 - w, .y = y, .w = w, .h = h };
    const cw = @round(width(app, menu_style, "Cancel")) + 24;
    const cancel: draw.Rect = .{ .x = accept.x - 4 - cw, .y = y, .w = cw, .h = h };
    return .{ .accept = accept, .cancel = cancel, .name = .{ .x = 10, .y = y, .w = @max(40, cancel.x - 18), .h = h } };
}

pub fn footAt(app: *const App, p: [2]f32) ?Foot {
    const c = &(app.choosing orelse return null);
    if (p[1] < app.floor()) return null;
    const r = footRects(app);
    if (p[0] >= r.accept.x) return .accept;
    if (p[0] >= r.cancel.x) return .cancel;
    if (c.kind == .save) return if (p[0] < r.name.right()) .name else null;
    return if (c.filter < c.filters.len and !(c.kind == .folder or c.kind == .folders) and p[0] < r.name.right()) .filter else null;
}

const name_pad = 10;

/// Where in the name a click at `x` puts the caret.
pub fn nameCaret(app: *const App, x: f32) usize {
    const f = &app.choosing.?.name;
    const s = f.words.items;
    const r = footRects(app).name;
    const left = r.x + name_pad - @max(0, width(app, name_style, s[0..f.caret]) - (r.w - 2 * name_pad) + 4);
    var best: usize = 0;
    var near: f32 = std.math.inf(f32);
    var i: usize = 0;
    while (true) {
        const d = @abs(left + width(app, name_style, s[0..i]) - x);
        if (d < near) {
            near = d;
            best = i;
        }
        if (i >= s.len) return best;
        i += 1;
        while (i < s.len and s[i] & 0xc0 == 0x80) i += 1;
    }
}

fn foot(app: *App, canvas: *draw.Canvas) void {
    const c = &(app.choosing orelse return);
    const r = footRects(app);
    const mid = r.accept.y + r.accept.h / 2;
    canvas.fillRect((draw.Rect{ .x = 0, .y = app.floor(), .w = app.size[0], .h = 1 }).snap(canvas.scale), draw.Color.white.withAlpha(0.07));
    const over = if (app.menu == null) if (app.pointer) |p| footAt(app, p) else null else null;
    const ready = switch (c.kind) {
        .save => std.mem.trim(u8, c.name.words.items, " ").len > 0,
        .folder, .folders => true,
        else => app.picked() > 0,
    };
    canvas.box(r.accept, .{ .radius = 7, .fill = look.sun.withAlpha(if (!ready) 0.06 else if (over == .accept) 0.3 else 0.18) });
    write(app, canvas, menu_style, r.accept.x + 15, mid, look.sun.withAlpha(if (ready) 1 else 0.45), c.accept, null);
    if (over == .cancel) canvas.box(r.cancel, .{ .radius = 7, .fill = draw.Color.white.withAlpha(0.06) });
    write(app, canvas, menu_style, r.cancel.x + 12, mid, look.quiet, "Cancel", null);
    if (c.kind == .save) {
        canvas.box(r.name, .{ .radius = 7, .fill = look.ink.withAlpha(0.6), .border = .{ .width = 1, .color = if (c.typing) look.sun.withAlpha(0.5) else draw.Color.white.withAlpha(0.1) } });
        field(app, canvas, &c.name, c.typing, name_style, r.name.x + name_pad, mid, r.name.w - 2 * name_pad);
    } else if (c.kind == .folder or c.kind == .folders) {
        const n = app.picked();
        var buf: [64]u8 = undefined;
        const s = if (n == 1) blk: {
            for (app.listing.items) |i| if (i.picked) break :blk i.shown;
            break :blk "";
        } else if (n > 1) std.fmt.bufPrint(&buf, "{d} folders", .{n}) catch "" else "This folder";
        write(app, canvas, menu_style, 16, mid, look.quiet, s, r.name.w - 10);
    } else if (c.filter < c.filters.len) {
        write(app, canvas, menu_style, 16, mid, if (over == .filter) look.sun else look.quiet, c.filters[c.filter].name, r.name.w - 10);
    }
}

// ── The menu ──

fn menu(app: *App, canvas: *draw.Canvas, now: u64) void {
    const m = &(app.menu orelse return);
    const t = zui.ui.anim.easeOut(std.math.clamp(@as(f32, @floatFromInt(now -| m.when)) / (150 * ms), 0, 1));
    // It grows out of the spot that was clicked.
    const full: draw.Rect = .{ .x = m.at[0], .y = m.at[1], .w = m.size[0], .h = m.size[1] };
    const fx = std.math.clamp(m.from[0], full.x, full.right());
    const fy = std.math.clamp(m.from[1], full.y, full.bottom());
    const s = 0.35 + 0.65 * t;
    const r: draw.Rect = .{ .x = fx + (full.x - fx) * s, .y = fy + (full.y - fy) * s, .w = full.w * s, .h = full.h * s };
    canvas.shadow(r, 9, draw.canvas.g2_exponent, .{ .blur = 22, .dy = 6, .color = draw.Color.black.withAlpha(0.35 * t) });
    canvas.box(r, .{ .radius = 9, .fill = look.solid.withAlpha(0.97 * t), .border = .{ .width = 1, .color = draw.Color.white.withAlpha(0.09 * t) } });
    const keep = canvas.clip;
    defer canvas.clip = keep;
    canvas.clip = canvas.bounds(r.cover(canvas.scale, 0));
    var y = full.y + 5;
    for (m.lines, 0..) |l, i| {
        if (l.gap) {
            canvas.fillRect((draw.Rect{ .x = full.x + 12, .y = y + 4, .w = full.w - 24, .h = 1 }).snap(canvas.scale), draw.Color.white.withAlpha(0.08 * t));
            y += 9;
        }
        const on = m.hover == i;
        if (on) canvas.box(.{ .x = full.x + 5, .y = y, .w = full.w - 10, .h = app_mod.menu_row }, .{ .radius = 6, .fill = draw.Color.white.withAlpha(0.09) });
        const mid = y + app_mod.menu_row / 2;
        var x = full.x + 15;
        if (l.icon.len > 0) {
            drawIcon(app, canvas, l.icon, x - 3, mid - app_mod.icon_px / 2, t);
            x += 28;
        }
        const hint_w = if (l.hint.len > 0) width(app, hint_style, l.hint) else 0;
        write(app, canvas, menu_style, x, mid, look.paper.withAlpha(t), l.words, full.right() - 14 - hint_w - x);
        if (l.hint.len > 0) write(app, canvas, hint_style, full.right() - 15 - hint_w, mid, look.faint.withAlpha(t), l.hint, null);
        if (l.on) canvas.fillRect((draw.Rect{ .x = full.right() - 20, .y = mid - 3, .w = 6, .h = 6 }).snap(canvas.scale), look.sun.withAlpha(t));
        y += app_mod.menu_row;
    }
}

pub fn paint(app: *App, canvas: *draw.Canvas, now: u64) void {
    canvas.clear(canvas.whole(), look.glass);
    rows(app, canvas, now);
    bar(app, canvas);
    strip(app, canvas);
    foot(app, canvas);
    menu(app, canvas, now);
}
