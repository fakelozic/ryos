//! The window played headless with made-up apps. The tests play every scene; `zig build shots --
//! DIR` writes each as DIR/NAME.png, to look at without opening a window.

const std = @import("std");
const zui = @import("zui");
const view_mod = @import("view.zig");
/// Where a page starts: under the bar.
const top: f32 = view_mod.bar_height;
const app_mod = @import("app.zig");
const read = @import("read.zig");
const model_mod = @import("model.zig");
const glow = @import("shared").light;
const detail = @import("detail.zig");
const board = @import("board.zig");
const inspect = @import("inspect.zig");
const fonts_mod = @import("fonts.zig");
const services = @import("services.zig");
const units = @import("units.zig");
const startup = @import("startup.zig");
const csv = @import("csv.zig");
const autostart = @import("autostart.zig");
const recorder = @import("recorder.zig");
const Past = @import("past.zig").Past;
const keeping = @import("keeping.zig");
const App = app_mod.App;

const Harness = zui.ui.testing.Harness;
const ms = zui.motion.ms;
const nan = std.math.nan(f32);

const Part = struct { []const u8, []const u8, f32, i64 };
const Made = struct {
    name: []const u8,
    kind: read.Kind = .app,
    /// Processor, memory, graphics, disk, internet when calm.
    v: [5]f32,
    /// Each process with what it does, its share, and the minutes since it started.
    parts: []const Part,
};

/// Nobody's real apps.
const made = [_]Made{
    .{ .name = "Desktop", .kind = .desktop, .v = .{ 2.2, 0.9, 3, 0, 0 }, .parts = &.{ .{ "desktop-shell", "Panel, wallpaper", 5, 318 }, .{ "window-manager", "Draws windows", 4, 318 }, .{ "old-app-support", "Runs older apps", 1, 317 } } },
    .{ .name = "System services", .kind = .background, .v = .{ 1.1, 0.7, 0, 0.4, 0.01 }, .parts = &.{ .{ "system", "Starts everything", 2, 320 }, .{ "sound", "All sound", 3, 318 }, .{ "network", "Keeps you online", 1.4, 319 }, .{ "file-search", "Finds files", 4, 317 } } },
    .{ .name = "Web browser", .v = .{ 5, 2.6, 4, 0.3, 1.4 }, .parts = &.{ .{ "web-browser", "", 5, 131 }, .{ "web-graphics", "Draws pages", 2, 131 }, .{ "web-tab", "One website", 4, 58 }, .{ "web-tab", "One website", 2.6, 130 }, .{ "web-tab", "One website", 1.5, 86 }, .{ "web-tab", "One website", 0.7, 12 }, .{ "web-addon", "Add-ons", 0.8, 131 } } },
    .{ .name = "Code editor", .v = .{ 3, 1.1, 1, 0.2, 0.02 }, .parts = &.{ .{ "code-editor", "", 4, 188 }, .{ "code-hints-with-a-very-long-name", "Small helper", 3, 187 }, .{ "code-search", "Small helper", 0.7, 187 } } },
    .{ .name = "Films", .v = .{ 1.6, 0.09, 2, 0.1, 0.4 }, .parts = &.{.{ "films", "", 3, 41 }} },
    .{ .name = "Notes", .v = .{ 0.6, 0.01, 0, 0, 0 }, .parts = &.{.{ "notes", "", 2, 296 }} },
    .{ .name = "Photos", .v = .{ 0.1, 0.24, 0, 0, 0 }, .parts = &.{ .{ "photos", "", 1, 8 }, .{ "photos-reader", "Small helper", 1, 8 } } },
    .{ .name = "Calculator", .v = .{ 0, 0.004, 0, 0, 0 }, .parts = &.{.{ "calculator", "", 1, 2000 }} },
    .{ .name = "Weather", .v = .{ 0, 0.03, 0, 0, 0.001 }, .parts = &.{.{ "weather", "", 1, 9000 }} },
    .{ .name = "Music", .v = .{ 0.4, 0.12, 0, 0.02, 0.06 }, .parts = &.{ .{ "music", "", 3, 75 }, .{ "music-cover", "Small helper", 1, 75 } } },
    .{ .name = "Terminal", .v = .{ 0.3, 0.08, 0.2, 0, 0 }, .parts = &.{ .{ "terminal", "", 3, 210 }, .{ "shell", "Command line", 1, 210 } } },
};
/// The made-up now: a Friday morning.
const clock: i64 = 1_800_000_000;

const Mood = enum { calm, busy, full, no_gpu, served };

/// Second `n` of a made-up day.
fn sample(out: *read.Sample, mood: Mood, n: u64, without: ?u32) !void {
    _ = out.arena.reset(.retain_capacity);
    out.* = .{ .arena = out.arena };
    const a = out.arena.allocator();
    var random: std.Random.DefaultPrng = .init(n);
    const r = random.random();
    const has_gpu = mood != .no_gpu;
    out.wall = clock - 4000 + @as(i64, @intCast(n));
    out.gpu_shares = has_gpu;
    out.net_shares = true;
    out.machine = .{ .cpu = "Ryzen 5 7600", .cores = 6, .threads = 12, .memory = 15.4, .installed = 16, .memory_kind = "DDR5", .memory_speed = 5600, .slots = 2, .slots_used = 2, .swap = 8, .gpu = if (has_gpu) "Radeon RX 7700" else "", .vram = if (has_gpu) 12 else 0, .disk = "Made-up SSD 1 TB", .disk_dev = "nvme0n1", .free = 412, .net = "Ethernet", .link = "eth0", .siblings = &.{ 0, 1, 2, 3, 4, 5, 0, 1, 2, 3, 4, 5 }, .heat_most = 95, .clock_most = 5.1, .watts_most = 88, .host = "made-up-pc", .system = "Fedora Linux 45", .kernel = "7.3.10", .board = "Made-up B650", .desktop = "KDE Plasma 6.8" };
    out.pressure = .{ .{ .some = .{ 1.12, 0.84, 0.31 }, .full = .{ 0, 0, 0 } }, .{ .some = .{ 0, 0.02, 0.01 }, .full = .{ 0, 0.01, 0 } }, .{ .some = .{ 12.4, 4.18, 1.02 }, .full = .{ 3.5, 1.4, 0.4 } } };
    const t: f32 = @floatFromInt(n);
    var apps: std.ArrayList(read.App) = .empty;
    var procs: std.ArrayList(read.Proc) = .empty;
    var pid: u32 = 900;
    var sum: [5]f32 = @splat(0);
    var threads: f32 = 0;
    for (made, 0..) |m, i| {
        var v = m.v;
        for (&v, 0..) |*x, k| {
            if (k == 1) continue;
            x.* *= 0.75 + 0.5 * r.float(f32);
        }
        if (!has_gpu) v[2] = nan;
        const web = i == 2;
        const code = i == 3;
        const bump = @exp(-std.math.pow(f32, (t - 32) / 8, 2));
        if (mood == .busy and code) {
            const ramp = std.math.pow(f32, std.math.clamp((t - 48) / 20, 0, 1), 1.4);
            v[0] *= 1 + 17 * ramp;
            v[3] *= 1 + 14 * ramp;
        }
        if (mood == .busy and web) v[0] *= 1 + 5.2 * bump;
        if (mood != .busy and web) v[0] *= 1 + 1.1 * bump;
        if (mood == .full and web) v[1] = 9.4 + t * 0.012;
        if (mood == .full and code) v[1] = 2.2;
        if (without == @as(u32, @intCast(i))) {
            // The others keep their numbers.
            pid += 1000 + 7 * @as(u32, @intCast(m.parts.len));
            continue;
        }
        var all: f32 = 0;
        for (m.parts) |p| all += p[2];
        const parent = pid + 7;
        var whole: read.Values = @splat(0);
        const app_no: u32 = @intCast(apps.items.len);
        for (m.parts, 0..) |p, k| {
            var pv: read.Values = @splat(0);
            const part = p[2] / all;
            for (pv[0..5], v) |*o, x| o.* = x * part;
            pv[5] = pv[3] * 0.7;
            pv[6] = pv[4] * 0.9;
            pv[7] = @round(2 + 30 * part);
            for (&whole, pv) |*o, x| o.* += x;
            threads += pv[7];
            pid += 7;
            const root = m.kind != .app and k == 0;
            if (root) for ([_]usize{ 3, 5, 4, 6 }) |q| {
                pv[q] = nan;
            };
            try procs.append(a, .{ .id = @as(u64, pid) << 22, .pid = pid, .parent = if (k == 0) 1 else parent, .app = app_no, .name = p[0], .cmd = p[0], .words = p[1], .user = if (root) "root" else "sam", .group = "app.slice", .started = clock - p[3] * 60, .state = if (k == 0 and pv[0] > 1) .running else .sleeping, .foreign = root, .v = pv, .extra = .{ .known = true, .rss = pv[1] * 1.3, .swap = 0, .fds = 24 } });
        }
        pid += 1000;
        try apps.append(a, .{ .id = 1 << 63 | @as(u64, i + 1), .name = m.name, .icon = "", .kind = m.kind, .v = whole, .parts = @intCast(m.parts.len) });
        for (&sum, v) |*o, x| o.* += x;
    }
    for ([_]read.Kind{ .squeezed, .linux }, [_][]const u8{ "Compressed memory", "Linux and drivers" }, [_]f32{ 1.9, 1.3 }, 0..) |kind, name, gb, i| {
        var v: read.Values = @splat(0);
        v[1] = gb;
        sum[1] += gb;
        const id = 1 << 63 | @as(u64, 100 + i);
        try apps.append(a, .{ .id = id, .name = name, .icon = "", .kind = kind, .v = v, .parts = 0 });
        const names = if (i == 0) [_][]const u8{ "Files in /tmp", "Web browser", "Desktop" } else [_][]const u8{ "Kernel", "Files in use", "Drivers and others" };
        const words = if (i == 0) [_][]const u8{ "Stay until the PC restarts", "Its squeezed part", "Its squeezed part" } else [_][]const u8{ "Linux’s own", "Must stay in memory", "Mostly graphics" };
        for (names, words, [_]f32{ 0.5, 0.3, 0.2 }, 0..) |n2, w2, part, k| {
            v[1] = gb * part;
            try apps.append(a, .{ .id = 1 << 63 | @as(u64, 200 + 10 * i + k), .name = n2, .icon = "", .kind = kind, .v = v, .parts = 0, .of = id, .words = w2 });
        }
    }
    if (mood == .served) for (made_services, 0..) |m, i| if (m[2] == .running) {
        // Of two processes the older one counts, though its number is higher.
        for ([_]u32{ 132, 131 }, [_]i64{ 9000, 60 }) |first, age| try procs.append(a, .{ .id = @as(u64, first + i * 9) << 22, .pid = @intCast(first + i * 9), .parent = 1, .app = 1, .name = m[0], .user = if (m[3]) "sam" else "root", .group = try a.print("{s}/{s}.service", .{ if (m[3]) "/user.slice/user-1000.slice/user@1000.service/session.slice" else "/system.slice", m[0] }), .started = clock - age, .v = @splat(0) });
        apps.items[1].parts += 2;
    };
    for (0..5) |k| out.facts[k] = sum[k];
    out.cores = try a.alloc(u8, 12);
    for (out.cores, 0..) |*c, i| {
        const k: f32 = @floatFromInt(i);
        const wave = 9 * @sin(t / 5 + 2.1 * k) + 5 * @sin(t / 2.3 + k);
        c.* = @intFromFloat(std.math.clamp(sum[0] + wave, 0, 100));
    }
    out.fact(.net).* += 0.2 * r.float(f32);
    if (!has_gpu) out.fact(.gpu).* = nan;
    out.fact(.read).* = sum[3] * 0.7;
    out.fact(.down).* = sum[4] * 0.9;
    out.fact(.clock).* = if (mood == .busy) 4.6 else 1.4;
    out.fact(.heat).* = if (mood == .busy) 71 else 49;
    out.fact(.swap).* = 0.2;
    out.fact(.vram).* = if (has_gpu) 2.1 else nan;
    out.fact(.decode).* = if (has_gpu) @max(0, 22 * @sin(t / 9)) else nan;
    out.fact(.encode).* = if (has_gpu) 0 else nan;
    out.fact(.gpu_heat).* = if (has_gpu) 46 else nan;
    out.fact(.cpu_watts).* = nan;
    out.fact(.watts).* = if (has_gpu) 31 else nan;
    out.fact(.stall_cpu).* = 1.12;
    out.fact(.stall_mem).* = 0;
    out.fact(.stall_io).* = 12.4;
    out.disks = try a.dupe(read.Moved, &.{
        .{ .name = "nvme0n1", .read = sum[3] * 0.6, .wrote = sum[3] * 0.3 },
        .{ .name = "sda", .read = sum[3] * 0.1, .wrote = 0 },
    });
    out.apps = apps.items;
    out.procs = procs.items;
}
/// The number of the first process of `made[i]`.
fn pidOf(i: usize) u32 {
    var pid: u32 = 907;
    for (made[0..i]) |m| pid += 1000 + 7 * @as(u32, @intCast(m.parts.len));
    return pid;
}

/// Nobody's real services: name, what it is, how it is, and whether it is the person's.
const made_services = [_]struct { []const u8, []const u8, units.State, bool }{
    .{ "network", "Network management", .running, false },
    .{ "sound", "Audio and video", .running, true },
    .{ "wireless", "Wireless devices nearby", .running, false },
    .{ "remote-login", "Remote login", .running, false },
    .{ "printing", "Printing", .running, false },
    .{ "systemd-journald", "System journal", .running, false },
    .{ "dbus-broker", "Message bus", .running, false },
    .{ "scheduler", "Scheduled tasks", .running, false },
    .{ "polkit", "Authorization", .running, false },
    .{ "power", "Power management", .running, false },
    .{ "disks", "Storage devices", .running, false },
    .{ "neighbours", "Local discovery", .running, false },
    .{ "firewall", "Firewall", .running, false },
    .{ "names", "DNS resolver", .running, false },
    .{ "colours", "Colour management", .running, true },
    .{ "a-backup-with-a-very-long-name-that-never-seems-to-end", "Copies everything you have to another place every night, slowly", .failed, false },
    .{ "web-server", "", .stopped, false },
    .{ "photo-sync", "Sends photos to another computer", .stopped, true },
};

/// What opens at login.
const made_startup = [_]struct { []const u8, bool }{ .{ "Backup", false }, .{ "Calendar with a very long name that says all it can do for you", true }, .{ "Music", true }, .{ "Notes", true }, .{ "Photos", false }, .{ "Terminal", false }, .{ "Watchtower", false }, .{ "Web browser", true } };

/// How the made-up reader answers.
const Teller = struct {
    /// Says nothing at all.
    dumb: bool = false,
    /// How each of `made_services` is now; null: not named.
    states: [made_services.len]?units.State = blk: {
        var x: [made_services.len]?units.State = undefined;
        for (&x, made_services) |*o, m| o.* = m[2];
        break :blk x;
    },
    /// Which of `made_startup` are on, and how long the PC took to start.
    on: [made_startup.len]bool = blk: {
        var x: [made_startup.len]bool = undefined;
        for (&x, made_startup) |*o, m| o.* = m[1];
        break :blk x;
    },
    boot: u64 = 32_819,
    /// Neither the PC's bus nor the session's answers.
    silent: bool = false,
    /// So many disks, up to three.
    drives: usize = 3,
    refused: detail.Refused = .{},
    /// A command line of so many words.
    words: usize = 0,
    many: bool = false,
    lowest: i8 = 0,
    /// The PC tells nothing of itself.
    bare: bool = false,
    /// Looks taken.
    looks: u64 = 0,

    /// What `detail.read` would say of a made-up process.
    fn answer(t: *Teller, a: std.mem.Allocator, to: detail.Ask, now: u64) !detail.Detail {
        t.looks += 1;
        if (!to.part.near() and to.part != .services and to.part != .startup) return tellOf(t, a, to, now);
        const pid = if (to.pids.len > 0) to.pids[0] else 0;
        var d: detail.Detail = .{ .part = to.part, .at = now, .refused = t.refused, .parent = "session", .nice = 0, .lowest = t.lowest };
        if (d.refused.of == 0) d.refused.of = @intCast(to.pids.len);
        const closed = d.refused.all();
        switch (to.part) {
            .overview, .threads => {
                var w: std.Io.Writer.Allocating = .init(a);
                try w.writer.writeAll("/usr/bin/made-up --new-window");
                for (0..t.words) |i| try w.writer.print(" --setting-{d}=/srv/made-up/a/longer/path/{d}", .{ i, i * i });
                d.cmd = w.written();
                d.cmd_len = d.cmd.len;
                if (to.part == .threads) {
                    const names = [_][]const u8{ "made-up", "io worker", "event loop", "compositor", "pool 1", "pool 2", "pool 3", "sound", "disk cache", "timer" };
                    d.threads = try a.alloc(detail.Thread, names.len);
                    // After the first look, the later ones did more.
                    for (d.threads, names, 0..) |*o, n, i| o.* = .{ .id = pid + @as(u32, @intCast(i)), .name = n, .used = (20 - i) * 1_000_000_000 + t.looks * i * 20_000_000 };
                }
            },
            .files => if (!closed) {
                const some = [_][]const u8{ "/dev/null", "/usr/lib64/libmade-up.so.2", "/home/sam/.config/made-up/settings", "/home/sam/.cache/made-up/pages/index-of-everything-seen-this-week.sqlite", "/home/sam/Documents/a report.odt", "/memfd:shared pictures (deleted)", "anon_inode:[eventpoll]" };
                const n: usize = if (t.many) detail.most_files else some.len;
                d.files = try a.alloc(detail.File, n);
                for (d.files, 0..) |*f, i| f.* = if (i < some.len) .{ .fd = @intCast(i * 3), .path = some[i], .times = if (i == 6) 12 else 1 } else .{ .fd = @intCast(i * 3), .path = try a.print("/srv/made-up/part-{d}", .{i}) };
                d.pipes = 12;
                d.sockets = 96;
                if (t.many) d.more_files = 3512;
            },
            .sockets => if (!closed) {
                const some = [_]detail.Link{
                    .{ .udp = false, .state = .established, .local = "192.0.2.7:50110", .remote = "192.0.2.80:443", .inode = 11 },
                    .{ .udp = false, .state = .closing, .local = "[2001:db8:2222:3333:4444:5555:6666:7777]:50112", .remote = "[2001:db8:aaaa:bbbb:cccc:dddd:eeee:ffff]:443", .inode = 12 },
                    .{ .udp = true, .state = .open, .local = "0.0.0.0:5353", .remote = "", .inode = 13 },
                };
                d.links = try a.dupe(detail.Link, &some);
                d.unix = 7;
                d.unix_names = try a.dupe([]const u8, &.{ "/run/made-up/bus", "@made-up-display" });
            },
            .linux => d.linux = .{ .rss = 4_600 << 20, .pss = if (closed) null else 3_400 << 20, .swap = 0, .policy = "SCHED_OTHER", .cpus = "0-11", .wait = "ep_poll", .fds = if (closed) null else 1162, .limit = .{ 1024, 524288 }, .switches = .{ 1_234_567, 8_910 }, .group = "/user.slice/made-up.slice/app.slice/app-made-up.scope", .groups = 1, .quota = detail.Linux.unlimited, .weight = 100, .group_memory = 3_900 << 20, .group_limit = detail.Linux.unlimited, .tasks = 149, .kills = 0 },
            .services => {
                d.silent = @splat(t.silent);
                var out: std.ArrayList(units.Service) = .empty;
                if (!t.silent) for (made_services, t.states) |m, state| if (state) |s| {
                    try out.append(a, .{ .name = m[0], .words = m[1], .state = s, .mine = m[3] });
                };
                if (t.many) for (0..200) |i| try out.append(a, .{ .name = try a.print("made-up-{d:0>3}", .{i}), .words = "One of many", .state = if (i % 3 == 0) .stopped else .running });
                units.Units.sort(out.items);
                d.services = out.items;
            },
            .startup => {
                d.boot = t.boot;
                const n: usize = if (t.silent) 0 else if (t.many) 60 else t.on.len;
                d.startup = try a.alloc(autostart.Entry, n);
                for (d.startup, 0..) |*e, i| e.* = if (i < t.on.len) .{ .file = try a.print("made-up-{d}.desktop", .{i}), .name = made_startup[i][0], .on = t.on[i] } else .{ .file = try a.print("made-up-{d}.desktop", .{i}), .name = try a.print("One of many {d}", .{i}), .on = i % 2 == 0 };
            },
            else => {},
        }
        return d;
    }
};

