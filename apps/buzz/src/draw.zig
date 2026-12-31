//! How the file manager looks. The boxes come from layout.zig; every button in the window is in
//! one list (`buttons`), which is drawn and clicked alike.

const std = @import("std");
const zui = @import("zui");
const Logo = @import("shared").logo.Logo;
const window_buttons = zui.ui.window_buttons;
const app_mod = @import("app.zig");
const fs = @import("shared").fs;
const drag_mod = @import("drag.zig");
const layout_mod = @import("layout.zig");
const list = @import("list.zig");
const phones = @import("phones.zig");
const look = @import("look.zig");
const renames = @import("renames.zig");
const Renames = renames.Renames;
const shrink = @import("shrink.zig");
const symbols = @import("shared").signs;
const trash_mod = @import("shared").trash;
const light = @import("shared").light;
const transfers = @import("transfers.zig");
const jobs_mod = @import("jobs.zig");

const App = app_mod.App;
const Sheet = @import("scene.zig").Sheet;
const Act = app_mod.Act;
const Field = zui.Field;
const Layout = layout_mod.Layout;
const Image = zui.draw.canvas.Image;
const Symbol = symbols.Name;
const draw = zui.draw;
const glow = draw.glow;
const text = zui.text;
const Color = draw.Color;
const Rect = draw.Rect;
const ms = std.time.ns_per_ms;

/// The faces, in the order they are loaded: the desktop's font at the design's weights, and its
/// monospace one for sizes, paths and the insides of files.
pub const roles = [_]text.desktop.Role{ .{ .weight = 430 }, .{ .weight = 450 }, .{ .weight = 490 }, .{ .weight = 560 }, .{ .kind = .mono } };
const plain = 0;
const nav = 1;
const medium = 2;
const strong = 3;
const mono = 4;

/// Boxes inside the window have plain round corners, as the design's.
const round = draw.canvas.circle_exponent;

fn width(app: *const App, style: text.Style, s: []const u8) f32 {
    return text.measure(app.fonts, style, s);
}

/// What is needed to draw anywhere in the window.
const Pen = struct {
    app: *App,
    sheet: *Sheet,
    c: *const look.Palette,
    l: *const Layout,

    /// Writes `s` with its middle at `y`; returns how wide it is.
    fn write(p: Pen, style: text.Style, x: f32, y: f32, color: Color, s: []const u8, room: ?f32) f32 {
        return p.sheet.write(p.app.fonts, style, x, y - p.app.fonts.get(style.face).lineHeight(style.size) / 2, color, s, room);
    }
    /// The same, ending at `right`.
    fn writeEnd(p: Pen, style: text.Style, right: f32, y: f32, color: Color, s: []const u8) void {
        _ = p.write(style, right - width(p.app, style, s), y, color, s, null);
    }
    fn fill(p: Pen, r: Rect, color: Color) void {
        p.sheet.pixels(r.snap(p.sheet.scale), color);
    }
    /// A line along one side of `r`, one logical pixel thick less what is over a whole one: at 1.5×
    /// two lines would otherwise come out one pixel and two.
    fn line(p: Pen, r: Rect, on: enum { left, right, top, bottom }, color: Color) void {
        const thick: i32 = @trunc(@max(1, p.sheet.scale.factor()));
        var d = r.snap(p.sheet.scale);
        switch (on) {
            .left => d.x1 = d.x0 + thick,
            .right => d.x0 = d.x1 - thick,
            .top => d.y1 = d.y0 + thick,
            .bottom => d.y0 = d.y1 - thick,
        }
        p.sheet.pixels(d, color);
    }
    /// Where what is dragged would go.
    fn target(p: Pen, r: Rect, radius: f32) void {
        p.sheet.box(r, .{ .radius = radius, .exponent = round, .fill = p.c.picked, .border = .{ .width = 1, .color = p.c.hot.withAlpha(0.75) } });
    }
    fn plate(p: Pen, r: Rect, radius: f32, color: Color) void {
        p.sheet.box(r, .{ .radius = radius, .exponent = round, .fill = color });
    }
    /// The line in front of what is picked, or shown.
    fn mark(p: Pen, r: Rect) void {
        p.plate(.{ .x = r.x, .y = r.y + r.h * 0.21, .w = 2, .h = r.h * 0.58 }, 1, p.c.hot);
    }
    /// A symbol `size` wide with its middle in the middle of `r`.
    fn symbol(p: Pen, n: Symbol, r: Rect, size: f32, color: Color) void {
        const l = p.sheet.list orelse return;
        symbols.add(l, n, .{ .x = r.x + (r.w - size) / 2, .y = r.y + (r.h - size) / 2, .w = size, .h = size }, color, p.sheet.scale.factor()) catch {
            p.sheet.short = true;
        };
    }
    /// The box of `w` × `h` whole pixels at `x`, `y`, so that an image that size is copied, not
    /// made again.
    fn exact(p: Pen, x: f32, y: f32, w: u32, h: u32) Rect {
        const s = p.sheet.scale;
        const k = s.factor();
        return .{ .x = s.snap(x) / k, .y = s.snap(y) / k, .w = @as(f32, @floatFromInt(w)) / k, .h = @as(f32, @floatFromInt(h)) / k };
    }
    fn px(p: Pen, logical: f32) u32 {
        return @trunc(@max(1, @round(logical * p.sheet.scale.factor())));
    }
};

// ── Buttons ──

/// How wide the slider's knob is.
pub const knob = 12;

pub const Button = struct {
    r: Rect,
    act: Act,
    /// How it is drawn: in the bar, in the path, a place, a folder beside this one, a heading, in
    /// the bottom bar, a word there, a picture in the preview, one of the window's own, a tab and
    /// what closes it, how far the work is, or over the files.
    how: enum { over, tool, crumb, place, eject, beside, heading, small, word, accept, picture, slider, window, tab, close, jobs },
    symbol: ?Symbol = null,
    size: f32 = 16,
    words: []const u8 = "",
    /// Can't be used now.
    off: bool = false,
    /// Shown, switched on, sorted by, or the first of the answers.
    on: bool = false,
    /// Only what is in here shows.
    in: ?Rect = null,
    /// So much of its row belongs to another button after it.
    tail: f32 = 0,
};

pub const Buttons = struct {
    buf: [240]Button = undefined,
    n: usize = 0,

    fn add(b: *Buttons, button: Button) void {
        if (b.n == b.buf.len) return;
        b.buf[b.n] = button;
        b.n += 1;
    }
    pub fn all(b: *const Buttons) []const Button {
        return b.buf[0..b.n];
    }
};

/// Every button of the window.
pub fn buttons(app: *const App, l: *const Layout, out: *Buttons) void {
    barButtons(app, l, out);
    sideButtons(app, l, out);
    tabButtons(app, l, out);
    if (l.headings.h > 0) for (std.enums.values(list.Sort.Key)) |k| if (headingAt(app, l, k)) |r| {
        const s = app.sorted();
        out.add(.{ .r = r, .act = .{ .sort = k }, .how = .heading, .words = headingWords(app, l, k), .on = s.key == k, .size = 14, .symbol = if (s.key != k) null else if ((k == .name) == !s.back) .up else .down });
    };
    if (tiles(app, l)) |t| for (t.items[0..t.n], t.at[0..t.n]) |i, r| out.add(.{ .r = r, .act = .{ .pick = i }, .how = .picture, .in = l.info });
    footButtons(app, l, out);
    if (l.above) |r| out.add(.{ .r = r, .act = .empty, .how = .over, .words = "Empty trash", .symbol = .trash });
}

/// The button at `p`; only the large preview's own while that is open.
pub fn hit(app: *const App, p: [2]f32) ?Button {
    const l = app.layout();
    var b: Buttons = .{};
    if (app.unlock != null) unlockButtons(app, &b) else if (app.asksOnCard()) askButtons(app, &b) else if (app.many != null) manyButtons(app, &b) else if (app.peek) b.add(closeButton(app)) else if (inCard(app, p)) jobButtons(app, &b) else buttons(app, &l, &b);
    for (b.all()) |x| if (x.r.contains(p[0], p[1]) and (if (x.in) |in| in.contains(p[0], p[1]) else true)) return x;
    return null;
}

/// What is said beside a button that has only a symbol; null for one with words. The large preview
/// has nothing to explain.
pub fn tipOf(app: *const App, b: *const Button) ?app_mod.Said {
    if (app.covered()) return null;
    switch (b.how) {
        .tool, .slider, .eject => {},
        .small => if (b.words.len > 0) return null,
        // The house stands for its folder's name.
        .crumb => if (b.symbol == null) return null else if (b.act == .go) return .{ .words = b.words },
        else => return null,
    }
    return app.said(b.act);
}

/// Where the button for `act` is, for tests.
pub fn find(app: *const App, act: Act) ?Rect {
    const l = app.layout();
    var b: Buttons = .{};
    if (app.unlock != null) unlockButtons(app, &b) else if (app.asksOnCard()) askButtons(app, &b) else if (app.many != null) manyButtons(app, &b) else if (app.peek) b.add(closeButton(app)) else {
        jobButtons(app, &b);
        buttons(app, &l, &b);
    }
    for (b.all()) |x| if (if (act == .go) x.act == .go and std.mem.eql(u8, x.act.go, act.go) else std.meta.eql(x.act, act)) return x.r;
    return null;
}

fn paintButtons(p: Pen, all: []const Button) void {
    const app = p.app;
    for (all) |b| {
        p.sheet.part([4]u32{ @bitCast(b.r.x), @bitCast(b.r.y), @bitCast(b.r.w), @backingInt(b.how) });
        p.sheet.clip(b.in orelse .{ .w = app.size[0], .h = app.size[1] });
        defer p.sheet.unclip();
        const into = if (taker(app)) |at| at == .button and std.meta.eql(at.button, b.r) else false;
        const lit = into or !b.off and app.menu == null and app.hot != null and std.meta.eql(app.hot.?, b.r);
        const open = if (app.menu) |m| std.meta.eql(m.from, b.r) else false;
        paintButton(p, b, lit, open, into);
    }
}

/// The folder under what is dragged, if it can take it.
fn taker(app: *const App) ?drag_mod.Over.At {
    const d = &(app.drag orelse return null);
    const a = d.answer(app.mods.ctrl) orelse return null;
    return if (a == .yes) d.over.?.at else null;
}

