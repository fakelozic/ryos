//! The first page: one big number's picture, the five to choose from, and who uses them.

const std = @import("std");
const zui = @import("zui");
const app_mod = @import("app.zig");
const model_mod = @import("model.zig");
const glow = @import("shared").light;
const look = @import("look.zig");
const words = @import("words.zig");
const table = @import("table.zig");
const metrics = @import("metrics.zig");
const edgeOf = @import("view.zig").edgeOf;
/// Where the page starts.
const top: f32 = @import("view.zig").bar_height;

const draw = zui.draw;
const Ui = zui.Ui;
const Rect = draw.Rect;
const App = app_mod.App;
const Metric = model_mod.Metric;
const Fact = model_mod.Fact;
const Pal = look.Pal;
const put = look.put;
const style = look.style;

const slide_ns: u64 = 420 * std.time.ns_per_ms;

/// The device behind a number, as people know it.
pub fn device(app: *App, m: Metric) []const u8 {
    const k = &app.model.machine;
    return switch (m) {
        .cpu => k.cpu,
        .mem => if (k.installed > 0) app.fmt("{d:.0} GB {s}", .{ k.installed, k.memory_kind }) else "",
        .gpu => k.gpu,
        .disk => k.disk,
        .net => if (k.link.len > 0) app.fmt("{s} · {s}", .{ k.net, k.link }) else "Not connected",
    };
}

/// Lower than this the graph, its five numbers and the heads leave no three rows for the list: it is as if it were hidden.
pub const graph_from = 680;

pub fn view(ui: *Ui, app: *App, pal: *const Pal, W: f32, H: f32) void {
    const edge = edgeOf(W);
    if (!app.settings.graph or H < graph_from) {
        strip(ui, app, pal, W, edge);
        return table.view(ui, app, pal, W, H, edge, top + strip_height + 28);
    }
    // A low window keeps room for the list.
    const high = @round(@min(std.math.clamp(W * 0.3, 232, 280), @max(130, H - 640)));
    const chart: Rect = .{ .x = 0, .y = top + 83, .w = W, .h = high };
    const y = chart.bottom();

    // The five first: what they change shows in this frame.
    var five: metrics.Metrics = .of(W, y + 54);
    five.press(ui, app, null);

    const s = app.trace();
    const hover = picture(ui, app, pal, s, chart, edge);
    heading(ui, app, pal, s, W, edge);
    legend(ui, app, pal, W, edge, y + 23);

    five.draw(ui, app, pal);
    const low = H < 760;
    if (!low) facts(ui, app, pal, W, edge, y + 149);
    table.view(ui, app, pal, W, H, edge, if (low) y + 158 else y + 197);
    if (hover) |h| tip(ui, app, pal, s, chart, h);
}

const strip_height = 44;

