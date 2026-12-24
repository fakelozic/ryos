//! How messages look: at the edge of the screen when they come, and in the list behind the bell.

const std = @import("std");
const zui = @import("zui");
const kit = @import("kit.zig");
const look = @import("look.zig");
const clock = @import("clock.zig");
const words_mod = @import("notify_words.zig");
const markup = @import("markup");
const notify = @import("notify.zig");
const launcher = @import("launcher.zig");
const view_mod = @import("view.zig");
const app_mod = @import("app.zig");
const App = app_mod.App;
const Note = notify.Note;
const Deck = notify.Deck;
const Words = markup.Words;
const Lay = words_mod.Lay;
const Ui = zui.Ui;
const Rect = zui.draw.Rect;
const Color = zui.draw.Color;
const Fonts = zui.text.Fonts;
const put = kit.put;
const style = kit.style;
const eql = std.mem.eql;

/// From one line of words to the next.
const line: f32 = 19.6;
const size: f32 = 14;
const card_wide = 380;
/// Where the words of a card begin.
const card_in = 12 + 28 + 11;
const list_wide = 412;
const head = 44;
const foot = 44;
const row_right = 70;

fn n2f(n: anytype) f32 {
    return @floatFromInt(n);
}
fn faded(c: Color, alpha: f32) Color {
    return c.withAlpha(c.a * alpha);
}

// ── words ────────────────────────────────────────────────────────────────────────────────────

/// Draws the lines of a text from `y` on. Gives back a link that was clicked.
fn write(ui: *Ui, app: *App, w: *const Words, l: *const Lay, x: f32, y: f32, wide: f32, color: Color, alpha: f32, key: u64) ?[]const u8 {
    var hit: ?[]const u8 = null;
    for (l.lines[0..l.count], 0..) |q, k| {
        const mid = y + n2f(k) * line + line / 2;
        const last = l.more and k + 1 == l.count;
        var at = x;
        var cut = false;
        var parts: words_mod.Parts = .{ .w = w, .at = q[0], .to = q[1] };
        while (parts.next()) |p| {
            const face = words_mod.styleOf(p.look, size);
            const full = kit.wide(ui, face, p.text);
            const room = x + wide - at;
            if (last and room < 12) {
                cut = true;
                break;
            }
            cut = last and full > room;
            var ink = color;
            const link: ?[]const u8 = if (p.look.link > 0 and p.look.link <= w.links.len) w.links[p.look.link - 1] else null;
            if (link != null and markup.opens(link.?)) {
                ink = app.pal.cool;
                const r: Rect = .{ .x = at, .y = mid - line / 2, .w = @min(full, room), .h = line };
                const h = kit.pressN(ui, "link", key *% 64 +% p.from, kit.seen(app, r));
                kit.elementN(ui, "link", key *% 64 +% p.from);
                if (h.hit) hit = link;
            }
            const used = put(ui, face, p.text, at, mid, .left, if (last) room else null, faded(ink, alpha));
            if (p.look.under or ink.r != color.r) kit.level(ui, at, mid + 8, used, faded(ink, alpha * 0.7));
            at += used;
            if (cut) break;
        }
        if (last and !cut and x + wide - at > 12) _ = put(ui, style(.text, size), "…", at, mid, .left, null, faded(color, alpha));
    }
    return hit;
}

/// Opens what a link leads to, with the app that is there for it.
fn follow(app: *App, link: []const u8) void {
    var b: [2100]u8 = undefined;
    if (link.len >= b.len or !markup.opens(link)) return;
    @memcpy(b[0..link.len], link);
    b[link.len] = 0;
    app.close();
    app.run(&.{ "xdg-open", b[0..link.len :0] });
}

/// The picture of the app it is from.
fn appIcon(ui: *Ui, app: *App, n: *const Note, x: f32, y: f32, side: f32, alpha: f32) void {
    if (n.sign) |s| return kit.signWith(ui, app, s, x, y, app.pal.ink.withAlpha(alpha), app.pal.cool.withAlpha(alpha));
    if (n.foreign and n.icon.len > 0) switch (app.pictures.get("", n.icon, app.pixels(side), 0)) {
        .coming => return,
        .image => |image| return kit.shown(ui, image, x, y, side, 0),
        .none => {},
    };
    kit.icon(ui, app, if (n.foreign) "" else n.icon, n.name, x, y, side, alpha);
}

