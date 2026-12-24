//! What the window "Inspect" shows of an app or a process: its command line, threads, open files,
//! connections, and what Linux keeps count of. `read` looks once and gives plain numbers and words;
//! it knows nothing of the window. `Worker` does it on a thread of its own, once a second while
//! somebody looks, so a slow look never holds a frame back.

const std = @import("std");
const zui = @import("zui");
const facts = @import("facts.zig");
const wire = @import("wire.zig");
const board = @import("board.zig");
const units = @import("units.zig");
const autostart = @import("autostart.zig");
const sys = zui.os.sys;
const linux = std.os.linux;
const Allocator = std.mem.Allocator;

/// What is looked at: only what shows is read.
pub const Part = enum {
    overview,
    threads,
    files,
    sockets,
    linux,
    control,
    // of the whole PC: `board.zig`, `units.zig` and `autostart.zig`
    /// A little of everything: the page "Overview".
    pc,
    cpu,
    mem,
    gpu,
    disk,
    net,
    services,
    startup,

    /// Of some processes.
    pub fn near(p: Part) bool {
        return @backingInt(p) <= @backingInt(Part.control);
    }
    /// What it shows takes two looks: the second comes sooner.
    fn hasty(p: Part) bool {
        return switch (p) {
            .threads, .pc, .cpu, .mem, .disk, .net => true,
            else => false,
        };
    }
};

/// What Linux didn't tell.
pub const Refused = struct {
    /// Of `of` processes, so many kept something back.
    count: u32 = 0,
    of: u32 = 0,
    /// At least one of them is another user's; the others only guard themselves.
    other: bool = false,

    pub fn any(r: Refused) bool {
        return r.count > 0;
    }
    pub fn all(r: Refused) bool {
        return r.count > 0 and r.count >= r.of;
    }
};

/// One look at some processes, the first of them the one that is named. Only what `part` asks for is
/// filled in. A number that isn't known is null.
pub const Detail = struct {
    part: Part = .overview,
    /// When it was taken (monotonic).
    at: u64 = 0,
    refused: Refused = .{},

    // overview, threads
    /// Its words with spaces between, at most `most_cmd`, and how long all of it is.
    cmd: []const u8 = "",
    cmd_len: usize = 0,
    parent: []const u8 = "",
    threads: []Thread = &.{},

    // files
    files: []File = &.{},
    /// Different ones that didn't fit into `files`.
    more_files: u32 = 0,
    pipes: u32 = 0,
    sockets: u32 = 0,

    // sockets
    links: []Link = &.{},
    more_links: u32 = 0,
    /// Those between programs on this PC, and the names of some.
    unix: u32 = 0,
    unix_names: []const []const u8 = &.{},

    linux: Linux = .{},

    // control
    /// Its nice value, and the lowest that Linux lets it have.
    nice: ?i8 = null,
    lowest: i8 = 20,

    hard: board.Hard = .{},
    services: []units.Service = &.{},
    /// `units.Units.silent`.
    silent: [2]bool = .{ false, false },
    startup: []autostart.Entry = &.{},
    /// Milliseconds the PC took to start, or 0.
    boot: u64 = 0,
    about: About = .{},
};

/// How many of the PC's and the session's services run and have failed, and how many apps open by
/// themselves; null for what nobody told.
pub const About = struct {
    running: ?u32 = null,
    failed: ?u32 = null,
    at_login: ?u32 = null,
};

pub const Thread = struct {
    id: u32,
    name: []const u8,
    /// Processor time so far, ns.
    used: u64,
    /// Percent of one processor thread since the look before; NaN after only one.
    cpu: f32 = std.math.nan(f32),
};

pub const File = struct {
    /// Its first number.
    fd: u32,
    path: []const u8,
    /// How often it is open.
    times: u32 = 1,
};

pub const Link = struct {
    udp: bool,
    state: State,
    /// "192.0.2.7:443", "[2001:db8::1]:443", or "" for nobody.
    local: []const u8,
    remote: []const u8,
    inode: u64,
    /// Whose it is; one of them when several share it.
    pid: u32 = 0,

    /// No other one's in a look.
    pub fn key(l: *const Link) u64 {
        var h: std.hash.Wyhash = .init(l.inode);
        h.update(l.local);
        h.update(" ");
        h.update(l.remote);
        return h.final();
    }

    pub const State = enum {
        established,
        connecting,
        closing,
        listening,
        /// UDP that anybody may write to.
        open,

        pub fn words(s: State) []const u8 {
            return switch (s) {
                .established => "Established",
                .connecting => "Connecting",
                .closing => "Closing",
                .listening => "Listening",
                .open => "Open",
            };
        }
    };
};

pub const Linux = struct {
    /// Bytes, all processes together.
    rss: ?u64 = null,
    pss: ?u64 = null,
    swap: ?u64 = null,
    policy: []const u8 = "",
    /// "0-15", or "" when the processes differ.
    cpus: []const u8 = "",
    wait: []const u8 = "",
    fds: ?u32 = null,
    /// How many files it may have open, soft and hard; `unlimited` for no limit.
    limit: ?[2]u64 = null,
    /// How often it gave up its turn, and had it taken away. All its threads'.
    switches: ?[2]u64 = null,
    group: []const u8 = "",
    /// The processes are in so many groups; what follows is of the first's.
    groups: u32 = 0,
    /// Percent of one processor thread, or `unlimited`.
    quota: ?u64 = null,
    weight: ?u64 = null,
    group_memory: ?u64 = null,
    /// Bytes, or `unlimited`.
    group_limit: ?u64 = null,
    tasks: ?u64 = null,
    kills: ?u64 = null,

    pub const unlimited = std.math.maxInt(u64);
};

/// Longer command lines are cut in `Detail.cmd`; `cmd_len` says so.
pub const most_cmd = 64 << 10;
/// More lines than anybody reads.
pub const most_files = 2000;
pub const most_links = 1000;
const most_names = 5;

/// Looks once at `pids`; everything given back is `a`'s. One that has ended is left out.
pub fn read(a: Allocator, roots: facts.Roots, pids: []const u32, part: Part) error{OutOfMemory}!Detail {
    var r: Reader = .{ .a = a, .proc = roots.proc, .sys = roots.sys, .buf = try a.alloc(u8, 32 << 10), .d = .{ .part = part, .at = sys.monoNs() } };
    if (pids.len == 0) return r.d;
    switch (part) {
        .overview => try r.overview(pids[0]),
        .threads => {
            try r.overview(pids[0]);
            try r.threads(pids[0]);
        },
        .files => try r.files(pids),
        .sockets => try r.sockets(pids),
        .linux => try r.kernel(pids),
        .control => try r.control(pids),
        // Not to be had from here.
        else => {},
    }
    return r.d;
}

const Got = union(enum) { text: []u8, gone, refused };

