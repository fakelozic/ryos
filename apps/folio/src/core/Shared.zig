//! What every open document's editor shares, as in Vim: the registers, the last search, the last
//! `f` or `t`, the last change (for `.`) and whether the Vim keys are on.

const std = @import("std");
const input = @import("input.zig");
const vim = @import("vim.zig");
const motion = @import("motion.zig");
const search = @import("search.zig");

const Shared = @This();

/// Text taken out of a document, with `\n` line ends. `lines`: whole lines (ends with `\n`).
pub const Register = struct {
    text: std.ArrayList(u8) = .empty,
    lines: bool = false,
};

/// One thing done in Insert mode, as `.` and a count repeat it.
pub const Typed = union(enum) {
    /// The next `text` bytes of `Typing.bytes`.
    text: usize,
    enter,
    tab,
    backspace,
    delete,
    /// Ctrl+W, Ctrl+U.
    word_back,
    line_back,
    /// An arrow, Home, End or a page key: Neovim repeats those too.
    move: input.Input.Key,
};

pub const Typing = struct {
    keys: std.ArrayList(Typed) = .empty,
    bytes: std.ArrayList(u8) = .empty,

    pub fn clear(t: *Typing) void {
        t.keys.clearRetainingCapacity();
        t.bytes.clearRetainingCapacity();
    }

    pub fn deinit(t: *Typing, gpa: std.mem.Allocator) void {
        t.keys.deinit(gpa);
        t.bytes.deinit(gpa);
    }

    pub fn addText(t: *Typing, gpa: std.mem.Allocator, text: []const u8) !void {
        try t.keys.ensureUnusedCapacity(gpa, 1);
        try t.bytes.appendSlice(gpa, text);
        if (t.keys.items.len > 0) switch (t.keys.items[t.keys.items.len - 1]) {
            .text => |*n| {
                n.* += text.len;
                return;
            },
            else => {},
        };
        t.keys.appendAssumeCapacity(.{ .text = text.len });
    }
};

/// How much a Visual command took, so `.` can take as much again.
pub const Extent = struct {
    whole_lines: bool,
    /// Lines after the first.
    lines: usize,
    /// Characters on the last line (all of them when `to_end`).
    chars: usize,
    to_end: bool,
};

pub const Repeat = struct {
    command: vim.Command,
    selected: ?Extent = null,
};

gpa: std.mem.Allocator,
/// The Vim keys are on. Off: always Insert, with the usual selection and shortcuts.
vim_keys: bool = true,
yanked: Register = .{},
deleted: Register = .{},
/// Which of the two `p` puts.
last: enum { yanked, deleted } = .yanked,
find: ?motion.Find = null,
/// What `/` looked for last.
needle: std.ArrayList(u8) = .empty,
whole_word: bool = false,
forward: bool = true,
/// Matches are marked in the text, until `:noh`.
marked: bool = false,
repeat: ?Repeat = null,
/// What Insert mode did in the last change.
typed: Typing = .{},
/// What it is doing now.
typing: Typing = .{},

pub fn init(gpa: std.mem.Allocator) Shared {
    return .{ .gpa = gpa };
}

pub fn deinit(s: *Shared) void {
    s.yanked.text.deinit(s.gpa);
    s.deleted.text.deinit(s.gpa);
    s.needle.deinit(s.gpa);
    s.typed.deinit(s.gpa);
    s.typing.deinit(s.gpa);
    s.* = undefined;
}

pub fn register(s: *const Shared, name: u8) *const Register {
    return if (name == '0' or s.last == .yanked) &s.yanked else &s.deleted;
}

/// The last search as a query, or null before the first.
pub fn query(s: *const Shared) ?search.Query {
    if (s.needle.items.len == 0) return null;
    var q: search.Query = .smart(s.needle.items);
    // Vim's `*` never looks at the case.
    if (s.whole_word) q = .{ .needle = s.needle.items, .fold = true, .whole = true };
    return q;
}
