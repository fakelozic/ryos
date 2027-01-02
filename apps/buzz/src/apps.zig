//! Which programs open a kind of file, and starting them: .desktop files and mimeapps.list, as the
//! freedesktop specs say. Read when first needed.

const std = @import("std");
const zui = @import("zui");
const fs = @import("shared").fs;
const trash = @import("shared").trash;
const recent = @import("shared").recent;
const Types = @import("types.zig").Types;

const linux = std.os.linux;
const sys = zui.os.sys;
const spawn = zui.os.spawn;
const cwd = linux.AT.FDCWD;

pub const App = struct {
    /// "org.gnome.gedit.desktop"
    id: []const u8,
    name: []const u8,
    exec: []const u8,
    icon: []const u8,
    /// "text/plain;text/html;"
    kinds: []const u8,
    terminal: bool,
};

pub const Apps = struct {
    arena: std.heap.ArenaAllocator,
    all: []const App = &.{},
    /// mimeapps.list files, the one that counts most first.
    lists: []const []const u8 = &.{},

    /// `data`: the folders programs keep shared data in. `config`: those for settings.
    pub fn load(gpa: std.mem.Allocator, data: []const []const u8, config: []const []const u8, desktop: []const u8) Apps {
        var s: Apps = .{ .arena = .init(gpa) };
        const a = s.arena.allocator();
        var all: std.ArrayList(App) = .empty;
        var seen: std.StringHashMapUnmanaged(void) = .empty;
        for (data) |dir| {
            const path = a.printSentinel("{s}/applications", .{dir}, 0) catch return s;
            folder(a, path, "", &all, &seen, 0) catch {};
        }
        s.all = all.items;
        var lists: std.ArrayList([]const u8) = .empty;
        const own = std.ascii.allocLowerString(a, std.mem.sliceTo(desktop, ':')) catch "";
        for ([_][]const []const u8{ config, data }, [_][]const u8{ "", "/applications" }) |dirs, sub| for (dirs) |dir| {
            if (own.len > 0) if (a.printSentinel("{s}{s}/{s}-mimeapps.list", .{ dir, sub, own }, 0)) |p| {
                if (trash.readWhole(a, p)) |t| lists.append(a, t) catch {};
            } else |_| {};
            if (a.printSentinel("{s}{s}/mimeapps.list", .{ dir, sub }, 0)) |p| {
                if (trash.readWhole(a, p)) |t| lists.append(a, t) catch {};
            } else |_| {}
        };
        s.lists = lists.items;
        return s;
    }

    pub fn deinit(s: *Apps) void {
        s.arena.deinit();
    }

    /// Every .desktop file below `path`; one in a folder is called "folder-name.desktop".
    fn folder(a: std.mem.Allocator, path: [:0]const u8, prefix: []const u8, all: *std.ArrayList(App), seen: *std.StringHashMapUnmanaged(void), deep: usize) !void {
        const fd = try fs.openDir(cwd, path, true);
        defer fs.close(fd);
        var names: fs.Names = .{ .fd = fd };
        while (try names.next()) |e| {
            const full = try fs.joinPath(a, path, e.name);
            if (!std.mem.endsWith(u8, e.name, ".desktop")) {
                if (deep < 3 and sys.entryKind(fd, e.name, e.type) == .directory) folder(a, full, try a.print("{s}{s}-", .{ prefix, e.name }), all, seen, deep + 1) catch {};
                continue;
            }
            const id = try a.print("{s}{s}", .{ prefix, e.name });
            // The first one found counts, even when all it says is that the app is hidden.
            if ((try seen.getOrPut(a, id)).found_existing) continue;
            const text = trash.readWhole(a, full) orelse continue;
            if (parse(a, id, text)) |app| try all.append(a, app);
        }
    }

    /// The programs for `kind`, the preferred one first. Those for a wider kind (plain text for a
    /// Python file) come after. `out` limits how many.
    pub fn openers(s: *const Apps, types: *const Types, kind_in: []const u8, out: []*const App) []*const App {
        var n: usize = 0;
        const kind = types.proper(kind_in);
        s.openersOf(kind, out, &n);
        var i: usize = 0;
        while (types.parent(kind, i)) |p| : (i += 1) {
            if (std.mem.eql(u8, p, "application/octet-stream")) continue;
            s.openersOf(p, out, &n);
            var k: usize = 0;
            while (types.parent(p, k)) |q| : (k += 1) if (!std.mem.eql(u8, q, "application/octet-stream")) s.openersOf(q, out, &n);
        }
        return out[0..n];
    }

    fn openersOf(s: *const Apps, kind: []const u8, out: []*const App, n: *usize) void {
        for ([_][]const u8{ "[Default Applications]", "[Added Associations]" }) |group| for (s.lists) |list| {
            var ids = std.mem.tokenizeScalar(u8, entry(list, group, kind) orelse continue, ';');
            while (ids.next()) |id| if (s.find(std.mem.trim(u8, id, " \r"))) |app| add(out, n, app);
        };
        for (s.all) |*app| {
            var kinds = std.mem.tokenizeScalar(u8, app.kinds, ';');
            const takes = while (kinds.next()) |k| {
                if (std.mem.eql(u8, k, kind)) break true;
            } else false;
            if (takes and !s.removed(kind, app.id)) add(out, n, app);
        }
    }

    fn removed(s: *const Apps, kind: []const u8, id: []const u8) bool {
        for (s.lists) |list| {
            var ids = std.mem.tokenizeScalar(u8, entry(list, "[Removed Associations]", kind) orelse continue, ';');
            while (ids.next()) |x| if (std.mem.eql(u8, x, id)) return true;
        }
        return false;
    }

    fn add(out: []*const App, n: *usize, app: *const App) void {
        for (out[0..n.*]) |o| if (o == app or std.mem.eql(u8, o.name, app.name)) return;
        if (n.* == out.len) return;
        out[n.*] = app;
        n.* += 1;
    }

    pub fn find(s: *const Apps, id: []const u8) ?*const App {
        for (s.all) |*app| if (std.mem.eql(u8, app.id, id)) return app;
        return null;
    }
};

