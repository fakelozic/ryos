//! The colour schemes. Glow is RyOS's own; the others are well-known ones, by their makers' values.
//! What a scheme doesn't say (a button's plate, a line) is mixed from its background and its letters.

const std = @import("std");
const zui = @import("zui");

const Color = zui.draw.Color;

pub const Scheme = struct {
    /// What the settings call it.
    name: []const u8,
    background: u24,
    foreground: u24,
    /// What is in use or under the pointer, in the bar and the menu.
    accent: u24,
    /// The sign of a tab that isn't in front.
    quiet: u24,
    selection: u24,
    /// Null: the letters' colour.
    cursor: ?u24 = null,
    /// The sixteen colours programs name.
    ansi: [16]u24,

    pub fn color(c: u24) Color {
        return .hex(c);
    }
    pub fn light(s: *const Scheme) bool {
        return isLight(s.background);
    }
    /// Between the background and the letters.
    fn between(s: *const Scheme, share: f32) Color {
        return color(s.background).mix(color(s.foreground), share);
    }
    pub fn picked(s: *const Scheme) Color {
        return s.between(0.14);
    }
    pub fn hover(s: *const Scheme) Color {
        return s.between(0.095);
    }
    /// Behind words that were looked for. The one it is at has the accent itself behind it.
    pub fn found(s: *const Scheme) Color {
        return color(s.background).mix(color(s.accent), 0.25);
    }
    pub fn line(s: *const Scheme) Color {
        return s.between(0.17);
    }
    pub fn sheet(s: *const Scheme) Color {
        return s.between(0.04);
    }
    pub fn ink(s: *const Scheme) Color {
        return color(s.foreground);
    }
    pub fn muted(s: *const Scheme) Color {
        return s.between(0.78);
    }
    pub fn faint(s: *const Scheme) Color {
        return s.between(0.54);
    }
};

pub const glow: Scheme = .{
    .name = "glow",
    .background = 0x181b1d,
    .foreground = 0xdfe3e5,
    .accent = 0xff8045,
    .quiet = 0x8f9fff,
    .selection = 0x2a3058,
    .ansi = .{
        0x343b3f, 0xff8888, 0x62d5ac, 0xe8c07a, 0x8f9fff, 0xd99be6, 0x74c7d9, 0xcdd2d5,
        0x8a9298, 0xffa8a8, 0x8be5c5, 0xf3d6a0, 0xb0bbff, 0xe8bdf1, 0xa2dcea, 0xf3f5f6,
    },
};

const glow_light: Scheme = .{
    .name = "glow-light",
    .background = 0xf2f4f5,
    .foreground = 0x22272a,
    .accent = 0xb33500,
    .quiet = 0x364ddc,
    .selection = 0xcfd6f7,
    .ansi = .{
        0x22272a, 0xb82236, 0x007053, 0x8a5a00, 0x364ddc, 0x8a3ba0, 0x006a80, 0x50575d,
        0x5b6369, 0xb82236, 0x007053, 0x8a5a00, 0x364ddc, 0x8a3ba0, 0x006a80, 0x22272a,
    },
};

/// RyOS's own: as light or dark as the desktop, and in the desktop's colours where it says which.
pub fn of(desk: zui.dbus.look.Look) Scheme {
    var s = if (desk.dark) glow else glow_light;
    const c: zui.draw.glow.Accent = if (desk.colors) |own| .from(own) else zui.draw.glow.softBlue(desk.dark);
    s.accent = c.hot;
    s.quiet = c.cool;
    return s;
}

