//! What Disks makes of the system's disk service, and what it tells it to do: with a made-up one on a bus of its own. No
//! test ever talks to the real one, and no real disk is ever opened.

const std = @import("std");
const zui = @import("zui");
const frame = @import("frame");
const disks = @import("disks.zig");
const work_mod = @import("work.zig");
const watch_mod = @import("watch.zig");
const main = @import("main.zig");
const scenes = @import("scenes.zig");
const shared = frame.shared;
const Fake = shared.udisks.testing.Disks;
const Work = work_mod.Work;
const sys = zui.os.sys;
const linux = std.os.linux;
const t = std.testing;
const MB = 1 << 20;
const GB = 1_000_000_000;

fn units() [5]Fake.Unit {
    return .{
        .{ .name = "nvme", .bus = "", .removable = false, .powers_off = false, .model = "Samsung SSD 980 1TB", .turns = 0, .watch = .nvme, .heat = 311 },
        .{ .name = "sata", .bus = "", .removable = false, .powers_off = false, .vendor = "KIOXIA", .model = "KIOXIA-EXCERIA SATA SSD", .turns = 0, .watch = .ata, .heat = 305 },
        .{ .name = "stick", .vendor = "SanDisk", .model = "Ultra" },
        .{ .name = "reader", .bus = "sdio" },
        .{ .name = "plates", .vendor = "WD", .model = "Elements 2TB X1", .turns = 5400 },
    };
}
fn blocks() [15]Fake.Block {
    return .{
        .{ .name = "nvme0n1", .drive = "nvme", .device = "/dev/nvme0n1", .size = 1000 * GB, .parts = true, .files = false, .usage = "" },
        .{ .name = "nvme0n1p1", .drive = "nvme", .part_of = "nvme0n1", .offset = MB, .size = GB, .kind = "vfat", .purpose = "c12a7328-f81f-11d2-ba4b-00a0c93ec93b", .part_name = "EFI System Partition", .mount = "/boot" },
        .{ .name = "nvme0n1p2", .drive = "nvme", .part_of = "nvme0n1", .offset = MB + GB, .size = 998 * GB, .kind = "btrfs", .label = "ryos", .mount = "/" },
        .{ .name = "sda", .drive = "sata", .device = "/dev/sda", .size = 240 * GB, .parts = true, .files = false, .usage = "" },
        .{ .name = "sda1", .drive = "sata", .part_of = "sda", .offset = MB, .size = 16 * MB, .purpose = "e3c9e316-0b5c-4db8-817d-f92df00215ae", .files = false, .usage = "", .part_name = "Microsoft reserved partition" },
        // Out of order, as the service tells them.
        .{ .name = "sda3", .drive = "sata", .part_of = "sda", .offset = 150 * GB, .size = 50 * GB, .usage = "crypto", .kind = "crypto_LUKS", .files = false, .crypt = true, .purpose = "0fc63daf-8483-4772-8e79-3d69d8477de4" },
        .{ .name = "sda2", .drive = "sata", .part_of = "sda", .offset = 17 * MB, .size = 150 * GB - 17 * MB, .kind = "ntfs", .part_name = "Basic data partition" },
        .{ .name = "sdb", .drive = "stick", .device = "/dev/sdb", .size = 32 * GB, .parts = true, .files = false, .usage = "" },
        .{ .name = "sdb1", .drive = "stick", .part_of = "sdb", .offset = MB, .size = 32 * GB - MB, .kind = "exfat", .label = "HOLIDAY", .mount = "/run/media/anna/HOLIDAY" },
        .{ .name = "mmcblk0", .drive = "reader", .device = "/dev/mmcblk0", .size = 0, .files = false, .usage = "" },
        .{ .name = "sdc", .drive = "plates", .device = "/dev/sdc", .size = 2000 * GB, .kind = "ext4", .label = "Photos" },
        .{ .name = "zram0", .device = "/dev/zram0", .usage = "other", .kind = "swap", .files = false, .swap = true },
        .{ .name = "loop0", .device = "/dev/loop0", .label = "Image" },
        .{ .name = "made", .to = "/run/media/anna/NEW", .size = 0 },
        .{ .name = "dm0", .size = 0, .files = false },
    };
}
fn fakeRoom(at: []const u8) ?disks.Room {
    if (std.mem.eql(u8, at, "/")) return .{ .used = 612 * GB, .room = 998 * GB };
    if (std.mem.eql(u8, at, "/run/media/anna/HOLIDAY")) return .{ .used = 13 * GB, .room = 32 * GB };
    return null;
}
fn said(a: std.mem.Allocator, d: *Fake) ![]const u8 {
    var bus: shared.bus.Bus = .{ .gpa = t.allocator, .env = d.env(), .which = .system };
    defer bus.close();
    const there = try shared.udisks.system(a, &bus);
    const all = try disks.of(a, &there, .{ .full = fakeRoom, .lives = try watch_mod.Watch.lives(a, &bus, &there) });
    var out: std.Io.Writer.Allocating = .init(a);
    try main.write(&out.writer, all);
    return out.written();
}

