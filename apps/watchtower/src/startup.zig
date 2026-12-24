//! The page "Startup": the apps that open when the person logs in, with a switch for each.

const std = @import("std");
const zui = @import("zui");
const app_mod = @import("app.zig");
const autostart = @import("autostart.zig");
const flow = @import("flow.zig");
const listing = @import("listing.zig");
const look = @import("look.zig");
const model_mod = @import("model.zig");
const page = @import("page.zig");
const table = @import("table.zig");
const view_mod = @import("view.zig");
const words = @import("words.zig");

const App = app_mod.App;
const Entry = autostart.Entry;
const Track = zui.motion.Track;
const put = look.put;
const style = look.style;

/// What the page keeps from one look to the next.
pub const Switches = struct {
    /// Where the knobs are, by the app's `idOf`.
    knobs: std.AutoHashMapUnmanaged(u64, Track) = .empty,
    /// Switched, and not yet written: `write`.
    asked: std.ArrayList(u64) = .empty,
    /// When something was last written: an older look doesn't know of it.
    written: u64 = 0,

    pub fn deinit(s: *Switches, gpa: std.mem.Allocator) void {
        s.knobs.deinit(gpa);
        s.asked.deinit(gpa);
    }
    /// Whether a look taken at `at` tells how things are.
    pub fn knows(s: *const Switches, at: u64) bool {
        return s.asked.items.len == 0 and at >= s.written;
    }
};

/// The page opens: the knobs are where they belong.
pub fn open(app: *App) void {
    app.startup.knobs.clearRetainingCapacity();
}

fn idOf(e: *const Entry) u64 {
    return std.hash.Wyhash.hash(0, e.file);
}
fn all(app: *const App) []Entry {
    return app.boards.getPtrConst(.startup).detail.startup;
}

fn flip(app: *App, e: *Entry) void {
    const s = &app.startup;
    const id = idOf(e);
    // There and back again: nothing to write.
    if (std.mem.findScalar(u64, s.asked.items, id)) |i| {
        _ = s.asked.swapRemove(i);
    } else s.asked.append(app.gpa, id) catch return;
    e.on = !e.on;
}

/// Puts what was switched into the person's folder. What can't be written goes back. True when
/// there was something.
pub fn write(app: *App, to: *const autostart.Folders) bool {
    const s = &app.startup;
    if (s.asked.items.len == 0) return false;
    defer s.asked.clearRetainingCapacity();
    for (s.asked.items) |id| for (all(app)) |*e| if (idOf(e) == id) {
        to.set(app.gpa, e.file, e.on) catch {
            app.say(6, "{s} couldn’t be switched {s}.", .{ e.name, if (e.on) "on" else "off" });
            e.on = !e.on;
        };
    };
    return true;
}

/// Whether an app or a process outside of any app is what this entry starts: by the app's name, or
/// by the program that runs.
fn starts(app: *const App, e: *const Entry, i: *const model_mod.Item) bool {
    if (i.app == null) {
        if (std.ascii.eqlIgnoreCase(i.name, e.name)) return true;
        for (app.model.procs.items) |p| if (p.app == i and app.there(p) and runsIt(p, e)) return true;
        return false;
    }
    return runsIt(i, e);
}
fn runsIt(p: *const model_mod.Item, e: *const Entry) bool {
    return e.program.len > 0 and !p.foreign and std.mem.eql(u8, autostart.programOf(p.cmd), e.program);
}

/// What the model knows of the entries for which `on` holds: their memory now or at the pinned
/// second, each app and process once. NaN when none is there.
fn memoryOf(app: *const App, list: []const Entry, only_on: bool) f32 {
    var sum = std.math.nan(f32);
    for ([_][]const *model_mod.Item{ app.model.apps.items, app.model.procs.items }) |items| for (items) |i| {
        // An app as a whole; of the desktop and the background each process for itself.
        const counts = app.there(i) and if (i.app) |a| a.kind != .app else i.kind == .app and (i.parts > 0 or app.pin != null);
        if (!counts) continue;
        for (list) |*e| if ((e.on or !only_on) and starts(app, e, i)) {
            const v = app.eyes().part(i, .mem);
            sum = (if (std.math.isNan(sum)) 0 else sum) + if (std.math.isNan(v)) 0 else v;
            break;
        };
    };
    return sum;
}

