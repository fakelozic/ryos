//! Which app somebody on the bus is. What they say of themselves counts least: the process behind the
//! connection tells more, by the group it runs in and by its program.

const std = @import("std");
const zui = @import("zui");
const Apps = @import("apps.zig").Apps;
const Known = @import("apps.zig").App;
const sys = zui.os.sys;
const linux = std.os.linux;

/// What is known of a process.
pub const Process = struct {
    /// The group's name, if it is one of an app; `sandboxed`: Flatpak made it, and nobody else can.
    group: Text = .{},
    sandboxed: bool = false,
    /// The name of its program.
    program: Text = .{},
    /// Somebody started it in a terminal, so its group is the terminal's.
    typed: bool = false,
    /// Who started it, or 0.
    parent: u32 = 0,

    const Text = struct {
        buf: [256]u8 = undefined,
        len: usize = 0,
        fn set(s: *Text, words: []const u8) void {
            s.len = @min(words.len, s.buf.len);
            @memcpy(s.buf[0..s.len], words[0..s.len]);
        }
        pub fn slice(s: *const Text) []const u8 {
            return s.buf[0..s.len];
        }
    };

    pub fn look(pid: u32) Process {
        return lookIn("/proc", pid);
    }
    fn lookIn(proc: []const u8, pid: u32) Process {
        var p: Process = .{};
        var path: [600]u8 = undefined;
        var buf: [4096]u8 = undefined;
        if (std.fmt.bufPrintSentinel(&path, "{s}/{d}/cgroup", .{ proc, pid }, 0)) |f| {
            const text = std.mem.trimEnd(u8, slurp(f, &buf), "\n");
            var id: [256]u8 = undefined;
            if (inGroup(text, &id, &p.sandboxed)) |name| p.group.set(name);
        } else |_| {}
        if (std.fmt.bufPrintSentinel(&path, "{s}/{d}/exe", .{ proc, pid }, 0)) |f| {
            const got = linux.readlink(f.ptr, &buf, buf.len);
            if (linux.errno(got) == .SUCCESS) {
                const all = buf[0..got];
                const name = if (std.mem.endsWith(u8, all, " (deleted)")) all[0 .. all.len - 10] else all;
                p.program.set(std.fs.path.basename(name));
            }
        } else |_| {}
        if (std.fmt.bufPrintSentinel(&path, "{s}/{d}/stat", .{ proc, pid }, 0)) |f| {
            const stat = slurp(f, &buf);
            p.typed = hasTerminal(stat);
            p.parent = std.fmt.parseInt(u32, field(stat, 1) orelse "0", 10) catch 0;
        } else |_| {}
        return p;
    }
};

fn slurp(path: [:0]const u8, buf: []u8) []const u8 {
    const fd = sys.open(path.ptr, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0) catch return "";
    defer sys.close(fd);
    return buf[0 .. sys.read(fd, buf) catch 0];
}

/// One of the words of a process's `stat`, counted from behind its name in brackets.
fn field(stat: []const u8, n: usize) ?[]const u8 {
    const end = std.mem.findScalarLast(u8, stat, ')') orelse return null;
    var it = std.mem.tokenizeScalar(u8, stat[end + 1 ..], ' ');
    for (0..n) |_| _ = it.next();
    return it.next();
}
fn hasTerminal(stat: []const u8) bool {
    return !std.mem.eql(u8, field(stat, 4) orelse "0", "0");
}

/// The app that began it. A small tool it calls belongs to it, and so does what was typed in a terminal: that may
/// run in groups of its own, but somebody above it is the app.
pub fn above(apps: *const Apps, pid: u32) ?*const Known {
    var at = pid;
    for (0..32) |_| {
        if (at <= 1) break;
        const p: Process = .look(at);
        if (app(apps, "", &p, "")) |a| return a;
        if (p.group.len > 0) if (apps.owner(p.group.slice())) |a| return a;
        at = p.parent;
    }
    return null;
}

/// The app in the name of a group: "app-NAME-123.scope", "app-NAME@autostart.service",
/// "app-flatpak-NAME-123.scope", with a launcher's name before it.
fn inGroup(text: []const u8, out: *[256]u8, sandboxed: *bool) ?[]const u8 {
    // The innermost group that is an app's.
    var parts = std.mem.splitBackwardsScalar(u8, text, '/');
    while (parts.next()) |part| {
        if (!std.mem.startsWith(u8, part, "app-")) continue;
        var name = part["app-".len..];
        if (std.mem.endsWith(u8, name, ".scope")) {
            name = name[0 .. std.mem.findScalarLast(u8, name, '-') orelse continue];
        } else if (std.mem.endsWith(u8, name, ".service")) {
            name = name[0 .. name.len - ".service".len];
            if (std.mem.findScalar(u8, name, '@')) |i| name = name[0..i] else if (std.mem.findScalarLast(u8, name, '-')) |i| {
                // A number behind it, or a part of the name.
                if (std.mem.trim(u8, name[i + 1 ..], "0123456789abcdef").len == 0) name = name[0..i];
            }
        } else continue;
        sandboxed.* = false;
        for ([_][]const u8{ "flatpak-", "ryo-", "gnome-", "KDE-", "dbus-", "niri-" }) |by| if (std.mem.startsWith(u8, name, by)) {
            sandboxed.* = std.mem.eql(u8, by, "flatpak-");
            name = name[by.len..];
            break;
        };
        // systemd writes other letters as "\x2d".
        var n: usize = 0;
        var i: usize = 0;
        while (i < name.len and n < out.len) : (n += 1) {
            if (name[i] == '\\' and i + 3 < name.len and name[i + 1] == 'x') if (std.fmt.parseInt(u8, name[i + 2 ..][0..2], 16)) |c| {
                out[n] = c;
                i += 4;
                continue;
            } else |_| {};
            out[n] = name[i];
            i += 1;
        }
        return if (n == 0) null else out[0..n];
    }
    return null;
}

