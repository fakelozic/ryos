//! The line to the panel (`ryo_desk_v1`): it hears of every window and workspace, and may move them.
//! Only the program that ryo-cage started for that has it, over a socket of its own.
//!
//! Nobody tells the panel anything while things change. At the end of a turn `tell` compares what is
//! with what it heard last, so a window that changed five times is told once.

const std = @import("std");
const zui = @import("zui");
const D = @import("more").ryo_desk_v1;
const Allocator = std.mem.Allocator;
const Client = @import("client.zig").Client;
const Request = @import("wire.zig").Request;
const op = @import("wire.zig").op;
const Window = @import("window.zig").Window;
const Server = @import("server.zig").Server;
const Rect = @import("region.zig").Rect;
const server_mod = @import("server.zig");
const capture_mod = @import("capture.zig");

/// The keys for the panel.
pub const Press = enum(u32) {
    launcher = D.Press.launcher,
    search = D.Press.search,
    clipboard = D.Press.clipboard,
    news = D.Press.news,
    louder = D.Press.louder,
    quieter = D.Press.quieter,
    mute = D.Press.mute,
    mute_mic = D.Press.mute_mic,
    settings = D.Press.settings,
};

/// What the panel knows of a window.
pub const Told = struct { desk: u8, state: u32, app: u64, title: u64 };

/// Longer names are cut: a message has only so much room, and a panel even less.
const longest = .{ .app = 256, .title = 512 };

/// The panel's dock at the lower edge of the screen, as it told us. In units.
pub const Dock = struct {
    x: i32 = 0,
    width: i32 = 0,
    height: i32 = 0,
    reach: i32 = 0,
    keep: i32 = 0,
    near: bool = false,
    told: ?Is = null,

    const Is = struct { covered: bool, near: bool };
    /// The mouse calls it with the lowest units of the screen.
    const edge = 4;

    fn is(k: *Dock, v: *const Server) Is {
        const screen = v.screen.logical();
        const place: Rect = .{ .x0 = k.x, .y0 = screen.y1 -| k.height, .x1 = k.x +| k.width, .y1 = screen.y1 };
        // A film lies above the dock: nobody calls it there.
        if (v.lock.on or v.topAt() < v.windows.items.len) k.near = false else if (v.focus.button_count == 0) {
            const y = v.pointerUnits()[1];
            k.near = y >= @as(f64, @floatFromInt(screen.y1 -| if (k.near) @max(edge, k.reach) else edge));
        }
        const covered = for (v.windows.items) |w| {
            if (v.visible(w) and !w.place().intersect(place).empty()) break true;
        } else false;
        return .{ .covered = covered, .near = k.near };
    }
};

