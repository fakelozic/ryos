//! What isn't in Glow's own file: which app opens what, which apps start at login, what the panel and the
//! window program wrote down, and the time zone. All of it are small files that others read too.

const std = @import("std");
const zui = @import("zui");
const apps_mod = @import("apps");
const Name = @import("../app.zig").Name;
const Apps = apps_mod.Apps;
const sys = zui.os.sys;
const linux = std.os.linux;
const private_file = zui.os.private_file;
const Allocator = std.mem.Allocator;

const most = 1 << 20;

pub fn read(a: Allocator, path: []const u8) ?[]const u8 {
    const p = sys.Path.from(path) catch return null;
    return private_file.readAlloc(a, p.z(), most, null) catch null;
}

fn save(path: []const u8, words: []const u8) bool {
    if (std.fs.path.dirname(path)) |d| sys.makePath(d, 0o700) catch return false;
    private_file.replace(path, words) catch return false;
    return true;
}

fn config(env: sys.Environ, below: []const u8) ?sys.Path {
    if (env.folder("XDG_CONFIG_HOME")) |c| return sys.Path.join(&.{ c, below }) catch null;
    return sys.Path.join(&.{ env.folder("HOME") orelse return null, ".config", below }) catch null;
}
fn state(env: sys.Environ, below: []const u8) ?sys.Path {
    if (env.folder("XDG_STATE_HOME")) |c| return sys.Path.join(&.{ c, "ryo", below }) catch null;
    return sys.Path.join(&.{ env.folder("HOME") orelse return null, ".local/state/ryo", below }) catch null;
}

// ── files in groups, as .desktop files and mimeapps.list are ─────────────────────────────────

/// The value of `key` in `[group]`.
pub fn value(text: []const u8, group: []const u8, key: []const u8) ?[]const u8 {
    var in = false;
    var lines = std.mem.tokenizeAny(u8, text, "\r\n");
    while (lines.next()) |l| {
        if (l[0] == '[') {
            in = is(l, group);
            continue;
        }
        if (!in) continue;
        const k, const v = std.mem.cutScalar(u8, l, '=') orelse continue;
        if (std.mem.eql(u8, std.mem.trim(u8, k, " \t"), key)) return std.mem.trim(u8, v, " \t");
    }
    return null;
}
fn is(l: []const u8, group: []const u8) bool {
    const t = std.mem.trimEnd(u8, l, " \t\r");
    return t.len == group.len + 2 and t[t.len - 1] == ']' and std.mem.eql(u8, t[1 .. t.len - 1], group);
}

/// The same file with another value there. All else stays as it is. Null as the value: the line goes.
pub fn with(a: Allocator, text: []const u8, group: []const u8, key: []const u8, new: ?[]const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var in = false;
    var done = false;
    // Where a new line belongs: after the last one in the group that says something.
    var end: ?usize = null;
    var lines = std.mem.splitScalar(u8, std.mem.trimEnd(u8, text, "\n"), '\n');
    while (lines.next()) |l| {
        if (l.len > 0 and l[0] == '[') in = is(l, group);
        if (in) if (std.mem.cutScalar(u8, l, '=')) |kv| if (std.mem.eql(u8, std.mem.trim(u8, kv[0], " \t"), key)) {
            if (!done) if (new) |v| try out.print(a, "{s}={s}\n", .{ key, v });
            done = true;
            end = out.items.len;
            continue;
        };
        if (out.items.len == 0 and l.len == 0) continue;
        try out.print(a, "{s}\n", .{l});
        if (in and std.mem.trim(u8, l, " \t\r").len > 0) end = out.items.len;
    }
    const v = new orelse return out.items;
    if (done) return out.items;
    if (end) |at| {
        try out.insertSlice(a, at, try a.print("{s}={s}\n", .{ key, v }));
    } else try out.print(a, "{s}[{s}]\n{s}={s}\n", .{ if (out.items.len > 0) "\n" else "", group, key, v });
    return out.items;
}

// ── which app opens what ─────────────────────────────────────────────────────────────────────

pub const Use = enum { web, files, pics, film, write, term };
const uses = std.enums.values(Use);

