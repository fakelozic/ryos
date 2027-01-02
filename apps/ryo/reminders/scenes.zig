//! Reminders with made-up ones: in tests, and as pictures (`zig build shots-reminders -- FOLDER`).

const std = @import("std");
const zui = @import("zui");
const frame = @import("frame");
const agenda = @import("agenda");
const app_mod = @import("app.zig");
const App = app_mod.App;
const Play = frame.Play(App);
const t = std.testing;
const sys = zui.os.sys;

/// Saturday, 2 January 2027, 15:10.
const now = 1798902600;
/// Each scene has its own folder for the lists. It goes with the next one.
var room: ?agenda.store.testing.Room = null;

fn todo(comptime uid: []const u8, comptime title: []const u8, comptime rest: []const u8) [2][]const u8 {
    return .{ uid ++ ".ics", "BEGIN:VCALENDAR\nVERSION:2.0\nBEGIN:VTODO\nUID:" ++ uid ++ "\nSUMMARY:" ++ title ++ "\n" ++ rest ++ "\nEND:VTODO\nEND:VCALENDAR\n" };
}
const mine = [_][2][]const u8{
    todo("milk", "Buy milk", "DUE:20270102T180000"),
    todo("plants", "Water the plants", "DUE:20270102T090000\nRRULE:FREQ=WEEKLY\nEND:VTODO\nBEGIN:VTODO\nUID:plants\nSUMMARY:Water the plants\nRECURRENCE-ID:20270102T090000\nDUE:20270102T090000\nSTATUS:COMPLETED\nCOMPLETED:20270102T091200Z"),
    todo("rent", "Pay the rent", "DUE;VALUE=DATE:20270104\nRRULE:FREQ=MONTHLY"),
    todo("grandma", "Call grandma", "DUE:20270103T170000"),
};
const home = [_][2][]const u8{
    todo("bins", "Take the bins out", "DUE:20270101T200000\nRRULE:FREQ=WEEKLY"),
    todo("lamp", "Mend the lamp in the hall", "DESCRIPTION:It needs a new switch."),
    todo("sweep", "Chimney sweep comes", "DUE:20270113T083000"),
};
const work = [_][2][]const u8{
    todo("offer", "Send the offer to Ana", "DUE;VALUE=DATE:20270102"),
    todo("plan", "Plans for spring\\, first draft", "DUE;VALUE=DATE:20270108"),
    todo("old", "Order paper", "DUE;VALUE=DATE:20261230\nSTATUS:COMPLETED\nCOMPLETED:20261230T120000Z"),
};
fn make(gpa: std.mem.Allocator) anyerror!App {
    return made(gpa, true);
}
fn made(gpa: std.mem.Allocator, full: bool) !App {
    if (room) |*r| r.deinit();
    room = undefined;
    const r = &room.?;
    try r.init();
    if (full) {
        inline for (.{ mine, home, work }, .{ "a-mine", "home", "work" }, .{ "Mine", "Home", "Work" }, .{ "#2a659b", "#a65a10", "#2f7a3c" }) |all, folder, name, colour| {
            try r.put(folder ++ "/displayname", name);
            try r.put(folder ++ "/color", colour);
            for (all) |x| {
                var b: [80]u8 = undefined;
                try r.put(try std.fmt.bufPrint(&b, folder ++ "/{s}", .{x[0]}), x[1]);
            }
        }
    }
    var a: App = try .init(gpa, r.env());
    a.desk.twelve = false;
    a.desk.store.here.zone.deinit(gpa);
    a.desk.store.here.zone = .utc;
    a.desk.store.here.places.name = "";
    return a;
}
const options: Play.Options = .{ .name = app_mod.name, .rail = app_mod.rail, .size = app_mod.size, .clock = now, .logo = @embedFile("logo") };
const scenes = [_]Play.Scene{
    .{ .name = "reminders" },
    .{ .name = "reminders-light", .dark = false, .run = typing },
    .{ .name = "reminders-2x", .scale = 240, .run = over },
    .{ .name = "reminders-coming", .run = coming },
    .{ .name = "reminders-done-light", .dark = false, .run = doneOnes },
    .{ .name = "reminders-list", .run = list },
    .{ .name = "reminders-empty-light", .dark = false, .run = empty },
    .{ .name = "reminders-sheet", .run = sheet },
    .{ .name = "reminders-sheet-day-light", .dark = false, .run = sheetDay },
    .{ .name = "reminders-which", .run = which },
    .{ .name = "reminders-new-list", .run = newList },
    .{ .name = "reminders-change-list-light", .dark = false, .run = changeList },
    .{ .name = "reminders-delete-list", .run = deleteList },
    .{ .name = "reminders-later", .run = later },
    .{ .name = "reminders-search", .run = search },
    .{ .name = "reminders-small", .size = .{ 480, 360 } },
};
fn typing(p: *Play) !void {
    try p.clickField("add");
    try p.write("call grandma tomorrow at 5");
}
fn over(p: *Play) !void {
    try p.over("entry", 3);
}
fn coming(p: *Play) !void {
    try p.click("place", 1);
}
fn doneOnes(p: *Play) !void {
    try p.click("place", 2);
}
fn list(p: *Play) !void {
    try p.click("place", 4);
}
fn empty(p: *Play) !void {
    for (p.app.desk.store.lists.items) |l| while (l.files.items.len > 0) try p.app.desk.store.remove(l.files.items[0]);
    p.h.ui.refresh();
}
fn sheet(p: *Play) !void {
    try p.click("entry", 3);
}
fn sheetDay(p: *Play) !void {
    try sheet(p);
    try p.click("day", 0);
}
fn which(p: *Play) !void {
    try p.click("entry", 1);
    try p.write(" and the paper");
    try p.key(.enter, .{});
}
fn newList(p: *Play) !void {
    try p.click("place", 6);
    try p.write("Garden");
}
fn changeList(p: *Play) !void {
    try p.click("place", 4);
    try p.click("edit list", 0);
}
fn deleteList(p: *Play) !void {
    try changeList(p);
    try p.click("remove list", 0);
}
fn later(p: *Play) !void {
    try p.over("entry", 3);
    try p.click("later", 3);
}
fn search(p: *Play) !void {
    try p.key(.f, .{ .ctrl = true });
    try p.write("the");
}