/// What `detail.Worker` would say of a made-up PC.
fn tellOf(t: *Teller, a: std.mem.Allocator, to: detail.Ask, now: u64) !detail.Detail {
    var d: detail.Detail = .{ .part = to.part, .at = now };
    if (t.bare) return d;
    const h = &d.hard;
    const n = t.looks;
    switch (to.part) {
        .pc => {
            try tellDisks(t, a, h);
            h.load = .{ 2.24, 1.88, 1.03 };
            h.up = 19_260 + n;
            h.clock = 1845;
            h.fan = 34;
            h.speed = 1000;
            h.moved = .{ 4_510_000_000 + n * 1_400_000, 325_000_000 + n * 90_000 };
            d.about = .{ .running = 31, .failed = 1, .at_login = 4 };
            d.boot = t.boot;
        },
        .cpu => h.* = .{ .l3 = 32 << 20, .load = .{ 2.24, 1.88, 1.03 }, .up = 19_260 + n, .virt = "AMD-V", .virt_on = true, .governor = "schedutil", .running = 3, .blocked = 1, .switches = .{ .sum = 9_000_000 + n * 12_345 } },
        .mem => h.* = .{ .cached = 4.1, .dirty = 0.012, .swaps = "/dev/zram0", .faults = .{ .sum = 5000 + n * 3 } },
        .gpu => h.* = .{ .driver = "amdgpu", .clock = 1845, .clock_most = 2600, .memory_clock = 2250, .fan = 34, .heat_most = 100, .watts_most = 245, .link = .{ 3, 16 }, .link_most = .{ 4, 16 }, .held = try a.dupe(board.Held, &.{ .{ .pid = pidOf(4), .much = 0.9 }, .{ .pid = pidOf(0) + 7, .much = 0.5 }, .{ .pid = pidOf(2) + 7, .much = 0.4 }, .{ .pid = pidOf(0), .much = 0.2 }, .{ .pid = 5, .much = 0.05 } }) },
        .disk => {
            h.device = "nvme0n1";
            try tellDisks(t, a, h);
        },
        .net => {
            h.* = .{ .local = "192.0.2.7", .gateway = "192.0.2.1", .speed = 2500, .mtu = 1500, .packets_in = .{ .sum = n * 846 }, .packets_out = .{ .sum = n * 132 }, .dropped = .{ 2, 0 }, .errors = .{ 0, 0 } };
            if (to.pids.len > 5) h.talks = try a.dupe(board.Talk, &.{ .{ .pid = to.pids[0], .remote = "192.0.2.80:443", .times = 13 }, .{ .pid = to.pids[3], .remote = "[2001:db8:aaaa:bbbb:cccc:dddd:eeee:ffff]:443" }, .{ .pid = to.pids[5], .remote = "198.51.100.4:3478", .udp = true }, .{ .pid = 0, .remote = "203.0.113.9:22" } });
            d.refused = .{ .count = 1, .of = 16, .other = true };
        },
        else => {},
    }
    return d;
}

fn tellDisks(t: *const Teller, a: std.mem.Allocator, h: *board.Hard) !void {
    const n = t.looks;
    h.systems = try a.dupe(board.System, &.{ .{ .at = "/, /home", .kind = "btrfs", .used = 518, .all = 930, .drive = "nvme0n1" }, .{ .at = "/boot", .kind = "ext4", .used = 0.61, .all = 1.9, .drive = "nvme0n1" }, .{ .at = "/run/media/sam/Holiday pictures", .kind = "exfat", .used = 57, .all = 59, .drive = "sda" }, .{ .at = "/srv/together", .kind = "xfs", .used = 1200, .all = 3700 } });
    const all = [_]board.Drive{
        .{ .name = "nvme0n1", .model = "Made-up SSD 1 TB", .size = 1000, .heat = 42, .heat_most = 84, .health = .{ .left = 98, .state = .good }, .scheduler = "none", .in_flight = 2, .reads = .{ .sum = 1000 + n * 312 }, .writes = .{ .sum = 1000 + n * 498 }, .spent = .{ .sum = 1000 + n * 97 }, .busy = .{ .sum = n * 62 } },
        .{ .name = "sda", .model = "Old Spinning Disk", .size = 64, .heat = 31, .health = .{ .state = .failing }, .scheduler = "mq-deadline", .in_flight = 0, .reads = .{ .sum = n * 40 }, .writes = .{ .sum = 9 }, .spent = .{ .sum = n * 980 }, .busy = .{ .sum = n * 990 } },
        .{ .name = "sdb", .model = "Memory stick", .size = 62 },
    };
    h.drives = try a.dupe(board.Drive, all[0..t.drives]);
}

pub const Scene = struct {
    name: []const u8,
    /// What shows from the start.
    page: app_mod.Page = .activity,
    mood: Mood = .busy,
    dark: bool = true,
    /// It is RyOS, in these colours.
    colors: ?zui.dbus.portal.Colors = null,
    /// Tall enough for all of a page. What a scene or a test clicks by its place is there in this size; the size the
    /// window opens with has scenes of its own ("opens-…").
    size: [2]u32 = .{ 980, 1000 },
    scale: zui.draw.Scale = .one,
    seconds: u64 = 70,
    /// What was recorded before the window opened.
    past: []const Span = &.{},
    run: *const fn (*Play) anyerror!void = idle,
};

/// So many seconds nobody recorded, then so many that are. The last one may be only the first part: the
/// recorder had ended before the window opened.
const Span = struct { gap: u32 = 0, seconds: u32 = 0 };
const partly = [_]Span{ .{ .seconds = 1100 }, .{ .gap = 700, .seconds = 800 }, .{ .gap = 240 } };

pub const scenes = [_]Scene{
    // As large as the window opens.
    .{ .name = "opens-activity", .size = view_mod.start_size },
    .{ .name = "opens-overview", .size = view_mod.start_size, .page = .overview },
    .{ .name = "opens-hardware", .size = view_mod.start_size, .dark = false, .run = hardwareCpu },
    .{ .name = "opens-services", .size = view_mod.start_size, .mood = .served, .run = servicesPage },
    .{ .name = "opens-inspect", .size = view_mod.start_size, .run = inspectApp },
    .{ .name = "activity" },
    .{ .name = "light", .dark = false },
    // In RyOS, in Pond.
    .{ .name = "ryos", .colors = zui.dbus.look.sample(true).colors },
    .{ .name = "ryos-light", .dark = false, .colors = zui.dbus.look.sample(false).colors },
    .{ .name = "ryos-overview-light", .page = .overview, .dark = false, .colors = zui.dbus.look.sample(false).colors },
    .{ .name = "calm-light", .dark = false, .mood = .calm },
    .{ .name = "pink-tree", .run = pinkTree },
    .{ .name = "full-memory", .mood = .full, .dark = false, .run = memory },
    .{ .name = "hover", .run = hover },
    .{ .name = "hover-left", .dark = false, .run = hoverLeft },
    .{ .name = "pin", .run = pin },
    .{ .name = "open-picked", .run = openPicked },
    .{ .name = "processes", .dark = false, .run = everyProcess },
    .{ .name = "no-graph", .run = graphHidden },
    .{ .name = "no-graph-pinned", .dark = false, .run = graphHiddenPinned },
    .{ .name = "no-graph-small", .size = view_mod.min_size, .run = graphHiddenPinned },
    .{ .name = "stuck", .size = .{ 980, 520 }, .run = stuckApp },
    .{ .name = "stuck-tree", .size = .{ 980, 480 }, .dark = false, .run = stuckTree },
    .{ .name = "nobodys-memory", .run = memoryNobodys },
    .{ .name = "sorted", .run = sorted },
    .{ .name = "search", .run = search },
    .{ .name = "no-match", .dark = false, .run = noMatch },
    .{ .name = "many-columns", .run = manyColumns },
    .{ .name = "ask", .dark = false, .run = ask },
    .{ .name = "ask-force", .run = askForce },
    .{ .name = "menu-range", .run = menuRange },
    .{ .name = "menu-columns", .run = menuColumns },
    .{ .name = "menu-more", .dark = false, .run = menuMore },
    .{ .name = "menu-colours", .run = menuColours },
    .{ .name = "menu-row", .run = menuRow },
    .{ .name = "pressure", .run = pressure },
    .{ .name = "users", .dark = false, .run = users },
    .{ .name = "help", .run = help },
    .{ .name = "inspect", .run = inspectApp },
    .{ .name = "inspect-unfolded", .dark = false, .run = inspectUnfolded },
    .{ .name = "inspect-process", .run = inspectProcess },
    .{ .name = "inspect-threads", .dark = false, .run = inspectThreads },
    .{ .name = "inspect-long", .run = inspectLong },
    .{ .name = "inspect-files", .run = inspectFiles },
    .{ .name = "inspect-files-many", .dark = false, .run = inspectMany },
    .{ .name = "inspect-sockets", .run = inspectSockets },
    .{ .name = "inspect-linux", .run = inspectLinux },
    .{ .name = "inspect-linux-end", .dark = false, .run = inspectLinuxEnd },
    .{ .name = "inspect-control", .run = inspectControl },
    .{ .name = "inspect-priority", .dark = false, .run = inspectPriority },
    .{ .name = "inspect-suspended", .run = inspectSuspended },
    .{ .name = "inspect-protected", .run = inspectProtected },
    .{ .name = "inspect-refused", .run = inspectRefused },
    .{ .name = "inspect-refused-linux", .dark = false, .run = inspectRefusedLinux },
    .{ .name = "inspect-refused-some", .run = inspectRefusedSome },
    .{ .name = "inspect-refused-files", .dark = false, .run = inspectRefusedFiles },
    .{ .name = "inspect-refused-asking", .run = inspectAsking },
    .{ .name = "inspect-refused-control", .run = inspectRefusedControl },
    .{ .name = "inspect-past", .run = inspectPast },
    .{ .name = "inspect-past-linux", .dark = false, .run = inspectPastLinux },
    .{ .name = "inspect-small", .size = view_mod.min_size, .run = inspectLinux },
    .{ .name = "inspect-1.25", .scale = .{ .per120 = 150 }, .run = inspectUnfolded },
    .{ .name = "inspect-2", .scale = .whole(2), .dark = false, .run = inspectPink },
    .{ .name = "unlock", .run = unlock },
    .{ .name = "unlock-light", .dark = false, .run = unlock },
    .{ .name = "disk", .run = disk },
    .{ .name = "network", .dark = false, .run = network },
    .{ .name = "overview", .page = .overview },
    .{ .name = "overview-light", .page = .overview, .dark = false },
    .{ .name = "overview-hover", .page = .overview, .mood = .calm, .run = overviewHover },
    .{ .name = "overview-end", .page = .overview, .run = overviewEnd },
    .{ .name = "overview-end-light", .page = .overview, .dark = false, .run = overviewEnd },
    .{ .name = "overview-one-disk", .page = .overview, .run = overviewDisk1 },
    .{ .name = "overview-pinned", .page = .overview, .dark = false, .run = overviewPinned },
    .{ .name = "overview-no-graphics", .page = .overview, .mood = .no_gpu },
    .{ .name = "overview-bare", .page = .overview, .dark = false, .run = overviewBare },
    .{ .name = "overview-unknown", .page = .overview, .run = overviewDumb },
    .{ .name = "overview-first-look", .page = .overview, .seconds = 0 },
    .{ .name = "overview-small", .page = .overview, .size = view_mod.min_size },
    .{ .name = "overview-small-end", .page = .overview, .size = view_mod.min_size, .dark = false, .run = overviewEnd },
    .{ .name = "overview-wide", .page = .overview, .size = .{ 1500, 1000 } },
    .{ .name = "overview-1.25", .page = .overview, .scale = .{ .per120 = 150 } },
    .{ .name = "overview-2", .page = .overview, .scale = .whole(2), .dark = false },
    .{ .name = "hardware", .run = hardwareCpu },
    .{ .name = "hardware-light", .dark = false, .run = hardwareCpu },
    .{ .name = "hardware-end", .dark = false, .run = hardwareEnd },
    .{ .name = "hardware-rights", .run = hardwareOpen },
    .{ .name = "hardware-memory", .dark = false, .run = hardwareMemory },
    .{ .name = "hardware-memory-end", .run = hardwareMemoryEnd },
    .{ .name = "hardware-memory-lit", .mood = .full, .run = hardwareMemoryLit },
    .{ .name = "hardware-graphics", .run = hardwareGraphics },
    .{ .name = "hardware-graphics-end", .dark = false, .run = hardwareGraphicsEnd },
    .{ .name = "hardware-no-graphics", .dark = false, .mood = .no_gpu, .run = hardwareNoGraphics },
    .{ .name = "hardware-disk", .run = hardwareDisk },
    .{ .name = "hardware-disk-end", .dark = false, .run = hardwareDiskEnd },
    .{ .name = "hardware-disk-failing", .run = hardwareDisk2 },
    .{ .name = "hardware-disk-not-mounted", .run = hardwareDisk3 },
    .{ .name = "hardware-one-disk", .dark = false, .run = hardwareDisk1 },
    .{ .name = "hardware-no-disk", .run = hardwareNoDisk },
    .{ .name = "hardware-network", .dark = false, .run = hardwareNetwork },
    .{ .name = "hardware-pinned", .run = hardwarePinned },
    .{ .name = "hardware-pinned-disk", .dark = false, .run = hardwarePinnedDisk },
    .{ .name = "hardware-pinned-network", .run = hardwarePinnedNetwork },
    .{ .name = "hardware-first-look", .seconds = 0, .run = hardwareBare },
    .{ .name = "hardware-small", .size = view_mod.min_size, .run = hardwareCpu },
    .{ .name = "hardware-small-memory", .size = view_mod.min_size, .run = hardwareMemory },
    .{ .name = "hardware-small-graphics", .size = view_mod.min_size, .run = hardwareGraphicsEnd },
    .{ .name = "hardware-small-disk", .size = view_mod.min_size, .dark = false, .run = hardwareDiskEnd },
    .{ .name = "hardware-1.25", .scale = .{ .per120 = 150 }, .run = hardwareCpu },
    .{ .name = "hardware-2", .scale = .whole(2), .dark = false, .run = hardwareEnd },
    .{ .name = "no-graphics-card", .mood = .no_gpu, .run = graphics },
    .{ .name = "hour", .seconds = 1900, .run = hour },
    .{ .name = "first-look", .seconds = 0 },
    .{ .name = "after-9-seconds", .seconds = 9 },
    .{ .name = "small", .size = .{ 620, 680 }, .run = openPicked },
    .{ .name = "low", .size = view_mod.min_size, .run = openPicked },
    .{ .name = "wide", .size = .{ 1500, 1000 }, .dark = false },
    .{ .name = "scale-1.25", .scale = .{ .per120 = 150 } },
    .{ .name = "scale-2", .scale = .whole(2), .dark = false },
    .{ .name = "services", .mood = .served, .run = servicesHover },
    .{ .name = "services-light", .mood = .served, .dark = false, .run = servicesEnd },
    .{ .name = "services-1.25", .mood = .served, .scale = .{ .per120 = 150 }, .run = servicesHover },
    .{ .name = "services-2", .mood = .served, .scale = .whole(2), .dark = false, .run = servicesHover },
    .{ .name = "services-small", .mood = .served, .size = view_mod.min_size, .run = servicesPage },
    .{ .name = "services-wide", .mood = .served, .size = .{ 1500, 1000 }, .run = servicesPage },
    .{ .name = "services-search", .mood = .served, .run = servicesSearch },
    .{ .name = "services-no-match", .mood = .served, .dark = false, .run = servicesNoMatch },
    .{ .name = "services-ask", .mood = .served, .run = servicesAsk },
    .{ .name = "services-ask-light", .mood = .served, .dark = false, .run = servicesAskMine },
    .{ .name = "services-under-way", .mood = .served, .run = servicesUnderWay },
    .{ .name = "services-under-way-light", .mood = .served, .dark = false, .run = servicesUnderWay },
    .{ .name = "services-refused", .mood = .served, .run = servicesRefused },
    .{ .name = "services-pinned", .mood = .served, .run = servicesPinned },
    .{ .name = "services-nothing-yet", .mood = .served, .run = servicesNothingYet },
    .{ .name = "services-silent", .mood = .served, .dark = false, .run = servicesSilent },
    .{ .name = "services-200", .mood = .served, .run = servicesMany },
    .{ .name = "startup", .run = startupHover },
    .{ .name = "startup-light", .dark = false, .run = startupPage },
    .{ .name = "startup-1.25", .scale = .{ .per120 = 150 }, .run = startupHover },
    .{ .name = "startup-2", .scale = .whole(2), .dark = false, .run = startupHover },
    .{ .name = "startup-small", .size = view_mod.min_size, .run = startupPage },
    .{ .name = "startup-half-way", .run = startupHalfWay },
    .{ .name = "startup-failed", .dark = false, .run = startupFailed },
    .{ .name = "startup-pinned", .run = startupPinned },
    .{ .name = "startup-nothing-yet", .run = startupNothingYet },
    .{ .name = "startup-none", .dark = false, .run = startupNone },
    .{ .name = "startup-many", .run = startupMany },
    .{ .name = "past-hour", .past = &.{.{ .seconds = 3590 }}, .seconds = 10, .run = hour },
    .{ .name = "past-just-opened", .past = &.{.{ .seconds = 70 }}, .seconds = 0 },
    .{ .name = "past-few-seconds", .dark = false, .past = &.{.{ .seconds = 60 }}, .seconds = 12 },
    .{ .name = "past-partly", .dark = false, .past = &partly, .seconds = 100, .run = hour },
    .{ .name = "past-partly-graphics", .past = &partly, .seconds = 100, .run = pastGraphics },
    .{ .name = "past-short-gap", .past = &.{ .{ .seconds = 25 }, .{ .gap = 9, .seconds = 10 } }, .seconds = 8 },
    .{ .name = "past-second", .past = &.{.{ .seconds = 60 }}, .seconds = 12, .run = pin },
    .{ .name = "past-second-disk", .dark = false, .past = &.{.{ .seconds = 60 }}, .seconds = 12, .run = pastDisk },
    .{ .name = "past-second-processes", .dark = false, .past = &.{.{ .seconds = 60 }}, .seconds = 12, .run = pastProcesses },
    .{ .name = "past-second-tree", .past = &.{.{ .seconds = 60 }}, .seconds = 12, .run = pastTree },
    .{ .name = "past-second-search", .past = &.{.{ .seconds = 60 }}, .seconds = 12, .run = pastSearch },
    .{ .name = "past-second-nobody-knows", .past = &.{ .{ .seconds = 25 }, .{ .gap = 9, .seconds = 10 } }, .seconds = 8, .run = pastGap },
    .{ .name = "past-second-inspect", .past = &.{.{ .seconds = 60 }}, .seconds = 12, .run = inspectPast },
    .{ .name = "past-second-inspect-linux", .dark = false, .past = &.{.{ .seconds = 60 }}, .seconds = 12, .run = inspectPastLinux },
    .{ .name = "past-second-overview", .page = .overview, .past = &.{.{ .seconds = 60 }}, .seconds = 12, .run = overviewPinned },
    .{ .name = "past-hardware", .past = &.{.{ .seconds = 70 }}, .seconds = 1, .run = hardwareCpu },
    .{ .name = "past-second-hardware", .dark = false, .past = &.{.{ .seconds = 60 }}, .seconds = 12, .run = hardwarePinned },
    .{ .name = "past-second-services", .mood = .served, .past = &.{.{ .seconds = 60 }}, .seconds = 12, .run = servicesPinned },
    .{ .name = "past-overview", .page = .overview, .past = &.{.{ .seconds = 70 }}, .seconds = 1 },
    .{ .name = "past-overview-short-gap", .page = .overview, .dark = false, .past = &.{ .{ .seconds = 25 }, .{ .gap = 9, .seconds = 10 } }, .seconds = 8 },
    .{ .name = "recording-off", .run = recordingOff },
    .{ .name = "recording-on", .dark = false, .run = recordingOn },
    .{ .name = "recording-failed", .run = recordingFailed },
    .{ .name = "recording-stopped", .dark = false, .run = recordingStopped },
    .{ .name = "recording-small", .size = view_mod.min_size, .run = recordingOn },
};

