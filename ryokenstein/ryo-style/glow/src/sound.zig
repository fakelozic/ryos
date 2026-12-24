//! Sound: how loud everything is, through which device, and what is playing. The part `sound` of ryo-cage
//! knows; here is what it said last, and what a person makes of it.

const std = @import("std");
const zui = @import("zui");
const part = @import("sound");
const kit = @import("kit.zig");
const look = @import("look.zig");
const App = @import("app.zig").App;
const Ui = zui.Ui;
const Rect = zui.draw.Rect;
const put = kit.put;
const style = kit.style;

pub const Kind = part.Kind;
pub const One = part.One;
pub const State = part.State;
pub const Asked = part.Asked;

pub const Sound = struct {
    /// Null in tests: what is wished for happens here only.
    line: ?*part.Client = null,
    now: State = .{},
    /// What the part is just saying, until it is done.
    coming: State = .{},
    /// Wishes since the line began.
    sent: u32 = 0,
    level: f32 = 0,
    listening: bool = false,
    scroll: kit.Scroll = .{},
    /// What was wished for last, for the tests.
    last: ?Asked = null,

    pub fn opened(s: *Sound) void {
        s.scroll = .{};
        s.level = 0;
    }

    /// Whether the microphone's level is wanted: only then is it listened to.
    pub fn listen(s: *Sound, on: bool) void {
        if (s.listening == on) return;
        s.listening = on;
        s.level = 0;
        if (s.line) |l| _ = l.ask(Asked{ .listen = .{ .on = on } });
    }

    /// Takes what the part said. True: something is different.
    pub fn take(s: *Sound, now: u64) bool {
        const l = s.line orelse return false;
        var news = false;
        while (l.next(now)) |event| switch (event) {
            // It counts anew, and doesn't know who listens.
            .began => {
                s.sent = 0;
                if (s.listening) _ = l.ask(Asked{ .listen = .{ .on = true } });
            },
            .ended => {
                s.coming = .{};
                s.now = .{};
                s.level = 0;
                news = true;
            },
            .said => |said| switch (said) {
                .one => |o| s.coming.add(o),
                .done => |d| {
                    // What was wished for since is more right than an older answer.
                    if (d.heard == s.sent) s.now = s.coming;
                    s.coming = .{};
                    news = true;
                },
                .level => |v| {
                    s.level = v.value;
                    news = true;
                },
            },
        };
        return news;
    }

    /// Here at once, and with the part soon after.
    fn wish(s: *Sound, asked: Asked) void {
        s.last = asked;
        const l = s.line orelse return;
        s.sent +%= 1;
        var numbered = asked;
        switch (numbered) {
            .listen => unreachable,
            inline else => |*w| w.n = s.sent,
        }
        // Nobody there: the next line tells how things are.
        if (!l.ask(numbered)) s.sent = 0;
    }

    /// This device is the one to use.
    pub fn choose(s: *Sound, kind: Kind, key: u64) void {
        const o = s.now.find(kind, key) orelse return;
        for (s.now.slice()) |*q| if (q.kind == kind) {
            q.chosen = q == o;
        };
        s.wish(.{ .choose = .{ .kind = kind, .key = key } });
    }
    fn muted(s: *Sound, o: *One, on: bool) void {
        o.muted = on;
        s.wish(.{ .mute = .{ .kind = o.kind, .key = o.key, .on = on } });
    }

    /// Setting it to something is wanting to hear it.
    pub fn set(s: *Sound, kind: Kind, key: u64, volume: u16) void {
        const o = s.now.find(kind, key) orelse return;
        if (o.muted) s.muted(o, false);
        if (o.volume == volume) return;
        o.volume = volume;
        s.wish(.{ .volume = .{ .kind = kind, .key = key, .to = volume } });
    }
    pub fn mute(s: *Sound, kind: Kind, key: u64) void {
        const o = s.now.find(kind, key) orelse return;
        s.muted(o, !o.muted);
    }

    /// From the wheel and the keys, for the output in use. False: there is none.
    pub fn louder(s: *Sound, by: i32, top: u16) bool {
        const o = s.now.chosen(.out) orelse return false;
        // Past the most it may be, it only goes down.
        const high = if (by > 0) @max(top, o.volume) else o.volume;
        s.set(.out, o.key, @intCast(std.math.clamp(@as(i32, o.volume) + by, 0, high)));
        return true;
    }

    pub fn sign(s: *Sound) kit.Sign {
        const o = s.now.chosen(.out) orelse return .sound_off;
        return if (quiet(o)) .sound_off else if (o.volume < 50) .sound_low else .sound;
    }
};

