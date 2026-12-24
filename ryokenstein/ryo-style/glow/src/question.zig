//! A question, the same everywhere. What it is about stands before one large line and a quiet one, in the middle of
//! both. Below, from edge to edge: what is typed, two answers. Three sizes of words, and besides the title only one
//! thing that is loud: the answer that does it. A wrong password turns the upper part warm, until the next letter.

const std = @import("std");
const zui = @import("zui");
const kit = @import("kit.zig");
const look = @import("look.zig");
const polkit_words = @import("polkit_words.zig");
const App = @import("app.zig").App;
const Secret = @import("admin.zig").Secret;
const Ui = zui.Ui;
const Rect = zui.draw.Rect;
const Track = zui.motion.Track;
const style = kit.style;
const put = kit.put;

pub const wide = 372;

const title_face = style(.bold, 20);
const words_face = style(.text, 14.5);
const button_face = style(.medium, 14.5);
/// From one line to the next.
const title_line = 26;
const line = 20;
/// What it is about is at least so high.
const least = 32;
/// Its two edges.
const side = 20;
/// Between what belongs together, and between one part and the next.
const near = 4;
const apart = 20;
/// The answers, and what is typed in.
const high = 36;
const field = 40;
/// Beside a title alone, and beside a title with words.
const sign_size = [2]f32{ 30, 36 };
const app_size = [2]f32{ 32, 40 };
/// Between what it is about and the words.
const beside = 14;

/// What it is about.
pub const Art = union(enum) {
    sign: kit.Sign,
    app: struct { icon: []const u8, name: []const u8 },
    /// A small screen that counts: the seconds that are left, and the part of all of them.
    count: struct { left: u32, part: f32 },

    /// What is seen of it. A sign has 20 steps, and the padlock and the bin are narrow ones.
    fn width(a: Art, large: bool) f32 {
        return switch (a) {
            .sign => |s| sign_size[@intFromBool(large)] / 20 * @as(f32, switch (s) {
                .padlock => 12,
                .trash => 15,
                .wifi => 18,
                else => 16,
            }),
            // Its picture ends a little inside of its square.
            .app => app_size[@intFromBool(large)] - 4,
            .count => 62,
        };
    }
};

/// Apps, shown by their icons.
pub const Shown = struct {
    list: [7]struct { icon: []const u8, name: []const u8 } = undefined,
    len: usize = 0,
    more: usize = 0,
};

pub const Password = struct {
    secret: *const Secret,
    hint: []const u8,
    /// Its letters can be read.
    shown: bool = false,
    /// All of it is picked: the next letter takes its place.
    all: bool = false,
};

pub const Question = struct {
    art: Art,
    title: []const u8,
    words: []const u8 = "",
    apps: Shown = .{},
    /// `words` are keys that were pressed, or something about keys, which gets as much room.
    keys: enum { no, said, pressed } = .no,
    /// The head says this instead: what went wrong, and what now.
    wrong: ?[]const u8 = null,
    then: []const u8 = "",
    /// It is the password that is wrong.
    bad: bool = false,
    password: ?Password = null,
    /// It is being tried.
    busy: bool = false,
    /// Null: there is only `no`.
    yes: ?[]const u8,
    no: []const u8 = "Cancel",
    /// `yes` can be pressed.
    ready: bool = true,
    /// Neither answer is the one to take.
    even: bool = false,
    /// What the keys are on.
    on: On = .nothing,
};

pub const On = enum { nothing, yes, no };

/// What moves in it.
pub const Moves = struct {
    wrong: Track = .{},
    shut: Track = .{},
    breath: Track = .{},
    run: Track = .{},
    was: bool = false,
    ready: bool = false,
    said: [64]u8 = undefined,
    said_len: usize = 0,
    then: [256]u8 = undefined,
    then_len: usize = 0,
};

pub const Said = struct { yes: Rect, no: Rect, hit: enum { nothing, yes, no, eye } = .nothing };

