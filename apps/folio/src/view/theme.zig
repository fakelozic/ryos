//! The six colour schemes of design/write.html, copied once into typed tokens, and Glow, dark and light, the
//! look of our other apps (`zui.draw.glow`). The names are the reference's CSS variables (`--bg`, `--strip`,
//! ...). `Alt T` and the theme list choose among them. Until somebody chooses one it is Glow, dark or light as the
//! desktop is (`glowOf`); one that was chosen stays as it is.
//!
//! The reference builds each scheme from the base `#app` values plus the scheme's own block, so a
//! scheme that leaves a variable out keeps the base one (Tokyo Night keeps Gruvbox's `--on`).

const std = @import("std");
const zui = @import("zui");

const Color = zui.draw.Color;
const Tone = @import("../markdown/source.zig").Tone;

pub const Theme = struct {
    /// The reference's `data-scheme` id.
    id: []const u8,
    /// What the theme menu calls it.
    name: []const u8,
    /// The editor's background.
    bg: Color,
    /// The sidebar, dialogs and the `:` line.
    side: Color,
    /// The window behind everything: the top bar and the status bar.
    strip: Color,
    /// Rules and borders.
    line: Color,
    text: Color,
    muted: Color,
    dim: Color,
    amber: Color,
    gold: Color,
    blue: Color,
    pink: Color,
    green: Color,
    red: Color,
    aqua: Color,
    /// A selection.
    sel: Color,
    /// The active line.
    current: Color,
    /// The tab in front, and a button of the bar under the pointer. The scheme's `current` where that is
    /// clear enough on `strip`, else a mix of `strip` and `text` that is (the test below).
    picked: Color,
    /// A tab or a file under the pointer: clearly there, and less than `picked`.
    hover: Color,
    accent: Color,
    /// Text on the mode badge.
    on: Color,
    /// The mode badge in Normal mode.
    mode: Color,
    /// The block cursor's colour before blending (`.cm-fat-cursor .CodeMirror-cursor`).
    cursor: Color,
    /// The badge's fill in every mode, when the scheme fixes it (Rosé Pine Dawn).
    badge: ?Color = null,
    /// A light scheme.
    light: bool = false,
    /// With Glow's light at the foot of the files.
    glow: bool = false,

    /// The block cursor as the reference draws it: `cursor` at 82% opacity, blended with
    /// `mix-blend-mode: difference` over `under`. Each channel is 0.82·|under − cursor| + 0.18·under.
    pub fn blockOver(t: *const Theme, under: Color) Color {
        const k = 0.82;
        return .{
            .r = k * @abs(under.r - t.cursor.r) + (1 - k) * under.r,
            .g = k * @abs(under.g - t.cursor.g) + (1 - k) * under.g,
            .b = k * @abs(under.b - t.cursor.b) + (1 - k) * under.b,
        };
    }

    /// The letter under the block cursor, `color` without it: as the reference's blend shows it where that can
    /// be read, else the clearer one of the scheme's own two. (The blend makes Rosé Pine Dawn's text as dark
    /// as its block, and Gruvbox's headings nearly as light.)
    pub fn letterUnder(t: *const Theme, color: Color) Color {
        const block = t.blockOver(t.current);
        const blended = t.blockOver(color);
        if (contrast(blended, block) >= readable) return blended;
        return if (contrast(t.bg, block) > contrast(t.text, block)) t.bg else t.text;
    }

    /// The colour of a part of Markdown.
    pub fn tone(t: *const Theme, which: Tone) Color {
        return switch (which) {
            inline else => |it| @field(t, @tagName(it)),
        };
    }

    /// The badge's fill (the reference's `--mode`; blue in Insert, pink in Visual).
    pub fn badgeFor(t: *const Theme, mode: enum { edit, insert, visual }) Color {
        if (t.badge) |b| return b;
        return switch (mode) {
            .edit => t.mode,
            .insert => t.blue,
            .visual => t.pink,
        };
    }

    /// The dialog's border: `color-mix(in srgb, var(--text) 16%, var(--bg))`.
    pub fn dialogBorder(t: *const Theme) Color {
        return t.bg.mix(t.text, 0.16);
    }
};

