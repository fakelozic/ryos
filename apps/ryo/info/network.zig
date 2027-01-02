//! Network cards, and the networks that programs made up.

const std = @import("std");
const things = @import("things.zig");
const ids_mod = @import("ids.zig");
const Readings = things.Readings;
const Thing = things.Thing;
const at = "/sys/class/net/{s}";

pub fn read(r: Readings, ids: *ids_mod.Ids) []const Thing {
    var out: std.ArrayList(Thing) = .empty;
    const all = r.names("/sys/class/net", .{});
    const addresses = Address.all(r);
    for ([_]bool{ true, false }) |real| {
        var first = true;
        for (all) |dev| {
            // 772 is the computer talking to itself.
            if (r.has(at ++ "/device", .{dev}) != real or r.number(u32, at ++ "/type", .{dev}) == 772) continue;
            var t = one(r, ids, dev, real, addresses);
            if (first and !real) t.head = "Made by programs";
            first = false;
            out.append(r.a, t) catch return out.items;
        }
    }
    return out.items;
}
fn one(r: Readings, ids: *ids_mod.Ids, dev: []const u8, real: bool, addresses: []const Address) Thing {
    var f: things.Facts = .{ .r = r };
    const wifi = r.has(at ++ "/wireless", .{dev}) or r.has(at ++ "/phy80211", .{dev});
    const state = r.line(at ++ "/operstate", .{dev}) orelse "";
    const up = std.mem.eql(u8, state, "up") or (std.mem.eql(u8, state, "unknown") and r.number(u8, at ++ "/carrier", .{dev}) == 1);
    const mbit = r.number(i32, at ++ "/speed", .{dev}) orelse 0;
    const speed = if (up and mbit > 0) (if (@rem(mbit, 1000) == 0) r.say("{d} Gbit/s", .{@divTrunc(mbit, 1000)}) else if (mbit > 1000) r.say("{d:.1} Gbit/s", .{@as(f32, @floatFromInt(mbit)) / 1000}) else r.say("{d} Mbit/s", .{mbit})) else null;
    f.add("Kind", if (!real) kindOf(r, dev) else if (wifi) "Wi-Fi" else "Cable");
    f.add("Now", if (up) "Connected" else if (wifi) "Not connected" else if (real) "Nothing plugged in, or the other end is off" else "Nothing uses it");
    f.add("Runs at", speed);
    for ([_]bool{ false, true }) |six| {
        var own: std.ArrayList([]const u8) = .empty;
        var tells = six;
        for (addresses) |*x| if (x.six == six and std.mem.eql(u8, x.dev, dev)) {
            own.append(r.a, x.words) catch {};
            tells = tells or !home(x.words);
        };
        // One given by the router at home is the same in many homes. Any other can tell who it is.
        if (own.items.len > 0) f.list.append(r.a, .{ .what = if (six) "IPv6 address" else "Address", .is = things.join(r, own.items), .private = tells }) catch {};
    }
    const driver = r.link(at ++ "/device/driver", .{dev});
    if (real) f.add("Driver", driver orelse "None");
    var name = dev;
    if (real) {
        const pci = std.mem.eql(u8, r.link(at ++ "/device/subsystem", .{dev}) orelse "", "pci");
        const known = if (pci) ids.ofPci(r, r.hex(at ++ "/device/vendor", .{dev}) orelse 0, r.hex(at ++ "/device/device", .{dev}) orelse 0) else ids_mod.Ids.Names{};
        const maker = if (known.maker) |m| ids_mod.madeBy(m) else r.line(at ++ "/device/../manufacturer", .{dev});
        name = if (known.part) |p| r.say("{s} {s}", .{ maker orelse "", ids_mod.sold(p) }) else r.line(at ++ "/device/../product", .{dev}) orelse if (wifi) "Wi-Fi" else "Network card";
        f.add("Made by", maker);
    }
    f.add("Name in Linux", dev);
    f.private("Hardware address", r.line(at ++ "/address", .{dev}));
    return .{ .name = std.mem.trim(u8, name, " "), .sign = if (wifi) .wifi else .network, .right = if (up) speed orelse "Connected" else "", .facts = f.list.items };
}
fn home(address: []const u8) bool {
    for ([_][]const u8{ "10.", "192.168.", "169.254." }) |x| if (std.mem.startsWith(u8, address, x)) return true;
    const rest = std.mem.cutPrefix(u8, address, "172.") orelse return false;
    const n = std.fmt.parseInt(u8, rest[0 .. std.mem.findScalar(u8, rest, '.') orelse return false], 10) catch return false;
    return n >= 16 and n < 32;
}
fn kindOf(r: Readings, dev: []const u8) []const u8 {
    if (r.has(at ++ "/bridge", .{dev})) return if (std.mem.startsWith(u8, dev, "docker") or std.mem.startsWith(u8, dev, "br-")) "Between containers" else if (std.mem.startsWith(u8, dev, "virbr")) "Between virtual machines" else "Joins several networks";
    if (r.has(at ++ "/tun_flags", .{dev})) return "Tunnel of a program, such as a VPN";
    const kind = r.text(at ++ "/uevent", .{dev}) orelse "";
    return if (std.mem.find(u8, kind, "DEVTYPE=wireguard") != null) "VPN (WireGuard)" else if (std.mem.startsWith(u8, dev, "veth")) "To a container" else "Made up by a program";
}

// ── addresses ────────────────────────────────────────────────────────────────────────────────

const Address = struct {
    dev: []const u8,
    words: []const u8,
    six: bool,

    fn all(r: Readings) []const Address {
        // Those of a test aren't this computer's.
        if (r.root.len > 0) return &.{};
        var list: ?*IfAddrs = null;
        if (getifaddrs(&list) != 0) return &.{};
        defer freeifaddrs(list);
        var out: std.ArrayList(Address) = .empty;
        var it = list;
        while (it) |x| : (it = x.next) {
            const a = x.addr orelse continue;
            const family = a[0];
            const words = switch (family) {
                // After its kind and a port, and in the second after a number nobody uses, comes the address.
                2, 10 => blk: {
                    var b: [46]u8 = undefined;
                    break :blk r.a.dupe(u8, std.mem.span(inet_ntop(family, &a[if (family == 2) 2 else 4], &b, b.len) orelse continue)) catch continue;
                },
                else => continue,
            };
            out.append(r.a, .{ .dev = r.a.dupe(u8, std.mem.span(x.name)) catch continue, .words = words, .six = family == 10 }) catch break;
        }
        return out.items;
    }
};
const IfAddrs = extern struct { next: ?*IfAddrs, name: [*:0]const u8, flags: c_uint, addr: ?[*]const u16, mask: ?*anyopaque, other: ?*anyopaque, data: ?*anyopaque };
extern "c" fn getifaddrs(*?*IfAddrs) c_int;
extern "c" fn freeifaddrs(?*IfAddrs) void;
extern "c" fn inet_ntop(c_int, *const anyopaque, [*]u8, c_uint) ?[*:0]const u8;