const Lines = struct { title: [3][]const u8 = undefined, titles: usize, words: [8][]const u8 = undefined, count: usize, large: bool };
fn linesOf(fonts: *const zui.text.Fonts, q: *const Question) Lines {
    var l: Lines = .{ .titles = 0, .count = 0, .large = q.keys != .no or q.words.len > 0 or q.then.len > 0 };
    const room = wide - 2 * side - q.art.width(l.large) - beside;
    l.titles = @min(l.title.len, kit.wrap(fonts, title_face, q.title, room, &l.title));
    if (l.titles > 1) l.large = true;
    if (q.keys == .no and q.words.len > 0) l.count = @min(l.words.len, kit.wrap(fonts, words_face, q.words, room, &l.words));
    // There is room for why it went wrong, an empty line until it says so.
    if (q.then.len > 0 and l.count == 0) {
        l.words[0] = "";
        l.count = 1;
    }
    return l;
}
/// Down to the end of its words.
fn upper(q: *const Question, l: *const Lines) f32 {
    const words = if (q.keys != .no) 34 else if (l.count == 0) 0 else near + line * @as(f32, @floatFromInt(l.count));
    return side + @max(least, title_line * @as(f32, @floatFromInt(l.titles)) + words);
}
pub fn height(fonts: *const zui.text.Fonts, q: *const Question) f32 {
    const l = linesOf(fonts, q);
    const apps: f32 = if (q.apps.len > 0) 14 + 32 else 0;
    return upper(q, &l) + apps + @as(f32, if (q.password != null) apart + field else 0) + apart + high + side;
}

/// `r` is its card, as high as `height` says.
pub fn view(ui: *Ui, app: *App, r: Rect, q: *const Question, m: *Moves) Said {
    const p = &app.pal;
    kit.element(ui, "question");
    const l = linesOf(ui.fonts, q);
    const x = r.x + side;
    const w = r.w - 2 * side;
    const from = x + q.art.width(l.large) + beside;
    const room = r.right() - side - from + 2;
    var y = r.y + side;
    drawArt(ui, app, q, m, x, (y + r.y + upper(q, &l)) / 2, l.large);
    if (!l.large) y += (least - title_line) / 2;
    for (l.title[0..l.titles]) |words| {
        _ = put(ui, title_face, words, from, y + title_line / 2, .left, room, p.ink);
        y += title_line;
    }
    switch (q.keys) {
        .pressed => _ = caps(ui, app, from, y + 10 + 12, q.words),
        .said => _ = put(ui, words_face, q.words, from, y + 10 + 10, .left, room, p.sub),
        .no => y += near,
    }
    {
        for (l.words[0..l.count]) |words| {
            _ = put(ui, words_face, words, from, y + line / 2, .left, room, p.sub);
            y += line;
        }
    }
    y = r.y + upper(q, &l);
    if (q.apps.len > 0) {
        y += 14;
        var at = x + 16 - 2;
        for (q.apps.list[0..q.apps.len]) |a| {
            kit.icon(ui, app, a.icon, a.name, at, y + 16, 32, 1);
            at += 32 + 8;
        }
        var b: [12]u8 = undefined;
        if (q.apps.more > 0) _ = put(ui, style(.medium, 14.5), std.fmt.bufPrint(&b, "+{d}", .{q.apps.more}) catch "", at - 12, y + 16, .left, null, p.sub);
        y += 32;
    }
    // The warm part ends well above what is typed in, so that neither lies on the other.
    drawWrong(ui, app, r, y + apart / 2 - 2, l.large, q, m);

    var said: Said = .{ .yes = .{ .x = 0, .y = 0, .w = 0, .h = 0 }, .no = undefined };
    if (q.password) |*s| if (drawPassword(ui, app, .{ .x = x, .y = y + apart, .w = w, .h = field }, s, q)) {
        said.hit = .eye;
    };
    // Both are as wide as each other. The one that does it is at the right, where one ends reading.
    const top = r.bottom() - side - high;
    const half = (w - 8) / 2;
    said.no = .{ .x = x, .y = top, .w = if (q.yes == null) w else half, .h = high };
    if (button(ui, app, "no", q.no, said.no, .plain, true, q.on == .no)) said.hit = .no;
    if (q.yes) |yes| {
        said.yes = .{ .x = x + half + 8, .y = top, .w = half, .h = high };
        if (button(ui, app, "go", yes, said.yes, if (q.even) .plain else .solid, q.ready, q.on == .yes)) said.hit = .yes;
    }
    return said;
}

