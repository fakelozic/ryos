//! ryo-agenda: tells what is due, and rings. It has no window and isn't there while nothing rings: systemd starts it at the
//! right moment. The top bar asks it for what it shows under the clock, and Calendar and Reminders have it plan after each
//! change.

const std = @import("std");
const zui = @import("zui");
const shared = @import("shared");
const agenda = @import("agenda");
const sys = zui.os.sys;
const linux = std.os.linux;
const due = agenda.due;
const plan = agenda.plan;
const Store = agenda.store.Store;
const Ringer = agenda.ring.Ringer;

pub const std_options: std.Options = .{ .enable_segfault_handler = false, .allow_stack_tracing = false, .signal_stack_size = zui.os.signal_stack_size };

const usage =
    \\Usage: ryo-agenda COMMAND…
    \\What your calendar and reminders have for today, and the program that rings for them.
    \\  --today             first "until" and the second at which this will be another by itself. Then what was missed and
    \\                      what is still to come today, a line each, with tabs between:
    \\                      missed, todo or event; its name; which one; when it begins; 1 if all day; colour; title
    \\  --done UID AT       that reminder is done
    \\  --open UID AT       it isn't done after all
    \\  --later UID AT WHEN moves it: 10m, evening, tomorrow or week
    \\  --hide UID AT       takes it out of the top bar, without doing it
    \\  --add WORDS…        a new reminder, as in: --add Call Anna tomorrow at 6 pm
    \\                      says "added", when it is (0: no day was said), and 1 if all day
    \\  --plan              has systemd start this program when something rings next
    \\  --ring              what systemd starts
    \\
;

pub fn main(init: std.process.Init.Minimal) !void {
    const gpa = std.heap.c_allocator;
    const env: sys.Environ = .of(init.environ);
    var args = init.args.iterate();
    const own = args.next() orelse "";
    var words: std.ArrayList([]const u8) = .empty;
    defer words.deinit(gpa);
    while (args.next()) |a| try words.append(gpa, a);
    if (words.items.len == 0) return wrong();
    if (eql(words.items[0], "--help")) return sys.writeAll(1, usage);
    if (eql(words.items[0], "--version")) return sys.writeAll(1, "ryo-agenda " ++ @import("version").version ++ "\n");

    // Where this program is, for systemd. A newer one may lie there by now.
    var exe_buf: [4096]u8 = undefined;
    const len = sys.check(linux.readlink("/proc/self/exe", &exe_buf, exe_buf.len)) catch 0;
    const program = if (len == 0) own else std.mem.cutSuffix(u8, exe_buf[0..len], " (deleted)") orelse exe_buf[0..len];

    var s: Store = try .open(gpa, env);
    defer s.deinit();
    var i: usize = 0;
    // `--today --plan` is one start instead of two, for who shows it each time something changed.
    while (i < words.items.len) {
        const what = words.items[i];
        const rest = words.items[i + 1 ..];
        i += 1;
        const now = nowIs();
        if (eql(what, "--today")) {
            try today(gpa, &s, now);
        } else if (eql(what, "--plan")) {
            try plan.set(gpa, env, &s, program, now);
        } else if (eql(what, "--ring")) {
            return ring(gpa, env, &s, program);
        } else if (eql(what, "--add")) {
            const text = try std.mem.join(gpa, " ", rest);
            defer gpa.free(text);
            const said = agenda.say.parse(text, s.home().local(now));
            if (said.title().len == 0) return wrong();
            const l = for (s.lists.items) |l| {
                if (!l.fixed) break l;
            } else return refuse("no list can be written to");
            const e = due.add(&s, l, &said, now) catch |e| return refused(e);
            var b: [64]u8 = undefined;
            const o = agenda.entry.ofRow(e, e, s.home());
            try sys.writeAll(1, try std.fmt.bufPrint(&b, "added\t{d}\t{d}\n", .{ if (e.at == null) 0 else o.moment(s.home()), @intFromBool(e.whole()) }));
            return replan(gpa, env, &s, program);
        } else {
            const which = std.meta.stringToEnum(enum { @"--done", @"--open", @"--later", @"--hide" }, what) orelse return wrong();
            const n: usize = if (which == .@"--later") 3 else 2;
            if (rest.len < n) return wrong();
            const uid = rest[0];
            const at = std.fmt.parseInt(i64, rest[1], 10) catch return wrong();
            i += n;
            (switch (which) {
                .@"--done" => due.done(&s, uid, at, true, now),
                .@"--open" => due.done(&s, uid, at, false, now),
                .@"--hide" => due.hide(&s, uid, at, now),
                .@"--later" => due.later(&s, uid, at, later: {
                    const all = [_]struct { []const u8, due.Later }{ .{ "10m", .ten_minutes }, .{ "evening", .evening }, .{ "tomorrow", .tomorrow }, .{ "week", .week } };
                    for (all) |x| if (eql(rest[2], x[0])) break :later x[1];
                    return wrong();
                }, now),
            }) catch |e| return refused(e);
            replan(gpa, env, &s, program);
        }
    }
}
/// After a change, which is saved by now: that nothing will ring for it is told, and the change stays.
fn replan(gpa: std.mem.Allocator, env: sys.Environ, s: *const Store, program: []const u8) void {
    plan.set(gpa, env, s, program, nowIs()) catch |e| std.log.err("systemd doesn't start this program when something is due ({t}), so nothing will ring", .{e});
}

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}
fn nowIs() i64 {
    return @intCast(sys.wallNs() / std.time.ns_per_s);
}
fn wrong() !void {
    try sys.writeAll(2, usage);
    std.process.exit(2);
}
fn refuse(why: []const u8) !void {
    try sys.writeAll(2, "ryo-agenda: ");
    try sys.writeAll(2, why);
    try sys.writeAll(2, "\n");
    std.process.exit(1);
}
fn refused(e: due.Error) !void {
    return refuse(switch (e) {
        error.Gone => "it isn't there any more",
        error.Full => "the disk is full",
        error.Denied => "the list can't be written to",
        error.Failed => "it can't be saved",
        error.OutOfMemory => return e,
    });
}

