//! The fonts there are to choose from: whole families, as fontconfig knows them. Only those that our own
//! programs can draw too, and that have letters for English: a system font without them helps nobody.

const std = @import("std");
const zui = @import("zui");
const Job = @import("../job.zig").Job;
const Text = @import("../prefs.zig").Prefs.Text;
const fonts = @import("../fonts.zig");
const Allocator = std.mem.Allocator;

const ask_for = [_][*:0]const u8{ "fc-list", "-f", "%{index}\t%{spacing}\t%{slant}\t%{family[0]}\n", ":lang=en:scalable=true:fontformat=TrueType" };

pub const Families = struct {
    arena: std.heap.ArenaAllocator,
    sans: []const []const u8 = &.{},
    mono: []const []const u8 = &.{},
    job: Job = .{},

    /// Asks once more what there is. What was known stays until the answer is here.
    pub fn look(f: *Families, env: zui.os.sys.Environ) void {
        if (!f.job.runs()) _ = f.job.start(env, &ask_for, "");
    }
    /// True: the lists are others now.
    pub fn step(f: *Families, gpa: Allocator) bool {
        const good = f.job.step(gpa) orelse return false;
        if (good) f.hear(f.job.said.items) catch return false;
        f.job.said.clearAndFree(gpa);
        return good;
    }
    pub fn deinit(f: *Families, gpa: Allocator) void {
        f.job.deinit(gpa);
        f.arena.deinit();
    }

    pub fn hear(f: *Families, said: []const u8) !void {
        var arena: std.heap.ArenaAllocator = .init(f.arena.child_allocator);
        errdefer arena.deinit();
        const a = arena.allocator();
        var sans: std.StringArrayHashMapUnmanaged(void) = .empty;
        var mono: std.StringArrayHashMapUnmanaged(void) = .empty;
        var lines = std.mem.tokenizeScalar(u8, said, '\n');
        while (lines.next()) |l| {
            var parts = std.mem.splitScalar(u8, l, '\t');
            // The low half is the face in a file that holds many; only the first is ever read.
            const index = std.fmt.parseInt(u32, parts.next() orelse continue, 10) catch 0;
            const spacing = std.fmt.parseInt(u32, parts.next() orelse continue, 10) catch 0;
            const upright = std.mem.findScalar(u8, parts.next() orelse continue, '0');
            const name = short(parts.rest());
            if (index & 0xffff != 0 or upright != 0 or name.len == 0 or name.len > Text.most or name[0] == '.') continue;
            const list = if (spacing >= 90) &mono else &sans;
            if (!list.contains(name)) try list.put(a, try a.dupe(u8, name), {});
        }
        f.sans = sorted(sans.keys());
        f.mono = sorted(mono.keys());
        f.arena.deinit();
        f.arena = arena;
    }
    fn sorted(all: [][]const u8) []const []const u8 {
        std.mem.sort([]const u8, all, {}, struct {
            fn less(_: void, x: []const u8, y: []const u8) bool {
                return std.ascii.orderIgnoreCase(x, y) == .lt;
            }
        }.less);
        return all;
    }
    fn short(name: []const u8) []const u8 {
        return std.mem.cutSuffix(u8, name, fonts.variable) orelse name;
    }

    /// Which one of `all` is in use: the chosen one, or what stands in for it.
    pub fn now(all: []const []const u8, chosen: []const u8, rest: []const []const u8) ?usize {
        return at(all, chosen) orelse for (rest) |r| {
            if (at(all, r)) |i| break i;
        } else null;
    }
    fn at(all: []const []const u8, name: []const u8) ?usize {
        return for (all, 0..) |n, i| {
            if (std.mem.eql(u8, n, name)) break i;
        } else null;
    }
};

test "families from what fontconfig says" {
    const t = std.testing;
    var f: Families = .{ .arena = .init(t.allocator) };
    defer f.deinit(t.allocator);
    try f.hear("0\t\t0\tNoto Sans\n0\t\t100\tNoto Sans\n0\t100\t0\tHack\n65536\t\t0\tInter Variable\n0\t\t0\tInter\n3\t\t0\tFrom a Collection\n0\t\t100\tOnly Slanted\n" ++
        "0\t90\t0\tTwo Widths\n0\t\t0\t.Hidden\n0\t\t0\tadwaita Sans\n0\t\t0\t" ++ @as([65]u8, @splat('x')) ++ "\nrubbish\n");
    try t.expectEqual(3, f.sans.len);
    try t.expectEqualStrings("adwaita Sans", f.sans[0]);
    try t.expectEqualStrings("Inter", f.sans[1]);
    try t.expectEqualStrings("Noto Sans", f.sans[2]);
    try t.expectEqual(2, f.mono.len);
    try t.expectEqual(2, Families.now(f.sans, "Noto Sans", &fonts.inter));
    // One that was taken away: Inter stands in for it, and is what the list says.
    try t.expectEqual(1, Families.now(f.sans, "Gone", &fonts.inter));
    try t.expectEqual(null, Families.now(f.mono, "Gone", &fonts.mono));
}
