//! ryos' settings folder, $XDG_CONFIG_HOME/ryos (~/.config/ryos):
//!   theme       the theme's id, one line ("nord")
//!   wallpaper   Doomsday's image (JPEG or PNG)
//!   pinned      the panel's pinned apps, one desktop id per line
//!   settings    the Settings app's choices (src/settings.zig)
//!   hyprland.lua  written by `ryos shell` from those, read by Hyprland's config on reload
//!
//! The shell watches the folder (inotify), so `ryos theme next`, or later the Settings app,
//! only has to write the file.

const std = @import("std");
const sys = @import("sys.zig");
const theme = @import("theme.zig");
const linux = sys.linux;

pub fn dir() ?sys.Path {
    const path = if (sys.getenv("XDG_CONFIG_HOME")) |d|
        sys.Path.join(&.{ d, "ryos" })
    else
        sys.Path.join(&.{ sys.getenv("HOME") orelse return null, ".config/ryos" });
    return path catch null;
}

pub fn file(name: []const u8) ?sys.Path {
    const d = dir() orelse return null;
    return sys.Path.join(&.{ d.slice(), name }) catch null;
}

/// The chosen theme, or Doomsday when none is set (or the file names one we don't have).
pub fn readTheme() *const theme.Theme {
    const path = file("theme") orelse return &theme.doomsday;
    const fd = sys.open(path.z(), .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0) catch return &theme.doomsday;
    defer sys.close(fd);
    var buf: [64]u8 = undefined;
    const n = sys.read(fd, &buf) catch return &theme.doomsday;
    return theme.byId(buf[0..n]) orelse &theme.doomsday;
}

/// Writes the theme file whole (a temporary file renamed over it), so a reader never sees half.
pub fn writeTheme(t: *const theme.Theme) sys.Error!void {
    const d = dir() orelse return error.NotFound;
    try sys.makePath(d.slice(), 0o755);
    const tmp = sys.Path.join(&.{ d.slice(), ".theme.tmp" }) catch return error.Failed;
    const final = sys.Path.join(&.{ d.slice(), "theme" }) catch return error.Failed;
    const fd = try sys.open(tmp.z(), .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true, .CLOEXEC = true }, 0o644);
    sys.writeAll(fd, t.id) catch |err| {
        sys.close(fd);
        return err;
    };
    sys.writeAll(fd, "\n") catch {};
    sys.close(fd);
    try sys.rename(tmp.z(), final.z());
}

/// Writes `name` in the settings folder whole (a temporary file renamed over it).
pub fn writeAtomic(name: []const u8, data: []const u8) sys.Error!void {
    const d = dir() orelse return error.NotFound;
    try sys.makePath(d.slice(), 0o755);
    var tmp_name: [64]u8 = undefined;
    const tn = std.fmt.bufPrint(&tmp_name, ".{s}.tmp", .{name}) catch return error.Failed;
    const tmp = sys.Path.join(&.{ d.slice(), tn }) catch return error.Failed;
    const final = sys.Path.join(&.{ d.slice(), name }) catch return error.Failed;
    const fd = try sys.open(tmp.z(), .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true, .CLOEXEC = true }, 0o644);
    sys.writeAll(fd, data) catch |err| {
        sys.close(fd);
        return err;
    };
    sys.close(fd);
    try sys.rename(tmp.z(), final.z());
}

/// Reads `name` from the settings folder into `buf`. Null if it isn't there.
pub fn readSmall(name: []const u8, buf: []u8) ?[]const u8 {
    const path = file(name) orelse return null;
    const fd = sys.open(path.z(), .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0) catch return null;
    defer sys.close(fd);
    var len: usize = 0;
    while (len < buf.len) {
        const n = sys.read(fd, buf[len..]) catch return null;
        if (n == 0) break;
        len += n;
    }
    return buf[0..len];
}

/// Tells when something in the settings folder was written or replaced.
pub const Watch = struct {
    fd: sys.fd_t,

    pub fn open() ?Watch {
        const d = dir() orelse return null;
        sys.makePath(d.slice(), 0o755) catch {};
        const fd: sys.fd_t = @intCast(sys.check(linux.inotify_init1(linux.IN.NONBLOCK | linux.IN.CLOEXEC)) catch return null);
        _ = sys.check(linux.inotify_add_watch(fd, d.z(), linux.IN.CLOSE_WRITE | linux.IN.MOVED_TO | linux.IN.CREATE)) catch {
            sys.close(fd);
            return null;
        };
        return .{ .fd = fd };
    }

    pub fn close(w: *Watch) void {
        sys.close(w.fd);
    }

    /// Reads all waiting events. True if any was about `name`.
    pub fn changed(w: *Watch, name: []const u8) bool {
        return w.changes(&.{name}) != 0;
    }

    /// Reads all waiting events. Bit i is set if any was about `names[i]`.
    pub fn changes(w: *Watch, names: []const []const u8) u32 {
        var hit: u32 = 0;
        var buf: [4096]u8 align(@alignOf(linux.inotify_event)) = undefined;
        while (true) {
            const n = sys.read(w.fd, &buf) catch break;
            if (n == 0) break;
            var at: usize = 0;
            while (at + @sizeOf(linux.inotify_event) <= n) {
                const ev: *align(1) const linux.inotify_event = @ptrCast(&buf[at]);
                const raw = buf[at + @sizeOf(linux.inotify_event) ..][0..ev.len];
                const ev_name = std.mem.sliceTo(raw, 0);
                for (names, 0..) |name, i| {
                    if (std.mem.eql(u8, ev_name, name)) hit |= @as(u32, 1) << @intCast(i);
                }
                at += @sizeOf(linux.inotify_event) + ev.len;
            }
        }
        return hit;
    }
};
