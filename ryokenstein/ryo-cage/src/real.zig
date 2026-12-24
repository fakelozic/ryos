//! The real screen, with its keys and mouse: a monitor, the permission to use it, and what to do
//! when another text screen is shown for a while.

const std = @import("std");
const zui = @import("zui");
const sys = zui.os.sys;
const linux = std.os.linux;
const Allocator = std.mem.Allocator;
const drm = @import("drm.zig");
const monitor_mod = @import("monitor.zig");
const Monitor = monitor_mod.Monitor;
const Seat = @import("seat.zig").Seat;
const Device = @import("seat.zig").Device;
const input_mod = @import("input.zig");
const Input = input_mod.Input;
const Server = @import("server.zig").Server;
const Card = @import("card.zig").Card;
const screen_mod = @import("screen.zig");

pub const Options = struct {
    wish: monitor_mod.Wish = .{},
    /// Opens the devices without asking logind. Only root can.
    direct: bool = false,
    /// "/dev/dri/card1", or null for the first card with a monitor.
    card: ?[*:0]const u8 = null,
};

/// Who draws. `.either`: the card if it can.
pub const Drawing = enum { either, card, processor };

/// After this long without a word from the card, the picture is lost.
const patience = std.time.ns_per_s;
/// So many lost pictures in a row, and we give the screen back.
const most_lost = 3;
/// Cards and monitors need a while after the computer slept. Until then a "no" means "not yet".
const recovery = 20 * std.time.ns_per_s;
/// A picture that wasn't taken is offered again so soon; and so soon while they recover.
const soon: u64 = std.time.ns_per_ms;
const later: u64 = 200 * std.time.ns_per_ms;