const Reader = struct {
    a: Allocator,
    proc: []const u8,
    sys: []const u8,
    buf: []u8,
    d: Detail,

    /// A small file whole, in `buf` until the next one.
    fn file(r: *Reader, comptime fmt: []const u8, args: anytype) Got {
        const fd = openAt(fmt, args, false) catch |e| return if (e == error.Refused) .refused else .gone;
        defer sys.close(fd);
        var n: usize = 0;
        while (n < r.buf.len) {
            const got = sys.read(fd, r.buf[n..]) catch return if (denied()) .refused else .gone;
            if (got == 0) break;
            n += got;
        }
        return .{ .text = r.buf[0..n] };
    }
    fn text(r: *Reader, comptime fmt: []const u8, args: anytype) ?[]u8 {
        return switch (r.file(fmt, args)) {
            .text => |t| t,
            else => null,
        };
    }
    fn number(r: *Reader, comptime fmt: []const u8, args: anytype) ?u64 {
        return valueOf(std.mem.trim(u8, r.text(fmt, args) orelse return null, " \n"));
    }
    fn keep(r: *Reader, s: []const u8) error{OutOfMemory}![]const u8 {
        return r.a.dupe(u8, s);
    }

    /// Process `pid` kept something back.
    fn no(r: *Reader, pid: u32) void {
        r.d.refused.count += 1;
        const t = r.text("{s}/{d}/status", .{ r.proc, pid }) orelse return;
        if (facts.field(t, "Uid:") != linux.getuid()) r.d.refused.other = true;
    }

    fn overview(r: *Reader, pid: u32) error{OutOfMemory}!void {
        r.d.refused.of = 1;
        const parent = parentOf(r.text("{s}/{d}/stat", .{ r.proc, pid }) orelse "");
        if (parent != 0) if (r.text("{s}/{d}/comm", .{ r.proc, parent })) |t| {
            r.d.parent = try r.keep(std.mem.trimEnd(u8, t, "\n"));
        };
        // What it moves to and from the disk is told only to its user.
        if (r.file("{s}/{d}/io", .{ r.proc, pid }) == .refused) r.no(pid);
        const fd = openAt("{s}/{d}/cmdline", .{ r.proc, pid }, false) catch return;
        defer sys.close(fd);
        var all: std.ArrayList(u8) = .empty;
        while (true) {
            const n = sys.read(fd, r.buf) catch break;
            if (n == 0) break;
            r.d.cmd_len += n;
            const room = most_cmd - all.items.len;
            try all.appendSlice(r.a, r.buf[0..@min(n, room)]);
        }
        // The words end with a zero each, and some programs leave a row of them.
        const end = std.mem.trimEnd(u8, all.items, "\x00 ").len;
        if (r.d.cmd_len == all.items.len) r.d.cmd_len = end;
        const cmd = all.items[0..end];
        for (cmd) |*c| if (c.* < ' ') {
            c.* = ' ';
        };
        r.d.cmd = cmd;
    }

    fn threads(r: *Reader, pid: u32) error{OutOfMemory}!void {
        var dir = Folder.at("{s}/{d}/task", .{ r.proc, pid }) catch return;
        defer dir.close();
        var out: std.ArrayList(Thread) = .empty;
        while (dir.next()) |name| {
            const id = std.fmt.parseInt(u32, name, 10) catch continue;
            const comm = std.mem.trimEnd(u8, r.text("{s}/{d}/task/{d}/comm", .{ r.proc, pid, id }) orelse continue, "\n");
            const kept = try r.keep(comm);
            const t = r.text("{s}/{d}/task/{d}/schedstat", .{ r.proc, pid, id }) orelse "";
            var w = std.mem.tokenizeAny(u8, t, " \n");
            try out.append(r.a, .{ .id = id, .name = kept, .used = std.fmt.parseInt(u64, w.next() orelse "0", 10) catch 0 });
        }
        // Who did most so far first.
        std.mem.sort(Thread, out.items, {}, struct {
            fn before(_: void, x: Thread, y: Thread) bool {
                return if (x.used != y.used) x.used > y.used else x.id < y.id;
            }
        }.before);
        r.d.threads = out.items;
    }

    fn files(r: *Reader, pids: []const u32) error{OutOfMemory}!void {
        var known: std.StringHashMapUnmanaged(u32) = .empty;
        var list: std.ArrayList(File) = .empty;
        for (pids) |pid| {
            var dir = r.descriptors(pid) orelse continue;
            defer dir.close();
            while (dir.next()) |name| {
                var link: [linux.PATH_MAX]u8 = undefined;
                const to = dir.link(name, &link) orelse continue;
                if (std.mem.startsWith(u8, to, "pipe:[")) {
                    r.d.pipes += 1;
                    continue;
                }
                if (std.mem.startsWith(u8, to, "socket:[")) {
                    r.d.sockets += 1;
                    continue;
                }
                const fd = std.fmt.parseInt(u32, name, 10) catch continue;
                if (known.get(to)) |i| {
                    list.items[i].times += 1;
                    list.items[i].fd = @min(list.items[i].fd, fd);
                    continue;
                }
                // What is past the end is only counted; a few of them may be the same one.
                if (list.items.len == most_files) {
                    r.d.more_files += 1;
                    continue;
                }
                const path = try r.keep(to);
                try known.put(r.a, path, @intCast(list.items.len));
                try list.append(r.a, .{ .fd = fd, .path = path });
            }
        }
        // One process's by their numbers, an app's by their names: numbers mean nothing there.
        std.mem.sort(File, list.items, pids.len == 1, struct {
            fn before(one: bool, x: File, y: File) bool {
                if (one and x.fd != y.fd) return x.fd < y.fd;
                // Real files before what only Linux has a name for.
                const fx = x.path[0] == '/';
                if (fx != (y.path[0] == '/')) return fx;
                return std.mem.lessThan(u8, x.path, y.path);
            }
        }.before);
        r.d.files = list.items;
    }

    /// The folder of what `pid` has open; null, and counted, when Linux keeps it.
    fn descriptors(r: *Reader, pid: u32) ?Folder {
        r.d.refused.of += 1;
        return Folder.at("{s}/{d}/fd", .{ r.proc, pid }) catch |e| {
            if (e == error.Refused) r.no(pid) else r.d.refused.of -= 1;
            return null;
        };
    }

    fn sockets(r: *Reader, pids: []const u32) error{OutOfMemory}!void {
        // An app in a box of its own may have a network of its own: its connections stand only there.
        var nets: std.StringHashMapUnmanaged(struct { pid: u32, inodes: Inodes }) = .empty;
        for (pids) |pid| {
            var dir = r.descriptors(pid) orelse continue;
            defer dir.close();
            var p: [300]u8 = undefined;
            var ns: [64]u8 = undefined;
            const z = std.fmt.bufPrintSentinel(&p, "{s}/{d}/ns/net", .{ r.proc, pid }, 0) catch continue;
            const net = if (sys.check(linux.readlink(z, &ns, ns.len))) |n| ns[0..n] else |_| "";
            const got = try nets.getOrPut(r.a, net);
            if (!got.found_existing) {
                got.key_ptr.* = try r.keep(net);
                got.value_ptr.* = .{ .pid = pid, .inodes = .empty };
            }
            while (dir.next()) |name| {
                var link: [64]u8 = undefined;
                const rest = std.mem.cutPrefix(u8, dir.link(name, &link) orelse continue, "socket:[") orelse continue;
                const inode = std.fmt.parseInt(u64, rest[0..rest.len -| 1], 10) catch continue;
                try got.value_ptr.inodes.put(r.a, inode, pid);
            }
        }
        var list: std.ArrayList(Link) = .empty;
        var names: std.ArrayList([]const u8) = .empty;
        var it = nets.valueIterator();
        while (it.next()) |n| {
            if (n.inodes.count() == 0) continue;
            for ([_][]const u8{ "tcp", "tcp6", "udp", "udp6" }) |table| {
                var lines = Lines.of(r.buf, "{s}/{d}/net/{s}", .{ r.proc, n.pid, table }) orelse continue;
                defer lines.close();
                while (lines.next()) |l| {
                    const c = connection(l, table[0] == 'u') orelse continue;
                    const pid = n.inodes.get(c.inode) orelse continue;
                    if (list.items.len == most_links) {
                        r.d.more_links += 1;
                        continue;
                    }
                    try list.append(r.a, .{ .udp = c.udp, .state = c.state, .inode = c.inode, .pid = pid, .local = try r.address(c.local), .remote = try r.address(c.remote) });
                }
            }
            var lines = Lines.of(r.buf, "{s}/{d}/net/unix", .{ r.proc, n.pid }) orelse continue;
            defer lines.close();
            while (lines.next()) |l| {
                // Num RefCount Protocol Flags Type St Inode Path
                var w = std.mem.tokenizeScalar(u8, l, ' ');
                for (0..6) |_| _ = w.next();
                const inode = std.fmt.parseInt(u64, w.next() orelse continue, 10) catch continue;
                if (!n.inodes.contains(inode)) continue;
                r.d.unix += 1;
                const path = w.rest();
                if (path.len == 0 or names.items.len == most_names) continue;
                for (names.items) |x| {
                    if (std.mem.eql(u8, x, path)) break;
                } else try names.append(r.a, try r.keep(path));
            }
        }
        // In the order they were opened: a new one doesn't push the others about.
        std.mem.sort(Link, list.items, {}, struct {
            fn before(_: void, x: Link, y: Link) bool {
                return x.inode < y.inode;
            }
        }.before);
        std.mem.sort([]const u8, names.items, {}, struct {
            fn before(_: void, x: []const u8, y: []const u8) bool {
                return std.mem.lessThan(u8, x, y);
            }
        }.before);
        // Linux may tell of one twice when the table changes while it is read.
        var n: usize = 0;
        for (list.items) |l| {
            var i = n;
            while (i > 0 and list.items[i - 1].inode == l.inode) : (i -= 1) {
                if (list.items[i - 1].key() == l.key()) break;
            } else i = 0;
            if (i > 0) continue;
            list.items[n] = l;
            n += 1;
        }
        r.d.links = list.items[0..n];
        r.d.unix_names = names.items;
    }

    fn address(r: *Reader, x: Address) error{OutOfMemory}![]const u8 {
        var b: [64]u8 = undefined;
        return r.keep(x.words(&b));
    }

    fn kernel(r: *Reader, pids: []const u32) error{OutOfMemory}!void {
        const l = &r.d.linux;
        var groups: std.StringHashMapUnmanaged(void) = .empty;
        for (pids) |pid| {
            const status = r.text("{s}/{d}/status", .{ r.proc, pid }) orelse continue;
            // The first that hasn't ended.
            const first = r.d.refused.of == 0;
            r.d.refused.of += 1;
            add(&l.rss, facts.field(status, "VmRSS:") *| 1024);
            add(&l.swap, facts.field(status, "VmSwap:") *| 1024);
            if (after(status, "Cpus_allowed_list:")) |c| try r.same(&l.cpus, c, first);
            var kept = false;
            switch (r.file("{s}/{d}/smaps_rollup", .{ r.proc, pid })) {
                .text => |t| add(&l.pss, facts.field(t, "Pss:") *| 1024),
                .refused => kept = true,
                .gone => {},
            }
            if (Folder.at("{s}/{d}/fd", .{ r.proc, pid })) |opened| {
                var dir = opened;
                defer dir.close();
                var n: u32 = 0;
                while (dir.next()) |_| n += 1;
                l.fds = (l.fds orelse 0) + n;
            } else |e| {
                if (e == error.Refused) kept = true;
            }
            if (kept) r.no(pid);
            if (r.text("{s}/{d}/stat", .{ r.proc, pid })) |t| try r.same(&l.policy, policyOf(t), first);
            if (r.text("{s}/{d}/cgroup", .{ r.proc, pid })) |t| {
                const g = groupOf(t);
                if (first) l.group = try r.keep(g);
                if (!groups.contains(g)) try groups.put(r.a, try r.keep(g), {});
            }
            if (pids.len > 1) continue;
            // What only one process has.
            if (r.text("{s}/{d}/wchan", .{ r.proc, pid })) |t| {
                if (!std.mem.eql(u8, t, "0")) l.wait = try r.keep(t);
            }
            if (r.text("{s}/{d}/limits", .{ r.proc, pid })) |t| l.limit = limitOf(t, "Max open files");
            l.switches = r.switches(pid);
        }
        l.groups = groups.count();
        const g = l.group;
        if (g.len < 2) return;
        if (r.text("{s}/fs/cgroup{s}/cpu.max", .{ r.sys, g })) |t| l.quota = quotaOf(t);
        l.weight = r.number("{s}/fs/cgroup{s}/cpu.weight", .{ r.sys, g });
        l.group_memory = r.number("{s}/fs/cgroup{s}/memory.current", .{ r.sys, g });
        l.group_limit = r.number("{s}/fs/cgroup{s}/memory.max", .{ r.sys, g });
        l.tasks = r.number("{s}/fs/cgroup{s}/pids.current", .{ r.sys, g });
        if (r.text("{s}/fs/cgroup{s}/memory.events", .{ r.sys, g })) |t| l.kills = facts.field(t, "oom_kill ");
    }

    /// What all have in common, or "" where they differ.
    fn same(r: *Reader, to: *[]const u8, v: []const u8, first: bool) error{OutOfMemory}!void {
        if (first) to.* = try r.keep(v) else if (!std.mem.eql(u8, to.*, v)) to.* = "";
    }

    /// The process's own file has only its first thread's.
    fn switches(r: *Reader, pid: u32) ?[2]u64 {
        var dir = Folder.at("{s}/{d}/task", .{ r.proc, pid }) catch return null;
        defer dir.close();
        var sum: [2]u64 = .{ 0, 0 };
        while (dir.next()) |name| {
            const t = r.text("{s}/{d}/task/{s}/status", .{ r.proc, pid, name }) orelse continue;
            sum[0] +|= facts.field(t, "voluntary_ctxt_switches:");
            sum[1] +|= facts.field(t, "nonvoluntary_ctxt_switches:");
        }
        return sum;
    }

    fn control(r: *Reader, pids: []const u32) error{OutOfMemory}!void {
        const pid = pids[0];
        const caps = std.fmt.parseInt(u64, after(r.text("{s}/self/status", .{r.proc}) orelse "", "CapEff:") orelse "0", 16) catch 0;
        const all = caps >> 5 & 1 != 0 and caps >> 23 & 1 != 0; // CAP_KILL and CAP_SYS_NICE
        for (pids) |p| {
            const t = r.text("{s}/{d}/status", .{ r.proc, p }) orelse continue;
            r.d.refused.of += 1;
            if (!all and facts.field(t, "Uid:") != linux.getuid()) r.no(p);
        }
        const nice = niceOf(r.text("{s}/{d}/stat", .{ r.proc, pid }) orelse return) orelse return;
        r.d.nice = nice;
        r.d.lowest = nice;
        // With CAP_SYS_NICE anything goes; else its limit says how far up (20 less that).
        if (caps >> 23 & 1 != 0) r.d.lowest = -20;
        if (r.text("{s}/{d}/limits", .{ r.proc, pid })) |t| if (limitOf(t, "Max nice priority")) |l| {
            r.d.lowest = @min(r.d.lowest, 20 - @as(i8, @intCast(@min(40, l[0]))));
        };
    }
};

