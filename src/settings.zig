//! The Settings app's choices (design/prototype.src.html, `S`), kept in
//! ~/.config/ryos/settings as `key = value` lines. The theme is not here: it stays in
//! ~/.config/ryos/theme, which `ryos theme` and Super+T also write.
//!
//! The Settings app (src/settings_app.zig) only writes the file. `ryos shell` watches it and
//! applies it: Hyprland's options through IPC (and into ~/.config/ryos/hyprland.lua, which
//! config/hypr/hyprland.lua runs last, so a `hyprctl reload` keeps them), and its own glass,
//! corner shape and panel position.
//!
//! Mappings (the prototype's controls -> what changes):
//!   corners  G2     -> Hyprland rounding_power 5, our own drawing exponent 5
//!            G1     -> rounding_power 2 (a circle arc), our exponent 2
//!            Square -> Hyprland rounding 0; our own surfaces use G1, as the prototype does
//!   corner-size 0-32 px      -> decoration.rounding (windows only, the panel keeps 14)
//!   frost       0-60         -> 0: blur off; else blur passes 3, size round(frost * 10 / 28)
//!                               (the prototype's 28 px default is today's size 10, passes 3)
//!   glass       20-95        -> the shell's glass alpha 0.20-0.95 (panel and pop-ups)
//!   panel       bottom/top   -> where `ryos shell` puts the panel
//!   focus-follows-mouse      -> input.follow_mouse 1 / 0
//!   icon-theme  a theme id   -> the icons the panel, launcher and notifications draw
//!                               (empty: Papirus-Dark if installed, else hicolor)

const std = @import("std");
const config = @import("config.zig");
const theme = @import("theme.zig");
const hypr = @import("hypr.zig");
const draw = @import("draw.zig");

pub const file_name = "settings";
/// The Lua file Hyprland's config runs last (see config/hypr/hyprland.lua).
pub const hypr_file_name = "hyprland.lua";

pub const Corners = enum { g2, g1, square };
pub const Panel = enum { bottom, top };

/// A slider's range (the prototype's `<input type=range min max>`).
pub const Range = struct {
    min: u8,
    max: u8,

    pub fn clamp(r: Range, v: i64) u8 {
        return @intCast(std.math.clamp(v, r.min, r.max));
    }
};

pub const radius_range: Range = .{ .min = 0, .max = 32 };
pub const frost_range: Range = .{ .min = 0, .max = 60 };
pub const glass_range: Range = .{ .min = 20, .max = 95 };

