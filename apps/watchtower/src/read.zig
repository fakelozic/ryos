//! Reads the numbers, once a second: the processor, memory, disk, network, the graphics card, and
//! who uses them. An app is what systemd keeps together (one unit in the person's app.slice) and
//! a .desktop file names; its numbers are the unit's own, so what a process did just before it
//! ended still counts. Everything here runs on `Worker`'s thread; the window takes a finished
//! `Sample`.

const std = @import("std");
const zui = @import("zui");
const names = @import("names.zig");
const Gpu = @import("gpu.zig").Gpu;
const facts = @import("facts.zig");
const net = @import("net.zig");
const Keeper = @import("keeper.zig").Keeper;
const model = @import("model.zig");
const Part = model.Part;
const Fact = model.Fact;
const sys = zui.os.sys;
const linux = std.os.linux;

const slurp = facts.slurp;
const field = facts.field;
const gib = facts.gib;
const nan = std.math.nan(f32);

pub const Machine = facts.Machine;
pub const Values = model.Values;

pub const Kind = enum { app, desktop, background };

pub const App = struct { id: u64, name: []const u8, icon: []const u8, kind: Kind, v: Values, parts: u32 };

pub const Proc = struct {
    id: u64,
    pid: u32,
    parent: u32,
    /// Its place in `Sample.apps`.
    app: u32,
    name: []const u8,
    cmd: []const u8 = "",
    /// Kept as long as the reader, as `group` is; `words` are from the program itself.
    words: []const u8 = "",
    user: []const u8 = "",
    group: []const u8 = "",
    /// Wall clock, seconds.
    started: i64,
    state: model.State = .sleeping,
    nice: i8 = 0,
    /// It is another user's: its disk and network use are NaN, unless `Keeper` reads them.
    foreign: bool = false,
    /// Only starts another in a box of its own (bubblewrap): asked to close, it wouldn't pass it on.
    wrapper: bool = false,
    v: Values,
    extra: Extra = .{},
};

/// What costs more to read, and is only read while a column or a search wants it.
pub const Extra = struct {
    known: bool = false,
    /// GB in memory, what it shares with others counted in full; NaN when it can't be read.
    rss: f32 = nan,
    /// GB moved out to the swap.
    swap: f32 = nan,
    /// Open files and connections, or -1.
    fds: i32 = -1,
    /// What it waits for in Linux, or "".
    wait_buf: [28]u8 = @splat(0),

    pub fn wait(x: *const Extra) []const u8 {
        return std.mem.sliceTo(&x.wait_buf, 0);
    }

    /// An app's are its processes' together.
    pub fn add(x: *Extra, p: *const Extra) void {
        if (!p.known) return;
        if (!x.known) {
            x.* = p.*;
            return;
        }
        x.rss = both(x.rss, p.rss);
        x.swap = both(x.swap, p.swap);
        if (p.fds >= 0) x.fds = @max(0, x.fds) + p.fds;
        x.wait_buf = @splat(0);
    }
    fn both(a: f32, b: f32) f32 {
        return if (std.math.isNan(a)) b else if (std.math.isNan(b)) a else a + b;
    }
};

/// One second.
pub const Sample = struct {
    arena: std.heap.ArenaAllocator,
    apps: []App = &.{},
    procs: []Proc = &.{},
    /// The whole PC's; NaN for what can't be read.
    facts: model.Facts = @splat(nan),
    machine: Machine = .{},
    /// Of the processor, memory and disk.
    pressure: [3]facts.Pressure = @splat(.{}),
    /// Wall clock, seconds.
    wall: i64 = 0,
    /// Percent of each of the processor's threads; `model.unknown` for one that is off.
    cores: []u8 = &.{},
    /// Each process's part of the graphics card can be read, and of the internet.
    gpu_shares: bool = false,
    net_shares: bool = false,

    pub fn fact(s: *Sample, f: Fact) *f32 {
        return &s.facts[@backingInt(f)];
    }
};

const mb = 1e6;

pub const Options = struct {
    /// Where /proc and /sys are; the tests make their own.
    proc: []const u8 = "/proc",
    sys: []const u8 = "/sys",
    udev: []const u8 = "/run/udev",
    home: []const u8 = "/",
    folders: names.Folders,
    gpu: bool = true,
    net: bool = true,
    /// Keep files of /proc open from one look to the next.
    hold: bool = true,

    fn roots(o: *const Options) facts.Roots {
        return .{ .proc = o.proc, .sys = o.sys, .udev = o.udev, .home = o.home };
    }
};