fn drawArt(ui: *Ui, app: *App, q: *const Question, m: *Moves, left: f32, mid: f32, large: bool) void {
    const p = &app.pal;
    // While it is tried, it breathes.
    var seen: f32 = 1;
    if (q.busy and app.choices().motion > 0 and ui.motion) {
        const to: f32 = if (m.breath.target > 0.5) 1 else 0;
        const at = app.slideIn(ui, &m.breath, to, 3);
        if (at == to) _ = app.slideIn(ui, &m.breath, 1 - to, 3);
        seen = 1 - 0.65 * at;
    } else m.breath.jump(0) catch {};
    switch (q.art) {
        .sign => |s| kit.signAt(ui, app, s, left + q.art.width(large) / 2, mid, sign_size[@intFromBool(large)], p.ink.withAlpha(seen), p.cool.withAlpha(seen)),
        .app => |a| kit.icon(ui, app, a.icon, a.name, left + q.art.width(large) / 2, mid, app_size[@intFromBool(large)], seen),
        .count => |c| {
            const s: Rect = .{ .x = left, .y = mid - 18, .w = 62, .h = 36 };
            kit.box(ui, s, .{ .radius = 7, .exponent = look.exponent, .fill = p.flat, .border = .{ .width = 1, .color = p.hair } });
            // Its edge gets shorter with each second, and rests in between.
            if (!m.ready) m.run.jump(c.part) catch {};
            m.ready = true;
            const part = app.slide(ui, &m.run, c.part);
            edge(ui, s, part, p.ink);
            var b: [12]u8 = undefined;
            _ = put(ui, style(.medium, 17), std.fmt.bufPrint(&b, "{d}", .{c.left}) catch "", s.x + s.w / 2, mid, .middle, null, p.ink);
        },
    }
}

/// The part of an edge that is left, 2 wide. It goes from the upper left corner, round to the right.
fn edge(ui: *Ui, r: Rect, part: f32, color: zui.draw.Color) void {
    const c = 6;
    var gone = (1 - std.math.clamp(part, 0, 1)) * 2 * (r.w + r.h - 2 * c);
    const sides = [_]struct { r: Rect, long: f32 }{
        .{ .r = .{ .x = r.x, .y = r.y, .w = r.w, .h = c }, .long = r.w },
        .{ .r = .{ .x = r.right() - c, .y = r.y + c, .w = c, .h = r.h - 2 * c }, .long = r.h - 2 * c },
        .{ .r = .{ .x = r.x, .y = r.bottom() - c, .w = r.w, .h = c }, .long = r.w },
        .{ .r = .{ .x = r.x, .y = r.y + c, .w = c, .h = r.h - 2 * c }, .long = r.h - 2 * c },
    };
    for (sides, 0..) |s, i| {
        const off = @min(gone, s.long);
        gone -= off;
        if (off >= s.long) continue;
        var q = s.r;
        switch (i) {
            0 => q = .{ .x = q.x + off, .y = q.y, .w = q.w - off, .h = q.h },
            1 => q = .{ .x = q.x, .y = q.y + off, .w = q.w, .h = q.h - off },
            2 => q.w -= off,
            else => q.h -= off,
        }
        kit.clip(ui, q);
        kit.box(ui, r, .{ .radius = 7, .exponent = look.exponent, .border = .{ .width = 2, .color = color } });
        kit.unclip(ui);
    }
}

