//! The settings: a small file of `name = value` lines, read at the start and again whenever it is
//! saved. A line that is wrong is told, and the rest of the file still counts.

const std = @import("std");
const zui = @import("zui");
const theme = @import("theme.zig");

const sys = zui.os.sys;
const linux = std.os.linux;
const private_file = zui.os.private_file;
const Look = zui.dbus.look.Look;

/// What the file is made of when there is none.
pub const template =
    \\# ghost-kitty's settings. What you save here shows at once.
    \\# Take the # away from a line to use it.
    \\
    \\# The font, by its name. Without this line it is the desktop's.
    \\# font = JetBrains Mono
    \\# font-size = 14
    \\# thin, extra-light, light, regular, medium, semibold, bold, extra-bold or black.
    \\# font-style = regular
    \\
    \\# glow, glow-light, gruvbox, tokyo-night, nord, everforest, catppuccin-mocha or rose-pine-dawn.
    \\# Without this line the window is as light or dark as the desktop.
    \\# The button at the top of the window chooses one too. "Config" there is what this file says,
    \\# and it is that again as soon as this line is changed.
    \\# theme = glow
    \\
    \\# Blur what is behind the window, and how solid the window is (30 to 100).
    \\# blur = yes
    \\# opacity = 85
    \\# What shines through it: wallpaper, or windows for those behind it. Without this line it is as
    \\# Settings has it for all apps. Only RyOS can show the wallpaper alone; elsewhere it is always both.
    \\# behind = wallpaper
    \\
    \\# block, bar or underline. It counts for new tabs.
    \\# cursor = block
    \\
    \\# How much each tab remembers to scroll back to, in megabytes. It counts for new tabs.
    \\# scrollback = 10
    \\
    \\# Ask before a tab is closed in which something still runs, and before text is
    \\# pasted that would run at once.
    \\# ask-before-closing = yes
    \\# ask-before-pasting = yes
    \\
    \\# Colours of your own, over those of the theme.
    \\# background = #181b1d
    \\# foreground = #dfe3e5
    \\# cursor-color = #dfe3e5
    \\# selection = #2a3058
    \\# accent = #ff8045
    \\# color0 = #343b3f
    \\# (up to color15)
    \\
;

pub const Cursor = enum { block, bar, underline };
/// What shines through the window. The numbers are those of `ryo_frost_v1`.
pub const Behind = enum(u32) { windows = 0, wallpaper = 1, settings = 2 };
/// How thick the letters are, as CSS counts it.
pub const Style = enum(u16) { thin = 100, @"extra-light" = 200, light = 300, regular = 400, medium = 500, semibold = 600, bold = 700, @"extra-bold" = 800, black = 900 };
pub const sizes = [2]f32{ 6, 60 };
const most_read = 64 << 10;

