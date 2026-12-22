//! The window: a few plain words, the glow of the last minute, five tabs, and the list of apps or
//! processes. Drawn with zui.Ui from a `Model`; `main.zig` feeds it and does what it asks for.

const std = @import("std");
const zui = @import("zui");
const model_mod = @import("model.zig");
const read = @import("read.zig");
const glow = @import("glow.zig");
const words = @import("words.zig");
const stop = @import("stop.zig");
const Icons = @import("icons.zig").Icons;
const Face = @import("fonts.zig").Face;

const draw = zui.draw;
const text = zui.text;
const Ui = zui.Ui;
const Rect = draw.Rect;
const Color = draw.Color;
const Item = model_mod.Item;
const Model = model_mod.Model;
const Metric = model_mod.Metric;
const sys = zui.os.sys;

pub const start_size: [2]u32 = .{ 760, 940 };
pub const min_size: [2]u32 = .{ 640, 660 };

const Pal = struct {
    paper: Color,
    ink: Color,
    label: Color,
    quiet: Color,
    line: Color,
    hover: Color,
    pick: Color,
    blue: Color,
    dot: Color,
    hard: Color,
    button: Color,
    card: Color,
    track: Color,
    shadow: Color,
    dash: Color,
};
const light: Pal = .{
    .paper = .hex(0xeef0f4),
    .ink = .hex(0x17191f),
    .label = .hex(0x3d414c),
    .quiet = .hex(0x5d6270),
    .line = .hex(0xd9dce3),
    .hover = .hexAlpha(0x17191f, 0.045),
    .pick = .hexAlpha(0xf0288a, 0.11),
    .blue = .hex(0x2b3fd6),
    .dot = .hex(0xf0288a),
    .hard = .hex(0xc4126a),
    .button = .hex(0xffffff),
    .card = .hex(0xfbfcfd),
    .track = .hex(0xdcdfe7),
    .shadow = .hexAlpha(0x0a0d1a, 0.17),
    .dash = .hexAlpha(0x2b3fd6, 0.20),
};
const dark: Pal = .{
    .paper = .hex(0x111319),
    .ink = .hex(0xf1f2f5),
    .label = .hex(0xcfd2da),
    .quiet = .hex(0xa3a8b5),
    .line = .hex(0x262a34),
    .hover = .hexAlpha(0xffffff, 0.05),
    .pick = .hexAlpha(0xff4fa3, 0.16),
    .blue = .hex(0x6b7bff),
    .dot = .hex(0xff4fa3),
    .hard = .hex(0xff86bf),
    .button = .hex(0x232732),
    .card = .hex(0x1a1d26),
    .track = .hex(0x2a2e39),
    .shadow = .hexAlpha(0x000000, 0.45),
    .dash = .hexAlpha(0x96a2ff, 0.20),
};

const Row = struct { item: *Item, sub: bool };

pub const Key = enum { up, down, left, right, enter, escape, close, look, view };

/// What the person asked to be ended.
pub const End = struct { id: u64, force: bool };

const slide_ns: u64 = 420 * std.time.ns_per_ms;
/// The picture's, and how low it gets when the window does: the list needs room too.
const glow_height = 262;
const glow_least = 140;
const row_height = 40;
const row_gap = 2;
const foot_height = 64;

