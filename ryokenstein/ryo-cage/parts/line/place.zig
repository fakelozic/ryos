//! Where a part is found: a socket with its name, in a folder only this person can open. Apps in a sandbox,
//! such as Flatpaks, don't see it.

const std = @import("std");
const zui = @import("zui");
const sys = zui.os.sys;
const linux = std.os.linux;

/// Whoever starts a part when it is asked for (start/) has opened its socket already, and says its number here.
pub const given = "RYO_LISTEN";

pub const Error = sys.Error || error{ NameTooLong, NoFolder, Taken, LeftAlone };

pub fn folder(env: sys.Environ) Error!sys.Path {
    return sys.Path.join(&.{ env.folder("XDG_RUNTIME_DIR") orelse return error.NoFolder, "ryo" });
}

/// The socket others find this part at: the one that was given to us, or, started by hand, one of our own.
pub fn listen(env: sys.Environ, name: []const u8) Error!sys.fd_t {
    if (env.get(given)) |n| {
        const fd = std.fmt.parseInt(sys.fd_t, n, 10) catch return error.Failed;
        // Not for programs we start.
        _ = try sys.check(linux.fcntl(fd, linux.F.SETFD, linux.FD_CLOEXEC));
        // Who started us ends us too: the next one starts parts of its own.
        _ = try sys.check(linux.prctl(@backingInt(linux.PR.SET_PDEATHSIG), @backingInt(linux.SIG.TERM), 0, 0, 0));
        // It may have ended before we could say so. The socket knows who made it.
        if (try maker(fd) != linux.getppid()) return error.LeftAlone;
        return fd;
    }
    return open(env, name);
}

fn maker(listener: sys.fd_t) sys.Error!linux.pid_t {
    var who: extern struct { pid: linux.pid_t, uid: linux.uid_t, gid: linux.gid_t } = undefined;
    var len: linux.socklen_t = @sizeOf(@TypeOf(who));
    _ = try sys.check(linux.getsockopt(listener, linux.SOL.SOCKET, linux.SO.PEERCRED, @ptrCast(&who), &len));
    return who.pid;
}

/// `Taken`: somebody listens there. One that is left over from a program that ended is replaced.
pub fn open(env: sys.Environ, name: []const u8) Error!sys.fd_t {
    const dir = try folder(env);
    try sys.makePath(dir.slice(), 0o700);
    const address = try sys.unixAddressIn(dir.slice(), name);
    // One at a time, or two that begin together take each other's away.
    const lock: sys.fd_t = @intCast(try sys.check(linux.open(dir.z(), .{ .DIRECTORY = true, .CLOEXEC = true }, 0)));
    defer sys.close(lock);
    while (sys.check(linux.flock(lock, std.posix.LOCK.EX))) |_| break else |err| if (err != error.Interrupted) return err;
    if (call(env, name)) |fd| {
        sys.close(fd);
        return error.Taken;
    } else |err| switch (err) {
        error.NotFound => {},
        // More wait at it than it has room for, so there is one.
        error.WouldBlock => return error.Taken,
        // Only this says that nobody listens there any more. Others say something about us.
        else => if (err != error.Failed or sys.last != .CONNREFUSED) return err,
    }
    const path = try sys.Path.join(&.{ dir.slice(), name });
    try sys.removeIfThere(path.z());
    const fd = try socket();
    errdefer sys.close(fd);
    _ = try sys.check(linux.bind(fd, @ptrCast(&address), @sizeOf(linux.sockaddr.un)));
    _ = try sys.check(linux.listen(fd, 16));
    return fd;
}

/// A line to the part of this name. It never waits.
pub fn call(env: sys.Environ, name: []const u8) Error!sys.fd_t {
    const dir = try folder(env);
    const address = try sys.unixAddressIn(dir.slice(), name);
    const fd = try socket();
    errdefer sys.close(fd);
    _ = try sys.check(linux.connect(fd, @ptrCast(&address), @sizeOf(linux.sockaddr.un)));
    return fd;
}

fn socket() sys.Error!sys.fd_t {
    return @intCast(try sys.check(linux.socket(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC | linux.SOCK.NONBLOCK, 0)));
}

