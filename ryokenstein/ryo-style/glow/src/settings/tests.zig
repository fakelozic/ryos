//! Settings used as a person does, with pretend hands: what the design's own checks look for, and what they
//! never tried.

const std = @import("std");
const zui = @import("zui");
const pages = @import("pages.zig");
const state = @import("state.zig");
const hands = @import("hands.zig");
const files = @import("files.zig");
const scenes = @import("scenes.zig");
const pictures = @import("pictures.zig");
const kit = @import("../kit.zig");
const Play = scenes.Play;
const Page = pages.Page;
const Id = state.Id;
const What = pages.What;
const t = std.testing;
const ms = std.time.ns_per_ms;
const second = std.time.ns_per_s;

fn play() !*Play {
    const p = try t.allocator.create(Play);
    errdefer t.allocator.destroy(p);
    try p.init(t.allocator, 1);
    try p.draw();
    return p;
}
fn done(p: *Play) void {
    p.deinit();
    t.allocator.destroy(p);
}

fn row(p: *Play, what: What) !*const pages.Row {
    for (p.s.rowsNow()) |g| for (g.rows) |*r| if (r.id.what == what) return r;
    return error.NoSuchRow;
}

test "the pages: by hand, back and on again, and by the way they belong to each other" {
    const p = try play();
    defer done(p);
    const s = &p.s;
    try t.expectEqual(.look, s.page);
    try t.expect(!s.canTravel(-1) and !s.canTravel(1));
    try p.clickAt(120, 147);
    try t.expectEqual(.panel, s.page);
    try p.click(.{ .what = .jump, .n = @backingInt(Page.tray) });
    try t.expectEqual(.tray, s.page);
    try p.press(.left, .{ .alt = true });
    try t.expectEqual(.panel, s.page);
    try p.press(.right, .{ .alt = true });
    try t.expectEqual(.tray, s.page);
    try p.click(.{ .what = .crumb });
    try t.expectEqual(.panel, s.page);
    // Another way from the middle: what lay ahead is gone.
    try p.press(.left, .{ .alt = true });
    try p.press(.left, .{ .alt = true });
    try t.expectEqual(.panel, s.page);
    s.go(.sound);
    try t.expect(!s.canTravel(1));
    // More pages than are remembered: the oldest go.
    for (0..50) |i| s.go(if (i % 2 == 0) .net else .bell);
    while (s.canTravel(-1)) s.travel(-1);
    try p.draw();
    try t.expect(s.page == .net or s.page == .bell);
}

test "with the keys alone: through the list, a page, its choices and its sliders" {
    const p = try play();
    defer done(p);
    const s = &p.s;
    try p.press(.tab, .{});
    try t.expect(s.focused(.{ .what = .search }));
    try p.press(.tab, .{});
    try t.expect(s.focused(.{ .what = .nav }) and s.ringed);
    try p.press(.down, .{});
    try p.press(.down, .{});
    try t.expectEqual(.wins, s.page);
    try t.expect(s.focused(.{ .what = .nav }));
    try p.press(.end, .{});
    try t.expectEqual(.info, s.page);
    try p.press(.down, .{});
    try t.expectEqual(.info, s.page);
    try p.press(.home, .{});
    try p.press(.up, .{});
    try t.expectEqual(.look, s.page);
    try p.press(.tab, .{});
    try t.expect(s.focused(.{ .what = .mode }));
    try p.press(.left, .{});
    try t.expectEqual(.light, s.choices().mode);
    try p.press(.left, .{});
    try t.expectEqual(.light, s.choices().mode);
    try p.press(.end, .{});
    try t.expectEqual(.auto, s.choices().mode);
    try p.press(.tab, .{});
    try p.press(.right, .{});
    try p.press(.right, .{});
    try t.expectEqual(.mint, s.choices().color);
    // Wallpapers: the arrows go about, space chooses.
    try p.press(.tab, .{});
    try t.expect(s.focus.?.what == .all);
    try p.press(.tab, .{});
    try t.expect(s.focus.?.what == .wall);
    try p.press(.right, .{});
    try p.press(.right, .{});
    const was = s.choices().wall.name;
    try p.press(.space, .{});
    try t.expect(!std.mem.eql(u8, was, s.choices().wall.name));
    // Back with Shift, all the way round.
    const all = s.stops.items.len;
    const from = s.focus.?;
    for (0..all) |_| try p.press(.tab, .{ .shift = true });
    try t.expect(s.focused(from));

    s.go(.keys);
    try p.draw();
    s.focus = .{ .what = .repeat };
    const rate = s.choices().keyboard.rate;
    try p.press(.right, .{});
    try p.press(.up, .{});
    try p.press(.left, .{});
    // It is written down when no more keys follow.
    try t.expectEqual(rate, s.choices().keyboard.rate);
    p.h.advance(400 * ms);
    try p.draw();
    try t.expectEqual(rate + 1, s.choices().keyboard.rate);
}

