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
const recorder = @import("recorder.zig");
const past = @import("past.zig");
const Keeper = @import("keeper.zig").Keeper;
const model = @import("model.zig");
const tidy = @import("tidy.zig").tidy;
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

pub const Kind = enum {
    app,
    desktop,
    background,
    /// Not apps, only memory that is nobody's: what Linux made smaller to save room, and its own.
    squeezed,
    linux,

    /// It has no processes.
    pub fn bare(k: Kind) bool {
        return k == .squeezed or k == .linux;
    }
    /// What it is, for whoever wonders, or "".
    pub fn words(k: Kind) []const u8 {
        return switch (k) {
            .squeezed => "Made smaller by Linux, while apps don’t use it",
            .linux => "The kernel, the graphics driver, files in use",
            else => "",
        };
    }
};

/// `of`: only a part of that one's memory (`Kind.bare`), said in `words`; 0 for all others.
pub const App = struct { id: u64, name: []const u8, icon: []const u8, kind: Kind, v: Values, parts: u32, of: u64 = 0, words: []const u8 = "" };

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

/// What one disk moved in this second, MB. `name` is Linux's, "nvme0n1".
pub const Moved = struct { name: []const u8, read: f32, wrote: f32 };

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
    origin: model.Origin = .live,
    /// So many seconds went by just before it that nobody knows.
    missed: u32 = 0,
    /// What each disk moved.
    disks: []Moved = &.{},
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
    /// Where files may lie in memory.
    in_memory: []const []const u8 = &.{ "/tmp", "/dev/shm" },
    home: []const u8 = "/",
    folders: names.Folders,
    /// Its name, as `facts.desktop` gives it.
    desktop: []const u8 = "",
    gpu: bool = true,
    /// Not even look for NVIDIA's library.
    small: bool = false,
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
    /// What is kept for good: the PC's own names, and those of its people.
    kept: std.heap.ArenaAllocator,
    /// For files that may be longer than a few pages: as long as the longest so far.
    long: std.ArrayList(u8) = .empty,
    options: Options,
    cores: f32,
    page: f32,
    /// When the PC started, wall clock seconds.
    boot: i64 = 0,
    known: std.ArrayList(Known) = .empty,
    units: std.StringHashMapUnmanaged(Unit) = .empty,
    users: std.AutoHashMapUnmanaged(u32, []const u8) = .empty,
    me: u32,
    machine: Machine = .{},
    /// GB that zswap takes; what zram takes its own files say.
    squeezed_gb: f32 = 0,
    /// GB the kernel has for itself, and GB of files that can't be let go.
    kernel_gb: f32 = 0,
    files_gb: f32 = 0,
    /// GB of files that lie in memory, and GB of all shared memory that isn't squeezed: files too.
    temporary: f32 = 0,
    shared_gb: f32 = 0,
    /// GB that the background work's processes have together.
    services_gb: f32 = 0,
    /// The apps the recorder told of: who has the same name now is the same app.
    before: []const recorder.Named = &.{},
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
    /// Linux's own threads, more than there are processes: looked at only now and then. When each was
    /// last there.
    kernel: std.AutoHashMapUnmanaged(u32, u64) = .empty,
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
    const Known = struct { id: u64, name: []const u8, icon: []const u8, kind: Kind };
    const Unit = struct { app: u32, usec: u64 = 0, read: u64 = 0, wrote: u64 = 0, round: u64 };
    const Seen = struct {
        comm: [16]u8,
        name: []u8 = &.{},
        cmd: []u8 = &.{},
        words: []const u8 = "",
        user: []const u8 = "",
        group: []u8 = &.{},
        /// The unit it is in, one of `units`' keys, or "".
        unit: []const u8 = "",
        wrapper: bool = false,
        ticks: u64 = 0,
        read: u64 = 0,
        wrote: u64 = 0,
        /// Another user's.
        foreign: bool = false,
        /// Linux keeps back what it does to the disk, though it is the person's.
        closed: bool = false,
        /// Its group and its user are known.
        placed: bool = false,
        /// `Keeper` has told of it.
        told: bool = false,
        /// The last look at its memory and disk use, and what that gave.
        looked: u64 = 0,
        /// It read or wrote something then.
        moving: bool = false,
        mem: f32 = 0,
        rss: f32 = nan,
        /// GB of it that Linux moved out or made smaller.
        swap: f32 = 0,
        born: u64,
        round: u64,
    };
    const Held = struct { fd: sys.fd_t, round: u64 };
    /// Of the 1024 files a program may have open.
    const most_held = 600;
    /// A disk or a network card, whether it is a real one, and what it had moved in and out when it was
    /// last there. Each is counted for itself: one that is plugged in brings its past along.
    const Device = struct { name: []u8, number: []u8, real: bool, was: [2]u64, round: u64 };

    const desktop = 0;
    const background = 1;
    const squeezed = 2;
    const linux_own = 3;
    /// Those four are always there.
    const own = 4;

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
            .{ .id = app_bit | 3, .name = "Compressed memory", .icon = "", .kind = .squeezed },
            .{ .id = app_bit | 4, .name = "Linux and drivers", .icon = "", .kind = .linux },
        });
        return s;
    }

    pub fn deinit(s: *Sampler) void {
        s.cores_used.deinit(s.gpa);
        var it = s.procs.valueIterator();
        while (it.next()) |p| {
            s.gpa.free(p.name);
            s.gpa.free(p.cmd);
            s.gpa.free(p.group);
        }
        s.procs.deinit(s.gpa);
        var held = s.stats.valueIterator();
        while (held.next()) |h| sys.close(h.fd);
        s.stats.deinit(s.gpa);
        s.kernel.deinit(s.gpa);
        s.users.deinit(s.gpa);
        s.talkers.deinit(s.gpa);
        s.sockets.deinit();
        s.keeper.deinit();
        var folders = s.units.keyIterator();
        while (folders.next()) |k| s.gpa.free(k.*);
        s.units.deinit(s.gpa);
        for (s.known.items[own..]) |k| s.forget(k);
        s.known.deinit(s.gpa);
        for ([_]*std.ArrayList(Device){ &s.disks, &s.links }) |l| {
            for (l.items) |d| s.drop(d);
            l.deinit(s.gpa);
        }
        s.long.deinit(s.gpa);
        if (s.gpu) |*g| g.deinit();
        s.kept.deinit();
    }

    /// Reads everything into `out`, whose arena is emptied first. The first call only gives
    /// memory: how much was used in a second takes two looks. An error: Linux had no memory or no file
    /// handles to spare just now, and `out` is of no use.
    pub fn take(s: *Sampler, out: *Sample, now: u64) Error!void {
        _ = out.arena.reset(.retain_capacity);
        out.* = .{ .arena = out.arena };
        const a = out.arena.allocator();
        s.round += 1;
        const first = s.last_ns == 0;
        const secs = s.gapTo(now);
        // It reads its part while this reads the rest.
        s.keeper.ask();
        // Files here say how long they are only by ending.
        var buf: [32 << 10]u8 = undefined;
        if (first) {
            s.machine = try facts.machine(s.options.roots(), s.kept.allocator(), &s.long, s.gpa);
            s.machine.desktop = s.options.desktop;
            s.findHeat();
            // A first look that fails is made again.
            if (s.options.gpu and s.gpu == null) s.gpu = Gpu.init(s.options.proc, s.options.sys, s.options.small);
        }
        if (s.round % 10 == 1) try s.surroundings();
        out.wall = @intCast(sys.wallNs() / std.time.ns_per_s);
        try s.pc(out, a, &buf, first, secs);
        out.fact(.clock).* = facts.clock(s.options.roots(), s.machine.threads);
        for ([_][]const u8{ "cpu", "memory", "io" }, [_]Fact{ .stall_cpu, .stall_mem, .stall_io }, &out.pressure) |what, f, *p| {
            p.* = facts.pressure(s.options.roots(), what);
            out.fact(f).* = p.some[0];
        }

        s.fresh = try s.keeper.answer(80 * std.time.ns_per_ms);
        if (s.fresh) {
            s.told_secs = if (s.told_at == 0) 0 else @as(f32, @floatFromInt(now -| s.told_at)) / std.time.ns_per_s;
            s.told_at = now;
            out.fact(.cpu_watts).* = s.keeper.watts;
        } else if (s.keeper.pid == 0) s.told_at = 0;
        try s.processes(out, a, &buf, first, secs);
        try s.internet(out, a, first, secs);
        try s.apps(out, a, &buf, first, secs, .processes);
        out.machine = s.machine;
        s.last_ns = now;
    }

    /// The same with only what `recorder.zig` keeps: the whole PC, and the apps' processor and memory.
    /// Which apps there are the folders of their units say, not their processes: those are only asked
    /// for the memory of the background work, now and then. What else an app has is of no use.
    pub fn brief(s: *Sampler, out: *Sample, now: u64) Error!void {
        _ = out.arena.reset(.retain_capacity);
        out.* = .{ .arena = out.arena };
        const a = out.arena.allocator();
        s.round += 1;
        const first = s.last_ns == 0;
        const secs = s.gapTo(now);
        var buf: [32 << 10]u8 = undefined;
        if (first) {
            s.findHeat();
            if (s.options.gpu) s.gpu = Gpu.init(s.options.proc, s.options.sys, s.options.small);
        }
        out.wall = @intCast(sys.wallNs() / std.time.ns_per_s);
        try s.pc(out, a, &buf, first, secs);
        try s.unitsThere(&buf);
        if (s.round % 15 == 1) s.askServices(&buf);
        try s.apps(out, a, &buf, first, secs, .units);
        s.last_ns = now;
    }

    fn gapTo(s: *const Sampler, now: u64) f32 {
        return if (s.last_ns == 0) 1 else @max(0.05, @as(f32, @floatFromInt(now -| s.last_ns)) / std.time.ns_per_s);
    }

    /// The whole PC's processor, memory, disks, network, heat and graphics card.
    fn pc(s: *Sampler, out: *Sample, a: std.mem.Allocator, buf: []u8, first: bool, secs: f32) error{OutOfMemory}!void {
        if (try s.whole("{s}/stat", .{s.options.proc})) |t| try s.processor(t, out, a, first);
        if (slurp(buf, "{s}/meminfo", .{s.options.proc})) |t| {
            const all = field(t, "MemTotal:");
            if (all > 0) s.machine.memory = gbOf(all);
            if (s.machine.installed == 0) s.machine.installed = installed(s.machine.memory);
            s.machine.swap = gbOf(field(t, "SwapTotal:"));
            out.fact(.mem).* = gbOf(all -| field(t, "MemAvailable:"));
            out.fact(.swap).* = gbOf(field(t, "SwapTotal:") -| field(t, "SwapFree:"));
            s.squeezed_gb = gbOf(field(t, "Zswap:"));
            s.kernel_gb = gbOf(field(t, "SUnreclaim:") +| field(t, "KernelStack:") +| field(t, "PageTables:") +| field(t, "VmallocUsed:") +| field(t, "Percpu:"));
            const could = field(t, "MemFree:") +| field(t, "Buffers:") +| (field(t, "Cached:") -| field(t, "Shmem:")) +| field(t, "SReclaimable:");
            s.shared_gb = gbOf(field(t, "Shmem:"));
            s.files_gb = gbOf(could -| field(t, "MemAvailable:"));
        }
        if (try s.whole("{s}/diskstats", .{s.options.proc})) |t| {
            const each = try s.diskMoves(t, a, secs);
            if (!first) {
                out.disks = each;
                out.fact(.read).* = 0;
                out.fact(.disk).* = 0;
                for (each) |d| {
                    out.fact(.read).* += d.read;
                    out.fact(.disk).* += d.read + d.wrote;
                }
            }
        }
        if (try s.whole("{s}/net/dev", .{s.options.proc})) |t| {
            const n = try s.netTotal(t);
            if (!first) {
                out.fact(.down).* = rate(n[0], secs);
                out.fact(.net).* = out.fact(.down).* + rate(n[1], secs);
            }
        }
        if (s.heat) |*p| if (facts.number(i32, "{s}", .{p.slice()})) |v| {
            out.fact(.heat).* = facts.degrees(v);
        };
        if (s.gpu) |*g| {
            g.step(a);
            out.gpu_shares = g.has_shares and !std.math.isNan(g.load);
            out.fact(.gpu).* = g.load;
            out.fact(.vram).* = g.vram;
            out.fact(.gpu_heat).* = g.heat;
            out.fact(.watts).* = g.watts;
            out.fact(.decode).* = g.decode;
            out.fact(.encode).* = g.encode;
            s.machine.gpu = g.name;
            s.machine.vram = g.vram_all;
        }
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
            m.link = if (link.len == 0) "" else try s.kept.allocator().dupe(u8, link);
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
            if (std.mem.cutPrefix(u8, l, "btime ")) |b| s.boot = std.fmt.parseInt(u40, b, 10) catch 0;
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
            all +|= v;
            if (i == 3 or i == 4) idle +|= v;
        }
        return .{ all - idle, all };
    }

    /// What each of the disks that are things, not made of others, moved in the `secs` since the last
    /// look. The names in `a`.
    fn diskMoves(s: *Sampler, t: []const u8, a: std.mem.Allocator, secs: f32) error{OutOfMemory}![]Moved {
        var out: std.ArrayList(Moved) = .empty;
        var lines = std.mem.splitScalar(u8, t, '\n');
        while (lines.next()) |l| {
            var w = std.mem.tokenizeScalar(u8, l, ' ');
            const major = w.next() orelse continue;
            const minor = w.next() orelse continue;
            const name = w.next() orelse continue;
            var number: [48]u8 = undefined;
            var f: [7]u64 = @splat(0);
            for (&f) |*v| v.* = std.fmt.parseInt(u64, w.next() orelse break, 10) catch 0;
            const mm = std.fmt.bufPrint(&number, "{s}:{s}", .{ major, minor }) catch continue;
            const n = try s.device(&s.disks, "block", name, mm, .{ f[2] *| 512, f[6] *| 512 }) orelse continue;
            try out.append(a, .{ .name = try a.dupe(u8, name), .read = rate(n[0], secs), .wrote = rate(n[1], secs) });
        }
        s.unplugged(&s.disks);
        return out.items;
    }

    /// Bytes that came in and went out since the last look, through all cards.
    fn netTotal(s: *Sampler, t: []const u8) error{OutOfMemory}![2]u64 {
        var sum: [2]u64 = .{ 0, 0 };
        var lines = std.mem.splitScalar(u8, t, '\n');
        while (lines.next()) |l| {
            const name, const rest = std.mem.cutScalar(u8, l, ':') orelse continue;
            var w = std.mem.tokenizeScalar(u8, rest, ' ');
            var f: [9]u64 = @splat(0);
            for (&f) |*v| v.* = std.fmt.parseInt(u64, w.next() orelse break, 10) catch 0;
            const n = try s.device(&s.links, "class/net", std.mem.trim(u8, name, " "), "", .{ f[0], f[8] }) orelse continue;
            for (&sum, n) |*x, v| x.* +|= v;
        }
        s.unplugged(&s.links);
        return sum;
    }

    /// What `name` moved since the last look, nothing in the first one; `now` is all it has moved. Null
    /// for what is no thing: a real disk or card has a "device" in /sys; a partition, a bridge or a
    /// tunnel hasn't.
    fn device(s: *Sampler, list: *std.ArrayList(Device), class: []const u8, name: []const u8, number: []const u8, now: [2]u64) error{OutOfMemory}!?[2]u64 {
        const d = for (list.items) |*d| {
            if (std.mem.eql(u8, d.name, name) and std.mem.eql(u8, d.number, number)) break d;
        } else blk: {
            const real = if (sys.Path.join(&.{ s.options.sys, class, name, "device" })) |p| (if (sys.stat(p.z(), true)) |_| true else |_| false) else |_| false;
            try list.ensureUnusedCapacity(s.gpa, 1);
            const kept = try s.gpa.dupe(u8, name);
            errdefer s.gpa.free(kept);
            const new = list.addOneAssumeCapacity();
            errdefer list.items.len -= 1;
            new.* = .{ .name = kept, .number = try s.gpa.dupe(u8, number), .real = real, .was = now, .round = s.round };
            break :blk new;
        };
        defer {
            d.was = now;
            d.round = s.round;
        }
        return if (d.real) .{ now[0] -| d.was[0], now[1] -| d.was[1] } else null;
    }
    /// Those that are gone.
    fn unplugged(s: *Sampler, list: *std.ArrayList(Device)) void {
        var n: usize = 0;
        while (n < list.items.len) if (list.items[n].round != s.round) s.drop(list.orderedRemove(n)) else {
            n += 1;
        };
    }
    fn drop(s: *Sampler, d: Device) void {
        s.gpa.free(d.name);
        s.gpa.free(d.number);
    }

    /// A file whole, however long; good until the next one.
    fn whole(s: *Sampler, comptime fmt: []const u8, args: anytype) error{OutOfMemory}!?[]u8 {
        return facts.whole(&s.long, s.gpa, fmt, args);
    }

    /// The processor's sensor, and the most it may show.
    fn findHeat(s: *Sampler) void {
        var buf: [64]u8 = undefined;
        for (0..24) |i| {
            const name = slurp(&buf, "{s}/class/hwmon/hwmon{d}/name", .{ s.options.sys, i }) orelse continue;
            for ([_][]const u8{ "coretemp", "k10temp", "zenpower", "cpu_thermal" }) |want| {
                if (!std.mem.eql(u8, std.mem.trim(u8, name, " \n"), want)) continue;
                var p: [128]u8 = undefined;
                const at = std.fmt.bufPrint(&p, "{s}/class/hwmon/hwmon{d}/temp1_input", .{ s.options.sys, i }) catch return;
                s.heat = sys.Path.from(at) catch return;
                s.machine.heat_most = facts.heatMost(at[0 .. at.len - "_input".len]);
                return;
            }
        }
    }

    fn processes(s: *Sampler, out: *Sample, a: std.mem.Allocator, buf: []u8, first: bool, secs: f32) Error!void {
        var list: std.ArrayList(Proc) = .empty;
        try list.ensureTotalCapacity(a, s.procs.count() + 32);
        const root = sys.Path.from(s.options.proc) catch return;
        const dir = sys.open(root.z(), .{ .DIRECTORY = true, .CLOEXEC = true }, 0) catch return if (short()) error.NoFiles else {};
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
                    .group = try a.dupe(u8, p.seen.group),
                    .started = s.boot + @as(i64, @intCast(p.st.start / hz)),
                    .state = p.state,
                    .nice = p.st.nice,
                    .foreign = p.seen.foreign or p.seen.closed,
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
            s.gpa.free(p.group);
        }
        gone.clearRetainingCapacity();
        var threads = s.kernel.iterator();
        while (threads.next()) |e| if (e.value_ptr.* != s.round) try gone.append(a, e.key_ptr.*);
        for (gone.items) |pid| _ = s.kernel.remove(@intCast(pid));
        tidy(&s.stats, std.hash_map.AutoContext(u32){});
        tidy(&s.procs, std.hash_map.AutoContext(u64){});
        tidy(&s.kernel, std.hash_map.AutoContext(u32){});
    }

    const One = struct { id: u64, st: Stat, state: model.State, seen: *const Seen, v: Values, extra: Extra };

    fn process(s: *Sampler, pid: u32, buf: []u8, first: bool, secs: f32) Error!?One {
        const proc = s.options.proc;
        if (s.kernel.getPtr(pid)) |round| {
            round.* = s.round;
            if ((s.round + pid) % 16 != 0) return null;
            _ = s.kernel.remove(pid);
        }
        var st = Stat.parse(try s.statOf(pid, buf) orelse return null) orelse return null;
        if (st.kernel) try s.kernel.put(s.gpa, pid, s.round);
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
            s.gpa.free(p.name);
            s.gpa.free(p.cmd);
            s.gpa.free(p.group);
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
        if (new or s.round - p.born < 5 or !p.placed) {
            p.placed = true;
            if (slurp(buf, "{s}/{d}/cgroup", .{ proc, pid })) |t| {
                const path = groupOf(t);
                if (!std.mem.eql(u8, path, p.group)) {
                    const group = try s.gpa.dupe(u8, path);
                    s.gpa.free(p.group);
                    p.group = group;
                }
                p.unit = try s.unitOf(path, buf[t.len..]);
            } else if (short()) p.placed = false;
            if (slurp(buf, "{s}/{d}/status", .{ proc, pid })) |t| {
                const uid: u32 = @truncate(field(t, "Uid:"));
                p.user = try s.userOf(uid);
                // One that started as root and became the person's: ask again.
                if (p.foreign and uid == s.me) p.closed = false;
                p.foreign = uid != s.me;
            } else if (short()) p.placed = false;
        }

        var v: Values = @splat(0);
        // All of what a process did that wasn't there a second ago is new; at the first look it isn't.
        const count = !first and (!new or st.start / hz + 3 > s.upNow());
        if (count) v[@backingInt(Part.cpu)] = @min(100, @as(f32, @floatFromInt(st.ticks -| p.ticks)) / hz / secs / s.cores * 100);
        // One that did nothing needs its memory and files looked at only now and then: most don't. One can
        // write a lot in less processor time than Linux counts, so not one that did just now.
        const idle = st.ticks == p.ticks and !new and !p.moving and (s.round + pid) % 5 != 0;
        // It changes slowly.
        if (new or (s.round + pid) % 5 == 0) if (slurp(buf, "{s}/{d}/status", .{ proc, pid })) |t| {
            p.swap = gbOf(field(t, "VmSwap:"));
        };
        p.ticks = st.ticks;
        v[@backingInt(Part.threads)] = @floatFromInt(st.threads);
        var extra: Extra = .{};
        if (!idle) {
            if (slurp(buf, "{s}/{d}/statm", .{ proc, pid })) |t| p.mem, p.rss = s.memoryOf(t);
            p.moving = false;
            if (!p.foreign and !p.closed) {
                if (slurp(buf, "{s}/{d}/io", .{ proc, pid })) |t| {
                    const got = field(t, "read_bytes:");
                    const put = field(t, "write_bytes:") -| field(t, "cancelled_write_bytes:");
                    if (count) {
                        // The seconds it wasn't looked at are in it too.
                        const since = secs * @as(f32, @floatFromInt(if (new) 1 else s.round - p.looked));
                        v[@backingInt(Part.read)] = rate(got -| p.read, since);
                        v[@backingInt(Part.disk)] = v[@backingInt(Part.read)] + rate(put -| p.wrote, since);
                    }
                    p.moving = got > p.read or put > p.wrote;
                    p.read = @max(got, p.read);
                    p.wrote = @max(put, p.wrote);
                    p.looked = s.round;
                } else if (sys.last == .ACCES or sys.last == .PERM) {
                    p.closed = true;
                }
            }
            if (new) p.looked = s.round;
        }
        const foreign = p.foreign or p.closed;
        if (foreign) {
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
        // Nobody has more than there is.
        const most = if (s.machine.memory > 0) s.machine.memory else std.math.inf(f32);
        v[@backingInt(Part.mem)] = @min(most, p.mem);
        extra.rss = if (std.math.isNan(p.rss)) nan else @min(most, p.rss);
        if (s.extras.load(.monotonic)) s.more(pid, buf, foreign, &extra);
        // Asleep just now, but it did something in this second.
        const state: model.State = switch (st.state) {
            'R' => .running,
            'D' => .waiting,
            'T', 't' => .stopped,
            else => if (v[@backingInt(Part.cpu)] >= 0.1) .running else .sleeping,
        };
        return .{ .id = id, .st = st, .state = state, .seen = p, .v = v, .extra = extra };
    }

    /// GB that a process has for itself, and all it has in memory, of its statm file.
    fn memoryOf(s: *const Sampler, t: []const u8) [2]f32 {
        var w = std.mem.tokenizeAny(u8, t, " \n");
        _ = w.next();
        const resident = std.fmt.parseInt(u64, w.next() orelse "0", 10) catch 0;
        const shared = std.fmt.parseInt(u64, w.next() orelse "0", 10) catch 0;
        return .{ @floatCast(@as(f64, @floatFromInt(resident -| shared)) * s.page / gib), @floatCast(@as(f64, @floatFromInt(resident)) * s.page / gib) };
    }

    /// Finds the units of all who are logged in, by their folders.
    fn unitsThere(s: *Sampler, buf: []u8) Error!void {
        const root = "{s}/fs/cgroup{s}";
        var path: [1024]u8 = undefined;
        var users = facts.Folder.at(std.fmt.bufPrint(&path, root, .{ s.options.sys, "/user.slice" }) catch return) orelse return if (short()) error.NoFiles else {};
        defer users.close();
        while (users.next()) |user| {
            const uid = std.mem.cutSuffix(u8, std.mem.cutPrefix(u8, user, "user-") orelse continue, ".slice") orelse continue;
            for ([_][]const u8{ "app", "session" }) |which| {
                var cg: [512]u8 = undefined;
                const slice = std.fmt.bufPrint(&cg, "/user.slice/{s}/user@{s}.service/{s}.slice/", .{ user, uid, which }) catch continue;
                var units = facts.Folder.at(std.fmt.bufPrint(&path, root, .{ s.options.sys, slice }) catch continue) orelse {
                    if (short()) return error.NoFiles;
                    continue;
                };
                defer units.close();
                while (units.next()) |unit| {
                    const is_unit = for ([_][]const u8{ ".service", ".scope", ".slice" }) |end| {
                        if (std.mem.endsWith(u8, unit, end)) break true;
                    } else false;
                    if (!is_unit or slice.len + unit.len > cg.len) continue;
                    @memcpy(cg[slice.len..][0..unit.len], unit);
                    _ = try s.unitOf(cg[0 .. slice.len + unit.len], buf);
                }
            }
        }
    }

    /// Adds up what the background work's processes have in memory, as `apps` does.
    fn askServices(s: *Sampler, buf: []u8) void {
        var gb: f32 = 0;
        var dir = facts.Folder.at(s.options.proc) orelse return;
        defer dir.close();
        while (dir.next()) |name| {
            const pid = std.fmt.parseInt(u32, name, 10) catch continue;
            // Linux's own threads have nothing.
            const own_gb = s.memoryOf(slurp(buf, "{s}/{d}/statm", .{ s.options.proc, pid }) orelse continue)[0];
            if (own_gb == 0) continue;
            const place = Place.of(groupOf(slurp(buf, "{s}/{d}/cgroup", .{ s.options.proc, pid }) orelse continue));
            if (place) |x| if (s.units.get(x.folder)) |u| if (u.app != background) continue;
            gb += if (s.machine.memory > 0) @min(s.machine.memory, own_gb) else own_gb;
        }
        s.services_gb = gb;
    }

    /// A process's stat file. One held open only ever tells of the process it was opened for.
    fn statOf(s: *Sampler, pid: u32, buf: []u8) Error!?[]u8 {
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
        const fd = sys.open(p, .{ .CLOEXEC = true }, 0) catch return if (short()) error.NoFiles else null;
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
    fn userOf(s: *Sampler, uid: u32) error{OutOfMemory}![]const u8 {
        if (s.users.get(uid)) |u| return u;
        const a = s.kept.allocator();
        const name = blk: {
            const t = try s.whole("/etc/passwd", .{}) orelse if (short()) return "" else break :blk try a.print("{d}", .{uid});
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
        const key = try s.gpa.dupe(u8, place.folder);
        errdefer s.gpa.free(key);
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
        if (opened and ids.len > 0 and ids[ids.len - 1].len > 0) {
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
            if (!alike(k.name, k.icon, name, icon)) continue;
            if (name.len < k.name.len) {
                // The shorter name is the app's.
                const shorter = try s.gpa.dupe(u8, name);
                s.gpa.free(k.name);
                s.known.items[i].name = shorter;
            }
            return @intCast(i);
        }
        // The place of one that is closed, or a new one.
        const at = for (s.known.items[own..], own..) |_, i| {
            var units = s.units.valueIterator();
            while (units.next()) |u| {
                if (u.app == i) break;
            } else break i;
        } else s.known.items.len;
        const named = try s.gpa.dupe(u8, name);
        errdefer s.gpa.free(named);
        const pictured = try s.gpa.dupe(u8, icon);
        errdefer s.gpa.free(pictured);
        const k: Known = .{ .id = s.idBefore(name, icon) orelse (app_bit | std.hash.Wyhash.hash(0, name)), .name = named, .icon = pictured, .kind = .app };
        if (at == s.known.items.len) try s.known.append(s.gpa, k) else {
            s.forget(s.known.items[at]);
            s.known.items[at] = k;
        }
        return @intCast(at);
    }
    /// Before the first look: who the recorder saw.
    fn remember(s: *Sampler, all: []const recorder.Named) error{OutOfMemory}!void {
        const a = s.kept.allocator();
        const list = try a.dupe(recorder.Named, all);
        for (list) |*n| {
            n.name = try a.dupe(u8, n.name);
            n.icon = try a.dupe(u8, n.icon);
        }
        s.before = list;
    }
    /// The id that this app has in the recorder. It is the hash of the first name it was seen with there,
    /// which may have been another of its names.
    fn idBefore(s: *const Sampler, name: []const u8, icon: []const u8) ?u64 {
        for ([_]bool{ true, false }) |same| for (s.before) |*n| {
            if (n.kind != .app) continue;
            if (if (same) !std.mem.eql(u8, n.name, name) else !alike(n.name, n.icon, name, icon)) continue;
            // Never one that another app has.
            for (s.known.items) |k| {
                if (k.id == n.id) break;
            } else return n.id;
        };
        return null;
    }
    /// The same picture, and one name goes on where the other ends.
    fn alike(a: []const u8, a_icon: []const u8, b: []const u8, b_icon: []const u8) bool {
        return a_icon.len > 0 and std.mem.eql(u8, a_icon, b_icon) and (std.ascii.startsWithIgnoreCase(a, b) or std.ascii.startsWithIgnoreCase(b, a));
    }
    fn forget(s: *Sampler, k: Known) void {
        s.gpa.free(k.name);
        s.gpa.free(k.icon);
    }

    /// `from`: what says which apps there are.
    fn apps(s: *Sampler, out: *Sample, a: std.mem.Allocator, buf: []u8, first: bool, secs: f32, from: enum { processes, units }) error{OutOfMemory}!void {
        const list = try a.alloc(App, s.known.items.len);
        for (list, s.known.items) |*l, k| l.* = .{ .id = k.id, .name = k.name, .icon = k.icon, .kind = k.kind, .v = @splat(0), .parts = 0 };
        const m = struct {
            const cpu = @backingInt(Part.cpu);
            const mem = @backingInt(Part.mem);
            const disk = @backingInt(Part.disk);
            const read = @backingInt(Part.read);
        };
        if (from == .processes) s.services_gb = 0;
        for (out.procs) |p| {
            list[p.app].parts += 1;
            // What the units don't tell.
            for ([_]Part{ .gpu, .net, .down, .threads }) |k| list[p.app].v[@backingInt(k)] += zero(p.v[@backingInt(k)]);
            // The services' memory is what theirs add up to: what is left is no service's.
            if (p.app == background) s.services_gb += zero(p.v[m.mem]);
        }
        const swapped = try a.alloc(f32, list.len);
        @memset(swapped, 0);
        // Asked of the processes: a unit's own number has the files it left in /tmp in it.
        var seen = s.procs.valueIterator();
        while (seen.next()) |p| if (p.round == s.round) {
            swapped[if (s.units.get(p.unit)) |u| u.app else background] += p.swap;
        };
        if (s.round % 5 == 1) {
            s.temporary = 0;
            for (s.options.in_memory) |p| s.temporary += facts.inMemory(p);
        }
        var gone: std.ArrayList([]const u8) = .empty;
        var it = s.units.iterator();
        while (it.next()) |e| {
            const u = e.value_ptr;
            const cg = e.key_ptr.*;
            const new = u.usec == 0;
            if (from == .units) {
                if (u.round != s.round) try gone.append(a, cg);
                if (u.round != s.round or u.app == background) continue;
                // One whose processes have all ended may still have its folder.
                const events = slurp(buf, "{s}/fs/cgroup{s}/cgroup.events", .{ s.options.sys, cg }) orelse continue;
                if (field(events, "populated ") == 0) continue;
                list[u.app].parts += 1;
            }
            const t = slurp(buf, "{s}/fs/cgroup{s}/cpu.stat", .{ s.options.sys, cg }) orelse {
                if (!short()) try gone.append(a, cg);
                continue;
            };
            if (u.app == background) continue; // it gets what is left
            const l = &list[u.app];
            const usec = field(t, "usage_usec ");
            const used = 100 * @as(f32, @floatFromInt(usec -| u.usec)) / 1e6 / secs / s.cores;
            // One that is new here but used more than there is, isn't new.
            if (!first and !(new and used > 100)) l.v[m.cpu] += used;
            u.usec = usec;
            if (slurp(buf, "{s}/fs/cgroup{s}/memory.stat", .{ s.options.sys, cg })) |w|
                l.v[m.mem] += @floatCast(@as(f64, @floatFromInt(field(w, "anon ") +| field(w, "shmem "))) / gib);
            if (from == .units) continue;
            if (slurp(buf, "{s}/fs/cgroup{s}/io.stat", .{ s.options.sys, cg })) |w| {
                const n = s.unitBytes(w);
                if (!first and !(new and u.read | u.wrote == 0 and n[0] +| n[1] > 1 << 30)) {
                    const got = rate(n[0] -| u.read, secs);
                    l.v[m.read] += got;
                    l.v[m.disk] += got + rate(n[1] -| u.wrote, secs);
                }
                u.read = @max(n[0], u.read);
                u.wrote = @max(n[1], u.wrote);
            }
        }
        // Their processes went with them.
        var left = s.procs.valueIterator();
        while (left.next()) |p| for (gone.items) |g| if (p.unit.ptr == g.ptr) {
            p.unit = "";
        };
        for (gone.items) |g| if (s.units.fetchRemove(g)) |u| s.gpa.free(u.key);
        tidy(&s.units, std.hash_map.StringContext{});

        // The rest: Linux itself, its services, and what is too small for a name.
        const back = &list[background];
        const Pair = struct { Part, Fact };
        const wholes = [_]Pair{ .{ .cpu, .cpu }, .{ .mem, .mem }, .{ .disk, .disk }, .{ .read, .read }, .{ .net, .net }, .{ .down, .down } };
        for (wholes) |w| back.v[@backingInt(w[0])] = zero(out.fact(w[1]).*);
        for (list) |*l| {
            for (&l.v) |*v| v.* = @min(v.*, 60000);
            for ([_]Part{ .cpu, .gpu }) |k| l.v[@backingInt(k)] = @min(100, l.v[@backingInt(k)]);
            if (s.machine.memory > 0) l.v[m.mem] = @min(s.machine.memory, l.v[m.mem]);
            if (l.kind == .background or l.kind.bare()) continue;
            for (wholes) |w| {
                const k = @backingInt(w[0]);
                back.v[k] = @max(0, back.v[k] - l.v[k]);
            }
        }
        const left_over = back.v[m.mem];
        back.v[m.mem] = @min(s.services_gb, left_over);
        list[squeezed].v[m.mem] = @min(s.squeezedGb(), left_over - back.v[m.mem]);
        list[linux_own].v[m.mem] = left_over - back.v[m.mem] - list[squeezed].v[m.mem];
        const kids = try s.within(a, list, swapped, zero(out.fact(.swap).*));
        // Apps that are closed have nothing to say.
        var n: u32 = 0;
        const place = try a.alloc(u32, list.len);
        for (list, place) |l, *p| {
            p.* = n;
            if (l.parts == 0 and l.kind == .app) continue;
            if (l.kind.bare() and l.v[m.mem] == 0) continue;
            list[n] = l;
            // The names here may change with the next look.
            list[n].name = try a.dupe(u8, l.name);
            list[n].icon = try a.dupe(u8, l.icon);
            n += 1;
        }
        for (out.procs) |*p| p.app = place[p.app];
        out.apps = try std.mem.concat(a, App, &.{ list[0..n], kids });
    }

    /// What is in the memory that is no app's: whose it was before Linux made it smaller, and what
    /// Linux has it for. Each adds up to the whole.
    fn within(s: *const Sampler, a: std.mem.Allocator, list: []const App, swapped: []const f32, all: f32) error{OutOfMemory}![]App {
        var kids: std.ArrayList(App) = .empty;
        const mem = @backingInt(Part.mem);
        // Not worth a row.
        const least = 0.005;
        const small = &list[squeezed];
        var left = small.v[mem];
        if (left > 0 and all > 0) {
            // Linux says how much it was before; what it takes now, only of all together.
            const now = left / all;
            for (list, swapped) |*l, was| {
                const v = @min(left, was * now);
                if (v < least) continue;
                left -= v;
                try kids.append(a, part(small, l.id, try a.dupe(u8, l.name), "Its squeezed part", v));
            }
            const files = @min(left, @max(0, s.temporary - s.shared_gb) * now);
            if (files >= least) {
                left -= files;
                try kids.append(a, part(small, 1, "Files in /tmp", "Stay until the PC restarts", files));
            }
            if (kids.items.len > 0 and left >= least) try kids.append(a, part(small, 2, "Others", "Small ones, and what has closed", left));
        }
        const linux_ = &list[linux_own];
        left = linux_.v[mem];
        const kernel = @min(left, s.kernel_gb);
        const files = @min(left - kernel, s.files_gb);
        if (kernel >= least) {
            for ([_][]const u8{ "Kernel", "Files in use", "Drivers and others" }, [_][]const u8{ "Linux’s own", "Must stay in memory", "Mostly graphics" }, [_]f32{ kernel, files, left - kernel - files }, 3..) |name, words, v, i| {
                if (v >= least) try kids.append(a, part(linux_, i, name, words, v));
            }
        }
        return kids.items;
    }
    fn part(of: *const App, id: u64, name: []const u8, words: []const u8, gb: f32) App {
        var v: Values = @splat(0);
        v[@backingInt(Part.mem)] = gb;
        return .{ .id = app_bit | std.hash.Wyhash.hash(of.id, std.mem.asBytes(&id)), .name = name, .icon = "", .kind = of.kind, .v = v, .parts = 0, .of = of.id, .words = words };
    }

    /// GB that the memory which Linux made smaller still takes.
    fn squeezedGb(s: *const Sampler) f32 {
        var gb = s.squeezed_gb;
        var buf: [256]u8 = undefined;
        for (s.disks.items) |d| {
            if (!std.mem.startsWith(u8, d.name, "zram")) continue;
            var w = std.mem.tokenizeAny(u8, slurp(&buf, "{s}/block/{s}/mm_stat", .{ s.options.sys, d.name }) orelse continue, " \n");
            // Its size before, and after; then all it takes.
            _ = w.next();
            _ = w.next();
            gb += @floatCast(@as(f64, @floatFromInt(std.fmt.parseInt(u64, w.next() orelse "0", 10) catch 0)) / gib);
        }
        return gb;
    }

    /// What a unit read and wrote on real disks (memory that Linux squeezes counts as one too).
    fn unitBytes(s: *const Sampler, t: []const u8) [2]u64 {
        var sum: [2]u64 = .{ 0, 0 };
        var lines = std.mem.splitScalar(u8, t, '\n');
        while (lines.next()) |l| {
            const number, const rest = std.mem.cutScalar(u8, l, ' ') orelse continue;
            for (s.disks.items) |d| {
                if (!d.real or !std.mem.eql(u8, d.number, number)) continue;
                sum[0] +|= field(rest, "rbytes=");
                sum[1] +|= field(rest, "wbytes=");
            }
        }
        return sum;
    }
};

/// Marks an app's id: a process's never has it.
pub const app_bit: u64 = 1 << 63;
/// USER_HZ: what /proc counts time in, on every PC.
const hz = 100;

/// MB a second. More than a million is no PC's: a counter that was put back, or lies.
fn rate(bytes: u64, secs: f32) f32 {
    const v: f32 = @floatCast(@as(f64, @floatFromInt(bytes)) / mb / secs);
    return if (v < 1e6) v else 0;
}

const Error = error{ OutOfMemory, NoFiles };

/// Whether the last call failed because Linux had nothing to spare, and not because there is nothing.
fn short() bool {
    return switch (sys.last) {
        .MFILE, .NFILE, .NOMEM => true,
        else => false,
    };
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
            14, 15 => s.ticks +|= std.fmt.parseInt(u64, x, 10) catch 0,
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
    /// Nobody has taken `front` yet, under `mutex`.
    waits: bool = false,
    /// What was recorded before the window opened, up to and with its first look; under `mutex`, for the
    /// window to take before anything else.
    past: ?model.Model = null,
    /// A recorder is there, of an earlier Watchtower.
    outdated: std.atomic.Value(bool) = .init(false),
    ready: zui.os.sync.Bell,
    stop: zui.os.sync.Bell,
    /// The keeper is wanted.
    nudge: zui.os.sync.Bell,
    env: ?sys.Environ = null,
    thread: ?std.Thread = null,

    /// The second look comes so long after the first: the numbers are there sooner.
    pub const soon = 400 * std.time.ns_per_ms;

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
        if (w.past) |*p| p.deinit();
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

    /// What the recorder has, if there is one.
    fn before(w: *Worker) ?past.Past {
        const gpa = w.sampler.gpa;
        const bytes = switch (past.ask(gpa, w.env orelse return null)) {
            .all => |b| b,
            .older => {
                w.outdated.store(true, .release);
                w.ready.ring();
                return null;
            },
            .none => return null,
        };
        defer gpa.free(bytes);
        return past.Past.from(gpa, bytes, recorder.Beat.clock()) catch null;
    }

    fn run(w: *Worker) void {
        var had = w.before();
        defer if (had) |*p| p.deinit();
        if (had) |*p| w.sampler.remember(p.names) catch {};
        // Seconds are only counted where there are some from before: the picture goes on in step with them.
        var beat: ?recorder.Beat = null;
        var next = sys.monoNs();
        var gap: u64 = soon;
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
            const time = recorder.Beat.clock();
            // One that isn't whole is thrown away: what is shown stands still until Linux can tell again.
            if (w.sampler.take(&w.back, now)) |_| {
                const joined = if (had) |*p| p.join(&w.back, time) catch null else null;
                had = null;
                w.mutex.lock();
                if (joined) |j| {
                    w.past = j.model;
                    beat = .{ .last = j.due - std.time.ns_per_s };
                    gap = j.due - time;
                } else {
                    if (beat) |*b| {
                        w.back.missed = b.step(time);
                        // One that nobody took is one that nobody saw.
                        if (w.waits) w.back.missed +|= w.front.missed +| 1;
                    }
                    std.mem.swap(Sample, &w.front, &w.back);
                    w.number += 1;
                    w.waits = true;
                }
                w.mutex.unlock();
                w.ready.ring();
            } else |_| {}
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
    try f.put("proc/meminfo", "MemTotal:       16777216 kB\nMemFree: 1048576 kB\nMemAvailable:   10485760 kB\nBuffers: 0 kB\nCached: 9961472 kB\nSwapCached: 5 kB\nShmem: 0 kB\nSUnreclaim: 524288 kB\nZswap: 262144 kB\nSwapTotal: 8388608 kB\nSwapFree: 5242880 kB\n");
    // A third of its size now: of the 1.5 GB of Notes a half is left.
    // Before, after, and all it takes.
    try f.put("sys/block/zram0/mm_stat", " 3221225472 536870912 805306368 0 805306368 0 0 0 0\n");
    try f.put("proc/net/dev", "Inter-|\n face |\n  lo: 99999999 0 0 0 0 0 0 0 99999999 0\neth0: 1000000 0 0 0 0 0 0 0 0 0\n");
    try f.whole(0, 0);
    try f.proc(10, "notes", 1, 0, 100, notes);
    try f.proc(11, "a) S (b", 10, 0, 100, notes);
    try f.put("proc/11/status", "Uid:\t0\t0\t0\t0\nVmSwap:\t 1572864 kB\n");
    try f.proc(12, "notes-beta", 1, 0, 100, beta);
    try f.proc(13, "helper", 1, 0, 100, helper);
    try f.proc(14, "plasmashell", 1, 0, 100, shell);
    try f.proc(15, "daemon", 1, 0, 100, "/system.slice/daemon.service");
    for ([_][]const u8{ notes, beta, helper, shell }) |u| try f.unit(u, 1_000_000, 1 << 30, 0);

    const folder = try sys.Path.join(&.{ f.root.slice(), "applications" });
    const proc = try sys.Path.join(&.{ f.root.slice(), "proc" });
    const sys_ = try sys.Path.join(&.{ f.root.slice(), "sys" });
    var s: Sampler = try .init(testing.allocator, .{ .proc = proc.slice(), .sys = sys_.slice(), .folders = .{ .dirs = &.{folder.slice()} }, .gpu = false, .net = false, .hold = false, .udev = "/nowhere", .in_memory = &.{} });
    defer s.deinit();
    var out: Sample = .{ .arena = .init(testing.allocator) };
    defer out.arena.deinit();
    const sec = std.time.ns_per_s;
    try s.take(&out, sec);
    try testing.expect(std.math.isNan(out.facts[0]));
    try testing.expectEqual(@as(f32, 6), out.facts[1]);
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
    // Two are parts of the memory made smaller, three of Linux's.
    try testing.expectEqual(@as(usize, 5 + 2 + 3), out.apps.len);
    const back = out.apps[1];
    const app = out.apps[4];
    try testing.expectEqualStrings("Desktop", out.apps[0].name);
    try testing.expectEqualStrings("System services", back.name);
    // Two units, one app, by its shorter name.
    try testing.expectEqualStrings("Notes", app.name);
    try testing.expectEqual(@as(u32, 3), app.parts);
    try testing.expectApproxEqAbs(@as(f32, 12.5), app.v[0], 0.01);
    try testing.expectApproxEqAbs(@as(f32, 2), app.v[1], 0.001);
    try testing.expectApproxEqAbs(@as(f32, 5.12), app.v[3], 0.01);
    try testing.expectApproxEqAbs(out.facts[0], out.apps[0].v[0] + back.v[0] + app.v[0], 0.01);
    // The services have what is theirs; of the rest it is told what it is.
    try testing.expectApproxEqAbs(@as(f32, 2 * 4.0 / 1024.0), back.v[1], 0.0001);
    try testing.expectEqualStrings("Compressed memory", out.apps[2].name);
    try testing.expectApproxEqAbs(@as(f32, 1), out.apps[2].v[1], 0.001);
    var all: f32 = 0;
    for (out.apps) |x| if (x.of == 0) {
        all += x.v[1];
        if (!x.kind.bare()) continue;
        var parts: f32 = 0;
        for (out.apps) |y| if (y.of == x.id) {
            parts += y.v[1];
        };
        try testing.expectApproxEqAbs(x.v[1], parts, 0.001);
    };
    try testing.expectApproxEqAbs(out.facts[1], all, 0.001);
    try testing.expectEqualStrings("Notes", out.apps[5].name);
    try testing.expectApproxEqAbs(@as(f32, 0.5), out.apps[5].v[1], 0.001);
    try testing.expectEqualStrings("Kernel", out.apps[7].name);
    try testing.expectApproxEqAbs(@as(f32, 0.5), out.apps[7].v[1], 0.001);
    try testing.expectApproxEqAbs(@as(f32, 0.5), out.apps[8].v[1], 0.001);
    for (out.procs) |p| {
        if (p.pid == 10) try testing.expectApproxEqAbs(@as(f32, 5), p.v[0], 0.01);
        if (p.pid == 11) try testing.expectEqualStrings("a) S (b", p.name);
        try testing.expectEqual(@as(u32, if (p.pid == 14) 0 else if (p.pid == 13 or p.pid == 15) 1 else 4), p.app);
        try testing.expectApproxEqAbs(@as(f32, 4.0 / 1024.0), p.v[1], 0.0001);
        try testing.expectEqual(@as(i64, 1001), p.started);
    }
}

/// A made-up PC with one app, to be changed between two looks.
const Pc = struct {
    f: Fake,
    s: Sampler = undefined,
    out: Sample,
    folders: [1][]const u8 = undefined,
    paths: [3]sys.Path = undefined,
    now: u64 = std.time.ns_per_s,

    const top = "/user.slice/user-1000.slice/user@1000.service/app.slice";
    const notes = top ++ "/app-notes@1.service";

    fn start(p: *Pc, name: []const u8) !void {
        p.* = .{ .f = .{ .root = try zui.os.private_file.testing_dir.make(name) }, .out = .{ .arena = .init(testing.allocator) } };
        const f = &p.f;
        try f.put("sys/block/disk0/device/x", "");
        try f.put("sys/block/disk1/device/x", "");
        try f.put("sys/class/net/eth0/device/x", "");
        try f.put("sys/class/net/wlan0/device/x", "");
        try f.put("applications/notes.desktop", "[Desktop Entry]\nName=Notes\nIcon=notes\n");
        try f.put("proc/meminfo", "MemTotal: 16777216 kB\nMemAvailable: 12582912 kB\n");
        try f.put("proc/net/dev", "  eth0: 1000000 0 0 0 0 0 0 0 0 0\n");
        try f.whole(0, 0);
        try f.proc(10, "notes", 1, 0, 100, notes);
        try f.unit(notes, 1_000_000, 1 << 30, 0);
        for (&p.paths, [_][]const u8{ "applications", "proc", "sys" }) |*o, n| o.* = try .join(&.{ f.root.slice(), n });
        p.folders = .{p.paths[0].slice()};
        p.s = try .init(testing.allocator, .{ .proc = p.paths[1].slice(), .sys = p.paths[2].slice(), .folders = .{ .dirs = &p.folders }, .gpu = false, .net = false, .hold = false, .udev = "/nowhere", .in_memory = &.{} });
        p.s.me = 0; // as "Uid:" says when there is no such file
    }
    fn end(p: *Pc) void {
        p.s.deinit();
        p.out.arena.deinit();
        zui.os.private_file.testing_dir.removeTree(p.f.root.slice()) catch {};
    }
    fn look(p: *Pc) !void {
        try p.s.take(&p.out, p.now);
        p.now += std.time.ns_per_s;
    }
};

test "a disk and a card that are plugged in leave their past behind" {
    var p: Pc = undefined;
    try p.start("watchtower-plugged");
    defer p.end();
    try p.look();
    try p.f.put("proc/diskstats", " 8 0 disk0 1 0 0 0 1 0 0 0\n 8 16 disk1 1 0 90000000 0 1 0 90000000 0\n");
    try p.f.put("proc/net/dev", "  eth0: 1000000 0 0 0 0 0 0 0 0 0\n wlan0: 900000000000 0 0 0 0 0 0 0 5 0\n");
    try p.look();
    try testing.expectEqual(@as(f32, 0), p.out.fact(.disk).*);
    try testing.expectEqual(@as(f32, 0), p.out.fact(.net).*);
    try p.f.put("proc/diskstats", " 8 0 disk0 1 0 0 0 1 0 0 0\n 8 16 disk1 1 0 90002000 0 1 0 90000000 0\n");
    try p.look();
    try testing.expectApproxEqAbs(@as(f32, 1.024), p.out.fact(.disk).*, 0.001);
    // Each disk's own is told, and nothing of one that has only just come.
    try testing.expectEqual(@as(usize, 2), p.out.disks.len);
    for (p.out.disks) |d| {
        const new = std.mem.eql(u8, d.name, "disk1");
        try testing.expectApproxEqAbs(@as(f32, if (new) 1.024 else 0), d.read, 0.001);
        try testing.expectEqual(@as(f32, 0), d.wrote);
    }
    // One goes, and what the other does in that second still counts.
    try p.f.put("proc/net/dev", "  eth0: 3000000 0 0 0 0 0 0 0 0 0\n");
    try p.look();
    try testing.expectApproxEqAbs(@as(f32, 2), p.out.fact(.net).*, 0.001);
    try testing.expectEqual(@as(usize, 1), p.s.links.items.len);
}

test "a processor with 512 threads, and a long list of what interrupts it" {
    var p: Pc = undefined;
    try p.start("watchtower-threads");
    defer p.end();
    var info: std.Io.Writer.Allocating = .init(testing.allocator);
    defer info.deinit();
    for (0..512) |i| try info.writer.print("processor : {d}\nmodel name : Made-up 9999\ncpu cores : 256\nflags : {s}\n\n", .{ i, &@as([1200]u8, @splat('f')) });
    try p.f.put("proc/cpuinfo", info.written());
    for (0..2) |n| {
        var t: std.Io.Writer.Allocating = .init(testing.allocator);
        defer t.deinit();
        try t.writer.print("cpu  {d} 0 0 {d} 0 0 0 0 0 0\n", .{ 5120000 + 512 * 50 * n, 51200000 + 512 * 50 * n });
        for (0..512) |i| try t.writer.print("cpu{d} {d} 1234567 1234567 {d} 1234567 1234567 1234567 1234567 1234567 1234567\n", .{ i, 10000000 + i % 101 * n, 100000000 + (100 - i % 101) * n });
        try t.writer.writeAll("intr 99");
        for (0..9000) |_| try t.writer.writeAll(" 0");
        try t.writer.writeAll("\nctxt 1\nbtime 1700000000\n");
        try p.f.put("proc/stat", t.written());
        try p.look();
    }
    try testing.expectEqual(@as(usize, 512), p.out.cores.len);
    try testing.expectEqual(@as(u32, 512), p.out.machine.threads);
    for (p.out.cores, 0..) |c, i| try testing.expectEqual(@as(u8, @intCast(i % 101)), c);
    try testing.expectEqual(@as(f32, 50), p.out.facts[0]);
    try testing.expectEqual(@as(i64, 1700000001), p.out.procs[0].started);
}

test "numbers near the end of what a computer counts to, and ones that go back" {
    var p: Pc = undefined;
    try p.start("watchtower-numbers");
    defer p.end();
    const most = "18446744073709551615";
    try p.look();
    for ([_][]const u8{ most, "0", "18446744073709551614", "99999999999999999999999", "-1", "" }) |n| {
        const a = p.out.arena.allocator();
        try p.f.put("proc/stat", try a.print("cpu  {s} {s} {s} {s} {s} 0 0 0 0 0\ncpu0 {s} {s} 0 {s} 0 0 0 0 0 0\nbtime {s}\n", .{ n, n, n, n, n, n, n, n, n }));
        try p.f.put("proc/meminfo", try a.print("MemTotal: {s} kB\nMemAvailable: {s} kB\nSwapTotal: {s} kB\n", .{ n, n, n }));
        try p.f.put("proc/diskstats", try a.print(" 8 0 disk0 1 0 {s} 0 1 0 {s} 0\n 8 16 disk1 1 0 {s} 0 1 0 {s} 0\n", .{ n, n, n, n }));
        try p.f.put("proc/net/dev", try a.print("  eth0: {s} 0 0 0 0 0 0 0 {s} 0\n wlan0: {s} 0 0 0 0 0 0 0 {s} 0\n", .{ n, n, n, n }));
        try p.f.put("proc/10/stat", try a.print("10 (notes) S 1 1 1 0 -1 4194304 0 0 0 0 {s} {s} 0 0 20 {s} 1 0 100 0 0 0", .{ n, n, n }));
        try p.f.put("proc/10/statm", try a.print("{s} {s} 0 1 0 1 0", .{ n, n }));
        try p.f.put("proc/10/io", try a.print("read_bytes: {s}\nwrite_bytes: {s}\ncancelled_write_bytes: 0\n", .{ n, n }));
        for ([_][]const u8{ "cpu.stat", "memory.stat", "io.stat" }) |file| try p.f.put(try a.print("sys/fs/cgroup{s}/{s}", .{ Pc.notes, file }), try a.print("usage_usec {s}\nanon {s}\nshmem {s}\n8:0 rbytes={s} wbytes={s}\n8:16 rbytes={s} wbytes={s}\n", .{ n, n, n, n, n, n, n }));
        for (0..2) |_| {
            try p.look();
            for ([_]Fact{ .cpu, .disk, .net, .read, .down }) |f| {
                const v = p.out.fact(f).*;
                try testing.expect(std.math.isNan(v) or (v >= 0 and v <= @as(f32, if (f == .cpu) 100 else 3e6)));
            }
            for (p.out.apps) |x| for (x.v) |v| try testing.expect(v >= 0 and v < 1e6);
            // How much memory there is, is made up here too.
            for (p.out.procs) |x| for (x.v, 0..) |v, k| try testing.expect(v >= 0 and (k == 1 or v <= 3e6));
        }
    }
}

test "without file handles a second is thrown away, and the apps are there after it" {
    var p: Pc = undefined;
    try p.start("watchtower-handles");
    defer p.end();
    try p.look();
    try p.look();
    const was = try std.posix.getrlimit(.NOFILE);
    for (0..12) |spare| {
        // So many more than are open now.
        const free: usize = @intCast(try sys.check(linux.dup(2)));
        sys.close(@intCast(free));
        try std.posix.setrlimit(.NOFILE, .{ .cur = free + spare, .max = was.max });
        const got = p.look();
        try std.posix.setrlimit(.NOFILE, was);
        if (spare < 2) try testing.expectError(error.NoFiles, got) else try got;
        try p.f.unit(Pc.notes, 1_000_000 + 10_000 * (spare + 1), 1 << 30, 0);
        try p.look();
        try testing.expectEqual(@as(usize, 4), p.out.apps.len);
        try testing.expectEqualStrings("Notes", p.out.apps[3].name);
        // Never all it used since it was opened at once.
        try testing.expect(p.out.apps[3].v[0] < 5);
        try testing.expect(!p.out.procs[0].foreign);
    }
}

test "apps and groups that come and go leave nothing behind" {
    var p: Pc = undefined;
    try p.start("watchtower-comes-and-goes");
    defer p.end();
    const a = testing.allocator;
    var most: usize = 0;
    for (0..60) |n| {
        const group = try a.print("{s}/app-made{c}up.scope", .{ Pc.top, @as(u8, 'A' + @as(u8, @intCast(n % 60))) });
        defer a.free(group);
        try p.f.proc(20, "made-up", 1, 0, @intCast(200 + n), group);
        try p.f.unit(group, 1000, 1 << 20, 0);
        try p.look();
        try testing.expectEqual(@as(usize, 5), p.out.apps.len);
        const folder = try a.print("{s}/sys/fs/cgroup{s}", .{ p.f.root.slice(), group });
        defer a.free(folder);
        try zui.os.private_file.testing_dir.removeTree(folder);
        most = @max(most, p.s.known.items.len);
    }
    try testing.expect(most <= Sampler.own + 3 and p.s.units.count() <= 2);
    const marks = @import("tidy.zig").marks;
    try testing.expect(marks(&p.s.units) <= p.s.units.capacity() / 4);
    try testing.expect(marks(&p.s.procs) <= p.s.procs.capacity() / 4 and marks(&p.s.stats) <= p.s.stats.capacity() / 4);
    // What is kept for good hasn't grown: only the PC's own names.
    try testing.expect(p.s.kept.queryCapacity() < 8192);
}

test "one that starts as root and becomes the person's is no longer locked" {
    var p: Pc = undefined;
    try p.start("watchtower-root");
    defer p.end();
    p.s.me = 1000;
    try p.f.put("proc/10/status", "Name: notes\nUid:\t0\t0\t0\t0\n");
    try p.look();
    try p.look();
    try testing.expect(p.out.procs[0].foreign);
    // As root it kept back what it did to the disk.
    var it = p.s.procs.valueIterator();
    it.next().?.closed = true;
    try p.f.put("proc/10/status", "Name: notes\nUid:\t1000\t1000\t1000\t1000\n");
    try p.look();
    try testing.expect(!p.out.procs[0].foreign);
}

test "two apps without a picture aren't one because their names begin alike" {
    var p: Pc = undefined;
    try p.start("watchtower-alike");
    defer p.end();
    const one = try p.s.appNamed("Films", "");
    // It runs: its place isn't free.
    try p.s.units.put(testing.allocator, try testing.allocator.dupe(u8, "/films.scope"), .{ .app = one, .round = 0 });
    try testing.expect(one != try p.s.appNamed("Films and more", ""));
    try testing.expectEqual(one, try p.s.appNamed("Films", ""));
}

test "an app the recorder told of keeps its id, whichever of its names it goes by now" {
    var p: Pc = undefined;
    try p.start("watchtower-before");
    defer p.end();
    const id = [_]u64{ app_bit | 77, app_bit | 78, app_bit | 79 };
    try p.s.remember(&.{
        .{ .id = id[0], .kind = .app, .name = "Photos", .icon = "photos" },
        .{ .id = id[1], .kind = .app, .name = "Films", .icon = "" },
        .{ .id = id[2], .kind = .background, .name = "Weather", .icon = "" },
    });
    const S = struct {
        fn of(s: *Sampler, name: []const u8, icon: []const u8) !u64 {
            const i = try s.appNamed(name, icon);
            // It runs: its place isn't free.
            try s.units.put(testing.allocator, try testing.allocator.dupe(u8, name), .{ .app = i, .round = 0 });
            return s.known.items[i].id;
        }
    };
    try testing.expectEqual(id[0], try S.of(&p.s, "Photos (Beta)", "photos"));
    try testing.expectEqual(id[1], try S.of(&p.s, "Films", "films"));
    // Neither what is no app, nor one that only begins alike, nor one that another has.
    try testing.expectEqual(app_bit | std.hash.Wyhash.hash(0, "Weather"), try S.of(&p.s, "Weather", ""));
    try testing.expectEqual(app_bit | std.hash.Wyhash.hash(0, "Films and more"), try S.of(&p.s, "Films and more", ""));
}

test "one that sleeps has no more memory than there is, whatever was read of it" {
    var p: Pc = undefined;
    try p.start("watchtower-asleep");
    defer p.end();
    try p.f.put("proc/10/statm", "99999999999 99999999999 0 1 0 1 0");
    for (0..3) |_| {
        try p.look();
        try testing.expect(p.out.procs[0].v[1] <= p.out.machine.memory);
        try testing.expect(!(p.out.procs[0].extra.rss > p.out.machine.memory));
    }
}

test "Linux's own threads that are gone are forgotten" {
    var p: Pc = undefined;
    try p.start("watchtower-kernel");
    defer p.end();
    try p.f.put("proc/20/stat", "20 (kworker) S 2 0 0 0 -1 2129984 0 0 0 0 0 0 0 0 20 0 1 0 5 0 0 0");
    try p.look();
    try testing.expectEqual(@as(usize, 1), p.s.kernel.count());
    const folder = try sys.Path.join(&.{ p.f.root.slice(), "proc/20" });
    try zui.os.private_file.testing_dir.removeTree(folder.slice());
    try p.look();
    try testing.expectEqual(@as(usize, 0), p.s.kernel.count());
}

test "an app whose numbers can't be read for want of a file handle isn't gone" {
    var p: Pc = undefined;
    try p.start("watchtower-short");
    defer p.end();
    try p.look();
    const units = p.s.units.count();
    const was = try std.posix.getrlimit(.NOFILE);
    try std.posix.setrlimit(.NOFILE, .{ .cur = 0, .max = was.max });
    var buf: [4096]u8 = undefined;
    const got = p.s.apps(&p.out, p.out.arena.allocator(), &buf, false, 1, .processes);
    try std.posix.setrlimit(.NOFILE, was);
    try got;
    try testing.expectEqual(units, p.s.units.count());
}

test "one that writes steadily shows it each second, though it takes next to no processor time" {
    var p: Pc = undefined;
    try p.start("watchtower-steady");
    defer p.end();
    var buf: [120]u8 = undefined;
    var shown: usize = 0;
    for (0..20) |t| {
        try p.f.put("proc/10/io", try std.fmt.bufPrint(&buf, "read_bytes: 0\nwrite_bytes: {d}\ncancelled_write_bytes: 0\n", .{t * 40_000_000}));
        try p.look();
        // It is found out within five seconds; from then on none is left out.
        if (t < 7) continue;
        try testing.expectApproxEqAbs(@as(f32, 40), p.out.procs[0].v[3], 0.01);
        shown += 1;
    }
    try testing.expectEqual(@as(usize, 13), shown);
    // Once it has stopped it is nothing, and it is looked at seldom again.
    for (0..2) |_| try p.look();
    try testing.expectEqual(@as(f32, 0), p.out.procs[0].v[3]);
}