fn paintButton(p: Pen, b: Button, lit_: bool, open: bool, into: bool) void {
    // A tab and its cross light up together, and so do a drive and what ejects it.
    const with: ?Rect = if (b.how == .tab) tabClose(b.r) else if (b.how == .place and b.tail > 0) ejectAt(b.r) else null;
    const lit = lit_ or with != null and p.app.menu == null and p.app.hot != null and std.meta.eql(p.app.hot.?, with.?);
    const c = p.c;
    const over: ?Color = if (open) c.button else if (lit) c.hover else null;
    const mid = b.r.y + b.r.h / 2;
    const dim: f32 = if (b.off) 0.34 else 1;
    switch (b.how) {
        .tool => {
            if (if (b.on) c.picked else over) |fill| p.plate(b.r.inset(layout_mod.plate), 4, fill);
            p.symbol(b.symbol.?, b.r, b.size, (if (b.on) c.hot else if (lit) c.ink else c.label).withAlpha(dim));
        },
        .window => {
            const which = b.act.win;
            if (p.sheet.list) |list_| window_buttons.draw(list_, which, p.l.window.at(which).?, .{ .ink = c.label, .lit = c.ink, .plate = c.hover, .active = p.app.window.active, .maximized = p.app.window.maximized, .over = if (lit) 1 else 0 }) catch {};
        },
        .crumb => {
            if (into) p.target(b.r.inset(layout_mod.plate), 4) else if (over) |fill| p.plate(b.r.inset(layout_mod.plate), 4, fill);
            if (b.symbol) |s| p.symbol(s, b.r, b.size, if (lit) c.ink else c.secondary) else _ = p.write(crumbStyle(p.l, b.on), b.r.x + crumbPad(p.l), mid, if (b.on or lit) c.ink else c.secondary, b.words, b.r.w - 2 * crumbPad(p.l) + 0.5);
            // The arrow to the next one.
            if (!b.on) p.symbol(.forward, .{ .x = b.r.right() + 1, .y = b.r.y, .w = 12, .h = b.r.h }, 12, c.faint.withAlpha(0.75));
        },
        .place => {
            var row = b.r;
            row.w += b.tail;
            if (into) p.target(rowPlate(row), 5) else if (if (b.on) c.picked else over) |fill| p.plate(rowPlate(row), 5, fill);
            if (b.on) p.mark(rowPlate(row));
            p.symbol(b.symbol.?, .{ .x = b.r.x + p.l.place_pad, .y = b.r.y, .w = b.size, .h = b.r.h }, b.size, (if (b.on or into) c.hot else c.secondary).withAlpha(@max(dim, 0.5)));
            const x = b.r.x + p.l.place_pad + b.size + p.l.place_gap;
            _ = p.write(.{ .face = if (b.on) strong else nav, .size = navSize(p.l) }, x, mid, (if (b.on or lit) c.ink else c.label).withAlpha(@max(dim, 0.5)), b.words, b.r.right() - (if (b.tail > 0) 2 else p.l.place_pad) - x);
        },
        .eject => {
            if (lit) p.plate(.{ .x = b.r.x, .y = mid - 11, .w = 22, .h = 22 }, 4, c.button);
            p.symbol(b.symbol.?, .{ .x = b.r.x, .y = b.r.y, .w = 22, .h = b.r.h }, b.size, if (lit) c.ink else c.secondary);
        },
        .beside => {
            const full = p.l.wide == .full;
            const pad: f32 = if (full) 7 else 5;
            const icon: f32 = if (full) 21 else 19;
            const title = b.symbol != null;
            if (into) p.target(rowPlate(b.r), 5) else if (if (b.on) c.picked else over) |fill| p.plate(rowPlate(b.r), 5, fill);
            if (b.on) p.mark(rowPlate(b.r));
            const box: Rect = .{ .x = b.r.x + pad, .y = mid - icon / 2, .w = icon, .h = icon };
            if (b.symbol) |s| p.symbol(s, box, icon, c.ink) else drawIcon(p, &.{ "folder", "inode-directory" }, box, 1);
            const x = box.right() + @as(f32, if (full) 8 else 6);
            var end = b.r.right() - pad;
            if (!title and p.l.over(.w655)) {
                end -= 13;
                p.symbol(.forward, .{ .x = end, .y = b.r.y, .w = 13, .h = b.r.h }, 13, if (b.on) c.hot else c.secondary);
                end -= 6;
            }
            _ = p.write(.{ .face = if (b.on or title) strong else plain, .size = if (full) 13.5 else 12.5 }, x, mid, if (b.on or title or lit) c.ink else c.label, b.words, end - x);
        },
        .heading => {
            if (over) |fill| p.plate(b.r, 5, fill);
            // Of two folders side by side, the one in hand says so.
            const name = p.l.split and b.act.sort == .name;
            if (name) p.mark(b.r.offset(-4, 0));
            const w = p.write(.{ .face = if (name) strong else medium, .size = 12 }, b.r.x + 5, mid, if (name) c.ink else if (b.on or lit) c.label else c.secondary, b.words, b.r.w - 9 - @as(f32, if (b.symbol != null) 20 else 0));
            if (b.symbol) |s| p.symbol(s, .{ .x = b.r.x + 5 + w + 6, .y = b.r.y, .w = 14, .h = b.r.h }, 14, c.hot);
        },
        .tab => {
            const all: Rect = .{ .x = b.r.x, .y = b.r.y, .w = b.r.w + if (b.words.len > 0) @as(f32, tab_close) else 0, .h = b.r.h };
            if (into) p.target(all.inset(layout_mod.plate), 5) else if (lit and !b.on) p.plate(all.inset(layout_mod.plate), 5, c.hover);
            const at = if (b.words.len > 0) b.r.x + tab_pad else b.r.x + (b.r.w - 16) / 2;
            const x = at + if (b.words.len > 0) @as(f32, 16 + 7) else 16;
            p.symbol(b.symbol.?, .{ .x = at, .y = b.r.y, .w = 16, .h = b.r.h }, 15, if (b.on or into) c.hot else c.secondary);
            const w = p.write(.{ .face = if (b.on) strong else nav, .size = 13 }, x, mid, if (b.on or lit) c.ink else c.label, b.words, b.r.right() - x);
            if (b.on) p.plate(.{ .x = at, .y = b.r.bottom() - 4, .w = x + w - at, .h = 2 }, 1, c.hot);
        },
        .close => {
            // Only while the pointer is at its tab.
            const tab: Rect = .{ .x = p.l.tabs.x, .y = b.r.y, .w = b.r.x - p.l.tabs.x, .h = b.r.h };
            const near = lit or if (p.app.hot) |h| h.y == tab.y and h.right() == b.r.x and p.app.menu == null else false;
            if (lit) p.plate(.{ .x = b.r.x, .y = mid - 10, .w = 20, .h = 20 }, 4, c.button);
            if (near) p.symbol(.close, .{ .x = b.r.x, .y = b.r.y, .w = 20, .h = b.r.h }, 13, if (lit) c.ink else c.label);
        },
        .small => {
            if (if (b.on) c.button else over) |fill| p.plate(b.r, 5, fill);
            const color = if (b.act == .paste) c.hot else if (b.on or lit) c.ink else c.label;
            if (b.words.len == 0) return p.symbol(b.symbol.?, b.r, b.size, color);
            const w = p.write(small, b.r.x + 6 + (if (b.how == .small and b.act == .sorting) b.size + 6 else 0), mid, color, b.words, b.r.w - 12 - b.size - 6);
            p.symbol(b.symbol.?, .{ .x = b.r.x + 6 + (if (b.act == .sorting) 0 else w + 6), .y = b.r.y, .w = b.size, .h = b.r.h }, b.size, color);
        },
        .over => {
            const radius = b.r.h / 2;
            p.sheet.card(b.r, .{ .radius = radius, .exponent = 2, .fill = if (lit) c.hot.mix(if (c.light) .black else .white, 0.12) else c.hot }, .{ .blur = 12, .dy = 3, .color = c.shadow.withAlpha(c.shadow.a * 0.7) });
            p.symbol(b.symbol.?, .{ .x = b.r.x + over_pad, .y = b.r.y, .w = 16, .h = b.r.h }, 16, c.hot_ink);
            _ = p.write(over_words, b.r.x + over_pad + 16 + 8, mid, c.hot_ink, b.words, null);
        },
        .word => {
            if (over) |fill| p.plate(b.r, 5, fill);
            _ = p.write(.{ .face = strong, .size = 12 }, b.r.x + word_pad, mid, if (b.on) c.hot else if (lit) c.ink else c.label, b.words, null);
        },
        .jobs => {
            if (if (b.on) c.button else over) |fill| p.plate(b.r, 5, fill);
            const t = &p.app.transfers;
            var x = b.r.x + 8;
            const part = t.part();
            if (jobDots(p.l) > 0) {
                dots(p, .{ .x = x, .y = mid - dot, .w = jobDots(p.l), .h = 2 * dot }, part orelse 0);
                x += jobDots(p.l) + 10;
            }
            var buf: [16]u8 = undefined;
            // The words after it stay where they are.
            if (part) |much| p.writeEnd(job_style, x + percent_w, mid, c.label, std.fmt.bufPrint(&buf, "{d} %", .{@as(u32, @trunc(much * 100))}) catch "");
            _ = p.write(.{ .face = strong, .size = 12 }, x + percent_w + 10, mid, if (lit or b.on) c.ink else c.hot, b.words, null);
        },
        .accept => {
            p.plate(b.r, 5, c.picked.withAlpha(if (b.off) 0.5 else 1));
            if (lit) p.plate(b.r, 5, c.hover);
            _ = p.write(.{ .face = strong, .size = 12 }, b.r.x + accept_pad, mid, c.hot_ink.withAlpha(if (b.off) 0.45 else 1), b.words, null);
        },
        .slider => {
            const on = lit or p.app.sliding != null;
            const part = @as(f32, @floatFromInt(p.app.stop(p.l.view))) / @as(f32, @floatFromInt(layout_mod.stopsOf(p.l.view).len - 1));
            const at = b.r.x + knob / 2 + (b.r.w - knob) * part;
            const track: Rect = .{ .x = b.r.x, .y = mid - 1.5, .w = b.r.w, .h = 3 };
            p.plate(track, 1.5, c.button);
            p.plate(.{ .x = track.x, .y = track.y, .w = at - track.x, .h = 3 }, 1.5, c.secondary.withAlpha(if (on) 0.9 else 0.6));
            p.plate(.{ .x = at - knob / 2, .y = mid - knob / 2, .w = knob, .h = knob }, knob / 2, if (on) c.ink else c.label);
        },
        .picture => {
            const i = &p.app.here.listing.items[b.act.pick];
            var buf: [std.os.linux.PATH_MAX]u8 = undefined;
            if (pathIn(p.app, &buf, i)) |path| if (p.app.extras.picture(i, path, unhurried(p, p.px(@max(b.r.w, b.r.h) * 1.5)))) |image| cover(p, image, b.r, 0, false) else p.fill(b.r, c.rail);
            if (lit) p.fill(b.r, c.canvas.withAlpha(0.15));
        },
    }
}

/// What is painted of a row: a little less than what can be clicked.
fn rowPlate(r: Rect) Rect {
    return .{ .x = r.x, .y = r.y + layout_mod.plate, .w = r.w, .h = r.h - 2 * layout_mod.plate };
}

// ── The bar ──

pub const Crumb = struct { words: []const u8, end: usize };
pub const max_crumbs = 24;
const house = 26;
const between = 14;

fn navSize(l: *const Layout) f32 {
    return switch (l.wide) {
        .full => 13.5,
        .w800, .w655 => 13,
        .w520 => 12,
        .w345 => 11.5,
    };
}
fn crumbStyle(l: *const Layout, last: bool) text.Style {
    return .{ .face = if (last) strong else nav, .size = navSize(l) };
}
/// From a crumb's edge to its word.
fn crumbPad(l: *const Layout) f32 {
    return if (l.over(.w520)) 7 else 5;
}

/// The folders on the way to this one, from home or from the disk it is on.
pub fn trail(app: *const App, buf: *[max_crumbs]Crumb) []Crumb {
    const path = app.here.listing.path;
    // Not one folder could be opened, not even "/".
    if (path.len == 0) return buf[0..0];
    var from: usize = 1;
    buf[0] = .{ .words = "Local Disk", .end = 1 };
    if (list.isVirtual(path)) {
        buf[0] = .{ .words = if (app.here.place) |p| app.places[p].name else "Trash", .end = path.len };
        return buf[0..1];
    }
    if (fs.isIn(path, app.home)) {
        buf[0] = .{ .words = "Home", .end = app.home.len };
        from = app.home.len + 1;
    } else for (app.places) |p| if (p.group == .disks and p.path.len > 1 and fs.isIn(path, p.path)) {
        buf[0] = .{ .words = p.name, .end = p.path.len };
        from = p.path.len + 1;
    };
    var n: usize = 1;
    while (from < path.len) {
        const end = std.mem.findScalarPos(u8, path, from, '/') orelse path.len;
        // Deeper than there is room for in here: the first after the root goes.
        if (n == buf.len) {
            std.mem.copyForwards(Crumb, buf[1 .. n - 1], buf[2..n]);
            n -= 1;
        }
        buf[n] = .{ .words = path[from..end], .end = end };
        n += 1;
        from = end + 1;
    }
    return buf[0..n];
}

fn barButtons(app: *const App, l: *const Layout, out: *Buttons) void {
    out.add(.{ .r = l.back, .act = .back, .how = .tool, .symbol = .back, .off = app.here.behind.items.len == 0 });
    if (l.forward) |r| out.add(.{ .r = r, .act = .forward, .how = .tool, .symbol = .forward, .off = app.here.ahead.items.len == 0 });
    if (l.up) |r| out.add(.{ .r = r, .act = .up, .how = .tool, .symbol = .up, .off = fs.parentPath(app.here.listing.path) == null and !list.isVirtual(app.here.listing.path) });
    out.add(.{ .r = l.toggle, .act = .panes, .how = .tool, .symbol = .sidebar, .on = app.here.alone });
    if (app.seeking()) {
        const r = pathBox(app, l);
        out.add(.{ .r = .{ .x = r.right() - 26, .y = r.y + 1, .w = 24, .h = 24 }, .act = .search, .how = .small, .symbol = .close, .size = 14 });
        const w = kindRoom(app, l);
        if (w > 0) out.add(.{ .r = .{ .x = r.right() - 28 - w, .y = r.y + 1, .w = w, .h = 24 }, .act = .kinds, .how = .small, .words = app.here.kind.words(), .symbol = .expand, .size = 12, .on = app.here.kind != .any });
    } else {
        if (app.editing != .path) crumbs(app, l, out);
        out.add(.{ .r = l.search, .act = .search, .how = .tool, .symbol = .search });
    }
    if (l.new_folder) |r| out.add(.{ .r = r, .act = .folder, .how = .tool, .symbol = .new_folder });
    if (l.word) |r| out.add(.{ .r = r, .act = .extract, .how = .word, .words = "Extract", .on = true });
    if (l.second) |r| out.add(.{ .r = r, .act = .split, .how = .tool, .symbol = .split, .on = app.other() != null });
    out.add(.{ .r = l.more, .act = .more, .how = .tool, .symbol = .more });
    for (std.enums.values(window_buttons.Button)) |which| if (l.window.reach(which)) |r| out.add(.{ .r = r, .act = .{ .win = which }, .how = .window });
}

/// The path or as much of it as fits: all; or its root, "…" for the folders left out, and the last
/// ones; or a house for the root as well.
fn crumbs(app: *const App, l: *const Layout, out: *Buttons) void {
    var buf: [max_crumbs]Crumb = undefined;
    const all = trail(app, &buf);
    var w: [max_crumbs]f32 = undefined;
    var sum: f32 = -between;
    for (all, w[0..all.len], 1..) |c, *x, n| {
        x.* = @min(220, width(app, crumbStyle(l, n == all.len), c.words) + 2 * crumbPad(l));
        sum += x.* + between;
    }
    const room = l.path.w;
    var skip: usize = 0;
    var small_root = false;
    if (sum > room and all.len > 1) for ([_]bool{ false, true }) |s| {
        small_root = s;
        const root = if (s) house else w[0];
        skip = 0;
        var rest = sum - w[0] + root;
        // Folders after the root go into the "…" one by one.
        while (rest > room and skip + 2 < all.len) {
            skip += 1;
            rest -= w[skip] + between;
            if (skip == 1) rest += house + between;
        }
        if (rest <= room) break;
    };
    var x = l.path.x;
    for (all, w[0..all.len], 0..) |c, cw, i| {
        if (i > 0 and i <= skip) {
            if (i > 1) continue;
            out.add(.{ .r = .{ .x = x, .y = l.path.y, .w = house, .h = l.path.h }, .act = .{ .fold = skip }, .how = .crumb, .symbol = .more });
            x += house + between;
            continue;
        }
        const last = i + 1 == all.len;
        const tiny = i == 0 and small_root and !last;
        // The last one gives way when even that is too much.
        const r: Rect = .{ .x = x, .y = l.path.y, .w = if (tiny) house else if (last) @max(0, @min(cw, l.path.right() - x)) else cw, .h = l.path.h };
        out.add(.{ .r = r, .act = .{ .go = app.here.listing.path[0..c.end] }, .how = .crumb, .words = c.words, .on = last, .symbol = if (!tiny) null else if (std.mem.eql(u8, c.words, "Home")) .home else .disk });
        x += r.w + between;
    }
}

/// The box a path or a search is typed in.
fn pathBox(app: *const App, l: *const Layout) Rect {
    const end = if (app.seeking() and app.editing != .path) l.search.right() else l.path.right();
    return .{ .x = l.path.x, .y = l.path.y + 2, .w = @max(0, end - l.path.x), .h = 26 };
}

fn bar(p: Pen) void {
    const app = p.app;
    const l = p.l;
    p.fill(l.bar, p.c.canvas);
    p.line(l.bar, .bottom, p.c.line);
    if (l.logo) |r| {
        if (app.logo == null) app.logo = Logo.init(app.gpa, @embedFile("logo.png")) catch null;
        if (app.logo) |*logo| if (p.sheet.list) |list_| logo.add(list_, p.sheet.scale, r.x, r.y, 1) catch {
            p.sheet.short = true;
        };
    }
    for ([_]?f32{ l.rule, l.tools_rule }) |maybe| if (maybe) |x| p.line(.{ .x = x, .y = 10, .w = 1, .h = 14 }, .left, p.c.edge);
    if (app.editing == .path or !app.seeking()) return;
    const r = pathBox(app, l);
    p.sheet.box(r, .{ .radius = 5, .exponent = round, .fill = p.c.canvas, .border = .{ .width = 1, .color = p.c.hot } });
    p.symbol(.search, .{ .x = r.x + 8, .y = r.y, .w = 14, .h = r.h }, 14, p.c.secondary);
    const f = finding(app, l).?;
    if (app.here.find.text().len > 0) return typed(p, f, true);
    const mid = r.y + r.h / 2;
    var buf: [300]u8 = undefined;
    var tb: [max_crumbs]Crumb = undefined;
    const t = trail(app, &tb);
    caret(p, f.x, mid);
    _ = p.write(f.style, f.x + 2, mid, p.c.secondary.withAlpha(0.8), std.fmt.bufPrint(&buf, "Search in {s}", .{t[t.len - 1].words}) catch "Search", f.w);
}

// ── Fields ──

/// A field being typed in: its box, and where its words are.
/// `off`: how far from the letter before it the caret stands.
pub const FieldAt = struct {
    field: *Field,
    box: Rect,
    x: f32,
    w: f32,
    style: text.Style,
    off: f32 = 0,
    /// Some of its letters stand for something, and are drawn as the words for it.
    tokens: bool = false,

    /// How wide `s`, a part of its words, is.
    fn wide(f: *const FieldAt, app: *const App, s: []const u8) f32 {
        if (!f.tokens) return width(app, f.style, s);
        var pieces: renames.Pieces = .{ .s = s };
        var w: f32 = 0;
        while (pieces.next()) |x| w += width(app, f.style, switch (x) {
            .words => |w_| w_,
            .token => |t| t.words(),
        });
        return w;
    }
};

/// The field `f` in `box`, its words `pad` from the sides.
fn inBox(f: *Field, box: Rect, pad: f32, style: text.Style) FieldAt {
    return .{ .field = f, .box = box, .x = box.x + pad, .w = box.w - 2 * pad, .style = style };
}

/// The name or the path being edited.
fn editing(app: *App, l: *const Layout) ?FieldAt {
    switch (app.editing) {
        .no => return null,
        .path => return inBox(&app.field, pathBox(app, l), 7, .{ .size = navSize(l) }),
        .name => {
            const r = l.item(app.here.cursor orelse return null).offset(0, -app.top());
            const n = l.nameIn(r);
            const style = nameStyle(l, false);
            if (l.view == .grid) return inBox(&app.field, .{ .x = r.x + 3, .y = n.y - 4, .w = r.w - 6, .h = 25 }, 6, style);
            const h = @min(l.usual_high - 10, r.h - 4);
            return inBox(&app.field, .{ .x = n.x - 7, .y = r.y + (r.h - h) / 2, .w = n.w + 7, .h = h }, 7, style);
        },
    }
}

