//! The launcher (prototype `.launcher`): a frosted box near the top with a search line and up
//! to six apps. Type to filter, arrows to choose, Enter to open, Escape to close.
//! This file is the state and the drawing; the shell owns the surface and starts the app.

const std = @import("std");
const draw = @import("draw.zig");
const font = @import("font.zig");
const theme = @import("theme.zig");
const kbd = @import("kbd.zig");
const ui = @import("ui.zig");
const apps_mod = @import("apps.zig");
const appicon = @import("appicon.zig");

pub const namespace = "ryos-launcher";
pub const max_results = 6;

/// Sizes in logical pixels (prototype CSS).
pub const width = 460;
pub const top = 150;
const pad = 10;
const input_h = 42;
const item_h = 44;
const item_gap = 4;
const radius = 18;

pub const Action = union(enum) { none, redraw, close, open: usize };

pub const Launcher = struct {
    query: kbd.Line(128) = .{},
    sel: usize = 0,
    results: [max_results]usize = undefined,
    count: usize = 0,

    pub fn reset(l: *Launcher, apps: *const apps_mod.Apps) void {
        l.query.clear();
        l.sel = 0;
        l.refresh(apps);
    }

    /// Logical height for the current results.
    pub fn height(l: *const Launcher) u32 {
        const rows: u32 = @intCast(@max(l.count, 1));
        return pad * 2 + input_h + rows * (item_h + item_gap);
    }

    /// Picks the results for the query: best matches first; with no query, the pinned apps
    /// and then the rest by name.
    pub fn refresh(l: *Launcher, apps: *const apps_mod.Apps) void {
        const q = l.query.text();
        var best: [max_results]struct { i: usize, score: u8 } = undefined;
        var n: usize = 0;
        if (q.len == 0) {
            for (apps.pinned.items) |i| {
                if (n == max_results) break;
                best[n] = .{ .i = i, .score = 0 };
                n += 1;
            }
        }
        for (apps.entries.items, 0..) |*e, i| {
            if (e.hidden) continue;
            const score: u8 = if (q.len == 0) 1 else match(q, e) orelse continue;
            if (q.len == 0) {
                var seen = false;
                for (best[0..n]) |b| seen = seen or b.i == i;
                if (seen) continue;
            }
            // Insert in order: higher score first, then by name.
            var at = n;
            while (at > 0 and better(apps, score, i, best[at - 1].score, best[at - 1].i)) at -= 1;
            if (at >= max_results) continue;
            var k = @min(n, max_results - 1);
            while (k > at) : (k -= 1) best[k] = best[k - 1];
            best[at] = .{ .i = i, .score = score };
            n = @min(n + 1, max_results);
        }
        for (best[0..n], 0..) |b, k| l.results[k] = b.i;
        l.count = n;
        l.sel = @min(l.sel, if (n > 0) n - 1 else 0);
    }

    fn better(apps: *const apps_mod.Apps, sa: u8, ia: usize, sb: u8, ib: usize) bool {
        // Pinned (score 0 with an empty query) keep their order at the front.
        if (sb == 0) return false;
        if (sa != sb) return sa > sb;
        return std.ascii.lessThanIgnoreCase(apps.entries.items[ia].name, apps.entries.items[ib].name);
    }

    pub fn key(l: *Launcher, k: kbd.Key, apps: *const apps_mod.Apps) Action {
        switch (k.sym) {
            kbd.sym.escape => return .close,
            kbd.sym.enter, kbd.sym.kp_enter => return if (l.count > 0) .{ .open = l.results[l.sel] } else .none,
            kbd.sym.down, kbd.sym.tab => {
                if (l.count > 0) l.sel = (l.sel + 1) % l.count;
                return .redraw;
            },
            kbd.sym.up, kbd.sym.left_tab => {
                if (l.count > 0) l.sel = (l.sel + l.count - 1) % l.count;
                return .redraw;
            },
            kbd.sym.backspace => {
                if (k.ctrl) l.query.clear() else if (!l.query.backspace()) return .none;
                l.sel = 0;
                l.refresh(apps);
                return .redraw;
            },
            else => {
                const t = k.typed();
                if (t.len == 0 or k.ctrl) return .none;
                if (!l.query.append(t)) return .none;
                l.sel = 0;
                l.refresh(apps);
                return .redraw;
            },
        }
    }

    /// The result under the pointer (logical y), if any.
    pub fn rowAt(l: *const Launcher, y: f32) ?usize {
        const first: f32 = pad + input_h;
        if (y < first) return null;
        const row: usize = @intFromFloat((y - first) / (item_h + item_gap));
        return if (row < l.count) row else null;
    }

    pub fn paint(l: *const Launcher, canvas: *draw.Canvas, s: f32, fonts: *const ui.Fonts, t: *const theme.Theme, glass_alpha: f32, apps: *const apps_mod.Apps, icons: ?*appicon.Set) void {
        canvas.clear();
        const w: f32 = @floatFromInt(canvas.width);
        const h: f32 = @floatFromInt(canvas.height);
        ui.glass(canvas, .{ .x = 0, .y = 0, .w = w, .h = h }, radius * s, s, t, glass_alpha);

        // The search line.
        const field: draw.Box = .{ .x = pad * s, .y = pad * s, .w = w - 2 * pad * s, .h = input_h * s };
        canvas.box(field, 11 * s, theme.Theme.c(t.hl, 0.06), null, 0);
        const qpx = 15 * s;
        const base = field.y + field.h / 2 + qpx * 0.36;
        const tx = field.x + 14 * s;
        const q = l.query.text();
        var caret = tx;
        if (q.len == 0) {
            _ = canvas.text(&fonts.ui, "Open an app…", tx, base, qpx, theme.Theme.c(t.ink2, 0.8));
        } else {
            caret = ui.label(canvas, &fonts.ui, q, tx, base, qpx, field.w - 30 * s, theme.Theme.c(t.ink, 1));
        }
        canvas.box(.{ .x = caret + 1 * s, .y = field.y + 11 * s, .w = 1.5 * s, .h = field.h - 22 * s }, 0, theme.Theme.c(t.accent, 1), null, 0);

        // Results.
        var y = field.y + field.h;
        if (l.count == 0) {
            y += item_gap * s;
            const px = 13 * s;
            _ = canvas.text(&fonts.ui, "Nothing matches", field.x + 10 * s, y + item_h * s / 2 + px * 0.36, px, theme.Theme.c(t.ink2, 1));
            return;
        }
        for (l.results[0..l.count], 0..) |entry, i| {
            y += item_gap * s;
            const row: draw.Box = .{ .x = field.x, .y = y, .w = field.w, .h = item_h * s };
            if (i == l.sel) canvas.box(row, 10 * s, theme.Theme.c(t.accent, 0.18), null, 0);
            const e = &apps.entries.items[entry];
            const ic: draw.Box = .{ .x = row.x + 10 * s, .y = row.y + 8 * s, .w = 28 * s, .h = 28 * s };
            ui.appIcon(canvas, fonts, t, icons, ic, e.id, e.name, apps.iconFor(entry, ""), 12 * s);
            const npx = 13 * s;
            const mid = row.y + row.h / 2;
            const small_px = 11 * s;
            // The kind on the right, the name on the left, neither over the other.
            const kind_max = row.w * 0.42;
            const kind = ui.fit(&fonts.ui, e.generic, small_px, kind_max);
            var kind_w = font.textWidth(&fonts.ui, kind.text, small_px / fonts.ui.units_per_em);
            if (kind.cut) kind_w += font.textWidth(&fonts.ui, "…", small_px / fonts.ui.units_per_em);
            const name_x = ic.x + ic.w + 10 * s;
            const name_max = row.x + row.w - 10 * s - kind_w - 12 * s - name_x;
            _ = ui.label(canvas, &fonts.ui, e.name, name_x, mid + npx * 0.36, npx, name_max, theme.Theme.c(t.ink, 1));
            if (e.generic.len > 0) _ = ui.label(canvas, &fonts.ui, e.generic, row.x + row.w - 10 * s - kind_w, mid + small_px * 0.36, small_px, kind_max, theme.Theme.c(t.ink2, 1));
            y += item_h * s;
        }
    }
};

