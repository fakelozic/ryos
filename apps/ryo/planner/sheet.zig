//! Where one entry is changed, or a new one made: what it is called, when it is, how often it comes, and where it belongs.

const std = @import("std");
const frame = @import("frame");
const agenda = @import("agenda");
const desk_mod = @import("desk.zig");
const month_mod = @import("month.zig");
const shared = frame.shared;
const civil = shared.civil;
const when = shared.when;
const Frame = frame.Frame;
const Rect = frame.Rect;
const Desk = desk_mod.Desk;
const style = frame.style;
const edit = agenda.edit;
const Rule = agenda.repeat.Rule;
const Month = month_mod.Month;
const day_s = civil.day_s;

/// A new entry of the calendar lasts this long, and is told of so long before.
pub const usual_long = 3600;
pub const usual_bell = -15 * 60;

const Bell = struct { words: []const u8, from: ?i64 };
const timed_bells = [_]Bell{
    .{ .words = "None", .from = null },
    .{ .words = "When it begins", .from = 0 },
    .{ .words = "5 minutes before", .from = -5 * 60 },
    .{ .words = "15 minutes before", .from = -15 * 60 },
    .{ .words = "30 minutes before", .from = -30 * 60 },
    .{ .words = "1 hour before", .from = -3600 },
    .{ .words = "1 day before", .from = -day_s },
};
const whole_bells = [_]Bell{
    .{ .words = "None", .from = null },
    .{ .words = "On the day, at nine", .from = agenda.due.bell_whole },
    .{ .words = "The day before, at nine", .from = agenda.due.bell_whole - day_s },
};

/// What the fields say about when it is.
const Said = union(enum) { never, at: agenda.entry.When, bad: []const u8 };

