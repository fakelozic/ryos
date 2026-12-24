//! What the PC is made of, and the small facts beside the big numbers: the processor's name and
//! speed, how much memory there is and how fast, the disk, the way to the internet, and how often
//! something had to wait (Linux's pressure numbers). All of it is readable by anyone.

const std = @import("std");
const zui = @import("zui");
const sys = zui.os.sys;
const linux = std.os.linux;

/// What the PC is made of. Its words live as long as the reader.
pub const Machine = struct {
    cpu: []const u8 = "",
    cores: u32 = 0,
    threads: u32 = 0,
    /// GB Linux has to give.
    memory: f32 = 0,
    /// GB put in.
    installed: f32 = 0,
    /// "DDR4", or "".
    memory_kind: []const u8 = "",
    /// Million transfers a second, or 0.
    memory_speed: u32 = 0,
    slots: u32 = 0,
    slots_used: u32 = 0,
    swap: f32 = 0,
    gpu: []const u8 = "",
    vram: f32 = 0,
    disk: []const u8 = "",
    /// "nvme0n1".
    disk_dev: []const u8 = "",
    /// GB free where the person's files are, or NaN.
    free: f32 = nan,
    /// "Wi-Fi" or "Ethernet", or "".
    net: []const u8 = "",
    /// "enp5s0".
    link: []const u8 = "",

    /// For each thread the first one of its core.
    siblings: []const u16 = &.{},
    /// What the processor's makers call the most: °C, GHz and watts; NaN when Linux doesn't say.
    heat_most: f32 = nan,
    clock_most: f32 = nan,
    watts_most: f32 = nan,
    /// "made-up-pc", "Fedora Linux 45", "7.3.10", "Made-up B650".
    host: []const u8 = "",
    system: []const u8 = "",
    kernel: []const u8 = "",
    board: []const u8 = "",
    /// "KDE Plasma 6.8" (`desktop`).
    desktop: []const u8 = "",
};

const nan = std.math.nan(f32);
pub const gib = 1024.0 * 1024 * 1024;

/// Reads a small file whole; what `fmt` names. Null when it isn't there.
pub fn slurp(buf: []u8, comptime fmt: []const u8, args: anytype) ?[]u8 {
    var path: [1024]u8 = undefined;
    const p = std.fmt.bufPrintSentinel(&path, fmt, args, 0) catch return null;
    const fd = sys.open(p, .{ .CLOEXEC = true }, 0) catch return null;
    defer sys.close(fd);
    var n: usize = 0;
    while (n < buf.len) {
        const got = sys.read(fd, buf[n..]) catch return null;
        if (got == 0) break;
        n += got;
    }
    return buf[0..n];
}

/// Reads a file whole, however long, into `buf`, which grows and is kept for the next one.
pub fn whole(buf: *std.ArrayList(u8), gpa: std.mem.Allocator, comptime fmt: []const u8, args: anytype) error{OutOfMemory}!?[]u8 {
    try buf.ensureTotalCapacity(gpa, 32 << 10);
    while (true) {
        const room = buf.allocatedSlice();
        const t = slurp(room, fmt, args) orelse return null;
        if (t.len < room.len or room.len >= 16 << 20) return t;
        // Its end wasn't reached. What is in it isn't needed: it is read again.
        buf.clearRetainingCapacity();
        try buf.ensureTotalCapacity(gpa, room.len * 2);
    }
}

/// The one line of a small file.
pub fn line(buf: []u8, comptime fmt: []const u8, args: anytype) ?[]const u8 {
    const t = std.mem.trim(u8, slurp(buf, fmt, args) orelse return null, " \n\t\x00");
    return if (t.len > 0) t else null;
}

pub fn number(comptime T: type, comptime fmt: []const u8, args: anytype) ?T {
    var buf: [64]u8 = undefined;
    return std.fmt.parseInt(T, line(&buf, fmt, args) orelse return null, 10) catch null;
}

