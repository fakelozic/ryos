//! The text that calendars are kept and sent in (iCalendar, RFC 5545), as a tree. Nothing in it is lost: what we don't know
//! another program does, so a line we never heard of is written again as it was.
//!
//! All of a tree lies in one arena. Words are only looked at where somebody asks for them.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const same = std.ascii.eqlIgnoreCase;

/// `SUMMARY;LANGUAGE=en:Buy milk`
pub const Line = struct {
    name: []const u8,
    /// Between the name and the colon, with its first semicolon.
    more: []const u8 = "",
    value: []const u8 = "",

    /// One of the words after the name, without its quotation marks.
    pub fn param(l: *const Line, name: []const u8) ?[]const u8 {
        var rest = l.more;
        while (rest.len > 0) {
            const end = outside(rest[1..], ";") orelse rest.len - 1;
            const one = rest[1..][0..end];
            rest = rest[1 + end ..];
            const is = std.mem.cutScalar(u8, one, '=') orelse continue;
            if (same(is[0], name)) return std.mem.trim(u8, is[1], "\"");
        }
        return null;
    }
};

/// What stands between `BEGIN:` and `END:`, and the whole file, which has no name.
pub const Part = struct {
    name: []const u8 = "",
    lines: std.ArrayList(Line) = .empty,
    parts: std.ArrayList(*Part) = .empty,

    pub fn is(p: *const Part, name: []const u8) bool {
        return same(p.name, name);
    }
    pub fn line(p: *const Part, name: []const u8) ?*Line {
        for (p.lines.items) |*l| if (same(l.name, name)) return l;
        return null;
    }
    pub fn value(p: *const Part, name: []const u8) ?[]const u8 {
        return if (p.line(name)) |l| l.value else null;
    }
    /// In the place of the first line of that name; any others of it go. All words must live as long as the tree.
    pub fn set(p: *Part, a: Allocator, name: []const u8, more: []const u8, value_: []const u8) Allocator.Error!void {
        const l = p.line(name) orelse return p.lines.append(a, .{ .name = name, .more = more, .value = value_ });
        l.more = more;
        l.value = value_;
        const first = (@intFromPtr(l) - @intFromPtr(p.lines.items.ptr)) / @sizeOf(Line);
        p.dropFrom(name, first + 1);
    }
    pub fn drop(p: *Part, name: []const u8) void {
        p.dropFrom(name, 0);
    }
    fn dropFrom(p: *Part, name: []const u8, from: usize) void {
        var i = p.lines.items.len;
        while (i > from) {
            i -= 1;
            if (same(p.lines.items[i].name, name)) _ = p.lines.orderedRemove(i);
        }
    }
    pub fn dropPart(p: *Part, it: *const Part) void {
        for (p.parts.items, 0..) |x, i| if (x == it) {
            _ = p.parts.orderedRemove(i);
            return;
        };
    }
    pub fn add(p: *Part, a: Allocator, name: []const u8) Allocator.Error!*Part {
        const it = try a.create(Part);
        it.* = .{ .name = name };
        try p.parts.append(a, it);
        return it;
    }

    /// What a person wrote, without the signs that protect it.
    pub fn text(p: *const Part, a: Allocator, name: []const u8) Allocator.Error![]const u8 {
        const v = p.value(name) orelse return "";
        if (std.mem.findScalar(u8, v, '\\') == null) return v;
        var out: std.ArrayList(u8) = try .initCapacity(a, v.len);
        var i: usize = 0;
        while (i < v.len) : (i += 1) {
            if (v[i] != '\\' or i + 1 == v.len) {
                out.appendAssumeCapacity(v[i]);
                continue;
            }
            i += 1;
            out.appendAssumeCapacity(if (v[i] == 'n' or v[i] == 'N') '\n' else v[i]);
        }
        return out.items;
    }
    /// Nothing but blanks takes the line away.
    pub fn setText(p: *Part, a: Allocator, name: []const u8, words: []const u8) Allocator.Error!void {
        const w = std.mem.trim(u8, words, " \t\r\n");
        if (w.len == 0) return p.drop(name);
        var out: std.ArrayList(u8) = try .initCapacity(a, w.len + 8);
        for (w) |c| switch (c) {
            '\\', ';', ',' => try out.appendSlice(a, &.{ '\\', c }),
            '\n' => try out.appendSlice(a, "\\n"),
            // It has no place in this kind of file.
            0...9, 11...31, 127 => {},
            else => try out.append(a, c),
        };
        try p.set(a, name, "", out.items);
    }

    /// The same once more, to be changed alone.
    pub fn copy(p: *const Part, a: Allocator) Allocator.Error!*Part {
        const it = try a.create(Part);
        it.* = .{ .name = p.name };
        try it.lines.appendSlice(a, p.lines.items);
        for (p.parts.items) |x| try it.parts.append(a, try x.copy(a));
        return it;
    }
};