/// The first is what an app must know to be asked at all. The others are given to it if it knows them.
fn kinds(u: Use) []const []const u8 {
    return switch (u) {
        .web => &.{ "x-scheme-handler/https", "x-scheme-handler/http", "text/html", "application/xhtml+xml" },
        .files => &.{"inode/directory"},
        .pics => &.{ "image/png", "image/jpeg", "image/webp", "image/gif", "image/bmp", "image/tiff", "image/avif", "image/heif", "image/jxl", "image/svg+xml" },
        .film => &.{ "video/mp4", "video/x-matroska", "video/webm", "video/quicktime", "video/x-msvideo", "video/mpeg", "video/ogg", "video/mp2t", "video/x-m4v" },
        .write => &.{ "text/plain", "text/markdown", "text/x-log", "application/json", "text/csv" },
        .term => &.{},
    };
}

pub const Defaults = struct {
    arena: std.heap.ArenaAllocator,
    ready: bool = false,
    /// The apps that can do it, by name, and the one that does.
    can: std.enums.EnumArray(Use, []const *const apps_mod.App) = .initFill(&.{}),
    now: std.enums.EnumArray(Use, ?usize) = .initFill(null),
    knows: std.StringHashMapUnmanaged([]const u8) = .empty,

    pub fn init(gpa: Allocator) Defaults {
        return .{ .arena = .init(gpa) };
    }
    pub fn deinit(d: *Defaults) void {
        d.arena.deinit();
    }
    /// The apps are others now: it is read again when somebody looks.
    pub fn stale(d: *Defaults) void {
        d.ready = false;
    }

    pub fn look(d: *Defaults, env: sys.Environ, apps: *const Apps) void {
        if (d.ready) return;
        d.ready = true;
        d.knows = .empty;
        d.can = .initFill(&.{});
        d.now = .initFill(null);
        _ = d.arena.reset(.free_all);
        d.fill(env, apps) catch {};
    }

    fn fill(d: *Defaults, env: sys.Environ, apps: *const Apps) !void {
        const a = d.arena.allocator();
        var can: std.enums.EnumArray(Use, std.ArrayList(*const apps_mod.App)) = .initFill(.empty);
        for (apps.all[0..apps.shown]) |*app| {
            const text = read(a, app.file) orelse continue;
            const mime = value(text, "Desktop Entry", "MimeType") orelse "";
            try d.knows.put(a, app.id, mime);
            for (uses) |u| {
                const good = if (u == .term) has(value(text, "Desktop Entry", "Categories") orelse "", "TerminalEmulator") else has(mime, kinds(u)[0]);
                if (good) try can.getPtr(u).append(a, app);
            }
        }
        // The person's own choice, then what came with the system, then the first that said it can.
        var lists: std.ArrayList([]const u8) = .empty;
        // In each folder, a list for RyOS alone goes before the one for all desktops.
        const names = [_][]const u8{ "ryokenstein-mimeapps.list", "mimeapps.list" };
        for (names) |n| if (config(env, n)) |p| if (read(a, p.slice())) |t| try lists.append(a, t);
        const set = env.get("XDG_CONFIG_DIRS") orelse "";
        var others = std.mem.tokenizeScalar(u8, if (set.len > 0) set else "/etc/xdg", ':');
        while (others.next()) |o| for (names) |n| if (read(a, try std.fs.path.join(a, &.{ o, n }))) |t| try lists.append(a, t);
        for (apps.folders) |f| for (names) |n| if (read(a, try std.fs.path.join(a, &.{ f, n }))) |t| try lists.append(a, t);
        const chosen = lists.items.len;
        for (apps.folders) |f| {
            if (read(a, try std.fs.path.join(a, &.{ f, "mimeinfo.cache" }))) |t| try lists.append(a, t);
        }
        for (uses) |u| {
            const list = can.get(u).items;
            d.can.set(u, list);
            if (u == .term) {
                const p = config(env, terminals) orelse continue;
                d.now.set(u, first(list, std.mem.trim(u8, firstLine(read(a, p.slice()) orelse ""), " \t")));
                if (d.now.get(u) == null) d.now.set(u, first(list, "com.mitchellh.ghostty.desktop"));
                continue;
            }
            for (lists.items, 0..) |t, i| {
                const v = value(t, if (i < chosen) "Default Applications" else "MIME Cache", kinds(u)[0]) orelse continue;
                var ids = std.mem.tokenizeScalar(u8, v, ';');
                while (ids.next()) |id| if (first(list, id)) |at| {
                    d.now.set(u, at);
                    break;
                };
                if (d.now.get(u) != null) break;
            }
        }
    }

    /// From now on the `at`th opens it. False: it couldn't be written.
    pub fn choose(d: *Defaults, env: sys.Environ, u: Use, at: usize) bool {
        const app = d.can.get(u)[at];
        const a = d.arena.allocator();
        const file = config(env, if (u == .term) terminals else "mimeapps.list") orelse return false;
        const id = a.print("{s}.desktop", .{app.id}) catch return false;
        var text = read(a, file.slice()) orelse "";
        if (u == .term) {
            // One in each line, the first counts.
            var out: std.ArrayList(u8) = .empty;
            out.print(a, "{s}\n", .{id}) catch return false;
            var lines = std.mem.tokenizeScalar(u8, text, '\n');
            while (lines.next()) |l| if (!std.mem.eql(u8, std.mem.trim(u8, l, " \t"), id)) out.print(a, "{s}\n", .{l}) catch return false;
            text = out.items;
        } else for (kinds(u)) |k| {
            if (!has(d.knows.get(app.id) orelse "", k)) continue;
            text = with(a, text, "Default Applications", k, a.print("{s};", .{id}) catch return false) catch return false;
        }
        if (!save(file.slice(), text)) return false;
        d.now.set(u, at);
        return true;
    }
};

