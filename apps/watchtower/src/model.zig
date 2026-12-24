//! What Watchtower knows: the apps, their processes, and every second of the last hour. The whole
//! PC's numbers are kept as they are; what each app and process used is kept as what changed, so
//! an hour of a few hundred of them is a megabyte or two, and any second can still be looked at.

const std = @import("std");
const read = @import("read.zig");
const tidy = @import("tidy.zig").tidy;

/// Seconds kept: an hour, and a little to hold a picture still in.
pub const keep = 3720;

/// In place of a processor thread's percent, when it isn't known.
pub const unknown: u8 = 255;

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

/// What is known of an app or a process each second; the first five are the `Metric`s.
pub const Part = enum(u3) {
    cpu,
    mem,
    gpu,
    disk,
    net,
    /// Of `disk`, what was read.
    read,
    /// Of `net`, what came in.
    down,
    threads,

    pub const count = 8;
};
pub const Values = [Part.count]f32;

/// What is known of the whole PC each second; the first five are the `Metric`s. What can't be read
/// is NaN.
pub const Fact = enum(u5) {
    cpu,
    mem,
    gpu,
    disk,
    net,
    read,
    down,
    /// GHz.
    clock,
    /// °C.
    heat,
    /// GB.
    swap,
    /// GB of the graphics card's own.
    vram,
    gpu_heat,
    watts,
    /// Percent of what the card has for playing video, and for recording it.
    decode,
    encode,
    /// The processor's; only `keeper.zig` can read it.
    cpu_watts,
    /// Percent of the last ten seconds in which something waited for it.
    stall_cpu,
    stall_mem,
    stall_io,

    pub const count = 19;
};
pub const Facts = [Fact.count]f32;

/// How a second is known.
pub const Origin = enum(u8) {
    /// Not at all: the PC slept, or nobody looked.
    none,
    /// While the window was closed (`recorder.zig`): the whole PC and the apps, but no processes.
    recorded,
    live,
};

pub const State = enum(u8) {
    running,
    sleeping,
    /// Waits for a disk, or something as slow.
    waiting,
    stopped,

    pub fn words(s: State) []const u8 {
        return switch (s) {
            .running => "Running",
            .sleeping => "Sleeping",
            .waiting => "Disk wait",
            .stopped => "Stopped",
        };
    }
};

/// What an app or a process is called, and what it is. All of it may change while it lives: a
/// shell becomes what it starts, and who loses its parent gets another.
pub const Known = struct {
    name: []const u8 = "",
    words: []const u8 = "",
    cmd: []const u8 = "",
    user: []const u8 = "",
    group: []const u8 = "",
    pid: u32 = 0,
    parent: u32 = 0,
    started: i64 = 0,

    /// These it owns. The others are lent, and stay.
    const own = .{ "name", "cmd", "group" };

    fn same(a: *const Known, b: *const Known) bool {
        inline for (@typeInfo(Known).@"struct".field_names) |f| {
            const x = @field(a, f);
            const y = @field(b, f);
            if (!(if (@TypeOf(x) == []const u8) std.mem.eql(u8, x, y) else x == y)) return false;
        }
        return true;
    }
    fn dupe(k: Known, gpa: std.mem.Allocator) error{OutOfMemory}!Known {
        var out = k;
        out.name = try gpa.dupe(u8, k.name);
        errdefer gpa.free(out.name);
        out.cmd = try gpa.dupe(u8, k.cmd);
        errdefer gpa.free(out.cmd);
        out.group = try gpa.dupe(u8, k.group);
        return out;
    }
    fn free(k: *const Known, gpa: std.mem.Allocator) void {
        inline for (own) |f| gpa.free(@field(k, f));
    }
};

/// An app, or one process. What `Known` has too is of the second that is looked at: now, or the one
/// given to `Model.lookAt`.
pub const Item = struct {
    /// Stays the same while it lives, and is never another's.
    id: u64,
    /// Its name in the log; never given again.
    no: u32 = 0,
    name: []const u8,
    /// What a process does, in a few plain words, or "".
    words: []const u8 = "",
    /// An icon's name or file, or "".
    icon: []const u8 = "",
    /// How it was started: a process's words, spaces between.
    cmd: []const u8 = "",
    user: []const u8 = "",
    /// Its control group, or "".
    group: []const u8 = "",
    /// The app a process belongs to; null for an app.
    app: ?*Item = null,
    pid: u32 = 0,
    /// The process that started it.
    parent: u32 = 0,
    /// When it started: wall clock, seconds. For an app, its oldest process.
    started: i64 = 0,
    state: State = .sleeping,
    nice: i8 = 0,
    /// A process has its app's.
    kind: read.Kind = .app,
    /// It is only a part of that one, by its id; 0 for all others.
    of: u64 = 0,
    /// It is another user's: some of it can't be read.
    foreign: bool = false,
    wrapper: bool = false,
    alive: bool = true,
    /// Processes in the app now.
    parts: u32 = 0,
    /// The first and the last second it was there.
    from: u64 = 0,
    seen: u64 = 0,
    /// Now.
    v: Values = @splat(0),
    /// What the log says it has.
    logged: Values = @splat(0),
    /// At the second looked back at (`Model.lookAt`).
    then: Values = @splat(0),
    /// `v`, slower: lists don't jump about.
    calm: Values = @splat(0),
    now: Known = .{},
    /// What it was before, oldest first.
    past: std.ArrayList(Past) = .empty,
    /// What it was last sorted by (`app.zig`).
    rank: f32 = 0,
    /// Only read when someone looks (`read.Extra`).
    extra: read.Extra = .{},

    /// `until` is the last second it was so.
    const Past = struct { until: u64, k: Known };
    /// One that is something else all the time is remembered only so far.
    const most_past = 16;

    fn at(i: *const Item, t: u64) *const Known {
        for (i.past.items) |*was| if (t <= was.until) return &was.k;
        return &i.now;
    }
    fn show(i: *Item, k: *const Known) void {
        inline for (@typeInfo(Known).@"struct".field_names) |f| @field(i, f) = @field(k, f);
    }

    pub fn metric(i: *const Item, m: Metric) f32 {
        return i.v[@backingInt(m)];
    }
};

