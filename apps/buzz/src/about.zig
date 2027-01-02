//! The Details window: everything there is to know of a file, a folder, a symlink or several files,
//! and who may open them. A small window of its own (`buzz --details PATH...`), so it can stay open
//! beside the others and be closed without them.
//!
//! `About` is the window without a screen: `paint` draws it and notes where everything that can be
//! clicked is (`spots`), which is what `mouse` and `key` go by. What takes a moment to find out
//! comes from threads that a `Subject` keeps count of.

const std = @import("std");
const zui = @import("zui");
const draw_mod = @import("draw.zig");
const facts_mod = @import("facts.zig");
const fs = @import("shared").fs;
const list = @import("list.zig");
const look = @import("look.zig");
const modes = @import("modes.zig");
const places = @import("places.zig");
const rights = @import("rights.zig");
const symbols = @import("shared").signs;
const trash_mod = @import("shared").trash;
const zoom_mod = @import("zoom.zig");
const Icons = @import("icons.zig").Icons;
const Thumbs = @import("thumbs.zig").Thumbs;
const Types = @import("types.zig").Types;

const draw = zui.draw;
const input = zui.input;
const surface = zui.surface;
const sys = zui.os.sys;
const text = zui.text;
const linux = std.os.linux;
const Anim = zui.ui.anim.Anim;
const Color = draw.Color;
const Facts = facts_mod.Facts;
const Gpa = std.mem.Allocator;
const Image = draw.canvas.Image;
const Pair = facts_mod.Pair;
const Rect = draw.Rect;
const Style = text.Style;
const ms = std.time.ns_per_ms;

/// The faces, in the order they are loaded.
pub const roles = [_]text.desktop.Role{ .{ .weight = 430 }, .{ .weight = 450 }, .{ .weight = 550 }, .{ .weight = 570 }, .{ .kind = .mono } };
const nav = 1;
const medium = 2;
const strong = 3;
const mono = 4;

const body: Style = .{ .size = 12.5 };
/// A number that still grows: its digits stay where they are.
const growing: Style = .{ .size = 12.5, .tabular = true };
const small: Style = .{ .size = 12 };
const title: Style = .{ .face = strong, .size = 12.5 };
const link: Style = .{ .face = medium, .size = 12.5 };
const name_style: Style = .{ .face = strong, .size = 14.5, .spacing = -0.1 };
const code: Style = .{ .face = mono, .size = 11.5, .spacing = -0.1 };
const listing: Style = .{ .face = mono, .size = 15 };

pub const width = 352;
const side = 16;
const wide = width - 2 * side;
const bar_h = 36;
const band_h = 164;
const icon_px = 46;
const name_line = 19.6;
const kind_line = 17.5;
const tabs_h = 36;
const page_h = 368;
const row_h: f32 = 25;
const round = draw.canvas.circle_exponent;

const tab_names = [_][]const u8{ "General", "Permissions", "Linux" };

/// What a click does. Two parts of the window that only light up are among them: `who`, a row of
/// the permissions, and `line`, one of the Linux tab.
pub const Hit = union(enum) { close, tab: u2, meta, original, choice: u2, set: u3, run, inside, undo, sum, copy, who: u2, line: u8 };
pub const Spot = struct { r: Rect, hit: Hit };

pub const Want = enum { nothing, close, drag, copy };

/// What is shown, and the threads that look into it. It goes when the window and all of them have
/// let go of it.
const Subject = struct {
    gpa: Gpa,
    arena: std.heap.ArenaAllocator,
    holders: std.atomic.Value(u32) = .init(1),
    facts: Facts,
    /// The same for the threads: the window changes its own when permissions change.
    seen: Facts,
    work: facts_mod.Work,
    /// What was done to the permissions, the last at the end.
    done: std.ArrayList(Step) = .empty,
    walks: bool = false,
    adding: bool = false,

    const Step = union(enum) { few: []const modes.Inside.Was, inside: *modes.Inside };

    fn open(v: *About, paths: []const [:0]const u8) !*Subject {
        const s = try v.gpa.create(Subject);
        errdefer v.gpa.destroy(s);
        s.* = .{ .gpa = v.gpa, .arena = .init(v.gpa), .facts = undefined, .seen = undefined, .work = undefined };
        errdefer s.arena.deinit();
        const a = s.arena.allocator();
        const own = try a.alloc([:0]const u8, paths.len);
        for (paths, own) |p, *o| o.* = try a.dupeSentinel(u8, p, 0);
        s.facts = try facts_mod.look(a, own, v.home, v.types);
        s.seen = s.facts;
        s.seen.all = try a.dupe(facts_mod.One, s.facts.all);
        s.work = .{ .gpa = v.gpa, .env = v.env, .types = v.types, .data = v.data, .config = v.config, .bell = v.bell, .facts = &s.seen, .found = .init(v.gpa) };
        for (s.facts.all) |*o| if (o.is(linux.S.IFDIR)) {
            s.walks = true;
        };
        s.go(.findMore);
        if (s.walks) s.go(.walk);
        return s;
    }

    fn go(s: *Subject, comptime job: enum { findMore, walk, add }) void {
        const run_ = struct {
            fn run_(x: *Subject) void {
                switch (job) {
                    .findMore => x.work.findMore(),
                    .walk => x.work.walk(),
                    .add => x.work.add(),
                }
                x.drop();
            }
        }.run_;
        _ = s.holders.fetchAdd(1, .monotonic);
        const t = std.Thread.spawn(.{ .stack_size = 8 << 20 }, run_, .{s}) catch return s.drop();
        t.detach();
    }
    fn drop(s: *Subject) void {
        if (s.holders.fetchSub(1, .acq_rel) > 1) return;
        s.work.found.deinit();
        s.arena.deinit();
        s.gpa.destroy(s);
    }
    /// The window shows something else, or goes.
    pub fn leave(s: *Subject) void {
        s.work.end();
        // Half a folder changed is no use to anyone: that is finished first.
        for (s.done.items) |*d| if (d.* == .inside) d.inside.deinit();
        s.drop();
    }

    fn first(s: *const Subject) *facts_mod.One {
        return s.facts.first();
    }
    fn what(s: *const Subject) rights.What {
        return .{ .folder = s.first().is(linux.S.IFDIR) and s.facts.kind != .many, .link = s.facts.kind == .link, .many = s.facts.kind == .many };
    }
    /// What `who` may do with all of them; null: it isn't the same for all.
    pub fn common(s: *const Subject, who: usize) ?u3 {
        const bits = rights.part(s.first().mode, who);
        for (s.facts.all) |*o| if (rights.part(o.mode, who) != bits) return null;
        return bits;
    }
    fn anyFolder(s: *const Subject) bool {
        for (s.facts.all) |*o| if (o.is(linux.S.IFDIR)) return true;
        return false;
    }
    fn allRun(s: *const Subject) bool {
        for (s.facts.all) |*o| if (!rights.runs(o.mode)) return false;
        return true;
    }
    /// The job on everything inside, while it goes on.
    pub fn busy(s: *const Subject) ?*modes.Inside {
        const l = s.done.items;
        if (l.len == 0 or l[l.len - 1] != .inside) return null;
        const j = l[l.len - 1].inside;
        return if (j.busy.load(.acquire)) j else null;
    }
};