pub const Shell = struct {
    client: *Client,
    id: u32,
    desks: ?struct { count: u8, current: u8, bare: bool } = null,
    /// Something was said that no `done` has ended yet.
    said: bool = false,
    capture: ?capture_mod.Told = null,
    /// What it puts on the clipboard next may only fill an empty one.
    filling: bool = false,
    dock: Dock = .{},

    /// The panel is there, and knows nothing.
    pub fn begin(c: *Client, id: u32) void {
        const v = c.server;
        if (v.shell != null) return c.conn.fail(id, D.Error.taken, "there is a panel already", .{});
        v.shell = .{ .client = c, .id = id };
        for (v.windows.items) |w| w.told = null;
    }

    pub fn onDesk(c: *Client, r: *Request) Allocator.Error!void {
        const v = c.server;
        switch (r.opcode) {
            op(D, "destroy") => v.shell = null,
            op(D, "set_count") => {
                if (r.uint(0) < 1 or r.uint(0) > server_mod.most_desks) return c.conn.fail(r.id, D.Error.bad_value, "{d} workspaces", .{r.uint(0)});
                v.setDesks(@intCast(r.uint(0)));
            },
            op(D, "go") => v.goTo(std.math.lossyCast(u8, r.uint(0))),
            op(D, "show_desktop") => if ((r.uint(0) != 0) != v.bare) v.act(.bare),
            op(D, "raise") => if (find(v, r.uint(0))) |w| v.raise(w),
            op(D, "minimize") => if (find(v, r.uint(0))) |w| v.minimize(w),
            op(D, "close") => if (find(v, r.uint(0))) |w| v.close(w),
            op(D, "move_to") => if (find(v, r.uint(0))) |w| v.sendTo(w, std.math.lossyCast(u8, r.uint(1))),
            // Not from a locked screen: what comes after it may be open.
            op(D, "leave") => if (!v.lock.on) {
                v.leaving = true;
            },
            op(D, "paste") => if (find(v, r.uint(0))) |w| v.focus.pasteInto(v, w, r.uint(1) == D.How.terminal),
            op(D, "capture") => {
                const way = std.enums.fromInt(capture_mod.Way, r.uint(0)) orelse return c.conn.fail(r.id, D.Error.bad_value, "way {d}", .{r.uint(0)});
                _ = v.capture.begin(v, way, false);
            },
            op(D, "capture_pointer") => v.capture.setPointer(v, r.uint(0) != 0),
            op(D, "take") => v.capture.take(v),
            op(D, "keep_awake") => {
                v.rest.kept = .{ .screen = r.uint(0) & D.Awake.screen != 0, .computer = r.uint(0) & D.Awake.computer != 0 };
                // Even if it is taken back in the same breath: somebody was there just now.
                if (v.rest.kept.screen) v.rest.quiet = 0;
                if (v.rest.kept.screen or v.rest.kept.computer) v.rest.calm = 0;
            },
            op(D, "dock") => if (v.shell) |*s| {
                const most = 1 << 20;
                s.dock = .{
                    .x = std.math.clamp(r.int(0), -most, most),
                    .width = @intCast(@min(r.uint(1), most)),
                    .height = @intCast(@min(r.uint(2), most)),
                    .reach = @intCast(@min(r.uint(3), most)),
                    .keep = @intCast(@min(r.uint(4), most)),
                    .near = s.dock.near,
                };
            },
            op(D, "filling") => if (v.shell) |*s| {
                s.filling = true;
            },
            else => {},
        }
    }

    fn find(v: *Server, number: u32) ?*Window {
        for (v.windows.items) |w| if (w.number == number) return w;
        return null;
    }

    fn say(s: *Shell, event: D.Event) void {
        s.client.conn.send(D, s.id, event);
        s.said = true;
    }

    /// The end of a turn.
    pub fn tell(s: *Shell, v: *Server) void {
        const now: @TypeOf(s.desks.?) = .{ .count = v.desks, .current = v.desk, .bare = v.bare };
        if (!std.meta.eql(s.desks, now)) {
            s.desks = now;
            s.say(.{ .desks = .{ .count = now.count, .current = now.current, .bare = @intFromBool(now.bare) } });
        }
        const capture = v.capture.state();
        if (s.captures() and !std.meta.eql(s.capture, capture)) {
            s.capture = capture;
            s.client.conn.send(D, s.id, .{ .capture = .{ .way = @backingInt(capture.way), .ready = @intFromBool(capture.ready), .busy = @intFromBool(capture.busy), .pointer = @intFromBool(capture.pointer) } });
        }
        for (v.windows.items) |w| {
            // A dialog belongs to the app of its window, whichever program shows it.
            const app = w.root().app_id;
            const is: Told = .{ .desk = w.desk, .state = stateOf(v, w), .app = std.hash.Wyhash.hash(0, app), .title = std.hash.Wyhash.hash(0, w.title) };
            if (w.told) |old| if (std.meta.eql(old, is)) continue;
            w.told = is;
            s.say(.{ .window = .{ .window = w.number, .desk = is.desk, .state = is.state, .app = cut(app, longest.app), .title = cut(w.title, longest.title) } });
        }
        if (s.dock.width > 0) {
            const is = s.dock.is(v);
            if (!std.meta.eql(s.dock.told, is)) {
                s.dock.told = is;
                s.say(.{ .dock = .{ .covered = @intFromBool(is.covered), .near = @intFromBool(is.near) } });
            }
        }
        if (s.said) s.say(.{ .done = .{} });
        s.said = false;
    }

    /// A window went. Said at once: its number is all that is left of it.
    pub fn gone(s: *Shell, w: *Window) void {
        if (w.told == null) return;
        w.told = null;
        s.say(.{ .gone = .{ .window = w.number } });
    }

    pub fn key(s: *Shell, which: Press, down: bool) void {
        if (!down and which != .louder and which != .quieter) return;
        s.client.conn.send(D, s.id, .{ .key = .{ .press = @backingInt(which), .down = @intFromBool(down) } });
    }

    /// Whether it knows what to do with a picture of the screen.
    pub fn captures(s: *const Shell) bool {
        return (s.client.conn.get(s.id) orelse return false).version >= 3;
    }

    /// Takes the descriptor.
    pub fn captured(s: *Shell, fd: zui.os.sys.fd_t, width: u32, height: u32, way: capture_mod.Way) void {
        s.client.conn.send(D, s.id, .{ .captured = .{ .picture = @fromBackingInt(fd), .width = width, .height = height, .way = @backingInt(way) } });
    }

    /// The computer slept, or nearly.
    pub fn woke(s: *Shell) void {
        if ((s.client.conn.get(s.id) orelse return).version >= 4) s.client.conn.send(D, s.id, .{ .woke = .{} });
    }

    /// An app wants nothing to be on the clipboard.
    pub fn emptied(s: *Shell) void {
        s.client.conn.send(D, s.id, .{ .emptied = .{} });
    }

    /// The mouse was pressed on something of this app, or on nothing.
    pub fn pressed(s: *Shell, on: ?*Client) void {
        if (on != s.client) s.client.conn.send(D, s.id, .{ .elsewhere = .{} });
    }

    fn stateOf(v: *const Server, w: *const Window) u32 {
        const S = D.State;
        var bits: u32 = 0;
        if (v.in_use == w) bits |= S.active;
        if (w.minimized) bits |= S.minimized;
        if (w.want.maximized) bits |= S.maximized;
        if (w.want.fullscreen) bits |= S.fullscreen;
        if (w.over) |up| if (up.shown) {
            bits |= S.dialog;
        };
        // It doesn't want to be listed either.
        if (w.xwin) |x| if (x.skips) {
            bits |= S.dialog;
        };
        return bits;
    }

    /// The beginning of a text, with whole letters.
    fn cut(text: []const u8, most: usize) []const u8 {
        if (text.len <= most) return text;
        var end = most;
        while (end > 0 and text[end] & 0xc0 == 0x80) end -= 1;
        return text[0..end];
    }
};

test "a long name is cut between letters" {
    const t = std.testing;
    try t.expectEqualStrings("abc", Shell.cut("abc", 3));
    try t.expectEqualStrings("ab", Shell.cut("ab\u{20ac}", 4));
    try t.expectEqualStrings("ab\u{20ac}", Shell.cut("ab\u{20ac}d", 5));
}
