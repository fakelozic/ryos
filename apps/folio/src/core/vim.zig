//! Vim's Normal and Visual keys as commands. `parse` gets every key pressed since the last command
//! and says what they are: a whole command, the start of one, or nothing. It never sees the text,
//! so half a command can't touch it.

const std = @import("std");
const Key = @import("input.zig").Input.Key;
const motion = @import("motion.zig");
const object = @import("object.zig");

pub const Op = enum { delete, change, yank };

pub const Motion = union(enum) {
    left,
    right,
    /// Backspace and Space go on over a line's edge.
    back,
    space,
    up,
    down,
    /// `gj` `gk`: rows as they are shown.
    row_down,
    row_up,
    word: Word,
    word_back: Word,
    word_end: Word,
    word_end_back: Word,
    line_start,
    first_text,
    line_end,
    /// `gg`: a count is a line.
    first_line,
    last_line,
    /// `%`: a count is a percentage.
    match,
    find: motion.Find,
    find_again: struct { reverse: bool },
    paragraph: struct { forward: bool },
    /// Enter, `+`, `-`, `_`: the first text of a line.
    next_line,
    previous_line,
    this_line,
    search_next: struct { reverse: bool },
    /// `*` `#`.
    search_word: struct { forward: bool },
    /// `/` with an operator waiting, once its text is in.
    search_typed: struct { forward: bool },

    pub const Word = struct { big: bool };
};

pub const Target = union(enum) {
    motion: Motion,
    object: object.Object,
    /// `dd`, `cc`, `yy`.
    lines,
    /// What is selected.
    selection,
    /// The lines the selection touches (Visual `D`, `C`, `Y`).
    selected_lines,
};

pub const InsertAt = enum { here, first_text, after, line_end, below, above };

pub const PlaceRow = enum { top, middle, bottom };

pub const Case = enum { other, lower, upper };

pub const What = union(enum) {
    cancel,
    motion: Motion,
    operate: struct { op: Op, target: Target },
    /// `/` or `?`: the text follows. `op`: an operator waits for it.
    search: struct { forward: bool, op: ?Op = null },
    insert: InsertAt,
    replace: u21,
    join,
    change_case: Case,
    put: struct { after: bool },
    undo,
    redo,
    /// `g-` and `g+`: through every state there was, in the order they were made.
    in_time: struct { back: bool },
    repeat,
    visual: struct { lines: bool },
    reselect,
    /// Visual `o`.
    other_end,
    /// Visual `iw` and the like.
    select: object.Object,
    page: struct { down: bool, half: bool = false },
    place_row: PlaceRow,
    save,
    command_line,
    /// `ZZ` and `ZQ`.
    save_and_quit,
    quit_anyway,
    copy,
    cut,
    paste,
    select_all,
};

pub const Command = struct {
    /// 0: none was typed.
    count: u32 = 0,
    /// The register after `"`; 0: none.
    register: u8 = 0,
    what: What,
};

pub const Parse = union(enum) { command: Command, more, invalid };

pub const max_count = 99_999_999;

const Reader = struct {
    keys: []const Key,
    at: usize = 0,

    fn next(r: *Reader) error{More}!Key {
        if (r.at == r.keys.len) return error.More;
        r.at += 1;
        return r.keys[r.at - 1];
    }

    fn peek(r: *Reader) error{More}!Key {
        if (r.at == r.keys.len) return error.More;
        return r.keys[r.at];
    }

    /// Digits; 0 when there are none. A first `0` isn't one.
    fn count(r: *Reader) error{More}!u32 {
        var n: u32 = 0;
        while (true) {
            const c = plain(try r.peek()) orelse return n;
            if (c < '0' or c > '9' or (c == '0' and n == 0)) return n;
            r.at += 1;
            n = @min(max_count, n *| 10 +| (c - '0'));
        }
    }
};

/// The character of a key that types one, without Ctrl, Alt or Super.
fn plain(k: Key) ?u21 {
    if (k.named != null or k.mods.ctrl or k.mods.alt or k.mods.super) return null;
    return k.char;
}

/// The character a waiting `f` or `r` takes.
fn literal(k: Key) ?u21 {
    if (k.named) |n| return switch (n) {
        .tab => '\t',
        .enter => '\n',
        else => null,
    };
    return plain(k);
}

const Bad = error{ More, Invalid };

