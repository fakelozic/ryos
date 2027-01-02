//! What every small app of RyOS has round its own page: a list at the left under its icon and name, a title bar that does
//! something, and the things a page is made of. `run.zig` opens the window; an app only says what is in it, each time again:
//!
//! ```zig
//! pub fn view(a: *App, f: *Frame) void {
//!     f.begin();
//!     defer f.end();
//!     if (f.list("places", &items, a.place)) |i| a.place = i;
//!     if (f.barButton("copy", "Copy report", .copy, true)) a.copy(f);
//!     ...
//! }
//! ```
//!
//! Everything that can be pressed goes through `press`: that gives it the pointer, a place in the order of Tab, and Enter.
//! AFTER ZUI 0.5.0: `zui.run` and `zui.parts` do much of this. What they do goes from here.

const std = @import("std");
const zui = @import("zui");
const shared = @import("shared");
pub const look = @import("look.zig");
const Signs = shared.signs;
pub const Sign = Signs.Name;

const draw = zui.draw;
const text = zui.text;
const input = zui.input;
const Ui = zui.Ui;
const Rect = draw.Rect;
const Color = draw.Color;
const Field = text.Field;
const Scroll = zui.ui.scroll.Scroll;
const second = std.time.ns_per_s;
pub const Face = look.Face;
pub const Pal = look.Pal;
pub const Tone = look.Tone;
pub const style = look.style;
const round = look.round;

/// The same in every app of ours.
pub const bar_height = zui.ui.WindowButtons.bar;
/// Room between the edge of the bar or a list and what lies in it.
const side_gap = 8;
/// A control in the bar, and a sign.
const control = 26;
const sign_size = 17;
/// How long words at the bottom stay, and how long they stay with a button.
const say_ns = 4 * second;
const say_button_ns = 8 * second;

/// What the desktop and the window say, and what an app asks of them. `run.zig` takes it from here.
pub const Window = struct {
    active: bool = true,
    maximized: bool = false,
    /// Nobody can see it: it is minimized or behind others.
    hidden: bool = false,
    /// Asked by the page; done after the picture.
    move: bool = false,
    button: ?zui.ui.window_buttons.Button = null,
    /// To be put on the clipboard.
    copy: ?[]u8 = null,
    paste: bool = false,
    /// A program to be opened, and its arguments. They are only good for this picture.
    open: []const []const u8 = &.{},
    close: bool = false,
};

/// A key or letters, until a picture is made with them.
pub const Typed = union(enum) {
    key: input.KeyEvent,
    text: input.Commit,
    /// Out of the clipboard. Ours to free.
    pasted: []u8,
};

pub const Press = struct {
    hit: bool = false,
    over: bool = false,
    down: bool = false,
    /// It has the keyboard, and that is to be seen.
    ring: bool = false,
    /// With the other button, and where.
    menu: bool = false,
};

pub const Item = struct {
    words: []const u8,
    sign: ?Sign = null,
    /// An app's, instead of the sign: what its `.desktop` file calls it.
    icon: []const u8 = "",
    tone: ?Tone = null,
    /// In smaller letters below.
    under: []const u8 = "",
    /// At the right.
    count: []const u8 = "",
    /// Words over it, or a line.
    head: []const u8 = "",
    line: bool = false,
};

/// What lies over the page and waits for an answer, or goes by itself.
const Said = struct {
    words: [160]u8 = undefined,
    len: usize = 0,
    button: []const u8 = "",
    until: u64 = 0,
    pressed: bool = false,
};

