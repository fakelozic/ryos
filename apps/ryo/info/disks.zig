//! Disks and what they are divided into. To check, erase or name one there is the app Disks.

const std = @import("std");
const things = @import("things.zig");
const readings = @import("frame").shared.readings;
const Readings = things.Readings;
const Thing = things.Thing;

pub fn read(r: Readings) []const Thing {
    var out: std.ArrayList(Thing) = .empty;
    const mounts = r.text("/proc/self/mounts", .{}) orelse "";
    for (r.names("/sys/block", .{})) |dev| {
        const sectors = r.number(u64, "/sys/block/{s}/size", .{dev}) orelse 0;
        // An empty card reader, and what Linux makes of files and memory.
        if (sectors == 0 or !r.has("/sys/block/{s}/device", .{dev})) continue;
        const note = udev(r, dev);
        var f: things.Facts = .{ .r = r };
        const usb = std.mem.eql(u8, readings.value(note, '=', "E:ID_BUS") orelse "", "usb");
        const turns = (r.number(u8, "/sys/block/{s}/queue/rotational", .{dev}) orelse 0) == 1;
        const nvme = std.mem.startsWith(u8, dev, "nvme");
        f.add("Size", things.disk(r, sectors * 512));
        f.add("Kind", if (usb) "On USB" else if (nvme) "SSD on the mainboard (NVMe)" else if (std.mem.startsWith(u8, dev, "mmcblk")) "Memory card" else if (turns) "Hard disk, with turning plates" else "SSD on a cable (SATA)");
        if (nvme) {
            const at = "/sys/block/{s}/device/device";
            // Two lanes of four, or an old slot: then it is slower than it could be.
            const speed = r.line(at ++ "/current_link_speed", .{dev});
            const width = r.line(at ++ "/current_link_width", .{dev});
            if (speed != null and width != null) f.add("Connected with", r.say("{s} lanes at {s}{s}", .{ width.?, brief(speed.?), if (slower(r, dev)) ", and could do more in another slot" else "" }));
        }
        f.add("Firmware", r.line("/sys/block/{s}/device/firmware_rev", .{dev}) orelse r.line("/sys/block/{s}/device/rev", .{dev}));
        f.add("Name in Linux", r.say("/dev/{s}", .{dev}));
        f.private("Serial number", readings.value(note, '=', "E:ID_SERIAL_SHORT") orelse r.line("/sys/block/{s}/device/serial", .{dev}));
        out.append(r.a, .{ .name = nameOf(r, dev, note), .sign = if (usb) .usb else .disk, .right = things.disk(r, sectors * 512), .facts = f.list.items }) catch break;
        for (r.names("/sys/block/{s}", .{dev})) |part| {
            if (!r.has("/sys/block/{s}/{s}/partition", .{ dev, part })) continue;
            out.append(r.a, partition(r, part, mounts)) catch break;
        }
    }
    return out.items;
}
fn partition(r: Readings, part: []const u8, mounts: []const u8) Thing {
    const note = udev(r, part);
    var f: things.Facts = .{ .r = r };
    const size = (r.number(u64, "/sys/class/block/{s}/size", .{part}) orelse 0) * 512;
    const kind = readings.value(note, '=', "E:ID_FS_TYPE");
    const label = if (readings.value(note, '=', "E:ID_FS_LABEL_ENC")) |l| plain(r, l) else null;
    const where = mountOf(r, part, mounts);
    const purpose = readings.value(note, '=', "E:ID_PART_ENTRY_TYPE") orelse "";
    f.add("Size", things.disk(r, size));
    f.add("Format", if (kind) |k| format(k) else "None that Linux knows");
    f.add("Open at", where);
    f.add("Name in Linux", r.say("/dev/{s}", .{part}));
    f.private("UUID", readings.value(note, '=', "E:ID_FS_UUID"));
    const efi = std.ascii.eqlIgnoreCase(purpose, "c12a7328-f81f-11d2-ba4b-00a0c93ec93b");
    return .{
        .name = if (efi) "Start-up" else if (std.ascii.eqlIgnoreCase(purpose, "e3c9e316-0b5c-4db8-817d-f92df00215ae")) "Kept free by Windows" else if (std.ascii.eqlIgnoreCase(purpose, "de94bba4-06d1-4d40-a16a-bfd50179d6ac")) "To repair Windows" else if (where != null and std.mem.eql(u8, where.?, "/")) "System and files" else label orelse if (kind != null and std.mem.eql(u8, kind.?, "swap")) "Memory on the disk" else if (kind != null and std.mem.startsWith(u8, kind.?, "crypto")) "Encrypted" else "Without a name",
        .sign = if (kind != null and std.mem.startsWith(u8, kind.?, "crypto")) .lock else .disc,
        .right = things.disk(r, size),
        .depth = 1,
        .facts = f.list.items,
    };
}
/// udev's notes about a disk, by its number.
fn udev(r: Readings, dev: []const u8) []const u8 {
    return r.text("/run/udev/data/b{s}", .{r.line("/sys/class/block/{s}/dev", .{dev}) orelse return ""}) orelse "";
}
fn nameOf(r: Readings, dev: []const u8, note: []const u8) []const u8 {
    const model = if (readings.value(note, '=', "E:ID_MODEL_ENC")) |m| std.mem.trim(u8, plain(r, m), " ") else r.line("/sys/block/{s}/device/model", .{dev}) orelse r.line("/sys/block/{s}/device/name", .{dev}) orelse return dev;
    // The disks of a virtual machine, and a maker that is in its name already.
    const maker = r.line("/sys/block/{s}/device/vendor", .{dev}) orelse return model;
    if (std.mem.eql(u8, maker, "ATA") or !std.ascii.isAlphabetic(maker[0]) or std.ascii.startsWithIgnoreCase(model, maker)) return model;
    return r.say("{s} {s}", .{ maker, model });
}
/// udev writes what isn't a letter or a number as "\x20".
fn plain(r: Readings, t: []const u8) []const u8 {
    const out = r.a.alloc(u8, t.len) catch return t;
    var n: usize = 0;
    var i: usize = 0;
    while (i < t.len) : (n += 1) {
        if (i + 4 <= t.len and t[i] == '\\' and t[i + 1] == 'x') if (std.fmt.parseInt(u8, t[i + 2 .. i + 4], 16)) |c| {
            out[n] = c;
            i += 4;
            continue;
        } else |_| {};
        out[n] = t[i];
        i += 1;
    }
    return if (std.unicode.utf8ValidateSlice(out[0..n])) out[0..n] else t;
}
/// The first place where it, or what is unlocked of it, is open.
fn mountOf(r: Readings, part: []const u8, mounts: []const u8) ?[]const u8 {
    for (r.names("/sys/class/block/{s}/holders", .{part})) |h| if (mountOf(r, h, mounts)) |m| return m;
    const inner = r.line("/sys/class/block/{s}/dm/name", .{part});
    var best: ?[]const u8 = null;
    var lines = std.mem.tokenizeScalar(u8, mounts, '\n');
    while (lines.next()) |l| {
        var w = std.mem.tokenizeScalar(u8, l, ' ');
        const dev = std.mem.cutPrefix(u8, w.next() orelse continue, "/dev/") orelse continue;
        if (!std.mem.eql(u8, dev, part) and (inner == null or !std.mem.eql(u8, std.mem.cutPrefix(u8, dev, "mapper/") orelse "", inner.?))) continue;
        const at = w.next() orelse continue;
        if (best == null or at.len < best.?.len) best = at;
    }
    // In that list a space is written as its number in base 8.
    const b = best orelse return null;
    return std.mem.replaceOwned(u8, r.a, b, "\\040", " ") catch b;
}
fn format(kind: []const u8) []const u8 {
    for ([_][2][]const u8{
        .{ "vfat", "FAT32, for any computer" },
        .{ "exfat", "exFAT, for any computer" },
        .{ "ntfs", "NTFS, from Windows" },
        .{ "ext4", "ext4, from Linux" },
        .{ "btrfs", "Btrfs, from Linux" },
        .{ "xfs", "XFS, from Linux" },
        .{ "apfs", "APFS, from a Mac" },
        .{ "hfsplus", "HFS+, from a Mac" },
        .{ "crypto_LUKS", "Encrypted (LUKS)" },
        .{ "BitLocker", "Encrypted by Windows (BitLocker)" },
        .{ "swap", "Swap" },
    }) |x| if (std.mem.eql(u8, kind, x[0])) return x[1];
    return kind;
}
fn brief(speed: []const u8) []const u8 {
    return std.mem.cutSuffix(u8, speed, " PCIe") orelse speed;
}
fn slower(r: Readings, dev: []const u8) bool {
    const at = "/sys/block/{s}/device/device";
    const a = readings.count(r.line(at ++ "/current_link_width", .{dev}) orelse return false) orelse return false;
    const b = readings.count(r.line(at ++ "/max_link_width", .{dev}) orelse return false) orelse return false;
    const c = readings.count(r.line(at ++ "/current_link_speed", .{dev}) orelse return false) orelse return false;
    const d = readings.count(r.line(at ++ "/max_link_speed", .{dev}) orelse return false) orelse return false;
    return a < b or c < d;
}
