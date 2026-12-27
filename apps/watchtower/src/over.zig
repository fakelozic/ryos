//! What lies over the page: the menus, the questions and small windows, and short notes.

const std = @import("std");
const zui = @import("zui");
const app_mod = @import("app.zig");
const model_mod = @import("model.zig");
const columns = @import("columns.zig");
const look = @import("look.zig");
const words = @import("words.zig");
const table = @import("table.zig");
const view_mod = @import("view.zig");
const inspect = @import("inspect.zig");
const startup = @import("startup.zig");

const draw = zui.draw;
const Ui = zui.Ui;
const Rect = draw.Rect;
const App = app_mod.App;
const Metric = model_mod.Metric;
const Pal = look.Pal;
const put = look.put;
const style = look.style;

pub fn view(ui: *Ui, app: *App, pal: *const Pal, W: f32, H: f32) void {
    // A right click that hit no row closes what is open.
    if (app.right != null) {
        app.right = null;
        app.menu = null;
    }
    if (app.menu != null) menu(ui, app, pal, W, H);
    if (app.dialog != null) dialog(ui, app, pal, W, H);
    if (app.note.len > 0) {
        const st = style(.text, 13);
        const w = @min(W - 24, @ceil(look.wide(ui, st, app.note)) + 28);
        const r: Rect = .{ .x = @round((W - w) / 2), .y = H - table.foot_height - 50, .w = w, .h = 36 };
        look.element(ui, "note");
        ui.list.box(r, .{ .radius = 8, .fill = pal.elev, .border = look.raised(pal) }, .{ .dy = 4, .blur = 14, .color = draw.Color.black.withAlpha(0.16) }) catch |e| ui.fail(e);
        _ = put(ui, st, app.note, r.x + w / 2, r.y + 18, .middle, w - 24, pal.ink);
    }
}

// ── menus ───────────────────────────────────────────────────────────────────────────────────

const Do = union(enum) {
    range: app_mod.Range,
    warm: look.Warm,
    compact,
    column: columns.Column,
    automatic,
    look,
    pressure,
    users,
    save,
    help,
    inspect,
    control,
    unlock,
    end,
    force,
};
/// Room for what the switch for the recorder says, whatever it is: nothing moves when that changes.
const recording_lines = 3;

const Line = union(enum) {
    /// A small heading.
    head: []const u8,
    rule,
    /// "Keep recording when closed", its switch, and what it does.
    recording,
    act: struct { words: []const u8, do: Do, symbol: ?look.Symbol = null, on: bool = false, bad: bool = false },

    fn height(l: Line) f32 {
        return switch (l) {
            .head => 27,
            .rule => 11,
            .act => 33,
            .recording => 33 + recording_lines * 19 + 9,
        };
    }
};

