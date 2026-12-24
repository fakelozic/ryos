//! Programs that need root for one thing ask polkit, and polkit asks here: may they? The question is our own; the
//! password goes over a socket to polkit's helper, which alone decides whether it is right. Nothing here has
//! more rights than the person.

const std = @import("std");
const zui = @import("zui");
const app_mod = @import("app.zig");
const fault = @import("fault.zig");
const who = @import("notify_who.zig");
const App = app_mod.App;
const Name = app_mod.Name;
const surface = zui.surface;
const dbus = zui.dbus;
const bus = dbus.bus;
const wire = dbus.wire;
const sys = zui.os.sys;
const spawn = zui.os.spawn;
const linux = std.os.linux;
const eql = std.mem.eql;
const second = std.time.ns_per_s;

pub const authority = "org.freedesktop.PolicyKit1";
const authority_path = "/org/freedesktop/PolicyKit1/Authority";
const authority_interface = "org.freedesktop.PolicyKit1.Authority";
pub const path = "/org/ryo/PolicyKit1/AuthenticationAgent";
pub const name = "org.freedesktop.PolicyKit1.AuthenticationAgent";
const cancelled = "org.freedesktop.PolicyKit1.Error.Cancelled";
const failed = "org.freedesktop.PolicyKit1.Error.Failed";

const helper_socket = "/run/polkit/agent-helper.socket";
const helper_program = "/usr/lib/polkit-1/polkit-agent-helper-1";

/// So many wait at most.
const most = 8;

/// Somebody wants something.
const Wish = struct {
    number: u32,
    caller: bus.Caller,
    /// What polkit knows it by, and the helper.
    cookie: []const u8,
    app: Name,
    /// The name of what is wanted, polkit's words for it, and how a program was started.
    action: []const u8,
    words: []const u8,
    line: []const u8,
    /// Whose password it takes. Empty: one's own.
    whose: Name,
    login: Name,
    arena: std.heap.ArenaAllocator,

    fn free(w: *Wish) void {
        var a = w.arena;
        a.deinit();
    }
};