/// The least contrast a letter needs (WCAG 2, for large text and signs).
const readable = 3;

/// How far apart two colours are to the eye, from 1 to 21 (WCAG 2).
fn contrast(a: Color, b: Color) f32 {
    const x = lightness(a);
    const y = lightness(b);
    return (@max(x, y) + 0.05) / (@min(x, y) + 0.05);
}

fn lightness(c: Color) f32 {
    var sum: f32 = 0;
    for ([_]f32{ c.r, c.g, c.b }, [_]f32{ 0.2126, 0.7152, 0.0722 }) |v, share|
        sum += share * if (v <= 0.04045) v / 12.92 else std.math.pow(f32, (v + 0.055) / 1.055, 2.4);
    return sum;
}

fn hex(h: u24) Color {
    return .hex(h);
}

/// Gruvbox Hard, the reference's default: `#app` with the `gruvbox` block.
pub const gruvbox: Theme = .{
    .id = "gruvbox",
    .name = "Gruvbox Hard",
    .bg = hex(0x1d2021),
    .side = hex(0x191b1c),
    .strip = hex(0x161819),
    .line = hex(0x343535),
    .text = hex(0xebdbb2),
    .muted = hex(0xaf9f88),
    .dim = hex(0x827968),
    .amber = hex(0xfabd2f),
    .gold = hex(0xfe8019),
    .blue = hex(0x83a598),
    .pink = hex(0xd3869b),
    .green = hex(0xb8bb26),
    .red = hex(0xfb4934),
    .aqua = hex(0x8ec07c),
    .sel = hex(0x393832),
    .current = hex(0x292b2a),
    .picked = hex(0x33322e),
    .hover = hex(0x2b2c28),
    .accent = hex(0xfabd2f),
    .on = hex(0x1d2021),
    .mode = hex(0xb8bb26),
    .cursor = hex(0xebdbb2),
};

/// Tokyo Night (`night`). It keeps the base `--on`.
pub const night: Theme = .{
    .id = "night",
    .name = "Tokyo Night",
    .bg = hex(0x1a1b26),
    .side = hex(0x161722),
    .strip = hex(0x12131d),
    .line = hex(0x292e42),
    .text = hex(0xc0caf5),
    .muted = hex(0x9aa5ce),
    .dim = hex(0x606c93),
    .amber = hex(0xe0af68),
    .gold = hex(0xff9e64),
    .blue = hex(0x7dcfff),
    .pink = hex(0xbb9af7),
    .green = hex(0x9ece6a),
    .red = hex(0xf7768e),
    .aqua = hex(0x73daca),
    .sel = hex(0x283457),
    .current = hex(0x232538),
    .picked = hex(0x2b2e3c),
    .hover = hex(0x262835),
    .accent = hex(0x7aa2f7),
    .on = hex(0x1d2021),
    .mode = hex(0x7aa2f7),
    .cursor = hex(0xc0caf5),
};

pub const nord: Theme = .{
    .id = "nord",
    .name = "Nord",
    .bg = hex(0x2e3440),
    .side = hex(0x292f3a),
    .strip = hex(0x232933),
    .line = hex(0x464f62),
    .text = hex(0xe5e9f0),
    .muted = hex(0xbdc7d9),
    .dim = hex(0x8492a9),
    .amber = hex(0x88c0d0),
    .gold = hex(0xebcb8b),
    .blue = hex(0x89acd7),
    .pink = hex(0xb48ead),
    .green = hex(0xa3be8c),
    .red = hex(0xbf616a),
    .aqua = hex(0xa3be8c),
    .sel = hex(0x434c5e),
    .current = hex(0x3b4252),
    .picked = hex(0x3b4252),
    .hover = hex(0x343a44),
    .accent = hex(0x88c0d0),
    .on = hex(0x242933),
    .mode = hex(0x8fbcbb),
    .cursor = hex(0xe5e9f0),
};