pub fn parse(keys: []const Key, visual: bool) Parse {
    std.debug.assert(keys.len > 0);
    // Escape drops whatever was started.
    const last = keys[keys.len - 1];
    if (last.named == .escape or (last.mods.ctrl and last.char == '[')) return .{ .command = .{ .what = .cancel } };
    var r: Reader = .{ .keys = keys };
    const c = read(&r, visual) catch |err| return switch (err) {
        error.More => .more,
        error.Invalid => .invalid,
    };
    return if (r.at == keys.len) .{ .command = c } else .invalid;
}

fn read(r: *Reader, visual: bool) Bad!Command {
    var n = try r.count();
    var register: u8 = 0;
    while (plain(try r.peek()) == '"') {
        r.at += 1;
        const c = plain(try r.next()) orelse return error.Invalid;
        register = switch (c) {
            '"', '0', '_', '+', '*' => @intCast(c),
            else => return error.Invalid,
        };
        n = times(n, try r.count());
    }
    var cmd: Command = .{ .count = n, .register = register, .what = undefined };
    const k = try r.next();
    if (k.named) |name| {
        if (visual and name == .delete) {
            cmd.what = .{ .operate = .{ .op = .delete, .target = .selection } };
        } else cmd.what = switch (name) {
            .page_up => .{ .page = .{ .down = false } },
            .page_down => .{ .page = .{ .down = true } },
            .delete => .{ .operate = .{ .op = .delete, .target = .{ .motion = .right } } },
            else => .{ .motion = try motionOf(r, k) },
        };
        return cmd;
    }
    if (k.mods.alt or k.mods.super) return error.Invalid;
    if (k.mods.ctrl) {
        cmd.what = switch (k.char) {
            'r' => if (visual) return error.Invalid else .redo,
            'y' => .redo,
            'z' => if (k.mods.shift) .redo else .undo,
            's' => .save,
            'd' => .{ .page = .{ .down = true, .half = true } },
            'u' => .{ .page = .{ .down = false, .half = true } },
            'f' => .{ .page = .{ .down = true } },
            'c' => .copy,
            'x' => .cut,
            'v' => .paste,
            'a' => .select_all,
            else => .{ .motion = try motionOf(r, k) },
        };
        return cmd;
    }
    if (visual) switch (k.char) {
        'd', 'x' => cmd.what = .{ .operate = .{ .op = .delete, .target = .selection } },
        'c', 's' => cmd.what = .{ .operate = .{ .op = .change, .target = .selection } },
        'y' => cmd.what = .{ .operate = .{ .op = .yank, .target = .selection } },
        'D', 'X' => cmd.what = .{ .operate = .{ .op = .delete, .target = .selected_lines } },
        'C', 'S', 'R' => cmd.what = .{ .operate = .{ .op = .change, .target = .selected_lines } },
        'Y' => cmd.what = .{ .operate = .{ .op = .yank, .target = .selected_lines } },
        'o', 'O' => cmd.what = .other_end,
        'I' => cmd.what = .{ .insert = .first_text },
        'A' => cmd.what = .{ .insert = .line_end },
        'u' => cmd.what = .{ .change_case = .lower },
        'U' => cmd.what = .{ .change_case = .upper },
        'i', 'a' => cmd.what = .{ .select = try objectOf(r, k.char == 'a') },
        else => return shared(r, k, cmd, visual),
    } else switch (k.char) {
        'd', 'c', 'y' => cmd = try operatorOf(r, k.char, cmd),
        'x' => cmd.what = .{ .operate = .{ .op = .delete, .target = .{ .motion = .right } } },
        'X' => cmd.what = .{ .operate = .{ .op = .delete, .target = .{ .motion = .left } } },
        's' => cmd.what = .{ .operate = .{ .op = .change, .target = .{ .motion = .right } } },
        'D' => cmd.what = .{ .operate = .{ .op = .delete, .target = .{ .motion = .line_end } } },
        'C' => cmd.what = .{ .operate = .{ .op = .change, .target = .{ .motion = .line_end } } },
        // Neovim's own mapping.
        'Y' => cmd.what = .{ .operate = .{ .op = .yank, .target = .{ .motion = .line_end } } },
        'S' => cmd.what = .{ .operate = .{ .op = .change, .target = .lines } },
        'i' => cmd.what = .{ .insert = .here },
        'I' => cmd.what = .{ .insert = .first_text },
        'a' => cmd.what = .{ .insert = .after },
        'A' => cmd.what = .{ .insert = .line_end },
        'o' => cmd.what = .{ .insert = .below },
        'O' => cmd.what = .{ .insert = .above },
        'u' => cmd.what = .undo,
        'g' => switch (plain(try r.peek()) orelse 0) {
            '-', '+' => |c| {
                r.at += 1;
                cmd.what = .{ .in_time = .{ .back = c == '-' } };
            },
            else => return shared(r, k, cmd, visual),
        },
        '.' => cmd.what = .repeat,
        else => return shared(r, k, cmd, visual),
    }
    return cmd;
}

