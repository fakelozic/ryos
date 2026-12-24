//! The windows of older apps, which speak X11.
//!
//! Xwayland is an X11 server that shows its windows through us, as an app of ours. We are the other half
//! of it as well: its window manager. So there are two lines to the same program. On the Wayland one come
//! the pictures (`client.zig`, like those of any app), on the X11 one what the windows are and want, and
//! this file joins the two: an `XWin` is what X11 knows of a window, and once it is on the screen it has
//! a `Window` like all others, which moves, snaps and wears a title bar without knowing where it is from.
//!
//! X11 counts in the screen's pixels, whatever the scale: its apps make themselves larger (we say by how
//! much, `tellScale`), and are sharp. Everything else here counts in units.
//!
//! The order of the two lines matters: before a picture counts, everything X11 said before it was read
//! (`Client.work`). Sizes and pictures come together like this: we freeze the window's pictures, tell the
//! app its new size, and let go when it says that it has drawn that (`Sync`).
//!
//! An app may write anything into the messages and properties read here, and to any window. Nothing it
//! says may be believed to be whole, short or true.

const std = @import("std");
const zui = @import("zui");
const sys = zui.os.sys;
const Allocator = std.mem.Allocator;
const x11 = @import("x11.zig");
const op = x11.op;
const ev = x11.ev;
const mask = x11.mask;
const two = x11.two;
const Bytes = x11.Bytes;
const Property = x11.Property;
const Rect = @import("region.zig").Rect;
const Server = @import("server.zig").Server;
const Client = @import("client.zig").Client;
const Surface = @import("surface.zig").Surface;
const window_mod = @import("window.zig");
const Window = window_mod.Window;
const Goal = window_mod.Goal;
const Want = window_mod.Want;
const paint = @import("paint.zig");
const toPixels = paint.toPixels;
const arrange = @import("arrange.zig");
const Edges = arrange.Edges;
const Share = @import("x11_share.zig").Share;

/// The names we use. Those that X11 has from the start are in `x11.atom`.
pub const Name = enum {
    WM_S0,
    WM_PROTOCOLS,
    WM_DELETE_WINDOW,
    WM_TAKE_FOCUS,
    WM_STATE,
    WM_CHANGE_STATE,
    UTF8_STRING,
    _MOTIF_WM_HINTS,
    _GTK_FRAME_EXTENTS,
    _NET_SUPPORTED,
    _NET_SUPPORTING_WM_CHECK,
    _NET_ACTIVE_WINDOW,
    _NET_CLIENT_LIST,
    _NET_CLIENT_LIST_STACKING,
    _NET_CURRENT_DESKTOP,
    _NET_NUMBER_OF_DESKTOPS,
    _NET_DESKTOP_GEOMETRY,
    _NET_DESKTOP_VIEWPORT,
    _NET_WORKAREA,
    _NET_CLOSE_WINDOW,
    _NET_FRAME_EXTENTS,
    _NET_REQUEST_FRAME_EXTENTS,
    _NET_STARTUP_ID,
    _NET_WM_NAME,
    _NET_WM_DESKTOP,
    _NET_WM_MOVERESIZE,
    _NET_WM_USER_TIME,
    _NET_WM_WINDOW_OPACITY,
    _NET_WM_CM_S0,
    _NET_WM_SYNC_REQUEST,
    _NET_WM_SYNC_REQUEST_COUNTER,
    _NET_WM_STATE,
    _NET_WM_STATE_MODAL,
    _NET_WM_STATE_MAXIMIZED_VERT,
    _NET_WM_STATE_MAXIMIZED_HORZ,
    _NET_WM_STATE_FULLSCREEN,
    _NET_WM_STATE_HIDDEN,
    _NET_WM_STATE_FOCUSED,
    _NET_WM_STATE_SKIP_TASKBAR,
    _NET_WM_STATE_SKIP_PAGER,
    _NET_WM_WINDOW_TYPE,
    _NET_WM_WINDOW_TYPE_NORMAL,
    _NET_WM_WINDOW_TYPE_DIALOG,
    _NET_WM_WINDOW_TYPE_UTILITY,
    _NET_WM_WINDOW_TYPE_TOOLBAR,
    _NET_WM_WINDOW_TYPE_SPLASH,
    _NET_WM_WINDOW_TYPE_DESKTOP,
    _NET_WM_WINDOW_TYPE_DOCK,
    _NET_WM_WINDOW_TYPE_MENU,
    _NET_WM_WINDOW_TYPE_DROPDOWN_MENU,
    _NET_WM_WINDOW_TYPE_POPUP_MENU,
    _NET_WM_WINDOW_TYPE_TOOLTIP,
    _NET_WM_WINDOW_TYPE_NOTIFICATION,
    _NET_WM_WINDOW_TYPE_COMBO,
    _NET_WM_WINDOW_TYPE_DND,
    _KDE_NET_WM_WINDOW_TYPE_OVERRIDE,
    WL_SURFACE_SERIAL,
    _XWAYLAND_ALLOW_COMMITS,
    _XWAYLAND_RANDR_EMU_MONITOR_RECTS,
    _XSETTINGS_S0,
    _XSETTINGS_SETTINGS,
    CLIPBOARD,
    TARGETS,
    MULTIPLE,
    TIMESTAMP,
    TEXT,
    INCR,
    /// Where apps put what they give us.
    _RYO_CAGE_COPIED,
    _RYO_CAGE_MARKED,

    /// What we can do, for apps that ask.
    const supported = [_]Name{
        ._NET_SUPPORTED,                   ._NET_SUPPORTING_WM_CHECK,          ._NET_ACTIVE_WINDOW,
        ._NET_CLIENT_LIST,                 ._NET_CLIENT_LIST_STACKING,         ._NET_CURRENT_DESKTOP,
        ._NET_NUMBER_OF_DESKTOPS,          ._NET_DESKTOP_GEOMETRY,             ._NET_DESKTOP_VIEWPORT,
        ._NET_WORKAREA,                    ._NET_CLOSE_WINDOW,                 ._NET_FRAME_EXTENTS,
        ._NET_REQUEST_FRAME_EXTENTS,       ._NET_WM_NAME,                      ._NET_WM_DESKTOP,
        ._NET_WM_MOVERESIZE,               ._NET_WM_SYNC_REQUEST,              ._NET_WM_STATE,
        ._NET_WM_STATE_MODAL,              ._NET_WM_STATE_MAXIMIZED_VERT,      ._NET_WM_STATE_MAXIMIZED_HORZ,
        ._NET_WM_STATE_FULLSCREEN,         ._NET_WM_STATE_HIDDEN,              ._NET_WM_STATE_FOCUSED,
        ._NET_WM_STATE_SKIP_TASKBAR,       ._NET_WM_STATE_SKIP_PAGER,          ._NET_WM_WINDOW_TYPE,
        ._NET_WM_WINDOW_TYPE_NORMAL,       ._NET_WM_WINDOW_TYPE_DIALOG,        ._NET_WM_WINDOW_TYPE_UTILITY,
        ._NET_WM_WINDOW_TYPE_TOOLBAR,      ._NET_WM_WINDOW_TYPE_SPLASH,        ._NET_WM_WINDOW_TYPE_MENU,
        ._NET_WM_WINDOW_TYPE_POPUP_MENU,   ._NET_WM_WINDOW_TYPE_DROPDOWN_MENU, ._NET_WM_WINDOW_TYPE_TOOLTIP,
        ._NET_WM_WINDOW_TYPE_COMBO,        ._NET_WM_WINDOW_TYPE_DND,           ._GTK_FRAME_EXTENTS,
        ._NET_WM_WINDOW_TYPE_NOTIFICATION, ._NET_WM_USER_TIME,                 ._NET_STARTUP_ID,
    };
};

/// Properties of a window that say something to us.
const Prop = enum {
    class,
    name,
    long_name,
    limits,
    hints,
    over,
    protocols,
    motif,
    state,
    kind,
    ticket,
    extents,
    counter,
    screen,
    user_time,
    opacity,

    const count = @typeInfo(Prop).@"enum".field_names.len;

    /// Its atom, and how many words of it are read.
    fn of(q: Prop, m: *const Manager) struct { u32, u32 } {
        return switch (q) {
            .class => .{ x11.atom.wm_class, 128 },
            .name => .{ x11.atom.wm_name, 256 },
            .long_name => .{ m.a(._NET_WM_NAME), 256 },
            .limits => .{ x11.atom.wm_normal_hints, 18 },
            .hints => .{ x11.atom.wm_hints, 9 },
            .over => .{ x11.atom.wm_transient_for, 1 },
            .protocols => .{ m.a(.WM_PROTOCOLS), 32 },
            .motif => .{ m.a(._MOTIF_WM_HINTS), 5 },
            .state => .{ m.a(._NET_WM_STATE), 32 },
            .kind => .{ m.a(._NET_WM_WINDOW_TYPE), 16 },
            .ticket => .{ m.a(._NET_STARTUP_ID), 32 },
            .extents => .{ m.a(._GTK_FRAME_EXTENTS), 4 },
            .counter => .{ m.a(._NET_WM_SYNC_REQUEST_COUNTER), 2 },
            .screen => .{ m.a(._XWAYLAND_RANDR_EMU_MONITOR_RECTS), 4 },
            .user_time => .{ m.a(._NET_WM_USER_TIME), 1 },
            .opacity => .{ m.a(._NET_WM_WINDOW_OPACITY), 1 },
        };
    }
};

const Extension = enum {
    @"X-Resource",
    XFIXES,
    Composite,
    SYNC,
    SHAPE,

    const count = @typeInfo(Extension).@"enum".field_names.len;
};

/// What a question to the X11 server was about.
pub const Ask = union(enum) {
    /// The answer doesn't matter.
    nothing,
    atom: Name,
    extension: Extension,
    /// `number` is the window's own: its id may belong to another one by now.
    property: struct { window: u32, number: u32, what: Prop },
    shape: struct { window: u32, number: u32 },
    size: struct { window: u32, number: u32 },
    pid,
    corner,
    share: Share.Ask,
};