pub const App = struct {
    gpa: std.mem.Allocator,
    model: Model,
    painter: glow.Painter,
    /// Null in the tests: letters stand in.
    icons: ?*Icons = null,
    metric: Metric = .cpu,
    grouped: bool = true,
    picked: ?u64 = null,
    open: std.AutoHashMapUnmanaged(u64, void) = .empty,
    rows: std.ArrayList(Row) = .empty,
    /// Rows are sorted again every few seconds, never under the pointer.
    beat: u32 = 0,
    in_list: bool = false,
    scroll: f32 = 0,
    scroll_most: f32 = 0,
    list: Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 },
    /// Bring the picked row into sight.
    reveal: bool = false,
    /// The picture stands still while someone reads it: its last second.
    held: ?u64 = null,
    /// When the newest second came, in the frames' clock.
    came: u64 = 0,
    /// The processor has been busy for a while.
    busy: bool = false,
    /// Asking whether to: true, at once.
    ask: ?bool = null,
    /// When it was asked: a double click on "Close" must not answer too.
    asked_at: u64 = 0,
    /// For `main.zig` to do.
    end: ?End = null,
    /// Told to end, at `ending_at` (a second of the model).
    ending: ?End = null,
    ending_at: u64 = 0,
    /// Something short to say in the foot, until a second of the model.
    note_buf: [160]u8 = undefined,
    note: []const u8 = "",
    note_until: u64 = 0,
    /// The desktop's look, and the one picked here for now.
    dark: bool = false,
    look: ?bool = null,
    twelve: bool = false,
    bg: Color = .black,
    move_asked: bool = false,
    painted: u64 = 0,
    /// Pictures painted so far.
    paints: u64 = 0,
    /// This frame's words.
    said: [8192]u8 = undefined,
    said_len: usize = 0,
    /// The wall clock, for the tests to set.
    clock: ?i64 = null,

    pub fn init(gpa: std.mem.Allocator) App {
        return .{ .gpa = gpa, .model = .init(gpa), .painter = .{ .gpa = gpa } };
    }

    pub fn deinit(app: *App) void {
        app.model.deinit();
        app.painter.deinit();
        app.open.deinit(app.gpa);
        app.rows.deinit(app.gpa);
    }

    /// One more second. `now` in the frames' clock.
    pub fn take(app: *App, s: *const read.Sample, now: u64) error{OutOfMemory}!void {
        try app.model.take(s);
        app.came = now;
        const cpu = app.recent(&app.model.totals[@backingInt(Metric.cpu)], 3);
        app.busy = cpu > if (app.busy) @as(f32, 35) else 45;
        if (app.held) |h| if (app.model.now - h > model_mod.keep - model_mod.shown - 2) {
            app.held = app.model.now - (model_mod.keep - model_mod.shown - 2);
        };
        if (app.picked) |id| {
            const i = app.model.byId(id);
            if (i == null or !i.?.alive) {
                app.picked = null;
                app.ask = null;
                if (i) |x| app.say(4, "{s} has closed.", .{x.name});
            }
        }
        if (app.ending) |e| {
            const i = app.model.byId(e.id);
            if (i == null or !i.?.alive) {
                app.ending = null;
                if (i) |x| app.say(4, "{s} has closed.", .{x.name});
            } else if (app.model.now - app.ending_at > 5) {
                app.ending = null;
                app.say(8, "{s} is still open. Force stop ends it at once.", .{i.?.name});
            }
        }
        app.beat += 1;
        if (app.beat < 4 or (app.beat % 5 == 0 and !app.in_list)) app.sort() else try app.list_();
    }

    /// The mean of the last `n` seconds.
    fn recent(app: *const App, t: *const model_mod.Track, n: u64) f32 {
        const k = @max(1, @min(n, app.model.now -| 1));
        var v: f32 = 0;
        for (0..k) |i| v += model_mod.at(t, app.model.now - i);
        return v / @as(f32, @floatFromInt(k));
    }

    pub fn sort(app: *App) void {
        for ([_][]const *Item{ app.model.apps.items, app.model.procs.items }) |l| for (l) |i| {
            // With no numbers of their own to go by, the biggest come first.
            i.rank = app.recent(&i.tracks[@backingInt(if (app.shares(app.metric)) app.metric else .mem)], 5);
        };
        app.list_() catch {};
    }

    /// Makes the rows again, in the order they were last sorted.
    fn list_(app: *App) error{OutOfMemory}!void {
        app.rows.clearRetainingCapacity();
        const S = struct {
            fn before(grouped: bool, a: Row, b: Row) bool {
                if (grouped and a.item.sys != b.item.sys) return b.item.sys;
                if (a.item.rank != b.item.rank) return a.item.rank > b.item.rank;
                const names = std.ascii.orderIgnoreCase(a.item.name, b.item.name);
                return if (names != .eq) names == .lt else a.item.id < b.item.id;
            }
        };
        const from = if (app.grouped) app.model.apps.items else app.model.procs.items;
        for (from) |i| if (i.alive) try app.rows.append(app.gpa, .{ .item = i, .sub = false });
        std.mem.sort(Row, app.rows.items, app.grouped, S.before);
        if (!app.grouped) return;
        var k: usize = 0;
        while (k < app.rows.items.len) : (k += 1) {
            const a = app.rows.items[k].item;
            if (a.app != null or !app.open.contains(a.id)) continue;
            const at = k + 1;
            for (app.model.procs.items) |p| {
                if (p.alive and p.app == a) try app.rows.insert(app.gpa, at, .{ .item = p, .sub = true });
            }
            var last = at;
            while (last < app.rows.items.len and app.rows.items[last].sub) last += 1;
            std.mem.sort(Row, app.rows.items[at..last], false, S.before);
            k = last - 1;
        }
    }

    pub fn setMetric(app: *App, m: Metric) void {
        if (app.metric == m) return;
        app.metric = m;
        app.held = null;
        app.scroll = 0;
        app.sort();
    }

    pub fn setGrouped(app: *App, on: bool) void {
        if (app.grouped == on) return;
        app.grouped = on;
        app.scroll = 0;
        app.ask = null;
        if (app.item()) |p| {
            if (on) {
                if (p.app) |a| app.open.put(app.gpa, a.id, {}) catch {};
            } else if (p.app == null) app.picked = null;
        }
        app.reveal = app.picked != null;
        app.sort();
    }

    fn item(app: *const App) ?*Item {
        return app.model.byId(app.picked orelse return null);
    }

    fn pick(app: *App, id: ?u64) void {
        app.picked = id;
        app.ask = null;
        app.note = "";
    }

    fn fold(app: *App, i: *const Item, want: ?bool) void {
        if (i.app != null or i.parts < 2) return;
        const is = app.open.contains(i.id);
        const on = want orelse !is;
        if (on == is) return;
        if (on) app.open.put(app.gpa, i.id, {}) catch {} else {
            _ = app.open.remove(i.id);
            // What is picked stays in the list.
            if (app.item()) |p| if (p.app == i) app.pick(i.id);
        }
        app.list_() catch {};
    }

    /// Whether it can be closed here.
    fn closable(i: *const Item) bool {
        return !i.sys;
    }

    fn askTo(app: *App, force: bool) void {
        const i = app.item() orelse return;
        if (!closable(i)) return;
        app.ask = force;
        app.asked_at = 0;
    }

    fn yes(app: *App) void {
        const force = app.ask orelse return;
        app.ask = null;
        const i = app.item() orelse return;
        app.end = .{ .id = i.id, .force = force };
        app.ending = app.end;
        app.ending_at = app.model.now;
        app.say(6, "Closing {s} …", .{i.name});
    }

    /// Puts words in the foot for `secs`.
    pub fn say(app: *App, secs: u64, comptime f: []const u8, args: anytype) void {
        var w: std.Io.Writer = .fixed(&app.note_buf);
        w.print(f, args) catch {};
        app.note = w.buffered();
        app.note_until = app.model.now + secs;
    }

    pub fn key(app: *App, k: Key) void {
        switch (k) {
            .up, .down => {
                const rows = app.rows.items;
                if (rows.len == 0) return;
                const at: ?usize = for (rows, 0..) |r, i| {
                    if (r.item.id == app.picked) break i;
                } else null;
                const to = if (at) |i| (if (k == .up) i -| 1 else @min(i + 1, rows.len - 1)) else 0;
                app.pick(rows[to].item.id);
                app.reveal = true;
            },
            .left, .right => {
                const i = app.item() orelse return;
                if (i.app) |a| {
                    if (k == .left and app.grouped) {
                        app.pick(a.id);
                        app.reveal = true;
                    }
                } else app.fold(i, k == .right);
            },
            .enter => if (app.ask != null) app.yes(),
            .escape => if (app.ask != null) {
                app.ask = null;
            } else app.pick(null),
            .close => app.askTo(false),
            .look => app.look = !(app.look orelse app.dark),
            .view => app.setGrouped(!app.grouped),
        }
    }

    /// The wheel, in logical pixels. True if the list took it.
    pub fn wheel(app: *App, x: f32, y: f32, dy: f32) bool {
        if (!app.list.contains(x, y)) return false;
        const to = std.math.clamp(app.scroll + dy, 0, app.scroll_most);
        if (to == app.scroll) return false;
        app.scroll = to;
        return true;
    }

    /// Whose share the picture shows: the picked one, or the one that uses most.
    fn who(app: *const App) ?*Item {
        if (app.item()) |i| return i;
        for (app.rows.items) |r| if (!r.item.sys and !r.sub) return r.item;
        return if (app.rows.items.len > 0) app.rows.items[0].item else null;
    }

    fn wall(app: *const App) i64 {
        return app.clock orelse @intCast(sys.wallNs() / std.time.ns_per_s);
    }

    fn fmt(app: *App, comptime f: []const u8, args: anytype) []const u8 {
        const s = std.fmt.bufPrint(app.said[app.said_len..], f, args) catch return "";
        app.said_len += s.len;
        return s;
    }

    /// Whether each app's part of this is known, and why not.
    fn shares(app: *const App, m: Metric) bool {
        return switch (m) {
            .net => false,
            .gpu => app.model.gpu_shares,
            else => true,
        };
    }
};