/// Sockets by their number, and who has them open.
pub const Inodes = std.AutoHashMapUnmanaged(u64, u32);

/// Writes down which of `want` are `pid`'s.
pub fn ownersIn(proc: []const u8, pid: u32, want: *Inodes) void {
    var dir = Folder.at("{s}/{d}/fd", .{ proc, pid }) catch return;
    defer dir.close();
    while (dir.next()) |name| {
        var link: [64]u8 = undefined;
        const rest = std.mem.cutPrefix(u8, dir.link(name, &link) orelse continue, "socket:[") orelse continue;
        const to = want.getPtr(std.fmt.parseInt(u64, rest[0..rest.len -| 1], 10) catch continue) orelse continue;
        if (to.* == 0) to.* = pid;
    }
}

fn add(to: *?u64, v: u64) void {
    to.* = (to.* orelse 0) +| v;
}

fn denied() bool {
    return sys.last == .ACCES or sys.last == .PERM;
}

fn openAt(comptime fmt: []const u8, args: anytype, folder: bool) error{ Gone, Refused }!sys.fd_t {
    var path: [1024]u8 = undefined;
    const p = std.fmt.bufPrintSentinel(&path, fmt, args, 0) catch return error.Gone;
    return sys.open(p, .{ .DIRECTORY = folder, .CLOEXEC = true }, 0) catch return if (denied()) error.Refused else error.Gone;
}

/// The names in a folder, and where they lead.
const Folder = struct {
    names: facts.Folder,

    fn at(comptime fmt: []const u8, args: anytype) error{ Gone, Refused }!Folder {
        return .{ .names = .{ .fd = try openAt(fmt, args, true) } };
    }
    fn close(f: *Folder) void {
        f.names.close();
    }
    fn next(f: *Folder) ?[]const u8 {
        return f.names.next();
    }
    fn link(f: *Folder, name: []const u8, buf: []u8) ?[]const u8 {
        const n = sys.check(linux.readlinkat(f.names.fd, @ptrCast(name.ptr), buf.ptr, buf.len)) catch return null;
        return if (n > 0) buf[0..n] else null;
    }
};

/// A long file line by line, through a buffer that needn't hold it all.
pub const Lines = struct {
    fd: sys.fd_t,
    buf: []u8,
    here: usize = 0,
    end: usize = 0,

    pub fn of(buf: []u8, comptime fmt: []const u8, args: anytype) ?Lines {
        return .{ .buf = buf, .fd = openAt(fmt, args, false) catch return null };
    }
    pub fn close(l: *Lines) void {
        sys.close(l.fd);
    }
    /// Good until the next call. Every line in /proc has its end.
    pub fn next(l: *Lines) ?[]const u8 {
        while (true) {
            if (std.mem.findScalar(u8, l.buf[l.here..l.end], '\n')) |n| {
                defer l.here += n + 1;
                return l.buf[l.here..][0..n];
            }
            std.mem.copyForwards(u8, l.buf, l.buf[l.here..l.end]);
            l.end -= l.here;
            l.here = 0;
            if (l.end == l.buf.len) l.end = 0; // no line is that long
            const n = sys.read(l.fd, l.buf[l.end..]) catch 0;
            if (n == 0) return null;
            l.end += n;
        }
    }
};

/// The words of /proc/PID/stat from the third on; the name before them may hold anything.
fn statWords(t: []const u8) std.mem.TokenIterator(u8, .any) {
    const from = if (std.mem.findScalarLast(u8, t, ')')) |i| i + 1 else t.len;
    return std.mem.tokenizeAny(u8, t[from..], " \n");
}
fn statWord(t: []const u8, comptime n: usize) ?[]const u8 {
    var w = statWords(t);
    for (3..n) |_| _ = w.next();
    return w.next();
}
fn parentOf(t: []const u8) u32 {
    return std.fmt.parseInt(u32, statWord(t, 4) orelse return 0, 10) catch 0;
}
pub fn niceOf(t: []const u8) ?i8 {
    return std.fmt.parseInt(i8, statWord(t, 19) orelse return null, 10) catch null;
}
fn policyOf(t: []const u8) []const u8 {
    const names = [_][]const u8{ "SCHED_OTHER", "SCHED_FIFO", "SCHED_RR", "SCHED_BATCH", "", "SCHED_IDLE", "SCHED_DEADLINE", "SCHED_EXT" };
    const n = std.fmt.parseInt(usize, statWord(t, 41) orelse return "", 10) catch return "";
    return if (n < names.len) names[n] else "";
}

/// The rest of the line that starts with `name`.
fn after(t: []const u8, name: []const u8) ?[]const u8 {
    var lines = std.mem.splitScalar(u8, t, '\n');
    while (lines.next()) |l| if (std.mem.cutPrefix(u8, l, name)) |v| return std.mem.trim(u8, v, " \t");
    return null;
}

fn groupOf(t: []const u8) []const u8 {
    return after(t, "0::") orelse "";
}

/// "max", or a number.
fn valueOf(t: []const u8) ?u64 {
    if (std.mem.eql(u8, t, "max") or std.mem.eql(u8, t, "unlimited")) return Linux.unlimited;
    return std.fmt.parseInt(u64, t, 10) catch null;
}

/// "50000 100000": half of one processor thread.
fn quotaOf(t: []const u8) ?u64 {
    var w = std.mem.tokenizeAny(u8, t, " \n");
    const part = valueOf(w.next() orelse return null) orelse return null;
    if (part == Linux.unlimited) return part;
    const of = valueOf(w.next() orelse return null) orelse return null;
    return if (of == 0) null else part *| 100 / of;
}

fn limitOf(t: []const u8, name: []const u8) ?[2]u64 {
    var w = std.mem.tokenizeScalar(u8, after(t, name) orelse return null, ' ');
    return .{ valueOf(w.next() orelse return null) orelse return null, valueOf(w.next() orelse return null) orelse return null };
}

