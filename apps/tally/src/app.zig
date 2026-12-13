//! The calculator itself, without a window around it: keys and clicks in, a picture out.

const std = @import("std");
const zui = @import("zui");
const eval = @import("eval.zig");
const dots = @import("dots.zig");
const look = @import("look.zig");

const draw = zui.draw;
const text = zui.text;
const input = zui.input;
const Anim = zui.ui.anim.Anim;
const ms = std.time.ns_per_ms;

pub const pad = 14;
const key_w = 60;
const key_h = 42;
const key_rows = 5;
const keys_h = key_h * key_rows;
pub const width = pad * 2 + key_w * 4;
pub const height = 128 + keys_h + pad + 50;
pub const min_height = 128 + keys_h + pad;
/// How much bigger the calculator shows than it is drawn: keys, text and window alike.
pub const zoom: f32 = 1.15;
const line_h = 20;

const sans = 0;
const mono = 1;
const tape_style: text.Style = .{ .face = mono, .size = 13 };
const entry_style: text.Style = .{ .face = mono, .size = 16 };
const word_style: text.Style = .{ .face = sans, .size = 14 };
const small_style: text.Style = .{ .face = sans, .size = 12.5 };
const digit_style: text.Style = .{ .face = sans, .size = 20 };
const sign_style: text.Style = .{ .face = sans, .size = 21 };

const burst_time = 300 * ms;
const rise_time = 260 * ms;
const gather_time = 240 * ms;
const word_time = 1400 * ms;

const Key = struct { does: enum { digit, sign, clear, bracket, back, equals }, c: u8 = 0, label: []const u8 = "" };
const keypad = [key_rows][4]Key{
    .{ .{ .does = .clear, .label = "C" }, .{ .does = .bracket, .label = "( )" }, .{ .does = .sign, .c = '%', .label = "%" }, .{ .does = .sign, .c = '/', .label = "÷" } },
    .{ digit('7'), digit('8'), digit('9'), .{ .does = .sign, .c = '*', .label = "×" } },
    .{ digit('4'), digit('5'), digit('6'), .{ .does = .sign, .c = '-', .label = "−" } },
    .{ digit('1'), digit('2'), digit('3'), .{ .does = .sign, .c = '+', .label = "+" } },
    .{ digit('0'), .{ .does = .digit, .c = '.', .label = "." }, .{ .does = .back }, .{ .does = .equals, .label = "=" } },
};

fn digit(comptime c: u8) Key {
    return .{ .does = .digit, .c = c, .label = &.{c} };
}

const Line = struct { words: []u8, value: f128, angle: eval.Angle };

/// What the window has to do after an event.
pub const Want = enum { nothing, close, copy, paste, drag };