pub const Agent = struct {
    gpa: std.mem.Allocator,
    env: sys.Environ,
    buffers: ?dbus.conn.Buffers = null,
    conn: dbus.Conn = undefined,
    works: bool = false,
    /// When to look for the bus again.
    again: ?u64 = 0,
    tries: u6 = 0,
    pending: bus.Pending(enum { owner, told }, 8) = .{},
    /// polkit's own name on the bus. Nobody else may ask.
    owner: Name = .{},
    object: dbus.Object = undefined,
    objects: [1]*const dbus.Object = undefined,
    server: dbus.Server = undefined,
    app: *App = undefined,
    /// The first one is asked.
    list: [most]*Wish = undefined,
    count: usize = 0,
    /// The one that was put up last, and the number of the newest.
    last: u32 = 0,
    last_number: u32 = 0,
    talk: Talk = .{},
    helper: [2][*:0]const u8 = .{ helper_socket, helper_program },

    /// In place: it can't move afterwards.
    pub fn init(a: *Agent, gpa: std.mem.Allocator, env: sys.Environ) void {
        a.* = .{ .gpa = gpa, .env = env };
        a.object = .{ .path = path, .interfaces = &.{&interface}, .ctx = a };
        a.objects = .{&a.object};
        a.server = .{ .objects = &a.objects };
        // Without a session there is nobody to ask for.
        if (session(env).len == 0) a.again = null;
    }
    pub fn deinit(a: *Agent) void {
        a.talk.stop();
        while (a.count > 0) a.take(0).free();
        if (a.works) a.conn.close();
        if (a.buffers) |b| b.free(a.gpa);
    }

    fn session(env: sys.Environ) []const u8 {
        return env.get("XDG_SESSION_ID") orelse "";
    }

    // ── the bus ──────────────────────────────────────────────────────────────────────────────

    pub fn prepare(a: *Agent) !dbus.conn.Buffers {
        if (a.buffers == null) a.buffers = try .alloc(a.gpa, .{ .in = 64 << 10, .out = 16 << 10, .scratch = 8 << 10 });
        a.conn = .init(a.buffers.?);
        return a.buffers.?;
    }
    fn connect(a: *Agent) !void {
        const address = try dbus.conn.Address.parse(a.env.get("DBUS_SYSTEM_BUS_ADDRESS") orelse "unix:path=/run/dbus/system_bus_socket");
        _ = try a.prepare();
        try a.conn.connect(address);
        a.works = true;
        a.begin();
    }
    pub fn begin(a: *Agent) void {
        const c = &a.conn;
        // When polkit starts anew it has forgotten us.
        _ = bus.addMatch(c, .{ .sender = bus.bus_name, .interface = bus.bus_name, .member = "NameOwnerChanged", .arg0 = authority });
        // This starts it, if it isn't there yet.
        _ = a.pending.expectFromBus(c.call(bus.bus_name, bus.bus_path, bus.bus_name, "StartServiceByName", "su", .{ authority, @as(u32, 0) }), .told);
        _ = a.pending.expectFromBus(bus.getNameOwner(c, authority), .owner);
    }
    fn end(a: *Agent, now: u64) void {
        a.conn.close();
        a.works = false;
        a.pending.clear();
        a.owner = .{};
        a.forget();
        a.later(now);
    }
    fn later(a: *Agent, now: u64) void {
        a.again = if (a.tries < 8) now + (@as(u64, 1) << a.tries) * second else null;
        a.tries +|= 1;
    }
    /// Nobody waits for the answers any more.
    fn forget(a: *Agent) void {
        a.close();
        while (a.count > 0) a.take(0).free();
    }

    /// From now on this one asks, for the person's session.
    fn register(a: *Agent) void {
        var serial: u32 = 0;
        var w = a.conn.beginCall(authority, authority_path, authority_interface, "RegisterAuthenticationAgent", "(sa{sv})ss", &serial);
        w.beginStruct();
        w.string("unix-session");
        const more = w.beginArray(8);
        w.entry("session-id", "s", session(a.env));
        w.endArray(more);
        w.string(a.env.get("LANG") orelse "C");
        w.string(path);
        if (a.conn.send(&w)) _ = a.pending.expect(serial, .told);
    }

    pub fn step(a: *Agent, app: *App, loop: *surface.Loop, slots: *[2]?usize) void {
        a.app = app;
        const now = app.time;
        if (!a.works) if (a.again) |at| {
            if (now >= at) {
                a.again = null;
                a.connect() catch a.later(now);
            }
            if (a.again) |next| loop.wakeAt(next);
        };
        var got: [2]i16 = .{ 0, 0 };
        for (slots, &got) |*s, *g| if (s.*) |i| {
            g.* = loop.ready(i);
            loop.remove(i);
            s.* = null;
        };
        if (a.works) a.conn.pump(got[0]) catch a.end(now);
        if (a.works) a.read() catch a.end(now);
        a.look(got[1] != 0);
        if (a.works) a.conn.flush() catch a.end(now);
        if (a.works) slots[0] = loop.add(a.conn.fd, a.conn.pollEvents()) catch null;
        if (a.talk.fd >= 0) slots[1] = loop.add(a.talk.fd, linux.POLL.IN) catch null;
    }

    pub fn read(a: *Agent) !void {
        while (try a.conn.next()) |m| a.message(&m);
    }
    fn message(a: *Agent, m: *const wire.Message) void {
        if (m.kind == .call) {
            _ = a.server.handle(&a.conn, m);
            return;
        }
        if (bus.nameOwnerChanged(m)) |c| if (eql(u8, c.name, authority)) return a.owned(c.new);
        const tag = a.pending.take(m) orelse return;
        switch (tag) {
            .owner => if (m.kind == .reply and eql(u8, m.signature, "s")) {
                var r = m.body();
                a.owned(r.string() catch return);
            },
            .told => if (m.kind == .failure) std.debug.print("ryo-panel: polkit: {s}\n", .{m.error_name}),
        }
    }
    fn owned(a: *Agent, new: []const u8) void {
        if (eql(u8, new, a.owner.slice())) return;
        a.owner = .of(new);
        a.forget();
        a.tries = 0;
        if (new.len > 0) a.register();
    }

    // ── what is asked ────────────────────────────────────────────────────────────────────────

    /// Puts the first question up, tries what was typed, and says what came of it.
    pub fn look(a: *Agent, heard: bool) void {
        if (a.count == 0) return;
        const app = a.app;
        const w = a.list[0];
        const ask = app.ask orelse {
            // It was there, and the person closed it.
            if (w.number == a.last) return a.done(cancelled);
            // Something else waits for them first.
            if (!app.waits() or app.held != null) return;
            app.close();
            const q = a.gpa.create(app_mod.Ask) catch return a.done(failed);
            q.* = .{ .what = .root, .app = w.app, .whose = w.whose, .number = w.number };
            q.action = .of(w.action);
            q.words = .of(w.words);
            q.line = .of(w.line);
            a.last = w.number;
            app.ask = q;
            return app.stir();
        };
        if (ask.what != .root or ask.number != w.number) {
            if (w.number == a.last) a.done(cancelled);
            return;
        }
        if (ask.state != .trying) return;
        if (a.talk.fd < 0) {
            a.talk.start(a.env, a.helper[0], a.helper[1], w.login.slice(), w.cookie) catch a.refuse(ask, .{ .fault = .unchecked });
            return;
        }
        if (!heard) return;
        switch (a.talk.hear(&ask.secret)) {
            .nothing => {},
            .right => a.done(null),
            .broken => a.refuse(ask, .{ .fault = .unchecked }),
            .wrong => {
                var b: [80]u8 = undefined;
                const said = a.talk.said[0..a.talk.said_len];
                a.refuse(ask, fault.locked(&b, said) orelse .{ .fault = .password, .why = said[0 .. std.mem.findScalar(u8, said, '\n') orelse said.len] });
            },
        }
    }
    fn refuse(a: *Agent, ask: *app_mod.Ask, h: fault.Heard) void {
        ask.failed(h, a.app.time);
        a.talk.stop();
        a.app.stir();
    }
    /// The first is answered, and the next one may come.
    fn done(a: *Agent, wrong: ?[]const u8) void {
        a.close();
        const w = a.take(0);
        defer w.free();
        if (!a.works) return;
        if (wrong) |e| w.caller.fail(&a.conn, e, "") else w.caller.ok(&a.conn);
    }
    /// The question of the first goes away, if it is there.
    fn close(a: *Agent) void {
        a.talk.stop();
        if (a.count == 0) return;
        const ask = a.app.ask orelse return;
        if (ask.what == .root and ask.number == a.list[0].number) a.app.answer(false);
    }
    fn take(a: *Agent, i: usize) *Wish {
        const w = a.list[i];
        std.mem.copyForwards(*Wish, a.list[i .. a.count - 1], a.list[i + 1 .. a.count]);
        a.count -= 1;
        return w;
    }

    fn add(a: *Agent, call: *bus.Call) !void {
        const r = &call.args;
        const action = try r.string();
        const words = try r.string();
        _ = try r.string();
        var subject: u32 = 0;
        var caller: u32 = 0;
        var line: []const u8 = "";
        const facts = try r.arrayEnd(8);
        while (r.pos < facts) {
            try r.alignTo(8);
            const key = try r.string();
            const value = try r.string();
            if (eql(u8, key, "command_line")) line = value;
            const pid = std.fmt.parseInt(u32, value, 10) catch continue;
            if (eql(u8, key, "polkit.subject-pid")) subject = pid else if (eql(u8, key, "polkit.caller-pid")) caller = pid;
        }
        const cookie = try r.string();
        const me = linux.getuid();
        var uid: ?u32 = null;
        const people = try r.arrayEnd(8);
        while (r.pos < people) {
            try r.alignTo(8);
            const kind = try r.string();
            const more = try r.arrayEnd(8);
            while (r.pos < more) {
                try r.alignTo(8);
                const key = try r.string();
                const sig = try r.variant();
                if (eql(u8, kind, "unix-user") and eql(u8, key, "uid") and eql(u8, sig, "u")) {
                    const n = try r.uint32();
                    // Their own password if that is enough, else the first that is.
                    if (uid == null or n == me) uid = n;
                } else try r.skip(sig);
            }
        }
        if (a.count == most or cookie.len == 0 or std.mem.findAny(u8, cookie, "\n\x00") != null) return error.TooMany;
        var arena: std.heap.ArenaAllocator = .init(a.gpa);
        errdefer arena.deinit();
        const s = arena.allocator();
        const login = try loginOf(s, "/etc/passwd", uid orelse return error.TooMany) orelse if (uid == me) a.env.get("USER") orelse return error.TooMany else return error.TooMany;
        a.last_number +%= 1;
        const w = try s.create(Wish);
        w.* = .{
            .number = a.last_number,
            .caller = undefined,
            .cookie = try s.dupe(u8, cookie),
            .app = a.appOf(if (subject != 0) subject else caller),
            .action = try s.dupe(u8, action),
            .words = try told(s, words),
            .line = try told(s, line),
            .whose = if (uid == me) .{} else .of(login),
            .login = .of(login),
            .arena = undefined,
        };
        w.caller = call.later();
        w.arena = arena;
        a.list[a.count] = w;
        a.count += 1;
    }

    fn appOf(a: *Agent, pid: u32) Name {
        return if (who.above(&a.app.apps, pid)) |known| .of(known.id) else .{};
    }
};

