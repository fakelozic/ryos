//! What the window shows and what was asked of it: the page, the second looked at, the rows, the
//! picked one, the search. `view.zig` and the pages draw it, `main.zig` feeds it and does what it
//! asks for.

const std = @import("std");
const zui = @import("zui");
const model_mod = @import("model.zig");
const read = @import("read.zig");
const glow = @import("shared").light;
const dots = @import("dots.zig");
const overview = @import("overview.zig");
const columns = @import("columns.zig");
const look = @import("look.zig");
const detail = @import("detail.zig");
const stop = @import("stop.zig");
const units = @import("units.zig");
const services = @import("services.zig");
const startup = @import("startup.zig");
const keeping = @import("keeping.zig");
const Field = zui.Field;
const Settings = @import("settings.zig").Settings;
const Rights = @import("keeper.zig").State;
const Scroll = @import("page.zig").Scroll;
const Icons = @import("icons.zig").Icons;

const Rect = zui.draw.Rect;
const Item = model_mod.Item;
const Model = model_mod.Model;
const Metric = model_mod.Metric;
const Column = columns.Column;
const sys = zui.os.sys;

pub const Page = enum {
    overview,
    activity,
    hardware,
    services,
    startup,

    pub fn title(p: Page) []const u8 {
        return switch (p) {
            .overview => "Overview",
            .activity => "Activity",
            .hardware => "Hardware",
            .services => "Services",
            .startup => "Startup",
        };
    }
};
pub const Mode = enum { apps, processes, tree };

pub const Range = enum {
    minute,
    five,
    quarter,
    hour,

    pub fn seconds(r: Range) u32 {
        return switch (r) {
            .minute => 60,
            .five => 300,
            .quarter => 900,
            .hour => 3600,
        };
    }
    /// Seconds in one step of the picture.
    pub fn step(r: Range) u32 {
        return switch (r) {
            .minute => 1,
            .five => 3,
            .quarter => 9,
            .hour => 30,
        };
    }
    pub fn words(r: Range) []const u8 {
        return switch (r) {
            .minute => "1 minute",
            .five => "5 minutes",
            .quarter => "15 minutes",
            .hour => "1 hour",
        };
    }
};

pub const Row = struct {
    item: *Item,
    /// Steps in from the left.
    depth: u16 = 0,
    /// How many are under it, and whether they show.
    under: u32 = 0,
    open: bool = false,
};

pub const Key = enum { up, down, left, right, enter, escape, delete, space, find, look, graph, help, up_page, down_page, home, end };

/// So many of those a row is under stay in sight at the top, however far the list is scrolled.
pub const most_stuck = 3;

/// What the person asked to be ended.
pub const End = struct { id: u64, force: bool };

pub const Menu = union(enum) {
    range,
    columns,
    more,
    style,
    /// A row's, at the pointer.
    row: [2]f32,
};
pub const Dialog = union(enum) {
    end: End,
    /// All about one: `App.inspect`.
    inspect,
    pressure,
    users,
    help,
    /// What the password is for.
    unlock,
    /// Whether to stop it.
    service: units.Order,

    /// It can be answered with yes.
    fn asks(d: Dialog) bool {
        return d == .end or d == .unlock or d == .service;
    }
};

pub const Tab = enum {
    overview,
    files,
    sockets,
    linux,
    control,

    pub fn title(t: Tab) []const u8 {
        return switch (t) {
            .overview => "Overview",
            .files => "Files",
            .sockets => "Sockets",
            .linux => "Linux",
            .control => "Control",
        };
    }
};

/// The window about one app or process.
pub const Inspect = struct {
    /// Whom it shows; 0 while it is closed.
    id: u64 = 0,
    /// The app it was gone into from, and how far that one was scrolled.
    from: ?u64 = null,
    from_scroll: f32 = 0,
    tab: Tab = .overview,
    /// The processes or the threads show.
    open: bool = false,
    /// They were unfolded just now: bring them into sight.
    reveal: bool = false,
    scroll: f32 = 0,
    scroll_most: f32 = 0,
    body: Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 },
    /// The choice of a priority is open.
    choosing: bool = false,
    /// An app's processes, in the order they had when it was opened; new ones come last.
    order: std.ArrayList(u64) = .empty,
    /// What was read of it.
    look: detail.Look,

    /// What the answers are for.
    pub fn key(i: *const Inspect) u64 {
        return if (i.id == 0) 0 else std.hash.Wyhash.hash(@backingInt(i.tab), std.mem.asBytes(&i.id)) | 1;
    }
};

/// What to do to someone that goes on living.
pub const Change = struct { id: u64, what: stop.Change };

/// What the picture shows, worked out once for each second.
pub const Series = struct {
    key: u64 = 0,
    steps: u32 = 0,
    /// Seconds in a step.
    each: u32 = 1,
    blank: u32 = 0,
    /// The second each step stands for: in a longer one, its highest.
    seconds: [glow.most]u64 = @splat(0),
    /// NaN for a step nothing is known of, but for the first ones (`blank`); in `one` also where only
    /// all together is known.
    all: [glow.most]f32 = @splat(0),
    one: [glow.most]f32 = @splat(0),
    most: f32 = 0,
    mean: f32 = std.math.nan(f32),
    peak: f32 = std.math.nan(f32),
    peak_at: u64 = 0,
};

/// The `most` that have most of something, the most first. Of two alike, the one that came first.
pub fn First(comptime most: usize) type {
    return struct {
        items: [most]*Item = undefined,
        much: [most]f32 = undefined,
        count: usize = 0,

        pub fn add(f: *@This(), i: *Item, v: f32) void {
            var at = f.count;
            while (at > 0 and f.much[at - 1] < v) at -= 1;
            if (at == most) return;
            f.count = @min(most, f.count + 1);
            var k = f.count - 1;
            while (k > at) : (k -= 1) {
                f.items[k] = f.items[k - 1];
                f.much[k] = f.much[k - 1];
            }
            f.items[at] = i;
            f.much[at] = v;
        }
    };
}

/// The last minute of one app or process, worked out once for each second.
const Minute = struct {
    key: u64 = 0,
    v: [minute]f32 = @splat(0),
};
pub const minute = 60;

/// What the title bar shows of the window's state.
pub const Window = struct { active: bool = true, maximized: bool = false };