/// What went wrong lies where the title and its words were: nothing moves for it.
fn drawWrong(ui: *Ui, app: *App, r: Rect, end: f32, large: bool, q: *const Question, m: *Moves) void {
    const p = &app.pal;
    if (q.wrong) |w| {
        // It is still read while it fades.
        m.said_len = @min(m.said.len, w.len);
        @memcpy(m.said[0..m.said_len], w[0..m.said_len]);
        m.then_len = @min(m.then.len, q.then.len);
        @memcpy(m.then[0..m.then_len], q.then[0..m.then_len]);
        if (!m.was) m.shut.jump(1) catch {};
    }
    m.was = q.wrong != null;
    const t = app.slideIn(ui, &m.wrong, if (m.was) 1 else 0, 0.8);
    const shut = app.slideIn(ui, &m.shut, 0, 2.6);
    if (t <= 0.004) return;
    kit.element(ui, "wrong");
    kit.clip(ui, .{ .x = r.x, .y = r.y, .w = r.w, .h = @round(end) - r.y });
    defer kit.unclip(ui);
    kit.box(ui, r, .{ .radius = look.round, .exponent = look.exponent, .fill = p.hot.withAlpha(t) });
    const ink = p.hot_ink.withAlpha(t);
    const x = r.x + side;
    const from = x + q.art.width(large) + beside;
    const mid = @round((r.y + end) / 2);
    const top = mid - @as(f32, if (m.then_len > 0) (title_line + near + line) / 2 else title_line / 2);
    // The padlock snaps shut.
    kit.signAt(ui, app, .padlock, x + q.art.width(large) / 2, mid - 6 * shut, sign_size[@intFromBool(large)] * (1 + 0.2 * shut), ink, ink);
    _ = put(ui, title_face, m.said[0..m.said_len], from, top + title_line / 2, .left, r.right() - side - from, ink);
    if (m.then_len > 0) _ = put(ui, words_face, m.then[0..m.then_len], from, top + title_line + near + line / 2, .left, r.right() - side - from, ink);
}

/// True: its eye was pressed.
fn drawPassword(ui: *Ui, app: *App, r: Rect, s: *const Password, q: *const Question) bool {
    const p = &app.pal;
    kit.element(ui, "password");
    const bad = q.bad;
    kit.box(ui, r, .{ .radius = look.inner, .exponent = look.exponent, .fill = p.flat, .border = .{ .width = if (bad) 2 else 1, .color = if (bad) p.hot else p.ink.withAlpha(if (p.light) 0.46 else 0.36) } });
    const text = s.secret.buf[0..s.secret.len];
    const mid = r.y + r.h / 2;
    const in: Rect = .{ .x = r.x + 12, .y = r.y + 2, .w = r.w - 12 - if (text.len > 0) @as(f32, 40) else 12, .h = r.h - 4 };
    const face = style(.text, 15);
    var long: f32 = 0;
    if (text.len > 0) {
        const step = 10;
        long = if (s.shown) kit.wide(ui, face, text) else step * @as(f32, @floatFromInt(s.secret.count())) - 2;
        kit.clip(ui, in);
        defer kit.unclip(ui);
        // Its end is always in sight.
        const x = in.x - @max(0, long + 4 - in.w);
        if (s.all) kit.box(ui, .{ .x = x - 2, .y = mid - 10, .w = long + 4, .h = 20 }, .{ .radius = 3, .fill = p.cool.withAlpha(0.35) });
        const fade: f32 = if (q.busy) 0.55 else 1;
        if (s.shown) {
            _ = put(ui, face, text, x, mid, .left, null, p.ink.withAlpha(fade));
        } else for (0..s.secret.count()) |i| {
            const c = x + 4 + step * @as(f32, @floatFromInt(i));
            if (c > in.x - 4) kit.circle(ui, c, mid, 3.5, p.ink.withAlpha(fade));
        }
    } else _ = put(ui, face, s.hint, in.x + 4, mid, .left, in.w - 4, p.sub);
    if (!q.busy and !s.all) kit.box(ui, .{ .x = kit.onPixel(ui, in.x + @min(in.w - 2, long + if (text.len > 0) @as(f32, 3) else 0)), .y = mid - 9, .w = 2 * kit.thin(ui), .h = 18 }, .{ .fill = p.hot });
    if (text.len == 0 or q.busy) return false;
    return kit.small(ui, app, "eye", if (s.shown) .eye_off else .eye, r.right() - 4 - 28, mid, null);
}

