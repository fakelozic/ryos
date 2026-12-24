//! What the kernel knows of the connection: which way the internet is, for how long, how much goes
//! through it, and how quickly it answers. Whatever set it up, this is where it shows.

const std = @import("std");
const zui = @import("zui");
const Name = @import("app.zig").Name;
const sys = zui.os.sys;
const linux = std.os.linux;

pub const steps = 60;
const second = std.time.ns_per_s;

pub const Way = enum { none, wired, wifi, other };

pub const Link = struct {
    way: Way = .none,
    /// The kernel's name: "enp5s0".
    name: Name = .{},
    index: u32 = 0,
    /// In Mbit/s. 0: it doesn't say.
    speed: u32 = 0,
    /// This PC's address there, the router's, and when the first was given: on the clock that only goes on.
    here: Name = .{},
    router: Name = .{},
    since: ?u64 = null,

    fn same(a: *const Link, b: *const Link) bool {
        return a.way == b.way and a.index == b.index and a.speed == b.speed and a.since == b.since and std.mem.eql(u8, a.here.slice(), b.here.slice()) and std.mem.eql(u8, a.router.slice(), b.router.slice());
    }
};

pub const Net = struct {
    link: Link = .{},
    /// Bytes in and out, since the PC started.
    total: [2]u64 = .{ 0, 0 },
    /// Bytes a second.
    rate: [2]f64 = .{ 0, 0 },
    /// What came in, the newest last.
    history: [steps]f32 = @splat(0),
    /// 1: the history is of what goes out. Only while that is tested.
    shows: u1 = 0,
    at: u64 = 0,

    /// Looks again at which way it goes. True: that is different now.
    pub fn look(n: *Net) bool {
        const now = find();
        if (n.link.same(&now)) return false;
        if (now.index != n.link.index) {
            n.at = 0;
            n.rate = .{ 0, 0 };
            n.history = @splat(0);
        }
        n.link = now;
        return true;
    }

    /// Some time went by.
    pub fn count(n: *Net, now: u64) void {
        if (n.link.way == .none) return;
        const name = n.link.name.slice();
        n.counted(.{ number(name, "statistics/rx_bytes") orelse return, number(name, "statistics/tx_bytes") orelse return }, now);
    }
    fn counted(n: *Net, total: [2]u64, now: u64) void {
        const went = @as(f64, @floatFromInt(now -| n.at)) / second;
        if (n.at != 0) {
            if (went < 0.02) return;
            for (&n.rate, total, n.total) |*r, new, old| r.* = @as(f64, @floatFromInt(new -| old)) / went;
            std.mem.copyForwards(f32, n.history[0 .. steps - 1], n.history[1..]);
            n.history[steps - 1] = @floatCast(n.rate[n.shows]);
        }
        n.total = total;
        n.at = now;
    }
};

fn number(name: []const u8, what: []const u8) ?u64 {
    var buf: [400]u8 = undefined;
    return @import("stats.zig").number(std.fmt.bufPrintSentinel(&buf, "/sys/class/net/{s}/{s}", .{ name, what }, 0) catch return null);
}
fn there(name: []const u8, what: []const u8) bool {
    var buf: [400]u8 = undefined;
    _ = sys.stat(std.fmt.bufPrintSentinel(&buf, "/sys/class/net/{s}/{s}", .{ name, what }, 0) catch return false, true) catch return false;
    return true;
}

fn find() Link {
    var buf: [16 << 10]u8 = undefined;
    var l: Link = .{};
    if (slurp(&buf, "/proc/net/route")) |text| route4(text, &l);
    if (l.name.len == 0) if (slurp(&buf, "/proc/net/ipv6_route")) |text| route6(text, &l);
    const name = l.name.slice();
    if (name.len == 0) return .{};
    l.way = if (there(name, "wireless")) .wifi else if (there(name, "device")) .wired else .other;
    l.index = @intCast(number(name, "ifindex") orelse 0);
    if (l.way == .wired) l.speed = @intCast(@min(1_000_000, number(name, "speed") orelse 0));
    address(&l);
    return l;
}

fn slurp(buf: []u8, path: [*:0]const u8) ?[]const u8 {
    const fd = sys.open(path, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0) catch return null;
    defer sys.close(fd);
    var n: usize = 0;
    while (n < buf.len) {
        const got = sys.read(fd, buf[n..]) catch return null;
        if (got == 0) break;
        n += got;
    }
    return buf[0..n];
}

