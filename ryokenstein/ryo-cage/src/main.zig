//! ryo-cage: the window program of RyOS. Apps connect, and their windows are drawn into a picture:
//! in memory, or on a real screen with keys and a mouse.

const std = @import("std");
const zui = @import("zui");
const sys = zui.os.sys;
const signals = zui.os.signals;
const spawn = zui.os.spawn;
const linux = std.os.linux;
const Server = @import("server.zig").Server;
const Socket = @import("socket.zig").Socket;
const options_mod = @import("options.zig");
const pace_mod = @import("pace.zig");
const Real = @import("real.zig").Real;
const Card = @import("card.zig").Card;
const sync = @import("sync.zig");
const Timing = @import("timing.zig").Timing;
const keyboard = @import("keyboard.zig");
const Wishes = @import("wishes.zig").Wishes;
const clock = @import("clock.zig");
const act = @import("act.zig");
const wallpaper = @import("wallpaper.zig");
const Panel = @import("panel.zig").Panel;
const no_parent = @import("panel.zig").no_parent;
const session = @import("panel.zig").session;
const Host = @import("x11_host.zig").Host;

pub const std_options: std.Options = .{ .signal_stack_size = zui.os.signal_stack_size };

const max_apps = options_mod.max_apps;

pub fn main(init: std.process.Init) u8 {
    run(init) catch |err| {
        // `parse` and `run` said why already.
        if (err != error.Told) say("{s}", .{sys.describe(err)});
        return 1;
    };
    return 0;
}

fn say(comptime fmt: []const u8, args: anytype) void {
    std.debug.print("ryo-cage: " ++ fmt ++ "\n", args);
}

fn sayEnded(reason: []const u8) void {
    if (!std.mem.eql(u8, reason, "closed") and !std.mem.eql(u8, reason, "hung up")) say("an app was cut off: {s}", .{reason});
}

const App = struct { pid: spawn.pid_t, fd: sys.fd_t };