test "every stop of every page is reached once, is in sight then, and has a ring" {
    const p = try play();
    defer done(p);
    const s = &p.s;
    scenes.radio(s);
    for (std.enums.values(Page)) |page| {
        if (!pages.there(s, page)) continue;
        s.go(page);
        try p.draw();
        var seen: std.AutoHashMapUnmanaged(u64, void) = .empty;
        defer seen.deinit(t.allocator);
        for (0..s.stops.items.len) |_| {
            try p.press(.tab, .{});
            const id = s.focus.?;
            errdefer std.debug.print("{t}: {t} {d}\n", .{ page, id.what, id.n });
            try t.expect(!(try seen.getOrPut(t.allocator, @as(u64, @backingInt(id.what)) << 56 ^ id.n)).found_existing);
            const r = for (s.stops.items) |q| {
                if (s.focused(q.id)) break q.r;
            } else return error.Lost;
            const area = s.scroll.area;
            if (r.x >= area.x) try t.expect(r.y >= area.y - 1 and r.bottom() <= area.bottom() + 1);
        }
    }
}

test "the search finds what is meant" {
    const p = try play();
    defer done(p);
    const s = &p.s;
    try p.press(.f, .{ .ctrl = true });
    try p.write("passwords");
    // Only the clipboard has to do with them.
    try t.expectEqual(1, s.hits.len);
    // What belongs to a switch that is off leads to the switch.
    s.set(.{ .what = .clip_on }, .{ .on = false });
    try p.press(.f, .{ .ctrl = true });
    try p.write("images");
    try t.expect(s.hits.len >= 1 and s.hits[0].page == .clip);
    try p.press(.enter, .{});
    try p.draw();
    try t.expect(s.page == .clip and s.found != null);
    s.set(.{ .what = .clip_on }, .{ .on = true });
    for ([_]struct { []const u8, Page, What }{
        .{ "turn off animations", .effects, .motion },
        .{ "125%", .screen, .scale },
        .{ "mouse speed", .mouse, .speed },
        .{ "dns", .net, .dns },
        .{ "walpaper", .look, .wall },
        .{ "browser", .apps, .web },
        .{ "seconds", .panel, .seconds },
        .{ "corner", .bell, .corner },
        .{ "slack", .bell, .mute },
    }) |q| {
        errdefer std.debug.print("\"{s}\": {d} found, first {t} {t}\n", .{ q[0], s.hits.len, if (s.hits.len > 0) s.hits[0].page else .look, if (s.hits.len > 0) s.hits[0].row.id.what else .value });
        try p.press(.f, .{ .ctrl = true });
        try p.write(q[0]);
        try t.expect(s.hits.len > 0);
        const at = for (s.hits, 0..) |*h, i| {
            if (h.page == q[1] and h.row.id.what == q[2]) break i;
        } else return error.NotFound;
        try t.expect(at < 3);
        for (0..at) |_| try p.press(.down, .{});
        try p.press(.enter, .{});
        try t.expectEqual(q[1], s.page);
        try t.expectEqual(q[2], s.found.?.id.what);
        try t.expect(s.focused(s.found.?.id));
        try t.expectEqual(0, s.field.text().len);
    }
    try p.press(.f, .{ .ctrl = true });
    try p.write("zzqqx");
    try t.expectEqual(0, s.hits.len);
    try p.press(.enter, .{});
    try p.press(.escape, .{});
    try t.expectEqual(0, s.field.text().len);
    try t.expectEqual(.bell, s.page);
}

test "what is grey stays where it is, does nothing, and shows the way to its switch" {
    const p = try play();
    defer done(p);
    const s = &p.s;
    s.go(.panel);
    try p.draw();
    const seconds = try p.where(.{ .what = .seconds });
    const as = try p.where(.{ .what = .memory_as });
    try p.click(.{ .what = .memory });
    try t.expectEqual(.off, s.choices().panel.memory);
    try t.expectEqual(seconds.y, (try p.where(.{ .what = .seconds })).y);
    try t.expect((try row(p, .memory_as)).off);
    try p.clickAt(as.right() - 20, as.y + as.h / 2);
    try t.expectEqual(.off, s.choices().panel.memory);
    try p.press(.f, .{ .ctrl = true });
    try p.write((try row(p, .memory_as)).alone());
    try t.expect(s.hits[0].owner != null);
    try p.press(.enter, .{});
    try t.expectEqual(What.memory, s.found.?.id.what);
    try t.expect(std.mem.startsWith(u8, s.snack.words.slice(), "First turn on"));
    try p.click(.{ .what = .memory });
    const again = try p.where(.{ .what = .memory_as });
    try p.clickAt(again.right() - 20, again.y + again.h / 2);
    try t.expectEqual(.number, s.choices().panel.memory);
    // Off and on again: it is as it was.
    try p.click(.{ .what = .memory });
    try p.click(.{ .what = .memory });
    try t.expectEqual(.number, s.choices().panel.memory);
}

