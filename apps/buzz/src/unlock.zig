//! The password of a locked drive or archive, while it is being typed. It is kept in one place that never moves and is wiped, not in
//! a `Field`, which remembers what it said before.

const std = @import("std");

pub const Unlock = struct {
    gpa: std.mem.Allocator,
    /// What the disk service calls the drive, or where the archive is; and what it is called on the screen.
    block: []const u8,
    name: []const u8,
    buf: [256]u8 = undefined,
    len: usize = 0,
    state: enum { asks, opening, wrong } = .asks,

    pub fn create(gpa: std.mem.Allocator, block: []const u8, name: []const u8) !*Unlock {
        const u = try gpa.create(Unlock);
        errdefer gpa.destroy(u);
        const b = try gpa.dupe(u8, block);
        errdefer gpa.free(b);
        u.* = .{ .gpa = gpa, .block = b, .name = try gpa.dupe(u8, name) };
        return u;
    }
    pub fn destroy(u: *Unlock) void {
        u.clear();
        u.gpa.free(u.block);
        u.gpa.free(u.name);
        u.gpa.destroy(u);
    }

    pub fn text(u: *const Unlock) []const u8 {
        return u.buf[0..u.len];
    }
    /// How many letters there are, for as many dots.
    pub fn letters(u: *const Unlock) usize {
        return std.unicode.utf8CountCodepoints(u.text()) catch u.len;
    }
    /// Puts `s` after the rest. What has no room is left out as a whole: half a password helps nobody.
    pub fn add(u: *Unlock, s: []const u8) void {
        if (u.state == .opening or s.len > u.buf.len - u.len or !std.unicode.utf8ValidateSlice(s)) return;
        for (s) |c| if (c < 0x20 or c == 0x7f) return;
        @memcpy(u.buf[u.len..][0..s.len], s);
        u.len += s.len;
        if (s.len > 0) u.state = .asks;
    }
    /// Takes the last letter away.
    pub fn back(u: *Unlock) void {
        if (u.state == .opening or u.len == 0) return;
        const was = u.len;
        u.len -= 1;
        while (u.len > 0 and u.buf[u.len] & 0xc0 == 0x80) u.len -= 1;
        std.crypto.secureZero(u8, u.buf[u.len..was]);
    }
    pub fn clear(u: *Unlock) void {
        std.crypto.secureZero(u8, &u.buf);
        u.len = 0;
    }
};

test "a password is typed, taken back by whole letters and wiped" {
    const t = std.testing;
    const u = try Unlock.create(t.allocator, "/block/x", "Backup");
    defer u.destroy();
    for ([_][]const u8{ "a", "ß", "語", "\n", "\xff" }) |s| u.add(s);
    try t.expectEqualStrings("aß語", u.text());
    try t.expectEqual(3, u.letters());
    u.back();
    try t.expectEqualStrings("aß", u.text());
    u.state = .wrong;
    u.add("x");
    try t.expect(u.state == .asks);
    u.add(&@as([253]u8, @splat('y')));
    try t.expectEqualStrings("aßx", u.text());
    u.clear();
    u.back();
    try t.expect(u.len == 0 and std.mem.allEqual(u8, &u.buf, 0));
}