pub fn quiet(o: *const One) bool {
    return o.muted or o.volume == 0;
}

// ── what opens ───────────────────────────────────────────────────────────────────────────────

const wide = 372;
const head = 44;
const slide = 36;
const row = 38;
const label = 28;
const line = 7;

fn whole(s: *Sound) f32 {
    const outs: f32 = @floatFromInt(s.now.many(.out));
    const ins: f32 = @floatFromInt(s.now.many(.in));
    const apps: f32 = @floatFromInt(s.now.many(.app));
    var h: f32 = head + 6;
    h += if (outs > 0) slide + outs * row else 60;
    if (ins > 0) h += line + label + slide + 9 + ins * row;
    if (apps > 0) h += line + label + apps * slide;
    return h;
}

pub fn sizeOf(app: *App) [2]f32 {
    return .{ wide, @min(whole(&app.sound), app.screen[1] - app.high() - 2 * look.gap) };
}

pub fn view(ui: *Ui, app: *App, r: Rect) void {
    const s = &app.sound;
    const p = &app.pal;
    kit.element(ui, "head");
    _ = put(ui, style(.bold, 15), "Sound", r.x + 16, r.y + head / 2, .left, null, p.ink);
    const area: Rect = .{ .x = r.x, .y = r.y + head, .w = r.w, .h = r.h - head };
    var y = area.y - s.scroll.begin(ui, app, area, whole(s) - head);
    defer s.scroll.end(ui, app);

    if (s.now.many(.out) == 0) {
        kit.element(ui, "none");
        _ = put(ui, style(.text, 14), "Nothing to hear sound with was found", r.x + r.w / 2, y + 30, .middle, null, p.sub);
        y += 60;
    } else {
        if (s.now.chosen(.out)) |o| gauge(ui, app, r, y, o) else gauge(ui, app, r, y, &.{ .kind = .out, .key = 0, .muted = true });
        y += slide;
        y = devices(ui, app, r, y, .out);
    }
    if (s.now.many(.in) > 0) {
        y = heading(ui, app, r, y, "Microphone");
        const o = s.now.chosen(.in);
        gauge(ui, app, r, y, if (o) |q| q else &.{ .kind = .in, .key = 0, .muted = true });
        y += slide;
        kit.element(ui, "level");
        const bar: Rect = .{ .x = r.x + 44, .y = y, .w = r.w - 44 - 52, .h = 3 };
        kit.box(ui, bar, .{ .radius = 1.5, .fill = p.flat });
        const level = if (o != null and !o.?.muted) s.level else 0;
        if (level > 0.01) kit.box(ui, .{ .x = bar.x, .y = bar.y, .w = bar.w * @min(1, level), .h = 3 }, .{ .radius = 1.5, .fill = p.good });
        y += 9;
        y = devices(ui, app, r, y, .in);
    }
    if (s.now.many(.app) > 0) {
        y = heading(ui, app, r, y, "Playing now");
        for (s.now.slice()) |*o| if (o.kind == .app) {
            gauge(ui, app, r, y, o);
            y += slide;
        };
    }
}

fn heading(ui: *Ui, app: *App, r: Rect, y: f32, words: []const u8) f32 {
    kit.element(ui, words);
    kit.level(ui, r.x, y + 6, r.w, app.pal.hair);
    _ = put(ui, style(.medium, 13), words, r.x + 16, y + line + 8 + 9, .left, null, app.pal.sub);
    return y + line + label;
}

