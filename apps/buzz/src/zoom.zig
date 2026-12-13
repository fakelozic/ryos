//! The whole window bigger or smaller at once, as Chromium zooms a page: Ctrl with + or =, Ctrl
//! with -, Ctrl+0 back to 100 %, and Ctrl with the wheel. Text, icons and rows all grow together,
//! because the window is drawn at a bigger scale, not laid out again. The level is kept in
//! `$XDG_CONFIG_HOME/buzz/zoom` for the next window.

const std = @import("std");
const zui = @import("zui");

const input = zui.input;
const draw = zui.draw;

/// Chromium's steps around 100 %, from two thirds to three times.
pub const levels = [_]f32{ 0.67, 0.75, 0.8, 0.9, 1, 1.1, 1.25, 1.5, 1.75, 2, 2.5, 3 };

pub const Ask = enum { in, out, reset };

/// What key `e` asks of the zoom, if anything. Ctrl must be held, and not Alt. The key that types
/// `+` or `=` zooms in (`=` because US and French layouts need Shift for `+`), the one that types
/// `-` zooms out, and 0 goes back to 100 %; the keypad's signs too. Without a keysym (no
/// libxkbcommon) the keys go by their US places.
pub fn keyAsks(e: *const input.KeyEvent) ?Ask {
    if (!e.mods.ctrl or e.mods.alt or !e.down()) return null;
    switch (e.key) {
        .kp_plus => return .in,
        .kp_minus => return .out,
        .digit_0, .kp_0 => return .reset,
        else => {},
    }
    if (e.sym == input.keys.keysym.none) return switch (e.key) {
        .equal => .in,
        .minus => .out,
        else => null,
    };
    return switch (e.sym) {
        '+', '=', kp_add => .in,
        '-', '_', kp_subtract => .out,
        '0' => .reset,
        else => null,
    };
}

/// `XK_KP_Add`, `XK_KP_Subtract`: the keypad's signs on any key that types them.
const kp_add: input.Keysym = 0xffab;
const kp_subtract: input.Keysym = 0xffad;

/// The level after `now` in the direction asked.
pub fn next(now: f32, ask: Ask) f32 {
    switch (ask) {
        .reset => return 1,
        .in => {
            for (levels) |l| if (l > now + 0.001) return l;
            return levels[levels.len - 1];
        },
        .out => {
            var i = levels.len;
            while (i > 0) {
                i -= 1;
                if (levels[i] < now - 0.001) return levels[i];
            }
            return levels[0];
        },
    }
}

/// The window's scale times the zoom: what the window is drawn at.
pub fn scaled(s: draw.Scale, zoom: f32) draw.Scale {
    return .{ .per120 = @max(1, @as(u32, @intFromFloat(@round(@as(f32, @floatFromInt(s.per120)) * zoom)))) };
}

/// A saved level, written as a percentage ("125"). Null when it isn't one of `levels`.
pub fn parse(bytes: []const u8) ?f32 {
    const n = std.fmt.parseInt(u32, std.mem.trim(u8, bytes, " \t\r\n"), 10) catch return null;
    for (levels) |l| if (percent(l) == n) return l;
    return null;
}

/// The level as a whole percentage.
pub fn percent(zoom: f32) u32 {
    return @intFromFloat(@round(zoom * 100));
}

fn press(key: input.Key, sym: input.Keysym, ctrl: bool) input.KeyEvent {
    return .{ .key = key, .state = .pressed, .sym = sym, .mods = .{ .ctrl = ctrl } };
}

test "Ctrl with the keys that type + = - 0, and the keypad, zoom; nothing else does" {
    try std.testing.expectEqual(Ask.in, keyAsks(&press(.equal, '=', true)).?);
    try std.testing.expectEqual(Ask.in, keyAsks(&press(.equal, '+', true)).?);
    try std.testing.expectEqual(Ask.in, keyAsks(&press(.kp_plus, kp_add, true)).?);
    try std.testing.expectEqual(Ask.out, keyAsks(&press(.minus, '-', true)).?);
    try std.testing.expectEqual(Ask.out, keyAsks(&press(.kp_minus, kp_subtract, true)).?);
    try std.testing.expectEqual(Ask.reset, keyAsks(&press(.digit_0, '0', true)).?);
    // German: + has a key of its own, right of ß.
    try std.testing.expectEqual(Ask.in, keyAsks(&press(.right_bracket, '+', true)).?);
    // No keysyms: US places.
    try std.testing.expectEqual(Ask.in, keyAsks(&press(.equal, input.keys.keysym.none, true)).?);
    try std.testing.expect(keyAsks(&press(.equal, '=', false)) == null);
    try std.testing.expect(keyAsks(&press(.a, 'a', true)) == null);
    var alt = press(.equal, '=', true);
    alt.mods.alt = true;
    try std.testing.expect(keyAsks(&alt) == null);
}

test "the steps go through Chromium's levels and stop at the ends" {
    try std.testing.expectEqual(@as(f32, 1.1), next(1, .in));
    try std.testing.expectEqual(@as(f32, 0.9), next(1, .out));
    try std.testing.expectEqual(@as(f32, 3), next(3, .in));
    try std.testing.expectEqual(@as(f32, 0.67), next(0.67, .out));
    try std.testing.expectEqual(@as(f32, 1), next(2.5, .reset));
    var z: f32 = 1;
    for (0..20) |_| z = next(z, .in);
    try std.testing.expectEqual(@as(f32, 3), z);
}

test "a saved level comes back; anything else is ignored" {
    try std.testing.expectEqual(@as(f32, 1.25), parse("125\n").?);
    try std.testing.expectEqual(@as(f32, 0.67), parse("67").?);
    try std.testing.expect(parse("123") == null);
    try std.testing.expect(parse("big") == null);
    try std.testing.expectEqual(@as(u32, 175), percent(1.75));
    try std.testing.expectEqual(@as(u32, 150), scaled(.one, 1.25).per120);
    try std.testing.expectEqual(@as(u32, 300), scaled(.whole(2), 1.25).per120);
}