/// For tests: an environment with a runtime folder of its own. In /tmp, for the way to a socket must be short.
pub const Room = struct {
    dir: sys.Path,
    line: [100]u8 = undefined,
    block: [1:null]?[*:0]const u8 = undefined,

    var count: std.atomic.Value(u32) = .init(0);

    /// It stays where it is from then on.
    pub fn init(r: *Room) !void {
        var buf: [60]u8 = undefined;
        const name = try std.fmt.bufPrint(&buf, "/tmp/ryo-test-{d}-{d}", .{ linux.getpid(), count.fetchAdd(1, .monotonic) });
        r.* = .{ .dir = try sys.Path.from(name) };
        try sys.makePath(name, 0o700);
        r.block[0] = (try std.fmt.bufPrintSentinel(&r.line, "XDG_RUNTIME_DIR={s}", .{name}, 0)).ptr;
    }
    pub fn env(r: *const Room) sys.Environ {
        return .{ .block = &r.block };
    }
    pub fn deinit(r: *Room) void {
        zui.os.private_file.testing_dir.removeTree(r.dir.slice()) catch {};
    }
};

test "one listens, and a socket that is left over is replaced" {
    const t = std.testing;
    var room: Room = undefined;
    try room.init();
    defer room.deinit();
    const env = room.env();
    try t.expectError(error.NotFound, call(env, "sound"));
    const a = try listen(env, "sound");
    sys.close(try call(env, "sound"));
    try t.expectError(error.Taken, open(env, "sound"));
    const dir = try folder(env);
    try t.expectEqual(0o700, (try sys.stat(dir.z(), false)).mode & 0o777);
    sys.close(a);
    if (call(env, "sound")) |_| return error.TestUnexpectedResult else |_| {}
    const b = try open(env, "sound");
    defer sys.close(b);
    sys.close(try call(env, "sound"));
    try t.expectError(error.NoFolder, open(.empty, "sound"));
}

test "a living part keeps its socket, however busy it is, and also when we have no numbers left for files" {
    const t = std.testing;
    var room: Room = undefined;
    try room.init();
    defer room.deinit();
    const env = room.env();
    const a = try open(env, "sound");
    defer sys.close(a);
    // It lets nobody in, until no more can wait.
    var held: [64]sys.fd_t = undefined;
    var n: usize = 0;
    while (call(env, "sound")) |fd| : (n += 1) held[n] = fd else |err| try t.expectEqual(error.WouldBlock, err);
    try t.expectError(error.Taken, open(env, "sound"));
    for (held[0..n]) |fd| sys.close(fd);
    while (sys.check(linux.accept4(a, null, null, linux.SOCK.NONBLOCK))) |fd| sys.close(@intCast(fd)) else |_| {}
    // Enough for the folder, not for the socket.
    const free: u64 = @intCast(try sys.check(linux.fcntl(a, linux.F.DUPFD_CLOEXEC, 0)));
    sys.close(@intCast(free));
    var limit: linux.rlimit = undefined;
    _ = try sys.check(linux.getrlimit(.NOFILE, &limit));
    _ = try sys.check(linux.setrlimit(.NOFILE, &.{ .cur = free + 1, .max = limit.max }));
    const second = open(env, "sound");
    _ = try sys.check(linux.setrlimit(.NOFILE, &limit));
    try t.expectError(error.Failed, second);
    sys.close(try call(env, "sound"));
}

test "of two that begin together one has it" {
    const t = std.testing;
    var room: Room = undefined;
    try room.init();
    defer room.deinit();
    const Start = struct {
        fn go(r: *const Room, missing: *std.atomic.Value(u32), fd: *Error!sys.fd_t) void {
            _ = missing.fetchSub(1, .acq_rel);
            while (missing.load(.acquire) != 0) std.atomic.spinLoopHint();
            fd.* = open(r.env(), "sound");
        }
    };
    for (0..200) |_| {
        var missing: std.atomic.Value(u32) = .init(2);
        var fds: [2]Error!sys.fd_t = undefined;
        const other = try std.Thread.spawn(.{}, Start.go, .{ &room, &missing, &fds[0] });
        Start.go(&room, &missing, &fds[1]);
        other.join();
        var have: usize = 0;
        for (fds) |f| if (f) |fd| {
            have += 1;
            sys.close(fd);
        } else |err| try t.expectEqual(error.Taken, err);
        try t.expectEqual(1, have);
    }
}

test "a part whose starter is gone doesn't begin" {
    const t = std.testing;
    var room: Room = undefined;
    try room.init();
    defer room.deinit();
    // We made this one ourselves, so whoever started us is another. The right way is tested with real programs in start/.
    const fd = try open(room.env(), "sound");
    defer sys.close(fd);
    try t.expectEqual(linux.getpid(), try maker(fd));
    var buf: [40]u8 = undefined;
    const block: [2:null]?[*:0]const u8 = .{ room.block[0], (try std.fmt.bufPrintSentinel(&buf, given ++ "={d}", .{fd}, 0)).ptr };
    try t.expectError(error.LeftAlone, listen(.{ .block = &block }, "sound"));
}
