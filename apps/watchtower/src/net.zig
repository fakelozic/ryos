//! Who uses the internet. Linux counts what each TCP connection has moved, and tells anyone who
//! asks (sock_diag); whose connection it is stands in /proc/PID/fd. For UDP (QUIC: some video and
//! calls) it counts nothing: `Sockets.talkers` says who has such a socket open.

const std = @import("std");
const zui = @import("zui");
const facts = @import("facts.zig");
const tidy = @import("tidy.zig").tidy;
const sys = zui.os.sys;
const linux = std.os.linux;

pub const Use = struct { pid: u32, down: u64 = 0, up: u64 = 0 };

pub const Sockets = struct {
    gpa: std.mem.Allocator,
    fd: sys.fd_t = -1,
    known: std.AutoHashMapUnmanaged(u32, Socket) = .empty,
    round: u32 = 0,
    /// The look before this one worked: what is new now began since.
    warm: bool = false,
    /// Folders looked through so far, for the tests and measuring.
    scans: u32 = 0,

    const Socket = struct { pid: u32 = 0, looked: bool = false, down: u64 = 0, up: u64 = 0, round: u32 };

    pub fn deinit(s: *Sockets) void {
        s.known.deinit(s.gpa);
        if (s.fd >= 0) sys.close(s.fd);
    }

    /// What each process moved since the last call, over the internet or the network at home. Null
    /// when Linux doesn't say.
    pub fn step(s: *Sockets, pids: []const u32, a: std.mem.Allocator) error{OutOfMemory}!?[]Use {
        if (s.fd < 0) s.fd = @intCast(sys.check(linux.socket(linux.AF.NETLINK, linux.SOCK.RAW | linux.SOCK.CLOEXEC, 4)) catch return null);
        s.round +%= 1;
        var moved: std.ArrayList(struct { inode: u32, down: u64, up: u64 }) = .empty;
        var strangers = false;
        for ([_]u8{ linux.AF.INET, linux.AF.INET6 }) |family| {
            ask(s.fd, family) catch return s.fail();
            var buf: [32 << 10]u8 align(4) = undefined;
            reading: while (true) {
                const n = sys.read(s.fd, &buf) catch return s.fail();
                var at: usize = 0;
                while (at + 16 <= n) {
                    const len = std.mem.readInt(u32, buf[at..][0..4], .little);
                    const kind = std.mem.readInt(u16, buf[at + 4 ..][0..2], .little);
                    if (len < 16 or at + len > n) return s.fail();
                    if (kind == 3) break :reading; // the end
                    if (kind == 2) return s.fail();
                    const one = parse(buf[at + 16 .. at + len]);
                    at += std.mem.alignForward(usize, len, 4);
                    const c = one orelse continue;
                    const got = try s.known.getOrPut(s.gpa, c.inode);
                    const k = got.value_ptr;
                    if (!got.found_existing) {
                        k.* = .{ .round = s.round };
                        // What was open before Watchtower was has its past left out.
                        if (!s.warm) {
                            k.down = c.down;
                            k.up = c.up;
                        }
                    }
                    if (!k.looked) strangers = true;
                    k.round = s.round;
                    if (c.down > k.down or c.up > k.up) try moved.append(a, .{ .inode = c.inode, .down = c.down -| k.down, .up = c.up -| k.up });
                    k.down = c.down;
                    k.up = c.up;
                }
            }
        }
        s.warm = true;
        if (strangers) try s.owners(pids);
        var gone: std.ArrayList(u32) = .empty;
        var it = s.known.iterator();
        while (it.next()) |e| if (e.value_ptr.round != s.round) try gone.append(a, e.key_ptr.*);
        var out: std.ArrayList(Use) = .empty;
        for (moved.items) |m| {
            const pid = (s.known.get(m.inode) orelse continue).pid;
            if (pid == 0) continue;
            const u = for (out.items) |*u| {
                if (u.pid == pid) break u;
            } else blk: {
                try out.append(a, .{ .pid = pid });
                break :blk &out.items[out.items.len - 1];
            };
            u.down +|= m.down;
            u.up +|= m.up;
        }
        for (gone.items) |i| _ = s.known.remove(i);
        tidy(&s.known, std.hash_map.AutoContext(u32){});
        return out.items;
    }

    fn fail(s: *Sockets) ?[]Use {
        s.warm = false;
        sys.close(s.fd);
        s.fd = -1;
        return null;
    }

    /// Finds whose the new ones are. Those of other people's processes stay nobody's.
    fn owners(s: *Sockets, pids: []const u32) error{OutOfMemory}!void {
        for (pids) |pid| {
            var path: [48]u8 = undefined;
            var dir = facts.Folder.at(std.fmt.bufPrint(&path, "/proc/{d}/fd", .{pid}) catch unreachable) orelse continue;
            defer dir.close();
            s.scans += 1;
            while (dir.next()) |name| {
                const inode = socketOf(dir.fd, @ptrCast(name.ptr)) orelse continue;
                if (s.known.getPtr(inode)) |k| {
                    // One given on by a parent is used by the child, which came later.
                    k.pid = pid;
                }
            }
        }
        var it = s.known.valueIterator();
        while (it.next()) |k| k.looked = true;
    }

    /// The processes of `pids` with an open UDP socket to somewhere else.
    pub fn talkers(s: *Sockets, pids: []const u32, a: std.mem.Allocator) error{OutOfMemory}![]u32 {
        _ = s;
        var inodes: std.AutoHashMapUnmanaged(u32, void) = .empty;
        const buf = try a.alloc(u8, 64 << 10);
        for ([_][]const u8{ "udp", "udp6" }) |file| {
            const t = facts.slurp(buf, "/proc/net/{s}", .{file}) orelse continue;
            var lines = std.mem.splitScalar(u8, t, '\n');
            _ = lines.next();
            while (lines.next()) |l| if (udpOf(l)) |inode| try inodes.put(a, inode, {});
        }
        var out: std.ArrayList(u32) = .empty;
        if (inodes.count() == 0) return out.items;
        for (pids) |pid| {
            var path: [48]u8 = undefined;
            var dir = facts.Folder.at(std.fmt.bufPrint(&path, "/proc/{d}/fd", .{pid}) catch unreachable) orelse continue;
            defer dir.close();
            while (dir.next()) |name| {
                const inode = socketOf(dir.fd, @ptrCast(name.ptr)) orelse continue;
                if (!inodes.contains(inode)) continue;
                try out.append(a, pid);
                break;
            }
        }
        return out.items;
    }
};

