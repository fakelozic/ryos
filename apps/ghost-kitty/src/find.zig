//! Finding words in what a tab printed: the words as they are typed, and Ghostty's own search, which is
//! asked a little at a time so that no key waits for it. Lines that were pressed together stay so.

const std = @import("std");
const zui = @import("zui");
const vt = @import("vt");

const sys = zui.os.sys;

/// So many hits are kept at first, and so many more each time one goes past the last of them. A single letter
/// is in there a million times, and each hit takes memory.
const hits_kept = 5000;

/// What the drawing knows a hit by: any one, and the one it is at.
pub const Mark = enum(u8) { hit, current };

pub const Way = enum { older, newer };

/// A row and a letter in it.
pub const Spot = struct { x: usize, y: usize };

pub const Find = struct {
    words: zui.Field = .{},
    /// What is typed goes here, not to the program.
    typing: bool = true,
    /// The first letter and the first row that aren't covered by the box above them.
    clear: Spot = .{ .x = 0, .y = 0 },
    /// The hit it is at would lie under the box, and can't be moved from there: the box is at the lower edge.
    low: bool = false,
    search: ?vt.search.Terminal = null,
    /// Where to go once there is a hit there.
    want: ?Way = null,
    /// It isn't through yet, and goes on with `step`.
    busy: bool = false,
    most: usize = hits_kept,
    /// Something was printed since the last `step`, or the lines lie elsewhere now. Whoever does that says so.
    fresh: bool = true,
    /// The hits in the view are others since the last `mark`, or the one it is at is another.
    moved: bool = true,

    pub fn deinit(f: *Find, gpa: std.mem.Allocator, t: *vt.Terminal) void {
        f.stop(t);
        f.words.deinit(gpa);
    }

    fn stop(f: *Find, t: *vt.Terminal) void {
        if (f.search) |*s| s.deinit(t);
        f.search = null;
        f.want = null;
        f.busy = false;
        f.low = false;
    }

    /// Looks for the words as they are now, and goes to the newest hit if it is to go anywhere.
    pub fn begin(f: *Find, gpa: std.mem.Allocator, t: *vt.Terminal, want: ?Way) void {
        f.stop(t);
        f.most = hits_kept;
        f.fresh = true;
        f.moved = true;
        if (f.words.text().len == 0) return;
        f.search = vt.search.Terminal.init(gpa, f.words.text()) catch return;
        f.want = want;
        f.busy = true;
    }

    pub fn go(f: *Find, way: Way) void {
        if (f.search == null) return;
        f.want = way;
        f.busy = true;
    }

    /// Takes in what was printed since, and goes on for so long at most.
    pub fn step(f: *Find, t: *vt.Terminal, most_ns: u64) void {
        const until = sys.monoNs() + most_ns;
        const old = if (f.search) |*s| s else return;
        // Nothing is looked through again that is as it was.
        const fresh = f.fresh;
        f.fresh = false;
        old.feed(t, fresh);
        // A program that prints without end brings hits without end, also of lines that are long gone: then it
        // begins anew, from the end.
        const anew = f.kept(old) > f.most + 2 * hits_kept;
        if (anew) f.begin(old.alloc, t, f.want);
        const s = if (f.search) |*s| s else return;
        if (anew) {
            s.feed(t, true);
            f.fresh = false;
        }
        while (true) {
            if (f.want) |way| if (f.went(t, s, way)) {
                f.want = null;
            };
            const state = s.status();
            f.busy = state != .complete and f.kept(s) < f.most;
            if (!f.busy) break;
            // A piece at least, however little time there is: else it would never end.
            if (state == .running) _ = s.tick() else s.feed(t, false);
            if (sys.monoNs() >= until) break;
        }
        // The view may have moved.
        s.feed(t, false);
        if (fresh or s.stale_viewport_matches) f.moved = true;
        if (f.low) f.low = under: {
            const hit = (s.activeScreenSearch() orelse break :under false).selectedMatch() orelse break :under false;
            const pages = &t.screens.active.pages;
            break :under f.covered(pages, hit, place(pages, hit.startPin()) orelse break :under false);
        };
    }

    /// The hits on both screens: a program over the whole window has one of its own.
    fn kept(_: *const Find, s: *vt.search.Terminal) usize {
        var n: usize = 0;
        var all = s.screens.iterator();
        while (all.next()) |one| n += one.value.matchesLen();
        return n;
    }

    /// False: that hit may still be found.
    fn went(f: *Find, t: *vt.Terminal, s: *vt.search.Terminal, way: Way) bool {
        const screen = s.activeScreenSearch() orelse return false;
        const whole = s.status() == .complete;
        const n = screen.matchesLen();
        if (n == 0) return whole;
        const at: ?usize = if (screen.selected) |one| one.idx else null;
        // From the last one it goes on with the first, but only once it is known which is the last.
        switch (way) {
            .older => if (at) |i| if (i + 1 >= n and !whole) {
                if (f.kept(s) >= f.most) f.most = f.kept(s) + hits_kept;
                return false;
            },
            .newer => if (at) |i| if (i == 0 and !whole) return true,
        }
        f.moved = true;
        // The library's "next" is the older one.
        if (s.select(t, if (way == .older or at == null) .next else .prev, .none) catch return true)
            if (screen.selectedMatch()) |hit| f.show(t, hit);
        return true;
    }

    /// Brings a hit into view, and out from under the box.
    fn show(f: *Find, t: *vt.Terminal, hit: vt.highlight.Flattened) void {
        const pages = &t.screens.active.pages;
        f.low = false;
        if (place(pages, hit.startPin())) |p| if (!f.covered(pages, hit, p)) return;
        t.screens.active.scroll(.{ .pin = hit.startPin() });
        t.scrollViewport(.{ .delta = -@as(isize, @intCast(pages.rows / 3)) });
        if (place(pages, hit.startPin())) |p| f.low = f.covered(pages, hit, p);
    }

    fn covered(f: *const Find, pages: *vt.PageList, hit: vt.highlight.Flattened, start: Spot) bool {
        if (start.y >= f.clear.y) return false;
        const end = place(pages, hit.endPin()) orelse return true;
        return end.x >= f.clear.x or end.y != start.y;
    }

    /// Where it is in the view; null outside of it.
    fn place(pages: *vt.PageList, pin: vt.Pin) ?Spot {
        const p = pages.pointFromPin(.viewport, pin) orelse return null;
        return if (p.viewport.y < pages.rows) .{ .x = p.viewport.x, .y = p.viewport.y } else null;
    }

    /// Marks the hits in the view. Only right after `step`: the hits know their lines by where they are in memory.
    pub fn mark(f: *Find, gpa: std.mem.Allocator, state: *vt.RenderState) void {
        f.moved = false;
        const s = if (f.search) |*s| s else return;
        state.updateHighlightsFlattened(gpa, @backingInt(Mark.hit), s.viewportMatches() catch return) catch {};
        const screen = s.activeScreenSearch() orelse return;
        if (screen.selectedMatch()) |hit| state.updateHighlightsFlattened(gpa, @backingInt(Mark.current), &.{hit}) catch {};
    }

    /// Selects the hit it is at, so that it can be copied and is still seen once the box is gone.
    pub fn select(f: *Find, t: *vt.Terminal) void {
        const s = if (f.search) |*s| s else return;
        s.feed(t, true);
        const screen = s.activeScreenSearch() orelse return;
        const hit = screen.selectedMatch() orelse return;
        t.screens.active.select(.init(hit.startPin(), hit.endPin(), false)) catch {};
    }

    /// Which hit it is at, and of how many. The newest is the first.
    pub fn count(f: *Find, buf: *[48]u8) []const u8 {
        const s = if (f.search) |*s| s else return "";
        const screen = s.activeScreenSearch() orelse return "";
        const n = screen.matchesLen();
        if (n == 0) return if (f.busy) "" else "No matches";
        const more = if (s.status() == .complete) "" else "+";
        return (if (screen.selected) |one|
            std.fmt.bufPrint(buf, "{d} of {d}{s}", .{ one.idx + 1, n, more })
        else
            std.fmt.bufPrint(buf, "{d}{s} {s}", .{ n, more, if (n == 1 and more.len == 0) "match" else "matches" })) catch "";
    }
};