/// The most a sensor may show before something is switched off to save it, °C, or NaN. `sensor` is
/// its path up to "temp1".
pub fn heatMost(sensor: []const u8) f32 {
    // Some disks have rubbish in one of them, or nothing.
    for ([_][]const u8{ "crit", "max" }) |what| {
        const v = degrees(number(i32, "{s}_{s}", .{ sensor, what }) orelse continue);
        if (v >= 40 and v <= 130) return v;
    }
    return nan;
}

/// What a sensor says in thousandths, in °C; NaN when it is broken: then it says anything.
pub fn degrees(v: i32) f32 {
    return if (v > -50_000 and v < 200_000) @as(f32, @floatFromInt(v)) / 1000 else nan;
}

/// The number after `name`, at the start of a line or after a space, or 0.
pub fn field(t: []const u8, name: []const u8) u64 {
    var at: usize = 0;
    while (std.mem.findPos(u8, t, at, name)) |i| {
        at = i + name.len;
        if (i > 0 and t[i - 1] != '\n' and t[i - 1] != ' ') continue;
        const rest = std.mem.trimStart(u8, t[at..], " \t");
        var n: usize = 0;
        while (n < rest.len and std.ascii.isDigit(rest[n])) n += 1;
        return std.fmt.parseInt(u64, rest[0..n], 10) catch 0;
    }
    return 0;
}

/// "12th Gen Intel(R) Core(TM) i5-12400F CPU @ 2.50GHz" is known as "Intel Core i5-12400F".
pub fn tidy(name: []const u8, buf: []u8) []const u8 {
    var n: usize = 0;
    var words = std.mem.tokenizeScalar(u8, name, ' ');
    while (words.next()) |raw| {
        var w = raw;
        if (std.mem.eql(u8, w, "@") or std.mem.eql(u8, w, "w/") or std.mem.eql(u8, w, "with")) break;
        if (std.mem.eql(u8, w, "CPU") or std.mem.eql(u8, w, "Processor") or std.mem.eql(u8, w, "Gen")) continue;
        if (std.mem.endsWith(u8, w, "-Core") or (std.ascii.isDigit(w[0]) and std.mem.endsWith(u8, w, "th"))) continue;
        for ([_][]const u8{ "(R)", "(TM)", "(tm)", "(r)" }) |x| {
            if (std.mem.find(u8, w, x)) |i| w = w[0..i];
        }
        if (w.len == 0 or n + w.len + 1 > buf.len) continue;
        if (n > 0) {
            buf[n] = ' ';
            n += 1;
        }
        @memcpy(buf[n..][0..w.len], w);
        n += w.len;
    }
    return buf[0..n];
}

pub const Roots = struct {
    proc: []const u8 = "/proc",
    sys: []const u8 = "/sys",
    etc: []const u8 = "/etc",
    /// udev's own notes: they have what only an administrator may read in /sys.
    udev: []const u8 = "/run/udev",
    /// A folder of the person's.
    home: []const u8 = "/",
};

