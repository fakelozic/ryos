//! What is plugged into the graphics card, and how it is driven right now.

const std = @import("std");
const zui = @import("zui");
const things = @import("things.zig");
const edid = @import("edid.zig");
const sys = zui.os.sys;
const linux = std.os.linux;
const Readings = things.Readings;
const Thing = things.Thing;

pub fn read(r: Readings) []const Thing {
    var out: std.ArrayList(Thing) = .empty;
    const makers = r.text("/usr/share/hwdata/pnp.ids", .{}) orelse "";
    for (r.names("/sys/class/drm", .{})) |plug| {
        const card, const end = std.mem.cutScalar(u8, plug, '-') orelse continue;
        if (!std.mem.eql(u8, r.line("/sys/class/drm/{s}/status", .{plug}) orelse "", "connected")) continue;
        var f: things.Facts = .{ .r = r };
        const d = edid.read(r.text("/sys/class/drm/{s}/edid", .{plug}) orelse "") orelse edid.Display{};
        const m = if (r.number(u32, "/sys/class/drm/{s}/connector_id", .{plug})) |id| modeNow(r, card, id) else null;
        const inside = std.mem.startsWith(u8, end, "eDP") or std.mem.startsWith(u8, end, "LVDS") or std.mem.startsWith(u8, end, "DSI");
        const maker = makerOf(makers, &d.maker);
        const inches = d.inches();
        const wide: u32 = if (m) |x| x.hdisplay else d.wide;
        const high: u32 = if (m) |x| x.vdisplay else d.high;
        const bits = if (d.bits > 0) r.say(", {d} bit", .{d.bits}) else "";
        f.brief("Picture", if (wide == 0) null else r.say("{d} × {d}{s}{s}, {s}", .{ wide, high, if (m) |x| r.say(" at {d:.0} Hz", .{x.hz()}) else "", bits, if (d.hdr) "can do HDR" else "no HDR" }));
        if (m != null and d.wide > 0 and (d.wide != wide or d.high != high)) f.add("Made for", r.say("{d} × {d}", .{ d.wide, d.high }));
        f.add("Most pictures a second", most(r, card, r.number(u32, "/sys/class/drm/{s}/connector_id", .{plug})));
        if (d.between[1] > 0) f.add("It can show", r.say("{d} to {d} pictures a second", .{ d.between[0], d.between[1] }));
        if (inches > 1) {
            f.add("Size", r.say("{d:.1} inches", .{inches}));
            if (d.wide > 0 and d.exact[0] > 0) f.add("Sharpness", r.say("{d:.0} dots an inch", .{@as(f32, @floatFromInt(d.wide)) * 25.4 / @as(f32, @floatFromInt(d.exact[0]))}));
        }
        f.add("Made by", maker);
        if (d.year > 1990) f.add("Made in", r.say("{d}", .{d.year}));
        f.add("Plug", end);
        f.private("Serial number", d.serial);
        const name = if (d.name.len > 0) d.name else if (inside) "Built-in display" else maker orelse "Display";
        out.append(r.a, .{ .name = name, .sign = .desktop, .right = if (inside) "Built in" else "", .facts = f.list.items }) catch break;
    }
    return out.items;
}
/// "GSM\tLG Electronics"
fn makerOf(list: []const u8, id: []const u8) ?[]const u8 {
    for ([_][2][]const u8{ .{ "GSM", "LG" }, .{ "SAM", "Samsung" }, .{ "DEL", "Dell" }, .{ "AUS", "ASUS" }, .{ "ACR", "Acer" }, .{ "BNQ", "BenQ" }, .{ "HPN", "HP" }, .{ "LEN", "Lenovo" }, .{ "AOC", "AOC" }, .{ "MSI", "MSI" } }) |x| if (std.mem.eql(u8, x[0], id)) return x[1];
    var lines = std.mem.tokenizeScalar(u8, list, '\n');
    while (lines.next()) |l| if (std.mem.startsWith(u8, l, id) and l.len > 4) return std.mem.trim(u8, l[3..], " \t\r");
    return null;
}

// ── what the card sends it now ───────────────────────────────────────────────────────────────
// The numbers and structs are the kernel's (drm_mode.h), as in ryo-cage/src/drm.zig, which is checked against its headers.

