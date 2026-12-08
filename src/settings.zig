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
//!   display     OUTPUT MODE SCALE, one line per monitor chosen in Settings > Display
//!                            -> hl.monitor({ output, mode, position = "auto", scale }).
//!                               A monitor with no line keeps config/hypr/hyprland.lua's rule
//!                               (preferred mode, auto position, scale 1).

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
/// Display scales, in hundredths (Hyprland takes 0.25 and up; Settings offers 1 to 2).
pub const scale_min = 50;
pub const scale_max = 300;
pub const max_displays = 4;

/// One monitor's chosen mode and scale (Settings > Display). Every field is checked when set,
/// so the strings can go into Hyprland's Lua unescaped.
pub const Display = struct {
    output_buf: [max_output]u8 = @splat(0),
    output_len: u8 = 0,
    mode_buf: [max_mode]u8 = @splat(0),
    mode_len: u8 = 0,
    /// Hundredths: 125 is 1.25.
    scale: u16 = 100,

    pub const max_output = 32;
    pub const max_mode = 24;

    /// Null if the output name, the mode or the scale isn't one Hyprland could mean.
    pub fn init(output_name: []const u8, mode_text: []const u8, scale_pct: u16) ?Display {
        if (!validOutput(output_name) or !validMode(mode_text)) return null;
        if (scale_pct < scale_min or scale_pct > scale_max) return null;
        var d: Display = .{ .scale = scale_pct };
        @memcpy(d.output_buf[0..output_name.len], output_name);
        d.output_len = @intCast(output_name.len);
        @memcpy(d.mode_buf[0..mode_text.len], mode_text);
        d.mode_len = @intCast(mode_text.len);
        return d;
    }

    pub fn output(d: *const Display) []const u8 {
        return d.output_buf[0..d.output_len];
    }

    /// "preferred" or "1920x1080@60.00".
    pub fn mode(d: *const Display) []const u8 {
        return d.mode_buf[0..d.mode_len];
    }

    pub fn isPreferred(d: *const Display) bool {
        return std.mem.eql(u8, d.mode(), "preferred");
    }
};

/// A connector name as Hyprland shows it: DP-1, HDMI-A-2, eDP-1, Virtual-1.
pub fn validOutput(name: []const u8) bool {
    if (name.len == 0 or name.len >= Display.max_output) return false;
    for (name) |ch| if (!std.ascii.isAlphanumeric(ch) and ch != '-' and ch != '_' and ch != '.') return false;
    return true;
}

/// "preferred", or WIDTHxHEIGHT with an optional @RATE ("1920x1080@59.94").
pub fn validMode(text: []const u8) bool {
    if (std.mem.eql(u8, text, "preferred")) return true;
    if (text.len >= Display.max_mode) return false;
    const size, const rate = std.mem.cutScalar(u8, text, '@') orelse .{ text, null };
    const w, const h = std.mem.cutScalar(u8, size, 'x') orelse return false;
    if (!digits(w, 2, 5) or !digits(h, 2, 5)) return false;
    const r = rate orelse return true;
    const whole, const frac = std.mem.cutScalar(u8, r, '.') orelse .{ r, null };
    if (!digits(whole, 1, 3)) return false;
    return if (frac) |f| digits(f, 1, 3) else true;
}

fn digits(text: []const u8, min: usize, max: usize) bool {
    if (text.len < min or text.len > max) return false;
    for (text) |ch| if (ch < '0' or ch > '9') return false;
    return true;
}

/// "1", "1.25", "1.5" -> hundredths. Null for anything else.
pub fn parseScale(text: []const u8) ?u16 {
    const whole, const frac = std.mem.cutScalar(u8, text, '.') orelse .{ text, "" };
    if (!digits(whole, 1, 1)) return null;
    if (frac.len > 2 or (text.len > whole.len and frac.len == 0)) return null;
    if (frac.len > 0 and !digits(frac, 1, 2)) return null;
    var v: u16 = @as(u16, whole[0] - '0') * 100;
    if (frac.len >= 1) v += @as(u16, frac[0] - '0') * 10;
    if (frac.len == 2) v += frac[1] - '0';
    return v;
}