pub const App = struct {
    gpa: std.mem.Allocator,
    fonts: *const text.Fonts,
    renderer: *text.Renderer,
    size: [2]f32 = .{ width, height },

    // What is being worked out, as plain letters: 2*pi+ans.
    entry: std.ArrayList(u8) = .empty,
    caret: usize = 0,
    /// The answer of the last sum, which `ans` stands for.
    last: ?f128 = null,
    /// The sum is done and its answer stands; typing goes on from it or starts anew.
    done: bool = false,
    problem: ?eval.Error = null,
    tape: std.ArrayList(Line) = .empty,
    /// Tape lines scrolled back.
    back: usize = 0,

    pointer: ?[2]f32 = null,
    hover: ?[2]usize = null,
    hover_line: ?usize = null,
    press: ?struct { at: [2]usize, from: [2]f32, when: u64 } = null,
    rise: Anim = .at(0),
    gather: Anim = .at(1),
    copied: u64 = 0,
    dirty: bool = true,
    awake_until: u64 = 0,
    now: u64 = 0,

    pub fn deinit(app: *App) void {
        for (app.tape.items) |l| app.gpa.free(l.words);
        app.tape.deinit(app.gpa);
        app.entry.deinit(app.gpa);
    }

    fn changed(app: *App) void {
        app.dirty = true;
        app.problem = null;
        app.copied = 0;
    }

    fn animate(app: *App, until: u64) void {
        app.awake_until = @max(app.awake_until, until);
        app.dirty = true;
    }

    // ── Typing ──

    /// What the entry is worth right now, for showing under it.
    fn answer(app: *const App) eval.Error!eval.Answer {
        return eval.partly(app.entry.items, app.last);
    }

    /// Typed or pasted: whatever a sum can be made of goes in, the rest is left out.
    pub fn put(app: *App, words: []const u8) void {
        var plain: std.ArrayList(u8) = .empty;
        defer plain.deinit(app.gpa);
        var chars = std.unicode.Utf8View.initUnchecked(if (std.unicode.utf8ValidateSlice(words)) words else return).iterator();
        while (chars.nextCodepoint()) |c| {
            const s: []const u8 = switch (c) {
                '0'...'9', 'a'...'z', 'A'...'Z', '+', '-', '*', '/', '^', '%', '(', ')', '!', '.', ',' => &.{@intCast(c)},
                ' ', 0xa0, 0x202f, 0x2009 => " ",
                0xd7, 0xb7, 0x2219, 0x22c5 => "*",
                0xf7, 0x2215, ':' => "/",
                0x2212, 0x2013, 0x2014 => "-",
                '[', '{' => "(",
                ']', '}' => ")",
                0x3c0 => "pi",
                0x221a => "sqrt",
                0xb2 => "^2",
                0xb3 => "^3",
                else => continue,
            };
            plain.appendSlice(app.gpa, s) catch return;
        }
        // Spaces only matter between words; the entry draws its own.
        var new: []const u8 = plain.items;
        if (words.len > 1) new = std.mem.trim(u8, new, " ");
        if (new.len == 0 or app.entry.items.len + new.len > 400) return;
        if (app.done) {
            // Going on from the answer, or a new sum.
            const goes_on = std.mem.findScalar(u8, "+-*/^%!", new[0]) != null or std.mem.startsWith(u8, new, "mod");
            if (std.mem.eql(u8, new, " ")) return;
            app.leave();
            app.entry.clearRetainingCapacity();
            if (goes_on) app.entry.appendSlice(app.gpa, if (new[0] == 'm') "ans " else "ans") catch {};
            app.caret = app.entry.items.len;
        }
        app.entry.insertSlice(app.gpa, app.caret, new) catch return;
        app.caret += new.len;
        app.changed();
    }

    /// The finished sum goes up onto the tape.
    fn leave(app: *App) void {
        if (!app.done) return;
        app.done = false;
        app.rise = .at(1);
        app.rise.set(0, app.now, rise_time);
        app.animate(app.now + rise_time);
    }

    /// Words the entry shows and deletes as one sign.
    const signs = [_]struct { word: []const u8, shown: []const u8 }{
        .{ .word = "ans", .shown = "" },
        .{ .word = "pi", .shown = "π" },
        .{ .word = "sqrt", .shown = "√" },
    };

    /// How long the piece that ends at `i` is: one letter, or a whole sign.
    fn pieceBefore(app: *const App, i: usize) usize {
        const s = app.entry.items[0..i];
        for (signs) |sign| if (std.mem.endsWith(u8, s, sign.word) and app.pieceAt(i - sign.word.len) == sign.word.len) return sign.word.len;
        return @min(i, 1);
    }

    fn pieceAt(app: *const App, i: usize) usize {
        const s = app.entry.items;
        // asin has no pi in it, but `sin` is not "s", "in": only whole words count.
        const starts = i == 0 or !std.ascii.isAlphabetic(s[i - 1]);
        for (signs) |sign| {
            const e = i + sign.word.len;
            if (starts and std.mem.startsWith(u8, s[i..], sign.word) and (e == s.len or !std.ascii.isAlphabetic(s[e]))) return sign.word.len;
        }
        return @min(s.len - i, 1);
    }

    fn erase(app: *App, from: usize, to: usize) void {
        if (from >= to) return;
        app.entry.replaceRangeAssumeCapacity(from, to - from, "");
        app.caret = from;
        app.changed();
    }

    fn backspace(app: *App) void {
        if (app.done) return app.wake();
        app.erase(app.caret - app.pieceBefore(app.caret), app.caret);
    }

    /// Back into a finished sum, to change it.
    fn wake(app: *App) void {
        if (!app.done) return;
        app.leave();
        app.caret = app.entry.items.len;
        app.changed();
    }

    fn bracket(app: *App) void {
        var open: isize = 0;
        const s = if (app.done) "" else app.entry.items[0..app.caret];
        for (s) |c| open += if (c == '(') 1 else if (c == ')') -1 else 0;
        const end = std.mem.trimEnd(u8, s, " ");
        const closes = open > 0 and end.len > 0 and (std.ascii.isDigit(end[end.len - 1]) or std.mem.findScalar(u8, ").!%is", end[end.len - 1]) != null);
        app.put(if (closes) ")" else "(");
    }

    fn equals(app: *App, now: u64) void {
        if (app.done or std.mem.trim(u8, app.entry.items, " ").len == 0) return;
        const a = eval.eval(app.entry.items, app.last) catch |err| {
            app.changed();
            app.problem = err;
            return;
        };
        // On the tape `ans` is the number it stood for.
        var buf: [eval.longest]u8 = undefined;
        const was = if (app.last) |l| eval.write(&buf, l, false) else "";
        const words = std.mem.replaceOwned(u8, app.gpa, app.entry.items, "ans", was) catch return;
        app.tape.append(app.gpa, .{ .words = words, .value = a.value, .angle = a.angle }) catch return app.gpa.free(words);
        app.entry.clearRetainingCapacity();
        app.entry.appendSlice(app.gpa, words) catch {};
        app.caret = app.entry.items.len;
        app.last = a.value;
        app.done = true;
        app.back = 0;
        app.changed();
        app.gather = .at(0);
        app.gather.set(1, now, gather_time);
        app.animate(now + gather_time);
    }

    fn clear(app: *App) bool {
        if (app.entry.items.len > 0) {
            app.entry.clearRetainingCapacity();
            app.caret = 0;
            app.leave();
        } else if (app.tape.items.len > 0) {
            for (app.tape.items) |l| app.gpa.free(l.words);
            app.tape.clearRetainingCapacity();
            app.last = null;
        } else return false;
        app.changed();
        return true;
    }

    fn move(app: *App, to: usize) void {
        app.wake();
        app.caret = @min(to, app.entry.items.len);
        app.dirty = true;
    }

    /// The whole answer, for the clipboard: no commas, so it can go anywhere.
    pub fn copyText(app: *const App, buf: *[eval.longest]u8) ?[]const u8 {
        const v = if (app.done) app.last.? else (app.answer() catch return null).value;
        return eval.write(buf, v, false);
    }

    pub fn key(app: *App, e: *const input.KeyEvent, now: u64) Want {
        app.now = now;
        if (!e.down()) return .nothing;
        const held = e.state == .repeated;
        if (e.mods.ctrl and !e.mods.alt) {
            if (held and e.key != .backspace) return .nothing;
            if (e.isKey(.c) or e.isKey(.x)) return app.copy(now);
            if (e.isKey(.v)) return .paste;
            if (e.isKey(.q) or e.isKey(.w)) return .close;
            if (e.key == .backspace or e.isKey(.u)) app.erase(0, app.caret);
            return .nothing;
        }
        if (e.mods.super or e.mods.alt and e.text().len == 0) return .nothing;
        switch (e.key) {
            .enter, .kp_enter => if (!held) {
                app.flash(.equals, 0, now);
                app.equals(now);
            },
            .escape => if (!held and !app.clear()) return .close,
            .backspace => {
                app.flash(.back, 0, now);
                app.backspace();
            },
            .delete => if (!app.done) app.erase(app.caret, app.caret + app.pieceAt(app.caret)) else {
                _ = app.clear();
            },
            .left => app.move(if (app.done) app.entry.items.len else app.caret - app.pieceBefore(app.caret)),
            .right => app.move(app.caret + app.pieceAt(app.caret)),
            .home => app.move(0),
            .end => app.move(app.entry.items.len),
            .page_up, .page_down => app.scroll(if (e.key == .page_up) 1 else -1),
            .up => if (!held and (app.done or app.entry.items.len == 0)) app.wake(),
            else => {
                const s = e.text();
                if (s.len == 0) return .nothing;
                if (s.len == 1 and s[0] == '=') {
                    if (!held) {
                        app.flash(.equals, 0, now);
                        app.equals(now);
                    }
                    return .nothing;
                }
                if (s.len == 1) app.flash(if (s[0] == '(' or s[0] == ')') .bracket else .sign, s[0], now);
                app.put(s);
            },
        }
        return .nothing;
    }

    fn copy(app: *App, now: u64) Want {
        var buf: [eval.longest]u8 = undefined;
        if (app.copyText(&buf) == null) return .nothing;
        app.copied = now + word_time;
        app.dirty = true;
        return .copy;
    }

    // ── The pointer ──

    /// Lights the key that was typed, as if it had been clicked.
    fn flash(app: *App, does: @FieldType(Key, "does"), c: u8, now: u64) void {
        for (keypad, 0..) |row, y| for (row, 0..) |k, x| {
            const same = if (c == 0 or k.does == .bracket) k.does == does else k.c == c;
            if (!same) continue;
            app.press = .{ .at = .{ x, y }, .from = .{ key_w / 2.0, key_h / 2.0 }, .when = now };
            app.animate(now + burst_time);
            return;
        };
    }

    fn keyRect(app: *const App, at: [2]usize) draw.Rect {
        return .{
            .x = pad + @as(f32, @floatFromInt(at[0])) * key_w,
            .y = app.size[1] - pad - keys_h + @as(f32, @floatFromInt(at[1])) * key_h,
            .w = key_w,
            .h = key_h,
        };
    }

    fn keyAt(app: *const App, p: [2]f32) ?[2]usize {
        const x = (p[0] - pad) / key_w;
        const y = (p[1] - (app.size[1] - pad - keys_h)) / key_h;
        if (x < 0 or y < 0 or x >= 4 or y >= key_rows) return null;
        return .{ @trunc(x), @trunc(y) };
    }

    /// Where the keys begin; above are the answer, the entry and the tape, from the bottom up.
    fn floor(app: *const App) f32 {
        return app.size[1] - pad - keys_h - 10;
    }

    fn entryBase(app: *const App) f32 {
        return app.floor() - 62;
    }

    fn tapeBase(app: *const App) f32 {
        return app.entryBase() - 25;
    }

    /// How many tape lines there are to see: the one just made is the entry itself.
    fn tapeCount(app: *const App) usize {
        return app.tape.items.len - @intFromBool(app.done and app.tape.items.len > 0);
    }

    fn lineAt(app: *const App, p: [2]f32) ?usize {
        const up = (app.tapeBase() + 5 - p[1]) / line_h;
        if (up < 0 or p[1] < 4) return null;
        const i = @as(usize, @trunc(up)) + app.back;
        return if (i < app.tapeCount()) app.tapeCount() - 1 - i else null;
    }

    fn scroll(app: *App, by: isize) void {
        const room: usize = @trunc(@max((app.tapeBase() - 6) / line_h, 1));
        const most = app.tapeCount() -| room;
        const to = std.math.clamp(@as(isize, @intCast(app.back)) + by, 0, @as(isize, @intCast(most)));
        if (to == app.back) return;
        app.back = @intCast(to);
        app.dirty = true;
        app.point();
    }

    fn point(app: *App) void {
        const at = if (app.pointer) |p| app.keyAt(p) else null;
        const line = if (app.pointer) |p| (if (p[0] > pad / 2 and p[0] < app.size[0] - pad / 2) app.lineAt(p) else null) else null;
        if (!std.meta.eql(at, app.hover) or line != app.hover_line) app.dirty = true;
        app.hover = at;
        app.hover_line = line;
    }

    /// The shape the pointer should have where it is.
    pub fn shape(app: *const App) input.Shape {
        if (app.hover_line != null or app.overAnswer()) return .pointer;
        const p = app.pointer orelse return .default;
        return if (!app.done and app.hover == null and @abs(p[1] - app.entryBase() + 6) < 13) .text else .default;
    }

    fn overAnswer(app: *const App) bool {
        const p = app.pointer orelse return false;
        return app.entry.items.len > 0 and p[1] > app.floor() - 44 and p[1] <= app.floor() and p[0] > app.size[0] / 4;
    }

    pub fn mouse(app: *App, f: *const input.Frame, now: u64) Want {
        app.now = now;
        if (f.left != 0) app.pointer = null;
        if (f.surface != 0) app.pointer = .{ f.x, f.y };
        app.point();
        if (f.scroll.steps120[1] != 0) app.scroll(if (f.scroll.steps120[1] < 0) 1 else -1);
        const p = app.pointer orelse return .nothing;
        if (f.pressed(input.pointer.button.middle)) return .paste;
        if (!f.pressed(input.pointer.button.left)) return .nothing;
        if (app.hover) |at| {
            const r = app.keyRect(at);
            app.press = .{ .at = at, .from = .{ p[0] - r.x, p[1] - r.y }, .when = now };
            app.animate(now + burst_time);
            const k = keypad[at[1]][at[0]];
            switch (k.does) {
                .digit, .sign => app.put(&.{k.c}),
                .clear => _ = app.clear(),
                .bracket => app.bracket(),
                .back => app.backspace(),
                .equals => app.equals(now),
            }
            return .nothing;
        }
        if (app.hover_line) |i| {
            // An earlier answer goes into the sum.
            var buf: [eval.longest]u8 = undefined;
            const v = app.tape.items[i].value;
            const s = eval.write(buf[0..], v, false);
            if (app.done) _ = app.clear();
            if (v < 0 and app.entry.items.len > 0) {
                app.put("(");
                app.put(s);
                app.put(")");
            } else app.put(s);
            return .nothing;
        }
        if (app.overAnswer()) return app.copy(now);
        if (app.shape() != .text) return .drag; // nothing there: it moves the window
        app.move(app.caretAt(p[0]));
        return .nothing;
    }

    // ── The picture ──

    const Shown = struct {
        buf: [900]u8 = undefined,
        len: usize = 0,
        /// Where each letter of the entry starts in `buf`.
        at: [402]u16 = undefined,

        fn add(s: *Shown, w: []const u8) void {
            const n = @min(w.len, s.buf.len - s.len);
            @memcpy(s.buf[s.len..][0..n], w[0..n]);
            s.len += n;
        }

        fn words(s: *const Shown) []const u8 {
            return s.buf[0..s.len];
        }
    };

    /// Plain letters as they should look: 2*pi as 2 × π, with air around the signs.
    fn pretty(app: *const App, out: *Shown, s: []const u8, live: bool) void {
        out.len = 0;
        var i: usize = 0;
        while (i < s.len) {
            const n = if (live) app.pieceAt(i) else blk: {
                const starts = i == 0 or !std.ascii.isAlphabetic(s[i - 1]);
                for (signs[1..]) |sign| {
                    const e = i + sign.word.len;
                    if (starts and std.mem.startsWith(u8, s[i..], sign.word) and (e == s.len or !std.ascii.isAlphabetic(s[e]))) break :blk sign.word.len;
                }
                break :blk 1;
            };
            for (out.at[i..][0..n]) |*a| a.* = @intCast(out.len);
            if (n > 1) {
                for (signs) |sign| if (std.mem.eql(u8, s[i..][0..n], sign.word)) {
                    var buf: [eval.longest]u8 = undefined;
                    out.add(if (sign.shown.len > 0) sign.shown else if (app.last) |l| eval.write(&buf, l, true) else "ans");
                };
                i += n;
                continue;
            }
            // A minus that takes away has air around it; one that makes a number negative has none.
            const before = std.mem.trimEnd(u8, s[0..i], " ");
            const joins = before.len > 0 and std.mem.findScalar(u8, "+-*/^(", before[before.len - 1]) == null and
                !(before[before.len - 1] | 32 == 'e' and before.len > 1 and std.ascii.isDigit(before[before.len - 2]));
            switch (s[i]) {
                '*' => out.add(" × "),
                '/' => out.add(" ÷ "),
                '+' => out.add(if (joins) " + " else "+"),
                '-' => out.add(if (joins) " − " else "−"),
                ' ' => if (out.len > 0 and out.buf[out.len - 1] != ' ') out.add(" "),
                else => {
                    if (i > 0 and groups(s, i)) {
                        out.add(",");
                        out.at[i] = @intCast(out.len);
                    }
                    out.add(s[i..][0..1]);
                },
            }
            i += 1;
        }
        out.at[s.len] = @intCast(out.len);
    }

    /// Whether a comma goes before digit `i`: 17988 reads as 17,988.
    fn groups(s: []const u8, i: usize) bool {
        if (!std.ascii.isDigit(s[i]) or !std.ascii.isDigit(s[i - 1])) return false;
        var from = i;
        while (from > 0 and std.ascii.isDigit(s[from - 1])) from -= 1;
        var to = i;
        while (to < s.len and std.ascii.isDigit(s[to])) to += 1;
        if ((to - i) % 3 != 0) return false;
        // Not after a point, and not where they were typed by hand or the digits are something else.
        if (to < s.len and (s[to] == ',' or std.ascii.isAlphabetic(s[to]) and s[to] | 32 != 'e' and s[to] != 'p')) return false;
        return from == 0 or std.mem.findScalar(u8, ".,", s[from - 1]) == null and !std.ascii.isAlphabetic(s[from - 1]);
    }

    fn entryLeft(app: *const App, shown: *const Shown) f32 {
        const right = app.size[0] - pad;
        const wide = text.measure(app.fonts, entry_style, shown.words());
        var left = right - wide;
        const caret = left + text.measure(app.fonts, entry_style, shown.words()[0..shown.at[app.caret]]);
        // Too long to see whole: the part around the caret.
        if (left < pad and caret < pad + 24) left += pad + 24 - caret;
        return @min(left, if (wide > right - pad) pad else left);
    }

    fn caretAt(app: *const App, x: f32) usize {
        var shown: Shown = .{};
        app.pretty(&shown, app.entry.items, true);
        const left = app.entryLeft(&shown);
        var best: usize = 0;
        var near: f32 = std.math.inf(f32);
        var i: usize = 0;
        while (true) {
            const d = @abs(left + text.measure(app.fonts, entry_style, shown.words()[0..shown.at[i]]) - x);
            if (d < near) {
                near = d;
                best = i;
            }
            if (i == app.entry.items.len) return best;
            i += app.pieceAt(i);
        }
    }

    /// True while something still moves at `now`.
    pub fn moving(app: *const App, now: u64) bool {
        return now < app.awake_until;
    }

    pub fn paint(app: *App, canvas: *draw.Canvas, now: u64) void {
        canvas.clear(canvas.whole(), look.glass);
        app.drawTape(canvas, now);
        app.drawEntry(canvas, now);
        app.drawKeys(canvas, now);
    }

    fn drawTape(app: *App, canvas: *draw.Canvas, now: u64) void {
        const right = app.size[0] - pad;
        const keep = canvas.clip;
        defer canvas.clip = keep;
        canvas.clip = canvas.bounds((draw.Rect{ .x = 0, .y = 0, .w = app.size[0], .h = app.tapeBase() + 7 }).cover(canvas.scale, 0));
        // The line that was the entry a moment ago comes up from there.
        var y = app.tapeBase() + app.rise.value(now) * line_h;
        var i = app.tapeCount() -| app.back;
        while (i > 0 and y > -4) : (y -= line_h) {
            i -= 1;
            const l = app.tape.items[i];
            const lit = app.hover_line == i;
            // Further back is fainter, until the top lets go of it.
            const k = std.math.clamp((y - 4) / 26, 0, 1) * (if (lit) @as(f32, 1) else 0.85);
            var buf: [eval.longest]u8 = undefined;
            const value = eval.write(&buf, l.value, true);
            const value_w = text.measure(app.fonts, tape_style, value);
            _ = app.renderer.drawText(canvas, tape_style, right - value_w, y - 13, (if (lit) look.sun else look.paper).withAlpha(k), value, null);
            var shown: Shown = .{};
            app.pretty(&shown, l.words, false);
            const room = right - value_w - 14 - pad;
            if (room > 24) _ = app.renderer.drawText(canvas, tape_style, pad, y - 13, look.faint.withAlpha(k), shown.words(), room);
        }
    }

    fn drawEntry(app: *App, canvas: *draw.Canvas, now: u64) void {
        const right = app.size[0] - pad;
        const k = canvas.scale.factor();
        const base = app.entryBase();
        var shown: Shown = .{};
        app.pretty(&shown, app.entry.items, true);

        const keep = canvas.clip;
        canvas.clip = canvas.bounds((draw.Rect{ .x = pad - 2, .y = base - 20, .w = right - pad + 4, .h = 28 }).cover(canvas.scale, 0));
        const left = app.entryLeft(&shown);
        _ = app.renderer.drawText(canvas, entry_style, left, base - 16, if (app.done) look.faint else look.quiet, shown.words(), null);
        if (!app.done) {
            const x = 1 + left + text.measure(app.fonts, entry_style, shown.words()[0..shown.at[app.caret]]);
            const x0: i32 = @trunc(@round(x * k));
            const thick: i32 = @trunc(@max(@round(1.5 * k), 1));
            canvas.fillRect(.{ .x0 = x0, .y0 = @trunc(@round((base - 14) * k)), .x1 = x0 + thick, .y1 = @trunc(@round((base + 4) * k)) }, look.sun);
        }
        canvas.clip = keep;

        const bottom = app.floor() - 6;
        var note: []const u8 = "";
        if (app.problem) |err| {
            const what = switch (err) {
                error.Unfinished => "There's something missing",
                error.Unclear => "I can't read that",
                error.DividedByZero => "Nothing divides by 0",
                error.NotReal => "That has no real answer",
                error.TooBig => "Too big for me",
            };
            _ = app.renderer.drawText(canvas, word_style, right - text.measure(app.fonts, word_style, what), bottom - 17, look.sun, what, null);
            return;
        }
        if (app.copied > now) note = "Copied";
        if (app.entry.items.len == 0) {
            dots.write(canvas, "0", @trunc(@round(right * k)), @trunc(@round(bottom * k)), @trunc(@round(5 * k)), look.faint.withAlpha(0.55), 1);
            return;
        }
        const a = if (app.done) eval.Answer{ .value = app.last.?, .angle = app.tape.items[app.tape.items.len - 1].angle } else app.answer() catch return;
        var buf: [eval.longest]u8 = undefined;
        const s = eval.write(&buf, a.value, true);
        // Still typing: the answer so far, quieter than the one asked for.
        const color = if (app.done) look.paper else look.quiet.withAlpha(0.8);
        const come = if (app.done) app.gather.value(now) else 1;
        const p = dots.step(s, @trunc((right - pad) * k), @trunc(@round(5 * k)));
        if (@as(f32, @floatFromInt(p)) >= 4 * k) {
            dots.write(canvas, s, @trunc(@round(right * k)), @trunc(@round(bottom * k)), p, color, come);
        } else {
            // Too long for dots anyone could read.
            var style: text.Style = .{ .face = mono, .size = 27 };
            while (style.size > 13 and text.measure(app.fonts, style, s) > right - pad) style.size -= 0.5;
            _ = app.renderer.drawText(canvas, style, right - text.measure(app.fonts, style, s), bottom - style.size * 1.06, color.withAlpha(color.a * come), s, null);
        }
        if (note.len == 0) note = switch (a.angle) {
            .none => "",
            .degrees => "degrees",
            .radians => "radians",
        };
        _ = app.renderer.drawText(canvas, small_style, pad, base - 13, if (app.copied > now) look.sun else look.faint, note, null);
    }

    fn drawKeys(app: *App, canvas: *draw.Canvas, now: u64) void {
        for (keypad, 0..) |row, y| for (row, 0..) |key_, x| {
            const at = [2]usize{ x, y };
            const r = app.keyRect(at);
            const plate: draw.Rect = .{ .x = r.x + 1, .y = r.y + 1, .w = r.w - 2, .h = r.h - 2 };
            if (std.meta.eql(app.hover, at)) canvas.box(plate, .{ .radius = 9, .fill = draw.Color.white.withAlpha(0.065) });
            if (app.press) |press| if (std.meta.eql(press.at, at)) burst(canvas, plate, .{ press.from[0] - 1, press.from[1] - 1 }, now -| press.when);

            const color = switch (key_.does) {
                .digit => look.paper,
                .equals => look.sun,
                else => look.quiet,
            };
            if (key_.does == .back) {
                canvas.stroke(.{ .x = r.x + 20, .y = r.y + 14, .w = 20, .h = 14 }, .{ 20, 14 }, &.{ .{ 6.5, 1 }, .{ 19, 1 }, .{ 19, 13 }, .{ 6.5, 13 }, .{ 1, 7 }, .{ 10, 4.5 }, .{ 15, 9.5 }, .{ 15, 4.5 }, .{ 10, 9.5 } }, &.{ 5, 7, 9 }, false, 1.6, color);
                canvas.stroke(.{ .x = r.x + 20, .y = r.y + 14, .w = 20, .h = 14 }, .{ 20, 14 }, &.{ .{ 1, 7 }, .{ 6.5, 1 } }, &.{2}, false, 1.6, color);
                continue;
            }
            const style = if (key_.does == .digit) digit_style else sign_style;
            const w = text.measure(app.fonts, style, key_.label);
            _ = app.renderer.drawText(canvas, style, r.x + (r.w - w) / 2, r.y + (r.h - app.fonts.get(style.face).lineHeight(style.size)) / 2, color, key_.label, null);
        };
    }

    /// Sunlight in pixels, running out from where the key was touched.
    fn burst(canvas: *draw.Canvas, r: draw.Rect, from: [2]f32, age: u64) void {
        if (age >= burst_time) return;
        const t = @as(f32, @floatFromInt(age)) / burst_time;
        const k = canvas.scale.factor();
        const cell: i32 = @trunc(@max(@round(2 * k), 1));
        const bayer = [4][4]f32{ .{ 0, 8, 2, 10 }, .{ 12, 4, 14, 6 }, .{ 3, 11, 1, 9 }, .{ 15, 7, 13, 5 } };
        const d = r.snap(canvas.scale);
        const reach = 14 + 46 * zui.ui.anim.easeOut(t);
        const ox = (r.x + from[0]) * k;
        const oy = (r.y + from[1]) * k;
        var iy: usize = 0;
        var y = d.y0;
        while (y < d.y1) : ({
            y += cell;
            iy += 1;
        }) {
            var ix: usize = 0;
            var x = d.x0;
            while (x < d.x1) : ({
                x += cell;
                ix += 1;
            }) {
                const cx = @as(f32, @floatFromInt(x)) + @as(f32, @floatFromInt(cell)) / 2;
                const cy = @as(f32, @floatFromInt(y)) + @as(f32, @floatFromInt(cell)) / 2;
                const far = @sqrt((cx - ox) * (cx - ox) + (cy - oy) * (cy - oy)) / k / reach;
                const light = (1 - far) * (1 - t) * 0.9;
                if (light <= (bayer[iy & 3][ix & 3] + 0.5) / 16) continue;
                canvas.fillRect(.{ .x0 = x, .y0 = y, .x1 = @min(x + cell, d.x1), .y1 = @min(y + cell, d.y1) }, look.sun.withAlpha(0.5));
            }
        }
    }
};