test "with every switch off, nothing grey can be used on any page" {
    const p = try play();
    defer done(p);
    const s = &p.s;
    var grey: usize = 0;
    for (std.enums.values(Page)) |page| {
        if (!pages.there(s, page)) continue;
        s.go(page);
        var on: [64]Id = undefined;
        var n: usize = 0;
        for (s.rowsNow()) |g| for (g.rows) |*r| if (r.kind == .toggle and r.kind.toggle) {
            on[n] = r.id;
            n += 1;
        };
        for (on[0..n]) |id| s.set(id, .{ .on = false });
        try p.draw();
        for (s.rowsNow()) |g| for (g.rows) |*r| if (r.off) {
            grey += 1;
            for (s.stops.items) |q| if (q.id.eql(r.id)) {
                std.debug.print("{s}: “{s}” is grey and can be used\n", .{ @tagName(page), r.label });
                return error.GreyIsUsed;
            };
        };
    }
    try t.expect(grey >= 5);
}

test "a display is only changed when it is said to stay" {
    const p = try play();
    defer done(p);
    const s = &p.s;
    s.go(.screen);
    try p.draw();
    s.set(.{ .what = .scale }, .{ .pick = 1 });
    try p.draw();
    try t.expectEqual(125, s.choices().trial.?.scale);
    try t.expect(std.mem.endsWith(u8, s.dialog.?.words.slice(), "if you do nothing."));
    p.h.advance(14 * second + ms);
    try p.draw();
    try t.expect(std.mem.endsWith(u8, s.dialog.?.words.slice(), "if you do nothing."));
    p.h.advance(second);
    try p.draw();
    try t.expect(s.dialog == null and s.choices().trial == null and s.choices().displays.len == 0);

    s.set(.{ .what = .scale }, .{ .pick = 2 });
    try p.draw();
    // Nothing under the question can be pressed.
    try p.clickAt(120, 277);
    try t.expectEqual(.screen, s.page);
    try p.press(.escape, .{});
    try t.expect(s.dialog == null and s.choices().displays.len == 0);

    s.set(.{ .what = .scale }, .{ .pick = 2 });
    try p.draw();
    try p.click(.{ .what = .yes });
    try t.expect(s.dialog == null and s.choices().trial == null);
    try t.expectEqual(150, s.choices().displays[0].scale);
    try t.expectEqualStrings("DP-1", s.choices().displays[0].name);
    p.h.advance(20 * second);
    try p.draw();
    try t.expectEqual(150, s.choices().displays[0].scale);
}

test "a list: opened, gone through with the keys, letters, the mouse; whatever else is pressed closes it" {
    const p = try play();
    defer done(p);
    const s = &p.s;
    s.go(.apps);
    try p.draw();
    s.focus = .{ .what = .web };
    try p.press(.down, .{});
    try t.expect(s.menu != null);
    // It starts at what is chosen.
    const now = (try row(p, .web)).kind.select.now.?;
    try t.expect(now > 0);
    try t.expectEqual(now, s.menu.?.at);
    try p.press(.escape, .{});
    try t.expect(s.menu == null);
    try p.press(.space, .{});
    try p.write("libre");
    try t.expectEqualStrings("LibreWolf", (try row(p, .web)).kind.select.names[s.menu.?.at]);
    try p.press(.enter, .{});
    try t.expect(s.menu == null);
    try t.expectEqualStrings("LibreWolf", (try row(p, .web)).kind.select.names[(try row(p, .web)).kind.select.now.?]);
    try p.click(.{ .what = .web });
    try t.expect(s.menu != null);
    const r = s.menu.?.r;
    try p.clickAt(r.x + 20, r.bottom() + 4 + 4 + 16);
    try t.expect(s.menu == null);
    try t.expectEqual(0, (try row(p, .web)).kind.select.now.?);
    try p.click(.{ .what = .web });
    try p.clickAt(120, 277);
    try t.expect(s.menu == null);
    try t.expectEqual(.apps, s.page);
    // A long one goes to the end and stays inside the window.
    s.go(.time);
    try p.draw();
    s.openMenu(.{ .what = .zone });
    try p.draw();
    try p.press(.end, .{});
    try t.expectEqual((try row(p, .zone)).kind.select.names.len - 1, s.menu.?.at);
    try t.expect(s.menu.?.scroll.to == s.menu.?.scroll.most);
    try p.press(.tab, .{});
    try t.expect(s.menu == null);
}

test "the clipboard: every row counts, and all of it is cleared only after a yes" {
    const p = try play();
    defer done(p);
    const s = &p.s;
    s.go(.clip);
    try p.draw();
    const c = &s.app.store.now.clip;
    try p.click(.{ .what = .clip_pictures });
    try p.click(.{ .what = .clip_stay });
    try p.click(.{ .what = .clip_secrets });
    try t.expect(!c.pictures and !c.stay and c.secrets);
    s.set(.{ .what = .clip_most }, .{ .pick = 2 });
    try t.expectEqual(500, c.most);
    try t.expectEqualStrings("17 items", (try row(p, .clip_clear)).help);
    const before = c.cleared;
    for ([_]zui.input.Key{ .escape, .enter }) |k| {
        try p.click(.{ .what = .clip_clear });
        try t.expectEqual(.clear, s.dialog.?.what);
        try t.expectEqual(before, c.cleared);
        if (k == .enter) {
            // Nobody chose anything yet: it only comes to Cancel.
            try p.press(.enter, .{});
            try t.expect(s.dialog != null and s.focused(.{ .what = .no }) and c.cleared == before);
            try p.press(.tab, .{});
            try t.expect(s.focused(.{ .what = .yes }));
        }
        try p.press(k, .{});
        try t.expect(s.dialog == null);
    }
    try t.expect(c.cleared == before + 1 and s.copies == 0);
    try p.draw();
    // Nothing to clear any more.
    try t.expect(!(try row(p, .clip_clear)).kind.button.ready);
    try p.click(.{ .what = .clip_on });
    try t.expect(!c.on);
}

