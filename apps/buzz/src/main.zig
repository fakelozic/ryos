//! buzz: a small file manager. One list; type to find; nothing is ever lost.

const std = @import("std");
const zui = @import("zui");
const app_mod = @import("app.zig");
const apps_mod = @import("apps.zig");
const ask = @import("ask.zig");
const clip_mod = @import("clip.zig");
const portal = @import("portal.zig");
const fs = @import("fs.zig");
const icons_mod = @import("icons.zig");
const icon_theme = @import("icon_theme.zig");
const jobs = @import("jobs.zig");
const list = @import("list.zig");
const look = @import("look.zig");
const trash_mod = @import("trash.zig");
const Types = @import("types.zig").Types;

const text = zui.text;
const surface = zui.surface;
const input = zui.input;
const sys = zui.os.sys;
const linux = std.os.linux;
const chrome = @import("chrome.zig");
const desktop_fonts = @import("desktop_fonts.zig");
const zoom_mod = @import("zoom.zig");
const cwd = linux.AT.FDCWD;
const ms = std.time.ns_per_ms;

/// See zui's examples/hello: less resident thread-local memory.
pub const std_options: std.Options = .{ .signal_stack_size = 1 << 17 };

const watched = linux.IN.CREATE | linux.IN.DELETE | linux.IN.MOVED_FROM | linux.IN.MOVED_TO | linux.IN.CLOSE_WRITE | linux.IN.ATTRIB | linux.IN.DELETE_SELF | linux.IN.MOVE_SELF | linux.IN.ONLYDIR;

