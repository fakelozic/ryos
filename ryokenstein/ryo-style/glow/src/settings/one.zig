//! One Settings at a time. The first one listens on a socket in the runtime folder; another one that is
//! started says which page is wanted, and is done.

const std = @import("std");
const zui = @import("zui");
const Name = @import("../app.zig").Name;
const sys = zui.os.sys;
const linux = std.os.linux;

const file = "ryo-settings";

/// What the other one said: a page (or nothing), and what lets the window come to the front.
pub const Wish = struct { page: Name = .{}, token: Name = .{} };

pub const One = struct {
    fd: sys.fd_t = -1,
    lock: sys.fd_t = -1,

    pub const Start = union(enum) { first: One, told };

    /// `told`: there is one already, and it knows. Without a runtime folder every one is the first.
    /// `of`: all wallpapers are a window of their own, and there is one of that too.
    pub fn start(env: sys.Environ, of: []const u8, wish: *const Wish) Start {
        var b: [200]u8 = undefined;
        // One for each screen a person sits at.
        const seat = env.get("WAYLAND_DISPLAY") orelse "wayland-0";
        const name = std.fmt.bufPrint(&b, file ++ "{s}-{s}", .{ of, std.fs.path.basename(seat) }) catch return .{ .first = .{} };
        const folder = env.folder("XDG_RUNTIME_DIR") orelse return .{ .first = .{} };
        return begin(folder, name, wish) catch .{ .first = .{} };
    }

    fn begin(folder: []const u8, name: []const u8, wish: *const Wish) !Start {
        const address = try sys.unixAddressIn(folder, name);
        const path = try sys.Path.join(&.{ folder, name });
        var b: [210]u8 = undefined;
        const lock_path = try sys.Path.join(&.{ folder, try std.fmt.bufPrint(&b, "{s}.lock", .{name}) });
        // The lock says whether there is one: a socket may be left over from one that broke.
        const lock = try zui.os.private_file.forLock(lock_path.z());
        errdefer sys.close(lock);
        if (!try sys.tryLock(lock)) {
            if (tell(&address, wish)) {
                sys.close(lock);
                return .told;
            }
            // It is just starting, or just ending.
            for (0..20) |_| {
                sys.sleepNs(25 * std.time.ns_per_ms);
                if (tell(&address, wish)) {
                    sys.close(lock);
                    return .told;
                }
                if (try sys.tryLock(lock)) break;
            } else return error.WouldBlock;
        }
        try sys.removeIfThere(path.z());
        const fd: sys.fd_t = @intCast(try sys.check(linux.socket(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC | linux.SOCK.NONBLOCK, 0)));
        errdefer sys.close(fd);
        _ = try sys.check(linux.bind(fd, @ptrCast(&address), @sizeOf(linux.sockaddr.un)));
        _ = try sys.check(linux.listen(fd, 4));
        return .{ .first = .{ .fd = fd, .lock = lock } };
    }

    fn tell(address: *const linux.sockaddr.un, wish: *const Wish) bool {
        const fd: sys.fd_t = @intCast(sys.check(linux.socket(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0)) catch return false);
        defer sys.close(fd);
        _ = sys.check(linux.connect(fd, @ptrCast(address), @sizeOf(linux.sockaddr.un))) catch return false;
        var b: [600]u8 = undefined;
        sys.writeAll(fd, std.fmt.bufPrint(&b, "{s}\n{s}\n", .{ wish.page.slice(), wish.token.slice() }) catch return false) catch return false;
        return true;
    }

    /// The socket and the lock go with the program.
    pub fn deinit(o: *One) void {
        if (o.fd >= 0) sys.close(o.fd);
        if (o.lock >= 0) sys.close(o.lock);
    }

    /// Somebody knocked. Null: it was nothing.
    pub fn hear(o: *One) ?Wish {
        const fd: sys.fd_t = @intCast(sys.check(linux.accept4(o.fd, null, null, linux.SOCK.CLOEXEC)) catch return null);
        defer sys.close(fd);
        // What it says is there already, or comes at once.
        sys.setTimeout(fd, .read, 100 * std.time.ns_per_ms) catch return null;
        var b: [600]u8 = undefined;
        var n: usize = 0;
        while (n < b.len) {
            const got = sys.read(fd, b[n..]) catch break;
            if (got == 0) break;
            n += got;
        }
        var lines = std.mem.splitScalar(u8, b[0..n], '\n');
        const page = lines.next() orelse return null;
        const token = lines.next() orelse return null;
        return .{ .page = .of(page), .token = .of(token) };
    }
};

test "the second one tells the first which page is wanted" {
    const t = std.testing;
    const dirs = zui.os.private_file.testing_dir;
    const dir = try dirs.make("one");
    defer dirs.removeTree(dir.slice()) catch {};
    var line: [300]u8 = undefined;
    const block = [_:null]?[*:0]const u8{ (try std.fmt.bufPrintSentinel(&line, "XDG_RUNTIME_DIR={s}", .{dir.slice()}, 0)).ptr, "WAYLAND_DISPLAY=/x/w7" };
    const env: sys.Environ = .{ .block = &block };
    var a = One.start(env, "", &.{}).first;
    try t.expect(a.fd >= 0);
    try t.expectEqual(null, a.hear());
    try t.expect(One.start(env, "", &.{ .page = .of("sound"), .token = .of("abc") }) == .told);
    const w = a.hear().?;
    try t.expectEqualStrings("sound", w.page.slice());
    try t.expectEqualStrings("abc", w.token.slice());
    // One that broke leaves its socket behind.
    a.deinit();
    var b = One.start(env, "", &.{}).first;
    defer b.deinit();
    try t.expect(b.fd >= 0);
}
