//! Reading, links and formatting, driven as the window drives the app.

const std = @import("std");
const zui = @import("zui");
const App = @import("App.zig");
const Reader = @import("view/Reader.zig");
const World = @import("files_test.zig").World;
const test_fonts = @import("test_fonts.zig");
const View = @import("view/View.zig");
const core = @import("core");

const testing = std.testing;
const reading = @import("reading.zig");
const gpa = testing.allocator;
const ks = zui.input.keys.keysym;

const trip =
    \\# Trip
    \\
    \\The first *day* went **well**, see [the second](days/two.md#morning).
    \\
    \\- [ ] pack
    \\- [x] book the
    \\  room
    \\
    \\> Said & done.
    \\
    \\```
    \\a  b
    \\```
    \\
    \\| A | B |
    \\|---|--:|
    \\| 1 | `x\|y` |
    \\
;
const second = "# Two\n\nBack to [the first](../trip.md).\n\n## Morning\n\nCold, with [a page](https://example.org/a?b=1) and [more](../../out/side.md) and [none](x.md).\n\nLater.\n\n- a\n- b\n- c\n- d\n- e\n";
const notes = [_][2][]const u8{ .{ "n/trip.md", trip }, .{ "n/days/two.md", second }, .{ "out/side.md", "# Side\n" }, .{ "n/plain.txt", "# not *this*\n\n  as it is\n" } };

fn long(comptime n: usize) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    for (0..n) |i| try out.print(gpa, "## Part {d}\n\nWords of part {d} that go on for a while, so that the line is longer than the window is wide and has to wrap in both of the views.\n\n- one\n- two\n\n", .{ i, i });
    return out.toOwnedSlice(gpa);
}

test "reading and going back changes nothing at all" {
    const bytes = try long(60);
    defer gpa.free(bytes);
    var w: World = undefined;
    try w.init(&.{.{ "n/long.md", bytes }});
    defer w.deinit();
    try w.start(.{ .files = &.{"n/long.md"} });
    const t = w.app.tab;
    var prng: std.Random.DefaultPrng = .init(9);
    const r = prng.random();
    for (0..60) |_| {
        // Anywhere, with the cursor in view or not.
        w.app.wheel(600, 300, r.intRangeAtMost(i32, -30, 30) * 120, 0);
        if (r.boolean()) t.ed.place(r.uintAtMost(usize, t.doc.len()));
        if (r.boolean()) w.app.after(true);
        try w.frame();
        const was = .{ t.doc.version, t.ed.cursor, w.app.view.top_line, w.app.view.top_y };
        w.alt('r');
        try w.frame();
        try testing.expect(t.reading);
        for (0..r.uintLessThan(usize, 3)) |_| w.keys("ix");
        w.alt('r');
        try w.frame();
        try testing.expect(!t.reading);
        try testing.expectEqual(was, .{ t.doc.version, t.ed.cursor, w.app.view.top_line, w.app.view.top_y });
    }
    try testing.expect(!t.doc.dirty());
    try w.expectText(bytes);
}

test "the file gets shorter while it is read" {
    for ([_][]const u8{ "n/a.txt", "n/a.md" }) |name| {
        const bytes = try long(60);
        defer gpa.free(bytes);
        var w: World = undefined;
        try w.init(&.{.{ name, bytes }});
        defer w.deinit();
        try w.start(.{ .files = &.{name} });
        w.alt('r');
        w.keys("G");
        try w.frame();
        try testing.expect(w.app.reader.top.unit > 100);
        try w.write(name, "one\n\ntwo\n");
        w.app.lookAround();
        try w.frame();
        try w.expectText("one\n\ntwo\n");
        try testing.expect(w.app.tab.reading);
        try testing.expect(w.app.reader.place() == null);
        w.alt('r');
        try w.frame();
        try w.expectText("one\n\ntwo\n");
    }
}

