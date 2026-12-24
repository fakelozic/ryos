//! The first page: the whole PC at a glance. The processor, the memory and the graphics card come
//! first, then who is busy, the network and the disks, and what kind of PC it is. Each tile leads to all
//! that is known of it. The numbers are the model's, so a second gone by shows its own; the rest is read
//! by `board.zig` while the page is open.

const std = @import("std");
const zui = @import("zui");
const app_mod = @import("app.zig");
const board = @import("board.zig");
const detail = @import("detail.zig");
const dots = @import("dots.zig");
const look = @import("look.zig");
const model_mod = @import("model.zig");
const page = @import("page.zig");
const tiles = @import("tiles.zig");
const words = @import("words.zig");
const view_mod = @import("view.zig");

const Ui = zui.Ui;
const Rect = zui.draw.Rect;
const App = app_mod.App;
const Item = model_mod.Item;
const Metric = model_mod.Metric;
const Fact = model_mod.Fact;
const Tile = tiles.Tile;
const Say = tiles.Say;
const Speech = @import("speech.zig").Speech;
const put = look.put;
const style = look.style;

/// Who uses the processor and the graphics card most, and the order they stand in: it changes only every
/// few seconds, and not under the pointer.
pub const Busiest = struct {
    ids: [most]u64 = undefined,
    count: usize = 0,
    /// When they were put in order, and for which second.
    at: u64 = 0,
    pinned: bool = false,
    /// The pointer was on them in the last picture.
    over: bool = false,

    pub const most = 6;
    const lasts = 3;

    fn list(b: *Busiest, app: *const App, buf: *[most]*Item) []*Item {
        const now = app.at();
        const same = b.pinned == (app.pin != null) and if (app.pin != null) b.at == now else now >= b.at and (b.over or now - b.at < lasts);
        if (!same or b.count == 0) b.sort(app);
        var n: usize = 0;
        for (b.ids[0..b.count]) |id| if (app.model.byId(id)) |i| if (app.there(i)) {
            buf[n] = i;
            n += 1;
        };
        // One has closed: another takes its place.
        if (n < b.count) {
            b.sort(app);
            n = 0;
            for (b.ids[0..b.count]) |id| {
                buf[n] = app.model.byId(id).?;
                n += 1;
            }
        }
        return buf[0..n];
    }
    fn sort(b: *Busiest, app: *const App) void {
        b.at = app.at();
        b.pinned = app.pin != null;
        var first: app_mod.First(most) = .{};
        for (app.model.apps.items) |i| if (!i.kind.bare() and app.there(i)) first.add(i, app.steady(i, .cpu) + app.steady(i, .gpu));
        b.count = first.count;
        for (first.items[0..b.count], b.ids[0..b.count]) |i, *id| id.* = i.id;
    }
};

pub fn view(ui: *Ui, app: *App, pal: *const look.Pal, W: f32, H: f32) void {
    var b: page.Body = .begin(ui, app, pal, W, view_mod.bar_height, H);
    defer b.end();
    var buf: [Busiest.most]*Item = undefined;
    const empty: detail.Detail = .{};
    const d = app.board() orelse &empty;
    const p: Page = .{ .b = &b, .app = app, .say = .{ .app = app }, .t = app.at(), .d = d, .live = app.pin == null and d != &empty, .busy = app.overview.list(app, &buf) };
    p.heading();

    const first = tiles.pair(&b, processor_height, 6);
    p.processor(first[0]);
    p.memory(first[1]);
    p.graphics();
    const second = tiles.pair(&b, busiest_height, 7);
    p.busiest(second[0]);
    p.network(second[1]);
    const third = tiles.pair(&b, p.disksHeight(), 7);
    p.disks(third[0]);
    p.computer(third[1]);
}

const graph_height = 74;
const processor_height = Tile.over + 20 + 40 + graph_height + 12 + Tile.factsHeight(3, 6) + Tile.under;
const busiest_height = Tile.over + 20 + 26 + Busiest.most * 30.0 + Tile.under - 4;

