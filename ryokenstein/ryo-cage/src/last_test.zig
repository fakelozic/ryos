//! The last test of all: what the others shared is put away.

const testing = @import("std").testing;
const Shop = @import("card_tests.zig").Shop;

test "the end" {
    // The last test in this file: both cards go, and nothing may be left of them.
    Shop.close();
    try testing.expectEqual(@as(usize, 0), Shop.leaks());
}
