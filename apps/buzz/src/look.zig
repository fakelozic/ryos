//! The desktop's colours, from ~/.config/look/colors: lines like `sun f5b25a`. They can change
//! while the window is open. Without that file it is the green look.

const std = @import("std");
const zui = @import("zui");
const draw = zui.draw;
const sys = zui.os.sys;
const linux = std.os.linux;

pub var ink: draw.Color = .hex(0x0b1511);
pub var glass: draw.Color = .hexAlpha(0x0e1814, glass_alpha);
pub var solid: draw.Color = .hexAlpha(0x16231d, solid_alpha);
pub var paper: draw.Color = .hex(0xebeee4);
pub var quiet: draw.Color = .hex(0xa9b7ab);
pub var faint: draw.Color = .hex(0x76847b);
pub var sun: draw.Color = .hex(0xecd8a3);

const glass_alpha = 0.74;
const solid_alpha = 0.97;

/// Takes the colours it knows from `words`; anything else in there is left alone.
pub fn take(words: []const u8) void {
    var lines = std.mem.tokenizeScalar(u8, words, '\n');
    while (lines.next()) |line| {
        const at = std.mem.indexOfScalar(u8, line, ' ') orelse continue;
        const value = std.mem.trim(u8, line[at..], " \t\r");
        if (value.len != 6) continue;
        const c = std.fmt.parseInt(u24, value, 16) catch continue;
        const names = .{ .{ "ink", &ink, 1 }, .{ "pane", &glass, glass_alpha }, .{ "solid", &solid, solid_alpha }, .{ "text", &paper, 1 }, .{ "muted", &quiet, 1 }, .{ "faint", &faint, 1 }, .{ "sun", &sun, 1 } };
        inline for (names) |n| {
            if (std.mem.eql(u8, line[0..at], n[0])) n[1].* = .hexAlpha(c, n[2]);
        }
    }
}

/// RIDGE is set where the desktop keeps all its files in one folder (the Fedora session).
fn folderOf(env: sys.Environ) error{NameTooLong}!?sys.Path {
    if (env.folder("RIDGE")) |r| return try sys.Path.join(&.{ r, ".config/look" });
    return sys.appFolder(env, "XDG_CONFIG_HOME", ".config", "look");
}

/// Reads the colours now, and again each time the file is replaced.
pub const Watch = struct {
    path: ?sys.Path = null,
    fd: sys.fd_t = -1,

    pub fn init(env: sys.Environ) Watch {
        var w: Watch = .{ .path = folderOf(env) catch null };
        const folder = &(w.path orelse return w);
        const fd = sys.check(linux.inotify_init1(linux.IN.NONBLOCK | linux.IN.CLOEXEC)) catch return w;
        w.fd = @intCast(fd);
        _ = linux.inotify_add_watch(w.fd, folder.z(), linux.IN.MOVED_TO | linux.IN.CLOSE_WRITE | linux.IN.ONLYDIR);
        w.read();
        return w;
    }

    /// Something happened in the folder.
    pub fn again(w: *Watch) void {
        var buf: [4096]u8 align(8) = undefined;
        while (sys.read(w.fd, &buf) catch 0 > 0) {}
        w.read();
    }

    fn read(w: *const Watch) void {
        const folder = &(w.path orelse return);
        const path = sys.Path.join(&.{ folder.slice(), "colors" }) catch return;
        const fd = sys.open(path.z(), .{ .CLOEXEC = true }, 0) catch return;
        defer sys.close(fd);
        var buf: [4096]u8 = undefined;
        var n: usize = 0;
        while (n < buf.len) {
            const got = sys.read(fd, buf[n..]) catch return;
            if (got == 0) break;
            n += got;
        }
        take(buf[0..n]);
    }
};

test "colours from a look" {
    const was = .{ ink, glass, paper, sun };
    defer ink, glass, paper, sun = was;
    take("name doom\nsun f5b25a\npane 1a0e0d\nglass 1a0e0d 0.66\ntext nothex\nclock 0.6 0.1 11\nsun\n\n");
    try std.testing.expectEqual(draw.Color.hex(0xf5b25a), sun);
    try std.testing.expectEqual(draw.Color.hexAlpha(0x1a0e0d, glass_alpha), glass);
    try std.testing.expectEqual(was[2], paper);
    try std.testing.expectEqual(was[0], ink);
}
