//! What `ryo-ask` does, apart from the terminal: it talks with a part by hand, to look into it.

const std = @import("std");
const zui = @import("zui");
const line = @import("line");
const start = @import("start");
const sys = zui.os.sys;
const linux = std.os.linux;
const Writer = std.Io.Writer;
const Allocator = std.mem.Allocator;

const ms = std.time.ns_per_ms;
const sec = std.time.ns_per_s;

pub const usage =
    \\usage: ryo-ask                        the parts, and how they are
    \\       ryo-ask NAME                   what NAME says; what you type is sent to it
    \\       ryo-ask NAME LINE...           sends the lines, and prints what is said
    \\       ryo-ask --time NAME [N]        how fast NAME answers N pings (2000)
    \\       ryo-ask --help
    \\
;

// ── what was asked for ───────────────────────────────────────────────────────────────────────

/// More pings than anybody waits for.
const most_pings = 100_000;

pub const Todo = union(enum) {
    help,
    table,
    listen: []const u8,
    send: struct { name: []const u8, lines: []const [:0]const u8 },
    time: struct { name: []const u8, n: u32 },
};

/// A part's name becomes part of a path: letters and digits, and nothing else.
pub fn isName(s: []const u8) bool {
    if (s.len == 0 or s.len > 32) return false;
    for (s) |c| if (!std.ascii.isAlphanumeric(c)) return false;
    return true;
}

/// Without the program's own name. Null: it was used wrong.
pub fn arguments(args: []const [:0]const u8) ?Todo {
    if (args.len == 0) return .table;
    const first: []const u8 = args[0];
    if (std.mem.eql(u8, first, "--help")) return if (args.len == 1) .help else null;
    if (std.mem.eql(u8, first, "--time")) {
        if (args.len < 2 or args.len > 3 or !isName(args[1])) return null;
        const n: u32 = if (args.len == 3) std.fmt.parseInt(u32, args[2], 10) catch return null else 2000;
        if (n == 0 or n > most_pings) return null;
        return .{ .time = .{ .name = args[1], .n = n } };
    }
    if (!isName(first)) return null;
    if (args.len == 1) return .{ .listen = first };
    return .{ .send = .{ .name = first, .lines = args[1..] } };
}

// ── the table ────────────────────────────────────────────────────────────────────────────────

/// The kernel counts processor time in these, whatever its own clock does.
const ticks_per_second = 100;

pub const Row = struct {
    name: line.Name,
    state: []const u8,
    pid: u32 = 0,
    starts: u32 = 0,
    last: ?line.Name = null,
    /// Null: it doesn't run, or /proc didn't say.
    pss_kb: ?u64 = null,
    ticks: ?u64 = null,
};

/// The share of the memory that is this program's: the `Pss:` line of /proc/PID/smaps_rollup, in kB.
pub fn pss(text: []const u8) ?u64 {
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |l| {
        const rest = std.mem.cutPrefix(u8, l, "Pss:") orelse continue;
        var words = std.mem.tokenizeScalar(u8, rest, ' ');
        return std.fmt.parseInt(u64, words.next() orelse return null, 10) catch null;
    }
    return null;
}

/// Time in the program and in the kernel for it, from /proc/PID/stat.
pub fn cpu(text: []const u8) ?u64 {
    // The program's name is in brackets, and may have spaces and brackets of its own.
    const close = std.mem.findScalarLast(u8, text, ')') orelse return null;
    var words = std.mem.tokenizeScalar(u8, text[close + 1 ..], ' ');
    // utime is the 14th field, and the state after the name the 3rd.
    for (0..11) |_| _ = words.next() orelse return null;
    const user = std.fmt.parseInt(u64, words.next() orelse return null, 10) catch return null;
    const kernel = std.fmt.parseInt(u64, words.next() orelse return null, 10) catch return null;
    return user + kernel;
}

fn proc(pid: u32, file: []const u8, buf: []u8) ?[]const u8 {
    var name: [64]u8 = undefined;
    const path = std.fmt.bufPrintSentinel(&name, "/proc/{d}/{s}", .{ pid, file }, 0) catch return null;
    const fd = sys.open(path.ptr, .{}, 0) catch return null;
    defer sys.close(fd);
    const n = sys.read(fd, buf) catch return null;
    return buf[0..n];
}

pub fn measure(row: *Row) void {
    if (row.pid == 0) return;
    var buf: [2048]u8 = undefined;
    if (proc(row.pid, "smaps_rollup", &buf)) |text| row.pss_kb = pss(text);
    if (proc(row.pid, "stat", &buf)) |text| row.ticks = cpu(text);
}