pub const Sheet = struct {
    state: enum { closed, open, which_change, which_delete } = .closed,
    arena: std.heap.ArenaAllocator,
    kind: agenda.entry.Kind = .todo,
    /// Empty: a new one.
    uid: []const u8 = "",
    at: i64 = 0,
    row: bool = false,
    fresh: bool = false,

    title: frame.Field = .{},
    from: frame.Field = .{},
    to: frame.Field = .{},
    place: frame.Field = .{},
    notes: frame.Field = .{},
    /// Notes of several lines are only shown: the field has one.
    long_notes: bool = false,
    day: ?i32 = null,
    last: i32 = 0,
    rule: ?Rule = null,
    bell: ?i64 = null,
    list: []const u8 = "",
    /// What month its day is chosen in.
    month: Month = .{ .year = 2027, .month = 1 },

    /// As it was, to know what was changed.
    was: struct { title: []const u8 = "", place: []const u8 = "", notes: []const u8 = "", when: Said = .never, rule: ?Rule = null, bell: ?i64 = null } = .{},
    /// It comes again in a way nobody here understands.
    strange: bool = false,

    pub fn init(gpa: std.mem.Allocator) Sheet {
        return .{ .arena = .init(gpa) };
    }
    pub fn deinit(s: *Sheet, gpa: std.mem.Allocator) void {
        for ([_]*frame.Field{ &s.title, &s.from, &s.to, &s.place, &s.notes }) |x| x.deinit(gpa);
        s.arena.deinit();
    }
    pub fn isOpen(s: *const Sheet) bool {
        return s.state != .closed;
    }

    fn begin(s: *Sheet, f: *Frame, kind: agenda.entry.Kind) void {
        _ = s.arena.reset(.retain_capacity);
        s.state = .open;
        s.fresh = true;
        s.kind = kind;
        s.uid = "";
        s.at = 0;
        s.row = false;
        s.strange = false;
        s.long_notes = false;
        s.was = .{};
        f.ui.refresh();
    }
    /// A new one. `start`: as the clock here shows it, null for the whole of `day`; `long` in seconds.
    pub fn make(s: *Sheet, d: *const Desk, f: *Frame, kind: agenda.entry.Kind, day: ?i32, start: ?i64, long: ?i64, list: ?[]const u8) void {
        s.begin(f, kind);
        s.list = s.keep(list orelse if (d.first()) |l| l.id else "");
        s.fill(d, "", "", "", if (start) |x| .{ .at = .{ .start = x, .end = x + (long orelse @as(i64, if (kind == .event) usual_long else 0)), .whole = false } } else if (day) |x| .{ .at = .{ .start = at(x), .end = at(x + 1), .whole = true } } else .never);
        s.rule = null;
        s.bell = if (kind == .event and start != null) usual_bell else null;
    }
    /// One that is there: of a row the one it was opened from.
    pub fn change(s: *Sheet, d: *const Desk, f: *Frame, o: *const agenda.entry.Occurrence) void {
        const e = o.entry;
        s.begin(f, e.kind);
        s.uid = s.keep(o.row.uid);
        s.at = o.at;
        s.row = o.row.repeats();
        s.strange = o.row.strange or o.row.also.len > 0;
        s.list = s.keep(desk_mod.listOf(o.row).id);
        s.fill(d, e.title, e.place, e.notes, if (e.at == null) .never else .{ .at = .{ .start = o.start, .end = o.end, .whole = o.whole() } });
        s.rule = o.row.rule;
        s.bell = for (e.bells) |b| {
            if (b == .from) break b.from;
        } else null;
        s.was = .{ .title = s.keep(e.title), .place = s.keep(e.place), .notes = s.keep(e.notes), .when = s.said(), .rule = s.rule, .bell = s.bell };
    }
    fn keep(s: *Sheet, words: []const u8) []const u8 {
        return s.arena.allocator().dupe(u8, words) catch "";
    }
    fn fill(s: *Sheet, d: *const Desk, title: []const u8, place: []const u8, notes: []const u8, w: Said) void {
        const gpa = d.gpa;
        write(gpa, &s.title, title);
        write(gpa, &s.place, place);
        s.long_notes = std.mem.findScalar(u8, notes, '\n') != null or notes.len > frame.Field.most;
        write(gpa, &s.notes, if (s.long_notes) "" else notes);
        s.day = null;
        s.from.set(gpa, "", 0);
        s.to.set(gpa, "", 0);
        if (w != .at) return;
        s.day = civil.dayOf(w.at.start);
        s.last = civil.dayOf(if (w.at.whole) @max(w.at.start, w.at.end - 1) else w.at.end);
        if (w.at.whole) return;
        s.clock(d, &s.from, w.at.start);
        if (s.kind == .event) s.clock(d, &s.to, w.at.end);
    }
    fn clock(_: *Sheet, d: *const Desk, x: *frame.Field, moment: i64) void {
        var b: [20]u8 = undefined;
        const words = when.clock(civil.secondOf(moment), d.twelve, &b);
        write(d.gpa, x, words);
    }

    /// What the fields say now.
    fn said(s: *const Sheet) Said {
        const day = s.day orelse return .never;
        const from = timeOf(s.from.text()) catch return .{ .bad = "That is no time" };
        if (s.kind == .todo) return .{ .at = if (from) |x| .{ .start = at(day) + x, .end = at(day) + x, .whole = false } else .{ .start = at(day), .end = at(day + 1), .whole = true } };
        const to = timeOf(s.to.text()) catch return .{ .bad = "That is no time" };
        if (from == null and to == null) return if (s.last < day) .{ .bad = "It ends before it begins" } else .{ .at = .{ .start = at(day), .end = at(s.last + 1), .whole = true } };
        const start = at(day) + (from orelse return .{ .bad = "When does it begin?" });
        const end = if (to) |x| at(s.last) + x else @max(start, at(s.last));
        return if (end < start) .{ .bad = "It ends before it begins" } else .{ .at = .{ .start = start, .end = end, .whole = false } };
    }
    /// It begins at another time or on another day: it ends so much later or earlier too.
    fn carry(s: *Sheet, d: *const Desk, before: Said) void {
        if (s.kind != .event or before != .at) return;
        const day = s.day orelse return;
        if (before.at.whole) {
            s.last = day + civil.dayOf(before.at.end - before.at.start) - 1;
            return;
        }
        const from = (timeOf(s.from.text()) catch return) orelse return;
        const end = at(day) + from + before.at.end - before.at.start;
        s.last = civil.dayOf(end);
        s.clock(d, &s.to, end);
    }

    // ── the sheet ────────────────────────────────────────────────────────────────────────────

    const wide = 440;
    const pad = 22;
    const label = 92;
    const step = 38;
    const control = 30;

    /// Draws it if it is open. Last, for it lies over everything.
    pub fn view(s: *Sheet, d: *Desk, f: *Frame) void {
        switch (s.state) {
            .closed => {},
            .open => s.fields(d, f),
            .which_change => s.which(d, f, false),
            .which_delete => s.which(d, f, true),
        }
    }

    fn fields(s: *Sheet, d: *Desk, f: *Frame) void {
        const event = s.kind == .event;
        const list = d.store.list(s.list);
        const fixed = list != null and list.?.fixed;
        const lines: f32 = if (event) 7 else 4;
        const notes_high: f32 = if (s.long_notes) 20 * @min(4, f.linesOf(style(.text, 13), s.was.notes, wide - 2 * pad - label)) + 8 - step else 0;
        var away = false;
        const r = f.dialog(wide, pad + 34 + 12 + lines * step + notes_high + 14 + 32 + pad, &away);
        const now = s.said();
        const x = r.x + pad;
        const cx = x + label;
        const cw = wide - 2 * pad - label;
        if (s.fresh) {
            f.edit(&s.title);
            s.fresh = false;
        }
        var enter = f.fieldIn("title", &s.title, if (event) "What is it?" else "What is to be done?", null, .{ .x = x, .y = r.y + pad, .w = wide - 2 * pad, .h = 34 }, "").enter;
        var y = r.y + pad + 34 + 12;
        const today = d.today(f);

        const clock_wide = 96;
        // When it begins.
        s.name(f, if (event) "Begins" else "When", y);
        const begins: Rect = .{ .x = cx, .y = y, .w = cw - if (s.day != null) @as(f32, clock_wide + 8) else 0, .h = control };
        if (f.pickIn("day", if (s.day) |x_| dayWords(f, x_, today) else "No day", null, begins, !fixed)) s.choose(f, "pick day", begins, s.day orelse today);
        if (s.day != null) {
            const before = now;
            const did = f.fieldIn("from", &s.from, if (event) "All day" else "All day", null, .{ .x = begins.right() + 8, .y = y, .w = clock_wide, .h = control }, "");
            if (did.typed) s.carry(d, if (before == .at) before else s.was.when);
            enter = enter or did.enter;
        }
        y += step;
        const ends: Rect = .{ .x = cx, .y = y, .w = cw - clock_wide - 8, .h = control };
        if (event) {
            s.name(f, "Ends", y);
            if (f.pickIn("last", dayWords(f, s.last, today), null, ends, !fixed)) s.choose(f, "pick last", ends, s.last);
            enter = f.fieldIn("to", &s.to, "All day", null, .{ .x = ends.right() + 8, .y = y, .w = clock_wide, .h = control }, "").enter or enter;
            y += step;
        }

        s.name(f, "Repeats", y);
        const repeats: Rect = .{ .x = cx, .y = y, .w = cw, .h = control };
        var b: [160]u8 = undefined;
        if (f.pickIn("repeats", if (s.day == null) "Needs a day" else if (s.rule) |*q| ruleWords(&b, q, at(s.day.?)) else if (s.strange) "In a way of its own" else "Never", null, repeats, !fixed and s.day != null)) f.openMenu("pick repeat", repeats.x, repeats.bottom() + 4);
        y += step;

        const message: Rect = .{ .x = cx, .y = y, .w = cw, .h = control };
        const whole = now == .at and now.at.whole;
        const bells: []const Bell = if (whole) &whole_bells else &timed_bells;
        if (event) {
            s.name(f, "Message", y);
            if (f.pickIn("message", bellWords(f, bells, s.bell), null, message, !fixed)) f.openMenu("pick message", message.x, message.bottom() + 4);
            y += step;
        }
        s.name(f, if (event) "Calendar" else "List", y);
        const where: Rect = .{ .x = cx, .y = y, .w = cw, .h = control };
        if (f.pickIn("list", if (list) |l| l.name else "", if (list) |l| desk_mod.toneOf(l) else null, where, !fixed)) f.openMenu("pick list", where.x, where.bottom() + 4);
        y += step;
        if (event) {
            s.name(f, "Place", y);
            enter = f.fieldIn("place", &s.place, "", null, .{ .x = cx, .y = y, .w = cw, .h = control }, "").enter or enter;
            y += step;
        }
        s.name(f, "Notes", y);
        if (s.long_notes) {
            _ = f.wrapped(style(.text, 13), s.was.notes, cx, y + 15, cw, 20, 4, f.pal.txt);
            y += notes_high;
        } else enter = f.fieldIn("notes", &s.notes, "", null, .{ .x = cx, .y = y, .w = cw, .h = control }, "").enter or enter;

        // The buttons, and why it can't be saved.
        const by = r.bottom() - pad - 32;
        var right = r.right() - pad;
        const can = now != .bad and !fixed and std.mem.trim(u8, s.title.text(), " ").len > 0;
        var hit = false;
        right = s.button(f, "save", if (s.uid.len == 0) "Add" else "Save", right, by, .{ .how = .main, .can = can }, &hit);
        right = s.button(f, "cancel", "Cancel", right - 8, by, .{}, &away);
        if (s.uid.len > 0 and !fixed) {
            var gone = false;
            const w = f.buttonWidth("Delete", .trash, 10);
            gone = f.buttonIn("delete", 0, "Delete", .trash, .{ .x = x - 4, .y = by, .w = w, .h = 32 }, .{ .how = .bare });
            if (gone) return s.delete(d, f);
        }
        const why = if (now == .bad) now.bad else if (fixed) "This can only be read." else "";
        if (why.len > 0) _ = f.put(style(.text, 12.5), why, right - 12, by + 16, .right, right - 12 - x - (if (s.uid.len > 0 and !fixed) @as(f32, 96) else 0), if (now == .bad) f.pal.warn else f.pal.sub);
        if (can and f.menu_open == 0 and (enter or f.keyHere(.enter))) hit = true;
        if (hit) s.save(d, f) else if (away) s.close(f);

        // What opens over it.
        if (s.days(f, "pick day", today, s.day, !event)) |p| {
            const before = now;
            s.day = p.day;
            if (p.day == null) s.rule = null else if (before == .at) s.carry(d, before) else s.last = p.day.?;
        }
        if (event) if (s.days(f, "pick last", today, s.last, false)) |p| {
            s.last = p.day.?;
        };
        s.repeatMenu(f);
        if (event) s.bellMenu(f, bells);
        s.listMenu(d, f);
        // A message a quarter of an hour before midnight isn't what somebody means who takes the hours away.
        if (event and now == .at) {
            const after = s.said();
            if (after == .at and after.at.whole != now.at.whole) s.bell = if (after.at.whole) null else usual_bell;
        }
    }
    fn close(s: *Sheet, f: *Frame) void {
        s.state = .closed;
        f.ui.refresh();
    }
    fn name(_: *const Sheet, f: *Frame, words: []const u8, y: f32) void {
        f.element("label", std.hash.Wyhash.hash(0, words));
        _ = f.put(style(.text, 13), words, @round((f.size[0] - wide) / 2) + pad, y + control / 2, .left, label - 8, f.pal.sub);
    }
    fn button(_: *const Sheet, f: *Frame, id: []const u8, words: []const u8, right: f32, y: f32, o: Frame.ButtonOptions, hit: *bool) f32 {
        const w = @max(84, f.buttonWidth(words, null, 14));
        if (f.buttonIn(id, 0, words, null, .{ .x = right - w, .y = y, .w = w, .h = 32 }, o)) hit.* = true;
        return right - w;
    }

    fn choose(s: *Sheet, f: *Frame, menu: []const u8, below: Rect, day: i32) void {
        s.month = .of(day);
        f.openMenu(menu, below.x, below.bottom() + 4);
    }
    const Picked = struct { day: ?i32 };
    /// The month that opens below a day. Gives the chosen one; null in it is "No day".
    fn days(s: *Sheet, f: *Frame, menu: []const u8, today: i32, day: ?i32, none: bool) ?Picked {
        const line = 28;
        const w = 7 * 32;
        const r = f.over(menu, w + 20, 10 + 30 + month_mod.height(line) + (if (none) @as(f32, 38) else 0) + 8) orelse return null;
        const mid = r.y + 10 + 13;
        _ = f.put(style(.strong, 13.5), f.fmt("{s} {d}", .{ s.month.name(), s.month.year }), r.x + 18, mid, .left, w - 70, f.pal.ink);
        for ([_]frame.Sign{ .back, .forward }, [_]i32{ -1, 1 }, 0..) |sign, by, i| {
            const b: Rect = .{ .x = r.right() - 10 - 28 * @as(f32, @floatFromInt(2 - i)), .y = mid - 13, .w = 26, .h = 26 };
            const p = f.pressWith("month", i, b, .{ .tab = false });
            f.element("month", i);
            if (p.over) f.box(b, .{ .radius = frame.look.round.button, .exponent = frame.look.round.curve, .fill = f.pal.over });
            f.sign(sign, b.x + 13, mid, 15, if (p.over) f.pal.ink else f.pal.sub);
            if (p.hit) s.month = s.month.step(by);
        }
        var got: ?Picked = null;
        if (month_mod.days(f, "day of month", s.month, r.x + 10, r.y + 40, w, line, .{ .today = today, .picked = day })) |x| got = .{ .day = x };
        if (none) if (f.buttonIn("no day", 0, "No day", null, .{ .x = r.x + 10, .y = r.bottom() - 8 - 30, .w = w, .h = 30 }, .{ .how = .bare })) {
            got = .{ .day = null };
        };
        // The arrows go through the days, and Enter is enough.
        for ([_]@import("zui").input.Key{ .left, .right, .up, .down }, [_]i32{ -1, 1, -7, 7 }) |key, by| if (f.keyHere(key)) {
            const to = (day orelse today) + by;
            s.month = .of(to);
            f.ui.refresh();
            return .{ .day = to };
        };
        if (got != null or f.keyHere(.enter)) f.closeMenu();
        return got;
    }
    fn repeatMenu(s: *Sheet, f: *Frame) void {
        const day = s.day orelse return;
        if (!f.menuIsOpen("pick repeat")) return;
        const weekdays = Rule.parse("FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR").?;
        const all = [_]Rule{ .{ .often = .day }, weekdays, .{ .often = .week }, .{ .often = .week, .every = 2 }, .{ .often = .month }, .{ .often = .year } };
        var lines: [all.len + 2]Frame.Line = undefined;
        lines[0] = .{ .words = "Never", .on = s.rule == null and !s.strange };
        var any = s.rule == null and !s.strange;
        var b: [160]u8 = undefined;
        const is = if (s.rule) |*q| f.fmt("{s}", .{ruleWords(&b, q, at(day))}) else "";
        for (&all, 1..) |*q, i| {
            lines[i] = .{ .words = f.fmt("{s}", .{ruleWords(&b, q, at(day))}) };
            lines[i].on = std.mem.eql(u8, lines[i].words, is);
            any = any or lines[i].on;
        }
        // One that is none of these stays what it is as long as nobody chooses another.
        lines[all.len + 1] = .{ .words = if (s.rule != null) is else "In a way of its own", .on = true };
        const got = f.menu("pick repeat", lines[0 .. all.len + 1 + @as(usize, @intFromBool(!any))]) orelse return;
        if (got > all.len) return;
        s.rule = if (got == 0) null else all[got - 1];
        s.strange = false;
    }
    fn bellMenu(s: *Sheet, f: *Frame, bells: []const Bell) void {
        var lines: [timed_bells.len]Frame.Line = undefined;
        for (bells, 0..) |x, i| lines[i] = .{ .words = x.words, .on = x.from == s.bell };
        if (f.menu("pick message", lines[0..bells.len])) |i| s.bell = bells[i].from;
    }
    fn listMenu(s: *Sheet, d: *const Desk, f: *Frame) void {
        if (!f.menuIsOpen("pick list")) return;
        const all = d.store.lists.items;
        const a = f.arena.allocator();
        const lines = a.alloc(Frame.Line, all.len) catch return;
        for (all, lines) |l, *x| x.* = .{ .words = l.name, .tone = desk_mod.toneOf(l), .on = std.mem.eql(u8, l.id, s.list), .can = !l.fixed };
        if (f.menu("pick list", lines)) |i| s.list = s.keep(all[i].id);
    }

    // ── what becomes of it ───────────────────────────────────────────────────────────────────

    fn draft(s: *const Sheet) edit.Draft {
        const new = s.uid.len == 0;
        var x: edit.Draft = .{ .kind = s.kind };
        const now = s.said();
        for ([_]*?[]const u8{ &x.title, &x.place, &x.notes }, [_][]const u8{ s.title.text(), s.place.text(), if (s.long_notes) s.was.notes else s.notes.text() }, [_][]const u8{ s.was.title, s.was.place, s.was.notes }) |to, is, was| {
            if (!std.mem.eql(u8, is, was)) to.* = is;
        }
        if (new or !std.meta.eql(now, s.was.when)) x.when = switch (now) {
            .at => |w| .{ .at = w },
            .never => .never,
            .bad => null,
        };
        if (!sameRule(s.rule, s.was.rule)) x.rule = if (s.rule) |r| .{ .rule = r } else .once;
        // The bell of a row's changed hours has to be written again only when it is another.
        if (s.kind == .event and s.bell != s.was.bell) x.bell = if (s.bell) |b| .{ .from = b } else .none;
        return x;
    }
    fn save(s: *Sheet, d: *Desk, f: *Frame) void {
        const x = s.draft();
        f.ui.refresh();
        if (s.uid.len > 0 and s.row and x.rule == null and (x.title != null or x.place != null or x.notes != null or x.when != null or x.bell != null)) {
            s.state = .which_change;
            return;
        }
        s.finish(d, f, .all);
    }
    fn finish(s: *Sheet, d: *Desk, f: *Frame, scope: edit.Scope) void {
        s.state = .closed;
        var x = s.draft();
        d.store.begin();
        const l = d.store.list(s.list) orelse return f.say("That list isn’t there any more.");
        if (s.uid.len == 0) {
            _ = d.did(f, if (edit.make(&d.store, l, &x, f.clock)) |_| {} else |e| e);
            return;
        }
        x.list = l.id;
        if (d.did(f, edit.change(&d.store, s.uid, s.at, scope, &x, f.clock))) f.sayWith("Saved", "Undo");
    }
    fn delete(s: *Sheet, d: *Desk, f: *Frame) void {
        f.ui.refresh();
        if (s.row) s.state = .which_delete else s.remove(d, f, .all);
    }
    fn remove(s: *Sheet, d: *Desk, f: *Frame, scope: edit.Scope) void {
        s.state = .closed;
        d.store.begin();
        if (d.did(f, edit.remove(&d.store, s.uid, s.at, scope, f.clock))) f.sayWith("Deleted", "Undo");
    }
    /// Of a row: which of them.
    fn which(s: *Sheet, d: *Desk, f: *Frame, gone: bool) void {
        var away = false;
        var b: [160]u8 = undefined;
        const often = if (s.was.rule) |*q| ruleWordsSmall(&b, q, if (s.was.when == .at) s.was.when.at.start else 0) else "again and again";
        const words = f.fmt("“{s}” comes {s}.", .{ s.was.title, often });
        const got = f.choose(if (gone) "Delete which?" else "Change which?", words, if (gone) &.{ "Only this one", "This one and all after it", "All of them" } else &.{ "Only this one", "All of them" }, gone, &away);
        if (away) {
            s.state = if (gone) .closed else .open;
            return;
        }
        const i = got orelse return;
        if (gone) s.remove(d, f, ([_]edit.Scope{ .one, .following, .all })[i]) else s.finish(d, f, ([_]edit.Scope{ .one, .all })[i]);
    }
};

