//! The seven themes, with the prototype's values (design/prototype.src.html, THEMES).
//! Each has colours and a wallpaper: Doomsday's is an image (~/.config/ryos/wallpaper), the
//! others are the prototype's CSS gradients, drawn by src/wallgen.zig.
//!
//! The chosen theme's id is in ~/.config/ryos/theme; `ryos theme next` cycles it.

const std = @import("std");
const draw = @import("draw.zig");
const Color = draw.Color;

pub const Stop = struct {
    color: [4]u8,
    /// Where on the gradient, 0 to 1. Null: spread evenly between its neighbours, as CSS does.
    at: ?f32 = null,
};

/// How big a radial gradient is (CSS `circle`/`ellipse` sizes).
pub const Size = union(enum) {
    /// `circle`: radius to the farthest corner.
    circle,
    /// `ellipse`: through the farthest corner, shaped like the farthest sides.
    ellipse,
    /// `ellipse W% H%`: radii as fractions of the screen.
    radii: [2]f32,
};

pub const Layer = union(enum) {
    solid: [4]u8,
    /// `linear-gradient(<angle>deg, ...)`: 0 points up, 90 right, 180 down.
    linear: struct { angle: f32 = 180, stops: []const Stop },
    /// `radial-gradient(<size> at X% Y%, ...)`.
    radial: struct { at: [2]f32, size: Size = .ellipse, stops: []const Stop },
    /// `repeating-conic-gradient`: thin rays from a point, every `period` degrees.
    rays: struct { at: [2]f32, width_deg: f32, period_deg: f32, color: [4]u8 },
    /// `repeating-radial-gradient(circle ...)`: rings around a point, every `period` pixels.
    rings: struct { at: [2]f32, width_px: f32, period_px: f32, color: [4]u8 },
};

pub const Wall = union(enum) {
    /// The user's image file (~/.config/ryos/wallpaper); `base` where there is none.
    image,
    /// CSS layers, first on top.
    layers: []const Layer,
};

pub const Theme = struct {
    id: []const u8,
    name: []const u8,
    accent: [3]u8,
    ink: [3]u8,
    ink2: [3]u8,
    base: [3]u8,
    /// The panel's glass tint and the highlight tint (borders, hovers).
    glass: [3]u8,
    hl: [3]u8,
    /// Glass opacity (the prototype's --glass). The shell uses the Settings app's value instead.
    glass_alpha: f32 = 0.62,
    /// Surfaces inside windows (the Settings app): --bg1, --bg2, --bg3, --line, --sel.
    bg1: [3]u8,
    bg2: [3]u8,
    bg3: [3]u8,
    line: [3]u8,
    sel: [3]u8,
    wall: Wall,

    pub fn c(col: [3]u8, a: f32) Color {
        return Color.rgba(col[0], col[1], col[2], a);
    }
};

/// "#rrggbb" or "#rrggbbaa", at compile time.
fn hex(comptime s: []const u8) [4]u8 {
    if (s[0] != '#' or (s.len != 7 and s.len != 9)) @compileError("bad colour " ++ s);
    var out: [4]u8 = .{ 0, 0, 0, 0xff };
    inline for (0..(s.len - 1) / 2) |i| out[i] = comptime (nibble(s[1 + 2 * i]) * 16 + nibble(s[2 + 2 * i]));
    return out;
}

fn nibble(comptime ch: u8) u8 {
    return switch (ch) {
        '0'...'9' => ch - '0',
        'a'...'f' => ch - 'a' + 10,
        'A'...'F' => ch - 'A' + 10,
        else => @compileError("bad hex digit"),
    };
}

fn rgb(comptime s: []const u8) [3]u8 {
    const v = hex(s);
    return .{ v[0], v[1], v[2] };
}

const clear: [4]u8 = .{ 0, 0, 0, 0 };

pub const doomsday: Theme = .{
    .id = "doomsday",
    .name = "Doomsday",
    .accent = rgb("#98bc66"),
    .ink = rgb("#f2f6ec"),
    .ink2 = rgb("#b8c2ac"),
    .base = rgb("#080b07"),
    .glass = .{ 8, 11, 7 },
    .hl = .{ 220, 240, 200 },
    .bg1 = rgb("#0f1210"),
    .bg2 = rgb("#161a17"),
    .bg3 = rgb("#1a1f1b"),
    .line = rgb("#2e3826"),
    .sel = rgb("#223016"),
    .wall = .image,
};

