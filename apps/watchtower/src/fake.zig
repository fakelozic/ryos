//! For the tests: a made-up systemd on a bus of its own, on a thread, as `bus.zig` finds the real
//! one. No test ever talks to the real one.

const std = @import("std");
const zui = @import("zui");
const sys = zui.os.sys;
const dbus = zui.dbus;
const linux = std.os.linux;

pub const Systemd = struct {
    pub const Unit = struct { name: []const u8, words: []const u8 = "", load: []const u8 = "loaded", active: []const u8 = "active", sub: []const u8 = "running" };
    pub const Answer = enum(u8) { yes, denied, dismissed, gone, mute };

    /// A unit that is turned on and off, and what was asked for it, in one letter each: Enable, Disable,
    /// reLoad, reset Failed, Restart, Try to restart, Stop.
    pub const Own = struct {
        name: []const u8,
        active: std.atomic.Value(Active) = .init(.gone),
        enabled: std.atomic.Value(bool) = .init(false),
        /// The desktop's target is there.
        desktop: bool = true,
        /// What becomes of it when it is started, and when it is stopped.
        starts: Active = .active,
        stops: Active = .gone,
        asked: [64]u8 = undefined,
        count: usize = 0,

        pub const Active = enum(u8) { gone, active, failed, activating };

        fn note(o: *Own, c: u8) void {
            if (o.count == o.asked.len) return;
            o.asked[o.count] = c;
            o.count += 1;
        }
        /// Only while nothing is asked.
        pub fn told(o: *Own) []const u8 {
            defer o.count = 0;
            return o.asked[0..o.count];
        }
    };

    gpa: std.mem.Allocator,
    line: [120:0]u8 = @splat(0),
    listener: sys.fd_t,
    thread: ?std.Thread = null,
    stop: std.atomic.Value(bool) = .init(false),
    bus: dbus.testing.FakeBus = .{},
    /// What it says to everything from now on.
    answer: std.atomic.Value(Answer) = .init(.yes),
    /// Calls that came.
    calls: std.atomic.Value(u32) = .init(0),

    units: []const Unit = &.{},
    /// Path and state of each unit file.
    files: []const [2][]const u8 = &.{},
    /// Of the start, microseconds.
    firmware: u64 = 0,
    finish: u64 = 0,
    /// The one unit that does what it is told.
    own: ?*Own = null,
    /// The last order, "StopUnit x.service replace", with "!" when a password may be asked for.
    order_buf: [200]u8 = undefined,
    order: []const u8 = "",

    /// `which` is "SYSTEM" or "SESSION".
    pub fn start(gpa: std.mem.Allocator, comptime which: []const u8) !*Systemd {
        const s = try gpa.create(Systemd);
        errdefer gpa.destroy(s);
        s.* = .{ .gpa = gpa, .listener = undefined };
        const name = "DBUS_" ++ which ++ "_BUS_ADDRESS=";
        const l = try std.fmt.bufPrint(&s.line, name ++ "unix:abstract=watchtower-test-{d}-{x}", .{ linux.getpid(), @intFromPtr(s) });
        const address = try dbus.conn.Address.parse(l[name.len..]);
        s.listener = @intCast(try sys.check(linux.socket(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0)));
        errdefer sys.close(s.listener);
        _ = try sys.check(linux.bind(s.listener, @ptrCast(&address.sockaddr), address.len));
        _ = try sys.check(linux.listen(s.listener, 4));
        return s;
    }
    /// For the environment of who shall find it.
    pub fn variable(s: *const Systemd) [*:0]const u8 {
        return &s.line;
    }
    pub fn play(s: *Systemd) !void {
        s.thread = try std.Thread.spawn(.{}, run, .{s});
    }
    pub fn deinit(s: *Systemd) void {
        s.stop.store(true, .release);
        if (s.thread) |t| t.join();
        sys.close(s.listener);
        s.gpa.destroy(s);
    }

    fn run(s: *Systemd) void {
        while (!s.stop.load(.acquire)) {
            var fds = [_]linux.pollfd{.{ .fd = s.listener, .events = linux.POLL.IN, .revents = 0 }};
            sys.poll(&fds, 20 * std.time.ns_per_ms) catch {};
            if (fds[0].revents == 0) continue;
            const fd = sys.check(linux.accept4(s.listener, null, null, linux.SOCK.CLOEXEC)) catch continue;
            s.bus = .{ .fd = @intCast(fd) };
            defer sys.close(s.bus.fd);
            s.serve() catch {};
        }
    }

    fn serve(s: *Systemd) !void {
        const f = &s.bus;
        _ = try f.readLine();
        try f.writeAll("OK 0123456789abcdef0123456789abcdef\r\n");
        if (std.mem.eql(u8, try f.readLine(), "NEGOTIATE_UNIX_FD")) {
            try f.writeAll("ERROR\r\n");
            _ = try f.readLine();
        }
        f.begun = true;
        while (!s.stop.load(.acquire)) {
            const m = f.receiveOther() catch |e| if (e == error.Timeout) continue else return e;
            if (m.kind != .call) continue;
            _ = s.calls.fetchAdd(1, .acq_rel);
            try s.tell(&m);
        }
    }

    fn obey(s: *Systemd, m: *const dbus.wire.Message, o: *Own) !void {
        const f = &s.bus;
        const Method = enum { ListUnitsByPatterns, GetUnitFileState, EnableUnitFiles, DisableUnitFiles, Reload, ResetFailedUnit, RestartUnit, TryRestartUnit, StopUnit };
        const what = std.meta.stringToEnum(Method, m.member) orelse return f.failWith(m, "org.freedesktop.DBus.Error.UnknownMethod", m.member);
        var r = m.body();
        const active = o.active.load(.acquire);
        switch (what) {
            .ListUnitsByPatterns => {
                try r.skip("as");
                const end = try r.arrayEnd(4);
                const name = if (r.pos < end) try r.string() else "";
                var w = f.reply(m, "a(ssssssouso)");
                const all = w.beginArray(8);
                const mine = std.mem.eql(u8, name, o.name);
                if (if (mine) active != .gone else o.desktop) {
                    w.beginStruct();
                    for ([_][]const u8{ name, "", "loaded", if (mine) @tagName(active) else "active", if (active == .activating) "auto-restart" else "running", "", "/x" }) |x| w.string(x);
                    w.uint32(0);
                    for ([_][]const u8{ "", "/" }) |x| w.string(x);
                }
                w.endArray(all);
                f.send(&w);
            },
            .GetUnitFileState => {
                if (!o.enabled.load(.acquire)) return f.failWith(m, "org.freedesktop.DBus.Error.FileNotFound", "no");
                var w = f.reply(m, "s");
                w.string("enabled");
                f.send(&w);
            },
            .EnableUnitFiles, .DisableUnitFiles => {
                o.note(if (what == .EnableUnitFiles) 'E' else 'D');
                o.enabled.store(what == .EnableUnitFiles, .release);
                var w = f.reply(m, if (what == .EnableUnitFiles) "ba(sss)" else "a(sss)");
                if (what == .EnableUnitFiles) w.boolean(true);
                w.endArray(w.beginArray(8));
                f.send(&w);
            },
            .Reload, .ResetFailedUnit => {
                o.note(if (what == .Reload) 'L' else 'F');
                if (what == .ResetFailedUnit and active == .failed) o.active.store(.gone, .release);
                var w = f.reply(m, "");
                f.send(&w);
            },
            .RestartUnit, .TryRestartUnit, .StopUnit => {
                o.note(m.member[0]);
                if (what == .StopUnit and active == .gone) return f.failWith(m, "org.freedesktop.systemd1.NoSuchUnit", "no");
                if (what != .TryRestartUnit or active == .active) o.active.store(if (what == .StopUnit) o.stops else o.starts, .release);
                var w = f.reply(m, "o");
                w.string("/org/freedesktop/systemd1/job/7");
                f.send(&w);
            },
        }
    }

    fn tell(s: *Systemd, m: *const dbus.wire.Message) !void {
        const f = &s.bus;
        const it = "org.freedesktop.systemd1.Manager";
        if (m.is(it, "StopUnit") or m.is(it, "StartUnit")) {
            var r = m.body();
            const unit = try r.string();
            s.order = try std.fmt.bufPrint(&s.order_buf, "{s} {s} {s}{s}", .{ m.member, unit, try r.string(), if (m.flags & 4 != 0) "!" else "" });
        }
        switch (s.answer.load(.acquire)) {
            .mute => return,
            .denied => return f.failWith(m, "org.freedesktop.DBus.Error.AccessDenied", "no"),
            .dismissed => return f.failWith(m, "org.freedesktop.DBus.Error.InteractiveAuthorizationRequired", "no"),
            .gone => return f.failWith(m, "org.freedesktop.systemd1.NoSuchUnit", "no"),
            .yes => {},
        }
        if (s.own) |o| if (std.mem.eql(u8, m.interface, it)) return s.obey(m, o);
        if (m.is(it, "ListUnitsByPatterns")) {
            var w = f.reply(m, "a(ssssssouso)");
            const all = w.beginArray(8);
            for (s.units) |u| {
                w.beginStruct();
                for ([_][]const u8{ u.name, u.words, u.load, u.active, u.sub, "", "/x" }) |x| w.string(x);
                w.uint32(0);
                for ([_][]const u8{ "", "/" }) |x| w.string(x);
            }
            w.endArray(all);
            f.send(&w);
        } else if (m.is(it, "ListUnitFilesByPatterns")) {
            var w = f.reply(m, "a(ss)");
            const all = w.beginArray(8);
            for (s.files) |x| {
                w.beginStruct();
                w.string(x[0]);
                w.string(x[1]);
            }
            w.endArray(all);
            f.send(&w);
        } else if (m.is("org.freedesktop.DBus.Properties", "Get")) {
            var r = m.body();
            _ = try r.string();
            const name = try r.string();
            var w = f.reply(m, "v");
            w.variant("t");
            w.uint64(if (std.mem.startsWith(u8, name, "Firmware")) s.firmware else s.finish);
            f.send(&w);
        } else {
            var w = f.reply(m, "o");
            w.string("/org/freedesktop/systemd1/job/7");
            f.send(&w);
        }
    }
};
