//! What the window knows: the clock's file, the places' zones, what is open and typed. The pages
//! draw from it and change it; `main.zig` keeps its time and does what it asks for.

const std = @import("std");
const zui = @import("zui");
const state_mod = @import("state.zig");
const alarm_mod = @import("alarm.zig");
const zone_mod = @import("zone.zig");
const cities = @import("cities.zig");
const civil = @import("civil.zig");
const glow = @import("glow.zig");
const Field = zui.Field;

const sys = zui.os.sys;
const Zone = zone_mod.Zone;
const State = state_mod.State;
const Anim = zui.ui.anim.Anim;

pub const Page = enum {
    world,
    alarms,
    timer,
    stopwatch,

    pub fn title(p: Page) []const u8 {
        return switch (p) {
            .world => "World",
            .alarms => "Alarms",
            .timer => "Timer",
            .stopwatch => "Stopwatch",
        };
    }
};

pub const Place = struct { city: cities.City, zone: Zone };

/// How far a page is scrolled, and how far it can be.
pub const Scroll = struct { at: f32 = 0, most: f32 = 0 };

pub const Menu = enum { options, city };

/// The alarm that is open to be changed.
pub const Edit = struct {
    id: u32,
    part: Part = .hour,
    /// The first digit of two.
    typed: ?u8 = null,

    pub const Part = enum { hour, min, half, name };
};

pub const Key = enum { left, right, up, down, tab, back_tab, enter, escape, space, backspace, lap, page_up, page_down, home, end };

/// How many cities the search shows.
pub const most_found = 6;
/// Offered before anything is typed: Sydney, Dubai, Berlin, São Paulo, Singapore, Paris, Nairobi, Seoul, London, New York, Tokyo, Mumbai.
const offered = [_]u32{ 2147714, 292223, 2950159, 3448439, 1880252, 2988507, 184745, 1835848, 2643743, 5128581, 1850147, 1275339 };

/// What the title bar shows of the window's state.
pub const Window = struct { active: bool = true, maximized: bool = false };

