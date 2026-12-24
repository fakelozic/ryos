//! One app's connection, from the window program's side.
//!
//! Everything an app sends is checked here, against the protocol's own description of each message,
//! before any other code sees it: the object exists, the message exists in the version the app
//! asked for, every argument is whole, objects are of the right kind, new ids are free. An app that
//! breaks a rule is told why and cut off. It must never be able to stop or slow down the others.
//!
//! Sending never waits: what the socket can't take is kept, up to a limit, and an app that doesn't
//! read for that long is cut off too.

const std = @import("std");
const zui = @import("zui");
const wl = zui.wl;
const sys = zui.os.sys;
const linux = std.os.linux;
const p = wl.protocol;
const Allocator = std.mem.Allocator;
const Data = @import("objects.zig").Data;

/// The longest message an app may send.
pub const max_message = 4096;
/// The most descriptors in one packet (the protocol's own limit).
const max_fds = 28;
/// The most objects one app may hold.
pub const max_objects = 1 << 18;
/// What may wait for a slow app.
const max_waiting = 1 << 20;
/// Ids from here up are the window program's own.
const server_start = 0xff000000;
const max_args = 12;
/// The most objects we make for one app.
const max_own = 1024;

pub const Object = struct {
    /// Null: the id is free.
    interface: ?*const wl.Interface = null,
    version: u32 = 0,
    data: Data = .none,
};

/// One checked request. Its strings are good until the next `next`.
pub const Request = struct {
    id: u32,
    interface: *const wl.Interface,
    opcode: u16,
    info: *const wl.Interface.Message,
    version: u32,
    data: Data,
    args: [max_args]wl.Arg = undefined,
    count: usize = 0,

    pub fn is(r: *const Request, comptime I: type) bool {
        return r.interface == &I.interface;
    }

    pub fn int(r: *const Request, i: usize) i32 {
        return r.args[i].int;
    }

    pub fn uint(r: *const Request, i: usize) u32 {
        return r.args[i].uint;
    }

    pub fn object(r: *const Request, i: usize) u32 {
        return r.args[i].object;
    }

    pub fn newId(r: *const Request, i: usize) u32 {
        return r.args[i].new_id;
    }

    pub fn string(r: *const Request, i: usize) []const u8 {
        return r.args[i].string orelse "";
    }

    /// The descriptor, now the caller's to close.
    pub fn takeFd(r: *Request, i: usize) sys.fd_t {
        defer r.args[i].fd = @fromBackingInt(-1);
        return @backingInt(r.args[i].fd);
    }

    /// Closes the descriptors nobody took.
    pub fn done(r: *Request) void {
        for (r.args[0..r.count]) |arg| if (arg == .fd and @backingInt(arg.fd) >= 0) sys.close(@backingInt(arg.fd));
        r.count = 0;
    }
};

/// The number of request `name` in `I`. A name that doesn't exist fails the build.
pub fn op(comptime I: type, comptime name: []const u8) u16 {
    return comptime for (I.interface.requests, 0..) |m, i| {
        if (std.mem.eql(u8, m.name, name)) break i;
    } else @compileError(I.name ++ " has no request " ++ name);
}

