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

const Bus = shared.bus.Bus;
const Gpa = std.mem.Allocator;
const Reader = zui.dbus.wire.Reader;
const dbus = zui.dbus;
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

// ── What the service says ──

/// A block device, as the service describes it.
const Block = struct {
    path: []const u8,
    drive: []const u8 = "/",
    /// The locked one this is the inside of.
    backing: []const u8 = "/",
    label: []const u8 = "",
    hint: []const u8 = "",
    usage: []const u8 = "",
    kind: []const u8 = "",
    device: []const u8 = "",
    size: u64 = 0,
    ignore: bool = false,
    /// It has a file system; where that is open.
    files: bool = false,
    mounts: []const []const u8 = &.{},
    /// It is locked, or was: the inside.
    crypt: bool = false,
    inside: []const u8 = "/",
    /// It is divided into parts, and those are what counts.
    parts: bool = false,
};
/// The thing one can hold in the hand.
const Unit = struct {
    path: []const u8,
    bus: []const u8 = "",
    removable: bool = false,
    ejects: bool = false,
    powers_off: bool = false,
    optical: bool = false,
};

const System = struct {
    blocks: []const Block,
    units: []const Unit,
    /// The user's own folder: what is open in there is theirs.
    home: []const u8,

    /// Whether a drive that is open at `path` is the user's. Open anywhere else, it belongs to the system.
    fn theirs(s: *const System, path: []const u8) bool {
        for ([_][]const u8{ "/run/media/", "/media/", "/mnt/" }) |p| if (std.mem.startsWith(u8, path, p)) return true;
        return s.home.len > 1 and fs.isIn(path, s.home) and !std.mem.eql(u8, path, s.home);
    }

    fn block(s: *const System, path: []const u8) ?*const Block {
        for (s.blocks) |*b| if (std.mem.eql(u8, b.path, path)) return b;
        return null;
    }
    /// What `b` is on: for the inside of a locked one that is the drive of the outside.
    fn unit(s: *const System, b: *const Block) ?*const Unit {
        const at = if (s.block(b.backing)) |o| o.drive else b.drive;
        for (s.units) |*u| if (std.mem.eql(u8, u.path, at)) return u;
        return null;
    }
    /// Whether `u` can be taken away: not the stick the computer was started from.
    fn leaves(s: *const System, u: *const Unit) bool {
        if (!u.removable and !std.mem.eql(u8, u.bus, "usb") and !std.mem.eql(u8, u.bus, "sdio")) return false;
        for (s.blocks) |*b| if (s.unit(b) == u) for (b.mounts) |m| if (!s.theirs(m)) return false;
        return true;
    }
};

/// Reads the answer to `GetManagedObjects`: `a{oa{sa{sv}}}`.
fn parse(a: Gpa, r: *Reader, env: ?sys.Environ) !System {
    var blocks: std.ArrayList(Block) = .empty;
    var units: std.ArrayList(Unit) = .empty;
    const end = try r.arrayEnd(8);
    while (r.pos < end) {
        try r.alignTo(8);
        const path = try a.dupe(u8, try r.objectPath());
        var b: Block = .{ .path = path };
        var u: Unit = .{ .path = path };
        var is_block = false;
        var is_unit = false;
        const faces = try r.arrayEnd(8);
        while (r.pos < faces) {
            try r.alignTo(8);
            const face = std.mem.cutPrefix(u8, try r.string(), service ++ ".") orelse "";
            const Face = enum { Block, Filesystem, Encrypted, PartitionTable, Drive, other };
            const what = std.meta.stringToEnum(Face, face) orelse .other;
            switch (what) {
                .Block => is_block = true,
                .Drive => is_unit = true,
                .Filesystem => b.files = true,
                .Encrypted => b.crypt = true,
                .PartitionTable => b.parts = true,
                .other => {},
            }
            const all = try r.arrayEnd(8);
            while (r.pos < all) {
                try r.alignTo(8);
                const name = try r.string();
                const sig = try r.variant();
                switch (what) {
                    .Block => try one(a, r, sig, name, .{
                        .{ "Drive", &b.drive },   .{ "CryptoBackingDevice", &b.backing }, .{ "IdLabel", &b.label },
                        .{ "HintName", &b.hint }, .{ "IdUsage", &b.usage },               .{ "IdType", &b.kind },
                        .{ "Device", &b.device }, .{ "Size", &b.size },                   .{ "HintIgnore", &b.ignore },
                    }),
                    .Filesystem => try one(a, r, sig, name, .{.{ "MountPoints", &b.mounts }}),
                    .Encrypted => try one(a, r, sig, name, .{.{ "CleartextDevice", &b.inside }}),
                    .Drive => try one(a, r, sig, name, .{
                        .{ "ConnectionBus", &u.bus },      .{ "Removable", &u.removable }, .{ "Ejectable", &u.ejects },
                        .{ "CanPowerOff", &u.powers_off }, .{ "Optical", &u.optical },
                    }),
                    else => try r.skip(sig),
                }
            }
        }
        if (is_block) try blocks.append(a, b);
        if (is_unit) try units.append(a, u);
    }
    // The service tells them in any order, and another one each time.
    std.mem.sort(Block, blocks.items, {}, struct {
        fn before(_: void, x: Block, y: Block) bool {
            return std.mem.lessThan(u8, x.path, y.path);
        }
    }.before);
    return .{ .blocks = blocks.items, .units = units.items, .home = if (env) |e| e.get("HOME") orelse "" else "" };
}