/// The installed memory: Linux keeps a little of it to itself, people know it as 16.
fn installed(gb: f32) f32 {
    const even = @ceil(gb / 2) * 2;
    return if (gb > 3 and (even - gb) / even < 0.08) even else gb;
}

/// What the top of the picture stands for.
fn topOf(app: *const App, m: Metric, end: u64) f32 {
    return switch (m) {
        .cpu, .gpu => 100,
        .mem => installed(app.model.memory),
        .disk, .net => {
            var most: f32 = 0;
            for (0..@min(end, model_mod.shown)) |i| most = @max(most, model_mod.at(&app.model.totals[@backingInt(m)], end - i));
            var t: f32 = if (m == .disk) 20 else 10;
            const steps = [_]f32{ 10, 20, 50, 100, 200, 500, 1000, 2000, 5000, 10000, 20000 };
            for (steps) |s| {
                t = @max(t, @min(s, 20000));
                if (t >= most * 1.02) break;
            }
            return t;
        },
    };
}

fn topWords(app: *App, m: Metric, v: f32) []const u8 {
    return switch (m) {
        .cpu, .gpu => "100%",
        .mem => if (v == @round(v)) app.fmt("{d:.0} GB", .{v}) else app.fmt("{d:.1} GB", .{v}),
        .disk, .net => if (v >= 1000) app.fmt("{d:.0} GB/s", .{v / 1000}) else app.fmt("{d:.0} MB/s", .{v}),
    };
}

pub fn tabName(m: Metric) []const u8 {
    return switch (m) {
        .cpu => "Processor",
        .mem => "Memory",
        .gpu => "Graphics",
        .disk => "Disk",
        .net => "Internet",
    };
}

// ── drawing ─────────────────────────────────────────────────────────────────────────────────

const Side = enum { left, middle, right };

fn style(face: Face, size: f32) text.Style {
    return .{ .face = face.id(), .size = size };
}
/// For numbers that change: every digit as wide as the next.
fn numbers(face: Face, size: f32) text.Style {
    return .{ .face = face.id(), .size = size, .tabular = true };
}

/// One line, its middle at `mid`: from `x`, round it, or up to it. Cut with "…" past `room`.
/// Gives back its width.
fn put(ui: *Ui, s: text.Style, w: []const u8, x: f32, mid: f32, side: Side, room: ?f32, color: Color) f32 {
    if (w.len == 0 or (room != null and room.? <= 0)) return 0;
    const full = text.measure(ui.fonts, s, w);
    const width = @min(full, room orelse full);
    const at = ui.info.scale.snap(switch (side) {
        .left => x,
        .middle => x - width / 2,
        .right => x - width,
    });
    const top = mid - ui.fonts.get(s.face).lineHeight(s.size) / 2;
    _ = text.render.addMeasured(&ui.list, ui.fonts, s, at, top, color, w, full, room) catch |e| ui.fail(e);
    return width;
}

/// Words over as many lines as they need, up to `most`; `mid` is the first line's middle.
fn wrapped(ui: *Ui, s: text.Style, w: []const u8, x: f32, mid: f32, room: f32, step: f32, comptime most: usize, color: Color) void {
    var lines: [most][]const u8 = undefined;
    const n = text.wrap(ui.fonts, s, w, room, &lines);
    for (lines[0..@min(n, most)], 0..) |l, i| _ = put(ui, s, std.mem.trim(u8, l, " "), x, mid + @as(f32, @floatFromInt(i)) * step, .left, room, color);
}

fn element(ui: *Ui, name: []const u8) void {
    ui.list.element(zui.ui.id.of(ui.scopeId(), name)) catch |e| ui.fail(e);
}
fn elementN(ui: *Ui, name: []const u8, n: u64) void {
    ui.list.element(zui.ui.id.ofValue(zui.ui.id.of(ui.scopeId(), name), n)) catch |e| ui.fail(e);
}
fn box(ui: *Ui, r: Rect, s: draw.BoxStyle) void {
    ui.list.box(r, s, null) catch |e| ui.fail(e);
}
fn circle(ui: *Ui, cx: f32, cy: f32, r: f32, c: Color) void {
    box(ui, .{ .x = cx - r, .y = cy - r, .w = 2 * r, .h = 2 * r }, .{ .radius = r, .exponent = draw.circle_exponent, .fill = c });
}
/// A line one device pixel thick.
fn hair(ui: *Ui, x: f32, y: f32, w: f32, c: Color) void {
    const px = 1 / ui.info.scale.factor();
    box(ui, .{ .x = x, .y = ui.info.scale.snap(y), .w = w, .h = @max(px, @floor(ui.info.scale.factor()) * px) }, .{ .fill = c });
}

fn clicked(ui: *Ui, h: zui.ui.drag.Handle, r: Rect) bool {
    var hit = false;
    while (ui.dragged(h)) |d| switch (d.phase) {
        .release => hit = hit or r.contains(d.x, d.y),
        else => {},
    };
    return hit;
}

fn handleN(ui: *Ui, name: []const u8, n: u64, r: Rect) zui.ui.drag.Handle {
    var b: [40]u8 = undefined;
    return ui.handle(std.fmt.bufPrint(&b, "{s}{x}", .{ name, n }) catch name, r);
}