/// How wide the button for the kind of files is, in the field for the search.
fn kindRoom(app: *const App, l: *const Layout) f32 {
    if (app.isVirtual() or pathBox(app, l).w < 260) return 0;
    return @ceil(width(app, small, app.here.kind.words())) + 12 + 6 + 12;
}

/// What is looked for, between its symbol and the ×.
fn finding(app: *App, l: *const Layout) ?FieldAt {
    if (app.editing == .path or !app.seeking()) return null;
    const r = pathBox(app, l);
    const end = app.here.find.caret == app.here.find.text().len;
    const kind = kindRoom(app, l);
    return .{ .field = &app.here.find, .box = .{ .x = r.x, .y = r.y, .w = r.w - 28 - kind, .h = r.h }, .x = r.x + 28, .w = r.w - 58 - kind, .style = .{ .size = navSize(l) }, .off = if (end) 1 else 0 };
}

/// The name to save under.
fn saveName(app: *App, l: *const Layout) ?FieldAt {
    const c = if (app.choosing) |*c| c else return null;
    if (c.kind != .save or app.showing() == .ask) return null;
    var b: Buttons = .{};
    footButtons(app, l, &b);
    const x = l.foot_pad[1];
    return inBox(&c.name, .{ .x = x, .y = l.foot.y + 5, .w = @max(40, b.buf[b.n - 1].r.x - l.foot_gap - x), .h = 26 }, 8, .{ .size = 13 });
}

/// The field at `p`.
pub fn fieldAt(app: *App, p: [2]f32) ?FieldAt {
    if (app.many) |m| {
        for (manyFields(app, m)) |maybe| if (maybe) |f| if (f.box.contains(p[0], p[1])) return f;
        return null;
    }
    const l = app.layout();
    for ([_]?FieldAt{ editing(app, &l), finding(app, &l), saveName(app, &l) }) |maybe| if (maybe) |f| if (f.box.contains(p[0], p[1])) return f;
    return null;
}

/// How far left the words are pushed so that the caret stays in the box.
fn leftOf(app: *const App, f: FieldAt) f32 {
    return f.x - @max(0, f.wide(app, f.field.text()[0..f.field.caret]) - f.w + 2);
}

/// Where in the words a click at `x` puts the caret.
pub fn caretIn(app: *const App, f: FieldAt, x: f32) usize {
    const s = f.field.text();
    const left = leftOf(app, f);
    var best: usize = 0;
    var near = std.math.inf(f32);
    var i: usize = 0;
    while (true) {
        const d = @abs(left + f.wide(app, s[0..i]) - x);
        if (d < near) {
            near = d;
            best = i;
        }
        if (i >= s.len) return best;
        i += 1;
        while (i < s.len and s[i] & 0xc0 == 0x80) i += 1;
    }
}

fn field(p: Pen, f: FieldAt, on: bool) void {
    p.sheet.box(f.box, .{ .radius = 5, .exponent = round, .fill = p.c.canvas, .border = if (on) .{ .width = 1, .color = p.c.hot } else .on(p.c.canvas, 0.5) });
    typed(p, f, on);
}

/// The words of a field, what is selected in them and the caret.
fn typed(p: Pen, f: FieldAt, on: bool) void {
    p.sheet.clip(.{ .x = f.x - 1, .y = f.box.y, .w = f.w + 2, .h = f.box.h });
    defer p.sheet.unclip();
    const s = f.field.text();
    const mid = f.box.y + f.box.h / 2;
    const left = leftOf(p.app, f);
    const r = f.field.range();
    if (on and r[0] != r[1]) {
        const a = left + f.wide(p.app, s[0..r[0]]);
        p.plate(.{ .x = a, .y = mid - 9, .w = left + f.wide(p.app, s[0..r[1]]) - a, .h = 18 }, 2, p.c.hot.withAlpha(0.32));
    }
    if (f.tokens) {
        var pieces: renames.Pieces = .{ .s = s };
        var x = left;
        while (pieces.next()) |piece| x += switch (piece) {
            .words => |w_| p.write(f.style, x, mid, p.c.ink, w_, null),
            .token => |t| p.write(f.style, x, mid, p.c.hot, t.words(), null),
        };
    } else _ = p.write(f.style, left, mid, p.c.ink, s, null);
    if (on and r[0] == r[1]) caret(p, left + f.wide(p.app, s[0..f.field.caret]) + f.off, mid);
}

fn caret(p: Pen, x: f32, y: f32) void {
    p.fill(.{ .x = x, .y = y - 8, .w = 1, .h = 16 }, p.c.ink);
}

// ── The side ──

/// Where a folder would be pinned: a line between two of the pinned ones. One that is carried from its place goes along
/// with the pointer.
fn pinning(p: Pen) void {
    const app = p.app;
    const lift = if (app.lift) |*h| (if (h.out) h else null) else null;
    const spot = (if (lift) |h| h.spot else if (taker(app)) |at| (if (at == .pin) at.pin else null) else null);
    if (spot) |n| {
        p.sheet.clip(p.l.side);
        defer p.sheet.unclip();
        const at = app.pinEdge(p.l, n);
        p.plate(.{ .x = at.x + 6, .y = at.y - 1, .w = at.w - 12, .h = 2 }, 1, p.c.hot);
    }
    const h = lift orelse return;
    const place = &app.places[h.place];
    const at = app.pointer orelse return;
    const style: text.Style = .{ .face = strong, .size = 13 };
    const r: Rect = .{ .x = @round(at[0] + 12), .y = @round(at[1] + 8), .w = @ceil(width(app, style, place.name)) + 42, .h = 30 };
    p.sheet.card(r, .{ .radius = 7, .exponent = round, .fill = p.c.popup, .border = p.c.raised(1) }, .{ .blur = 14, .dy = 4, .color = p.c.shadow });
    p.symbol(place.symbol, .{ .x = r.x + 9, .y = r.y, .w = 16, .h = r.h }, 16, p.c.hot);
    _ = p.write(style, r.x + 32, r.y + r.h / 2, p.c.ink, place.name, null);
}

/// The button at the end of a drive's row.
fn ejectAt(row: Rect) Rect {
    return .{ .x = row.right(), .y = row.y, .w = 22, .h = row.h };
}

fn sideButtons(app: *const App, l: *const Layout, out: *Buttons) void {
    switch (l.panes) {
        .none => {},
        .places => {
            var buf: [@import("places.zig").most]layout_mod.Group = undefined;
            const groups = app.groups(&buf);
            for (app.places, 0..) |*place, i| {
                const row = l.placeAt(groups, i).offset(0, -app.here.side_top);
                var b: Button = .{ .r = row, .act = .{ .go = place.path }, .how = .place, .symbol = place.symbol, .size = if (l.over(.w345)) 16 else 14, .words = place.name, .on = app.here.place == i, .in = l.side };
                if (place.drive) |*d| {
                    b.off = app.driving(d.block);
                    if (!b.off and (d.path != null or d.locked)) {
                        b.tail = 22 + @max(3, l.place_pad - 6);
                        b.r.w -= b.tail;
                        // A closed lock opens like the rest of its row.
                        out.add(.{ .r = ejectAt(b.r), .act = if (d.path == null) b.act else .{ .eject = d.block }, .how = .eject, .symbol = if (d.path == null) .lock else .eject, .size = 14, .in = l.side });
                    }
                }
                out.add(b);
            }
        },
        .columns => {
            if (l.side.w == 0) return;
            const above = fs.parentPath(app.here.listing.path).?;
            const root = std.mem.eql(u8, above, "/");
            const title = if (std.mem.eql(u8, above, app.home)) "Home" else if (root) "Local Disk" else fs.baseName(above);
            out.add(.{ .r = l.siblingAt(0).offset(0, -app.here.side_top), .act = .{ .beside = 0 }, .how = .beside, .symbol = .back, .words = title, .in = l.side });
            for (app.here.beside.?.names, 1..) |name, i| {
                const r = l.siblingAt(i).offset(0, -app.here.side_top);
                if (r.bottom() < l.side.y) continue;
                if (r.y > l.side.bottom()) break;
                out.add(.{ .r = r, .act = .{ .beside = i }, .how = .beside, .words = name, .on = std.mem.eql(u8, name, fs.baseName(app.here.listing.path)), .in = l.side });
            }
        },
    }
}

fn side(p: Pen) void {
    const l = p.l;
    if (l.side.w == 0) return;
    p.fill(l.side, p.c.rail);
    p.line(l.side, .right, p.c.line);
    if (l.panes != .places) return;
    p.sheet.clip(l.side);
    defer p.sheet.unclip();
    sideLight(p);
    for (p.app.places[0..p.app.places.len -| 1], 1..) |a, i| {
        const b = p.app.places[i];
        if (a.group == b.group or b.group == .disks) continue;
        var buf: [@import("places.zig").most]layout_mod.Group = undefined;
        const r = l.placeAt(p.app.groups(&buf), i).offset(0, -p.app.here.side_top);
        p.line(.{ .x = r.x + 10, .y = r.y - 10, .w = r.w - 20, .h = 1 }, .top, p.c.line);
    }
}

/// Glow's light, at the foot of the side: where nothing is read, and only if the places leave it room.
fn sideLight(p: Pen) void {
    const l = p.l;
    var buf: [@import("places.zig").most]layout_mod.Group = undefined;
    const groups = p.app.groups(&buf);
    const disks = std.mem.findScalar(layout_mod.Group, groups, .disks) orelse groups.len;
    const top = if (disks > 0) l.placeAt(groups[0..disks], disks - 1).bottom() else l.side.y;
    const below = if (disks < groups.len) l.placeAt(groups, disks).y else l.side.bottom();
    // Above the disks it needs this much to look like light, and as much again to be all there.
    const seen = @min(1, (below - top) / 24 - 1);
    if (seen <= 0) return;

    if (p.app.light == null) p.app.light = .{ .gpa = p.app.gpa };
    const painter = &p.app.light.?;
    const size = 0.5;
    const high = glow.Picture.tall * size;
    const box = (Rect{ .x = l.side.x, .y = l.side.bottom() - high, .w = l.side.w, .h = high }).snapped(p.sheet.scale);
    const d = box.snap(p.sheet.scale);
    painter.want(.{ .width = d.width(), .height = d.height(), .scale = p.sheet.scale.factor(), .dark = p.app.look.dark, .accent = look.accent(p.app.look), .size = size }) catch return;
    p.sheet.image(box, 0, 2, painter.image(), seen);
    for (disks..groups.len) |i| p.plate(rowPlate(l.placeAt(groups, i)), 5, p.c.solid);
}

// ── The tabs ──

/// From a tab's edge to its icon, and the room for its cross at the other end.
const tab_pad = 10;
const tab_close = 24;
/// A tab this wide has room for most names.
const tab_usual = 190;
/// Narrower than this it has only its icon, and at the least this.
const tab_named = 76;
const tab_least = 32;

fn tabClose(tab: Rect) Rect {
    return .{ .x = tab.right(), .y = tab.y, .w = tab_close, .h = tab.h };
}

fn tabButtons(app: *const App, l: *const Layout, out: *Buttons) void {
    if (l.tabs.h == 0) return;
    const n = app.tabs.items.len;
    const plus = 30;
    const room = l.tabs.w - plus - 10;
    // Where even their icons have no room, those round the one shown stand there.
    const fit: usize = @min(n, @as(usize, @trunc(@max(1, room / tab_least))));
    const first = @min(app.tab -| fit / 2, n - fit);
    const w = @floor(@min(tab_usual, room / @as(f32, @floatFromInt(fit))));
    const close: f32 = if (w >= tab_named) tab_close else 0;
    for (app.tabs.items[first..][0..fit], first..) |*t, i| {
        const r: Rect = .{ .x = l.tabs.x + 4 + @as(f32, @floatFromInt(i - first)) * w, .y = l.tabs.y, .w = w - close, .h = l.tabs.h };
        const path = t.here().listing.path;
        out.add(.{ .r = r, .act = .{ .tab = i }, .how = .tab, .words = if (close > 0) app.called(path) else "", .on = i == app.tab, .symbol = if (t.other() != null) .split else if (std.mem.eql(u8, path, list.trash_path)) .trash else .folder });
        if (close > 0) out.add(.{ .r = tabClose(r), .act = .{ .close_tab = i }, .how = .close });
    }
    out.add(.{ .r = .{ .x = l.tabs.x + 4 + @as(f32, @floatFromInt(fit)) * w + 2, .y = l.tabs.y + 4, .w = 28, .h = 28 }, .act = .new_tab, .how = .small, .symbol = .plus });
}

// ── The files ──

/// What the column is of. In the trash and in recent the age is another one.
pub fn heading(app: *const App, k: list.Sort.Key) []const u8 {
    return switch (k) {
        .name => "Name",
        .size => "Size",
        .when => if (app.inTrash()) "Deleted" else if (std.mem.eql(u8, app.here.listing.path, list.recent_path)) "Used" else "Modified",
    };
}

/// Of two folders side by side, each has its own name over it.
fn headingWords(app: *const App, l: *const Layout, k: list.Sort.Key) []const u8 {
    return if (l.split and k == .name) app.called(app.here.listing.path) else heading(app, k);
}

fn headingAt(app: *const App, l: *const Layout, k: list.Sort.Key) ?Rect {
    // Icons stand in no columns.
    if (l.view == .grid and k != .name) return null;
    const row = l.item(0);
    const named = l.split and k == .name;
    const w = (if (named) @as(f32, 14) else 10) + width(app, .{ .face = if (named) strong else medium, .size = 12 }, headingWords(app, l, k)) + @as(f32, if (app.sorted().key == k) 20 else 0);
    const x = switch (k) {
        .name => l.headings.x + l.edge - 5,
        .size => if (l.size_w > 0) l.sizeEnd(row) + 5 - w else return null,
        .when => if (l.when_w > 0) l.whenEnd(row) + 5 - w else return null,
    };
    // A long name stops before the next column.
    const end = if (!named) x + w else if (l.view == .grid) l.headings.right() - 10 else l.nameIn(row).right() - 24;
    return .{ .x = x, .y = l.headings.y + (l.headings.h - 1 - 27) / 2, .w = @min(w, end - x), .h = 27 };
}

fn nameStyle(l: *const Layout, folder: bool) text.Style {
    const size: f32 = if (l.view == .grid) (if (l.over(.w655)) 13 else 12) else if (l.panes == .columns) (if (l.over(.w520)) 13.5 else 12) else switch (l.wide) {
        .full => 14,
        .w800, .w655 => 13.5,
        .w520, .w345 => 12.5,
    };
    return .{ .face = if (folder) medium else plain, .size = size, .spacing = -0.1 };
}

fn iconOf(app: *App, i: *const list.Item, buf: *[256]u8) [4][]const u8 {
    if (i.folder) {
        if (i.ref == null and i.full == null) for (app.ownPlaces()) |p| if (std.mem.eql(u8, fs.baseName(p.path), i.name) and std.mem.eql(u8, fs.parentPath(p.path) orelse "", app.here.listing.path)) {
            return .{ p.icon[0], "folder", "", "" };
        };
        return .{ "folder", "inode-directory", "", "" };
    }
    if (i.kind) |k| return app.types.iconNames(k, buf);
    if (i.runs) return .{ "application-x-executable", "text-x-script", "", "" };
    return .{ "text-x-generic", "", "", "" };
}

fn drawIcon(p: Pen, names: []const []const u8, r: Rect, alpha: f32) void {
    const px = p.px(r.w);
    if (p.app.icons.get(names, px)) |image| return p.sheet.image(p.exact(r.x, r.y, px, px), 0, round, image, alpha);
    // No theme: a plain sheet, or a folder.
    const folder = std.mem.startsWith(u8, names[0], "folder");
    p.symbol(if (folder) .folder else .documents, r, r.w, p.c.secondary.withAlpha(alpha));
}