fn of(ctx: *anyopaque) *Agent {
    return @ptrCast(@alignCast(ctx));
}
const interface: dbus.Interface = .{
    .name = name,
    .methods = &.{
        .{ .name = "BeginAuthentication", .in = "sssa{ss}sa(sa{sv})", .handler = asked },
        .{ .name = "CancelAuthentication", .in = "s", .handler = taken },
    },
};
fn asked(ctx: *anyopaque, call: *bus.Call) wire.Error!void {
    const a = of(ctx);
    if (!eql(u8, call.message.sender, a.owner.slice())) return call.fail(bus.errors.access_denied, "only polkit asks here");
    a.add(call) catch |e| switch (e) {
        error.BadMessage, error.TooBig => |x| return x,
        else => call.fail(failed, "it can't be asked"),
    };
}
/// Whoever wanted it is gone, or took it back.
fn taken(ctx: *anyopaque, call: *bus.Call) wire.Error!void {
    const a = of(ctx);
    if (!eql(u8, call.message.sender, a.owner.slice())) return call.fail(bus.errors.access_denied, "only polkit asks here");
    const cookie = try call.args.string();
    for (a.list[0..a.count], 0..) |w, i| if (eql(u8, w.cookie, cookie)) {
        if (i == 0) a.done(cancelled) else {
            const q = a.take(i);
            q.caller.fail(&a.conn, cancelled, "");
            q.free();
        }
        break;
    };
    call.ok();
}