test "a shortcut of one's own" {
    const p = try play();
    defer done(p);
    const s = &p.s;
    const n = for (pages.shortcuts, 0..) |q, i| {
        if (std.mem.eql(u8, q.field, "settings")) break i;
    } else unreachable;
    s.go(.shortcuts);
    try p.draw();
    try p.click(.{ .what = .keys, .n = n });
    try t.expect(s.dialog.?.what == .keys and !s.dialog.?.ready);
    try p.press(.j, .{});
    try t.expect(!s.dialog.?.ready);
    try t.expectEqualStrings("Add Ctrl, Alt, Shift or Super.", s.dialog.?.words.slice());
    // A large letter alone would never be typed again.
    try p.press(.j, .{ .shift = true });
    try t.expect(!s.dialog.?.ready);
    try p.press(.d, .{ .super = true });
    try t.expect(!s.dialog.?.ready);
    try t.expect(std.mem.find(u8, s.dialog.?.words.slice(), "Used for “") != null);
    try p.press(.enter, .{});
    try t.expect(s.dialog != null);
    // Keys that mean something else everywhere else in here.
    try p.press(.q, .{ .ctrl = true });
    try t.expectEqualStrings("Ctrl + Q", s.dialog.?.words.slice());
    // It always says what the keys are for.
    try t.expect(std.mem.startsWith(u8, s.dialog.?.title.slice(), "Shortcut for "));
    try t.expect(!s.asks.close);
    try p.press(.page_up, .{ .super = true, .shift = true });
    try t.expectEqualStrings("Super + Shift + Page Up", s.dialog.?.words.slice());
    try p.press(.j, .{ .ctrl = true });
    try p.press(.enter, .{});
    try t.expect(s.dialog == null);
    try t.expectEqualStrings("Ctrl + J", s.choices().keys.settings);
    try p.click(.{ .what = .reset_keys });
    try p.click(.{ .what = .yes });
    try t.expectEqualStrings("Super + I", s.choices().keys.settings);
}

test "words that are typed: with a caret, by hand and by key, and given up with Escape" {
    const p = try play();
    defer done(p);
    const s = &p.s;
    s.go(.info);
    try p.draw();
    try p.click(.{ .what = .name });
    try t.expect(s.editing != null);
    try p.press(.a, .{ .ctrl = true });
    try p.write("Attic");
    try p.press(.escape, .{});
    try t.expect(s.editing == null);
    try t.expectEqualStrings("Studio PC", s.pc.name.slice());
    try p.press(.enter, .{});
    try t.expect(s.editing != null);
    try p.press(.a, .{ .ctrl = true });
    try p.write("Attic");
    try p.press(.enter, .{});
    try t.expectEqualStrings("Attic", s.pc.name.slice());
    // Empty it stays what it was.
    try p.press(.enter, .{});
    try p.press(.a, .{ .ctrl = true });
    try p.press(.backspace, .{});
    try p.press(.tab, .{});
    try t.expectEqualStrings("Attic", s.pc.name.slice());
    // Pasted with a line's end.
    try p.press(.f, .{ .ctrl = true });
    hands.paste(s, "mint\n");
    try p.draw();
    try t.expectEqualStrings("mint", s.field.text());
    try t.expect(s.hits.len > 0);
    try p.press(.a, .{ .ctrl = true });
    try t.expectEqual(.cut, p.keyDown(.x, .{ .ctrl = true }, .pressed));
    hands.cut(s);
    try p.draw();
    try t.expectEqual(0, s.hits.len);
}

test "a slider writes once, when it is let go" {
    const p = try play();
    defer done(p);
    const s = &p.s;
    s.go(.mouse);
    try p.draw();
    const r = try p.where(.{ .what = .speed });
    const was = s.choices().mouse.speed;
    const y = r.y + r.h / 2;
    p.h.move(r.x + 8, y);
    p.h.press(r.x + 8, y);
    try p.draw();
    p.h.move(r.right() - 1, y);
    try p.draw();
    try t.expectEqual(was, s.choices().mouse.speed);
    try t.expect(s.held != null);
    p.h.release(r.right() - 1, y);
    try p.draw();
    const top = (try row(p, .speed)).kind.range.high;
    try t.expectEqual(top, @as(f32, @floatFromInt(s.choices().mouse.speed)));
    // Never past its ends.
    s.focus = .{ .what = .speed };
    try p.press(.right, .{});
    p.h.advance(second);
    try p.draw();
    try t.expectEqual(top, @as(f32, @floatFromInt(s.choices().mouse.speed)));
}

