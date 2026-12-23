//! A line to the desktop's bus or the system's, for a thread that may wait: a call, and its answer.

const std = @import("std");
const zui = @import("zui");
const sys = zui.os.sys;
const dbus = zui.dbus;
pub const Message = dbus.wire.Message;

pub const Call = struct {
    to: []const u8,
    path: []const u8,
    interface: []const u8,
    member: []const u8,
    /// The person may be asked for a password, and has all the time for it.
    asks: bool = false,
};

/// An `a{sv}` with nothing in it.
pub const Empty = struct {};

pub const Bus = struct {
    gpa: std.mem.Allocator,
    env: ?sys.Environ,
    which: enum { system, session },
    conn: ?dbus.Conn = null,
    buffers: dbus.conn.Buffers = undefined,
    /// When it last couldn't be reached.
    failed: u64 = 0,
    /// Set by another thread: nobody waits any more.
    stop: ?*const std.atomic.Value(bool) = null,
    /// What the other end called its error.
    why_buf: [120]u8 = undefined,
    why: []const u8 = "",

    /// How long an answer may take.
    patience: u64 = 3 * std.time.ns_per_s,

    /// So often a wait looks whether it is still wanted.
    const slice = 200 * std.time.ns_per_ms;

    pub const Error = error{ NoBus, Refused };

    fn stopped(b: *const Bus) bool {
        return if (b.stop) |s| s.load(.acquire) else false;
    }

    pub fn close(b: *Bus) void {
        if (b.conn) |*c| {
            c.close();
            b.buffers.free(b.gpa);
            b.conn = null;
        }
    }

    fn open(b: *Bus) Error!*dbus.Conn {
        if (b.conn) |*c| if (c.ready()) return c;
        const now = sys.monoNs();
        // One that isn't there is not looked for each second.
        if (b.failed != 0 and now - b.failed < 10 * std.time.ns_per_s) return error.NoBus;
        b.failed = now;
        const env = b.env orelse return error.NoBus;
        if (b.conn == null) {
            b.buffers = dbus.conn.Buffers.alloc(b.gpa, .{ .in = 1 << 20, .out = 16 << 10, .scratch = 16 << 10 }) catch return error.NoBus;
            b.conn = .init(b.buffers);
        }
        const c = &b.conn.?;
        switch (b.which) {
            .session => c.connectSession(env) catch return error.NoBus,
            .system => {
                const a = if (env.get("DBUS_SYSTEM_BUS_ADDRESS")) |t| dbus.conn.Address.parse(t) else dbus.conn.Address.path("/run/dbus/system_bus_socket");
                c.connect(a catch return error.NoBus) catch return error.NoBus;
            },
        }
        const until = sys.monoNs() + b.patience;
        while (!c.ready()) c.waitReady(slice) catch |e| {
            if (e == error.Timeout and sys.monoNs() < until and !b.stopped()) continue;
            c.close();
            return error.NoBus;
        };
        b.failed = 0;
        return c;
    }

    /// The answer, good until the next call. `Refused` when the other end said no: `why`.
    pub fn call(b: *Bus, what: Call, comptime signature: []const u8, args: anytype) Error!Message {
        b.why = "";
        const c = try b.open();
        var w = c.writer();
        const serial = c.nextSerial();
        dbus.wire.begin(&w, .call, if (what.asks) 4 else 0, serial, .{ .destination = what.to, .path = what.path, .interface = what.interface, .member = what.member, .signature = signature });
        inline for (args, 0..) |arg, i| {
            const at = comptime place(signature, i);
            if (@TypeOf(arg) == Empty) {
                w.endArray(w.beginArray(8));
                continue;
            }
            w.value(signature[at..][0..comptime dbus.wire.singleLength(signature[at..])], arg);
        }
        if (!c.send(&w)) return error.NoBus;
        const until = sys.monoNs() + @as(u64, if (what.asks) 10 * std.time.ns_per_min else b.patience);
        while (true) {
            const m = c.waitReply(serial, slice) catch |e| {
                if (e == error.Timeout and sys.monoNs() < until and !b.stopped()) continue;
                // An answer that comes later would be taken for another's.
                c.close();
                return error.NoBus;
            };
            if (m.kind == .reply) return m;
            const n = @min(m.error_name.len, b.why_buf.len);
            @memcpy(b.why_buf[0..n], m.error_name[0..n]);
            b.why = b.why_buf[0..n];
            return error.Refused;
        }
    }

    fn place(comptime signature: []const u8, comptime n: usize) usize {
        comptime var at: usize = 0;
        inline for (0..n) |_| at += comptime dbus.wire.singleLength(signature[at..]);
        return at;
    }

    /// One property, its reader at the value; null when it isn't there or of another type.
    pub fn property(b: *Bus, to: []const u8, path: []const u8, interface: []const u8, name: []const u8, signature: []const u8) ?dbus.wire.Reader {
        const m = b.call(.{ .to = to, .path = path, .interface = "org.freedesktop.DBus.Properties", .member = "Get" }, "ss", .{ interface, name }) catch return null;
        if (!std.mem.eql(u8, m.signature, "v")) return null;
        var r = m.body();
        const sig = r.variant() catch return null;
        return if (std.mem.eql(u8, sig, signature)) r else null;
    }
};

