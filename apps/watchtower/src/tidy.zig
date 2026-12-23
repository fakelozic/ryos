//! Zig's hash table leaves a mark where something was taken out, and a search goes on past each:
//! where things come and go for days it is all marks, and every search looks at the whole table.

const std = @import("std");

/// How many marks there are.
pub fn marks(map: anytype) usize {
    const all = (map.metadata orelse return 0)[0..map.capacity()];
    var n: usize = 0;
    for (all) |x| n += @intFromBool(x.isTombstone());
    return n;
}

/// Puts the table in order again once a quarter of it is marks. Pointers into it are no good after.
pub fn tidy(map: anytype, context: anytype) void {
    if (marks(map) > map.capacity() / 4) map.rehash(context);
}

test "a table in which much has come and gone" {
    const testing = std.testing;
    var m: std.AutoHashMapUnmanaged(u32, u32) = .empty;
    defer m.deinit(testing.allocator);
    tidy(&m, std.hash_map.AutoContext(u32){});
    // Many at once, and then all but a few go again.
    for (0..20_000) |i| try m.put(testing.allocator, @intCast(i), @intCast(i + 1));
    for (0..19_900) |i| try testing.expect(m.remove(@intCast(i)));
    try testing.expect(marks(&m) > m.capacity() / 4);
    tidy(&m, std.hash_map.AutoContext(u32){});
    try testing.expectEqual(0, marks(&m));
    try testing.expectEqual(100, m.count());
    for (19_900..20_000) |i| try testing.expectEqual(@as(u32, @intCast(i)) + 1, m.get(@intCast(i)).?);
}