pub const Address = struct {
    bytes: [16]u8,
    v4: bool,
    port: u16,

    /// "0701A8C0:01BB": each four bytes in this processor's order.
    fn parse(t: []const u8) ?Address {
        const host, const port = std.mem.cutScalar(u8, t, ':') orelse return null;
        if (host.len != 8 and host.len != 32) return null;
        var x: Address = .{ .bytes = @splat(0), .v4 = host.len == 8, .port = std.fmt.parseInt(u16, port, 16) catch return null };
        for (0..host.len / 8) |i| {
            const word = std.fmt.parseInt(u32, host[i * 8 ..][0..8], 16) catch return null;
            x.bytes[i * 4 ..][0..4].* = std.mem.toBytes(word);
        }
        // IPv4 through an IPv6 socket.
        if (!x.v4 and std.mem.allEqual(u8, x.bytes[0..10], 0) and x.bytes[10] == 0xff and x.bytes[11] == 0xff) {
            x.bytes[0..4].* = x.bytes[12..16].*;
            x.v4 = true;
        }
        return x;
    }

    /// This PC itself.
    pub fn isHere(x: Address) bool {
        return if (x.v4) x.bytes[0] == 127 else std.mem.allEqual(u8, x.bytes[0..15], 0) and x.bytes[15] == 1;
    }
    pub fn words(x: Address, buf: *[64]u8) []const u8 {
        const all = x.bytes[0..if (x.v4) 4 else 16];
        // Nobody.
        if (x.port == 0 and std.mem.allEqual(u8, all, 0)) return "";
        var w: std.Io.Writer = .fixed(buf);
        x.write(&w) catch unreachable;
        return w.buffered();
    }
    fn write(x: Address, w: *std.Io.Writer) std.Io.Writer.Error!void {
        if (x.v4) return w.print("{d}.{d}.{d}.{d}:{d}", .{ x.bytes[0], x.bytes[1], x.bytes[2], x.bytes[3], x.port });
        // The longest row of zeros, two or more, is left out.
        var gap: [2]usize = .{ 8, 0 };
        var i: usize = 0;
        while (i < 8) {
            var n: usize = 0;
            while (i + n < 8 and x.group(i + n) == 0) n += 1;
            if (n >= 2 and n > gap[1]) gap = .{ i, n };
            i += @max(1, n);
        }
        try w.writeByte('[');
        i = 0;
        while (i < 8) {
            if (i == gap[0]) {
                try w.writeAll("::");
                i += gap[1];
                continue;
            }
            if (i > 0 and i != gap[0] + gap[1]) try w.writeByte(':');
            try w.print("{x}", .{x.group(i)});
            i += 1;
        }
        try w.print("]:{d}", .{x.port});
    }
    fn group(x: Address, i: usize) u16 {
        return std.mem.readInt(u16, x.bytes[i * 2 ..][0..2], .big);
    }
};

pub const Connection = struct { udp: bool, state: Link.State, inode: u64, local: Address, remote: Address };

/// A line of /proc/net/tcp or udp.
pub fn connection(l: []const u8, udp: bool) ?Connection {
    // sl local remote st tx:rx tr:when retrnsmt uid timeout inode
    var w = std.mem.tokenizeScalar(u8, l, ' ');
    _ = w.next();
    const local = Address.parse(w.next() orelse return null) orelse return null;
    const remote = Address.parse(w.next() orelse return null) orelse return null;
    const st = std.fmt.parseInt(u8, w.next() orelse return null, 16) catch return null;
    for (0..5) |_| _ = w.next();
    const inode = std.fmt.parseInt(u64, w.next() orelse return null, 10) catch return null;
    if (inode == 0) return null; // nobody's any more
    const state: Link.State = switch (st) {
        1 => .established,
        2, 3, 12 => .connecting,
        10 => .listening,
        7 => if (udp) .open else .closing,
        else => .closing,
    };
    return .{ .udp = udp, .state = state, .inode = inode, .local = local, .remote = remote };
}

/// What each thread used between two looks, and the order they had: the busiest first, as it was
/// when the first look was taken. New ones come last.
pub fn follow(old: *const Detail, new: *Detail, a: Allocator) error{OutOfMemory}!void {
    board.follow(&old.hard, &new.hard, new.at -| old.at);
    if (new.threads.len == 0) return;
    const secs = @as(f64, @floatFromInt(new.at -| old.at));
    var places: std.AutoHashMapUnmanaged(u32, u32) = .empty;
    defer places.deinit(a);
    for (old.threads, 0..) |t, i| try places.put(a, t.id, @intCast(i));
    for (new.threads) |*t| {
        const was = old.threads[places.get(t.id) orelse continue];
        if (secs > 0) t.cpu = @floatCast(100 * @as(f64, @floatFromInt(t.used -| was.used)) / secs);
    }
    std.mem.sort(Thread, new.threads, places, struct {
        fn before(p: std.AutoHashMapUnmanaged(u32, u32), x: Thread, y: Thread) bool {
            const px = p.get(x.id) orelse std.math.maxInt(u32);
            const py = p.get(y.id) orelse std.math.maxInt(u32);
            return if (px != py) px < py else x.id < y.id;
        }
    }.before);
}

// ── the same with the administrator's rights ────────────────────────────────────────────────

const Question = extern struct { part: u32, count: u32 };
const most_pids = 64 << 10;
/// Bytes.
const most_answer = 32 << 20;

/// Reads for a Watchtower that may not, until the other end of `fd` is closed: `keeper.zig`.
pub fn serve(gpa: Allocator, fd: sys.fd_t, roots: facts.Roots) void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    while (true) {
        _ = arena.reset(.{ .retain_with_limit = 1 << 20 });
        answer(arena.allocator(), fd, roots) catch return;
    }
}

fn answer(a: Allocator, fd: sys.fd_t, roots: facts.Roots) !void {
    var q: Question = undefined;
    try whole(fd, std.mem.asBytes(&q), null);
    if (q.count > most_pids or q.part > std.math.maxInt(u8)) return error.Rubbish;
    const part = std.enums.fromInt(Part, q.part) orelse return error.Rubbish;
    const pids = try a.alloc(u32, q.count);
    try whole(fd, std.mem.sliceAsBytes(pids), null);
    var out: std.ArrayList(u8) = .empty;
    try out.appendNTimes(a, 0, 4);
    try wire.put(&out, a, try read(a, roots, pids, part));
    std.mem.writeInt(u32, out.items[0..4], @intCast(out.items.len - 4), .little);
    try sys.writeAll(fd, out.items);
}

/// Has the one at the other end of `fd` read, and waits for what it says.
fn askOther(a: Allocator, fd: sys.fd_t, pids: []const u32, part: Part, stop: *const std.atomic.Value(bool)) !Detail {
    if (pids.len > most_pids) return error.TooMany;
    try send(fd, std.mem.asBytes(&Question{ .part = @backingInt(part), .count = @intCast(pids.len) }));
    try send(fd, std.mem.sliceAsBytes(pids));
    var len: [4]u8 = undefined;
    try whole(fd, &len, stop);
    const n = std.mem.readInt(u32, &len, .little);
    if (n > most_answer) return error.Rubbish;
    const got = try a.alloc(u8, n);
    try whole(fd, got, stop);
    var r: wire.Reader = .{ .left = got, .a = a };
    const d = try r.get(Detail);
    if (r.left.len != 0 or d.part != part) return error.Rubbish;
    return d;
}

/// The one with the administrator's rights, while there is one.
pub const Other = struct {
    fd: *sys.fd_t,
    stop: *const std.atomic.Value(bool),

    /// Null when it is gone, for good then.
    pub fn ask(o: Other, a: Allocator, pids: []const u32, part: Part) ?Detail {
        return askOther(a, o.fd.*, pids, part, o.stop) catch {
            sys.close(o.fd.*);
            o.fd.* = -1;
            return null;
        };
    }
};

/// To a line whose other end has died a write would end Watchtower as well.
fn send(fd: sys.fd_t, all: []const u8) !void {
    var left = all;
    while (left.len > 0) {
        const n = sys.check(linux.sendto(fd, left.ptr, left.len, linux.MSG.NOSIGNAL, null, 0)) catch |e| switch (e) {
            error.Interrupted => continue,
            error.WouldBlock => {
                var fds = [_]linux.pollfd{.{ .fd = fd, .events = linux.POLL.OUT, .revents = 0 }};
                sys.poll(&fds, patience) catch {};
                if (fds[0].revents == 0) return error.Silent;
                continue;
            },
            else => return e,
        };
        left = left[n..];
    }
}

/// Fills `to`. With `stop` it gives up when that is set, or when nothing comes for long.
fn whole(fd: sys.fd_t, to: []u8, stop: ?*const std.atomic.Value(bool)) !void {
    var have: usize = 0;
    var last = sys.monoNs();
    while (have < to.len) {
        const n = sys.read(fd, to[have..]) catch |e| switch (e) {
            error.Interrupted => continue,
            error.WouldBlock => {
                const s = stop orelse return e;
                if (s.load(.acquire)) return error.Stopped;
                if (sys.monoNs() - last > patience) return error.Silent;
                var fds = [_]linux.pollfd{.{ .fd = fd, .events = linux.POLL.IN, .revents = 0 }};
                sys.poll(&fds, 100 * std.time.ns_per_ms) catch {};
                continue;
            },
            else => return e,
        };
        if (n == 0) return error.Ended;
        have += n;
        last = sys.monoNs();
    }
}
const patience = 5 * std.time.ns_per_s;

/// Who is looked at, and which part. `key` comes back with the answer.
pub const Ask = struct { key: u64, pids: []const u32, part: Part };

/// A `Detail` and the memory it is in.
pub const Look = struct {
    arena: std.heap.ArenaAllocator,
    key: u64 = 0,
    detail: Detail = .{},

    pub fn clear(l: *Look) void {
        _ = l.arena.reset(.free_all);
        l.detail = .{};
        l.key = 0;
    }
};