// ── Tests ──

const testing = std.testing;

const Bench = struct {
    fonts: text.Fonts = .{},
    renderer: text.Renderer = undefined,
    cache: text.GlyphCache = undefined,
    app: App = undefined,
    now: u64 = 1,

    fn init(b: *Bench) !void {
        b.* = .{};
        // zui's Inter, for both faces: the same on every machine, whatever its desktop's fonts.
        _ = try b.fonts.add(@embedFile("test_font"));
        _ = try b.fonts.add(@embedFile("test_font"));
        b.cache = try .init(testing.allocator, .{});
        b.renderer = .{ .fonts = &b.fonts, .cache = &b.cache };
        b.app = .{ .gpa = testing.allocator, .fonts = &b.fonts, .renderer = &b.renderer };
    }

    fn deinit(b: *Bench) void {
        b.app.deinit();
        b.cache.deinit();
    }

    fn press(b: *Bench, k: input.Key, words: []const u8, ctrl: bool) Want {
        var e: input.KeyEvent = .{ .key = k, .state = .pressed, .mods = .{ .ctrl = ctrl } };
        @memcpy(e.text_buf[0..words.len], words);
        e.text_len = @intCast(words.len);
        b.now += 500 * ms;
        return b.app.key(&e, b.now);
    }

    fn write(b: *Bench, s: []const u8) void {
        for (s) |c| _ = if (c == '\n') b.press(.enter, "", false) else b.press(.a, &.{c}, false);
    }

    fn click(b: *Bench, x: f32, y: f32) Want {
        b.now += 500 * ms;
        var f: input.Frame = .{ .surface = 1, .x = x, .y = y, .moved = true };
        f.buttons_buf[0] = .{ .code = input.pointer.button.left, .pressed = true, .serial = 1, .x = x, .y = y };
        f.button_count = 1;
        return b.app.mouse(&f, b.now);
    }

    fn tap(b: *Bench, label: []const u8) void {
        for (keypad, 0..) |row, y| for (row, 0..) |k, x| {
            if (!std.mem.eql(u8, k.label, label)) continue;
            const r = b.app.keyRect(.{ x, y });
            _ = b.click(r.x + r.w / 2, r.y + r.h / 2);
            return;
        };
        unreachable;
    }

    fn gives(b: *Bench, want: []const u8) !void {
        var buf: [eval.longest]u8 = undefined;
        try testing.expectEqualStrings(want, b.app.copyText(&buf) orelse "nothing");
    }

    fn shows(b: *Bench, want: []const u8) !void {
        var s: App.Shown = .{};
        b.app.pretty(&s, b.app.entry.items, true);
        try testing.expectEqualStrings(want, s.words());
    }
};