pub fn main(init: std.process.Init) !void {
    defer if (room) |*r| r.deinit();
    return frame.play.shots(App, init, make, options, &scenes);
}

fn start(p: *Play, fonts: *const zui.text.Fonts, full: bool) !void {
    try p.init(t.allocator, fonts, try made(t.allocator, full), options, .{ .name = "" });
}
fn stop(p: *Play) void {
    p.deinit();
    room.?.deinit();
    room = null;
}
fn expectLines(p: *Play, want: []const u8) !void {
    var b: [1000]u8 = undefined;
    var w: std.Io.Writer = .fixed(&b);
    for (p.app.lines.items, 0..) |*l, i| {
        if (i > 0) try w.writeAll(", ");
        switch (l.*) {
            .head => |x| try w.print("[{s}]", .{x}),
            .one => |*x| try w.writeAll(x.o.entry.title),
        }
    }
    try t.expectEqualStrings(want, w.buffered());
}

test "every scene can be drawn, in pieces as whole" {
    try frame.play.all(App, make, options, &scenes);
    room.?.deinit();
    room = null;
}

test "what is typed is understood, goes where it belongs, and can be ticked off and back" {
    const fonts = frame.look.fontsForTests();
    const p = try t.allocator.create(Play);
    defer t.allocator.destroy(p);
    try start(p, &fonts, false);
    defer stop(p);
    try expectLines(p, "");
    try p.key(.n, .{ .ctrl = true });
    try p.write("buy milk");
    try p.key(.enter, .{});
    try p.write("call Ana at 6 pm");
    try p.key(.enter, .{});
    try p.write("read tomorrow");
    try p.key(.enter, .{});
    try expectLines(p, "[Today], buy milk, call Ana");
    try t.expectEqualStrings("", p.app.add.text());
    try p.click("ring", 1);
    try expectLines(p, "[Today], call Ana, [Done], buy milk");
    try p.click("ring", 3);
    try expectLines(p, "[Today], buy milk, call Ana");
    try p.click("place", 1);
    try expectLines(p, "[Tomorrow], read");
    // With the keyboard: into the row, and Space.
    for (0..12) |_| {
        if (p.f.focus == frame.Frame.idOf("entry", 1)) break;
        try p.key(.tab, .{});
    }
    try p.key(.space, .{});
    try expectLines(p, "");
    try t.expect(p.app.desk.replan);
}

