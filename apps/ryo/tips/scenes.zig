//! Tips with made-up shortcuts: in tests, and as pictures (`zig build shots-tips -- FOLDER`).

const std = @import("std");
const frame = @import("frame");
const app_mod = @import("app.zig");
const tips = @import("tips.zig");
const App = app_mod.App;
const Play = frame.Play(App);
const t = std.testing;

const said =
    \\key id=menu of=desktop title="Open the app menu" keys=Super
    \\key id=search of=desktop title="Open search" keys="Super + Space"
    \\key id=clipboard of=desktop title="Open the clipboard" keys="Super + V"
    \\key id=news of=desktop title=Notifications keys="Super + N"
    \\key id=lock of=desktop title="Lock the screen" keys=""
    \\key id=capture of=desktop title="Take a screenshot" keys=Print
    \\key id=print-screen of=desktop title="Screenshot of the whole screen at once" keys="Shift + Print"
    \\key id=print-window of=desktop title="Screenshot of the window in use at once" keys="Alt + Print"
    \\key id=colour of=desktop title="Take a colour from the screen" keys="Super + Shift + C"
    \\key id=overview of=windows title="All windows side by side" keys="Super + W"
    \\key id=half of=windows title="Window on one half of the screen" keys="Super + ← or →"
    \\key id=end of=windows title="End an app that hangs" keys="Super + Ctrl + Escape"
    \\key id=space of=workspaces title="Go to a workspace" keys="Super + 1–6"
    \\key id=space-send of=workspaces title="Send window to a workspace" keys="Super + Shift + 1–6"
    \\done
    \\
;
fn make(gpa: std.mem.Allocator) anyerror!App {
    var a: App = .init(gpa, .empty);
    a.asked = true;
    const text = try gpa.dupe(u8, said);
    defer gpa.free(text);
    try t.expect(a.keys.hear(text));
    return a;
}
const options: Play.Options = .{ .name = app_mod.name, .rail = app_mod.rail, .size = app_mod.size, .logo = @embedFile("logo") };
const scenes = [_]Play.Scene{
    .{ .name = "tips" },
    .{ .name = "tips-light", .dark = false },
    .{ .name = "tips-windows", .run = on(.windows) },
    .{ .name = "tips-windows-light", .dark = false, .run = on(.windows) },
    .{ .name = "tips-files", .run = on(.files) },
    .{ .name = "tips-files-light", .dark = false, .run = on(.files) },
    .{ .name = "tips-one", .run = one(.type_less) },
    .{ .name = "tips-one-light", .dark = false, .run = one(.side_by_side) },
    .{ .name = "tips-one-screenshot", .run = one(.screenshot) },
    .{ .name = "tips-search-light", .dark = false, .run = find },
    .{ .name = "tips-search-nothing", .run = findNothing },
    .{ .name = "tips-shortcuts", .run = shortcuts },
    .{ .name = "tips-shortcuts-light", .dark = false, .run = shortcuts },
    .{ .name = "tips-small", .size = .{ 480, 360 } },
    .{ .name = "tips-small-one", .size = .{ 480, 360 }, .run = one(.file_in_dock) },
    .{ .name = "tips-large", .size = .{ 1700, 1000 } },
    .{ .name = "tips-2x", .scale = 240, .run = one(.find_pointer) },
    .{ .name = "tips-all", .size = .{ 1120, 1250 }, .run = everything },
    .{ .name = "tips-all-light", .dark = false, .size = .{ 1120, 1250 }, .run = everything },
};
fn on(comptime p: tips.Place) *const fn (*Play) anyerror!void {
    return struct {
        fn run(x: *Play) !void {
            try x.click("place", @backingInt(p));
        }
    }.run;
}
fn one(comptime i: tips.Id) *const fn (*Play) anyerror!void {
    return struct {
        fn run(x: *Play) !void {
            x.app.go(.{ .tip = i });
        }
    }.run;
}
fn find(p: *Play) !void {
    try p.key(.f, .{ .ctrl = true });
    try p.write("how do I move a window");
}
fn findNothing(p: *Play) !void {
    try p.key(.f, .{ .ctrl = true });
    try p.write("zebra");
}
fn shortcuts(p: *Play) !void {
    try p.click("shortcuts", 0);
}
/// Nothing typed: every tip, to look at all pictures at once.
fn everything(p: *Play) !void {
    p.app.go(.found);
}

