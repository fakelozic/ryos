//! Disks with made-up ones: in tests, and as pictures (`zig build shots-disks -- FOLDER`). Nothing here can reach a real one.

const std = @import("std");
const frame = @import("frame");
const app_mod = @import("app.zig");
const disks = @import("disks.zig");
const watch_mod = @import("watch.zig");
const App = app_mod.App;
pub const Play = frame.Play(App);
const t = std.testing;
const GB = 1_000_000_000;

const samsung = [_]disks.Part{
    .{ .block = "/b/n1", .what = .start, .name = "Start-up", .size = 1 * GB, .format = "vfat", .path = "/boot", .used = 0.4 * GB, .room = 1 * GB },
    .{ .block = "/b/n2", .what = .system, .name = "RyOS and your files", .size = 799 * GB, .format = "btrfs", .path = "/", .used = 612 * GB, .room = 799 * GB },
    .{ .block = "/b/n3", .what = .files, .name = "Windows", .size = 200 * GB, .format = "ntfs", .path = "/run/media/me/Windows", .theirs = true, .used = 142 * GB, .room = 200 * GB },
};
const kioxia = [_]disks.Part{
    .{ .block = "/b/k1", .what = .files, .name = "Games", .size = 180 * GB, .format = "ext4" },
    .{ .what = .free, .name = "Not used", .size = 60 * GB },
};
const stick = [_]disks.Part{.{ .block = "/b/s1", .what = .files, .name = "HOLIDAY", .size = 32 * GB, .format = "exfat", .path = "/run/media/me/HOLIDAY", .theirs = true, .used = 13 * GB, .room = 32 * GB }};
const old = [_]disks.Part{
    .{ .block = "/b/o1", .what = .files, .name = "Photos", .size = 1200 * GB, .format = "ext4", .path = "/run/media/me/Photos", .theirs = true, .used = 1130 * GB, .room = 1180 * GB },
    .{ .block = "/b/o2", .what = .locked, .name = "Locked with a password", .size = 800 * GB, .format = "crypto_LUKS" },
};
pub const some = [_]disks.Disk{
    .{ .unit = "/d/samsung", .block = "/b/n", .device = "/dev/nvme0n1", .name = "Samsung 980", .kind = .ssd, .size = 1000 * GB, .leaves = false, .system = true, .read_only = false, .watch = .{}, .health = .{ .how = .good, .used_up = 6, .heat = 38, .written = 14_200 * GB, .seconds = 1 }, .parts = &samsung },
    .{ .unit = "/d/kioxia", .block = "/b/k", .device = "/dev/sda", .name = "Kioxia Exceria", .kind = .ssd, .size = 240 * GB, .leaves = false, .system = false, .read_only = false, .watch = .{}, .health = .{ .how = .good, .heat = 32, .seconds = 95_029_200 }, .parts = &kioxia },
    .{ .unit = "/d/stick", .block = "/b/s", .device = "/dev/sdb", .name = "SanDisk Ultra", .kind = .stick, .size = 32 * GB, .leaves = true, .system = false, .read_only = false, .watch = .{}, .health = .{}, .parts = &stick },
    .{ .unit = "/d/old", .block = "/b/o", .device = "/dev/sdc", .name = "WD Elements", .kind = .hard, .size = 2000 * GB, .leaves = true, .system = false, .read_only = false, .watch = .{}, .health = .{ .how = .bad, .heat = 44, .seconds = 200_000_000, .bad = 31 }, .parts = &old },
    .{ .unit = "/d/new", .block = "/b/e", .device = "/dev/sdd", .name = "Kingston DataTraveler", .kind = .stick, .size = 64 * GB, .leaves = true, .system = false, .read_only = false, .watch = .{}, .health = .{}, .parts = &.{} },
};
pub fn make(gpa: std.mem.Allocator) anyerror!App {
    var a: App = .init(gpa, .empty);
    a.started = true;
    a.book = .{ .arena = .init(gpa), .disks = &some, .able = .everything };
    return a;
}
pub const options: Play.Options = .{ .name = app_mod.name, .rail = app_mod.rail, .size = app_mod.size, .logo = @embedFile("logo") };
const scenes = [_]Play.Scene{
    .{ .name = "disks" },
    .{ .name = "disks-light", .dark = false },
    .{ .name = "disks-other", .run = on(1) },
    .{ .name = "disks-stick-light", .dark = false, .run = on(2) },
    .{ .name = "disks-failing", .run = on(3) },
    .{ .name = "disks-failing-light", .dark = false, .run = on(3) },
    .{ .name = "disks-empty", .run = on(4) },
    .{ .name = "disks-erase", .run = erase(2) },
    .{ .name = "disks-erase-light", .dark = false, .run = erase(2) },
    .{ .name = "disks-erase-inside-light", .dark = false, .run = erase(1) },
    .{ .name = "disks-write", .run = write },
    .{ .name = "disks-faults", .run = faults },
    .{ .name = "disks-faults-light", .dark = false, .run = faults },
    .{ .name = "disks-busy-light", .dark = false, .run = busy },
    .{ .name = "disks-none", .run = none },
    .{ .name = "disks-small", .size = .{ 480, 360 } },
    .{ .name = "disks-small-faults", .size = .{ 480, 360 }, .run = faults },
    .{ .name = "disks-2x", .scale = 240 },
};
fn on(comptime n: usize) *const fn (*Play) anyerror!void {
    return struct {
        fn run(x: *Play) !void {
            try x.click("disk", n);
        }
    }.run;
}
fn erase(comptime n: usize) *const fn (*Play) anyerror!void {
    return struct {
        fn run(x: *Play) !void {
            try x.click("disk", n);
            try x.click("erase", 0);
            try x.write("HOLIDAY");
        }
    }.run;
}
fn write(p: *Play) !void {
    try p.click("disk", 2);
    p.app.ask = .{ .write = .{ .path = "/home/me/Downloads/archlinux.iso", .bytes = 1.4 * GB, .starts = true } };
}
fn faults(p: *Play) !void {
    try p.click("disk", 2);
    p.app.ended = .{ .unit = "/d/stick", .what = .check, .end = .faults, .name = "HOLIDAY", .who = "", .part = "/b/s1" };
}
fn busy(p: *Play) !void {
    try p.click("disk", 2);
    p.app.ended = .{ .unit = "/d/stick", .what = .eject, .end = .busy, .name = "HOLIDAY", .who = "mpv and foot", .part = "" };
}
fn none(p: *Play) !void {
    p.app.hear(.{ .arena = .init(p.app.gpa) });
}

