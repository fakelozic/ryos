//! Notifications: the shell is the session's notification server (org.freedesktop.Notifications,
//! spec 1.2) on the session bus. Apps' notifications pop up top right (prototype `.toast`) and
//! stay in a short history that the panel's bell opens.
//!
//! The bus connection is lull's (dbus/conn.zig): never blocks once connected, every message
//! bounded. Text from apps is shown, never run: markup tags are dropped, entities decoded.

const std = @import("std");
const sys = @import("sys.zig");
const wire = @import("dbus/wire.zig");
const Conn = @import("dbus/conn.zig").Conn;

const dbus_name = "org.freedesktop.DBus";
const dbus_path = "/org/freedesktop/DBus";
pub const name = "org.freedesktop.Notifications";
const path = "/org/freedesktop/Notifications";

/// How long a notification stays up when the app doesn't say.
pub const default_ms = 5000;
/// Kept for the bell's list.
pub const history_len = 24;
/// Shown at once, newest on top.
pub const max_toasts = 3;

pub const Urgency = enum(u8) { low = 0, normal = 1, critical = 2 };

pub const Note = struct {
    id: u32 = 0,
    app: [48]u8 = undefined,
    app_len: u8 = 0,
    summary: [160]u8 = undefined,
    summary_len: u8 = 0,
    body: [600]u8 = undefined,
    body_len: u16 = 0,
    urgency: Urgency = .normal,
    /// The app offered a "default" action (what a click does).
    has_default: bool = false,
    /// When it was sent (wall clock seconds), for "5 min ago".
    at: i64 = 0,
    /// Still popped up, and until when (monotonic ns; maxInt: until clicked).
    showing: bool = false,
    until: u64 = 0,

    pub fn appText(n: *const Note) []const u8 {
        return n.app[0..n.app_len];
    }
    pub fn summaryText(n: *const Note) []const u8 {
        return n.summary[0..n.summary_len];
    }
    pub fn bodyText(n: *const Note) []const u8 {
        return n.body[0..n.body_len];
    }
    /// The bold line: the summary, or the app's name when there is none.
    pub fn title(n: *const Note) []const u8 {
        return if (n.summary_len > 0) n.summaryText() else n.appText();
    }
};

/// Why a notification closed (spec: NotificationClosed reasons).
pub const Reason = enum(u32) { expired = 1, dismissed = 2, closed = 3 };

