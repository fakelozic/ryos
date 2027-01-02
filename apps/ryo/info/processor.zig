//! The processor.

const std = @import("std");
const things = @import("things.zig");
const readings = @import("frame").shared.readings;
const Readings = things.Readings;
const Thing = things.Thing;
const has = std.mem.find;

pub fn read(r: Readings) []const Thing {
    const info = r.text("/proc/cpuinfo", .{}) orelse return &.{};
    const cpu = "/sys/devices/system/cpu";
    var f: things.Facts = .{ .r = r };
    var threads: u32 = 0;
    var most: u64 = 0;
    var last_cache: [2]u64 = .{ 0, 0 };
    var cores: std.ArrayList(u64) = .empty;
    var packages: std.ArrayList(u64) = .empty;
    var caches: std.ArrayList([]const u8) = .empty;
    for (r.names(cpu, .{})) |name| {
        const n = std.fmt.parseInt(u32, std.mem.cutPrefix(u8, name, "cpu") orelse continue, 10) catch continue;
        const core = r.number(u64, cpu ++ "/cpu{d}/topology/core_id", .{n}) orelse continue;
        const package = r.number(u64, cpu ++ "/cpu{d}/topology/physical_package_id", .{n}) orelse 0;
        threads += 1;
        once(r, u64, &cores, package << 32 | core);
        once(r, u64, &packages, package);
        most = @max(most, r.number(u64, cpu ++ "/cpu{d}/cpufreq/cpuinfo_max_freq", .{n}) orelse 0);
        // The largest of its caches; those that several share are counted once.
        for (r.names(cpu ++ "/cpu{d}/cache", .{n})) |c| {
            const level = r.number(u64, cpu ++ "/cpu{d}/cache/{s}/level", .{ n, c }) orelse continue;
            if (level < last_cache[0]) continue;
            if (level > last_cache[0]) {
                last_cache = .{ level, 0 };
                caches.clearRetainingCapacity();
            }
            const key = r.line(cpu ++ "/cpu{d}/cache/{s}/shared_cpu_list", .{ n, c }) orelse continue;
            for (caches.items) |x| {
                if (std.mem.eql(u8, x, key)) break;
            } else {
                caches.append(r.a, key) catch {};
                last_cache[1] += (readings.count(r.line(cpu ++ "/cpu{d}/cache/{s}/size", .{ n, c }) orelse "") orelse 0) * 1024;
            }
        }
    }
    const fast = threadsIn(r.line("/sys/devices/cpu_core/cpus", .{}));
    const slow = threadsIn(r.line("/sys/devices/cpu_atom/cpus", .{}));
    if (cores.items.len > 0) {
        const all = cores.items.len;
        const at_once = if (threads > all) r.say(", working on {d} things at once", .{threads}) else "";
        // The small ones do one thing at a time each.
        f.brief("Cores", if (fast > 0 and slow > 0 and slow < all) r.say("{d}, {d} fast and {d} sparing{s}", .{ all, all - slow, slow, at_once }) else r.say("{d}{s}", .{ all, at_once }));
    }
    const usual: u64 = r.number(u64, cpu ++ "/cpu0/cpufreq/base_frequency", .{}) orelse (r.number(u64, cpu ++ "/cpu0/acpi_cppc/nominal_freq", .{}) orelse 0) * 1000;
    f.brief("Speed", if (usual > 0 and most > usual) r.say("{s}, up to {s}", .{ ghz(r, usual), ghz(r, most) }) else if (most > 0) r.say("Up to {s}", .{ghz(r, most)}) else null);
    if (last_cache[1] > 0) f.add("Memory of its own", r.say("{s} (L{d} cache)", .{ things.memory(r, last_cache[1]), last_cache[0] }));
    if (packages.items.len > 1) f.add("How many", r.say("{d} processors", .{packages.items.len}));
    const maker = readings.value(info, ':', "vendor_id") orelse "";
    f.add("Made by", if (std.mem.eql(u8, maker, "GenuineIntel")) "Intel" else if (std.mem.eql(u8, maker, "AuthenticAMD")) "AMD" else maker);
    const flags = r.say(" {s} ", .{readings.value(info, ':', "flags") orelse ""});
    f.add("Kind", if (stepOf(flags)) |l| r.say("64-bit, x86-64-v{d}", .{l}) else null);
    if (has(u8, flags, " vmx ") != null or has(u8, flags, " svm ") != null) f.add("Virtual machines", if (r.has("/dev/kvm", .{})) "It can run them" else "It could run them, but that is turned off in the computer’s firmware");
    f.add("Encryption", if (has(u8, flags, " aes ") != null) "Built in (AES)" else null);
    f.add("Known weaknesses", weaknesses(r));
    f.add("Microcode", readings.value(info, ':', "microcode"));
    if (readings.value(info, ':', "cpu family")) |family| f.add("Family, model, stepping", r.say("{s}, {s}, {s}", .{ family, readings.value(info, ':', "model") orelse "?", readings.value(info, ':', "stepping") orelse "?" }));
    const list = r.a.alloc(Thing, 1) catch return &.{};
    list[0] = .{ .name = tidy(r, readings.value(info, ':', "model name") orelse "Processor"), .sign = .processor, .facts = f.list.items };
    return list;
}
fn once(r: Readings, comptime T: type, list: *std.ArrayList(T), v: T) void {
    if (std.mem.findScalar(T, list.items, v) == null) list.append(r.a, v) catch {};
}
fn ghz(r: Readings, khz: u64) []const u8 {
    return r.say("{d:.1} GHz", .{@as(f64, @floatFromInt(khz)) / 1e6});
}
/// How many "0-11,16" are.
fn threadsIn(list: ?[]const u8) usize {
    var n: usize = 0;
    var parts = std.mem.tokenizeScalar(u8, list orelse return 0, ',');
    while (parts.next()) |p| {
        const a, const b = std.mem.cutScalar(u8, p, '-') orelse .{ p, p };
        const from = std.fmt.parseInt(usize, a, 10) catch continue;
        n += (std.fmt.parseInt(usize, b, 10) catch continue) -| from + 1;
    }
    return n;
}
/// Which of the four steps of x86-64 it is on: what programs may be built for.
fn stepOf(flags: []const u8) ?u8 {
    const steps = [_][]const []const u8{
        &.{"lm"},
        &.{ "cx16", "popcnt", "sse4_2", "ssse3" },
        &.{ "avx2", "bmi1", "bmi2", "f16c", "fma", "movbe" },
        &.{ "avx512f", "avx512bw", "avx512cd", "avx512dq", "avx512vl" },
    };
    var got: ?u8 = null;
    for (steps, 1..) |needs, n| {
        for (needs) |w| {
            var b: [16]u8 = undefined;
            if (has(u8, flags, std.fmt.bufPrint(&b, " {s} ", .{w}) catch return got) == null) return got;
        }
        got = @intCast(n);
    }
    return got;
}
/// Linux knows of weaknesses in processors, and closes them if it can.
fn weaknesses(r: Readings) ?[]const u8 {
    const folder = "/sys/devices/system/cpu/vulnerabilities";
    var open: std.ArrayList([]const u8) = .empty;
    var closed: u32 = 0;
    for (r.names(folder, .{})) |n| {
        const t = r.line(folder ++ "/{s}", .{n}) orelse continue;
        if (std.mem.startsWith(u8, t, "Vulnerable")) open.append(r.a, n) catch {} else if (std.mem.startsWith(u8, t, "Mitigation")) closed += 1;
    }
    if (open.items.len > 0) return r.say("Still open: {s}", .{things.join(r, open.items)});
    return if (closed == 0) "None" else r.say("{d}, all closed by Linux", .{closed});
}
/// "12th Gen Intel(R) Core(TM) i5-12400F CPU @ 2.50GHz" is known as "Intel Core i5-12400F".
pub fn tidy(r: Readings, name: []const u8) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    var words = std.mem.tokenizeScalar(u8, name, ' ');
    while (words.next()) |raw| {
        var w = raw;
        if (std.mem.eql(u8, w, "@") or std.mem.eql(u8, w, "w/") or std.mem.eql(u8, w, "with")) break;
        if (std.mem.eql(u8, w, "CPU") or std.mem.eql(u8, w, "Processor") or std.mem.eql(u8, w, "Gen")) continue;
        if (std.mem.endsWith(u8, w, "-Core") or (std.ascii.isDigit(w[0]) and std.mem.endsWith(u8, w, "th"))) continue;
        for ([_][]const u8{ "(R)", "(TM)", "(tm)", "(r)" }) |x| if (has(u8, w, x)) |i| {
            w = w[0..i];
        };
        if (w.len == 0) continue;
        if (out.items.len > 0) out.append(r.a, ' ') catch {};
        out.appendSlice(r.a, w) catch {};
    }
    return out.items;
}