/// The first of `signs` that isn't between quotation marks.
fn outside(s: []const u8, signs: []const u8) ?usize {
    var quoted = false;
    for (s, 0..) |c, i| {
        if (c == '"') quoted = !quoted;
        if (!quoted and std.mem.findScalar(u8, signs, c) != null) return i;
    }
    return null;
}

/// Deeper than any calendar goes: an alarm in an entry in a calendar.
const deepest = 8;

/// `bytes` are copied. What isn't closed is closed at the end, and lines that are none are left out: a file cut short still
/// shows what it has.
pub fn parse(a: Allocator, bytes: []const u8) (Allocator.Error || error{NotACalendar})!*Part {
    const all = try unfolded(a, bytes);
    const root = try a.create(Part);
    root.* = .{};
    var open: [deepest]*Part = undefined;
    open[0] = root;
    var depth: usize = 0;
    // So many are open below the deepest we go.
    var beyond: usize = 0;
    var it = std.mem.splitScalar(u8, all, '\n');
    while (it.next()) |raw| {
        const l = std.mem.trimEnd(u8, raw, "\r");
        const colon = outside(l, ":") orelse continue;
        const head = l[0..colon];
        const semi = std.mem.findScalar(u8, head, ';') orelse head.len;
        const one: Line = .{ .name = head[0..semi], .more = head[semi..], .value = l[colon + 1 ..] };
        if (one.name.len == 0 or std.mem.findNone(u8, one.name, letters) != null) continue;
        if (same(one.name, "BEGIN")) {
            if (depth + 1 == deepest) {
                beyond += 1;
                continue;
            }
            open[depth + 1] = try open[depth].add(a, std.mem.trim(u8, one.value, " "));
            depth += 1;
        } else if (same(one.name, "END")) {
            if (beyond > 0) {
                beyond -= 1;
                continue;
            }
            var i = depth;
            while (i > 0) : (i -= 1) if (open[i].is(std.mem.trim(u8, one.value, " "))) {
                depth = i - 1;
                break;
            };
        } else if (beyond == 0 and depth > 0) try open[depth].lines.append(a, one);
    }
    for (root.parts.items) |p| if (p.is("VCALENDAR")) return root;
    return error.NotACalendar;
}
const letters = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-";

/// A line that begins with a blank goes on where the one before it ended.
fn unfolded(a: Allocator, bytes: []const u8) Allocator.Error![]u8 {
    const in = std.mem.cutPrefix(u8, bytes, "\xef\xbb\xbf") orelse bytes;
    const out = try a.alloc(u8, in.len);
    var n: usize = 0;
    var i: usize = 0;
    while (i < in.len) {
        const crlf: usize = if (in[i] == '\r' and i + 1 < in.len and in[i + 1] == '\n') 1 else 0;
        if (in[i + crlf] == '\n' and i + crlf + 1 < in.len and (in[i + crlf + 1] == ' ' or in[i + crlf + 1] == '\t')) {
            i += crlf + 2;
            continue;
        }
        out[n] = in[i];
        n += 1;
        i += 1;
    }
    return out[0..n];
}

/// Longer lines are folded: some programs read no more of one.
const longest = 75;

pub fn write(w: *Writer, p: *const Part) Writer.Error!void {
    if (p.name.len > 0) try w.print("BEGIN:{s}\r\n", .{p.name});
    for (p.lines.items) |*l| {
        var room: usize = longest;
        for ([_][]const u8{ l.name, l.more, ":", l.value }) |s| try fold(w, s, &room);
        try w.writeAll("\r\n");
    }
    for (p.parts.items) |x| try write(w, x);
    if (p.name.len > 0) try w.print("END:{s}\r\n", .{p.name});
}
fn fold(w: *Writer, s: []const u8, room: *usize) Writer.Error!void {
    var i: usize = 0;
    while (i < s.len) {
        // A letter is never cut in two.
        const n = @min(std.unicode.utf8ByteSequenceLength(s[i]) catch 1, s.len - i);
        if (n > room.*) {
            try w.writeAll("\r\n ");
            room.* = longest - 1;
        }
        try w.writeAll(s[i..][0..n]);
        room.* -= n;
        i += n;
    }
}

const t = std.testing;

fn again(a: Allocator, p: *const Part) ![]const u8 {
    var w: Writer.Allocating = .init(a);
    try write(&w.writer, p);
    return w.written();
}