fn devices(ui: *Ui, app: *App, r: Rect, from: f32, kind: Kind) f32 {
    var y = from;
    const p = &app.pal;
    for (app.sound.now.slice()) |*o| if (o.kind == kind) {
        const q: Rect = .{ .x = r.x + 4, .y = y, .w = r.w - 8, .h = 36 };
        const h = kit.row(ui, app, "device", o.key, q);
        if (o.chosen) kit.chosen(ui, app, q);
        _ = put(ui, style(.text, 14), o.name.slice(), q.x + 12, y + 18, .left, q.w - 24, if (o.chosen or h.over) p.ink else p.txt);
        if (h.hit and !o.chosen) app.sound.choose(kind, o.key);
        y += row;
    };
    return y;
}

/// A slider with its button and number; for an app, its picture and name first.
fn gauge(ui: *Ui, app: *App, r: Rect, y: f32, o: *const One) void {
    const p = &app.pal;
    const s = &app.sound;
    const mid = y + slide / 2;
    const off = quiet(o);
    const which: kit.Sign = if (o.kind == .in) (if (o.muted) .mic_off else .mic) else if (off) .sound_off else .sound;
    // A speaker and a microphone may have the same number, or the next one.
    const n = o.key *% 8 +% @backingInt(o.kind);
    const app_row = o.kind == .app;
    const at: Rect = if (app_row) .{ .x = r.x + 146, .y = y, .w = 144, .h = slide } else .{ .x = r.x + 46, .y = y, .w = 272, .h = slide };
    if (app_row) {
        kit.elementN(ui, "who", n);
        const known = app.apps.owner(o.id.slice()) orelse app.apps.owner(o.name.slice());
        const name = if (known) |a| a.name else o.name.slice();
        kit.icon(ui, app, if (known) |a| a.icon else o.id.slice(), name, r.x + 24, mid, 22, 1);
        _ = put(ui, style(.text, 14), name, r.x + 46, mid, .left, 92, p.txt);
    }
    if (kit.smallN(ui, app, "mute", n, which, if (app_row) r.x + 336 else r.x + 10, mid, if (off and (o.kind != .in or o.muted)) p.hot else null)) return s.mute(o.kind, o.key);
    const top: u16 = if (o.kind == .out and app.choices().loud) 150 else 100;
    const new = kit.slider(ui, app, "volume", n, at.x, mid, at.w, @floatFromInt(@min(top, o.volume)), @floatFromInt(top), o.muted);
    const shown: u16 = if (new) |v| @intFromFloat(@round(v)) else o.volume;
    var b: [8]u8 = undefined;
    _ = put(ui, style(.medium, 14), std.fmt.bufPrint(&b, "{d}", .{shown}) catch "", at.right() + 38, mid, .right, null, p.ink);
    if (new != null) s.set(o.kind, o.key, shown);
}

/// What shows for a moment when the wheel or a key changed it.
pub const quick_size = [2]f32{ 164, 36 };

