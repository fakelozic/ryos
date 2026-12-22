//! How busy the graphics card is. NVIDIA's says it through its own library, for the card and for
//! each process; AMD's through a file, for the card only. Others: nothing yet.

const std = @import("std");
const zui = @import("zui");
const sys = zui.os.sys;

const Device = *opaque {};
const Rates = extern struct { gpu: c_uint, memory: c_uint };
const Use = extern struct { pid: c_uint, at: c_ulonglong, sm: c_uint, memory: c_uint, enc: c_uint, dec: c_uint };

const nvml = zui.os.load.Library(struct {
    nvmlInit_v2: *const fn () callconv(.c) c_int,
    nvmlShutdown: *const fn () callconv(.c) c_int,
    nvmlDeviceGetHandleByIndex_v2: *const fn (c_uint, *Device) callconv(.c) c_int,
    nvmlDeviceGetUtilizationRates: *const fn (Device, *Rates) callconv(.c) c_int,
    nvmlDeviceGetProcessUtilization: *const fn (Device, ?[*]Use, *c_uint, c_ulonglong) callconv(.c) c_int,
}, "libnvidia-ml.so.1");

pub const Gpu = struct {
    from: union(enum) { nvidia: Device, amd: sys.Path },
    /// Percent, or null when it didn't answer.
    load: ?f32 = null,
    has_shares: bool = false,
    /// The newest reading taken into account, in the driver's own time.
    seen: c_ulonglong = 0,
    /// The last ones told: the driver has new ones only every second or so, now and then later.
    uses: [64]Share = undefined,
    use_count: usize = 0,
    quiet: u32 = 0,

    const Share = struct { pid: u32, sum: f32, n: f32 };

    pub fn init(sys_root: []const u8) ?Gpu {
        // Without its driver loaded the library would only say no, slowly.
        if (sys.stat("/proc/driver/nvidia/version", true)) |_| {
            if (nvml.get()) |n| if (n.nvmlInit_v2() == 0) {
                var d: Device = undefined;
                if (n.nvmlDeviceGetHandleByIndex_v2(0, &d) == 0) return .{ .from = .{ .nvidia = d }, .has_shares = true };
                _ = n.nvmlShutdown();
            } else {} else |_| {}
        } else |_| {}
        for (0..4) |i| {
            var buf: [200]u8 = undefined;
            const p = std.fmt.bufPrint(&buf, "{s}/class/drm/card{d}/device/gpu_busy_percent", .{ sys_root, i }) catch continue;
            const path = sys.Path.from(p) catch continue;
            if (sys.stat(path.z(), true)) |_| return .{ .from = .{ .amd = path } } else |_| {}
        }
        return null;
    }

    pub fn deinit(g: *Gpu) void {
        if (g.from == .nvidia) if (nvml.get()) |n| {
            _ = n.nvmlShutdown();
        } else |_| {};
    }

    /// Reads it now; `a` is for scratch.
    pub fn step(g: *Gpu, a: std.mem.Allocator) void {
        g.load = null;
        switch (g.from) {
            .amd => |*p| {
                const fd = sys.open(p.z(), .{ .CLOEXEC = true }, 0) catch return;
                defer sys.close(fd);
                var buf: [16]u8 = undefined;
                const n = sys.read(fd, &buf) catch return;
                g.load = std.fmt.parseFloat(f32, std.mem.trim(u8, buf[0..n], " \n")) catch null;
            },
            .nvidia => |d| {
                const n = nvml.get() catch return;
                var r: Rates = undefined;
                if (n.nvmlDeviceGetUtilizationRates(d, &r) == 0) g.load = @floatFromInt(@min(100, r.gpu));
                g.quiet += 1;
                if (g.quiet > 2) g.use_count = 0;
                var count: c_uint = 0;
                _ = n.nvmlDeviceGetProcessUtilization(d, null, &count, g.seen);
                if (count == 0) return;
                const uses = a.alloc(Use, count) catch return;
                if (n.nvmlDeviceGetProcessUtilization(d, uses.ptr, &count, g.seen) != 0) return;
                var list: std.ArrayList(Share) = .initBuffer(&g.uses);
                for (uses[0..@min(count, uses.len)]) |u| {
                    if (u.at <= g.seen and g.seen != 0 or u.sm > 100) continue;
                    for (list.items) |*l| {
                        if (l.pid != u.pid) continue;
                        l.sum += @floatFromInt(u.sm);
                        l.n += 1;
                        break;
                    } else list.appendBounded(.{ .pid = u.pid, .sum = @floatFromInt(u.sm), .n = 1 }) catch break;
                }
                for (uses[0..@min(count, uses.len)]) |u| g.seen = @max(g.seen, u.at);
                g.use_count = list.items.len;
                g.quiet = 0;
            },
        }
    }

    pub fn share(g: *const Gpu, pid: u32) f32 {
        for (g.uses[0..g.use_count]) |u| if (u.pid == pid) return u.sum / u.n;
        return 0;
    }
};
