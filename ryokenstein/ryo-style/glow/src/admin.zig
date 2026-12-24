//! Opening an app with sudo, as root. The password goes to it over a socket nobody
//! else has, and is wiped as soon as it is there.

const std = @import("std");
const zui = @import("zui");
const app_mod = @import("app.zig");
const apps_mod = @import("apps.zig");
const fault = @import("fault.zig");
const surface = zui.surface;
const sys = zui.os.sys;
const spawn = zui.os.spawn;
const linux = std.os.linux;

/// The letters typed so far, never copied anywhere.
pub const Secret = struct {
    buf: [256]u8 = @splat(0),
    len: usize = 0,

    pub fn add(s: *Secret, words: []const u8) void {
        if (words.len > s.buf.len - 1 - s.len) return;
        for (words) |c| if (c < ' ' or c == 0x7f) return;
        @memcpy(s.buf[s.len..][0..words.len], words);
        s.len += words.len;
    }
    /// The last letter goes.
    pub fn back(s: *Secret) void {
        while (s.len > 0) {
            s.len -= 1;
            const c = s.buf[s.len];
            s.buf[s.len] = 0;
            if (c & 0xc0 != 0x80) return;
        }
    }
    pub fn count(s: *const Secret) usize {
        var n: usize = 0;
        for (s.buf[0..s.len]) |c| n += @intFromBool(c & 0xc0 != 0x80);
        return n;
    }
    pub fn wipe(s: *Secret) void {
        std.crypto.secureZero(u8, &s.buf);
        s.len = 0;
    }
};

pub const Admin = struct {
    fd: sys.fd_t = -1,
    pid: spawn.pid_t = 0,
    /// What sudo said until now.
    said: [1024]u8 = undefined,
    said_len: usize = 0,

    pub fn deinit(a: *Admin) void {
        if (a.fd >= 0) sys.close(a.fd);
    }

    pub fn step(a: *Admin, app: *app_mod.App, loop: *surface.Loop, slot: *?usize) !void {
        const ask = app.ask orelse return a.stop(loop, slot);
        if (ask.what != .admin or ask.state != .trying) return;
        if (a.fd < 0) {
            defer ask.secret.wipe();
            const known = app.apps.find(ask.app.slice()) orelse return app.answer(false);
            a.start(app.gpa, app.env, known, &ask.secret) catch {
                ask.failed(.{}, app.time);
                return app.stir();
            };
            slot.* = try loop.add(a.fd, linux.POLL.IN);
            return;
        }
        if (loop.ready(slot.* orelse return) == 0) return;
        const good = a.opened() orelse return;
        app.started(a.pid, ask.app.slice());
        a.stop(loop, slot);
        if (good) return app.answer(false);
        var b: [80]u8 = undefined;
        ask.failed(fault.sudo(&b, a.said[0..a.said_len]), app.time);
        app.stir();
    }

    fn stop(a: *Admin, loop: *surface.Loop, slot: *?usize) void {
        if (slot.*) |i| loop.remove(i);
        slot.* = null;
        if (a.fd >= 0) sys.close(a.fd);
        a.fd = -1;
    }

    /// It makes its mark once it is in, before the app begins. If it ends without that, sudo refused. Null: neither yet.
    fn opened(a: *Admin) ?bool {
        // What is too much for it is only read.
        var more: [256]u8 = undefined;
        const room = a.said[a.said_len..];
        const n = sys.read(a.fd, if (room.len > 0) room else &more) catch 0;
        const new = if (room.len > 0) room[0..n] else more[0..n];
        if (room.len > 0) a.said_len += n;
        if (std.mem.find(u8, new, fault.mark) != null) return true;
        return if (n == 0) false else null;
    }

    fn start(a: *Admin, gpa: std.mem.Allocator, env: sys.Environ, app: *const apps_mod.App, secret: *Secret) !void {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const s = arena.allocator();
        const words = apps_mod.command(s, env, app) orelse return error.Broken;
        const sudo = spawn.onPath(env, "sudo") orelse return error.Broken;
        var argv: std.ArrayList([*:0]const u8) = .empty;
        // It asks each time (-k), and not in words (-p).
        try argv.appendSlice(s, &.{ "sudo", "-S", "-k", "-p", "", "/bin/sh", "-c", "printf '\\006'; exec \"$@\" </dev/null >/dev/null 2>&1", "sh", "/usr/bin/env" });
        // sudo speaks English for us (fault.zig), the app as before.
        if (env.get("LC_ALL")) |l| try argv.append(s, try s.printSentinel("LC_ALL={s}", .{l}, 0)) else try argv.appendSlice(s, &.{ "-u", "LC_ALL" });
        // Another person's program finds the screen by its whole path.
        if (env.get("WAYLAND_DISPLAY")) |d| {
            const run = env.folder("XDG_RUNTIME_DIR") orelse "";
            try argv.append(s, try s.printSentinel("WAYLAND_DISPLAY={s}{s}{s}", .{ if (d.len > 0 and d[0] == '/') "" else run, if (d.len > 0 and d[0] == '/') "" else "/", d }, 0));
        }
        try argv.appendSlice(s, words);
        const pair = try sys.socketPair();
        errdefer sys.close(pair[0]);
        defer sys.close(pair[1]);
        a.pid = try spawn.spawn(sudo.z(), argv.items, .{ .environ = env, .stdin = pair[1], .stdout = pair[1], .stderr = pair[1], .set = &.{.{ .name = "LC_ALL", .value = "C" }}, .own_session = true });
        a.said_len = 0;
        secret.buf[secret.len] = '\n';
        try sys.writeAll(pair[0], secret.buf[0 .. secret.len + 1]);
        _ = linux.shutdown(pair[0], linux.SHUT.WR);
        a.fd = pair[0];
    }
};

