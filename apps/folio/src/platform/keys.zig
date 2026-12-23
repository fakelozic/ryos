//! zui's key events in the editor's terms (`core.Input`). Typed text never comes from here: it
//! comes from the seat's commits (xkb and Compose), so a dead key or a Compose sequence types
//! what the person's layout says. This file gives only the keys that type nothing, and chords.
//!
//!   - Escape, Enter, Backspace, Delete, Tab, the arrows, Home, End, Page Up and Page Down become
//!     `.key{ .named }`, with the modifiers held, and so does F1. The keypad's own keys count too.
//!   - A key with Ctrl, Alt or Super becomes `.key{ .char = label }`: the key's Latin letter in
//!     lower case (`KeyEvent.label`), so Ctrl+R is Ctrl+R on any layout. Such chords type
//!     nothing (the seat gives no commit for them).
//!   - Anything else is null: its text, if any, comes as a commit.

const std = @import("std");
const zui = @import("zui");
const core = @import("core");

const input = zui.input;
const keysym = input.keys.keysym;
const Named = core.input.Named;

/// The keypad's keys with Num Lock off (xkbcommon-keysyms.h).
const kp_home = 0xff95;
const kp_left = 0xff96;
const kp_up = 0xff97;
const kp_right = 0xff98;
const kp_down = 0xff99;
const kp_page_up = 0xff9a;
const kp_page_down = 0xff9b;
const kp_end = 0xff9c;
const kp_delete = 0xff9f;
const f1 = 0xffbe;

/// What a key going down means to the editor, or null when it means nothing by itself.
pub fn translate(k: *const input.KeyEvent) ?core.Input {
    if (!k.down()) return null;
    const mods: core.input.Mods = .{ .ctrl = k.mods.ctrl, .alt = k.mods.alt, .shift = k.mods.shift, .super = k.mods.super };
    if (named(k)) |n| return .{ .key = .{ .named = n, .mods = mods } };
    if (k.mods.ctrl or k.mods.alt or k.mods.super) {
        const c = if (k.label != keysym.none) k.label else positionalLetter(k.key) orelse return null;
        if (c > 0x10ffff) return null;
        return core.Input.chord(@intCast(c), mods);
    }
    return null;
}

fn named(k: *const input.KeyEvent) ?Named {
    if (k.sym != keysym.none) return switch (k.sym) {
        keysym.escape => .escape,
        keysym.enter, keysym.kp_enter => .enter,
        keysym.backspace => .backspace,
        keysym.delete, kp_delete => .delete,
        keysym.tab, keysym.left_tab => .tab,
        keysym.left, kp_left => .left,
        keysym.right, kp_right => .right,
        keysym.up, kp_up => .up,
        keysym.down, kp_down => .down,
        keysym.home, kp_home => .home,
        keysym.end, kp_end => .end,
        keysym.page_up, kp_page_up => .page_up,
        keysym.page_down, kp_page_down => .page_down,
        f1 => .f1,
        else => null,
    };
    // Positional mode (no libxkbcommon): by the key's place.
    return switch (k.key) {
        .escape => .escape,
        .enter, .kp_enter => .enter,
        .backspace => .backspace,
        .delete => .delete,
        .tab => .tab,
        .left => .left,
        .right => .right,
        .up => .up,
        .down => .down,
        .home => .home,
        .end => .end,
        .page_up => .page_up,
        .page_down => .page_down,
        .f1 => .f1,
        else => null,
    };
}

/// The US letter at a key's place, for chords when the layout gives no Latin label.
fn positionalLetter(key: input.keys.Key) ?u21 {
    const l = key.letter() orelse return null;
    return @intCast(l);
}

test "named keys, chords by label, and plain letters left to the commit" {
    var k: input.KeyEvent = .{ .key = .escape, .state = .pressed, .sym = keysym.escape };
    try std.testing.expectEqual(Named.escape, translate(&k).?.key.named.?);
    k = .{ .key = .kp_4, .state = .repeated, .sym = kp_left };
    try std.testing.expectEqual(Named.left, translate(&k).?.key.named.?);
    k = .{ .key = .r, .state = .pressed, .sym = 'r', .label = 'r', .mods = .{ .ctrl = true } };
    const chord = translate(&k).?.key;
    try std.testing.expectEqual(@as(u21, 'r'), chord.char);
    try std.testing.expect(chord.mods.ctrl and chord.named == null);
    // F1, with xkb and without.
    k = .{ .key = .f1, .state = .pressed, .sym = f1 };
    try std.testing.expectEqual(Named.f1, translate(&k).?.key.named.?);
    k = .{ .key = .f1, .state = .pressed };
    try std.testing.expectEqual(Named.f1, translate(&k).?.key.named.?);
    // A plain letter types through the commit, not here.
    k = .{ .key = .r, .state = .pressed, .sym = 'r', .label = 'r' };
    try std.testing.expect(translate(&k) == null);
    // Releases mean nothing.
    k = .{ .key = .escape, .state = .released, .sym = keysym.escape };
    try std.testing.expect(translate(&k) == null);
    // Positional mode still knows Escape and Ctrl+S.
    k = .{ .key = .escape, .state = .pressed };
    try std.testing.expectEqual(Named.escape, translate(&k).?.key.named.?);
    k = .{ .key = .s, .state = .pressed, .mods = .{ .ctrl = true } };
    try std.testing.expectEqual(@as(u21, 's'), translate(&k).?.key.char);
}
