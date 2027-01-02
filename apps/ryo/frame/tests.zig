//! The frame on its own: a small app that has one of everything.

const std = @import("std");
const frame = @import("root.zig");
const Frame = frame.Frame;
const t = std.testing;

const Small = struct {
    at: usize = 0,
    name: frame.Field = .{},
    other: frame.Field = .{},
    entered: u32 = 0,
    asks: bool = false,
    answer: ?bool = null,
    picked: ?usize = null,
    undone: bool = false,
    pressed: u32 = 0,

    pub fn deinit(a: *Small) void {
        a.name.deinit(t.allocator);
        a.other.deinit(t.allocator);
    }
    pub fn view(a: *Small, f: *Frame) void {
        f.begin();
        defer f.end();
        if (f.list("place", &.{ .{ .words = "One" }, .{ .words = "Two", .head = "More" }, .{ .words = "Three", .under = "below" } }, a.at)) |i| a.at = i;
        f.barTitle("Title", "and more");
        if (f.barButton("ask", "Ask", null, true)) a.asks = true;
        if (f.barSign("more", .more, .right, true)) f.openMenu("menu", 300, 40);
        const did = f.fieldIn("name", &a.name, "Name", null, .{ .x = 300, .y = 100, .w = 200, .h = 30 }, "");
        if (did.enter) a.entered += 1;
        _ = f.fieldIn("other", &a.other, "Other", null, .{ .x = 300, .y = 140, .w = 200, .h = 30 }, "");
        if (f.buttonIn("plain", 0, "Press", null, .{ .x = 300, .y = 180, .w = 100, .h = 28 }, .{})) {
            a.pressed += 1;
            f.sayWith("Gone", "Undo");
        }
        if (f.undone()) a.undone = true;
        if (f.menu("menu", &.{ .{ .words = "First" }, .{}, .{ .words = "Off", .can = false }, .{ .words = "Last" } })) |i| a.picked = i;
        if (a.asks) {
            const q = f.question(.{ .title = "Sure?", .words = "It can’t be taken back.", .yes = "Yes" });
            if (q.said != .nothing) {
                a.answer = q.said == .yes;
                a.asks = false;
            }
        }
    }
};
const Play = frame.Play(Small);
const options: Play.Options = .{ .name = "Small", .rail = 180, .size = .{ 640, 420 } };

fn start(p: *Play) !void {
    const S = struct {
        var fonts: @import("zui").text.Fonts = undefined;
        var made = false;
    };
    if (!S.made) S.fonts = frame.look.fontsForTests();
    S.made = true;
    try p.init(t.allocator, &S.fonts, .{}, options, .{ .name = "" });
}

test "typing goes where the caret is, Tab goes on, Enter is told once" {
    const p = try t.allocator.create(Play);
    defer t.allocator.destroy(p);
    try start(p);
    defer p.deinit();
    try p.write("lost");
    try p.clickField("name");
    try p.write("Mia");
    try p.key(.enter, .{});
    try p.key(.tab, .{});
    try p.write("x");
    try t.expectEqualStrings("Mia", p.app.name.text());
    try t.expectEqualStrings("x", p.app.other.text());
    try t.expectEqual(1, p.app.entered);
    // Tab picks all of it, so what is typed takes its place.
    try p.key(.tab, .{ .shift = true });
    try p.write("Noah");
    try t.expectEqualStrings("Noah", p.app.name.text());
    try p.key(.a, .{ .ctrl = true });
    try p.key(.c, .{ .ctrl = true });
    try t.expectEqualStrings("Noah", p.f.window.copy.?);
}

test "a question holds everything else back, and Escape says no" {
    const p = try t.allocator.create(Play);
    defer t.allocator.destroy(p);
    try start(p);
    defer p.deinit();
    try p.click("ask", 0);
    try t.expect(p.app.asks);
    const at = (try p.place("place", 2)).center();
    p.h.press(at[0], at[1]);
    p.h.release(at[0], at[1]);
    try p.look_();
    try t.expectEqual(0, p.app.at);
    // That was beside it: no.
    try t.expectEqual(false, p.app.answer);
    try p.click("ask", 0);
    try p.key(.escape, .{});
    try t.expectEqual(false, p.app.answer);
    try p.click("ask", 0);
    p.app.answer = null;
    try p.key(.enter, .{});
    try t.expectEqual(true, p.app.answer);
    // Tab stays in it.
    try p.click("ask", 0);
    p.app.answer = null;
    for (0..3) |_| try p.key(.tab, .{});
    try p.key(.space, .{});
    try t.expect(p.app.answer != null);
}

test "a menu by mouse and by keys, lines that can't be chosen are passed over" {
    const p = try t.allocator.create(Play);
    defer t.allocator.destroy(p);
    try start(p);
    defer p.deinit();
    try p.click("more", 0);
    try p.click("menu line", 3);
    try t.expectEqual(3, p.app.picked);
    try p.click("more", 0);
    p.app.picked = null;
    try p.key(.down, .{});
    try p.key(.down, .{});
    try p.key(.enter, .{});
    try t.expectEqual(3, p.app.picked);
    try p.click("more", 0);
    p.app.picked = null;
    try p.key(.escape, .{});
    try t.expect(!p.f.menuIsOpen("menu") and p.app.picked == null);
}

test "words at the bottom go by themselves, and their button works until then" {
    const p = try t.allocator.create(Play);
    defer t.allocator.destroy(p);
    try start(p);
    defer p.deinit();
    try p.click("plain", 0);
    try p.click("note button", 0);
    try t.expect(p.app.undone);
    p.app.undone = false;
    try p.click("plain", 0);
    try p.rest();
    try t.expectEqual(0, p.f.said.len);
    try t.expect(!p.app.undone);
}

test "the list at the left by keys, and every button with Tab and Enter" {
    const p = try t.allocator.create(Play);
    defer t.allocator.destroy(p);
    try start(p);
    defer p.deinit();
    try p.key(.tab, .{});
    try p.key(.down, .{});
    try p.key(.down, .{});
    try p.key(.down, .{});
    try t.expectEqual(2, p.app.at);
    for (0..20) |_| {
        try p.key(.tab, .{});
        if (p.f.focus == Frame.idOf("plain", 0)) break;
    }
    try p.key(.enter, .{});
    try t.expectEqual(1, p.app.pressed);
}

test "in a narrow window only the signs are left of the list" {
    const p = try t.allocator.create(Play);
    defer t.allocator.destroy(p);
    try start(p);
    defer p.deinit();
    try p.h.resize(.{ 480, 360 });
    try p.look_();
    try t.expect(p.f.rail.w < 60);
    try p.click("place", 1);
    try t.expectEqual(1, p.app.at);
}