test "what another program wrote comes out again as it was, also what nobody here knows" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const file = "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nX-THEIRS;A=\"b;c:d\";E=f:g:h\r\nBEGIN:VEVENT\r\nUID:1\r\nSUMMARY:Milk\\, eggs\\nand bread\r\nBEGIN:VALARM\r\nTRIGGER:-PT15M\r\nEND:VALARM\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n";
    const root = try parse(a, file);
    try t.expectEqualStrings(file, try again(a, root));
    const cal = root.parts.items[0];
    try t.expectEqualStrings("b;c:d", cal.line("x-theirs").?.param("a").?);
    try t.expectEqualStrings("f", cal.line("X-THEIRS").?.param("E").?);
    try t.expect(cal.line("X-THEIRS").?.param("Z") == null);
    try t.expectEqualStrings("Milk, eggs\nand bread", try cal.parts.items[0].text(a, "SUMMARY"));
}

test "long lines are folded and put together again, and no letter is cut in two" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const root = try parse(a, "BEGIN:VCALENDAR\nBEGIN:VTODO\nEND:VTODO\nEND:VCALENDAR");
    const todo = root.parts.items[0].parts.items[0];
    const words = "ä€😀;\\,Grüße aus der langen Straße, in der es viele Häuser gibt, und noch viel mehr Bäume 😀😀😀😀😀😀😀😀😀😀😀😀😀";
    try todo.setText(a, "SUMMARY", words);
    const out = try again(a, root);
    var it = std.mem.splitSequence(u8, out, "\r\n");
    while (it.next()) |l| {
        try t.expect(l.len <= longest);
        try t.expect(std.unicode.utf8ValidateSlice(l));
    }
    const back = try parse(a, out);
    try t.expectEqualStrings(words, try back.parts.items[0].parts.items[0].text(a, "SUMMARY"));
}

test "a line is changed, others of its name go, and nothing but blanks takes it away" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const root = try parse(a, "BEGIN:VCALENDAR\nA:1\nB:2\na:3\nEND:VCALENDAR");
    const cal = root.parts.items[0];
    try cal.set(a, "A", "", "4");
    try t.expectEqualStrings("BEGIN:VCALENDAR\r\nA:4\r\nB:2\r\nEND:VCALENDAR\r\n", try again(a, root));
    try cal.setText(a, "b", " \n ");
    try cal.setText(a, "C", "one\ttwo\x01\n");
    try t.expectEqualStrings("BEGIN:VCALENDAR\r\nA:4\r\nC:onetwo\r\nEND:VCALENDAR\r\n", try again(a, root));
}

test "broken files: nothing, cut short, closed wrongly, far too deep" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_][]const u8{ "", "\n\n", "hello", "BEGIN:VCARD\nEND:VCARD", "\r", "END:VCALENDAR" }) |x| try t.expectError(error.NotACalendar, parse(a, x));
    const cut = try parse(a, "BEGIN:VCALENDAR\nno colon\n:no name\nBEGIN:VEVENT\nSUMMARY:Te");
    try t.expectEqualStrings("Te", try cut.parts.items[0].parts.items[0].text(a, "SUMMARY"));
    // The entry's end is missing: the calendar's closes both.
    const open = try parse(a, "BEGIN:VCALENDAR\nBEGIN:VEVENT\nEND:VCALENDAR\nBEGIN:VCALENDAR\nX:1\nEND:VCALENDAR");
    try t.expectEqual(2, open.parts.items.len);
    const deep = try parse(a, "BEGIN:VCALENDAR\n" ++ @as([40 * 8]u8, @bitCast(@as([40][8]u8, @splat("BEGIN:X\n".*)))) ++ "Y:1\n" ++ @as([40 * 6]u8, @bitCast(@as([40][6]u8, @splat("END:X\n".*)))) ++ "Z:1\nEND:VCALENDAR");
    try t.expectEqualStrings("1", deep.parts.items[0].value("Z").?);
}

test "whatever bytes come, it ends, and what it writes it reads the same" {
    var prng: std.Random.DefaultPrng = .init(7);
    const r = prng.random();
    const bits = [_][]const u8{ "BEGIN:", "END:", "VCALENDAR", "VEVENT", "\r\n", "\n", " ", "\t", ":", ";", "\"", "=", "\\", "A", "é", "\xff", "\x00", "SUMMARY" };
    for (0..2000) |_| {
        var arena: std.heap.ArenaAllocator = .init(t.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        var s: std.ArrayList(u8) = .empty;
        try s.appendSlice(a, "BEGIN:VCALENDAR\n");
        for (0..r.uintLessThan(usize, 60)) |_| try s.appendSlice(a, bits[r.uintLessThan(usize, bits.len)]);
        const first = parse(a, s.items) catch |e| if (e == error.NotACalendar) continue else return e;
        const one = try again(a, first);
        try t.expectEqualStrings(one, try again(a, try parse(a, one)));
    }
}