/// The number of the part at the top of a view, by the place in the source it shows there.
fn partAt(bytes: []const u8, at: usize) usize {
    const head = std.mem.findLast(u8, bytes[0..@min(at + 3, bytes.len)], "## Part ") orelse return 0;
    const end = std.mem.findScalarPos(u8, bytes, head, '\n').?;
    return std.fmt.parseInt(usize, bytes[head + 8 .. end], 10) catch unreachable;
}

test "both views show the same passage" {
    const bytes = try long(80);
    defer gpa.free(bytes);
    var w: World = undefined;
    try w.init(&.{.{ "n/long.md", bytes }});
    defer w.deinit();
    try w.start(.{ .files = &.{"n/long.md"} });
    const a = &w.app;
    const d = &a.tab.doc;
    var prng: std.Random.DefaultPrng = .init(4);
    const r = prng.random();
    for (0..40) |_| {
        a.wheel(600, 300, r.intRangeAtMost(i32, -80, 120) * 120, 0);
        try w.frame();
        const from = partAt(bytes, d.lineStart(a.view.top_line));
        w.alt('r');
        try w.frame();
        const at = if (a.reader.place()) |p| partAt(bytes, p.at) else 0;
        // The cursor may be what is kept in place: then the top can differ by a little.
        try testing.expect(at + 3 >= from and at <= from + 3);
        a.wheel(600, 300, r.intRangeAtMost(i32, -80, 120) * 120, 0);
        try w.frame();
        const there = if (a.reader.place()) |p| partAt(bytes, p.at) else 0;
        w.alt('r');
        try w.frame();
        const back = partAt(bytes, d.lineStart(a.view.top_line));
        try testing.expect(back + 3 >= there and back <= there + 3);
        // The cursor came along.
        if (there != at) try testing.expect(a.view.rowTop(d, a.tab.ed.cursor) != null);
    }
    try w.expectText(bytes);
}

var opened: []const u8 = "";
var opened_buf: [200]u8 = undefined;
fn openStub(_: zui.os.Environ, address: []const u8) anyerror!void {
    opened = try std.fmt.bufPrint(&opened_buf, "{s}", .{address});
}

/// Clicks the link with these words.
fn clickLink(w: *World, words: []const u8) !void {
    try w.frame();
    const a = &w.app;
    const area = a.view.editorRect();
    var y = area.y + 2;
    while (y < area.bottom()) : (y += 6) {
        var x = area.x + 2;
        while (x < area.right()) : (x += 4) {
            const k = a.reader.linkAt(&a.view, x, y) orelse continue;
            const l = a.reader.cache.get(k.unit).?;
            const its = l.links.items[k.index];
            if (!std.mem.eql(u8, l.text.items[its.start..its.end], words)) continue;
            try testing.expect(a.opensLink(x, y) and !a.placesCursor(x, y));
            _ = a.press(x, y, .{});
            a.release();
            return w.frame();
        }
    }
    return error.NoSuchLink;
}

test "links open notes to be read, and coming back is where it was" {
    var w: World = undefined;
    try w.init(&notes);
    defer w.deinit();
    try w.start(.{ .folder = "n" });
    const a = &w.app;
    var buf: [4200]u8 = undefined;
    _ = a.openFile(w.path(&buf, "n/trip.md"));
    // Small, so that it scrolls.
    a.resize(700, 260);
    try w.frame();
    w.alt('r');
    a.wheel(400, 120, 0, 12);
    try w.frame();
    const was = a.reader.top;
    const first = a.tab;
    try clickLink(&w, "the second");
    try testing.expectEqualStrings("two.md", a.tab.name);
    try testing.expect(a.tab.reading);
    // At the heading the link names.
    try testing.expectEqualStrings("Morning", a.reader.cache.get(a.reader.top.unit).?.text.items);
    _ = a.reader.scrollTo(false);
    try clickLink(&w, "the first");
    try testing.expectEqual(first, a.tab);
    try testing.expect(a.tab.reading);
    try testing.expectEqual(was.unit, a.reader.top.unit);
    try testing.expectApproxEqAbs(was.y, a.reader.top.y, 0.01);
    try testing.expectEqual(2, a.tabs.items.len - @intFromBool(a.tabs.items[0].path.len == 0));
}

