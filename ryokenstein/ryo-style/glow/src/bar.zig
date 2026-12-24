//! The panel: workspaces and memory; in the middle the ring that opens all apps, and the apps; what the PC
//! is doing and the time at the right; and at the very edge the strip that shows the desktop. With a dock
//! it is a thin bar at the top, and the ring and the apps are down there (dock.zig).

const std = @import("std");
const zui = @import("zui");
const kit = @import("kit.zig");
const look = @import("look.zig");
const clock = @import("clock.zig");
const hold = @import("hold.zig");
const memory = @import("memory.zig");
const internet = @import("internet.zig");
const tray = @import("tray.zig");
const app_mod = @import("app.zig");

const App = app_mod.App;
const Ui = zui.Ui;
const Rect = zui.draw.Rect;
const Color = zui.draw.Color;
const Track = zui.motion.Track;
const put = kit.put;
const style = kit.style;

/// How large everything is: on the panel, and on the thin bar.
const Dim = struct {
    high: f32,
    /// A button's ground, and from one sign to the next.
    button: f32,
    step: f32,
    /// A workspace's ground, and from one to the next.
    space: f32,
    spaces: f32,
    text: f32,
    clock: f32,
    tray: f32,

    const panel: Dim = .{ .high = look.high, .button = 32, .step = 34, .space = 28, .spaces = 30, .text = 15, .clock = 17, .tray = tray.icon };
    const thin: Dim = .{ .high = look.thin, .button = 26, .step = 32, .space = 26, .spaces = 28, .text = 14, .clock = 15, .tray = 18 };

    fn of(app: *const App) *const Dim {
        return if (app.docked()) &thin else &panel;
    }
    fn mid(d: *const Dim) f32 {
        return d.high / 2;
    }
    /// The ground of a button that begins at `x`.
    fn ground(d: *const Dim, x: f32, w: f32) Rect {
        return .{ .x = x, .y = (d.high - d.button) / 2, .w = w, .h = d.button };
    }
    fn sign(d: *const Dim, x: f32) Rect {
        return d.ground(x, d.step - 2);
    }
};

/// The ring, before the first app.
const ring_wide = 40;
/// Cells are so wide at most, and at least.
const cell_most = 40;
const cell_least = 22;

/// How much the panel says about memory.
const Says = enum(u8) { all, short, nothing };

pub const Cell = struct {
    id: []u8,
    x: Track = .{},
    /// 0: not there. It grows and shrinks around its middle.
    size: Track = .{},
    ground: Track = .{},
    /// The line at the edge: 0 none, 1 it is open, 2 it is in use.
    line: Track = .{},
    going: bool = false,
};

