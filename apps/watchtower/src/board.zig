//! What the page "Hardware" shows and the list of a second doesn't have: caches, load, file systems,
//! the disks' health, the graphics card's clocks, the network card's counters and who is connected.
//! Read once a second by `detail.Worker` while that page is open, only the part that shows.

const std = @import("std");
const zui = @import("zui");
const facts = @import("facts.zig");
const detail = @import("detail.zig");
const bus = @import("bus.zig");
const Bus = bus.Bus;
const sys = zui.os.sys;
const linux = std.os.linux;
const Allocator = std.mem.Allocator;
const slurp = facts.slurp;
const nan = std.math.nan(f32);
const gib = facts.gib;

/// Something Linux only counts up; `each` is how many in a second, known after two looks.
pub const Count = struct {
    sum: ?u64 = null,
    each: f32 = nan,
};

pub const System = struct {
    /// Where it is, "/" or "/, /home".
    at: []const u8,
    kind: []const u8,
    /// GB.
    used: f32,
    all: f32,
};
pub const Drive = struct {
    /// "nvme0n1".
    name: []const u8,
    model: []const u8,
    /// GB as they are sold: a thousand million bytes.
    size: f32,
    heat: f32 = nan,
    health: Health = .{},
};
pub const Health = struct {
    /// Percent of its life left; only NVMe disks say it.
    left: ?u8 = null,
    /// What it says of itself.
    state: enum { unknown, good, failing } = .unknown,
};
/// Someone connected to someone far away.
pub const Talk = struct {
    /// 0 when Linux keeps it.
    pid: u32,
    remote: []const u8,
    udp: bool = false,
    /// So many connections alike.
    times: u32 = 1,
};

/// Only what the part asks for is filled in. 0, "" and NaN: not known.
pub const Hard = struct {
    // processor
    l3: u64 = 0,
    load: ?[3]f32 = null,
    /// Seconds since the start.
    up: u64 = 0,
    /// "VT-x", "AMD-V".
    virt: []const u8 = "",
    /// Linux can use it.
    virt_on: bool = false,
    governor: []const u8 = "",
    running: ?u32 = null,
    blocked: ?u32 = null,
    switches: Count = .{},

    // memory
    cached: f32 = nan,
    dirty: f32 = nan,
    /// "/dev/zram0, /swapfile".
    swaps: []const u8 = "",
    faults: Count = .{},

    // graphics
    driver: []const u8 = "",
    /// MHz.
    clock: f32 = nan,
    memory_clock: f32 = nan,
    /// Percent.
    fan: f32 = nan,
    decode: f32 = nan,
    encode: f32 = nan,
    watts_most: f32 = nan,
    /// PCIe's generation and lanes, now and at most.
    link: [2]u32 = .{ 0, 0 },
    link_most: [2]u32 = .{ 0, 0 },

    // disk
    device: []const u8 = "",
    scheduler: []const u8 = "",
    in_flight: ?u32 = null,
    reads: Count = .{},
    writes: Count = .{},
    /// Milliseconds everything asked of it took, together.
    spent: Count = .{},
    /// Milliseconds each took lately.
    latency: f32 = nan,
    systems: []System = &.{},
    drives: []Drive = &.{},

    // network
    local: []const u8 = "",
    gateway: []const u8 = "",
    wireless: bool = false,
    /// Million bits a second.
    speed: u32 = 0,
    /// dBm, or 0.
    signal: i32 = 0,
    mtu: u32 = 0,
    packets_in: Count = .{},
    packets_out: Count = .{},
    dropped: ?[2]u64 = null,
    errors: ?[2]u64 = null,
    talks: []Talk = &.{},
};

/// Works out what takes two looks; `ns` lie between them.
pub fn follow(old: *const Hard, new: *Hard, ns: u64) void {
    const secs: f32 = @as(f32, @floatFromInt(ns)) / std.time.ns_per_s;
    new.latency = old.latency;
    // Long ago is no measure of now.
    if (secs < 0.05 or secs > 5) return;
    const info = @typeInfo(Hard).@"struct";
    inline for (info.field_names, info.field_types) |name, T| if (T == Count) {
        if (@field(old, name).sum) |a| if (@field(new, name).sum) |b| {
            @field(new, name).each = @as(f32, @floatFromInt(b -| a)) / secs;
        };
    };
    const asked = new.reads.each + new.writes.each;
    if (asked > 0) new.latency = new.spent.each / asked;
}

