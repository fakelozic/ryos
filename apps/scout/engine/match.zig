//! How well a name fits what was typed.

const std = @import("std");

pub const max_words = 8;

pub inline fn small(c: u8) u8 {
    return if (c >= 'A' and c <= 'Z') c + 32 else c;
}

/// What was typed, in small letters, cut into words at spaces and "/".
pub const Words = struct {
    all: [max_words][]const u8 = undefined,
    count: usize = 0,

    pub fn of(a: std.mem.Allocator, typed: []const u8) !Words {
        const text = try a.alloc(u8, typed.len);
        for (text, typed) |*t, c| t.* = if (c <= ' ' or c == '/') ' ' else small(c);
        var w: Words = .{};
        var it = std.mem.tokenizeScalar(u8, text, ' ');
        while (it.next()) |word| {
            w.all[w.count] = word;
            w.count += 1;
            if (w.count == max_words) break;
        }
        return w;
    }
    pub inline fn slice(w: *const Words) []const []const u8 {
        return w.all[0..w.count];
    }
    /// One bit for each word.
    pub fn bits(w: *const Words) u8 {
        return @intCast((@as(u16, 1) << @intCast(w.count)) - 1);
    }
    pub fn dotted(w: *const Words) bool {
        return w.count > 0 and w.all[0][0] == '.';
    }
};

// How good one word's place in a name is.
pub const whole = 100;
pub const first_word = 80;
pub const front = 70;
pub const full_word = 60;
pub const word_front = 50;
pub const inside = 20;
pub const letter_inside = 5;
/// Only in the name of a folder it is in.
pub const above = 15;
/// All of the name of a folder it is in.
pub const above_whole = 35;

inline fn letter(c: u8) bool {
    return std.ascii.isAlphabetic(c) or c >= 128;
}
const digit = std.ascii.isDigit;
const capital = std.ascii.isUpper;

/// Whether a word starts at `p`: after a sign, a small letter before a big one, or where digits
/// and letters meet.
pub inline fn starts(name: []const u8, p: usize) bool {
    if (p == 0) return true;
    const x = name[p - 1];
    const y = name[p];
    if (!letter(x) and !digit(x)) return true;
    if (capital(y) and !capital(x)) return true;
    return digit(x) != digit(y);
}

pub fn same(a: []const u8, word: []const u8) bool {
    for (a, word) |x, y| if (small(x) != y) return false;
    return true;
}

/// The best place of `word` in `name`, 0 when it isn't there.
pub fn place(name: []const u8, word: []const u8) i32 {
    const n = word.len;
    if (n == 0 or name.len < n) return 0;
    var best: i32 = 0;
    for (0..name.len - n + 1) |p| {
        if (small(name[p]) != word[0] or !same(name[p + 1 ..][0 .. n - 1], word[1..])) continue;
        const rest = name[p + n ..];
        const ends = rest.len == 0 or (!letter(rest[0]) and !digit(rest[0]));
        const got: i32 = if (p == 0)
            (if (rest.len == 0 or (rest[0] == '.' and std.mem.findScalar(u8, rest[1..], '.') == null)) whole else if (ends) first_word else front)
        else if (starts(name, p))
            (if (ends) full_word else word_front)
        else if (n == 1) letter_inside else inside;
        best = @max(best, got);
        if (best >= front) return best;
    }
    return best;
}

/// Which words are in the name, and the sum of how good their places are.
pub inline fn places(name: []const u8, w: *const Words) struct { u8, i32 } {
    var bits: u8 = 0;
    var sum: i32 = 0;
    for (w.slice(), 0..) |word, i| {
        const got = place(name, word);
        if (got > 0) bits |= @as(u8, 1) << @intCast(i);
        sum += got;
    }
    return .{ bits, sum };
}

/// The first letters of the name's words: "vsc" for "Visual Studio Code".
pub fn initials(name: []const u8, word: []const u8) bool {
    if (word.len < 2) return false;
    var k: usize = 0;
    for (name, 0..) |c, p| if (starts(name, p) and letter(c)) {
        if (small(c) != word[k]) return false;
        k += 1;
        if (k == word.len) return true;
    };
    return false;
}

/// Whether `word` is the front of a word in the name with one slip: a letter wrong, missing, too
/// many, or two swapped.
pub fn slip(name: []const u8, word: []const u8) bool {
    if (word.len < 4) return false;
    for (name, 0..) |c, p| if (starts(name, p) and small(c) == word[0] and near(name[p..], word)) return true;
    return false;
}

fn frontIs(name: []const u8, at: usize, word: []const u8) bool {
    return at + word.len <= name.len and same(name[at..][0..word.len], word);
}

fn near(name: []const u8, word: []const u8) bool {
    var k: usize = 1;
    while (k < word.len and k < name.len and small(name[k]) == word[k]) k += 1;
    if (k == word.len) return true;
    // One too many, one missing, one wrong, two swapped.
    if (frontIs(name, k, word[k + 1 ..]) or frontIs(name, k + 1, word[k..]) or frontIs(name, k + 1, word[k + 1 ..])) return true;
    return k + 1 < word.len and k + 1 < name.len and small(name[k]) == word[k + 1] and small(name[k + 1]) == word[k] and frontIs(name, k + 2, word[k + 2 ..]);
}