pub const Config = struct {
    font_buf: [64]u8 = @splat(0),
    font_len: u8 = 0,
    font_size: f32 = 14,
    /// Null: as the desktop has it.
    font_style: ?Style = null,
    /// The colours in use: `own`, or the theme `picked` in the window's list.
    scheme: theme.Scheme = theme.of(.{}),
    /// What the file says, and which theme that is, in `theme.all`.
    own: theme.Scheme = theme.of(.{}),
    own_theme: ?u8 = null,
    picked: ?u8 = null,
    blur: bool = true,
    /// From 0 to 1. Null: solid, but a little see-through over blur.
    opacity: ?f32 = null,
    behind: Behind = .settings,
    cursor: Cursor = .block,
    /// In bytes.
    scrollback: usize = 10_000_000,
    ask_close: bool = true,
    ask_paste: bool = true,
    /// What is wrong with the file, for the person.
    trouble_buf: [120]u8 = @splat(0),
    trouble_len: u8 = 0,

    pub fn font(c: *const Config) []const u8 {
        return c.font_buf[0..c.font_len];
    }
    pub fn trouble(c: *const Config) ?[]const u8 {
        return if (c.trouble_len == 0) null else c.trouble_buf[0..c.trouble_len];
    }

    /// The first thing wrong is enough: it is mended first.
    fn tell(c: *Config, line: usize, comptime what: []const u8, args: anytype) void {
        if (c.trouble_len > 0) return;
        const said = std.fmt.bufPrint(&c.trouble_buf, "Settings, line {d}: " ++ what, .{line} ++ args) catch &c.trouble_buf;
        c.trouble_len = @intCast(said.len);
    }

    /// Without a theme the colours are those of `desk`, the desktop.
    pub fn parse(words: []const u8, desk: Look) Config {
        // The theme first, wherever it stands: single colours go over it. Without one, a background or letters
        // of one's own say whether the rest is to be light or dark, or it couldn't be read.
        var chosen: ?u8 = null;
        var ground: ?u24 = null;
        var ink: ?u24 = null;
        var lines = std.mem.splitScalar(u8, words, '\n');
        while (lines.next()) |raw| if (split(raw)) |it| {
            if (std.mem.eql(u8, it[0], "theme")) chosen = theme.indexOf(it[1]) orelse chosen;
            if (std.mem.eql(u8, it[0], "background")) ground = color(it[1]) catch ground;
            if (std.mem.eql(u8, it[0], "foreground")) ink = color(it[1]) catch ink;
        };
        var like = desk;
        if (ground) |n| like.dark = !theme.isLight(n) else if (ink) |n| like.dark = theme.isLight(n);
        var c: Config = .{ .own_theme = chosen, .scheme = if (chosen) |i| theme.all[i] else theme.of(like) };
        lines.reset();
        var n: usize = 0;
        while (lines.next()) |raw| {
            n += 1;
            const line = std.mem.trim(u8, raw, " \t\r");
            if (line.len == 0 or line[0] == '#') continue;
            const it = split(raw) orelse {
                c.tell(n, "it needs a name, \"=\" and a value", .{});
                continue;
            };
            c.set(it[0], it[1]) catch |err| switch (err) {
                error.Unknown => c.tell(n, "there is no setting \"{s}\"", .{it[0][0..@min(it[0].len, 24)]}),
                error.Value => c.tell(n, "\"{s}\" doesn't fit {s}", .{ it[1][0..@min(it[1].len, 24)], it[0] }),
            };
        }
        c.own = c.scheme;
        return c;
    }

    /// Wears the theme that was picked in the list, by `words` of the file that keeps it. What the settings say of colours
    /// counts for their own theme only. A pick is over once the settings name another theme than they did then.
    pub fn wear(c: *Config, words: []const u8) void {
        const line = std.mem.trimEnd(u8, words, "\n");
        const name, const over = std.mem.cut(u8, line, " over ") orelse return;
        const i = theme.indexOf(name) orelse return;
        if (!std.mem.eql(u8, over, idOf(c.own_theme))) return;
        c.picked = i;
        c.scheme = theme.all[i];
    }
    /// What `wear` reads.
    pub fn pickWords(c: *const Config, buf: []u8, i: u8) []const u8 {
        return std.fmt.bufPrint(buf, "{s} over {s}\n", .{ idOf(i), idOf(c.own_theme) }) catch unreachable;
    }
    fn idOf(i: ?u8) []const u8 {
        return if (i) |k| theme.ids[k] else "none";
    }

    fn split(raw: []const u8) ?[2][]const u8 {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0 or line[0] == '#') return null;
        const name, const value = std.mem.cutScalar(u8, line, '=') orelse return null;
        const v = std.mem.trim(u8, std.mem.trim(u8, value, " \t"), "\"");
        if (v.len == 0) return null;
        return .{ std.mem.trim(u8, name, " \t"), v };
    }

    fn set(c: *Config, name: []const u8, v: []const u8) error{ Unknown, Value }!void {
        const Name = enum { font, @"font-size", @"font-style", theme, blur, opacity, behind, cursor, scrollback, @"ask-before-closing", @"ask-before-pasting", background, foreground, @"cursor-color", selection, accent };
        const which = std.meta.stringToEnum(Name, name) orelse {
            const digits = std.mem.cutPrefix(u8, name, "color") orelse return error.Unknown;
            const i = std.fmt.parseInt(u8, digits, 10) catch return error.Unknown;
            if (i > 15) return error.Unknown;
            c.scheme.ansi[i] = try color(v);
            return;
        };
        switch (which) {
            .font => {
                if (v.len > c.font_buf.len) return error.Value;
                @memcpy(c.font_buf[0..v.len], v);
                c.font_len = @intCast(v.len);
            },
            .@"font-size" => c.font_size = try number(v, sizes[0], sizes[1]),
            .@"font-style" => c.font_style = std.meta.stringToEnum(Style, v) orelse return error.Value,
            .theme => if (theme.indexOf(v) == null) return error.Value,
            .blur => c.blur = try yes(v),
            .behind => c.behind = std.meta.stringToEnum(Behind, v) orelse return error.Value,
            .opacity => c.opacity = try number(v, 30, 100) / 100,
            .cursor => c.cursor = std.meta.stringToEnum(Cursor, v) orelse return error.Value,
            .scrollback => c.scrollback = @as(usize, @intFromFloat(try number(v, 0, 1000))) * 1_000_000,
            .@"ask-before-closing" => c.ask_close = try yes(v),
            .@"ask-before-pasting" => c.ask_paste = try yes(v),
            .background => c.scheme.background = try color(v),
            .foreground => c.scheme.foreground = try color(v),
            .@"cursor-color" => c.scheme.cursor = try color(v),
            .selection => c.scheme.selection = try color(v),
            .accent => c.scheme.accent = try color(v),
        }
    }

    fn number(v: []const u8, least: f32, most: f32) error{Value}!f32 {
        const n = std.fmt.parseFloat(f32, std.mem.trimEnd(u8, v, "% ")) catch return error.Value;
        return if (n >= least and n <= most) n else error.Value;
    }
    fn yes(v: []const u8) error{Value}!bool {
        for ([_][]const u8{ "yes", "true", "on" }) |w| if (std.ascii.eqlIgnoreCase(v, w)) return true;
        for ([_][]const u8{ "no", "false", "off" }) |w| if (std.ascii.eqlIgnoreCase(v, w)) return false;
        return error.Value;
    }
    fn color(v: []const u8) error{Value}!u24 {
        const digits = std.mem.trimStart(u8, v, "#");
        if (digits.len != 6) return error.Value;
        return std.fmt.parseInt(u24, digits, 16) catch error.Value;
    }
};

