//! The second page: what rings next, the coming day with a line for each alarm in it, and the
//! alarms.

const std = @import("std");
const zui = @import("zui");
const look = @import("look.zig");
const words = @import("words.zig");
const glow = @import("glow.zig");
const sun = @import("sun.zig");
const civil = @import("civil.zig");
const view_mod = @import("view.zig");
const world = @import("world.zig");
const app_mod = @import("app.zig");
const Alarm = @import("alarm.zig").Alarm;

const Body = view_mod.Body;
const Rect = zui.draw.Rect;
const put = look.put;
const style = look.style;

pub fn view(b: *Body) void {
    const ui = b.ui;
    const app = b.app;
    const pal = b.pal;
    const now = app.now();
    ui.request(.{ .at = ui.time() + @as(u64, @intCast(60_000 - @mod(app.wall, 60_000) + 5)) * std.time.ns_per_ms });

    var b1: [96]u8 = undefined;
    var b2: [160]u8 = undefined;
    var b3: [32]u8 = undefined;
    const new = b.button("new", "New alarm", b.right, b.y + 15, .{ .solid = true, .off = app.state().alarms.len == @import("state.zig").max_alarms });
    const try_ = b.button("try", "Try the sound", new.left - 8, b.y + 15, .{});
    if (try_.hit) app.try_asked = true;

    var big: []const u8 = "No alarm is on";
    var small: []const u8 = if (app.state().alarms.len == 0) "Add one with “New alarm”." else "Turn one on, or add a new one.";
    if (app.next()) |n| {
        const there = app.home.local(n.at);
        const today = civil.dayOf(app.home.local(now));
        const day = civil.dayOf(there);
        const m = civil.secondOf(there) / 60;
        // A minute that has begun counts: at 6:59:30 it rings in 1 min.
        big = std.fmt.bufPrint(&b1, "Rings in {s}", .{words.span(@divFloor(n.at - now + 59, 60), &b3)}) catch "";
        const when = if (day == today) "today" else if (day == today + 1) "tomorrow" else civil.day_names[civil.weekday(day)];
        small = std.fmt.bufPrint(&b2, "{s}, {s} at {s}", .{ n.alarm.name.slice(), when, words.clock(m / 60, m % 60, app.twelve(), &b3) }) catch "";
    }
    for (app.state().alarms.all()) |*a| if (a.due(&app.home, now) != null) {
        big = "Ringing now";
        small = a.name.slice();
    };
    b.head(big, small, try_.left);

    b.y += 6;
    const steps = world.steps;
    var pic: glow.Picture = .{ .width = 0, .height = 0, .scale = 1, .light = false, .steps = steps, .top = 44 };
    // The light of whole minutes: it needn't be painted anew each second.
    const start = @divFloor(now, 60) * 60;
    for (0..steps) |i| pic.all[i], pic.one[i] = world.light(sun.height(app.home_at[0], app.home_at[1], start + @as(i64, @intCast(i * 1200 + 600))));
    const high = 206;
    const r = b.picture(&pic, high);
    look.element(ui, "ends");
    _ = put(ui, style(.text, 11.5), "Now", b.x, r.y + high - 10, .left, null, pal.dim);
    _ = put(ui, style(.text, 11.5), "This time tomorrow", b.right, r.y + high - 10, .right, null, pal.dim);
    lines(b, r, &pic, start);

    b.y += 10;
    var act: union(enum) { none, open: u32, done, turn: u32, day: struct { u32, u3 }, delete: u32 } = .none;
    for (app.state().alarms.all(), 0..) |*a, i| {
        const open = if (app.edit) |e| e.id == a.id else false;
        const two = open and b.right - b.x < 590;
        const tall: f32 = if (!open) 64 else if (two) 160 else 122;
        defer b.y += tall;
        if (!b.shows(tall)) continue;
        const mid = b.y + 32;
        b.rule("alarm", a.id, i == 0);
        const ink = if (a.on) pal.ink else pal.dim;
        const t = b.touch("time", a.id, .{ .x = b.x - 8, .y = mid - 20, .w = 128, .h = 40 });
        if (t.over) look.box(ui, .{ .x = b.x - 8, .y = mid - 20, .w = 128, .h = 40 }, .{ .radius = 8, .fill = if (t.held) pal.track.withAlpha(0.55) else pal.fade });
        if (t.hit) act = if (open) .done else .{ .open = a.id };
        _ = view_mod.time(ui, app, a.hour, a.min, 29, b.x, mid, .left, ink, if (a.on) pal.sub else pal.dim);
        var end = b.right - 36 - 16;
        if (!open) {
            const c = b.button("change", "Change", end, mid, .{ .n = a.id });
            if (c.hit) act = .{ .open = a.id };
            end = c.left - 16;
        }
        look.elementN(ui, "what", a.id);
        const x = b.x + 128 + 8;
        _ = put(ui, style(.medium, 13.5), a.name.slice(), x, mid - 9, .left, end - x, ink);
        _ = put(ui, style(.text, 12), about(app, a, now, &b2), x, mid + 9.5, .left, end - x, if (a.on) pal.sub else pal.dim);
        if (b.switch_("switch", a.id, mid, a.on)) act = .{ .turn = a.id };
        if (open) if (editor(b, a, b.y + 74, two)) |did| switch (did) {
            .done => act = .done,
            .delete => act = .{ .delete = a.id },
            .day => |d| act = .{ .day = .{ a.id, d } },
        };
    }
    switch (act) {
        .none => {},
        .open => |id| {
            app.closeEdit();
            app.openEdit(id);
        },
        .done => app.closeEdit(),
        .turn => |id| app.switchAlarm(id),
        .day => |d| app.turnDay(d[0], d[1]),
        .delete => |id| app.deleteAlarm(id),
    }
    if (new.hit) {
        app.closeEdit();
        app.newAlarm();
    }

    b.rule("wake", 0, app.state().alarms.len == 0);
    const mid = b.y + 27;
    const room = b.right - 52 - b.x;
    if (!app.rings_closed) {
        _ = put(ui, style(.medium, 13.5), "Keep this window open", b.x, mid - 9, .left, room, pal.hot);
        _ = put(ui, style(.text, 12), "This PC can’t start alarms by itself, so they only ring while the window is open.", b.x, mid + 9.5, .left, room, pal.sub);
    } else {
        _ = put(ui, style(.medium, 13.5), "Wake the PC for an alarm", b.x, mid - 9, .left, room, pal.ink);
        _ = put(ui, style(.text, 12), if (app.can_wake) "Works when the PC sleeps. It can’t ring when the PC is turned off." else "This PC can’t be woken up. Alarms ring only while it is on.", b.x, mid + 9.5, .left, room, pal.sub);
        if (app.can_wake) if (b.switch_("wake switch", 0, mid, app.state().wake)) app.setWake(!app.state().wake);
    }
    b.y += 54;
}