/// What lasts from one look to the next.
pub const Board = struct {
    gpa: Allocator,
    roots: facts.Roots,
    system: Bus,
    card: ?Card = null,
    card_tried: bool = false,
    /// Each disk's health, asked for only now and then.
    healths: std.ArrayList(struct { name: [32]u8, health: Health, at: u64 }) = .empty,
    /// Whose a connection is, by its number in Linux; 0 for one nobody told of.
    owners: std.AutoHashMapUnmanaged(u64, u32) = .empty,

    pub fn init(gpa: Allocator, env: ?sys.Environ, roots: facts.Roots) Board {
        return .{ .gpa = gpa, .roots = roots, .system = .{ .gpa = gpa, .env = env, .which = .system } };
    }
    pub fn deinit(b: *Board) void {
        if (b.card) |*c| c.deinit();
        b.system.close();
        b.healths.deinit(b.gpa);
        b.owners.deinit(b.gpa);
    }

    pub fn cpu(b: *Board, a: Allocator) error{OutOfMemory}!Hard {
        var h: Hard = .{};
        const buf = try a.alloc(u8, 64 << 10);
        // Processors of several parts have a cache in each.
        var seen: [64]bool = @splat(false);
        for (0..512) |i| {
            const id = facts.number(u32, "{s}/devices/system/cpu/cpu{d}/cache/index3/id", .{ b.roots.sys, i }) orelse break;
            if (id >= seen.len or seen[id]) continue;
            seen[id] = true;
            const t = facts.line(buf, "{s}/devices/system/cpu/cpu{d}/cache/index3/size", .{ b.roots.sys, i }) orelse continue;
            h.l3 +|= (std.fmt.parseInt(u64, std.mem.trimEnd(u8, t, "K"), 10) catch 0) *| 1024;
        }
        if (slurp(buf, "{s}/loadavg", .{b.roots.proc})) |t| {
            var w = std.mem.tokenizeScalar(u8, t, ' ');
            var l: [3]f32 = undefined;
            h.load = for (&l) |*v| {
                v.* = std.fmt.parseFloat(f32, w.next() orelse break null) catch break null;
                if (!(v.* >= 0 and v.* < 1e7)) break null;
            } else l;
        }
        if (slurp(buf, "{s}/uptime", .{b.roots.proc})) |t| {
            h.up = std.fmt.parseInt(u64, t[0 .. std.mem.findScalar(u8, t, '.') orelse 0], 10) catch 0;
        }
        // One processor's words are enough.
        if (slurp(buf, "{s}/cpuinfo", .{b.roots.proc})) |t| {
            var lines = std.mem.splitScalar(u8, t, '\n');
            while (lines.next()) |l| {
                if (!std.mem.startsWith(u8, l, "flags")) continue;
                if (has(l, "vmx")) h.virt = "VT-x" else if (has(l, "svm")) h.virt = "AMD-V";
                break;
            }
        }
        h.virt_on = facts.line(buf, "{s}/class/misc/kvm/dev", .{b.roots.sys}) != null;
        if (facts.line(buf, "{s}/devices/system/cpu/cpu0/cpufreq/scaling_governor", .{b.roots.sys})) |t| h.governor = try a.dupe(u8, t);
        if (slurp(buf, "{s}/stat", .{b.roots.proc})) |t| {
            h.switches.sum = facts.field(t, "ctxt ");
            h.running = @intCast(@min(1 << 20, facts.field(t, "procs_running ")));
            h.blocked = @intCast(@min(1 << 20, facts.field(t, "procs_blocked ")));
        }
        return h;
    }

    pub fn memory(b: *Board, a: Allocator) error{OutOfMemory}!Hard {
        var h: Hard = .{};
        const buf = try a.alloc(u8, 32 << 10);
        if (slurp(buf, "{s}/meminfo", .{b.roots.proc})) |t| {
            h.cached = gbOf(facts.field(t, "Cached:") *| 1024);
            h.dirty = gbOf(facts.field(t, "Dirty:") *| 1024);
        }
        if (slurp(buf, "{s}/vmstat", .{b.roots.proc})) |t| h.faults.sum = facts.field(t, "pgmajfault ");
        if (slurp(buf, "{s}/swaps", .{b.roots.proc})) |t| {
            var out: std.ArrayList(u8) = .empty;
            var lines = std.mem.splitScalar(u8, t, '\n');
            _ = lines.next();
            while (lines.next()) |l| {
                const name = l[0 .. std.mem.findAny(u8, l, " \t") orelse continue];
                if (out.items.len > 0) try out.appendSlice(a, ", ");
                try out.appendSlice(a, name);
            }
            h.swaps = out.items;
        }
        return h;
    }

    pub fn graphics(b: *Board, a: Allocator) error{OutOfMemory}!Hard {
        var h: Hard = .{};
        if (!b.card_tried) {
            b.card_tried = true;
            b.card = Card.init(b.roots.sys);
        }
        if (b.card) |*c| try c.read(&h, a);
        return h;
    }

    pub fn disk(b: *Board, a: Allocator) error{OutOfMemory}!Hard {
        var h: Hard = .{};
        const buf = try a.alloc(u8, 64 << 10);
        var small: [64]u8 = undefined;
        if (facts.systemDisk(b.roots, &small)) |d| {
            h.device = try a.dupe(u8, d);
            if (facts.line(buf, "{s}/block/{s}/queue/scheduler", .{ b.roots.sys, d })) |t| {
                // "none [mq-deadline] kyber": the one in brackets.
                const from = if (std.mem.findScalar(u8, t, '[')) |i| i + 1 else 0;
                h.scheduler = try a.dupe(u8, t[from .. std.mem.findScalarPos(u8, t, from, ']') orelse t.len]);
            }
            if (facts.line(buf, "{s}/block/{s}/inflight", .{ b.roots.sys, d })) |t| {
                var n: u32 = 0;
                var w = std.mem.tokenizeAny(u8, t, " \t");
                while (w.next()) |x| n +|= std.fmt.parseInt(u32, x, 10) catch 0;
                h.in_flight = n;
            }
            if (facts.line(buf, "{s}/block/{s}/stat", .{ b.roots.sys, d })) |t| {
                // reads merged sectors ms, writes merged sectors ms, …
                var w = std.mem.tokenizeScalar(u8, t, ' ');
                var f: [8]u64 = @splat(0);
                for (&f) |*v| v.* = std.fmt.parseInt(u64, w.next() orelse break, 10) catch 0;
                h.reads.sum = f[0];
                h.writes.sum = f[4];
                h.spent.sum = f[3] +| f[7];
            }
        }
        h.systems = try b.fileSystems(a, buf);
        h.drives = try b.drives(a, buf);
        return h;
    }

    fn fileSystems(b: *Board, a: Allocator, buf: []u8) error{OutOfMemory}![]System {
        const t = slurp(buf, "{s}/self/mountinfo", .{b.roots.proc}) orelse return &.{};
        const One = struct { source: []const u8, first: []const u8, others: u32, kind: []const u8 };
        var list: std.ArrayList(One) = .empty;
        var lines = std.mem.splitScalar(u8, t, '\n');
        while (lines.next()) |l| {
            const left, const right = std.mem.cut(u8, l, " - ") orelse continue;
            var w = std.mem.tokenizeScalar(u8, left, ' ');
            for (0..4) |_| _ = w.next();
            const at = try plain(a, w.next() orelse continue);
            var r = std.mem.tokenizeScalar(u8, right, ' ');
            const kind = r.next() orelse continue;
            const source = r.next() orelse continue;
            // What isn't on a disk, and pictures of disks that programs bring along.
            if (!std.mem.startsWith(u8, source, "/dev/") or std.mem.startsWith(u8, source, "/dev/loop") or std.mem.eql(u8, kind, "squashfs")) continue;
            // A folder shown a second time inside an app's box.
            if (std.mem.startsWith(u8, at, "/run/") and !std.mem.startsWith(u8, at, "/run/media/")) continue;
            for (list.items) |*o| {
                if (!std.mem.eql(u8, o.source, source)) continue;
                o.others += 1;
                if (o.others < 3) o.first = try a.print("{s}, {s}", .{ o.first, at });
                break;
            } else try list.append(a, .{ .source = source, .first = at, .others = 0, .kind = kind });
        }
        var out: std.ArrayList(System) = .empty;
        for (list.items) |o| {
            const s = facts.space(o.first[0 .. std.mem.find(u8, o.first, ", ") orelse o.first.len]) orelse continue;
            try out.append(a, .{ .at = o.first, .kind = try a.dupe(u8, o.kind), .used = s.used, .all = s.all });
        }
        return out.items;
    }

    /// The disks that are things, not made of others.
    fn drives(b: *Board, a: Allocator, buf: []u8) error{OutOfMemory}![]Drive {
        var dir = facts.Folder.at(try a.print("{s}/block", .{b.roots.sys})) orelse return &.{};
        defer dir.close();
        var out: std.ArrayList(Drive) = .empty;
        while (dir.next()) |n| {
            const name = try a.dupe(u8, n);
            const model = facts.line(buf, "{s}/block/{s}/device/model", .{ b.roots.sys, name }) orelse continue;
            const size = facts.number(u64, "{s}/block/{s}/size", .{ b.roots.sys, name }) orelse 0;
            // A card reader with nothing in it.
            if (size == 0) continue;
            try out.append(a, .{ .name = name, .model = try a.dupe(u8, model), .size = @floatCast(@as(f64, @floatFromInt(size)) * 512 / 1e9), .heat = b.heatOf(name), .health = b.healthOf(name) });
        }
        std.mem.sort(Drive, out.items, {}, struct {
            fn before(_: void, x: Drive, y: Drive) bool {
                return std.mem.lessThan(u8, x.name, y.name);
            }
        }.before);
        return out.items;
    }

    fn heatOf(b: *Board, name: []const u8) f32 {
        for ([_][]const u8{ "", "/hwmon" }) |under| {
            var path: [200]u8 = undefined;
            const p = std.fmt.bufPrint(&path, "{s}/block/{s}/device{s}", .{ b.roots.sys, name, under }) catch return nan;
            var dir = facts.Folder.at(p) orelse continue;
            defer dir.close();
            while (dir.next()) |n| {
                if (!std.mem.startsWith(u8, n, "hwmon") or n.len == 5) continue;
                const v = facts.number(i32, "{s}/{s}/temp1_input", .{ p, n }) orelse continue;
                return facts.degrees(v);
            }
        }
        return nan;
    }

    fn healthOf(b: *Board, name: []const u8) Health {
        if (name.len > 32) return .{};
        var key: [32]u8 = @splat(0);
        @memcpy(key[0..name.len], name);
        const now = sys.monoNs();
        for (b.healths.items) |*h| if (std.mem.eql(u8, &h.name, &key)) {
            if (now - h.at > 2 * std.time.ns_per_min) h.* = .{ .name = key, .health = b.askHealth(name), .at = now };
            return h.health;
        };
        const h = b.askHealth(name);
        b.healths.append(b.gpa, .{ .name = key, .health = h, .at = now }) catch {};
        return h;
    }

    /// What UDisks, the desktop's keeper of disks, knows: it may read what we may not.
    fn askHealth(b: *Board, name: []const u8) Health {
        const to = "org.freedesktop.UDisks2";
        var path: [100]u8 = undefined;
        const p = std.fmt.bufPrint(&path, "/org/freedesktop/UDisks2/block_devices/{s}", .{name}) catch return .{};
        if (!zui.dbus.wire.validPath(p)) return .{};
        var r = b.system.property(to, p, to ++ ".Block", "Drive", "o") orelse return .{};
        var keep: [200]u8 = undefined;
        const got = r.objectPath() catch return .{};
        if (got.len > keep.len or got.len < 2) return .{};
        @memcpy(keep[0..got.len], got);
        const drive = keep[0..got.len];
        if (std.mem.startsWith(u8, name, "nvme")) {
            var warn = b.system.property(to, drive, to ++ ".NVMe.Controller", "SmartCriticalWarning", "as") orelse return .{};
            const end = warn.arrayEnd(4) catch return .{};
            var h: Health = .{ .state = if (warn.pos < end) .failing else .good };
            h.left = b.lifeLeft(drive);
            return h;
        }
        var on = b.system.property(to, drive, to ++ ".Drive.Ata", "SmartEnabled", "b") orelse return .{};
        if (!(on.boolean() catch false)) return .{};
        var bad = b.system.property(to, drive, to ++ ".Drive.Ata", "SmartFailing", "b") orelse return .{};
        return .{ .state = if (bad.boolean() catch return .{}) .failing else .good };
    }

    fn lifeLeft(b: *Board, drive: []const u8) ?u8 {
        const m = b.system.call(.{ .to = "org.freedesktop.UDisks2", .path = drive, .interface = "org.freedesktop.UDisks2.NVMe.Controller", .member = "SmartGetAttributes" }, "a{sv}", .{bus.Empty{}}) catch return null;
        if (!std.mem.eql(u8, m.signature, "a{sv}")) return null;
        var r = m.body();
        const end = r.arrayEnd(8) catch return null;
        while (r.pos < end) {
            r.alignTo(8) catch return null;
            const k = r.string() catch return null;
            const s = r.variant() catch return null;
            if (std.mem.eql(u8, k, "percent_used") and std.mem.eql(u8, s, "y")) return 100 -| (r.byte() catch return null);
            r.skip(s) catch return null;
        }
        return null;
    }

    pub fn network(b: *Board, a: Allocator, pids: []const u32, other: ?detail.Other) error{OutOfMemory}!detail.Detail {
        var d: detail.Detail = .{ .part = .net, .at = sys.monoNs() };
        const h = &d.hard;
        const buf = try a.alloc(u8, 32 << 10);
        var small: [64]u8 = undefined;
        if (facts.defaultLink(b.roots, &small)) |found| {
            const l = try a.dupe(u8, found);
            h.wireless = facts.isWireless(b.roots, l);
            h.local = try b.localOf(a, buf, l);
            h.gateway = try b.gatewayOf(a, buf, l);
            h.speed = facts.number(u32, "{s}/class/net/{s}/speed", .{ b.roots.sys, l }) orelse 0;
            // Some drivers say -1 while there is no line.
            if (h.speed == std.math.maxInt(u32)) h.speed = 0;
            h.mtu = facts.number(u32, "{s}/class/net/{s}/mtu", .{ b.roots.sys, l }) orelse 0;
            h.packets_in.sum = b.counter(l, "rx_packets");
            h.packets_out.sum = b.counter(l, "tx_packets");
            if (b.counter(l, "rx_dropped")) |x| if (b.counter(l, "tx_dropped")) |y| {
                h.dropped = .{ x, y };
            };
            if (b.counter(l, "rx_errors")) |x| if (b.counter(l, "tx_errors")) |y| {
                h.errors = .{ x, y };
            };
            if (h.wireless) if (slurp(buf, "{s}/net/wireless", .{b.roots.proc})) |t| {
                // " wlan0: 0000   57.  -53.  -256 …"
                var lines = std.mem.splitScalar(u8, t, '\n');
                while (lines.next()) |line| {
                    const name, const rest = std.mem.cutScalar(u8, line, ':') orelse continue;
                    if (!std.mem.eql(u8, std.mem.trim(u8, name, " "), l)) continue;
                    var w = std.mem.tokenizeAny(u8, rest, " .");
                    _ = w.next();
                    _ = w.next();
                    h.signal = std.fmt.parseInt(i32, w.next() orelse continue, 10) catch 0;
                }
            };
        }
        try b.talks(a, buf, &d, pids, other);
        return d;
    }

    fn counter(b: *Board, l: []const u8, name: []const u8) ?u64 {
        return facts.number(u64, "{s}/class/net/{s}/statistics/{s}", .{ b.roots.sys, l, name });
    }

    fn localOf(b: *Board, a: Allocator, buf: []u8, l: []const u8) error{OutOfMemory}![]const u8 {
        // struct ifreq: the name, then an address.
        var req: [40]u8 align(8) = @splat(0);
        if (l.len < 16) if (sys.check(linux.socket(linux.AF.INET, linux.SOCK.DGRAM | linux.SOCK.CLOEXEC, 0))) |fd| {
            defer sys.close(@intCast(fd));
            @memcpy(req[0..l.len], l);
            const SIOCGIFADDR = 0x8915;
            if (sys.check(linux.ioctl(@intCast(fd), SIOCGIFADDR, @intFromPtr(&req)))) |_| return a.print("{d}.{d}.{d}.{d}", .{ req[20], req[21], req[22], req[23] }) else |_| {}
        } else |_| {};
        // Only the new kind of address: the one for everywhere.
        const t = slurp(buf, "{s}/net/if_inet6", .{b.roots.proc}) orelse return "";
        var lines = std.mem.splitScalar(u8, t, '\n');
        while (lines.next()) |line| {
            var w = std.mem.tokenizeScalar(u8, line, ' ');
            const hex = w.next() orelse continue;
            _ = w.next();
            _ = w.next();
            const scope = w.next() orelse continue;
            _ = w.next();
            if (hex.len != 32 or !std.mem.eql(u8, scope, "00") or !std.mem.eql(u8, w.next() orelse continue, l)) continue;
            var x: detail.Address = .{ .bytes = undefined, .v4 = false, .port = 0 };
            _ = std.fmt.hexToBytes(&x.bytes, hex) catch continue;
            var out: [64]u8 = undefined;
            const full = x.words(&out);
            // "[…]:0", or "" for one of nothing but zeros.
            if (full.len < 4) continue;
            return a.dupe(u8, full[1 .. full.len - 3]);
        }
        return "";
    }

    fn gatewayOf(b: *Board, a: Allocator, buf: []u8, l: []const u8) error{OutOfMemory}![]const u8 {
        const t = slurp(buf, "{s}/net/route", .{b.roots.proc}) orelse return "";
        var lines = std.mem.splitScalar(u8, t, '\n');
        while (lines.next()) |line| {
            var w = std.mem.tokenizeAny(u8, line, "\t ");
            if (!std.mem.eql(u8, w.next() orelse continue, l) or !std.mem.eql(u8, w.next() orelse continue, "00000000")) continue;
            const x = std.mem.toBytes(std.fmt.parseInt(u32, w.next() orelse continue, 16) catch continue);
            if (std.mem.allEqual(u8, &x, 0)) continue;
            return a.print("{d}.{d}.{d}.{d}", .{ x[0], x[1], x[2], x[3] });
        }
        return "";
    }

    /// Who is connected to somewhere else. Whose a connection is has to be looked for in every
    /// process: only done when there is a new one.
    fn talks(b: *Board, a: Allocator, buf: []u8, d: *detail.Detail, pids: []const u32, other: ?detail.Other) error{OutOfMemory}!void {
        var all: std.ArrayList(detail.Connection) = .empty;
        // Linux may tell of one twice when the table changes while it is read.
        var told: std.AutoHashMapUnmanaged(u64, void) = .empty;
        for ([_][]const u8{ "tcp", "tcp6", "udp", "udp6" }) |table| {
            var lines = detail.Lines.of(buf, "{s}/net/{s}", .{ b.roots.proc, table }) orelse continue;
            defer lines.close();
            while (lines.next()) |l| {
                const c = detail.connection(l, table[0] == 'u') orelse continue;
                if (c.state != .established or c.remote.port == 0 or c.remote.isHere()) continue;
                if (all.items.len < 4000 and !(try told.getOrPut(a, c.inode)).found_existing) try all.append(a, c);
            }
        }
        var new = false;
        for (all.items) |c| new = new or !b.owners.contains(c.inode);
        const locked = for (all.items) |c| {
            if ((b.owners.get(c.inode) orelse 0) == 0) break true;
        } else false;
        // One that may see more has come along since.
        const helped = other != null and locked;
        if (new) {
            b.owners.clearRetainingCapacity();
            var want: detail.Inodes = .empty;
            for (all.items) |c| try want.put(a, c.inode, 0);
            for (pids) |pid| detail.ownersIn(b.roots.proc, pid, &want);
            for (all.items) |c| try b.owners.put(b.gpa, c.inode, want.get(c.inode).?);
        }
        if (helped) if (other.?.ask(a, pids, .sockets)) |seen| {
            for (seen.links) |l| if (b.owners.getPtr(l.inode)) |o| {
                o.* = l.pid;
            };
        };
        var out: std.ArrayList(Talk) = .empty;
        var words: [64]u8 = undefined;
        for (all.items) |c| {
            const pid = b.owners.get(c.inode) orelse 0;
            d.refused.of += 1;
            if (pid == 0) d.refused.count += 1;
            const to = c.remote.words(&words);
            for (out.items) |*t| {
                if (t.pid != pid or t.udp != c.udp or !std.mem.eql(u8, t.remote, to)) continue;
                t.times += 1;
                break;
            } else try out.append(a, .{ .pid = pid, .udp = c.udp, .remote = try a.dupe(u8, to) });
        }
        d.refused.other = d.refused.count > 0;
        // One's together, those nobody told of last; in the order they were opened as far as it goes.
        std.mem.sort(Talk, out.items, {}, struct {
            fn before(_: void, x: Talk, y: Talk) bool {
                if (x.pid != y.pid) return (x.pid -% 1) < (y.pid -% 1);
                return std.mem.lessThan(u8, x.remote, y.remote);
            }
        }.before);
        d.hard.talks = out.items;
    }
};