/// Lives as long as the window.
pub const Sampler = struct {
    gpa: std.mem.Allocator,
    /// Names that are kept for good: there are only as many as there are apps.
    kept: std.heap.ArenaAllocator,
    options: Options,
    cores: f32,
    page: f32,
    /// When the PC started, wall clock seconds.
    boot: i64 = 0,
    known: std.ArrayList(Known) = .empty,
    units: std.StringHashMapUnmanaged(Unit) = .empty,
    /// Control groups that aren't the person's apps, so their names are kept once.
    groups: std.StringHashMapUnmanaged(void) = .empty,
    users: std.AutoHashMapUnmanaged(u32, []const u8) = .empty,
    me: u32,
    machine: Machine = .{},
    sockets: net.Sockets,
    /// Reads other users' processes, once the person has given their password.
    keeper: Keeper,
    /// When it last answered, and the time before that.
    told_at: u64 = 0,
    told_secs: f32 = 0,
    /// It answered this second.
    fresh: bool = false,
    /// Read `Extra` too. The window sets it.
    extras: std.atomic.Value(bool) = .init(false),
    /// Who has UDP open, looked up again now and then.
    talkers: std.ArrayList(u32) = .empty,
    talked: u64 = 0,
    procs: std.AutoHashMapUnmanaged(u64, Seen) = .empty,
    /// Each process's stat file, held open: finding it by its name takes most of the time.
    stats: std.AutoHashMapUnmanaged(u32, Held) = .empty,
    /// Linux's own threads, more than there are processes: looked at only now and then.
    kernel: std.AutoHashMapUnmanaged(u32, void) = .empty,
    disks: std.ArrayList(Device) = .empty,
    links: std.ArrayList(Device) = .empty,
    gpu: ?Gpu = null,
    heat: ?sys.Path = null,
    round: u64 = 0,
    last_ns: u64 = 0,
    cpu_busy: u64 = 0,
    cpu_all: u64 = 0,
    /// The same of each thread: busy and all.
    cores_used: std.ArrayList([2]u64) = .empty,
    disk_bytes: [2]u64 = .{ 0, 0 },
    net_bytes: [2]u64 = .{ 0, 0 },

    const Known = struct { id: u64, name: []const u8, icon: []const u8, kind: Kind };
    const Unit = struct { app: u32, usec: u64 = 0, read: u64 = 0, wrote: u64 = 0, round: u64 };
    const Seen = struct {
        comm: [16]u8,
        name: []u8 = &.{},
        cmd: []u8 = &.{},
        words: []const u8 = "",
        user: []const u8 = "",
        group: []const u8 = "",
        /// The unit it is in, one of `units`' keys, or "".
        unit: []const u8 = "",
        wrapper: bool = false,
        ticks: u64 = 0,
        read: u64 = 0,
        wrote: u64 = 0,
        foreign: bool = false,
        /// `Keeper` has told of it.
        told: bool = false,
        /// The last look at its memory and disk use, and what that gave.
        looked: u64 = 0,
        mem: f32 = 0,
        rss: f32 = nan,
        born: u64,
        round: u64,
    };
    const Held = struct { fd: sys.fd_t, round: u64 };
    /// Of the 1024 files a program may have open.
    const most_held = 600;
    /// A disk or a network card, and whether it is a real one.
    const Device = struct { name: []const u8, number: []const u8, real: bool };

    const desktop = 0;
    const background = 1;

    pub fn init(gpa: std.mem.Allocator, options: Options) error{OutOfMemory}!Sampler {
        var s: Sampler = .{
            .gpa = gpa,
            .kept = .init(gpa),
            .options = options,
            .cores = 1,
            .page = std.heap.pageSize(),
            .me = linux.getuid(),
            .sockets = .{ .gpa = gpa },
            .keeper = .{ .gpa = gpa },
        };
        try s.known.appendSlice(gpa, &.{
            .{ .id = app_bit | 1, .name = "Desktop", .icon = "desktop", .kind = .desktop },
            .{ .id = app_bit | 2, .name = "System services", .icon = "background", .kind = .background },
        });
        return s;
    }

    pub fn deinit(s: *Sampler) void {
        s.cores_used.deinit(s.gpa);
        var it = s.procs.valueIterator();
        while (it.next()) |p| {
            s.gpa.free(p.name);
            s.gpa.free(p.cmd);
        }
        s.procs.deinit(s.gpa);
        var held = s.stats.valueIterator();
        while (held.next()) |h| sys.close(h.fd);
        s.stats.deinit(s.gpa);
        s.kernel.deinit(s.gpa);
        s.groups.deinit(s.gpa);
        s.users.deinit(s.gpa);
        s.talkers.deinit(s.gpa);
        s.sockets.deinit();
        s.keeper.deinit();
        s.units.deinit(s.gpa);
        s.known.deinit(s.gpa);
        s.disks.deinit(s.gpa);
        s.links.deinit(s.gpa);
        if (s.gpu) |*g| g.deinit();
        s.kept.deinit();
    }

    /// Reads everything into `out`, whose arena is emptied first. The first call only gives
    /// memory: how much was used in a second takes two looks.
    pub fn take(s: *Sampler, out: *Sample, now: u64) error{OutOfMemory}!void {
        _ = out.arena.reset(.retain_capacity);
        out.* = .{ .arena = out.arena };
        const a = out.arena.allocator();
        s.round += 1;
        const first = s.last_ns == 0;
        const secs: f32 = if (first) 1 else @max(0.05, @as(f32, @floatFromInt(now -| s.last_ns)) / std.time.ns_per_s);
        s.last_ns = now;
        // It reads its part while this reads the rest.
        s.keeper.ask();
        // Files here say how long they are only by ending.
        var buf: [32 << 10]u8 = undefined;
        if (first) {
            s.machine = try facts.machine(s.options.roots(), s.kept.allocator());
            s.heat = s.findHeat();
            if (s.options.gpu) s.gpu = Gpu.init(s.options.sys);
        }
        if (s.round % 10 == 1) try s.surroundings();
        out.wall = @intCast(sys.wallNs() / std.time.ns_per_s);

        // The whole PC.
        if (slurp(&buf, "{s}/stat", .{s.options.proc})) |t| try s.processor(t, out, a, first);
        if (slurp(&buf, "{s}/meminfo", .{s.options.proc})) |t| {
            const all = field(t, "MemTotal:");
            s.machine.memory = gbOf(all);
            if (s.machine.installed == 0) s.machine.installed = installed(s.machine.memory);
            s.machine.swap = gbOf(field(t, "SwapTotal:"));
            out.fact(.mem).* = gbOf(all -| field(t, "MemAvailable:"));
            out.fact(.swap).* = gbOf(field(t, "SwapTotal:") -| field(t, "SwapFree:"));
        }
        if (slurp(&buf, "{s}/diskstats", .{s.options.proc})) |t| {
            const n = try s.diskTotal(t);
            if (!first) {
                out.fact(.read).* = rate(n[0] -| s.disk_bytes[0], secs);
                out.fact(.disk).* = out.fact(.read).* + rate(n[1] -| s.disk_bytes[1], secs);
            }
            s.disk_bytes = n;
        }
        if (slurp(&buf, "{s}/net/dev", .{s.options.proc})) |t| {
            const n = try s.netTotal(t);
            if (!first) {
                out.fact(.down).* = rate(n[0] -| s.net_bytes[0], secs);
                out.fact(.net).* = out.fact(.down).* + rate(n[1] -| s.net_bytes[1], secs);
            }
            s.net_bytes = n;
        }
        if (s.heat) |*p| if (facts.number(i32, "{s}", .{p.slice()})) |v| {
            out.fact(.heat).* = @as(f32, @floatFromInt(v)) / 1000;
        };
        out.fact(.clock).* = facts.clock(s.options.roots(), s.machine.threads);
        for ([_][]const u8{ "cpu", "memory", "io" }, [_]Fact{ .stall_cpu, .stall_mem, .stall_io }, &out.pressure) |what, f, *p| {
            p.* = facts.pressure(s.options.roots(), what);
            out.fact(f).* = p.some[0];
        }
        if (s.gpu) |*g| {
            g.step(a);
            out.gpu_shares = g.has_shares and !std.math.isNan(g.load);
            out.fact(.gpu).* = g.load;
            out.fact(.vram).* = g.vram;
            out.fact(.gpu_heat).* = g.heat;
            out.fact(.watts).* = g.watts;
            s.machine.gpu = g.name;
            s.machine.vram = g.vram_all;
        }

        s.fresh = try s.keeper.answer(80 * std.time.ns_per_ms);
        if (s.fresh) {
            s.told_secs = if (s.told_at == 0) 0 else @as(f32, @floatFromInt(now -| s.told_at)) / std.time.ns_per_s;
            s.told_at = now;
            out.fact(.cpu_watts).* = s.keeper.watts;
        } else if (s.keeper.pid == 0) s.told_at = 0;
        try s.processes(out, a, &buf, first, secs);
        try s.internet(out, a, first, secs);
        try s.apps(out, a, &buf, first, secs);
        out.machine = s.machine;
    }

    /// What may change while the PC runs, but not each second.
    fn surroundings(s: *Sampler) error{OutOfMemory}!void {
        const roots = s.options.roots();
        const m = &s.machine;
        var buf: [96]u8 = undefined;
        if (m.disk_dev.len == 0) if (facts.systemDisk(roots, &buf)) |d| {
            m.disk_dev = try s.kept.allocator().dupe(u8, d);
            var name: [96]u8 = undefined;
            m.disk = try s.kept.allocator().dupe(u8, facts.line(&name, "{s}/block/{s}/device/model", .{ roots.sys, d }) orelse d);
        };
        m.free = if (facts.space(roots.home)) |x| x.free else nan;
        const link = facts.defaultLink(roots, &buf) orelse "";
        if (!std.mem.eql(u8, link, m.link)) {
            m.link = if (link.len == 0) "" else try s.groupNamed(link);
            m.net = if (link.len == 0) "" else if (facts.isWireless(roots, link)) "Wi-Fi" else "Ethernet";
        }
    }

    /// Each process's part of the internet. What moved without a TCP connection (some video and
    /// calls) is given to the one app that has such a thing open, if it is only one.
    fn internet(s: *Sampler, out: *Sample, a: std.mem.Allocator, first: bool, secs: f32) error{OutOfMemory}!void {
        if (!s.options.net) return;
        const pids = blk: {
            var l: std.ArrayList(u32) = .empty;
            for (out.procs) |p| if (!p.foreign) try l.append(a, p.pid);
            break :blk l.items;
        };
        const uses = try s.sockets.step(pids, a) orelse return;
        out.net_shares = true;
        if (first) return;
        const n = @backingInt(Part.net);
        const d = @backingInt(Part.down);
        var known: [2]f32 = .{ 0, 0 };
        for (uses) |u| for (out.procs) |*p| if (p.pid == u.pid) {
            p.v[d] = rate(u.down, secs);
            p.v[n] = p.v[d] + rate(u.up, secs);
            known[0] += p.v[d];
            known[1] += p.v[n] - p.v[d];
        };
        for (out.procs) |p| if (p.foreign and !std.math.isNan(p.v[n])) {
            known[0] += p.v[d];
            known[1] += p.v[n] - p.v[d];
        };
        const down = @max(0, zero(out.fact(.down).*) - known[0]);
        const up = @max(0, zero(out.fact(.net).*) - zero(out.fact(.down).*) - known[1]);
        // Less than this is only the wrapping of what is known.
        if (down + up < 0.03 + 0.08 * (known[0] + known[1])) return;
        if (s.round - s.talked >= 5 or s.talked == 0) {
            s.talked = s.round;
            s.talkers.clearRetainingCapacity();
            try s.talkers.appendSlice(s.gpa, try s.sockets.talkers(pids, a));
        }
        var who: ?*Proc = null;
        for (out.procs) |*p| {
            if (std.mem.findScalar(u32, s.talkers.items, p.pid) == null) continue;
            if (who) |w| if (w.app != p.app) return;
            if (who == null) who = p;
        }
        if (who) |w| {
            w.v[d] += down;
            w.v[n] += down + up;
        }
    }

    fn processor(s: *Sampler, t: []const u8, out: *Sample, a: std.mem.Allocator, first: bool) error{OutOfMemory}!void {
        var lines = std.mem.splitScalar(u8, t, '\n');
        const busy, const all = timesOf(lines.next() orelse return);
        var cores: u32 = 0;
        while (lines.next()) |l| {
            if (std.mem.cutPrefix(u8, l, "cpu")) |rest| {
                cores += 1;
                const n = std.fmt.parseInt(usize, rest[0 .. std.mem.findScalar(u8, rest, ' ') orelse 0], 10) catch continue;
                if (n >= 1024) continue;
                while (s.cores_used.items.len <= n) try s.cores_used.append(s.gpa, .{ 0, 0 });
                if (out.cores.len <= n) {
                    // One that is off has no line.
                    const wide = try a.alloc(u8, @max(n + 1, s.cores_used.items.len));
                    @memset(wide, model.unknown);
                    @memcpy(wide[0..out.cores.len], out.cores);
                    out.cores = wide;
                }
                const now = timesOf(l);
                const was = &s.cores_used.items[n];
                if (was[1] > 0 and now[1] > was[1]) out.cores[n] = @intFromFloat(@round(@min(100, 100 * ratio(now[0] -| was[0], now[1] - was[1]))));
                was.* = now;
            }
            if (std.mem.cutPrefix(u8, l, "btime ")) |b| s.boot = std.fmt.parseInt(i64, b, 10) catch 0;
        }
        s.cores = @floatFromInt(@max(1, cores));
        // Linux lets the idle time step back a little now and then.
        if (!first and all > s.cpu_all) out.fact(.cpu).* = @min(100, 100 * ratio(busy -| s.cpu_busy, all - s.cpu_all));
        s.cpu_busy = busy;
        s.cpu_all = all;
    }

    /// How long it was busy, and all the time, of a line of /proc/stat.
    fn timesOf(l: []const u8) [2]u64 {
        var words = std.mem.tokenizeScalar(u8, l, ' ');
        _ = words.next();
        var all: u64 = 0;
        var idle: u64 = 0;
        // user nice system idle iowait irq softirq steal; the two after are in user already.
        for (0..8) |i| {
            const v = std.fmt.parseInt(u64, words.next() orelse break, 10) catch 0;
            all += v;
            if (i == 3 or i == 4) idle += v;
        }
        return .{ all - idle, all };
    }

    /// Bytes read and written since the start by the disks that are things, not made of others.
    fn diskTotal(s: *Sampler, t: []const u8) error{OutOfMemory}![2]u64 {
        var sum: [2]u64 = .{ 0, 0 };
        var lines = std.mem.splitScalar(u8, t, '\n');
        while (lines.next()) |l| {
            var w = std.mem.tokenizeScalar(u8, l, ' ');
            const major = w.next() orelse continue;
            const minor = w.next() orelse continue;
            const name = w.next() orelse continue;
            const d = try s.device(&s.disks, "block", name, major, minor);
            if (!d.real) continue;
            var f: [7]u64 = @splat(0);
            for (&f) |*v| v.* = std.fmt.parseInt(u64, w.next() orelse break, 10) catch 0;
            sum[0] += f[2] * 512;
            sum[1] += f[6] * 512;
        }
        return sum;
    }

    fn netTotal(s: *Sampler, t: []const u8) error{OutOfMemory}![2]u64 {
        var sum: [2]u64 = .{ 0, 0 };
        var lines = std.mem.splitScalar(u8, t, '\n');
        while (lines.next()) |l| {
            const name, const rest = std.mem.cutScalar(u8, l, ':') orelse continue;
            const d = try s.device(&s.links, "class/net", std.mem.trim(u8, name, " "), "", "");
            if (!d.real) continue;
            var w = std.mem.tokenizeScalar(u8, rest, ' ');
            var f: [9]u64 = @splat(0);
            for (&f) |*v| v.* = std.fmt.parseInt(u64, w.next() orelse break, 10) catch 0;
            sum[0] += f[0];
            sum[1] += f[8];
        }
        return sum;
    }

    /// A real disk or card has a "device" in /sys; a partition, a bridge or a tunnel hasn't.
    fn device(s: *Sampler, list: *std.ArrayList(Device), class: []const u8, name: []const u8, major: []const u8, minor: []const u8) error{OutOfMemory}!Device {
        for (list.items) |d| if (std.mem.eql(u8, d.name, name)) return d;
        const a = s.kept.allocator();
        const real = if (sys.Path.join(&.{ s.options.sys, class, name, "device" })) |p| (if (sys.stat(p.z(), true)) |_| true else |_| false) else |_| false;
        const d: Device = .{ .name = try a.dupe(u8, name), .number = try a.print("{s}:{s}", .{ major, minor }), .real = real };
        try list.append(s.gpa, d);
        return d;
    }

    fn findHeat(s: *Sampler) ?sys.Path {
        var buf: [64]u8 = undefined;
        for (0..24) |i| {
            const name = slurp(&buf, "{s}/class/hwmon/hwmon{d}/name", .{ s.options.sys, i }) orelse continue;
            for ([_][]const u8{ "coretemp", "k10temp", "zenpower", "cpu_thermal" }) |want| {
                if (!std.mem.eql(u8, std.mem.trim(u8, name, " \n"), want)) continue;
                var p: [128]u8 = undefined;
                return sys.Path.from(std.fmt.bufPrint(&p, "{s}/class/hwmon/hwmon{d}/temp1_input", .{ s.options.sys, i }) catch return null) catch null;
            }
        }
        return null;
    }

    fn processes(s: *Sampler, out: *Sample, a: std.mem.Allocator, buf: []u8, first: bool, secs: f32) error{OutOfMemory}!void {
        var list: std.ArrayList(Proc) = .empty;
        try list.ensureTotalCapacity(a, s.procs.count() + 32);
        const root = sys.Path.from(s.options.proc) catch return;
        const dir = sys.open(root.z(), .{ .DIRECTORY = true, .CLOEXEC = true }, 0) catch return;
        defer sys.close(dir);
        var entries: [8 << 10]u8 align(8) = undefined;
        while (true) {
            const n = sys.check(linux.getdents64(dir, &entries, entries.len)) catch break;
            if (n == 0) break;
            var at: usize = 0;
            while (at < n) {
                const e: *align(1) linux.dirent64 = @ptrCast(&entries[at]);
                const name = std.mem.sliceTo(@as([*:0]const u8, @ptrCast(&entries[at + @offsetOf(linux.dirent64, "name")])), 0);
                at += e.reclen;
                const pid = std.fmt.parseInt(u32, name, 10) catch continue;
                if (try s.process(pid, buf, first, secs)) |p| try list.append(a, .{
                    .id = p.id,
                    .pid = pid,
                    .parent = p.st.parent,
                    .app = if (p.seen.unit.len > 0) s.units.get(p.seen.unit).?.app else background,
                    .name = try a.dupe(u8, p.seen.name),
                    .cmd = try a.dupe(u8, p.seen.cmd),
                    .words = p.seen.words,
                    .user = p.seen.user,
                    .group = p.seen.group,
                    .started = s.boot + @as(i64, @intCast(p.st.start / hz)),
                    .state = p.state,
                    .nice = p.st.nice,
                    .foreign = p.seen.foreign,
                    .wrapper = p.seen.wrapper,
                    .v = p.v,
                    .extra = p.extra,
                });
            }
        }
        out.procs = list.items;
        if (s.gpu) |*g| for (out.procs) |*p| {
            p.v[@backingInt(Part.gpu)] = g.share(p.pid);
        };
        // What ended.
        var shut: std.ArrayList(u32) = .empty;
        var held = s.stats.iterator();
        while (held.next()) |e| if (e.value_ptr.round != s.round) try shut.append(a, e.key_ptr.*);
        for (shut.items) |pid| sys.close(s.stats.fetchRemove(pid).?.value.fd);
        var gone: std.ArrayList(u64) = .empty;
        var it = s.procs.iterator();
        while (it.next()) |e| if (e.value_ptr.round != s.round) try gone.append(a, e.key_ptr.*);
        for (gone.items) |id| {
            const p = s.procs.fetchRemove(id).?.value;
            s.gpa.free(p.name);
            s.gpa.free(p.cmd);
        }
    }

    const One = struct { id: u64, st: Stat, state: model.State, seen: *const Seen, v: Values, extra: Extra };

    fn process(s: *Sampler, pid: u32, buf: []u8, first: bool, secs: f32) error{OutOfMemory}!?One {
        const proc = s.options.proc;
        if (s.kernel.contains(pid)) {
            if ((s.round + pid) % 16 != 0) return null;
            _ = s.kernel.remove(pid);
        }
        var st = Stat.parse(try s.statOf(pid, buf) orelse return null) orelse return null;
        if (st.kernel) try s.kernel.put(s.gpa, pid, {});
        // Z has ended and only waits to be noticed.
        if (st.kernel or st.state == 'Z' or st.state == 'X') return null;
        const id = st.id(pid);
        var comm: [16]u8 = @splat(0);
        const len = @min(st.comm.len, 15);
        @memcpy(comm[0..len], st.comm[0..len]);
        st.comm = ""; // it goes with the buffer

        const found = try s.procs.getOrPut(s.gpa, id);
        const p = found.value_ptr;
        const new = !found.found_existing;
        if (new) p.* = .{ .comm = @splat(0), .born = s.round, .round = s.round };
        errdefer if (new) {
            _ = s.procs.remove(id);
        };
        p.round = s.round;
        if (new or !std.mem.eql(u8, &comm, &p.comm)) {
            const args = slurp(buf, "{s}/{d}/cmdline", .{ proc, pid }) orelse "";
            const name = try s.gpa.dupe(u8, names.whole(comm[0..len], args));
            s.gpa.free(p.name);
            p.name = name;
            const cmd = try s.gpa.dupe(u8, std.mem.trimEnd(u8, args[0..@min(args.len, 1000)], "\x00"));
            for (cmd) |*c| if (c.* < ' ') {
                c.* = ' ';
            };
            s.gpa.free(p.cmd);
            p.cmd = cmd;
            p.words = names.describe(comm[0..len], args);
            p.wrapper = std.mem.eql(u8, comm[0..len], "bwrap");
            p.comm = comm;
        }
        // A new process is put in its place a moment after it starts.
        if (new or s.round - p.born < 5) {
            if (slurp(buf, "{s}/{d}/cgroup", .{ proc, pid })) |t| {
                const path = groupOf(t);
                p.group = try s.groupNamed(path);
                p.unit = try s.unitOf(path, buf[t.len..]);
            }
            if (slurp(buf, "{s}/{d}/status", .{ proc, pid })) |t| {
                const uid: u32 = @truncate(field(t, "Uid:"));
                p.user = try s.userOf(uid, buf[t.len..]);
                p.foreign = p.foreign or uid != s.me;
            }
        }

        var v: Values = @splat(0);
        // All of what a process did that wasn't there a second ago is new; at the first look it isn't.
        const count = !first and (!new or st.start / hz + 3 > s.upNow());
        if (count) v[@backingInt(Part.cpu)] = @min(100, @as(f32, @floatFromInt(st.ticks -| p.ticks)) / hz / secs / s.cores * 100);
        // One that did nothing needs its memory and files looked at only now and then: most don't.
        const idle = st.ticks == p.ticks and !new and (s.round + pid) % 5 != 0;
        p.ticks = st.ticks;
        v[@backingInt(Part.threads)] = @floatFromInt(st.threads);
        var extra: Extra = .{};
        if (!idle) {
            if (slurp(buf, "{s}/{d}/statm", .{ proc, pid })) |t| {
                var w = std.mem.tokenizeAny(u8, t, " \n");
                _ = w.next();
                const resident = std.fmt.parseInt(u64, w.next() orelse "0", 10) catch 0;
                const shared = std.fmt.parseInt(u64, w.next() orelse "0", 10) catch 0;
                p.mem = @floatCast(@as(f64, @floatFromInt(resident -| shared)) * s.page / gib);
                p.rss = @floatCast(@as(f64, @floatFromInt(resident)) * s.page / gib);
            }
            if (!p.foreign) {
                if (slurp(buf, "{s}/{d}/io", .{ proc, pid })) |t| {
                    const got = field(t, "read_bytes:");
                    const put = field(t, "write_bytes:") -| field(t, "cancelled_write_bytes:");
                    if (count) {
                        // The seconds it wasn't looked at are in it too.
                        const since = secs * @as(f32, @floatFromInt(if (new) 1 else s.round - p.looked));
                        v[@backingInt(Part.read)] = rate(got -| p.read, since);
                        v[@backingInt(Part.disk)] = v[@backingInt(Part.read)] + rate(put -| p.wrote, since);
                    }
                    p.read = @max(got, p.read);
                    p.wrote = @max(put, p.wrote);
                } else p.foreign = true;
            }
            p.looked = s.round;
        }
        if (p.foreign) {
            for ([_]Part{ .disk, .read, .net, .down }) |k| v[@backingInt(k)] = nan;
            if (s.keeper.row(pid, st.start)) |r| {
                extra.fds = r.fds;
                if (p.told and s.fresh and s.told_secs > 0) {
                    v[@backingInt(Part.read)] = rate(r.read -| p.read, s.told_secs);
                    v[@backingInt(Part.disk)] = v[@backingInt(Part.read)] + rate(r.wrote -| p.wrote, s.told_secs);
                    v[@backingInt(Part.down)] = rate(r.down, s.told_secs);
                    v[@backingInt(Part.net)] = v[@backingInt(Part.down)] + rate(r.up, s.told_secs);
                }
                p.told = true;
                p.read = r.read;
                p.wrote = r.wrote;
            } else p.told = false;
        }
        v[@backingInt(Part.mem)] = p.mem;
        extra.rss = p.rss;
        if (s.extras.load(.monotonic)) s.more(pid, buf, p.foreign, &extra);
        // Asleep just now, but it did something in this second.
        const state: model.State = switch (st.state) {
            'R' => .running,
            'D' => .waiting,
            'T', 't' => .stopped,
            else => if (v[@backingInt(Part.cpu)] >= 0.1) .running else .sleeping,
        };
        return .{ .id = id, .st = st, .state = state, .seen = p, .v = v, .extra = extra };
    }

    /// A process's stat file. One held open only ever tells of the process it was opened for.
    fn statOf(s: *Sampler, pid: u32, buf: []u8) error{OutOfMemory}!?[]u8 {
        if (s.stats.getPtr(pid)) |h| {
            if (sys.check(linux.pread(h.fd, buf.ptr, buf.len, 0))) |n| if (n > 0) {
                h.round = s.round;
                return buf[0..n];
            } else {} else |_| {}
            sys.close(h.fd);
            _ = s.stats.remove(pid);
        }
        var path: [256]u8 = undefined;
        const p = std.fmt.bufPrintSentinel(&path, "{s}/{d}/stat", .{ s.options.proc, pid }, 0) catch return null;
        const fd = sys.open(p, .{ .CLOEXEC = true }, 0) catch return null;
        const n = sys.read(fd, buf) catch 0;
        const st = if (n > 0) Stat.parse(buf[0..n]) else null;
        if (st == null or st.?.kernel or !s.options.hold or s.stats.count() >= most_held) {
            sys.close(fd);
        } else {
            errdefer sys.close(fd);
            try s.stats.put(s.gpa, pid, .{ .fd = fd, .round = s.round });
        }
        return if (n > 0) buf[0..n] else null;
    }

    fn more(s: *const Sampler, pid: u32, buf: []u8, foreign: bool, x: *Extra) void {
        const proc = s.options.proc;
        x.known = true;
        if (slurp(buf, "{s}/{d}/status", .{ proc, pid })) |t| x.swap = gbOf(field(t, "VmSwap:"));
        if (facts.line(buf, "{s}/{d}/wchan", .{ proc, pid })) |w| {
            const n = @min(w.len, x.wait_buf.len - 1);
            if (!std.mem.eql(u8, w, "0")) @memcpy(x.wait_buf[0..n], w[0..n]);
        }
        if (foreign) return;
        var path: [128]u8 = undefined;
        var dir = facts.Folder.at(std.fmt.bufPrint(&path, "{s}/{d}/fd", .{ proc, pid }) catch return) orelse return;
        defer dir.close();
        x.fds = 0;
        while (dir.next()) |_| x.fds += 1;
    }

    /// The name of a person or a service, kept for good.
    fn userOf(s: *Sampler, uid: u32, spare: []u8) error{OutOfMemory}![]const u8 {
        if (s.users.get(uid)) |u| return u;
        const a = s.kept.allocator();
        const name = blk: {
            const t = slurp(spare, "/etc/passwd", .{}) orelse break :blk try a.print("{d}", .{uid});
            var lines = std.mem.splitScalar(u8, t, '\n');
            while (lines.next()) |l| {
                var w = std.mem.splitScalar(u8, l, ':');
                const n = w.next() orelse continue;
                _ = w.next();
                if ((std.fmt.parseInt(u32, w.next() orelse continue, 10) catch continue) == uid) break :blk try a.dupe(u8, n);
            }
            break :blk try a.print("{d}", .{uid});
        };
        try s.users.put(s.gpa, uid, name);
        return name;
    }

    fn groupNamed(s: *Sampler, path: []const u8) error{OutOfMemory}![]const u8 {
        if (s.groups.getKey(path)) |k| return k;
        const kept = try s.kept.allocator().dupe(u8, path);
        try s.groups.put(s.gpa, kept, {});
        return kept;
    }

    fn upNow(s: *const Sampler) u64 {
        return @intCast(@max(0, @as(i64, @intCast(sys.wallNs() / std.time.ns_per_s)) - s.boot));
    }

    /// The path in a /proc/PID/cgroup file.
    fn groupOf(text: []const u8) []const u8 {
        var lines = std.mem.splitScalar(u8, text, '\n');
        while (lines.next()) |l| if (std.mem.cutPrefix(u8, l, "0::")) |p| return p;
        return "";
    }

    /// The unit a control group is in, known from now on; "" for what isn't in the person's own
    /// slices.
    fn unitOf(s: *Sampler, path: []const u8, spare: []u8) error{OutOfMemory}![]const u8 {
        const place = Place.of(path) orelse return "";
        if (s.units.getEntry(place.folder)) |e| {
            e.value_ptr.round = s.round;
            return e.key_ptr.*;
        }
        const app = try s.appOf(place, spare);
        const key = try s.kept.allocator().dupe(u8, place.folder);
        try s.units.put(s.gpa, key, .{ .app = app, .round = s.round });
        return key;
    }

    fn appOf(s: *Sampler, place: Place, spare: []u8) error{OutOfMemory}!u32 {
        if (!place.app) return if (names.isDesktop(place.unit)) desktop else background;
        var name_buf: [256]u8 = undefined;
        var out: [8][]const u8 = undefined;
        const ids = names.candidates(place.unit, &name_buf, &out);
        var fixed: std.heap.BufferFirstAllocator = .init(spare, s.gpa);
        var arena: std.heap.ArenaAllocator = .init(fixed.allocator());
        defer arena.deinit();
        // Started by hand or by another app it has a window, whatever its file says; one started
        // with the desktop or by a call may be a helper.
        const opened = std.mem.startsWith(u8, place.unit, "app-") and std.mem.find(u8, place.unit, "@autostart") == null;
        for (ids) |id| {
            const e = s.options.folders.find(arena.allocator(), id) orelse continue;
            return if (e.hidden and !opened) background else s.appNamed(e.name, e.icon);
        }
        if (opened and ids.len > 0) {
            // "org.example.Notes": the last word is the name.
            const id = ids[ids.len - 1];
            const dot = if (std.mem.findScalar(u8, id, '.') != std.mem.findScalarLast(u8, id, '.')) std.mem.findScalarLast(u8, id, '.') else null;
            return s.appNamed(if (dot) |d| (if (d + 1 < id.len) id[d + 1 ..] else id) else id, id);
        }
        return background;
    }

    /// The same app may have two units, and two .desktop files: one says "Notes", the other
    /// "Notes (Beta)", with the same icon.
    fn appNamed(s: *Sampler, name: []const u8, icon: []const u8) error{OutOfMemory}!u32 {
        for (s.known.items, 0..) |k, i| {
            if (k.kind != .app) continue;
            if (std.mem.eql(u8, k.name, name)) return @intCast(i);
            if (!std.mem.eql(u8, k.icon, icon)) continue;
            if (std.ascii.startsWithIgnoreCase(name, k.name)) return @intCast(i);
            if (std.ascii.startsWithIgnoreCase(k.name, name)) {
                // The shorter name is the app's.
                s.known.items[i].name = try s.kept.allocator().dupe(u8, name);
                return @intCast(i);
            }
        }
        const a = s.kept.allocator();
        try s.known.append(s.gpa, .{
            .id = app_bit | std.hash.Wyhash.hash(0, name),
            .name = try a.dupe(u8, name),
            .icon = try a.dupe(u8, icon),
            .kind = .app,
        });
        return @intCast(s.known.items.len - 1);
    }

    fn apps(s: *Sampler, out: *Sample, a: std.mem.Allocator, buf: []u8, first: bool, secs: f32) error{OutOfMemory}!void {
        const list = try a.alloc(App, s.known.items.len);
        for (list, s.known.items) |*l, k| l.* = .{ .id = k.id, .name = k.name, .icon = k.icon, .kind = k.kind, .v = @splat(0), .parts = 0 };
        const m = struct {
            const cpu = @backingInt(Part.cpu);
            const mem = @backingInt(Part.mem);
            const disk = @backingInt(Part.disk);
            const read = @backingInt(Part.read);
        };
        for (out.procs) |p| {
            list[p.app].parts += 1;
            // What the units don't tell.
            for ([_]Part{ .gpu, .net, .down, .threads }) |k| list[p.app].v[@backingInt(k)] += zero(p.v[@backingInt(k)]);
        }
        var gone: std.ArrayList([]const u8) = .empty;
        var it = s.units.iterator();
        while (it.next()) |e| {
            const u = e.value_ptr;
            const cg = e.key_ptr.*;
            const new = u.usec == 0;
            const t = slurp(buf, "{s}/fs/cgroup{s}/cpu.stat", .{ s.options.sys, cg }) orelse {
                try gone.append(a, cg);
                continue;
            };
            if (u.app == background) continue; // it gets what is left
            const l = &list[u.app];
            const usec = field(t, "usage_usec ");
            if (!first) l.v[m.cpu] += 100 * @as(f32, @floatFromInt(usec -| u.usec)) / 1e6 / secs / s.cores;
            u.usec = usec;
            if (slurp(buf, "{s}/fs/cgroup{s}/memory.stat", .{ s.options.sys, cg })) |w|
                l.v[m.mem] += @floatCast(@as(f64, @floatFromInt(field(w, "anon ") + field(w, "shmem "))) / gib);
            if (slurp(buf, "{s}/fs/cgroup{s}/io.stat", .{ s.options.sys, cg })) |w| {
                const n = s.unitBytes(w);
                if (!first and !(new and u.read + u.wrote == 0 and n[0] + n[1] > 1 << 30)) {
                    const got = rate(n[0] -| u.read, secs);
                    l.v[m.read] += got;
                    l.v[m.disk] += got + rate(n[1] -| u.wrote, secs);
                }
                u.read = @max(n[0], u.read);
                u.wrote = @max(n[1], u.wrote);
            }
        }
        // Their processes went with them.
        var used = s.procs.valueIterator();
        while (used.next()) |p| for (gone.items) |g| if (p.unit.ptr == g.ptr) {
            p.unit = "";
        };
        for (gone.items) |g| _ = s.units.remove(g);

        // The rest: Linux itself, its services, and what is too small for a name.
        const back = &list[background];
        const Pair = struct { Part, Fact };
        const wholes = [_]Pair{ .{ .cpu, .cpu }, .{ .mem, .mem }, .{ .disk, .disk }, .{ .read, .read }, .{ .net, .net }, .{ .down, .down } };
        for (wholes) |w| back.v[@backingInt(w[0])] = zero(out.fact(w[1]).*);
        for (list) |*l| {
            for (&l.v) |*v| v.* = @min(v.*, 60000);
            for ([_]Part{ .cpu, .gpu }) |k| l.v[@backingInt(k)] = @min(100, l.v[@backingInt(k)]);
            if (l.kind == .background) continue;
            for (wholes) |w| {
                const k = @backingInt(w[0]);
                back.v[k] = @max(0, back.v[k] - l.v[k]);
            }
        }
        // Apps that are closed have nothing to say.
        var n: u32 = 0;
        const place = try a.alloc(u32, list.len);
        for (list, place) |l, *p| {
            p.* = n;
            if (l.parts == 0 and l.kind == .app) continue;
            list[n] = l;
            n += 1;
        }
        for (out.procs) |*p| p.app = place[p.app];
        out.apps = list[0..n];
    }

    /// What a unit read and wrote on real disks (memory that Linux squeezes counts as one too).
    fn unitBytes(s: *const Sampler, t: []const u8) [2]u64 {
        var sum: [2]u64 = .{ 0, 0 };
        var lines = std.mem.splitScalar(u8, t, '\n');
        while (lines.next()) |l| {
            const number, const rest = std.mem.cutScalar(u8, l, ' ') orelse continue;
            for (s.disks.items) |d| {
                if (!d.real or !std.mem.eql(u8, d.number, number)) continue;
                sum[0] += field(rest, "rbytes=");
                sum[1] += field(rest, "wbytes=");
            }
        }
        return sum;
    }
};