/// What the message is about, or null: there is nothing to see.
fn pictureOf(app: *App, n: *const Note) ?union(enum) { coming, image: zui.draw.canvas.Image } {
    if (n.picture) |q| return .{ .image = q };
    if (n.picture_file.len == 0) return null;
    return switch (app.pictures.get("", n.picture_file, app.pixels(notify.picture_size), 0)) {
        .coming => .coming,
        .none => null,
        .image => |q| .{ .image = q },
    };
}
fn drawPicture(ui: *Ui, app: *App, n: *const Note, right: f32, top: f32) void {
    const p = pictureOf(app, n) orelse return;
    if (p == .image) kit.shown(ui, p.image, right - notify.picture_size / 2, top + notify.picture_size / 2, notify.picture_size, look.inner);
}

fn timeOf(app: *const App, at: i64, b: *[16]u8) []const u8 {
    const t = clock.local(at);
    if (!app.choices().panel.twelve) return std.fmt.bufPrint(b, "{d:0>2}:{d:0>2}", .{ t.hour, t.minute }) catch "";
    return std.fmt.bufPrint(b, "{d}:{d:0>2} {s}", .{ if (t.hour % 12 == 0) 12 else t.hour % 12, t.minute, if (t.hour < 12) "AM" else "PM" }) catch "";
}

/// So many midnights lie between.
fn daysAgo(app: *const App, at: i64) i64 {
    return dayOf(app.wall) - dayOf(at);
}
fn dayOf(at: i64) i64 {
    const t = clock.local(at);
    return clock.number(.{ .year = t.year, .month = t.month, .day = t.day });
}
fn dayName(app: *const App, at: i64, b: *[32]u8) []const u8 {
    const past = daysAgo(app, at);
    if (past <= 0) return "Today";
    if (past == 1) return "Yesterday";
    const t = clock.local(at);
    if (past < 7) return clock.long_weekdays[t.weekday];
    return std.fmt.bufPrint(b, "{d} {s}", .{ t.day, clock.months[t.month - 1][0..3] }) catch "";
}
fn ago(app: *const App, at: i64, b: *[32]u8) []const u8 {
    const minutes = @divFloor(app.wall - at + 30, 60);
    if (minutes < 1) return "Just now";
    if (minutes < 60) return std.fmt.bufPrint(b, "{d} min ago", .{minutes}) catch "";
    if (daysAgo(app, at) > 0) return dayName(app, at, b);
    return std.fmt.bufPrint(b, "{d} h ago", .{@divFloor(minutes + 30, 60)}) catch "";
}

// ── at the edge of the screen ────────────────────────────────────────────────────────────────

const Card = struct { title: *const Lay, body: ?*const Lay, room: f32, h: f32 };

/// `front`: the newest one, that can be answered.
fn card(app: *App, n: *Note, front: bool) Card {
    const fonts = app.fonts.?;
    const all: f32 = card_wide - card_in - 12;
    const room = all - if (pictureOf(app, n) != null) @as(f32, notify.picture_size + 11) else 0;
    const title = n.lays[0].of(fonts, &n.title, size, room, 2);
    const hidden = !app.choices().notify.words;
    const body: ?*const Lay = if (hidden) null else n.lays[1].of(fonts, &n.body, size, room, 5);
    const lines = @as(f32, @floatFromInt(title.count)) + if (body) |b| n2f(b.count) else 1;
    var h: f32 = 18 + lines * line;
    if (pictureOf(app, n) != null) h = @max(h, 18 + 2 + notify.picture_size);
    if (front) h += @as(f32, if (n.actions.len > 0) 38 else 0) + if (n.reply != null) @as(f32, 38) else 0;
    return .{ .title = title, .body = body, .room = room, .h = @ceil(9 + @max(h, 30) + 10) };
}

const Sizes = struct {
    front: f32,
    /// The older ones that have room, from the newer to the older, and how high they are together.
    older: [notify.most_older]*Note = undefined,
    count: usize = 0,
    fold: f32 = 0,
    edges: f32,

    fn closed(s: *const Sizes) f32 {
        return s.front + s.edges;
    }
    fn open(s: *const Sizes) f32 {
        return @max(s.closed(), s.front + s.fold);
    }
};