/// In place of all that while the graph is hidden: the five in one line, and the way back from a
/// second gone by.
fn strip(ui: *Ui, app: *App, pal: *const Pal, W: f32, edge: f32) void {
    const mid = top + strip_height / 2;
    var b: [32]u8 = undefined;
    var right = W - edge + 8;
    if (app.pin) |t| {
        const st = style(.medium, 13);
        const say = if (W < 760) "Go live" else app.fmt("{s}  ·  Go live", .{words.second(app.model.wall(t), app.twelve, &b)});
        const w = @ceil(look.wide(ui, st, say)) + 8 + 13 + 7 + 8;
        const r: Rect = .{ .x = right - 8 - w, .y = mid - 14, .w = w, .h = 28 };
        const p = look.press(ui, pal, "live", r, 6);
        if (p.hit) {
            app.key(.space);
            ui.refresh();
        }
        look.box(ui, r, .{ .radius = 6, .fill = pal.sel });
        look.symbol(ui, .play, r.x + 8, mid, 13, pal.hot);
        _ = put(ui, st, say, r.x + 28, mid, .left, null, pal.hot);
        right = r.x - 4;
    }
    const left = edge - 8;
    const gap = 6;
    const each = (right - left - 4 * gap) / 5;
    const pad: f32 = if (each < 110) 7 else 10;
    const st = style(.medium, 13);
    const strong: zui.text.Style = .{ .face = look.Face.strong.id(), .size = 13, .tabular = true };
    for (std.enums.values(Metric), 0..) |m, i| {
        const r: Rect = .{ .x = left + @as(f32, @floatFromInt(i)) * (each + gap), .y = top + 5, .w = each, .h = strip_height - 10 };
        const h = ui.handle(@tagName(m), r);
        if (look.clicked(ui, h, r)) {
            app.setMetric(m);
            ui.refresh();
        }
        const on = m == app.metric;
        const over = h.hovered or h.held;
        look.elementN(ui, "strip", i);
        if (on or over) look.box(ui, r, .{ .radius = 7, .fill = if (on) pal.sel else pal.fade });
        if (on) look.box(ui, .{ .x = r.x, .y = mid - 9, .w = 2, .h = 18 }, .{ .radius = 1, .fill = pal.hot });
        const v = app.hold(words.amount(m, app.model.total(m, app.at()), &b));
        const name = metrics.metricName(m);
        const ink = if (on or over) pal.ink else pal.sub;
        const vw = look.wide(ui, strong, v);
        look.symbol(ui, metrics.metricSymbol(m), r.x + pad, mid, 16, ink);
        if (pad + 16 + 7 + look.wide(ui, st, name) + 8 + vw + pad <= each) _ = put(ui, st, name, r.x + pad + 23, mid, .left, null, ink);
        _ = put(ui, strong, v, r.right() - pad, mid, .right, null, if (on or over) pal.ink else pal.txt);
    }
    look.element(ui, "strip end");
    look.hair(ui, 0, top + strip_height, W, pal.hair);
}

fn heading(ui: *Ui, app: *App, pal: *const Pal, s: *const app_mod.Series, W: f32, edge: f32) void {
    look.element(ui, "title");
    const title = switch (app.metric) {
        .cpu => "CPU usage",
        .mem => "Memory usage",
        .gpu => "GPU usage",
        .disk => "Disk activity",
        .net => "Network traffic",
    };
    const big: zui.text.Style = .{ .face = look.Face.title.id(), .size = 22, .spacing = -0.62 };
    const tw = put(ui, big, title, edge, top + 33, .left, null, pal.ink);

    // Live or not, and how much is shown.
    const range = app.range.words();
    const small = style(.medium, 13);
    const rw = @ceil(look.wide(ui, small, range)) + 14 + 5 + 12;
    const r: Rect = .{ .x = W - edge - rw + 6, .y = top + 21, .w = rw, .h = 30 };
    const p = look.press(ui, pal, "range", r, 6);
    if (p.hit) app.menu = if (app.menu != null and app.menu.? == .range) null else .range;
    _ = put(ui, small, range, r.x + 6, top + 36, .left, null, if (p.over) pal.ink else pal.txt);
    look.symbol(ui, .down, r.right() - 6 - 14, top + 36, 14, if (p.over) pal.ink else pal.txt);
    look.box(ui, .{ .x = r.x - 12, .y = top + 29, .w = look.thin(ui), .h = 15 }, .{ .fill = pal.hair });
    const live = app.pin == null;
    const say = if (live) "Live" else "Go live";
    const lw = @ceil(look.wide(ui, small, say)) + 16 + 7 + if (live) @as(f32, 26) else 13;
    const lr: Rect = .{ .x = r.x - 23 - lw, .y = top + 21, .w = lw, .h = 30 };
    const l = look.press(ui, pal, "live", lr, 6);
    if (l.hit) app.key(.space);
    if (live) {
        look.circle(ui, lr.x + 11, top + 36, 6, pal.good.withAlpha(0.12));
        look.circle(ui, lr.x + 11, top + 36, 3, pal.good);
        _ = put(ui, small, say, lr.x + 21, top + 36, .left, null, if (l.over) pal.ink else pal.txt);
        look.symbol(ui, .pause, lr.right() - 8 - 13, top + 36, 13, if (l.over) pal.ink else pal.txt);
    } else {
        look.box(ui, lr, .{ .radius = 6, .fill = pal.sel });
        look.symbol(ui, .play, lr.x + 8, top + 36, 13, pal.hot);
        _ = put(ui, small, say, lr.x + 28, top + 36, .left, null, pal.hot);
    }
    look.element(ui, "device");
    _ = put(ui, style(.text, 13), device(app, app.metric), edge + tw + 13, top + 33.5, .left, lr.x - 16 - (edge + tw + 13), pal.sub);

    // The mean and the most, and the way there.
    look.element(ui, "mean");
    var x = edge;
    var b: [32]u8 = undefined;
    const st = style(.text, 13);
    const st2 = style(.strong, 13);
    if (app.pin) |t| x += put(ui, st2, app.hold(words.second(app.model.wall(t), app.twelve, &b)), x, top + 62, .left, null, pal.hot) + 16;
    x += put(ui, st, "Average", x, top + 62, .left, null, pal.sub) + 7;
    x += put(ui, st2, app.hold(words.amount(app.metric, s.mean, &b)), x, top + 62, .left, null, pal.ink) + 10;
    const v = app.hold(words.amount(app.metric, s.peak, &b));
    const pw = look.wide(ui, st, "Peak") + 6 + look.wide(ui, st2, v) + 7 + 14;
    const pr: Rect = .{ .x = x, .y = top + 50, .w = pw + 12, .h = 24 };
    const k = look.press(ui, pal, "peak", pr, 6);
    if (k.hit and s.peak_at > 0) {
        app.pick(null);
        app.pinAt(s.peak_at);
    }
    x += 6;
    x += put(ui, st, "Peak", x, top + 62, .left, null, if (k.over) pal.ink else pal.sub) + 6;
    x += put(ui, st2, v, x, top + 62, .left, null, pal.ink) + 7;
    if (s.peak_at > 0) look.symbol(ui, .jump, x, top + 62, 14, if (k.over) pal.ink else pal.sub);
    if (p.hit or l.hit or k.hit) ui.refresh();
}