pub const Bar = struct {
    cells: std.ArrayList(Cell) = .empty,
    /// How wide a cell is now, and where the first one begins.
    cell: f32 = cell_most,
    first: f32 = 0,
    /// So many have room.
    fit: usize = 0,
    ring: Track = .{},
    drawn: bool = false,
    /// 1: solid. In between: on its way.
    solid: Track = .{},
    /// The app the mouse went down on, and whether it is in the hand since.
    grab: struct { id: u64 = 0, state: enum { none, pressed, lifted } = .none } = .{},
    /// Where buttons are, for the wheel, the right button and what opens at them.
    start: f32 = 0,
    memory: f32 = 0,
    clock: f32 = 0,
    sound: f32 = 0,
    net: f32 = 0,
    bell: f32 = 0,
    more: f32 = 0,
    clip: f32 = 0,
    /// Where the first of the background apps begins.
    kept: f32 = 0,
    /// The wheel's turns over the sound that were too small to count.
    turned: f32 = 0,

    pub fn deinit(b: *Bar, gpa: std.mem.Allocator) void {
        for (b.cells.items) |c| gpa.free(c.id);
        b.cells.deinit(gpa);
    }

    /// The app at `x`.
    pub fn at(b: *const Bar, x: f32) ?[]const u8 {
        for (b.cells.items) |*c| {
            if (!c.going and x >= c.x.target and x < c.x.target + b.cell) return if (x < b.first + @as(f32, @floatFromInt(b.fit)) * b.cell) c.id else null;
        }
        return null;
    }

    /// The middle of an app's cell.
    pub fn middleOf(b: *Bar, id: []const u8) ?f32 {
        const c = b.find(id) orelse return null;
        return @as(f32, @floatCast(c.x.target)) + b.cell / 2;
    }

    /// The background app at `x`.
    pub fn trayAt(b: *const Bar, app: *const App, x: f32) ?*tray.Item {
        if (x < b.kept) return null;
        var k: usize = @intFromFloat((x - b.kept) / Dim.of(app).step);
        for (app.tray.items.items) |i| if (tray.Tray.kept(app, i)) {
            if (k == 0) return i;
            k -= 1;
        };
        return null;
    }
    /// The middle of its button, or of the arrow it is behind.
    pub fn middleOfTray(b: *const Bar, app: *const App, number: u32) f32 {
        const d = Dim.of(app);
        var x = b.kept + d.step / 2 - 1;
        for (app.tray.items.items) |i| if (tray.Tray.kept(app, i)) {
            if (i.number == number) return x;
            x += d.step;
        };
        return b.more;
    }

    fn find(b: *Bar, id: []const u8) ?*Cell {
        for (b.cells.items) |*c| if (std.mem.eql(u8, c.id, id)) return c;
        return null;
    }

    /// So many cells there are, without those that go.
    pub fn count(b: *const Bar, _: *const App) usize {
        var n: usize = 0;
        for (b.cells.items) |c| n += @intFromBool(!c.going);
        return n;
    }

    /// The cells as they should be: what is kept on the panel, then what else is open. One that has no
    /// place any more stays where it was until it has shrunk away.
    pub fn arrange(b: *Bar, app: *App) !void {
        const gpa = app.gpa;
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        var ids: std.ArrayList([]const u8) = .empty;
        for (app.pins()) |id| {
            if (!app_mod.holds(ids.items, id) and (app.apps.find(id) != null or app.has(id))) try ids.append(a, id);
        }
        for (app.desk.windows.items) |*w| {
            const id = app.ownerOf(w);
            if (id.len > 0 and !app_mod.holds(ids.items, id)) try ids.append(a, id);
        }
        const old = try a.dupe(Cell, b.cells.items);
        var next: std.ArrayList(Cell) = .empty;
        errdefer next.deinit(gpa);
        try next.ensureTotalCapacity(gpa, ids.items.len + old.len);
        for (ids.items) |id| {
            var c: Cell = if (b.find(id)) |c| c.* else .{ .id = try gpa.dupe(u8, id) };
            c.going = false;
            next.appendAssumeCapacity(c);
        }
        for (old, 0..) |c, i| {
            if (app_mod.holds(ids.items, c.id)) continue;
            var gone = c;
            gone.going = true;
            next.insertAssumeCapacity(@min(i, next.items.len), gone);
        }
        b.cells.deinit(gpa);
        b.cells = next;
    }
};

/// Opens what hangs at the button, or closes it.
fn opener(ui: *Ui, app: *App, name: []const u8, r: Rect, what: app_mod.Open) kit.Press {
    // The whole height counts, up to the screen's edge.
    const p = kit.press(ui, name, .{ .x = r.x, .y = 0, .w = r.w, .h = Dim.of(app).high });
    if (p.hit) app.toggle(what, r.x + r.w / 2);
    kit.element(ui, name);
    if (app.open == what) kit.plate(ui, r, app.pal.on) else if (p.over) kit.plate(ui, r, app.pal.over);
    return p;
}

