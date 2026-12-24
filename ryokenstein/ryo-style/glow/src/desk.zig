//! The line to the window program: which windows there are, on which workspace, and which is in use.
//! Whatever is asked for here comes back as news; nothing is assumed.

const std = @import("std");
const zui = @import("zui");
const line = @import("desk").ryo_desk_v1;
const shot = @import("shot.zig");
const wl = zui.wl;

pub const Window = struct {
    number: u32,
    desk: u8,
    state: State,
    app: []const u8,
    title: []const u8,
    /// When it was last in use: a count that only grows.
    used: u64,
};

pub const Dock = struct { x: i32 = 0, width: u32 = 0, height: u32 = 0, reach: u32 = 0, keep: u32 = 0 };

pub const State = packed struct(u32) {
    active: bool = false,
    minimized: bool = false,
    maximized: bool = false,
    fullscreen: bool = false,
    dialog: bool = false,
    _: u27 = 0,
};

pub const News = union(enum) {
    /// Something is different.
    changed,
    key: struct { press: Press, down: bool },
    /// The mouse was pressed on something that isn't ours.
    elsewhere,
    /// An app emptied the clipboard itself.
    emptied,
    /// The computer slept: the clock and the network are not what they were.
    woke,
    /// How far the choosing of a picture of the screen is, and the picture.
    capture: shot.Told,
    captured: shot.Taken,
};

pub const Press = enum(u32) {
    launcher = line.Press.launcher,
    search = line.Press.search,
    clipboard = line.Press.clipboard,
    news = line.Press.news,
    louder = line.Press.louder,
    quieter = line.Press.quieter,
    mute = line.Press.mute,
    mute_mic = line.Press.mute_mic,
    settings = line.Press.settings,
    _,
};

