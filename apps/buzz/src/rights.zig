//! Who may do what with a file, in words: what the Details window says of its permissions.

const std = @import("std");

/// What the words are about.
pub const What = struct {
    folder: bool = false,
    link: bool = false,
    /// Several files at once.
    many: bool = false,
};

/// The three bits of the owner (0), the group (1) or the others (2).
pub fn part(mode: u16, who: usize) u3 {
    return @truncate(mode >> @intCast(6 - 3 * who));
}
pub fn with(mode: u16, who: usize, bits: u3) u16 {
    const by: u4 = @intCast(6 - 3 * who);
    return mode & ~(@as(u16, 7) << by) | @as(u16, bits) << by;
}

/// "rwx", as `ls` writes it.
pub fn letters(bits: u3) [3]u8 {
    return .{ if (bits & 4 != 0) 'r' else '-', if (bits & 2 != 0) 'w' else '-', if (bits & 1 != 0) 'x' else '-' };
}
/// The same with what stands in the x's place: s, S, t or T.
pub fn lettersOf(mode: u16, who: usize) [3]u8 {
    var s = letters(part(mode, who));
    if (mode & (@as(u16, 0o4000) >> @intCast(who)) != 0) s[2] = if (who == 2) (if (s[2] == 'x') 't' else 'T') else if (s[2] == 'x') 's' else 'S';
    return s;
}

/// Whether anyone may run it.
pub fn runs(mode: u16) bool {
    return mode & 0o111 != 0;
}
/// Lets everyone who can read it run it too, or nobody.
pub fn running(mode: u16, on: bool) u16 {
    return if (on) mode | (mode >> 2 & 0o111) else mode & ~@as(u16, 0o111);
}

/// What `bits` are called in the drop-downs.
pub fn level(w: What, bits: u3) []const u8 {
    if (w.folder) return switch (bits) {
        7 => "Read and write",
        5 => "Read only",
        0 => "No access",
        1 => "Pass through",
        4 => "Names only",
        else => "Custom",
    };
    return if (bits & 6 == 6) "Read and write" else if (bits & 4 != 0) "Read only" else if (bits & 2 != 0) "Write only" else if (bits != 0) "Run only" else "No access";
}

pub const Choices = struct {
    all: [4]u3 = undefined,
    n: usize = 3,

    pub fn list(c: *const Choices) []const u3 {
        return c.all[0..c.n];
    }
};
/// What can be chosen for one of the three. What it has now is always among them, however odd.
pub fn choices(w: What, mode: u16, who: usize) Choices {
    const x: u3 = if (w.folder or runs(mode)) 1 else 0;
    var c: Choices = .{};
    c.all[0..3].* = .{ 6 | x, 4 | x, 0 };
    const now = part(mode, who);
    if (std.mem.findScalar(u3, c.list(), now) == null) {
        c.all[3] = now;
        c.n = 4;
    }
    return c;
}

/// "edit and run it"; null: nothing.
fn can(buf: []u8, w: What, bits: u3) ?[]const u8 {
    if (w.folder) return switch (bits) {
        7 => "add and delete files",
        5 => "open it",
        1 => "pass through",
        4, 6 => "see the file names",
        else => null,
    };
    const first = if (bits & 6 == 6) "edit" else if (bits & 4 != 0) "open" else if (bits & 2 != 0) "write to" else "";
    const run = bits & 1 != 0;
    if (first.len == 0 and !run) return null;
    return std.fmt.bufPrint(buf, "{s}{s}{s} {s}", .{ first, if (first.len > 0 and run) " and " else "", if (run) "run" else "", if (w.many) "them" else "it" }) catch null;
}

