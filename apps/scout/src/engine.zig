//! The other half of Search, `scout-engine`: a program of its own (../engine). It is started
//! twice: once to answer questions while the window is open, and once to read the folders again,
//! which ends by itself. Both ends of what is said are in ../engine/serve.zig.

const std = @import("std");
const zui = @import("zui");
const sys = zui.os.sys;
const spawn = zui.os.spawn;
const linux = std.os.linux;

/// As many rows as are asked for.
pub const most = 40;
/// No answer is near this long; one that says so is broken.
const longest = 1 << 20;

/// A `thing` is inside an app, as a switch in Settings. What was `copied` doesn't come from the engine (copies.zig).
pub const Kind = enum(u8) { app = 0, folder = 1, file = 2, thing = 3, copied = 4 };

pub const Row = struct {
    kind: Kind,
    /// When it was last changed, seconds since 1970.
    time: i64 = 0,
    size: u64 = 0,
    path: []const u8,
    title: []const u8,
    /// An app's icon, by name or path.
    icon: []const u8 = "",
    /// Where in its app a thing is.
    place: []const u8 = "",
};

pub const Answer = struct {
    arena: std.heap.ArenaAllocator,
    id: u32 = 0,
    micros: u32 = 0,
    rows: []const Row = &.{},

    pub fn deinit(a: *Answer) void {
        a.arena.deinit();
    }
};

/// Reads an answer; what it says is kept in its own memory.
pub fn parse(gpa: std.mem.Allocator, given: []const u8) error{ Broken, OutOfMemory }!Answer {
    var a: Answer = .{ .arena = .init(gpa) };
    errdefer a.deinit();
    const arena = a.arena.allocator();
    const bytes = try arena.dupe(u8, given);
    var r: Reader = .{ .b = bytes };
    if ((try r.take(1))[0] != 'A') return error.Broken;
    a.id = try r.int(u32);
    a.micros = try r.int(u32);
    const n = try r.int(u16);
    if (n > 1000) return error.Broken;
    const rows = try arena.alloc(Row, n);
    for (rows) |*row| {
        const kind = std.enums.fromInt(Kind, try r.int(u8)) orelse return error.Broken;
        row.* = .{ .kind = kind, .time = try r.int(i64), .size = try r.int(u64), .path = try r.text(), .title = try r.text(), .icon = try r.text(), .place = try r.text() };
        if (kind == .copied) return error.Broken;
        if (row.path.len == 0 or row.path[0] != '/' or std.mem.findScalar(u8, row.path, 0) != null) return error.Broken;
    }
    if (r.b.len != 0) return error.Broken;
    a.rows = rows;
    return a;
}

const Reader = struct {
    b: []const u8,

    fn take(r: *Reader, n: usize) error{Broken}![]const u8 {
        if (n > r.b.len) return error.Broken;
        defer r.b = r.b[n..];
        return r.b[0..n];
    }
    fn int(r: *Reader, comptime T: type) error{Broken}!T {
        return std.mem.readInt(T, (try r.take(@sizeOf(T)))[0..@sizeOf(T)], .little);
    }
    fn text(r: *Reader) error{Broken}![]const u8 {
        return r.take(try r.int(u32));
    }
};