fn menu(ui: *Ui, app: *App, pal: *const Pal, W: f32, H: f32) void {
    var buf: [40]Line = undefined;
    var l: std.ArrayList(Line) = .initBuffer(&buf);
    const edge = view_mod.edgeOf(W);
    const wide: f32 = if (app.menu.? == .more) 300 else 229;
    // Its right edge and its top, or a point it opens from.
    var right = W - edge;
    var y: f32 = 0;
    switch (app.menu.?) {
        .range => {
            l.appendAssumeCapacity(.{ .head = "History" });
            for (std.enums.values(app_mod.Range)) |r| l.appendAssumeCapacity(.{ .act = .{ .words = r.words(), .do = .{ .range = r }, .on = app.range == r } });
            y = view_mod.bar_height + 56;
        },
        .style => {
            l.appendAssumeCapacity(.{ .head = "Graph colours" });
            l.appendAssumeCapacity(.{ .act = .{ .words = "Blue", .do = .{ .warm = .blue }, .on = pal.tint == .own } });
            l.appendAssumeCapacity(.{ .act = .{ .words = "Blue and orange", .do = .{ .warm = .orange }, .on = pal.tint == .orange } });
            l.appendAssumeCapacity(.{ .act = .{ .words = "Blue and pink", .do = .{ .warm = .pink }, .on = pal.tint == .pink } });
            y = view_mod.bar_height - 2;
            right = view_mod.toolsEnd(W) - 70;
        },
        .more => {
            if (!app.ours) l.appendAssumeCapacity(.{ .act = .{ .words = if (pal.light) "Dark mode" else "Light mode", .do = .look, .symbol = if (pal.light) .moon else .sun } });
            for ([_]Line{
                .{ .act = .{ .words = "Resource pressure", .do = .pressure, .symbol = .line } },
                .{ .act = .{ .words = "Users", .do = .users, .symbol = .user } },
                .{ .act = .{ .words = "Export activity as CSV", .do = .save, .symbol = .download } },
                .{ .act = .{ .words = "Shortcuts and filters", .do = .help, .symbol = .keyboard } },
            }) |x| l.appendAssumeCapacity(x);
            if (app.rights == .off or app.rights == .refused) l.appendAssumeCapacity(.{ .act = .{ .words = "Unlock all numbers", .do = .unlock, .symbol = .lock } });
            l.appendAssumeCapacity(.rule);
            l.appendAssumeCapacity(.recording);
            y = view_mod.bar_height - 2;
            right = view_mod.toolsEnd(W);
        },
        .columns => {
            l.appendAssumeCapacity(.{ .act = .{ .words = "Compact rows", .do = .compact, .on = app.settings.compact } });
            l.appendAssumeCapacity(.rule);
            l.appendAssumeCapacity(.{ .head = "Columns" });
            const set = table.shown(app, W);
            for (std.enums.values(columns.Column)) |c| {
                if (c != .name) l.appendAssumeCapacity(.{ .act = .{ .words = c.title(), .do = .{ .column = c }, .on = set.contains(c) } });
            }
            l.appendAssumeCapacity(.rule);
            l.appendAssumeCapacity(.{ .act = .{ .words = "Choose for me", .do = .automatic, .on = app.chosen == null } });
            y = app.list.y - 37 - 10 + 6;
        },
        .row => |p| {
            const i = app.item() orelse {
                app.menu = null;
                return;
            };
            if (!i.kind.bare()) l.appendAssumeCapacity(.{ .act = .{ .words = app.fmt("Inspect {s}", .{i.name}), .do = .inspect, .symbol = .inspect } });
            if (i.kind.bare()) l.appendAssumeCapacity(.{ .head = "Memory only, not an app" }) else if (app.closable(i)) {
                l.appendAssumeCapacity(.{ .act = .{ .words = "Process controls", .do = .control, .symbol = .sliders } });
                l.appendAssumeCapacity(.rule);
                l.appendAssumeCapacity(.{ .act = .{ .words = "End task", .do = .end, .symbol = .close } });
                l.appendAssumeCapacity(.{ .act = .{ .words = "Force stop", .do = .force, .symbol = .info, .bad = true } });
            } else l.appendAssumeCapacity(.{ .head = if (app.pin != null) "Go live to end this" else "This has to keep running" });
            right = p[0] + wide;
            y = p[1];
        },
    }
    var tall: f32 = 10;
    for (l.items) |x| tall += x.height();
    const high = @min(@min(tall, 420), H - 16);
    if (y + high > H - 8) y = @max(8, if (app.menu.? == .columns) H - high - 8 else y - high - 6);
    if (app.menu.? == .columns and y > app.list.y - 60 - high and H - 8 - (app.list.y - 41) < high) y = @max(8, app.list.y - 41 - 38 - high);
    const x = std.math.clamp(@round(right - wide), 5, @max(5, W - wide - 5));
    const r: Rect = .{ .x = x, .y = @round(y), .w = wide, .h = high };
    app.menu_rect = r;
    app.menu_most = tall - high;
    app.menu_scroll = std.math.clamp(app.menu_scroll, 0, app.menu_most);

    // A press beside it closes it, and does nothing else.
    const away = ui.handle("away", .{ .x = 0, .y = 0, .w = W, .h = H });
    while (ui.dragged(away)) |d| if (d.phase == .grab) {
        app.menu = null;
        ui.refresh();
    };
    const plate = ui.handle("menu", r);
    while (ui.dragged(plate)) |_| {}
    look.element(ui, "menu");
    look.sheet(ui, pal, r, 10);
    ui.list.pushClip(.{ .x = r.x, .y = r.y + 1, .w = r.w, .h = r.h - 2 }) catch |e| ui.fail(e);
    defer ui.list.popClip() catch |e| ui.fail(e);
    const st = style(.medium, 13);
    var top = r.y + 5 - app.menu_scroll;
    var done: ?Do = null;
    for (l.items, 0..) |line, n| {
        const h = line.height();
        defer top += h;
        if (top + h < r.y or top > r.bottom()) continue;
        switch (line) {
            .head => |w| _ = put(ui, style(.text, 12.5), w, r.x + 15, top + 15, .left, wide - 30, pal.sub),
            .rule => look.hair(ui, r.x + 10, top + 5, wide - 20, pal.hair),
            .recording => {
                const lr: Rect = .{ .x = r.x + 5, .y = top + 0.5, .w = wide - 10, .h = 32 };
                const p = ui.handle("recording", lr);
                if (look.clicked(ui, p, lr)) {
                    app.recording.flip();
                    ui.refresh();
                }
                look.element(ui, "recording");
                const lit = p.hovered or p.held;
                if (lit) look.box(ui, lr, .{ .radius = 6, .fill = if (p.held) pal.track.withAlpha(0.55) else pal.fade });
                const mid = lr.y + 16;
                look.symbol(ui, .history, lr.x + 10, mid, 16, if (lit) pal.ink else pal.txt);
                _ = put(ui, st, "Keep recording when closed", lr.x + 36, mid, .left, lr.w - 36 - 10 - 34 - 10, if (lit) pal.ink else pal.txt);
                // Not known for a moment: rather none than one that slides at once.
                if (app.recording.on()) |on| startup.knob(ui, app, pal, .{ .x = lr.right() - 10 - 34, .y = mid - 10, .w = 34, .h = 20 }, std.hash.Wyhash.hash(0, "recording"), on, lit);
                const say = app.recording.words();
                _ = look.wrapped(ui, style(.text, 13), say[0], lr.x + 36, lr.bottom() + 9, lr.w - 46, 19, recording_lines, if (say[1]) pal.bad else pal.sub);
            },
            .act => |a| {
                const lr: Rect = .{ .x = r.x + 5, .y = top + 0.5, .w = wide - 10, .h = 32 };
                const p = look.handleN(ui, "line", n, lr);
                if (look.clicked(ui, p, lr)) done = a.do;
                look.elementN(ui, "line", n);
                const lit = p.hovered or p.held;
                if (lit) look.box(ui, lr, .{ .radius = 6, .fill = if (p.held) pal.track.withAlpha(0.55) else pal.fade });
                const mid = lr.y + 16;
                const ink = if (a.bad) pal.bad else if (lit) pal.ink else pal.txt;
                var at = lr.x + 10;
                if (a.symbol) |s| {
                    look.symbol(ui, s, at, mid, 16, ink);
                    at += 26;
                }
                if (a.do == .warm) {
                    look.swatch(ui, at + 8, mid, 8, a.do.warm);
                    at += 26;
                }
                _ = put(ui, st, a.words, at, mid, .left, lr.right() - 10 - at, ink);
                if (a.on) look.symbol(ui, .check, lr.right() - 10 - 15, mid, 15, pal.ink);
            },
        }
    }
    if (app.menu_most > 0) {
        const size = @max(28, (r.h - 12) * r.h / tall);
        look.box(ui, .{ .x = r.right() - 7, .y = r.y + 6 + (r.h - 12 - size) * app.menu_scroll / app.menu_most, .w = 4, .h = size }, .{ .radius = 2, .exponent = draw.circle_exponent, .fill = pal.track });
    }
    if (done) |d| {
        act(app, d, W);
        ui.refresh();
    }
}

