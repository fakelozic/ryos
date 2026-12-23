//! The page "Services": what runs in the background, and a button to stop or start each.

const std = @import("std");
const zui = @import("zui");
const app_mod = @import("app.zig");
const look = @import("look.zig");
const page = @import("page.zig");
const flow = @import("flow.zig");
const table = @import("table.zig");
const listing = @import("listing.zig");
const units = @import("units.zig");
const detail = @import("detail.zig");
const model_mod = @import("model.zig");
const view_mod = @import("view.zig");

const App = app_mod.App;
const Service = units.Service;
const put = look.put;
const style = look.style;
const second = std.time.ns_per_s;

/// What the person asked for, until it has come about.
pub const Doing = struct {
    order: units.Order,
    /// When Linux took the order, in the frames' clock. Null: that may take a password first.
    told: ?u64 = null,
};

pub const Row = struct {
    /// Its place in what was read.
    at: usize,
    /// Its first process, or 0.
    pid: u32,
};

/// What the page keeps from one look to the next.
pub const List = struct {
    /// Every service's `id`, in the order they stand in: that of the first look since the page was
    /// opened. New ones come last.
    order: std.ArrayList(u64) = .empty,
    /// Those that fit the search.
    rows: std.ArrayList(Row) = .empty,
    /// The page was opened: the next look puts them in order again.
    opened: bool = false,
    /// The second it was opened in.
    since: u64 = 0,
    doing: ?Doing = null,

    pub fn deinit(l: *List, gpa: std.mem.Allocator) void {
        l.order.deinit(gpa);
        l.rows.deinit(gpa);
    }
};

/// The page opens.
pub fn open(app: *App) void {
    const l = &app.services;
    l.order.clearRetainingCapacity();
    l.opened = true;
    l.since = app.model.now;
    fill(app) catch {};
}
/// Another one does.
pub fn leave(app: *App) void {
    // Nobody looks any more at what comes of it. While the password is asked for, it isn't over.
    if (app.services.doing) |d| if (d.told != null) {
        app.services.doing = null;
    };
}

fn all(app: *const App) []Service {
    return app.boards.getPtrConst(.services).detail.services;
}
fn find(app: *const App, id: u64) ?*const Service {
    for (all(app)) |*s| if (s.id() == id) return s;
    return null;
}

/// The oldest process of each service. Some put their processes into groups of their own below the
/// service's: those count where there is no other.
const First = struct { deep: bool, started: i64, pid: u32 };
const Firsts = std.AutoHashMapUnmanaged(u64, First);

fn firsts(app: *const App, a: std.mem.Allocator) error{OutOfMemory}!Firsts {
    var out: Firsts = .empty;
    for (app.model.procs.items) |p| {
        if (!app.there(p)) continue;
        const s, const deep = serviceOf(p.group) orelse continue;
        // Another person's session has services of the same names.
        if (s.mine and p.foreign) continue;
        const x: First = .{ .deep = deep, .started = p.started, .pid = p.pid };
        const e = try out.getOrPut(a, s.id());
        if (e.found_existing) {
            const y = e.value_ptr.*;
            const older = if (x.deep != y.deep) y.deep else if (x.started != y.started) x.started < y.started else x.pid < y.pid;
            if (!older) continue;
        }
        e.value_ptr.* = x;
    }
    return out;
}

/// The service a control group belongs to, and whether the group is one below it.
fn serviceOf(group: []const u8) ?struct { Service, bool } {
    var mine = false;
    var found: ?struct { Service, bool } = null;
    var parts = std.mem.tokenizeScalar(u8, group, '/');
    while (parts.next()) |p| {
        if (found) |*f| f[1] = true;
        const name = std.mem.cutSuffix(u8, p, ".service") orelse continue;
        found = .{ .{ .name = name, .state = .running, .mine = mine }, false };
        if (std.mem.startsWith(u8, name, "user@")) mine = true;
    }
    return found;
}

