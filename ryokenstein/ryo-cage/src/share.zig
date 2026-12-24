//! Copy and paste. The app that copies says which kinds of data it has (a source). The app with the
//! keyboard is shown that list (an offer), asks for one kind and gives a pipe; the first app writes
//! into the pipe. What is copied never passes through us, and only the app in use can ask, and the panel.
//!
//! The panel remembers what was copied (`ext_data_control_v1`, a line nobody else is offered): it is
//! shown each copy, may ask for it at any time, and puts one of its own there when a person picks it, or
//! when the app that copied has ended. Of the marked text it hears nothing.
//!
//! The text marked last is a second, separate place (`primary_selection`): the middle button pastes
//! it, without copying first.
//!
//! Dragging things from one app to another comes later; until then each such drag is called off at
//! once.

const std = @import("std");
const zui = @import("zui");
const wl = zui.wl;
const p = wl.protocol;
const more = @import("more");
const sys = zui.os.sys;
const Allocator = std.mem.Allocator;
const Client = @import("client.zig").Client;
const Server = @import("server.zig").Server;

pub const Kind = enum { copied, marked };

/// Who has what a source promises, and how that is asked for.
pub const From = union(enum) {
    /// It ended, or took it back.
    nobody,
    /// An app, by its `wl_data_source` or the same for marked text.
    app: Object,
    /// The panel, by its `ext_data_control_source_v1`.
    panel: Object,
    /// Whoever doesn't speak Wayland.
    other: Other,

    pub const Object = struct { client: *Client, id: u32 };
    pub const Other = struct {
        data: *anyopaque,
        /// Write what is of this kind into the pipe. Takes the descriptor.
        ask: *const fn (data: *anyopaque, kind: []const u8, fd: sys.fd_t) void,
        /// Something else was copied since.
        cancel: *const fn (data: *anyopaque) void,
    };
};

/// What somebody has to give. It lives until its owner let go of it and no offer shows it.
pub const Source = struct {
    gpa: Allocator,
    from: From,
    kind: Kind,
    kinds: std.ArrayList([]u8) = .empty,
    /// It was on the clipboard once.
    used: bool = false,
    refs: usize = 1,

    /// The most kinds of data for one copy.
    const max_kinds = 256;

    pub fn create(gpa: Allocator, from: From, kind: Kind) Allocator.Error!*Source {
        const s = try gpa.create(Source);
        s.* = .{ .gpa = gpa, .from = from, .kind = kind };
        return s;
    }

    pub fn add(s: *Source, kind: []const u8) Allocator.Error!void {
        if (s.kinds.items.len == max_kinds or s.has(kind)) return;
        const copy = try s.gpa.dupe(u8, kind);
        errdefer s.gpa.free(copy);
        try s.kinds.append(s.gpa, copy);
    }

    pub fn has(s: *const Source, kind: []const u8) bool {
        for (s.kinds.items) |k| if (std.mem.eql(u8, k, kind)) return true;
        return false;
    }

    /// Asks its owner to write into the pipe. Takes the descriptor.
    pub fn ask(s: *Source, kind: []const u8, fd: sys.fd_t) void {
        if (!s.has(kind)) return sys.close(fd);
        switch (s.from) {
            .nobody => sys.close(fd),
            .app => |o| switch (s.kind) {
                inline else => |k| o.client.conn.send(Names(k).Source, o.id, .{ .send = .{ .mime_type = kind, .fd = @fromBackingInt(fd) } }),
            },
            .panel => |o| o.client.conn.send(more.ext_data_control_source_v1, o.id, .{ .send = .{ .mime_type = kind, .fd = @fromBackingInt(fd) } }),
            .other => |o| o.ask(o.data, kind, fd),
        }
    }

    pub fn cancel(s: *Source) void {
        switch (s.from) {
            .nobody => {},
            .app => |o| switch (s.kind) {
                inline else => |k| o.client.conn.send(Names(k).Source, o.id, .{ .cancelled = .{} }),
            },
            .panel => |o| o.client.conn.send(more.ext_data_control_source_v1, o.id, .{ .cancelled = .{} }),
            .other => |o| o.cancel(o.data),
        }
    }

    pub fn unref(s: *Source) void {
        s.refs -= 1;
        if (s.refs > 0) return;
        for (s.kinds.items) |k| s.gpa.free(k);
        s.kinds.deinit(s.gpa);
        s.gpa.destroy(s);
    }
};

/// The two do the same under different names.
fn Names(comptime kind: Kind) type {
    return switch (kind) {
        .copied => struct {
            const Source = p.wl_data_source;
            const Device = p.wl_data_device;
            const Offer = p.wl_data_offer;
        },
        .marked => struct {
            const Source = more.zwp_primary_selection_source_v1;
            const Device = more.zwp_primary_selection_device_v1;
            const Offer = more.zwp_primary_selection_offer_v1;
        },
    };
}
const Panel = struct {
    const Device = more.ext_data_control_device_v1;
    const Offer = more.ext_data_control_offer_v1;
};

pub const Clipboard = struct {
    kind: Kind = .copied,
    source: ?*Source = null,

    /// Null empties it. Whoever had it before hears that its copy isn't needed any more.
    pub fn set(b: *Clipboard, v: *Server, source: ?*Source) void {
        if (source == null and b.source != null and b.kind == .copied) if (v.shell) |*s| s.emptied();
        if (b.source) |old| {
            if (old != source) old.cancel();
            old.unref();
        }
        if (source) |s| {
            s.refs += 1;
            s.used = true;
        }
        b.source = source;
        b.changed(v);
    }

    /// The owner of this source took it back or ended.
    pub fn gone(b: *Clipboard, v: *Server, source: *Source) void {
        source.from = .nobody;
        if (b.source != source) return;
        b.source = null;
        source.unref();
        b.changed(v);
    }

    fn changed(b: *const Clipboard, v: *Server) void {
        if (v.focus.keyClient()) |c| b.tell(c);
        if (b.kind == .copied) for (v.clients.items) |c| for (c.watching.items) |id| b.tellPanel(c, id);
    }

    /// Shows an app what is there. It must have the keyboard, or get it right after this.
    pub fn tell(b: *const Clipboard, c: *Client) void {
        // What was copied is part of the desktop.
        if (c.server.lock.on) return;
        for (if (b.kind == .copied) c.data_devices.items else c.marked_devices.items) |id| b.tellDevice(c, id);
    }

    pub fn tellDevice(b: *const Clipboard, c: *Client, device: u32) void {
        switch (b.kind) {
            inline else => |k| b.tellAs(Names(k), c, device),
        }
    }

    pub fn tellPanel(b: *const Clipboard, c: *Client, device: u32) void {
        b.tellAs(Panel, c, device);
    }

    fn tellAs(b: *const Clipboard, comptime N: type, c: *Client, device: u32) void {
        const conn = &c.conn;
        if (conn.ended) return;
        const D = N.Device;
        const s = b.source orelse return conn.send(D, device, .{ .selection = .{ .id = 0 } });
        const version = (conn.get(device) orelse return).version;
        const offer = conn.create(&N.Offer.interface, version, .{ .source = s }) orelse return;
        s.refs += 1;
        conn.send(D, device, .{ .data_offer = if (D == Names(.marked).Device) .{ .offer = offer } else .{ .id = offer } });
        for (s.kinds.items) |name| conn.send(N.Offer, offer, .{ .offer = .{ .mime_type = name } });
        conn.send(D, device, .{ .selection = .{ .id = offer } });
    }
};
