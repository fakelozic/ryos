//! What the person chose, kept in ~/.config/watchtower/settings: one `name=value` a line.

const std = @import("std");
const zui = @import("zui");
const Warm = @import("look.zig").Warm;
const sys = zui.os.sys;

pub const Settings = struct {
    warm: Warm = .blue,
    /// Dark or light whatever the desktop is, or null: as the desktop.
    dark: ?bool = null,
    compact: bool = false,
    /// The picture on "Activity" shows; without it the list has its place.
    graph: bool = true,

    pub fn parse(t: []const u8) Settings {
        var s: Settings = .{};
        var lines = std.mem.tokenizeAny(u8, t, "\r\n");
        while (lines.next()) |l| {
            const k, const v = std.mem.cutScalar(u8, l, '=') orelse continue;
            // Until 27 December 2026 this was "colour", and orange was there without anybody choosing it.
            if (std.mem.eql(u8, k, "colour") and std.mem.eql(u8, v, "pink")) s.warm = .pink;
            if (std.mem.eql(u8, k, "colours")) s.warm = std.meta.stringToEnum(Warm, v) orelse s.warm;
            if (std.mem.eql(u8, k, "look")) s.dark = if (std.mem.eql(u8, v, "dark")) true else if (std.mem.eql(u8, v, "light")) false else null;
            if (std.mem.eql(u8, k, "rows")) s.compact = std.mem.eql(u8, v, "compact");
            if (std.mem.eql(u8, k, "graph")) s.graph = !std.mem.eql(u8, v, "hidden");
        }
        return s;
    }

    pub fn write(s: Settings, buf: []u8) []const u8 {
        return std.fmt.bufPrint(buf, "colours={t}\nlook={s}\nrows={s}\ngraph={s}\n", .{ s.warm, if (s.dark) |d| (if (d) "dark" else "light") else "desktop", if (s.compact) "compact" else "normal", if (s.graph) "shown" else "hidden" }) catch unreachable;
    }
};

pub fn load(env: sys.Environ) Settings {
    const folder = (sys.appFolder(env, "XDG_CONFIG_HOME", ".config", "watchtower") catch return .{}) orelse return .{};
    const p = sys.Path.join(&.{ folder.slice(), "settings" }) catch return .{};
    var buf: [1024]u8 = undefined;
    return .parse(zui.os.private_file.read(p.z(), &buf) catch return .{});
}

pub fn save(env: sys.Environ, s: Settings) void {
    const folder = (sys.appFolder(env, "XDG_CONFIG_HOME", ".config", "watchtower") catch return) orelse return;
    sys.makePath(folder.slice(), 0o700) catch return;
    const p = sys.Path.join(&.{ folder.slice(), "settings" }) catch return;
    var buf: [128]u8 = undefined;
    zui.os.private_file.replaceQuick(p.slice(), s.write(&buf)) catch {};
}

test "settings survive being written and read, and rubbish is left out" {
    var b: [128]u8 = undefined;
    const s: Settings = .{ .warm = .pink, .dark = false, .compact = true, .graph = false };
    try std.testing.expectEqual(s, Settings.parse(s.write(&b)));
    try std.testing.expectEqual(Settings{}, Settings.parse((Settings{}).write(&b)));
    try std.testing.expectEqual(Settings{}, Settings.parse("colours=green\ncolour=orange\nlook\n=\nrows=9"));
    try std.testing.expectEqual(.pink, Settings.parse("colour=pink\n").warm);
    try std.testing.expectEqual(.orange, Settings.parse("colours=orange\n").warm);
}