fn has(l: []const u8, flag: []const u8) bool {
    var w = std.mem.tokenizeAny(u8, l, " \t:");
    while (w.next()) |x| if (std.mem.eql(u8, x, flag)) return true;
    return false;
}

fn gbOf(bytes: u64) f32 {
    return @floatCast(@as(f64, @floatFromInt(bytes)) / gib);
}

/// A path in /proc has spaces as "\040".
fn plain(a: Allocator, s: []const u8) error{OutOfMemory}![]const u8 {
    const out = try a.alloc(u8, s.len);
    var n: usize = 0;
    var i: usize = 0;
    while (i < s.len) : (n += 1) {
        if (s[i] == '\\' and i + 4 <= s.len) if (std.fmt.parseInt(u8, s[i + 1 ..][0..3], 8)) |c| {
            out[n] = c;
            i += 4;
            continue;
        } else |_| {};
        out[n] = s[i];
        i += 1;
    }
    return out[0..n];
}

// ── the graphics card ───────────────────────────────────────────────────────────────────────

const Device = *opaque {};
/// More of the same library than `gpu.zig` needs each second.
const nvml = zui.os.load.Library(struct {
    nvmlInit_v2: *const fn () callconv(.c) c_int,
    nvmlShutdown: *const fn () callconv(.c) c_int,
    nvmlDeviceGetHandleByIndex_v2: *const fn (c_uint, *Device) callconv(.c) c_int,
    nvmlSystemGetDriverVersion: *const fn ([*]u8, c_uint) callconv(.c) c_int,
    nvmlDeviceGetClockInfo: *const fn (Device, c_uint, *c_uint) callconv(.c) c_int,
    nvmlDeviceGetFanSpeed: *const fn (Device, *c_uint) callconv(.c) c_int,
    nvmlDeviceGetEnforcedPowerLimit: *const fn (Device, *c_uint) callconv(.c) c_int,
    nvmlDeviceGetCurrPcieLinkGeneration: *const fn (Device, *c_uint) callconv(.c) c_int,
    nvmlDeviceGetCurrPcieLinkWidth: *const fn (Device, *c_uint) callconv(.c) c_int,
    nvmlDeviceGetMaxPcieLinkGeneration: *const fn (Device, *c_uint) callconv(.c) c_int,
    nvmlDeviceGetMaxPcieLinkWidth: *const fn (Device, *c_uint) callconv(.c) c_int,
    nvmlDeviceGetEncoderUtilization: *const fn (Device, *c_uint, *c_uint) callconv(.c) c_int,
    nvmlDeviceGetDecoderUtilization: *const fn (Device, *c_uint, *c_uint) callconv(.c) c_int,
}, "libnvidia-ml.so.1");