/// `room`: so high it may get.
fn sizes(app: *App, d: *const Deck, room: f32) ?Sizes {
    if (d.len == 0) return null;
    const newest = app.notes.find(d.ids[d.len - 1]) orelse return null;
    var s: Sizes = .{ .front = card(app, newest, true).h, .edges = 5 * n2f(@min(2, d.len - 1)) };
    var i = d.len - 1;
    while (i > 0 and s.count < s.older.len) {
        i -= 1;
        const n = app.notes.find(d.ids[i]) orelse continue;
        const h = card(app, n, false).h + 7;
        if (s.front + s.fold + h > room) break;
        s.older[s.count] = n;
        s.count += 1;
        s.fold += h;
    }
    return s;
}
/// So high a deck may get: what those between it and the edge leave of the screen.
fn roomOf(app: *App, i: u8) f32 {
    const s = &app.notes;
    var room = app.screen[1] - app.high() - 2 * look.gap;
    for (s.order[0..s.shown]) |k| {
        if (k == i) break;
        room -= (sizes(app, &s.decks[k], 0) orelse continue).closed() + look.gap;
    }
    return room;
}

/// How far all of them reach from the edge they hang on.
fn allOf(app: *App) f32 {
    const s = &app.notes;
    var far: f32 = 0;
    for (s.order[0..s.shown]) |k| far += (sizes(app, &s.decks[k], roomOf(app, k)) orelse continue).open() + look.gap;
    return far;
}

/// Where a deck is. It is as large as it gets when it opens, so that nothing jumps under the mouse.
pub fn wanted(app: *App, i: u8) ?view_mod.Wanted {
    const s = &app.notes;
    const d = s.deck(i) orelse return null;
    // Those that came later lie between it and the edge.
    var off: f32 = 0;
    for (s.order[0..s.shown]) |k| {
        if (k == i) break;
        const q = sizes(app, &s.decks[k], roomOf(app, k)) orelse continue;
        off += (if (s.over == k) q.open() else q.closed()) + look.gap;
    }
    if (!d.set) {
        d.y.jump(off) catch {};
        d.set = true;
    } else if (d.y.target != off) {
        const long = @as(u64, app.choices().motion) * 13 / 10 * std.time.ns_per_ms;
        d.y.tween(off, long, look.settle, app.time) catch {};
    }
    const q = sizes(app, d, roomOf(app, i)) orelse return null;
    const h = q.open();
    var right = app.screen[0] - look.gap;
    const y = @round(d.y.value(app.time));
    const bottom = app.messagesLow();
    const edge: f32 = look.gap + @as(f32, if (bottom == app.low()) app.high() else 0);
    // What is open at the right has the place now, if it reaches them.
    if (app.open != .none) {
        const r = app.popRect();
        const far = edge + allOf(app);
        const reaches = if (bottom) r.bottom() > app.screen[1] - far else r.y < far;
        if (reaches and r.right() > app.screen[0] - card_wide - 16 and r.x > card_wide + 32) right = r.x - look.gap;
    }
    var place: view_mod.Place = .around(.{
        .x = right - card_wide,
        .y = if (bottom) app.screen[1] - edge - y - h else edge + y,
        .w = card_wide,
        .h = h,
    });
    place.edge = if (bottom) .bottom else .top;
    return .{ .what = d.number, .place = place };
}