/// Half a minute of what changed. Its first second has everybody in it, so nothing before it is
/// needed.
const Block = struct {
    const seconds = 30;
    /// The number of this block: its first second is `number * seconds`.
    number: u64 = std.math.maxInt(u64),
    bytes: std.ArrayList(u8) = .empty,
    /// Where each second ends in `bytes`.
    ends: [seconds]u32 = @splat(0),
};

pub const Model = struct {
    gpa: std.mem.Allocator,
    apps: std.ArrayList(*Item) = .empty,
    procs: std.ArrayList(*Item) = .empty,
    /// By `Item.no`.
    byNo: std.AutoHashMapUnmanaged(u32, *Item) = .empty,
    next_no: u32 = 1,
    /// By `Item.id`.
    ids: std.AutoHashMapUnmanaged(u64, *Item) = .empty,
    /// Items forgotten so far: what points at one has to look again when this changes.
    dropped: u64 = 0,
    /// Second `t` is at `t % keep`.
    facts: []Half,
    walls: []i64,
    origins: []Origin,
    /// Percent of each processor thread, `threads` of them for each second.
    cores: []u8 = &.{},
    threads: u32 = 0,
    disks: std.ArrayList(Disk) = .empty,
    blocks: [keep / Block.seconds + 2]Block = @splat(.{}),
    /// The number of the newest second; the first is 1.
    now: u64 = 0,
    /// The second every item's `then` is of, or 0.
    then: u64 = 0,
    machine: read.Machine = .{},
    pressure: [3]@import("facts.zig").Pressure = @splat(.{}),
    /// Each app's part of the graphics card and of the internet can be read.
    gpu_shares: bool = false,
    net_shares: bool = false,

    const Half = [Fact.count]f16;

    /// What one disk moved each second, MB; NaN while it wasn't there.
    const Disk = struct {
        name: []const u8,
        /// The last second it was there.
        seen: u64,
        /// Read and written; second `t` is at `t % keep`.
        moved: *[keep][2]f16,
    };

    pub fn init(gpa: std.mem.Allocator) error{OutOfMemory}!Model {
        const facts = try gpa.alloc(Half, keep);
        errdefer gpa.free(facts);
        @memset(facts, @splat(std.math.nan(f16)));
        const walls = try gpa.alloc(i64, keep);
        errdefer gpa.free(walls);
        @memset(walls, 0);
        const origins = try gpa.alloc(Origin, keep);
        @memset(origins, .none);
        return .{ .gpa = gpa, .facts = facts, .walls = walls, .origins = origins };
    }

    pub fn deinit(m: *Model) void {
        for ([_]*std.ArrayList(*Item){ &m.apps, &m.procs }) |l| {
            for (l.items) |i| m.drop(i);
            l.deinit(m.gpa);
        }
        m.byNo.deinit(m.gpa);
        m.ids.deinit(m.gpa);
        for (&m.blocks) |*b| b.bytes.deinit(m.gpa);
        m.gpa.free(m.facts);
        m.gpa.free(m.walls);
        m.gpa.free(m.origins);
        m.gpa.free(m.cores);
        for (m.disks.items) |d| m.dropDisk(d);
        m.disks.deinit(m.gpa);
    }

    fn dropDisk(m: *Model, d: Disk) void {
        m.gpa.free(d.name);
        m.gpa.destroy(d.moved);
    }

    fn drop(m: *Model, i: *Item) void {
        _ = m.byNo.remove(i.no);
        _ = m.ids.remove(i.id);
        m.gpa.free(i.icon);
        i.now.free(m.gpa);
        for (i.past.items) |*was| was.k.free(m.gpa);
        i.past.deinit(m.gpa);
        m.gpa.destroy(i);
        m.dropped += 1;
    }

    /// A new item with copies of its words.
    pub fn add(m: *Model, to: *std.ArrayList(*Item), item: Item) error{OutOfMemory}!*Item {
        try to.ensureUnusedCapacity(m.gpa, 1);
        try m.byNo.ensureUnusedCapacity(m.gpa, 1);
        try m.ids.ensureUnusedCapacity(m.gpa, 1);
        const i = try m.gpa.create(Item);
        errdefer m.gpa.destroy(i);
        i.* = item;
        i.icon = try m.gpa.dupe(u8, item.icon);
        errdefer m.gpa.free(i.icon);
        inline for (@typeInfo(Known).@"struct".field_names) |f| @field(i.now, f) = @field(item, f);
        i.now = try i.now.dupe(m.gpa);
        i.show(&i.now);
        i.no = m.next_no;
        m.next_no += 1;
        i.from = m.now;
        i.seen = m.now;
        to.appendAssumeCapacity(i);
        m.byNo.putAssumeCapacity(i.no, i);
        m.ids.putAssumeCapacity(i.id, i);
        return i;
    }

    /// The next second, with nothing known of it yet.
    fn turn(m: *Model, wall_: i64) void {
        m.now += 1;
        const k = m.now % keep;
        m.facts[k] = @splat(std.math.nan(f16));
        m.walls[k] = wall_;
        m.origins[k] = .none;
        @memset(m.cores[k * m.threads ..][0..m.threads], unknown);
        for (m.disks.items) |*d| d.moved[k] = @splat(std.math.nan(f16));
    }

    /// Lets `n` seconds go by that nobody knows, before one at `wall_`. More than are kept are as many
    /// as are kept.
    pub fn skip(m: *Model, n: u32, wall_: i64) error{OutOfMemory}!void {
        const all = @min(n, keep);
        for (0..all) |i| {
            m.turn(wall_ - @as(i64, @intCast(all - i)));
            try m.settle();
        }
    }

    /// Takes in one second.
    pub fn take(m: *Model, s: *const read.Sample) error{OutOfMemory}!void {
        try m.skip(s.missed, s.wall);
        m.turn(s.wall);
        const k = m.now % keep;
        m.origins[k] = s.origin;
        for (&m.facts[k], s.facts) |*to, v| to.* = half(v);
        if (s.cores.len > m.threads) try m.widen(@intCast(s.cores.len));
        @memcpy(m.cores[k * m.threads ..][0..s.cores.len], s.cores);
        for (s.disks) |x| {
            const d = m.diskOf(x.name) orelse try m.addDisk(x.name);
            d.moved[k] = .{ half(x.read), half(x.wrote) };
            d.seen = m.now;
        }
        m.machine = s.machine;
        m.pressure = s.pressure;
        m.gpu_shares = s.gpu_shares;
        m.net_shares = s.net_shares;
        const Place = struct { app: *Item, k: Known };
        const places = try m.gpa.alloc(Place, s.apps.len);
        defer m.gpa.free(places);
        for (s.apps, places) |a, *place| {
            const i = m.ids.get(a.id) orelse try m.add(&m.apps, .{ .id = a.id, .name = a.name, .icon = a.icon, .kind = a.kind, .of = a.of });
            if (i.icon.len == 0) i.icon = try m.gpa.dupe(u8, a.icon);
            i.parts = a.parts;
            i.state = if (i.kind.bare()) .sleeping else .stopped;
            i.extra = .{};
            i.v = a.v;
            i.seen = m.now;
            place.* = .{ .app = i, .k = .{ .name = a.name, .words = if (a.words.len > 0) a.words else a.kind.words(), .group = i.now.group, .started = std.math.maxInt(i64) } };
        }
        for (s.procs) |p| {
            const place = &places[p.app];
            const app = place.app;
            const known: Known = .{ .name = p.name, .words = p.words, .cmd = p.cmd, .user = p.user, .group = p.group, .pid = p.pid, .parent = p.parent, .started = p.started };
            const i = m.ids.get(p.id) orelse try m.add(&m.procs, .{ .id = p.id, .name = known.name, .words = known.words, .cmd = known.cmd, .user = known.user, .group = known.group, .pid = known.pid, .parent = known.parent, .started = known.started });
            try m.learn(i, known);
            i.app = app;
            i.state = p.state;
            i.nice = p.nice;
            i.kind = app.kind;
            i.foreign = p.foreign;
            i.wrapper = p.wrapper;
            i.extra = p.extra;
            i.v = p.v;
            i.seen = m.now;
            // An app is as awake as its most awake process, and known by its oldest.
            if (@backingInt(p.state) < @backingInt(app.state)) app.state = p.state;
            if (p.started < place.k.started or (p.started == place.k.started and p.pid < place.k.pid)) {
                place.k.started = p.started;
                place.k.pid = p.pid;
                place.k.user = p.user;
                place.k.group = p.group;
                app.nice = p.nice;
            }
            app.extra.add(&p.extra);
        }
        for (places) |*p| try m.learn(p.app, p.k);
        try m.settle();
    }

    /// Ends a second: who isn't there any more, and all of it written down.
    fn settle(m: *Model) error{OutOfMemory}!void {
        for ([_][]const *Item{ m.apps.items, m.procs.items }) |l| for (l) |i| {
            i.alive = i.seen == m.now;
            if (!i.alive) i.v = @splat(0);
            // Quick to rise, slow to settle: about the last four seconds.
            const fresh = i.seen - i.from < 2;
            for (&i.calm, i.v) |*c, v| c.* = if (fresh or std.math.isNan(c.*)) v else c.* + (v - c.*) * 0.3;
        };
        try m.log();
        m.sweep();
        if (m.then != 0) m.lookAt(m.then);
    }

    fn diskOf(m: *const Model, name: []const u8) ?*Disk {
        for (m.disks.items) |*d| if (std.mem.eql(u8, d.name, name)) return d;
        return null;
    }
    fn addDisk(m: *Model, name: []const u8) error{OutOfMemory}!*Disk {
        try m.disks.ensureUnusedCapacity(m.gpa, 1);
        const kept = try m.gpa.dupe(u8, name);
        errdefer m.gpa.free(kept);
        const room = try m.gpa.create([keep][2]f16);
        room.* = @splat(@splat(std.math.nan(f16)));
        const d = m.disks.addOneAssumeCapacity();
        d.* = .{ .name = kept, .seen = m.now, .moved = room };
        return d;
    }
    /// MB that disk `name` read and wrote in second `t`; NaN when that isn't known.
    pub fn moved(m: *const Model, name: []const u8, t: u64) [2]f32 {
        const d = m.diskOf(name) orelse return @splat(std.math.nan(f32));
        if (t == 0 or t > m.now or t < m.oldest()) return @splat(std.math.nan(f32));
        return .{ d.moved[t % keep][0], d.moved[t % keep][1] };
    }

    /// Room for more processor threads; what is known of the others stays.
    fn widen(m: *Model, n: u32) error{OutOfMemory}!void {
        const new = try m.gpa.alloc(u8, keep * @as(usize, n));
        @memset(new, unknown);
        for (0..keep) |k| @memcpy(new[k * n ..][0..m.threads], m.cores[k * m.threads ..][0..m.threads]);
        m.gpa.free(m.cores);
        m.cores = new;
        m.threads = n;
    }

    /// Percent of processor thread `i` at second `t`, or NaN.
    pub fn core(m: *const Model, i: usize, t: u64) f32 {
        if (i >= m.threads or t < m.oldest() or t > m.now) return std.math.nan(f32);
        const v = m.cores[(t % keep) * m.threads + i];
        return if (v == unknown) std.math.nan(f32) else @floatFromInt(v);
    }

    /// The same of all of them; nothing when none is known.
    pub fn coresAt(m: *const Model, t: u64) []const u8 {
        if (t == 0 or t < m.oldest() or t > m.now) return &.{};
        return m.cores[(t % keep) * m.threads ..][0..m.threads];
    }

    /// Now `i` is `k`. What it was until now is kept, for whoever looks back.
    fn learn(m: *Model, i: *Item, k: Known) error{OutOfMemory}!void {
        if (i.now.same(&k)) return;
        try i.past.ensureUnusedCapacity(m.gpa, 1);
        const new = try k.dupe(m.gpa);
        // Nobody can look at what it was before all that is kept, or in no second at all.
        var gone: usize = 0;
        for (i.past.items) |*was| gone += @intFromBool(was.until < m.oldest());
        gone = @max(gone, (i.past.items.len + 1) -| Item.most_past);
        for (i.past.items[0..gone]) |*was| was.k.free(m.gpa);
        i.past.replaceRangeAssumeCapacity(0, gone, &.{});
        if (i.from < m.now) i.past.appendAssumeCapacity(.{ .until = m.now - 1, .k = i.now }) else i.now.free(m.gpa);
        i.now = new;
        // While a second is looked back at, `take` ends with that one.
        i.show(&i.now);
    }

    /// Writes this second down: for each item its number, which values changed, and those.
    fn log(m: *Model) error{OutOfMemory}!void {
        const number = m.now / Block.seconds;
        const b = &m.blocks[number % m.blocks.len];
        const whole = b.number != number;
        if (whole) {
            b.number = number;
            // The room of a busy hour isn't kept for the quiet ones after it.
            const before = &m.blocks[(number + m.blocks.len - 1) % m.blocks.len];
            if (b.bytes.capacity > (64 << 10) + 4 * before.bytes.items.len) b.bytes.clearAndFree(m.gpa) else b.bytes.clearRetainingCapacity();
            b.ends = @splat(0);
        }
        // Without memory for all of it the next second begins anew, with everybody in it.
        errdefer b.number = std.math.maxInt(u64);
        for ([_][]const *Item{ m.apps.items, m.procs.items }) |l| for (l) |i| {
            // One that has ended is written down once more, with nothing: it may come again.
            if (!i.alive and whole) {
                i.logged = @splat(0);
                continue;
            }
            var mask: u8 = 0;
            var out: [4 + 1 + 2 * Part.count]u8 = undefined;
            var n: usize = 5;
            for (&i.logged, i.v, 0..) |*was, v, p| {
                const same = if (p == @backingInt(Part.mem)) @abs(was.* - v) <= was.* / 400 else was.* == @as(f32, half(v)) or (std.math.isNan(was.*) and std.math.isNan(v));
                if (if (whole) v == 0 else same) {
                    if (whole) was.* = 0;
                    continue;
                }
                const h = half(v);
                was.* = h;
                mask |= @as(u8, 1) << @intCast(p);
                std.mem.writeInt(u16, out[n..][0..2], @bitCast(h), .little);
                n += 2;
            }
            if (mask == 0) continue;
            std.mem.writeInt(u32, out[0..4], i.no, .little);
            out[4] = mask;
            try b.bytes.appendSlice(m.gpa, out[0..n]);
        };
        const len: u32 = @intCast(b.bytes.items.len);
        for (b.ends[m.now % Block.seconds ..]) |*e| e.* = len;
    }

    const Change = struct { no: u32, mask: u8, v: []const u8 };
    /// The next change in `bytes` from `at` on.
    fn change(bytes: []const u8, at_: *usize) Change {
        const no = std.mem.readInt(u32, bytes[at_.*..][0..4], .little);
        const mask = bytes[at_.* + 4];
        const from = at_.* + 5;
        at_.* = from + 2 * @as(usize, @popCount(mask));
        return .{ .no = no, .mask = mask, .v = bytes[from..at_.*] };
    }

    fn blockOf(m: *const Model, t: u64) ?*const Block {
        const number = t / Block.seconds;
        const b = &m.blocks[number % m.blocks.len];
        return if (b.number == number) b else null;
    }

    /// The oldest second still known.
    pub fn oldest(m: *const Model) u64 {
        return @max(1, m.now -| (keep - 2));
    }

    /// Puts what everybody used at second `t` into their `then`, and shows what they were.
    pub fn lookAt(m: *Model, t: u64) void {
        m.then = t;
        for ([_][]const *Item{ m.apps.items, m.procs.items }) |l| for (l) |i| {
            i.then = @splat(0);
            i.show(i.at(t));
        };
        const b = m.blockOf(t) orelse return;
        const end = b.ends[t % Block.seconds];
        var i: usize = 0;
        while (i < end) {
            const c = change(b.bytes.items, &i);
            const item = m.byNo.get(c.no) orelse continue;
            apply(c, &item.then);
        }
        for ([_][]const *Item{ m.apps.items, m.procs.items }) |l| for (l) |it| {
            if (!wasThere(it, t)) it.then = @splat(0);
        };
    }

    /// No longer looks back.
    pub fn lookNow(m: *Model) void {
        m.then = 0;
        for ([_][]const *Item{ m.apps.items, m.procs.items }) |l| for (l) |i| i.show(&i.now);
    }

    fn apply(c: Change, v: *Values) void {
        var n: usize = 0;
        for (v, 0..) |*x, p| if (c.mask >> @intCast(p) & 1 != 0) {
            x.* = @as(f16, @bitCast(std.mem.readInt(u16, c.v[n..][0..2], .little)));
            n += 2;
        };
    }

    /// Whether it was there at second `t`.
    pub fn wasThere(i: *const Item, t: u64) bool {
        return i.from <= t and t <= i.seen;
    }

    /// How second `t` is known.
    pub fn origin(m: *const Model, t: u64) Origin {
        return if (t == 0 or t > m.now or t < m.oldest()) .none else m.origins[t % keep];
    }

    /// What `i` had of `metric` in each of the seconds from `first` on; NaN where that isn't known.
    pub fn trace(m: *const Model, i: *const Item, metric: Metric, first: u64, out: []f32) void {
        @memset(out, 0);
        const bit = @as(u8, 1) << @backingInt(metric);
        const before = bit - 1;
        const last = first + out.len;
        var t = first / Block.seconds * Block.seconds;
        while (t < last) : (t += Block.seconds) {
            const b = m.blockOf(t) orelse continue;
            var v: f32 = 0;
            var at_: usize = 0;
            for (0..Block.seconds) |k| {
                while (at_ < b.ends[k]) {
                    const no = std.mem.readInt(u32, b.bytes.items[at_..][0..4], .little);
                    const mask = b.bytes.items[at_ + 4];
                    if (no == i.no and mask & bit != 0) v = @as(f16, @bitCast(std.mem.readInt(u16, b.bytes.items[at_ + 5 + 2 * @as(usize, @popCount(mask & before)) ..][0..2], .little)));
                    at_ += 5 + 2 * @as(usize, @popCount(mask));
                }
                const s = t + k;
                if (s < first or s >= last or s > m.now) continue;
                const known = switch (m.origins[s % keep]) {
                    .none => false,
                    .recorded => metric == .cpu or metric == .mem,
                    .live => true,
                };
                if (!known) out[s - first] = std.math.nan(f32) else if (wasThere(i, s)) out[s - first] = v;
            }
        }
    }

    /// The whole PC's `f` at second `t`: NaN when it isn't known.
    pub fn fact(m: *const Model, f: Fact, t: u64) f32 {
        if (t == 0 or t > m.now or t < m.oldest()) return std.math.nan(f32);
        return m.facts[t % keep][@backingInt(f)];
    }

    pub fn total(m: *const Model, metric: Metric, t: u64) f32 {
        return m.fact(@fromBackingInt(@backingInt(metric)), t);
    }

    /// GB of memory not in use. In a virtual PC all there is may shrink, and what is in use is of a
    /// second that may be long gone: never less than nothing.
    pub fn available(m: *const Model, t: u64) f32 {
        const used = m.total(.mem, t);
        return if (std.math.isNan(used)) used else @max(0, m.machine.memory - used);
    }
    /// The wall clock at second `t`.
    pub fn wall(m: *const Model, t: u64) i64 {
        return m.walls[t % keep];
    }

    pub fn byId(m: *const Model, id: u64) ?*Item {
        return m.ids.get(id);
    }

    /// The process with this number at second `t`.
    pub fn byPid(m: *const Model, pid: u32, t: u64) ?*Item {
        for (m.procs.items) |p| if (p.pid == pid and wasThere(p, t)) return p;
        return null;
    }

    /// Forgets what ended before all that is kept, and the oldest of the dead when a busy build
    /// leaves thousands. A process never outlasts its app here: it was seen no later.
    fn sweep(m: *Model) void {
        const most_dead = 4000;
        var dead: usize = 0;
        for (m.procs.items) |i| dead += @intFromBool(!i.alive);
        var before = m.now -| keep;
        if (dead > most_dead) {
            // About the oldest eighth goes.
            var low: u64 = m.now;
            for (m.procs.items) |i| low = @min(low, i.seen);
            before = @max(before, low + (m.now - low) / 8 + 1);
        }
        if (before == 0 or (dead <= most_dead and m.now % 16 != 0)) return;
        for ([_]*std.ArrayList(*Item){ &m.procs, &m.apps }) |l| {
            const app = l == &m.apps;
            var n: usize = 0;
            while (n < l.items.len) {
                const i = l.items[n];
                // An app waits a moment longer: nothing may point at it any more.
                if (!i.alive and i.seen < before -| @as(u64, @intFromBool(app)) and !(app and m.has(i))) {
                    m.drop(i);
                    _ = l.swapRemove(n);
                } else n += 1;
            }
        }
        var n: usize = 0;
        while (n < m.disks.items.len) if (m.disks.items[n].seen < m.now -| keep) m.dropDisk(m.disks.swapRemove(n)) else {
            n += 1;
        };
        tidy(&m.byNo, std.hash_map.AutoContext(u32){});
        tidy(&m.ids, std.hash_map.AutoContext(u64){});
    }

    fn has(m: *const Model, app: *const Item) bool {
        for (m.procs.items) |p| if (p.app == app) return true;
        return false;
    }
};

