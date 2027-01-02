//! What is where in the window, in logical pixels, from its size and what it shows. Drawing and
//! clicks both ask here, so they can't disagree. What depends on how wide words are (the path, the
//! bottom bar) is worked out in draw.zig from these boxes.
//!
//! The numbers are the design's (design/navigation.html), which gets tighter at widths of 800,
//! 655, 520 and 345.

const std = @import("std");
const zui = @import("zui");
const Rect = zui.draw.Rect;

/// Side panes: the places, the folder above and a preview, or none.
pub const Panes = enum { places, columns, none };
pub const View = enum { list, grid };

/// A row's painted plate is this much smaller than the row above and below, so that two of them
/// never touch. The whole row can be clicked.
pub const plate = 2;
/// Between the painted plates of two rows.
pub const gap = 2 * plate;

const logo_size = @import("shared").logo.size;

pub const Ask = struct {
    size: [2]f32,
    panes: Panes = .places,
    view: View = .list,
    /// The folder can take new folders.
    makes: bool = true,
    /// How wide the button is that takes things out of an archive; 0: there is none.
    word: f32 = 0,
    /// How wide the button is that lies over the files at their lower right; 0: there is none.
    over: f32 = 0,
    /// A second line above the bottom bar (a note while another app asks for a file).
    notes: bool = false,
    /// The places have a preview beside them too, where there is room.
    preview: bool = false,
    /// How large a grid's icons are asked to be: one of `stops`.
    art: f32 = usual,
    /// And the icons in a list's rows: one of `row_stops`.
    row_art: f32 = usual_row,
    /// How wide the preview was made; null: as it usually is.
    info: ?f32 = null,
    /// There are several tabs: they stand in a line of their own over the files.
    tabs: bool = false,
    /// There is a button for a second folder, where the window is `roomy`.
    splits: bool = false,
    /// Two folders stand side by side, in a `roomy` window, and the boxes are for the left one (0) or the right.
    side: ?u1 = null,
    /// It is a window of our own. The one that asks for a file for another app has no icon of ours.
    own: bool = true,
    /// How far what changes at each width is on its way; null: it is all there.
    amounts: ?Amounts = null,
};

/// How much is there of what only wider windows have, from 0 to 1: one for each width where the design changes. A window
/// that is made narrower passes a width in one picture, and what changes there closes over several.
pub const Amounts = struct {
    /// In the order of `Wide`: what there is over 800, 655, 520 and 345.
    over: [4]f32,
    /// The larger rows of a large window.
    large: f32,

    /// Those of a window of this size when nothing moves.
    pub fn settled(size: [2]f32) Amounts {
        var a: Amounts = .{ .over = undefined, .large = if (size[0] >= 1200 and size[1] >= 760) 1 else 0 };
        for (&a.over, widths) |*o, w| o.* = if (size[0] > w) 1 else 0;
        return a;
    }
    /// From these to `b`, `t` of the way.
    pub fn mix(a: Amounts, b: Amounts, t: f32) Amounts {
        var m: Amounts = .{ .over = undefined, .large = blend(a.large, b.large, t) };
        for (&m.over, a.over, b.over) |*o, x, y| o.* = blend(x, y, t);
        return m;
    }
    /// Of a value for each `Wide`, the one that holds now.
    fn at(a: Amounts, v: [5]f32) f32 {
        var now = v[4];
        for (0..4) |i| now = blend(now, v[3 - i], a.over[3 - i]);
        return now;
    }
};
/// Where the design changes.
const widths = [4]f32{ 800, 655, 520, 345 };

/// Exactly `a` at 0 and exactly `b` at 1.
fn blend(a: f32, b: f32, t: f32) f32 {
    return a * (1 - t) + b * t;
}

/// Whether two folders side by side have room in a window this wide.
pub fn roomy(w: f32) bool {
    return w > 655;
}

/// How large a grid's icons can be, and how large they are at first.
pub const stops = [_]f32{ 48, 56, usual, 80, 96, 112, 128, 144, 160, 176, 192 };
pub const usual = 66;
/// The same for a list's. What is usual there is a little smaller in a narrow window.
pub const row_stops = [_]f32{ 16, 20, usual_row, 32, 40, 48, 56, 64 };
pub const usual_row = 26;

pub fn stopsOf(view: View) []const f32 {
    return if (view == .grid) &stops else &row_stops;
}

