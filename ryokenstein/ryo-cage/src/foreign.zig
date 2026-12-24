//! A window that is a dialog of another app's window (`xdg_foreign_unstable_v2`): the window in which a file is
//! chosen comes from a program of its own, but belongs to the browser that asked for it.
//!
//! An app gets a word for its window, nobody can guess it, and gives it to another app in its own way. That one
//! shows us the word and says which of its windows hangs on it.

const std = @import("std");
const zui = @import("zui");
const more = @import("more");
const sys = zui.os.sys;
const linux = std.os.linux;
const p = zui.wl.protocol;
const Allocator = std.mem.Allocator;
const Surface = @import("surface.zig").Surface;
const Client = @import("client.zig").Client;
const Server = @import("server.zig").Server;
const Window = @import("window.zig").Window;

/// A word that stands for a window.
pub const Lent = struct {
    server: *Server,
    /// Null once it is gone: then the word means nothing any more.
    surface: ?*Surface,
    word: [32]u8,
    takers: std.ArrayList(*Taken) = .empty,

    pub fn create(s: *Surface) Allocator.Error!*Lent {
        const v = s.client.server;
        const e = try v.gpa.create(Lent);
        errdefer v.gpa.destroy(e);
        var luck: [16]u8 = undefined;
        if (linux.getrandom(&luck, luck.len, 0) != luck.len) return error.OutOfMemory;
        e.* = .{ .server = v, .surface = s, .word = std.fmt.bytesToHex(luck, .lower) };
        try v.lent.append(v.gpa, e);
        return e;
    }

    pub fn destroy(e: *Lent) void {
        e.end();
        const v = e.server;
        _ = v.lent.swapRemove(std.mem.findScalar(*Lent, v.lent.items, e).?);
        e.takers.deinit(v.gpa);
        v.gpa.destroy(e);
    }

    /// Those who have it hear that it is over.
    pub fn end(e: *Lent) void {
        for (e.takers.items) |i| {
            i.leave(null);
            i.from = null;
            i.client.conn.send(more.zxdg_imported_v2, i.id, .{ .destroyed = .{} });
        }
        e.takers.clearRetainingCapacity();
        e.surface = null;
    }
};

/// What an app made of such a word.
pub const Taken = struct {
    client: *Client,
    id: u32,
    /// Null: the word meant nothing, or does no more.
    from: ?*Lent,

    pub fn create(c: *Client, id: u32, word: []const u8) Allocator.Error!*Taken {
        const v = c.server;
        const i = try v.gpa.create(Taken);
        errdefer v.gpa.destroy(i);
        i.* = .{ .client = c, .id = id, .from = null };
        for (v.lent.items) |e| if (e.surface != null and std.mem.eql(u8, &e.word, word)) {
            try e.takers.append(v.gpa, i);
            i.from = e;
            break;
        };
        return i;
    }

    pub fn destroy(i: *Taken) void {
        i.leave(null);
        if (i.from) |e| _ = e.takers.swapRemove(std.mem.findScalar(*Taken, e.takers.items, i).?);
        i.client.server.gpa.destroy(i);
    }

    /// From now on `w`, a window of the one who has the word, is a dialog of the window it stands for.
    pub fn hang(i: *Taken, w: *Window) void {
        const up = (i.from orelse return).surface.?.window orelse return;
        // Not in a circle.
        if (up.kind != .window or up.isUnder(w)) return;
        w.over = up;
        w.by = i;
        i.client.server.join(w);
        i.client.server.changed();
    }

    /// The windows that hang on it stand alone again: all, or those on `up`.
    pub fn leave(i: *Taken, up: ?*const Window) void {
        for (i.client.conn.objects.items) |o| {
            if (o.interface != &p.xdg_surface.interface or o.data != .surface) continue;
            const w = o.data.surface.window orelse continue;
            if (w.by != i or (up != null and w.over != up)) continue;
            w.over = null;
            w.by = null;
            i.client.server.changed();
        }
    }
};

/// A window ends, or its surface does: what hung on it stands alone.
pub fn leave(w: *const Window) void {
    for (w.surface.client.server.lent.items) |e| if (e.surface == w.surface) {
        for (e.takers.items) |i| i.leave(w);
    };
}
pub fn gone(s: *Surface) void {
    for (s.client.server.lent.items) |e| if (e.surface == s) e.end();
}