pub fn deck(ui: *Ui, app: *App, i: u8) void {
    const s = &app.notes;
    const d = s.deck(i) orelse return;
    const q = sizes(app, d, roomOf(app, i)) orelse return;
    const bottom = app.messagesLow();
    // Its surface goes to its place.
    _ = ui.follow(&d.y);
    const x = look.margin + 20 * app.slideIn(ui, &d.aside, 0, 1.3);
    const open = app.slideIn(ui, &d.open, if (s.over == i and q.count > 0) 1 else 0, 1.3);
    const fresh = app.slideIn(ui, &d.fresh, 0, 1.3);
    const base: f32 = if (bottom) n2f(ui.info.size[1]) - look.margin else look.margin;
    const front: Rect = .{ .x = x, .y = if (bottom) base - q.front else base, .w = card_wide, .h = q.front };
    const far = if (bottom) front.y else front.bottom();

    // The edges of those that lie under it.
    if (open < 1 and d.len > 1) {
        kit.clip(ui, if (bottom) .{ .x = 0, .y = 0, .w = n2f(ui.info.size[0]), .h = far } else .{ .x = 0, .y = far, .w = n2f(ui.info.size[0]), .h = n2f(ui.info.size[1]) - far });
        var k: usize = @min(2, d.len - 1);
        while (k > 0) : (k -= 1) {
            const by = 5 * n2f(k);
            kit.elementN(ui, "edge", k);
            solid(ui, app, .{ .x = x + 2 * by, .y = if (bottom) far - by else far + by - 24, .w = card_wide - 4 * by, .h = 24 }, 1 - open, k);
        }
        kit.unclip(ui);
    }
    var gone = false;
    if (open > 0) {
        const h = @round(q.fold * open);
        const part: Rect = .{ .x = 0, .y = if (bottom) far - h else far, .w = n2f(ui.info.size[0]), .h = h };
        kit.clip(ui, part);
        const was = app.seen;
        app.seen = part;
        // The oldest is at the far end, and comes in first.
        var y = if (bottom) part.y else part.bottom();
        var k = q.count;
        while (k > 0) {
            k -= 1;
            const n = q.older[k];
            const high = card(app, n, false).h;
            const r: Rect = .{ .x = x + 1, .y = if (bottom) y + 1 else y - 1 - high, .w = card_wide - 2, .h = high };
            y += if (bottom) high + 7 else -(high + 7);
            solid(ui, app, r, open, 0);
            if (one(ui, app, i, n, r, false, open)) {
                gone = true;
                break;
            }
        }
        app.seen = was;
        kit.unclip(ui);
    }
    if (gone) return ui.refresh();
    const newest = s.find(d.ids[d.len - 1]).?;
    const r = front.offset(0, (if (bottom) @as(f32, 10) else -10) * fresh);
    kit.ground(ui, app, r, look.near);
    d.front = r;
    const shown = @max(q.edges * (1 - open), q.fold * open);
    d.seen = if (bottom) .{ .x = x, .y = far - shown, .w = card_wide, .h = base - far + shown } else .{ .x = x, .y = base, .w = card_wide, .h = far - base + shown };
    if (one(ui, app, i, newest, r, true, 1 - 0.8 * fresh)) ui.refresh();
}

/// A ground that nothing shines through: of a whole message, or the end of the first or second `under` one.
fn solid(ui: *Ui, app: *App, r: Rect, alpha: f32, under: usize) void {
    const p = &app.pal;
    const t = kit.thin(ui);
    if (under == 0) kit.element(ui, "older");
    ui.list.box(r, .{ .radius = look.round, .exponent = look.exponent, .fill = faded(if (under == 0) p.pop else p.sheets[under - 1], alpha) }, if (under > 0) .{ .dy = look.near.down, .blur = look.near.blur, .color = faded(p.shade, alpha) } else null) catch |e| ui.fail(e);
    kit.box(ui, .{ .x = r.x - t, .y = r.y - t, .w = r.w + 2 * t, .h = r.h + 2 * t }, .{ .radius = look.round + t, .exponent = look.exponent, .border = .{ .width = t, .color = faded(if (under == 0) p.hair else p.sheet_edge, alpha) } });
}