const t = std.testing;

test "letters come and go whole, and nothing of them stays" {
    var s: Secret = .{};
    s.add("a");
    s.add("ü");
    s.add("\n");
    s.add("€");
    try t.expectEqualStrings("aü€", s.buf[0..s.len]);
    try t.expectEqual(3, s.count());
    s.back();
    s.back();
    try t.expectEqualStrings("a", s.buf[0..s.len]);
    s.add(&@as([254]u8, @splat('x')));
    try t.expectEqual(255, s.len);
    s.add("y");
    try t.expectEqual(255, s.len);
    s.wipe();
    try t.expect(std.mem.allEqual(u8, &s.buf, 0));
    s.back();
}

fn end(a: *Admin) !bool {
    while (true) if (a.opened()) |good| return good;
}

test "the right password opens the app, a wrong one doesn't" {
    const dirs = zui.os.private_file.testing_dir;
    const dir = try dirs.make("ryo-admin");
    defer dirs.removeTree(dir.slice()) catch {};
    const sudo = try sys.Path.join(&.{ dir.slice(), "sudo" });
    // One that knows a single password, and lets the rest run as it would.
    try zui.os.private_file.replace(sudo.slice(),
        \\#!/bin/sh
        \\[ "$1 $2 $3" = "-S -k -p" ] || exit 9
        \\read -r word
        \\echo "It speaks first, as sudo does the first time." >&2
        \\sleep 0.05
        \\[ "$word" = "s3cret ü" ] || { echo "Sorry, try again." >&2; exit 1; }
        \\[ "$LC_ALL" = C ] || exit 8
        \\shift 4
        \\exec "$@"
        \\
    );
    _ = try sys.check(linux.chmod(sudo.z(), 0o700));
    var line: [3][400]u8 = undefined;
    const block = [_:null]?[*:0]const u8{
        (try std.fmt.bufPrintSentinel(&line[0], "PATH={s}:/usr/bin:/bin", .{dir.slice()}, 0)).ptr,
        (try std.fmt.bufPrintSentinel(&line[1], "XDG_RUNTIME_DIR={s}", .{dir.slice()}, 0)).ptr,
        "WAYLAND_DISPLAY=wayland-9",
    };
    const env: sys.Environ = .{ .block = &block };
    const out = try sys.Path.join(&.{ dir.slice(), "out" });
    var exec: [900]u8 = undefined;
    const app: apps_mod.App = .{ .id = "x", .name = "X", .icon = "", .file = "", .in = "", .class = "", .terminal = false, .flatpak = false, .exec = try std.fmt.bufPrint(&exec, "/bin/sh -c \"echo $LC_ALL$WAYLAND_DISPLAY > {s}.new; mv {s}.new {s}\"", .{ out.slice(), out.slice(), out.slice() }) };
    var secret: Secret = .{};
    var a: Admin = .{};
    secret.add("wrong");
    try a.start(t.allocator, env, &app, &secret);
    try t.expect(!try end(&a));
    var b: [80]u8 = undefined;
    try t.expectEqual(.password, fault.sudo(&b, a.said[0..a.said_len]).fault);
    try t.expect(!(try spawn.wait(a.pid)).success());
    a.deinit();
    secret.wipe();
    secret.add("s3cret ü");
    try a.start(t.allocator, env, &app, &secret);
    try t.expect(try end(&a));
    a.deinit();
    try t.expect((try spawn.wait(a.pid)).success());
    const said = try zui.os.private_file.readAlloc(t.allocator, out.z(), 1000, null);
    defer t.allocator.free(said);
    try t.expect(std.mem.endsWith(u8, said, "/wayland-9\n") and said[0] == '/');
}