/// The name somebody logs in with.
fn loginOf(a: std.mem.Allocator, file: [*:0]const u8, uid: u32) !?[]const u8 {
    const text = zui.os.private_file.readAlloc(a, file, 1 << 20, null) catch return null;
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    while (lines.next()) |l| {
        var parts = std.mem.splitScalar(u8, l, ':');
        const login = parts.next().?;
        _ = parts.next();
        if ((std.fmt.parseInt(u32, parts.next() orelse continue, 10) catch continue) == uid and login.len > 0) return login;
    }
    return null;
}

/// What somebody else wrote, for a question about root: one line, and where it is cut one sees that it goes on.
fn told(gpa: std.mem.Allocator, words: []const u8) ![]const u8 {
    const some = cut(words, 246);
    const all = try std.mem.concat(gpa, u8, &.{ some, if (some.len < words.len) " …" else "" });
    for (all) |*c| if (std.ascii.isControl(c.*)) {
        c.* = ' ';
    };
    return all;
}

fn cut(words: []const u8, long: usize) []const u8 {
    var n = @min(words.len, long);
    while (n < words.len and n > 0 and words[n] & 0xc0 == 0x80) n -= 1;
    return words[0..n];
}

/// One try: polkit's helper asks, and says whether it was right.
const Talk = struct {
    fd: sys.fd_t = -1,
    pid: ?spawn.pid_t = null,
    line: [1024]u8 = undefined,
    len: usize = 0,
    lines: u8 = 0,
    sent: bool = false,
    /// What it had to say, for people.
    said: [256]u8 = undefined,
    said_len: usize = 0,

    /// As a service if there is one, else as the program it was before.
    fn start(k: *Talk, env: sys.Environ, at: [*:0]const u8, program: [*:0]const u8, login: []const u8, cookie: []const u8) !void {
        k.* = .{};
        errdefer k.stop();
        if (reach(at)) |fd| {
            k.fd = fd;
            try sys.writeAll(k.fd, login);
            try sys.writeAll(k.fd, "\n");
        } else |_| {
            var b: [260]u8 = undefined;
            const pair = try sys.socketPair();
            k.fd = pair[0];
            defer sys.close(pair[1]);
            k.pid = try spawn.spawn(program, &.{ program, try std.fmt.bufPrintSentinel(&b, "{s}", .{login}, 0) }, .{ .environ = env, .stdin = pair[1], .stdout = pair[1] });
        }
        try sys.writeAll(k.fd, cookie);
        try sys.writeAll(k.fd, "\n");
    }
    fn reach(at: [*:0]const u8) !sys.fd_t {
        const fd: sys.fd_t = @intCast(try sys.check(linux.socket(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0)));
        errdefer sys.close(fd);
        const address = try sys.unixAddress(std.mem.span(at));
        _ = try sys.check(linux.connect(fd, @ptrCast(&address), @sizeOf(linux.sockaddr.un)));
        return fd;
    }
    fn stop(k: *Talk) void {
        if (k.fd >= 0) sys.close(k.fd);
        k.fd = -1;
        if (k.pid) |p| {
            spawn.kill(p);
            _ = spawn.wait(p) catch {};
        }
        k.pid = null;
    }

    /// `broken`: it never came to look at the password.
    const Heard = enum { nothing, right, wrong, broken };
    /// Something came. The password goes out when it asks, and is gone here.
    fn hear(k: *Talk, secret: *@import("admin.zig").Secret) Heard {
        const n = sys.read(k.fd, k.line[k.len..]) catch 0;
        if (n == 0) return .broken;
        k.len += n;
        while (std.mem.findScalar(u8, k.line[0..k.len], '\n')) |i| {
            const l = k.line[0..i];
            // It has little to say: one that never comes to an end isn't it.
            k.lines += 1;
            if (k.lines == 200) return .broken;
            defer {
                std.mem.copyForwards(u8, k.line[0 .. k.len - i - 1], k.line[i + 1 .. k.len]);
                k.len -= i + 1;
            }
            if (eql(u8, l, "SUCCESS")) return .right;
            if (eql(u8, l, "FAILURE")) return if (k.sent) .wrong else .broken;
            if (std.mem.startsWith(u8, l, "PAM_PROMPT_")) {
                // Only one thing can be typed: a second question isn't answered.
                if (k.sent) return .broken;
                k.sent = true;
                defer secret.wipe();
                secret.buf[secret.len] = '\n';
                sys.writeAll(k.fd, secret.buf[0 .. secret.len + 1]) catch return .broken;
            } else for ([_][]const u8{ "PAM_ERROR_MSG ", "PAM_TEXT_INFO " }) |p| if (std.mem.startsWith(u8, l, p)) {
                // One line for each thing.
                if (k.said_len > 0 and k.said_len < k.said.len) {
                    k.said[k.said_len] = '\n';
                    k.said_len += 1;
                }
                k.said_len += clean(k.said[k.said_len..], l[p.len..]);
            };
        }
        // A line without an end isn't one of its.
        return if (k.len == k.line.len) .broken else .nothing;
    }
    /// It writes some letters as "\n" or "\303".
    fn clean(out: []u8, l: []const u8) usize {
        var n: usize = 0;
        var i: usize = 0;
        while (i < l.len and n < out.len) : (n += 1) {
            var c = l[i];
            i += 1;
            if (c == '\\' and i < l.len) {
                if (i + 3 <= l.len) if (std.fmt.parseInt(u8, l[i..][0..3], 8)) |x| {
                    out[n] = x;
                    i += 3;
                    continue;
                } else |_| {};
                c = if (l[i] == 'n' or l[i] == 't' or l[i] == 'r') ' ' else l[i];
                i += 1;
            }
            out[n] = c;
        }
        const words = std.mem.trim(u8, out[0..n], " ");
        std.mem.copyForwards(u8, out[0..words.len], words);
        return if (std.unicode.utf8ValidateSlice(out[0..words.len])) words.len else 0;
    }
};