/// Reads what is asked for, at once and then once a second, on a thread of its own. The thread
/// begins with the first question and sleeps while there is none.
pub const Worker = struct {
    gpa: Allocator,
    roots: facts.Roots,
    mutex: zui.os.Mutex = .{},
    /// Under `mutex`: the question, and an answer not yet taken.
    key: u64 = 0,
    pids: std.ArrayList(u32) = .empty,
    part: Part = .overview,
    done: Look,
    fresh: bool = false,
    ready: zui.os.sync.Bell,
    /// The question changed, or it is time to stop.
    asked: zui.os.sync.Bell,
    stop: std.atomic.Value(bool) = .init(false),
    thread: ?std.Thread = null,
    /// A line to one that may read what Linux keeps from us, not yet taken by the thread.
    given: std.atomic.Value(sys.fd_t) = .init(-1),
    /// Looks taken, for the tests.
    looks: std.atomic.Value(u32) = .init(0),
    /// Where the desktop is, for what only it knows. Null: that isn't asked.
    env: ?sys.Environ = null,
    startup: ?*const autostart.Folders = null,

    pub fn init(gpa: Allocator, roots: facts.Roots) !Worker {
        const ready: zui.os.sync.Bell = try .open();
        errdefer ready.close();
        return .{ .gpa = gpa, .roots = roots, .done = .{ .arena = .init(gpa) }, .ready = ready, .asked = try .open() };
    }

    pub fn deinit(w: *Worker) void {
        w.stop.store(true, .release);
        w.asked.ring();
        if (w.thread) |t| t.join();
        const fd = w.given.load(.acquire);
        if (fd >= 0) sys.close(fd);
        w.pids.deinit(w.gpa);
        w.done.arena.deinit();
        w.ready.close();
        w.asked.close();
    }

    /// What to read from now on; null for nothing.
    pub fn want(w: *Worker, ask: ?Ask) !void {
        const q = ask orelse Ask{ .key = 0, .pids = &.{}, .part = .overview };
        {
            w.mutex.lock();
            defer w.mutex.unlock();
            const new = q.key != w.key;
            const now = new or q.part != w.part;
            if (!now and std.mem.eql(u32, q.pids, w.pids.items)) return;
            w.pids.clearRetainingCapacity();
            try w.pids.appendSlice(w.gpa, q.pids);
            w.key = q.key;
            w.part = q.part;
            if (!now) return; // in the next look
            if (new) {
                w.done.clear();
                w.fresh = false;
            }
        }
        if (w.thread == null) {
            if (ask == null) return;
            // Linux may have none to spare just now: the next call tries again.
            errdefer w.key = 0;
            w.thread = try std.Thread.spawn(.{ .stack_size = 512 << 10 }, run, .{w});
        }
        w.asked.ring();
    }

    /// Something was changed: look again now.
    pub fn again(w: *Worker) void {
        w.asked.ring();
    }

    /// From now on `serve`, at the other end of `fd`, reads what is refused here. The line is ours.
    pub fn give(w: *Worker, fd: sys.fd_t) void {
        const old = w.given.swap(fd, .acq_rel);
        if (old >= 0) sys.close(old);
        w.asked.ring();
    }

    /// Puts the newest answer into `to` and gives what was there back to be written over. False when
    /// there is none.
    pub fn take(w: *Worker, to: *Look) bool {
        w.mutex.lock();
        defer w.mutex.unlock();
        if (!w.fresh) return false;
        w.fresh = false;
        std.mem.swap(Look, to, &w.done);
        return true;
    }

    fn run(w: *Worker) void {
        var mine: Look = .{ .arena = .init(w.gpa) };
        defer mine.arena.deinit();
        var pids: std.ArrayList(u32) = .empty;
        defer pids.deinit(w.gpa);
        var key: u64 = 0;
        var part: Part = .overview;
        var next: ?u64 = null;
        var other: sys.fd_t = -1;
        defer if (other >= 0) sys.close(other);
        var tools: Tools = undefined;
        tools = .{ .board = .init(w.gpa, w.env, w.roots), .units = undefined, .startup = w.startup };
        tools.board.system.stop = &w.stop;
        tools.units = .init(w.gpa, w.env, &tools.board.system);
        tools.units.session.stop = &w.stop;
        defer tools.board.deinit();
        defer tools.units.deinit();
        while (true) {
            const now = sys.monoNs();
            if (next == null or now < next.?) {
                var fds = [_]linux.pollfd{.{ .fd = w.asked.fd, .events = linux.POLL.IN, .revents = 0 }};
                sys.poll(&fds, if (next) |t| t - now else null) catch {};
                if (w.stop.load(.acquire)) return;
                if (fds[0].revents == 0) continue;
                _ = w.asked.take();
                next = now;
            }
            w.mutex.lock();
            const first = key != w.key or part != w.part;
            key = w.key;
            part = w.part;
            pids.clearRetainingCapacity();
            const got = pids.appendSlice(w.gpa, w.pids.items);
            w.mutex.unlock();
            if (key == 0) {
                // Closed: nothing is read, and nothing kept.
                mine.clear();
                zui.os.crew.releaseStack();
                next = null;
                continue;
            }
            const from = sys.monoNs();
            _ = mine.arena.reset(.retain_capacity);
            mine.key = key;
            const new = w.given.swap(-1, .acq_rel);
            if (new >= 0) {
                if (other >= 0) sys.close(other);
                other = new;
            }
            const near = part.near();
            const with: ?Other = if (other >= 0) .{ .fd = &other, .stop = &w.stop } else null;
            const a = mine.arena.allocator();
            mine.detail = if (got) |_| (if (near) read(a, w.roots, pids.items, part) else tools.read(a, pids.items, part, with)) catch .{ .part = part } else |_| .{ .part = part };
            // What may be changed is about our own rights, not about its.
            if (near and part != .control and mine.detail.refused.any()) if (with) |o| if (o.ask(a, pids.items, part)) |d| {
                mine.detail = d;
            };
            _ = w.looks.fetchAdd(1, .monotonic);
            w.mutex.lock();
            const still = key == w.key;
            if (still) {
                std.mem.swap(Look, &mine, &w.done);
                w.fresh = true;
            }
            w.mutex.unlock();
            if (still) w.ready.ring();
            // What takes two looks is there sooner; what takes long is looked at less often.
            const took = sys.monoNs() - from;
            const gap: u64 = if (first and part.hasty()) 400 * std.time.ns_per_ms else if (part == .services or part == .startup) 3 * std.time.ns_per_s else std.time.ns_per_s;
            // Once in a while a look at the services takes long; that says nothing of the next one.
            const long = part == .services and tools.units.searched;
            next = from + if (long) took + gap else @max(gap, 20 * took);
        }
    }
};

/// What the looks at the whole PC keep from one to the next.
const Tools = struct {
    board: board.Board,
    units: units.Units,
    startup: ?*const autostart.Folders,
    /// It takes a while to find out, and seldom changes: asked for only now and then.
    about: About = .{},
    about_at: ?u64 = null,

    const about_lasts = 20 * std.time.ns_per_s;

    fn read(t: *Tools, a: Allocator, pids: []const u32, part: Part, other: ?Other) error{OutOfMemory}!Detail {
        var d: Detail = .{ .part = part, .at = sys.monoNs() };
        switch (part) {
            .pc => {
                d.hard = try t.board.glance(a);
                d.boot = t.units.bootTime();
                if (t.about_at == null or d.at -| t.about_at.? > about_lasts) {
                    t.about_at = d.at;
                    t.about = .{};
                    if (try t.units.count(a)) |n| {
                        t.about.running = n.running;
                        t.about.failed = n.failed;
                    }
                    if (t.startup) |f| {
                        t.about.at_login = 0;
                        for (try f.list(a)) |e| t.about.at_login.? += @intFromBool(e.on);
                    }
                }
                d.about = t.about;
            },
            .cpu => d.hard = try t.board.cpu(a),
            .mem => d.hard = try t.board.memory(a),
            .gpu => d.hard = try t.board.graphics(a),
            .disk => d.hard = try t.board.disk(a),
            .net => return t.board.network(a, pids, other),
            .services => {
                d.services = try t.units.list(a);
                d.silent = t.units.silent;
            },
            .startup => {
                if (t.startup) |f| d.startup = try f.list(a);
                d.boot = t.units.bootTime();
            },
            else => {},
        }
        return d;
    }
};

const testing = std.testing;