/// The value of `key` in a group of a settings file.
fn entry(text: []const u8, group: []const u8, key: []const u8) ?[]const u8 {
    var in = false;
    var lines = std.mem.tokenizeAny(u8, text, "\r\n");
    while (lines.next()) |line| {
        if (line[0] == '[') {
            in = std.mem.eql(u8, std.mem.trimEnd(u8, line, " "), group);
            continue;
        }
        if (!in) continue;
        const kv = std.mem.cutScalar(u8, line, '=') orelse continue;
        if (std.mem.eql(u8, std.mem.trim(u8, kv[0], " "), key)) return std.mem.trim(u8, kv[1], " ");
    }
    return null;
}

fn parse(a: std.mem.Allocator, id: []const u8, text: []const u8) ?App {
    const g = "[Desktop Entry]";
    if (!std.mem.eql(u8, entry(text, g, "Type") orelse "Application", "Application")) return null;
    if (std.mem.eql(u8, entry(text, g, "Hidden") orelse "", "true")) return null;
    return .{
        .id = id,
        .name = entry(text, g, "Name") orelse id,
        .exec = plain(a, entry(text, g, "Exec") orelse return null) catch return null,
        .icon = entry(text, g, "Icon") orelse "",
        .kinds = entry(text, g, "MimeType") orelse "",
        .terminal = std.mem.eql(u8, entry(text, g, "Terminal") orelse "", "true"),
    };
}

