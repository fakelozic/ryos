//! All wallpapers: a large window of their own, so that hundreds of them find room. It is a second one of this
//! program (`ryo-settings walls`), and shares everything with Settings: what is chosen here is seen there.

const std = @import("std");
const zui = @import("zui");
const look = @import("../look.zig");
const kit = @import("../kit.zig");
const pal = @import("pal.zig");
const parts = @import("parts.zig");
const state = @import("state.zig");
const view = @import("view.zig");
const Id = state.Id;
const View = parts.View;
const faces = parts.faces;
const Rect = zui.draw.Rect;
const Color = zui.draw.Color;

pub const largest = [2]u32{ 1320, 900 };
pub const min_size = [2]u32{ 720, 480 };
/// Above the pictures: the window's name and the search.
pub const head = 64;
const rail = 216;
const step = 38;

/// Where the pictures are: how many beside each other, and how large each.
const Grid = struct {
    columns: usize,
    w: f32,
    h: f32,

    const least = 236;
    const gap = 16;

    fn of(room: f32) Grid {
        const n = @max(1, @floor((room + gap) / (least + gap)));
        const w = (room - gap * (n - 1)) / n;
        return .{ .columns = @intFromFloat(n), .w = w, .h = w / 1.78 };
    }
    fn high(g: *const Grid, n: usize) f32 {
        const rows: f32 = @floatFromInt((n + g.columns - 1) / g.columns);
        return if (n == 0) 0 else rows * (g.h + gap) - gap;
    }
};

pub fn build(v: *View) void {
    const s = v.s;
    const p = v.p;
    kit.element(v.ui, "ground");
    kit.box(v.ui, .{ .x = 0, .y = 0, .w = v.w, .h = v.h }, .{ .fill = p.pop });
    kit.box(v.ui, .{ .x = 0, .y = 0, .w = rail, .h = v.h }, .{ .fill = p.ink.withAlpha(0.03) });
    const thin = kit.thin(v.ui);
    kit.box(v.ui, .{ .x = rail - thin, .y = 0, .w = thin, .h = v.h }, .{ .fill = p.hair });

    const bar = v.ui.handle("title bar", .{ .x = 0, .y = 0, .w = v.w, .h = head });
    view.taken(v, bar);
    kit.element(v.ui, "title bar");
    _ = v.put(faces.page, "Wallpapers", 22, 32, .left, null, p.ink);

    // From the right: close, add, and what is left is the search.
    if (view.tool(v, .close, .close, .{ .x = v.w - 42, .y = 18, .w = 28, .h = 28 }, true)) s.asks.close = true;
    const add = "Add images…";
    const add_x = v.w - 52 - v.buttonWidth(add, true);
    const field: Rect = .{ .x = rail + 22, .y = 13, .w = @min(340, add_x - 10 - rail - 22), .h = 38 };
    search(v, field);
    shelves(v);
    if (v.buttonOn(.{ .what = .add }, add_x, 32, 32, add, .plus, true, true)) v.does(.{ .set = .{ .id = .{ .what = .add }, .v = .press } });
    pictures(v, .{ .x = rail, .y = head, .w = v.w - rail, .h = v.h - head });
    said(v);
}

fn search(v: *View, r: Rect) void {
    const s = v.s;
    const id: Id = .{ .what = .search };
    _ = s.stop(id, r);
    const on = s.focused(id);
    const some = s.field.text().len > 0;
    kit.element(v.ui, "search ground");
    v.box(r, look.inner, if (v.p.light) v.p.flat else Color.black.withAlpha(0.2), if (on) v.p.cool else null);
    if (on) v.box(.{ .x = r.x - 1, .y = r.y - 1, .w = r.w + 2, .h = r.h + 2 }, look.inner + 1, .transparent, v.p.cool);
    v.sign(.lens, r.x + 20, r.y + 19, v.p.sub);
    v.typing("search", r, 40, if (some) 40 else 10, faces.search, &s.field, "Search wallpapers", on);
    if (some and view.tool(v, .clear, .close, .{ .x = r.right() - 33, .y = r.y + 5, .w = 28, .h = 28 }, true)) {
        s.clearSearch();
        v.ui.refresh();
    }
}

