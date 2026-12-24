//! The door apps knock on: a socket in the runtime folder, with a lock file beside it so two
//! window programs never share a name.

const std = @import("std");
const zui = @import("zui");
const sys = zui.os.sys;
const linux = std.os.linux;

pub const Socket = struct {
    fd: sys.fd_t,
    lock: sys.fd_t,
    path: sys.Path,
    lock_path: sys.Path,
    name_buf: [16]u8 = undefined,
    name_len: usize = 0,

    /// Opens the first free name, "ryo-0" and up.
    pub fn open(folder: []const u8) !Socket {
        for (0..32) |n| {
            var s: Socket = undefined;
            const text = std.fmt.bufPrint(&s.name_buf, "ryo-{d}", .{n}) catch unreachable;
            s.name_len = text.len;
            const addr = try sys.unixAddressIn(folder, text);
            s.path = try sys.Path.join(&.{ folder, text });
            var lock_name: [24]u8 = undefined;
            s.lock_path = try sys.Path.join(&.{ folder, std.fmt.bufPrint(&lock_name, "{s}.lock", .{text}) catch unreachable });
            s.lock = try sys.open(s.lock_path.z(), .{ .ACCMODE = .RDWR, .CREAT = true }, 0o600);
            if (!try sys.tryLock(s.lock)) {
                sys.close(s.lock);
                continue;
            }
            errdefer sys.close(s.lock);
            // The lock is ours, so a socket that is still there is a dead one.
            try sys.removeIfThere(s.path.z());
            s.fd = @intCast(try sys.check(linux.socket(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC | linux.SOCK.NONBLOCK, 0)));
            errdefer sys.close(s.fd);
            _ = try sys.check(linux.bind(s.fd, @ptrCast(&addr), @sizeOf(linux.sockaddr.un)));
            _ = try sys.check(linux.listen(s.fd, 128));
            return s;
        }
        return error.NoFreeName;
    }

    pub fn name(s: *const Socket) []const u8 {
        return s.name_buf[0..s.name_len];
    }

    pub fn close(s: *Socket) void {
        sys.close(s.fd);
        sys.removeIfThere(s.path.z()) catch {};
        sys.removeIfThere(s.lock_path.z()) catch {};
        sys.close(s.lock);
    }

    /// The next app at the door, or null.
    pub fn accept(s: *Socket) ?sys.fd_t {
        while (true) {
            const fd = sys.check(linux.accept4(s.fd, null, null, linux.SOCK.CLOEXEC | linux.SOCK.NONBLOCK)) catch |err| {
                if (err == error.Interrupted) continue;
                return null;
            };
            return @intCast(fd);
        }
    }
};