/// What stays as it is while the PC runs. Its words in `a`; `buf` is for files, as with `whole`.
pub fn machine(roots: Roots, a: std.mem.Allocator, buf: *std.ArrayList(u8), gpa: std.mem.Allocator) error{OutOfMemory}!Machine {
    var m: Machine = .{};
    var small: [160]u8 = undefined;
    if (try whole(buf, gpa, "{s}/cpuinfo", .{roots.proc})) |t| {
        var lines = std.mem.splitScalar(u8, t, '\n');
        while (lines.next()) |l| {
            const k, const v = std.mem.cutScalar(u8, l, ':') orelse continue;
            const key = std.mem.trim(u8, k, " \t");
            const value = std.mem.trim(u8, v, " \t");
            if (std.mem.eql(u8, key, "processor")) m.threads += 1;
            if (m.cpu.len == 0 and std.mem.eql(u8, key, "model name")) m.cpu = try a.dupe(u8, tidy(value, &small));
            // For a PC with one processor; the cores of a second aren't counted in.
            if (m.cores == 0 and std.mem.eql(u8, key, "cpu cores")) m.cores = std.fmt.parseInt(u32, value, 10) catch 0;
        }
    }
    if (m.cores == 0) m.cores = m.threads;
    if (try whole(buf, gpa, "{s}/data/+dmi:id", .{roots.udev})) |t| try memoryOf(&m, t, a);
    const siblings = try a.alloc(u16, m.threads);
    for (siblings, 0..) |*to, i| {
        const fast = number(u32, "{s}/devices/system/cpu/cpu{d}/cpufreq/cpuinfo_max_freq", .{ roots.sys, i }) orelse 0;
        if (fast > 0 and fast < 100_000_000) m.clock_most = @max(if (std.math.isNan(m.clock_most)) 0 else m.clock_most, @as(f32, @floatFromInt(fast)) / 1e6);
        // "4-5", "0,6": the first of them.
        const t = line(&small, "{s}/devices/system/cpu/cpu{d}/topology/thread_siblings_list", .{ roots.sys, i }) orelse "";
        to.* = std.fmt.parseInt(u16, t[0 .. std.mem.findAny(u8, t, "-,") orelse t.len], 10) catch @intCast(@min(i, std.math.maxInt(u16)));
    }
    m.siblings = siblings;
    m.watts_most = wattsMost(roots);
    if (line(&small, "{s}/sys/kernel/hostname", .{roots.proc})) |t| m.host = try a.dupe(u8, t);
    if (line(&small, "{s}/sys/kernel/osrelease", .{roots.proc})) |t| m.kernel = try a.dupe(u8, kernelOf(t));
    if (line(&small, "{s}/class/dmi/id/board_name", .{roots.sys})) |t| m.board = try a.dupe(u8, t);
    if (try whole(buf, gpa, "{s}/os-release", .{roots.etc})) |t| m.system = try a.dupe(u8, systemOf(t));
    return m;
}

/// How much the processor may use for longer than a moment, watts.
fn wattsMost(roots: Roots) f32 {
    // What it is set to; a board without a limit says some thousand, then what its makers say.
    for ([_][]const u8{ "power_limit", "max_power" }) |what| {
        const v = number(u64, "{s}/class/powercap/intel-rapl:0/constraint_0_{s}_uw", .{ roots.sys, what }) orelse continue;
        if (v > 0 and v < 1000 * 1_000_000) return @floatCast(@as(f64, @floatFromInt(v)) / 1e6);
    }
    return nan;
}

/// "7.3.10-300.fc45.x86_64" is 7.3.10.
fn kernelOf(t: []const u8) []const u8 {
    return t[0 .. std.mem.findAny(u8, t, "-+_ ") orelse t.len];
}

/// "Fedora Linux 45 (KDE Plasma Desktop Edition)" is known as "Fedora Linux 45".
fn systemOf(t: []const u8) []const u8 {
    var lines = std.mem.splitScalar(u8, t, '\n');
    while (lines.next()) |l| {
        const v = std.mem.trim(u8, std.mem.cutPrefix(u8, l, "PRETTY_NAME=") orelse continue, " \"'\r");
        return v[0 .. std.mem.find(u8, v, " (") orelse v.len];
    }
    return "";
}

/// The desktop as people know it, "KDE Plasma 6.8", or "". Its words in `a`.
pub fn desktop(env: sys.Environ, a: std.mem.Allocator) error{OutOfMemory}![]const u8 {
    // "ubuntu:GNOME": the last one is what it is.
    const all = env.get("XDG_CURRENT_DESKTOP") orelse return "";
    const name = all[if (std.mem.findScalarLast(u8, all, ':')) |i| i + 1 else 0..];
    if (!std.mem.eql(u8, name, "KDE")) return a.dupe(u8, name);
    var buf: [8 << 10]u8 = undefined;
    const t = slurp(&buf, "/usr/share/wayland-sessions/plasma.desktop", .{}) orelse "";
    const v = plasmaOf(t);
    return if (v.len > 0) a.print("KDE Plasma {s}", .{v}) else "KDE Plasma";
}