/// Marks an app's id: a process's never has it.
const app_bit: u64 = 1 << 63;
/// USER_HZ: what /proc counts time in, on every PC.
const hz = 100;

fn rate(bytes: u64, secs: f32) f32 {
    return @floatCast(@as(f64, @floatFromInt(bytes)) / mb / secs);
}

fn ratio(a: u64, b: u64) f32 {
    return @floatCast(@as(f64, @floatFromInt(a)) / @as(f64, @floatFromInt(b)));
}

fn gbOf(kb: u64) f32 {
    return @floatCast(@as(f64, @floatFromInt(kb)) * 1024 / gib);
}

fn zero(v: f32) f32 {
    return if (std.math.isNan(v)) 0 else v;
}

/// Linux keeps a little of the memory to itself: people know it as 16 GB.
fn installed(gb: f32) f32 {
    const even = @ceil(gb / 2) * 2;
    return if (gb > 3 and (even - gb) / even < 0.08) even else gb;
}

/// A process's `Item.id`, from its /proc/PID/stat.
pub fn idOf(pid: u32, stat: []const u8) ?u64 {
    return (Stat.parse(stat) orelse return null).id(pid);
}

const Stat = struct {
    comm: []const u8,
    state: u8,
    parent: u32,
    /// One of Linux's own threads.
    kernel: bool,
    ticks: u64 = 0,
    nice: i8 = 0,
    threads: u32 = 1,
    start: u64 = 0,

    /// Linux may give a number again, but not at the same moment.
    fn id(s: Stat, pid: u32) u64 {
        return (s.start << 22 | pid) & ~app_bit;
    }

    /// "12 (a name) S 1 …": the name may hold anything, brackets too.
    fn parse(t: []const u8) ?Stat {
        const open = std.mem.findScalar(u8, t, '(') orelse return null;
        const close = std.mem.findScalarLast(u8, t, ')') orelse return null;
        if (close <= open) return null;
        var w = std.mem.tokenizeAny(u8, t[close + 1 ..], " \n");
        var s: Stat = .{ .comm = t[open + 1 .. close], .state = 0, .parent = 0, .kernel = false };
        // The word after the name is the third there.
        var i: usize = 3;
        while (w.next()) |x| : (i += 1) switch (i) {
            3 => s.state = x[0],
            4 => s.parent = std.fmt.parseInt(u32, x, 10) catch 0,
            9 => s.kernel = (std.fmt.parseInt(u64, x, 10) catch 0) & 0x200000 != 0, // PF_KTHREAD
            14, 15 => s.ticks += std.fmt.parseInt(u64, x, 10) catch 0,
            19 => s.nice = std.fmt.parseInt(i8, x, 10) catch 0,
            20 => s.threads = std.fmt.parseInt(u32, x, 10) catch 1,
            22 => {
                s.start = std.fmt.parseInt(u64, x, 10) catch return null;
                return s;
            },
            else => {},
        };
        return null;
    }
};

