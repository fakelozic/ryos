//! The two things Settings asks of the session's bus: a message to try them out, and a window to choose a
//! picture in. It is connected only while it waits for an answer.

const std = @import("std");
const zui = @import("zui");
const Name = @import("../app.zig").Name;
const Job = @import("../job.zig").Job;
const dbus = zui.dbus;
const wire = dbus.wire;
const sys = zui.os.sys;
const Allocator = std.mem.Allocator;
const second = std.time.ns_per_s;
/// No more files are taken at once.
const most_picked = 500;

const portal = "org.freedesktop.portal.Desktop";
const portal_path = "/org/freedesktop/portal/desktop";
const chooser = "org.freedesktop.portal.FileChooser";
const request = "org.freedesktop.portal.Request";

pub const News = union(enum) {
    /// The message is on its way to the person, or nobody was there to show it.
    sent: bool,
    /// Files were chosen, or none: they are in `Talk.picked`.
    chosen,
    /// No window to choose in could be opened.
    unable,
};

pub const Talk = struct {
    gpa: Allocator,
    conn: ?dbus.Conn = null,
    buffers: dbus.conn.Buffers = undefined,
    note: ?u32 = null,
    note_until: u64 = 0,
    open: ?u32 = null,
    /// Where the answer to `open` comes from.
    handle: Name = .{},
    picked: std.ArrayList(sys.Path) = .empty,
    choosing: bool = false,
    /// A program that does the same where the desktop has no window of its own for it.
    job: Job = .{},
    tried: usize = 0,

    pub fn init(gpa: Allocator) Talk {
        return .{ .gpa = gpa };
    }
    pub fn deinit(k: *Talk) void {
        k.close();
        k.job.deinit(k.gpa);
        k.picked.deinit(k.gpa);
    }
    fn connect(k: *Talk, env: sys.Environ) bool {
        if (k.conn != null) return true;
        k.buffers = dbus.conn.Buffers.alloc(k.gpa, .{ .in = 256 << 10, .out = 16 << 10, .scratch = 16 << 10 }) catch return false;
        var c: dbus.Conn = .init(k.buffers);
        c.connectSession(env) catch {
            k.buffers.free(k.gpa);
            return false;
        };
        k.conn = c;
        return true;
    }
    fn close(k: *Talk) void {
        const c = &(k.conn orelse return);
        c.close();
        k.buffers.free(k.gpa);
        k.conn = null;
        k.note = null;
        k.open = null;
        k.handle = .{};
    }

    /// False: there is no bus.
    pub fn send(k: *Talk, env: sys.Environ, now: u64) bool {
        if (!k.connect(env)) return false;
        k.sendOn(now);
        return k.note != null;
    }
    fn sendOn(k: *Talk, now: u64) void {
        const c = &k.conn.?;
        var serial: u32 = 0;
        var w = c.beginCall("org.freedesktop.Notifications", "/org/freedesktop/Notifications", "org.freedesktop.Notifications", "Notify", "susssasa{sv}i", &serial);
        w.string("Settings");
        w.uint32(0);
        w.string("ryo-settings");
        w.string("This is a test");
        w.string("Messages from your apps look like this.");
        w.endArray(w.beginArray(4));
        const hints = w.beginArray(8);
        w.entry("desktop-entry", "s", "ryo-settings");
        w.endArray(hints);
        w.int32(-1);
        k.note = if (c.send(&w)) serial else null;
        k.note_until = now + 5 * second;
    }

    /// Opens a window to choose pictures in. The answer comes with `step`.
    pub fn choose(k: *Talk, env: sys.Environ) void {
        if (k.choosing) return;
        k.choosing = true;
        k.picked.clearRetainingCapacity();
        k.tried = 0;
        if (k.connect(env)) k.chooseOn();
    }
    fn chooseOn(k: *Talk) void {
        const c = &k.conn.?;
        // Whatever name the request gets: only we hear of it.
        _ = dbus.bus.addMatch(c, .{ .sender = portal, .interface = request, .member = "Response" });
        var serial: u32 = 0;
        var w = c.beginCall(portal, portal_path, chooser, "OpenFile", "ssa{sv}", &serial);
        w.string("");
        w.string("Add images");
        const options = w.beginArray(8);
        w.entry("modal", "b", true);
        w.entry("multiple", "b", true);
        w.beginStruct();
        w.string("filters");
        w.variant("a(sa(us))");
        const filters = w.beginArray(8);
        w.beginStruct();
        w.string("Images");
        const kinds = w.beginArray(8);
        for ([_][]const u8{ "image/png", "image/jpeg", "image/webp" }) |m| {
            w.beginStruct();
            w.uint32(1);
            w.string(m);
        }
        w.endArray(kinds);
        w.endArray(filters);
        w.endArray(options);
        k.open = if (c.send(&w)) serial else null;
    }

    pub fn deadline(k: *const Talk) ?u64 {
        return if (k.note != null) k.note_until else null;
    }

    /// What came of it. Call it again until it says nothing.
    pub fn step(k: *Talk, env: sys.Environ, revents: i16, now: u64) ?News {
        if (k.job.step(k.gpa)) |good| {
            const said = std.mem.trimEnd(u8, k.job.said.items, "\n");
            k.choosing = false;
            var lines = std.mem.tokenizeScalar(u8, said, '\n');
            if (good) while (lines.next()) |l| k.pick(sys.Path.from(l) catch continue);
            return .chosen;
        }
        if (k.conn) |*c| {
            if (revents != 0) c.pump(revents) catch k.close();
        }
        while (k.conn) |*c| {
            const m = (c.next() catch {
                k.close();
                break;
            }) orelse break;
            if (k.hear(&m) catch null) |n| return n;
        }
        if (k.note != null and now >= k.note_until) {
            k.note = null;
            return .{ .sent = false };
        }
        // Nobody on the bus has such a window: one of the usual programs may.
        if (k.choosing and k.open == null and k.handle.len == 0 and !k.job.runs()) {
            const programs = [_][]const [*:0]const u8{
                &.{ "kdialog", "--title", "Add images", "--multiple", "--separate-output", "--getopenfilename", ".", "image/png image/jpeg image/webp" },
                &.{ "zenity", "--file-selection", "--multiple", "--separator=\n", "--title=Add images", "--file-filter=Images | *.png *.jpg *.jpeg *.webp" },
            };
            while (k.tried < programs.len) {
                k.tried += 1;
                if (k.job.start(env, programs[k.tried - 1], "")) return null;
            }
            k.choosing = false;
            return .unable;
        }
        if (k.conn != null and k.note == null and !k.choosing) k.close();
        return null;
    }

    fn hear(k: *Talk, m: *const wire.Message) !?News {
        if (m.kind == .reply or m.kind == .failure) {
            if (k.note == m.reply_serial) {
                k.note = null;
                return .{ .sent = m.kind == .reply };
            }
            if (k.open == m.reply_serial) {
                k.open = null;
                var r = m.body();
                if (m.kind == .reply and std.mem.eql(u8, m.signature, "o")) k.handle = .of(try r.objectPath());
            }
            return null;
        }
        if (!m.is(request, "Response") or !std.mem.eql(u8, m.signature, "ua{sv}")) return null;
        if (!k.choosing or (k.handle.len > 0 and !std.mem.eql(u8, m.path, k.handle.slice()))) return null;
        k.choosing = false;
        k.handle = .{};
        k.open = null;
        var r = m.body();
        if (try r.uint32() != 0) return .chosen;
        const end = try r.arrayEnd(8);
        while (r.pos < end) {
            try r.alignTo(8);
            const key = try r.string();
            const sig = try r.variant();
            if (std.mem.eql(u8, key, "uris") and std.mem.eql(u8, sig, "as")) {
                const list = try r.arrayEnd(4);
                while (r.pos < list) k.pick(pathOf(try r.string()) orelse continue);
            } else try r.skip(sig);
        }
        return .chosen;
    }
    fn pick(k: *Talk, path: sys.Path) void {
        if (k.picked.items.len < most_picked) k.picked.append(k.gpa, path) catch {};
    }
};

