//! The shell's control socket, $XDG_RUNTIME_DIR/ryos-shell.sock: one word per datagram
//! ("launcher", "show-desktop", "volume-up", ...). Key bindings run `ryos launcher`, which
//! sends the word.
//! The runtime folder is the user's alone (0700), so anyone who can write here is the user.

const std = @import("std");
const sys = @import("sys.zig");
const linux = sys.linux;

pub const Command = enum { launcher, @"show-desktop", notifications, @"volume-up", @"volume-down", mute };

fn address(out: *linux.sockaddr.un) ?linux.socklen_t {
    const runtime = sys.getenv("XDG_RUNTIME_DIR") orelse return null;
    out.* = .{ .family = linux.AF.UNIX, .path = @splat(0) };
    const path = std.fmt.bufPrint(out.path[0 .. out.path.len - 1], "{s}/ryos-shell.sock", .{runtime}) catch return null;
    return @intCast(@offsetOf(linux.sockaddr.un, "path") + path.len + 1);
}

pub const Server = struct {
    fd: sys.fd_t,

    /// Takes over the socket (a leftover from a shell that died is removed first).
    pub fn open() ?Server {
        var addr: linux.sockaddr.un = undefined;
        const len = address(&addr) orelse return null;
        const fd: sys.fd_t = @intCast(sys.check(linux.socket(linux.AF.UNIX, linux.SOCK.DGRAM | linux.SOCK.CLOEXEC | linux.SOCK.NONBLOCK, 0)) catch return null);
        _ = linux.unlink(@ptrCast(&addr.path));
        _ = sys.check(linux.bind(fd, @ptrCast(&addr), len)) catch {
            sys.close(fd);
            return null;
        };
        return .{ .fd = fd };
    }

    pub fn close(s: *Server) void {
        sys.close(s.fd);
    }

    /// The next command waiting, or null.
    pub fn next(s: *Server) ?Command {
        while (true) {
            var buf: [64]u8 = undefined;
            const n = sys.read(s.fd, &buf) catch return null;
            const word = std.mem.trim(u8, buf[0..n], " \n");
            if (std.meta.stringToEnum(Command, word)) |c| return c;
        }
    }
};

/// Sends `command` to the running shell. False if no shell is listening.
pub fn send(command: Command) bool {
    var addr: linux.sockaddr.un = undefined;
    const len = address(&addr) orelse return false;
    const fd: sys.fd_t = @intCast(sys.check(linux.socket(linux.AF.UNIX, linux.SOCK.DGRAM | linux.SOCK.CLOEXEC, 0)) catch return false);
    defer sys.close(fd);
    const word = @tagName(command);
    _ = sys.check(linux.sendto(fd, word.ptr, word.len, 0, @ptrCast(&addr), len)) catch return false;
    return true;
}
