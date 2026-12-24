//! The window program without its loop: apps, windows and the screen. It never waits and never
//! asks for the time; `main` tells it what happened. So the tests can run it step by step.

const std = @import("std");
const zui = @import("zui");
const sys = zui.os.sys;
const p = zui.wl.protocol;
const Allocator = std.mem.Allocator;
const Rect = @import("region.zig").Rect;
const Client = @import("client.zig").Client;
const window_mod = @import("window.zig");
const Window = window_mod.Window;
const screen_mod = @import("screen.zig");
const Screen = screen_mod.Screen;
const focus_mod = @import("focus.zig");
const Focus = focus_mod.Focus;
const Hit = focus_mod.Hit;
const Clipboard = @import("share.zig").Clipboard;
const keyboard_mod = @import("keyboard.zig");
const cursor_mod = @import("cursor.zig");
const Surface = @import("surface.zig").Surface;
const Card = @import("card.zig").Card;
const more = @import("more");
const arrange = @import("arrange.zig");
const shortcuts = @import("shortcuts.zig");
const Scene = @import("scene.zig").Scene;
const trim = @import("trim.zig");
const layer_mod = @import("layer.zig");
const Shell = @import("shell.zig").Shell;
const Capture = @import("capture.zig").Capture;
const Rest = @import("rest.zig").Rest;
const Lock = @import("lock.zig").Lock;
const Style = @import("style.zig").Style;
const Choices = @import("choices.zig").Choices;
const Places = @import("places.zig").Places;
const walls = @import("walls.zig");
const wallpaper = @import("wallpaper.zig");
const Edges = arrange.Edges;
const X11 = @import("x11_wm.zig").Manager;
const linux = std.os.linux;

/// The most apps at once.
const max_clients = 1024;
/// Workspaces, in one row.
pub const most_desks = 10;

/// A part of a window that we draw.
pub const Ours = struct {
    window: *Window,
    part: union(enum) { bar, button: trim.Button, side: Edges },
};

/// What is at a place on the screen.
pub const Under = union(enum) { app: Hit, ours: Ours };