const Card = union(enum) {
    nvidia: Device,
    amd: sys.Path,

    fn init(sys_root: []const u8) ?Card {
        if (std.mem.eql(u8, sys_root, "/sys")) if (sys.stat("/proc/driver/nvidia/version", true)) |_| {
            if (nvml.get()) |n| if (n.nvmlInit_v2() == 0) {
                var d: Device = undefined;
                if (n.nvmlDeviceGetHandleByIndex_v2(0, &d) == 0) return .{ .nvidia = d };
                _ = n.nvmlShutdown();
            } else {} else |_| {}
        } else |_| {};
        for (0..4) |i| {
            var buf: [200]u8 = undefined;
            const p = std.fmt.bufPrint(&buf, "{s}/class/drm/card{d}/device", .{ sys_root, i }) catch continue;
            if (facts.number(u32, "{s}/gpu_busy_percent", .{p}) != null) return .{ .amd = sys.Path.from(p) catch continue };
        }
        return null;
    }
    fn deinit(c: *Card) void {
        if (c.* == .nvidia) if (nvml.get()) |n| {
            _ = n.nvmlShutdown();
        } else |_| {};
    }

    fn read(c: *Card, h: *Hard, a: Allocator) error{OutOfMemory}!void {
        switch (c.*) {
            .nvidia => |d| {
                const n = nvml.get() catch return;
                var v: c_uint = 0;
                var w: c_uint = 0;
                var words: [80]u8 = @splat(0);
                h.driver = if (n.nvmlSystemGetDriverVersion(&words, words.len) == 0) try a.print("NVIDIA {s}", .{std.mem.sliceTo(&words, 0)}) else "NVIDIA";
                if (n.nvmlDeviceGetClockInfo(d, 0, &v) == 0) h.clock = @floatFromInt(v);
                if (n.nvmlDeviceGetClockInfo(d, 2, &v) == 0) h.memory_clock = @floatFromInt(v);
                if (n.nvmlDeviceGetFanSpeed(d, &v) == 0) h.fan = @floatFromInt(v);
                if (n.nvmlDeviceGetEnforcedPowerLimit(d, &v) == 0) h.watts_most = @as(f32, @floatFromInt(v)) / 1000;
                if (n.nvmlDeviceGetDecoderUtilization(d, &v, &w) == 0) h.decode = @floatFromInt(v);
                if (n.nvmlDeviceGetEncoderUtilization(d, &v, &w) == 0) h.encode = @floatFromInt(v);
                if (n.nvmlDeviceGetCurrPcieLinkGeneration(d, &v) == 0 and n.nvmlDeviceGetCurrPcieLinkWidth(d, &w) == 0) h.link = .{ v, w };
                if (n.nvmlDeviceGetMaxPcieLinkGeneration(d, &v) == 0 and n.nvmlDeviceGetMaxPcieLinkWidth(d, &w) == 0) h.link_most = .{ v, w };
            },
            .amd => |*p| {
                const d = p.slice();
                h.driver = "amdgpu";
                if (facts.number(u32, "{s}/vcn_busy_percent", .{d})) |v| h.decode = @floatFromInt(@min(100, v));
                h.link = linkOf(d, "current");
                h.link_most = linkOf(d, "max");
                for (0..24) |i| {
                    if (facts.number(u32, "{s}/hwmon/hwmon{d}/temp1_input", .{ d, i }) == null) continue;
                    const hz = [_]?u64{ facts.number(u64, "{s}/hwmon/hwmon{d}/freq1_input", .{ d, i }), facts.number(u64, "{s}/hwmon/hwmon{d}/freq2_input", .{ d, i }) };
                    if (hz[0]) |v| h.clock = @floatFromInt(v / 1_000_000);
                    if (hz[1]) |v| h.memory_clock = @floatFromInt(v / 1_000_000);
                    if (facts.number(u32, "{s}/hwmon/hwmon{d}/pwm1", .{ d, i })) |v| h.fan = @as(f32, @floatFromInt(@min(v, 255))) * 100 / 255;
                    if (facts.number(u64, "{s}/hwmon/hwmon{d}/power1_cap", .{ d, i })) |v| h.watts_most = @floatFromInt(v / 1_000_000);
                    break;
                }
            },
        }
    }

    fn linkOf(d: []const u8, comptime which: []const u8) [2]u32 {
        var b: [64]u8 = undefined;
        const t = facts.line(&b, "{s}/" ++ which ++ "_link_speed", .{d}) orelse return .{ 0, 0 };
        const speeds = [_][]const u8{ "2.5 ", "5.0 ", "8.0 ", "16.0 ", "32.0 ", "64.0 " };
        const gen: u32 = for (speeds, 1..) |s, i| {
            if (std.mem.startsWith(u8, t, s)) break @intCast(i);
        } else 0;
        return .{ gen, facts.number(u32, "{s}/" ++ which ++ "_link_width", .{d}) orelse 0 };
    }
};

