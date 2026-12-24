//! What `ryo-part` does, apart from the terminal: which program does which job of the desktop, and changing that.
//!
//! A job is a name and the words spoken there (NAME/words.zig). Whoever speaks them can do it, in any language. This
//! person's choice is a link in ~/.local/lib/ryo/parts, called like the program it stands for: `ryo-start` looks there
//! first. No file of settings says it a second time.

const std = @import("std");
const zui = @import("zui");
const line = @import("line");
const start = @import("start");
const sys = zui.os.sys;
const linux = std.os.linux;
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const By = start.words.By;

const ms = std.time.ns_per_ms;

pub const usage =
    \\usage: ryo-part                      the jobs, and which program does each
    \\       ryo-part try JOB PROGRAM      lets PROGRAM do it until you log out
    \\       ryo-part use JOB PROGRAM      lets PROGRAM do it from now on
    \\       ryo-part back JOB             the desktop's own program does it again
    \\       ryo-part --help
    \\PROGRAM is a path, or a word: "ryo-part try sound alsa" takes ryo-sound.alsa.
    \\One that breaks, or doesn't answer, is taken out again by itself.
    \\
;

pub const Todo = union(enum) {
    help,
    list,
    @"try": Choice,
    use: Choice,
    back: []const u8,

    pub const Choice = struct { job: []const u8, program: []const u8 };
};

/// A name becomes part of a path.
pub fn isName(s: []const u8) bool {
    if (s.len == 0 or s.len > 32) return false;
    for (s) |c| if (!std.ascii.isAlphanumeric(c)) return false;
    return true;
}

pub fn arguments(args: []const [:0]const u8) ?Todo {
    const eql = std.mem.eql;
    if (args.len == 0) return .list;
    if (args.len == 1 and (eql(u8, args[0], "--help") or eql(u8, args[0], "-h"))) return .help;
    if (args.len < 2 or !isName(args[1])) return null;
    if (args.len == 2 and eql(u8, args[0], "back")) return .{ .back = args[1] };
    if (args.len != 3) return null;
    const it: Todo.Choice = .{ .job = args[1], .program = args[2] };
    if (std.mem.findScalar(u8, it.program, '/') == null and !isName(it.program)) return null;
    if (eql(u8, args[0], "try")) return .{ .@"try" = it };
    return if (eql(u8, args[0], "use")) .{ .use = it } else null;
}

// ── what there is ────────────────────────────────────────────────────────────────────────────

pub const Job = @FieldType(start.words.Said, "part");
pub const Error = error{ NotThere, Silent, NoFolder, NoJob, NoProgram, Theirs } || sys.Error || error{NameTooLong};

