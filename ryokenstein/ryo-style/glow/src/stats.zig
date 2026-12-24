//! What the memory window shows beside the plain numbers: the apps that use the most, and how busy and
//! warm the processor and the graphics card are. A thread of its own finds it out, once a second, and
//! only while the window is open.

const std = @import("std");
const zui = @import("zui");
const memory = @import("memory.zig");
const Name = @import("app.zig").Name;
const Gpu = @import("gpu.zig").Gpu;
const sys = zui.os.sys;
const linux = std.os.linux;

pub const Stats = struct {
    gpa: std.mem.Allocator,
    env: sys.Environ,
    go: zui.os.sync.Bell,
    done: zui.os.sync.Bell,
    thread: ?std.Thread = null,
    lock: zui.os.Mutex = .{},
    new: memory.More = .{},
    wanted: bool = false,
    quit: bool = false,

    pub fn init(gpa: std.mem.Allocator, env: sys.Environ) !Stats {
        const go: zui.os.sync.Bell = try .open();
        errdefer go.close();
        return .{ .gpa = gpa, .env = env, .go = go, .done = try .open() };
    }

    pub fn deinit(s: *Stats) void {
        if (s.thread) |t| {
            @atomicStore(bool, &s.quit, true, .release);
            s.go.ring();
            t.join();
        }
        s.go.close();
        s.done.close();
    }

    /// Whether somebody looks now.
    pub fn want(s: *Stats, on: bool) void {
        if (@atomicLoad(bool, &s.wanted, .monotonic) == on) return;
        @atomicStore(bool, &s.wanted, on, .release);
        if (!on) return;
        if (s.thread == null) s.thread = std.Thread.spawn(.{ .stack_size = 512 << 10 }, work, .{s}) catch return;
        s.go.ring();
    }

    pub fn take(s: *Stats) memory.More {
        _ = s.done.take();
        s.lock.lock();
        defer s.lock.unlock();
        return s.new;
    }

    fn work(s: *Stats) void {
        var arena: std.heap.ArenaAllocator = .init(s.gpa);
        defer arena.deinit();
        while (true) {
            s.go.wait() catch return;
            if (@atomicLoad(bool, &s.quit, .acquire)) return;
            // Asked only while somebody looks.
            var gpu = Gpu.init("/sys", s.env);
            defer if (gpu) |*g| g.deinit();
            const heat = heatPath();
            var before = busy() orelse .{ 0, 0 };
            var first = true;
            while (@atomicLoad(bool, &s.wanted, .acquire)) {
                _ = arena.reset(.retain_capacity);
                var out: memory.More = .{};
                tops(arena.allocator(), "/proc", &out);
                if (first) sys.sleepNs(60 * std.time.ns_per_ms);
                if (busy()) |now| {
                    const all = now[1] -| before[1];
                    if (all > 0) out.processor = 100 * @as(f32, @floatFromInt(now[0] -| before[0])) / @as(f32, @floatFromInt(all));
                    before = now;
                }
                if (heat) |*h| if (number(h.z())) |v| {
                    out.processor_heat = @as(f32, @floatFromInt(v)) / 1000;
                };
                if (gpu) |*g| {
                    g.step();
                    out.card = g.load;
                    out.card_heat = g.heat;
                }
                s.lock.lock();
                s.new = out;
                s.lock.unlock();
                s.done.ring();
                first = false;
                // Closing it is heard within a tenth of a second.
                for (0..10) |_| {
                    if (!@atomicLoad(bool, &s.wanted, .acquire) or @atomicLoad(bool, &s.quit, .acquire)) break;
                    sys.sleepNs(100 * std.time.ns_per_ms);
                }
                if (@atomicLoad(bool, &s.quit, .acquire)) return;
            }
        }
    }
};

fn slurp(buf: []u8, path: [*:0]const u8) ?[]const u8 {
    const fd = sys.open(path, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0) catch return null;
    defer sys.close(fd);
    const n = sys.read(fd, buf) catch return null;
    return buf[0..n];
}
pub fn number(path: [*:0]const u8) ?u64 {
    var buf: [64]u8 = undefined;
    return std.fmt.parseInt(u64, std.mem.trim(u8, slurp(&buf, path) orelse return null, " \n"), 10) catch null;
}

/// So much the processor worked, and could have.
fn busy() ?[2]u64 {
    var buf: [512]u8 = undefined;
    return busyIn(slurp(&buf, "/proc/stat") orelse return null);
}
fn busyIn(text: []const u8) ?[2]u64 {
    var w = std.mem.tokenizeAny(u8, text[0 .. std.mem.findScalar(u8, text, '\n') orelse return null], " ");
    if (!std.mem.eql(u8, w.next() orelse return null, "cpu")) return null;
    var all: u64 = 0;
    var idle: u64 = 0;
    for (0..8) |i| {
        const v = std.fmt.parseInt(u64, w.next() orelse break, 10) catch return null;
        all += v;
        // Doing nothing, and waiting for a disk.
        if (i == 3 or i == 4) idle += v;
    }
    return .{ all - idle, all };
}