/// A button as wide as its words. Its left edge, when `x` is its right one.
fn button(ui: *Ui, pal: *const Pal, name: []const u8, x: f32, mid: f32, ink: Color, hit: *bool) f32 {
    const s = style(.medium, 13);
    const w = @ceil(text.measure(ui.fonts, s, name)) + 28;
    const r: Rect = .{ .x = x - w, .y = mid - 16, .w = w, .h = 32 };
    const h = ui.handle(name, r);
    hit.* = clicked(ui, h, r);
    element(ui, name);
    box(ui, r, .{ .radius = 9, .fill = if (h.held) pal.button.mix(pal.track, 0.5) else pal.button, .border = .{ .width = 1, .color = if (h.hovered or h.held) pal.quiet else pal.line } });
    _ = put(ui, s, name, r.x + w / 2, mid, .middle, null, ink);
    return r.x;
}

pub fn view(ui: *Ui, app: *App) void {
    const is_dark = app.look orelse app.dark;
    const pal: *const Pal = if (is_dark) &dark else &light;
    app.bg = pal.paper;
    app.said_len = 0;
    if (app.icons) |i| i.frame();
    const W: f32 = @floatFromInt(ui.info.size[0]);
    const H: f32 = @floatFromInt(ui.info.size[1]);
    ui.column(.{});
    defer ui.end();
    _ = ui.place(W, H);

    element(ui, "paper");
    box(ui, .{ .x = 0, .y = 0, .w = W, .h = H }, .{ .fill = pal.paper });
    const paper = ui.handle("paper", .{ .x = 0, .y = 0, .w = W, .h = H });
    while (ui.dragged(paper)) |d| switch (d.phase) {
        .grab => app.move_asked = true,
        else => {},
    };

    // Clicks first: what they change shows in this frame.
    const gh = std.math.clamp(@round(H - 660), glow_least, glow_height);
    // Everything under the picture stands where it ends.
    const under = gh - glow_height;
    const tabs_y = 400 + under;
    const tab_w = (W - 44) / Metric.count;
    var tab_hover: [Metric.count]bool = undefined;
    inline for (std.meta.tags(Metric), 0..) |m, i| {
        const r: Rect = .{ .x = 22 + @as(f32, @floatFromInt(i)) * tab_w, .y = tabs_y, .w = tab_w, .h = 58 };
        const h = ui.handle(@tagName(m), r);
        if (clicked(ui, h, r)) app.setMetric(m);
        tab_hover[i] = h.hovered;
    }
    var view_x: f32 = 22;
    const view_words = [_][]const u8{ "Grouped by app", "All processes" };
    var view_rects: [2]Rect = undefined;
    var view_hover: [2]bool = undefined;
    for (view_words, 0..) |w, i| {
        const width = @ceil(text.measure(ui.fonts, style(.medium, 13), w)) + 24;
        view_rects[i] = .{ .x = view_x, .y = 520 + under, .w = width, .h = 30 };
        const h = ui.handle(w, view_rects[i]);
        if (clicked(ui, h, view_rects[i])) app.setGrouped(i == 0);
        view_hover[i] = h.hovered;
        view_x += width + 6;
    }

    heading(ui, app, pal, W);
    const seen = picture(ui, app, pal, is_dark, W, gh);

    // The tabs.
    element(ui, "tabs");
    inline for (std.meta.tags(Metric), 0..) |m, i| {
        const on = m == app.metric;
        const x = 22 + @as(f32, @floatFromInt(i)) * tab_w + 6;
        _ = put(ui, style(.text, 13.5), tabName(m), x, tabs_y + 15, .left, tab_w - 12, if (on) pal.ink else pal.quiet);
        var b: [32]u8 = undefined;
        const known = app.model.now > @intFromBool(m != .mem) and (m != .gpu or app.model.has_gpu);
        const v = if (known) words.whole(m, app.model.total(m), &b) else "–";
        _ = put(ui, numbers(.display, 18), v, x, tabs_y + 35.5, .left, tab_w - 8, if (on or tab_hover[i]) pal.ink else pal.label);
    }
    hair(ui, 22, tabs_y + 58, W - 44, pal.line);
    const on_x = 22 + @as(f32, @floatFromInt(@backingInt(app.metric))) * tab_w + 6;
    box(ui, .{ .x = on_x, .y = tabs_y + 57, .w = tab_w - 20, .h = 2 }, .{ .radius = 1, .fill = pal.dot });

    element(ui, "what");
    wrapped(ui, style(.text, 13.5), explain(app), 28, 479 + under, @min(W - 56, 560), 18, 2, pal.label);

    // How the list is made up.
    element(ui, "view");
    for (view_words, view_rects, 0..) |w, r, i| {
        const on = app.grouped == (i == 0);
        if (on) box(ui, r, .{ .radius = 9, .fill = pal.button, .border = .{ .width = 1, .color = pal.line } });
        _ = put(ui, style(.medium, 13), w, r.x + r.w / 2, r.y + 15, .middle, null, if (on or view_hover[i]) pal.ink else pal.quiet);
    }
    var count: usize = 0;
    for (app.model.procs.items) |p| count += @intFromBool(p.alive);
    var b: [48]u8 = undefined;
    element(ui, "count");
    if (count > 0) _ = put(ui, numbers(.text, 12), app.fmt("{s} running", .{words.many(count, "process", &b)}), W - 28, 535 + under, .right, null, pal.quiet);

    rowsView(ui, app, pal, W, H, 584 + under);
    foot(ui, app, pal, W, H);
    if (seen) |s| tip(ui, app, pal, W, s);
}