test "a link out of the folder or to a page is asked about first" {
    var w: World = undefined;
    try w.init(&notes);
    defer w.deinit();
    try w.start(.{ .folder = "n" });
    const a = &w.app;
    a.open_fn = &openStub;
    opened = "";
    var buf: [4200]u8 = undefined;
    _ = a.openFile(w.path(&buf, "n/days/two.md"));
    w.alt('r');
    const two = a.tab;
    try clickLink(&w, "a page");
    var words: [400]u8 = undefined;
    try testing.expectEqualStrings("Open https://example.org/a?b=1?", a.asking(&words));
    try testing.expectEqualStrings("", opened);
    w.keys("\x1b");
    try testing.expectEqualStrings("", opened);
    try testing.expect(a.tab.reading);
    try clickLink(&w, "a page");
    w.keys("\r");
    try testing.expectEqualStrings("https://example.org/a?b=1", opened);
    // A file that isn't in the folder.
    try clickLink(&w, "more");
    try testing.expectEqualStrings("Outside this folder: open ~/out/side.md?", a.asking(&words));
    try testing.expectEqual(two, a.tab);
    w.keys("b");
    try testing.expectEqual(two, a.tab);
    try clickLink(&w, "more");
    w.keys("o");
    try testing.expectEqualStrings("side.md", a.tab.name);
    try testing.expect(a.tab.reading);
    _ = a.bring(two.id);
    try clickLink(&w, "none");
    try testing.expectEqualStrings("There is no file ~/n/days/x.md", a.tab.ed.message.text());
    // Nothing a note says runs anything else.
    for ([_][]const u8{ "javascript:x", "file:///etc/passwd", "data:text/html,x", "https://a b", "-x", "vscode://x" }) |to| {
        opened = "";
        try @import("reading.zig").follow(a, to);
        try testing.expect(a.over == .none);
        try testing.expectEqual(two, a.tab);
        try testing.expectEqualStrings("", opened);
    }
}

test "what is copied is what is read" {
    var w: World = undefined;
    try w.init(&notes);
    defer w.deinit();
    try w.start(.{ .files = &.{ "n/trip.md", "n/plain.txt" } });
    const a = &w.app;
    w.alt('r');
    w.ctrl('a');
    try w.frame();
    const all = (try a.reader.copy()).?;
    defer gpa.free(all);
    try testing.expectEqualStrings(
        \\Trip
        \\
        \\The first day went well, see the second.
        \\
        \\- [ ] pack
        \\- [x] book the room
        \\
        \\Said & done.
        \\
        \\a  b
        \\
        \\
    ++ "A\tB\n1\tx|y", all);
    // Plain text is what it is.
    w.down(ks.tab, .tab, .{ .ctrl = true });
    try testing.expectEqualStrings("plain.txt", a.tab.name);
    w.alt('r');
    w.ctrl('a');
    const plain = (try a.reader.copy()).?;
    defer gpa.free(plain);
    try testing.expectEqualStrings(notes[3][1], plain);
    // Escape lets go of it first, then of reading.
    w.keys("\x1b");
    try testing.expect(a.tab.reading and a.reader.selection() == null);
    w.keys("\x1b");
    try testing.expect(!a.tab.reading);
}

test "the search opens over what is read, and Escape goes back to it" {
    var w: World = undefined;
    try w.init(&notes);
    defer w.deinit();
    try w.start(.{ .files = &.{"n/trip.md"} });
    const a = &w.app;
    w.alt('r');
    w.ctrl('p');
    try testing.expect(a.over == .find);
    try w.frame();
    w.keys("\x1b");
    try testing.expect(a.over == .none and a.tab.reading);
    // A place that is found is shown where it is written.
    w.ctrl('p');
    w.keys("went");
    try w.search();
    w.keys("\r");
    try testing.expect(!a.tab.reading);
    try testing.expectEqualStrings("went", a.tab.doc.slice(.{ .start = a.found.?.place.start, .end = a.found.?.place.end }));
}