/// Half floats: three digits are more than is ever shown.
pub fn half(v: f32) f16 {
    return if (std.math.isNan(v)) std.math.nan(f16) else @floatCast(@min(v, 60000));
}

const testing = std.testing;

/// One made-up second: `n` processes of one app, each with something of its own.
fn second(out: *read.Sample, n: usize, t: u64) !void {
    _ = out.arena.reset(.retain_capacity);
    out.* = .{ .arena = out.arena };
    const a = out.arena.allocator();
    out.facts[0] = @floatFromInt(t % 100);
    out.wall = @intCast(1000 + t);
    const apps = try a.alloc(read.App, 1);
    apps[0] = .{ .id = 1 << 63 | 1, .name = "App", .icon = "", .kind = .app, .parts = @intCast(n), .v = @splat(0) };
    apps[0].v[0] = @floatFromInt(t % 7);
    const procs = try a.alloc(read.Proc, n);
    for (procs, 0..) |*p, i| {
        p.* = .{ .id = i + 1, .pid = @intCast(i + 1), .parent = 0, .app = 0, .name = "p", .started = 5, .v = @splat(0) };
        p.v[0] = @floatFromInt((t * (i + 1)) % 50);
        p.v[1] = 0.5;
        p.v[5] = @floatFromInt(i);
    }
    out.apps = apps;
    out.procs = procs;
}