pub const forge: Theme = .{
    .id = "forge",
    .name = "Forge",
    .accent = rgb("#f0b429"),
    .ink = rgb("#fdf2e9"),
    .ink2 = rgb("#d6b9a8"),
    .base = rgb("#120506"),
    .glass = .{ 22, 6, 8 },
    .hl = .{ 255, 220, 200 },
    .bg1 = rgb("#1a0709"),
    .bg2 = rgb("#2a0b0e"),
    .bg3 = rgb("#3a1014"),
    .line = rgb("#5c1a1f"),
    .sel = rgb("#4a1216"),
    .wall = .{ .layers = &.{
        // The arc reactor.
        .{ .radial = .{ .at = .{ 0.5, 0.4 }, .size = .circle, .stops = &.{
            .{ .color = hex("#e8fdff"), .at = 0 },
            .{ .color = hex("#7fe6ff"), .at = 0.012 },
            .{ .color = hex("#36c9f055"), .at = 0.04 },
            .{ .color = clear, .at = 0.11 },
        } } },
        .{ .radial = .{ .at = .{ 0.25, 0.25 }, .stops = &.{ .{ .color = hex("#b3121bcc") }, .{ .color = clear, .at = 0.6 } } } },
        .{ .radial = .{ .at = .{ 0.85, 0.85 }, .stops = &.{ .{ .color = hex("#f0b42955") }, .{ .color = clear, .at = 0.5 } } } },
        .{ .linear = .{ .angle = 160, .stops = &.{ .{ .color = hex("#3a0a0e") }, .{ .color = hex("#120506"), .at = 0.7 } } } },
    } },
};

pub const rooftop: Theme = .{
    .id = "rooftop",
    .name = "Rooftop",
    .accent = rgb("#e23636"),
    .ink = rgb("#f4f6fb"),
    .ink2 = rgb("#b8c2dc"),
    .base = rgb("#0a0f1e"),
    .glass = .{ 10, 15, 30 },
    .hl = .{ 220, 228, 255 },
    .bg1 = rgb("#0d1426"),
    .bg2 = rgb("#142042"),
    .bg3 = rgb("#1b2a55"),
    .line = rgb("#2a3a6e"),
    .sel = rgb("#3a1828"),
    .wall = .{ .layers = &.{
        // A web from the top right corner: rays and rings.
        .{ .rays = .{ .at = .{ 1, 0 }, .width_deg = 0.35, .period_deg = 7.5, .color = hex("#ffffff12") } },
        .{ .rings = .{ .at = .{ 1, 0 }, .width_px = 1.5, .period_px = 71.5, .color = hex("#ffffff10") } },
        .{ .radial = .{ .at = .{ 0.2, 0.75 }, .stops = &.{ .{ .color = hex("#c4161c99") }, .{ .color = clear, .at = 0.55 } } } },
        .{ .radial = .{ .at = .{ 0.9, 0.1 }, .stops = &.{ .{ .color = hex("#1f4fa8aa") }, .{ .color = clear, .at = 0.6 } } } },
        .{ .solid = hex("#0a0f1e") },
    } },
};

pub const tokyo_night: Theme = .{
    .id = "tokyo-night",
    .name = "Tokyo Night",
    .accent = rgb("#7aa2f7"),
    .ink = rgb("#c0caf5"),
    .ink2 = rgb("#a9b1d6"),
    .base = rgb("#1a1b26"),
    .glass = .{ 22, 22, 30 },
    .hl = .{ 192, 202, 245 },
    .bg1 = rgb("#1a1b26"),
    .bg2 = rgb("#24283b"),
    .bg3 = rgb("#292e42"),
    .line = rgb("#414868"),
    .sel = rgb("#292e42"),
    .wall = .{ .layers = &.{
        .{ .radial = .{ .at = .{ 0.75, 0.15 }, .stops = &.{ .{ .color = hex("#3d59a1aa") }, .{ .color = clear, .at = 0.55 } } } },
        .{ .radial = .{ .at = .{ 0.15, 0.85 }, .stops = &.{ .{ .color = hex("#bb9af766") }, .{ .color = clear, .at = 0.5 } } } },
        .{ .radial = .{ .at = .{ 0.6, 1.0 }, .stops = &.{ .{ .color = hex("#ff9e6433") }, .{ .color = clear, .at = 0.4 } } } },
        .{ .linear = .{ .stops = &.{ .{ .color = hex("#0e0e14") }, .{ .color = hex("#1a1b26") } } } },
    } },
};

