//! Open windows, from zwlr_foreign_toplevel_manager_v1: each window's app id and whether it
//! has focus. The compositor creates one handle object per window and sends its details,
//! then `done`; changes come the same way, and `closed` when it goes.

const std = @import("std");
const wire = @import("wayland/wire.zig");
const p = wire.p;

pub const max_windows = 64;

pub const Window = struct {
    handle: u32,
    app_id: [96]u8 = undefined,
    app_id_len: usize = 0,
    activated: bool = false,
    /// Set by events, applied on `done`.
    pending_activated: bool = false,
    ready: bool = false,

    pub fn appId(w: *const Window) []const u8 {
        return w.app_id[0..w.app_id_len];
    }
};

pub const Windows = struct {
    list: [max_windows]Window = undefined,
    count: usize = 0,
    /// Order windows got focus, newest last: for picking which of an app's windows to raise.
    focus_serial: [max_windows]u32 = @splat(0),
    serial: u32 = 0,

    fn index(ws: *const Windows, id: u32) ?usize {
        for (ws.list[0..ws.count], 0..) |w, i| if (w.handle == id) return i;
        return null;
    }

    /// Handles a manager or handle event. True when what the panel shows changed.
    pub fn handle(ws: *Windows, c: *wire.Conn, m: wire.Message) wire.Error!bool {
        switch (m.interface) {
            .zwlr_foreign_toplevel_manager_v1 => switch (try m.decode(p.zwlr_foreign_toplevel_manager_v1)) {
                .toplevel => |e| {
                    try c.adopt(e.toplevel, .zwlr_foreign_toplevel_handle_v1);
                    if (ws.count == max_windows) {
                        try p.zwlr_foreign_toplevel_handle_v1.destroy(c, e.toplevel);
                        return false;
                    }
                    ws.list[ws.count] = .{ .handle = e.toplevel };
                    ws.focus_serial[ws.count] = 0;
                    ws.count += 1;
                },
                .finished => {},
            },
            .zwlr_foreign_toplevel_handle_v1 => {
                const i = ws.index(m.id) orelse return false;
                const w = &ws.list[i];
                switch (try m.decode(p.zwlr_foreign_toplevel_handle_v1)) {
                    .app_id => |e| {
                        const n = @min(e.app_id.len, w.app_id.len);
                        @memcpy(w.app_id[0..n], e.app_id[0..n]);
                        w.app_id_len = n;
                    },
                    .state => |e| {
                        w.pending_activated = false;
                        var k: usize = 0;
                        while (k + 4 <= e.state.bytes.len) : (k += 4) {
                            const s = std.mem.readInt(u32, e.state.bytes[k..][0..4], .little);
                            if (s == p.zwlr_foreign_toplevel_handle_v1.State.activated) w.pending_activated = true;
                        }
                    },
                    .done => {
                        const was = w.activated;
                        w.activated = w.pending_activated;
                        if (w.activated and !was) {
                            ws.serial += 1;
                            ws.focus_serial[i] = ws.serial;
                        }
                        w.ready = true;
                        return true;
                    },
                    .closed => {
                        try p.zwlr_foreign_toplevel_handle_v1.destroy(c, w.handle);
                        ws.count -= 1;
                        ws.list[i] = ws.list[ws.count];
                        ws.focus_serial[i] = ws.focus_serial[ws.count];
                        return true;
                    },
                    else => {},
                }
            },
            else => {},
        }
        return false;
    }
};