pub const Play = struct {
    h: *Harness,
    app: *App,
    out: read.Sample,
    mood: Mood,
    n: u64 = 0,
    without: ?u32 = null,
    teller: Teller = .{},
    fresh: detail.Look,

    fn draw(ui: *zui.Ui, p: *Play) void {
        view_mod.view(ui, p.app);
    }
    pub fn frame(p: *Play) !void {
        // The answer is there before the next picture.
        if (p.app.wants()) |w| if (if (w.part.near()) w.key != p.app.inspect.look.key or w.part != p.app.inspect.look.detail.part else p.app.board() == null) try p.tell();
        _ = try p.h.frame(draw, p);
    }
    /// The reader's answer to what the window wants to know.
    pub fn tell(p: *Play) !void {
        if (p.teller.dumb) return;
        const to = p.app.wants() orelse return;
        p.fresh.clear();
        p.fresh.key = to.key;
        p.fresh.detail = try p.teller.answer(p.fresh.arena.allocator(), to, p.h.now);
        p.app.learn(&p.fresh);
        p.h.ui.refresh();
    }
    /// One second's numbers, nothing drawn.
    pub fn quick(p: *Play) !void {
        p.n += 1;
        try sample(&p.out, p.mood, p.n, p.without);
        try p.app.take(&p.out, p.h.now);
        try p.tell();
        p.h.ui.refresh();
    }
    /// The window opens now, and a recorder ran before: all as it is for real but for the reading.
    fn open(p: *Play, spans: []const Span) !void {
        const gpa = p.app.gpa;
        const second_ns = std.time.ns_per_s;
        var log: recorder.Log = try .init();
        defer log.deinit();
        var at: u64 = second_ns;
        var last: u64 = 0;
        for (spans) |s| {
            p.n += s.gap;
            for (0..s.seconds) |i| {
                p.n += 1;
                try sample(&p.out, p.mood, p.n, p.without);
                // What isn't recorded, as with a card that is asked with a library.
                for (&p.out.facts, 0..) |*v, k| switch (@as(model_mod.Fact, @fromBackingInt(@intCast(k)))) {
                    .gpu, .vram, .decode, .encode, .gpu_heat, .watts, .clock, .cpu_watts, .stall_cpu, .stall_mem, .stall_io => v.* = nan,
                    else => {},
                };
                log.add(&p.out, if (i == 0) s.gap else 0);
                last = p.n * second_ns;
            }
            at = p.n * second_ns;
        }
        // Its first look stands for the newest second, or for one of its own when that was long ago.
        const told = try recorder.tell(&log, last, gpa);
        defer gpa.free(told);
        var past = (try Past.from(gpa, told, last)).?;
        const late = at > last;
        if (late) p.n += 1;
        try sample(&p.out, p.mood, p.n, p.without);
        const joined = try past.join(&p.out, if (late) at + second_ns else at + second_ns / 5);
        try p.app.begin(joined.model, p.h.now);
        try p.tell();
        p.h.ui.refresh();
    }
    /// One second goes by: its numbers, the slide, and the rest.
    pub fn second(p: *Play) !void {
        try p.quick();
        try p.frame();
        p.h.advance(ms(1000));
        try p.frame();
    }
    pub fn click(p: *Play, x: f32, y: f32) !void {
        p.h.move(x, y);
        try p.frame();
        p.h.press(x, y);
        try p.frame();
        p.h.release(x, y);
        try p.frame();
        try p.frame();
    }
    /// The wheel, until the row of `name` is in sight.
    pub fn find(p: *Play, name: []const u8) !void {
        p.h.ui.refresh();
        try p.frame();
        const l = p.app.list;
        const y = try p.row(name);
        if (y > l.y + 20 and y < l.bottom() - 20) return;
        _ = p.app.wheel(l.x + 50, l.y + 5, 0, y - l.y - l.h / 2);
        p.h.ui.refresh();
        try p.frame();
    }
    /// Well after the last click: not a double one.
    pub fn pick(p: *Play, name: []const u8) !void {
        p.h.advance(ms(700));
        try p.find(name);
        try p.click(300, try p.row(name));
    }
    pub fn fold(p: *Play, name: []const u8) !void {
        try p.find(name);
        try p.click(view_mod.edgeOf(p.width()) + 4, try p.row(name));
    }
    pub fn width(p: *Play) f32 {
        return @floatFromInt(p.h.size[0]);
    }
    /// The middle of the row of `name`.
    pub fn row(p: *Play, name: []const u8) !f32 {
        for (p.app.rows.items, 0..) |r, i| {
            if (std.mem.eql(u8, r.item.name, name)) return p.app.list.y + (@as(f32, @floatFromInt(i)) + 0.5) * p.app.row_height - p.app.scroll;
        }
        return error.NoSuchRow;
    }
    /// The corner of the small window.
    pub fn sheet(p: *Play) [2]f32 {
        const W = p.width();
        const H: f32 = @floatFromInt(p.h.size[1]);
        return .{ @round((W - 510) / 2), @round((H - inspect.height) * 0.42) };
    }
    pub fn tab(p: *Play, name: []const u8) !void {
        const t = std.meta.stringToEnum(app_mod.Tab, name).?;
        const c = p.sheet();
        const xs = [_]f32{ 60, 130, 185, 245, 300 };
        try p.click(c[0] + xs[@backingInt(t)], c[1] + 86);
        if (p.app.inspect.tab != t) return error.WrongTab;
    }
    /// The middle of the row of tools over the list.
    pub fn tools(p: *Play) f32 {
        return p.app.list.y - 37 - 26;
    }
    pub fn type_(p: *Play, words: []const u8) !void {
        p.app.key(.find);
        const f = p.app.field();
        f.set(p.app.gpa, words, words.len);
        f.move(.on, .all, false);
        p.app.queryChanged();
        p.h.ui.refresh();
        try p.frame();
    }
};

fn away(p: *Play) void {
    p.h.move(5, 70);
}
fn idle(p: *Play) !void {
    away(p);
}
fn metric(p: *Play, n: f32) !void {
    const y = p.app.list.y - 260 + 90;
    try p.click(p.width() / 5 * (n + 0.5), y);
    away(p);
}
fn memory(p: *Play) !void {
    try metric(p, 1);
}
fn graphics(p: *Play) !void {
    try metric(p, 2);
}
fn disk(p: *Play) !void {
    try metric(p, 3);
}
fn network(p: *Play) !void {
    try metric(p, 4);
}
fn hardware(p: *Play, m: model_mod.Metric) !void {
    p.app.openDevice(m);
    away(p);
    // Some numbers take two looks.
    try p.second();
    try p.second();
}
/// The page's end.
fn toEnd(p: *Play) !void {
    p.h.ui.refresh();
    try p.frame();
    p.app.key(.end);
    p.h.ui.refresh();
    try p.frame();
}
fn hardwareCpu(p: *Play) !void {
    try hardware(p, .cpu);
}
fn hardwareEnd(p: *Play) !void {
    try hardware(p, .cpu);
    try toEnd(p);
}
/// The processor's watts can be read.
fn hardwareOpen(p: *Play) !void {
    p.app.setRights(.on);
    try hardware(p, .cpu);
}
fn hardwareMemory(p: *Play) !void {
    try hardware(p, .mem);
}
fn hardwareMemoryEnd(p: *Play) !void {
    try hardware(p, .mem);
    try toEnd(p);
}
/// The pointer on the dots.
fn hardwareMemoryLit(p: *Play) !void {
    try hardware(p, .mem);
    p.h.move(300, top + 260);
}
fn hardwareGraphics(p: *Play) !void {
    try hardware(p, .gpu);
}
fn hardwareGraphicsEnd(p: *Play) !void {
    try hardware(p, .gpu);
    try toEnd(p);
}
fn hardwareNoGraphics(p: *Play) !void {
    p.teller.bare = true;
    try hardware(p, .gpu);
}
fn hardwareDisk(p: *Play) !void {
    try hardware(p, .disk);
}
fn hardwareDiskEnd(p: *Play) !void {
    try hardware(p, .disk);
    try toEnd(p);
}
/// Another one, that is failing.
fn hardwareDisk2(p: *Play) !void {
    try hardware(p, .disk);
    p.app.drive = App.driveId("sda");
}
fn hardwareDisk3(p: *Play) !void {
    try hardware(p, .disk);
    p.app.drive = App.driveId("sdb");
}
fn hardwareDisk1(p: *Play) !void {
    p.teller.drives = 1;
    try hardware(p, .disk);
}
fn hardwareNoDisk(p: *Play) !void {
    p.teller.drives = 0;
    try hardware(p, .disk);
}
fn hardwareNetwork(p: *Play) !void {
    try hardware(p, .net);
}
fn hardwarePinned(p: *Play) !void {
    try hardware(p, .cpu);
    p.app.pinAt(40);
}
fn hardwarePinnedDisk(p: *Play) !void {
    try hardware(p, .disk);
    p.app.pinAt(40);
}
fn hardwarePinnedNetwork(p: *Play) !void {
    try hardware(p, .net);
    p.app.pinAt(40);
}
fn hardwareBare(p: *Play) !void {
    p.teller.bare = true;
    try hardware(p, .cpu);
}
fn overviewHover(p: *Play) !void {
    p.h.move(200, top + 120);
}
fn overviewEnd(p: *Play) !void {
    away(p);
    try toEnd(p);
}
fn overviewPinned(p: *Play) !void {
    away(p);
    p.app.pinAt(40);
}
fn overviewDisk1(p: *Play) !void {
    p.teller.drives = 1;
    try p.second();
    try overviewEnd(p);
}
/// Nothing of the PC is known but its processes.
fn overviewBare(p: *Play) !void {
    p.teller.bare = true;
    try p.second();
    away(p);
}
fn overviewDumb(p: *Play) !void {
    p.app.boards.getPtr(.pc).clear();
    p.app.model.machine = .{ .memory = 8 };
    p.teller.dumb = true;
    away(p);
}
fn hover(p: *Play) !void {
    p.h.move(420, top + 193);
    try p.frame();
    try p.second();
    try p.second();
}
fn hoverLeft(p: *Play) !void {
    p.h.move(860, top + 193);
    try p.frame();
}
fn pin(p: *Play) !void {
    try p.click(500, top + 193);
    away(p);
}
fn pinkTree(p: *Play) !void {
    p.app.setWarm(.pink);
    p.app.setMode(.tree);
    away(p);
}
fn openPicked(p: *Play) !void {
    try p.fold("Web browser");
    try p.pick("web-graphics");
    p.h.move(300, try p.row("web-addon"));
}
fn graphHidden(p: *Play) !void {
    p.app.key(.graph);
    away(p);
}
/// Every app open, and scrolled a little past the browser's first ones.
fn stuckApp(p: *Play) !void {
    try graphHidden(p);
    p.app.settings.compact = true;
    for (made) |m| if (m.parts.len > 1) for (p.app.rows.items) |r| if (std.mem.eql(u8, r.item.name, m.name)) {
        p.app.fold(r, true);
        break;
    };
    p.h.ui.refresh();
    try p.frame();
    try p.frame();
    const y = try p.row("Web browser");
    _ = p.app.wheel(p.app.list.x + 50, p.app.list.y + 5, 0, y - p.app.list.y + 45);
    p.h.move(300, p.app.list.y + 120);
}
fn stuckTree(p: *Play) !void {
    p.app.setMode(.tree);
    try graphHidden(p);
    p.h.ui.refresh();
    try p.frame();
    const y = try p.row("web-browser");
    _ = p.app.wheel(p.app.list.x + 50, p.app.list.y + 5, 0, y - p.app.list.y + 55);
}
fn graphHiddenPinned(p: *Play) !void {
    try pin(p);
    try graphHidden(p);
}
fn memoryNobodys(p: *Play) !void {
    try memory(p);
    try p.fold("Compressed memory");
    try p.pick("Compressed memory");
    away(p);
}
fn everyProcess(p: *Play) !void {
    try p.click(view_mod.edgeOf(p.width()) + 90, p.tools());
    try p.pick("films");
}
fn sorted(p: *Play) !void {
    p.app.sortBy(.name);
    away(p);
}
fn search(p: *Play) !void {
    try p.type_("web");
    away(p);
}
fn noMatch(p: *Play) !void {
    try p.type_("cpu>90 zebra");
    away(p);
}
fn manyColumns(p: *Play) !void {
    p.app.chosen = .full;
    p.app.settings.compact = true;
    p.app.across = 300;
    away(p);
}
fn ask(p: *Play) !void {
    try p.pick("Films");
    p.app.key(.delete);
    away(p);
}
fn askForce(p: *Play) !void {
    try p.pick("Web browser");
    p.app.askTo(true);
    away(p);
}
fn menuRange(p: *Play) !void {
    p.app.menu = .range;
    p.h.move(850, top + 143);
}
fn menuColumns(p: *Play) !void {
    p.app.menu = .columns;
    away(p);
}
fn menuMore(p: *Play) !void {
    try p.click(view_mod.toolsEnd(p.width()) - 15, top / 2);
}
fn recording(p: *Play, s: keeping.Switch) !void {
    p.app.recording = s;
    try menuMore(p);
    // The knob has arrived.
    p.h.advance(ms(1000));
}
fn recordingOff(p: *Play) !void {
    try recording(p, .{ .is = .{} });
}
fn recordingOn(p: *Play) !void {
    try recording(p, .{ .is = .{ .running = true, .at_login = true } });
}
fn recordingFailed(p: *Play) !void {
    try recording(p, .{ .is = .{}, .failed = .on });
}
fn recordingStopped(p: *Play) !void {
    try recording(p, .{ .is = .{ .at_login = true } });
}
fn menuColours(p: *Play) !void {
    p.app.menu = .style;
    away(p);
}
fn menuRow(p: *Play) !void {
    p.app.rightAt(300, try p.row("Films"));
    away(p);
}
fn pressure(p: *Play) !void {
    p.app.show(.pressure);
    away(p);
}
fn users(p: *Play) !void {
    p.app.show(.users);
    away(p);
}
fn help(p: *Play) !void {
    p.app.show(.help);
    away(p);
}
fn open(p: *Play, name: []const u8, t: app_mod.Tab) !void {
    try p.pick(name);
    p.app.inspectIt(p.app.picked.?, t);
    away(p);
    p.h.ui.refresh();
    try p.frame();
}
fn inspectApp(p: *Play) !void {
    try open(p, "Web browser", .overview);
}
fn inspectUnfolded(p: *Play) !void {
    try inspectApp(p);
    p.app.inspect.open = true;
    p.app.inspect.reveal = true;
    p.h.ui.refresh();
    try p.frame();
    try p.frame();
    p.h.move(p.sheet()[0] + 100, p.sheet()[1] + 400);
}
fn inspectProcess(p: *Play) !void {
    try inspectApp(p);
    const id = for (p.app.model.procs.items) |i| {
        if (std.mem.eql(u8, i.name, "web-addon")) break i.id;
    } else unreachable;
    p.app.goInto(id);
    p.h.move(p.sheet()[0] + 28, p.sheet()[1] + 36);
}
fn inspectThreads(p: *Play) !void {
    try open(p, "Notes", .overview);
    p.app.inspect.open = true;
    p.app.inspect.reveal = true;
    try p.second();
    try p.second();
}
fn inspectLong(p: *Play) !void {
    p.teller.words = 200;
    try open(p, "Notes", .overview);
    p.h.move(p.sheet()[0] + 100, p.sheet()[1] + 400);
}
fn inspectFiles(p: *Play) !void {
    try open(p, "Notes", .files);
    p.h.move(p.sheet()[0] + 100, p.sheet()[1] + 230);
}
fn inspectMany(p: *Play) !void {
    p.teller.many = true;
    try open(p, "Web browser", .files);
    for (0..3) |_| {
        p.app.key(.end);
        p.h.ui.refresh();
        try p.frame();
    }
}
fn inspectSockets(p: *Play) !void {
    try open(p, "Web browser", .sockets);
    p.h.move(p.sheet()[0] + 400, p.sheet()[1] + 285);
}
fn inspectLinux(p: *Play) !void {
    try open(p, "Web browser", .linux);
}
fn inspectLinuxEnd(p: *Play) !void {
    try open(p, "Notes", .linux);
    p.app.key(.end);
}
fn inspectControl(p: *Play) !void {
    try open(p, "Web browser", .control);
}
fn inspectPriority(p: *Play) !void {
    try open(p, "Films", .control);
    p.app.inspect.choosing = true;
    p.h.move(p.sheet()[0] + 400, p.sheet()[1] + 112 + 48 + 16 + 5 + 33 * 3.5);
}
fn inspectSuspended(p: *Play) !void {
    try open(p, "Films", .control);
    p.app.ask(.pause);
    p.app.changed(p.app.change.?, .{ .did = 1 });
}
fn inspectProtected(p: *Play) !void {
    try open(p, "Desktop", .control);
}
fn inspectRefused(p: *Play) !void {
    p.teller.refused = .{ .count = 1, .of = 1, .other = true };
    p.app.setMode(.processes);
    try open(p, "system", .overview);
}
fn inspectRefusedLinux(p: *Play) !void {
    try inspectRefused(p);
    p.app.setTab(.linux);
}
fn inspectRefusedFiles(p: *Play) !void {
    try inspectRefused(p);
    p.app.setTab(.files);
    p.h.move(p.sheet()[0] + 415, p.sheet()[1] + 169);
}
fn inspectAsking(p: *Play) !void {
    try inspectRefused(p);
    p.app.setTab(.sockets);
    p.app.setRights(.asking);
}
fn inspectRefusedControl(p: *Play) !void {
    p.teller.refused = .{ .count = 1, .of = 1, .other = true };
    try open(p, "Films", .control);
}
fn inspectRefusedSome(p: *Play) !void {
    p.teller.refused = .{ .count = 2, .of = 7 };
    try open(p, "Web browser", .files);
}
fn inspectPast(p: *Play) !void {
    try pin(p);
    try open(p, "Web browser", .overview);
}
fn inspectPastLinux(p: *Play) !void {
    try pin(p);
    try open(p, "Web browser", .linux);
}
fn inspectPink(p: *Play) !void {
    p.app.setWarm(.pink);
    try open(p, "Web browser", .sockets);
}
fn unlock(p: *Play) !void {
    try p.click(p.width() - 100, @as(f32, @floatFromInt(p.h.size[1])) - 23);
    away(p);
}
fn hour(p: *Play) !void {
    p.app.setRange(.hour);
    away(p);
}