/// Takes out the file format's own backslashes (\\ is one, \s a space).
fn plain(a: std.mem.Allocator, s: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < s.len) : (i += 1) {
        if (s[i] == '\\' and i + 1 < s.len) {
            i += 1;
            try out.append(a, switch (s[i]) {
                's' => ' ',
                'n' => '\n',
                't' => '\t',
                'r' => '\r',
                '\\' => '\\',
                else => |c| blk: {
                    try out.append(a, '\\');
                    break :blk c;
                },
            });
        } else try out.append(a, s[i]);
    }
    return out.items;
}

/// The words of an Exec line with `files` put where it wants them. `one` says it takes a single
/// file, so more of them need it started again.
pub fn words(a: std.mem.Allocator, app: *const App, files: []const [:0]const u8, one: *bool) ![]const [:0]const u8 {
    var out: std.ArrayList([:0]const u8) = .empty;
    one.* = false;
    var placed = false;
    var i: usize = 0;
    const s = app.exec;
    while (i < s.len) {
        while (i < s.len and s[i] == ' ') i += 1;
        if (i == s.len) break;
        var word: std.ArrayList(u8) = .empty;
        var quoted = false;
        var empty_ok = false;
        while (i < s.len and (quoted or s[i] != ' ')) : (i += 1) {
            if (s[i] == '"') {
                quoted = !quoted;
                empty_ok = true;
            } else if (s[i] == '\\' and quoted and i + 1 < s.len) {
                i += 1;
                try word.append(a, s[i]);
            } else if (s[i] == '%' and i + 1 < s.len) {
                i += 1;
                switch (s[i]) {
                    '%' => try word.append(a, '%'),
                    'f', 'u' => |c| if (files.len > 0) {
                        try word.appendSlice(a, if (c == 'f') files[0] else try uri(a, files[0]));
                        placed = true;
                        one.* = true;
                    },
                    'F', 'U' => |c| {
                        for (files) |f| try out.append(a, if (c == 'F') f else try uri(a, f));
                        placed = true;
                    },
                    'c' => try word.appendSlice(a, app.name),
                    else => {},
                }
            } else try word.append(a, s[i]);
        }
        if (word.items.len > 0 or empty_ok) try out.append(a, try a.dupeSentinel(u8, word.items, 0));
    }
    // It opens files, but doesn't say how: at the end.
    if (!placed and files.len > 0) {
        try out.append(a, files[0]);
        one.* = true;
    }
    return out.items;
}

pub fn uri(a: std.mem.Allocator, path: []const u8) ![:0]const u8 {
    var w: std.Io.Writer.Allocating = .init(a);
    try w.writer.writeAll("file://");
    try trash.escape(&w.writer, path);
    return a.dupeSentinel(u8, w.written(), 0);
}

/// A path from an address such as file:///home/me/a%20b, or null when it isn't a file here.
pub fn fromUri(a: std.mem.Allocator, s: []const u8) !?[:0]u8 {
    var rest = std.mem.cutPrefix(u8, s, "file://") orelse return null;
    // file://host/path: only this computer's.
    if (!std.mem.startsWith(u8, rest, "/")) {
        const slash = std.mem.findScalar(u8, rest, '/') orelse return null;
        if (!std.mem.eql(u8, rest[0..slash], "localhost")) return null;
        rest = rest[slash..];
    }
    const path = try trash.unescape(a, rest);
    defer a.free(path);
    if (std.mem.findScalar(u8, path, 0) != null) return null;
    return try a.dupeSentinel(u8, path, 0);
}

/// Terminals, and how each is told to run something.
const terminals = [_][2][]const u8{ .{ "xdg-terminal-exec", "" }, .{ "ghost-kitty", "-e" }, .{ "ghostty", "-e" }, .{ "foot", "" }, .{ "kitty", "" }, .{ "alacritty", "-e" }, .{ "konsole", "-e" }, .{ "gnome-terminal", "--" }, .{ "xterm", "-e" } };