/// Makes the rows again. Each keeps its place.
pub fn fill(app: *App) error{OutOfMemory}!void {
    const l = &app.services;
    l.rows.clearRetainingCapacity();
    var arena: std.heap.ArenaAllocator = .init(app.gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const list = all(app);
    var places: std.AutoArrayHashMapUnmanaged(u64, usize) = .empty;
    try places.ensureTotalCapacity(a, list.len);
    for (list, 0..) |*s, i| places.putAssumeCapacity(s.id(), i);
    var n: usize = 0;
    var there: std.AutoHashMapUnmanaged(u64, void) = .empty;
    for (l.order.items) |id| if (places.contains(id)) {
        try there.put(a, id, {});
        l.order.items[n] = id;
        n += 1;
    };
    l.order.items.len = n;
    for (places.keys()) |id| if (!there.contains(id)) try l.order.append(app.gpa, id);

    const pids = try firsts(app, a);
    for (l.order.items) |id| {
        const at = places.get(id).?;
        const pid = if (pids.get(id)) |f| f.pid else 0;
        if (fits(&list[at], pid, app.filter.words.items)) try l.rows.append(app.gpa, .{ .at = at, .pid = pid });
    }
}

/// Every word of the search is in its name or what it is, or its number begins with it. `state:run`
/// and `pid:81` ask for one of them, as on the first page.
fn fits(s: *const Service, pid: u32, words: []const u8) bool {
    var b: [12]u8 = undefined;
    const number = if (pid == 0) "" else std.fmt.bufPrint(&b, "{d}", .{pid}) catch "";
    var it = std.mem.tokenizeAny(u8, words, " \t");
    while (it.next()) |w| {
        if (std.mem.findScalar(u8, w, ':')) |i| {
            const rest = w[i + 1 ..];
            const is = struct {
                fn is(x: []const u8, name: []const u8) bool {
                    return std.ascii.eqlIgnoreCase(x, name);
                }
            }.is;
            const in: ?[]const u8 = if (is(w[0..i], "state") or is(w[0..i], "status")) s.state.words() else if (is(w[0..i], "name")) s.name else null;
            if (in) |x| {
                if (std.ascii.findIgnoreCase(x, rest) == null) return false;
                continue;
            }
            if (is(w[0..i], "pid")) {
                if (!std.mem.startsWith(u8, number, rest)) return false;
                continue;
            }
        }
        if (std.ascii.findIgnoreCase(s.name, w) == null and std.ascii.findIgnoreCase(s.words, w) == null and !std.mem.startsWith(u8, number, w)) return false;
    }
    return true;
}

/// Before `new` takes the place of the last look: what it doesn't name any more has stopped, and
/// keeps its row while the page is open. Of a bus that didn't answer nothing is known: all of it
/// stays as it was.
pub fn keep(app: *const App, new: *detail.Look) error{OutOfMemory}!void {
    const l = &app.services;
    if (app.page != .services) return;
    const a = new.arena.allocator();
    const d = &new.detail;
    var have: std.AutoHashMapUnmanaged(u64, void) = .empty;
    for (d.services) |*s| try have.put(a, s.id(), {});
    var out: std.ArrayList(Service) = .empty;
    try out.appendSlice(a, d.services);
    for (all(app)) |*s| {
        const silent = d.silent[@intFromBool(s.mine)];
        const asked = l.doing != null and l.doing.?.order.id() == s.id();
        if (have.contains(s.id()) or (l.opened and !silent and !asked)) continue;
        try out.append(a, .{ .name = try a.dupe(u8, s.name), .words = try a.dupe(u8, s.words), .state = if (silent) s.state else .stopped, .mine = s.mine });
    }
    d.services = out.items;
}

/// A new look is there.
pub fn learnt(app: *App) void {
    if (app.page != .services) return;
    if (app.services.opened) {
        app.services.opened = false;
        app.services.order.clearRetainingCapacity();
    }
    settle(app);
    // It has stopped by itself: there is nothing left to ask.
    if (app.dialog) |d| if (d == .service) {
        const s = find(app, d.service.id());
        if (s == null or !stoppable(s.?)) app.closeDialog();
    };
    fill(app) catch {};
}

fn stoppable(s: *const Service) bool {
    return s.state == .running or s.state == .starting;
}

/// The button of a row.
fn press(app: *App, s: *const Service) void {
    const stop = stoppable(s);
    const o = units.Order.of(s, !stop) orelse return;
    if (stop) app.show(.{ .service = o }) else begin(app, o);
}

/// The order goes out; `main.zig` passes it on.
pub fn begin(app: *App, o: units.Order) void {
    if (app.services.doing != null) return;
    app.services.doing = .{ .order = o };
    app.order_asked = o;
}

/// What Linux said to it, at `now` in the frames' clock.
pub fn served(app: *App, came: units.Outcome, now: u64) void {
    const l = &app.services;
    const d = if (l.doing) |*d| d else return;
    const o = &d.order;
    switch (came) {
        .done => if (app.page == .services) {
            // Over when it shows.
            d.told = now;
            app.again_asked = true;
            return;
        } else app.say(4, "{s} was told to {s}", .{ o.name(), if (o.start) "start" else "stop" }),
        .refused => app.say(6, "Linux didn’t let Watchtower {s} {s}.", .{ if (o.start) "start" else "stop", o.name() }),
        .failed => app.say(6, "{s} couldn’t be {s}.", .{ o.name(), if (o.start) "started" else "stopped" }),
    }
    l.doing = null;
}

/// Whether what was asked for has come about.
fn settle(app: *App) void {
    const l = &app.services;
    const d = l.doing orelse return;
    const told = d.told orelse return;
    const at = app.boards.getPtrConst(.services).detail.at;
    if (at < told) return;
    const name = d.order.name();
    const state: units.State = if (find(app, d.order.id())) |s| s.state else .stopped;
    const late = at - told > 10 * second;
    if (d.order.start) switch (state) {
        // One that can't live is gone again at once, and one just told hasn't begun.
        else => if (at - told < second / 2) return else switch (state) {
            .running => app.say(4, "{s} has started", .{name}),
            .failed, .stopped => app.say(6, "{s} stopped again at once.", .{name}),
            .starting, .stopping => if (late) app.say(6, "{s} is still starting", .{name}) else return,
        },
    } else switch (state) {
        .stopped, .failed => app.say(4, "{s} has stopped", .{name}),
        else => if (late) app.say(6, "{s} is still running", .{name}) else return,
    }
    l.doing = null;
}

/// One more second.
pub fn tick(app: *App) void {
    if (app.page != .services) return;
    if (app.services.doing) |d| if (d.told != null) {
        app.again_asked = true;
    };
    // Its processes may be others now.
    fill(app) catch {};
}

pub fn view(ui: *zui.Ui, app: *App, pal: *const look.Pal, W: f32, H: f32) void {
    const l = &app.services;
    var b: page.Body = .still(ui, app, pal, W, view_mod.bar_height, H);
    b.heading("Services", "Manage background services on this computer.");
    _ = table.search(ui, app, pal, W, "Search by service, name or PID", b.x, b.right, b.y + 26);
    b.y += 62;
    var t: listing.Listing = .begin(&b, W, H, .{ "Service", "PID", "State", "Action" });
    const list = all(app);
    const sight = t.sight(l.rows.items.len);
    var hit: ?*const Service = null;
    for (sight[0]..sight[1]) |i| {
        const row = l.rows.items[i];
        const s = &list[row.at];
        const id = s.id();
        const r = t.row(i);
        const mid = r.y + 26;
        const on = flow.touch(&t.rows, "service", id, r);
        if (on.held and app.typing) {
            app.typing = false;
            ui.refresh();
        }

        const words: ?[]const u8 = if (app.pin != null or s.needed()) null else if (stoppable(s) or s.state == .stopping) "Stop" else "Start";
        const rests = l.doing != null or s.state == .stopping;
        var br: zui.draw.Rect = undefined;
        var button: flow.Touch = .{};
        if (words) |w| {
            const wide = @ceil(look.wide(ui, style(.medium, 12.5), w)) + 24;
            br = .{ .x = t.ends[2] - wide, .y = mid - 16, .w = wide, .h = 32 };
            if (!rests) button = flow.touch(&t.rows, "service button", id, br);
        }
        if (button.hit) hit = s;

        t.ground(r, "service", id, on.over or button.over);
        if (s.words.len > 0) {
            _ = put(ui, style(.medium, 13), s.name, t.left, r.y + 17, .left, t.room, pal.ink);
            _ = put(ui, style(.text, 12), s.words, t.left, r.y + 35, .left, t.room, pal.sub);
        } else _ = put(ui, style(.medium, 13), s.name, t.left, mid, .left, t.room, pal.ink);
        _ = put(ui, style(.text, 13), if (row.pid == 0) "—" else app.fmt("{d}", .{row.pid}), t.ends[0], mid, .right, null, pal.txt);
        const says = stateOf(app, s, row.pid);
        _ = put(ui, style(.text, 13), says[0], t.ends[1], mid, .right, null, switch (says[1]) {
            .good => pal.good,
            .bad => pal.bad,
            .quiet => pal.sub,
        });
        if (words) |w| {
            look.buttonFace(ui, pal, br, w, pal.txt, if (rests) .off else if (button.held) .held else if (button.over) .over else .calm);
        } else _ = put(ui, style(.text, 13), if (app.pin != null) "Pinned" else "Needed", t.ends[2], mid, .right, null, pal.sub);
    }
    if (l.rows.items.len == 0) {
        const known = app.boards.getPtrConst(.services).key != 0;
        if (list.len > 0) t.nothing("No matching services") else if (known) t.nothing("Linux didn’t name any services.") else if (app.model.now > l.since + 1) t.nothing("Reading …");
    }
    t.end(l.rows.items.len);
    if (hit) |s| {
        press(app, s);
        ui.refresh();
    }
}

/// Its state in a word, and how that is meant.
fn stateOf(app: *const App, s: *const Service, pid: u32) struct { []const u8, enum { good, bad, quiet } } {
    // Of a second gone by only the processes are known.
    if (app.pin != null) return if (pid != 0) .{ "Running", .good } else .{ "Stopped", .quiet };
    if (app.services.doing) |d| if (d.order.id() == s.id()) return .{ if (d.order.start) "Starting …" else "Stopping …", .quiet };
    return switch (s.state) {
        .running => .{ "Running", .good },
        .failed => .{ "Failed", .bad },
        .stopped => .{ "Stopped", .quiet },
        .starting => .{ "Starting …", .quiet },
        .stopping => .{ "Stopping …", .quiet },
    };
}

const testing = std.testing;

test "whose service a control group is" {
    const Case = struct { []const u8, []const u8, bool, bool };
    for ([_]Case{
        .{ "/system.slice/sshd.service", "sshd", false, false },
        .{ "/system.slice/system-getty.slice/getty@tty1.service", "getty@tty1", false, false },
        .{ "/system.slice/watcher.service/inner", "watcher", false, true },
        .{ "/user.slice/user-1000.slice/user@1000.service/init.scope", "user@1000", false, true },
        .{ "/user.slice/user-1000.slice/user@1000.service/session.slice/sound.service", "sound", true, false },
    }) |c| {
        const s, const deep = serviceOf(c[0]).?;
        try testing.expectEqualStrings(c[1], s.name);
        try testing.expectEqual(c[2], s.mine);
        try testing.expectEqual(c[3], deep);
    }
    try testing.expect(serviceOf("/user.slice/user-1000.slice/session-2.scope") == null);
    try testing.expect(serviceOf("") == null);
}

test "the search looks at names, what they are, and the start of the number" {
    const s: Service = .{ .name = "sound-server", .words = "All Sound", .state = .running };
    for ([_][]const u8{ "", "  ", "SOUND", "all server", "13", "all 13", "state:running", "State:run sound", "state:", "pid:13", "name:server" }) |w| try testing.expect(fits(&s, 135, w));
    for ([_][]const u8{ "35", "0", "all video", "state:failed", "pid:35", "name:all" }) |w| try testing.expect(!fits(&s, 135, w));
    try testing.expect(!fits(&s, 0, "0"));
}
