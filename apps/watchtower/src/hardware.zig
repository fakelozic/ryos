//! The page "Hardware": one device at a time, all that is known of it, in pictures made of dots and
//! then in lines. What each second's list has comes from the model, so a pinned second shows its own;
//! the rest is read by `board.zig` while the page is open, and only what stays the same still shows for
//! a second gone by.

const std = @import("std");
const zui = @import("zui");
const app_mod = @import("app.zig");
const board = @import("board.zig");
const detail = @import("detail.zig");
const dots = @import("dots.zig");
const flow = @import("flow.zig");
const look = @import("look.zig");
const model_mod = @import("model.zig");
const page = @import("page.zig");
const read = @import("read.zig");
const tiles = @import("tiles.zig");
const words = @import("words.zig");
const activity = @import("activity.zig");
const Metrics = @import("metrics.zig").Metrics;
const Speech = @import("speech.zig").Speech;
const view_mod = @import("view.zig");

const Ui = zui.Ui;
const Rect = zui.draw.Rect;
const Color = zui.draw.Color;
const App = app_mod.App;
const Pal = look.Pal;
const Item = model_mod.Item;
const Metric = model_mod.Metric;
const Fact = model_mod.Fact;
const Tile = tiles.Tile;
const Gauge = tiles.Gauge;
const Say = tiles.Say;
const put = look.put;
const style = look.style;
const nan = std.math.nan(f32);

pub fn view(ui: *Ui, app: *App, pal: *const Pal, W: f32, H: f32) void {
    var b: page.Body = .begin(ui, app, pal, W, view_mod.bar_height, H);
    defer b.end();
    var five: Metrics = .of(W, b.y + 12);
    five.press(ui, app, b.clip);
    if (b.shows(12 + Metrics.height)) five.draw(ui, app, pal);
    b.y += 12 + Metrics.height;

    const empty: board.Hard = .{};
    const d = app.board();
    const live = d != null and app.pin == null;
    const p: Page = .{ .b = &b, .app = app, .say = .{ .app = app }, .t = app.at(), .still = if (d) |x| &x.hard else &empty, .now = if (live) &d.?.hard else &empty, .d = if (live) d else null };
    switch (app.metric) {
        .cpu => p.processor(),
        .mem => p.memory(),
        .gpu => p.graphics(),
        .disk => p.disk(),
        .net => p.network(),
    }
}

