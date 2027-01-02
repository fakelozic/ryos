//! The calendar with made-up entries: in tests, and as pictures (`zig build shots-calendar -- FOLDER`).

const std = @import("std");
const zui = @import("zui");
const frame = @import("frame");
const agenda = @import("agenda");
const app_mod = @import("app.zig");
const week = @import("week.zig");
const App = app_mod.App;
const Play = frame.Play(App);
const civil = frame.shared.civil;
const t = std.testing;
const sys = zui.os.sys;

/// Saturday, 2 January 2027, 15:10.
const now = 1798902600;
const today = civil.dayOf(now);
/// Each scene has its own folder for the calendars. It goes with the next one.
var room: ?agenda.store.testing.Room = null;

fn one(comptime kind: []const u8, comptime uid: []const u8, comptime title: []const u8, comptime rest: []const u8) [2][]const u8 {
    return .{ uid ++ ".ics", "BEGIN:VCALENDAR\nVERSION:2.0\nBEGIN:" ++ kind ++ "\nUID:" ++ uid ++ "\nSUMMARY:" ++ title ++ "\n" ++ rest ++ "\nEND:" ++ kind ++ "\nEND:VCALENDAR\n" };
}
const mine = [_][2][]const u8{
    one("VEVENT", "lunch", "Lunch with Mia", "DTSTART:20270102T123000\nDTEND:20270102T133000\nLOCATION:Corner café"),
    one("VEVENT", "cinema", "Cinema", "DTSTART:20270102T201500\nDTEND:20270102T223000"),
    one("VEVENT", "swim", "Swimming", "DTSTART:20270105T180000\nDTEND:20270105T190000\nRRULE:FREQ=WEEKLY"),
    one("VEVENT", "dentist", "Dentist", "DTSTART:20270106T093000\nDTEND:20270106T100000\nLOCATION:Long Street 4"),
    one("VEVENT", "ski", "Skiing", "DTSTART;VALUE=DATE:20270115\nDTEND;VALUE=DATE:20270119"),
    one("VTODO", "milk", "Buy milk", "DUE:20270102T180000"),
};
const home = [_][2][]const u8{
    one("VEVENT", "birthday", "Grandma’s birthday", "DTSTART;VALUE=DATE:20270107\nDTEND;VALUE=DATE:20270108\nRRULE:FREQ=YEARLY"),
    one("VEVENT", "party", "New Year’s party", "DTSTART:20261231T210000\nDTEND:20270101T030000"),
    one("VEVENT", "school", "Winter holidays", "DTSTART;VALUE=DATE:20261224\nDTEND;VALUE=DATE:20270104"),
    one("VTODO", "bins", "Take the bins out", "DUE:20270108T200000\nRRULE:FREQ=WEEKLY"),
};
const work = [_][2][]const u8{
    one("VEVENT", "standup", "Stand-up", "DTSTART:20270104T093000\nDTEND:20270104T094500\nRRULE:FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR"),
    one("VEVENT", "review", "Review of the plans for spring", "DTSTART:20270106T093000\nDTEND:20270106T113000\nLOCATION:Room 3"),
    one("VEVENT", "call", "Call with Ana", "DTSTART:20270106T103000\nDTEND:20270106T110000"),
    one("VEVENT", "workshop", "Workshop", "DTSTART:20270107T130000\nDTEND:20270107T170000\nLOCATION:Town hall"),
    one("VTODO", "offer", "Send the offer", "DUE:20270105T140000"),
};
fn make(gpa: std.mem.Allocator) anyerror!App {
    if (room) |*r| r.deinit();
    room = undefined;
    const r = &room.?;
    try r.init();
    inline for (.{ mine, home, work }, .{ "a-mine", "home", "work" }, .{ "Mine", "Home", "Work" }, .{ "#2a659b", "#a65a10", "#2f7a3c" }) |all, folder, name, colour| {
        try r.put(folder ++ "/displayname", name);
        try r.put(folder ++ "/color", colour);
        for (all) |x| {
            var b: [80]u8 = undefined;
            try r.put(try std.fmt.bufPrint(&b, folder ++ "/{s}", .{x[0]}), x[1]);
        }
    }
    var a: App = try .init(gpa, r.env(), now);
    a.desk.twelve = false;
    a.desk.store.here.zone.deinit(gpa);
    a.desk.store.here.zone = .utc;
    a.desk.store.here.places.name = "";
    return a;
}
const options: Play.Options = .{ .name = app_mod.name, .rail = app_mod.rail, .size = app_mod.size, .clock = now, .logo = @embedFile("logo") };
const scenes = [_]Play.Scene{
    .{ .name = "calendar" },
    .{ .name = "calendar-light", .dark = false },
    .{ .name = "calendar-2x", .scale = 240, .run = over },
    .{ .name = "calendar-week", .run = nextWeek },
    .{ .name = "calendar-week-light", .dark = false, .run = nextWeek },
    .{ .name = "calendar-week-drag", .run = drag },
    .{ .name = "calendar-year", .run = year },
    .{ .name = "calendar-year-light", .dark = false, .run = year },
    .{ .name = "calendar-add", .run = typing },
    .{ .name = "calendar-sheet", .run = sheet },
    .{ .name = "calendar-search-light", .dark = false, .run = search },
    .{ .name = "calendar-hidden", .run = hidden },
    .{ .name = "calendar-file", .run = file },
    .{ .name = "calendar-small", .size = .{ 560, 480 } },
    .{ .name = "calendar-week-small-light", .dark = false, .size = .{ 560, 480 }, .run = nextWeek },
    .{ .name = "calendar-full", .size = .{ 900, 520 }, .run = full },
};
fn over(p: *Play) !void {
    try p.over("calendar", 1);
}
fn nextWeek(p: *Play) !void {
    try p.key(.digit_1, .{ .ctrl = true });
    try p.click("forward", 0);
}
fn year(p: *Play) !void {
    try p.key(.digit_3, .{ .ctrl = true });
}
fn typing(p: *Play) !void {
    try p.click("add something", 0);
    try p.write("Dinner with Ben from 7 pm to 9 pm");
}
fn sheet(p: *Play) !void {
    try p.click("entry", 1);
}
fn search(p: *Play) !void {
    try p.click("search", 0);
    try p.write("with");
}
fn hidden(p: *Play) !void {
    try p.click("calendar", 1);
    try p.click("reminders", 0);
}
const invitation = "BEGIN:VCALENDAR\nVERSION:2.0\nBEGIN:VEVENT\nUID:concert\nSUMMARY:Concert\nDTSTART:20270109T193000\nDTEND:20270109T220000\nLOCATION:Town hall\nEND:VEVENT\nEND:VCALENDAR\n";
fn file(p: *Play) !void {
    try room.?.put("invitation", invitation);
    const l = p.app.desk.store.lists.items[0];
    p.app.bring(p.app.desk.store.pathOf(l, "../invitation").?.slice());
    p.h.ui.refresh();
    try p.rest();
}
fn full(p: *Play) !void {
    const s = &p.app.desk.store;
    for (0..9) |i| {
        var b: [40]u8 = undefined;
        const from = now - now % 3600 + @as(i64, @intCast(i)) * 1200;
        _ = try agenda.edit.make(s, s.lists.items[i % 3], &.{ .kind = .event, .title = try std.fmt.bufPrint(&b, "Number {d} of many", .{i + 1}), .when = .{ .at = .{ .start = from, .end = from + 3600, .whole = false } } }, now);
    }
    p.h.ui.refresh();
    try p.rest();
}
/// From one place in the page to another, with the button held.
fn pull(p: *Play, a: [2]f32, b: [2]f32) !void {
    p.h.move(a[0], a[1]);
    try p.look_();
    p.h.press(a[0], a[1]);
    try p.look_();
    p.h.move(a[0], a[1] + 12);
    try p.look_();
    p.h.move(b[0], b[1]);
    try p.look_();
}
/// The middle of a day in the week, and how high `hour` stands.
fn at(p: *Play, day: f32, hour: f32) [2]f32 {
    const r = p.f.page;
    return .{ r.x + 48 + (r.w - 48) / 7 * (day + 0.5), p.app.week.hours_at + hour * week.hour_high };
}
fn drag(p: *Play) !void {
    try nextWeek(p);
    try pull(p, at(p, 4, 11), at(p, 4, 13.2));
}

