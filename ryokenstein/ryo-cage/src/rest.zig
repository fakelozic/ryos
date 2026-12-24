//! When nobody is there: the picture gets dark, the monitor goes off, and later the computer sleeps. And what
//! happens around sleep, whoever asked for it.
//!
//! This is only the thinking. Turning the monitor off is `real.zig`'s work, and logind puts the computer to sleep
//! (`seat.zig`). A film that plays keeps all of it away (`zwp_idle_inhibit_manager_v1`, or the panel for apps that
//! say it over D-Bus). Apps can ask to hear when nobody is there (`ext_idle_notifier_v1`): chats show it.

const std = @import("std");
const more = @import("more");
const Allocator = std.mem.Allocator;
const Server = @import("server.zig").Server;
const Surface = @import("surface.zig").Surface;
const Client = @import("client.zig").Client;
const Request = @import("wire.zig").Request;
const op = @import("wire.zig").op;
const Plate = @import("objects.zig").Plate;
const paint = @import("paint.zig");
const Rect = @import("region.zig").Rect;
const Choices = @import("choices.zig").Choices;

const second = std.time.ms_per_s;
/// The picture gets dark for so long before the monitor goes off: time enough to say "I'm here".
pub const dimming = 5 * second;
/// logind may have said no because something important runs. Then it is asked again.
const ask_again = 60 * second;
/// The power button that woke the computer up may be heard only now. It must not send it to sleep again.
const deaf = 2 * second;
/// So far, in units, and within so long the mouse has to go to wake the screen: a table that shakes isn't a person.
const nudge = 12;
const nudge_within = 400;

/// What apps keep from happening.
pub const Kept = packed struct(u32) {
    /// The monitor stays on, and with it the computer.
    screen: bool = false,
    /// Only the computer: music plays.
    computer: bool = false,
    _: u30 = 0,
};

/// `ext_idle_notification_v1`.
pub const Watch = struct {
    client: *Client,
    id: u32,
    after: u32,
    /// It asked only for keys and mouse: a film doesn't count.
    hands: bool,
    /// How long nobody was there when it began: it counts from then on.
    from: u64,
    told: bool = false,
};

/// `zwp_idle_inhibitor_v1`. It counts while its window is in sight.
pub const Keeper = struct { client: *Client, id: u32, surface: ?*Surface };

