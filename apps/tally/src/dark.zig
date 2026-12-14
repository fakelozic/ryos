//! Whether the desktop's colours are dark, for tally's "system" mode: KDE's window background
//! (`BackgroundNormal` under `[Colors:Window]` in ~/.config/kdeglobals), read now and again each
//! time the file is written or replaced. Without the file, or a value it can read, the desktop
//! counts as dark.
//!
//! zui has the XDG portal's colour scheme (`zui.dbus.portal.Appearance`), but it needs a D-Bus
//! connection in the loop; KDE writes kdeglobals whenever the colours change, so watching the
//! file is enough here and costs nothing while nothing changes.

const std = @import("std");
const zui = @import("zui");
const sys = zui.os.sys;
const linux = std.os.linux;

const file_name = "kdeglobals";

/// The dark flag from kdeglobals' text: null when it doesn't say.
pub fn parse(words: []const u8) ?bool {
    var section: []const u8 = "";
    var lines = std.mem.tokenizeScalar(u8, words, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len >= 2 and line[0] == '[' and line[line.len - 1] == ']') {
            section = line[1 .. line.len - 1];
            continue;
        }
        if (!std.mem.eql(u8, section, "Colors:Window")) continue;
        const key, const value = std.mem.cutScalar(u8, line, '=') orelse continue;
        if (!std.mem.eql(u8, std.mem.trim(u8, key, " \t"), "BackgroundNormal")) continue;
        var rgb: [3]f32 = undefined;
        var parts = std.mem.splitScalar(u8, std.mem.trim(u8, value, " \t"), ',');
        for (&rgb) |*c| {
            const p = parts.next() orelse return null;
            const n = std.fmt.parseInt(u8, std.mem.trim(u8, p, " "), 10) catch return null;
            c.* = @as(f32, @floatFromInt(n)) / 255;
        }
        // WCAG's relative luminance: below the middle grey's is dark.
        var l: f32 = 0;
        for (rgb, [3]f32{ 0.2126, 0.7152, 0.0722 }) |c, w| {
            const lin = if (c <= 0.04045) c / 12.92 else std.math.pow(f32, (c + 0.055) / 1.055, 2.4);
            l += w * lin;
        }
        return l < 0.18;
    }
    return null;
}

/// Reads kdeglobals now, and again whenever the config folder says it changed.
pub const Watch = struct {
    /// The config folder (`$XDG_CONFIG_HOME` or ~/.config).
    folder: ?sys.Path = null,
    fd: sys.fd_t = -1,
    dark: bool = true,

    pub fn init(env: sys.Environ) Watch {
        return in(folderOf(env) catch null);
    }

    /// Watches kdeglobals in `folder`.
    pub fn in(folder_in: ?sys.Path) Watch {
        var w: Watch = .{ .folder = folder_in };
        const folder = &(w.folder orelse return w);
        // Watched before it is read, so a change in between isn't missed.
        if (sys.check(linux.inotify_init1(linux.IN.NONBLOCK | linux.IN.CLOEXEC))) |fd| {
            w.fd = @intCast(fd);
            // KDE replaces the file (a rename into the folder); an editor may write it in place.
            // A file deleted or moved away counts too: without it the desktop is dark.
            const mask = linux.IN.MOVED_TO | linux.IN.CLOSE_WRITE | linux.IN.DELETE | linux.IN.MOVED_FROM | linux.IN.ONLYDIR;
            _ = linux.inotify_add_watch(w.fd, folder.z(), mask);
        } else |_| {}
        w.read();
        return w;
    }

    pub fn deinit(w: *Watch) void {
        if (w.fd >= 0) sys.close(w.fd);
        w.fd = -1;
    }

    /// Something changed in the folder: reads the file again. True if dark changed.
    pub fn again(w: *Watch) bool {
        var buf: [4096]u8 align(8) = undefined;
        while ((sys.read(w.fd, &buf) catch 0) > 0) {}
        const was = w.dark;
        w.read();
        return w.dark != was;
    }

    fn read(w: *Watch) void {
        w.dark = w.readDark() orelse true;
    }

    /// What the file says now; null without it, or without a value it can read.
    fn readDark(w: *Watch) ?bool {
        const folder = &(w.folder orelse return null);
        const path = sys.Path.join(&.{ folder.slice(), file_name }) catch return null;
        const fd = sys.open(path.z(), .{ .CLOEXEC = true }, 0) catch return null;
        defer sys.close(fd);
        // The colours come early in the file; 64 KiB is far more than it ever holds.
        var buf: [64 << 10]u8 = undefined;
        var n: usize = 0;
        while (n < buf.len) {
            const got = sys.read(fd, buf[n..]) catch return null;
            if (got == 0) break;
            n += got;
        }
        return parse(buf[0..n]);
    }
};

fn folderOf(env: sys.Environ) error{NameTooLong}!?sys.Path {
    if (env.folder("XDG_CONFIG_HOME")) |c| return try sys.Path.join(&.{c});
    const home = env.folder("HOME") orelse return null;
    return try sys.Path.join(&.{ home, ".config" });
}

test "kdeglobals: the window background says dark or light" {
    try std.testing.expectEqual(@as(?bool, true), parse("[General]\nfont=Inter,10\n\n[Colors:Window]\nBackgroundAlternate=30,30,30\nBackgroundNormal=21,21,21\n"));
    try std.testing.expectEqual(@as(?bool, false), parse("[Colors:Window]\r\nBackgroundNormal = 239,240,241\r\n"));
    // Only the window's: the view's own background is another section.
    try std.testing.expectEqual(@as(?bool, null), parse("[Colors:View]\nBackgroundNormal=255,255,255\n"));
    try std.testing.expectEqual(@as(?bool, null), parse("[Colors:Window]\nBackgroundNormal=12,oops,4\n"));
    try std.testing.expectEqual(@as(?bool, null), parse(""));
}

test "the desktop is dark again when kdeglobals loses its colour or goes" {
    const testing_dir = zui.os.private_file.testing_dir;
    const dir = try testing_dir.make("tally-dark");
    defer testing_dir.removeTree(dir.slice()) catch {};
    const file = try sys.Path.join(&.{ dir.slice(), file_name });
    const replace = zui.os.private_file.replace;

    try replace(file.slice(), "[Colors:Window]\nBackgroundNormal=239,240,241\n");
    var w: Watch = .in(dir);
    defer w.deinit();
    try std.testing.expect(w.fd >= 0);
    try std.testing.expect(!w.dark);

    // The key goes: dark, as without the file.
    try replace(file.slice(), "[General]\n");
    try std.testing.expect(w.again());
    try std.testing.expect(w.dark);

    try replace(file.slice(), "[Colors:Window]\nBackgroundNormal=239,240,241\n");
    try std.testing.expect(w.again());
    try std.testing.expect(!w.dark);

    // The file goes.
    try sys.unlink(file.z());
    try std.testing.expect(w.again());
    try std.testing.expect(w.dark);

    // Without a file at the start, too.
    var none: Watch = .in(dir);
    defer none.deinit();
    try std.testing.expect(none.dark);
}