/// "X-KDE-PluginInfo-Version=6.8.4" is 6.8.
fn plasmaOf(t: []const u8) []const u8 {
    const key = "\nX-KDE-PluginInfo-Version=";
    const from = (std.mem.find(u8, t, key) orelse return "") + key.len;
    const v = t[from .. std.mem.findScalarPos(u8, t, from, '\n') orelse t.len];
    const first = std.mem.findScalar(u8, v, '.') orelse return v;
    return v[0 .. std.mem.findScalarPos(u8, v, first + 1, '.') orelse v.len];
}

fn memoryOf(m: *Machine, t: []const u8, a: std.mem.Allocator) error{OutOfMemory}!void {
    var lines = std.mem.splitScalar(u8, t, '\n');
    var speeds: [2]u32 = .{ 0, 0 };
    while (lines.next()) |l| {
        const rest = std.mem.cutPrefix(u8, l, "E:MEMORY_DEVICE_") orelse {
            if (std.mem.cutPrefix(u8, l, "E:MEMORY_ARRAY_NUM_DEVICES=")) |v| m.slots = std.fmt.parseInt(u32, v, 10) catch 0;
            continue;
        };
        _, const what = std.mem.cutScalar(u8, rest, '_') orelse continue;
        const k, const v = std.mem.cutScalar(u8, what, '=') orelse continue;
        if (std.mem.eql(u8, k, "SIZE")) {
            const size = std.fmt.parseInt(u64, v, 10) catch 0;
            if (size > 0) m.slots_used += 1;
            m.installed += @floatCast(@as(f64, @floatFromInt(size)) / gib);
        }
        if (m.memory_kind.len == 0 and std.mem.eql(u8, k, "TYPE") and v.len > 0 and v.len < 12 and !std.mem.eql(u8, v, "Unknown")) m.memory_kind = try a.dupe(u8, v);
        if (std.mem.eql(u8, k, "SPEED_MTS")) speeds[0] = std.fmt.parseInt(u32, v, 10) catch 0;
        if (std.mem.eql(u8, k, "CONFIGURED_SPEED_MTS")) speeds[1] = std.fmt.parseInt(u32, v, 10) catch 0;
    }
    m.memory_speed = if (speeds[1] > 0) speeds[1] else speeds[0];
}

/// The disk the system is on: "nvme0n1".
pub fn systemDisk(roots: Roots, buf: []u8) ?[]const u8 {
    var text: [32 << 10]u8 = undefined;
    const t = slurp(&text, "{s}/self/mountinfo", .{roots.proc}) orelse return null;
    var lines = std.mem.splitScalar(u8, t, '\n');
    while (lines.next()) |l| {
        const left, const right = std.mem.cut(u8, l, " - ") orelse continue;
        var w = std.mem.tokenizeScalar(u8, left, ' ');
        for (0..4) |_| _ = w.next();
        if (!std.mem.eql(u8, w.next() orelse continue, "/")) continue;
        var r = std.mem.tokenizeScalar(u8, right, ' ');
        _ = r.next();
        return diskOf(roots, r.next() orelse return null, buf);
    }
    return null;
}

