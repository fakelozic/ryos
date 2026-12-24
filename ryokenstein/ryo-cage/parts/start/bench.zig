//! How much `ryo-start` takes at rest, and how long a part that rests takes to answer.
//! `zig build start -Doptimize=safe`, then `zig build bench-start -Doptimize=safe`. It measures the program
//! built into zig-out/bin (or the one named after `--`), in a runtime folder of its own.
//!
//! The part it starts is this program itself, linked as ryo-sound: a name ryo-start has in its list.

const std = @import("std");
const zui = @import("zui");
const line = @import("line");
const sys = zui.os.sys;
const spawn = zui.os.spawn;
const linux = std.os.linux;

const Asked = union(enum) { leave };

const ms = std.time.ns_per_ms;

/// The part: answers ping, and ends when told to.
fn serve(env: sys.Environ) !void {
    var part: line.Server(Asked, struct {}) = try .init(std.heap.c_allocator, env, "sound");
    defer part.deinit();
    while (true) {
        while (part.next()) |event| {
            if (event == .asked) return;
        }
        part.wait(null);
    }
}

fn read(pid: linux.pid_t, file: []const u8, buf: []u8) ![]const u8 {
    var name: [64]u8 = undefined;
    const path = try std.fmt.bufPrintSentinel(&name, "/proc/{d}/{s}", .{ pid, file }, 0);
    const fd = try sys.open(path.ptr, .{}, 0);
    defer sys.close(fd);
    return buf[0..try sys.read(fd, buf)];
}

/// The number after this word at the start of a line.
fn number(text: []const u8, word: []const u8) u64 {
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |l| {
        const rest = std.mem.cutPrefix(u8, l, word) orelse continue;
        var words = std.mem.tokenizeAny(u8, rest, " \t");
        return std.fmt.parseInt(u64, words.next() orelse break, 10) catch break;
    }
    return 0;
}

/// Connects, pings, and waits for the pong. With `leave` the part ends afterwards.
fn ask(env: sys.Environ, leave: bool) !u64 {
    const began = sys.monoNs();
    var w: line.Wire = .init(std.heap.c_allocator, try line.place.call(env, "sound"));
    defer w.deinit();
    _ = w.say(line.Ping{ .ping = .{} });
    w.flush();
    while (true) {
        while (w.next()) |l| {
            _ = line.read(line.Pong, l) catch continue;
            const took = sys.monoNs() - began;
            if (leave) {
                _ = w.say(@as(Asked, .leave));
                w.flush();
                // Until it is gone.
                while (!w.closed) {
                    _ = w.fill();
                    while (w.next()) |_| {}
                    sys.sleepNs(ms);
                }
            }
            return took;
        }
        if (w.closed or sys.monoNs() - began > 5000 * ms) return error.NoAnswer;
        var fds = [_]linux.pollfd{.{ .fd = w.fd, .events = linux.POLL.IN, .revents = 0 }};
        try sys.poll(&fds, 100 * ms);
        _ = w.fill();
    }
}

pub fn main(init: std.process.Init.Minimal) !void {
    var arena: std.heap.ArenaAllocator = .init(std.heap.c_allocator);
    defer arena.deinit();
    const args = try init.args.toSlice(arena.allocator());
    if (std.mem.endsWith(u8, args[0], "/ryo-sound")) return serve(.of(init.environ));

    const program: [:0]const u8 = if (args.len > 1) args[1] else "zig-out/bin/ryo-start";
    if (!spawn.runnable(program.ptr)) return std.debug.print("{s} isn't there: zig build start -Doptimize=safe\n", .{program});
    var room: line.place.Room = undefined;
    try room.init();
    defer room.deinit();
    var buf: [4096]u8 = undefined;
    var self: [4096]u8 = undefined;
    const n = try sys.check(linux.readlink("/proc/self/exe", &self, self.len - 1));
    self[n] = 0;
    const link = try sys.Path.join(&.{ room.dir.slice(), "ryo-sound" });
    _ = try sys.check(linux.symlinkat(self[0..n :0].ptr, linux.AT.FDCWD, link.z()));

    const pid = try spawn.spawn(program.ptr, &.{program.ptr}, .{
        .environ = room.env(),
        .stderr = 2,
        .set = &.{.{ .name = "RYO_PARTS", .value = room.dir.slice() }},
    });
    defer {
        _ = linux.kill(pid, .TERM);
        _ = spawn.wait(pid) catch {};
    }
    const env = room.env();
    for (0..500) |_| {
        sys.close(line.place.call(env, "start") catch {
            sys.sleepNs(10 * ms);
            continue;
        });
        break;
    }
    sys.sleepNs(200 * ms);
    const pss = number(try read(pid, "smaps_rollup", &buf), "Pss:");
    const before = number(try read(pid, "status", &buf), "voluntary_ctxt_switches:");
    sys.sleepNs(2000 * ms);
    const after = number(try read(pid, "status", &buf), "voluntary_ctxt_switches:");
    std.debug.print("ryo-start at rest: {d} kB (Pss), woke {d} times in 2 s\n", .{ pss, after - before });

    var times: [21]u64 = undefined;
    for (&times) |*took| {
        took.* = try ask(env, true);
        // ryo-start leaves a part that ended at least 100 ms.
        sys.sleepNs(150 * ms);
    }
    std.mem.sort(u64, &times, {}, std.sort.asc(u64));
    std.debug.print("from connecting to a part that rests until its first pong: usually {d} µs, at worst {d} µs ({d} times)\n", .{ times[times.len / 2] / 1000, times[times.len - 1] / 1000, times.len });
    _ = try ask(env, false);
    std.debug.print("ryo-start with its part running: {d} kB (Pss)\n", .{number(try read(pid, "smaps_rollup", &buf), "Pss:")});
}
