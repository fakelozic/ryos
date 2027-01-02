//! Crashes: what broke in the last month, in RyOS and in other apps, and why, as far as Linux knows it.

const std = @import("std");
const zui = @import("zui");
const frame = @import("frame");
const faults = @import("faults.zig");
const shared = frame.shared;
const when = shared.when;
const civil = shared.civil;
const Frame = frame.Frame;
const Rect = frame.Rect;
const style = frame.style;
const sys = zui.os.sys;
const eql = std.mem.eql;

pub const name = "Crashes";
pub const size = [2]u32{ 920, 584 };
pub const rail = 204;
const empty_words = "No app has crashed in the last 30 days.";

/// A program, as people know it.
const Known = struct { program: []const u8, name: []const u8, icon: []const u8 = "", ours: bool, count: u32 = 0 };

pub const App = struct {
    gpa: std.mem.Allocator,
    env: sys.Environ,
    broken: faults.Broken,
    job: frame.Job = .{},
    asked: bool = false,
    zone: shared.zone.Zone,
    twelve: bool,
    /// Names and icons of the programs that broke, for as long as the list is.
    names: std.heap.ArenaAllocator,
    known: []Known = &.{},

    /// Only this program's. Empty: everything.
    only: []const u8 = "",
    /// The one whose details are shown.
    at: usize = 0,
    search: frame.Field = .{},
    scroll: frame.Scroll = .{},

    pub fn init(gpa: std.mem.Allocator, env: sys.Environ) App {
        return .{
            .gpa = gpa,
            .env = env,
            .broken = .{ .arena = .init(gpa) },
            .names = .init(gpa),
            .zone = shared.zone.Zone.at(gpa, shared.zone.home_path) catch .utc,
            .twelve = when.twelveHours(gpa, env, when.hurry),
        };
    }
    pub fn deinit(a: *App) void {
        a.broken.deinit();
        a.names.deinit();
        a.job.deinit(a.gpa);
        a.search.deinit(a.gpa);
        a.zone.deinit(a.gpa);
    }

    pub fn step(a: *App, f: *Frame, w: *frame.Waits) !void {
        if (!a.asked) {
            a.asked = true;
            if (!a.job.start(a.env, &.{ "ryo-faults", "--lines" }, "")) {
                std.log.err("can't start ryo-faults, which reads the log", .{});
                f.ui.refresh();
            }
        }
        _ = w.came(0, a.job.fd);
        const good = a.job.step(a.gpa) orelse return;
        defer a.job.said.clearAndFree(a.gpa);
        a.broken.hear(if (good) a.job.said.items else "") catch {};
        a.name_() catch {};
        // It may be closed by now, and then another file has its number.
        _ = w.came(0, a.job.fd);
        f.ui.refresh();
    }

    /// Finds out what the programs are called.
    pub fn name_(a: *App) !void {
        _ = a.names.reset(.free_all);
        const arena = a.names.allocator();
        a.known = &.{};
        a.only = "";
        a.at = 0;
        const all = a.broken.all orelse return;
        const folders: shared.entries.Folders = try .fromEnv(arena, a.env);
        var found: std.ArrayList(Known) = .empty;
        for (all) |*x| {
            for (found.items) |*k| {
                if (!eql(u8, k.program, x.program)) continue;
                k.count +|= x.count;
                break;
            } else {
                const entry = if (folders.find(arena, x.program)) |e| e else null;
                try found.append(arena, .{
                    .program = try arena.dupe(u8, x.program),
                    .name = if (faults.partName(x.program)) |n| n else if (entry) |e| e.name else try arena.dupe(u8, x.program),
                    .icon = if (entry) |e| e.icon else "",
                    .ours = x.ours,
                    .count = x.count,
                });
            }
        }
        // Ours first. Within both, who broke last comes first, as in the list.
        std.mem.sort(Known, found.items, {}, struct {
            fn before(_: void, x: Known, y: Known) bool {
                return x.ours and !y.ours;
            }
        }.before);
        a.known = found.items;
    }
    fn of(a: *const App, program: []const u8) Known {
        for (a.known) |k| if (eql(u8, k.program, program)) return k;
        return .{ .program = program, .name = program, .ours = false };
    }

    // ── the window ───────────────────────────────────────────────────────────────────────────

    pub fn view(a: *App, f: *Frame) void {
        f.begin();
        defer f.end();
        const all = a.broken.all orelse &.{};
        a.places(f);
        const rows = a.shown(f, all);
        f.barTitle("Last 30 days", "");
        if (f.barButton("copy", "Copy report", .copy, rows.len > 0)) a.report(f, rows);
        if (all.len > 0) {
            const did = f.barField("search", &a.search, "Search", .search, 190, "");
            if (did.typed) {
                a.at = 0;
                a.scroll.jump(0);
                f.ui.refresh();
            }
            if (did.escape) {
                a.search.set(a.gpa, "", 0);
                f.editing = null;
                f.ui.refresh();
            }
            if (f.shortcut(.f, .{ .ctrl = true })) f.edit(&a.search);
        }
        if (rows.len == 0) return if (a.broken.all == null) {
            // It takes a moment to read the log. Words would only flash by.
            if (a.asked and !a.job.runs()) f.nothing(f.page, "Crashes can’t be shown", "The system’s log can’t be read. It is read by the program ryo-faults, which comes with RyOS.");
        } else if (all.len == 0) f.nothing(f.page, "Nothing went wrong", empty_words) else f.nothing(f.page, "No matches", "Try the name of an app.");
        a.at = @min(a.at, rows.len - 1);
        const low = detail_high;
        const top: Rect = .{ .x = f.page.x, .y = f.page.y, .w = f.page.w, .h = f.page.h - low };
        a.list(f, rows, top);
        a.detail(f, rows[a.at], .{ .x = f.page.x, .y = top.bottom(), .w = f.page.w, .h = low });
    }

    fn places(a: *App, f: *Frame) void {
        const arena = f.arena.allocator();
        var items: std.ArrayList(frame.Item) = .empty;
        var total: u32 = 0;
        for (a.known) |k| total +|= k.count;
        items.append(arena, .{ .words = "Everything", .sign = .list, .count = if (total > 0) f.fmt("{d}", .{total}) else "" }) catch return;
        var picked: usize = 0;
        for (a.known, 0..) |k, i| {
            if (eql(u8, a.only, k.program)) picked = i + 1;
            const first = i == 0 or a.known[i - 1].ours != k.ours;
            items.append(arena, .{ .words = k.name, .icon = k.icon, .sign = signOf(&k), .count = f.fmt("{d}", .{k.count}), .head = if (!first) "" else if (k.ours) "RyOS" else "Other apps" }) catch return;
        }
        if (f.list("place", items.items, picked)) |i| {
            a.only = if (i == 0) "" else a.known[i - 1].program;
            a.at = 0;
            a.scroll.jump(0);
            f.ui.refresh();
        }
    }
    fn signOf(k: *const Known) frame.Sign {
        for ([_]struct { []const u8, frame.Sign }{
            .{ "ryo-lamp", .sun },        .{ "ryo-sound", .music },   .{ "ryo-music", .music },
            .{ "ryo-lock", .lock },       .{ "ryo-uses", .show },     .{ "ryo-clipboard", .paste },
            .{ "ryo-password", .lock },   .{ "ryo-greet", .person },  .{ "ryo-site", .globe },
            .{ "scout-engine", .search }, .{ "ryo-turn", .pictures }, .{ "ryo-board", .desktop },
        }) |x| if (eql(u8, x[0], k.program)) return x[1];
        return .window;
    }

    const Row = struct { fault: *const faults.Fault, known: Known };
    /// What is chosen at the left and searched for.
    fn shown(a: *App, f: *Frame, all: []const faults.Fault) []const Row {
        const arena = f.arena.allocator();
        var out: std.ArrayList(Row) = .empty;
        const wanted = std.mem.trim(u8, a.search.text(), " ");
        for (all) |*x| {
            if (a.only.len > 0 and !eql(u8, x.program, a.only)) continue;
            const k = a.of(x.program);
            if (wanted.len > 0) for ([_][]const u8{ k.name, x.program, x.text, x.where }) |in| {
                if (std.ascii.findIgnoreCase(in, wanted) != null) break;
            } else continue;
            out.append(arena, .{ .fault = x, .known = k }) catch break;
        }
        return out.items;
    }

    const row_high = 50;
    const row_step = 52;
    fn list(a: *App, f: *Frame, rows: []const Row, r: Rect) void {
        const high = 12 + row_step * @as(f32, @floatFromInt(rows.len)) + 10;
        f.scrollBegin("rows", &a.scroll, r, high);
        defer f.scrollEnd("rows", &a.scroll, r, high);
        const now = a.zone.local(f.clock);
        for (rows, 0..) |*x, i| {
            const b: Rect = .{ .x = r.x + 14, .y = r.y + 12 - a.scroll.offset + row_step * @as(f32, @floatFromInt(i)), .w = r.w - 28, .h = row_high };
            const p = f.press("fault", i, b);
            if (p.hit or p.ring) {
                if (a.at != i) f.ui.refresh();
                a.at = i;
            }
            f.element("fault", i);
            f.row(b, a.at == i, p);
            const mid = b.y + b.h / 2;
            f.icon(x.known.icon, signOf(&x.known), b.x + 12 + 13, mid, if (x.known.icon.len > 0) 26 else 20, f.pal.txt);
            var buf: [60]u8 = undefined;
            const at = when.about(a.zone.local(x.fault.last), now, a.twelve, &buf);
            const end = b.right() - 12 - f.put(style(.text, 12.5), at, b.right() - 12, mid, .right, 180, f.pal.dim) - 16;
            const left = b.x + 50;
            _ = f.put(style(if (a.at == i) .strong else .medium, 14), x.known.name, left, mid - 9, .left, end - left, f.pal.ink);
            _ = f.put(style(.text, 12.5), a.what(f, x.fault), left, mid + 10, .left, end - left, f.pal.sub);
        }
    }
    fn what(a: *App, f: *Frame, x: *const faults.Fault) []const u8 {
        _ = a;
        var b: [24]u8 = undefined;
        const times = when.times(x.count, &b);
        if (x.kind == .crash) return f.fmt("Crashed {s}", .{times});
        return if (x.count == 1) x.text else f.fmt("{s}, {s}", .{ x.text, times });
    }

    const values_at = 152;
    const fact_step = 27;
    const line_step = 18;
    /// Room for every fact, and for one of them on two lines.
    const detail_high = 60 + 5 * fact_step + line_step + 7;
    fn detail(a: *App, f: *Frame, x: Row, r: Rect) void {
        f.element("detail", 0);
        f.hair(r.x, r.y, r.w);
        const left = r.x + 26;
        const now = a.zone.local(f.clock);
        const weeks = r.w > 560;
        const bars_wide = bar_step * faults.words.weeks;
        const room = r.w - 52 - if (weeks) @as(f32, bars_wide + 24) else 0;
        _ = f.put(style(.strong, 15), f.fmt("{s} {s}", .{ x.known.name, if (x.fault.kind == .crash) "crashed" else "had a problem" }), left, r.y + 28, .left, room, f.pal.ink);
        var b: [2][60]u8 = undefined;
        var places_: [300]u8 = undefined;
        const facts = [_][2][]const u8{
            .{ "Last time", a.moment(f, x.fault.last, now, x.fault.release, &b[0]) },
            .{ "First time", if (x.fault.count == 1) "" else a.moment(f, x.fault.first, now, x.fault.since, &b[1]) },
            .{ "Reason", if (x.fault.kind == .crash) faults.reason(x.fault) else "" },
            .{ "Place in the program", faults.places(x.fault, &places_) },
            .{ "In its own words", faults.ownWords(x.fault) },
        };
        var y = r.y + 60;
        for (facts, 1..) |fact, i| if (fact[1].len > 0) {
            f.fact(fact[0], "", left, y, values_at, room);
            // What it said itself is the last, and has all that is left.
            const most: usize = if (i < facts.len) 2 else @intFromFloat(@max(1, (r.bottom() - line_step - y) / line_step + 1));
            y += line_step * (f.wrapped(style(.medium, 13), fact[1], left + values_at, y, room - values_at, line_step, most, f.pal.ink) - 1) + fact_step;
        };
        if (weeks) a.byWeek(f, x.fault, r.right() - 26 - bars_wide, r.bottom() - 24, now);
    }
    fn moment(a: *App, f: *Frame, at: i64, now: i64, release: []const u8, b: []u8) []const u8 {
        const t = when.about(a.zone.local(at), now, a.twelve, b);
        return if (release.len == 0) f.fmt("{s}", .{t}) else f.fmt("{s}, in RyOS {s}", .{ t, release });
    }

    const bar_step = 58;
    const bar_wide = 26;
    const bars_high = 46;
    /// How often in each week, this one at the right, over the day each began.
    fn byWeek(a: *App, f: *Frame, x: *const faults.Fault, left: f32, low: f32, now: i64) void {
        _ = a;
        const n = faults.weeksOf(x);
        var most: u32 = 1;
        for (n) |c| most = @max(most, c);
        for (0..n.len) |i| {
            const c = n[n.len - 1 - i];
            const mid = left + bar_step * (@as(f32, @floatFromInt(i)) + 0.5);
            var b: [12]u8 = undefined;
            _ = f.put(style(.text, 11.5), when.short(civil.dayOf(now) - 7 * @as(i32, @intCast(n.len - 1 - i)) - 6, &b), mid, low - 6, .middle, bar_step, f.pal.sub);
            const h: f32 = if (c == 0) 3 else @max(4, @round(bars_high * @as(f32, @floatFromInt(c)) / @as(f32, @floatFromInt(most))));
            f.box(.{ .x = mid - bar_wide / 2, .y = low - 22 - h, .w = bar_wide, .h = h }, .{ .radius = if (c == 0) 1.5 else 3, .fill = if (c == 0) f.pal.track else f.pal.hot });
            _ = f.put(style(.text, 11.5), f.fmt("{d}", .{c}), mid, low - 22 - h - 11, .middle, null, f.pal.sub);
        }
    }

    /// Everything that is shown, as text for whoever can help.
    fn report(a: *App, f: *Frame, rows: []const Row) void {
        const w = a.write(f, rows) catch return f.say("Couldn’t copy the report. Try again.");
        f.copy(w);
        f.say("Report copied");
    }
    fn write(a: *App, f: *Frame, rows: []const Row) ![]const u8 {
        var out: std.Io.Writer.Allocating = .init(f.arena.allocator());
        const w = &out.writer;
        const now = a.zone.local(f.clock);
        try w.writeAll("What broke in the last 30 days\n");
        for (rows) |*x| {
            var b: [60]u8 = undefined;
            var c: [300]u8 = undefined;
            try w.print("\n{s} ({s}): {s}\n  Last: {s}", .{ x.known.name, x.fault.program, a.what(f, x.fault), when.moment(a.zone.local(x.fault.last), now, a.twelve, &b) });
            if (x.fault.release.len > 0) try w.print(", RyOS {s}", .{x.fault.release});
            try w.writeByte('\n');
            if (x.fault.kind == .crash) try w.print("  {s}\n", .{x.fault.text});
            if (x.fault.where.len > 0) try w.print("  In {s} ({s})\n", .{ faults.places(x.fault, &c), x.fault.where });
        }
        if (a.broken.more > 0) try w.print("\n{d} more are left out.\n", .{a.broken.more});
        return out.written();
    }
};
