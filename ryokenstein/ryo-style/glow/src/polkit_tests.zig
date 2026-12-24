//! polkit asks, and somebody answers. The bus, polkit and its helper are pretend ones, and so are the hands.

const std = @import("std");
const zui = @import("zui");
const scenes = @import("scenes.zig");
const fonts_mod = @import("fonts.zig");
const polkit = @import("polkit.zig");
const question = @import("question.zig");
const App = @import("app.zig").App;
const bus = zui.dbus.bus;
const wire = zui.dbus.wire;
const sys = zui.os.sys;
const linux = std.os.linux;
const second = std.time.ns_per_s;
const t = std.testing;
const eql = std.mem.eql;

/// It knows one password, and tells why when it is another.
const helper =
    \\#!/bin/sh
    \\read -r cookie
    \\echo 'PAM_PROMPT_ECHO_OFF Password: '
    \\read -r word
    \\[ "$word" = "open" ] && [ "$cookie" != "" ] && { echo SUCCESS; exit; }
    \\[ "$word" = "twice" ] && { echo 'PAM_PROMPT_ECHO_OFF Code: '; read -r word && echo SUCCESS; exit; }
    \\[ "$word" = "locked" ] && { echo 'PAM_ERROR_MSG The account is locked due to 3 failed logins.'; echo 'PAM_ERROR_MSG (9 minutes left to unlock)'; }
    \\echo FAILURE
    \\
;

const Stage = struct {
    fonts: zui.text.Fonts,
    app: App,
    p: scenes.Play,
    agent: polkit.Agent,
    fake: zui.dbus.testing.FakeBus,
    dir: sys.Path,
    program: sys.Path,
    /// What polkit heard, one line each.
    told: std.ArrayList(u8),

    const block = [_:null]?[*:0]const u8{ "PATH=/usr/bin:/bin", "XDG_SESSION_ID=7", "LANG=de_DE.UTF-8", "USER=me" };
    const dirs = zui.os.private_file.testing_dir;

    fn init() !*Stage {
        const s = try t.allocator.create(Stage);
        errdefer t.allocator.destroy(s);
        s.told = .empty;
        s.fonts = fonts_mod.forTests();
        s.dir = try dirs.make("ryo-polkit");
        errdefer dirs.removeTree(s.dir.slice()) catch {};
        s.program = try sys.Path.join(&.{ s.dir.slice(), "helper" });
        try zui.os.private_file.replace(s.program.slice(), helper);
        _ = try sys.check(linux.chmod(s.program.z(), 0o700));
        try scenes.begin(&s.p, &s.app, t.allocator, .{ .name = "" }, &s.fonts, null);
        errdefer scenes.finish(&s.p);
        s.agent.init(t.allocator, .{ .block = &block });
        s.agent.app = &s.app;
        s.agent.helper = .{ "/none", s.program.z() };
        s.fake = .{};
        try s.fake.start(&s.agent.conn, try s.agent.prepare());
        s.fake.setOwner(polkit.authority, ":1.5");
        s.agent.works = true;
        s.agent.begin();
        try s.turn();
        return s;
    }
    fn deinit(s: *Stage) void {
        s.agent.deinit();
        s.agent.works = false;
        if (s.fake.fd >= 0) sys.close(s.fake.fd);
        scenes.finish(&s.p);
        dirs.removeTree(s.dir.slice()) catch {};
        s.told.deinit(t.allocator);
        t.allocator.destroy(s);
    }

    /// Everybody does what there is to do, until all are still.
    fn turn(s: *Stage) !void {
        const until = sys.monoNs() + 10 * second;
        while (sys.monoNs() < until) {
            s.app.time = s.p.now;
            var still = true;
            while (try s.fake.pending()) {
                still = false;
                const m = try s.fake.receive();
                if (eql(u8, m.member, "StartServiceByName")) {
                    var w = s.fake.reply(&m, "u");
                    w.uint32(2);
                    s.fake.send(&w);
                } else if (!s.fake.serveBus(&m)) try s.heard(&m);
            }
            var fds = [_]linux.pollfd{ s.agent.conn.pollfd(), .{ .fd = s.agent.talk.fd, .events = linux.POLL.IN, .revents = 0 } };
            // The helper is another program: its answer takes a moment.
            try sys.poll(&fds, if (s.agent.talk.fd >= 0) 20 * std.time.ns_per_ms else 0);
            if (fds[0].revents != 0 or s.agent.talk.fd >= 0) still = false;
            try s.agent.conn.pump(fds[0].revents);
            try s.agent.read();
            const before = s.app.version;
            s.agent.look(fds[1].revents != 0);
            // It may have begun to talk with the helper just now.
            if (s.app.version != before or s.agent.talk.fd >= 0) still = false;
            try s.agent.conn.flush();
            try s.p.frame();
            if (still and !try s.fake.pending()) return;
        }
        return error.NeverStill;
    }
    fn heard(s: *Stage, m: *const wire.Message) !void {
        const g = t.allocator;
        switch (m.kind) {
            .reply => try s.told.print(g, "yes {d}\n", .{m.reply_serial}),
            .failure => try s.told.print(g, "no {d} {s}\n", .{ m.reply_serial, m.error_name }),
            .call => {
                try s.told.print(g, "{s} {s}", .{ m.destination, m.member });
                var r = m.body();
                try r.alignTo(8);
                try s.told.print(g, " {s}", .{try r.string()});
                const end = try r.arrayEnd(8);
                while (r.pos < end) {
                    try r.alignTo(8);
                    try s.told.print(g, " {s}", .{try r.string()});
                    _ = try r.variant();
                    try s.told.print(g, "={s}", .{try r.string()});
                }
                try s.told.print(g, " {s} {s}\n", .{ try r.string(), try r.string() });
                var w = s.fake.replyFrom(":1.5", m, "");
                s.fake.send(&w);
            },
            else => {},
        }
    }
    /// What was heard since the last time.
    fn news(s: *Stage, want: []const u8) !void {
        try t.expectEqualStrings(want, s.told.items);
        s.told.clearRetainingCapacity();
    }

    fn begin(s: *Stage, from: []const u8, cookie: []const u8, words: []const u8, uids: []const u32) !u32 {
        var serial: u32 = 0;
        var w = s.fake.callFrom(from, polkit.path, polkit.name, "BeginAuthentication", "sssa{ss}sa(sa{sv})", &serial);
        w.string("org.example.do");
        w.string(words);
        w.string("");
        const facts = w.beginArray(8);
        for ([_][2][]const u8{ .{ "polkit.caller-pid", "99999999" }, .{ "command_line", "/usr/bin/id -u" } }) |f| {
            w.beginStruct();
            w.string(f[0]);
            w.string(f[1]);
        }
        w.endArray(facts);
        w.string(cookie);
        const people = w.beginArray(8);
        w.beginStruct();
        w.string("unix-group");
        const group = w.beginArray(8);
        w.entry("gid", "u", @as(u32, 5));
        w.endArray(group);
        for (uids) |u| {
            w.beginStruct();
            w.string("unix-user");
            const more = w.beginArray(8);
            w.entry("uid", "u", u);
            w.endArray(more);
        }
        w.endArray(people);
        s.fake.send(&w);
        try s.turn();
        return serial;
    }
    fn cancel(s: *Stage, from: []const u8, cookie: []const u8) !u32 {
        var serial: u32 = 0;
        var w = s.fake.callFrom(from, polkit.path, polkit.name, "CancelAuthentication", "s", &serial);
        w.string(cookie);
        s.fake.send(&w);
        try s.turn();
        return serial;
    }
    fn answers(s: *Stage, comptime form: []const u8, numbers: anytype) !void {
        var b: [600]u8 = undefined;
        try s.news(try std.fmt.bufPrint(&b, form, numbers));
    }
};