/// A talk with ryo-start.
pub const Talk = struct {
    env: sys.Environ,
    wire: line.Wire,
    jobs: [start.most]Job = undefined,
    len: usize = 0,
    /// So long a new program has to begin and to answer.
    patience: u64 = 5000 * ms,

    pub fn init(gpa: Allocator, env: sys.Environ) Error!Talk {
        const fd = line.place.call(env, start.own) catch |err| return if (err == error.NoFolder) error.NoFolder else error.NotThere;
        var k: Talk = .{ .env = env, .wire = .init(gpa, fd) };
        errdefer k.deinit();
        try k.hear(sys.monoNs() + 2000 * ms);
        return k;
    }
    pub fn deinit(k: *Talk) void {
        k.wire.deinit();
    }

    /// All jobs as they are, the next time that is said.
    fn hear(k: *Talk, until: u64) Error!void {
        var n: usize = 0;
        while (true) {
            while (k.wire.next()) |l| switch (line.read(start.words.Said, l) catch continue) {
                .done => {
                    k.len = n;
                    return;
                },
                .part => |p| if (n < k.jobs.len) {
                    k.jobs[n] = p;
                    n += 1;
                },
            };
            if (k.wire.closed or !readable(k.wire.fd, until)) return error.Silent;
            _ = k.wire.fill();
        }
    }

    pub fn job(k: *Talk, name: []const u8) Error!*Job {
        return for (k.jobs[0..k.len]) |*j| {
            if (std.mem.eql(u8, j.name.slice(), name)) break j;
        } else error.NoJob;
    }

    /// The folder ours are in: where one of them is.
    fn ours(k: *Talk) ?[]const u8 {
        return for (k.jobs[0..k.len]) |*j| {
            if (j.by == .ours) break std.fs.path.dirname(j.program.slice());
        } else null;
    }

    /// The program somebody means, as a whole path.
    pub fn find(k: *Talk, it: Todo.Choice) Error!sys.Path {
        if (std.mem.findScalar(u8, it.program, '/') != null) return whole(try .from(it.program));
        var buf: [80]u8 = undefined;
        const name = std.fmt.bufPrint(&buf, "ryo-{s}.{s}", .{ it.job, it.program }) catch unreachable;
        const own = start.ownFolder(k.env);
        for ([_]?[]const u8{ if (own) |*o| o.slice() else null, k.ours() }) |dir| if (dir) |d| {
            return whole(try .join(&.{ d, name })) catch continue;
        };
        return error.NoProgram;
    }

    // ── changing it ──────────────────────────────────────────────────────────────────────────

    pub fn onTrial(k: *Talk, name: []const u8, program: []const u8) Error!Outcome {
        _ = try k.job(name);
        try k.ask(.{ .@"try" = .{ .name = .of(name), .program = .of(program) } });
        const how = try k.watch(name, .trial, program);
        // One that says nothing would sit there for ever.
        if (how == .silent) try k.ask(.{ .back = .{ .name = .of(name) } });
        return how;
    }

    pub fn use(k: *Talk, name: []const u8, program: []const u8) Error!Outcome {
        _ = try k.job(name);
        const link = try k.linkOf(name);
        try unlink(link);
        try sys.makePath(link.parent().?, 0o755);
        const target = try sys.Path.from(program);
        _ = try sys.check(linux.symlink(target.z(), link.z()));
        try k.ask(.{ .back = .{ .name = .of(name) } });
        try k.ask(.{ .restart = .{ .name = .of(name) } });
        const how = try k.watch(name, .own, link.slice());
        if (how != .works) {
            try unlink(link);
            if (how == .silent) try k.ask(.{ .restart = .{ .name = .of(name) } });
        }
        return how;
    }

    pub fn back(k: *Talk, name: []const u8) Error!Outcome {
        const was = (try k.job(name)).*;
        const link = k.linkOf(name) catch null;
        const chosen = if (link) |l| if (sys.stat(l.z(), false)) |_| true else |_| false else false;
        if (was.by == .ours and !chosen) return .works;
        if (link) |l| try unlink(l);
        if (was.by == .trial) try k.ask(.{ .back = .{ .name = .of(name) } }) else try k.ask(.{ .restart = .{ .name = .of(name) } });
        return k.watch(name, .ours, null);
    }

    fn ask(k: *Talk, what: start.words.Asked) Error!void {
        if (!k.wire.say(what)) return error.Silent;
        k.wire.flush();
    }

    fn linkOf(k: *Talk, name: []const u8) Error!sys.Path {
        const dir = start.ownFolder(k.env) orelse return error.NoFolder;
        var buf: [40]u8 = undefined;
        return .join(&.{ dir.slice(), std.fmt.bufPrint(&buf, "ryo-{s}", .{name}) catch unreachable });
    }

    /// Until this program does the job and has shown that it answers, or is out again.
    fn watch(k: *Talk, name: []const u8, by: By, program: ?[]const u8) Error!Outcome {
        const until = sys.monoNs() + k.patience;
        var seen: u32 = 0;
        while (true) {
            k.hear(if (seen == 0) until else sys.monoNs() + settled) catch |err| {
                if (err == error.Silent and !k.wire.closed) return if (seen != 0) .works else .silent;
                return err;
            };
            const j = try k.job(name);
            if (j.gave_up == by) return .broke;
            if (j.by != by or j.state != .runs or j.pid == seen) continue;
            if (program) |p| if (!std.mem.eql(u8, p, j.program.slice())) continue;
            seen = 0;
            if (k.answers(name, j.pid, until)) seen = j.pid;
        }
    }

    /// Whether the job's program itself answers, and not one that was there before.
    fn answers(k: *Talk, name: []const u8, pid: u32, until: u64) bool {
        const fd = line.place.call(k.env, name) catch return false;
        var w: line.Wire = .init(k.wire.gpa, fd);
        defer w.deinit();
        if (!w.say(line.Ping{ .ping = .{ .n = pid } })) return false;
        w.flush();
        const end = @min(until, sys.monoNs() + 2000 * ms);
        while (true) {
            while (w.next()) |l| if (line.read(line.Pong, l)) |p| {
                if (p.pong.pid == pid and p.pong.n == pid) return true;
            } else |_| {};
            if (w.closed or !readable(w.fd, end)) return false;
            _ = w.fill();
        }
    }
};

/// How it went with another program.
pub const Outcome = enum { works, broke, silent };

/// One that answered has to live on so long.
const settled = 300 * ms;