/// The glow with its marks. The step the pointer is over, if any.
fn picture(ui: *Ui, app: *App, pal: *const Pal, s: *const app_mod.Series, r: Rect, edge: f32) ?usize {
    const m = &app.model;
    const steps: f32 = @floatFromInt(@max(1, s.steps));
    const step = glow.stepOf(r.w, edge, steps);
    const h = ui.handle("glow", r);
    var at: ?usize = null;
    if ((h.hovered or h.held) and app.menu == null and app.dialog == null) if (ui.pointer) |p| if (p.x >= edge - 14 and p.x <= r.w - edge + 14 and m.now > 1) {
        const i: usize = @intFromFloat(std.math.clamp(@floor((p.x - edge) / step), 0, steps - 1));
        if (i >= s.blank and s.seconds[i] > 0) at = i;
    };
    while (ui.dragged(h)) |d| switch (d.phase) {
        .grab => app.typing = false,
        .release => if (r.contains(d.x, d.y)) {
            const i: usize = @intFromFloat(std.math.clamp(@floor((d.x - edge) / step), 0, steps - 1));
            if (i >= s.blank and s.seconds[i] > 0) {
                app.pinAt(s.seconds[i]);
                ui.refresh();
            }
        },
        else => {},
    };
    // While it is read it stands still; what comes in meanwhile shows after.
    if (app.pin == null) {
        if (at != null and app.held == null) app.held = m.now;
        if (at == null and app.held != null) {
            app.held = null;
            ui.refresh();
        }
    }

    const factor = ui.info.scale.factor();
    var shift: f32 = 0;
    if (app.held == null and ui.motion and m.now > 1 and s.each == 1) {
        // It slides one second to the left when one comes, a whole pixel at a time.
        const gone = ui.time() -| app.came;
        if (gone < slide_ns) {
            const left = 1 - @as(f32, @floatFromInt(gone)) / slide_ns;
            const whole = step * factor;
            shift = @round(whole * left * left * left);
            if (shift >= 1) {
                // A moment past the half pixel: before it nothing has moved yet.
                const next = 1 - std.math.cbrt((shift - 0.5) / whole);
                ui.request(.{ .at = @max(ui.time() + std.time.ns_per_ms, app.came + @as(u64, @intFromFloat(@max(0, next) * slide_ns)) + 200 * std.time.ns_per_us) });
            }
        }
    }
    const d = r.snap(ui.info.scale);
    if (s.blank >= s.steps) {
        app.painted = 0;
        marks(ui, app, pal, s, &.{ .width = d.width(), .height = d.height(), .scale = factor, .light = pal.light, .tint = pal.tint, .side = edge, .steps = s.steps, .blank = s.blank }, r, edge);
        if (m.now > 2) {
            look.element(ui, "unknown");
            // What is known now can be read, only not then.
            const then = !std.math.isNan(m.total(app.metric, m.now));
            _ = put(ui, style(.text, 13), if (then) "This wasn’t recorded then" else if (app.metric == .gpu) "There is no graphics card here that can be read" else "This can’t be read on this PC", r.w / 2, r.y + r.h / 2 + 24, .middle, r.w - 2 * edge, pal.sub);
        }
        return null;
    }
    var pic: glow.Picture = .{ .width = d.width(), .height = d.height(), .scale = factor, .light = pal.light, .tint = pal.tint, .side = edge, .steps = s.steps, .blank = s.blank, .shift = shift };
    for (s.all[0..s.steps], s.one[0..s.steps], pic.all[0..s.steps], pic.one[0..s.steps]) |a, o, *to, *to2| {
        to.* = a / s.most;
        to2.* = if (std.math.isNan(o)) 0 else o / s.most;
    }
    var hash: std.hash.Wyhash = .init(1);
    hash.update(std.mem.asBytes(&pic.all));
    hash.update(std.mem.asBytes(&pic.one));
    hash.update(std.mem.asBytes(&[_]u32{ pic.width, pic.height, pic.blank, pic.steps, @bitCast(shift), @bitCast(edge), ui.info.scale.per120, @intFromBool(pal.light), pal.tint.key() }));
    const now = hash.final() | 1;
    if (now != app.painted) {
        // One that fails takes the pixels of the last one with it.
        app.painted = 0;
        app.painter.paint(&pic) catch return null;
        app.painted = now;
        app.paints += 1;
    }
    look.element(ui, "glow");
    ui.list.image(.{ .rect = r, .image = .{ .pixels = app.painter.pixels, .width = pic.width, .height = pic.height, .id = now } }) catch |e| ui.fail(e);
    marks(ui, app, pal, s, &pic, r, edge);

    // The second looked at: where the pointer is, or the pinned one.
    const mark = at orelse if (app.pin) |p| blk: {
        for (s.seconds[0..s.steps], 0..) |t, i| if (t == p) break :blk i;
        return null;
    } else return null;
    const x = look.onPixel(ui.info.scale, edge + (@as(f32, @floatFromInt(mark)) + 0.5) * step);
    look.element(ui, "at");
    look.box(ui, .{ .x = x, .y = r.y + 18, .w = look.thin(ui), .h = r.h - glow.base - 18 + 11 }, .{ .fill = if (pal.light) .hexAlpha(0x161d49, 0.47) else .hexAlpha(0xe2e4f2, 0.55) });
    const Dot = struct { f32, draw.Color };
    for ([_]Dot{ .{ pic.all[mark], if (pal.tint == .own) pal.all else .hex(0x637aff) }, .{ s.one[mark] / s.most, switch (pal.tint) {
        .orange => .hex(0xff6527),
        .pink => .hex(0xfa398f),
        .own => pal.one,
    } } }) |o| {
        if (std.math.isNan(o[0])) continue;
        const y = r.y + glow.lineY(r.h, o[0]);
        look.circle(ui, x + 0.5, y, 5, .white);
        look.circle(ui, x + 0.5, y, 3.2, o[1]);
    }
    return at;
}