pub const App = struct {
    gpa: std.mem.Allocator,
    store: state_mod.Store,
    /// This PC's time zone, and where the sun is looked at from.
    home: Zone = .utc,
    home_seen: sys.Version = .unknown,
    home_at: [2]f32 = .{ 40, 0 },
    places: std.ArrayList(Place) = .empty,
    /// The time of this frame, in milliseconds since 1970.
    wall: i64 = 0,
    /// How the desktop looks. `ours`: it is RyOS, and how all looks is chosen in its Settings.
    desk: zui.dbus.look.Look = .{},
    ours: bool = false,
    desk_twelve: bool = false,
    /// Alarms ring with the window closed, and may wake the PC.
    rings_closed: bool = true,
    can_wake: bool = true,

    page: Page = .world,
    scrolls: std.EnumArray(Page, Scroll) = .initFill(.{}),
    /// The page goes to its end, once it is known where that is.
    to_end: bool = false,
    /// World: so many minutes from now are looked at.
    shift: i32 = 0,
    menu: ?Menu = null,
    /// Where it opens.
    menu_at: [2]f32 = .{ 0, 0 },
    query: Field = .{},
    found: [most_found]cities.City = undefined,
    found_n: usize = 0,
    pick: usize = 0,
    edit: ?Edit = null,
    name: Field = .{},
    /// The switches on their way: the wake switch is 0, an alarm's is its number.
    switches: [state_mod.max_alarms + 1]struct { id: u32, anim: Anim } = undefined,
    switches_n: usize = 0,

    painter: glow.Painter,
    /// What it has painted.
    painted: u64 = 0,
    paints: usize = 0,

    /// For `main.zig` to do.
    move_asked: bool = false,
    button_asked: ?zui.ui.window_buttons.Button = null,
    window: Window = .{},
    /// What rings has changed.
    rings_changed: bool = false,
    try_asked: bool = false,

    bg: zui.draw.Color = .black,

    pub fn init(gpa: std.mem.Allocator, folder: ?sys.Path) App {
        var app: App = .{ .gpa = gpa, .store = .init(gpa, folder), .painter = .{ .gpa = gpa } };
        app.sync();
        return app;
    }
    pub fn deinit(app: *App) void {
        for (app.places.items) |*p| p.zone.deinit(app.gpa);
        app.places.deinit(app.gpa);
        app.home.deinit(app.gpa);
        app.query.deinit(app.gpa);
        app.name.deinit(app.gpa);
        app.painter.deinit();
        app.store.deinit();
    }

    pub fn state(app: *const App) *const State {
        return &app.store.state;
    }
    pub fn now(app: *const App) i64 {
        return @divFloor(app.wall, 1000);
    }
    pub fn isDark(app: *const App) bool {
        return if (app.ours) app.desk.dark else app.state().dark orelse app.desk.dark;
    }
    /// What it is coloured with.
    pub fn tint(app: *const App) @import("look.zig").Tint {
        return .of(app.state().warm, if (app.desk.colors) |c| .from(c) else null, app.isDark());
    }
    pub fn twelve(app: *const App) bool {
        return app.state().twelve orelse app.desk_twelve;
    }

    /// Before a change to the file; `end` writes it. `rings`: something may ring at another time now.
    pub fn begin(app: *App) *State {
        return app.store.begin();
    }
    pub fn end(app: *App, rings: bool) void {
        app.store.commit();
        app.sync();
        if (rings) app.rings_changed = true;
    }

    /// The other program wrote the file. True if there is something new.
    pub fn heard(app: *App) bool {
        if (!app.store.heard()) return false;
        app.sync();
        return true;
    }

    /// Makes `places` the cities of the file, and forgets an edit whose alarm is gone.
    pub fn sync(app: *App) void {
        const want = app.store.state.cities.all();
        var same = want.len == app.places.items.len;
        if (same) for (want, app.places.items) |id, p| {
            if (p.city.id != id) same = false;
        };
        if (!same) {
            var old = app.places;
            app.places = .empty;
            for (want) |id| {
                const had = for (old.items, 0..) |p, i| {
                    if (p.city.id == id) break i;
                } else null;
                if (had) |i| {
                    const p = old.orderedRemove(i);
                    app.places.append(app.gpa, p) catch {
                        var zone = p.zone;
                        zone.deinit(app.gpa);
                    };
                    continue;
                }
                // Not on the list, or without a zone file: left out.
                const city = cities.byId(id) orelse continue;
                var zone = Zone.named(app.gpa, city.zone) catch continue;
                app.places.append(app.gpa, .{ .city = city, .zone = zone }) catch zone.deinit(app.gpa);
            }
            for (old.items) |*p| p.zone.deinit(app.gpa);
            old.deinit(app.gpa);
        }
        if (app.edit) |e| if (app.store.state.alarm(e.id) == null) {
            app.edit = null;
        };
    }

    /// Reads this PC's zone again if it is another one now. True if it is.
    pub fn findHome(app: *App) bool {
        const seen = sys.versionAt(zone_mod.home_path);
        if (seen.same(app.home_seen)) return false;
        var zone = Zone.at(app.gpa, zone_mod.home_path) catch Zone.utc;
        app.home_seen = seen;
        app.home.deinit(app.gpa);
        app.home = zone;
        // Where it is: the biggest city with this time, or as far east as the clocks say.
        app.home_at = .{ 40, @as(f32, @floatFromInt(zone.offsetAt(app.now()))) / 240 };
        var b: [512]u8 = undefined;
        const n = std.os.linux.readlink(zone_mod.home_path, &b, b.len);
        if (sys.check(n)) |len| {
            const path = b[0..len];
            const word = "zoneinfo/";
            if (std.mem.find(u8, path, word)) |i| if (cities.ofZone(path[i + word.len ..])) |c| {
                app.home_at = .{ c.lat, c.lon };
            };
        } else |_| {}
        return true;
    }

    // ── what the person does ────────────────────────────────────────────────────────────────

    pub fn goTo(app: *App, p: Page) void {
        app.to_end = false;
        app.page = p;
        app.menu = null;
        app.closeEdit();
    }

    pub fn slide(app: *App, min: i32) void {
        // To times that are easy to read: whole five minutes.
        const here = @divFloor(app.home.local(app.now()), 60);
        const to = @divFloor(here + min + 2, 5) * 5;
        const by: i32 = @intCast(std.math.clamp(to - here, -720, 720));
        app.shift = if (@abs(min) < 6) 0 else by;
    }

    pub fn openCity(app: *App) void {
        app.menu = .city;
        app.query.set(app.gpa, "", 0);
        app.search();
    }
    /// Finds what is typed, without what is there already.
    pub fn search(app: *App) void {
        app.pick = 0;
        app.found_n = 0;
        const q: zui.find.Question = .init(app.query.text());
        var buf: [most_found + state_mod.max_cities]cities.City = undefined;
        var n: usize = 0;
        if (q.empty()) {
            for (offered) |id| if (cities.byId(id)) |c| {
                buf[n] = c;
                n += 1;
            };
        } else n = cities.find(&q, &buf);
        for (buf[0..n]) |c| {
            if (app.found_n == most_found) break;
            if (std.mem.findScalar(u32, app.state().cities.all(), c.id) != null) continue;
            app.found[app.found_n] = c;
            app.found_n += 1;
        }
    }
    pub fn addCity(app: *App, i: usize) void {
        if (i >= app.found_n) return;
        const id = app.found[i].id;
        const s = app.begin();
        if (std.mem.findScalar(u32, s.cities.all(), id) == null) _ = s.cities.add(id);
        app.end(false);
        app.menu = null;
    }
    pub fn removeCity(app: *App, id: u32) void {
        const s = app.begin();
        if (std.mem.findScalar(u32, s.cities.all(), id)) |i| s.cities.remove(i);
        app.end(false);
    }

    pub fn newAlarm(app: *App) void {
        const s = app.begin();
        var a: alarm_mod.Alarm = .{ .id = s.freeId(), .hour = 8, .min = 0, .name = .from("Alarm") };
        a.renew(&app.home, app.now());
        const room = s.alarms.add(a);
        app.end(true);
        if (room) {
            app.openEdit(a.id);
            // To where it is.
            app.to_end = true;
        }
    }
    pub fn openEdit(app: *App, id: u32) void {
        const a = app.store.state.alarm(id) orelse return;
        app.edit = .{ .id = id };
        app.name.set(app.gpa, a.name.slice(), a.name.len);
        app.name.move(.on, .all, false);
    }
    pub fn closeEdit(app: *App) void {
        const e = app.edit orelse return;
        app.edit = null;
        // One without a name gets one.
        const a = app.store.state.alarm(e.id) orelse return;
        if (std.mem.trim(u8, a.name.slice(), " ").len == 0) {
            const s = app.begin();
            if (s.alarm(e.id)) |x| x.name = .from("Alarm");
            app.end(false);
        }
    }
    pub fn deleteAlarm(app: *App, id: u32) void {
        const s = app.begin();
        for (s.alarms.all(), 0..) |a, i| if (a.id == id) {
            s.alarms.remove(i);
            break;
        };
        app.end(true);
    }
    pub fn switchAlarm(app: *App, id: u32) void {
        const s = app.begin();
        if (s.alarm(id)) |a| {
            a.on = !a.on;
            a.renew(&app.home, app.now());
        }
        app.end(true);
    }
    pub fn turnDay(app: *App, id: u32, day: u3) void {
        const s = app.begin();
        if (s.alarm(id)) |a| {
            a.days ^= @as(u7, 1) << day;
            a.renew(&app.home, app.now());
        }
        app.end(true);
    }
    fn setTime(app: *App, id: u32, hour: u8, min: u8) void {
        const s = app.begin();
        if (s.alarm(id)) |a| {
            a.hour = hour;
            a.min = min;
            // Whoever sets a time wants it to ring.
            a.on = true;
            a.renew(&app.home, app.now());
        }
        app.end(true);
    }
    /// One up or down in the part of the time that is picked.
    pub fn stepTime(app: *App, up: bool) void {
        const e = &(app.edit orelse return);
        const a = (app.store.state.alarm(e.id) orelse return).*;
        e.typed = null;
        switch (e.part) {
            .hour => app.setTime(e.id, (a.hour + @as(u8, if (up) 1 else 23)) % 24, a.min),
            .min => app.setTime(e.id, a.hour, if (up) (a.min + 1) % 60 else (a.min + 59) % 60),
            .half => app.setTime(e.id, (a.hour + 12) % 24, a.min),
            .name => {},
        }
    }
    fn nextPart(app: *App, back: bool) void {
        const e = &app.edit.?;
        e.typed = null;
        const n: u8 = 4;
        while (true) {
            e.part = @fromBackingInt(@intCast((@backingInt(e.part) + if (back) n - 1 else 1) % n));
            if (e.part != .half or app.twelve()) break;
        }
        if (e.part == .name) app.name.pickAll();
    }

    /// Something typed. True if it was for this.
    pub fn type_(app: *App, words: []const u8) bool {
        const e = &(app.edit orelse return false);
        if (e.part == .name or words.len != 1) return false;
        const a = (app.store.state.alarm(e.id) orelse return false).*;
        const c = std.ascii.toLower(words[0]);
        if (c == ':' or c == '.') {
            e.part = .min;
            e.typed = null;
            return true;
        }
        if (app.twelve() and (c == 'a' or c == 'p')) {
            app.setTime(e.id, a.hour % 12 + @as(u8, if (c == 'p') 12 else 0), a.min);
            e.part = .half;
            e.typed = null;
            return true;
        }
        if (!std.ascii.isDigit(c)) return false;
        const d = c - '0';
        switch (e.part) {
            .hour => {
                const twelve_ = app.twelve();
                const v = if (e.typed) |t| t * 10 + d else d;
                const good = if (twelve_) v <= 12 else v <= 23;
                // "0" on a clock of twelve hours is only a beginning.
                if (good) app.setTime(e.id, if (twelve_) v % 12 + @as(u8, if (a.hour >= 12) 12 else 0) else v, a.min);
                const more = e.typed == null and (if (twelve_) d <= 1 else d <= 2);
                e.typed = if (more) d else null;
                if (!more) e.part = .min;
            },
            .min => {
                if (e.typed) |t| {
                    app.setTime(e.id, a.hour, t * 10 + d);
                    e.typed = null;
                    if (app.twelve()) e.part = .half;
                } else {
                    app.setTime(e.id, a.hour, d);
                    if (d <= 5) e.typed = d else if (app.twelve()) e.part = .half;
                }
            },
            .half, .name => {},
        }
        return true;
    }
    /// The name's field was typed in.
    pub fn nameTyped(app: *App) void {
        const e = app.edit orelse return;
        const s = app.begin();
        if (s.alarm(e.id)) |a| a.name = .from(app.name.text());
        app.end(false);
    }
    /// The field that takes what is typed, if any.
    pub fn field(app: *App) ?*Field {
        if (app.menu) |m| return if (m == .city) &app.query else null;
        if (app.edit) |e| if (e.part == .name) return &app.name;
        return null;
    }
    pub fn fieldTyped(app: *App) void {
        if (app.menu != null) app.search() else app.nameTyped();
    }
    /// A key for that field. What it changes counts at once.
    pub fn fieldKey(app: *App, f: *Field, k: *const zui.input.KeyEvent) void {
        const was = f.changes;
        if (zui.runner.fieldKey(f, app.gpa, k) and f.changes != was) app.fieldTyped();
    }

    pub fn startTimer(app: *App) void {
        const t = &app.begin().timer;
        if (t.end != 0) t.pause(app.wall) else t.start(app.wall);
        app.end(true);
    }
    pub fn setTimer(app: *App, ms: i64) void {
        app.begin().timer.set(ms);
        app.end(true);
    }
    pub fn resetTimer(app: *App) void {
        app.begin().timer.reset();
        app.end(true);
    }
    /// A minute more or less: of its length, or of what is left once it has been started.
    pub fn stepTimer(app: *App, up: bool) void {
        const by: i64 = if (up) 60_000 else -60_000;
        const t = &app.begin().timer;
        const going = t.end != 0;
        if (!going and t.left == t.span) {
            t.set(@max(60_000, t.all + by));
        } else {
            const left = std.math.clamp(t.leftAt(app.wall) + by, 1000, state_mod.Timer.most);
            t.span = @max(t.span, left);
            t.left = left;
            if (going) t.end = app.wall + left;
        }
        app.end(going);
    }

    pub fn startWatch(app: *App) void {
        const w = &app.begin().watch;
        if (w.since != 0) w.stop(app.wall) else w.start(app.wall);
        app.end(false);
    }
    /// "Lap" while it runs, "Reset" when it stands.
    pub fn lap(app: *App) void {
        const w = &app.begin().watch;
        if (w.since != 0) w.lap(app.wall) else w.reset();
        app.end(false);
    }

    pub fn setWake(app: *App, on: bool) void {
        app.begin().wake = on;
        app.end(true);
    }

    pub fn wheel(app: *App, dy: f32) bool {
        if (app.menu != null) return false;
        const s = app.scrolls.getPtr(app.page);
        const to = std.math.clamp(s.at + dy, 0, s.most);
        if (to == s.at) return false;
        s.at = to;
        return true;
    }

    /// A key that isn't typed text. True if it did something.
    pub fn key(app: *App, k: Key) bool {
        if (app.menu) |m| {
            switch (k) {
                .escape => app.menu = null,
                .up => app.pick -|= 1,
                .down => app.pick = @min(app.pick + 1, app.found_n -| 1),
                .enter => if (m == .city) app.addCity(app.pick),
                else => return false,
            }
            return true;
        }
        if (app.edit != null) {
            switch (k) {
                .escape, .enter => app.closeEdit(),
                .up => app.stepTime(true),
                .down => app.stepTime(false),
                .tab, .right => app.nextPart(false),
                .back_tab, .left => app.nextPart(true),
                else => return false,
            }
            return true;
        }
        const tall = app.scrolls.get(app.page).most;
        switch (k) {
            .page_up => return app.wheel(-300),
            .page_down => return app.wheel(300),
            .home => return app.wheel(-tall),
            .end => return app.wheel(tall),
            .tab, .back_tab => {
                const n: u8 = @backingInt(app.page);
                app.goTo(@fromBackingInt(@intCast(if (k == .tab) (n + 1) % 4 else (n + 3) % 4)));
                return true;
            },
            else => {},
        }
        switch (app.page) {
            .world => switch (k) {
                .left => app.shift = @max(-720, app.shift - 15),
                .right => app.shift = @min(720, app.shift + 15),
                .escape => app.shift = 0,
                else => return false,
            },
            .alarms => return false,
            .timer => switch (k) {
                .space, .enter => app.startTimer(),
                .up, .right => app.stepTimer(true),
                .down, .left => app.stepTimer(false),
                .backspace => app.resetTimer(),
                else => return false,
            },
            .stopwatch => switch (k) {
                .space, .enter => app.startWatch(),
                .lap => if (app.state().watch.since != 0) app.lap(),
                .backspace => if (app.state().watch.since == 0) app.lap(),
                else => return false,
            },
        }
        return true;
    }

    /// Where the knob of a switch is, 0 to 1, on its way when it was just pressed.
    pub fn knob(app: *App, ui: *zui.Ui, id: u32, on: bool) f32 {
        const to: f32 = if (on) 1 else 0;
        const s = for (app.switches[0..app.switches_n]) |*s| {
            if (s.id == id) break s;
        } else {
            if (app.switches_n == app.switches.len) app.switches_n = 0;
            const s = &app.switches[app.switches_n];
            app.switches_n += 1;
            s.* = .{ .id = id, .anim = .at(to) };
            return to;
        };
        s.anim.set(to, ui.eventTime(), if (ui.motion) 160 * std.time.ns_per_ms else 0);
        if (s.anim.moving(ui.time())) ui.request(.frame);
        return s.anim.value(ui.time());
    }

    /// When something is due next, in milliseconds, or null.
    pub fn nextAt(app: *const App) ?i64 {
        const alarm: ?i64 = if (app.next()) |n| n.at * 1000 else null;
        const timer = app.state().timer.end;
        if (timer <= app.wall) return alarm;
        return @min(timer, alarm orelse timer);
    }
    /// Something should ring now, or was missed and nobody knows yet.
    pub fn anyDue(app: *const App) bool {
        if (app.state().timer.due(app.wall)) return true;
        for (app.state().alarms.all()) |*a| if (a.due(&app.home, app.now()) != null) return true;
        return false;
    }

    /// What rings next: the alarm, and when.
    pub fn next(app: *const App) ?struct { alarm: *const alarm_mod.Alarm, at: i64 } {
        var best: ?*const alarm_mod.Alarm = null;
        var at: i64 = std.math.maxInt(i64);
        for (app.state().alarms.all()) |*a| if (a.next(&app.home, app.now())) |t| if (t < at) {
            at = t;
            best = a;
        };
        return if (best) |b| .{ .alarm = b, .at = at } else null;
    }
};

