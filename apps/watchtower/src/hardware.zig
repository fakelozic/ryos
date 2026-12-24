//! The page "Hardware": one device at a time, all that is known of it. What each second's list has
//! comes from the model, so a pinned second shows its own; the rest is read by `board.zig` while the
//! page is open, and only what stays the same still shows for a second gone by.

const std = @import("std");
const zui = @import("zui");
const app_mod = @import("app.zig");
const board = @import("board.zig");
const detail = @import("detail.zig");
const flow = @import("flow.zig");
const look = @import("look.zig");
const model_mod = @import("model.zig");
const page = @import("page.zig");
const words = @import("words.zig");
const activity = @import("activity.zig");
const Metrics = @import("metrics.zig").Metrics;
const view_mod = @import("view.zig");

const Ui = zui.Ui;
const Rect = zui.draw.Rect;
const App = app_mod.App;
const Pal = look.Pal;
const Metric = model_mod.Metric;
const Fact = model_mod.Fact;
const put = look.put;
const style = look.style;
const nan = std.math.nan(f32);

pub fn view(ui: *Ui, app: *App, pal: *const Pal, W: f32, H: f32) void {
    var b: page.Body = .begin(ui, app, pal, W, view_mod.bar_height, H);
    defer b.end();
    var t: [32]u8 = undefined;
    const top = b.y;
    b.heading("Hardware", if (app.pin) |s| app.fmt("Linux · Wayland   ·   Pinned at {s}", .{words.second(app.model.wall(s), app.twelve, &t)}) else "Linux · Wayland   ·   Live");
    back(&b, top + 45);

    var five: Metrics = .of(W, b.y + 9);
    five.press(ui, app, b.clip);
    five.draw(ui, app, pal);
    b.y += 82;

    const name = activity.device(app, app.metric);
    if (b.shows(60)) {
        b.element();
        _ = put(ui, .{ .face = look.Face.medium.id(), .size = 19, .spacing = -0.45 }, if (name.len > 0) name else if (app.metric == .gpu) "No graphics card that Watchtower can read" else "Unknown", b.x, b.y + 33, .left, b.right - b.x, pal.ink);
    }
    b.y += 60;

    const empty: board.Hard = .{};
    const d = app.board();
    const p: Page = .{ .b = &b, .app = app, .t = app.at(), .still = if (d) |x| &x.hard else &empty, .now = if (d != null and app.pin == null) &d.?.hard else &empty, .d = if (app.pin == null) d else null };
    switch (app.metric) {
        .cpu => p.processor(),
        .mem => p.memory(),
        .gpu => p.graphics(),
        .disk => p.disk(),
        .net => p.network(),
    }
}

/// The way back to "Activity".
fn back(b: *page.Body, mid: f32) void {
    const st = style(.medium, 13);
    const w = @ceil(look.wide(b.ui, st, "Activity")) + 12 + 14 + 7 + 12;
    const r: Rect = .{ .x = b.right - w, .y = mid - 16, .w = w, .h = 32 };
    const t = b.touch("to activity", 0, r);
    if (t.hit) {
        b.app.goTo(.activity);
        b.ui.refresh();
    }
    if (!b.shows(60)) if (r.bottom() < b.clip.y) return;
    b.element();
    look.box(b.ui, r, .{ .radius = 7, .fill = if (t.held) b.pal.track else if (t.over) b.pal.elev else b.pal.flat, .border = .{ .width = 1, .color = if (t.over) b.pal.track else b.pal.hair } });
    const ink = if (t.over) b.pal.ink else b.pal.txt;
    look.symbol(b.ui, .left, r.x + 12, mid, 14, ink);
    _ = put(b.ui, st, "Activity", r.x + 33, mid, .left, null, ink);
}