const t = std.testing;

test "what somebody else wrote is one line, and says that it goes on" {
    const gpa = t.allocator;
    const a = try told(gpa, "id\n\n-u\x1b");
    defer gpa.free(a);
    try t.expectEqualStrings("id  -u ", a);
    const long: [260]u8 = @splat('a');
    const b = try told(gpa, &long);
    defer gpa.free(b);
    try t.expect(b.len == 250 and std.mem.endsWith(u8, b, "a …"));
}

test "a login name by its number" {
    const dirs = zui.os.private_file.testing_dir;
    const dir = try dirs.make("ryo-passwd");
    defer dirs.removeTree(dir.slice()) catch {};
    const file = try sys.Path.join(&.{ dir.slice(), "passwd" });
    try zui.os.private_file.replace(file.slice(), "root:x:0:0::/root:/bin/sh\nbroken\n:x:7:7::/:/\nmia:x:1000:1000:Mia:/home/mia:/bin/sh\n");
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    try t.expectEqualStrings("mia", (try loginOf(arena.allocator(), file.z(), 1000)).?);
    try t.expectEqualStrings("root", (try loginOf(arena.allocator(), file.z(), 0)).?);
    for ([_]u32{ 7, 8 }) |uid| try t.expect(try loginOf(arena.allocator(), file.z(), uid) == null);
}