/// The file, and word of when it was saved.
pub const File = struct {
    folder: ?sys.Path,
    path: ?sys.Path,
    /// Where the theme picked in the window's list is kept: not in the settings, which are the person's.
    state: ?sys.Path = null,
    fd: sys.fd_t = -1,
    /// While there is no folder yet, the one it will be in is watched.
    above: ?i32 = null,

    pub fn init(env: sys.Environ) File {
        const folder = sys.appFolder(env, "XDG_CONFIG_HOME", ".config", "ghost-kitty") catch null;
        var f: File = .{ .folder = folder, .path = if (folder) |d| sys.Path.join(&.{ d.slice(), "config" }) catch null else null };
        f.state = sys.appFolder(env, "XDG_STATE_HOME", ".local/state", "ghost-kitty") catch null;
        if (sys.check(linux.inotify_init1(linux.IN.NONBLOCK | linux.IN.CLOEXEC))) |fd| f.fd = @intCast(fd) else |_| {}
        f.watch();
        return f;
    }

    pub fn deinit(f: *File) void {
        if (f.fd >= 0) sys.close(f.fd);
    }

    /// The folder, for editors that put a new file in the old one's place; and the file itself, which may be
    /// a link into a folder elsewhere (as people keep their settings). Asking twice for one is harmless.
    fn watch(f: *File) void {
        if (f.fd < 0) return;
        // A link is only made, never written.
        const saved = linux.IN.CLOSE_WRITE | linux.IN.MOVED_TO | linux.IN.DELETE | linux.IN.CREATE;
        if (f.folder) |*d| if (sys.check(linux.inotify_add_watch(f.fd, d.z(), saved | linux.IN.ONLYDIR))) |_| {
            if (f.above) |wd| _ = linux.inotify_rm_watch(f.fd, wd);
            f.above = null;
        } else |_| if (parent(d.slice())) |up| {
            const wd = sys.check(linux.inotify_add_watch(f.fd, up.z(), linux.IN.CREATE | linux.IN.MOVED_TO | linux.IN.ONLYDIR));
            f.above = if (wd) |n| @intCast(n) else |_| null;
            // It may have come just now.
            _ = linux.inotify_add_watch(f.fd, d.z(), saved | linux.IN.ONLYDIR);
        };
        if (f.path) |*p| _ = linux.inotify_add_watch(f.fd, p.z(), linux.IN.CLOSE_WRITE);
        if (f.state) |*p| _ = linux.inotify_add_watch(f.fd, p.z(), linux.IN.MOVED_TO | linux.IN.DELETE | linux.IN.ONLYDIR);
    }

    fn parent(path: []const u8) ?sys.Path {
        const i = std.mem.findScalarLast(u8, path, '/') orelse return null;
        return if (i > 0) sys.Path.from(path[0..i]) catch null else null;
    }

    /// The settings as they are now. Without a file, the ones we chose.
    pub fn read(f: *File, gpa: std.mem.Allocator, desk: Look) Config {
        var c = f.readOwn(gpa, desk);
        var buf: [100]u8 = undefined;
        if (f.pickPath()) |p| if (private_file.read(p.z(), &buf)) |words| c.wear(words) else |_| {};
        return c;
    }

    fn pickPath(f: *const File) ?sys.Path {
        return sys.Path.join(&.{ (f.state orelse return null).slice(), "theme" }) catch null;
    }

    /// Theme `i` was picked in the list; null: what the settings say. Every window hears of it.
    pub fn pick(f: *File, c: *const Config, i: ?u8) !void {
        const path = f.pickPath() orelse return error.NoFolder;
        var buf: [100]u8 = undefined;
        if (i) |k| return private_file.replaceQuick(path.slice(), c.pickWords(&buf, k));
        sys.unlink(path.z()) catch |err| if (err != error.NotFound) return err;
    }

    fn readOwn(f: *File, gpa: std.mem.Allocator, desk: Look) Config {
        const none: Config = .parse("", desk);
        const path = if (f.path) |*p| p else return none;
        const fd = sys.open(path.z(), .{ .CLOEXEC = true, .NONBLOCK = true }, 0) catch return none;
        defer sys.close(fd);
        const buf = gpa.alloc(u8, most_read) catch return none;
        defer gpa.free(buf);
        var n: usize = 0;
        while (n < buf.len) {
            const got = sys.read(fd, buf[n..]) catch break;
            if (got == 0) break;
            n += got;
        }
        return .parse(buf[0..n], desk);
    }

    /// Something happened in the folder.
    pub fn heard(f: *File) void {
        var buf: [4096]u8 align(8) = undefined;
        while ((sys.read(f.fd, &buf) catch 0) > 0) {}
        f.watch();
    }

    /// Makes the folders and the file that aren't there yet, so that whoever looks for the settings finds them. The file's path,
    /// to be opened.
    pub fn make(f: *File) ?[*:0]const u8 {
        const folder = if (f.folder) |*d| d else return null;
        const path = if (f.path) |*p| p else return null;
        if (parent(folder.slice())) |up| _ = linux.mkdir(up.z(), 0o700);
        _ = linux.mkdir(folder.z(), 0o700);
        if (sys.open(path.z(), .{ .ACCMODE = .WRONLY, .CREAT = true, .EXCL = true, .CLOEXEC = true }, 0o644)) |fd| {
            defer sys.close(fd);
            sys.writeAll(fd, template) catch {};
        } else |_| {}
        if (f.state) |*p| sys.makePath(p.slice(), 0o700) catch {};
        f.watch();
        return path.z();
    }
};