/// One message at the edge of the screen. True: something was done with it, and it is gone.
fn one(ui: *Ui, app: *App, i: u8, n: *Note, r: Rect, front: bool, alpha: f32) bool {
    const p = &app.pal;
    const s = &app.notes;
    const c = card(app, n, front);
    const still = s.still(app, i);
    const whole = kit.pressN(ui, "card", n.id, kit.seen(app, r));
    kit.elementN(ui, "card", n.id);
    appIcon(ui, app, n, r.x + 12 + 14, r.y + 9 + 2 + 14, 28, alpha);
    const x = r.x + card_in;
    var b: [16]u8 = undefined;
    var when: [20]u8 = undefined;
    const small = style(.text, 13);
    const at = std.fmt.bufPrint(&when, ", {s}", .{timeOf(app, n.at, &b)}) catch "";
    const at_wide = kit.wide(ui, small, at);
    const name = put(ui, small, n.name, x, r.y + 18, .left, card_wide - card_in - 12 - 26 - at_wide, faded(p.sub, alpha));
    _ = put(ui, small, at, x + name, r.y + 18, .left, null, faded(p.sub, alpha));
    var y = r.y + 9 + 18;
    drawPicture(ui, app, n, r.right() - 12, y + 2);
    _ = write(ui, app, &n.title, c.title, x, y, c.room, p.ink, alpha, 0);
    y += n2f(c.title.count) * line;
    var link: ?[]const u8 = null;
    if (c.body) |l| {
        link = write(ui, app, &n.body, l, x, y, c.room, p.txt, alpha, n.id);
        y += n2f(l.count) * line;
    } else {
        _ = put(ui, style(.text, size), "New message", x, y + line / 2, .left, null, faded(p.txt, alpha));
        y += line;
    }
    if (link) |to| {
        if (still) follow(app, to);
        return false;
    }
    if (front) {
        // From below, so that a picture higher than the words doesn't matter.
        y = r.bottom() - 10 - 30;
        const wide = card_wide - card_in - 12;
        if (n.reply) |a| {
            const face = style(.medium, 13.5);
            const w = kit.wide(ui, face, a.send) + 22;
            const f: Rect = .{ .x = x, .y = y, .w = wide - w - 4, .h = 30 };
            if (launcher.typing(ui, app, f, a.hint, &s.decks[i].field, .{ .lens = false, .on = s.typing == i }) and still) s.type_(app, i);
            if (button(ui, app, "send", 0, a.send, .{ .x = f.right() + 4, .y = y, .w = w, .h = 30 }) and still) {
                s.send(app, i);
                return true;
            }
            y -= 38;
        }
        if (n.actions.len > 0) {
            const many = @min(3, n.actions.len);
            const each = (wide - 4 * n2f(many - 1)) / n2f(many);
            var bx = x;
            for (n.actions[0..many], 0..) |a, k| {
                const w = @min(each, kit.wide(ui, style(.medium, 13.5), a.label) + 22);
                if (button(ui, app, "action", k + 1, a.label, .{ .x = bx, .y = y, .w = w, .h = 30 }) and still) {
                    s.press(app, n, k);
                    return true;
                }
                bx += w + 4;
            }
        }
        const cross: Rect = .{ .x = r.right() - 12 - 15, .y = r.y + 8, .w = 20, .h = 20 };
        const h = kit.press(ui, "bye", cross);
        kit.element(ui, "bye");
        if (h.over or h.down) kit.plate(ui, cross, p.on);
        kit.sign(ui, app, .close, cross.x + 10, cross.y + 10, if (h.over) p.ink else p.sub);
        if (h.hit and still) {
            s.leave(app, i, .dismissed);
            s.settle();
            return true;
        }
    }
    if (!whole.hit or !still) return false;
    s.go(app, n, i);
    return true;
}

fn button(ui: *Ui, app: *App, name: []const u8, k: u64, words: []const u8, r: Rect) bool {
    const p = &app.pal;
    const h = if (k == 0) kit.press(ui, name, r) else kit.pressN(ui, name, k, r);
    kit.elementN(ui, name, k);
    kit.plate(ui, r, if (h.over or h.down) p.track else p.on);
    _ = put(ui, style(.medium, 13.5), words, r.x + r.w / 2, r.y + 15, .middle, r.w - 14, p.ink);
    return h.hit;
}

// ── the list ─────────────────────────────────────────────────────────────────────────────────

/// Whether an app's messages are all shown: 0 to 1. `most`: where it is going counts too, if it is further.
fn foldOf(app: *App, id: []const u8, most: bool) f32 {
    const g = app.notes.group(id) orelse return 0;
    const now = g.fold.value(app.time);
    return if (most and (g.open or now > 0)) 1 else now;
}
fn firstOf(app: *const App, k: usize) bool {
    const all = app.notes.all.items;
    for (all[0..k]) |q| if (eql(u8, q.app, all[k].app)) return false;
    return true;
}

