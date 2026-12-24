//! Pretend apps in the background, on a pretend bus, with the real part between them and whoever asks it. For the
//! tests here and those of a shell.
//!
//! They are `:1.30`, which is the app "slack"; `:1.31`, which knows no click, only its menu; and any other name. One
//! at a path that ends in "/old" answers only to its other name, and one in "/dead" never.

const std = @import("std");
const builtin = @import("builtin");
const zui = @import("zui");
const line = @import("line");
const tray = @import("tray.zig");
const host = @import("host.zig");
const put = @import("menu.zig").put;
const wire = zui.dbus.wire;
const bus = zui.dbus.bus;
const FakeBus = zui.dbus.testing.FakeBus;
const sys = zui.os.sys;
const eql = std.mem.eql;
const t = std.testing;
/// Tests look for leaks; `bench.zig` measures what the program does.
const gpa = if (builtin.is_test) t.allocator else std.heap.c_allocator;

pub const Stage = struct {
    room: line.place.Room,
    lines: [4][160]u8 = undefined,
    block: [4:null]?[*:0]const u8 = undefined,
    part: tray.Part,
    fake: FakeBus = .{},
    now: u64 = 1000 * std.time.ns_per_s,
    /// What apps were told, one line each.
    told: std.ArrayList(u8) = .empty,
    /// The last answer to a call.
    answer: [4096]u8 = undefined,
    answer_len: usize = 0,
    /// How large the picture is that they give, beside smaller ones; and what else they say.
    side: i32 = 48,
    title: []const u8 = "A pretend app",
    /// Where their menus are, or nothing.
    menu: []const u8 = "/pretend/menu",
    /// They hear, and don't answer.
    mute: bool = false,
    /// The menu has one row more.
    longer: bool = false,
    /// Changes a few bytes of all they say of themselves.
    spoils: ?std.Random = null,

    /// In place: it can't move afterwards.
    pub fn init(s: *Stage) !void {
        s.* = .{ .room = undefined, .part = undefined };
        try s.room.init();
        errdefer s.room.deinit();
        const dir = s.room.dir.slice();
        for (&s.lines, &s.block, [_][2][]const u8{ .{ "XDG_RUNTIME_DIR", "" }, .{ "XDG_STATE_HOME", "/state" }, .{ "XDG_DATA_HOME", "/data" }, .{ "XDG_DATA_DIRS", "/none" } }) |*l, *b, q| b.* = (try std.fmt.bufPrintSentinel(l, "{s}={s}{s}", .{ q[0], dir, q[1] }, 0)).ptr;
        const apps = try sys.Path.join(&.{ dir, "data/applications" });
        try sys.makePath(apps.slice(), 0o700);
        try zui.os.private_file.replace((try sys.Path.join(&.{ apps.slice(), "slack.desktop" })).slice(), "[Desktop Entry]\nName=Slack\nExec=slack\nIcon=slack\n");
        try s.start();
    }
    pub fn deinit(s: *Stage) void {
        s.stop();
        s.told.deinit(gpa);
        s.room.deinit();
    }
    pub fn env(s: *const Stage) sys.Environ {
        return .{ .block = &s.block };
    }

    /// The part begins, and ends.
    pub fn start(s: *Stage) !void {
        try s.begins();
        while (try s.turn()) {}
    }
    pub fn begins(s: *Stage) !void {
        try s.part.init(gpa, s.env());
        errdefer s.part.deinit();
        try s.connect();
    }
    fn connect(s: *Stage) !void {
        const l = &s.part.link;
        try l.prepare();
        s.fake = .{};
        try s.fake.start(&l.conn, .{ .in = l.in, .out = l.out, .scratch = l.scratch });
        l.works = true;
        l.again = null;
        s.part.now = s.now;
        s.part.begin();
    }
    /// The line to the bus is cut, and there is another at once.
    pub fn cut(s: *Stage) !void {
        s.fake.stop(&s.part.link.conn);
        s.part.lost();
        try s.connect();
        // It answers only after we had a turn.
        _ = s.part.work(s.now);
        while (try s.turn()) {}
    }
    /// Somebody else answers the oldest question that waits, as if it were that app: a title of theirs.
    pub fn forge(s: *Stage, title: []const u8) !void {
        var w: wire.Writer = .{ .buf = &s.fake.scratch };
        wire.begin(&w, .reply, wire.no_reply, 9999, .{ .reply_serial = s.part.pending.entries[0].serial, .sender = ":1.66", .destination = s.fake.unique_name, .signature = "a{sv}" });
        const a = w.beginArray(8);
        w.entry("Title", "s", title);
        w.endArray(a);
        s.fake.send(&w);
        while (try s.turn()) {}
    }
    pub fn stop(s: *Stage) void {
        s.fake.stop(&s.part.link.conn);
        s.part.link.works = false;
        s.part.deinit();
    }

    /// Everybody does what there is to do. False: there was nothing.
    pub fn turn(s: *Stage) !bool {
        var any = false;
        const conn = &s.part.link.conn;
        while (try s.fake.pending()) {
            any = true;
            const m = try s.fake.receive();
            if (eql(u8, m.member, "GetConnectionUnixProcessID")) s.fake.failWith(&m, "org.freedesktop.DBus.Error.UnixProcessIdUnknown", "no") else if (!s.fake.serveBus(&m)) try s.heard(&m);
        }
        var fds = [_]std.os.linux.pollfd{ conn.pollfd(), .{ .fd = s.part.server.fd, .events = std.os.linux.POLL.IN, .revents = 0 } };
        try sys.poll(&fds, 0);
        if (fds[0].revents != 0 or fds[1].revents != 0) any = true;
        try conn.pump(fds[0].revents);
        _ = s.part.work(s.now);
        try conn.flush();
        return any or try s.fake.pending();
    }
    /// So much later, and all is still again.
    pub fn wait(s: *Stage, ms: u64) !void {
        s.now += ms * std.time.ns_per_ms;
        while (try s.turn()) {}
    }

    /// An app says that it is there: by its own name, a path, or a name on the bus.
    pub fn register(s: *Stage, from: []const u8, what: []const u8) !void {
        _ = try s.call(from, host.watcher_name, "RegisterStatusNotifierItem", "s", .{what});
    }
    pub fn call(s: *Stage, from: []const u8, interface: []const u8, member: []const u8, comptime signature: []const u8, args: anytype) !wire.Message {
        var serial: u32 = 0;
        var w = s.fake.callFrom(from, host.watcher_path, interface, member, signature, &serial);
        inline for (signature, 0..) |_, k| w.value(signature[k .. k + 1], args[k]);
        s.fake.send(&w);
        s.answer_len = 0;
        while (try s.turn()) {}
        return wire.parse(s.answer[0..s.answer_len]);
    }
    pub fn says(s: *Stage, from: []const u8, path: []const u8, interface: []const u8, member: []const u8) !void {
        var w = s.fake.signal(from, path, interface, member, "");
        s.fake.send(&w);
        while (try s.turn()) {}
    }
    pub fn leaves(s: *Stage, name: []const u8) !void {
        var w = s.fake.signal(bus.bus_name, bus.bus_path, bus.bus_name, "NameOwnerChanged", "sss");
        for ([_][]const u8{ name, name, "" }) |q| w.string(q);
        s.fake.send(&w);
        while (try s.turn()) {}
    }
    /// What apps were told since the last time.
    pub fn expect(s: *Stage, words: []const u8) !void {
        try t.expectEqualStrings(words, s.told.items);
        s.told.clearRetainingCapacity();
    }

    /// An app hears something.
    fn heard(s: *Stage, m: *const wire.Message) !void {
        if (m.kind == .reply or m.kind == .failure) {
            s.answer_len = @min(m.data.len, s.answer.len);
            @memcpy(s.answer[0..s.answer_len], m.data[0..s.answer_len]);
            return;
        }
        // To everybody.
        if (m.kind == .signal) return;
        try s.told.print(gpa, "{s} {s}", .{ m.destination, m.member });
        if (std.mem.startsWith(u8, m.path, "/pretend")) try s.told.print(gpa, " {s}", .{m.path});
        var r = m.body();
        for (m.signature) |c| switch (c) {
            's', 'o' => try s.told.print(gpa, " {s}", .{try r.string()}),
            'i' => try s.told.print(gpa, " {d}", .{try r.int32()}),
            else => break,
        };
        try s.told.append(gpa, '\n');
        if (m.wantsReply()) try s.answers(m);
    }
    fn sends(s: *Stage, m: *const wire.Message, w: *wire.Writer) void {
        const r = s.spoils orelse return s.fake.send(w);
        wire.finish(w);
        // Beyond the head, which the bus writes itself; and mostly among the words, before the points.
        const from = (wire.parse(w.buf[0..w.len]) catch unreachable).body_start;
        const far = @min(w.len - from, if (r.boolean()) 300 else w.len);
        for (0..r.uintLessThan(usize, 4)) |_| w.buf[from + r.uintLessThan(usize, far)] = r.int(u8);
        // A real bus lets only whole ones through.
        if (wire.parse(w.buf[0..w.len])) |_| s.fake.send(w) else |_| s.fake.failFrom(m.destination, m, "org.freedesktop.DBus.Error.Failed", "spoiled");
    }
    fn answers(s: *Stage, m: *const wire.Message) !void {
        const f = &s.fake;
        if (s.mute) return;
        if (eql(u8, m.member, "GetAll")) {
            if (std.mem.endsWith(u8, m.path, "/dead")) return;
            var r = m.body();
            if (std.mem.endsWith(u8, m.path, "/old") != std.mem.startsWith(u8, try r.string(), "org.freedesktop")) return f.failFrom(m.destination, m, "org.freedesktop.DBus.Error.InvalidArgs", "not that one");
            var w = f.replyFrom(m.destination, m, "a{sv}");
            const a = w.beginArray(8);
            w.entry("Id", "s", @as([]const u8, if (eql(u8, m.destination, ":1.30")) "slack" else "pretend"));
            w.entry("Title", "s", s.title);
            w.entry("Status", "s", @as([]const u8, "Active"));
            w.entry("ItemIsMenu", "b", false);
            if (s.menu.len > 0) w.entry("Menu", "o", s.menu);
            w.beginStruct();
            w.string("IconPixmap");
            w.variant("a(iiay)");
            const list = w.beginArray(8);
            for ([_]i32{ 16, 24, s.side }) |side| {
                w.beginStruct();
                w.int32(side);
                w.int32(side);
                const bytes = w.beginArray(1);
                for (0..@intCast(side * side)) |_| w.raw(&.{ 255, @intCast(side), 20, 30 });
                w.endArray(bytes);
            }
            w.endArray(list);
            w.endArray(a);
            return s.sends(m, &w);
        }
        if (eql(u8, m.member, "GetLayout")) {
            var w = f.replyFrom(m.destination, m, "u(ia{sv}av)");
            w.uint32(1);
            const F = struct {
                fn one(q: *wire.Writer) void {
                    put(q, 1, &.{.{ "label", .{ .s = "_Show" } }}, &.{});
                }
                fn two(q: *wire.Writer) void {
                    put(q, 2, &.{ .{ "label", .{ .s = "More" } }, .{ "children-display", .{ .s = "submenu" } } }, &.{three});
                }
                fn three(q: *wire.Writer) void {
                    put(q, 3, &.{.{ "label", .{ .s = "Deep" } }}, &.{});
                }
                fn four(q: *wire.Writer) void {
                    put(q, 4, &.{.{ "label", .{ .s = "New" } }}, &.{});
                }
            };
            put(&w, 0, &.{}, if (s.longer) &.{ F.one, F.two, F.four } else &.{ F.one, F.two });
            return s.sends(m, &w);
        }
        if (eql(u8, m.member, "Activate") and eql(u8, m.destination, ":1.31")) return f.failFrom(m.destination, m, "org.freedesktop.DBus.Error.UnknownMethod", "none");
        if (eql(u8, m.member, "AboutToShow")) {
            var w = f.replyFrom(m.destination, m, "b");
            w.boolean(false);
            return f.send(&w);
        }
        var w = f.replyFrom(m.destination, m, "");
        f.send(&w);
    }
};
