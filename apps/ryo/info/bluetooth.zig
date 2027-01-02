//! Bluetooth in this computer, and what was ever paired with it.

const std = @import("std");
const zui = @import("zui");
const frame = @import("frame");
const things = @import("things.zig");
const wire = zui.dbus.wire;
const Bus = frame.shared.bus.Bus;
const Readings = things.Readings;
const Thing = things.Thing;

/// What the system says of one of them.
pub const Device = struct {
    name: []const u8 = "",
    kind: []const u8 = "",
    address: []const u8 = "",
    paired: bool = false,
    connected: bool = false,
    trusted: bool = false,
    battery: ?u8 = null,
};
pub const State = struct { on: bool = false, name: []const u8 = "", address: []const u8 = "", devices: []const Device = &.{} };

pub fn read(r: Readings, bus: ?*Bus) []const Thing {
    const all = r.names("/sys/class/bluetooth", .{});
    // Nobody is asked about what isn't there.
    if (all.len == 0) return &.{};
    return show(r, all[0], if (bus) |b| ask(r, b) catch State{} else State{});
}
pub fn show(r: Readings, dev: []const u8, s: State) []const Thing {
    var out: std.ArrayList(Thing) = .empty;
    var f: things.Facts = .{ .r = r };
    f.add("Now", if (s.on) "On" else "Off");
    f.add("Others see it as", s.name);
    f.add("Connected with", if (std.mem.eql(u8, r.link("/sys/class/bluetooth/{s}/device/subsystem", .{dev}) orelse "", "usb")) "USB, inside the computer or in a port" else "The mainboard");
    f.add("Driver", r.link("/sys/class/bluetooth/{s}/device/driver", .{dev}));
    f.add("Name in Linux", dev);
    f.private("Hardware address", s.address);
    out.append(r.a, .{ .name = "Bluetooth in this computer", .sign = .bluetooth, .right = if (s.on) "On" else "Off", .facts = f.list.items }) catch {};
    for (s.devices) |d| {
        // Those nearby are nobody's.
        if (!d.paired) continue;
        var g: things.Facts = .{ .r = r };
        g.add("Now", if (d.connected) "Connected" else "Not connected");
        g.add("Battery", if (d.battery) |b| r.say("{d} %", .{b}) else null);
        g.add("Connects by itself", if (d.trusted) "Yes" else "No");
        g.private("Hardware address", d.address);
        out.append(r.a, .{ .name = if (d.name.len > 0) d.name else "Without a name", .sign = signOf(d.kind), .right = if (d.connected) "Connected" else "", .depth = 1, .facts = g.list.items }) catch break;
    }
    return out.items;
}
/// What kind of thing it says it is.
fn signOf(kind: []const u8) things.Sign {
    for ([_]struct { []const u8, things.Sign }{ .{ "audio", .sound }, .{ "input-mouse", .mouse }, .{ "input-keyboard", .keyboard }, .{ "phone", .phone }, .{ "computer", .desktop }, .{ "input-gaming", .power } }) |x| if (std.mem.startsWith(u8, kind, x[0])) return x[1];
    return .bluetooth;
}

