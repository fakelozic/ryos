//! `zig build replay`: runs replay scripts (replay.zig has the format) and says which failed.
//!
//!   replay PATH...     each PATH a script, or a folder of `*.replay` scripts (sorted by name)
//!
//! Exits 0 when every script passes both ways, 1 otherwise.

const std = @import("std");
const replay = @import("replay.zig");

pub fn main(init: std.process.Init) !u8 {
    const io = init.io;
    const gpa = init.gpa;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    var buf: [4096]u8 = undefined;
    var fw: std.Io.File.Writer = .initStreaming(.stdout(), io, &buf);
    const out = &fw.interface;
    var paths: std.ArrayList([]const u8) = .empty;
    for (args[1..]) |arg| {
        var dir = std.Io.Dir.cwd().openDir(io, arg, .{ .iterate = true }) catch |err| switch (err) {
            error.NotDir => {
                try paths.append(init.arena.allocator(), arg);
                continue;
            },
            else => return err,
        };
        defer dir.close(io);
        var it = dir.iterate();
        const first = paths.items.len;
        while (try it.next(io)) |e| {
            if (e.kind != .file or !std.mem.endsWith(u8, e.name, ".replay")) continue;
            try paths.append(init.arena.allocator(), try std.fs.path.join(init.arena.allocator(), &.{ arg, e.name }));
        }
        std.mem.sort([]const u8, paths.items[first..], {}, struct {
            fn lt(_: void, a: []const u8, b: []const u8) bool {
                return std.mem.lessThan(u8, a, b);
            }
        }.lt);
    }
    var failed: usize = 0;
    for (paths.items) |path| {
        const script = try std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(1 << 20));
        defer gpa.free(script);
        var here: Here = .{ .io = io, .dir = std.fs.path.dirname(path) orelse "." };
        const files: replay.Files = .{ .ctx = &here, .read = Here.read };
        const ok = replay.runBoth(gpa, script, files, out) catch |err| switch (err) {
            error.BadScript => false,
            else => return err,
        };
        if (!ok) failed += 1;
        try out.print("{s} {s}\n", .{ if (ok) "ok  " else "FAIL", path });
    }
    try out.print("{d} of {d} replays passed\n", .{ paths.items.len - failed, paths.items.len });
    try out.flush();
    return if (failed == 0 and paths.items.len > 0) 0 else 1;
}

/// Reads `start-file` paths relative to the script's folder.
const Here = struct {
    io: std.Io,
    dir: []const u8,

    fn read(ctx: *anyopaque, gpa: std.mem.Allocator, path: []const u8) anyerror![]u8 {
        const h: *Here = @ptrCast(@alignCast(ctx));
        const full = try std.fs.path.join(gpa, &.{ h.dir, path });
        defer gpa.free(full);
        return std.Io.Dir.cwd().readFileAlloc(h.io, full, gpa, .limited(64 << 20));
    }
};