test "the memory of a busy hour comes back" {
    var m: Model = try .init(testing.allocator);
    defer m.deinit();
    var s: read.Sample = .{ .arena = .init(testing.allocator) };
    defer s.arena.deinit();
    var held: [2]usize = @splat(0);
    for (&held, [_]usize{ 700, 3 }) |*h, n| {
        for (0..keep + 2 * Block.seconds) |_| {
            try second(&s, n, m.now + 1);
            try m.take(&s);
        }
        for (&m.blocks) |*b| h.* += b.bytes.capacity;
    }
    try testing.expect(held[0] > 10 << 20);
    try testing.expect(held[1] < held[0] / 8);
}

test "eight times as many processes take about eight times as long" {
    var took: [2]u64 = undefined;
    for (&took, [_]usize{ 1000, 8000 }) |*best, n| {
        var m: Model = try .init(testing.allocator);
        defer m.deinit();
        var s: read.Sample = .{ .arena = .init(testing.allocator) };
        defer s.arena.deinit();
        best.* = std.math.maxInt(u64);
        for (1..7) |t| {
            try second(&s, n, t);
            // Not in the order of the last second: nothing is found next to the one before it.
            std.mem.reverse(read.Proc, s.procs[0 .. n - t]);
            const from = busy();
            try m.take(&s);
            if (t > 1) best.* = @min(best.*, busy() - from);
        }
    }
    // With each looked for among all of them it was sixty-four times.
    try testing.expect(took[1] < 30 * took[0]);
}