const testing = std.testing;

/// A terminal to look through.
fn terminal(rows: u16) !vt.Terminal {
    return .init(testing.io, testing.allocator, .{ .cols = 40, .rows = rows, .max_scrollback_bytes = 10_000_000 });
}

fn finish(f: *Find, t: *vt.Terminal) !void {
    for (0..5000) |_| {
        f.fresh = true;
        f.step(t, 0);
        if (!f.busy) return;
    }
    return error.NeverDone;
}

test "it goes from the newest hit to older ones and around, and brings each into view" {
    const gpa = testing.allocator;
    var t = try terminal(12);
    defer t.deinit(gpa);
    var stream = t.vtStream();
    defer stream.deinit();
    var line: [32]u8 = undefined;
    for (0..3000) |i| stream.nextSlice(try std.fmt.bufPrint(&line, "{s} {d}\r\n", .{ if (i % 1000 == 7) "Needle" else "hay", i }));

    var f: Find = .{ .clear = .{ .x = 20, .y = 2 } };
    defer f.deinit(gpa, &t);
    var buf: [48]u8 = undefined;
    f.words.put(gpa, "needle");
    f.begin(gpa, &t, .older);
    try finish(&f, &t);
    try testing.expectEqualStrings("1 of 3", f.count(&buf));
    for ([_][]const u8{ "2 of 3", "3 of 3", "1 of 3" }) |want| {
        f.go(.older);
        try finish(&f, &t);
        try testing.expectEqualStrings(want, f.count(&buf));
        const hit = f.search.?.activeScreenSearch().?.selectedMatch().?;
        const p = Find.place(&t.screens.active.pages, hit.startPin()).?;
        try testing.expect(p.x == 0 and p.y < 12 and !f.low);
    }
    f.go(.newer);
    try finish(&f, &t);
    try testing.expectEqualStrings("3 of 3", f.count(&buf));

    // What comes later is found too, and the one it is at stays the same one.
    stream.nextSlice("needle at last\r\n");
    f.fresh = true;
    f.step(&t, 0);
    try testing.expectEqualStrings("4 of 4", f.count(&buf));

    // The one it was at is selected in the end.
    f.select(&t);
    const words = try t.screens.active.selectionString(gpa, .{ .sel = t.screens.active.selection.? });
    defer gpa.free(words);
    try testing.expectEqualStrings("Needle", words);

    f.words.pickAll();
    f.words.put(gpa, "nothing like it");
    f.begin(gpa, &t, .older);
    try finish(&f, &t);
    try testing.expectEqualStrings("No matches", f.count(&buf));
}

