//! Reads the numbers, once a second: the processor, memory, disk, internet, the graphics card, and
//! who uses them. An app is what systemd keeps together (one unit in the person's app.slice) and
//! a .desktop file names; its numbers are the unit's own, so what a process did just before it
//! ended still counts. Everything here runs on `Worker`'s thread; the window takes a finished
//! `Sample`.

const std = @import("std");
const zui = @import("zui");
const names = @import("names.zig");
const Gpu = @import("gpu.zig").Gpu;
const Metric = @import("model.zig").Metric;
const sys = zui.os.sys;
const linux = std.os.linux;

/// One number for each `Metric`.
pub const Values = [Metric.count]f32;

pub const Kind = enum { app, desktop, background };

pub const App = struct { id: u64, name: []const u8, icon: []const u8, kind: Kind, v: Values, parts: u32 };

pub const Proc = struct {
    id: u64,
    pid: u32,
    parent: u32,
    /// Its place in `Sample.apps`.
    app: u32,
    name: []const u8,
    /// Always from the program itself, so never freed.
    words: []const u8,
    /// Wall clock, seconds.
    started: i64,
    /// Its disk use can't be read: it is another user's.
    no_io: bool,
    /// Only starts another in a box of its own (bubblewrap): asked to close, it wouldn't pass it on.
    wrapper: bool,
    v: Values,
};

/// One second.
pub const Sample = struct {
    arena: std.heap.ArenaAllocator,
    apps: []App = &.{},
    procs: []Proc = &.{},
    total: Values = @splat(0),
    /// The memory there is, GB.
    memory: f32 = 0,
    degrees: ?f32 = null,
    /// The graphics card's load can be read, and each process's share of it.
    gpu: bool = false,
    gpu_shares: bool = false,
};

const gib = 1024.0 * 1024 * 1024;
const mb = 1e6;

