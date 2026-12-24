//! Permission to use the screen and the input devices, from logind (part of systemd).
//!
//! logind hands out each device, and takes them back when the person switches to another text
//! screen (Ctrl+Alt+F-key). When we end, even by a crash, it gives the text screen back in order.
//! That is why nothing in here works around it.
//!
//! `direct` opens the devices without asking, as root, for tests in a virtual machine.

const std = @import("std");
const zui = @import("zui");
const sys = zui.os.sys;
const linux = std.os.linux;
const wire = zui.dbus.wire;

const login = "org.freedesktop.login1";
const session_interface = "org.freedesktop.login1.Session";
const answer_limit = 5 * std.time.ns_per_s;

pub const Error = error{ NoLogin, NotAllowed, Taken, Failed };

pub const Device = struct { fd: sys.fd_t, major: u32, minor: u32 };

pub const Event = union(enum) {
    /// The device stops working until it comes back. `Seat.next` has answered logind already.
    paused: struct { major: u32, minor: u32 },
    /// It works again; the descriptor is a new one, for the caller to close.
    back: Device,
    /// The computer sleeps as soon as `Seat.ready` was called, or after some seconds without it.
    sleeps,
    /// It is awake again, or nothing came of it.
    woke,
    /// Somebody asks to lock the screen (`loginctl lock-session`, the panel, any app), or lets the person in from outside.
    lock,
    unlock,
};

const manager = "org.freedesktop.login1.Manager";
const manager_path = "/org/freedesktop/login1";