test "a letter that is everywhere doesn't fill the memory, and all are reached" {
    const gpa = testing.allocator;
    var t = try terminal(12);
    defer t.deinit(gpa);
    var stream = t.vtStream();
    defer stream.deinit();
    for (0..4000) |_| stream.nextSlice("e\r\n");
    var f: Find = .{};
    defer f.deinit(gpa, &t);
    f.words.put(gpa, "e");
    f.begin(gpa, &t, null);
    f.most = 100;
    try finish(&f, &t);
    const screen = f.search.?.activeScreenSearch().?;
    const first = screen.matchesLen();
    try testing.expect(first >= 100 and first < 10_000 and screen.selected == null);
    for (0..first + 1) |_| {
        f.go(.older);
        try finish(&f, &t);
    }
    try testing.expectEqual(first, screen.selected.?.idx);
}

test "hits in the view are marked by row and letter" {
    const gpa = testing.allocator;
    var t = try terminal(12);
    defer t.deinit(gpa);
    var stream = t.vtStream();
    defer stream.deinit();
    stream.nextSlice("ab 漢字 cd\r\n\r\n漢字");
    var f: Find = .{};
    defer f.deinit(gpa, &t);
    f.words.put(gpa, "漢字");
    f.begin(gpa, &t, .older);
    try finish(&f, &t);
    var state: vt.RenderState = .empty;
    defer state.deinit(gpa);
    try state.update(gpa, &t);
    f.mark(gpa, &state);
    const rows = state.row_data.items(.highlights);
    try testing.expectEqual(1, rows[0].items.len);
    try testing.expectEqual(@backingInt(Mark.hit), rows[0].items[0].tag);
    // To the last letter's first half.
    try testing.expectEqual([2]u16{ 3, 5 }, rows[0].items[0].range);
    try testing.expectEqual(0, rows[1].items.len);
    // The one it is at is both.
    try testing.expectEqual(2, rows[2].items.len);
    try testing.expectEqual(@backingInt(Mark.current), rows[2].items[1].tag);
}

test "a flood of hits doesn't fill the memory either" {
    const gpa = testing.allocator;
    var t = try terminal(12);
    defer t.deinit(gpa);
    var stream = t.vtStream();
    defer stream.deinit();
    var f: Find = .{};
    defer f.deinit(gpa, &t);
    f.words.put(gpa, "e");
    f.begin(gpa, &t, .older);
    for (0..40) |_| {
        for (0..1000) |_| stream.nextSlice("e\r\n");
        f.fresh = true;
        f.step(&t, 0);
        try testing.expect(f.kept(&f.search.?) < 5 * hits_kept);
    }
    f.go(.older);
    try finish(&f, &t);
    try testing.expect(f.search.?.activeScreenSearch().?.selected != null);
}

test "what lies under the box moves out from there, or the box does" {
    const gpa = testing.allocator;
    var t = try terminal(12);
    defer t.deinit(gpa);
    var stream = t.vtStream();
    defer stream.deinit();
    stream.nextSlice("                              here\r\n\r\n\r\nhere\r\n");
    var f: Find = .{ .clear = .{ .x = 20, .y = 2 } };
    defer f.deinit(gpa, &t);
    f.words.put(gpa, "here");
    f.begin(gpa, &t, .older);
    try finish(&f, &t);
    try testing.expect(!f.low);
    f.go(.older);
    try finish(&f, &t);
    // Nothing is above it: there is nowhere to go.
    try testing.expect(f.low);
    f.go(.older);
    try finish(&f, &t);
    try testing.expect(!f.low);

    // The window gets another size meanwhile, and a program takes it over and leaves again.
    try t.resize(gpa, .{ .cols = 18, .rows = 9 });
    f.go(.older);
    try finish(&f, &t);
    stream.nextSlice("\x1b[?1049hhere too");
    try finish(&f, &t);
    var buf: [48]u8 = undefined;
    try testing.expectEqualStrings("1 match", f.count(&buf));
    stream.nextSlice("\x1b[?1049l");
    try finish(&f, &t);
}
