//! What the panel and all that opens from it know, and what happens when something is pressed. The views
//! draw it and change it; `main.zig` lets the news in.

const std = @import("std");
const zui = @import("zui");
const look = @import("look.zig");
const prefs = @import("prefs.zig");
const signs = @import("signs.zig");
const clock = @import("clock.zig");
const apps_mod = @import("apps");
const Desk = @import("desk.zig").Desk;
const Window = @import("desk.zig").Window;
const Icons = @import("pictures").icons.Icons;
const Secret = @import("admin.zig").Secret;
const Memory = @import("memory.zig").Memory;
const Launcher = @import("launcher.zig").Launcher;
const Sound = @import("sound.zig").Sound;
const Internet = @import("internet.zig").Internet;
const Bar = @import("bar.zig").Bar;
const Dock = @import("dock.zig").Dock;
const Notes = @import("notify.zig").Notes;
const Pictures = @import("pictures").named.Pictures;
const tray_mod = @import("tray.zig");
const Clip = @import("clip.zig").Clip;
const Shots = @import("shot.zig").Shots;
const End = @import("end.zig").End;
const starts = @import("starts.zig");
const fault_mod = @import("fault.zig");
const question = @import("question.zig");
const kit = @import("kit.zig");

const Ui = zui.Ui;
const Rect = zui.draw.Rect;
const Track = zui.motion.Track;
const sys = zui.os.sys;
const Allocator = std.mem.Allocator;

/// What hangs at the panel. One at a time.
pub const Open = enum { none, launcher, memory, calendar, sound, internet, bell, more, clipboard };

/// Names that are kept for a moment: of an app, mostly.
pub const Name = @import("line").Name;

pub const Deed = enum { open, admin, favourite, pin, folder, new_window, close, monitor, edit, hide_dock };

/// The menu of the right mouse button.
pub const Menu = struct {
    app: Name = .{},
    /// Where it opens: beside the mouse, or over the app on the panel.
    x: f32,
    y: ?f32,
    /// It belongs to the dock, and stands on it.
    dock: bool = false,
    /// Each one that opens is another.
    number: u8 = 0,
    /// The menu of an app in the background: its rows are in `App.tray`.
    tray: u32 = 0,
    items: [8]Item = undefined,
    len: usize = 0,

    pub const Item = struct { deed: Deed, words: []const u8, off: bool = false, line: bool = false };

    fn add(m: *Menu, i: Item) void {
        m.items[m.len] = i;
        m.len += 1;
    }
};