fn act(app: *App, d: Do, W: f32) void {
    switch (d) {
        .range => |r| app.setRange(r),
        .warm => |w| app.setWarm(w),
        .compact => {
            app.settings.compact = !app.settings.compact;
            app.settings_changed = true;
        },
        .column => |c| {
            // The menu stays: one more may be wanted.
            var set = table.shown(app, W);
            if (set.contains(c)) set.remove(c) else set.insert(c);
            app.chosen = set;
            if (app.sort_by) |s| if (!set.contains(s)) app.resetSort();
            return;
        },
        .automatic => app.chosen = null,
        .look => app.turnLook(),
        .pressure => app.show(.pressure),
        .users => app.show(.users),
        .save => app.export_asked = app.model.now,
        .help => app.show(.help),
        .inspect, .control => app.inspectIt(app.picked orelse return, if (d == .control) .control else .overview),
        .unlock => app.show(.unlock),
        .end => app.askTo(false),
        .force => app.askTo(true),
    }
    app.menu = null;
}

// ── small windows ───────────────────────────────────────────────────────────────────────────

fn dialog(ui: *Ui, app: *App, pal: *const Pal, W: f32, H: f32) void {
    if (app.dialog_at == 0) app.dialog_at = ui.time();
    const d = app.dialog.?;
    const high: f32 = switch (d) {
        .end => 152,
        .pressure => 392,
        .users => 74 + 58 * @as(f32, @floatFromInt(@min(7, users(app, null)))),
        .help => 627,
        .inspect => inspect.height,
        .unlock => 262,
        .service => |o| if (o.mine) 152 else 171,
    };
    const w = @min(@as(f32, if (d == .end or d == .unlock or d == .service) 420 else 510), W - 24);
    const h = @min(high, H - 24);
    const r: Rect = .{ .x = @round((W - w) / 2), .y = @round((H - h) * 0.42), .w = w, .h = h };
    const away = ui.handle("shade", .{ .x = 0, .y = 0, .w = W, .h = H });
    look.element(ui, "shade");
    look.box(ui, .{ .x = 0, .y = 0, .w = W, .h = H }, .{ .fill = .hexAlpha(0x070810, 0.52) });
    // A third click right after the two that opened it isn't meant for this.
    const soon = d == .inspect and ui.time() -| app.dialog_at < 400 * std.time.ns_per_ms;
    while (ui.dragged(away)) |x| if (x.phase == .grab and !soon) {
        app.closeDialog();
        ui.refresh();
    };
    const plate = ui.handle("dialog", r);
    while (ui.dragged(plate)) |_| {}
    look.element(ui, "dialog");
    look.sheet(ui, pal, r, 13);
    const x = r.x + 22;
    const right = r.right() - 22;
    const cr: Rect = .{ .x = right - 31 + 7, .y = r.y + 14, .w = 31, .h = 31 };
    const c = look.press(ui, pal, "Close this", cr, 6);
    look.symbol(ui, .close, cr.x + 6.5, cr.y + 15.5, 18, if (c.over) pal.ink else pal.sub);
    if (c.hit) {
        app.closeDialog();
        ui.refresh();
        return;
    }
    if (d == .inspect) return inspect.view(ui, app, pal, r, cr.x);
    const name = switch (d) {
        .end => |e| app.fmt("{s} {s}?", .{ if (e.force) "Force stop" else "End", if (app.model.byId(e.id)) |i| i.name else "it" }),
        .pressure => "Resource pressure",
        .users => "Users",
        .help => "Shortcuts and filters",
        .inspect => unreachable,
        .unlock => "Unlock all numbers",
        .service => |o| app.fmt("Stop {s}?", .{o.name()}),
    };
    _ = put(ui, .{ .face = look.Face.title.id(), .size = 18, .spacing = -0.5 }, name, x, r.y + 30, .left, cr.x - x - 10, pal.ink);
    switch (d) {
        .end => |e| end(ui, app, pal, r, e),
        .pressure => pressure(ui, app, pal, x, right, r.y + 62),
        .users => {
            _ = users(app, .{ .ui = ui, .pal = pal, .x = x, .right = right, .y = r.y + 60 });
        },
        .help => help(ui, app, pal, x, right, r.y + 66),
        .inspect => unreachable,
        .unlock => unlock(ui, app, pal, r),
        .service => |o| {
            const say = if (o.mine) "Apps that use it may stop working." else "Apps that use it may stop working. Linux will ask for your password.";
            _ = look.wrapped(ui, style(.text, 13), say, x, r.y + 66, r.w - 44, 19, 2, pal.sub);
            answer(ui, app, pal, r, "Stop", pal.bad);
        },
    }
}

