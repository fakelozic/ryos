//! With a real ryo-start and small scripts as programs, in a folder of their own.

const std = @import("std");
const zui = @import("zui");
const line = @import("line");
const start = @import("start");
const part = @import("part.zig");
const sys = zui.os.sys;
const t = std.testing;

fn todo(comptime args: []const [:0]const u8) ?part.Todo {
    return part.arguments(args);
}

test "what can be asked for" {
    try t.expect(todo(&.{}).? == .list and todo(&.{"--help"}).? == .help);
    try t.expectEqualStrings("sound", todo(&.{ "back", "sound" }).?.back);
    try t.expectEqualStrings("alsa", todo(&.{ "try", "sound", "alsa" }).?.@"try".program);
    try t.expectEqualStrings("../x y", todo(&.{ "use", "sound", "../x y" }).?.use.program);
    inline for (.{
        &.{"sound"},                 &.{ "try", "sound" },      &.{ "back", "sound", "x" }, &.{ "try", "../a", "x" },
        &.{ "try", "sound", "a.b" }, &.{ "try", "sound", "" },  &.{ "drop", "sound", "x" }, &.{ "back", "a/b" },
        &.{ "try", "", "x" },        &.{ "use", "a", "b", "c" },
    }) |wrong| try t.expectEqual(null, todo(wrong));
}

/// Answers a ping like every part does, and says its own name first.
const answers =
    \\import os, select, socket, sys
    \\s = socket.socket(fileno=int(os.environ['RYO_LISTEN']))
    \\guests = []
    \\def say(c, what):
    \\    # Whoever asked the one before may be gone.
    \\    try: c.sendall(what)
    \\    except OSError: pass
    \\while True:
    \\    for c in select.select([s] + guests, [], [])[0]:
    \\        if c is s:
    \\            guests.append(s.accept()[0])
    \\            guests[-1].setblocking(True)
    \\            say(guests[-1], b'done\n')
    \\            continue
    \\        d = c.recv(4096)
    \\        if not d: guests.remove(c)
    \\        for l in d.split(b'\n'):
    \\            if l.startswith(b'ping'): say(c, b'pong %s part=a pid=%d\n' % (l[5:], os.getpid()))
    \\
;

const World = struct {
    room: line.place.Room,
    all: start.Start,
    stop: sys.fd_t,
    thread: std.Thread,
    vars: [2][120]u8 = undefined,
    block: [2:null]?[*:0]const u8 = undefined,

    fn init(w: *World) !void {
        try w.room.init();
        errdefer w.room.deinit();
        const dir = w.room.dir.slice();
        w.block = .{
            (try std.fmt.bufPrintSentinel(&w.vars[0], "XDG_RUNTIME_DIR={s}", .{dir}, 0)).ptr,
            (try std.fmt.bufPrintSentinel(&w.vars[1], "HOME={s}/home", .{dir}, 0)).ptr,
        };
        try w.file("answers.py", answers, 0o600);
        try w.good("ryo-a");
        try w.good("ryo-a.good");
        try w.file("ryo-a.bad", "#!/bin/sh\nexit 3\n", 0o700);
        try w.file("ryo-a.mute", "#!/bin/sh\nexec /usr/bin/sleep 60\n", 0o700);
        try w.file("ryo-a.text", "nothing to start", 0o600);
        const own = start.ownFolder(w.env()).?;
        try w.all.init(t.allocator, w.env(), dir, &.{ .{ .name = "a" }, .{ .name = "b" } }, .{ .out = null, .errors = null, .log = try sys.open("/dev/null", .{ .ACCMODE = .WRONLY }, 0), .own = own.slice(), .waits = &.{20} });
        errdefer w.all.deinit();
        w.stop = try sys.eventFd();
        w.thread = try .spawn(.{}, struct {
            fn go(one: *World) void {
                one.all.run(one.stop) catch {};
            }
        }.go, .{w});
    }
    fn deinit(w: *World) void {
        sys.wake(w.stop);
        w.thread.join();
        w.all.deinit();
        sys.close(w.all.options.log);
        sys.close(w.stop);
        w.room.deinit();
    }
    fn env(w: *const World) sys.Environ {
        return .{ .block = &w.block };
    }
    fn file(w: *World, name: []const u8, text: []const u8, mode: u32) !void {
        const p = try sys.Path.join(&.{ w.room.dir.slice(), name });
        const fd = try sys.open(p.z(), .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true }, mode);
        defer sys.close(fd);
        try sys.writeAll(fd, text);
    }
    fn good(w: *World, name: []const u8) !void {
        var buf: [200]u8 = undefined;
        try w.file(name, try std.fmt.bufPrint(&buf, "#!/bin/sh\nexec /usr/bin/python3 -I -S {s}/answers.py\n", .{w.room.dir.slice()}), 0o700);
    }
    fn expectList(w: *World, wanted: []const u8) !void {
        var k: part.Talk = try .init(t.allocator, w.env());
        defer k.deinit();
        var buf: [2000]u8 = undefined;
        var out: std.Io.Writer = .fixed(&buf);
        try part.list(&k, &out);
        var short: [2000]u8 = undefined;
        const n = std.mem.replace(u8, out.buffered(), w.room.dir.slice(), "DIR", &short);
        const dir = w.room.dir.slice().len;
        try t.expectEqualStrings(wanted, short[0 .. out.buffered().len - n * (dir - "DIR".len)]);
    }
};

