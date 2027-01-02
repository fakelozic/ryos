//! The colour themes as a terminal uses them. They are in `shared/themes`, for all our apps. What a theme doesn't say here
//! (a button's plate, a line) is mixed from its background and its letters.

const std = @import("std");
const zui = @import("zui");

const themes = @import("shared").themes;
const Color = zui.draw.Color;

pub const Scheme = struct {
    /// What the list calls it.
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

/// The themes, as every app of ours has them (`shared/themes`), for a terminal.
pub const all: [themes.all.len]Scheme = blk: {
    @setEvalBranchQuota(10_000);
    var out: [themes.all.len]Scheme = undefined;
    for (&out, themes.all) |*s, t| s.* = .{ .name = t.name, .background = t.bg, .foreground = t.text, .accent = t.accent, .quiet = t.blue, .selection = t.sel, .ansi = t.ansi };
    break :blk out;
};
/// What the settings call each of them.
pub const ids: [all.len][]const u8 = blk: {
    var out: [all.len][]const u8 = undefined;
    for (&out, themes.all) |*to, t| to.* = t.id;
    break :blk out;
};
pub const indexOf = themes.indexOf;
pub const glow = all[indexOf("glow").?];

/// RyOS's own: as light or dark as the desktop, and in the desktop's colours where it says which.
pub fn of(desk: zui.dbus.look.Look) Scheme {
    var s = all[indexOf(if (desk.dark) "glow" else "glow-light").?];
    const c: zui.draw.glow.Accent = if (desk.colors) |own| .from(own) else zui.draw.glow.softBlue(desk.dark);
    s.accent = c.hot;
    s.quiet = c.cool;
    return s;
}

pub fn isLight(color: u24) bool {
    const c: Color = .hex(color);
    return 0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b > 0.5;
}

test "what was found can be read in every scheme" {
    for (&all) |*s| {
        try std.testing.expect(zui.draw.color.contrast(.hex(s.background), .hex(s.accent)) >= 4.5);
        try std.testing.expect(zui.draw.color.contrast(.hex(s.foreground), s.found()) >= 4.5);
    }
}