test "what a person is told of the disks: names, parts in order, what is free, and how each is doing" {
    var b = blocks();
    var u = units();
    const d: *Fake = try .start(&b, &u);
    defer d.deinit();
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    try t.expectEqualStrings(
        \\/dev/nvme0n1 Samsung SSD 980, SSD, 1 TB, the system runs from it, good, 6 % used up, 38 °C, 14 TB written
        \\  Start-up, start, 1 GB, vfat, at /boot
        \\  RyOS and your files, system, 998 GB, btrfs, 612 GB of 998 GB used, at /
        \\/dev/sda KIOXIA-EXCERIA, SSD, 240 GB, good, 6 % used up, 32 °C, 14 TB written
        \\  Kept free by Windows, windows, 17 MB
        \\  Windows, files, 150 GB, ntfs
        \\  Locked with a password, locked, 50 GB, crypto_LUKS
        \\  Not used, free, 40 GB
        \\/dev/sdb SanDisk Ultra, USB drive, 32 GB, plugged in
        \\  HOLIDAY, files, 32 GB, exfat, 13 GB of 32 GB used, at /run/media/anna/HOLIDAY
        \\/dev/sdc WD Elements, hard disk, 2 TB, plugged in
        \\  Photos, files, 2 TB, ext4
        \\
    , try said(arena.allocator(), d));
}
test "a disk that fails says so, and one the system keeps memory on or has other files open from can't be erased" {
    var b = blocks();
    var u = units();
    u[1].failing = true;
    b[6].mount = "/var/lib/games";
    const d: *Fake = try .start(&b, &u);
    defer d.deinit();
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const text = try said(arena.allocator(), d);
    try t.expect(std.mem.find(u8, text, "KIOXIA-EXCERIA, SSD, 240 GB, the system runs from it, bad") != null);
    try t.expect(std.mem.find(u8, text, "Open at /var/lib/games") != null);
}

// ── orders ───────────────────────────────────────────────────────────────────────────────────

const path = "/org/freedesktop/UDisks2/";
const stick: work_mod.Target = .{ .unit = path ++ "drives/stick", .block = path ++ "block_devices/sdb", .device = "/dev/sdb", .size = 32 * GB };

/// Waits for it. What the service was told beside questions stands in `d.told`.
fn finish(w: *Work) !void {
    for (0..3000) |_| {
        if (w.done.load(.acquire)) return;
        sys.sleepNs(5 * std.time.ns_per_ms);
    }
    return error.NeverEnds;
}
fn order(d: *Fake, o: work_mod.Order) !*Work {
    const w: *Work = try .begin(t.allocator, d.env(), o, "a name", "a unit");
    errdefer w.deinit();
    try finish(w);
    return w;
}