const Row = struct { title: *const Lay, body: *const Lay, room: f32, h: f32 };
fn row(app: *App, n: *Note, grouped: bool) Row {
    const fonts = app.fonts.?;
    const room = list_wide - 8 - 24 - 11 - row_right - (if (grouped) @as(f32, 0) else 37) - if (pictureOf(app, n) != null) @as(f32, notify.picture_size + 11) else 0;
    const title = n.lays[2].of(fonts, &n.title, size, room, 2);
    const body = n.lays[3].of(fonts, &n.body, size, room, 10);
    var h = @max(39, n2f(title.count + body.count) * line);
    if (pictureOf(app, n) != null) h = @max(h, notify.picture_size + 4);
    return .{ .title = title, .body = body, .room = room, .h = @ceil(5 + h + 7) };
}

/// All rows of an app: the newest, and the others together.
fn groupHigh(app: *App, k: usize) struct { first: f32, rest: f32, count: usize } {
    const all = app.notes.all.items;
    var rest: f32 = 0;
    var count: usize = 1;
    for (all[k + 1 ..]) |n| if (eql(u8, n.app, all[k].app)) {
        rest += row(app, n, true).h;
        count += 1;
    };
    return .{ .first = row(app, all[k], true).h, .rest = rest, .count = count };
}

fn listHigh(app: *App, most: bool) f32 {
    const all = app.notes.all.items;
    if (all.len == 0) return 88;
    var h: f32 = 4;
    if (app.choices().notify.group) {
        for (all, 0..) |n, k| if (firstOf(app, k)) {
            const g = groupHigh(app, k);
            const fold = foldOf(app, n.app, most);
            h += 36 + g.first + @round(g.rest * fold) + 3 + 6 + if (g.count > 1) @round(10 * (1 - fold)) else 0;
        };
        return h;
    }
    for (all, 0..) |n, k| {
        if (k == 0 or daysAgo(app, n.at) != daysAgo(app, all[k - 1].at)) h += label_high;
        h += row(app, n, false).h;
    }
    return h;
}
const label_high = 34;

fn highest(app: *const App) f32 {
    return @min(680, app.screen[1] - 64);
}
pub fn sizeOf(app: *App) [2]f32 {
    return .{ list_wide, @min(highest(app), head + listHigh(app, true) + foot) };
}
/// How large it is now, on its way to being larger or smaller.
pub fn listRect(ui: *Ui, app: *App, r: Rect) Rect {
    for (app.notes.groups.items) |*g| _ = app.slideIn(ui, &g.fold, if (g.open) 1 else 0, 1.3);
    const h = @min(r.h, head + listHigh(app, false) + foot);
    const now: Rect = .{ .x = r.x, .y = if (app.low()) r.bottom() - h else r.y, .w = r.w, .h = h };
    app.notes.card = now;
    return now;
}

pub fn list(ui: *Ui, app: *App, r: Rect) void {
    const p = &app.pal;
    const s = &app.notes;
    kit.element(ui, "head");
    _ = put(ui, style(.bold, 15), "Notifications", r.x + 16, r.y + head / 2, .left, null, p.ink);
    var x = r.right() - 8;
    if (app.settings_at != null) {
        x -= 28;
        if (kit.gear(ui, app, x, r.y + head / 2, "bell")) return;
        x -= 2;
    }
    if (s.all.items.len > 0 and quiet(ui, app, "clear", 0, "Clear all", x, r.y + head / 2, 1)) {
        s.clear(app);
        return ui.refresh();
    }
    const area: Rect = .{ .x = r.x, .y = r.y + head, .w = r.w, .h = r.h - head - foot };
    if (s.all.items.len == 0) {
        kit.element(ui, "none");
        _ = put(ui, style(.text, size), "Nothing new.", r.x + r.w / 2, area.y + 44, .middle, null, p.sub);
    } else {
        const top = area.y - s.scroll.begin(ui, app, area, listHigh(app, false));
        const changed = if (app.choices().notify.group) groups(ui, app, area, top) else days(ui, app, area, top);
        s.scroll.end(ui, app);
        if (changed) return ui.refresh();
    }

    kit.element(ui, "foot");
    const y = r.bottom() - foot;
    kit.level(ui, r.x, y, r.w, p.hair);
    const half = (r.w - 32 - 24) / 2;
    const face = style(.text, 13.5);
    const c = &app.choices().notify;
    _ = put(ui, face, "Group by app", r.x + 16, y + foot / 2, .left, null, p.txt);
    if (kit.toggle(ui, app, "grouped", r.x + 16 + half - 36, y + foot / 2, &s.grouped, c.group)) {
        var next = app.choices().*;
        next.notify.group = !next.notify.group;
        app.store.set(next);
        app.stir();
    }
    const second = r.x + 16 + half + 24;
    _ = put(ui, face, "Do not disturb", second, y + foot / 2, .left, null, p.txt);
    if (kit.toggle(ui, app, "quiet", second + half - 36, y + foot / 2, &s.quiet, s.hushed(app))) s.setQuiet(app, !s.hushed(app));
}