pub const Layout = struct {
    /// The width class: what the design changes at 800, 655, 520 and 345.
    wide: Wide,
    panes: Panes,
    view: View,

    // ── The bar ──
    bar: Rect,
    /// The app's own icon, before everything else.
    logo: ?Rect,
    back: Rect,
    forward: ?Rect,
    up: ?Rect,
    toggle: Rect,
    /// The thin upright lines, by their left edge.
    rule: ?f32,
    path: Rect,
    search: Rect,
    new_folder: ?Rect,
    /// The button that takes things out of an archive, in its place.
    word: ?Rect,
    /// The button over the files. They can be scrolled out from under it.
    above: ?Rect,
    /// The button for a second folder.
    second: ?Rect,
    tools_rule: ?f32,
    more: Rect,
    /// Minimize, maximize and close.
    window: zui.ui.WindowButtons,

    // ── Between the bars ──
    /// The line with the tabs, over the files and the preview; nothing high with only one.
    tabs: Rect,
    /// The places, or the folder above; its last pixel is a line.
    side: Rect,
    /// The files, with their headings.
    pane: Rect,
    /// Empty in a grid.
    headings: Rect,
    items: Rect,
    /// The preview; its first pixel is a line.
    info: Rect,
    /// How wide it usually is in this window.
    usual_info: f32,
    /// How tall the preview's title is: the headings', also beside a grid, which has none.
    title: f32,

    /// One of two folders side by side: it has its name over it, also in a grid.
    split: bool,

    // ── The bottom ──
    note: Rect,
    foot: Rect,
    /// Between things in the bottom bar.
    foot_gap: f32,
    foot_pad: [2]f32,

    // ── Sizes ──
    row: f32,
    /// How high a row usually is: the folders beside keep to it.
    usual_high: f32,
    /// From the pane's side to the first letter of a heading.
    edge: f32,
    place: f32,
    /// How large the icons of the places are. They grow with the window.
    place_icon: f32,
    place_text: f32,
    place_pad: f32,
    place_gap: f32,
    side_pad: [2]f32,
    /// In the list: how wide the size and the date are; 0 for not shown.
    size_w: f32,
    when_w: f32,
    /// And whether they are said: not while the room for them opens or closes.
    size_seen: bool,
    when_seen: bool,
    column_gap: f32,
    icon: f32,
    icon_gap: f32,
    /// In a grid.
    across: usize,
    cell: [2]f32,
    art: f32,
    grid_pad: f32,

    pub const Wide = enum { full, w800, w655, w520, w345 };

    /// Whether the window is `w` or wider still.
    pub fn over(l: *const Layout, w: Wide) bool {
        return @backingInt(l.wide) < @backingInt(w);
    }

    // ── Items ──

    /// Where item `i` is before scrolling.
    pub fn item(l: *const Layout, i: usize) Rect {
        if (l.view == .grid) {
            const x: f32 = @floatFromInt(i % l.across);
            const y: f32 = @floatFromInt(i / l.across);
            return .{ .x = l.items.x + l.grid_pad + x * (l.cell[0] + gap), .y = l.items.y + l.grid_pad + y * l.pitch(), .w = l.cell[0], .h = l.cell[1] };
        }
        return .{ .x = l.items.x + side_inset, .y = l.items.y + list_pad + @as(f32, @floatFromInt(i)) * l.row, .w = l.items.w - 2 * side_inset, .h = l.row };
    }

    /// From one line of items to the next.
    pub fn pitch(l: *const Layout) f32 {
        return if (l.view == .grid) l.cell[1] + grid_gap(l) else l.row;
    }

    fn grid_gap(l: *const Layout) f32 {
        return if (l.over(.w655)) 6 else gap;
    }

    fn padding(l: *const Layout) f32 {
        return if (l.view == .grid) l.grid_pad else list_pad;
    }

    /// The item at `p` when scrolled down by `scroll`, of `n`.
    pub fn itemAt(l: *const Layout, p: [2]f32, scroll: f32, n: usize) ?usize {
        if (!l.items.contains(p[0], p[1])) return null;
        const line = l.lineAt(p[1], scroll) orelse return null;
        for (line * l.across..(line + 1) * l.across) |i| if (i < n and l.item(i).offset(0, -scroll).contains(p[0], p[1])) return i;
        return null;
    }

    /// The line of items at or above the height `y`; null above the first.
    pub fn lineAt(l: *const Layout, y: f32, scroll: f32) ?usize {
        const at = (y - l.items.y - l.padding() + scroll) / l.pitch();
        return if (at < 0) null else @trunc(at);
    }

    /// How tall `n` items are, all told.
    pub fn tall(l: *const Layout, n: usize) f32 {
        const lines: f32 = @floatFromInt(std.math.divCeil(usize, n, l.across) catch unreachable);
        const under: f32 = if (l.above) |r| l.items.bottom() - r.y else 0;
        return 2 * l.padding() + lines * l.pitch() - (if (l.view == .grid) l.grid_gap() else 0) + under;
    }

    /// The most `n` items can be scrolled down.
    pub fn deepest(l: *const Layout, n: usize) f32 {
        return @max(0, l.tall(n) - l.items.h);
    }

    /// The icon in an item's row, or where it is in a grid's cell.
    pub fn iconIn(l: *const Layout, r: Rect) Rect {
        if (l.view == .grid) return .{ .x = r.x + (r.w - l.art) / 2, .y = r.y + 9, .w = l.art, .h = l.art };
        return .{ .x = r.x + l.rowPad(), .y = r.y + (r.h - l.icon) / 2, .w = l.icon, .h = l.icon };
    }

    /// Where a picture stands instead of the icon at `r`: wider than that in a grid.
    pub fn pictureIn(l: *const Layout, r: Rect) Rect {
        if (l.view != .grid) return r;
        const w = l.pictureWide();
        return .{ .x = r.x + (r.w - w) / 2, .y = r.y + @round(l.art / 22), .w = w, .h = @round(l.art * 60 / usual) };
    }
    pub fn pictureWide(l: *const Layout) f32 {
        return if (l.view == .grid) widest(l.art) else l.icon;
    }
    fn widest(art: f32) f32 {
        return @round(art * 83 / usual);
    }

    fn rowPad(l: *const Layout) f32 {
        if (l.panes == .columns) return if (l.over(.w520)) 6 else 4;
        return if (l.over(.w345)) l.edge - side_inset else 2;
    }

    pub fn rowEnd(l: *const Layout) f32 {
        if (l.panes == .columns) return l.rowPad();
        return if (l.over(.w345)) l.edge - gap else 2;
    }

    /// The name's box: beside the icon as far as the next column, or two lines under it.
    pub fn nameIn(l: *const Layout, r: Rect) Rect {
        if (l.view == .grid) return .{ .x = r.x + 5, .y = r.y + 9 + l.art + 8, .w = r.w - 10, .h = r.h - 9 - l.art - 8 - 2 };
        const x = l.iconIn(r).right() + l.icon_gap;
        return .fromCorners(x, r.y, @max(x, l.sizeEnd(r) - l.size_w - l.column_gap * @min(1, l.size_w / narrowest_size)), r.bottom());
    }

    /// The right end of the size column, and of the date's.
    pub fn sizeEnd(l: *const Layout, r: Rect) f32 {
        return l.whenEnd(r) - l.when_w - l.column_gap * @min(1, l.when_w / narrowest_when);
    }
    pub fn whenEnd(l: *const Layout, r: Rect) f32 {
        // In columns a folder's arrow stands there.
        return r.right() - l.rowEnd() - (if (l.panes == .columns) l.chevron() else 0);
    }
    pub fn chevron(l: *const Layout) f32 {
        return if (l.over(.w520)) 25 else 14;
    }

    // ── The side ──

    /// The side pane's things, one under another, before scrolling. `groups` tells the places
    /// apart: a line is drawn between two groups, and the last group is at the bottom.
    pub fn placeAt(l: *const Layout, groups: []const Group, i: usize) Rect {
        var y = l.side.y + l.side_pad[0];
        if (groups[i] == .disks) {
            const at = std.mem.findScalar(Group, groups, .disks).?;
            if (at > 0) y = l.placeAt(groups[0..at], at - 1).bottom() + @as(f32, if (l.over(.w520)) 10 else 0);
            const rest: f32 = @floatFromInt(groups.len - at);
            y = @max(y, l.side.bottom() - side_end - rest * l.place) + @as(f32, @floatFromInt(i - at)) * l.place;
        } else for (groups[0..i], groups[1 .. i + 1]) |a, b| {
            y += l.place + @as(f32, if (a != b) cut else 0);
        }
        return .{ .x = l.side.x + l.side_pad[1], .y = y, .w = l.side.w - 2 * l.side_pad[1], .h = l.place };
    }

    /// How tall the side pane's things are.
    pub fn placesTall(l: *const Layout, groups: []const Group) f32 {
        return l.placeAt(groups, groups.len - 1).bottom() + side_end - l.side.y;
    }

    /// The folder above (0) and the folders in it, in columns.
    pub fn siblingAt(l: *const Layout, i: usize) Rect {
        return .{ .x = l.side.x + side_inset, .y = l.side.y + l.headings.h + list_pad + (@as(f32, @floatFromInt(i)) - 1) * l.usual_high, .w = l.side.w - 2 * side_inset, .h = l.usual_high };
    }
};