pub fn view(ui: *Ui, app: *App) void {
    const b = &app.bar;
    const p = &app.pal;
    const wide: f32 = @floatFromInt(ui.info.size[0]);
    ui.column(.{});
    defer ui.end();
    const high = Dim.of(app).high;
    _ = ui.place(wide, high);

    kit.element(ui, "ground");
    const solid = app.slideIn(ui, &b.solid, if (app.barGlass()) 0 else 1, 1.3);
    kit.box(ui, .{ .x = 0, .y = 0, .w = wide, .h = high }, .{ .fill = p.bar.withAlpha(p.bar_tint + (1 - p.bar_tint) * solid) });
    kit.level(ui, 0, if (app.low()) 0 else high - kit.thin(ui), wide, p.hair);

    // A click where nothing is closes what is open. It lies under everything else.
    if (kit.press(ui, "bare", .{ .x = 0, .y = 0, .w = wide, .h = high }).hit) app.close();

    // The apps lie in the dock.
    const end = 16 + rightWidth(ui, app) + 12;
    if (app.docked()) {
        var says: Says = .all;
        while (says != .nothing and leftEnd(ui, app, says) + 12 + end > wide) says = @fromBackingInt(@backingInt(says) + 1);
        left(ui, app, says);
        return right(ui, app, wide);
    }

    // What is in the hand stays there, also when its cell goes.
    if (b.grab.state == .lifted) {
        pulled(ui, app, kit.handleN(ui, "app", b.grab.id, hold.nowhere));
        if (b.grab.state == .none) return ui.refresh();
    }

    b.arrange(app) catch |e| ui.fail(e);
    const count = b.count(app);
    const n: f32 = @floatFromInt(count);
    // The apps lie in the middle. When it gets tight, memory says less, then nothing; then they move out of
    // the middle, and at last get closer together.
    var says: Says = .all;
    while (says != .nothing and wide - 2 * @max(leftEnd(ui, app, says) + 12, end) < ring_wide + n * cell_most) says = @fromBackingInt(@backingInt(says) + 1);
    const from = leftEnd(ui, app, says) + 12;
    left(ui, app, says);
    right(ui, app, wide);
    const room = @max(1, wide - end - from - ring_wide);
    b.cell = std.math.clamp(@floor(room / @max(1, n)), cell_least, cell_most);
    // Past that, the last ones don't fit.
    b.fit = @min(count, @as(usize, @intFromFloat(room / b.cell)));
    const row = @as(f32, @floatFromInt(b.fit)) * b.cell;
    b.first = ring_wide + @round(std.math.clamp((wide - ring_wide - row) / 2, from, @max(from, wide - end - row - ring_wide)));
    ring(ui, app);
    apps(ui, app);
    b.drawn = true;
}

// ── left ─────────────────────────────────────────────────────────────────────────────────────

fn spacesEnd(app: *App) f32 {
    const c = app.choices().spaces;
    if (!c.on) return 8;
    const n: f32 = @floatFromInt(app.desk.count);
    return 8 + n * Dim.of(app).spaces - 2 + 6 + 2;
}

const Amount = struct { big: []const u8, rest: []const u8, w: f32, part: f32 };
fn amount(ui: *Ui, app: *App, says: Says, buf: *[48]u8) Amount {
    const m = &app.memory;
    const big = std.fmt.bufPrint(buf[0..16], "{d:.1}", .{memory.gb(m.used)}) catch "";
    const rest = if (says == .short) " GB" else std.fmt.bufPrint(buf[16..], " of {d} GB", .{@ceil(memory.gb(m.total))}) catch "";
    const size = Dim.of(app).text;
    const w = kit.wide(ui, style(.medium, size), big) + kit.wide(ui, style(.text, size), rest);
    const part: f32 = switch (app.choices().panel.memory) {
        .meter => 12 * 5 - 2 + 8,
        .graph => 24 * 4 - 2 + 8,
        .number, .off => 0,
    };
    return .{ .big = big, .rest = rest, .w = @max(w, if (says == .short) @as(f32, 36) else 6.8 * size), .part = part };
}

fn leftEnd(ui: *Ui, app: *App, says: Says) f32 {
    if (app.choices().panel.memory == .off or says == .nothing) return spacesEnd(app);
    var buf: [48]u8 = undefined;
    const a = amount(ui, app, says, &buf);
    return spacesEnd(app) + 9 + 20 + 8 + a.part + a.w + 9;
}