pub const About = struct {
    gpa: Gpa,
    env: sys.Environ,
    fonts: *text.Fonts,
    renderer: *text.Renderer,
    icons: *Icons,
    types: *const Types,
    home: []const u8,
    data: []const []const u8 = &.{},
    config: []const []const u8 = &.{},
    /// Folders with an icon of their own.
    places: []const places.Place = &.{},
    /// Rung by the threads.
    bell: zui.os.sync.Bell,
    scaled: zui.draw.Fitted,
    /// Null in tests, which may give a `picture`.
    thumbs: ?*Thumbs = null,
    picture: ?Image = null,

    subject: *Subject = undefined,
    /// Its picture, wherever that comes from, and what the last frame was made of.
    frame: std.heap.ArenaAllocator,
    spots: std.ArrayList(Spot) = .empty,

    look: look.Look = .{},
    now: u64 = 1,
    tab: u2 = 0,
    meta: bool = false,
    /// The drop-down that is open, and the line the keys are at.
    menu: ?u2 = null,
    menu_at: ?usize = null,
    pointer: ?[2]f32 = null,
    /// What the keys are at.
    focus: ?Hit = null,
    /// Why something couldn't be done.
    note: []const u8 = "",
    copied: bool = false,
    dirty: bool = true,

    // What moves. Nothing changes its place but the line under the tabs.
    under: [2]Anim = .{ .{}, .{} },
    bold: [3]Anim = @splat(.{}),
    dim: [4]Anim = @splat(.at(1)),
    /// The box under the pointer, coming and going.
    hot: ?Hit = null,
    hot_in: Anim = .{},
    was: ?Hit = null,
    was_out: Anim = .{},
    opened: Anim = .{},
    unfolded: Anim = .{},
    weighed: Anim = .{},

    /// Shows `paths`, in place of what was shown.
    pub fn show(v: *About, paths: []const [:0]const u8) !void {
        v.subject = try .open(v, paths);
        v.begin();
    }
    fn begin(v: *About) void {
        v.meta = false;
        v.unfolded = .{};
        v.weighed = .{};
        v.menu = null;
        v.focus = null;
        v.note = "";
        v.copied = false;
        v.dirty = true;
        for (&v.bold, 0..) |*b, i| b.jump(if (i == v.tab) 1 else 0);
        v.under[1].jump(0);
    }
    pub fn deinit(v: *About) void {
        v.subject.leave();
        v.spots.deinit(v.gpa);
        v.frame.deinit();
        v.scaled.deinit();
    }

    fn long(v: *const About, millis: u64) u64 {
        return if (v.look.still) 0 else millis * ms;
    }
    pub fn moving(v: *const About, now: u64) bool {
        for (v.under ++ v.bold ++ v.dim ++ [_]Anim{ v.hot_in, v.was_out, v.opened, v.unfolded, v.weighed }) |a| if (a.moving(now)) return true;
        return false;
    }

    /// The window's size: as high as what is shown needs, whatever tab it is at.
    pub fn size(v: *const About) [2]u32 {
        return .{ width, @trunc(@ceil(v.top() + page_h)) };
    }
    fn banded(v: *const About) bool {
        const f = &v.subject.facts;
        return f.kind == .file and std.mem.startsWith(u8, f.mime, "image/");
    }
    fn nameLines(v: *const About) f32 {
        var lines: [2][]const u8 = undefined;
        return @floatFromInt(@max(1, text.wrap(v.fonts, name_style, v.subject.facts.name, v.nameRoom(), &lines)));
    }
    fn nameRoom(v: *const About) f32 {
        return if (v.banded()) wide else wide - icon_px - 13;
    }
    /// How high the name and the kind are, without the room around them.
    fn words(v: *const About) f32 {
        return v.nameLines() * name_line + 2 + kind_line;
    }
    /// Where the tabs begin.
    fn tabsAt(v: *const About) f32 {
        const band: f32 = if (v.banded()) band_h else 0;
        return bar_h + band + @ceil(14 + @max(v.words(), @as(f32, if (v.banded()) 0 else icon_px)) + 8);
    }
    fn top(v: *const About) f32 {
        return v.tabsAt() + tabs_h;
    }

    // ── What is done with it ──

    pub fn mouse(v: *About, f: *const input.Frame, now: u64) Want {
        v.now = now;
        const before = v.pointer;
        v.pointer = if (f.surface != 0) .{ f.x, f.y } else null;
        if (!std.meta.eql(before, v.pointer)) {
            if (v.menu != null) if (v.at()) |h| if (h == .set) {
                v.menu_at = v.lineOf(h.set);
            };
            v.point();
        }
        if (!f.pressed(input.pointer.button.left)) return .nothing;
        v.focus = null;
        v.dirty = true;
        const p = v.pointer orelse return .nothing;
        const h = v.at() orelse {
            if (v.menu != null) {
                v.closeMenu();
                return .nothing;
            }
            return if (p[1] < v.tabsAt()) .drag else .nothing;
        };
        // A click beside an open menu only closes it.
        if (v.menu != null and h != .set) {
            const again = h == .choice and h.choice == v.menu.?;
            v.closeMenu();
            if (again or h != .choice and h != .close) return .nothing;
        }
        return v.press(h);
    }

    pub fn key(v: *About, e: *const input.KeyEvent, now: u64) Want {
        v.now = now;
        if (!e.down()) return .nothing;
        const held = e.state == .repeated;
        if (v.menu) |who| {
            const c = v.choicesOf(who);
            const n = c.n;
            switch (e.key) {
                .escape => v.closeMenu(),
                .down => v.menu_at = if (v.menu_at) |i| (i + 1) % n else 0,
                .up => v.menu_at = if (v.menu_at) |i| (i + n - 1) % n else n - 1,
                .enter, .kp_enter, .space => if (!held) if (v.menu_at) |i| {
                    v.focus = .{ .choice = who };
                    return v.press(.{ .set = c.all[i] });
                },
                else => {},
            }
            v.dirty = true;
            return .nothing;
        }
        if (e.is(.w, .{ .ctrl = true }) or e.is(.q, .{ .ctrl = true })) return .close;
        if (e.is(.z, .{ .ctrl = true })) return v.press(.undo);
        if (e.mods.ctrl or e.mods.alt) return .nothing;
        switch (e.key) {
            .escape => if (!held) return .close,
            .left => if (v.tab > 0) return v.press(.{ .tab = v.tab - 1 }),
            .right => if (v.tab < 2) return v.press(.{ .tab = v.tab + 1 }),
            .tab => v.step(e.mods.shift),
            .enter, .kp_enter, .space => if (!held) if (v.focus) |h| {
                const w = v.press(h);
                if (v.menu) |who| v.menu_at = if (v.subject.common(who)) |b| v.lineOf(b) else 0;
                return w;
            },
            else => {},
        }
        return .nothing;
    }
    /// The next thing that can be pressed, or the one before.
    fn step(v: *About, back: bool) void {
        var all: [32]Hit = undefined;
        var n: usize = 0;
        for (v.spots.items) |s| switch (s.hit) {
            .who, .line => {},
            else => if (n < all.len) {
                all[n] = s.hit;
                n += 1;
            },
        };
        if (n == 0) return;
        const here = for (all[0..n], 0..) |h, i| {
            if (v.focus != null and std.meta.eql(h, v.focus.?)) break i;
        } else if (back) 0 else n - 1;
        v.focus = all[if (back) (here + n - 1) % n else (here + 1) % n];
        v.dirty = true;
    }

    pub fn press(v: *About, h: Hit) Want {
        const s = v.subject;
        v.dirty = true;
        if (h != .choice and h != .tab) v.note = "";
        switch (h) {
            .close => return .close,
            .tab => |t| {
                if (t == v.tab) return .nothing;
                v.bold[v.tab].set(0, v.now, v.long(160));
                v.bold[t].set(1, v.now, v.long(160));
                v.tab = t;
                v.note = "";
            },
            .meta => {
                v.meta = !v.meta;
                v.unfolded.set(if (v.meta) 1 else 0, v.now, v.long(150));
            },
            .original => if (s.facts.original) |*o| {
                const next = Subject.open(v, &.{o.path}) catch |err| {
                    v.note = fs.say(err);
                    return .nothing;
                };
                v.subject = next;
                s.leave();
                v.begin();
            },
            .choice => |who| {
                v.menu = who;
                v.menu_at = null;
                v.opened = .{};
                v.opened.set(1, v.now, v.long(95));
            },
            .set => |bits| {
                const who = v.menu orelse return .nothing;
                v.closeMenu();
                v.change(.{ .part = .{ who, bits } });
            },
            .run => v.change(.{ .run = !s.allRun() }),
            .inside => v.inside() catch |err| {
                v.note = fs.say(err);
            },
            .undo => v.undo(),
            .sum => if (!s.adding) {
                s.adding = true;
                s.go(.add);
            },
            .copy => {
                v.copied = true;
                return .copy;
            },
            .who, .line => {},
        }
        return .nothing;
    }

    const Change = union(enum) { part: struct { u2, u3 }, run: bool };
    fn change(v: *About, how: Change) void {
        const s = v.subject;
        if (!s.facts.yours or s.facts.kind == .link or s.busy() != null) return;
        const a = s.arena.allocator();
        var was: std.ArrayList(modes.Inside.Was) = .empty;
        was.ensureTotalCapacity(a, s.facts.all.len) catch return;
        s.done.ensureUnusedCapacity(a, 1) catch return;
        for (s.facts.all) |*o| {
            const now = o.mode & 0o7777;
            const new = switch (how) {
                .run => |on| rights.running(now, on),
                .part => |p| rights.with(now, p[0], if (s.facts.kind == .many and p[1] != 0) p[1] & 6 | @as(u3, if (o.is(linux.S.IFDIR) or rights.runs(now)) 1 else 0) else p[1]),
            };
            if (new == now) continue;
            v.give(o, new);
            if (o.mode & 0o7777 != now) was.appendAssumeCapacity(.{ .path = o.path, .mode = now });
        }
        if (was.items.len > 0) s.done.appendAssumeCapacity(.{ .few = was.items });
    }
    /// Gives `o` the permissions `mode`, and looks what came of it.
    fn give(v: *About, o: *facts_mod.One, mode: u16) void {
        const before = o.mode;
        // Looked at again: something else may be there by now.
        const there = facts_mod.One.at(o.path, false) catch |err| return v.fail(err);
        if (there.is(linux.S.IFLNK) or there.ino != o.ino) return v.fail(error.Changed);
        modes.set(linux.AT.FDCWD, o.path, mode) catch |err| return v.fail(err);
        const now = facts_mod.One.at(o.path, false) catch |err| return v.fail(err);
        o.mode = now.mode;
        o.changed = now.changed;
        if (now.mode == before and mode != before & 0o7777) v.note = "This drive ignores permission changes";
    }
    fn fail(v: *About, err: anyerror) void {
        v.note = switch (err) {
            error.Denied => "Permission denied",
            error.ReadOnly => "This drive is read-only",
            error.NotFound => "Item no longer exists",
            error.Changed => "Item replaced. Reopen Details.",
            else => "Couldn’t change permissions",
        };
    }

    fn inside(v: *About) !void {
        const s = v.subject;
        if (s.facts.kind != .folder or !s.facts.yours or s.busy() != null) return;
        const a = s.arena.allocator();
        try s.done.ensureUnusedCapacity(a, 1);
        const j = try a.create(modes.Inside);
        j.* = .{ .arena = .init(v.gpa), .path = s.first().path, .mode = s.first().mode & 0o777, .bell = v.bell };
        try j.start(false);
        s.done.appendAssumeCapacity(.{ .inside = j });
    }

    fn undo(v: *About) void {
        const s = v.subject;
        if (s.busy() != null) return;
        const last = if (s.done.items.len > 0) s.done.items[s.done.items.len - 1] else return;
        switch (last) {
            .few => |all| {
                for (all) |w| for (s.facts.all) |*o| if (o.path.ptr == w.path.ptr) v.give(o, w.mode);
                _ = s.done.pop();
            },
            .inside => |j| j.start(true) catch {
                v.note = "Couldn’t restore permissions";
            },
        }
    }

    /// After the bell rang.
    pub fn hear(v: *About) void {
        const s = v.subject;
        v.dirty = true;
        if (s.done.items.len > 0) switch (s.done.items[s.done.items.len - 1]) {
            .few => {},
            .inside => |j| if (!j.busy.load(.acquire)) {
                const failed = j.failed.load(.monotonic);
                if (failed > 0) v.note = s.arena.allocator().print("{d} couldn’t be changed", .{failed}) catch "";
                if (j.undone) {
                    j.deinit();
                    _ = s.done.pop();
                }
            },
        };
        s.work.mutex.lock();
        defer s.work.mutex.unlock();
        if (s.walks and s.work.weight.whole) v.weighed.set(1, v.now, v.long(140));
    }

    /// Looks again at what may have changed while the window was behind others.
    pub fn refresh(v: *About) void {
        for (v.subject.facts.all) |*o| {
            const now = facts_mod.One.at(o.path, false) catch continue;
            if (now.ino == o.ino) o.* = now;
        }
        v.dirty = true;
    }

    fn closeMenu(v: *About) void {
        v.menu = null;
        v.menu_at = null;
        v.dirty = true;
        v.point();
    }
    fn choicesOf(v: *const About, who: u2) rights.Choices {
        const s = v.subject;
        if (s.common(who) != null) return rights.choices(s.what(), s.first().mode, who);
        const x: u3 = if (s.allRun()) 1 else 0;
        var c: rights.Choices = .{};
        c.all[0..3].* = .{ 6 | x, 4 | x, 0 };
        return c;
    }
    fn lineOf(v: *const About, bits: u3) ?usize {
        const c = v.choicesOf(v.menu orelse return null);
        return std.mem.findScalar(u3, c.list(), bits);
    }

    // ── What is under the pointer ──

    /// What a click there would do.
    fn at(v: *const About) ?Hit {
        return v.find(false);
    }
    fn find(v: *const About, areas: bool) ?Hit {
        const p = v.pointer orelse return null;
        var n = v.spots.items.len;
        while (n > 0) {
            n -= 1;
            const s = v.spots.items[n];
            if ((s.hit == .who or s.hit == .line) == areas and s.r.contains(p[0], p[1])) return s.hit;
        }
        return null;
    }
    /// Lights up what the pointer is over now.
    fn point(v: *About) void {
        const h: ?Hit = v.at() orelse if (v.menu == null) v.find(true) else null;
        // Only one of the three rows stands out, and while a menu is open it is that one's.
        const who: ?u2 = v.menu orelse if (v.find(true)) |x| (if (x == .who) x.who else null) else null;
        for (&v.dim, 0..) |*d, i| {
            const to: f32 = if (who == null or i == @as(usize, who.?) + 1) 1 else 0.38;
            if (d.to != to) v.dirty = true;
            d.set(to, v.now, v.long(120));
        }
        if (std.meta.eql(h, v.hot)) return;
        v.dirty = true;
        const came = v.hot_in.value(v.now);
        const back = v.was != null and h != null and std.meta.eql(h.?, v.was.?);
        const left = v.was_out.value(v.now);
        v.was = v.hot;
        v.was_out = .at(came);
        v.was_out.set(0, v.now, v.long(120));
        v.hot = h;
        v.hot_in = .at(if (back) left else 0);
        if (h != null) v.hot_in.set(1, v.now, v.long(120));
    }
    /// How much of the box under the pointer shows on `h`.
    fn lit(v: *const About, h: Hit) f32 {
        if (v.hot != null and std.meta.eql(v.hot.?, h)) return v.hot_in.value(v.now);
        if (v.was != null and std.meta.eql(v.was.?, h)) return v.was_out.value(v.now);
        return 0;
    }

    pub fn paint(v: *About, canvas: *draw.Canvas, now: u64) void {
        v.now = now;
        _ = v.frame.reset(.retain_capacity);
        v.spots.clearRetainingCapacity();
        if (v.thumbs) |t| t.begin();
        v.scaled.begin();
        const colors = look.colors(v.look);
        const p: Pen = .{ .v = v, .canvas = canvas, .c = &colors, .a = v.frame.allocator() };
        canvas.clear(canvas.whole(), p.c.canvas);
        p.all() catch {};
        if (v.thumbs) |t| t.end();
        v.scaled.trim();
        // What is under a pointer that lies still may be another thing now.
        v.point();
    }
};