test "a click while reading is where the cursor goes on" {
    var w: World = undefined;
    try w.init(&notes);
    defer w.deinit();
    try w.start(.{ .files = &.{"n/trip.md"} });
    const a = &w.app;
    w.alt('r');
    try w.frame();
    const area = a.reader.column(&a.view);
    // On "well", past three signs that aren't shown.
    var x = area.x;
    const l = l: {
        for (0..3) |i| if (a.reader.cache.get(@intCast(i))) |l| if (std.mem.startsWith(u8, l.text.items, "The first")) break :l .{ l, i };
        return error.NotShown;
    };
    const f = &l[0].flows.items[0];
    x += f.l.xIn(f.l.rows.items[0], @intCast(std.mem.find(u8, l[0].text.items, "well").?)) + 1;
    var y = area.y + a.reader.top.y;
    for (0..l[1]) |i| y += a.reader.cache.get(@intCast(i)).?.whole();
    _ = a.press(x, y + l[0].above + 5, .{});
    a.release();
    w.alt('r');
    try testing.expectEqual(std.mem.find(u8, trip, "well").?, a.tab.ed.cursor);
}

test "bold, italic, code and tasks by keys, each one step to undo" {
    var w: World = undefined;
    try w.init(&.{ .{ "n/a.md", "one two, three\n- [ ] do\n- [ ] that\n" }, .{ "n/b.txt", "one\n" } });
    defer w.deinit();
    try w.start(.{ .files = &.{ "n/a.md", "n/b.txt" } });
    const a = &w.app;
    w.keys("w");
    w.alt('b');
    try w.expectText("one **two**, three\n- [ ] do\n- [ ] that\n");
    // The cursor is on the same letter, so it goes both ways.
    try testing.expectEqual(6, a.tab.ed.cursor);
    w.alt('i');
    try w.expectText("one ***two***, three\n- [ ] do\n- [ ] that\n");
    w.alt('b');
    try w.expectText("one *two*, three\n- [ ] do\n- [ ] that\n");
    w.keys("uuu");
    try w.expectText("one two, three\n- [ ] do\n- [ ] that\n");
    // A selection over lines: each line on its own.
    w.keys("ggVj");
    w.alt('c');
    try w.expectText("`one two, three`\n- [ ] `do`\n- [ ] that\n");
    w.keys("u");
    w.keys("jVj");
    w.alt('x');
    try w.expectText("one two, three\n- [x] do\n- [x] that\n");
    w.keys("ggVG");
    w.alt('x');
    try w.expectText("- [ ] one two, three\n- [x] do\n- [x] that\n");
    w.keys("uu");
    // Without Vim keys, while typing.
    a.toggleVim();
    a.tab.ed.place(0);
    w.down(ks.right, .right, .{ .shift = true });
    w.down(ks.right, .right, .{ .shift = true });
    w.down(ks.right, .right, .{ .shift = true });
    w.alt('b');
    try testing.expectEqualStrings("one", a.tab.doc.slice(a.tab.ed.selection().?));
    w.alt('b');
    try w.expectText("one two, three\n- [ ] do\n- [ ] that\n");
    try testing.expectEqualStrings("one", a.tab.doc.slice(a.tab.ed.selection().?));
    a.tab.ed.place(a.tab.doc.len());
    w.alt('i');
    w.keys("so");
    try w.expectText("one two, three\n- [ ] do\n- [ ] that\n*so*");
    // Plain text has no signs.
    w.down(ks.tab, .tab, .{ .ctrl = true });
    w.alt('b');
    try w.expectText("one\n");
}

