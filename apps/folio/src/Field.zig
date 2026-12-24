//! One line of text being typed in a dialog.

const std = @import("std");
const core = @import("core");

const Field = @This();

/// As long as a path can be.
pub const most = 4096;

text: std.ArrayList(u8) = .empty,
/// Where the next character goes, in bytes. Always between characters.
caret: usize = 0,
/// How far the text is moved to the left so that the caret is in view, in pixels. The drawing keeps it.
scroll: f32 = 0,

pub fn deinit(f: *Field, gpa: std.mem.Allocator) void {
    f.text.deinit(gpa);
    f.* = undefined;
}

pub fn set(f: *Field, gpa: std.mem.Allocator, words: []const u8) error{OutOfMemory}!void {
    f.text.clearRetainingCapacity();
    f.caret = 0;
    try f.insert(gpa, words);
}

/// Adds what was typed or pasted: its first line, as far as it fits. Odd bytes are left out.
pub fn insert(f: *Field, gpa: std.mem.Allocator, words: []const u8) error{OutOfMemory}!void {
    var i: usize = 0;
    while (i < words.len) {
        const n = std.unicode.utf8ByteSequenceLength(words[i]) catch {
            i += 1;
            continue;
        };
        if (i + n > words.len) return;
        const c = words[i..][0..n];
        i += n;
        if (c[0] == '\n' or c[0] == '\r') return;
        if (c[0] < ' ' or c[0] == 0x7f or !std.unicode.utf8ValidateSlice(c)) continue;
        if (f.text.items.len + n > most) return;
        try f.text.insertSlice(gpa, f.caret, c);
        f.caret += n;
    }
}

/// Does what `k` means in a line of text. True when the text changed.
pub fn key(f: *Field, k: core.Input.Key) bool {
    const t = &f.text;
    if (k.named) |n| switch (n) {
        .left => f.caret = if (k.mods.ctrl) f.wordBack() else f.back(),
        .right => f.caret = if (k.mods.ctrl) f.wordOn() else f.on(),
        .home => f.caret = 0,
        .end => f.caret = t.items.len,
        .backspace => return f.cut(if (k.mods.ctrl) f.wordBack() else f.back(), f.caret),
        .delete => return f.cut(f.caret, if (k.mods.ctrl) f.wordOn() else f.on()),
        else => {},
    } else if (k.mods.ctrl and !k.mods.alt and !k.mods.super) switch (k.char) {
        'w' => return f.cut(f.wordBack(), f.caret),
        'u' => return f.cut(0, f.caret),
        'h' => return f.cut(f.back(), f.caret),
        'a' => f.caret = 0,
        'e' => f.caret = t.items.len,
        else => {},
    };
    return false;
}

/// Leaves the first `n` bytes.
pub fn keep(f: *Field, n: usize) void {
    f.text.shrinkRetainingCapacity(n);
    f.caret = @min(f.caret, n);
}

fn cut(f: *Field, from: usize, to: usize) bool {
    if (from == to) return false;
    f.text.replaceRangeAssumeCapacity(from, to - from, "");
    f.caret = from;
    return true;
}

fn back(f: *const Field) usize {
    return core.grapheme.prev(core.grapheme.Flat{ .text = f.text.items }, f.caret);
}

fn on(f: *const Field) usize {
    return core.grapheme.next(core.grapheme.Flat{ .text = f.text.items }, f.caret);
}

/// Words end at blanks and slashes: one goes at a time from a path.
fn apart(c: u8) bool {
    return c == ' ' or c == '/';
}

fn wordBack(f: *const Field) usize {
    var i = f.caret;
    while (i > 0 and apart(f.text.items[i - 1])) i -= 1;
    while (i > 0 and !apart(f.text.items[i - 1])) i -= 1;
    return i;
}

fn wordOn(f: *const Field) usize {
    var i = f.caret;
    const s = f.text.items;
    while (i < s.len and apart(s[i])) i += 1;
    while (i < s.len and !apart(s[i])) i += 1;
    return i;
}

test "typing, moving and deleting go by whole characters" {
    const gpa = std.testing.allocator;
    var f: Field = .{};
    defer f.deinit(gpa);
    try f.set(gpa, "journal/cafe\u{301} no\tte.md\nrest");
    try std.testing.expectEqualStrings("journal/cafe\u{301} note.md", f.text.items);
    try std.testing.expect(f.key(.{ .named = .backspace, .mods = .{ .ctrl = true } }));
    try std.testing.expectEqualStrings("journal/cafe\u{301} ", f.text.items);
    try std.testing.expect(!f.key(.{ .named = .left }));
    try std.testing.expect(f.key(.{ .named = .backspace }));
    try std.testing.expectEqualStrings("journal/caf ", f.text.items);
    try std.testing.expect(f.key(.{ .char = 'w', .mods = .{ .ctrl = true } }));
    try std.testing.expectEqualStrings("journal/ ", f.text.items);
    _ = f.key(.{ .named = .home });
    try std.testing.expect(!f.key(.{ .named = .backspace }));
    try std.testing.expect(f.key(.{ .named = .delete, .mods = .{ .ctrl = true } }));
    try std.testing.expectEqualStrings("/ ", f.text.items);
    try f.insert(gpa, "\xff\xc3");
    try f.insert(gpa, "é");
    try std.testing.expectEqualStrings("é/ ", f.text.items);
}