fn left(ui: *Ui, app: *App, says: Says) void {
    const p = &app.pal;
    const d = Dim.of(app);
    const mid = d.mid();
    const c = app.choices();
    if (c.spaces.on) for (0..app.desk.count) |i| {
        const x = 8 + @as(f32, @floatFromInt(i)) * d.spaces;
        // The first one counts up to the edge of the screen.
        const from: f32 = if (i == 0) 0 else x - 1;
        const h = kit.pressN(ui, "space", i, .{ .x = from, .y = 0, .w = x + d.spaces - 1 - from, .h = d.high });
        if (h.hit) {
            app.close();
            app.desk.go(@intCast(i));
        }
        kit.elementN(ui, "space", i);
        const now = i == app.desk.now;
        const used = app.desk.onDesk(@intCast(i));
        if (now or h.over) kit.plate(ui, d.ground(x, d.space), if (now) p.on else p.over);
        var buf: [4]u8 = undefined;
        const words = std.fmt.bufPrint(&buf, "{d}", .{i + 1}) catch unreachable;
        _ = put(ui, style(if (now) .bold else .text, d.text), words, x + d.space / 2, mid, .middle, null, if (now or used) p.ink else p.sub);
    };
    if (c.panel.memory == .off or says == .nothing) return;
    var buf: [48]u8 = undefined;
    const a = amount(ui, app, says, &buf);
    const x = spacesEnd(app);
    const w = 9 + 20 + 8 + a.part + a.w + 9;
    app.bar.memory = x + w / 2;
    _ = opener(ui, app, "memory", d.ground(x, w), .memory);
    kit.sign(ui, app, .memory, x + 9 + 10, mid, p.txt);
    const m = &app.memory;
    const ink = if (m.tight()) p.hot else p.cool;
    const from = x + 9 + 20 + 8;
    switch (c.panel.memory) {
        .meter => for (0..12) |i| {
            const r: Rect = .{ .x = from + @as(f32, @floatFromInt(i)) * 5, .y = mid - 7, .w = 3, .h = 14 };
            const full = std.math.clamp(m.part() * 12 - @as(f32, @floatFromInt(i)), 0, 1);
            if (full < 1) kit.box(ui, r, .{ .radius = 1, .fill = p.ink.withAlpha(0.22) });
            if (full > 0) kit.box(ui, .{ .x = r.x, .y = r.y, .w = r.w * full, .h = r.h }, .{ .radius = if (full == 1) 1 else 0, .fill = ink });
        },
        .graph => {
            const l = m.history[m.history.len - 24 ..];
            var low: f32 = 1;
            var top: f32 = 0;
            for (l) |v| {
                low = @min(low, v);
                top = @max(top, v);
            }
            const span = @max(0.05, top - low);
            for (l, 0..) |v, i| {
                const h = @round(4 + (v - low) / span * 12);
                kit.box(ui, .{ .x = from + @as(f32, @floatFromInt(i)) * 4, .y = mid + 9 - h, .w = 2, .h = h }, .{ .radius = 1, .fill = ink });
            }
        },
        .number, .off => {},
    }
    const at = put(ui, style(.medium, d.text), a.big, from + a.part, mid, .left, null, p.ink);
    _ = put(ui, style(.text, d.text), a.rest, from + a.part + at, mid, .left, null, p.sub);
}

// ── right ────────────────────────────────────────────────────────────────────────────────────

/// The hours and minutes are what one looks for.
fn timeFace(app: *App, part: usize) zui.text.Style {
    return style(if (part == 1) .mono_bold else .mono, Dim.of(app).clock);
}

const Time = struct { parts: [4][]const u8, w: f32 };
fn time(ui: *Ui, app: *App, buf: *[64]u8) Time {
    const c = app.choices().panel;
    const t = app.now;
    var w: std.Io.Writer = .fixed(buf);
    var out: [4][]const u8 = @splat("");
    if (c.date) w.print("{s} {d} {s} ", .{ clock.weekdays[t.weekday], t.day, clock.months[t.month - 1][0..3] }) catch {};
    out[0] = w.buffered();
    var from = w.end;
    if (c.twelve) w.print("{d:>2}:{d:0>2}", .{ if (t.hour % 12 == 0) 12 else t.hour % 12, t.minute }) catch {} else w.print("{d:0>2}:{d:0>2}", .{ t.hour, t.minute }) catch {};
    out[1] = w.buffered()[from..];
    from = w.end;
    if (c.seconds) w.print(":{d:0>2}", .{t.second}) catch {};
    out[2] = w.buffered()[from..];
    if (c.twelve) out[3] = if (t.hour < 12) " AM" else " PM";
    var all: f32 = 0;
    for (out, 0..) |part, i| all += kit.wide(ui, timeFace(app, i), part);
    return .{ .parts = out, .w = all };
}