pub const Engine = struct {
    gpa: std.mem.Allocator,
    env: sys.Environ,
    home: []const u8,
    program: sys.Path,
    names: sys.Path,
    picks: sys.Path,
    fd: sys.fd_t = -1,
    pid: spawn.pid_t = 0,
    /// It ended this often without being asked to.
    ended: u8 = 0,
    inbox: std.ArrayList(u8) = .empty,
    /// The last question's number.
    asked: u32 = 0,
    answer: Answer,
    /// A newer one, until `adopt`: what is shown is in the old one.
    next: ?Answer = null,
    /// Reads the folders.
    reader: ?spawn.pid_t = null,
    reader_fd: sys.fd_t = -1,
    /// The list as it was before.
    before: sys.Version = .unknown,

    /// `beside` is the folder this program is in: the other one is there too.
    pub fn init(gpa: std.mem.Allocator, env: sys.Environ, beside: []const u8) !Engine {
        const cache = (try sys.appFolder(env, "XDG_CACHE_HOME", ".cache", "scout")) orelse return error.NoHome;
        const data = (try sys.appFolder(env, "XDG_DATA_HOME", ".local/share", "scout")) orelse return error.NoHome;
        // Nobody else may read what is called what here.
        sys.makePath(cache.slice(), 0o700) catch {};
        sys.makePath(data.slice(), 0o700) catch {};
        return .{
            .gpa = gpa,
            .env = env,
            .home = env.folder("HOME") orelse return error.NoHome,
            .program = try .join(&.{ beside, "scout-engine" }),
            .names = try .join(&.{ cache.slice(), "names" }),
            .picks = try .join(&.{ data.slice(), "picks" }),
            .answer = .{ .arena = .init(gpa) },
        };
    }

    pub fn deinit(e: *Engine) void {
        // It writes down what was opened, then sees that nobody is there, and ends.
        if (e.fd >= 0) sys.close(e.fd);
        if (e.reader_fd >= 0) sys.close(e.reader_fd);
        e.inbox.deinit(e.gpa);
        e.answer.deinit();
        if (e.next) |*a| a.deinit();
    }

    pub fn works(e: *const Engine) bool {
        return e.fd >= 0;
    }

    /// Whether the folders were ever read.
    pub fn knows(e: *const Engine) bool {
        return sys.versionAt(e.names.z()) == .file;
    }

    pub fn start(e: *Engine) !void {
        const pair = try sys.socketPair();
        defer sys.close(pair[1]);
        errdefer sys.close(pair[0]);
        const p = e.program.z();
        e.pid = try spawn.spawn(p, &.{ p, "serve", e.names.z(), e.picks.z() }, .{ .environ = e.env, .stdin = pair[1], .stdout = pair[1], .stderr = 2, .own_session = true });
        e.fd = pair[0];
        e.inbox.clearRetainingCapacity();
    }

    /// Reads the folders again.
    pub fn read(e: *Engine) void {
        if (e.reader != null) return;
        const home = sys.Path.from(e.home) catch return;
        const p = e.program.z();
        e.before = sys.versionAt(e.names.z());
        const pid = spawn.spawn(p, &.{ p, "refresh", home.z(), e.names.z() }, .{ .environ = e.env, .stderr = 2, .own_session = true }) catch return;
        // Whatever else the PC does comes first.
        _ = linux.syscall3(.setpriority, 0, @intCast(pid), 10);
        e.reader = pid;
        e.reader_fd = spawn.exitFd(pid) catch -1;
    }

    /// The reader may have ended. True when there are new names. It leaves the list alone when nothing has changed.
    pub fn reap(e: *Engine) bool {
        const pid = e.reader orelse return false;
        const exit = (spawn.tryWait(pid) catch return false) orelse return false;
        if (e.reader_fd >= 0) sys.close(e.reader_fd);
        e.reader_fd = -1;
        e.reader = null;
        if (!exit.success() or e.before.same(sys.versionAt(e.names.z()))) return false;
        e.send('R', "");
        return true;
    }

    fn send(e: *Engine, what: u8, bytes: []const u8) void {
        if (e.fd < 0) return;
        var buf: [8192]u8 = undefined;
        if (bytes.len + 5 > buf.len) return;
        std.mem.writeInt(u32, buf[0..4], @intCast(bytes.len + 1), .little);
        buf[4] = what;
        @memcpy(buf[5..][0..bytes.len], bytes);
        // A question is far smaller than what a socket holds, so it goes whole or not at all.
        const n = sys.check(linux.sendto(e.fd, &buf, bytes.len + 5, linux.MSG.NOSIGNAL | linux.MSG.DONTWAIT, null, 0)) catch 0;
        if (n != bytes.len + 5) e.gone();
    }

    pub fn ask(e: *Engine, words: []const u8) void {
        e.asked +%= 1;
        var buf: [6 + 1024]u8 = undefined;
        const n = @min(words.len, 1024);
        std.mem.writeInt(u32, buf[0..4], e.asked, .little);
        std.mem.writeInt(u16, buf[4..6], most, .little);
        @memcpy(buf[6..][0..n], words[0..n]);
        e.send('Q', buf[0 .. 6 + n]);
    }

    /// Remembers that this was opened.
    pub fn opened(e: *Engine, path: []const u8) void {
        e.send('P', path);
    }

    fn gone(e: *Engine) void {
        if (e.fd < 0) return;
        sys.close(e.fd);
        e.fd = -1;
        e.ended += 1;
        _ = spawn.tryWait(e.pid) catch {};
    }

    /// Takes in what has come. True when there is a new answer to the last question, for `adopt`.
    pub fn take(e: *Engine) bool {
        var new = false;
        while (e.fd >= 0) {
            e.inbox.ensureUnusedCapacity(e.gpa, 16 << 10) catch return new;
            const room = e.inbox.unusedCapacitySlice();
            const rc = linux.recvfrom(e.fd, room.ptr, room.len, linux.MSG.DONTWAIT, null, null);
            switch (linux.errno(rc)) {
                .SUCCESS => {},
                .INTR => continue,
                .AGAIN => break,
                else => return e.lost(new),
            }
            if (rc == 0) return e.lost(new);
            e.inbox.items.len += rc;
            while (e.inbox.items.len >= 4) {
                const n = std.mem.readInt(u32, e.inbox.items[0..4], .little);
                if (n == 0 or n > longest) return e.lost(new);
                if (e.inbox.items.len < 4 + n) break;
                var a = parse(e.gpa, e.inbox.items[4..][0..n]) catch return e.lost(new);
                e.inbox.replaceRangeAssumeCapacity(0, 4 + n, "");
                if (a.id != e.asked) {
                    a.deinit();
                    continue;
                }
                if (e.next) |*old| old.deinit();
                e.next = a;
                new = true;
            }
        }
        return new;
    }
    /// The newest answer, in place of the one before.
    pub fn adopt(e: *Engine) []const Row {
        if (e.next) |a| {
            e.answer.deinit();
            e.answer = a;
            e.next = null;
        }
        return e.answer.rows;
    }
    fn lost(e: *Engine, new: bool) bool {
        e.gone();
        return new;
    }
};