fn ask(r: Readings, bus: *Bus) !State {
    const m = try bus.call(.{ .to = "org.bluez", .path = "/", .interface = "org.freedesktop.DBus.ObjectManager", .member = "GetManagedObjects" }, "", .{});
    return parse(r, m);
}
fn parse(r: Readings, m: wire.Message) !State {
    if (!std.mem.eql(u8, m.signature, "a{oa{sa{sv}}}")) return error.Malformed;
    var s: State = .{};
    var found: std.ArrayList(Device) = .empty;
    var b = m.body();
    const end = try b.arrayEnd(8);
    while (b.pos < end) {
        try b.alignTo(8);
        _ = try b.objectPath();
        var d: ?Device = null;
        var battery: ?u8 = null;
        const faces = try b.arrayEnd(8);
        while (b.pos < faces) {
            try b.alignTo(8);
            const face = try b.string();
            const adapter = std.mem.eql(u8, face, "org.bluez.Adapter1") and s.address.len == 0;
            if (std.mem.eql(u8, face, "org.bluez.Device1")) d = .{};
            const values = try b.arrayEnd(8);
            while (b.pos < values) {
                try b.alignTo(8);
                const key = try b.string();
                const sig = try b.variant();
                const is = struct {
                    fn is(k: []const u8, g: []const u8, name: []const u8, want: []const u8) bool {
                        return std.mem.eql(u8, k, name) and std.mem.eql(u8, g, want);
                    }
                }.is;
                if (adapter and is(key, sig, "Powered", "b")) s.on = try b.boolean() //
                else if (adapter and is(key, sig, "Alias", "s")) s.name = try r.a.dupe(u8, try b.string()) //
                else if (adapter and is(key, sig, "Address", "s")) s.address = try r.a.dupe(u8, try b.string()) //
                else if (std.mem.eql(u8, face, "org.bluez.Battery1") and is(key, sig, "Percentage", "y")) battery = try b.byte() //
                else if (d != null and std.mem.eql(u8, face, "org.bluez.Device1")) {
                    const x = &d.?;
                    if (is(key, sig, "Alias", "s")) x.name = try r.a.dupe(u8, try b.string()) //
                    else if (is(key, sig, "Icon", "s")) x.kind = try r.a.dupe(u8, try b.string()) //
                    else if (is(key, sig, "Address", "s")) x.address = try r.a.dupe(u8, try b.string()) //
                    else if (is(key, sig, "Paired", "b")) x.paired = try b.boolean() //
                    else if (is(key, sig, "Connected", "b")) x.connected = try b.boolean() //
                    else if (is(key, sig, "Trusted", "b")) x.trusted = try b.boolean() //
                    else try b.skip(sig);
                } else try b.skip(sig);
            }
        }
        if (d) |*x| {
            x.battery = battery;
            try found.append(r.a, x.*);
        }
    }
    s.devices = found.items;
    return s;
}

test "what the system says, with more in it than we know" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const r: Readings = .{ .a = arena.allocator() };
    var buf: [2048]u8 align(8) = undefined;
    var w: wire.Writer = .{ .buf = &buf };
    const all = w.beginArray(8);
    for ([_]bool{ true, false }) |adapter| {
        w.beginStruct();
        w.string(if (adapter) "/org/bluez/hci0" else "/org/bluez/hci0/dev_1");
        const faces = w.beginArray(8);
        w.beginStruct();
        w.string(if (adapter) "org.bluez.Adapter1" else "org.bluez.Device1");
        const values = w.beginArray(8);
        w.entry("Alias", "s", @as([]const u8, if (adapter) "desk" else "Headset"));
        w.entry(if (adapter) "Powered" else "Paired", "b", true);
        w.entry("New", "u", @as(u32, 7));
        w.endArray(values);
        if (!adapter) {
            w.beginStruct();
            w.string("org.bluez.Battery1");
            const v = w.beginArray(8);
            w.entry("Percentage", "y", @as(u8, 80));
            w.endArray(v);
        }
        w.endArray(faces);
    }
    w.endArray(all);
    const s = try parse(r, .{ .kind = .reply, .flags = 0, .serial = 1, .signature = "a{oa{sa{sv}}}", .data = w.buf[0..w.len], .body_start = 0 });
    try std.testing.expect(s.on);
    try std.testing.expectEqualStrings("desk", s.name);
    try std.testing.expectEqual(1, s.devices.len);
    try std.testing.expectEqual(80, s.devices[0].battery);
    try std.testing.expect(s.devices[0].paired and !s.devices[0].connected);
    const t = show(r, "hci0", s);
    try std.testing.expectEqualStrings("Headset", t[1].name);
}