/// Reads the value of the property `name` into the one of `into` that has its name and type, or skips it.
fn one(a: Gpa, r: *Reader, sig: []const u8, name: []const u8, into: anytype) !void {
    inline for (into) |x| if (std.mem.eql(u8, name, x[0])) {
        const T = @TypeOf(x[1].*);
        if (T == bool and std.mem.eql(u8, sig, "b")) {
            x[1].* = try r.boolean();
            return;
        }
        if (T == u64 and std.mem.eql(u8, sig, "t")) {
            x[1].* = try r.uint64();
            return;
        }
        if (T == []const u8 and (std.mem.eql(u8, sig, "s") or std.mem.eql(u8, sig, "o"))) {
            x[1].* = try a.dupe(u8, try r.string());
            return;
        }
        if (T == []const u8 and std.mem.eql(u8, sig, "ay")) {
            x[1].* = try a.dupe(u8, try bytes(r));
            return;
        }
        if (T == []const []const u8 and std.mem.eql(u8, sig, "aay")) {
            var all: std.ArrayList([]const u8) = .empty;
            const end = try r.arrayEnd(4);
            while (r.pos < end) try all.append(a, try a.dupe(u8, try bytes(r)));
            x[1].* = all.items;
            return;
        }
    };
    try r.skip(sig);
}
/// `ay`, which the service ends with a zero: a path need not be proper text.
fn bytes(r: *Reader) ![]const u8 {
    const end = try r.arrayEnd(1);
    const s = r.data[r.pos..end];
    r.pos = end;
    return std.mem.sliceTo(s, 0);
}