const testing = std.testing;

/// A made-up /proc and /sys.
const Fake = struct {
    root: sys.Path,
    arena: std.heap.ArenaAllocator,
    board: Board,

    fn make(name: []const u8) !*Fake {
        const f = try testing.allocator.create(Fake);
        f.root = try zui.os.private_file.testing_dir.make(name);
        f.arena = .init(testing.allocator);
        const a = f.arena.allocator();
        f.board = .init(testing.allocator, null, .{ .proc = try a.print("{s}/proc", .{f.root.slice()}), .sys = try a.print("{s}/sys", .{f.root.slice()}) });
        return f;
    }
    fn deinit(f: *Fake) void {
        f.board.deinit();
        zui.os.private_file.testing_dir.removeTree(f.root.slice()) catch {};
        f.arena.deinit();
        testing.allocator.destroy(f);
    }
    fn put(f: *Fake, rel: []const u8, data: []const u8) !void {
        const p = try sys.Path.join(&.{ f.root.slice(), rel });
        try sys.makePath(p.parent().?, 0o700);
        try zui.os.private_file.replaceQuick(p.slice(), data);
    }
    fn link(f: *Fake, rel: []const u8, to: [*:0]const u8) !void {
        const p = try sys.Path.join(&.{ f.root.slice(), rel });
        try sys.makePath(p.parent().?, 0o700);
        _ = try sys.check(linux.symlink(to, p.z()));
    }
};