fn run(init: std.process.Init) !void {
    const gpa = init.gpa;
    const env: sys.Environ = .of(init.minimal.environ);
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    const store = try arena.alloc([*:0]const u8, args.len);
    const o = options_mod.parse(args[1..], store) catch |err| {
        std.debug.print("{s}", .{options_mod.usage});
        return if (err == error.Help) {} else error.Told;
    };

    signals.ignorePipe();
    const signal_fd = try signals.block();
    defer sys.close(signal_fd);
    const runtime = env.folder("XDG_RUNTIME_DIR") orelse {
        say("XDG_RUNTIME_DIR isn't set", .{});
        return error.Told;
    };
    var socket: Socket = try .open(runtime);
    defer socket.close();

    var screen = o.screen;
    var real_store: Real = undefined;
    // With the real screen in our hands, a hang would leave the person with no way out.
    if (o.on_screen) dieAfter(20);
    defer dieAfter(0);
    const real: ?*Real = if (o.on_screen) &real_store else null;
    if (real) |it| {
        try it.init(gpa, env, o.real, if (o.draw) |who| switch (who) {
            .card => .card,
            .processor => .processor,
        } else .either);
        screen.card = if (it.graphics) |*card| card else null;
        screen.width = it.monitor.mode.hdisplay;
        screen.height = it.monitor.mode.vdisplay;
        screen.mhz = it.monitor.mode.mhz();
        screen.name = it.monitor.name();
        screen.about = "The real screen";
    }
    defer if (real) |it| {
        dieAfter(10);
        it.deinit();
    };

    // A card for a screen in memory. Only its file for drawing is opened, never a real screen.
    var card_store: Card = undefined;
    const in_memory = real == null and o.draw == .card;
    if (in_memory) {
        const path = o.real.card orelse "/dev/dri/renderD128";
        card_store.open(gpa, path) catch |err| {
            say("{s} can't draw for us ({s})", .{ path, @errorName(err) });
            return error.Told;
        };
        errdefer card_store.deinit();
        try card_store.makeCanvases(2, screen.width, screen.height, null);
        say("{s} draws", .{card_store.name()});
        screen.card = &card_store;
    }
    defer if (in_memory) card_store.deinit();

    var names: [1024]u8 = undefined;
    var server: Server = Server.init(gpa, screen, keyboard.systemNames(env, &names)) catch |err| switch (err) {
        error.NoLayout => again: {
            say("the keyboard layout isn't known; using the American one", .{});
            break :again try Server.init(gpa, screen, .{ .layout = "us" });
        },
        else => return err,
    };
    defer server.deinit();
    server.log = sayEnded;
    server.end_app = endApp;
    server.end_pid = endPid;
    var wishes: Wishes = try .init(gpa, env, o.style, o.settings, &sayMistake);
    defer wishes.deinit();
    var hour = clock.now().hour;
    wishes.grant(&server, hour);
    if (real) |it| it.input.choose(wishes.now());
    server.scene.wall.aside();
    server.scene.wall.folders = wallpaper.foldersOf(env);
    server.scene.pen.faces.aside(env);
    // It was asked for already, when nothing could be found yet.
    server.scene.pen.faces.start();
    var frame: Frame = .{ .gpa = gpa, .real = real, .wish = o.real.wish, .first = server.screen.shape() };
    defer frame.deinit();
    try frame.begin(&server);
    _ = try frame.fit(&server, &wishes);

    // A login on a text screen comes with the right to wake the computer, handed on to every app. Apps
    // must not have it: bubblewrap, which GTK loads its icons in, won't start with rights like that.
    _ = linux.prctl(@backingInt(linux.PR.CAP_AMBIENT), linux.PR.CAP_AMBIENT_CLEAR_ALL, 0, 0, 0);
    // Older apps: until one comes, only a door. It ends after them.
    var older: ?Host = .open(env);
    defer if (older) |*h| h.close(&server);
    const display = if (older) |*h| h.name() else null;
    var apps: [max_apps]App = undefined;
    var running: usize = 0;
    defer endApps(apps[0..running]);
    for (o.apps[0..o.app_count]) |argv| {
        const path = if (std.mem.findScalar(u8, std.mem.span(argv[0]), '/') != null)
            try sys.Path.from(std.mem.span(argv[0]))
        else
            spawn.onPath(env, std.mem.span(argv[0])) orelse {
                say("there is no program {s}", .{argv[0]});
                return error.Told;
            };
        const pid = try spawn.spawn(path.z(), argv, .{
            .environ = env,
            .stdout = 1,
            .stderr = 2,
            .own_group = true,
            .remove = &.{ "DISPLAY", "WAYLAND_SOCKET" },
            .set = if (display) |x| &.{ session, .{ .name = "WAYLAND_DISPLAY", .value = socket.name() }, .{ .name = "DISPLAY", .value = x }, no_parent } else &.{ session, .{ .name = "WAYLAND_DISPLAY", .value = socket.name() } },
        });
        apps[running] = .{ .pid = pid, .fd = spawn.exitFd(pid) catch |err| {
            spawn.signalGroup(pid, .KILL);
            return err;
        } };
        running += 1;
    }
    say("open at {s}", .{socket.name()});
    var own_paths: [3]sys.Path = undefined;
    // What starts the parts, the panel, and the lock.
    var own: [3]?Panel = .{ null, null, null };
    for (&own, &own_paths, [_]?[]const u8{ o.parts, o.panel, o.lock }, 0..) |*q, *path, maybe, i| {
        const name = maybe orelse continue;
        path.* = if (std.mem.findScalar(u8, name, '/') != null) try sys.Path.from(name) else spawn.onPath(env, name) orelse {
            say("there is no program {s}", .{name});
            return error.Told;
        };
        q.* = .{ .is = switch (i) {
            0 => .parts,
            1 => .panel,
            else => .lock,
        }, .path = path.z(), .environ = env, .display = socket.name(), .older = display };
    }
    server.lock.own_program = own[2] != null;
    // The parts last: the panel asks them until its end.
    defer for ([_]usize{ 2, 1, 0 }) |i| if (own[i]) |q| if (q.running) |r| endApps(&.{.{ .pid = r.pid, .fd = r.fd }});

    var hands: ?act.Script = if (real == null) if (o.hands) |path| try readHands(gpa, path) else null else null;
    defer if (hands) |*h| h.deinit(gpa);

    const start = sys.monoNs();
    const stop = if (o.after) |ns| start + ns else null;
    var late: pace_mod.Late = .{ .period = server.screen.period };
    var timing: Timing = .{ .keep = o.timing != null };
    defer timing.deinit(gpa);
    // When the picture on its way is seen, on a screen in memory.
    var show_at: u64 = 0;
    // The last picture was seen then.
    var last_seen: u64 = 0;
    var fds: std.ArrayList(linux.pollfd) = .empty;
    defer fds.deinit(gpa);
    var busy = false;
    server.changed();
    if (real) |it| try it.news(&server);
    while (true) {
        const began = sys.monoNs();
        for (&own) |*maybe| if (maybe.*) |*q| if (q.work(&server, began)) |err| say("the {t} didn't start: {s}", .{ q.is, @errorName(err) });
        server.time = @truncate(began / std.time.ns_per_ms);
        server.scene.now = @max(server.scene.now, seenAt(last_seen, server.screen.period, began));
        if (real) |it| try it.renew(&server);
        const away = if (real) |it| it.away or it.old else false;
        // Another screen starts with another beat, and what was learned of the old one is worth nothing.
        if (try frame.fit(&server, &wishes)) {
            late = .{ .period = server.screen.period };
            last_seen = 0;
        }
        if (hands) |*h| while (h.work(&server, began - start)) |name| try h.keep(gpa, &server, name);
        const due = late.start(began);
        const drew = server.settle(!away and began >= due);
        if (real) |it| {
            it.follow(&server);
            const again = it.waiting;
            if ((drew or again) and try it.present(&server)) {
                // Taking the screen over is slow, once: nothing to learn from.
                if (it.took_over) late.aim = 0 else late.drawn(if (again) it.asked else began, it.handed);
                timing.drawn(gpa, .{ .began = if (again) it.asked else began, .handed = it.handed, .aim = late.aim });
            }
        } else if (drew) {
            const now = sys.monoNs();
            late.drawn(began, now);
            timing.drawn(gpa, .{ .began = began, .handed = now, .aim = late.aim });
            show_at = pace_mod.nextShow(start, server.screen.period, now);
            if (hands) |*h| try h.frame(gpa, &server, began - start);
        }
        if (server.failed) |err| switch (err) {
            error.Lost, error.NoDriver, error.Refused => {
                say("the graphics card doesn't work any more ({s})", .{@errorName(err)});
                return error.Told;
            },
            else => {},
        };
        const now = sys.monoNs();
        if (stop) |at| if (now >= at) break;

        var wake: u64 = stop orelse std.math.maxInt(u64);
        const pace = server.screen.pace;
        if (real) |it| {
            if (it.waiting or it.old and !it.away) wake = @min(wake, it.again) else if (pace.on_its_way) wake = @min(wake, it.overdue());
        } else if (pace.on_its_way) wake = @min(wake, show_at);
        if (pace.wanted and !pace.on_its_way and !server.rest.dark() and !(if (real) |it| it.away or it.old else false)) wake = @min(wake, late.start(now));
        if (server.due(@truncate(now / std.time.ns_per_ms))) |ms| wake = @min(wake, now + @as(u64, ms) * std.time.ns_per_ms);
        if (hands) |*h| if (h.due(now - start, server.screen.period)) |at| {
            wake = @min(wake, start + at);
        };
        if (server.scene.spare_at) |at| wake = @min(wake, at);
        if (wishes.due(now)) |at| wake = @min(wake, at);
        if (wishes.followsClock()) wake = @min(wake, now + @as(u64, clock.now().left) * std.time.ns_per_s);
        for (&own) |*maybe| if (maybe.*) |*q| if (q.next(&server)) |at| {
            wake = @min(wake, at);
        };
        const wait: ?u64 = if (busy) 0 else if (wake == std.math.maxInt(u64)) null else wake -| now;

        fds.clearRetainingCapacity();
        try fds.append(gpa, .{ .fd = signal_fd, .events = linux.POLL.IN, .revents = 0 });
        try fds.append(gpa, .{ .fd = socket.fd, .events = linux.POLL.IN, .revents = 0 });
        for (apps[0..running]) |app| try fds.append(gpa, .{ .fd = app.fd, .events = linux.POLL.IN, .revents = 0 });
        const wishes_at = fds.items.len;
        // Without a watch it is -1, which nobody waits for.
        for (wishes.watches()) |fd| try fds.append(gpa, .{ .fd = fd, .events = linux.POLL.IN, .revents = 0 });
        const wall_at = fds.items.len;
        try fds.append(gpa, .{ .fd = server.scene.wall.bell, .events = linux.POLL.IN, .revents = 0 });
        try fds.append(gpa, .{ .fd = server.scene.pen.faces.bell(), .events = linux.POLL.IN, .revents = 0 });
        const own_at = fds.items.len;
        for (own) |maybe| try fds.append(gpa, .{ .fd = if (maybe) |q| (if (q.running) |r| r.fd else -1) else -1, .events = linux.POLL.IN, .revents = 0 });
        const older_at = fds.items.len;
        if (older) |*h| try fds.appendSlice(gpa, &h.polls(&server));
        const first_real = fds.items.len;
        if (real) |it| {
            var more: [Real.most_polls]linux.pollfd = undefined;
            try fds.appendSlice(gpa, it.polls(&more));
        }
        const first_client = fds.items.len;
        for (server.clients.items) |c| {
            try fds.append(gpa, .{ .fd = c.conn.fd, .events = linux.POLL.IN | if (c.conn.waiting()) linux.POLL.OUT else @as(i16, 0), .revents = 0 });
        }
        const first_other = fds.items.len;
        // Pictures that apps are still drawing, and those the card still reads. Looking for them each
        // turn is `settle`'s work.
        const ready = try server.waitsFor(gpa, &fds);
        if (server.screen.card) |card| for (card.leaving.items) |l| try fds.append(gpa, .{ .fd = l.fence, .events = linux.POLL.IN, .revents = 0 });
        if (real != null) dieAfter(0);
        try sys.poll(fds.items, if (ready) 0 else wait);
        if (real != null) dieAfter(5);
        const woke = sys.monoNs();
        server.time = @truncate(woke / std.time.ns_per_ms);
        server.scene.now = @max(server.scene.now, seenAt(last_seen, server.screen.period, woke));

        const shown: ?u64 = if (real) |it|
            try it.read(&server, fds.items[first_real..first_client])
        else if (pace.on_its_way and sys.monoNs() >= show_at) show_at else null;
        if (shown) |at| {
            if (server.screen.card) |card| if (card.fence) |fence| if (sync.doneAt(fence)) |done| {
                late.finished(done);
                timing.finished(done);
            };
            late.seen(at);
            timing.seen(at);
            last_seen = at;
            server.shown(at);
        }
        if (real) |it| {
            if (it.quit) break;
            if (server.screen.pace.on_its_way and !it.waiting and sys.monoNs() >= it.overdue()) try it.forget(&server);
        }
        if (signals.take(signal_fd) != null) break;
        if (server.leaving) break;
        if (fds.items[wall_at].revents != 0) {
            server.scene.wall.heard();
            server.changed();
        }
        if (fds.items[wall_at + 1].revents != 0) server.scene.otherFace(&server);
        var other_wishes = false;
        for (0..2) |k| if (fds.items[wishes_at + k].revents != 0) {
            wishes.stirred(k);
            other_wishes = true;
        };
        if (wishes.followsClock()) {
            const now_hour = clock.now().hour;
            if (now_hour != hour) other_wishes = true;
            hour = now_hour;
        }
        if (other_wishes) {
            hour = clock.now().hour;
            wishes.grant(&server, hour);
            if (real) |it| it.input.choose(wishes.now());
        }
        busy = false;
        // Apps with work left over have nothing new on their socket, so ask each one.
        for (server.clients.items, fds.items[first_client..first_other]) |c, fd| {
            if (fd.revents & ~@as(i16, linux.POLL.OUT) != 0 or c.busy) {
                c.busy = c.work();
                busy = busy or c.busy;
            }
        }
        if (older) |*h| {
            var wrong: ?[]const u8 = null;
            if (h.work(&server, fds.items[older_at..][0..3], sys.monoNs(), &wrong)) busy = true;
            if (wrong) |what| say("X11 apps: {s}", .{what});
        }
        if (fds.items[1].revents != 0) while (socket.accept()) |fd| {
            _ = server.connect(fd) catch |err| say("an app couldn't connect: {s}", .{sys.describe(err)});
        };
        for (&own, fds.items[own_at..][0..own.len]) |*maybe, fd| if (fd.revents != 0) {
            const q = &maybe.*.?;
            if (q.ended(sys.monoNs())) |exit| if (q.is != .lock or !exit.success()) say("the {t} ended: {f}", .{ q.is, exit });
        };
        const had = running;
        var i = running;
        while (i > 0) {
            i -= 1;
            if (fds.items[2 + i].revents == 0) continue;
            const exit = spawn.wait(apps[i].pid) catch null;
            if (exit) |e| if (!e.success()) say("an app ended: {f}", .{e});
            sys.close(apps[i].fd);
            apps[i] = apps[running - 1];
            running -= 1;
        }
        if (had > 0 and running == 0 and stop == null and real == null) break;
    }

    timing.tell(&late);
    if (o.timing) |path| try timing.write(gpa, path);
    if (hands) |*h| for (h.shots.items) |shot| {
        var name: [512]u8 = undefined;
        if (shot.at) |at| {
            const path = std.fmt.bufPrintSentinel(&name, "{s}-{d:0>6}.ppm", .{ shot.name, at / std.time.ns_per_us / 100 }, 0) catch continue;
            try writePpm(gpa, path, shot.width, shot.height, shot.pixels);
        } else {
            const path = std.fmt.bufPrintSentinel(&name, "{s}", .{shot.name}, 0) catch continue;
            try writePng(gpa, path, shot.width, shot.height, shot.pixels);
        }
    };
    if (o.picture) |path| {
        try writePicture(gpa, &server, path);
        for (server.windows.items) |w| {
            const at = w.place();
            say("window \"{s}\" ({s}): {d}x{d} at {d}, {d}", .{ w.title, w.app_id, at.width(), at.height(), at.x0, at.y0 });
        }
    }
}

