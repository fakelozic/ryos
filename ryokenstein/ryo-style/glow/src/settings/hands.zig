//! Keys and the wheel. What is pressed with the mouse the views take themselves.

const std = @import("std");
const zui = @import("zui");
const Name = @import("../app.zig").Name;
const kit = @import("../kit.zig");
const pal = @import("pal.zig");
const pages = @import("pages.zig");
const state = @import("state.zig");
const view = @import("view.zig");
const Settings = state.Settings;
const Id = state.Id;
const Act = state.Act;
const KeyEvent = zui.input.KeyEvent;
const second = std.time.ns_per_s;

/// What only the window can do.
pub const Wants = enum { nothing, paste, copy, cut };

/// How far one press of an arrow moves the page.
const step = 60;

pub fn key(s: *Settings, k: *const KeyEvent) Wants {
    if (!k.down() or k.key.isModifier() or k.key.isLock()) return .nothing;
    s.pointed = false;
    s.stir();
    const held = k.state == .repeated;
    const m = k.mods;
    if (s.dialog) |*d| if (d.what == .keys) {
        shortcut(s, k);
        return .nothing;
    };
    if (m.ctrl and !m.alt and !m.super and !held and (k.isKey(.q) or k.isKey(.w))) {
        s.asks.close = true;
        return .nothing;
    }
    if (k.key == .tab and !m.ctrl and !m.alt and !m.super) {
        s.menu = null;
        s.tabbed(m.shift);
        return .nothing;
    }
    if (s.dialog != null) return asked(s, k);
    if (s.viewer != null) {
        seen(s, k);
        return .nothing;
    }
    if (m.alt and !m.ctrl and !m.super and (k.key == .left or k.key == .right)) {
        s.travel(if (k.key == .left) -1 else 1);
        return .nothing;
    }
    if (s.menu != null) {
        listed(s, k);
        return .nothing;
    }
    const f = typed(s);
    if (m.ctrl and !held and k.isKey(.f) or f == null and m.types() and std.mem.eql(u8, k.text(), "/")) {
        s.settle();
        s.leaveField();
        s.take(.{ .what = .search });
        s.field.pickAll();
        return .nothing;
    }
    if (f) |q| {
        if (m.ctrl and !m.alt and !m.super and !held) {
            if (k.isKey(.v)) return .paste;
            if (k.isKey(.c)) return if (q.picked().len > 0) .copy else .nothing;
            if (k.isKey(.x)) return if (q.picked().len > 0) .cut else .nothing;
        }
        const before = kit.hash(q.text());
        if (zui.runner.fieldKey(q, s.app.gpa, k)) {
            if (q == &s.field and kit.hash(q.text()) != before) s.searched();
            return .nothing;
        }
    }
    if (m.ctrl or m.alt or m.super) return .nothing;
    if (k.key == .escape) {
        if (held) return .nothing;
        if (s.editing != null) s.editing = null else if (s.field.text().len > 0) s.clearSearch() else if (s.window == .walls) s.asks.close = true else s.focus = null;
        return .nothing;
    }
    if (f != null and f.? == &s.field) return find(s, k);
    if (s.editing != null) {
        if (isEnter(k) and !held) s.leaveField();
        return .nothing;
    }
    page(s, k, held);
    return .nothing;
}

fn isEnter(k: *const KeyEvent) bool {
    return k.key == .enter or k.key == .kp_enter;
}

/// The field that is typed in.
pub fn typed(s: *Settings) ?*zui.Field {
    if (s.dialog != null or s.viewer != null or s.menu != null) return null;
    if (s.editing != null) return &s.edit;
    return if (s.focused(.{ .what = .search })) &s.field else null;
}
/// What was copied elsewhere goes in where one types.
pub fn paste(s: *Settings, words: []const u8) void {
    if (s.dialog) |*d| {
        if (!d.secret) return;
        d.ask.add(std.mem.trimEnd(u8, words, "\r\n"));
        d.ready = d.ask.can();
        return s.stir();
    }
    const f = typed(s) orelse return;
    f.paste(s.app.gpa, words);
    if (f == &s.field) s.searched() else s.stir();
}
/// What was selected was taken away.
pub fn cut(s: *Settings) void {
    const f = typed(s) orelse return;
    f.put(s.app.gpa, "");
    if (f == &s.field) s.searched() else s.stir();
}