fn pastGraphics(p: *Play) !void {
    try hour(p);
    try graphics(p);
}
fn pastDisk(p: *Play) !void {
    try pin(p);
    try disk(p);
}
fn pastProcesses(p: *Play) !void {
    try pin(p);
    p.app.setMode(.processes);
}
fn pastTree(p: *Play) !void {
    try pin(p);
    p.app.setMode(.tree);
}
fn pastSearch(p: *Play) !void {
    try pin(p);
    try p.type_("mem>1");
    away(p);
}
fn pastGap(p: *Play) !void {
    p.app.pinAt(30);
    away(p);
}

fn goTo(p: *Play, page: app_mod.Page) !void {
    p.app.goTo(page);
    p.h.ui.refresh();
    try p.frame();
    away(p);
    try p.frame();
}
fn servicesPage(p: *Play) !void {
    try goTo(p, .services);
}
/// Where the row of the service is, and its button.
fn serviceRow(p: *Play, name: []const u8) ![2]f32 {
    const app = p.app;
    const s = app.scrolls.getPtr(.services);
    for (app.services.rows.items, 0..) |r, i| {
        if (!std.mem.eql(u8, app.boards.getPtr(.services).detail.services[r.at].name, name)) continue;
        return .{ p.width() - view_mod.edgeOf(p.width()) - 6 - 25, s.body.y - s.at + 53 * @as(f32, @floatFromInt(i)) + 26 };
    }
    return error.NoSuchRow;
}
fn servicesHover(p: *Play) !void {
    try servicesPage(p);
    const at = try serviceRow(p, "names");
    p.h.move(at[0], at[1]);
}
fn servicesEnd(p: *Play) !void {
    try servicesPage(p);
    p.app.key(.end);
    p.h.ui.refresh();
    try p.frame();
    const at = try serviceRow(p, "web-server");
    p.h.move(300, at[1]);
}
fn servicesSearch(p: *Play) !void {
    try servicesPage(p);
    try p.type_("re");
}
fn servicesNoMatch(p: *Play) !void {
    try servicesPage(p);
    try p.type_("zebra");
}
fn servicesAsk(p: *Play) !void {
    try servicesPage(p);
    const at = try serviceRow(p, "printing");
    try p.click(at[0], at[1]);
    away(p);
}
fn servicesAskMine(p: *Play) !void {
    try servicesPage(p);
    const at = try serviceRow(p, "sound");
    try p.click(at[0], at[1]);
    away(p);
}
fn servicesUnderWay(p: *Play) !void {
    try servicesAsk(p);
    p.app.yes();
}
fn servicesRefused(p: *Play) !void {
    try servicesUnderWay(p);
    services.served(p.app, .refused, p.h.now);
}
fn servicesPinned(p: *Play) !void {
    try pin(p);
    try servicesPage(p);
}
fn servicesNothingYet(p: *Play) !void {
    p.teller.dumb = true;
    try servicesPage(p);
}
fn servicesSilent(p: *Play) !void {
    p.teller.silent = true;
    try servicesPage(p);
}
fn servicesMany(p: *Play) !void {
    p.teller.many = true;
    try servicesPage(p);
    for (0..4) |_| p.app.key(.down_page);
}

fn startupPage(p: *Play) !void {
    try goTo(p, .startup);
}
/// Where a row's switch is.
fn switchAt(p: *Play, n: usize) [2]f32 {
    const s = p.app.scrolls.getPtr(.startup);
    return .{ p.width() - view_mod.edgeOf(p.width()) - 6 - 17, s.body.y - s.at + 53 * @as(f32, @floatFromInt(n)) + 26 };
}
fn startupHover(p: *Play) !void {
    try startupPage(p);
    const at = switchAt(p, 3);
    p.h.move(at[0], at[1]);
}
fn startupHalfWay(p: *Play) !void {
    try startupPage(p);
    const at = switchAt(p, 4);
    try p.click(at[0], at[1]);
    p.h.advance(ms(30));
}
/// Nobody may write below a folder that isn't there.
fn startupFailed(p: *Play) !void {
    try startupPage(p);
    const at = switchAt(p, 4);
    try p.click(at[0], at[1]);
    _ = startup.write(p.app, &.{ .mine = "/proc/nowhere", .others = &.{} });
    away(p);
    p.h.ui.refresh();
    try p.frame();
    p.h.advance(ms(200));
}
fn startupPinned(p: *Play) !void {
    try pin(p);
    try startupPage(p);
}
fn startupNothingYet(p: *Play) !void {
    p.teller.dumb = true;
    try startupPage(p);
}
fn startupNone(p: *Play) !void {
    p.teller.silent = true;
    p.teller.boot = 0;
    try startupPage(p);
}
fn startupMany(p: *Play) !void {
    p.teller.many = true;
    try startupPage(p);
    p.app.key(.end);
    p.h.ui.refresh();
    try p.frame();
}

pub fn play(p: *Play, gpa: std.mem.Allocator, scene: Scene, h: *Harness, fonts: *const zui.text.Fonts, app: *App) !void {
    try h.init(gpa, .{ .size = scene.size, .scale = scene.scale, .fonts = fonts, .format = .argb8888 });
    errdefer h.deinit();
    app.* = try .init(gpa);
    errdefer app.deinit();
    app.desk = .{ .dark = scene.dark, .colors = scene.colors };
    app.ours = scene.colors != null;
    app.clock = clock;
    app.twelve = true;
    app.page = scene.page;
    app.screen = .{ 2560, 1440 };
    p.* = .{ .h = h, .app = app, .out = .{ .arena = .init(gpa) }, .fresh = .{ .arena = .init(gpa) }, .mood = scene.mood };
    errdefer p.out.arena.deinit();
    errdefer p.fresh.arena.deinit();
    try p.frame();
    if (scene.past.len > 0) try p.open(scene.past);
    for (0..scene.seconds) |i| if (i + 70 < scene.seconds) try p.quick() else try p.second();
    try scene.run(p);
    p.h.ui.refresh();
    try p.frame();
    try p.frame();
}

pub fn main(init: std.process.Init) !void {
    const gpa = std.heap.c_allocator;
    const io = init.io;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const dir = if (args.len > 1) args[1] else "shots";
    try std.Io.Dir.cwd().createDirPath(io, dir);
    var fonts: zui.text.Fonts = .{};
    const env: zui.os.sys.Environ = .of(init.minimal.environ);
    if (fonts_mod.desktop(&fonts, env)) |_| {} else |_| fonts = fonts_mod.forTests();
    var icons: @import("icons.zig").Icons = try .init(gpa, env);
    defer icons.deinit();
    var chrome: zui.surface.Chrome = .{};
    for (scenes) |scene| {
        // Names after DIR: only those.
        if (args.len > 2) for (args[2..]) |n| {
            if (std.mem.eql(u8, n, scene.name)) break;
        } else continue;
        var h: Harness = undefined;
        var app: App = undefined;
        var p: Play = undefined;
        play(&p, gpa, scene, &h, &fonts, &app) catch |e| {
            std.debug.print("scene {s}: {t}\n", .{ scene.name, e });
            return e;
        };
        defer h.deinit();
        defer app.deinit();
        defer p.out.arena.deinit();
        defer p.fresh.arena.deinit();
        // For its own icon in the corner.
        app.icons = &icons;
        h.ui.refresh();
        try p.frame();
        chrome.cutCorners(h.pixels, h.width, h.height, scene.scale, h.size, &.{zui.draw.DeviceRect.whole(h.width, h.height)});
        const png = try h.png(gpa);
        defer gpa.free(png);
        var name: [128]u8 = undefined;
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = try std.fmt.bufPrint(&name, "{s}/{s}.png", .{ dir, scene.name }), .data = png });
    }
    // What a picture costs.
    var painter: glow.Painter = .{ .gpa = gpa };
    defer painter.deinit();
    var pic: glow.Picture = .{ .width = 980, .height = 280, .scale = 1, .light = false, .tint = .orange, .side = 38, .steps = 60, .blank = 0, .shift = 0 };
    pic.all = @splat(0.4);
    pic.one = @splat(0.2);
    try painter.paint(&pic);
    const t0 = zui.os.sys.monoNs();
    for (0..100) |i| {
        pic.shift = @floatFromInt(i % 12);
        try painter.paint(&pic);
    }
    std.debug.print("a picture takes {d} us\n", .{(zui.os.sys.monoNs() - t0) / 100_000});
}

const testing = std.testing;

const Rig = struct {
    h: Harness = undefined,
    app: App = undefined,
    p: Play = undefined,
    fonts: zui.text.Fonts = undefined,

    fn start(r: *Rig, scene: Scene) !void {
        r.fonts = fonts_mod.forTests();
        try play(&r.p, testing.allocator, scene, &r.h, &r.fonts, &r.app);
    }
    fn deinit(r: *Rig) void {
        r.h.deinit();
        r.app.deinit();
        r.p.out.arena.deinit();
        r.p.fresh.arena.deinit();
    }
    fn picked(r: *Rig) []const u8 {
        return (r.app.item() orelse return "").name;
    }
    fn first(r: *Rig) []const u8 {
        return r.app.rows.items[0].item.name;
    }
};

// One after another: zui has one scratch for paths and symbols and one store of corners and shadows, for the
// thread that draws. Scenes side by side painted into each other's.
test "every scene plays, and redraws only what changed" {
    for (scenes) |s| {
        var r: Rig = .{};
        var scene = s;
        scene.seconds = @min(scene.seconds, 12);
        r.start(scene) catch |e| {
            std.debug.print("scene {s}: {t}\n", .{ s.name, e });
            return e;
        };
        defer r.deinit();
        r.h.expectFullRedraw() catch |e| {
            std.debug.print("scene {s}: {t}\n", .{ s.name, e });
            return e;
        };
    }
}

test "pointing at the picture holds it still, and it goes on after" {
    var r: Rig = .{};
    try r.start(.{ .name = "t" });
    defer r.deinit();
    r.h.move(400, top + 193);
    try r.p.frame();
    const paints = r.app.paints;
    const held = r.app.held.?;
    for (0..5) |_| try r.p.second();
    try testing.expectEqual(held, r.app.held.?);
    try testing.expectEqual(paints, r.app.paints);
    r.h.move(400, top + 3);
    try r.p.frame();
    try r.p.frame();
    try testing.expectEqual(@as(?u64, null), r.app.held);
    try testing.expect(r.app.paints > paints);
}

test "a second is painted a few times while it slides, then not at all" {
    var r: Rig = .{};
    try r.start(.{ .name = "t", .seconds = 20 });
    defer r.deinit();
    const before = r.app.paints;
    try r.p.quick();
    try r.p.frame();
    var frames: usize = 0;
    // As the window's loop does: a frame when one is due.
    while (r.h.ui.deadline()) |t| : (frames += 1) {
        if (frames > 40) return error.NeverRests;
        if (t > r.h.now) r.h.advance(t - r.h.now);
        try r.p.frame();
        if (!r.h.ui.needs and r.h.ui.deadline() == null) break;
    }
    const n = r.app.paints - before;
    try testing.expect(n >= 5 and n <= 20);
    // It has come to rest where the next second starts from.
    r.h.advance(ms(300));
    try r.p.frame();
    try testing.expectEqual(before + n, r.app.paints);
}

test "a picture there was no memory for doesn't spoil the one before it" {
    var r: Rig = .{};
    try r.start(.{ .name = "t", .seconds = 20 });
    defer r.deinit();
    r.h.advance(ms(1500));
    try r.p.frame();
    const size = r.h.size;
    const p = &r.app.painter;
    const want = try testing.allocator.dupe(u32, p.pixels);
    defer testing.allocator.free(want);
    var none: std.testing.FailingAllocator = .init(testing.allocator, .{ .fail_index = 0 });
    p.gpa = none.allocator();
    try r.h.resize(.{ size[0] + 40, size[1] });
    r.h.ui.refresh();
    try r.p.frame();
    p.gpa = testing.allocator;
    try r.h.resize(size);
    r.h.ui.refresh();
    try r.p.frame();
    try testing.expectEqualSlices(u32, want, p.pixels);
}

test "a click on the picture shows that second, everywhere, until it goes live again" {
    var r: Rig = .{};
    try r.start(.{ .name = "t" });
    defer r.deinit();
    try testing.expectEqualStrings("Code editor", r.first());
    try pin(&r.p);
    const t = r.app.pin.?;
    try testing.expect(t > 35 and t < 45);
    // The browser was busy then, the editor wasn't yet.
    try testing.expectEqualStrings("Web browser", r.first());
    try testing.expectEqualStrings("Web browser", r.app.who().?.name);
    // Time goes on; what is shown doesn't.
    for (0..3) |_| try r.p.second();
    try testing.expectEqual(t, r.app.pin.?);
    try testing.expectEqualStrings("Web browser", r.first());
    r.app.key(.left);
    try testing.expectEqual(t - 1, r.app.pin.?);
    // Nothing of a second gone by can be ended.
    try r.p.pick("Films");
    r.app.key(.delete);
    try testing.expectEqual(@as(?app_mod.Dialog, null), r.app.dialog);
    r.app.key(.escape);
    try testing.expectEqual(@as(?u64, null), r.app.pin);
    try testing.expectEqualStrings("Code editor", r.first());
    // Its peak is a press away.
    r.app.pinAt(r.app.trace().peak_at);
    try testing.expectApproxEqAbs(r.app.trace().peak, r.app.model.total(.cpu, r.app.at()), 0.001);
}

test "a right click is for the row that was seen there, though others come before the next picture" {
    var r: Rig = .{};
    try r.start(.{ .name = "t", .seconds = 8 });
    defer r.deinit();
    r.app.setMode(.processes);
    try r.p.find("notes");
    const y = try r.p.row("notes");
    r.h.move(300, y);
    r.app.rightAt(300, y);
    // The browser ends in that moment, and what was below it moves up.
    r.p.without = 2;
    for (0..4) |_| try r.p.quick();
    try testing.expect(try r.p.row("notes") != y);
    try r.p.frame();
    try testing.expectEqualStrings("notes", r.picked());
    try testing.expect(r.app.menu.? == .row);
    // The same when the others came before the click, and the picture hasn't shown it yet.
    r.app.key(.escape);
    r.p.without = null;
    for (0..4) |_| try r.p.second();
    r.app.pick(null);
    r.app.sortBy(.name);
    try r.p.find("notes");
    const old = try r.p.row("notes");
    r.p.without = if (r.app.rising) 3 else 2;
    for (0..4) |_| try r.p.quick();
    try testing.expect(try r.p.row("notes") != old);
    r.app.rightAt(300, old);
    try r.p.frame();
    try testing.expectEqualStrings("notes", r.picked());
    try testing.expect(r.app.menu.? == .row);
    // One that ended itself gets no menu.
    r.app.key(.escape);
    r.p.without = null;
    for (0..3) |_| try r.p.second();
    r.app.pick(null);
    try r.p.find("web-graphics");
    r.app.rightAt(300, try r.p.row("web-graphics"));
    r.p.without = 2;
    try r.p.quick();
    try r.p.frame();
    try testing.expectEqual(@as(?app_mod.Menu, null), r.app.menu);
    try testing.expectEqualStrings("", r.picked());
}

test "a window far too small is drawn all the same" {
    var r: Rig = .{};
    // The whole picture is full: wherever the pointer is, there are numbers to show.
    try r.start(.{ .name = "t", .mood = .served, .seconds = 130 });
    defer r.deinit();
    for ([_][2]u32{ .{ 200, 700 }, .{ 40, 900 }, .{ 36, 700 }, .{ 900, 30 }, .{ 1, 1 } }) |size| {
        try r.h.resize(size);
        for (std.enums.values(app_mod.Page)) |page| {
            r.app.goTo(page);
            for ([_]f32{ 60, 150, 300, 600 }) |y| {
                r.h.move(@as(f32, @floatFromInt(size[0])) / 2, y);
                r.h.ui.refresh();
                try r.p.frame();
            }
            for ([_]app_mod.Dialog{ .help, .pressure, .users, .unlock }) |d| {
                r.app.show(d);
                r.h.ui.refresh();
                try r.p.frame();
            }
            for ([_]app_mod.Menu{ .range, .columns, .more, .style }) |m| {
                r.app.show(null);
                r.app.menu = m;
                r.h.ui.refresh();
                try r.p.frame();
            }
            for (std.enums.values(app_mod.Tab)) |t| {
                r.app.inspectIt(r.app.model.apps.items[2].id, t);
                r.h.ui.refresh();
                try r.p.frame();
            }
            r.app.show(null);
        }
    }
}

test "what stands still never shows one that is forgotten" {
    var r: Rig = .{};
    try r.start(.{ .name = "t", .seconds = 8 });
    defer r.deinit();
    r.app.setMode(.processes);
    r.app.pinAt(r.app.model.now);
    var out: read.Sample = .{ .arena = .init(testing.allocator) };
    defer out.arena.deinit();
    // A build that starts thousands: the oldest of the dead are forgotten early.
    for (0..60) |t| {
        try sample(&out, .calm, 100 + t, null);
        for (out.procs) |*p| p.id += (t + 1) << 50;
        const more = try out.arena.allocator().alloc(read.Proc, 200);
        for (more, 0..) |*p, i| {
            p.* = out.procs[0];
            p.id = (t + 1) << 50 | (i + 1);
        }
        out.procs = more;
        try r.app.take(&out, r.h.now);
        for (r.app.rows.items) |row| try testing.expect(r.app.model.byNo.get(row.item.no) == row.item);
    }
    try testing.expect(r.app.pin != null and r.app.model.dropped > 0);
}