/// `i`'s path, in `buf`.
fn pathIn(app: *const App, buf: *[std.os.linux.PATH_MAX]u8, i: *const list.Item) ?[:0]const u8 {
    var fixed: std.heap.FixedBufferAllocator = .init(buf);
    return app.pathOf(fixed.allocator(), i) catch null;
}

/// How large the pictures beside the names are asked for: enough for an ordinary photo to fill
/// its box from edge to edge. It is one of a few sizes, so that the slider doesn't have every
/// picture made again at each stop; but a list as it usually is has them exactly.
fn smallPx(p: Pen) u32 {
    const px = p.px(1.5 * p.l.pictureWide());
    const grid = p.l.view == .grid;
    if (!grid and p.l.row == p.l.usual_high) return px;
    for ([_]u32{ 48, 64, 96, 128, 192, 256, 384, 512, 768 }) |n| if (px <= n and (n >= 128 or !grid)) return n;
    return 1024;
}

/// The middle of `image`, as much as fills `d`; at that size, unless there is no `scaled` to keep it.
pub fn filling(scaled: ?*draw.Fitted, image: Image, d: draw.DeviceRect) Image {
    const w: f32 = @floatFromInt(d.width());
    const h: f32 = @floatFromInt(d.height());
    const iw: f32 = @floatFromInt(image.width);
    const ih: f32 = @floatFromInt(image.height);
    const k = @max(w / iw, h / ih);
    const cw: u32 = @trunc(@min(iw, @max(1, @round(w / k))));
    const ch: u32 = @trunc(@min(ih, @max(1, @round(h / k))));
    const stride = if (image.stride == 0) image.width else image.stride;
    const from = (image.height - ch) / 2 * stride + (image.width - cw) / 2;
    const middle: Image = .{ .pixels = image.pixels[from..], .width = cw, .height = ch, .stride = stride, .id = image.id };
    return if (scaled) |s| s.get(middle, d.width(), d.height()) else middle;
}

/// Fills `r` with the middle of `image`, and draws its edge. One that is of another size in the next
/// frame is `passing`: it isn't made as sharp as it can be.
fn cover(p: Pen, image: Image, r: Rect, radius: f32, passing: bool) void {
    const d = r.snap(p.sheet.scale);
    const whole = filling(if (passing) null else &p.app.scaled, image, d);
    p.sheet.image(r, radius, round, whole, 1);
    p.sheet.box(r, .{ .radius = radius, .exponent = round, .border = p.c.outline() });
}

/// The picture of `i`, or its icon, in the square `r`.
fn face(p: Pen, i: *const list.Item, r: Rect, alpha: f32) void {
    var path: [std.os.linux.PATH_MAX]u8 = undefined;
    if (p.app.extras.pictured(i)) if (pathIn(p.app, &path, i)) |z| if (p.app.extras.picture(i, z, smallPx(p))) |image| {
        const grid = p.l.view == .grid;
        const box = p.l.pictureIn(r);
        const radius: f32 = if (grid) 4 else 3;
        cover(p, image, box, radius, false);
        if (alpha < 1) p.fill(box, p.c.canvas.withAlpha(1 - alpha));
        return;
    };
    var buf: [256]u8 = undefined;
    const names = iconOf(p.app, i, &buf);
    drawIcon(p, &names, r, alpha);
}

fn items(p: Pen) void {
    const app = p.app;
    const n = app.here.order.items.len;
    const l = p.l;
    const c = p.c;
    p.sheet.part([2]usize{ @intFromPtr(app.here), n + 2 });
    if (l.headings.h > 0) p.line(l.headings, .bottom, c.fine);
    if (n == 0) return empty(p);
    p.sheet.clip(l.items);
    defer p.sheet.unclip();
    const top = app.top();
    const now = trash_mod.localTime(@intCast(zui.os.sys.wallNs() / std.time.ns_per_s));
    // What is dragged away looks as cut files do; what is copied stays as it is.
    const hand = app.inHand();
    const away = if (app.drag) |*d| hand and d.row != null and !d.copies(app.mods.ctrl) and !(d.over != null and d.over.?.at == .pin) else false;
    const under_it = app.under == null or app.under == app.here;
    const into: ?usize = if (!under_it) null else if (taker(app)) |at| (if (at == .row) at.row else null) else null;
    var row = (l.lineAt(l.items.y, top) orelse 0) * l.across;
    while (row < n) : (row += 1) {
        const r = l.item(row).offset(0, -top);
        if (r.y >= l.items.bottom()) break;
        const i = app.item(row);
        p.sheet.part([2]usize{ @intFromPtr(app.here), row });
        const plate = if (l.view == .grid) r else rowPlate(r);
        if (into == row) p.target(plate, 5) else if (i.picked) {
            // At the side that isn't in hand it is only remembered.
            p.plate(plate, 5, if (hand) c.picked else c.hover);
            if (hand and l.view == .list) p.mark(plate);
        } else if (under_it and app.hover == row and app.sweep == null and app.menu == null) p.plate(plate, 5, c.hover);

        const dim: f32 = if (away and i.picked or app.isCut(i)) 0.45 else if (i.name[0] == '.') 0.7 else 1;
        face(p, i, l.iconIn(r), dim);
        const mid = r.y + r.h / 2;
        const name = l.nameIn(r);
        const style = nameStyle(l, i.folder);
        const typing = hand and app.editing == .name and app.here.cursor == row;
        if (l.view == .grid) {
            if (!typing and i.under.len == 0) under(p, style, name, c.ink.withAlpha(dim), i.shown);
            if (!typing and i.under.len > 0) for ([_][]const u8{ i.shown, i.under }, 0..) |s, n_| {
                const w = @min(name.w, width(app, style, s));
                _ = p.write(style, name.x + (name.w - w) / 2, name.y + style.size * 1.3 * (@as(f32, @floatFromInt(n_)) + 0.5), (if (n_ == 0) c.ink else c.secondary).withAlpha(dim), s, name.w);
            };
            continue;
        }
        if (!typing) {
            // The folder it is in gives way before its name does.
            const room = name.w - @as(f32, if (i.link) 16 else 0);
            const w = p.write(style, name.x, mid, c.ink.withAlpha(dim), i.shown, room);
            const from = name.x + w + @as(f32, if (i.link) 28 else 12);
            if (i.under.len > 0 and name.right() - from > 30) _ = p.write(words, from, mid, c.secondary.withAlpha(dim), i.under, name.right() - from);
            if (i.link) p.sheet.path(.{ .x = name.x + w + 6, .y = mid - 4, .w = 8, .h = 8 }, .{ 8, 8 }, &.{ &.{ .{ 1, 7 }, .{ 7, 1 } }, &.{ .{ 2.5, 1 }, .{ 7, 1 }, .{ 7, 5.5 } } }, .{ .stroke = c.faint, .stroke_width = 1.2 });
        }
        if (l.panes == .columns) {
            if (i.folder) p.symbol(.forward, .{ .x = l.whenEnd(r) + l.chevron() - 14, .y = r.y, .w = 14, .h = r.h }, 14, c.secondary);
            continue;
        }
        var buf: [32]u8 = undefined;
        const beside = (if (i.picked) c.label else c.secondary).withAlpha(dim);
        if (l.size_w > 0) {
            if (i.folder) p.writeEnd(words, l.sizeEnd(r), mid, if (i.picked) beside else c.faint.withAlpha(dim), contents(app, i, &buf)) else p.writeEnd(sizes, l.sizeEnd(r), mid, beside, list.size(&buf, i.size));
        }
        if (l.when_w > 0) p.writeEnd(words, l.whenEnd(r), mid, beside, age(i, now, &buf));
    }
    p.sheet.part([2]usize{ @intFromPtr(app.here), n });
    if (hand) if (app.sweep) |from| if (app.pointer) |at| {
        const y = from[1] - top;
        const box: Rect = .fromCorners(@min(from[0], at[0]), @min(y, at[1]), @max(from[0], at[0]), @max(y, at[1]));
        if (box.w > 4 or box.h > 4) p.sheet.box(box, .{ .radius = 3, .exponent = round, .fill = c.hot.withAlpha(0.08), .border = .{ .width = 1, .color = c.hot.withAlpha(0.5) } });
    };
    p.sheet.part([2]usize{ @intFromPtr(app.here), n + 1 });
    if (app.barOf(l)) |t| {
        const on = hand and app.grab != null or if (app.pointer) |at| at[0] >= t.x and l.items.contains(at[0], at[1]) else false;
        const w: f32 = if (on) 5 else 3;
        p.plate(.{ .x = t.right() - 2 - w, .y = t.y, .w = w, .h = t.h }, w / 2, c.secondary.withAlpha(if (on) 0.5 else 0.25));
    }
}

/// Over the folder at the other side: its name, and how much is in it.
fn resting(p: Pen) void {
    const l = p.l;
    const mid = l.headings.y + (l.headings.h - 1) / 2;
    var buf: [32]u8 = undefined;
    const much = many(&buf, p.app.here.order.items.len, "item");
    const right = if (l.view == .grid) l.headings.right() - l.rowEnd() else l.sizeEnd(l.item(0));
    const w = width(p.app, small, much);
    _ = p.write(small, right - w, mid, p.c.secondary, much, null);
    const x = l.headings.x + l.edge;
    _ = p.write(.{ .face = medium, .size = 12 }, x, mid, p.c.secondary, p.app.called(p.app.here.listing.path), right - w - 16 - x);
}

const words: text.Style = .{ .size = 12.5, .tabular = true };
const sizes: text.Style = .{ .face = mono, .size = 12, .spacing = -0.25 };
const small: text.Style = .{ .size = 12 };

/// "3 items"; nothing while they aren't counted.
fn contents(app: *const App, i: *const list.Item, buf: *[32]u8) []const u8 {
    if (app.here.index != null) return if (i.inside) |n| many(buf, n, "item") else "";
    var path: [std.os.linux.PATH_MAX]u8 = undefined;
    return many(buf, app.extras.count(pathIn(app, &path, i) orelse return "", i.mtime, app.hidden) orelse return "", "item");
}

/// "1 match", "3 items".
fn many(buf: []u8, n: usize, one: []const u8) []const u8 {
    const end = if (n == 1) "" else if (std.mem.endsWith(u8, one, "ch")) "es" else "s";
    return std.fmt.bufPrint(buf, "{d} {s}{s}", .{ n, one, end }) catch "";
}

fn age(i: *const list.Item, now: trash_mod.Tm, buf: *[32]u8) []const u8 {
    if (i.when <= 0) return "";
    return list.date(buf, if (i.ref != null) utc(i.when) else trash_mod.localTime(i.when), now);
}

/// A name under its icon, in two lines at most.
fn under(p: Pen, style: text.Style, r: Rect, color: Color, s: []const u8) void {
    var line: [2][]const u8 = undefined;
    const n = text.wrap(p.app.fonts, style, s, r.w, &line);
    const high = style.size * 1.3;
    for (line[0..n], 0..) |w, i| {
        const x = r.x + @max(0, r.w - width(p.app, style, w)) / 2;
        _ = p.write(style, x, r.y + high * (@as(f32, @floatFromInt(i)) + 0.5), color, w, r.w);
    }
}

fn empty(p: Pen) void {
    const app = p.app;
    const s = if (app.here.listing.err) |e| fs.say(e) else if (app.looking() == .on) "Looking in the folders below" else if (app.shut()) "Unlock the phone, and choose File transfer on it" else if (app.here.find.text().len > 0 or app.here.kind != .any) "No matches" else if (app.inTrash()) "Trash is empty" else "No items";
    const r = p.l.items;
    const y = r.y + (r.h - 57) / 2;
    p.symbol(if (app.here.find.text().len > 0) .search else .folder, .{ .x = r.x, .y = y, .w = r.w, .h = 28 }, 28, p.c.secondary);
    const w = @min(width(app, .{}, s), r.w - 20);
    _ = p.write(.{}, r.x + (r.w - w) / 2, y + 47.5, p.c.secondary, s, r.w - 20);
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
    tm.hour = e.getDaySeconds().getHoursIntoDay();
    tm.min = e.getDaySeconds().getMinutesIntoHour();
    return tm;
}

// ── The preview ──

const Tiles = struct { items: [3]u32, at: [3]Rect, n: usize };

/// A folder with pictures in it shows two or three of them until something is picked.
fn tiles(app: *const App, l: *const Layout) ?Tiles {
    if (l.info.w == 0 or app.picked() > 0 or app.here.find.text().len > 0) return null;
    var t: Tiles = .{ .items = undefined, .at = undefined, .n = 0 };
    for (app.here.order.items) |o| if (app.extras.pictured(&app.here.listing.items[o])) {
        t.items[t.n] = o;
        t.n += 1;
        if (t.n == 3) break;
    };
    if (t.n < 2) return null;
    const r = infoBox(l);
    const y = r.y + title_h(l) + 5 - app.here.info_top;
    if (t.n == 2) {
        const w = (r.w - 3) / 2;
        t.at = .{ .{ .x = r.x, .y = y, .w = w, .h = w }, .{ .x = r.x + w + 3, .y = y, .w = w, .h = w }, undefined };
    } else {
        // The first is as tall as the other two together.
        const w = (r.w - 6) / 3;
        t.at = .{ .{ .x = r.x, .y = y, .w = 2 * w + 3, .h = 2 * w + 3 }, .{ .x = r.right() - w, .y = y, .w = w, .h = w }, .{ .x = r.right() - w, .y = y + w + 3, .w = w, .h = w } };
    }
    return t;
}

/// The preview column without its line and its margins.
fn infoBox(l: *const Layout) Rect {
    const x: f32 = switch (l.wide) {
        .full => 15,
        .w800, .w655 => 12,
        .w520, .w345 => 7,
    };
    return .{ .x = l.info.x + 1 + x, .y = l.info.y + 7, .w = @max(1, l.info.w - 1 - 2 * x), .h = l.info.h - 14 };
}
fn title_h(l: *const Layout) f32 {
    return l.title - 7;
}

/// The most the preview can be scrolled.
pub fn infoDeepest(app: *App, l: *const Layout) f32 {
    var sheet: Sheet = .{ .list = null, .scale = .one };
    const colors = look.colors(app.look);
    const p: Pen = .{ .app = app, .sheet = &sheet, .c = &colors, .l = l };
    const r = infoBox(l);
    return @max(0, detail(p, r, null) + 14 - l.info.h);
}

fn info(p: Pen) void {
    const l = p.l;
    if (l.info.w == 0) return;
    p.line(l.info, .left, p.c.line);
    p.sheet.clip(.{ .x = l.info.x + 1, .y = l.info.y, .w = l.info.w - 1, .h = l.info.h });
    defer p.sheet.unclip();
    var r = infoBox(l);
    r.y -= p.app.here.info_top;
    _ = detail(p, r, null);
}