/// The two buttons under a question.
fn answer(ui: *Ui, app: *App, pal: *const Pal, r: Rect, yes: []const u8, ink: draw.Color) void {
    const mid = r.bottom() - 38;
    var hit = false;
    var no = false;
    const left = look.button(ui, pal, "yes", yes, r.right() - 22, mid, 32, ink, &hit);
    _ = look.button(ui, pal, "no", "Cancel", left - 7, mid, 32, pal.txt, &no);
    if (no) app.closeDialog() else if (hit and ui.time() -| app.dialog_at > 400 * std.time.ns_per_ms) app.yes();
    if (no or hit) ui.refresh();
}

fn end(ui: *Ui, app: *App, pal: *const Pal, r: Rect, e: app_mod.End) void {
    const i = app.model.byId(e.id) orelse return;
    const x = r.x + 22;
    const st = style(.text, 13);
    const what = if (i.app == null and i.parts > 1) app.fmt("All {d} of its processes", .{i.parts}) else app.fmt("Process {d}", .{i.pid});
    const say = if (e.force) app.fmt("{s} will stop at once. Unsaved work is lost.", .{what}) else app.fmt("{s} will be asked to close.", .{if (i.app == null) "The app" else what});
    // The background work isn't an app: something may lean on it.
    const lean = if (i.kind != .app) app.fmt("{s} Your PC may need it.", .{say}) else say;
    _ = look.wrapped(ui, st, lean, x, r.y + 66, r.w - 44, 19, 2, pal.sub);
    answer(ui, app, pal, r, if (e.force) "Force stop" else "End task", pal.bad);
}