fn today(gpa: std.mem.Allocator, s: *const Store, now: i64) !void {
    const all = try due.bar(gpa, s, now);
    defer gpa.free(all);
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    try out.writer.print("until\t{d}\n", .{due.until(s, all, now)});
    for (all) |*x| try agenda.words.line(&out.writer, x, s.home());
    try sys.writeAll(1, out.written());
}

/// A file in the folder of what was told. Who has it is the one that rings.
fn alone(told: *const plan.Told) ?sys.fd_t {
    const p = told.path orelse return -1;
    const folder = p.parent().?;
    sys.makePath(folder, 0o700) catch {};
    const at = sys.Path.join(&.{ folder, "ringing" }) catch return -1;
    const fd = zui.os.private_file.forLock(at.z()) catch return -1;
    if (sys.tryLock(fd) catch true) return fd;
    sys.close(fd);
    return null;
}

/// So long somebody who shows messages may take to come after the person logged in.
const patience = 10 * std.time.ns_per_min;

/// Tells of everything that came due, and stays while one of the messages does. What comes due meanwhile is told from here:
/// systemd doesn't start a program a second time while it runs.
fn ring(gpa: std.mem.Allocator, env: sys.Environ, s: *Store, program: []const u8) !void {
    const told: plan.Told = .of(env);
    const lock = alone(&told) orelse return;
    defer if (lock >= 0) sys.close(lock);
    var bus: shared.bus.Bus = .{ .gpa = gpa, .env = env, .which = .session };
    defer bus.close();
    const c = try bus.open();
    var r: Ringer = .{ .gpa = gpa, .s = s, .c = c, .twelve = shared.when.twelveHours(gpa, env) };
    defer r.deinit();
    if (!r.listen()) return error.NoBus;
    if (!try agenda.ring.isThere(c)) {
        // At login systemd is up before the desktop is. It is started again then, and knows by that time where windows open.
        if (try agenda.ring.comes(c, patience)) replan(gpa, env, s, program);
        return;
    }
    const timer: sys.fd_t = @intCast(try sys.check(linux.timerfd_create(.REALTIME, .{ .CLOEXEC = true, .NONBLOCK = true })));
    defer sys.close(timer);
    s.listen();
    var until = told.read(nowIs());
    while (true) {
        const now = nowIs();
        // The clock was set back.
        until = @min(until, now);
        const all = try due.rings(gpa, s, until, now);
        defer gpa.free(all);
        if (all.len > 0) {
            try r.tell(all, now);
            until = now;
            told.write(now);
            replan(gpa, env, s, program);
        }
        r.look(now);
        try c.flush();
        if (!r.waits()) break;
        const next = try due.next(gpa, s, until);
        // Nothing to wait for is a time long past, which switches it off. When the clock is set, it can be read too.
        const at: linux.itimerspec = .{ .it_interval = .{ .sec = 0, .nsec = 0 }, .it_value = .{ .sec = if (next) |x| @max(x, 1) else 0, .nsec = 0 } };
        _ = try sys.check(linux.timerfd_settime(timer, .{ .ABSTIME = true, .CANCEL_ON_SET = true }, &at, null));
        var fds = [_]linux.pollfd{ c.pollfd(), .{ .fd = timer, .events = linux.POLL.IN, .revents = 0 }, .{ .fd = s.notify, .events = linux.POLL.IN, .revents = 0 } };
        try sys.poll(&fds, null);
        if (fds[1].revents != 0) {
            var n: u64 = 0;
            _ = linux.read(timer, std.mem.asBytes(&n), 8);
        }
        if (fds[2].revents != 0) _ = try s.heard();
        try c.pump(fds[0].revents);
        while (try c.next()) |m| try r.hear(&m, nowIs());
        if (r.open) |x| open(gpa, env, program, x);
        r.open = null;
        if (r.changed) replan(gpa, env, s, program);
        r.changed = false;
    }
    replan(gpa, env, s, program);
}

