//! Bluetooth and the power mode: two services on the system's bus, BlueZ and power-profiles-daemon.
//! Without them their pages don't show, and nothing is asked.

const std = @import("std");
const zui = @import("zui");
const Name = @import("../app.zig").Name;
const dbus = zui.dbus;
const wire = dbus.wire;
const sys = zui.os.sys;
const linux = std.os.linux;
const Allocator = std.mem.Allocator;
const second = std.time.ns_per_s;

const bluez = "org.bluez";
const adapter_i = "org.bluez.Adapter1";
const device_i = "org.bluez.Device1";
const agent_i = "org.bluez.Agent1";
const agent_path = "/org/ryo/settings/agent";
const objects_i = "org.freedesktop.DBus.ObjectManager";
const props_i = dbus.bus.properties_interface;
const power = "net.hadess.PowerProfiles";
const power_path = "/net/hadess/PowerProfiles";

pub const Device = struct {
    path: Name,
    name: Name = .{},
    named: bool = false,
    paired: bool = false,
    connected: bool = false,
    /// It is being connected, paired or let go.
    busy: bool = false,
};

pub const Mode = enum {
    saver,
    balanced,
    performance,

    fn word(m: Mode) []const u8 {
        return switch (m) {
            .saver => "power-saver",
            .balanced => "balanced",
            .performance => "performance",
        };
    }
};

