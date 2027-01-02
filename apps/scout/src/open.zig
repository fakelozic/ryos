//! Opening what was picked. An app is started from its .desktop file; files and folders are left to
//! Buzz, which knows what opens what, or to the desktop where Buzz isn't there.

const std = @import("std");
const zui = @import("zui");
const theme = @import("shared").icon_theme;
const sys = zui.os.sys;
const spawn = zui.os.spawn;
const linux = std.os.linux;

/// Terminals, and how each is told to run something.
const terminals = [_][2][]const u8{ .{ "xdg-terminal-exec", "" }, .{ "ghost-kitty", "-e" }, .{ "ghostty", "-e" }, .{ "foot", "" }, .{ "kitty", "" }, .{ "alacritty", "-e" }, .{ "konsole", "-e" }, .{ "gnome-terminal", "--" }, .{ "xterm", "-e" } };

/// `token` lets the new window come to the front.
/// `with`: what it is started with, for a thing inside it.
pub fn app(gpa: std.mem.Allocator, env: sys.Environ, desktop_file: []const u8, with: []const u8, token: []const u8) bool {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const path = sys.Path.from(desktop_file) catch return false;
    const text = theme.readAlloc(a, path.z(), 1 << 20) orelse return false;
    const line = plain(a, entry(text, "Exec") orelse return false) catch return false;
    const words = split(a, line, entry(text, "Name") orelse "") catch return false;
    if (words.len == 0) return false;
    var all: std.ArrayList([*:0]const u8) = .empty;
    if (std.mem.eql(u8, entry(text, "Terminal") orelse "", "true")) {
        const t = for (terminals) |t| {
            if (spawn.onPath(env, t[0]) != null) break t;
        } else return false;
        for (t) |w| if (w.len > 0) all.append(a, a.dupeSentinel(u8, w, 0) catch return false) catch return false;
    }
    for (words) |w| all.append(a, w) catch return false;
    if (with.len > 0) all.append(a, a.dupeSentinel(u8, with, 0) catch return false) catch return false;
    if (entry(text, "Path")) |in| if (in.len > 0) {
        const p = sys.Path.from(in) catch return false;
        _ = linux.chdir(p.z());
    };
    return start(env, all.items, token);
}

/// A thing inside an app: the app's file, and behind "#" what the app is started with.
pub fn thing(gpa: std.mem.Allocator, env: sys.Environ, path: []const u8, token: []const u8) bool {
    const at = between(path) orelse return false;
    return app(gpa, env, path[0..at], path[at + 1 ..], token);
}
fn between(path: []const u8) ?usize {
    const end = ".desktop";
    return (std.mem.find(u8, path, end ++ "#") orelse return null) + end.len;
}

pub fn file(env: sys.Environ, path: []const u8, token: []const u8) bool {
    const p = sys.Path.from(path) catch return false;
    if (spawn.onPath(env, "buzz") != null) return start(env, &.{ "buzz", p.z() }, token);
    return start(env, &.{ "xdg-open", p.z() }, token);
}

/// The folder it is in, with it picked where that can be asked for.
pub fn show(env: sys.Environ, path: []const u8, token: []const u8) bool {
    const p = sys.Path.from(path) catch return false;
    if (spawn.onPath(env, "buzz") != null) return start(env, &.{ "buzz", "--pick", p.z() }, token);
    const in = sys.Path.from(p.parent() orelse "/") catch return false;
    return start(env, &.{ "xdg-open", in.z() }, token);
}

fn start(env: sys.Environ, argv: []const [*:0]const u8, token: []const u8) bool {
    if (argv.len == 0 or argv.len > 63) return false;
    const first = std.mem.span(argv[0]);
    const path: sys.Path = if (std.mem.findScalar(u8, first, '/') != null) sys.Path.from(first) catch return false else spawn.onPath(env, first) orelse return false;
    const vars = [_]spawn.Var{ .{ .name = "XDG_ACTIVATION_TOKEN", .value = token }, .{ .name = "DESKTOP_STARTUP_ID", .value = token } };
    _ = spawn.spawn(path.z(), argv, .{
        .environ = env,
        .own_session = true,
        .remove = &.{ "XDG_ACTIVATION_TOKEN", "DESKTOP_STARTUP_ID" },
        .set = if (token.len > 0) &vars else &.{},
    }) catch return false;
    return true;
}