/// Everforest (`forest`).
pub const forest: Theme = .{
    .id = "forest",
    .name = "Everforest",
    .bg = hex(0x272e33),
    .side = hex(0x22292d),
    .strip = hex(0x1e2529),
    .line = hex(0x414c50),
    .text = hex(0xd3c6aa),
    .muted = hex(0xafbaa9),
    .dim = hex(0x859289),
    .amber = hex(0xdbbc7f),
    .gold = hex(0xe69875),
    .blue = hex(0x83c092),
    .pink = hex(0xd699b6),
    .green = hex(0xa7c080),
    .red = hex(0xe67e80),
    .aqua = hex(0xa7c080),
    .sel = hex(0x475258),
    .current = hex(0x323c41),
    .picked = hex(0x323c41),
    .hover = hex(0x313636),
    .accent = hex(0xa7c080),
    .on = hex(0x232a2e),
    .mode = hex(0xa7c080),
    .cursor = hex(0xd3c6aa),
};

/// Catppuccin Mocha (`mocha`).
pub const mocha: Theme = .{
    .id = "mocha",
    .name = "Catppuccin Mocha",
    .bg = hex(0x1e1e2e),
    .side = hex(0x181825),
    .strip = hex(0x11111b),
    .line = hex(0x363649),
    .text = hex(0xcdd6f4),
    .muted = hex(0xa6adc8),
    .dim = hex(0x7f849c),
    .amber = hex(0xf5c2e7),
    .gold = hex(0xfab387),
    .blue = hex(0x89b4fa),
    .pink = hex(0xcba6f7),
    .green = hex(0xa6e3a1),
    .red = hex(0xf38ba8),
    .aqua = hex(0x94e2d5),
    .sel = hex(0x45475a),
    .current = hex(0x2b2b40),
    .picked = hex(0x2b2b40),
    .hover = hex(0x262733),
    .accent = hex(0xcba6f7),
    .on = hex(0x181825),
    .mode = hex(0xcba6f7),
    .cursor = hex(0xcdd6f4),
};

/// Rosé Pine Dawn (`dawn`), the light one. Its block cursor and its badge have their own colours.
pub const dawn: Theme = .{
    .id = "dawn",
    .name = "Rosé Pine Dawn",
    .bg = hex(0xfaf4ed),
    .side = hex(0xfffaf3),
    .strip = hex(0xf0e8e1),
    .line = hex(0xd7cec9),
    .text = hex(0x575279),
    .muted = hex(0x6e6a86),
    .dim = hex(0x8c8496),
    .amber = hex(0xb4637a),
    .gold = hex(0xa35527),
    .blue = hex(0x286983),
    .pink = hex(0x785c95),
    .green = hex(0x497569),
    .red = hex(0xb4637a),
    .aqua = hex(0x397875),
    .sel = hex(0xdfd6df),
    .current = hex(0xede4df),
    .picked = hex(0xcec7ca),
    .hover = hex(0xdcd4d3),
    .accent = hex(0x904365),
    .on = hex(0xfffaf3),
    .mode = hex(0x907aa9),
    .cursor = hex(0xa3977a),
    .badge = hex(0x725c8e),
    .light = true,
};

const glow = zui.draw.glow;

/// Glow: blue and one orange on a blue-grey night.
pub const glow_dark: Theme = .{
    .id = "glow",
    .name = "Glow",
    .bg = glow.dark.bg,
    .side = glow.dark.pop,
    .strip = hex(0x1d2123),
    .line = glow.dark.hair,
    .text = hex(0xdfe3e5),
    .muted = hex(0xb5bcc1),
    .dim = hex(0x858d93),
    .amber = glow.dark.hot,
    .gold = hex(0xffb38a),
    .blue = glow.dark.cool,
    .pink = hex(0xff7ab8),
    .green = glow.dark.good,
    .red = glow.dark.bad,
    .aqua = hex(0xa9b6ff),
    .sel = hex(0x2a3058),
    .current = hex(0x202427),
    .picked = hex(0x343b3f),
    .hover = hex(0x2b3033),
    .accent = glow.dark.hot,
    .on = glow.dark.hot_ink,
    .mode = glow.dark.hot,
    .cursor = glow.dark.ink,
    .glow = true,
};