pub const Desk = struct {
    gpa: std.mem.Allocator,
    /// Null in tests: nobody is asked.
    conn: ?*wl.Conn = null,
    id: u32 = 0,
    /// In the order they came.
    windows: std.ArrayList(Window) = .empty,
    count: u8 = 6,
    now: u8 = 0,
    bare: bool = false,
    clock: u64 = 0,
    /// What the window program was told of the dock, and what it says of it.
    dock: Dock = .{},
    dock_is: ?struct { covered: bool, near: bool } = null,
    /// What was asked for last, for the tests.
    asked: struct { what: enum { none, go, set_count, show_desktop, raise, minimize, close, leave, paste, paste_terminal, capture, pointer, take, keep_awake } = .none, value: u32 = 0, all: u32 = 0 } = .{},

    pub fn deinit(d: *Desk) void {
        for (d.windows.items) |*w| d.free(w);
        d.windows.deinit(d.gpa);
    }
    fn free(d: *Desk, w: *const Window) void {
        d.gpa.free(w.app);
        d.gpa.free(w.title);
    }

    pub fn handle(d: *Desk, m: wl.Message) !?News {
        if (d.id == 0 or m.id != d.id or !m.is(line)) return null;
        switch (try m.decode(line)) {
            .desks => |e| {
                d.count = @intCast(std.math.clamp(e.count, 1, 10));
                d.now = std.math.lossyCast(u8, e.current);
                d.bare = e.bare != 0;
            },
            .window => |e| try d.take(e.window, std.math.lossyCast(u8, e.desk), @bitCast(e.state), e.app, e.title),
            .gone => |e| d.drop(e.window),
            .done => return .changed,
            .key => |e| return .{ .key = .{ .press = @fromBackingInt(e.press), .down = e.down != 0 } },
            .elsewhere => return .elsewhere,
            .dock => |e| d.dock_is = .{ .covered = e.covered != 0, .near = e.near != 0 },
            .emptied => return .emptied,
            .woke => return .woke,
            .capture => |e| return .{ .capture = .{ .way = std.enums.fromInt(shot.Way, e.way) orelse .none, .ready = e.ready != 0, .busy = e.busy != 0, .pointer = e.pointer != 0 } },
            .captured => |e| return .{ .captured = .{ .fd = @backingInt(e.picture), .width = e.width, .height = e.height } },
        }
        return null;
    }

    pub fn take(d: *Desk, number: u32, desk: u8, state: State, app: []const u8, title: []const u8) !void {
        const w = for (d.windows.items) |*w| {
            if (w.number == number) break w;
        } else blk: {
            const w = try d.windows.addOne(d.gpa);
            w.* = .{ .number = number, .desk = 0, .state = .{}, .app = &.{}, .title = &.{}, .used = 0 };
            break :blk w;
        };
        if (!std.mem.eql(u8, w.app, app)) {
            const copy = try d.gpa.dupe(u8, app);
            d.gpa.free(w.app);
            w.app = copy;
        }
        if (!std.mem.eql(u8, w.title, title)) {
            const copy = try d.gpa.dupe(u8, title);
            d.gpa.free(w.title);
            w.title = copy;
        }
        w.desk = desk;
        w.state = state;
        d.clock += 1;
        if (state.active or w.used == 0) w.used = d.clock;
    }

    pub fn drop(d: *Desk, number: u32) void {
        for (d.windows.items, 0..) |*w, i| if (w.number == number) {
            d.free(w);
            _ = d.windows.orderedRemove(i);
            return;
        };
    }

    /// The window in use, if it is seen.
    pub fn active(d: *const Desk) ?*const Window {
        if (d.bare) return null;
        for (d.windows.items) |*w| if (w.state.active and !w.state.minimized and w.desk == d.now) return w;
        return null;
    }

    /// Whether a window fills the screen beside the panel, or all of it.
    pub fn full(d: *const Desk) bool {
        if (d.bare) return false;
        for (d.windows.items) |*w| if (w.desk == d.now and !w.state.minimized and (w.state.maximized or w.state.fullscreen)) return true;
        return false;
    }

    /// Whether a window lies over the panel.
    pub fn covered(d: *const Desk) bool {
        if (d.bare) return false;
        for (d.windows.items) |*w| if (w.desk == d.now and !w.state.minimized and w.state.fullscreen) return true;
        return false;
    }

    pub fn onDesk(d: *const Desk, desk: u8) bool {
        for (d.windows.items) |*w| if (w.desk == desk) return true;
        return false;
    }

    pub fn go(d: *Desk, desk: u8) void {
        d.asked = .{ .what = .go, .value = desk };
        if (d.conn) |c| line.go(c, d.id, desk) catch {};
    }
    pub fn setCount(d: *Desk, count: u8) void {
        d.asked = .{ .what = .set_count, .value = count };
        if (d.conn) |c| line.set_count(c, d.id, count) catch {};
    }
    pub fn showDesktop(d: *Desk, on: bool) void {
        d.asked = .{ .what = .show_desktop, .value = @intFromBool(on) };
        if (d.conn) |c| line.show_desktop(c, d.id, @intFromBool(on)) catch {};
    }
    pub fn raise(d: *Desk, number: u32) void {
        d.asked = .{ .what = .raise, .value = number };
        if (d.conn) |c| line.raise(c, d.id, number) catch {};
    }
    pub fn minimize(d: *Desk, number: u32) void {
        d.asked = .{ .what = .minimize, .value = number };
        if (d.conn) |c| line.minimize(c, d.id, number) catch {};
    }
    pub fn close(d: *Desk, number: u32) void {
        d.asked = .{ .what = .close, .value = number };
        if (d.conn) |c| line.close(c, d.id, number) catch {};
    }
    /// Has this window paste what is on the clipboard, as with Ctrl+V; a terminal wants Shift too.
    pub fn paste(d: *Desk, number: u32, terminal: bool) void {
        d.asked = .{ .what = if (terminal) .paste_terminal else .paste, .value = number };
        const c = d.conn orelse return;
        // An older window program can't.
        if (c.version(d.id) >= 2) line.paste(c, d.id, number, if (terminal) line.How.terminal else line.How.usual) catch {};
    }
    /// Freezes the screen for a picture of it, goes over to another way, or, with none, ends that.
    pub fn capture(d: *Desk, way: shot.Way) void {
        d.asked = .{ .what = .capture, .value = @backingInt(way) };
        if (d.captures()) |c| line.capture(c, d.id, @backingInt(way)) catch {};
    }
    pub fn capturePointer(d: *Desk, on: bool) void {
        d.asked = .{ .what = .pointer, .value = @intFromBool(on) };
        if (d.captures()) |c| line.capture_pointer(c, d.id, @intFromBool(on)) catch {};
    }
    /// What is chosen is taken.
    pub fn takePicture(d: *Desk) void {
        d.asked = .{ .what = .take };
        if (d.captures()) |c| line.take(c, d.id) catch {};
    }
    /// An older window program can't.
    fn captures(d: *const Desk) ?*wl.Conn {
        const c = d.conn orelse return null;
        return if (c.version(d.id) >= 3) c else null;
    }
    /// Where the dock stands (ryo-desk-v1.xml says what each number is). Sent when it is news.
    pub fn tellDock(d: *Desk, dock: Dock) void {
        if (std.meta.eql(d.dock, dock)) return;
        d.dock = dock;
        if (dock.width == 0) d.dock_is = null;
        if (d.docks()) |c| line.dock(c, d.id, dock.x, dock.width, dock.height, dock.reach, dock.keep) catch {};
    }
    fn docks(d: *const Desk) ?*wl.Conn {
        const c = d.conn orelse return null;
        return if (c.version(d.id) >= 5) c else null;
    }
    /// The mouse touched the lower edge, and is still near it.
    pub fn near(d: *const Desk) bool {
        return if (d.dock_is) |is| is.near else false;
    }
    /// No window lies on the dock's place. Until that is known, one may; an older window program never says.
    pub fn dockFree(d: *const Desk) bool {
        return if (d.dock_is) |is| !is.covered else d.docks() == null;
    }
    /// Nobody could call it back: then it can't hide.
    pub fn dockAlone(d: *const Desk) bool {
        return d.docks() == null and d.conn != null;
    }

    /// The screen stays on (1), or only the computer awake (2).
    pub fn keepAwake(d: *Desk, what: u32) void {
        d.asked = .{ .what = .keep_awake, .value = what, .all = d.asked.all | what };
        const c = d.conn orelse return;
        if (c.version(d.id) >= 4) line.keep_awake(c, d.id, what) catch {};
    }
    /// Ends the session.
    pub fn leave(d: *Desk) void {
        d.asked = .{ .what = .leave, .value = 0 };
        if (d.conn) |c| line.leave(c, d.id) catch {};
    }
};

test "windows come, change and go, and the one last in use is known" {
    const t = std.testing;
    var d: Desk = .{ .gpa = t.allocator };
    defer d.deinit();
    try d.take(5, 0, .{ .active = true }, "a", "one");
    try d.take(6, 0, .{}, "b", "two");
    try d.take(7, 1, .{ .maximized = true }, "a", "three");
    try t.expectEqual(5, d.active().?.number);
    try t.expect(!d.full() and d.onDesk(1) and !d.onDesk(2));
    const before = d.windows.items[1].used;
    try d.take(5, 0, .{}, "a", "one more");
    try d.take(6, 0, .{ .active = true }, "b", "two");
    try t.expect(d.windows.items[1].used > before and d.windows.items[1].used > d.windows.items[0].used);
    try t.expectEqualStrings("one more", d.windows.items[0].title);
    d.now = 1;
    try t.expect(d.full() and !d.covered() and d.active() == null);
    try d.take(8, 1, .{ .fullscreen = true }, "f", "film");
    try t.expect(d.full() and d.covered());
    d.drop(8);
    d.bare = true;
    try t.expect(!d.full());
    d.drop(6);
    d.drop(6);
    try t.expectEqual(2, d.windows.items.len);
}