fn unlock(ui: *Ui, app: *App, pal: *const Pal, r: Rect) void {
    const x = r.x + 22;
    const st = style(.text, 13);
    var y = r.y + 64;
    y += look.wrapped(ui, st, "Linux shows some numbers only with your password:", x, y, r.w - 44, 19, 2, pal.sub) * 19 + 8;
    for ([_][]const u8{ "What system processes do with the disk and network", "Which files and connections they have open", "How much power the processor uses" }) |w| {
        look.circle(ui, x + 4, y, 2, pal.hot);
        _ = put(ui, st, w, x + 15, y, .left, r.w - 59, pal.txt);
        y += 23;
    }
    _ = look.wrapped(ui, st, "System Monitor can then only read, and only until you close it.", x, y + 8, r.w - 44, 19, 2, pal.sub);
    answer(ui, app, pal, r, "Enter password", pal.txt);
}

const Pressure = @import("facts.zig").Pressure;

fn pressure(ui: *Ui, app: *App, pal: *const Pal, x: f32, right: f32, top: f32) void {
    const st = style(.text, 13);
    const strong = style(.medium, 13);
    const w = right - x;
    var y = top + look.wrapped(ui, st, "How often did work have to wait? A busy processor can still have very little waiting.", x, top, w, 19, 2, pal.sub) * 19 + 4;
    const col = [_]f32{ x + w * 0.56, x + w * 0.78, right };
    const names = [_][]const u8{ "10 sec", "1 min", "5 min" };
    const Kind = struct { []const u8, Metric, *const Pressure };
    const m = &app.model.pressure;
    const some = [_]Kind{ .{ "Processor", .cpu, &m[0] }, .{ "Memory", .mem, &m[1] }, .{ "Disk", .disk, &m[2] } };
    for (0..2) |part| {
        look.hair(ui, x, y, w, pal.hair);
        y += 24;
        _ = put(ui, style(.strong, 13), if (part == 0) "Something waited" else "Everything waited", x, y, .left, null, pal.ink);
        for (col, names) |cx, n| _ = put(ui, style(.text, 12.5), n, cx, y, .right, null, pal.sub);
        y += 27;
        for (some[part..], 0..) |k, i| {
            var b: [24]u8 = undefined;
            const lr: Rect = .{ .x = x - 7, .y = y - 13, .w = look.wide(ui, strong, k[0]) + 14 + 18, .h = 26 };
            const h = look.handleN(ui, "resource", part * 8 + i, lr);
            if (look.clicked(ui, h, lr)) {
                app.dialog = null;
                app.setMetric(k[1]);
                ui.refresh();
            }
            const over = h.hovered or h.held;
            if (over) look.box(ui, lr, .{ .radius = 6, .fill = pal.fade });
            const nw = put(ui, strong, k[0], x, y, .left, null, if (over) pal.ink else pal.txt);
            look.symbol(ui, .right, x + nw + 4, y, 13, pal.sub);
            for (col, if (part == 0) k[2].some else k[2].full) |cx, v| {
                const t = if (std.math.isNan(v)) "—" else std.fmt.bufPrint(&b, "{d:.2}%", .{v}) catch "";
                _ = put(ui, strong, app.hold(t), cx, y, .right, null, if (v > 10) pal.much else pal.ink);
            }
            y += 27;
        }
        y += 2;
    }
    look.hair(ui, x, y - 4, w, pal.hair);
    _ = look.wrapped(ui, style(.text, 13), "Choose one to see it in the graph.", x, y + 18, w, 18, 1, pal.sub);
}