test "no memory in the second in which many are forgotten: no row shows one of them" {
    var out: read.Sample = .{ .arena = .init(testing.allocator) };
    defer out.arena.deinit();
    for (0..200) |at| {
        var app: App = try .init(testing.allocator);
        defer app.deinit();
        app.setMode(.processes);
        var forgot = false;
        for (0..24) |t| {
            _ = out.arena.reset(.retain_capacity);
            out = .{ .arena = out.arena };
            const a = out.arena.allocator();
            const procs = try a.alloc(read.Proc, 400);
            for (procs, 0..) |*p, i| p.* = .{ .id = if (i < 20) 1 + i else (t + 1) << 32 | i, .pid = @intCast(i + 2), .parent = 1, .app = 0, .name = "made up", .started = 1, .v = @splat(0) };
            const apps = try a.alloc(read.App, 1);
            apps[0] = .{ .id = 1 << 63, .name = "App", .icon = "", .kind = .app, .v = @splat(1), .parts = 400 };
            out.apps = apps;
            out.procs = procs;
            if (t == 6) {
                app.inspectIt(1 << 63, .overview);
                app.pinAt(app.model.now);
            }
            const dropped = app.model.dropped;
            // Only the app's own requests, not the model's: those come after some are forgotten.
            var failing: testing.FailingAllocator = .init(testing.allocator, .{ .fail_index = at });
            if (t > 6) app.gpa = failing.allocator();
            const got = app.take(&out, 0);
            app.gpa = testing.allocator;
            if (got) |_| {} else |_| forgot = forgot or app.model.dropped != dropped;
            for (app.rows.items) |row| try testing.expect(app.model.byNo.get(row.item.no) == row.item);
        }
        if (at == 0) try testing.expect(forgot) else if (!forgot) return;
    }
}

test "an app that was closed at a second gone by isn't shown there" {
    var app: App = try .init(testing.allocator);
    defer app.deinit();
    var out: read.Sample = .{ .arena = .init(testing.allocator) };
    defer out.arena.deinit();
    for (1..30) |t| {
        try sample(&out, .calm, t, if (t >= 10 and t < 20) 4 else null);
        try app.take(&out, 0);
    }
    const films = for (app.model.apps.items) |i| {
        if (std.mem.eql(u8, i.name, "Films")) break i;
    } else unreachable;
    for ([_]u64{ 5, 15, 25 }, [_]bool{ true, false, true }) |t, there| {
        app.pinAt(t);
        try testing.expectEqual(there, app.there(films));
        app.sort();
        var found = false;
        for (app.rows.items) |row| found = found or row.item == films;
        try testing.expectEqual(there, found);
    }
}

test "the newest and the oldest, more than half a year apart" {
    var r: Rig = .{};
    try r.start(.{ .name = "t", .seconds = 2 });
    defer r.deinit();
    r.app.setMode(.processes);
    const all = r.app.model.procs.items;
    // Where 2^24 seconds are full.
    const full: i64 = 108 << 24;
    for (all, 0..) |p, i| p.started = full + @as(i64, @intCast(i)) * 3 - 20;
    r.app.sortBy(.started);
    try testing.expectEqual(all[all.len - 1], r.app.rows.items[0].item);
    r.app.sortBy(.started);
    try testing.expectEqual(all[0], r.app.rows.items[0].item);
}

test "a pause in the first minute stays on its second" {
    var r: Rig = .{};
    try r.start(.{ .name = "t", .seconds = 12 });
    defer r.deinit();
    r.app.key(.space);
    for (0..3) |_| try r.p.second();
    try testing.expectEqual(@as(?u64, 12), r.app.pin);
    try testing.expectEqual(@as(?u64, 12), r.app.held);
}

test "a click picks, another lets go; folding away a picked process picks its app" {
    var r: Rig = .{};
    try r.start(.{ .name = "t", .seconds = 8 });
    defer r.deinit();
    try r.p.pick("Films");
    try testing.expectEqualStrings("Films", r.picked());
    try r.p.pick("Films");
    try testing.expectEqualStrings("", r.picked());
    try r.p.fold("Web browser");
    try testing.expectEqualStrings("", r.picked());
    try r.p.pick("web-graphics");
    try testing.expectEqualStrings("web-graphics", r.picked());
    try r.p.fold("Web browser");
    try testing.expectEqualStrings("Web browser", r.picked());
    try testing.expectError(error.NoSuchRow, r.p.row("web-graphics"));
}

test "without the graph the list has its place, and it is remembered" {
    var r: Rig = .{};
    try r.start(.{ .name = "t", .seconds = 8 });
    defer r.deinit();
    const before = r.app.list.h;
    // Pointed at, the picture stands still; hidden, nothing does.
    r.h.move(930, top + 193);
    try r.p.frame();
    try testing.expect(r.app.held != null);
    const paints = r.app.paints;
    r.app.key(.graph);
    r.h.ui.refresh();
    try r.p.frame();
    try testing.expect(r.app.list.h > before + 380 and r.app.held == null and r.app.settings_changed);
    for (0..3) |_| try r.p.second();
    try testing.expectEqual(paints, r.app.paints);
    // Its own button brings it back, from where it stands now.
    var at: f32 = view_mod.edgeOf(r.p.width()) + 150;
    while (!r.app.settings.graph and at < 500) : (at += 20) try r.p.click(at, r.p.tools());
    try testing.expect(r.app.settings.graph and r.app.list.h == before);
}

test "in a low window the list keeps its room, whether the graph is wanted or not" {
    for ([_]u32{ view_mod.min_size[1], @import("activity.zig").graph_from - 1, @import("activity.zig").graph_from, 720 }) |high| {
        var r: Rig = .{};
        try r.start(.{ .name = "t", .seconds = 8, .size = .{ view_mod.min_size[0], high } });
        defer r.deinit();
        try testing.expect(r.app.settings.graph);
        try testing.expect(r.app.list.h >= 3 * r.app.row_height and r.app.list.bottom() <= @as(f32, @floatFromInt(high)) + 0.5);
    }
}

test "an open app is held at the top: it folds from there, and stays under the pointer" {
    var r: Rig = .{};
    try r.start(.{ .name = "t", .seconds = 8, .size = .{ 980, 500 } });
    defer r.deinit();
    try stuckApp(&r.p);
    try r.p.frame();
    const l = r.app.list;
    try testing.expectEqual(@as(usize, 1), r.app.stuck_count);
    const web = r.app.stuck[0].id;
    try testing.expectEqualStrings("Web browser", r.app.model.byId(web).?.name);
    // The right button is for the one that is seen there.
    r.app.rightAt(300, l.y + 10);
    try testing.expectEqual(@as(?u64, web), r.app.right.?.id);
    r.app.right = null;
    const rows = r.app.rows.items.len;
    try r.p.click(view_mod.edgeOf(980) + 4, l.y + 15);
    try testing.expectEqual(rows - 7, r.app.rows.items.len);
    const y = try r.p.row("Web browser");
    // Where the list is long enough for it.
    if (r.app.scroll < r.app.scroll_most) try testing.expectApproxEqAbs(l.y + 15.5, y, 1);
    try testing.expect(y > l.y and y < l.bottom());
    // One picked with the keys isn't hidden under it.
    for (r.app.rows.items) |x| if (x.item.id == web) {
        r.app.fold(x, true);
        break;
    };
    r.app.pick(web);
    r.app.key(.end);
    r.h.ui.refresh();
    try r.p.frame();
    for (0..r.app.rows.items.len) |_| {
        r.app.key(.up);
        r.h.ui.refresh();
        try r.p.frame();
        const row = for (r.app.rows.items, 0..) |x, i| {
            if (x.item.id == r.app.picked) break .{ .x = x, .y = @as(f32, @floatFromInt(i)) * r.app.row_height - r.app.scroll };
        } else return error.NotShown;
        try testing.expect(row.y >= @as(f32, @floatFromInt(row.x.depth)) * r.app.row_height - 1);
    }
}

test "memory that is no app's is told of by itself, and only there" {
    var r: Rig = .{};
    try r.start(.{ .name = "t", .seconds = 8 });
    defer r.deinit();
    try testing.expectError(error.NoSuchRow, r.p.row("Compressed memory"));
    try memoryNobodys(&r.p);
    try testing.expectEqualStrings("Compressed memory", r.picked());
    var sum: f32 = 0;
    var parts: usize = 0;
    for (r.app.rows.items) |x| if (x.depth == 0) {
        sum += r.app.eyes().part(x.item, .mem);
    } else {
        parts += 1;
    };
    try testing.expectEqual(@as(usize, 3), parts);
    try testing.expectApproxEqAbs(r.app.model.total(.mem, r.app.at()), sum, 0.01);
    // There is nothing in it to look at, or to end.
    r.app.key(.enter);
    r.app.key(.delete);
    try testing.expectEqual(@as(?app_mod.Dialog, null), r.app.dialog);
    r.app.pick(null);
    try testing.expectEqualStrings("Web browser", r.app.who().?.name);
    // One in it that is picked is let go for the whole when that is folded; the search looks in too.
    try r.p.pick("Files in /tmp");
    try r.p.fold("Compressed memory");
    try testing.expectEqualStrings("Compressed memory", r.picked());
    try r.p.type_("tmp");
    try testing.expectEqual(@as(usize, 2), r.app.rows.items.len);
    r.app.clearQuery();
    r.app.setMode(.processes);
    try testing.expectError(error.NoSuchRow, r.p.row("Compressed memory"));
}

test "the keyboard does all of it, and brings the picked row into sight" {
    var r: Rig = .{};
    try r.start(.{ .name = "t", .seconds = 8, .size = view_mod.min_size });
    defer r.deinit();
    for (0..9) |_| r.app.key(.down);
    r.h.ui.refresh();
    try r.p.frame();
    try testing.expectEqual(r.app.rows.items[8].item.id, r.app.picked.?);
    const y = r.app.list.y + 8 * r.app.row_height - r.app.scroll;
    try testing.expect(y >= r.app.list.y - 0.5 and y + r.app.row_height <= r.app.list.bottom() + 0.5);
    for (0..9) |_| r.app.key(.up);
    try testing.expectEqual(@as(usize, 11), r.app.rows.items.len);
    r.app.key(.right);
    try testing.expect(r.app.rows.items.len > 11 and r.app.rows.items[1].depth == 1);
    r.app.key(.down);
    r.app.key(.left);
    try testing.expectEqual(r.app.rows.items[0].item.id, r.app.picked.?);
    r.app.key(.left);
    try testing.expectEqual(@as(usize, 11), r.app.rows.items.len);
    // Another view keeps the picked process, inside its app.
    r.app.setMode(.processes);
    try r.p.type_("web-addon");
    r.app.key(.end);
    r.app.clearQuery();
    const p = r.app.picked.?;
    r.app.setMode(.apps);
    try testing.expectEqual(p, r.app.picked.?);
    for (r.app.rows.items) |x| {
        if (x.item.id == p) break;
    } else return error.NotShown;
    // An app's only process has no row of its own there: the app is picked.
    r.app.setMode(.processes);
    r.app.key(.end);
    r.app.setMode(.apps);
    try testing.expect(r.app.item().?.app == null);
}

test "closing asks first, a double click isn't an answer, and the desktop can't be closed" {
    var r: Rig = .{};
    try r.start(.{ .name = "t", .seconds = 8 });
    defer r.deinit();
    const H: f32 = @floatFromInt(r.h.size[1]);
    try r.p.pick("Films");
    try r.p.click(r.p.width() - 38 - 70, H - 23);
    const d = r.app.dialog.?.end;
    try testing.expect(!d.force and d.id == r.app.picked.?);
    // The answer's button, too soon and then not.
    const x = (r.p.width() + 420) / 2 - 22 - 20;
    const y = @round((H - 152) * 0.42) + 152 - 38;
    try r.p.click(x, y);
    try testing.expectEqual(@as(?app_mod.End, null), r.app.end);
    r.h.advance(ms(600));
    try r.p.click(x, y);
    try testing.expectEqual(d.id, r.app.end.?.id);
    // It ends: the row goes, and a note says so.
    r.app.end = null;
    r.p.without = 4;
    try r.p.second();
    try testing.expectEqualStrings("Films has closed", r.app.note);
    try testing.expectError(error.NoSuchRow, r.p.row("Films"));
    try testing.expectEqual(@as(?u64, null), r.app.picked);
    // It can still be looked at in the past.
    r.app.pinAt(r.app.model.now - 1);
    _ = try r.p.row("Films");
    r.app.pinAt(null);

    // Of the background work only the person's own, one at a time.
    r.app.setMode(.processes);
    for ([_][]const u8{ "sound", "system", "desktop-shell" }, 0..) |n, i| {
        try r.p.pick(n);
        try testing.expectEqual(i == 0, r.app.closable(r.app.item().?));
    }
    r.app.setMode(.apps);
    try r.p.pick("Desktop");
    r.app.key(.delete);
    try testing.expectEqual(@as(?app_mod.Dialog, null), r.app.dialog);
}

test "the lock asks first, and says how it went" {
    var r: Rig = .{};
    try r.start(.{ .name = "t", .seconds = 8, .run = unlock });
    defer r.deinit();
    try testing.expect(r.app.dialog.? == .unlock);
    try testing.expect(!r.app.unlock_asked);
    r.app.key(.enter);
    try testing.expect(r.app.dialog == null and r.app.unlock_asked);
    r.app.setRights(.asking);
    r.app.setRights(.refused);
    try testing.expectEqualStrings("Still locked: no password was given", r.app.note);
    r.app.setRights(.on);
    r.h.ui.refresh();
    try r.p.frame();
    // Nothing is left to press there.
    try r.p.click(r.p.width() - 100, @as(f32, @floatFromInt(r.h.size[1])) - 23);
    try testing.expect(r.app.dialog == null);
}

test "what is locked while inspecting has its own button, and the window stays" {
    var r: Rig = .{};
    try r.start(.{ .name = "t", .seconds = 8, .run = inspectRefused });
    defer r.deinit();
    const c = r.p.sheet();
    r.app.setTab(.files);
    try r.p.second();
    const button = [2]f32{ c[0] + 415, c[1] + 169 };
    try r.p.click(button[0], button[1]);
    try testing.expect(r.app.unlock_asked and r.app.dialog.? == .inspect);
    // While the desktop asks, and once it is on, there is nothing to press.
    for ([_]@TypeOf(r.app.rights){ .asking, .on, .missing }) |to| {
        r.app.unlock_asked = false;
        r.app.setRights(to);
        r.h.ui.refresh();
        try r.p.frame();
        try r.p.click(button[0], button[1]);
        try testing.expect(!r.app.unlock_asked);
    }
    // Refused: again.
    r.app.setRights(.refused);
    r.h.ui.refresh();
    try r.p.frame();
    try r.p.click(button[0], button[1]);
    try testing.expect(r.app.unlock_asked);
    // The password doesn't let anything be changed.
    r.app.unlock_asked = false;
    r.app.setTab(.control);
    try r.p.second();
    var y: f32 = 120;
    while (y < 550) : (y += 12) try r.p.click(button[0], c[1] + y);
    try testing.expect(!r.app.unlock_asked);
}

test "one that doesn't close is said to be open still" {
    var r: Rig = .{};
    try r.start(.{ .name = "t", .seconds = 8 });
    defer r.deinit();
    try r.p.pick("Notes");
    r.app.askTo(false);
    r.app.yes();
    for (0..6) |_| try r.p.second();
    try testing.expectEqualStrings("Notes is still open. Force stop ends it at once.", r.app.note);
}

test "rows don't move under the pointer" {
    var r: Rig = .{};
    try r.start(.{ .name = "t", .seconds = 44 });
    defer r.deinit();
    r.h.move(300, try r.p.row("Films"));
    try r.p.frame();
    var before: [16]u64 = undefined;
    const n = r.app.rows.items.len;
    for (r.app.rows.items, before[0..n]) |x, *b| b.* = x.item.id;
    for (0..20) |_| try r.p.second();
    for (r.app.rows.items, before[0..n]) |x, b| try testing.expectEqual(b, x.item.id);
}

test "the search finds apps by what is in them, and by numbers" {
    var r: Rig = .{};
    try r.start(.{ .name = "t" });
    defer r.deinit();
    try r.p.type_("web-graph");
    // The app it is in stands over it, unfolded.
    try testing.expectEqual(@as(usize, 2), r.app.rows.items.len);
    try testing.expectEqualStrings("Web browser", r.first());
    try r.p.type_("cpu>20");
    try testing.expectEqualStrings("Code editor", r.first());
    r.app.setMode(.processes);
    try r.p.type_("user:root");
    try testing.expectEqual(@as(usize, 2), r.app.rows.items.len);
    r.app.setMode(.tree);
    try r.p.type_("web-addon");
    // The way to it from the first process shows.
    try testing.expectEqual(@as(usize, 2), r.app.rows.items.len);
    try testing.expectEqualStrings("web-browser", r.first());
    r.app.key(.escape);
    try testing.expectEqual(@as(usize, 0), r.app.query.text().len);
    try testing.expect(!r.app.typing);
}

test "a press on a column sorts by it, again turns it round, and it can be put back" {
    var r: Rig = .{};
    try r.start(.{ .name = "t", .seconds = 8 });
    defer r.deinit();
    const y = r.app.list.y - 19;
    try r.p.click(60, y);
    try testing.expectEqualStrings("Calculator", r.first());
    try r.p.click(60, y);
    try testing.expectEqualStrings("Web browser", r.first());
    r.app.setMetric(.mem);
    try testing.expectEqualStrings("Web browser", r.first());
}

test "hardware opens by its name and by Details, scrolls, and Escape leads back" {
    var r: Rig = .{};
    try r.start(.{ .name = "test", .run = idle });
    defer r.deinit();
    const p = &r.p;
    const app = &r.app;
    try testing.expect(app.wants() == null);
    // Beside "Stalls", at the right end.
    try p.click(p.width() - view_mod.edgeOf(p.width()) - 20, app.list.y - 48 - 62);
    try testing.expectEqual(app_mod.Page.hardware, app.page);
    try testing.expectEqual(detail.Part.cpu, app.wants().?.part);
    // The keys and the wheel move it, no further than it goes.
    app.key(.end);
    p.h.ui.refresh();
    try p.frame();
    const s = app.scrolls.getPtr(.hardware);
    try testing.expect(s.at > 0 and s.at == s.most);
    try testing.expect(!app.wheel(300, 500, 0, 60));
    try testing.expect(app.wheel(300, 500, 0, -100000));
    try testing.expectEqual(@as(f32, 0), s.at);
    try testing.expect(!app.wheel(300, 20, 0, 60));
    p.h.ui.refresh();
    try p.frame();
    // Another of the five starts at its top; one second gone by asks for nothing.
    app.key(.down);
    try p.frame();
    try p.click(p.width() / 5 * 3.5, top + 12);
    try testing.expectEqual(model_mod.Metric.disk, app.metric);
    try testing.expectEqual(@as(f32, 0), s.at);
    try testing.expectEqual(detail.Part.disk, app.wants().?.part);
    app.key(.left);
    try testing.expect(app.pin != null);
    try testing.expect(app.wants() == null);
    app.key(.escape);
    try testing.expect(app.pin == null);
    try testing.expectEqual(app_mod.Page.hardware, app.page);
    // Nothing in the list can be ended from here.
    app.picked = app.rows.items[0].item.id;
    app.key(.delete);
    app.key(.enter);
    try testing.expect(app.dialog == null);
    // Back to where it was opened from: the list, or the first page.
    app.key(.escape);
    try testing.expectEqual(app_mod.Page.activity, app.page);
    try testing.expect(app.wants() == null);
    app.goTo(.overview);
    try p.frame();
    try p.click(265, top / 2);
    try testing.expectEqual(app_mod.Page.hardware, app.page);
    app.key(.escape);
    try testing.expectEqual(app_mod.Page.overview, app.page);
    app.key(.escape);
    try testing.expectEqual(app_mod.Page.overview, app.page);
}

