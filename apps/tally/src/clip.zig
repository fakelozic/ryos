//! The clipboard, and things dragged in and out of the window: Wayland's data device.
//! Text and files. What the app offers stays here until another app takes over.

const std = @import("std");
const zui = @import("zui");
const wl = zui.wl;
const p = wl.protocol;
const sys = zui.os.sys;
const linux = std.os.linux;
const ms = std.time.ns_per_ms;

/// The kinds of data known here, the best first.
pub const Kind = enum {
    /// "copy" or "cut", then file addresses: GNOME, KDE and most file managers.
    files,
    /// File addresses alone: browsers and chat apps take these.
    uris,
    text,

    fn of(mime: []const u8) ?Kind {
        for (names, 0..) |list, i| for (list) |n| if (std.mem.eql(u8, n, mime)) return @fromBackingInt(@intCast(i));
        return null;
    }
};
const names = [_][]const []const u8{
    &.{"x-special/gnome-copied-files"},
    &.{"text/uri-list"},
    &.{ "text/plain;charset=utf-8", "UTF8_STRING", "text/plain", "TEXT", "STRING" },
};
const kinds = names.len;

/// What is offered, by kind; null where there is nothing of it.
pub const Data = [kinds]?[]const u8;

pub const Action = enum { none, copy, move };
const Acts = p.wl_data_device_manager.DndAction;

pub const Event = union(enum) {
    /// Something is dragged over the window, here.
    over: struct { x: f32, y: f32 },
    left,
    /// It was let go over the window: `read(.drag, ...)`, then `finish`.
    dropped,
    /// The drag begun with `drag` ended. `move`: the other side has the files, the originals can go.
    ended: Action,
};

const Offer = struct { id: u32 = 0, has: [kinds]u8 = @splat(0xff) };
const Source = struct { id: u32 = 0, data: Data = @splat(null), action: Action = .none, dropped: bool = false };

