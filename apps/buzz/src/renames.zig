//! New names for many files at once: what is typed, and the name each of them would get from it. Nothing on the disk
//! changes here; `jobs.zig` does it, once every name has been seen and is free.

const std = @import("std");
const zui = @import("zui");
const exif = @import("exif.zig");
const list = @import("list.zig");
const shared = @import("shared");
const fs = shared.fs;
const trash = shared.trash;

const Field = zui.Field;
const Gpa = std.mem.Allocator;
const cwd = linux.AT.FDCWD;
const linux = std.os.linux;

/// What stands for something else for each file. In the field it is one letter, which no name has: it can't be broken
/// in the middle, and Backspace takes it away whole.
pub const Token = enum {
    number,
    date,
    old,

    pub fn words(t: Token) []const u8 {
        return switch (t) {
            .number => "Number",
            .date => "Date taken",
            .old => "Old name",
        };
    }
    pub fn letter(t: Token) []const u8 {
        return switch (t) {
            .number => "\u{100001}",
            .date => "\u{100002}",
            .old => "\u{100003}",
        };
    }
};

/// Goes through what was typed: a token, or the words up to the next one.
pub const Pieces = struct {
    s: []const u8,

    pub const Piece = union(enum) { words: []const u8, token: Token };

    pub fn next(p: *Pieces) ?Piece {
        if (p.s.len == 0) return null;
        var end = p.s.len;
        for (std.enums.values(Token)) |t| {
            const at = std.mem.find(u8, p.s, t.letter()) orelse continue;
            if (at == 0) {
                p.s = p.s[t.letter().len..];
                return .{ .token = t };
            }
            end = @min(end, at);
        }
        defer p.s = p.s[end..];
        return .{ .words = p.s[0..end] };
    }
};

pub const Row = struct {
    /// As it was in the folder, with its whole path: the folder may be read again meanwhile.
    item: list.Item,
    path: [:0]const u8,
    parent: []const u8,
    /// Where the ending starts, which stays.
    stem: usize,
    date: []const u8 = "",
    /// The name it would get.
    new: []const u8 = "",
    /// Which parts of that came out of a token, or were put in place of something: from and to.
    marks: []const [2]usize = &.{},
    fate: Fate = .same,
};

pub const Fate = enum {
    free,
    /// The name it has.
    same,
    /// Something else in the folder has it.
    taken,
    /// Another one of these would get it too.
    twice,
    empty,
    /// "/" can't be in a name.
    slash,
    long,
};