test "the plate between two choices is slid by hand" {
    const p = try play();
    defer done(p);
    const s = &p.s;
    const r = try p.where(.{ .what = .windows });
    const y = r.y + r.h / 2;
    p.h.move(r.x + 30, y);
    p.h.press(r.x + 30, y);
    try p.draw();
    p.h.move(r.x + 60, y);
    try p.draw();
    p.h.move(r.right() - 5, y);
    try p.draw();
    try t.expectEqual(.glass, s.choices().windows);
    p.h.release(r.right() - 5, y);
    try p.draw();
    try t.expectEqual(.solid, s.choices().windows);
}

test "a wallpaper seen large: another one, taken, or left alone" {
    const p = try play();
    defer done(p);
    const s = &p.s;
    const was: @import("../app.zig").Name = .of(s.choices().wall.name);
    // It comes up under the mouse, or when the keys are there.
    const ours: Id = .{ .what = .large, .n = kit.hash(was.slice()) };
    try p.click(.{ .what = .wall, .n = ours.n });
    try t.expect(s.viewer == null);
    for (0..40) |_| if (!s.focused(ours)) try p.press(.tab, .{});
    try p.press(.enter, .{});
    try t.expect(s.viewer != null);
    try p.press(.right, .{});
    try p.press(.escape, .{});
    try t.expect(s.viewer == null);
    try t.expectEqualStrings(was.slice(), s.choices().wall.name);
    // The keys are where they were.
    try t.expect(s.focused(ours));
    try p.press(.enter, .{});
    try p.press(.left, .{});
    try p.press(.enter, .{});
    try t.expect(s.viewer == null);
    try t.expect(!std.mem.eql(u8, was.slice(), s.choices().wall.name));
}

test "the three on the first page: they stay where they are until one comes back" {
    const p = try play();
    defer done(p);
    const s = &p.s;
    const all = s.wallsNow();
    const before = s.threeNow()[0..3].*;
    try t.expectEqualStrings("afterglow", all[before[0]].slice());
    const third: Id = .{ .what = .wall, .n = kit.hash(all[before[2]].slice()) };
    try p.click(third);
    try t.expectEqualStrings(all[before[2]].slice(), s.choices().wall.name);
    try t.expectEqualSlices(usize, &before, s.threeNow());
    s.go(.panel);
    s.go(.look);
    try p.draw();
    try t.expectEqualSlices(usize, &.{ before[2], before[0], before[1] }, s.threeNow());
    // A name in the file that is nobody's: the first of ours stands there.
    var c = s.choices().*;
    c.wall.name = "own:gone.png";
    c.wall.used = &.{ "nobody", "own:gone.png" };
    s.app.store.set(c);
    s.go(.panel);
    s.go(.look);
    try p.draw();
    try t.expectEqualStrings("afterglow", all[s.threeNow()[0]].slice());
}

test "all wallpapers: the parts of the list, the search, the keys, and one's own taken away and brought back" {
    const p = try play();
    defer done(p);
    const s = &p.s;
    try p.walls(.{ 1320, 900 });
    const ours = s.wallsNow().len;
    try t.expectEqual(ours, s.shelfNow().len);
    try t.expectEqual(1, s.shelved(.used));
    try t.expectEqual(0, s.shelved(.own));
    // One alone is used at once; of many, none.
    try p.bring(&.{"Beach"});
    try t.expectEqualStrings("Beach", pictures.titleOf(s.choices().wall.name));
    try t.expectEqual(.own, s.shelf);
    try p.bring(&.{ "Hill", "Lake", "Town" });
    try t.expectEqual(4, s.shelfNow().len);
    try t.expectEqual(ours + 4, s.wallsNow().len);
    // The search looks at the part that is shown.
    _ = p.keyDown(.f, .{ .ctrl = true }, .pressed);
    try p.write("LAK");
    try t.expectEqual(1, s.shelfNow().len);
    try p.press(.down, .{});
    try p.press(.enter, .{});
    try t.expectEqualStrings("Lake", pictures.titleOf(s.choices().wall.name));
    // The one in use goes: another takes its place, and with Undo it is there again.
    s.clearSearch();
    try p.draw();
    s.focus = .{ .what = .wall, .n = kit.hash(s.choices().wall.name) };
    const lake: @import("../app.zig").Name = .of(s.choices().wall.name);
    try p.press(.delete, .{});
    try t.expectEqual(3, s.shelfNow().len);
    try t.expectEqualStrings("afterglow", s.choices().wall.name);
    try t.expect(s.focus.?.what == .wall and s.focus.?.n != kit.hash(lake.slice()));
    try p.click(.{ .what = .undo });
    try t.expectEqual(4, s.shelfNow().len);
    try t.expectEqualStrings(lake.slice(), s.choices().wall.name);
    // The arrows go from picture to picture, up and down by a whole row.
    s.shelve(.all);
    try p.draw();
    const at = struct {
        fn at(q: *state.Settings) usize {
            return for (q.order.items, 0..) |i, j| {
                if (kit.hash(q.wallsNow()[i].slice()) == q.focus.?.n) break j;
            } else 99;
        }
    }.at;
    s.focus = .{ .what = .wall, .n = kit.hash(s.wallsNow()[s.order.items[0]].slice()) };
    try p.draw();
    try p.press(.right, .{});
    try p.press(.right, .{});
    try t.expectEqual(2, at(s));
    try t.expect(s.columns > 2);
    try p.press(.down, .{});
    try t.expectEqual(2 + s.columns, at(s));
    try p.press(.up, .{});
    try p.press(.left, .{});
    try t.expectEqual(1, at(s));
    try p.press(.end, .{});
    try p.press(.right, .{});
    try t.expectEqual(ours + 3, at(s));
    // One of ours stays, whatever is pressed.
    s.shelve(.all);
    try p.draw();
    s.focus = .{ .what = .wall, .n = kit.hash("afterglow") };
    try p.press(.delete, .{});
    try t.expectEqual(ours + 4, s.wallsNow().len);
    // Tab: the pictures are one stop, and never two times.
    var walls_seen: usize = 0;
    s.focus = null;
    try p.draw();
    for (0..20) |_| {
        try p.press(.tab, .{});
        if (s.focus.?.what == .wall) walls_seen += 1;
        if (s.focus.?.what == .search and walls_seen > 0) break;
    }
    try t.expectEqual(1, walls_seen);
    try p.press(.escape, .{});
    try t.expect(s.asks.close);
}