pub const Main = struct {
    gpa: std.mem.Allocator,
    env: sys.Environ,
    app: app_mod.App,
    display: *surface.Display,
    seat: *input.Seat,
    clip: clip_mod.Clip,
    types: *const Types,
    data: []const []const u8,
    config: []const []const u8,
    apps: ?apps_mod.Apps = null,
    exe: [:0]const u8,
    /// The words over the window when another app asks for a file.
    title: ?[:0]const u8 = null,
    window: surface.Toplevel = undefined,
    closing: bool = false,
    /// inotify, what it watches, and when to look after it said something.
    watch: linux.fd_t,
    watching: i32 = -1,
    watched_path: std.ArrayList(u8) = .empty,
    look_at: u64 = 0,
    bell: usize = 0,
    news: usize = 0,
    look: look.Watch,
    looked: ?usize = null,
    /// The window edge under the pointer (`xdg_toplevel.ResizeEdge`), or 0.
    edge: u32 = 0,
    /// What the blur behind the window was last cut to.
    shown: chrome.Shown = .{},
    /// How much bigger than 100 % everything is drawn (zoom.zig).
    zoom: f32 = 1,
    /// Where the zoom is kept, or null.
    zoom_file: ?[]const u8 = null,

    pub fn handle(m: *Main, msg: zui.wl.Message) !void {
        _ = try m.display.handle(msg);
        if (try m.window.handle(msg)) |event| switch (event) {
            .close => m.closing = true,
            else => {},
        };
        if (try m.clip.handle(msg)) |_| {}
        if (try m.seat.handle(msg)) |event| try m.take(event);
    }

    fn take(m: *Main, event: input.Event) !void {
        const now = sys.monoNs();
        switch (event) {
            .key => |*e| {
                if (zoom_mod.keyAsks(e)) |asked| return m.setZoom(zoom_mod.next(m.zoom, asked));
                try m.want(m.app.key(e, now));
            },
            .modifiers => |mods| m.app.mods = mods,
            .pointer => |*f| {
                if (f.left != 0) m.edge = 0;
                if (f.surface != 0) m.edge = chrome.edgeAt(&m.window, f.x, f.y);
                if (m.edge != 0 and f.pressed(input.pointer.button.left)) {
                    return m.window.resize(m.seat.id, m.seat.lastSerial(), m.edge);
                }
                var g = f.*;
                g.x /= m.zoom;
                g.y /= m.zoom;
                // Ctrl with the wheel zooms, as in Chromium: up is bigger.
                if (m.app.mods.ctrl and g.scroll.steps120[1] != 0) {
                    m.setZoom(zoom_mod.next(m.zoom, if (g.scroll.steps120[1] < 0) .in else .out));
                    g.scroll = .{};
                }
                try m.want(m.app.mouse(&g, now));
                _ = try m.seat.setCursor(chrome.cursor(m.edge) orelse m.app.shape());
            },
            else => {},
        }
    }

    fn setZoom(m: *Main, zoom: f32) void {
        if (zoom == m.zoom) return;
        m.zoom = zoom;
        m.app.closeMenu();
        m.app.dirty = true;
        m.app.say("{d} %", .{zoom_mod.percent(zoom)}, false);
        const path = m.zoom_file orelse return;
        var buf: [8]u8 = undefined;
        const bytes = std.fmt.bufPrint(&buf, "{d}\n", .{zoom_mod.percent(zoom)}) catch return;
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
            .drag => try m.window.move(m.seat.id, m.seat.lastSerial()),
            .copy, .cut => {
                const paths = try m.app.pickedPaths(a);
                if (paths.len == 0) return;
                var gnome: std.Io.Writer.Allocating = .init(a);
                var uris: std.Io.Writer.Allocating = .init(a);
                try gnome.writer.writeAll(if (w == .cut) "cut" else "copy");
                for (paths) |p| {
                    const u = try apps_mod.uri(a, p);
                    try gnome.writer.print("\n{s}", .{u});
                    try uris.writer.print("{s}\r\n", .{u});
                }
                m.clip.copy(.{ gnome.written(), uris.written(), try std.mem.join(a, "\n", @ptrCast(paths)) }, m.seat.lastSerial()) catch return;
                if (w == .cut) m.app.markCut() else m.app.dropCut();
            },
            .copy_path => {
                const paths = try m.app.pickedPaths(a);
                const s = if (paths.len > 0) try std.mem.join(a, "\n", @ptrCast(paths)) else m.app.listing.path;
                m.clip.copy(.{ null, null, s }, m.seat.lastSerial()) catch return;
                m.app.say("Path copied", .{}, false);
            },
            .paste => try m.paste(a),
            .choose => {
                var out: std.Io.Writer.Allocating = .init(a);
                const paths = try m.app.chosen(a);
                try ask.writeAnswer(&out.writer, .{ .paths = @ptrCast(paths), .filter = m.app.choosing.?.filter });
                sys.writeAll(1, out.written()) catch {};
                // Whoever asked need not wait for a copy that is still going on.
                sys.close(1);
                m.closing = true;
            },
            .open => try m.open(a, null),
            .open_with => try m.open(a, m.app.choice),
            .window => _ = apps_mod.start(a, m.env, &.{ m.exe, try a.dupeSentinel(u8, m.app.listing.path, 0) }, false, null),
            .terminal => if (!apps_mod.start(a, m.env, &.{}, true, try a.dupeSentinel(u8, m.app.listing.path, 0))) m.app.say("There is no terminal here I know", .{}, false),
            .menu => {
                var found: [4]*const apps_mod.App = undefined;
                const able = try m.openers(a, &found);
                var names: [4][]const u8 = undefined;
                for (able, 0..) |o, i| names[i] = o.name;
                m.app.fileMenu(names[0..able.len], m.app.pointer orelse return);
            },
        }
    }

    fn paste(m: *Main, a: std.mem.Allocator) !void {
        if (m.app.editing == .no) for ([_]clip_mod.Kind{ .files, .uris }) |kind| {
            const s = (m.clip.read(.clipboard, kind, 4 << 20) catch null) orelse continue;
            defer m.gpa.free(s);
            var paths: std.ArrayList([:0]const u8) = .empty;
            var cut = false;
            var lines = std.mem.tokenizeAny(u8, s, "\r\n");
            while (lines.next()) |line| {
                if (std.mem.eql(u8, line, "cut")) cut = true;
                if (try apps_mod.fromUri(a, line)) |p| try paths.append(a, p);
            }
            if (paths.items.len == 0) continue;
            m.app.bring(paths.items, cut);
            // Cut files can be pasted once.
            if (cut) {
                m.app.dropCut();
                m.clip.clear(m.seat.lastSerial()) catch {};
            }
            return;
        };
        const s = (m.clip.read(.clipboard, .text, 1 << 16) catch null) orelse return;
        defer m.gpa.free(s);
        m.app.pasteText(s);
    }

    // ── Opening ──

    fn kindOf(m: *Main, path: [:0]const u8, i: *const list.Item) []const u8 {
        if (i.kind) |k| return k;
        // No ending to go by: a look inside.
        _ = m;
        var buf: [1024]u8 = undefined;
        const fd: linux.fd_t = @intCast(fs.ok(linux.open(path, .{ .CLOEXEC = true, .NONBLOCK = true }, 0)) catch return "application/octet-stream");
        defer fs.close(fd);
        const n = fs.ok(linux.read(fd, &buf, buf.len)) catch return "application/octet-stream";
        if (std.mem.startsWith(u8, buf[0..n], "\x7fELF")) return "application/x-executable";
        if (std.mem.startsWith(u8, buf[0..n], "\x89PNG")) return "image/png";
        if (std.mem.startsWith(u8, buf[0..n], "\xff\xd8\xff")) return "image/jpeg";
        if (std.mem.startsWith(u8, buf[0..n], "%PDF")) return "application/pdf";
        return if (std.mem.findScalar(u8, buf[0..n], 0) == null) "text/plain" else "application/octet-stream";
    }

    fn knownApps(m: *Main) *const apps_mod.Apps {
        if (m.apps == null) m.apps = .load(m.gpa, m.data, m.config, m.env.get("XDG_CURRENT_DESKTOP") orelse "");
        return &m.apps.?;
    }

    /// The programs for what is picked, going by the first file.
    fn openers(m: *Main, a: std.mem.Allocator, out: []*const apps_mod.App) ![]*const apps_mod.App {
        if (m.app.inTrash()) return out[0..0];
        for (m.app.order.items) |o| {
            const i = &m.app.listing.items[o];
            if (!i.picked) continue;
            if (i.folder) return out[0..0];
            return m.knownApps().openers(m.types, m.kindOf(try fs.joinPath(a, m.app.listing.path, i.name), i), out);
        }
        return out[0..0];
    }

    fn open(m: *Main, a: std.mem.Allocator, with: ?usize) !void {
        const app = &m.app;
        if (app.inTrash()) return app.say("Put it back first, then it can be opened", .{}, false);
        const paths = try app.pickedPaths(a);
        if (paths.len == 0) return;
        const here = try a.dupeSentinel(u8, app.listing.path, 0);
        if (with) |n| {
            var found: [4]*const apps_mod.App = undefined;
            const all = try m.openers(a, &found);
            if (n < all.len and !apps_mod.open(m.gpa, m.env, all[n], paths, here)) app.say("{s} didn't start", .{all[n].name}, false);
            return;
        }
        // One folder is gone into; several get windows of their own.
        var files: std.ArrayList([:0]const u8) = .empty;
        var kind: ?[]const u8 = null;
        var n: usize = 0;
        for (app.order.items) |o| {
            const i = &app.listing.items[o];
            if (!i.picked) continue;
            const path = paths[n];
            n += 1;
            if (i.folder) {
                if (paths.len == 1) return app.go(path, .new);
                if (n <= 10) _ = apps_mod.start(a, m.env, &.{ m.exe, path }, false, null);
                continue;
            }
            const k = m.kindOf(path, i);
            if (i.runs and (std.mem.eql(u8, k, "application/x-executable") or std.mem.eql(u8, k, "application/vnd.appimage") or std.mem.eql(u8, k, "application/x-iso9660-appimage"))) {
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
        var found: [1]*const apps_mod.App = undefined;
        const all = m.knownApps().openers(m.types, kind, &found);
        if (all.len > 0) {
            if (apps_mod.open(m.gpa, m.env, all[0], files, here)) return;
            return m.app.say("{s} didn't start", .{all[0].name}, false);
        }
        // Text can always be read in a terminal.
        const textual = std.mem.startsWith(u8, kind, "text/") or if (m.types.parent(kind, 0)) |p| std.mem.startsWith(u8, p, "text/") else false;
        if (textual) for ([_]?[]const u8{ m.env.get("VISUAL"), m.env.get("EDITOR"), "nano", "vim", "vi", "less" }) |e| {
            const editor = e orelse continue;
            if (editor.len == 0 or zui.os.spawn.onPath(m.env, fs.baseName(editor)) == null) continue;
            const argv = [_][:0]const u8{ a.dupeSentinel(u8, editor, 0) catch return, files[0] };
            if (apps_mod.start(a, m.env, &argv, true, here)) return;
        };
        m.app.say("No program here opens {s}", .{fs.baseName(files[0])}, false);
    }

    // ── The window ──

    fn follow(m: *Main) void {
        if (std.mem.eql(u8, m.watched_path.items, m.app.listing.path)) return;
        m.watched_path.clearRetainingCapacity();
        m.watched_path.appendSlice(m.gpa, m.app.listing.path) catch return;
        if (m.watching >= 0) _ = linux.inotify_rm_watch(m.watch, m.watching);
        m.watching = -1;
        const path = if (m.app.inTrash()) std.fmt.allocPrintSentinel(m.gpa, "{s}/files", .{m.app.trash.home}, 0) catch return else m.gpa.dupeSentinel(u8, m.app.listing.path, 0) catch return;
        defer m.gpa.free(path);
        const rc = linux.inotify_add_watch(m.watch, path, watched);
        if (linux.errno(rc) == .SUCCESS) m.watching = @intCast(rc);
        const name = if (m.app.inTrash()) "Trash" else fs.baseName(m.app.listing.path);
        const title = m.gpa.dupeSentinel(u8, name, 0) catch return;
        defer m.gpa.free(title);
        if (m.title == null) m.window.setTitle(title) catch {};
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
        }
        if (m.looked) |i| if (loop.ready(i) != 0) {
            m.look.again();
            m.app.dirty = true;
        };
        if (loop.ready(m.news) != 0) {
            var buf: [8192]u8 align(8) = undefined;
            while (fs.ok(linux.read(m.watch, &buf, buf.len)) catch 0 > 0) {}
            // A copy writing many files: a few looks a second are enough.
            if (m.look_at == 0) m.look_at = at + 120 * ms;
        }
        if (m.look_at != 0) {
            if (at >= m.look_at) {
                m.look_at = 0;
                m.app.reload();
            } else loop.wakeAt(m.look_at);
        }
        _ = m.window.surface.check(at);
        while (m.seat.repeat(at)) |event| try m.take(event);
        m.follow();
        if (try chrome.blur(&m.window, &m.shown)) m.app.dirty = true;
        const size = m.window.size();
        const now_size = [2]f32{ @as(f32, @floatFromInt(size[0])) / m.zoom, @as(f32, @floatFromInt(size[1])) / m.zoom };
        if (!std.meta.eql(now_size, m.app.size)) {
            m.app.size = now_size;
            m.app.closeMenu();
        }
        const s = &m.window.surface;
        if (m.app.wake(at)) |t| {
            if (t <= at or m.app.worker.now() != null) m.app.dirty = true;
            // A time that has passed only asks for a frame. While the window can't draw one
            // (suspended, or a frame callback still out), the compositor's next message wakes the
            // loop: waking for a past time would spin it (window_tests.zig).
            if (t > at) loop.wakeAt(t);
        }
        if (m.app.dirty or m.app.moving(at)) s.damageAll();
        m.app.dirty = false;
        if (m.window.wantsFrame()) if (try m.window.begin()) |frame| {
            var canvas = frame.canvas();
            canvas.scale = zoom_mod.scaled(frame.scale, m.zoom);
            m.app.paint(&canvas, at);
            // It painted every pixel, so every corner is cut, not only the damaged ones.
            chrome.finish(&m.window, frame.pixels, frame.width, frame.height, frame.scale, &.{zui.draw.DeviceRect.whole(frame.width, frame.height)});
            try m.window.present(&frame);
            // What moved gets one more frame, to land exactly where it is going.
            if (m.app.moving(at)) s.damageAll();
        };
        loop.wakeAt(m.seat.deadline());
        loop.wakeAt(s.deadline());
    }
};