/// The heights and the times.
fn marks(ui: *Ui, app: *App, pal: *const Pal, s: *const app_mod.Series, pic: *const glow.Picture, r: Rect, edge: f32) void {
    const quiet: draw.Color = if (pal.light) .hex(0x4f5567) else .hex(0xb4b8c8);
    const small = style(.text, 12.5);
    const right = r.w - edge;
    var b: [32]u8 = undefined;
    look.element(ui, "marks");
    const last = pic.all[pic.steps - 1];
    const newest = if (std.math.isNan(last)) 0 else last;
    for ([_]f32{ 1, 0.5 }) |f| {
        const y = look.onPixel(ui.info.scale, r.y + glow.lineY(r.h, f));
        const w = app.hold(words.mark(app.metric, s.most * f, &b));
        const gap = look.wide(ui, small, w) + 12;
        var x = edge;
        while (x < right - gap) : (x += 8) look.box(ui, .{ .x = x, .y = y, .w = 3, .h = look.thin(ui) }, .{ .fill = if (pal.own) pal.cool.withAlpha(0.2) else if (pal.light) .hexAlpha(0x5364bc, 0.22) else .hexAlpha(0xa7adf3, 0.18) });
        // Where the picture isn't in the way.
        const plate = pal.bg.withAlpha(0.8);
        if (f == 1 or newest < f - 0.16) {
            if (newest > f - 0.16) look.box(ui, .{ .x = right - gap + 7, .y = y - 9.5, .w = gap - 2, .h = 19 }, .{ .radius = 4, .fill = plate });
            _ = put(ui, small, w, right, y, .right, null, quiet);
        } else if (pic.all[0] < f - 0.09) {
            look.box(ui, .{ .x = edge - 3, .y = y - 8, .w = gap - 2, .h = 16 }, .{ .fill = pal.bg });
            _ = put(ui, small, w, edge, y, .left, null, quiet);
        }
    }
    // The newest value, as a light.
    if (pic.blank < pic.steps and !std.math.isNan(last)) {
        const y = r.y + glow.lineY(r.h, newest);
        ui.list.box(.{ .x = right - 3, .y = y - 3, .w = 6, .h = 6 }, .{ .radius = 3, .exponent = draw.circle_exponent, .fill = .white }, .{ .blur = 7, .spread = 1, .color = if (pal.own) pal.all else .hex(0x7083ff) }) catch |e| ui.fail(e);
    }
    look.element(ui, "times");
    const span = s.steps * s.each;
    for (0..5) |i| {
        const back = span * (4 - i) / 4;
        const w = if (i == 4) (if (app.held == null or app.held.? == app.model.now) "Now" else app.hold(words.second(app.model.wall(app.last()), app.twelve, &b))) else if (i == 0) app.fmt("{s} ago", .{words.back(back, &b)}) else app.hold(words.back(back, &b));
        const x = edge + (right - edge) * @as(f32, @floatFromInt(i)) / 4;
        _ = put(ui, small, w, x, r.bottom() - 10, if (i == 0) .left else if (i == 4) .right else .middle, null, quiet);
    }
}