/// The disk that "/dev/…" is on, through its partition and what is built on it. One of them, when
/// it is on several.
pub fn diskOf(roots: Roots, source: []const u8, buf: []u8) ?[]const u8 {
    if (!std.mem.startsWith(u8, source, "/dev/")) return null;
    var link: [512]u8 = undefined;
    var name: []const u8 = std.fs.path.basename(source);
    // /dev/mapper/NAME points at ../dm-0.
    if (std.mem.startsWith(u8, source, "/dev/mapper/")) name = std.fs.path.basename(readLink(source, &link) orelse source);
    var n = @min(name.len, buf.len);
    @memcpy(buf[0..n], name[0..n]);
    // What it is built on, layer by layer.
    for (0..6) |_| {
        var path: [256]u8 = undefined;
        const p = std.fmt.bufPrint(&path, "{s}/class/block/{s}/slaves", .{ roots.sys, buf[0..n] }) catch return null;
        var first: [64]u8 = undefined;
        const under = firstIn(p, &first) orelse break;
        n = @min(under.len, buf.len);
        @memcpy(buf[0..n], under[0..n]);
    }
    if (number(u32, "{s}/class/block/{s}/partition", .{ roots.sys, buf[0..n] }) != null) {
        var path: [256]u8 = undefined;
        const p = std.fmt.bufPrint(&path, "{s}/class/block/{s}", .{ roots.sys, buf[0..n] }) catch return null;
        const to = readLink(p, &link) orelse return null;
        const disk = std.fs.path.basename(std.fs.path.dirname(to) orelse return null);
        n = @min(disk.len, buf.len);
        @memcpy(buf[0..n], disk[0..n]);
    }
    return buf[0..n];
}

fn readLink(path: []const u8, buf: []u8) ?[]const u8 {
    const p = sys.Path.from(path) catch return null;
    const n = sys.check(linux.readlink(p.z(), buf.ptr, buf.len)) catch return null;
    return buf[0..n];
}

/// The first name in a folder, that isn't a dot's.
fn firstIn(path: []const u8, buf: []u8) ?[]const u8 {
    var dir = Folder.at(path) orelse return null;
    defer dir.close();
    const name = dir.next() orelse return null;
    if (name.len > buf.len) return null;
    @memcpy(buf[0..name.len], name);
    return buf[0..name.len];
}

/// The names in a folder, one after the other.
pub const Folder = struct {
    fd: sys.fd_t,
    entries: [4 << 10]u8 align(8) = undefined,
    here: usize = 0,
    end: usize = 0,

    pub fn at(path: []const u8) ?Folder {
        const p = sys.Path.from(path) catch return null;
        return .{ .fd = sys.open(p.z(), .{ .DIRECTORY = true, .CLOEXEC = true }, 0) catch return null };
    }
    pub fn close(f: *Folder) void {
        sys.close(f.fd);
    }
    /// Good until the next call.
    pub fn next(f: *Folder) ?[]const u8 {
        while (true) {
            if (f.here == f.end) {
                f.end = sys.check(linux.getdents64(f.fd, &f.entries, f.entries.len)) catch 0;
                f.here = 0;
                if (f.end == 0) return null;
            }
            const e: *align(1) linux.dirent64 = @ptrCast(&f.entries[f.here]);
            const name = std.mem.sliceTo(@as([*:0]const u8, @ptrCast(&f.entries[f.here + @offsetOf(linux.dirent64, "name")])), 0);
            f.here += e.reclen;
            if (name[0] != '.') return name;
        }
    }
};

/// The card the internet comes through: the one of the default route.
pub fn defaultLink(roots: Roots, buf: []u8) ?[]const u8 {
    var text: [8 << 10]u8 = undefined;
    const t = slurp(&text, "{s}/net/route", .{roots.proc}) orelse return null;
    var lines = std.mem.splitScalar(u8, t, '\n');
    var best: u32 = std.math.maxInt(u32);
    var found: ?[]const u8 = null;
    while (lines.next()) |l| {
        var w = std.mem.tokenizeAny(u8, l, "\t ");
        const name = w.next() orelse continue;
        if (!std.mem.eql(u8, w.next() orelse continue, "00000000")) continue;
        for (0..4) |_| _ = w.next();
        const cost = std.fmt.parseInt(u32, w.next() orelse continue, 10) catch continue;
        if (cost >= best or name.len > buf.len) continue;
        best = cost;
        @memcpy(buf[0..name.len], name);
        found = buf[0..name.len];
    }
    return found;
}