/// The processor's time this thread has had, ns: others at work don't count.
fn busy() u64 {
    var t: std.os.linux.timespec = undefined;
    _ = std.os.linux.clock_gettime(.THREAD_CPUTIME_ID, &t);
    return @as(u64, @intCast(t.sec)) * std.time.ns_per_s + @as(u64, @intCast(t.nsec));
}

test "every second of the last hour can be looked at again" {
    var m: Model = try .init(testing.allocator);
    defer m.deinit();
    var s: read.Sample = .{ .arena = .init(testing.allocator) };
    defer s.arena.deinit();
    for (1..5001) |t| {
        // The third process ends half way.
        try second(&s, if (t < 3000) 3 else 2, t);
        try m.take(&s);
    }
    try testing.expectEqual(@as(usize, 3), m.procs.items.len);
    for ([_]u64{ 5000, 4999, 4000, 2999, 3000, 1300, 1319 }) |t| {
        m.lookAt(t);
        for (m.procs.items) |p| {
            const there = Model.wasThere(p, t);
            try testing.expectEqual(t < 3000 or p.pid < 3, there);
            try testing.expectEqual(if (there) @as(f32, @floatFromInt((t * p.pid) % 50)) else 0, p.then[0]);
            if (there) try testing.expectEqual(@as(f32, 0.5), p.then[1]);
            if (there) try testing.expectEqual(@as(f32, @floatFromInt(p.pid - 1)), p.then[5]);
        }
        try testing.expectEqual(@as(f32, @floatFromInt(t % 7)), m.apps.items[0].then[0]);
        try testing.expectEqual(@as(f32, @floatFromInt(t % 100)), m.total(.cpu, t));
        try testing.expectEqual(@as(i64, @intCast(1000 + t)), m.wall(t));
    }
    // The same through a trace, over several blocks.
    var out: [400]f32 = undefined;
    const third = for (m.procs.items) |p| {
        if (p.pid == 3) break p;
    } else unreachable;
    m.trace(third, .cpu, 2800, &out);
    for (out, 2800..) |v, t| try testing.expectEqual(if (t < 3000) @as(f32, @floatFromInt((t * 3) % 50)) else 0, v);
    try testing.expect(std.math.isNan(m.total(.cpu, 1000)));
    // Long gone, it is forgotten.
    for (5001..7000) |t| {
        try second(&s, 2, t);
        try m.take(&s);
    }
    try testing.expectEqual(@as(usize, 2), m.procs.items.len);
}