fn legend(ui: *Ui, app: *App, pal: *const Pal, W: f32, edge: f32, mid: f32) void {
    look.element(ui, "legend");
    const st = style(.text, 13);
    const strong = style(.strong, 13);
    var b: [32]u8 = undefined;
    var right = W - edge;
    if (W > 650) {
        const small = style(.text, 12.5);
        const say = if (app.pin == null) "Click graph to inspect" else "Pinned · arrow keys step";
        right -= put(ui, small, say, right, mid, .right, null, pal.sub) + 5 + 14;
        look.symbol(ui, if (app.pin == null) .inspect else .pin, right, mid, 14, pal.sub);
        right -= 16;
    }
    var x = edge;
    look.symbol(ui, .line, x, mid, 18, pal.cool);
    x += 25;
    x += put(ui, st, "Total", x, mid, .left, null, pal.txt) + 8;
    x += put(ui, strong, app.hold(words.amount(app.metric, app.model.total(app.metric, app.at()), &b)), x, mid, .left, null, pal.ink) + 20;
    const w = app.who() orelse return;
    const l = app.eyes();
    const v = app.hold(words.amount(app.metric, l.part(w, @fromBackingInt(@backingInt(app.metric))), &b));
    look.circle(ui, x + 4, mid, 4, pal.one);
    x += 15;
    const vw = look.wide(ui, strong, v);
    x += put(ui, st, w.name, x, mid, .left, right - x - vw - 8, pal.txt) + 8;
    _ = put(ui, strong, v, x, mid, .left, null, pal.ink);
}

const Pair = struct { []const u8, []const u8 };