pub const Bus = struct {
    gpa: Allocator,
    conn: ?dbus.Conn = null,
    buffers: dbus.conn.Buffers = undefined,
    pending: dbus.bus.Pending(Tag, 16) = .{},

    /// The PC's own Bluetooth part. Empty: there is none.
    adapter: Name = .{},
    /// There may be one: the page is there from the start.
    likely: bool = false,
    on: bool = false,
    devices: [32]Device = undefined,
    count: usize = 0,
    /// Until then it looks around for new ones.
    finding: u64 = 0,
    /// What could not be done, once, for people.
    trouble: ?[]const u8 = null,

    /// Null: nobody answers for it.
    mode: ?Mode = null,
    fast: bool = false,

    const Tag = union(enum) { objects, power_all, agent, switched, find, power_set, device: struct { path: Name, what: enum { connect, disconnect, pair, trust } } };

    pub fn init(gpa: Allocator) Bus {
        return .{ .gpa = gpa };
    }
    pub fn deinit(b: *Bus) void {
        b.close();
    }

    /// Only a PC that has a Bluetooth part, or the service for the power mode, is asked at all.
    pub fn start(b: *Bus, env: sys.Environ) void {
        b.likely = if (sys.stat("/sys/class/bluetooth/hci0", true)) |_| true else |_| false;
        const service = if (sys.stat("/usr/share/dbus-1/system-services/net.hadess.PowerProfiles.service", true)) |_| true else |_| false;
        if (!b.likely and !service) return;
        const address = dbus.conn.Address.parse(env.get("DBUS_SYSTEM_BUS_ADDRESS") orelse "unix:path=/run/dbus/system_bus_socket") catch return;
        b.buffers = dbus.conn.Buffers.alloc(b.gpa, .{ .in = 128 << 10, .out = 16 << 10, .scratch = 8 << 10 }) catch return;
        var c: dbus.Conn = .init(b.buffers);
        c.connect(address) catch {
            b.buffers.free(b.gpa);
            b.likely = false;
            return;
        };
        b.conn = c;
        b.ask(b.likely, service);
    }
    pub fn close(b: *Bus) void {
        const c = &(b.conn orelse return);
        c.close();
        b.buffers.free(b.gpa);
        b.conn = null;
        b.likely = false;
        b.adapter = .{};
        b.count = 0;
        b.mode = null;
        b.pending.clear();
    }

    pub fn ask(b: *Bus, blue: bool, profiles: bool) void {
        const c = &b.conn.?;
        if (blue) {
            _ = dbus.bus.addMatch(c, .{ .sender = bluez, .interface = props_i, .member = "PropertiesChanged" });
            _ = dbus.bus.addMatch(c, .{ .sender = bluez, .interface = objects_i });
            _ = b.pending.expect(c.call(bluez, "/", objects_i, "GetManagedObjects", "", .{}), .objects);
            _ = b.pending.expect(c.call(bluez, "/org/bluez", "org.bluez.AgentManager1", "RegisterAgent", "os", .{ agent_path, "NoInputNoOutput" }), .agent);
        }
        if (profiles) {
            _ = dbus.bus.addMatch(c, .{ .sender = power, .interface = props_i, .member = "PropertiesChanged" });
            _ = b.pending.expect(c.call(power, power_path, props_i, "GetAll", "s", .{power}), .power_all);
        }
    }

    pub fn there(b: *const Bus) bool {
        return b.adapter.len > 0 or b.likely;
    }

    // ── what a person wants ──────────────────────────────────────────────────────────────────

    pub fn setOn(b: *Bus, on: bool) void {
        b.on = on;
        if (!on) b.finding = 0;
        const c = &(b.conn orelse return);
        _ = b.pending.expect(put(c, bluez, b.adapter.slice(), adapter_i, "Powered", .{ .on = on }), .switched);
    }
    pub fn setMode(b: *Bus, m: Mode) void {
        b.mode = m;
        const c = &(b.conn orelse return);
        _ = b.pending.expect(put(c, power, power_path, power, "ActiveProfile", .{ .words = m.word() }), .power_set);
    }
    /// Known ones are connected or let go; new ones become known first.
    pub fn use(b: *Bus, path: []const u8) void {
        const d = b.find(path) orelse return;
        if (d.busy) return;
        const c = &(b.conn orelse {
            // Without a bus, in tests, it just happens.
            if (d.paired) d.connected = !d.connected;
            d.paired = true;
            return;
        });
        const p: Name = .of(path);
        if (!d.paired) {
            _ = b.pending.expect(c.call(bluez, path, device_i, "Pair", "", .{}), .{ .device = .{ .path = p, .what = .pair } });
        } else if (d.connected) {
            _ = b.pending.expect(c.call(bluez, path, device_i, "Disconnect", "", .{}), .{ .device = .{ .path = p, .what = .disconnect } });
        } else {
            _ = b.pending.expect(c.call(bluez, path, device_i, "Connect", "", .{}), .{ .device = .{ .path = p, .what = .connect } });
        }
        d.busy = true;
    }
    pub fn look(b: *Bus, now: u64) void {
        b.finding = now + 30 * second;
        const c = &(b.conn orelse return);
        _ = b.pending.expect(c.call(bluez, b.adapter.slice(), adapter_i, "StartDiscovery", "", .{}), .find);
    }

    const To = union(enum) { on: bool, words: []const u8 };
    fn put(c: *dbus.Conn, who: []const u8, path: []const u8, interface: []const u8, name: []const u8, v: To) ?u32 {
        var serial: u32 = 0;
        var w = c.beginCall(who, path, props_i, "Set", "ssv", &serial);
        w.string(interface);
        w.string(name);
        switch (v) {
            .on => |on| {
                w.variant("b");
                w.boolean(on);
            },
            .words => |s| {
                w.variant("s");
                w.string(s);
            },
        }
        return if (c.send(&w)) serial else null;
    }

    // ── what comes back ──────────────────────────────────────────────────────────────────────

    pub fn deadline(b: *const Bus) ?u64 {
        return if (b.finding != 0) b.finding else null;
    }

    /// True: something is different now.
    pub fn step(b: *Bus, revents: i16, now: u64) bool {
        const c = &(b.conn orelse return false);
        var any = false;
        if (b.finding != 0 and now >= b.finding) {
            b.finding = 0;
            _ = c.call(bluez, b.adapter.slice(), adapter_i, "StopDiscovery", "", .{});
            any = true;
        }
        if (revents != 0) c.pump(revents) catch {
            b.close();
            return true;
        };
        while (c.next() catch {
            b.close();
            return true;
        }) |m| any = b.hear(&m) or any;
        return any;
    }

    fn hear(b: *Bus, m: *const wire.Message) bool {
        return b.heard(m) catch false;
    }
    fn heard(b: *Bus, m: *const wire.Message) !bool {
        if (m.kind == .reply or m.kind == .failure) return b.answered(m);
        if (m.kind == .call) {
            // Someone we are pairing with wants to be let in, or BlueZ is done with us.
            if (!std.mem.eql(u8, m.path, agent_path) or !std.mem.eql(u8, m.interface, agent_i)) {
                b.conn.?.fail(m, dbus.bus.errors.unknown_object, "");
            } else if (b.welcome(m)) b.conn.?.replyEmpty(m) else b.conn.?.fail(m, "org.bluez.Error.Rejected", "");
            return false;
        }
        var r = m.body();
        if (m.is(props_i, "PropertiesChanged")) {
            if (!std.mem.eql(u8, m.signature, "sa{sv}as")) return false;
            const interface = try r.string();
            if (std.mem.eql(u8, interface, power)) return b.powerIs(&r);
            return b.isNow(m.path, interface, &r);
        }
        if (m.is(objects_i, "InterfacesAdded") and std.mem.eql(u8, m.signature, "oa{sa{sv}}")) return b.object(&r);
        if (m.is(objects_i, "InterfacesRemoved") and std.mem.eql(u8, m.signature, "oas")) {
            const path = try r.objectPath();
            if (std.mem.eql(u8, path, b.adapter.slice())) {
                b.adapter = .{};
                b.on = false;
                b.count = 0;
                b.likely = false;
                return true;
            }
            for (b.devices[0..b.count], 0..) |*d, i| if (std.mem.eql(u8, d.path.slice(), path)) {
                std.mem.copyForwards(Device, b.devices[i .. b.count - 1], b.devices[i + 1 .. b.count]);
                b.count -= 1;
                return true;
            };
        }
        return false;
    }

    /// Only what was chosen here is let in: any device nearby can knock.
    fn welcome(b: *Bus, m: *const wire.Message) bool {
        if (std.mem.eql(u8, m.member, "Release") or std.mem.eql(u8, m.member, "Cancel")) return true;
        const service = std.mem.eql(u8, m.member, "AuthorizeService");
        if (!service and !std.mem.eql(u8, m.member, "RequestAuthorization") and !std.mem.eql(u8, m.member, "RequestConfirmation")) return false;
        if (!std.mem.startsWith(u8, m.signature, "o")) return false;
        var r = m.body();
        const d = b.find(r.objectPath() catch return false) orelse return false;
        return d.busy or service and d.paired;
    }

    fn answered(b: *Bus, m: *const wire.Message) !bool {
        const tag = b.pending.take(m) orelse return false;
        const good = m.kind == .reply;
        var r = m.body();
        switch (tag) {
            .objects => {
                b.likely = false;
                if (!good or !std.mem.eql(u8, m.signature, "a{oa{sa{sv}}}")) return true;
                const end = try r.arrayEnd(8);
                while (r.pos < end) {
                    try r.alignTo(8);
                    _ = try b.object(&r);
                }
            },
            .power_all => {
                if (!good or !std.mem.eql(u8, m.signature, "a{sv}")) return false;
                _ = try b.powerIs(&r);
            },
            .agent => return false,
            .switched => {
                if (good) return false;
                b.on = !b.on;
                b.trouble = "Bluetooth couldn’t be switched.";
            },
            .power_set => {
                if (good) return false;
                _ = b.pending.expect(b.conn.?.call(power, power_path, props_i, "GetAll", "s", .{power}), .power_all);
                b.trouble = "The power mode couldn’t be changed.";
            },
            .find => {
                if (good) return false;
                b.finding = 0;
                b.trouble = "Nearby devices couldn’t be looked for.";
            },
            .device => |q| {
                const d = b.find(q.path.slice()) orelse return false;
                d.busy = false;
                const c = &b.conn.?;
                if (!good) {
                    b.trouble = switch (q.what) {
                        .connect => "It couldn’t be connected. Is it on, and near?",
                        .disconnect => "It couldn’t be disconnected.",
                        .pair => "It couldn’t be paired. Is it still waiting for that?",
                        .trust => return false,
                    };
                } else if (q.what == .pair) {
                    // From now on it may connect by itself.
                    d.paired = true;
                    d.busy = true;
                    _ = b.pending.expect(put(c, bluez, q.path.slice(), device_i, "Trusted", .{ .on = true }), .{ .device = .{ .path = q.path, .what = .trust } });
                    _ = b.pending.expect(c.call(bluez, q.path.slice(), device_i, "Connect", "", .{}), .{ .device = .{ .path = q.path, .what = .connect } });
                } else if (q.what != .trust) d.connected = q.what == .connect;
            },
        }
        return true;
    }

    /// One object with all its interfaces.
    fn object(b: *Bus, r: *wire.Reader) !bool {
        const path = try r.objectPath();
        const end = try r.arrayEnd(8);
        var any = false;
        while (r.pos < end) {
            try r.alignTo(8);
            const interface = try r.string();
            if (std.mem.eql(u8, interface, adapter_i) and b.adapter.len == 0) b.adapter = .of(path);
            if (std.mem.eql(u8, interface, device_i) and b.find(path) == null and b.count < b.devices.len) {
                b.devices[b.count] = .{ .path = .of(path) };
                b.count += 1;
            }
            any = try b.isNow(path, interface, r) or any;
        }
        return any;
    }

    /// The properties that follow are what they are now.
    fn isNow(b: *Bus, path: []const u8, interface: []const u8, r: *wire.Reader) !bool {
        const end = try r.arrayEnd(8);
        const own = std.mem.eql(u8, interface, adapter_i) and std.mem.eql(u8, path, b.adapter.slice());
        const device = if (std.mem.eql(u8, interface, device_i)) b.find(path) else null;
        var any = false;
        while (r.pos < end) {
            try r.alignTo(8);
            const key = try r.string();
            const sig = try r.variant();
            const is = std.mem.eql;
            if (is(u8, sig, "b") and own and is(u8, key, "Powered")) {
                b.on = try r.boolean();
            } else if (device != null and is(u8, sig, "b") and is(u8, key, "Paired")) {
                device.?.paired = try r.boolean();
            } else if (device != null and is(u8, sig, "b") and is(u8, key, "Connected")) {
                device.?.connected = try r.boolean();
            } else if (device != null and is(u8, sig, "s") and is(u8, key, "Alias") and !device.?.named) {
                device.?.name = .of(try r.string());
            } else if (device != null and is(u8, sig, "s") and is(u8, key, "Name")) {
                device.?.name = .of(try r.string());
                device.?.named = true;
            } else {
                try r.skip(sig);
                continue;
            }
            any = true;
        }
        return any;
    }

    fn powerIs(b: *Bus, r: *wire.Reader) !bool {
        const end = try r.arrayEnd(8);
        var any = false;
        while (r.pos < end) {
            try r.alignTo(8);
            const key = try r.string();
            const sig = try r.variant();
            if (std.mem.eql(u8, key, "ActiveProfile") and std.mem.eql(u8, sig, "s")) {
                const v = try r.string();
                for (std.enums.values(Mode)) |m| if (std.mem.eql(u8, m.word(), v)) {
                    b.mode = m;
                };
                any = true;
            } else if (std.mem.eql(u8, key, "Profiles") and std.mem.eql(u8, sig, "aa{sv}")) {
                b.fast = false;
                const all = try r.arrayEnd(4);
                while (r.pos < all) {
                    const one = try r.arrayEnd(8);
                    while (r.pos < one) {
                        try r.alignTo(8);
                        const k = try r.string();
                        const s = try r.variant();
                        if (std.mem.eql(u8, k, "Profile") and std.mem.eql(u8, s, "s")) {
                            if (std.mem.eql(u8, try r.string(), Mode.performance.word())) b.fast = true;
                        } else try r.skip(s);
                    }
                }
                any = true;
            } else try r.skip(sig);
        }
        return any;
    }

    pub fn find(b: *Bus, path: []const u8) ?*Device {
        for (b.devices[0..b.count]) |*d| if (std.mem.eql(u8, d.path.slice(), path)) return d;
        return null;
    }
    /// Those that are shown: known ones, and while it looks around the new ones that say their name.
    pub fn shown(b: *const Bus, d: *const Device) bool {
        return d.paired or d.connected or (b.finding != 0 and d.named);
    }
};

