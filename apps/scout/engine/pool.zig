//! Threads that do the parts of one piece of work together, and sleep in between. They end with the
//! program.

const std = @import("std");
const os = @import("os");
const linux = std.os.linux;

const most = 16;
var lock: os.Mutex = .{};
var threads: u32 = 0;
var next: usize = 0;
var parts: usize = 0;
var work: *const fn (ctx: *anyopaque, part: usize) void = undefined;
var with: *anyopaque = undefined;
/// Goes up with each piece of work; the threads sleep on it.
var round: u32 = 0;
/// How many parts are done; the caller sleeps on it.
var done: u32 = 0;

/// Calls `f(ctx, part)` for every part below `n`, several at a time. One caller at a time.
pub fn each(n: usize, ctx: anytype, comptime f: fn (@TypeOf(ctx), usize) void) void {
    const Ctx = @TypeOf(ctx);
    lock.lock();
    while (threads < @min(most, std.Thread.getCpuCount() catch 1) - 1) : (threads += 1)
        (std.Thread.spawn(.{ .stack_size = 1 << 20 }, help, .{}) catch break).detach();
    work = struct {
        fn go(p: *anyopaque, part: usize) void {
            f(@ptrCast(@alignCast(p)), part);
        }
    }.go;
    comptime std.debug.assert(@typeInfo(Ctx) == .pointer);
    with = @ptrCast(@constCast(ctx));
    next = 0;
    parts = n;
    @atomicStore(u32, &done, 0, .release);
    @atomicStore(u32, &round, round +% 1, .release);
    lock.unlock();
    _ = linux.futex_3arg(&round, .{ .cmd = .WAKE, .private = true }, most);
    while (step()) {}
    while (true) {
        const now = @atomicLoad(u32, &done, .acquire);
        if (now == n) return;
        _ = linux.futex_4arg(&done, .{ .cmd = .WAIT, .private = true }, now, null);
    }
}

/// Does one part. False when none is left.
fn step() bool {
    lock.lock();
    if (next >= parts) {
        lock.unlock();
        return false;
    }
    const part, const go, const ctx, const all = .{ next, work, with, parts };
    next += 1;
    lock.unlock();
    go(ctx, part);
    if (@atomicRmw(u32, &done, .Add, 1, .acq_rel) + 1 == all) _ = linux.futex_3arg(&done, .{ .cmd = .WAKE, .private = true }, 1);
    return true;
}

fn help() void {
    while (true) {
        const seen = @atomicLoad(u32, &round, .acquire);
        while (step()) {}
        _ = linux.futex_4arg(&round, .{ .cmd = .WAIT, .private = true }, seen, null);
    }
}