/// Hundredths -> "1", "1.25", "1.5".
pub fn formatScale(pct: u16, buf: *[8]u8) []const u8 {
    const whole = pct / 100;
    const frac = pct % 100;
    if (frac == 0) return std.fmt.bufPrint(buf, "{d}", .{whole}) catch unreachable;
    if (frac % 10 == 0) return std.fmt.bufPrint(buf, "{d}.{d}", .{ whole, frac / 10 }) catch unreachable;
    return std.fmt.bufPrint(buf, "{d}.{d:0>2}", .{ whole, frac }) catch unreachable;
}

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
    /// Settings > Display: monitors with a chosen mode or scale.
    displays: [max_displays]Display = @splat(.{}),
    display_count: u8 = 0,

    pub const max_icon_theme = 64;

    pub fn displayList(s: *const Settings) []const Display {
        return s.displays[0..s.display_count];
    }

    /// The choice for one output, if there is one.
    pub fn display(s: *const Settings, output_name: []const u8) ?Display {
        for (s.displayList()) |d| if (std.mem.eql(u8, d.output(), output_name)) return d;
        return null;
    }

    /// Adds or replaces the choice for `d`'s output. Ignored when all slots are taken.
    pub fn setDisplay(s: *Settings, d: Display) void {
        for (s.displays[0..s.display_count]) |*old| if (std.mem.eql(u8, old.output(), d.output())) {
            old.* = d;
            return;
        };
        if (s.display_count == max_displays) return;
        s.displays[s.display_count] = d;
        s.display_count += 1;
    }

    pub fn sameDisplays(a: *const Settings, b: *const Settings) bool {
        return a.display_count == b.display_count and std.meta.eql(a.displays, b.displays);
    }

    /// Whether `old` chose something for a monitor that these settings don't.
    pub fn droppedDisplay(s: *const Settings, old: *const Settings) bool {
        for (old.displayList()) |*d| if (s.display(d.output()) == null) return true;
        return false;
    }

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
            } else if (std.mem.eql(u8, key, "display")) {
                var words = std.mem.tokenizeAny(u8, value, " \t");
                const out = words.next() orelse continue;
                const mode = words.next() orelse "preferred";
                const scale = if (words.next()) |w| parseScale(w) orelse continue else 100;
                if (words.next() != null) continue;
                s.setDisplay(Display.init(out, mode, scale) orelse continue);
            }
        }
        return s;
    }

    /// The file's text. `buf` must hold `max_text` bytes.
    pub fn format(s: Settings, buf: []u8) []const u8 {
        var w: std.Io.Writer = .fixed(buf);
        w.print(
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
        for (s.displayList()) |*d| {
            var sb: [8]u8 = undefined;
            w.print("display = {s} {s} {s}\n", .{ d.output(), d.mode(), formatScale(d.scale, &sb) }) catch unreachable;
        }
        return w.buffered();
    }

    /// The longest text `format` writes.
    pub const max_text = 512 + max_displays * (16 + Display.max_output + Display.max_mode);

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
    var buf: [2048]u8 = undefined;
    const text = config.readSmall(file_name, &buf) orelse return .{};
    return .parse(text);
}

pub fn write(s: Settings) !void {
    var buf: [Settings.max_text]u8 = undefined;
    try config.writeAtomic(file_name, s.format(&buf));
}

/// Room for `hyprLua`'s text.
pub const max_lua = 768 + max_displays * 128;

/// The Lua that sets everything Hyprland gets from ryos: the settings and the theme's
/// border and background colours (the prototype's .win.focus and .win), then, with
/// `monitors`, one hl.monitor per chosen display. (hl.monitor makes Hyprland look at every
/// monitor again, so it is left out when only other settings changed.)
pub fn hyprLua(s: Settings, t: *const theme.Theme, monitors: bool, buf: []u8) []const u8 {
    const b = s.blur();
    const a = t.accent;
    const h = t.hl;
    const base = t.base;
    var w: std.Io.Writer = .fixed(buf);
    w.print("hl.config({{ decoration = {{ rounding = {d}, rounding_power = {d}, blur = {{ enabled = {s}, size = {d}, passes = {d} }} }}, " ++
        "input = {{ follow_mouse = {d} }}, " ++
        "general = {{ col = {{ active_border = \"rgba({x:0>2}{x:0>2}{x:0>2}bf)\", inactive_border = \"rgba({x:0>2}{x:0>2}{x:0>2}14)\" }} }}, " ++
        "misc = {{ background_color = 0xff{x:0>2}{x:0>2}{x:0>2} }} }})", .{
        s.rounding(),           s.roundingPower(), if (b.enabled) "true" else "false", b.size, b.passes,
        @intFromBool(s.follow_mouse),
        a[0],                   a[1],              a[2],      h[0],   h[1],
        h[2],                   base[0],           base[1],   base[2],
    }) catch unreachable;
    if (monitors) for (s.displayList()) |*d| {
        var sb: [8]u8 = undefined;
        // position "auto", as config/hypr/hyprland.lua's rule for every monitor.
        w.print("; hl.monitor({{ output = \"{s}\", mode = \"{s}\", position = \"auto\", scale = \"{s}\" }})", .{ d.output(), d.mode(), formatScale(d.scale, &sb) }) catch unreachable;
    };
    return w.buffered();
}

