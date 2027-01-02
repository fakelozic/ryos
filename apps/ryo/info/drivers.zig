//! Every part in the computer, and who drives it. Those nobody drives come first.

const std = @import("std");
const things = @import("things.zig");
const ids_mod = @import("ids.zig");
const Readings = things.Readings;
const Thing = things.Thing;
const at = "/sys/bus/pci/devices/{s}";

/// What it is, by its two highest numbers, and whether it does nothing without a driver.
const Kind = struct { u32, []const u8, things.Sign, bool };
const kinds = [_]Kind{
    .{ 0x01, "Disks", .disk, true },
    .{ 0x02, "Network", .network, true },
    .{ 0x03, "Graphics", .graphics, true },
    .{ 0x04, "Sound", .sound, true },
    .{ 0x05, "Memory", .memory, false },
    .{ 0x06, "Mainboard", .chip, false },
    .{ 0x07, "Mainboard", .chip, false },
    .{ 0x08, "Mainboard", .chip, false },
    .{ 0x0c, "Mainboard", .chip, false },
    .{ 0x0d, "Wi-Fi or Bluetooth", .wifi, true },
    .{ 0x10, "Encryption", .lock, false },
    .{ 0x11, "Sensors", .chip, false },
    .{ 0x12, "Artificial intelligence", .processor, false },
};

pub fn read(r: Readings, ids: *ids_mod.Ids) []const Thing {
    const all = r.names("/sys/bus/pci/devices", .{});
    var out: std.ArrayList(Thing) = .empty;
    for ([_]Group{ .bad, .part, .board }) |group| {
        var first = true;
        for (all) |dev| {
            var t = one(r, ids, dev) orelse continue;
            if (groupOf(&t) != group) continue;
            if (first) t.head = switch (group) {
                .bad => "Without a driver",
                .part => "Working",
                .board => "On the mainboard",
            };
            first = false;
            out.append(r.a, t) catch return out.items;
        }
    }
    return out.items;
}
const Group = enum { bad, part, board };
/// The board's own parts are many, and nobody looks for them first.
fn groupOf(t: *const Thing) Group {
    return if (t.bad) .bad else if (t.sign == .chip) .board else .part;
}
fn one(r: Readings, ids: *ids_mod.Ids, dev: []const u8) ?Thing {
    const vendor = r.hex(at ++ "/vendor", .{dev}) orelse return null;
    const device = r.hex(at ++ "/device", .{dev}) orelse return null;
    const class = r.hex(at ++ "/class", .{dev}) orelse 0;
    const known = ids.ofPci(r, vendor, device);
    const maker = if (known.maker) |m| ids_mod.madeBy(m) else "";
    const driver = r.link(at ++ "/driver", .{dev});
    const usb = class >> 8 == 0x0c03;
    const k: Kind = if (usb) .{ 0x0c, "USB", .ports, true } else for (kinds) |x| {
        if (x[0] == class >> 16) break x;
    } else .{ 0, "Something else", .chip, false };
    var f: things.Facts = .{ .r = r };
    f.add("For", k[1]);
    f.add("Driver", driver orelse if (k[3]) "None: it can’t be used" else "It needs none");
    if (driver) |d| {
        const module = r.link(at ++ "/driver/module", .{dev}) orelse d;
        f.add("Version", r.line("/sys/module/{s}/version", .{module}));
        // "O": it wasn't built with this Linux.
        const from = r.line("/sys/module/{s}/taint", .{module}) orelse "";
        f.add("Comes", if (std.mem.findAny(u8, from, "OP") != null) "From its maker, beside Linux" else "With Linux");
    }
    f.add("Made by", if (known.maker) |m| m else null);
    f.add("Number", r.say("{x:0>4}:{x:0>4}", .{ vendor, device }));
    f.add("Place", dev);
    const part = ids_mod.sold(known.part orelse r.say("Part {x:0>4}", .{device}));
    return .{
        .name = if (maker.len == 0 or std.ascii.startsWithIgnoreCase(part, maker)) part else r.say("{s} {s}", .{ maker, part }),
        .sign = k[2],
        .right = driver orelse "",
        .bad = driver == null and k[3],
        .facts = f.list.items,
    };
}