const Draw = struct { ui: *Ui, pal: *const Pal, x: f32, right: f32, y: f32 };

/// Who has something running, the busiest first. Gives back how many.
fn users(app: *App, to: ?Draw) usize {
    const One = struct { name: []const u8, procs: usize = 0, cpu: f32 = 0, mem: f32 = 0 };
    var buf: [64]One = undefined;
    var l: std.ArrayList(One) = .initBuffer(&buf);
    const eyes = app.eyes();
    for (app.model.procs.items) |p| {
        if (!app.there(p)) continue;
        const u = for (l.items) |*u| {
            if (std.mem.eql(u8, u.name, p.user)) break u;
        } else blk: {
            l.appendBounded(.{ .name = p.user }) catch continue;
            break :blk &l.items[l.items.len - 1];
        };
        u.procs += 1;
        u.cpu += eyes.part(p, .cpu);
        u.mem += eyes.part(p, .mem);
    }
    const S = struct {
        fn before(_: void, a: One, b: One) bool {
            return a.mem > b.mem;
        }
    };
    std.mem.sort(One, l.items, {}, S.before);
    const d = to orelse return l.items.len;
    var y = d.y;
    var b: [3][32]u8 = undefined;
    for (l.items[0..@min(7, l.items.len)], 0..) |u, i| {
        look.hair(d.ui, d.x, y, d.right - d.x, d.pal.hair);
        const mid = y + 29;
        _ = put(d.ui, style(.strong, 13), u.name, d.x, mid - 9, .left, 200, d.pal.ink);
        _ = put(d.ui, style(.text, 13), app.fmt("{s}  ·  CPU {s}  ·  Memory {s}", .{ words.many(u.procs, "process", &b[0]), words.amount(.cpu, u.cpu, &b[1]), words.amount(.mem, u.mem, &b[2]) }), d.x, mid + 10, .left, d.right - d.x - 130, d.pal.sub);
        const w: f32 = 118;
        const r: Rect = .{ .x = d.right - w, .y = mid - 16, .w = w, .h = 32 };
        const h = look.handleN(d.ui, "user", i, r);
        const over = h.hovered or h.held;
        look.box(d.ui, r, .{ .radius = 7, .fill = if (over) d.pal.elev else d.pal.flat, .border = .{ .width = 1, .color = if (over) d.pal.track else d.pal.hair } });
        _ = put(d.ui, style(.medium, 13), "Show processes", r.x + w / 2, mid, .middle, null, if (over) d.pal.ink else d.pal.txt);
        if (look.clicked(d.ui, h, r)) {
            app.dialog = null;
            app.goTo(.activity);
            app.setMode(.processes);
            app.query.set(app.gpa, app.fmt("user:{s}", .{u.name}), 0);
            app.query.move(.on, .all, false);
            app.queryChanged();
            d.ui.refresh();
        }
        y += 58;
    }
    return l.items.len;
}