/// Glow on a pale day.
pub const glow_light: Theme = .{
    .id = "glow-light",
    .name = "Glow Light",
    .bg = glow.light.bg,
    .side = glow.light.pop,
    .strip = hex(0xe9eced),
    .line = glow.light.track,
    .text = hex(0x22272a),
    .muted = glow.light.sub,
    .dim = hex(0x788087),
    .amber = hex(0xb93c0c),
    .gold = hex(0x9a4a12),
    .blue = glow.light.cool,
    .pink = hex(0xb3186a),
    .green = glow.light.good,
    .red = glow.light.bad,
    .aqua = hex(0x4353b8),
    .sel = hex(0xccd4f7),
    .current = hex(0xe6e9eb),
    .picked = hex(0xc3cace),
    .hover = hex(0xd3d8db),
    .accent = hex(0xb93c0c),
    .on = glow.light.hot_ink,
    .mode = hex(0xb93c0c),
    .cursor = hex(0x353b3f),
    .light = true,
    .glow = true,
};

/// Glow as the desktop looks now: its dark or light, and in RyOS its colours. What is only for telling Markdown's parts apart
/// and has no colour in RyOS stays, and the others are made from RyOS's two.
pub fn glowOf(look: zui.dbus.look.Look) Theme {
    var t = if (look.dark) glow_dark else glow_light;
    t.id = follows;
    const c: glow.Accent = if (look.colors) |own| .from(own) else glow.softBlue(look.dark);
    const hot = hex(c.hot);
    const cool = hex(c.cool);
    t.accent = hot;
    t.amber = hot;
    t.on = hex(c.hot_ink);
    t.blue = cool;
    t.gold = hot.mix(t.text, 0.4);
    t.aqua = cool.mix(t.text, 0.4);
    t.sel = t.bg.mix(cool, if (look.dark) 0.28 else 0.2);
    // Of one colour Insert has it, and Normal is grey: the badge still says at a glance which it is.
    t.mode = if (c.hot == c.cool) t.muted else hot;
    return t;
}

/// The id of the one that looks like the desktop, and what the list calls it.
pub const follows = "system";
pub const follows_name = "Same as system";

/// Every scheme: the reference's in its menu order, then Glow.
pub const all = [_]*const Theme{ &gruvbox, &night, &nord, &forest, &mocha, &dawn, &glow_dark, &glow_light };

test "the reference's six schemes with their ids, Gruvbox first, then Glow" {
    const ids = [_][]const u8{ "gruvbox", "night", "nord", "forest", "mocha", "dawn", "glow", "glow-light" };
    for (all, ids) |t, id| {
        try std.testing.expectEqualStrings(id, t.id);
        try std.testing.expectEqual(t == &dawn or t == &glow_light, t.light);
    }
}

test "Glow's words read at 4.5:1 or better on every ground they are on" {
    for ([_]*const Theme{ &glow_dark, &glow_light }) |t| {
        for ([_]Color{ t.bg, t.side, t.strip }) |under|
            for ([_]Color{ t.text, t.muted, t.amber, t.gold, t.blue, t.pink, t.green, t.red, t.aqua, t.accent }) |over| try std.testing.expect(contrast(over, under) >= 4.5);
        for ([_]Color{ t.mode, t.blue, t.pink, t.accent }) |under| try std.testing.expect(contrast(t.on, under) >= 4.5);
    }
}