/// A line of /proc/net/udp: its inode, if it talks to somewhere else from a port of its own.
fn udpOf(l: []const u8) ?u32 {
    var w = std.mem.tokenizeScalar(u8, l, ' ');
    _ = w.next();
    const from = w.next() orelse return null;
    const to = w.next() orelse return null;
    for (0..6) |_| _ = w.next();
    const inode = std.fmt.parseInt(u32, w.next() orelse return null, 10) catch return null;
    _, const port_hex = std.mem.cutScalar(u8, from, ':') orelse return null;
    const port = std.fmt.parseInt(u32, port_hex, 16) catch return null;
    const there, _ = std.mem.cutScalar(u8, to, ':') orelse return null;
    // 127.0.0.1, and ::1, in this file's byte order.
    if (std.mem.endsWith(u8, there, "7F") and there.len == 8 or std.mem.eql(u8, there, "00000000000000000000000001000000")) return null;
    // Those waiting for a neighbour's call have a port everybody knows.
    return if (port >= 32768 and inode != 0) inode else null;
}

fn socketOf(dir: sys.fd_t, name: [*:0]const u8) ?u32 {
    var buf: [64]u8 = undefined;
    const n = sys.check(linux.readlinkat(dir, name, &buf, buf.len)) catch return null;
    const rest = std.mem.cutPrefix(u8, buf[0..n], "socket:[") orelse return null;
    return std.fmt.parseInt(u32, rest[0..rest.len -| 1], 10) catch null;
}

