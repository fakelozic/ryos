//! The monitors Hyprland knows and the modes each one offers (`hyprctl -j monitors all`),
//! for Settings > Display. Choosing one is a `display = ...` line in ~/.config/ryos/settings
//! (src/settings.zig); `ryos shell` turns it into hl.monitor.

const std = @import("std");
const hypr = @import("hypr.zig");
const settings = @import("settings.zig");

/// A monitor, as `j/monitors all` lists it (only what Settings uses).
pub const Monitor = struct {
    name: []const u8 = "",
    description: []const u8 = "",
    width: i64 = 0,
    height: i64 = 0,
    refreshRate: f64 = 0,
    scale: f64 = 1,
    disabled: bool = false,
    /// "1920x1080@60.00Hz", biggest first, as the kernel lists them.
    availableModes: []const []const u8 = &.{},

    /// Its scale in hundredths, as Settings stores it.
    pub fn scalePct(m: *const Monitor) u16 {
        const pct: i64 = @intFromFloat(@round(m.scale * 100));
        return @intCast(std.math.clamp(pct, settings.scale_min, settings.scale_max));
    }
};

/// Hyprland's monitors, parsed into `arena`; outputs with a name that can't be saved and
/// modes that can't be set are left out. Null if Hyprland didn't answer.
pub fn list(arena: std.mem.Allocator) ?[]Monitor {
    const buf = arena.alloc(u8, 256 * 1024) catch return null;
    const text = hypr.request("j/monitors all", buf) orelse return null;
    if (text.len == buf.len) return null;
    return parse(arena, text);
}

pub fn parse(arena: std.mem.Allocator, text: []const u8) ?[]Monitor {
    const all = std.json.parseFromSliceLeaky([]Monitor, arena, text, .{ .ignore_unknown_fields = true, .allocate = .alloc_always }) catch return null;
    var n: usize = 0;
    for (all) |m| {
        if (!settings.validOutput(m.name)) continue;
        var modes: std.ArrayList([]const u8) = .empty;
        for (m.availableModes) |raw| {
            const setting = modeSetting(raw) orelse continue;
            for (modes.items) |seen| {
                if (std.mem.eql(u8, seen, setting)) break;
            } else modes.append(arena, setting) catch return null;
        }
        var kept = m;
        kept.availableModes = modes.items;
        all[n] = kept;
        n += 1;
    }
    return all[0..n];
}

/// "1920x1080@60.00Hz" -> "1920x1080@60.00", what hl.monitor's `mode` takes. Null if it
/// isn't a mode (a slice of `raw`).
pub fn modeSetting(raw: []const u8) ?[]const u8 {
    const text = std.mem.cutSuffix(u8, raw, "Hz") orelse raw;
    if (std.mem.eql(u8, text, "preferred") or !settings.validMode(text)) return null;
    return text;
}

pub const Mode = struct {
    w: u32,
    h: u32,
    /// Hundredths of a hertz; 0 when the mode names none.
    hz: u32 = 0,

    /// "1920x1080@59.94" (or with "Hz") -> 1920, 1080, 5994.
    pub fn parse(text: []const u8) ?Mode {
        const setting = modeSetting(text) orelse return null;
        const dims, const hertz = std.mem.cutScalar(u8, setting, '@') orelse .{ setting, null };
        const w, const h = std.mem.cutScalar(u8, dims, 'x') orelse return null;
        var m: Mode = .{
            .w = std.fmt.parseInt(u32, w, 10) catch return null,
            .h = std.fmt.parseInt(u32, h, 10) catch return null,
        };
        if (hertz) |r| {
            const f = std.fmt.parseFloat(f64, r) catch return null;
            m.hz = @intFromFloat(@round(f * 100));
        }
        return m;
    }

    /// "1920 × 1080".
    pub fn size(m: Mode, buf: []u8) []const u8 {
        return std.fmt.bufPrint(buf, "{d} × {d}", .{ m.w, m.h }) catch "";
    }

    /// "60 Hz", "59.94 Hz", "" when the mode names no rate.
    pub fn rate(m: Mode, buf: []u8) []const u8 {
        if (m.hz == 0) return "";
        if (m.hz % 100 == 0) return std.fmt.bufPrint(buf, "{d} Hz", .{m.hz / 100}) catch "";
        return std.fmt.bufPrint(buf, "{d}.{d:0>2} Hz", .{ m.hz / 100, m.hz % 100 }) catch "";
    }
};

/// The chosen mode for `m` if it is one of the listed ones: its index. Null when the choice is
/// "preferred", there is none, or the monitor no longer offers it.
pub fn chosenIndex(m: *const Monitor, s: *const settings.Settings) ?usize {
    const d = s.display(m.name) orelse return null;
    if (d.isPreferred()) return null;
    for (m.availableModes, 0..) |mode, i| if (std.mem.eql(u8, mode, d.mode())) return i;
    return null;
}

/// The settings with `mode_index`'s mode (null: the monitor's preferred one) chosen for `m`.
/// The scale stays: the chosen one, else what the monitor runs at now.
pub fn withMode(s: settings.Settings, m: *const Monitor, mode_index: ?usize) settings.Settings {
    const mode = if (mode_index) |i| (if (i < m.availableModes.len) m.availableModes[i] else return s) else "preferred";
    const scale = if (s.display(m.name)) |d| d.scale else m.scalePct();
    var next = s;
    next.setDisplay(settings.Display.init(m.name, mode, scale) orelse return s);
    return next;
}