pub const gruvbox_hard: Theme = .{
    .id = "gruvbox-hard",
    .name = "Gruvbox Hard",
    .accent = rgb("#fe8019"),
    .ink = rgb("#ebdbb2"),
    .ink2 = rgb("#bdae93"),
    .base = rgb("#1d2021"),
    .glass = .{ 29, 32, 33 },
    .hl = .{ 235, 219, 178 },
    .bg1 = rgb("#1d2021"),
    .bg2 = rgb("#282828"),
    .bg3 = rgb("#3c3836"),
    .line = rgb("#504945"),
    .sel = rgb("#3c3836"),
    .wall = .{ .layers = &.{
        .{ .radial = .{ .at = .{ 0.2, 0.2 }, .stops = &.{ .{ .color = hex("#d65d0e44") }, .{ .color = clear, .at = 0.55 } } } },
        .{ .radial = .{ .at = .{ 0.85, 0.8 }, .stops = &.{ .{ .color = hex("#98971a33") }, .{ .color = clear, .at = 0.5 } } } },
        .{ .radial = .{ .at = .{ 0.6, 0.4 }, .stops = &.{ .{ .color = hex("#45858822") }, .{ .color = clear, .at = 0.5 } } } },
        .{ .solid = hex("#1d2021") },
    } },
};

pub const nord: Theme = .{
    .id = "nord",
    .name = "Nord",
    .accent = rgb("#88c0d0"),
    .ink = rgb("#eceff4"),
    .ink2 = rgb("#d8dee9"),
    .base = rgb("#2e3440"),
    .glass = .{ 46, 52, 64 },
    .hl = .{ 236, 239, 244 },
    .bg1 = rgb("#2e3440"),
    .bg2 = rgb("#3b4252"),
    .bg3 = rgb("#434c5e"),
    .line = rgb("#4c566a"),
    .sel = rgb("#434c5e"),
    .wall = .{ .layers = &.{
        // Aurora.
        .{ .radial = .{ .at = .{ 0.35, 0.2 }, .size = .{ .radii = .{ 0.6, 0.35 } }, .stops = &.{ .{ .color = hex("#a3be8c55") }, .{ .color = clear, .at = 0.7 } } } },
        .{ .radial = .{ .at = .{ 0.7, 0.3 }, .size = .{ .radii = .{ 0.5, 0.3 } }, .stops = &.{ .{ .color = hex("#88c0d055") }, .{ .color = clear, .at = 0.7 } } } },
        .{ .radial = .{ .at = .{ 0.8, 0.15 }, .stops = &.{ .{ .color = hex("#b48ead44") }, .{ .color = clear, .at = 0.5 } } } },
        .{ .linear = .{ .stops = &.{ .{ .color = hex("#191c23") }, .{ .color = hex("#2e3440"), .at = 0.7 } } } },
    } },
};

/// Colours after Omarchy's palette (MIT, github.com/basecamp/omarchy).
pub const solitude: Theme = .{
    .id = "solitude",
    .name = "Solitude",
    .accent = rgb("#a8adb0"),
    .ink = rgb("#cacccc"),
    .ink2 = rgb("#a5aeb4"),
    .base = rgb("#101315"),
    .glass = .{ 16, 19, 21 },
    .hl = .{ 203, 194, 190 },
    .bg1 = rgb("#101315"),
    .bg2 = rgb("#181c1f"),
    .bg3 = rgb("#1f2427"),
    .line = rgb("#343d41"),
    .sel = rgb("#343d41"),
    .wall = .{ .layers = &.{
        .{ .radial = .{ .at = .{ 0.5, 1.2 }, .stops = &.{ .{ .color = hex("#5d636766") }, .{ .color = clear, .at = 0.6 } } } },
        .{ .radial = .{ .at = .{ 0.2, 0.1 }, .stops = &.{ .{ .color = hex("#343d4144") }, .{ .color = clear, .at = 0.5 } } } },
        .{ .linear = .{ .stops = &.{ .{ .color = hex("#080a0b") }, .{ .color = hex("#101315"), .at = 0.6 }, .{ .color = hex("#181c1f") } } } },
    } },
};