/// The value of `key` in a .desktop file's own group.
fn entry(text: []const u8, key: []const u8) ?[]const u8 {
    var in = false;
    var lines = std.mem.tokenizeAny(u8, text, "\r\n");
    while (lines.next()) |line| {
        if (line[0] == '[') {
            if (in) return null;
            in = std.mem.eql(u8, std.mem.trimEnd(u8, line, " "), "[Desktop Entry]");
            continue;
        }
        if (!in) continue;
        const k, const v = std.mem.cutScalar(u8, line, '=') orelse continue;
        if (std.mem.eql(u8, std.mem.trim(u8, k, " \t"), key)) return std.mem.trim(u8, v, " \t");
    }
    return null;
}

/// Takes out the file format's own backslashes (\\ is one, \s a space).
fn plain(a: std.mem.Allocator, s: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < s.len) : (i += 1) {
        if (s[i] != '\\' or i + 1 == s.len) {
            try out.append(a, s[i]);
            continue;
        }
        i += 1;
        switch (s[i]) {
            's' => try out.append(a, ' '),
            'n' => try out.append(a, '\n'),
            't' => try out.append(a, '\t'),
            'r' => try out.append(a, '\r'),
            '\\' => try out.append(a, '\\'),
            else => |c| try out.appendSlice(a, &.{ '\\', c }),
        }
    }
    return out.items;
}

/// The words of an Exec line, without the places for files: nothing is opened with it.
fn split(a: std.mem.Allocator, s: []const u8, name: []const u8) ![]const [*:0]const u8 {
    var out: std.ArrayList([*:0]const u8) = .empty;
    var i: usize = 0;
    while (i < s.len) {
        while (i < s.len and s[i] == ' ') i += 1;
        if (i == s.len) break;
        var word: std.ArrayList(u8) = .empty;
        var quoted = false;
        var empty_ok = false;
        while (i < s.len and (quoted or s[i] != ' ')) : (i += 1) switch (s[i]) {
            '"' => {
                quoted = !quoted;
                empty_ok = true;
            },
            '\\' => if (quoted and i + 1 < s.len) {
                i += 1;
                try word.append(a, s[i]);
            } else try word.append(a, '\\'),
            '%' => if (i + 1 < s.len) {
                i += 1;
                if (s[i] == '%') try word.append(a, '%');
                if (s[i] == 'c') try word.appendSlice(a, name);
            },
            else => |c| try word.append(a, c),
        };
        if (word.items.len > 0 or empty_ok) try out.append(a, try a.dupeSentinel(u8, word.items, 0));
    }
    return out.items;
}

const testing = std.testing;

test "a thing is the app and what it is started with" {
    const path = "/a#b/x.desktop#mouse/#1";
    const at = between(path).?;
    try testing.expectEqualStrings("/a#b/x.desktop", path[0..at]);
    try testing.expectEqualStrings("mouse/#1", path[at + 1 ..]);
    try testing.expectEqual(null, between("/a#b/x.desktop"));
}

test "the words that start an app" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cases = [_][2][]const u8{
        .{ "firefox %u", "firefox" },
        .{ "\"/opt/My App/run\" --x=\"a \\\\\"q\\\\\"\" %F", "/opt/My App/run|--x=a \"q\"" },
        .{ "sh -c \"echo \\\\$HOME; exit\"", "sh|-c|echo $HOME; exit" },
        .{ "x %i %c 100%% \"\"", "x|App|100%|" },
        .{ "", "" },
        .{ "%", "" },
    };
    for (cases) |c| {
        const words = try split(a, try plain(a, c[0]), "App");
        var got: std.ArrayList(u8) = .empty;
        for (words, 0..) |w, i| {
            if (i > 0) try got.append(a, '|');
            try got.appendSlice(a, std.mem.span(w));
        }
        try testing.expectEqualStrings(c[1], got.items);
    }
    const text = "[Desktop Entry]\r\nName = A \nExec=a\n[Desktop Action b]\nName=B\nTerminal=true\n";
    try testing.expectEqualStrings("A", entry(text, "Name").?);
    try testing.expectEqual(null, entry(text, "Terminal"));
}