pub fn main(init: std.process.Init) !void {
    defer if (room) |*r| r.deinit();
    return frame.play.shots(App, init, make, options, &scenes);
}
fn start(p: *Play, fonts: *const zui.text.Fonts) !void {
    try p.init(t.allocator, fonts, try make(t.allocator), options, .{ .name = "" });
}
fn stop(p: *Play) void {
    p.deinit();
    room.?.deinit();
    room = null;
}

test "each page is drawn, and stays as it is when nothing happens" {
    try frame.play.all(App, make, options, &scenes);
    room.?.deinit();
    room = null;
}
test "what is typed on a day lands on that day, and a day that is said wins" {
    const fonts = frame.look.fontsForTests();
    const p = try t.allocator.create(Play);
    defer t.allocator.destroy(p);
    try start(p, &fonts);
    defer stop(p);
    const a = &p.app;
    try p.click("small day", today + 3);
    try t.expectEqual(today + 3, a.day);
    try p.click("add something", 0);
    try p.write("Haircut at 4 pm");
    try p.key(.enter, .{});
    try t.expectEqual(today + 3, a.day);
    try t.expect(has(a, today + 3, "Haircut", 16 * 3600));
    try p.click("add something", 0);
    try p.write("Dinner tomorrow at 19:00");
    try p.key(.enter, .{});
    // Tomorrow is the day after today, whichever is looked at.
    try t.expectEqual(today + 1, a.day);
    try t.expect(has(a, today + 1, "Dinner", 19 * 3600));
}
fn has(a: *App, day: i32, title: []const u8, second: u32) bool {
    for (a.days.all) |*o| if (std.mem.eql(u8, o.entry.title, title) and civil.dayOf(o.start) == day and civil.secondOf(o.start) == second) return true;
    return false;
}
test "the arrows go from day to day, and the month goes with them" {
    const fonts = frame.look.fontsForTests();
    const p = try t.allocator.create(Play);
    defer t.allocator.destroy(p);
    try start(p, &fonts);
    defer stop(p);
    const a = &p.app;
    for (0..2) |_| try p.key(.left, .{});
    try t.expectEqual(today - 2, a.day);
    try t.expectEqual(12, a.month.month);
    try p.key(.page_down, .{});
    try t.expectEqual(today, a.day);
    try p.key(.page_down, .{});
    try t.expectEqual(2, a.month.month);
    try p.key(.t, .{});
    try t.expectEqual(today, a.day);
}
test "pulling over the hours makes one as long as that" {
    const fonts = frame.look.fontsForTests();
    const p = try t.allocator.create(Play);
    defer t.allocator.destroy(p);
    try start(p, &fonts);
    defer stop(p);
    const a = &p.app;
    try drag(p);
    const end = at(p, 4, 13.2);
    p.h.release(end[0], end[1]);
    try p.rest();
    try t.expect(a.sheet.isOpen());
    try p.write("Walk");
    try p.key(.enter, .{});
    try t.expect(!a.sheet.isOpen());
    // Friday of the next week, 11:00 to 13:15.
    try t.expect(has(a, today + 6, "Walk", 11 * 3600));
    for (a.days.all) |*o| if (std.mem.eql(u8, o.entry.title, "Walk")) try t.expectEqual(9 * 900, o.end - o.start);
    // A press alone is for an hour.
    const to = at(p, 5, 9.6);
    p.h.press(to[0], to[1]);
    p.h.release(to[0], to[1]);
    try p.rest();
    try t.expect(a.sheet.isOpen());
    try p.write("Breakfast");
    try p.key(.enter, .{});
    try t.expect(has(a, today + 7, "Breakfast", 9 * 3600 + 1800));
}
test "what is hidden is gone from the page, and still hidden the next time" {
    const fonts = frame.look.fontsForTests();
    const p = try t.allocator.create(Play);
    defer t.allocator.destroy(p);
    try start(p, &fonts);
    defer stop(p);
    const a = &p.app;
    const before = a.days.all.len;
    try hidden(p);
    try t.expect(a.days.all.len < before);
    for (a.days.all) |*o| try t.expect(o.entry.kind == .event and !std.mem.eql(u8, o.row.file.?.list.name, "Home"));
    var again: @TypeOf(a.kept) = .open(t.allocator, room.?.env());
    defer again.deinit();
    try t.expect(!again.reminders and !again.shows("home") and again.shows("work"));
}
test "a file is added once it was asked for, and can be taken back" {
    const fonts = frame.look.fontsForTests();
    const p = try t.allocator.create(Play);
    defer t.allocator.destroy(p);
    try start(p, &fonts);
    defer stop(p);
    const a = &p.app;
    try file(p);
    try t.expect(a.brought != null and a.desk.store.find("concert") == null);
    try p.key(.enter, .{});
    try t.expect(a.brought == null and a.desk.store.find("concert") != null);
    try t.expectEqual(today + 7, a.day);
    a.desk.undo(&p.f);
    try p.rest();
    try t.expect(a.desk.store.find("concert") == null);
    // What is no calendar says so, and adds nothing.
    try room.?.put("invitation", "Dear all,\nsee you there.\n");
    a.bring(a.desk.store.pathOf(a.desk.store.lists.items[0], "../invitation").?.slice());
    p.h.ui.refresh();
    try p.rest();
    try t.expect(a.brought == null);
}