/// In the prototype's order, which `next` follows.
pub const all = [_]*const Theme{ &doomsday, &forge, &rooftop, &tokyo_night, &gruvbox_hard, &nord, &solitude };

pub fn byId(id: []const u8) ?*const Theme {
    const want = std.mem.trim(u8, id, " \t\r\n");
    for (all) |t| if (std.mem.eql(u8, t.id, want) or std.ascii.eqlIgnoreCase(t.name, want)) return t;
    return null;
}

pub fn next(t: *const Theme) *const Theme {
    for (all, 0..) |x, i| if (x == t) return all[(i + 1) % all.len];
    return all[0];
}

/// The prototype's app colours, for the round letter icons. Apps it did not list get one
/// picked from these by a hash of their id, so each keeps its colour.
pub const app_colors = [_][3]u8{
    .{ 0x98, 0xbc, 0x66 }, .{ 0xd5, 0xe6, 0xa8 }, .{ 0xe0, 0x7a, 0x6a }, .{ 0x7f, 0xa9, 0xd9 },
    .{ 0xd9, 0xb4, 0x5a }, .{ 0xb9, 0xa5, 0xe0 }, .{ 0xe0, 0x9a, 0x6a }, .{ 0xb8, 0xc2, 0xac },
    .{ 0x5a, 0xa0, 0xe0 }, .{ 0x8c, 0x9e, 0xff }, .{ 0x6c, 0xc4, 0xec },
};

const Known = struct { key: []const u8, color: [3]u8 };

/// Matched against the lowercased app id or desktop id, by substring.
const known = [_]Known{
    .{ .key = "ghostty", .color = .{ 0x98, 0xbc, 0x66 } },
    .{ .key = "t3", .color = .{ 0xd5, 0xe6, 0xa8 } },
    .{ .key = "brave", .color = .{ 0xe0, 0x7a, 0x6a } },
    .{ .key = "librewolf", .color = .{ 0x7f, 0xa9, 0xd9 } },
    .{ .key = "dolphin", .color = .{ 0xd9, 0xb4, 0x5a } },
    .{ .key = "buzz", .color = .{ 0xd9, 0xb4, 0x5a } },
    .{ .key = "tape", .color = .{ 0x98, 0xbc, 0x66 } },
    .{ .key = "lull", .color = .{ 0xb9, 0xa5, 0xe0 } },
    .{ .key = "tomat", .color = .{ 0xe0, 0x9a, 0x6a } },
    .{ .key = "vscode", .color = .{ 0x5a, 0xa0, 0xe0 } },
    .{ .key = "code", .color = .{ 0x5a, 0xa0, 0xe0 } },
    .{ .key = "discord", .color = .{ 0x8c, 0x9e, 0xff } },
    .{ .key = "telegram", .color = .{ 0x6c, 0xc4, 0xec } },
};

pub fn appColor(id: []const u8) [3]u8 {
    var lower: [128]u8 = undefined;
    const n = @min(id.len, lower.len);
    for (id[0..n], 0..) |ch, i| lower[i] = std.ascii.toLower(ch);
    for (known) |k| if (std.mem.indexOf(u8, lower[0..n], k.key) != null) return k.color;
    var h: u32 = 2166136261;
    for (lower[0..n]) |ch| h = (h ^ ch) *% 16777619;
    return app_colors[h % app_colors.len];
}

test "known apps keep the prototype's colours, others stay stable" {
    try std.testing.expectEqual([3]u8{ 0x98, 0xbc, 0x66 }, appColor("com.mitchellh.ghostty"));
    try std.testing.expectEqual([3]u8{ 0xe0, 0x7a, 0x6a }, appColor("Brave-browser"));
    try std.testing.expectEqual(appColor("org.gnome.Calculator"), appColor("org.gnome.Calculator"));
}

test "themes are found by id or name and cycle in order" {
    try std.testing.expectEqual(&nord, byId("nord").?);
    try std.testing.expectEqual(&tokyo_night, byId("Tokyo Night\n").?);
    try std.testing.expect(byId("nope") == null);
    try std.testing.expectEqual(&forge, next(&doomsday));
    try std.testing.expectEqual(&doomsday, next(&solitude));
    try std.testing.expectEqual([4]u8{ 0x36, 0xc9, 0xf0, 0x55 }, hex("#36c9f055"));
}
