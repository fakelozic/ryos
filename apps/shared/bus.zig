//! A line to the desktop's bus or the system's, for a thread that may wait: a call, and its answer.

const std = @import("std");
const zui = @import("zui");
const sys = zui.os.sys;
const dbus = zui.dbus;
pub const Message = dbus.wire.Message;

pub const Call = struct {
    to: []const u8,
    path: []const u8,
    interface: []const u8,
    member: []const u8,
    /// The person may be asked for a password, and has all the time for it.
    asks: bool = false,
};

/// An `a{sv}` with nothing in it.
pub const Empty = struct {};

pub const Bus = struct {
    gpa: std.mem.Allocator,
    env: ?sys.Environ,
    which: enum { system, session },
    conn: ?dbus.Conn = null,
    buffers: dbus.conn.Buffers = undefined,
    /// Answers may carry open files (`callForFile`).
    files: bool = false,
    /// When it last couldn't be reached.
    failed: u64 = 0,
    /// Set by another thread: nobody waits any more.
    stop: ?*const std.atomic.Value(bool) = null,
    /// What the other end called its error.
    why_buf: [120]u8 = undefined,
    why: []const u8 = "",

    /// How long an answer may take.
    patience: u64 = 3 * std.time.ns_per_s,

    /// So often a wait looks whether it is still wanted.
    const slice = 200 * std.time.ns_per_ms;

    pub const Error = error{ NoBus, Refused };

    fn stopped(b: *const Bus) bool {
        return if (b.stop) |s| s.load(.acquire) else false;
    }

    pub fn close(b: *Bus) void {
        if (b.conn) |*c| {
            c.close();
            b.buffers.free(b.gpa);
            b.conn = null;
        }
    }

    /// The line itself, for who wants to hear signals on it.
    pub fn open(b: *Bus) Error!*dbus.Conn {
        if (b.conn) |*c| if (c.ready()) return c;
        const now = sys.monoNs();
        // One that isn't there is not looked for each second.
        if (b.failed != 0 and now - b.failed < 10 * std.time.ns_per_s) return error.NoBus;
        b.failed = now;
        const env = b.env orelse return error.NoBus;
        if (b.conn == null) {
            b.buffers = dbus.conn.Buffers.alloc(b.gpa, .{ .in = 1 << 20, .out = 16 << 10, .scratch = 16 << 10 }) catch return error.NoBus;
            b.conn = .init(b.buffers);
            if (b.files) b.conn.?.files = .ask;
        }
        const c = &b.conn.?;
        switch (b.which) {
            .session => c.connectSession(env) catch return error.NoBus,
            .system => {
                const a = if (env.get("DBUS_SYSTEM_BUS_ADDRESS")) |t| dbus.conn.Address.parse(t) else dbus.conn.Address.path("/run/dbus/system_bus_socket");
                c.connect(a catch return error.NoBus) catch return error.NoBus;
            },
        }
        const until = sys.monoNs() + b.patience;
        while (!c.ready()) c.waitReady(slice) catch |e| {
            if (e == error.Timeout and sys.monoNs() < until and !b.stopped()) continue;
            c.close();
            return error.NoBus;
        };
        b.failed = 0;
        return c;
    }

    /// The answer, good until the next call. `Refused` when the other end said no: `why`.
    pub fn call(b: *Bus, what: Call, comptime signature: []const u8, args: anytype) Error!Message {
        return b.hear(what, try b.say(what, signature, args));
    }
    /// The same for a call whose answer is an open file, which is the caller's then. `what.asks` and all else as with `call`.
    ///
    /// AFTER ZUI 0.5.0: `Conn` can only send files; if it can receive them by then, `takeFile` goes.
    pub fn callForFile(b: *Bus, what: Call, comptime signature: []const u8, args: anytype) Error!sys.fd_t {
        const c = try b.open();
        if (c.files != .yes) return error.NoBus;
        const serial = try b.say(what, signature, args);
        const until = b.patienceOf(what);
        var file: ?sys.fd_t = null;
        errdefer if (file) |x| sys.close(x);
        while (true) {
            while (c.next() catch return error.NoBus) |m| if (m.reply_serial == serial) {
                if (m.kind == .reply) return file orelse error.Refused;
                b.keepWhy(&m);
                return error.Refused;
            };
            if (sys.monoNs() > until or b.stopped()) {
                c.close();
                return error.NoBus;
            }
            c.flush() catch return error.NoBus;
            var fds = [_]std.os.linux.pollfd{c.pollfd()};
            sys.poll(&fds, slice) catch return error.NoBus;
            if (fds[0].revents != 0) takeFile(c, &file) catch {
                c.close();
                return error.NoBus;
            };
        }
    }
    /// Reads what has come, and keeps the file that came with it.
    fn takeFile(c: *dbus.Conn, file: *?sys.fd_t) !void {
        const linux = std.os.linux;
        std.mem.copyForwards(u8, c.in[0 .. c.in_end - c.in_start], c.in[c.in_start..c.in_end]);
        c.in_end -= c.in_start;
        c.in_start = 0;
        var into: std.posix.iovec = .{ .base = c.in[c.in_end..].ptr, .len = c.in.len - c.in_end };
        if (into.len == 0) return error.TooBig;
        const head = @sizeOf(linux.cmsghdr);
        // Room for more than one: what isn't asked for is closed.
        var control: [head + dbus.Conn.most_files * @sizeOf(sys.fd_t)]u8 align(@alignOf(linux.cmsghdr)) = undefined;
        var m: linux.msghdr = .{ .name = null, .namelen = 0, .iov = @ptrCast(&into), .iovlen = 1, .control = &control, .controllen = control.len, .flags = 0 };
        const rc = linux.recvmsg(c.fd, &m, linux.MSG.DONTWAIT | linux.MSG.CMSG_CLOEXEC);
        switch (linux.errno(rc)) {
            .SUCCESS => {},
            .AGAIN, .INTR => return,
            else => return error.Closed,
        }
        if (rc == 0) return error.Closed;
        c.in_end += rc;
        if (m.controllen < head) return;
        const first: *const linux.cmsghdr = @ptrCast(&control);
        if (first.level != linux.SOL.SOCKET or first.type != 1) return; // SCM_RIGHTS
        const all = std.mem.bytesAsSlice(sys.fd_t, control[head..@min(first.len, m.controllen)]);
        for (all) |x| if (file.* == null) {
            file.* = x;
        } else sys.close(x);
    }

    /// Sends it, and gives its number.
    fn say(b: *Bus, what: Call, comptime signature: []const u8, args: anytype) Error!u32 {
        b.why = "";
        const c = try b.open();
        var w = c.writer();
        const serial = c.nextSerial();
        dbus.wire.begin(&w, .call, if (what.asks) 4 else 0, serial, .{ .destination = what.to, .path = what.path, .interface = what.interface, .member = what.member, .signature = signature });
        inline for (args, 0..) |arg, i| {
            const at = comptime place(signature, i);
            if (@TypeOf(arg) == Empty) {
                w.endArray(w.beginArray(8));
                continue;
            }
            // One that writes itself: options with values of several types.
            if (@typeInfo(@TypeOf(arg)) == .@"struct" and @hasDecl(@TypeOf(arg), "write")) {
                arg.write(&w);
                continue;
            }
            w.value(signature[at..][0..comptime dbus.wire.singleLength(signature[at..])], arg);
        }
        if (!c.send(&w)) return error.NoBus;
        return serial;
    }
    fn patienceOf(b: *const Bus, what: Call) u64 {
        return sys.monoNs() + @as(u64, if (what.asks) 10 * std.time.ns_per_min else b.patience);
    }
    fn keepWhy(b: *Bus, m: *const Message) void {
        const n = @min(m.error_name.len, b.why_buf.len);
        @memcpy(b.why_buf[0..n], m.error_name[0..n]);
        b.why = b.why_buf[0..n];
    }
    fn hear(b: *Bus, what: Call, serial: u32) Error!Message {
        const c = &b.conn.?;
        const until = b.patienceOf(what);
        while (true) {
            const m = c.waitReply(serial, slice) catch |e| {
                if (e == error.Timeout and sys.monoNs() < until and !b.stopped()) continue;
                // An answer that comes later would be taken for another's.
                c.close();
                return error.NoBus;
            };
            if (m.kind == .reply) return m;
            b.keepWhy(&m);
            return error.Refused;
        }
    }

    fn place(comptime signature: []const u8, comptime n: usize) usize {
        comptime var at: usize = 0;
        inline for (0..n) |_| at += comptime dbus.wire.singleLength(signature[at..]);
        return at;
    }

    /// One property, its reader at the value; null when it isn't there or of another type.
    pub fn property(b: *Bus, to: []const u8, path: []const u8, interface: []const u8, name: []const u8, signature: []const u8) ?dbus.wire.Reader {
        const m = b.call(.{ .to = to, .path = path, .interface = "org.freedesktop.DBus.Properties", .member = "Get" }, "ss", .{ interface, name }) catch return null;
        if (!std.mem.eql(u8, m.signature, "v")) return null;
        var r = m.body();
        const sig = r.variant() catch return null;
        return if (std.mem.eql(u8, sig, signature)) r else null;
    }
};
