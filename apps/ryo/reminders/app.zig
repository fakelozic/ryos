//! Reminders: what is to be done, by when it is due or by list. What is typed above is understood as it is said: "call grandma
//! tomorrow at 5".

const std = @import("std");
const zui = @import("zui");
const frame = @import("frame");
const agenda = @import("agenda");
const planner = @import("planner");
const shared = frame.shared;
const civil = shared.civil;
const when = shared.when;
const entry = agenda.entry;
const due = agenda.due;
const Frame = frame.Frame;
const Rect = frame.Rect;
const Occurrence = entry.Occurrence;
const style = frame.style;
const day_s = civil.day_s;

pub const name = "Reminders";
pub const size = [2]u32{ 820, 560 };
pub const rail = 192;
/// Of what was done, no more are shown: nobody reads further back.
const most_done = 300;

/// What the page shows. A list by its folder's name.
pub const Where = union(enum) { today, coming, done, list: []const u8, found };

/// A line of the page: words over what comes below them, or one to be done.
const Line = union(enum) { head: []const u8, one: struct { o: Occurrence, day: bool } };

pub const App = struct {
    desk: planner.Desk,
    sheet: planner.Sheet,
    lists: planner.Lists = .{ .what = "list" },
    at: Where = .today,
    /// Before something was searched for.
    from: Where = .today,
    add: frame.Field = .{},
    search: frame.Field = .{},
    searching: bool = false,
    scroll: frame.Scroll = .{},
    /// Which one a menu was opened for.
    menu_uid: []const u8 = "",
    menu_at: i64 = 0,

    /// What is shown, kept until something of it changes: to go through some thousand entries for each picture is too much.
    arena: std.heap.ArenaAllocator,
    lines: std.ArrayList(Line) = .empty,
    counts: struct { today: usize = 0, coming: usize = 0, lists: []usize = &.{} } = .{},
    made_of: ?struct { version: u32, minute: i64, search: u32 } = null,
    stale: bool = true,

    pub fn init(gpa: std.mem.Allocator, env: zui.os.sys.Environ) !App {
        return .{ .desk = try .init(gpa, env), .sheet = .init(gpa), .arena = .init(gpa) };
    }
    pub fn deinit(a: *App) void {
        const gpa = a.desk.gpa;
        a.sheet.deinit(gpa);
        a.lists.deinit(gpa);
        a.add.deinit(gpa);
        a.search.deinit(gpa);
        gpa.free(a.menu_uid);
        if (a.at == .list) gpa.free(a.at.list);
        if (a.from == .list) gpa.free(a.from.list);
        a.arena.deinit();
        a.desk.deinit();
    }
    pub fn step(a: *App, f: *Frame, w: *frame.Waits) !void {
        return a.desk.step(f, w);
    }

    /// `w` is copied.
    fn go(a: *App, f: *Frame, w: Where) void {
        const gpa = a.desk.gpa;
        const to: Where = if (w == .list) .{ .list = gpa.dupe(u8, w.list) catch return } else w;
        if (a.at == .list) gpa.free(a.at.list);
        a.at = to;
        a.stale = true;
        a.scroll.jump(0);
        f.ui.refresh();
    }

    // ── what is on the page ──────────────────────────────────────────────────────────────────

    fn gather(a: *App, f: *Frame) !void {
        const s = &a.desk.store;
        const now = a.desk.now(f);
        const key = .{ .version = s.version, .minute = @divFloor(now, 60), .search = a.search.changes };
        if (!a.stale) if (a.made_of) |m| if (m.version == key.version and m.minute == key.minute and m.search == key.search) return;
        _ = a.arena.reset(.retain_capacity);
        const mem = a.arena.allocator();
        a.lines = .empty;
        a.stale = false;
        a.made_of = .{ .version = key.version, .minute = key.minute, .search = key.search };
        const home = s.home();
        const today = civil.dayOf(now);
        var missed: std.ArrayList(Occurrence) = .empty;
        var at_day: std.ArrayList(Occurrence) = .empty;
        var later: std.ArrayList(Occurrence) = .empty;
        var no_day: std.ArrayList(Occurrence) = .empty;
        var done: std.ArrayList(Occurrence) = .empty;
        a.counts = .{ .lists = try mem.alloc(usize, s.lists.items.len) };
        const question: ?zui.find.Question = if (a.at == .found) .init(a.search.text()) else null;
        for (s.lists.items, a.counts.lists) |l, *count| {
            count.* = 0;
            const own = a.at != .list or std.mem.eql(u8, a.at.list, l.id);
            for (l.files.items) |x| for (x.entries) |e| {
                if (e.kind != .todo or e.off) continue;
                const fits = own and if (question) |*q| q.fits(&.{ e.title, e.notes }) else true;
                if (e.repeats()) {
                    if (fits) for (e.changed) |*c| if (c.done) try done.append(mem, entry.ofRow(e, c, home));
                } else if (e.done) {
                    if (fits) try done.append(mem, entry.ofRow(e, e, home));
                    continue;
                }
                const o = entry.current(e, home, now) orelse {
                    if (e.at == null) {
                        count.* += 1;
                        a.counts.coming += 1;
                        if (fits) try no_day.append(mem, .{ .entry = e, .row = e, .at = 0, .start = 0, .end = 0 });
                    }
                    continue;
                };
                count.* += 1;
                const ahead = civil.dayOf(o.start) > today;
                if (ahead) a.counts.coming += 1 else a.counts.today += 1;
                if (fits) try (if (ahead) &later else if (due.missed(&o, now)) &missed else &at_day).append(mem, o);
            };
        }
        for ([_]*std.ArrayList(Occurrence){ &missed, &at_day, &later }) |x| std.mem.sort(Occurrence, x.items, {}, Occurrence.before);
        std.mem.sort(Occurrence, no_day.items, {}, struct {
            /// The newest first: what was just written down is seen.
            fn before(_: void, x: Occurrence, y: Occurrence) bool {
                const p = x.entry.touched orelse 0;
                const q = y.entry.touched orelse 0;
                return if (p != q) p > q else std.mem.lessThan(u8, x.entry.title, y.entry.title);
            }
        }.before);
        std.mem.sort(Occurrence, done.items, {}, struct {
            fn before(_: void, x: Occurrence, y: Occurrence) bool {
                return (x.entry.done_at orelse 0) > (y.entry.done_at orelse 0);
            }
        }.before);
        const which = a.at;
        if (which == .today or which == .list or which == .found) {
            try a.put("Missed", missed.items, true);
            try a.put("Today", at_day.items, true);
        }
        if (which == .list or which == .found) try a.put("Coming up", later.items, true);
        if (which == .coming) {
            var i: usize = 0;
            while (i < later.items.len) {
                const day = civil.dayOf(later.items[i].start);
                var n = i;
                while (n < later.items.len and civil.dayOf(later.items[n].start) == day) n += 1;
                try a.put(try dayHead(mem, day, today), later.items[i..n], true);
                i = n;
            }
        }
        if (which != .today and which != .done) try a.put("No day", no_day.items, false);
        if (which == .done) {
            const all = done.items[0..@min(done.items.len, most_done)];
            var i: usize = 0;
            while (i < all.len) {
                const day = doneDay(&all[i], home);
                var n = i;
                while (n < all.len and doneDay(&all[n], home) == day) n += 1;
                try a.put(try dayHead(mem, day, today), all[i..n], true);
                i = n;
            }
        } else if (which != .coming) {
            // What was done today stays in sight. Of a search all of it.
            var n: usize = 0;
            while (n < @min(done.items.len, most_done) and (which == .found or doneDay(&done.items[n], home) == today)) n += 1;
            try a.put("Done", done.items[0..n], true);
        }
    }
    fn put(a: *App, head: []const u8, all: []const Occurrence, day: bool) !void {
        if (all.len == 0) return;
        const mem = a.arena.allocator();
        try a.lines.append(mem, .{ .head = head });
        for (all) |o| try a.lines.append(mem, .{ .one = .{ .o = o, .day = day and o.entry.at != null } });
    }

    // ── the window ───────────────────────────────────────────────────────────────────────────

    pub fn view(a: *App, f: *Frame) void {
        f.begin();
        defer f.end();
        // What was pressed "Undo" for.
        if (f.undone()) a.desk.undo(f);
        if (a.at == .list and a.desk.store.list(a.at.list) == null) a.go(f, .today);
        a.gather(f) catch |e| f.ui.fail(e);
        a.places(f);
        a.bar(f);
        a.page(f);
        a.menus(f);
        if (a.lists.view(&a.desk, f)) |l| a.go(f, .{ .list = l.id });
        a.sheet.view(&a.desk, f);
    }

    fn places(a: *App, f: *Frame) void {
        const all = a.desk.store.lists.items;
        const items = f.arena.allocator().alloc(frame.Item, 3 + all.len + 1) catch return;
        items[0] = .{ .words = "Today", .sign = .sun, .count = number(f, a.counts.today) };
        items[1] = .{ .words = "Coming up", .sign = .calendar, .count = number(f, a.counts.coming) };
        items[2] = .{ .words = "Done", .sign = .check };
        var now: ?usize = switch (a.at) {
            .today => 0,
            .coming => 1,
            .done => 2,
            .list, .found => null,
        };
        for (all, 0..) |l, i| {
            items[3 + i] = .{ .words = l.name, .tone = planner.toneOf(l), .count = number(f, if (i < a.counts.lists.len) a.counts.lists[i] else 0), .line = i == 0 };
            if (a.at == .list and std.mem.eql(u8, a.at.list, l.id)) now = 3 + i;
        }
        items[3 + all.len] = .{ .words = "New list", .sign = .plus };
        const i = f.list("place", items, now) orelse return;
        if (i == items.len - 1) return a.lists.make(&a.desk, f);
        a.endSearch(f);
        a.go(f, switch (i) {
            0 => .today,
            1 => .coming,
            2 => .done,
            else => .{ .list = all[i - 3].id },
        });
    }

    fn bar(a: *App, f: *Frame) void {
        const now = a.desk.now(f);
        if (f.shortcut(.f, .{ .ctrl = true }) or f.barSign("search", .search, .right, true)) {
            if (a.searching) a.endSearch(f) else {
                a.searching = true;
                f.edit(&a.search);
            }
        }
        if (a.at == .list) if (a.desk.store.list(a.at.list)) |l| if (!l.fixed) if (f.barSign("edit list", .edit, .right, true)) a.lists.change(&a.desk, f, l);
        if (a.searching) {
            const did = f.barField("find", &a.search, "Search your reminders", .search, 0, "");
            if (did.typed) {
                const any = std.mem.trim(u8, a.search.text(), " ").len > 0;
                if (any and a.at != .found) {
                    if (a.from == .list) a.desk.gpa.free(a.from.list);
                    a.from = a.at;
                    a.at = .today;
                    a.go(f, .found);
                } else if (!any) a.back(f);
                a.scroll.jump(0);
                f.ui.refresh();
            }
            if (did.escape) a.endSearch(f);
            return;
        }
        if (f.shortcut(.n, .{ .ctrl = true })) f.edit(&a.add);
        var said = agenda.say.parse(a.add.text(), now);
        // On the page of today "buy milk" is meant for today.
        if (said.day == null and a.at == .today) said.day = civil.dayOf(now);
        const any = std.mem.trim(u8, a.add.text(), " ").len > 0;
        const did = f.barField("add", &a.add, "New reminder", .plus, 0, if (any) a.understood(f, &said, now) else "");
        if (did.escape) {
            a.add.set(a.desk.gpa, "", 0);
            f.editing = null;
            f.ui.refresh();
        }
        if (did.enter and any and said.title().len > 0) a.new(f, &said, now);
    }
    fn understood(a: *App, f: *Frame, said: *const agenda.say.Said, now: i64) []const u8 {
        var b: [200]u8 = undefined;
        var w: std.Io.Writer = .fixed(&b);
        const start = said.start() orelse return "No day";
        var c: [60]u8 = undefined;
        w.writeAll(if (said.time == null) when.day(civil.dayOf(start), civil.dayOf(now), &c) else when.moment(start, now, a.desk.twelve, &c)) catch {};
        if (said.rule) |*r| {
            w.writeAll(", ") catch {};
            agenda.words.rule(&w, r, start) catch {};
        }
        return f.fmt("{s}", .{w.buffered()});
    }
    fn new(a: *App, f: *Frame, said: *const agenda.say.Said, now: i64) void {
        const s = &a.desk.store;
        const l = (if (a.at == .list) s.list(a.at.list) else a.desk.first()) orelse return f.say("There is no list that can be written to.");
        s.begin();
        if (!a.desk.did(f, if (due.add(s, l, said, f.clock)) |_| {} else |e| e)) return;
        // It went where it isn't seen from here.
        const start = said.start();
        const seen = switch (a.at) {
            .today => start != null and civil.dayOf(start.?) <= civil.dayOf(now),
            .coming => start == null or civil.dayOf(start.?) > civil.dayOf(now),
            .done, .found => false,
            .list => true,
        };
        if (!seen) f.say(f.fmt("Added: {s}", .{a.understood(f, said, now)}));
        a.add.set(a.desk.gpa, "", 0);
    }
    fn back(a: *App, f: *Frame) void {
        if (a.at == .found) a.go(f, a.from);
    }
    fn endSearch(a: *App, f: *Frame) void {
        if (!a.searching) return;
        a.searching = false;
        a.search.set(a.desk.gpa, "", 0);
        f.editing = null;
        a.back(f);
        f.ui.refresh();
    }

    const head_high = 40;
    fn page(a: *App, f: *Frame) void {
        const r = f.page;
        if (a.lines.items.len == 0) {
            const words: [2][]const u8 = switch (a.at) {
                .today => .{ "Nothing for today", "What is due today stands here. Type above what you don’t want to forget, such as “call grandma tomorrow at 5”." },
                .coming => .{ "Nothing coming up", "What is due on another day, and what has no day yet, stands here." },
                .done => .{ "Nothing done yet", "What you tick off goes here." },
                .list => .{ "This list is empty", "What you type above goes into it." },
                .found => .{ "Nothing found", "No reminder has these words in it." },
            };
            return f.nothing(r, words[0], words[1]);
        }
        const inset = 20;
        var high: f32 = 12 + 16;
        for (a.lines.items) |*l| high += if (l.* == .head) head_high else planner.row.high + 2;
        f.scrollBegin("page", &a.scroll, r, high);
        defer f.scrollEnd("page", &a.scroll, r, high);
        var y = r.y + 12 - a.scroll.offset;
        var did: planner.row.Did = .{};
        var which: ?Occurrence = null;
        for (a.lines.items, 0..) |*l, i| switch (l.*) {
            .head => |words| {
                f.element("head", i);
                if (y + head_high > r.y and y < r.bottom()) _ = f.put(style(.strong, 13), words, r.x + inset + 12, y + 26, .left, r.w - 2 * inset, f.pal.sub);
                y += head_high;
            },
            .one => |*x| {
                const b: Rect = .{ .x = r.x + inset, .y = y, .w = r.w - 2 * inset, .h = planner.row.high };
                y += planner.row.high + 2;
                // Those out of sight have a place for Tab all the same.
                if (b.bottom() < r.y - r.h or b.y > r.bottom() + r.h) continue;
                const now = planner.row.draw(f, &a.desk, i, &x.o, b, .{ .day = x.day, .from = if (a.at == .coming) civil.dayOf(x.o.start) else null });
                if (now.open or now.done or now.later or now.list) {
                    did = now;
                    which = x.o;
                }
            },
        };
        const o = which orelse return;
        if (did.done) a.desk.done(f, &o, !o.done()) else if (did.later or did.list) {
            a.desk.gpa.free(a.menu_uid);
            a.menu_uid = a.desk.gpa.dupe(u8, o.row.uid) catch "";
            a.menu_at = o.at;
            f.openMenu(if (did.later) "later" else "to list", did.at[0], did.at[1]);
        } else a.sheet.change(&a.desk, f, &o);
    }
    fn menus(a: *App, f: *Frame) void {
        const all = a.desk.store.lists.items;
        if (f.menuIsOpen("later")) {
            const now = a.desk.now(f);
            var b: [20]u8 = undefined;
            const evening = due.Later.evening.of(now, false, now);
            const lines = [_]Frame.Line{
                .{ .words = "In 10 minutes" },
                .{ .words = f.fmt("This evening, {s}", .{when.clock(civil.secondOf(evening.start), a.desk.twelve, &b)}), .can = evening.start > now },
                .{ .words = "Tomorrow" },
                .{ .words = "In a week" },
            };
            if (f.menu("later", &lines)) |i| a.desk.later(f, a.menu_uid, a.menu_at, ([_]due.Later{ .ten_minutes, .evening, .tomorrow, .week })[i]);
        }
        if (f.menuIsOpen("to list")) {
            const lines = f.arena.allocator().alloc(Frame.Line, all.len) catch return;
            const e = a.desk.store.find(a.menu_uid) orelse return f.closeMenu();
            for (all, lines) |l, *x| x.* = .{ .words = l.name, .tone = planner.toneOf(l), .on = e.file.?.list == l, .can = !l.fixed };
            if (f.menu("to list", lines)) |i| if (e.file.?.list != all[i]) a.desk.move(f, a.menu_uid, all[i]);
        }
    }
};

fn number(f: *Frame, n: usize) []const u8 {
    return if (n == 0) "" else f.fmt("{d}", .{n});
}
fn doneDay(o: *const Occurrence, home: *const shared.zone.Zone) i32 {
    return civil.dayOf(home.local(o.entry.done_at orelse 0));
}
/// "Tomorrow", "Monday, 4 January".
fn dayHead(mem: std.mem.Allocator, day: i32, today: i32) ![]const u8 {
    var b: [60]u8 = undefined;
    return switch (day - today) {
        -1...1 => mem.dupe(u8, when.day(day, today, &b)),
        else => mem.print("{s}, {s}", .{ civil.day_names[civil.weekday(day)], when.date(day, today, &b) }),
    };
}