/// The installed app, or null: nobody knows it. `hint`: the .desktop file it named. `said`: its name.
pub fn app(apps: *const Apps, hint: []const u8, process: ?*const Process, said: []const u8) ?*const Known {
    if (byHint(apps, hint)) |a| return a;
    if (process) |p| {
        if (p.sandboxed) if (apps.find(p.group.slice())) |a| return a;
        // A program that sends for others is none of its own.
        if (p.program.len > 0) if (apps.owner(p.program.slice())) |a| return a;
    }
    if (said.len > 0) {
        if (apps.owner(said)) |a| return a;
        for (apps.all) |*a| if (std.ascii.eqlIgnoreCase(a.name, said)) return a;
    }
    if (process) |p| if (!p.typed and p.group.len > 0) if (apps.owner(p.group.slice())) |a| return a;
    return null;
}

pub fn byHint(apps: *const Apps, hint: []const u8) ?*const Known {
    var id = hint;
    if (std.mem.endsWith(u8, id, ".desktop")) id = id[0 .. id.len - ".desktop".len];
    if (std.mem.findScalarLast(u8, id, '/')) |i| id = id[i + 1 ..];
    return apps.owner(id);
}

const t = std.testing;

test "the app in a group's name" {
    var b: [256]u8 = undefined;
    var boxed = false;
    for ([_]struct { []const u8, ?[]const u8, bool }{
        .{ "0::/user.slice/user-1000.slice/user@1000.service/app.slice/app-ryo-slack-123.scope", "slack", false },
        .{ "0::/user.slice/user@1000.service/app.slice/app-flatpak-com.discordapp.Discord-77.scope", "com.discordapp.Discord", true },
        .{ "0::/a/app-org.kde.kdeconnect\\x2dapp@autostart.service", "org.kde.kdeconnect-app", false },
        .{ "0::/a/app-gnome-my\\x2dapp-55.scope", "my-app", false },
        .{ "0::/a/app-com.mitchellh.ghostty.service/surfaces.slice/x.scope", "com.mitchellh.ghostty", false },
        .{ "0::/a/app-slack@1f2e3d.service", "slack", false },
        .{ "0::/user.slice/session-2.scope", null, false },
        .{ "0::/a/app-.scope", null, false },
        .{ "0::/a/app-flatpak--1.scope", null, true },
        .{ "", null, true },
    }) |c| {
        const got = inGroup(c[0], &b, &boxed);
        if (c[1]) |want| {
            try t.expectEqualStrings(want, got orelse return error.Missing);
            try t.expectEqual(c[2], boxed);
        } else try t.expect(got == null);
    }
    try t.expect(hasTerminal("12 (a) b) S 1 12 12 34816 12 4194304"));
    try t.expect(!hasTerminal("12 (a b) S 1 12 12 0 -1 4194304") and !hasTerminal(""));
}

test "a real process: ourselves" {
    const p: Process = .look(@intCast(linux.getpid()));
    try t.expect(p.program.len > 0);
    try t.expectEqual(@as(u32, @intCast(linux.getppid())), p.parent);
    try t.expect(Process.look(4_000_000_000).program.len == 0);
}

test "what an app starts belongs to it, also in a group of its own" {
    const me: Process = .look(@intCast(linux.getpid()));
    const block = [_:null]?[*:0]const u8{};
    // Two steps down: a shell, and what runs in it.
    var out: [2]sys.fd_t = undefined;
    _ = try sys.check(linux.pipe2(&out, .{ .CLOEXEC = true }));
    defer sys.close(out[0]);
    const pid = blk: {
        defer sys.close(out[1]);
        break :blk try zui.os.spawn.spawn("/bin/sh", &.{ "sh", "-c", "sleep 20 & echo $!; wait" }, .{ .environ = .{ .block = &block }, .stdout = out[1] });
    };
    defer {
        zui.os.spawn.kill(pid);
        _ = zui.os.spawn.wait(pid) catch {};
    }
    var buf: [40]u8 = undefined;
    const below = try std.fmt.parseInt(u32, std.mem.trim(u8, buf[0..try sys.read(out[0], &buf)], "\n"), 10);
    defer _ = linux.kill(@intCast(below), .TERM);
    var all = [_]Known{.{ .id = me.program.slice(), .name = "Ours", .icon = "", .file = "", .exec = "", .in = "", .class = "", .terminal = false, .flatpak = false }};
    var apps: Apps = undefined;
    apps.all = &all;
    try t.expectEqual(&all[0], above(&apps, below).?);
    all[0].id = "somebody-else";
    try t.expectEqual(null, above(&apps, below));
    try t.expectEqual(null, above(&apps, 0));
}
