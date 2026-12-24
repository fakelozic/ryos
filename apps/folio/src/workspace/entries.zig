//! What is in a folder, read with `getdents64`, and which of it folio shows.

const std = @import("std");
const zui = @import("zui");

const linux = std.os.linux;
const sys = zui.os.sys;

/// The names in a folder, in the disk's order.
pub const Entries = struct {
    fd: sys.fd_t,
    buf: [4096]u8 align(8) = undefined,
    len: usize = 0,
    at: usize = 0,
    /// The reading stopped at an error: there may be more.
    failed: bool = false,

    pub const Entry = struct {
        name: [:0]const u8,
        /// `linux.DT`: what it is, or UNKNOWN when the filesystem doesn't say.
        type: u8,
    };

    /// `follow`: the folder itself may be reached through a link.
    pub fn open(path: [*:0]const u8, follow: bool) !Entries {
        return .{ .fd = try sys.open(path, .{ .ACCMODE = .RDONLY, .DIRECTORY = true, .NOFOLLOW = !follow, .NONBLOCK = true }, 0) };
    }

    pub fn close(it: *Entries) void {
        sys.close(it.fd);
    }

    /// The next one, valid until the call after it.
    pub fn next(it: *Entries) ?Entry {
        while (true) {
            if (it.at >= it.len) {
                it.at = 0;
                it.len = sys.check(linux.getdents64(it.fd, &it.buf, it.buf.len)) catch {
                    it.len = 0;
                    it.failed = true;
                    return null;
                };
                if (it.len == 0) return null;
            }
            const e: *align(1) linux.dirent64 = @ptrCast(&it.buf[it.at]);
            const name = std.mem.span(@as([*:0]const u8, @ptrCast(&it.buf[it.at + @offsetOf(linux.dirent64, "name")])));
            it.at += e.reclen;
            if (!std.mem.eql(u8, name, ".") and !std.mem.eql(u8, name, "..")) return .{ .name = name, .type = e.type };
        }
    }
};

pub const Kind = enum { markdown, plain };

/// Whether folio opens a file of this name, and as what.
pub fn kindOf(name: []const u8) ?Kind {
    const dot = std.mem.findScalarLast(u8, name, '.') orelse return null;
    const ext = name[dot + 1 ..];
    if (std.ascii.eqlIgnoreCase(ext, "md") or std.ascii.eqlIgnoreCase(ext, "markdown")) return .markdown;
    if (std.ascii.eqlIgnoreCase(ext, "txt")) return .plain;
    return null;
}

/// What a new note's name can end with.
pub const Ending = enum {
    md,
    txt,

    pub const names = [_][]const u8{ ".md", ".txt" };

    pub fn name(e: Ending) []const u8 {
        return names[@backingInt(e)];
    }

    pub fn of(kind: Kind) Ending {
        return if (kind == .markdown) .md else .txt;
    }

    pub fn as(e: Ending) Kind {
        return if (e == .md) .markdown else .plain;
    }
};

/// As people sort names: capitals don't matter, and "note 9" comes before "note 10".
pub fn before(a: []const u8, b: []const u8) bool {
    var i: usize = 0;
    var j: usize = 0;
    while (i < a.len and j < b.len) {
        if (std.ascii.isDigit(a[i]) and std.ascii.isDigit(b[j])) {
            const x = digits(a, &i);
            const y = digits(b, &j);
            if (x.len != y.len) return x.len < y.len;
            switch (std.mem.order(u8, x, y)) {
                .lt => return true,
                .gt => return false,
                .eq => {},
            }
            continue;
        }
        const x = std.ascii.toLower(a[i]);
        const y = std.ascii.toLower(b[j]);
        if (x != y) return x < y;
        i += 1;
        j += 1;
    }
    if (a.len - i != b.len - j) return a.len - i < b.len - j;
    return std.mem.lessThan(u8, a, b);
}

/// The number at `i`, without the zeros it starts with.
fn digits(s: []const u8, i: *usize) []const u8 {
    while (i.* < s.len and s[i.*] == '0') i.* += 1;
    const start = i.*;
    while (i.* < s.len and std.ascii.isDigit(s[i.*])) i.* += 1;
    return s[start..i.*];
}

test "names sort as people sort them, and always the same way" {
    const names = [_][]const u8{ "note 10.md", "Zebra", "note 9.md", "apple", "note 09.md", "Apple", "note", "10", "2" };
    var sorted = names;
    std.mem.sort([]const u8, &sorted, {}, struct {
        fn less(_: void, a: []const u8, b: []const u8) bool {
            return before(a, b);
        }
    }.less);
    const want = [_][]const u8{ "2", "10", "Apple", "apple", "note", "note 09.md", "note 9.md", "note 10.md", "Zebra" };
    for (want, sorted) |w, s| try std.testing.expectEqualStrings(w, s);
    for (names) |a| for (names) |b| {
        try std.testing.expect(!(before(a, b) and before(b, a)));
        try std.testing.expect(before(a, b) or before(b, a) or std.mem.eql(u8, a, b));
    };
}

test "files folio opens, by their names" {
    try std.testing.expectEqual(Kind.markdown, kindOf("a.md").?);
    try std.testing.expectEqual(Kind.markdown, kindOf("A.Markdown").?);
    try std.testing.expectEqual(Kind.plain, kindOf("a.b.TXT").?);
    try std.testing.expect(kindOf("md") == null);
    try std.testing.expect(kindOf("a.zig") == null);
    try std.testing.expect(kindOf("a.") == null);
}