/// What of all that is worth showing: those that can be taken away first.
fn shown(a: Gpa, s: *const System) ![]const Drive {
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
    // As it stands on the box: in thousands.
    const gb = @as(f64, @floatFromInt(size)) / 1e9;
    var buf: [32]u8 = undefined;
    const much = if (gb >= 1000) try std.fmt.bufPrint(&buf, "{d:.1} TB", .{gb / 1000}) else if (gb >= 1) try std.fmt.bufPrint(&buf, "{d:.0} GB", .{gb}) else try std.fmt.bufPrint(&buf, "{d:.0} MB", .{@max(1, gb * 1000)});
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
        var disks: Disks = .{ .w = w };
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
            disks.hear(fds[2].revents) catch {
                disks.c = null;
            };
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

/// What the watcher hears of the disk service.
const Disks = struct {
    w: *Watcher,
    /// Null: there is no such service.
    c: ?*dbus.Conn = null,
    asked: ?u32 = null,
    /// News comes in bursts: a stick is a drive, its parts, and a job that looks at each. When it is time to ask.
    again: ?u64 = null,

    fn begin(d: *Disks, bus: *Bus) void {
        const c = bus.open() catch return;
        // Asked for first, so that nothing is missed between the list and the first news.
        _ = dbus.bus.addMatch(c, .{ .sender = service }) orelse return;
        d.c = c;
        d.asked = request(c);
    }
    fn when(d: *const Disks) ?u64 {
        return if (d.asked == null and d.c != null) d.again else null;
    }
    fn ask(d: *Disks, now: u64) void {
        if ((d.when() orelse return) > now) return;
        d.again = null;
        d.asked = request(d.c.?);
    }
    fn pollfd(d: *const Disks) linux.pollfd {
        return if (d.c) |c| c.pollfd() else .{ .fd = -1, .events = 0, .revents = 0 };
    }
    fn hear(d: *Disks, events: i16) !void {
        const c = d.c orelse return;
        try c.pump(events);
        while (try c.next()) |m| {
            if (d.asked != null and m.reply_serial == d.asked and (m.kind == .reply or m.kind == .failure)) {
                d.asked = null;
                if (m.kind == .failure or !std.mem.eql(u8, m.signature, "a{oa{sa{sv}}}")) return error.NoService;
                var r = m.body();
                var found: Watcher.Found = .{ .arena = .init(d.w.gpa) };
                errdefer found.arena.deinit();
                const there = try parse(found.arena.allocator(), &r, d.w.env);
                found.all = try shown(found.arena.allocator(), &there);
                d.w.tell(&d.w.drives, found);
            } else if (m.kind == .signal and counts(&m)) d.again = sys.monoNs() + 150 * ms;
        }
    }
    fn request(c: *dbus.Conn) ?u32 {
        return c.call(service, root, manager, "GetManagedObjects", "", .{});
    }
    /// Whether it can change what is shown. A disk's temperature is told every ten minutes and doesn't.
    fn counts(m: *const shared.bus.Message) bool {
        if (std.mem.eql(u8, m.member, "InterfacesAdded") or std.mem.eql(u8, m.member, "InterfacesRemoved")) return true;
        if (!std.mem.eql(u8, m.member, "PropertiesChanged")) return false;
        var r = m.body();
        const face = r.string() catch return false;
        for ([_][]const u8{ ".Block", ".Filesystem", ".Encrypted", ".Drive", ".PartitionTable" }) |x| if (std.mem.endsWith(u8, face, x)) return true;
        return false;
    }
};

// ── Doing ──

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
pub const Error = error{ GivenUp, Denied, Busy, Password, Gone, NoService, Unreadable, Refused, OutOfMemory };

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

fn failed(bus: *const Bus, e: Bus.Error) Error {
    if (e == error.NoBus) return error.NoService;
    const name = bus.why;
    if (std.mem.endsWith(u8, name, ".NotAuthorizedDismissed")) return error.GivenUp;
    if (std.mem.find(u8, name, ".NotAuthorized") != null or std.mem.endsWith(u8, name, ".AccessDenied")) return error.Denied;
    if (std.mem.endsWith(u8, name, ".DeviceBusy")) return error.Busy;
    if (std.mem.endsWith(u8, name, ".UnknownObject") or std.mem.endsWith(u8, name, ".UnknownMethod") or std.mem.endsWith(u8, name, ".UnknownInterface")) return error.Gone;
    if (std.mem.endsWith(u8, name, ".ServiceUnknown") or std.mem.endsWith(u8, name, ".NameHasNoOwner")) return error.NoService;
    return error.Unreadable;
}

fn system(a: Gpa, bus: *Bus) Error!System {
    const m = bus.call(.{ .to = service, .path = root, .interface = manager, .member = "GetManagedObjects" }, "", .{}) catch |e| return failed(bus, e);
    var r = m.body();
    return parse(a, &r, bus.env) catch error.Unreadable;
}
/// The drives there are now, for who has no `Watcher`.
pub fn ask(a: Gpa, bus: *Bus) ![]const Drive {
    const there = try system(a, bus);
    return shown(a, &there);
}
fn do(bus: *Bus, path: []const u8, face: []const u8, member: []const u8) Error!void {
    var buf: [64]u8 = undefined;
    const interface = std.fmt.bufPrint(&buf, service ++ ".{s}", .{face}) catch unreachable;
    _ = bus.call(.{ .to = service, .path = path, .interface = interface, .member = member, .asks = true }, "a{sv}", .{shared.bus.Empty{}}) catch |e| return failed(bus, e);
}

/// Opens the drive `block`, with its `password` if it is locked, and gives back where its files are.
pub fn mount(a: Gpa, bus: *Bus, block: []const u8, password: ?[]const u8) Error![:0]const u8 {
    var at = block;
    if (password) |p| {
        const m = bus.call(.{ .to = service, .path = block, .interface = service ++ ".Encrypted", .member = "Unlock", .asks = true }, "sa{sv}", .{ p, shared.bus.Empty{} }) catch |e| {
            const what = failed(bus, e);
            // The service has no name of its own for a wrong password.
            return if (what == error.Unreadable) error.Password else what;
        };
        var r = m.body();
        defer for ([_][]u8{ bus.buffers.scratch, bus.buffers.out }) |x| std.crypto.secureZero(u8, x);
        at = try a.dupe(u8, r.objectPath() catch return error.Unreadable);
    }
    const m = bus.call(.{ .to = service, .path = at, .interface = service ++ ".Filesystem", .member = "Mount", .asks = true }, "a{sv}", .{shared.bus.Empty{}}) catch |e| {
        if (!std.mem.endsWith(u8, bus.why, ".AlreadyMounted")) return failed(bus, e);
        const now = try system(a, bus);
        const b = now.block(at) orelse return error.Gone;
        return if (b.mounts.len > 0) a.dupeSentinel(u8, b.mounts[0], 0) else error.Gone;
    };
    var r = m.body();
    return a.dupeSentinel(u8, r.string() catch return error.Unreadable, 0);
}

pub const Out = struct {
    /// It can be taken out of the computer now, and not only that its files are closed.
    leaves: bool = false,
    /// What still uses it, when it is busy: "mpv and foot". Empty: nobody knows.
    who: []const u8 = "",
};

/// Writes what is still to be written, closes the files, locks it again and turns it off. A drive with several parts
/// goes as a whole: it is one thing in the hand.
pub fn eject(a: Gpa, bus: *Bus, block: []const u8, progress: *fs.Progress, out: *Out) Error!void {
    const now = try system(a, bus);
    const b = now.block(block) orelse return error.Gone;
    const unit = now.unit(b);
    const leaves = unit != null and now.leaves(unit.?);
    var parts: std.ArrayList(*const Block) = .empty;
    if (leaves) {
        for (now.blocks) |*x| if (now.unit(x)) |u| if (u == unit.?) try parts.append(a, x);
    } else try parts.append(a, b);
    for (parts.items) |p| for (p.mounts) |m| try flush(a, m, p.device, progress);
    for (parts.items) |p| for (p.mounts) |m| {
        var tries: u32 = 0;
        while (true) : (tries += 1) {
            if (do(bus, p.path, "Filesystem", "Unmount")) |_| break else |e| {
                if (std.mem.endsWith(u8, bus.why, ".NotMounted")) break;
                // A picture of a file may just be being made, by us or by somebody else.
                if (e == error.Busy and tries < 4) {
                    sys.sleepNs(300 * ms);
                    continue;
                }
                if (e == error.Busy) out.who = users(a, m) catch "";
                return e;
            }
        }
    };
    for (now.blocks) |*x| if (x.crypt and now.block(x.inside) != null) for (parts.items) |p| if (p == x or std.mem.eql(u8, x.inside, p.path)) {
        do(bus, x.path, "Encrypted", "Lock") catch |e| if (e == error.Busy or e == error.Denied) return e;
        break;
    };
    if (!leaves) return;
    // Files are closed by now: a drive that can't be turned off can be taken out all the same.
    out.leaves = true;
    if (unit.?.powers_off and !unit.?.optical) do(bus, unit.?.path, "Drive", "PowerOff") catch {} else if (unit.?.ejects) do(bus, unit.?.path, "Drive", "Eject") catch {};
}

/// Has everything written that is still in memory only, and says how far that is. How much there is of one drive nobody
/// tells: it is what waits for all drives, less what this one has written since.
fn flush(a: Gpa, path: []const u8, device: []const u8, progress: *fs.Progress) Error!void {
    const z = try a.dupeSentinel(u8, path, 0);
    const side = std.heap.page_allocator.create(Sync) catch return error.OutOfMemory;
    side.* = .{ .dir = fs.openDir(linux.AT.FDCWD, z, true) catch return std.heap.page_allocator.destroy(side) };
    const thread = std.Thread.spawn(.{ .stack_size = 8 << 20 }, Sync.run, .{side}) catch {
        side.users.raw = 1;
        return side.run();
    };
    thread.detach();
    defer side.leave();
    const total = waiting();
    const had = writtenBy(device);
    progress.done.store(0, .monotonic);
    progress.total.store(total, .monotonic);
    while (side.users.load(.acquire) == 2) {
        if (progress.stop.load(.monotonic)) return error.GivenUp;
        sys.sleepNs(20 * ms);
        if (writtenBy(device)) |w| if (had) |h| progress.done.store(@min(w -| h, total -| 1), .monotonic);
    }
    progress.done.store(total, .monotonic);
}
/// The wait for a disk, which nothing can cut short: who gives up leaves it to its thread.
const Sync = struct {
    dir: linux.fd_t,
    users: std.atomic.Value(u8) = .init(2),
    fn run(s: *Sync) void {
        _ = linux.syncfs(s.dir);
        // Closed first: what is open can't be unmounted.
        fs.close(s.dir);
        s.leave();
    }
    fn leave(s: *Sync) void {
        if (s.users.fetchSub(1, .acq_rel) == 1) std.heap.page_allocator.destroy(s);
    }
};
/// Bytes that programs have written and no disk has yet.
fn waiting() u64 {
    var buf: [4096]u8 = undefined;
    const text = small("/proc/meminfo", &buf) orelse return 0;
    var sum: u64 = 0;
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    while (lines.next()) |l| for ([_][]const u8{ "Dirty:", "Writeback:" }) |k| if (std.mem.cutPrefix(u8, l, k)) |rest| {
        sum += std.fmt.parseInt(u64, std.mem.trim(u8, rest, " kB"), 10) catch 0;
    };
    return sum * 1024;
}
/// Bytes the disk `device` ("/dev/sdb1") has written since it was plugged in.
fn writtenBy(device: []const u8) ?u64 {
    const name = std.mem.cutPrefix(u8, device, "/dev/") orelse return null;
    var path: [200]u8 = undefined;
    var buf: [512]u8 = undefined;
    const text = small(std.fmt.bufPrintSentinel(&path, "/sys/class/block/{s}/stat", .{name}, 0) catch return null, &buf) orelse return null;
    var words = std.mem.tokenizeAny(u8, text, " \n");
    for (0..6) |_| _ = words.next();
    return 512 * (std.fmt.parseInt(u64, words.next() orelse return null, 10) catch return null);
}
fn small(path: [:0]const u8, buf: []u8) ?[]const u8 {
    const fd: linux.fd_t = @intCast(fs.ok(linux.open(path, .{ .CLOEXEC = true }, 0)) catch return null);
    defer fs.close(fd);
    return buf[0 .. fs.ok(linux.read(fd, buf.ptr, buf.len)) catch return null];
}

/// The programs of this user that have something open in `path`: "mpv", or "mpv and foot", or "mpv, foot and others".
pub fn users(a: Gpa, path: []const u8) ![]const u8 {
    var names: std.ArrayList([]const u8) = .empty;
    const proc = try fs.openDir(linux.AT.FDCWD, "/proc", true);
    defer fs.close(proc);
    var all: fs.Names = .{ .fd = proc };
    while (all.next() catch null) |e| {
        const pid = std.fmt.parseInt(i32, e.name, 10) catch continue;
        if (pid == linux.getpid() or !try holds(a, pid, path)) continue;
        var buf: [64]u8 = undefined;
        const comm = std.mem.trim(u8, small(try a.printSentinel("/proc/{d}/comm", .{pid}, 0), &buf) orelse continue, "\n");
        if (comm.len == 0 or !std.unicode.utf8ValidateSlice(comm)) continue;
        const known = for (names.items) |n| {
            if (std.mem.eql(u8, n, comm)) break true;
        } else false;
        if (!known) try names.append(a, try a.dupe(u8, comm));
    }
    return switch (names.items.len) {
        0 => "",
        1 => names.items[0],
        2 => a.print("{s} and {s}", .{ names.items[0], names.items[1] }),
        else => a.print("{s}, {s} and others", .{ names.items[0], names.items[1] }),
    };
}
fn holds(a: Gpa, pid: i32, path: []const u8) !bool {
    var buf: [linux.PATH_MAX]u8 = undefined;
    for ([_][]const u8{ "cwd", "root", "exe" }) |l| if (inside(try a.printSentinel("/proc/{d}/{s}", .{ pid, l }, 0), &buf, path)) return true;
    const dir = try a.printSentinel("/proc/{d}/fd", .{pid}, 0);
    const fd = fs.openDir(linux.AT.FDCWD, dir, true) catch return false;
    defer fs.close(fd);
    var all: fs.Names = .{ .fd = fd };
    while (all.next() catch null) |e| if (inside(try a.printSentinel("{s}/{s}", .{ dir, e.name }, 0), &buf, path)) return true;
    return false;
}
fn inside(link: [:0]const u8, buf: *[linux.PATH_MAX]u8, path: []const u8) bool {
    const n = fs.ok(linux.readlink(link, buf, buf.len)) catch return false;
    return fs.isIn(buf[0..n], path);
}
