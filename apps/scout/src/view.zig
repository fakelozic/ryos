//! The card: a field to type in, and below it what was found.

const std = @import("std");
const zui = @import("zui");
const look = @import("look.zig");
const shape = @import("shared").shape;
const glow = @import("glow.zig");
const words = @import("words.zig");
const app_mod = @import("app.zig");
const engine = @import("engine.zig");

const Ui = zui.Ui;
const Rect = zui.draw.Rect;
const Pal = look.Pal;
const App = app_mod.App;
const put = look.put;
const style = look.style;
const shown = app_mod.shown;

const head = 62;
pub const step = 47;
const row = 44;
const foot = 46;
/// Of the card alone. It never changes, so nothing jumps while you type.
pub const size: [2]u32 = .{ 660, head + 6 + shown * step + 3 + foot };
/// Room round it for its shadow.
pub const margin = 40;
/// The corner every window of RyOS has.
const radius = shape.window;
const exponent = shape.curve;
const icon = 28;
const typed_size = 20;
/// Where what is typed starts, and names below it.
const left = 56;

/// Whether the pointer is where words go.
pub fn isField(x: f32, y: f32, floats: bool) bool {
    const m: f32 = if (floats) margin else 0;
    return x >= m + left and x < m + size[0] and y >= m and y < m + head;
}

pub fn view(ui: *Ui, app: *App) void {
    const pal: Pal = .of(!app.desk.dark, .of(.blue, if (app.desk.colors) |c| .from(c) else null, app.desk.dark));
    const all: [2]f32 = .{ @floatFromInt(ui.info.size[0]), @floatFromInt(ui.info.size[1]) };
    if (app.icons) |i| i.frame();
    ui.column(.{});
    defer ui.end();
    _ = ui.place(all[0], all[1]);
    const m: f32 = if (app.floats) margin else 0;
    const r: Rect = .{ .x = m, .y = m, .w = all[0] - 2 * m, .h = all[1] - 2 * m };
    const round: f32 = if (app.floats) radius else 0;
    look.element(ui, "card");
    ui.list.box(r, .{ .radius = round, .exponent = exponent, .fill = pal.bg }, if (app.floats) .{ .dy = 12, .blur = 34, .color = zui.draw.Color.black.withAlpha(if (pal.light) 0.26 else 0.55) } else null) catch |e| ui.fail(e);
    picture(ui, app, &pal, .{ .x = r.x, .y = r.bottom() - 74, .w = r.w, .h = 74 }, round);
    look.element(ui, "frame");
    look.box(ui, r, .{ .radius = round, .exponent = exponent, .fill = pal.bg.withAlpha(0), .border = .{ .width = if (app.floats) 1 else 0, .color = pal.track } });

    const top: Rect = .{ .x = r.x, .y = r.y, .w = r.w, .h = head };
    typing(ui, app, &pal, top);
    look.element(ui, "line");
    look.hair(ui, r.x + 1, top.bottom(), r.w - 2, pal.hair);
    const list: Rect = .{ .x = r.x, .y = top.bottom() + 6, .w = r.w, .h = shown * step };
    if (app.rows.len > 0) rows(ui, app, &pal, list) else nothing(ui, app, &pal, list);
    footer(ui, app, &pal, .{ .x = r.x, .y = r.bottom() - foot, .w = r.w, .h = foot });
}

fn typing(ui: *Ui, app: *App, pal: *const Pal, r: Rect) void {
    const f = &app.field;
    const s = style(.text, typed_size);
    const room: Rect = .{ .x = r.x + left, .y = r.y, .w = r.w - left - 22, .h = r.h };
    const text = f.text();
    const at = look.wide(ui, s, text[0..f.caret]);
    // The caret stays in sight.
    const x = room.x - @max(0, at - room.w + 3);
    const h = ui.handle("field", r);
    while (ui.dragged(h)) |d| if (d.phase == .grab or d.phase == .move) {
        place(ui, s, f, d.x - x, d.phase == .move);
        ui.refresh();
    };
    const mid = r.y + r.h / 2 + 1;
    look.element(ui, "field");
    look.symbol(ui, .search, r.x + 22, mid, 20, pal.sub);
    ui.list.pushClip(room) catch |e| ui.fail(e);
    defer ui.list.popClip() catch |e| ui.fail(e);
    const p = f.range();
    if (p[0] != p[1]) {
        const a = look.wide(ui, s, text[0..p[0]]);
        look.box(ui, .{ .x = x + a, .y = mid - 14, .w = look.wide(ui, s, text[0..p[1]]) - a, .h = 28 }, .{ .radius = 4, .fill = pal.cool.withAlpha(0.35) });
    }
    _ = if (text.len == 0) put(ui, s, if (app.desk.colors != null) "Search apps, files, settings and copied text" else "Search apps, files and folders", x + 3, mid, .left, room.w - 3, pal.dim) else put(ui, s, text, x, mid, .left, null, pal.ink);
    if (f.caret == f.mark) look.box(ui, .{ .x = look.onPixel(ui.info.scale, x + at), .y = mid - 12, .w = 2 * look.thin(ui), .h = 24 }, .{ .fill = pal.hot });
}