/// The picture, the name and the facts of what is picked, or of the folder. `large`: in the large
/// preview, with this much room for a picture. Returns how tall it all is.
fn detail(p: Pen, r: Rect, large: ?[2]f32) f32 {
    const app = p.app;
    const l = p.l;
    const c = p.c;
    const one = app.looked();
    const several = one == null and app.picked() > 0;
    var y = r.y;
    // The picture, the name and every fact are parts of their own: few of them change at once.
    const where_ = @as(usize, if (large == null) 100 else 200);
    p.sheet.part([2]usize{ where_, 0 });
    const title = if (large == null) title_h(l) else 28;
    _ = p.write(.{ .face = strong, .size = 12 }, r.x, y + (title - 8) / 2, c.secondary, if (one != null or several) "Preview" else "Folder", r.w);
    y += title + 5;
    p.sheet.part([2]usize{ where_, 1 });
    y += if (tiles(app, l)) |t| t.at[0].h else art(p, .{ .x = r.x, .y = y, .w = r.w }, one, large);

    var name_buf: [32]u8 = undefined;
    const path = app.here.listing.path;
    const name = if (one) |i| i.shown else if (several) many(&name_buf, app.picked(), "item") else fs.baseName(path);
    y += if (large == null) 15 else 16;
    p.sheet.part([2]usize{ where_, 2 });
    y += block(p, .{ .face = strong, .size = if (l.over(.w520)) 14 else 12.5 }, .{ .x = r.x, .y = y, .w = r.w }, 19, 4, c.ink, name, false);
    y += if (large == null) 15 else 16;
    p.line(.{ .x = r.x, .y = y, .w = r.w, .h = 1 }, .top, c.line);
    y += 1 + 14;

    const Fact = struct { []const u8, []const u8 };
    var facts: [4]Fact = undefined;
    var n: usize = 0;
    var kind: [128]u8 = undefined;
    var size: [32]u8 = undefined;
    var when: [32]u8 = undefined;
    const now = trash_mod.localTime(@intCast(zui.os.sys.wallNs() / std.time.ns_per_s));
    if (!several) {
        facts[n] = .{ "Kind", if (one) |i| app.extras.kind(&kind, i) else "Folder" };
        n += 1;
    }
    facts[n] = if (one != null and !one.?.folder or several) .{ "Size", list.size(&size, sizeOf(app)) } else .{ "Contents", if (one) |i| contents(app, i, &size) else many(&size, app.here.order.items.len, "item") };
    n += 1;
    if (!several) {
        facts[n] = .{ if (one != null) heading(app, .when) else "Modified", if (one) |i| age(i, now, &when) else list.date(&when, trash_mod.localTime(app.here.listing.mtime), now) };
        n += 1;
    }
    var where: [std.os.linux.PATH_MAX]u8 = undefined;
    const in = if (one) |i| (if (i.full) |f| fs.parentPath(f) else if (i.ref != null) fs.parentPath(i.from) else path) else if (several) path else fs.parentPath(path);
    facts[n] = .{ "Where", tilde(app, &where, in orelse "/") };
    n += 1;
    // Side by side, or one under the other where it is narrow.
    const stacked = large == null and r.w < 240;
    for (facts[0..n], 3..) |f, i| {
        p.sheet.part([2]usize{ where_, i });
        const style: text.Style = if (std.mem.eql(u8, f[0], "Where")) .{ .face = mono, .size = 11.5 } else small;
        const w = p.write(small, r.x, y + 9, c.secondary, f[0], null);
        if (stacked) {
            y += 20;
            y += block(p, style, .{ .x = r.x, .y = y, .w = r.w }, 18, 4, c.ink, f[1], false) + 9;
        } else y += block(p, style, .{ .x = r.x + w + 10, .y = y, .w = r.w - w - 10 }, 18, 4, c.ink, f[1], true) + 10;
    }
    return y + 4 - r.y;
}

fn sizeOf(app: *const App) u64 {
    var sum: u64 = 0;
    for (app.here.listing.items) |i| if (i.picked and !i.folder) {
        sum += i.size;
    };
    return sum;
}

/// `path` with ~ for home.
fn tilde(app: *const App, buf: []u8, path: []const u8) []const u8 {
    // "Pixel 8/DCIM": where the system keeps a phone's files says nothing to anybody.
    for (app.places) |*x| if (x.drive) |*d| if (d.kind == .phone and d.path != null and fs.isIn(path, d.path.?)) return std.fmt.bufPrint(buf, "{s}{s}", .{ d.name, path[d.path.?.len..] }) catch path;
    if (!fs.isIn(path, app.home)) return path;
    return std.fmt.bufPrint(buf, "~{s}", .{path[app.home.len..]}) catch path;
}

/// Writes `s` in `r` over as many lines as it takes, up to `most`. Returns how tall that is.
fn block(p: Pen, style: text.Style, r: Rect, high: f32, comptime most: usize, color: Color, s: []const u8, end: bool) f32 {
    var line: [most][]const u8 = undefined;
    const n = @max(1, text.wrap(p.app.fonts, style, s, r.w, &line));
    if (s.len > 0) for (line[0..n], 0..) |w, i| {
        const x = if (end) r.x + @max(0, r.w - width(p.app, style, w)) else r.x;
        _ = p.write(style, x, r.y + high * (@as(f32, @floatFromInt(i)) + 0.5), color, w, r.w);
    };
    return high * @as(f32, @floatFromInt(n));
}

/// The picture of `one`, the beginning of its words, or its icon. Returns how tall it is.
fn art(p: Pen, r: Rect, one: ?*list.Item, large: ?[2]f32) f32 {
    const app = p.app;
    const l = p.l;
    // A preview made wider gives pictures the room, not the icons.
    const more = if (large == null) @max(0, l.info.w - l.usual_info) else 0;
    const high: f32 = if (large == null) @round((r.w - more) / 1.24) else if (l.wide == .full) 195 else if (l.over(.w520)) 153 else 145;
    const icon: f32 = if (large != null) 102 else if (l.over(.w520)) @min(r.w, 100) else 62;
    const box: Rect = .{ .x = r.x + (r.w - icon) / 2, .y = r.y + (high - icon) / 2, .w = icon, .h = icon };
    const i = one orelse {
        drawIcon(p, &.{ "folder", "inode-directory" }, box, 1);
        return high;
    };
    // And as much of the height as leaves what is written under it in sight.
    const tall = @max(235, @min(235 * l.info.w / @max(1, l.usual_info), l.info.h - 230));
    if (fitted(p, i, large orelse .{ r.w, tall })) |f| {
        const at = p.exact(r.x + (r.w - f.w) / 2, r.y, p.px(f.w), p.px(f.h));
        if (f.image) |image| cover(p, image, at, 0, p.app.edging != null) else p.fill(at, p.c.rail);
        return f.h;
    }
    if (app.opening(i)) |s| {
        const narrow = !l.over(.w520);
        const pad: f32 = if (narrow) 7 else 12;
        const style: text.Style = .{ .face = mono, .size = if (narrow) 11 else 12 };
        const step: f32 = if (narrow) 16.5 else 18;
        const h = @min(high, 196);
        const sheet: Rect = .{ .x = r.x, .y = r.y + (high - h) / 2, .w = r.w, .h = h };
        p.fill(sheet, p.c.rail);
        p.sheet.clip(sheet);
        defer p.sheet.unclip();
        var y = sheet.y + pad;
        var rest = std.mem.splitScalar(u8, s, '\n');
        while (rest.next()) |line| {
            if (y >= sheet.bottom()) break;
            y += block(p, style, .{ .x = sheet.x + pad, .y = y, .w = sheet.w - 2 * pad }, step, 10, p.c.label, std.mem.trimEnd(u8, line, "\r"), false);
        }
        return high;
    }
    var buf: [256]u8 = undefined;
    const names = iconOf(app, i, &buf);
    drawIcon(p, &names, box, 1);
    return high;
}

/// A picture's box, and the picture as soon as there is one.
const Fitted = struct { image: ?Image, w: f32, h: f32 };

/// The picture of `i` as large as it can be in `room`; a small one, an icon say, keeps its size.
/// The box comes from the file's own width and height alone, so it is the same whichever picture
/// there is meanwhile: the right one is made after it was asked for.
fn fitted(p: Pen, i: *const list.Item, room: [2]f32) ?Fitted {
    const x = p.app.extras;
    var buf: [std.os.linux.PATH_MAX]u8 = undefined;
    const path = pathIn(p.app, &buf, i) orelse return null;
    const whole = x.shape(i, path) orelse {
        // It comes with a picture of any size.
        _ = x.picture(i, path, smallPx(p));
        return null;
    };
    const k = p.sheet.scale.factor();
    const grow = @min(room[0] * k / @as(f32, @floatFromInt(whole[0])), room[1] * k / @as(f32, @floatFromInt(whole[1])));
    const side_px = @max(whole[0], whole[1]);
    const long: u32 = @trunc(@max(1, @round(@as(f32, @floatFromInt(side_px)) * grow)));
    // One of its pixels to one of the desktop's.
    const size = shrink.scaled(whole[0], whole[1], if (side_px < 200) @min(long, p.px(@floatFromInt(side_px))) else long);
    return .{ .image = x.picture(i, path, unhurried(p, long)), .w = @as(f32, @floatFromInt(size[0])) / k, .h = @as(f32, @floatFromInt(size[1])) / k };
}

/// How large a picture in the preview is asked for when it is drawn `long` pixels long: while the
/// edge is dragged it isn't made again at every one of them.
fn unhurried(p: Pen, long: u32) u32 {
    if (p.app.edging != null) for ([_]u32{ 256, 384, 512, 768, 1024, 1536, 2048 }) |n| if (long <= n) return n;
    return long;
}

// ── The large preview ──

const card_w = 348;

/// Its box in the middle of the window: as large as the picture asks for.
fn cardAt(app: *const App) Rect {
    const room = [2]f32{ app.size[0] - 32, app.size[1] - 32 };
    const s = app.card;
    const w = @min(room[0], @max(@min(card_w, room[0]), s[0]));
    const h = @min(room[1], s[1]);
    return .{ .x = @round((app.size[0] - w) / 2), .y = @round((app.size[1] - h) / 2), .w = w, .h = h };
}
fn closeButton(app: *const App) Button {
    const r = cardAt(app);
    return .{ .r = .{ .x = r.right() - 38, .y = r.y + 8, .w = 28, .h = 28 }, .act = .close_peek, .how = .small, .symbol = .close };
}

fn peek(p: Pen) void {
    const app = p.app;
    const i = (if (app.peek) app.looked() else null) orelse return;
    p.fill(.{ .w = app.size[0], .h = app.size[1] }, Color.hex(0x050609).withAlpha(0.35));
    // What is written under a picture, and the margins.
    const rest = 280;
    const room = [2]f32{ app.size[0] - 32 - 36, @max(60, app.size[1] - 32 - rest) };
    app.card = .{ if (fitted(p, i, room)) |f| f.w + 36 else card_w, 0 };
    var measured: Sheet = .{ .list = null, .scale = p.sheet.scale };
    var q = p;
    q.sheet = &measured;
    app.card[1] = detail(q, .{ .w = cardAt(app).w - 36 }, room) + 28;
    const r = cardAt(app);
    p.sheet.card(r, .{ .radius = 9, .exponent = round, .fill = p.c.popup, .border = p.c.raised(1) }, .{ .blur = 24, .dy = 8, .color = Color.black.withAlpha(0.2) });
    p.sheet.clip(r.inset(1));
    defer p.sheet.unclip();
    _ = detail(p, .{ .x = r.x + 18, .y = r.y + 14, .w = r.w - 36, .h = r.h - 28 }, room);
    paintButtons(p, &.{closeButton(app)});
}

// ── New names for many ──

pub const many_row = 34;
const many_pad = 18;
const many_style: text.Style = .{ .size = 13 };

/// Where the parts of the card are. In a narrow window the first number has a line of its own.
const Many = struct {
    r: Rect,
    field: Rect,
    words: Rect,
    from: Rect,
    list: Rect,
    foot: Rect,

    fn at(app: *const App, m: *const Renames) Many {
        const w = @min(600, app.size[0] - 16);
        const two = w < 440;
        const head: f32 = 48 + 34 + 8 + 28 + @as(f32, if (two) 28 else 0) + 8;
        const all = @as(f32, @floatFromInt(m.rows.len)) * many_row + 12;
        const h = @min(app.size[1] - 16, head + @max(all, 4 * many_row) + 45);
        const r: Rect = .{ .x = @round((app.size[0] - w) / 2), .y = @round((app.size[1] - h) / 2), .w = w, .h = h };
        const x = r.x + many_pad;
        const wide = w - 2 * many_pad;
        const line: Rect = .{ .x = x, .y = r.y + 48 + 34 + 8, .w = wide, .h = 28 };
        const end: Rect = .{ .x = r.x, .y = r.bottom() - 45, .w = w, .h = 45 };
        return .{
            .r = r,
            .field = .{ .x = x, .y = r.y + 48, .w = wide, .h = 34 },
            .words = line,
            .from = if (two) line.offset(0, 28) else line,
            .list = .{ .x = r.x, .y = r.y + head, .w = w, .h = @max(0, end.y - r.y - head) },
            .foot = end,
        };
    }
};

fn manyFields(app: *App, m: *Renames) [2]?FieldAt {
    const box = Many.at(app, m).field;
    if (m.how == .pattern) {
        var f = inBox(&m.line, box, 10, .{ .size = 14 });
        f.tokens = true;
        return .{ f, null };
    }
    const w = (box.w - 8) / 2;
    return .{ inBox(&m.find, .{ .x = box.x, .y = box.y, .w = w, .h = box.h }, 10, .{ .size = 14 }), inBox(&m.with, .{ .x = box.right() - w, .y = box.y, .w = w, .h = box.h }, 10, .{ .size = 14 }) };
}

fn manyButtons(app: *const App, out: *Buttons) void {
    const m = app.many orelse return;
    const g: Many = .at(app, m);
    out.add(.{ .r = .{ .x = g.r.right() - 38, .y = g.r.y + 8, .w = 28, .h = 28 }, .act = .many_close, .how = .small, .symbol = .close });
    const style: text.Style = .{ .face = strong, .size = 12 };
    var x = g.words.x - word_pad;
    for (std.enums.values(renames.Token)) |t| {
        const w = @ceil(width(app, style, t.words())) + 2 * word_pad;
        out.add(.{ .r = .{ .x = x, .y = g.words.y, .w = w, .h = 28 }, .act = .{ .many_add = t }, .how = .word, .words = t.words(), .on = m.uses(t) });
        x += w + 4;
    }
    out.add(.{ .r = .{ .x = x, .y = g.words.y, .w = @ceil(width(app, style, "Replace")) + 2 * word_pad, .h = 28 }, .act = .many_replace, .how = .word, .words = "Replace", .on = m.how == .replace });
    if (m.uses(.number)) {
        const end = g.from.right() + 6;
        out.add(.{ .r = .{ .x = end - 28, .y = g.from.y, .w = 28, .h = 28 }, .act = .{ .many_from = 1 }, .how = .small, .symbol = .plus, .size = 14, .off = m.start == Renames.most_start });
        out.add(.{ .r = .{ .x = end - 28 - manyFrom(app) - 28, .y = g.from.y, .w = 28, .h = 28 }, .act = .{ .many_from = -1 }, .how = .small, .symbol = .minus, .size = 14, .off = m.start == 0 });
    }
    const w = @ceil(width(app, style, "Rename")) + 2 * accept_pad;
    out.add(.{ .r = .{ .x = g.foot.right() - 10 - w, .y = g.foot.y + 9, .w = w, .h = 27 }, .act = .many_go, .how = .accept, .words = "Rename", .off = !m.ready() });
}
/// The room for the first number: it stays as it is while one counts up.
fn manyFrom(app: *const App) f32 {
    return @ceil(width(app, .{ .size = 12, .tabular = true }, "00000"));
}
/// How far the list can be scrolled.
pub fn manyDeepest(app: *const App) f32 {
    const m = app.many orelse return 0;
    return @max(0, @as(f32, @floatFromInt(m.rows.len)) * many_row + 12 - Many.at(app, m).list.h);
}

/// `s`, or where it isn't proper text the same with "?" in the bad places: as long as before, so that places in it stay.
fn plainly(buf: *[256]u8, s: []const u8) []const u8 {
    const good = for (s) |c| {
        if (c < 0x20 or c == 0x7f) break false;
    } else std.unicode.utf8ValidateSlice(s);
    if (good or s.len > buf.len) return if (good) s else "?";
    for (buf[0..s.len], s) |*o, c| o.* = if (c < 0x20 or c >= 0x7f) '?' else c;
    return buf[0..s.len];
}