test "processor: caches of two parts, load, and switches in a second" {
    const f = try Fake.make("watchtower-board-1");
    defer f.deinit();
    const a = f.arena.allocator();
    // Nothing there at all.
    const none = try f.board.cpu(a);
    try testing.expect(none.load == null and none.l3 == 0 and none.switches.sum == null and none.governor.len == 0);
    for (0..4) |i| {
        try f.put(try a.print("sys/devices/system/cpu/cpu{d}/cache/index3/id", .{i}), if (i < 2) "0\n" else "1\n");
        try f.put(try a.print("sys/devices/system/cpu/cpu{d}/cache/index3/size", .{i}), "32768K\n");
    }
    try f.put("sys/devices/system/cpu/cpu0/cpufreq/scaling_governor", "schedutil\n");
    try f.put("sys/class/misc/kvm/dev", "10:232\n");
    try f.put("proc/loadavg", "0.46 1.62 12.21 1/1500 4242\n");
    try f.put("proc/uptime", "29793.55 200000.10\n");
    try f.put("proc/cpuinfo", "processor\t: 0\nflags\t\t: fpu svm_lock svm\n\nprocessor\t: 1\nflags\t\t: vmx\n");
    try f.put("proc/stat", "cpu  1 2\nctxt 1000\nbtime 5\nprocesses 77\nprocs_running 3\nprocs_blocked 1\n");
    const one = try f.board.cpu(a);
    try testing.expectEqual(@as(u64, 64 << 20), one.l3);
    try testing.expectEqual([3]f32{ 0.46, 1.62, 12.21 }, one.load.?);
    try testing.expectEqual(@as(u64, 29793), one.up);
    try testing.expectEqualStrings("AMD-V", one.virt);
    try testing.expect(one.virt_on);
    try testing.expectEqual([2]?u32{ 3, 1 }, [2]?u32{ one.running, one.blocked });
    try testing.expect(std.math.isNan(one.switches.each));
    try f.put("proc/stat", "cpu  1 2\nctxt 1500\nprocs_running 1\nprocs_blocked 0\n");
    var two = try f.board.cpu(a);
    follow(&one, &two, std.time.ns_per_s / 2);
    try testing.expectEqual(@as(f32, 1000), two.switches.each);
    // A look long ago says nothing of now.
    two.switches.each = nan;
    follow(&one, &two, 60 * std.time.ns_per_s);
    try testing.expect(std.math.isNan(two.switches.each));
}