fn known(app: *App, m: Metric, v: f32) ?[]const u8 {
    if (std.math.isNan(v)) return null;
    var b: [32]u8 = undefined;
    return app.hold(words.amount(m, v, &b));
}
fn plain(app: *App, comptime f: []const u8, v: f32) ?[]const u8 {
    return if (std.math.isNan(v)) null else app.fmt(f, .{v});
}

fn facts(ui: *Ui, app: *App, pal: *const Pal, W: f32, edge: f32, mid: f32) void {
    const m = &app.model;
    const k = &m.machine;
    const t = app.at();
    var list: [4]Pair = undefined;
    var n: usize = 0;
    const Maybe = struct { []const u8, ?[]const u8 };
    const all: [4]Maybe = switch (app.metric) {
        .cpu => .{
            .{ "Clock", plain(app, "{d:.2} GHz", m.fact(.clock, t)) },
            .{ "Temperature", plain(app, "{d:.0} °C", m.fact(.heat, t)) },
            .{ "Cores", if (k.cores > 0) app.fmt("{d} · {d} threads", .{ k.cores, k.threads }) else null },
            .{ "Power", plain(app, "{d:.0} W", m.fact(.cpu_watts, t)) },
        },
        .mem => .{
            .{ "Available", known(app, .mem, m.available(t)) },
            .{ "Installed", plain(app, "{d:.0} GB", k.installed) },
            .{ "Swap", known(app, .mem, m.fact(.swap, t)) },
            .{ "Speed", if (k.memory_speed > 0) app.fmt("{d} MT/s", .{k.memory_speed}) else null },
        },
        .gpu => .{
            .{ "VRAM", known(app, .mem, m.fact(.vram, t)) },
            .{ "Temperature", plain(app, "{d:.0} °C", m.fact(.gpu_heat, t)) },
            .{ "Power", plain(app, "{d:.0} W", m.fact(.watts, t)) },
            .{ "", null },
        },
        .disk => .{
            .{ "Read", known(app, .disk, m.fact(.read, t)) },
            .{ "Write", known(app, .disk, @max(0, m.fact(.disk, t) - m.fact(.read, t)) + 0 * m.fact(.disk, t)) },
            .{ "Free", plain(app, "{d:.0} GB", k.free) },
            .{ "", null },
        },
        .net => .{
            .{ "Down", known(app, .net, m.fact(.down, t)) },
            .{ "Up", known(app, .net, @max(0, m.fact(.net, t) - m.fact(.down, t)) + 0 * m.fact(.net, t)) },
            .{ "Interface", if (k.link.len > 0) k.link else null },
            .{ "", null },
        },
    };
    for (all) |p| if (p[1]) |v| {
        list[n] = .{ p[0], v };
        n += 1;
    };
    look.element(ui, "facts");
    const st = style(.text, 13);
    const strong = style(.medium, 13);
    const gap = std.math.clamp(W * 0.023, 11, 30);

    // How often something had to wait, and more about it.
    const f: ?Fact = switch (app.metric) {
        .cpu => .stall_cpu,
        .mem => .stall_mem,
        .disk => .stall_io,
        else => null,
    };
    const stall = if (f) |x| m.fact(x, t) else std.math.nan(f32);
    const say = if (f != null) "Stalls" else "Pressure";
    const value = if (std.math.isNan(stall)) "" else app.fmt("{d:.2}%", .{stall});
    const vw = if (value.len > 0) look.wide(ui, strong, value) + 4 else 0;
    const sw = look.wide(ui, st, say) + 4 + vw + 14 + 10;

    // The way to all the rest.
    const link = "Details";
    const more = look.wide(ui, st, link) + 4 + 14 + 16;
    const lr: Rect = .{ .x = W - edge - more + 8, .y = mid - 13, .w = more, .h = 26 };
    const l = look.press(ui, pal, "details", lr, 6);
    if (l.hit) {
        app.goTo(.hardware);
        ui.refresh();
    }
    _ = put(ui, st, link, lr.x + 8, mid, .left, null, if (l.over) pal.ink else pal.sub);
    look.symbol(ui, .right, lr.right() - 8 - 14, mid, 14, if (l.over) pal.ink else pal.sub);

    var x = edge;
    for (list[0..n], 0..) |p, i| {
        const w = look.wide(ui, st, p[0]) + 5 + look.wide(ui, strong, p[1]);
        if (i > 0 and x + w + gap + sw + more > W - edge) break;
        x += put(ui, st, p[0], x, mid, .left, null, pal.sub) + 5;
        x += put(ui, strong, p[1], x, mid, .left, null, pal.ink) + gap;
    }
    const r: Rect = .{ .x = x - 5, .y = mid - 13, .w = sw, .h = 26 };
    const h = look.press(ui, pal, "stalls", r, 6);
    if (h.hit) {
        app.show(.pressure);
        ui.refresh();
    }
    x += put(ui, st, say, x, mid, .left, null, if (h.over) pal.ink else pal.sub) + 4;
    if (value.len > 0) x += put(ui, strong, value, x, mid, .left, null, if (stall > 10) pal.much else pal.ink) + 4;
    look.symbol(ui, .info, x, mid, 14, pal.sub);
}