test "fonts and the size of words" {
    const p = try play();
    defer done(p);
    const s = &p.s;
    defer kit.setLarger(1);
    s.go(.type);
    try p.draw();
    try p.click(.{ .what = .font });
    try p.write("noto");
    try p.press(.enter, .{});
    try t.expectEqualStrings("Noto Sans", s.choices().text.font);
    try t.expectEqual(2, (try row(p, .font)).kind.select.now);
    // Another size counts at once, for every word there is.
    const words = "Everything is measured";
    const style = @import("parts.zig").faces.label;
    const was = kit.measure(&p.fonts, style, words);
    s.set(.{ .what = .text_size }, .{ .pick = 2 });
    try t.expectApproxEqRel(was * 16.0 / 14.0, kit.measure(&p.fonts, style, words), 0.001);
    // One that isn't here any more: the list says what stands in for it.
    var c = s.choices().*;
    c.text.font = "Taken away";
    s.app.store.set(c);
    s.stir();
    try p.draw();
    try t.expectEqual(1, (try row(p, .font)).kind.select.now);
    s.go(.look);
    try p.draw();
    for (s.rowsNow()) |g| for (g.rows) |r| if (r.kind == .jump and r.kind.jump.page == .type) try t.expectEqualStrings("Inter", r.kind.jump.value);
    // As long as nobody said what there is, nothing is offered.
    try s.families.hear("");
    s.go(.type);
    try p.draw();
    try t.expectError(error.NoSuchRow, row(p, .font));
}

test "every page with the largest words, in the smallest window" {
    const p = try play();
    defer done(p);
    const s = &p.s;
    defer kit.setLarger(1);
    scenes.radio(s);
    s.set(.{ .what = .side }, .{ .pick = 1 });
    s.set(.{ .what = .text_size }, .{ .pick = 2 });
    try p.h.resize(@import("view.zig").min_size);
    for (std.enums.values(Page)) |page| {
        if (!pages.there(s, page)) continue;
        errdefer std.debug.print("{t}\n", .{page});
        s.go(page);
        try p.draw();
        for (s.stops.items) |q| try t.expect(q.r.x >= 0 and q.r.right() <= 600.5);
    }
}

test "a narrow window: the list closes, and the search box opens over the page" {
    const p = try play();
    defer done(p);
    const s = &p.s;
    const rail = &s.rail;
    try p.h.resize(.{ 761, 700 });
    try p.draw();
    try t.expectEqual(252, s.scroll.area.x);
    try p.h.resize(.{ 760, 700 });
    try p.frame();
    // In one movement, not with a jump.
    p.h.advance(60 * ms);
    try p.frame();
    try t.expect(s.scroll.area.x > 56 and s.scroll.area.x < 252);
    try p.draw();
    try t.expectEqual(56, s.scroll.area.x);
    try t.expectEqual(0, rail.words.target);
    const top = s.scroll.area.y;
    // Its signs are pressed as its rows are.
    try p.clickAt(28, 147);
    try t.expectEqual(.panel, s.page);
    try p.clickAt(28, 62);
    try t.expect(s.focused(.{ .what = .search }) and s.scroll.area.y > top);
    const box = for (s.stops.items) |q| {
        if (q.id.what == .search) break q.r;
    } else return error.NotThere;
    try t.expectEqual(742, box.w);
    try p.write("sound");
    // While there are words in it, a press beside it closes nothing.
    try p.clickAt(400, 690);
    try t.expect(s.scroll.area.y > top and s.field.text().len == 5);
    try p.press(.escape, .{});
    try p.press(.escape, .{});
    try t.expectEqual(top, s.scroll.area.y);
    try p.clickAt(28, 62);
    try p.clickAt(400, 690);
    try t.expect(s.focus == null and s.scroll.area.y == top);
    // Wide again: all of it is back.
    try p.h.resize(.{ 1080, 820 });
    try p.draw();
    try t.expect(s.scroll.area.x == 252 and rail.words.target == 1);
}