const t = std.testing;
const fakes = dbus.testing;

fn say(w: *wire.Writer, key: []const u8, comptime sig: []const u8, v: anytype) void {
    w.entry(key, sig, v);
}

test "Bluetooth as BlueZ tells it, and what is asked of it" {
    const S = struct {
        var mem: fakes.TestBuffers = .{};
        var bus: Bus = undefined;
        var fake: fakes.FakeBus = .{};
        /// Until something is different.
        fn hearAll() !bool {
            while (true) {
                const m = try fakes.nextOf(&bus.conn.?);
                if (bus.hear(&m)) return true;
            }
        }
    };
    const b = &S.bus;
    b.* = .init(t.allocator);
    b.conn = @as(@typeInfo(@TypeOf(b.conn)).optional.child, undefined);
    try S.fake.start(&b.conn.?, S.mem.buffers());
    defer S.fake.stop(&b.conn.?);
    b.likely = true;
    b.ask(true, false);
    try t.expect(b.there());
    const f = &S.fake;
    const all = try f.receiveOther();
    try t.expect(all.is(objects_i, "GetManagedObjects"));
    {
        var w = f.replyFrom(":1.5", &all, "a{oa{sa{sv}}}");
        const list = w.beginArray(8);
        w.beginStruct();
        w.string("/org/bluez/hci0");
        var inside = w.beginArray(8);
        w.beginStruct();
        w.string(adapter_i);
        var props = w.beginArray(8);
        say(&w, "Powered", "b", true);
        say(&w, "Class", "u", @as(u32, 7));
        w.endArray(props);
        w.endArray(inside);
        w.beginStruct();
        w.string("/org/bluez/hci0/dev_1");
        inside = w.beginArray(8);
        w.beginStruct();
        w.string(device_i);
        props = w.beginArray(8);
        say(&w, "Alias", "s", "AA-BB");
        say(&w, "Name", "s", "Studio headphones");
        say(&w, "Paired", "b", true);
        say(&w, "Connected", "b", false);
        w.endArray(props);
        w.endArray(inside);
        w.beginStruct();
        w.string("/org/bluez/hci0/dev_2");
        inside = w.beginArray(8);
        w.beginStruct();
        w.string(device_i);
        props = w.beginArray(8);
        say(&w, "Alias", "s", "CC-DD");
        w.endArray(props);
        w.endArray(inside);
        w.endArray(list);
        f.send(&w);
    }
    try t.expect(try S.hearAll());
    try t.expect(b.on and b.count == 2 and b.adapter.len > 0);
    try t.expectEqualStrings("Studio headphones", b.devices[0].name.slice());
    try t.expect(b.shown(&b.devices[0]) and !b.shown(&b.devices[1]));
    const agent = try f.receiveOther();
    try t.expect(agent.is("org.bluez.AgentManager1", "RegisterAgent"));

    // Connecting: it says so once it is, and what goes wrong is said.
    b.use("/org/bluez/hci0/dev_1");
    try t.expect(b.devices[0].busy);
    var m = try f.receiveOther();
    try t.expect(m.is(device_i, "Connect"));
    var done = f.replyFrom(":1.5", &m, "");
    f.send(&done);
    try t.expect(try S.hearAll());
    try t.expect(b.devices[0].connected and !b.devices[0].busy);
    b.use("/org/bluez/hci0/dev_1");
    m = try f.receiveOther();
    try t.expect(m.is(device_i, "Disconnect"));
    f.failFrom(":1.5", &m, "org.bluez.Error.Failed", "no");
    try t.expect(try S.hearAll());
    try t.expect(b.devices[0].connected and b.trouble != null);

    // A new one: paired, then connected, and it may come by itself later.
    b.use("/org/bluez/hci0/dev_2");
    m = try f.receiveOther();
    try t.expect(m.is(device_i, "Pair"));
    done = f.replyFrom(":1.5", &m, "");
    f.send(&done);
    try t.expect(try S.hearAll());
    m = try f.receiveOther();
    try t.expect(m.is(props_i, "Set"));
    m = try f.receiveOther();
    try t.expect(m.is(device_i, "Connect"));
    // Whoever is let in is asked for by BlueZ.
    var serial: u32 = 0;
    var w = f.callFrom(":1.5", agent_path, agent_i, "RequestConfirmation", "ou", &serial);
    w.string("/org/bluez/hci0/dev_2");
    w.uint32(123456);
    f.send(&w);
    const asked = try fakes.nextOf(&b.conn.?);
    try t.expect(asked.kind == .call and !b.hear(&asked));
    m = try f.receiveOther();
    try t.expect(m.kind == .reply and m.reply_serial == serial);
    // Nobody else is: not one that isn't known, and not one that nobody chose.
    b.find("/org/bluez/hci0/dev_1").?.paired = false;
    for ([_][2][]const u8{ .{ "RequestAuthorization", "/org/bluez/hci0/dev_9" }, .{ "RequestAuthorization", "/org/bluez/hci0/dev_1" }, .{ "RequestPinCode", "/org/bluez/hci0/dev_2" } }) |q| {
        w = f.callFrom(":1.5", agent_path, agent_i, q[0], "o", &serial);
        w.string(q[1]);
        f.send(&w);
        const knock = try fakes.nextOf(&b.conn.?);
        try t.expect(!b.hear(&knock));
        m = try f.receiveOther();
        try t.expect(m.kind == .failure and m.reply_serial == serial);
    }

    // Off by the switch on the case, then the part is pulled out.
    var sig = f.signal(":1.5", "/org/bluez/hci0", props_i, "PropertiesChanged", "sa{sv}as");
    sig.string(adapter_i);
    const props = sig.beginArray(8);
    say(&sig, "Powered", "b", false);
    sig.endArray(props);
    const none = sig.beginArray(4);
    sig.endArray(none);
    f.send(&sig);
    try t.expect(try S.hearAll());
    try t.expect(!b.on);
    sig = f.signal(":1.5", "/", objects_i, "InterfacesRemoved", "oas");
    sig.string("/org/bluez/hci0");
    const gone = sig.beginArray(4);
    sig.string(adapter_i);
    sig.endArray(gone);
    f.send(&sig);
    try t.expect(try S.hearAll());
    try t.expect(!b.there());
}