/// How busy it is, and how warm.
pub const Now = struct {
    total: u64 = 0,
    idle: u64 = 0,
    /// Of 100, since the last time. Null the first time.
    busy: ?f32 = null,
    /// °C
    heat: ?f32 = null,
    sensor: ?[]const u8 = null,

    /// `sensor` has to live as long as this.
    pub fn find(r: Readings) ?[]const u8 {
        for (r.names("/sys/class/hwmon", .{})) |n| {
            const name = r.line("/sys/class/hwmon/{s}/name", .{n}) orelse continue;
            for ([_][]const u8{ "coretemp", "k10temp", "zenpower", "cpu_thermal" }) |x| if (std.mem.eql(u8, name, x)) return r.say("/sys/class/hwmon/{s}/temp1_input", .{n});
        }
        return null;
    }
    pub fn step(now: *Now, r: Readings) void {
        const text = r.text("/proc/stat", .{}) orelse return;
        var w = std.mem.tokenizeScalar(u8, text[0 .. std.mem.findScalar(u8, text, '\n') orelse text.len], ' ');
        _ = w.next();
        var total: u64 = 0;
        var idle: u64 = 0;
        // user nice system idle iowait irq softirq steal; what comes after is in them already.
        for (0..8) |i| {
            const v = std.fmt.parseInt(u64, w.next() orelse break, 10) catch 0;
            total += v;
            if (i == 3 or i == 4) idle += v;
        }
        if (now.total > 0 and total > now.total) now.busy = 100 - 100 * @as(f32, @floatFromInt(@min(idle -| now.idle, total - now.total))) / @as(f32, @floatFromInt(total - now.total));
        now.total = total;
        now.idle = idle;
        now.heat = null;
        if (now.sensor) |s| if (r.number(i32, "{s}", .{s})) |t| if (t > 0 and t < 150_000) {
            now.heat = @as(f32, @floatFromInt(t)) / 1000;
        };
    }
};

test "the name without what goes without saying, and its step" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const r: Readings = .{ .a = arena.allocator() };
    const t = std.testing;
    try t.expectEqualStrings("Intel Core i5-12400F", tidy(r, "12th Gen Intel(R) Core(TM) i5-12400F CPU @ 2.50GHz"));
    try t.expectEqualStrings("AMD Ryzen 7 7840U", tidy(r, "AMD Ryzen 7 7840U w/ Radeon 780M Graphics"));
    try t.expectEqual(3, stepOf(" lm cx16 popcnt sse4_2 ssse3 avx2 bmi1 bmi2 f16c fma movbe avx512f "));
    try t.expectEqual(1, stepOf(" lm popcnt "));
    try t.expectEqual(null, stepOf(" fpu "));
    try t.expectEqual(13, threadsIn("0-11,16"));
}
test "how busy it was since the last look" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var now: Now = .{ .total = 100, .idle = 50 };
    now.step(.{ .a = arena.allocator() });
    try std.testing.expect(now.busy.? >= 0 and now.busy.? <= 100);
}
