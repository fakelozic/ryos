//! Shows a saved picture, or the folder it is in, and starts this program again to draw on it.

const std = @import("std");
const zui = @import("zui");
const sys = zui.os.sys;
const spawn = zui.os.spawn;

/// With RyOS's Image Viewer, or what the desktop takes for pictures. `token` lets the new window come to the front.
pub fn file(env: sys.Environ, path: *const sys.Path, token: []const u8) bool {
    return start(env, &.{ "glance", path.z() }, token) or start(env, &.{ "xdg-open", path.z() }, token);
}
/// With it picked, where that can be asked for.
pub fn show(env: sys.Environ, path: *const sys.Path, token: []const u8) bool {
    if (start(env, &.{ "buzz", "--pick", path.z() }, token)) return true;
    const in = sys.Path.from(path.parent() orelse "/") catch return false;
    return start(env, &.{ "xdg-open", in.z() }, token);
}
pub fn draw(env: sys.Environ, path: *const sys.Path, token: []const u8) bool {
    return start(env, &.{ "/proc/self/exe", path.z() }, token);
}

fn start(env: sys.Environ, argv: []const [*:0]const u8, token: []const u8) bool {
    const first = std.mem.span(argv[0]);
    const path: sys.Path = if (first[0] == '/') self() orelse return false else spawn.onPath(env, first) orelse return false;
    const vars = [_]spawn.Var{ .{ .name = "XDG_ACTIVATION_TOKEN", .value = token }, .{ .name = "DESKTOP_STARTUP_ID", .value = token } };
    _ = spawn.spawn(path.z(), argv, .{
        .environ = env,
        .own_session = true,
        // The line to the window program was ours alone.
        .remove = &.{ "XDG_ACTIVATION_TOKEN", "DESKTOP_STARTUP_ID", "WAYLAND_SOCKET" },
        .set = if (token.len > 0) &vars else &.{},
    }) catch return false;
    return true;
}
/// Where this program is.
fn self() ?sys.Path {
    var b: [4096]u8 = undefined;
    const n = sys.check(std.os.linux.readlink("/proc/self/exe", &b, b.len)) catch return null;
    return sys.Path.from(b[0..n]) catch null;
}