/// What stands under its name.
fn about(app: *const app_mod.App, a: *const Alarm, now: i64, buf: []u8) []const u8 {
    var b: [16]u8 = undefined;
    const at = struct {
        fn f(ap: *const app_mod.App, t: i64, out: []u8) []const u8 {
            const m = civil.secondOf(ap.home.local(t)) / 60;
            return words.clock(m / 60, m % 60, ap.twelve(), out);
        }
    }.f;
    if (a.on and a.snooze > now) return std.fmt.bufPrint(buf, "Rings again at {s}", .{at(app, a.snooze, &b)}) catch "";
    if (a.missed != 0) {
        const day = civil.dayOf(app.home.local(a.missed));
        const today = civil.dayOf(app.home.local(now));
        const when = if (day == today) "today" else if (day == today - 1) "yesterday" else civil.day_names[civil.weekday(day)];
        return std.fmt.bufPrint(buf, "Missed {s} at {s}", .{ when, at(app, a.missed, &b) }) catch "";
    }
    return words.days(a.days, "Once", buf);
}

/// A line where each alarm rings in the coming day.
fn lines(b: *Body, r: Rect, pic: *const glow.Picture, start: i64) void {
    const ui = b.ui;
    const app = b.app;
    var ends: [2][2]f32 = @splat(.{ -99, -99 });
    var marks: [@import("state.zig").max_alarms]struct { name: @import("alarm.zig").Name, minute: u32, mid: f32, half: f32, top: f32, id: u32 } = undefined;
    var n: usize = 0;
    for (app.state().alarms.all()) |*a| {
        const at = a.next(&app.home, app.now()) orelse continue;
        if (at - start > civil.day_s) continue;
        const x = b.acrossOf(@as(f32, @floatFromInt(at - start)) / civil.day_s);
        look.elementN(ui, "rings", a.id);
        const line = look.onPixel(ui.info.scale, x);
        var buf: [96]u8 = undefined;
        const m = civil.secondOf(app.home.local(at)) / 60;
        const words_ = ringWords(app, a.name.slice(), m, &buf);
        const s = style(.strong, 12);
        const half = @min(look.wide(ui, s, words_), 240) / 2;
        const mid = std.math.clamp(x, b.x + half, b.right - half);
        // Beside the others or not at all; the line stays.
        const row: ?usize = for (&ends, 0..) |*e, i| {
            if (mid - half > e[1] + 10 or mid + half < e[0] - 10) {
                e.* = if (e[1] < 0) .{ mid - half, mid + half } else .{ @min(e[0], mid - half), @max(e[1], mid + half) };
                break i;
            }
        } else null;
        const top = r.y + 12 + 17 * @as(f32, @floatFromInt(row orelse 1));
        look.box(ui, .{ .x = line, .y = top + 9, .w = look.thin(ui) * 1.5, .h = r.y + r.h - pic.base + 6 - top - 9 }, .{ .fill = b.pal.hot });
        if (row == null) continue;
        // No line of another goes through it: it stands on a bit of paper.
        marks[n] = .{ .name = a.name, .minute = m, .mid = mid, .half = half, .top = top, .id = a.id };
        n += 1;
    }
    for (marks[0..n]) |*k| {
        look.elementN(ui, "ring name", k.id);
        look.box(ui, .{ .x = k.mid - k.half - 4, .y = k.top - 8, .w = 2 * k.half + 8, .h = 16 }, .{ .fill = b.pal.bg });
        var buf: [96]u8 = undefined;
        _ = put(ui, style(.strong, 12), ringWords(app, k.name.slice(), k.minute, &buf), k.mid, k.top, .middle, 240, b.pal.ink);
    }
}
fn ringWords(app: *const app_mod.App, name: []const u8, minute: u32, buf: []u8) []const u8 {
    var bt: [16]u8 = undefined;
    return std.fmt.bufPrint(buf, "{s} {s}", .{ name, words.clock(minute / 60, minute % 60, app.twelve(), &bt) }) catch "";
}

