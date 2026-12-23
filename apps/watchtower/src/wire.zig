//! Plain values through a pipe between two of this program: numbers, words, lists and structs of
//! them, one after another. Both ends are the same program, so nothing says what comes next; what
//! doesn't fit is an error, never a crash.

const std = @import("std");
const Allocator = std.mem.Allocator;

pub fn put(out: *std.ArrayList(u8), a: Allocator, v: anytype) error{OutOfMemory}!void {
    const T = @TypeOf(v);
    switch (@typeInfo(T)) {
        .int, .float => try out.appendSlice(a, std.mem.asBytes(&v)),
        .bool => try out.append(a, @intFromBool(v)),
        .@"enum" => try out.append(a, @backingInt(v)),
        .optional => {
            try out.append(a, @intFromBool(v != null));
            if (v) |x| try put(out, a, x);
        },
        .array => for (v) |x| try put(out, a, x),
        .@"struct" => |s| inline for (s.field_names) |name| try put(out, a, @field(v, name)),
        .pointer => {
            try put(out, a, @as(u32, @intCast(v.len)));
            if (std.meta.Elem(T) == u8) try out.appendSlice(a, v) else for (v) |x| try put(out, a, x);
        },
        else => comptime unreachable,
    }
}

pub const Reader = struct {
    left: []const u8,
    /// The lists are its.
    a: Allocator,

    pub const Error = error{ Rubbish, OutOfMemory };

    fn bytes(r: *Reader, n: usize) Error![]const u8 {
        if (n > r.left.len) return error.Rubbish;
        defer r.left = r.left[n..];
        return r.left[0..n];
    }

    pub fn get(r: *Reader, comptime T: type) Error!T {
        switch (@typeInfo(T)) {
            .int, .float => return std.mem.bytesToValue(T, (try r.bytes(@sizeOf(T)))[0..@sizeOf(T)]),
            .bool => return switch ((try r.bytes(1))[0]) {
                0 => false,
                1 => true,
                else => error.Rubbish,
            },
            .@"enum" => return std.enums.fromInt(T, (try r.bytes(1))[0]) orelse error.Rubbish,
            .optional => |o| return if (try r.get(bool)) try r.get(o.child) else null,
            .array => |x| {
                var v: T = undefined;
                for (&v) |*to| to.* = try r.get(x.child);
                return v;
            },
            .@"struct" => |s| {
                var v: T = undefined;
                inline for (s.field_names, s.field_types) |name, F| @field(v, name) = try r.get(F);
                return v;
            },
            .pointer => {
                const Elem = std.meta.Elem(T);
                const n = try r.get(u32);
                // Each has a byte at the least: no more room is taken than what came can fill.
                if (n > r.left.len) return error.Rubbish;
                if (Elem == u8) return r.a.dupe(u8, try r.bytes(n));
                const v = try r.a.alloc(Elem, n);
                for (v) |*to| to.* = try r.get(Elem);
                return v;
            },
            else => comptime unreachable,
        }
    }
};

const testing = std.testing;

test "what goes in comes out, and half of it is an error" {
    const In = struct { name: []const u8, n: ?i8 = null, two: ?[2]u64 = null };
    const T = struct { kind: enum { a, b }, yes: bool, x: f32, list: []In, words: []const []const u8 };
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var list = [_]In{ .{ .name = "one", .n = -7 }, .{ .name = "", .two = .{ 5, std.math.maxInt(u64) } } };
    const v: T = .{ .kind = .b, .yes = true, .x = 1.5, .list = &list, .words = &.{ "é", "z" } };
    var out: std.ArrayList(u8) = .empty;
    try put(&out, a, v);
    var r: Reader = .{ .left = out.items, .a = a };
    try testing.expectEqualDeep(v, try r.get(T));
    try testing.expectEqual(@as(usize, 0), r.left.len);
    for (0..out.items.len) |n| {
        r.left = out.items[0..n];
        try testing.expectError(error.Rubbish, r.get(T));
    }
    // A list longer than all there is, and a kind that there isn't.
    r.left = "\xff\xff\xff\xff1234";
    try testing.expectError(error.Rubbish, r.get([]const []const u8));
    r.left = "\x02";
    try testing.expectError(error.Rubbish, r.get(@FieldType(T, "kind")));
}