pub const Real = struct {
    gpa: Allocator,
    seat: Seat,
    card: Device,
    monitor: Monitor,
    input: Input,
    /// Draws, if there is one.
    graphics: ?Card = null,
    /// Which `Focus.cursor_version` the monitor has.
    cursor_version: ?u64 = null,
    /// Another text screen is shown.
    away: bool = false,
    quit: bool = false,
    /// The painter has a picture that the card hasn't taken yet.
    waiting: bool = false,
    /// When it was first offered, and when the last one was taken.
    asked: u64 = 0,
    handed: u64 = 0,
    /// The last one came with everything set up from the start.
    took_over: bool = false,
    /// Pictures in a row that the card never spoke of.
    lost: usize = 0,
    /// The monitor is off because nobody looks.
    resting: bool = false,
    /// What logind was told last.
    told_locked: bool = false,
    /// The computer slept: until then the card may need more time.
    recovers: u64 = 0,
    /// When to offer the waiting picture again, or to try `renew` again.
    again: u64 = 0,
    /// The computer slept, and the pictures for the screen are still those of before. Nothing is drawn into them.
    old: bool = false,

    /// Says itself why it failed (`Told`).
    pub fn init(real: *Real, gpa: Allocator, env: sys.Environ, o: Options, drawing: Drawing) !void {
        real.* = .{ .gpa = gpa, .seat = .direct, .card = undefined, .monitor = undefined, .input = undefined };
        if (!o.direct) real.seat.init(env) catch |err| {
            say("{s}", .{switch (err) {
                error.Taken => "another desktop has this screen. Press Ctrl+Alt+F3, log in there, and start it again",
                error.NoLogin => "this isn't a login on this computer's own screen. Press Ctrl+Alt+F3 and log in there",
                error.NotAllowed => "the login service said no",
                error.Failed => "the login service gave a strange answer",
            }});
            return error.Told;
        };
        errdefer real.seat.deinit();
        try real.openCard(o);
        errdefer sys.close(real.card.fd);
        errdefer if (real.graphics) |*card| card.deinit();
        errdefer real.monitor.deinit();
        try real.pickDrawing(drawing);
        real.input.init(&real.seat) catch {
            say("the keyboard and mouse can't be opened", .{});
            return error.Told;
        };
        errdefer real.input.deinit();
        const m = &real.monitor;
        say("{s} on {s}: {d}x{d} at {d}.{d:0>3} Hz, cursor {s}, {d} keyboards and mice", .{
            m.name(),                                                      m.driver(),       m.mode.hdisplay, m.mode.vdisplay, m.mode.mhz() / 1000, m.mode.mhz() % 1000,
            if (m.layer != null) "on its own layer" else "in the picture", real.input.count,
        });
        // Without a keyboard nobody could leave.
        if (!real.input.hasKeyboard() and !o.direct) {
            say("there is no keyboard", .{});
            return error.Told;
        }
    }

    fn pickDrawing(real: *Real, drawing: Drawing) !void {
        const m = &real.monitor;
        if (drawing != .processor) {
            if (real.tryCard(drawing == .card)) return else |err| {
                if (err != error.Pretend) say("the graphics card can't draw for us ({s})", .{@errorName(err)});
                if (drawing == .card) return error.Told;
            }
        }
        m.useProcessor() catch |err| {
            say("the screen takes no pictures ({s})", .{@errorName(err)});
            return error.Told;
        };
        say("the processor draws", .{});
    }

    fn tryCard(real: *Real, forced: bool) !void {
        const m = &real.monitor;
        real.graphics = @as(Card, undefined);
        const card = &real.graphics.?;
        card.init(real.gpa, .{ .fd = real.card.fd, .driver = m.driver() }) catch |err| {
            real.graphics = null;
            return err;
        };
        errdefer {
            card.deinit();
            real.graphics = null;
        }
        // Our own drawing is faster than a driver that only acts like a card.
        if (card.pretend and !forced) return error.Pretend;
        try m.useCard(card);
        card.draws_cursor = m.inPicture();
        say("{s} draws, {d} kinds of pictures from apps, {s}", .{ card.name(), card.formats.items.len, if (card.timelines) "with timelines" else "without timelines" });
    }

    fn openCard(real: *Real, o: Options) !void {
        var why: ?anyerror = null;
        for (0..16) |n| {
            var buf: [32]u8 = undefined;
            const path = o.card orelse (std.fmt.bufPrintSentinel(&buf, "/dev/dri/card{d}", .{n}, 0) catch unreachable).ptr;
            if (real.seat.open(path)) |device| {
                if (Monitor.init(real.gpa, device.fd, o.wish)) |m| {
                    real.card = device;
                    real.monitor = m;
                    return;
                } else |err| {
                    // A card with no monitor says less than one that failed.
                    if (why == null or why.? == error.NoMonitor) why = err;
                    real.seat.release(device);
                }
            } else |_| {}
            if (o.card != null) break;
        }
        say("{s}", .{if (why) |err| switch (err) {
            error.NoMonitor => "no monitor found",
            error.NoMode => "the monitor can't do that size",
            error.NoAtomic => "the graphics driver is too old (no atomic mode setting)",
            else => @errorName(err),
        } else "no graphics card can be opened"});
        return error.Told;
    }

    pub fn deinit(real: *Real) void {
        const m = &real.monitor;
        if (m.refusals > 0) say("the card said no {d} times; fence {s}, cursor {s}", .{
            m.refusals, if (m.picture.fence != 0) "used" else "not used", if (m.layer != null) "on its own layer" else "in the picture",
        });
        real.input.deinit();
        real.monitor.deinit();
        if (real.graphics) |*card| card.deinit();
        sys.close(real.card.fd);
        real.seat.deinit();
    }

    // ── the loop's side ──────────────────────────────────────────────────────────────────────

    pub const most_polls = 3;

    /// What to wait for: the card, logind, and the keyboards and mice.
    pub fn polls(real: *const Real, into: *[most_polls]linux.pollfd) []linux.pollfd {
        const in = linux.POLL.IN;
        into[0] = .{ .fd = real.card.fd, .events = in, .revents = 0 };
        into[1] = .{ .fd = real.seat.fd(), .events = in, .revents = 0 };
        into[2] = .{ .fd = real.input.poll(), .events = in, .revents = 0 };
        return into;
    }

    /// Reads what arrived. Answers when a picture was shown, if one was.
    pub fn read(real: *Real, server: *Server, fds: []const linux.pollfd) !?u64 {
        var shown: ?u64 = null;
        if (fds[0].revents != 0) shown = try real.monitor.read();
        if (fds[2].revents != 0) {
            real.input.read(Sink{ .real = real, .server = server });
            real.input.setLights(server.focus.keyboard.lights());
        }
        // Last: opening a device that was plugged in may have brought news too.
        if (fds[1].revents != 0 or real.seat.pending()) try real.news(server);
        if (shown != null) real.lost = 0;
        return if (real.away) null else shown;
    }

    /// What logind says. Also to be called once before the first wait.
    pub fn news(real: *Real, server: *Server) !void {
        while (try real.seat.next()) |event| switch (event) {
            // libinput sees for itself when a keyboard or mouse goes.
            .paused => |d| if (d.major == real.card.major and d.minor == real.card.minor) real.leave(server),
            .back => |d| {
                // Of the card this is the same open one as before.
                sys.close(d.fd);
                if (d.major != real.card.major or d.minor != real.card.minor or !real.away) continue;
                real.away = false;
                real.input.goOn();
                server.rest.elsewhere = false;
                server.rest.stir(server);
                server.changed();
            },
            .sleeps => {
                server.rest.sleeps(server);
                real.follow(server);
                // Now it may.
                real.seat.ready();
            },
            .lock => _ = server.lock.want(server),
            .unlock => server.lock.open(server),
            .woke => {
                real.seat.wait();
                real.recovers = sys.monoNs() + recovery;
                real.lost = 0;
                real.old = true;
                real.again = 0;
                server.rest.wakes(server);
                say("awake again", .{});
            },
        };
    }

    /// After sleep: new pictures, for not every card keeps the old ones. It may need a moment before it can. To be
    /// called before something is drawn; not while `away`, for then the card doesn't listen to us.
    pub fn renew(real: *Real, server: *Server) !void {
        if (!real.old or real.away) return;
        const now = sys.monoNs();
        if (now < real.again) return;
        real.waiting = false;
        const card = if (real.graphics) |*card| card else null;
        if (card) |c| c.quiet();
        real.monitor.renew(card) catch |err| {
            if (now >= real.recovers) return err;
            real.again = now + later;
            return;
        };
        real.old = false;
        real.cursor_version = null;
        server.screen.painter.stale = true;
        server.changed();
    }

    /// Does what `Rest` decided: the monitor off, the computer to sleep. Once each turn.
    pub fn follow(real: *Real, server: *Server) void {
        const r = &server.rest;
        if (server.lock.safe != real.told_locked) {
            real.told_locked = server.lock.safe;
            real.seat.locked(real.told_locked);
        }
        if (r.sleep) {
            r.sleep = false;
            if (!real.seat.sleep()) say("the computer may not sleep now", .{});
        }
        if (r.off) {
            r.off = false;
            if (!real.seat.off()) say("the computer may not shut down now", .{});
        }
        if (!r.dark()) real.resting = false;
        if (!r.dark() or real.resting or real.away) return;
        real.resting = true;
        real.waiting = false;
        // The last picture may still be on its way through the card.
        if (real.graphics) |*card| card.quiet();
        if (!real.monitor.rest()) say("the monitor stays on: the card says no", .{});
        // It was shown or never will be.
        _ = real.monitor.read() catch null;
        _ = server.screen.pace.shown();
    }

    /// Someone else has the screen.
    fn leave(real: *Real, server: *Server) void {
        if (real.away) return;
        real.away = true;
        server.rest.elsewhere = true;
        real.waiting = false;
        real.input.pause();
        server.focus.letGo(server, server.time);
        real.monitor.lost();
        // The picture on its way is gone. Apps don't hear of it: they draw again once we are back.
        _ = server.screen.pace.shown();
    }

    const Sink = struct {
        real: *Real,
        server: *Server,

        pub fn input(sink: Sink, event: input_mod.Event) void {
            const real = sink.real;
            const server = sink.server;
            switch (event) {
                // What comes after us may be open.
                .quit => if (!server.lock.on) {
                    real.quit = true;
                },
                .text_screen => |n| real.seat.switchTo(n),
                .move => |e| server.movePointer(e.time, e.by),
                .place => |e| server.placePointer(e.time, e.at),
                .key => |e| server.focus.key(server, e.time, e.code, e.down),
                .button => |e| server.focus.button(server, e.time, e.code, e.down),
                .scroll => |e| server.scroll(e.time, e.how),
            }
        }
    };

    /// Gives the painter's picture to the card. False: not taken yet, ask again in a moment.
    pub fn present(real: *Real, server: *Server) !bool {
        const now = sys.monoNs();
        if (!real.waiting) real.asked = now else if (now < real.again) return false;
        const m = &real.monitor;
        const ready = m.ready;
        if (real.cursor_version != server.focus.cursor_version) {
            // Without memory for a new picture the old one stays a little longer.
            if (server.cursorImage()) |image| {
                m.setCursor(image);
                real.cursor_version = server.focus.cursor_version;
            } else |_| server.changed();
        }
        real.drawCursor(server);
        m.x = @intFromFloat(server.pointer[0]);
        m.y = @intFromFloat(server.pointer[1]);
        m.present(&server.screen.painter) catch |err| switch (err) {
            error.Busy, error.OutOfMemory, error.Refused => {
                const slept = now < real.recovers;
                if (!slept and (err == error.Refused or now - real.asked > patience)) return error.Refused;
                real.waiting = true;
                real.again = now + if (slept) later else soon;
                return false;
            },
            // Another text screen came up; logind's word is on its way.
            error.NoAccess => {
                if (real.seat.bus == null) return err;
                real.leave(server);
                return false;
            },
            else => return err,
        };
        // It may have refused the layer just now.
        real.drawCursor(server);
        real.waiting = false;
        real.took_over = !ready;
        real.handed = sys.monoNs();
        return true;
    }

    /// The screen as the person wants it, as near as the monitor can. What it is then.
    pub fn show(real: *Real, wish: monitor_mod.Wish, brightness: u8) !screen_mod.Mode {
        const m = &real.monitor;
        const mode = m.modeFor(wish);
        if (!std.meta.eql(mode, m.mode)) {
            real.waiting = false;
            // The last picture may still be on its way through the card.
            if (real.graphics) |*card| card.quiet();
            if (!try m.change(mode, if (real.graphics) |*card| card else null)) say("the monitor didn't take {d}x{d} at {d} Hz", .{ mode.hdisplay, mode.vdisplay, mode.mhz() / 1000 });
        }
        m.setBrightness(brightness);
        return .{ .width = m.mode.hdisplay, .height = m.mode.vdisplay, .mhz = m.mode.mhz() };
    }

    /// The card draws the cursor into the picture if there is no layer for it: from the next one on.
    fn drawCursor(real: *Real, server: *Server) void {
        const card = if (real.graphics) |*card| card else return;
        if (card.draws_cursor == real.monitor.inPicture()) return;
        card.draws_cursor = !card.draws_cursor;
        server.changed();
    }

    /// The card has been silent about a picture for too long.
    pub fn overdue(real: *const Real) u64 {
        return real.handed + patience;
    }

    pub fn forget(real: *Real, server: *Server) !void {
        if (real.handed >= real.recovers) real.lost += 1;
        say("the card never said that a picture was shown ({d})", .{real.lost});
        if (real.lost == most_lost) return error.Gone;
        real.monitor.lost();
        _ = server.screen.pace.shown();
        server.changed();
    }
};

fn say(comptime fmt: []const u8, args: anytype) void {
    std.debug.print("ryo-cage: " ++ fmt ++ "\n", args);
}