pub const Conn = x11.Connection(Ask);

/// What a window is for, as far as it matters to us.
const Kind = enum {
    normal,
    /// Beside the main window: tools, say. Its app knows where.
    tool,
    dialog,
    /// Shown while an app starts: as it is, without a title bar or a shadow, and without the keys.
    splash,
    /// Menus, tips and what hangs on the mouse: they lie where their app puts them, above all windows.
    loose,
};

/// How many windows are followed. More are shown to nobody.
const max_windows = 1 << 13;
/// Messages read before others get their turn.
const turn_budget = 2048;
/// An app that was told a new size has so long to draw it, in milliseconds. Then we go on without it.
const patience = 1000;
/// Windows that take the keys without asking get them taken back at most so often in a second.
const max_quarrels = 20;
/// No window is larger, in pixels.
const most_pixels = 1 << 14;
/// A size X11 can have.
const Size = [2]i32;

pub const XWin = struct {
    m: *Manager,
    id: u32,
    number: u32,
    /// It said that it wants nothing from a window manager.
    free: bool,
    /// Where the X11 server has it and how large, in pixels, once it did all we asked.
    at: [2]i32 = .{ 0, 0 },
    size: Size,
    phase: enum {
        hidden,
        /// It wants to be shown, and we read what it says of itself.
        reading,
        shown,
    } = .hidden,
    watched: bool = false,
    /// Questions on their way, and those to ask again after the answer.
    asked: std.EnumSet(Prop) = .empty,
    stale: std.EnumSet(Prop) = .empty,
    /// The number that joins it with its surface.
    serial: u64 = 0,
    window: ?*Window = null,

    // What it says of itself.
    kind: Kind = .normal,
    app: []u8 = &.{},
    title: []u8 = &.{},
    /// Its title is from `_NET_WM_NAME`, which counts more.
    long_title: bool = false,
    limits: Limits = .{},
    /// It wants to begin where it is: the person said so, or the app did.
    wants_place: enum { no, app, person } = .no,
    /// The place it names is that of its own corner, not of its title bar's.
    static: bool = false,
    input: bool = true,
    takes_focus: bool = false,
    deletes: bool = false,
    syncs: bool = false,
    starts_small: bool = false,
    group: u32 = 0,
    over: u32 = 0,
    bare: bool = false,
    shaped: bool = false,
    /// It shows itself without wanting the keys.
    quiet: bool = false,
    /// Nothing of it is to be seen, by its own wish: it is no window to anybody but the X11 server.
    unseen: bool = false,
    want: Want = .{},
    skips: bool = false,
    modal: bool = false,
    /// The shadow it draws around itself: left, right, top, bottom. Null: none.
    extents: ?[4]i32 = null,
    /// The size of the screen that a game thinks it has set.
    screen: ?Size = null,

    /// The size it had before it filled the screen or a part of it, without its shadow.
    natural: ?Size = null,
    sync: Sync = .{},
    told_state: ?State = null,
    told_bar: ?i32 = null,
    told_desk: ?u32 = null,

    const Limits = struct {
        min: Size = .{ 0, 0 },
        max: Size = .{ 0, 0 },
        /// It grows by whole letters, say: so much at a time, from here.
        step: Size = .{ 1, 1 },
        base: Size = .{ 0, 0 },
    };

    const State = struct { max: bool, full: bool, hidden: bool, focused: bool, skips: bool, modal: bool };

    /// The app says when it has drawn a new size (`_NET_WM_SYNC_REQUEST`).
    const Sync = struct {
        counter: u32 = 0,
        alarm: u32 = 0,
        /// The number it is to count to.
        value: u64 = 0,
        /// It was asked and hasn't answered.
        waits: bool = false,
        until: u32 = 0,
        /// It didn't answer in time: we don't ask again before it does.
        late: bool = false,
        /// Its pictures don't come through.
        frozen: bool = false,
        /// Its shadow changed since it was told its size, so that is wrong now.
        refit: bool = false,
    };

    fn destroy(x: *XWin) void {
        x.leave();
        x.m.server.gpa.free(x.app);
        x.m.server.gpa.free(x.title);
        x.m.server.gpa.destroy(x);
    }

    /// Its window is no window any more. Its surface may live a little longer.
    fn leave(x: *XWin) void {
        const w = x.window orelse return;
        w.surface.dropWaiting();
        w.reset();
        w.kind = .none;
        w.xwin = null;
        x.window = null;
        x.serial = 0;
    }

    /// Its surface ends.
    pub fn lost(x: *XWin) void {
        x.window = null;
        x.serial = 0;
    }

    fn scale(x: *const XWin) u32 {
        return x.m.server.screen.scale;
    }

    /// So many pixels in units.
    fn units(x: *const XWin, px: i32) i32 {
        return unitsOf(px, x.scale());
    }

    // ── what it says of itself ───────────────────────────────────────────────────────────────

    fn ask(x: *XWin, what: Prop) void {
        if (x.asked.contains(what)) return x.stale.insert(what);
        x.asked.insert(what);
        const name, const most = what.of(x.m);
        x.m.conn.askProperty(x.id, name, most, false, .{ .property = .{ .window = x.id, .number = x.number, .what = what } });
    }

    fn answered(x: *XWin, what: Prop, q: Property) Allocator.Error!void {
        x.asked.remove(what);
        // It changed since: this is old already.
        if (x.stale.contains(what)) {
            x.stale.remove(what);
            return x.ask(what);
        }
        try x.learn(what, q);
        switch (x.phase) {
            .hidden => {},
            .reading => if (x.asked.count() == 0) x.begin(),
            .shown => x.changed(what),
        }
        if (x.sync.frozen) x.thaw();
    }

    fn learn(x: *XWin, what: Prop, q: Property) Allocator.Error!void {
        const m = x.m;
        const gpa = m.server.gpa;
        switch (what) {
            .class => {
                const name = classOf(q.text());
                const new = try clean(gpa, name, true);
                gpa.free(x.app);
                x.app = new;
            },
            .name, .long_name => {
                if (what == .name and x.long_title) return;
                if (what == .long_name) x.long_title = q.format == 8 and q.bytes.len > 0;
                if (what == .long_name and !x.long_title) return x.ask(.name);
                const new = try clean(gpa, q.text(), what == .long_name or q.kind == m.a(.UTF8_STRING));
                gpa.free(x.title);
                x.title = new;
            },
            .limits => {
                const flags = q.word(0) orelse 0;
                x.limits = .{};
                if (flags & 16 != 0) x.limits.min = sizeAt(q, 5);
                if (flags & 32 != 0) x.limits.max = sizeAt(q, 7);
                if (flags & 64 != 0) for (&x.limits.step, sizeAt(q, 9)) |*to, n| {
                    to.* = @max(1, n);
                };
                // Each stands for the other where only one is given.
                x.limits.base = if (flags & 256 != 0) sizeAt(q, 15) else x.limits.min;
                if (flags & 16 == 0 and flags & 256 != 0) x.limits.min = x.limits.base;
                x.wants_place = if (flags & 1 != 0) .person else if (flags & 4 != 0) .app else .no;
                x.static = flags & 512 != 0 and q.word(17) == 10;
            },
            .hints => {
                const flags = q.word(0) orelse 0;
                x.input = flags & 1 == 0 or (q.word(1) orelse 1) != 0;
                x.starts_small = flags & 2 != 0 and q.word(2) == 3;
                x.group = if (flags & 64 != 0) q.word(8) orelse 0 else 0;
            },
            .over => x.over = q.word(0) orelse 0,
            .protocols => {
                x.takes_focus = q.has(m.a(.WM_TAKE_FOCUS));
                x.deletes = q.has(m.a(.WM_DELETE_WINDOW));
                x.syncs = q.has(m.a(._NET_WM_SYNC_REQUEST));
            },
            .motif => {
                const flags = q.word(0) orelse 0;
                const parts = q.word(2) orelse 1;
                // Bit 0 is everything but what else is named; bit 3 the title bar.
                x.bare = flags & 2 != 0 and (parts & 1 != 0) == (parts & 8 != 0);
            },
            .state => {
                // While it is shown we write this, and the app sends messages.
                if (x.phase == .shown) return;
                x.want = .{
                    .maximized = q.has(m.a(._NET_WM_STATE_MAXIMIZED_VERT)) and q.has(m.a(._NET_WM_STATE_MAXIMIZED_HORZ)),
                    .fullscreen = q.has(m.a(._NET_WM_STATE_FULLSCREEN)),
                };
                x.skips = q.has(m.a(._NET_WM_STATE_SKIP_TASKBAR));
                x.modal = q.has(m.a(._NET_WM_STATE_MODAL));
                x.starts_small = x.starts_small or q.has(m.a(._NET_WM_STATE_HIDDEN));
            },
            .kind => x.kind = x.kindOf(q),
            .ticket => {
                if (x.phase != .shown or q.text().len == 0 or q.text().len > 64) return;
                if (m.server.useTicket(q.text())) if (x.window) |w| m.server.raise(w);
            },
            .extents => {
                const was = x.extents;
                x.extents = if (q.count() < 4) null else of: {
                    var e: [4]i32 = undefined;
                    for (&e, 0..) |*to, i| to.* = @intCast(@min(q.word(i).?, 512));
                    break :of e;
                };
                if (!std.meta.eql(was, x.extents)) x.sync.refit = true;
            },
            .counter => x.watchCounter(q.word(0) orelse 0),
            .screen => x.screen = if (q.count() < 4) null else of: {
                const s = Size{ std.math.lossyCast(i32, q.word(2).?), std.math.lossyCast(i32, q.word(3).?) };
                break :of if (s[0] > 0 and s[1] > 0 and s[0] <= most_pixels and s[1] <= most_pixels) s else null;
            },
            // It may show itself without wanting the keys.
            .user_time => if (x.phase == .reading) {
                x.quiet = q.word(0) == 0;
            },
            // All bits: nothing shines through. Less than a color has steps: nothing is left of it.
            .opacity => x.unseen = (q.word(0) orelse std.math.maxInt(u32)) < 0x01010101,
        }
    }

    fn kindOf(x: *const XWin, q: Property) Kind {
        const m = x.m;
        // The first one we know.
        for (0..q.count()) |i| {
            const it = q.word(i).?;
            inline for (.{
                .{ Name._NET_WM_WINDOW_TYPE_NORMAL, Kind.normal },
                .{ Name._NET_WM_WINDOW_TYPE_DIALOG, Kind.dialog },
                .{ Name._NET_WM_WINDOW_TYPE_UTILITY, Kind.tool },
                .{ Name._NET_WM_WINDOW_TYPE_TOOLBAR, Kind.tool },
                .{ Name._NET_WM_WINDOW_TYPE_SPLASH, Kind.splash },
                .{ Name._NET_WM_WINDOW_TYPE_DESKTOP, Kind.splash },
                .{ Name._NET_WM_WINDOW_TYPE_DOCK, Kind.splash },
                .{ Name._NET_WM_WINDOW_TYPE_MENU, Kind.loose },
                .{ Name._NET_WM_WINDOW_TYPE_DROPDOWN_MENU, Kind.loose },
                .{ Name._NET_WM_WINDOW_TYPE_POPUP_MENU, Kind.loose },
                .{ Name._NET_WM_WINDOW_TYPE_TOOLTIP, Kind.loose },
                .{ Name._NET_WM_WINDOW_TYPE_NOTIFICATION, Kind.loose },
                .{ Name._NET_WM_WINDOW_TYPE_COMBO, Kind.loose },
                .{ Name._NET_WM_WINDOW_TYPE_DND, Kind.loose },
                .{ Name._KDE_NET_WM_WINDOW_TYPE_OVERRIDE, Kind.splash },
            }) |entry| if (it == m.a(entry[0])) return entry[1];
        }
        return if (x.over != 0) .dialog else .normal;
    }

    /// Something of a window that is on the screen is new.
    fn changed(x: *XWin, what: Prop) void {
        if (what == .opacity) return x.show(!x.unseen) catch x.m.outOfMemory();
        const w = x.window orelse return;
        switch (what) {
            .class => w.setText(.app_id, x.app) catch return x.m.outOfMemory(),
            .name, .long_name => w.setText(.title, x.title) catch return x.m.outOfMemory(),
            .limits, .motif, .kind, .extents => {
                x.dress(w);
                const could = w.resizable();
                w.limits = w.next_limits;
                // Its title bar has one button more or less.
                if (could != w.resizable()) x.m.server.changed();
                w.tell();
            },
            .over => x.hang(w),
            .screen => w.tell(),
            else => {},
        }
    }

    /// Hands on what it says to its window.
    fn dress(x: *XWin, w: *Window) void {
        if (w.kind != .window) return;
        w.wants_frame = !x.bare and !x.shaped and x.extents == null and x.kind != .splash;
        const e = x.extents orelse @as([4]i32, @splat(0));
        const l = &x.limits;
        for (0..2) |k| {
            const out = e[2 * k] + e[2 * k + 1];
            w.next_limits.min[k] = x.units(@max(0, l.min[k] - out));
            w.next_limits.max[k] = if (l.max[k] > 0) @max(1, x.units(l.max[k] - out)) else 0;
        }
        w.next_frame = if (x.extents == null) x.wholeFrame() else .of(x.units(e[0]), x.units(e[2]), @max(1, x.units(x.drawnSize()[0] - e[0] - e[1])), @max(1, x.units(x.drawnSize()[1] - e[2] - e[3])));
    }

    /// All of it counts as the window.
    fn wholeFrame(x: *const XWin) Rect {
        const size = x.drawnSize();
        return .of(0, 0, @max(1, x.units(size[0])), @max(1, x.units(size[1])));
    }

    /// The size of its picture.
    fn drawnSize(x: *const XWin) Size {
        if (x.window) |w| if (w.surface.picture) |pic| return .{ @intCast(pic.width), @intCast(pic.height) };
        return x.size;
    }

    /// Finds the window it is a dialog of.
    fn hang(x: *XWin, w: *Window) void {
        if (w.kind != .window) return;
        const m = x.m;
        const to: ?*Window = to: {
            if (x.over != 0) if (m.windows.get(x.over)) |up| break :to if (up.window) |it| (if (it.kind == .window) it else null) else null;
            // Of a group: its highest window.
            if (x.group == 0 or (x.over != m.conn.root and x.over != x.group)) break :to null;
            const all = m.server.windows.items;
            for (0..all.len) |i| {
                const other = all[all.len - 1 - i];
                if (other == w) continue;
                if (other.xwin) |ox| if (ox.group == x.group and m.conn.sameApp(ox.id, x.id) and !other.isUnder(w)) break :to other;
            }
            break :to null;
        };
        // In a circle nobody is above anybody.
        const over = if (to) |up| (if (up.isUnder(w)) null else up) else null;
        if (w.over == over) return;
        w.over = over;
        m.server.join(w);
        m.server.changed();
    }

    /// The app wants it larger, or not any more.
    fn wantsState(x: *XWin, w: *Window, how: u32, which: [2]u32) void {
        const m = x.m;
        const Is = struct {
            fn one(q: u32, old: bool) bool {
                return switch (q) {
                    0 => false,
                    1 => true,
                    else => !old,
                };
            }
        };
        var to = w.want;
        const has = struct {
            fn has(list: [2]u32, atom: u32) bool {
                return list[0] == atom or list[1] == atom;
            }
        }.has;
        if (has(which, m.a(._NET_WM_STATE_FULLSCREEN))) to.fullscreen = Is.one(how, to.fullscreen);
        // Only one way is nothing we have.
        if (has(which, m.a(._NET_WM_STATE_MAXIMIZED_VERT)) and has(which, m.a(._NET_WM_STATE_MAXIMIZED_HORZ)) and w.resizable()) {
            const larger = Is.one(how, to.maximized);
            if (larger != to.maximized) to.tile = .{};
            to.maximized = larger;
        }
        if (has(which, m.a(._NET_WM_STATE_SKIP_TASKBAR))) x.skips = Is.one(how, x.skips);
        if (has(which, m.a(._NET_WM_STATE_MODAL))) x.modal = Is.one(how, x.modal);
        w.become(to, null);
    }

    /// Whether it wants the keyboard at all.
    pub fn takesKeys(x: *const XWin) bool {
        return x.kind != .splash and (x.input or x.takes_focus);
    }

    // ── coming and going ─────────────────────────────────────────────────────────────────────

    /// It wants to be on the screen.
    fn request(x: *XWin) void {
        switch (x.phase) {
            .reading => {},
            .shown => x.m.conn.request(op.map_window, 0, &.{x.id}),
            .hidden => {
                x.phase = .reading;
                x.watch();
                x.sync = .{ .counter = x.sync.counter, .alarm = x.sync.alarm, .value = x.sync.value };
                x.starts_small = false;
                x.quiet = false;
                for (std.enums.values(Prop)) |what| x.ask(what);
                x.askShape();
            },
        }
    }

    fn watch(x: *XWin) void {
        if (x.watched) return;
        x.watched = true;
        const m = x.m;
        m.conn.request(op.change_attributes, 0, &.{ x.id, 1 << 11, mask.property | mask.focus });
        if (m.has(.SHAPE)) |shape| m.conn.request(shape.code, 6, &.{ x.id, 1 });
    }

    fn askShape(x: *XWin) void {
        const shape = x.m.has(.SHAPE) orelse return;
        x.m.conn.request(shape.code, 5, &.{x.id});
        x.m.conn.expect(.{ .shape = .{ .window = x.id, .number = x.number } });
    }

    /// Everything is known: it gets its size, and then it is shown.
    fn begin(x: *XWin) void {
        const m = x.m;
        const v = m.server;
        x.phase = .shown;
        x.natural = null;
        x.told_state = null;
        x.told_bar = null;
        x.told_desk = null;
        if (x.kind != .loose) {
            const framed = !x.bare and !x.shaped and x.extents == null and x.kind != .splash;
            const high = if (framed and !x.want.fullscreen) v.barHeight() else 0;
            const area = v.work();
            const e = x.extents orelse @as([4]i32, @splat(0));
            const inner = Size{ x.size[0] - e[0] - e[1], x.size[1] - e[2] - e[3] };
            var size = inner;
            // It may not be larger than the room there is, if it can be smaller.
            for (&size, [2]i32{ area.width(), area.height() - high }, x.limits.min) |*n, most, least| {
                const px = toPixels(most, x.scale());
                if (n.* > px) n.* = @max(px, least);
            }
            size = x.snap(size);
            if (x.want.fullscreen) {
                x.natural = size;
                size = x.screen orelse v.screenPixels();
            } else if (x.want.maximized) {
                const l: arrange.Limits = .{ .max = .{ x.units(x.limits.max[0]), if (x.limits.max[1] > 0) x.units(x.limits.max[1]) + high else 0 } };
                const all = arrange.fill(area, l.max, null);
                x.natural = size;
                size = x.contentPixels(all, high);
            }
            x.size = .{ @max(1, size[0] + e[0] + e[1]), @max(1, size[1] + e[2] + e[3]) };
            // Its border goes: ours is around it.
            m.conn.request(op.configure_window, 0, &.{ x.id, 4 | 8 | 16, @intCast(x.size[0]), @intCast(x.size[1]), 0 });
            x.tellBar(high);
            m.conn.setProperty(x.id, m.a(.WM_STATE), m.a(.WM_STATE), &.{ 1, 0 });
            x.tellState(.{ .max = x.want.maximized, .full = x.want.fullscreen, .hidden = false, .focused = false, .skips = x.skips, .modal = x.modal });
            m.listed.append(v.gpa, x.id) catch return m.outOfMemory();
            m.list_changed = true;
        }
        x.sync.frozen = false;
        m.conn.setProperty(x.id, m.a(._XWAYLAND_ALLOW_COMMITS), x11.atom.cardinal, &.{1});
        m.conn.request(op.map_window, 0, &.{x.id});
    }

    /// It is off the screen, by its own wish.
    fn withdraw(x: *XWin) void {
        const m = x.m;
        x.leave();
        if (x.phase == .shown and !x.free and x.kind != .loose) {
            m.conn.setProperty(x.id, m.a(.WM_STATE), m.a(.WM_STATE), &.{ 0, 0 });
            m.conn.dropProperty(x.id, m.a(._NET_WM_STATE));
            m.unlist(x.id);
        }
        x.phase = .hidden;
        if (m.keys_on == x) m.keys_on = null;
    }

    /// Its surface and it have found each other.
    fn joined(x: *XWin, s: *Surface) Allocator.Error!void {
        const m = x.m;
        if (s.window != null or x.window != null) return;
        // One that isn't mapped by us, or by itself, has no business on the screen.
        if (x.phase != .shown) return;
        const w: *Window = try .create(s);
        w.xwin = x;
        x.window = w;
        w.kind = if (x.free or x.kind == .loose) .loose else .window;
        w.started = true;
        w.answered = true;
        if (w.kind == .window) {
            try w.setText(.app_id, x.app);
            try w.setText(.title, x.title);
            x.dress(w);
            x.hang(w);
            w.want = x.want;
            w.agreed = .{ .serial = m.server.nextSerial(), .mode = w.want.mode(), .framed = w.wants_frame, .place = m.server.placeOf(w), .pixels = x.size };
        } else {
            x.putLoose(w);
        }
        if (w.kind == .window) {
            w.limits = w.next_limits;
            w.tell();
        }
        // A picture came before we knew whose it was.
        if (s.picture) |pic| {
            if (w.kind == .window) x.drew(.{ @intCast(pic.width), @intCast(pic.height) });
            w.afterCommit(w.commit().?);
        }
    }

    /// Whether there is anything of it to be seen changed. Its surface waits until there is again.
    fn show(x: *XWin, seen: bool) Allocator.Error!void {
        if (seen) return x.m.meet(x);
        const w = x.window orelse return;
        try x.m.lonely.append(x.m.server.gpa, .{ .serial = x.serial, .surface = w.surface });
        // It comes back as large as it was.
        x.want = w.want;
        const serial = x.serial;
        w.destroy();
        x.serial = serial;
    }

    /// Where a window that places itself is.
    fn putLoose(x: *XWin, w: *Window) void {
        const per = x.scale();
        const at = Size{ unitsDown(x.at[0], per), unitsDown(x.at[1], per) };
        if (w.x == at[0] and w.y == at[1]) return;
        w.x = at[0];
        w.y = at[1];
        if (w.shown) x.m.server.changed();
    }

    // ── sizes ────────────────────────────────────────────────────────────────────────────────

    /// The nearest size that its app can have, in pixels, without its shadow.
    fn snap(x: *const XWin, size: Size) Size {
        var out = size;
        const l = &x.limits;
        for (&out, l.min, l.max, l.step, l.base) |*n, min, max, step, base| {
            if (step > 1 and n.* > base) n.* = base + @divFloor(n.* - base, step) * step;
            if (max > 0) n.* = @min(n.*, max);
            n.* = @max(1, n.*, min);
        }
        return out;
    }

    /// The app's own part of a place, in pixels.
    fn contentPixels(x: *const XWin, place: Rect, high: i32) Size {
        const all = x.m.server.screenPixels();
        var out = Size{ toPixels(place.width(), x.scale()), toPixels(place.height() - high, x.scale()) };
        // Half a pixel may be left of the last one.
        const from = Size{ toPixels(place.x0, x.scale()), toPixels(place.y0 + high, x.scale()) };
        for (&out, from, all) |*n, begins, most| {
            if (n.* + begins == most + 1) n.* -= 1;
            n.* = @max(1, n.*);
        }
        return out;
    }

    /// Whether it must answer before it is told anything more.
    pub fn waits(x: *const XWin) bool {
        return x.sync.waits;
    }

    /// Its window is to be like this now.
    pub fn become(x: *XWin, wanted: Goal) Allocator.Error!void {
        const m = x.m;
        const v = m.server;
        const w = x.window.?;
        var goal = wanted;
        const high = if (goal.framed and goal.mode != .fullscreen) v.barHeight() else 0;
        const e = x.extents orelse @as([4]i32, @splat(0));
        const shadow = Size{ e[0] + e[1], e[2] + e[3] };
        const now = Size{ x.size[0] - shadow[0], x.size[1] - shadow[1] };
        const last = if (w.sent.items.len > 0) w.sent.items[w.sent.items.len - 1].goal else w.agreed;
        if (last.mode == .normal and goal.mode != .normal) x.natural = now;
        const inner: Size = switch (goal.mode) {
            .fullscreen => x.screen orelse v.screenPixels(),
            .maximized, .tiled => x.contentPixels(goal.place, high),
            .normal => size: {
                const same = last.mode == .normal and w.pulled == null and w.before == null;
                // Nothing about its size: it stays as large as it is, also when that is on its way.
                if (same) break :size now;
                const natural = x.natural orelse now;
                if (goal.place.empty()) break :size x.snap(natural);
                // The same in units, but not rounded twice.
                const place = Size{ goal.place.width(), goal.place.height() - high };
                if (x.units(natural[0]) == place[0] and x.units(natural[1]) == place[1]) break :size x.snap(natural);
                break :size x.snap(x.contentPixels(goal.place, high));
            },
        };
        const size = Size{ @min(most_pixels, inner[0] + shadow[0]), @min(most_pixels, inner[1] + shadow[1]) };
        goal.pixels = size;
        x.tellState(.{ .max = w.want.maximized, .full = w.want.fullscreen, .hidden = w.minimized, .focused = w.active, .skips = x.skips, .modal = x.modal });
        x.tellBar(high);
        x.tellDesk(w.desk);
        x.sync.refit = false;
        if (std.meta.eql(size, x.size)) {
            // It has that size, or gets it soon, and then this counts too.
            if (w.sent.items.len > 0) try w.noteSent(.{ .goal = goal }) else w.agree(goal);
            return x.thaw();
        }
        try w.noteSent(.{ .goal = goal });
        w.asked_at = v.time;
        w.asked_in = v.pictures;
        x.size = size;
        x.at = if (goal.mode == .fullscreen) .{ 0, 0 } else if (goal.place.empty()) x.at else at: {
            // A size it can't have leaves the sides that don't move where they are.
            const outer = Size{ x.units(inner[0]), x.units(inner[1]) + high };
            const r = arrange.stay(goal.place, goal.pulled, outer);
            break :at .{ toPixels(r.x0, x.scale()) - e[0], toPixels(r.y0 + high, x.scale()) - e[2] };
        };
        if (w.shown) x.freeze();
        m.conn.request(op.configure_window, 0, &.{ x.id, 1 | 2 | 4 | 8, @bitCast(x.at[0]), @bitCast(x.at[1]), @intCast(size[0]), @intCast(size[1]) });
    }

    /// Its app will be told a new size right after this: no picture comes through until it has drawn that.
    fn freeze(x: *XWin) void {
        const m = x.m;
        const y = &x.sync;
        if (y.alarm == 0 or !x.syncs or y.late or y.waits) return;
        y.value += 1;
        y.waits = true;
        y.until = m.server.time +% patience;
        if (!y.frozen) m.conn.setProperty(x.id, m.a(._XWAYLAND_ALLOW_COMMITS), x11.atom.cardinal, &.{0});
        y.frozen = true;
        m.conn.message(x.id, 0, x.id, m.a(.WM_PROTOCOLS), .{ m.a(._NET_WM_SYNC_REQUEST), 0, @truncate(y.value), @truncate(y.value >> 32), 0 });
    }

    /// Its pictures come through again, if there is nothing left to wait for.
    fn thaw(x: *XWin) void {
        const m = x.m;
        const y = &x.sync;
        if (!y.frozen or y.waits) return;
        // It drew another shadow. How large that is, is on its way to us.
        if (x.asked.contains(.extents)) return;
        if (y.refit) if (x.window) |w| return w.tell();
        y.frozen = false;
        m.conn.setProperty(x.id, m.a(._XWAYLAND_ALLOW_COMMITS), x11.atom.cardinal, &.{1});
    }

    fn watchCounter(x: *XWin, counter: u32) void {
        const m = x.m;
        const sync = m.has(.SYNC) orelse return;
        const y = &x.sync;
        if (y.counter == counter) return;
        if (y.alarm != 0) m.conn.request(sync.code, 11, &.{y.alarm});
        y.* = .{ .frozen = y.frozen, .counter = counter };
        if (counter == 0) return;
        m.conn.request(sync.code, 3, &.{ counter, 0, 0 });
        y.alarm = m.conn.newId();
        // Rings each time the counter is one higher than when it rang last: which counter, whole values, the
        // first one, "at least that", by how much, and that we want to hear it.
        m.conn.request(sync.code, 8, &.{ y.alarm, 63, counter, 0, 0, 1, 2, 0, 1, 1 });
    }

    fn rang(x: *XWin, count: u64) void {
        const y = &x.sync;
        if (count < y.value) return;
        // It counted further than it was told to; from there on, then.
        y.value = @min(count, 1 << 62);
        y.waits = false;
        y.late = false;
        x.thaw();
    }

    /// It took too long.
    fn giveUp(x: *XWin) void {
        x.sync.waits = false;
        x.sync.late = true;
        x.thaw();
    }

    /// A picture of this size is about to count: what it was told of that size is done.
    pub fn drew(x: *XWin, size: Size) void {
        const w = x.window orelse return;
        var i = w.sent.items.len;
        while (i > 0) {
            i -= 1;
            if (!std.meta.eql(w.sent.items[i].goal.pixels, size)) continue;
            w.agreed = w.sent.items[i].goal;
            w.sent.replaceRangeAssumeCapacity(0, i + 1, &.{});
            break;
        }
        // Cut from the picture that comes, not from the one that goes.
        const e = x.extents orelse @as([4]i32, @splat(0));
        w.next_frame = .of(x.units(e[0]), x.units(e[2]), @max(1, x.units(size[0] - e[0] - e[1])), @max(1, x.units(size[1] - e[2] - e[3])));
        // One that a game thinks is the whole screen is stretched to that.
        if (w.agreed.mode == .fullscreen and x.screen != null) w.next_frame = .of(0, 0, most_pixels, most_pixels);
    }

    /// The first picture of it counts, and it is on the screen.
    pub fn appeared(x: *XWin) void {
        const w = x.window orelse return;
        if (x.starts_small) x.m.server.minimize(w);
        x.starts_small = false;
        x.quiet = false;
    }

    /// The X11 server must have it where it is seen, or its menus open elsewhere.
    fn follow(x: *XWin) void {
        const w = x.window orelse return;
        // What it agreed to may still wait for the card.
        if (w.kind != .window or !w.shown or w.sent.items.len > 0 or w.agreed.serial != w.goal.serial) return;
        const e = x.extents orelse @as([4]i32, @splat(0));
        const at: Size = if (w.goal.mode == .fullscreen) .{ 0, 0 } else .{ toPixels(w.x, x.scale()) - e[0], toPixels(w.y + w.bar(), x.scale()) - e[2] };
        if (std.meta.eql(at, x.at)) return;
        x.at = at;
        x.m.conn.request(op.configure_window, 0, &.{ x.id, 1 | 2, @bitCast(at[0]), @bitCast(at[1]) });
    }

    /// The X11 server says where it has it.
    fn lies(x: *XWin, at: [2]i32, size: Size) void {
        x.at = at;
        x.size = .{ @max(1, size[0]), @max(1, size[1]) };
        if (x.window) |w| if (w.kind == .loose) x.putLoose(w);
    }

    /// The app asks for another place or size. While it fills the screen, it doesn't get one.
    fn wantsPlace(x: *XWin, b: Bytes) void {
        const m = x.m;
        const v = m.server;
        const which = b.half(26);
        var at = Size{ if (which & 1 != 0) b.signed(16) else x.at[0], if (which & 2 != 0) b.signed(18) else x.at[1] };
        var size = Size{ if (which & 4 != 0) b.half(20) else x.size[0], if (which & 8 != 0) b.half(22) else x.size[1] };
        for (&size) |*n| n.* = std.math.clamp(n.*, 1, most_pixels);
        const w = x.window orelse {
            // Not on the screen yet, or it lies where it wants to.
            if (x.phase == .shown and x.kind != .loose) return x.tellPlace();
            const above = b.word(12);
            var words: [8]u32 = undefined;
            words[0] = x.id;
            words[1] = which & 0x7f;
            var n: usize = 2;
            for ([_]u32{ @bitCast(@as(i32, b.signed(16))), @bitCast(@as(i32, b.signed(18))), @intCast(size[0]), @intCast(size[1]), b.half(24), above, b.byte(1) }, 0..) |value, i| {
                if (which >> @intCast(i) & 1 == 0) continue;
                if (n == words.len) break;
                words[n] = value;
                n += 1;
            }
            x.at = at;
            x.size = size;
            return m.conn.request(op.configure_window, 0, words[0..n]);
        };
        if (w.kind == .loose) {
            x.at = at;
            x.size = size;
            x.putLoose(w);
            return m.conn.request(op.configure_window, 0, &.{ x.id, 1 | 2 | 4 | 8, @bitCast(at[0]), @bitCast(at[1]), @intCast(size[0]), @intCast(size[1]) });
        }
        // It wants to be in front: as if it asked for that.
        if (which & 64 != 0 and b.byte(1) == 0 and m.mayRaise(x)) v.raise(w);
        if (w.want.mode() != .normal or w.goal.mode != .normal or v.focus.carries(w) or v.focus.pulls(w)) return x.tellPlace();
        const moves = which & 3 != 0;
        if (std.meta.eql(size, x.size) and !moves) return x.tellPlace();
        if (moves and w.placed) {
            // The place is that of its title bar, unless it says otherwise.
            const e = x.extents orelse @as([4]i32, @splat(0));
            const high = w.bar();
            const to = arrange.reachable(.of(x.units(at[0] + e[0]), x.units(at[1] + e[2]) - (if (x.static) high else 0), w.size[0], w.size[1] + high), v.work());
            if (which & 1 != 0) w.x = to[0];
            if (which & 2 != 0) w.y = to[1];
            at = .{ toPixels(w.x, x.scale()) - e[0], toPixels(w.y + high, x.scale()) - e[2] };
            v.changed();
        } else at = x.at;
        if (std.meta.eql(size, x.size) and std.meta.eql(at, x.at)) return x.tellPlace();
        // What it was told before doesn't count any more.
        if (!std.meta.eql(size, x.size)) w.sent.clearRetainingCapacity();
        x.size = size;
        x.at = at;
        m.conn.request(op.configure_window, 0, &.{ x.id, 1 | 2 | 4 | 8, @bitCast(at[0]), @bitCast(at[1]), @intCast(size[0]), @intCast(size[1]) });
    }

    /// An app that asked for a place hears where it is, also when nothing changed.
    fn tellPlace(x: *XWin) void {
        x.m.conn.sendEvent(x.id, mask.structure, .{ ev.configure, x.id, x.id, 0, two(x.at[0], x.at[1]), two(x.size[0], x.size[1]), 0, 0 });
    }

    // ── what the app and others hear of it ───────────────────────────────────────────────────

    fn tellState(x: *XWin, to: State) void {
        const m = x.m;
        if (x.told_state) |old| if (std.meta.eql(old, to)) return;
        const hidden_was = if (x.told_state) |old| old.hidden else false;
        x.told_state = to;
        var list: [8]u32 = undefined;
        var n: usize = 0;
        inline for (.{
            .{ to.max, Name._NET_WM_STATE_MAXIMIZED_VERT },
            .{ to.max, Name._NET_WM_STATE_MAXIMIZED_HORZ },
            .{ to.full, Name._NET_WM_STATE_FULLSCREEN },
            .{ to.hidden, Name._NET_WM_STATE_HIDDEN },
            .{ to.focused, Name._NET_WM_STATE_FOCUSED },
            .{ to.skips, Name._NET_WM_STATE_SKIP_TASKBAR },
            .{ to.skips, Name._NET_WM_STATE_SKIP_PAGER },
            .{ to.modal, Name._NET_WM_STATE_MODAL },
        }) |entry| if (entry[0]) {
            list[n] = m.a(entry[1]);
            n += 1;
        };
        m.conn.setProperty(x.id, m.a(._NET_WM_STATE), x11.atom.atom, list[0..n]);
        if (to.hidden != hidden_was) m.conn.setProperty(x.id, m.a(.WM_STATE), m.a(.WM_STATE), &.{ if (to.hidden) 3 else 1, 0 });
    }

    fn tellBar(x: *XWin, high: i32) void {
        if (x.told_bar == high) return;
        x.told_bar = high;
        x.m.conn.setProperty(x.id, x.m.a(._NET_FRAME_EXTENTS), x11.atom.cardinal, &.{ 0, 0, @intCast(toPixels(high, x.scale())), 0 });
    }

    fn tellDesk(x: *XWin, desk: u32) void {
        if (x.told_desk == desk) return;
        x.told_desk = desk;
        x.m.conn.setProperty(x.id, x.m.a(._NET_WM_DESKTOP), x11.atom.cardinal, &.{desk});
    }

    /// Asks the app to close it. One that doesn't know how is ended.
    pub fn close(x: *XWin) void {
        const m = x.m;
        if (!x.deletes) return m.conn.request(op.kill_client, 0, &.{x.id});
        m.conn.message(x.id, 0, x.id, m.a(.WM_PROTOCOLS), .{ m.a(.WM_DELETE_WINDOW), m.server.time, 0, 0, 0 });
    }

    /// It is shown exactly as it is: no shadow, no round corners.
    pub fn plain(x: *const XWin) bool {
        return x.kind == .splash or x.shaped;
    }

    /// Ends its app: it hangs.
    pub fn kill(x: *XWin) void {
        const m = x.m;
        if (m.has(.@"X-Resource")) |res| {
            m.conn.request(res.code, 4, &.{ 1, x.id, 2 });
            m.conn.expect(.pid);
        }
        m.conn.request(op.kill_client, 0, &.{x.id});
    }

    /// Where a new window begins, title bar and all, if it says so. `sure`: it knows better than we do.
    pub fn wish(x: *const XWin, sure: bool, size: Size) ?Size {
        if (x.wants_place != if (sure) @as(@TypeOf(x.wants_place), .person) else .app) return null;
        // Many name the corner without meaning it, and others a place next to it for every new window.
        if (x.at[0] == 0 and x.at[1] == 0) return null;
        if (!sure and x.kind == .normal) return null;
        const v = x.m.server;
        const e = x.extents orelse @as([4]i32, @splat(0));
        const high = size[1] - x.units(x.size[1] - e[2] - e[3]);
        const at: Rect = .of(x.units(x.at[0] + e[0]), x.units(x.at[1] + e[2]) - (if (x.static) high else 0), size[0], size[1]);
        const area = v.yard();
        // In sight, as far as there is room.
        return .{ @max(area.x0, @min(at.x0, area.x1 -| size[0])), @max(area.y0, @min(at.y0, area.y1 -| size[1])) };
    }

    /// Adds its picture to what is drawn: each of its pixels is one of the screen's.
    pub fn collect(x: *const XWin, w: *Window, list: *paint.List) Allocator.Error!void {
        const at = w.origin();
        const before = list.items.items.len;
        try w.surface.collect(list, at[0], at[1]);
        if (list.items.items.len != before + 1) return;
        const el = &list.items.items[before];
        // One that a game thinks is the whole screen is stretched to that.
        if (w.surface.view.size != null or el.look.transform != 0 or el.look.scale != 1) return;
        const e = x.extents orelse @as([4]i32, @splat(0));
        const px: Size = if (w.kind == .loose) x.at else .{ toPixels(w.x, list.scale) - e[0], toPixels(w.y + w.bar(), list.scale) - e[2] };
        el.look.rect = .of(px[0], px[1], @intCast(el.look.picture[0]), @intCast(el.look.picture[1]));
        el.exact = true;
        el.at = px;
    }
};

