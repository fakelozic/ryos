//! A file the person chooses, in the desktop's own window for that (xdg-desktop-portal). It waits for them, so it belongs on
//! a thread of its own.
//!
//! AFTER ZUI 0.5.0: `zui.run` has a window for files. Then this goes.

const std = @import("std");
const zui = @import("zui");
const Bus = @import("bus.zig").Bus;
const fs = @import("fs.zig");
const dbus = zui.dbus;
const sys = zui.os.sys;

const portal = "org.freedesktop.portal.Desktop";
const request = "org.freedesktop.portal.Request";

pub const Kind = struct {
    /// "Disk images", and what they look like: "*.iso".
    name: []const u8,
    globs: []const []const u8,
};
pub const Error = error{ GivenUp, NoWindow, OutOfMemory };

/// The path of one that is there, in `a`.
pub fn file(a: std.mem.Allocator, bus: *Bus, title: []const u8, yes: []const u8, kind: Kind) Error![:0]const u8 {
    const c = bus.open() catch return error.NoWindow;
    // Whatever name the question gets: only we hear of it.
    _ = dbus.bus.addMatch(c, .{ .sender = portal, .interface = request, .member = "Response" }) orelse return error.NoWindow;
    var serial: u32 = 0;
    var w = c.beginCall(portal, "/org/freedesktop/portal/desktop", "org.freedesktop.portal.FileChooser", "OpenFile", "ssa{sv}", &serial);
    w.string("");
    w.string(title);
    const options = w.beginArray(8);
    w.entry("accept_label", "s", yes);
    w.beginStruct();
    w.string("filters");
    w.variant("a(sa(us))");
    const filters = w.beginArray(8);
    w.beginStruct();
    w.string(kind.name);
    const globs = w.beginArray(8);
    for (kind.globs) |g| {
        w.beginStruct();
        w.uint32(0);
        w.string(g);
    }
    w.endArray(globs);
    w.endArray(filters);
    w.endArray(options);
    if (!c.send(&w)) return error.NoWindow;
    while (true) {
        while (c.next() catch return error.NoWindow) |m| {
            if (m.kind == .failure and m.reply_serial == serial) return error.NoWindow;
            if (m.kind == .signal and m.is(request, "Response")) return answer(a, &m);
        }
        if (if (bus.stop) |s| s.load(.acquire) else false) return error.GivenUp;
        c.flush() catch return error.NoWindow;
        var fds = [_]std.os.linux.pollfd{c.pollfd()};
        sys.poll(&fds, 200 * std.time.ns_per_ms) catch return error.NoWindow;
        if (fds[0].revents != 0) _ = c.fill() catch return error.NoWindow;
    }
}
fn answer(a: std.mem.Allocator, m: *const dbus.wire.Message) Error![:0]const u8 {
    var r = m.body();
    return (first(a, &r) catch null) orelse error.GivenUp;
}
fn first(a: std.mem.Allocator, r: *dbus.wire.Reader) !?[:0]const u8 {
    if (try r.uint32() != 0) return null;
    const end = try r.arrayEnd(8);
    while (r.pos < end) {
        try r.alignTo(8);
        const key = try r.string();
        const sig = try r.variant();
        if (!std.mem.eql(u8, key, "uris") or !std.mem.eql(u8, sig, "as")) {
            try r.skip(sig);
            continue;
        }
        const all = try r.arrayEnd(4);
        while (r.pos < all) {
            const rest = std.mem.cutPrefix(u8, try r.string(), "file://") orelse continue;
            if (!std.mem.startsWith(u8, rest, "/")) continue;
            const path = std.Uri.percentDecodeInPlace(try a.dupe(u8, rest));
            // A name with a zero in it names another file.
            if (std.mem.findScalar(u8, path, 0) != null) return null;
            return try a.dupeSentinel(u8, path, 0);
        }
    }
    return null;
}

test "what was chosen, and when nothing was" {
    const t = std.testing;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    for ([_]struct { u32, []const []const u8, ?[]const u8 }{
        .{ 0, &.{"file:///home/me/a%20b.iso"}, "/home/me/a b.iso" },
        .{ 0, &.{ "https://x/y.iso", "file:///c.iso" }, "/c.iso" },
        .{ 0, &.{}, null },
        .{ 0, &.{"file:///c%00.iso"}, null },
        .{ 1, &.{"file:///c.iso"}, null },
    }) |x| {
        var buf: [512]u8 align(8) = undefined;
        var w: dbus.wire.Writer = .{ .buf = &buf };
        w.uint32(x[0]);
        const all = w.beginArray(8);
        w.entry("choices", "s", "none");
        w.entry("uris", "as", x[1]);
        w.endArray(all);
        const m: dbus.wire.Message = .{ .kind = .signal, .flags = 0, .serial = 1, .signature = "ua{sv}", .data = buf[0..w.len], .body_start = 0 };
        if (x[2]) |want| try t.expectEqualStrings(want, try answer(arena.allocator(), &m)) else try t.expectError(error.GivenUp, answer(arena.allocator(), &m));
    }
}
