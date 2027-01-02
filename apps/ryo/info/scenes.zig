//! System Information about a made-up computer: in tests, and as pictures (`zig build shots-info -- FOLDER`).

const std = @import("std");
const zui = @import("zui");
const frame = @import("frame");
const app_mod = @import("app.zig");
const book = @import("book.zig");
const pretend = @import("pretend.zig");
const things = @import("things.zig");
const App = app_mod.App;
const Play = frame.Play(App);
const t = std.testing;
const files = zui.os.private_file;

fn read(gpa: std.mem.Allocator) !book.Book {
    const dir = try files.testing_dir.make("ryo-info");
    defer files.testing_dir.removeTree(dir.slice()) catch {};
    try pretend.make(dir.slice(), gpa);
    var b: book.Book = .{ .gpa = gpa, .env = .empty, .root = dir.slice(), .able = &.{.{ .vendor = 0x10de, .device = 0x1f82, .name = "NVIDIA GeForce GTX 1650", .driver = "NVIDIA", .version = "595.45", .vulkan = "1.4", .memory = 4 << 30, .videos = "H.264,HEVC" }} };
    b.readAll();
    // The folder is gone, and so is its name.
    b.root = "";
    return b;
}
fn make(gpa: std.mem.Allocator) anyerror!App {
    var a: App = .init(gpa, .empty);
    a.started = true;
    a.book = try read(gpa);
    a.busy = .{ .busy = 4, .heat = 41 };
    a.amount = .{ .total = 16 << 30, .used = 5476 << 20 };
    return a;
}
const options: Play.Options = .{ .name = app_mod.name, .rail = app_mod.rail, .size = app_mod.size, .logo = @embedFile("logo") };
const scenes = [_]Play.Scene{
    .{ .name = "info" },
    .{ .name = "info-light", .dark = false },
    .{ .name = "info-usb", .run = on(.usb, 1) },
    .{ .name = "info-usb-light", .dark = false, .run = on(.usb, 7) },
    .{ .name = "info-memory", .run = on(.memory, null) },
    .{ .name = "info-drivers-light", .dark = false, .run = on(.drivers, 0) },
    .{ .name = "info-disks", .run = on(.disks, 1) },
    .{ .name = "info-power-light", .dark = false, .run = on(.power, null) },
    .{ .name = "info-network", .run = on(.network, 0) },
    .{ .name = "info-system-light", .dark = false, .run = on(.system, null) },
    .{ .name = "info-processor", .run = on(.processor, null) },
    .{ .name = "info-graphics-light", .dark = false, .run = on(.graphics, null) },
    .{ .name = "info-displays", .run = on(.displays, null) },
    .{ .name = "info-sound", .run = on(.sound, 0) },
    .{ .name = "info-bluetooth", .run = on(.bluetooth, 0) },
    .{ .name = "info-search-light", .dark = false, .run = find },
    .{ .name = "info-small", .size = .{ 480, 360 }, .run = on(.usb, 1) },
    .{ .name = "info-2x", .scale = 240 },
};
fn on(comptime p: things.Page, comptime n: ?usize) *const fn (*Play) anyerror!void {
    return struct {
        fn run(x: *Play) !void {
            try x.click("place", @backingInt(p));
            if (n) |i| try x.click("thing", i);
        }
    }.run;
}
fn find(p: *Play) !void {
    try p.key(.f, .{ .ctrl = true });
    try p.write("usb");
}

pub fn main(init: std.process.Init) !void {
    return frame.play.shots(App, init, make, options, &scenes);
}

test "every scene can be drawn, in pieces as whole" {
    try frame.play.all(App, make, options, &scenes);
}