fn help(ui: *Ui, app: *App, pal: *const Pal, x: f32, right: f32, top: f32) void {
    _ = app;
    const st = style(.text, 13);
    const keys = [_][2][]const u8{
        .{ "Search", "/ or Ctrl F" },
        .{ "Processor, memory, graphics, disk, network", "1 to 5" },
        .{ "Pause, or go live", "Space" },
        .{ "Hide or show the graph", "G" },
        .{ "Step through time", "Left, Right" },
        .{ "Move through the list", "Up, Down" },
        .{ "Fold or unfold the picked row", "Left, Right" },
        .{ "Inspect the picked row", "Enter, or a double click" },
        .{ "Another tab while inspecting", "Left, Right" },
        .{ "End the picked task", "Delete" },
        .{ "Light or dark", "L" },
        .{ "Clear, or go live", "Escape" },
    };
    var y = top;
    for (keys) |k| {
        _ = put(ui, st, k[0], x, y, .left, null, pal.sub);
        _ = put(ui, style(.medium, 13), k[1], right, y, .right, null, pal.ink);
        y += 29;
    }
    y += 2;
    look.hair(ui, x, y - 10, right - x, pal.hair);
    y += 12;
    _ = put(ui, style(.strong, 13.5), "Search for more than names", x, y, .left, null, pal.ink);
    y += 18;
    const terms = [_][2][]const u8{
        .{ "cpu>5", "uses more than 5% of the processor" },
        .{ "mem>1 firefox", "Firefox’s processes with more than 1 GB" },
        .{ "user:root", "what the system runs" },
        .{ "state:disk", "waits for a disk" },
        .{ "net>0.1", "moves more than 0.1 MB a second" },
    };
    look.box(ui, .{ .x = x, .y = y, .w = right - x, .h = 24 * terms.len + 14 }, .{ .radius = 7, .fill = pal.fade });
    y += 19;
    for (terms) |t| {
        _ = put(ui, style(.medium, 13), t[0], x + 12, y, .left, null, pal.ink);
        _ = put(ui, style(.text, 13), t[1], x + 130, y, .left, right - x - 142, pal.sub);
        y += 24;
    }
    _ = put(ui, style(.text, 13), "Also gpu, disk, read, write, down, up, threads, swap, files, pid, cmd.", x, y + 12, .left, right - x, pal.sub);
}
