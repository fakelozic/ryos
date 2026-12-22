//! What Watchtower knows: the apps, their processes, and two minutes of numbers for each.

const std = @import("std");
const read = @import("read.zig");

/// Seconds the picture shows.
pub const shown = 60;
/// Seconds kept: enough to hold a picture still for a minute while new seconds come in.
pub const keep = 128;

pub const Metric = enum(u3) {
    /// Percent of the whole processor.
    cpu,
    /// GB.
    mem,
    /// Percent.
    gpu,
    /// MB a second, read and written.
    disk,
    /// MB a second, in and out.
    net,

    pub const count = 5;
};

/// One number for each second kept. Half floats: three digits are more than is ever shown.
pub const Track = [keep]f16;

/// An app, or one process.
pub const Item = struct {
    /// Stays the same while it lives, and is never another's.
    id: u64,
    name: []const u8,
    /// What a process does, in a few plain words, or "".
    words: []const u8 = "",
    /// An icon's name or file, or "".
    icon: []const u8 = "",
    /// The app a process belongs to; null for an app.
    app: ?*Item = null,
    pid: u32 = 0,
    /// The process that started it.
    parent: u32 = 0,
    /// When it started: wall clock, seconds. For an app, its oldest process.
    started: i64 = 0,
    /// The desktop and the background work: they have to keep running.
    sys: bool = false,
    desktop: bool = false,
    /// Its disk use can't be read.
    no_io: bool = false,
    wrapper: bool = false,
    alive: bool = true,
    /// Processes in the app now.
    parts: u32 = 0,
    /// The last second it lived in.
    seen: u64 = 0,
    tracks: [Metric.count]Track = @splat(@splat(0)),
    /// What it was last sorted by (`view.zig`).
    rank: f32 = 0,
};