/// Starts `argv`, in a terminal if it needs one, in the folder `in`. False: it can't be started.
pub fn start(a: std.mem.Allocator, env: sys.Environ, argv: []const [:0]const u8, terminal: bool, in: ?[:0]const u8) bool {
    return startAs(a, env, argv, terminal, in) != null;
}

/// The same; says which process it is.
pub fn startAs(a: std.mem.Allocator, env: sys.Environ, argv: []const [:0]const u8, terminal: bool, in: ?[:0]const u8) ?spawn.pid_t {
    var all: std.ArrayList([*:0]const u8) = .empty;
    if (terminal) {
        const t = for (terminals) |t| {
            if (spawn.onPath(env, t[0]) != null) break t;
        } else return null;
        all.append(a, a.dupeSentinel(u8, t[0], 0) catch return null) catch return null;
        // A terminal that keeps one process for all its windows forgets the folder it was started in.
        if (in != null and std.mem.eql(u8, t[0], "ghostty")) all.append(a, a.printSentinel("--working-directory={s}", .{in.?}, 0) catch return null) catch return null;
        if (t[1].len > 0 and argv.len > 0) all.append(a, a.dupeSentinel(u8, t[1], 0) catch return null) catch return null;
    }
    for (argv) |w| all.append(a, w) catch return null;
    if (all.items.len == 0 or all.items.len > 63) return null;
    const first = std.mem.span(all.items[0]);
    const path: sys.Path = if (std.mem.findScalar(u8, first, '/') != null) sys.Path.from(first) catch return null else spawn.onPath(env, first) orelse return null;
    // The child starts where we are: go there for a moment.
    var here: ?linux.fd_t = null;
    if (in) |dir| {
        here = fs.openDir(cwd, ".", true) catch null;
        _ = linux.chdir(dir);
    }
    defer if (here) |h| {
        _ = linux.fchdir(h);
        fs.close(h);
    };
    return spawn.spawn(path.z(), all.items, .{ .environ = env, .own_session = true, .own_group = true, .remove = &.{ "XDG_ACTIVATION_TOKEN", "DESKTOP_STARTUP_ID" } }) catch null;
}

/// Opens `files` with `app`.
/// `kind`: what they are, for the list of files used lately.
pub fn open(gpa: std.mem.Allocator, env: sys.Environ, app: *const App, files: []const [:0]const u8, kind: []const u8, in: ?[:0]const u8) bool {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var one = false;
    const argv = words(a, app, files[0..@min(files.len, 50)], &one) catch return false;
    if (!start(a, env, argv, app.terminal, in)) return false;
    defer if (a.alloc([]const u8, files.len)) |all| {
        for (all, files) |*o, f| o.* = f;
        // Without the ending, as the app itself writes it: else it would stand there twice.
        recent.add(gpa, env, .{ .id = std.mem.cutSuffix(u8, app.id, ".desktop") orelse app.id, .exec = app.exec }, all, kind);
    } else |_| {};
    if (one and files.len > 1) for (files[1..@min(files.len, 20)]) |f| {
        _ = start(a, env, words(a, app, &.{f}, &one) catch return true, app.terminal, in);
    };
    return true;
}

/// Whether opening a file of this kind means running it, when its mode allows that.
pub fn runs(kind: []const u8) bool {
    for ([_][]const u8{ "application/x-executable", "application/vnd.appimage", "application/x-iso9660-appimage" }) |k| if (std.mem.eql(u8, kind, k)) return true;
    return false;
}

/// How opening files went.
pub const Outcome = union(enum) {
    opened,
    /// This program should have, but didn't start.
    silent: []const u8,
    /// No program here opens them.
    nobody,
};