pub const Center = struct {
    conn: Conn = .{},
    online: bool = false,
    name_serial: u32 = 0,
    /// Newest last. `count` of them are valid.
    notes: [history_len]Note = undefined,
    count: usize = 0,
    next_id: u32 = 1,
    /// Notifications came since the bell was last opened.
    unread: bool = false,

    /// Connects and asks for the name. Without a bus there are no notifications, nothing else.
    pub fn open(c: *Center) void {
        c.conn.connect() catch return;
        const conn = &c.conn;
        _ = conn.call(dbus_name, dbus_path, dbus_name, "Hello", "", .{});
        // 4: don't queue. If another server has the name, ryos does without.
        c.name_serial = conn.call(dbus_name, dbus_path, dbus_name, "RequestName", "su", .{ name, @as(u32, 4) }) orelse 0;
        c.online = true;
    }

    pub fn close(c: *Center) void {
        if (c.online) c.conn.close();
        c.online = false;
    }

    pub fn fd(c: *const Center) sys.fd_t {
        return if (c.online) c.conn.fd else -1;
    }

    pub fn wantsWrite(c: *const Center) bool {
        return c.online and c.conn.wantsWrite();
    }

    /// Reads and answers what came. True if the notifications on screen changed.
    pub fn pump(c: *Center, now_mono: u64, now_wall: i64) bool {
        if (!c.online) return false;
        const conn = &c.conn;
        conn.flush() catch {};
        var changed = false;
        while (true) {
            _ = conn.fill() catch {
                c.close();
                return true;
            };
            var handled: usize = 0;
            while (handled < 32) : (handled += 1) {
                const m = (conn.next() catch {
                    c.close();
                    return true;
                }) orelse break;
                if (c.handle(&m, now_mono, now_wall)) changed = true;
            }
            if (handled < 32) break;
        }
        conn.flush() catch {};
        return changed;
    }

    fn handle(c: *Center, m: *const wire.Message, now_mono: u64, now_wall: i64) bool {
        const conn = &c.conn;
        if (m.kind == .reply and m.reply_serial == c.name_serial and c.name_serial != 0) {
            var r = m.body();
            const result = r.uint32() catch 0;
            // 1: primary owner. Anything else: another server runs; stay quiet.
            if (result != 1) {
                sayErr("ryos shell: another notification server has the name; ryos shows none\n");
                c.close();
            }
            return false;
        }
        if (m.kind != .call) return false;
        if (m.is("org.freedesktop.DBus.Peer", "Ping")) {
            conn.replyEmpty(m);
            return false;
        }
        if (!std.mem.eql(u8, m.path, path)) {
            conn.fail(m, "org.freedesktop.DBus.Error.UnknownObject", "No such object");
            return false;
        }
        if (m.is("org.freedesktop.DBus.Introspectable", "Introspect")) {
            var w = conn.reply(m, "s");
            w.string(introspection);
            _ = conn.send(&w);
            return false;
        }
        if (!std.mem.eql(u8, m.interface, name) and m.interface.len > 0) {
            conn.fail(m, "org.freedesktop.DBus.Error.UnknownInterface", "No such interface");
            return false;
        }
        if (std.mem.eql(u8, m.member, "GetCapabilities")) {
            var w = conn.reply(m, "as");
            const a = w.beginArray(4);
            w.string("body");
            w.string("actions");
            w.endArray(a);
            _ = conn.send(&w);
            return false;
        }
        if (std.mem.eql(u8, m.member, "GetServerInformation")) {
            var w = conn.reply(m, "ssss");
            w.string("ryos");
            w.string("ryos");
            w.string("0.0.1");
            w.string("1.2");
            _ = conn.send(&w);
            return false;
        }
        if (std.mem.eql(u8, m.member, "CloseNotification")) {
            if (!std.mem.eql(u8, m.signature, "u")) return c.badArgs(m);
            var r = m.body();
            const id = r.uint32() catch return c.badArgs(m);
            conn.replyEmpty(m);
            return c.dismiss(id, .closed);
        }
        if (std.mem.eql(u8, m.member, "Notify")) {
            if (!std.mem.eql(u8, m.signature, "susssasa{sv}i")) return c.badArgs(m);
            const id = c.notify(m, now_mono, now_wall) catch return c.badArgs(m);
            var w = conn.reply(m, "u");
            w.uint32(id);
            _ = conn.send(&w);
            return true;
        }
        conn.fail(m, "org.freedesktop.DBus.Error.UnknownMethod", "No such method");
        return false;
    }

    fn badArgs(c: *Center, m: *const wire.Message) bool {
        c.conn.fail(m, "org.freedesktop.DBus.Error.InvalidArgs", "Bad arguments");
        return false;
    }

    fn notify(c: *Center, m: *const wire.Message, now_mono: u64, now_wall: i64) wire.Error!u32 {
        var r = m.body();
        const app = try r.string();
        const replaces = try r.uint32();
        _ = try r.string(); // icon: not shown
        const summary = try r.string();
        const body = try r.string();
        var note: Note = .{ .at = now_wall };
        // Actions: pairs of key and label. Only "default" is used: what a click does.
        const actions_end = try r.arrayEnd(4);
        var key_turn = true;
        while (r.pos < actions_end) {
            const s = try r.string();
            if (key_turn and std.mem.eql(u8, s, "default")) note.has_default = true;
            key_turn = !key_turn;
        }
        // Hints: only urgency.
        const hints_end = try r.arrayEnd(8);
        while (r.pos < hints_end) {
            try r.alignTo(8);
            const key = try r.string();
            const sig = try r.variant();
            if (std.mem.eql(u8, key, "urgency") and std.mem.eql(u8, sig, "y")) {
                note.urgency = std.enums.fromInt(Urgency, try r.byte()) orelse .normal;
            } else try r.skip(sig);
        }
        const timeout = try r.int32();

        note.app_len = @intCast(clean(app, &note.app));
        note.summary_len = @intCast(clean(summary, &note.summary));
        note.body_len = @intCast(clean(body, &note.body));
        note.showing = true;
        const ms: u64 = if (timeout > 0) @intCast(timeout) else if (timeout == 0 or note.urgency == .critical) 0 else default_ms;
        note.until = if (ms == 0) std.math.maxInt(u64) else now_mono + ms * std.time.ns_per_ms;

        // Replacing one still in the list keeps its id and place.
        if (replaces != 0) {
            for (c.notes[0..c.count]) |*n| if (n.id == replaces) {
                note.id = replaces;
                n.* = note;
                c.unread = true;
                return replaces;
            };
        }
        note.id = c.next_id;
        c.next_id +%= 1;
        if (c.next_id == 0) c.next_id = 1;
        if (c.count == history_len) {
            std.mem.copyForwards(Note, c.notes[0 .. history_len - 1], c.notes[1..]);
            c.count -= 1;
        }
        c.notes[c.count] = note;
        c.count += 1;
        c.unread = true;
        return note.id;
    }

    /// Takes a notification off the screen (it stays in the history) and tells the app.
    pub fn dismiss(c: *Center, id: u32, reason: Reason) bool {
        for (c.notes[0..c.count]) |*n| if (n.id == id) {
            const was = n.showing;
            n.showing = false;
            c.closed(id, reason);
            return was;
        };
        return false;
    }

    /// A click: the app's default action if it has one, and the notification goes away.
    pub fn activate(c: *Center, id: u32) void {
        for (c.notes[0..c.count]) |*n| if (n.id == id) {
            if (n.has_default and c.online) {
                var w = c.conn.signal(path, name, "ActionInvoked", "us");
                w.uint32(id);
                w.string("default");
                _ = c.conn.send(&w);
                // Only once: the app may be gone later.
                n.has_default = false;
            }
            _ = c.dismiss(id, .dismissed);
            return;
        };
    }

    fn closed(c: *Center, id: u32, reason: Reason) void {
        if (!c.online) return;
        var w = c.conn.signal(path, name, "NotificationClosed", "uu");
        w.uint32(id);
        w.uint32(@intFromEnum(reason));
        _ = c.conn.send(&w);
    }

    /// Ends the pop-ups whose time is up. True if any did.
    pub fn expire(c: *Center, now_mono: u64) bool {
        var any = false;
        for (c.notes[0..c.count]) |*n| if (n.showing and now_mono >= n.until) {
            n.showing = false;
            c.closed(n.id, .expired);
            any = true;
        };
        return any;
    }

    /// The soonest pop-up end, for the poll timeout.
    pub fn nextExpiry(c: *const Center) ?u64 {
        var soonest: ?u64 = null;
        for (c.notes[0..c.count]) |*n| if (n.showing and n.until != std.math.maxInt(u64)) {
            soonest = if (soonest) |s| @min(s, n.until) else n.until;
        };
        return soonest;
    }

    /// The notifications popped up now, newest first.
    pub fn toasts(c: *const Center, out: *[max_toasts]*const Note) usize {
        var n: usize = 0;
        var i = c.count;
        while (i > 0 and n < max_toasts) {
            i -= 1;
            if (c.notes[i].showing) {
                out[n] = &c.notes[i];
                n += 1;
            }
        }
        return n;
    }

    pub fn clear(c: *Center) void {
        for (c.notes[0..c.count]) |*n| if (n.showing) c.closed(n.id, .dismissed);
        c.count = 0;
        c.unread = false;
    }

    /// Adds one from the shell itself (no app to tell).
    pub fn local(c: *Center, app: []const u8, summary: []const u8, body: []const u8, now_mono: u64, now_wall: i64) void {
        var note: Note = .{ .at = now_wall, .showing = true, .until = now_mono + default_ms * std.time.ns_per_ms };
        note.app_len = @intCast(clean(app, &note.app));
        note.summary_len = @intCast(clean(summary, &note.summary));
        note.body_len = @intCast(clean(body, &note.body));
        note.id = c.next_id;
        c.next_id +%= 1;
        if (c.next_id == 0) c.next_id = 1;
        if (c.count == history_len) {
            std.mem.copyForwards(Note, c.notes[0 .. history_len - 1], c.notes[1..]);
            c.count -= 1;
        }
        c.notes[c.count] = note;
        c.count += 1;
        c.unread = true;
    }
};