pub fn quick(ui: *Ui, app: *App, r: Rect) void {
    const p = &app.pal;
    const mid = r.y + r.h / 2;
    if (app.quick.mic) {
        const o = app.sound.now.chosen(.in);
        const off = o == null or o.?.muted;
        kit.sign(ui, app, if (off) .mic_off else .mic, r.x + 22, mid, p.ink);
        _ = put(ui, style(.text, 14), if (off) "Microphone off" else "Microphone on", r.x + 42, mid, .left, r.w - 50, p.ink);
        return;
    }
    const o = app.sound.now.chosen(.out) orelse return;
    kit.sign(ui, app, app.sound.sign(), r.x + 22, mid, p.ink);
    const top: f32 = if (app.choices().loud) 150 else 100;
    const bar: Rect = .{ .x = r.x + 42, .y = mid - 2, .w = r.w - 42 - 12 - 27 - 10, .h = 4 };
    const end = kit.onPixel(ui, bar.x + bar.w * @min(1, @as(f32, @floatFromInt(o.volume)) / top));
    // A small gap shows where 100 % is, when it goes further.
    const full = kit.onPixel(ui, bar.x + bar.w * 100 / top);
    for ([_]struct { f32, f32, zui.draw.Color }{ .{ bar.x, full, if (o.muted) p.dim else p.cool }, .{ full, bar.right(), if (o.muted) p.dim else p.hot } }) |q| {
        const from = if (q[0] > bar.x) q[0] + 1 else q[0];
        const to = if (q[1] < bar.right()) q[1] - 1 else q[1];
        for ([_]struct { f32, f32, zui.draw.Color }{ .{ from, @min(end, to), q[2] }, .{ @max(end, from), to, p.track } }) |piece| if (piece[1] > piece[0]) {
            kit.clip(ui, .{ .x = piece[0], .y = bar.y, .w = piece[1] - piece[0], .h = bar.h });
            kit.box(ui, bar, .{ .radius = 2, .fill = piece[2] });
            kit.unclip(ui);
        };
    }
    var b: [8]u8 = undefined;
    _ = put(ui, style(.medium, 14), std.fmt.bufPrint(&b, "{d}", .{o.volume}) catch "", r.right() - 12, mid, .right, null, p.ink);
}

const t = std.testing;

test "wishes: the newest counts, and older answers don't undo them" {
    const talk = @import("line");
    var room: talk.place.Room = undefined;
    try room.init();
    defer room.deinit();
    var server: talk.Server(Asked, struct {}) = try .init(t.allocator, room.env(), "sound");
    defer server.deinit();
    var l: part.Client = try .init(t.allocator, room.env(), "sound");
    defer l.deinit();
    var s: Sound = .{ .line = &l };
    s.listen(true);
    // Nobody is there yet.
    try t.expect(!s.take(0));
    const guest = server.next().?.came;
    const Say = struct {
        fn all(g: anytype, volume: u16, heard: u32) void {
            g.say(part.Said{ .one = .{ .kind = .out, .key = 7, .volume = volume, .chosen = true } });
            g.say(part.Said{ .one = .{ .kind = .out, .key = 9, .volume = 10 } });
            g.say(part.Said{ .done = .{ .heard = heard } });
        }
    };
    try t.expect(server.next().?.asked.what.listen.on);
    Say.all(guest, 40, 0);
    server.flush();
    try t.expect(s.take(0));
    try t.expect(s.now.count == 2 and s.now.chosen(.out).?.volume == 40);
    s.set(.out, 7, 50);
    s.set(.out, 7, 60);
    const w = server.next().?.asked.what.volume;
    try t.expect(w.key == 7 and w.to == 50 and w.n == 1);
    // An answer from before.
    Say.all(guest, 50, 1);
    server.flush();
    _ = s.take(0);
    try t.expectEqual(60, s.now.chosen(.out).?.volume);
    Say.all(guest, 58, 2);
    server.flush();
    _ = s.take(0);
    try t.expectEqual(58, s.now.chosen(.out).?.volume);
    // Louder than it may be: it doesn't jump down, and doesn't go up.
    s.now.chosen(.out).?.volume = 120;
    try t.expect(s.louder(2, 100));
    try t.expectEqual(120, s.now.chosen(.out).?.volume);
    try t.expect(s.louder(-2, 100));
    try t.expectEqual(118, s.now.chosen(.out).?.volume);
    s.choose(.out, 9);
    try t.expectEqual(9, s.now.chosen(.out).?.key);
    s.mute(.out, 9);
    try t.expectEqual(.sound_off, s.sign());
    s.set(.out, 9, 80);
    try t.expectEqual(.sound, s.sign());
    // The part broke: nothing is there, until the next one says so.
    guest.wire.close();
    try t.expect(s.take(1));
    try t.expect(s.now.count == 0 and s.sign() == .sound_off);
    try t.expect(!s.take(l.deadline().?));
    s.sent = 0;
    while (server.next()) |event| if (event == .came) Say.all(event.came, 33, 0);
    server.flush();
    try t.expect(s.take(0));
    try t.expectEqual(33, s.now.chosen(.out).?.volume);
}