pub const Group = enum { mine, pinned, folders, work, disks };

/// From the pane's side to a row's.
const side_inset = 7;
/// Above the first row.
const list_pad = 6;
/// The line between two groups of places, and the room round it.
const cut = 19;
const side_end = 9;
/// How high the button over the files is, and how far from the corner.
const over_high = 36;
const over_pad = 18;

pub fn of(a: Ask) Layout {
    const w = a.size[0];
    const h = a.size[1];
    const wide: Layout.Wide = for (widths, 0..) |least, i| {
        if (w > least) break @fromBackingInt(@as(@typeInfo(Layout.Wide).@"enum".tag_type, @intCast(i)));
    } else .w345;
    const now = a.amounts orelse Amounts.settled(a.size);
    // How much of what isn't in a small window is there, and of what only the two widest have.
    const roomier = now.over[2];
    const widest = now.over[1];
    const columns = a.panes == .columns;
    const view: View = if (columns) .list else a.view;

    // The same in every app.
    const top = 36;
    const foot = @round(now.at(.{ 36, 35, 35, 36, 36 }));
    // Only where the larger rows leave room for some disks too.
    const rail = @round(blend(now.at(.{ 192, 161, 144, 120, 105 }), 212, now.large));
    const small = wide == .w520 or wide == .w345;

    // The bar, from both ends.
    const button = 30;
    const y = (top - button) / 2;
    const pad = now.at(.{ 12, 8, 8, 5, 5 });
    const step = now.at(.{ 8, 7, 7, 2, 2 });
    var x = pad;
    // In a small window the buttons need the room. What goes is gone at once and its room closes after it; what
    // comes gets its room first. So nothing ever lies over something else.
    var logo: ?Rect = null;
    if (a.own) {
        if (roomier == 1) logo = .{ .x = x, .y = (top - logo_size) / 2, .w = logo_size, .h = logo_size };
        x += @round((logo_size + 6) * roomier);
    }
    const back: Rect = .{ .x = x, .y = y, .w = button, .h = button };
    // As wide as the pane under it, less the line.
    const toggle: Rect = .{ .x = @round(blend(back.right(), rail - step - button, roomier)), .y = y, .w = button, .h = button };
    const forward: ?Rect = if (!small and back.right() + button <= toggle.x) back.offset(button, 0) else null;
    const up: ?Rect = if (widest == 1 and back.right() + 2 * button <= toggle.x) back.offset(2 * button, 0) else null;
    x = @round(toggle.right() + step + (1 + step) * roomier);
    const own: zui.ui.WindowButtons = .{ .width = w, .high = top };
    var end = w - own.room() - now.at(.{ 6, 5, 5, 3, 0 }) - button;
    const more: Rect = .{ .x = end, .y = y, .w = button, .h = button };
    const tools_rule: ?f32 = if (widest == 1) end - 5 else null;
    end -= @round(9 * widest);
    var second: ?Rect = null;
    if (a.splits) {
        end -= @round(button * widest);
        if (widest == 1) second = .{ .x = end, .y = y, .w = button, .h = button };
    }
    var new_folder: ?Rect = null;
    if (a.makes) {
        end -= @round(button * roomier);
        if (roomier == 1) new_folder = .{ .x = end, .y = y, .w = button, .h = button };
    }
    var word: ?Rect = null;
    if (a.word > 0) {
        end -= @round((a.word + 3) * roomier);
        if (roomier == 1) word = .{ .x = end, .y = (top - 26) / 2, .w = a.word, .h = 26 };
        end -= @round(3 * roomier);
    }
    end -= button;

    const floor = h - foot;
    const note: Rect = .{ .y = floor - @as(f32, if (a.notes) foot else 0), .w = w, .h = if (a.notes) foot else 0 };
    const mid: Rect = .fromCorners(0, top, w, @max(top, note.y));
    const side_w = if (a.panes == .none) 0 else @min(if (columns) @round(rail * roomier) else rail, w);
    const preview = a.preview and a.panes == .places and widest > 0;
    const usual_info = if (columns or preview) @round(w * now.at(.{ 0.34, 0.32, 0.30, 0.40, 0.40 })) else 0;
    const whole_info = if (a.info != null and usual_info > 0) within(a.info.?, usual_info, w - side_w, small) else usual_info;
    const info_w = if (preview) @round(whole_info * widest) else whole_info;
    const tabs: Rect = .{ .x = side_w, .y = mid.y, .w = w - side_w, .h = if (a.tabs) @min(top, mid.h) else 0 };
    var pane: Rect = .fromCorners(side_w, tabs.bottom(), @max(side_w, w - info_w), mid.bottom());
    if (a.side) |which| {
        const half = @round(pane.w / 2);
        pane = if (which == 0) .{ .x = pane.x, .y = pane.y, .w = half, .h = pane.h } else .{ .x = pane.x + half, .y = pane.y, .w = pane.w - half, .h = pane.h };
    }
    const title = @round(now.at(.{ 35, 33, 33, 33, 33 }));
    const heading = if (view == .grid and a.side == null) 0 else title;
    const items: Rect = .fromCorners(pane.x, pane.y + heading, pane.right(), @max(pane.y + heading, pane.bottom()));

    // A row grows with its icon, which leaves the names room.
    const usual_high = @round(now.at(.{ 40, 37, 37, 36, 36 }));
    const usual_icon = @round(if (columns) now.at(.{ 23, 23, 23, 19, 19 }) else now.at(.{ 26, 24, 24, 21, 21 }));
    const icon = if (a.row_art == usual_row) usual_icon else if (a.row_art < usual_row) @min(a.row_art, usual_icon - 1) else @min(a.row_art, @max(usual_icon, @round(items.w * 0.3)));
    const row = if (icon == usual_icon) usual_high else icon + @as(f32, if (icon < usual_row) 12 else 14);

    // The preview says both; the size stays while the names have room beside it. Of two folders, each says as much as
    // it has room for. A column gets its room little by little: the names stay as wide as they are meanwhile.
    const two = a.side != null;
    const size_w = if (columns) 0 else if (two) roomFor(pane.w, 330, 82) else @min(now.at(.{ 104, 77, 82, 0, 0 }), if (preview) roomFor(pane.w, 360, 104) else 104);
    const when_w = if (columns) 0 else if (two) roomFor(pane.w, 470, 138) else @min(now.at(.{ 174, 138, 0, 0, 0 }), if (preview) roomFor(pane.w, 640, 174) else 174);

    const grid_pad = now.at(.{ 14, 14, 8, 8, 8 });
    const room = items.w - 2 * grid_pad;
    const k = a.art / usual;
    const across: usize = if (view == .list) 1 else @trunc(@max(1, switch (wide) {
        .full, .w800 => (room + gap) / (Layout.widest(a.art) + 42 + gap),
        .w655 => @round(3 / k),
        .w520, .w345 => @round(2 / k),
    }));
    const cell_w = (room - gap * @as(f32, @floatFromInt(across - 1))) / @as(f32, @floatFromInt(across));
    // As large as asked, or as fits.
    var art: f32 = stops[0];
    for (stops) |s| if (s <= a.art and Layout.widest(s) + 8 <= cell_w) {
        art = s;
    };
    return .{
        .wide = wide,
        .panes = a.panes,
        .view = view,
        .bar = .{ .w = w, .h = top },
        .logo = logo,
        .back = back,
        .forward = forward,
        .up = up,
        .toggle = toggle,
        .rule = if (roomier == 1) rail else null,
        .path = .{ .x = x, .y = y, .w = @max(0, end - step - x), .h = button },
        .search = .{ .x = end, .y = y, .w = button, .h = button },
        .new_folder = new_folder,
        .word = word,
        .above = if (a.over > 0 and items.w >= a.over + 2 * over_pad) .{ .x = items.right() - over_pad - a.over, .y = items.bottom() - over_pad - over_high, .w = a.over, .h = over_high } else null,
        .second = second,
        .tools_rule = tools_rule,
        .more = more,
        .window = own,
        .tabs = tabs,
        .side = .{ .y = mid.y, .w = side_w, .h = mid.h },
        .pane = pane,
        .headings = .{ .x = pane.x, .y = pane.y, .w = pane.w, .h = heading },
        .items = items,
        .info = .{ .x = w - info_w, .y = tabs.bottom(), .w = info_w, .h = mid.bottom() - tabs.bottom() },
        .usual_info = usual_info,
        .title = title,
        .split = a.side != null,
        .note = note,
        .foot = .{ .y = floor, .w = w, .h = foot },
        .foot_gap = if (small) 3 else 10,
        .foot_pad = if (small) .{ 6, 6 } else .{ now.at(.{ 18, 14, 11, 9, 9 }), 10 },
        .row = row,
        .usual_high = usual_high,
        .edge = now.at(.{ 18, 14, 11, 9, 9 }),
        .place = @round(blend(now.at(.{ 34, 34, 34, 30, 30 }), 40, now.large)),
        // Letters of a size in between are drawn anew for every picture.
        .place_text = if (now.large == 1) 15 else Amounts.settled(.{ w, 0 }).at(.{ 14, 13, 13, 12, 11.5 }),
        .place_icon = if (now.large == 1) 28 else Amounts.settled(.{ w, 0 }).at(.{ 22, 22, 22, 18, 18 }),
        .place_pad = now.at(.{ 12, 9, 9, 6, 3 }),
        .place_gap = blend(now.at(.{ 10, 9, 8, 7, 5 }), 12, now.large),
        .side_pad = if (wide == .full or wide == .w800) .{ 10, 8 } else .{ 8, 5 },
        .size_w = size_w,
        .when_w = when_w,
        .size_seen = size_w >= narrowest_size,
        .when_seen = when_w >= narrowest_when,
        .column_gap = if (a.side != null) 10 else now.at(.{ 18, 10, 6, 6, 6 }),
        .icon = icon,
        .icon_gap = if (columns) now.at(.{ 8, 8, 5, 5, 5 }) else now.at(.{ 11, 9, 9, 6, 6 }),
        .across = across,
        .cell = .{ cell_w, 9 + art + 8 + 36 },
        .art = art,
        .grid_pad = grid_pad,
    };
}