pub fn main(init: std.process.Init) !void {
    return frame.play.shots(App, init, make, options, &scenes);
}

test "every scene can be drawn, in pieces as whole" {
    try frame.play.all(App, make, options, &scenes);
}
pub fn play(fonts: anytype) !*Play {
    const p = try t.allocator.create(Play);
    errdefer t.allocator.destroy(p);
    try p.init(t.allocator, fonts, try make(t.allocator), options, .{ .name = "" });
    return p;
}
test "the disk the system runs from can't be erased or written on, and one inside only when its name was typed" {
    const fonts = frame.look.fontsForTests();
    const p = try play(&fonts);
    defer t.allocator.destroy(p);
    defer p.deinit();
    try t.expectError(error.NotFound, p.place("erase", 0));
    try t.expectError(error.NotFound, p.place("image", 0));
    try p.click("disk", 1);
    try t.expectError(error.NotFound, p.place("image", 0));
    try p.click("erase", 0);
    try t.expect(p.app.ask.? == .erase);
    try t.expectError(error.NotFound, p.place("yes", 0));
    try p.clickField("sure");
    try p.write("kioxia exceri");
    try t.expectError(error.NotFound, p.place("yes", 0));
    try p.write("a");
    _ = try p.place("yes", 0);
    // Enter doesn't erase.
    try p.key(.enter, .{});
    try t.expect(p.app.ask.? == .erase and p.app.doing == null);
    try p.key(.escape, .{});
    try t.expect(p.app.ask == null);
    try t.expectEqual(0, p.app.sure.text().len);
}
test "a name that is too long or has signs in it isn't taken for a stick for any computer" {
    const fonts = frame.look.fontsForTests();
    const p = try play(&fonts);
    defer t.allocator.destroy(p);
    defer p.deinit();
    try p.click("disk", 2);
    try p.click("erase", 0);
    _ = try p.place("yes", 0);
    try p.write("TWELVE SIGNS");
    try t.expectError(error.NotFound, p.place("yes", 0));
    try p.click("format", 1);
    _ = try p.place("yes", 0);
    p.app.label.set(t.allocator, "a/b", 3);
    try p.click("format", 0);
    try p.look_();
    try t.expectError(error.NotFound, p.place("yes", 0));
}
test "the question goes when its disk does" {
    const fonts = frame.look.fontsForTests();
    const p = try play(&fonts);
    defer t.allocator.destroy(p);
    defer p.deinit();
    try p.click("disk", 2);
    try p.click("erase", 0);
    p.app.hear(.{ .arena = .init(t.allocator), .disks = some[0..2], .able = .everything });
    try t.expect(p.app.ask == null);
    p.h.ui.invalidate();
    try p.look_();
    try t.expectEqualStrings("Samsung 980", p.app.now().?.name);
}