test "one sum after another, going on from the answer" {
    var b: Bench = undefined;
    try b.init();
    defer b.deinit();
    b.write("1499*12\n");
    try b.gives("17988");
    b.write("-20%");
    try b.shows("17,988 − 20%");
    b.write("\n");
    try b.gives("14390.4");
    b.write("7");
    try b.shows("7");
    try testing.expectEqual(2, b.app.tape.items.len);
    try testing.expectEqualStrings("17988-20%", b.app.tape.items[1].words);
    // A third goes on being exact: 1/3*3 is 1.
    _ = b.press(.escape, "", false);
    b.write("1/3\n*3\n");
    try b.gives("1");
}

test "the keypad does what the keyboard does" {
    var b: Bench = undefined;
    try b.init();
    defer b.deinit();
    for ([_][]const u8{ "2", "( )", "3", "+", "4", "( )", "×", "1", "0", "%", "=" }) |k| b.tap(k);
    try b.gives("1.4");
    b.tap("C");
    try testing.expectEqual(0, b.app.entry.items.len);
    try testing.expectEqual(1, b.app.tape.items.len);
    b.tap("C");
    try testing.expectEqual(0, b.app.tape.items.len);
    try testing.expectEqual(Want.close, b.press(.escape, "", false));
}

test "editing in the middle, and signs go as one" {
    var b: Bench = undefined;
    try b.init();
    defer b.deinit();
    b.write("2*pi+sqrt9");
    try b.shows("2 × π + √9");
    for (0..4) |_| _ = b.press(.left, "", false);
    b.write("4");
    try testing.expectEqualStrings("2*4", b.app.entry.items[0..3]);
    _ = b.press(.end, "", false);
    _ = b.press(.home, "", false);
    _ = b.press(.delete, "", false);
    try testing.expectEqual('*', b.app.entry.items[0]);
    _ = b.press(.end, "", false);
    _ = b.press(.backspace, "", true);
    try testing.expectEqual(0, b.app.entry.items.len);
    b.write("asin(1");
    try b.shows("asin(1");
}