pub const Rest = struct {
    wants: Choices.Rest = .{},
    /// What apps say through the panel.
    kept: Kept = .{},
    state: enum { awake, dimming, dark } = .awake,
    /// The computer is about to sleep, or does.
    asleep: bool = false,
    /// Another text screen is shown: the person is busy there, and nothing here may put the computer to sleep.
    elsewhere: bool = false,
    /// Milliseconds since the person did something, and since then or since something kept the screen on. The last
    /// is the same for the computer.
    still: u64 = 0,
    quiet: u64 = 0,
    calm: u64 = 0,
    seen: ?u32 = null,
    /// logind is to put the computer to sleep now. `main` does it and takes this back.
    sleep: bool = false,
    /// The same for shutting it down.
    off: bool = false,
    /// `calm` when logind was asked last.
    asked: ?u64 = null,
    woke: ?u32 = null,
    /// The way of the mouse while it is dark.
    pushed: struct { since: u32 = 0, way: f64 = 0 } = .{},
    watches: std.ArrayList(Watch) = .empty,
    keepers: std.ArrayList(Keeper) = .empty,
    plate: ?Plate = null,
    plate_is: u64 = 0,
    plate_key: u64 = 0,

    pub fn deinit(r: *Rest, gpa: Allocator) void {
        std.debug.assert(r.watches.items.len == 0 and r.keepers.items.len == 0);
        r.watches.deinit(gpa);
        r.keepers.deinit(gpa);
        if (r.plate) |*x| x.deinit(gpa);
    }

    /// Nothing is drawn: nobody could see it.
    pub fn dark(r: *const Rest) bool {
        return r.state == .dark;
    }

    // ── someone is there ─────────────────────────────────────────────────────────────────────

    /// The mouse went `by` so far, in units. False: it means nothing.
    pub fn moved(r: *Rest, v: *Server, by: [2]f64) bool {
        if (r.asleep) return false;
        if (r.state == .dark) {
            const p = &r.pushed;
            if (v.time -% p.since > nudge_within) p.* = .{ .since = v.time };
            p.way += @abs(by[0]) + @abs(by[1]);
            if (p.way < nudge) return false;
        }
        r.stir(v);
        return true;
    }

    /// A key or button went down, or the wheel turned. True: only the screen hears of it. What was pressed in the
    /// dark must not do anything.
    pub fn eats(r: *Rest, v: *Server) bool {
        if (r.asleep) return true;
        const was = r.state == .dark;
        r.stir(v);
        return was;
    }

    /// The person did something, or is to be thought of as there.
    pub fn stir(r: *Rest, v: *Server) void {
        r.seen = v.time;
        r.still = 0;
        r.quiet = 0;
        r.calm = 0;
        r.asked = null;
        r.pushed = .{};
        r.wake(v);
    }
    fn wake(r: *Rest, v: *Server) void {
        if (r.state == .awake) return;
        r.state = .awake;
        v.changed();
    }
    fn tell(_: *Rest, w: *Watch, on: bool) void {
        if (w.told == on) return;
        w.told = on;
        w.client.conn.send(more.ext_idle_notification_v1, w.id, if (on) .{ .idled = .{} } else .{ .resumed = .{} });
    }

    // ── nobody is there ──────────────────────────────────────────────────────────────────────

    /// What keeps it awake now: the panel's word, and apps whose windows are in sight.
    fn keeps(r: *const Rest, v: *const Server) Kept {
        var k = r.kept;
        // On a locked screen no film is seen.
        if (!k.screen and !v.lock.on) k.screen = for (r.keepers.items) |x| {
            const w = (x.surface orelse continue).topWindow() orelse continue;
            if (v.visible(w)) break true;
        } else false;
        k.computer = k.computer or k.screen;
        return k;
    }

    /// Once each turn.
    pub fn work(r: *Rest, v: *Server) void {
        const more_time: u64 = if (r.seen) |at| v.time -% at else 0;
        r.seen = v.time;
        if (r.elsewhere) return;
        const k = r.keeps(v);
        r.still += more_time;
        r.quiet = if (k.screen) 0 else r.quiet + more_time;
        r.calm = if (k.computer) 0 else r.calm + more_time;
        for (r.watches.items) |*w| {
            const now = if (w.hands) r.still else r.quiet;
            // Something keeps the screen on: from the start again.
            if (now < w.from) w.from = 0;
            r.tell(w, now - w.from >= w.after);
        }
        if (r.asleep) return;
        const after = @as(u64, r.wants.dark) * 60 * second;
        if (after == 0 or r.quiet < after) {
            // A film began by itself.
            if (r.state != .awake) r.wake(v);
        } else if (r.quiet - after >= dimming) {
            r.state = .dark;
            if (v.lock.wants.dark) |n| if (r.quiet - after - dimming >= @as(u64, n) * 60 * second) {
                _ = v.lock.want(v);
            };
        } else {
            if (r.state == .awake) v.changed();
            r.state = .dimming;
        }
        const late = @as(u64, r.wants.sleep) * 60 * second;
        if (late == 0 or r.calm < late) return;
        if (r.asked) |at| if (r.calm - at < ask_again) return;
        r.asked = r.calm;
        r.sleep = true;
    }

    /// In so many milliseconds something changes by itself.
    pub fn due(r: *const Rest, v: *const Server) ?u32 {
        if (r.elsewhere) return null;
        const k = r.keeps(v);
        const none = std.math.maxInt(u64);
        var least: u64 = none;
        for (r.watches.items) |w| if (!w.told and (w.hands or !k.screen)) {
            const now = if (w.hands) r.still else r.quiet;
            least = @min(least, w.from + w.after -| now);
        };
        if (!r.asleep) {
            const after = @as(u64, r.wants.dark) * 60 * second;
            if (after > 0 and !k.screen) switch (r.state) {
                .awake => least = @min(least, after -| r.quiet),
                .dimming => least = @min(least, after + dimming -| r.quiet),
                .dark => if (!v.lock.on and v.lock.own_program) if (v.lock.wants.dark) |n| {
                    least = @min(least, after + dimming + @as(u64, n) * 60 * second -| r.quiet);
                },
            };
            const late = @as(u64, r.wants.sleep) * 60 * second;
            if (late > 0 and !k.computer) least = @min(least, (if (r.asked) |at| at + ask_again else late) -| r.calm);
        }
        return if (least == none) null else @intCast(@min(least, 1 << 30));
    }

    // ── sleep ────────────────────────────────────────────────────────────────────────────────

    /// The button on the computer, or the key for sleep.
    pub fn button(r: *Rest, v: *Server, which: enum { power, sleep }) void {
        if (r.woke) |at| if (v.time -% at < deaf) return;
        if (which == .sleep) {
            r.sleep = true;
        } else switch (r.wants.button) {
            .sleep => r.sleep = true,
            .off => r.off = true,
            .nothing => {},
        }
    }

    /// The computer goes to sleep in a moment. Nothing is drawn from now on.
    pub fn sleeps(r: *Rest, v: *Server) void {
        if (r.asleep) return;
        v.focus.letGo(v, v.time);
        v.capture.end(v);
        r.asleep = true;
        r.sleep = false;
        r.state = .dark;
        if (v.lock.wants.sleep) _ = v.lock.want(v);
        // One that began a moment ago isn't on the screen yet, and may not wait for that until the morning.
        v.lock.work(v);
    }
    /// It is awake again, or never slept.
    pub fn wakes(r: *Rest, v: *Server) void {
        if (!r.asleep) return;
        r.asleep = false;
        r.woke = v.time;
        r.stir(v);
        if (v.shell) |*s| s.woke();
    }

    // ── what is seen ─────────────────────────────────────────────────────────────────────────

    /// It gets dark, over all else.
    pub fn collect(r: *Rest, v: *Server, list: *paint.List) !void {
        if (r.state != .dimming) return;
        const s = &v.scene;
        if (r.plate == null or r.plate_is != s.version) {
            try s.pen.dot(&r.plate, 0);
            r.plate_is = s.version;
        }
        if (r.plate_key == 0) r.plate_key = v.nextKey();
        const after = @as(u64, r.wants.dark) * 60 * second;
        const part = std.math.clamp(@as(f32, @floatFromInt(r.quiet -| after)) / dimming, 0, 1);
        try list.addPlate(&r.plate.?, .{ .key = r.plate_key, .rect = .of(0, 0, @intCast(v.screen.width), @intCast(v.screen.height)), .opacity = part * part * (3 - 2 * part) });
        s.moving = true;
    }

    // ── apps ─────────────────────────────────────────────────────────────────────────────────

    pub fn onNotifier(c: *Client, q: *Request) Allocator.Error!void {
        const I = more.ext_idle_notifier_v1;
        const hands = q.opcode == op(I, "get_input_idle_notification");
        if (!hands and q.opcode != op(I, "get_idle_notification")) return;
        const r = &c.server.rest;
        const w: Watch = .{ .client = c, .id = q.newId(0), .after = q.uint(1), .hands = hands, .from = if (hands) r.still else r.quiet };
        try r.watches.append(c.server.gpa, w);
    }
    pub fn onWatch(c: *Client, q: *Request) Allocator.Error!void {
        // `destroy` is all there is.
        c.server.rest.forget(c, q.id);
    }
    pub fn onInhibitManager(c: *Client, q: *Request) Allocator.Error!void {
        if (q.opcode != op(more.zwp_idle_inhibit_manager_v1, "create_inhibitor")) return;
        const s = c.surfaceOf(q.object(1)) orelse return;
        try c.server.rest.keepers.append(c.server.gpa, .{ .client = c, .id = q.newId(0), .surface = s });
    }
    pub fn onInhibitor(c: *Client, q: *Request) Allocator.Error!void {
        c.server.rest.forget(c, q.id);
    }
    /// `id`: null for all of this app.
    pub fn forget(r: *Rest, c: *Client, id: ?u32) void {
        inline for (.{ &r.watches, &r.keepers }) |list| {
            var i = list.items.len;
            while (i > 0) {
                i -= 1;
                const w = list.items[i];
                if (w.client == c and (id == null or id.? == w.id)) _ = list.swapRemove(i);
            }
        }
    }
    pub fn gone(r: *Rest, s: *Surface) void {
        for (r.keepers.items) |*x| if (x.surface == s) {
            x.surface = null;
        };
    }
};
