//! System Information: what is in this computer and what runs on it.

const std = @import("std");
const zui = @import("zui");
const frame = @import("frame");
const things = @import("things.zig");
const book_mod = @import("book.zig");
const processor = @import("processor.zig");
const memory = @import("memory.zig");
const Frame = frame.Frame;
const Rect = frame.Rect;
const Page = things.Page;
const Thing = things.Thing;
const style = frame.style;
const sys = zui.os.sys;

pub const id = "ryo-info";
pub const name = "System Information";
pub const size = [2]u32{ 920, 600 };
pub const rail = 212;

const pages = std.enums.values(Page);
/// Under "Hardware" and "Software" at the left.
const first_hardware: Page = .processor;
const first_software: Page = .system;
/// Of these there are few, and each is worth reading: all is shown at once. The others are lists, and below them what is
/// known about the one that was picked.
fn cards(p: Page) bool {
    return switch (p) {
        .overview, .processor, .memory, .graphics, .displays, .power, .system => true,
        .disks, .usb, .network, .bluetooth, .sound, .drivers => false,
    };
}

pub const App = struct {
    gpa: std.mem.Allocator,
    env: sys.Environ,
    book: book_mod.Book,
    started: bool = false,
    plugged: book_mod.Plugged = .{},
    /// When to read again after something was plugged in: it comes as a shower.
    again: ?u64 = null,

    page: Page = .overview,
    at: std.EnumArray(Page, usize) = .initFill(0),
    /// Where the person was before, and after that.
    past: std.ArrayList(Page) = .empty,
    next: std.ArrayList(Page) = .empty,
    search: frame.Field = .{},
    scroll: frame.Scroll = .{},
    detail_scroll: frame.Scroll = .{},
    /// The private fact that was asked for.
    shown: u64 = 0,

    busy: processor.Now = .{},
    sensor: [64]u8 = undefined,
    amount: memory.Amount = .{},
    look_again: u64 = 0,

    const between: u64 = 2 * std.time.ns_per_s;

    pub fn init(gpa: std.mem.Allocator, env: sys.Environ) App {
        return .{ .gpa = gpa, .env = env, .book = .{ .gpa = gpa, .env = env } };
    }
    pub fn deinit(a: *App) void {
        a.book.deinit();
        a.plugged.close();
        a.past.deinit(a.gpa);
        a.next.deinit(a.gpa);
        a.search.deinit(a.gpa);
    }

    pub fn step(a: *App, f: *Frame, w: *frame.Waits) !void {
        const now = sys.monoNs();
        if (!a.started) {
            a.started = true;
            a.plugged = .open();
            var arena: std.heap.ArenaAllocator = .init(a.gpa);
            defer arena.deinit();
            if (processor.Now.find(.{ .a = arena.allocator() })) |s| a.busy.sensor = std.fmt.bufPrint(&a.sensor, "{s}", .{s}) catch null;
            a.book.start() catch |e| {
                std.log.err("can't start its second thread, so it reads everything at once: {t}", .{e});
                a.book.readAll();
            };
            // What is seen first is read first; the rest is there by the time it is looked for.
            if (a.book.thread != null) a.book.wantAll();
        }
        if (w.came(0, a.book.done.wake_fd) and a.book.take()) f.ui.refresh();
        if (w.came(1, a.plugged.fd)) {
            a.plugged.take();
            a.again = now + 300 * std.time.ns_per_ms;
        }
        if (a.again) |t| {
            if (now >= t) {
                a.again = null;
                if (a.book.thread != null) a.book.want(&.{ .displays, .disks, .usb, .network, .bluetooth, .sound, .power, .drivers });
            } else w.until(t);
        }
        // Numbers that move are only read while somebody can see them.
        if (f.window.active and (a.page == .overview or a.page == .processor or a.page == .memory)) {
            if (now >= a.look_again) {
                const soon = a.busy.total == 0;
                a.numbers();
                // Two looks make the first number.
                a.look_again = now + if (soon) between / 8 else between;
                f.ui.refresh();
            }
            w.until(a.look_again);
        }
    }
    fn numbers(a: *App) void {
        var arena: std.heap.ArenaAllocator = .init(a.gpa);
        defer arena.deinit();
        const r: things.Readings = .{ .a = arena.allocator() };
        a.busy.step(r);
        a.amount = memory.now(r);
    }

    pub fn go(a: *App, p: Page) void {
        if (p == a.page) return;
        // A long way back is enough.
        if (a.past.items.len == 50) _ = a.past.orderedRemove(0);
        a.past.append(a.gpa, a.page) catch {};
        a.next.clearRetainingCapacity();
        a.open(p);
    }
    fn open(a: *App, p: Page) void {
        a.page = p;
        a.shown = 0;
        a.scroll.jump(0);
        a.detail_scroll.jump(0);
    }

    // ── the window ───────────────────────────────────────────────────────────────────────────

    pub fn view(a: *App, f: *Frame) void {
        f.begin();
        defer f.end();
        a.places(f);
        const searching = std.mem.trim(u8, a.search.text(), " ").len > 0;
        const back = f.barSign("back", .back, .left, a.past.items.len > 0) or f.shortcut(.left, .{ .alt = true });
        const forward = f.barSign("forward", .forward, .left, a.next.items.len > 0) or f.shortcut(.right, .{ .alt = true });
        if (back) if (a.past.pop()) |p| {
            a.next.append(a.gpa, a.page) catch {};
            a.open(p);
            f.ui.refresh();
        };
        if (forward) if (a.next.pop()) |p| {
            a.past.append(a.gpa, a.page) catch {};
            a.open(p);
            f.ui.refresh();
        };
        f.barTitle(if (searching) "Search" else a.page.words(), "");
        if (f.barButton("copy", "Copy report", .copy, a.book.of(.drivers) != null)) a.copy(f);
        const did = f.barField("search", &a.search, "Search all details", .search, 210, "");
        if (did.typed) {
            a.scroll.jump(0);
            f.ui.refresh();
        }
        if (did.escape) a.endSearch(f);
        if (f.shortcut(.f, .{ .ctrl = true })) f.edit(&a.search);
        if (searching) return a.results(f);
        const list = a.book.of(a.page) orelse return;
        if (list.len == 0) {
            const n = a.page.nothing();
            return f.nothing(f.page, n[0], n[1]);
        }
        if (a.page == .overview) a.overview(f) else if (cards(a.page)) a.allCards(f, list) else a.lines(f, list);
    }
    fn endSearch(a: *App, f: *Frame) void {
        a.search.set(a.gpa, "", 0);
        f.editing = null;
        a.scroll.jump(0);
        f.ui.refresh();
    }

    fn places(a: *App, f: *Frame) void {
        var items: [pages.len]frame.Item = undefined;
        for (&items, pages) |*i, p| i.* = .{ .words = p.words(), .sign = p.sign(), .head = if (p == first_hardware) "Hardware" else if (p == first_software) "Software" else "" };
        if (f.list("place", &items, @backingInt(a.page))) |i| {
            if (a.search.text().len > 0) a.endSearch(f);
            a.go(pages[i]);
            f.ui.refresh();
        }
    }

    const side = 26;
    const gap = 12;
    const fact_step = 25;
    const line_step = 18;
    const values_at = 168;

    fn overview(a: *App, f: *Frame) void {
        const head = 92;
        const shown = [_]Page{ .processor, .memory, .graphics, .displays };
        var high: f32 = head + side;
        const w = f.page.w - 2 * side;
        for (shown) |p| {
            const list = a.book.of(p) orelse continue;
            for (list[0..if (p == .memory) @min(1, list.len) else list.len]) |*t| high += a.cardHigh(f, t, w, true) + gap;
        }
        f.scrollBegin("page", &a.scroll, f.page, high);
        defer f.scrollEnd("page", &a.scroll, f.page, high);
        const x = f.page.x + side;
        var y = f.page.y - a.scroll.offset;
        if (a.book.of(.overview)) |o| if (o.len > 0) {
            f.element("system", 0);
            f.icon(id, .chip, x + 28, y + 18 + 28, 56, f.pal.hot);
            _ = f.put(style(.strong, 23), o[0].name, x + 56 + 20, y + 37, .left, w - 76, f.pal.ink);
            _ = f.put(style(.text, 14), o[0].right, x + 56 + 20, y + 62, .left, w - 76, f.pal.sub);
        };
        y += head;
        for (shown) |p| {
            const list = a.book.of(p) orelse continue;
            for (list[0..if (p == .memory) @min(1, list.len) else list.len], 0..) |*t, i| {
                y += a.card(f, t, @as(u64, @backingInt(p)) << 16 | i, .{ .x = x, .y = y, .w = w, .h = 0 }, true, a.nowOf(f, p, i) orelse t.right) + gap;
            }
        }
    }
    /// What moves, for the processor and the memory.
    fn nowOf(a: *App, f: *Frame, p: Page, i: usize) ?[]const u8 {
        if (i != 0) return null;
        return switch (p) {
            .processor => if (a.busy.busy) |b| (if (a.busy.heat) |h| f.fmt("Now {d:.0} %, {d:.0} °C", .{ b, h }) else f.fmt("Now {d:.0} %", .{b})) else null,
            .memory => if (a.amount.total > 0) f.fmt("{s} in use", .{things.memory(.{ .a = f.arena.allocator() }, a.amount.used)}) else null,
            else => null,
        };
    }
    fn allCards(a: *App, f: *Frame, list: []const Thing) void {
        const w = f.page.w - 2 * side;
        var high: f32 = 18 + side - gap;
        for (list) |*t| high += a.cardHigh(f, t, w, false) + gap;
        f.scrollBegin("page", &a.scroll, f.page, high);
        defer f.scrollEnd("page", &a.scroll, f.page, high);
        var y = f.page.y + 18 - a.scroll.offset;
        for (list, 0..) |*t, i| y += a.card(f, t, i, .{ .x = f.page.x + side, .y = y, .w = w, .h = 0 }, false, a.nowOf(f, a.page, i) orelse t.right) + gap;
    }

    fn cardHigh(a: *App, f: *Frame, t: *const Thing, w: f32, brief: bool) f32 {
        _ = a;
        var h: f32 = 46;
        for (t.facts) |x| if (x.brief or !brief) {
            h += fact_step + line_step * (lineCount(f, x.is, w - 2 * 16 - values_at) - 1);
        };
        return h + if (h > 46) @as(f32, 8) else 0;
    }
    fn lineCount(f: *Frame, words: []const u8, room: f32) f32 {
        var l: [2][]const u8 = undefined;
        return @floatFromInt(@min(2, zui.text.wrap(f.ui.fonts, style(.medium, 13), words, room, &l)));
    }
    fn card(a: *App, f: *Frame, t: *const Thing, n: u64, at: Rect, brief: bool, right: []const u8) f32 {
        var r = at;
        r.h = a.cardHigh(f, t, at.w, brief);
        f.element("card", n);
        f.card(r);
        const mid = r.y + 23;
        f.sign(t.sign, r.x + 16 + 9, mid, 18, if (t.bad) f.pal.warn else f.pal.hot);
        const used = f.put(style(.text, 13), right, r.right() - 16, mid, .right, r.w / 2, f.pal.sub);
        _ = f.put(style(.strong, 15), t.name, r.x + 16 + 28, mid, .left, r.w - 60 - used - 16, f.pal.ink);
        var y = mid + 23 + 6;
        for (t.facts, 0..) |*x, i| if (x.brief or !brief) {
            y += a.fact(f, x, n << 8 | i, r.x + 16, y, r.w - 32);
        };
        return r.h;
    }
    /// One line of them. What is private is only shown when asked for.
    fn fact(a: *App, f: *Frame, x: *const things.Fact, n: u64, left: f32, mid: f32, w: f32) f32 {
        const key = Frame.idOf("fact", n) ^ @backingInt(a.page);
        if (x.private and a.shown != key) {
            f.fact(x.what, "", left, mid, values_at, w);
            const s = style(.medium, 13);
            const r: Rect = .{ .x = left + values_at - 6, .y = mid - 11, .w = @ceil(f.wide(s, "Show")) + 12, .h = 22 };
            const p = f.press("show", n, r);
            if (p.over) f.box(r, .{ .radius = 5, .fill = f.pal.over });
            _ = f.put(s, "Show", r.x + 6, mid, .left, null, f.pal.hot);
            if (p.ring) f.ring(r, 5);
            if (p.hit) {
                a.shown = key;
                f.ui.refresh();
            }
            return fact_step;
        }
        f.fact(x.what, "", left, mid, values_at, w);
        return fact_step + line_step * (f.wrapped(style(.medium, 13), x.is, left + values_at, mid, w - values_at, line_step, 2, f.pal.ink) - 1);
    }

    // ── a list, and what is known about one ──────────────────────────────────────────────────

    const row_high = 31;
    const head_high = 32;
    fn lines(a: *App, f: *Frame, list: []const Thing) void {
        const at = a.at.getPtr(a.page);
        at.* = @min(at.*, list.len - 1);
        const was = at.*;
        // Room for the one about which most is known: so the list stays as it is, whichever is picked.
        var most: usize = 0;
        for (list) |t| most = @max(most, t.facts.len);
        const detail = @min(54 + fact_step * @as(f32, @floatFromInt(most)) + 12 + 1, @round(f.page.h * 0.6));
        const top: Rect = .{ .x = f.page.x, .y = f.page.y, .w = f.page.w, .h = f.page.h - detail };
        if (f.shortcut(.down, .{})) at.* = @min(at.* + 1, list.len - 1);
        if (f.shortcut(.up, .{})) at.* -|= 1;
        var high: f32 = 20;
        for (list, 0..) |t, i| {
            if (t.head.len > 0) high += head_high;
            high += row_high;
            if (i == at.* and i != was) a.scroll.show(high - 2 * row_high, high + row_high, top.h, f.ui.eventTime());
        }
        {
            f.scrollBegin("page", &a.scroll, top, high);
            defer f.scrollEnd("page", &a.scroll, top, high);
            var y = top.y + 10 - a.scroll.offset;
            for (list, 0..) |*t, i| {
                if (t.head.len > 0) {
                    f.element("head", i);
                    _ = f.put(style(.strong, 13), t.head, top.x + side, y + head_high / 2 + 2, .left, top.w, f.pal.sub);
                    y += head_high;
                }
                const r: Rect = .{ .x = top.x + 14, .y = y, .w = top.w - 28, .h = row_high - 1 };
                y += row_high;
                const p = f.pressWith("thing", i, r, .{ .tab = false });
                if (p.hit) at.* = i;
                f.element("thing", i);
                f.row(r, at.* == i, p);
                const mid = r.y + r.h / 2;
                const left = r.x + 12 + 26 * @as(f32, @floatFromInt(@min(t.depth, 6)));
                f.sign(t.sign, left + 8, mid, 16, if (t.bad) f.pal.warn else if (at.* == i) f.pal.hot else f.pal.txt);
                const used = f.put(style(.text, 13), if (t.bad) "No driver" else t.right, r.right() - 12, mid, .right, r.w / 2, if (t.bad) f.pal.warn else f.pal.sub);
                _ = f.put(style(if (at.* == i) .strong else .text, 14), t.name, left + 28, mid, .left, r.right() - 12 - used - 14 - left - 28, f.pal.ink);
            }
        }
        if (at.* != was) {
            a.shown = 0;
            a.detail_scroll.jump(0);
            f.ui.refresh();
        }
        const t = &list[at.*];
        const r: Rect = .{ .x = f.page.x, .y = top.bottom(), .w = f.page.w, .h = detail };
        f.element("detail", 0);
        f.hair(r.x, r.y, r.w);
        var all: f32 = 54 + 12;
        for (t.facts) |x| all += fact_step + line_step * (lineCount(f, x.is, r.w - 2 * side - values_at) - 1);
        const inside: Rect = .{ .x = r.x, .y = r.y + f.thin(), .w = r.w, .h = r.h - f.thin() };
        f.scrollBegin("detail", &a.detail_scroll, inside, all);
        defer f.scrollEnd("detail", &a.detail_scroll, inside, all);
        var y = r.y - a.detail_scroll.offset;
        _ = f.put(style(.strong, 15), t.name, r.x + side, y + 27, .left, r.w - 2 * side, f.pal.ink);
        y += 56;
        for (t.facts, 0..) |*x, i| y += a.fact(f, x, at.* << 8 | i, r.x + side, y, r.w - 2 * side);
    }

    // ── search ───────────────────────────────────────────────────────────────────────────────

    const Hit = struct { page: Page, n: usize, thing: *const Thing, fact: ?*const things.Fact };
    fn find(a: *App, f: *Frame) []const Hit {
        const wanted = std.mem.trim(u8, a.search.text(), " ");
        var out: std.ArrayList(Hit) = .empty;
        for (pages) |p| {
            if (p == .overview) continue;
            for (a.book.of(p) orelse &.{}, 0..) |*t, n| {
                const has = struct {
                    fn has(in: []const u8, w: []const u8) bool {
                        return std.ascii.findIgnoreCase(in, w) != null;
                    }
                }.has;
                const fact_: ?*const things.Fact = for (t.facts) |*x| {
                    // What is private isn't found either: a picture of the window would show it.
                    if (!x.private and (has(x.is, wanted) or has(x.what, wanted))) break x;
                } else null;
                if (fact_ == null and !has(t.name, wanted) and !has(p.words(), wanted)) continue;
                out.append(f.arena.allocator(), .{ .page = p, .n = n, .thing = t, .fact = if (has(t.name, wanted)) null else fact_ }) catch return out.items;
            }
        }
        return out.items;
    }
    const hit_high = 48;
    fn results(a: *App, f: *Frame) void {
        const all = a.find(f);
        if (all.len == 0) return f.nothing(f.page, "No matches", "Try a shorter word, such as “driver” or a name.");
        const high = 20 + hit_high * @as(f32, @floatFromInt(all.len));
        f.scrollBegin("page", &a.scroll, f.page, high);
        defer f.scrollEnd("page", &a.scroll, f.page, high);
        for (all, 0..) |*x, i| {
            const r: Rect = .{ .x = f.page.x + 14, .y = f.page.y + 10 - a.scroll.offset + hit_high * @as(f32, @floatFromInt(i)), .w = f.page.w - 28, .h = hit_high - 2 };
            const p = f.press("found", i, r);
            f.element("found", i);
            f.row(r, false, p);
            if (p.ring) f.ring(r, 5);
            const mid = r.y + r.h / 2;
            f.sign(x.thing.sign, r.x + 20, mid, 16, f.pal.txt);
            const used = f.put(style(.text, 13), x.page.words(), r.right() - 12, mid, .right, 200, f.pal.sub);
            const room = r.w - 40 - 12 - used - 14;
            const fact_ = if (x.fact) |k| f.fmt("{s}: {s}", .{ k.what, k.is }) else x.thing.right;
            _ = f.put(style(.medium, 14), x.thing.name, r.x + 40, if (fact_.len > 0) mid - 9 else mid, .left, room, f.pal.ink);
            _ = f.put(style(.text, 12.5), fact_, r.x + 40, mid + 10, .left, room, f.pal.sub);
            if (p.hit) {
                a.endSearch(f);
                a.go(x.page);
                a.at.set(x.page, x.n);
                // It comes into sight when the page is drawn.
                if (!cards(x.page)) a.scroll.jump(row_high * @as(f32, @floatFromInt(x.n)) - row_high);
            }
        }
    }

    fn copy(a: *App, f: *Frame) void {
        var out: std.Io.Writer.Allocating = .init(f.arena.allocator());
        book_mod.report(&a.book, &out.writer) catch return f.say("Couldn’t copy the report. Try again.");
        f.copy(out.written());
        f.say("Report copied, without serial numbers");
    }
};