fn writePicture(gpa: std.mem.Allocator, server: *Server, path: [*:0]const u8) !void {
    const pixels = try act.see(gpa, server);
    defer gpa.free(pixels);
    return writePng(gpa, path, server.screen.width, server.screen.height, pixels);
}

fn writePng(gpa: std.mem.Allocator, path: [*:0]const u8, width: u32, height: u32, pixels: []const u32) !void {
    const png = try @import("screen.zig").png(gpa, width, height, pixels);
    defer gpa.free(png);
    return writeFile(path, png);
}

/// Plain pixels: a film has many pictures, and packing one takes half a second.
fn writePpm(gpa: std.mem.Allocator, path: [*:0]const u8, width: u32, height: u32, pixels: []const u32) !void {
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(gpa);
    try bytes.print(gpa, "P6 {d} {d} 255\n", .{ width, height });
    try bytes.ensureUnusedCapacity(gpa, pixels.len * 3);
    for (pixels) |p| bytes.appendSliceAssumeCapacity(&.{ @truncate(p >> 16), @truncate(p >> 8), @truncate(p) });
    return writeFile(path, bytes.items);
}

fn writeFile(path: [*:0]const u8, bytes: []const u8) !void {
    const file = try sys.open(path, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true }, 0o644);
    defer sys.close(file);
    try sys.writeAll(file, bytes);
}