const Page = struct {
    b: *page.Body,
    app: *App,
    say: Speech,
    /// The second shown.
    t: u64,
    /// What stays as it is, from the last look however old, and what is only true now.
    still: *const board.Hard,
    now: *const board.Hard,
    d: ?*const detail.Detail,

    fn fact(p: Page, f: Fact) f32 {
        return p.app.model.fact(f, p.t);
    }
    fn total(p: Page, m: Metric) f32 {
        return p.app.model.total(m, p.t);
    }

    // ── what they are put together from ─────────────────────────────────────────────────────

    /// The device's name, small words after it, and the way back to now.
    fn device(p: Page, name: []const u8, aside: []const u8) void {
        const b = p.b;
        const mid = b.y + 32;
        const end = b.right - tiles.goLive(b, mid);
        if (b.shows(56)) {
            b.element();
            const nw = put(b.ui, .{ .face = look.Face.medium.id(), .size = 19, .spacing = -0.45 }, if (name.len > 0) name else "Unknown", b.x, mid, .left, end - b.x, b.pal.ink);
            _ = put(b.ui, style(.text, 13), aside, b.x + nw + 10, mid + 2, .left, end - b.x - nw - 10, b.pal.sub);
        }
        b.y += 56;
    }

    /// The last minute as a tile: everything, and in the warm colour who uses most of it.
    fn lastMinute(p: Page, id: []const u8, r: Rect, m: Metric) void {
        const app = p.app;
        var best: [1]*Item = undefined;
        const who: ?*Item = for (app.heaviest(m, &best)) |i| {
            if (app.steady(i, m) > 0) break i;
        } else null;
        var t = tiles.tile(p.b, null, 0, r, null);
        const all: tiles.Minute = .of(app, @fromBackingInt(@backingInt(m)));
        tiles.graph(p.b, id, r, &all, if (who) |i| app.minuteOf(i, m) else null, 100, .{ .fine = 1, .above = 66, .round = true });
        t.nameWith("The last minute", who, if (who) |i| p.say.amount(m, app.eyes().part(i, @fromBackingInt(@backingInt(m)))) else "");
        t.big(p.say.amount(m, p.total(m)), "");
    }

    /// `v` of `most`, which may not be known. `unit` goes under it then.
    fn gauge(p: Page, name: []const u8, comptime f: []const u8, v: f32, comptime unit: []const u8, most: f32, comptime fine: []const u8) Gauge {
        return .{
            .name = name,
            .value = p.say.plain(f, v),
            .part = v / most,
            .under = if (std.math.isNan(most)) unit else p.app.fmt("of " ++ fine ++ " " ++ unit, .{most}),
        };
    }
    /// °C; red when it comes near the most there may be.
    fn warmth(p: Page, v: f32, most: f32) Gauge {
        var g = p.gauge("Temperature", "{d:.0}°", v, "°C", most, "{d:.0}");
        g.hot = v > most * 0.93;
        if (std.math.isNan(most)) g.under = "right now";
        return g;
    }

    /// All that is best said in words.
    fn details(p: Page, list: []const Say) void {
        p.b.y += 12;
        p.lower("Details");
        tiles.lines(p.b, list);
    }
    /// The name of a page's lower part, and beside it the way to the stalls.
    fn lower(p: Page, name: []const u8) void {
        const b = p.b;
        const mid = b.y + 17;
        b.title(name, "");
        const st = style(.medium, 13);
        const say = "Resource pressure";
        const w = @ceil(look.wide(b.ui, st, say)) + 4 + 14 + 16;
        const r: Rect = .{ .x = b.right - w + 8, .y = mid - 13, .w = w, .h = 26 };
        const t = b.touch("page pressure", 0, r);
        if (t.hit) {
            p.app.show(.pressure);
            b.ui.refresh();
        }
        if (r.bottom() > b.clip.y and r.y < b.clip.bottom()) {
            b.element();
            b.plate(t, r);
            const ink = if (t.over) b.pal.ink else b.pal.sub;
            _ = put(b.ui, st, say, r.x + 8, mid, .left, null, ink);
            look.symbol(b.ui, .right, r.right() - 22, mid, 14, ink);
        }
    }

    /// Who uses most of `m` now, as a tile.
    fn users(p: Page, id: []const u8, r: Rect, name: []const u8, m: Metric) void {
        var t = tiles.tile(p.b, null, 0, r, null);
        t.name(name, "");
        t.y += 4;
        tiles.users(&t, id, m, p.total(m), most_users);
    }
    const most_users = 4;
    const users_height = Tile.over + 20 + 4 + most_users * tiles.user_height + Tile.under - 6;

    // ── the processor ───────────────────────────────────────────────────────────────────────

    fn processor(p: Page) void {
        const b = p.b;
        const app = p.app;
        const k = &app.model.machine;
        p.device(k.cpu, if (k.cores > 0) p.say.join(&.{ p.say.many(k.cores, "core"), p.say.many(k.threads, "thread") }) else "");

        const both = tiles.pair(b, dots.Chip.height + 34, 4);
        const chip = tiles.tile(b, null, 0, both[0], null);
        if (chip.shows) app.easel.put(b.ui, "chip", 0, .{ .x = both[0].x, .y = both[0].y + 17, .w = both[0].w, .h = dots.Chip.height }, &dots.Chip{ .percent = app.model.coresAt(p.t), .siblings = k.siblings, .light = b.pal.light, .line = b.pal.track, .under = b.pal.bg, .own = if (b.pal.own) .{ b.pal.all, b.pal.cool } else null });
        p.lastMinute("processor", both[1], .cpu);

        const stall = p.fact(.stall_cpu);
        const watts = p.fact(.cpu_watts);
        var power = p.gauge("Power", "{d:.0} W", watts, "W", k.watts_most, "{d:.0}");
        const locked = p.say.locked(watts);
        if (locked) power = .{ .name = "Power", .value = "Locked", .under = "Press to show", .id = "unlock power" };
        const pressed = tiles.gauges(b, "processor gauge", &.{
            p.warmth(p.fact(.heat), k.heat_most),
            p.gauge("Clock speed", "{d:.1}", p.fact(.clock), "GHz", k.clock_most, "{d:.1}"),
            power,
            .{ .name = "Waiting", .value = p.say.plain("{d:.1}%", stall), .part = stall / 100, .hot = stall > 10, .under = "for its turn", .id = "cpu pressure" },
        });
        if (pressed) |i| {
            app.show(if (i == 2) .unlock else .pressure);
            b.ui.refresh();
        }
        p.threads();

        var u: [32]u8 = undefined;
        p.details(&.{
            .{ "Load average · 1, 5, 15 min", if (p.now.load) |l| app.fmt("{d:.2} · {d:.2} · {d:.2}", .{ l[0], l[1], l[2] }) else "" },
            .{ "Uptime", if (p.now.up > 0) app.hold(words.span(p.now.up, &u)) else "" },
            .{ "Running or ready tasks", p.say.count(p.now.running) },
            .{ "Waiting for a disk", p.say.count(p.now.blocked) },
            .{ "L3 cache", if (p.still.l3 > 0) app.fmt("{d} MB", .{p.still.l3 >> 20}) else "" },
            .{ "Context switches per second", p.say.whole(p.now.switches.each) },
            .{ "Virtualization", if (p.still.up == 0) "" else if (p.still.virt.len == 0) "Not available" else app.fmt("{s}, {s}", .{ p.still.virt, if (p.still.virt_on) "on" else "off" }) },
            .{ "CPU governor", p.still.governor },
        });
    }

    /// Each thread's last minute as a row of dots.
    fn threads(p: Page) void {
        const b = p.b;
        const app = p.app;
        const n = app.model.threads;
        if (n == 0) return;
        const row = 15;
        const left = 34;
        const right = 46;
        const seconds = app_mod.minute;
        var t = tiles.tile(b, null, 0, tiles.whole(b, Tile.over + 20 + 8 + row * @as(f32, @floatFromInt(n)) + 22 + Tile.under - 4), null);
        t.name("Every thread, every second", "Bigger is busier");
        t.y += 8;
        // So many at a time are one picture: of a hundred only those in sight are painted.
        const band = 16;
        const st = style(.text, 13);
        var from: u32 = 0;
        while (from < n) : (from += band) {
            const rows: u32 = @min(band, n - from);
            const r: Rect = .{ .x = t.x + left, .y = t.y, .w = t.width() - left - right, .h = row * @as(f32, @floatFromInt(rows)) };
            t.y += r.h;
            if (r.y >= b.clip.bottom() or r.bottom() <= b.clip.y) continue;
            var percent: [band * seconds]u8 = @splat(model_mod.unknown);
            for (0..seconds) |s| {
                // The newest at the right.
                const back = seconds - 1 - @as(u64, s);
                if (p.t <= back) continue;
                const all = app.model.coresAt(p.t - back);
                if (all.len > 0) for (all[from..][0..rows], 0..) |v, i| {
                    percent[i * seconds + s] = v;
                };
            }
            app.easel.put(b.ui, "thread minutes", from, r, &dots.Matrix{ .percent = percent[0 .. rows * seconds], .rows = rows, .seconds = seconds, .row_height = row, .color = b.pal.cool });
            for (0..rows) |i| {
                const mid = r.y + row * (@as(f32, @floatFromInt(i)) + 0.5);
                _ = put(b.ui, st, app.fmt("{d}", .{from + i}), t.x, mid, .left, null, b.pal.sub);
                _ = put(b.ui, style(.medium, 13), p.say.plain("{d:.0}%", app.model.core(from + i, p.t)), t.right, mid, .right, null, b.pal.ink);
            }
        }
        if (!t.shows) return;
        const mid = t.y + 13;
        _ = put(b.ui, st, "1m ago", t.x + left, mid, .left, null, b.pal.sub);
        _ = put(b.ui, st, "30s", (t.x + left + t.right - right) / 2, mid, .middle, null, b.pal.sub);
        _ = put(b.ui, st, "Now", t.right - right, mid, .right, null, b.pal.sub);
    }

    // ── the memory ──────────────────────────────────────────────────────────────────────────

    /// Somebody's part of the memory.
    const Share = struct { name: []const u8, much: f32, id: u64 = 0 };
    /// So many apps by name; the others are one part together.
    const named = 3;
    /// They, the others, the desktop, the background work, what is squeezed and what Linux has.
    const most_shares = named + 5;

    fn shares(p: Page, buf: *[most_shares]Share) []Share {
        const app = p.app;
        const eyes = app.eyes();
        var list: std.ArrayList(Share) = .initBuffer(buf);
        var first: [named]*Item = undefined;
        // The desktop may use more than any app: it has a part of its own.
        var n: usize = 0;
        var others: f32 = 0;
        var sorted: [named + 2]*Item = undefined;
        for (app.heaviest(.mem, &sorted)) |i| if (i.kind == .app and n < named) {
            first[n] = i;
            n += 1;
            list.appendAssumeCapacity(.{ .name = i.name, .much = eyes.part(i, .mem), .id = i.id });
        };
        var rest: [4]?Share = @splat(null);
        for (app.model.apps.items) |i| {
            const v = eyes.part(i, .mem);
            if (!app.there(i) or i.of != 0 or !(v > 0)) continue;
            const at: usize = switch (i.kind) {
                .app => {
                    if (std.mem.findScalar(*Item, first[0..n], i) == null) others += v;
                    continue;
                },
                .desktop => 0,
                .background => 1,
                .squeezed => 2,
                .linux => 3,
            };
            rest[at] = .{ .name = i.name, .much = v, .id = i.id };
        }
        if (others > 0) list.appendAssumeCapacity(.{ .name = "Other apps", .much = others });
        for (rest) |r| if (r) |x| list.appendAssumeCapacity(x);
        return list.items;
    }

    fn memory(p: Page) void {
        const b = p.b;
        const app = p.app;
        const k = &app.model.machine;
        p.device(activity.device(app, .mem), p.say.join(&.{
            if (k.memory_speed > 0) app.fmt("{d} MT/s", .{k.memory_speed}) else "",
            if (k.slots > 0) app.fmt("{d} of {d} slots used", .{ k.slots_used, k.slots }) else "",
        }));
        var buf: [most_shares]Share = undefined;
        const all = p.shares(&buf);
        const tip = p.whereItGoes(all);

        // What those two are that nobody started.
        var inside: [2]*Item = undefined;
        var n: usize = 0;
        for ([_]read.Kind{ .squeezed, .linux }) |kind| for (app.model.apps.items) |i| {
            if (i.kind != kind or i.of != 0 or !app.there(i)) continue;
            inside[n] = i;
            n += 1;
            break;
        };
        const high = Tile.over + 20 + 20 + 4 + most_inside * tiles.user_height + Tile.under - 6;
        if (n == 1) p.insideOf(tiles.whole(b, high), inside[0]);
        if (n == 2) for (tiles.pair(b, high, 6), inside) |r, i| p.insideOf(r, i);

        var together: f32 = 0;
        const eyes = app.eyes();
        for (app.model.apps.items) |i| if (i.kind == .app and app.there(i)) {
            const v = eyes.part(i, .mem);
            if (v > 0) together += v;
        };
        const swap = p.fact(.swap);
        p.details(&.{
            .{ "In use", p.say.amount(.mem, p.total(.mem)) },
            .{ "Available", p.say.amount(.mem, app.model.available(p.t)) },
            .{ "All apps together", p.say.amount(.mem, together) },
            .{ "Page cache", p.say.amount(.mem, p.now.cached) },
            .{ "Waiting to be written to disk", p.say.amount(.mem, p.now.dirty) },
            .{ "Swap used", if (k.swap > 0) app.fmt("{s} of {s}", .{ p.say.amount(.mem, swap), p.say.amount(.mem, k.swap) }) else "No swap" },
            .{ "Swap device", p.still.swaps },
            .{ "Major faults per second", p.say.whole(p.now.faults.each) },
            .{ "Memory stalls · 10 s", p.say.plain("{d:.2}%", p.fact(.stall_mem)) },
        });
        if (tip) |x| p.tipAt(x);
    }
    const most_inside = 3;

    const Tip = struct { x: f32, y: f32, share: Share };

    /// All of it as dots, whose they are, and what they say when they are pointed at.
    fn whereItGoes(p: Page, all: []const Share) ?Tip {
        const b = p.b;
        const app = p.app;
        const row = 26;
        const width = b.right - b.x - 32;
        var parts: [most_shares]dots.Part = undefined;
        for (all, parts[0..all.len], 0..) |s, *to, i| to.* = .{ .much = s.much, .color = b.pal.part(i) };
        var f: dots.Field = .{ .parts = parts[0..all.len], .all = app.model.machine.memory, .rows = 15, .pitch = @max(9, width / 84), .empty = b.pal.track };
        const scale = b.ui.info.scale.factor();
        const high = f.height(scale);
        const lines = (all.len + 1) / 2;
        var t = tiles.tile(b, null, 0, tiles.whole(b, Tile.over + 20 + 6 + high + 10 + row * @as(f32, @floatFromInt(lines)) + Tile.under - 5), null);
        t.name("Where your memory goes", "Point at a colour to see what it is");
        t.y += 6;

        // Whose is pointed at is known before anything is painted: the others are paler then.
        const field: Rect = .{ .x = t.x, .y = t.y, .w = t.width(), .h = high };
        var lit: ?usize = null;
        var tip: ?Tip = null;
        if (b.touch("memory dots", 0, field).over) if (b.ui.pointer) |at| {
            lit = f.at(at.x - field.x, at.y - field.y, field.w, scale);
            if (lit) |i| tip = .{ .x = at.x, .y = at.y, .share = all[i] };
        };
        const each = (t.width() + 34) / 2;
        var touches: [most_shares]flow.Touch = undefined;
        var places: [most_shares]Rect = undefined;
        for (all, touches[0..all.len], places[0..all.len], 0..) |s, *touch, *r, i| {
            r.* = .{ .x = t.x - 8 + each * @as(f32, @floatFromInt(i % 2)), .y = field.bottom() + 10 + row * @as(f32, @floatFromInt(i / 2)) + 1, .w = each - 34 + 16, .h = row - 2 };
            touch.* = b.touch("memory of", i, r.*);
            if (touch.over) lit = i;
            if (touch.hit and s.id != 0) {
                app.openApp(s.id, .mem);
                b.ui.refresh();
            }
        }
        if (!t.shows) return null;
        if (lit) |l| for (parts[0..all.len], 0..) |*x, i| {
            if (i != l) x.color = x.color.fade(0.28);
        };
        t.field("where memory goes", 0, f);
        for (all, touches[0..all.len], places[0..all.len], 0..) |s, touch, r, i| {
            b.plate(touch, r);
            const mid = r.y + r.h / 2;
            look.circle(b.ui, r.x + 8 + 4.5, mid, 4.5, b.pal.part(i));
            const vw = put(b.ui, style(.medium, 13), p.say.amount(.mem, s.much), r.right() - 8, mid, .right, null, b.pal.ink);
            _ = put(b.ui, style(.text, 13), s.name, r.x + 25, mid, .left, r.w - 33 - vw - 10, if (lit == i) b.pal.ink else b.pal.txt);
        }
        return tip;
    }
    /// Beside the pointer, over all else.
    fn tipAt(p: Page, tip: Tip) void {
        const b = p.b;
        const value = p.say.amount(.mem, tip.share.much);
        const nw = @min(220, look.wide(b.ui, style(.text, 13), tip.share.name));
        const w = @ceil(nw + 10 + look.wide(b.ui, style(.strong, 13), value)) + 24;
        const x = @round(@min(tip.x + 12, b.clip.right() - w - 6));
        // Under the pointer, or above it where there is no room.
        const y = @round(if (tip.y + 14 + 32 < b.clip.bottom()) tip.y + 14 else tip.y - 40);
        b.element();
        look.sheet(b.ui, b.pal, .{ .x = x, .y = y, .w = w, .h = 32 }, 8);
        _ = put(b.ui, style(.text, 13), tip.share.name, x + 12, y + 16, .left, nw + 1, b.pal.txt);
        _ = put(b.ui, style(.strong, 13), value, x + w - 12, y + 16, .right, null, b.pal.ink);
    }

    /// What memory that is no app's is made of.
    fn insideOf(p: Page, r: Rect, i: *const Item) void {
        const app = p.app;
        const eyes = app.eyes();
        const all = eyes.part(i, .mem);
        var t = tiles.tile(p.b, null, 0, r, null);
        t.name(if (i.kind == .squeezed) "Inside compressed memory" else "Inside Linux and drivers", p.say.amount(.mem, all));
        t.say(if (i.kind == .squeezed) "Not used lately, so made smaller." else "What Linux needs for itself.");
        t.y += 4;
        var in: app_mod.First(most_inside) = .{};
        for (app.model.apps.items) |x| if (x.of == i.id and app.there(x)) {
            const v = eyes.part(x, .mem);
            if (v > 0) in.add(x, v);
        };
        if (in.count == 0 and app.recorded()) t.say("Its parts weren’t recorded then.");
        for (in.items[0..in.count], in.much[0..in.count], 0..) |x, v, k| {
            tiles.user(&t, if (i.kind == .squeezed) "squeezed" else "linux", k, x, x.words, v / all, false, p.say.amount(.mem, v), .mem);
        }
    }

    // ── the graphics card ───────────────────────────────────────────────────────────────────

    fn graphics(p: Page) void {
        const b = p.b;
        const app = p.app;
        const k = &app.model.machine;
        const h = p.still;
        if (k.gpu.len == 0) {
            p.device("Graphics", "");
            return b.say(tiles.no_card);
        }
        p.device(k.gpu, h.driver);
        p.lastMinute("graphics", tiles.whole(b, 220), .gpu);
        const ghz = 1000;
        _ = tiles.gauges(b, "graphics gauge", &.{
            p.warmth(p.fact(.gpu_heat), h.heat_most),
            p.gauge("Power", "{d:.0} W", p.fact(.watts), "W", h.watts_most, "{d:.0}"),
            p.gauge("Clock speed", "{d:.1}", p.now.clock / ghz, "GHz", h.clock_most / ghz, "{d:.1}"),
            .{ .name = "Fan", .value = p.say.plain("{d:.0}%", p.now.fan), .part = p.now.fan / 100, .under = "of full speed" },
        });
        p.engines();

        const both = tiles.pair(b, @max(users_height, Tile.over + 20 + 4 + card_rows * card_pitch + 1 + 9 + comptime Tile.legendHeight(named + 1) + Tile.under - 4), 6);
        p.itsMemory(both[0]);
        p.users("graphics users", both[1], "Who is using it now", .gpu);
        p.details(&.{
            .{ "Graphics clock", p.say.mhz(p.now.clock) },
            .{ "Memory clock", p.say.mhz(p.now.memory_clock) },
            .{ "PCIe link", if (h.link[0] == 0) "" else if (h.link_most[0] > h.link[0]) app.fmt("Gen {d} ×{d}, up to {d}", .{ h.link[0], h.link[1], h.link_most[0] }) else app.fmt("Gen {d} ×{d}", .{ h.link[0], h.link[1] }) },
            .{ "Power limit", p.say.plain("{d:.0} W", h.watts_most) },
        });
    }

    /// What the card's parts do, each with its last minute.
    fn engines(p: Page) void {
        const b = p.b;
        const lane = 50;
        var t = tiles.tile(b, null, 0, tiles.whole(b, Tile.over + 20 + 4 + 3 * lane + Tile.under - 6), null);
        t.name("What it is doing", "The last minute");
        t.y += 4;
        for ([_][]const u8{ "3D and games", "Playing video", "Recording video" }, [_]Fact{ .gpu, .decode, .encode }) |name, f| {
            const mid = t.y + lane / 2.0;
            if (t.shows) {
                _ = put(b.ui, style(.text, 13), name, t.x, mid, .left, 112, b.pal.txt);
                _ = put(b.ui, style(.medium, 13), p.say.plain("{d:.0}%", p.fact(f)), t.right, mid, .right, null, b.pal.ink);
            }
            const r: Rect = .{ .x = t.x + 118, .y = t.y + 3, .w = t.width() - 118 - 50, .h = lane - 6 };
            const all: tiles.Minute = .of(p.app, f);
            tiles.graph(b, @tagName(f), r, &all, null, 100, .{});
            t.y += lane;
        }
    }

    /// Who has how much of the card's own memory.
    fn itsMemory(p: Page, r: Rect) void {
        const b = p.b;
        const app = p.app;
        const pal = b.pal;
        const vram = p.fact(.vram);
        const all = app.model.machine.vram;
        const known = !std.math.isNan(vram) and all > 0;
        var t = tiles.tile(b, null, 0, r, null);
        t.name("Its own memory", if (known) app.fmt("{s} of {d:.0} GB", .{ p.say.amount(.mem, vram), all }) else "");
        t.y += 4;
        if (!known) return t.say("This graphics card doesn’t say.");

        // Its processes' together, the most first; what the driver has itself is among the others.
        var list: [most_held]Share = undefined;
        var n: usize = 0;
        for (p.now.held) |x| {
            const i = app.model.byPid(x.pid, p.t) orelse continue;
            const who = i.app orelse i;
            for (list[0..n]) |*s| {
                if (s.id != who.id) continue;
                s.much += x.much;
                break;
            } else if (n < list.len) {
                list[n] = .{ .name = who.name, .much = x.much, .id = who.id };
                n += 1;
            }
        }
        std.mem.sort(Share, list[0..n], {}, struct {
            fn before(_: void, x: Share, y: Share) bool {
                return x.much > y.much;
            }
        }.before);
        n = @min(n, named);
        var left = vram;
        for (list[0..n]) |s| left -= s.much;
        if (left > 0) {
            list[n] = .{ .name = if (n > 0) "Others" else "In use", .much = left };
            n += 1;
        }
        var parts: [named + 1]dots.Part = undefined;
        var colors: [named + 1]Color = undefined;
        var says: [named + 1]Say = undefined;
        for (list[0..n], parts[0..n], colors[0..n], says[0..n], 0..) |s, *part, *c, *w, i| {
            c.* = pal.part(if (s.id == 0 and i > 0) 5 else i);
            part.* = .{ .much = s.much, .color = c.* };
            w.* = .{ s.name, p.say.amount(.mem, s.much) };
        }
        t.field("card memory", 0, .{ .parts = parts[0..n], .all = all, .rows = card_rows, .pitch = card_pitch, .empty = pal.track });
        t.y += 9;
        t.legend(says[0..n], colors[0..n]);
    }
    const most_held = 32;
    const card_rows = 8;
    const card_pitch = 9.5;

    // ── the disks ───────────────────────────────────────────────────────────────────────────

    /// The one that was picked, or else the one the system is on.
    fn drive(p: Page) ?*const board.Drive {
        const all = p.still.drives;
        for (all) |*x| if (App.driveId(x.name) == p.app.drive) return x;
        for (all) |*x| if (std.mem.eql(u8, x.name, p.still.device)) return x;
        return if (all.len > 0) &all[0] else null;
    }

    fn disk(p: Page) void {
        const b = p.b;
        const app = p.app;
        const x = p.drive() orelse {
            p.device(if (app.model.machine.disk.len > 0) app.model.machine.disk else "Disk", "");
            return b.say(if (p.d != null) tiles.no_disk else if (app.pin != null) "Go live to see the disks." else "Looking …");
        };
        const h = p.still;
        const several = h.drives.len > 1;
        const room: board.Room = .of(h.systems, x.name);
        p.device(x.model, if (std.mem.eql(u8, x.name, h.device)) "The system is on it" else "");
        if (several) p.pick(x);

        const came: tiles.Minute = .ofDisk(app, x.name, false);
        const wrote: tiles.Minute = .ofDisk(app, x.name, true);
        const moved = app.model.moved(x.name, p.t);
        const high = 142;
        var t = tiles.tile(b, null, 0, tiles.whole(b, Tile.over + 20 + 6 + high + 8 + 18 + Tile.under - 4), null);
        t.name("The last minute", app.fmt("Read {s}  ·  Write {s}", .{ p.say.amount(.disk, moved[0]), p.say.amount(.disk, moved[1]) }));
        t.y += 6;
        tiles.mirror(b, "disk minute", .{ .x = t.x, .y = t.y, .w = t.width(), .h = high }, &came, &wrote);
        t.y += high + 8;
        if (t.shows) _ = put(b.ui, style(.text, 13), "Now", t.right, t.y + 9, .right, null, b.pal.sub);
        t.say("Read above the line, write below it");

        // What a pinned second doesn't know.
        const now: board.Drive = if (p.d != null) x.* else .{ .name = "", .model = "", .size = 0 };
        // Milliseconds of a second in which it did something.
        const busy = @min(100, now.busy.each / 10) + 0 * now.busy.each;
        // One that takes longer than that is felt.
        const slow = 20;
        const failing = x.health.state == .failing;
        _ = tiles.gauges(b, "disk gauge", &.{
            p.warmth(now.heat, x.heat_most),
            .{ .name = "Health", .value = p.say.health(x.health), .part = switch (x.health.state) {
                .unknown => nan,
                .failing => 1,
                .good => if (x.health.left) |n| @as(f32, @floatFromInt(n)) / 100 else 1,
            }, .hot = failing, .under = switch (x.health.state) {
                .unknown => "it doesn’t say",
                .failing => "Save your files",
                .good => if (x.health.left != null) "life left" else "it says of itself",
            } },
            .{ .name = "Busy", .value = p.say.plain("{d:.0}%", busy), .part = busy / 100, .hot = busy > 95, .under = "of the time" },
            .{ .name = "Answers in", .value = if (now.latency < 9.95) p.say.plain("{d:.1} ms", now.latency) else p.say.plain("{d:.0} ms", now.latency), .part = now.latency / slow, .hot = now.latency > slow, .under = "on average" },
        });

        var mine: usize = 0;
        for (h.systems) |s| mine += @intFromBool(std.mem.eql(u8, s.drive, x.name));
        const line = 24;
        const both = tiles.pair(b, @max(users_height, Tile.over + 20 + 4 + room_rows * room_pitch + 1 + 8 + line * @as(f32, @floatFromInt(mine)) + Tile.under - 3), 6);
        p.roomOn(both[0], x, room, line);
        p.users("disk users", both[1], if (several) "Who uses the disks now" else "Who is using it now", .disk);

        var list: [4 + most_loose]Say = undefined;
        list[0..4].* = .{
            .{ "Device", app.fmt("/dev/{s}", .{x.name}) },
            .{ "Scheduler", x.scheduler },
            .{ "Requests under way", p.say.count(now.in_flight) },
            .{ "Operations per second · read / write", if (std.math.isNan(now.reads.each)) "" else app.fmt("{s} / {s}", .{ p.say.whole(now.reads.each), p.say.whole(now.writes.each) }) },
        };
        // Those of which nobody says what disk they are on.
        var n: usize = 4;
        for (h.systems) |s| if (s.drive.len == 0 and n < list.len) {
            list[n] = .{ app.fmt("{s} · {s}", .{ s.at, s.kind }), app.fmt("{s} of {s}", .{ p.say.size(s.used), p.say.size(s.all) }) };
            n += 1;
        };
        p.details(list[0..n]);
    }
    const most_loose = 6;
    const room_rows = 8;
    const room_pitch = 9.5;

    /// The disks to choose from.
    fn pick(p: Page, on: *const board.Drive) void {
        const b = p.b;
        const all = p.still.drives;
        const across = @min(all.len, 3);
        const w = (b.right - b.x + 6) / @as(f32, @floatFromInt(across)) - 6;
        const high = 50;
        for (all, 0..) |*x, i| {
            const r: Rect = .{ .x = b.x + @as(f32, @floatFromInt(i % across)) * (w + 6), .y = b.y + @as(f32, @floatFromInt(i / across)) * (high + 6), .w = w, .h = high };
            const t = b.touch("drive", i, r);
            if (t.hit) {
                p.app.drive = App.driveId(x.name);
                b.ui.refresh();
            }
            if (r.y >= b.clip.bottom() or r.bottom() <= b.clip.y) continue;
            const mine = x == on;
            b.element();
            if (mine) {
                look.box(b.ui, r, .{ .radius = 7, .fill = b.pal.sel });
                look.box(b.ui, .{ .x = r.x, .y = r.y + 12, .w = 2, .h = high - 24 }, .{ .radius = 1, .fill = b.pal.hot });
            }
            b.plate(t, r);
            _ = put(b.ui, style(.medium, 13), x.model, r.x + 12, r.y + 17, .left, w - 20, if (mine or t.over) b.pal.ink else b.pal.txt);
            _ = put(b.ui, style(.text, 13), p.say.room(.of(p.still.systems, x.name), x.size), r.x + 12, r.y + 34, .left, w - 20, b.pal.sub);
        }
        b.y += @as(f32, @floatFromInt((all.len + across - 1) / across)) * (high + 6) + 6;
    }

    /// How full it is, and its file systems.
    fn roomOn(p: Page, r: Rect, x: *const board.Drive, room: board.Room, line: f32) void {
        const b = p.b;
        var t = tiles.tile(b, null, 0, r, null);
        t.name("Room", p.say.room(room, x.size));
        t.y += 4;
        // Empty dots would say that it is empty.
        if (room.all == 0) return t.say("Not mounted, so how full it is isn’t known.");
        t.room("room on it", 0, room_rows, room_pitch, room.part(), room.part() > 0.9);
        t.y += 8;
        for (p.still.systems) |s| if (std.mem.eql(u8, s.drive, x.name)) {
            if (t.shows) {
                const vw = put(b.ui, style(.medium, 13), p.app.fmt("{s} of {s}", .{ p.say.size(s.used), p.say.size(s.all) }), t.right, t.y + line / 2, .right, null, b.pal.ink);
                _ = put(b.ui, style(.text, 13), p.app.fmt("{s} · {s}", .{ s.at, s.kind }), t.x, t.y + line / 2, .left, t.width() - vw - 12, b.pal.sub);
            }
            t.y += line;
        };
    }

    // ── the network ─────────────────────────────────────────────────────────────────────────

    fn network(p: Page) void {
        const b = p.b;
        const down = p.fact(.down);
        const all = p.total(.net);
        const h = p.still;
        p.device(activity.device(p.app, .net), "");
        b.specs(&.{
            .{ "Download", p.say.amount(.net, down) },
            .{ "Upload", if (std.math.isNan(all)) "—" else p.say.amount(.net, @max(0, all - down)) },
            .{ "Local IP", Speech.known(h.local) },
            .{ "Link speed", if (h.speed == 0) "—" else p.say.bits(h.speed) },
            .{ "Signal", if (h.wireless) (if (p.now.signal != 0) p.app.fmt("{d} dBm", .{p.now.signal}) else "—") else if (h.mtu > 0) "Cable" else "—" },
            .{ "Gateway", Speech.known(h.gateway) },
        });
        b.y += 16;
        b.rule();
        b.title("Open connections", "");
        p.talks();
        b.y += 12;
        b.rule();
        p.lower("Interface counters");
        b.line("MTU", if (h.mtu > 0) p.say.whole(@floatFromInt(h.mtu)) else "");
        b.line("Packets in / out per second", if (std.math.isNan(p.now.packets_in.each)) "" else p.app.fmt("{s} / {s}", .{ p.say.whole(p.now.packets_in.each), p.say.whole(p.now.packets_out.each) }));
        b.line("Dropped packets · in / out", p.say.pair(p.now.dropped));
        b.line("Errors · in / out", p.say.pair(p.now.errors));
    }

    /// More than anybody reads.
    const most_talks = 60;

    fn talks(p: Page) void {
        const b = p.b;
        const d = p.d orelse {
            b.say(if (p.app.pin != null) "Connections are only known for now. Go live to see them." else "Looking …");
            return;
        };
        const list = d.hard.talks;
        if (list.len == 0) b.say("None right now.");
        for (list[0..@min(list.len, most_talks)], 0..) |*t, i| {
            const who = if (t.pid == 0) "Another user’s program" else if (p.app.model.byPid(t.pid, p.t)) |x| p.app.fmt("{s} · {d}", .{ if (x.app) |a| a.name else x.name, t.pid }) else p.app.fmt("Process {d}", .{t.pid});
            const times = if (t.times > 1) p.app.fmt("  × {d}", .{t.times}) else "";
            if (b.place(who, p.app.fmt("{s}  {s}{s}", .{ if (t.udp) "UDP" else "TCP", t.remote, times }), i)) {
                p.app.copy(t.remote);
                b.ui.refresh();
            }
        }
        if (list.len > most_talks) b.say(p.app.fmt("And {d} more.", .{list.len - most_talks}));
        if (d.refused.any() and flow.locked(b, if (d.refused.count == 1) "One connection is another user’s: its program is locked." else p.app.fmt("{d} connections are other users’: their programs are locked.", .{d.refused.count}))) {
            p.app.unlock_asked = true;
            b.ui.refresh();
        }
    }
};