pub const Renames = struct {
    gpa: Gpa,
    /// The files and what is in their folders.
    arena: std.heap.ArenaAllocator,
    /// The new names, made anew after every letter.
    made: std.heap.ArenaAllocator,
    rows: []Row,
    /// Every path in those folders that isn't one of the rows'.
    others: std.StringHashMapUnmanaged(void) = .empty,

    line: Field = .{},
    find: Field = .{},
    with: Field = .{},
    how: enum { pattern, replace } = .pattern,
    /// The second of the two fields is typed in.
    second: bool = false,
    /// The first number.
    start: u32 = 1,
    /// The number was put behind the names because they would have been the same without it.
    numbered: bool = false,
    /// How many rows' dates were read.
    dated: usize = 0,
    /// The row to tell about: the first one that can't have its name.
    bad: ?usize = null,
    /// How many get another name.
    changed: usize = 0,
    /// How far the list is scrolled.
    top: f32 = 0,

    pub const most_start = 99_999;

    /// `paths` are where `items` are.
    pub fn create(gpa: Gpa, items: []const *const list.Item, paths: []const [:0]const u8) !*Renames {
        const r = try gpa.create(Renames);
        errdefer gpa.destroy(r);
        r.* = .{ .gpa = gpa, .arena = .init(gpa), .made = .init(gpa), .rows = &.{} };
        errdefer r.arena.deinit();
        const a = r.arena.allocator();
        r.rows = try a.alloc(Row, items.len);
        var mine: std.StringHashMapUnmanaged(void) = .empty;
        for (r.rows, items, paths) |*row, i, path_| {
            const path = try a.dupeSentinel(u8, path_, 0);
            const name = try a.dupeSentinel(u8, fs.baseName(path), 0);
            row.* = .{ .item = i.*, .path = path, .parent = fs.parentPath(path) orelse "/", .stem = if (i.folder) name.len else fs.stemEnd(name) };
            row.item.name = name;
            row.item.shown = try a.dupe(u8, i.shown);
            row.item.kind = if (i.kind) |k| try a.dupe(u8, k) else null;
            row.item.full = path;
            row.item.ref = null;
            row.item.under = "";
            row.item.from = "";
            try mine.put(a, path, {});
        }
        var seen: std.StringHashMapUnmanaged(void) = .empty;
        for (r.rows) |*row| {
            if ((try seen.getOrPut(a, row.parent)).found_existing) continue;
            // One that can't be read is no hindrance: the renaming itself never writes over anything.
            const fd = fs.openDir(cwd, try a.dupeSentinel(u8, row.parent, 0), true) catch continue;
            defer fs.close(fd);
            var names: fs.Names = .{ .fd = fd };
            while (names.next() catch null) |e| {
                const path = try fs.joinPath(a, row.parent, e.name);
                if (!mine.contains(path)) try r.others.put(a, path, {});
            }
        }
        r.line.set(gpa, Token.old.letter(), Token.old.letter().len);
        r.work();
        return r;
    }

    pub fn destroy(r: *Renames) void {
        for ([_]*Field{ &r.line, &r.find, &r.with }) |f| f.deinit(r.gpa);
        r.arena.deinit();
        r.made.deinit();
        r.gpa.destroy(r);
    }

    /// The field that is typed in.
    pub fn hand(r: *Renames) *Field {
        return if (r.how == .pattern) &r.line else if (r.second) &r.with else &r.find;
    }
    pub fn uses(r: *const Renames, t: Token) bool {
        if (r.how != .pattern) return false;
        return std.mem.find(u8, r.line.text(), t.letter()) != null or t == .number and r.numbered;
    }
    /// What the rows are together.
    pub fn what(r: *const Renames) []const u8 {
        var any: [2]bool = .{ false, false };
        for (r.rows) |*row| any[@intFromBool(row.item.folder)] = true;
        return if (any[0] and any[1]) "items" else if (any[1]) "folders" else "files";
    }
    /// Puts a token where the caret is.
    pub fn add(r: *Renames, t: Token) void {
        r.how = .pattern;
        r.line.put(r.gpa, t.letter());
        r.work();
    }
    pub fn swap(r: *Renames) void {
        r.how = if (r.how == .pattern) .replace else .pattern;
        r.second = false;
        r.work();
    }
    pub fn from(r: *Renames, by: i2) void {
        r.start = @min(most_start, if (by < 0) r.start -| 1 else r.start + 1);
        r.work();
    }

    /// Dates are still to be read before the names are known.
    pub fn waits(r: *const Renames) bool {
        return r.uses(.date) and r.dated < r.rows.len;
    }
    /// Whether they can be renamed now.
    pub fn ready(r: *const Renames) bool {
        return r.bad == null and r.changed > 0 and !r.waits();
    }

    /// Reads dates for at most `ns`, so that the window goes on also with many files on a slow disk.
    pub fn readDates(r: *Renames, ns: u64) void {
        if (!r.waits()) return;
        const sys = zui.os.sys;
        const until = sys.monoNs() + ns;
        while (r.dated < r.rows.len) {
            const row = &r.rows[r.dated];
            row.date = dateOf(r.arena.allocator(), row) catch "";
            r.dated += 1;
            if (sys.monoNs() >= until) break;
        }
        if (!r.waits()) r.work();
    }

    /// Makes the new names, and looks whether each is free.
    pub fn work(r: *Renames) void {
        r.numbered = false;
        r.try_() catch return r.none();
        // Many files can't all be "Coast": they are counted without being asked to.
        if (r.how == .pattern and !r.uses(.number) and r.line.text().len > 0) for (r.rows) |*row| if (row.fate == .twice) {
            r.numbered = true;
            r.try_() catch return r.none();
            break;
        };
    }
    /// Without memory nothing gets another name.
    fn none(r: *Renames) void {
        for (r.rows) |*row| {
            row.new = row.item.name;
            row.marks = &.{};
            row.fate = .same;
        }
        r.bad = null;
        r.changed = 0;
    }

    fn try_(r: *Renames) !void {
        _ = r.made.reset(.retain_capacity);
        const a = r.made.allocator();
        r.bad = null;
        r.changed = 0;
        const last = @as(u64, r.start) + r.rows.len - 1;
        const digits = @max(2, std.fmt.count("{d}", .{last}));
        var new: std.ArrayList(u8) = .empty;
        var marks: std.ArrayList([2]usize) = .empty;
        var given: std.StringHashMapUnmanaged(usize) = .empty;
        for (r.rows, 0..) |*row, n| {
            new.clearRetainingCapacity();
            marks.clearRetainingCapacity();
            const old = row.item.name[0..row.stem];
            if (r.how == .replace) try r.replaced(a, old, &new, &marks) else {
                var pieces: Pieces = .{ .s = std.mem.trim(u8, r.line.text(), " ") };
                while (pieces.next()) |p| {
                    const at = new.items.len;
                    switch (p) {
                        .words => |w| try new.appendSlice(a, w),
                        .token => |t| {
                            switch (t) {
                                .number => try number(a, &new, r.start + n, digits),
                                .date => try new.appendSlice(a, row.date),
                                .old => try new.appendSlice(a, old),
                            }
                            // The old name is no news.
                            if (t != .old) try marks.append(a, .{ at, new.items.len });
                        },
                    }
                }
                if (r.numbered) {
                    try new.append(a, ' ');
                    const at = new.items.len;
                    try number(a, &new, r.start + n, digits);
                    try marks.append(a, .{ at, new.items.len });
                }
            }
            const empty = std.mem.trim(u8, new.items, " ").len == 0;
            try new.appendSlice(a, row.item.name[row.stem..]);
            row.new = try a.dupe(u8, new.items);
            row.marks = try a.dupe([2]usize, marks.items);
            row.fate = if (std.mem.eql(u8, row.new, row.item.name)) .same else if (empty) .empty else if (std.mem.findScalar(u8, row.new, '/') != null) .slash else if (row.new.len > 255) .long else if (!fs.goodName(row.new)) .empty else .free;
            if (row.fate != .free and row.fate != .same) continue;
            const path = try fs.joinPath(a, row.parent, row.new);
            if (r.others.contains(path)) row.fate = .taken;
            const g = try given.getOrPut(a, path);
            if (g.found_existing) {
                row.fate = .twice;
                r.rows[g.value_ptr.*].fate = .twice;
            } else g.value_ptr.* = n;
        }
        for (r.rows, 0..) |*row, n| switch (row.fate) {
            .free => r.changed += 1,
            .same => {},
            else => if (r.bad == null) {
                r.bad = n;
            },
        };
    }
    fn number(a: Gpa, new: *std.ArrayList(u8), n: usize, digits: usize) !void {
        var buf: [32]u8 = undefined;
        const s = std.fmt.bufPrint(&buf, "{d}", .{n}) catch unreachable;
        try new.appendNTimes(a, '0', digits -| s.len);
        try new.appendSlice(a, s);
    }
    fn replaced(r: *const Renames, a: Gpa, old: []const u8, new: *std.ArrayList(u8), marks: *std.ArrayList([2]usize)) !void {
        const gone = r.find.text();
        if (gone.len == 0) return new.appendSlice(a, old);
        var rest = old;
        while (std.mem.find(u8, rest, gone)) |at| {
            try new.appendSlice(a, rest[0..at]);
            const begin = new.items.len;
            try new.appendSlice(a, r.with.text());
            if (new.items.len > begin) try marks.append(a, .{ begin, new.items.len });
            rest = rest[at + gone.len ..];
        }
        try new.appendSlice(a, rest);
    }

    /// What there is to say under the list.
    pub fn say(r: *const Renames, buf: []u8) []const u8 {
        if (r.waits()) return "Reading the dates…";
        if (r.bad) |n| {
            const row = &r.rows[n];
            return switch (row.fate) {
                .empty => "Type a name",
                .slash => "A name can't have / in it",
                .long => "That name is too long",
                .taken => std.fmt.bufPrint(buf, "{s} is already there", .{brief(row.new)}) catch "One of the names is already there",
                .twice => std.fmt.bufPrint(buf, "Two files would be called {s}", .{brief(row.new)}) catch "Two files would have the same name",
                .free, .same => unreachable,
            };
        }
        if (r.changed == 0) {
            if (r.how == .replace and r.find.text().len == 0) return "Type what is to go out of the names";
            return if (r.how == .replace) "None of the names has that in it" else "These are the names they have now";
        }
        return "Every name is free. Ctrl Z brings the old ones back.";
    }
    fn brief(s: []const u8) []const u8 {
        if (s.len <= 40) return s;
        var end: usize = 40;
        while (end > 0 and s[end] & 0xc0 == 0x80) end -= 1;
        return s[0..end];
    }
};

