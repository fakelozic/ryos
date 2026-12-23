//! Buzz's colours, dark and light, and what the desktop says about them: KDE's window background
//! (`BackgroundNormal` under `[Colors:Window]` in ~/.config/kdeglobals) decides which of the two,
//! and `AnimationDurationFactor=0` under `[KDE]` asks for no motion. Read now and again each time
//! the file is written or replaced. Without the file, or a value it can read: dark, with motion.
//!
//! From ryos's tally (dark.zig).

const std = @import("std");
const zui = @import("zui");
const Color = zui.draw.Color;
const glow = zui.draw.glow;
const sys = zui.os.sys;
const linux = std.os.linux;

pub const Palette = struct {
    /// The files, the bar and the foot.
    canvas: Color,
    /// The side and the preview.
    rail: Color,
    /// What lies on the light.
    solid: Color,
    /// Between the parts of the window.
    line: Color,
    /// Round a menu and a field, and the short upright lines between buttons.
    edge: Color,
    /// Under the headings: fainter than `line`.
    fine: Color,
    ink: Color,
    label: Color,
    secondary: Color,
    faint: Color,
    /// Under the pointer.
    hover: Color,
    /// Pressed, or switched on.
    button: Color,
    /// The orange: the line in front of what is picked, the place shown, what goes on.
    hot: Color,
    /// Letters on it.
    hot_ink: Color,
    /// Behind what is picked, and the place shown.
    picked: Color,
    /// Bars that say how much.
    cool: Color,
    popup: Color,
    shadow: Color,

    /// The edge of what lies over the window, as see-through as the rest of it: one pixel at every
    /// scale, lit from above.
    pub fn raised(c: *const Palette, a: f32) zui.draw.Border {
        // On a light one the shadow already hides half of what is faint.
        var b: zui.draw.Border = .lit(c.popup, if (c == &light) 0.6 else 0.4);
        b.color.a *= a;
        b.bottom.?.a *= a;
        return b;
    }
    /// Over a picture's outermost pixels: keeps it apart from a background of its own colour.
    pub fn outline(c: *const Palette) zui.draw.Border {
        return .{ .width = zui.draw.Border.hairline, .color = c.ink.withAlpha(0.14) };
    }
};

/// The Glow look's, as in Tally and Watchtower. Grey words are a step clearer than there in the dark: here
/// they are most of what is read.
pub const dark: Palette = palette(&glow.dark, .{
    .rail = .hex(0x14151b),
    .secondary = .hex(0xb1b5c6),
    .faint = .hex(0xa1a5b6),
    .button = alpha(0xffffff, 0x18),
    .shadow = alpha(0x050508, 0x52),
});

pub const light: Palette = palette(&glow.light, .{
    .rail = .hex(0xe9ecf3),
    .secondary = .hex(0x555b6c),
    .faint = .hex(0x5d6476),
    .button = alpha(0x101632, 0x16),
    .shadow = alpha(0x101632, 0x24),
});

fn palette(c: *const glow.Colors, own: struct { rail: Color, secondary: Color, faint: Color, button: Color, shadow: Color }) Palette {
    return .{
        .canvas = c.bg,
        .rail = own.rail,
        .solid = c.flat,
        .line = c.hair.withAlpha(0.8),
        .edge = c.hair,
        .fine = c.hair.withAlpha(0.5),
        .ink = c.ink,
        .label = c.txt,
        .secondary = own.secondary,
        .faint = own.faint,
        .hover = c.fade,
        .button = own.button,
        .hot = c.hot,
        .hot_ink = c.hot_ink,
        .picked = c.sel,
        .cool = c.cool,
        .popup = c.pop,
        .shadow = own.shadow,
    };
}

fn alpha(rgb: u24, a: u8) Color {
    return .hexAlpha(rgb, @as(f32, @floatFromInt(a)) / 255);
}

/// What the desktop asks for.
pub const Look = struct {
    dark: bool = true,
    /// Nothing moves.
    still: bool = false,

    pub fn colors(l: Look) *const Palette {
        return if (l.dark) &dark else &light;
    }
};

/// What kdeglobals' text asks for.
pub fn parse(words: []const u8) Look {
    var l: Look = .{};
    var section: []const u8 = "";
    var lines = std.mem.tokenizeScalar(u8, words, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len >= 2 and line[0] == '[' and line[line.len - 1] == ']') {
            section = line[1 .. line.len - 1];
            continue;
        }
        const key, const value = std.mem.cutScalar(u8, line, '=') orelse continue;
        const k = std.mem.trim(u8, key, " \t");
        const v = std.mem.trim(u8, value, " \t");
        if (std.mem.eql(u8, section, "Colors:Window") and std.mem.eql(u8, k, "BackgroundNormal")) l.dark = isDark(v) orelse true;
        if (std.mem.eql(u8, section, "KDE") and std.mem.eql(u8, k, "AnimationDurationFactor")) l.still = (std.fmt.parseFloat(f32, v) catch 1) == 0;
    }
    return l;
}