/// So many whole units go into these pixels: `toPixels` of them is not more.
pub fn unitsOf(px: i32, scale: u32) i32 {
    if (px <= 0) return 0;
    const n = @divFloor(@as(i64, px) * 120 + 59, scale);
    // Rounding goes up from the half.
    return @intCast(if (toPixels(@intCast(n), scale) > px) n - 1 else n);
}

fn unitsDown(px: i32, scale: u32) i32 {
    return @intCast(@divFloor(@as(i64, px) * 120, scale));
}

fn sizeAt(q: Property, i: usize) Size {
    var out: Size = undefined;
    for (&out, i..) |*n, k| n.* = std.math.clamp(@as(i32, @bitCast(q.word(k) orelse 0)), 0, most_pixels);
    return out;
}

/// The name an app's windows go by: two texts, for this window and for the app.
fn classOf(both: []const u8) []const u8 {
    const own = std.mem.sliceTo(both, 0);
    const app = if (own.len < both.len) std.mem.sliceTo(both[own.len + 1 ..], 0) else "";
    // Chromium's web apps are told apart by the first one only.
    if (app.len == 0 or std.mem.startsWith(u8, own, "crx_")) return own;
    return app;
}

/// A copy with whole letters only, up to where it ends. The old names are in Latin-1.
fn clean(gpa: Allocator, raw: []const u8, utf8: bool) Allocator.Error![]u8 {
    const text = std.mem.sliceTo(raw, 0);
    var end = text.len;
    // The last letter may be cut.
    if (utf8) while (end > 0 and text.len - end < 4 and !std.unicode.utf8ValidateSlice(text[0..end])) {
        end -= 1;
    };
    if (utf8 and std.unicode.utf8ValidateSlice(text[0..end])) return gpa.dupe(u8, text[0..end]);
    if (std.unicode.utf8ValidateSlice(text)) return gpa.dupe(u8, text);
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    for (text) |b| if (b < 0x80) try out.append(gpa, b) else try out.appendSlice(gpa, &.{ 0xc0 | b >> 6, 0x80 | (b & 0x3f) });
    return out.toOwnedSlice(gpa);
}

