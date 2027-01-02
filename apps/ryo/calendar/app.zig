//! Calendar: what is on, by week, month and year, with the day that was picked at the right. Reminders with a day stand in it
//! too.

const std = @import("std");
const zui = @import("zui");
const frame = @import("frame");
const agenda = @import("agenda");
const planner = @import("planner");
const days_mod = @import("days.zig");
const week_mod = @import("week.zig");
const Kept = @import("kept.zig").Kept;
const shared = frame.shared;
const civil = shared.civil;
const when = shared.when;
const Frame = frame.Frame;
const Rect = frame.Rect;
const Color = frame.Color;
const Occurrence = agenda.entry.Occurrence;
const Month = planner.month.Month;
const style = frame.style;
const round = frame.look.round;
const day_s = civil.day_s;

pub const name = "Calendar";
pub const size = [2]u32{ 1000, 640 };
pub const rail = 200;
/// The day that was picked, at the right of the month, and how much the month needs beside it.
const side_wide = 232;
const month_least = 420;

pub const App = struct {
    desk: planner.Desk,
    sheet: planner.Sheet,
    lists: planner.Lists = .{ .what = "calendar" },
    kept: Kept,
    /// Goes up when something is shown or hidden.
    shown: u32 = 0,
    /// The day that was picked, and the month it is looked for in.
    day: i32,
    month: Month,
    days: days_mod.Days,
    week: week_mod.Week = .{},
    add: frame.Field = .{},
    adding: bool = false,
    search: frame.Field = .{},
    searching: bool = false,
    found: std.ArrayList(Occurrence) = .empty,
    found_for: u32 = 0,
    found_arena: std.heap.ArenaAllocator,
    scroll: frame.Scroll = .{},
    side: frame.Scroll = .{},
    /// A file that is to be added.
    brought: ?agenda.bring.Brought = null,
    into: []const u8 = "",
    unread: bool = false,

    pub fn init(gpa: std.mem.Allocator, env: zui.os.sys.Environ, now: i64) !App {
        const desk: planner.Desk = try .init(gpa, env);
        const today = civil.dayOf(desk.store.home().local(now));
        return .{ .desk = desk, .sheet = .init(gpa), .kept = .open(gpa, env), .day = today, .month = .of(today), .days = .{ .arena = .init(gpa) }, .found_arena = .init(gpa) };
    }
    pub fn deinit(a: *App) void {
        const gpa = a.desk.gpa;
        if (a.brought) |*b| b.deinit();
        a.sheet.deinit(gpa);
        a.lists.deinit(gpa);
        a.add.deinit(gpa);
        a.search.deinit(gpa);
        a.kept.deinit();
        a.days.arena.deinit();
        a.found_arena.deinit();
        a.desk.deinit();
    }
    pub fn step(a: *App, f: *Frame, w: *frame.Waits) !void {
        return a.desk.step(f, w);
    }
    pub fn show(a: *App, day: i32) void {
        a.day = day;
        a.month = .of(day);
    }
    /// A file to be added, after a question.
    pub fn bring(a: *App, path: []const u8) void {
        const p = zui.os.sys.Path.from(path) catch return;
        a.brought = agenda.bring.read(a.desk.gpa, &a.desk.store, p.z()) catch |e| {
            std.log.warn("can't read \"{s}\": {t}", .{ path, e });
            a.unread = true;
            return;
        };
        if (a.desk.first()) |l| a.into = l.id;
    }
    fn pick(a: *App, f: *Frame, day: i32) void {
        if (day != a.day) {
            a.adding = false;
            a.side.jump(0);
        }
        a.show(day);
        f.ui.refresh();
    }

    // ── the window ───────────────────────────────────────────────────────────────────────────

    fn monday(a: *const App) i32 {
        return a.day - civil.weekday(a.day);
    }

    pub fn view(a: *App, f: *Frame) void {
        f.begin();
        defer f.end();
        if (f.undone()) a.desk.undo(f);
        const today = a.desk.today(f);
        const range: [2]i32 = switch (a.kept.view) {
            .week => .{ a.monday(), a.monday() + 7 },
            .month => .{ a.month.from(), a.month.from() + 7 * a.month.weeks() },
            .year => .{ (Month{ .year = a.month.year, .month = 1 }).first(), (Month{ .year = a.month.year + 1, .month = 1 }).first() },
        };
        a.days.look(&a.desk.store, &a.kept, a.shown, range[0], range[1], today) catch |e| f.ui.fail(e);
        a.left(f, today);
        a.bar(f, today);
        if (a.searching and std.mem.trim(u8, a.search.text(), " ").len > 0) a.results(f, today) else switch (a.kept.view) {
            .week => if (a.week.view(&a.desk, &a.days, f, a.monday(), today)) |did| switch (did) {
                .open => |o| a.sheet.change(&a.desk, f, &o),
                .new => |x| a.sheet.make(&a.desk, f, .event, null, x.start, x.long, a.target()),
                .day => |d| a.pick(f, d),
            },
            .month => a.monthPage(f, today),
            .year => a.yearPage(f, today),
        }
        a.keys(f);
        if (a.lists.view(&a.desk, f)) |_| a.shown +%= 1;
        a.sheet.view(&a.desk, f);
        a.asked(f, today);
    }
    /// Where something new goes: into the first calendar that is shown.
    fn target(a: *const App) ?[]const u8 {
        for (a.desk.store.lists.items) |l| if (!l.fixed and a.kept.shows(l.id)) return l.id;
        return null;
    }
    fn new(a: *App, f: *Frame) void {
        // At the next whole hour, as far as that is still on this day.
        const now = a.desk.now(f);
        const hour: i64 = @min(23, @divFloor(civil.secondOf(now), 3600) + 1);
        a.sheet.make(&a.desk, f, .event, null, @as(i64, a.day) * day_s + hour * 3600, null, a.target());
    }

    fn bar(a: *App, f: *Frame, today: i32) void {
        if (f.barSign("new", .plus, .left, true) or f.shortcut(.n, .{ .ctrl = true })) a.new(f);
        f.element("bar line", 0);
        f.upright(f.left + 5, frame.Frame.bar_mid - 7, 14);
        f.left += 10;
        if (f.barSign("back", .back, .left, true) or f.shortcut(.page_up, .{})) a.go(f, -1, today);
        if (f.barSign("forward", .forward, .left, true) or f.shortcut(.page_down, .{})) a.go(f, 1, today);
        if (f.barSign("search", .search, .right, true) or f.shortcut(.f, .{ .ctrl = true })) {
            if (a.searching) a.endSearch(f) else {
                a.searching = true;
                f.edit(&a.search);
            }
        }
        if (a.searching) {
            const did = f.barField("find", &a.search, "Search the calendar", .search, 240, "");
            if (did.typed) a.scroll.jump(0);
            if (did.typed) f.ui.refresh();
            if (did.escape) a.endSearch(f);
        } else if (f.barChoice("view", &.{ "Week", "Month", "Year" }, @backingInt(a.kept.view))) |i| a.look(f, @fromBackingInt(@as(u2, @intCast(i))));
        // What is shown, and back to today.
        var b: [80]u8 = undefined;
        const words = switch (a.kept.view) {
            .week => weekWords(&b, a.monday()),
            .month => std.fmt.bufPrint(&b, "{s} {d}", .{ a.month.name(), a.month.year }) catch "",
            .year => std.fmt.bufPrint(&b, "{d}", .{a.month.year}) catch "",
        };
        const room = f.right - f.left;
        if (room > 110) f.barTitle(f.fmt("{s}", .{words}), "");
        if (f.right - f.left > f.buttonWidth("Today", null, 11) + 8) {
            if (f.barButtonAt("today", "Today", null, .left, true)) a.pick(f, today);
        }
    }
    fn look(a: *App, f: *Frame, v: @TypeOf(a.kept.view)) void {
        a.kept.view = v;
        a.kept.save();
        f.ui.refresh();
    }
    /// A week, a month or a year on. The day goes with it: to today where that is there, or to the first.
    fn go(a: *App, f: *Frame, by: i32, today: i32) void {
        switch (a.kept.view) {
            .week => a.pick(f, a.day + 7 * by),
            .month, .year => {
                const m = a.month.step(if (a.kept.view == .year) 12 * by else by);
                a.pick(f, if (m.has(today)) today else m.first());
            },
        }
    }
    fn keys(a: *App, f: *Frame) void {
        if (f.editing != null or f.menu_open != 0) return;
        for ([_]zui.input.Key{ .digit_1, .digit_2, .digit_3 }, 0..) |k, i| if (f.shortcut(k, .{ .ctrl = true })) a.look(f, @fromBackingInt(@as(u2, @intCast(i))));
        if (f.shortcut(.t, .{})) a.pick(f, a.desk.today(f));
        // With Tab the arrows belong to what has the keyboard.
        if (f.by_key) return;
        for ([_]zui.input.Key{ .left, .right, .up, .down }, [_]i32{ -1, 1, -7, 7 }) |k, by| if (f.shortcut(k, .{})) a.pick(f, a.day + by);
    }
    fn endSearch(a: *App, f: *Frame) void {
        a.searching = false;
        a.search.set(a.desk.gpa, "", 0);
        f.editing = null;
        a.scroll.jump(0);
        f.ui.refresh();
    }

    // ── at the left ──────────────────────────────────────────────────────────────────────────

    fn left(a: *App, f: *Frame, today: i32) void {
        const small = f.rail.w < rail;
        const r = f.rail;
        var y = r.y + 12;
        if (!small) {
            const line = 25;
            const x = r.x + 10;
            const w = r.w - 20;
            if (planner.month.days(f, "small day", a.month, x, y, w, line, .{ .today = today, .picked = a.day, .span = if (a.kept.view == .week) .{ a.monday(), a.monday() + 7 } else null })) |d| a.pick(f, d);
            y += planner.month.height(line) + 6;
            f.element("left line", 0);
            f.hair(r.x + 18, y, r.w - 36);
            y += 9;
        }
        const all = a.desk.store.lists.items;
        const each = 32;
        const area: Rect = .{ .x = r.x, .y = y, .w = r.w - f.thin(), .h = r.bottom() - y };
        const high = each * @as(f32, @floatFromInt(all.len + 2)) + 17 + 8;
        f.scrollBegin("lists", &f.side_scroll, area, high);
        defer f.scrollEnd("lists", &f.side_scroll, area, high);
        y -= f.side_scroll.offset;
        for (all, 0..) |l, i| {
            const b: Rect = .{ .x = r.x + 8, .y = y, .w = r.w - 17, .h = each - 2 };
            y += each;
            const p = f.press("calendar", i, b);
            const pen: Rect = .{ .x = b.right() - 28, .y = b.y + 2, .w = 26, .h = 26 };
            const q: frame.Press = if (small or l.fixed) .{} else f.pressWith("edit calendar", i, pen, .{ .tab = false });
            a.ticked(f, "calendar", i, b, .{ .hit = false, .over = p.over or q.over, .down = p.down, .ring = p.ring }, a.kept.shows(l.id), planner.toneOf(l), l.name, if (q.over or p.over or p.ring) 30 else 0);
            if (q.over or p.over) f.sign(.edit, pen.x + 13, pen.y + 13, 15, if (q.over) f.pal.ink else f.pal.sub);
            if (q.hit) a.lists.change(&a.desk, f, l) else if (p.hit) {
                a.kept.turn(l.id);
                a.turned(f);
            }
        }
        {
            const b: Rect = .{ .x = r.x + 8, .y = y, .w = r.w - 17, .h = each - 2 };
            y += each;
            const p = f.press("new calendar", 0, b);
            f.element("new calendar", 0);
            f.row(b, false, p);
            f.sign(.plus, if (small) b.x + b.w / 2 else b.x + 18, b.y + b.h / 2, 16, f.pal.sub);
            if (!small) _ = f.put(style(.text, 14), "New calendar", b.x + 38, b.y + b.h / 2, .left, b.w - 42, f.pal.sub);
            if (p.hit) a.lists.make(&a.desk, f);
        }
        f.element("left line", 1);
        f.hair(r.x + 18, y + 8, r.w - 36);
        y += 17;
        const b: Rect = .{ .x = r.x + 8, .y = y, .w = r.w - 17, .h = each - 2 };
        const p = f.press("reminders", 0, b);
        a.ticked(f, "reminders", 0, b, p, a.kept.reminders, .blue, "Reminders", 0);
        if (p.hit) {
            a.kept.reminders = !a.kept.reminders;
            a.kept.save();
            a.turned(f);
        }
    }
    fn turned(a: *App, f: *Frame) void {
        a.shown +%= 1;
        f.ui.refresh();
    }
    fn ticked(_: *App, f: *Frame, id: []const u8, n: u64, b: Rect, p: frame.Press, on: bool, tone: frame.Tone, words: []const u8, less: f32) void {
        const small = b.w < 60;
        const mid = b.y + b.h / 2;
        f.element(id, n);
        f.row(b, false, p);
        f.tick(if (small) b.x + b.w / 2 else b.x + 18, mid, on, tone.on(&f.pal));
        if (!small) _ = f.put(style(.text, 14), words, b.x + 38, mid, .left, b.w - 46 - less, if (on) f.pal.txt else f.pal.dim);
    }

    // ── the month ────────────────────────────────────────────────────────────────────────────

    fn monthPage(a: *App, f: *Frame, today: i32) void {
        const all = f.page;
        const side = all.w >= month_least + side_wide;
        const r: Rect = .{ .x = all.x, .y = all.y, .w = if (side) all.w - side_wide else all.w, .h = all.h };
        const pal = &f.pal;
        const head = 26;
        const weeks = a.month.weeks();
        const cw = r.w / 7;
        const ch = (r.h - head) / @as(f32, @floatFromInt(weeks));
        f.element("weekdays", 0);
        for (0..7) |i| _ = f.put(style(.text, 12), civil.day_names[i][0..3], r.x + cw * @as(f32, @floatFromInt(i)) + 10, r.y + 13, .left, cw - 12, pal.sub);
        const chip = 22;
        const top = 30;
        const fit: usize = @intFromFloat(@max(0, @floor((ch - top - 2) / chip)));
        const mem = f.arena.allocator();
        var day = a.month.from();
        for (0..@intCast(weeks)) |line| {
            const y = r.y + head + ch * @as(f32, @floatFromInt(line));
            f.element("week line", line);
            f.hair(r.x, y, r.w);
            for (0..7) |i| {
                defer day += 1;
                const n: u64 = @intCast(day);
                const c: Rect = .{ .x = r.x + cw * @as(f32, @floatFromInt(i)), .y = y, .w = cw, .h = ch };
                const p = f.pressWith("day", n, c, .{ .tab = false });
                if (p.hit) a.pick(f, day);
                f.element("day", n);
                if (i > 0) f.upright(c.x, c.y, c.h);
                const number = f.fmt("{d}", .{civil.fromDays(day).day});
                if (day == today) {
                    f.circle(c.x + 20, c.y + 17, 12, pal.hot);
                    _ = f.put(style(.strong, 13), number, c.x + 20, c.y + 17, .middle, null, pal.hot_ink);
                } else _ = f.put(style(.text, 13), number, c.x + 10, c.y + 17, .left, null, if (a.month.has(day)) pal.txt else pal.dim.withAlpha(0.7));
                const here = a.days.on(day, mem);
                const shown_ = if (here.len > fit) fit -| 1 else here.len;
                for (here[0..shown_], 0..) |o, k| {
                    const b: Rect = .{ .x = c.x + 5, .y = c.y + top + chip * @as(f32, @floatFromInt(k)), .w = c.w - 10, .h = chip - 2 };
                    const q = f.pressWith("item", n * 64 + k, b, .{ .tab = false });
                    chipOf(f, "item", n * 64 + k, o, b, q);
                    if (q.hit) {
                        a.pick(f, day);
                        a.sheet.change(&a.desk, f, o);
                    }
                }
                if (here.len > shown_) {
                    f.element("more", n);
                    _ = f.put(style(.text, 12), f.fmt("{d} more", .{here.len - shown_}), c.x + 10, c.y + top + chip * @as(f32, @floatFromInt(shown_)) + 9, .left, c.w - 14, pal.sub);
                }
            }
        }
        // Over the lines of its neighbours.
        if (a.day >= a.days.from and a.day < a.days.to) {
            const at = a.day - a.days.from;
            const x = f.snap(r.x + cw * @as(f32, @floatFromInt(@mod(at, 7))));
            const y = f.snap(r.y + head + ch * @as(f32, @floatFromInt(@divFloor(at, 7))));
            f.element("picked", 0);
            f.box(.{ .x = x - f.thin(), .y = y, .w = f.snap(cw) + f.thin(), .h = f.snap(ch) }, .{ .radius = 2, .fill = pal.hot.withAlpha(0), .border = .{ .width = 1.5, .color = pal.hot } });
        }
        if (side) a.dayPage(f, .{ .x = r.right(), .y = all.y, .w = side_wide, .h = all.h });
    }
    fn dayPage(a: *App, f: *Frame, r: Rect) void {
        const pal = &f.pal;
        f.element("day page", 0);
        f.upright(r.x, r.y, r.h);
        const mem = f.arena.allocator();
        const here = a.days.on(a.day, mem);
        const top = 62;
        var b: [60]u8 = undefined;
        _ = f.put(style(.strong, 15), civil.day_names[civil.weekday(a.day)], r.x + 18, r.y + 25, .left, r.w - 30, pal.ink);
        _ = f.put(style(.text, 13), when.date(a.day, a.desk.today(f), &b), r.x + 18, r.y + 45, .left, r.w - 30, pal.sub);
        const area: Rect = .{ .x = r.x, .y = r.y + top, .w = r.w, .h = r.h - top };
        const each = planner.row.high + 2;
        const high = each * @as(f32, @floatFromInt(here.len)) + 44 + (if (a.adding) @as(f32, 24) else 0) + 10;
        f.scrollBegin("day page", &a.side, area, high);
        defer f.scrollEnd("day page", &a.side, area, high);
        var y = area.y - a.side.offset;
        for (here, 0..) |o, i| {
            const did = planner.row.draw(f, &a.desk, i, o, .{ .x = r.x + 7, .y = y, .w = r.w - 14, .h = planner.row.high }, .{ .signs = false, .from = a.day });
            if (did.done) a.desk.done(f, o, !o.done()) else if (did.open) a.sheet.change(&a.desk, f, o);
            y += each;
        }
        const line: Rect = .{ .x = r.x + 7, .y = y + 4, .w = r.w - 14, .h = 34 };
        if (!a.adding) {
            const p = f.press("add something", 0, line);
            if (p.hit) {
                a.adding = true;
                a.add.set(a.desk.gpa, "", 0);
                f.edit(&a.add);
            } else {
                f.element("add something", 0);
                f.row(line, false, p);
                f.sign(.plus, line.x + 21, line.y + 17, 16, pal.sub);
                _ = f.put(style(.text, 14), "Add something", line.x + 42, line.y + 17, .left, line.w - 46, pal.sub);
                return;
            }
        }
        // "Lunch with Mia at 12:30": on this day, unless another is said.
        const did = f.fieldIn("add", &a.add, "Lunch at 12:30", .plus, line, "");
        const now = a.desk.now(f);
        var said = agenda.say.parse(a.add.text(), now);
        const any = std.mem.trim(u8, a.add.text(), " ").len > 0;
        const own = saysDay(a.add.text(), now);
        if (!own) said.day = a.day;
        if (any) _ = f.put(style(.text, 12), understood(f, &said, a.desk.twelve, own, now), line.right() - 4, line.bottom() + 13, .right, line.w - 8, pal.sub);
        if (did.enter and any and said.title().len > 0) a.quick(f, &said);
        if (did.escape or (f.editing != &a.add and !any)) {
            a.adding = false;
            if (did.escape) f.editing = null;
            f.ui.refresh();
        }
    }
    /// A day was named, and not only an hour: of that alone it would be today or tomorrow.
    fn saysDay(words: []const u8, now: i64) bool {
        // Said in the first minute of a day every hour is still to come, and in its last none: only a day that was named stays.
        const early = agenda.say.parse(words, @divFloor(now, day_s) * day_s);
        const late = agenda.say.parse(words, (@divFloor(now, day_s) + 1) * day_s - 1);
        return early.day != null and early.day == late.day;
    }
    fn understood(f: *Frame, said: *const agenda.say.Said, twelve: bool, own: bool, now: i64) []const u8 {
        var b: [200]u8 = undefined;
        var c: [60]u8 = undefined;
        var w: std.Io.Writer = .fixed(&b);
        const start = said.start().?;
        if (own) w.print("{s}, ", .{when.day(civil.dayOf(start), civil.dayOf(now), &c)}) catch {};
        w.writeAll(if (said.time) |x| when.clock(x, twelve, &c) else if (own) "all day" else "All day") catch {};
        if (said.long) |x| w.print(" to {s}", .{when.clock(civil.secondOf(start + x), twelve, &c)}) catch {};
        if (said.rule) |*r| {
            w.writeAll(", ") catch {};
            agenda.words.rule(&w, r, start) catch {};
        }
        return f.fmt("{s}", .{w.buffered()});
    }
    fn quick(a: *App, f: *Frame, said: *const agenda.say.Said) void {
        const s = &a.desk.store;
        const l = s.list(a.target() orelse "") orelse return f.say("There is no calendar that can be written to.");
        const start = said.start().?;
        const d: agenda.edit.Draft = .{
            .kind = .event,
            .title = said.title(),
            .when = .{ .at = if (said.time == null) .{ .start = start, .end = start + day_s, .whole = true } else .{ .start = start, .end = start + (said.long orelse planner.usual_long), .whole = false } },
            .rule = if (said.rule) |r| .{ .rule = r } else null,
            .bell = if (said.time == null) .none else .{ .from = planner.usual_bell },
        };
        s.begin();
        if (!a.desk.did(f, if (agenda.edit.make(s, l, &d, f.clock)) |_| {} else |e| e)) return;
        a.add.set(a.desk.gpa, "", 0);
        a.adding = false;
        f.editing = null;
        const day = civil.dayOf(start);
        if (day != a.day) a.pick(f, day);
    }

    // ── the year ─────────────────────────────────────────────────────────────────────────────

    fn yearPage(a: *App, f: *Frame, today: i32) void {
        const r = f.page;
        const gap = 26;
        const least = 7 * 24;
        const columns = std.math.clamp(@floor((r.w - gap) / (least + gap)), 1, 4);
        const w = @min(7 * 34, (r.w - gap) / columns - gap);
        const line = 24;
        const each = 28 + planner.month.height(line) + 14;
        const lines = @ceil(12 / columns);
        const high = lines * each + 2 * 14;
        f.scrollBegin("year", &a.scroll, r, high);
        defer f.scrollEnd("year", &a.scroll, r, high);
        const from = r.x + (r.w - columns * (w + gap) + gap) / 2;
        const dots = a.busy(f);
        for (0..12) |i| {
            const k: f32 = @floatFromInt(i);
            const x = from + @mod(k, columns) * (w + gap);
            const y = r.y + 14 + @floor(k / columns) * each - a.scroll.offset;
            if (y > r.bottom() or y + each < r.y) continue;
            const m: Month = .{ .year = a.month.year, .month = @intCast(i + 1) };
            const head: Rect = .{ .x = x, .y = y, .w = w, .h = 26 };
            const p = f.press("month of year", i, head);
            f.element("month of year", i);
            _ = f.put(style(.strong, 14), m.name(), x + w / 14 - 4, y + 13, .left, w, if (p.over or p.ring) f.pal.hot else f.pal.ink);
            if (p.ring) f.ring(head, round.button);
            var got: ?i32 = if (p.hit) (if (m.has(today)) today else m.first()) else null;
            if (planner.month.days(f, f.fmt("day of {d}", .{i + 1}), m, x, y + 28, w, line, .{ .today = today, .busy = dots, .busy_from = a.days.from, .only = true })) |d| got = d;
            if (got) |d| {
                a.look(f, .month);
                a.pick(f, d);
            }
        }
    }
    fn busy(a: *App, f: *Frame) []const bool {
        const out = f.arena.allocator().alloc(bool, @intCast(a.days.to - a.days.from)) catch return &.{};
        @memset(out, false);
        for (a.days.all) |*o| {
            const first = @max(a.days.from, civil.dayOf(o.start));
            const last = @min(a.days.to - 1, days_mod.lastOf(o));
            var d = first;
            while (d <= last) : (d += 1) out[@intCast(d - a.days.from)] = true;
        }
        return out;
    }

    // ── what was searched for ────────────────────────────────────────────────────────────────

    /// Every one that fits, once: the next time it comes, or the last one of what is over.
    fn find(a: *App, today: i32) !void {
        const key = a.search.changes *% 31 +% a.desk.store.version;
        if (a.found_for == key) return;
        a.found_for = key;
        _ = a.found_arena.reset(.retain_capacity);
        a.found = .empty;
        const mem = a.found_arena.allocator();
        const q: zui.find.Question = .init(a.search.text());
        const s = &a.desk.store;
        const now = @as(i64, today) * day_s;
        var it = s.all();
        while (it.next()) |e| {
            if (!q.fits(&.{ e.title, e.place, e.notes })) continue;
            var times: std.ArrayList(Occurrence) = .empty;
            const years = 800 * day_s;
            if (!e.repeats()) {
                if (e.at == null or e.off) continue;
                try times.append(mem, agenda.entry.ofRow(e, e, s.home()));
            } else {
                try agenda.entry.between(mem, e, s.home(), now, now + years, &times);
                if (times.items.len == 0) try agenda.entry.between(mem, e, s.home(), now - 10 * years, now, &times);
                std.mem.sort(Occurrence, times.items, {}, Occurrence.before);
            }
            if (times.items.len == 0) continue;
            const o = if (times.items[0].end >= now or times.items.len == 1) times.items[0] else times.items[times.items.len - 1];
            try a.found.append(mem, o);
        }
        // What is to come, the next first; below it what is over, the last first.
        std.mem.sort(Occurrence, a.found.items, now, struct {
            fn before(at: i64, x: Occurrence, y: Occurrence) bool {
                const p = x.end >= at;
                const o = y.end >= at;
                if (p != o) return p;
                return if (p) Occurrence.before({}, x, y) else Occurrence.before({}, y, x);
            }
        }.before);
    }
    fn results(a: *App, f: *Frame, today: i32) void {
        a.find(today) catch |e| return f.ui.fail(e);
        const r = f.page;
        if (a.found.items.len == 0) return f.nothing(r, "Nothing found", "No entry has these words in it.");
        const each = planner.row.high + 2;
        const inset = 20;
        const high = each * @as(f32, @floatFromInt(a.found.items.len)) + 24;
        f.scrollBegin("found", &a.scroll, r, high);
        defer f.scrollEnd("found", &a.scroll, r, high);
        for (a.found.items, 0..) |*o, i| {
            const y = r.y + 12 + each * @as(f32, @floatFromInt(i)) - a.scroll.offset;
            if (y > r.bottom() + r.h or y + each < r.y - r.h) continue;
            const did = planner.row.draw(f, &a.desk, i, o, .{ .x = r.x + inset, .y = y, .w = r.w - 2 * inset, .h = planner.row.high }, .{ .signs = false, .dated = true });
            if (did.done) a.desk.done(f, o, !o.done()) else if (did.open) {
                a.pick(f, civil.dayOf(o.start));
                a.sheet.change(&a.desk, f, o);
            }
        }
    }

    // ── a file that was opened ───────────────────────────────────────────────────────────────

    fn asked(a: *App, f: *Frame, today: i32) void {
        if (a.unread) {
            if (f.question(.{ .title = "This isn’t a calendar file", .words = "Nothing in it could be read.", .yes = "Close", .no = "" }).said != .nothing) a.unread = false;
            return;
        }
        const b = &(a.brought orelse return);
        const s = &a.desk.store;
        const n = b.entries.len;
        const l = s.list(a.into);
        var c: [60]u8 = undefined;
        const first = if (n > 0) agenda.entry.ofRow(b.entries[0], b.entries[0], s.home()) else null;
        const q = f.question(.{
            .title = if (n == 1) f.fmt("Add “{s}”?", .{b.entries[0].title}) else if (n == 0) "There is nothing in this file" else f.fmt("Add {d} entries?", .{n}),
            .words = if (n == 1 and b.entries[0].at != null) f.fmt("{s}{s}{s}", .{ if (first.?.whole()) when.day(civil.dayOf(first.?.start), today, &c) else when.moment(first.?.start, a.desk.now(f), a.desk.twelve, &c), if (b.entries[0].place.len > 0) ", " else "", b.entries[0].place }) else "",
            .yes = if (n == 0) "Close" else "Add",
            .no = if (n == 0) "" else "Cancel",
            .more = if (n == 0) 0 else 32,
            .can = n == 0 or l != null,
        });
        if (n > 0) {
            const r: Rect = .{ .x = q.x, .y = q.y, .w = q.w, .h = 32 };
            if (f.pickIn("into", if (l) |x| x.name else "", if (l) |x| planner.toneOf(x) else null, r, true)) f.openMenu("pick into", r.x, r.bottom() + 4);
            const all = s.lists.items;
            if (f.menuIsOpen("pick into")) if (f.arena.allocator().alloc(Frame.Line, all.len)) |lines| {
                for (all, lines) |x, *to| to.* = .{ .words = x.name, .tone = planner.toneOf(x), .on = x == l, .can = !x.fixed };
                if (f.menu("pick into", lines)) |i| a.into = all[i].id;
            } else |_| {};
        }
        if (q.said == .nothing) return;
        if (q.said == .yes and n > 0) {
            s.begin();
            if (a.desk.did(f, agenda.bring.take(s, l.?, b))) {
                if (b.entries[0].at != null) a.pick(f, civil.dayOf(first.?.start));
                f.sayWith(if (n == 1) "Added" else f.fmt("{d} entries added", .{n}), "Undo");
            }
        }
        b.deinit();
        a.brought = null;
    }
};