test "an app that was closed for a while used nothing then" {
    var m: Model = try .init(testing.allocator);
    defer m.deinit();
    var s: read.Sample = .{ .arena = .init(testing.allocator) };
    defer s.arena.deinit();
    for (1..100) |t| {
        try second(&s, 3, t);
        s.apps[0].v = @splat(7);
        if (t >= 40 and t < 80) {
            s.apps = &.{};
            s.procs = &.{};
        }
        try m.take(&s);
    }
    try testing.expectEqual(@as(usize, 1), m.apps.items.len);
    var out: [99]f32 = undefined;
    m.trace(m.apps.items[0], .cpu, 1, &out);
    for (out, 1..) |v, t| try testing.expectEqual(if (t >= 40 and t < 80) @as(f32, 0) else 7, v);
    m.lookAt(45);
    try testing.expectEqual(@as(Values, @splat(0)), m.apps.items[0].then);
    m.lookAt(39);
    try testing.expectEqual(@as(Values, @splat(7)), m.apps.items[0].then);
}

test "without memory a second is lost, not the app, and the ones after it are right" {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    var s: read.Sample = .{ .arena = .init(testing.allocator) };
    defer s.arena.deinit();
    for (0..400) |at| {
        failing = .init(testing.allocator, .{});
        var m: Model = try .init(failing.allocator());
        defer m.deinit();
        for (1..28) |t| {
            try second(&s, 3 + t % 3, t);
            try m.take(&s);
        }
        failing.fail_index = failing.alloc_index + at;
        failing.resize_fail_index = failing.resize_index + at;
        var lost: usize = 0;
        for (28..36) |t| {
            try second(&s, 8 + t % 3, t);
            for (s.procs) |*p| p.name = "another name";
            m.take(&s) catch {
                lost = t;
                failing.fail_index = std.math.maxInt(usize);
                failing.resize_fail_index = std.math.maxInt(usize);
            };
        }
        try testing.expectEqual(@as(u64, 35), m.now);
        try testing.expectEqual(m.byNo.count(), m.ids.count());
        if (lost == 35) continue;
        m.lookAt(35);
        for (s.procs) |p| try testing.expectEqual(p.v, m.byId(p.id).?.then);
        if (lost == 0) return;
    }
    return error.NeverEnough;
}