/// In the search: up and down go through what was found.
fn find(s: *Settings, k: *const KeyEvent) Wants {
    if (s.window == .walls) {
        // On to the first of the pictures.
        if ((k.key == .down or isEnter(k)) and s.order.items.len > 0) {
            s.focus = .{ .what = .wall, .n = kit.hash(s.wallsNow()[s.order.items[0]].slice()) };
            s.ringed = true;
            s.reveal = true;
        }
        return .nothing;
    }
    const n = s.hits.len;
    switch (k.key) {
        .up, .down => if (n > 0) {
            s.cursor = if (k.key == .up) (s.cursor + n - 1) % n else (s.cursor + 1) % n;
            s.reveal = true;
        },
        .page_up, .page_down => scroll(s, k.key),
        .enter, .kp_enter => if (k.state == .pressed) s.hit(s.cursor),
        else => {},
    }
    return .nothing;
}

/// On a page. What has the keys takes those it knows, the others move the page.
fn page(s: *Settings, k: *const KeyEvent, held: bool) void {
    const id = s.focus orelse return scroll(s, k.key);
    if (s.window == .walls and id.what == .wall and k.key == .delete and !held) return s.set(.{ .what = .remove, .n = id.n }, .press);
    const act: Act = switch (k.key) {
        .space, .enter, .kp_enter => {
            if (held) return;
            s.ringed = true;
            if (id.what == .name or id.what == .trying) return s.enterField(id);
            s.act = .{ .id = id, .act = .press };
            return;
        },
        .left => .less,
        .right => .more,
        .up => .up,
        .down => .down,
        .home => .first,
        .end => .last,
        else => return scroll(s, k.key),
    };
    switch (id.what) {
        .wall, .plain, .monitor => if (beside(s, id, act)) return,
        .nav => {
            s.ringed = true;
            s.act = .{ .id = id, .act = act };
            return;
        },
        else => for (s.rowsNow()) |g| for (g.rows) |*r| if (r.id.eql(id)) switch (r.kind) {
            .range, .volume => {
                s.ringed = true;
                s.act = .{ .id = id, .act = act };
                return;
            },
            .choice, .minis, .count => if (act != .up and act != .down) {
                s.ringed = true;
                s.act = .{ .id = id, .act = act };
                return;
            },
            .select => if (act == .up or act == .down) return s.openMenu(id),
            else => {},
        },
    }
    scroll(s, k.key);
}

/// Another one of the same kind gets the keys: a wallpaper, a colour. False: there is none that way.
fn beside(s: *Settings, id: Id, act: Act) bool {
    // Among its own kind only: a card's small buttons are stops too.
    var many: usize = 0;
    var at: ?usize = null;
    for (s.stops.items) |q| if (q.id.what == id.what) {
        if (q.id.eql(id)) at = many;
        many += 1;
    };
    const now = at orelse return false;
    if ((act == .up or act == .down) and id.what != .wall) return false;
    const by: usize = if (act == .up or act == .down) s.columns else 1;
    const next = switch (act) {
        .less, .up => if (now >= by) now - by else return act == .less,
        .more, .down => if (now + by < many) now + by else return act == .more,
        .first => 0,
        .last => many - 1,
        .press => now,
    };
    var left = next;
    for (s.stops.items) |q| if (q.id.what == id.what) {
        if (left == 0) {
            s.focus = q.id;
            break;
        }
        left -= 1;
    };
    s.ringed = true;
    s.reveal = true;
    return true;
}