/// Keys that mean the same in Normal and Visual mode.
fn shared(r: *Reader, k: Key, start: Command, visual: bool) Bad!Command {
    var cmd = start;
    switch (k.char) {
        'v' => cmd.what = .{ .visual = .{ .lines = false } },
        'V' => cmd.what = .{ .visual = .{ .lines = true } },
        'p' => cmd.what = .{ .put = .{ .after = true } },
        'P' => cmd.what = .{ .put = .{ .after = false } },
        'J' => cmd.what = .join,
        '~' => cmd.what = .{ .change_case = .other },
        'r' => cmd.what = .{ .replace = literal(try r.next()) orelse return error.Invalid },
        ':' => cmd.what = .command_line,
        '/' => cmd.what = .{ .search = .{ .forward = true } },
        '?' => cmd.what = .{ .search = .{ .forward = false } },
        'Z' => cmd.what = switch (plain(try r.next()) orelse return error.Invalid) {
            'Z' => .save_and_quit,
            'Q' => .quit_anyway,
            else => return error.Invalid,
        },
        // Vim's commands that aren't here take their next key with them, so it isn't run by itself:
        // marks, macros, the bracket jumps, and the operators that indent.
        'm', '\'', '`', 'q', '@', '[', ']' => {
            _ = try r.next();
            return error.Invalid;
        },
        '<', '>', '=', '!' => {
            if (!visual) _ = try operatorOf(r, k.char, cmd);
            return error.Invalid;
        },
        'z' => cmd.what = .{ .place_row = switch (plain(try r.next()) orelse return error.Invalid) {
            't' => .top,
            'z' => .middle,
            'b' => .bottom,
            else => return error.Invalid,
        } },
        'g' => {
            if (plain(try r.peek()) == 'v') {
                r.at += 1;
                cmd.what = .reselect;
            } else cmd.what = .{ .motion = try motionOf(r, k) };
        },
        else => cmd.what = .{ .motion = try motionOf(r, k) },
    }
    return cmd;
}

fn operatorOf(r: *Reader, c: u21, start: Command) Bad!Command {
    var cmd = start;
    const op: Op = switch (c) {
        'd' => .delete,
        'c' => .change,
        else => .yank,
    };
    cmd.count = times(cmd.count, try r.count());
    const k = try r.next();
    const target: Target = if (plain(k)) |p| switch (p) {
        'i', 'a' => .{ .object = try objectOf(r, p == 'a') },
        '/', '?' => {
            cmd.what = .{ .search = .{ .forward = p == '/', .op = op } };
            return cmd;
        },
        // Vim's "as characters" and "as lines": not here, but the motion goes with them.
        'v', 'V' => {
            const m = try r.next();
            if (plain(m) == 'i' or plain(m) == 'a') _ = try objectOf(r, false) else _ = try motionOf(r, m);
            return error.Invalid;
        },
        else => if (p == c) .lines else .{ .motion = try motionOf(r, k) },
    } else .{ .motion = try motionOf(r, k) };
    cmd.what = .{ .operate = .{ .op = op, .target = target } };
    return cmd;
}

/// `2d3w` is `d6w`.
fn times(a: u32, b: u32) u32 {
    if (a == 0) return b;
    if (b == 0) return a;
    return @min(max_count, a *| b);
}

fn objectOf(r: *Reader, around: bool) Bad!object.Object {
    const c = plain(try r.next()) orelse return error.Invalid;
    const kind: object.Kind = switch (c) {
        'w' => .{ .word = .{ .big = false } },
        'W' => .{ .word = .{ .big = true } },
        '"', '\'', '`' => .{ .quote = @intCast(c) },
        '(', ')', 'b' => .{ .block = .{ .open = '(', .close = ')' } },
        '[', ']' => .{ .block = .{ .open = '[', .close = ']' } },
        '{', '}', 'B' => .{ .block = .{ .open = '{', .close = '}' } },
        '<', '>' => .{ .block = .{ .open = '<', .close = '>' } },
        'p' => .paragraph,
        else => return error.Invalid,
    };
    return .{ .kind = kind, .around = around };
}