pub const Connection = struct {
    gpa: Allocator,
    fd: sys.fd_t,
    /// No more requests are taken: it broke a rule, or it hung up.
    ended: bool = false,
    /// Why, for the log.
    reason: []const u8 = "",
    reason_buf: [200]u8 = undefined,

    in: [2 * max_message]u8 align(4) = undefined,
    in_start: usize = 0,
    in_end: usize = 0,
    in_fds: [2 * max_fds]sys.fd_t = undefined,
    in_fd_count: usize = 0,

    out: std.ArrayList(u8) = .empty,
    out_fds: std.ArrayList(Outgoing) = .empty,

    /// By id. Slot 0 is never used.
    objects: std.ArrayList(Object) = .empty,
    /// The ones we made, from `server_start` on.
    own: std.ArrayList(Object) = .empty,

    /// A descriptor on its way, and where in `out` its message begins.
    const Outgoing = struct { fd: sys.fd_t, at: usize };

    /// Takes the descriptor, also when it fails.
    pub fn init(gpa: Allocator, fd: sys.fd_t) !Connection {
        errdefer sys.close(fd);
        try sys.setNonblocking(fd, true);
        var c: Connection = .{ .gpa = gpa, .fd = fd };
        try c.objects.appendSlice(gpa, &.{ .{}, .{ .interface = &p.wl_display.interface, .version = 1 } });
        return c;
    }

    pub fn deinit(c: *Connection) void {
        for (c.in_fds[0..c.in_fd_count]) |fd| sys.close(fd);
        for (c.out_fds.items) |o| sys.close(o.fd);
        c.out.deinit(c.gpa);
        c.out_fds.deinit(c.gpa);
        c.objects.deinit(c.gpa);
        c.own.deinit(c.gpa);
        sys.close(c.fd);
        c.* = undefined;
    }

    // ── objects ──────────────────────────────────────────────────────────────────────────────

    /// The object, or null for an id not in use. The pointer is good until an object is added.
    pub fn get(c: *Connection, id: u32) ?*Object {
        const list = if (id >= server_start) c.own.items else c.objects.items;
        const at = if (id >= server_start) id - server_start else id;
        if (id == 0 or at >= list.len) return null;
        const o = &list[at];
        return if (o.interface == null) null else o;
    }

    pub fn setData(c: *Connection, id: u32, data: Data) void {
        if (c.get(id)) |o| o.data = data;
    }

    /// Takes on the object an app made. False when the id breaks the rules; the app was told.
    pub fn adopt(c: *Connection, id: u32, interface: *const wl.Interface, version: u32) bool {
        const next_free = c.objects.items.len;
        if (id == 0 or id >= server_start or id > next_free or id >= max_objects or (id < next_free and c.objects.items[id].interface != null)) {
            c.fail(1, p.wl_display.Error.invalid_object, "new id {d} can't be used", .{id});
            return false;
        }
        const object: Object = .{ .interface = interface, .version = version };
        if (id == next_free) {
            c.objects.append(c.gpa, object) catch {
                c.outOfMemory();
                return false;
            };
        } else c.objects.items[id] = object;
        return true;
    }

    /// Makes an object from our side, to be announced to the app right away. Null: the app has too
    /// many it never gave back.
    pub fn create(c: *Connection, interface: *const wl.Interface, version: u32, data: Data) ?u32 {
        const at = for (c.own.items, 0..) |o, i| {
            if (o.interface == null) break i;
        } else at: {
            if (c.own.items.len == max_own) return null;
            c.own.append(c.gpa, .{}) catch return null;
            break :at c.own.items.len - 1;
        };
        c.own.items[at] = .{ .interface = interface, .version = version, .data = data };
        return server_start + @as(u32, @intCast(at));
    }

    /// The object is gone; its id may be used again.
    pub fn delete(c: *Connection, id: u32) void {
        const o = c.get(id) orelse return;
        o.* = .{};
        if (id >= server_start) return;
        c.send(p.wl_display, 1, .{ .delete_id = .{ .id = id } });
    }

    // ── ending ───────────────────────────────────────────────────────────────────────────────

    /// Tells the app which rule it broke, and ends the connection.
    pub fn fail(c: *Connection, id: u32, code: u32, comptime fmt: []const u8, args: anytype) void {
        if (c.ended) return;
        c.reason = std.fmt.bufPrint(&c.reason_buf, fmt, args) catch "broke a rule";
        c.send(p.wl_display, 1, .{ .@"error" = .{ .object_id = id, .code = code, .message = c.reason } });
        c.ended = true;
    }

    pub fn outOfMemory(c: *Connection) void {
        c.fail(1, p.wl_display.Error.no_memory, "out of memory", .{});
    }

    fn end(c: *Connection, reason: []const u8) void {
        if (c.ended) return;
        c.ended = true;
        c.reason = reason;
    }

    // ── sending ──────────────────────────────────────────────────────────────────────────────

    /// Queues an event. One that is newer than the app's version of the object is left out.
    pub fn send(c: *Connection, comptime I: type, id: u32, event: I.Event) void {
        switch (event) {
            inline else => |payload, tag| {
                const opcode: u16 = @backingInt(tag);
                const names = @typeInfo(@TypeOf(payload)).@"struct".field_names;
                const old = if (c.get(id)) |o| o.version < I.interface.events[opcode].since else id != 1;
                if (c.ended or old) {
                    inline for (names) |n| if (@TypeOf(@field(payload, n)) == wl.Fd) sys.close(@backingInt(@field(payload, n)));
                    return;
                }
                const at = c.out.items.len;
                c.write(I, id, opcode, payload) catch {
                    c.out.items.len = at;
                    c.end("out of memory");
                    return;
                };
                const size = c.out.items.len - at;
                std.debug.assert(size <= max_message);
                std.mem.writeInt(u32, c.out.items[at + 4 ..][0..4], @as(u32, @intCast(size)) << 16 | opcode, .little);
                if (c.out.items.len > max_waiting) c.end("doesn't read its messages");
            },
        }
    }

    fn write(c: *Connection, comptime I: type, id: u32, opcode: u16, payload: anytype) Allocator.Error!void {
        const at = c.out.items.len;
        const info = @typeInfo(@TypeOf(payload)).@"struct";
        try c.out_fds.ensureUnusedCapacity(c.gpa, I.interface.events[opcode].fds);
        try c.word(id);
        try c.word(0);
        inline for (info.field_names, info.field_types) |name, T| {
            const value = @field(payload, name);
            switch (T) {
                u32 => try c.word(value),
                i32 => try c.word(@bitCast(value)),
                wl.Fixed => try c.word(@bitCast(@backingInt(value))),
                []const u8 => try c.bytes(value, true),
                wl.Array => try c.bytes(value.bytes, false),
                wl.Fd => {},
                else => @compileError("no wire type for " ++ @typeName(T)),
            }
        }
        // Last, when nothing can fail any more: from here the connection owns them.
        inline for (info.field_names, info.field_types) |name, T| {
            if (T == wl.Fd) c.out_fds.appendAssumeCapacity(.{ .fd = @backingInt(@field(payload, name)), .at = at });
        }
    }

    fn word(c: *Connection, value: u32) Allocator.Error!void {
        var four: [4]u8 = undefined;
        std.mem.writeInt(u32, &four, value, .little);
        try c.out.appendSlice(c.gpa, &four);
    }

    fn bytes(c: *Connection, data: []const u8, nul: bool) Allocator.Error!void {
        const len = data.len + @intFromBool(nul);
        try c.word(@intCast(len));
        try c.out.appendSlice(c.gpa, data);
        try c.out.appendNTimes(c.gpa, 0, std.mem.alignForward(usize, len, 4) - data.len);
    }

    /// Whether something still waits to be sent.
    pub fn waiting(c: *const Connection) bool {
        return c.out.items.len > 0;
    }

    /// Sends what the socket takes, without waiting.
    pub fn flush(c: *Connection) void {
        while (c.out.items.len > 0) {
            // A packet carries at most 28 descriptors: stop before the message of the next one.
            const fds: usize = @min(c.out_fds.items.len, max_fds);
            const len = if (c.out_fds.items.len > max_fds) c.out_fds.items[max_fds].at else c.out.items.len;
            var iov = [_]std.posix.iovec_const{.{ .base = c.out.items.ptr, .len = len }};
            var control: [cmsgSpace(max_fds)]u8 align(@alignOf(linux.cmsghdr)) = @splat(0);
            var msg: linux.msghdr_const = .{ .name = null, .namelen = 0, .iov = &iov, .iovlen = 1, .control = null, .controllen = 0, .flags = 0 };
            if (fds > 0) {
                const header: linux.cmsghdr = .{ .len = @sizeOf(linux.cmsghdr) + fds * 4, .level = linux.SOL.SOCKET, .type = linux.SCM.RIGHTS };
                @memcpy(control[0..@sizeOf(linux.cmsghdr)], std.mem.asBytes(&header));
                for (c.out_fds.items[0..fds], 0..) |o, i| std.mem.writeInt(i32, control[@sizeOf(linux.cmsghdr) + i * 4 ..][0..4], o.fd, .little);
                msg.control = &control;
                msg.controllen = cmsgSpace(fds);
            }
            const sent = sys.check(linux.sendmsg(c.fd, &msg, linux.MSG.NOSIGNAL | linux.MSG.DONTWAIT)) catch |err| switch (err) {
                error.Interrupted => continue,
                error.WouldBlock => return,
                else => {
                    c.end("hung up");
                    // Nobody will read it.
                    c.out.clearRetainingCapacity();
                    return;
                },
            };
            // Descriptors go with the first byte.
            for (c.out_fds.items[0..fds]) |o| sys.close(o.fd);
            c.out_fds.replaceRangeAssumeCapacity(0, fds, &.{});
            for (c.out_fds.items) |*o| o.at -= sent;
            c.out.replaceRangeAssumeCapacity(0, sent, &.{});
        }
    }

    // ── receiving ────────────────────────────────────────────────────────────────────────────

    /// Reads the socket once. False when nothing was there.
    pub fn fill(c: *Connection) bool {
        if (c.ended) return false;
        std.mem.copyForwards(u8, c.in[0 .. c.in_end - c.in_start], c.in[c.in_start..c.in_end]);
        c.in_end -= c.in_start;
        c.in_start = 0;
        std.debug.assert(c.in_end < c.in.len); // `next` was called until null, so at most one part of a message is left.
        var iov = [_]std.posix.iovec{.{ .base = c.in[c.in_end..].ptr, .len = c.in.len - c.in_end }};
        var control: [cmsgSpace(max_fds)]u8 align(@alignOf(linux.cmsghdr)) = undefined;
        var msg: linux.msghdr = .{ .name = null, .namelen = 0, .iov = &iov, .iovlen = 1, .control = &control, .controllen = control.len, .flags = 0 };
        const got = while (true) {
            break sys.check(linux.recvmsg(c.fd, &msg, linux.MSG.DONTWAIT | linux.MSG.CMSG_CLOEXEC)) catch |err| switch (err) {
                error.Interrupted => continue,
                error.WouldBlock => return false,
                else => {
                    c.end("hung up");
                    return false;
                },
            };
        };
        if (got == 0) {
            c.end("closed");
            return false;
        }
        c.in_end += got;
        var lost = msg.flags & linux.MSG.CTRUNC != 0;
        const head = @sizeOf(linux.cmsghdr);
        var at: usize = 0;
        while (msg.controllen -| at >= head) {
            const header = std.mem.bytesToValue(linux.cmsghdr, control[at..][0..head]);
            if (header.len < head or header.len > msg.controllen - at) break;
            if (header.level == linux.SOL.SOCKET and header.type == linux.SCM.RIGHTS) {
                var i = at + head;
                while (i + 4 <= at + header.len) : (i += 4) {
                    const fd = std.mem.readInt(i32, control[i..][0..4], .little);
                    if (c.in_fd_count < c.in_fds.len) {
                        c.in_fds[c.in_fd_count] = fd;
                        c.in_fd_count += 1;
                    } else {
                        sys.close(fd);
                        lost = true;
                    }
                }
            }
            at += std.mem.alignForward(usize, header.len, @sizeOf(usize));
        }
        if (lost) c.fail(1, p.wl_display.Error.implementation, "too many descriptors at once", .{});
        return !c.ended;
    }

    /// The next whole request already read, or null. Objects it makes are taken on. Call
    /// `Request.done` after it.
    pub fn next(c: *Connection) ?Request {
        const E = p.wl_display.Error;
        if (c.ended) return null;
        const have = c.in[c.in_start..c.in_end];
        if (have.len < 8) return null;
        const id = std.mem.readInt(u32, have[0..4], .little);
        const second = std.mem.readInt(u32, have[4..8], .little);
        const size = second >> 16;
        const opcode: u16 = @truncate(second);
        if (size < 8 or size % 4 != 0 or size > max_message) {
            c.fail(1, E.invalid_method, "a message of {d} bytes", .{size});
            return null;
        }
        if (have.len < size) return null;
        const o = c.get(id) orelse {
            c.fail(1, E.invalid_object, "there is no object {d}", .{id});
            return null;
        };
        const interface = o.interface.?;
        if (opcode >= interface.requests.len or interface.requests[opcode].since > o.version) {
            c.fail(id, E.invalid_method, "{s}#{d} version {d} has no request {d}", .{ interface.name, id, o.version, opcode });
            return null;
        }
        const info = &interface.requests[opcode];
        var r: Request = .{ .id = id, .interface = interface, .opcode = opcode, .info = info, .version = o.version, .data = o.data };
        c.in_start += size;
        c.read(&r, have[8..size]) catch {
            r.done();
            c.fail(id, E.invalid_method, "{s}#{d}.{s}: bad arguments", .{ interface.name, id, info.name });
            return null;
        };
        // Last, once the whole message is known to be good.
        var walk = info.walk(have[8..size]);
        while (walk.next() catch unreachable) |item| {
            const kind = item.interface orelse continue;
            if (item.kind == .new_id and !c.adopt(item.value.new_id, kind, r.version)) {
                r.done();
                return null;
            }
        }
        return r;
    }

    fn read(c: *Connection, r: *Request, body: []const u8) error{BadMessage}!void {
        var walk = r.info.walk(body);
        while (try walk.next()) |item| {
            if (r.count == max_args) return error.BadMessage;
            var value = item.value;
            switch (value) {
                .object => |object| if (object == 0) {
                    if (!item.nullable) return error.BadMessage;
                } else {
                    const o = c.get(object) orelse return error.BadMessage;
                    if (item.interface) |want| if (o.interface != want) return error.BadMessage;
                },
                .string => |s| if (s) |text| {
                    if (std.mem.findScalar(u8, text, 0) != null) return error.BadMessage;
                } else if (!item.nullable) return error.BadMessage,
                .fd => {
                    if (c.in_fd_count == 0) return error.BadMessage;
                    value = .{ .fd = @fromBackingInt(c.in_fds[0]) };
                    c.in_fd_count -= 1;
                    std.mem.copyForwards(sys.fd_t, c.in_fds[0..c.in_fd_count], c.in_fds[1 .. c.in_fd_count + 1]);
                },
                else => {},
            }
            r.args[r.count] = value;
            r.count += 1;
        }
        if (!walk.done()) return error.BadMessage;
    }
};

fn cmsgSpace(fds: usize) usize {
    return @sizeOf(linux.cmsghdr) + std.mem.alignForward(usize, fds * 4, @sizeOf(usize));
}