test "anything can be read: whatever is laid out comes from the text, and places hold" {
    var prng: std.Random.DefaultPrng = .init(17);
    const r = prng.random();
    const parts = [_][]const u8{ "- ", "1. ", "> ", "# ", "## ", "    ", "\n", "\n", "\n\n", "```\n", "words and more ", "a", "*", "**", "`", "[a](b)", "[a]: b\n", "[a]", "| a | b |\n|--|--|\n", "| c | d |\n", "|", "[ ] ", "[x] ", "<div>\n", "&amp;", "\\", "  \n", "\t", "\u{e9}", "\u{1F1EE}\u{1F1F3}", "e\u{301}", "\xff", "~~", "---\n", "https://a.b ", "<a@b.c>", "![x](y)" };
    var fonts = test_fonts.fonts();
    var list: zui.draw.List = .init(gpa);
    defer list.deinit();
    for (0..500) |_| {
        var buf: [1500]u8 = undefined;
        var n: usize = 0;
        for (0..r.uintLessThan(usize, 90)) |_| {
            const s = parts[r.uintLessThan(usize, parts.len)];
            @memcpy(buf[n..][0..s.len], s);
            n += s.len;
        }
        var doc: core.Document = try .init(gpa, buf[0..n]);
        defer doc.deinit();
        var v: View = .init(gpa, &fonts);
        defer v.deinit();
        v.family = r.enumValue(@TypeOf(v.family));
        v.resize(&doc, 0, @floatFromInt(r.intRangeAtMost(u32, 120, 1200)), @floatFromInt(r.intRangeAtMost(u32, 120, 700)), .{});
        var rd: Reader = .init(gpa, &fonts);
        defer rd.deinit();
        const markdown = r.uintLessThan(u8, 5) != 0;
        rd.sync(&v, &doc, 1, markdown);
        for (0..12) |_| {
            _ = switch (r.uintLessThan(u8, 6)) {
                0 => rd.scrollTo(r.boolean()),
                // Another program changed the file.
                5 => v: {
                    const from = doc.floorBoundary(r.uintAtMost(usize, doc.len()));
                    const to = doc.floorBoundary(r.intRangeAtMost(usize, from, doc.len()));
                    doc.begin(0);
                    try doc.replace(.{ .start = from, .end = to }, if (r.boolean()) "" else "- new\n\n> text\n");
                    try doc.commit();
                    rd.sync(&v, &doc, 1, markdown);
                    break :v true;
                },
                1 => v: {
                    rd.stepLink(r.boolean());
                    break :v true;
                },
                2 => v: {
                    v.resize(&doc, 0, @floatFromInt(r.intRangeAtMost(u32, 120, 1200)), 400, .{});
                    rd.sync(&v, &doc, 1, markdown);
                    break :v true;
                },
                else => rd.scrollBy(@floatFromInt(r.intRangeAtMost(i32, -400, 500))),
            };
            list.reset();
            try rd.paint(&v, &list);
            rd.presented();
            const x: f32 = @floatFromInt(r.uintLessThan(u32, 1200));
            const y: f32 = @floatFromInt(r.uintLessThan(u32, 700));
            const at = rd.hit(&v, x, y);
            const l = rd.cache.get(at.unit).?;
            try testing.expect(at.at <= l.text.items.len);
            rd.press(at, r.intRangeAtMost(u8, 1, 3), r.boolean());
            if (rd.clicked) |c| try testing.expect(c <= doc.len());
            _ = rd.linkAt(&v, x, y);
            if (try rd.copy()) |c| gpa.free(c);
            // The place on screen, shown again, is the same.
            const was = rd.top;
            if (rd.place()) |p| {
                try testing.expect(p.at <= doc.len());
                rd.show(p);
                const now = rd.place().?;
                if (now.at != p.at or @abs(now.y - p.y) > 0.01) {
                    std.debug.print("text {f}\nwas {any} {any}\nnow {any} {any}\n", .{ std.zig.fmtString(buf[0..n]), was, p, rd.top, now });
                    return error.Moved;
                }
            }
        }
    }
}