const introspection =
    \\<!DOCTYPE node PUBLIC "-//freedesktop//DTD D-BUS Object Introspection 1.0//EN" "http://www.freedesktop.org/standards/dbus/1.0/introspect.dtd">
    \\<node><interface name="org.freedesktop.Notifications">
    \\<method name="GetCapabilities"><arg type="as" direction="out"/></method>
    \\<method name="Notify"><arg type="s" direction="in"/><arg type="u" direction="in"/><arg type="s" direction="in"/><arg type="s" direction="in"/><arg type="s" direction="in"/><arg type="as" direction="in"/><arg type="a{sv}" direction="in"/><arg type="i" direction="in"/><arg type="u" direction="out"/></method>
    \\<method name="CloseNotification"><arg type="u" direction="in"/></method>
    \\<method name="GetServerInformation"><arg type="s" direction="out"/><arg type="s" direction="out"/><arg type="s" direction="out"/><arg type="s" direction="out"/></method>
    \\<signal name="NotificationClosed"><arg type="u"/><arg type="u"/></signal>
    \\<signal name="ActionInvoked"><arg type="u"/><arg type="s"/></signal>
    \\</interface></node>
;

/// Copies `text` for showing: markup tags dropped, the five entities decoded, line breaks and
/// tabs made spaces, runs of spaces one, cut to fit `out` on a character boundary.
pub fn clean(text: []const u8, out: []u8) usize {
    var n: usize = 0;
    var i: usize = 0;
    var space = true; // no leading space
    while (i < text.len) {
        var ch = text[i];
        var advance: usize = 1;
        if (ch == '<') {
            // A tag ("<b>", "</a>", "<a href=...>") goes; a lone "<" stays.
            if (std.mem.indexOfScalarPos(u8, text, i + 1, '>')) |end| {
                const inside = text[i + 1 .. end];
                if (inside.len > 0 and (std.ascii.isAlphabetic(inside[0]) or inside[0] == '/')) {
                    i = end + 1;
                    continue;
                }
            }
        } else if (ch == '&') {
            const entities = .{ .{ "&amp;", '&' }, .{ "&lt;", '<' }, .{ "&gt;", '>' }, .{ "&quot;", '"' }, .{ "&apos;", '\'' } };
            inline for (entities) |e| {
                if (std.mem.startsWith(u8, text[i..], e[0])) {
                    ch = e[1];
                    advance = e[0].len;
                }
            }
        }
        if (ch == '\n' or ch == '\r' or ch == '\t') ch = ' ';
        if (ch == ' ') {
            if (space) {
                i += advance;
                continue;
            }
            space = true;
        } else space = false;
        if (n == out.len) break;
        out[n] = ch;
        n += 1;
        i += advance;
    }
    // Never end inside a character, nor on a space.
    while (n > 0 and out[n - 1] & 0xc0 == 0x80) {
        var start = n - 1;
        while (start > 0 and out[start] & 0xc0 == 0x80) start -= 1;
        const want = std.unicode.utf8ByteSequenceLength(out[start]) catch 1;
        if (start + want <= n) break;
        n = start;
    }
    if (n > 0 and out[n - 1] >= 0xc0) n -= 1;
    while (n > 0 and out[n - 1] == ' ') n -= 1;
    return n;
}