/// Plays polkit's helper: it knows one password.
const helper =
    \\#!/bin/sh
    \\[ "$1" = mia ] || exit 9
    \\read -r cookie
    \\[ "$cookie" = "7-abc" ] || exit 9
    \\echo 'PAM_TEXT_INFO Hello\041'
    \\echo 'PAM_PROMPT_ECHO_OFF Password: '
    \\read -r word
    \\[ "$word" = "s3cret ü" ] && echo SUCCESS || echo FAILURE
    \\
;
fn wait(k: *Talk, secret: *@import("admin.zig").Secret) !Talk.Heard {
    while (true) {
        var fds = [_]linux.pollfd{.{ .fd = k.fd, .events = linux.POLL.IN, .revents = 0 }};
        try sys.poll(&fds, 10 * second);
        if (fds[0].revents == 0) return error.Timeout;
        const said = k.hear(secret);
        if (said != .nothing) return said;
    }
}

test "the helper hears the password, and nothing of it stays" {
    const dirs = zui.os.private_file.testing_dir;
    const dir = try dirs.make("ryo-helper");
    defer dirs.removeTree(dir.slice()) catch {};
    const program = try sys.Path.join(&.{ dir.slice(), "helper" });
    try zui.os.private_file.replace(program.slice(), helper);
    _ = try sys.check(linux.chmod(program.z(), 0o700));
    const none = try sys.Path.join(&.{ dir.slice(), "none" });
    const block = [_:null]?[*:0]const u8{"PATH=/usr/bin:/bin"};
    const env: sys.Environ = .{ .block = &block };
    var secret: @import("admin.zig").Secret = .{};
    for ([_][]const u8{ "s3cret ü", "wrong" }) |word| {
        var k: Talk = .{};
        defer k.stop();
        secret.add(word);
        try k.start(env, none.z(), program.z(), "mia", "7-abc");
        try t.expectEqual(@as(Talk.Heard, if (word[0] == 's') .right else .wrong), try wait(&k, &secret));
        try t.expect(std.mem.allEqual(u8, &secret.buf, 0) and secret.len == 0);
        try t.expectEqualStrings("Hello!", k.said[0..k.said_len]);
    }
    // One that ends without a word, or never ends, lets nobody in.
    var k: Talk = .{};
    // It may be gone before it was told anything: then it can't even be started.
    if (k.start(env, none.z(), "/bin/true", "mia", "7-abc")) {
        try t.expectEqual(.broken, try wait(&k, &secret));
        k.stop();
    } else |_| try t.expect(k.fd < 0 and k.pid == null);
    try k.start(env, none.z(), "/usr/bin/yes", "mia", "7-abc");
    try t.expectEqual(.broken, try wait(&k, &secret));
    k.stop();
}