/// The narrowest a column can be and still say a size or a date.
const narrowest_size = 77;
const narrowest_when = 138;

/// The room a column `wide` has in a pane of this width, which has all of it from `from` on.
fn roomFor(pane: f32, from: f32, wide: f32) f32 {
    return std.math.clamp(pane - (from - wide), 0, wide);
}

/// How wide a preview that is usually `usual_info` can be, nearest to `asked`: it and the files both
/// stay wide enough to be of use. `room` is what they share.
fn within(asked: f32, usual_info: f32, room: f32, small: bool) f32 {
    const least = @min(usual_info, @as(f32, if (small) 110 else 160));
    const files = @min(room - usual_info, @as(f32, if (small) 150 else 200));
    return std.math.clamp(@round(asked), least, @max(usual_info, @floor(room - files)));
}

const testing = std.testing;
const expectEqual = testing.expectEqual;

test "the design's boxes at 958 × 600" {
    const l = of(.{ .size = .{ 958, 600 } });
    try expectEqual(Rect{ .x = 0, .y = 36, .w = 192, .h = 528 }, l.side);
    try expectEqual(Rect{ .x = 192, .y = 71, .w = 766, .h = 493 }, l.items);
    // The line in the bar is right above the side pane's.
    try expectEqual(192, l.rule.?);
    try expectEqual(154, l.toggle.x);
    try expectEqual(201, l.path.x);
    const r = l.item(0);
    try expectEqual(Rect{ .x = 199, .y = 77, .w = 752, .h = 40 }, r);
    try expectEqual(210, l.iconIn(r).x);
    try expectEqual(247, l.nameIn(r).x);
    try expectEqual(937, l.whenEnd(r));
    try expectEqual(745, l.sizeEnd(r));
    // The grid's five across, as in ref/grid.png.
    const g = of(.{ .size = .{ 958, 600 }, .view = .grid });
    try expectEqual(5, g.across);
    try testing.expectApproxEqAbs(144.4, g.cell[0], 0.01);
    try expectEqual(36, g.items.y);
}