const Did = union(enum) { done, delete, day: u3 };

/// The time, the name and the days of the one that is open.
fn editor(b: *Body, a: *const Alarm, top: f32, two: bool) ?Did {
    const ui = b.ui;
    const app = b.app;
    const pal = b.pal;
    const e = &app.edit.?;
    var did: ?Did = null;
    const mid = top + 15;
    // The time in its parts, each to be picked and typed.
    const twelve = app.twelve();
    var buf: [8]u8 = undefined;
    const shown = words.hm(a.hour, a.min, twelve, &buf);
    const colon = std.mem.findScalar(u8, shown, ':').?;
    const box: Rect = .{ .x = b.x, .y = top, .w = if (twelve) 108 else 76, .h = 30 };
    look.element(ui, "edit time");
    look.box(ui, box, .{ .radius = 7, .fill = pal.flat, .border = .{ .width = 1, .color = pal.hair } });
    const s = style(.medium, 13.5);
    _ = put(ui, s, ":", box.x + 35, mid - 0.5, .middle, null, pal.sub);
    const Part = struct { app_mod.Edit.Part, []const u8, f32, f32 };
    for ([_]Part{ .{ .hour, shown[0..colon], 4, 27 }, .{ .min, shown[colon + 1 ..], 39, 28 }, .{ .half, words.half(a.hour, twelve), 71, 33 } }) |p| {
        if (p[1].len == 0) continue;
        const r: Rect = .{ .x = box.x + p[2], .y = top + 4, .w = p[3], .h = 22 };
        const t = b.touch(@tagName(p[0]), a.id, r);
        if (t.hit) {
            // A press on the half that is picked turns it round.
            if (e.part == .half and p[0] == .half) app.stepTime(true);
            e.part = p[0];
            e.typed = null;
        }
        look.element(ui, @tagName(p[0]));
        const on = e.part == p[0];
        if (on or t.over) look.box(ui, r, .{ .radius = 5, .fill = if (on) pal.hot else pal.track.withAlpha(0.6) });
        _ = put(ui, s, p[1], r.x + r.w / 2, mid, .middle, null, if (on) onHot(pal) else pal.ink);
    }

    const delete_w: f32 = 68;
    const done_w: f32 = 60;
    const days_w: f32 = 7 * 28 + 6 * 4;
    const days_x = if (two) b.x else b.right - done_w - 8 - delete_w - 10 - days_w;
    const days_mid = if (two) mid + 38 else mid;
    const name: Rect = .{ .x = box.right() + 8, .y = top, .w = (if (two) b.right else days_x - 10) - box.right() - 8, .h = 30 };
    {
        const t = b.touch("name", a.id, name);
        if (t.hit) {
            const was = e.part == .name;
            e.part = .name;
            if (was) {
                if (ui.pointer) |p| view_mod.place(ui, &app.name, name.x + 10, p.x);
            } else {
                app.name.mark = 0;
                app.name.caret = app.name.words.items.len;
            }
        }
        look.element(ui, "edit name");
        const on = e.part == .name;
        look.box(ui, name, .{ .radius = 7, .fill = pal.flat, .border = .{ .width = 1, .color = if (on) pal.hot else if (t.over) pal.track else pal.hair } });
        view_mod.field(ui, pal, &app.name, name, 10, "Name", on);
    }
    for (0..7) |i| {
        const x = days_x + 32 * @as(f32, @floatFromInt(i));
        const r: Rect = .{ .x = x, .y = days_mid - 14, .w = 28, .h = 28 };
        const t = b.touch("day", i, r);
        if (t.hit) did = .{ .day = @intCast(i) };
        look.elementN(ui, "day", i);
        const on = a.days >> @intCast(i) & 1 != 0;
        look.circle(ui, x + 14, days_mid, 14, if (on) (if (t.over) pal.hot.withAlpha(0.88) else pal.hot) else if (t.over) pal.elev else pal.flat);
        _ = put(ui, style(if (on) .strong else .text, 12), "MTWTFSS"[i..][0..1], x + 14, days_mid, .middle, null, if (on) onHot(pal) else if (t.over) pal.ink else pal.sub);
    }
    const done = b.button("done", "Done", b.right, days_mid, .{ .solid = true, .wide = done_w });
    if (done.hit) did = .done;
    if (b.button("delete", "Delete", done.left - 8, days_mid, .{ .wide = delete_w }).hit) did = .delete;
    return did;
}

fn onHot(pal: *const look.Pal) zui.draw.Color {
    return if (pal.light) .white else .hex(0x15100c);
}