pub const Settings = struct {
    corners: Corners = .g2,
    /// Window corner radius, logical px.
    radius: u8 = 14,
    /// Blur strength, the prototype's CSS blur px.
    frost: u8 = 28,
    /// Glass darkness, percent.
    glass: u8 = 62,
    panel: Panel = .bottom,
    follow_mouse: bool = true,
    /// The icon theme's id (its folder name), zero-padded; empty means the default.
    icon_theme_buf: [max_icon_theme]u8 = @splat(0),
    icon_theme_len: u8 = 0,

    pub const max_icon_theme = 64;

    pub fn iconTheme(s: *const Settings) []const u8 {
        return s.icon_theme_buf[0..s.icon_theme_len];
    }

    /// Sets the icon theme. A name that isn't a plain folder name (or too long) is ignored.
    pub fn setIconTheme(s: *Settings, id: []const u8) void {
        if (id.len >= max_icon_theme) return;
        for (id) |ch| if (ch == '/' or ch < ' ' or ch == '=' or ch == '#') return;
        if (std.mem.eql(u8, id, ".") or std.mem.eql(u8, id, "..")) return;
        s.icon_theme_buf = @splat(0);
        @memcpy(s.icon_theme_buf[0..id.len], id);
        s.icon_theme_len = @intCast(id.len);
    }

    /// Reads the file's text. Unknown keys and bad values are skipped (their default stays);
    /// numbers out of range are clamped.
    pub fn parse(text: []const u8) Settings {
        var s: Settings = .{};
        var lines = std.mem.splitScalar(u8, text, '\n');
        while (lines.next()) |raw| {
            const line = std.mem.trim(u8, raw, " \t\r");
            if (line.len == 0 or line[0] == '#') continue;
            const kv = std.mem.cutScalar(u8, line, '=') orelse continue;
            const key = std.mem.trim(u8, kv[0], " \t");
            const value = std.mem.trim(u8, kv[1], " \t");
            if (std.mem.eql(u8, key, "corners")) {
                s.corners = std.meta.stringToEnum(Corners, value) orelse continue;
            } else if (std.mem.eql(u8, key, "corner-size")) {
                s.radius = radius_range.clamp(number(value) orelse continue);
            } else if (std.mem.eql(u8, key, "frost")) {
                s.frost = frost_range.clamp(number(value) orelse continue);
            } else if (std.mem.eql(u8, key, "glass")) {
                s.glass = glass_range.clamp(number(value) orelse continue);
            } else if (std.mem.eql(u8, key, "panel")) {
                s.panel = std.meta.stringToEnum(Panel, value) orelse continue;
            } else if (std.mem.eql(u8, key, "focus-follows-mouse")) {
                s.follow_mouse = if (std.mem.eql(u8, value, "yes")) true else if (std.mem.eql(u8, value, "no")) false else continue;
            } else if (std.mem.eql(u8, key, "icon-theme")) {
                s.setIconTheme(value);
            }
        }
        return s;
    }

    /// The file's text.
    pub fn format(s: Settings, buf: []u8) []const u8 {
        return std.fmt.bufPrint(buf,
            \\# ryos settings: written by the Settings app (ryos settings), read by ryos shell.
            \\corners = {s}
            \\corner-size = {d}
            \\frost = {d}
            \\glass = {d}
            \\panel = {s}
            \\focus-follows-mouse = {s}
            \\icon-theme = {s}
            \\
        , .{ @tagName(s.corners), s.radius, s.frost, s.glass, @tagName(s.panel), if (s.follow_mouse) "yes" else "no", s.iconTheme() }) catch unreachable;
    }

    pub fn eql(a: Settings, b: Settings) bool {
        return std.meta.eql(a, b);
    }

    /// Hyprland's decoration.rounding.
    pub fn rounding(s: Settings) u8 {
        return if (s.corners == .square) 0 else s.radius;
    }

    /// Hyprland's decoration.rounding_power: the superellipse exponent (2 is a circle).
    pub fn roundingPower(s: Settings) u8 {
        return if (s.corners == .g2) draw.g2_exponent else 2;
    }

    /// The exponent the shell and the Settings app draw their own corners with. Square
    /// only squares windows; the prototype keeps round (G1) corners on everything else.
    pub fn cornerExponent(s: Settings) u8 {
        return if (s.corners == .g2) draw.g2_exponent else 2;
    }

    pub const Blur = struct { enabled: bool, size: u8, passes: u8 };

    pub fn blur(s: Settings) Blur {
        if (s.frost == 0) return .{ .enabled = false, .size = 1, .passes = 3 };
        const size: u8 = @intCast(@max(1, (@as(u32, s.frost) * 10 + 14) / 28));
        return .{ .enabled = true, .size = size, .passes = 3 };
    }

    pub fn glassAlpha(s: Settings) f32 {
        return @as(f32, @floatFromInt(s.glass)) / 100;
    }
};

fn number(text: []const u8) ?i64 {
    if (text.len == 0 or text.len > 6) return null;
    for (text) |ch| if (ch < '0' or ch > '9') return null;
    return std.fmt.parseInt(i64, text, 10) catch null;
}

/// The saved settings, or the defaults.
pub fn read() Settings {
    var buf: [1024]u8 = undefined;
    const text = config.readSmall(file_name, &buf) orelse return .{};
    return .parse(text);
}

pub fn write(s: Settings) !void {
    var buf: [512]u8 = undefined;
    try config.writeAtomic(file_name, s.format(&buf));
}

/// One Lua call that sets everything Hyprland gets from ryos: the settings and the theme's
/// border and background colours (the prototype's .win.focus and .win).
pub fn hyprLua(s: Settings, t: *const theme.Theme, buf: []u8) []const u8 {
    const b = s.blur();
    const a = t.accent;
    const h = t.hl;
    const base = t.base;
    return std.fmt.bufPrint(buf, "hl.config({{ decoration = {{ rounding = {d}, rounding_power = {d}, blur = {{ enabled = {s}, size = {d}, passes = {d} }} }}, " ++
        "input = {{ follow_mouse = {d} }}, " ++
        "general = {{ col = {{ active_border = \"rgba({x:0>2}{x:0>2}{x:0>2}bf)\", inactive_border = \"rgba({x:0>2}{x:0>2}{x:0>2}14)\" }} }}, " ++
        "misc = {{ background_color = 0xff{x:0>2}{x:0>2}{x:0>2} }} }})", .{
        s.rounding(),           s.roundingPower(), if (b.enabled) "true" else "false", b.size, b.passes,
        @intFromBool(s.follow_mouse),
        a[0],                   a[1],              a[2],      h[0],   h[1],
        h[2],                   base[0],           base[1],   base[2],
    }) catch unreachable;
}