pub const App = struct {
    gpa: std.mem.Allocator,
    model: Model,
    painter: glow.Painter,
    /// The small pictures.
    easel: dots.Easel,
    minutes: std.EnumArray(Metric, Minute) = .initFill(.{}),
    /// Null in the tests: letters stand in.
    icons: ?*Icons = null,
    settings: Settings = .{},
    /// For `main.zig`: they changed, keep them.
    settings_changed: bool = false,

    page: Page = .overview,
    /// Where Escape leads.
    home: Page = .overview,
    overview: overview.Busiest = .{},
    /// The disk that shows on "Hardware": `driveId` of its name, or 0 for the one the system is on.
    drive: u64 = 0,
    /// How many pixels the screen has; nothing when that isn't known.
    screen: [2]u32 = .{ 0, 0 },
    scrolls: std.EnumArray(Page, Scroll) = .initFill(.{}),
    /// What was read for the pages beside "Activity", kept while another shows.
    boards: std.EnumArray(detail.Part, detail.Look),
    /// The search on "Services".
    filter: Field = .{},
    metric: Metric = .cpu,
    mode: Mode = .apps,
    range: Range = .minute,
    /// The second everything is shown of, or null: now.
    pin: ?u64 = null,
    /// The picture's newest second, while it stands still.
    held: ?u64 = null,
    /// The pointer is over the picture.
    over_glow: bool = false,
    series: Series = .{},
    scratch: []f32,

    picked: ?u64 = null,
    /// Whose part the picture shows when nothing is picked.
    leader: u64 = 0,
    /// Unfolded in the list, and folded in the tree.
    open: std.AutoHashMapUnmanaged(u64, void) = .empty,
    shut: std.AutoHashMapUnmanaged(u64, void) = .empty,
    rows: std.ArrayList(Row) = .empty,
    /// The rows in the picture: whose they are, from `seen_top` down, each `row_height` tall. The list
    /// may already be another one, which nobody has seen yet.
    seen: std.ArrayList(u64) = .empty,
    seen_top: f32 = 0,
    /// Those of them held at the top of the list, over the others: whose, and where.
    stuck: [most_stuck]struct { id: u64, y: f32 } = undefined,
    stuck_count: usize = 0,
    /// `Model.dropped` when the rows were made: some may point at one that is forgotten since.
    dropped: u64 = 0,
    /// What is sorted by, when it isn't the metric.
    sort_by: ?Column = null,
    rising: bool = false,
    /// The columns picked, or null: as many as there is room for.
    chosen: ?columns.Set = null,
    query: Field = .{},
    typing: bool = false,
    beat: u32 = 0,

    in_list: bool = false,
    scroll: f32 = 0,
    scroll_most: f32 = 0,
    across: f32 = 0,
    across_most: f32 = 0,
    list: Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 },
    row_height: f32 = 39,
    /// Bring the picked row into sight.
    reveal: bool = false,
    /// The last click on a row, for a double one.
    click_id: u64 = 0,
    click_at: u64 = 0,

    menu: ?Menu = null,
    menu_scroll: f32 = 0,
    menu_most: f32 = 0,
    menu_rect: Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 },
    dialog: ?Dialog = null,
    /// When it opened: the click that did it must not answer it too.
    dialog_at: u64 = 0,
    inspect: Inspect,
    pids: std.ArrayList(u32) = .empty,
    /// For the clipboard.
    clip: std.ArrayList(u8) = .empty,
    clip_asked: bool = false,
    /// A press of the right button, not yet looked at: where, and on whom.
    right: ?struct { at: [2]f32, id: ?u64 } = null,

    /// When the newest second came, in the frames' clock.
    came: u64 = 0,
    end: ?End = null,
    change: ?Change = null,
    /// Watchtower's own number.
    me: u32 = 0,
    /// Told to end, at `ending_at` (a second of the model).
    ending: ?End = null,
    ending_at: u64 = 0,
    note_buf: [160]u8 = undefined,
    note: []const u8 = "",
    note_until: u64 = 0,

    /// How far the reading of what needs a password is, and that it was asked for.
    rights: Rights = .off,
    unlock_asked: bool = false,

    /// The desktop's look.
    /// How the desktop looks. `ours`: it is RyOS, and how all looks is chosen in its Settings.
    desk: zui.dbus.look.Look = .{},
    ours: bool = false,
    twelve: bool = false,
    bg: zui.draw.Color = .black,
    move_asked: bool = false,
    button_asked: ?zui.ui.window_buttons.Button = null,
    window: Window = .{},
    /// The empty paper is pressed, and the window hasn't moved yet.
    paper_held: bool = false,
    /// The last press on the top bar, for a double one.
    bar_press: ?struct { at: u64, x: f32, y: f32 } = null,
    painted: u64 = 0,
    /// Pictures painted so far.
    paints: u64 = 0,
    /// This frame's words.
    said: [32 << 10]u8 = undefined,
    said_len: usize = 0,
    /// The wall clock, for the tests to set.
    clock: ?i64 = null,

    // The pages "Services" and "Startup", and what they ask of `main.zig`.
    services: services.List = .{},
    order_asked: ?units.Order = null,
    startup: startup.Switches = .{},
    /// "Keep recording when closed": what `main.zig` has systemd do for it.
    recording: keeping.Switch = .{},
    /// To save the activity as a file, since that second of the model.
    export_asked: ?u64 = null,
    /// Look again now, not only when it is time.
    again_asked: bool = false,

    pub fn init(gpa: std.mem.Allocator) error{OutOfMemory}!App {
        const scratch = try gpa.alloc(f32, model_mod.keep);
        errdefer gpa.free(scratch);
        return .{ .gpa = gpa, .model = try .init(gpa), .painter = .{ .gpa = gpa }, .easel = .{ .gpa = gpa }, .scratch = scratch, .inspect = .{ .look = .{ .arena = .init(gpa) } }, .boards = .initFill(.{ .arena = .init(gpa) }) };
    }

    pub fn deinit(app: *App) void {
        app.model.deinit();
        app.painter.deinit();
        app.easel.deinit();
        app.open.deinit(app.gpa);
        app.shut.deinit(app.gpa);
        app.rows.deinit(app.gpa);
        app.seen.deinit(app.gpa);
        app.query.deinit(app.gpa);
        app.filter.deinit(app.gpa);
        app.services.deinit(app.gpa);
        app.startup.deinit(app.gpa);
        for (&app.boards.values) |*b| b.arena.deinit();
        app.inspect.order.deinit(app.gpa);
        app.inspect.look.arena.deinit();
        app.pids.deinit(app.gpa);
        app.clip.deinit(app.gpa);
        app.gpa.free(app.scratch);
    }

    pub fn isDark(app: *const App) bool {
        return if (app.ours) app.desk.dark else app.settings.dark orelse app.desk.dark;
    }
    /// What it is coloured with.
    pub fn tint(app: *const App) look.Tint {
        return .of(app.settings.warm, if (app.desk.colors) |c| .from(c) else null, app.isDark());
    }

    /// The second shown.
    pub fn at(app: *const App) u64 {
        return app.pin orelse app.model.now;
    }
    /// How items are looked at: now, or at the pinned second.
    pub fn eyes(app: *const App) columns.Look {
        return .{ .back = app.pin != null, .gpu = app.model.gpu_shares, .net = app.model.net_shares, .recorded = app.recorded() };
    }
    /// The second shown was only recorded, without a window: there are apps, but no processes.
    pub fn recorded(app: *const App) bool {
        return app.pin != null and app.model.origin(app.pin.?) == .recorded;
    }
    pub fn there(app: *const App, i: *const Item) bool {
        const t = app.pin orelse return i.alive;
        // An app may have been closed and opened again: while it runs it has threads.
        // How many isn't recorded, which is not none.
        return Model.wasThere(i, t) and app.model.origin(t) != .none and (i.app != null or i.kind != .app or i.then[@backingInt(model_mod.Part.threads)] != 0);
    }

    /// One more second. `now` in the frames' clock.
    pub fn take(app: *App, s: *const read.Sample, now: u64) error{OutOfMemory}!void {
        try app.model.take(s);
        try app.turned(now);
    }

    /// Before the first second: what was recorded until now. The model is the app's from here on.
    pub fn begin(app: *App, past: Model, now: u64) error{OutOfMemory}!void {
        app.model.deinit();
        app.model = past;
        try app.turned(now);
    }

    /// The newest second is another one.
    fn turned(app: *App, now: u64) error{OutOfMemory}!void {
        app.came = now;
        const m = &app.model;
        // Without memory for the rest: rather no rows than some of those that are forgotten.
        errdefer if (app.dropped != m.dropped) app.rows.clearRetainingCapacity();
        // What is looked at was long ago: it is forgotten bit by bit.
        if (app.pin) |p| if (p < m.oldest()) app.pinAt(m.oldest());
        if (app.held) |h| if (m.oldest() > 1 and h < m.oldest() + app.range.seconds()) {
            app.held = @min(m.now, m.oldest() + app.range.seconds());
        };
        if (app.picked) |id| {
            const i = m.byId(id);
            if (i == null or !app.there(i.?)) {
                app.picked = null;
                if (i) |x| if (app.ending == null) app.say(4, "{s} has closed", .{x.name});
            }
        }
        if (app.inspect.id != 0) {
            const i = m.byId(app.inspect.id);
            if (i == null or !app.there(i.?)) {
                app.show(null);
                if (i) |x| if (app.ending == null) app.say(4, "{s} has closed", .{x.name});
            } else try app.line();
        }
        if (app.dialog) |d| switch (d) {
            .end => |e| if (m.byId(e.id) == null or !m.byId(e.id).?.alive) app.closeDialog(),
            else => {},
        };
        if (app.ending) |e| {
            const i = m.byId(e.id);
            if (i == null or !i.?.alive) {
                app.ending = null;
                if (i) |x| app.say(4, "{s} has closed", .{x.name});
            } else if (m.now - app.ending_at > 5) {
                app.ending = null;
                app.say(8, "{s} is still open. Force stop ends it at once.", .{i.?.name});
            }
        }
        if (app.note.len > 0 and m.now >= app.note_until) app.note = "";
        app.lead();
        services.tick(app);
        if (app.pin != null) {
            // It stands still, but for those that are forgotten.
            if (app.dropped != m.dropped) try app.fill();
            return;
        }
        app.beat += 1;
        if (app.beat < 4 or (app.beat % 2 == 0 and !app.in_list)) app.sort() else try app.fill();
    }

    /// Who uses most, not changing its mind for a little.
    fn lead(app: *App) void {
        const k = @backingInt(app.metric);
        const known = switch (app.metric) {
            .gpu => app.model.gpu_shares,
            .net => app.model.net_shares,
            else => true,
        };
        if (!known) {
            app.leader = 0;
            return;
        }
        var best: ?*Item = null;
        for (app.model.apps.items) |i| {
            // Memory that is no app's has nothing to say here.
            if (i.alive and !i.kind.bare() and !std.math.isNan(i.calm[k]) and (best == null or i.calm[k] > best.?.calm[k])) best = i;
        }
        const b = best orelse return;
        if (app.model.byId(app.leader)) |old| if (old.alive and old.app == null and b.calm[k] < old.calm[k] * 1.3 + 0.01) return;
        app.leader = b.id;
    }

    /// Whose part the picture shows.
    pub fn who(app: *App) ?*Item {
        if (app.item()) |i| return i;
        if (app.pin == null) return app.model.byId(app.leader);
        // At a second gone by: who used most then.
        var best: [1]*Item = undefined;
        const n = app.heaviest(app.metric, &best);
        return if (n.len > 0) n[0] else null;
    }

    /// The apps that use most of `m`, the most first, as many as `out` has room for, 8 at most.
    pub fn heaviest(app: *const App, m: Metric, out: []*Item) []*Item {
        const l = app.eyes();
        var first: First(most_heaviest) = .{};
        for (app.model.apps.items) |i| {
            const v = l.part(i, @fromBackingInt(@backingInt(m)));
            if (i.kind.bare() or std.math.isNan(v) or !app.there(i)) continue;
            first.add(i, app.steady(i, m));
        }
        const n = @min(first.count, out.len);
        @memcpy(out[0..n], first.items[0..n]);
        return out[0..n];
    }
    const most_heaviest = 8;
    /// What `i` uses of `m` by which lists are put in order: now that of the last few seconds, and who
    /// is first doesn't change all the time.
    pub fn steady(app: *const App, i: *const Item, m: Metric) f32 {
        const v = if (app.pin == null) i.calm[@backingInt(m)] else i.then[@backingInt(m)];
        return if (std.math.isNan(v)) 0 else v;
    }

    /// What `i` had of `m` in each second of the minute that ends with the one shown.
    pub fn minuteOf(app: *App, i: *const Item, m: Metric) *const [minute]f32 {
        const to = app.minutes.getPtr(m);
        const end = app.at();
        const now = std.hash.Wyhash.hash(1, std.mem.asBytes(&[_]u64{ i.id, end, app.model.now })) | 1;
        if (now == to.key) return &to.v;
        to.key = now;
        // Before the first second there was nothing.
        const missing: usize = @intCast(minute -| end);
        @memset(to.v[0..missing], 0);
        app.model.trace(i, m, end + 1 - (minute - missing), to.v[missing..]);
        return &to.v;
    }

    pub fn driveId(name: []const u8) u64 {
        return std.hash.Wyhash.hash(0, name) | 1;
    }

    pub fn item(app: *const App) ?*Item {
        return app.model.byId(app.picked orelse return null);
    }

    pub fn sorting(app: *const App) Column {
        return app.sort_by orelse .of(app.metric);
    }

    pub fn sort(app: *App) void {
        const c = app.sorting();
        const l = app.eyes();
        for ([_][]const *Item{ app.model.apps.items, app.model.procs.items }) |list| for (list) |i| {
            // Now, the numbers of the last few seconds: rows don't jump about.
            const v = if (app.pin == null and c.metric() != null and !std.math.isNan(l.number(i, c))) i.calm[@backingInt(c.metric().?)] else l.number(i, c);
            i.rank = if (std.math.isNan(v)) -1 else v;
        };
        app.fill() catch {};
    }

    const Order = struct {
        by: Column,
        rising: bool,
        look: columns.Look,

        fn before(o: Order, a: *Item, b: *Item) bool {
            if (o.by.isText()) {
                const c = std.ascii.orderIgnoreCase(o.look.text(a, o.by), o.look.text(b, o.by));
                if (c != .eq) return (c == .lt) == o.rising;
            } else if (o.by == .started) {
                // Seconds, too many for a rank. One that has none goes last, as if it were the oldest.
                const x = if (a.started == std.math.maxInt(i64)) std.math.minInt(i64) else a.started;
                const y = if (b.started == std.math.maxInt(i64)) std.math.minInt(i64) else b.started;
                if (x != y) return (x < y) == o.rising;
            } else if (a.rank != b.rank) return (a.rank < b.rank) == o.rising;
            const c = std.ascii.orderIgnoreCase(a.name, b.name);
            return if (c != .eq) c == .lt else a.id < b.id;
        }
    };

    /// Makes the rows again, in the order they were last sorted.
    pub fn fill(app: *App) error{OutOfMemory}!void {
        app.rows.clearRetainingCapacity();
        app.dropped = app.model.dropped;
        var arena: std.heap.ArenaAllocator = .init(app.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const o: Order = .{ .by = app.sorting(), .rising = app.rising, .look = app.eyes() };
        var f: columns.Filter = .of(app.query.text());
        f.knowUsers(app.model.procs.items);
        f.forgive(o.look, app.model.procs.items, app.model.apps.items);
        const all = f.count == 0;

        var procs: std.ArrayList(*Item) = .empty;
        for (app.model.procs.items) |p| if (app.there(p)) try procs.append(a, p);
        std.mem.sort(*Item, procs.items, o, Order.before);
        if (app.mode == .processes) {
            for (procs.items) |p| if (f.matches(o.look, p)) try app.rows.append(app.gpa, .{ .item = p });
            return;
        }
        var apps: std.ArrayList(*Item) = .empty;
        // The desktop is always there, but may have nothing running.
        for (app.model.apps.items) |i| if (app.there(i) and i.of == 0 and (if (i.kind.bare()) o.by == .mem and o.look.part(i, .mem) > 0 else i.parts > 0 or app.pin != null)) try apps.append(a, i);
        std.mem.sort(*Item, apps.items, o, Order.before);
        if (app.mode == .apps) {
            for (apps.items) |i| {
                const mine = f.matches(o.look, i);
                if (i.kind.bare()) {
                    try app.partsOf(a, i, mine, &f, o);
                    continue;
                }
                var under: u32 = 0;
                var hits: u32 = 0;
                for (procs.items) |p| if (p.app == i) {
                    under += 1;
                    hits += @intFromBool(f.matches(o.look, p));
                };
                if (!mine and hits == 0) continue;
                const open = under > 1 and (app.open.contains(i.id) or (!all and !mine));
                try app.rows.append(app.gpa, .{ .item = i, .under = if (under > 1) under else 0, .open = open });
                if (open) for (procs.items) |p| if (p.app == i and (mine or f.matches(o.look, p))) try app.rows.append(app.gpa, .{ .item = p, .depth = 1 });
            }
            return;
        }
        // The tree: each app's first processes, and what they started.
        var by: std.AutoHashMapUnmanaged(u32, *Item) = .empty;
        for (procs.items) |p| try by.put(a, p.pid, p);
        const under: Under = try .of(a, procs.items);
        for (apps.items) |i| for (procs.items) |p| {
            if (p.app != i) continue;
            if (by.get(p.parent)) |q| if (q.app == i and q != p) continue;
            try app.branch(a, p, &under, &f, o.look);
        };
    }

    /// The row of memory that is no app's, and what is in it.
    fn partsOf(app: *App, a: std.mem.Allocator, i: *Item, mine: bool, f: *const columns.Filter, o: Order) error{OutOfMemory}!void {
        var in: std.ArrayList(*Item) = .empty;
        var hits: usize = 0;
        for (app.model.apps.items) |p| if (p.of == i.id and app.there(p) and o.look.part(p, .mem) > 0) {
            try in.append(a, p);
            hits += @intFromBool(f.matches(o.look, p));
        };
        if (!mine and hits == 0) return;
        std.mem.sort(*Item, in.items, o, Order.before);
        const open = in.items.len > 0 and (app.open.contains(i.id) or !mine);
        try app.rows.append(app.gpa, .{ .item = i, .under = @intCast(in.items.len), .open = open });
        if (open) for (in.items) |p| if (mine or f.matches(o.look, p)) try app.rows.append(app.gpa, .{ .item = p, .depth = 1 });
    }

    /// Whom each process started, in the order of the list: looking through all of them for each one
    /// took a second with 20,000.
    const Under = struct {
        procs: []const *Item,
        /// The first one under a pid, and after each the next one under the same: places in `procs`.
        first: std.AutoHashMapUnmanaged(u32, u32) = .empty,
        next: []?u32,

        fn of(a: std.mem.Allocator, procs: []const *Item) error{OutOfMemory}!Under {
            var u: Under = .{ .procs = procs, .next = try a.alloc(?u32, procs.len) };
            var i: u32 = @intCast(procs.len);
            while (i > 0) {
                i -= 1;
                const got = try u.first.getOrPut(a, procs[i].parent);
                u.next[i] = if (got.found_existing) got.value_ptr.* else null;
                got.value_ptr.* = i;
            }
            return u;
        }
    };

    /// A process and all it started, however deep. Gives nothing where nothing fits the search.
    fn branch(app: *App, a: std.mem.Allocator, top: *Item, all_under: *const Under, f: *const columns.Filter, l: columns.Look) error{OutOfMemory}!void {
        const all = f.count == 0;
        // Those above the next one: each one's row, and which of its own comes next.
        const Above = struct { row: usize, next: ?u32, under: u32 = 0 };
        var path: std.ArrayList(Above) = .empty;
        var new: ?*Item = top;
        while (true) {
            if (new) |p| {
                try path.append(a, .{ .row = app.rows.items.len, .next = all_under.first.get(p.pid) });
                try app.rows.append(app.gpa, .{ .item = p, .depth = std.math.lossyCast(u16, path.items.len - 1), .open = !all or !app.shut.contains(p.id) });
                new = null;
            }
            const low = &path.items[path.items.len - 1];
            const row = app.rows.items[low.row];
            if (low.next) |i| {
                low.next = all_under.next[i];
                const q = all_under.procs[i];
                if (q.app != row.item.app or q == row.item) continue;
                low.under += 1;
                if (row.open) new = q;
                continue;
            }
            app.rows.items[low.row].under = low.under;
            if (!all and app.rows.items.len == low.row + 1 and !f.matches(l, row.item)) app.rows.items.len = low.row;
            _ = path.pop();
            if (path.items.len == 0) return;
        }
    }

    pub fn goTo(app: *App, p: Page) void {
        app.typing = false;
        app.menu = null;
        const was = app.page;
        app.page = p;
        if (was == p) return;
        if (was == .overview or was == .activity) app.home = was;
        if (was == .services) services.leave(app);
        if (p == .services) services.open(app);
        if (p == .startup) startup.open(app);
    }
    /// The page about the device behind a number.
    pub fn openDevice(app: *App, m: Metric) void {
        app.setMetric(m);
        app.scrolls.getPtr(.hardware).at = 0;
        app.goTo(.hardware);
    }
    /// The list, with that app picked in it.
    pub fn openApp(app: *App, id: u64, m: Metric) void {
        app.goTo(.activity);
        if (app.query.text().len > 0) app.clearQuery();
        app.setMetric(m);
        if (app.mode != .apps) app.setMode(.apps);
        app.pick(id);
        app.reveal = true;
    }
    /// How far the page is scrolled.
    pub fn scrolled(app: *App) *Scroll {
        return app.scrolls.getPtr(app.page);
    }
    /// The words being typed on this page.
    pub fn field(app: *App) *Field {
        return if (app.page == .services) &app.filter else &app.query;
    }

    pub fn setMetric(app: *App, m: Metric) void {
        if (app.metric == m) return;
        app.scrolls.getPtr(.hardware).at = 0;
        app.metric = m;
        app.sort_by = null;
        app.rising = false;
        app.scroll = 0;
        app.leader = 0;
        app.lead();
        app.sort();
    }

    pub fn setMode(app: *App, mode: Mode) void {
        if (app.mode == mode) return;
        app.mode = mode;
        app.scroll = 0;
        if (app.item()) |p| {
            if (mode == .apps) {
                // An app with only one has no row for it.
                if (p.app) |a| if (a.parts > 1) app.open.put(app.gpa, a.id, {}) catch {} else {
                    app.picked = a.id;
                };
            } else if (p.app == null) app.picked = null;
        }
        app.reveal = app.picked != null;
        app.sort();
    }

    pub fn sortBy(app: *App, c: Column) void {
        app.rising = if (app.sorting() == c and app.sort_by != null) !app.rising else c.rises();
        app.sort_by = c;
        app.scroll = 0;
        app.sort();
    }

    pub fn resetSort(app: *App) void {
        app.sort_by = null;
        app.rising = false;
        app.scroll = 0;
        app.sort();
    }

    /// The right button was pressed there. Whose row that is, the last picture says: a new second may
    /// have come since, or come before the next one, and another one may stand there.
    pub fn rightAt(app: *App, x: f32, y: f32) void {
        app.typing = false;
        const n = (y - app.seen_top) / app.row_height;
        const hit = app.list.contains(x, y) and n >= 0 and n < @as(f32, @floatFromInt(app.seen.items.len));
        const over = for (app.stuck[0..app.stuck_count]) |s| {
            if (y >= s.y and y < s.y + app.row_height) break s.id;
        } else null;
        app.right = .{ .at = .{ x, y }, .id = if (!hit) null else over orelse app.seen.items[@intFromFloat(n)] };
    }

    pub fn pick(app: *App, id: ?u64) void {
        app.picked = id;
    }

    /// Shows second `t`, or now again.
    pub fn pinAt(app: *App, t: ?u64) void {
        const m = &app.model;
        if (t) |x| {
            const to = std.math.clamp(x, @min(m.now, m.oldest()), m.now);
            if (app.held == null) app.held = m.now;
            app.pin = to;
            // The picture goes along when a step leads out of it.
            if (to > app.held.?) app.held = to;
            const first = app.held.? -| (app.range.seconds() - 1);
            if (to < first) app.held = to + app.range.seconds() - 1;
            m.lookAt(to);
        } else {
            app.pin = null;
            app.held = null;
            m.lookNow();
        }
        if (app.item()) |i| if (!app.there(i)) {
            app.picked = null;
        };
        app.sort();
        if (app.page == .services) services.fill(app) catch {};
    }

    /// The second before the one shown, or after it, that something is known of.
    fn step(app: *App, back: bool) void {
        const m = &app.model;
        var t = app.at();
        while (if (back) t > m.oldest() else t < m.now) {
            t = if (back) t - 1 else t + 1;
            if (m.origin(t) != .none) return app.pinAt(t);
        }
        app.pinAt(app.at());
    }

    pub fn setRange(app: *App, r: Range) void {
        app.range = r;
        if (app.pin) |p| {
            app.held = app.model.now;
            app.pinAt(p);
        }
    }

    pub fn fold(app: *App, r: Row, want: ?bool) void {
        if (r.under == 0) return;
        const on = want orelse !r.open;
        if (on == r.open) return;
        const id = r.item.id;
        if (app.mode == .tree) {
            if (on) _ = app.shut.remove(id) else app.shut.put(app.gpa, id, {}) catch {};
        } else if (on) app.open.put(app.gpa, id, {}) catch {} else {
            _ = app.open.remove(id);
        }
        // What is picked stays in the list.
        if (!on) if (app.item()) |p| if (inside(app, p, r.item)) app.pick(id);
        app.fill() catch {};
    }

    fn inside(app: *const App, p: *const Item, of: *const Item) bool {
        if (app.mode == .apps) return p.app == of or p.of == of.id;
        var q = p;
        for (0..64) |_| {
            if (q.app != of.app or q == of) return false;
            if (q.parent == of.pid) return true;
            q = for (app.model.procs.items) |x| {
                if (x.pid == q.parent and app.there(x)) break x;
            } else return false;
        }
        return false;
    }

    /// Whether it can be closed here.
    pub fn closable(app: *const App, i: *const Item) bool {
        if (app.pin != null or !i.alive) return false;
        if (i.kind == .app) return true;
        // Of the background work, one process of the person's own, but not what holds the session.
        const a = i.app orelse return false;
        if (a.kind == .desktop or i.foreign) return false;
        for ([_][]const u8{ "systemd", "(sd-pam", "dbus-", "startplasma", "plasma_session", "ksmserver", "gnome-session", "Xwayland" }) |w| {
            if (std.mem.startsWith(u8, i.name, w)) return false;
        }
        return true;
    }

    pub fn askTo(app: *App, force: bool) void {
        app.askFor(app.item() orelse return, force);
    }
    pub fn askFor(app: *App, i: *const Item, force: bool) void {
        if (!app.closable(i)) return;
        // An app's first process is the app: nothing is left of it without that one.
        const to = if (i.app) |a| (if (a.pid == i.pid and a.alive) a else i) else i;
        const back = app.inspect.id;
        app.show(.{ .end = .{ .id = to.id, .force = force } });
        // A "no" leads back to it.
        app.inspect.id = back;
    }

    pub fn show(app: *App, d: ?Dialog) void {
        app.menu = null;
        app.dialog = d;
        app.dialog_at = 0;
        if (d == null or d.? != .inspect) {
            app.inspect.id = 0;
            app.inspect.look.clear();
            app.inspect.choosing = false;
        }
    }

    /// The question gives way to the window it was asked from; anything else just closes.
    pub fn closeDialog(app: *App) void {
        if (app.dialog != null and app.dialog.? == .end and app.inspect.id != 0) {
            app.dialog = .inspect;
        } else app.show(null);
    }

    // ── the window about one ────────────────────────────────────────────────────────────────

    pub fn inspectIt(app: *App, id: u64, tab: Tab) void {
        app.typing = false;
        if (app.model.byId(id)) |i| if (i.kind.bare()) return;
        app.show(.inspect);
        app.inspect.from = null;
        app.inspect.tab = tab;
        app.inspect.open = false;
        app.turnTo(id, 0);
    }

    fn turnTo(app: *App, id: u64, scroll: f32) void {
        const i = &app.inspect;
        i.id = id;
        i.scroll = scroll;
        // Until it is drawn; the last one's may be shorter.
        i.scroll_most = scroll;
        i.choosing = false;
        i.look.clear();
        i.order.clearRetainingCapacity();
        app.line() catch {};
    }

    /// Goes from an app into one of its processes.
    pub fn goInto(app: *App, id: u64) void {
        const i = &app.inspect;
        i.from = i.id;
        i.from_scroll = i.scroll;
        i.open = false;
        app.turnTo(id, 0);
    }
    /// And back, to where it was.
    pub fn goBack(app: *App) void {
        const i = &app.inspect;
        const to = i.from orelse return;
        i.from = null;
        i.tab = .overview;
        i.open = true;
        app.turnTo(to, i.from_scroll);
    }

    pub fn setTab(app: *App, t: Tab) void {
        const i = &app.inspect;
        i.choosing = false;
        if (i.tab == t) return;
        i.tab = t;
        i.scroll = 0;
        i.look.clear();
    }

    /// Whom the window shows.
    pub fn inspected(app: *const App) ?*Item {
        return app.model.byId(app.inspect.id);
    }

    /// The process an app is known by, or its only one; a process is that itself.
    pub fn main(app: *const App, i: *Item) ?*Item {
        if (i.app != null) return i;
        var some: ?*Item = null;
        for (app.model.procs.items) |p| if (p.app == i and app.there(p)) {
            if (p.pid == i.pid) return p;
            if (some == null) some = p;
        };
        return some;
    }

    /// An app's processes that are there.
    pub fn parts(app: *const App, i: *const Item) usize {
        if (i.app != null) return 1;
        var n: usize = 0;
        for (app.model.procs.items) |p| n += @intFromBool(p.app == i and app.there(p));
        return n;
    }

    /// Puts an app's processes in line: the ones there keep their places.
    fn line(app: *App) error{OutOfMemory}!void {
        const i = app.inspected() orelse return;
        const order = &app.inspect.order;
        var n: usize = 0;
        for (order.items) |id| {
            const p = app.model.byId(id) orelse continue;
            if (!app.there(p) or p.app != i) continue;
            order.items[n] = id;
            n += 1;
        }
        order.items.len = n;
        if (i.app != null) return;
        var known: std.AutoHashMapUnmanaged(u64, void) = .empty;
        defer known.deinit(app.gpa);
        for (order.items) |id| try known.put(app.gpa, id, {});
        for (app.model.procs.items) |p| {
            if (p.app != i or !app.there(p) or known.contains(p.id)) continue;
            try order.append(app.gpa, p.id);
        }
        // The busiest of the new ones first.
        std.mem.sort(u64, order.items[n..], app, struct {
            fn before(a: *App, x: u64, y: u64) bool {
                const px = a.model.byId(x).?;
                const py = a.model.byId(y).?;
                const vx = if (a.pin == null) px.calm[0] else px.then[0];
                const vy = if (a.pin == null) py.calm[0] else py.then[0];
                return if (vx != vy) vx > vy else px.pid < py.pid;
            }
        }.before);
    }

    /// What the page shows that is read for it alone.
    pub fn need(app: *const App) ?detail.Part {
        return switch (app.page) {
            .overview => .pc,
            .activity => null,
            .hardware => switch (app.metric) {
                .cpu => .cpu,
                .mem => .mem,
                .gpu => .gpu,
                .disk => .disk,
                .net => .net,
            },
            .services => .services,
            .startup => .startup,
        };
    }
    /// Never one of `Inspect.key`.
    fn pageKey(p: detail.Part) u64 {
        return (@as(u64, @backingInt(p)) + 1) * 2;
    }

    /// What has to be read: only what shows, and nothing of a second gone by.
    pub fn wants(app: *App) ?detail.Ask {
        const w = &app.inspect;
        if (w.id == 0) {
            const p = app.need() orelse return null;
            if (app.pin != null and (app.page == .overview or app.page == .hardware)) return null;
            app.pids.clearRetainingCapacity();
            if (p == .net) for (app.model.procs.items) |i| if (i.alive) app.pids.append(app.gpa, i.pid) catch return null;
            return .{ .key = pageKey(p), .pids = app.pids.items, .part = p };
        }
        if (app.pin != null) return null;
        const i = app.inspected() orelse return null;
        const first = app.main(i) orelse return null;
        app.pids.clearRetainingCapacity();
        app.pids.append(app.gpa, first.pid) catch return null;
        const part: detail.Part = switch (w.tab) {
            .overview => if (w.open and app.parts(i) == 1) .threads else .overview,
            .files => .files,
            .sockets => .sockets,
            .linux => .linux,
            .control => .control,
        };
        // In the order the model has them, which doesn't change.
        if (i.app == null) for (app.model.procs.items) |p| {
            if (p.app == i and p.alive and p != first) app.pids.append(app.gpa, p.pid) catch return null;
        };
        return .{ .key = w.key(), .pids = app.pids.items, .part = part };
    }

    /// Takes in what was read. `new` gets nothing back but its memory.
    pub fn learn(app: *App, new: *detail.Look) void {
        defer new.clear();
        const w = &app.inspect;
        const p = new.detail.part;
        if (!p.near() and new.key == pageKey(p)) {
            if (p == .startup and !app.startup.knows(new.detail.at)) return;
            const b = app.boards.getPtr(p);
            if (b.key == new.key) detail.follow(&b.detail, &new.detail, app.gpa) catch {};
            if (p == .services) services.keep(app, new) catch {};
            std.mem.swap(detail.Look, b, new);
            if (p == .services) services.learnt(app);
            return;
        }
        if (new.key != w.key()) return;
        if (w.look.key == new.key) detail.follow(&w.look.detail, &new.detail, app.gpa) catch {};
        std.mem.swap(detail.Look, &w.look, new);
    }

    /// What was read, once it is there; null for a second gone by.
    pub fn learnt(app: *const App) ?*const detail.Detail {
        const w = &app.inspect;
        return if (app.pin == null and w.look.key == w.key()) &w.look.detail else null;
    }

    /// The last look for the page, however old; null before the first.
    pub fn board(app: *const App) ?*const detail.Detail {
        const b = app.boards.getPtrConst(app.need() orelse return null);
        return if (b.key != 0) &b.detail else null;
    }

    /// Whether it can be held still from here: Watchtower itself couldn't wake up again.
    pub fn holdable(app: *const App, i: *const Item) bool {
        if (!app.closable(i)) return false;
        if (i.app != null) return i.pid != app.me;
        for (app.model.procs.items) |p| if (p.app == i and p.alive and p.pid != app.me) return true;
        return false;
    }

    /// Whether all of it is held still.
    pub fn isHeld(app: *const App, i: *const Item) bool {
        if (i.app != null) return i.state == .stopped;
        var any = false;
        for (app.model.procs.items) |p| if (p.app == i and p.alive and p.pid != app.me) {
            if (p.state != .stopped) return false;
            any = true;
        };
        return any;
    }

    pub fn ask(app: *App, what: stop.Change) void {
        const i = app.inspected() orelse return;
        if (if (what == .nice) !app.closable(i) else !app.holdable(i)) return;
        app.change = .{ .id = i.id, .what = what };
    }

    /// What came of it: shown at once, and said.
    pub fn changed(app: *App, c: Change, done: stop.Done) void {
        const i = app.model.byId(c.id) orelse return;
        if (done.did == 0) {
            if (done.refused > 0) app.say(6, "Linux didn’t let System Monitor change {s}.", .{i.name});
            return;
        }
        switch (c.what) {
            .pause, .wake => {
                const state: model_mod.State = if (c.what == .pause) .stopped else .sleeping;
                for (app.model.procs.items) |p| if ((p == i or p.app == i) and p.alive and p.pid != app.me) {
                    p.state = state;
                };
                if (i.app == null) i.state = state;
            },
            .nice => |n| {
                i.nice = n;
                if (app.inspect.id == c.id) app.inspect.look.detail.nice = n;
            },
        }
        if (done.refused > 0) return app.say(6, "Linux refused it for {d} of {d} processes.", .{ done.refused, done.refused + done.did });
        switch (c.what) {
            .pause => app.say(4, "{s} is suspended", .{i.name}),
            .wake => app.say(4, "{s} is running again", .{i.name}),
            .nice => |n| app.say(4, "{s} has priority {d} now", .{ i.name, n }),
        }
    }

    /// Puts what is on the clipboard into the search. Nowhere, when nobody types there any more.
    pub fn paste(app: *App, s: []const u8) void {
        if (!app.typing) return;
        app.field().paste(app.gpa, s);
        app.queryChanged();
    }
    /// Copies what is picked in the search, and takes it out with `cut`.
    pub fn copyPicked(app: *App, cut: bool) void {
        const f = app.field();
        if (f.picked().len == 0) return;
        app.copy(f.picked());
        if (!cut) return;
        f.put(app.gpa, "");
        app.queryChanged();
    }

    pub fn copy(app: *App, s: []const u8) void {
        app.clip.clearRetainingCapacity();
        app.clip.appendSlice(app.gpa, s) catch return;
        app.clip_asked = true;
        app.say(3, "Copied", .{});
    }

    pub fn yes(app: *App) void {
        const d = app.dialog orelse return;
        if (d == .unlock) {
            app.closeDialog();
            app.unlock_asked = true;
            return;
        }
        if (d == .service) {
            app.show(null);
            return services.begin(app, d.service);
        }
        if (d != .end) return;
        app.show(null);
        const i = app.model.byId(d.end.id) orelse return;
        app.end = d.end;
        app.ending = d.end;
        app.ending_at = app.model.now;
        app.say(6, "Closing {s} …", .{i.name});
    }

    /// Shows a few words at the bottom for `secs`.
    pub fn say(app: *App, secs: u64, comptime f: []const u8, args: anytype) void {
        var w: std.Io.Writer = .fixed(&app.note_buf);
        w.print(f, args) catch {};
        app.note = w.buffered();
        app.note_until = app.model.now + secs;
    }

    /// The keeper is somewhere else now.
    pub fn setRights(app: *App, to: Rights) void {
        if (to == app.rights) return;
        const was = app.rights;
        app.rights = to;
        switch (to) {
            .on => app.say(4, "Unlocked until you close System Monitor", .{}),
            .refused => app.say(5, "Still locked: no password was given", .{}),
            .missing => app.say(6, "This PC has no way to ask for your password (pkexec)", .{}),
            .off => if (was == .on) app.say(5, "Locked again: the helper has stopped", .{}),
            .asking => {},
        }
    }

    /// Hides the picture, and all that belongs to it, or shows it again.
    pub fn turnGraph(app: *App) void {
        app.settings.graph = !app.settings.graph;
        app.settings_changed = true;
        // Nobody points at it any more.
        if (!app.settings.graph and app.pin == null) app.held = null;
        app.reveal = app.picked != null;
    }

    pub fn setWarm(app: *App, w: look.Warm) void {
        app.settings.warm = w;
        app.settings_changed = true;
    }
    /// The other look; as the desktop's again when that is what it is.
    pub fn turnLook(app: *App) void {
        if (app.ours) return;
        const want = !app.isDark();
        app.settings.dark = if (want == app.desk.dark) null else want;
        app.settings_changed = true;
    }

    /// A key for what is being typed. False: not one of the field's.
    pub fn fieldKey(app: *App, k: *const zui.input.KeyEvent) bool {
        const f = app.field();
        const was = f.changes;
        if (!zui.runner.fieldKey(f, app.gpa, k)) return false;
        if (f.changes != was) app.queryChanged();
        return true;
    }
    pub fn queryChanged(app: *App) void {
        if (app.page != .activity) {
            app.scrolled().at = 0;
            if (app.page == .services) services.fill(app) catch {};
            return;
        }
        app.scroll = 0;
        app.sort();
    }
    pub fn clearQuery(app: *App) void {
        app.field().set(app.gpa, "", 0);
        app.queryChanged();
    }

    /// Whether what is dear to read is wanted now.
    pub fn wantsExtra(app: *const App) bool {
        if (app.export_asked != null and app.pin == null) return true;
        if (app.page != .activity) return false;
        if (app.chosen) |set| {
            var it = set.iterator();
            while (it.next()) |c| if (c.isExtra()) return true;
        }
        const f: columns.Filter = .of(app.query.text());
        return f.wantsExtra();
    }

    pub fn key(app: *App, k: Key) void {
        if (app.dialog) |d| {
            if (d == .inspect) return app.inspectKey(k);
            if (k == .escape) app.closeDialog();
            if (k == .enter) if (d.asks()) app.yes() else app.closeDialog();
            return;
        }
        if (app.menu != null) {
            if (k == .escape) app.menu = null;
            return;
        }
        if (app.page != .activity) switch (k) {
            .up, .down, .up_page, .down_page, .home, .end => {
                app.typing = false;
                const s = app.scrolled();
                const by_page = @max(60, s.body.h - 60);
                _ = slide(&s.at, switch (k) {
                    .up => -60,
                    .down => 60,
                    .up_page => -by_page,
                    .down_page => by_page,
                    .home => -s.at,
                    else => s.most,
                }, s.most);
                return;
            },
            // There is no list here to do it to.
            .enter, .delete => return,
            .left, .right, .space => if (app.page != .hardware and app.page != .overview) return,
            else => {},
        };
        switch (k) {
            .up, .down, .up_page, .down_page, .home, .end => {
                app.typing = false;
                const rows = app.rows.items;
                if (rows.len == 0) return;
                const here: ?usize = for (rows, 0..) |r, i| {
                    if (r.item.id == app.picked) break i;
                } else null;
                const page: usize = @max(1, @as(usize, @intFromFloat(@max(0, app.list.h / app.row_height))) -| 1);
                const bottom = rows.len - 1;
                const to = switch (k) {
                    .home => 0,
                    .end => bottom,
                    .up => (here orelse 1) -| 1,
                    .down => if (here) |i| @min(i + 1, bottom) else 0,
                    .up_page => (here orelse 0) -| page,
                    else => @min((here orelse 0) + page, bottom),
                };
                app.pick(rows[to].item.id);
                app.reveal = true;
            },
            .left, .right => {
                const row = for (app.rows.items) |r| {
                    if (r.item.id == app.picked and app.page == .activity) break r;
                } else {
                    app.step(k == .left);
                    return;
                };
                if (app.pin != null and row.under == 0 and row.depth == 0) return app.step(k == .left);
                if (k == .left and (row.under == 0 or !row.open) and row.depth > 0) {
                    // Out to the one it is under.
                    var i = app.rows.items.len;
                    var found = false;
                    while (i > 0) {
                        i -= 1;
                        const r = app.rows.items[i];
                        if (r.item == row.item) found = true;
                        if (found and r.depth < row.depth) {
                            app.pick(r.item.id);
                            app.reveal = true;
                            return;
                        }
                    }
                } else app.fold(row, k == .right);
            },
            .enter => if (app.item()) |i| app.inspectIt(i.id, .overview),
            .escape => if (app.typing or app.field().text().len > 0) {
                app.typing = false;
                if (app.field().text().len > 0) app.clearQuery();
            } else if (app.pin != null) app.pinAt(null) else if (app.page == .activity) app.pick(null) else if (app.page != .overview) app.goTo(app.home),
            .delete => app.askTo(false),
            .space => app.pinAt(if (app.pin == null) app.model.now else null),
            .find => {
                if (app.page != .services) app.goTo(.activity);
                app.typing = true;
            },
            .look => app.turnLook(),
            .graph => if (app.page == .activity) app.turnGraph(),
            .help => app.show(.help),
        }
    }

    fn inspectKey(app: *App, k: Key) void {
        const w = &app.inspect;
        const tab = @backingInt(w.tab);
        const page = @max(60, w.body.h - 60);
        const by: f32 = switch (k) {
            .escape => {
                if (w.choosing) w.choosing = false else app.closeDialog();
                return;
            },
            .left => return if (tab > 0) app.setTab(@fromBackingInt(tab - 1)),
            .right => return if (tab + 1 < std.enums.values(Tab).len) app.setTab(@fromBackingInt(tab + 1)),
            .up => -60,
            .down => 60,
            .up_page => -page,
            .down_page => page,
            .home => -w.scroll,
            .end => w.scroll_most,
            else => return,
        };
        _ = slide(&w.scroll, by, w.scroll_most);
    }

    /// The wheel, in logical pixels. True if something took it.
    pub fn wheel(app: *App, x: f32, y: f32, dx: f32, dy: f32) bool {
        if (app.dialog) |d| {
            const w = &app.inspect;
            if (d != .inspect or w.choosing or !w.body.contains(x, y)) return false;
            return slide(&w.scroll, dy, w.scroll_most);
        }
        if (app.menu != null) {
            if (!app.menu_rect.contains(x, y)) return false;
            return slide(&app.menu_scroll, dy, app.menu_most);
        }
        if (app.page != .activity) {
            const s = app.scrolled();
            return s.body.contains(x, y) and slide(&s.at, dy, s.most);
        }
        if (!app.list.contains(x, y)) return false;
        const down = slide(&app.scroll, dy, app.scroll_most);
        return slide(&app.across, dx, app.across_most) or down;
    }

    fn slide(v: *f32, by: f32, most: f32) bool {
        const to = std.math.clamp(v.* + by, 0, most);
        if (to == v.*) return false;
        v.* = to;
        return true;
    }

    pub fn wall(app: *const App) i64 {
        return app.clock orelse @intCast(sys.wallNs() / std.time.ns_per_s);
    }

    pub fn fmt(app: *App, comptime f: []const u8, args: anytype) []const u8 {
        const s = std.fmt.bufPrint(app.said[app.said_len..], f, args) catch return "";
        app.said_len += s.len;
        return s;
    }
    /// A copy that lasts as long as the frame.
    pub fn hold(app: *App, s: []const u8) []const u8 {
        return app.fmt("{s}", .{s});
    }

    /// The picture's newest second.
    pub fn last(app: *const App) u64 {
        return app.held orelse app.model.now;
    }

    /// Works out what the picture shows, if anything of it changed.
    pub fn trace(app: *App) *const Series {
        const s = &app.series;
        const m = &app.model;
        const w = app.who();
        const end = app.last();
        var h: std.hash.Wyhash = .init(0);
        h.update(std.mem.asBytes(&[_]u64{ end, m.now, if (w) |i| i.id else 0, @backingInt(app.metric), @backingInt(app.range), app.pin orelse 0, @intFromBool(m.gpu_shares), @intFromBool(m.net_shares) }));
        const now = h.final() | 1;
        if (now == s.key) return s;
        s.* = .{ .key = now, .each = app.range.step() };
        const each = s.each;
        const full = app.range.seconds() / each;
        const first_known = m.oldest();
        // A longer range starts with the minute there is, and grows.
        const steps: u32 = if (each == 1) full else @intCast(std.math.clamp(end / each - @min(end, first_known) / each + 1, @min(full, 60 / each + 1), full));
        s.steps = steps;
        const from = (end / each + 1) * each -| steps * each;
        const long: usize = @intCast(end + 1 - @min(from, end));
        const one = app.scratch[0..long];
        if (w) |i| m.trace(i, app.metric, from, one) else @memset(one, 0);
        for (0..steps) |k| {
            const at_ = (end / each + 1 + k) * each -| steps * each;
            if (end / each + 1 + k < steps) {
                s.blank = @intCast(k + 1);
                continue;
            }
            var best: f32 = std.math.nan(f32);
            for (at_..@min(at_ + each, end + 1)) |t| {
                const v = m.total(app.metric, t);
                if (std.math.isNan(v)) continue;
                // The pinned second shows itself, not a higher one beside it.
                if (std.math.isNan(best) or (v >= best and app.pin != s.seconds[k]) or app.pin == t) {
                    best = v;
                    s.seconds[k] = t;
                }
            }
            if (std.math.isNan(best)) {
                if (s.blank == k) s.blank = @intCast(k + 1) else s.all[k] = best;
                continue;
            }
            s.all[k] = best;
            // Nobody is named when no app's was recorded: that isn't 0.
            const v = if (w == null and m.origin(s.seconds[k]) == .recorded) std.math.nan(f32) else one[@intCast(s.seconds[k] - from)];
            s.one[k] = if (std.math.isNan(v)) v else @min(v, best);
        }
        // From every second, not from what the steps show.
        var sum: f64 = 0;
        var n: f64 = 0;
        for (@max(1, from)..end + 1) |t| {
            const v = m.total(app.metric, t);
            if (std.math.isNan(v)) continue;
            sum += v;
            n += 1;
            if (std.math.isNan(s.peak) or v >= s.peak) {
                s.peak = v;
                s.peak_at = t;
            }
        }
        if (n > 0) s.mean = @floatCast(sum / n);
        s.most = topOf(app, if (std.math.isNan(s.peak)) 0 else s.peak);
        return s;
    }
};