const Pen = struct {
    v: *About,
    canvas: *draw.Canvas,
    c: *const look.Palette,
    /// For words that are only needed until they are drawn.
    a: Gpa,

    // ── Small things ──

    fn long(p: Pen, style: Style, s: []const u8) f32 {
        return text.measure(p.v.fonts, style, s);
    }
    /// Writes `s` with its middle at `y`; returns how wide it is.
    fn write(p: Pen, style: Style, x: f32, y: f32, color: Color, s: []const u8, room: ?f32) f32 {
        return p.v.renderer.drawText(p.canvas, style, x, y - p.v.fonts.get(style.face).lineHeight(style.size) / 2, color, s, room);
    }
    /// The same, ending at `right`; what has no room ends in "…".
    fn end(p: Pen, style: Style, right: f32, y: f32, color: Color, s: []const u8, room: f32) void {
        _ = p.write(style, right - @min(room, p.long(style, s)), y, color, s, room);
    }
    /// Over as many lines as it takes, up to `most`. Returns how many.
    fn block(p: Pen, style: Style, r: Rect, high: f32, comptime most: usize, color: Color, s: []const u8, right: bool) f32 {
        var line: [most][]const u8 = undefined;
        const n = @max(1, text.wrap(p.v.fonts, style, s, r.w, &line));
        for (line[0..n], 0..) |w, i| {
            const x = if (right) r.x + @max(0, r.w - p.long(style, w)) else r.x;
            _ = p.write(style, x, r.y + high * (@as(f32, @floatFromInt(i)) + 0.5), color, w, r.w);
        }
        return @floatFromInt(n);
    }
    /// A path, ending at the right of `r`, over up to four lines that break after a slash where they
    /// can. Returns how many.
    fn path(p: Pen, r: Rect, color: Color, s: []const u8) f32 {
        var rest = s;
        var n: f32 = 0;
        while (true) {
            const last = n == 3 or p.long(body, rest) <= r.w;
            const take = if (last) rest.len else take: {
                const most = @max(1, text.fit(p.v.fonts, body, rest, r.w + p.long(body, "…")).text.len);
                break :take if (std.mem.findScalarLast(u8, rest[1..most], '/')) |i| i + 2 else most;
            };
            p.end(body, r.right(), r.y + 18 * (n + 0.5), color, rest[0..take], r.w);
            rest = rest[take..];
            n += 1;
            if (rest.len == 0) return n;
        }
    }
    fn plate(p: Pen, r: Rect, radius: f32, color: Color) void {
        p.canvas.box(r, .{ .radius = radius, .exponent = round, .fill = color });
    }
    /// A level line one logical pixel thick.
    fn rule(p: Pen, x: f32, y: f32, w: f32, color: Color) void {
        var d = (Rect{ .x = x, .y = y, .w = w, .h = 1 }).snap(p.canvas.scale);
        d.y1 = d.y0 + @as(i32, @trunc(@max(1, p.canvas.scale.factor())));
        p.canvas.fillRect(d, color);
    }
    fn symbol(p: Pen, n: symbols.Name, r: Rect, px: f32, color: Color) void {
        symbols.stroke(p.canvas, n, .{ .x = r.x + (r.w - px) / 2, .y = r.y + (r.h - px) / 2, .w = px, .h = px }, color);
    }
    fn spot(p: Pen, r: Rect, h: Hit) !void {
        try p.v.spots.append(p.v.gpa, .{ .r = r, .hit = h });
    }
    /// Fainter than Buzz's own: this window is small and its rows are close together.
    fn soft(p: Pen) Color {
        return p.c.hover.withAlpha(p.c.hover.a * 0.64);
    }
    fn control(p: Pen) Color {
        return p.c.button.withAlpha(p.c.button.a * 0.83);
    }
    /// The box behind `h` while the pointer is on it, and the ring while the keys are.
    fn under(p: Pen, r: Rect, radius: f32, h: Hit) void {
        const t = p.v.lit(h);
        if (t > 0) p.plate(r, radius, p.soft().withAlpha(p.soft().a * t));
        p.ring(r, radius, h);
    }
    fn ring(p: Pen, r: Rect, radius: f32, h: Hit) void {
        if (p.v.focus) |f| if (std.meta.eql(f, h)) p.canvas.box(r, .{ .radius = radius, .exponent = round, .border = .{ .width = 1.5, .color = p.c.hot } });
    }
    /// Words that can be clicked, with the middle at `y`; returns how wide they are.
    fn button(p: Pen, x: f32, y: f32, s: []const u8, sign: ?symbols.Name, h: Hit) !f32 {
        const lead: f32 = if (sign != null) 20 else 0;
        const w = lead + p.long(link, s);
        const r: Rect = .{ .x = x - 7, .y = y - 11, .w = w + 14, .h = 22 };
        p.under(r, 5, h);
        const color = p.c.hot.withAlpha(0.9 + 0.1 * p.v.lit(h));
        if (sign) |n| p.symbol(n, .{ .x = x, .y = r.y, .w = 14, .h = r.h }, 14, color);
        _ = p.write(link, x + lead, y, color, s, null);
        try p.spot(r, h);
        return w;
    }

    // ── The window ──

    fn all(p: Pen) !void {
        const v = p.v;
        const f = &v.subject.facts;
        // The bar.
        p.canvas.fillRect((Rect{ .w = width, .h = bar_h }).snap(p.canvas.scale), p.c.canvas);
        p.rule(0, bar_h - 1, width, p.c.edge.withAlpha(0.6));
        _ = p.write(link, 15, bar_h / 2, p.c.label, "Details", null);
        const x: Rect = .{ .x = width - 33, .y = 4, .w = 28, .h = 28 };
        p.under(x, 6, .close);
        p.symbol(.close, x, 15, mix(p.c.secondary, p.c.ink, v.lit(.close)));
        try p.spot(x, .close);

        // The picture, or an icon, and the name.
        var y: f32 = bar_h;
        if (v.banded()) {
            p.band(.{ .y = y, .w = width, .h = band_h });
            y += band_h;
        }
        const high = v.tabsAt() - y - 22;
        var left: f32 = side;
        if (!v.banded()) {
            const box: Rect = .{ .x = side, .y = y + 14 + (high - icon_px) / 2, .w = icon_px, .h = icon_px };
            p.icon(box);
            if (f.kind == .link) {
                const b: Rect = .{ .x = box.right() - 17, .y = box.bottom() - 18, .w = 20, .h = 20 };
                p.plate(b.inset(-2), 12, p.c.canvas);
                p.plate(b, 10, p.c.ink);
                p.symbol(.link, b, 11, p.c.canvas);
            }
            left = box.right() + 13;
        }
        const from = y + 14 + (high - v.words()) / 2;
        const n = p.block(name_style, .{ .x = left, .y = from, .w = v.nameRoom() }, name_line, 2, p.c.ink, f.name, false);
        _ = p.write(body, left, from + n * name_line + 2 + kind_line / 2.0, p.c.secondary, f.kind_words, v.nameRoom());

        try p.tabs(v.tabsAt());
        const page: Rect = .{ .x = side, .y = v.top(), .w = wide, .h = page_h };
        switch (v.tab) {
            0 => try p.general(page),
            1 => try p.permissions(page),
            else => try p.system(page),
        }
    }

    fn band(p: Pen, r: Rect) void {
        const v = p.v;
        const d = r.snap(p.canvas.scale);
        p.canvas.fillRect(d, p.c.rail);
        const one = v.subject.first();
        const w: f32 = @floatFromInt(d.width());
        const h: f32 = @floatFromInt(d.height());
        const whole: ?[2]u32 = p.shape();
        const image = v.picture orelse image: {
            const t = v.thumbs orelse return;
            // So large that it fills the band both ways, once its shape is known.
            const px = if (whole) |s| px: {
                const a: f32 = @floatFromInt(s[0]);
                const b: f32 = @floatFromInt(s[1]);
                break :px @max(a, b) * @min(1, @max(w / a, h / b));
            } else 1.5 * w;
            break :image t.get(one.path, one.modified, one.size, @trunc(@ceil(@min(px, 4096)))) orelse {
                if (t.hopeless(one.path, one.modified, one.size)) p.icon(.{ .x = r.x + (r.w - icon_px) / 2, .y = r.y + (r.h - icon_px) / 2, .w = icon_px, .h = icon_px });
                return;
            };
        };
        const s = whole orelse .{ image.width, image.height };
        // A small one is shown as it is, not blown up.
        if (@as(f32, @floatFromInt(s[0])) < w or @as(f32, @floatFromInt(s[1])) < h) {
            const k = @min(@min(1, w / @as(f32, @floatFromInt(s[0]))), h / @as(f32, @floatFromInt(s[1])));
            const iw = @max(1, @round(@as(f32, @floatFromInt(s[0])) * k));
            const ih = @max(1, @round(@as(f32, @floatFromInt(s[1])) * k));
            const x = d.x0 + @as(i32, @trunc((w - iw) / 2));
            const y = d.y0 + @as(i32, @trunc((h - ih) / 2));
            return p.place(image, .{ .x0 = x, .y0 = y, .x1 = x + @as(i32, @trunc(iw)), .y1 = y + @as(i32, @trunc(ih)) });
        }
        p.place(image, d);
    }
    fn place(p: Pen, image: Image, d: draw.DeviceRect) void {
        const k = p.canvas.scale.factor();
        const r: Rect = .{ .x = @as(f32, @floatFromInt(d.x0)) / k, .y = @as(f32, @floatFromInt(d.y0)) / k, .w = @as(f32, @floatFromInt(d.width())) / k, .h = @as(f32, @floatFromInt(d.height())) / k };
        p.canvas.image(r, 0, round, draw_mod.filling(&p.v.scaled, image, d), 1);
        p.canvas.box(r, .{ .border = p.c.outline() });
    }
    /// How wide and high the picture is in its file.
    fn shape(p: Pen) ?[2]u32 {
        const one = p.v.subject.first();
        if (p.v.picture) |i| return .{ i.width, i.height };
        return (p.v.thumbs orelse return null).shape(one.path, one.modified, one.size);
    }

    fn icon(p: Pen, r: Rect) void {
        const v = p.v;
        const f = &v.subject.facts;
        var buf: [256]u8 = undefined;
        const names: [4][]const u8 = names: {
            const o = if (f.kind == .link) (if (f.original) |*o| o else break :names .{ "unknown", "text-x-generic", "", "" }) else f.first();
            const folders = if (f.kind == .many) std.mem.eql(u8, f.mime, "inode/directory") else o.is(linux.S.IFDIR);
            if (folders) {
                if (f.kind != .many) for (v.places) |x| if (std.mem.eql(u8, x.path, o.path) and x.icon.len > 0) break :names .{ x.icon[0], "folder", "", "" };
                break :names .{ "folder", "inode-directory", "", "" };
            }
            if (f.kind == .many) {
                const media = std.mem.sliceTo(f.mime, '/');
                // Several of one kind are that kind; others are just files.
                var kinds = std.mem.tokenizeSequence(u8, f.mime, ", ");
                while (kinds.next()) |k| if (!std.mem.eql(u8, std.mem.sliceTo(k, '/'), media)) break :names .{ "text-x-generic", "", "", "" };
                break :names .{ std.fmt.bufPrint(&buf, "{s}-x-generic", .{media}) catch "", "text-x-generic", "", "" };
            }
            break :names v.types.iconNames(facts_mod.mimeOf(v.types, o), &buf);
        };
        const px: u32 = @trunc(@max(1, @round(r.w * p.canvas.scale.factor())));
        const s = p.canvas.scale;
        const k = s.factor();
        const side_: f32 = @as(f32, @floatFromInt(px)) / k;
        if (v.icons.get(&names, px)) |image| return p.canvas.image(.{ .x = s.snap(r.x) / k, .y = s.snap(r.y) / k, .w = side_, .h = side_ }, 0, round, image, 1);
        p.symbol(if (std.mem.startsWith(u8, names[0], "folder")) .folder else .documents, r, r.w, p.c.secondary);
    }

    fn tabs(p: Pen, y: f32) !void {
        const v = p.v;
        p.rule(0, y + tabs_h - 1, width, p.c.edge.withAlpha(0.75));
        const w: f32 = @as(f32, wide) / 3;
        for (tab_names, 0..) |s, i| {
            const h: Hit = .{ .tab = @intCast(i) };
            const r: Rect = .{ .x = side + w * @as(f32, @floatFromInt(i)), .y = y, .w = w, .h = tabs_h - 1 };
            const box: Rect = .{ .x = r.x + 4, .y = r.y + 2, .w = r.w - 8, .h = r.h - 7 };
            if (v.tab == i) p.ring(box, 5, h) else p.under(box, 5, h);
            const t = v.bold[i].value(v.now);
            const mid = r.x + r.w / 2;
            p.weigh(mid, r.y + r.h / 2, mix(mix(p.c.secondary, p.c.label, v.lit(h)), p.c.ink, t), s, t);
            try p.spot(r, h);
            // As wide as the word is when it is bold.
            if (v.tab == i) {
                const long_ = @ceil(p.long(title, s));
                const dur: u64 = if (v.under[1].to == 0) 0 else v.long(180);
                v.under[0].set(@round(mid - long_ / 2), v.now, dur);
                v.under[1].set(long_, v.now, dur);
            }
        }
        p.plate(.{ .x = v.under[0].value(v.now), .y = y + tabs_h - 2, .w = v.under[1].value(v.now), .h = 2 }, 1, p.c.hot);
    }
    /// A word around `mid` that is `t` of the way from light to bold. Both are drawn, each spread to
    /// the width it has on the way, so its letters grow where they are.
    fn weigh(p: Pen, mid: f32, y: f32, color: Color, s: []const u8, t: f32) void {
        const light: Style = .{ .face = nav, .size = 12.5 };
        if (t <= 0) return p.centered(light, mid, y, color, s);
        if (t >= 1) return p.centered(title, mid, y, color, s);
        const a = p.long(light, s);
        const b = p.long(title, s);
        const n: f32 = @floatFromInt(s.len);
        var one = light;
        var two = title;
        one.spacing = (b - a) * t / n;
        two.spacing = (a - b) * (1 - t) / n;
        const t2 = t * t;
        p.centered(one, mid, y, color.withAlpha(color.a * (1 - t2 * t2)), s);
        p.centered(two, mid, y, color.withAlpha(color.a * t), s);
    }
    fn centered(p: Pen, style: Style, mid: f32, y: f32, color: Color, s: []const u8) void {
        _ = p.write(style, mid - p.long(style, s) / 2, y, color, s, null);
    }

    // ── General ──

    fn row(p: Pen, r: Rect, y: *f32, name: []const u8, value: []const u8, more: []const u8, color: Color) void {
        const mid = y.* + row_h / 2;
        const from = p.write(body, r.x, mid, p.c.secondary, name, null) + 16;
        var right = r.right();
        if (more.len > 0) {
            const w = p.long(small, more);
            _ = p.write(small, right - w, mid, p.c.faint, more, null);
            right -= w + 5;
        }
        p.end(if (std.meta.eql(color, p.c.ink)) body else growing, right, mid, color, value, right - r.x - from);
        y.* += row_h;
    }
    fn cut(p: Pen, r: Rect, y: *f32) void {
        p.rule(r.x, y.* + 8, r.w, p.c.edge.withAlpha(0.75));
        y.* += 17;
    }

    fn general(p: Pen, r: Rect) !void {
        const v = p.v;
        const s = v.subject;
        const f = &s.facts;
        const one = s.first();
        const a = p.a;
        const ink = p.c.ink;
        s.work.mutex.lock();
        const weight = s.work.weight;
        const more = s.work.more;
        s.work.mutex.unlock();
        var buf: [32]u8 = undefined;
        var y = r.y + 13;
        const now: i64 = @intCast(sys.wallNs() / std.time.ns_per_s);
        if (f.kind == .link) {
            const from = p.write(body, r.x, y + row_h / 2, p.c.secondary, "Points to", null) + 16;
            y += 3.5 + 18 * p.path(.{ .x = r.x + from, .y = y + 3.5, .w = r.w - from }, ink, f.target) + 3.5;
            p.row(r, &y, "Target", if (f.original) |*o| (if (o.is(linux.S.IFDIR)) "Found" else try a.print("Found, {s}", .{list.size(&buf, o.size)})) else "Missing", "", ink);
        } else {
            const size: [2]u64 = if (s.walks) .{ weight.size, weight.blocks } else f.total();
            // Until all of it is counted the number still grows.
            const color = if (s.walks and !weight.whole) p.c.secondary else ink;
            const least: []const u8 = if (weight.shut > 0) "At least " else "";
            // Under a thousand they are the size.
            const bytes = if (s.walks and size[0] >= 1000) "" else try a.print("{s} byte{s}", .{ try facts_mod.number(a, size[0]), if (size[0] == 1) "" else "s" });
            if (size[0] < 1000) p.row(r, &y, "Size", bytes, "", color) else p.row(r, &y, "Size", try a.print("{s}{s}", .{ least, list.size(&buf, size[0]) }), bytes, color);
            p.row(r, &y, "Size on disk", try a.print("{s}{s}", .{ least, list.size(&buf, size[1]) }), "", color);
            if (s.walks) {
                p.row(r, &y, "Contains", try a.print("{s} file{s}, {s} folder{s}", .{ try facts_mod.number(a, weight.files), if (weight.files == 1) "" else "s", try facts_mod.number(a, weight.folders), if (weight.folders == 1) "" else "s" }), "", color);
            } else if (f.kind == .many) p.row(r, &y, "Contains", f.contains, "", ink);
            if (f.free) |n| p.row(r, &y, "Free space", list.size(&buf, n), "", ink);
            if (f.kind == .file) try p.kindRows(r, &y, more);
        }
        p.row(r, &y, "Location", f.where, "", ink);
        if (f.kind == .many) {
            var span: [2]i64 = .{ one.modified, one.modified };
            for (f.all) |*o| span = .{ @min(span[0], o.modified), @max(span[1], o.modified) };
            p.row(r, &y, "Modified", try spread(a, span, now), "", ink);
        } else {
            if (one.created) |t| p.row(r, &y, "Created", try facts_mod.moment(a, t, now), "", ink);
            p.row(r, &y, "Modified", try facts_mod.moment(a, one.modified, now), "", ink);
        }

        if (f.kind == .link) {
            p.cut(r, &y);
            if (f.original == null) {
                _ = p.block(body, .{ .x = r.x, .y = y + 4, .w = r.w }, 19, 3, p.c.secondary, "Buzz can’t reach the target of this link. Check the path above.", false);
            } else _ = try p.button(r.x, y + 15, "Show target details", null, .original);
        } else if (f.media) {
            p.cut(r, &y);
            try p.metadata(r, y, more);
        } else if (f.kind == .folder and weight.whole and weight.size > 0) p.space(r, &y, &weight);
    }

    /// The rows only files of this kind have. They are there from the start, so nothing moves when
    /// what is in them is found out.
    fn kindRows(p: Pen, r: Rect, y: *f32, more: ?facts_mod.More) !void {
        const f = &p.v.subject.facts;
        const starts = std.mem.startsWith;
        const names: []const []const u8 = if (starts(u8, f.mime, "video/")) &.{ "Length", "Dimensions", "Format" } else if (starts(u8, f.mime, "audio/")) &.{ "Length", "Quality" } else if (starts(u8, f.mime, "text/")) &.{"Lines"} else &.{};
        if (more) |m| {
            for (m.about) |x| p.row(r, y, x[0], x[1], "", p.c.ink);
        } else for (names) |n| p.row(r, y, n, "", "", p.c.ink);
        if (f.media and starts(u8, f.mime, "image/")) {
            if (p.shape()) |s| p.row(r, y, "Dimensions", try p.a.print("{d} × {d}", .{ s[0], s[1] }), "", p.c.ink) else if (p.v.thumbs == null or !p.v.thumbs.?.hopeless(f.first().path, f.first().modified, f.first().size)) p.row(r, y, "Dimensions", "", "", p.c.ink);
        }
        if (isProgram(f.mime)) {
            if (more == null or more.?.package.len > 0) p.row(r, y, "Package", if (more) |m| m.package else "", "", p.c.ink);
        } else p.row(r, y, "Opens with", if (more) |m| (if (m.opens.len > 0) m.opens else "None") else "", "", p.c.ink);
    }

    fn metadata(p: Pen, r: Rect, y: f32, more: ?facts_mod.More) !void {
        const v = p.v;
        const pairs: []const Pair = if (more) |m| m.meta else &.{};
        const box: Rect = .{ .x = r.x - 8, .y = y - 1, .w = r.w + 16, .h = 27 };
        const mid = box.y + box.h / 2;
        if (pairs.len == 0) {
            // It may be there but isn't known yet: that says nothing.
            const pale = p.c.secondary.withAlpha(0.55);
            _ = p.write(body, r.x, mid, pale, "Metadata", null);
            if (more != null) p.end(body, r.right(), mid, pale, "None", r.w);
            return;
        }
        p.under(box, 5, .meta);
        _ = p.write(title, r.x, mid, p.c.ink, "Metadata", null);
        const t = v.unfolded.value(v.now);
        symbols.chevron(p.canvas, .{ .x = r.right() - 13, .y = mid - 6.5, .w = 13, .h = 13 }, t, p.c.secondary);
        try p.spot(box, .meta);
        if (!v.meta) return;
        var at = box.bottom() + 2;
        for (pairs) |x| {
            const mid_ = at + row_h / 2;
            const from = p.write(body, r.x, mid_, p.c.secondary.withAlpha(t), x[0], null) + 16;
            p.end(body, r.right(), mid_, p.c.ink.withAlpha(t), x[1], r.w - from);
            at += row_h;
        }
    }

    fn space(p: Pen, r: Rect, y: *f32, w: *const facts_mod.Weight) void {
        const t = p.v.weighed.value(p.v.now);
        p.cut(r, y);
        _ = p.write(title, r.x, y.* + row_h / 2, p.c.ink.withAlpha(t), "Space by file type", null);
        y.* += row_h;
        var parts: [4]facts_mod.Weight.Part = undefined;
        var buf: [32]u8 = undefined;
        for (w.parts(&parts)) |x| {
            const mid = y.* + row_h / 2;
            _ = p.write(body, r.x, mid, p.c.secondary.withAlpha(t), x.sort.words(), null);
            p.end(body, r.right(), mid, p.c.ink.withAlpha(t), list.size(&buf, x.size), 60);
            const track: Rect = .{ .x = r.right() - 52 - 16 - 132, .y = mid - 2, .w = 132, .h = 4 };
            p.plate(track, 2, p.control().withAlpha(p.control().a * t));
            const part = @as(f32, @floatFromInt(x.size)) / @as(f32, @floatFromInt(@max(1, w.size)));
            p.plate(.{ .x = track.x, .y = track.y, .w = @max(4, track.w * part), .h = 4 }, 2, p.c.cool.withAlpha(0.9 * t));
            y.* += row_h;
        }
    }

    // ── Permissions ──

    fn permissions(p: Pen, r: Rect) !void {
        const v = p.v;
        const s = v.subject;
        const f = &s.facts;
        const one = s.first();
        const w = s.what();
        var y = r.y + 14;
        try p.letters(r.x, y + 10.5);
        y += 28;
        if (f.kind == .link) {
            _ = p.write(body, r.x, y + 9.5, p.c.label, "The link uses its target’s permissions.", r.w);
            _ = p.write(body, r.x, y + 28.5, p.c.label, if (f.original == null) "Buzz can’t reach the target." else "Open the target’s details to review access.", r.w);
            if (f.original != null) _ = try p.button(r.x, y + 63, "Show target details", null, .original);
            return;
        }
        var buf: [256]u8 = undefined;
        const owner: ?[]const u8 = if (f.yours) null else if (one.uid == 0) "an administrator" else if (std.mem.eql(u8, f.owner, "nobody")) "its owner" else f.owner;
        const say = if (f.mode()) |m| rights.say(&buf, w, m, f.you, owner) else if (f.yours) "Permissions vary across this selection." else "Permissions vary across this selection.\nOnly an administrator can edit them.";
        var parts = std.mem.splitScalar(u8, say, '\n');
        while (parts.next()) |x| y += 19 * p.block(body, .{ .x = r.x, .y = y, .w = r.w }, 19, 2, p.c.label, x, false);
        y += 7;

        var from: [3]Rect = undefined;
        for (0..3) |i| {
            const who: u2 = @intCast(i);
            const mid = y + 22;
            try p.spot(.{ .x = r.x, .y = y, .w = r.w, .h = 44 }, .{ .who = who });
            p.symbol(([_]symbols.Name{ .person, .people, .globe })[i], .{ .x = r.x, .y = y, .w = 16, .h = 44 }, 16, p.c.secondary);
            const x = r.x + 30;
            const box: Rect = .{ .x = r.right() - 128, .y = mid - 14.5, .w = 128, .h = 29 };
            const names: [2][]const u8 = switch (i) {
                0 => .{ if (one.uid == linux.geteuid()) try p.a.print("{s} (you)", .{f.owner}) else f.owner, try p.a.print("Owner, ID {d}", .{one.uid}) },
                1 => .{ f.group, try p.a.print("Group, ID {d}", .{one.gid}) },
                else => .{ "Others", "Everyone else" },
            };
            _ = p.write(body, x, mid - 8, p.c.ink, names[0], box.x - x - 10);
            _ = p.write(small, x, mid + 8.5, p.c.secondary, names[1], box.x - x - 10);
            const level = if (s.common(who)) |b| rights.level(w, b) else "Different";
            if (f.yours) {
                const h: Hit = .{ .choice = who };
                const open = v.menu == who;
                p.plate(box, 6, if (open) p.c.picked else p.control());
                if (open) p.ring(box, 6, h) else p.under(box, 6, h);
                _ = p.write(body, box.x + 12, mid, p.c.ink, level, 96);
                p.symbol(.expand, .{ .x = box.right() - 21, .y = box.y, .w = 12, .h = box.h }, 12, p.c.secondary);
                try p.spot(box, h);
            } else p.end(body, r.right(), mid, p.c.label, level, 128);
            from[i] = box;
            y += 44;
        }

        if (!s.anyFolder()) {
            const on = s.allRun();
            const box: Rect = .{ .x = r.x, .y = y, .w = r.w, .h = 36 };
            const mid = y + 18;
            const alpha: f32 = if (f.yours) 1 else 0.6;
            _ = p.write(body, r.x, mid, p.c.ink, "Can run as a program", null);
            const track: Rect = .{ .x = r.right() - 32, .y = mid - 9, .w = 32, .h = 18 };
            p.plate(track, 9, if (on) p.c.hot.withAlpha(alpha) else p.control().withAlpha(p.control().a * alpha));
            p.plate(.{ .x = track.x + @as(f32, if (on) 16.5 else 2.5), .y = track.y + 2.5, .w = 13, .h = 13 }, 6.5, if (on) p.c.canvas else p.c.secondary.withAlpha(alpha));
            if (f.yours) {
                p.ring(track.inset(-2.5), 11, .run);
                try p.spot(box, .run);
            }
        }
        try p.foot(r);
        if (v.menu) |who| try p.menu(r, from[who], who);
    }

    /// The line exactly as `ls -l` prints it, and the number.
    fn letters(p: Pen, x0: f32, mid: f32) !void {
        const v = p.v;
        const s = v.subject;
        const f = &s.facts;
        const one = s.first();
        const ink = p.c.ink;
        var x = x0;
        const dim = struct {
            fn dim(q: Pen, c: Color, i: usize) Color {
                return c.withAlpha(c.a * q.v.dim[i].value(q.v.now));
            }
        }.dim;
        const kind: []const u8 = switch (one.mode & linux.S.IFMT) {
            linux.S.IFDIR => "d",
            linux.S.IFLNK => "l",
            linux.S.IFIFO => "p",
            linux.S.IFSOCK => "s",
            linux.S.IFCHR => "c",
            linux.S.IFBLK => "b",
            else => "-",
        };
        const same = for (f.all) |*o| {
            if (o.mode & linux.S.IFMT != one.mode & linux.S.IFMT) break false;
        } else true;
        x += p.write(listing, x, mid, dim(p, ink, 0), if (same) kind else "?", null);
        for (0..3) |i| {
            const three = rights.lettersOf(one.mode, i);
            x += p.write(listing, x, mid, dim(p, ink, i + 1), if (s.common(i) != null) &three else "???", null);
        }
        const mark: []const u8 = if (f.extra.len > 0) "+" else if (f.label.len > 0) "." else "";
        if (mark.len > 0) x += p.write(listing, x, mid, dim(p, ink, 0), mark, null);
        const m = f.mode() orelse return;
        p.canvas.fillRect((Rect{ .x = x + 13, .y = mid - 8, .w = 1, .h = 16 }).snap(p.canvas.scale), dim(p, p.c.edge, 0));
        _ = p.write(listing, x + 27, mid, dim(p, ink, 0), try p.a.print("{o:0>3}", .{m}), null);
    }

    fn foot(p: Pen, r: Rect) !void {
        const v = p.v;
        const s = v.subject;
        const mid = r.bottom() - 9 - 14;
        var right = r.right();
        const last: ?Subject.Step = if (s.done.items.len > 0) s.done.items[s.done.items.len - 1] else null;
        var says: []const u8 = "";
        if (last) |l| if (s.busy()) |j| {
            const n = try facts_mod.number(p.a, j.count.load(.monotonic));
            says = try p.a.print("{s} {s}…", .{ if (j.undone) "Changing back" else "Changing", n });
        } else {
            const undo_w = 20 + p.long(link, "Undo");
            _ = try p.button(right - undo_w, mid, "Undo", .restore, .undo);
            right -= undo_w + 18;
            switch (l) {
                .few => |was| {
                    const same = for (was) |w| {
                        if (w.mode != was[0].mode) break false;
                    } else was.len == s.facts.all.len;
                    says = if (same) try p.a.print("Before: {o:0>3}", .{was[0].mode}) else try p.a.print("Changed {d} file{s}", .{ was.len, if (was.len == 1) "" else "s" });
                    if (s.facts.kind == .folder and v.note.len == 0) {
                        const apply = "Apply to everything inside";
                        const w = p.long(link, apply);
                        _ = try p.button(right - w, mid, apply, null, .inside);
                        right -= w + 18;
                    }
                },
                .inside => |j| {
                    const n = j.count.load(.monotonic);
                    says = if (n == 0) "Permissions already matched" else try p.a.print("Changed {s} item{s}", .{ try facts_mod.number(p.a, n), if (n == 1) "" else "s" });
                },
            }
        };
        if (v.note.len > 0) says = v.note;
        _ = p.write(small, r.x, mid, if (v.note.len > 0) p.c.ink else p.c.secondary, says, right - r.x);
    }

    fn menu(p: Pen, page: Rect, from: Rect, who: u2) !void {
        const v = p.v;
        const c = p.c;
        const choices = v.choicesOf(who);
        const n: f32 = @floatFromInt(choices.n);
        const h = 10 + 28 * n + 4 * (n - 1);
        const below = from.bottom() + 4;
        const box: Rect = .{ .x = page.right() - 206, .y = if (below + h > page.bottom() - 4) from.y - h - 4 else below, .w = 206, .h = h };
        const t = 0.4 + 0.6 * v.opened.value(v.now);
        p.canvas.shadow(box, 8, round, .{ .blur = 18, .dy = 5, .color = c.shadow.withAlpha(c.shadow.a * t) });
        p.canvas.box(box, .{ .radius = 8, .exponent = round, .fill = c.popup.withAlpha(t), .border = c.raised(t) });
        const now = v.subject.common(who);
        for (choices.list(), 0..) |bits, i| {
            const r: Rect = .{ .x = box.x + 5, .y = box.y + 5 + 32 * @as(f32, @floatFromInt(i)), .w = box.w - 10, .h = 28 };
            const mid = r.y + 14;
            const is = now == bits;
            if (is) {
                p.plate(r, 5, c.picked.withAlpha(t));
                p.plate(.{ .x = r.x, .y = r.y + 6, .w = 2, .h = 16 }, 1, c.hot.withAlpha(t));
            } else if (v.menu_at == i) p.plate(r, 5, p.soft());
            if (is and v.menu_at == i) p.plate(r, 5, p.soft());
            _ = p.write(body, r.x + 12, mid, c.ink.withAlpha(t), rights.level(v.subject.what(), bits), null);
            const three = rights.letters(bits);
            p.end(code, r.right() - 9, mid, c.secondary.withAlpha(t), try p.a.print("{s} {d}", .{ &three, bits }), 80);
            try p.spot(r, .{ .set = bits });
        }
    }

    // ── Linux ──

    fn system(p: Pen, r: Rect) !void {
        const v = p.v;
        const s = v.subject;
        const f = &s.facts;
        const one = s.first();
        const a = p.a;
        const now: i64 = @intCast(sys.wallNs() / std.time.ns_per_s);
        s.work.mutex.lock();
        const more = s.work.more;
        const sum = s.work.sum;
        const failed = s.work.failed;
        const read = s.work.read;
        s.work.mutex.unlock();
        const many = f.kind == .many;
        var span: [2]i64 = .{ one.changed, one.changed };
        for (f.all) |*o| span = .{ @min(span[0], o.changed), @max(span[1], o.changed) };
        const Line = struct { []const u8, ?[]const u8, []const u8 };
        const lines = [_]Line{
            .{ "MIME type", f.mime, "Apps use this identifier to choose how to open a file." },
            .{ "Last change", if (many) try spread(a, span, now) else try facts_mod.moment(a, one.changed, now), "When the contents or metadata last changed, including permissions (ctime)." },
            .{ "Inode", if (many) null else try a.print("{d}", .{one.ino}), "This number identifies the item within its file system." },
            .{ "Hard links", if (many) null else try a.print("{d}", .{one.links}), "The number of directory entries that refer to this inode." },
            .{ "Mount", f.partition, "The device or source and the folder where it’s mounted." },
            .{ "File system", f.system, "The file system type and any compression or read-only mount settings." },
            .{ "Access list", f.extra, "Permissions for named users and groups in the access control list (ACL)." },
            .{ "Attributes", f.attributes, "File system flags can restrict changes or control how data is stored." },
            .{ "SELinux label", f.label, "SELinux uses this label to decide which programs can access the item." },
            .{ "Package", if (many) null else if (more) |m| m.package else " ", "The installed package that supplied this file." },
        };
        var y = r.y + 13;
        var tell: []const u8 = "Hover over a row for an explanation.";
        for (lines, 0..) |l, i| {
            const value = l[1] orelse continue;
            const h: Hit = .{ .line = @intCast(i) };
            if (try p.lineRow(r, y, h, l[0])) tell = l[2];
            const from = p.long(body, l[0]) + 16;
            p.end(body, r.right(), y + row_h / 2, p.c.ink, if (value.len > 0) value else "None", r.w - from);
            y += row_h;
        }
        if (f.kind == .file and one.is(linux.S.IFREG)) {
            const mid = y + row_h / 2;
            if (try p.lineRow(r, y, .{ .line = lines.len }, "SHA-256")) tell = "Compare this checksum with the one published for your download.";
            if (sum) |x| {
                const says = if (v.copied) "Copied" else "Copy";
                const w = p.long(link, says);
                _ = try p.button(r.right() - w, mid, says, null, .copy);
                p.end(code, r.right() - w - 12, mid, p.c.secondary, try a.print("{s}…{s}", .{ x[0..10], x[58..] }), 180);
            } else if (failed) {
                p.end(body, r.right(), mid, p.c.ink, "This file can’t be read", 200);
            } else if (s.adding) {
                p.end(body, r.right(), mid, p.c.secondary, try a.print("{d} %", .{@min(99, read * 100 / @max(1, one.size))}), 60);
            } else _ = try p.button(r.right() - p.long(link, "Calculate"), mid, "Calculate", null, .sum);
        }
        _ = p.block(small, .{ .x = r.x, .y = r.bottom() - 46, .w = r.w }, 17, 2, p.c.secondary, tell, false);
    }
    /// A line of the Linux tab without its value. True while the pointer is on it.
    fn lineRow(p: Pen, r: Rect, y: f32, h: Hit, name: []const u8) !bool {
        const box: Rect = .{ .x = r.x - 8, .y = y, .w = r.w + 16, .h = row_h };
        const here = if (p.v.pointer) |q| box.contains(q[0], q[1]) and p.v.menu == null else false;
        if (here) p.plate(box, 5, p.soft());
        _ = p.write(body, r.x, y + row_h / 2, if (here) p.c.label else p.c.secondary, name, null);
        try p.spot(box, h);
        return here;
    }
};