pub const Seat = struct {
    bus: ?Bus,
    /// logind's object for this session.
    path_buf: [128]u8 = undefined,
    path_len: usize = 0,
    /// While it is open, the computer waits for us before it sleeps.
    hold: sys.fd_t = -1,
    /// While it is open, the button on the computer is ours. Otherwise logind shuts it down.
    buttons: sys.fd_t = -1,

    pub const direct: Seat = .{ .bus = null };

    /// Asks logind for control of this session. `Taken`: another desktop runs in it.
    pub fn init(seat: *Seat, env: sys.Environ) Error!void {
        seat.* = .{ .bus = null };
        seat.bus = Bus.connect("/run/dbus/system_bus_socket") catch return error.NoLogin;
        errdefer seat.deinit();
        const bus = &seat.bus.?;
        const id = env.get("XDG_SESSION_ID");
        const found = if (id) |text|
            bus.call("/org/freedesktop/login1", "org.freedesktop.login1.Manager", "GetSession", "s", .{text})
        else
            bus.call("/org/freedesktop/login1", "org.freedesktop.login1.Manager", "GetSessionByPID", "u", .{@as(u32, 0)});
        const m = found catch return error.NoLogin;
        var r = m.body();
        const object = r.objectPath() catch return error.Failed;
        if (object.len > seat.path_buf.len) return error.Failed;
        @memcpy(seat.path_buf[0..object.len], object);
        seat.path_len = object.len;
        _ = bus.call(seat.path(), session_interface, "Activate", "", .{}) catch {};
        _ = bus.call(seat.path(), session_interface, "TakeControl", "b", .{false}) catch |err| {
            return if (err == error.Answered and std.mem.endsWith(u8, bus.problem(), "EBUSY")) error.Taken else error.NotAllowed;
        };
        // Without these it still works, only less nicely.
        _ = bus.callTo("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "AddMatch", "s", .{"type='signal',sender='org.freedesktop.login1',interface='org.freedesktop.login1.Manager',member='PrepareForSleep'"}) catch {};
        var rule: [300]u8 = undefined;
        for ([_][]const u8{ "Lock", "Unlock" }) |member| {
            const text = std.fmt.bufPrint(&rule, "type='signal',sender='org.freedesktop.login1',interface='{s}',path='{s}',member='{s}'", .{ session_interface, seat.path(), member }) catch continue;
            _ = bus.callTo("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "AddMatch", "s", .{text}) catch {};
        }
        seat.wait();
        seat.buttons = seat.inhibit("handle-power-key:handle-suspend-key:handle-hibernate-key", "block", "The button is for the desktop");
    }

    fn inhibit(seat: *Seat, what: []const u8, how: []const u8, why: []const u8) sys.fd_t {
        const bus = if (seat.bus) |*b| b else return -1;
        _ = bus.call(manager_path, manager, "Inhibit", "ssss", .{ what, "ryo-cage", why, how }) catch return -1;
        return bus.takeFile(bus.kept_files) orelse -1;
    }
    /// From now on the computer waits for `ready` before it sleeps.
    pub fn wait(seat: *Seat) void {
        if (seat.hold < 0) seat.hold = seat.inhibit("sleep", "delay", "The screen goes off first");
    }
    pub fn ready(seat: *Seat) void {
        if (seat.hold >= 0) sys.close(seat.hold);
        seat.hold = -1;
    }
    /// Others ask logind whether this session is locked.
    pub fn locked(seat: *Seat, on: bool) void {
        if (seat.bus) |*bus| bus.tell(seat.path(), session_interface, "SetLockedHint", "b", .{on});
    }
    /// Puts the computer to sleep. False: logind said no, perhaps because something important runs.
    pub fn sleep(seat: *Seat) bool {
        return seat.ask("Suspend");
    }
    pub fn off(seat: *Seat) bool {
        return seat.ask("PowerOff");
    }
    fn ask(seat: *Seat, what: []const u8) bool {
        const bus = if (seat.bus) |*b| b else return false;
        // Not "ask for a password": nobody may be there.
        _ = bus.call(manager_path, manager, what, "b", .{false}) catch return false;
        return true;
    }

    pub fn deinit(seat: *Seat) void {
        if (seat.bus) |*bus| {
            if (seat.path_len > 0) _ = bus.call(seat.path(), session_interface, "ReleaseControl", "", .{}) catch {};
            bus.close();
        }
        seat.ready();
        if (seat.buttons >= 0) sys.close(seat.buttons);
        seat.buttons = -1;
        seat.bus = null;
    }

    fn path(seat: *const Seat) []const u8 {
        return seat.path_buf[0..seat.path_len];
    }

    pub fn open(seat: *Seat, file: [*:0]const u8) Error!Device {
        var st: linux.Statx = undefined;
        _ = sys.check(linux.statx(linux.AT.FDCWD, file, 0, .{ .TYPE = true }, &st)) catch return error.Failed;
        const major = st.rdev_major;
        const minor = st.rdev_minor;
        const bus = if (seat.bus) |*b| b else {
            const own = sys.open(file, .{ .ACCMODE = .RDWR, .NONBLOCK = true }, 0) catch return error.NotAllowed;
            return .{ .fd = own, .major = major, .minor = minor };
        };
        _ = bus.call(seat.path(), session_interface, "TakeDevice", "uu", .{ major, minor }) catch return error.NotAllowed;
        // Files of signals that came before the answer are still waiting in front.
        const given = bus.takeFile(bus.kept_files) orelse return error.Failed;
        sys.setNonblocking(given, true) catch {};
        return .{ .fd = given, .major = major, .minor = minor };
    }

    /// Gives back a device that isn't needed.
    pub fn release(seat: *Seat, device: Device) void {
        if (seat.bus) |*bus| _ = bus.call(seat.path(), session_interface, "ReleaseDevice", "uu", .{ device.major, device.minor }) catch {};
        sys.close(device.fd);
    }

    /// The device behind a descriptor from `open`.
    pub fn which(_: *const Seat, open_fd: sys.fd_t) Device {
        var st = std.mem.zeroes(linux.Statx);
        _ = linux.statx(open_fd, "", linux.AT.EMPTY_PATH, .{ .TYPE = true }, &st);
        return .{ .fd = open_fd, .major = st.rdev_major, .minor = st.rdev_minor };
    }

    /// Whether `next` may have something that arrived while an answer was awaited. The descriptor
    /// doesn't wake anyone for that.
    pub fn pending(seat: *const Seat) bool {
        const b = if (seat.bus) |*b| b else return false;
        return b.kept_at < b.kept_len or b.in_len > b.used;
    }

    /// Shows another text screen, 1 to 12. It happens later, or not at all.
    pub fn switchTo(seat: *Seat, number: u32) void {
        if (seat.bus) |*bus| bus.tell("/org/freedesktop/login1/seat/self", "org.freedesktop.login1.Seat", "SwitchTo", "u", .{number});
    }

    pub fn fd(seat: *const Seat) sys.fd_t {
        return if (seat.bus) |b| b.fd else -1;
    }

    /// What is said of this session. Each has its own path, and those of other people are no business of ours.
    fn asks(seat: *const Seat, m: wire.Message) ?Event {
        if (seat.path_len == 0 or !std.mem.eql(u8, m.path, seat.path())) return null;
        return if (m.is(session_interface, "Lock")) .lock else if (m.is(session_interface, "Unlock")) .unlock else null;
    }

    /// Something that already arrived, or null. `Failed`: logind is gone.
    pub fn next(seat: *Seat) Error!?Event {
        const bus = if (seat.bus) |*b| b else return null;
        while (true) {
            const m = (bus.next() catch return error.Failed) orelse return null;
            if (m.kind != .signal) continue;
            var r = m.body();
            if (m.is(session_interface, "PauseDevice") and std.mem.eql(u8, m.signature, "uus")) {
                const major = r.uint32() catch unreachable;
                const minor = r.uint32() catch unreachable;
                const how = r.string() catch unreachable;
                // "pause" waits for a word from us; "force" and "gone" don't.
                if (std.mem.eql(u8, how, "pause")) bus.tell(seat.path(), session_interface, "PauseDeviceComplete", "uu", .{ major, minor });
                return .{ .paused = .{ .major = major, .minor = minor } };
            }
            if (m.is(session_interface, "ResumeDevice") and std.mem.eql(u8, m.signature, "uuh")) {
                const major = r.uint32() catch unreachable;
                const minor = r.uint32() catch unreachable;
                const file = bus.takeFile(0) orelse return error.Failed;
                // Kept ones come out first.
                bus.kept_files -|= 1;
                sys.setNonblocking(file, true) catch {};
                return .{ .back = .{ .fd = file, .major = major, .minor = minor } };
            }
            if (seat.asks(m)) |event| return event;
            if (m.is(manager, "PrepareForSleep") and std.mem.eql(u8, m.signature, "b")) return if (r.boolean() catch unreachable) .sleeps else .woke;
        }
    }
};

/// A small D-Bus connection that can receive open files (zui's own can only send them).
const Bus = struct {
    fd: sys.fd_t,
    serial: u32 = 0,
    in: [32 * 1024]u8 = undefined,
    in_len: usize = 0,
    /// Bytes of the message handed out last, dropped at the next `next`.
    used: usize = 0,
    files: [32]sys.fd_t = undefined,
    file_count: usize = 0,
    problem_buf: [128]u8 = undefined,
    problem_len: usize = 0,
    /// Signals that came while an answer was awaited, one after the other.
    kept: [8 * 1024]u8 = undefined,
    kept_len: usize = 0,
    kept_at: usize = 0,
    /// How many of them brought a file.
    kept_files: usize = 0,

    const CallError = error{ Lost, Answered, TooLong };

    fn connect(socket: []const u8) !Bus {
        const addr = try sys.unixAddress(socket);
        const fd: sys.fd_t = @intCast(try sys.check(linux.socket(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0)));
        errdefer sys.close(fd);
        try sys.setTimeout(fd, .read, answer_limit);
        try sys.setTimeout(fd, .write, answer_limit);
        _ = try sys.check(linux.connect(fd, @ptrCast(&addr), @sizeOf(linux.sockaddr.un)));
        var b: Bus = .{ .fd = fd };
        var text: [64]u8 = undefined;
        var w: std.Io.Writer = .fixed(&text);
        w.writeAll("\x00AUTH EXTERNAL ") catch unreachable;
        var digits: [16]u8 = undefined;
        for (std.fmt.bufPrint(&digits, "{d}", .{linux.getuid()}) catch unreachable) |c| w.print("{x:0>2}", .{c}) catch unreachable;
        w.writeAll("\r\n") catch unreachable;
        try sys.writeAll(fd, w.buffered());
        if (!std.mem.startsWith(u8, try b.line(), "OK ")) return error.Refused;
        try sys.writeAll(fd, "NEGOTIATE_UNIX_FD\r\n");
        if (!std.mem.startsWith(u8, try b.line(), "AGREE_UNIX_FD")) return error.Refused;
        try sys.writeAll(fd, "BEGIN\r\n");
        _ = try b.callTo("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "Hello", "", .{});
        return b;
    }

    /// One line of the sign-in, byte by byte: nothing after it may be read yet.
    fn line(b: *Bus) ![]const u8 {
        var n: usize = 0;
        while (n < 256) {
            if (try sys.read(b.fd, b.in[n..][0..1]) == 0) return error.Refused;
            n += 1;
            if (n >= 2 and std.mem.eql(u8, b.in[n - 2 .. n], "\r\n")) return b.in[0 .. n - 2];
        }
        return error.Refused;
    }

    fn close(b: *Bus) void {
        for (b.files[0..b.file_count]) |f| sys.close(f);
        sys.close(b.fd);
    }

    fn problem(b: *const Bus) []const u8 {
        return b.problem_buf[0..b.problem_len];
    }

    /// A file that came and wasn't taken; 0 is the oldest.
    fn takeFile(b: *Bus, i: usize) ?sys.fd_t {
        if (i >= b.file_count) return null;
        const f = b.files[i];
        b.file_count -= 1;
        std.mem.copyForwards(sys.fd_t, b.files[i..b.file_count], b.files[i + 1 .. b.file_count + 1]);
        return f;
    }

    fn write(b: *Bus, to: []const u8, flags: u8, path: []const u8, interface: []const u8, member: []const u8, comptime signature: []const u8, args: anytype) CallError!u32 {
        var buf: [1024]u8 = undefined;
        var w: wire.Writer = .{ .buf = &buf };
        b.serial += 1;
        wire.begin(&w, .call, flags, b.serial, .{ .destination = to, .path = path, .interface = interface, .member = member, .signature = signature });
        inline for (args, 0..) |arg, i| w.value(signature[i..][0..1], arg);
        wire.finish(&w);
        if (w.overflow) return error.TooLong;
        sys.writeAll(b.fd, buf[0..w.len]) catch return error.Lost;
        return b.serial;
    }

    /// Calls without waiting for an answer.
    fn tell(b: *Bus, path: []const u8, interface: []const u8, member: []const u8, comptime signature: []const u8, args: anytype) void {
        _ = b.write(login, wire.no_reply, path, interface, member, signature, args) catch {};
    }

    fn call(b: *Bus, path: []const u8, interface: []const u8, member: []const u8, comptime signature: []const u8, args: anytype) CallError!wire.Message {
        return b.callTo(login, path, interface, member, signature, args);
    }

    /// Calls and waits for the answer. `Answered`: it was no; `problem` says which.
    fn callTo(b: *Bus, to: []const u8, path: []const u8, interface: []const u8, member: []const u8, comptime signature: []const u8, args: anytype) CallError!wire.Message {
        const serial = try b.write(to, 0, path, interface, member, signature, args);
        while (true) {
            const m = (b.message() catch return error.Lost) orelse {
                b.fill(true) catch return error.Lost;
                continue;
            };
            if (m.kind == .signal) b.keep(m);
            if (m.reply_serial != serial) continue;
            if (m.kind == .reply) return m;
            b.problem_len = @min(m.error_name.len, b.problem_buf.len);
            @memcpy(b.problem_buf[0..b.problem_len], m.error_name[0..b.problem_len]);
            return error.Answered;
        }
    }

    fn keep(b: *Bus, m: wire.Message) void {
        const file = m.is(session_interface, "ResumeDevice");
        const data = m.data;
        // Only these matter, and few can come at once.
        if (!file and !m.is(session_interface, "PauseDevice") and !m.is(manager, "PrepareForSleep") and !m.is(session_interface, "Lock") and !m.is(session_interface, "Unlock")) return;
        if (data.len > b.kept.len - b.kept_len) {
            if (file) if (b.takeFile(b.kept_files)) |f| sys.close(f);
            return;
        }
        if (file) b.kept_files += 1;
        @memcpy(b.kept[b.kept_len..][0..data.len], data);
        b.kept_len += data.len;
    }

    /// The next message, without waiting.
    fn next(b: *Bus) !?wire.Message {
        if (b.kept_at < b.kept_len) {
            const rest = b.kept[b.kept_at..b.kept_len];
            const len = try wire.messageLength(rest[0..16]);
            b.kept_at += len;
            return try wire.parse(rest[0..len]);
        }
        b.kept_at = 0;
        b.kept_len = 0;
        b.kept_files = 0;
        if (try b.message()) |m| return m;
        b.fill(false) catch |err| return if (err == error.WouldBlock) null else err;
        return b.message();
    }

    /// The next whole message already read. It is good until the next call.
    fn message(b: *Bus) !?wire.Message {
        std.mem.copyForwards(u8, b.in[0 .. b.in_len - b.used], b.in[b.used..b.in_len]);
        b.in_len -= b.used;
        b.used = 0;
        if (b.in_len < 16) return null;
        const len = try wire.messageLength(b.in[0..16]);
        if (len > b.in.len) return error.TooBig;
        if (b.in_len < len) return null;
        b.used = len;
        // Aligned as the format wants: a message starts at the buffer's start.
        return try wire.parse(b.in[0..len]);
    }

    fn fill(b: *Bus, wait: bool) !void {
        var iov = [_]std.posix.iovec{.{ .base = b.in[b.in_len..].ptr, .len = b.in.len - b.in_len }};
        const head = @sizeOf(linux.cmsghdr);
        var control: [head + 16 * 4]u8 align(@alignOf(linux.cmsghdr)) = undefined;
        var msg: linux.msghdr = .{ .name = null, .namelen = 0, .iov = &iov, .iovlen = 1, .control = &control, .controllen = control.len, .flags = 0 };
        const got = while (true) {
            break sys.check(linux.recvmsg(b.fd, &msg, linux.MSG.CMSG_CLOEXEC | if (wait) 0 else @as(u32, linux.MSG.DONTWAIT))) catch |err| {
                if (err == error.Interrupted) continue;
                return err;
            };
        };
        if (got == 0) return error.Closed;
        b.in_len += got;
        if (msg.controllen < head) return;
        const header = std.mem.bytesToValue(linux.cmsghdr, control[0..head]);
        if (header.level != linux.SOL.SOCKET or header.type != linux.SCM.RIGHTS) return;
        var at: usize = head;
        while (at + 4 <= header.len) : (at += 4) {
            const f = std.mem.readInt(i32, control[at..][0..4], .little);
            if (b.file_count == b.files.len) {
                sys.close(f);
                continue;
            }
            b.files[b.file_count] = f;
            b.file_count += 1;
        }
    }
};

const testing = std.testing;

/// The other end of the line: a login service that does nothing but what the test writes.
const Pretend = struct {
    fd: sys.fd_t,
    serial: u32 = 100,

    fn answer(q: *Pretend, to: u32, files: []const sys.fd_t) !void {
        var buf: [512]u8 = undefined;
        var w: wire.Writer = .{ .buf = &buf };
        q.serial += 1;
        wire.begin(&w, .reply, 0, q.serial, .{ .reply_serial = to, .signature = if (files.len > 0) "h" else "" });
        if (files.len > 0) w.uint32(0);
        wire.finish(&w);
        if (files.len == 0) return sys.writeAll(q.fd, buf[0..w.len]);
        var control: [@sizeOf(linux.cmsghdr) + 8]u8 align(@alignOf(linux.cmsghdr)) = @splat(0);
        @memcpy(control[0..@sizeOf(linux.cmsghdr)], std.mem.asBytes(&linux.cmsghdr{ .len = @sizeOf(linux.cmsghdr) + 4, .level = linux.SOL.SOCKET, .type = linux.SCM.RIGHTS }));
        std.mem.writeInt(i32, control[@sizeOf(linux.cmsghdr)..][0..4], files[0], .little);
        const iov = [_]std.posix.iovec_const{.{ .base = &buf, .len = w.len }};
        const msg: linux.msghdr_const = .{ .name = null, .namelen = 0, .iov = &iov, .iovlen = 1, .control = &control, .controllen = control.len, .flags = 0 };
        _ = try sys.check(linux.sendmsg(q.fd, &msg, 0));
    }
    fn refuse(q: *Pretend, to: u32) !void {
        var buf: [512]u8 = undefined;
        var w: wire.Writer = .{ .buf = &buf };
        q.serial += 1;
        wire.begin(&w, .failure, 0, q.serial, .{ .reply_serial = to, .error_name = "org.freedesktop.login1.BlockedByInhibitorLock" });
        wire.finish(&w);
        try sys.writeAll(q.fd, buf[0..w.len]);
    }
    /// Something about a session.
    fn of(q: *Pretend, path: []const u8, member: []const u8) !void {
        var buf: [512]u8 = undefined;
        var w: wire.Writer = .{ .buf = &buf };
        q.serial += 1;
        wire.begin(&w, .signal, 0, q.serial, .{ .path = path, .interface = session_interface, .member = member });
        wire.finish(&w);
        try sys.writeAll(q.fd, buf[0..w.len]);
    }
    fn say(q: *Pretend, asleep: bool) !void {
        var buf: [512]u8 = undefined;
        var w: wire.Writer = .{ .buf = &buf };
        q.serial += 1;
        wire.begin(&w, .signal, 0, q.serial, .{ .path = manager_path, .interface = manager, .member = "PrepareForSleep", .signature = "b" });
        w.boolean(asleep);
        wire.finish(&w);
        try sys.writeAll(q.fd, buf[0..w.len]);
    }
};

test "the computer waits for us before it sleeps, and we hear of the morning" {
    const pair = try sys.socketPair();
    var q: Pretend = .{ .fd = pair[1] };
    defer sys.close(q.fd);
    sys.setNonblocking(pair[0], false) catch {};
    var seat: Seat = .{ .bus = .{ .fd = pair[0] } };
    defer {
        seat.ready();
        seat.bus.?.close();
    }
    var files: [2]sys.fd_t = undefined;
    _ = try sys.check(linux.pipe2(&files, .{ .CLOEXEC = true }));
    defer sys.close(files[0]);
    // The news comes before the answer: it isn't lost, and the file goes to the right one.
    try q.say(true);
    try q.answer(1, files[1..]);
    sys.close(files[1]);
    seat.wait();
    try testing.expect(seat.hold >= 0 and seat.pending());
    try testing.expectEqual(Event.sleeps, (try seat.next()).?);
    try testing.expectEqual(null, try seat.next());
    // Asked again it only stays: nothing is sent, and no answer waited for.
    const hold = seat.hold;
    seat.wait();
    try testing.expectEqual(hold, seat.hold);
    // While we hold it, the other end isn't closed.
    var fds = [_]linux.pollfd{.{ .fd = files[0], .events = linux.POLL.IN, .revents = 0 }};
    try sys.poll(&fds, 0);
    try testing.expectEqual(0, fds[0].revents);
    seat.ready();
    try sys.poll(&fds, 0);
    try testing.expect(fds[0].revents & linux.POLL.HUP != 0);

    try q.say(false);
    try testing.expectEqual(Event.woke, (try seat.next()).?);
    // A no is no reason to end.
    try q.answer(2, &.{});
    try testing.expect(seat.sleep());
    try q.refuse(3);
    try testing.expect(!seat.sleep());
    try q.refuse(4);
    seat.wait();
    try testing.expectEqual(-1, seat.hold);
}

test "asked to lock and to open, but only for this session, and logind hears how it is" {
    const pair = try sys.socketPair();
    var q: Pretend = .{ .fd = pair[1] };
    defer sys.close(q.fd);
    sys.setNonblocking(pair[0], false) catch {};
    var seat: Seat = .{ .bus = .{ .fd = pair[0] } };
    defer seat.bus.?.close();
    const mine = "/org/freedesktop/login1/session/_32";
    try q.of(mine, "Lock");
    try q.answer(1, &.{});
    // A session without a name is nobody's.
    try testing.expect(seat.sleep());
    try testing.expectEqual(null, try seat.next());
    @memcpy(seat.path_buf[0..mine.len], mine);
    seat.path_len = mine.len;
    try q.of("/org/freedesktop/login1/session/_33", "Unlock");
    try q.of(mine, "Lock");
    // They come while an answer is awaited, and aren't lost.
    try q.of(mine, "Unlock");
    try q.answer(2, &.{});
    try testing.expect(seat.sleep());
    try testing.expectEqual(Event.lock, (try seat.next()).?);
    try testing.expectEqual(Event.unlock, (try seat.next()).?);
    try testing.expectEqual(null, try seat.next());

    var buf: [1024]u8 = undefined;
    _ = try sys.read(q.fd, &buf);
    seat.locked(true);
    const said = buf[0..try sys.read(q.fd, &buf)];
    const m = try wire.parse(said);
    try testing.expect(m.is(session_interface, "SetLockedHint") and std.mem.eql(u8, m.path, mine));
    var body = m.body();
    try testing.expect(try body.boolean());
}