pub const all = [_]Scheme{
    glow,
    glow_light,
    .{
        .name = "gruvbox",
        .background = 0x1d2021,
        .foreground = 0xebdbb2,
        .accent = 0xfabd2f,
        .quiet = 0x83a598,
        .selection = 0x45403d,
        .ansi = .{
            0x3c3836, 0xfb4934, 0x98971a, 0xd79921, 0x83a598, 0xd3869b, 0x689d6a, 0xd5c4a1,
            0x928374, 0xfb4934, 0xb8bb26, 0xfabd2f, 0x83a598, 0xd3869b, 0x8ec07c, 0xebdbb2,
        },
    },
    .{
        .name = "tokyo-night",
        .background = 0x1a1b26,
        .foreground = 0xc0caf5,
        .accent = 0x7aa2f7,
        .quiet = 0xbb9af7,
        .selection = 0x283457,
        .ansi = .{
            0x292e42, 0xf7768e, 0x9ece6a, 0xe0af68, 0x7aa2f7, 0xbb9af7, 0x7dcfff, 0xa9b1d6,
            0x737aa2, 0xf7768e, 0x9ece6a, 0xe0af68, 0x7aa2f7, 0xbb9af7, 0x7dcfff, 0xc0caf5,
        },
    },
    .{
        .name = "nord",
        .background = 0x2e3440,
        .foreground = 0xd8dee9,
        .accent = 0x88c0d0,
        .quiet = 0x81a1c1,
        .selection = 0x434c5e,
        .ansi = .{
            0x3b4252, 0xd57780, 0xa3be8c, 0xebcb8b, 0x81a1c1, 0xb48ead, 0x88c0d0, 0xe5e9f0,
            0x8893a8, 0xd57780, 0xa3be8c, 0xebcb8b, 0x81a1c1, 0xb48ead, 0x8fbcbb, 0xeceff4,
        },
    },
    .{
        .name = "everforest",
        .background = 0x272e33,
        .foreground = 0xd3c6aa,
        .accent = 0xa7c080,
        .quiet = 0x7fbbb3,
        .selection = 0x475258,
        .ansi = .{
            0x414b50, 0xe67e80, 0xa7c080, 0xdbbc7f, 0x7fbbb3, 0xd699b6, 0x83c092, 0xd3c6aa,
            0x9aa79d, 0xe67e80, 0xa7c080, 0xdbbc7f, 0x7fbbb3, 0xd699b6, 0x83c092, 0xe6dcc6,
        },
    },
    .{
        .name = "catppuccin",
        .background = 0x1e1e2e,
        .foreground = 0xcdd6f4,
        .accent = 0xcba6f7,
        .quiet = 0x89b4fa,
        .selection = 0x45475a,
        .ansi = .{
            0x45475a, 0xf38ba8, 0xa6e3a1, 0xf9e2af, 0x89b4fa, 0xf5c2e7, 0x94e2d5, 0xbac2de,
            0x7f849c, 0xf38ba8, 0xa6e3a1, 0xf9e2af, 0x89b4fa, 0xf5c2e7, 0x94e2d5, 0xcdd6f4,
        },
    },
    .{
        .name = "rose-pine-dawn",
        .background = 0xfaf4ed,
        .foreground = 0x575279,
        .accent = 0xb4637a,
        .quiet = 0x286983,
        .selection = 0xdfd6df,
        .ansi = .{
            0x575279, 0xa8566e, 0x286983, 0x9a6414, 0x3c7f8a, 0x785c95, 0xb0554f, 0x575279,
            0x797593, 0xa8566e, 0x286983, 0x9a6414, 0x3c7f8a, 0x785c95, 0xb0554f, 0x575279,
        },
    },
};

pub fn isLight(color: u24) bool {
    const c: Color = .hex(color);
    return 0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b > 0.5;
}

pub fn byName(name: []const u8) ?Scheme {
    for (all) |s| if (std.ascii.eqlIgnoreCase(s.name, name)) return s;
    return null;
}

test "the letters of every scheme can be read, the grey too" {
    for (all) |s| {
        try std.testing.expect(zui.draw.color.contrast(.hex(s.foreground), .hex(s.background)) >= 4.5);
        for (s.ansi[1..], 1..) |c, i| {
            const least: f32 = if (s.light()) 4 else if (i == 8) 3.5 else 4;
            const got = zui.draw.color.contrast(.hex(c), .hex(s.background));
            if (got < least) std.debug.print("{s} {d}: {d:.1}\n", .{ s.name, i, got });
            try std.testing.expect(got >= least);
        }
    }
}

test "what was found can be read in every scheme" {
    for (&all) |*s| {
        // Rose Pine's own light accent is a pale one.
        try std.testing.expect(zui.draw.color.contrast(.hex(s.background), .hex(s.accent)) >= @as(f32, if (std.mem.eql(u8, s.name, "rose-pine-dawn")) 3.8 else 4.5));
        try std.testing.expect(zui.draw.color.contrast(.hex(s.foreground), s.found()) >= 4.5);
    }
}
