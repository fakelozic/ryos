//! The drives of the computer: USB sticks, memory cards, other disks. The system's disk service (UDisks2) knows them,
//! opens them and lets go of them; so what is done here shows in every other program, and the other way round.
//!
//! Phones and cameras stand among them, though GVfs knows those (`phones.zig`).
//!
//! `Watcher` is a thread that sleeps until the service or the kernel says something. `mount` and `eject` wait for their answers: they
//! belong on a thread of their own (`jobs.zig`).

const std = @import("std");
const zui = @import("zui");
const list = @import("list.zig");
const phones = @import("phones.zig");
const shared = @import("shared");
const fs = shared.fs;
const udisks = shared.udisks;

const Bus = shared.bus.Bus;
const Gpa = std.mem.Allocator;
const linux = std.os.linux;
const sys = zui.os.sys;
const ms = std.time.ns_per_ms;

const service = "org.freedesktop.UDisks2";
const root = "/org/freedesktop/UDisks2";
const manager = "org.freedesktop.DBus.ObjectManager";

pub const Kind = enum { usb, card, disc, disk, phone };

/// One the user can open: what a drive has on it, or one of its parts.
pub const Drive = struct {
    /// What the service calls it.
    block: []const u8,
    name: []const u8,
    kind: Kind,
    /// Where its files are; null: it isn't open.
    path: ?[:0]const u8 = null,
    /// It is encrypted, and wants its password.
    locked: bool = false,
    /// It can be taken away from the computer once it has been let go of.
    leaves: bool = false,

    /// What stands for it while it has no path: `list.isVirtual`.
    pub fn address(d: *const Drive, a: Gpa) ![]const u8 {
        return a.print("drive{s}:", .{d.block});
    }
    fn dupe(d: Drive, a: Gpa) !Drive {
        var n = d;
        n.block = try a.dupe(u8, d.block);
        n.name = try a.dupe(u8, d.name);
        if (d.path) |p| n.path = try a.dupeSentinel(u8, p, 0);
        return n;
    }
    fn same(x: *const Drive, y: *const Drive) bool {
        const paths = if (x.path) |p| y.path != null and std.mem.eql(u8, p, y.path.?) else y.path == null;
        return paths and x.kind == y.kind and x.locked == y.locked and x.leaves == y.leaves and std.mem.eql(u8, x.block, y.block) and std.mem.eql(u8, x.name, y.name);
    }
};

pub fn withoutPhones(a: Gpa, all: []const Drive) ![]const Drive {
    var out: std.ArrayList(Drive) = .empty;
    for (all) |d| if (d.kind != .phone) try out.append(a, d);
    return out.items;
}

pub fn isAddress(path: []const u8) bool {
    return std.mem.startsWith(u8, path, "drive/") and list.isVirtual(path);
}
/// The drive an address stands for.
pub fn blockOf(address: []const u8) []const u8 {
    return address["drive".len .. address.len - 1];
}
/// Whether `path` is a folder that only has the folders of drives in it, or the folders of those.
pub fn between(path: []const u8) bool {
    if (phones.isRoot(path)) return true;
    for ([_][]const u8{ "/run", "/run/media", "/media", "/mnt" }) |p| if (std.mem.eql(u8, path, p)) return true;
    for ([_][]const u8{ "/run/media/", "/media/" }) |p| if (std.mem.cutPrefix(u8, path, p)) |rest| return std.mem.findScalar(u8, rest, '/') == null;
    return false;
}

// ── What is shown ──