/// Opens `files`, all of the kind `kind`, with the usual program for it.
pub fn openKind(gpa: std.mem.Allocator, a: std.mem.Allocator, env: sys.Environ, known: *const Apps, types: *const Types, kind: []const u8, files: []const [:0]const u8, here: [:0]const u8) Outcome {
    var found: [1]*const App = undefined;
    const all = known.openers(types, kind, &found);
    if (all.len > 0) return if (open(gpa, env, all[0], files, kind, here)) .opened else .{ .silent = all[0].name };
    // Text can always be read in a terminal.
    const textual = std.mem.startsWith(u8, kind, "text/") or if (types.parent(kind, 0)) |p| std.mem.startsWith(u8, p, "text/") else false;
    if (textual) for ([_]?[]const u8{ env.get("VISUAL"), env.get("EDITOR"), "nano", "vim", "vi", "less" }) |e| {
        const editor = e orelse continue;
        if (editor.len == 0 or spawn.onPath(env, fs.baseName(editor)) == null) continue;
        const argv = [_][:0]const u8{ a.dupeSentinel(u8, editor, 0) catch return .nobody, files[0] };
        if (start(a, env, &argv, true, here)) return .opened;
    };
    return .nobody;
}

const testing = std.testing;

test "Exec lines" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const files = [_][:0]const u8{ "/a b", "/ü" };
    const cases = [_]struct { exec: []const u8, want: []const u8, one: bool }{
        .{ .exec = "glance %F", .want = "glance|/a b|/ü", .one = false },
        .{ .exec = "vlc --started-from-file %U", .want = "vlc|--started-from-file|file:///a%20b|file:///%C3%BC", .one = false },
        .{ .exec = "\"/opt/My App/run\" --x=\"a \\\"q\\\"\" %f", .want = "/opt/My App/run|--x=a \"q\"|/a b", .one = true },
        .{ .exec = "gimp", .want = "gimp|/a b", .one = true },
        .{ .exec = "x %i %c 100%%", .want = "x|App|100%|/a b", .one = true },
    };
    for (cases) |c| {
        var one = false;
        const app: App = .{ .id = "", .name = "App", .exec = c.exec, .icon = "", .kinds = "", .terminal = false };
        const got = try words(a, &app, &files, &one);
        try testing.expectEqualStrings(c.want, try std.mem.join(a, "|", @ptrCast(got)));
        try testing.expectEqual(c.one, one);
    }
    try testing.expectEqualStrings("/ü x", (try fromUri(a, "file:///%C3%BC%20x")).?);
    try testing.expectEqual(null, try fromUri(a, "https://x/y"));
    try testing.expectEqual(null, try fromUri(a, "file://server/y"));
}

test "who opens what" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var types: Types = .{ .arena = .init(testing.allocator), .parents = "text/x-python text/plain\n", .aliases = "image/jpg image/jpeg\n" };
    defer types.deinit();
    var apps: Apps = .{ .arena = .init(testing.allocator) };
    defer apps.deinit();
    apps.all = &.{
        parse(a, "edit.desktop", "[Desktop Entry]\nName=Edit\nExec=edit %F\nMimeType=text/plain;\n").?,
        parse(a, "view.desktop", "[Desktop Entry]\nName=View\nExec=view %F\nMimeType=image/jpeg;text/plain\n[Desktop Action x]\nName=No\n").?,
        parse(a, "py.desktop", "[Desktop Entry]\nName=Py\nExec=py\nMimeType=text/x-python;image/jpeg\n").?,
    };
    try testing.expectEqual(null, parse(a, "x", "[Desktop Entry]\nName=Gone\nHidden=true\nExec=x\n"));
    apps.lists = &.{"[Default Applications]\ntext/plain=view.desktop;\n[Removed Associations]\nimage/jpeg=py.desktop;\n"};
    var out: [8]*const App = undefined;
    const py = apps.openers(&types, "text/x-python", &out);
    try testing.expectEqual(3, py.len);
    try testing.expectEqualStrings("Py", py[0].name);
    try testing.expectEqualStrings("View", py[1].name);
    const jpg = apps.openers(&types, "image/jpg", &out);
    try testing.expectEqual(1, jpg.len);
    try testing.expectEqualStrings("View", jpg[0].name);
}