fn rightWidth(ui: *Ui, app: *App) f32 {
    var buf: [64]u8 = undefined;
    return 18 + time(ui, app, &buf).w + 4 + signs(app) * Dim.of(app).step;
}
/// So many of the signs beside the clock are there. Without a microphone there is nothing to turn off.
fn signs(app: *App) f32 {
    const more = @intFromBool(app.tray.count(app, false) > 0);
    return 4 + @as(f32, @floatFromInt(@intFromBool(app.sound.now.many(.in) > 0) + app.tray.count(app, true) + more));
}

/// Something is new here.
fn dot(ui: *Ui, app: *App, x: f32) void {
    const d = Dim.of(app);
    const at = x + d.step - 9.5;
    const y = d.mid() - 8.5;
    kit.circle(ui, at, y, 5.5, app.pal.bar);
    kit.circle(ui, at, y, 3.5, app.pal.hot);
}

fn right(ui: *Ui, app: *App, wide: f32) void {
    const p = &app.pal;
    const d = Dim.of(app);
    const mid = d.mid();
    const half = d.step / 2 - 1;
    var buf: [64]u8 = undefined;
    const t = time(ui, app, &buf);
    var x = wide - 16 - 18 - t.w;
    {
        const s = &app.sound;
        var at = x - 4 - signs(app) * d.step;
        app.bar.kept = at;
        for (app.tray.items.items) |i| {
            if (!tray.Tray.kept(app, i)) continue;
            const r: Rect = d.sign(at);
            const h = kit.pressN(ui, "kept", i.number, .{ .x = r.x, .y = 0, .w = d.step, .h = d.high });
            kit.elementN(ui, "kept", i.number);
            if (h.over) kit.plate(ui, r, p.over);
            tray.draw(ui, app, i, at + half, mid, d.tray);
            if (i.facts.?.status == .attention or app.notes.unreadOf(i.app.slice()) > 0) dot(ui, app, at);
            if (h.hit) {
                tray.press(app, i, at + half, null);
                return ui.refresh();
            }
            at += d.step;
        }
        if (app.tray.count(app, false) > 0) {
            app.bar.more = at + half;
            _ = opener(ui, app, "more", d.sign(at), .more);
            kit.sign(ui, app, if (app.low()) .up else .down, at + half, mid, p.sub);
            at += d.step;
        }
        app.bar.clip = at + half;
        _ = opener(ui, app, "clip", d.sign(at), .clipboard);
        kit.sign(ui, app, .clipboard, at + half, mid, p.txt);
        at += d.step;
        if (s.now.many(.in) > 0) {
            const r: Rect = d.sign(at);
            const h = kit.press(ui, "mic", .{ .x = r.x, .y = 0, .w = d.step, .h = d.high });
            const o = s.now.chosen(.in);
            const off = o == null or o.?.muted;
            kit.element(ui, "mic");
            if (h.over) kit.plate(ui, r, p.over);
            kit.sign(ui, app, if (off) .mic_off else .mic, at + half, mid, if (off) p.dim else p.txt);
            if (h.hit) app.muteMic(false);
            at += d.step;
        }
        app.bar.sound = at + half;
        _ = opener(ui, app, "sound", d.sign(at), .sound);
        const sign = s.sign();
        kit.sign(ui, app, sign, at + half, mid, if (sign == .sound_off) p.dim else p.txt);
        at += d.step;
        _ = opener(ui, app, "net", d.sign(at), .internet);
        app.bar.net = at;
        const way = internet.sign(&app.internet);
        kit.sign(ui, app, way, at + half, mid, if (way == .net_off) p.dim else p.txt);
        at += d.step;
        app.bar.bell = at + half;
        _ = opener(ui, app, "bell", d.sign(at), .bell);
        const quiet = app.notes.hushed(app);
        kit.sign(ui, app, if (quiet) .bell_off else .bell, at + half, mid, if (quiet) p.dim else p.txt);
        if (app.notes.dot) dot(ui, app, at);
    }
    app.bar.clock = x + (t.w + 18) / 2;
    _ = opener(ui, app, "clock", d.ground(x, t.w + 18), .calendar);
    x += 9;
    for (t.parts, 0..) |part, i| x += put(ui, timeFace(app, i), part, x, mid, .left, null, if (i == 1) p.ink else p.sub);

    const strip: Rect = .{ .x = wide - 12, .y = 0, .w = 12, .h = d.high };
    const h = kit.press(ui, "desktop", strip);
    if (h.hit) {
        app.close();
        app.desk.showDesktop(!app.desk.bare);
    }
    kit.element(ui, "desktop");
    if (h.over) kit.box(ui, strip, .{ .fill = p.on });
    kit.box(ui, .{ .x = strip.x, .y = 0, .w = kit.thin(ui), .h = d.high }, .{ .fill = p.hair });
}

