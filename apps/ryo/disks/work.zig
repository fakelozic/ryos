//! What is done to a disk: opened, let go of, checked, tested, erased, written on. One thing at a time, on a thread of its
//! own, through the system's disk service, which asks for the password where one is needed.
//!
//! What can't be taken back is checked again here, on what the service says at that moment: the disk must be the very one
//! the person was asked about, and the system must not run from it.

const std = @import("std");
const zui = @import("zui");
const frame = @import("frame");
const disks = @import("disks.zig");
const raw = @import("raw.zig");
const shared = frame.shared;
const udisks = shared.udisks;
const options = udisks.options;
const Bus = shared.bus.Bus;
const Progress = shared.fs.Progress;
const sys = zui.os.sys;
const linux = std.os.linux;
const Gpa = std.mem.Allocator;
const sec = std.time.ns_per_s;

pub const Format = enum {
    any,
    linux,

    pub fn kind(f: Format) []const u8 {
        return switch (f) {
            .any => "exfat",
            .linux => "ext4",
        };
    }
    /// So long a name may be, in bytes: the smallest both the files and their programs take.
    pub fn longest(f: Format) usize {
        return switch (f) {
            .any => 11,
            .linux => 16,
        };
    }
};

/// The disk the person meant.
pub const Target = struct { unit: []const u8, block: []const u8, device: []const u8, size: u64 };

pub const Order = union(enum) {
    /// Of these the text is the part's.
    open: []const u8,
    eject: []const u8,
    check: []const u8,
    repair: []const u8,
    /// The system's own files, while it runs.
    scrub,
    test_self: Target,
    erase: struct { disk: Target, name: []const u8, format: Format },
    write: struct { disk: Target, image: [:0]const u8 },
    /// A file is looked for, for `write`.
    choose: Target,

    pub const What = std.meta.Tag(Order);
};

pub const End = enum {
    good,
    /// It was done, and there are faults.
    faults,
    /// The person changed their mind.
    given_up,
    denied,
    busy,
    gone,
    /// It isn't the disk they were asked about, or the system runs from it.
    other,
    too_small,
    /// The image can't be read.
    image,
    /// It lies on the disk it is to be written on.
    on_itself,
    no_window,
    service,
    failed,
};

pub const Step = enum(u8) { begin, close, write, read_back, erase, read };