test "a program is tried, used and taken back" {
    const w = try t.allocator.create(World);
    defer t.allocator.destroy(w);
    try w.init();
    defer w.deinit();
    var k: part.Talk = try .init(t.allocator, w.env());
    defer k.deinit();
    const own = start.ownFolder(w.env()).?;
    const link = try sys.Path.join(&.{ own.slice(), "ryo-a" });

    const good = try k.find(.{ .job = "a", .program = "good" });
    try t.expectEqual(.works, try k.onTrial("a", good.slice()));
    try t.expect((try k.job("a")).by == .trial);
    try t.expectError(error.NotFound, sys.stat(link.z(), false));
    try t.expectEqual(.works, try k.back("a"));
    try t.expect((try k.job("a")).by == .ours);

    // For good, also over one on trial.
    try t.expectEqual(.works, try k.onTrial("a", good.slice()));
    try t.expectEqual(.works, try k.use("a", good.slice()));
    try t.expect((try k.job("a")).by == .own);
    try t.expectEqual(.link, (try sys.stat(link.z(), false)).kind);
    try w.expectList("job  done by\na    DIR/ryo-a.good, your choice\nb    the desktop's own program\n");
    // One on trial over it, and then none of them.
    try t.expectEqual(.works, try k.onTrial("a", (try sys.Path.join(&.{ w.room.dir.slice(), "ryo-a" })).slice()));
    try t.expectEqual(.works, try k.back("a"));
    try t.expect((try k.job("a")).by == .ours);
    try t.expectError(error.NotFound, sys.stat(link.z(), false));
    // Nothing to take back: the one that runs isn't disturbed.
    const pid = (try k.job("a")).pid;
    try t.expectEqual(.works, try k.back("a"));
    var other: part.Talk = try .init(t.allocator, w.env());
    defer other.deinit();
    try t.expectEqual(pid, (try other.job("a")).pid);
}

test "one that breaks or says nothing is out again, and nothing of it stays" {
    const w = try t.allocator.create(World);
    defer t.allocator.destroy(w);
    try w.init();
    defer w.deinit();
    var k: part.Talk = try .init(t.allocator, w.env());
    defer k.deinit();
    const link = try sys.Path.join(&.{ start.ownFolder(w.env()).?.slice(), "ryo-a" });
    k.patience = 1500 * std.time.ns_per_ms;
    for ([_][]const u8{ "bad", "mute" }, [_]part.Outcome{ .broke, .silent }) |name, how| {
        const program = try k.find(.{ .job = "a", .program = name });
        try t.expectEqual(how, try k.onTrial("a", program.slice()));
        // Ours comes back by itself.
        for (0..200) |i| {
            var other: part.Talk = try .init(t.allocator, w.env());
            defer other.deinit();
            const a = try other.job("a");
            if (a.by == .ours and a.state == .runs) break;
            if (i == 199) return error.TestUnexpectedResult;
            sys.sleepNs(10 * std.time.ns_per_ms);
        }
        try t.expectEqual(how, try k.use("a", program.slice()));
        try t.expectError(error.NotFound, sys.stat(link.z(), false));
        // Ours is there again, and answers.
        try t.expectEqual(.works, try k.onTrial("a", (try k.find(.{ .job = "a", .program = "good" })).slice()));
        try t.expectEqual(.works, try k.back("a"));
    }
}

test "what is no program or no job, and a file that isn't ours to delete" {
    const w = try t.allocator.create(World);
    defer t.allocator.destroy(w);
    try w.init();
    defer w.deinit();
    var k: part.Talk = try .init(t.allocator, w.env());
    defer k.deinit();
    for ([_][]const u8{ "text", "nothing", "/nothing/there", "/tmp" }) |name| try t.expectError(error.NoProgram, k.find(.{ .job = "a", .program = name }));
    const good = try k.find(.{ .job = "a", .program = "good" });
    try t.expectError(error.NoJob, k.onTrial("c", good.slice()));
    try t.expectError(error.NoJob, k.use("c", good.slice()));
    try t.expectError(error.NoJob, k.back("c"));
    // One in the own folder is found before ours of the same name, and listed.
    const own = start.ownFolder(w.env()).?;
    try sys.makePath(own.slice(), 0o700);
    try w.good("home/.local/lib/ryo/parts/ryo-a.good");
    try w.good("home/.local/lib/ryo/parts/ryo-a.mine");
    try t.expect(std.mem.startsWith(u8, (try k.find(.{ .job = "a", .program = "good" })).slice(), own.slice()));
    try w.expectList("job  done by\na    the desktop's own program; also there: bad, good, mine, mute\nb    the desktop's own program\n");
    try w.good("home/.local/lib/ryo/parts/ryo-a");
    try t.expectError(error.Theirs, k.use("a", good.slice()));
    try t.expectError(error.Theirs, k.back("a"));
}