fn heatPath() ?sys.Path {
    var buf: [64]u8 = undefined;
    for (0..24) |i| {
        var p: [80]u8 = undefined;
        const name = slurp(&buf, std.fmt.bufPrintSentinel(&p, "/sys/class/hwmon/hwmon{d}/name", .{i}, 0) catch continue) orelse continue;
        for ([_][]const u8{ "coretemp", "k10temp", "zenpower", "cpu_thermal" }) |want| {
            if (std.mem.eql(u8, std.mem.trim(u8, name, " \n"), want)) return sys.Path.from(std.fmt.bufPrint(&p, "/sys/class/hwmon/hwmon{d}/temp1_input", .{i}) catch return null) catch null;
        }
    }
    return null;
}

/// The five apps with the most memory of their own. All processes of an app count together: systemd keeps
/// them in one group, which carries the app's name.
fn tops(a: std.mem.Allocator, proc: []const u8, out: *memory.More) void {
    var sums: std.StringHashMapUnmanaged(u64) = .empty;
    const at = sys.Path.from(proc) catch return;
    const fd = sys.open(at.z(), .{ .ACCMODE = .RDONLY, .DIRECTORY = true, .CLOEXEC = true }, 0) catch return;
    defer sys.close(fd);
    var list: [8192]u8 align(8) = undefined;
    while (true) {
        const n = sys.check(linux.getdents64(fd, &list, list.len)) catch return;
        if (n == 0) break;
        var i: usize = 0;
        while (i < n) {
            const e: *align(1) linux.dirent64 = @ptrCast(&list[i]);
            const name = std.mem.sliceTo(@as([*:0]const u8, @ptrCast(&list[i + @offsetOf(linux.dirent64, "name")])), 0);
            i += e.reclen;
            if (!std.ascii.isDigit(name[0])) continue;
            var buf: [1024]u8 = undefined;
            var p: [128]u8 = undefined;
            const statm = slurp(&buf, std.fmt.bufPrintSentinel(&p, "{s}/{s}/statm", .{ proc, name }, 0) catch continue) orelse continue;
            const bytes = ownIn(statm);
            if (bytes == 0) continue;
            const group = slurp(&buf, std.fmt.bufPrintSentinel(&p, "{s}/{s}/cgroup", .{ proc, name }, 0) catch continue) orelse "";
            var id: [256]u8 = undefined;
            const app = appOf(group, &id) orelse named: {
                const comm = slurp(&buf, std.fmt.bufPrintSentinel(&p, "{s}/{s}/comm", .{ proc, name }, 0) catch continue) orelse continue;
                const said = std.mem.trim(u8, comm, " \n");
                // The window program, the panel and their helpers.
                break :named if (std.mem.startsWith(u8, said, "ryo-")) "RyOS" else said;
            };
            if (app.len == 0) continue;
            const got = sums.getOrPut(a, app) catch return;
            if (!got.found_existing) {
                got.key_ptr.* = a.dupe(u8, app) catch return;
                got.value_ptr.* = 0;
            }
            got.value_ptr.* += bytes;
        }
    }
    out.count = 0;
    var it = sums.iterator();
    while (it.next()) |e| {
        if (e.value_ptr.* < 1 << 20) continue;
        var k = out.count;
        while (k > 0 and out.tops[k - 1].bytes < e.value_ptr.*) k -= 1;
        if (k >= out.tops.len) continue;
        if (out.count < out.tops.len) out.count += 1;
        std.mem.copyBackwards(memory.Top, out.tops[k + 1 .. out.count], out.tops[k .. out.count - 1]);
        out.tops[k] = .{ .id = .of(e.key_ptr.*), .bytes = e.value_ptr.* };
    }
}

/// What a process has for itself alone, from its statm.
fn ownIn(text: []const u8) u64 {
    var w = std.mem.tokenizeAny(u8, text, " \n");
    _ = w.next();
    const all = std.fmt.parseInt(u64, w.next() orelse return 0, 10) catch return 0;
    const shared = std.fmt.parseInt(u64, w.next() orelse return 0, 10) catch return 0;
    return (all -| shared) * std.heap.pageSize();
}