/// The folders of an XDG variable, after the one that is the user's own.
fn folders(a: std.mem.Allocator, env: sys.Environ, own: []const u8, fallback: []const u8, others: []const u8, usual: []const u8, home: []const u8) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    try out.append(a, if (env.folder(own)) |d| d else try a.print("{s}/{s}", .{ home, fallback }));
    const all = env.get(others) orelse "";
    var parts = std.mem.tokenizeScalar(u8, if (all.len > 0) all else usual, ':');
    while (parts.next()) |p| if (p[0] == '/') try out.append(a, std.mem.trimEnd(u8, p, "/"));
    return out.items;
}

fn themeName(a: std.mem.Allocator, env: sys.Environ, config: []const u8, bases: icon_theme.Bases) []const u8 {
    if (env.get("QS_ICON_THEME")) |n| if (n.len > 0 and icon_theme.installed(bases, n)) return n;
    for ([_][]const u8{ "gtk-4.0", "gtk-3.0" }) |v| {
        const path = a.printSentinel("{s}/{s}/settings.ini", .{ config, v }, 0) catch continue;
        var lines = std.mem.tokenizeAny(u8, trash_mod.readWhole(a, path) orelse continue, "\r\n");
        while (lines.next()) |line| if (std.mem.cutScalar(u8, line, '=')) |kv| if (std.mem.eql(u8, std.mem.trim(u8, kv[0], " "), "gtk-icon-theme-name")) {
            const n = std.mem.trim(u8, kv[1], " \"");
            if (icon_theme.installed(bases, n)) return n;
        };
    }
    return icon_theme.defaultTheme(bases);
}

