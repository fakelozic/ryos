//! Each app that is started gets a group of its own from systemd ("app-ryo-NAME-123.scope"). Then the
//! memory and work of all its processes can be told apart from others', here and in System Monitor.

const std = @import("std");
const zui = @import("zui");
const App = @import("app.zig").App;
const surface = zui.surface;
const wire = zui.dbus.wire;
const sys = zui.os.sys;

const sizes: zui.dbus.conn.Sizes = .{ .in = 8 << 10, .out = 16 << 10, .scratch = 8 << 10 };

pub const Scopes = struct {
    gpa: std.mem.Allocator,
    buffers: ?zui.dbus.conn.Buffers = null,
    conn: zui.dbus.Conn = undefined,
    works: bool = false,

    pub fn init(gpa: std.mem.Allocator, env: sys.Environ) Scopes {
        var s: Scopes = .{ .gpa = gpa };
        const b = zui.dbus.conn.Buffers.alloc(gpa, sizes) catch return s;
        s.buffers = b;
        s.conn = .init(b);
        // Without a session bus there are no groups, and nothing else is missing.
        if (s.conn.connectSession(env)) |_| {
            s.works = true;
        } else |_| {}
        return s;
    }

    pub fn deinit(s: *Scopes) void {
        if (s.works) s.conn.close();
        if (s.buffers) |b| b.free(s.gpa);
    }

    pub fn step(s: *Scopes, app: *App, loop: *surface.Loop, slot: *?usize) void {
        if (!s.works) return app.new.clearRetainingCapacity();
        if (slot.*) |i| {
            const got = loop.ready(i);
            loop.remove(i);
            slot.* = null;
            s.conn.pump(got) catch return s.end(app);
            // Answers don't matter: at worst an app stays in our own group.
            while (s.conn.next() catch return s.end(app)) |_| {}
        }
        if (s.conn.ready()) {
            for (app.new.items) |*n| s.ask(n.id.slice(), @intCast(n.pid));
            app.new.clearRetainingCapacity();
            s.conn.flush() catch return s.end(app);
        }
        slot.* = loop.add(s.conn.fd, s.conn.pollEvents()) catch null;
    }
    fn end(s: *Scopes, app: *App) void {
        s.conn.close();
        s.works = false;
        app.new.clearRetainingCapacity();
    }

    fn ask(s: *Scopes, id: []const u8, pid: u32) void {
        var serial: u32 = 0;
        var w = s.conn.beginCall("org.freedesktop.systemd1", "/org/freedesktop/systemd1", "org.freedesktop.systemd1.Manager", "StartTransientUnit", "ssa(sv)a(sa(sv))", &serial);
        body(&w, id, pid);
        _ = s.conn.send(&w);
    }
};

fn body(w: *wire.Writer, id: []const u8, pid: u32) void {
    var buf: [900]u8 = undefined;
    w.string(nameOf(&buf, id, pid));
    w.string("fail");
    const props = w.beginArray(8);
    w.beginStruct();
    w.string("PIDs");
    w.variant("au");
    const pids = w.beginArray(4);
    w.uint32(pid);
    w.endArray(pids);
    for ([_][2][]const u8{ .{ "Slice", "app.slice" }, .{ "CollectMode", "inactive-or-failed" }, .{ "Description", id } }) |p| {
        w.beginStruct();
        w.string(p[0]);
        w.variant("s");
        w.string(p[1]);
    }
    w.endArray(props);
    const aux = w.beginArray(8);
    w.endArray(aux);
}

/// systemd's spelling: letters, digits, ":", "_" and "." are themselves.
fn nameOf(buf: *[900]u8, id: []const u8, pid: u32) []const u8 {
    var w: std.Io.Writer = .fixed(buf);
    w.writeAll("app-ryo-") catch {};
    for (id[0..@min(id.len, 180)], 0..) |c, i| switch (c) {
        'a'...'z', 'A'...'Z', '0'...'9', ':', '_' => w.writeByte(c) catch {},
        '.' => (if (i == 0) w.writeAll("\\x2e") else w.writeByte(c)) catch {},
        else => w.print("\\x{x:0>2}", .{c}) catch {},
    };
    w.print("-{d}.scope", .{pid}) catch {};
    return w.buffered();
}

/// When memory runs out, the kernel ends an app and never the desktop. systemd gives its own apps the same number.
pub fn goesFirst(pid: i32) void {
    var b: [40]u8 = undefined;
    const path = std.fmt.bufPrintSentinel(&b, "/proc/{d}/oom_score_adj", .{pid}, 0) catch return;
    const fd = sys.open(path.ptr, .{ .ACCMODE = .WRONLY, .CLOEXEC = true }, 0) catch return;
    defer sys.close(fd);
    sys.writeAll(fd, "200") catch {};
}

test "an app goes before the desktop when memory runs out" {
    const t = std.testing;
    const block = [_:null]?[*:0]const u8{};
    const pid = try zui.os.spawn.spawn("/bin/sleep", &.{ "sleep", "20" }, .{ .environ = .{ .block = &block } });
    defer {
        zui.os.spawn.kill(pid);
        _ = zui.os.spawn.wait(pid) catch {};
    }
    goesFirst(pid);
    var b: [40]u8 = undefined;
    const path = try std.fmt.bufPrintSentinel(&b, "/proc/{d}/oom_score_adj", .{pid}, 0);
    const fd = try sys.open(path.ptr, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
    defer sys.close(fd);
    var out: [8]u8 = undefined;
    // More than that when we were given more ourselves: it can only be raised.
    try t.expect(try std.fmt.parseInt(u32, std.mem.trim(u8, out[0..try sys.read(fd, &out)], "\n"), 10) >= 200);
    goesFirst(std.math.maxInt(i32));
}

test "a group's name can be read back" {
    const t = std.testing;
    var b: [900]u8 = undefined;
    try t.expectEqualStrings("app-ryo-org.kde.dolphin-12.scope", nameOf(&b, "org.kde.dolphin", 12));
    try t.expectEqualStrings("app-ryo-my\\x2dapp\\x20\\xc3\\xbc-7.scope", nameOf(&b, "my-app \u{fc}", 7));
}

test "what systemd is asked for is well formed" {
    const t = std.testing;
    var scratch: [2048]u8 = undefined;
    var w: wire.Writer = .{ .buf = &scratch };
    wire.begin(&w, .call, 0, 1, .{ .destination = "a.b", .path = "/a", .interface = "a.b", .member = "C", .signature = "ssa(sv)a(sa(sv))" });
    body(&w, "tape", 44);
    wire.finish(&w);
    const m = try wire.parse(w.buf[0..w.len]);
    var r = m.body();
    try t.expectEqualStrings("app-ryo-tape-44.scope", try r.string());
    try t.expectEqualStrings("fail", try r.string());
    const end = try r.arrayEnd(8);
    try r.alignTo(8);
    try t.expectEqualStrings("PIDs", try r.string());
    try t.expectEqualStrings("au", try r.variant());
    _ = try r.arrayEnd(4);
    try t.expectEqual(44, try r.uint32());
    var n: usize = 0;
    while (r.pos < end) : (n += 1) {
        try r.alignTo(8);
        _ = try r.string();
        try t.expectEqualStrings("s", try r.variant());
        _ = try r.string();
    }
    try t.expectEqual(3, n);
}