fn manyCard(p: Pen) void {
    const app = p.app;
    const c = p.c;
    const m = app.many orelse return;
    const g: Many = .at(app, m);
    m.top = std.math.clamp(m.top, 0, manyDeepest(app));
    p.fill(.{ .w = app.size[0], .h = app.size[1] }, Color.hex(0x050609).withAlpha(0.35));
    p.sheet.card(g.r, .{ .radius = 9, .exponent = round, .fill = c.popup, .border = c.raised(1) }, .{ .blur = 24, .dy = 8, .color = Color.black.withAlpha(0.2) });
    var buf: [512]u8 = undefined;
    _ = p.write(.{ .face = strong, .size = 14 }, g.r.x + many_pad, g.r.y + 22, c.ink, std.fmt.bufPrint(&buf, "Rename {d} {s}", .{ m.rows.len, m.what() }) catch "", null);
    for (manyFields(app, m), 0..) |maybe, n| if (maybe) |f| {
        field(p, f, (n == 1) == (m.how == .replace and m.second));
        if (f.field.text().len == 0) _ = p.write(f.style, f.x + 2, f.box.y + f.box.h / 2, c.faint, if (m.how == .pattern) "New name" else if (n == 0) "Find" else "Replace with", f.w);
    };
    if (m.uses(.number)) {
        const mid = g.from.y + 14;
        const wide = manyFrom(app);
        const at = g.from.right() + 6 - 28 - wide;
        const s = std.fmt.bufPrint(&buf, "{d:0>2}", .{m.start}) catch "";
        const style: text.Style = .{ .size = 12, .tabular = true };
        _ = p.write(style, at + (wide - width(app, style, s)) / 2, mid, c.label, s, null);
        p.writeEnd(small, at - 28 - 4, mid, c.secondary, "Starts at");
    }
    p.line(.{ .x = g.r.x + many_pad, .y = g.list.y - 1, .w = g.r.w - 2 * many_pad, .h = 1 }, .top, c.fine);
    p.line(g.foot, .top, c.fine);
    {
        p.sheet.clip(g.list);
        defer p.sheet.unclip();
        const from: usize = @trunc(@max(0, (m.top - 6) / many_row));
        for (m.rows[from..], from..) |*row, n| {
            const y = g.list.y + 6 - m.top + @as(f32, @floatFromInt(n)) * many_row;
            if (y >= g.list.bottom()) break;
            manyRow(p, row, .{ .x = g.list.x + many_pad, .y = y, .w = g.list.w - 2 * many_pad, .h = many_row });
        }
        const deepest = manyDeepest(app);
        if (deepest > 0) {
            const track = g.list.h - 8;
            const h = @max(28, track * g.list.h / (g.list.h + deepest));
            p.plate(.{ .x = g.list.right() - 6, .y = g.list.y + 4 + (track - h) * m.top / deepest, .w = 3, .h = h }, 1.5, c.secondary.withAlpha(0.25));
        }
    }
    var b: Buttons = .{};
    manyButtons(app, &b);
    const room = b.all()[b.n - 1].r.x - g.r.x - many_pad - 12;
    var said = m.say(&buf);
    // The first sentence is the one that counts.
    if (width(app, small, said) > room) if (std.mem.find(u8, said, ". ")) |end| {
        said = said[0 .. end + 1];
    };
    _ = p.write(small, g.r.x + many_pad, g.foot.y + 22.5, if (m.bad != null) c.ink else c.secondary, said, room);
    paintButtons(p, b.all());
}

fn manyRow(p: Pen, row: *const renames.Row, r: Rect) void {
    const app = p.app;
    const c = p.c;
    const mid = r.y + r.h / 2;
    const face_: Rect = .{ .x = r.x, .y = mid - 11, .w = 30, .h = 22 };
    const drawn = if (app.extras.pictured(&row.item)) if (app.extras.picture(&row.item, row.path, p.px(45))) |image| blk: {
        cover(p, image, face_, 3, false);
        break :blk true;
    } else false else false;
    if (!drawn) {
        var buf: [256]u8 = undefined;
        const names = iconOf(app, &row.item, &buf);
        drawIcon(p, &names, .{ .x = r.x + 4, .y = mid - 11, .w = 22, .h = 22 }, 1);
    }
    const x = face_.right() + 10;
    const half = r.x + @round(r.w / 2);
    _ = p.write(many_style, x, mid, c.secondary, row.item.shown, half - 26 - x);
    p.symbol(.forward, .{ .x = half - 20, .y = r.y, .w = 12, .h = r.h }, 12, c.faint);
    var buf: [256]u8 = undefined;
    const new = plainly(&buf, row.new);
    const bad = switch (row.fate) {
        .free, .same => false,
        else => true,
    };
    // One that can't be is crossed out: the line below says why.
    const ink = if (bad or row.fate == .same) c.secondary else c.ink;
    var at = half + 4;
    p.sheet.clip(.{ .x = at - 1, .y = r.y, .w = r.right() - at + 1, .h = r.h });
    defer p.sheet.unclip();
    const start = at;
    if (width(app, many_style, new) > r.right() - at) {
        at += p.write(many_style, at, mid, ink, new, r.right() - at);
    } else {
        var done: usize = 0;
        for (row.marks) |mark| {
            at += p.write(many_style, at, mid, ink, new[done..mark[0]], null);
            at += p.write(many_style, at, mid, if (bad) ink else c.hot, new[mark[0]..mark[1]], null);
            done = mark[1];
        }
        at += p.write(many_style, at, mid, ink, new[done..], null);
    }
    if (bad) p.fill(.{ .x = start, .y = mid, .w = at - start, .h = 1 }, ink);
}

/// How wide the button in the bar is that says `word`: it takes things out of an archive, or empties the trash.
pub fn wordWide(app: *const App, word: []const u8) f32 {
    return @ceil(width(app, .{ .face = strong, .size = 12 }, word)) + 2 * word_pad;
}

// ── The password of a drive or an archive ──

const unlock_w = 360;
const unlock_h = 154;

fn unlockAt(app: *const App) Rect {
    const w = @min(unlock_w, app.size[0] - 16);
    return .{ .x = @round((app.size[0] - w) / 2), .y = @round((app.size[1] - unlock_h) / 2), .w = w, .h = unlock_h };
}
fn unlockButtons(app: *const App, out: *Buttons) void {
    const u = app.unlock orelse return;
    const r = unlockAt(app);
    const said = if (u.state == .opening) "Unlocking" else "Unlock";
    const w = @ceil(width(app, .{ .face = strong, .size = 12 }, said)) + 2 * accept_pad;
    const go: Rect = .{ .x = r.right() - 10 - w, .y = r.bottom() - 36, .w = w, .h = 27 };
    out.add(.{ .r = go, .act = .unlock_go, .how = .accept, .words = said, .off = u.len == 0 or u.state == .opening });
    const no = @ceil(width(app, .{ .face = strong, .size = 12 }, "Cancel")) + 2 * word_pad;
    out.add(.{ .r = .{ .x = go.x - 8 - no, .y = go.y, .w = no, .h = 27 }, .act = .unlock_close, .how = .word, .words = "Cancel" });
}

fn unlockCard(p: Pen) void {
    const app = p.app;
    const c = p.c;
    const u = app.unlock orelse return;
    const r = unlockAt(app);
    p.fill(.{ .w = app.size[0], .h = app.size[1] }, Color.hex(0x050609).withAlpha(0.35));
    p.sheet.card(r, .{ .radius = 9, .exponent = round, .fill = c.popup, .border = c.raised(1) }, .{ .blur = 24, .dy = 8, .color = Color.black.withAlpha(0.2) });
    const title: text.Style = .{ .face = strong, .size = 14 };
    const x = r.x + many_pad;
    const wide = r.w - 2 * many_pad;
    const w = p.write(title, x, r.y + 24, c.ink, "Unlock ", null);
    _ = p.write(title, x + w, r.y + 24, c.ink, u.name, wide - w);
    const box: Rect = .{ .x = x, .y = r.y + 48, .w = wide, .h = 34 };
    p.sheet.box(box, .{ .radius = 5, .exponent = round, .fill = c.canvas, .border = .{ .width = 1, .color = if (u.state == .opening) c.edge else c.hot } });
    const mid = box.y + box.h / 2;
    const n = u.letters();
    if (n == 0) _ = p.write(.{ .size = 14 }, x + 12, mid, c.faint, "Password", null);
    // Of a long one the end shows, where the next letter goes.
    const pitch = 10;
    const fits: usize = @trunc((box.w - 24) / pitch);
    const seen = @min(n, fits);
    for (0..seen) |i| p.plate(.{ .x = x + 11 + @as(f32, @floatFromInt(i)) * pitch, .y = mid - 3, .w = 6, .h = 6 }, 3, if (u.state == .opening) c.secondary else c.ink);
    if (u.state != .opening) caret(p, x + 10 + @as(f32, @floatFromInt(seen)) * pitch, mid);
    if (u.state == .wrong) _ = p.write(small, x, box.bottom() + 15, c.ink, "That password is wrong", wide);
    var b: Buttons = .{};
    unlockButtons(app, &b);
    paintButtons(p, b.all());
}

// ── What is asked before something is deleted for good ──

fn askAt(app: *const App) Rect {
    const h = 112;
    // A long name makes it wider.
    const title = if (app.ask) |*a| @ceil(width(app, .{ .face = strong, .size = 14 }, a.words[0..a.len])) + 2 * many_pad + 2 else 0;
    const w = @min(@max(unlock_w, title), app.size[0] - 16);
    return .{ .x = @round((app.size[0] - w) / 2), .y = @round((app.size[1] - h) / 2), .w = w, .h = h };
}
fn askButtons(app: *const App, out: *Buttons) void {
    const a = app.ask orelse return;
    const r = askAt(app);
    const w = @ceil(width(app, .{ .face = strong, .size = 12 }, a.answers[0])) + 2 * accept_pad;
    const go: Rect = .{ .x = r.right() - 10 - w, .y = r.bottom() - 37, .w = w, .h = 27 };
    out.add(.{ .r = go, .act = .{ .answer = 0 }, .how = .accept, .words = a.answers[0] });
    const no = @ceil(width(app, .{ .face = strong, .size = 12 }, a.answers[1])) + 2 * word_pad;
    out.add(.{ .r = .{ .x = go.x - 8 - no, .y = go.y, .w = no, .h = 27 }, .act = .{ .answer = 1 }, .how = .word, .words = a.answers[1] });
}
fn askCard(p: Pen) void {
    const app = p.app;
    const c = p.c;
    if (!app.asksOnCard()) return;
    const a = &app.ask.?;
    const r = askAt(app);
    p.fill(.{ .w = app.size[0], .h = app.size[1] }, Color.hex(0x050609).withAlpha(0.35));
    p.sheet.card(r, .{ .radius = 9, .exponent = round, .fill = c.popup, .border = c.raised(1) }, .{ .blur = 24, .dy = 8, .color = Color.black.withAlpha(0.2) });
    const x = r.x + many_pad;
    const wide = r.w - 2 * many_pad;
    _ = p.write(.{ .face = strong, .size = 14 }, x, r.y + 24, c.ink, a.words[0..a.len], wide);
    _ = p.write(small, x, r.y + 47, c.secondary, a.more[0..a.more_len], wide);
    var b: Buttons = .{};
    askButtons(app, &b);
    paintButtons(p, b.all());
}

// ── The bottom bar ──

const word_pad = 7;
/// How wide the button over the files is, with this word on it and its sign.
pub fn overWide(app: *const App, word: []const u8) f32 {
    return @ceil(width(app, over_words, word)) + 2 * over_pad + 16 + 8;
}
const over_words: text.Style = .{ .face = strong, .size = 13 };
const over_pad = 16;
const accept_pad = 14;

/// Puts buttons side by side from the right.
const FromRight = struct {
    x: f32,
    y: f32,
    out: *Buttons,

    fn add(f: *FromRight, w: f32, gap: f32, b: Button) void {
        f.x -= w;
        var mine = b;
        mine.r = .{ .x = f.x, .y = f.y, .w = w, .h = 26 };
        f.out.add(mine);
        f.x -= gap;
    }
    fn word(f: *FromRight, app: *const App, gap: f32, s: []const u8, act: Act, on: bool) void {
        f.add(@ceil(width(app, .{ .face = strong, .size = 12 }, s)) + 2 * word_pad, gap, .{ .r = undefined, .act = act, .how = .word, .words = s, .on = on });
    }
};

fn footButtons(app: *const App, l: *const Layout, out: *Buttons) void {
    const between_small = 4;
    const what = app.showing();
    var f: FromRight = .{ .x = l.foot.right() - l.foot_pad[1], .y = l.foot.y + 5, .out = out };
    if (what == .ask) {
        const answers = app.ask.?.answers;
        var i = answers.len;
        while (i > 0) {
            i -= 1;
            f.word(app, between_small, answers[i], .{ .answer = @intCast(i) }, i == 0);
        }
        return;
    }
    // In a chooser these stand in a line of their own.
    var note = if (app.choosing == null) null else @as(?FromRight, .{ .x = f.x, .y = l.note.y + 5, .out = out });
    const strip = if (note) |*n| n else &f;
    if (app.choosing) |*c| {
        if (what == .note and app.note_undo) strip.word(app, l.foot_gap, "Undo", .undo, true);
        f.add(@ceil(width(app, .{ .face = strong, .size = 12 }, c.accept)) + 2 * accept_pad, between_small, .{ .r = undefined, .act = .accept, .how = .accept, .words = c.accept, .off = !ready(app) });
        f.word(app, l.foot_gap, "Cancel", .cancel, false);
        if (!l.over(.w655)) return if (hasFilter(app)) filterButton(app, l, &f);
    }
    if (l.panes != .columns) {
        f.add(28, between_small, .{ .r = undefined, .act = .{ .view = .grid }, .how = .small, .symbol = .grid, .on = l.view == .grid });
        f.add(28, l.foot_gap, .{ .r = undefined, .act = .{ .view = .list }, .how = .small, .symbol = .list, .on = l.view == .list });
        if (l.over(.w520)) f.x -= 1 + l.foot_gap; // the thin line
    }
    const word = if (l.view == .grid and l.over(.w520)) heading(app, app.sorted().key) else "";
    f.add(if (word.len == 0) 28 else @ceil(width(app, small, word)) + 16 + 6 + 12, l.foot_gap, .{ .r = undefined, .act = .sorting, .how = .small, .symbol = .sort, .words = word });
    if (l.over(.w655)) f.add(96, l.foot_gap, .{ .r = undefined, .act = .art, .how = .slider });
    if (app.choosing != null) return if (hasFilter(app)) filterButton(app, l, &f);

    const Quick = struct { Act, Symbol };
    var quick: [4]Quick = undefined;
    var n: usize = 0;
    if (app.picked() > 0 and app.inTrash()) {
        quick[0] = .{ .restore, .restore };
        n = 1;
    } else if (app.picked() > 0) {
        quick[0] = .{ .copy, .copy };
        n = 1;
        const one = app.looked();
        if (app.inArchive()) {
            // It can only be read.
        } else {
            quick[n] = .{ .rename, .edit };
            n += 1;
            // The desktop's own folders are not thrown away by one click.
            if (one == null or !isPlace(app, one.?)) {
                quick[n] = .{ .discard, .trash };
                n += 1;
            }
        }
    }
    if (app.can_paste and !app.isVirtual()) {
        quick[n] = .{ .paste, .paste };
        n += 1;
    }
    while (n > 0) {
        n -= 1;
        f.add(28, if (n == 0) l.foot_gap else between_small, .{ .r = undefined, .act = quick[n][0], .how = .small, .symbol = quick[n][1] });
    }
    if (app.transfers.shown(app.now)) {
        const n_jobs = app.transfers.jobsNow().len;
        const words_ = jobs_words[@min(n_jobs, jobs_words.len - 1)];
        const wide = jobDots(l) + @as(f32, if (jobDots(l) > 0) 10 else 0) + percent_w + 10 + @ceil(width(app, .{ .face = strong, .size = 12 }, words_));
        f.add(wide + 16, l.foot_gap, .{ .r = undefined, .act = .transfers, .how = .jobs, .words = words_, .on = app.transfers.open });
    }
    if (what == .note and app.note_undo) f.word(app, l.foot_gap, "Undo", .undo, true);
}