test "two folders share the room, under one line of tabs" {
    for ([_][2]f32{ .{ 958, 600 }, .{ 1400, 900 }, .{ 656, 460 }, .{ 801, 500 } }) |size| for (std.enums.values(View)) |view| for ([_]bool{ false, true }) |tabs| {
        const l = of(.{ .size = size, .view = view, .tabs = tabs, .side = 0 });
        const r = of(.{ .size = size, .view = .list, .tabs = tabs, .side = 1 });
        try expectEqual(l.side, r.side);
        try expectEqual(l.tabs, r.tabs);
        try expectEqual(@as(f32, if (tabs) 36 else 0), l.tabs.h);
        try expectEqual(l.tabs.bottom(), l.pane.y);
        try expectEqual(l.side.right(), l.pane.x);
        try expectEqual(l.pane.right(), r.pane.x);
        try expectEqual(size[0], r.pane.right());
        try testing.expect(@abs(l.pane.w - r.pane.w) <= 1);
        // Both have a name over them, and the files begin on one height.
        try expectEqual(l.items.y, r.items.y);
        for ([_]Layout{ l, r }) |x| for (0..3) |i| {
            try testing.expect(x.item(i).x >= x.items.x and x.item(i).right() <= x.items.right());
            try testing.expect(x.view == .grid or x.nameIn(x.item(i)).w > 100);
        };
    };
}