/// The way to everywhere, of those the one that counts first.
fn route4(text: []const u8, l: *Link) void {
    var best: u32 = std.math.maxInt(u32);
    var lines = std.mem.splitScalar(u8, text, '\n');
    _ = lines.next();
    while (lines.next()) |line| {
        var w = std.mem.tokenizeAny(u8, line, " \t");
        const name = w.next() orelse continue;
        const to = hex(w.next()) orelse continue;
        const router = hex(w.next()) orelse continue;
        const flags = hex(w.next()) orelse continue;
        _ = w.next();
        _ = w.next();
        const metric = std.fmt.parseInt(u32, w.next() orelse continue, 10) catch continue;
        const mask = hex(w.next()) orelse continue;
        // Up, to everywhere, and not one that turns everything away.
        if (to != 0 or mask != 0 or flags & 1 == 0 or flags & 0x200 != 0 or metric >= best) continue;
        best = metric;
        l.name = .of(name);
        l.router = .{};
        if (router != 0) l.router = text4(@bitCast(router));
    }
}
fn hex(w: ?[]const u8) ?u32 {
    return std.fmt.parseInt(u32, w orelse return null, 16) catch null;
}

fn route6(text: []const u8, l: *Link) void {
    var best: u32 = std.math.maxInt(u32);
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        var f: [10][]const u8 = undefined;
        var n: usize = 0;
        var w = std.mem.tokenizeAny(u8, line, " \t");
        while (w.next()) |x| : (n += 1) if (n < f.len) {
            f[n] = x;
        };
        if (n != f.len or f[4].len != 32) continue;
        const metric = hex(f[5]) orelse continue;
        const flags = hex(f[8]) orelse continue;
        if (!std.mem.allEqual(u8, f[0], '0') or !std.mem.eql(u8, f[1], "00") or flags & 1 == 0 or flags & 0x200 != 0 or metric >= best or std.mem.eql(u8, f[9], "lo")) continue;
        best = metric;
        l.name = .of(f[9]);
        var bytes: [16]u8 = undefined;
        l.router = if (std.fmt.hexToBytes(&bytes, f[4])) |_| text6(&bytes) else |_| .{};
    }
}

fn text4(b: [4]u8) Name {
    var buf: [16]u8 = undefined;
    return .of(std.fmt.bufPrint(&buf, "{d}.{d}.{d}.{d}", .{ b[0], b[1], b[2], b[3] }) catch unreachable);
}
/// The longest row of zeros is left out, as everybody writes it.
fn text6(b: *const [16]u8) Name {
    var parts: [8]u16 = undefined;
    for (&parts, 0..) |*p, i| p.* = std.mem.readInt(u16, b[2 * i ..][0..2], .big);
    var from: usize = 8;
    var long: usize = 1;
    var i: usize = 0;
    while (i < 8) : (i += 1) {
        const start = i;
        while (i < 8 and parts[i] == 0) i += 1;
        if (i - start > long) {
            from = start;
            long = i - start;
        }
    }
    var buf: [48]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    i = 0;
    while (i < 8) {
        if (i == from) {
            w.writeAll("::") catch unreachable;
            i += long;
            continue;
        }
        if (i > 0 and i != from + long) w.writeByte(':') catch unreachable;
        w.print("{x}", .{parts[i]}) catch unreachable;
        i += 1;
    }
    return .of(w.buffered());
}

// ── the kernel's own line ────────────────────────────────────────────────────────────────────

const Head = extern struct { len: u32, kind: u16, flags: u16, seq: u32 = 1, pid: u32 = 0 };
const AddressHead = extern struct { family: u8, prefix: u8 = 0, flags: u8 = 0, scope: u8 = 0, index: u32 = 0 };
const Address = extern struct { family: u16 = linux.AF.NETLINK, pad: u16 = 0, pid: u32 = 0, groups: u32 };
const new_address = 20;
const get_address = 22;
const dump = 0x301;

fn talk(groups: u32, wait: bool) !sys.fd_t {
    const fd: sys.fd_t = @intCast(try sys.check(linux.socket(linux.AF.NETLINK, linux.SOCK.RAW | linux.SOCK.CLOEXEC | if (wait) @as(u32, 0) else linux.SOCK.NONBLOCK, 0)));
    errdefer sys.close(fd);
    const at: Address = .{ .groups = groups };
    _ = try sys.check(linux.bind(fd, @ptrCast(&at), @sizeOf(Address)));
    return fd;
}

/// Hears when something about the connection changes: links, addresses and ways, old and new.
pub fn watch() !sys.fd_t {
    return talk(0x1 | 0x10 | 0x40 | 0x100 | 0x400, false);
}
/// Throws away what it said. That it said something is enough.
pub fn drain(fd: sys.fd_t) void {
    var buf: [8192]u8 = undefined;
    while ((sys.read(fd, &buf) catch return) > 0) {}
}