/// The app in a group's name: "app-ryo-NAME-123.scope", "app-flatpak-NAME-123.scope", "app-NAME@1.service".
fn appOf(group: []const u8, buf: *[256]u8) ?[]const u8 {
    var parts = std.mem.splitScalar(u8, std.mem.trim(u8, group, " \n"), '/');
    var name: []const u8 = "";
    while (parts.next()) |part| {
        if (std.mem.startsWith(u8, part, "app-") and !std.mem.endsWith(u8, part, ".slice")) name = part;
    }
    if (name.len == 0) return null;
    name = name["app-".len..];
    if (std.mem.endsWith(u8, name, ".scope")) {
        name = name[0 .. name.len - ".scope".len];
        // The number of its first process.
        if (std.mem.findScalarLast(u8, name, '-')) |i| name = name[0..i];
    } else if (std.mem.endsWith(u8, name, ".service")) {
        name = name[0 .. name.len - ".service".len];
        if (std.mem.findScalarLast(u8, name, '@')) |i| name = name[0..i];
    } else return null;
    // Whoever started it says so first; no app's name has a plain "-" in systemd's spelling.
    if (std.mem.findScalarLast(u8, name, '-')) |i| name = name[i + 1 ..];
    var n: usize = 0;
    var i: usize = 0;
    while (i < name.len and n < buf.len) : (n += 1) {
        if (name[i] == '\\' and i + 4 <= name.len and name[i + 1] == 'x') {
            buf[n] = std.fmt.parseInt(u8, name[i + 2 .. i + 4], 16) catch return null;
            i += 4;
        } else {
            buf[n] = name[i];
            i += 1;
        }
    }
    return if (n == 0) null else buf[0..n];
}

test "the apps with the most, each with all of its processes" {
    const t = std.testing;
    const dirs = zui.os.private_file.testing_dir;
    const dir = try dirs.make("ryo-proc");
    defer dirs.removeTree(dir.slice()) catch {};
    const page = std.heap.pageSize();
    const scope = "0::/app.slice/app-ryo-firefox-11.scope\n";
    for ([_]struct { []const u8, []const u8, []const u8, usize }{
        .{ "11", "firefox\n", scope, 40 << 20 },      .{ "12", "Web Content\n", scope, 90 << 20 },
        .{ "20", "ryo-cage\n", "0::/x\n", 60 << 20 }, .{ "21", "ryo-panel\n", "0::/x\n", 5 << 20 },
        .{ "30", "small\n", "0::/x\n", 900 << 10 },   .{ "31", "a\n", "0::/x\n", 2 << 20 },
        .{ "32", "b\n", "0::/x\n", 3 << 20 },         .{ "33", "c\n", "0::/x\n", 4 << 20 },
        .{ "34", "d\n", "0::/x\n", 80 << 20 },        .{ "self", "no\n", "0::/x\n", 1 << 30 },
    }) |q| {
        const p = try sys.Path.join(&.{ dir.slice(), q[0] });
        try sys.makePath(p.slice(), 0o700);
        var b: [100]u8 = undefined;
        try zui.os.private_file.replace((try sys.Path.join(&.{ p.slice(), "comm" })).slice(), q[1]);
        try zui.os.private_file.replace((try sys.Path.join(&.{ p.slice(), "cgroup" })).slice(), q[2]);
        try zui.os.private_file.replace((try sys.Path.join(&.{ p.slice(), "statm" })).slice(), try std.fmt.bufPrint(&b, "99999999 {d} 7 1 0 1 0\n", .{q[3] / page + 7}));
    }
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    var out: memory.More = .{};
    tops(arena.allocator(), dir.slice(), &out);
    try t.expectEqual(5, out.count);
    for (out.tops, [_][]const u8{ "firefox", "d", "RyOS", "c", "b" }, [_]u64{ 130, 80, 65, 4, 3 }) |got, id, mb| {
        try t.expectEqualStrings(id, got.id.slice());
        try t.expectEqual(mb << 20, got.bytes);
    }
}

test "which app a group is, and what a process has for itself" {
    const t = std.testing;
    var b: [256]u8 = undefined;
    try t.expectEqualStrings("firefox", appOf("0::/user.slice/user-1000.slice/user@1000.service/app.slice/app-ryo-firefox-1234.scope\n", &b).?);
    try t.expectEqualStrings("org.telegram.desktop", appOf("0::/app.slice/app-flatpak-org.telegram.desktop-99.scope", &b).?);
    try t.expectEqualStrings("my-app", appOf("0::/app.slice/app-ryo-my\\x2dapp-7.scope/tab.scope", &b).?);
    try t.expectEqualStrings("org.kde.dolphin", appOf("0::/app-org.kde.dolphin@0a1b.service", &b).?);
    try t.expect(appOf("0::/system.slice/sshd.service", &b) == null);
    try t.expect(appOf("0::/user.slice/app.slice", &b) == null);
    try t.expectEqual(1000 * std.heap.pageSize(), ownIn("9999 1280 280 1 0 1 0"));
    try t.expectEqual(0, ownIn("1 5 9"));
    try t.expectEqual(.{ 160, 1000 }, busyIn("cpu  100 0 50 800 40 5 5 0 0 0\ncpu0 1\n").?);
    try t.expectEqual(null, busyIn("intr 5\n"));
}