/// Home, and the folders in it the desktop has names for.
fn places(a: std.mem.Allocator, home: []const u8, config: []const u8) ![]const app_mod.Place {
    var out: std.ArrayList(app_mod.Place) = .empty;
    try out.append(a, .{ .name = "Home", .path = home, .icon = &.{ "user-home", "folder-home", "folder" } });
    const Known = struct { []const u8, []const u8, []const []const u8 };
    const known = [_]Known{
        .{ "DESKTOP", "Desktop", &.{ "user-desktop", "folder" } },
        .{ "DOWNLOAD", "Downloads", &.{ "folder-download", "folder" } },
        .{ "DOCUMENTS", "Documents", &.{ "folder-documents", "folder" } },
        .{ "PICTURES", "Pictures", &.{ "folder-pictures", "folder" } },
        .{ "MUSIC", "Music", &.{ "folder-music", "folder" } },
        .{ "VIDEOS", "Videos", &.{ "folder-videos", "folder" } },
    };
    const own = trash_mod.readWhole(a, try a.printSentinel("{s}/user-dirs.dirs", .{config}, 0)) orelse "";
    for (known) |k| {
        var path: []const u8 = try a.print("{s}/{s}", .{ home, k[1] });
        var lines = std.mem.tokenizeScalar(u8, own, '\n');
        while (lines.next()) |line| {
            const rest = std.mem.cutPrefix(u8, line, try a.print("XDG_{s}_DIR=\"", .{k[0]})) orelse continue;
            const value = std.mem.sliceTo(rest, '"');
            if (std.mem.cutPrefix(u8, value, "$HOME")) |r| path = try a.print("{s}{s}", .{ home, r }) else if (value.len > 0 and value[0] == '/') path = value;
        }
        path = std.mem.trimEnd(u8, path, "/");
        if (std.mem.eql(u8, path, home)) continue;
        const i = fs.infoAt(cwd, try a.dupeSentinel(u8, path, 0), 0) catch continue;
        if (i.isDir()) try out.append(a, .{ .name = fs.baseName(path), .path = path, .icon = k[2] });
    }
    return out.items;
}