const Known = struct { code: u8, event: u8 };

pub const Manager = struct {
    server: *Server,
    conn: Conn,
    /// Xwayland as an app of ours.
    client: ?*Client,
    atoms: [@typeInfo(Name).@"enum".field_names.len]u32 = @splat(0),
    extensions: [Extension.count]?Known = @splat(null),
    /// Answers without which nothing begins.
    missing: usize = 0,
    ready: bool = false,

    windows: std.AutoArrayHashMapUnmanaged(u32, *XWin) = .empty,
    numbers: u32 = 0,
    /// The windows with a title bar or without, the oldest first.
    listed: std.ArrayList(u32) = .empty,
    list_changed: bool = false,
    /// From the bottom to the top, as the X11 server has them.
    order: std.ArrayList(u32) = .empty,
    next_order: std.ArrayList(u32) = .empty,
    /// Surfaces whose windows aren't known yet.
    lonely: std.ArrayList(struct { serial: u64, surface: *Surface }) = .empty,

    /// A window of ours that nobody sees: it has the keys when no X11 window has them.
    nobody: u32 = 0,
    /// It lies in the corner, and the X11 server thinks that the mouse is there.
    in_corner: bool = false,
    going_there: bool = false,
    keys_on: ?*XWin = null,
    /// The number of the request that gave them away last.
    keys_given: u64 = 0,
    quarrels: struct { since: u32 = 0, count: u32 = 0 } = .{},

    told: Root = .{},
    told_active: ?u32 = null,
    told_scale: u32 = 0,
    settings_serial: u32 = 0,
    share: Share = .{},

    const Root = struct { desks: u32 = 0, desk: u32 = 0, work: Rect = .{}, screen: Size = .{ 0, 0 } };

    /// Takes the socket. `client` is the same server on its other line.
    pub fn create(v: *Server, client: *Client, fd: sys.fd_t) Allocator.Error!*Manager {
        const m = v.gpa.create(Manager) catch |err| {
            sys.close(fd);
            return err;
        };
        m.* = .{ .server = v, .client = client, .conn = .init(v.gpa, fd) };
        client.x11 = m;
        client.is_x11 = true;
        client.own = v.screen.scale;
        v.x11 = m;
        // Sent right behind the first words; it reads them when it is ready.
        for (std.enums.values(Name)) |n| m.conn.askAtom(@tagName(n), .{ .atom = n });
        for (std.enums.values(Extension)) |n| m.conn.askExtension(@tagName(n), .{ .extension = n });
        m.missing = m.atoms.len + Extension.count;
        return m;
    }

    pub fn destroy(m: *Manager) void {
        const v = m.server;
        m.share.deinit(m);
        for (m.windows.values()) |x| x.destroy();
        m.windows.deinit(v.gpa);
        m.listed.deinit(v.gpa);
        m.order.deinit(v.gpa);
        m.next_order.deinit(v.gpa);
        m.lonely.deinit(v.gpa);
        m.conn.deinit();
        v.x11 = null;
        for (v.clients.items) |c| if (c.x11 == m) {
            c.x11 = null;
        };
        v.gpa.destroy(m);
    }

    pub fn a(m: *const Manager, name: Name) u32 {
        return m.atoms[@backingInt(name)];
    }

    pub fn has(m: *const Manager, what: Extension) ?Known {
        return m.extensions[@backingInt(what)];
    }

    pub fn outOfMemory(m: *Manager) void {
        m.conn.end("out of memory");
    }

    // ── reading ──────────────────────────────────────────────────────────────────────────────

    /// Reads what the X11 server says, up to a limit. True: there is more.
    pub fn work(m: *Manager) bool {
        for (0..turn_budget) |_| {
            const message = again: while (true) {
                if (m.conn.next()) |it| break :again it;
                if (!m.conn.fill()) return false;
            };
            m.take(message) catch return b: {
                m.outOfMemory();
                break :b false;
            };
        }
        return true;
    }

    fn take(m: *Manager, message: Conn.Message) Allocator.Error!void {
        switch (message) {
            .event => |b| if (m.ready) try m.heard(b),
            .answer => |it| switch (it.to) {
                .nothing => {},
                .atom => |n| {
                    m.atoms[@backingInt(n)] = it.bytes.word(8);
                    m.found();
                },
                .extension => |n| {
                    if (it.bytes.byte(8) != 0) m.extensions[@backingInt(n)] = .{ .code = it.bytes.byte(9), .event = it.bytes.byte(10) };
                    m.found();
                },
                .property => |q| if (m.find(q.window, q.number)) |x| try x.answered(q.what, .of(it.bytes)),
                .shape => |q| if (m.find(q.window, q.number)) |x| {
                    const shaped = it.bytes.byte(8) != 0;
                    if (shaped == x.shaped) return;
                    x.shaped = shaped;
                    if (x.window) |w| if (w.kind == .window) {
                        x.dress(w);
                        w.tell();
                    };
                },
                .size => |q| if (m.find(q.window, q.number)) |x| {
                    x.lies(.{ it.bytes.signed(12), it.bytes.signed(14) }, .{ it.bytes.half(16), it.bytes.half(18) });
                },
                .corner => m.atCorner(),
                .pid => {
                    const b = it.bytes;
                    if (b.all.len < 32 + 16 or b.word(8) == 0 or b.word(32 + 8) < 4) return;
                    const pid: i32 = @bitCast(b.word(32 + 12));
                    if (m.server.end_pid) |end| if (pid > 1) end(pid);
                },
                .share => |q| try m.share.answered(m, q, it.bytes),
            },
            .refused => |what| switch (what) {
                .atom, .extension => m.found(),
                .property => |q| if (m.find(q.window, q.number)) |x| try x.answered(q.what, .{}),
                .share => |q| try m.share.answered(m, q, null),
                .corner => m.going_there = false,
                else => {},
            },
        }
    }

    fn found(m: *Manager) void {
        m.missing -= 1;
        if (m.missing == 0) m.begin();
    }

    fn find(m: *Manager, id: u32, number: u32) ?*XWin {
        const x = m.windows.get(id) orelse return null;
        return if (x.number == number) x else null;
    }

    /// The server is there and told us its numbers: from here on we are its window manager.
    fn begin(m: *Manager) void {
        const c = &m.conn;
        m.ready = true;
        c.request(op.change_attributes, 0, &.{ c.root, 1 << 11, mask.substructure | mask.substructure_redirect | mask.property });
        if (m.has(.Composite)) |x| {
            c.request(x.code, 0, &.{ 0, 4 });
            c.expect(.nothing);
            // Every window is a picture of its own, and we put them together.
            c.request(x.code, 2, &.{ c.root, 1 });
        }
        if (m.has(.XFIXES)) |x| {
            c.request(x.code, 0, &.{ 6, 0 });
            c.expect(.nothing);
            // It may end when all apps have left, though we haven't.
            c.request(x.code, 33, &.{1});
        }
        if (m.has(.SYNC)) |x| {
            c.request(x.code, 0, &.{3 | 1 << 8});
            c.expect(.nothing);
        }
        if (m.has(.@"X-Resource")) |x| {
            c.request(x.code, 0, &.{1 | 2 << 8});
            c.expect(.nothing);
        }
        // Outside of the screen, sees nothing, shows nothing.
        m.nobody = c.newId();
        c.request(op.create_window, 0, &.{ m.nobody, c.root, two(-10, -10), two(1, 1), two(0, 2), 0, 1 << 9 | 1 << 11, 1, mask.property });
        c.request(op.map_window, 0, &.{m.nobody});
        c.setText(m.nobody, m.a(._NET_WM_NAME), m.a(.UTF8_STRING), "ryo-cage");
        for ([_]u32{ c.root, m.nobody }) |w| c.setProperty(w, m.a(._NET_SUPPORTING_WM_CHECK), x11.atom.window, &.{m.nobody});
        var list: [Name.supported.len]u32 = undefined;
        for (Name.supported, &list) |n, *to| to.* = m.a(n);
        c.setProperty(c.root, m.a(._NET_SUPPORTED), x11.atom.atom, &list);
        c.setProperty(c.root, m.a(._NET_DESKTOP_VIEWPORT), x11.atom.cardinal, &.{ 0, 0 });
        m.tellRoot();
        m.tellScale();
        m.share.begin(m);
        c.request(op.set_input_focus, 0, &.{ m.nobody, 0 });
        m.keys_given = c.sent;
        // Apps wait for these: last, when everything they look at is there.
        for ([_]Name{ ._NET_WM_CM_S0, ._XSETTINGS_S0, .WM_S0 }) |n| c.request(op.set_selection_owner, 0, &.{ m.nobody, m.a(n), 0 });
    }

    fn heard(m: *Manager, b: Bytes) Allocator.Error!void {
        switch (b.kind()) {
            ev.create => if (b.word(4) == m.conn.root and !m.conn.sameApp(b.word(8), m.nobody)) {
                const x = try m.add(b.word(8), b.byte(22) != 0) orelse return;
                x.lies(.{ b.signed(12), b.signed(14) }, .{ b.half(16), b.half(18) });
            },
            ev.destroy => m.drop(b.word(8)),
            ev.reparent => if (b.word(12) != m.conn.root) m.drop(b.word(8)) else {
                const x = try m.add(b.word(8), b.byte(20) != 0) orelse return;
                m.conn.request(op.get_geometry, 0, &.{x.id});
                m.conn.expect(.{ .size = .{ .window = x.id, .number = x.number } });
            },
            ev.map_request => if (m.windows.get(b.word(8))) |x| x.request() else m.conn.request(op.map_window, 0, &.{b.word(8)}),
            ev.map => if (m.windows.get(b.word(8))) |x| {
                x.free = b.byte(12) != 0;
                if (!x.free) return;
                x.phase = .shown;
                try m.meet(x);
            },
            ev.unmap => if (m.windows.get(b.word(8))) |x| {
                if (b.fromApp() and b.word(4) != m.conn.root) return;
                x.withdraw();
            },
            ev.configure => if (m.windows.get(b.word(8))) |x| {
                if (!x.free or b.fromApp()) return;
                x.lies(.{ b.signed(16), b.signed(18) }, .{ b.half(20), b.half(22) });
                if (x.window) |w| m.stackLoose(w, b.word(12));
            },
            ev.configure_request => if (m.windows.get(b.word(8))) |x| x.wantsPlace(b),
            ev.property => {
                if (m.share.changed(m, b)) return;
                const x = m.windows.get(b.word(4)) orelse return;
                if (x.phase == .hidden) return;
                for (std.enums.values(Prop)) |what| if (what.of(m)[0] == b.word(8)) return x.ask(what);
            },
            ev.focus_in => m.stolen(b),
            ev.client_message => try m.asks(b),
            ev.selection, ev.selection_clear, ev.selection_request => try m.share.heard(m, b),
            else => |kind| {
                if (m.has(.SYNC)) |sync| if (kind == sync.event +% 1) {
                    const count = @as(u64, b.word(8)) << 32 | b.word(12);
                    for (m.windows.values()) |x| if (x.sync.alarm != 0 and x.sync.alarm == b.word(4)) return x.rang(count);
                };
                if (m.has(.SHAPE)) |shape| if (kind == shape.event and b.byte(1) == 0) {
                    if (m.windows.get(b.word(4))) |x| x.askShape();
                };
                if (m.has(.XFIXES)) |fixes| if (kind == fixes.event) try m.share.moved(m, b);
            },
        }
    }

    fn add(m: *Manager, id: u32, free: bool) Allocator.Error!?*XWin {
        if (m.windows.count() >= max_windows) return null;
        const gpa = m.server.gpa;
        const entry = try m.windows.getOrPut(gpa, id);
        if (entry.found_existing) return entry.value_ptr.*;
        errdefer _ = m.windows.pop();
        const x = try gpa.create(XWin);
        m.numbers +%= 1;
        x.* = .{ .m = m, .id = id, .number = m.numbers, .free = free, .size = .{ 1, 1 } };
        entry.value_ptr.* = x;
        return x;
    }

    fn drop(m: *Manager, id: u32) void {
        const x = m.windows.get(id) orelse return;
        if (m.keys_on == x) m.keys_on = null;
        if (x.sync.alarm != 0) if (m.has(.SYNC)) |sync| m.conn.request(sync.code, 11, &.{x.sync.alarm});
        m.unlist(id);
        _ = m.windows.swapRemove(id);
        x.destroy();
    }

    fn unlist(m: *Manager, id: u32) void {
        const i = std.mem.findScalar(u32, m.listed.items, id) orelse return;
        _ = m.listed.orderedRemove(i);
        m.list_changed = true;
    }

    // ── a window and its surface ─────────────────────────────────────────────────────────────

    /// A surface says whose it is. It may come before the window says the same.
    pub fn surfaceCame(m: *Manager, s: *Surface, serial: u64) void {
        m.lonely.append(m.server.gpa, .{ .serial = serial, .surface = s }) catch return m.outOfMemory();
        for (m.windows.values()) |x| if (x.serial == serial) return m.meet(x) catch m.outOfMemory();
    }

    pub fn surfaceGone(m: *Manager, s: *const Surface) void {
        for (m.lonely.items, 0..) |one, i| if (one.surface == s) {
            _ = m.lonely.swapRemove(i);
            return;
        };
    }

    fn meet(m: *Manager, x: *XWin) Allocator.Error!void {
        if (x.serial == 0 or x.window != null or x.phase != .shown or x.unseen) return;
        for (m.lonely.items, 0..) |one, i| if (one.serial == x.serial) {
            _ = m.lonely.swapRemove(i);
            return x.joined(one.surface);
        };
    }

    /// A window that places itself lies right above this one, or below all.
    fn stackLoose(m: *Manager, w: *Window, above: u32) void {
        const list = &m.server.loose;
        const from = std.mem.findScalar(*Window, list.items, w) orelse return;
        var to: usize = 0;
        for (list.items, 0..) |other, i| if (other != w) if (other.xwin) |x| if (x.id == above) {
            to = if (i < from) i + 1 else i;
        };
        // Above a window of ours is where all of them are.
        if (to == 0) if (m.windows.get(above)) |x| if (!x.free) return;
        if (to == from) return;
        _ = list.orderedRemove(from);
        list.insertAssumeCapacity(to, w);
        m.server.changed();
    }

    // ── what apps ask for ────────────────────────────────────────────────────────────────────

    /// Whether an app may put this window in front.
    fn mayRaise(m: *const Manager, _: *const XWin) bool {
        // They can see and press each other's keys anyway: among them there is nothing to guard. But none of
        // them takes the keys away from a Wayland app.
        const now = m.server.in_use orelse return true;
        return now.xwin != null;
    }

    fn asks(m: *Manager, b: Bytes) Allocator.Error!void {
        const v = m.server;
        if (b.byte(1) != 32) return;
        const about = b.word(8);
        const first = b.word(12);
        const second = b.word(16);
        const x = m.windows.get(b.word(4)) orelse return;
        if (about == m.a(.WL_SURFACE_SERIAL)) {
            const serial = @as(u64, second) << 32 | first;
            if (serial == 0) return;
            // Another surface than before: it was hidden in between.
            if (x.window != null) x.leave();
            x.serial = serial;
            return m.meet(x);
        }
        if (about == m.a(._NET_REQUEST_FRAME_EXTENTS)) {
            const bar = if (x.bare or x.extents != null or x.free) 0 else v.barHeight();
            x.told_bar = null;
            return x.tellBar(bar);
        }
        const w = x.window orelse return;
        if (w.kind != .window) return;
        if (about == m.a(._NET_WM_STATE)) return x.wantsState(w, first, .{ second, b.word(20) });
        if (about == m.a(._NET_ACTIVE_WINDOW)) return if (m.mayRaise(x)) v.raise(w);
        if (about == m.a(._NET_CLOSE_WINDOW)) return v.close(w);
        if (about == m.a(.WM_CHANGE_STATE)) return if (first == 3) v.minimize(w);
        if (about == m.a(._NET_WM_DESKTOP)) return if (first < v.desks) v.sendTo(w, @intCast(first));
        if (about == m.a(._NET_WM_MOVERESIZE)) {
            // Only of the window that was pressed.
            const pressed = v.focus.under orelse return;
            const on = pressed.topWindow() orelse return;
            if (on != w and !(on.xwin != null and m.conn.sameApp(on.xwin.?.id, x.id))) return;
            const sides: Edges = switch (b.word(20)) {
                0 => .{ .left = true, .top = true },
                1 => .{ .top = true },
                2 => .{ .right = true, .top = true },
                3 => .{ .right = true },
                4 => .{ .right = true, .bottom = true },
                5 => .{ .bottom = true },
                6 => .{ .left = true, .bottom = true },
                7 => .{ .left = true },
                8 => return v.focus.startMove(v, w),
                11 => return v.focus.dropDrag(v),
                else => return,
            };
            return v.focus.startPull(v, w, sides);
        }
    }

    // ── the keys ─────────────────────────────────────────────────────────────────────────────

    fn aimKeys(m: *Manager) void {
        const v = m.server;
        const s = v.focus.keys_on;
        const to: ?*XWin = if (s) |it| if (it.window) |w| (if (w.kind == .window) w.xwin else null) else null else null;
        if (to != m.keys_on) {
            m.keys_on = to;
            m.giveKeys();
        }
        const active = if (to) |x| x.id else 0;
        if (m.told_active == active) return;
        m.told_active = active;
        m.conn.setProperty(m.conn.root, m.a(._NET_ACTIVE_WINDOW), x11.atom.window, &.{active});
    }

    fn giveKeys(m: *Manager) void {
        const x = m.keys_on orelse {
            m.conn.request(op.set_input_focus, 0, &.{ m.nobody, 0 });
            m.keys_given = m.conn.sent;
            return;
        };
        // One that says it takes them itself does so when it is told.
        m.conn.request(op.set_input_focus, 0, &.{ if (x.input) x.id else m.nobody, 0 });
        m.keys_given = m.conn.sent;
        if (x.takes_focus) m.conn.message(x.id, 0, x.id, m.a(.WM_PROTOCOLS), .{ m.a(.WM_TAKE_FOCUS), 0, 0, 0, 0 });
    }

    /// A window has the keys, given by us or not.
    fn stolen(m: *Manager, b: Bytes) void {
        // While somebody holds the keyboard it means nothing, and under the mouse is not a reason.
        if (b.fromApp() or b.byte(8) == 1 or b.byte(8) == 2 or b.byte(1) >= 5) return;
        // It is from before we gave them to another.
        if (@as(i16, @bitCast(b.half(2) -% @as(u16, @truncate(m.keys_given)))) < 0) return;
        const x = m.windows.get(b.word(4)) orelse return;
        if (x == m.keys_on) return;
        const v = m.server;
        // Between the windows of one app that is its own business.
        if (m.keys_on) |now| if (m.conn.sameApp(now.id, x.id)) if (x.window) |w| if (w.kind == .window and v.visible(w)) return v.raise(w);
        if (v.time -% m.quarrels.since > 1000) m.quarrels = .{ .since = v.time };
        m.quarrels.count += 1;
        if (m.quarrels.count <= max_quarrels) m.giveKeys();
    }

    /// Something was clicked that isn't an X11 window, or a key means something to us. An app with an open
    /// menu waits for a click beside it and would never hear of this one. So it gets one that hits nothing.
    pub fn letGo(m: *Manager) void {
        if (m.going_there or m.openMenu() == null) return;
        m.in_corner = true;
        m.going_there = true;
        m.conn.request(op.configure_window, 0, &.{ m.nobody, 1 | 2 | 64, 0, 0, 0 });
        // Its other line, where clicks go, is read on its own: only when this is answered, it lies there.
        m.conn.request(op.get_input_focus, 0, &.{});
        m.conn.expect(.corner);
    }

    fn openMenu(m: *const Manager) ?*XWin {
        for (m.server.loose.items) |w| if (w.shown) if (w.xwin) |x| return x;
        return null;
    }

    fn atCorner(m: *Manager) void {
        m.going_there = false;
        const x = m.openMenu() orelse return;
        const f = &m.server.focus;
        // By now the hand is there, and clicks go where they should.
        if (f.under) |s| if (s.client.is_x11) return;
        f.clickBeside(m.server, x.window.?.surface, .{ -x.at[0], -x.at[1] });
    }

    // ── the end of a turn ────────────────────────────────────────────────────────────────────

    /// Windows with news hear of it.
    pub fn configure(m: *Manager) void {
        const time = m.server.time;
        for (m.windows.values()) |x| {
            if (x.sync.waits) if (left(x.sync.until, time) == 0) x.giveUp();
            if (x.window) |w| if (w.kind == .window) w.configure() catch return m.outOfMemory();
        }
    }

    /// Everything else that changed, once it is clear.
    pub fn settle(m: *Manager) void {
        if (!m.ready or m.conn.ended) return m.conn.flush();
        for (m.windows.values()) |x| x.follow();
        if (m.in_corner) if (m.server.focus.under) |s| if (s.client.is_x11) {
            m.in_corner = false;
            m.conn.request(op.configure_window, 0, &.{ m.nobody, 1 | 2, @bitCast(@as(i32, -10)), @bitCast(@as(i32, -10)) });
        };
        m.restack() catch return m.outOfMemory();
        m.aimKeys();
        m.tellRoot();
        if (m.told_scale != m.server.screen.scale) m.tellScale();
        m.share.settle(m);
        m.conn.flush();
    }

    /// How long until something is due that nobody will tell us about, in milliseconds.
    pub fn due(m: *const Manager, now: u32) ?u32 {
        var least: ?u32 = m.share.due(now);
        for (m.windows.values()) |x| if (x.sync.waits) {
            const n = left(x.sync.until, now);
            least = @min(least orelse n, n);
        };
        return least;
    }

    fn left(until: u32, now: u32) u32 {
        const n = until -% now;
        return if (n > 1 << 31) 0 else n;
    }

    /// The X11 server has them in our order: it finds out by that what is under the mouse, when things are
    /// dragged from one to another.
    fn restack(m: *Manager) Allocator.Error!void {
        const v = m.server;
        const gpa = v.gpa;
        m.next_order.clearRetainingCapacity();
        for ([_]bool{ false, true }) |seen| for (v.windows.items) |w| if (w.xwin) |x| if (v.visible(w) == seen) try m.next_order.append(gpa, x.id);
        if (!std.mem.eql(u32, m.order.items, m.next_order.items)) {
            std.mem.swap(std.ArrayList(u32), &m.order, &m.next_order);
            for (m.order.items, 0..) |id, i| {
                // The lowest below everything, and each other above the one before.
                if (i == 0) m.conn.request(op.configure_window, 0, &.{ id, 64, 1 }) else m.conn.request(op.configure_window, 0, &.{ id, 32 | 64, m.order.items[i - 1], 0 });
            }
            m.list_changed = true;
        }
        if (!m.list_changed) return;
        m.list_changed = false;
        m.conn.setProperty(m.conn.root, m.a(._NET_CLIENT_LIST), x11.atom.window, m.listed.items);
        m.conn.setProperty(m.conn.root, m.a(._NET_CLIENT_LIST_STACKING), x11.atom.window, m.order.items);
    }

    fn tellRoot(m: *Manager) void {
        const v = m.server;
        const c = &m.conn;
        const is: Root = .{ .desks = v.desks, .desk = v.desk, .work = v.work(), .screen = v.screenPixels() };
        if (std.meta.eql(is, m.told) and m.told_scale == v.screen.scale) return;
        m.told = is;
        c.setProperty(c.root, m.a(._NET_NUMBER_OF_DESKTOPS), x11.atom.cardinal, &.{is.desks});
        c.setProperty(c.root, m.a(._NET_CURRENT_DESKTOP), x11.atom.cardinal, &.{is.desk});
        c.setProperty(c.root, m.a(._NET_DESKTOP_GEOMETRY), x11.atom.cardinal, &.{ @intCast(is.screen[0]), @intCast(is.screen[1]) });
        var all: [4 * @import("server.zig").most_desks]u32 = undefined;
        const per = v.screen.scale;
        const one = [4]u32{ @intCast(toPixels(is.work.x0, per)), @intCast(toPixels(is.work.y0, per)), @intCast(@max(0, toPixels(is.work.width(), per))), @intCast(@max(0, toPixels(is.work.height(), per))) };
        for (0..is.desks) |i| all[4 * i ..][0..4].* = one;
        c.setProperty(c.root, m.a(._NET_WORKAREA), x11.atom.cardinal, all[0 .. 4 * is.desks]);
    }

    /// The screen has another scale: everything in units is something else in pixels.
    pub fn rescale(m: *Manager) void {
        if (m.client) |c| c.own = m.server.screen.scale;
        for (m.windows.values()) |x| {
            const w = x.window orelse continue;
            x.told_bar = null;
            if (w.kind == .loose) x.putLoose(w) else {
                x.drew(x.drawnSize());
                x.dress(w);
                w.limits = w.next_limits;
                w.reframe();
            }
        }
    }

    /// Apps make themselves as large as the screen's scale asks for. They look in two places: what `xrdb`
    /// keeps (Qt, Java, the cursors), and "XSETTINGS" (GTK, Chromium).
    fn tellScale(m: *Manager) void {
        const c = &m.conn;
        const per = m.server.screen.scale;
        m.told_scale = per;
        const dots: u32 = @divFloor(96 * per + 60, 120);
        const cursor: u32 = @divFloor(24 * per + 60, 120);
        var buf: [128]u8 = undefined;
        const text = std.fmt.bufPrint(&buf, "Xft.dpi:\t{d}\nXcursor.size:\t{d}\n", .{ dots, cursor }) catch unreachable;
        c.setText(c.root, x11.atom.resource_manager, x11.atom.string, text);
        // GTK draws everything twice as large or not, and only its letters in between.
        const whole = @max(1, per / 120);
        m.settings_serial += 1;
        var out: Settings = .{};
        out.head(m.settings_serial, 4);
        out.number("Gdk/WindowScalingFactor", whole);
        out.number("Gdk/UnscaledDPI", 96 * 1024 * per / 120 / whole);
        out.number("Xft/DPI", 96 * 1024 * per / 120);
        out.number("Gtk/CursorThemeSize", @divFloor(24 * per + 60, 120 * whole));
        c.setText(m.nobody, m.a(._XSETTINGS_SETTINGS), m.a(._XSETTINGS_SETTINGS), out.bytes[0..out.len]);
    }

    /// A list of settings in the form that apps expect.
    const Settings = struct {
        bytes: [256]u8 = @splat(0),
        len: usize = 0,

        fn head(s: *Settings, serial: u32, count: u32) void {
            // Byte 0: the small end comes first.
            std.mem.writeInt(u32, s.bytes[4..8], serial, .little);
            std.mem.writeInt(u32, s.bytes[8..12], count, .little);
            s.len = 12;
        }

        fn number(s: *Settings, name: []const u8, value: u32) void {
            std.mem.writeInt(u16, s.bytes[s.len + 2 ..][0..2], @intCast(name.len), .little);
            @memcpy(s.bytes[s.len + 4 ..][0..name.len], name);
            s.len = std.mem.alignForward(usize, s.len + 4 + name.len, 4);
            // When it changed last: always, for all we know.
            std.mem.writeInt(u32, s.bytes[s.len + 4 ..][0..4], value, .little);
            s.len += 8;
        }
    };
};