/// Puts the caret where `x` means: between two letters, never inside one.
fn place(ui: *Ui, s: zui.text.Style, f: *zui.Field, x: f32, select: bool) void {
    const text = f.text();
    var before: f32 = 0;
    f.place(0, select);
    while (f.caret < text.len) {
        const at = f.caret;
        f.move(.on, .letter, select);
        const after = look.wide(ui, s, text[0..f.caret]);
        if (x < (before + after) / 2) return f.place(at, select);
        before = after;
    }
}

fn rows(ui: *Ui, app: *App, pal: *const Pal, r: Rect) void {
    const at = ui.animate(&app.slide, @floatFromInt(app.first));
    look.element(ui, "rows");
    ui.list.pushClip(.{ .x = r.x, .y = r.y - 1, .w = r.w, .h = r.h }) catch |e| ui.fail(e);
    defer ui.list.popClip() catch |e| ui.fail(e);
    const from: usize = @floor(@max(0, at));
    for (app.rows, 0..) |*w, i| {
        if (i < from or i > from + shown) continue;
        one(ui, app, pal, w, i, .{ .x = r.x + 8, .y = r.y + (@as(f32, @floatFromInt(i)) - at) * step, .w = r.w - 16, .h = row });
    }
}

fn one(ui: *Ui, app: *App, pal: *const Pal, w: *const engine.Row, i: usize, r: Rect) void {
    const h = look.handleN(ui, "row", i, r);
    // Other rows may have come between the press and the release: then nothing was meant.
    while (ui.dragged(h)) |d| {
        if (d.phase == .grab) app.pressed = app.turn;
        if (d.phase == .release and app.pressed == app.turn and r.contains(d.x, d.y)) app.clicked(i, .open);
        ui.refresh();
    }
    look.elementN(ui, "row", i);
    const picked = i == app.pick;
    const lit = h.hovered or h.held;
    if (picked or lit) look.box(ui, r, .{ .radius = 7, .exponent = exponent, .fill = if (h.held) pal.track.withAlpha(0.6) else if (picked) pal.elev.withAlpha(0.92) else pal.fade });
    const mid = r.y + r.h / 2;
    drawIcon(ui, app, pal, w, .{ .x = r.x + 12, .y = mid - icon / 2, .w = icon, .h = icon });

    const x = r.x + left - 8;
    var end = r.right() - 14;
    var b: [32]u8 = undefined;
    const kind = switch (w.kind) {
        .app => "App",
        .folder => "Folder",
        .thing => "",
        .copied => "Copied",
        .file => words.day(w.time, app.now, &b),
    };
    end -= put(ui, style(.text, 12.5), kind, end, mid, .right, 120, pal.sub) + 18;
    var name: [600]u8 = undefined;
    const t = words.readable(w.title, &name);
    if (w.kind == .app) return title(ui, app, pal, t, x, mid, end - x, picked);
    title(ui, app, pal, t, x, mid - 9, end - x, picked);
    var p: [4200]u8 = undefined;
    var q: [4200]u8 = undefined;
    const where = switch (w.kind) {
        .thing => w.place,
        .copied => words.day(w.time, app.now, &b),
        else => words.folderOf(w.path, app.home, &p),
    };
    _ = put(ui, style(.text, 12), words.readable(where, &q), x, mid + 9.5, .left, end - x, pal.sub);
}

/// A name, what was typed in it brighter.
fn title(ui: *Ui, app: *App, pal: *const Pal, t: []const u8, x: f32, mid: f32, room: f32, picked: bool) void {
    const s = style(.medium, 14);
    const typed = app.found_for.slice();
    const quiet = if (picked) pal.ink else pal.txt;
    if (typed.len == 0 or look.wide(ui, s, t) > room) {
        _ = put(ui, s, t, x, mid, .left, room, quiet);
        return;
    }
    var i: usize = 0;
    while (i < t.len) {
        const f = words.found(t, typed, i) orelse .{ t.len, t.len };
        if (f[0] > i) part(ui, s, t, i, f[0], x, mid, quiet);
        if (f[1] > f[0]) part(ui, s, t, f[0], f[1], x, mid, pal.hot);
        i = f[1];
    }
}
/// `t[from..to]`, where it is in the whole line.
fn part(ui: *Ui, s: zui.text.Style, t: []const u8, from: usize, to: usize, x: f32, mid: f32, c: zui.draw.Color) void {
    _ = zui.text.render.addText(&ui.list, ui.fonts, s, look.onPixel(ui.info.scale, x) + look.wide(ui, s, t[0..from]), mid - ui.fonts.get(s.face).lineHeight(s.size) / 2, c, t[from..to], null) catch |e| ui.fail(e);
}