/// One or two short sentences. `you`: which of the three the person is; `owner`: whose it is, if
/// it isn't theirs.
pub fn say(buf: []u8, w: What, mode: u16, you: usize, owner: ?[]const u8) []const u8 {
    const it = if (w.many) "them" else "it";
    var one: [40]u8 = undefined;
    var two: [40]u8 = undefined;
    const mine = can(&one, w, part(mode, you));
    const others = can(&two, w, part(mode, 2));
    var out: std.Io.Writer = .fixed(buf);
    write(&out, it, mine, others, owner, part(mode, you) & 2 != 0) catch {};
    return out.buffered();
}
fn write(o: *std.Io.Writer, it: []const u8, mine: ?[]const u8, others: ?[]const u8, owner: ?[]const u8, edits: bool) !void {
    if (owner == null and mine == null and others == null) return o.print("Nobody can open {s}.", .{it});
    if (mine) |m| try o.print("You can {s}.", .{m}) else try o.print("You can’t open {s}.", .{it});
    if (owner) |name| {
        // Someone who can edit it needs to know only that these can't be changed.
        if (edits) return o.print("\nOnly {s} can change these permissions.", .{name});
        return o.print("\nOnly {s} can edit {s}.", .{ name, it });
    }
    const x = others orelse return o.print(" Others can’t open {s}.", .{it});
    if (mine != null and std.mem.eql(u8, x, mine.?)) return o.writeAll(" Others can too.");
    try o.print(" Others can {s}{s}.", .{ if (std.mem.find(u8, x, " and ") != null) "" else "only ", x });
}

const testing = std.testing;

test "rights: letters and numbers" {
    for ([_]struct { u16, []const u8 }{ .{ 0o644, "rw-r--r--" }, .{ 0o755, "rwxr-xr-x" }, .{ 0o4755, "rwsr-xr-x" }, .{ 0o2644, "rw-r-Sr--" }, .{ 0o1777, "rwxrwxrwt" }, .{ 0o1000, "--------T" } }) |c| {
        var s: [9]u8 = undefined;
        for (0..3) |i| s[3 * i ..][0..3].* = lettersOf(c[0], i);
        try testing.expectEqualStrings(c[1], &s);
    }
    try testing.expectEqual(0o4704, with(0o4754, 1, 0));
    try testing.expectEqual(0o755, running(0o644, true));
    try testing.expectEqual(0o710, running(0o640, true) & ~@as(u16, 0o040));
    try testing.expectEqual(0o644, running(0o755, false));
}

test "rights: what can be chosen, and what it has now is always there" {
    try testing.expectEqualSlices(u3, &.{ 6, 4, 0 }, choices(.{}, 0o644, 2).list());
    try testing.expectEqualSlices(u3, &.{ 7, 5, 0 }, choices(.{}, 0o755, 2).list());
    try testing.expectEqualSlices(u3, &.{ 7, 5, 0, 4 }, choices(.{}, 0o744, 2).list());
    try testing.expectEqualSlices(u3, &.{ 7, 5, 0, 1 }, choices(.{ .folder = true }, 0o711, 1).list());
    for ([_]What{ .{}, .{ .folder = true } }) |w| for (0..8) |b| try testing.expect(level(w, @intCast(b)).len > 0);
}

test "rights: in words" {
    var buf: [200]u8 = undefined;
    const Case = struct { What, u16, usize, ?[]const u8, []const u8 };
    for ([_]Case{
        .{ .{}, 0o644, 0, null, "You can edit it. Others can only open it." },
        .{ .{}, 0o600, 0, null, "You can edit it. Others can’t open it." },
        .{ .{}, 0o666, 0, null, "You can edit it. Others can too." },
        .{ .{}, 0o755, 0, null, "You can edit and run it. Others can open and run it." },
        .{ .{}, 0o000, 0, null, "Nobody can open it." },
        .{ .{}, 0o004, 0, null, "You can’t open it. Others can only open it." },
        .{ .{}, 0o755, 2, "an administrator", "You can open and run it.\nOnly an administrator can edit it." },
        .{ .{}, 0o640, 2, "an administrator", "You can’t open it.\nOnly an administrator can edit it." },
        .{ .{ .folder = true }, 0o755, 0, null, "You can add and delete files. Others can only open it." },
        .{ .{ .many = true }, 0o644, 0, null, "You can edit them. Others can only open them." },
        .{ .{}, 0o664, 1, "anna", "You can edit it.\nOnly anna can change these permissions." },
        .{ .{ .many = true }, 0o644, 2, "anna", "You can open them.\nOnly anna can edit them." },
    }) |c| try testing.expectEqualStrings(c[4], say(&buf, c[0], c[1], c[2], c[3]));
}