test "memory that was there and is gone leaves none, never less" {
    var m: Model = try .init(testing.allocator);
    defer m.deinit();
    var s: read.Sample = .{ .arena = .init(testing.allocator) };
    defer s.arena.deinit();
    s.machine.memory = 16;
    s.fact(.mem).* = 12;
    try m.take(&s);
    try testing.expectEqual(@as(f32, 4), m.available(1));
    s.machine.memory = 8;
    s.fact(.mem).* = std.math.nan(f32);
    try m.take(&s);
    try testing.expectEqual(@as(f32, 0), m.available(1));
    try testing.expect(std.math.isNan(m.available(2)));
}

test "a build that starts thousands of processes doesn't fill the memory" {
    var m: Model = try .init(testing.allocator);
    defer m.deinit();
    var s: read.Sample = .{ .arena = .init(testing.allocator) };
    defer s.arena.deinit();
    for (1..200) |t| {
        try second(&s, 100, t);
        for (s.procs) |*p| p.id += t * 1000;
        try m.take(&s);
    }
    try testing.expect(m.procs.items.len < 4300);
    try testing.expectEqual(m.procs.items.len + 1, m.byNo.count());
    // Nor does finding one of them take longer and longer.
    const marks = @import("tidy.zig").marks;
    try testing.expect(marks(&m.byNo) <= m.byNo.capacity() / 4 and marks(&m.ids) <= m.ids.capacity() / 4);
}

