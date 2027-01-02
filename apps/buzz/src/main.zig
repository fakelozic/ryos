//! buzz: a small file manager. Everyday folders at the side, or the folder above; type to find;
//! nothing is ever lost.

const std = @import("std");
const zui = @import("zui");
const about = @import("about.zig");
const app_mod = @import("app.zig");
const apps_mod = @import("apps.zig");
const ask = @import("ask.zig");
const parent = @import("parent.zig");
const portal = @import("portal.zig");
const details = @import("details.zig");
const drag_mod = @import("drag.zig");
const facts = @import("facts.zig");
const draw_mod = @import("draw.zig");
const Scene = @import("scene.zig").Scene;
const recent = @import("recent.zig");
const Share = zui.dbus.files.Share;
const fs = @import("shared").fs;
const arguments = @import("arguments.zig");
const icons_mod = @import("icons.zig");
const icon_theme = @import("shared").icon_theme;
const jobs = @import("jobs.zig");
const list = @import("list.zig");
const look = @import("look.zig");
const Pane = @import("pane.zig").Pane;
const places_mod = @import("places.zig");
const Counts = @import("counts.zig").Counts;
const Kept = @import("kept.zig").Kept;
const Starred = @import("starred.zig").Starred;
const drives_mod = @import("drives.zig");
const Drives = drives_mod.Watcher;
const Pinned = @import("pinned.zig").Pinned;
const thumbs_mod = @import("thumbs.zig");
const Thumbs = thumbs_mod.Thumbs;
const trash_mod = @import("shared").trash;
const Types = @import("types.zig").Types;

const text = zui.text;
const surface = zui.surface;
const input = zui.input;
const sys = zui.os.sys;
const linux = std.os.linux;
const zoom_mod = @import("zoom.zig");
const archive = @import("archive.zig");
const cwd = linux.AT.FDCWD;
const ms = std.time.ns_per_ms;

/// Less memory in every thread (see `zui.os.signal_stack_size`).
pub const std_options: std.Options = .{ .enable_segfault_handler = false, .allow_stack_tracing = false, .signal_stack_size = zui.os.signal_stack_size };

const watched = linux.IN.CREATE | linux.IN.DELETE | linux.IN.MOVED_FROM | linux.IN.MOVED_TO | linux.IN.CLOSE_WRITE | linux.IN.ATTRIB | linux.IN.DELETE_SELF | linux.IN.MOVE_SELF | linux.IN.ONLYDIR;

/// A paste under way. Another app may take its time over it, so it comes in over several passes of
/// the loop while the window goes on.
const Paste = struct {
    /// The folder that was open when it was asked for: files land there.
    to: []const u8,
    /// Where text was to go then.
    spot: app_mod.Spot,
    /// What is asked for now, and what has come of it.
    kind: input.clipboard.Kind = .files,
    reading: ?input.clipboard.Reading = null,
    /// `reading` has it all, or nothing where it failed.
    whole: bool = false,
    /// The file addresses, while KDE's mark beside them is read.
    uris: ?input.clipboard.Reading = null,
    /// The clipboard has changed since: nothing more is asked of it, as that would mix one app's
    /// files with another's, and what is on it now stays.
    changed: bool = false,
};

/// Files that another window or app drags over this one.
const Guest = struct {
    /// Which they are, on its way. The app has them in `App.drag` once it is all there.
    reading: ?input.clipboard.Reading = null,
    /// Where they are meanwhile.
    at: [2]f32,
};