test "overview: each tile leads to its page, an app to its row, and its order rests" {
    var r: Rig = .{};
    try r.start(.{ .name = "t", .page = .overview, .seconds = 70 });
    defer r.deinit();
    const p = &r.p;
    const app = &r.app;
    try testing.expectEqual(detail.Part.pc, app.wants().?.part);
    const Way = struct { f32, f32, model_mod.Metric };
    for ([_]Way{ .{ 200, 100, .cpu }, .{ 700, 100, .mem }, .{ 300, 350, .gpu }, .{ 700, 700, .net }, .{ 200, 900, .disk } }) |w| {
        p.h.advance(ms(700));
        try p.click(w[0], top + w[1]);
        try testing.expectEqual(app_mod.Page.hardware, app.page);
        try testing.expectEqual(w[2], app.metric);
        app.key(.escape);
        try testing.expectEqual(app_mod.Page.overview, app.page);
        try p.frame();
    }
    // Under the pointer the busiest stay where they are; else they move only now and then.
    p.h.move(150, top + 620);
    try p.frame();
    const was = app.overview;
    for (0..5) |_| try p.second();
    try testing.expectEqualSlices(u64, was.ids[0..was.count], app.overview.ids[0..app.overview.count]);
    try testing.expectEqual(was.at, app.overview.at);
    const first = was.ids[0];
    try p.click(150, top + 620);
    try testing.expectEqual(app_mod.Page.activity, app.page);
    try testing.expectEqual(first, app.picked.?);
    app.key(.escape);
    try testing.expect(app.picked == null);
    // A digit is a device, and one that was closed isn't among the busiest any more.
    app.goTo(.overview);
    away(p);
    p.without = 3;
    try p.second();
    for (app.overview.ids[0..app.overview.count]) |id| try testing.expect(app.model.byId(id).?.alive);
}

test "hardware: a disk is picked, and what the memory's dots say" {
    var r: Rig = .{};
    try r.start(.{ .name = "t", .run = hardwareDisk });
    defer r.deinit();
    const p = &r.p;
    const app = &r.app;
    try testing.expectEqual(@as(u64, 0), app.drive);
    try p.click(500, top + 165);
    try testing.expectEqual(App.driveId("sda"), app.drive);
    // One that was pulled out: the one the system is on shows.
    app.drive = App.driveId("gone");
    p.h.ui.refresh();
    try p.frame();
    // The first app of the memory's leads to its row.
    app.openDevice(.mem);
    try p.second();
    try p.click(100, top + 354);
    try testing.expectEqual(app_mod.Page.activity, app.page);
    try testing.expectEqualStrings("Web browser", app.model.byId(app.picked.?).?.name);
}

test "hardware: an address is copied, a locked number and the stalls lead on" {
    var r: Rig = .{};
    try r.start(.{ .name = "test", .run = hardwareNetwork });
    defer r.deinit();
    const p = &r.p;
    const app = &r.app;
    try p.click(p.width() - 100, top + 332);
    try testing.expect(app.clip_asked);
    try testing.expectEqualStrings("192.0.2.80:443", app.clip.items);
    // The connection of another user.
    try p.click(p.width() - 90, top + 444);
    try testing.expect(app.unlock_asked);
    app.unlock_asked = false;
    app.key(.home);
    app.setMetric(.cpu);
    p.h.ui.refresh();
    try p.frame();
    try p.click(600, top + 460);
    try testing.expect(app.dialog != null and app.dialog.? == .unlock);
    app.key(.escape);
    app.setRights(.on);
    p.h.ui.refresh();
    try p.frame();
    try p.click(600, top + 460);
    try testing.expect(app.dialog == null);
    try p.click(870, top + 847);
    try testing.expect(app.dialog != null and app.dialog.? == .pressure);
}

test "hardware: long names, and names that end in numbers, are no two things of one name" {
    var r: Rig = .{};
    try r.start(.{ .name = "t", .seconds = 8 });
    defer r.deinit();
    r.app.setMetric(.net);
    r.app.goTo(.hardware);
    try r.p.second();
    const m = &r.app.model;
    const browser = m.apps.items[2];
    m.gpa.free(browser.now.name);
    browser.now.name = try m.gpa.dupe(u8, "A web browser with a really long name");
    browser.name = browser.now.name;
    const pid = for (m.procs.items) |p| {
        if (p.app == m.apps.items[2]) break p.pid;
    } else unreachable;
    var talks: [18]board.Talk = undefined;
    for (&talks) |*t| t.* = .{ .pid = pid, .remote = "192.0.2.80:443" };
    // Without an app of their own: "Process 1", "Process 11".
    talks[1].pid = 11;
    talks[17].pid = 1;
    r.app.boards.getPtr(.net).detail.hard.talks = &talks;
    r.app.key(.end);
    r.h.ui.refresh();
    try r.p.frame();
    r.app.key(.end);
    r.h.ui.refresh();
    try r.p.frame();
}

test "hardware: a counter that jumps by more than Linux can count" {
    var r: Rig = .{};
    try r.start(.{ .name = "t", .seconds = 8 });
    defer r.deinit();
    r.app.setMetric(.cpu);
    r.app.goTo(.hardware);
    try r.p.second();
    for ([_]f32{ 1e30, -1e30, std.math.inf(f32), 3 }) |v| {
        r.app.boards.getPtr(.cpu).detail.hard.switches.each = v;
        for ([_]app_mod.Key{ .home, .end }) |k| {
            r.app.key(k);
            r.h.ui.refresh();
            try r.p.frame();
        }
    }
}

/// The processor's time this thread has had, ns: others at work don't count.
fn busy() u64 {
    var t: std.os.linux.timespec = undefined;
    _ = std.os.linux.clock_gettime(.THREAD_CPUTIME_ID, &t);
    return @as(u64, @intCast(t.sec)) * std.time.ns_per_s + @as(u64, @intCast(t.nsec));
}

test "the tree: everybody once, under who started it, and eight times as many take about eight times as long" {
    var app: App = try .init(testing.allocator);
    defer app.deinit();
    app.setMode(.tree);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var took: [2]u64 = undefined;
    for (&took, [_]u32{ 1000, 8000 }) |*best, n| {
        var s: read.Sample = .{ .arena = .init(testing.allocator) };
        defer s.arena.deinit();
        const procs = try a.alloc(read.Proc, n);
        // The first ten are nobody's; each of the others was started by one of those before it.
        for (procs, 0..) |*p, i| p.* = .{ .id = n + i, .pid = @intCast(i + 2), .parent = @intCast(if (i < 10) 1 else 2 + i / 10), .app = 0, .name = "made up", .started = 1, .v = @splat(0) };
        var apps = [_]read.App{.{ .id = 1 << 63, .name = "App", .icon = "", .kind = .app, .v = @splat(0), .parts = n }};
        s.apps = &apps;
        s.procs = procs;
        try app.take(&s, 0);
        best.* = std.math.maxInt(u64);
        for (0..5) |_| {
            const from = busy();
            try app.fill();
            best.* = @min(best.*, busy() - from);
        }
        try testing.expectEqual(n, app.rows.items.len);
        var above: [41]u32 = undefined;
        for (app.rows.items) |r| {
            try testing.expectEqual(if (r.depth == 0) 1 else above[r.depth - 1], r.item.parent);
            above[r.depth] = r.item.pid;
        }
    }
    // With each looking through all of them it was sixty-four times.
    try testing.expect(took[1] < 30 * took[0]);
}

test "the tree: each started by the one before it, far down, and still found" {
    var app: App = try .init(testing.allocator);
    defer app.deinit();
    app.page = .activity;
    app.setMode(.tree);
    var s: read.Sample = .{ .arena = .init(testing.allocator) };
    defer s.arena.deinit();
    var procs: [3000]read.Proc = undefined;
    for (&procs, 0..) |*p, i| p.* = .{ .id = 1 + i, .pid = @intCast(i + 2), .parent = @intCast(i + 1), .app = 0, .name = if (i == 2999) "the last" else "made up", .started = 1, .v = @splat(0) };
    var apps = [_]read.App{.{ .id = 1 << 63, .name = "App", .icon = "", .kind = .app, .v = @splat(0), .parts = procs.len }};
    s.apps = &apps;
    s.procs = &procs;
    try app.take(&s, 0);
    try testing.expectEqual(procs.len, app.rows.items.len);
    for (app.rows.items, 0..) |r, i| try testing.expectEqual(i, r.depth);
    app.query.set(app.gpa, "last", 0);
    app.queryChanged();
    try testing.expectEqual(procs.len, app.rows.items.len);
    app.query.set(app.gpa, "nothing", 0);
    app.queryChanged();
    try testing.expectEqual(0, app.rows.items.len);
}

test "the tree: far down, neither the arrows nor the counts stand in the other columns" {
    var r: Rig = .{};
    try r.start(.{ .name = "t", .seconds = 8 });
    defer r.deinit();
    r.app.setMode(.tree);
    var s: read.Sample = .{ .arena = .init(testing.allocator) };
    defer s.arena.deinit();
    var procs: [60]read.Proc = undefined;
    for (&procs, 0..) |*p, i| p.* = .{ .id = 1 + i, .pid = @intCast(i + 2), .parent = @intCast(i + 1), .app = 0, .name = "made up", .started = 1, .v = @splat(0) };
    var apps = [_]read.App{.{ .id = 1 << 63, .name = "App", .icon = "", .kind = .app, .v = @splat(0), .parts = procs.len }};
    s.apps = &apps;
    s.procs = &procs;
    try r.app.take(&s, r.h.now);
    away(&r.p);
    // About thirty levels down, where they would be in the middle of the window.
    r.app.scroll = 27 * 39;
    r.h.ui.refresh();
    try r.p.frame();
    const want = try testing.allocator.dupe(u32, r.h.pixels);
    defer testing.allocator.free(want);
    // Nor does a click on a number there fold the row.
    for (0..26) |i| try r.p.click(view_mod.edgeOf(r.p.width()) + 27 * 18 + 5 + @as(f32, @floatFromInt(i)) * 18, r.app.list.y + (@as(f32, @floatFromInt(i % 6)) + 0.5) * 39);
    try testing.expectEqual(procs.len, r.app.rows.items.len);
    r.app.key(.escape);
    r.app.pick(null);
    r.app.scroll = 27 * 39;
    away(&r.p);
    r.h.ui.refresh();
    try r.p.frame();
    // Without them the rest is as it was; nobody is held at the top then.
    try testing.expect(r.app.stuck_count > 0);
    for (r.app.rows.items) |*row| row.under = 0;
    r.h.ui.refresh();
    try r.p.frame();
    const wide: usize = @intCast(r.h.width);
    const list = r.app.list;
    for (@intFromFloat(list.y + app_mod.most_stuck * 39 + 2)..@intFromFloat(list.bottom() - 1)) |y| try testing.expectEqualSlices(u32, want[y * wide + wide / 2 .. (y + 1) * wide], r.h.pixels[y * wide + wide / 2 .. (y + 1) * wide]);
}

test "the menus: a press beside one only closes it, and the columns stay to pick more" {
    var r: Rig = .{};
    try r.start(.{ .name = "t", .seconds = 8 });
    defer r.deinit();
    try r.p.click(r.p.width() - 60, top + 36);
    try testing.expect(r.app.menu.? == .range);
    // The third range.
    try r.p.click(r.p.width() - 120, top + 56 + 5 + 27 + 33 * 2.5);
    try testing.expectEqual(app_mod.Range.quarter, r.app.range);
    try testing.expect(r.app.menu == null);

    try r.p.click(r.p.width() - 38 - 15, r.p.tools());
    try testing.expect(r.app.menu.? == .columns);
    const m = r.app.menu_rect;
    // The first column: PID.
    try r.p.click(m.x + 60, m.y + 5 + 33 + 11 + 27 + 16);
    try testing.expect(r.app.menu != null);
    try testing.expect(!r.app.chosen.?.contains(.pid));
    // A row under the pointer isn't picked by the press that closes the menu.
    try r.p.click(300, try r.p.row("Films"));
    try testing.expect(r.app.menu == null and r.app.picked == null);
    // The right button on it does both.
    r.app.rightAt(300, try r.p.row("Films"));
    r.h.ui.refresh();
    try r.p.frame();
    try testing.expectEqualStrings("Films", r.picked());
    try testing.expect(r.app.menu.? == .row);
}

/// Whom the small window shows; "" while it is closed.
fn shown(r: *Rig) []const u8 {
    const d = r.app.dialog orelse return "";
    return if (d == .inspect) r.app.inspected().?.name else "";
}

test "inspect opens by a double click, Enter, the foot and the menu, and gives the same page back" {
    var r: Rig = .{};
    try r.start(.{ .name = "t", .seconds = 8 });
    defer r.deinit();
    const H: f32 = @floatFromInt(r.h.size[1]);
    try testing.expect(r.app.wants() == null);
    try r.p.pick("Films");
    try testing.expectEqualStrings("", shown(&r));
    const scroll = r.app.scroll;
    r.app.key(.enter);
    r.h.ui.refresh();
    try r.p.frame();
    try testing.expectEqualStrings("Films", shown(&r));
    r.app.key(.escape);
    try testing.expectEqualStrings("", shown(&r));
    try testing.expectEqualStrings("Films", r.picked());
    try testing.expectEqual(scroll, r.app.scroll);
    // Closed, nothing is read any more, and nothing of it kept.
    try testing.expect(r.app.wants() == null and r.app.inspect.look.key == 0);

    // Two quick clicks on another. A third right after, on the shade, isn't meant for it.
    r.h.advance(ms(700));
    const y = try r.p.row("Notes");
    try r.p.click(180, y);
    try r.p.click(180, y);
    try testing.expectEqualStrings("Notes", shown(&r));
    try testing.expectEqualStrings("Notes", r.picked());
    try r.p.click(180, y);
    try testing.expectEqualStrings("Notes", shown(&r));
    // Later such a press closes it, and picks nothing.
    r.h.advance(ms(700));
    try r.p.click(180, try r.p.row("Films"));
    try testing.expectEqualStrings("", shown(&r));
    try testing.expectEqualStrings("Notes", r.picked());

    try r.p.click(r.p.width() - 190, H - 23);
    try testing.expectEqualStrings("Notes", shown(&r));
    // The cross.
    r.h.advance(ms(700));
    try r.p.click(r.p.sheet()[0] + 480, r.p.sheet()[1] + 30);
    try testing.expectEqualStrings("", shown(&r));

    for ([_]app_mod.Tab{ .overview, .control }, 0..) |t, i| {
        r.app.rightAt(300, try r.p.row("Films"));
        r.h.ui.refresh();
        try r.p.frame();
        const m = r.app.menu_rect;
        try r.p.click(m.x + 60, m.y + 5 + 16 + 33 * @as(f32, @floatFromInt(i)));
        try testing.expectEqualStrings("Films", shown(&r));
        try testing.expectEqual(t, r.app.inspect.tab);
        r.app.key(.escape);
    }
}

test "inspect's tabs, by the pointer and the keys: only the one that shows is read" {
    var r: Rig = .{};
    try r.start(.{ .name = "t", .seconds = 8 });
    defer r.deinit();
    try inspectApp(&r.p);
    for ([_][]const u8{ "files", "sockets", "linux", "control", "overview" }) |n| {
        try r.p.tab(n);
        try testing.expectEqualStrings(n, @tagName(r.app.wants().?.part));
        try testing.expectEqualStrings(n, @tagName(r.app.learnt().?.part));
        try testing.expectEqual(@as(usize, 7), r.app.wants().?.pids.len);
    }
    r.app.key(.left);
    try testing.expectEqual(app_mod.Tab.overview, r.app.inspect.tab);
    for (0..9) |_| r.app.key(.right);
    try testing.expectEqual(app_mod.Tab.control, r.app.inspect.tab);
    r.app.key(.left);
    // What was read for another tab is not this one's.
    try testing.expectEqual(app_mod.Tab.linux, r.app.inspect.tab);
    try testing.expect(r.app.learnt() == null);
    // An answer that comes too late is let go.
    r.p.fresh.key = 99;
    r.app.learn(&r.p.fresh);
    try testing.expect(r.app.learnt() == null);
    try r.p.frame();
    r.p.fresh.key = 99;
    r.app.learn(&r.p.fresh);
    try testing.expectEqual(detail.Part.linux, r.app.learnt().?.part);

    // The wheel and the keys move what is under the tabs, and another tab begins at its top.
    const c = r.p.sheet();
    try testing.expect(r.app.inspect.scroll_most > 0);
    try testing.expect(!r.app.wheel(c[0] + 200, c[1] + 50, 0, 40));
    try testing.expect(r.app.wheel(c[0] + 200, c[1] + 300, 0, 40));
    try testing.expectEqual(@as(f32, 40), r.app.inspect.scroll);
    r.app.key(.end);
    try testing.expectEqual(r.app.inspect.scroll_most, r.app.inspect.scroll);
    r.app.key(.home);
    try testing.expectEqual(@as(f32, 0), r.app.inspect.scroll);
    r.app.key(.end);
    try r.p.tab("files");
    try testing.expectEqual(@as(f32, 0), r.app.inspect.scroll);
}

test "inspect unfolds an app's processes, goes into one and back to the same place" {
    var r: Rig = .{};
    try r.start(.{ .name = "t", .seconds = 8 });
    defer r.deinit();
    try inspectApp(&r.p);
    const c = r.p.sheet();
    try r.p.click(c[0] + 80, c[1] + 491);
    try testing.expect(r.app.inspect.open);
    // They came into sight.
    const scroll = r.app.inspect.scroll;
    try testing.expect(scroll > 0 and scroll == r.app.inspect.scroll_most);
    var before: [7]u64 = undefined;
    @memcpy(&before, r.app.inspect.order.items);
    for (0..6) |_| try r.p.second();
    try testing.expectEqualSlices(u64, &before, r.app.inspect.order.items);

    // The last but one.
    try r.p.click(c[0] + 100, c[1] + inspect.height - 1 - 14 - 28 * 1.5);
    try testing.expectEqual(before[5], r.app.inspect.id);
    try testing.expectEqual(@as(usize, 1), r.app.wants().?.pids.len);
    try testing.expect(!r.app.inspect.open and r.app.inspect.scroll == 0);
    // Its threads: read only once they are unfolded, and in the order they had.
    try testing.expectEqual(detail.Part.overview, r.app.wants().?.part);
    try r.p.click(c[0] + 80, c[1] + 491);
    try testing.expectEqual(detail.Part.threads, r.app.wants().?.part);
    try testing.expectEqual(@as(usize, 10), r.app.learnt().?.threads.len);
    try testing.expect(std.math.isNan(r.app.learnt().?.threads[9].cpu));
    for (0..2) |_| try r.p.second();
    try testing.expectEqualStrings("timer", r.app.learnt().?.threads[9].name);
    try testing.expectApproxEqAbs(@as(f32, 18), r.app.learnt().?.threads[9].cpu, 1);
    try r.p.tab("files");

    try r.p.click(c[0] + 28, c[1] + 36);
    try testing.expectEqualStrings("Web browser", shown(&r));
    try testing.expect(r.app.inspect.open and r.app.inspect.from == null);
    try testing.expectEqual(app_mod.Tab.overview, r.app.inspect.tab);
    try testing.expectEqual(scroll, r.app.inspect.scroll);
    // The page behind still has the app picked.
    try testing.expectEqualStrings("Web browser", r.picked());
}