/// This PC's address on the link, and since when it has it.
fn address(l: *Link) void {
    const fd = talk(0, true) catch return;
    defer sys.close(fd);
    sys.setTimeout(fd, .read, second / 5) catch {};
    const Ask = extern struct { head: Head, body: AddressHead };
    const ask: Ask = .{ .head = .{ .len = @sizeOf(Ask), .kind = get_address, .flags = dump }, .body = .{ .family = 0 } };
    sys.writeAll(fd, std.mem.asBytes(&ask)) catch return;
    var best: u8 = 0;
    var buf: [16 << 10]u8 align(4) = undefined;
    while (true) {
        const n = sys.read(fd, &buf) catch return;
        if (n == 0) return;
        if (!addresses(buf[0..n], l, &best)) return;
    }
}

/// False: that was all.
fn addresses(all: []const u8, l: *Link, best: *u8) bool {
    var rest = all;
    while (rest.len >= @sizeOf(Head)) {
        const h = std.mem.bytesToValue(Head, rest[0..@sizeOf(Head)]);
        if (h.len < @sizeOf(Head) or h.len > rest.len) return false;
        const body = rest[@sizeOf(Head)..h.len];
        rest = rest[@min(rest.len, std.mem.alignForward(usize, h.len, 4))..];
        if (h.kind != new_address) return false;
        if (body.len < @sizeOf(AddressHead)) continue;
        const a = std.mem.bytesToValue(AddressHead, body[0..@sizeOf(AddressHead)]);
        // The short kind of address first, and none that is only good on this cable.
        const good: u8 = if (a.scope != 0 and a.scope != 254) 0 else if (a.family == linux.AF.INET) 2 else if (a.family == linux.AF.INET6 and a.scope == 0) 1 else 0;
        if (a.index != l.index or good <= best.*) continue;
        best.* = good;
        var q = body[@sizeOf(AddressHead)..];
        while (q.len >= 4) {
            const len = std.mem.readInt(u16, q[0..2], .little);
            const kind = std.mem.readInt(u16, q[2..4], .little);
            if (len < 4 or len > q.len) break;
            const v = q[4..len];
            if (v.len == 4 and (kind == 2 or (kind == 1 and l.here.len == 0))) l.here = text4(v[0..4].*);
            if (v.len == 16 and a.family == linux.AF.INET6 and kind == 1) l.here = text6(v[0..16]);
            // When it was given, in hundredths of a second since the start.
            if (kind == 6 and v.len == 16) l.since = @as(u64, std.mem.readInt(u32, v[8..12], .little)) * (second / 100);
            q = q[@min(q.len, std.mem.alignForward(usize, len, 4))..];
        }
    }
    return true;
}

// ── how quickly it answers ───────────────────────────────────────────────────────────────────

/// A small question to a server on the internet, once a second while somebody looks.
pub const Ping = struct {
    fd: sys.fd_t = -1,
    sent: [30]struct { seq: u16 = 0, at: u64 = 0, took: ?u64 = null } = @splat(.{}),
    count: u16 = 0,

    pub fn open(p: *Ping, to: [4]u8) void {
        p.close();
        const fd: sys.fd_t = @intCast(sys.check(linux.socket(linux.AF.INET, linux.SOCK.DGRAM | linux.SOCK.CLOEXEC | linux.SOCK.NONBLOCK, linux.IPPROTO.ICMP)) catch return);
        const at: linux.sockaddr.in = .{ .port = 0, .addr = @bitCast(to) };
        if (sys.check(linux.connect(fd, @ptrCast(&at), @sizeOf(linux.sockaddr.in)))) |_| {
            p.fd = fd;
        } else |_| sys.close(fd);
    }
    pub fn close(p: *Ping) void {
        if (p.fd >= 0) sys.close(p.fd);
        p.* = .{};
    }

    pub fn ask(p: *Ping, now: u64) void {
        if (p.fd < 0) return;
        p.count +%= 1;
        // The kernel fills in the sum and who asks.
        var m: [16]u8 = @splat(0);
        m[0] = 8;
        std.mem.writeInt(u16, m[6..8], p.count, .big);
        p.sent[p.count % p.sent.len] = .{ .seq = p.count, .at = now };
        sys.writeAll(p.fd, &m) catch {};
    }
    /// Those without an answer don't count as lost.
    pub fn forgive(p: *Ping) void {
        for (&p.sent) |*s| if (s.took == null) {
            s.at = 0;
        };
    }
    pub fn hear(p: *Ping, now: u64) void {
        if (p.fd < 0) return;
        var m: [64]u8 = undefined;
        while (true) {
            const n = sys.read(p.fd, &m) catch return;
            if (n < 8 or m[0] != 0) continue;
            const seq = std.mem.readInt(u16, m[6..8], .big);
            const s = &p.sent[seq % p.sent.len];
            if (s.seq == seq and s.took == null and s.at != 0) s.took = now -| s.at;
        }
    }
    /// Of the newest answer, in thousandths of a second.
    pub fn answer(p: *const Ping) ?f32 {
        var i: u16 = 0;
        while (i < p.sent.len and i < p.count) : (i += 1) {
            if (p.sent[(p.count - i) % p.sent.len].took) |took| return @as(f32, @floatFromInt(took)) / std.time.ns_per_ms;
        }
        return null;
    }
    /// The part that never came back. What is younger than two seconds still may.
    pub fn lost(p: *const Ping, now: u64) ?f32 {
        var all: f32 = 0;
        var gone: f32 = 0;
        for (p.sent) |s| if (s.at != 0 and (s.took != null or now -| s.at > 2 * second)) {
            all += 1;
            if (s.took == null) gone += 1;
        };
        return if (all == 0) null else gone / all;
    }
};