/// The settings with scale `pct` chosen for `m`. The mode stays: the chosen one, else the
/// monitor's preferred one (what config/hypr/hyprland.lua gives it).
pub fn withScale(s: settings.Settings, m: *const Monitor, pct: u16) settings.Settings {
    var mode_buf: [settings.Display.max_mode]u8 = undefined;
    const mode = if (s.display(m.name)) |d| blk: {
        const text = d.mode();
        @memcpy(mode_buf[0..text.len], text);
        break :blk mode_buf[0..text.len];
    } else "preferred";
    var next = s;
    next.setDisplay(settings.Display.init(m.name, mode, pct) orelse return s);
    return next;
}

const sample =
    \\[{
    \\    "id": 0,
    \\    "name": "Virtual-1",
    \\    "description": "Red Hat Inc. QEMU Monitor",
    \\    "width": 1280,
    \\    "height": 800,
    \\    "refreshRate": 74.99400,
    \\    "scale": 1,
    \\    "disabled": false,
    \\    "availableModes": ["1280x800@74.99Hz","3840x2160@60.00Hz","3840x2160@59.94Hz","1920x1080@60.00Hz","1920x1080@60.00Hz","weird","640x480@59.94Hz"],
    \\    "reserved": [0, 0, 0, 52]
    \\},{
    \\    "name": "bad\"name",
    \\    "availableModes": []
    \\},{
    \\    "name": "HDMI-A-1",
    \\    "description": "",
    \\    "width": 2560,
    \\    "height": 1440,
    \\    "refreshRate": 143.97,
    \\    "scale": 1.33333,
    \\    "disabled": true,
    \\    "availableModes": []
    \\}]
;

test "monitors: names that can't be saved and modes that can't be set are left out" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const mons = parse(arena.allocator(), sample).?;
    try std.testing.expectEqual(@as(usize, 2), mons.len);
    try std.testing.expectEqualStrings("Virtual-1", mons[0].name);
    try std.testing.expectEqualStrings("Red Hat Inc. QEMU Monitor", mons[0].description);
    try std.testing.expectEqual(@as(i64, 1280), mons[0].width);
    // "Hz" cut off, the duplicate and "weird" dropped, the order kept.
    const want = [_][]const u8{ "1280x800@74.99", "3840x2160@60.00", "3840x2160@59.94", "1920x1080@60.00", "640x480@59.94" };
    try std.testing.expectEqual(want.len, mons[0].availableModes.len);
    for (want, mons[0].availableModes) |a, b| try std.testing.expectEqualStrings(a, b);
    try std.testing.expect(mons[1].disabled);
    try std.testing.expectEqual(@as(u16, 133), mons[1].scalePct());
    try std.testing.expect(parse(arena.allocator(), "not json") == null);
}

test "modes read as size and rate" {
    var buf: [32]u8 = undefined;
    const m = Mode.parse("1920x1080@59.94Hz").?;
    try std.testing.expectEqual(Mode{ .w = 1920, .h = 1080, .hz = 5994 }, m);
    try std.testing.expectEqualStrings("1920 × 1080", m.size(&buf));
    try std.testing.expectEqualStrings("59.94 Hz", m.rate(&buf));
    try std.testing.expectEqualStrings("60 Hz", (Mode.parse("1920x1080@60.00").?).rate(&buf));
    try std.testing.expectEqualStrings("", (Mode.parse("1920x1080").?).rate(&buf));
    try std.testing.expect(Mode.parse("preferred") == null);
    try std.testing.expect(Mode.parse("1920x1080@60.00Hz\"") == null);
}

test "choosing a mode or a scale keeps the other half of the choice" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const mons = parse(arena.allocator(), sample).?;
    const virt = &mons[0];
    var s: settings.Settings = .{};
    try std.testing.expect(chosenIndex(virt, &s) == null);
    // A mode first: the scale is the one the monitor has now.
    s = withMode(s, virt, 3);
    try std.testing.expectEqualStrings("1920x1080@60.00", s.display("Virtual-1").?.mode());
    try std.testing.expectEqual(@as(u16, 100), s.display("Virtual-1").?.scale);
    try std.testing.expectEqual(@as(?usize, 3), chosenIndex(virt, &s));
    // Then a scale: the mode stays.
    s = withScale(s, virt, 150);
    try std.testing.expectEqualStrings("1920x1080@60.00", s.display("Virtual-1").?.mode());
    try std.testing.expectEqual(@as(u16, 150), s.display("Virtual-1").?.scale);
    // Automatic: preferred, scale kept, no mode marked.
    s = withMode(s, virt, null);
    try std.testing.expect(s.display("Virtual-1").?.isPreferred());
    try std.testing.expectEqual(@as(u16, 150), s.display("Virtual-1").?.scale);
    try std.testing.expect(chosenIndex(virt, &s) == null);
    // A scale on a monitor with no choice yet: its preferred mode.
    s = withScale(s, &mons[1], 200);
    try std.testing.expect(s.display("HDMI-A-1").?.isPreferred());
    // An index past the list changes nothing.
    try std.testing.expect(withMode(s, virt, 99).eql(s));
    // A saved mode the monitor no longer offers: none is marked.
    var gone: settings.Settings = .{};
    gone.setDisplay(settings.Display.init("Virtual-1", "800x600@60.00", 100).?);
    try std.testing.expect(chosenIndex(virt, &gone) == null);
}
