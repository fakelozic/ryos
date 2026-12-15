//! Choices for randomized tests, from the fuzzer (`std.testing.Smith`) or from a seeded
//! `std.Random`. One test body serves both.
//!
//! Why not a Smith over random bytes for the seeded runs: outside fuzz mode a Smith reads each
//! value as a whole u64 and keeps it only when it already lies in the asked range; otherwise it
//! gives the range's minimum. Random bytes almost never do, so every choice came out as its
//! minimum. And its `eos` is true for every byte but 0.

const std = @import("std");

pub const Pick = union(enum) {
    smith: *std.testing.Smith,
    random: std.Random,

    /// A number from `lo` to `hi`, both included.
    pub fn atMost(p: Pick, lo: usize, hi: usize) usize {
        return switch (p) {
            .smith => |s| s.valueRangeAtMost(u32, @intCast(lo), @intCast(hi)),
            .random => |r| r.intRangeAtMost(usize, lo, hi),
        };
    }

    /// A number below `n` (n > 0).
    pub fn below(p: Pick, n: usize) usize {
        return switch (p) {
            .smith => |s| s.valueRangeLessThan(u32, 0, @intCast(n)),
            .random => |r| r.uintLessThan(usize, n),
        };
    }

    pub fn flip(p: Pick) bool {
        return switch (p) {
            .smith => |s| s.value(bool),
            .random => |r| r.boolean(),
        };
    }

    /// The fuzzer may end a run here; a seeded run never ends early.
    pub fn stop(p: Pick) bool {
        return switch (p) {
            .smith => |s| s.eos(),
            .random => false,
        };
    }
};