const Mode = extern struct {
    clock: u32,
    hdisplay: u16,
    hsync: [2]u16,
    htotal: u16,
    hskew: u16,
    vdisplay: u16,
    vsync: [2]u16,
    vtotal: u16,
    vscan: u16,
    vrefresh: u32,
    flags: u32,
    type: u32,
    name: [32]u8,

    fn hz(m: *const Mode) f32 {
        const total = @as(u64, m.htotal) * m.vtotal * @max(1, m.vscan);
        if (total == 0) return @floatFromInt(m.vrefresh);
        return @floatCast(@as(f64, @floatFromInt(m.clock)) * 1000 / @as(f64, @floatFromInt(total)));
    }
};
const Connector = extern struct { encoders: u64 = 0, modes: u64 = 0, props: u64 = 0, prop_values: u64 = 0, count_modes: u32 = 0, count_props: u32 = 0, count_encoders: u32 = 0, encoder_id: u32 = 0, connector_id: u32, connector_type: u32 = 0, connector_type_id: u32 = 0, connection: u32 = 0, mm_width: u32 = 0, mm_height: u32 = 0, subpixel: u32 = 0, pad: u32 = 0 };
const Encoder = extern struct { encoder_id: u32, encoder_type: u32 = 0, crtc_id: u32 = 0, possible_crtcs: u32 = 0, possible_clones: u32 = 0 };
const Crtc = extern struct { connectors: u64 = 0, count: u32 = 0, crtc_id: u32, fb_id: u32 = 0, x: u32 = 0, y: u32 = 0, gamma_size: u32 = 0, mode_valid: u32 = 0, mode: Mode = undefined };

fn ask(fd: sys.fd_t, comptime nr: u8, arg: anytype) bool {
    while (true) switch (linux.errno(linux.ioctl(fd, linux.IOCTL.IOWR('d', nr, @TypeOf(arg.*)), @intFromPtr(arg)))) {
        .SUCCESS => return true,
        .INTR, .AGAIN => {},
        else => return false,
    };
}
fn open(r: Readings, card: []const u8) ?sys.fd_t {
    // In a test there is none, and the real one isn't asked.
    if (r.root.len > 0) return null;
    const p = sys.Path.from(r.say("/dev/dri/{s}", .{card})) catch return null;
    return sys.open(p.z(), .{ .ACCMODE = .RDWR, .CLOEXEC = true, .NONBLOCK = true }, 0) catch null;
}
fn modeNow(r: Readings, card: []const u8, connector: u32) ?Mode {
    const fd = open(r, card) orelse return null;
    defer sys.close(fd);
    // It has room for none of its modes, but says there is some: with no room it would look at the plug anew, which takes long.
    var one: Mode = undefined;
    var c: Connector = .{ .connector_id = connector, .modes = @intFromPtr(&one), .count_modes = 1 };
    if (!ask(fd, 0xa7, &c) or c.encoder_id == 0) return null;
    var e: Encoder = .{ .encoder_id = c.encoder_id };
    if (!ask(fd, 0xa6, &e) or e.crtc_id == 0) return null;
    var k: Crtc = .{ .crtc_id = e.crtc_id };
    return if (ask(fd, 0xa1, &k) and k.mode_valid != 0) k.mode else null;
}
/// "144 Hz, at 2560 × 1440": how fast it can be at its full size.
fn most(r: Readings, card: []const u8, connector: ?u32) ?[]const u8 {
    const fd = open(r, card) orelse return null;
    defer sys.close(fd);
    var modes: [256]Mode = undefined;
    var c: Connector = .{ .connector_id = connector orelse return null, .modes = @intFromPtr(&modes), .count_modes = modes.len };
    if (!ask(fd, 0xa7, &c) or c.count_modes == 0 or c.count_modes > modes.len) return null;
    var best = modes[0];
    for (modes[1..c.count_modes]) |m| {
        const a = @as(u32, m.hdisplay) * m.vdisplay;
        const b = @as(u32, best.hdisplay) * best.vdisplay;
        if (a > b or (a == b and m.hz() > best.hz())) best = m;
    }
    return r.say("{d:.0}, at {d} × {d}", .{ best.hz(), best.hdisplay, best.vdisplay });
}

test "the kernel's sizes" {
    try std.testing.expectEqual(68, @sizeOf(Mode));
    try std.testing.expectEqual(80, @sizeOf(Connector));
    try std.testing.expectEqual(20, @sizeOf(Encoder));
    try std.testing.expectEqual(104, @sizeOf(Crtc));
}
