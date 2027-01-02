//! Batteries: the computer's own, and those of a mouse or keyboard without a cable.

const std = @import("std");
const things = @import("things.zig");
const Readings = things.Readings;
const Thing = things.Thing;
const at = "/sys/class/power_supply/{s}/";

pub fn read(r: Readings) []const Thing {
    var out: std.ArrayList(Thing) = .empty;
    for (r.names("/sys/class/power_supply", .{})) |dev| {
        const kind = r.line(at ++ "type", .{dev}) orelse continue;
        var f: things.Facts = .{ .r = r };
        const maker = if (r.line(at ++ "manufacturer", .{dev})) |m| (if (things.said(m)) m else null) else null;
        const model = if (r.line(at ++ "model_name", .{dev})) |m| (if (things.said(m)) m else null) else null;
        if (!std.mem.eql(u8, kind, "Battery")) {
            const on = (r.number(u8, at ++ "online", .{dev}) orelse 0) == 1;
            out.append(r.a, .{ .name = if (std.mem.eql(u8, kind, "USB")) "USB-C port for charging" else "Mains", .sign = .power, .right = if (on) "Plugged in" else "Not plugged in" }) catch break;
            continue;
        }
        const own = !std.mem.eql(u8, r.line(at ++ "scope", .{dev}) orelse "", "Device");
        const percent = r.number(u8, at ++ "capacity", .{dev});
        const state = r.line(at ++ "status", .{dev}) orelse "";
        f.add("Now", if (std.mem.eql(u8, state, "Charging")) "Charging" else if (std.mem.eql(u8, state, "Discharging")) "In use" else if (std.mem.eql(u8, state, "Full")) "Full" else if (std.mem.eql(u8, state, "Not charging")) "Plugged in, but not charging" else null);
        // Some count what is in them (µWh), some how much can flow (µAh).
        const full = r.number(f64, at ++ "energy_full", .{dev}) orelse r.number(f64, at ++ "charge_full", .{dev});
        const new = r.number(f64, at ++ "energy_full_design", .{dev}) orelse r.number(f64, at ++ "charge_full_design", .{dev});
        if (full != null and new != null and new.? > 0) {
            const left = @min(100, 100 * full.? / new.?);
            f.add("Health", r.say("It holds {d:.0} % of what it did when new", .{left}));
        }
        if (r.number(f64, at ++ "energy_full_design", .{dev})) |v| f.add("Holds", r.say("{d:.0} Wh when new", .{v / 1e6}));
        f.add("Charged", if (r.number(u32, at ++ "cycle_count", .{dev})) |n| (if (n > 0) r.say("{d} times from empty to full", .{n}) else null) else null);
        f.add("Charges up to", if (r.number(u8, at ++ "charge_control_end_threshold", .{dev})) |n| (if (n < 100) r.say("{d} %, so that it lasts longer", .{n}) else null) else null);
        f.add("Made by", maker);
        f.add("Name", if (own) model else null);
        f.add("Kind", r.line(at ++ "technology", .{dev}));
        f.private("Serial number", r.line(at ++ "serial_number", .{dev}));
        out.append(r.a, .{ .name = if (own) "Battery" else model orelse "Battery of another device", .sign = .power, .right = if (percent) |p| r.say("{d} %", .{p}) else "", .facts = f.list.items }) catch break;
    }
    return out.items;
}