fn readHands(gpa: std.mem.Allocator, path: [*:0]const u8) !act.Script {
    const text = zui.os.private_file.readAlloc(gpa, path, 1 << 20, null) catch |err| {
        say("{s} can't be read: {s}", .{ path, @errorName(err) });
        return error.Told;
    };
    var line: usize = 0;
    return act.Script.read(gpa, text, &line) catch |err| {
        if (err == error.Bad) say("{s}: line {d} isn't understood", .{ path, line });
        return if (err == error.Bad) error.Told else err;
    };
}

/// The size, scale and beat of the screen, as the person wants them.
const Frame = struct {
    gpa: std.mem.Allocator,
    real: ?*Real,
    /// What the command line asked for, and the screen as it was at the start.
    wish: @import("monitor.zig").Wish,
    first: Shape,
    modes: []Mode = &.{},
    /// What was asked for last. The monitor may have given something else.
    asked: ?Choices.Display = null,

    const Shape = @import("screen.zig").Shape;
    const Mode = @import("screen.zig").Mode;
    const Choices = @import("choices.zig").Choices;

    /// Tells the screen what it could show.
    fn begin(f: *Frame, server: *Server) !void {
        const it = f.real orelse {
            // A screen in memory can show anything. A few, to choose from.
            const some = [_][3]u32{ .{ 3840, 2160, 60_000 }, .{ 2560, 1440, 144_000 }, .{ 2560, 1440, 60_000 }, .{ 1920, 1080, 144_000 }, .{ 1920, 1080, 60_000 }, .{ 1280, 720, 60_000 } };
            f.modes = try f.gpa.alloc(Mode, some.len);
            for (f.modes, some) |*m, s| m.* = .{ .width = s[0], .height = s[1], .mhz = s[2], .best = s[0] == f.first.width and s[1] == f.first.height and s[2] == f.first.mhz };
            server.screen.modes = f.modes;
            return;
        };
        const m = &it.monitor;
        const best = m.modeFor(.{});
        var list: std.ArrayList(Mode) = .empty;
        defer list.deinit(f.gpa);
        next: for (m.modes) |one| {
            if (!one.plain()) continue;
            const new: Mode = .{ .width = one.hdisplay, .height = one.vdisplay, .mhz = one.mhz(), .best = std.meta.eql(one, best) };
            for (list.items) |*old| if (old.width == new.width and old.height == new.height and old.mhz == new.mhz) {
                old.best = old.best or new.best;
                continue :next;
            };
            try list.append(f.gpa, new);
        }
        f.modes = try list.toOwnedSlice(f.gpa);
        server.screen.modes = f.modes;
        if (m.label().len > 0) server.screen.about = m.label();
    }

    fn deinit(f: *Frame) void {
        f.gpa.free(f.modes);
    }

    /// True: the screen isn't what it was.
    fn fit(f: *Frame, server: *Server, wishes: *const Wishes) !bool {
        // While others have the screen it is theirs. We look again once we are back.
        if (f.real) |it| if (it.away) return false;
        const screen = &server.screen;
        const wanted = wishes.display(screen.name, sys.monoNs());
        if (wanted == null and f.asked == null) return false;
        if (wanted) |a| if (f.asked) |b| if (a.same(b)) return false;
        f.asked = wanted;
        const before = screen.shape();
        var to = f.first;
        if (wanted) |d| {
            to.scale = @as(u32, d.scale) * 120 / 100;
            if (d.width > 0 and d.height > 0) {
                to.width = d.width;
                to.height = d.height;
            }
            if (d.rate > 0) to.mhz = d.rate;
        }
        if (f.real) |it| {
            var wish = f.wish;
            if (wanted) |d| {
                if (d.width > 0 and d.height > 0) wish.size = .{ d.width, d.height };
                if (d.rate > 0) wish.mhz = d.rate;
            }
            const is = try it.show(wish, if (wanted) |d| d.brightness else 100);
            to.width = is.width;
            to.height = is.height;
            to.mhz = is.mhz;
        } else {
            to.width = std.math.clamp(to.width, 320, 7680);
            to.height = std.math.clamp(to.height, 240, 4320);
            to.mhz = std.math.clamp(to.mhz, 1000, 1_000_000);
            if (screen.card) |card| if (to.width != before.width or to.height != before.height) {
                card.quiet();
                card.dropCanvases();
                try card.makeCanvases(2, to.width, to.height, null);
            };
        }
        try server.reshape(to);
        server.changed();
        const now = screen.shape();
        say("the screen: {d}x{d} at {d}.{d:0>3} Hz, {d}%", .{ now.width, now.height, now.mhz / 1000, now.mhz % 1000, now.scale * 100 / 120 });
        return !std.meta.eql(before, now);
    }
};