pub const Clip = struct {
    gpa: std.mem.Allocator,
    conn: *wl.Conn,
    manager: u32 = 0,
    device: u32 = 0,
    offers: [4]Offer = @splat(.{}),
    selection: u32 = 0,
    dragged: u32 = 0,
    drag_serial: u32 = 0,
    copied: Source = .{},
    dragging: Source = .{},

    pub fn init(gpa: std.mem.Allocator, conn: *wl.Conn, globals: *const wl.Globals, seat: u32) wl.Error!Clip {
        var c: Clip = .{ .gpa = gpa, .conn = conn };
        c.manager = try globals.bind(conn, p.wl_data_device_manager, 3) orelse 0;
        if (c.manager != 0 and seat != 0) c.device = try p.wl_data_device_manager.get_data_device(conn, c.manager, seat);
        return c;
    }

    pub fn deinit(c: *Clip) void {
        c.forget(&c.copied);
        c.forget(&c.dragging);
    }

    fn forget(c: *Clip, s: *Source) void {
        if (s.id != 0) p.wl_data_source.destroy(c.conn, s.id) catch {};
        for (s.data) |d| if (d) |b| c.gpa.free(b);
        s.* = .{};
    }

    fn offer(c: *Clip, id: u32) ?*Offer {
        if (id == 0) return null;
        for (&c.offers) |*o| if (o.id == id) return o;
        return null;
    }

    fn drop(c: *Clip, id: u32) wl.Error!void {
        const o = c.offer(id) orelse return;
        o.* = .{};
        try p.wl_data_offer.destroy(c.conn, id);
    }

    pub fn handle(c: *Clip, m: wl.Message) wl.Error!?Event {
        if (c.device == 0 or m.id == 0) return null;
        if (m.id == c.device) switch (try m.decode(p.wl_data_device)) {
            .data_offer => |e| {
                const free = for (&c.offers) |*o| {
                    if (o.id == 0) break o;
                } else &c.offers[0];
                if (free.id != 0) try c.drop(free.id);
                free.* = .{ .id = e.id };
            },
            .selection => |e| {
                if (c.selection != e.id) try c.drop(c.selection);
                c.selection = e.id;
            },
            .enter => |e| {
                c.dragged = e.id;
                c.drag_serial = e.serial;
                const o = c.offer(e.id) orelse return null;
                // Files only: text has nowhere to go here.
                const mime: ?[]const u8 = if (o.has[1] != 0xff) names[1][0] else if (o.has[0] != 0xff) names[0][0] else null;
                try p.wl_data_offer.accept(c.conn, e.id, e.serial, mime);
                if (mime == null) return null;
                if (c.conn.version(e.id) >= 3) try p.wl_data_offer.set_actions(c.conn, e.id, Acts.copy | Acts.move, if (c.dragging.id != 0) Acts.move else Acts.copy);
                return .{ .over = .{ .x = fixed(e.x), .y = fixed(e.y) } };
            },
            .motion => |e| return if (c.canDrop()) .{ .over = .{ .x = fixed(e.x), .y = fixed(e.y) } } else null,
            .leave => {
                try c.drop(c.dragged);
                c.dragged = 0;
                return .left;
            },
            .drop => return if (c.canDrop()) .dropped else null,
        };
        if (c.offer(m.id)) |o| switch (try m.decode(p.wl_data_offer)) {
            .offer => |e| if (Kind.of(e.mime_type)) |k| {
                const i = @backingInt(k);
                for (names[i], 0..) |n, at| if (std.mem.eql(u8, n, e.mime_type) and at < o.has[i]) {
                    o.has[i] = @intCast(at);
                };
            },
            else => {},
        };
        for ([_]*Source{ &c.copied, &c.dragging }) |s| if (s.id != 0 and m.id == s.id) switch (try m.decode(p.wl_data_source)) {
            .send => |e| {
                const fd: sys.fd_t = @backingInt(e.fd);
                defer sys.close(fd);
                if (Kind.of(e.mime_type)) |k| if (s.data[@backingInt(k)]) |bytes| give(fd, bytes);
            },
            .cancelled => {
                const was = s == &c.dragging;
                c.forget(s);
                if (was) return .{ .ended = .none };
            },
            .action => |e| s.action = if (e.dnd_action == Acts.move) .move else if (e.dnd_action == Acts.copy) .copy else .none,
            .dnd_drop_performed => s.dropped = true,
            .dnd_finished => {
                const did = s.action;
                c.forget(s);
                return .{ .ended = did };
            },
            else => {},
        };
        return null;
    }

    fn canDrop(c: *Clip) bool {
        const o = c.offer(c.dragged) orelse return false;
        return o.has[0] != 0xff or o.has[1] != 0xff;
    }

    fn make(c: *Clip, data: Data) !Source {
        var s: Source = .{};
        errdefer c.forget(&s);
        s.id = try p.wl_data_device_manager.create_data_source(c.conn, c.manager);
        for (data, &s.data, names) |from, *to, list| {
            const bytes = from orelse continue;
            to.* = try c.gpa.dupe(u8, bytes);
            for (list) |n| try p.wl_data_source.offer(c.conn, s.id, n);
        }
        return s;
    }

    /// Puts `data` on the clipboard. `serial`: the key or button press that asked for it.
    pub fn copy(c: *Clip, data: Data, serial: u32) !void {
        if (c.device == 0) return error.Unsupported;
        const s = try c.make(data);
        try p.wl_data_device.set_selection(c.conn, c.device, s.id, serial);
        c.forget(&c.copied);
        c.copied = s;
    }

    /// Empties it again, if what is on it is still ours.
    pub fn clear(c: *Clip, serial: u32) !void {
        if (c.copied.id == 0) return;
        try p.wl_data_device.set_selection(c.conn, c.device, 0, serial);
        c.forget(&c.copied);
    }

    /// Begins dragging `data` out of `surface`. `icon` is a surface to show at the pointer, or 0.
    pub fn drag(c: *Clip, data: Data, surface: u32, icon: u32, serial: u32) !void {
        if (c.device == 0) return error.Unsupported;
        c.forget(&c.dragging);
        c.dragging = try c.make(data);
        if (c.conn.version(c.dragging.id) >= 3) try p.wl_data_source.set_actions(c.conn, c.dragging.id, Acts.copy | Acts.move);
        try p.wl_data_device.start_drag(c.conn, c.device, c.dragging.id, surface, icon, serial);
    }

    pub const From = enum { clipboard, drag };

    /// Whether what is there has any of `kind`.
    pub fn has(c: *Clip, from: From, kind: Kind) bool {
        const own = if (from == .drag) &c.dragging else &c.copied;
        if (own.id != 0) return own.data[@backingInt(kind)] != null;
        const o = c.offer(if (from == .drag) c.dragged else c.selection) orelse return false;
        return o.has[@backingInt(kind)] != 0xff;
    }

    /// Reads it. The caller frees it. Waits for the other app, two seconds at most.
    pub fn read(c: *Clip, from: From, kind: Kind, most: usize) !?[]u8 {
        const i = @backingInt(kind);
        // Asking ourselves over the pipe would wait for ever.
        const own = if (from == .drag) &c.dragging else &c.copied;
        if (own.id != 0) return if (own.data[i]) |d| try c.gpa.dupe(u8, d) else null;
        const o = c.offer(if (from == .drag) c.dragged else c.selection) orelse return null;
        if (o.has[i] == 0xff) return null;
        var ends: [2]i32 = undefined;
        _ = try sys.check(linux.pipe2(&ends, .{ .CLOEXEC = true, .NONBLOCK = true }));
        defer sys.close(ends[0]);
        // The connection closes the writing end once it is sent.
        try p.wl_data_offer.receive(c.conn, o.id, names[i][o.has[i]], @fromBackingInt(ends[1]));
        try c.conn.flushBlocking();

        var out: std.ArrayList(u8) = .empty;
        errdefer out.deinit(c.gpa);
        const until = sys.monoNs() + 2000 * ms;
        while (true) {
            try out.ensureUnusedCapacity(c.gpa, 4096);
            const n = sys.read(ends[0], out.unusedCapacitySlice()) catch |err| switch (err) {
                error.WouldBlock => {
                    const now = sys.monoNs();
                    if (now >= until) return error.TimedOut;
                    var fds = [_]linux.pollfd{.{ .fd = ends[0], .events = linux.POLL.IN, .revents = 0 }};
                    try sys.poll(&fds, until - now);
                    continue;
                },
                else => return err,
            };
            if (n == 0) return try out.toOwnedSlice(c.gpa);
            out.items.len += n;
            if (out.items.len > most) return error.TooBig;
        }
    }

    /// The dropped things were taken.
    pub fn finish(c: *Clip, did: Action) !void {
        const id = c.dragged;
        c.dragged = 0;
        if (id == 0) return;
        if (did != .none and c.conn.version(id) >= 3) {
            const act = if (did == .move) Acts.move else Acts.copy;
            try p.wl_data_offer.set_actions(c.conn, id, act, act);
            try p.wl_data_offer.finish(c.conn, id);
        }
        try c.drop(id);
    }
};

fn fixed(v: wl.Fixed) f32 {
    return @floatCast(v.toFloat());
}

/// Writes it all, but doesn't wait long for an app that doesn't read.
fn give(fd: sys.fd_t, bytes: []const u8) void {
    sys.setNonblocking(fd, true) catch return;
    const until = sys.monoNs() + 2000 * ms;
    var rest = bytes;
    while (rest.len > 0) {
        const n = sys.write(fd, rest) catch |err| {
            const now = sys.monoNs();
            if (err != error.WouldBlock or now >= until) return;
            var fds = [_]linux.pollfd{.{ .fd = fd, .events = linux.POLL.OUT, .revents = 0 }};
            sys.poll(&fds, until - now) catch return;
            continue;
        };
        rest = rest[n..];
    }
}

test "every name leads to its kind" {
    try std.testing.expectEqual(Kind.text, Kind.of("UTF8_STRING").?);
    try std.testing.expectEqual(Kind.uris, Kind.of("text/uri-list").?);
    try std.testing.expectEqual(null, Kind.of("image/png"));
}
