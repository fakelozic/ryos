//! Tips: what RyOS can do that isn't seen at once, one thing at a time.

const std = @import("std");
const zui = @import("zui");
const frame = @import("frame");
const tips = @import("tips.zig");
const keys_mod = @import("keys.zig");
const art = @import("art.zig");
const flow = @import("flow.zig");
const Frame = frame.Frame;
const Rect = frame.Rect;
const Place = tips.Place;
const Tip = tips.Tip;
const style = frame.style;
const round = frame.look.round;
const sys = zui.os.sys;

pub const id = "ryo-tips";
pub const name = "Tips";
pub const size = [2]u32{ 920, 584 };
pub const rail = 184;

pub const title_style = style(.strong, 14);
pub const brief_style = style(.text, 13);

const places = std.enums.values(Place);

/// What the page shows.
pub const Where = union(enum) {
    place: Place,
    tip: tips.Id,
    /// What was searched for, by the words in the field.
    found,
    shortcuts,
};

pub const App = struct {
    gpa: std.mem.Allocator,
    env: sys.Environ,
    keys: keys_mod.Keys = .{},
    job: frame.Job = .{},
    /// The shortcuts were asked for since the window was last left: they may be changed in Settings meanwhile.
    asked: bool = false,

    at: Where = .{ .place = .good },
    /// Where the person was before, and after that.
    past: std.ArrayList(Where) = .empty,
    next: std.ArrayList(Where) = .empty,
    search: frame.Field = .{},
    scroll: frame.Scroll = .{},

    pub fn init(gpa: std.mem.Allocator, env: sys.Environ) App {
        return .{ .gpa = gpa, .env = env };
    }
    pub fn deinit(a: *App) void {
        a.job.deinit(a.gpa);
        a.past.deinit(a.gpa);
        a.next.deinit(a.gpa);
        a.search.deinit(a.gpa);
    }

    pub fn step(a: *App, f: *Frame, w: *frame.Waits) !void {
        if (!f.window.active) a.asked = false;
        if (f.window.active and !a.asked and !a.job.runs()) {
            a.asked = true;
            if (!a.job.start(a.env, &.{ "ryo-settings", "--shortcuts" }, "")) std.log.err("can't ask ryo-settings for the shortcuts, so none are shown", .{});
        }
        _ = w.came(0, a.job.fd);
        const good = a.job.step(a.gpa) orelse return;
        _ = w.came(0, a.job.fd);
        defer a.job.said.clearAndFree(a.gpa);
        if (good and a.keys.hear(a.job.said.items)) f.ui.refresh() else std.log.err("ryo-settings didn't tell the shortcuts", .{});
    }

    // ── going about ──────────────────────────────────────────────────────────────────────────

    pub fn go(a: *App, w: Where) void {
        if (std.meta.eql(w, a.at)) return;
        // A long way back is enough.
        if (a.past.items.len == 50) _ = a.past.orderedRemove(0);
        a.past.append(a.gpa, a.at) catch {};
        a.next.clearRetainingCapacity();
        a.open(w);
    }
    fn open(a: *App, w: Where) void {
        a.at = w;
        a.scroll.jump(0);
    }
    fn back(a: *App) void {
        const w = a.past.pop() orelse return;
        a.next.append(a.gpa, a.at) catch {};
        a.open(w);
    }
    fn forward(a: *App) void {
        const w = a.next.pop() orelse return;
        a.past.append(a.gpa, a.at) catch {};
        a.open(w);
    }

    // ── the window ───────────────────────────────────────────────────────────────────────────

    pub fn view(a: *App, f: *Frame) void {
        f.begin();
        defer f.end();
        const was = a.at;
        a.list(f);
        if (f.barSign("back", .back, .left, a.past.items.len > 0) or f.shortcut(.left, .{ .alt = true })) a.back();
        if (f.barSign("forward", .forward, .left, a.next.items.len > 0) or f.shortcut(.right, .{ .alt = true })) a.forward();
        f.left += 6;
        if (f.barButton("shortcuts", "All shortcuts", null, true)) a.go(.shortcuts);
        const did = f.barField("search", &a.search, "What would you like to do?", .search, 0, "");
        if (did.typed) {
            const any = std.mem.trim(u8, a.search.text(), " ").len > 0;
            if (any) a.go(.found) else if (a.at == .found) a.back();
            a.scroll.jump(0);
        }
        if (did.enter and a.at == .found) if (a.first(f)) |x| a.go(.{ .tip = x });
        if (did.escape) a.endSearch(f);
        if (f.shortcut(.f, .{ .ctrl = true })) f.edit(&a.search);
        if (a.at == .tip and f.shortcut(.escape, .{})) a.back();
        switch (a.at) {
            .place => |p| a.grid(f, a.of(f, p), &.{}),
            .found => a.results(f),
            .tip => |x| a.one(f, tips.of(x)),
            .shortcuts => a.shortcuts(f),
        }
        if (!std.meta.eql(was, a.at) or did.typed) f.ui.refresh();
    }
    fn endSearch(a: *App, f: *Frame) void {
        a.search.set(a.gpa, "", 0);
        f.editing = null;
        if (a.at == .found) a.back();
        f.ui.refresh();
    }

    fn list(a: *App, f: *Frame) void {
        var items: [places.len]frame.Item = undefined;
        for (&items, places) |*i, p| i.* = .{ .words = p.words(), .sign = p.sign() };
        // A tip that was opened among the first ones belongs to them as long as it is open.
        const now: ?Place = switch (a.at) {
            .place => |p| p,
            .tip => |x| if (a.past.getLastOrNull()) |b| (if (b == .place and b.place == .good and tips.of(x).good) .good else tips.of(x).place) else tips.of(x).place,
            .found, .shortcuts => null,
        };
        if (f.list("place", &items, if (now) |p| @backingInt(p) else null)) |i| {
            a.search.set(a.gpa, "", 0);
            a.go(.{ .place = places[i] });
        }
    }
    fn of(a: *App, f: *Frame, p: Place) []const *const Tip {
        _ = a;
        var out: std.ArrayList(*const Tip) = .empty;
        for (&tips.all) |*x| if (x.place == p or (p == .good and x.good)) out.append(f.arena.allocator(), x) catch break;
        return out.items;
    }

    // ── several ──────────────────────────────────────────────────────────────────────────────

    const side = 20;
    const pad = 8;
    const card_high = pad + art.small + 52;
    const card_gap = 8;
    /// A card is never narrower, and its picture never more than twice as wide as it is high.
    const card_least = 216;
    pub const words_least = card_least - 2 * pad - 8;
    const card_most = 2 * art.small + 2 * pad + 60;

    const row_high = 36;
    const head_high = 38;

    /// Cards, and below them shortcuts.
    fn grid(a: *App, f: *Frame, all: []const *const Tip, short: []const usize) void {
        const room = f.page.w - 2 * side;
        const across = @max(1, @floor((room + card_gap) / (card_least + card_gap)));
        const w = @min(card_most, @floor((room - (across - 1) * card_gap) / across));
        const rows = @ceil(@as(f32, @floatFromInt(all.len)) / across);
        const cards_high = rows * (card_high + card_gap);
        const high = 2 * 16 - card_gap + cards_high + if (short.len > 0) head_high + row_high * @as(f32, @floatFromInt(short.len)) else 0;
        f.scrollBegin("page", &a.scroll, f.page, high);
        defer f.scrollEnd("page", &a.scroll, f.page, high);
        const top = f.page.y + 16 - a.scroll.offset;
        for (all, 0..) |x, i| {
            const n: f32 = @floatFromInt(i);
            const row = @floor(n / across);
            const r: Rect = .{ .x = f.snap(f.page.x + side + (n - row * across) * (w + card_gap)), .y = top + row * (card_high + card_gap), .w = w, .h = card_high };
            // What isn't seen isn't drawn.
            const p = f.press("tip", @backingInt(x.id), r);
            if (p.hit) a.go(.{ .tip = x.id });
            if (r.bottom() < f.page.y or r.y > f.page.bottom()) continue;
            f.element("tip", @backingInt(x.id));
            if (p.over) f.box(r, .{ .radius = round.card, .exponent = round.curve, .fill = if (p.down) f.pal.button else f.pal.over });
            art.paint(f, x.id, .{ .x = r.x + pad, .y = r.y + pad, .w = r.w - 2 * pad, .h = art.small });
            f.element("tip words", @backingInt(x.id));
            const words = r.w - 2 * pad - 8;
            _ = f.put(title_style, x.title, r.x + pad + 4, r.y + pad + art.small + 18, .left, words, f.pal.ink);
            _ = f.put(brief_style, x.brief, r.x + pad + 4, r.y + pad + art.small + 37, .left, words, f.pal.sub);
            if (p.ring) f.ring(.{ .x = r.x + 2, .y = r.y + 2, .w = r.w - 4, .h = r.h - 4 }, round.card - 2);
        }
        if (short.len == 0) return;
        f.heading("Shortcuts", f.page.x + side + pad + 4, top + cards_high + head_high / 2, room);
        for (short, 0..) |k, i| a.shortcut(f, k, .{ .x = f.page.x + side + pad + 4, .y = top + cards_high + head_high + row_high * @as(f32, @floatFromInt(i)), .w = room - 2 * (pad + 4), .h = row_high }, i > 0);
    }

    // ── search ───────────────────────────────────────────────────────────────────────────────

    const Found = struct { tip: *const Tip, score: u32 };
    /// People ask in sentences ("how do I move a window"): these words say nothing about what.
    const empty_words = [_][]const u8{ "a", "an", "and", "app", "can", "do", "does", "for", "get", "how", "i", "in", "is", "it", "make", "me", "my", "of", "on", "or", "please", "see", "the", "this", "to", "want", "what", "where", "with", "would", "like", "you", "use", "using" };

    fn find(a: *App, f: *Frame) []const Found {
        const arena = f.arena.allocator();
        const typed = a.search.text();
        var out: std.ArrayList(Found) = .empty;
        const whole: zui.find.Question = .init(typed);
        for (&tips.all) |*x| {
            const s = whole.score(&.{ x.title, x.brief, x.also, x.place.words() }, .{ .slips = true });
            if (s > 0) out.append(arena, .{ .tip = x, .score = s }) catch break;
        }
        // Not one has all of it. Then those with the most of its words.
        if (out.items.len == 0) for (&tips.all) |*x| {
            var s: u32 = 0;
            var words = std.mem.tokenizeAny(u8, typed, " ,.?!");
            while (words.next()) |w| {
                if (w.len < 3 or isEmpty(w)) continue;
                const q: zui.find.Question = .init(w);
                // How many of the words comes before how well.
                const one_ = q.score(&.{ x.title, x.brief, x.also, x.place.words() }, .{ .slips = true });
                if (one_ > 0) s += @as(u32, 1 << 20) + @min(one_, 1 << 16);
            }
            if (s > 0) out.append(arena, .{ .tip = x, .score = s }) catch break;
        };
        std.mem.sort(Found, out.items, {}, struct {
            fn before(_: void, x: Found, y: Found) bool {
                return x.score > y.score;
            }
        }.before);
        return out.items;
    }
    fn isEmpty(w: []const u8) bool {
        for (empty_words) |e| if (std.ascii.eqlIgnoreCase(e, w)) return true;
        return false;
    }
    pub fn first(a: *App, f: *Frame) ?tips.Id {
        const all = a.find(f);
        return if (all.len > 0) all[0].tip.id else null;
    }
    fn results(a: *App, f: *Frame) void {
        const arena = f.arena.allocator();
        const found = a.find(f);
        const shown = arena.alloc(*const Tip, found.len) catch return;
        for (shown, found) |*s, x| s.* = x.tip;
        var short: std.ArrayList(usize) = .empty;
        const q: zui.find.Question = .init(a.search.text());
        if (!q.empty()) for (a.keys.items(), 0..) |*k, i| if (q.fits(&.{k.title.slice()})) short.append(arena, i) catch break;
        if (shown.len == 0 and short.items.len == 0) return f.nothing(f.page, "No tip about that", "Try one word, such as “window” or “copy”. Search on your desktop finds apps, files and settings.");
        a.grid(f, shown, short.items);
    }

    // ── one ──────────────────────────────────────────────────────────────────────────────────

    const picture_most = [2]f32{ 616, 210 };
    /// Longer lines are hard to read.
    const words_most = 530;
    const text_size = 15.5;
    const text_step: f32 = 27;
    const more_size = 14.5;
    const more_step: f32 = 26;

    fn one(a: *App, f: *Frame, x: *const Tip) void {
        const w = @min(picture_most[0], f.page.w - 2 * 26);
        const pic = @round(@min(picture_most[1], @max(art.small, w * picture_most[1] / picture_most[0])));
        const room = @min(words_most, w);
        const body: flow.Style = .{ .size = text_size, .step = text_step, .color = f.pal.txt };
        const extra: flow.Style = .{ .size = more_size, .step = more_step, .color = f.pal.sub };
        const lines = flow.flow(f, x.text, &a.keys, 0, 0, room, body, false);
        const more = if (x.more.len > 0) flow.flow(f, x.more, &a.keys, 0, 0, room, extra, false) else 0;
        const high = 26 + pic + 56 + lines * text_step + (if (more > 0) 8 + more * more_step else 0) + 20 + 32 + 26;
        f.scrollBegin("page", &a.scroll, f.page, high);
        defer f.scrollEnd("page", &a.scroll, f.page, high);
        const left = f.snap(f.page.x + (f.page.w - w) / 2);
        var y = f.page.y + 26 - a.scroll.offset;
        f.element("picture", @backingInt(x.id));
        art.paint(f, x.id, .{ .x = left, .y = y, .w = w, .h = pic });
        y += pic;
        f.element("words", @backingInt(x.id));
        _ = f.put(style(.strong, 24), x.title, left, y + 34, .left, w, f.pal.ink);
        y += 56;
        _ = flow.flow(f, x.text, &a.keys, left, y + text_step / 2, room, body, true);
        y += lines * text_step;
        if (more > 0) {
            y += 8;
            _ = flow.flow(f, x.more, &a.keys, left, y + more_step / 2, room, extra, true);
            y += more * more_step;
        }
        y += 20;
        if (x.button.len > 0) {
            if (f.buttonIn("open", 0, x.button, null, .{ .x = left, .y = y, .w = f.buttonWidth(x.button, null, 14), .h = 32 }, .{ .how = .main })) f.open(x.open);
        }
        const bw = f.buttonWidth("Next tip", null, 14);
        if (f.buttonIn("next", 0, "Next tip", null, .{ .x = f.snap(left + w - bw), .y = y, .w = bw, .h = 32 }, .{ .how = .bare })) a.go(.{ .tip = after(x).id });
    }
    /// The next of all, and after the last the first again.
    fn after(x: *const Tip) *const Tip {
        for (&tips.all, 0..) |*y, i| if (y == x) return &tips.all[(i + 1) % tips.all.len];
        unreachable;
    }

    // ── all shortcuts ────────────────────────────────────────────────────────────────────────

    fn shortcuts(a: *App, f: *Frame) void {
        const all = a.keys.items();
        if (all.len == 0) return f.nothing(f.page, if (a.job.runs() or !a.asked) "" else "Shortcuts can’t be shown", if (a.job.runs() or !a.asked) "" else "Look for them in Settings, under “Shortcuts”.");
        const title_high = 60;
        const groups = std.enums.values(keys_mod.Of);
        const high = title_high + head_high * @as(f32, @floatFromInt(groups.len)) + row_high * @as(f32, @floatFromInt(all.len)) + 26;
        f.scrollBegin("page", &a.scroll, f.page, high);
        defer f.scrollEnd("page", &a.scroll, f.page, high);
        const w = @min(picture_most[0], f.page.w - 2 * 26);
        const left = f.snap(f.page.x + (f.page.w - w) / 2);
        var y = f.page.y - a.scroll.offset;
        f.element("shortcuts title", 0);
        _ = f.put(style(.strong, 24), "All shortcuts", left, y + 40, .left, w - 130, f.pal.ink);
        var hit = false;
        _ = f.button("change", 0, "Change them", left + w, y + 40, .{}, &hit);
        if (hit) f.open(&.{ "ryo-settings", "shortcuts" });
        y += title_high;
        for (groups) |g| {
            f.heading(switch (g) {
                .desktop => "Everywhere",
                .windows => "Windows",
                .workspaces => "Workspaces",
            }, left, y + head_high / 2 + 4, w);
            y += head_high;
            var line = false;
            for (all, 0..) |*k, i| if (k.of == g) {
                a.shortcut(f, i, .{ .x = left, .y = y, .w = w, .h = row_high }, line);
                line = true;
                y += row_high;
            };
        }
    }
    fn shortcut(a: *App, f: *Frame, i: usize, r: Rect, line: bool) void {
        const k = &a.keys.items()[i];
        f.element("shortcut", i);
        if (line) f.hair(r.x, r.y, r.w);
        const mid = r.y + r.h / 2;
        const used = if (k.keys.slice().len == 0) f.put(style(.text, 13), "No keys", r.right(), mid, .right, null, f.pal.sub) else flow.keysTo(f, k.keys.slice(), r.right(), mid, 14, f.pal.sub);
        _ = f.put(style(.text, 14), k.title.slice(), r.x, mid, .left, r.w - used - 20, f.pal.txt);
    }
};
