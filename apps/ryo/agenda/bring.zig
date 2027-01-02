//! A calendar file somebody was sent: an invitation, a ticket, or a whole calendar out of another program.

const std = @import("std");
const zui = @import("zui");
const ics = @import("ics.zig");
const entry = @import("entry.zig");
const store_mod = @import("store.zig");
const Allocator = std.mem.Allocator;
const Store = store_mod.Store;

/// More than years of a full calendar.
const most = 32 << 20;

pub const Brought = struct {
    arena: std.heap.ArenaAllocator,
    entries: []*entry.Entry = &.{},

    pub fn deinit(b: *Brought) void {
        b.arena.deinit();
    }
};

/// Reads the file at `path`. Its entries point into what is given back.
pub fn read(gpa: Allocator, s: *Store, path: [*:0]const u8) !Brought {
    var b: Brought = .{ .arena = .init(gpa) };
    errdefer b.arena.deinit();
    const bytes = try zui.os.private_file.readAlloc(gpa, path, most, null);
    defer gpa.free(bytes);
    const a = b.arena.allocator();
    b.entries = try entry.read(a, &s.here.places, try ics.parse(a, bytes));
    return b;
}
/// All of it into `l`, each entry with a file of its own. One without a name gets one.
pub fn take(s: *Store, l: *store_mod.List, b: *Brought) store_mod.Error!void {
    const a = b.arena.allocator();
    for (b.entries, 0..) |e, i| {
        if (e.uid.len == 0) try e.part.set(a, "UID", "", try a.print("{x}-{d}", .{ std.hash.Wyhash.hash(0, e.title), i }));
        const uid = e.part.value("UID").?;
        const cal = try a.create(ics.Part);
        cal.* = .{ .name = "VCALENDAR" };
        try cal.set(a, "VERSION", "", "2.0");
        try cal.set(a, "PRODID", "", "-//RyOS//Calendar//EN");
        // The places its times speak of.
        for (e.calendar.parts.items) |x| if (x.is("VTIMEZONE")) if (speaksOf(e, x.value("TZID") orelse "")) try cal.parts.append(a, x);
        try cal.parts.append(a, e.part);
        for (e.changed) |*c| try cal.parts.append(a, c.part);
        try s.bring(l, uid, cal);
    }
}
fn speaksOf(e: *const entry.Entry, zone: []const u8) bool {
    if (zone.len == 0) return false;
    for (e.part.lines.items) |*l| if (l.param("TZID")) |z| if (std.mem.eql(u8, z, zone)) return true;
    for (e.changed) |*c| for (c.part.lines.items) |*l| if (l.param("TZID")) |z| if (std.mem.eql(u8, z, zone)) return true;
    return false;
}

const t = std.testing;

test "a file with several is taken apart, and once more it replaces what is there" {
    var room: store_mod.testing.Room = undefined;
    try room.init();
    defer room.deinit();
    var s: Store = try .open(t.allocator, room.env());
    defer s.deinit();
    const text = "BEGIN:VCALENDAR\nMETHOD:REQUEST\nBEGIN:VTIMEZONE\nTZID:Far\nBEGIN:STANDARD\nDTSTART:19700101T000000\nTZOFFSETFROM:+0300\nTZOFFSETTO:+0300\nEND:STANDARD\nEND:VTIMEZONE\nBEGIN:VEVENT\nUID:1\nSUMMARY:One\nDTSTART;TZID=Far:20270102T100000\nRRULE:FREQ=DAILY;COUNT=3\nEND:VEVENT\nBEGIN:VEVENT\nUID:1\nSUMMARY:One, later\nRECURRENCE-ID;TZID=Far:20270103T100000\nDTSTART;TZID=Far:20270103T120000\nEND:VEVENT\nBEGIN:VEVENT\nSUMMARY:Two\nDTSTART;VALUE=DATE:20270102\nEND:VEVENT\nEND:VCALENDAR\n";
    var path = try zui.os.sys.Path.join(&.{ room.dir.slice(), "sent.ics" });
    try zui.os.private_file.replaceQuick(path.slice(), text);
    for (0..2) |_| {
        var b = try read(t.allocator, &s, path.z());
        defer b.deinit();
        try t.expectEqual(2, b.entries.len);
        try take(&s, s.lists.items[0], &b);
        try t.expectEqual(2, s.lists.items[0].files.items.len);
        const one = s.find("1").?;
        try t.expectEqual(1, one.changed.len);
        try t.expect(one.where == .told);
        try t.expectEqual(2, one.calendar.parts.items.len - 1);
    }
    try zui.os.private_file.replaceQuick(path.slice(), "Dear friend");
    try t.expectError(error.NotACalendar, read(t.allocator, &s, path.z()));
}