/// A file with a mistake is refused, and the old one stays.
fn sayMistake(words: []const u8) void {
    std.debug.print("ryo-cage: it stays as it was: {s}\n", .{std.mem.trimEnd(u8, words, "\n")});
}

/// When a picture will be seen that is drawn now: at the screen's next beat. On the beat, so that
/// everything moves by even steps.
fn seenAt(last: u64, period: u64, now: u64) u64 {
    if (last == 0 or now < last or now - last > 64 * period) return now + period;
    return pace_mod.nextShow(last, period, now);
}

/// Ends the program at the other end of a socket, at once: it didn't answer any more.
fn endApp(fd: sys.fd_t) void {
    const Peer = extern struct { pid: linux.pid_t, uid: u32, gid: u32 };
    var peer: Peer = .{ .pid = 0, .uid = 0, .gid = 0 };
    var len: u32 = @sizeOf(Peer);
    _ = sys.check(linux.getsockopt(fd, linux.SOL.SOCKET, linux.SO.PEERCRED, @ptrCast(&peer), &len)) catch return;
    if (peer.pid > 1 and peer.pid != linux.getpid()) _ = linux.kill(peer.pid, .KILL);
}

/// The same for an app that isn't at the other end of one.
fn endPid(pid: linux.pid_t) void {
    if (pid > 1 and pid != linux.getpid()) _ = linux.kill(pid, .KILL);
}