const Kind = enum { solid, plain };

fn button(ui: *Ui, app: *App, name: []const u8, words: []const u8, r: Rect, kind: Kind, ready: bool, on: bool) bool {
    const p = &app.pal;
    const h = kit.press(ui, name, r);
    kit.element(ui, name);
    const over = h.over and ready;
    // One that can't be pressed yet isn't a pale loud one: it is quiet.
    const loud = kind == .solid and ready;
    kit.plate(ui, r, if (loud) (if (over) p.hot.mix(p.ink, 0.12) else p.hot) else if (!ready) p.flat else if (over) p.track else p.on);
    if (on) kit.box(ui, .{ .x = r.x - 3, .y = r.y - 3, .w = r.w + 6, .h = r.h + 6 }, .{ .radius = look.inner + 3, .exponent = look.exponent, .border = .{ .width = 2, .color = p.cool } });
    _ = put(ui, button_face, words, r.x + r.w / 2, r.y + r.h / 2, .middle, r.w - 12, if (loud) p.hot_ink else if (ready) p.ink else p.dim);
    return h.hit and ready;
}

/// Keys, each on a plate of its own: "Super + Q".
fn caps(ui: *Ui, app: *App, from: f32, mid: f32, words: []const u8) f32 {
    const p = &app.pal;
    const face = style(.medium, 13);
    var x = from;
    var it = std.mem.splitSequence(u8, words, " + ");
    while (it.next()) |w| {
        const r: Rect = .{ .x = x, .y = mid - 12, .w = @ceil(kit.wide(ui, face, w)) + 16, .h = 24 };
        kit.level(ui, r.x + 3, r.bottom(), r.w - 6, p.track);
        kit.plate(ui, r, p.on);
        _ = put(ui, face, w, r.x + 8, mid, .left, null, p.txt);
        x += r.w + 4;
    }
    return x - 4 - from;
}

// ── the panel's ──────────────────────────────────────────────────────────────────────────────

/// What the panel asks now, or what it waits for at the end. `b`: room for its words.
pub fn now(app: *App, b: *[600]u8) ?Question {
    const a = app.ask orelse return if (app.end.way != null and app.end.seen) app.end.card(app, b) else null;
    // A very long name isn't told to its end.
    const name = short(a.app.slice());
    var q: Question = switch (a.what) {
        .restart, .off, .leave => return app.end.question(app, a, b),
        .wifi => .{
            .art = .{ .sign = .wifi },
            .title = std.fmt.bufPrint(b, "{s} to {s}{s}", if (a.state == .trying) .{ "Connecting", name, "…" } else .{ "Connect", name, "?" }) catch "Connect?",
            .yes = "Connect",
        },
        // For a program that has no app, the padlock.
        .root => blk: {
            const known = app.apps.find(name);
            const said = polkit_words.say(b[0..200], a.action.slice(), a.words.slice(), a.line.slice());
            break :blk .{
                .art = if (known) |k| .{ .app = .{ .icon = k.icon, .name = short(k.name) } } else .{ .sign = .padlock },
                .title = said.title,
                .words = said.words,
                .yes = said.yes,
            };
        },
        .admin => blk: {
            const known = app.apps.find(a.app.slice());
            const called = if (known) |k| short(k.name) else name;
            break :blk .{
                .art = .{ .app = .{ .icon = if (known) |k| k.icon else "", .name = called } },
                .title = std.fmt.bufPrint(b, "Open {s} with sudo?", .{called}) catch "Open with sudo?",
                .yes = "Open with sudo",
            };
        },
    };
    withPassword(&q, a, app.time, b[400..]);
    q.on = a.on;
    return q;
}
pub fn short(name: []const u8) []const u8 {
    var n = @min(name.len, 44);
    while (n < name.len and n > 0 and name[n] & 0xc0 == 0x80) n -= 1;
    return name[0..n];
}