test "settings: what is there counts, what is wrong is told, and the theme comes first" {
    const t = std.testing;
    const c: Config = .parse("color1 = #010203\ntheme = nord\n\n# x\nfont = \"Fira Code\"\nopacity = 70%\nblur=no\nfont-size = 200\nblurr = 1\n", .{});
    try t.expectEqual(@as(u24, 0x010203), c.scheme.ansi[1]);
    try t.expectEqual(@as(u24, 0x2e3440), c.scheme.background);
    try t.expectEqualStrings("Fira Code", c.font());
    try t.expectEqual(@as(?f32, 0.7), c.opacity);
    try t.expect(!c.blur);
    try t.expectEqual(@as(f32, 14), c.font_size);
    try t.expectEqualStrings("Settings, line 8: \"200\" doesn't fit font-size", c.trouble().?);
    try t.expectEqualStrings("Settings, line 1: there is no setting \"blurr\"", Config.parse("blurr = 1", .{}).trouble().?);
    try t.expect(Config.parse(template, .{}).trouble() == null);
}

test "without a theme the colours are the desktop's, and still can be read when one of them is changed" {
    const t = std.testing;
    const light: Look = zui.dbus.look.sample(false);
    try t.expect(!Config.parse("", .{}).scheme.light());
    const c: Config = .parse("font-size = 12", light);
    try t.expect(c.scheme.light());
    try t.expectEqual(light.colors.?.hot, c.scheme.accent);
    // Whoever chose a theme keeps it.
    try t.expectEqual(theme.all[theme.indexOf("glow").?], Config.parse("theme = glow", light).scheme);
    // A dark background on a light desktop, and light letters.
    for ([_][]const u8{ "background = #101010", "foreground = #f0f0f0", "foreground = #111111\nbackground = #202020" }) |own| {
        try t.expect(!Config.parse(own, light).scheme.light());
    }
    try t.expect(Config.parse("background = #fffff0", .{}).scheme.light());
    // One that is no colour counts for nothing.
    try t.expect(Config.parse("background = black", light).scheme.light());
}