/// "Open it with sudo?", a network's password, or whether the computer should be turned off.
pub const Ask = struct {
    what: enum { admin, wifi, root, restart, off, leave } = .admin,
    /// The app, or the network.
    app: Name = .{},
    /// What a program wants root for (polkit_words.zig), which of those that wait it is, and whose password it takes:
    /// empty for one's own.
    action: Name = .{},
    words: Name = .{},
    line: Name = .{},
    number: u32 = 0,
    whose: Name = .{},
    /// Why it didn't work, and more about it if somebody said so.
    fault: fault_mod.Fault = .password,
    why: Name = .{},
    secret: Secret = .{},
    state: enum { waits, trying, wrong } = .waits,
    /// Wrong ones, one after the other. After five it waits until then.
    tries: u8 = 0,
    until: u64 = 0,
    left: u8 = 0,
    /// The letters can be read; and all of them are picked.
    shown: bool = false,
    all: bool = false,
    /// What Tab went to.
    on: question.On = .nothing,
    moves: question.Moves = .{},

    pub fn way(a: *const Ask) ?Way {
        return switch (a.what) {
            .restart => .restart,
            .off => .off,
            .leave => .leave,
            .admin, .wifi, .root => null,
        };
    }
    /// Letters go in, in place of those that are picked.
    pub fn add(a: *Ask, words: []const u8) void {
        if (a.way() != null or a.state == .trying or a.until != 0 or words.len == 0) return;
        const before = a.secret.len;
        if (a.all) a.secret.wipe();
        a.secret.add(words);
        if (a.secret.len == 0) a.shown = false;
        if (a.secret.len != before or a.all) a.state = .waits;
        a.all = false;
    }
    /// After too many. True: it says something else now.
    pub fn waited(a: *Ask, now: u64) bool {
        if (a.until == 0) return false;
        const left: u8 = @intCast(@min(255, (a.until -| now + std.time.ns_per_s - 1) / std.time.ns_per_s));
        if (left == a.left) return false;
        a.left = left;
        if (left == 0) {
            a.until = 0;
            a.state = .waits;
        }
        return true;
    }
    pub fn next(a: *const Ask, now: u64) ?u64 {
        return if (a.until > now) a.until - (a.until - now - 1) / std.time.ns_per_s * std.time.ns_per_s else null;
    }
    /// It can be tried.
    pub fn can(a: *const Ask) bool {
        return a.secret.len > 0 and a.state != .trying and a.until == 0;
    }
    /// The last letter goes, or all.
    pub fn back(a: *Ask, every: bool) void {
        if (a.way() != null or a.state == .trying or a.until != 0 or a.secret.len == 0) return;
        if (every or a.all) a.secret.wipe() else a.secret.back();
        if (a.secret.len == 0) a.shown = false;
        a.all = false;
        a.state = .waits;
    }
    /// It wasn't the right one. A network's is kept, for one letter is often all that is wrong; one's own goes.
    pub fn refused(a: *Ask, now: u64) void {
        a.fault = .password;
        a.state = .wrong;
        a.tries +|= 1;
        if (a.what == .wifi) {
            a.all = a.secret.len > 0;
            return;
        }
        a.secret.wipe();
        a.shown = false;
        if (a.tries < 5) return;
        a.tries = 0;
        a.until = now + 10 * std.time.ns_per_s;
    }
    /// It didn't work, for this reason. Only a wrong password counts as a try.
    pub fn failed(a: *Ask, h: fault_mod.Heard, now: u64) void {
        a.why = .of(h.why);
        if (h.fault == .password) return a.refused(now);
        a.fault = h.fault;
        a.state = .wrong;
        // A network's may well be right.
        if (a.what == .wifi) return;
        a.secret.wipe();
        a.shown = false;
    }
};

/// An app in the hand. The lists are as they would be if it was let go now.
pub const Held = struct {
    id: Name,
    from: From,
    over: Over = .nothing,
    k: usize = 0,
    /// Where the mouse is, on the screen.
    x: f32,
    y: f32,
    pins: std.ArrayList([]const u8) = .empty,
    favourites: std.ArrayList([]const u8) = .empty,
    /// The words of both: the choices may change, and be freed, while it is in the hand.
    words: std.heap.ArenaAllocator,
    /// Taken in the lower half of the app menu.
    low: bool = false,

    fn fill(h: *Held, gpa: Allocator, c: *const prefs.Prefs) void {
        h.pins.clearRetainingCapacity();
        h.favourites.clearRetainingCapacity();
        _ = h.words.reset(.retain_capacity);
        const a = h.words.allocator();
        for ([_]*std.ArrayList([]const u8){ &h.pins, &h.favourites }, [_][]const []const u8{ c.pins, c.favourites orelse c.pins[0..@min(12, c.pins.len)] }) |to, from| {
            for (from) |id| to.append(gpa, a.dupe(u8, id) catch return) catch return;
        }
    }

    pub const From = enum { panel, favourites, all };
    pub const Over = enum { nothing, panel, favourites, list };
};

pub const Started = struct { pid: zui.os.spawn.pid_t, id: Name };

pub const Way = enum { sleep, restart, off, leave };