/// Where a process is among systemd's units.
const Place = struct {
    /// "/user.slice/…/app.slice/UNIT".
    folder: []const u8,
    unit: []const u8,
    /// In app.slice, not session.slice.
    app: bool,

    fn of(path: []const u8) ?Place {
        if (std.mem.find(u8, path, "/user@") == null) return null;
        for ([_][]const u8{ "/app.slice/", "/session.slice/" }, [_]bool{ true, false }) |slice, app| {
            const i = std.mem.find(u8, path, slice) orelse continue;
            const from = i + slice.len;
            const to = std.mem.findScalarPos(u8, path, from, '/') orelse path.len;
            if (to == from) return null;
            return .{ .folder = path[0..to], .unit = path[from..to], .app = app };
        }
        return null;
    }
};

/// Takes a `Sample` each second on a thread of its own, so a slow look at the disk never holds a
/// frame back.
pub const Worker = struct {
    sampler: Sampler,
    mutex: zui.os.Mutex = .{},
    /// The newest one, under `mutex`.
    front: Sample,
    back: Sample,
    /// Counts what `front` has held.
    number: u64 = 0,
    ready: zui.os.sync.Bell,
    stop: zui.os.sync.Bell,
    /// The keeper is wanted.
    nudge: zui.os.sync.Bell,
    env: ?sys.Environ = null,
    thread: ?std.Thread = null,

    pub fn init(gpa: std.mem.Allocator, options: Options) !Worker {
        return .{
            .sampler = try .init(gpa, options),
            .front = .{ .arena = .init(gpa) },
            .back = .{ .arena = .init(gpa) },
            .ready = try .open(),
            .stop = try .open(),
            .nudge = try .open(),
        };
    }

    pub fn start(w: *Worker) !void {
        w.thread = try std.Thread.spawn(.{ .stack_size = 1 << 20 }, run, .{w});
    }

    pub fn deinit(w: *Worker) void {
        w.stop.ring();
        if (w.thread) |t| t.join();
        w.sampler.deinit();
        w.front.arena.deinit();
        w.back.arena.deinit();
        w.ready.close();
        w.stop.close();
        w.nudge.close();
    }

    /// Asks for the person's password, through the desktop, to read what only root may.
    pub fn unlock(w: *Worker) void {
        w.sampler.keeper.wanted.store(true, .release);
        w.nudge.ring();
    }

    fn open(w: *Worker) void {
        if (!w.nudge.take()) return;
        const env = w.env orelse return;
        w.sampler.keeper.begin(env, @import("keeper.zig").command(w.sampler.kept.allocator()) catch return);
        w.ready.ring();
    }

    fn run(w: *Worker) void {
        // The first two looks are close together: the numbers are there sooner.
        var next = sys.monoNs();
        var gap: u64 = 400 * std.time.ns_per_ms;
        while (true) {
            const now = sys.monoNs();
            if (now < next) {
                const k = &w.sampler.keeper;
                const waits = k.pid != 0 and !k.greeted;
                var fds: [3]linux.pollfd = undefined;
                for (&fds, [_]sys.fd_t{ w.stop.fd, w.nudge.fd, if (waits) k.line else -1 }) |*f, fd| f.* = .{ .fd = fd, .events = linux.POLL.IN, .revents = 0 };
                sys.poll(&fds, next - now) catch {};
                if (fds[0].revents != 0) return;
                if (fds[1].revents != 0) w.open();
                if (fds[2].revents != 0) {
                    // The password was given, or not.
                    k.ask();
                    w.ready.ring();
                }
                continue;
            }
            w.sampler.take(&w.back, now) catch {};
            w.mutex.lock();
            std.mem.swap(Sample, &w.front, &w.back);
            w.number += 1;
            w.mutex.unlock();
            w.ready.ring();
            // After a sleep of the PC, go on from now.
            next += gap;
            gap = std.time.ns_per_s;
            if (next < now) next = now + gap;
        }
    }
};

