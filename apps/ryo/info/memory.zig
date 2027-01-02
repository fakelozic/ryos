//! The memory, and the modules it is on. The mainboard says it to udev, which lets everybody read it.

const std = @import("std");
const things = @import("things.zig");
const readings = @import("frame").shared.readings;
const Readings = things.Readings;
const Thing = things.Thing;

pub const Amount = struct { total: u64 = 0, used: u64 = 0 };
pub fn now(r: Readings) Amount {
    const t = r.text("/proc/meminfo", .{}) orelse return .{};
    const total = kb(t, "MemTotal");
    return .{ .total = total, .used = total -| kb(t, "MemAvailable") };
}
fn kb(t: []const u8, key: []const u8) u64 {
    return 1024 * (readings.count(readings.value(t, ':', key) orelse "") orelse 0);
}

pub fn read(r: Readings) []const Thing {
    const t = r.text("/proc/meminfo", .{}) orelse return &.{};
    const dmi = r.text("/run/udev/data/+dmi:id", .{}) orelse "";
    var out: std.ArrayList(Thing) = .empty;
    var f: things.Facts = .{ .r = r };
    var put_in: u64 = 0;
    var used: u32 = 0;
    var places: u32 = 0;
    var first: Module = .{};
    var same = true;
    for (0..64) |n| {
        const m = Module.of(r, dmi, n) orelse break;
        places += 1;
        if (m.size == 0) {
            out.append(r.a, .{ .name = r.say("{s} is empty", .{m.place orelse "A place"}), .sign = .memory }) catch {};
            continue;
        }
        if (used == 0) first = m;
        same = same and m.size == first.size;
        used += 1;
        put_in += m.size;
        var g: things.Facts = .{ .r = r };
        g.add("Made by", m.maker);
        g.add("Name", m.part);
        g.add("Kind", if (m.kind) |k| r.say("{s}{s}{s}", .{ k, if (m.form != null) ", " else "", m.form orelse "" }) else null);
        if (m.speed) |s| g.add("Runs at", if (m.can) |c| (if (c > s) r.say("{d} MT/s, and could do {d}", .{ s, c }) else r.say("{d} MT/s", .{s})) else r.say("{d} MT/s", .{s}));
        g.add("Voltage", if (m.volt) |v| r.say("{s} V", .{v}) else null);
        g.private("Serial number", m.serial);
        out.append(r.a, .{ .name = r.say("{s}{s}{s}", .{ things.memory(r, m.size), if (m.maker != null) " from " else "", m.maker orelse "" }), .sign = .memory, .right = m.place orelse "", .facts = g.list.items }) catch {};
    }
    const total = kb(t, "MemTotal");
    const all = if (put_in > 0) put_in else rounded(total);
    if (used > 0) {
        const how = r.say("{s}{s}", .{ if (first.kind) |k| r.say(", {s}", .{k}) else "", if (first.speed) |s| r.say(" at {d} MT/s", .{s}) else "" });
        f.brief("Modules", if (same and used > 1) r.say("{d} of {s}{s}", .{ used, things.memory(r, first.size), how }) else r.say("{d}{s}", .{ used, how }));
        // A computer whose memory is soldered in says nothing of places.
        const most = readings.value(dmi, '=', "E:MEMORY_ARRAY_MAX_CAPACITY");
        const room = if (most) |m| (if (readings.count(m)) |v| (if (v > put_in) r.say(", up to {s}", .{things.memory(r, v)}) else "") else "") else "";
        const sum = @max(places, @as(u32, @intCast(@min(64, readings.count(readings.value(dmi, '=', "E:MEMORY_ARRAY_NUM_DEVICES") orelse "") orelse 0))));
        f.brief("Free places", if (sum > used) r.say("{d}{s}", .{ sum - used, room }) else "All are taken");
    }
    f.add("For programs", r.say("{d:.1} GB, the rest belongs to Linux and the graphics", .{@as(f64, @floatFromInt(total)) / (1 << 30)}));
    const swap = kb(t, "SwapTotal");
    f.add("When it is full", if (swap == 0) "Nothing helps out: the largest program is ended" else r.say("{s} more are made by {s}", .{ things.memory(r, swap), swapKind(r) }));
    out.insert(r.a, 0, .{ .name = r.say("{s} of memory", .{things.memory(r, all)}), .sign = .memory, .facts = f.list.items }) catch {};
    return out.items;
}
/// Linux keeps some of it for itself and counts the rest.
fn rounded(bytes: u64) u64 {
    const gb = 1 << 30;
    const step: u64 = if (bytes > 48 * gb) 8 * gb else if (bytes > 12 * gb) 4 * gb else if (bytes > 6 * gb) 2 * gb else gb;
    return (std.math.divCeil(u64, bytes, step) catch 0) * step;
}
fn swapKind(r: Readings) []const u8 {
    const t = r.text("/proc/swaps", .{}) orelse return "the disk";
    return if (std.mem.find(u8, t, "/zram") != null) "packing it tighter" else "the disk";
}

const Module = struct {
    size: u64 = 0,
    place: ?[]const u8 = null,
    maker: ?[]const u8 = null,
    part: ?[]const u8 = null,
    kind: ?[]const u8 = null,
    form: ?[]const u8 = null,
    speed: ?u64 = null,
    can: ?u64 = null,
    volt: ?[]const u8 = null,
    serial: ?[]const u8 = null,

    fn of(r: Readings, dmi: []const u8, n: usize) ?Module {
        const key = struct {
            fn key(r_: Readings, t: []const u8, i: usize, what: []const u8) ?[]const u8 {
                const v = readings.value(t, '=', r_.say("E:MEMORY_DEVICE_{d}_{s}", .{ i, what })) orelse return null;
                return if (things.said(v)) v else null;
            }
        }.key;
        const place = key(r, dmi, n, "LOCATOR");
        const size = readings.count(readings.value(dmi, '=', r.say("E:MEMORY_DEVICE_{d}_SIZE", .{n})) orelse "") orelse 0;
        if (place == null and size == 0) return null;
        const fast = readings.count(key(r, dmi, n, "SPEED_MTS") orelse "");
        return .{
            .size = size,
            .place = place,
            .maker = key(r, dmi, n, "MANUFACTURER"),
            .part = key(r, dmi, n, "PART_NUMBER"),
            .kind = key(r, dmi, n, "TYPE"),
            .form = key(r, dmi, n, "FORM_FACTOR"),
            .speed = readings.count(key(r, dmi, n, "CONFIGURED_SPEED_MTS") orelse "") orelse fast,
            .can = fast,
            .volt = key(r, dmi, n, "CONFIGURED_VOLTAGE"),
            .serial = key(r, dmi, n, "SERIAL_NUMBER"),
        };
    }
};

test "what Linux doesn't count is put back" {
    for ([_][2]u64{ .{ 15806000, 16 }, .{ 7900000, 8 }, .{ 32600000, 32 }, .{ 65600000, 64 }, .{ 3900000, 4 } }) |c| try std.testing.expectEqual(c[1] << 30, rounded(c[0] * 1024));
}