test "what gives way as the window narrows" {
    for ([_]struct { f32, bool, bool, bool, usize }{ .{ 801, true, true, true, 4 }, .{ 800, true, true, true, 4 }, .{ 655, true, false, false, 3 }, .{ 520, false, false, false, 2 }, .{ 345, false, false, false, 2 } }) |c| {
        const l = of(.{ .size = .{ c[0], 600 }, .view = .grid });
        try expectEqual(c[1], l.forward != null);
        try expectEqual(c[1], l.logo != null);
        try expectEqual(null, of(.{ .size = .{ c[0], 600 }, .own = false }).logo);
        try expectEqual(c[2], l.up != null);
        try expectEqual(c[3], l.when_w > 0);
        try expectEqual(c[4], l.across);
        const cols = of(.{ .size = .{ c[0], 600 }, .panes = .columns });
        try expectEqual(c[0] > 520, cols.side.w > 0);
        try testing.expect(cols.info.w > 0 and cols.view == .list and cols.size_w == 0);
    }
}

test "pulled narrower a pixel at a time, nothing in the window jumps, and nothing lies over anything else" {
    // As the app does it: what is passed is on its way for some pictures. Here the edge goes on moving meanwhile.
    for (std.enums.values(Panes)) |panes| for ([_]bool{ false, true }) |preview| for ([_]bool{ false, true }) |wider| {
        var amounts: Amounts = .settled(if (wider) .{ 300, 800 } else .{ 1300, 800 });
        var last: ?Layout = null;
        for (0..1000) |i| {
            const step: f32 = @floatFromInt(i);
            const w = if (wider) 300 + step else 1300 - step;
            const to: Amounts = .settled(.{ w, 800 });
            for (&amounts.over, to.over) |*a, b| a.* = if (b > a.*) @min(b, a.* + 0.05) else @max(b, a.* - 0.05);
            amounts.large = if (to.large > amounts.large) @min(1, amounts.large + 0.05) else @max(to.large, amounts.large - 0.05);
            const l = of(.{ .size = .{ w, 800 }, .panes = panes, .preview = preview, .splits = true, .word = 70, .amounts = amounts });
            var x: f32 = 0;
            for ([_]?Rect{ l.logo, l.back, l.forward, l.up, l.toggle, l.path, l.word, l.new_folder, l.second, l.more }) |maybe| if (maybe) |r| {
                if (r.w == 0) continue;
                try testing.expect(r.x >= x and r.right() <= w);
                x = r.right();
            };
            try expectEqual(l.side.right(), l.pane.x);
            try expectEqual(l.pane.right(), l.info.x);
            if (last) |was| {
                const r = l.item(0);
                const o = was.item(0);
                for ([_][2]f32{
                    .{ l.side.w, was.side.w }, .{ l.info.w, was.info.w },             .{ l.toggle.x, was.toggle.x },       .{ l.path.x, was.path.x },
                    .{ l.row, was.row },       .{ w - l.search.x, w - was.search.x }, .{ l.nameIn(r).x, was.nameIn(o).x }, .{ l.place, was.place },
                    .{ l.size_w, was.size_w }, .{ l.when_w, was.when_w },             .{ l.sizeEnd(r), was.sizeEnd(o) },
                }) |pair| try testing.expectApproxEqAbs(pair[1], pair[0], 25);
            }
            last = l;
        }
    };
}