/// What the top of the picture stands for.
fn topOf(app: *const App, peak: f32) f32 {
    switch (app.metric) {
        .cpu, .gpu => return 100,
        .mem => return @max(1, app.model.machine.installed),
        .disk, .net => {
            var t: f32 = if (app.metric == .disk) 10 else 2;
            while (t < peak * 1.02 and t < 50000) {
                // 1, 2, 5, 10, …
                const lead_ = t / std.math.pow(f32, 10, @floor(@log10(t) + 0.001));
                t *= if (lead_ > 1.5 and lead_ < 3) 2.5 else 2;
            }
            return @round(t);
        },
    }
}

test "the first few, the most first, whatever order they come in" {
    var items: [6]Item = undefined;
    const much = [_]f32{ 2, 9, 2, 0, 7, 8 };
    var f: First(3) = .{};
    for (&items, much, 0..) |*i, v, n| {
        f.add(i, v);
        try std.testing.expectEqual(@min(3, n + 1), f.count);
    }
    try std.testing.expectEqualSlices(*Item, &.{ &items[1], &items[5], &items[4] }, &f.items);
    // Of two alike the earlier one stays.
    f = .{};
    for (items[0..3], much[0..3]) |*i, v| f.add(i, v);
    try std.testing.expectEqualSlices(*Item, &.{ &items[1], &items[0], &items[2] }, &f.items);
}
