//! Knows what disks there are, all the time: a thread that sleeps until the disk service says something.

const std = @import("std");
const zui = @import("zui");
const frame = @import("frame");
const disks = @import("disks.zig");
const shared = frame.shared;
const udisks = shared.udisks;
const Bus = shared.bus.Bus;
const sys = zui.os.sys;
const linux = std.os.linux;

/// Files of a kind this computer can check and mend, and disks it can make ready for files. It needs a program for each.
pub const Able = struct {
    checks: std.StaticBitSet(kinds.len) = .empty,
    repairs: std.StaticBitSet(kinds.len) = .empty,
    makes: std.StaticBitSet(kinds.len) = .empty,

    const kinds = [_][]const u8{ "exfat", "vfat", "ntfs", "ext4", "ext3", "ext2", "btrfs", "xfs", "f2fs" };
    fn has(set: std.StaticBitSet(kinds.len), kind: []const u8) bool {
        for (kinds, 0..) |k, i| if (std.mem.eql(u8, k, kind)) return set.isSet(i);
        return false;
    }
    pub fn check(a: Able, kind: []const u8) bool {
        return has(a.checks, kind);
    }
    pub fn repair(a: Able, kind: []const u8) bool {
        return has(a.repairs, kind);
    }
    pub fn make(a: Able, kind: []const u8) bool {
        return has(a.makes, kind);
    }
    pub const everything: Able = .{ .checks = .full, .repairs = .full, .makes = .full };

    fn ask(bus: *Bus) Able {
        var a: Able = .{};
        for (kinds, 0..) |k, i| {
            if (can(bus, "CanCheck", k)) a.checks.set(i);
            if (can(bus, "CanRepair", k)) a.repairs.set(i);
            if (can(bus, "CanFormat", k)) a.makes.set(i);
        }
        return a;
    }
    fn can(bus: *Bus, member: []const u8, kind: []const u8) bool {
        const m = bus.call(.{ .to = udisks.service, .path = udisks.root ++ "/Manager", .interface = udisks.service ++ ".Manager", .member = member }, "s", .{kind}) catch return false;
        if (!std.mem.eql(u8, m.signature, "(bs)")) return false;
        var r = m.body();
        r.alignTo(8) catch return false;
        return r.boolean() catch false;
    }
};

/// All there is to know at one moment.
pub const Book = struct {
    arena: std.heap.ArenaAllocator,
    disks: []const disks.Disk = &.{},
    able: Able = .{},
    /// There is somebody who knows disks.
    service: bool = true,
};