/// Asks for every TCP connection of a family, with its `tcp_info`.
fn ask(fd: sys.fd_t, family: u8) sys.Error!void {
    var m: [72]u8 align(4) = @splat(0);
    std.mem.writeInt(u32, m[0..4], m.len, .little);
    std.mem.writeInt(u16, m[4..6], 20, .little); // SOCK_DIAG_BY_FAMILY
    std.mem.writeInt(u16, m[6..8], 0x301, .little); // a request, all of them
    m[16] = family;
    m[17] = linux.IPPROTO.TCP;
    m[18] = 1 << 1; // INET_DIAG_INFO
    // Every state but waiting for calls (10) and the ones already over (6, 7).
    std.mem.writeInt(u32, m[20..24], 0xfff & ~@as(u32, 1 << 10 | 1 << 6 | 1 << 7), .little);
    try sys.writeAll(fd, &m);
}

const Connection = struct { inode: u32, down: u64, up: u64 };

/// One answer: an inet_diag_msg, then its attributes.
fn parse(m: []const u8) ?Connection {
    if (m.len < 72) return null;
    const family = m[0];
    // idiag_dst is 24 bytes in: the ports, then the address here.
    const there = m[24..40];
    if (family == linux.AF.INET and there[0] == 127) return null;
    if (family == linux.AF.INET6) {
        if (std.mem.allEqual(u8, there[0..15], 0) and there[15] == 1) return null;
        if (std.mem.allEqual(u8, there[0..10], 0) and there[10] == 0xff and there[12] == 127) return null;
    }
    var c: Connection = .{ .inode = std.mem.readInt(u32, m[68..72], .little), .down = 0, .up = 0 };
    if (c.inode == 0) return null;
    var at: usize = 72;
    while (at + 4 <= m.len) {
        const len = std.mem.readInt(u16, m[at..][0..2], .little);
        const kind = std.mem.readInt(u16, m[at + 2 ..][0..2], .little);
        if (len < 4 or at + len > m.len) return null;
        const v = m[at + 4 .. at + len];
        if (kind == 2 and v.len >= 136) {
            c.up = std.mem.readInt(u64, v[120..128], .little);
            c.down = std.mem.readInt(u64, v[128..136], .little);
        }
        at += std.mem.alignForward(usize, len, 4);
    }
    return c;
}

const testing = std.testing;

test "UDP lines: only what talks to elsewhere from a port of its own" {
    const l = "  123: 0A00A8C0:C350 08080808:01BB 01 00000000:00000000 00:00000000 00000000  1000        0 987654 2 0000000000000000 0";
    try testing.expectEqual(@as(?u32, 987654), udpOf(l));
    try testing.expectEqual(@as(?u32, null), udpOf("  1: 00000000:14E9 00000000:0000 07 00000000:00000000 00:00000000 00000000  70        0 4321 2 0 0"));
    try testing.expectEqual(@as(?u32, null), udpOf("  1: 0100007F:C350 0100007F:0035 01 00000000:00000000 00:00000000 00000000  1000        0 4321 2 0 0"));
    try testing.expectEqual(@as(?u32, null), udpOf(""));
}

test "a connection to this PC itself isn't the internet" {
    var m: [72 + 4 + 136]u8 = @splat(0);
    m[0] = linux.AF.INET;
    m[24..28].* = .{ 192, 0, 2, 7 };
    std.mem.writeInt(u32, m[68..72], 55, .little);
    std.mem.writeInt(u16, m[72..74], 140, .little);
    std.mem.writeInt(u16, m[74..76], 2, .little);
    std.mem.writeInt(u64, m[76 + 120 ..][0..8], 700, .little);
    std.mem.writeInt(u64, m[76 + 128 ..][0..8], 9000, .little);
    try testing.expectEqual(Connection{ .inode = 55, .down = 9000, .up = 700 }, parse(&m).?);
    m[24] = 127;
    try testing.expectEqual(@as(?Connection, null), parse(&m));
}

test "connections that are gone leave the table as quick as it was" {
    var s: Sockets = .{ .gpa = testing.allocator };
    defer s.deinit();
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    // Made up, and gone at the next look.
    for (0..5000) |i| try s.known.put(testing.allocator, @intCast(4_000_000_000 + i), .{ .round = 0 });
    if (try s.step(&.{}, arena.allocator()) == null) return error.SkipZigTest;
    try testing.expect(s.known.count() < 5000);
    try testing.expect(@import("tidy.zig").marks(&s.known) <= s.known.capacity() / 4);
}