test "erasing closes the files first, divides the disk anew and opens what was made" {
    var b = blocks();
    var u = units();
    const d: *Fake = try .start(&b, &u);
    defer d.deinit();
    var w = try order(d, .{ .erase = .{ .disk = stick, .name = "HOLIDAY", .format = .any } });
    try t.expectEqual(.good, w.end);
    try t.expectEqualStrings("/run/media/anna/NEW", w.path);
    w.deinit();
    try t.expectEqualStrings("Unmount sdb1, Format sdb, (dos) CreatePartitionAndFormat sdb, (0x07 exfat label=HOLIDAY) Mount made, ", d.told.items);
    d.told.clearRetainingCapacity();
    w = try order(d, .{ .erase = .{ .disk = stick, .name = "", .format = .linux } });
    defer w.deinit();
    try t.expectEqual(.good, w.end);
    try t.expectEqualStrings("Format sdb, (gpt) CreatePartitionAndFormat sdb, (0fc63daf-8483-4772-8e79-3d69d8477de4 ext4 label= take-ownership) Mount made, ", d.told.items);
}
test "only a disk that is opened when the computer starts is taken out of what is written down for that" {
    var b = blocks();
    b[8].at_start = true;
    var u = units();
    const d: *Fake = try .start(&b, &u);
    defer d.deinit();
    var w = try order(d, .{ .erase = .{ .disk = stick, .name = "A", .format = .any } });
    defer w.deinit();
    try t.expectEqualStrings("Unmount sdb1, Format sdb, (dos tear-down) CreatePartitionAndFormat sdb, (0x07 exfat label=A) Mount made, ", d.told.items);
}
test "a disk that isn't the one that was asked about, or that the system runs from, is left alone" {
    var b = blocks();
    var u = units();
    const d: *Fake = try .start(&b, &u);
    defer d.deinit();
    const system: work_mod.Target = .{ .unit = path ++ "drives/nvme", .block = path ++ "block_devices/nvme0n1", .device = "/dev/nvme0n1", .size = 1000 * GB };
    var other_size = stick;
    other_size.size = 64 * GB;
    var other_place = stick;
    other_place.device = "/dev/sdc";
    var gone = stick;
    gone.unit = path ++ "drives/another";
    for ([_]work_mod.Target{ system, other_size, other_place, gone }, [_]work_mod.End{ .other, .other, .other, .gone }) |x, end| {
        const w = try order(d, .{ .erase = .{ .disk = x, .name = "", .format = .any } });
        defer w.deinit();
        try t.expectEqual(end, w.end);
        try t.expectEqualStrings("", d.told.items);
    }
}
test "a disk that is in use isn't erased, and a password that wasn't given is no fault" {
    var b = blocks();
    var u = units();
    const d: *Fake = try .start(&b, &u);
    defer d.deinit();
    d.busy = 9;
    var w = try order(d, .{ .erase = .{ .disk = stick, .name = "", .format = .any } });
    try t.expectEqual(.busy, w.end);
    w.deinit();
    try t.expect(std.mem.find(u8, d.told.items, "Format") == null);
    d.busy = 0;
    d.no = "UDisks2.Error.NotAuthorizedDismissed";
    w = try order(d, .{ .erase = .{ .disk = stick, .name = "", .format = .any } });
    try t.expectEqual(.given_up, w.end);
    w.deinit();
    d.no = "UDisks2.Error.NotAuthorized";
    w = try order(d, .{ .open = path ++ "block_devices/sdb1" });
    defer w.deinit();
    try t.expectEqual(.denied, w.end);
}
test "checking closes the files and opens them again, and a repair is checked" {
    var b = blocks();
    var u = units();
    b[8].to = "/run/media/anna/HOLIDAY";
    const d: *Fake = try .start(&b, &u);
    defer d.deinit();
    d.good = false;
    var w = try order(d, .{ .check = path ++ "block_devices/sdb1" });
    try t.expectEqual(.faults, w.end);
    w.deinit();
    try t.expectEqualStrings("Unmount sdb1, Check sdb1, Mount sdb1, ", d.told.items);
    d.told.clearRetainingCapacity();
    d.good = true;
    w = try order(d, .{ .repair = path ++ "block_devices/sdb1" });
    try t.expectEqual(.good, w.end);
    w.deinit();
    try t.expectEqualStrings("Unmount sdb1, Repair sdb1, Mount sdb1, Unmount sdb1, Check sdb1, Mount sdb1, ", d.told.items);
    // Not what the system itself uses.
    d.told.clearRetainingCapacity();
    w = try order(d, .{ .check = path ++ "block_devices/nvme0n1p2" });
    defer w.deinit();
    try t.expectEqual(.other, w.end);
    try t.expectEqualStrings("", d.told.items);
}
test "a disk tests itself, and of one that can't all is read" {
    var b = blocks();
    var u = units();
    const d: *Fake = try .start(&b, &u);
    defer d.deinit();
    const inner: work_mod.Target = .{ .unit = path ++ "drives/sata", .block = path ++ "block_devices/sda", .device = "/dev/sda", .size = 240 * GB };
    d.good = false;
    var w = try order(d, .{ .test_self = inner });
    try t.expectEqual(.faults, w.end);
    w.deinit();
    d.disk = @intCast(try sys.check(linux.memfd_create("disk", linux.MFD.CLOEXEC)));
    defer sys.close(d.disk);
    _ = linux.ftruncate(d.disk, 9 * MB);
    var small = stick;
    small.size = 9 * MB;
    w = try order(d, .{ .test_self = small });
    try t.expectEqual(.good, w.end);
    w.deinit();
    // It is shorter than it says: what a cheat does, or one that breaks.
    small.size = 10 * MB;
    w = try order(d, .{ .test_self = small });
    defer w.deinit();
    try t.expectEqual(.faults, w.end);
}
test "an image is written onto the disk and read back, and one that is too large or no image never gets that far" {
    const files = zui.os.private_file;
    const dir = try files.testing_dir.make("ryo-disks");
    defer files.testing_dir.removeTree(dir.slice()) catch {};
    var b = blocks();
    var u = units();
    b[7].size = 9 * MB;
    const d: *Fake = try .start(&b, &u);
    defer d.deinit();
    d.disk = @intCast(try sys.check(linux.memfd_create("disk", linux.MFD.CLOEXEC)));
    defer sys.close(d.disk);
    var small = stick;
    small.size = 9 * MB;
    const image = try t.allocator.printSentinel("{s}/a.iso", .{dir.slice()}, 0);
    defer t.allocator.free(image);
    const words = try t.allocator.alloc(u8, 5 * MB + 7);
    defer t.allocator.free(words);
    for (words, 0..) |*x, i| x.* = @truncate(i / 77);
    words[510] = 0x55;
    words[511] = 0xaa;
    try files.replace(image, words);
    var w = try order(d, .{ .write = .{ .disk = small, .image = image } });
    try t.expectEqual(.good, w.end);
    try t.expect(w.starts);
    w.deinit();
    try t.expectEqualStrings("Unmount sdb1, OpenDevice sdb, Rescan sdb, ", d.told.items);
    var got: [7]u8 = undefined;
    _ = try sys.check(linux.pread(d.disk, &got, got.len, 5 * MB));
    try t.expectEqualStrings(words[5 * MB ..], &got);

    d.told.clearRetainingCapacity();
    for ([_]struct { []const u8, [:0]const u8, work_mod.End }{ .{ "x", "/no/such.iso", .image }, .{ "x", "/dev/null", .image }, .{ "x", std.mem.span(dir.z()), .image } }) |x| {
        w = try order(d, .{ .write = .{ .disk = small, .image = x[1] } });
        defer w.deinit();
        try t.expectEqual(x[2], w.end);
    }
    small.size = 5 * MB;
    w = try order(d, .{ .write = .{ .disk = small, .image = image } });
    try t.expectEqual(.too_small, w.end);
    w.deinit();
    // Nobody gave the password.
    small.size = 9 * MB;
    try t.expectEqualStrings("", d.told.items);
    const disk = d.disk;
    d.disk = -1;
    defer d.disk = disk;
    w = try order(d, .{ .write = .{ .disk = small, .image = image } });
    defer w.deinit();
    try t.expectEqual(.given_up, w.end);
}
test "an image on the very disk it is to be written on is refused before its files are closed" {
    const files = zui.os.private_file;
    const dir = try files.testing_dir.make("ryo-disks");
    defer files.testing_dir.removeTree(dir.slice()) catch {};
    var b = blocks();
    var u = units();
    b[8].mount = dir.slice();
    const d: *Fake = try .start(&b, &u);
    defer d.deinit();
    const image = try t.allocator.printSentinel("{s}/a.iso", .{dir.slice()}, 0);
    defer t.allocator.free(image);
    try files.replace(image, "abc");
    const w = try order(d, .{ .write = .{ .disk = stick, .image = image } });
    defer w.deinit();
    try t.expectEqual(.on_itself, w.end);
    try t.expectEqualStrings("", d.told.items);
}
test "it hears of a disk that comes, and that there is nobody who knows disks" {
    var b = blocks();
    var u = units();
    const d: *Fake = try .start(&b, &u);
    defer d.deinit();
    var w: watch_mod.Watch = try .init(t.allocator, d.env(), "RyOS");
    defer w.deinit();
    try w.begin();
    var first = try news(&w);
    try t.expectEqual(4, first.disks.len);
    try t.expect(first.able.make("exfat") and !first.able.make("hfsplus"));
    try t.expectEqual(6, first.disks[0].health.used_up.?);
    first.arena.deinit();
    d.mutex.lock();
    d.blocks[9].size = 64 * GB;
    d.mutex.unlock();
    d.changed.store(true, .release);
    var then = try news(&w);
    defer then.arena.deinit();
    try t.expectEqual(5, then.disks.len);

    const nobody: sys.Environ = .{ .block = &[_:null]?[*:0]const u8{"DBUS_SYSTEM_BUS_ADDRESS=unix:path=/nowhere/bus"} };
    var x: watch_mod.Watch = try .init(t.allocator, nobody, "RyOS");
    defer x.deinit();
    try x.begin();
    var none = try news(&x);
    defer none.arena.deinit();
    try t.expect(!none.service);
}
fn news(w: *watch_mod.Watch) !watch_mod.Book {
    for (0..1000) |_| {
        if (w.take()) |b| return b;
        sys.sleepNs(5 * std.time.ns_per_ms);
    }
    return error.NoNews;
}