test "a drag in the reading view goes on by words after a double click, and by whole parts after a triple one" {
    var w: World = undefined;
    try w.init(&.{.{ "a.md", "One *two* three four.\n\nFive six seven.\n" }});
    defer w.deinit();
    try w.start(.{ .files = &.{"a.md"} });
    w.alt('r');
    try w.frame();
    const r = &w.app.reader;
    r.press(.{ .unit = 0, .at = 9 }, 2, false);
    for ([_]struct { Reader.Pos, []const u8 }{
        .{ .{ .unit = 0, .at = 10 }, "three" },
        .{ .{ .unit = 0, .at = 16 }, "three four" },
        .{ .{ .unit = 1, .at = 6 }, "three four.\n\nFive six" },
        .{ .{ .unit = 0, .at = 5 }, "two three" },
        .{ .{ .unit = 0, .at = 9 }, "three" },
    }) |d| {
        _ = r.dragTo(d[0]);
        const got = (try r.copy()).?;
        defer gpa.free(got);
        try testing.expectEqualStrings(d[1], got);
    }
    r.press(.{ .unit = 1, .at = 6 }, 3, false);
    _ = r.dragTo(.{ .unit = 0, .at = 6 });
    const got = (try r.copy()).?;
    defer gpa.free(got);
    try testing.expectEqualStrings("One two three four.\n\nFive six seven.", got);
}

test "a drag that began in a text that is gone marks only what is there" {
    const bytes = try long(60);
    defer gpa.free(bytes);
    var w: World = undefined;
    try w.init(&.{.{ "n/a.md", bytes }});
    defer w.deinit();
    try w.start(.{ .files = &.{"n/a.md"} });
    w.alt('r');
    w.keys("G");
    try w.frame();
    const a = &w.app;
    // The button stays down while another program writes a short text, and Ctrl+A marks all of that.
    _ = a.press(500, 300, .{ .count = 3 });
    try w.write("n/a.md", "one\n\ntwo\n");
    a.lookAround();
    w.ctrl('a');
    a.dragTo(500, 90);
    const got = (try a.reader.copy()).?;
    defer gpa.free(got);
    try testing.expectEqualStrings("one\n\ntwo", got);
    a.release();
    try w.frame();
}

test "a link opens with the desktop's program, which can be stopped by signals folio waits for itself" {
    const sys = zui.os.sys;
    const linux = std.os.linux;
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var dir_buf: [4096]u8 = undefined;
    const dir = dir_buf[0..try tmp.dir.realPath(io, &dir_buf)];
    var path_buf: [4200]u8 = undefined;
    var out_buf: [4200]u8 = undefined;
    const block = [_:null]?[*:0]const u8{
        try std.fmt.bufPrintSentinel(&path_buf, "PATH={s}:/usr/bin:/bin", .{dir}, 0),
        try std.fmt.bufPrintSentinel(&out_buf, "OUT={s}", .{dir}, 0),
    };
    const env: sys.Environ = .{ .block = &block };
    const address = "https://example.org/a?b=1&c='$(d)'";
    try testing.expectError(error.NoSetsid, reading.openAddress(.empty, address));
    try tmp.dir.writeFile(io, .{
        .sub_path = "xdg-open",
        .data = "#!/bin/sh\ngrep SigBlk /proc/self/status > \"$OUT/half\"\nprintf %s \"$1\" >> \"$OUT/half\"\nmv \"$OUT/half\" \"$OUT/whole\"\n",
        .flags = .{ .permissions = .executable_file },
    });
    var old: linux.sigset_t = undefined;
    _ = linux.sigprocmask(linux.SIG.BLOCK, null, &old);
    defer _ = linux.sigprocmask(linux.SIG.SETMASK, &old, null);
    const stops = try zui.os.signals.block();
    defer sys.close(stops);
    try reading.openAddress(env, address);
    var buf: [400]u8 = undefined;
    const got = for (0..1000) |_| {
        break tmp.dir.readFile(io, "whole", &buf) catch {
            sys.sleepNs(10 * std.time.ns_per_ms);
            continue;
        };
    } else return error.NothingOpened;
    try testing.expectEqualStrings("SigBlk:\t0000000000000000\n" ++ address, got);
}