test "whoever looks back sees what everybody was called and did then" {
    const Look = @import("columns.zig").Look;
    var m: Model = try .init(testing.allocator);
    defer m.deinit();
    var s: read.Sample = .{ .arena = .init(testing.allocator) };
    defer s.arena.deinit();
    const cmds = [_][]const u8{ "sh", "sh", "sleep 60", "sleep 60", "sh again" };
    for (cmds, 1..) |cmd, t| {
        try second(&s, 2, t);
        s.apps[0].name = if (t < 4) "Shell" else "Sleeper";
        s.procs[0].cmd = cmd;
        s.procs[0].name = cmd[0..2];
        s.procs[0].group = if (t < 3) "/a.slice/a.scope" else "/b.slice/b.scope";
        s.procs[0].parent = if (t < 5) 40 else 1;
        // The app's oldest process ends, and another is its first.
        s.procs[1].started = if (t < 5) 4 else 6;
        try m.take(&s);
    }
    const p = m.procs.items[0];
    const app = m.apps.items[0];
    const eyes: Look = .{ .back = true };
    // Now and then in any order, and a second that comes meanwhile.
    for ([_]usize{ 5, 1, 3, 2, 4, 1 }, 0..) |t, n| {
        m.lookAt(t);
        if (n == 3) {
            try m.take(&s);
            try testing.expectEqual(2, m.then);
        }
        try testing.expectEqualStrings(cmds[t - 1], eyes.text(p, .cmd));
        try testing.expectEqualStrings(cmds[t - 1][0..2], p.name);
        try testing.expectEqualStrings(if (t < 3) "a.slice/a.scope" else "b.slice/b.scope", eyes.text(p, .group));
        try testing.expectEqual(@as(f32, if (t < 5) 40 else 1), eyes.number(p, .ppid));
        try testing.expectEqualStrings(if (t < 4) "Shell" else "Sleeper", app.name);
        try testing.expectEqual(@as(u32, if (t < 5) 2 else 1), app.pid);
    }
    m.lookNow();
    try testing.expectEqualStrings("sh again", p.cmd);
    try testing.expectEqualStrings("Sleeper", app.name);
    // One that is another each second doesn't fill the memory; the last ones are known.
    var b: [16]u8 = undefined;
    for (0..100) |t| {
        s.procs[0].cmd = try std.fmt.bufPrint(&b, "now {d}", .{t});
        try m.take(&s);
    }
    try testing.expectEqual(Item.most_past, p.past.items.len);
    m.lookAt(m.now - 3);
    try testing.expectEqualStrings("now 96", p.cmd);
}

test "what each disk moved comes back, also of one that was pulled out" {
    var m: Model = try .init(testing.allocator);
    defer m.deinit();
    var s: read.Sample = .{ .arena = .init(testing.allocator) };
    defer s.arena.deinit();
    var both = [_]read.Moved{ .{ .name = "disk0", .read = 1, .wrote = 2 }, .{ .name = "stick", .read = 30, .wrote = 40 } };
    var cores = [_]u8{ 10, 90 };
    s.cores = &cores;
    s.disks = &both;
    try m.take(&s);
    s.disks = both[0..1];
    both[0].read = 5;
    cores[1] = 20;
    try m.take(&s);
    try testing.expectEqual([2]f32{ 1, 2 }, m.moved("disk0", 1));
    try testing.expectEqual([2]f32{ 5, 2 }, m.moved("disk0", 2));
    try testing.expectEqual([2]f32{ 30, 40 }, m.moved("stick", 1));
    try testing.expect(std.math.isNan(m.moved("stick", 2)[0]));
    for ([_]u64{ 0, 3 }) |t| {
        try testing.expect(std.math.isNan(m.moved("disk0", t)[1]));
        try testing.expectEqual(0, m.coresAt(t).len);
    }
    try testing.expect(std.math.isNan(m.moved("never seen", 1)[0]));
    try testing.expectEqualSlices(u8, &.{ 10, 90 }, m.coresAt(1));
    try testing.expectEqualSlices(u8, &.{ 10, 20 }, m.coresAt(2));
    // After an hour nothing is left of the stick.
    for (0..keep + Block.seconds) |_| try m.take(&s);
    try testing.expectEqual(1, m.disks.items.len);
    try testing.expectEqual([2]f32{ 5, 2 }, m.moved("disk0", m.now));
}