const columns = 7;
const heads = [columns][]const u8{ "part", "state", "pid", "memory", "processor", "started", "ended last" };
/// Numbers stand at the right of their column.
const right = [columns]bool{ false, false, true, true, true, true, false };

fn cell(buf: []u8, row: *const Row, column: usize) []const u8 {
    var w: Writer = .fixed(buf);
    (switch (column) {
        0 => w.writeAll(row.name.slice()),
        1 => w.writeAll(row.state),
        2 => if (row.pid != 0) w.print("{d}", .{row.pid}) else w.writeAll("-"),
        3 => if (row.pss_kb) |kb| w.print("{d:.1} MB", .{@as(f64, @floatFromInt(kb)) / 1024}) else w.writeAll("-"),
        4 => if (row.ticks) |n| w.print("{d}.{d:0>2} s", .{ n / ticks_per_second, n % ticks_per_second }) else w.writeAll("-"),
        5 => w.print("{d}", .{row.starts}),
        else => w.writeAll(if (row.last) |*l| l.slice() else "-"),
    }) catch {};
    return w.buffered();
}

pub fn writeTable(w: *Writer, rows: []const Row) Writer.Error!void {
    var width: [columns]usize = undefined;
    var buf: [300]u8 = undefined;
    for (&width, heads, 0..) |*wide, head, c| {
        wide.* = head.len;
        for (rows) |*row| wide.* = @max(wide.*, cell(&buf, row, c).len);
    }
    for (0..rows.len + 1) |r| {
        for (0..columns) |c| {
            const text = if (r == 0) heads[c] else cell(&buf, &rows[r - 1], c);
            if (c != 0) try w.writeAll("  ");
            if (right[c]) try w.splatByteAll(' ', width[c] - text.len);
            try w.writeAll(text);
            if (!right[c] and c != columns - 1) try w.splatByteAll(' ', width[c] - text.len);
        }
        try w.writeByte('\n');
    }
}

/// `NotThere`: nobody listens. `Silent`: somebody does, and doesn't say how things are.
pub const Error = error{ NotThere, Silent, NoFolder };

/// Waits for something to read, until this time.
fn readable(fd: sys.fd_t, until: u64) bool {
    while (true) {
        var fds = [_]linux.pollfd{.{ .fd = fd, .events = linux.POLL.IN, .revents = 0 }};
        const now = sys.monoNs();
        sys.poll(&fds, until -| now) catch return false;
        if (fds[0].revents != 0) return true;
        if (now >= until) return false;
    }
}

fn connect(gpa: Allocator, env: sys.Environ, name: []const u8) Error!line.Wire {
    const fd = line.place.call(env, name) catch |err| return if (err == error.NoFolder) error.NoFolder else error.NotThere;
    return .init(gpa, fd);
}

/// The parts, as ryo-start says they are.
pub fn parts(gpa: Allocator, env: sys.Environ, rows: []Row, within: u64) Error![]Row {
    var w = try connect(gpa, env, start.own);
    defer w.deinit();
    const until = sys.monoNs() + within;
    var n: usize = 0;
    while (true) {
        while (w.next()) |l| switch (line.read(start.words.Said, l) catch continue) {
            .done => return rows[0..n],
            .part => |p| if (n < rows.len) {
                rows[n] = .{ .name = p.name, .state = @tagName(p.state), .pid = p.pid, .starts = p.starts, .last = p.last };
                n += 1;
            },
        };
        if (w.closed or !readable(w.fd, until)) return error.Silent;
        _ = w.fill();
    }
}

pub fn table(gpa: Allocator, env: sys.Environ, out: *Writer, within: u64) (Error || Writer.Error)!void {
    var rows: [start.most]Row = undefined;
    const all = try parts(gpa, env, &rows, within);
    for (all) |*row| measure(row);
    try writeTable(out, all);
}

// ── talking ──────────────────────────────────────────────────────────────────────────────────

/// How a talk went. Every part says how things are as soon as somebody comes, so one that says nothing isn't well.
pub const Talk = enum { heard, silent, unsent };
/// So long it may take to say its first word, for it may only now be started, or to take in more of what is sent.
const patience = 2 * sec;
/// And so long a part that never stops talking is listened to.
const most_heard = 2 * sec;