fn heading(ui: *Ui, app: *App, pal: *const Pal, W: f32) void {
    const m = &app.model;
    const used = m.total(.mem);
    const top_mem = hungriest(app, .mem);
    const top_cpu = hungriest(app, .cpu);
    var b: [32]u8 = undefined;
    var say: []const u8 = "All calm";
    var sub: []const u8 = "Nothing is slowing your PC down.";
    const cpu = app.recent(&m.totals[@backingInt(Metric.cpu)], 3);
    if (m.now == 0) {
        say = "Having a look …";
        sub = "The numbers come in a moment.";
    } else if (m.memory > 0 and used / m.memory > 0.85) {
        say = "Memory is nearly full";
        if (top_mem) |i| sub = app.fmt("{s} holds {s} of {d:.0} GB. Closing it will help.", .{ i.name, words.amount(.mem, m.of(i, .mem), &b), installed(m.memory) });
    } else if (m.degrees != null and m.degrees.? >= 92) {
        say = "Your PC is very hot";
        sub = app.fmt("The processor is at {d:.0} °C. Check that air can get to its fans.", .{m.degrees.?});
    } else if (app.busy) {
        // One app, or a bit of everything?
        if (top_cpu) |i| {
            const his = app.recent(&i.tracks[@backingInt(Metric.cpu)], 3);
            say = if (his > cpu * 0.4) app.fmt("{s} is working hard", .{i.name}) else "Your PC is busy";
        } else say = "Your PC is busy";
        sub = if (cpu > 85) "Other apps may feel slow until it is done." else "There is still room for other apps.";
    }
    element(ui, "say");
    _ = put(ui, .{ .face = Face.display.id(), .size = 27, .spacing = -0.32 }, say, 28, 42, .left, W - 56, pal.ink);
    _ = put(ui, style(.text, 14), sub, 28, 74, .left, W - 56, pal.quiet);
}

/// The app that uses most of `m`, lately.
fn hungriest(app: *const App, m: Metric) ?*Item {
    var best: ?*Item = null;
    var v: f32 = 0;
    for (app.model.apps.items) |i| {
        if (i.sys or !i.alive) continue;
        const x = app.recent(&i.tracks[@backingInt(m)], 3);
        if (x > v) {
            v = x;
            best = i;
        }
    }
    return best;
}

fn explain(app: *App) []const u8 {
    const m = &app.model;
    return switch (app.metric) {
        .cpu => blk: {
            const start = "How hard your PC is thinking. At 100% it can’t go any faster, and apps start to wait for each other.";
            const t = m.degrees orelse break :blk start;
            break :blk app.fmt("{s} It is {d:.0}\u{a0}°C, which is {s}.", .{ start, t, if (t < 70) "normal" else if (t < 90) "warm but fine" else "very hot" });
        },
        .mem => app.fmt("What open apps keep within reach. You have {d:.0}\u{a0}GB. When it is full, the PC gets slow. {d:.1}\u{a0}GB is still free.", .{ installed(m.memory), @max(0, m.memory - m.total(.mem)) }),
        .gpu => if (!m.has_gpu) "The part that draws the screen. Watchtower can’t read this graphics card yet." else if (!m.gpu_shares) "The part that draws the screen. This card only tells the total, not which app uses it." else "The part that draws the screen. Video and games use it most.",
        .disk => "How much is being read and saved right now. Copying and opening big files uses it.",
        .net => "How much is coming in and going out. Linux only tells the total, not each app’s part.",
    };
}

const Hold = struct { second: usize, x: f32, y: f32, top: f32 };

/// The glow, its words and its key. What the pointer points at in it, if anything.
fn picture(ui: *Ui, app: *App, pal: *const Pal, is_dark: bool, W: f32, gh: f32) ?Hold {
    const m = &app.model;
    const r: Rect = .{ .x = 0, .y = 92, .w = W, .h = gh };
    const h = ui.handle("glow", r);
    while (ui.dragged(h)) |_| {}
    const span = W - 2 * glow.side;
    const step = span / glow.seconds;
    var at: ?usize = null;
    if (h.hovered or h.held) if (ui.pointer) |p| if (p.x >= glow.side - 14 and p.x <= W - glow.side + 14 and m.now > 1) {
        at = @intFromFloat(std.math.clamp(@floor((p.x - glow.side) / step), 0, glow.seconds - 1));
    };
    if (at == null) app.held = null else if (app.held == null) app.held = m.now;
    const end = app.held orelse m.now;
    const top = topOf(app, app.metric, end);
    const k = @backingInt(app.metric);
    const who = app.who();

    // It slides one second to the left when one comes, a whole pixel at a time.
    const factor = ui.info.scale.factor();
    var shift: f32 = 0;
    if (app.held == null and ui.motion and m.now > 1) {
        const gone = ui.time() -| app.came;
        if (gone < slide_ns) {
            const part = @as(f32, @floatFromInt(gone)) / slide_ns;
            const left = 1 - part;
            const whole = step * factor;
            shift = @round(whole * left * left * left);
            if (shift >= 1) {
                const next = 1 - std.math.cbrt((shift - 0.5) / whole);
                ui.request(.{ .at = @max(ui.time() + std.time.ns_per_ms, app.came + @as(u64, @intFromFloat(@max(0, next) * slide_ns))) });
            }
        }
    }

    const d = r.snap(ui.info.scale);
    var pic: glow.Picture = .{ .width = d.width(), .height = d.height(), .scale = factor, .dark = is_dark, .all = @splat(0), .one = @splat(0), .shift = shift };
    for (0..glow.seconds) |i| {
        const back = glow.seconds - 1 - i;
        // The first look has no numbers yet, but for memory.
        if (end < back + 2) {
            pic.blank = @intCast(i + 1);
            continue;
        }
        pic.all[i] = model_mod.at(&m.totals[k], end - back) / top;
        if (who) |w| pic.one[i] = model_mod.at(&w.tracks[k], end - back) / top;
    }
    var hash: std.hash.Wyhash = .init(1);
    hash.update(std.mem.asBytes(&pic.all));
    hash.update(std.mem.asBytes(&pic.one));
    hash.update(std.mem.asBytes(&[_]u32{ pic.width, pic.height, pic.blank, @bitCast(shift), ui.info.scale.per120, @intFromBool(is_dark) }));
    const now = hash.final() | 1;
    if (now != app.painted) {
        app.painter.paint(&pic) catch return null;
        app.painted = now;
        app.paints += 1;
    }
    element(ui, "glow");
    ui.list.image(.{ .rect = r, .image = .{ .pixels = app.painter.pixels, .width = pic.width, .height = pic.height, .id = now } }) catch |e| ui.fail(e);

    // The top, as a dashed line.
    element(ui, "scale");
    const top_y = ui.info.scale.snap(r.y + glow.top);
    const tw = topWords(app, app.metric, top);
    const tw_w = text.measure(ui.fonts, style(.text, 11.5), tw);
    var x: f32 = glow.side;
    while (x < W - glow.side - tw_w - 14) : (x += 8) box(ui, .{ .x = x, .y = top_y, .w = 3, .h = 1 / factor * @floor(factor) }, .{ .fill = pal.dash });
    // Not over a full picture, nor where the pointer's line comes past.
    if (at == null and pic.all[glow.seconds - 2] < 0.84) _ = put(ui, style(.text, 11.5), tw, W - glow.side, top_y, .right, null, pal.quiet);
    const late = m.now - end;
    var b1: [48]u8 = undefined;
    var b2: [48]u8 = undefined;
    const low = r.bottom() - 10;
    _ = put(ui, style(.text, 11.5), app.fmt("{s}", .{words.back(60 + late, &b1)}), glow.side, low, .left, null, pal.quiet);
    _ = put(ui, style(.text, 11.5), if (late == 0) "now" else words.back(late, &b2), W - glow.side, low, .right, null, pal.quiet);

    // What the colours are.
    element(ui, "key");
    const mid = r.bottom() + 20;
    var kx: f32 = glow.side;
    var b: [32]u8 = undefined;
    if (who) |w| if (app.shares(app.metric)) {
        circle(ui, kx + 4, mid, 4, pal.dot);
        const v = if (app.metric == .disk and w.no_io) "" else words.amount(app.metric, m.of(w, app.metric), &b);
        kx += 15 + put(ui, numbers(.text, 13), app.fmt("{s} {s}", .{ w.name, v }), kx + 15, mid, .left, W - 280, pal.label) + 18;
    };
    if (m.now > 1) circle(ui, kx + 4, mid, 4, pal.blue);
    const of_all = if (app.metric == .mem) app.fmt(" of {s}", .{tw}) else "";
    if (m.now > 1) _ = put(ui, numbers(.text, 13), app.fmt("everything together {s}{s}", .{ words.whole(app.metric, m.total(app.metric), &b), of_all }), kx + 15, mid, .left, null, pal.label);

    const i = at orelse return null;
    if (i < pic.blank) return null;
    const px = ui.info.scale.snap(glow.side + (@as(f32, @floatFromInt(i)) + 0.5) * step);
    const py = r.y + glow.lineY(gh, pic.all[i]);
    element(ui, "at");
    box(ui, .{ .x = px, .y = r.y + 18, .w = 1, .h = gh - 58 }, .{ .fill = pal.ink.withAlpha(0.55) });
    circle(ui, px + 0.5, py, 5.5, pal.blue);
    circle(ui, px + 0.5, py, 3, .white);
    return .{ .second = i, .x = px, .y = py, .top = r.y };
}