const Page = struct {
    b: *page.Body,
    app: *App,
    /// The second shown.
    t: u64,
    /// What stays as it is, from the last look however old, and what is only true now.
    still: *const board.Hard,
    now: *const board.Hard,
    d: ?*const detail.Detail,

    // ── words ───────────────────────────────────────────────────────────────────────────────

    fn fact(p: Page, f: Fact) f32 {
        return p.app.model.fact(f, p.t);
    }
    fn total(p: Page, m: Metric) f32 {
        return p.app.model.total(m, p.t);
    }
    fn amount(p: Page, m: Metric, v: f32) []const u8 {
        var b: [32]u8 = undefined;
        return p.app.hold(words.amount(m, v, &b));
    }
    /// "518 GB", "1.9 GB".
    fn size(p: Page, gb: f32) []const u8 {
        return if (gb >= 99.95 and gb < 999.5) p.app.fmt("{d:.0} GB", .{gb}) else p.amount(.mem, gb);
    }
    /// The number with its unit, or "—".
    fn plain(p: Page, comptime f: []const u8, v: f32) []const u8 {
        return if (std.math.isNan(v)) "—" else p.app.fmt(f, .{v});
    }
    fn whole(p: Page, v: f32) []const u8 {
        var b: [32]u8 = undefined;
        return if (std.math.isNan(v)) "—" else p.app.hold(words.whole(std.math.lossyCast(u64, @round(v)), &b));
    }
    fn count(p: Page, v: ?u32) []const u8 {
        return if (v) |n| p.app.fmt("{d}", .{n}) else "—";
    }
    fn or_(w: []const u8) []const u8 {
        return if (w.len > 0) w else "—";
    }
    fn pair(p: Page, v: ?[2]u64) []const u8 {
        var b: [2][32]u8 = undefined;
        const x = v orelse return "—";
        return p.app.fmt("{s} / {s}", .{ words.whole(x[0], &b[0]), words.whole(x[1], &b[1]) });
    }

    /// A line across, room, and a name.
    fn part(p: Page, name: []const u8) void {
        p.b.y += 16;
        p.b.rule();
        p.b.title(name, "");
    }
    /// The same with the way to the stalls beside it.
    fn lower(p: Page, name: []const u8) void {
        const b = p.b;
        p.b.y += 6;
        p.b.rule();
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
        if (r.bottom() < b.clip.y or r.y > b.clip.bottom()) return;
        b.element();
        b.plate(t, r);
        const ink = if (t.over) b.pal.ink else b.pal.sub;
        _ = put(b.ui, st, say, r.x + 8, mid, .left, null, ink);
        look.symbol(b.ui, .right, r.right() - 22, mid, 14, ink);
    }

    // ── the five ────────────────────────────────────────────────────────────────────────────

    fn processor(p: Page) void {
        const b = p.b;
        const k = &p.app.model.machine;
        const watts = p.power();
        if (watts.len == locked.len and std.mem.eql(u8, watts, locked)) {
            // The way to unlock it, where one looks for it.
            const each = (b.right - b.x + 22) / 3;
            const r: Rect = .{ .x = b.x + 2 * each - 10, .y = b.y + 66, .w = @min(each - 12, 130), .h = 48 };
            const t = b.touch("unlock power", 0, r);
            if (t.hit) {
                p.app.show(.unlock);
                b.ui.refresh();
            }
            b.element();
            b.plate(t, r);
        }
        b.specs(&.{
            .{ "Utilization", p.amount(.cpu, p.total(.cpu)) },
            .{ "Clock speed", p.plain("{d:.2} GHz", p.fact(.clock)) },
            .{ "Temperature", p.plain("{d:.0} °C", p.fact(.heat)) },
            .{ "Cores / threads", if (k.cores > 0) p.app.fmt("{d} / {d}", .{ k.cores, k.threads }) else "—" },
            .{ "L3 cache", if (p.still.l3 > 0) p.app.fmt("{d} MB", .{p.still.l3 >> 20}) else "—" },
            .{ "Power", watts },
        });
        p.part("Logical processors");
        p.cores();
        b.line("Load average · 1, 5, 15 min", if (p.now.load) |l| p.app.fmt("{d:.2} · {d:.2} · {d:.2}", .{ l[0], l[1], l[2] }) else "");
        var u: [32]u8 = undefined;
        b.line("Uptime", if (p.now.up > 0) p.app.hold(words.span(p.now.up, &u)) else "");
        b.line("Virtualization", if (p.still.up == 0) "" else if (p.still.virt.len == 0) "Not available" else p.app.fmt("{s}, {s}", .{ p.still.virt, if (p.still.virt_on) "on" else "off" }));
        p.lower("Scheduler");
        b.line("Running or ready tasks", p.count(p.now.running));
        b.line("Waiting for a disk", p.count(p.now.blocked));
        b.line("Context switches per second", p.whole(p.now.switches.each));
        b.line("CPU governor", p.still.governor);
    }

    const locked = "Locked";
    /// Linux keeps it to itself until the numbers are unlocked.
    fn power(p: Page) []const u8 {
        const w = p.fact(.cpu_watts);
        if (std.math.isNan(w) and p.app.pin == null and (p.app.rights == .off or p.app.rights == .refused)) return locked;
        return p.plain("{d:.0} W", w);
    }

    /// One small picture of the last minute for each thread.
    fn cores(p: Page) void {
        const b = p.b;
        const m = &p.app.model;
        const n = m.threads;
        b.y += 10;
        const across: usize = if (b.right - b.x > 640) 4 else 2;
        const gap = 9;
        const high = 86;
        const w = (b.right - b.x + gap) / @as(f32, @floatFromInt(across)) - gap;
        const seconds = 60;
        const first = (p.t + 1) -| seconds;
        for (0..n) |i| {
            const x = b.x + @as(f32, @floatFromInt(i % across)) * (w + gap);
            const y = b.y + @as(f32, @floatFromInt(i / across)) * (high + gap);
            if (y >= b.clip.bottom() or y + high <= b.clip.y) continue;
            look.elementN(b.ui, "core", i);
            look.box(b.ui, .{ .x = x, .y = y, .w = w, .h = high }, .{ .radius = 7, .fill = b.pal.flat });
            _ = put(b.ui, style(.text, 13), p.app.fmt("CPU {d}", .{i}), x + 10, y + 19, .left, null, b.pal.sub);
            const v = m.core(i, p.t);
            _ = put(b.ui, style(.strong, 13), if (std.math.isNan(v)) "—" else p.app.fmt("{d:.0}%", .{v}), x + w - 10, y + 19, .right, null, b.pal.ink);

            const r: Rect = .{ .x = x + 10, .y = y + 34, .w = w - 20, .h = 42 };
            var points: [seconds + 2][2]f32 = undefined;
            var many: usize = 0;
            for (0..seconds) |s| {
                const u = m.core(i, first + s);
                if (first + s > p.t or std.math.isNan(u)) continue;
                // The newest at the right, however few there are yet. Half the line's width stays inside.
                const back_: f32 = @floatFromInt(p.t - first - s);
                points[many] = .{ r.w * (1 - back_ / (seconds - 1)), 0.75 + (r.h - 0.75) * (1 - u / 100) };
                many += 1;
            }
            if (many < 2) continue;
            const line = points[0..many];
            points[many] = .{ r.w, r.h };
            points[many + 1] = .{ points[0][0], r.h };
            b.ui.list.path(r, .{ r.w, r.h }, &.{points[0 .. many + 2]}, .{ .fill = b.pal.cool.withAlpha(0.15) }) catch |e| b.ui.fail(e);
            b.ui.list.path(r, .{ r.w, r.h }, &.{line}, .{ .stroke = b.pal.cool, .stroke_width = 1.3 }) catch |e| b.ui.fail(e);
        }
        if (n > 0) b.y += @as(f32, @floatFromInt((n + across - 1) / across)) * (high + gap) - gap;
        b.y += 26;
    }

    fn memory(p: Page) void {
        const b = p.b;
        const k = &p.app.model.machine;
        const used = p.total(.mem);
        const swap = p.fact(.swap);
        const free = p.app.model.available(p.t);
        b.specs(&.{
            .{ "In use", p.amount(.mem, used) },
            .{ "Available", p.amount(.mem, free) },
            .{ "Swap used", p.amount(.mem, swap) },
            .{ "Speed", if (k.memory_speed > 0) p.app.fmt("{d} MT/s", .{k.memory_speed}) else "—" },
            .{ "Slots used", if (k.slots > 0) p.app.fmt("{d} of {d}", .{ k.slots_used, k.slots }) else "—" },
            .{ "Swap total", if (k.swap > 0) p.amount(.mem, k.swap) else "None" },
        });
        p.part("Physical memory");
        b.y += 6;
        b.stripe(used / @max(0.1, k.memory));
        b.y += 6;
        var apps: f32 = 0;
        const l = p.app.eyes();
        const all = p.app.model.apps.items;
        for (all) |i| if (!i.sys and p.app.there(i)) {
            const v = l.part(i, .mem);
            if (!std.math.isNan(v)) apps += v;
        };
        b.line("Apps", p.amount(.mem, apps));
        // The desktop, the services, and what is nobody's.
        for (all) |i| if (i.sys and i.of == 0 and p.app.there(i)) b.line(i.name, p.amount(.mem, l.part(i, .mem)));
        b.line("Available", p.amount(.mem, free));
        b.line("Memory stalls · 10 s", p.plain("{d:.2}%", p.fact(.stall_mem)));
        p.lower("Virtual memory");
        b.line("Page cache", p.amount(.mem, p.now.cached));
        b.line("Waiting to be written to disk", p.amount(.mem, p.now.dirty));
        b.line("Swap device", p.still.swaps);
        b.line("Major faults per second", p.whole(p.now.faults.each));
    }

    fn graphics(p: Page) void {
        const b = p.b;
        const k = &p.app.model.machine;
        const vram = p.fact(.vram);
        const h = p.still;
        b.specs(&.{
            .{ "Utilization", p.amount(.gpu, p.total(.gpu)) },
            .{ "Dedicated memory", if (std.math.isNan(vram) or k.vram == 0) "—" else p.app.fmt("{s} / {d:.0} GB", .{ p.amount(.mem, vram), k.vram }) },
            .{ "Temperature", p.plain("{d:.0} °C", p.fact(.gpu_heat)) },
            .{ "Graphics clock", p.mhz(p.now.clock) },
            .{ "Power", p.plain("{d:.0} W", p.fact(.watts)) },
            .{ "PCIe link", if (h.link[0] == 0) "—" else if (h.link_most[0] > h.link[0]) p.app.fmt("Gen {d} ×{d}, up to {d}", .{ h.link[0], h.link[1], h.link_most[0] }) else p.app.fmt("Gen {d} ×{d}", .{ h.link[0], h.link[1] }) },
        });
        p.part("Engine activity");
        for ([_][]const u8{ "3D / Compute", "Video decode", "Video encode" }, [_]f32{ p.total(.gpu), p.now.decode, p.now.encode }) |name, v| {
            b.line(name, p.amount(.gpu, v));
            b.stripe(v / 100);
            b.y += 4;
        }
        b.y += 4;
        p.lower("Driver and sensors");
        b.line("Driver", h.driver);
        b.line("Memory clock", p.mhz(p.now.memory_clock));
        b.line("Fan", p.plain("{d:.0}%", p.now.fan));
        b.line("Power limit", p.plain("{d:.0} W", h.watts_most));
    }
    fn mhz(p: Page, v: f32) []const u8 {
        return if (std.math.isNan(v)) "—" else p.app.fmt("{s} MHz", .{p.whole(v)});
    }

    fn disk(p: Page) void {
        const b = p.b;
        const read = p.fact(.read);
        const all = p.total(.disk);
        const h = p.still;
        const mine: ?*const board.Drive = for (h.drives) |*x| {
            if (std.mem.eql(u8, x.name, h.device)) break x;
        } else null;
        b.specs(&.{
            .{ "Read", p.amount(.disk, read) },
            .{ "Write", if (std.math.isNan(all)) "—" else p.amount(.disk, @max(0, all - read)) },
            .{ "Latency", p.plain("{d:.2} ms", p.now.latency) },
            .{ "Temperature", if (mine != null and p.d != null) p.plain("{d:.0} °C", mine.?.heat) else "—" },
            .{ "Health", if (mine) |x| p.health(x) else "—" },
            .{ "Free space", p.plain("{d:.0} GB", p.app.model.machine.free) },
        });
        p.part("File systems");
        for (h.systems) |s| {
            b.line(p.app.fmt("{s} · {s}", .{ s.at, s.kind }), p.app.fmt("{s} of {s}", .{ p.size(s.used), p.size(s.all) }));
            b.stripe(s.used / @max(0.001, s.all));
            b.y += 4;
        }
        if (h.systems.len == 0) b.line("None found", "");
        if (h.drives.len > 1) {
            p.part("All disks");
            for (h.drives) |*x| {
                const big = if (x.size < 999.5) p.app.fmt("{d:.0} GB", .{x.size}) else p.app.fmt("{d:.1} TB", .{x.size / 1000});
                const heat = if (std.math.isNan(x.heat) or p.d == null) "" else p.app.fmt(" · {d:.0} °C", .{x.heat});
                b.line(x.model, switch (x.health.state) {
                    .unknown => p.app.fmt("{s}{s}", .{ big, heat }),
                    .good => p.app.fmt("{s}{s} · Health {s}", .{ big, heat, p.health(x) }),
                    .failing => p.app.fmt("{s}{s} · Failing", .{ big, heat }),
                });
            }
        }
        p.lower("Block device");
        b.line("Device", if (h.device.len > 0) p.app.fmt("/dev/{s}", .{h.device}) else "");
        b.line("Scheduler", h.scheduler);
        b.line("Requests under way", p.count(p.now.in_flight));
        b.line("Read / write operations per second", if (std.math.isNan(p.now.reads.each)) "" else p.app.fmt("{s} / {s}", .{ p.whole(p.now.reads.each), p.whole(p.now.writes.each) }));
    }
    fn health(p: Page, x: *const board.Drive) []const u8 {
        return switch (x.health.state) {
            .unknown => "—",
            .failing => "Failing",
            .good => if (x.health.left) |n| p.app.fmt("{d}%", .{n}) else "Good",
        };
    }

    fn network(p: Page) void {
        const b = p.b;
        const down = p.fact(.down);
        const all = p.total(.net);
        const h = p.still;
        b.specs(&.{
            .{ "Download", p.amount(.net, down) },
            .{ "Upload", if (std.math.isNan(all)) "—" else p.amount(.net, @max(0, all - down)) },
            .{ "Local IP", or_(h.local) },
            .{ "Link speed", if (h.speed == 0) "—" else if (h.speed < 1000) p.app.fmt("{d} Mbit/s", .{h.speed}) else p.app.fmt("{d} Gbit/s", .{@as(f32, @floatFromInt(h.speed)) / 1000}) },
            .{ "Signal", if (h.wireless) (if (p.now.signal != 0) p.app.fmt("{d} dBm", .{p.now.signal}) else "—") else if (h.mtu > 0) "Cable" else "—" },
            .{ "Gateway", or_(h.gateway) },
        });
        p.part("Open connections");
        p.talks();
        b.y += 6;
        p.lower("Interface counters");
        b.line("MTU", if (h.mtu > 0) p.whole(@floatFromInt(h.mtu)) else "");
        b.line("Packets in / out per second", if (std.math.isNan(p.now.packets_in.each)) "" else p.app.fmt("{s} / {s}", .{ p.whole(p.now.packets_in.each), p.whole(p.now.packets_out.each) }));
        b.line("Dropped packets · in / out", p.pair(p.now.dropped));
        b.line("Errors · in / out", p.pair(p.now.errors));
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
