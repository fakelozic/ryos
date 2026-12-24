//! How busy the graphics card is, its memory, heat and power. NVIDIA's says it through its own
//! library, for the card and for each process; AMD's through files, for the card only. Others:
//! nothing yet.

const std = @import("std");
const zui = @import("zui");
const facts = @import("facts.zig");
const sys = zui.os.sys;

const Device = *opaque {};
const Rates = extern struct { gpu: c_uint, memory: c_uint };
const Memory = extern struct { all: c_ulonglong, free: c_ulonglong, used: c_ulonglong };
const Use = extern struct { pid: c_uint, at: c_ulonglong, sm: c_uint, memory: c_uint, enc: c_uint, dec: c_uint };

const nvml = zui.os.load.Library(struct {
    nvmlInit_v2: *const fn () callconv(.c) c_int,
    nvmlShutdown: *const fn () callconv(.c) c_int,
    nvmlDeviceGetHandleByIndex_v2: *const fn (c_uint, *Device) callconv(.c) c_int,
    nvmlDeviceGetName: *const fn (Device, [*]u8, c_uint) callconv(.c) c_int,
    nvmlDeviceGetMemoryInfo: *const fn (Device, *Memory) callconv(.c) c_int,
    nvmlDeviceGetTemperature: *const fn (Device, c_uint, *c_uint) callconv(.c) c_int,
    nvmlDeviceGetPowerUsage: *const fn (Device, *c_uint) callconv(.c) c_int,
    nvmlDeviceGetUtilizationRates: *const fn (Device, *Rates) callconv(.c) c_int,
    nvmlDeviceGetProcessUtilization: *const fn (Device, ?[*]Use, *c_uint, c_ulonglong) callconv(.c) c_int,
}, "libnvidia-ml.so.1");