const testing = std.testing;

/// A made-up /proc and /sys.
const Fake = struct {
    root: sys.Path,

    fn put(f: *const Fake, rel: []const u8, data: []const u8) !void {
        const p = try sys.Path.join(&.{ f.root.slice(), rel });
        try sys.makePath(p.parent().?, 0o700);
        try zui.os.private_file.replaceQuick(p.slice(), data);
    }
    fn proc(f: *const Fake, pid: u32, name: []const u8, parent: u32, ticks: u32, start: u32, group: []const u8) !void {
        var p: [80]u8 = undefined;
        var b: [400]u8 = undefined;
        try f.put(try std.fmt.bufPrint(&p, "proc/{d}/stat", .{pid}), try std.fmt.bufPrint(&b, "{d} ({s}) S {d} 1 1 0 -1 4194304 0 0 0 0 {d} 0 0 0 20 0 1 0 {d} 0 0 0", .{ pid, name, parent, ticks, start }));
        try f.put(try std.fmt.bufPrint(&p, "proc/{d}/statm", .{pid}), "9999 1280 256 1 0 1 0");
        try f.put(try std.fmt.bufPrint(&p, "proc/{d}/io", .{pid}), "rchar: 5\nread_bytes: 1000000\nwrite_bytes: 0\ncancelled_write_bytes: 0\n");
        try f.put(try std.fmt.bufPrint(&p, "proc/{d}/cgroup", .{pid}), try std.fmt.bufPrint(&b, "0::{s}\n", .{group}));
        try f.put(try std.fmt.bufPrint(&p, "proc/{d}/cmdline", .{pid}), "");
    }
    fn whole(f: *const Fake, busy: u32, disk: u32) !void {
        var b: [600]u8 = undefined;
        try f.put("proc/stat", try std.fmt.bufPrint(&b, "cpu  {d} 0 0 {d} 0 0 0 0 0 0\ncpu0 0\ncpu1 0\ncpu2 0\ncpu3 0\nintr 1 2\nbtime 1000\n", .{ busy, 1000 - busy + busy / 100 * 400 }));
        try f.put("proc/diskstats", try std.fmt.bufPrint(&b, " 259 0 disk0 1 0 {d} 0 1 0 0 0\n 259 1 disk0p1 1 0 {d} 0 1 0 0 0\n 251 0 zram0 1 0 99999 0 1 0 0 0\n", .{ disk, disk }));
    }
    fn unit(f: *const Fake, group: []const u8, usec: u64, anon: u64, bytes: u64) !void {
        var p: [300]u8 = undefined;
        var b: [300]u8 = undefined;
        try f.put(try std.fmt.bufPrint(&p, "sys/fs/cgroup{s}/cpu.stat", .{group}), try std.fmt.bufPrint(&b, "usage_usec {d}\nuser_usec 1\n", .{usec}));
        try f.put(try std.fmt.bufPrint(&p, "sys/fs/cgroup{s}/memory.stat", .{group}), try std.fmt.bufPrint(&b, "anon {d}\nfile 777\nshmem 0\ninactive_anon 5\n", .{anon}));
        try f.put(try std.fmt.bufPrint(&p, "sys/fs/cgroup{s}/io.stat", .{group}), try std.fmt.bufPrint(&b, "251:0 rbytes=99999999 wbytes=0\n259:0 rbytes={d} wbytes=0 rios=1\n", .{bytes}));
    }
};