/// How well `query` matches an app: 4 the name starts with it, 3 a word in the name does,
/// 2 the name contains it, 1 its letters appear in order in the name, kind or keywords.
/// Null for no match. Case is ignored (ASCII).
pub fn match(query: []const u8, e: *const apps_mod.Entry) ?u8 {
    if (startsWithIgnoreCase(e.name, query)) return 4;
    var i: usize = 0;
    while (i < e.name.len) : (i += 1) {
        if (i > 0 and !std.ascii.isAlphanumeric(e.name[i - 1]) and startsWithIgnoreCase(e.name[i..], query)) return 3;
    }
    if (std.ascii.findIgnoreCase(e.name, query) != null) return 2;
    if (std.ascii.findIgnoreCase(e.generic, query) != null or std.ascii.findIgnoreCase(e.keywords, query) != null) return 1;
    if (inOrder(query, e.name)) return 1;
    return null;
}

fn startsWithIgnoreCase(text: []const u8, prefix: []const u8) bool {
    return text.len >= prefix.len and std.ascii.eqlIgnoreCase(text[0..prefix.len], prefix);
}

/// The prototype's fuzzy test: every query letter appears in order.
fn inOrder(query: []const u8, text: []const u8) bool {
    var at: usize = 0;
    for (text) |ch| {
        if (at < query.len and std.ascii.toLower(ch) == std.ascii.toLower(query[at])) at += 1;
    }
    return at == query.len;
}