pub const Frame = struct {
    gpa: std.mem.Allocator,
    ui: *Ui = undefined,
    pal: Pal,
    name: []const u8,
    logo: ?*shared.logo.Logo = null,
    /// Other apps' icons. Null: signs take their places.
    icons: ?*shared.icons.Icons = null,
    /// How wide the list at the left is, and below which width of the window only its signs are left.
    rail_wide: f32,
    narrow: f32 = 700,
    window: Window = .{},
    /// For one picture.
    arena: std.heap.ArenaAllocator,
    /// Seconds since 1970, as people's clocks show it. The same in the whole picture.
    clock: i64 = 0,

    size: [2]f32 = .{ 0, 0 },
    rail: Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 },
    /// Below the bar.
    page: Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 },
    /// What is free in the bar: each thing takes its own from one end.
    left: f32 = 0,
    right: f32 = 0,

    typed: [64]Typed = undefined,
    typed_count: usize = 0,
    /// The key this picture is made with, until something takes it.
    key_now: ?input.KeyEvent = null,

    /// What Tab goes through, in the order it was drawn.
    stops: std.ArrayList(u64) = .empty,
    /// Where those of a question begin: with one open, nothing else has the keyboard.
    first_stop: usize = 0,
    focus: u64 = 0,
    /// Tab was used, so the focus is shown.
    by_key: bool = false,
    walk: i8 = 0,
    /// It went on by Tab: what has it comes into sight.
    moved: bool = false,
    /// The field with the caret, as long as it is drawn.
    editing: ?*Field = null,
    edits: u64 = 0,
    field_seen: bool = false,
    /// Who had the caret when this picture began.
    had_caret: ?*Field = null,
    /// What was typed or done in it, until it is drawn.
    field_did: FieldDid = .{},

    /// What is scrolled just now.
    inside: ?struct { s: *Scroll, clip: Rect } = null,
    side_scroll: Scroll = .{},
    dialog_open: bool = false,
    was_open: bool = false,
    menu_open: u64 = 0,
    /// It was drawn in this picture: one whose page is gone is closed.
    menu_seen: bool = false,
    menu_was: bool = false,
    menu_at: [2]f32 = .{ 0, 0 },
    menu_pick: ?usize = null,
    said: Said = .{},

    pub const FieldDid = struct {
        typed: bool = false,
        enter: bool = false,
        escape: bool = false,
        up: bool = false,
        down: bool = false,
    };

    pub fn init(gpa: std.mem.Allocator, name: []const u8, rail_wide: f32) Frame {
        return .{ .gpa = gpa, .pal = .of(.{}), .name = name, .rail_wide = rail_wide, .arena = .init(gpa) };
    }
    pub fn deinit(f: *Frame) void {
        for (f.typed[0..f.typed_count]) |*t| if (t.* == .pasted) f.gpa.free(t.pasted);
        if (f.window.copy) |c| f.gpa.free(c);
        f.stops.deinit(f.gpa);
        f.arena.deinit();
    }

    // ── one picture ──────────────────────────────────────────────────────────────────────────

    /// The window, its list's ground, its name and its buttons. What an app draws comes between this and `end`.
    pub fn begin(f: *Frame) void {
        const ui = f.ui;
        _ = f.arena.reset(.retain_capacity);
        f.size = .{ @floatFromInt(ui.info.size[0]), @floatFromInt(ui.info.size[1]) };
        f.was_open = f.dialog_open;
        f.dialog_open = false;
        f.stops.clearRetainingCapacity();
        f.first_stop = 0;
        f.field_seen = false;
        f.menu_seen = false;
        f.had_caret = f.editing;
        f.field_did = .{};
        f.take();
        if (f.icons) |i| i.frame();
        ui.column(.{});
        _ = ui.place(f.size[0], f.size[1]);
        const w = f.size[0];
        const h = f.size[1];
        const rail_now = if (f.rail_wide == 0) 0 else if (w < f.narrow) rail_narrow else f.rail_wide;
        f.rail = .{ .x = 0, .y = bar_height, .w = rail_now, .h = h - bar_height };
        f.page = .{ .x = rail_now, .y = bar_height, .w = w - rail_now, .h = h - bar_height };
        f.element("ground", 0);
        f.box(.{ .x = 0, .y = 0, .w = w, .h = h }, .{ .fill = f.pal.bg });
        if (rail_now > 0) {
            f.box(.{ .x = 0, .y = 0, .w = rail_now, .h = h }, .{ .fill = f.pal.rail });
            f.upright(rail_now, 0, h);
        }
        f.hair(rail_now, bar_height - f.thin(), w - rail_now);
        // Wherever nothing else is: the window is taken by it.
        const ground = ui.handle("ground", .{ .x = 0, .y = 0, .w = w, .h = h });
        while (ui.dragged(ground)) |d| if (d.phase == .grab) {
            f.editing = null;
            f.by_key = false;
            if (d.y < bar_height) f.window.move = true;
            ui.refresh();
        };
        f.element("name", 0);
        if (f.logo) |l| l.add(&ui.list, ui.info.scale, if (rail_now == rail_narrow) (rail_narrow - shared.logo.size) / 2 else 12, (bar_height - shared.logo.size) / 2, if (f.window.active) 1 else 0.6) catch |e| ui.fail(e);
        if (rail_now != rail_narrow) _ = f.put(style(.strong, 14), f.name, 12 + shared.logo.size + 9, bar_height / 2, .left, @max(0, f.rail_wide - 50), if (f.window.active) f.pal.ink else f.pal.dim);
        const buttons: zui.ui.WindowButtons = .{ .width = w };
        if (ui.windowButtons(buttons, .{ .ink = f.pal.sub, .lit = f.pal.ink, .plate = f.pal.over, .active = f.window.active, .maximized = f.window.maximized })) |b| f.window.button = b;
        f.right = w - buttons.room() - side_gap;
        f.box(.{ .x = f.snap(f.right), .y = bar_height / 2 - 7, .w = f.thin(), .h = 14 }, .{ .fill = f.pal.line });
        f.right -= side_gap;
        f.left = rail_now + side_gap;
    }
    const rail_narrow = 52;

    pub fn end(f: *Frame) void {
        const ui = f.ui;
        f.note();
        // Escape and the keys nobody wanted.
        if (!f.dialog_open and f.was_open) ui.refresh();
        // Its field isn't there any more. Who got the caret in this picture is drawn with it in the next.
        if (!f.field_seen and f.editing == f.had_caret) f.editing = null;
        if (!f.menu_seen and f.menu_was) f.menu_open = 0;
        f.menu_was = f.menu_open != 0;
        f.tab();
        ui.end();
        if (f.typed_count > 0) ui.refresh();
        if (f.key_now) |k| {
            f.key_now = null;
            if (k.mods.ctrl and (k.isKey(.q) or k.isKey(.w))) f.window.close = true;
        }
    }

    /// Words for this picture only.
    pub fn fmt(f: *Frame, comptime how: []const u8, args: anytype) []const u8 {
        return std.fmt.allocPrint(f.arena.allocator(), how, args) catch "";
    }

    // ── the keyboard ─────────────────────────────────────────────────────────────────────────

    /// From the window: a key, or letters. They are used one after the other, each with a picture of its own where it
    /// changes what the next one means.
    pub fn put_(f: *Frame, t: Typed) void {
        if (f.typed_count == f.typed.len) {
            if (t == .pasted) f.gpa.free(t.pasted);
            return;
        }
        f.typed[f.typed_count] = t;
        f.typed_count += 1;
    }
    fn take(f: *Frame) void {
        f.key_now = null;
        while (f.typed_count > 0) {
            const t = f.typed[0];
            f.typed_count -= 1;
            @memmove(f.typed[0..f.typed_count], f.typed[1..][0..f.typed_count]);
            const field = f.editing;
            switch (t) {
                .text => |*c| if (field) |x| {
                    x.put(f.gpa, c.text());
                    f.field_did.typed = true;
                    continue;
                } else continue,
                .pasted => |s| {
                    defer f.gpa.free(s);
                    if (field) |x| {
                        x.paste(f.gpa, s);
                        f.field_did.typed = true;
                    }
                },
                .key => |*k| {
                    if (!k.down()) continue;
                    if (k.key == .tab and !k.mods.alt and !k.mods.super and !k.mods.ctrl) {
                        f.walk = if (k.mods.shift) -1 else 1;
                        f.by_key = true;
                        return;
                    }
                    if (field) |x| {
                        const was = x.changes;
                        if (k.mods.ctrl and k.isKey(.v)) {
                            f.window.paste = true;
                            continue;
                        }
                        if (k.mods.ctrl and (k.isKey(.c) or k.isKey(.x))) {
                            if (x.picked().len > 0) {
                                f.copy(x.picked());
                                if (k.isKey(.x)) x.put(f.gpa, "");
                            }
                        } else if (!zui.runner.fieldKey(x, f.gpa, k)) {
                            switch (k.key) {
                                .enter, .kp_enter => f.field_did.enter = true,
                                .escape => f.field_did.escape = true,
                                .up => f.field_did.up = true,
                                .down => f.field_did.down = true,
                                else => f.key_now = k.*,
                            }
                            return;
                        }
                        f.field_did.typed = f.field_did.typed or x.changes != was;
                        continue;
                    }
                    f.key_now = k.*;
                    return;
                },
            }
        }
    }

    /// A shortcut, such as `f.shortcut(.f, .{ .ctrl = true })`. True once.
    pub fn shortcut(f: *Frame, key: input.Key, mods: input.keys.Shortcut) bool {
        if (f.was_open) return false;
        const k = f.key_now orelse return false;
        if (!k.is(key, mods)) return false;
        f.key_now = null;
        return true;
    }
    /// The same for what lies over the page.
    pub fn keyHere(f: *Frame, key: input.Key) bool {
        const k = f.key_now orelse return false;
        if (k.key != key or k.mods.ctrl or k.mods.alt or k.mods.super) return false;
        f.key_now = null;
        return true;
    }

    fn tab(f: *Frame) void {
        if (f.walk == 0) return;
        const all = f.stops.items[@min(f.first_stop, f.stops.items.len)..];
        defer f.walk = 0;
        if (all.len == 0) return;
        const at = std.mem.findScalar(u64, all, f.focus);
        f.focus = if (at) |i| all[if (f.walk > 0) (i + 1) % all.len else (i + all.len - 1) % all.len] else if (f.walk > 0) all[0] else all[all.len - 1];
        f.moved = true;
        f.editing = null;
        f.ui.refresh();
    }

    /// Gives it a place in the order of Tab. True: it has the keyboard.
    fn stop(f: *Frame, id: u64, r: Rect) bool {
        f.stops.append(f.gpa, id) catch return false;
        if (f.focus != id or !f.by_key) return false;
        if (f.moved) {
            f.moved = false;
            if (f.inside) |in| {
                const top = r.y - in.clip.y + in.s.offset;
                in.s.show(top - 8, top + r.h + 8, in.clip.h, f.ui.eventTime());
                f.ui.refresh();
            }
        }
        return true;
    }
    pub fn idOf(name: []const u8, n: u64) u64 {
        return std.hash.Wyhash.hash(n, name) | 1;
    }

    // ── things to press ──────────────────────────────────────────────────────────────────────

    pub const PressOptions = struct { tab: bool = true };
    /// Something to press, `name` and `n` together only once in a picture. In what scrolls only the part in sight counts.
    pub fn press(f: *Frame, name: []const u8, n: u64, r: Rect) Press {
        return f.pressWith(name, n, r, .{});
    }
    pub fn pressWith(f: *Frame, name: []const u8, n: u64, r: Rect, o: PressOptions) Press {
        const ui = f.ui;
        const id = idOf(name, n);
        var p: Press = .{};
        if (o.tab) {
            p.ring = f.stop(id, r);
            if (p.ring and f.editing == null) if (f.key_now) |k| if (k.state == .pressed and !k.mods.ctrl and !k.mods.alt and !k.mods.super and (k.key == .enter or k.key == .kp_enter or k.key == .space)) {
                f.key_now = null;
                p.hit = true;
                ui.refresh();
            };
        }
        var part = r;
        if (f.inside) |in| {
            part.y = @max(r.y, in.clip.y);
            part.h = @min(r.bottom(), in.clip.bottom()) - part.y;
            if (part.h <= 0) return p;
        }
        const h = ui.handle(f.fmt("{s} {x}", .{ name, n }), part);
        while (ui.dragged(h)) |d| {
            switch (d.phase) {
                .grab => {
                    f.by_key = false;
                    f.focus = if (o.tab) id else 0;
                    f.editing = null;
                },
                .release => p.hit = p.hit or part.contains(d.x, d.y),
                else => {},
            }
            ui.refresh();
        }
        p.over = h.hovered or h.held;
        p.down = h.held;
        return p;
    }
    /// The line round what has the keyboard.
    pub fn ring(f: *Frame, r: Rect, radius: f32) void {
        f.box(.{ .x = r.x - 2, .y = r.y - 2, .w = r.w + 4, .h = r.h + 4 }, .{ .radius = radius + 2, .exponent = round.curve, .fill = f.pal.hot.withAlpha(0), .border = .{ .width = 2, .color = f.pal.hot } });
    }

    // ── the bar ──────────────────────────────────────────────────────────────────────────────

    /// What is shown, and smaller beside it more about it.
    pub fn barTitle(f: *Frame, words: []const u8, more: []const u8) void {
        f.element("title", 0);
        const mid = bar_height / 2;
        const room = f.right - f.left - 14;
        f.left += 8;
        f.left += f.put(style(.strong, 14), words, f.left, mid, .left, room, f.pal.ink);
        if (more.len > 0 and f.right - f.left > 60) f.left += 10 + f.put(style(.text, 13), more, f.left + 10, mid, .left, f.right - f.left - 24, f.pal.sub);
        f.left += 8;
    }
    pub const bar_mid = bar_height / 2;
    pub const End = enum { left, right };
    /// Only a sign, for what its picture says: back, forward, search, add.
    pub fn barSign(f: *Frame, name: []const u8, sign_: Sign, at: End, can: bool) bool {
        const w = 30;
        const r = f.barPlace(w, 2, at);
        f.element(name, 1);
        if (!can) {
            f.sign(sign_, r.x + w / 2, bar_height / 2, sign_size, f.pal.sub.withAlpha(0.34));
            return false;
        }
        const p = f.press(name, 0, r);
        if (p.over) f.box(r, .{ .radius = round.button, .exponent = round.curve, .fill = if (p.down) f.pal.button else f.pal.over });
        f.sign(sign_, r.x + w / 2, bar_height / 2, sign_size, if (p.over) f.pal.ink else f.pal.sub);
        if (p.ring) f.ring(r, round.button);
        return p.hit;
    }
    pub fn barButton(f: *Frame, name: []const u8, words: []const u8, sign_: ?Sign, can: bool) bool {
        return f.barButtonAt(name, words, sign_, .right, can);
    }
    pub fn barButtonAt(f: *Frame, name: []const u8, words: []const u8, sign_: ?Sign, at: End, can: bool) bool {
        const w = f.buttonWidth(words, sign_, 11);
        const r = f.barPlace(w, 6, at);
        return f.buttonIn(name, 0, words, sign_, r, .{ .can = can });
    }
    fn barPlace(f: *Frame, w: f32, gap: f32, at: End) Rect {
        const y = (bar_height - control) / 2;
        switch (at) {
            .left => {
                defer f.left += w + gap;
                return .{ .x = f.left, .y = y, .w = w, .h = control };
            },
            .right => {
                f.right -= w;
                defer f.right -= gap;
                return .{ .x = f.snap(f.right), .y = y, .w = w, .h = control };
            },
        }
    }
    /// A field in the bar, at most `w` wide. `w` 0: as wide as there is room.
    pub fn barField(f: *Frame, name: []const u8, field_: *Field, empty: []const u8, sign_: ?Sign, w: f32, after: []const u8) FieldDid {
        const room = f.right - f.left;
        const width = if (w == 0) room else @min(w, room);
        if (width < 60) return .{};
        const r = f.barPlace(width, 6, .right);
        return f.fieldIn(name, field_, empty, sign_, r, after);
    }
    /// One of a few, such as Week, Month and Year.
    pub fn barChoice(f: *Frame, name: []const u8, choices: []const []const u8, now: usize) ?usize {
        var w: f32 = 4;
        for (choices) |c| w += @ceil(f.wide(style(.medium, 12.5), c)) + 22;
        const r = f.barPlace(w, 6, .right);
        return f.choiceIn(name, choices, now, r);
    }
    pub fn choiceIn(f: *Frame, name: []const u8, choices: []const []const u8, now: usize, r: Rect) ?usize {
        var got: ?usize = null;
        f.element(name, 1);
        f.box(r, .{ .radius = round.button + 1, .exponent = round.curve, .fill = f.pal.button });
        const s = style(.medium, 12.5);
        var x = r.x + 2;
        const extra = blk: {
            var w: f32 = 4;
            for (choices) |c| w += @ceil(f.wide(s, c)) + 22;
            break :blk (r.w - w) / @as(f32, @floatFromInt(choices.len));
        };
        for (choices, 0..) |c, i| {
            const cw = @ceil(f.wide(s, c)) + 22 + extra;
            const cr: Rect = .{ .x = x, .y = r.y + 2, .w = cw, .h = r.h - 4 };
            const p = f.press(name, i, cr);
            if (p.hit and i != now) got = i;
            if (i == now) f.ui.list.box(cr, .{ .radius = round.small, .exponent = round.curve, .fill = f.pal.pop }, .{ .dy = 1, .blur = 2, .color = Color.black.withAlpha(0.2) }) catch |e| f.ui.fail(e);
            _ = f.put(s, c, cr.x + cw / 2, cr.y + cr.h / 2, .middle, null, if (i == now or p.over) f.pal.ink else f.pal.txt);
            if (p.ring) f.ring(cr, round.small);
            x += cw;
        }
        return got;
    }

    // ── the list at the left ─────────────────────────────────────────────────────────────────

    const item_high = 32;
    const item_step = 34;
    /// The places of an app. Gives the one that was chosen just now. It ends where `from` of the next one begins.
    pub fn list(f: *Frame, name: []const u8, items: []const Item, now: ?usize) ?usize {
        return f.listIn(name, items, now, .{ .x = f.rail.x, .y = f.rail.y + 2, .w = f.rail.w - f.thin(), .h = f.rail.h - 2 });
    }
    pub fn listHeight(items: []const Item) f32 {
        var h: f32 = 12;
        for (items) |*i| h += itemHeight(i);
        return h;
    }
    fn itemHeight(i: *const Item) f32 {
        return @as(f32, if (i.under.len > 0) 46 else item_step) + @as(f32, if (i.head.len > 0) 27 else 0) + @as(f32, if (i.line) 17 else 0);
    }
    pub fn listIn(f: *Frame, name: []const u8, items: []const Item, now: ?usize, r: Rect) ?usize {
        const small = r.w <= rail_narrow;
        var got: ?usize = null;
        const s = &f.side_scroll;
        const all = listHeight(items);
        f.scrollBegin("list", s, r, all);
        defer f.scrollEnd("list", s, r, all);
        var y = r.y + 6 - s.offset;
        for (items, 0..) |*i, n| {
            if (i.line) {
                f.element("list line", n);
                f.hair(r.x + 18, y + 8, r.w - 36);
                y += 17;
            }
            if (i.head.len > 0) {
                f.element("list head", n);
                if (!small) _ = f.put(style(.text, 12), i.head, r.x + 20, y + 16, .left, r.w - 30, f.pal.dim);
                y += 27;
            }
            const h: f32 = if (i.under.len > 0) 44 else item_high;
            const b: Rect = .{ .x = r.x + side_gap, .y = y + 1, .w = r.w - 2 * side_gap, .h = h };
            y += h + 2;
            const p = f.press(name, n, b);
            if (p.hit) got = n;
            f.element(name, n);
            const picked = now == n;
            f.row(b, picked, p);
            const mid = b.y + h / 2;
            const ink = if (picked) f.pal.ink else f.pal.txt;
            const sx = if (small) b.x + b.w / 2 else b.x + 20;
            if (i.tone) |t| f.circle(sx, mid, 4.5, t.on(&f.pal)) else f.icon(i.icon, i.sign, sx, mid, sign_size, if (picked) f.pal.hot else f.pal.sub);
            if (small) continue;
            var end_ = b.right() - 12;
            if (i.count.len > 0) end_ -= f.put(style(.text, 12), i.count, end_, mid, .right, 60, f.pal.dim) + 8;
            const x = b.x + 40;
            const face: Face = if (picked) .strong else .text;
            if (i.under.len > 0) {
                _ = f.put(style(face, 14), i.words, x, mid - 9, .left, end_ - x, ink);
                _ = f.put(style(.text, 12.5), i.under, x, mid + 9, .left, end_ - x, f.pal.sub);
            } else _ = f.put(style(face, 14), i.words, x, mid, .left, end_ - x, ink);
        }
        // The arrows go from one to the next.
        if (now) |n| if (f.by_key and f.editing == null and !f.was_open) if (std.mem.findScalar(u64, f.stops.items, f.focus)) |_| {
            if (f.focus == idOf(name, n)) {
                const to: ?usize = if (n > 0 and f.keyHere(.up)) n - 1 else if (n + 1 < items.len and f.keyHere(.down)) n + 1 else null;
                if (to) |k| {
                    got = k;
                    f.focus = idOf(name, k);
                    f.moved = true;
                    f.ui.refresh();
                }
            }
        };
        return got;
    }
    /// The ground of a row: chosen with a line in front of it, or under the pointer.
    pub fn row(f: *Frame, r: Rect, picked: bool, p: Press) void {
        if (picked) {
            f.box(r, .{ .radius = round.button, .exponent = round.curve, .fill = f.pal.sel });
            const h = @round(@min(24, r.h * 0.56));
            f.box(.{ .x = r.x, .y = r.y + (r.h - h) / 2, .w = 2, .h = h }, .{ .radius = 1, .fill = f.pal.hot });
        } else if (p.over) f.box(r, .{ .radius = round.button, .exponent = round.curve, .fill = if (p.down) f.pal.button else f.pal.over });
        if (p.ring) f.ring(r, round.button);
    }

    // ── what a page is made of ───────────────────────────────────────────────────────────────

    /// Everything until `scrollEnd` lies in `r` and moves with `s`. `high` is all of it.
    pub fn scrollBegin(f: *Frame, name: []const u8, s: *Scroll, r: Rect, high: f32) void {
        s.limit(high - r.h);
        f.ui.scrollArea(name, r, .{ .down = s, .enabled = !f.was_open or f.dialog_open });
        f.clip(r);
        f.inside = .{ .s = s, .clip = r };
    }
    pub fn scrollEnd(f: *Frame, name: []const u8, s: *Scroll, r: Rect, high: f32) void {
        f.inside = null;
        f.unclip();
        f.ui.scrollBar(name, r, s, high, .{ .color = f.pal.track, .hot = f.pal.dim });
    }

    pub const ButtonOptions = struct { can: bool = true, how: enum { plain, main, danger, bare } = .plain };
    pub fn buttonWidth(f: *Frame, words: []const u8, sign_: ?Sign, side: f32) f32 {
        return @ceil(f.wide(style(.strong, 13), words)) + 2 * side + @as(f32, if (sign_ != null) 15 + 7 else 0);
    }
    pub fn buttonIn(f: *Frame, name: []const u8, n: u64, words: []const u8, sign_: ?Sign, r: Rect, o: ButtonOptions) bool {
        const p: Press = if (o.can) f.press(name, n, r) else .{};
        f.element(name, n +% 1);
        const pal = &f.pal;
        const ground = switch (o.how) {
            .plain => pal.button,
            .main => pal.hot,
            .danger => Pal.danger,
            .bare => pal.button.withAlpha(0),
        };
        const ink = switch (o.how) {
            .plain => pal.ink,
            .main => pal.hot_ink,
            .danger => Color.white,
            .bare => pal.txt,
        };
        const dim: f32 = if (o.can) 1 else 0.4;
        f.box(r, .{ .radius = round.button, .exponent = round.curve, .fill = ground.withAlpha(ground.a * dim) });
        if (p.over) f.box(r, .{ .radius = round.button, .exponent = round.curve, .fill = if (p.down) pal.button else pal.over });
        const s = style(.strong, 13);
        const w = @min(f.wide(s, words), r.w - 8);
        const all = w + @as(f32, if (sign_ != null) 15 + 7 else 0);
        var x = r.x + (r.w - all) / 2;
        const mid = r.y + r.h / 2;
        if (sign_) |g| {
            f.sign(g, x + 7.5, mid, 15, ink.withAlpha(ink.a * dim));
            x += 22;
        }
        _ = f.put(s, words, x, mid, .left, r.right() - x - 2, ink.withAlpha(ink.a * dim));
        if (p.ring) f.ring(r, round.button);
        return p.hit;
    }
    /// A button as wide as its words, 28 high, its right end at `right`. Gives where it begins.
    pub fn button(f: *Frame, name: []const u8, n: u64, words: []const u8, right: f32, mid: f32, o: ButtonOptions, hit: *bool) f32 {
        const w = f.buttonWidth(words, null, 14);
        hit.* = f.buttonIn(name, n, words, null, .{ .x = f.snap(right - w), .y = mid - 14, .w = w, .h = 28 }, o);
        return right - w;
    }

    /// A button that shows what is chosen and opens a menu below it: `if (f.pickIn(…)) f.openMenu(name, r.x, r.bottom() + 4)`.
    pub fn pickIn(f: *Frame, name: []const u8, words: []const u8, tone: ?Tone, r: Rect, can: bool) bool {
        const p: Press = if (can) f.press(name, 0, r) else .{};
        f.element(name, 1);
        f.box(r, .{ .radius = round.button, .exponent = round.curve, .fill = f.pal.button });
        if (p.over) f.box(r, .{ .radius = round.button, .exponent = round.curve, .fill = if (p.down) f.pal.button else f.pal.over });
        const mid = r.y + r.h / 2;
        var x = r.x + 11;
        if (tone) |t| {
            f.circle(x + 4.5, mid, 4.5, t.on(&f.pal));
            x += 9 + 9;
        }
        _ = f.put(style(.medium, 13), words, x, mid, .left, r.right() - 30 - x, if (can) f.pal.ink else f.pal.sub);
        if (can) f.sign(.expand, r.right() - 15, mid, 13, f.pal.sub);
        if (p.ring) f.ring(r, round.button);
        return p.hit;
    }
    /// A round place for a tick, of something that can be on or off or done. `c` is its colour.
    pub fn tick(f: *Frame, x: f32, mid: f32, on: bool, c: Color) void {
        const r = 9;
        if (!on) return f.hoop(x, mid, r, 1.5, c);
        f.circle(x, mid, r, c);
        f.sign(.check, x, mid, 12, f.pal.bg);
    }

    /// The caret goes into it.
    pub fn edit(f: *Frame, field_: *Field) void {
        f.editing = field_;
        f.edits = f.ui.eventTime();
        f.ui.refresh();
    }
    /// A field to type in. `after` stands at its right end: what the words mean.
    pub fn fieldIn(f: *Frame, name: []const u8, x: *Field, empty: []const u8, sign_: ?Sign, r: Rect, after: []const u8) FieldDid {
        const ui = f.ui;
        const pal = &f.pal;
        const s = style(.text, if (r.h < 28) 13 else 14);
        const has = f.stop(idOf(name, 0), r);
        // Tab came here.
        if (has and f.editing == null) {
            f.editing = x;
            x.pickAll();
            f.edits = ui.eventTime();
        }
        const on = f.editing == x;
        const pad: f32 = if (sign_ != null) 10 + 15 + 8 else 10;
        var room: Rect = .{ .x = r.x + pad, .y = r.y, .w = r.w - pad - 10, .h = r.h };
        f.element(name, 1);
        f.box(r, .{ .radius = round.button, .exponent = round.curve, .fill = pal.flat, .border = .{ .width = 1, .color = if (on) pal.hot else pal.line } });
        const mid = r.y + r.h / 2;
        if (sign_) |g| f.sign(g, r.x + 10 + 7.5, mid, 15, pal.sub);
        if (after.len > 0) room.w -= f.put(style(.text, 12), after, r.right() - 10, mid, .right, r.w / 2, pal.sub) + 10;
        const words = x.text();
        const at = f.wide(s, words[0..x.caret]);
        // The caret stays in sight.
        const from = room.x - @max(0, at - room.w + 3);
        const h = ui.handle(name, r);
        while (ui.dragged(h)) |d| if (d.phase == .grab or d.phase == .move) {
            if (f.editing != x) f.edits = ui.eventTime();
            f.editing = x;
            f.focus = idOf(name, 0);
            f.by_key = false;
            f.caretTo(s, x, d.x - from, d.phase == .move);
            ui.refresh();
        };
        if (on) f.field_seen = true;
        f.clip(room);
        defer f.unclip();
        const p = x.range();
        if (on and p[0] != p[1]) {
            const a = f.wide(s, words[0..p[0]]);
            f.box(.{ .x = from + a, .y = mid - 9, .w = f.wide(s, words[0..p[1]]) - a, .h = 18 }, .{ .radius = 2, .fill = pal.hot.withAlpha(0.3) });
        }
        _ = if (words.len == 0) f.put(s, empty, from, mid, .left, room.w, pal.sub) else f.put(s, words, from, mid, .left, null, pal.ink);
        if (on and x.caret == x.mark) f.box(.{ .x = f.snap(from + at), .y = mid - 8, .w = @max(f.thin(), 1.5), .h = 16 }, .{ .fill = pal.hot });
        return if (on) f.field_did else .{};
    }
    /// Puts the caret where `px` means: between two letters, never inside one.
    fn caretTo(f: *Frame, s: text.Style, x: *Field, px: f32, select: bool) void {
        const words = x.text();
        var before: f32 = 0;
        x.place(0, select);
        while (x.caret < words.len) {
            const at = x.caret;
            x.move(.on, .letter, select);
            const after = f.wide(s, words[0..x.caret]);
            if (px < (before + after) / 2) return x.place(at, select);
            before = after;
        }
    }

    /// How many lines `wrapped` takes for these words.
    pub fn linesOf(f: *Frame, s: text.Style, words: []const u8, room: f32) f32 {
        if (words.len == 0) return 0;
        var lines: [most_lines][]const u8 = undefined;
        return @floatFromInt(@min(text.wrap(f.ui.fonts, s, words, room, &lines), most_lines));
    }
    /// A card's ground.
    pub fn card(f: *Frame, r: Rect) void {
        f.box(r, .{ .radius = round.card, .exponent = round.curve, .fill = f.pal.flat });
    }
    /// A heading over rows.
    pub fn heading(f: *Frame, words: []const u8, x: f32, mid: f32, room: f32) void {
        f.element("heading", std.hash.Wyhash.hash(0, words));
        _ = f.put(style(.strong, 13), words, x, mid, .left, room, f.pal.sub);
    }
    /// One line of facts: what it is, and how much. `wide_` is how far the second begins. Gives its height.
    pub fn fact(f: *Frame, what: []const u8, is: []const u8, x: f32, mid: f32, wide_: f32, room: f32) void {
        _ = f.put(style(.text, 13), what, x, mid, .left, wide_ - 12, f.pal.sub);
        _ = f.put(style(.medium, 13), is, x + wide_, mid, .left, room - wide_, f.pal.ink);
    }
    /// In the middle of an empty page.
    pub fn nothing(f: *Frame, r: Rect, words: []const u8, more: []const u8) void {
        f.element("nothing", 0);
        const x = r.x + r.w / 2;
        const mid = r.y + r.h / 2 - 12;
        _ = f.put(style(.strong, 17), words, x, mid, .middle, r.w - 40, f.pal.ink);
        const s = style(.text, 13.5);
        var lines: [3][]const u8 = undefined;
        const n = @min(text.wrap(f.ui.fonts, s, more, @min(440, r.w - 40), &lines), lines.len);
        for (lines[0..n], 0..) |l, i| _ = f.put(s, std.mem.trim(u8, l, " "), x, mid + 27 + 20 * @as(f32, @floatFromInt(i)), .middle, r.w - 40, f.pal.sub);
    }
    /// More than any place for words has.
    const most_lines = 16;
    /// Words over as many lines as they need, at most `most`, the last of which ends in … when there are more. Gives how many.
    pub fn wrapped(f: *Frame, s: text.Style, words: []const u8, x: f32, mid: f32, room: f32, step: f32, most: usize, c: Color) f32 {
        var lines: [most_lines][]const u8 = undefined;
        const may = std.math.clamp(most, 1, most_lines);
        const n = @min(text.wrap(f.ui.fonts, s, words, room, lines[0..may]), may);
        for (lines[0..n], 0..) |l, i| {
            const rest = if (i + 1 == may) words[l.ptr - words.ptr ..] else l;
            _ = f.put(s, std.mem.trim(u8, rest, " "), x, mid + @as(f32, @floatFromInt(i)) * step, .left, room, c);
        }
        return @floatFromInt(n);
    }

    // ── over the page ────────────────────────────────────────────────────────────────────────

    /// A question in the middle, `w` × `h`. Nothing behind it can be pressed. It is open as long as it is drawn, so draw it
    /// last. `away`: Escape was pressed, or beside it.
    pub fn dialog(f: *Frame, w: f32, h: f32, away: *bool) Rect {
        const ui = f.ui;
        f.dialog_open = true;
        f.first_stop = f.stops.items.len;
        // What had the keyboard lies behind it now.
        if (!f.was_open) {
            f.focus = 0;
            f.editing = null;
        }
        const all: Rect = .{ .x = 0, .y = 0, .w = f.size[0], .h = f.size[1] };
        const behind = ui.handle("behind", all);
        while (ui.dragged(behind)) |d| if (d.phase == .release) {
            away.* = true;
            ui.refresh();
        };
        // With a menu open over it the key is for that.
        if (f.menu_open == 0 and (f.keyHere(.escape) or f.field_did.escape)) away.* = true;
        f.element("behind", 0);
        f.box(all, .{ .fill = Color.black.withAlpha(if (f.pal.light) 0.3 else 0.45) });
        const r: Rect = .{ .x = @round((f.size[0] - w) / 2), .y = @round((f.size[1] - h) / 2), .w = w, .h = h };
        f.sheet("dialog", r, round.menu);
        return r;
    }
    /// A plate that takes what is pressed on it.
    fn sheet(f: *Frame, name: []const u8, r: Rect, radius: f32) void {
        const plate = f.ui.handle(name, r);
        while (f.ui.dragged(plate)) |d| if (d.phase == .grab) {
            f.editing = null;
            f.ui.refresh();
        };
        f.element(name, 0);
        f.ui.list.box(r, .{ .radius = radius, .exponent = round.curve, .fill = f.pal.pop, .border = f.pal.edge() }, .{ .dy = 10, .blur = 30, .color = Color.black.withAlpha(if (f.pal.light) 0.16 else 0.4) }) catch |e| f.ui.fail(e);
    }
    /// A title, words below it, and two buttons. `h` is its height with `more` in between, which begins at `y`.
    pub const Question = struct { title: []const u8, words: []const u8 = "", yes: []const u8, no: []const u8 = "Cancel", danger: bool = false, more: f32 = 0, wide: f32 = 380, can: bool = true };
    pub const Answer = struct { said: enum { nothing, yes, no } = .nothing, x: f32, y: f32, w: f32 };
    pub fn question(f: *Frame, q: Question) Answer {
        const pad = 22;
        const s = style(.text, 13.5);
        var lines: [6][]const u8 = undefined;
        const n = if (q.words.len == 0) 0 else @min(text.wrap(f.ui.fonts, s, q.words, q.wide - 2 * pad, &lines), lines.len);
        const text_high = 20 * @as(f32, @floatFromInt(n));
        const high = pad + 24 + (if (n > 0) 6 + text_high else 0) + (if (q.more > 0) 12 + q.more else 0) + 20 + 32 + pad - 2;
        var away = false;
        const r = f.dialog(q.wide, high, &away);
        var a: Answer = .{ .x = r.x + pad, .y = r.y + pad + 24 + (if (n > 0) 6 + text_high else 0) + 12, .w = q.wide - 2 * pad };
        _ = f.put(style(.strong, 16), q.title, r.x + pad, r.y + pad + 11, .left, a.w, f.pal.ink);
        for (lines[0..n], 0..) |l, i| _ = f.put(s, std.mem.trim(u8, l, " "), r.x + pad, r.y + pad + 40 + 20 * @as(f32, @floatFromInt(i)), .left, a.w, f.pal.sub);
        const bw = (a.w - 10) / 2;
        const by = r.bottom() - pad - 32;
        const one = q.no.len == 0;
        if (!one and f.buttonIn("no", 0, q.no, null, .{ .x = a.x, .y = by, .w = bw, .h = 32 }, .{})) a.said = .no;
        if (f.buttonIn("yes", 0, q.yes, null, if (one) .{ .x = a.x, .y = by, .w = a.w, .h = 32 } else .{ .x = a.x + bw + 10, .y = by, .w = bw, .h = 32 }, .{ .how = if (q.danger) .danger else .main, .can = q.can })) a.said = .yes;
        // Enter means the button that does it, unless that can't be taken back.
        if (!q.danger and q.can and f.menu_open == 0 and (f.keyHere(.enter) or f.field_did.enter)) a.said = .yes;
        if (away) a.said = .no;
        if (a.said != .nothing) f.ui.refresh();
        return a;
    }

    /// A question with more than two answers, one below the other, and Cancel. Gives which; null while nobody said. `away` is
    /// set by Cancel, Escape and a press beside it.
    pub fn choose(f: *Frame, title: []const u8, words: []const u8, answers: []const []const u8, danger: bool, away: *bool) ?usize {
        const pad = 22;
        const w = 340;
        const room = w - 2 * pad;
        const s = style(.text, 13.5);
        const text_high = 20 * f.linesOf(s, words, room);
        const step = 32 + 8;
        const r = f.dialog(w, pad + 24 + 6 + text_high + 14 + step * @as(f32, @floatFromInt(answers.len + 1)) - 8 + pad, away);
        _ = f.put(style(.strong, 16), title, r.x + pad, r.y + pad + 11, .left, room, f.pal.ink);
        _ = f.wrapped(s, words, r.x + pad, r.y + pad + 40, room, 20, 6, f.pal.sub);
        var y = r.y + pad + 24 + 6 + text_high + 14;
        var got: ?usize = null;
        for (answers, 0..) |a, i| {
            if (f.buttonIn("answer", i, a, null, .{ .x = r.x + pad, .y = y, .w = room, .h = 32 }, .{ .how = if (danger) .danger else if (i == 0) .main else .plain })) got = i;
            y += step;
        }
        if (f.buttonIn("answer", answers.len, "Cancel", null, .{ .x = r.x + pad, .y = y, .w = room, .h = 32 }, .{ .how = if (danger) .plain else .bare })) away.* = true;
        if (!danger and f.keyHere(.enter)) got = 0;
        if (got != null or away.*) f.ui.refresh();
        return got;
    }

    pub const Line = struct { words: []const u8 = "", sign: ?Sign = null, tone: ?Tone = null, on: bool = false, bad: bool = false, can: bool = true };
    /// Opens the menu `name` with its corner at (x, y).
    pub fn openMenu(f: *Frame, name: []const u8, x: f32, y: f32) void {
        f.menu_open = idOf(name, 0);
        f.menu_at = .{ x, y };
        f.menu_pick = null;
        f.ui.refresh();
    }
    pub fn menuIsOpen(f: *const Frame, name: []const u8) bool {
        return f.menu_open == idOf(name, 0);
    }
    /// What lies over everything as long as the menu `name` is open, `w` × `h`: its plate. Null: it is closed. Escape and a
    /// press beside it close it.
    pub fn over(f: *Frame, name: []const u8, w: f32, h: f32) ?Rect {
        if (!f.menuIsOpen(name)) return null;
        const ui = f.ui;
        f.menu_seen = true;
        f.dialog_open = true;
        f.first_stop = f.stops.items.len;
        const r: Rect = .{ .x = @round(std.math.clamp(f.menu_at[0], 6, @max(6, f.size[0] - w - 6))), .y = @round(std.math.clamp(f.menu_at[1], 6, @max(6, f.size[1] - h - 6))), .w = w, .h = h };
        const away = ui.handle("away", .{ .x = 0, .y = 0, .w = f.size[0], .h = f.size[1] });
        while (ui.dragged(away)) |d| if (d.phase == .grab) f.closeMenu();
        f.sheet("menu", r, round.menu);
        if (f.keyHere(.escape)) f.closeMenu();
        return r;
    }
    pub fn closeMenu(f: *Frame) void {
        f.menu_open = 0;
        f.ui.refresh();
    }
    /// The menu, if it is open. Gives the line that was chosen. Words that are empty are a line between two parts.
    pub fn menu(f: *Frame, name: []const u8, lines: []const Line) ?usize {
        if (!f.menuIsOpen(name)) return null;
        const ui = f.ui;
        const s = style(.medium, 13);
        var w: f32 = 140;
        var h: f32 = 10;
        // Without a sign before any of them the words begin at the edge.
        const inset: f32 = for (lines) |*l| {
            if (l.sign != null or l.tone != null) break 36;
        } else 13;
        for (lines) |*l| {
            w = @max(w, @ceil(f.wide(s, l.words)) + inset + 16 + 10);
            h += if (l.words.len == 0) 9 else 32;
        }
        const r = f.over(name, w, h).?;
        for ([_]input.Key{ .down, .up }, [_]isize{ 1, -1 }) |key, by| if (f.keyHere(key)) {
            var i: isize = if (f.menu_pick) |p| @intCast(p) else if (by > 0) -1 else @intCast(lines.len);
            for (lines) |_| {
                i = @mod(i + by, @as(isize, @intCast(lines.len)));
                if (lines[@intCast(i)].words.len > 0 and lines[@intCast(i)].can) break;
            }
            f.menu_pick = @intCast(i);
            ui.refresh();
        };
        var got: ?usize = if (f.menu_pick) |p| (if (f.keyHere(.enter)) p else null) else null;
        var y = r.y + 5;
        for (lines, 0..) |*l, i| {
            if (l.words.len == 0) {
                f.hair(r.x + 10, y + 4, r.w - 20);
                y += 9;
                continue;
            }
            const b: Rect = .{ .x = r.x + 5, .y = y, .w = r.w - 10, .h = 32 };
            y += 32;
            const p: Press = if (l.can) f.pressWith("menu line", i, b, .{ .tab = false }) else .{};
            if (p.hit) got = i;
            f.element("menu line", i);
            f.row(.{ .x = b.x, .y = b.y + 1, .w = b.w, .h = 30 }, l.on, .{ .over = p.over or f.menu_pick == i, .down = p.down });
            const ink = if (!l.can) f.pal.dim.withAlpha(0.5) else if (l.bad) f.pal.bad else if (p.over) f.pal.ink else f.pal.txt;
            const mid = b.y + 16;
            if (l.tone) |t| f.circle(b.x + 18, mid, 4.5, t.on(&f.pal)) else if (l.sign) |g| f.sign(g, b.x + 18, mid, 16, ink);
            _ = f.put(s, l.words, b.x + inset, mid, .left, b.w - inset - 4, ink);
        }
        if (got != null) f.closeMenu();
        return got;
    }

    /// Short words at the bottom that go by themselves.
    pub fn say(f: *Frame, words: []const u8) void {
        f.sayWith(words, "");
    }
    /// The same with a button, such as "Undo". `said` tells when it was pressed.
    pub fn sayWith(f: *Frame, words: []const u8, button_: []const u8) void {
        f.said = .{ .button = button_, .until = f.ui.eventTime() + @as(u64, if (button_.len > 0) say_button_ns else say_ns) };
        f.said.len = @min(words.len, f.said.words.len);
        while (f.said.len < words.len and f.said.len > 0 and words[f.said.len] & 0xc0 == 0x80) f.said.len -= 1;
        @memcpy(f.said.words[0..f.said.len], words[0..f.said.len]);
        f.ui.refresh();
    }
    /// The button beside those words was pressed. True once.
    pub fn undone(f: *Frame) bool {
        defer f.said.pressed = false;
        return f.said.pressed;
    }
    fn note(f: *Frame) void {
        const q = &f.said;
        if (q.len == 0) return;
        const now = f.ui.time();
        if (now >= q.until) {
            q.len = 0;
            return;
        }
        f.ui.request(.{ .at = q.until });
        const s = style(.medium, 13);
        const bw: f32 = if (q.button.len > 0) f.buttonWidth(q.button, null, 12) + 8 else 0;
        const w = @min(f.size[0] - 24, @ceil(f.wide(s, q.words[0..q.len])) + 28 + bw);
        const r: Rect = .{ .x = @round((f.size[0] - w) / 2), .y = f.size[1] - 54, .w = w, .h = 38 };
        f.sheet("note", r, round.card);
        _ = f.put(s, q.words[0..q.len], r.x + 14, r.y + 19, .left, w - 28 - bw, f.pal.ink);
        if (bw > 0 and f.buttonIn("note button", 0, q.button, null, .{ .x = r.right() - bw + 1, .y = r.y + 6, .w = bw - 7, .h = 26 }, .{})) {
            q.pressed = true;
            q.len = 0;
            f.ui.refresh();
        }
    }

    /// Opens another program, such as `f.open(&.{ "ryo-settings", "privacy" })`, in front of this window.
    pub fn open(f: *Frame, argv: []const []const u8) void {
        f.window.open = f.arena.allocator().dupe([]const u8, argv) catch return;
    }
    /// To the clipboard, when the picture is done.
    pub fn copy(f: *Frame, words: []const u8) void {
        const mine = f.gpa.dupe(u8, words) catch return;
        if (f.window.copy) |old| f.gpa.free(old);
        f.window.copy = mine;
    }

    // ── drawing ──────────────────────────────────────────────────────────────────────────────

    pub const Side = enum { left, middle, right };
    /// One line, its middle at `mid`: from `x`, round it, or up to it. Cut with "…" past `room`. Gives its width.
    pub fn put(f: *Frame, s: text.Style, words: []const u8, x: f32, mid: f32, side: Side, room: ?f32, c: Color) f32 {
        if (words.len == 0 or (room != null and room.? <= 0)) return 0;
        const ui = f.ui;
        const full = text.measure(ui.fonts, s, words);
        const w = @min(full, room orelse full);
        const at = f.snap(switch (side) {
            .left => x,
            .middle => x - w / 2,
            .right => x - w,
        });
        _ = text.render.addMeasured(&ui.list, ui.fonts, s, at, mid - ui.fonts.get(s.face).lineHeight(s.size) / 2, c, words, full, room) catch |e| ui.fail(e);
        return w;
    }
    pub fn wide(f: *Frame, s: text.Style, words: []const u8) f32 {
        return text.measure(f.ui.fonts, s, words);
    }
    pub fn box(f: *Frame, r: Rect, s: draw.BoxStyle) void {
        f.ui.list.box(r, s, null) catch |e| f.ui.fail(e);
    }
    pub fn circle(f: *Frame, x: f32, y: f32, r: f32, c: Color) void {
        f.box(.{ .x = x - r, .y = y - r, .w = 2 * r, .h = 2 * r }, .{ .radius = r, .exponent = draw.circle_exponent, .fill = c });
    }
    /// Only its line.
    pub fn hoop(f: *Frame, x: f32, y: f32, r: f32, width: f32, c: Color) void {
        f.box(.{ .x = x - r, .y = y - r, .w = 2 * r, .h = 2 * r }, .{ .radius = r, .exponent = draw.circle_exponent, .fill = c.withAlpha(0), .border = .{ .width = width, .color = c } });
    }
    pub fn sign(f: *Frame, n: Sign, x: f32, mid: f32, size: f32, c: Color) void {
        const ui = f.ui;
        Signs.add(&ui.list, n, .{ .x = f.snap(x - size / 2), .y = f.snap(mid - size / 2), .w = size, .h = size }, c, ui.info.scale.factor()) catch |e| ui.fail(e);
    }
    /// An app's icon, or the sign where it has none. While it is being drawn nothing stands there.
    pub fn icon(f: *Frame, name: []const u8, instead: ?Sign, x: f32, mid: f32, size: f32, c: Color) void {
        const k = f.ui.info.scale.factor();
        const px: u32 = @intFromFloat(@round(size * k));
        if (name.len > 0) if (f.icons) |icons| switch (icons.get(.app, name, px)) {
            .coming => return,
            .none => {},
            .image => |image| {
                const side = @as(f32, @floatFromInt(px)) / k;
                return f.ui.list.image(.{ .rect = .{ .x = f.snap(x - side / 2), .y = f.snap(mid - side / 2), .w = side, .h = side }, .image = image }) catch |e| f.ui.fail(e);
            },
        };
        if (instead) |s| f.sign(s, x, mid, size, c);
    }
    /// A line one device pixel thick, two on a sharper screen.
    pub fn hair(f: *Frame, x: f32, y: f32, w: f32) void {
        f.box(.{ .x = x, .y = f.snap(y), .w = w, .h = f.thin() }, .{ .fill = f.pal.line });
    }
    pub fn upright(f: *Frame, x: f32, y: f32, h: f32) void {
        f.box(.{ .x = f.snap(x) - f.thin(), .y = y, .w = f.thin(), .h = h }, .{ .fill = f.pal.line });
    }
    pub fn thin(f: *const Frame) f32 {
        const k = f.ui.info.scale.factor();
        return @max(1, @floor(k)) / k;
    }
    /// The nearest place a device pixel starts.
    pub fn snap(f: *const Frame, at: f32) f32 {
        return f.ui.info.scale.snap(at) / f.ui.info.scale.factor();
    }
    /// What comes after it is one thing: only what changed of it is painted again.
    pub fn element(f: *Frame, name: []const u8, n: u64) void {
        f.ui.list.element(zui.ui.id.ofValue(zui.ui.id.of(f.ui.scopeId(), name), n)) catch |e| f.ui.fail(e);
    }
    pub fn clip(f: *Frame, r: Rect) void {
        f.ui.list.pushClip(r) catch |e| f.ui.fail(e);
    }
    pub fn unclip(f: *Frame) void {
        f.ui.list.popClip() catch |e| f.ui.fail(e);
    }
};