/// A button that is only words, up to `right`.
fn quiet(ui: *Ui, app: *App, name: []const u8, k: u64, words: []const u8, right: f32, mid: f32, alpha: f32) bool {
    const p = &app.pal;
    const face = style(.text, 13.5);
    const w = kit.wide(ui, face, words) + 16;
    const r: Rect = .{ .x = right - w, .y = mid - 14, .w = w, .h = 28 };
    const h = if (k == 0) kit.press(ui, name, r) else kit.pressN(ui, name, k, kit.seen(app, r));
    kit.elementN(ui, name, k);
    if (h.over or h.down) kit.plate(ui, r, p.over);
    _ = put(ui, face, words, right - 8, mid, .right, null, faded(if (h.over) p.ink else p.sub, alpha));
    return h.hit;
}

/// True: something was done, and the list is another one.
fn groups(ui: *Ui, app: *App, area: Rect, top: f32) bool {
    const s = &app.notes;
    const p = &app.pal;
    const all = s.all.items;
    var y = top;
    for (all, 0..) |n, k| {
        if (!firstOf(app, k)) continue;
        const g = groupHigh(app, k);
        const fold = foldOf(app, n.app, false);
        const rest = @round(g.rest * fold);
        const many = g.count > 1;
        const c: Rect = .{ .x = area.x + 4, .y = y, .w = list_wide - 8, .h = 36 + g.first + rest + 3 };
        y = c.bottom() + 6 + if (many) @round(10 * (1 - fold)) else 0;
        if (y < area.y or c.y > area.bottom()) continue;
        const key = kit.hash(n.app);
        kit.elementN(ui, "group", key);
        // On light glass a group is a white sheet with an edge; the dark one is a lighter tone.
        const t = kit.thin(ui);
        if (p.light) kit.box(ui, .{ .x = c.x - t, .y = c.y - t, .w = c.w + 2 * t, .h = c.h + 2 * t }, .{ .radius = look.inner + t, .exponent = look.exponent, .fill = p.pop, .border = .{ .width = t, .color = p.ink.withAlpha(0.11) } }) else kit.plate(ui, c, p.flat);
        // Those that lie under it.
        if (many and fold < 1) for ([_]f32{ 1, 0.65 }, 0..) |strong, i| {
            const by = 5 * n2f(i);
            kit.clip(ui, .{ .x = c.x, .y = c.bottom() + by, .w = c.w, .h = 5 });
            const q: Rect = .{ .x = c.x + 8 + by * 1.6, .y = c.bottom() + by - 15, .w = c.w - 16 - by * 3.2, .h = 20 };
            if (p.light) kit.box(ui, q, .{ .radius = look.inner, .exponent = look.exponent, .fill = faded(p.sheets[i], 1 - fold), .border = .{ .width = t, .color = faded(p.sheet_edge, 1 - fold) } }) else kit.plate(ui, q, faded(p.flat, strong * (1 - fold)));
            kit.unclip(ui);
        };
        const mid = c.y + 18;
        appIcon(ui, app, n, c.x + 12 + 10, mid, 20, 1);
        var b: [8]u8 = undefined;
        const count = std.fmt.bufPrint(&b, "{d}", .{g.count}) catch "";
        const x = c.x + 12 + 20 + 9;
        const named = put(ui, style(.bold, size), n.name, x, mid, .left, c.w - 190, p.ink);
        _ = put(ui, style(.text, 13.5), count, x + named + 9, mid, .left, null, p.sub);
        if (kit.smallN(ui, app, "remove all", key, .close, c.right() - 4 - 28, mid, null)) {
            s.removeApp(app, n.app);
            return true;
        }
        const open = if (s.group(n.app)) |q| q.open else false;
        if (many and quiet(ui, app, "fold", key, if (open) "Show less" else "Show all", c.right() - 4 - 28 - 9, mid, 1)) {
            s.group(n.app).?.open = !open;
            app.stir();
        }
        if (message(ui, app, n, .{ .x = c.x, .y = c.y + 36, .w = c.w, .h = g.first }, true, 1)) return true;
        if (rest == 0) continue;
        const part: Rect = .{ .x = c.x, .y = c.y + 36 + g.first, .w = c.w, .h = rest };
        kit.clip(ui, part);
        const was = app.seen;
        app.seen = if (was) |a| .{ .x = a.x, .y = @max(a.y, part.y), .w = a.w, .h = @max(0, @min(a.bottom(), part.bottom()) - @max(a.y, part.y)) } else part;
        defer {
            app.seen = was;
            kit.unclip(ui);
        }
        var at = part.y;
        for (all[k + 1 ..]) |q| {
            if (!eql(u8, q.app, n.app)) continue;
            const h = row(app, q, true).h;
            defer at += h;
            if (at + h < area.y or at > area.bottom()) continue;
            if (message(ui, app, q, .{ .x = c.x, .y = at, .w = c.w, .h = h }, true, fold)) return true;
        }
    }
    return false;
}