/// What of all that is worth showing: those that can be taken away first.
fn shown(a: Gpa, s: *const udisks.System) ![]const Drive {
    var out: std.ArrayList(Drive) = .empty;
    for ([_]bool{ true, false }) |leaves| for (s.blocks) |*b| {
        if (b.ignore or b.size == 0 or b.parts) continue;
        const u = s.unit(b);
        if ((u != null and s.leaves(u.?)) != leaves) continue;
        const locked = b.crypt and std.mem.eql(u8, b.usage, "crypto");
        if (locked and s.block(b.inside) != null) continue; // its inside is shown
        if (!locked and !b.files) continue;
        var d: Drive = .{ .block = b.path, .name = "", .locked = locked, .leaves = leaves, .kind = if (u == null) .disk else if (u.?.optical) .disc else if (std.mem.eql(u8, u.?.bus, "sdio")) .card else if (leaves) .usb else .disk };
        for (b.mounts) |m| if (s.theirs(m)) {
            d.path = try a.dupeSentinel(u8, m, 0);
            break;
        };
        // Open, but not for the user: the system itself.
        if (d.path == null and b.mounts.len > 0) continue;
        // The small parts of a disk inside are for starting and mending the computer. And what is on no drive is a file.
        if (d.path == null and !leaves and (u == null or b.size < 2 << 30)) continue;
        d.name = if (b.hint.len > 0) b.hint else if (b.label.len > 0) b.label else try unnamed(a, d.kind, b.size);
        try out.append(a, d);
    };
    return out.items;
}
fn unnamed(a: Gpa, kind: Kind, size: u64) ![]const u8 {
    var buf: [16]u8 = undefined;
    const much = shared.amount.disk(&buf, size);
    return a.print("{s} {s}", .{ much, switch (kind) {
        .usb => "drive",
        .card => "card",
        .disc => "disc",
        .disk, .phone => "disk",
    } });
}

// ── Watching ──