/// RyOS's accents, dark and light (ryo-cage/parts/accent in ryokenstein): `cool` and `hot`.
const accents = [_][2][2]u24{
    .{ .{ 0x7db3e0, 0x7db3e0 }, .{ 0x2a679f, 0x2a679f } },
    .{ .{ 0x74aaff, 0x74aaff }, .{ 0x1d63c4, 0x1d63c4 } },
    .{ .{ 0x7fcf9a, 0x7fcf9a }, .{ 0x1f7a45, 0x1f7a45 } },
    .{ .{ 0xffa066, 0xffa066 }, .{ 0xb04a12, 0xb04a12 } },
    .{ .{ 0xf291bd, 0xf291bd }, .{ 0xb8326f, 0xb8326f } },
    .{ .{ 0xd3d6da, 0xd3d6da }, .{ 0x4a5157, 0x4a5157 } },
    .{ .{ 0x9caaff, 0xff9560 }, .{ 0x364ddc, 0xbb3d0e } },
    .{ .{ 0x9caaff, 0xff7ab8 }, .{ 0x364ddc, 0xc91262 } },
};

test "Glow in every colour of RyOS reads as well as in its own" {
    for (accents) |both| for (both, [_]bool{ true, false }) |two, dark| {
        const t = glowOf(.{ .dark = dark, .colors = .{ .hot = two[1], .hot_ink = if (dark) 0x101112 else 0xffffff, .cool = two[0], .blue = 0, .deep = 0, .warm = 0 } });
        errdefer std.debug.print("{x} {x}\n", .{ two[0], two[1] });
        try std.testing.expectEqual(!dark, t.light);
        for ([_]Color{ t.bg, t.side, t.strip }) |under|
            for ([_]Color{ t.amber, t.gold, t.blue, t.aqua, t.accent }) |over| try std.testing.expect(contrast(over, under) >= 4.5);
        for ([_]Color{ t.mode, t.blue, t.pink, t.accent }) |under| try std.testing.expect(contrast(t.on, under) >= 4.5);
        try std.testing.expect(contrast(t.text, t.sel) >= 4.5);
        try std.testing.expect(!std.meta.eql(t.mode, t.blue));
        for (std.enums.values(Tone)) |which| try std.testing.expect(contrast(t.letterUnder(t.tone(which)), t.blockOver(t.current)) >= readable);
    };
    // A desktop without colours gets the soft blue, on the same grounds.
    for ([_]bool{ true, false }) |dark| {
        const t = glowOf(.{ .dark = dark });
        try std.testing.expectEqual(hex(glow.softBlue(dark).hot), t.accent);
        try std.testing.expectEqual(if (dark) glow_dark.bg else glow_light.bg, t.bg);
    }
}

test "the block cursor over Gruvbox's active line is the reference's difference blend" {
    // 0.82·|0x29 − 0xeb| + 0.18·0x29 = 166.5 for red, and so on: about #a79877.
    const c = gruvbox.blockOver(gruvbox.current);
    try std.testing.expectApproxEqAbs(@as(f32, 166.5 / 255.0), c.r, 0.5 / 255.0);
    // Over the text colour itself only the 18% stays: the letter under the block goes dark.
    const g = gruvbox.blockOver(gruvbox.text);
    try std.testing.expectApproxEqAbs(gruvbox.text.r * 0.18, g.r, 0.001);
}

test "the letter under the block cursor can be read in every scheme" {
    for (all) |t| for (std.enums.values(Tone)) |which| {
        const letter = t.letterUnder(t.tone(which));
        errdefer std.debug.print("{s}, {s}\n", .{ t.id, @tagName(which) });
        try std.testing.expect(contrast(letter, t.blockOver(t.current)) >= readable);
    };
}

test "what is picked and what the pointer is over can be told apart in every scheme" {
    // Everforest's tab, 1.37 to 1, is the one that was found good; Rosé Pine Dawn's was 1.03.
    for (all) |t| {
        try std.testing.expect(contrast(t.picked, t.strip) >= 1.35);
        try std.testing.expect(contrast(t.hover, t.strip) >= 1.19);
        // And in a menu: Glow's had the very colour of the line one writes in, and nothing was to be seen.
        try std.testing.expect(contrast(t.hover, t.side) >= 1.16);
        try std.testing.expect(contrast(t.picked, t.strip) > contrast(t.hover, t.strip) + 0.08);
        try std.testing.expect(contrast(t.text, t.picked) >= 4);
    }
}