test "the time zone: a password is asked for only if one would help" {
    const p = try play();
    defer done(p);
    const s = &p.s;
    s.go(.time);
    try p.draw();
    const hear = struct {
        fn hear(q: *@TypeOf(p.*), said: []const u8) !void {
            q.s.job.said.clearRetainingCapacity();
            try q.s.job.said.appendSlice(q.s.app.gpa, said);
            q.s.ended(false);
            try q.draw();
        }
    }.hear;
    s.doing = .zone;
    s.want = .of("Europe/Lisbon");
    s.zone = s.want;
    try hear(p, "Failed to set time zone: Invalid time zone");
    try t.expect(s.dialog == null);
    try t.expectEqual(.nothing, s.doing);
    try t.expectEqualStrings("", s.want.slice());
    // The row says again how it really is.
    try t.expect(!std.mem.eql(u8, "Europe/Lisbon", s.zone.slice()));
    try t.expectEqualStrings("Couldn’t change the time zone.", s.snack.words.slice());
    s.doing = .zone;
    s.want = .of("Europe/Lisbon");
    try hear(p, "Failed to set time zone: Interactive authentication required.");
    const a = &s.dialog.?.ask;
    try t.expect(a.state == .waits);
    try hear(p, "Sorry, try again.\nsudo: 1 incorrect password attempt");
    try t.expect(a.state == .wrong and a.fault == .password and a.tries == 1);
    // It was right, but the other program failed.
    try hear(p, "\x06Failed to set time zone: Input/output error");
    try t.expect(a.fault == .broken and a.tries == 1 and s.doing == .zone);
    s.answer(false);
    try t.expect(s.doing == .nothing);
}

test "the network: a password that is wrong, then right" {
    const p = try play();
    defer done(p);
    const s = &p.s;
    scenes.radio(s);
    s.go(.wireless);
    try p.draw();
    const name = "Garden";
    const i = &s.app.internet;
    i.joining = .of(name);
    s.app.joined(name, .{ .fault = .password });
    i.joined = .{ .name = .of(name), .wrong = .{ .fault = .password } };
    try p.draw();
    try t.expect(s.dialog.?.what == .wifi and !s.dialog.?.ready);
    try p.press(.enter, .{});
    try t.expect(s.dialog.?.ask.state == .waits);
    try p.write("wrong one");
    try t.expect(s.dialog.?.ready);
    try p.press(.enter, .{});
    try t.expect(s.dialog.?.ask.state == .trying);
    // While it is tried it can't be tried again.
    try p.press(.enter, .{});
    try t.expect(s.dialog != null);
    i.asks = .{};
    i.joined = .{ .name = .of(name), .wrong = .{ .fault = .password } };
    try p.draw();
    try t.expect(s.dialog.?.ask.state == .wrong and s.dialog.?.ask.all);
    try p.write("right one");
    try p.press(.enter, .{});
    i.joined = .{ .name = .of(name), .wrong = null };
    try p.draw();
    try t.expect(s.dialog == null);
    // Taken back while it is tried: it ends there.
    s.app.joined(name, .{ .fault = .password });
    i.joined = .{ .name = .of(name), .wrong = .{ .fault = .password } };
    try p.draw();
    try p.write("word");
    try p.press(.enter, .{});
    try t.expect(i.asks.join);
    try p.press(.escape, .{});
    try t.expect(s.dialog == null and !i.asks.join and i.joining.len == 0);
}

test "a question that comes while another is open" {
    const p = try play();
    defer done(p);
    const s = &p.s;
    scenes.radio(s);
    s.go(.screen);
    try p.draw();
    s.set(.{ .what = .scale }, .{ .pick = 1 });
    try t.expect(s.dialog.?.what == .display and s.choices().trial != null);
    // The network didn't work out meanwhile: that is said, and the question stays.
    const i = &s.app.internet;
    i.joining = .of("Garden");
    s.app.joined("Garden", .{ .fault = .password });
    i.joined = .{ .name = .of("Garden"), .wrong = .{ .fault = .password } };
    try p.draw();
    try t.expect(s.dialog.?.what == .display);
    try t.expectEqualStrings("Couldn’t connect to Garden.", s.snack.words.slice());
    // One that has to be asked puts the display back first.
    s.open(.{ .what = .forget, .title = .of("x"), .words = .{}, .yes = "x" });
    try t.expect(s.dialog.?.what == .forget and s.choices().trial == null);
    s.answer(false);
    try t.expect(s.dialog == null);
}