fn motionOf(r: *Reader, k: Key) Bad!Motion {
    if (k.named) |n| return switch (n) {
        .left => if (k.mods.ctrl) .{ .word_back = .{ .big = false } } else .left,
        .right => if (k.mods.ctrl) .{ .word = .{ .big = false } } else .right,
        .up => .up,
        .down => .down,
        .home => if (k.mods.ctrl) .first_line else .line_start,
        .end => if (k.mods.ctrl) .last_line else .line_end,
        .backspace => .back,
        .enter => .next_line,
        else => error.Invalid,
    };
    const c = plain(k) orelse return error.Invalid;
    return switch (c) {
        'h' => .left,
        'l' => .right,
        'j' => .down,
        'k' => .up,
        ' ' => .space,
        'w' => .{ .word = .{ .big = false } },
        'W' => .{ .word = .{ .big = true } },
        'b' => .{ .word_back = .{ .big = false } },
        'B' => .{ .word_back = .{ .big = true } },
        'e' => .{ .word_end = .{ .big = false } },
        'E' => .{ .word_end = .{ .big = true } },
        '0' => .line_start,
        '^' => .first_text,
        '$' => .line_end,
        'G' => .last_line,
        '%' => .match,
        '{' => .{ .paragraph = .{ .forward = false } },
        '}' => .{ .paragraph = .{ .forward = true } },
        '+' => .next_line,
        '-' => .previous_line,
        '_' => .this_line,
        ';' => .{ .find_again = .{ .reverse = false } },
        ',' => .{ .find_again = .{ .reverse = true } },
        'n' => .{ .search_next = .{ .reverse = false } },
        'N' => .{ .search_next = .{ .reverse = true } },
        '*' => .{ .search_word = .{ .forward = true } },
        '#' => .{ .search_word = .{ .forward = false } },
        'f', 'F', 't', 'T' => .{ .find = .{
            .char = literal(try r.next()) orelse return error.Invalid,
            .forward = c == 'f' or c == 't',
            .till = c == 't' or c == 'T',
        } },
        'g' => switch (plain(try r.next()) orelse return error.Invalid) {
            'g' => .first_line,
            'j' => .row_down,
            'k' => .row_up,
            'e' => .{ .word_end_back = .{ .big = false } },
            'E' => .{ .word_end_back = .{ .big = true } },
            else => error.Invalid,
        },
        else => error.Invalid,
    };
}

const testing = std.testing;

fn keysOf(comptime s: []const u8) [s.len]Key {
    var out: [s.len]Key = undefined;
    for (&out, s) |*k, c| k.* = .{ .char = c };
    return out;
}

test "counts, registers and operators read as Vim reads them" {
    const six = parse(&keysOf("2d3w"), false).command;
    try testing.expectEqual(@as(u32, 6), six.count);
    try testing.expectEqual(What{ .operate = .{ .op = .delete, .target = .{ .motion = .{ .word = .{ .big = false } } } } }, six.what);
    const plus = parse(&keysOf("3\"+2yy"), false).command;
    try testing.expectEqual(@as(u32, 6), plus.count);
    try testing.expectEqual(@as(u8, '+'), plus.register);
    try testing.expectEqual(Target.lines, plus.what.operate.target);
    try testing.expectEqual(@as(u32, max_count), parse(&keysOf("999999999999x"), false).command.count);
    try testing.expectEqual(What{ .motion = .line_start }, parse(&keysOf("0"), false).command.what);
    try testing.expectEqual(@as(u32, 10), parse(&keysOf("10j"), false).command.count);
}

test "half a command waits, a wrong key drops it, Escape cancels" {
    inline for (.{ "2", "d", "d2", "di", "f", "g", "\"", "\"+", "z", "r", "2d3" }) |s| try testing.expectEqual(Parse.more, parse(&keysOf(s), false));
    inline for (.{ "qa", "Q", ">j", "dq", "diz", "gz", "\"a", "zq", "dvw", "mx" }) |s| try testing.expectEqual(Parse.invalid, parse(&keysOf(s), false));
    var k = keysOf("d2 ");
    k[2] = .{ .named = .escape };
    try testing.expectEqual(What.cancel, parse(&k, false).command.what);
    try testing.expectEqual(What.cancel, parse(&.{ .{ .char = 'f' }, .{ .named = .escape } }, false).command.what);
    try testing.expectEqual(Target.selection, parse(&keysOf("d"), true).command.what.operate.target);
}
