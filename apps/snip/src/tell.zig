//! The message that says what became of a picture, over the desktop's own way for messages (org.freedesktop.Notifications). The
//! desktop shows it as it shows those of any app, and says here what the person clicked in it.

const std = @import("std");
const zui = @import("zui");
const Small = @import("keep.zig").Small;
const dbus = zui.dbus;
const sys = zui.os.sys;
const eql = std.mem.eql;

const its = "org.freedesktop.Notifications";
const at = "/org/freedesktop/Notifications";

pub const What = struct {
    title: []const u8,
    body: []const u8,
    small: ?*const Small = null,
    /// It can be opened, drawn on, and shown in its folder.
    saved: bool = false,
    /// It needn't be read later: nothing went wrong.
    passing: bool = true,
};
pub const Click = enum { open, draw, folder };

pub const Tell = struct {
    gpa: std.mem.Allocator,
    buffers: dbus.conn.Buffers,
    conn: dbus.Conn,
    /// The number of the question, and the message's.
    asked: u32 = 0,
    id: u32 = 0,
    /// Nobody can click in it any more, or there never was one.
    gone: bool = false,
    clicked: ?Click = null,
    /// With it the new window comes to the front.
    token_buf: [256]u8 = undefined,
    token: []const u8 = "",

    /// Null: there is no memory, or nobody to tell.
    pub fn open(gpa: std.mem.Allocator, env: sys.Environ) ?Tell {
        // The small picture has to fit in.
        const buffers = dbus.conn.Buffers.alloc(gpa, .{ .in = 16 << 10, .out = 300 << 10, .scratch = 300 << 10 }) catch return null;
        var t: Tell = .{ .gpa = gpa, .buffers = buffers, .conn = .init(buffers) };
        t.conn.connectSession(env) catch {
            buffers.free(gpa);
            return null;
        };
        return t;
    }
    pub fn deinit(t: *Tell) void {
        t.conn.close();
        t.buffers.free(t.gpa);
    }

    pub fn say(t: *Tell, what: What) void {
        _ = dbus.bus.addMatch(&t.conn, .{ .sender = its, .interface = its, .path = at });
        var w = t.conn.beginCall(its, at, its, "Notify", "susssasa{sv}i", &t.asked);
        w.string("Screenshots");
        w.uint32(0);
        w.string("snip");
        w.string(what.title);
        w.string(what.body);
        const actions = w.beginArray(4);
        if (what.saved) for ([_][]const u8{ "default", "Open", "draw", "Draw", "folder", "Show in folder" }) |s| w.string(s);
        w.endArray(actions);
        const hints = w.beginArray(8);
        w.entry("desktop-entry", "s", @as([]const u8, "snip"));
        if (what.passing) w.entry("transient", "b", true);
        if (what.small) |s| {
            w.beginStruct();
            w.string("image-data");
            w.variant("(iiibiiay)");
            w.beginStruct();
            for ([_]u32{ s.width, s.height, s.width * 4 }) |v| w.int32(@intCast(v));
            w.boolean(true);
            w.int32(8);
            w.int32(4);
            const bytes = w.beginArray(1);
            w.raw(s.bytes());
            w.endArray(bytes);
        }
        w.endArray(hints);
        w.int32(-1);
        if (!t.conn.send(&w)) t.gone = true;
    }
    pub fn takeBack(t: *Tell) void {
        if (t.gone or t.id == 0) return;
        _ = t.conn.call(its, at, its, "CloseNotification", "u", .{t.id});
        t.gone = true;
    }

    /// The bus has something for us, or takes more.
    pub fn step(t: *Tell, revents: i16) void {
        if (revents == 0) return;
        t.conn.pump(revents) catch return t.lose();
        while (t.conn.next() catch return t.lose()) |m| {
            if (m.reply_serial == t.asked and t.asked != 0) {
                var r = m.body();
                if (m.kind == .reply) t.id = r.uint32() catch 0;
                if (t.id == 0) t.gone = true;
            } else if (m.kind == .signal and eql(u8, m.interface, its)) t.hear(&m) catch {};
        }
    }
    fn lose(t: *Tell) void {
        t.conn.close();
        t.gone = true;
    }
    fn hear(t: *Tell, m: *const dbus.Message) !void {
        var r = m.body();
        if (t.id == 0 or !std.mem.startsWith(u8, m.signature, "u") or try r.uint32() != t.id) return;
        if (eql(u8, m.member, "NotificationClosed")) t.gone = true;
        if (!eql(u8, m.signature, "us")) return;
        const s = try r.string();
        if (eql(u8, m.member, "ActivationToken") and s.len <= t.token_buf.len) {
            @memcpy(t.token_buf[0..s.len], s);
            t.token = t.token_buf[0..s.len];
        }
        if (eql(u8, m.member, "ActionInvoked")) {
            if (eql(u8, s, "default")) t.clicked = .open;
            if (eql(u8, s, "draw")) t.clicked = .draw;
            if (eql(u8, s, "folder")) t.clicked = .folder;
        }
    }
};