pub const Server = struct {
    gpa: Allocator,
    screen: Screen,
    clients: std.ArrayList(*Client) = .empty,
    /// The shown ones of every workspace, from the bottom to the top. Not all are in sight: `visible`.
    windows: std.ArrayList(*Window) = .empty,
    /// The desktop's own parts (layer.zig): those of a lower level first, then the older ones. Not all
    /// have a picture yet.
    layers: std.ArrayList(*Window) = .empty,
    /// Menus and tips of X11 apps, from the bottom to the top. They lie above all windows.
    loose: std.ArrayList(*Window) = .empty,
    /// The window manager of X11 apps, while there are any.
    x11: ?*X11 = null,
    /// What layers leave for windows, in units.
    free: Rect,
    /// The one in use: it has the keys. Always one that is in sight.
    in_use: ?*Window = null,
    /// Counts how often another window came into use.
    uses: u64 = 0,
    /// The workspace that is shown, and where the halves meet on each.
    desk: u8 = 0,
    /// How many there are.
    desks: u8 = 6,
    splits: [most_desks]arrange.Split = @splat(arrange.even),
    /// All windows are out of the way for a look at the desktop.
    bare: bool = false,
    /// The line to the panel, if there is one.
    shell: ?Shell = null,
    /// The panel asked for the end of the session.
    leaving: bool = false,
    /// Where windows were before; null: every new one goes into the middle.
    places: ?Places = null,
    /// Counts the windows, for the panel.
    numbers: u32 = 0,
    /// What is on the screen, and how it moves and looks.
    scene: Scene,
    /// The picture of the screen that is being taken.
    capture: Capture,
    /// Nobody is there, and sleep.
    rest: Rest = .{},
    /// The locked screen.
    lock: Lock = .{},
    serial: u32 = 1,
    keys: u64 = 0,
    /// Where the cursor is, in pixels.
    pointer: [2]f64,
    focus: Focus,
    clipboard: Clipboard = .{},
    /// The text marked last, for the middle button.
    marked: Clipboard = .{ .kind = .marked },
    /// The words that stand for a window (foreign.zig).
    lent: std.ArrayList(*@import("foreign.zig").Lent) = .empty,
    /// Surfaces with commits whose pictures aren't finished.
    in_line: std.ArrayList(*Surface) = .empty,
    /// What the card can draw with, as a file for apps, or -1.
    formats: sys.fd_t = -1,
    /// Why the last picture couldn't be drawn, if it couldn't.
    failed: ?anyerror = null,
    /// Pictures shown so far.
    shown_count: u64 = 0,
    /// Counts the pictures of the screen that were drawn.
    pictures: u64 = 0,
    /// Now, in milliseconds of the monotonic clock, as events carry it. `main` keeps it right.
    time: u32 = 0,
    cursors: cursor_mod.Theme,
    /// The picture of an app's own cursor, and which `focus.cursor_version` it is.
    app_cursor: ?cursor_mod.Image = null,
    app_cursor_version: u64 = 0,
    /// The last tickets given out, as hashes; 0 is none.
    tickets: [16]u64 = @splat(0),
    next_ticket: usize = 0,
    /// Ends the program at the other end of a socket. The tests have none.
    end_app: ?*const fn (fd: sys.fd_t) void = null,
    /// The same for one we only know the number of.
    end_pid: ?*const fn (pid: linux.pid_t) void = null,
    /// Told why an app was cut off. The tests listen here.
    log: ?*const fn (reason: []const u8) void = null,

    /// `layout` is the keyboard's.
    pub fn init(gpa: Allocator, options: screen_mod.Options, layout: keyboard_mod.Names) keyboard_mod.Keyboard.Error!Server {
        var keyboard: keyboard_mod.Keyboard = try .init(layout);
        errdefer keyboard.deinit();
        const formats = if (options.card) |card| formatFile(card) else -1;
        errdefer if (formats >= 0) sys.close(formats);
        var scene: Scene = try .init(gpa, options.scale);
        errdefer scene.deinit();
        const screen: Screen = try .init(gpa, options);
        return .{
            .gpa = gpa,
            .scene = scene,
            .capture = .{ .gpa = gpa },
            .screen = screen,
            .free = screen.logical(),
            .formats = formats,
            .focus = .{ .keyboard = keyboard },
            .cursors = .{ .scale = options.scale },
            .pointer = .{ @floatFromInt(options.width / 2), @floatFromInt(options.height / 2) },
        };
    }

    pub fn deinit(v: *Server) void {
        if (v.x11) |m| m.destroy();
        // One by one out of the list: those that are left may hear of the end of another.
        while (v.clients.pop()) |c| c.destroy();
        v.clients.deinit(v.gpa);
        std.debug.assert(v.windows.items.len == 0);
        v.windows.deinit(v.gpa);
        std.debug.assert(v.layers.items.len == 0);
        v.layers.deinit(v.gpa);
        std.debug.assert(v.loose.items.len == 0);
        v.loose.deinit(v.gpa);
        std.debug.assert(v.in_line.items.len == 0 and v.marked.source == null);
        v.in_line.deinit(v.gpa);
        std.debug.assert(v.lent.items.len == 0);
        v.lent.deinit(v.gpa);
        if (v.formats >= 0) sys.close(v.formats);
        std.debug.assert(v.clipboard.source == null and v.focus.under == null and v.focus.keys_on == null);
        v.focus.deinit(v.gpa);
        v.cursors.deinit(v.gpa);
        if (v.app_cursor) |*image| image.deinit(v.gpa);
        v.capture.deinit();
        v.rest.deinit(v.gpa);
        v.lock.deinit(v.gpa);
        v.scene.deinit();
        v.screen.deinit();
        v.* = undefined;
    }

    /// The list apps read (`zwp_linux_dmabuf_feedback_v1.format_table`): 16 bytes for each pair.
    fn formatFile(card: *const Card) sys.fd_t {
        const list = card.formats.items;
        if (list.len == 0 or card.number == 0) return -1;
        const fd: sys.fd_t = @intCast(sys.check(linux.memfd_create("ryo-formats", linux.MFD.CLOEXEC | linux.MFD.ALLOW_SEALING)) catch return -1);
        for (list) |x| {
            var entry: [16]u8 = @splat(0);
            std.mem.writeInt(u32, entry[0..4], x.fourcc, .native);
            std.mem.writeInt(u64, entry[8..16], x.modifier, .native);
            sys.writeAll(fd, &entry) catch {
                sys.close(fd);
                return -1;
            };
        }
        // Nobody may change it, or its size, from now on.
        const add_seals = 1033;
        const all_seals = 1 | 2 | 4 | 8;
        _ = linux.fcntl(fd, add_seals, all_seals);
        return fd;
    }

    pub fn nextSerial(v: *Server) u32 {
        v.serial +%= 1;
        return v.serial;
    }

    /// A number never used before.
    pub fn nextKey(v: *Server) u64 {
        v.keys += 1;
        return v.keys;
    }

    /// Something that is on the screen changed, or an app waits for its next showing.
    pub fn changed(v: *Server) void {
        v.screen.pace.want();
    }

    // ── apps ─────────────────────────────────────────────────────────────────────────────────

    /// Takes the socket, also when it fails.
    pub fn connect(v: *Server, fd: sys.fd_t) !*Client {
        if (v.clients.items.len == max_clients) {
            sys.close(fd);
            return error.TooManyApps;
        }
        const c = v.gpa.create(Client) catch |err| {
            sys.close(fd);
            return err;
        };
        errdefer v.gpa.destroy(c);
        c.* = .{ .server = v, .conn = try .init(v.gpa, fd) };
        errdefer c.conn.deinit();
        try v.clients.append(v.gpa, c);
        return c;
    }

    // ── windows ──────────────────────────────────────────────────────────────────────────────

    /// A window with its first picture.
    pub fn show(v: *Server, w: *Window) void {
        v.windows.append(v.gpa, w) catch return w.surface.client.conn.outOfMemory();
        w.shown = true;
        w.minimized = false;
        w.desk = v.desk;
        v.join(w);
        v.raise(w);
        v.scene.appear(v, w);
    }

    /// A window and its dialogs are on one workspace: that of the window they hang on, if it is
    /// open. A dialog may come first, or be given to another window later.
    pub fn join(v: *Server, w: *Window) void {
        var at = w.over;
        while (at) |up| : (at = up.over) if (up.shown) break;
        const n = if (at) |up| up.desk else w.desk;
        if (at == null and !w.shown) return;
        for (v.windows.items) |other| if (other.desk != n and other.isUnder(w)) {
            other.desk = n;
            other.tell();
        };
        if (v.in_use) |now| if (!v.visible(now)) v.use(v.next());
    }

    pub fn hide(v: *Server, w: *Window) void {
        const i = std.mem.findScalar(*Window, v.windows.items, w) orelse return;
        if (v.places) |*places| if (w.over == null) if (w.lastPlace()) |r| places.keep(v.gpa, w.app_id, .{ r.x0, r.y0 }, .{ r.width(), r.height() });
        _ = v.windows.orderedRemove(i);
        v.focus.walkWithout(w);
        v.scene.forget(w);
        if (v.shell) |*s| s.gone(w);
        w.shown = false;
        if (v.in_use == w) {
            v.in_use = null;
            w.active = false;
            // A dialog hands back to its window, anything else to the one used before.
            const up = w.over;
            v.use(if (up != null and v.visible(up.?)) up else v.next());
        }
        v.changed();
    }

    /// Whether a window is in sight, but for others in front of it.
    pub fn visible(v: *const Server, w: *const Window) bool {
        if (w.kind == .layer) return w.shown;
        return w.shown and !w.minimized and !v.bare and w.desk == v.desk;
    }

    /// Takes a window up, wherever it is, and gives it the keys.
    pub fn raise(v: *Server, w: *Window) void {
        if (!w.shown or w.kind != .window) return;
        v.unhide(w);
        // Its window and the dialogs come along: a dialog is never under the window it is for.
        const top = w.root();
        for ([_]bool{ false, true }) |own| {
            var left = v.windows.items.len;
            var i: usize = 0;
            while (left > 0) : (left -= 1) {
                const at = v.windows.items[i];
                if (at.root() == top and at.isUnder(w) == own) {
                    _ = v.windows.orderedRemove(i);
                    v.windows.appendAssumeCapacity(at);
                } else i += 1;
            }
        }
        if (if (w.xwin) |x| x.takesKeys() and !x.quiet else true) v.use(w);
        v.changed();
    }

    /// Brings it into sight: its workspace is shown, and nothing is out of the way any more.
    fn unhide(v: *Server, w: *Window) void {
        const was = v.bare or w.minimized or w.desk != v.desk;
        const bare = v.bare;
        v.bare = false;
        v.desk = w.desk;
        for (v.windows.items) |other| {
            const back = other.root() == w.root() and other.minimized;
            if (back) other.minimized = false;
            if (back or bare) v.scene.appear(v, other);
        }
        if (was) v.tellAll();
    }

    /// Everyone hears whether they are in sight.
    fn tellAll(v: *Server) void {
        for (v.windows.items) |w| w.tell();
        v.changed();
    }

    /// The window that comes into use when the last one goes: the highest in sight.
    fn next(v: *const Server) ?*Window {
        var i = v.windows.items.len;
        while (i > 0) {
            i -= 1;
            const w = v.windows.items[i];
            if (v.visible(w) and (if (w.xwin) |x| x.takesKeys() else true)) return w;
        }
        return null;
    }

    pub fn use(v: *Server, to: ?*Window) void {
        if (to) |w| {
            v.uses += 1;
            w.used = v.uses;
        }
        if (v.in_use == to) return;
        if (v.in_use) |old| {
            old.active = false;
            old.tell();
        }
        v.in_use = to;
        if (to) |w| {
            w.active = true;
            w.tell();
        }
        v.changed();
    }

    /// The window in use.
    pub fn activeWindow(v: *const Server) ?*Window {
        return v.in_use;
    }

    /// What is at a place on the screen, in units.
    pub fn under(v: *Server, x: f64, y: f64) ?Under {
        if (v.lock.on) return if (v.lock.window) |w| if (w.pick(x, y)) |hit| .{ .app = hit } else null else null;
        // The screen is only a picture then.
        if (v.capture.on) return if (Capture.pick(v, x, y)) |hit| .{ .app = hit } else null;
        if (v.layerUnder(.overlay, x, y)) |hit| return .{ .app = hit };
        var j = v.loose.items.len;
        while (j > 0) {
            j -= 1;
            if (v.loose.items[j].shown) if (v.loose.items[j].pick(x, y)) |hit| return .{ .app = hit };
        }
        const top = v.topAt();
        var i = v.windows.items.len;
        while (true) {
            if (i == top) if (v.layerUnder(.top, x, y)) |hit| return .{ .app = hit };
            if (i == 0) break;
            i -= 1;
            const w = v.windows.items[i];
            if (!v.visible(w)) continue;
            if (w.pick(x, y)) |hit| return .{ .app = hit };
            if (w.pickOurs(x, y)) |ours| return .{ .ours = ours };
        }
        for ([_]layer_mod.Level{ .bottom, .background }) |level| if (v.layerUnder(level, x, y)) |hit| return .{ .app = hit };
        return null;
    }

    /// The surface at a place on the screen, in units.
    pub fn pick(v: *Server, x: f64, y: f64) ?Hit {
        return switch (v.under(x, y) orelse return null) {
            .app => |hit| hit,
            .ours => null,
        };
    }

    /// The height of the title bars we draw, in units.
    pub fn barHeight(v: *const Server) i32 {
        return v.scene.style.bar.height;
    }

    /// Puts on another design.
    pub fn wear(v: *Server, style: *const Style) void {
        const taller = style.bar.height != v.scene.style.bar.height;
        v.scene.wear(v, style);
        v.focus.follow_after = if (style.keys.follow_mouse) style.keys.after else null;
        // Title bars of another height leave the apps another size.
        if (taller) for (v.windows.items) |w| w.tell();
    }

    /// What the person chose counts from now on: over the design, at this hour of the day.
    pub fn choose(v: *Server, c: *const Choices, design: *const Style, hour: u5) void {
        const style = c.over(design, hour);
        if (!std.meta.eql(style, v.scene.style)) v.wear(&style);
        v.rest.wants = c.rest;
        v.lock.wants = c.lock;
        const f = &v.focus;
        f.snaps = c.snap;
        f.double_after = c.mouse.double;
        const body: @TypeOf(v.cursors.body) = switch (c.mouse.pointer) {
            inline else => |is| @field(@TypeOf(v.cursors.body), @tagName(is)),
        };
        if (body != v.cursors.body) {
            v.cursors.become(v.gpa, v.cursors.scale, body);
            f.cursor_version += 1;
            v.changed();
        }
        f.own = .{ .search = .read(c.keys.search), .desktop = .read(c.keys.desktop), .settings = .read(c.keys.settings), .clipboard = .read(c.keys.clipboard), .lock = .read(c.keys.lock), .capture = .read(c.keys.capture) };
        f.setRepeat(v, c.keyboard.rate, c.keyboard.delay);
        v.scene.write(v, &c.text);
        const wants = c.wallpaper(style.look == .day);
        if (!std.meta.eql(wants, v.scene.wants)) {
            v.scene.wants = wants;
            v.changed();
        }
    }

    /// The screen has another size, scale or beat from now on.
    pub fn reshape(v: *Server, to: screen_mod.Shape) Allocator.Error!void {
        const old = v.screen.shape();
        if (std.meta.eql(old, to)) return;
        v.focus.dropDrag(v);
        v.capture.end(v);
        v.capture.drop();
        try v.screen.become(to);
        v.scene.resized(v);
        v.cursors.become(v.gpa, to.scale, v.cursors.body);
        if (v.app_cursor) |*image| image.deinit(v.gpa);
        v.app_cursor = null;
        v.focus.cursor_version += 1;
        // The same place, in units.
        const per = @as(f64, @floatFromInt(to.scale)) / @as(f64, @floatFromInt(old.scale));
        const at = [2]f64{ v.pointer[0] * per, v.pointer[1] * per };
        for (v.clients.items) |c| c.screenChanged();
        v.arrangeLayers();
        v.lock.resized(v);
        const area = v.work();
        for (v.windows.items) |w| {
            if (w.before) |b| {
                const moved = w.settle(b, area);
                w.before = .of(moved[0], moved[1], b.width(), b.height());
            } else if (w.goal.mode == .normal) w.x, w.y = w.settle(w.place(), area);
            w.tell();
        }
        v.setPointer(v.time, at);
        v.changed();
    }

    /// The part of the screen windows may fill, in units.
    pub fn work(v: *const Server) Rect {
        return v.free;
    }

    /// The same for windows that choose their own place: they stay off the dock too.
    pub fn yard(v: *const Server) Rect {
        var r = v.free;
        if (v.shell) |*s| if (s.dock.width > 0) {
            r.y1 = @max(r.y0, @min(r.y1, v.screen.logical().y1 - s.dock.keep));
        };
        return r;
    }

    pub fn screenPixels(v: *const Server) [2]i32 {
        return .{ @intCast(v.screen.width), @intCast(v.screen.height) };
    }

    // ── layers ───────────────────────────────────────────────────────────────────────────────

    /// A layer's commit counts.
    pub fn layerCame(v: *Server, w: *Window, state: layer_mod.State) void {
        const was = w.layer.state;
        w.layer.state = state;
        if (w.surface.picture == null) {
            // As for a window: the first commit asks for a size, a later one hides it.
            if (w.shown) return w.reset();
            if (!w.started) {
                v.layers.append(v.gpa, w) catch return w.surface.client.conn.outOfMemory();
                w.started = true;
                w.tell();
            }
        }
        const first = !w.shown and w.surface.picture != null;
        const in = w.inner();
        const same = std.meta.eql(was, state) and w.size[0] == in.width() and w.size[1] == in.height();
        if (same and !first and w.shown) return;
        if (first) w.shown = true;
        w.size = .{ in.width(), in.height() };
        // The older ones of a level stay below.
        std.sort.insertion(*Window, v.layers.items, {}, lower);
        v.arrangeLayers();
        if (first) v.scene.appear(v, w);
    }

    fn lower(_: void, a: *Window, b: *Window) bool {
        return @backingInt(a.layer.state.level) < @backingInt(b.layer.state.level);
    }

    /// The layer ends, or starts again.
    pub fn dropLayer(v: *Server, w: *Window) void {
        const i = std.mem.findScalar(*Window, v.layers.items, w) orelse return;
        _ = v.layers.orderedRemove(i);
        w.shown = false;
        v.arrangeLayers();
    }

    /// A menu of an X11 app has a picture, or a new one.
    pub fn looseCame(v: *Server, w: *Window) void {
        if (w.surface.picture == null or w.shown) return v.changed();
        v.loose.append(v.gpa, w) catch return w.surface.client.conn.outOfMemory();
        w.shown = true;
        v.changed();
    }

    pub fn dropLoose(v: *Server, w: *Window) void {
        const i = std.mem.findScalar(*Window, v.loose.items, w) orelse return;
        _ = v.loose.orderedRemove(i);
        w.shown = false;
        v.changed();
    }

    fn arrangeLayers(v: *Server) void {
        v.changed();
        const left = layer_mod.arrange(v.layers.items, v.screen.logical());
        if (std.meta.eql(left, v.free)) return;
        v.free = left;
        for (v.windows.items) |w| switch (w.want.mode()) {
            .maximized, .tiled => w.tell(),
            .normal, .fullscreen => {},
        };
    }

    /// Where the top layers lie: right below the window with this number. That is all windows, but if
    /// the highest one fills the whole screen, or is a dialog of one that does: a film hides the panel.
    pub fn topAt(v: *const Server) usize {
        const all = v.windows.items.len;
        const highest = v.next() orelse return all;
        var top = all;
        var at: ?*const Window = highest;
        while (at) |w| : (at = w.over) {
            if ((w.goal.mode == .fullscreen or w.dress.swap != null) and v.visible(w)) top = std.mem.findScalar(*Window, v.windows.items, @constCast(w)) orelse all;
        }
        return top;
    }

    fn layerUnder(v: *const Server, level: layer_mod.Level, x: f64, y: f64) ?Hit {
        var i = v.layers.items.len;
        while (i > 0) {
            i -= 1;
            const w = v.layers.items[i];
            if (w.shown and w.layer.state.level == level) if (w.pick(x, y)) |hit| return hit;
        }
        return null;
    }

    /// The layer that wants the keys: the highest, and of those the newest. One under the windows gets none.
    pub fn keyLayer(v: *const Server) ?*Window {
        var i = v.layers.items.len;
        while (i > 0) {
            i -= 1;
            const w = v.layers.items[i];
            const s = &w.layer.state;
            if (w.shown and s.keys and (s.level == .top or s.level == .overlay)) return w;
        }
        return null;
    }

    /// What a menu should stay inside: that of a window that leaves the panel its room does so too.
    pub fn roomFor(v: *const Server, menu: *const Window) Rect {
        const w = menu.surface.topWindow() orelse return v.free;
        return if (w.kind == .layer or w.goal.mode == .fullscreen) v.screen.logical() else v.free;
    }

    // ── places ───────────────────────────────────────────────────────────────────────────────

    /// Where a window belongs, with its title bar. For a normal one only the size counts; empty: as
    /// large as its app likes.
    pub fn placeOf(v: *const Server, w: *const Window) Rect {
        return switch (w.want.mode()) {
            .fullscreen => v.screen.logical(),
            .maximized => arrange.fill(v.work(), w.outerLimits().max, if (w.before) |b| b else if (w.placed and w.goal.mode == .normal) w.place() else null),
            .tiled => arrange.zone(w.want.tile, v.work(), v.splits[w.desk]),
            .normal => if (w.pulled) |q| q.place else if (w.before) |b| b else if (w.goal.mode == .normal and w.size[0] > 0) w.place() else .{},
        };
    }

    /// Where a new window of this size goes.
    pub fn placeFor(v: *Server, w: *const Window, size: [2]i32) [2]i32 {
        const area = v.yard();
        if (w.xwin) |x| if (x.wish(true, size)) |at| return at;
        if (w.over) |up| if (up.shown) {
            const on = up.place();
            const spot: Rect = .of(on.x0 +| @divFloor(on.width() -| size[0], 2), on.y0 +| @divFloor(on.height() -| size[1], 2), size[0], size[1]);
            return .{
                @max(area.x0, @min(spot.x0, area.x1 -| size[0])),
                @max(area.y0, @min(spot.y0, area.y1 -| size[1])),
            };
        };
        if (v.places) |*places| if (places.of(v.gpa, w.app_id, size)) |at| again: {
            // Where it was, as far as the screen goes; but not exactly over another window.
            const x = @max(area.x0, @min(at[0], area.x1 -| size[0]));
            const y = @max(area.y0, @min(at[1], area.y1 -| size[1]));
            for (v.windows.items) |other| if (other != w and v.visible(other) and @abs(other.x - x) < 24 and @abs(other.y - y) < 24) break :again;
            return .{ x, y };
        };
        if (w.xwin) |x| if (x.wish(false, size)) |at| return at;
        var others: [12]Rect = undefined;
        const near = others[0..v.placesOf(w, &others)];
        return window_mod.findPlace(area, size[0], size[1], near);
    }

    /// The places of the highest other windows in sight, the highest last.
    pub fn placesOf(v: *const Server, w: *const Window, into: []Rect) usize {
        var n: usize = 0;
        var i = v.windows.items.len;
        while (i > 0 and n < into.len) {
            i -= 1;
            const other = v.windows.items[i];
            if (other == w or !v.visible(other)) continue;
            into[n] = other.place();
            n += 1;
        }
        std.mem.reverse(Rect, into[0..n]);
        return n;
    }

    /// The window ends: its dialogs hang on what it hung on.
    pub fn orphan(v: *Server, w: *Window) void {
        if (w.xwin != null) {
            for (v.windows.items) |other| if (other.over == w) {
                other.over = w.over;
            };
            return;
        }
        for (w.surface.client.conn.objects.items) |o| {
            if (o.interface != &p.xdg_surface.interface or o.data != .surface) continue;
            const other = o.data.surface.window orelse continue;
            if (other.over == w) other.over = w.over;
        }
    }

    // ── what keys and title bars ask for ─────────────────────────────────────────────────────

    pub fn act(v: *Server, action: shortcuts.Action) void {
        v.focus.closeMenus(v);
        switch (action) {
            .capture, .panel, .lock => unreachable,
            .go => |n| return v.goTo(n),
            .step => |way| return v.goTo(v.beside(way) orelse return),
            .bare => {
                if (!v.bare) for (v.windows.items) |w| v.scene.vanish(v, w, .away);
                v.bare = !v.bare;
                if (!v.bare) for (v.windows.items) |w| v.scene.appear(v, w);
                v.use(v.next());
                return v.tellAll();
            },
            .walk => |how| return v.focus.walk(v, how.back, how.same_app),
            .kill => return v.focus.startKill(v),
            else => {},
        }
        const w = v.in_use orelse return;
        switch (action) {
            .tile => |side| if (w.resizable() and !w.want.fullscreen) {
                var to = w.want;
                // From the whole screen it starts anew.
                to.tile = arrange.combine(if (to.maximized) .{} else to.tile, side);
                to.maximized = false;
                w.become(to, null);
            },
            .maximize => v.toggleMaximized(w),
            .restore => w.become(.{}, null),
            .fullscreen => if (w.resizable() or w.want.fullscreen) {
                var to = w.want;
                to.fullscreen = !to.fullscreen;
                w.become(to, null);
            },
            .minimize => v.minimize(w),
            .close => v.close(w),
            .send => |n| v.sendTo(w, n),
            .take => |way| if (v.beside(way)) |n| {
                v.sendTo(w, n);
                v.raise(w);
            },
            .beside => |way| if (v.neighbour(w, way)) |to| v.raise(to),
            else => unreachable,
        }
    }

    pub fn toggleMaximized(_: *Server, w: *Window) void {
        if (w.want.fullscreen or !w.resizable()) return;
        w.become(.{ .maximized = !w.want.maximized }, null);
    }

    /// Asks the app to close it. It may ask back, or do nothing.
    pub fn close(_: *Server, w: *Window) void {
        if (w.xwin) |x| return x.close();
        w.surface.client.conn.send(p.xdg_toplevel, w.toplevel_id, .{ .close = .{} });
    }

    /// Out of sight, with its dialogs, until it is raised again.
    pub fn minimize(v: *Server, w: *Window) void {
        if (!w.shown or w.minimized) return;
        for (v.windows.items) |other| if (other.root() == w.root()) {
            v.scene.vanish(v, other, .away);
            other.minimized = true;
            other.tell();
        };
        v.use(v.next());
        v.changed();
    }

    pub fn goTo(v: *Server, n: u8) void {
        if (n >= v.desks or (n == v.desk and !v.bare)) return;
        v.desk = n;
        v.bare = false;
        v.use(v.next());
        v.tellAll();
    }

    /// So many workspaces from now on. The windows of those that go move to the last one.
    pub fn setDesks(v: *Server, count: u8) void {
        v.desks = count;
        const last = count - 1;
        for (v.windows.items) |w| if (w.desk > last) {
            w.desk = last;
            w.tell();
        };
        if (v.desk > last) v.goTo(last);
        v.changed();
    }

    /// Moves a window and its dialogs to a workspace.
    pub fn sendTo(v: *Server, w: *Window, n: u8) void {
        if (n >= v.desks or n == w.desk) return;
        for (v.windows.items) |other| if (other.root() == w.root()) {
            other.desk = n;
            other.tell();
        };
        if (v.in_use) |now| if (!v.visible(now)) v.use(v.next());
        v.changed();
    }

    /// The workspace beside this one. They lie in one row, without a way round.
    fn beside(v: *const Server, way: shortcuts.Way) ?u8 {
        return switch (way) {
            .left => if (v.desk > 0) v.desk - 1 else null,
            .right => if (v.desk + 1 < v.desks) v.desk + 1 else null,
            .up, .down => null,
        };
    }

    /// The nearest window to one side.
    fn neighbour(v: *const Server, w: *const Window, way: shortcuts.Way) ?*Window {
        const from = middle(w.place());
        var best: ?*Window = null;
        var least: i64 = std.math.maxInt(i64);
        for (v.windows.items) |other| {
            if (other == w or !v.visible(other)) continue;
            const to = middle(other.place());
            const dx = to[0] - from[0];
            const dy = to[1] - from[1];
            const along, const across = switch (way) {
                .left => .{ -dx, dy },
                .right => .{ dx, dy },
                .up => .{ -dy, dx },
                .down => .{ dy, dx },
            };
            if (along <= 0) continue;
            // What lies straight ahead comes before what is nearer but off to the side.
            const away = along + 2 * @as(i64, @intCast(@abs(across)));
            if (away < least) {
                least = away;
                best = other;
            }
        }
        return best;
    }

    fn middle(r: Rect) [2]i64 {
        return .{ @divFloor(@as(i64, r.x0) + r.x1, 2), @divFloor(@as(i64, r.y0) + r.y1, 2) };
    }

    /// Where the halves meet on this workspace was pulled: every half and quarter follows.
    pub fn resplit(v: *Server, to: arrange.Split) void {
        if (std.meta.eql(v.splits[v.desk], to)) return;
        v.splits[v.desk] = to;
        v.tellTiled();
    }

    pub fn tellTiled(v: *Server) void {
        for (v.windows.items) |w| if (w.desk == v.desk and w.want.mode() == .tiled) w.tell();
    }

    /// Ends an app that hangs.
    pub fn cutOff(v: *Server, c: *Client) void {
        if (v.end_app) |end| end(c.conn.fd);
        c.conn.reason = "ended by hand";
        c.conn.ended = true;
        v.changed();
    }

    // ── coming to the front ──────────────────────────────────────────────────────────────────

    /// A ticket with which an app can bring another one's window to the front.
    pub fn ticket(v: *Server, buf: *[32]u8, good: bool) []const u8 {
        // Hard to guess: an app must not take the front with a made-up one.
        var random: [12]u8 = undefined;
        _ = std.os.linux.getrandom(&random, random.len, 0);
        const text = std.fmt.bufPrint(buf, "ryo-{x}", .{&random}) catch unreachable;
        if (good) {
            v.tickets[v.next_ticket] = std.hash.Wyhash.hash(0, text) | 1;
            v.next_ticket = (v.next_ticket + 1) % v.tickets.len;
        }
        return text;
    }

    pub fn useTicket(v: *Server, text: []const u8) bool {
        const want = std.hash.Wyhash.hash(0, text) | 1;
        for (&v.tickets) |*t| if (t.* == want) {
            t.* = 0;
            return true;
        };
        return false;
    }

    // ── the cursor ───────────────────────────────────────────────────────────────────────────

    /// The mouse went this far, in units.
    pub fn movePointer(v: *Server, time: u32, by: [2]f64) void {
        if (!v.rest.moved(v, by)) return;
        const per = @as(f64, @floatFromInt(v.screen.scale)) / 120;
        v.focus.moved(time, by);
        const to = v.focus.held(v, .{ v.pointer[0] / per + by[0], v.pointer[1] / per + by[1] });
        if (to) |at| v.setPointer(time, .{ at[0] * per, at[1] * per });
        v.focus.endFrame();
    }

    /// A tablet: a place, from 0 to 1 each way.
    pub fn placePointer(v: *Server, time: u32, at: [2]f64) void {
        const per = @as(f64, @floatFromInt(v.screen.scale)) / 120;
        const want = [2]f64{ at[0] * @as(f64, @floatFromInt(v.screen.width)) / per, at[1] * @as(f64, @floatFromInt(v.screen.height)) / per };
        if (!v.rest.moved(v, .{ want[0] - v.pointer[0] / per, want[1] - v.pointer[1] / per })) return;
        if (v.focus.held(v, want)) |to| v.setPointer(time, .{ to[0] * per, to[1] * per });
        v.focus.endFrame();
    }

    pub fn scroll(v: *Server, time: u32, how: @import("focus.zig").Scroll) void {
        if (!v.rest.eats(v)) v.focus.scroll(time, how);
    }

    /// Puts the mouse at a place, in pixels.
    pub fn setPointer(v: *Server, time: u32, to: [2]f64) void {
        const was = v.pointer;
        // The last pixel still shows the tip.
        v.pointer = .{
            std.math.clamp(to[0], 0, @as(f64, @floatFromInt(v.screen.width - 1))),
            std.math.clamp(to[1], 0, @as(f64, @floatFromInt(v.screen.height - 1))),
        };
        if (@floor(was[0]) != @floor(v.pointer[0]) or @floor(was[1]) != @floor(v.pointer[1])) v.changed();
        v.focus.aim(v, time);
        v.focus.hover(v);
    }

    pub fn pointerUnits(v: *const Server) [2]f64 {
        const per = 120 / @as(f64, @floatFromInt(v.screen.scale));
        return .{ v.pointer[0] * per, v.pointer[1] * per };
    }

    /// The cursor's picture now, or null while it is hidden. It changed if `focus.cursor_version`
    /// did, and is good until then.
    pub fn cursorImage(v: *Server) Allocator.Error!?*const cursor_mod.Image {
        switch (v.focus.cursor) {
            .hidden => return null,
            .kind => |kind| return try v.cursors.get(v.gpa, kind),
            .surface => |c| {
                const units = c.surface.size() orelse return null;
                // No cursor is that large.
                if (units[0] > 512 or units[1] > 512) return null;
                if (v.app_cursor != null and v.app_cursor_version == v.focus.cursor_version) return &v.app_cursor.?;
                const pic = &c.surface.picture.?;
                const pixels = pic.toMemory(v.gpa) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else null;
                defer v.gpa.free(pixels);
                const image: cursor_mod.Image = try .of(v.gpa, pixels, .{ pic.width, pic.height }, units, c.tip, v.screen.scale);
                if (v.app_cursor) |*old| old.deinit(v.gpa);
                v.app_cursor = image;
                v.app_cursor_version = v.focus.cursor_version;
                return &v.app_cursor.?;
            },
        }
    }

    // ── turns ────────────────────────────────────────────────────────────────────────────────

    /// The end of a turn: answers, a new picture if one is due, and goodbye to apps that ended.
    /// With `may_draw` false the picture waits, for a later turn or another moment. True: the
    /// painter has a new picture, to be handed over.
    pub fn settle(v: *Server, may_draw: bool) bool {
        if (v.screen.card) |card| card.settle();
        v.advance();
        v.lock.work(v);
        v.rest.work(v);
        // Before the picture, so an app that ended isn't in it.
        v.reap();
        v.focus.settle(v);
        v.scene.spare(v);
        for (v.clients.items) |c| v.configure(c);
        const drew = may_draw and !v.rest.dark() and v.screen.pace.draw();
        // Without memory for a picture the old one stays, and the next beat tries again.
        v.failed = null;
        if (drew) {
            v.draw() catch |err| {
                v.failed = err;
                v.changed();
            };
            // A window in the hand is asked for its next size now. When the picture is shown, apps begin with
            // their next one, and then they know.
            v.pictures += 1;
            for (v.clients.items) |c| v.configure(c);
        }
        if (v.shell) |*s| s.tell(v);
        // Before the keys: they are for the window that has them there.
        if (v.x11) |m| m.settle();
        for (v.clients.items) |c| c.conn.flush();
        v.reap();
        return drew;
    }

    /// Commits that waited for the card count now, if it is done.
    fn advance(v: *Server) void {
        var i: usize = 0;
        while (i < v.in_line.items.len) {
            const s = v.in_line.items[i];
            if (s.advance()) {
                i += 1;
                continue;
            }
            // Counting may have taken it, or others, out of the list.
            if (std.mem.findScalar(*Surface, v.in_line.items, s)) |at| _ = v.in_line.orderedRemove(at);
        }
        for (v.windows.items) |w| if (w.pair) |*pair| if (pair.waitsFor(v.time) == .go) w.letPairGo();
        for (v.windows.items) |w| if (w.pair == null) if (w.meetsIn(v.time)) |left| if (left == 0) w.meet();
    }

    /// Adds what the commits in line wait for to `fds`. True: one of them is finished since the last
    /// `settle`, so there is something to do and no time to sleep.
    pub fn waitsFor(v: *Server, gpa: Allocator, fds: *std.ArrayList(std.os.linux.pollfd)) Allocator.Error!bool {
        var ready = false;
        for (v.in_line.items) |s| if (s.waitsFor()) |fd| {
            try fds.append(gpa, .{ .fd = fd, .events = std.os.linux.POLL.IN, .revents = 0 });
        } else {
            ready = true;
        };
        for (v.windows.items) |w| if (w.pair) |*pair| switch (pair.waitsFor(v.time)) {
            .go => ready = true,
            .fd => |fd| try fds.append(gpa, .{ .fd = fd, .events = std.os.linux.POLL.IN, .revents = 0 }),
            .millis => {},
        };
        if (v.x11) |m| try m.share.polls(gpa, fds);
        return ready;
    }

    /// How long until something is due that nobody will tell us about, in milliseconds.
    pub fn due(v: *Server, now: u32) ?u32 {
        var least = v.focus.due(now);
        if (v.capture.due(now)) |left| least = @min(least orelse left, left);
        if (v.lock.due(now)) |left| least = @min(least orelse left, left);
        if (v.rest.due(v)) |left| least = @min(least orelse left, left);
        if (v.x11) |m| if (m.due(now)) |left| {
            least = @min(least orelse left, left);
        };
        for (v.windows.items) |w| if (w.pair) |*pair| {
            const left = pair.until -% now;
            least = @min(least orelse left, if (left > 1 << 31) 0 else left);
        } else if (w.meetsIn(now)) |left| {
            least = @min(least orelse left, left);
        };
        return least;
    }

    fn configure(_: *Server, c: *Client) void {
        if (c.x11) |m| return m.configure();
        if (!c.news) return;
        c.news = false;
        for (c.conn.objects.items) |o| if (o.data == .surface and (o.interface == &p.xdg_surface.interface or o.interface == &p.zwlr_layer_surface_v1.interface or o.interface == &p.ext_session_lock_surface_v1.interface)) {
            (o.data.surface.window orelse continue).configure() catch return c.conn.outOfMemory();
        };
    }

    fn reap(v: *Server) void {
        var i = v.clients.items.len;
        while (i > 0) {
            i -= 1;
            const c = v.clients.items[i];
            if (!c.conn.ended) continue;
            c.conn.flush();
            if (v.log) |log| log(c.conn.reason);
            _ = v.clients.swapRemove(i);
            c.destroy();
        }
    }

    fn draw(v: *Server) !void {
        const painter = &v.screen.painter;
        if (v.screen.card) |card| {
            card.cursor = if (!card.draws_cursor) null else if (try v.cursorImage()) |image| .{
                .image = image,
                .version = v.focus.cursor_version,
                .x = @intFromFloat(v.pointer[0]),
                .y = @intFromFloat(v.pointer[1]),
            } else null;
            v.drawWith(card) catch |err| {
                if (err != error.Lost) return err;
                // It crashed, most likely under an app. Once more from the start; then it is over.
                if (v.log) |log| log("the graphics card crashed and was started again");
                try card.restart();
                v.capture.end(v);
                v.capture.drop();
                v.scene.crashed(v);
                try v.drawWith(card);
            };
        } else {
            try v.scene.collect(v, painter.begin());
            try painter.paint();
        }
        v.lock.drawn = v.lock.covered;
        if (v.lock.covered) {
            // The apps wait: nobody sees them.
            if (v.lock.window) |w| w.drawn();
        } else {
            for (v.windows.items) |w| if (v.visible(w)) w.drawn();
            for (v.layers.items) |w| if (w.shown) w.drawn();
            for (v.loose.items) |w| if (w.shown) w.drawn();
        }
        if (v.focus.cursor == .surface) v.focus.cursor.surface.surface.drawn();
        v.capture.drew(v) catch |err| if (v.log) |log| log(if (err == error.OutOfMemory) "no memory for a picture of the screen" else "the graphics card gave no picture of the screen");
        v.scene.drawn(v);
    }

    fn drawWith(v: *Server, card: *Card) !void {
        const painter = &v.screen.painter;
        try v.scene.collect(v, painter.begin());
        painter.look() catch |err| {
            card.spoil();
            return err;
        };
        card.note(&painter.damage);
        try card.draw(painter);
    }

    /// The last picture is on the screen now: apps may draw their next one.
    pub fn shown(v: *Server, now: u64) void {
        if (!v.screen.pace.shown()) return;
        const ms: u32 = @truncate(now / std.time.ns_per_ms);
        v.shown_count += 1;
        v.lock.shown();
        const F = more.wp_presentation_feedback;
        const seconds = now / std.time.ns_per_s;
        for (v.clients.items) |c| {
            for (c.due_feedbacks.items) |id| {
                for (c.outputs.items) |output| c.conn.send(F, id, .{ .sync_output = .{ .output = output } });
                c.conn.send(F, id, .{ .presented = .{
                    .tv_sec_hi = @truncate(seconds >> 32),
                    .tv_sec_lo = @truncate(seconds),
                    .tv_nsec = @intCast(now % std.time.ns_per_s),
                    .refresh = @intCast(v.screen.period),
                    .seq_hi = @truncate(v.shown_count >> 32),
                    .seq_lo = @truncate(v.shown_count),
                    .flags = F.Kind.vsync,
                } });
                c.conn.delete(id);
            }
            c.due_feedbacks.clearRetainingCapacity();
            for (c.due.items) |id| {
                c.conn.send(p.wl_callback, id, .{ .done = .{ .callback_data = ms } });
                c.conn.delete(id);
            }
            c.due.clearRetainingCapacity();
        }
    }
};