// ── What is going on ──

const jobs_words = blk: {
    var out: [jobs_mod.Worker.most + 1][]const u8 = undefined;
    for (&out, 0..) |*o, i| o.* = if (i == 1) "1 job" else std.fmt.comptimePrint("{d} jobs", .{i});
    break :blk out;
};
const job_style: text.Style = .{ .size = 12, .tabular = true };
const percent_w = 38;
/// From dot to dot.
const dot = 7;
fn jobDots(l: *const Layout) f32 {
    return if (l.over(.w655)) 12 * dot else 0;
}

/// Two rows of dots, `part` of them lit, filled from the left.
fn dots(p: Pen, r: Rect, part: f32) void {
    const k = p.sheet.scale.factor();
    // A whole number of pixels: every dot looks the same.
    const pitch = @max(2, @round(dot * k)) / k;
    const columns: usize = @trunc(@max(1, @floor(r.w / pitch)));
    const lit: usize = @trunc(@round(part * @as(f32, @floatFromInt(2 * columns))));
    const x0 = p.sheet.scale.snap(r.x) / k;
    const y0 = p.sheet.scale.snap(r.y) / k;
    for (0..2 * columns) |i| {
        const on = i < lit;
        const size = pitch * @as(f32, if (on) 0.68 else 0.4);
        const x = x0 + (@as(f32, @floatFromInt(i / 2)) + 0.5) * pitch;
        const y = y0 + (@as(f32, @floatFromInt(1 - i % 2)) + 0.5) * pitch;
        p.plate(.{ .x = x - size / 2, .y = y - size / 2, .w = size, .h = size }, size / 2, if (on) p.c.hot else p.c.faint.withAlpha(0.4));
    }
}

const job_h = 78;
const job_pad = 16;
const speed_h = 104;

/// The card over the files, and how many jobs it has room for.
fn jobCard(app: *const App) ?struct { r: Rect, n: usize, speed: bool } {
    if (!app.transfers.open) return null;
    const all = app.transfers.jobsNow();
    const l = app.layout();
    const speed = for (all) |*j| {
        if (j.bytes()) break true;
    } else false;
    const head: f32 = 46 + @as(f32, if (speed) speed_h else 0);
    const bottom = l.note.y - 8;
    const room = bottom - l.bar.bottom() - 8 - head - job_pad / 2;
    const n = @min(all.len, @as(usize, @trunc(@max(1, room / job_h))));
    const h = head + @as(f32, @floatFromInt(n)) * job_h + job_pad / 2;
    const w = @min(340, app.size[0] - 16);
    return .{ .r = .{ .x = app.size[0] - w - 8, .y = bottom - h, .w = w, .h = h }, .n = n, .speed = speed };
}
pub fn inCard(app: *const App, at: [2]f32) bool {
    return if (jobCard(app)) |c| c.r.contains(at[0], at[1]) else false;
}
fn jobAt(r: Rect, speed: bool, i: usize) Rect {
    return .{ .x = r.x + job_pad, .y = r.y + 46 + @as(f32, if (speed) speed_h else 0) + @as(f32, @floatFromInt(i)) * job_h, .w = r.w - 2 * job_pad, .h = job_h };
}

fn jobButtons(app: *const App, out: *Buttons) void {
    const card = jobCard(app) orelse return;
    out.add(.{ .r = .{ .x = card.r.right() - 38, .y = card.r.y + 10, .w = 28, .h = 28 }, .act = .transfers, .how = .small, .symbol = .close, .size = 14 });
    for (app.transfers.jobsNow()[0..card.n], 0..) |*j, i| {
        const r = jobAt(card.r, card.speed, i);
        var f: FromRight = .{ .x = r.right() + word_pad, .y = r.y + 42, .out = out };
        f.word(app, 0, "Stop", .{ .stop = j.id }, true);
        // A file on its way to a phone can't be held up in the middle.
        if (j.paused) f.word(app, 0, "Continue", .{ .carry_on = j.id }, false) else if (j.since == null and j.for_disk) f.word(app, 0, "Start now", .{ .hurry = j.id }, false) else if (j.since != null and j.bytes() and !phones.on(j.to.text())) f.word(app, 0, "Pause", .{ .pause = j.id }, false);
    }
}

fn jobsCard(p: Pen) void {
    const app = p.app;
    const c = p.c;
    const t = &app.transfers;
    const card = jobCard(app) orelse return;
    const all = t.jobsNow();
    p.sheet.card(card.r, .{ .radius = 9, .exponent = round, .fill = c.popup, .border = c.raised(1) }, .{ .blur = 24, .dy = 8, .color = c.shadow });
    const x = card.r.x + job_pad;
    var buf: [300]u8 = undefined;
    const w = p.write(.{ .face = strong, .size = 14 }, x, card.r.y + 24, c.ink, "Transfers", null);
    // Where to, when it is one place for all.
    const to = all[0].to.text();
    const same = for (all) |*j| {
        if (!std.mem.eql(u8, j.to.text(), to)) break false;
    } else to.len > 0;
    const more = all.len - card.n;
    const said = if (more > 0) std.fmt.bufPrint(&buf, "and {d} more", .{more}) catch "" else if (same) std.fmt.bufPrint(&buf, "to {s}", .{app.called(to)}) catch "" else "";
    _ = p.write(small, x + w + 10, card.r.y + 24.5, c.secondary, said, card.r.right() - 44 - x - w - 10);
    if (card.speed) speedAt(p, .{ .x = x, .y = card.r.y + 46, .w = card.r.w - 2 * job_pad, .h = speed_h - 14 });
    for (all[0..card.n], 0..) |*j, i| {
        p.sheet.part([2]usize{ 300, i });
        const r = jobAt(card.r, card.speed, i);
        const much = transfers.amount(j, &buf);
        const mw = width(app, job_style, much);
        p.writeEnd(job_style, r.right(), r.y + 9, c.label, much);
        var name: [32]u8 = undefined;
        _ = p.write(.{ .face = strong, .size = 13 }, r.x, r.y + 9, c.ink, transfers.name(j, &name), r.w - mw - 16);
        dots(p, .{ .x = r.x, .y = r.y + 23, .w = r.w, .h = 2 * dot }, j.part() orelse 0);
        var state: [64]u8 = undefined;
        _ = p.write(job_style, r.x, r.y + 55, c.secondary, transfers.state(t, j, &state), r.w * 0.6);
    }
    var b: Buttons = .{};
    jobButtons(app, &b);
    paintButtons(p, b.all());
}

/// How fast it goes: the number, and System Monitor's light for the last half minute.
fn speedAt(p: Pen, r: Rect) void {
    const app = p.app;
    const c = p.c;
    const t = &app.transfers;
    var buf: [32]u8 = undefined;
    const s = transfers.speedWords(t, &buf);
    const w = p.write(.{ .face = medium, .size = 24, .tabular = true }, r.x, r.y + 12, c.ink, s[0], null);
    const w2 = p.write(.{ .face = medium, .size = 13 }, r.x + w + 5, r.y + 16, c.label, s[1], null);
    _ = p.write(.{ .face = medium, .size = 13 }, r.x + w + 5 + w2, r.y + 16, c.label, "/s", null);

    if (t.known == 0) return;
    const box = (Rect{ .x = r.x, .y = r.y + 32, .w = r.w, .h = r.h - 32 }).snapped(p.sheet.scale);
    const d = box.snap(p.sheet.scale);
    var most: f32 = 1;
    for (t.all) |v| most = @max(most, v);
    var pic: light.Picture = .{ .width = d.width(), .height = d.height(), .scale = p.sheet.scale.factor(), .light = c.light, .tint = .{ .own = look.accent(app.look) }, .side = 4, .steps = transfers.steps, .blank = transfers.steps - t.known, .base = 6, .top = 6, .fine = 0.5, .paper = c.popup };
    for (0..transfers.steps) |i| {
        pic.all[i] = t.all[i] / most;
        // The first of them, where there are more.
        pic.one[i] = @min(pic.all[i], t.first[i] / most) * 0.6;
    }
    if (app.wave == null) app.wave = .{ .gpa = app.gpa };
    const painter = &app.wave.?;
    painter.paint(&pic) catch return;
    p.sheet.part(.speed);
    // It is painted anew in the same place: what is in it tells it from the last one.
    p.sheet.image(box, 0, 2, .{ .pixels = painter.pixels, .width = pic.width, .height = pic.height, .id = std.hash.Wyhash.hash(0, std.mem.sliceAsBytes(painter.pixels)) }, 1);
    const y = box.bottom() - pic.base - pic.all[transfers.steps - 1] * (box.h - pic.base - pic.top);
    p.plate(.{ .x = box.right() - 4 - 2.5, .y = y - 2.5, .w = 5, .h = 5 }, 2.5, if (c.light) c.cool else c.ink);
}

fn isPlace(app: *const App, i: *const list.Item) bool {
    if (!i.folder or i.full != null) return false;
    for (app.ownPlaces()) |p| if (std.mem.eql(u8, fs.baseName(p.path), i.name) and std.mem.eql(u8, fs.parentPath(p.path) orelse "", app.here.listing.path)) return true;
    return false;
}

/// Whether what is chosen can be handed over.
fn ready(app: *const App) bool {
    const c = &app.choosing.?;
    return switch (c.kind) {
        .save => std.mem.trim(u8, c.name.text(), " ").len > 0,
        .folder, .folders => !app.isVirtual() or app.picked() > 0,
        else => app.picked() > 0,
    };
}

fn hasFilter(app: *const App) bool {
    const c = &app.choosing.?;
    return c.filter < c.filters.len and !c.wantsFolder() and c.kind != .save;
}

/// Which files are shown, at the left.
fn filterButton(app: *const App, l: *const Layout, f: *FromRight) void {
    const c = &app.choosing.?;
    const name = c.filters[c.filter].name;
    const x = l.foot_pad[1];
    const w = @max(28, @min(@ceil(width(app, small, name)) + 12 + 6 + 14, f.x - x));
    f.out.add(.{ .r = .{ .x = x, .y = f.y, .w = w, .h = 26 }, .act = .filters, .how = .small, .words = name, .symbol = .expand, .size = 12 });
}

fn foot(p: Pen) void {
    const app = p.app;
    const l = p.l;
    p.fill(.{ .y = l.note.y, .w = l.foot.w, .h = l.note.h + l.foot.h }, p.c.canvas);
    p.line(.{ .y = l.note.y, .w = l.foot.w, .h = 1 }, .top, p.c.line);
    if (l.note.h > 0) p.line(l.foot, .top, p.c.fine);
    var b: Buttons = .{};
    footButtons(app, l, &b);
    for (b.all()) |x| if (x.act == .view and x.act.view == .list and l.over(.w520)) p.line(.{ .x = x.r.x - l.foot_gap - 1, .y = l.foot.y + 11, .w = 1, .h = 14 }, .left, p.c.edge);

    // The words, up to the first button of their line.
    p.sheet.part(.words);
    const what = app.showing();
    const line = if (l.note.h > 0) l.note else l.foot;
    var end = line.right() - l.foot_pad[1];
    for (b.all()) |x| if (x.r.y == line.y + 5) {
        end = @min(end, x.r.x - l.foot_gap);
    };
    const mid = line.y + (line.h + 1) / 2;
    const x = l.foot_pad[0];
    var buf: [400]u8 = undefined;
    switch (what) {
        .ask => _ = p.write(.{ .face = nav, .size = 12.5 }, x, mid, p.c.ink, app.ask.?.words[0..app.ask.?.len], end - x),
        .note => _ = p.write(small, x, mid, p.c.label, app.note[0..app.note_len], end - x),
        .files => {},
    }
    if (what != .files and app.choosing == null or what == .ask) return;
    const at = l.foot.y + (l.foot.h + 1) / 2;
    if (app.choosing) |*c| {
        if (!c.wantsFolder()) return;
        // The button takes what is picked, or this folder.
        const s = if (app.looked()) |i| i.shown else if (app.picked() > 1) many(&buf, app.picked(), "folder") else "This folder";
        var last = l.foot.right();
        for (b.all()) |o| if (o.r.y > l.foot.y) {
            last = @min(last, o.r.x - l.foot_gap);
        };
        _ = p.write(small, x, at, p.c.secondary, s, last - x);
        return;
    }
    status(p, x, mid, end, &buf);
}

/// What is picked, or how much there is.
fn status(p: Pen, x: f32, mid: f32, end: f32, buf: *[400]u8) void {
    const app = p.app;
    // What another window brings is of interest once it can be let go here.
    if (app.drag) |*d| if (d.row != null or taker(app) != null) return dragged(p, d, x, mid, end, buf);
    var size: [32]u8 = undefined;
    var room: [2][32]u8 = undefined;
    if (app.coming_()) |name| {
        const at = p.write(small, x, mid, p.c.secondary, "Opening ", null);
        _ = p.write(small, x + at, mid, p.c.secondary, name, @max(0, end - x - at));
        return;
    }
    const first = if (app.looked()) |i| i.shown else if (app.picked() > 0) many(buf, app.picked(), "item") else many(buf, app.here.order.items.len, if (app.here.find.text().len > 0 or app.here.kind != .any) "match" else "item");
    var more: [100]u8 = undefined;
    const second: []const u8 = if (app.looked()) |i| (if (i.folder) contents(app, i, &size) else list.size(&size, i.size)) else if (app.picked() > 0) (if (sizeOf(app) > 0) list.size(&size, sizeOf(app)) else "") else if (app.looking() == .on) "Still looking" else if (app.looking() == .most) "There are more" else if (app.here.space) |s| std.fmt.bufPrint(&more, "{s} free of {s}", .{ list.size(&room[0], s.free), list.size(&room[1], s.total) }) catch "" else "";
    const tail = if (second.len > 0) 21 + width(app, small, second) else 0;
    const w = p.write(small, x, mid, p.c.secondary, first, @max(0, end - x - tail));
    if (second.len == 0 or x + w + tail > end + 1) return;
    p.plate(.{ .x = x + w + 9, .y = mid - 0.5, .w = 1.5, .h = 1.5 }, 0.75, p.c.faint);
    _ = p.write(small, x + w + 21, mid, p.c.secondary, second, null);
}

