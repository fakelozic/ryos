//! Crashes with made-up faults: in tests, and as pictures (`zig build shots-crashes -- FOLDER`).

const std = @import("std");
const frame = @import("frame");
const app_mod = @import("app.zig");
const App = app_mod.App;
const Play = frame.Play(App);
const t = std.testing;

/// Saturday, 2 January 2027, 15:10.
const now = 1798902600;
const day = 86400;
const sample = std.fmt.comptimePrint(
    \\from at=1
    \\fault program=folio kind=crash ours=yes count=3 first={d} last={d} by_week="2,0,1,0" since=0.1.441 release=0.1.460 text="SIGABRT: index out of bounds: index 4, len 4" where="Lines.at+0x1f, view.draw+0x22"
    \\fault program=ryo-lamp kind=said ours=yes count=2 first={d} last={d} by_week="2,0,0,0" since=0.1.457 release=0.1.460 text="Can’t reach the monitor" where=""
    \\fault program=watchtower kind=crash ours=yes count=1 first={d} last={d} by_week="1,0,0,0" since=0.1.450 release=0.1.450 text="SIGSEGV" where="read.Worker.step+0x8"
    \\fault program=librewolf kind=crash ours=no count=1 first={d} last={d} by_week="0,1,0,0" since="" release="" text="SIGTRAP" where=""
    \\done
    \\
, .{ now - 17 * day, now - 4080, now - 2 * day, now - 63000, now - 5 * day, now - 5 * day, now - 9 * day, now - 9 * day });

fn make(gpa: std.mem.Allocator) anyerror!App {
    var a: App = .init(gpa, .empty);
    a.zone.deinit(gpa);
    a.zone = .utc;
    a.twelve = false;
    a.asked = true;
    errdefer a.deinit();
    try a.broken.hear(sample);
    try a.name_();
    // Their `.desktop` files aren't there in a test.
    for (a.known) |*k| for ([_][2][]const u8{ .{ "folio", "Text Editor" }, .{ "watchtower", "System Monitor" }, .{ "librewolf", "LibreWolf" } }) |n| if (std.mem.eql(u8, n[0], k.program)) {
        k.name = n[1];
        k.icon = n[0];
    };
    return a;
}
const options: Play.Options = .{ .name = app_mod.name, .rail = app_mod.rail, .size = app_mod.size, .clock = now, .logo = @embedFile("logo") };
const scenes = [_]Play.Scene{
    .{ .name = "crashes" },
    .{ .name = "crashes-light", .dark = false },
    .{ .name = "crashes-2x", .scale = 240 },
    .{ .name = "crashes-none-light", .dark = false, .run = none },
    .{ .name = "crashes-unread", .run = unread },
    .{ .name = "crashes-one", .run = one },
    .{ .name = "crashes-long", .run = long },
    .{ .name = "crashes-small", .size = .{ 480, 360 } },
    .{ .name = "crashes-search-light", .dark = false, .run = find },
};
fn none(p: *Play) !void {
    try p.app.broken.hear("from at=1\ndone\n");
    try p.app.name_();
    p.h.ui.refresh();
}
fn unread(p: *Play) !void {
    try p.app.broken.hear("");
    try p.app.name_();
    p.h.ui.refresh();
}
fn one(p: *Play) !void {
    try p.click("place", 2);
    try p.over("fault", 0);
}
const much = blk: {
    var all: []const u8 = "";
    for (1..13) |i| all = all ++ std.fmt.comptimePrint("{d}: changes could not be written to the folder. ", .{i});
    break :blk all;
};
/// A program with much to say: as many lines as there is room for, and no more.
fn long(p: *Play) !void {
    try p.app.broken.hear(std.fmt.comptimePrint("from at=1\nfault program=folio kind=said ours=yes count=1 first={d} last={d} by_week=\"1,0,0,0\" since=0.1.460 release=0.1.460 text=\"" ++ much ++ "\" where=\"\"\ndone\n", .{ now - 4080, now - 4080 }));
    try p.app.name_();
    p.h.ui.refresh();
}
fn find(p: *Play) !void {
    try p.key(.f, .{ .ctrl = true });
    try p.write("wolf");
}

pub fn main(init: std.process.Init) !void {
    return frame.play.shots(App, init, make, options, &scenes);
}

test "every scene can be drawn, in pieces as whole" {
    try frame.play.all(App, make, options, &scenes);
}

test "a place shows its own, search finds by name and by what was said, Escape shows all again" {
    const fonts = frame.look.fontsForTests();
    const p = try t.allocator.create(Play);
    defer t.allocator.destroy(p);
    try p.init(t.allocator, &fonts, try make(t.allocator), options, .{ .name = "" });
    defer p.deinit();
    try t.expectEqual(4, p.app.known.len);
    try t.expectEqualStrings("librewolf", p.app.known[3].program);
    _ = try p.place("fault", 3);
    try p.click("place", 1);
    try t.expectEqualStrings("folio", p.app.only);
    try t.expectError(error.NotFound, p.place("fault", 1));
    try p.click("place", 0);
    try p.key(.f, .{ .ctrl = true });
    try p.write("monitor");
    // System Monitor, and who can't reach one.
    _ = try p.place("fault", 1);
    try t.expectError(error.NotFound, p.place("fault", 2));
    try p.key(.escape, .{});
    _ = try p.place("fault", 3);
}

test "the report says what is shown, with what Linux calls it" {
    const fonts = frame.look.fontsForTests();
    const p = try t.allocator.create(Play);
    defer t.allocator.destroy(p);
    try p.init(t.allocator, &fonts, try make(t.allocator), options, .{ .name = "" });
    defer p.deinit();
    try p.click("copy", 0);
    const words = p.f.window.copy.?;
    for ([_][]const u8{ "Text Editor (folio): Crashed 3 times", "RyOS 0.1.460", "SIGABRT: index out of bounds: index 4, len 4", "In Lines.at, view.draw (Lines.at+0x1f, view.draw+0x22)", "LibreWolf (librewolf): Crashed once" }) |w| try t.expect(std.mem.find(u8, words, w) != null);
}

test "with the keyboard alone: Tab to the list, down, and into the rows" {
    const fonts = frame.look.fontsForTests();
    const p = try t.allocator.create(Play);
    defer t.allocator.destroy(p);
    try p.init(t.allocator, &fonts, try make(t.allocator), options, .{ .name = "" });
    defer p.deinit();
    try p.key(.tab, .{});
    try p.key(.down, .{});
    try t.expectEqualStrings("folio", p.app.only);
    try p.key(.up, .{});
    try t.expectEqualStrings("", p.app.only);
    for (0..8) |_| try p.key(.tab, .{});
    try p.key(.tab, .{});
    try t.expect(p.app.at > 0);
}