/// When a picture was taken, as the camera wrote it, or else when the file was last changed.
fn dateOf(a: Gpa, row: *const Row) ![]const u8 {
    if (row.item.plain and std.mem.startsWith(u8, row.item.kind orelse "", "image/")) if (taken(a, row.path)) |s| return s;
    const t = trash.localTime(row.item.mtime);
    return a.print("{d:0>4}-{d:0>2}-{d:0>2} {d:0>2}.{d:0>2}", .{ @as(u32, @intCast(@max(0, t.year + 1900))), @as(u32, @intCast(t.mon + 1)), @as(u32, @intCast(t.mday)), @as(u32, @intCast(t.hour)), @as(u32, @intCast(t.min)) });
}
fn taken(a: Gpa, path: [:0]const u8) ?[]const u8 {
    const fd: linux.fd_t = @intCast(fs.ok(linux.open(path, .{ .CLOEXEC = true, .NONBLOCK = true, .NOCTTY = true }, 0)) catch return null);
    defer fs.close(fd);
    // Cameras write it near the start.
    const buf = a.alloc(u8, 256 << 10) catch return null;
    defer a.free(buf);
    var n: usize = 0;
    while (n < buf.len) {
        const got = fs.ok(linux.read(fd, buf[n..].ptr, buf.len - n)) catch return null;
        if (got == 0) break;
        n += got;
    }
    return written(a, exif.read(buf[0..n]).taken);
}
/// "2020:02:03 04:05:06" as "2020-02-03 04.05": a colon can't be in a name on many sticks.
fn written(a: Gpa, s: []const u8) ?[]const u8 {
    if (s.len < 16) return null;
    for (s[0..16], "dddd:dd:dd dd:dd") |c, want| if (if (want == 'd') !std.ascii.isDigit(c) else c != want) return null;
    // Cameras without a clock write zeroes.
    if (std.mem.eql(u8, s[0..4], "0000")) return null;
    return a.print("{s}-{s}-{s} {s}.{s}", .{ s[0..4], s[5..7], s[8..10], s[11..13], s[14..16] }) catch null;
}

test "a date from a camera becomes one that can be in a name, and nonsense becomes none" {
    const a = std.testing.allocator;
    const s = written(a, "2020:02:03 04:05:06").?;
    defer a.free(s);
    try std.testing.expectEqualStrings("2020-02-03 04.05", s);
    for ([_][]const u8{ "", "2020:02:03", "0000:00:00 00:00:00", "    :  :     :  :  ", "2020/02/03 04:05:06" }) |x| try std.testing.expectEqual(null, written(a, x));
}

test "tokens are taken apart from the words around them" {
    var p: Pieces = .{ .s = "Coast " ++ comptime (Token.number.letter() ++ Token.old.letter()) ++ " ü" };
    try std.testing.expectEqualStrings("Coast ", p.next().?.words);
    try std.testing.expectEqual(Token.number, p.next().?.token);
    try std.testing.expectEqual(Token.old, p.next().?.token);
    try std.testing.expectEqualStrings(" ü", p.next().?.words);
    try std.testing.expectEqual(null, p.next());
}