/// What comes from `sock` goes to `out`, as it is; `first`, and what comes from `in`, goes to it. Ends when
/// the other side is gone, or, with `quiet`, when all is sent and nothing was said for so long.
pub fn talk(sock: sys.fd_t, in: ?sys.fd_t, out: sys.fd_t, first: []const u8, quiet: ?u64) sys.Error!Talk {
    var input = in;
    var typed: [4096]u8 = undefined;
    var heard_buf: [4096]u8 = undefined;
    var pending = first;
    // What was typed ended its line.
    var whole = true;
    // When something was last heard or sent, and since when all is sent and something was heard.
    var last = sys.monoNs();
    var good: ?u64 = null;
    var any = false;
    while (true) {
        const until: ?u64 = if (quiet) |q| if (good) |g| @min(last + q, g + most_heard) else last + patience else null;
        if (until) |u| if (sys.monoNs() >= u) return if (pending.len > 0) .unsent else if (any) .heard else .silent;
        var fds = [_]linux.pollfd{
            .{ .fd = sock, .events = @as(i16, linux.POLL.IN) | if (pending.len > 0) @as(i16, linux.POLL.OUT) else 0, .revents = 0 },
            // No more is read than can be passed on.
            .{ .fd = if (pending.len == 0) input orelse -1 else -1, .events = linux.POLL.IN, .revents = 0 },
        };
        try sys.poll(&fds, if (until) |u| u -| sys.monoNs() else null);
        if (fds[0].revents & (linux.POLL.IN | linux.POLL.HUP | linux.POLL.ERR) != 0) {
            const n = sys.check(linux.recvfrom(sock, &heard_buf, heard_buf.len, linux.MSG.DONTWAIT, null, null)) catch |err| switch (err) {
                error.WouldBlock, error.Interrupted => null,
                else => 0,
            };
            if (n) |got| {
                if (got == 0) return if (pending.len > 0) .unsent else if (any) .heard else .silent;
                sys.writeAll(out, heard_buf[0..got]) catch return .heard;
                last = sys.monoNs();
                any = true;
            }
        }
        if (fds[0].revents & linux.POLL.OUT != 0) {
            if (sys.check(linux.sendto(sock, pending.ptr, pending.len, linux.MSG.NOSIGNAL | linux.MSG.DONTWAIT, null, 0))) |sent| {
                pending = pending[sent..];
                last = sys.monoNs();
            } else |err| switch (err) {
                error.WouldBlock, error.Interrupted => {},
                // It is gone. What it said before is still read.
                else => {
                    pending = "";
                    input = null;
                },
            }
        }
        if (fds[1].revents != 0) {
            const n = sys.read(input.?, &typed) catch 0;
            if (n == 0) {
                input = null;
                if (!whole) pending = "\n";
            } else {
                pending = typed[0..n];
                whole = typed[n - 1] == '\n';
            }
        }
        if (pending.len > 0 or !any) good = null else if (good == null) good = sys.monoNs();
    }
}

/// The lines as they go out.
pub fn joined(gpa: Allocator, lines: []const [:0]const u8) Allocator.Error![]u8 {
    var all: std.ArrayList(u8) = .empty;
    errdefer all.deinit(gpa);
    for (lines) |l| {
        try all.appendSlice(gpa, l);
        try all.append(gpa, '\n');
    }
    return all.toOwnedSlice(gpa);
}

// ── how fast ─────────────────────────────────────────────────────────────────────────────────

/// One ping, and the pong for it. In nanoseconds.
fn ping(w: *line.Wire, n: u64, within: u64) Error!u64 {
    const began = sys.monoNs();
    _ = w.say(line.Ping{ .ping = .{ .n = n } });
    w.flush();
    while (true) {
        while (w.next()) |l| {
            const pong = (line.read(line.Pong, l) catch continue).pong;
            if (pong.n == n) return sys.monoNs() - began;
        }
        if (w.closed or !readable(w.fd, began + within)) return error.Silent;
        _ = w.fill();
    }
}

pub const Times = struct {
    usually: u64,
    /// 99 of 100 were no slower.
    most: u64,
    worst: u64,

    /// Sorts them. There is at least one.
    pub fn of(all: []u64) Times {
        std.mem.sort(u64, all, {}, std.sort.asc(u64));
        return .{ .usually = all[all.len / 2], .most = all[(all.len * 99 + 99) / 100 - 1], .worst = all[all.len - 1] };
    }
};

pub fn time(gpa: Allocator, env: sys.Environ, name: []const u8, n: u32) (Error || Allocator.Error)!Times {
    var w = try connect(gpa, env, name);
    defer w.deinit();
    const all = try gpa.alloc(u64, n);
    defer gpa.free(all);
    // Not counted: the part may only now be started.
    _ = try ping(&w, 0, 10 * sec);
    for (all, 1..) |*took, i| took.* = try ping(&w, i, 2 * sec);
    return .of(all);
}

test {
    _ = @import("tests.zig");
}
