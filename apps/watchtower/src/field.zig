//! One line of text being typed.

const std = @import("std");
const input = @import("zui").input;

pub const Field = struct {
    words: std.ArrayList(u8) = .empty,
    caret: usize = 0,
    /// The other end of what is selected.
    mark: usize = 0,

    pub fn deinit(f: *Field, gpa: std.mem.Allocator) void {
        f.words.deinit(gpa);
    }
    /// Starts with `words`, its first `pick` bytes selected.
    pub fn set(f: *Field, gpa: std.mem.Allocator, words: []const u8, pick: usize) void {
        f.words.clearRetainingCapacity();
        f.words.appendSlice(gpa, words) catch {};
        f.mark = 0;
        f.caret = @min(pick, f.words.items.len);
    }
    pub fn range(f: *const Field) [2]usize {
        return .{ @min(f.caret, f.mark), @max(f.caret, f.mark) };
    }
    pub fn put(f: *Field, gpa: std.mem.Allocator, s: []const u8) void {
        if (!std.unicode.utf8ValidateSlice(s)) return;
        const r = f.range();
        f.words.replaceRange(gpa, r[0], r[1] - r[0], s) catch return;
        f.caret = r[0] + s.len;
        f.mark = f.caret;
    }
    /// The most bytes a paste makes it.
    const most = 1000;

    /// Puts in what was copied somewhere: a field has one line, so the end of one becomes a space.
    /// As much of it as fits.
    pub fn paste(f: *Field, gpa: std.mem.Allocator, s: []const u8) void {
        const r = f.range();
        const room = most -| (f.words.items.len - (r[1] - r[0]));
        var buf: [most]u8 = undefined;
        var n: usize = 0;
        const t = std.mem.trimEnd(u8, s, "\r\n");
        var i: usize = 0;
        while (i < t.len) {
            const len = std.unicode.utf8ByteSequenceLength(t[i]) catch 1;
            const all = t[i..@min(t.len, i + len)];
            i += all.len;
            // Not a letter at all.
            if (!std.unicode.utf8ValidateSlice(all)) continue;
            const letter = if (all.len == 1 and std.ascii.isControl(all[0])) " " else all;
            if (all[0] == '\n' and i > 1 and t[i - 2] == '\r') continue;
            if (n + letter.len > room) break;
            @memcpy(buf[n..][0..letter.len], letter);
            n += letter.len;
        }
        if (n > 0) f.put(gpa, buf[0..n]);
    }
    fn back(f: *const Field, word: bool) usize {
        var i = f.caret;
        const s = f.words.items;
        if (word) {
            while (i > 0 and !std.ascii.isAlphanumeric(s[i - 1]) and s[i - 1] < 0x80) i -= 1;
            while (i > 0 and (std.ascii.isAlphanumeric(s[i - 1]) or s[i - 1] >= 0x80)) i -= 1;
            return i;
        }
        if (i > 0) i -= 1;
        while (i > 0 and s[i] & 0xc0 == 0x80) i -= 1;
        return i;
    }
    fn ahead(f: *const Field, word: bool) usize {
        var i = f.caret;
        const s = f.words.items;
        if (word) {
            while (i < s.len and !std.ascii.isAlphanumeric(s[i]) and s[i] < 0x80) i += 1;
            while (i < s.len and (std.ascii.isAlphanumeric(s[i]) or s[i] >= 0x80)) i += 1;
            return i;
        }
        if (i < s.len) i += 1;
        while (i < s.len and s[i] & 0xc0 == 0x80) i += 1;
        return i;
    }
    /// A key for it. False: not one it knows.
    pub fn key(f: *Field, gpa: std.mem.Allocator, e: *const input.KeyEvent) bool {
        const word = e.mods.ctrl;
        var to = f.caret;
        switch (e.key) {
            .left => to = f.back(word),
            .right => to = f.ahead(word),
            .home => to = 0,
            .end => to = f.words.items.len,
            .backspace, .delete => {
                if (f.caret == f.mark) f.mark = if (e.key == .backspace) f.back(word) else f.ahead(word);
                f.put(gpa, "");
                return true;
            },
            else => {
                if (word and e.isKey(.a)) {
                    f.mark = 0;
                    f.caret = f.words.items.len;
                    return true;
                }
                if (word or e.text().len == 0) return false;
                f.put(gpa, e.text());
                return true;
            },
        }
        const r = f.range();
        // Arrows with something selected go to its end, not one letter on.
        if (!e.mods.shift and r[0] != r[1] and !word) {
            if (e.key == .left) to = r[0];
            if (e.key == .right) to = r[1];
        }
        f.caret = to;
        if (!e.mods.shift) f.mark = to;
        return true;
    }
};

const testing = std.testing;

test "what is pasted becomes one line, takes the place of what is picked, and ends somewhere" {
    const gpa = testing.allocator;
    var f: Field = .{};
    defer f.deinit(gpa);
    f.paste(gpa, "one\r\ntwo\nthree\tfour\n\n");
    try testing.expectEqualStrings("one two three four", f.words.items);
    try testing.expectEqual(f.words.items.len, f.caret);
    f.mark = 4;
    f.caret = 7;
    f.paste(gpa, "zw\xffölf\xc3");
    try testing.expectEqualStrings("one zwölf three four", f.words.items);
    try testing.expectEqual(@as(usize, 10), f.caret);
    // Nothing to put in: what is picked stays.
    f.mark = 0;
    f.paste(gpa, "\n");
    try testing.expectEqualStrings("one zwölf three four", f.words.items);
    f.mark = 0;
    f.caret = f.words.items.len;
    f.paste(gpa, &@as([4000]u8, @splat('x')));
    try testing.expectEqual(@as(usize, 1000), f.words.items.len);
    f.paste(gpa, "y");
    try testing.expectEqual(@as(usize, 1000), f.words.items.len);
    // Never half a letter.
    f.set(gpa, "", 0);
    f.paste(gpa, "a" ++ @as([1000]u8, @bitCast(@as([500][2]u8, @splat("ö".*)))));
    try testing.expectEqual(@as(usize, 999), f.words.items.len);
    try testing.expect(std.unicode.utf8ValidateSlice(f.words.items));
}