fn scroll(s: *Settings, k: zui.input.Key) void {
    const most = s.scroll.most;
    const far = s.scroll.area.h - 40;
    s.scroll.wheel(&s.app, switch (k) {
        .up => -step,
        .down => step,
        .page_up => -far,
        .page_down => far,
        .home => -most,
        .end => most,
        else => return,
    });
}

/// In an open list.
fn listed(s: *Settings, k: *const KeyEvent) void {
    const q = &s.menu.?;
    const all = view.choicesOf(s, q.id) orelse return;
    const n = all.names.len;
    if (n == 0) return;
    const held = k.state == .repeated;
    const few = 10;
    const at: usize = switch (k.key) {
        .up => q.at -| 1,
        .down => @min(n - 1, q.at + 1),
        .page_up => q.at -| few,
        .page_down => @min(n - 1, q.at + few),
        .home => 0,
        .end => n - 1,
        .escape => {
            s.menu = null;
            return;
        },
        .enter, .kp_enter => {
            if (held) return;
            const id = q.id;
            const pick = @min(q.at, n - 1);
            s.menu = null;
            if (pick != all.now) s.set(id, .{ .pick = pick });
            return;
        },
        else => blk: {
            if (!k.mods.types() or k.text().len == 0) return;
            // The letters of a name, one soon after the other.
            var b: [64]u8 = undefined;
            const was = if (s.app.time -| q.typed_at < second) q.typed.slice() else "";
            const words = std.fmt.bufPrint(&b, "{s}{s}", .{ was, k.text() }) catch return;
            q.typed_at = s.app.time;
            q.typed = .of(words);
            for (all.names, 0..) |name, i| if (std.ascii.startsWithIgnoreCase(name, words)) break :blk i;
            return;
        },
    };
    q.at = at;
    q.follow = true;
}

/// In a question.
fn asked(s: *Settings, k: *const KeyEvent) Wants {
    const d = &s.dialog.?;
    const held = k.state == .repeated;
    if (k.key == .escape) {
        if (!held) s.answer(false);
        return .nothing;
    }
    if (d.secret and d.ask.state != .trying) {
        if (k.mods.ctrl and !held and k.isKey(.v)) return .paste;
        if (k.key == .backspace) {
            d.ask.back(k.mods.ctrl);
            d.ready = d.ask.can();
            return .nothing;
        }
        const on = s.focus != null and (s.focus.?.what == .no or s.focus.?.what == .yes);
        if (k.mods.types() and k.text().len > 0 and !(on and k.key == .space)) {
            d.ask.add(k.text());
            d.ready = d.ask.can();
            return .nothing;
        }
        if (k.mods.ctrl and k.isKey(.a)) d.ask.all = d.ask.secret.len > 0;
    }
    if (held or !k.mods.none()) return .nothing;
    switch (k.key) {
        .enter, .kp_enter => {
            // What would be gone wants its button chosen: at first the keys only come to the other one.
            const gone = d.what == .clear or d.what == .forget or d.what == .reset_keys;
            if (gone and s.focus == null) {
                s.focus = .{ .what = .no };
                s.ringed = true;
            } else s.answer(!s.focused(.{ .what = .no }));
        },
        .space => if (s.focus) |id| {
            s.act = .{ .id = id, .act = .press };
        },
        .left, .right => if (!d.secret or s.focus != null) s.tabbed(k.key == .left),
        else => {},
    }
    return .nothing;
}

/// While a wallpaper is seen large.
fn seen(s: *Settings, k: *const KeyEvent) void {
    if (!k.mods.none()) return;
    switch (k.key) {
        .left => s.lookOn(-1),
        .right => s.lookOn(1),
        .escape => s.lookOn(null),
        .enter, .kp_enter, .space => if (k.state == .pressed) {
            if (s.focus) |id| {
                s.act = .{ .id = id, .act = .press };
            } else if (k.key != .space) s.lookOn(0);
        },
        else => {},
    }
}