pub fn isWireless(roots: Roots, name: []const u8) bool {
    var path: [256]u8 = undefined;
    const p = std.fmt.bufPrint(&path, "{s}/class/net/{s}/wireless", .{ roots.sys, name }) catch return false;
    const z = sys.Path.from(p) catch return false;
    return if (sys.stat(z.z(), true)) |_| true else |_| false;
}

/// The processor's speed now, GHz: the mean of its threads.
pub fn clock(roots: Roots, threads: u32) f32 {
    var sum: f64 = 0;
    var n: f64 = 0;
    for (0..@max(1, threads)) |i| {
        const v = number(u64, "{s}/devices/system/cpu/cpu{d}/cpufreq/scaling_cur_freq", .{ roots.sys, i }) orelse continue;
        // Kilohertz; no processor has 100 GHz.
        if (v > 100_000_000) continue;
        sum += @floatFromInt(v);
        n += 1;
    }
    return if (n > 0) @floatCast(sum / n / 1e6) else nan;
}

/// "some avg10=1.23 avg60=…": in how much of the last 10 seconds, minute and 5 minutes something
/// waited (some), and everything did (full). Percent; NaN when Linux doesn't say.
pub const Pressure = struct {
    some: [3]f32 = @splat(nan),
    full: [3]f32 = @splat(nan),
};

pub fn pressure(roots: Roots, what: []const u8) Pressure {
    var buf: [256]u8 = undefined;
    return parsePressure(slurp(&buf, "{s}/pressure/{s}", .{ roots.proc, what }) orelse "");
}

fn parsePressure(t: []const u8) Pressure {
    var p: Pressure = .{};
    var lines = std.mem.splitScalar(u8, t, '\n');
    while (lines.next()) |l| {
        const to = if (std.mem.startsWith(u8, l, "some ")) &p.some else if (std.mem.startsWith(u8, l, "full ")) &p.full else continue;
        var w = std.mem.tokenizeScalar(u8, l[5..], ' ');
        for (to) |*v| {
            _, const x = std.mem.cutScalar(u8, w.next() orelse break, '=') orelse break;
            const percent = std.fmt.parseFloat(f32, x) catch continue;
            if (percent >= 0) v.* = @min(100, percent);
        }
    }
    return p;
}

const Statfs = extern struct { kind: isize, bsize: isize, blocks: u64, bfree: u64, bavail: u64, files: u64, ffree: u64, fsid: [2]i32, namelen: isize, frsize: isize, flags: isize, spare: [4]isize };

/// GB in all, still free, and in use, of the file system `path` is on.
pub fn space(path: []const u8) ?struct { all: f32, free: f32, used: f32 } {
    const p = sys.Path.from(path) catch return null;
    var s: Statfs = undefined;
    _ = sys.check(linux.syscall2(.statfs, @intFromPtr(p.z()), @intFromPtr(&s))) catch return null;
    const block: f64 = @floatFromInt(if (s.frsize > 0) s.frsize else s.bsize);
    return .{
        .all = @floatCast(@as(f64, @floatFromInt(s.blocks)) * block / gib),
        .free = @floatCast(@as(f64, @floatFromInt(s.bavail)) * block / gib),
        .used = @floatCast(@as(f64, @floatFromInt(s.blocks -| s.bfree)) * block / gib),
    };
}

/// GB of files that lie in memory and on no disk, where `path` is such a place.
pub fn inMemory(path: []const u8) f32 {
    const p = sys.Path.from(path) catch return 0;
    var s: Statfs = undefined;
    _ = sys.check(linux.syscall2(.statfs, @intFromPtr(p.z()), @intFromPtr(&s))) catch return 0;
    const tmpfs = 0x01021994;
    if (s.kind != tmpfs) return 0;
    return @floatCast(@as(f64, @floatFromInt(s.blocks -| s.bfree)) * @as(f64, @floatFromInt(s.bsize)) / gib);
}