const terminals = "xdg-terminals.list";

fn firstLine(t: []const u8) []const u8 {
    var lines = std.mem.tokenizeScalar(u8, t, '\n');
    while (lines.next()) |l| if (l[0] != '#' and l[0] != '/') return l;
    return "";
}
fn has(list: []const u8, one: []const u8) bool {
    var it = std.mem.tokenizeScalar(u8, list, ';');
    while (it.next()) |x| if (std.mem.eql(u8, std.mem.trim(u8, x, " "), one)) return true;
    return false;
}
fn first(list: []const *const apps_mod.App, file: []const u8) ?usize {
    const id = if (std.mem.endsWith(u8, file, ".desktop")) file[0 .. file.len - ".desktop".len] else return null;
    for (list, 0..) |app, i| if (std.mem.eql(u8, app.id, id)) return i;
    return null;
}

// ── what starts at login ─────────────────────────────────────────────────────────────────────

pub const Starts = struct {
    arena: std.heap.ArenaAllocator,
    ready: bool = false,
    on: std.StringHashMapUnmanaged(void) = .empty,

    pub fn init(gpa: Allocator) Starts {
        return .{ .arena = .init(gpa) };
    }
    pub fn deinit(s: *Starts) void {
        s.arena.deinit();
    }

    pub fn look(s: *Starts, env: sys.Environ, apps: *const Apps) void {
        if (s.ready) return;
        s.ready = true;
        s.on = .empty;
        _ = s.arena.reset(.free_all);
        const a = s.arena.allocator();
        for (apps.all[0..apps.shown]) |*app| {
            const text = read(a, (fileOf(env, app.id) orelse return).slice()) orelse given(a, env, app.id) orelse continue;
            if (!off(text)) s.on.put(a, a.dupe(u8, app.id) catch return, {}) catch return;
        }
    }
    fn off(text: []const u8) bool {
        return std.mem.eql(u8, value(text, "Desktop Entry", "Hidden") orelse "", "true") or
            std.mem.eql(u8, value(text, "Desktop Entry", "X-GNOME-Autostart-enabled") orelse "", "false");
    }
    /// What came with the system: it starts for everybody, until somebody turns it off for themselves.
    fn given(a: Allocator, env: sys.Environ, id: []const u8) ?[]const u8 {
        const set_ = env.get("XDG_CONFIG_DIRS") orelse "";
        var folders = std.mem.tokenizeScalar(u8, if (set_.len > 0) set_ else "/etc/xdg", ':');
        while (folders.next()) |f| if (read(a, a.print("{s}/autostart/{s}.desktop", .{ f, id }) catch return null)) |t| return t;
        return null;
    }
    fn fileOf(env: sys.Environ, id: []const u8) ?sys.Path {
        var b: [300]u8 = undefined;
        return config(env, std.fmt.bufPrint(&b, "autostart/{s}.desktop", .{id}) catch return null);
    }

    /// Turned off, its file stays and says so: it may hold more than we know of.
    pub fn set(s: *Starts, env: sys.Environ, app: *const apps_mod.App, on: bool) bool {
        const a = s.arena.allocator();
        const file = fileOf(env, app.id) orelse return false;
        var text = read(a, file.slice()) orelse given(a, env, app.id) orelse if (on) read(a, app.file) orelse return false else return true;
        text = with(a, text, "Desktop Entry", "Hidden", if (on) null else "true") catch return false;
        if (on) text = with(a, text, "Desktop Entry", "X-GNOME-Autostart-enabled", null) catch return false;
        if (!save(file.slice(), text)) return false;
        if (on) s.on.put(a, a.dupe(u8, app.id) catch return false, {}) catch return false else _ = s.on.remove(app.id);
        return true;
    }
};