pub const Watcher = struct {
    gpa: Gpa,
    env: sys.Environ,
    /// Written to when `drives` changed.
    fd: linux.fd_t,
    /// Ends the thread's sleep.
    bell: linux.fd_t,
    stop: std.atomic.Value(bool) = .init(false),
    /// The phones are to be looked for again.
    look: std.atomic.Value(bool) = .init(false),
    /// What the kernel knows is plugged in.
    usb: [:0]const u8 = "/sys/bus/usb/devices",
    thread: ?std.Thread = null,
    mutex: zui.os.Mutex = .{},
    drives: Found,
    phones: Found,

    const Found = struct { arena: std.heap.ArenaAllocator, all: []const Drive = &.{} };

    pub fn init(gpa: Gpa, env: sys.Environ) !Watcher {
        return .{ .gpa = gpa, .env = env, .fd = try sys.eventFd(), .bell = try sys.eventFd(), .drives = .{ .arena = .init(gpa) }, .phones = .{ .arena = .init(gpa) } };
    }
    /// Begins to look. The watcher must stay where it is from now on.
    pub fn begin(w: *Watcher) void {
        w.thread = std.Thread.spawn(.{ .stack_size = 8 << 20 }, run, .{w}) catch null;
    }
    pub fn deinit(w: *Watcher) void {
        w.stop.store(true, .release);
        sys.wake(w.bell);
        if (w.thread) |t| t.join();
        w.drives.arena.deinit();
        w.phones.arena.deinit();
        sys.close(w.fd);
        sys.close(w.bell);
    }
    /// A phone was opened or let go of, which nobody else tells.
    pub fn again(w: *Watcher) void {
        w.look.store(true, .release);
        sys.wake(w.bell);
    }

    /// The drives there are now, in `a`: sticks, then phones, then what stays in the computer.
    pub fn now(w: *Watcher, a: Gpa) ![]const Drive {
        w.mutex.lock();
        defer w.mutex.unlock();
        var out: std.ArrayList(Drive) = .empty;
        for ([_]bool{ true, false }) |leaves| {
            for (w.drives.all) |d| if (d.leaves == leaves) try out.append(a, try d.dupe(a));
            if (leaves) for (w.phones.all) |d| try out.append(a, try d.dupe(a));
        }
        return out.items;
    }

    fn run(w: *Watcher) void {
        var bus: Bus = .{ .gpa = w.gpa, .env = w.env, .which = .system, .stop = &w.stop, .patience = 20 * std.time.ns_per_s };
        defer bus.close();
        var disks: udisks.Listener = .{};
        disks.begin(&bus);
        const news = phones.news();
        defer if (news >= 0) sys.close(news);
        // When to look for phones, and how often more if one is there that GVfs doesn't know yet.
        var look: ?u64 = 0;
        var tries: u32 = 5;
        while (!w.stop.load(.acquire)) {
            const now_ = sys.monoNs();
            if (look) |t| if (now_ >= t) {
                look = null;
                if (w.lookForPhones()) tries = 5 else if (tries > 0) {
                    tries -= 1;
                    look = sys.monoNs() + std.time.ns_per_s;
                }
            };
            disks.ask(now_);
            // What isn't there has no number, and poll passes it over.
            var fds = [_]linux.pollfd{ .{ .fd = w.bell, .events = linux.POLL.IN, .revents = 0 }, .{ .fd = news, .events = linux.POLL.IN, .revents = 0 }, disks.pollfd() };
            const next = @min(look orelse std.math.maxInt(u64), disks.when() orelse std.math.maxInt(u64));
            sys.poll(&fds, if (next == std.math.maxInt(u64)) null else next -| sys.monoNs()) catch return;
            if (fds[0].revents != 0) {
                sys.drain(w.bell);
                if (w.look.swap(false, .acq_rel)) look = 0;
            }
            // GVfs hears of it as well, and needs a moment to see what it is.
            if (fds[1].revents != 0 and phones.heard(news)) {
                look = sys.monoNs() + 700 * ms;
                tries = 5;
            }
            // Without the service there are no disks to tell of, but phones all the same.
            var told = disks.hear(w.gpa, fds[2].revents, w.env) catch none: {
                disks.c = null;
                break :none null;
            };
            if (told) |*x| {
                const all = shown(x.arena.allocator(), &x.system) catch {
                    x.arena.deinit();
                    continue;
                };
                w.tell(&w.drives, .{ .arena = x.arena, .all = all });
            }
        }
    }
    /// False: one is plugged in, and nobody knows it yet.
    fn lookForPhones(w: *Watcher) bool {
        var found: Found = .{ .arena = .init(w.gpa) };
        const close_by = phones.near(w.usb);
        // Only one that says it is there is worth the programs it takes.
        if (close_by) found.all = phones.all(found.arena.allocator(), w.env, &w.stop) catch &.{};
        const any = found.all.len > 0;
        w.tell(&w.phones, found);
        return any or !close_by;
    }
    fn tell(w: *Watcher, to: *Found, new: Found) void {
        w.mutex.lock();
        defer w.mutex.unlock();
        const same = new.all.len == to.all.len and for (new.all, to.all) |*x, *y| {
            if (!x.same(y)) break false;
        } else true;
        if (same) return new.arena.deinit();
        to.arena.deinit();
        to.* = new;
        sys.wake(w.fd);
    }
};

// ── Doing ──

pub const mount = udisks.mount;
pub const eject = udisks.eject;
pub const Out = udisks.Out;

/// Why the service didn't do it.
pub const Why = enum {
    /// The user gave up on the password for the system.
    given_up,
    denied,
    /// Something on it is still open.
    busy,
    /// The password of the drive.
    password,
    /// It isn't there any more.
    gone,
    /// There is no such service.
    service,
    /// It can't be read.
    unreadable,
    /// It is a phone, and didn't let us in.
    phone,
};
pub const Error = udisks.Error || error{Refused};

pub fn why(e: Error) Why {
    return switch (e) {
        error.GivenUp => .given_up,
        error.Denied => .denied,
        error.Busy => .busy,
        error.Password => .password,
        error.Gone => .gone,
        error.NoService => .service,
        error.Refused => .phone,
        error.Unreadable, error.OutOfMemory => .unreadable,
    };
}

/// The drives there are now, for who has no `Watcher`.
pub fn ask(a: Gpa, bus: *Bus) ![]const Drive {
    const there = try udisks.system(a, bus);
    return shown(a, &there);
}