fn whole(path: sys.Path) Error!sys.Path {
    const fd = sys.open(path.z(), .{ .PATH = true, .CLOEXEC = true }, 0) catch return error.NoProgram;
    defer sys.close(fd);
    var name: [40]u8 = undefined;
    const link = std.fmt.bufPrintSentinel(&name, "/proc/self/fd/{d}", .{fd}, 0) catch unreachable;
    var buf: [4096]u8 = undefined;
    const n = try sys.check(linux.readlink(link.ptr, &buf, buf.len));
    // So long a line's name may be.
    if (n > 256) return error.NameTooLong;
    const out = try sys.Path.from(buf[0..n]);
    if (!start.runs(out)) return error.NoProgram;
    return out;
}

/// Takes the choice away. A program somebody put there themselves isn't ours to delete.
fn unlink(path: sys.Path) Error!void {
    const s = sys.stat(path.z(), false) catch return;
    if (s.kind != .link) return error.Theirs;
    try sys.removeIfThere(path.z());
}

fn readable(fd: sys.fd_t, until: u64) bool {
    var fds = [_]linux.pollfd{.{ .fd = fd, .events = linux.POLL.IN, .revents = 0 }};
    sys.poll(&fds, until -| sys.monoNs()) catch return false;
    return fds[0].revents != 0;
}

// ── the list ─────────────────────────────────────────────────────────────────────────────────

pub fn list(k: *Talk, w: *Writer) Writer.Error!void {
    var wide: usize = "job".len;
    for (k.jobs[0..k.len]) |*j| wide = @max(wide, j.name.slice().len);
    try w.writeAll("job");
    try w.splatByteAll(' ', wide - "job".len);
    try w.writeAll("  done by\n");
    const own = start.ownFolder(k.env);
    for (k.jobs[0..k.len]) |*j| {
        try w.writeAll(j.name.slice());
        try w.splatByteAll(' ', wide - j.name.slice().len);
        switch (j.by) {
            .ours => try w.writeAll("  the desktop's own program"),
            .own => {
                const at = whole(sys.Path.from(j.program.slice()) catch .{}) catch null;
                try w.print("  {s}, your choice", .{if (at) |*p| p.slice() else j.program.slice()});
            },
            .trial => try w.print("  {s}, on trial", .{j.program.slice()}),
        }
        if (j.gave_up) |who| try w.print(" ({s} broke too often)", .{if (who == .trial) "the one on trial" else "yours"});
        if (j.by == .ours) {
            var there: Others = .{};
            for ([_]?[]const u8{ if (own) |*o| o.slice() else null, k.ours() }) |dir| if (dir) |d| there.look(d, j.name.slice());
            for (there.names[0..there.len], 0..) |*n, i| try w.print("{s} {s}", .{ if (i == 0) "; also there:" else ",", n.slice() });
        }
        try w.writeByte('\n');
    }
}

/// The words of the programs that lie there for a job, in the order of the alphabet.
const Others = struct {
    names: [16]line.Short(32) = undefined,
    len: usize = 0,

    fn look(o: *Others, dir: []const u8, job: []const u8) void {
        const path = sys.Path.from(dir) catch return;
        const fd = sys.open(path.z(), .{ .DIRECTORY = true, .CLOEXEC = true }, 0) catch return;
        defer sys.close(fd);
        var buf: [4096]u8 align(8) = undefined;
        while (true) {
            const n = sys.check(linux.getdents64(fd, &buf, buf.len)) catch return;
            if (n == 0) return;
            var i: usize = 0;
            while (i < n) {
                const e: *align(1) linux.dirent64 = @ptrCast(&buf[i]);
                const name = std.mem.sliceTo(@as([*:0]const u8, @ptrCast(&buf[i + @offsetOf(linux.dirent64, "name")])), 0);
                i += e.reclen;
                if (!std.mem.startsWith(u8, name, "ryo-") or !std.mem.startsWith(u8, name[4..], job)) continue;
                const rest = name[4 + job.len ..];
                if (rest.len < 2 or rest[0] != '.' or !isName(rest[1..])) continue;
                if (start.runs(sys.Path.join(&.{ dir, name }) catch continue)) o.add(rest[1..]);
            }
        }
    }
    fn add(o: *Others, word: []const u8) void {
        var at = o.len;
        for (o.names[0..o.len], 0..) |*n, i| switch (std.mem.order(u8, word, n.slice())) {
            .eq => return,
            .lt => {
                at = i;
                break;
            },
            .gt => {},
        };
        if (o.len == o.names.len) return;
        @memmove(o.names[at + 1 .. o.len + 1], o.names[at..o.len]);
        o.names[at] = .of(word);
        o.len += 1;
    }
};

test {
    _ = @import("tests.zig");
}
