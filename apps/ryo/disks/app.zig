//! Disks: how each is doing, what is on it, and all that can be done to one.

const std = @import("std");
const zui = @import("zui");
const frame = @import("frame");
const disks = @import("disks.zig");
const watch_mod = @import("watch.zig");
const work_mod = @import("work.zig");
const Frame = frame.Frame;
const Rect = frame.Rect;
const Color = frame.Color;
const Tone = frame.Tone;
const Disk = disks.Disk;
const Part = disks.Part;
const Work = work_mod.Work;
const Order = work_mod.Order;
const style = frame.style;
const round = frame.look.round;
const sys = zui.os.sys;
const amount = frame.shared.amount;

pub const id = "ryo-disks";
pub const name = "Disks";
pub const size = [2]u32{ 920, 540 };
pub const rail = 216;

const Ask = union(enum) {
    erase,
    /// Onto the disk, this image.
    write: struct { path: [:0]const u8, bytes: u64, starts: bool },
    /// The part's name and place in the list.
    repair: usize,
};

/// What is being done, or how it ended, until that was read.
const Doing = struct {
    work: *Work,
    /// Only so long a thing takes until somebody is told that it goes on.
    since: u64,
};
const Ended = struct { unit: []const u8, what: Order.What, end: work_mod.End, name: []const u8, who: []const u8, part: []const u8 };