fn shelves(v: *View) void {
    const s = v.s;
    const id: Id = .{ .what = .nav };
    const act = s.stop(id, .{ .x = 10, .y = head, .w = rail - 20, .h = 36 });
    const all = std.enums.values(state.Shelf);
    const at = @backingInt(s.shelf);
    if (act) |a| {
        const next: usize = switch (a) {
            .up, .less => at -| 1,
            .down, .more => @min(all.len - 1, at + 1),
            .first => 0,
            .last => all.len - 1,
            .press => at,
        };
        if (next != at) v.does(.{ .shelf = all[next] });
    }
    var y: f32 = head;
    for (all) |q| {
        if (q == .landscape) {
            kit.level(v.ui, 20, y + 7, rail - 40, v.p.hair);
            y += 17;
        }
        const r: Rect = .{ .x = 10, .y = y, .w = rail - 20, .h = 36 };
        const k = kit.pressN(v.ui, "shelf", @backingInt(q), r);
        kit.elementN(v.ui, "shelf", @backingInt(q));
        const picked = q == s.shelf;
        if (picked) {
            v.box(r, pal.button, v.p.on, null);
            kit.box(v.ui, .{ .x = r.x, .y = r.y + 10, .w = 2, .h = 16 }, .{ .radius = 1, .fill = v.p.hot });
        } else if (k.over or k.down) v.box(r, pal.button, v.p.over, null);
        _ = v.put(faces.search, q.title(), r.x + 12, r.y + 18, .left, null, if (picked or k.over) v.p.ink else v.p.txt);
        var b: [12]u8 = undefined;
        _ = v.put(faces.many, std.fmt.bufPrint(&b, "{d}", .{s.shelved(q)}) catch "", r.right() - 12, r.y + 18, .right, null, v.p.sub);
        if (picked) v.ring(id, r, pal.button);
        if (k.hit) {
            s.take(id);
            if (!picked or s.field.text().len > 0) v.does(.{ .shelf = q });
        }
        y += step;
    }
}

fn pictures(v: *View, area: Rect) void {
    const s = v.s;
    const all = s.wallsNow();
    const order = s.shelfNow();
    const left = area.x + 22;
    const g: Grid = .of(area.w - 44);
    s.columns = g.columns;
    const at = s.scroll.begin(v.ui, v.app, area, 4 + g.high(order.len) + 24);
    if (s.scroll.most == 0) kit.clip(v.ui, area);
    if (order.len == 0) nothing(v, left, area.y + 4 + 22);
    const now = s.choices().wall.name;
    for (order, 0..) |i, j| {
        const column: f32 = @floatFromInt(j % g.columns);
        const line: f32 = @floatFromInt(j / g.columns);
        const r: Rect = .{ .x = left + column * (g.w + Grid.gap), .y = area.y + 4 + line * (g.h + Grid.gap) - at, .w = g.w, .h = g.h };
        view.card(v, &all[i], i, r, std.mem.eql(u8, all[i].slice(), now));
    }
    v.app.seen = null;
    kit.unclip(v.ui);
    view.pageBar(v, area, at);
    view.reveal(v, area);
}

fn nothing(v: *View, x: f32, y: f32) void {
    kit.element(v.ui, "nothing");
    var b: [1200]u8 = undefined;
    const typed = std.mem.trim(u8, v.s.field.text(), " ");
    const words = if (typed.len > 0) std.fmt.bufPrint(&b, "No wallpaper is called “{s}”.", .{typed}) catch "" else if (v.s.shelf == .own) "Images you add are shown here." else "Nothing yet.";
    _ = v.lines(faces.search, words, x, y, v.w - 22 - x, 22, v.p.sub);
}

/// What just happened, in the middle below, and the way back.
fn said(v: *View) void {
    const s = v.s;
    if (s.snack.until <= s.app.time) return;
    const undo: Id = .{ .what = .undo };
    const can = s.snack.undo != null;
    const button = if (can) v.buttonWidth("Undo", false) + 14 else 0;
    const wide = v.w - rail;
    const words = s.snack.words.slice();
    const room = @min(v.wide(faces.search, words), wide - 32 - 24 - button);
    const w = 16 + room + 8 + button + 8;
    const r: Rect = .{ .x = @round(rail + (wide - w) / 2), .y = v.h - 18 - 48, .w = @ceil(w), .h = 48 };
    // Nothing under it can be pressed through it.
    _ = v.ui.handle("snack", r);
    kit.element(v.ui, "snack");
    v.ui.list.box(r, .{ .radius = look.round, .exponent = look.exponent, .fill = v.p.pop }, .{ .dy = look.near.down, .blur = look.near.blur, .color = v.p.shade }) catch |e| v.ui.fail(e);
    v.box(r, look.round, .transparent, v.p.edge);
    _ = v.put(faces.search, words, r.x + 16, r.y + 24, .left, room + 1, v.p.txt);
    if (can and v.buttonOn(undo, r.right() - 8 - v.buttonWidth("Undo", false), r.y + 24, 32, "Undo", null, true, true)) v.does(.{ .set = .{ .id = undo, .v = .press } });
}