/// Sets them in the running Hyprland now (the monitors too with `monitors`), and writes them
/// all where its config finds them on the next reload. False if Hyprland didn't answer "ok".
pub fn applyHypr(s: Settings, t: *const theme.Theme, save_file: bool, monitors: bool) bool {
    var lua: [max_lua]u8 = undefined;
    if (save_file) {
        var file: [max_lua + 160]u8 = undefined;
        const text = std.fmt.bufPrint(&file, "-- Written by `ryos shell` from ~/.config/ryos/settings and the theme. Don't edit:\n-- change them in Settings (ryos settings).\n{s}\n", .{hyprLua(s, t, true, &lua)}) catch unreachable;
        config.writeAtomic(hypr_file_name, text) catch {};
    }
    const code = hyprLua(s, t, monitors, &lua);
    var cmd: [max_lua + 16]u8 = undefined;
    const request = std.fmt.bufPrint(&cmd, "eval {s}", .{code}) catch unreachable;
    var answer: [256]u8 = undefined;
    const got = hypr.request(request, &answer) orelse return false;
    return std.mem.startsWith(u8, got, "ok");
}

test "settings survive a write and read back" {
    var s: Settings = .{ .corners = .square, .radius = 0, .frost = 60, .glass = 20, .panel = .top, .follow_mouse = false };
    s.setIconTheme("Papirus-Dark-Doom");
    s.setDisplay(Display.init("HDMI-A-2", "1920x1080@60.00", 125).?);
    s.setDisplay(Display.init("Virtual-1", "preferred", 200).?);
    var buf: [Settings.max_text]u8 = undefined;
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
    var buf: [max_lua]u8 = undefined;
    const lua = hyprLua(s, &theme.nord, true, &buf);
    try std.testing.expect(std.mem.indexOf(u8, lua, "rounding = 20, rounding_power = 2,") != null);
    try std.testing.expect(std.mem.indexOf(u8, lua, "blur = { enabled = false, size = 1, passes = 3 }") != null);
    try std.testing.expect(std.mem.indexOf(u8, lua, "follow_mouse = 0") != null);
    try std.testing.expect(std.mem.indexOf(u8, lua, "active_border = \"rgba(88c0d0bf)\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, lua, "background_color = 0xff2e3440") != null);
}

test "display lines: parsed, checked, one per monitor, written back" {
    const s = Settings.parse(
        \\display = HDMI-A-2 1920x1080@60.00 1.25
        \\display = Virtual-1 2560x1440
        \\display = DP-1 preferred 2
        \\display = HDMI-A-2 1280x720@59.94 1
        \\display = bad"name 1920x1080 1
        \\display = DP-2 1920x1080"); os.exit() 1
        \\display = DP-3 1920x1080 9
        \\display = DP-4 1920x1080 1.255
        \\display = DP-5 big 1
        \\display =
    );
    try std.testing.expectEqual(@as(usize, 3), s.displayList().len);
    // The second HDMI-A-2 line replaced the first.
    const hdmi = s.display("HDMI-A-2").?;
    try std.testing.expectEqualStrings("1280x720@59.94", hdmi.mode());
    try std.testing.expectEqual(@as(u16, 100), hdmi.scale);
    const virt = s.display("Virtual-1").?;
    try std.testing.expectEqualStrings("2560x1440", virt.mode());
    try std.testing.expectEqual(@as(u16, 100), virt.scale);
    try std.testing.expect(s.display("DP-1").?.isPreferred());
    try std.testing.expectEqual(@as(u16, 200), s.display("DP-1").?.scale);
    try std.testing.expect(s.display("DP-2") == null and s.display("DP-3") == null and s.display("DP-4") == null and s.display("DP-5") == null);
    var buf: [Settings.max_text]u8 = undefined;
    const text = s.format(&buf);
    try std.testing.expect(std.mem.indexOf(u8, text, "display = HDMI-A-2 1280x720@59.94 1\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "display = DP-1 preferred 2\n") != null);
    try std.testing.expect(Settings.parse(text).eql(s));
    // At most max_displays; a fifth monitor is dropped, not written over another.
    var full: Settings = .{};
    for ([_][]const u8{ "A-1", "A-2", "A-3", "A-4", "A-5" }) |name| full.setDisplay(Display.init(name, "preferred", 100).?);
    try std.testing.expectEqual(@as(usize, max_displays), full.displayList().len);
    try std.testing.expect(full.display("A-5") == null);
}

test "modes, outputs and scales are only what Hyprland could mean" {
    for ([_][]const u8{ "preferred", "1920x1080", "1920x1080@60", "1920x1080@59.94", "5120x2160@50.000" }) |m| try std.testing.expect(validMode(m));
    for ([_][]const u8{ "", "highres", "1920", "1920x", "x1080", "1920x1080@", "1920x1080@60.", "1920x1080@60.00Hz", "1920x1080\"", "1x1" }) |m| try std.testing.expect(!validMode(m));
    for ([_][]const u8{ "DP-1", "HDMI-A-2", "eDP-1", "Virtual-1", "HEADLESS-2" }) |o| try std.testing.expect(validOutput(o));
    for ([_][]const u8{ "", "DP 1", "a\"b", "x'y", "a\\b" }) |o| try std.testing.expect(!validOutput(o));
    try std.testing.expectEqual(@as(?u16, 100), parseScale("1"));
    try std.testing.expectEqual(@as(?u16, 125), parseScale("1.25"));
    try std.testing.expectEqual(@as(?u16, 150), parseScale("1.5"));
    try std.testing.expectEqual(@as(?u16, 200), parseScale("2"));
    for ([_][]const u8{ "", "1.", ".5", "1.255", "10", "a", "1,5" }) |t| try std.testing.expectEqual(@as(?u16, null), parseScale(t));
    var sb: [8]u8 = undefined;
    try std.testing.expectEqualStrings("1", formatScale(100, &sb));
    try std.testing.expectEqualStrings("1.25", formatScale(125, &sb));
    try std.testing.expectEqualStrings("1.5", formatScale(150, &sb));
    try std.testing.expectEqualStrings("1.05", formatScale(105, &sb));
    try std.testing.expect(Display.init("DP-1", "1920x1080", 20) == null);
}

test "the Lua sets each chosen monitor, only when asked to" {
    var s: Settings = .{};
    s.setDisplay(Display.init("Virtual-1", "1920x1080@60.00", 150).?);
    s.setDisplay(Display.init("DP-1", "preferred", 100).?);
    var buf: [max_lua]u8 = undefined;
    const with = hyprLua(s, &theme.nord, true, &buf);
    try std.testing.expect(std.mem.indexOf(u8, with, "; hl.monitor({ output = \"Virtual-1\", mode = \"1920x1080@60.00\", position = \"auto\", scale = \"1.5\" })") != null);
    try std.testing.expect(std.mem.indexOf(u8, with, "; hl.monitor({ output = \"DP-1\", mode = \"preferred\", position = \"auto\", scale = \"1\" })") != null);
    // Going back to no choice for a monitor is noticed (the shell reloads Hyprland's config).
    const none_chosen: Settings = .{};
    try std.testing.expect(none_chosen.droppedDisplay(&s));
    try std.testing.expect(!s.droppedDisplay(&none_chosen));
    try std.testing.expect(!s.droppedDisplay(&s));
    var buf2: [max_lua]u8 = undefined;
    const without = hyprLua(s, &theme.nord, false, &buf2);
    try std.testing.expect(std.mem.indexOf(u8, without, "hl.monitor") == null);
    try std.testing.expect(std.mem.startsWith(u8, with, without));
    // No display chosen: nothing about monitors, so the config's own rule stays.
    const none = hyprLua(.{}, &theme.nord, true, &buf2);
    try std.testing.expect(std.mem.indexOf(u8, none, "hl.monitor") == null);
    // The longest settings still fit.
    var big: Settings = .{};
    for ([_][]const u8{ "HDMI-A-1234567890123456789012345", "B-2", "C-3", "D-4" }) |name| big.setDisplay(Display.init(name[0..@min(name.len, 31)], "12345x12345@123.456", 125).?);
    try std.testing.expectEqual(@as(usize, 4), big.displayList().len);
    const long = hyprLua(big, &theme.nord, true, &buf);
    try std.testing.expect(long.len < max_lua);
    var fb: [Settings.max_text]u8 = undefined;
    try std.testing.expect(Settings.parse(big.format(&fb)).eql(big));
}
