//! For tests/torture.sh: `torture move|copy FROM TO`, to be killed at any moment or run on a disk
//! that is too small.

const std = @import("std");
const fs = @import("shared").fs;
const jobs = @import("jobs.zig");
const trash_mod = @import("shared").trash;

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const trash: trash_mod.Trash = .{ .gpa = init.gpa, .home = args[4] };
    var p: fs.Progress = .{};
    const t: jobs.Job.Transfer = .{ .from = &.{args[2]}, .to = args[3] };
    var r = jobs.run(init.gpa, &trash, .empty, if (std.mem.eql(u8, args[1], "move")) .{ .move = t } else if (std.mem.eql(u8, args[1], "copy")) .{ .copy = t } else .{ .discard = t.from }, &p);
    defer r.deinit();
    std.debug.print("worked {d}, trouble {d}: {s} {s}\n", .{ r.worked, r.trouble.count, r.trouble.name(), if (r.trouble.count > 0) fs.say(r.trouble.err) else "" });
}