test "every line of the template is a setting" {
    var lines = std.mem.splitScalar(u8, template, '\n');
    var found: usize = 0;
    while (lines.next()) |line| {
        if (std.mem.find(u8, line, " = ") == null) continue;
        found += 1;
        const c: Config = .parse(std.mem.trimStart(u8, line, "# "), .{});
        if (c.trouble()) |what| std.debug.print("{s}\n", .{what});
        try std.testing.expect(c.trouble() == null);
    }
    try std.testing.expect(found >= 14);
}

test "a theme picked in the list counts until Config is picked, or the settings name another" {
    const t = std.testing;
    var buf: [100]u8 = undefined;
    const nord = theme.indexOf("nord").?;
    const words = "theme = gruvbox\nbackground = #101010";
    const before: Config = .parse(words, .{});
    try t.expectEqual(@as(u24, 0x101010), before.scheme.background);
    const line = before.pickWords(&buf, nord);
    var c = before;
    c.wear(line);
    // All of Nord, without the colours meant for another theme; and the way back is known.
    try t.expectEqual(theme.all[nord], c.scheme);
    try t.expectEqual(before.scheme, c.own);
    try t.expectEqual(nord, c.picked.?);
    // Another line of the settings changes nothing of it, the theme's does.
    c = .parse(words ++ "\nfont-size = 12", .{});
    c.wear(line);
    try t.expectEqual(nord, c.picked.?);
    for ([_][]const u8{ "theme = everforest", "" }) |new| {
        c = .parse(new, .{});
        c.wear(line);
        try t.expectEqual(null, c.picked);
    }
    for ([_][]const u8{ "", "nord", "nope over gruvbox", "nord over", "\xff over gruvbox" }) |bad| {
        c = before;
        c.wear(bad);
        try t.expectEqual(null, c.picked);
    }
}

test "the settings are there before anybody asks for them, and a pick is kept beside them" {
    const t = std.testing;
    const dir = try private_file.testing_dir.make("ghost-kitty");
    defer private_file.testing_dir.removeTree(dir.slice()) catch {};
    var rooms: [2][200]u8 = undefined;
    const block = [_:null]?[*:0]const u8{ (try std.fmt.bufPrintSentinel(&rooms[0], "XDG_CONFIG_HOME={s}/config", .{dir.slice()}, 0)).ptr, (try std.fmt.bufPrintSentinel(&rooms[1], "XDG_STATE_HOME={s}/a/state", .{dir.slice()}, 0)).ptr };
    var f: File = .init(.{ .block = &block });
    defer f.deinit();
    const first = f.read(t.allocator, .{});
    _ = f.make().?;
    var buf: [4096]u8 = undefined;
    try t.expectEqualStrings(template, try private_file.read(f.path.?.z(), &buf));
    try t.expectEqual(first, f.read(t.allocator, .{}));
    try f.pick(&first, 2);
    try t.expectEqual(2, f.read(t.allocator, .{}).picked.?);
    // What a person wrote there stays.
    try private_file.replace(f.path.?.slice(), "font-size = 20");
    _ = f.make().?;
    try t.expectEqual(20, f.read(t.allocator, .{}).font_size);
    try t.expectEqual(2, f.read(t.allocator, .{}).picked.?);
    try f.pick(&first, null);
    try f.pick(&first, null);
    try t.expectEqual(null, f.read(t.allocator, .{}).picked);
}