test "names that start with the query come first, then words, then letters in order" {
    var a: apps_mod.Apps = .init();
    defer a.deinit();
    const gpa = a.arena.allocator();
    try a.entries.append(gpa, .{ .id = "brave-browser", .name = "Brave", .exec = "brave", .generic = "Web Browser" });
    try a.entries.append(gpa, .{ .id = "librewolf", .name = "LibreWolf", .exec = "librewolf", .generic = "Web Browser" });
    try a.entries.append(gpa, .{ .id = "org.kde.dolphin", .name = "Dolphin", .exec = "dolphin", .generic = "File Manager" });
    try a.entries.append(gpa, .{ .id = "hidden", .name = "Brave Hidden", .exec = "x", .hidden = true });
    try a.entries.append(gpa, .{ .id = "tb", .name = "The Browser", .exec = "tb" });
    var l: Launcher = .{};
    _ = l.query.append("br");
    l.refresh(&a);
    // Brave starts with it, a word of The Browser does, LibreWolf contains it; Dolphin has no "br".
    try std.testing.expectEqual(@as(usize, 3), l.count);
    try std.testing.expectEqualStrings("Brave", a.entries.items[l.results[0]].name);
    try std.testing.expectEqualStrings("The Browser", a.entries.items[l.results[1]].name);
    try std.testing.expectEqualStrings("LibreWolf", a.entries.items[l.results[2]].name);

    l.query.clear();
    _ = l.query.append("file");
    l.refresh(&a);
    try std.testing.expectEqual(@as(usize, 1), l.count);
    try std.testing.expectEqualStrings("Dolphin", a.entries.items[l.results[0]].name);

    l.query.clear();
    _ = l.query.append("zzz");
    l.refresh(&a);
    try std.testing.expectEqual(@as(usize, 0), l.count);
}

test "keys move the choice round and Enter opens it" {
    var a: apps_mod.Apps = .init();
    defer a.deinit();
    const gpa = a.arena.allocator();
    try a.entries.append(gpa, .{ .id = "a", .name = "Alpha", .exec = "a" });
    try a.entries.append(gpa, .{ .id = "b", .name = "Beta", .exec = "b" });
    var l: Launcher = .{};
    l.reset(&a);
    try std.testing.expectEqual(@as(usize, 2), l.count);
    _ = l.key(.{ .sym = kbd.sym.up }, &a);
    try std.testing.expectEqual(@as(usize, 1), l.sel);
    const act = l.key(.{ .sym = kbd.sym.enter }, &a);
    try std.testing.expectEqual(l.results[1], act.open);
    try std.testing.expect(l.key(.{ .sym = kbd.sym.escape }, &a) == .close);
}

test "at scale 2 the launcher draws the theme's icon at 56 pixels, else the letter" {
    const icon_theme = @import("icon_theme.zig");
    const gpa = std.testing.allocator;
    var fx = try icon_theme.Fixture.create("launcher-hidpi");
    defer fx.destroy();
    try fx.file("icons/T/index.theme", "[Icon Theme]\nName=T\nDirectories=scalable/apps\n[scalable/apps]\nSize=48\nMinSize=8\nMaxSize=512\nType=Scalable\nContext=Applications\n");
    try fx.file("icons/T/scalable/apps/green.svg", "<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 8 8'><rect width='8' height='8' fill='#00ff00'/></svg>");
    const dirs = [_][]const u8{fx.abs("icons")};
    defer gpa.free(dirs[0]);
    var set: appicon.Set = .init(gpa, .{ .dirs = &dirs }, "T");
    defer set.deinit();

    var a: apps_mod.Apps = .init();
    defer a.deinit();
    try a.entries.append(a.arena.allocator(), .{ .id = "g", .name = "Green", .exec = "g", .icon = "green" });
    try a.entries.append(a.arena.allocator(), .{ .id = "n", .name = "None", .exec = "n", .icon = "missing" });
    var l: Launcher = .{};
    l.reset(&a);
    const fonts = try ui.Fonts.init();
    const w = width * 2;
    const h = l.height() * 2;
    const px = try gpa.alloc(u32, w * h);
    defer gpa.free(px);
    const mask = try gpa.alloc(f32, w * h);
    defer gpa.free(mask);
    const acc = try gpa.alloc(f32, (w + 2) * h);
    defer gpa.free(acc);
    var c: draw.Canvas = .{ .pixels = px, .width = w, .height = h, .mask = mask, .acc = acc };
    l.paint(&c, 2, &fonts, &theme.doomsday, 0.62, &a, &set);
    // First row's icon box: x = (pad + 10) * 2, y = (pad + input_h + item_gap + 8) * 2, 56 square.
    const x0 = (pad + 10) * 2;
    const y0 = (pad + input_h + item_gap + 8) * 2;
    try std.testing.expectEqual(@as(u32, 0xff00ff00), px[y0 * w + x0]);
    try std.testing.expectEqual(@as(u32, 0xff00ff00), px[(y0 + 55) * w + x0 + 55]);
    try std.testing.expect(px[(y0 + 56) * w + x0 + 56] != 0xff00ff00);
    try std.testing.expect(px[(y0 - 1) * w + x0] != 0xff00ff00);
    // It was decoded once, at 56.
    try std.testing.expect(set.peek("green", 56).? != null);
    // The second row has no icon file: its letter circle, the app's colour at its centre.
    const y1 = y0 + (item_h + item_gap) * 2;
    try std.testing.expect(set.peek("missing", 56).? == null);
    try std.testing.expect(px[(y1 + 28) * w + x0 + 28] != 0xff00ff00);
    try std.testing.expect(px[(y1 + 28) * w + x0 + 28] >> 24 == 0xff);
}
