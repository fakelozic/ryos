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
    /// The icon to show: the image-path hint, else app_icon. A theme icon name or a path
    /// ("file://" taken off).
    icon: [256]u8 = undefined,
    icon_len: u16 = 0,
    /// The desktop-entry hint: the sending app's .desktop id, for its Icon=.
    entry: [96]u8 = undefined,
    entry_len: u8 = 0,
    /// The image-data hint, kept in `Center.images` under this number (0: none). It comes
    /// before `icon`, as the spec orders them.
    image: u32 = 0,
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
    pub fn iconText(n: *const Note) []const u8 {
        return n.icon[0..n.icon_len];
    }
    pub fn entryText(n: *const Note) []const u8 {
        return n.entry[0..n.entry_len];
    }
    /// The bold line: the summary, or the app's name when there is none.
    pub fn title(n: *const Note) []const u8 {
        return if (n.summary_len > 0) n.summaryText() else n.appText();
    }
};

/// An image-data hint (spec: `(iiibiiay)`): 8-bit RGB or RGBA rows.
pub const Image = struct {
    serial: u32 = 0,
    width: u32 = 0,
    height: u32 = 0,
    stride: u32 = 0,
    alpha: bool = false,
    /// Owned (page allocator); `len` bytes of it are the image.
    buf: []u8 = &.{},
    len: usize = 0,

    pub fn data(img: *const Image) []const u8 {
        return img.buf[0..img.len];
    }
};

/// The biggest image-data kept, per side (it is drawn at icon size).
const max_image_side = 1024;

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
    /// Image-data hints of the notes in the list: one more slot than notes, so a new one
    /// always finds a free slot.
    images: [history_len + 1]Image = @splat(.{}),
    image_serial: u32 = 0,

    /// The image-data kept under `serial`.
    pub fn image(c: *const Center, serial: u32) ?*const Image {
        if (serial == 0) return null;
        for (&c.images) |*img| if (img.serial == serial) return img;
        return null;
    }

    /// Copies an image-data hint into a slot no note in the list uses. Returns its serial,
    /// 0 if it couldn't.
    fn keepImage(c: *Center, raw: Image, pixels: []const u8) u32 {
        const slot = for (&c.images) |*img| {
            var used = false;
            for (c.notes[0..c.count]) |*n| used = used or (img.serial != 0 and n.image == img.serial);
            if (!used) break img;
        } else return 0;
        if (slot.buf.len < pixels.len) {
            if (slot.buf.len > 0) std.heap.page_allocator.free(slot.buf);
            slot.buf = &.{};
            slot.buf = std.heap.page_allocator.alloc(u8, pixels.len) catch return 0;
        }
        @memcpy(slot.buf[0..pixels.len], pixels);
        c.image_serial +%= 1;
        if (c.image_serial == 0) c.image_serial = 1;
        slot.* = .{ .serial = c.image_serial, .width = raw.width, .height = raw.height, .stride = raw.stride, .alpha = raw.alpha, .buf = slot.buf, .len = pixels.len };
        return slot.serial;
    }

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
            w.string("icon-static");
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
        const app_icon = try r.string();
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
        // Hints: urgency, the images and the sender's desktop entry.
        var image_path: []const u8 = "";
        var image_raw: ?Image = null;
        var image_pixels: []const u8 = "";
        const hints_end = try r.arrayEnd(8);
        while (r.pos < hints_end) {
            try r.alignTo(8);
            const key = try r.string();
            const sig = try r.variant();
            if (std.mem.eql(u8, key, "urgency") and std.mem.eql(u8, sig, "y")) {
                note.urgency = std.enums.fromInt(Urgency, try r.byte()) orelse .normal;
            } else if (std.mem.eql(u8, sig, "s") and (std.mem.eql(u8, key, "image-path") or std.mem.eql(u8, key, "image_path"))) {
                image_path = try r.string();
            } else if (std.mem.eql(u8, sig, "s") and std.mem.eql(u8, key, "desktop-entry")) {
                const entry = try r.string();
                const n = @min(entry.len, note.entry.len);
                @memcpy(note.entry[0..n], entry[0..n]);
                note.entry_len = @intCast(n);
            } else if (std.mem.eql(u8, sig, "(iiibiiay)") and (std.mem.eql(u8, key, "image-data") or std.mem.eql(u8, key, "image_data") or std.mem.eql(u8, key, "icon_data"))) {
                try r.alignTo(8);
                const w = try r.int32();
                const h = try r.int32();
                const stride = try r.int32();
                const alpha = try r.boolean();
                const bits = try r.int32();
                const channels = try r.int32();
                const end = try r.arrayEnd(1);
                const pixels = r.data[r.pos..end];
                r.pos = end;
                const want: i32 = if (alpha) 4 else 3;
                if (w > 0 and h > 0 and w <= max_image_side and h <= max_image_side and bits == 8 and channels == want and
                    stride >= w * channels and @as(u64, @intCast(stride)) * @as(u64, @intCast(h - 1)) + @as(u64, @intCast(w * channels)) <= pixels.len)
                {
                    image_raw = .{ .width = @intCast(w), .height = @intCast(h), .stride = @intCast(stride), .alpha = alpha };
                    image_pixels = pixels;
                }
            } else try r.skip(sig);
        }
        // The spec's order: image-data, then image-path, then app_icon.
        const icon = iconName(if (image_path.len > 0) image_path else app_icon);
        if (icon.len <= note.icon.len) {
            @memcpy(note.icon[0..icon.len], icon);
            note.icon_len = @intCast(icon.len);
        }
        const timeout = try r.int32();

        note.app_len = @intCast(clean(app, &note.app));
        note.summary_len = @intCast(clean(summary, &note.summary));
        note.body_len = @intCast(clean(body, &note.body));
        note.showing = true;
        const ms: u64 = if (timeout > 0) @intCast(timeout) else if (timeout == 0 or note.urgency == .critical) 0 else default_ms;
        note.until = if (ms == 0) std.math.maxInt(u64) else now_mono + ms * std.time.ns_per_ms;

        if (image_raw) |raw| note.image = c.keepImage(raw, image_pixels);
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