test "every page in every size and look: nothing outside the window, and a part drawn anew is as the whole" {
    const p = try play();
    defer done(p);
    const s = &p.s;
    scenes.radio(s);
    for ([_][2]u32{ .{ 1080, 820 }, .{ 600, 480 }, .{ 900, 1400 } }) |size| {
        try p.h.resize(size);
        for (std.enums.values(Page)) |page| {
            if (!pages.there(s, page)) continue;
            errdefer std.debug.print("{t} at {d}x{d}\n", .{ page, size[0], size[1] });
            s.go(page);
            try p.draw();
            try p.h.expectFullRedraw();
            for (s.stops.items) |q| try t.expect(q.r.x >= 0 and q.r.right() <= @as(f32, @floatFromInt(size[0])) + 0.5);
            // The first thing on it, changed.
            const id = for (s.stops.items) |q| {
                if (q.r.x > s.scroll.area.x and q.id.what != .crumb and q.id.what != .jump and q.id.what != .name) break q.id;
            } else continue;
            s.focus = id;
            s.ringed = true;
            s.act = .{ .id = id, .act = .more };
            s.stir();
            try p.draw();
            try p.h.expectFullRedraw();
            if (s.dialog != null) s.answer(false);
            s.menu = null;
        }
    }
}

test "without motion nothing slides, and nothing moves at rest" {
    const p = try play();
    defer done(p);
    const s = &p.s;
    p.h.ui.setMotion(false);
    s.set(.{ .what = .motion }, .{ .pick = 0 });
    try t.expectEqual(0, s.choices().motion);
    try p.frame();
    try p.frame();
    try t.expect(!p.h.ui.animating);
    s.set(.{ .what = .mode }, .{ .pick = 0 });
    try p.frame();
    try p.frame();
    try t.expect(!p.h.ui.animating);
    try t.expectEqual(null, s.deadline());
}

test "all of it is kept for next time, and another Settings sees it" {
    const p = try play();
    defer done(p);
    p.s.set(.{ .what = .color }, .{ .pick = 1 });
    p.s.set(.{ .what = .side }, .{ .pick = 2 });
    p.s.set(.{ .what = .keep, .n = kit.hash("slack") }, .{ .on = true });
    p.s.set(.{ .what = .mute, .n = kit.hash("slack") }, .{ .on = false });
    p.s.set(.{ .what = .corner }, .{ .pick = 0 });
    var other: state.Settings = undefined;
    try other.init(t.allocator, p.s.app.env);
    defer other.deinit();
    const c = other.choices();
    try t.expectEqual(.pink, c.color);
    try t.expectEqual(.top, c.panel.side);
    try t.expectEqual(.bottom_right, c.notify.place.?);
    try t.expect(pages.has(c.tray.keep, "slack") and pages.has(c.notify.muted, "slack"));
}

test "a new wallpaper is on the small screen of Displays in the very next picture" {
    const p = try play();
    defer done(p);
    const s = &p.s;
    // Chosen here, and chosen by another program while this page is open.
    for ([_]bool{ false, true }) |elsewhere| {
        s.go(.screen);
        try p.draw();
        const before = try t.allocator.dupe(u32, p.h.pixels);
        defer t.allocator.free(before);
        const other = for (s.wallsNow(), 0..) |*w, i| {
            if (!std.mem.eql(u8, w.slice(), s.choices().wall.name)) break i;
        } else return error.OnlyOne;
        if (elsewhere) {
            var there: state.Settings = undefined;
            try there.init(t.allocator, s.app.env);
            defer there.deinit();
            there.set(.{ .what = .wall }, .{ .pick = other });
            // What the window does when it hears that the file is a new one.
            try t.expect(s.app.store.again());
            s.dress();
        } else s.set(.{ .what = .wall }, .{ .pick = other });
        try p.frame();
        const first = try t.allocator.dupe(u32, p.h.pixels);
        defer t.allocator.free(first);
        try t.expect(!std.mem.eql(u32, before, first));
        try p.draw();
        try t.expectEqualSlices(u32, first, p.h.pixels);
    }
}

test "the place of messages: choosing one sends a message there, and so does the button beside its name" {
    const p = try play();
    defer done(p);
    const s = &p.s;
    // With the panel at the bottom they come at the lower right, unless one says otherwise.
    var c = s.choices().*;
    c.panel.side = .bottom;
    s.app.store.set(c);
    s.go(.bell);
    try p.draw();
    try t.expect(!s.asks.note);
    const r = try p.where(.{ .what = .corner });
    try p.clickAt(r.right() - 20, r.y + 20);
    try t.expect(s.choices().notify.place.? == .top_right and s.asks.note);
    s.asks.note = false;
    // The same place once more changes nothing.
    try p.clickAt(r.right() - 20, r.y + 20);
    try t.expect(!s.asks.note);
    try p.click(.{ .what = .note });
    try t.expect(s.asks.note);
    s.asks.note = false;
    s.focus = .{ .what = .corner };
    try p.press(.left, .{});
    try t.expect(s.choices().notify.place.? == .bottom_right and s.asks.note);
}