pub const Watch = struct {
    gpa: std.mem.Allocator,
    env: sys.Environ,
    /// "RyOS".
    os: []const u8,
    /// Something new is in `take`.
    fd: linux.fd_t,
    bell: linux.fd_t,
    stop: std.atomic.Value(bool) = .init(false),
    /// Set from outside: how full they are, and how warm, is wanted anew.
    look: std.atomic.Value(bool) = .init(false),
    thread: ?std.Thread = null,
    mutex: zui.os.Mutex = .{},
    new: ?Book = null,

    pub fn init(gpa: std.mem.Allocator, env: sys.Environ, os: []const u8) !Watch {
        const fd = try sys.eventFd();
        errdefer sys.close(fd);
        return .{ .gpa = gpa, .env = env, .os = os, .fd = fd, .bell = try sys.eventFd() };
    }
    /// It must stay where it is from now on.
    pub fn begin(w: *Watch) !void {
        w.thread = try std.Thread.spawn(.{ .stack_size = 1 << 20 }, run, .{w});
    }
    pub fn deinit(w: *Watch) void {
        w.stop.store(true, .release);
        sys.wake(w.bell);
        if (w.thread) |t| t.join();
        if (w.new) |*n| n.arena.deinit();
        sys.close(w.fd);
        sys.close(w.bell);
    }
    pub fn again(w: *Watch) void {
        w.look.store(true, .release);
        sys.wake(w.bell);
    }
    /// The caller's from then on.
    pub fn take(w: *Watch) ?Book {
        sys.drain(w.fd);
        w.mutex.lock();
        defer w.mutex.unlock();
        defer w.new = null;
        return w.new;
    }
    fn tell(w: *Watch, b: Book) void {
        {
            w.mutex.lock();
            defer w.mutex.unlock();
            if (w.new) |*old| old.arena.deinit();
            w.new = b;
        }
        sys.wake(w.fd);
    }

    fn run(w: *Watch) void {
        // One hears what is new, the other asks: on one line the answers would get into each other's way.
        var news: Bus = .{ .gpa = w.gpa, .env = w.env, .which = .system, .stop = &w.stop, .patience = 20 * std.time.ns_per_s };
        defer news.close();
        var bus: Bus = .{ .gpa = w.gpa, .env = w.env, .which = .system, .stop = &w.stop };
        defer bus.close();
        var l: udisks.Listener = .{ .health = true };
        l.begin(&news);
        if (l.c == null) return w.gone();
        const able: Able = .ask(&bus);
        while (!w.stop.load(.acquire)) {
            l.ask(sys.monoNs());
            var fds = [_]linux.pollfd{ .{ .fd = w.bell, .events = linux.POLL.IN, .revents = 0 }, l.pollfd() };
            sys.poll(&fds, if (l.when()) |t| t -| sys.monoNs() else null) catch return;
            if (fds[0].revents != 0) {
                sys.drain(w.bell);
                if (w.look.swap(false, .acq_rel)) {
                    w.warmth(&bus);
                    l.again = sys.monoNs();
                }
            }
            const told = l.hear(w.gpa, fds[1].revents, w.env) catch |e| {
                std.log.err("the disk service (udisks) went away: {t}", .{e});
                return w.gone();
            };
            if (told) |x| {
                var b: Book = .{ .arena = x.arena, .able = able };
                const a = b.arena.allocator();
                b.disks = disks.of(a, &x.system, .{ .os = w.os, .lives = lives(a, &bus, &x.system) catch &.{} }) catch {
                    b.arena.deinit();
                    continue;
                };
                w.tell(b);
            }
        }
    }
    fn gone(w: *Watch) void {
        w.tell(.{ .arena = .init(w.gpa), .service = false });
    }
    fn face(u: *const udisks.Unit) ?[]const u8 {
        return if (!u.watch.on) null else switch (u.watch.kind) {
            .none => null,
            .ata => udisks.service ++ ".Drive.Ata",
            .nvme => udisks.service ++ ".NVMe.Controller",
        };
    }
    pub fn lives(a: std.mem.Allocator, bus: *Bus, s: *const udisks.System) ![]const disks.More.Life {
        var out: std.ArrayList(disks.More.Life) = .empty;
        for (s.units) |*u| {
            // This one only says what the service knows already, and wakes no disk.
            const m = bus.call(.{ .to = udisks.service, .path = u.path, .interface = face(u) orelse continue, .member = "SmartGetAttributes" }, "a{sv}", .{shared.bus.Empty{}}) catch continue;
            try out.append(a, disks.life(u.path, &m) catch continue);
        }
        return out.items;
    }
    /// The service reads how warm they are every ten minutes. Somebody looks at it now. A disk that sleeps is left asleep.
    fn warmth(w: *Watch, bus: *Bus) void {
        var arena: std.heap.ArenaAllocator = .init(w.gpa);
        defer arena.deinit();
        const s = udisks.system(arena.allocator(), bus) catch return;
        for (s.units) |*u| _ = bus.call(.{ .to = udisks.service, .path = u.path, .interface = face(u) orelse continue, .member = "SmartUpdate" }, "a{sv}", .{udisks.options(.{ .nowakeup = true })}) catch continue;
    }
};