test "the power mode, only where somebody answers for it" {
    const S = struct {
        var mem: fakes.TestBuffers = .{};
        var bus: Bus = undefined;
        var fake: fakes.FakeBus = .{};
    };
    const b = &S.bus;
    b.* = .init(t.allocator);
    b.conn = @as(@typeInfo(@TypeOf(b.conn)).optional.child, undefined);
    const f = &S.fake;
    try f.start(&b.conn.?, S.mem.buffers());
    defer f.stop(&b.conn.?);
    b.ask(false, true);
    try t.expectEqual(null, b.mode);
    var m = try f.receiveOther();
    {
        var w = f.replyFrom(":1.9", &m, "a{sv}");
        const all = w.beginArray(8);
        say(&w, "ActiveProfile", "s", "balanced");
        w.beginStruct();
        w.string("Profiles");
        w.variant("aa{sv}");
        const list = w.beginArray(4);
        for ([_][]const u8{ "power-saver", "balanced", "performance" }) |p| {
            const one = w.beginArray(8);
            say(&w, "Profile", "s", p);
            say(&w, "Driver", "s", "x");
            w.endArray(one);
        }
        w.endArray(list);
        w.endArray(all);
        f.send(&w);
    }
    while (b.mode == null) {
        const n = try fakes.nextOf(&b.conn.?);
        _ = b.hear(&n);
    }
    try t.expect(b.mode == .balanced and b.fast);
    b.setMode(.saver);
    m = try f.receiveOther();
    try t.expect(m.is(props_i, "Set"));
    f.failFrom(":1.9", &m, "x.No", "");
    while (b.trouble == null) {
        const n = try fakes.nextOf(&b.conn.?);
        _ = b.hear(&n);
    }
}