test "each processor thread, one of them off for a while" {
    var s: Sampler = try .init(testing.allocator, .{ .folders = .{ .dirs = &.{} }, .gpu = false, .net = false });
    defer s.deinit();
    var out: Sample = .{ .arena = .init(testing.allocator) };
    defer out.arena.deinit();
    const a = out.arena.allocator();
    try s.processor("cpu  0 0 0 300 0 0 0 0 0 0\ncpu0 0 0 0 100 0 0 0 0 0 0\ncpu1 0 0 0 100 0 0 0 0 0 0\ncpu2 0 0 0 100 0 0 0 0 0 0\n", &out, a, true);
    try testing.expectEqualSlices(u8, &.{ 255, 255, 255 }, out.cores);
    out.cores = &.{};
    try s.processor("cpu  60 0 0 440 0 0 0 0 0 0\ncpu0 10 0 40 150 0 0 0 0 0 0\ncpu2 0 5 5 190 0 0 0 0 0 0\n", &out, a, false);
    try testing.expectEqualSlices(u8, &.{ 50, 255, 10 }, out.cores);

    var m: model.Model = try .init(testing.allocator);
    defer m.deinit();
    try m.take(&out);
    try testing.expectEqual(@as(f32, 50), m.core(0, 1));
    try testing.expect(std.math.isNan(m.core(1, 1)));
    // One more comes along: what is known of the others stays.
    out.cores = try a.dupe(u8, &.{ 1, 2, 3, 100 });
    try m.take(&out);
    try testing.expectEqual(@as(f32, 50), m.core(0, 1));
    try testing.expect(std.math.isNan(m.core(3, 1)));
    try testing.expectEqual(@as(f32, 100), m.core(3, 2));
    try testing.expect(std.math.isNan(m.core(4, 2)) and std.math.isNan(m.core(0, 3)) and std.math.isNan(m.core(0, 0)));
}