fn sayErr(text: []const u8) void {
    sys.writeAll(2, text) catch {};
}

// ---- tests ----

fn notifyMessage(buf: []u8, replaces: u32, summary: []const u8, actions: []const []const u8, urgency: ?u8, expire: i32) wire.Message {
    var w: wire.Writer = .{ .buf = buf };
    wire.begin(&w, .call, 0, 7, .{ .path = path, .interface = name, .member = "Notify", .signature = "susssasa{sv}i" });
    w.string("tape");
    w.uint32(replaces);
    w.string("");
    w.string(summary);
    w.string("<b>Me at the zoo</b> finished &amp; ready.\nWatch it?");
    const a = w.beginArray(4);
    for (actions) |s| w.string(s);
    w.endArray(a);
    const h = w.beginArray(8);
    w.beginStruct();
    w.string("desktop-entry");
    w.variant("s");
    w.string("tape");
    if (urgency) |u| {
        w.beginStruct();
        w.string("urgency");
        w.variant("y");
        w.byte(u);
    }
    w.endArray(h);
    w.int32(expire);
    wire.finish(&w);
    return wire.parse(buf[0..w.len]) catch unreachable;
}

test "Notify is read whole: text cleaned, the default action and urgency seen" {
    var c: Center = .{};
    var buf: [2048]u8 align(8) = undefined;
    const m = notifyMessage(&buf, 0, "Downloaded", &.{ "default", "Open", "later", "Later" }, 2, -1);
    const id = try c.notify(&m, 1000, 50);
    try std.testing.expectEqual(@as(u32, 1), id);
    const n = &c.notes[0];
    try std.testing.expectEqualStrings("tape", n.appText());
    try std.testing.expectEqualStrings("Downloaded", n.title());
    try std.testing.expectEqualStrings("Me at the zoo finished & ready. Watch it?", n.bodyText());
    try std.testing.expect(n.has_default);
    try std.testing.expectEqual(Urgency.critical, n.urgency);
    // Critical stays until clicked.
    try std.testing.expectEqual(std.math.maxInt(u64), n.until);
    try std.testing.expect(c.unread);
}