pub fn main(init: std.process.Init) !void {
    return frame.play.shots(App, init, make, options, &scenes);
}

test "every scene can be drawn, in pieces as whole" {
    try frame.play.all(App, make, options, &scenes);
}
fn play(fonts: anytype) !*Play {
    const p = try t.allocator.create(Play);
    errdefer t.allocator.destroy(p);
    try p.init(t.allocator, fonts, try make(t.allocator), options, .{ .name = "" });
    return p;
}
test "a tip opens, leads to the next and back again, and its button opens what it is about" {
    const fonts = frame.look.fontsForTests();
    const p = try play(&fonts);
    defer t.allocator.destroy(p);
    defer p.deinit();
    try p.click("tip", @backingInt(tips.Id.type_less));
    try t.expectEqual(tips.Id.type_less, p.app.at.tip);
    try p.click("open", 0);
    try t.expectEqualStrings("shorts", p.f.window.open.word(1).?);
    try p.click("next", 0);
    try t.expectEqual(tips.Id.file_in_dock, p.app.at.tip);
    try p.key(.escape, .{});
    try p.key(.left, .{ .alt = true });
    try t.expectEqual(tips.Place.good, p.app.at.place);
    try p.click("forward", 0);
    try t.expectEqual(tips.Id.type_less, p.app.at.tip);
}
test "a question in a whole sentence finds its tip, back leads to what was found, and an emptied field back to where it began" {
    const fonts = frame.look.fontsForTests();
    const p = try play(&fonts);
    defer t.allocator.destroy(p);
    defer p.deinit();
    for ([_]struct { []const u8, tips.Id }{
        .{ "how do I move a window", .move_anywhere },
        .{ "screenshot", .screenshot },
        .{ "app is frozen", .hanging },
        .{ "print screen", .whole_screen },
        .{ "clipbord", .clipboard },
        .{ "where is my cursor?", .find_pointer },
        .{ "always on top", .pin_window },
        .{ "restore a deleted file", .undo_files },
    }) |x| {
        p.app.search.set(t.allocator, x[0], x[0].len);
        p.app.at = .found;
        const got = p.app.first(&p.f);
        errdefer std.debug.print("{s}: {?t}\n", .{ x[0], got });
        try t.expectEqual(x[1], got.?);
    }
    p.app.search.set(t.allocator, "", 0);
    p.app.at = .{ .place = .sound };
    try p.key(.f, .{ .ctrl = true });
    try p.write("zip");
    try t.expect(p.app.at == .found);
    try p.key(.enter, .{});
    try t.expectEqual(tips.Id.into_zip, p.app.at.tip);
    try p.click("back", 0);
    try t.expect(p.app.at == .found);
    try t.expectEqualStrings("zip", p.app.search.text());
    try p.key(.f, .{ .ctrl = true });
    try p.key(.escape, .{});
    try t.expectEqual(tips.Place.sound, p.app.at.place);
    try t.expectEqual(0, p.app.search.text().len);
}
test "without Settings a tip still says what to do, and the page of shortcuts says where to look" {
    const fonts = frame.look.fontsForTests();
    const p = try play(&fonts);
    defer t.allocator.destroy(p);
    defer p.deinit();
    p.app.keys = .{};
    p.app.go(.{ .tip = .screenshot });
    p.h.ui.invalidate();
    try p.look_();
    try p.click("shortcuts", 0);
    try t.expectError(error.NotFound, p.place("change", 0));
}
test "no name of a tip is cut on the narrowest card" {
    const fonts = frame.look.fontsForTests();
    const p = try play(&fonts);
    defer t.allocator.destroy(p);
    defer p.deinit();
    for (&tips.all) |*x| {
        errdefer std.debug.print("{s}: {s}\n", .{ x.title, x.brief });
        try t.expect(p.f.wide(app_mod.title_style, x.title) <= App.words_least);
        try t.expect(p.f.wide(app_mod.brief_style, x.brief) <= App.words_least);
    }
}
