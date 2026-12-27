//! Runs an app's tests side by side: a few processes share them, each takes the next one that nobody has begun. Only
//! what fails is told, and at the end how many there were. A test that crashes its process counts as failed; the others
//! go on without it.

const std = @import("std");
const builtin = @import("builtin");

const linux = std.os.linux;
const testing = std.testing;

const most = 6;
const Shared = struct {
    next: std.atomic.Value(usize) = .init(0),
    ok: std.atomic.Value(usize) = .init(0),
    skipped: std.atomic.Value(usize) = .init(0),
    failed: std.atomic.Value(usize) = .init(0),
    /// What each process is at, for the case that it dies of it.
    at: [most]usize = @splat(0),
};

pub fn main(init: std.process.Init.Minimal) void {
    const tests = builtin.test_functions;
    const map = linux.mmap(null, @sizeOf(Shared), .{ .READ = true, .WRITE = true }, .{ .TYPE = .SHARED, .ANONYMOUS = true }, -1, 0);
    if (linux.errno(map) != .SUCCESS) @panic("no memory to share");
    const s: *Shared = @ptrFromInt(map);
    s.* = .{};
    const cores = std.Thread.getCpuCount() catch 1;
    var pids: [most]linux.pid_t = @splat(0);
    const n = @min(most, @max(1, cores / 2), tests.len);
    for (pids[0..n], 0..) |*pid, i| pid.* = child(init, s, i);
    while (true) {
        var status: i32 = 0;
        const rc = linux.waitpid(-1, &status, 0);
        if (linux.errno(rc) == .INTR) continue;
        if (linux.errno(rc) != .SUCCESS) break;
        const i = std.mem.findScalar(linux.pid_t, pids[0..n], @intCast(rc)) orelse continue;
        if (status == 0) continue;
        _ = s.failed.fetchAdd(1, .monotonic);
        std.debug.print("{s}: ended its process (status {x})\n", .{ tests[s.at[i]].name, status });
        pids[i] = child(init, s, i);
    }
    const failed = s.failed.load(.monotonic);
    std.debug.print("{d} passed, {d} skipped, {d} failed\n", .{ s.ok.load(.monotonic), s.skipped.load(.monotonic), failed });
    if (failed > 0) std.process.exit(1);
}

fn child(init: std.process.Init.Minimal, s: *Shared, me: usize) linux.pid_t {
    const rc = linux.fork();
    if (linux.errno(rc) != .SUCCESS) @panic("can't fork");
    if (rc != 0) return @intCast(rc);
    // Nothing of it stays behind when the others are stopped.
    _ = linux.prctl(@intFromEnum(linux.PR.SET_PDEATHSIG), @intFromEnum(linux.SIG.KILL), 0, 0, 0);
    const tests = builtin.test_functions;
    while (true) {
        const i = s.next.fetchAdd(1, .monotonic);
        if (i >= tests.len) std.process.exit(0);
        s.at[me] = i;
        testing.allocator_instance = .init(std.heap.page_allocator, .{ .canary = 0xc3a701ba, .check_write_after_free = true });
        testing.io_instance = .init(testing.allocator, .{ .argv0 = .init(init.args), .environ = init.environ });
        testing.log_level = .warn;
        testing.environ = init.environ;
        var bad = false;
        if (tests[i].func()) {
            _ = s.ok.fetchAdd(1, .monotonic);
        } else |err| if (err == error.SkipZigTest) {
            _ = s.skipped.fetchAdd(1, .monotonic);
        } else {
            bad = true;
            std.debug.print("{s}: {t}\n", .{ tests[i].name, err });
            if (@errorReturnTrace()) |trace| std.debug.dumpErrorReturnTrace(trace);
        }
        testing.io_instance.deinit();
        if (testing.allocator_instance.deinit() != 0) {
            bad = true;
            std.debug.print("{s}: leaked memory\n", .{tests[i].name});
        }
        if (bad) _ = s.failed.fetchAdd(1, .monotonic);
    }
}