const testing = std.testing;

test "names as people know them" {
    var b: [80]u8 = undefined;
    try testing.expectEqualStrings("Intel Core i5-12400F", tidy("12th Gen Intel(R) Core(TM) i5-12400F", &b));
    try testing.expectEqualStrings("AMD Ryzen 7 7700", tidy("AMD Ryzen 7 7700 8-Core Processor", &b));
    try testing.expectEqualStrings("Intel Core i7-8550U", tidy("Intel(R) Core(TM) i7-8550U CPU @ 1.80GHz", &b));
    try testing.expectEqualStrings("AMD Ryzen 5 5600G", tidy("AMD Ryzen 5 5600G with Radeon Graphics", &b));
}

test "pressure and memory from their files" {
    const p = parsePressure("some avg10=1.25 avg60=0.10 avg300=0.02 total=5\nfull avg10=0.50 avg60=0.00 avg300=0.00 total=0\n");
    try testing.expectEqual(@as(f32, 1.25), p.some[0]);
    try testing.expectEqual(@as(f32, 0.02), p.some[2]);
    try testing.expectEqual(@as(f32, 0.5), p.full[0]);
    try testing.expect(std.math.isNan(parsePressure("").some[0]));
    const odd = parsePressure("some avg10=inf avg60=nan avg300=-3\nfull avg10=x avg60=7");
    try testing.expectEqual(@as(f32, 100), odd.some[0]);
    try testing.expect(std.math.isNan(odd.some[1]) and std.math.isNan(odd.some[2]) and std.math.isNan(odd.full[0]));
    try testing.expectEqual(@as(f32, 7), odd.full[1]);
    var m: Machine = .{};
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    try memoryOf(&m, "E:MEMORY_ARRAY_NUM_DEVICES=4\nE:MEMORY_DEVICE_0_SIZE=8589934592\nE:MEMORY_DEVICE_0_TYPE=DDR4\nE:MEMORY_DEVICE_0_SPEED_MTS=2667\nE:MEMORY_DEVICE_0_CONFIGURED_SPEED_MTS=3200\nE:MEMORY_DEVICE_1_SIZE=8589934592\nE:MEMORY_DEVICE_2_TYPE=Unknown\n", arena.allocator());
    try testing.expectEqual(@as(f32, 16), m.installed);
    try testing.expectEqual(@as(u32, 3200), m.memory_speed);
    try testing.expectEqual(@as(u32, 2), m.slots_used);
    try testing.expectEqual(@as(u32, 4), m.slots);
    try testing.expectEqualStrings("DDR4", m.memory_kind);
}

test "the system, its kernel and the desktop by their usual names" {
    try testing.expectEqualStrings("Fedora Linux 45", systemOf("NAME=\"Fedora Linux\"\nPRETTY_NAME=\"Fedora Linux 45 (KDE Plasma Desktop Edition)\"\n"));
    try testing.expectEqualStrings("Arch Linux", systemOf("PRETTY_NAME='Arch Linux'"));
    try testing.expectEqualStrings("", systemOf("NAME=x\n"));
    try testing.expectEqualStrings("7.3.10", kernelOf("7.3.10-300.fc45.x86_64"));
    try testing.expectEqualStrings("7.0.0", kernelOf("7.0.0"));
    try testing.expectEqualStrings("6.8", plasmaOf("[Desktop Entry]\nName=Plasma\nX-KDE-PluginInfo-Version=6.8.4\nType=x"));
    try testing.expectEqualStrings("7", plasmaOf("\nX-KDE-PluginInfo-Version=7"));
    try testing.expectEqualStrings("", plasmaOf("[Desktop Entry]\n"));
}