pub const Options = struct {
    /// Where /proc and /sys are; the tests make their own.
    proc: []const u8 = "/proc",
    sys: []const u8 = "/sys",
    folders: names.Folders,
    gpu: bool = true,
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
    procs: std.AutoHashMapUnmanaged(u64, Seen) = .empty,
    disks: std.ArrayList(Device) = .empty,
    links: std.ArrayList(Device) = .empty,
    gpu: ?Gpu = null,
    heat: ?sys.Path = null,
    round: u64 = 0,
    last_ns: u64 = 0,
    cpu_busy: u64 = 0,
    cpu_all: u64 = 0,
    disk_bytes: u64 = 0,
    net_bytes: u64 = 0,

    const Known = struct { id: u64, name: []const u8, icon: []const u8, kind: Kind };
    const Unit = struct { app: u32, usec: u64 = 0, bytes: u64 = 0, round: u64 };
    const Seen = struct {
        comm: [16]u8,
        name: []u8,
        words: []const u8,
        /// The unit it is in, one of `units`' keys, or "".
        unit: []const u8,
        wrapper: bool,
        ticks: u64,
        bytes: u64,
        no_io: bool = false,
        born: u64,
        round: u64,
    };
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
        };
        try s.known.appendSlice(gpa, &.{
            .{ .id = app_bit | 1, .name = "The desktop", .icon = "desktop", .kind = .desktop },
            .{ .id = app_bit | 2, .name = "Background work", .icon = "background", .kind = .background },
        });
        return s;
    }

    pub fn deinit(s: *Sampler) void {
        var it = s.procs.valueIterator();
        while (it.next()) |p| s.gpa.free(p.name);
        s.procs.deinit(s.gpa);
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
        // Files here say how long they are only by ending.
        var buf: [32 << 10]u8 = undefined;
        if (first) {
            s.heat = s.findHeat();
            if (s.options.gpu) s.gpu = Gpu.init(s.options.sys);
        }

        // The whole PC.
        if (s.slurp(&buf, "{s}/stat", .{s.options.proc})) |t| s.processor(t, out, first);
        var used: f32 = 0;
        if (s.slurp(&buf, "{s}/meminfo", .{s.options.proc})) |t| {
            const all = field(t, "MemTotal:") * 1024;
            out.memory = @floatCast(@as(f64, @floatFromInt(all)) / gib);
            used = @floatCast(@as(f64, @floatFromInt(all -| field(t, "MemAvailable:") * 1024)) / gib);
        }
        out.total[@backingInt(Metric.mem)] = used;
        if (s.slurp(&buf, "{s}/diskstats", .{s.options.proc})) |t| {
            const n = try s.diskTotal(t);
            if (!first) out.total[@backingInt(Metric.disk)] = rate(n -| s.disk_bytes, secs);
            s.disk_bytes = n;
        }
        if (s.slurp(&buf, "{s}/net/dev", .{s.options.proc})) |t| {
            const n = try s.netTotal(t);
            if (!first) out.total[@backingInt(Metric.net)] = rate(n -| s.net_bytes, secs);
            s.net_bytes = n;
        }
        if (s.heat) |*p| if (sys.open(p.z(), .{ .CLOEXEC = true }, 0)) |fd| {
            defer sys.close(fd);
            const n = sys.read(fd, &buf) catch 0;
            if (std.fmt.parseInt(i32, std.mem.trim(u8, buf[0..n], " \n"), 10)) |v| out.degrees = @as(f32, @floatFromInt(v)) / 1000 else |_| {}
        } else |_| {};
        if (s.gpu) |*g| {
            g.step(a);
            if (g.load) |v| {
                out.gpu = true;
                out.gpu_shares = g.has_shares;
                out.total[@backingInt(Metric.gpu)] = v;
            }
        }

        try s.processes(out, a, &buf, first, secs);
        try s.apps(out, a, &buf, first, secs);
    }

    fn processor(s: *Sampler, t: []const u8, out: *Sample, first: bool) void {
        var lines = std.mem.splitScalar(u8, t, '\n');
        var words = std.mem.tokenizeScalar(u8, lines.next() orelse return, ' ');
        _ = words.next();
        var all: u64 = 0;
        var idle: u64 = 0;
        // user nice system idle iowait irq softirq steal; the two after are in user already.
        for (0..8) |i| {
            const v = std.fmt.parseInt(u64, words.next() orelse break, 10) catch 0;
            all += v;
            if (i == 3 or i == 4) idle += v;
        }
        var cores: u32 = 0;
        while (lines.next()) |l| {
            if (std.mem.startsWith(u8, l, "cpu")) cores += 1;
            if (std.mem.cutPrefix(u8, l, "btime ")) |b| s.boot = std.fmt.parseInt(i64, b, 10) catch 0;
        }
        s.cores = @floatFromInt(@max(1, cores));
        const busy = all - idle;
        // Linux lets the idle time step back a little now and then.
        if (!first and all > s.cpu_all) out.total[@backingInt(Metric.cpu)] = @min(100, 100 * ratio(busy -| s.cpu_busy, all - s.cpu_all));
        s.cpu_busy = busy;
        s.cpu_all = all;
    }

    /// Bytes read and written since the start by the disks that are things, not made of others.
    fn diskTotal(s: *Sampler, t: []const u8) error{OutOfMemory}!u64 {
        var sum: u64 = 0;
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
            sum += (f[2] + f[6]) * 512;
        }
        return sum;
    }

    fn netTotal(s: *Sampler, t: []const u8) error{OutOfMemory}!u64 {
        var sum: u64 = 0;
        var lines = std.mem.splitScalar(u8, t, '\n');
        while (lines.next()) |l| {
            const name, const rest = std.mem.cutScalar(u8, l, ':') orelse continue;
            const d = try s.device(&s.links, "class/net", std.mem.trim(u8, name, " "), "", "");
            if (!d.real) continue;
            var w = std.mem.tokenizeScalar(u8, rest, ' ');
            var f: [9]u64 = @splat(0);
            for (&f) |*v| v.* = std.fmt.parseInt(u64, w.next() orelse break, 10) catch 0;
            sum += f[0] + f[8];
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
            const name = s.slurp(&buf, "{s}/class/hwmon/hwmon{d}/name", .{ s.options.sys, i }) orelse continue;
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
                    .parent = p.parent,
                    .app = if (p.seen.unit.len > 0) s.units.get(p.seen.unit).?.app else background,
                    .name = try a.dupe(u8, p.seen.name),
                    .words = p.seen.words,
                    .started = s.boot + @as(i64, @intCast(p.start / hz)),
                    .no_io = p.seen.no_io,
                    .wrapper = p.seen.wrapper,
                    .v = p.v,
                });
            }
        }
        out.procs = list.items;
        if (s.gpu) |*g| for (out.procs) |*p| {
            p.v[@backingInt(Metric.gpu)] = g.share(p.pid);
        };
        // What ended.
        var gone: std.ArrayList(u64) = .empty;
        var it = s.procs.iterator();
        while (it.next()) |e| if (e.value_ptr.round != s.round) try gone.append(a, e.key_ptr.*);
        for (gone.items) |id| s.gpa.free(s.procs.fetchRemove(id).?.value.name);
    }

    const One = struct { id: u64, parent: u32, start: u64, seen: *const Seen, v: Values };

    fn process(s: *Sampler, pid: u32, buf: []u8, first: bool, secs: f32) error{OutOfMemory}!?One {
        const proc = s.options.proc;
        const st = Stat.parse(s.slurp(buf, "{s}/{d}/stat", .{ proc, pid }) orelse return null) orelse return null;
        // Z has ended and only waits to be noticed.
        if (st.kernel or st.state == 'Z' or st.state == 'X') return null;
        const id = st.id(pid);
        var comm: [16]u8 = @splat(0);
        const len = @min(st.comm.len, 15);
        @memcpy(comm[0..len], st.comm[0..len]);

        const found = try s.procs.getOrPut(s.gpa, id);
        const p = found.value_ptr;
        const new = !found.found_existing;
        if (new) p.* = .{ .comm = @splat(0), .name = &.{}, .words = "", .unit = "", .wrapper = false, .ticks = 0, .bytes = 0, .born = s.round, .round = s.round };
        errdefer if (new) {
            _ = s.procs.remove(id);
        };
        p.round = s.round;
        if (new or !std.mem.eql(u8, &comm, &p.comm)) {
            const args = s.slurp(buf, "{s}/{d}/cmdline", .{ proc, pid }) orelse "";
            const name = try s.gpa.dupe(u8, names.whole(comm[0..len], args));
            s.gpa.free(p.name);
            p.name = name;
            p.words = names.describe(comm[0..len], args);
            p.wrapper = std.mem.eql(u8, comm[0..len], "bwrap");
            p.comm = comm;
        }
        // A new process is put in its place a moment after it starts.
        if (new or s.round - p.born < 5) {
            if (s.slurp(buf, "{s}/{d}/cgroup", .{ proc, pid })) |t| p.unit = try s.unitOf(t, buf[t.len..]);
        }

        var v: Values = @splat(0);
        // All of what a process did that wasn't there a second ago is new; at the first look it isn't.
        const count = !first and (!new or st.start / hz + 3 > s.upNow());
        if (count) v[@backingInt(Metric.cpu)] = @min(100, @as(f32, @floatFromInt(st.ticks -| p.ticks)) / hz / secs / s.cores * 100);
        p.ticks = st.ticks;
        if (s.slurp(buf, "{s}/{d}/statm", .{ proc, pid })) |t| {
            var w = std.mem.tokenizeAny(u8, t, " \n");
            _ = w.next();
            const resident = std.fmt.parseInt(u64, w.next() orelse "0", 10) catch 0;
            const shared = std.fmt.parseInt(u64, w.next() orelse "0", 10) catch 0;
            v[@backingInt(Metric.mem)] = @floatCast(@as(f64, @floatFromInt(resident -| shared)) * s.page / gib);
        }
        if (!p.no_io) {
            if (s.slurp(buf, "{s}/{d}/io", .{ proc, pid })) |t| {
                const n = field(t, "read_bytes:") + field(t, "write_bytes:") -| field(t, "cancelled_write_bytes:");
                if (count) v[@backingInt(Metric.disk)] = rate(n -| p.bytes, secs);
                p.bytes = @max(n, p.bytes);
            } else p.no_io = true;
        }
        return .{ .id = id, .parent = st.parent, .start = st.start, .seen = p, .v = v };
    }

    fn upNow(s: *const Sampler) u64 {
        return @intCast(@max(0, @as(i64, @intCast(sys.wallNs() / std.time.ns_per_s)) - s.boot));
    }

    /// The unit of a /proc/PID/cgroup file, known from now on; "" for what isn't in the person's
    /// own slices.
    fn unitOf(s: *Sampler, text: []const u8, spare: []u8) error{OutOfMemory}![]const u8 {
        const path = blk: {
            var lines = std.mem.splitScalar(u8, text, '\n');
            while (lines.next()) |l| if (std.mem.cutPrefix(u8, l, "0::")) |p| break :blk p;
            return "";
        };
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
        if (opened and ids.len > 0) return s.appNamed(ids[ids.len - 1], ids[ids.len - 1]);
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
        for (out.procs) |p| {
            list[p.app].parts += 1;
            list[p.app].v[@backingInt(Metric.gpu)] += p.v[@backingInt(Metric.gpu)];
        }
        const m = struct {
            const cpu = @backingInt(Metric.cpu);
            const mem = @backingInt(Metric.mem);
            const gpu = @backingInt(Metric.gpu);
            const disk = @backingInt(Metric.disk);
        };
        var gone: std.ArrayList([]const u8) = .empty;
        var it = s.units.iterator();
        while (it.next()) |e| {
            const u = e.value_ptr;
            const cg = e.key_ptr.*;
            const new = u.usec == 0;
            const t = s.slurp(buf, "{s}/fs/cgroup{s}/cpu.stat", .{ s.options.sys, cg }) orelse {
                try gone.append(a, cg);
                continue;
            };
            if (u.app == background) continue; // it gets what is left
            const l = &list[u.app];
            const usec = field(t, "usage_usec ");
            if (!first) l.v[m.cpu] += 100 * @as(f32, @floatFromInt(usec -| u.usec)) / 1e6 / secs / s.cores;
            u.usec = usec;
            if (s.slurp(buf, "{s}/fs/cgroup{s}/memory.stat", .{ s.options.sys, cg })) |w|
                l.v[m.mem] += @floatCast(@as(f64, @floatFromInt(field(w, "anon ") + field(w, "shmem "))) / gib);
            if (s.slurp(buf, "{s}/fs/cgroup{s}/io.stat", .{ s.options.sys, cg })) |w| {
                const n = s.unitBytes(w);
                if (!first and !(new and u.bytes == 0 and n > 1 << 30)) l.v[m.disk] += rate(n -| u.bytes, secs);
                u.bytes = @max(n, u.bytes);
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
        back.v[m.cpu] = out.total[m.cpu];
        back.v[m.mem] = out.total[m.mem];
        back.v[m.disk] = out.total[m.disk];
        for (list) |*l| {
            for (&l.v) |*v| v.* = @min(v.*, 60000);
            l.v[m.cpu] = @min(100, l.v[m.cpu]);
            l.v[m.gpu] = @min(100, l.v[m.gpu]);
            if (l.kind == .background) continue;
            for ([_]usize{ m.cpu, m.mem, m.disk }) |k| back.v[k] = @max(0, back.v[k] - l.v[k]);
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
    fn unitBytes(s: *const Sampler, t: []const u8) u64 {
        var sum: u64 = 0;
        var lines = std.mem.splitScalar(u8, t, '\n');
        while (lines.next()) |l| {
            const number, const rest = std.mem.cutScalar(u8, l, ' ') orelse continue;
            for (s.disks.items) |d| {
                if (d.real and std.mem.eql(u8, d.number, number)) sum += field(rest, "rbytes=") + field(rest, "wbytes=");
            }
        }
        return sum;
    }

    fn slurp(_: *const Sampler, buf: []u8, comptime fmt: []const u8, args: anytype) ?[]u8 {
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

/// The number after `name`, at the start of a line or after a space, or 0.
fn field(t: []const u8, name: []const u8) u64 {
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
    ticks: u64,
    start: u64,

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
        var s: Stat = .{ .comm = t[open + 1 .. close], .state = 0, .parent = 0, .kernel = false, .ticks = 0, .start = 0 };
        // The word after the name is the third there.
        var i: usize = 3;
        while (w.next()) |x| : (i += 1) switch (i) {
            3 => s.state = x[0],
            4 => s.parent = std.fmt.parseInt(u32, x, 10) catch 0,
            9 => s.kernel = (std.fmt.parseInt(u64, x, 10) catch 0) & 0x200000 != 0, // PF_KTHREAD
            14, 15 => s.ticks += std.fmt.parseInt(u64, x, 10) catch 0,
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
    thread: ?std.Thread = null,

    pub fn init(gpa: std.mem.Allocator, options: Options) !Worker {
        return .{
            .sampler = try .init(gpa, options),
            .front = .{ .arena = .init(gpa) },
            .back = .{ .arena = .init(gpa) },
            .ready = try .open(),
            .stop = try .open(),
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
    }

    fn run(w: *Worker) void {
        // The first two looks are close together: the numbers are there sooner.
        var next = sys.monoNs();
        var gap: u64 = 400 * std.time.ns_per_ms;
        while (true) {
            const now = sys.monoNs();
            if (now < next) {
                var fds = [_]linux.pollfd{.{ .fd = w.stop.fd, .events = linux.POLL.IN, .revents = 0 }};
                sys.poll(&fds, next - now) catch {};
                if (fds[0].revents != 0) return;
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
    var s: Sampler = try .init(testing.allocator, .{ .proc = proc.slice(), .sys = sys_.slice(), .folders = .{ .dirs = &.{folder.slice()} }, .gpu = false });
    defer s.deinit();
    var out: Sample = .{ .arena = .init(testing.allocator) };
    defer out.arena.deinit();
    const sec = std.time.ns_per_s;
    try s.take(&out, sec);
    try testing.expectEqual(@as(f32, 0), out.total[0]);
    try testing.expectEqual(@as(f32, 4), out.total[1]);

    // A second later: a quarter of four threads busy, half of that by Notes.
    try f.whole(100, 20000);
    try f.proc(10, "notes", 1, 20, 100, notes);
    try f.unit(notes, 1_500_000, 1 << 30, 5_120_000);
    try f.put("proc/net/dev", "Inter-|\n face |\n  lo: 999999999 0 0 0 0 0 0 0 99999999 0\neth0: 2000000 0 0 0 0 0 0 0 500000 0\n");
    try s.take(&out, 2 * sec);
    try testing.expectEqual(@as(usize, 6), out.procs.len);
    try testing.expectApproxEqAbs(@as(f32, 10.24), out.total[3], 0.01);
    try testing.expectApproxEqAbs(@as(f32, 1.5), out.total[4], 0.01);
    try testing.expectEqual(@as(usize, 3), out.apps.len);
    const back = out.apps[1];
    const app = out.apps[2];
    try testing.expectEqualStrings("The desktop", out.apps[0].name);
    try testing.expectEqualStrings("Background work", back.name);
    // Two units, one app, by its shorter name.
    try testing.expectEqualStrings("Notes", app.name);
    try testing.expectEqual(@as(u32, 3), app.parts);
    try testing.expectApproxEqAbs(@as(f32, 12.5), app.v[0], 0.01);
    try testing.expectApproxEqAbs(@as(f32, 2), app.v[1], 0.001);
    try testing.expectApproxEqAbs(@as(f32, 5.12), app.v[3], 0.01);
    try testing.expectApproxEqAbs(out.total[0], out.apps[0].v[0] + back.v[0] + app.v[0], 0.01);
    try testing.expectApproxEqAbs(@as(f32, 1), back.v[1], 0.001);
    for (out.procs) |p| {
        if (p.pid == 10) try testing.expectApproxEqAbs(@as(f32, 5), p.v[0], 0.01);
        if (p.pid == 11) try testing.expectEqualStrings("a) S (b", p.name);
        try testing.expectEqual(@as(u32, if (p.pid == 14) 0 else if (p.pid == 13 or p.pid == 15) 1 else 2), p.app);
        try testing.expectApproxEqAbs(@as(f32, 4.0 / 1024.0), p.v[1], 0.0001);
        try testing.expectEqual(@as(i64, 1001), p.started);
    }
}