const no = "org.freedesktop.PolicyKit1.Error.Cancelled";

test "polkit asks for a password, and hears of the right one" {
    const s = try Stage.init();
    defer s.deinit();
    try s.news("org.freedesktop.PolicyKit1 RegisterAuthenticationAgent unix-session session-id=7 de_DE.UTF-8 " ++ polkit.path ++ "\n");
    const me = linux.getuid();
    // Somebody else could ask for a password too: they are sent away.
    const thief = try s.begin(":1.66", "1-x", "Authentication is required to help you.", &.{me});
    try s.answers("no {d} " ++ bus.errors.access_denied ++ "\n", .{thief});
    try t.expect(s.app.ask == null);

    const one = try s.begin(":1.5", "1-a", "Authentication is required to set the time.", &.{ 0, me });
    const ask = s.app.ask.?;
    try t.expectEqual(.root, ask.what);
    try t.expectEqualStrings("", ask.whose.slice());
    try s.p.type_("wrong");
    try s.p.key(.enter);
    try s.turn();
    try t.expectEqual(.wrong, ask.state);
    try t.expectEqualStrings("", ask.why.slice());
    try t.expectEqual(0, ask.secret.len);
    try s.p.type_("locked");
    try s.p.key(.enter);
    try s.turn();
    try t.expect(ask.fault == .locked and ask.tries == 1);
    try t.expectEqualStrings("Try again in 9 minutes.", ask.why.slice());
    // A second question can't be answered here: nobody gets in by it.
    try s.p.type_("twice");
    try s.p.key(.enter);
    try s.turn();
    try t.expectEqual(.wrong, ask.state);
    // Nobody has heard anything yet: it can be tried again.
    try s.news("");
    try s.p.type_("open");
    try s.p.key(.enter);
    try s.turn();
    try t.expectEqual(0, s.agent.count);
    try t.expect(s.app.ask == null);
    try t.expect(s.agent.talk.fd < 0);
    try s.answers("yes {d}\n", .{one});
    // One's own password is enough, wherever it stands in the list.
    _ = try s.begin(":1.5", "2-a", "Authentication is required to set the time.", &.{ me, 0 });
    try t.expectEqualStrings("", s.app.ask.?.whose.slice());
}