/// "4 to 10 January", "28 December to 3 January".
fn weekWords(b: []u8, monday: i32) []const u8 {
    const p = civil.fromDays(monday);
    const q = civil.fromDays(monday + 6);
    const m = civil.month_names;
    return (if (p.month == q.month) std.fmt.bufPrint(b, "{d} to {d} {s} {d}", .{ p.day, q.day, m[q.month - 1], q.year }) else std.fmt.bufPrint(b, "{d} {s} to {d} {s} {d}", .{ p.day, m[p.month - 1], q.day, m[q.month - 1], q.year })) catch "";
}

/// Its colour behind letters.
pub fn groundOf(f: *const Frame, tone: Color) Color {
    return f.pal.bg.mix(tone, if (f.pal.light) 0.2 else 0.27);
}
/// One entry on one line: its colour as the ground when it lasts the day, as a line before it when it has an hour.
pub fn chipOf(f: *Frame, id: []const u8, n: u64, o: *const Occurrence, b: Rect, p: frame.Press) void {
    const pal = &f.pal;
    const tone = planner.toneOf(o.row.file.?.list).on(pal);
    const mid = b.y + b.h / 2;
    f.element(id, n);
    const todo = o.entry.kind == .todo;
    const full = !todo and days_mod.upper(o);
    if (full) f.box(b, .{ .radius = round.small, .exponent = round.curve, .fill = groundOf(f, tone) });
    if (p.over) f.box(b, .{ .radius = round.small, .exponent = round.curve, .fill = if (p.down) pal.button else pal.over });
    var x = b.x + 7;
    if (todo) {
        if (o.done()) f.circle(x + 4.5, mid, 4.5, tone) else f.hoop(x + 4.5, mid, 4.5, 1.5, tone);
        x += 14;
    } else if (!full) {
        f.box(.{ .x = f.snap(b.x + 6), .y = mid - 6, .w = 3, .h = 12 }, .{ .radius = 1.5, .fill = tone });
        x += 7;
    }
    const gone = o.done();
    const words = if (o.entry.title.len > 0) o.entry.title else "No title";
    const w = f.put(style(.text, 12.5), words, x, mid, .left, b.right() - x - 4, if (gone) pal.dim else pal.ink);
    if (gone) f.box(.{ .x = x, .y = f.snap(mid), .w = w, .h = f.thin() }, .{ .fill = pal.dim });
}