pub const Work = struct {
    gpa: Gpa,
    env: sys.Environ,
    arena: std.heap.ArenaAllocator,
    order: Order,
    /// Its name, for the words about it.
    name: []const u8,
    /// Whose page it is shown on.
    unit: []const u8,
    fd: linux.fd_t,
    thread: ?std.Thread = null,
    progress: Progress = .{},
    step: std.atomic.Value(Step) = .init(.begin),
    done: std.atomic.Value(bool) = .init(false),
    /// Can be read once it is done.
    end: End = .failed,
    /// Who still uses it.
    who: []const u8 = "",
    /// Where the files are; the image that was chosen.
    path: [:0]const u8 = "",
    size: u64 = 0,
    starts: bool = true,
    /// It can be taken out now.
    leaves: bool = false,

    /// `order`, `name` and `unit` are copied.
    pub fn begin(gpa: Gpa, env: sys.Environ, order: Order, name: []const u8, unit: []const u8) !*Work {
        const w = try gpa.create(Work);
        errdefer gpa.destroy(w);
        w.* = .{ .gpa = gpa, .env = env, .arena = .init(gpa), .order = undefined, .name = undefined, .unit = undefined, .fd = try sys.eventFd() };
        errdefer sys.close(w.fd);
        errdefer w.arena.deinit();
        const a = w.arena.allocator();
        w.order = try copy(a, order);
        w.name = try a.dupe(u8, name);
        w.unit = try a.dupe(u8, unit);
        w.thread = try std.Thread.spawn(.{ .stack_size = 1 << 20 }, run, .{w});
        return w;
    }
    fn copy(a: Gpa, o: Order) !Order {
        return switch (o) {
            .open => |b| .{ .open = try a.dupe(u8, b) },
            .eject => |b| .{ .eject = try a.dupe(u8, b) },
            .check => |b| .{ .check = try a.dupe(u8, b) },
            .repair => |b| .{ .repair = try a.dupe(u8, b) },
            .scrub => .scrub,
            .test_self => |d| .{ .test_self = try target(a, d) },
            .choose => |d| .{ .choose = try target(a, d) },
            .erase => |e| .{ .erase = .{ .disk = try target(a, e.disk), .name = try a.dupe(u8, e.name), .format = e.format } },
            .write => |e| .{ .write = .{ .disk = try target(a, e.disk), .image = try a.dupeSentinel(u8, e.image, 0) } },
        };
    }
    fn target(a: Gpa, d: Target) !Target {
        return .{ .unit = try a.dupe(u8, d.unit), .block = try a.dupe(u8, d.block), .device = try a.dupe(u8, d.device), .size = d.size };
    }
    /// It ends as soon as it can; `done` tells when.
    pub fn stop(w: *Work) void {
        w.progress.stop.store(true, .release);
    }
    pub fn deinit(w: *Work) void {
        w.stop();
        if (w.thread) |x| x.join();
        sys.close(w.fd);
        w.arena.deinit();
        w.gpa.destroy(w);
    }

    fn run(w: *Work) void {
        w.end = if (w.do()) |good| (if (good) .good else .faults) else |e| switch (e) {
            error.GivenUp, error.Stopped => .given_up,
            error.Denied => .denied,
            error.Busy => .busy,
            error.Gone => .gone,
            error.NoService => .service,
            error.Other => .other,
            error.Full => .too_small,
            error.Image => .image,
            error.OnItself => .on_itself,
            error.NoWindow => .no_window,
            error.Disk, error.Unreadable, error.Password, error.OutOfMemory => .failed,
        };
        w.done.store(true, .release);
        sys.wake(w.fd);
    }

    const Error = udisks.Error || raw.Error || error{ Other, OnItself, NoWindow };

    /// False: it was done, and something is wrong with the disk.
    fn do(w: *Work) Error!bool {
        const a = w.arena.allocator();
        var bus: Bus = .{ .gpa = w.gpa, .env = w.env, .which = .system, .stop = &w.progress.stop, .files = true };
        defer bus.close();
        switch (w.order) {
            .open => |b| w.path = try udisks.mount(a, &bus, b, null),
            .eject => |b| {
                var out: udisks.Out = .{};
                defer w.who = out.who;
                try udisks.eject(a, &bus, b, &w.progress, &out);
                w.leaves = out.leaves;
            },
            .check => |b| return w.look(a, &bus, b, "Check"),
            // What was mended is looked at again: a program that says it mended something may have left the rest.
            .repair => |b| return try w.look(a, &bus, b, "Repair") and try w.look(a, &bus, b, "Check"),
            .scrub => return w.scrub(&bus),
            .test_self => |d| return w.testSelf(a, &bus, d),
            .erase => |e| try w.erase(a, &bus, e.disk, e.name, e.format),
            .write => |e| return w.write(a, &bus, e.disk, e.image),
            .choose => {
                var own: Bus = .{ .gpa = w.gpa, .env = w.env, .which = .session, .stop = &w.progress.stop };
                defer own.close();
                w.path = try shared.choose.file(a, &own, "Choose an image", "Choose", .{ .name = "Disk images", .globs = &.{ "*.iso", "*.img", "*.raw", "*.ISO", "*.IMG" } });
                const f = try w.image(w.path);
                sys.close(f);
            },
        }
        return true;
    }
    fn at(w: *Work, s: Step) void {
        w.step.store(s, .release);
        w.progress.done.store(0, .monotonic);
        w.progress.total.store(0, .monotonic);
        sys.wake(w.fd);
    }

    /// Checks or mends the files of a part. That only works while nobody uses them: they are closed for it, and opened again.
    fn look(w: *Work, a: Gpa, bus: *Bus, block: []const u8, member: []const u8) Error!bool {
        const now = try udisks.system(a, bus);
        const b = now.block(block) orelse return error.Gone;
        const open = b.mounts.len > 0;
        for (b.mounts) |m| if (!now.theirs(m)) return error.Other;
        if (open) try w.close(a, bus, &now, b, null);
        defer if (open) {
            _ = udisks.mount(a, bus, block, null) catch |e| std.log.err("can't open \"{s}\" again after the check: {t}", .{ b.label, e });
        };
        w.at(.read);
        const m = bus.call(.{ .to = udisks.service, .path = block, .interface = udisks.service ++ ".Filesystem", .member = member, .asks = true }, "a{sv}", .{shared.bus.Empty{}}) catch |e| return udisks.failed(bus, e);
        var r = m.body();
        return r.boolean() catch error.Unreadable;
    }
    fn close(w: *Work, a: Gpa, bus: *Bus, now: *const udisks.System, only: ?*const udisks.Block, unit: ?*const udisks.Unit) Error!void {
        w.at(.close);
        var out: udisks.Out = .{};
        defer w.who = out.who;
        try udisks.close(a, bus, now, only, unit, &w.progress, &out);
    }

    // ── what can't be taken back ─────────────────────────────────────────────────────────────

    /// The disk that was meant, as it is now, all its files closed. Of it: something on it is opened when the system starts.
    fn mine(w: *Work, a: Gpa, bus: *Bus, d: Target) Error!bool {
        const now = try a.create(udisks.System);
        now.* = try udisks.system(a, bus);
        const all = disks.of(a, now, .{ .full = disks.nobody }) catch return error.OutOfMemory;
        const disk = for (all) |*x| {
            if (std.mem.eql(u8, x.unit, d.unit)) break x;
        } else return error.Gone;
        // Another card in the same reader, another stick at the same place.
        if (!std.mem.eql(u8, disk.block, d.block) or !std.mem.eql(u8, disk.device, d.device) or disk.size != d.size) return error.Other;
        if (!disk.erases()) return error.Other;
        const unit = now.unit(now.block(d.block) orelse return error.Gone) orelse return error.Gone;
        try w.close(a, bus, now, null, unit);
        w.at(.begin);
        return for (now.blocks) |*b| {
            if (b.at_start and now.unit(b) == unit) break true;
        } else false;
    }
    fn erase(w: *Work, a: Gpa, bus: *Bus, d: Target, name: []const u8, format: Format) Error!void {
        const at_start = try w.mine(a, bus, d);
        if (w.progress.stop.load(.acquire)) return error.Stopped;
        w.at(.erase);
        // Old computers, televisions and cars only know the old way of dividing a disk. It ends at 2 TB.
        const old = format == .any and d.size < 2_000_000_000_000;
        const face = udisks.service ++ ".Block";
        // What is opened at the start has to be forgotten there, or the computer waits for it each time. That asks for the
        // password once more, so only where it is needed.
        _ = bus.call(.{ .to = udisks.service, .path = d.block, .interface = face, .member = "Format", .asks = true }, "sa{sv}", .{ if (old) "dos" else "gpt", options(.{ .tear_down = at_start }) }) catch |e| return udisks.failed(bus, e);
        const purpose = if (old) "0x07" else switch (format) {
            .any => "ebd0a0a2-b9e5-4433-87c0-68b6b72699c7",
            .linux => "0fc63daf-8483-4772-8e79-3d69d8477de4",
        };
        const m = made: {
            const what: shared.bus.Call = .{ .to = udisks.service, .path = d.block, .interface = udisks.service ++ ".PartitionTable", .member = "CreatePartitionAndFormat", .asks = true };
            // Behind the first megabyte, as every program does; a size of 0 is all there is.
            const first: u64 = 1 << 20;
            const nothing: u64 = 0;
            break :made (switch (format) {
                .any => bus.call(what, "ttssa{sv}sa{sv}", .{ first, nothing, purpose, "", shared.bus.Empty{}, format.kind(), options(.{ .label = name }) }),
                // Else only root could write on it.
                .linux => bus.call(what, "ttssa{sv}sa{sv}", .{ first, nothing, purpose, "", shared.bus.Empty{}, format.kind(), options(.{ .label = name, .take_ownership = true }) }),
            }) catch |e| return udisks.failed(bus, e);
        };
        var r = m.body();
        const part = a.dupe(u8, r.objectPath() catch return error.Unreadable) catch return error.OutOfMemory;
        w.path = udisks.mount(a, bus, part, null) catch "";
    }

    fn image(w: *Work, path: [:0]const u8) Error!sys.fd_t {
        const f = sys.open(path.ptr, .{ .CLOEXEC = true, .NONBLOCK = true }, 0) catch return error.Image;
        errdefer sys.close(f);
        var s: linux.Statx = undefined;
        if (linux.errno(linux.statx(f, "", linux.AT.EMPTY_PATH, .BASIC_STATS, &s)) != .SUCCESS or s.mode & linux.S.IFMT != linux.S.IFREG or s.size == 0) return error.Image;
        w.size = s.size;
        w.starts = raw.starts(f);
        return f;
    }
    /// Whether the files at one of these places are on the same disk as `f`.
    fn lies(f: sys.fd_t, a: Gpa, s: *const udisks.System, unit: []const u8) Error!bool {
        const own = device(f, "") orelse return false;
        for (s.blocks) |*b| if (s.unit(b)) |u| if (std.mem.eql(u8, u.path, unit)) for (b.mounts) |m| {
            const there = device(linux.AT.FDCWD, a.dupeSentinel(u8, m, 0) catch return error.OutOfMemory) orelse continue;
            if (there[0] == own[0] and there[1] == own[1]) return true;
        };
        return false;
    }
    fn device(f: sys.fd_t, path: [:0]const u8) ?[2]u32 {
        var s: linux.Statx = undefined;
        if (linux.errno(linux.statx(f, path, if (path.len == 0) linux.AT.EMPTY_PATH else 0, .BASIC_STATS, &s)) != .SUCCESS) return null;
        return .{ s.dev_major, s.dev_minor };
    }
    fn write(w: *Work, a: Gpa, bus: *Bus, d: Target, path: [:0]const u8) Error!bool {
        const from = try w.image(path);
        defer sys.close(from);
        if (w.size > d.size) return error.Full;
        {
            const now = try udisks.system(a, bus);
            if (try lies(from, a, &now, d.unit)) return error.OnItself;
        }
        _ = try w.mine(a, bus, d);
        // Nobody else may have it open, and nothing stays in Linux's memory.
        const flags: linux.O = .{ .EXCL = true, .DIRECT = true };
        const to = try w.device_(bus, d, "rw", @bitCast(flags));
        defer sys.close(to);
        w.at(.write);
        try raw.write(from, to, w.size, &w.progress);
        w.at(.read_back);
        const good = try raw.same(from, to, w.size, &w.progress);
        // What is on it now is looked at anew.
        _ = bus.call(.{ .to = udisks.service, .path = d.block, .interface = udisks.service ++ ".Block", .member = "Rescan", .asks = true }, "a{sv}", .{shared.bus.Empty{}}) catch {};
        return good;
    }
    fn device_(w: *Work, bus: *Bus, d: Target, how: []const u8, flags: i32) Error!sys.fd_t {
        _ = w;
        return bus.callForFile(.{ .to = udisks.service, .path = d.block, .interface = udisks.service ++ ".Block", .member = "OpenDevice", .asks = true }, "sa{sv}", .{ how, options(.{ .flags = flags }) }) catch |e| return udisks.failed(bus, e);
    }

    // ── tests ────────────────────────────────────────────────────────────────────────────────

    /// A disk that knows how tests itself, in about two minutes. Of the others all is read once.
    fn testSelf(w: *Work, a: Gpa, bus: *Bus, d: Target) Error!bool {
        const now = try udisks.system(a, bus);
        const u = for (now.units) |*x| {
            if (std.mem.eql(u8, x.path, d.unit)) break x;
        } else return error.Gone;
        const face: []const u8 = if (!u.watch.on) "" else switch (u.watch.kind) {
            .none => "",
            .ata => udisks.service ++ ".Drive.Ata",
            .nvme => udisks.service ++ ".NVMe.Controller",
        };
        if (face.len > 0) own: {
            const call: shared.bus.Call = .{ .to = udisks.service, .path = d.unit, .interface = face, .member = "SmartSelftestStart", .asks = true };
            _ = bus.call(call, "sa{sv}", .{ "short", shared.bus.Empty{} }) catch |e| switch (udisks.failed(bus, e)) {
                // It was never made for that.
                error.Unreadable => break :own,
                else => |x| return x,
            };
            return w.wait(a, bus, d.unit, face);
        }
        const flags: linux.O = .{ .DIRECT = true };
        const f = try w.device_(bus, d, "r", @bitCast(flags));
        defer sys.close(f);
        w.at(.read);
        return try raw.read(f, d.size, &w.progress) == 0;
    }
    fn wait(w: *Work, a: Gpa, bus: *Bus, unit: []const u8, face: []const u8) Error!bool {
        w.at(.read);
        w.progress.total.store(100, .monotonic);
        var begun = false;
        const start = sys.monoNs();
        while (true) {
            for (0..20) |_| {
                if (w.progress.stop.load(.acquire)) {
                    // The line listens to the same "stop".
                    bus.stop = null;
                    _ = bus.call(.{ .to = udisks.service, .path = unit, .interface = face, .member = "SmartSelftestAbort", .asks = true }, "a{sv}", .{shared.bus.Empty{}}) catch {};
                    return error.Stopped;
                }
                sys.sleepNs(sec / 10);
            }
            _ = bus.call(.{ .to = udisks.service, .path = unit, .interface = face, .member = "SmartUpdate" }, "a{sv}", .{shared.bus.Empty{}}) catch {};
            const now = try udisks.system(a, bus);
            const u = for (now.units) |*x| {
                if (std.mem.eql(u8, x.path, unit)) break &x.watch;
            } else return error.Gone;
            if (std.mem.eql(u8, u.tested, "inprogress")) {
                begun = true;
                if (u.left >= 0 and u.left <= 100) w.progress.done.store(@intCast(100 - u.left), .monotonic);
                continue;
            }
            // Some take a moment before they say that they began, and until then tell of the last test.
            if (!begun and sys.monoNs() - start < 8 * sec) continue;
            return std.mem.eql(u8, u.tested, "success");
        }
    }
    /// Btrfs reads all its files and compares them with what it noted when they were written, while the computer is used. A
    /// service that comes with it does that, so it goes on without this window.
    fn scrub(w: *Work, bus: *Bus) Error!bool {
        const systemd = "org.freedesktop.systemd1";
        const unit = "btrfs-scrub@-.service";
        _ = bus.call(.{ .to = systemd, .path = "/org/freedesktop/systemd1", .interface = systemd ++ ".Manager", .member = "StartUnit", .asks = true }, "ss", .{ unit, "replace" }) catch |e| {
            if (e == error.Refused and std.mem.endsWith(u8, bus.why, ".InteractiveAuthorizationRequired")) return error.GivenUp;
            return udisks.failed(bus, e);
        };
        w.at(.read);
        // "@" and "-" and "." as systemd writes them in a path.
        const path = "/org/freedesktop/systemd1/unit/btrfs_2dscrub_40_2d_2eservice";
        const start = sys.monoNs();
        while (true) {
            for (0..10) |_| {
                if (w.progress.stop.load(.acquire)) return error.Stopped;
                sys.sleepNs(sec / 10);
            }
            var b: [32]u8 = undefined;
            const state = word(bus, systemd, path, systemd ++ ".Unit", "ActiveState", &b) orelse return error.Unreadable;
            if (std.mem.eql(u8, state, "activating") or std.mem.eql(u8, state, "active") or std.mem.eql(u8, state, "deactivating")) continue;
            // It may not have begun yet.
            if (std.mem.eql(u8, state, "inactive") and sys.monoNs() - start < sec * 3 / 2) continue;
            return std.mem.eql(u8, word(bus, systemd, path, systemd ++ ".Service", "Result", &b) orelse "", "success");
        }
    }
    fn word(bus: *Bus, to: []const u8, path: []const u8, face: []const u8, name: []const u8, buf: []u8) ?[]const u8 {
        var r = bus.property(to, path, face, name, "s") orelse return null;
        const s = r.string() catch return null;
        if (s.len > buf.len) return null;
        @memcpy(buf[0..s.len], s);
        return buf[0..s.len];
    }
};