/// Where the line `n` of the priorities is.
fn level(p: *Play, n: usize) [2]f32 {
    return .{ p.sheet()[0] + 400, p.sheet()[1] + 112 + 48 + 16 + 5 + 5 + 16 + 33 * @as(f32, @floatFromInt(n)) };
}

test "inspect gives another priority, but only what Linux would allow" {
    var r: Rig = .{};
    try r.start(.{ .name = "t", .seconds = 8 });
    defer r.deinit();
    try open(&r.p, "Films", .control);
    const id = r.app.picked.?;
    const c = r.p.sheet();
    try r.p.click(c[0] + 400, c[1] + 160);
    try testing.expect(r.app.inspect.choosing);
    // Above normal needs admin rights: the press does nothing, and the menu stays.
    try r.p.click(level(&r.p, 1)[0], level(&r.p, 1)[1]);
    try testing.expect(r.app.change == null and r.app.inspect.choosing);
    // Escape closes only the menu, as does a press beside it, on a button.
    r.app.key(.escape);
    try testing.expect(!r.app.inspect.choosing);
    try testing.expectEqualStrings("Films", shown(&r));
    try r.p.click(c[0] + 400, c[1] + 160);
    try r.p.click(c[0] + 274, c[1] + 238);
    try testing.expect(!r.app.inspect.choosing and r.app.change == null);
    // What it has already is no change.
    try r.p.click(c[0] + 400, c[1] + 160);
    try r.p.click(level(&r.p, 2)[0], level(&r.p, 2)[1]);
    try testing.expect(!r.app.inspect.choosing and r.app.change == null);

    try r.p.click(c[0] + 400, c[1] + 160);
    try r.p.click(level(&r.p, 4)[0], level(&r.p, 4)[1]);
    try testing.expectEqual(app_mod.Change{ .id = id, .what = .{ .nice = 10 } }, r.app.change.?);
    r.app.changed(r.app.change.?, .{ .did = 1 });
    try testing.expectEqual(@as(?i8, 10), r.app.learnt().?.nice);
    try testing.expectEqualStrings("Films has priority 10 now", r.app.note);
    r.app.changed(r.app.change.?, .{ .refused = 1 });
    try testing.expectEqualStrings("Linux didn’t let System Monitor change Films.", r.app.note);
    // With admin rights all of them.
    r.p.teller.lowest = -20;
    try r.p.second();
    try r.p.click(c[0] + 400, c[1] + 160);
    try r.p.click(level(&r.p, 0)[0], level(&r.p, 0)[1]);
    try testing.expectEqual(@as(i8, -10), r.app.change.?.what.nice);
}

test "inspect suspends and resumes, but not Watchtower, nor what has to run, nor another user's" {
    var r: Rig = .{};
    try r.start(.{ .name = "t", .seconds = 8 });
    defer r.deinit();
    const c = r.p.sheet();
    try open(&r.p, "Films", .control);
    try r.p.click(c[0] + 274, c[1] + 238);
    try testing.expect(r.app.change.?.what == .pause);
    r.app.changed(r.app.change.?, .{ .did = 1 });
    try testing.expectEqualStrings("Films is suspended", r.app.note);
    r.h.ui.refresh();
    try r.p.frame();
    try r.p.click(c[0] + 274, c[1] + 238);
    try testing.expect(r.app.change.?.what == .wake);
    r.app.changed(r.app.change.?, .{ .did = 1 });
    try testing.expect(!r.app.isHeld(r.app.inspected().?));

    // Watchtower itself.
    r.app.change = null;
    r.app.me = r.app.main(r.app.inspected().?).?.pid;
    r.h.ui.refresh();
    try r.p.frame();
    try r.p.click(c[0] + 274, c[1] + 238);
    r.app.ask(.pause);
    try testing.expect(r.app.change == null);
    try testing.expect(!r.app.holdable(r.app.main(r.app.inspected().?).?));
    // Its priority may go down all the same.
    r.app.ask(.{ .nice = 5 });
    try testing.expect(r.app.change != null);
    r.app.change = null;
    r.app.me = 0;

    // Another user's: neither that, nor the question.
    r.p.teller.refused = .{ .count = 1, .of = 1, .other = true };
    try r.p.second();
    for ([_]f32{ 274, 356, 444 }) |x| try r.p.click(c[0] + x, c[1] + 238);
    try r.p.click(c[0] + 400, c[1] + 160);
    try testing.expect(r.app.change == null and !r.app.inspect.choosing);
    try testing.expectEqualStrings("Films", shown(&r));
    r.p.teller.refused = .{};

    // The desktop, and a second gone by.
    for (0..2) |i| {
        r.app.key(.escape);
        if (i == 1) r.app.pinAt(r.app.model.now - 2);
        try open(&r.p, if (i == 0) "Desktop" else "Films", .control);
        for ([_]f32{ 274, 356, 444 }) |x| try r.p.click(c[0] + x, c[1] + 238);
        r.app.ask(.pause);
        r.app.ask(.{ .nice = 5 });
        try testing.expect(r.app.change == null and r.app.dialog.? == .inspect);
    }
    // Of the past nothing is read.
    try testing.expect(r.app.wants() == null and r.app.learnt() == null);
}

test "inspect ends one through the question, a no leads back, and it closes with what it shows" {
    var r: Rig = .{};
    try r.start(.{ .name = "t", .seconds = 8 });
    defer r.deinit();
    const c = r.p.sheet();
    try open(&r.p, "Films", .control);
    for ([_]f32{ 356, 444 }, 0..) |x, i| {
        try r.p.click(c[0] + x, c[1] + 238);
        try testing.expectEqual(i == 1, r.app.dialog.?.end.force);
        r.app.key(.escape);
        r.h.ui.refresh();
        try r.p.frame();
        try testing.expectEqualStrings("Films", shown(&r));
        try testing.expectEqual(app_mod.Tab.control, r.app.inspect.tab);
    }
    try r.p.click(c[0] + 356, c[1] + 238);
    r.app.key(.enter);
    try testing.expect(r.app.end != null and r.app.dialog == null and r.app.wants() == null);
    try testing.expectEqualStrings("Films", r.picked());

    // It ends by itself while the window shows it.
    r.app.end = null;
    r.app.ending = null;
    r.app.pick(null);
    try open(&r.p, "Films", .overview);
    r.p.without = 4;
    try r.p.second();
    try testing.expectEqual(@as(?app_mod.Dialog, null), r.app.dialog);
    try testing.expectEqualStrings("Films has closed", r.app.note);
    try testing.expect(r.app.wants() == null);
}

test "inspect copies what is pressed" {
    var r: Rig = .{};
    try r.start(.{ .name = "t", .seconds = 8 });
    defer r.deinit();
    const c = r.p.sheet();
    const Try = struct { tab: app_mod.Tab, x: f32, y: f32, text: []const u8 };
    for ([_]Try{
        .{ .tab = .overview, .x = 200, .y = 281, .text = "/usr/bin/made-up --new-window" },
        .{ .tab = .files, .x = 200, .y = 239, .text = "/home/sam/.cache/made-up/pages/index-of-everything-seen-this-week.sqlite" },
        .{ .tab = .sockets, .x = 440, .y = 282, .text = "192.0.2.80:443" },
        .{ .tab = .linux, .x = 200, .y = 456, .text = "/user.slice/made-up.slice/app.slice/app-made-up.scope" },
    }) |t| {
        r.app.clip_asked = false;
        // The browser: the numbers of its rows are those in the pictures.
        try open(&r.p, "Web browser", t.tab);
        try r.p.click(c[0] + t.x, c[1] + t.y);
        try testing.expect(r.app.clip_asked);
        try testing.expectEqualStrings(t.text, r.app.clip.items);
        try testing.expectEqualStrings("Copied", r.app.note);
        r.app.key(.escape);
        r.app.pick(null);
    }
}

/// Every service's name in the order of the rows, with spaces between.
fn standing(r: *Rig, buf: []u8) []const u8 {
    var w: std.Io.Writer = .fixed(buf);
    for (r.app.services.rows.items) |x| w.print("{s} ", .{r.app.boards.getPtr(.services).detail.services[x.at].name}) catch break;
    return w.buffered();
}
fn stateOf(r: *Rig, name: []const u8) units.State {
    for (r.app.boards.getPtr(.services).detail.services) |s| if (std.mem.eql(u8, s.name, name)) return s.state;
    unreachable;
}
fn made_(name: []const u8) usize {
    for (made_services, 0..) |m, i| if (std.mem.eql(u8, m[0], name)) return i;
    unreachable;
}

test "services: the failed one first, each with its oldest process, and only what shows is drawn" {
    var r: Rig = .{};
    try r.start(.{ .name = "t", .seconds = 3, .mood = .served, .run = servicesPage });
    defer r.deinit();
    var b: [4000]u8 = undefined;
    const order = standing(&r, &b);
    try testing.expect(std.mem.startsWith(u8, order, "a-backup-with-a-very-long-name-that-never-seems-to-end colours dbus-broker disks "));
    try testing.expect(std.mem.endsWith(u8, order, " wireless photo-sync web-server "));
    const l = r.app.services.rows.items;
    try testing.expectEqual(@as(u32, 0), l[0].pid);
    try testing.expectEqual(@as(u32, 132 + 14 * 9), l[1].pid);
    // Two hundred more cost nothing to draw.
    const few = r.h.ui.list.commands.items.len;
    r.p.teller.many = true;
    try r.p.second();
    try testing.expectEqual(@as(usize, 218), r.app.services.rows.items.len);
    try testing.expect(r.h.ui.list.commands.items.len < few + 12);
}

test "services: stopping asks, no does nothing, yes goes out once and is over when it shows" {
    var r: Rig = .{};
    try r.start(.{ .name = "t", .seconds = 3, .mood = .served, .run = servicesPage });
    defer r.deinit();
    const app = &r.app;
    const printing = made_("printing");
    var b: [2][4000]u8 = undefined;
    const before = standing(&r, &b[0]);
    var at = try serviceRow(&r.p, "printing");
    try r.p.click(at[0], at[1]);
    try testing.expectEqualStrings("printing", app.dialog.?.service.name());
    try testing.expect(!app.dialog.?.service.start);
    app.key(.escape);
    try testing.expect(app.dialog == null and app.order_asked == null);
    // Beside the button nothing happens.
    try r.p.click(300, at[1]);
    try testing.expect(app.dialog == null);
    // The same press can't answer too: a second one a little later does.
    try r.p.click(at[0], at[1]);
    const yes: [2]f32 = .{ (980 + 420) / 2 - 22 - 20, @round((1000 - 152) * 0.42) + 152 - 38 };
    try r.p.click(yes[0], yes[1]);
    try testing.expect(app.dialog != null);
    r.h.advance(ms(500));
    try r.p.click(yes[0], yes[1]);
    try testing.expect(app.dialog == null);
    try testing.expectEqualStrings("printing", app.order_asked.?.name());
    app.order_asked = null;
    // Under way: the others rest, and all stand where they stood.
    at = try serviceRow(&r.p, "power");
    try r.p.click(at[0], at[1]);
    try testing.expect(app.dialog == null and app.order_asked == null);
    services.served(app, .done, r.h.now);
    try testing.expect(app.again_asked);
    try r.p.second();
    try testing.expect(app.services.doing != null);
    r.p.teller.states[printing] = .stopping;
    try r.p.second();
    try testing.expect(app.services.doing != null);
    r.p.teller.states[printing] = .stopped;
    try r.p.second();
    try testing.expect(app.services.doing == null);
    try testing.expectEqualStrings("printing has stopped", app.note);
    try testing.expectEqualStrings(before, standing(&r, &b[1]));
    // It offers to start it again now, without a question.
    at = try serviceRow(&r.p, "printing");
    try r.p.click(at[0], at[1]);
    try testing.expect(app.dialog == null and app.order_asked.?.start);
    services.served(app, .done, r.h.now);
    // What is still as it was right after hasn't begun yet.
    try r.p.tell();
    try testing.expect(app.services.doing != null);
    r.p.teller.states[printing] = .running;
    for (0..2) |_| try r.p.second();
    try testing.expectEqualStrings("printing has started", app.note);
    // Leaving and coming back puts them in order again.
    r.p.teller.states[made_("network")] = .failed;
    try r.p.second();
    try testing.expectEqualStrings(before, standing(&r, &b[1]));
    try goTo(&r.p, .activity);
    try goTo(&r.p, .services);
    try testing.expect(std.mem.startsWith(u8, standing(&r, &b[1])[55..], "network colours "));
}

test "services: a no from Linux, one that fails, one that takes long, and one that is left" {
    var r: Rig = .{};
    try r.start(.{ .name = "t", .seconds = 3, .mood = .served, .run = servicesUnderWay });
    defer r.deinit();
    const app = &r.app;
    services.served(app, .refused, r.h.now);
    try testing.expect(app.services.doing == null);
    try testing.expectEqualStrings("Linux didn’t let System Monitor stop printing.", app.note);
    const sound = units.Order.of(&.{ .name = "sound", .state = .running, .mine = true }, false).?;
    services.begin(app, sound);
    services.served(app, .failed, r.h.now);
    try testing.expectEqualStrings("sound couldn’t be stopped.", app.note);
    services.begin(app, sound);
    services.served(app, .done, r.h.now);
    for (0..9) |_| try r.p.second();
    try testing.expect(app.services.doing != null);
    for (0..3) |_| try r.p.second();
    try testing.expectEqualStrings("sound is still running", app.note);
    try testing.expect(app.services.doing == null);
    // Started, and dead at once.
    var start = sound;
    start.start = true;
    services.begin(app, start);
    services.served(app, .done, r.h.now);
    r.p.teller.states[made_("sound")] = .failed;
    for (0..2) |_| try r.p.second();
    try testing.expectEqualStrings("sound stopped again at once.", app.note);
    // The password takes its time: the page can be left, and the order isn't forgotten.
    services.begin(app, sound);
    try goTo(&r.p, .activity);
    try testing.expect(app.services.doing != null);
    services.served(app, .done, r.h.now);
    try testing.expectEqualStrings("sound was told to stop", app.note);
    try testing.expect(app.services.doing == null);
}

test "services: one no longer named has stopped, and a bus that is silent changes nothing" {
    var r: Rig = .{};
    try r.start(.{ .name = "t", .seconds = 3, .mood = .served, .run = servicesPage });
    defer r.deinit();
    var b: [2][4000]u8 = undefined;
    const before = standing(&r, &b[0]);
    r.p.teller.silent = true;
    try r.p.second();
    try testing.expectEqualStrings(before, standing(&r, &b[1]));
    try testing.expectEqual(units.State.running, stateOf(&r, "network"));
    r.p.teller.silent = false;
    // The question about it goes away with it.
    var at = try serviceRow(&r.p, "network");
    try r.p.click(at[0], at[1]);
    try testing.expect(r.app.dialog != null);
    r.p.teller.states[made_("network")] = null;
    for (0..3) |_| try r.p.second();
    try testing.expect(r.app.dialog == null);
    try testing.expectEqualStrings(before, standing(&r, &b[1]));
    try testing.expectEqual(units.State.stopped, stateOf(&r, "network"));
    r.p.teller.states[made_("network")] = .running;
    try r.p.second();
    try testing.expectEqual(units.State.running, stateOf(&r, "network"));
    try testing.expectEqualStrings(before, standing(&r, &b[1]));
    // What the PC can't do without has no button.
    at = try serviceRow(&r.p, "dbus-broker");
    try r.p.click(at[0], at[1]);
    try testing.expect(r.app.dialog == null and r.app.order_asked == null);
}

test "services: the search, the wheel and the keys, and a second gone by" {
    var r: Rig = .{};
    try r.start(.{ .name = "t", .seconds = 12, .mood = .served, .size = view_mod.min_size, .run = servicesPage });
    defer r.deinit();
    const app = &r.app;
    const s = app.scrolls.getPtr(.services);
    try testing.expect(app.wheel(300, 400, 0, 60));
    try testing.expectEqual(@as(f32, 60), s.at);
    // Over the titles the wheel does nothing: only the rows move.
    try testing.expect(!app.wheel(300, top + 43, 0, 60));
    app.key(.end);
    r.h.ui.refresh();
    try r.p.frame();
    try testing.expectEqual(s.most, s.at);
    const at = try serviceRow(&r.p, "web-server");
    try testing.expect(at[1] + 27 <= s.body.bottom());
    try r.p.type_("dns");
    try testing.expectEqual(@as(f32, 0), s.at);
    try testing.expectEqual(@as(usize, 1), app.services.rows.items.len);
    try r.p.type_("132");
    var b: [4000]u8 = undefined;
    try testing.expectEqualStrings("network ", standing(&r, &b));
    app.key(.escape);
    try testing.expectEqual(made_services.len, app.services.rows.items.len);
    app.pinAt(8);
    r.h.ui.refresh();
    try r.p.frame();
    const stop = try serviceRow(&r.p, "colours");
    try r.p.click(stop[0], stop[1]);
    try testing.expect(app.dialog == null);
    app.key(.escape);
    try testing.expect(app.pin == null and app.page == .services);
}

test "startup: a switch acts at once, slides, and an older look doesn't turn it back" {
    var r: Rig = .{};
    try r.start(.{ .name = "t", .seconds = 3, .run = startupPage });
    defer r.deinit();
    const app = &r.app;
    const list = &app.boards.getPtr(.startup).detail.startup;
    const at = switchAt(&r.p, 4);
    // A look that was begun before.
    r.p.fresh.key = app.wants().?.key;
    r.p.fresh.detail = try r.p.teller.answer(r.p.fresh.arena.allocator(), app.wants().?, r.h.now);
    try r.p.click(at[0], at[1]);
    try testing.expect(list.*[4].on);
    try testing.expectEqual(@as(usize, 1), app.startup.asked.items.len);
    app.learn(&r.p.fresh);
    try testing.expect(list.*[4].on);
    // It is under way for a moment, and then rests.
    var frames: usize = 0;
    while (r.h.ui.animating) : (frames += 1) {
        r.h.advance(ms(16));
        try r.p.frame();
        if (frames > 12) return error.NeverRests;
    }
    try testing.expect(frames >= 6);
    try r.h.expectFullRedraw();
    // Back before it was written: nothing to do.
    r.h.advance(ms(700));
    try r.p.click(at[0], at[1]);
    try testing.expect(!list.*[4].on and app.startup.asked.items.len == 0);
    // Beside the switch nothing happens.
    try r.p.click(300, at[1]);
    try testing.expect(!list.*[4].on);
    // Without motion it is there at once.
    r.h.ui.setMotion(false);
    try r.p.click(at[0], at[1]);
    try testing.expect(list.*[4].on and !r.h.ui.animating);
}