/// What the numbers were at the second pointed at.
fn tip(ui: *Ui, app: *App, pal: *const Pal, W: f32, at: Hold) void {
    const m = &app.model;
    const end = app.held orelse m.now;
    const t = end - (glow.seconds - 1 - at.second);
    const k = @backingInt(app.metric);
    // The three that used most, and the one in pink.
    var best: [4]?*Item = @splat(null);
    var n: usize = 0;
    if (app.shares(app.metric)) {
        for (if (app.grouped) m.apps.items else m.procs.items) |i| {
            const v = model_mod.at(&i.tracks[k], t);
            if (v <= 0) continue;
            var j = n;
            while (j > 0 and model_mod.at(&best[j - 1].?.tracks[k], t) < v) : (j -= 1) if (j < 3) {
                best[j] = best[j - 1];
            };
            if (j < 3) {
                best[j] = i;
                n = @min(3, n + 1);
            }
        }
        if (app.who()) |w| {
            const there = for (best[0..n]) |x| {
                if (x == w) break true;
            } else false;
            if (!there) {
                if (n > 2) n = 2;
                var to = n;
                for (best[0..n], 0..) |x, i| if (x == w.app) {
                    to = i + 1;
                };
                var j = n;
                while (j > to) : (j -= 1) best[j] = best[j - 1];
                best[to] = w;
                n += 1;
            }
        }
    }
    const w: f32 = 252;
    const h: f32 = 11 + 16 + 7 + 22 * @as(f32, @floatFromInt(1 + n)) + 11;
    const x = @round(if (at.x + 16 + w < W - 8) at.x + 16 else if (at.x - 16 - w > 8) at.x - 16 - w else std.math.clamp(at.x - w / 2, 8, W - w - 8));
    const y = at.top + 14;
    element(ui, "tip");
    ui.list.box(.{ .x = x, .y = y, .w = w, .h = h }, .{ .radius = 13, .fill = pal.card, .border = .{ .width = 1, .color = pal.line } }, .{ .dy = 8, .blur = 24, .color = pal.shadow }) catch |e| ui.fail(e);
    var b: [48]u8 = undefined;
    _ = put(ui, style(.medium, 12), app.fmt("{s}", .{words.back(m.now - t, &b)}), x + 15, y + 19, .left, w - 30, pal.quiet);
    const Line = struct { []const u8, ?*Item, Color, []const u8 };
    var mid = y + 45;
    for (0..n + 1) |i| {
        const l: Line = if (i == 0) .{ "Everything together", null, pal.blue, words.whole(app.metric, model_mod.at(&m.totals[k], t), &b) } else blk: {
            const it = best[i - 1].?;
            break :blk .{ it.name, it, if (it == app.who()) pal.dot else pal.track, words.amount(app.metric, model_mod.at(&it.tracks[k], t), &b) };
        };
        circle(ui, x + 19, mid, 4, l[2]);
        const vw = put(ui, numbers(.medium, 13), l[3], x + w - 15, mid, .right, null, pal.ink);
        _ = put(ui, style(.text, 13), l[0], x + 31, mid, .left, w - 31 - 15 - vw - 10, pal.label);
        mid += 22;
    }
}

const columns = struct {
    /// Right edges, from the window's right.
    const second = 28;
    const first = second + 66 + 10;
    const started = first + 118 + 18;
    const id = started + 90 + 10;
    const name_end = id + 86 + 10;
};