/// What letting go would do: "Move Orbit.svg to Pictures". Where there isn't room for all of it,
/// the name gives way, not the folder.
fn dragged(p: Pen, d: *const drag_mod.Drag, x: f32, mid: f32, end: f32, buf: *[400]u8) void {
    const app = p.app;
    const what = if (d.things.len == 1) (if (d.row) |row| app.item(row).shown else fs.baseName(d.things[0].path)) else many(buf[0..40], d.things.len, "item");
    // Other apps never move what is in the trash.
    const copy = d.copies(app.mods.ctrl) or d.trashed and d.carrier == .desktop and app.pointer == null;
    const a = d.answer(app.mods.ctrl);
    if (a != null and a.? == .yes and a.?.yes == .pin) {
        const at = x + p.write(small, x, mid, p.c.ink, "Pin ", null);
        _ = p.write(small, at, mid, p.c.ink, what, @max(0, end - at));
        return;
    }
    const where: []const u8 = if (a != null and a.? == .yes) std.fmt.bufPrint(buf[40..], " to {s}", .{app.called(d.over.?.path())}) catch "" else "";
    const verb = if (copy) "Copy " else "Move ";
    const color = if (where.len > 0) p.c.ink else p.c.secondary;
    var at = x + p.write(small, x, mid, color, verb, null);
    const tail = width(app, small, where);
    at += p.write(small, at, mid, color, what, @max(0, end - at - tail));
    if (where.len > 0) {
        _ = p.write(small, at, mid, color, where, @max(0, end - at));
        return;
    }
    const hint = "Ctrl copies";
    if (copy or d.trashed or at + 21 + width(app, small, hint) > end) return;
    p.plate(.{ .x = at + 9, .y = mid - 0.5, .w = 1.5, .h = 1.5 }, 0.75, p.c.faint);
    _ = p.write(small, at + 21, mid, p.c.secondary, hint, null);
}

/// How far a long job is: in words, and as a line along the top of the bar.
// ── The menu ──

const menu_row = 31;
const menu_gap = 9;
const menu_style: text.Style = .{ .size = 13 };
const hint_style: text.Style = .{ .size = 11.5 };

/// How large a menu with these lines is.
pub fn menuSize(app: *const App, lines: []const app_mod.Line) [2]f32 {
    var w: f32 = 194;
    var h: f32 = 12;
    for (lines) |l| {
        const tail: f32 = if (l.hint.len > 0) 22 + width(app, hint_style, l.hint) else 0;
        w = @max(w, 12 + 18 + 26 + width(app, menu_style, l.words) + tail + @as(f32, if (l.on != null or l.more) 26 else 0));
        h += menu_row + @as(f32, if (l.gap) menu_gap else 0);
    }
    return .{ @ceil(w), h };
}

/// Where line `n` is.
pub fn lineAt(m: *const app_mod.Menu, n: usize) Rect {
    return lineIn(m.box, m.scroll, m.lines, n);
}
/// Where line `n` of the menu beside it is.
pub fn besideLine(m: *const app_mod.Menu, n: usize) Rect {
    return lineIn(m.beside.?.box, 0, m.openers, n);
}
fn lineIn(box: Rect, scroll: f32, lines: []const app_mod.Line, n: usize) Rect {
    var y = box.y + 6 - scroll;
    for (lines[0..n]) |l| y += menu_row + @as(f32, if (l.gap) menu_gap else 0);
    if (lines[n].gap) y += menu_gap;
    return .{ .x = box.x + 6, .y = y, .w = box.w - 12, .h = menu_row };
}

fn menu(p: Pen) void {
    const m = if (p.app.menu) |*m| m else return;
    panel(p, m.lines, m.box, m.from, m.when, m.scroll, .{ m.hover, if (m.beside) |b| b.line else null });
    if (m.beside) |b| panel(p, m.openers, b.box, lineAt(m, b.line), b.when, 0, .{ b.hover, null });
}

/// A menu's lines in `box`, which grew from `from` since `when`; those in `lit` stand out.
fn panel(p: Pen, lines: []const app_mod.Line, box: Rect, from_: Rect, when: u64, scroll: f32, lit: [2]?usize) void {
    const app = p.app;
    const c = p.c;
    const t = app.progress(when, 95 * ms);
    const alpha = 0.4 + 0.6 * t;
    // It grows out of what it was opened from.
    const s = 0.977 + 0.023 * t;
    const x = std.math.clamp(from_.x + from_.w / 2, box.x, box.right());
    const y = if (box.y >= from_.y) box.y else box.bottom();
    const r: Rect = .{ .x = x + (box.x - x) * s, .y = y + (box.y - y) * s, .w = box.w * s, .h = box.h * s };
    p.sheet.card(r, .{ .radius = 8, .exponent = round, .fill = c.popup.withAlpha(alpha), .border = c.raised(alpha) }, .{ .blur = 18, .dy = 5, .color = c.shadow.withAlpha(c.shadow.a * alpha) });
    p.sheet.clip(r.inset(1));
    defer p.sheet.unclip();
    for (lines, 0..) |l, i| {
        const b = lineIn(box, scroll, lines, i);
        if (l.gap) p.line(.{ .x = b.x + 6, .y = b.y - 5, .w = b.w - 12, .h = 1 }, .top, c.edge.withAlpha(alpha));
        if (l.picked) {
            p.plate(rowPlate(b), 5, c.picked.withAlpha(c.picked.a * alpha));
            p.mark(rowPlate(b));
        }
        if (lit[0] == i or lit[1] == i) p.plate(rowPlate(b), 5, c.hover);
        const mid = b.y + b.h / 2;
        if (l.symbol) |n| p.symbol(n, .{ .x = b.x + 9, .y = b.y, .w = 16, .h = b.h }, 16, c.secondary.withAlpha(alpha));
        var end = b.right() - 9;
        if (l.on) |n| {
            p.symbol(n, .{ .x = end - 14, .y = b.y, .w = 14, .h = b.h }, 14, c.hot.withAlpha(alpha));
            end -= 22;
        }
        if (l.more) {
            p.symbol(.forward, .{ .x = end - 12, .y = b.y, .w = 14, .h = b.h }, 14, c.secondary.withAlpha(alpha));
            end -= 22;
        }
        if (l.hint.len > 0) {
            p.writeEnd(hint_style, end, mid, c.secondary.withAlpha(alpha), l.hint);
            end -= width(app, hint_style, l.hint) + 12;
        }
        const from = b.x + 9 + @as(f32, if (l.symbol != null) 26 else 0);
        _ = p.write(menu_style, from, mid, c.ink.withAlpha(alpha), l.words, end - from);
    }
}

/// What is dragged, beside the pointer, while the desktop doesn't carry it. A plus when it would be
/// copied.
fn carried(p: Pen) void {
    const app = p.app;
    const c = p.c;
    const d = &(app.drag orelse return);
    if (d.carrier == .asked or d.carrier == .desktop) return;
    const at = app.pointer orelse return;
    // Outside the window there is nothing to be seen of it.
    if (!(Rect{ .w = app.size[0], .h = app.size[1] }).contains(at[0], at[1])) return;
    const alpha = app.progress(d.since, drag_mod.fade_ns);
    const side_: f32 = carried_px;
    const x = @round(@min(at[0] + 14, app.size[0] - side_ - 14));
    const y = @round(@min(at[1] + 14, app.size[1] - side_ - 10));
    const corner = held(p, d, .{ x, y }, alpha);
    if (d.copies(app.mods.ctrl) and !(d.over != null and (d.over.?.trash or d.over.?.at == .pin))) {
        const pill = badge(p, .{ .x = corner[0], .y = corner[1] - 10, .w = 18, .h = 18 }, alpha);
        for ([_]Rect{ .{ .x = pill.x + 5, .y = pill.y + 8, .w = 8, .h = 2 }, .{ .x = pill.x + 8, .y = pill.y + 5, .w = 2, .h = 8 } }) |bar_| p.plate(bar_, 0, c.hot_ink.withAlpha(alpha));
    }
}

/// The same for the desktop to carry, on a small surface of its own whose corner is at the
/// pointer. The pointer itself says whether it would be copied.
pub fn paintHeld(app: *App, canvas: *draw.Canvas) error{OutOfMemory}!void {
    var list_: draw.List = .init(app.gpa);
    defer list_.deinit();
    var sheet: Sheet = .{ .list = &list_, .scale = canvas.scale };
    const l = app.layout();
    const colors = look.colors(app.look);
    const p: Pen = .{ .app = app, .sheet = &sheet, .c = &colors, .l = &l };
    _ = held(p, &(app.drag orelse return), .{ 14, 14 }, 1);
    if (sheet.short) return error.OutOfMemory;
    draw.replayAll(canvas, &list_, .{ .text = app.renderer.textRenderer() });
}
/// How large that surface is: room for the shadow, the sheet behind and the number.
pub const held_px = 14 + carried_px + 18;

/// The picture of the one that was taken hold of, a sheet behind it when there are more, and how
/// many. Gives back where a sign at its bottom right goes.
fn held(p: Pen, d: *const drag_mod.Drag, at: [2]f32, alpha: f32) [2]f32 {
    const app = p.app;
    const c = p.c;
    const i = app.item(d.row.?);
    const side_: f32 = carried_px;
    const box: Rect = .{ .x = at[0], .y = at[1], .w = side_, .h = side_ };
    const several = d.things.len > 1;
    var top = box;
    const image = image: {
        var path: [std.os.linux.PATH_MAX]u8 = undefined;
        if (!app.extras.pictured(i)) break :image null;
        break :image app.extras.picture(i, pathIn(app, &path, i) orelse break :image null, smallPx(p));
    };
    if (image) |m| {
        // All of it, as large as the square allows.
        const iw: f32 = @floatFromInt(m.width);
        const ih: f32 = @floatFromInt(m.height);
        const k = side_ / @max(iw, ih);
        const w = @max(12, @round(iw * k));
        const h = @max(12, @round(ih * k));
        top = .{ .x = box.x, .y = box.y, .w = w, .h = h };
        if (several) p.sheet.box(top.offset(4, 4), .{ .radius = 4, .exponent = round, .fill = c.popup.withAlpha(alpha), .border = c.raised(alpha) });
        p.sheet.card(top, .{ .radius = 4, .exponent = round }, .{ .blur = 12, .dy = 3, .color = c.shadow.withAlpha(c.shadow.a * 0.7 * alpha) });
        const s = top.snap(p.sheet.scale);
        p.sheet.image(top, 4, round, app.scaled.get(m, s.width(), s.height()), 0.92 * alpha);
    } else {
        var buf: [256]u8 = undefined;
        const names = iconOf(app, i, &buf);
        if (several) drawIcon(p, &names, box.offset(5, 5), 0.45 * alpha);
        drawIcon(p, &names, box, 0.92 * alpha);
    }
    // Icons are narrower than their square.
    const right_ = if (image != null) top.right() - 8 else top.right() - 13;
    if (several) {
        var buf: [20]u8 = undefined;
        const style: text.Style = .{ .face = strong, .size = 11.5, .tabular = true };
        const s = std.fmt.bufPrint(&buf, "{d}", .{d.things.len}) catch unreachable;
        const w = width(app, style, s);
        const b = @max(18, @ceil(w + 11));
        const pill = badge(p, .{ .x = right_, .y = top.y - 8, .w = b, .h = 18 }, alpha);
        _ = p.write(style, pill.x + (pill.w - w) / 2, pill.y + pill.h / 2, c.hot_ink.withAlpha(alpha), s, null);
    }
    return .{ right_, top.bottom() };
}
/// A round sign on what is dragged, kept inside the window.
fn badge(p: Pen, at: Rect, alpha: f32) Rect {
    var r = at;
    r.x = @min(r.x, p.app.size[0] - r.w - 3);
    p.sheet.box(r.inset(-1.5), .{ .radius = 10.5, .exponent = round, .fill = p.c.canvas.withAlpha(alpha) });
    p.sheet.box(r, .{ .radius = 9, .exponent = round, .fill = p.c.hot.withAlpha(alpha) });
    return r;
}
const carried_px = 48;

/// The words beside a button: under one in the bar, above one at the bottom.
fn tip(p: Pen, all: []const Button) void {
    const app = p.app;
    const c = p.c;
    if (!app.tip.out or app.menu != null) return;
    const s, const box = for (all) |b| {
        if (std.meta.eql(b.r, app.tip.of.?)) if (tipOf(app, &b)) |s| break .{ s, tipBox(app, p.l, b.r, s) };
    } else return;
    const alpha = app.progress(app.tip.from.?, app_mod.Tip.fade_ns);
    p.sheet.card(box, .{ .radius = 6, .exponent = round, .fill = c.popup.withAlpha(alpha), .border = c.raised(alpha) }, .{ .blur = 10, .dy = 3, .color = c.shadow.withAlpha(c.shadow.a * 0.7 * alpha) });
    const mid = box.y + box.h / 2;
    const w = p.write(small, box.x + tip_pad, mid, c.ink.withAlpha(alpha), s.words, box.w - 2 * tip_pad);
    if (s.hint.len > 0) _ = p.write(tip_hint, box.x + tip_pad + w + 10, mid, c.secondary.withAlpha(alpha), s.hint, null);
}
const tip_pad = 9;
const tip_hint: text.Style = .{ .size = 11 };

pub fn tipBox(app: *const App, l: *const Layout, b: Rect, s: app_mod.Said) Rect {
    const w = @ceil(2 * tip_pad + width(app, small, s.words) + if (s.hint.len > 0) 10 + width(app, tip_hint, s.hint) else 0);
    const h = 26;
    return .{
        .x = @max(6, @min(@round(b.x + (b.w - w) / 2), app.size[0] - w - 6)),
        .y = if (b.y < l.bar.bottom()) l.bar.bottom() + 6 else if (b.y < l.tabs.bottom()) l.tabs.bottom() + 6 else l.foot.y - 6 - h,
        .w = w,
        .h = h,
    };
}

/// All that the window shows, from the back to the front.
pub fn write(app: *App, sheet: *Sheet) void {
    const l = app.layout();
    const colors = look.colors(app.look);
    const p: Pen = .{ .app = app, .sheet = sheet, .c = &colors, .l = &l };
    app.extras.begin();
    defer app.extras.end();
    app.scaled.begin();
    defer app.scaled.trim();
    // The whole of it, however its size is rounded.
    sheet.part(.ground);
    sheet.box(.{ .x = -1, .y = -1, .w = app.size[0] + 2, .h = app.size[1] + 2 }, .{ .fill = p.c.canvas });
    items(p);
    if (app.other()) |o| {
        const hand = app.here;
        app.here = o;
        defer app.here = hand;
        const theirs = app.layout();
        var q = p;
        q.l = &theirs;
        items(q);
        resting(q);
        p.line(if (theirs.pane.x > l.pane.x) l.pane else theirs.pane, .right, p.c.line);
    }
    sheet.part(.over_files);
    if (l.tabs.h > 0) p.line(l.tabs, .bottom, p.c.line);
    // Let go anywhere in it, for the folder shown.
    if (taker(app)) |at| if (at == .shown) sheet.box(app.layoutOf(app.under orelse app.here).items.inset(2), .{ .radius = 9, .exponent = round, .border = .{ .width = 1, .color = p.c.hot.withAlpha(0.75) } });
    sheet.part(.side);
    side(p);
    sheet.part(.info);
    info(p);
    // New panes come in out of the background.
    const t = app.progress(app.swapped, 115 * ms);
    sheet.part(.bar);
    bar(p);
    sheet.part(.foot);
    foot(p);
    var b: Buttons = .{};
    buttons(app, &l, &b);
    paintButtons(p, b.all());
    sheet.part(.fields);
    pinning(p);
    if (editing(app, &l)) |f| {
        p.sheet.clip(if (app.editing == .name) l.items else l.bar);
        defer p.sheet.unclip();
        field(p, f, true);
    }
    if (saveName(app, &l)) |f| field(p, f, app.choosing.?.typing);
    sheet.part(.swap);
    if (t < 1) p.fill(.{ .y = l.bar.bottom(), .w = app.size[0], .h = l.note.y - l.bar.bottom() }, p.c.canvas.withAlpha(0.2 * (1 - t)));
    sheet.part(.jobsCard);
    jobsCard(p);
    sheet.part(.tip);
    tip(p, b.all());
    sheet.part(.carried);
    carried(p);
    sheet.part(.menu);
    menu(p);
    sheet.part(.peek);
    peek(p);
    sheet.part(.manyCard);
    manyCard(p);
    sheet.part(.unlockCard);
    unlockCard(p);
    sheet.part(.askCard);
    askCard(p);
}