pub const Main = struct {
    gpa: std.mem.Allocator,
    env: sys.Environ,
    app: app_mod.App,
    display: *surface.Display,
    seat: *input.Seat,
    clip: input.Clipboard,
    pasting: ?Paste = null,
    /// The loop's slot for the paste's pipe.
    paste_slot: ?usize = null,
    types: *const Types,
    data: []const []const u8,
    config: []const []const u8,
    apps: ?apps_mod.Apps = null,
    exe: [:0]const u8,
    /// The words over the window when another app asks for a file.
    title: ?[:0]const u8 = null,
    window: surface.Toplevel = undefined,
    closing: bool = false,
    /// What it shows, and what was new in it.
    scene: Scene,
    /// Its corners were cut the last time.
    round: bool = false,
    /// Nothing has been drawn yet.
    fresh: bool = true,
    /// The press of the left button that holds what is dragged, as the desktop counts them.
    press: u32 = 0,
    /// The picture the desktop carries with the pointer.
    held: ?surface.Surface = null,
    /// What another window or app drags over this one, until it leaves or is let go.
    guest: ?Guest = null,
    /// The loop's slot for the pipe that says which files those are.
    guest_slot: ?usize = null,
    /// Hands files to apps in a sandbox. Null in tests: it talks to the person's own bus.
    share: ?Share = null,
    /// inotify, what it watches, and when to look after it said something.
    watch: linux.fd_t,
    watching: [2]i32 = @splat(-1),
    watching_above: [2]i32 = @splat(-1),
    /// The folders that files dragged out of a list (Recent, Starred) are in: another window may
    /// move them, and then they leave the list, or bring them back.
    watching_from: [8]i32 = @splat(-1),
    /// The folder in hand, and the one beside it, with a zero after each.
    watched_path: std.ArrayList(u8) = .empty,
    /// Where the folders of the last window's tabs are kept.
    tabs_file: ?[:0]const u8 = null,
    look_at: u64 = 0,
    /// Disks came or went: the places are to be found again.
    other_disks: bool = false,
    was_active: bool = false,
    bell: usize = 0,
    news: usize = 0,
    look: zui.dbus.look.Follow,
    looked: ?usize = null,
    /// Pictures and counts that arrive while the window goes on.
    thumbs: *Thumbs,
    counts: *Counts,
    arrivals: [2]?usize = .{ null, null },
    /// What the search in the folders below found.
    finds: ?usize = null,
    /// The disks that are mounted: which slot says they changed, and the places they give.
    mounts: ?usize = null,
    /// The drives, and what tells of them.
    drives: ?*Drives = null,
    plugged: ?usize = null,
    places: std.heap.ArenaAllocator,
    /// The window edge under the pointer (`xdg_toplevel.ResizeEdge`), or 0.
    edge: u32 = 0,
    /// The window's round corners and its resizing edges.
    /// No line round the window.
    chrome: surface.Chrome = .{ .outline = null },
    /// How much bigger than 100 % everything is drawn (zoom.zig).
    zoom: f32 = 1,
    /// Where the zoom is kept, or null.
    zoom_file: ?[]const u8 = null,
    /// How files are shown, as last kept, and where.
    kept: Kept = .{},
    kept_file: ?[]const u8 = null,
    /// Where the folder is kept in which a file was last chosen for another app, or null.
    chosen_file: ?[:0]const u8 = null,

    pub fn handle(m: *Main, msg: zui.wl.Message) !void {
        _ = try m.display.handle(msg);
        if (try m.window.handle(msg)) |event| switch (event) {
            .close => m.closing = true,
            else => {},
        };
        if (m.held) |*h| _ = try h.handle(msg);
        try m.hearClip(msg);
        if (try m.seat.handle(msg)) |event| try m.take(event);
    }

    pub fn hearClip(m: *Main, msg: zui.wl.Message) !void {
        const was = m.clip.selection;
        try m.clip.handle(msg);
        if (m.clip.selection != was) m.clipChanged();
        if (m.clip.takeDrag()) |e| try m.carried(e);
        if (m.clip.takeIncoming()) |e| try m.visited(e);
    }

    // ── Dragging, into other apps too ──

    /// Has the desktop carry what was just taken hold of, or lets go there of what isn't held here
    /// any more.
    fn handOver(m: *Main) !void {
        const d = if (m.app.drag) |*d| d else {
            m.clip.endDrag();
            if (m.held) |*h| h.deinit();
            m.held = null;
            return;
        };
        if (d.carrier != .new) return;
        d.carrier = .us;
        // The same: they can go to a folder in this window, but not to another app.
        if (d.inside) return;
        var arena: std.heap.ArenaAllocator = .init(m.gpa);
        defer arena.deinit();
        m.offer(arena.allocator(), d) catch |err| switch (err) {
            // Inside the window it goes on as before.
            error.Unsupported, error.OutOfMemory => return,
            else => return err,
        };
        d.carrier = .asked;
    }

    fn offer(m: *Main, a: std.mem.Allocator, d: *const drag_mod.Drag) !void {
        const paths = try a.alloc([:0]const u8, d.things.len);
        var uris: std.Io.Writer.Allocating = .init(a);
        for (d.things, paths) |*t, *path| {
            path.* = t.path;
            uris.writer.print("{s}\r\n", .{try apps_mod.uri(a, t.path)}) catch return error.OutOfMemory;
        }
        // An app in a sandbox may read them, not change them.
        const key = if (m.share) |*s| s.key(a, paths, .read) else null;
        if (m.held) |*h| h.deinit();
        m.held = null;
        var h: surface.Surface = undefined;
        // It is drawn once, so it needs no frames.
        try h.init(m.display, .{ .format = .argb8888, .frame_callbacks = false });
        errdefer h.deinit();
        h.whole = m.window.surface.whole;
        h.fractional_scale = m.window.surface.fractional_scale;
        try m.clip.drag(
            .{ .uris = uris.written(), .text = try std.mem.join(a, "\n", @ptrCast(paths)), .transfer = key },
            .{ .origin = m.window.surface.id, .serial = m.press, .icon = h.id, .move = !d.trashed and !d.stuck },
        );
        const side: u32 = @ceil(draw_mod.held_px * m.zoom);
        h.configure(side, side);
        m.held = h;
        if (m.app.isVirtual() and !d.trashed) m.watchFrom(d.things);
        try m.drawHeld();
    }

    fn drawHeld(m: *Main) !void {
        const h = if (m.held) |*h| h else return;
        if (m.app.drag == null or !h.wantsFrame()) return;
        const frame = try h.begin() orelse return;
        var canvas = frame.canvas();
        canvas.scale = zoom_mod.scaled(frame.scale, m.zoom);
        // Without memory for it nothing is carried in sight until there is some again.
        draw_mod.paintHeld(&m.app, &canvas) catch return;
        try h.present(&frame);
    }

    /// What the desktop says of what it carries for us.
    fn carried(m: *Main, e: input.clipboard.DragEvent) !void {
        const app = &m.app;
        const now = sys.monoNs();
        if (app.drag == null) return;
        switch (e) {
            .over => |o| app.carriedTo(.{ @floatCast(o.x / m.zoom), @floatCast(o.y / m.zoom) }, now),
            .out => app.carriedOff(),
            .action => |x| if (x != .none) {
                app.drag.?.copy = x == .copy;
                app.dirty = true;
            },
            .dropped => _ = app.carriedIn(true, now),
            .ended => _ = app.carriedIn(false, now),
        }
        try m.clip.acceptDrag(app.takes());
    }

    /// What another window or app does with the files it drags over this one.
    fn visited(m: *Main, e: input.clipboard.Incoming) !void {
        const app = &m.app;
        const now = sys.monoNs();
        switch (e) {
            .over => |o| {
                const at: [2]f32 = .{ @floatCast(o.x / m.zoom), @floatCast(o.y / m.zoom) };
                if (m.guest) |*g| g.at = at else m.guest = .{ .at = at, .reading = if (app.free()) m.clip.readIncoming(.uris, 4 << 20) catch null else null };
                if (m.bringing() != null) app.carriedTo(at, now);
            },
            .action => |x| if (m.bringing()) |d| {
                d.sure = x != .none;
                if (d.sure) d.copy = x == .copy;
                app.dirty = true;
            },
            .out => m.endGuest(),
            .dropped => {
                const begun = m.bringing() != null and app.carriedIn(true, now);
                m.endGuest();
                return m.clip.finishIncoming(begun);
            },
        }
        try m.greet();
    }
    /// What is dragged here from elsewhere, once it is known.
    fn bringing(m: *Main) ?*drag_mod.Drag {
        if (m.guest == null) return null;
        return if (m.app.drag) |*d| (if (d.row == null) d else null) else null;
    }
    fn greet(m: *Main) !void {
        if (m.guest != null) try m.clip.acceptIncoming(if (m.bringing()) |d| d.takes() else null);
    }

    /// Takes what has come of the files' addresses, without waiting for more.
    pub fn hearGuest(m: *Main, now: u64) !void {
        const g = if (m.guest) |*g| g else return;
        const r = if (g.reading) |*r| r else return m.greet();
        // One that is too slow, or gone, or brings no files is turned down until it leaves.
        const whole = r.step(now) catch whole: {
            r.got.clearRetainingCapacity();
            break :whole true;
        };
        if (!whole) return;
        defer {
            r.deinit();
            g.reading = null;
        }
        var arena: std.heap.ArenaAllocator = .init(m.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        var paths: std.ArrayList([:0]const u8) = .empty;
        var lines = std.mem.tokenizeAny(u8, r.got.items, "\r\n");
        while (lines.next()) |line| if (try apps_mod.fromUri(a, line)) |path| try paths.append(a, path);
        if (!m.app.welcome(paths.items, now)) return;
        m.app.carriedTo(g.at, now);
        try m.greet();
    }
    pub fn endGuest(m: *Main) void {
        const g = if (m.guest) |*g| g else return;
        if (g.reading) |*r| r.deinit();
        if (m.bringing() != null) {
            m.app.pointer = null;
            m.app.letGo();
            m.app.catchUp();
        }
        m.guest = null;
    }
    /// Has the loop wait for that pipe, if any.
    fn watchGuest(m: *Main, loop: *surface.Loop) !void {
        if (m.guest_slot) |i| loop.remove(i);
        m.guest_slot = null;
        if (m.guest) |*g| if (g.reading) |*r| {
            m.guest_slot = try loop.add(r.fd, linux.POLL.IN);
            loop.wakeAt(r.until);
        };
    }

    /// The pointer's own events while files are dragged. True: they say nothing about the files.
    fn carriedAway(m: *Main, f: *const input.Frame) bool {
        const d = if (m.app.drag) |*d| d else return false;
        // It leaves the window because the desktop has it now.
        if (d.carrier == .asked and (f.left != 0 or f.cancelled)) m.app.carriedOff();
        if (d.carrier != .desktop) return false;
        // The desktop never said that it was over.
        if (f.pressed(input.pointer.button.left)) m.app.letGo();
        return m.app.drag != null;
    }
    fn desktopHas(m: *const Main) bool {
        return if (m.app.drag) |*d| d.carrier == .desktop else false;
    }

    pub fn take(m: *Main, event: input.Event) !void {
        const now = sys.monoNs();
        const dragged = m.app.drag != null;
        switch (event) {
            .key => |*e| {
                // Files being dragged know only Esc.
                if (m.app.drag == null) if (zoom_mod.keyAsks(e)) |asked| return m.setZoom(zoom_mod.next(m.zoom, asked));
                try m.want(m.app.key(e, now));
            },
            .modifiers => |mods| {
                m.app.mods = mods;
                // With Ctrl what is dragged is copied.
                if (m.app.drag != null) m.app.dirty = true;
            },
            // Without the keys Esc and Ctrl can't be heard.
            .focus => |x| if (!x.in and !m.desktopHas()) m.app.letGo(),
            .devices => |d| if (d.cancelled and !m.desktopHas()) m.app.letGo(),
            .pointer => |*f| {
                for (f.buttons()) |b| if (b.pressed and b.code == input.pointer.button.left) {
                    m.press = b.serial;
                };
                if (m.carriedAway(f)) return;
                if (f.left != 0) m.edge = 0;
                if (f.surface != 0) m.edge = if (m.app.holding()) 0 else m.chrome.edgeAt(&m.window, f.x, f.y);
                if (m.edge != 0 and f.pressed(input.pointer.button.left)) {
                    return m.window.resize(m.seat.id, m.seat.lastSerial(), m.edge);
                }
                var g = f.*;
                g.x /= m.zoom;
                g.y /= m.zoom;
                // Ctrl with the wheel zooms, as in Chromium: up is bigger.
                if (m.app.drag == null and m.app.mods.ctrl and g.scroll.steps120[1] != 0) {
                    m.setZoom(zoom_mod.next(m.zoom, if (g.scroll.steps120[1] < 0) .in else .out));
                    g.scroll = .{};
                }
                try m.want(m.app.mouse(&g, now));
                _ = try m.seat.setCursor(input.Shape.forEdge(m.edge) orelse m.app.shape());
                return;
            },
            else => return,
        }
        // Keys change the cursor only while files are dragged, or were until now.
        if (m.app.drag != null or dragged) _ = try m.seat.setCursor(m.app.shape());
    }

    fn setZoom(m: *Main, zoom: f32) void {
        if (zoom == m.zoom) return;
        m.zoom = zoom;
        m.app.closeMenu();
        m.app.hush();
        m.app.dirty = true;
        m.app.say("{d} %", .{zoom_mod.percent(zoom)}, false);
        var buf: [8]u8 = undefined;
        keep(m.zoom_file, std.fmt.bufPrint(&buf, "{d}\n", .{zoom_mod.percent(zoom)}) catch return);
    }

    /// Shows the files as the last window did, whose `file` this is.
    pub fn recall(m: *Main, file: [:0]const u8) void {
        m.kept_file = file;
        if (trash_mod.readWhole(m.gpa, file)) |bytes| {
            defer m.gpa.free(bytes);
            m.kept = .read(bytes);
        }
        m.app.view = m.kept.view;
        m.app.sort = m.kept.sort;
        m.app.here.view = m.kept.view;
        m.app.here.sort = m.kept.sort;
        m.app.art = m.kept.art;
        m.app.row_art = m.kept.row_art;
        m.app.previews = m.kept.preview;
        m.app.wide = m.kept.info;
        m.app.hidden_places = m.kept.hidden;
        if (m.kept.hidden.count() > 0) m.app.places_old = true;
    }

    /// Keeps the folders of the tabs for a later window, which can open them again. One folder alone is
    /// nothing to bring back, and leaves what an earlier window kept.
    pub fn keepTabs(m: *Main) void {
        const tabs = m.app.tabs.items;
        if (m.tabs_file == null or tabs.len == 1 and tabs[0].other() == null) return;
        var out: std.Io.Writer.Allocating = .init(m.gpa);
        defer out.deinit();
        for (tabs) |t| out.writer.print("{s}\x00{s}\x00{d}\x00", .{ t.sides[0].?.listing.path, if (t.sides[1]) |p| p.listing.path else "", t.at }) catch return;
        keep(m.tabs_file, out.written());
    }
    /// Opens them, once.
    fn bringTabs(m: *Main) void {
        const file = m.tabs_file orelse return;
        m.app.old_tabs = false;
        const bytes = trash_mod.readWhole(m.gpa, file) orelse return;
        defer m.gpa.free(bytes);
        _ = linux.unlink(file);
        var it = std.mem.splitScalar(u8, bytes, 0);
        while (it.next()) |first| {
            const second = it.next() orelse return;
            const at = it.next() orelse return;
            if (first.len > 0) m.app.openGone(.{ .paths = .{ first, if (second.len > 0) second else null }, .at = @intFromBool(std.mem.eql(u8, at, "1")) });
        }
    }

    /// Keeps `bytes` for the next window.
    fn keep(path_: ?[]const u8, bytes: []const u8) void {
        const path = path_ orelse return;
        if (std.fs.path.dirnamePosix(path)) |dir| sys.makePath(dir, 0o700) catch {};
        zui.os.private_file.replace(path, bytes) catch {};
    }

    fn want(m: *Main, w: app_mod.Want) !void {
        var arena: std.heap.ArenaAllocator = .init(m.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        switch (w) {
            .nothing => {},
            .close => m.closing = true,
            .old_tabs => m.bringTabs(),
            .drag => try m.window.move(m.seat.id, m.seat.lastSerial()),
            .maximize => try m.window.setMaximized(!m.window.states.maximized),
            .minimize => try m.window.minimize(),
            .copy, .cut => {
                const paths = try m.app.pickedPaths(a);
                if (paths.len == 0) return;
                // What is in an archive is no file yet: only a window of Buzz can do something with it.
                const inside = m.app.inArchive();
                var gnome: std.Io.Writer.Allocating = .init(a);
                var uris: std.Io.Writer.Allocating = .init(a);
                try gnome.writer.writeAll(if (w == .cut) "cut" else "copy");
                for (paths) |p| {
                    const u = try apps_mod.uri(a, p);
                    try gnome.writer.print("\n{s}", .{u});
                    try uris.writer.print("{s}\r\n", .{u});
                }
                m.clip.copy(.{ .files = gnome.written(), .uris = if (inside) null else uris.written(), .text = if (inside) null else try std.mem.join(a, "\n", @ptrCast(paths)), .cut = w == .cut }, m.seat.lastSerial()) catch return;
                m.clipChanged();
                if (w == .cut) m.app.markCut() else m.app.dropCut();
            },
            .copy_path => {
                const paths = try m.app.pickedPaths(a);
                const s = if (paths.len > 0) try std.mem.join(a, "\n", @ptrCast(paths)) else m.app.base();
                m.clip.copy(.{ .text = s }, m.seat.lastSerial()) catch return;
                m.clipChanged();
                m.app.say("Path copied", .{}, false);
            },
            .copy_text, .cut_text => {
                m.clip.copy(.{ .text = m.app.pickedText() }, m.seat.lastSerial()) catch return;
                m.clipChanged();
                if (w == .cut_text) m.app.cutText();
            },
            .paste => try m.paste(),
            .choose => {
                var out: std.Io.Writer.Allocating = .init(a);
                const paths = try m.app.chosen(a);
                try ask.writeAnswer(&out.writer, .{ .paths = @ptrCast(paths), .filter = m.app.choosing.?.filter });
                sys.writeAll(1, out.written()) catch {};
                const in = if (m.app.isVirtual()) fs.parentPath(paths[0]) else m.app.here.listing.path;
                if (in) |folder| keep(m.chosen_file, folder);
                // Whoever asked need not wait for a copy that is still going on.
                sys.close(1);
                m.closing = true;
            },
            .open => try m.open(a, null),
            .open_with => try m.open(a, m.app.choice),
            .window => _ = apps_mod.start(a, m.env, &.{ m.exe, try a.dupeSentinel(u8, m.app.here.listing.path, 0) }, false, null),
            .details => m.details(a) catch m.app.say("Details didn't open", .{}, false),
            .terminal => if (!apps_mod.start(a, m.env, &.{}, true, try a.dupeSentinel(u8, m.app.base(), 0))) m.app.say("There is no terminal here I know", .{}, false),
            .menu => {
                var found: [most_openers]*const apps_mod.App = undefined;
                const able = try m.openers(a, &found);
                var names: [most_openers][]const u8 = undefined;
                for (able, 0..) |o, i| names[i] = o.name;
                m.app.fileMenu(names[0..able.len], m.app.pointer orelse return);
            },
        }
    }

    /// Opens a window that tells everything of what is picked, or of the folder.
    fn details(m: *Main, a: std.mem.Allocator) !void {
        var paths = try m.app.pickedPaths(a);
        if (paths.len == 0) paths = &.{try a.dupeSentinel(u8, m.app.here.listing.path, 0)};
        const names = try sys.sharedMemory("buzz-details", 0);
        defer sys.close(names);
        for (paths) |p| try sys.writeAll(names, p[0 .. p.len + 1]);
        _ = try sys.check(linux.lseek(names, 0, linux.SEEK.SET));
        _ = try zui.os.spawn.spawn(m.exe, &.{ m.exe, about_argument }, .{ .environ = m.env, .stdin = names, .stderr = 2, .own_session = true, .own_group = true, .remove = &.{ "XDG_ACTIVATION_TOKEN", "DESKTOP_STARTUP_ID" } });
    }

    // ── Pasting ──

    /// Asks for what is on the clipboard: files, then file addresses, then text; only text while a
    /// name is being edited. A paste still under way is dropped.
    fn paste(m: *Main) !void {
        m.endPaste();
        // Made first: Zig writes such a value in place, and one that fails halfway would count as there.
        const to = try m.gpa.dupe(u8, m.app.here.listing.path);
        m.pasting = .{ .to = to, .spot = m.app.spot() };
        try m.askFor(if (m.app.editing == .no) .files else .text);
    }

    /// Asks for `first`, or the next kind there is. Our own comes at once.
    fn askFor(m: *Main, first: ?input.clipboard.Kind) !void {
        const p = &m.pasting.?;
        var next = first;
        while (next) |kind| : (next = after(kind)) {
            if (p.changed) break;
            switch (m.clip.paste(kind, if (kind == .text) 1 << 16 else 4 << 20) catch .none) {
                .none => {},
                .now => |s| {
                    defer m.gpa.free(s);
                    if (try m.land(kind, s, false)) break;
                },
                .reading => |r| {
                    p.kind = kind;
                    p.reading = r;
                    p.whole = false;
                    return;
                },
            }
        }
        m.endPaste();
    }

    fn after(kind: input.clipboard.Kind) ?input.clipboard.Kind {
        return switch (kind) {
            .files => .uris,
            .uris => .text,
            .text, .kde_cut, .transfer, .png, .jpeg => null,
        };
    }

    /// Takes what has come of the paste under way, without waiting for more.
    pub fn carryOn(m: *Main, now: u64) !void {
        if (m.pasting == null) return;
        const p = &m.pasting.?;
        const r = &p.reading.?;
        if (!p.whole) p.whole = r.step(now) catch whole: {
            // The other app is too slow, or gone: a part of it is no use.
            r.got.clearRetainingCapacity();
            break :whole true;
        };
        // A question on the screen is answered first: files may bring one of their own, and text
        // would change what is picked under it.
        if (!p.whole or m.app.ask != null or m.app.holding()) return;
        const got = r.got.items;
        switch (p.kind) {
            .files, .text => if (try m.land(p.kind, got, false)) return m.endPaste(),
            .uris => {
                // KDE says beside the addresses whether they were cut.
                if (got.len > 0 and !p.changed) switch (m.clip.paste(.kde_cut, 64) catch .none) {
                    .none => {},
                    .now => |s| m.gpa.free(s),
                    .reading => |mark| {
                        p.uris = r.*;
                        p.reading = mark;
                        p.kind = .kde_cut;
                        p.whole = false;
                        return;
                    },
                };
                if (try m.land(.uris, got, false)) return m.endPaste();
            },
            // Without the mark they are copied: a move must have been asked for.
            .kde_cut => {
                if (try m.land(.uris, p.uris.?.got.items, std.mem.startsWith(u8, got, "1"))) return m.endPaste();
                p.kind = .uris;
            },
            // Only apps in a sandbox need the first; Files never asks for pictures.
            .transfer, .png, .jpeg => unreachable,
        }
        r.deinit();
        p.reading = null;
        try m.askFor(after(p.kind));
    }

    /// Puts what was pasted where it was asked for. `cut`: KDE says so. False when `s` has nothing
    /// of its kind in it.
    fn land(m: *Main, kind: input.clipboard.Kind, s: []const u8, cut: bool) !bool {
        const p = &m.pasting.?;
        const app = &m.app;
        if (s.len == 0) return false;
        if (kind == .text) {
            // The field may be closed by now, or the folder to search left.
            const there = std.meta.eql(p.spot, app.spot()) and (p.spot.what != .find or std.mem.eql(u8, p.to, app.here.listing.path));
            if (there) app.pasteText(s);
            return true;
        }
        var arena: std.heap.ArenaAllocator = .init(m.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        var paths: std.ArrayList([:0]const u8) = .empty;
        var lines = std.mem.tokenizeAny(u8, s, "\r\n");
        // GNOME's first line is "cut" or "copy".
        const move = cut or kind == .files and std.mem.eql(u8, lines.peek() orelse "", "cut");
        while (lines.next()) |line| if (try apps_mod.fromUri(a, line)) |path| try paths.append(a, path);
        if (paths.items.len == 0) return false;
        if (list.isVirtual(p.to) or !app.extras.slow(p.to) and archive.split(app.types, p.to) != null) {
            app.say("Files can't be pasted here", .{}, false);
            return true;
        }
        app.bring(p.to, paths.items, move);
        // Cut files can be pasted once.
        if (move and !p.changed) {
            app.dropCut();
            m.clip.clear(m.seat.lastSerial()) catch {};
        }
        return true;
    }

    fn clipChanged(m: *Main) void {
        if (m.pasting) |*p| p.changed = true;
        m.app.can_paste = m.clip.has(.files) or m.clip.has(.uris);
        m.app.dirty = true;
    }

    pub fn endPaste(m: *Main) void {
        if (m.pasting) |*p| {
            for ([_]*?input.clipboard.Reading{ &p.reading, &p.uris }) |r| if (r.*) |*x| x.deinit();
            m.gpa.free(p.to);
        }
        m.pasting = null;
    }

    /// Has the loop wait for the pipe the paste comes through now, if any.
    fn watchPaste(m: *Main, loop: *surface.Loop) !void {
        if (m.paste_slot) |i| loop.remove(i);
        m.paste_slot = null;
        if (m.pasting) |*p| if (!p.whole) {
            m.paste_slot = try loop.add(p.reading.?.fd, linux.POLL.IN);
            loop.wakeAt(p.reading.?.until);
        };
    }

    // ── Opening ──

    fn kindOf(m: *Main, path: [:0]const u8, i: *const list.Item) []const u8 {
        if (i.kind) |k| return k;
        // No ending to go by: a look inside.
        _ = m;
        return facts.sniffed(path);
    }

    fn knownApps(m: *Main) *const apps_mod.Apps {
        if (m.apps == null) m.apps = .load(m.gpa, m.data, m.config, m.env.get("XDG_CURRENT_DESKTOP") orelse "");
        return &m.apps.?;
    }

    /// The programs for what is picked, going by the first file.
    fn openers(m: *Main, a: std.mem.Allocator, out: []*const apps_mod.App) ![]*const apps_mod.App {
        if (m.app.inTrash() or m.app.inArchive()) return out[0..0];
        for (m.app.here.order.items) |o| {
            const i = &m.app.here.listing.items[o];
            if (!i.picked) continue;
            if (i.folder) return out[0..0];
            const all = m.knownApps().openers(m.types, m.kindOf(try m.app.pathOf(a, i), i), out);
            // Archives are gone into here: that is what Open does.
            var n: usize = 0;
            for (all) |x| if (!arguments.isBuzz(x)) {
                all[n] = x;
                n += 1;
            };
            return all[0..n];
        }
        return out[0..0];
    }

    fn open(m: *Main, a: std.mem.Allocator, with: ?usize) !void {
        const app = &m.app;
        if (app.inTrash()) return app.say("Put it back first, then it can be opened", .{}, false);
        const paths = try app.pickedPaths(a);
        if (paths.len == 0) return;
        const here = try a.dupeSentinel(u8, app.base(), 0);
        if (with) |n| {
            var found: [most_openers]*const apps_mod.App = undefined;
            const all = try m.openers(a, &found);
            const kind = for (app.here.listing.items) |*i| {
                if (i.picked) break m.kindOf(paths[0], i);
            } else "";
            if (n < all.len and !apps_mod.open(m.gpa, m.env, all[n], paths, kind, here)) app.say("{s} didn't start", .{all[n].name}, false);
            return;
        }
        // One folder is gone into; several get windows of their own.
        var files: std.ArrayList([:0]const u8) = .empty;
        var kind: ?[]const u8 = null;
        var n: usize = 0;
        for (app.here.order.items) |o| {
            const i = &app.here.listing.items[o];
            if (!i.picked) continue;
            const path = paths[n];
            n += 1;
            if (i.folder) {
                if (paths.len == 1) return app.go(path, .new);
                if (n <= 10) _ = apps_mod.start(a, m.env, &.{ m.exe, path }, false, null);
                continue;
            }
            const k = m.kindOf(path, i);
            if (i.runs and apps_mod.runs(k)) {
                if (apps_mod.start(a, m.env, &.{path}, false, here)) app.say("Started {s}", .{i.shown}, false) else app.say("{s} didn't start", .{i.shown}, false);
                continue;
            }
            // Files of one kind go to their program together; a few kinds at most.
            if (kind != null and !std.mem.eql(u8, kind.?, k)) {
                m.openAll(a, kind.?, files.items, here);
                files.clearRetainingCapacity();
            }
            kind = k;
            try files.append(a, path);
        }
        if (files.items.len > 0) m.openAll(a, kind.?, files.items, here);
    }

    fn openAll(m: *Main, a: std.mem.Allocator, kind: []const u8, files: []const [:0]const u8, here: [:0]const u8) void {
        switch (apps_mod.openKind(m.gpa, a, m.env, m.knownApps(), m.types, kind, files, here)) {
            .opened => {},
            .silent => |name| m.app.say("{s} didn't start", .{name}, false),
            .nobody => m.app.say("No program here opens {s}", .{fs.baseName(files[0])}, false),
        }
    }

    /// Files taken out of an archive to be looked at.
    fn openLooks(m: *Main) void {
        var arena: std.heap.ArenaAllocator = .init(m.gpa);
        defer arena.deinit();
        const app = &m.app;
        defer app.looks.clearRetainingCapacity();
        for (app.looks.items) |path| {
            defer app.gpa.free(path);
            m.openAll(arena.allocator(), app.types.of(fs.baseName(path)) orelse facts.sniffed(path), &.{path}, arena.allocator().dupeSentinel(u8, app.home, 0) catch return);
        }
    }

    // ── The window ──

    /// Watches the folders shown, and the ones above them where those are shown too.
    fn follow(m: *Main) void {
        const other = m.app.other();
        const path = m.app.here.listing.path;
        const beside = if (other) |o| o.listing.path else "";
        const had = m.watched_path.items;
        if (had.len == path.len + beside.len + 2 and std.mem.startsWith(u8, had, path) and had[path.len] == 0 and std.mem.eql(u8, had[path.len + 1 ..][0..beside.len], beside)) return;
        m.watched_path.clearRetainingCapacity();
        for ([_][]const u8{ path, beside }) |x| {
            m.watched_path.appendSlice(m.gpa, x) catch return m.watched_path.clearRetainingCapacity();
            m.watched_path.append(m.gpa, 0) catch return m.watched_path.clearRetainingCapacity();
        }
        for (m.watching ++ m.watching_above) |w| if (w >= 0) {
            _ = linux.inotify_rm_watch(m.watch, w);
        };
        m.leaveFrom();
        m.watching = @splat(-1);
        m.watching_above = @splat(-1);
        // One of them may lie in the other: what is heard of a folder is what either needs.
        for ([_]?*Pane{ m.app.here, other }, 0..) |side, n| if (side) |p| {
            m.watching[n], m.watching_above[n] = m.watchPane(p);
        };
        const name = if (m.app.here.place) |p| m.app.places[p].name else if (m.app.inTrash()) "Trash" else fs.baseName(path);
        const title = m.gpa.dupeSentinel(u8, name, 0) catch return;
        defer m.gpa.free(title);
        if (m.title == null) m.window.setTitle(title) catch {};
    }

    fn watchPane(m: *Main, p: *const Pane) [2]i32 {
        // The kernel hears nothing of what happens there, and asking may take long.
        if (p.slow) return .{ -1, -1 };
        const path = if (p.index) |x| fs.parentPath(x.path) orelse "/" else p.listing.path;
        const add = linux.IN.MASK_ADD;
        var buf: [linux.PATH_MAX]u8 = undefined;
        if (std.mem.eql(u8, path, list.trash_path)) return .{ m.watchFolder(std.fmt.bufPrint(&buf, "{s}/files", .{m.app.trash.home}) catch return .{ -1, -1 }, watched | add), -1 };
        if (list.isVirtual(path)) {
            // A list kept in a file, which is replaced as a whole.
            const file = (if (std.mem.eql(u8, path, list.recent_path)) recent.file(m.env) else m.app.extras.stars.file()) orelse return .{ -1, -1 };
            return .{ m.watchFolder(fs.parentPath(file.slice()) orelse return .{ -1, -1 }, linux.IN.MOVED_TO | linux.IN.CLOSE_WRITE | linux.IN.ONLYDIR | add), -1 };
        }
        const above = if (p.beside == null) null else fs.parentPath(path);
        return .{
            m.watchFolder(path, watched | add),
            if (above) |x| m.watchFolder(x, linux.IN.CREATE | linux.IN.DELETE | linux.IN.MOVED_FROM | linux.IN.MOVED_TO | linux.IN.ONLYDIR | add) else -1,
        };
    }

    fn watchFrom(m: *Main, things: []const drag_mod.Thing) void {
        m.leaveFrom();
        var n: usize = 0;
        var last: []const u8 = "";
        for (things) |*t| {
            const in = fs.parentPath(t.path) orelse continue;
            if (std.mem.eql(u8, in, last)) continue;
            last = in;
            const w = m.watchFolder(in, linux.IN.MOVED_FROM | linux.IN.DELETE | linux.IN.MOVED_TO | linux.IN.ONLYDIR | linux.IN.MASK_ADD);
            // The list's own file may be in that folder: it is watched already, and stays so.
            if (w < 0 or std.mem.findScalar(i32, &m.watching, w) != null) continue;
            m.watching_from[n] = w;
            n += 1;
            if (n == m.watching_from.len) return;
        }
    }
    fn leaveFrom(m: *Main) void {
        for (&m.watching_from) |*w| {
            if (w.* >= 0) _ = linux.inotify_rm_watch(m.watch, w.*);
            w.* = -1;
        }
    }

    fn watchFolder(m: *Main, path: []const u8, mask: u32) i32 {
        var buf: [linux.PATH_MAX]u8 = undefined;
        const rc = linux.inotify_add_watch(m.watch, std.fmt.bufPrintSentinel(&buf, "{s}", .{path}, 0) catch return -1, mask);
        return if (linux.errno(rc) == .SUCCESS) @intCast(rc) else -1;
    }

    /// Reads what inotify has to say. True when it is something shown: in the folder above, only
    /// folders are.
    fn heard(m: *Main) bool {
        var buf: [8192]u8 align(8) = undefined;
        var any = false;
        while (true) {
            const n = fs.ok(linux.read(m.watch, &buf, buf.len)) catch 0;
            if (n == 0) return any;
            var at: usize = 0;
            while (at < n) {
                const e: *align(1) const linux.inotify_event = @ptrCast(&buf[at]);
                at += @sizeOf(linux.inotify_event) + e.len;
                if (std.mem.findScalar(i32, &m.watching_above, e.wd) == null or std.mem.findScalar(i32, &m.watching, e.wd) != null or e.mask & linux.IN.ISDIR != 0) any = true;
            }
        }
    }

    /// The places, with the disks mounted now.
    fn findPlaces(m: *Main) void {
        var arena: std.heap.ArenaAllocator = .init(m.gpa);
        const a = arena.allocator();
        var drives = if (m.drives) |d| d.now(a) catch &.{} else &.{};
        // Other apps can't write to a phone: it is no place to save in.
        if (m.app.choosing) |*c| if (c.kind == .save) {
            drives = drives_mod.withoutPhones(a, drives) catch &.{};
        };
        const all = places_mod.all(a, m.app.home, m.config[0], trash_mod.mounts(a) catch &.{}, drives, m.app.extras.pinned(a), m.app.hidden_places) catch return arena.deinit();
        const known = places_mod.all(a, m.app.home, m.config[0], &.{}, &.{}, &.{}, .empty) catch return arena.deinit();
        m.app.closeMenu(); // it may list them
        m.app.placesNow(all);
        m.app.known = known;
        m.places.deinit();
        m.places = arena;
        if (m.app.here.listing.path.len > 0) m.app.reloadAll();
    }

    /// Finds what is new in the window, if a picture could go up now: until then the changes gather.
    /// False when it couldn't. `due`: something has to happen now that comes with a picture.
    fn lookFor(m: *Main, at: u64, due: bool) !bool {
        const s = &m.window.surface;
        if (!s.configured or s.size[0] == 0 or s.size[1] == 0 or s.waiting()) return false;
        if (m.window.states.suspended and !s.must_commit) return false;
        const round = surface.Chrome.rounded(&m.window);
        if (round != m.round) s.damageAll();
        m.round = round;
        const scale = zoom_mod.scaled(s.wanted(), m.zoom);
        const device = try s.bufferSize();
        const size = [2]usize{ device[0], device[1] };
        if (m.app.dirty or m.app.moving(at) or !m.scene.fits(scale, size)) {
            // What it shows may itself ask for the next one.
            m.app.dirty = false;
            errdefer m.app.dirty = true;
            const change = try m.scene.next(&m.app, scale, size, at);
            s.damageChange(&change, m.chrome.edges(&m.window));
        }
        m.app.shown = true;
        // What moves goes on with the next picture, also when nothing of it can be seen in this one.
        s.animate(due or m.app.moving(at));
        return true;
    }

    pub fn update(m: *Main, loop: *surface.Loop) !void {
        if (m.closing) return loop.stop();
        const at = sys.monoNs();
        m.app.now = at;
        // Programs we started that have ended.
        var status: i32 = 0;
        while (true) {
            const rc = linux.wait4(-1, &status, linux.W.NOHANG, null);
            if (linux.errno(rc) != .SUCCESS or rc == 0) break;
        }
        if (loop.ready(m.bell) != 0) {
            sys.drain(m.app.worker.wake);
            m.app.finished();
            m.openLooks();
            if (m.app.phones_old) if (m.drives) |d| d.again();
            m.app.phones_old = false;
        }
        if (m.looked) |i| if (loop.ready(i) != 0) {
            if (m.look.again()) {
                m.app.look = m.look.now;
                m.app.dirty = true;
            }
        };
        if (m.arrivals[0]) |i| if (loop.ready(i) != 0 and m.thumbs.take()) {
            m.app.dirty = true;
        };
        if (m.finds) |i| if (loop.ready(i) != 0) {
            sys.drain(m.app.seek_fd);
            m.app.hear();
        };
        if (m.arrivals[1]) |i| if (loop.ready(i) != 0 and m.counts.take()) {
            m.app.dirty = true;
        };
        if (m.mounts) |i| if (loop.ready(i) != 0) {
            m.other_disks = true;
        };
        if (m.plugged) |i| if (loop.ready(i) != 0) {
            sys.drain(m.drives.?.fd);
            m.other_disks = true;
        };
        // Another app may have pinned something meanwhile.
        const active = m.window.states.activated;
        if (active and !m.was_active and m.app.extras.pinsChanged()) m.app.places_old = true;
        m.was_active = active;
        const shown: app_mod.App.WindowNow = .{ .active = active, .maximized = m.window.states.maximized };
        if (!std.meta.eql(shown, m.app.window)) {
            m.app.window = shown;
            m.app.dirty = true;
        }
        // They move the places about, which must not happen under what is held.
        if ((m.other_disks or m.app.places_old) and !m.app.holding()) {
            m.other_disks = false;
            m.app.places_old = false;
            m.findPlaces();
        }
        if (loop.ready(m.news) != 0) {
            // A copy writing many files: a few looks a second are enough.
            if (m.heard() and m.look_at == 0) m.look_at = at + 120 * ms;
        }
        if (m.look_at != 0) {
            if (at >= m.look_at) {
                m.look_at = 0;
                m.app.reloadAll();
            } else loop.wakeAt(m.look_at);
        }
        m.app.catchUp();
        _ = m.window.surface.check(at);
        while (m.seat.repeat(at)) |event| try m.take(event);
        m.clip.step(at);
        try m.carryOn(at);
        try m.hearGuest(at);
        m.follow();
        try m.chrome.markOpaque(&m.window, true);
        const kept: Kept = .{ .view = m.app.view, .sort = m.app.sort, .art = m.app.art, .row_art = m.app.row_art, .preview = m.app.previews, .info = m.app.wide, .hidden = m.app.hidden_places };
        if (m.app.edging == null and !std.meta.eql(kept, m.kept)) {
            m.kept = kept;
            var buf: Kept.Buffer = undefined;
            keep(m.kept_file, kept.write(&buf));
        }
        const size = m.window.size();
        const now_size = [2]f32{ @as(f32, @floatFromInt(size[0])) / m.zoom, @as(f32, @floatFromInt(size[1])) / m.zoom };
        if (!std.meta.eql(now_size, m.app.size)) {
            m.app.sized(now_size);
        }
        const s = &m.window.surface;
        var due = false;
        if (m.app.wake(at)) |t| {
            due = t <= at;
            if (due or m.app.worker.busy()) m.app.dirty = true;
            // A time that has passed only asks for a frame. While the window can't draw one
            // (suspended, or a frame callback still out), the compositor's next message wakes the
            // loop: waking for a past time would spin it (window_tests.zig).
            if (t > at) loop.wakeAt(t);
        }
        try m.handOver();
        try m.drawHeld();
        const dragged = m.app.drag != null;
        const ready = m.lookFor(at, due) catch |err| switch (err) {
            // What is shown stays; in a moment there may be memory again.
            error.OutOfMemory => blk: {
                loop.wakeAt(at + 250 * ms);
                break :blk false;
            },
            else => return err,
        };
        // Nothing of it looks new: it is what they see already.
        if (ready and !m.window.wantsFrame()) m.app.wasSeen(at);
        if (ready and m.window.wantsFrame()) if (try m.window.begin()) |frame| {
            var canvas = frame.canvas();
            canvas.scale = zoom_mod.scaled(frame.scale, m.zoom);
            const new = frame.redraw.items();
            m.scene.paint(&m.app, &canvas, new);
            m.chrome.finish(&m.window, frame.pixels, frame.width, frame.height, frame.scale, new);
            try m.window.present(&frame);
            m.app.wasSeen(at);
            if (m.fresh) {
                m.fresh = false;
                m.display.flush() catch {};
                m.app.icons.keepFirst();
            }
            // What moved gets one more frame, to land exactly where it is going.
            if (m.app.moving(at)) m.app.dirty = true;
            // A drag may have begun or ended just now, or the list moved under one that lies still.
            if (dragged or m.app.drag != null) _ = try m.seat.setCursor(m.app.shape());
            try m.handOver();
        };
        loop.wakeAt(m.seat.deadline());
        loop.wakeAt(s.deadline());
        try m.watchPaste(loop);
        try m.watchGuest(loop);
    }
};

/// The folders of an XDG variable, after the one that is the user's own.
fn folders(a: std.mem.Allocator, env: sys.Environ, own: []const u8, fallback: []const u8, others: []const u8, usual: []const u8, home: []const u8) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    try out.append(a, if (env.folder(own)) |d| d else try a.print("{s}/{s}", .{ home, fallback }));
    const all = env.get(others) orelse "";
    var parts = std.mem.tokenizeScalar(u8, if (all.len > 0) all else usual, ':');
    // XDG_DATA_DIRS often names a folder twice: once is enough to read it.
    next: while (parts.next()) |p| if (p[0] == '/') {
        const dir = std.mem.trimEnd(u8, p, "/");
        for (out.items) |o| if (std.mem.eql(u8, o, dir)) continue :next;
        try out.append(a, dir);
    };
    return out.items;
}

fn themeName(a: std.mem.Allocator, env: sys.Environ, config: []const []const u8, bases: icon_theme.Bases) []const u8 {
    if (env.get("QS_ICON_THEME")) |n| if (n.len > 0 and icon_theme.installed(bases, n)) return n;
    return icon_theme.named(a, config, bases) orelse icon_theme.defaultTheme(bases);
}

/// The kinds of files, read when first asked for, or beside other work from `begin` on.
const LateTypes = struct {
    gpa: std.mem.Allocator,
    data: []const []const u8,
    types: ?Types = null,
    thread: ?std.Thread = null,

    fn begin(l: *LateTypes) void {
        if (l.types == null) l.thread = std.Thread.spawn(.{ .stack_size = 1 << 20 }, beside, .{l}) catch null;
    }
    fn beside(l: *LateTypes) void {
        l.load();
        zui.os.crew.releaseStack();
    }
    fn load(l: *LateTypes) void {
        l.types = .load(l.gpa, l.data);
    }
    pub fn get(l: *LateTypes) *const Types {
        if (l.thread) |t| t.join();
        l.thread = null;
        if (l.types == null) l.load();
        return &l.types.?;
    }
};

const Asked = struct { words: []const [:0]const u8, always: bool, here: [:0]const u8, exe: [:0]const u8, config: []const []const u8, types: *LateTypes };

/// Does what the words after `buzz` ask for (arguments.zig), but for the first window: where that
/// one begins, or null when there is none to show. Whatever terminal it came from is free by then.
fn begin(gpa: std.mem.Allocator, a: std.mem.Allocator, env: sys.Environ, asked: Asked) !?arguments.Place {
    var terminal: arguments.Terminal = .find();
    var words = asked.words;
    if (words.len > arguments.most) {
        terminal.say("that is {d} things, and it opens {d} at once at most", .{ words.len, arguments.most });
        if (terminal.here()) std.process.exit(1);
        words = words[0..arguments.most];
    }
    if (asked.always) {
        terminal.leave(0);
        if (words.len == 0) return .{ .path = "" };
        const given: []const u8 = try apps_mod.fromUri(a, words[0]) orelse words[0];
        if (arguments.virtual(given)) |path| return .{ .path = path };
        const path = try std.fs.path.resolvePosix(a, &.{ asked.here, given });
        // Not there (any more): the window says so.
        _ = fs.infoAt(cwd, try a.dupeSentinel(u8, path, 0), 0) catch return .{ .path = path };
        return arguments.pickedIn(path);
    }
    const plan = try arguments.plan(a, words, asked.here, asked.types);
    var windows: std.ArrayList(arguments.Place) = .empty;
    try windows.appendSlice(a, plan.windows);
    for (plan.missing) |m| terminal.say("there is no \"{s}\" here", .{m});
    const code: u8 = @intFromBool(plan.missing.len > 0);
    if (plan.files.len > 0) {
        var known: apps_mod.Apps = .load(gpa, asked.types.data, asked.config, env.get("XDG_CURRENT_DESKTOP") orelse "");
        defer known.deinit();
        terminal.quiet();
        for (try arguments.open(gpa, a, env, &known, asked.types.get(), plan.files, asked.here)) |f| {
            if (f.why.len > 0) terminal.say("{s}", .{f.why});
            // At least it can be seen where it is.
            try windows.append(a, arguments.pickedIn(f.path));
        }
    }
    if (windows.items.len == 0) {
        // Without a terminal to say it in, a window says what is missing.
        if (terminal.here() or plan.files.len > 0) std.process.exit(code);
        return .{ .path = try std.fs.path.resolvePosix(a, &.{ asked.here, plan.missing[0] }) };
    }
    terminal.leave(code);
    for (windows.items[1..]) |w| {
        const path = try a.dupeSentinel(u8, if (w.pick) |p| try std.fs.path.resolvePosix(a, &.{ w.path, p }) else w.path, 0);
        _ = apps_mod.start(a, env, if (w.pick != null) &.{ asked.exe, "--pick", path } else &.{ asked.exe, path }, false, null);
    }
    return windows.items[0];
}

/// Buzz started with this and paths shows what there is to know of them (about.zig).
const about_argument = "--details";

/// The most programs that are offered for a file.
const most_openers = 8;

pub fn main(init: std.process.Init.Minimal) !void {
    var args = init.args.iterate();
    _ = args.skip();
    const first = args.next();
    // Before anything else: this process opens pictures nobody has checked.
    if (first) |f| if (std.mem.eql(u8, f, thumbs_mod.argument)) thumbs_mod.helper();
    if (first) |f| if (std.mem.eql(u8, f, archive.argument)) archive.serve();
    const gpa = std.heap.c_allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    const a = arena.allocator();
    const env: sys.Environ = .of(init.environ);
    const home = std.mem.trimEnd(u8, env.folder("HOME") orelse "/", "/");
    const data = try folders(a, env, "XDG_DATA_HOME", ".local/share", "XDG_DATA_DIRS", "/usr/local/share:/usr/share", home);
    details.data = data;
    const config = try folders(a, env, "XDG_CONFIG_HOME", ".config", "XDG_CONFIG_DIRS", "/etc/xdg", home);

    var exe_buf: [4096]u8 = undefined;
    const exe_len = fs.ok(linux.readlinkat(cwd, "/proc/self/exe", &exe_buf, exe_buf.len)) catch 0;

    archive.program = try a.dupeSentinel(u8, exe_buf[0..exe_len], 0);

    // Where to begin: a folder, an address, or home, and what is picked there.
    var start: []const u8 = home;
    var pick: ?[]const u8 = null;
    var asked: ?ask.Request = null;
    var chosen_file: ?[:0]const u8 = null;
    var types: LateTypes = .{ .gpa = gpa, .data = data };
    const shows = if (first) |f| std.mem.eql(u8, f, about_argument) else false;
    if (first) |f| if (!shows) {
        if (std.mem.eql(u8, f, "--portal")) return portal.serve(gpa, env, try a.dupeSentinel(u8, exe_buf[0..exe_len], 0));
        var here_buf: [4096]u8 = undefined;
        const here = try a.dupeSentinel(u8, sys.currentFolder(&here_buf) catch "/", 0);
        if (std.mem.eql(u8, f, "--choose")) {
            asked = try ask.read(a, trash_mod.readWhole(a, "/proc/self/fd/0") orelse "");
            if (sys.appFolder(env, "XDG_STATE_HOME", ".local/state", "buzz") catch null) |dir| chosen_file = try std.fs.path.joinZ(a, &.{ dir.slice(), "chosen" });
            if (asked.?.folder.len > 0) {
                start = arguments.virtual(asked.?.folder) orelse try std.fs.path.resolvePosix(a, &.{ here, asked.?.folder });
            } else if (chosen_file) |file| if (trash_mod.readWhole(a, file)) |last| if (places_mod.idOf(last) != null) {
                // The app names no folder: the one it was last time, whichever app that was for.
                start = last;
            };
        } else {
            var words: std.ArrayList([:0]const u8) = .empty;
            // --pick shows a folder in the one it is in, as it does a file.
            const always = std.mem.eql(u8, f, "--pick");
            if (!always) try words.append(a, f);
            while (args.next()) |w| try words.append(a, w);
            const place = try begin(gpa, a, env, .{ .words = words.items, .always = always, .here = here, .exe = try a.dupeSentinel(u8, exe_buf[0..exe_len], 0), .config = config, .types = &types }) orelse return;
            if (place.path.len > 0) start = place.path;
            pick = place.pick;
        }
    } else {} else {
        var terminal: arguments.Terminal = .find();
        terminal.leave(0);
    }

    // Asked before the fonts are looked up, so its answer is there when they are.
    const desk: zui.dbus.look.Follow = .init(gpa, env);
    var fonts: text.Fonts = .{};
    // A lookup too slow to wait for is collected with the programs we start (`Main.update`).
    _ = try text.desktop.load(&fonts, env, if (shows) &about.roles else &draw_mod.roles, text.desktop.limit_ns);
    fonts.emoji = text.desktop.emoji(env);
    var cache: text.GlyphCache = try .init(gpa, .{});
    var renderer: text.Renderer = .{ .fonts = &fonts, .cache = &cache };
    // Read while the window is being made ready.
    types.begin();
    const bases: icon_theme.Bases = try .fromEnv(a, home, env.folder("XDG_DATA_HOME"), env.get("XDG_DATA_DIRS"));
    const icon_cache = if (sys.appFolder(env, "XDG_CACHE_HOME", ".cache", "buzz") catch null) |p| try a.dupeSentinel(u8, p.slice(), 0) else null;
    var icons: icons_mod.Icons = .init(gpa, bases, themeName(a, env, config, bases), icon_cache);
    if (shows) {
        var paths: std.ArrayList([:0]const u8) = .empty;
        while (args.next()) |x| try paths.append(a, x);
        // Buzz itself hands them over like this: there may be thousands.
        if (paths.items.len == 0) {
            var names = std.mem.tokenizeScalar(u8, trash_mod.readWhole(a, "/proc/self/fd/0") orelse "", 0);
            while (names.next()) |x| try paths.append(a, try a.dupeSentinel(u8, x, 0));
        }
        var buf: [4096]u8 = undefined;
        for (paths.items) |*x| x.* = try a.dupeSentinel(u8, try std.fs.path.resolvePosix(a, &.{ sys.currentFolder(&buf) catch "/", (try apps_mod.fromUri(a, x.*)) orelse x.* }), 0);
        if (paths.items.len == 0) return error.NothingToShow;
        var thumbs: Thumbs = try .init(gpa, env);
        const zoom = if (sys.appFolder(env, "XDG_CONFIG_HOME", ".config", "buzz") catch null) |dir| trash_mod.readWhole(a, try std.fs.path.joinZ(a, &.{ dir.slice(), "zoom" })) else null;
        return about.run(.{
            .gpa = gpa,
            .desk = desk,
            .env = env,
            .home = home,
            .data = data,
            .config = config,
            .types = types.get(),
            .icons = &icons,
            .fonts = &fonts,
            .renderer = &renderer,
            .thumbs = &thumbs,
            .places = try places_mod.all(a, home, config[0], &.{}, &.{}, &.{}, .empty),
            .zoom = if (zoom) |z| zoom_mod.parse(z) orelse 1 else 1,
        }, paths.items);
    }
    const trash: trash_mod.Trash = .{ .gpa = gpa, .home = try a.printSentinel("{s}/Trash", .{data[0]}, 0) };
    var threaded: std.Io.Threaded = .init_single_threaded;
    var worker: jobs.Worker = .{ .gpa = gpa, .trash = &trash, .env = env, .wake = try sys.eventFd(), .io = threaded.io() };
    // Last of all, when the window is gone: a copy under way is finished first.
    defer worker.deinit();

    // The app they are for is gone before them.
    var thumbs: Thumbs = try .init(gpa, env);
    defer thumbs.deinit();
    var counts: Counts = try .init(gpa, env);
    defer counts.deinit();
    var starred: Starred = .init(gpa, env);
    defer starred.deinit();
    var pins: Pinned = .init(gpa, env);
    defer pins.deinit();

    var display: surface.Display = undefined;
    try display.init(env);
    defer display.deinit();
    var seat: input.Seat = undefined;
    try seat.init(&display.conn, &display.globals, .{ .keymap = .on_focus });
    defer seat.deinit();

    var m: Main = .{
        .gpa = gpa,
        .env = env,
        .scene = .init(gpa),
        .app = .{
            .gpa = gpa,
            .fonts = &fonts,
            .renderer = &renderer,
            .icons = &icons,
            .scaled = .{ .gpa = gpa },
            .types = types.get(),
            .trash = &trash,
            .worker = &worker,
            .home = home,
            .extras = .{ .gpa = gpa, .env = env, .thumbs = &thumbs, .counts = &counts, .stars = &starred, .pins = &pins },
        },
        .display = &display,
        .seat = &seat,
        .clip = try .init(gpa, &display.conn, &display.globals, seat.id),
        .types = types.get(),
        .data = data,
        .config = config,
        .exe = try a.dupeSentinel(u8, exe_buf[0..exe_len], 0),
        .look = desk,
        .thumbs = &thumbs,
        .counts = &counts,
        .share = .{ .gpa = gpa, .env = env },
        .places = .init(gpa),
        .watch = @intCast(try fs.ok(linux.inotify_init1(linux.IN.NONBLOCK | linux.IN.CLOEXEC))),
    };
    defer m.clip.deinit();
    defer m.scene.deinit();
    defer m.app.deinit();
    defer m.endPaste();
    defer m.endGuest();
    try m.app.addTab();
    m.app.now = sys.monoNs();
    m.look.settle(zui.dbus.look.limit_ns);
    m.app.look = m.look.now;
    m.findPlaces();
    if (sys.appFolder(env, "XDG_CONFIG_HOME", ".config", "buzz") catch null) |dir| {
        const path = try std.fs.path.joinZ(a, &.{ dir.slice(), "zoom" });
        m.zoom_file = path;
        if (trash_mod.readWhole(a, path)) |bytes| m.zoom = zoom_mod.parse(bytes) orelse 1;
        m.recall(try std.fs.path.joinZ(a, &.{ dir.slice(), "view" }));
    }
    if (asked == null) if (sys.appFolder(env, "XDG_STATE_HOME", ".local/state", "buzz") catch null) |dir| {
        m.tabs_file = try std.fs.path.joinZ(a, &.{ dir.slice(), "tabs" });
        m.app.old_tabs = fs.exists(cwd, m.tabs_file.?);
    };
    // A folder that takes long, or an archive, is read by a thread from the beginning.
    m.app.seek_fd = try sys.eventFd();
    m.app.go(start, .new);
    if (m.app.here.listing.path.len == 0) m.app.go(home, .new);
    if (m.app.here.listing.path.len == 0) m.app.go("/", .new);
    if (pick) |p| if (m.app.here.fetch) |f| f.setPick(p) else m.app.pickName(p);
    if (asked) |q| {
        var c: app_mod.Choose = .{ .kind = q.kind, .accept = q.accept, .filters = q.filters, .filter = q.filter, .typing = q.kind == .save };
        c.name.set(gpa, q.name, fs.stemEnd(q.name));
        m.app.choosing = c;
        m.chosen_file = chosen_file;
        m.title = try a.dupeSentinel(u8, if (q.title.len > 0) q.title else q.accept, 0);
        // The filter counts from the start.
        m.app.go(m.app.here.listing.path, .same);
    }

    try m.window.init(&display, .{
        .title = m.title orelse "Files",
        .app_id = "buzz",
        .size = if (asked == null) .{ 958, 600 } else .{ 800, 560 },
        .min_size = .{ 360, 300 },
        .decorations = .client,
        .surface = .{ .format = .argb8888 },
    });
    defer m.window.deinit();
    if (asked) |q| try parent.hang(&display, &m.window, q.parent);
    defer if (m.held) |*h| h.deinit();
    defer m.share.?.deinit();
    var loop: surface.Loop = .init(&display.conn);
    m.bell = try loop.add(worker.wake, linux.POLL.IN);
    m.news = try loop.add(m.watch, linux.POLL.IN);
    _ = try loop.add(m.clip.fd, linux.POLL.IN);
    if (m.look.fd >= 0) m.looked = try loop.add(m.look.fd, linux.POLL.IN);
    m.finds = try loop.add(m.app.seek_fd, linux.POLL.IN);
    m.arrivals = .{ try loop.add(thumbs.fd, linux.POLL.IN), try loop.add(counts.fd, linux.POLL.IN) };
    // The kernel says so there when a disk is mounted or taken away.
    if (sys.open("/proc/self/mountinfo", .{ .CLOEXEC = true }, 0)) |fd| m.mounts = try loop.add(fd, linux.POLL.PRI) else |_| {}
    // A window that stands in a drive's folder would keep that drive from being ejected.
    if (a.dupeSentinel(u8, home, 0)) |z| _ = linux.chdir(z) else |_| {}
    var drives: Drives = try .init(gpa, env);
    defer drives.deinit();
    drives.begin();
    m.drives = &drives;
    m.plugged = try loop.add(drives.fd, linux.POLL.IN);
    try @import("shared").ended.by("buzz", env, loop.run(&m));
    m.keepTabs();
    jobs.tidy(env);
}

test {
    _ = zoom_mod;
    _ = @import("file_tests.zig");
    _ = @import("app_tests.zig");
    _ = @import("view_tests.zig");
    _ = @import("drag_tests.zig");
    _ = @import("tabs_tests.zig");
    _ = @import("worker_tests.zig");
    _ = @import("transfers.zig");
    _ = @import("seek.zig");
    _ = @import("search_tests.zig");
    _ = @import("preview_tests.zig");
    _ = @import("window_tests.zig");
    _ = @import("data_tests.zig");
    _ = Types;
    _ = ask;
    _ = portal;
    _ = parent;
    _ = apps_mod;
    _ = icon_theme;
    _ = list;
    _ = look;
    _ = @import("kept.zig");
    _ = @import("icon_pack.zig");
    _ = arguments;
    _ = @import("exif.zig");
    _ = facts;
    _ = @import("rights.zig");
    _ = @import("renames.zig");
    _ = @import("renames_tests.zig");
    _ = @import("places_tests.zig");
    _ = @import("unlock.zig");
    _ = @import("drives_tests.zig");
    _ = @import("phones.zig");
    _ = @import("phones_tests.zig");
    _ = @import("archive_tests.zig");
    _ = @import("modes.zig");
    _ = @import("about_tests.zig");
    _ = @import("layout.zig");
}