pub const Model = struct {
    gpa: std.mem.Allocator,
    apps: std.ArrayList(*Item) = .empty,
    procs: std.ArrayList(*Item) = .empty,
    totals: [Metric.count]Track = @splat(@splat(0)),
    /// The number of the newest second. Second `t` is at `t % keep` in every track.
    now: u64 = 0,
    /// The memory there is, GB.
    memory: f32 = 16,
    /// The processor's temperature, or null.
    degrees: ?f32 = null,
    /// Whether the graphics card's load can be read.
    has_gpu: bool = false,
    /// And each app's part of it.
    gpu_shares: bool = false,

    pub fn init(gpa: std.mem.Allocator) Model {
        return .{ .gpa = gpa };
    }

    pub fn deinit(m: *Model) void {
        for ([_]*std.ArrayList(*Item){ &m.apps, &m.procs }) |l| {
            for (l.items) |i| m.drop(i);
            l.deinit(m.gpa);
        }
    }

    pub fn drop(m: *Model, i: *Item) void {
        m.gpa.free(i.name);
        m.gpa.free(i.icon);
        m.gpa.destroy(i);
    }

    /// A new item with copies of `name` and `icon`.
    pub fn add(m: *Model, to: *std.ArrayList(*Item), item: Item) error{OutOfMemory}!*Item {
        try to.ensureUnusedCapacity(m.gpa, 1);
        const i = try m.gpa.create(Item);
        errdefer m.gpa.destroy(i);
        i.* = item;
        i.name = try m.gpa.dupe(u8, item.name);
        errdefer m.gpa.free(i.name);
        i.icon = try m.gpa.dupe(u8, item.icon);
        i.seen = m.now;
        to.appendAssumeCapacity(i);
        return i;
    }

    /// Begins second `now + 1`: every number of it is 0 until it is set.
    pub fn next(m: *Model) void {
        m.now += 1;
        const k = m.now % keep;
        for (&m.totals) |*t| t[k] = 0;
        for ([_][]const *Item{ m.apps.items, m.procs.items }) |l| for (l) |i| for (&i.tracks) |*t| {
            t[k] = 0;
        };
    }

    pub fn set(m: *const Model, i: *Item, metric: Metric, v: f32) void {
        i.tracks[@backingInt(metric)][m.now % keep] = half(v);
    }

    pub fn setTotal(m: *Model, metric: Metric, v: f32) void {
        m.totals[@backingInt(metric)][m.now % keep] = half(v);
    }

    /// Takes in one second.
    pub fn take(m: *Model, s: *const read.Sample) error{OutOfMemory}!void {
        m.next();
        for (&m.totals, s.total) |*t, v| t[m.now % keep] = half(v);
        m.memory = s.memory;
        m.degrees = s.degrees;
        m.has_gpu = s.gpu;
        m.gpu_shares = s.gpu_shares;
        const places = try m.gpa.alloc(*Item, s.apps.len);
        defer m.gpa.free(places);
        for (s.apps, places) |a, *place| {
            const i = find(m.apps.items, a.id) orelse try m.add(&m.apps, .{ .id = a.id, .name = a.name, .icon = a.icon, .sys = a.kind != .app, .desktop = a.kind == .desktop });
            if (!std.mem.eql(u8, i.name, a.name)) try m.rename(i, a.name);
            i.parts = a.parts;
            i.started = std.math.maxInt(i64);
            m.put(i, a.v);
            place.* = i;
        }
        // Both lists are nearly in the same order each time: look on from the last one found.
        var near: usize = 0;
        for (s.procs) |p| {
            const app = places[p.app];
            const i = blk: {
                for (0..m.procs.items.len) |k| {
                    const at_ = (near + k) % m.procs.items.len;
                    if (m.procs.items[at_].id != p.id) continue;
                    near = at_ + 1;
                    break :blk m.procs.items[at_];
                }
                break :blk try m.add(&m.procs, .{ .id = p.id, .name = p.name, .pid = p.pid, .started = p.started });
            };
            if (!std.mem.eql(u8, i.name, p.name)) try m.rename(i, p.name);
            i.words = p.words;
            i.parent = p.parent;
            i.app = app;
            i.sys = app.sys;
            i.desktop = app.desktop;
            i.no_io = p.no_io;
            i.wrapper = p.wrapper;
            app.started = @min(app.started, p.started);
            m.put(i, p.v);
        }
        for ([_][]const *Item{ m.apps.items, m.procs.items }) |l| for (l) |i| {
            i.alive = i.seen == m.now;
        };
        _ = m.sweep();
    }

    fn put(m: *const Model, i: *Item, v: read.Values) void {
        for (&i.tracks, v) |*t, x| t[m.now % keep] = half(x);
        i.seen = m.now;
    }

    fn rename(m: *Model, i: *Item, name: []const u8) error{OutOfMemory}!void {
        const new = try m.gpa.dupe(u8, name);
        m.gpa.free(i.name);
        i.name = new;
    }

    pub fn byId(m: *const Model, id: u64) ?*Item {
        return find(m.apps.items, id) orelse find(m.procs.items, id);
    }

    /// Now.
    pub fn of(m: *const Model, i: *const Item, metric: Metric) f32 {
        return at(&i.tracks[@backingInt(metric)], m.now);
    }

    pub fn total(m: *const Model, metric: Metric) f32 {
        return at(&m.totals[@backingInt(metric)], m.now);
    }

    /// Forgets what ended long enough ago to have left the picture. True if anything went. A
    /// process never outlasts its app here: it was seen no later.
    pub fn sweep(m: *Model) bool {
        var went = false;
        for ([_]*std.ArrayList(*Item){ &m.procs, &m.apps }) |l| {
            var n: usize = 0;
            while (n < l.items.len) {
                const i = l.items[n];
                if (!i.alive and m.now - i.seen > keep + @as(u64, @intFromBool(i.app == null))) {
                    m.drop(i);
                    _ = l.swapRemove(n);
                    went = true;
                } else n += 1;
            }
        }
        return went;
    }
};

fn find(l: []const *Item, id: u64) ?*Item {
    for (l) |i| if (i.id == id) return i;
    return null;
}

pub fn at(t: *const Track, second: u64) f32 {
    return t[second % keep];
}

fn half(v: f32) f16 {
    return @floatCast(std.math.clamp(if (std.math.isNan(v)) 0 else v, 0, 60000));
}

test "seconds go round, and what ended leaves after the picture has passed" {
    var m: Model = .init(std.testing.allocator);
    defer m.deinit();
    const i = try m.add(&m.procs, .{ .id = 1, .name = "one" });
    for (0..300) |n| {
        m.next();
        m.set(i, .cpu, @floatFromInt(n % 50));
        i.seen = m.now;
    }
    try std.testing.expectEqual(@as(f32, 49), m.of(i, .cpu));
    try std.testing.expectEqual(@as(f32, 0), at(&i.tracks[0], m.now - 49));
    i.alive = false;
    for (0..keep + 1) |_| {
        m.next();
        try std.testing.expect(!m.sweep());
    }
    m.next();
    try std.testing.expect(m.sweep());
    try std.testing.expectEqual(@as(usize, 0), m.procs.items.len);
}