test "apps from their units, the rest as background work, and what a second used" {
    const f: Fake = .{ .root = try zui.os.private_file.testing_dir.make("watchtower-read") };
    defer zui.os.private_file.testing_dir.removeTree(f.root.slice()) catch {};
    const top = "/user.slice/user-1000.slice/user@1000.service";
    const notes = top ++ "/app.slice/app-org.example.Notes@1.service";
    const beta = top ++ "/app.slice/app-notes-beta-22.scope";
    const helper = top ++ "/app.slice/app-helper@autostart.service";
    const shell = top ++ "/session.slice/plasma-plasmashell.service";
    try f.put("sys/block/disk0/device/x", "");
    try f.put("sys/class/net/eth0/device/x", "");
    try f.put("applications/org.example.Notes.desktop", "[Desktop Entry]\nName=Notes\nIcon=notes\n");
    try f.put("applications/notes-beta.desktop", "[Desktop Entry]\nName=Notes (Beta)\nIcon=notes\nNoDisplay=true\n");
    try f.put("applications/helper.desktop", "[Desktop Entry]\nName=Helper\nNoDisplay=true\n");
    try f.put("proc/meminfo", "MemTotal:       16777216 kB\nMemFree: 1 kB\nMemAvailable:   12582912 kB\n");
    try f.put("proc/net/dev", "Inter-|\n face |\n  lo: 99999999 0 0 0 0 0 0 0 99999999 0\neth0: 1000000 0 0 0 0 0 0 0 0 0\n");
    try f.whole(0, 0);
    try f.proc(10, "notes", 1, 0, 100, notes);
    try f.proc(11, "a) S (b", 10, 0, 100, notes);
    try f.proc(12, "notes-beta", 1, 0, 100, beta);
    try f.proc(13, "helper", 1, 0, 100, helper);
    try f.proc(14, "plasmashell", 1, 0, 100, shell);
    try f.proc(15, "daemon", 1, 0, 100, "/system.slice/daemon.service");
    for ([_][]const u8{ notes, beta, helper, shell }) |u| try f.unit(u, 1_000_000, 1 << 30, 0);

    const folder = try sys.Path.join(&.{ f.root.slice(), "applications" });
    const proc = try sys.Path.join(&.{ f.root.slice(), "proc" });
    const sys_ = try sys.Path.join(&.{ f.root.slice(), "sys" });
    var s: Sampler = try .init(testing.allocator, .{ .proc = proc.slice(), .sys = sys_.slice(), .folders = .{ .dirs = &.{folder.slice()} }, .gpu = false, .net = false, .hold = false, .udev = "/nowhere" });
    defer s.deinit();
    var out: Sample = .{ .arena = .init(testing.allocator) };
    defer out.arena.deinit();
    const sec = std.time.ns_per_s;
    try s.take(&out, sec);
    try testing.expect(std.math.isNan(out.facts[0]));
    try testing.expectEqual(@as(f32, 4), out.facts[1]);
    try testing.expectEqual(@as(f32, 16), out.machine.installed);

    // A second later: a quarter of four threads busy, half of that by Notes.
    try f.whole(100, 20000);
    try f.proc(10, "notes", 1, 20, 100, notes);
    try f.unit(notes, 1_500_000, 1 << 30, 5_120_000);
    try f.put("proc/net/dev", "Inter-|\n face |\n  lo: 999999999 0 0 0 0 0 0 0 99999999 0\neth0: 2000000 0 0 0 0 0 0 0 500000 0\n");
    try s.take(&out, 2 * sec);
    try testing.expectEqual(@as(usize, 6), out.procs.len);
    try testing.expectApproxEqAbs(@as(f32, 10.24), out.facts[3], 0.01);
    try testing.expectApproxEqAbs(@as(f32, 1.5), out.facts[4], 0.01);
    try testing.expectApproxEqAbs(@as(f32, 1), out.fact(.down).*, 0.01);
    try testing.expectEqual(@as(usize, 3), out.apps.len);
    const back = out.apps[1];
    const app = out.apps[2];
    try testing.expectEqualStrings("Desktop", out.apps[0].name);
    try testing.expectEqualStrings("System services", back.name);
    // Two units, one app, by its shorter name.
    try testing.expectEqualStrings("Notes", app.name);
    try testing.expectEqual(@as(u32, 3), app.parts);
    try testing.expectApproxEqAbs(@as(f32, 12.5), app.v[0], 0.01);
    try testing.expectApproxEqAbs(@as(f32, 2), app.v[1], 0.001);
    try testing.expectApproxEqAbs(@as(f32, 5.12), app.v[3], 0.01);
    try testing.expectApproxEqAbs(out.facts[0], out.apps[0].v[0] + back.v[0] + app.v[0], 0.01);
    try testing.expectApproxEqAbs(@as(f32, 1), back.v[1], 0.001);
    for (out.procs) |p| {
        if (p.pid == 10) try testing.expectApproxEqAbs(@as(f32, 5), p.v[0], 0.01);
        if (p.pid == 11) try testing.expectEqualStrings("a) S (b", p.name);
        try testing.expectEqual(@as(u32, if (p.pid == 14) 0 else if (p.pid == 13 or p.pid == 15) 1 else 2), p.app);
        try testing.expectApproxEqAbs(@as(f32, 4.0 / 1024.0), p.v[1], 0.0001);
        try testing.expectEqual(@as(i64, 1001), p.started);
    }
}