/// What a question with a password is like at the moment.
pub fn withPassword(q: *Question, a: *const @import("app.zig").Ask, time: u64, b: []u8) void {
    const wifi = a.what == .wifi;
    if (a.until != 0) {
        const left = (a.until -| time + std.time.ns_per_s - 1) / std.time.ns_per_s;
        q.wrong = std.fmt.bufPrint(b, "Try again in {d} second{s}", .{ left, if (left == 1) "" else "s" }) catch "Try again soon";
        q.bad = true;
    } else if (a.state == .wrong) {
        q.wrong = switch (a.fault) {
            .password => "Wrong password",
            .unchecked => "Couldn’t check the password",
            .locked => "Account locked",
            .denied => "You can’t use sudo",
            .broken => if (wifi) "Couldn’t connect" else switch (q.art) {
                .app => |x| std.fmt.bufPrint(b, "Couldn’t open {s}", .{x.name}) catch "Couldn’t open it",
                else => "Couldn’t change it",
            },
        };
        q.then = if (wifi and a.fault == .password) "" else a.why.slice();
        q.bad = a.fault == .password;
    }
    q.password = .{ .secret = &a.secret, .hint = if (wifi) "Wi-Fi password" else if (a.whose.len > 0) if (std.mem.eql(u8, a.whose.slice(), "root")) "Root password" else (std.fmt.bufPrint(b[100..], "{s}’s password", .{short(a.whose.slice())}) catch "Password") else "Your password", .shown = a.shown, .all = a.all };
    q.busy = a.state == .trying;
    q.ready = a.can();
}

/// Where it is: a network's under or over the sign of the internet, what is waited for at the bottom, all else in the
/// middle, a little higher.
pub fn place(app: *App, fonts: *const zui.text.Fonts) ?Rect {
    var b: [600]u8 = undefined;
    const q = now(app, &b) orelse return null;
    const size: [2]f32 = .{ wide, height(fonts, &q) };
    const w, const h = app.screen;
    const middle: Rect = .{ .x = @round((w - size[0]) / 2), .y = @round((h - size[1]) / 2 - h * 0.06), .w = size[0], .h = size[1] };
    // An app that asks whether to save does so in the middle.
    const a = app.ask orelse {
        if (!app.waits()) return middle;
        const under = if (app.docked()) app.dock.head() else if (app.low()) app.high() else 0;
        return .{ .x = @round((w - size[0]) / 2), .y = h - under - look.gap - size[1], .w = size[0], .h = size[1] };
    };
    if (a.what == .wifi) return .{
        .x = @round(@min(w - size[0] - look.gap, app.bar.net - size[0] / 2)),
        .y = if (app.low()) h - app.high() - look.gap - size[1] else app.high() + look.gap,
        .w = size[0],
        .h = size[1],
    };
    return middle;
}

pub fn panel(ui: *Ui, app: *App, r: Rect) void {
    var b: [600]u8 = undefined;
    const q = now(app, &b) orelse return;
    const a = app.ask orelse {
        switch (view(ui, app, r, &q, &app.end.moves).hit) {
            .yes => app.end.go(app),
            .no => {
                app.end.stop();
                app.stir();
            },
            else => {},
        }
        return;
    };
    switch (view(ui, app, r, &q, &a.moves).hit) {
        .yes => app.answer(true),
        .no => app.answer(false),
        .eye => {
            a.shown = !a.shown;
            app.stir();
        },
        .nothing => {},
    }
}