fn rowsView(ui: *Ui, app: *App, pal: *const Pal, W: f32, H: f32, start: f32) void {
    const m = &app.model;
    const other: Metric = if (app.metric == .mem) .cpu else .mem;
    element(ui, "columns");
    const head = style(.text, 12);
    _ = put(ui, head, if (app.grouped) "App" else "Process", 84, start - 14, .left, null, pal.quiet);
    _ = put(ui, head, "Process ID", W - columns.id, start - 14, .right, null, pal.quiet);
    _ = put(ui, head, "Started", W - columns.started, start - 14, .right, null, pal.quiet);
    _ = put(ui, head, tabName(app.metric), W - columns.first, start - 14, .right, null, pal.quiet);
    _ = put(ui, head, tabName(other), W - columns.second, start - 14, .right, null, pal.quiet);

    const area: Rect = .{ .x = 0, .y = start, .w = W, .h = @max(0, H - foot_height - start) };
    app.list = area;
    app.in_list = if (ui.pointer) |p| area.contains(p.x, p.y) else false;
    const each: f32 = row_height + row_gap;
    const long = @as(f32, @floatFromInt(app.rows.items.len)) * each + 6;
    app.scroll_most = @max(0, long - area.h);
    if (app.reveal) {
        app.reveal = false;
        for (app.rows.items, 0..) |r, i| if (r.item.id == app.picked) {
            const y = @as(f32, @floatFromInt(i)) * each;
            app.scroll = std.math.clamp(app.scroll, y + row_height + 8 - area.h, @max(y + row_height + 8 - area.h, y));
        };
    }
    app.scroll = ui.info.scale.snap(std.math.clamp(app.scroll, 0, app.scroll_most));

    ui.list.pushClip(area) catch |e| ui.fail(e);
    defer ui.list.popClip() catch |e| ui.fail(e);
    // A bar's length is against the most any row uses, so small numbers still show.
    var peak: f32 = 0.0001;
    for (app.rows.items) |r| peak = @max(peak, m.of(r.item, app.metric));
    if (app.metric == .cpu or app.metric == .gpu) peak = @max(peak, 25);
    const now = app.wall();
    const from: usize = @intFromFloat(app.scroll / each);
    const to = @min(app.rows.items.len, from + @as(usize, @intFromFloat(@ceil(area.h / each))) + 1);
    var act: ?struct { item: *Item, fold: bool } = null;
    for (@min(from, to)..to) |i| {
        const it = app.rows.items[i].item;
        const sub = app.rows.items[i].sub;
        const r: Rect = .{ .x = 18, .y = area.y + @as(f32, @floatFromInt(i)) * each - app.scroll, .w = W - 40, .h = row_height };
        const mid = r.y + row_height / 2;
        const h = handleN(ui, "row", it.id, r);
        if (clicked(ui, h, r)) act = .{ .item = it, .fold = false };
        elementN(ui, "row", it.id);
        const on = app.picked == it.id;
        const folds = it.app == null and it.parts > 1;
        const fr: Rect = .{ .x = r.x + 2, .y = r.y, .w = 28, .h = row_height };
        const fh: ?zui.ui.drag.Handle = if (folds) handleN(ui, "fold", it.id, fr) else null;
        if (fh) |f| if (clicked(ui, f, fr)) {
            act = .{ .item = it, .fold = true };
        };
        if (on) {
            box(ui, r, .{ .radius = 10, .fill = pal.pick });
        } else if (h.hovered or h.held or (fh != null and fh.?.hovered)) box(ui, r, .{ .radius = 10, .fill = pal.hover });
        if (fh) |f| arrow(ui, r.x + 14, mid, app.open.contains(it.id), if (f.hovered) pal.ink else pal.quiet);
        if (!sub) icon(ui, app, pal, it, 50, mid);

        const small = numbers(.text, 13);
        const name_x: f32 = 84;
        const room = W - columns.name_end - name_x;
        const strong = style(if (sub) .text else .medium, 13.5);
        const nw = put(ui, strong, it.name, name_x, mid, .left, room, pal.ink);
        if (it.app != null and it.words.len > 0) {
            const need = text.measure(ui.fonts, style(.text, 12.5), it.words);
            if (nw + 9 + need <= room) _ = put(ui, style(.text, 12.5), it.words, name_x + nw + 9, mid, .left, null, pal.quiet);
        }
        var b: [48]u8 = undefined;
        const id = if (it.app != null) app.fmt("{d}", .{it.pid}) else if (it.parts > 1) app.fmt("{s}", .{words.many(it.parts, "process", &b)}) else if (only(m, it)) |p| app.fmt("{d}", .{p.pid}) else "";
        _ = put(ui, small, id, W - columns.id, mid, .right, null, pal.quiet);
        if (it.started < std.math.maxInt(i64)) _ = put(ui, small, words.clock(it.started, now, app.twelve, &b), W - columns.started, mid, .right, null, pal.quiet);
        const v = m.of(it, app.metric);
        if (app.shares(app.metric) and !(app.metric == .disk and it.no_io)) {
            const bar: Rect = .{ .x = W - columns.first - 118, .y = mid - 2, .w = 46, .h = 4 };
            box(ui, bar, .{ .radius = 2, .exponent = draw.circle_exponent, .fill = pal.track });
            const part = @min(1, v / peak) * bar.w;
            if (part >= 1) box(ui, .{ .x = bar.x, .y = bar.y, .w = @max(4, part), .h = 4 }, .{ .radius = 2, .exponent = draw.circle_exponent, .fill = pal.dot });
            _ = put(ui, numbers(.text, 13.5), words.amount(app.metric, v, &b), W - columns.first, mid, .right, null, pal.ink);
        } else _ = put(ui, numbers(.text, 13.5), "–", W - columns.first, mid, .right, null, pal.quiet);
        _ = put(ui, numbers(.text, 13.5), words.amount(other, m.of(it, other), &b), W - columns.second, mid, .right, null, pal.label);
    }
    if (app.scroll_most > 0) {
        element(ui, "scrollbar");
        const track: Rect = .{ .x = W - 13, .y = area.y + 2, .w = 5, .h = area.h - 6 };
        const size = @max(28, track.h * area.h / long);
        const y = track.y + (track.h - size) * app.scroll / app.scroll_most;
        const grip = ui.handle("scrollbar", .{ .x = W - 18, .y = track.y, .w = 15, .h = track.h });
        while (ui.dragged(grip)) |d| switch (d.phase) {
            .grab, .move => {
                app.scroll = std.math.clamp((d.y - size / 2 - track.y) / @max(1, track.h - size), 0, 1) * app.scroll_most;
                ui.refresh();
            },
            else => {},
        };
        box(ui, .{ .x = track.x, .y = y, .w = 5, .h = size }, .{ .radius = 2.5, .exponent = draw.circle_exponent, .fill = if (grip.hovered or grip.held) pal.quiet.withAlpha(0.6) else pal.track });
    }
    if (act) |a| {
        if (a.fold) app.fold(a.item, null) else app.pick(if (app.picked == a.item.id) null else a.item.id);
        ui.refresh();
    }
}