fn has(b: *const book.Book, p: things.Page, n: usize, what: []const u8, is: []const u8) !void {
    for (b.of(p).?[n].facts) |f| if (std.mem.eql(u8, f.what, what)) return t.expectEqualStrings(is, f.is);
    std.debug.print("{t} {d} says nothing of {s}\n", .{ p, n, what });
    return error.Missing;
}
test "what each page finds in this computer" {
    var b = try read(t.allocator);
    defer b.deinit();
    try has(&b, .processor, 0, "Cores", "6, working on 12 things at once");
    try has(&b, .processor, 0, "Speed", "2.9 GHz, up to 4.3 GHz");
    try has(&b, .processor, 0, "Memory of its own", "12 MB (L3 cache)");
    try has(&b, .processor, 0, "Known weaknesses", "2, all closed by Linux");
    try t.expectEqualStrings("Intel Core i5-10400F", b.of(.processor).?[0].name);
    try t.expectEqualStrings("16 GB of memory", b.of(.memory).?[0].name);
    try has(&b, .memory, 0, "Modules", "2 of 8 GB, DDR4 at 2666 MT/s");
    try has(&b, .memory, 0, "Free places", "2, up to 128 GB");
    try t.expectEqualStrings("NVIDIA GeForce GTX 1650", b.of(.graphics).?[0].name);
    try has(&b, .graphics, 0, "Driver", "nvidia 595.45");
    try has(&b, .graphics, 0, "Vulkan", "1.4, video decoding for H.264 and HEVC");
    try t.expectEqual(1, b.of(.displays).?.len);
    try has(&b, .displays, 0, "Picture", "2560 × 1440, 8 bit, no HDR");
    const disks = b.of(.disks).?;
    try t.expectEqual(5, disks.len);
    try t.expectEqualStrings("System and files", disks[2].name);
    try t.expectEqualStrings("SanDisk Ultra USB 3.0", disks[3].name);
    try has(&b, .disks, 4, "Open at", "/run/media/me/My stick");
    const usb = b.of(.usb).?;
    try t.expectEqual(8, usb.len);
    try t.expectEqual(2, usb[3].depth);
    try t.expectEqualStrings("Logitech G305", usb[3].name);
    // Nobody knows what it is, and nobody drives it.
    try t.expect(usb[5].bad);
    try has(&b, .usb, 7, "Runs at", "5 Gbit/s");
    const net = b.of(.network).?;
    try t.expectEqual(3, net.len);
    try t.expectEqualStrings("Made by programs", net[2].head);
    try t.expectEqualStrings("2.5 Gbit/s", net[0].right);
    try has(&b, .power, 1, "Health", "It holds 92 % of what it did when new");
    try t.expectEqualStrings("Logitech G305", b.of(.power).?[2].name);
    const drivers = b.of(.drivers).?;
    try t.expectEqualStrings("Without a driver", drivers[0].head);
    try t.expectEqualStrings("Intel Wi-Fi 6E AX210", drivers[0].name);
    try t.expectEqualStrings("Working", drivers[1].head);
    try t.expectEqualStrings("On the mainboard", drivers[6].head);
    try has(&b, .system, 0, "Installed", "27 December 2026");
    try has(&b, .system, 2, "Secure Boot", "Off");
    try t.expectEqualStrings("B560 Example", b.of(.system).?[1].name);
    try t.expectEqualStrings("Realtek ALC897", b.of(.sound).?[0].name);
}
test "a computer that says nothing has pages all the same" {
    var b: book.Book = .{ .gpa = t.allocator, .env = .empty, .root = "/none" };
    defer b.deinit();
    b.readAll();
    for (std.enums.values(things.Page)) |p| for (b.of(p).?) |x| try t.expect(x.name.len > 0);
}
test "nothing private is in the report, nor is it found" {
    const fonts = frame.look.fontsForTests();
    const p = try t.allocator.create(Play);
    defer t.allocator.destroy(p);
    try p.init(t.allocator, &fonts, try make(t.allocator), options, .{ .name = "" });
    defer p.deinit();
    try p.click("copy", 0);
    const said = p.f.window.copy.?;
    for ([_][]const u8{ "MADEUP", "02:00:00" }) |x| try t.expect(std.mem.find(u8, said, x) == null);
    for ([_][]const u8{ "RyOS 0.1.5", "GTX 1650", "Scarlett Solo", "0781:5581" }) |x| try t.expect(std.mem.find(u8, said, x) != null);
    try p.key(.f, .{ .ctrl = true });
    try p.write("MADEUP");
    try t.expectError(error.NotFound, p.place("found", 0));
}
test "what was found leads to its page, back and forward lead on, and a serial number comes when asked for" {
    const fonts = frame.look.fontsForTests();
    const p = try t.allocator.create(Play);
    defer t.allocator.destroy(p);
    try p.init(t.allocator, &fonts, try make(t.allocator), options, .{ .name = "" });
    defer p.deinit();
    try p.key(.f, .{ .ctrl = true });
    try p.write("usb-storage");
    try p.click("found", 0);
    try t.expectEqual(.usb, p.app.page);
    try t.expectEqual(7, p.app.at.get(.usb));
    try t.expectEqual(0, p.app.search.text().len);
    try t.expectEqual(0, p.app.shown);
    // Its serial number is the last but one of its facts.
    for (p.app.book.of(.usb).?[7].facts, 0..) |f, i| if (f.private) try p.click("show", 7 << 8 | i);
    try t.expect(p.app.shown != 0);
    try p.key(.up, .{});
    try t.expectEqual(6, p.app.at.get(.usb));
    try t.expectEqual(0, p.app.shown);
    try p.key(.left, .{ .alt = true });
    try t.expectEqual(.overview, p.app.page);
    try p.click("forward", 0);
    try t.expectEqual(.usb, p.app.page);
}
test "its second thread reads all of this computer and ends when told" {
    var b: book.Book = .{ .gpa = t.allocator, .env = .empty };
    defer b.deinit();
    // The graphics cards are asked by a program of its own, and that isn't this test.
    try b.start();
    b.want(&.{ .processor, .memory, .usb, .drivers, .disks });
    for (0..500) |_| {
        _ = b.take();
        if (b.of(.drivers) != null) break;
        zui.os.sys.sleepNs(10 * std.time.ns_per_ms);
    }
    try t.expect(b.of(.processor).?.len == 1);
}
