//! The system's disk service (UDisks2): what disks there are, what is on them, opening them and letting go of them. What is
//! done through it shows in every other program, and the other way round. Files and Disks both use it from here.
//!
//! `Listener` hears of every change. `mount`, `eject` and `call` wait for their answers: they belong on a thread of their own.

const std = @import("std");
const zui = @import("zui");
const fs = @import("fs.zig");
const bus_mod = @import("bus.zig");

const Bus = bus_mod.Bus;
const Gpa = std.mem.Allocator;
const Reader = zui.dbus.wire.Reader;
const dbus = zui.dbus;
const linux = std.os.linux;
const sys = zui.os.sys;
const ms = std.time.ns_per_ms;

pub const service = "org.freedesktop.UDisks2";
pub const root = "/org/freedesktop/UDisks2";
const manager = "org.freedesktop.DBus.ObjectManager";
/// A made-up service, for tests: none ever talks to the real one.
pub const testing = @import("udisks_testing.zig");

// ── What the service says ──

/// A block device, as the service describes it.
pub const Block = struct {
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
    /// How they are written down: "gpt" or "dos".
    table: []const u8 = "",
    /// It is such a part: of which one, where it begins, what it is for and what it was called there.
    part_of: []const u8 = "",
    offset: u64 = 0,
    purpose: []const u8 = "",
    part_name: []const u8 = "",
    /// Linux keeps memory on it just now.
    swap: bool = false,
    read_only: bool = false,
    /// It is written down somewhere that the system opens it when it starts (fstab, crypttab).
    at_start: bool = false,
};
/// The thing one can hold in the hand.
pub const Unit = struct {
    path: []const u8,
    bus: []const u8 = "",
    removable: bool = false,
    ejects: bool = false,
    powers_off: bool = false,
    optical: bool = false,
    vendor: []const u8 = "",
    model: []const u8 = "",
    size: u64 = 0,
    /// Something is in it: a card reader may be empty.
    medium: bool = false,
    /// How fast its plates turn. 0: it has none, -1: nobody knows.
    turns: i32 = -1,
    /// How it is doing, as far as it says so itself.
    watch: Watch = .{},
};
/// What a disk says of itself (SMART).
pub const Watch = struct {
    kind: enum { none, ata, nvme } = .none,
    /// It can be asked. Some ATA disks have it turned off.
    on: bool = false,
    /// It expects to break soon.
    failing: bool = false,
    /// What else is wrong, by the names of the service: "spare", "temperature", "degraded", "readonly", …
    warnings: []const []const u8 = &.{},
    /// Kelvin. 0: nobody knows.
    heat: f64 = 0,
    /// How long it has run in its life.
    seconds: u64 = 0,
    /// Places on it that can't be used any more.
    bad: u64 = 0,
    /// How its last test of itself ended: "success", "inprogress", …
    tested: []const u8 = "",
    /// How much of one is still to come, in per cent.
    left: i32 = -1,
};

pub const System = struct {
    blocks: []const Block,
    units: []const Unit,
    /// The user's own folder: what is open in there is theirs.
    home: []const u8,

    /// Whether a drive that is open at `path` is the user's. Open anywhere else, it belongs to the system.
    pub fn theirs(s: *const System, path: []const u8) bool {
        for ([_][]const u8{ "/run/media/", "/media/", "/mnt/" }) |p| if (std.mem.startsWith(u8, path, p)) return true;
        return s.home.len > 1 and fs.isIn(path, s.home) and !std.mem.eql(u8, path, s.home);
    }

    pub fn block(s: *const System, path: []const u8) ?*const Block {
        for (s.blocks) |*b| if (std.mem.eql(u8, b.path, path)) return b;
        return null;
    }
    /// What `b` is on: for the inside of a locked one that is the drive of the outside.
    pub fn unit(s: *const System, b: *const Block) ?*const Unit {
        const at = if (s.block(b.backing)) |o| o.drive else b.drive;
        for (s.units) |*u| if (std.mem.eql(u8, u.path, at)) return u;
        return null;
    }
    /// Whether `u` can be taken away: not the stick the computer was started from.
    pub fn leaves(s: *const System, u: *const Unit) bool {
        if (!u.removable and !std.mem.eql(u8, u.bus, "usb") and !std.mem.eql(u8, u.bus, "sdio")) return false;
        for (s.blocks) |*b| if (s.unit(b) == u) for (b.mounts) |m| if (!s.theirs(m)) return false;
        return true;
    }
};