/// An icon from a notification: a theme name or a path. A plain "file:///path" URI becomes
/// its path; other URIs (and file URIs with %-escapes) aren't loaded.
pub fn iconName(text: []const u8) []const u8 {
    if (std.mem.startsWith(u8, text, "file://")) {
        const p = text["file://".len..];
        // Only plain local paths; percent-escapes would need a copy, and real icon paths
        // rarely have them.
        if (p.len > 0 and p[0] == '/' and std.mem.findScalar(u8, p, '%') == null) return p;
        return "";
    }
    if (std.mem.findScalar(u8, text, ':') != null and !std.mem.startsWith(u8, text, "/")) return "";
    return text;
}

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

fn iconMessage(buf: []u8, app_icon: []const u8, image_path: ?[]const u8, image: ?struct { w: i32, h: i32, stride: i32, alpha: bool, bytes: []const u8 }) wire.Message {
    var w: wire.Writer = .{ .buf = buf };
    wire.begin(&w, .call, 0, 7, .{ .path = path, .interface = name, .member = "Notify", .signature = "susssasa{sv}i" });
    w.string("notify-send");
    w.uint32(0);
    w.string(app_icon);
    w.string("Hi");
    w.string("");
    const a = w.beginArray(4);
    w.endArray(a);
    const h = w.beginArray(8);
    if (image_path) |ip| {
        w.beginStruct();
        w.string("image-path");
        w.variant("s");
        w.string(ip);
    }
    if (image) |img| {
        w.beginStruct();
        w.string("image-data");
        w.variant("(iiibiiay)");
        w.beginStruct();
        w.int32(img.w);
        w.int32(img.h);
        w.int32(img.stride);
        w.boolean(img.alpha);
        w.int32(8);
        w.int32(if (img.alpha) 4 else 3);
        const bytes = w.beginArray(1);
        for (img.bytes) |b| w.byte(b);
        w.endArray(bytes);
    }
    w.endArray(h);
    w.int32(-1);
    wire.finish(&w);
    return wire.parse(buf[0..w.len]) catch unreachable;
}

test "icons: app_icon, image-path over it, file URIs, the desktop entry, image-data kept" {
    var c: Center = .{};
    var buf: [2048]u8 align(8) = undefined;
    _ = try c.notify(&iconMessage(&buf, "dialog-information", null, null), 0, 0);
    try std.testing.expectEqualStrings("dialog-information", c.notes[0].iconText());
    try std.testing.expectEqual(@as(u32, 0), c.notes[0].image);
    _ = try c.notify(&iconMessage(&buf, "dialog-information", "file:///usr/share/pixmaps/a.png", null), 0, 0);
    try std.testing.expectEqualStrings("/usr/share/pixmaps/a.png", c.notes[1].iconText());
    _ = try c.notify(&iconMessage(&buf, "https://example.com/x.png", null, null), 0, 0);
    try std.testing.expectEqualStrings("", c.notes[2].iconText());
    _ = try c.notify(&notifyMessage(&buf, 0, "x", &.{}, null, -1), 0, 0);
    try std.testing.expectEqualStrings("tape", c.notes[3].entryText());
    // A 2x1 RGB image with a padded stride: kept, with its numbers.
    const id = try c.notify(&iconMessage(&buf, "", null, .{ .w = 2, .h = 1, .stride = 8, .alpha = false, .bytes = &.{ 255, 0, 0, 0, 0, 255, 0, 0 } }), 0, 0);
    const n = &c.notes[4];
    try std.testing.expectEqual(id, n.id);
    const img = c.image(n.image).?;
    try std.testing.expectEqual(@as(u32, 2), img.width);
    try std.testing.expectEqual(@as(u32, 8), img.stride);
    try std.testing.expectEqualSlices(u8, &.{ 255, 0, 0, 0, 0, 255, 0, 0 }, img.data());
    // Too short for what it claims: dropped, the notification still shows.
    _ = try c.notify(&iconMessage(&buf, "", null, .{ .w = 4, .h = 4, .stride = 16, .alpha = true, .bytes = &.{ 1, 2, 3 } }), 0, 0);
    try std.testing.expectEqual(@as(u32, 0), c.notes[5].image);
    // Many images: slots are reused, never more than the list holds plus one.
    for (0..history_len * 2) |_| _ = try c.notify(&iconMessage(&buf, "", null, .{ .w = 1, .h = 1, .stride = 3, .alpha = false, .bytes = &.{ 1, 2, 3 } }), 0, 0);
    for (c.notes[0..c.count]) |*note| try std.testing.expect(c.image(note.image) != null);
    for (&c.images) |*im| if (im.buf.len > 0) std.heap.page_allocator.free(im.buf);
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
