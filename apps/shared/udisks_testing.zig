//! A made-up disk service on a bus of its own, for the tests of who talks to one.

const std = @import("std");
const zui = @import("zui");
const sys = zui.os.sys;
const dbus = zui.dbus;
const linux = std.os.linux;
const t = std.testing;

/// A made-up UDisks2.
pub const Disks = struct {
    line: [120:0]u8 = @splat(0),
    vars: [2:null]?[*:0]const u8 = .{ null, "HOME=/home/anna" },
    listener: sys.fd_t,
    thread: ?std.Thread = null,
    stop: std.atomic.Value(bool) = .init(false),
    bus: dbus.testing.FakeBus = .{},
    mutex: zui.os.Mutex = .{},
    blocks: []Block,
    units: []Unit,
    /// What it answers to an order from now on: the end of an error's name, or null.
    no: ?[]const u8 = null,
    /// So often it is busy before it does what it is told.
    busy: u32 = 0,
    /// The orders that came: "Mount sdb1", …
    told: std.ArrayList(u8) = .empty,
    password: []const u8 = "right",
    /// What `Check` and `Repair` find: whether the files are in order.
    good: bool = true,
    /// The disk that `OpenDevice` opens. -1: it isn't opened.
    disk: sys.fd_t = -1,
    changed: std.atomic.Value(bool) = .init(false),

    pub const Block = struct { name: []const u8, drive: []const u8 = "", label: []const u8 = "", size: u64 = 32_000_000_000, usage: []const u8 = "filesystem", files: bool = true, parts: bool = false, ignore: bool = false, mount: []const u8 = "", to: []const u8 = "", crypt: bool = false, inside: []const u8 = "", backing: []const u8 = "", kind: []const u8 = "", device: []const u8 = "", part_of: []const u8 = "", offset: u64 = 0, purpose: []const u8 = "", part_name: []const u8 = "", read_only: bool = false, swap: bool = false, at_start: bool = false };
    pub const Unit = struct { name: []const u8, bus: []const u8 = "usb", removable: bool = true, powers_off: bool = true, optical: bool = false, model: []const u8 = "", vendor: []const u8 = "", turns: i32 = -1, watch: @FieldType(@import("udisks.zig").Watch, "kind") = .none, failing: bool = false, heat: f64 = 0, tested: []const u8 = "", left: i32 = -1 };

    pub fn start(blocks: []Block, held: []Unit) !*Disks {
        const d = try t.allocator.create(Disks);
        errdefer t.allocator.destroy(d);
        d.* = .{ .listener = undefined, .blocks = blocks, .units = held };
        const name = "DBUS_SYSTEM_BUS_ADDRESS=";
        const l = try std.fmt.bufPrint(&d.line, name ++ "unix:abstract=ryo-disks-test-{d}-{x}", .{ linux.getpid(), @intFromPtr(d) });
        d.vars[0] = &d.line;
        const address = try dbus.conn.Address.parse(l[name.len..]);
        d.listener = @intCast(try sys.check(linux.socket(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0)));
        errdefer sys.close(d.listener);
        _ = try sys.check(linux.bind(d.listener, @ptrCast(&address.sockaddr), address.len));
        _ = try sys.check(linux.listen(d.listener, 4));
        d.thread = try std.Thread.spawn(.{}, run, .{d});
        return d;
    }
    pub fn env(d: *Disks) sys.Environ {
        return .{ .block = &d.vars };
    }
    pub fn deinit(d: *Disks) void {
        d.stop.store(true, .release);
        if (d.thread) |x| x.join();
        sys.close(d.listener);
        d.told.deinit(t.allocator);
        t.allocator.destroy(d);
    }

    /// Each connection on a thread of its own: the watcher keeps one while orders come on another.
    fn run(d: *Disks) void {
        var all: [8]?std.Thread = @splat(null);
        var n: usize = 0;
        while (!d.stop.load(.acquire)) {
            var fds = [_]linux.pollfd{.{ .fd = d.listener, .events = linux.POLL.IN, .revents = 0 }};
            sys.poll(&fds, 20 * std.time.ns_per_ms) catch {};
            if (fds[0].revents == 0) continue;
            const fd = sys.check(linux.accept4(d.listener, null, null, linux.SOCK.CLOEXEC)) catch continue;
            if (n < all.len) {
                all[n] = std.Thread.spawn(.{}, talk, .{ d, @as(sys.fd_t, @intCast(fd)) }) catch null;
                n += 1;
            }
        }
        for (all) |x| if (x) |y| y.join();
    }
    fn talk(d: *Disks, fd: sys.fd_t) void {
        defer sys.close(fd);
        const f = t.allocator.create(dbus.testing.FakeBus) catch return;
        defer t.allocator.destroy(f);
        f.* = .{ .fd = fd };
        d.serve(f) catch {};
    }
    fn options(d: *Disks, r: *dbus.wire.Reader) !void {
        const end = try r.arrayEnd(8);
        while (r.pos < end) {
            try r.alignTo(8);
            const name = try r.string();
            const sig = try r.variant();
            if (std.mem.eql(u8, sig, "s")) try d.told.print(t.allocator, " {s}={s}", .{ name, try r.string() }) else if (!std.mem.eql(u8, sig, "b")) try r.skip(sig) else if (try r.boolean()) try d.told.print(t.allocator, " {s}", .{name});
        }
        try d.told.print(t.allocator, ") ", .{});
    }
    fn serve(d: *Disks, f: *dbus.testing.FakeBus) !void {
        _ = try f.readLine();
        try f.writeAll("OK 0123456789abcdef0123456789abcdef\r\n");
        if (std.mem.eql(u8, try f.readLine(), "NEGOTIATE_UNIX_FD")) {
            try f.writeAll("AGREE_UNIX_FD\r\n");
            _ = try f.readLine();
        }
        f.begun = true;
        while (!d.stop.load(.acquire)) {
            if (f.in_end == f.in_start) {
                var fds = [_]linux.pollfd{.{ .fd = f.fd, .events = linux.POLL.IN, .revents = 0 }};
                try sys.poll(&fds, 10 * std.time.ns_per_ms);
                if (fds[0].revents & (linux.POLL.HUP | linux.POLL.ERR) != 0) return;
                if (fds[0].revents == 0) {
                    if (f.match_count > 0 and d.changed.swap(false, .acq_rel)) {
                        var w = f.signal(":1.9", "/org/freedesktop/UDisks2", "org.freedesktop.DBus.ObjectManager", "InterfacesAdded", "oa{sa{sv}}");
                        w.string("/org/freedesktop/UDisks2/block_devices/x");
                        w.endArray(w.beginArray(8));
                        f.send(&w);
                    }
                    continue;
                }
            }
            const m = try f.receive();
            if (f.serveBus(&m) or m.kind != .call) continue;
            d.mutex.lock();
            defer d.mutex.unlock();
            try d.answer(f, &m);
        }
    }

    fn at(m: *const dbus.wire.Message) []const u8 {
        return m.path[std.mem.findScalarLast(u8, m.path, '/').? + 1 ..];
    }
    fn block(d: *Disks, name: []const u8) *Block {
        for (d.blocks) |*b| if (std.mem.eql(u8, b.name, name)) return b;
        unreachable;
    }
    fn answer(d: *Disks, f: *dbus.testing.FakeBus, m: *const dbus.wire.Message) !void {
        if (std.mem.eql(u8, m.member, "GetManagedObjects")) return d.objects(f, m);
        try d.told.print(t.allocator, "{s} {s}{s}, ", .{ m.member, at(m), if (m.flags & 4 != 0) "" else "?" });
        if (d.busy > 0) {
            d.busy -= 1;
            return f.failWith(m, "org.freedesktop.UDisks2.Error.DeviceBusy", "busy");
        }
        if (d.no) |no| {
            var buf: [100]u8 = undefined;
            return f.failWith(m, try std.fmt.bufPrint(&buf, "org.freedesktop.{s}", .{no}), "no");
        }
        const What = enum { Mount, Unmount, Unlock, Lock, PowerOff, Eject, Format, CreatePartitionAndFormat, Check, Repair, OpenDevice, Rescan, CanFormat, CanCheck, CanRepair, SmartSelftestStart, SmartSelftestAbort, SmartUpdate, SmartGetAttributes };
        switch (std.meta.stringToEnum(What, m.member).?) {
            .Mount => {
                const b = d.block(at(m));
                if (b.mount.len > 0) return f.failWith(m, "org.freedesktop.UDisks2.Error.AlreadyMounted", "it is");
                b.mount = b.to;
                var w = f.reply(m, "s");
                w.string(b.mount);
                f.send(&w);
            },
            .Unlock => {
                var r = m.body();
                if (!std.mem.eql(u8, try r.string(), d.password)) return f.failWith(m, "org.freedesktop.UDisks2.Error.Failed", "wrong");
                const b = d.block(at(m));
                b.inside = "dm0";
                var w = f.reply(m, "o");
                w.string("/org/freedesktop/UDisks2/block_devices/dm0");
                f.send(&w);
            },
            .Format => {
                var r = m.body();
                try d.told.print(t.allocator, "({s}", .{try r.string()});
                try d.options(&r);
                empty(f, m);
            },
            .CreatePartitionAndFormat => {
                var r = m.body();
                _ = try r.uint64();
                _ = try r.uint64();
                const purpose = try r.string();
                _ = try r.string();
                try r.skip("a{sv}");
                try d.told.print(t.allocator, "({s} {s}", .{ purpose, try r.string() });
                try d.options(&r);
                var w = f.reply(m, "o");
                w.string("/org/freedesktop/UDisks2/block_devices/made");
                f.send(&w);
            },
            .Check, .Repair => {
                var w = f.reply(m, "b");
                w.boolean(d.good);
                f.send(&w);
                if (std.mem.eql(u8, m.member, "Repair")) d.good = true;
            },
            .CanFormat, .CanCheck, .CanRepair => {
                var w = f.reply(m, "(bs)");
                w.beginStruct();
                w.boolean(true);
                w.string("");
                f.send(&w);
            },
            .OpenDevice => {
                if (d.disk < 0) return f.failWith(m, "org.freedesktop.UDisks2.Error.NotAuthorizedDismissed", "no");
                var buf: [256]u8 align(8) = undefined;
                var w: dbus.wire.Writer = .{ .buf = &buf };
                dbus.wire.begin(&w, .reply, 1, 999, .{ .reply_serial = m.serial, .sender = ":1.9", .destination = ":1.1", .signature = "h", .files = 1 });
                w.uint32(0);
                dbus.wire.finish(&w);
                try sendFile(f.fd, buf[0..w.len], d.disk);
            },
            .SmartGetAttributes => {
                var w = f.reply(m, "a{sv}");
                const all = w.beginArray(8);
                w.entry("percent_used", "y", @as(u8, 6));
                w.entry("temp_sensors", "aq", @as([]const u16, &.{ 300, 301 }));
                w.entry("total_data_written", "t", @as(u64, 14_200_000_000_000));
                w.endArray(all);
                f.send(&w);
            },
            .SmartSelftestStart => {
                for (d.units) |*u| if (std.mem.eql(u8, u.name, at(m))) {
                    if (u.watch == .none) return f.failWith(m, "org.freedesktop.UDisks2.Error.NotSupported", "no");
                    u.tested = "inprogress";
                    u.left = 60;
                };
                empty(f, m);
            },
            .SmartUpdate => {
                for (d.units) |*u| if (std.mem.eql(u8, u.name, at(m)) and std.mem.eql(u8, u.tested, "inprogress")) {
                    u.tested = if (d.good) "success" else "error_read";
                    u.left = -1;
                };
                empty(f, m);
            },
            else => |x| {
                if (x == .Unmount) d.block(at(m)).mount = "";
                if (x == .Lock) d.block(at(m)).inside = "";
                var w = f.reply(m, "");
                f.send(&w);
            },
        }
    }
    fn empty(f: *dbus.testing.FakeBus, m: *const dbus.wire.Message) void {
        var w = f.reply(m, "");
        f.send(&w);
    }
    fn sendFile(to: sys.fd_t, words: []const u8, file: sys.fd_t) !void {
        const head = @sizeOf(linux.cmsghdr);
        var control: [head + 8]u8 align(@alignOf(linux.cmsghdr)) = @splat(0);
        const first: *linux.cmsghdr = @ptrCast(&control);
        first.* = .{ .len = head + @sizeOf(sys.fd_t), .level = linux.SOL.SOCKET, .type = 1 }; // SCM_RIGHTS
        @memcpy(control[head..][0..@sizeOf(sys.fd_t)], std.mem.asBytes(&file));
        const from: std.posix.iovec_const = .{ .base = words.ptr, .len = words.len };
        const m: linux.msghdr_const = .{ .name = null, .namelen = 0, .iov = @ptrCast(&from), .iovlen = 1, .control = &control, .controllen = control.len, .flags = 0 };
        _ = try sys.check(linux.sendmsg(to, &m, linux.MSG.NOSIGNAL));
    }
    fn objects(d: *Disks, f: *dbus.testing.FakeBus, m: *const dbus.wire.Message) !void {
        var w = f.reply(m, "a{oa{sa{sv}}}");
        var buf: [200]u8 = undefined;
        const all = w.beginArray(8);
        for (d.blocks) |*b| {
            w.beginStruct();
            w.string(try std.fmt.bufPrint(&buf, "/org/freedesktop/UDisks2/block_devices/{s}", .{b.name}));
            const faces = w.beginArray(8);
            {
                w.beginStruct();
                w.string("org.freedesktop.UDisks2.Block");
                const props = w.beginArray(8);
                w.entry("Drive", "o", if (b.drive.len > 0) @as([]const u8, try std.fmt.bufPrint(&buf, "/org/freedesktop/UDisks2/drives/{s}", .{b.drive})) else "/");
                w.entry("CryptoBackingDevice", "o", if (b.backing.len > 0) @as([]const u8, try std.fmt.bufPrint(&buf, "/org/freedesktop/UDisks2/block_devices/{s}", .{b.backing})) else "/");
                w.entry("IdLabel", "s", b.label);
                w.entry("IdUsage", "s", b.usage);
                w.entry("Size", "t", b.size);
                w.entry("HintIgnore", "b", b.ignore);
                w.entry("IdType", "s", b.kind);
                w.entry("ReadOnly", "b", b.read_only);
                {
                    w.beginStruct();
                    w.string("Configuration");
                    w.variant("a(sa{sv})");
                    const all_ = w.beginArray(8);
                    if (b.at_start) {
                        w.beginStruct();
                        w.string("fstab");
                        w.endArray(w.beginArray(8));
                    }
                    w.endArray(all_);
                }
                if (b.device.len > 0) {
                    w.beginStruct();
                    w.string("Device");
                    w.variant("ay");
                    const one = w.beginArray(1);
                    w.raw(b.device);
                    w.byte(0);
                    w.endArray(one);
                }
                // Something new it may have one day.
                w.entry("Numbers", "at", @as([]const u64, &.{ 1, 2 }));
                w.endArray(props);
            }
            if (b.files) {
                w.beginStruct();
                w.string("org.freedesktop.UDisks2.Filesystem");
                const props = w.beginArray(8);
                w.beginStruct();
                w.string("MountPoints");
                w.variant("aay");
                const list = w.beginArray(4);
                if (b.mount.len > 0) {
                    const one = w.beginArray(1);
                    w.raw(b.mount);
                    w.byte(0);
                    w.endArray(one);
                }
                w.endArray(list);
                w.endArray(props);
            }
            if (b.crypt) {
                w.beginStruct();
                w.string("org.freedesktop.UDisks2.Encrypted");
                const props = w.beginArray(8);
                w.entry("CleartextDevice", "o", if (b.inside.len > 0) @as([]const u8, try std.fmt.bufPrint(&buf, "/org/freedesktop/UDisks2/block_devices/{s}", .{b.inside})) else "/");
                w.endArray(props);
            }
            if (b.parts) {
                w.beginStruct();
                w.string("org.freedesktop.UDisks2.PartitionTable");
                const props = w.beginArray(8);
                w.entry("Type", "s", "gpt");
                w.endArray(props);
            }
            if (b.part_of.len > 0) {
                w.beginStruct();
                w.string("org.freedesktop.UDisks2.Partition");
                const props = w.beginArray(8);
                w.entry("Table", "o", @as([]const u8, try std.fmt.bufPrint(&buf, "/org/freedesktop/UDisks2/block_devices/{s}", .{b.part_of})));
                w.entry("Offset", "t", b.offset);
                w.entry("Type", "s", b.purpose);
                w.entry("Name", "s", b.part_name);
                w.endArray(props);
            }
            if (b.swap) {
                w.beginStruct();
                w.string("org.freedesktop.UDisks2.Swapspace");
                const props = w.beginArray(8);
                w.entry("Active", "b", true);
                w.endArray(props);
            }
            w.endArray(faces);
        }
        for (d.units) |*u| {
            w.beginStruct();
            w.string(try std.fmt.bufPrint(&buf, "/org/freedesktop/UDisks2/drives/{s}", .{u.name}));
            const faces = w.beginArray(8);
            w.beginStruct();
            w.string("org.freedesktop.UDisks2.Drive");
            const props = w.beginArray(8);
            w.entry("ConnectionBus", "s", u.bus);
            w.entry("Removable", "b", u.removable);
            w.entry("CanPowerOff", "b", u.powers_off);
            w.entry("Ejectable", "b", u.optical);
            w.entry("Optical", "b", u.optical);
            w.entry("Model", "s", u.model);
            w.entry("Vendor", "s", u.vendor);
            w.entry("RotationRate", "i", u.turns);
            w.endArray(props);
            if (u.watch == .nvme) {
                w.beginStruct();
                w.string("org.freedesktop.UDisks2.NVMe.Controller");
                const own = w.beginArray(8);
                w.entry("SmartCriticalWarning", "as", @as([]const []const u8, if (u.failing) &.{"spare"} else &.{}));
                w.entry("SmartTemperature", "q", @as(u16, @intFromFloat(u.heat)));
                w.entry("SmartPowerOnHours", "t", @as(u64, 100));
                w.entry("SmartSelftestStatus", "s", u.tested);
                w.entry("SmartSelftestPercentRemaining", "i", u.left);
                w.endArray(own);
            }
            if (u.watch == .ata) {
                w.beginStruct();
                w.string("org.freedesktop.UDisks2.Drive.Ata");
                const own = w.beginArray(8);
                w.entry("SmartEnabled", "b", true);
                w.entry("SmartFailing", "b", u.failing);
                w.entry("SmartTemperature", "d", u.heat);
                w.entry("SmartPowerOnSeconds", "t", @as(u64, 7200));
                w.entry("SmartNumBadSectors", "x", @as(i64, -1));
                w.entry("SmartSelftestStatus", "s", u.tested);
                w.entry("SmartSelftestPercentRemaining", "i", u.left);
                w.endArray(own);
            }
            w.endArray(faces);
        }
        w.endArray(all);
        f.send(&w);
    }
};
