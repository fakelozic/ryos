//! ryo-part: which program does which job of the desktop, and changing that.

const std = @import("std");
const zui = @import("zui");
const part = @import("part");
const sys = zui.os.sys;

pub fn main(init: std.process.Init.Minimal) u8 {
    zui.os.signals.ignorePipe();
    var arena: std.heap.ArenaAllocator = .init(std.heap.c_allocator);
    defer arena.deinit();
    const gpa = arena.allocator();
    const args = init.args.toSlice(gpa) catch return say(1, "out of memory", .{});
    const todo = part.arguments(args[@min(1, args.len)..]) orelse {
        std.debug.print("{s}", .{part.usage});
        return 2;
    };
    if (todo == .help) {
        sys.writeAll(1, part.usage) catch return 1;
        return 0;
    }
    return run(gpa, .of(init.environ), todo) catch |err| say(1, "{s}", .{switch (err) {
        error.NotThere => "ryo-start isn't running, so nothing can be changed.",
        error.Silent => "ryo-start doesn't answer.",
        error.NoFolder => "HOME or XDG_RUNTIME_DIR isn't set.",
        error.NoJob => "There is no such job. \"ryo-part\" lists them.",
        error.NoProgram => "There is no such program, or it can't be started.",
        error.Theirs => "In ~/.local/lib/ryo/parts lies a program of yours with that name. Move it away first.",
        error.NameTooLong => "That path is too long.",
        error.WriteFailed => "out of memory",
        else => |other| sys.describe(other),
    }});
}

fn run(gpa: std.mem.Allocator, env: sys.Environ, todo: part.Todo) !u8 {
    var talk: part.Talk = try .init(gpa, env);
    defer talk.deinit();
    switch (todo) {
        .help => unreachable,
        .list => {
            var out: std.Io.Writer.Allocating = .init(gpa);
            try part.list(&talk, &out.writer);
            try sys.writeAll(1, out.written());
            return 0;
        },
        .@"try", .use => |it| {
            const program = try talk.find(it);
            const now = todo == .use;
            return switch (try if (now) talk.use(it.job, program.slice()) else talk.onTrial(it.job, program.slice())) {
                .works => say(0, "{s} does \"{s}\" now{s}. To undo it: ryo-part back {s}", .{ program.slice(), it.job, if (now) "" else ", until you log out", it.job }),
                .broke => say(1, "{s} broke again and again. The one before does \"{s}\" again.", .{ program.slice(), it.job }),
                .silent => say(1, "{s} doesn't answer. The one before does \"{s}\" again.", .{ program.slice(), it.job }),
            };
        },
        .back => |job| return switch (try talk.back(job)) {
            .works => say(0, "The desktop's own program does \"{s}\".", .{job}),
            else => say(1, "The desktop's own program for \"{s}\" doesn't answer.", .{job}),
        },
    }
}

fn say(code: u8, comptime format: []const u8, args: anytype) u8 {
    var buf: [1000]u8 = undefined;
    const text = std.fmt.bufPrint(&buf, format ++ "\n", args) catch return 1;
    sys.writeAll(if (code == 0) 1 else 2, text) catch return 1;
    return code;
}