// ── the apps ─────────────────────────────────────────────────────────────────────────────────

/// The ring opens all apps. It moves with them when one comes or goes.
fn ring(ui: *Ui, app: *App) void {
    const b = &app.bar;
    const p = &app.pal;
    const d = Dim.of(app);
    const to = b.first - ring_wide;
    if (!b.drawn) b.ring.jump(to) catch {};
    const x = app.slideIn(ui, &b.ring, to, 1.3);
    b.start = to + ring_wide / 2;
    const h = kit.press(ui, "start", .{ .x = x, .y = 0, .w = ring_wide, .h = d.high });
    if (h.hit) app.toggle(.launcher, b.start);
    kit.element(ui, "start");
    const open = app.open == .launcher;
    // Round as the ring itself.
    if (open or h.over) kit.box(ui, d.ground(x + (ring_wide - d.button) / 2, d.button), .{ .radius = d.button / 2, .exponent = zui.draw.circle_exponent, .fill = if (open) p.on else p.over });
    kit.box(ui, .{ .x = x + ring_wide / 2 - 10.5, .y = d.mid() - 10.5, .w = 21, .h = 21 }, .{ .radius = 10.5, .exponent = zui.draw.circle_exponent, .border = .{ .width = 2, .color = if (open) p.hot else p.ink } });
}

/// Goes over the cells: each slides to its place, and one that went is taken out.
pub const Walk = struct {
    x: f32,
    i: usize = 0,
    place: usize = 0,

    /// Where it is now, and how much of it is there.
    pub const Step = struct { cell: *Cell, at: f32, size: f32 };

    pub fn next(w: *Walk, ui: *Ui, app: *App) ?Step {
        const b = &app.bar;
        while (w.i < b.cells.items.len) {
            const c = &b.cells.items[w.i];
            if (!b.drawn) c.size.jump(1) catch {};
            // A new one grows where it belongs; the others make room.
            if (!b.drawn or (c.size.target == 0 and !c.going)) c.x.jump(w.x) catch {};
            const size = app.slide(ui, &c.size, if (c.going) 0 else 1);
            const at = app.slideIn(ui, &c.x, if (c.going) @floatCast(c.x.target) else w.x, 1.3);
            if (c.going and size == 0) {
                app.gpa.free(c.id);
                _ = b.cells.orderedRemove(w.i);
                continue;
            }
            w.i += 1;
            if (!c.going) {
                w.x += b.cell;
                w.place += 1;
                if (w.place > b.fit) continue;
            }
            return .{ .cell = c, .at = at, .size = size };
        }
        return null;
    }
};

/// This one is in somebody's hand, so its place is empty.
pub fn inHand(app: *const App, id: []const u8) bool {
    return if (app.held) |*q| std.mem.eql(u8, q.id.slice(), id) and (q.over == .panel or q.from == .panel) else false;
}

/// How many messages wait, up to `right`.
pub fn badge(ui: *Ui, app: *App, unread: usize, right_end: f32, y: f32, h: f32, size: f32) void {
    var buf: [4]u8 = undefined;
    const words = std.fmt.bufPrint(&buf, "{d}", .{@min(99, unread)}) catch "";
    const face = style(.bold, size);
    const w = @max(h, @ceil(kit.wide(ui, face, words)) + h / 2);
    const r: Rect = .{ .x = kit.onPixel(ui, right_end - w), .y = kit.onPixel(ui, y), .w = w, .h = h };
    kit.box(ui, r, .{ .radius = h / 2, .exponent = zui.draw.circle_exponent, .fill = app.pal.hot });
    _ = put(ui, face, words, r.x + w / 2, r.y + h / 2, .middle, null, app.pal.hot_ink);
}