/// The window on the screen.
pub const Window = struct {
    v: *About,
    display: *surface.Display,
    seat: *input.Seat,
    clip: *input.Clipboard,
    top: surface.Toplevel = undefined,
    chrome: surface.Chrome = .{ .outline = null },
    look: zui.dbus.look.Follow = .{},
    looked: ?usize = null,
    news: usize = 0,
    arrivals: ?usize = null,
    /// As large as Buzz's other windows are drawn (zoom.zig).
    zoom: f32 = 1,
    closing: bool = false,
    /// Nothing has been drawn yet.
    fresh: bool = true,

    /// The window's size on the screen.
    fn size(w: *const Window) [2]u32 {
        const s = w.v.size();
        return .{ zoomed(s[0], w.zoom), zoomed(s[1], w.zoom) };
    }
    fn zoomed(n: u32, zoom: f32) u32 {
        return @trunc(@ceil(@as(f32, @floatFromInt(n)) * zoom - 0.001));
    }
    pub fn open(w: *Window) !void {
        const s = w.size();
        try w.top.init(w.display, .{ .title = w.title(), .app_id = "buzz", .size = s, .min_size = s, .max_size = s, .decorations = .client, .surface = .{ .format = .argb8888 } });
    }
    fn title(w: *const Window) []const u8 {
        return w.v.subject.facts.name;
    }

    pub fn handle(w: *Window, msg: zui.wl.Message) !void {
        _ = try w.display.handle(msg);
        if (try w.top.handle(msg)) |event| switch (event) {
            .close => w.closing = true,
            else => {},
        };
        try w.clip.handle(msg);
        if (try w.seat.handle(msg)) |event| try w.take(event);
    }

    pub fn take(w: *Window, event: input.Event) !void {
        const now = sys.monoNs();
        const v = w.v;
        const shown = v.subject;
        const want: Want = switch (event) {
            .key => |*e| v.key(e, now),
            .pointer => |*f| want: {
                var g = f.*;
                g.x /= w.zoom;
                g.y /= w.zoom;
                _ = try w.seat.setCursor(.default);
                break :want v.mouse(&g, now);
            },
            .focus => |x| want: {
                if (x.in) v.refresh();
                break :want .nothing;
            },
            else => .nothing,
        };
        switch (want) {
            .nothing => {},
            .close => w.closing = true,
            .drag => try w.top.move(w.seat.id, w.seat.lastSerial()),
            .copy => {
                shown.work.mutex.lock();
                const sum = shown.work.sum;
                shown.work.mutex.unlock();
                if (sum) |*s| w.clip.copy(.{ .text = s }, w.seat.lastSerial()) catch {};
            },
        }
        // The original has another name, and may need more room.
        if (v.subject != shown) {
            const s = w.size();
            try w.top.setMinSize(s);
            try w.top.setMaxSize(s);
            _ = w.top.resizeTo(s);
            try w.top.setTitle(w.title());
        }
    }

    pub fn update(w: *Window, loop: *surface.Loop) !void {
        if (w.closing) return loop.stop();
        const v = w.v;
        const now = sys.monoNs();
        v.now = now;
        if (loop.ready(w.news) != 0 and v.bell.take()) v.hear();
        if (w.arrivals) |i| if (loop.ready(i) != 0 and v.thumbs.?.take()) {
            v.dirty = true;
        };
        if (w.looked) |i| if (loop.ready(i) != 0 and w.look.again()) {
            v.look = w.look.now;
            v.dirty = true;
        };
        const s = &w.top.surface;
        _ = s.check(now);
        while (w.seat.repeat(now)) |event| try w.take(event);
        w.clip.step(now);
        try w.chrome.markOpaque(&w.top, true);
        if (v.dirty or v.moving(now)) s.damageAll();
        v.dirty = false;
        if (w.top.wantsFrame()) if (try w.top.begin()) |frame| {
            var canvas = frame.canvas();
            canvas.scale = zoom_mod.scaled(frame.scale, w.zoom);
            v.paint(&canvas, now);
            w.chrome.finish(&w.top, frame.pixels, frame.width, frame.height, frame.scale, &.{draw.DeviceRect.whole(frame.width, frame.height)});
            try w.top.present(&frame);
            if (w.fresh) {
                w.fresh = false;
                w.display.flush() catch {};
                v.icons.keepFirst();
            }
            // What moved gets one more frame, to land exactly where it is going.
            if (v.moving(now) or v.dirty) s.damageAll();
            v.dirty = false;
        };
        loop.wakeAt(w.seat.deadline());
        loop.wakeAt(s.deadline());
    }
};

