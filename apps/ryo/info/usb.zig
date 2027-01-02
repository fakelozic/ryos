//! Everything on USB, as it hangs together.

const std = @import("std");
const things = @import("things.zig");
const ids_mod = @import("ids.zig");
const readings = @import("frame").shared.readings;
const Readings = things.Readings;
const Thing = things.Thing;
const at = "/sys/bus/usb/devices/{s}";

pub fn read(r: Readings, ids: *ids_mod.Ids) []const Thing {
    var out: std.ArrayList(Thing) = .empty;
    const all = r.names("/sys/bus/usb/devices", .{});
    for (all) |root| if (std.mem.cutPrefix(u8, root, "usb")) |bus| {
        const before = out.items.len;
        one(r, ids, &out, root, 0);
        below(r, ids, &out, all, r.say("{s}-", .{bus}), 1);
        // Most computers have some that lead nowhere.
        if (out.items.len == before + 1) out.items[before].right = r.say("{s}, nothing plugged in", .{out.items[before].right});
    };
    return out.items;
}
/// "1-" has 1-2 and 1-4 below it, and "1-4." has 1-4.1.
fn below(r: Readings, ids: *ids_mod.Ids, out: *std.ArrayList(Thing), all: []const []const u8, start: []const u8, depth: u8) void {
    for (all) |name| {
        const rest = std.mem.cutPrefix(u8, name, start) orelse continue;
        if (std.mem.findAny(u8, rest, ".:") != null) continue;
        one(r, ids, out, name, depth);
        if (depth < 8) below(r, ids, out, all, r.say("{s}.", .{name}), depth + 1);
    }
}
fn one(r: Readings, ids: *ids_mod.Ids, out: *std.ArrayList(Thing), dev: []const u8, depth: u8) void {
    var f: things.Facts = .{ .r = r };
    const vendor = r.hex(at ++ "/idVendor", .{dev}) orelse return;
    const product = r.hex(at ++ "/idProduct", .{dev}) orelse 0;
    const known = ids.ofUsb(r, vendor, product);
    const root = depth == 0;
    const mbit = std.fmt.parseFloat(f32, r.line(at ++ "/speed", .{dev}) orelse "0") catch 0;
    const version = std.fmt.parseFloat(f32, r.line(at ++ "/version", .{dev}) orelse "0") catch 0;
    var sign: things.Sign = .ports;
    var drivers: std.ArrayList([]const u8) = .empty;
    var lost = false;
    const class = r.hex(at ++ "/bDeviceClass", .{dev}) orelse 0;
    for (r.names(at, .{dev})) |part| {
        if (std.mem.findScalar(u8, part, ':') == null) continue;
        const kind = r.hex(at ++ "/{s}/bInterfaceClass", .{ dev, part }) orelse continue;
        const found: ?things.Sign = switch (kind) {
            1 => .sound,
            3 => switch (r.hex(at ++ "/{s}/bInterfaceProtocol", .{ dev, part }) orelse 0) {
                1 => .keyboard,
                2 => .mouse,
                else => null,
            },
            6 => .phone,
            7 => .documents,
            8 => .usb,
            14 => .videos,
            0xe0 => .bluetooth,
            2, 10 => .network,
            else => null,
        };
        // A mouse that says it is a keyboard too is a mouse; a headset with buttons is a headset.
        if (found) |s| if (sign == .ports or (sign == .keyboard and s == .mouse) or s == .sound) {
            sign = s;
        };
        if (r.link(at ++ "/{s}/driver", .{ dev, part })) |d| {
            for (drivers.items) |x| {
                if (std.mem.eql(u8, x, d)) break;
            } else drivers.append(r.a, d) catch {};
        } else lost = lost or (kind != 0xff and kind != 0xfe);
    }
    const maker = if (r.line(at ++ "/manufacturer", .{dev})) |m| m else known.maker;
    const own = r.line(at ++ "/product", .{dev}) orelse known.part;
    const hub = class == 9;
    const ports = r.number(u32, at ++ "/maxchild", .{dev}) orelse 0;
    const name = if (root) r.say("USB {s} ports", .{if (mbit >= 20000) "3.2" else if (mbit >= 5000) "3" else "2.0"}) else if (hub) r.say("Hub with {d} ports", .{ports}) else if (own) |o| full(r, o, maker) else if (maker) |m| r.say("Something from {s}", .{ids_mod.madeBy(m)}) else "Something without a name";
    if (!root) {
        f.add("Made by", maker);
        if (hub) f.add("Name", own);
    }
    f.add("Runs at", if (mbit == 0) null else if (root) speed(r, mbit) else if (version >= 3 and mbit <= 480) r.say("{s}, and could do more in a USB 3 port", .{speed(r, mbit)}) else if (version > 0 and version < 3 or mbit >= 5000) r.say("{s}", .{speed(r, mbit)}) else speed(r, mbit));
    if (!root) {
        const takes = readings.count(r.line(at ++ "/bMaxPower", .{dev}) orelse "");
        f.add("May take", if (takes) |ma| (if (ma == 0) "No power from here" else r.say("{d} mA", .{ma})) else null);
        f.add("Driver", if (drivers.items.len > 0) things.join(r, drivers.items) else "None");
        f.add("Number", r.say("{x:0>4}:{x:0>4}", .{ vendor, product }));
        f.private("Serial number", r.line(at ++ "/serial", .{dev}));
    } else f.add("Ports", r.say("{d}, those inside the computer counted too", .{ports}));
    f.add("Place", dev);
    out.append(r.a, .{
        .name = name,
        .sign = sign,
        .right = if (mbit > 0) speed(r, mbit) else "",
        .depth = depth,
        .bad = lost and drivers.items.len == 0,
        .facts = f.list.items,
    }) catch {};
}
/// "Ultra" alone says little: with its maker, unless that is in it.
fn full(r: Readings, own: []const u8, maker: ?[]const u8) []const u8 {
    const m = ids_mod.madeBy(maker orelse return own);
    const first = m[0 .. std.mem.findScalar(u8, m, ' ') orelse m.len];
    return if (!things.said(m) or std.ascii.findIgnoreCase(own, first) != null) own else r.say("{s} {s}", .{ m, own });
}
fn speed(r: Readings, mbit: f32) []const u8 {
    return if (mbit >= 1000) r.say("{d:.0} Gbit/s", .{mbit / 1000}) else r.say("{d} Mbit/s", .{mbit});
}