/// Reads the answer to `GetManagedObjects`: `a{oa{sa{sv}}}`.
pub fn parse(a: Gpa, r: *Reader, env: ?sys.Environ) !System {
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
            const Face = enum { Block, Filesystem, Encrypted, PartitionTable, Partition, Swapspace, Drive, @"Drive.Ata", @"NVMe.Controller", other };
            const what = std.meta.stringToEnum(Face, face) orelse .other;
            switch (what) {
                .Block => is_block = true,
                .Drive => is_unit = true,
                .Filesystem => b.files = true,
                .Encrypted => b.crypt = true,
                .PartitionTable => b.parts = true,
                .@"Drive.Ata" => u.watch.kind = .ata,
                .@"NVMe.Controller" => {
                    u.watch.kind = .nvme;
                    u.watch.on = true;
                },
                .Partition, .Swapspace, .other => {},
            }
            const all = try r.arrayEnd(8);
            while (r.pos < all) {
                try r.alignTo(8);
                const name = try r.string();
                const sig = try r.variant();
                switch (what) {
                    .Block => try one(a, r, sig, name, .{
                        .{ "Drive", &b.drive },        .{ "CryptoBackingDevice", &b.backing }, .{ "IdLabel", &b.label },
                        .{ "HintName", &b.hint },      .{ "IdUsage", &b.usage },               .{ "IdType", &b.kind },
                        .{ "Device", &b.device },      .{ "Size", &b.size },                   .{ "HintIgnore", &b.ignore },
                        .{ "ReadOnly", &b.read_only }, .{ "Configuration", &b.at_start },
                    }),
                    .PartitionTable => try one(a, r, sig, name, .{.{ "Type", &b.table }}),
                    .Partition => try one(a, r, sig, name, .{ .{ "Table", &b.part_of }, .{ "Offset", &b.offset }, .{ "Type", &b.purpose }, .{ "Name", &b.part_name } }),
                    .Swapspace => try one(a, r, sig, name, .{.{ "Active", &b.swap }}),
                    .Filesystem => try one(a, r, sig, name, .{.{ "MountPoints", &b.mounts }}),
                    .Encrypted => try one(a, r, sig, name, .{.{ "CleartextDevice", &b.inside }}),
                    .Drive => try one(a, r, sig, name, .{
                        .{ "ConnectionBus", &u.bus },      .{ "Removable", &u.removable }, .{ "Ejectable", &u.ejects },
                        .{ "CanPowerOff", &u.powers_off }, .{ "Optical", &u.optical },     .{ "Vendor", &u.vendor },
                        .{ "Model", &u.model },            .{ "Size", &u.size },           .{ "MediaAvailable", &u.medium },
                        .{ "RotationRate", &u.turns },
                    }),
                    .@"Drive.Ata" => try one(a, r, sig, name, .{
                        .{ "SmartEnabled", &u.watch.on },                    .{ "SmartFailing", &u.watch.failing },   .{ "SmartTemperature", &u.watch.heat },
                        .{ "SmartPowerOnSeconds", &u.watch.seconds },        .{ "SmartNumBadSectors", &u.watch.bad }, .{ "SmartSelftestStatus", &u.watch.tested },
                        .{ "SmartSelftestPercentRemaining", &u.watch.left },
                    }),
                    .@"NVMe.Controller" => try one(a, r, sig, name, .{
                        .{ "SmartCriticalWarning", &u.watch.warnings }, .{ "SmartTemperature", &u.watch.heat },              .{ "SmartPowerOnHours", &u.watch.seconds },
                        .{ "SmartSelftestStatus", &u.watch.tested },    .{ "SmartSelftestPercentRemaining", &u.watch.left },
                    }),
                    else => try r.skip(sig),
                }
            }
        }
        // This kind tells hours.
        if (u.watch.kind == .nvme) u.watch.seconds *= 3600;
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
        // A list, of which only counts whether there is anything in it.
        if (T == bool and std.mem.eql(u8, sig, "a(sa{sv})")) {
            const end = try r.arrayEnd(8);
            x[1].* = r.pos < end;
            r.pos = end;
            return;
        }
        if (T == u64) {
            x[1].* = switch (if (sig.len == 1) sig[0] else 0) {
                't' => try r.uint64(),
                'u' => try r.uint32(),
                'q' => try r.uint16(),
                // A number below nothing is how some say they don't know.
                'x' => std.math.cast(u64, try r.int64()) orelse 0,
                'i' => std.math.cast(u64, try r.int32()) orelse 0,
                else => return r.skip(sig),
            };
            return;
        }
        if (T == i32 and std.mem.eql(u8, sig, "i")) {
            x[1].* = try r.int32();
            return;
        }
        if (T == f64) {
            x[1].* = switch (if (sig.len == 1) sig[0] else 0) {
                'd' => try r.double(),
                'q' => @floatFromInt(try r.uint16()),
                else => return r.skip(sig),
            };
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
        if (T == []const []const u8 and std.mem.eql(u8, sig, "as")) {
            var all: std.ArrayList([]const u8) = .empty;
            const end = try r.arrayEnd(4);
            while (r.pos < end) try all.append(a, try a.dupe(u8, try r.string()));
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

// ── Hearing of changes ──

pub const Listener = struct {
    /// Null: there is no such service.
    c: ?*dbus.Conn = null,
    asked: ?u32 = null,
    /// News comes in bursts: a stick is a drive, its parts, and a job that looks at each. When it is time to ask.
    again: ?u64 = null,
    /// How they are doing is wanted too: disks tell that every ten minutes, and Files has no use for it.
    health: bool = false,

    pub const Told = struct { arena: std.heap.ArenaAllocator, system: System };

    pub fn begin(l: *Listener, bus: *Bus) void {
        const c = bus.open() catch return;
        // Asked for first, so that nothing is missed between the list and the first news.
        _ = dbus.bus.addMatch(c, .{ .sender = service }) orelse return;
        l.c = c;
        l.asked = request(c);
    }
    pub fn when(l: *const Listener) ?u64 {
        return if (l.asked == null and l.c != null) l.again else null;
    }
    pub fn ask(l: *Listener, now: u64) void {
        if ((l.when() orelse return) > now) return;
        l.again = null;
        l.asked = request(l.c.?);
    }
    pub fn pollfd(l: *const Listener) linux.pollfd {
        return if (l.c) |c| c.pollfd() else .{ .fd = -1, .events = 0, .revents = 0 };
    }
    /// What there is now, when that has just been told. Its arena is the caller's. An error: the service is gone.
    pub fn hear(l: *Listener, gpa: Gpa, events: i16, env: ?sys.Environ) !?Told {
        const c = l.c orelse return null;
        try c.pump(events);
        var told: ?Told = null;
        errdefer if (told) |*x| x.arena.deinit();
        while (try c.next()) |m| {
            if (l.asked != null and m.reply_serial == l.asked and (m.kind == .reply or m.kind == .failure)) {
                l.asked = null;
                if (m.kind == .failure or !std.mem.eql(u8, m.signature, "a{oa{sa{sv}}}")) return error.NoService;
                var r = m.body();
                var arena: std.heap.ArenaAllocator = .init(gpa);
                errdefer arena.deinit();
                const there = try parse(arena.allocator(), &r, env);
                // No second one can be on its way: it is only asked for when the first is here.
                told = .{ .arena = arena, .system = there };
            } else if (m.kind == .signal and l.counts(&m)) l.again = sys.monoNs() + 150 * ms;
        }
        return told;
    }
    fn request(c: *dbus.Conn) ?u32 {
        return c.call(service, root, manager, "GetManagedObjects", "", .{});
    }
    fn counts(l: *const Listener, m: *const bus_mod.Message) bool {
        if (std.mem.eql(u8, m.member, "InterfacesAdded") or std.mem.eql(u8, m.member, "InterfacesRemoved")) return true;
        if (!std.mem.eql(u8, m.member, "PropertiesChanged")) return false;
        var r = m.body();
        const face = r.string() catch return false;
        for ([_][]const u8{ ".Block", ".Filesystem", ".Encrypted", ".Drive", ".PartitionTable", ".Partition" }) |x| if (std.mem.endsWith(u8, face, x)) return true;
        return l.health and (std.mem.endsWith(u8, face, ".Ata") or std.mem.endsWith(u8, face, ".Controller"));
    }
};

// ── Doing ──

pub const Error = error{ GivenUp, Denied, Busy, Password, Gone, NoService, Unreadable, OutOfMemory };

/// What the service's answer to the last call means.
pub fn failed(bus: *const Bus, e: Bus.Error) Error {
    if (e == error.NoBus) return error.NoService;
    const name = bus.why;
    if (std.mem.endsWith(u8, name, ".NotAuthorizedDismissed")) return error.GivenUp;
    if (std.mem.find(u8, name, ".NotAuthorized") != null or std.mem.endsWith(u8, name, ".AccessDenied")) return error.Denied;
    if (std.mem.endsWith(u8, name, ".DeviceBusy")) return error.Busy;
    if (std.mem.endsWith(u8, name, ".UnknownObject") or std.mem.endsWith(u8, name, ".UnknownMethod") or std.mem.endsWith(u8, name, ".UnknownInterface")) return error.Gone;
    if (std.mem.endsWith(u8, name, ".ServiceUnknown") or std.mem.endsWith(u8, name, ".NameHasNoOwner")) return error.NoService;
    return error.Unreadable;
}

/// All there is now.
pub fn system(a: Gpa, bus: *Bus) Error!System {
    const m = bus.call(.{ .to = service, .path = root, .interface = manager, .member = "GetManagedObjects" }, "", .{}) catch |e| return failed(bus, e);
    var r = m.body();
    return parse(a, &r, bus.env) catch error.Unreadable;
}
/// What an order is told beside its name: `a{sv}`, of values that are text, numbers or yes and no.
pub fn options(values: anytype) Options(@TypeOf(values)) {
    return .{ .values = values };
}
pub fn Options(comptime T: type) type {
    return struct {
        values: T,
        pub fn write(o: @This(), w: *dbus.wire.Writer) void {
            const all = w.beginArray(8);
            inline for (@typeInfo(T).@"struct".field_names) |name| {
                const v = @field(o.values, name);
                // Names of the service have "-" in them, and those of Zig "_".
                comptime var key: [name.len]u8 = name[0..name.len].*;
                comptime std.mem.replaceScalar(u8, &key, '_', '-');
                const k = comptime key;
                switch (@TypeOf(v)) {
                    bool => w.entry(&k, "b", v),
                    i32 => w.entry(&k, "i", v),
                    else => w.entry(&k, "s", @as([]const u8, v)),
                }
            }
            w.endArray(all);
        }
    };
}

/// An order without a word more than what it is.
pub fn do(bus: *Bus, path: []const u8, face: []const u8, member: []const u8) Error!void {
    var buf: [64]u8 = undefined;
    const interface = std.fmt.bufPrint(&buf, service ++ ".{s}", .{face}) catch unreachable;
    _ = bus.call(.{ .to = service, .path = path, .interface = interface, .member = member, .asks = true }, "a{sv}", .{bus_mod.Empty{}}) catch |e| return failed(bus, e);
}

/// Opens the drive `block`, with its `password` if it is locked, and gives back where its files are.
pub fn mount(a: Gpa, bus: *Bus, block: []const u8, password: ?[]const u8) Error![:0]const u8 {
    var at = block;
    if (password) |p| {
        const m = bus.call(.{ .to = service, .path = block, .interface = service ++ ".Encrypted", .member = "Unlock", .asks = true }, "sa{sv}", .{ p, bus_mod.Empty{} }) catch |e| {
            const what = failed(bus, e);
            // The service has no name of its own for a wrong password.
            return if (what == error.Unreadable) error.Password else what;
        };
        var r = m.body();
        defer for ([_][]u8{ bus.buffers.scratch, bus.buffers.out }) |x| std.crypto.secureZero(u8, x);
        at = try a.dupe(u8, r.objectPath() catch return error.Unreadable);
    }
    const m = bus.call(.{ .to = service, .path = at, .interface = service ++ ".Filesystem", .member = "Mount", .asks = true }, "a{sv}", .{bus_mod.Empty{}}) catch |e| {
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
    try close(a, bus, &now, if (leaves) null else b, unit, progress, out);
    if (!leaves) return;
    // Files are closed by now: a drive that can't be turned off can be taken out all the same.
    out.leaves = true;
    if (unit.?.powers_off and !unit.?.optical) do(bus, unit.?.path, "Drive", "PowerOff") catch {} else if (unit.?.ejects) do(bus, unit.?.path, "Drive", "Eject") catch {};
}
/// Closes the files of `only`, or else of all that is on `unit`, and locks again what was locked.
pub fn close(a: Gpa, bus: *Bus, now: *const System, only: ?*const Block, unit: ?*const Unit, progress: *fs.Progress, out: *Out) Error!void {
    var parts: std.ArrayList(*const Block) = .empty;
    if (only) |b| try parts.append(a, b) else for (now.blocks) |*x| if (now.unit(x)) |u| if (u == unit) try parts.append(a, x);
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