pub const App = struct {
    gpa: std.mem.Allocator,
    env: sys.Environ,
    watch: ?*watch_mod.Watch = null,
    started: bool = false,
    book: ?watch_mod.Book = null,
    /// How warm they are is asked again while somebody looks.
    look_again: u64 = 0,
    /// The thing that was picked, by the service's name for it.
    picked: [200]u8 = undefined,
    picked_len: usize = 0,
    scroll: frame.Scroll = .{},

    doing: ?Doing = null,
    /// Bad news stays until it was read. Its words are in `words`.
    ended: ?Ended = null,
    words: std.heap.ArenaAllocator,
    /// What the system calls itself. Known from the beginning, and for good.
    os: std.heap.ArenaAllocator,
    ask: ?Ask = null,
    label: frame.Field = .{},
    sure: frame.Field = .{},
    format: work_mod.Format = .any,
    /// To be opened with the next picture: in it the words have a place to live.
    open_path: [:0]const u8 = "",

    /// A disk's state moves slowly.
    const between: u64 = 60 * std.time.ns_per_s;
    /// Of a small thing nobody needs to be told that it goes on.
    const patience: u64 = 400 * std.time.ns_per_ms;

    pub fn init(gpa: std.mem.Allocator, env: sys.Environ) App {
        return .{ .gpa = gpa, .env = env, .words = .init(gpa), .os = .init(gpa) };
    }
    pub fn deinit(a: *App) void {
        if (a.doing) |d| d.work.deinit();
        if (a.watch) |w| {
            w.deinit();
            a.gpa.destroy(w);
        }
        if (a.book) |*b| b.arena.deinit();
        a.label.deinit(a.gpa);
        a.sure.deinit(a.gpa);
        a.words.deinit();
        a.os.deinit();
    }

    pub fn step(a: *App, f: *Frame, w: *frame.Waits) !void {
        const time = sys.monoNs();
        if (!a.started) {
            a.started = true;
            a.start() catch |e| {
                std.log.err("can't look for disks: {t}", .{e});
                a.book = .{ .arena = .init(a.gpa), .service = false };
            };
            a.look_again = time + between;
        }
        if (a.watch) |x| {
            if (w.came(0, x.fd)) if (x.take()) |b| {
                a.hear(b);
                f.ui.refresh();
            };
            if (f.window.active) {
                if (time >= a.look_again) {
                    a.look_again = time + between;
                    x.again();
                }
                w.until(a.look_again);
            }
        }
        if (a.doing) |d| {
            _ = w.came(1, d.work.fd);
            if (d.work.done.load(.acquire)) {
                _ = w.came(1, -1);
                a.finish(f);
                if (a.watch) |x| x.again();
            } else {
                // Its progress is a number that moves.
                w.until(time + std.time.ns_per_s / 10);
                if (time - d.since > patience) f.ui.refresh();
            }
        }
    }
    fn start(a: *App) !void {
        const w = try a.gpa.create(watch_mod.Watch);
        errdefer a.gpa.destroy(w);
        w.* = try .init(a.gpa, a.env, osName(a.os.allocator()));
        errdefer w.deinit();
        try w.begin();
        a.watch = w;
    }
    fn osName(into: std.mem.Allocator) []const u8 {
        const r: frame.shared.readings.Readings = .{ .a = into };
        const text = r.text("/etc/os-release", .{}) orelse r.text("/usr/lib/os-release", .{}) orelse return "Linux";
        const whole = frame.shared.readings.value(text, '=', "NAME") orelse return "Linux";
        // "Fedora Linux", "Arch Linux": its first word is what people call it.
        return std.mem.sliceTo(whole, ' ');
    }
    pub fn hear(a: *App, b: watch_mod.Book) void {
        if (a.book) |*old| old.arena.deinit();
        a.book = b;
        // A question about a disk that isn't there any more, or has become another, isn't asked any more.
        if (a.ask != null) {
            const d = a.now();
            if (d == null or !std.mem.eql(u8, d.?.unit, a.picked[0..a.picked_len]) or !d.?.erases() and a.ask.? != .repair) a.drop();
        }
    }
    fn all(a: *const App) []const Disk {
        return if (a.book) |*b| b.disks else &.{};
    }
    /// The one that was picked, or else the first.
    pub fn now(a: *const App) ?*const Disk {
        for (a.all()) |*d| if (std.mem.eql(u8, d.unit, a.picked[0..a.picked_len])) return d;
        return if (a.all().len > 0) &a.all()[0] else null;
    }
    pub fn pick(a: *App, d: *const Disk) void {
        a.picked_len = @min(d.unit.len, a.picked.len);
        @memcpy(a.picked[0..a.picked_len], d.unit[0..a.picked_len]);
        a.scroll.jump(0);
    }

    // ── doing ────────────────────────────────────────────────────────────────────────────────

    fn targetOf(d: *const Disk) work_mod.Target {
        return .{ .unit = d.unit, .block = d.block, .device = d.device, .size = d.size };
    }
    fn do(a: *App, f: *Frame, d: *const Disk, order: Order, named: []const u8) void {
        if (a.doing != null) return;
        a.pick(d);
        a.ended = null;
        const w = Work.begin(a.gpa, a.env, order, named, d.unit) catch |e| {
            std.log.err("can't begin: {t}", .{e});
            return f.say("It couldn’t be started. Try again.");
        };
        a.doing = .{ .work = w, .since = sys.monoNs() };
        f.ui.refresh();
    }
    fn drop(a: *App) void {
        a.ask = null;
        a.label.set(a.gpa, "", 0);
        a.sure.set(a.gpa, "", 0);
    }

    /// It is done: good news goes by itself, bad news stays.
    fn finish(a: *App, f: *Frame) void {
        const w = a.doing.?.work;
        defer {
            w.deinit();
            a.doing = null;
            f.ui.refresh();
        }
        _ = a.words.reset(.retain_capacity);
        const mine = a.words.allocator();
        const order: Order.What = w.order;
        if (w.end == .given_up) return;
        if (order == .choose and w.end == .good) {
            a.ask = .{ .write = .{ .path = mine.dupeSentinel(u8, w.path, 0) catch return, .bytes = w.size, .starts = w.starts } };
            return;
        }
        if (w.end == .good and w.path.len > 0 and order == .open) {
            a.open_path = mine.dupeSentinel(u8, w.path, 0) catch return;
            return;
        }
        if (w.end == .good) return f.say(switch (order) {
            .open, .choose => "",
            .eject => if (w.leaves) f.fmt("You can take “{s}” out now", .{w.name}) else f.fmt("“{s}” is closed", .{w.name}),
            .check, .scrub => f.fmt("“{s}” is in order", .{w.name}),
            .repair => f.fmt("“{s}” is in order again", .{w.name}),
            .test_self => f.fmt("{s} passed the test", .{w.name}),
            .erase => f.fmt("{s} is ready for files", .{w.name}),
            .write => f.fmt("{s} is ready. You can start a computer from it.", .{w.name}),
        });
        a.ended = .{
            .unit = mine.dupe(u8, w.unit) catch return,
            .what = order,
            .end = w.end,
            .name = mine.dupe(u8, w.name) catch return,
            .who = mine.dupe(u8, w.who) catch "",
            .part = mine.dupe(u8, switch (w.order) {
                .check => |b| b,
                else => "",
            }) catch "",
        };
    }
    /// What went wrong, and what to do now.
    fn why(f: *Frame, e: *const Ended) [2][]const u8 {
        const title = switch (e.what) {
            .open => f.fmt("“{s}” couldn’t be opened", .{e.name}),
            .eject => f.fmt("“{s}” is still in use", .{e.name}),
            .check, .scrub => if (e.end == .faults) f.fmt("“{s}” has faults", .{e.name}) else f.fmt("“{s}” couldn’t be checked", .{e.name}),
            .repair => f.fmt("“{s}” couldn’t be repaired", .{e.name}),
            .test_self => if (e.end == .faults) f.fmt("{s} didn’t pass the test", .{e.name}) else f.fmt("{s} couldn’t be tested", .{e.name}),
            .erase => f.fmt("{s} wasn’t erased", .{e.name}),
            .write, .choose => if (e.end == .faults) "The image didn’t arrive whole" else "The image wasn’t written",
        };
        const words: []const u8 = switch (e.end) {
            .good, .given_up => "",
            .faults => switch (e.what) {
                .scrub => "Some files can’t be read as they were written. Copy what you need to another disk soon.",
                .check => "Files on it may be damaged. Repair it, or copy what you need to another disk first.",
                .repair => "Copy what you need to another disk, then erase this one.",
                .write => "What was written can’t be read back. Try again; if it happens twice, the drive is broken.",
                else => "Copy what you need to another disk soon. This one may stop working.",
            },
            .denied => "It needs the password of somebody who may act as root.",
            .busy => if (e.who.len > 0) f.fmt("{s} is using it. Close what you have open from it, then try again.", .{e.who}) else "An app is using it. Close what you have open from it, then try again.",
            .gone => "It isn’t connected any more.",
            .other => "It has changed since you were asked. Nothing was done to it.",
            .too_small => "The image is larger than the drive.",
            .image => "The file can’t be read.",
            .on_itself => "The image is on that drive. Copy it to this computer first.",
            .no_window => "The window to choose a file in couldn’t be opened.",
            .service => "The system’s disk service (udisks) doesn’t answer.",
            .failed => if (e.what == .erase or e.what == .write) "Something went wrong on the way. What was on it is probably gone." else "The system couldn’t do it. The disk may be damaged.",
        };
        return .{ title, words };
    }

    // ── the window ───────────────────────────────────────────────────────────────────────────

    pub fn view(a: *App, f: *Frame) void {
        f.begin();
        defer f.end();
        if (a.open_path.len > 0) {
            f.open(&.{ "buzz", a.open_path });
            a.open_path = "";
        }
        a.list(f);
        const b = if (a.book) |*b| b else return;
        if (!b.service) return f.nothing(f.page, "Disks can’t be shown", "The system’s disk service (udisks) doesn’t answer.");
        const d = a.now() orelse return f.nothing(f.page, "No disks", "Plug in a drive, and it is shown here.");
        a.bar(f, d);
        a.page(f, d);
        if (a.ask) |*q| switch (q.*) {
            .erase => a.askErase(f, d),
            .write => |*x| a.askWrite(f, d, x.path, x.bytes, x.starts),
            .repair => |n| a.askRepair(f, d, n),
        };
    }

    fn list(a: *App, f: *Frame) void {
        const disks_ = a.all();
        const arena = f.arena.allocator();
        const items = arena.alloc(frame.Item, disks_.len) catch return;
        const picked = a.now();
        var at: ?usize = null;
        for (items, disks_, 0..) |*i, *d, n| {
            const head = if (n == 0 or disks_[n - 1].leaves != d.leaves) (if (d.leaves) "Plugged in" else "In this computer") else "";
            i.* = .{ .words = d.name, .under = sizeOf(f, d.size), .sign = signOf(d), .head = head };
            if (d == picked) at = n;
        }
        if (f.list("disk", items, at)) |n| {
            a.pick(&disks_[n]);
            f.ui.refresh();
        }
    }
    fn signOf(d: *const Disk) frame.Sign {
        return switch (d.kind) {
            .ssd, .hard => .disk,
            .stick => .usb,
            .card => .card,
            .disc => .disc,
        };
    }
    fn sizeOf(f: *Frame, bytes: u64) []const u8 {
        var b: [16]u8 = undefined;
        return f.fmt("{s}", .{amount.disk(&b, bytes)});
    }

    fn bar(a: *App, f: *Frame, d: *const Disk) void {
        const free = a.doing == null;
        // From the right: what can't be taken back stands at the edge.
        const erase = f.barButton("erase", "Erase…", null, free and d.erases());
        const image = f.barButton("image", "Write an image…", null, free and d.erases() and d.leaves);
        const tests = f.barButton("test", "Test", null, free and d.kind != .disc);
        f.barTitle(d.name, f.fmt("{s}, {s}", .{ d.kind.words(), sizeOf(f, d.size) }));
        if (tests) a.do(f, d, .{ .test_self = targetOf(d) }, d.name);
        if (image) a.do(f, d, .{ .choose = targetOf(d) }, d.name);
        if (erase) {
            a.pick(d);
            a.drop();
            a.format = .any;
            a.ask = .erase;
        }
    }

    const side = 24;
    const gap = 10;
    const tile_high = 70;
    const strip_high = 38;
    const row_high = 54;

    const Tile = struct { sign: frame.Sign, what: []const u8, is: []const u8, tone: enum { plain, warn, bad } = .plain };
    fn tiles(f: *Frame, d: *const Disk) []const Tile {
        const out = f.arena.allocator().alloc(Tile, 5) catch return &.{};
        const h = &d.health;
        var n: usize = 0;
        if (h.how != .unknown) {
            out[0] = .{ .sign = .heart, .what = "Health", .is = switch (h.how) {
                .good => "Good",
                .worn => "Worn",
                .bad, .unknown => "Failing",
            }, .tone = switch (h.how) {
                .worn => .warn,
                .bad => .bad,
                else => .plain,
            } };
            n = 1;
        }
        if (h.used_up) |u| {
            out[n] = .{ .sign = .recent, .what = "Used up", .is = f.fmt("{d} %", .{u}) };
            n += 1;
        }
        if (h.heat) |t| {
            out[n] = .{ .sign = .sun, .what = "Temperature", .is = f.fmt("{d:.0} °C", .{t}), .tone = if (t >= 70) .warn else .plain };
            n += 1;
        }
        if (h.written) |w| {
            out[n] = .{ .sign = .restore, .what = "Written so far", .is = sizeOf(f, w) };
            n += 1;
        } else if (h.seconds > 0) {
            out[n] = .{ .sign = .restore, .what = "In use for", .is = ranFor(f, h.seconds) };
            n += 1;
        }
        return out[0..n];
    }
    /// How long it has been running in its life.
    fn ranFor(f: *Frame, seconds: u64) []const u8 {
        const days = seconds / 86_400;
        if (days >= 2 * 365) return f.fmt("{d:.1} years", .{@as(f64, @floatFromInt(days)) / 365.25});
        if (days >= 60) return f.fmt("{d} months", .{days / 30});
        if (days >= 2) return f.fmt("{d} days", .{days});
        return f.fmt("{d} hours", .{seconds / 3600});
    }
    /// What a person should do about the disk's own faults.
    fn advice(d: *const Disk) []const u8 {
        return switch (d.health.how) {
            .bad => "This disk says it will fail soon. Copy what you need to another one now.",
            .worn => "This disk has been used a lot. Keep a copy of what is on it somewhere else.",
            .good, .unknown => "",
        };
    }

    fn page(a: *App, f: *Frame, d: *const Disk) void {
        const w = f.page.w - 2 * side;
        const facts = tiles(f, d);
        const across: f32 = if (w >= 560) 4 else if (w >= 300) 2 else 1;
        const lines = @ceil(@as(f32, @floatFromInt(facts.len)) / across);
        const tells = a.telling(d);
        const s = style(.text, 13);
        const good_advice = advice(d);
        const foot = if (d.system) f.fmt("{s} runs from this disk, so it can’t be erased here.", .{if (a.watch) |x| x.os else "RyOS"}) else if (d.parts.len == 0) "Nothing is on it yet. Erase it to make it ready for files." else "";
        const tell_high = if (tells) a.tellHigh(f, w) else 0;
        const advice_high = line_high * f.linesOf(s, good_advice, w);
        const foot_high = line_high * f.linesOf(s, foot, w);
        const high = 22 + (if (tells) tell_high + gap else @as(f32, 0)) + lines * (tile_high + gap) + (if (good_advice.len > 0) advice_high + 12 else 0) + (if (d.parts.len > 0) 8 + strip_high + 14 + 4 + row_high * @as(f32, @floatFromInt(d.parts.len)) else 0) + (if (foot.len > 0) foot_high + 18 else 0) + side;
        f.scrollBegin("page", &a.scroll, f.page, high);
        defer f.scrollEnd("page", &a.scroll, f.page, high);
        const x = f.page.x + side;
        var y = f.page.y + 22 - a.scroll.offset;
        if (tells) {
            a.tell(f, .{ .x = x, .y = y, .w = w, .h = tell_high });
            y += tell_high + gap;
        }
        // Few are as wide as many: they don't grow because one is missing.
        const tw = (w - (across - 1) * gap) / across;
        for (facts, 0..) |*t, i| {
            const n: f32 = @floatFromInt(i);
            const row = @floor(n / across);
            const r: Rect = .{ .x = f.snap(x + (n - row * across) * (tw + gap)), .y = y + row * (tile_high + gap), .w = f.snap(tw), .h = tile_high };
            f.element("tile", i);
            f.card(r);
            f.sign(t.sign, r.x + 14 + 8, r.y + 21, 15, f.pal.sub);
            _ = f.put(s, t.what, r.x + 38, r.y + 21, .left, r.w - 48, f.pal.sub);
            _ = f.put(style(.strong, 20), t.is, r.x + 14, r.y + 46, .left, r.w - 24, switch (t.tone) {
                .plain => f.pal.ink,
                .warn => f.pal.warn,
                .bad => f.pal.bad,
            });
        }
        y += lines * (tile_high + gap);
        if (good_advice.len > 0) {
            f.element("advice", 0);
            _ = f.wrapped(s, good_advice, x, y + 10, w, line_high, 16, if (d.health.how == .bad) f.pal.bad else f.pal.warn);
            y += advice_high + 12;
        }
        if (d.parts.len > 0) {
            y += 8;
            strip(f, d, .{ .x = x, .y = y, .w = w, .h = strip_high });
            y += strip_high + 14;
            const r: Rect = .{ .x = x, .y = y, .w = w, .h = row_high * @as(f32, @floatFromInt(d.parts.len)) + 4 };
            f.element("parts", 0);
            f.card(r);
            y += 2;
            var eject = d.leaves;
            for (d.parts, 0..) |*p, i| {
                // It goes as a whole, so one button is enough.
                const mine = eject and p.what != .free;
                if (mine) eject = false;
                a.partRow(f, d, p, i, .{ .x = x + 14, .y = y, .w = w - 28, .h = row_high }, mine);
                y += row_high;
            }
            y += 2;
        }
        if (foot.len > 0) {
            f.element("foot", 0);
            _ = f.wrapped(s, foot, x, y + 20, w, line_high, 16, f.pal.sub);
        }
    }

    fn toneOf(d: *const Disk, n: usize) Tone {
        const p = &d.parts[n];
        switch (p.what) {
            .start, .windows, .swap, .other, .free => return .grey,
            .system => return .blue,
            .files, .locked => {},
        }
        // The system has the first colour where there is one.
        const order = [_]Tone{ .blue, .orange, .green, .violet, .pink };
        var i: usize = if (d.system) 1 else 0;
        for (d.parts[0..n]) |*q| i += @intFromBool(q.what == .files or q.what == .locked);
        return order[i % order.len];
    }
    /// The disk from its beginning to its end: each part as wide as it is large, and filled as far as it is full.
    fn strip(f: *Frame, d: *const Disk, r: Rect) void {
        const between_ = 3;
        const least = 14;
        f.element("strip", 0);
        const n: f32 = @floatFromInt(d.parts.len);
        const room = r.w - (n - 1) * between_;
        // What is too small to be seen gets a little from the others.
        var large: f64 = 0;
        var left = room;
        for (d.parts) |*p| {
            if (share(d, p) * room < least) left -= least else large += @floatFromInt(p.size);
        }
        var x = r.x;
        for (d.parts, 0..) |*p, i| {
            const w: f32 = if (share(d, p) * room < least or large == 0) least else @floatCast(@as(f64, @floatFromInt(p.size)) / large * left);
            const b: Rect = .{ .x = f.snap(x), .y = r.y, .w = f.snap(x + w) - f.snap(x), .h = r.h };
            x += w + between_;
            const c = toneOf(d, i).on(&f.pal);
            if (p.what == .free) {
                f.box(b, .{ .radius = round.small, .exponent = round.curve, .border = .{ .width = f.thin(), .color = f.pal.line } });
                continue;
            }
            f.box(b, .{ .radius = round.small, .exponent = round.curve, .fill = c.withAlpha(0.26) });
            // How full it is, nobody knows while it isn't open: then it is all of one colour, and paler.
            const full: f32 = if (p.used) |u| @floatCast(@as(f64, @floatFromInt(u)) / @as(f64, @floatFromInt(@max(p.room, 1)))) else 0;
            if (full > 0) {
                f.clip(.{ .x = b.x, .y = b.y, .w = @max(f.thin(), f.snap(b.w * @min(full, 1))), .h = b.h });
                defer f.unclip();
                f.box(b, .{ .radius = round.small, .exponent = round.curve, .fill = c });
            }
        }
    }
    fn share(d: *const Disk, p: *const Part) f32 {
        return @floatCast(@as(f64, @floatFromInt(p.size)) / @as(f64, @floatFromInt(@max(d.size, 1))));
    }

    fn partRow(a: *App, f: *Frame, d: *const Disk, p: *const Part, n: usize, r: Rect, eject: bool) void {
        const free = a.doing == null;
        const able = a.book.?.able;
        f.element("part", n);
        if (n > 0) f.hair(r.x, r.y, r.w);
        const mid = r.y + r.h / 2;
        const c = toneOf(d, n).on(&f.pal);
        const square: Rect = .{ .x = r.x, .y = mid - 5, .w = 10, .h = 10 };
        if (p.what == .free) f.box(square, .{ .radius = 3, .border = .{ .width = 1, .color = f.pal.dim } }) else f.box(square, .{ .radius = 3, .fill = c });
        var right = r.right();
        var hit = false;
        if (eject) {
            right = f.button("eject", n, "Eject", right, mid, .{ .can = free }, &hit) - 8;
            if (hit) a.do(f, d, .{ .eject = p.block }, if (d.parts.len == 1 and p.name.len > 0) p.name else d.name);
        }
        if (p.what == .files and (p.path == null or p.theirs) and able.check(p.format)) {
            right = f.button("check", n, "Check", right, mid, .{ .can = free }, &hit) - 8;
            if (hit) a.do(f, d, .{ .check = p.block }, p.name);
        } else if (p.what == .system and std.mem.eql(u8, p.format, "btrfs")) {
            right = f.button("check", n, "Check", right, mid, .{ .can = free }, &hit) - 8;
            if (hit) a.do(f, d, .scrub, p.name);
        }
        if (p.opens()) {
            right = f.button("open", n, "Open", right, mid, .{ .can = free or p.path != null }, &hit) - 8;
            if (hit) {
                if (p.path) |at| f.open(&.{ "buzz", at }) else a.do(f, d, .{ .open = p.block }, p.name);
            }
        }
        const x = r.x + 24;
        _ = f.put(style(.medium, 14), p.name, x, mid - 9, .left, right - x - 6, f.pal.ink);
        _ = f.put(style(.text, 13), about(f, p), x, mid + 10, .left, right - x - 6, f.pal.sub);
    }
    fn about(f: *Frame, p: *const Part) []const u8 {
        const all_ = sizeOf(f, p.size);
        return switch (p.what) {
            .start => f.fmt("{s}, needed to start the computer", .{all_}),
            .windows => f.fmt("{s}, belongs to Windows", .{all_}),
            .swap => f.fmt("{s}, used when memory is full", .{all_}),
            .locked => f.fmt("{s}. Open it in Files with its password.", .{all_}),
            .other => f.fmt("{s}", .{all_}),
            .free => f.fmt("{s}", .{all_}),
            .files, .system => if (p.used) |u| f.fmt("{s} of {s} used", .{ sizeOf(f, u), sizeOf(f, p.room) }) else f.fmt("{s}, not open", .{all_}),
        };
    }

    // ── what goes on, and how it ended ───────────────────────────────────────────────────────

    /// From one line of small words to the next.
    const line_high = 18;
    /// Where the words of it begin: behind its sign.
    const tell_in = 14 + 32;
    /// How an end is told: its buttons beside the words, or under them in a narrow window.
    const Told = struct { room: f32, words: f32, under: bool };
    fn toldIn(a: *const App, f: *Frame, e: *const Ended, w: f32) Told {
        const full = w - tell_in - 14;
        const buttons = f.buttonWidth("Close", null, 14) + if (a.broken() != null) f.buttonWidth("Repair…", null, 14) + 8 else 0;
        // Fewer than about thirty letters in a line are no pleasure to read.
        const under = full - buttons - 16 < 200;
        const room = if (under) full else full - buttons - 16;
        return .{ .room = room, .words = line_high * @max(1, f.linesOf(style(.text, 13), why(f, e)[1], room)), .under = under };
    }
    fn tellHigh(a: *const App, f: *Frame, w: f32) f32 {
        if (a.doing != null) return 64;
        const e = if (a.ended) |*e| e else return 64;
        const t = a.toldIn(f, e, w);
        return 46 + t.words + @as(f32, if (t.under) 28 + 14 else 0);
    }
    /// The part that was found to have faults and can be repaired.
    fn broken(a: *const App) ?usize {
        const e = if (a.ended) |*e| e else return null;
        if (e.what != .check or e.end != .faults) return null;
        const d = a.now() orelse return null;
        for (d.parts, 0..) |*p, i| if (std.mem.eql(u8, p.block, e.part)) return if (a.book.?.able.repair(p.format)) i else null;
        return null;
    }
    fn telling(a: *const App, d: *const Disk) bool {
        if (a.doing) |x| return std.mem.eql(u8, x.work.unit, d.unit) and x.work.order != .choose and x.work.order != .open and sys.monoNs() - x.since > patience;
        if (a.ended) |*x| return std.mem.eql(u8, x.unit, d.unit);
        return false;
    }
    fn tell(a: *App, f: *Frame, r: Rect) void {
        f.element("tell", 0);
        f.card(r);
        const x = r.x + 14;
        if (a.doing) |d| {
            const w = d.work;
            const at = w.step.load(.acquire);
            // Halfway through these there is no way back to what was.
            const stops = switch (w.order) {
                .erase => at != .erase,
                .check, .repair => false,
                else => true,
            };
            var right = r.right() - 14;
            var hit = false;
            if (stops) right = f.button("stop", 0, if (w.order == .scrub) "Hide" else "Cancel", right, r.y + 24, .{ .can = !w.progress.stop.load(.monotonic) }, &hit) - 14;
            if (hit) w.stop();
            // Files that were put on it lately may still wait in Linux's memory: closing it writes them.
            const title: []const u8 = if (at == .close) "Writing the last of it…" else switch (w.order) {
                .open, .choose => "",
                .eject => "Writing the last of it…",
                .check => f.fmt("Checking “{s}”…", .{w.name}),
                .repair => f.fmt("Repairing “{s}”…", .{w.name}),
                .scrub => f.fmt("Checking “{s}”…", .{w.name}),
                .test_self => f.fmt("Testing {s}…", .{w.name}),
                .erase => f.fmt("Erasing {s}…", .{w.name}),
                .write => if (at == .read_back) "Reading it back, to be sure…" else "Writing the image…",
            };
            const total = w.progress.total.load(.monotonic);
            const done = w.progress.done.load(.monotonic);
            const much = if (w.order == .write and total > 0) f.fmt("{s} of {s}", .{ sizeOf(f, done), sizeOf(f, total) }) else if (w.order == .scrub) "It goes on without this window." else if (total > 0 and w.order == .test_self) f.fmt("{d} %", .{@divFloor(done * 100, total)}) else "";
            const used = f.put(style(.text, 13), much, right, r.y + 24, .right, right - x, f.pal.sub);
            _ = f.put(style(.medium, 14), title, x, r.y + 24, .left, right - x - used - 16, f.pal.ink);
            const line: Rect = .{ .x = x, .y = r.bottom() - 18, .w = r.w - 28, .h = 4 };
            f.box(line, .{ .radius = 2, .fill = f.pal.track });
            const part_: f32 = if (total > 0) @floatCast(@as(f64, @floatFromInt(@min(done, total))) / @as(f64, @floatFromInt(total))) else 0;
            if (part_ > 0) f.box(.{ .x = line.x, .y = line.y, .w = @max(line.h, line.w * part_), .h = line.h }, .{ .radius = 2, .fill = f.pal.hot });
            return;
        }
        const e = if (a.ended) |*e| e else return;
        const words = why(f, e);
        var right = r.right() - 14;
        const t = a.toldIn(f, e, r.w);
        const mid = if (t.under) r.bottom() - 14 - 14 else r.y + r.h / 2;
        var hit = false;
        right = f.button("read", 0, "Close", right, mid, .{}, &hit) - 8;
        if (hit) {
            a.ended = null;
            return f.ui.refresh();
        }
        if (a.broken()) |i| {
            _ = f.button("repair", 0, "Repair…", right, mid, .{}, &hit);
            if (hit) a.ask = .{ .repair = i };
        }
        f.sign(.info, x + 9, if (t.under) r.y + 22 else mid, 18, if (e.end == .faults) f.pal.bad else f.pal.warn);
        _ = f.put(style(.medium, 14), words[0], r.x + tell_in, r.y + 22, .left, t.room, f.pal.ink);
        _ = f.wrapped(style(.text, 13), words[1], r.x + tell_in, r.y + 42, t.room, line_high, 16, f.pal.sub);
    }

    // ── questions ────────────────────────────────────────────────────────────────────────────

    /// What is lost, as well as it is known.
    fn loss(f: *Frame, d: *const Disk) []const u8 {
        if (d.parts.len == 0) return "The disk is empty.";
        const t = d.taken() orelse return "Everything on the disk will be gone for good.";
        return if (t < 1 << 20) "There are no files on the disk." else f.fmt("Everything on the disk will be gone for good: {s}.", .{sizeOf(f, t)});
    }
    const wide = 400;
    const label_high = 24;
    const field_high = 32;
    const choice_high = 48;

    fn askErase(a: *App, f: *Frame, d: *const Disk) void {
        const able = a.book.?.able;
        if (!able.make(a.format.kind())) a.format = if (a.format == .any) .linux else .any;
        // A disk inside the computer is no stick that was taken by mistake. Its name is typed, and read by that.
        const inside = !d.leaves;
        const typed = a.label.text();
        const long = typed.len > a.format.longest();
        const bad = a.format == .any and std.mem.findAny(u8, typed, "\"*/:<>?\\|+,.;=[]") != null;
        const sure = !inside or std.ascii.eqlIgnoreCase(std.mem.trim(u8, a.sure.text(), " "), d.name);
        const more = label_high + field_high + 14 + label_high + 2 * choice_high + 4 + (if (inside) @as(f32, 14 + 2 * 18 + 6 + field_high) else 0);
        const q = f.question(.{ .title = f.fmt("Erase {s}?", .{d.name}), .words = loss(f, d), .yes = "Erase", .danger = true, .wide = wide, .more = more, .can = sure and !long and !bad });
        // The caret is in the name from the beginning.
        if (!f.was_open) f.edit(&a.label);
        var y = q.y;
        _ = f.put(style(.text, 13), "Name", q.x, y + 8, .left, 100, f.pal.sub);
        _ = f.put(style(.text, 12), if (long) f.fmt("At most {d} letters", .{a.format.longest()}) else if (bad) "No signs such as . / : ?" else "", q.x + q.w, y + 8, .right, q.w - 60, f.pal.bad);
        y += label_high;
        _ = f.fieldIn("label", &a.label, "No name", null, .{ .x = q.x, .y = y, .w = q.w, .h = field_high }, "");
        y += field_high + 14;
        _ = f.put(style(.text, 13), "Use it with", q.x, y + 8, .left, q.w, f.pal.sub);
        y += label_high;
        for ([_]work_mod.Format{ .any, .linux }, 0..) |x, i| {
            const r: Rect = .{ .x = q.x - 8, .y = y, .w = q.w + 16, .h = choice_high - 2 };
            y += choice_high;
            const can = able.make(x.kind());
            const p = if (can) f.press("format", i, r) else frame.Press{};
            if (p.hit) a.format = x;
            f.element("format", i);
            f.row(r, a.format == x, p);
            if (p.ring) f.ring(r, round.button);
            _ = f.put(style(if (a.format == x) .strong else .text, 14), if (x == .any) "Any computer" else "Linux only", q.x, r.y + 15, .left, q.w, if (can) f.pal.ink else f.pal.dim);
            _ = f.put(style(.text, 13), if (!can) "A program for it is missing" else if (x == .any) "Windows, Mac and Linux (exFAT)" else "Remembers whose files they are (ext4)", q.x, r.y + 32, .left, q.w, f.pal.sub);
        }
        if (inside) {
            y += 4 + 14;
            _ = f.wrapped(style(.text, 13), f.fmt("This disk is built into the computer. To be sure, type its name: {s}", .{d.name}), q.x, y + 8, q.w, 18, 2, f.pal.sub);
            y += 2 * 18 + 6;
            _ = f.fieldIn("sure", &a.sure, "", null, .{ .x = q.x, .y = y, .w = q.w, .h = field_high }, "");
        }
        switch (q.said) {
            .nothing => {},
            .no => a.drop(),
            .yes => {
                const label = f.fmt("{s}", .{std.mem.trim(u8, typed, " ")});
                a.ask = null;
                a.do(f, d, .{ .erase = .{ .disk = targetOf(d), .name = label, .format = a.format } }, d.name);
                a.drop();
            },
        }
    }
    fn askWrite(a: *App, f: *Frame, d: *const Disk, path: [:0]const u8, bytes: u64, starts: bool) void {
        const file = std.fs.path.basename(path);
        const fits = bytes <= d.size;
        const words = if (!fits) f.fmt("“{s}” is {s}, and {s} holds {s}.", .{ file, sizeOf(f, bytes), d.name, sizeOf(f, d.size) }) else f.fmt("“{s}”, {s}. {s}{s}", .{ file, sizeOf(f, bytes), loss(f, d), if (starts) "" else " No computer can start from this image: it isn’t made for a USB drive." });
        const q = f.question(.{ .title = f.fmt("Write onto {s}?", .{d.name}), .words = words, .yes = "Write", .danger = true, .wide = wide, .can = fits });
        switch (q.said) {
            .nothing => {},
            .no => a.drop(),
            .yes => {
                a.ask = null;
                a.do(f, d, .{ .write = .{ .disk = targetOf(d), .image = path } }, d.name);
            },
        }
    }
    fn askRepair(a: *App, f: *Frame, d: *const Disk, n: usize) void {
        if (n >= d.parts.len) return a.drop();
        const p = &d.parts[n];
        const q = f.question(.{ .title = f.fmt("Repair “{s}”?", .{p.name}), .words = "A repair can lose files that are damaged already. Copy what you need to another disk first, if it still opens.", .yes = "Repair", .wide = wide });
        switch (q.said) {
            .nothing => {},
            .no => a.drop(),
            .yes => {
                a.ask = null;
                a.do(f, d, .{ .repair = p.block }, p.name);
            },
        }
    }
};