/// A made-up /proc and /sys.
const Fake = struct {
    root: sys.Path,
    arena: std.heap.ArenaAllocator,

    fn make(name: []const u8) !Fake {
        return .{ .root = try zui.os.private_file.testing_dir.make(name), .arena = .init(testing.allocator) };
    }
    fn deinit(f: *Fake) void {
        zui.os.private_file.testing_dir.removeTree(f.root.slice()) catch {};
        f.arena.deinit();
    }
    fn put(f: *const Fake, rel: []const u8, data: []const u8) !void {
        const p = try sys.Path.join(&.{ f.root.slice(), rel });
        try sys.makePath(p.parent().?, 0o700);
        try zui.os.private_file.replaceQuick(p.slice(), data);
    }
    fn link(f: *const Fake, rel: []const u8, to: [*:0]const u8) !void {
        const p = try sys.Path.join(&.{ f.root.slice(), rel });
        try sys.makePath(p.parent().?, 0o700);
        _ = try sys.check(linux.symlink(to, p.z()));
    }
    /// Nobody may read it, as with another user's.
    fn lock(f: *const Fake, rel: []const u8, on: bool) !void {
        const p = try sys.Path.join(&.{ f.root.slice(), rel });
        _ = try sys.check(linux.fchmodat(linux.AT.FDCWD, p.z(), if (on) 0 else 0o700));
    }
    fn look(f: *Fake, pids: []const u32, part: Part) !Detail {
        const a = f.arena.allocator();
        return read(a, .{ .proc = try a.print("{s}/proc", .{f.root.slice()}), .sys = try a.print("{s}/sys", .{f.root.slice()}) }, pids, part);
    }
    fn stat(f: *const Fake, pid: u32, name: []const u8, parent: u32, nice: i8, policy: u8) !void {
        var p: [80]u8 = undefined;
        var b: [400]u8 = undefined;
        // The third word is the state, the 19th nice, the 22nd the start, the 41st the policy.
        try f.put(try std.fmt.bufPrint(&p, "proc/{d}/stat", .{pid}), try std.fmt.bufPrint(&b, "{d} ({s}) S {d} 5 5 0 -1 64 0 0 0 0 7 8 0 0 20 {d} 1 0 100 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 17 3 0 {d} 0 0\n", .{ pid, name, parent, nice, policy }));
        try f.put(try std.fmt.bufPrint(&p, "proc/{d}/comm", .{pid}), try std.fmt.bufPrint(&b, "{s}\n", .{name}));
        try f.put(try std.fmt.bufPrint(&p, "proc/{d}/io", .{pid}), "read_bytes: 5\n");
    }
};

test "overview: the command line whole, and a parent whose name is no help" {
    var f: Fake = try .make("watchtower-detail-1");
    defer f.deinit();
    try f.stat(70, "a) S (b c", 1, 0, 0);
    try f.stat(71, "notes", 70, 0, 0);
    try f.put("proc/71/cmdline", "/usr/bin/notes\x00--page\x00two words\nand more\x00\x00\x00");
    var d = try f.look(&.{71}, .overview);
    try testing.expectEqualStrings("a) S (b c", d.parent);
    try testing.expectEqualStrings("/usr/bin/notes --page two words and more", d.cmd);
    try testing.expectEqual(d.cmd.len, d.cmd_len);
    try testing.expect(!d.refused.any());

    // One of 100 KB says how long it is.
    const long = try f.arena.allocator().alloc(u8, 100_000);
    @memset(long, 'x');
    try f.put("proc/71/cmdline", long);
    d = try f.look(&.{71}, .overview);
    try testing.expectEqual(@as(usize, most_cmd), d.cmd.len);
    try testing.expectEqual(@as(usize, 100_000), d.cmd_len);

    // Its disk use is kept from us.
    try f.lock("proc/71/io", true);
    d = try f.look(&.{71}, .overview);
    try testing.expect(d.refused.all());
    // It ended.
    d = try f.look(&.{999}, .overview);
    try testing.expectEqualStrings("", d.cmd);
    try testing.expect(!d.refused.any());
}

test "threads: the busiest first, and that order stays" {
    var f: Fake = try .make("watchtower-detail-2");
    defer f.deinit();
    try f.stat(80, "notes", 1, 0, 0);
    for ([_][2][]const u8{ .{ "80", "notes" }, .{ "81", "io) (worker" }, .{ "82", "drawing" } }, [_][]const u8{ "500 1 2\n", "9000 1 2\n", "200 1 2\n" }) |t, used| {
        var p: [80]u8 = undefined;
        try f.put(try std.fmt.bufPrint(&p, "proc/80/task/{s}/comm", .{t[0]}), t[1]);
        try f.put(try std.fmt.bufPrint(&p, "proc/80/task/{s}/schedstat", .{t[0]}), used);
    }
    // One that ends just now has a folder with nothing in it.
    try f.put("proc/80/task/83/x", "");
    var one = try f.look(&.{80}, .threads);
    try testing.expectEqual(@as(usize, 3), one.threads.len);
    try testing.expectEqualStrings("io) (worker", one.threads[0].name);
    try testing.expect(std.math.isNan(one.threads[0].cpu));
    one.at = 1000;
    // The last one has done most by now, and there is a new one.
    try f.put("proc/80/task/82/schedstat", "99200 1 2\n");
    try f.put("proc/80/task/70/comm", "new\n");
    try f.put("proc/80/task/70/schedstat", "999999 1 2\n");
    var two = try f.look(&.{80}, .threads);
    two.at = 1000 + 198_000;
    try follow(&one, &two, testing.allocator);
    const want = [_]u32{ 81, 80, 82, 70 };
    for (want, two.threads) |id, t| try testing.expectEqual(id, t.id);
    try testing.expectApproxEqAbs(@as(f32, 50), two.threads[2].cpu, 0.01);
    try testing.expectEqual(@as(f32, 0), two.threads[0].cpu);
}

test "files: each once, pipes and connections counted, the last of thousands only counted" {
    var f: Fake = try .make("watchtower-detail-3");
    defer f.deinit();
    try f.link("proc/90/fd/0", "/dev/null");
    try f.link("proc/90/fd/1", "/dev/null");
    try f.link("proc/90/fd/12", "/srv/made-up/a file");
    try f.link("proc/90/fd/3", "pipe:[77]");
    try f.link("proc/90/fd/4", "socket:[78]");
    try f.link("proc/90/fd/2", "anon_inode:[eventpoll]");
    try f.link("proc/91/fd/7", "/srv/made-up/a file");
    try f.link("proc/91/fd/8", "/srv/made-up/another");
    var d = try f.look(&.{90}, .files);
    try testing.expectEqual(@as(usize, 3), d.files.len);
    try testing.expectEqualStrings("/dev/null", d.files[0].path);
    try testing.expectEqual(@as(u32, 2), d.files[0].times);
    try testing.expectEqual(@as(u32, 12), d.files[2].fd);
    try testing.expectEqual([2]u32{ 1, 1 }, [2]u32{ d.pipes, d.sockets });
    // Two processes, and one that has ended.
    d = try f.look(&.{ 90, 91, 92 }, .files);
    try testing.expectEqual(@as(usize, 4), d.files.len);
    try testing.expectEqualStrings("/srv/made-up/a file", d.files[1].path);
    try testing.expectEqual(@as(u32, 2), d.files[1].times);
    try testing.expectEqualStrings("anon_inode:[eventpoll]", d.files[3].path);
    try testing.expect(!d.refused.any() and d.refused.of == 2);

    // One is kept from us: the other's still show.
    try f.put("proc/90/status", "Name:\tx\nUid:\t0\t0\t0\t0\n");
    try f.lock("proc/90/fd", true);
    defer f.lock("proc/90/fd", false) catch {};
    d = try f.look(&.{ 90, 91 }, .files);
    try testing.expectEqual(Refused{ .count = 1, .of = 2, .other = true }, d.refused);
    try testing.expect(!d.refused.all());
    try testing.expectEqual(@as(usize, 2), d.files.len);

    for (0..most_files + 40) |i| {
        var p: [80]u8 = undefined;
        var to: [80]u8 = undefined;
        try f.link(try std.fmt.bufPrint(&p, "proc/93/fd/{d}", .{i}), try std.fmt.bufPrintSentinel(&to, "/srv/made-up/{d}", .{i}, 0));
    }
    d = try f.look(&.{93}, .files);
    try testing.expectEqual(@as(usize, most_files), d.files.len);
    try testing.expectEqual(@as(u32, 40), d.more_files);
}

test "sockets: both kinds of address, and only the process's own" {
    var f: Fake = try .make("watchtower-detail-4");
    defer f.deinit();
    const inodes = [_]u32{ 500, 401, 402, 403, 404, 405, 600, 601 };
    for (inodes, 3..) |n, i| {
        var p: [80]u8 = undefined;
        var to: [80]u8 = undefined;
        try f.link(try std.fmt.bufPrint(&p, "proc/60/fd/{d}", .{i}), try std.fmt.bufPrintSentinel(&to, "socket:[{d}]", .{n}, 0));
    }
    try f.link("proc/60/ns/net", "net:[1]");
    try f.link("proc/61/ns/net", "net:[2]");
    try f.link("proc/61/fd/3", "socket:[401]");
    const head = "  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode\n";
    const rest = " 00000000:00000000 00:00000000 00000000  1000        0 ";
    try f.put("proc/60/net/tcp", head ++
        "   0: 070200C0:C350 010200C0:01BB 01" ++ rest ++ "500 1 0 20 4 30 10 -1\n" ++
        "   1: 00000000:0050 00000000:0000 0A" ++ rest ++ "401 1 0 100 0 0 10 0\n" ++
        "   2: 070200C0:C351 010200C0:01BB 01" ++ rest ++ "999 1 0 20 4 30 10 -1\n" ++
        "   3: 070200C0:C352 010200C0:01BB 06" ++ rest ++ "0 1 0\n   4: broken\n");
    try f.put("proc/60/net/tcp6", head ++
        "   0: B80D0120000000000000000001000000:C353 B80D0120000000000100000002000000:0050 02" ++ rest ++ "402 1 0\n" ++
        "   1: 0000000000000000FFFF0000070200C0:C354 0000000000000000FFFF0000010200C0:01BB 08" ++ rest ++ "403 1 0\n");
    try f.put("proc/60/net/udp", head ++ "  12: 00000000:14E9 00000000:0000 07" ++ rest ++ "404 2 0 0\n");
    try f.put("proc/60/net/udp6", head ++ "  12: 00000000000000000000000001000000:14E9 00000000000000000000000000000000:0000 07" ++ rest ++ "405 2 0 0\n");
    try f.put("proc/60/net/unix", "Num       RefCount Protocol Flags    Type St Inode Path\n0000: 00000003 00000000 00000000 0001 03 600\n0000: 00000003 00000000 00000000 0001 03 601 /run/made-up/a bus\n0000: 00000003 00000000 00000000 0001 03 602 /run/other\n");
    // A network of its own: the same number is another connection.
    try f.put("proc/61/net/tcp", head ++ "   0: 080200C0:C350 010200C0:01BB 01" ++ rest ++ "401 1 0\n");
    var d = try f.look(&.{60}, .sockets);
    const want = [_]struct { []const u8, []const u8, Link.State, bool }{
        .{ "0.0.0.0:80", "", .listening, false },
        .{ "[2001:db8::1]:50003", "[2001:db8::1:0:2]:80", .connecting, false },
        .{ "192.0.2.7:50004", "192.0.2.1:443", .closing, false },
        .{ "0.0.0.0:5353", "", .open, true },
        .{ "[::1]:5353", "", .open, true },
        .{ "192.0.2.7:50000", "192.0.2.1:443", .established, false },
    };
    try testing.expectEqual(want.len, d.links.len);
    for (want, d.links) |x, l| {
        try testing.expectEqualStrings(x[0], l.local);
        try testing.expectEqualStrings(x[1], l.remote);
        try testing.expectEqual(x[2], l.state);
        try testing.expectEqual(x[3], l.udp);
    }
    try testing.expectEqual(@as(u32, 2), d.unix);
    try testing.expectEqualStrings("/run/made-up/a bus", d.unix_names[0]);
    d = try f.look(&.{ 60, 61 }, .sockets);
    try testing.expectEqual(want.len + 1, d.links.len);
}