test "several ask, some are gone before their turn" {
    const s = try Stage.init();
    defer s.deinit();
    s.told.clearRetainingCapacity();
    const me = linux.getuid();
    const a = try s.begin(":1.5", "1-a", "one", &.{me});
    const b = try s.begin(":1.5", "2-b", "two", &.{me});
    const c = try s.begin(":1.5", "3-c", "three", &.{0});
    const d = try s.begin(":1.5", "4-d", "four", &.{me});
    try t.expectEqualStrings("one", s.app.ask.?.words.slice());
    try t.expectEqualStrings("org.example.do", s.app.ask.?.action.slice());
    try t.expectEqualStrings("/usr/bin/id -u", s.app.ask.?.line.slice());
    // Not by anybody else.
    const x = try s.cancel(":1.66", "1-a");
    try s.answers("no {d} " ++ bus.errors.access_denied ++ "\n", .{x});
    // One that waits is taken back, then the person says no to the first.
    const y = try s.cancel(":1.5", "2-b");
    try s.answers("no {d} " ++ no ++ "\nyes {d}\n", .{ b, y });
    try s.p.key(.escape);
    try s.turn();
    try s.answers("no {d} " ++ no ++ "\n", .{a});
    // It takes root's password, and says so.
    try t.expectEqualStrings("three", s.app.ask.?.words.slice());
    try t.expectEqualStrings("root", s.app.ask.?.whose.slice());
    var texts: [600]u8 = undefined;
    try t.expectEqualStrings("Root password", question.now(&s.app, &texts).?.password.?.hint);
    s.app.ask.?.whose = .of("mia");
    try t.expectEqualStrings("mia’s password", question.now(&s.app, &texts).?.password.?.hint);
    // The one on the screen is taken back.
    const z = try s.cancel(":1.5", "3-c");
    try s.answers("no {d} " ++ no ++ "\nyes {d}\n", .{ c, z });
    try t.expectEqualStrings("four", s.app.ask.?.words.slice());
    // Too many are sent away, and so is one nobody here can answer.
    for (0..7) |i| {
        var k: [8]u8 = undefined;
        _ = try s.begin(":1.5", try std.fmt.bufPrint(&k, "9-{d}", .{i}), "more", &.{me});
    }
    const e = try s.begin(":1.5", "8-e", "more", &.{me});
    try s.answers("no {d} org.freedesktop.PolicyKit1.Error.Failed\n", .{e});
    // polkit starts anew: nothing of it counts any more, and it is told of us again.
    s.fake.setOwner(polkit.authority, ":1.8");
    var w = s.fake.signal(bus.bus_name, bus.bus_path, bus.bus_name, "NameOwnerChanged", "sss");
    w.string(polkit.authority);
    w.string(":1.5");
    w.string(":1.8");
    s.fake.send(&w);
    try s.turn();
    try t.expect(s.app.ask == null and s.agent.count == 0);
    try t.expect(std.mem.find(u8, s.told.items, "RegisterAuthenticationAgent unix-session session-id=7") != null);
    _ = d;
    s.told.clearRetainingCapacity();
    const n = try s.begin(":1.5", "1-n", "old", &.{me});
    try s.answers("no {d} " ++ bus.errors.access_denied ++ "\n", .{n});
    const nobody = try s.begin(":1.8", "1-n", "who", &.{4_000_000});
    try s.answers("no {d} org.freedesktop.PolicyKit1.Error.Failed\n", .{nobody});
}

test "it waits until another question is answered" {
    const s = try Stage.init();
    defer s.deinit();
    s.app.power(.off);
    try s.turn();
    s.told.clearRetainingCapacity();
    _ = try s.begin(":1.5", "1-a", "one", &.{linux.getuid()});
    try t.expect(s.app.ask.?.what == .off);
    try s.p.key(.escape);
    // Nor does it cover the words about a session that couldn't end.
    s.app.end.failed = .of("It didn’t work.");
    try s.turn();
    try t.expect(s.app.ask == null);
    s.app.end.failed = .{};
    try s.turn();
    try t.expect(s.app.ask.?.what == .root);
    try s.news("");
}