const testing = std.testing;
const Systemd = @import("fake.zig").Systemd;

test "a no is a no with its name, an answer that never comes ends the line, and the next call makes a new one" {
    const s = try Systemd.start(testing.allocator, "SYSTEM");
    defer s.deinit();
    s.finish = 7;
    try s.play();
    const env = [_:null]?[*:0]const u8{s.variable()};
    var b: Bus = .{ .gpa = testing.allocator, .env = .{ .block = &env }, .which = .system, .patience = 300 * std.time.ns_per_ms };
    defer b.close();
    const what: Call = .{ .to = "x.y", .path = "/x", .interface = "x.y", .member = "Do" };
    try testing.expectEqualStrings("o", (try b.call(what, "", .{})).signature);
    s.answer.store(.denied, .release);
    try testing.expectError(error.Refused, b.call(what, "", .{}));
    try testing.expectEqualStrings("org.freedesktop.DBus.Error.AccessDenied", b.why);
    s.answer.store(.mute, .release);
    const from = sys.monoNs();
    try testing.expectError(error.NoBus, b.call(what, "", .{}));
    const took = sys.monoNs() - from;
    try testing.expect(took >= 300 * std.time.ns_per_ms and took < 2 * std.time.ns_per_s);
    s.answer.store(.yes, .release);
    var r = b.property("x.y", "/x", "x.y", "Finish", "t").?;
    try testing.expectEqual(@as(u64, 7), try r.uint64());
    try testing.expectEqualStrings("", b.why);
    // Of another type than expected it is nothing.
    try testing.expect(b.property("x.y", "/x", "x.y", "Finish", "s") == null);
}

test "without a bus nothing waits, and it isn't looked for each time" {
    const env = [_:null]?[*:0]const u8{"DBUS_SYSTEM_BUS_ADDRESS=unix:abstract=watchtower-nobody-here"};
    var b: Bus = .{ .gpa = testing.allocator, .env = .{ .block = &env }, .which = .system };
    defer b.close();
    for (0..2) |_| try testing.expectError(error.NoBus, b.call(.{ .to = "x.y", .path = "/x", .interface = "x.y", .member = "Do" }, "", .{}));
    try testing.expect(b.failed != 0);
}

test "a bus that takes the line and says nothing holds nobody back who is stopped" {
    const s = try Systemd.start(testing.allocator, "SYSTEM");
    defer s.deinit();
    const env = [_:null]?[*:0]const u8{s.variable()};
    var stop: std.atomic.Value(bool) = .init(true);
    var b: Bus = .{ .gpa = testing.allocator, .env = .{ .block = &env }, .which = .system, .stop = &stop };
    defer b.close();
    const from = sys.monoNs();
    try testing.expectError(error.NoBus, b.call(.{ .to = "x.y", .path = "/x", .interface = "x.y", .member = "Do" }, "", .{}));
    try testing.expect(sys.monoNs() - from < 2 * std.time.ns_per_s);
}