test "memory: the cache and every swap" {
    const f = try Fake.make("watchtower-board-2");
    defer f.deinit();
    const a = f.arena.allocator();
    try f.put("proc/meminfo", "MemTotal: 9 kB\nSwapCached: 7 kB\nCached:          1048576 kB\nDirty:             512 kB\n");
    try f.put("proc/vmstat", "pgfault 900\npgmajfault 12\n");
    try f.put("proc/swaps", "Filename\t\t\t\tType\t\tSize\t\tUsed\t\tPriority\n/var/swapfile                           file\t\t8388604\t\t0\t\t-2\n/dev/zram0                              partition\t8388604\t\t0\t\t100\n");
    const h = try f.board.memory(a);
    try testing.expectEqual(@as(f32, 1), h.cached);
    try testing.expectEqual(@as(f32, 0.5 / 1024.0), h.dirty);
    try testing.expectEqual(@as(u64, 12), h.faults.sum.?);
    try testing.expectEqualStrings("/var/swapfile, /dev/zram0", h.swaps);
}

test "graphics: a card that tells through files" {
    const f = try Fake.make("watchtower-board-3");
    defer f.deinit();
    const d = "sys/class/drm/card1/device/";
    try f.put(d ++ "gpu_busy_percent", "7\n");
    try f.put(d ++ "current_link_speed", "8.0 GT/s PCIe\n");
    try f.put(d ++ "current_link_width", "16\n");
    try f.put(d ++ "max_link_speed", "16.0 GT/s PCIe\n");
    try f.put(d ++ "max_link_width", "16\n");
    try f.put(d ++ "hwmon/hwmon4/temp1_input", "46000\n");
    try f.put(d ++ "hwmon/hwmon4/freq1_input", "1845000000\n");
    try f.put(d ++ "hwmon/hwmon4/freq2_input", "1124000000\n");
    try f.put(d ++ "hwmon/hwmon4/pwm1", "51\n");
    try f.put(d ++ "hwmon/hwmon4/power1_cap", "245000000\n");
    const h = try f.board.graphics(f.arena.allocator());
    try testing.expectEqualStrings("amdgpu", h.driver);
    try testing.expectEqual([4]f32{ 1845, 1124, 20, 245 }, [4]f32{ h.clock, h.memory_clock, h.fan, h.watts_most });
    try testing.expectEqual([2]u32{ 3, 16 }, h.link);
    try testing.expectEqual([2]u32{ 4, 16 }, h.link_most);
    try testing.expect(std.math.isNan(h.decode));
}

test "disk: each file system once, real disks only, and how long a request took" {
    const f = try Fake.make("watchtower-board-4");
    defer f.deinit();
    const a = f.arena.allocator();
    try f.put("proc/self/mountinfo",
        \\22 1 0:30 / / rw shared:1 - btrfs /dev/disk0p2 rw
        \\23 22 0:5 / /proc rw - proc proc rw
        \\24 22 0:30 /home /tmp rw shared:2 - btrfs /dev/disk0p2 rw
        \\25 22 0:30 /x /usr rw - btrfs /dev/disk0p2 rw
        \\26 22 0:30 /y /var rw - btrfs /dev/disk0p2 rw
        \\27 22 8:1 / /made\040up\040folder rw - ext4 /dev/sdz1 rw
        \\28 22 7:0 / /snap rw - squashfs /dev/loop0 ro
        \\
    );
    try f.put("sys/class/block/disk0p2/partition", "2\n");
    try f.put("sys/block/disk0/queue/scheduler", "none [mq-deadline] kyber\n");
    try f.put("sys/block/disk0/inflight", "       2        1\n");
    try f.put("sys/block/disk0/stat", "  100 5 800 40 200 6 900 60 0 50 100\n");
    try f.put("sys/block/disk0/device/model", "Made-up SSD   \n");
    try f.put("sys/block/disk0/size", "1953525168\n");
    try f.put("sys/block/disk0/device/hwmon3/temp1_input", "41850\n");
    try f.put("sys/block/sr0/device/model", "Reader\n");
    try f.put("sys/block/sr0/size", "0\n");
    try f.put("sys/block/zram0/size", "100\n");
    var one = try f.board.disk(a);
    // "/made up folder" isn't there, so its size isn't known.
    try testing.expectEqual(@as(usize, 1), one.systems.len);
    try testing.expectEqualStrings("/, /tmp, /usr", one.systems[0].at);
    try testing.expect(one.systems[0].all >= one.systems[0].used and one.systems[0].used > 0);
    try testing.expectEqual(@as(usize, 1), one.drives.len);
    try testing.expectEqualStrings("Made-up SSD", one.drives[0].model);
    try testing.expectApproxEqAbs(@as(f32, 1000.2), one.drives[0].size, 0.1);
    try testing.expectApproxEqAbs(@as(f32, 41.85), one.drives[0].heat, 0.01);
    try testing.expectEqual(Health{}, one.drives[0].health);
    try testing.expectEqualStrings("/made up folder", try plain(a, "/made\\040up\\040folder"));

    // The latency stays as it was last seen when nothing is asked.
    one = .{ .reads = .{ .sum = 100 }, .writes = .{ .sum = 200 }, .spent = .{ .sum = 100 } };
    var two: Hard = .{ .reads = .{ .sum = 130 }, .writes = .{ .sum = 210 }, .spent = .{ .sum = 120 } };
    follow(&one, &two, std.time.ns_per_s);
    try testing.expectApproxEqAbs(@as(f32, 0.5), two.latency, 0.001);
    var three = two;
    three.latency = nan;
    follow(&two, &three, std.time.ns_per_s);
    try testing.expectApproxEqAbs(@as(f32, 0.5), three.latency, 0.001);
    try testing.expectEqual(@as(f32, 0), three.reads.each);
}