test "a connection that Linux tells of twice is one" {
    var f: Fake = try .make("watchtower-detail-9");
    defer f.deinit();
    try f.link("proc/30/fd/3", "socket:[500]");
    try f.link("proc/30/fd/4", "socket:[501]");
    const rest = " 00000000:00000000 00:00000000 00000000  1000        0 ";
    const one = "   0: 070200C0:C350 010200C0:01BB 01" ++ rest ++ "500 1\n";
    try f.put("proc/30/net/tcp", "  sl  local\n" ++ one ++ "   1: 070200C0:C351 010200C0:01BB 01" ++ rest ++ "501 1\n" ++ one);
    const d = try f.look(&.{30}, .sockets);
    try testing.expectEqual(@as(usize, 2), d.links.len);
    try testing.expect(d.links[0].inode == 500 and d.links[1].inode == 501);
}

test "a long table is read through a small buffer" {
    var f: Fake = try .make("watchtower-detail-5");
    defer f.deinit();
    const a = f.arena.allocator();
    var w: std.Io.Writer.Allocating = .init(a);
    for (0..500) |i| try w.writer.print("line {d}\n", .{i});
    try w.writer.writeAll("no end");
    try f.put("long", w.written());
    var buf: [32]u8 = undefined;
    var l = Lines.of(&buf, "{s}/long", .{f.root.slice()}).?;
    defer l.close();
    var n: usize = 0;
    while (l.next()) |x| : (n += 1) try testing.expectEqualStrings(try a.print("line {d}", .{n}), x);
    try testing.expectEqual(@as(usize, 500), n);
}

test "Linux's own numbers, of one process and of two" {
    var f: Fake = try .make("watchtower-detail-6");
    defer f.deinit();
    for ([_]u32{ 40, 41 }) |pid| {
        var p: [80]u8 = undefined;
        try f.stat(pid, "x", 1, 0, if (pid == 40) 0 else 3);
        try f.put(try std.fmt.bufPrint(&p, "proc/{d}/status", .{pid}), "Name:\tx\nUid:\t0\t0\nVmRSS:\t    2048 kB\nVmSwap:\t      4 kB\nCpus_allowed:\tff\nCpus_allowed_list:\t0-7\n");
        try f.put(try std.fmt.bufPrint(&p, "proc/{d}/smaps_rollup", .{pid}), "1-2 ---p 0 00:00 0 [rollup]\nRss: 2048 kB\nPss: 1000 kB\nPss_Dirty: 9 kB\n");
        try f.put(try std.fmt.bufPrint(&p, "proc/{d}/cgroup", .{pid}), if (pid == 40) "0::/made.slice/up.scope\n" else "0::/other\n");
        try f.link(try std.fmt.bufPrint(&p, "proc/{d}/fd/0", .{pid}), "/dev/null");
    }
    try f.put("proc/40/wchan", "ep_poll");
    try f.put("proc/40/limits", "Limit    Soft Limit  Hard Limit  Units\nMax open files            1024                 524288               files\nMax nice priority         0                    0\n");
    try f.put("proc/40/task/40/status", "voluntary_ctxt_switches:\t10\nnonvoluntary_ctxt_switches:\t2\n");
    try f.put("proc/40/task/44/status", "voluntary_ctxt_switches:\t5\nnonvoluntary_ctxt_switches:\t1\n");
    const g = "sys/fs/cgroup/made.slice/up.scope/";
    try f.put(g ++ "cpu.max", "150000 100000\n");
    try f.put(g ++ "cpu.weight", "100\n");
    try f.put(g ++ "memory.current", "4096\n");
    try f.put(g ++ "memory.max", "max\n");
    try f.put(g ++ "pids.current", "12\n");
    try f.put(g ++ "memory.events", "low 0\noom 9\noom_kill 3\noom_group_kill 4\n");
    var l = (try f.look(&.{40}, .linux)).linux;
    try testing.expectEqual(@as(?u64, 2 << 20), l.rss);
    try testing.expectEqual(@as(?u64, 1000 << 10), l.pss);
    try testing.expectEqual(@as(?u64, 4 << 10), l.swap);
    try testing.expectEqualStrings("SCHED_OTHER", l.policy);
    try testing.expectEqualStrings("0-7", l.cpus);
    try testing.expectEqualStrings("ep_poll", l.wait);
    try testing.expectEqual(@as(?u32, 1), l.fds);
    try testing.expectEqual([2]u64{ 1024, 524288 }, l.limit.?);
    try testing.expectEqual([2]u64{ 15, 3 }, l.switches.?);
    try testing.expectEqualStrings("/made.slice/up.scope", l.group);
    try testing.expectEqual(@as(?u64, 150), l.quota);
    try testing.expectEqual(@as(?u64, Linux.unlimited), l.group_limit);
    try testing.expectEqual(@as(?u64, 4096), l.group_memory);
    try testing.expectEqual(@as(?u64, 12), l.tasks);
    try testing.expectEqual(@as(?u64, 3), l.kills);
    l = (try f.look(&.{ 40, 41 }, .linux)).linux;
    try testing.expectEqual(@as(?u64, 4 << 20), l.rss);
    try testing.expectEqualStrings("", l.policy);
    try testing.expectEqual(@as(u32, 2), l.groups);
    try testing.expectEqual(@as(?[2]u64, null), l.limit);
    // What is kept from us is left out of the sum, and counted.
    try f.lock("proc/41/smaps_rollup", true);
    const d = try f.look(&.{ 40, 41 }, .linux);
    try testing.expectEqual(@as(?u64, 1000 << 10), d.linux.pss);
    try testing.expectEqual(Refused{ .count = 1, .of = 2, .other = true }, d.refused);
    // The first of an app has just ended: what the others have in common still shows.
    l = (try f.look(&.{ 9, 40 }, .linux)).linux;
    try testing.expectEqualStrings("SCHED_OTHER", l.policy);
    try testing.expectEqualStrings("/made.slice/up.scope", l.group);
    // Numbers near the end of what a computer counts to.
    for ([_][]const u8{ "proc/40/status", "proc/41/status" }) |p| try f.put(p, "Uid:\t0\nVmRSS: 18446744073709551615 kB\nVmSwap: 18446744073709551615 kB\n");
    l = (try f.look(&.{ 40, 41 }, .linux)).linux;
    try testing.expectEqual(@as(?u64, std.math.maxInt(u64)), l.rss);
    // Nothing there at all.
    l = (try f.look(&.{9}, .linux)).linux;
    try testing.expectEqual(@as(?u64, null), l.rss);
}

test "how high a priority may go" {
    var f: Fake = try .make("watchtower-detail-7");
    defer f.deinit();
    try f.stat(50, "x) 1 2 3", 1, 5, 0);
    try f.put("proc/self/status", "CapEff:\t0000000000000000\n");
    try f.put("proc/50/limits", "Max nice priority         0                    0\n");
    var d = try f.look(&.{50}, .control);
    try testing.expectEqual(@as(?i8, 5), d.nice);
    try testing.expectEqual(@as(i8, 5), d.lowest);
    try f.put("proc/50/limits", "Max nice priority         25                   30\n");
    d = try f.look(&.{50}, .control);
    try testing.expectEqual(@as(i8, -5), d.lowest);
    try f.put("proc/self/status", "CapEff:\t0000000000800000\n");
    d = try f.look(&.{50}, .control);
    try testing.expectEqual(@as(i8, -20), d.lowest);

    // Another user's can be changed only with admin rights. One that ended doesn't count.
    try testing.expect(!d.refused.any());
    try f.stat(51, "other", 1, 0, 0);
    try f.put("proc/51/status", try f.arena.allocator().print("Name:\tother\nUid:\t{d}\t0\t0\t0\n", .{linux.getuid() + 1}));
    try f.put("proc/50/status", try f.arena.allocator().print("Name:\tx\nUid:\t{d}\t0\t0\t0\n", .{linux.getuid()}));
    d = try f.look(&.{ 50, 51, 52 }, .control);
    try testing.expectEqual(Refused{ .count = 1, .of = 2, .other = true }, d.refused);
    d = try f.look(&.{50}, .control);
    try testing.expect(!d.refused.any());
    try f.put("proc/self/status", "CapEff:\t000001ffffffffff\n");
    d = try f.look(&.{51}, .control);
    try testing.expect(!d.refused.any() and d.refused.of == 1);
}

