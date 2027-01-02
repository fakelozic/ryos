//! Graphics cards. Linux says which there are and who drives them. What they can do only their Vulkan driver knows, and
//! loading that takes a moment and a lot of memory: a second run of this program asks it (`vulkan.zig`).

const std = @import("std");
const things = @import("things.zig");
const ids_mod = @import("ids.zig");
const readings = @import("frame").shared.readings;
const Readings = things.Readings;
const Thing = things.Thing;

/// What its Vulkan driver says.
pub const Able = struct {
    vendor: u32 = 0,
    device: u32 = 0,
    name: []const u8 = "",
    driver: []const u8 = "",
    version: []const u8 = "",
    /// "1.4.312"
    vulkan: []const u8 = "",
    /// Bytes of its own.
    memory: u64 = 0,
    /// "H.264,HEVC"
    videos: []const u8 = "",
};
pub const Said = union(enum) { card: Able, done };

pub fn read(r: Readings, ids: *ids_mod.Ids, able: []const Able) []const Thing {
    var out: std.ArrayList(Thing) = .empty;
    for (r.names("/sys/class/drm", .{})) |card| {
        const n = std.mem.cutPrefix(u8, card, "card") orelse continue;
        _ = std.fmt.parseInt(u32, n, 10) catch continue;
        out.append(r.a, one(r, ids, card, able)) catch break;
    }
    return out.items;
}
fn one(r: Readings, ids: *ids_mod.Ids, card: []const u8, able: []const Able) Thing {
    var f: things.Facts = .{ .r = r };
    const at = "/sys/class/drm/{s}/device";
    const driver = r.link(at ++ "/driver", .{card}) orelse "";
    const vendor = r.hex(at ++ "/vendor", .{card}) orelse 0;
    const device = r.hex(at ++ "/device", .{card}) orelse 0;
    const a: ?Able = for (able) |x| {
        if (x.vendor == vendor and x.device == device) break x;
    } else null;
    const known = ids.ofPci(r, vendor, device);
    const maker = if (known.maker) |m| ids_mod.madeBy(m) else null;
    const place = r.link(at, .{card}) orelse "";
    // NVIDIA's driver says its name itself, better than the list does.
    const own = readings.value(r.text("/proc/driver/nvidia/gpus/{s}/information", .{place}) orelse "", ':', "Model");
    const sold = own orelse if (known.part) |p| ids_mod.sold(p) else null;
    const name = if (sold) |s| (if (maker) |m| (if (std.mem.startsWith(u8, s, m)) s else r.say("{s} {s}", .{ m, s })) else s) else if (a) |x| x.name else if (vendor == 0) "Made-up card of a virtual machine" else "Graphics card";
    const loaded = r.line("/sys/module/{s}/version", .{driver});
    f.brief("Driver", if (driver.len == 0) "None" else if (loaded) |v| r.say("{s} {s}", .{ driver, v }) else r.say("{s}, part of Linux", .{driver}));
    if (a) |x| {
        f.brief("Vulkan", r.say("{s}{s}{s}", .{ x.vulkan, if (x.videos.len > 0) ", video decoding for " else ", no video decoding", videos(r, x.videos) }));
        f.add("Vulkan driver", r.say("{s} {s}", .{ x.driver, x.version }));
    }
    const room: u64 = if (a) |x| x.memory else r.number(u64, at ++ "/mem_info_vram_total", .{card}) orelse 0;
    f.add("Made by", maker);
    f.add("Firmware", readings.value(r.text("/proc/driver/nvidia/gpus/{s}/information", .{place}) orelse "", ':', "GPU Firmware"));
    f.add("Firmware of its own", r.line(at ++ "/vbios_version", .{card}));
    var plugs: std.ArrayList([]const u8) = .empty;
    for (r.names("/sys/class/drm", .{})) |c| if (std.mem.cutPrefix(u8, c, r.say("{s}-", .{card}))) |p| {
        if (std.mem.startsWith(u8, p, "Writeback")) continue;
        plugs.append(r.a, if (std.mem.eql(u8, r.line("/sys/class/drm/{s}/status", .{c}) orelse "", "connected")) r.say("{s} (in use)", .{p}) else p) catch break;
    };
    f.add("Plugs", things.join(r, plugs.items));
    f.add("Place", place);
    if (vendor > 0) f.add("Number", r.say("{x:0>4}:{x:0>4}", .{ vendor, device }));
    return .{
        .name = name,
        .sign = .graphics,
        .right = if (room >= 1 << 30) r.say("{s} of its own", .{things.memory(r, rounded(room))}) else if (a != null) "Uses the computer’s memory" else "",
        .bad = driver.len == 0,
        .facts = f.list.items,
    };
}
/// The driver keeps a little for itself: 11.99 GB are 12.
fn rounded(bytes: u64) u64 {
    const gb = 1 << 30;
    return (bytes + gb / 2) / gb * gb;
}
fn videos(r: Readings, list: []const u8) []const u8 {
    var all: std.ArrayList([]const u8) = .empty;
    var w = std.mem.tokenizeScalar(u8, list, ',');
    while (w.next()) |x| all.append(r.a, x) catch {};
    return things.join(r, all.items);
}