test "at every size the boxes stay in the window, in order, and apart" {
    const sizes = [_][2]f32{ .{ 958, 600 }, .{ 800, 500 }, .{ 655, 460 }, .{ 520, 400 }, .{ 360, 300 }, .{ 345, 300 }, .{ 240, 200 }, .{ 1920.5, 1040.25 } };
    for (sizes) |s| for (std.enums.values(Panes)) |panes| for (std.enums.values(View)) |view| for ([_]bool{ false, true }) |b| {
        const l = of(.{ .size = s, .panes = panes, .view = view, .makes = b, .notes = b });
        const row = [_]?Rect{ l.logo, l.back, l.forward, l.up, l.toggle, l.path, l.search, l.new_folder, l.second, l.more };
        var x: f32 = 0;
        for (row) |maybe| if (maybe) |r| {
            if (r.w == 0) continue; // no room for a path at 240
            try testing.expect(r.x >= x and r.right() <= s[0]);
            x = r.right();
        };
        try expectEqual(l.side.right(), l.pane.x);
        try expectEqual(l.pane.right(), l.info.x);
        try testing.expectApproxEqAbs(s[0], l.info.right(), 0.01);
        try expectEqual(l.items.bottom(), l.note.y);
        try expectEqual(l.note.bottom(), l.foot.y);
        try testing.expectApproxEqAbs(s[1], l.foot.bottom(), 0.01);
    };
}

test "an item is found where it is drawn, scrolled or not" {
    for ([_]f32{ 958, 760, 600, 500, 330 }) |w| for (std.enums.values(View)) |view| for ([_]f32{ 0, 61.5 }) |scroll| {
        const l = of(.{ .size = .{ w, 600 }, .view = view });
        for (0..20) |i| {
            const r = l.item(i).offset(0, -scroll);
            const p: [2]f32 = .{ r.x + r.w / 2, r.y + r.h / 2 };
            if (l.items.contains(p[0], p[1])) try expectEqual(i, l.itemAt(p, scroll, 20));
            // Its icon and its name are in it.
            for ([_]Rect{ l.iconIn(l.item(i)), l.nameIn(l.item(i)) }) |part| {
                try testing.expect(part.x >= l.item(i).x and part.right() <= l.item(i).right() and part.w >= 0);
                try testing.expect(part.y >= l.item(i).y and part.bottom() <= l.item(i).bottom());
            }
        }
        try expectEqual(null, l.itemAt(.{ l.items.x + 40, l.items.y + 1 }, 0, 20));
        // Between two plates there is always a gap.
        const a = l.item(0);
        const b = l.item(l.across);
        const between = if (view == .grid) b.y - a.bottom() else (b.y + plate) - (a.bottom() - plate);
        try testing.expect(between >= gap);
    };
}