test "numbers near the end of what a computer counts to, and words that are none" {
    const f = try Fake.make("watchtower-board-7");
    defer f.deinit();
    const a = f.arena.allocator();
    const most = "18446744073709551615";
    try f.put("sys/devices/system/cpu/cpu0/cache/index3/id", "0\n");
    try f.put("sys/devices/system/cpu/cpu0/cache/index3/size", most ++ "K\n");
    try f.put("sys/devices/system/cpu/cpu1/cache/index3/id", "1\n");
    try f.put("sys/devices/system/cpu/cpu1/cache/index3/size", most ++ "K\n");
    try f.put("proc/loadavg", "inf nan 1e39 1/1500 4242\n");
    try testing.expectEqual(null, (try f.board.cpu(a)).load);
    try f.put("proc/meminfo", "Cached: " ++ most ++ " kB\nDirty: " ++ most ++ " kB\n");
    try testing.expect(std.math.isFinite((try f.board.memory(a)).cached));
    try f.put("proc/self/mountinfo", "22 1 0:30 / / rw shared:1 - ext4 /dev/disk0p2 rw\n");
    try f.put("sys/block/disk0p2/inflight", "4294967295 4294967295\n");
    try f.put("sys/block/disk0p2/stat", "1 2 3 " ++ most ++ " 5 6 7 " ++ most ++ "\n");
    try testing.expectEqual(@as(?u32, std.math.maxInt(u32)), (try f.board.disk(a)).in_flight);
    // A card that is off, and one whose sensor is broken.
    try f.put("proc/net/route", "Iface\tDestination\nlo\t00000000\t010200C0\t0003\t0\t0\t100\t00000000\n");
    try f.put("sys/class/net/lo/speed", "4294967295\n");
    try testing.expectEqual(@as(u32, 0), (try f.board.network(a, &.{}, null)).hard.speed);
    try f.put("sys/block/disk0p2/device/model", "Made-up SSD\n");
    try f.put("sys/block/disk0p2/size", "9\n");
    try f.put("sys/block/disk0p2/device/hwmon3/temp1_input", "2147483647\n");
    try testing.expect(std.math.isNan((try f.board.disk(a)).drives[0].heat));
    try f.put("sys/block/disk0p2/queue/scheduler", "none] [kyber]\n");
    try testing.expectEqualStrings("kyber", (try f.board.disk(a)).scheduler);
}

test "network: the counters, and whose the connections are" {
    const f = try Fake.make("watchtower-board-5");
    defer f.deinit();
    const a = f.arena.allocator();
    // The real "lo" answers with its address; the rest is made up.
    try f.put("proc/net/route", "Iface\tDestination\tGateway \tFlags\tRefCnt\tUse\tMetric\nlo\t00000000\t010200C0\t0003\t0\t0\t100\t00000000\nlo\t000200C0\t00000000\t0001\t0\t0\t100\t00FFFFFF\n");
    try f.put("sys/class/net/lo/mtu", "1500\n");
    try f.put("sys/class/net/lo/speed", "-1\n");
    try f.put("sys/class/net/lo/wireless/x", "");
    try f.put("proc/net/wireless", "Inter-| sta-|\n face | tus |\n    lo: 0000   57.  -53.  -256        0      0\n");
    for ([_][]const u8{ "rx_packets", "tx_packets", "rx_dropped", "tx_dropped", "rx_errors", "tx_errors" }, 1..) |n, i| try f.put(try a.print("sys/class/net/lo/statistics/{s}", .{n}), try a.print("{d}\n", .{i}));
    const head = "  sl  local_address rem_address   st\n";
    const rest = " 00000000:00000000 00:00000000 00000000  1000        0 ";
    const tcp = head ++
        "   0: 070200C0:C350 010200C0:01BB 01" ++ rest ++ "500 1\n" ++
        "   1: 070200C0:C351 010200C0:01BB 01" ++ rest ++ "501 1\n" ++
        "   2: 0100007F:C352 0100007F:0050 01" ++ rest ++ "502 1\n" ++
        "   3: 00000000:0016 00000000:0000 0A" ++ rest ++ "503 1\n" ++
        "   4: 070200C0:C353 090200C0:0016 01" ++ rest ++ "504 1\n" ++
        // Told of twice: the table changed while it was read.
        "   5: 070200C0:C351 010200C0:01BB 01" ++ rest ++ "501 1\n";
    try f.put("proc/net/tcp", tcp);
    try f.link("proc/60/fd/3", "socket:[500]");
    try f.link("proc/60/fd/4", "socket:[501]");
    const pids = [_]u32{ 60, 61, 62 };
    var d = try f.board.network(a, &pids, null);
    try testing.expectEqualStrings("127.0.0.1", d.hard.local);
    try testing.expectEqualStrings("192.0.2.1", d.hard.gateway);
    try testing.expectEqual(@as(i32, -53), d.hard.signal);
    try testing.expectEqual(@as(u32, 0), d.hard.speed);
    try testing.expectEqual([2]u64{ 3, 4 }, d.hard.dropped.?);
    try testing.expectEqual(@as(usize, 2), d.hard.talks.len);
    try testing.expectEqualDeep(Talk{ .pid = 60, .remote = "192.0.2.1:443", .times = 2 }, d.hard.talks[0]);
    try testing.expectEqualDeep(Talk{ .pid = 0, .remote = "192.0.2.9:22" }, d.hard.talks[1]);
    try testing.expectEqual([2]u32{ 1, 3 }, [2]u32{ d.refused.count, d.refused.of });

    // One that may see more tells whose the last one is; once it is known nobody is asked again.
    var ends: [2]sys.fd_t = undefined;
    _ = try sys.check(linux.socketpair(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0, &ends));
    const sees = try Fake.make("watchtower-board-6");
    defer sees.deinit();
    try sees.put("proc/net/none", "");
    try sees.link("proc/61/fd/9", "socket:[504]");
    try sees.put("proc/61/net/tcp", tcp);
    try sys.setNonblocking(ends[0], true);
    const t = try std.Thread.spawn(.{}, detail.serve, .{ testing.allocator, ends[1], sees.board.roots });
    var stop: std.atomic.Value(bool) = .init(false);
    d = try f.board.network(a, &pids, .{ .fd = &ends[0], .stop = &stop });
    try testing.expectEqual(@as(u32, 61), d.hard.talks[1].pid);
    try testing.expect(!d.refused.any());
    sys.close(ends[0]);
    t.join();
    sys.close(ends[1]);
    d = try f.board.network(a, &pids, null);
    try testing.expectEqual(@as(u32, 61), d.hard.talks[1].pid);
    // A new one is looked for.
    try f.put("proc/net/tcp6", head ++ "   0: B80D0120000000000000000001000000:C353 B80D0120000000000100000002000000:0050 01" ++ rest ++ "505 1\n");
    try f.link("proc/62/fd/3", "socket:[505]");
    d = try f.board.network(a, &pids, null);
    try testing.expectEqual(@as(usize, 3), d.hard.talks.len);
    try testing.expectEqual(@as(u32, 62), d.hard.talks[1].pid);
}
