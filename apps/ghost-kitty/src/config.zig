//! The settings: a small file of `name = value` lines, read at the start and again whenever it is
//! saved. A line that is wrong is told, and the rest of the file still counts.

const std = @import("std");
const zui = @import("zui");
const theme = @import("theme.zig");

const sys = zui.os.sys;
const linux = std.os.linux;
const Look = zui.dbus.look.Look;

/// What the file is made of when there is none.
pub const template =
    \\# ghost-kitty's settings. What you save here shows at once.
    \\# Take the # away from a line to use it.
    \\
    \\# The font, by its name. Without this line it is the desktop's.
    \\# font = JetBrains Mono
    \\# font-size = 14
    \\
    \\# glow, glow-light, gruvbox, tokyo-night, nord, everforest, catppuccin or rose-pine-dawn.
    \\# Without this line the window is as light or dark as the desktop.
    \\# theme = glow
    \\
    \\# Blur what is behind the window, and how solid the window is (30 to 100).
    \\# blur = yes
    \\# opacity = 85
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
pub const sizes = [2]f32{ 6, 60 };
const most_read = 64 << 10;

pub const Config = struct {
    font_buf: [64]u8 = @splat(0),
    font_len: u8 = 0,
    font_size: f32 = 14,
    scheme: theme.Scheme = theme.glow,
    blur: bool = true,
    /// From 0 to 1. Null: solid, but a little see-through over blur.
    opacity: ?f32 = null,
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
        var chosen: ?theme.Scheme = null;
        var ground: ?u24 = null;
        var ink: ?u24 = null;
        var lines = std.mem.splitScalar(u8, words, '\n');
        while (lines.next()) |raw| if (split(raw)) |it| {
            if (std.mem.eql(u8, it[0], "theme")) chosen = theme.byName(it[1]) orelse chosen;
            if (std.mem.eql(u8, it[0], "background")) ground = color(it[1]) catch ground;
            if (std.mem.eql(u8, it[0], "foreground")) ink = color(it[1]) catch ink;
        };
        var like = desk;
        if (ground) |n| like.dark = !theme.isLight(n) else if (ink) |n| like.dark = theme.isLight(n);
        var c: Config = .{ .scheme = chosen orelse theme.of(like) };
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
        return c;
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
        const Name = enum { font, @"font-size", theme, blur, opacity, cursor, scrollback, @"ask-before-closing", @"ask-before-pasting", background, foreground, @"cursor-color", selection, accent };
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
            .theme => if (theme.byName(v) == null) return error.Value,
            .blur => c.blur = try yes(v),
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
    fd: sys.fd_t = -1,
    /// While there is no folder yet, the one it will be in is watched.
    above: ?i32 = null,

    pub fn init(env: sys.Environ) File {
        const folder = sys.appFolder(env, "XDG_CONFIG_HOME", ".config", "ghost-kitty") catch null;
        var f: File = .{ .folder = folder, .path = if (folder) |d| sys.Path.join(&.{ d.slice(), "config" }) catch null else null };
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
    }

    fn parent(path: []const u8) ?sys.Path {
        const i = std.mem.findScalarLast(u8, path, '/') orelse return null;
        return if (i > 0) sys.Path.from(path[0..i]) catch null else null;
    }

    /// The settings as they are now. Without a file, the ones we chose.
    pub fn read(f: *File, gpa: std.mem.Allocator, desk: Look) Config {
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

    /// Makes the file if there is none. Its path, to be opened.
    pub fn make(f: *File) ?[*:0]const u8 {
        const folder = if (f.folder) |*d| d else return null;
        const path = if (f.path) |*p| p else return null;
        if (parent(folder.slice())) |up| _ = linux.mkdir(up.z(), 0o700);
        _ = linux.mkdir(folder.z(), 0o700);
        if (sys.open(path.z(), .{ .ACCMODE = .WRONLY, .CREAT = true, .EXCL = true, .CLOEXEC = true }, 0o644)) |fd| {
            defer sys.close(fd);
            sys.writeAll(fd, template) catch {};
        } else |_| {}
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
    try t.expectEqualStrings("glow", Config.parse("theme = glow", light).scheme.name);
    try t.expectEqual(theme.glow.accent, Config.parse("theme = glow", light).scheme.accent);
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