fn days(ui: *Ui, app: *App, area: Rect, top: f32) bool {
    const all = app.notes.all.items;
    var y = top;
    for (all, 0..) |n, k| {
        if (k == 0 or daysAgo(app, n.at) != daysAgo(app, all[k - 1].at)) {
            var b: [32]u8 = undefined;
            kit.elementN(ui, "day", n.id);
            _ = put(ui, style(.medium, 13), dayName(app, n.at, &b), area.x + 16, y + 10 + 9.5, .left, null, app.pal.sub);
            y += label_high;
        }
        const h = row(app, n, false).h;
        defer y += h;
        if (y + h < area.y or y > area.bottom()) continue;
        if (message(ui, app, n, .{ .x = area.x + 4, .y = y, .w = list_wide - 8, .h = h }, false, 1)) return true;
    }
    return false;
}

/// One message of the list. True: something was done with it.
fn message(ui: *Ui, app: *App, n: *Note, r: Rect, grouped: bool, alpha: f32) bool {
    const p = &app.pal;
    const q = row(app, n, grouped);
    const whole = kit.pressN(ui, "message", n.id, kit.seen(app, r));
    const cross: Rect = .{ .x = r.right() - 5 - 28, .y = r.bottom() - 4 - 28, .w = 28, .h = 28 };
    const bye = kit.pressN(ui, "remove", n.id, kit.seen(app, cross));
    const over = whole.over or bye.over or bye.down;
    kit.elementN(ui, "message", n.id);
    if (over) kit.plate(ui, r, if (whole.down) p.on else p.over);
    var x = r.x + 12;
    const y = r.y + 5;
    if (!grouped) {
        appIcon(ui, app, n, x + 13, y + 4 + 13, 26, alpha);
        x += 37;
    }
    _ = write(ui, app, &n.title, q.title, x, y, q.room, p.ink, alpha, 0);
    const link = write(ui, app, &n.body, q.body, x, y + n2f(q.title.count) * line, q.room, p.txt, alpha, n.id);
    drawPicture(ui, app, n, r.right() - 12 - row_right - 11, y + 2);
    var b: [32]u8 = undefined;
    var c: [16]u8 = undefined;
    _ = put(ui, style(.medium, 13.5), timeOf(app, n.at, &c), r.right() - 12, y + 9.5, .right, null, faded(p.ink, alpha));
    if (over) {
        if (bye.over or bye.down) kit.plate(ui, cross, p.on);
        kit.sign(ui, app, .close, cross.x + 14, cross.y + 14, if (bye.over) p.ink else p.sub);
    } else _ = put(ui, style(.text, 13), ago(app, n.at, &b), r.right() - 12, y + 28.5, .right, null, faded(p.sub, alpha));
    if (link) |to| {
        follow(app, to);
        return true;
    }
    if (bye.hit) {
        app.notes.remove(app, n, .dismissed);
        return true;
    }
    if (!whole.hit) return false;
    app.notes.go(app, n, null);
    return true;
}