pub const Gpu = struct {
    from: union(enum) { nvidia: Device, amd: sys.Path },
    /// Percent, or NaN when it didn't answer; as the rest of these.
    load: f32 = nan,
    /// GB of its own memory in use, and all there is of it.
    vram: f32 = nan,
    vram_all: f32 = 0,
    /// °C.
    heat: f32 = nan,
    watts: f32 = nan,
    /// Percent of what it has for playing video and for recording it.
    decode: f32 = nan,
    encode: f32 = nan,
    name_buf: [96]u8 = undefined,
    name: []const u8 = "",
    has_shares: bool = false,
    /// The newest reading taken into account, in the driver's own time.
    seen: c_ulonglong = 0,
    /// The last ones told: the driver has new ones only every second or so, now and then later.
    uses: [64]Share = undefined,
    use_count: usize = 0,
    quiet: u32 = 0,
    turn: u32 = 0,

    /// What one process used, over `n` readings.
    const Share = struct { pid: u32, sum: f32, dec: f32, enc: f32, n: f32 };
    const nan = std.math.nan(f32);
    const gib = 1024.0 * 1024 * 1024;

    /// `small`: without NVIDIA's library, which takes much memory. Then nothing is read where it would be
    /// used, not another card.
    pub fn init(proc_root: []const u8, sys_root: []const u8, small: bool) ?Gpu {
        // Without its driver loaded the library would only say no, slowly.
        const driver = sys.Path.join(&.{ proc_root, "driver/nvidia/version" }) catch return null;
        if (sys.stat(driver.z(), true)) |_| {
            if (small) return null;
            if (nvml.get()) |n| if (n.nvmlInit_v2() == 0) {
                var d: Device = undefined;
                if (n.nvmlDeviceGetHandleByIndex_v2(0, &d) == 0) return .{ .from = .{ .nvidia = d }, .has_shares = true };
                _ = n.nvmlShutdown();
            } else {} else |_| {}
        } else |_| {}
        for (0..4) |i| {
            var buf: [200]u8 = undefined;
            const p = std.fmt.bufPrint(&buf, "{s}/class/drm/card{d}/device", .{ sys_root, i }) catch continue;
            const path = sys.Path.from(p) catch continue;
            if (facts.number(u32, "{s}/gpu_busy_percent", .{path.slice()}) != null) return .{ .from = .{ .amd = path } };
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
        g.load = nan;
        switch (g.from) {
            .amd => |*p| {
                const d = p.slice();
                g.name = "AMD graphics";
                g.load = @floatFromInt(@min(100, facts.number(u32, "{s}/gpu_busy_percent", .{d}) orelse return));
                // Its one engine for video does both.
                g.decode = if (facts.number(u32, "{s}/vcn_busy_percent", .{d})) |v| @floatFromInt(@min(100, v)) else nan;
                g.vram = gb(facts.number(u64, "{s}/mem_info_vram_used", .{d}));
                g.vram_all = gb(facts.number(u64, "{s}/mem_info_vram_total", .{d}) orelse 0);
                for (0..24) |i| {
                    const t = facts.number(i32, "{s}/hwmon/hwmon{d}/temp1_input", .{ d, i }) orelse continue;
                    g.heat = facts.degrees(t);
                    g.watts = if (facts.number(u64, "{s}/hwmon/hwmon{d}/power1_average", .{ d, i })) |w| @as(f32, @floatFromInt(w)) / 1e6 else nan;
                    break;
                }
            },
            .nvidia => |d| {
                const n = nvml.get() catch return;
                if (g.name.len == 0 and n.nvmlDeviceGetName(d, &g.name_buf, g.name_buf.len) == 0) {
                    const full = std.mem.sliceTo(&g.name_buf, 0);
                    g.name = std.mem.cutPrefix(u8, full, "NVIDIA ") orelse full;
                }
                var r: Rates = undefined;
                if (n.nvmlDeviceGetUtilizationRates(d, &r) == 0) g.load = @floatFromInt(@min(100, r.gpu));
                // Each of these takes the driver a millisecond, and none of them hurries.
                const turn = g.turn % 3;
                const first = g.turn == 0;
                g.turn += 1;
                var m: Memory = undefined;
                if ((first or turn == 0) and n.nvmlDeviceGetMemoryInfo(d, &m) == 0) {
                    g.vram = gb(m.used);
                    g.vram_all = gb(m.all);
                }
                var v: c_uint = 0;
                if (first or turn == 1) g.heat = if (n.nvmlDeviceGetTemperature(d, 0, &v) == 0) @floatFromInt(v) else nan;
                if (first or turn == 2) g.watts = if (n.nvmlDeviceGetPowerUsage(d, &v) == 0) @as(f32, @floatFromInt(v)) / 1000 else nan;
                g.shares(n, d, a);
                g.decode = if (g.has_shares) 0 else nan;
                g.encode = g.decode;
                for (g.uses[0..g.use_count]) |u| {
                    g.decode = @min(100, g.decode + u.dec / u.n);
                    g.encode = @min(100, g.encode + u.enc / u.n);
                }
            },
        }
    }

    /// What each process used lately.
    fn shares(g: *Gpu, n: anytype, d: Device, a: std.mem.Allocator) void {
        g.quiet += 1;
        if (g.quiet > 2) g.use_count = 0;
        var count: c_uint = 0;
        const not_supported = 3;
        if (n.nvmlDeviceGetProcessUtilization(d, null, &count, g.seen) == not_supported) g.has_shares = false;
        if (count == 0) return;
        const uses = a.alloc(Use, count) catch return;
        if (n.nvmlDeviceGetProcessUtilization(d, uses.ptr, &count, g.seen) != 0) return;
        const told = uses[0..@min(count, uses.len)];
        var list: std.ArrayList(Share) = .initBuffer(&g.uses);
        for (told) |u| {
            if (u.at <= g.seen and g.seen != 0 or u.sm > 100 or u.dec > 100 or u.enc > 100) continue;
            const s = for (list.items) |*s| {
                if (s.pid == u.pid) break s;
            } else blk: {
                list.appendBounded(.{ .pid = u.pid, .sum = 0, .dec = 0, .enc = 0, .n = 0 }) catch break;
                break :blk &list.items[list.items.len - 1];
            };
            s.sum += @floatFromInt(u.sm);
            s.dec += @floatFromInt(u.dec);
            s.enc += @floatFromInt(u.enc);
            s.n += 1;
        }
        for (told) |u| g.seen = @max(g.seen, u.at);
        g.use_count = list.items.len;
        g.quiet = 0;
    }

    fn gb(bytes: ?u64) f32 {
        return @floatCast(@as(f64, @floatFromInt(bytes orelse return nan)) / gib);
    }

    pub fn share(g: *const Gpu, pid: u32) f32 {
        for (g.uses[0..g.use_count]) |u| if (u.pid == pid) return u.sum / u.n;
        return 0;
    }
};