pub const App = struct {
    gpa: Allocator,
    env: sys.Environ,
    store: prefs.Store,
    desk: Desk,
    apps: apps_mod.Apps,
    icons: ?*Icons = null,
    signs: signs.Kept,
    pal: look.Pal,
    /// Whether the window program can soften what lies behind something.
    soft: bool = false,
    /// Whether things happen for real. In tests they are only noted down.
    live: bool = false,
    did: Name = .{},
    /// Programs that were started: those without a group of their own yet (scopes.zig), and all that run.
    new: std.ArrayList(Started) = .empty,
    running: starts.Starts = .{},

    screen: [2]f32 = .{ 1920, 1080 },
    now: clock.Local,
    /// Seconds since 1970, as of the last time the clock was looked at.
    wall: i64 = 0,
    /// Goes up with everything that may look different now.
    version: u64 = 0,
    /// The clock that only goes on, as of this turn of the loop.
    time: u64 = 0,

    open: Open = .none,
    /// The middle of the button it hangs at.
    at: f32 = 0,
    /// Where its surface begins on the screen.
    pop: [2]f32 = .{ 0, 0 },
    menu: ?Menu = null,
    menus: u8 = 0,
    ask: ?*Ask = null,
    held: ?Held = null,

    bar: Bar = .{},
    dock: Dock = .{},
    grip: @import("kit.zig").Grip = .{},
    launcher: Launcher = .{},
    memory: Memory = .{},
    sound: Sound = .{},
    internet: Internet = .{},
    end: End = .{},
    notes: Notes,
    tray: tray_mod.Tray,
    clip: Clip,
    shots: Shots,
    /// Pictures that apps name in a message, or for their icon beside the clock.
    pictures: Pictures,
    /// So many pixels a unit has.
    scale: f32 = 1,
    fonts: ?*const zui.text.Fonts = null,
    /// The Settings app. Without one, nothing leads to it.
    settings_at: ?sys.Path = null,
    /// Words for the clipboard (main.zig).
    copy: ?Name = null,
    /// How loud it is now, shown for a moment.
    quick: struct { until: u64 = 0, mic: bool = false } = .{},
    /// In a list that moves: the part that is seen (kit.zig).
    seen: ?Rect = null,
    /// Months from now in the calendar.
    month: i32 = 0,

    pub fn init(gpa: Allocator, env: sys.Environ) !App {
        var s: App = .{
            .gpa = gpa,
            .env = env,
            .store = .init(gpa, env),
            .desk = .{ .gpa = gpa },
            .apps = try .init(gpa, env),
            .signs = .{ .gpa = gpa },
            .pal = undefined,
            .notes = .{ .gpa = gpa },
            .tray = .{ .gpa = gpa },
            .clip = undefined,
            .shots = .{ .gpa = gpa },
            .pictures = .{ .gpa = gpa, .env = env },
            .now = clock.local(@intCast(sys.wallNs() / std.time.ns_per_s)),
        };
        s.clip = .init(gpa, s.choices());
        s.wall = @intCast(@divFloor(sys.wallNs(), std.time.ns_per_s));
        s.dress();
        return s;
    }

    pub fn deinit(s: *App) void {
        s.drop();
        s.answer(false);
        s.bar.deinit(s.gpa);
        s.dock.deinit(s.gpa);
        s.launcher.deinit(s.gpa);
        s.memory.deinit(s.gpa);
        s.internet.deinit(s.gpa);
        s.end.deinit(s.gpa);
        s.shots.deinit();
        s.notes.deinit();
        s.tray.deinit();
        s.clip.deinit();
        s.pictures.deinit();
        s.new.deinit(s.gpa);
        s.running.deinit(s.gpa);
        s.desk.deinit();
        s.apps.deinit();
        s.signs.deinit();
        s.store.deinit();
    }

    pub fn choices(s: *const App) *const prefs.Prefs {
        return &s.store.now;
    }

    /// The apps lie in a dock, and the panel is a thin bar at the top.
    pub fn docked(s: *const App) bool {
        return s.choices().panel.side == .dock;
    }
    /// The panel is at the bottom of the screen.
    pub fn low(s: *const App) bool {
        return s.choices().panel.side == .bottom;
    }
    /// How high the panel is.
    pub fn high(s: *const App) f32 {
        return if (s.docked()) look.thin else look.high;
    }
    /// How much of the screen's lower edge is taken, by the panel or the dock.
    pub fn foot(s: *const App) f32 {
        return if (s.docked()) s.dock.shape.top() else if (s.low()) look.high else 0;
    }

    /// Messages come up at the bottom of the screen, not at its top.
    pub fn messagesLow(s: *const App) bool {
        const at = s.choices().notify.place orelse return s.low();
        return at == .bottom_right;
    }

    /// Everything is drawn again where it looks different.
    pub fn stir(s: *App) void {
        s.version += 1;
    }

    /// The colours, after a choice.
    pub fn dress(s: *App) void {
        const c = s.choices();
        s.pal = .of(switch (c.mode) {
            .dark => false,
            .light => true,
            .auto => s.now.hour >= 7 and s.now.hour < 19,
        }, c.color);
        kit.setLarger(c.text.factor());
        s.stir();
    }

    pub fn glass(s: *const App) bool {
        return s.soft and s.choices().windows == .glass;
    }

    /// Whether wallpaper and windows shine through the panel.
    pub fn barGlass(s: *const App) bool {
        return s.soft and switch (s.choices().panel.ground) {
            .glass => true,
            .solid => false,
            .adaptive => !s.desk.full(),
        };
    }

    /// Where `track` is on its way to `target`, the design's way.
    pub fn slide(s: *const App, ui: *Ui, track: *Track, target: f32) f32 {
        return s.slideIn(ui, track, target, 1);
    }
    /// So much slower.
    pub fn slideIn(s: *const App, ui: *Ui, track: *Track, target: f32, slower: f32) f32 {
        if (track.target != target) {
            const long: u64 = @intFromFloat(@as(f32, @floatFromInt(s.choices().motion)) * slower * std.time.ns_per_ms);
            (if (long == 0 or !ui.motion) track.jump(target) else track.tween(target, long, look.settle, ui.eventTime())) catch {};
        }
        return ui.follow(track).value;
    }

    /// So many pixels are so many units.
    pub fn pixels(s: *const App, units: f32) u32 {
        return @intFromFloat(@round(units * s.scale));
    }

    /// The field that has the keys.
    pub fn field(s: *App) ?*zui.Field {
        if (s.ask != null or s.menu != null or s.held != null) return null;
        if (s.open == .launcher) return &s.launcher.field;
        if (s.open == .clipboard) return &s.clip.field;
        return if (s.notes.typing) |i| &s.notes.deck(i).?.field else null;
    }
    /// Something else is in it now.
    pub fn typed(s: *App) void {
        if (s.open == .launcher) s.launcher.search(s);
        if (s.open == .clipboard) s.clip.search(s);
        s.stir();
    }

    // ── apps ─────────────────────────────────────────────────────────────────────────────────

    /// Which app a window belongs to: the name of its .desktop file, or what the window calls itself.
    pub fn ownerOf(s: *const App, w: *const Window) []const u8 {
        return if (s.apps.owner(w.app)) |a| a.id else w.app;
    }

    pub fn has(s: *const App, id: []const u8) bool {
        for (s.desk.windows.items) |*w| if (std.mem.eql(u8, s.ownerOf(w), id)) return true;
        return false;
    }

    /// The one of its windows that was last in use.
    pub fn windowOf(s: *const App, id: []const u8) ?*const Window {
        var best: ?*const Window = null;
        for (s.desk.windows.items) |*w| if (std.mem.eql(u8, s.ownerOf(w), id) and (best == null or w.used > best.?.used)) {
            best = w;
        };
        return best;
    }

    /// Kept on the panel, those that are installed. As they would be, while one is in the hand.
    pub fn pins(s: *const App) []const []const u8 {
        return if (s.held) |*h| h.pins.items else s.choices().pins;
    }
    pub fn favourites(s: *const App) []const []const u8 {
        if (s.held) |*h| return h.favourites.items;
        const c = s.choices();
        return c.favourites orelse c.pins[0..@min(12, c.pins.len)];
    }

    pub fn start(s: *App, id: []const u8) void {
        const app = s.apps.find(id) orelse return;
        s.note("start", id);
        if (!s.live) return;
        const pid = apps_mod.start(s.gpa, s.env, app) orelse return starts.failed(s, app.name, starts.missing);
        s.started(pid, id);
        s.waitedFor(app.name, .app);
    }
    pub fn started(s: *App, pid: zui.os.spawn.pid_t, id: []const u8) void {
        @import("scopes.zig").goesFirst(pid);
        s.new.append(s.gpa, .{ .pid = pid, .id = .of(id) }) catch {};
        s.running.all.append(s.gpa, .{ .pid = pid, .id = .of(id), .at = s.time }) catch {};
    }
    /// Somebody asked for the one that was started last: if it doesn't open, they hear it.
    fn waitedFor(s: *App, name: []const u8, kind: starts.Kind) void {
        const all = s.running.all.items;
        if (all.len == 0) return;
        all[all.len - 1].name = .of(name);
        all[all.len - 1].kind = kind;
        s.stir();
    }
    /// Another program, for what isn't an app of its own.
    pub fn run(s: *App, argv: []const [*:0]const u8) void {
        s.runFor(argv, std.fs.path.basename(std.mem.span(argv[0])), .app);
    }
    /// `name`: what it opens.
    fn runFor(s: *App, argv: []const [*:0]const u8, name: []const u8, kind: starts.Kind) void {
        const first = std.mem.span(argv[0]);
        s.note("run", first);
        if (!s.live) return;
        const pid = apps_mod.run(s.env, argv, "") orelse return starts.failed(s, name, starts.missing);
        s.started(pid, first);
        s.waitedFor(name, kind);
    }
    /// What somebody asked for didn't happen: they hear that, and why. It is an answer, so it shows also when
    /// messages are to be quiet.
    pub fn tell(s: *App, sign: signs.Name, title: []const u8, words: []const u8) void {
        s.notes.answer(s, sign, title, words) catch {};
        s.note("tell", title);
    }
    /// A file, in the app that is for its kind.
    pub fn openFile(s: *App, path: *const sys.Path) void {
        s.runFor(&.{ "xdg-open", path.z() }, std.fs.path.basename(path.slice()), .file);
        s.note("open", path.slice());
    }
    /// The folder a file is in, and the file marked there.
    pub fn showFile(s: *App, path: [:0]const u8) void {
        s.runFor(&.{ "buzz", "--pick", path }, std.fs.path.basename(std.fs.path.dirname(path) orelse path), .file);
        s.note("show", path);
    }
    /// Lets go of those that ended.
    pub fn reap(s: *App) void {
        s.running.step(s);
    }

    /// A click on an app: its window comes to the front, or goes away if it is there already. Without one
    /// it starts.
    pub fn use(s: *App, id: []const u8) void {
        const w = s.windowOf(id) orelse return s.start(id);
        if (s.desk.active() == w) s.desk.minimize(w.number) else s.desk.raise(w.number);
        s.note("use", id);
    }
    /// As `use`, but it never goes away.
    pub fn goTo(s: *App, id: []const u8) void {
        s.close();
        const w = s.windowOf(id) orelse return s.start(id);
        s.desk.raise(w.number);
        s.note("go", id);
    }

    pub fn note(s: *App, what: []const u8, id: []const u8) void {
        var b: [300]u8 = undefined;
        s.did = .of(std.fmt.bufPrint(&b, "{s} {s}", .{ what, id }) catch return);
    }

    /// The Settings, on this page; null: on the one they show.
    pub fn settings(s: *App, page: ?[:0]const u8) void {
        const at = &(s.settings_at orelse return);
        s.close();
        s.run(if (page) |p| &.{ at.z(), p } else &.{at.z()});
        // One that is open shows the page, but it can't come to the front by itself.
        if (s.windowOf("ryo-settings")) |w| s.desk.raise(w.number);
        s.note("settings", page orelse "");
    }

    /// Sleep comes at once. The rest closes what is open, so it is asked first.
    pub fn power(s: *App, way: Way) void {
        s.close();
        s.note("power", @tagName(way));
        if (way == .sleep) return s.end.sleep(s);
        if (s.ask != null) s.answer(false);
        const a = s.gpa.create(Ask) catch return;
        a.* = .{ .what = switch (way) {
            .restart => .restart,
            .off => .off,
            else => .leave,
        } };
        s.ask = a;
        s.end.asked(s, way);
    }

    // ── sound ────────────────────────────────────────────────────────────────────────────────

    /// From the wheel or a key: it shows for a moment how loud it is now.
    pub fn louder(s: *App, by: i32) void {
        if (s.sound.louder(by, if (s.choices().loud) 150 else 100)) s.showQuick(false);
    }
    pub fn mute(s: *App) void {
        const o = s.sound.now.chosen(.out) orelse return;
        s.sound.mute(.out, o.key);
        s.showQuick(false);
    }
    pub fn muteMic(s: *App, shown: bool) void {
        const o = s.sound.now.chosen(.in) orelse return;
        s.sound.mute(.in, o.key);
        if (shown) s.showQuick(true);
        s.stir();
    }
    fn showQuick(s: *App, mic: bool) void {
        s.stir();
        if (s.open == .sound) return;
        s.quick = .{ .until = s.time + 900 * std.time.ns_per_ms, .mic = mic };
    }

    // ── what is open ─────────────────────────────────────────────────────────────────────────

    /// A click on a button of the panel. `at`: its middle.
    pub fn toggle(s: *App, what: Open, at: f32) void {
        const was = s.open;
        s.close();
        if (was == what) return;
        s.open = what;
        s.at = at;
        switch (what) {
            .launcher => s.launcher.opened(s),
            .memory => s.memory.opened(),
            .calendar => s.month = 0,
            .sound => {
                s.sound.opened();
                s.quick.until = 0;
            },
            .internet => s.internet.opened(s.live),
            .bell => s.notes.opened(s),
            .more => s.tray.scroll = .{},
            .clipboard => s.clip.opened(s),
            .none => {},
        }
        s.stir();
    }

    pub fn close(s: *App) void {
        if (s.held != null) s.letGo(false);
        s.menu = null;
        s.notes.type_(s, null);
        s.launcher.power = false;
        if (s.open == .internet) s.internet.closed();
        if (s.open == .clipboard) s.clip.closed();
        s.open = .none;
        s.stir();
    }

    /// How large what is open is, and where on the screen.
    pub fn popRect(s: *App) Rect {
        const size = switch (s.open) {
            .launcher => @import("launcher.zig").sizeOf(s),
            .memory => @import("memory.zig").sizeOf(s),
            .calendar => @import("calendar.zig").sizeOf(s),
            .sound => @import("sound.zig").sizeOf(s),
            .internet => @import("internet.zig").sizeOf(s),
            .bell => @import("notify_view.zig").sizeOf(s),
            .more => tray_mod.sizeOf(s),
            .clipboard => @import("clip_view.zig").sizeOf(s),
            .none => .{ 0, 0 },
        };
        // All apps open in the middle of the screen, wherever the ring is.
        const middle = if (s.open == .launcher) s.screen[0] / 2 else s.at;
        return .{
            .x = @max(look.gap, @min(s.screen[0] - size[0] - look.gap, @round(middle - size[0] / 2))),
            .y = if (s.low() or s.docked() and s.open == .launcher) s.screen[1] - s.foot() - look.gap - size[1] else s.high() + look.gap,
            .w = size[0],
            .h = size[1],
        };
    }
    /// A place on the surface of what is open, on the screen.
    pub fn toScreen(s: *const App, x: f32, y: f32) [2]f32 {
        return .{ s.pop[0] + x, s.pop[1] + y };
    }

    // ── the menu ─────────────────────────────────────────────────────────────────────────────

    fn show(s: *App, m: Menu) void {
        s.menus +%= 1;
        s.menu = m;
        s.menu.?.number = s.menus;
        s.stir();
    }

    /// The right button on an app in the launcher, at a place on the screen.
    pub fn menuInLauncher(s: *App, id: []const u8, x: f32, y: f32) void {
        const app = s.apps.find(id) orelse return;
        var m: Menu = .{ .app = .of(id), .x = x, .y = y };
        m.add(.{ .deed = .open, .words = "Open" });
        m.add(.{ .deed = .admin, .words = "Open with sudo", .off = app.flatpak });
        m.add(.{ .deed = .favourite, .words = if (holds(s.favourites(), id)) "Remove from favourites" else "Add to favourites", .line = true });
        m.add(.{ .deed = .pin, .words = s.keepWords(id) });
        m.add(.{ .deed = .folder, .words = "Show in folder", .line = true });
        s.show(m);
    }

    /// The right button on an app on the panel, or, without one, on the panel itself.
    pub fn menuOnPanel(s: *App, id: ?[]const u8, x: f32, dock: bool) void {
        s.close();
        var m: Menu = .{ .app = .of(id orelse ""), .x = x, .y = null, .dock = dock };
        if (id) |i| {
            if (s.apps.find(i) != null) {
                m.add(.{ .deed = .new_window, .words = "New window" });
                m.add(.{ .deed = .pin, .words = s.keepWords(i) });
            }
            if (s.has(i)) m.add(.{ .deed = .close, .words = "Close" });
        } else {
            m.add(.{ .deed = .monitor, .words = "System Monitor" });
            if (s.settings_at != null) m.add(.{ .deed = .edit, .words = "Edit panel" });
            if (dock) m.add(.{ .deed = .hide_dock, .words = if (s.choices().panel.dock.show == .hidden) "Stop hiding the dock" else "Hide the dock", .line = true });
        }
        s.show(m);
    }

    fn keepWords(s: *const App, id: []const u8) []const u8 {
        const on = holds(s.pins(), id);
        if (s.docked()) return if (on) "Take out of the dock" else "Keep in the dock";
        return if (on) "Take off the panel" else "Keep on the panel";
    }

    /// The menu of an app in the background. Without `y`: it opens at the panel.
    pub fn menuOfTray(s: *App, i: *const tray_mod.Item, x: f32, y: ?f32) void {
        s.show(.{ .app = .of(i.is.app), .x = x, .y = y, .tray = i.is.number });
    }

    pub fn do(s: *App, deed: Deed) void {
        const m = s.menu orelse return;
        const id = m.app.slice();
        s.menu = null;
        s.stir();
        switch (deed) {
            .open => s.goTo(id),
            .new_window => s.start(id),
            .monitor => s.goTo("watchtower"),
            .edit => s.settings("panel"),
            .hide_dock => {
                var next = s.choices().*;
                next.panel.dock.show = if (next.panel.dock.show == .hidden) .adaptive else .hidden;
                s.store.set(next);
            },
            .admin => {
                s.close();
                const a = s.gpa.create(Ask) catch return;
                a.* = .{ .app = m.app };
                s.ask = a;
            },
            .favourite => s.keep(null, if (holds(s.favourites(), id)) .{ .without = id } else .{ .with = id }),
            .pin => s.keep(if (holds(s.pins(), id)) .{ .without = id } else .{ .with = id }, null),
            .folder => {
                const app = s.apps.find(id) orelse return;
                s.note("folder", id);
                s.close();
                const p = sys.Path.from(app.file) catch return;
                s.run(&.{ "buzz", p.z() });
            },
            .close => for (s.desk.windows.items) |*w| {
                if (std.mem.eql(u8, s.ownerOf(w), id)) s.desk.close(w.number);
            },
        }
    }

    const Change = union(enum) { with: []const u8, without: []const u8 };

    fn changed(s: *App, a: Allocator, list: []const []const u8, change: ?Change) ?[]const []const u8 {
        _ = s;
        const c = change orelse return list;
        var out: std.ArrayList([]const u8) = .empty;
        out.appendSlice(a, list) catch return null;
        switch (c) {
            .with => |id| out.append(a, id) catch return null,
            .without => |id| takeOut(&out, id),
        }
        return out.items;
    }

    fn keep(s: *App, pinned: ?Change, favourite: ?Change) void {
        var arena: std.heap.ArenaAllocator = .init(s.gpa);
        defer arena.deinit();
        var next = s.choices().*;
        // What is a favourite because it is on the panel stays one.
        next.favourites = s.changed(arena.allocator(), s.favourites(), favourite) orelse return;
        next.pins = s.changed(arena.allocator(), s.pins(), pinned) orelse return;
        s.store.set(next);
        s.stir();
    }

    // ── an app in the hand ───────────────────────────────────────────────────────────────────

    pub fn lift(s: *App, id: []const u8, from: Held.From, x: f32, y: f32) void {
        s.drop();
        s.menu = null;
        const card = s.launcher.card;
        s.held = .{ .id = .of(id), .from = from, .x = x, .y = y, .words = .init(s.gpa), .low = y >= s.pop[1] + card.y + card.h / 2 };
        s.held.?.fill(s.gpa, s.choices());
        s.stir();
    }

    /// It is over something else now, or at another place there.
    pub fn carry(s: *App, over: Held.Over, k: usize) void {
        const h = &(s.held orelse return);
        s.stir();
        if (h.over == over and h.k == k) return;
        h.over = over;
        h.k = k;
        const id = h.id.slice();
        h.fill(s.gpa, s.choices());
        switch (over) {
            .panel => putIn(s.gpa, &h.pins, id, k),
            .favourites => putIn(s.gpa, &h.favourites, id, k),
            .list => if (h.from == .favourites) takeOut(&h.favourites, id),
            .nothing => {},
        }
    }

    /// What shows is what stays; or, taken back, all is as it was.
    pub fn letGo(s: *App, stays: bool) void {
        const h = &(s.held orelse return);
        if (stays and h.over != .nothing) {
            var next = s.choices().*;
            next.pins = h.pins.items;
            next.favourites = h.favourites.items;
            s.store.set(next);
        }
        s.drop();
        s.stir();
    }
    fn drop(s: *App) void {
        const h = &(s.held orelse return);
        h.pins.deinit(s.gpa);
        h.favourites.deinit(s.gpa);
        h.words.deinit();
        s.held = null;
    }

    // ── a network ────────────────────────────────────────────────────────────────────────────

    /// It is joined: null, or not, and why.
    pub fn joined(s: *App, name: []const u8, wrong: ?fault_mod.Heard) void {
        s.stir();
        if (s.ask) |a| if (a.what == .wifi and std.mem.eql(u8, a.app.slice(), name)) {
            a.failed(wrong orelse return s.answer(false), s.time);
            return;
        };
        // Its row says what is wrong, if it can be seen.
        if ((wrong orelse return).fault != .password) {
            var b: [300]u8 = undefined;
            if (s.open != .internet) s.tell(.wifi, std.fmt.bufPrint(&b, "Couldn’t connect to {s}", .{name}) catch "Couldn’t connect", if (wrong.?.why.len > 0) wrong.?.why else "It didn’t say why.");
            return;
        }
        s.askNetwork(name);
    }
    /// Its password.
    pub fn askNetwork(s: *App, name: []const u8) void {
        if (s.ask != null) return;
        const a = s.gpa.create(Ask) catch return;
        a.* = .{ .what = .wifi, .app = .of(name) };
        s.ask = a;
        s.close();
        s.stir();
    }

    /// The card in the ask place only tells what is waited for: it is at the edge, and leaves the keys to the apps.
    /// All else there wants an answer.
    pub fn waits(s: *const App) bool {
        return s.ask == null and s.end.failed.len == 0;
    }

    /// Time went by for a question, and for the end of the session. Gives back when it does again.
    pub fn asking(s: *App) ?u64 {
        s.end.step(s);
        var at: u64 = s.end.deadline(s) orelse std.math.maxInt(u64);
        if (s.ask) |a| {
            if (a.waited(s.time)) s.stir();
            if (a.next(s.time)) |t| at = @min(at, t);
        }
        return if (at == std.math.maxInt(u64)) null else at;
    }

    // ── sudo ──────────────────────────────────────────────────────────────────────────────────

    /// The question goes away. True: with the password in it, it is tried first (main.zig).
    pub fn answer(s: *App, go: bool) void {
        const a = s.ask orelse return;
        if (go) if (a.way()) |way| {
            if (s.end.busy.len > 0) return;
            s.answer(false);
            return s.end.begin(s, way);
        };
        if (go) {
            if (a.can()) {
                a.state = .trying;
                a.all = false;
                if (a.what == .wifi) s.internet.join(a.app.slice(), a.secret.buf[0..a.secret.len]);
            }
            return s.stir();
        }
        if (a.what == .wifi and a.state == .trying) s.internet.drop();
        a.secret.wipe();
        s.gpa.destroy(a);
        s.ask = null;
        s.stir();
    }
};

pub fn holds(list: []const []const u8, id: []const u8) bool {
    return placeOf(list, id) != null;
}
pub fn placeOf(list: []const []const u8, id: []const u8) ?usize {
    for (list, 0..) |i, k| if (std.mem.eql(u8, i, id)) return k;
    return null;
}
fn takeOut(list: *std.ArrayList([]const u8), id: []const u8) void {
    while (placeOf(list.items, id)) |k| _ = list.orderedRemove(k);
}
fn putIn(gpa: Allocator, list: *std.ArrayList([]const u8), id: []const u8, k: usize) void {
    takeOut(list, id);
    list.insert(gpa, @min(k, list.items.len), id) catch {};
}