fn only(m: *const Model, app: *const Item) ?*Item {
    for (m.procs.items) |p| if (p.alive and p.app == app) return p;
    return null;
}

fn arrow(ui: *Ui, cx: f32, cy: f32, down: bool, c: Color) void {
    const right = [_][2]f32{ .{ 3.2, 1.5 }, .{ 6.8, 5 }, .{ 3.2, 8.5 } };
    const below = [_][2]f32{ .{ 1.5, 3.2 }, .{ 5, 6.8 }, .{ 8.5, 3.2 } };
    ui.list.path(.{ .x = cx - 5, .y = cy - 5, .w = 10, .h = 10 }, .{ 10, 10 }, &.{if (down) &below else &right}, .{ .stroke = c, .stroke_width = 1.6 }) catch |e| ui.fail(e);
}

fn icon(ui: *Ui, app: *App, pal: *const Pal, it: *const Item, x: f32, mid: f32) void {
    const r: Rect = .{ .x = x, .y = mid - 12, .w = 24, .h = 24 };
    const of = it.app orelse it;
    if (app.icons) |icons| {
        const px: u32 = @intCast(@max(1, r.snap(ui.info.scale).width()));
        const names: []const []const u8 = if (of.desktop) &.{ "user-desktop", "desktop", "preferences-desktop" } else if (of.sys) &.{ "applications-system", "preferences-system", "system-run" } else &.{of.icon};
        const img = for (names) |n| {
            if (icons.get(n, px)) |i| break i;
        } else null;
        if (icons.more) ui.request(.{ .at = ui.time() + 5 * std.time.ns_per_ms });
        if (img) |i| {
            ui.list.image(.{ .rect = r, .image = i }) catch |e| ui.fail(e);
            return;
        }
    }
    box(ui, r, .{ .radius = 9, .fill = pal.track });
    var letter: [4]u8 = undefined;
    const n = std.unicode.utf8ByteSequenceLength(if (of.name.len > 0) of.name[0] else '?') catch 1;
    const first = if (of.name.len >= n) of.name[0..n] else "?";
    @memcpy(letter[0..first.len], first);
    if (first.len == 1) letter[0] = std.ascii.toUpper(letter[0]);
    _ = put(ui, style(.strong, 12), letter[0..first.len], x + 12, mid, .middle, null, pal.label);
}

fn foot(ui: *Ui, app: *App, pal: *const Pal, W: f32, H: f32) void {
    const m = &app.model;
    const y = H - foot_height;
    const mid = y + foot_height / 2;
    element(ui, "foot");
    hair(ui, 0, y, W, pal.line);
    var x = W - 20;
    const plain = style(.text, 13);
    if (app.note.len > 0 and m.now >= app.note_until) app.note = "";
    const i = app.item() orelse {
        const s = if (app.note.len > 0) app.note else if (app.grouped) "Click an app to see its share in the picture, or to close it." else "A process is one running piece of an app. Click one to see its share.";
        element(ui, "foot words");
        _ = put(ui, plain, s, 28, mid, .left, W - 56, pal.quiet);
        return;
    };
    var hit = false;
    if (app.ask) |force| {
        x = button(ui, pal, if (force) "Force stop now" else "Close it", x, mid, if (force) pal.hard else pal.ink, &hit) - 8;
        if (app.asked_at == 0) app.asked_at = ui.time();
        const ok = hit and ui.time() -| app.asked_at > 400 * std.time.ns_per_ms;
        x = button(ui, pal, "Cancel", x, mid, pal.ink, &hit) - 16;
        if (hit) app.ask = null else if (ok) app.yes();
        if (hit or ok) ui.refresh();
        element(ui, "foot words");
        _ = put(ui, style(.strong, 13), if (force) app.fmt("Force {s} to stop?", .{i.name}) else app.fmt("Close {s}?", .{i.name}), 28, mid - 9, .left, x - 28, pal.ink);
        _ = put(ui, plain, "Anything not saved is lost.", 28, mid + 9, .left, x - 28, pal.quiet);
        return;
    }
    if (App.closable(i)) {
        x = button(ui, pal, "Force stop", x, mid, pal.hard, &hit) - 8;
        if (hit) app.askTo(true);
        const force = hit;
        x = button(ui, pal, "Close", x, mid, pal.ink, &hit) - 16;
        if (hit) app.askTo(false);
        if (hit or force) ui.refresh();
    }
    element(ui, "foot words");
    const room = x - 28;
    var b: [48]u8 = undefined;
    const nw = put(ui, style(.strong, 13), i.name, 28, mid - 9, .left, room * 0.6, pal.ink);
    const about = if (i.app != null) app.fmt(", process ID {d}", .{i.pid}) else if (i.parts > 1) app.fmt(", {s}", .{words.many(i.parts, "process", &b)}) else if (only(m, i)) |p| app.fmt(", process ID {d}", .{p.pid}) else "";
    _ = put(ui, numbers(.text, 13), about, 28 + nw, mid - 9, .left, room - nw, pal.quiet);
    const since = if (i.started < std.math.maxInt(i64)) words.ago(app.wall() - i.started, &b) else "a moment";
    const low = if (app.note.len > 0) app.note else if (i.app) |a| app.fmt("Part of {s}, started {s} ago.{s}", .{ a.name, since, if (i.sys) " It has to keep running." else if (a.parts > 1 and stop.leads(m, i)) " Closing it closes the whole app." else "" }) else app.fmt("Started {s} ago.{s}", .{ since, if (i.sys) " It has to keep running." else "" });
    _ = put(ui, plain, low, 28, mid + 9, .left, room, pal.quiet);
}