/// With the caret after the words, where one goes on.
fn write(gpa: std.mem.Allocator, x: *frame.Field, words: []const u8) void {
    x.set(gpa, words, 0);
    x.place(words.len, false);
}
fn at(day: i32) i64 {
    return @as(i64, day) * day_s;
}
fn sameRule(a: ?Rule, b: ?Rule) bool {
    if (a == null or b == null) return a == null and b == null;
    var x: [2][400]u8 = undefined;
    var w: [2]std.Io.Writer = .{ .fixed(&x[0]), .fixed(&x[1]) };
    a.?.write(&w[0]) catch return false;
    b.?.write(&w[1]) catch return false;
    return std.mem.eql(u8, w[0].buffered(), w[1].buffered());
}
/// "Sat, 2 January", with the year when it is far away: there isn't room for more in the field. "Today" and "Tomorrow" before it.
fn dayWords(f: *Frame, day: i32, today: i32) []const u8 {
    var b: [60]u8 = undefined;
    return f.fmt("{s}, {s}", .{ switch (day - today) {
        0 => "Today",
        1 => "Tomorrow",
        else => civil.day_names[civil.weekday(day)][0..3],
    }, when.date(day, today, &b) });
}
fn ruleWordsSmall(b: []u8, r: *const Rule, start: i64) []const u8 {
    var w: std.Io.Writer = .fixed(b);
    agenda.words.rule(&w, r, start) catch {};
    return w.buffered();
}
fn ruleWords(b: []u8, r: *const Rule, start: i64) []const u8 {
    const words = ruleWordsSmall(b, r, start);
    if (words.len > 0) b[0] = std.ascii.toUpper(b[0]);
    return words;
}
fn bellWords(f: *Frame, bells: []const Bell, from: ?i64) []const u8 {
    for (bells) |x| if (x.from == from) return x.words;
    const s = from.?;
    const m = @divFloor(@as(i64, @intCast(@abs(s))), 60);
    const side = if (s < 0) "before" else "after";
    if (@mod(m, 1440) == 0) return f.fmt("{d} days {s}", .{ @divFloor(m, 1440), side });
    if (@mod(m, 60) == 0) return f.fmt("{d} hours {s}", .{ @divFloor(m, 60), side });
    return f.fmt("{d} minutes {s}", .{ m, side });
}
/// Seconds after midnight of "18:30", "6 pm", "18". Null: nothing was typed.
fn timeOf(text: []const u8) error{NoTime}!?u32 {
    const words = std.mem.trim(u8, text, " ");
    if (words.len == 0) return null;
    var b: [80]u8 = undefined;
    // As it is understood in a whole sentence.
    const got = agenda.say.parse(std.fmt.bufPrint(&b, "x at {s}", .{words}) catch return error.NoTime, 0);
    if (!std.mem.eql(u8, got.title(), "x")) return error.NoTime;
    return got.time orelse error.NoTime;
}

const t = std.testing;

test "times as somebody types them" {
    for ([_]struct { []const u8, ?u32 }{ .{ "", null }, .{ "18:30", 18 * 3600 + 1800 }, .{ "05:00", 5 * 3600 }, .{ "00:00", 0 }, .{ "6:15 PM", 18 * 3600 + 900 }, .{ "12:05 AM", 300 }, .{ "18", 18 * 3600 }, .{ " 9 am ", 9 * 3600 } }) |x| {
        errdefer std.debug.print("\"{s}\"\n", .{x[0]});
        try t.expectEqual(x[1], try timeOf(x[0]));
    }
    for ([_][]const u8{ "25:00", "soon", "18:3", "tomorrow" }) |x| try t.expectError(error.NoTime, timeOf(x));
}