const t = std.testing;

test "the way to everywhere" {
    var l: Link = .{};
    route4(
        \\Iface Destination Gateway  Flags RefCnt Use Metric Mask  MTU Window IRTT
        \\wlan0 00000000 0100A8C0 0003 0 0 600 00000000 0 0 0
        \\enp5s0 00000000 0101A8C0 0003 0 0 100 00000000 0 0 0
        \\enp5s0 0001A8C0 00000000 0001 0 0 100 00FFFFFF 0 0 0
        \\tun0 00000000 00000000 0201 0 0 0 00000000 0 0 0
        \\x junk
        \\
    , &l);
    try t.expectEqualStrings("enp5s0", l.name.slice());
    try t.expectEqualStrings("192.168.1.1", l.router.slice());
    l = .{};
    route4("Iface\nwlan0 00000000 00000000 0000 0 0 600 00000000 0 0 0\n", &l);
    try t.expectEqual(0, l.name.len);
    route6(
        \\00000000000000000000000000000000 00 00000000000000000000000000000000 00 00000000000000000000000000000000 ffffffff 00000001 00000000 00200200       lo
        \\00000000000000000000000000000000 00 00000000000000000000000000000000 00 fe800000000000000000000000000001 00000400 00000001 00000000 00450003     eth0
        \\
    , &l);
    try t.expectEqualStrings("eth0", l.name.slice());
    try t.expectEqualStrings("fe80::1", l.router.slice());
}

test "long addresses, as people write them" {
    for ([_]struct { [8]u16, []const u8 }{
        .{ .{ 0x2001, 0xdb8, 0, 0, 0, 0, 0, 1 }, "2001:db8::1" },
        .{ .{ 0, 0, 0, 0, 0, 0, 0, 0 }, "::" },
        .{ .{ 0, 0, 0, 0, 0, 0, 0, 1 }, "::1" },
        .{ .{ 0x2001, 0, 0, 0, 0, 0, 0, 0 }, "2001::" },
        .{ .{ 1, 0, 2, 0, 0, 3, 4, 5 }, "1:0:2::3:4:5" },
        .{ .{ 1, 2, 3, 4, 5, 6, 7, 0 }, "1:2:3:4:5:6:7:0" },
    }) |c| {
        var b: [16]u8 = undefined;
        for (c[0], 0..) |p, i| std.mem.writeInt(u16, b[2 * i ..][0..2], p, .big);
        try t.expectEqualStrings(c[1], text6(&b).slice());
    }
}

test "how much goes through" {
    var n: Net = .{};
    n.counted(.{ 1000, 500 }, 10 * second);
    try t.expect(n.rate[0] == 0 and n.history[steps - 1] == 0);
    n.counted(.{ 3000, 600 }, 12 * second);
    try t.expect(n.rate[0] == 1000 and n.rate[1] == 50 and n.history[steps - 1] == 1000);
    // Counted from the start again: not a flood.
    n.counted(.{ 10, 700 }, 13 * second);
    try t.expect(n.rate[0] == 0 and n.rate[1] == 100);
}

test "the kernel answers: the address every PC has, and itself" {
    var l: Link = .{ .index = 1 };
    address(&l);
    try t.expect(l.here.len == 0 or std.mem.eql(u8, l.here.slice(), "127.0.0.1"));
    var p: Ping = .{};
    p.open(.{ 127, 0, 0, 1 });
    // Some boxes don't let anybody ask.
    if (p.fd < 0) return error.SkipZigTest;
    defer p.close();
    for (0..40) |_| {
        p.ask(sys.monoNs());
        sys.sleepNs(std.time.ns_per_ms);
        p.hear(sys.monoNs());
    }
    try t.expect(p.answer().? < 100);
    try t.expectEqual(0, p.lost(sys.monoNs()).?);
    p.sent[3].took = null;
    p.sent[3].at = 1;
    try t.expect(p.lost(sys.monoNs()).? > 0);
}