/// What the numbers were at the step pointed at.
fn tip(ui: *Ui, app: *App, pal: *const Pal, s: *const app_mod.Series, r: Rect, step: usize) void {
    const m = &app.model;
    const t = s.seconds[step];
    const p: model_mod.Part = @fromBackingInt(@backingInt(app.metric));
    const who = app.who();
    // What everybody had then, put back after.
    const was = m.then;
    m.lookAt(t);
    defer if (was != 0) m.lookAt(was) else m.lookNow();
    const recorded = m.origin(t) == .recorded;
    const l: @import("columns.zig").Look = .{ .back = true, .gpu = m.gpu_shares, .net = m.net_shares, .recorded = recorded };
    var best: [3]?*model_mod.Item = @splat(null);
    var n: usize = 0;
    for (if (app.mode == .apps or recorded) m.apps.items else m.procs.items) |i| {
        const v = l.part(i, p);
        if (!model_mod.Model.wasThere(i, t) or i.of != 0 or !(v > 0)) continue;
        var j = n;
        while (j > 0 and l.part(best[j - 1].?, p) < v) : (j -= 1) if (j < best.len) {
            best[j] = best[j - 1];
        };
        if (j < best.len) {
            best[j] = i;
            n = @min(best.len, n + 1);
        }
    }
    if (who) |w| if (std.mem.findScalar(?*model_mod.Item, best[0..n], w) == null and l.part(w, p) >= 0 and model_mod.Model.wasThere(w, t)) {
        n = @min(best.len, n + 1);
        best[n - 1] = w;
    };
    const edge = edgeOf(r.w);
    const x0 = edge + (@as(f32, @floatFromInt(step)) + 0.5) * (r.w - 2 * edge) / @as(f32, @floatFromInt(s.steps));
    const w: f32 = 236;
    const h: f32 = 12 + 16 + 23 * @as(f32, @floatFromInt(1 + n)) + 10;
    const x = @round(std.math.clamp(if (x0 + 12 + w + 6 < r.w) x0 + 12 else x0 - 12 - w, 6, @max(6, r.w - w - 6)));
    const y = r.y + 10;
    look.element(ui, "tip");
    look.sheet(ui, pal, .{ .x = x, .y = y, .w = w, .h = h }, 9);
    var b: [48]u8 = undefined;
    var b2: [48]u8 = undefined;
    const back = m.now - t;
    _ = put(ui, style(.text, 12.5), app.fmt("{s}  ·  {s}{s}", .{ words.second(m.wall(t), app.twelve, &b), if (back == 0) "Latest" else words.back(back, &b2), if (back == 0) "" else " ago" }), x + 14, y + 20, .left, w - 28, pal.sub);
    var mid = y + 28 + 16;
    for (0..n + 1) |i| {
        const it = if (i == 0) null else best[i - 1];
        const v = if (i == 0) m.total(app.metric, t) else l.part(it.?, p);
        look.circle(ui, x + 18, mid, 4, if (i == 0) pal.all else if (it == who) pal.one else pal.track);
        const vw = put(ui, style(.strong, 13), app.hold(words.amount(app.metric, v, &b)), x + w - 14, mid, .right, null, pal.ink);
        _ = put(ui, style(.text, 13), if (it) |q| q.name else "Total", x + 31, mid, .left, w - 31 - 14 - vw - 10, pal.txt);
        mid += 23;
    }
}
