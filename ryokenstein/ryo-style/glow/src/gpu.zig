//! How busy and how warm the graphics card is. NVIDIA's says it through its own library, AMD's through
//! files. Others: nothing yet. From Watchtower.
//!
//! NVIDIA's library takes 20 MB and keeps them. So it is loaded by a helper, this same program with
//! `helper_word`, that lives only while somebody looks.

const std = @import("std");
const zui = @import("zui");
const number = @import("stats.zig").number;
const sys = zui.os.sys;
const spawn = zui.os.spawn;
const linux = std.os.linux;

pub const helper_word = "--card";

const Device = *opaque {};
const Rates = extern struct { gpu: c_uint, memory: c_uint };
const nvml = zui.os.load.Library(struct {
    nvmlInit_v2: *const fn () callconv(.c) c_int,
    nvmlShutdown: *const fn () callconv(.c) c_int,
    nvmlDeviceGetHandleByIndex_v2: *const fn (c_uint, *Device) callconv(.c) c_int,
    nvmlDeviceGetTemperature: *const fn (Device, c_uint, *c_uint) callconv(.c) c_int,
    nvmlDeviceGetUtilizationRates: *const fn (Device, *Rates) callconv(.c) c_int,
}, "libnvidia-ml.so.1");

const nan = std.math.nan(f32);
/// Percent and °C, or NaN when the card didn't answer.
const Answer = extern struct { load: f32 = nan, heat: f32 = nan };

/// The helper: answers each byte that comes in, until nobody is there any more.
pub fn help() void {
    // Lists of what runs show this name.
    _ = linux.prctl(@backingInt(linux.PR.SET_NAME), @intFromPtr(@as([*:0]const u8, "ryo-panel")), 0, 0, 0);
    const n = nvml.get() catch return;
    if (n.nvmlInit_v2() != 0) return;
    var d: Device = undefined;
    if (n.nvmlDeviceGetHandleByIndex_v2(0, &d) != 0) return;
    var one: [1]u8 = undefined;
    while ((sys.read(0, &one) catch 0) == 1) {
        var a: Answer = .{};
        var r: Rates = undefined;
        if (n.nvmlDeviceGetUtilizationRates(d, &r) == 0) a.load = @floatFromInt(@min(100, r.gpu));
        var v: c_uint = 0;
        if (n.nvmlDeviceGetTemperature(d, 0, &v) == 0) a.heat = @floatFromInt(v);
        sys.writeAll(1, std.mem.asBytes(&a)) catch return;
    }
}

pub const Gpu = struct {
    from: union(enum) { helper: struct { pid: spawn.pid_t, fd: sys.fd_t }, amd: sys.Path },
    load: f32 = nan,
    heat: f32 = nan,

    pub fn init(sys_root: []const u8, env: sys.Environ) ?Gpu {
        // Without its driver loaded the library would only say no, slowly.
        if (sys.stat("/proc/driver/nvidia/version", true)) |_| {
            if (start("/proc/self/exe", helper_word, env)) |g| return g else |_| {}
        } else |_| {}
        for (0..4) |i| {
            var buf: [200]u8 = undefined;
            const path = sys.Path.from(std.fmt.bufPrint(&buf, "{s}/class/drm/card{d}/device", .{ sys_root, i }) catch continue) catch continue;
            if (file(&path, "gpu_busy_percent", .{}) != null) return .{ .from = .{ .amd = path } };
        }
        return null;
    }

    fn start(path: [*:0]const u8, word: [*:0]const u8, env: sys.Environ) !Gpu {
        const pair = try sys.socketPair();
        errdefer sys.close(pair[0]);
        defer sys.close(pair[1]);
        const pid = try spawn.spawn(path, &.{ "ryo-panel", word }, .{ .environ = env, .stdin = pair[1], .stdout = pair[1] });
        return .{ .from = .{ .helper = .{ .pid = pid, .fd = pair[0] } } };
    }

    pub fn deinit(g: *Gpu) void {
        if (g.from != .helper) return;
        sys.close(g.from.helper.fd);
        _ = linux.kill(g.from.helper.pid, .KILL);
        _ = spawn.wait(g.from.helper.pid) catch {};
    }

    pub fn step(g: *Gpu) void {
        switch (g.from) {
            .amd => |*p| {
                g.load = if (file(p, "gpu_busy_percent", .{})) |v| @floatFromInt(@min(100, v)) else nan;
                g.heat = for (0..24) |i| {
                    if (file(p, "hwmon/hwmon{d}/temp1_input", .{i})) |t| break @as(f32, @floatFromInt(t)) / 1000;
                } else nan;
            },
            .helper => |h| {
                sys.writeAll(h.fd, "?") catch return g.gone();
                // It takes a moment the first time. What comes too late counts the next time.
                var fds = [1]linux.pollfd{.{ .fd = h.fd, .events = linux.POLL.IN, .revents = 0 }};
                if (linux.errno(linux.poll(&fds, 1, 400)) != .SUCCESS or fds[0].revents == 0) return;
                var got: [8]Answer = undefined;
                const n = (sys.read(h.fd, std.mem.sliceAsBytes(&got)) catch 0) / @sizeOf(Answer);
                if (n == 0) return g.gone();
                g.load = got[n - 1].load;
                g.heat = got[n - 1].heat;
            },
        }
    }

    /// The helper ended: its last numbers aren't true any more.
    fn gone(g: *Gpu) void {
        g.load = nan;
        g.heat = nan;
    }

    fn file(folder: *const sys.Path, comptime name: []const u8, args: anytype) ?u64 {
        var buf: [300]u8 = undefined;
        return number(std.fmt.bufPrintSentinel(&buf, "{s}/" ++ name, .{folder.slice()} ++ args, 0) catch return null);
    }
};

test "a helper that answers, and one that dies" {
    const t = std.testing;
    const env: sys.Environ = .{ .block = &[_:null]?[*:0]const u8{"PATH=/usr/bin"} };
    // `cat` gives back what it gets, and so an answer that was put in before the question.
    var g = try Gpu.start("/usr/bin/cat", "-u", env);
    g.step();
    try t.expect(std.math.isNan(g.load));
    try sys.writeAll(g.from.helper.fd, std.mem.asBytes(&Answer{ .load = 7, .heat = 50 }));
    sys.sleepNs(20 * std.time.ns_per_ms);
    g.step();
    try t.expect(g.load == 7 and g.heat == 50);
    // It dies later: nothing is shown then, not what it said last.
    _ = linux.kill(g.from.helper.pid, .KILL);
    sys.sleepNs(20 * std.time.ns_per_ms);
    g.step();
    try t.expect(std.math.isNan(g.load) and std.math.isNan(g.heat));
    g.deinit();
    var dead = try Gpu.start("/usr/bin/true", "x", env);
    sys.sleepNs(20 * std.time.ns_per_ms);
    dead.step();
    dead.step();
    try t.expect(std.math.isNan(dead.heat));
    dead.deinit();
}