test "a real process, through the worker's thread, and nothing once nobody asks" {
    const pid = try zui.os.spawn.spawn("/usr/bin/sleep", &.{ "sleep", "30" }, .{ .environ = .{ .block = &.{} } });
    defer {
        zui.os.spawn.kill(pid);
        _ = zui.os.spawn.wait(pid) catch {};
    }
    var w: Worker = try .init(testing.allocator, .{});
    defer w.deinit();
    try w.want(null);
    try testing.expect(w.thread == null);
    var mine: Look = .{ .arena = .init(testing.allocator) };
    defer mine.arena.deinit();
    for (std.enums.values(Part), 1..) |part, key| {
        if (!part.near()) continue;
        try w.want(.{ .key = key, .pids = &.{@intCast(pid)}, .part = part });
        try w.ready.wait();
        _ = w.ready.take();
        try testing.expect(w.take(&mine));
        try testing.expect(!w.take(&mine));
        const d = &mine.detail;
        try testing.expectEqual(key, mine.key);
        try testing.expectEqual(part, d.part);
        try testing.expect(!d.refused.any());
        switch (part) {
            .overview => try testing.expectEqualStrings("sleep 30", d.cmd),
            .threads => try testing.expectEqual(@as(u32, @intCast(pid)), d.threads[0].id),
            .files => try testing.expect(d.files.len + d.pipes + d.sockets > 0),
            .sockets => try testing.expectEqual(@as(usize, 0), d.links.len),
            .linux => {
                try testing.expect(d.linux.rss.? > 0 and d.linux.pss.? > 0 and d.linux.pss.? <= d.linux.rss.?);
                try testing.expect(d.linux.limit.?[0] > 0 and d.linux.switches.?[0] > 0);
            },
            .control => try testing.expect(d.nice.? >= d.lowest),
            else => unreachable,
        }
    }
    // The same one's threads, unfolded: at once, not when the next second is due. And again soon after:
    // what they use takes two looks.
    try w.want(.{ .key = 9, .pids = &.{@intCast(pid)}, .part = .overview });
    try w.ready.wait();
    _ = w.ready.take();
    try w.want(.{ .key = 9, .pids = &.{@intCast(pid)}, .part = .threads });
    var seen: usize = 0;
    for (0..90) |_| {
        if (w.take(&mine) and mine.detail.part == .threads) seen += 1;
        if (seen == 2) break;
        sys.sleepNs(10 * std.time.ns_per_ms);
    }
    try testing.expectEqual(@as(usize, 2), seen);
    try w.want(null);
    sys.sleepNs(50 * std.time.ns_per_ms);
    const looks = w.looks.load(.monotonic);
    sys.sleepNs(1200 * std.time.ns_per_ms);
    try testing.expectEqual(looks, w.looks.load(.monotonic));
}

/// Both ends of a line, ours never waiting.
fn testLine() ![2]sys.fd_t {
    var ends: [2]sys.fd_t = undefined;
    _ = try sys.check(linux.socketpair(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0, &ends));
    _ = try sys.check(linux.fcntl(ends[1], linux.F.SETFL, @as(u32, @bitCast(linux.O{ .NONBLOCK = true }))));
    return ends;
}

test "what is locked here is read by the other one, until that one is gone" {
    const pid = try zui.os.spawn.spawn("/usr/bin/sleep", &.{ "sleep", "30" }, .{ .environ = .{ .block = &.{} } });
    defer {
        zui.os.spawn.kill(pid);
        _ = zui.os.spawn.wait(pid) catch {};
    }
    // Here its files are locked; the other one sees the real ones.
    var f: Fake = try .make("watchtower-detail-8");
    defer f.deinit();
    const a = f.arena.allocator();
    const fd_dir = try a.print("proc/{d}/fd", .{pid});
    try f.stat(@intCast(pid), "sleep", 1, 0, 0);
    try f.link(try a.print("{s}/0", .{fd_dir}), "/dev/made-up");
    try f.lock(fd_dir, true);
    defer f.lock(fd_dir, false) catch {};

    const theirs, const ours = try testLine();
    const t = try std.Thread.spawn(.{}, struct {
        fn run(fd: sys.fd_t) void {
            serve(testing.allocator, fd, .{});
            sys.close(fd);
        }
    }.run, .{theirs});
    var w: Worker = try .init(testing.allocator, .{ .proc = try a.print("{s}/proc", .{f.root.slice()}) });
    var stopped = false;
    defer if (!stopped) w.deinit();
    var mine: Look = .{ .arena = .init(testing.allocator) };
    defer mine.arena.deinit();
    const pids = [_]u32{@intCast(pid)};
    try w.want(.{ .key = 1, .pids = &pids, .part = .files });
    try w.ready.wait();
    _ = w.ready.take();
    try testing.expect(w.take(&mine));
    try testing.expect(mine.detail.refused.all());

    // At once, not when the next second is due.
    const from = sys.monoNs();
    w.give(ours);
    try w.ready.wait();
    _ = w.ready.take();
    try testing.expect(sys.monoNs() - from < 500 * std.time.ns_per_ms);
    try testing.expect(w.take(&mine));
    try testing.expect(!mine.detail.refused.any());
    try testing.expect(mine.detail.files.len + mine.detail.pipes + mine.detail.sockets > 0);

    // The window closes: the other one ends with it.
    stopped = true;
    w.deinit();
    t.join();
}

test "the other one ends, or says nonsense: it is locked again and the reading goes on" {
    var f: Fake = try .make("watchtower-detail-9");
    defer f.deinit();
    const a = f.arena.allocator();
    try f.stat(50, "x", 1, 0, 0);
    try f.link("proc/50/fd/0", "/dev/made-up");
    try f.lock("proc/50/fd", true);
    defer f.lock("proc/50/fd", false) catch {};
    var w: Worker = try .init(testing.allocator, .{ .proc = try a.print("{s}/proc", .{f.root.slice()}) });
    defer w.deinit();
    var mine: Look = .{ .arena = .init(testing.allocator) };
    defer mine.arena.deinit();
    for ([_][]const u8{ "", "\x03\x00\x00\x00abc", "\xff\xff\xff\xff" }, 1..) |says, key| {
        const theirs, const ours = try testLine();
        try sys.writeAll(theirs, says);
        if (says.len == 0) sys.close(theirs);
        defer if (says.len > 0) sys.close(theirs);
        w.give(ours);
        try w.want(.{ .key = key, .pids = &.{50}, .part = .files });
        try w.ready.wait();
        _ = w.ready.take();
        try testing.expect(w.take(&mine));
        try testing.expect(mine.detail.refused.all());
    }
}

test "every part comes through the line as it was read" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const theirs, const ours = try testLine();
    const t = try std.Thread.spawn(.{}, serve, .{ testing.allocator, theirs, facts.Roots{} });
    defer {
        sys.close(ours);
        t.join();
        sys.close(theirs);
    }
    const pids = [_]u32{@intCast(linux.getpid())};
    var stop: std.atomic.Value(bool) = .init(false);
    for (std.enums.values(Part)) |part| {
        const here = try read(a, .{}, &pids, part);
        const d = try askOther(a, ours, &pids, part, &stop);
        try testing.expectEqual(part, d.part);
        try testing.expectEqual(here.refused, d.refused);
        try testing.expectEqualStrings(here.cmd, d.cmd);
        try testing.expectEqualStrings(here.linux.group, d.linux.group);
        try testing.expectEqual(here.nice, d.nice);
        try testing.expectEqual(here.threads.len > 0, d.threads.len > 0);
        try testing.expectEqual(here.files.len, d.files.len);
    }
    // Nobody waits for ever, nor when it is time to stop. Here nobody answers.
    const dumb, const alone = try testLine();
    defer for ([_]sys.fd_t{ dumb, alone }) |fd| sys.close(fd);
    stop.store(true, .release);
    try testing.expectError(error.Stopped, askOther(a, alone, &pids, .overview, &stop));
}

test "no thread to spare when a question comes: the next one gets its answer" {
    var w: Worker = try .init(testing.allocator, .{});
    defer w.deinit();
    const me = [_]u32{@intCast(linux.getpid())};
    const ask: Ask = .{ .key = 7, .pids = &me, .part = .overview };
    var was: linux.rlimit = undefined;
    _ = try sys.check(linux.prlimit(0, .NPROC, null, &was));
    _ = try sys.check(linux.prlimit(0, .NPROC, &.{ .cur = 0, .max = was.max }, null));
    const got = w.want(ask);
    _ = try sys.check(linux.prlimit(0, .NPROC, &was, null));
    // Root always gets one.
    if (got) |_| return error.SkipZigTest else |_| {}
    try w.want(ask);
    try testing.expect(w.thread != null);
    var look: Look = .{ .arena = .init(testing.allocator) };
    defer look.arena.deinit();
    for (0..500) |_| {
        if (w.take(&look)) break;
        sys.sleepNs(10 * std.time.ns_per_ms);
    }
    try testing.expectEqual(@as(u64, 7), look.key);
}
