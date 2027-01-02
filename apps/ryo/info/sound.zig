//! What plays and what records.

const std = @import("std");
const things = @import("things.zig");
const Readings = things.Readings;
const Thing = things.Thing;

pub fn read(r: Readings) []const Thing {
    var out: std.ArrayList(Thing) = .empty;
    const cards = r.text("/proc/asound/cards", .{}) orelse return &.{};
    var lines = std.mem.tokenizeScalar(u8, cards, '\n');
    while (lines.next()) |l| {
        // " 0 [PCH            ]: HDA-Intel - HDA Intel PCH"
        const left, const name = std.mem.cut(u8, l, " - ") orelse continue;
        const open = std.mem.findScalar(u8, left, '[') orelse continue;
        const n = std.fmt.parseInt(u32, std.mem.trim(u8, left[0..open], " "), 10) catch continue;
        var plays: u32 = 0;
        var records: u32 = 0;
        for (r.names("/proc/asound/card{d}", .{n})) |p| if (std.mem.startsWith(u8, p, "pcm")) {
            if (std.mem.endsWith(u8, p, "p")) plays += 1 else if (std.mem.endsWith(u8, p, "c")) records += 1;
        };
        var f: things.Facts = .{ .r = r };
        f.add("Does", if (plays > 0 and records > 0) "Plays and records" else if (plays > 0) "Plays" else if (records > 0) "Records" else null);
        var chip: ?[]const u8 = null;
        // The list in /proc says more, but to read it wakes the chip: 0.26 s, and a laptop's second graphics card with it.
        for (r.names("/sys/class/sound", .{})) |p| if (std.mem.startsWith(u8, p, r.say("hwC{d}D", .{n}))) {
            chip = r.say("{s} {s}", .{ r.line("/sys/class/sound/{s}/vendor_name", .{p}) orelse "", r.line("/sys/class/sound/{s}/chip_name", .{p}) orelse continue });
            break;
        };
        f.add("Chip", chip);
        const usb = r.line("/proc/asound/card{d}/usbid", .{n});
        f.add("Connected with", if (usb != null) "USB" else if (chip != null and std.mem.find(u8, chip.?, "HDMI") != null or std.mem.find(u8, name, "NVidia") != null) "The graphics card, for displays with speakers" else "The mainboard");
        f.add("Driver", r.link("/sys/class/sound/card{d}/device/driver", .{n}));
        f.add("Number", usb);
        f.add("Name in Linux", r.say("hw:{d}", .{n}));
        const own = if (chip) |c| (if (std.mem.startsWith(u8, name, "HDA ")) c else name) else name;
        out.append(r.a, .{ .name = own, .sign = .sound, .facts = f.list.items }) catch break;
    }
    return out.items;
}