/// Not as a child of ours: it would be ended with this program.
fn open(gpa: std.mem.Allocator, env: sys.Environ, program: []const u8, what: agenda.ring.Open) void {
    var buf: [3][300]u8 = undefined;
    const d = shared.civil.fromDays(what.day);
    const day = std.fmt.bufPrintSentinel(&buf[0], "{d:0>4}{d:0>2}{d:0>2}", .{ @as(u32, @intCast(d.year)), d.month, d.day }, 0) catch return;
    const token = std.fmt.bufPrintSentinel(&buf[1], "--setenv=XDG_ACTIVATION_TOKEN={s}", .{what.token}, 0) catch return;
    const name = switch (what.program) {
        .calendar => "ryo-calendar",
        .reminders => "ryo-reminders",
    };
    const at = sys.Path.join(&.{ std.fs.path.dirname(program) orelse "/usr/bin", name }) catch return;
    var argv: std.ArrayList([*:0]const u8) = .empty;
    defer argv.deinit(gpa);
    argv.appendSlice(gpa, &.{ "systemd-run", "--user", "--quiet", "--collect", token, at.z() }) catch return;
    if (what.program == .calendar) argv.appendSlice(gpa, &.{ "--day", day }) catch return;
    const run = zui.os.spawn.onPath(env, "systemd-run") orelse return std.log.err("there is no systemd-run to open {s} with", .{name});
    const ended = zui.os.spawn.wait(zui.os.spawn.spawn(run.z(), argv.items, .{ .environ = env }) catch |e| return std.log.err("{s} can't be opened: {t}", .{ name, e })) catch return;
    if (!ended.success()) std.log.err("{s} didn't open", .{name});
}

test {
    _ = agenda;
}
