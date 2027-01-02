//! The part of Search without a window: it keeps the list of names and answers what is typed.

const std = @import("std");
const os = @import("os");
const refresh = @import("refresh.zig");
const sys = os.sys;

/// Whoever starts it sees that it stopped. A report would make up a third of the program.
pub const panic = std.debug.no_panic;
pub const std_options: std.Options = .{ .signal_stack_size = null, .enable_segfault_handler = false, .allow_stack_tracing = false };

/// Zig 0.17.1 stops at the start of a program without the C library whose own memory for each thread
/// isn't aligned to 8 bytes or more.
threadlocal var aligned: u64 = 0;

pub fn main(init: std.process.Init.Minimal) u8 {
    @as(*volatile u64, &aligned).* = 1;
    return run(init) catch 1;
}

fn run(init: std.process.Init.Minimal) !u8 {
    const gpa = std.heap.smp_allocator;
    const env: sys.Environ = .of(init.environ);
    var it = init.args.iterate();
    _ = it.skip();
    var args: [3][:0]const u8 = undefined;
    var n: usize = 0;
    while (it.next()) |a| : (n += 1) if (n < 3) {
        args[n] = a;
    };
    if (n == 3 and std.mem.eql(u8, args[0], "refresh")) {
        const t0 = sys.monoNs();
        const mounts = os.private_file.readAlloc(gpa, "/proc/self/mounts", 4 << 20, null) catch "";
        const wrote = refresh.refresh(gpa, args[1], try refresh.farPlaces(gpa, mounts, args[1]), args[2]) catch return 1;
        say(if (wrote) "written" else "the same", (sys.monoNs() - t0) / 1000);
        return 0;
    }
    if (n == 3 and std.mem.eql(u8, args[0], "serve")) {
        try @import("serve.zig").serve(gpa, env, args[1], args[2]);
        return 0;
    }
    say("unknown words", 0);
    return 2;
}

fn say(what: []const u8, us: u64) void {
    var buf: [128]u8 = undefined;
    sys.writeAll(2, std.fmt.bufPrint(&buf, "scout-engine: {s}, {d} us\n", .{ what, us }) catch return) catch {};
}

test {
    _ = @import("tests.zig");
}
