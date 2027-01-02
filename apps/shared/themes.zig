//! The colour themes of our apps, each in a file of its own in `themes/`: a new one is a new file and a line in `all`. Text
//! Editor and Ghost Kitty have them today, and any app that wants them takes them from here. An app makes its own
//! of what it finds (Folio's `view/theme.zig`, Ghost Kitty's `theme.zig`).
//!
//! The well-known ones have their makers' colours. Glow is ours and comes from zui, where the look of all our apps is.

const std = @import("std");
const zui = @import("zui");
const glow = zui.draw.glow;

pub const Theme = struct {
    /// What a settings file calls it.
    id: []const u8,
    /// What a list calls it.
    name: []const u8,
    /// What an older version of an app called it. Files with that in them still count.
    also: []const []const u8 = &.{},
    light: bool = false,
    /// It has Glow's light in it, where an app draws that.
    glow: bool = false,

    /// Behind what is read.
    bg: u24,
    /// Behind lists beside it, menus and dialogs.
    side: u24,
    /// The window behind everything: its bar.
    strip: u24,
    /// Lines between things.
    line: u24,
    text: u24,
    muted: u24,
    dim: u24,
    amber: u24,
    gold: u24,
    blue: u24,
    pink: u24,
    green: u24,
    red: u24,
    aqua: u24,
    /// Behind what is selected.
    sel: u24,
    /// Behind the line one is in.
    current: u24,
    /// Behind what is picked, and behind what the pointer is over: clearly there on `strip`, and less than `picked`.
    picked: u24,
    hover: u24,
    /// The colour that leads, and letters on it.
    accent: u24,
    on: u24,
    /// An editor's badge, and the block cursor before it is blended. `badge`: one colour in every mode.
    mode: u24,
    cursor: u24,
    badge: ?u24 = null,
    /// The sixteen colours programs in a terminal name.
    ansi: [16]u24,
};

/// In the order of every list.
pub const all = [_]Theme{
    @import("themes/gruvbox.zon"),
    @import("themes/tokyo-night.zon"),
    @import("themes/nord.zon"),
    @import("themes/everforest.zon"),
    @import("themes/catppuccin-mocha.zon"),
    @import("themes/rose-pine-dawn.zon"),
    glow_dark,
    glow_light,
};

/// The one called `word`: by its id, its name or an older name of it.
pub fn indexOf(word: []const u8) ?u8 {
    const same = std.ascii.eqlIgnoreCase;
    for (&all, 0..) |*t, i| {
        if (same(t.id, word) or same(t.name, word)) return @intCast(i);
        for (t.also) |old| if (same(old, word)) return @intCast(i);
    }
    return null;
}

fn n(c: zui.draw.Color) u24 {
    return @truncate(c.pixel());
}

/// Glow: blue and one orange on a blue-grey night.
const glow_dark: Theme = .{
    .id = "glow",
    .name = "Glow",
    .glow = true,
    .bg = n(glow.dark.bg),
    .side = n(glow.dark.pop),
    .strip = 0x1d2123,
    .line = n(glow.dark.hair),
    .text = 0xdfe3e5,
    .muted = 0xb5bcc1,
    .dim = 0x858d93,
    .amber = n(glow.dark.hot),
    .gold = 0xffb38a,
    .blue = n(glow.dark.cool),
    .pink = 0xff7ab8,
    .green = n(glow.dark.good),
    .red = n(glow.dark.bad),
    .aqua = 0xa9b6ff,
    .sel = 0x2a3058,
    .current = 0x202427,
    .picked = 0x343b3f,
    .hover = 0x2b3033,
    .accent = n(glow.dark.hot),
    .on = n(glow.dark.hot_ink),
    .mode = n(glow.dark.hot),
    .cursor = n(glow.dark.ink),
    .ansi = .{
        0x343b3f, 0xff8888, 0x62d5ac, 0xe8c07a, 0x8f9fff, 0xd99be6, 0x74c7d9, 0xcdd2d5,
        0x8a9298, 0xffa8a8, 0x8be5c5, 0xf3d6a0, 0xb0bbff, 0xe8bdf1, 0xa2dcea, 0xf3f5f6,
    },
};

/// Glow on a pale day.
const glow_light: Theme = .{
    .id = "glow-light",
    .name = "Glow Light",
    .light = true,
    .glow = true,
    .bg = n(glow.light.bg),
    .side = n(glow.light.pop),
    .strip = 0xe9eced,
    .line = n(glow.light.track),
    .text = 0x22272a,
    .muted = n(glow.light.sub),
    .dim = 0x788087,
    .amber = 0xb93c0c,
    .gold = 0x9a4a12,
    .blue = n(glow.light.cool),
    .pink = 0xb3186a,
    .green = n(glow.light.good),
    .red = n(glow.light.bad),
    .aqua = 0x4353b8,
    .sel = 0xccd4f7,
    .current = 0xe6e9eb,
    .picked = 0xc3cace,
    .hover = 0xd3d8db,
    .accent = 0xb93c0c,
    .on = n(glow.light.hot_ink),
    .mode = 0xb93c0c,
    .cursor = 0x353b3f,
    .ansi = .{
        0x22272a, 0xb82236, 0x007053, 0x8a5a00, 0x364ddc, 0x8a3ba0, 0x006a80, 0x50575d,
        0x5b6369, 0xb82236, 0x007053, 0x8a5a00, 0x364ddc, 0x8a3ba0, 0x006a80, 0x22272a,
    },
};

test "every theme is found by each of its names, and no two share one" {
    for (&all, 0..) |*t, i| {
        try std.testing.expectEqual(i, indexOf(t.id).?);
        try std.testing.expectEqual(i, indexOf(t.name).?);
        for (t.also) |old| try std.testing.expectEqual(i, indexOf(old).?);
        try std.testing.expectEqual(t.light, zui.draw.color.contrast(.hex(t.bg), .white) < zui.draw.color.contrast(.hex(t.bg), .black));
    }
    // As older versions of Text Editor and Ghost Kitty wrote them.
    for ([_][]const u8{ "gruvbox", "night", "nord", "forest", "mocha", "dawn", "glow", "glow-light", "tokyo-night", "everforest", "catppuccin", "rose-pine-dawn" }) |old| try std.testing.expect(indexOf(old) != null);
    try std.testing.expectEqual(null, indexOf("solarized"));
}

test "what is read can be read in every theme, a terminal's sixteen colours too" {
    const far = zui.draw.color.contrast;
    for (&all) |*t| {
        errdefer std.debug.print("{s}\n", .{t.id});
        try std.testing.expect(far(.hex(t.text), .hex(t.bg)) >= 4.5);
        try std.testing.expect(far(.hex(t.text), .hex(t.sel)) >= 4.5);
        for (t.ansi[1..], 1..) |c, i| try std.testing.expect(far(.hex(c), .hex(t.bg)) >= @as(f32, if (i == 8 and !t.light) 3.5 else 4));
    }
}