test "startup: what is switched is written, and what can't be goes back and says so" {
    const dir = zui.os.private_file.testing_dir;
    const root = try dir.make("watchtower-startup");
    defer dir.removeTree(root.slice()) catch {};
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const f: autostart.Folders = .{ .mine = try a.print("{s}/home/autostart", .{root.slice()}), .others = &.{try a.print("{s}/pc", .{root.slice()})} };
    try zui.os.sys.makePath(f.others[0], 0o700);
    try zui.os.private_file.replaceQuick(try a.print("{s}/made-up-4.desktop", .{f.others[0]}), "[Desktop Entry]\nName=Photos\nExec=photos\n");
    var r: Rig = .{};
    try r.start(.{ .name = "t", .seconds = 3, .run = startupPage });
    defer r.deinit();
    r.p.teller.on[4] = true;
    try r.p.second();
    const list = &r.app.boards.getPtr(.startup).detail.startup;
    const at = switchAt(&r.p, 4);
    try testing.expect(!startup.write(&r.app, &f));
    try r.p.click(at[0], at[1]);
    try testing.expect(startup.write(&r.app, &f));
    try testing.expect(!list.*[4].on and r.app.note.len == 0 and r.app.startup.asked.items.len == 0);
    const now = try f.list(a);
    try testing.expect(now.len == 1 and !now[0].on);
    // One that has gone meanwhile can't be written.
    r.h.advance(ms(700));
    const gone = switchAt(&r.p, 5);
    try r.p.click(gone[0], gone[1]);
    try testing.expect(list.*[5].on);
    try testing.expect(startup.write(&r.app, &f));
    try testing.expect(!list.*[5].on);
    try testing.expectEqualStrings("Terminal couldn’t be switched on.", r.app.note);
}

test "startup: what runs, its memory, and the last boot" {
    var r: Rig = .{};
    try r.start(.{ .name = "t", .seconds = 12, .run = startupPage });
    defer r.deinit();
    // Of those that are on: Music, Notes and the Web browser run.
    var sum: f32 = 0;
    for (r.app.model.apps.items) |i| for ([_][]const u8{ "Music", "Notes", "Web browser" }) |n| if (i.of == 0 and std.mem.eql(u8, i.name, n)) {
        sum += i.v[1];
    };
    try testing.expect(sum > 2);
    try testing.expectApproxEqAbs(sum, startup.memoryOfAll(&r.app), 0.001);
    // By the program it runs: an app of another name, a process of the background, and nobody.
    const list = r.app.boards.getPtr(.startup).detail.startup;
    const alone = for (r.app.model.procs.items) |p| {
        if (p.app.?.kind != .app and !p.foreign and p.v[1] > 0) break p;
    } else unreachable;
    for (list) |*e| e.on = false;
    try testing.expectEqual(@as(f32, 0), startup.memoryOfAll(&r.app));
    const shell = for (r.app.model.apps.items) |i| {
        if (std.mem.eql(u8, i.name, "Terminal")) break i;
    } else unreachable;
    list[0] = .{ .file = "x", .name = "Another name", .program = "shell", .on = true };
    try testing.expectApproxEqAbs(shell.v[1], startup.memoryOfAll(&r.app), 0.001);
    list[1] = .{ .file = "y", .name = "And another", .program = autostart.programOf(alone.cmd), .on = true };
    try testing.expectApproxEqAbs(shell.v[1] + alone.v[1], startup.memoryOfAll(&r.app), 0.001);
    // Twice the same one counts once.
    list[2] = .{ .file = "z", .name = "Terminal", .on = true };
    try testing.expectApproxEqAbs(shell.v[1] + alone.v[1], startup.memoryOfAll(&r.app), 0.001);
    list[1].program = "nobody";
    try testing.expectApproxEqAbs(shell.v[1], startup.memoryOfAll(&r.app), 0.001);
    try r.p.tell();
    // It isn't counted any more once it is closed.
    r.p.without = 2;
    try r.p.second();
    try testing.expect(startup.memoryOfAll(&r.app) < 0.5);
    r.app.pinAt(8);
    try testing.expect(startup.memoryOfAll(&r.app) > 2);
    // The wheel moves the rows.
    r.p.teller.many = true;
    try r.p.second();
    try testing.expect(r.app.wheel(300, 600, 0, 120));
    try testing.expectEqual(@as(f32, 120), r.app.scrolls.getPtr(.startup).at);
}

test "the top bar: two quick presses ask for the whole screen, a drag moves the window, one press does nothing" {
    var r: Rig = .{};
    try r.start(.{ .name = "t", .seconds = 3 });
    defer r.deinit();
    const app = &r.app;
    const p = &r.p;
    const x = p.width() / 2;
    try p.click(x, 4);
    try testing.expect(!app.move_asked and app.button_asked == null);
    try p.click(x, 4);
    try testing.expect(!app.move_asked and app.button_asked == .maximize);
    app.button_asked = null;
    // The third is a first one again, and slow ones are two single ones.
    try p.click(x, 4);
    try testing.expect(app.button_asked == null);
    p.h.advance(ms(700));
    try p.click(x, 4);
    try testing.expect(app.button_asked == null);
    p.h.advance(ms(700));
    p.h.press(x, 4);
    try p.frame();
    p.h.move(x + 2, 5);
    try p.frame();
    try testing.expect(!app.move_asked);
    p.h.move(x + 9, 5);
    try p.frame();
    try testing.expect(app.move_asked);
    app.move_asked = false;
    p.h.release(x + 9, 5);
    try p.frame();
    try p.click(x + 9, 5);
    try testing.expect(app.button_asked == null and !app.move_asked);
}

test "paste: into the search of either page, and copied or cut from it" {
    var r: Rig = .{};
    try r.start(.{ .name = "t", .seconds = 3, .mood = .served });
    defer r.deinit();
    const app = &r.app;
    // Nobody types: it goes nowhere.
    app.paste("films");
    try testing.expectEqualStrings("", app.query.text());
    app.key(.find);
    app.paste("films\n");
    try testing.expectEqualStrings("films", app.query.text());
    try testing.expectEqualStrings("Films", r.first());
    try testing.expectEqual(@as(usize, 1), app.rows.items.len);
    app.copyPicked(false);
    try testing.expect(!app.clip_asked);
    app.query.place(1, false);
    app.query.move(.on, .all, true);
    app.copyPicked(false);
    try testing.expectEqualStrings("ilms", app.clip.items);
    try testing.expect(app.clip_asked);
    app.copyPicked(true);
    try testing.expectEqualStrings("f", app.query.text());
    try testing.expect(app.rows.items.len > 1);
    try goTo(&r.p, .services);
    app.key(.find);
    app.paste("remote\nlogin");
    try testing.expectEqualStrings("remote login", app.filter.text());
    try testing.expectEqualStrings("f", app.query.text());
    try testing.expectEqual(@as(usize, 1), app.services.rows.items.len);
}

test "keys in the search: the list follows what is typed, erased and undone" {
    var r: Rig = .{};
    try r.start(.{ .name = "t", .seconds = 3 });
    defer r.deinit();
    const app = &r.app;
    const press = struct {
        fn press(a: *App, key: zui.input.Key, letters: []const u8, mods: zui.input.Mods) bool {
            var k: zui.input.KeyEvent = .{ .key = key, .state = .pressed, .mods = mods };
            @memcpy(k.text_buf[0..letters.len], letters);
            k.text_len = @intCast(letters.len);
            return a.fieldKey(&k);
        }
    }.press;
    const every = app.rows.items.len;
    app.key(.find);
    for ("films") |c| try testing.expect(press(app, .f, &.{c}, .{}));
    try testing.expectEqual(@as(usize, 1), app.rows.items.len);
    try testing.expect(press(app, .backspace, "", .{ .ctrl = true }));
    try testing.expectEqual(every, app.rows.items.len);
    try testing.expect(press(app, .z, "", .{ .ctrl = true }));
    try testing.expectEqualStrings("films", app.query.text());
    try testing.expectEqual(@as(usize, 1), app.rows.items.len);
    try testing.expect(press(app, .z, "", .{ .ctrl = true, .shift = true }));
    try testing.expectEqual(every, app.rows.items.len);
    try testing.expect(press(app, .q, "qq", .{}));
    try testing.expectEqual(@as(usize, 0), app.rows.items.len);
    try testing.expect(press(app, .home, "", .{}) and press(app, .delete, "", .{}) and press(app, .end, "", .{}));
    try testing.expect(press(app, .left, "", .{ .shift = true }));
    try testing.expectEqualStrings("q", app.query.picked());
    try testing.expect(press(app, .right, "", .{}) and press(app, .a, "", .{ .ctrl = true }) and press(app, .f, "f", .{}));
    try testing.expectEqualStrings("f", app.query.text());
    // These are the list's.
    for ([_]zui.input.Key{ .up, .down, .enter, .escape, .page_down }) |k| try testing.expect(!press(app, k, "", .{}));
}

test "the pointer in the search goes by whole letters, and picks up to one" {
    var r: Rig = .{};
    try r.start(.{ .name = "t", .seconds = 3 });
    defer r.deinit();
    const app = &r.app;
    // Each of these is one letter to a person.
    const letters = [_][]const u8{ "a", "e\u{301}", "\u{1f469}\u{200d}\u{1f469}\u{200d}\u{1f467}", "ö", "b" };
    var ends: [letters.len + 1]usize = undefined;
    ends[0] = 0;
    app.key(.find);
    for (letters, 0..) |l, i| {
        app.query.put(app.gpa, l);
        ends[i + 1] = app.query.text().len;
    }
    r.p.h.ui.refresh();
    try r.p.frame();
    const box = (try r.p.h.handle("search")).rect;
    const y = box.y + box.h / 2;
    r.p.h.press(box.x + 20, y);
    try r.p.frame();
    try testing.expectEqual(@as(usize, 0), app.query.caret);
    var seen: usize = 0;
    var x = box.x + 20;
    while (x < box.right() - 32) : (x += 1) {
        r.p.h.move(x, y);
        try r.p.frame();
        // Never back, and never past one that wasn't reached.
        if (app.query.caret != ends[seen]) seen += 1;
        try testing.expectEqual(ends[seen], app.query.caret);
        try testing.expectEqual(ends[seen], app.query.picked().len);
    }
    try testing.expectEqual(letters.len, seen);
    r.p.h.release(x, y);
    try r.p.frame();
    try testing.expectEqualStrings(app.query.text(), app.query.picked());
}

test "csv: a press in the menu, all that is read only when asked for, and a line for each" {
    var r: Rig = .{};
    try r.start(.{ .name = "t", .seconds = 12 });
    defer r.deinit();
    const app = &r.app;
    try testing.expect(!app.wantsExtra() and !csv.ready(app));
    try menuMore(&r.p);
    const m = app.menu_rect;
    try r.p.click(m.x + 60, m.y + 5 + 33 * 3.5);
    try testing.expect(app.menu == null and app.export_asked != null);
    try testing.expect(app.wantsExtra());
    try r.p.second();
    try testing.expect(csv.ready(app));
    var w: std.Io.Writer.Allocating = .init(testing.allocator);
    defer w.deinit();
    try csv.write(app, &w.writer, testing.allocator);
    var lines = std.mem.splitSequence(u8, w.written(), "\r\n");
    try testing.expectEqualStrings("\"Time\",\"Name\",\"PID\",\"Parent PID\",\"User\",\"Status\",\"CPU (%)\",\"Memory (GB)\",\"GPU (%)\",\"Disk (MB/s)\",\"Network (MB/s)\",\"Threads\",\"Started\",\"Nice\",\"Read (MB/s)\",\"Write (MB/s)\",\"Download (MB/s)\",\"Upload (MB/s)\",\"RSS (GB)\",\"Swap (GB)\",\"Open files\",\"Control group\",\"Waits for\",\"Command\"", lines.next().?);
    var n: usize = 0;
    while (lines.next()) |l| if (l.len > 0) {
        n += 1;
        try testing.expectEqual(@as(usize, 24 * 2), std.mem.countScalar(u8, l, '"'));
    };
    var there: usize = 0;
    for (app.model.procs.items) |p| there += @intFromBool(p.alive);
    try testing.expectEqual(there, n);
    // At a second gone by: those there then, without what is only known of now.
    app.pinAt(8);
    try testing.expect(csv.ready(app));
    w.clearRetainingCapacity();
    try csv.write(app, &w.writer, testing.allocator);
    lines = std.mem.splitSequence(u8, w.written(), "\r\n");
    _ = lines.next();
    var b: [24]u8 = undefined;
    const first = lines.next().?;
    try testing.expect(std.mem.startsWith(u8, first[1..], @import("words.zig").stamp(app.model.wall(8), .full, &b)));
    try testing.expect(std.mem.find(u8, first, "sleeping") == null and std.mem.find(u8, first, "Running") == null);
}

test "csv: a home without anything in it gets the file, and a home that is no folder a note" {
    const dir = zui.os.private_file.testing_dir;
    const root = try dir.make("watchtower-export");
    defer dir.removeTree(root.slice()) catch {};
    var r: Rig = .{};
    try r.start(.{ .name = "t", .seconds = 3 });
    defer r.deinit();
    const app = &r.app;
    var b: [300]u8 = undefined;
    const home = [_:null]?[*:0]const u8{(try std.fmt.bufPrintSentinel(&b, "HOME={s}", .{root.slice()}, 0)).ptr};
    app.export_asked = 1;
    csv.save(app, .{ .block = &home });
    try testing.expect(app.export_asked == null);
    try testing.expectEqualStrings("Saved to your home folder", app.note);
    try zui.os.sys.makePath((try zui.os.sys.Path.join(&.{ root.slice(), "Downloads" })).slice(), 0o700);
    csv.save(app, .{ .block = &home });
    try testing.expectEqualStrings("Saved to Downloads", app.note);
    csv.save(app, .{ .block = &.{"HOME=/dev/null"} });
    try testing.expectEqualStrings("The file couldn’t be saved.", app.note);
}

test "a second from before the window: its apps without their processes, and what nobody recorded" {
    var r: Rig = .{};
    try r.start(.{ .name = "t", .past = &.{ .{ .seconds = 25 }, .{ .gap = 9, .seconds = 10 } }, .seconds = 8 });
    defer r.deinit();
    const app = &r.app;
    const m = &app.model;
    // The window's first look is the newest recorded second.
    try testing.expectEqual(25 + 9 + 10 + 8, m.now);
    for (1..m.now + 1) |t| try testing.expectEqual(if (t > 25 and t <= 34) .none else if (t < 44) .recorded else model_mod.Origin.live, m.origin(t));
    // A gap in the picture, not a 0.
    const s = app.trace();
    for (s.seconds[s.blank..s.steps], s.all[s.blank..s.steps], s.blank..) |t, v, k| {
        const is = m.now - (s.steps - 1 - k);
        try testing.expectEqual(m.origin(is) == .none, std.math.isNan(v));
        try testing.expectEqual(if (m.origin(is) == .none) 0 else is, t);
    }
    var disk_of: [52]f32 = undefined;
    m.trace(m.apps.items[0], .disk, 1, &disk_of);
    // The first look alone doesn't tell how fast it is.
    for (disk_of, 1..) |v, t| try testing.expectEqual(t <= 44, std.math.isNan(v));
    // Nobody can go there by the picture, and the arrows go over it.
    app.pinAt(25);
    r.h.ui.refresh();
    try r.p.frame();
    try testing.expect(app.recorded() and app.rows.items.len > 5);
    for (app.rows.items) |row| try testing.expect(!row.item.kind.bare() and row.item.app == null);
    app.key(.right);
    try testing.expectEqual(35, app.pin.?);
    app.key(.left);
    try testing.expectEqual(25, app.pin.?);
    // At the ends they stay.
    app.pinAt(1);
    app.key(.left);
    try testing.expectEqual(1, app.pin.?);
    app.pinAt(m.now);
    app.key(.right);
    try testing.expectEqual(m.now, app.pin.?);
    // No light for an app's disk where only the PC's is known.
    app.pinAt(20);
    app.setMetric(.disk);
    const disks = app.trace();
    for (disks.seconds[disks.blank..disks.steps], disks.all[disks.blank..disks.steps], disks.one[disks.blank..disks.steps]) |t, all, one| if (m.origin(t) == .recorded) {
        try testing.expect(!std.math.isNan(all) and std.math.isNan(one));
    };
    app.setMetric(.cpu);
    // No processes, but searching, sorting and inspecting an app go on.
    app.pinAt(20);
    app.setMode(.processes);
    r.h.ui.refresh();
    try r.p.frame();
    try testing.expectEqual(0, app.rows.items.len);
    app.setMode(.apps);
    app.sortBy(.disk);
    app.sortBy(.name);
    try r.p.type_("mem>1");
    try testing.expectEqual(2, app.rows.items.len);
    try r.p.type_("");
    app.key(.escape);
    // The file has the apps then, with nothing for what isn't known.
    var w: std.Io.Writer.Allocating = .init(testing.allocator);
    defer w.deinit();
    app.pinAt(20);
    try csv.write(app, &w.writer, testing.allocator);
    var lines = std.mem.splitSequence(u8, w.written(), "\r\n");
    _ = lines.next();
    var n: usize = 0;
    var before: []const u8 = "";
    while (lines.next()) |l| if (l.len > 0) {
        n += 1;
        var cells = std.mem.splitScalar(u8, l, ',');
        _ = cells.next();
        const name = cells.next().?;
        try testing.expect(std.ascii.lessThanIgnoreCase(before, name));
        before = name;
        for (2..24) |i| try testing.expectEqual(i != 6 and i != 7, std.mem.eql(u8, "\"\"", cells.next().?));
        try testing.expectEqual(null, cells.next());
    };
    try testing.expectEqual(made.len, n);
    // At one that nobody knows there is nothing, and nothing falls over.
    app.pinAt(30);
    r.h.ui.refresh();
    try r.p.frame();
    try testing.expect(app.rows.items.len == 0 and !app.recorded());
}

test "the switch for recording: a press turns it, the menu stays open and as big as it was" {
    var r: Rig = .{};
    try r.start(.{ .name = "t", .seconds = 8 });
    defer r.deinit();
    const s = &r.app.recording;
    try menuMore(&r.p);
    const m = r.app.menu_rect;
    const x = m.x + 60;
    const y = m.bottom() - 90;
    // Not before it is known how it is.
    try r.p.click(x, y);
    try testing.expectEqual(null, s.wish);
    s.is = .{};
    try r.p.click(x, y);
    try testing.expectEqual(true, s.wish.?);
    try testing.expect(r.app.menu.? == .more);
    // Pressed again before it was done, and by the words nothing happens.
    try r.p.click(x, y);
    try testing.expectEqual(false, s.wish.?);
    try r.p.click(x, y + 50);
    try testing.expectEqual(false, s.wish.?);
    for ([_]keeping.Switch{ .{ .is = .{}, .failed = .on }, .{ .is = .{ .running = true }, .failed = .off }, .{ .silent = true }, .{ .is = .{ .at_login = true, .broke = true } } }) |x2| {
        s.* = x2;
        r.h.ui.refresh();
        try r.p.frame();
        try testing.expectEqual(m, r.app.menu_rect);
    }
}