/// Asks the apps to end, so they can save, and ends those that take longer than a second.
fn endApps(apps: []const App) void {
    for (apps) |app| spawn.signalGroup(app.pid, .TERM);
    const until = sys.monoNs() + std.time.ns_per_s;
    for (apps) |app| {
        var fds = [_]linux.pollfd{.{ .fd = app.fd, .events = linux.POLL.IN, .revents = 0 }};
        while (fds[0].revents == 0 and sys.monoNs() < until) sys.poll(&fds, until -| sys.monoNs()) catch break;
        spawn.signalGroup(app.pid, .KILL);
        _ = spawn.wait(app.pid) catch {};
        sys.close(app.fd);
    }
}

/// The kernel ends us unless this is called again within so many seconds; 0 takes it back. logind
/// then puts the text screen back.
fn dieAfter(seconds: usize) void {
    const timer = [4]usize{ 0, 0, seconds, 0 };
    _ = linux.syscall3(.setitimer, 0, @intFromPtr(&timer), 0);
}

test {
    _ = @import("region.zig");
    _ = @import("pace.zig");
    _ = @import("window.zig");
    _ = @import("paint.zig");
    _ = @import("options.zig");
    _ = @import("socket.zig");
    _ = @import("drm.zig");
    _ = @import("monitor.zig");
    _ = @import("seat.zig");
    _ = @import("input.zig");
    _ = @import("cursor.zig");
    _ = @import("popup.zig");
    _ = @import("layer.zig");
    _ = @import("frost.zig");
    _ = @import("shell.zig");
    _ = @import("panel.zig");
    _ = @import("shell_tests.zig");
    _ = @import("capture_tests.zig");
    _ = @import("rest_tests.zig");
    _ = @import("lock_tests.zig");
    _ = @import("share_tests.zig");
    _ = @import("arrange.zig");
    _ = @import("shortcuts.zig");
    _ = @import("style.zig");
    _ = @import("wallpaper.zig");
    _ = @import("face.zig");
    _ = @import("choices.zig");
    _ = @import("places.zig");
    _ = @import("file.zig");
    _ = @import("wishes.zig");
    _ = @import("trim.zig");
    _ = @import("scene.zig");
    _ = @import("act.zig");
    _ = @import("keyboard.zig");
    _ = @import("tests.zig");
    _ = @import("card_tests.zig");
    _ = @import("input_tests.zig");
    _ = @import("window_tests.zig");
    _ = @import("scene_tests.zig");
    _ = @import("layer_tests.zig");
    _ = @import("frost_tests.zig");
    _ = @import("pair_tests.zig");
    _ = @import("choice_tests.zig");
    _ = @import("x11.zig");
    _ = @import("x11_wm.zig");
    _ = @import("x11_share.zig");
    _ = @import("x11_host.zig");
    _ = @import("x11_tests.zig");
    _ = @import("last_test.zig");
}