/// The line of an app that is open (1), or in use (2).
pub fn mark(ui: *Ui, app: *App, middle: f32, y: f32, line: f32, size: f32) void {
    const w = if (line > 1) 10 * line else 10;
    const color = app.pal.sub.mix(app.pal.hot, std.math.clamp(line - 1, 0, 1));
    kit.box(ui, .{ .x = middle - w / 2, .y = y, .w = w, .h = 2 }, .{ .fill = color.withAlpha(color.a * @min(1, line) * size) });
}

fn apps(ui: *Ui, app: *App) void {
    const b = &app.bar;
    const p = &app.pal;
    const high = look.high;
    const active: []const u8 = if (app.desk.active()) |w| app.ownerOf(w) else "";
    const icon: f32 = @floatFromInt(@min(app.choices().panel.icons, @as(u8, @intFromFloat(b.cell - 2))));
    var walk: Walk = .{ .x = b.first };
    while (walk.next(ui, app)) |q| {
        const c = q.cell;
        const key = kit.hash(c.id);
        const whole: Rect = .{ .x = q.at, .y = 0, .w = b.cell, .h = high };
        var over = false;
        if (b.grab.state != .lifted or b.grab.id != key) {
            const h = kit.handleN(ui, "app", key, whole);
            if (touched(ui, app, h, key, c.id, whole)) return ui.refresh();
            over = h.hovered and app.held == null and !c.going;
        }
        const mine = inHand(app, c.id);
        const open = app.has(c.id);
        const now = open and std.mem.eql(u8, c.id, active);
        const lit: f32 = if (mine or now) 1 else if (over) p.over.a / p.on.a else 0;
        const ground = app.slide(ui, &c.ground, lit);
        const line = app.slide(ui, &c.line, if (mine or !open) 0 else if (now) 2 else 1);

        kit.elementN(ui, "app", key);
        const middle = q.at + b.cell / 2;
        if (ground > 0) {
            const w = (b.cell - 4) * q.size;
            kit.plate(ui, .{ .x = middle - w / 2, .y = 4, .w = w, .h = 32 }, p.on.withAlpha(p.on.a * ground * q.size));
        }
        if (!mine) {
            const known = app.apps.find(c.id);
            kit.icon(ui, app, if (known) |a| a.icon else c.id, if (known) |a| a.name else c.id, middle, high / 2, icon, q.size);
        }
        const unread = if (mine) 0 else app.notes.unreadOf(c.id);
        if (unread > 0 and q.size == 1) badge(ui, app, unread, q.at + b.cell, 3, 16, 11);
        if (line > 0) mark(ui, app, middle, if (app.low()) high - 2 else 0, line, q.size);
    }
}

/// What the mouse did with an app's cell. True: the cells are others now.
pub fn touched(ui: *Ui, app: *App, h: zui.ui.drag.Handle, key: u64, id: []const u8, whole: Rect) bool {
    const b = &app.bar;
    while (ui.dragged(h)) |d| switch (d.phase) {
        .grab => b.grab = .{ .id = key, .state = .pressed },
        .move => if (b.grab.state == .pressed and std.math.hypot(d.dx, d.dy) >= hold.enough and app.apps.find(id) != null) {
            const on = onScreen(app, d.x, d.y);
            app.close();
            app.lift(id, .panel, on[0], on[1]);
            b.grab.state = .lifted;
            hold.move(app, on);
            pulled(ui, app, h);
            return true;
        },
        .release => {
            b.grab.state = .none;
            if (!whole.contains(d.x, d.y)) continue;
            const name: app_mod.Name = .of(id);
            app.close();
            app.use(name.slice());
            return true;
        },
        .cancel => b.grab.state = .none,
    };
    return false;
}

/// What the mouse does with the one in the hand.
pub fn pulled(ui: *Ui, app: *App, h: zui.ui.drag.Handle) void {
    while (ui.dragged(h)) |d| switch (d.phase) {
        .grab => {},
        .move => hold.move(app, onScreen(app, d.x, d.y)),
        .release, .cancel => {
            app.bar.grab.state = .none;
            app.letGo(d.phase == .release);
        },
    };
}

/// A place on the panel, or on the dock if the apps are there, on the screen.
fn onScreen(app: *const App, x: f32, y: f32) [2]f32 {
    return .{ x, y + if (app.docked()) app.screen[1] - app.dock.high(app) else if (app.low()) app.screen[1] - look.high else 0 };
}