/// Whether "21,21,21" is a dark colour.
fn isDark(value: []const u8) ?bool {
    var parts = std.mem.splitScalar(u8, value, ',');
    // WCAG's relative luminance: below the middle grey's is dark.
    var l: f32 = 0;
    for ([3]f32{ 0.2126, 0.7152, 0.0722 }) |w| {
        const n = std.fmt.parseInt(u8, std.mem.trim(u8, parts.next() orelse return null, " "), 10) catch return null;
        const c = @as(f32, @floatFromInt(n)) / 255;
        l += w * (if (c <= 0.04045) c / 12.92 else std.math.pow(f32, (c + 0.055) / 1.055, 2.4));
    }
    return l < 0.18;
}

/// Reads kdeglobals now, and again whenever the config folder says it changed.
pub const Watch = struct {
    /// The config folder (`$XDG_CONFIG_HOME` or ~/.config).
    folder: ?sys.Path = null,
    fd: sys.fd_t = -1,
    now: Look = .{},

    pub fn init(env: sys.Environ) Watch {
        const folder: ?sys.Path = if (env.folder("XDG_CONFIG_HOME")) |c| sys.Path.join(&.{c}) catch null else if (env.folder("HOME")) |h| sys.Path.join(&.{ h, ".config" }) catch null else null;
        return in(folder orelse return .{});
    }

    /// Watches kdeglobals in `folder`.
    pub fn in(folder: sys.Path) Watch {
        var w: Watch = .{ .folder = folder };
        // Watched before it is read, so a change in between isn't missed.
        if (sys.check(linux.inotify_init1(linux.IN.NONBLOCK | linux.IN.CLOEXEC))) |fd| {
            w.fd = @intCast(fd);
            // KDE replaces the file (a rename into the folder); an editor may write it in place.
            _ = linux.inotify_add_watch(w.fd, w.folder.?.z(), linux.IN.MOVED_TO | linux.IN.CLOSE_WRITE | linux.IN.DELETE | linux.IN.MOVED_FROM | linux.IN.ONLYDIR);
        } else |_| {}
        w.now = w.read();
        return w;
    }

    pub fn deinit(w: *Watch) void {
        if (w.fd >= 0) sys.close(w.fd);
        w.fd = -1;
    }

    /// Something changed in the folder: reads the file again. True if it asks for something else.
    pub fn again(w: *Watch) bool {
        var buf: [4096]u8 align(8) = undefined;
        while ((sys.read(w.fd, &buf) catch 0) > 0) {}
        const was = w.now;
        w.now = w.read();
        return !std.meta.eql(w.now, was);
    }

    fn read(w: *const Watch) Look {
        const path = sys.Path.join(&.{ w.folder.?.slice(), "kdeglobals" }) catch return .{};
        const fd = sys.open(path.z(), .{ .CLOEXEC = true }, 0) catch return .{};
        defer sys.close(fd);
        // 64 KiB is far more than it ever holds.
        var buf: [64 << 10]u8 = undefined;
        var n: usize = 0;
        while (n < buf.len) {
            const got = sys.read(fd, buf[n..]) catch return .{};
            if (got == 0) break;
            n += got;
        }
        return parse(buf[0..n]);
    }
};

test "kdeglobals says dark or light, and still" {
    const eq = std.testing.expectEqual;
    try eq(Look{ .dark = true }, parse("[General]\nfont=Inter,10\n\n[Colors:Window]\nBackgroundAlternate=250,250,250\nBackgroundNormal=21,21,21\n"));
    try eq(Look{ .dark = false }, parse("[Colors:Window]\r\nBackgroundNormal = 239,240,241\r\n"));
    // Only the window's own; a value it can't read, or none: dark.
    try eq(Look{}, parse("[Colors:View]\nBackgroundNormal=255,255,255\n"));
    try eq(Look{}, parse("[Colors:Window]\nBackgroundNormal=212,oops,4\n"));
    try eq(Look{}, parse(""));
    try eq(Look{ .still = true }, parse("[KDE]\nAnimationDurationFactor=0\n"));
    try eq(Look{}, parse("[KDE]\nAnimationDurationFactor=0.5\n"));
}

test "the colours follow kdeglobals as it is replaced, changed and deleted" {
    const testing_dir = zui.os.private_file.testing_dir;
    const dir = try testing_dir.make("buzz-look");
    defer testing_dir.removeTree(dir.slice()) catch {};
    const path = try sys.Path.join(&.{ dir.slice(), "kdeglobals" });
    const replace = zui.os.private_file.replace;
    var w: Watch = .in(dir);
    defer w.deinit();
    try std.testing.expect(w.now.dark);
    try replace(path.slice(), "[Colors:Window]\nBackgroundNormal=239,240,241\n");
    try std.testing.expect(w.again() and !w.now.dark);
    try std.testing.expectEqual(light.canvas, w.now.colors().canvas);
    try std.testing.expect(!w.again());
    try sys.unlink(path.z());
    try std.testing.expect(w.again() and w.now.dark);
}