// ── what the others wrote down ───────────────────────────────────────────────────────────────

/// The apps that were heard of: by the panel with a message, by the part `tray` in the background.
pub const Heard = struct { notify: []const []const u8 = &.{}, tray: []const []const u8 = &.{} };

pub fn heard(a: Allocator, env: sys.Environ) Heard {
    var all: Heard = .{};
    if (state(env, "heard.zon")) |p| if (read(a, p.slice())) |text| {
        all = zon(Heard, a, text) orelse .{};
    };
    // Before that was a part of its own, the panel kept them too.
    if (state(env, "tray.zon")) |p| if (read(a, p.slice())) |text| {
        if (zon(struct { heard: []const []const u8 = &.{} }, a, text)) |h| all.tray = h.heard;
    };
    return all;
}

/// So many windows have a place that is remembered.
pub fn places(gpa: Allocator, env: sys.Environ) usize {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const p = state(env, "places.zon") orelse return 0;
    const Place = struct { app: []const u8 = "" };
    return (zon([]const Place, a, read(a, p.slice()) orelse return 0) orelse return 0).len;
}
/// So many things are in the clipboard's list, as the panel tells it.
pub fn copies(env: sys.Environ) usize {
    const p = @import("../clip.zig").countPath(env) orelse return 0;
    var b: [32]u8 = undefined;
    const text = zui.os.private_file.read(p.z(), &b) catch return 0;
    return std.fmt.parseInt(usize, std.mem.trim(u8, text, " \n"), 10) catch 0;
}
pub fn forgetPlaces(env: sys.Environ) bool {
    const p = state(env, "places.zon") orelse return false;
    return save(p.slice(), ".{}\n");
}

fn zon(T: type, a: Allocator, text: []const u8) ?T {
    const source = a.dupeSentinel(u8, text, 0) catch return null;
    var wrong: std.zon.parse.Diagnostics = undefined;
    return std.zon.parse.fromSlice(T, .{ .gpa = a, .arena = a, .source = source, .diagnostics = &wrong, .ignore_unknown_fields = true }) catch null;
}

// ── the time zone ────────────────────────────────────────────────────────────────────────────

/// All there are, by the name of their town: "Europe/Lisbon".
pub fn zones(a: Allocator, now: []const u8) []const []const u8 {
    var list: std.ArrayList([]const u8) = .empty;
    const text = read(a, "/usr/share/zoneinfo/zone.tab") orelse read(a, "/usr/share/zoneinfo/tzdata.zi") orelse "";
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    while (lines.next()) |l| {
        if (l[0] == '#') continue;
        var parts = std.mem.splitScalar(u8, l, '\t');
        _ = parts.next();
        _ = parts.next();
        const name = parts.next() orelse continue;
        list.append(a, name) catch break;
    }
    const more = [_][]const u8{ "UTC", now };
    for (more) |m| {
        if (m.len == 0) continue;
        for (list.items) |z| {
            if (std.mem.eql(u8, z, m)) break;
        } else list.append(a, m) catch {};
    }
    std.mem.sort([]const u8, list.items, {}, struct {
        fn less(_: void, x: []const u8, y: []const u8) bool {
            return switch (std.ascii.orderIgnoreCase(tail(x), tail(y))) {
                .lt => true,
                .gt => false,
                .eq => std.mem.lessThan(u8, x, y),
            };
        }
    }.less);
    return list.items;
}
fn tail(z: []const u8) []const u8 {
    return z[if (std.mem.findScalarLast(u8, z, '/')) |i| i + 1 else 0..];
}
/// "America/Argentina/San_Juan": "San Juan".
pub fn town(a: Allocator, zone: []const u8) []const u8 {
    const t = a.dupe(u8, tail(zone)) catch return zone;
    std.mem.replaceScalar(u8, t, '_', ' ');
    return t;
}