/// Sets them in the running Hyprland now, and writes them where its config finds them on
/// the next reload. False if Hyprland didn't answer "ok".
pub fn applyHypr(s: Settings, t: *const theme.Theme, save_file: bool) bool {
    var lua: [768]u8 = undefined;
    const code = hyprLua(s, t, &lua);
    if (save_file) {
        var file: [900]u8 = undefined;
        const text = std.fmt.bufPrint(&file, "-- Written by `ryos shell` from ~/.config/ryos/settings and the theme. Don't edit:\n-- change them in Settings (ryos settings).\n{s}\n", .{code}) catch unreachable;
        config.writeAtomic(hypr_file_name, text) catch {};
    }
    var cmd: [800]u8 = undefined;
    const request = std.fmt.bufPrint(&cmd, "eval {s}", .{code}) catch unreachable;
    var answer: [256]u8 = undefined;
    const got = hypr.request(request, &answer) orelse return false;
    return std.mem.startsWith(u8, got, "ok");
}

test "settings survive a write and read back" {
    var s: Settings = .{ .corners = .square, .radius = 0, .frost = 60, .glass = 20, .panel = .top, .follow_mouse = false };
    s.setIconTheme("Papirus-Dark-Doom");
    var buf: [512]u8 = undefined;
    try std.testing.expect(Settings.parse(s.format(&buf)).eql(s));
    const d: Settings = .{};
    try std.testing.expect(Settings.parse(d.format(&buf)).eql(d));
}

test "bad lines keep defaults, numbers are clamped" {
    const s = Settings.parse(
        \\# a comment
        \\corners = g1
        \\corner-size = 99
        \\frost = -5
        \\glass = 3
        \\panel = left
        \\focus-follows-mouse = maybe
        \\nonsense
        \\colour = red
    );
    try std.testing.expectEqual(Corners.g1, s.corners);
    try std.testing.expectEqual(@as(u8, 32), s.radius);
    try std.testing.expectEqual(@as(u8, 28), s.frost); // "-5" is not a number here
    try std.testing.expectEqual(@as(u8, 20), s.glass);
    try std.testing.expectEqual(Panel.bottom, s.panel);
    try std.testing.expect(s.follow_mouse);
    try std.testing.expect(Settings.parse("").eql(.{}));
    // Icon themes: a folder name. A path is refused and the earlier value stays.
    const icons = Settings.parse("icon-theme = Papirus-Dark\nicon-theme = ../../etc\n");
    try std.testing.expectEqualStrings("Papirus-Dark", icons.iconTheme());
    try std.testing.expectEqualStrings("", Settings.parse("icon-theme =\n").iconTheme());
    try std.testing.expectEqualStrings("Breeze Dark", Settings.parse("icon-theme = Breeze Dark").iconTheme());
}

test "the prototype's controls map to Hyprland's options" {
    var s: Settings = .{};
    // Defaults: today's hyprland.lua values.
    try std.testing.expectEqual(@as(u8, 14), s.rounding());
    try std.testing.expectEqual(@as(u8, 5), s.roundingPower());
    try std.testing.expectEqual(Settings.Blur{ .enabled = true, .size = 10, .passes = 3 }, s.blur());
    try std.testing.expectApproxEqAbs(@as(f32, 0.62), s.glassAlpha(), 1e-6);
    s.corners = .g1;
    try std.testing.expectEqual(@as(u8, 2), s.roundingPower());
    try std.testing.expectEqual(@as(u8, 14), s.rounding());
    s.corners = .square;
    try std.testing.expectEqual(@as(u8, 0), s.rounding());
    try std.testing.expectEqual(@as(u8, 2), s.cornerExponent());
    s.frost = 0;
    try std.testing.expect(!s.blur().enabled);
    s.frost = 1;
    try std.testing.expectEqual(@as(u8, 1), s.blur().size);
    s.frost = 60;
    try std.testing.expectEqual(@as(u8, 21), s.blur().size);
}

test "the Lua for Hyprland carries every value" {
    const s: Settings = .{ .corners = .g1, .radius = 20, .frost = 0, .follow_mouse = false };
    var buf: [768]u8 = undefined;
    const lua = hyprLua(s, &theme.nord, &buf);
    try std.testing.expect(std.mem.indexOf(u8, lua, "rounding = 20, rounding_power = 2,") != null);
    try std.testing.expect(std.mem.indexOf(u8, lua, "blur = { enabled = false, size = 1, passes = 3 }") != null);
    try std.testing.expect(std.mem.indexOf(u8, lua, "follow_mouse = 0") != null);
    try std.testing.expect(std.mem.indexOf(u8, lua, "active_border = \"rgba(88c0d0bf)\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, lua, "background_color = 0xff2e3440") != null);
}