/// "file:///home/a%20b.png": "/home/a b.png".
pub fn pathOf(uri: []const u8) ?sys.Path {
    const start = "file://";
    if (!std.mem.startsWith(u8, uri, start ++ "/")) return null;
    var out: [std.os.linux.PATH_MAX]u8 = undefined;
    var n: usize = 0;
    var i: usize = start.len;
    while (i < uri.len and n < out.len) : (n += 1) {
        if (uri[i] == '%' and i + 2 < uri.len) {
            out[n] = std.fmt.parseInt(u8, uri[i + 1 ..][0..2], 16) catch return null;
            i += 3;
        } else {
            out[n] = uri[i];
            i += 1;
        }
    }
    return if (i < uri.len) null else sys.Path.from(out[0..n]) catch null;
}

const t = std.testing;
const fakes = dbus.testing;

test "a message to try, and a picture that is chosen" {
    const S = struct {
        var mem: fakes.TestBuffers = .{};
        var talk: Talk = undefined;
        var fake: fakes.FakeBus = .{};
    };
    const env: sys.Environ = .{ .block = &[_:null]?[*:0]const u8{} };
    const k = &S.talk;
    k.* = .init(t.allocator);
    k.conn = @as(@typeInfo(@TypeOf(k.conn)).optional.child, undefined);
    const f = &S.fake;
    try f.start(&k.conn.?, S.mem.buffers());
    defer f.stop(&k.conn.?);
    k.sendOn(0);
    var m = try f.receiveOther();
    try t.expect(m.is("org.freedesktop.Notifications", "Notify"));
    var w = f.replyFrom(":1.3", &m, "u");
    w.uint32(4);
    f.send(&w);
    var got = try fakes.nextOfKind(&k.conn.?, .reply);
    try t.expect((try k.hear(&got)).?.sent);

    k.choosing = true;
    k.chooseOn();
    m = try f.receiveOther();
    try t.expect(m.is(chooser, "OpenFile"));
    w = f.replyFrom(":1.4", &m, "o");
    w.string("/org/freedesktop/portal/desktop/request/1_9/t");
    f.send(&w);
    got = try fakes.nextOfKind(&k.conn.?, .reply);
    if (try k.hear(&got) == null and k.handle.len == 0) {
        got = try fakes.nextOfKind(&k.conn.?, .reply);
        _ = try k.hear(&got);
    }
    try t.expect(k.handle.len > 0);
    w = f.signal(":1.4", "/org/freedesktop/portal/desktop/request/1_9/t", request, "Response", "ua{sv}");
    w.uint32(0);
    const all = w.beginArray(8);
    w.entry("uris", "as", @as([]const []const u8, &.{ "file:///home/me/a%20b.png", "https://x/y.png", "file:///c.jpg" }));
    w.endArray(all);
    f.send(&w);
    got = try fakes.nextOfKind(&k.conn.?, .signal);
    while (!got.is(request, "Response")) got = try fakes.nextOfKind(&k.conn.?, .signal);
    try t.expectEqual(News.chosen, (try k.hear(&got)).?);
    try t.expectEqual(2, k.picked.items.len);
    try t.expectEqualStrings("/home/me/a b.png", k.picked.items[0].slice());
    try t.expectEqualStrings("/c.jpg", k.picked.items[1].slice());
    k.picked.clearAndFree(k.gpa);
    try t.expect(!k.choosing);
    try t.expectEqual(null, pathOf("https://x/y.png"));
    _ = env;
}

test "without anybody who answers it says so" {
    // No bus, and none of the programs.
    const env: sys.Environ = .{ .block = &[_:null]?[*:0]const u8{ "PATH=/nowhere", "DBUS_SESSION_BUS_ADDRESS=unix:path=/nowhere/bus" } };
    var k: Talk = .init(t.allocator);
    defer k.deinit();
    try t.expect(!k.send(env, 0));
    k.choose(env);
    try t.expectEqual(News.unable, k.step(env, 0, 1).?);
    try t.expectEqual(null, k.step(env, 0, 2));
}