test "pasted text is cleaned, and an earlier answer can be clicked" {
    var b: Bench = undefined;
    try b.init();
    defer b.deinit();
    b.app.put("€ 1.234,50 × 2\n");
    b.app.put("\xff");
    _ = b.press(.escape, "", false);
    b.app.put("12 × (3 − 1) ÷ √4");
    try b.gives("12");
    b.write("\n5+");
    // The line above the entry.
    _ = b.click(100, b.app.tapeBase() - 4);
    try b.shows("5 + 12");
    try testing.expectEqual(Want.copy, b.click(b.app.size[0] - 20, b.app.floor() - 10));
    try testing.expectEqual(Want.paste, b.press(.v, "", true));
}

test "a sum that can't be done says so and stays" {
    var b: Bench = undefined;
    try b.init();
    defer b.deinit();
    b.write("5/0\n");
    try testing.expectEqual(error.DividedByZero, b.app.problem.?);
    b.write("2");
    try testing.expectEqual(null, b.app.problem);
    try b.gives("2.5");
}

test "no keys, clicks or sizes break it" {
    var b: Bench = undefined;
    try b.init();
    defer b.deinit();
    var rng: std.Random.DefaultPrng = .init(11);
    const r = rng.random();
    const px = try testing.allocator.alloc(u32, 500 * 700);
    defer testing.allocator.free(px);
    const keys = [_]input.Key{ .enter, .escape, .backspace, .delete, .left, .right, .home, .end, .up, .page_up, .page_down };
    for (0..20_000) |i| {
        switch (r.uintLessThan(u8, 10)) {
            0...4 => {
                const c = "0123456789.,+-*/^%()! epiansqrtco="[r.uintLessThan(usize, 34)];
                _ = b.press(.a, &.{c}, false);
            },
            5, 6 => _ = b.press(keys[r.uintLessThan(usize, keys.len)], "", r.uintLessThan(u8, 8) == 0),
            7 => b.app.put(([_][]const u8{ "ans", "pi", "sqrt(", "1e300", "π√²" })[r.uintLessThan(usize, 5)]),
            else => _ = b.click(r.float(f32) * b.app.size[0], r.float(f32) * b.app.size[1]),
        }
        try testing.expect(b.app.caret <= b.app.entry.items.len);
        if (i % 40 != 0) continue;
        const w = 100 + r.uintLessThan(usize, 400);
        const h = 100 + r.uintLessThan(usize, 600);
        b.app.size = .{ @floatFromInt(w), @floatFromInt(h) };
        var canvas: draw.Canvas = .init(px[0 .. w * h], w, h, .argb8888, .one);
        b.app.paint(&canvas, b.now + r.uintLessThan(u64, 400) * ms);
    }
}