pub fn main(init: std.process.Init.Minimal) !void {
    const gpa = std.heap.c_allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    const a = arena.allocator();
    const env: sys.Environ = .of(init.environ);
    const home = std.mem.trimEnd(u8, env.folder("HOME") orelse "/", "/");
    const data = try folders(a, env, "XDG_DATA_HOME", ".local/share", "XDG_DATA_DIRS", "/usr/local/share:/usr/share", home);
    const config = try folders(a, env, "XDG_CONFIG_HOME", ".config", "XDG_CONFIG_DIRS", "/etc/xdg", home);

    var exe_buf: [4096]u8 = undefined;
    const exe_len = fs.ok(linux.readlinkat(cwd, "/proc/self/exe", &exe_buf, exe_buf.len)) catch 0;

    // Where to begin: a path, an address, or home. A file: the folder it is in, the file picked.
    var start: []const u8 = home;
    var pick: ?[]const u8 = null;
    var args = init.args.iterate();
    _ = args.skip();
    var asked: ?ask.Request = null;
    if (args.next()) |first| {
        if (std.mem.eql(u8, first, "--portal")) return portal.serve(gpa, env, try a.dupeSentinel(u8, exe_buf[0..exe_len], 0));
        if (std.mem.eql(u8, first, "--choose")) asked = try ask.read(a, trash_mod.readWhole(a, "/proc/self/fd/0") orelse "");
        // --pick shows a folder in the one it is in, as it does a file.
        const always = std.mem.eql(u8, first, "--pick");
        const arg = if (asked != null) if (asked.?.folder.len > 0) asked.?.folder else home else if (always) args.next() orelse home else first;
        var buf: [4096]u8 = undefined;
        const path = if (try apps_mod.fromUri(a, arg)) |p| p else arg;
        if (std.mem.eql(u8, path, list.trash_path) or std.mem.startsWith(u8, path, "trash:")) start = list.trash_path else {
            start = try std.fs.path.resolvePosix(a, &.{ sys.currentFolder(&buf) catch "/", path });
            if (fs.infoAt(cwd, try a.dupeSentinel(u8, start, 0), 0)) |i| {
                if (always or !i.isDir()) {
                    pick = fs.baseName(start);
                    start = fs.parentPath(start) orelse "/";
                }
            } else |_| {}
        }
    }

    var fonts: text.Fonts = .{};
    try desktop_fonts.load(&fonts, env, &.{.sans});
    var cache: text.GlyphCache = try .init(gpa, .{});
    var renderer: text.Renderer = .{ .fonts = &fonts, .cache = &cache };
    var types: Types = .load(gpa, data);
    const bases: icon_theme.Bases = try .fromEnv(a, home, env.folder("XDG_DATA_HOME"), env.get("XDG_DATA_DIRS"));
    const icon_cache = if (sys.appFolder(env, "XDG_CACHE_HOME", ".cache", "buzz") catch null) |p| try a.dupeSentinel(u8, p.slice(), 0) else null;
    var icons: icons_mod.Icons = .init(gpa, bases, themeName(a, env, config[0], bases), icon_cache);
    const trash: trash_mod.Trash = .{ .gpa = gpa, .home = try a.printSentinel("{s}/Trash", .{data[0]}, 0) };
    var threaded: std.Io.Threaded = .init_single_threaded;
    var worker: jobs.Worker = .{ .gpa = gpa, .trash = &trash, .wake = try sys.eventFd(), .io = threaded.io() };
    // Last of all, when the window is gone: a copy under way is finished first.
    defer worker.deinit();

    var display: surface.Display = undefined;
    try display.init(env);
    defer display.deinit();
    var seat: input.Seat = undefined;
    try seat.init(&display.conn, &display.globals, .{});
    defer seat.deinit();

    var m: Main = .{
        .gpa = gpa,
        .env = env,
        .app = .{
            .gpa = gpa,
            .fonts = &fonts,
            .renderer = &renderer,
            .icons = &icons,
            .types = &types,
            .trash = &trash,
            .worker = &worker,
            .home = home,
            .places = try places(a, home, config[0]),
            .listing = .{ .arena = .init(gpa), .path = "" },
        },
        .display = &display,
        .seat = &seat,
        .clip = try .init(gpa, &display.conn, &display.globals, seat.id),
        .types = &types,
        .data = data,
        .config = config,
        .exe = try a.dupeSentinel(u8, exe_buf[0..exe_len], 0),
        .look = .init(env),
        .watch = @intCast(try fs.ok(linux.inotify_init1(linux.IN.NONBLOCK | linux.IN.CLOEXEC))),
    };
    defer m.clip.deinit();
    defer m.app.deinit();
    m.app.now = sys.monoNs();
    if (sys.appFolder(env, "XDG_CONFIG_HOME", ".config", "buzz") catch null) |dir| {
        const path = try std.fs.path.joinZ(a, &.{ dir.slice(), "zoom" });
        m.zoom_file = path;
        if (trash_mod.readWhole(a, path)) |bytes| m.zoom = zoom_mod.parse(bytes) orelse 1;
    }
    m.app.go(start, .new);
    if (m.app.listing.path.len == 0) m.app.go(home, .new);
    if (m.app.listing.path.len == 0) m.app.go("/", .new);
    if (pick) |p| m.app.pickName(p);
    if (asked) |q| {
        var c: app_mod.Choose = .{ .kind = q.kind, .accept = q.accept, .filters = q.filters, .filter = q.filter, .typing = q.kind == .save };
        c.name.set(gpa, q.name, fs.stemEnd(q.name));
        m.app.choosing = c;
        m.title = try a.dupeSentinel(u8, if (q.title.len > 0) q.title else q.accept, 0);
        // The filter counts from the start.
        m.app.go(m.app.listing.path, .same);
    }

    try m.window.init(&display, .{
        .title = m.title orelse "Files",
        .app_id = "buzz",
        .size = .{ 660, 460 },
        .min_size = .{ 260, 200 },
        .decorations = chrome.decorations,
        .surface = .{ .format = .argb8888 },
    });
    defer m.window.deinit();
    var loop: surface.Loop = .init(&display.conn);
    m.bell = try loop.add(worker.wake, linux.POLL.IN);
    m.news = try loop.add(m.watch, linux.POLL.IN);
    if (m.look.fd >= 0) m.looked = try loop.add(m.look.fd, linux.POLL.IN);
    try loop.run(&m);
}

test {
    _ = chrome;
    _ = desktop_fonts;
    _ = zoom_mod;
    _ = @import("file_tests.zig");
    _ = @import("app_tests.zig");
    _ = @import("window_tests.zig");
    _ = Types;
    _ = ask;
    _ = portal;
    _ = apps_mod;
    _ = clip_mod;
    _ = icon_theme;
    _ = list;
    _ = look;
}