const Page = struct {
    b: *page.Body,
    app: *App,
    say: Speech,
    /// The second shown.
    t: u64,
    d: *const detail.Detail,
    /// What was read for the page is true now: it is there, and nobody looks back.
    live: bool,
    busy: []const *Item,

    fn fact(p: Page, f: Fact) f32 {
        return p.app.model.fact(f, p.t);
    }
    fn total(p: Page, m: Metric) f32 {
        return p.app.model.total(m, p.t);
    }
    /// What only the page itself reads: not known of a second gone by.
    fn now(p: Page, v: f32) f32 {
        return if (p.live) v else std.math.nan(f32);
    }

    /// One that leads to the page about `m`.
    fn tile(p: Page, m: Metric, r: Rect) Tile {
        var hit = false;
        const t = tiles.tile(p.b, "device", @backingInt(m), r, &hit);
        if (hit) {
            p.app.openDevice(m);
            p.b.ui.refresh();
        }
        return t;
    }

    fn heading(p: Page) void {
        const b = p.b;
        const app = p.app;
        const k = &app.model.machine;
        const mid = b.y + 33;
        const taken = tiles.goLive(b, mid);
        if (b.shows(56)) {
            b.element();
            const nw = put(b.ui, .{ .face = look.Face.title.id(), .size = 22, .spacing = -0.62 }, "Overview", b.x, mid, .left, null, b.pal.ink);
            b.element();
            var u: [32]u8 = undefined;
            const up = if (p.live and p.d.hard.up > 0) app.fmt("on for {s}", .{words.span(p.d.hard.up, &u)}) else "";
            const say = p.say.join(&.{ k.host, k.system, up });
            _ = put(b.ui, style(.text, 13), say, b.right - taken, mid + 1, .right, b.right - taken - b.x - nw - 20, b.pal.sub);
        }
        b.y += 58;
    }

    // ── the tiles ───────────────────────────────────────────────────────────────────────────

    fn processor(p: Page, r: Rect) void {
        const app = p.app;
        const k = &app.model.machine;
        var t = p.tile(.cpu, r);
        t.name("Processor", k.cpu);
        const percent = app.model.coresAt(p.t);
        if (t.shows and percent.len > 0 and !app.recorded()) {
            const w = @min(168, t.width() - 96);
            app.easel.put(p.b.ui, "threads", 0, .{ .x = t.right - w, .y = t.y, .w = w, .h = dots.Bars.height }, &dots.Bars{ .percent = percent, .full = p.b.pal.cool, .hot = p.b.pal.hot, .empty = p.b.pal.track });
        }
        t.big(p.say.amount(.cpu, p.total(.cpu)), "");
        p.graph(&t, "processor graph", .cpu);
        var running: usize = 0;
        for (app.model.procs.items) |i| running += @intFromBool(app.there(i));
        t.facts(3, &.{
            .{ t.either("Temperature", "Heat", 280), p.say.plain("{d:.0} °C", p.fact(.heat)) },
            .{ "Clock speed", p.say.plain("{d:.1} GHz", p.fact(.clock)) },
            .{ "Power", p.say.power(p.fact(.cpu_watts)) },
            .{ "Cores", if (k.cores == 0) "—" else if (t.width() < 280 or k.threads == k.cores) app.fmt("{d}", .{k.cores}) else app.fmt("{d} · {d} threads", .{ k.cores, k.threads }) },
            .{ t.either("Load · 1 min", "Load", 280), if (p.live and p.d.hard.load != null) app.fmt("{d:.2}", .{p.d.hard.load.?[0]}) else "—" },
            .{ "Processes", if (running > 0) app.fmt("{d}", .{running}) else "—" },
        }, null);
    }

    /// The last minute of a number, and in it that of the busiest app.
    fn graph(p: Page, t: *Tile, id: []const u8, m: Metric) void {
        const all: tiles.Minute = .of(p.app, @fromBackingInt(@backingInt(m)));
        const known = m != .gpu or p.app.model.gpu_shares;
        const one = if (p.busy.len > 0 and known) p.app.minuteOf(p.busy[0], m) else null;
        tiles.graph(p.b, id, .{ .x = t.x, .y = t.y, .w = t.width(), .h = graph_height }, &all, one, 100, .{});
        t.y += graph_height + 12;
    }

    fn memory(p: Page, r: Rect) void {
        const app = p.app;
        const pal = p.b.pal;
        const k = &app.model.machine;
        var t = p.tile(.mem, r);
        t.name("Memory", if (k.installed > 0) app.fmt("{d:.0} GB {s}", .{ k.installed, k.memory_kind }) else "");
        t.big(p.say.amount(.mem, p.total(.mem)), if (k.memory > 0) app.fmt("of {d:.1} GB", .{k.memory}) else "");
        // Apps, what is squeezed, the desktop with the background work, and Linux.
        var much: [4]f32 = @splat(0);
        const eyes = app.eyes();
        for (app.model.apps.items) |i| if (i.of == 0 and app.there(i)) {
            const v = eyes.part(i, .mem);
            if (!std.math.isNan(v)) much[
                switch (i.kind) {
                    .app => 0,
                    .squeezed => 1,
                    .desktop, .background => 2,
                    .linux => 3,
                }
            ] += v;
        };
        const colors = [_]zui.draw.Color{ pal.part(0), pal.part(2), pal.part(1), pal.part(5) };
        var parts: [much.len]dots.Part = undefined;
        for (&parts, much, colors) |*to, v, c| to.* = .{ .much = v, .color = c };
        t.field("memory dots", 0, .{ .parts = &parts, .all = k.memory, .rows = 7, .pitch = 8.6, .empty = pal.track });
        t.y += 11;
        var says: [much.len]Say = undefined;
        for (&says, [_][]const u8{ "Apps", "Compressed", "Desktop", "Linux" }, much) |*to, n, v| to.* = .{ n, if (std.math.isNan(p.total(.mem))) "—" else p.say.amount(.mem, v) };
        t.legend(&says, &colors);
        t.y = r.bottom() - Tile.under - comptime Tile.factsHeight(3, 3);
        t.facts(3, &.{
            .{ "Available", p.say.amount(.mem, app.model.available(p.t)) },
            .{ "Speed", if (k.memory_speed > 0) app.fmt("{d} MT/s", .{k.memory_speed}) else "—" },
            .{ "Slots", if (k.slots > 0) app.fmt("{d} of {d} used", .{ k.slots_used, k.slots }) else "—" },
        }, null);
    }

    fn graphics(p: Page) void {
        const b = p.b;
        const app = p.app;
        const k = &app.model.machine;
        const known = k.gpu.len > 0;
        const h: f32 = if (known) Tile.over + 20 + 40 + graph_height + 12 + comptime Tile.factsHeight(4, 4) + Tile.under else Tile.over + 20 + 24 + Tile.under - 4;
        var t = p.tile(.gpu, tiles.whole(b, h));
        t.name("Graphics", k.gpu);
        if (!known) {
            t.y += 2;
            return t.say(tiles.no_card);
        }
        // Its numbers at the left, what it does at the right.
        const right = t.right;
        t.right = @round(t.x + (t.width() - 26) * 0.56);
        const top = t.y;
        t.big(p.say.amount(.gpu, p.total(.gpu)), "");
        p.graph(&t, "graphics graph", .gpu);
        t.facts(4, &.{
            .{ t.either("Temperature", "Heat", 330), p.say.plain("{d:.0} °C", p.fact(.gpu_heat)) },
            .{ t.either("Clock speed", "Clock", 330), p.say.plain("{d:.1} GHz", p.now(p.d.hard.clock) / 1000) },
            .{ "Power", p.say.plain("{d:.0} W", p.fact(.watts)) },
            .{ "Fan", p.say.plain("{d:.0}%", p.now(p.d.hard.fan)) },
        }, null);
        t.x = t.right + 26;
        t.right = right;
        t.y = top + 6;
        const vram = p.fact(.vram);
        const Lane = struct { []const u8, []const u8, f32 };
        for ([_]Lane{
            .{ "3D and games", p.say.amount(.gpu, p.total(.gpu)), p.total(.gpu) / 100 },
            .{ "Playing video", p.say.amount(.gpu, p.fact(.decode)), p.fact(.decode) / 100 },
            .{ "Its own memory", if (std.math.isNan(vram) or k.vram == 0) "—" else app.fmt("{d:.1} of {d:.0} GB", .{ vram, k.vram }), vram / @max(1, k.vram) },
        }, 0..) |l, i| {
            if (t.shows) {
                const vw = put(b.ui, style(.medium, 13), l[1], t.right, t.y + 9, .right, null, b.pal.ink);
                _ = put(b.ui, style(.text, 13), l[0], t.x, t.y + 9, .left, t.width() - vw - 10, b.pal.sub);
            }
            t.y += 22;
            t.room("graphics room", i, 3, 7.4, l[2], l[2] > 0.95);
            t.y += 13;
        }
    }

    fn busiest(p: Page, r: Rect) void {
        const b = p.b;
        const app = p.app;
        const pal = b.pal;
        var hit = false;
        var t = tiles.tile(b, "all apps", 0, r, &hit);
        if (hit) {
            app.goTo(.activity);
            b.ui.refresh();
        }
        t.name("Busiest apps", "All apps");
        // Three columns of numbers from the right, and dots before them where there is room.
        const ends = [_]f32{ t.right - 134, t.right - 60, t.right };
        const wide = t.width() > 430;
        const left = ends[0] - 52 - if (wide) @as(f32, tiles.meter_width + 6) else 0;
        if (t.shows) for (ends, [_][]const u8{ "CPU", "Memory", "GPU" }) |x, w| {
            _ = put(b.ui, style(.text, 13), w, x, t.y + 14, .right, null, pal.sub);
        };
        t.y += 26;
        const eyes = app.eyes();
        app.overview.over = false;
        for (p.busy, 0..) |i, n| {
            const line: Rect = .{ .x = t.x - 8, .y = t.y + 1, .w = t.width() + 16, .h = 28 };
            const touch = b.touch("busy", n, line);
            if (touch.hit) {
                app.openApp(i.id, .cpu);
                b.ui.refresh();
            }
            app.overview.over = app.overview.over or touch.over;
            if (t.shows) {
                b.plate(touch, line);
                const mid = t.y + 15;
                const cpu = eyes.part(i, .cpu);
                _ = put(b.ui, style(.text, 13), i.name, t.x, mid, .left, left - t.x - 10, pal.ink);
                if (wide) tiles.meter(b, "busy dots", n, left, mid, cpu / 100, n == 0);
                for (ends, [_]Metric{ .cpu, .mem, .gpu }) |x, m| {
                    const v = eyes.part(i, @fromBackingInt(@backingInt(m)));
                    _ = put(b.ui, style(.medium, 13), p.say.amount(m, v), x, mid, .right, null, if (v == 0) pal.dim else pal.ink);
                }
            }
            t.y += 30;
        }
    }

    fn network(p: Page, r: Rect) void {
        const app = p.app;
        const h = &p.d.hard;
        const k = &app.model.machine;
        var t = p.tile(.net, r);
        t.name("Network", if (k.net.len == 0) "Not connected" else if (h.speed > 0 and !h.wireless) app.fmt("{s}, {s}", .{ k.net, p.say.bits(h.speed) }) else k.net);
        t.big(p.say.amount(.net, p.total(.net)), "");
        const facts = comptime Tile.factsHeight(2, 4);
        const end = r.bottom() - Tile.under - facts - 12;
        const both = tiles.netMinute(app);
        tiles.mirror(p.b, "network graph", .{ .x = t.x, .y = t.y, .w = t.width(), .h = end - t.y }, &both[0], &both[1]);
        t.y = end + 12;
        const down = p.fact(.down);
        const moved: [2][]const u8 = if (p.live and h.moved != null) .{ p.say.bytes(h.moved.?[0]), p.say.bytes(h.moved.?[1]) } else .{ "—", "—" };
        t.facts(2, &.{
            .{ "Down, above", p.say.amount(.net, down) },
            .{ "Up, below", p.say.amount(.net, p.total(.net) - down) },
            .{ t.either("Received since start", "Received", 260), moved[0] },
            .{ t.either("Sent since start", "Sent", 260), moved[1] },
        }, null);
    }

    const drive_height = 20 + 23 + 9 + 36;
    /// More than that are on their own page.
    const most_drives = 4;

    fn drives(p: Page) []const board.Drive {
        const all = p.d.hard.drives;
        return all[0..@min(all.len, most_drives)];
    }
    fn disksHeight(p: Page) f32 {
        // Before the first answer: one, as nearly every PC has.
        const n: f32 = @floatFromInt(@max(1, p.drives().len));
        return @max(Tile.over + 20 + 10 + n * (drive_height + 25) - 25 + Tile.under, Tile.over + 20 + 6 + comptime Tile.factsHeight(2, 8) + Tile.under);
    }
    fn disks(p: Page, r: Rect) void {
        const b = p.b;
        const app = p.app;
        var t = p.tile(.disk, r);
        const list = p.drives();
        const more = p.d.hard.drives.len - list.len;
        t.name(if (list.len == 1) "Disk" else "Disks", if (more > 0) app.fmt("And {d} more", .{more}) else "");
        t.y += 10;
        if (list.len == 0 and p.live) t.say(tiles.no_disk);
        for (list, 0..) |*x, i| {
            if (i > 0) {
                if (t.shows) look.hair(b.ui, t.x, t.y - 13, t.width(), b.pal.hair);
            }
            const room: board.Room = .of(p.d.hard.systems, x.name);
            const full = room.part() > 0.9;
            if (t.shows) {
                const vw = put(b.ui, style(.text, 13), p.say.room(room, x.size), t.right, t.y + 9, .right, null, b.pal.sub);
                _ = put(b.ui, style(.medium, 13), x.model, t.x, t.y + 9, .left, t.width() - vw - 12, b.pal.ink);
            }
            t.y += 21;
            t.room("disk room", i, 3, 7.4, room.part(), full);
            t.y = @round(t.y + 9);
            const moved = app.model.moved(x.name, p.t);
            t.facts(4, &.{
                .{ "Read", p.say.amount(.disk, moved[0]) },
                .{ "Write", p.say.amount(.disk, moved[1]) },
                .{ t.either("Temperature", "Heat", 330), p.say.plain("{d:.0} °C", p.now(x.heat)) },
                .{ "Health", p.say.health(x.health) },
            }, if (x.health.state == .failing) 3 else null);
            t.y += 25;
        }
    }

    fn computer(p: Page, r: Rect) void {
        const app = p.app;
        const k = &app.model.machine;
        const about = &p.d.about;
        var hit = false;
        var t = tiles.tile(p.b, "this pc", 0, r, &hit);
        if (hit) {
            app.goTo(.services);
            p.b.ui.refresh();
        }
        t.name("System", "Services");
        t.y += 6;
        const failed = about.failed orelse 0;
        t.facts(2, &.{
            .{ "Linux", Speech.known(k.kernel) },
            .{ "Desktop", Speech.known(k.desktop) },
            .{ "Mainboard", Speech.known(k.board) },
            .{ "Screen", if (app.screen[0] > 0) app.fmt("{d} × {d}", .{ app.screen[0], app.screen[1] }) else "—" },
            .{ "Last start took", if (p.d.boot > 0) app.fmt("{d:.1} s", .{@as(f32, @floatFromInt(p.d.boot)) / 1000}) else "—" },
            .{ "Opens at login", if (about.at_login) |n| p.say.many(n, "app") else "—" },
            .{ t.either("Services running", "Services up", 240), if (about.running) |n| app.fmt("{d}", .{n}) else "—" },
            .{ "Services failed", if (about.failed == null) "—" else if (failed == 0) "None" else app.fmt("{d}", .{failed}) },
        }, if (failed > 0) 7 else null);
    }
};