// ── tests ───────────────────────────────────────────────────────────────────────────────────

const testing = std.testing;

test "an answer is read, and a broken one refused wherever it is broken" {
    var w: std.Io.Writer.Allocating = .init(testing.allocator);
    defer w.deinit();
    const o = &w.writer;
    try o.writeByte('A');
    for ([_]u32{ 7, 850 }) |v| try o.writeInt(u32, v, .little);
    try o.writeInt(u16, 2, .little);
    for ([_][3][]const u8{ .{ "/a/x.desktop", "X", "x" }, .{ "/a/b \xff", "b \xff", "" } }, 0..) |t, i| {
        try o.writeByte(@intCast(i * 2));
        try o.writeInt(i64, -5, .little);
        try o.writeInt(u64, 9, .little);
        for (t ++ [_][]const u8{"place"}) |s| {
            try o.writeInt(u32, @intCast(s.len), .little);
            try o.writeAll(s);
        }
    }
    const b = w.written();
    var a = try parse(testing.allocator, b);
    defer a.deinit();
    try testing.expectEqual(7, a.id);
    try testing.expectEqual(850, a.micros);
    try testing.expectEqual(2, a.rows.len);
    try testing.expectEqual(.app, a.rows[0].kind);
    try testing.expectEqualStrings("x", a.rows[0].icon);
    try testing.expectEqualStrings("place", a.rows[1].place);
    try testing.expectEqualStrings("/a/b \xff", a.rows[1].path);
    try testing.expectEqual(-5, a.rows[1].time);
    for (0..b.len) |n| try testing.expectError(error.Broken, parse(testing.allocator, b[0..n]));
    var copy: [256]u8 = undefined;
    for (0..b.len) |i| for ([_]u8{ 0, 1, 127, 255 }) |v| {
        @memcpy(copy[0..b.len], b);
        copy[i] = v;
        if (parse(testing.allocator, copy[0..b.len])) |good| {
            var g = good;
            g.deinit();
        } else |e| try testing.expectEqual(error.Broken, e);
    };
}