test "typing a time, with twelve hours and with twenty-four" {
    const t = std.testing;
    var app: App = .init(t.allocator, null);
    defer app.deinit();
    app.wall = 1_800_000_000_000;
    app.desk_twelve = true;
    app.newAlarm();
    const at = struct {
        fn f(a: *App) [2]u8 {
            const x = a.state().alarms.all()[0];
            return .{ x.hour, x.min };
        }
        fn type_(a: *App, s: []const u8) void {
            for (0..s.len) |i| _ = a.type_(s[i..][0..1]);
        }
    };
    at.type_(&app, "730p");
    try t.expectEqual([2]u8{ 19, 30 }, at.f(&app));
    try t.expectEqual(Edit.Part.half, app.edit.?.part);
    app.edit.?.part = .hour;
    at.type_(&app, "1245a");
    try t.expectEqual([2]u8{ 0, 45 }, at.f(&app));
    app.edit.?.part = .hour;
    at.type_(&app, "10:07");
    try t.expectEqual([2]u8{ 10, 7 }, at.f(&app));
    app.edit.?.part = .hour;
    at.type_(&app, "13");
    // There is no 13: the 1 stays.
    try t.expectEqual([2]u8{ 1, 7 }, at.f(&app));
    app.desk_twelve = false;
    app.edit.?.part = .hour;
    at.type_(&app, "2359");
    try t.expectEqual([2]u8{ 23, 59 }, at.f(&app));
    try t.expectEqual(Edit.Part.min, app.edit.?.part);
    app.stepTime(true);
    try t.expectEqual([2]u8{ 23, 0 }, at.f(&app));
    _ = app.key(.tab);
    try t.expectEqual(Edit.Part.name, app.edit.?.part);
    app.name.put(t.allocator, "");
    app.nameTyped();
    _ = app.key(.escape);
    try t.expect(app.edit == null);
    try t.expectEqualStrings("Alarm", app.state().alarms.all()[0].name.slice());
}

test "the slider stops at times easy to read" {
    const t = std.testing;
    var app: App = .init(t.allocator, null);
    defer app.deinit();
    // 08:07 UTC.
    app.wall = (1_800_000_000 + 7 * 60) * 1000;
    app.slide(4);
    try t.expectEqual(@as(i32, 0), app.shift);
    app.slide(61);
    try t.expectEqual(@as(i32, 63), app.shift);
    app.slide(-61);
    try t.expectEqual(@as(i32, -62), app.shift);
    app.slide(5000);
    try t.expectEqual(@as(i32, 720), app.shift);
}