test "replacing keeps the id, the history is bounded, expiry ends pop-ups" {
    var c: Center = .{};
    var buf: [2048]u8 align(8) = undefined;
    const first = try c.notify(&notifyMessage(&buf, 0, "One", &.{}, null, 1000), 0, 0);
    const again = try c.notify(&notifyMessage(&buf, first, "Two", &.{}, null, 1000), 0, 0);
    try std.testing.expectEqual(first, again);
    try std.testing.expectEqual(@as(usize, 1), c.count);
    try std.testing.expectEqualStrings("Two", c.notes[0].title());
    for (0..history_len + 5) |_| _ = try c.notify(&notifyMessage(&buf, 0, "Many", &.{}, null, -1), 0, 0);
    try std.testing.expectEqual(@as(usize, history_len), c.count);
    var shown: [max_toasts]*const Note = undefined;
    try std.testing.expectEqual(@as(usize, max_toasts), c.toasts(&shown));
    try std.testing.expect(c.expire(default_ms * std.time.ns_per_ms + 1));
    try std.testing.expectEqual(@as(usize, 0), c.toasts(&shown));
}

test "a Notify short of its arguments never reaches the list" {
    var buf: [256]u8 align(8) = undefined;
    var w: wire.Writer = .{ .buf = &buf };
    wire.begin(&w, .call, 0, 7, .{ .path = path, .interface = name, .member = "Notify", .signature = "susssasa{sv}i" });
    w.string("x");
    wire.finish(&w);
    // The reader refuses a body short of its signature before Notify sees it.
    try std.testing.expectError(error.BadMessage, wire.parse(buf[0..w.len]));
}

test "cleaning drops tags, keeps a lone <, and never cuts a character" {
    var out: [64]u8 = undefined;
    try std.testing.expectEqualStrings("a < b and c", out[0..clean("a < b <i>and</i>  c", &out)]);
    try std.testing.expectEqualStrings("link", out[0..clean("<a href=\"x\">link</a>", &out)]);
    var small: [5]u8 = undefined;
    // "ab€" is 5 bytes: fits exactly; "abc€" doesn't, so the euro goes whole.
    try std.testing.expectEqualStrings("ab€", small[0..clean("ab€", &small)]);
    try std.testing.expectEqualStrings("abc", small[0..clean("abc€", &small)]);
}