fn drawIcon(ui: *Ui, app: *App, pal: *const Pal, w: *const engine.Row, r: Rect) void {
    const px: u32 = @intFromFloat(@round(icon * ui.info.scale.factor()));
    if (w.kind != .copied) if (app.icons) |icons| switch (icons.get(switch (w.kind) {
        .app, .thing, .copied => .app,
        .folder => .folder,
        .file => .file,
    }, if (w.kind == .app or w.kind == .thing) w.icon else w.title, px)) {
        // It comes with one of the next pictures.
        .coming => return,
        .none => {},
        .image => |image| {
            const side = @as(f32, @floatFromInt(px)) / ui.info.scale.factor();
            return ui.list.image(.{ .rect = .{ .x = look.onPixel(ui.info.scale, r.x), .y = look.onPixel(ui.info.scale, r.y), .w = side, .h = side }, .image = image }) catch |e| ui.fail(e);
        },
    };
    look.symbol(ui, switch (w.kind) {
        .app, .thing => .app,
        .folder => .folder,
        .file => .file,
        .copied => .copied,
    }, r.x + 3, r.y + r.h / 2, 22, pal.sub);
}

fn nothing(ui: *Ui, app: *App, pal: *const Pal, r: Rect) void {
    look.element(ui, "nothing");
    const big, const small = switch (app.state) {
        .broken => .{ "Search is unavailable", "Check that scout-engine is installed next to scout." },
        else => blk: {
            // Nobody has answered yet; that takes a moment, and words would only flash by.
            if (!app.heard) return;
            if (app.found_for.len == 0) break :blk .{ "Open an item to see it here next time.", "" };
            // The names are only being read: the line below says so.
            if (app.state == .first_time) return;
            break :blk .{ "No matches", "Try a shorter name or check the spelling." };
        },
    };
    const mid = r.y + 118;
    _ = put(ui, style(.medium, 15), big, r.x + r.w / 2, mid, .middle, r.w - 60, pal.txt);
    _ = put(ui, style(.text, 13), small, r.x + r.w / 2, mid + 25, .middle, r.w - 60, pal.sub);
}

fn footer(ui: *Ui, app: *App, pal: *const Pal, r: Rect) void {
    look.element(ui, "footer");
    const mid = r.y + r.h / 2 - 1;
    const s = style(.text, 12);
    var x = r.x + 20;
    if (app.said.len > 0) {
        _ = put(ui, style(.medium, 12), app.said, x, mid, .left, r.w - 40, pal.bad);
        return;
    }
    if (app.state == .first_time) {
        _ = put(ui, s, "Indexing file names for the first time\u{2026}", x, mid, .left, r.w - 40, pal.txt);
        return;
    }
    if (app.rows.len == 0) return;
    const kind = if (app.pick < app.rows.len) app.rows[app.pick].kind else .file;
    const app_row = kind != .file and kind != .folder;
    for ([_][2][]const u8{ .{ "Enter", if (kind == .copied) "Paste" else "Open" }, .{ "Ctrl Enter", "Show in folder" }, .{ "Esc", "Close" } }) |k| {
        if (app_row and k[1].len > 5) continue;
        x += put(ui, style(.medium, 12), k[0], x, mid, .left, null, pal.txt) + 6;
        x += put(ui, s, k[1], x, mid, .left, null, pal.sub) + 20;
    }
}

fn picture(ui: *Ui, app: *App, pal: *const Pal, r: Rect, round: f32) void {
    const scale = ui.info.scale;
    const d = r.snap(scale);
    var pic: glow.Picture = .{ .width = d.width(), .height = d.height(), .scale = scale.factor(), .light = pal.light, .tint = pal.tint, .steps = 48, .side = 0, .full = true, .base = 0, .top = 24, .line = false };
    // It rises on the right, where no words are.
    for (0..48) |i| {
        const t = (@as(f32, @floatFromInt(i)) + 0.5) / 48;
        const up = std.math.clamp((t - 0.52) / 0.36, 0, 1);
        const soft = up * up * (3 - 2 * up);
        pic.all[i] = soft * (0.62 + 0.10 * @sin(t * 9.5));
        pic.one[i] = soft * @max(0, 0.36 * @sin(t * 6.0 - 3.2));
    }
    const now = std.hash.Wyhash.hash(1, std.mem.asBytes(&[_]u32{ pic.width, pic.height, scale.per120, @intFromBool(pic.light) })) | 1;
    if (now != app.painted) {
        app.painter.paint(&pic) catch return;
        app.painted = now;
    }
    look.element(ui, "picture");
    ui.list.image(.{ .rect = r, .radius = round, .exponent = exponent, .image = .{ .pixels = app.painter.pixels, .width = pic.width, .height = pic.height, .id = now } }) catch |e| ui.fail(e);
}