test "places: a line between groups, disks at the bottom, scrolled when short" {
    const groups = [_]Group{ .mine, .mine, .mine, .folders, .folders, .folders, .folders, .folders, .folders, .work, .work, .disks };
    const l = of(.{ .size = .{ 958, 600 } });
    try expectEqual(46, l.placeAt(&groups, 0).y);
    // ref/downloads.png: Desktop is 19 further down than a place without a line above it.
    try expectEqual(46 + 3 * 34 + 19, l.placeAt(&groups, 3).y);
    try expectEqual(564 - 9 - 34, l.placeAt(&groups, 11).y);
    try expectEqual(528, l.placesTall(&groups));
    const low = of(.{ .size = .{ 958, 300 } });
    try testing.expect(low.placesTall(&groups) > low.side.h);
    try expectEqual(low.placeAt(&groups, 10).bottom() + 10, low.placeAt(&groups, 11).y);
    // The folder above stands beside the headings, the folders in it beside the rows.
    const c = of(.{ .size = .{ 958, 600 }, .panes = .columns });
    try expectEqual(c.item(0).y, c.siblingAt(1).y);
}

test "the places' icons grow with the window, and the rows still fit in it" {
    const groups = [_]Group{ .mine, .mine, .mine, .folders, .folders, .folders, .folders, .folders, .folders, .work, .disks, .disks };
    for ([_][3]f32{ .{ 420, 500, 18 }, .{ 700, 560, 22 }, .{ 1000, 640, 22 }, .{ 1400, 800, 28 }, .{ 1400, 640, 22 } }) |x| {
        const l = of(.{ .size = .{ x[0], x[1] } });
        try expectEqual(x[2], l.place_icon);
        try testing.expect(l.placesTall(&groups) <= l.side.h);
    }
}

test "a grid's icons at every size fit their cells, and so do the pictures" {
    for ([_]f32{ 1920, 958, 800, 700, 600, 500, 360, 330 }) |w| for (stops) |art| for ([_]bool{ false, true }) |preview| {
        const l = of(.{ .size = .{ w, 600 }, .view = .grid, .art = art, .preview = preview });
        try testing.expect(l.art <= art and l.across >= 1);
        if (w == 1920 and !preview) try expectEqual(art, l.art);
        for (0..12) |i| {
            const r = l.item(i);
            try testing.expect(r.x >= l.items.x and r.right() <= l.items.right() + 0.01);
            for ([_]Rect{ l.iconIn(r), l.pictureIn(l.iconIn(r)), l.nameIn(r) }) |part|
                try testing.expect(part.x >= r.x and part.right() <= r.right() and part.y >= r.y and part.bottom() <= r.bottom());
            try testing.expect(l.pictureIn(l.iconIn(r)).bottom() <= l.nameIn(r).y);
        }
    };
    // What it was before there was a slider.
    const l = of(.{ .size = .{ 958, 600 }, .view = .grid });
    try expectEqual(119, l.cell[1]);
    try expectEqual(Rect{ .x = 0, .y = 3, .w = 83, .h = 60 }, l.pictureIn(.{ .x = 8.5, .w = 66, .h = 66 }));
}

test "a preview beside the places leaves the names room" {
    for ([_]f32{ 1920, 1200, 958, 860, 801, 800, 700, 656 }) |w| {
        const l = of(.{ .size = .{ w, 600 }, .preview = true });
        try testing.expect(l.info.w > 0 and l.side.w > 0);
        try testing.expect(l.nameIn(l.item(0)).w >= 130);
    }
    for ([_]f32{ 655, 520, 345 }) |w| try expectEqual(0, of(.{ .size = .{ w, 600 }, .preview = true }).info.w);
}

test "a preview made narrower or wider leaves itself and the files of use" {
    for ([_]f32{ 1920.5, 958, 801, 800, 656, 655, 520, 360, 345, 240 }) |w| for ([_]Panes{ .places, .columns }) |panes| for (std.enums.values(View)) |view| {
        const ask: Ask = .{ .size = .{ w, 600 }, .panes = panes, .view = view, .preview = true };
        const usual_one = of(ask);
        const had = usual_one.info.w;
        var last: f32 = 0;
        for ([_]f32{ 0, 110, 160, 230.4, 300, 420, 700, 65535 }) |asked| {
            var a = ask;
            a.info = asked;
            const l = of(a);
            if (had == 0) {
                try expectEqual(0, l.info.w);
                continue;
            }
            try testing.expect(l.info.w >= last and l.info.w >= @min(had, @as(f32, if (w > 520) 160 else 110)));
            try testing.expect(l.pane.w >= @min(usual_one.pane.w, @as(f32, if (w > 520) 200 else 150)));
            // Between the two it is as wide as asked, to the whole pixel.
            if (asked > 160 and l.pane.w > 201) try expectEqual(@round(asked), l.info.w);
            // The side doesn't move, and the names have room.
            try expectEqual(usual_one.side, l.side);
            try expectEqual(w, l.info.right());
            try testing.expect(l.nameIn(l.item(0)).w >= 60 and l.across >= 1);
            last = l.info.w;
        }
        var a = ask;
        a.info = had;
        try expectEqual(usual_one, of(a));
    };
}