/// Of all that are switched on and running.
pub fn memoryOfAll(app: *const App) f32 {
    const sum = memoryOf(app, all(app), true);
    return if (std.math.isNan(sum)) 0 else sum;
}

pub fn view(ui: *zui.Ui, app: *App, pal: *const look.Pal, W: f32, H: f32) void {
    const known = app.boards.getPtrConst(.startup).key != 0;
    const boot = app.boards.getPtrConst(.startup).detail.boot;
    const list = all(app);
    const then = app.pin != null;
    var b: page.Body = .still(ui, app, pal, W, view_mod.bar_height, H);
    b.heading("Startup", "Choose which apps open when you log in.");
    b.y += 3;
    var on: usize = 0;
    for (list) |e| on += @intFromBool(e.on);
    var n: [24]u8 = undefined;
    b.specs(&.{
        .{ "Enabled", if (known) app.fmt("{d} of {d}", .{ on, list.len }) else "—" },
        .{ if (then) "Memory then" else "Memory now", app.hold(if (known) words.amount(.mem, memoryOfAll(app), &n) else "—") },
        .{ "Last boot", if (boot > 0) app.fmt("{d:.1} s", .{@as(f64, @floatFromInt(boot)) / 1000}) else "—" },
    });
    b.y += 15;
    var t: listing.Listing = .begin(&b, W, H, .{ "Application", "Memory", if (then) "Then" else "Now", "At login" });
    const sight = t.sight(list.len);
    for (list[sight[0]..sight[1]], sight[0]..) |*e, i| {
        const id = idOf(e);
        const r = t.row(i);
        const mid = r.y + 26;
        const over = flow.touch(&t.rows, "startup", id, r);
        // A little more than one sees, so it is easy to hit.
        const s: zui.draw.Rect = .{ .x = t.ends[2] - 34, .y = mid - 10, .w = 34, .h = 20 };
        const press = flow.touch(&t.rows, "startup switch", id, .{ .x = s.x - 8, .y = s.y - 8, .w = s.w + 14, .h = s.h + 16 });
        if (press.hit) {
            flip(app, e);
            ui.refresh();
        }

        t.ground(r, "startup", id, over.over or press.over);
        const it: model_mod.Item = .{ .id = id, .name = e.name, .icon = e.icon };
        table.icon(ui, app, pal, &it, t.left, mid, 21);
        _ = put(ui, style(.medium, 13), e.name, t.left + 30, mid, .left, t.room - 30, pal.ink);
        const memory = memoryOf(app, list[i..][0..1], false);
        const here = !std.math.isNan(memory);
        _ = put(ui, style(.text, 13), app.hold(words.amount(.mem, memory, &n)), t.ends[0], mid, .right, null, pal.txt);
        _ = put(ui, style(.text, 13), if (here) "Running" else if (app.recorded()) "—" else "Not running", t.ends[1], mid, .right, null, if (here) pal.good else pal.sub);
        knob(ui, app, pal, s, id, e.on, press.over);
    }
    if (known and list.len == 0) t.nothing("No apps open when you log in.");
    t.end(list.len);
}

/// A switch in `r`, 34 × 20, which slides. `id` is no other one's.
pub fn knob(ui: *zui.Ui, app: *App, pal: *const look.Pal, r: zui.draw.Rect, id: u64, on: bool, lit: bool) void {
    const to: f64 = @floatFromInt(@intFromBool(on));
    const at: f32 = blk: {
        const got = app.startup.knobs.getOrPut(app.gpa, id) catch break :blk @floatCast(to);
        const track = got.value_ptr;
        if (!got.found_existing) track.* = Track.init(to, .{}) catch unreachable;
        if (track.target != to) {
            if (ui.motion) track.tween(to, zui.motion.ms(120), .ease_out, ui.eventTime()) catch {} else track.jump(to) catch {};
        }
        break :blk ui.follow(track).value;
    };
    const ground = pal.track.mix(pal.cool, at);
    look.box(ui, r, .{ .radius = 10, .exponent = zui.draw.circle_exponent, .fill = if (lit) ground.mix(pal.ink, 0.08) else ground });
    look.circle(ui, r.x + 10 + (r.w - 20) * at, r.y + 10, 7, .hex(0xffffff));
}