test "the sheet changes what was changed and nothing else, for one of a row or for all" {
    const fonts = frame.look.fontsForTests();
    const p = try t.allocator.create(Play);
    defer t.allocator.destroy(p);
    try start(p, &fonts, true);
    defer stop(p);
    const s = &p.app.desk.store;
    try expectLines(p, "[Missed], Take the bins out, [Today], Send the offer to Ana, Buy milk, [Done], Water the plants");
    // Nothing changed: nothing is asked.
    try p.click("entry", 1);
    try p.key(.enter, .{});
    try t.expect(!p.app.sheet.isOpen());
    try p.click("entry", 1);
    try p.write(" and the paper");
    try p.key(.enter, .{});
    try t.expectEqual(.which_change, p.app.sheet.state);
    try p.click("answer", 0);
    try t.expectEqualStrings("Take the bins out", s.find("bins").?.title);
    try t.expectEqualStrings("Take the bins out and the paper", s.find("bins").?.changed[0].title);
    try expectLines(p, "[Missed], Take the bins out and the paper, [Today], Send the offer to Ana, Buy milk, [Done], Water the plants");
    // Another hour, and then none.
    try p.click("entry", 4);
    try p.clickField("from");
    try p.key(.a, .{ .ctrl = true });
    try p.write("7:15 pm");
    try p.key(.enter, .{});
    const milk = s.find("milk").?;
    try t.expectEqual(19 * 3600 + 900, @mod(milk.at.?, 86400));
    try p.click("entry", 4);
    try p.clickField("from");
    try p.key(.a, .{ .ctrl = true });
    try p.key(.backspace, .{});
    try p.key(.enter, .{});
    try t.expect(s.find("milk").?.whole());
    // A day out of the small month, which the arrows reach too.
    try p.click("entry", 3);
    try p.click("day", 0);
    try p.key(.right, .{});
    try p.key(.enter, .{});
    try p.click("save", 0);
    try t.expectEqual(20821, @divFloor(s.find("milk").?.at.?, 86400));
    try p.click("note button", 0);
    try t.expectEqual(20820, @divFloor(s.find("milk").?.at.?, 86400));
    // No time at all can't be saved.
    try p.click("entry", 3);
    try p.clickField("from");
    try p.write("soon");
    try p.key(.enter, .{});
    try t.expect(p.app.sheet.isOpen());
    try p.key(.escape, .{});
    try t.expect(!p.app.sheet.isOpen());
}

test "a list is made, gets another name, and goes to the Trash with what is in it" {
    const fonts = frame.look.fontsForTests();
    const p = try t.allocator.create(Play);
    defer t.allocator.destroy(p);
    try start(p, &fonts, true);
    defer stop(p);
    const s = &p.app.desk.store;
    try newList(p);
    try p.key(.enter, .{});
    try t.expectEqualStrings("garden", p.app.at.list);
    try p.key(.n, .{ .ctrl = true });
    try p.write("rake the leaves");
    try p.key(.enter, .{});
    try expectLines(p, "[No day], rake the leaves");
    try p.click("edit list", 0);
    try p.write("The garden");
    try p.click("colour", 3);
    try p.key(.enter, .{});
    try t.expectEqualStrings("The garden", s.list("garden").?.name);
    try t.expectEqual(.pink, s.list("garden").?.look());
    try p.click("edit list", 0);
    try p.click("remove list", 0);
    // Enter isn't enough for that.
    try p.key(.enter, .{});
    try t.expect(s.list("garden") != null);
    try p.click("yes", 0);
    try t.expectEqual(null, s.list("garden"));
    try t.expect(p.app.at == .today);
}

test "later, another list, and what is searched for" {
    const fonts = frame.look.fontsForTests();
    const p = try t.allocator.create(Play);
    defer t.allocator.destroy(p);
    try start(p, &fonts, true);
    defer stop(p);
    try later(p);
    try p.click("menu line", 2);
    try expectLines(p, "[Missed], Take the bins out, [Today], Buy milk, [Done], Water the plants");
    try p.over("entry", 3);
    try p.click("to list", 3);
    try p.click("menu line", 1);
    try t.expectEqualStrings("home", p.app.desk.store.find("milk").?.file.?.list.id);
    try p.click("note button", 0);
    try t.expectEqualStrings("a-mine", p.app.desk.store.find("milk").?.file.?.list.id);
    try p.key(.f, .{ .ctrl = true });
    try p.write("paper");
    try expectLines(p, "[Done], Order paper");
    try p.key(.escape, .{});
    try expectLines(p, "[Missed], Take the bins out, [Today], Buy milk, [Done], Water the plants");
}