pub fn zoneNow() Name {
    var buf: [500]u8 = undefined;
    const n = sys.check(linux.readlink("/etc/localtime", &buf, buf.len)) catch return .of("UTC");
    const at = std.mem.find(u8, buf[0..n], "zoneinfo/") orelse return .of("UTC");
    return .of(nameNow(buf[at + "zoneinfo/".len .. n]));
}

/// Towns that have another name now. The old ones are still found on many PCs, and in no list to choose from.
const renamed = [_][2][]const u8{
    .{ "America/Godthab", "America/Nuuk" },
    .{ "Asia/Calcutta", "Asia/Kolkata" },
    .{ "Asia/Dacca", "Asia/Dhaka" },
    .{ "Asia/Katmandu", "Asia/Kathmandu" },
    .{ "Asia/Rangoon", "Asia/Yangon" },
    .{ "Asia/Saigon", "Asia/Ho_Chi_Minh" },
    .{ "Atlantic/Faeroe", "Atlantic/Faroe" },
    .{ "Europe/Kiev", "Europe/Kyiv" },
};

fn nameNow(zone: []const u8) []const u8 {
    for (renamed) |r| if (std.mem.eql(u8, zone, r[0])) return r[1];
    return zone;
}

test "an old name of a town becomes the one that can be chosen" {
    try std.testing.expectEqualStrings("Europe/Kyiv", nameNow("Europe/Kiev"));
    try std.testing.expectEqualStrings("Europe/Lisbon", nameNow("Europe/Lisbon"));
}

// ── keyboards ────────────────────────────────────────────────────────────────────────────────

pub const Layout = struct { name: []const u8, title: []const u8 };

/// Those XKB knows, by title.
pub fn layouts(a: Allocator) []const Layout {
    var list: std.ArrayList(Layout) = .empty;
    const text = read(a, "/usr/share/X11/xkb/rules/evdev.lst") orelse "";
    var in = false;
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    while (lines.next()) |l| {
        if (l[0] == '!') {
            in = std.mem.startsWith(u8, l, "! layout");
            continue;
        }
        if (!in) continue;
        const t = std.mem.trim(u8, l, " ");
        const cut = std.mem.findScalar(u8, t, ' ') orelse continue;
        if (std.mem.eql(u8, t[0..cut], "custom")) continue;
        list.append(a, .{ .name = t[0..cut], .title = std.mem.trim(u8, t[cut..], " ") }) catch break;
    }
    if (list.items.len == 0) return &.{ .{ .name = "us", .title = "English (US)" }, .{ .name = "gb", .title = "English (UK)" }, .{ .name = "de", .title = "German" }, .{ .name = "in", .title = "Indian" } };
    std.mem.sort(Layout, list.items, {}, struct {
        fn less(_: void, x: Layout, y: Layout) bool {
            return std.ascii.orderIgnoreCase(x.title, y.title) == .lt;
        }
    }.less);
    return list.items;
}

const t_ = std.testing;