/// What the window needs of Buzz's start.
pub const Start = struct {
    gpa: Gpa,
    env: sys.Environ,
    desk: zui.dbus.look.Follow,
    home: []const u8,
    data: []const []const u8,
    config: []const []const u8,
    types: *const Types,
    icons: *Icons,
    fonts: *text.Fonts,
    renderer: *text.Renderer,
    thumbs: *Thumbs,
    places: []const places.Place,
    zoom: f32,
};

/// Shows `paths` in a window until it is closed.
pub fn run(s: Start, paths: []const [:0]const u8) !void {
    var v: About = .{
        .gpa = s.gpa,
        .env = s.env,
        .fonts = s.fonts,
        .renderer = s.renderer,
        .icons = s.icons,
        .types = s.types,
        .home = s.home,
        .data = s.data,
        .config = s.config,
        .places = s.places,
        .bell = try .open(),
        .scaled = .{ .gpa = s.gpa },
        .thumbs = s.thumbs,
        .frame = .init(s.gpa),
        .now = sys.monoNs(),
    };
    try v.show(paths);
    var display: surface.Display = undefined;
    try display.init(s.env);
    var seat: input.Seat = undefined;
    try seat.init(&display.conn, &display.globals, .{ .keymap = .on_focus });
    var clip: input.Clipboard = try .init(s.gpa, &display.conn, &display.globals, seat.id);
    var w: Window = .{ .v = &v, .display = &display, .seat = &seat, .clip = &clip, .look = s.desk, .zoom = s.zoom };
    w.look.settle(zui.dbus.look.limit_ns);
    v.look = w.look.now;
    try w.open();
    var loop: surface.Loop = .init(&display.conn);
    w.news = try loop.add(v.bell.fd, linux.POLL.IN);
    w.arrivals = try loop.add(s.thumbs.fd, linux.POLL.IN);
    _ = try loop.add(clip.fd, linux.POLL.IN);
    if (w.look.fd >= 0) w.looked = try loop.add(w.look.fd, linux.POLL.IN);
    const ended = loop.run(&w);
    w.top.deinit();
    clip.deinit();
    seat.deinit();
    display.deinit();
    // A folder half changed is finished first. The threads that only look are left where they are.
    v.subject.leave();
    s.thumbs.deinit();
    try @import("shared").ended.by("buzz", s.env, ended);
    std.process.exit(0);
}

fn isProgram(mime: []const u8) bool {
    return std.mem.eql(u8, mime, "application/x-executable") or std.mem.eql(u8, mime, "application/x-sharedlib");
}

fn mix(a: Color, b: Color, t: f32) Color {
    return .{ .r = a.r + (b.r - a.r) * t, .g = a.g + (b.g - a.g) * t, .b = a.b + (b.b - a.b) * t, .a = a.a + (b.a - a.a) * t };
}

/// "4 Dec 2026, 03:37:37 to 03:44:42", or just the days when there are several.
fn spread(a: Gpa, span: [2]i64, now: i64) ![]const u8 {
    const one = try facts_mod.moment(a, span[0], now);
    if (span[0] == span[1]) return one;
    const two = try facts_mod.moment(a, span[1], now);
    const day = std.mem.sliceTo(one, ',');
    const last = std.mem.sliceTo(two, ',');
    if (last[0] == 'T' or last[0] == 'Y') return a.print("{s} to {c}{s}", .{ day, std.ascii.toLower(last[0]), last[1..] });
    return if (std.mem.eql(u8, day, last)) a.print("{s} to {s}", .{ one, two[last.len + 2 ..] }) else a.print("{s} to {s}", .{ day, last });
}