/// While new keys for a shortcut are chosen, every key is one of them.
fn shortcut(s: *Settings, k: *const KeyEvent) void {
    if (k.state == .repeated) return;
    const m = k.mods;
    if (m.none() or m.only(.{ .shift = true }) and k.key == .tab) switch (k.key) {
        .escape => return s.answer(false),
        .tab => return s.tabbed(m.shift),
        .enter, .kp_enter => if (s.focused(.{ .what = .no })) return s.answer(false) else if (s.dialog.?.ready) return s.answer(true),
        .space => if (s.focus) |id| {
            s.act = .{ .id = id, .act = .press };
            return;
        },
        else => {},
    };
    var name: [16]u8 = undefined;
    const last = called(k, &name) orelse return;
    var b: [96]u8 = undefined;
    const words = std.fmt.bufPrint(&b, "{s}{s}{s}{s}{s}", .{ if (m.super) "Super + " else "", if (m.ctrl) "Ctrl + " else "", if (m.alt) "Alt + " else "", if (m.shift) "Shift + " else "", last }) catch return;
    s.bound(words, if (m.none()) "Add Ctrl, Alt, Shift or Super." else if (m.types() and k.text().len > 0) "Add Ctrl, Alt or Super." else null);
}

/// The key as XKB calls it, with a space for its underscore. Letters are large, as they are on the keys.
fn called(k: *const KeyEvent, b: *[16]u8) ?[]const u8 {
    if (k.label >= 'a' and k.label <= 'z') {
        b[0] = std.ascii.toUpper(@intCast(k.label));
        return b[0..1];
    }
    return switch (k.key) {
        .escape => "Escape",
        .tab => "Tab",
        .space => "Space",
        .enter => "Return",
        .kp_enter => "KP Enter",
        .backspace => "BackSpace",
        .delete => "Delete",
        .insert => "Insert",
        .home => "Home",
        .end => "End",
        .page_up => "Page Up",
        .page_down => "Page Down",
        .left => "Left",
        .right => "Right",
        .up => "Up",
        .down => "Down",
        .print => "Print",
        .menu => "Menu",
        .minus => "minus",
        .equal => "equal",
        .comma => "comma",
        .dot => "period",
        .slash => "slash",
        .semicolon => "semicolon",
        .apostrophe => "apostrophe",
        .grave => "grave",
        .backslash => "backslash",
        .left_bracket => "bracketleft",
        .right_bracket => "bracketright",
        .digit_1, .digit_2, .digit_3, .digit_4, .digit_5, .digit_6, .digit_7, .digit_8, .digit_9, .digit_0 => {
            b[0] = '0' + k.key.digit().?;
            return b[0..1];
        },
        .f1, .f2, .f3, .f4, .f5, .f6, .f7, .f8, .f9, .f10, .f11, .f12 => std.ascii.upperString(b, @tagName(k.key)),
        else => if (k.label == 0 and k.key.letter() != null) std.ascii.upperString(b, @tagName(k.key)) else null,
    };
}

/// The two buttons at the side of a mouse: a page back, and on again.
pub fn travel(s: *Settings, by: i2) void {
    if (s.dialog != null or s.viewer != null) return;
    s.menu = null;
    s.travel(by);
}

/// The wheel moves what the mouse is on. `steps`: 120 for each notch of a mouse. `far`: a touchpad's own way.
pub fn wheel(s: *Settings, x: f32, y: f32, steps: i32, far: f32) void {
    if (s.dialog != null or s.viewer != null) return;
    const by = if (steps != 0) @as(f32, @floatFromInt(steps)) / 120 * step else far;
    if (by == 0) return;
    if (s.menu) |*q| {
        if (q.scroll.area.contains(x, y)) q.scroll.wheel(&s.app, by);
        return;
    }
    if (y < pal.head) return;
    const rail = s.scroll.area.x;
    (if (x < rail) &s.nav else &s.scroll).wheel(&s.app, by);
}
