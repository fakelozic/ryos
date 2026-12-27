//! What is typed or pasted and the program hasn't taken yet. A program may take a large paste a few thousand
//! bytes at a time, so what is taken off the front moves nothing: only where the rest begins is noted.

const std = @import("std");

/// The most that waits for one program. More than the largest paste, so that keys have room behind it.
pub const most = most_pasted + (1 << 20);
/// The largest paste, with the marks around it.
pub const most_pasted = (1 << 24) + 64;
/// Memory larger than this is given back once everything is taken.
const kept = 64 << 10;

pub const Queue = struct {
    buf: []u8 = &.{},
    /// Where what waits begins, and where it ends.
    head: usize = 0,
    tail: usize = 0,

    pub fn deinit(q: *Queue, gpa: std.mem.Allocator) void {
        gpa.free(q.buf);
        q.* = .{};
    }

    pub fn waiting(q: *const Queue) []const u8 {
        return q.buf[q.head..q.tail];
    }

    pub fn len(q: *const Queue) usize {
        return q.tail - q.head;
    }

    /// Puts all `parts` behind what waits, or nothing of them: half a paste would lack the mark of its end.
    /// No more than `limit` waits then.
    pub fn put(q: *Queue, gpa: std.mem.Allocator, parts: []const []const u8, limit: usize) error{ Full, OutOfMemory }!void {
        var n: usize = 0;
        for (parts) |part| n += part.len;
        const before = q.len();
        if (n > limit -| before) return error.Full;
        if (n > q.buf.len - q.tail) try q.makeRoom(gpa, before + n);
        for (parts) |part| {
            @memcpy(q.buf[q.tail..][0..part.len], part);
            q.tail += part.len;
        }
    }

    /// Room for `all` bytes from the front on.
    fn makeRoom(q: *Queue, gpa: std.mem.Allocator, all: usize) error{OutOfMemory}!void {
        const old = q.waiting();
        // To move less than was taken since the last time costs nothing that counts. More is only moved when
        // there is no larger piece of memory to go to.
        if (all <= q.buf.len and (old.len <= q.head or q.buf.len == most)) {
            @memmove(q.buf[0..old.len], old);
        } else {
            const new = try gpa.alloc(u8, @max(all, @min(2 * q.buf.len, most), 256));
            @memcpy(new[0..old.len], old);
            gpa.free(q.buf);
            q.buf = new;
        }
        q.tail = old.len;
        q.head = 0;
    }

    /// The first `n` bytes are taken.
    pub fn took(q: *Queue, gpa: std.mem.Allocator, n: usize) void {
        q.head += n;
        if (q.head == q.tail) q.clear(gpa);
    }

    pub fn clear(q: *Queue, gpa: std.mem.Allocator) void {
        q.head = 0;
        q.tail = 0;
        if (q.buf.len > kept) q.deinit(gpa);
    }
};

const testing = std.testing;

/// The same numbers in the same order, however they are put and taken.
fn number(i: usize) u8 {
    return @truncate(i *% 31 +% (i >> 8));
}

test "everything comes out in the order it went in, whatever the pieces" {
    const gpa = testing.allocator;
    var random: std.Random.DefaultPrng = .init(3);
    const r = random.random();
    var q: Queue = .{};
    defer q.deinit(gpa);
    var in: usize = 0;
    var out: usize = 0;
    var piece: [3000]u8 = undefined;
    while (in < 2_000_000) {
        const n = r.uintLessThan(usize, piece.len);
        for (piece[0..n], in..) |*b, i| b.* = number(i);
        const cut = r.uintAtMost(usize, n);
        if (q.put(gpa, &.{ piece[0..cut], piece[cut..n] }, 40_000)) in += n else |err| try testing.expectEqual(error.Full, err);
        const taken = @min(r.uintLessThan(usize, 3000), q.len());
        for (q.waiting()[0..taken], out..) |b, i| try testing.expectEqual(number(i), b);
        q.took(gpa, taken);
        out += taken;
        // It doubles only while more than half of it is waiting.
        try testing.expect(q.len() <= 40_000 and q.buf.len <= 160_000);
        try testing.expectEqual(in - out, q.len());
    }
}

test "a paste goes in whole or not at all, and keys still have room behind the largest" {
    const gpa = testing.allocator;
    var q: Queue = .{};
    defer q.deinit(gpa);
    const words = try gpa.alloc(u8, 1 << 24);
    defer gpa.free(words);
    @memset(words, 'w');
    const paste = [_][]const u8{ "\x1b[200~", words, "\x1b[201~" };
    try q.put(gpa, &paste, most_pasted);
    try testing.expectError(error.Full, q.put(gpa, &paste, most_pasted));
    try testing.expectError(error.Full, q.put(gpa, &.{ "\x1b[200~", "more than there is room for, as only some fifty bytes are free", "\x1b[201~" }, most_pasted));
    try q.put(gpa, &.{"\x03"}, most);
    try testing.expectEqual(words.len + 12 + 1, q.len());
    try testing.expect(q.buf.len <= most);
    try testing.expect(std.mem.endsWith(u8, q.waiting(), "w\x1b[201~\x03"));
    // Once it is taken, its memory is given back.
    q.took(gpa, q.len());
    try testing.expectEqual(0, q.buf.len);
    // A little is kept for the next key.
    try q.put(gpa, &.{"a"}, most);
    q.took(gpa, 1);
    try testing.expect(q.buf.len > 0);
}

test "without memory nothing of it goes in, and what waits stays" {
    var small: [300]u8 = undefined;
    var fixed: std.heap.FixedBufferAllocator = .init(&small);
    const gpa = fixed.allocator();
    var q: Queue = .{};
    defer q.deinit(gpa);
    try q.put(gpa, &.{"before"}, most);
    try testing.expectError(error.OutOfMemory, q.put(gpa, &.{ "\x1b[200~", &@as([400]u8, @splat('x')), "\x1b[201~" }, most));
    try testing.expectEqualStrings("before", q.waiting());
}