test "one value of a file in groups is changed, and the rest stays" {
    var arena: std.heap.ArenaAllocator = .init(t_.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const text = "# mine\n[Added Associations]\nimage/png=x.desktop;\n\n[Default Applications]\nimage/png=old.desktop\ntext/plain = a.desktop;b.desktop\n\n[Other]\nk=v\n";
    try t_.expectEqualStrings("a.desktop;b.desktop", value(text, "Default Applications", "text/plain").?);
    try t_.expectEqual(null, value(text, "Other", "image/png"));
    const one = try with(a, text, "Default Applications", "image/png", "new.desktop;");
    try t_.expectEqualStrings("# mine\n[Added Associations]\nimage/png=x.desktop;\n\n[Default Applications]\nimage/png=new.desktop;\ntext/plain = a.desktop;b.desktop\n\n[Other]\nk=v\n", one);
    const two = try with(a, one, "Default Applications", "video/mp4", "tape.desktop;");
    try t_.expectEqualStrings("tape.desktop;", value(two, "Default Applications", "video/mp4").?);
    try t_.expectEqualStrings("v", value(two, "Other", "k").?);
    try t_.expect(std.mem.find(u8, two, "b.desktop\nvideo/mp4=tape.desktop;\n\n[Other]") != null);
    try t_.expectEqualStrings("[G]\nk=v\n", try with(a, "", "G", "k", "v"));
    try t_.expectEqualStrings("[X]\na=b\n\n[G]\nk=v\n", try with(a, "[X]\na=b\n", "G", "k", "v"));
    try t_.expectEqualStrings("[G]\na=b\n", try with(a, "[G]\nk=v\na=b\n", "G", "k", null));
    try t_.expectEqualStrings("[G]\na=b\n", try with(a, "[G]\na=b\n", "G", "k", null));
}

fn put(dir: []const u8, below: []const u8, words: []const u8) !void {
    const p = try sys.Path.join(&.{ dir, below });
    try sys.makePath(std.fs.path.dirname(p.slice()).?, 0o700);
    try private_file.replace(p.slice(), words);
}

test "default apps and those that start at login, in files others read too" {
    const dirs = private_file.testing_dir;
    const dir = try dirs.make("ryo-defaults");
    defer dirs.removeTree(dir.slice()) catch {};
    const d = dir.slice();
    try put(d, "data/applications/a.desktop", "[Desktop Entry]\nName=Alpha\nExec=a\nMimeType=x-scheme-handler/https;text/html;text/plain;\n");
    try put(d, "data/applications/b.desktop", "[Desktop Entry]\nName=Beta\nExec=b\nMimeType=x-scheme-handler/https;x-scheme-handler/http;\nX-Mine=1\n");
    try put(d, "data/applications/t.desktop", "[Desktop Entry]\nName=Term\nExec=t\nCategories=System;TerminalEmulator;\n");
    try put(d, "data/applications/mimeinfo.cache", "[MIME Cache]\nx-scheme-handler/https=gone.desktop;b.desktop;a.desktop;\n");
    try put(d, "config/mimeapps.list", "[Added Associations]\ntext/html=z.desktop;\n");
    var line: [4][300]u8 = undefined;
    const block = [_:null]?[*:0]const u8{
        (try std.fmt.bufPrintSentinel(&line[3], "XDG_CONFIG_DIRS={s}/system", .{d}, 0)).ptr,
        (try std.fmt.bufPrintSentinel(&line[0], "XDG_DATA_HOME={s}/data", .{d}, 0)).ptr,
        (try std.fmt.bufPrintSentinel(&line[1], "XDG_CONFIG_HOME={s}/config", .{d}, 0)).ptr,
        (try std.fmt.bufPrintSentinel(&line[2], "XDG_DATA_DIRS={s}/none", .{d}, 0)).ptr,
    };
    const env: sys.Environ = .{ .block = &block };
    var apps: Apps = try .init(t_.allocator, env);
    defer apps.deinit();
    var x: Defaults = .init(t_.allocator);
    defer x.deinit();
    x.look(env, &apps);
    const at = struct {
        fn of(q: *Defaults, u: Use, id: []const u8) ?usize {
            for (q.can.get(u), 0..) |app, i| if (std.mem.eql(u8, app.id, id)) return i;
            return null;
        }
    };
    try t_.expectEqual(at.of(&x, .web, "b"), x.now.get(.web));
    try t_.expect(at.of(&x, .term, "t") != null and at.of(&x, .film, "a") == null);
    // A list for all desktops, and one for RyOS, which counts more.
    try put(d, "system/mimeapps.list", "[Default Applications]\nx-scheme-handler/https=a.desktop;\n");
    x.stale();
    x.look(env, &apps);
    try t_.expectEqual(at.of(&x, .web, "a"), x.now.get(.web));
    try put(d, "system/ryokenstein-mimeapps.list", "[Default Applications]\nx-scheme-handler/https=b.desktop;\n");
    x.stale();
    x.look(env, &apps);
    try t_.expectEqual(at.of(&x, .web, "b"), x.now.get(.web));
    try t_.expect(x.choose(env, .web, at.of(&x, .web, "a").?));
    try t_.expect(x.choose(env, .term, at.of(&x, .term, "t").?));
    const kept = read(x.arena.allocator(), (try sys.Path.join(&.{ d, "config/mimeapps.list" })).slice()).?;
    // Only what it can open is given to it.
    try t_.expectEqualStrings("[Added Associations]\ntext/html=z.desktop;\n\n[Default Applications]\nx-scheme-handler/https=a.desktop;\ntext/html=a.desktop;\n", kept);
    x.stale();
    x.look(env, &apps);
    try t_.expectEqual(at.of(&x, .web, "a"), x.now.get(.web));
    try t_.expectEqual(at.of(&x, .term, "t"), x.now.get(.term));

    var s: Starts = .init(t_.allocator);
    defer s.deinit();
    s.look(env, &apps);
    try t_.expectEqual(0, s.on.count());
    try t_.expect(s.set(env, apps.find("b").?, true));
    try t_.expect(s.set(env, apps.find("a").?, false));
    s.ready = false;
    s.look(env, &apps);
    try t_.expect(s.on.count() == 1 and s.on.contains("b"));
    try t_.expect(s.set(env, apps.find("b").?, false));
    s.ready = false;
    s.look(env, &apps);
    try t_.expectEqual(0, s.on.count());
    // One the system starts for everybody, turned off by this person.
    try put(d, "system/autostart/t.desktop", "[Desktop Entry]\nName=Term\nExec=t\n");
    for ([_]bool{ true, false }) |on| {
        s.ready = false;
        s.look(env, &apps);
        try t_.expectEqual(on, s.on.contains("t"));
        try t_.expect(s.set(env, apps.find("t").?, false));
    }
    const own = read(s.arena.allocator(), (try sys.Path.join(&.{ d, "config/autostart/b.desktop" })).slice()).?;
    try t_.expect(value(own, "Desktop Entry", "X-Mine") != null and std.mem.eql(u8, value(own, "Desktop Entry", "Hidden").?, "true"));
}

test "what the panel and the window program wrote down" {
    const dirs = private_file.testing_dir;
    const dir = try dirs.make("ryo-heard");
    defer dirs.removeTree(dir.slice()) catch {};
    var line: [300]u8 = undefined;
    const block = [_:null]?[*:0]const u8{(try std.fmt.bufPrintSentinel(&line, "XDG_STATE_HOME={s}", .{dir.slice()}, 0)).ptr};
    const env: sys.Environ = .{ .block = &block };
    var arena: std.heap.ArenaAllocator = .init(t_.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t_.expect(heard(a, env).notify.len == 0 and places(t_.allocator, env) == 0);
    try put(dir.slice(), "ryo/heard.zon", ".{ .notify = .{ \"slack\", \"x\" }, .tray = .{\"steam\"}, .later = 1 }");
    try put(dir.slice(), "ryo/places.zon", ".{ .{ .app = \"a\", .x = 1, .y = 2, .w = 3, .h = 4 }, .{ .app = \"b\" } }");
    const h = heard(a, env);
    try t_.expect(h.notify.len == 2 and h.tray.len == 1);
    try t_.expectEqualStrings("steam", h.tray[0]);
    try t_.expectEqual(2, places(t_.allocator, env));
    try t_.expect(forgetPlaces(env));
    try t_.expectEqual(0, places(t_.allocator, env));
    try put(dir.slice(), "ryo/tray.zon", ".{ .heard = .{ \"slack\", \"steam\" } }");
    try t_.expectEqual(2, heard(a, env).tray.len);
    try put(dir.slice(), "ryo/heard.zon", "nonsense");
    try t_.expectEqual(0, heard(a, env).notify.len);
    try t_.expectEqualStrings("slack", heard(a, env).tray[0]);
}

test "time zones and keyboards of this PC" {
    var arena: std.heap.ArenaAllocator = .init(t_.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t_.expectEqualStrings("San Juan", town(a, "America/Argentina/San_Juan"));
    const z = zones(a, "Mars/Base");
    var seen: usize = 0;
    for (z) |one| seen += @intFromBool(std.mem.eql(u8, one, "Mars/Base") or std.mem.eql(u8, one, "UTC"));
    try t_.expectEqual(2, seen);
    try t_.expect(layouts(a).len >= 4);
}
