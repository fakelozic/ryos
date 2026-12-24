//! Sound: how loud everything is, through which device, and what is playing. The sound server is asked in
//! a thread of its own (pulse.zig); here is what it said last, and what a person makes of it.

const std = @import("std");
const zui = @import("zui");
const kit = @import("kit.zig");
const look = @import("look.zig");
const App = @import("app.zig").App;
const Name = @import("app.zig").Name;
const Ui = zui.Ui;
const Rect = zui.draw.Rect;
const Mutex = zui.os.Mutex;
const put = kit.put;
const style = kit.style;

/// What can be louder: a device to hear with, one to speak into, an app.
pub const Kind = enum { out, in, app };

pub const One = struct {
    kind: Kind,
    /// The server's number of a device; of an app, one of ours: all that it plays counts as one.
    key: u64,
    /// For people.
    name: Name = .{},
    /// Of an app: what its .desktop file may be called.
    id: Name = .{},
    /// In hundredths, the louder side.
    volume: u16 = 0,
    muted: bool = false,
    /// The device that is used now.
    chosen: bool = false,
};

pub const most = 24;

pub const State = struct {
    /// Outputs, then microphones, then apps.
    all: [most]One = undefined,
    count: usize = 0,
    /// So many wishes are in it.
    heard: u32 = 0,

    pub fn add(s: *State, one: One) void {
        if (s.count == most) return;
        s.all[s.count] = one;
        s.count += 1;
    }
    pub fn slice(s: *State) []One {
        return s.all[0..s.count];
    }
    pub fn find(s: *State, kind: Kind, key: u64) ?*One {
        for (s.slice()) |*o| if (o.kind == kind and o.key == key) return o;
        return null;
    }
    /// The device in use.
    pub fn chosen(s: *State, kind: Kind) ?*One {
        for (s.slice()) |*o| if (o.kind == kind and o.chosen) return o;
        return null;
    }
    pub fn many(s: *State, kind: Kind) usize {
        var n: usize = 0;
        for (s.slice()) |o| n += @intFromBool(o.kind == kind);
        return n;
    }
};

pub const Wish = struct {
    kind: Kind,
    key: u64,
    what: What,

    pub const What = union(enum) { volume: u16, muted: bool, choose };
};

/// Between the panel and the thread.
pub const Line = struct {
    lock: Mutex = .{},
    go: zui.os.sync.Bell,
    done: zui.os.sync.Bell,
    /// Not heard yet. A newer wish for the same thing takes the older one's place.
    wishes: [32]Wish = undefined,
    count: usize = 0,
    /// Wishes since the start.
    sent: u32 = 0,
    state: State = .{},
    /// Somebody looks: how loud the microphone is matters now.
    listen: bool = false,
    level: f32 = 0,
    quit: bool = false,

    pub fn init() !Line {
        const go: zui.os.sync.Bell = try .open();
        errdefer go.close();
        return .{ .go = go, .done = try .open() };
    }
    pub fn deinit(l: *Line) void {
        l.go.close();
        l.done.close();
    }

    fn put(l: *Line, w: Wish) u32 {
        l.lock.lock();
        defer l.lock.unlock();
        l.sent +%= 1;
        for (l.wishes[0..l.count]) |*o| if (o.kind == w.kind and o.key == w.key and std.meta.activeTag(o.what) == std.meta.activeTag(w.what)) {
            o.* = w;
            l.go.ring();
            return l.sent;
        };
        if (l.count < l.wishes.len) {
            l.wishes[l.count] = w;
            l.count += 1;
        }
        l.go.ring();
        return l.sent;
    }
};

pub const Sound = struct {
    /// Null in tests: what is wished for happens here only.
    line: ?*Line = null,
    now: State = .{},
    sent: u32 = 0,
    level: f32 = 0,
    listening: bool = false,
    scroll: kit.Scroll = .{},
    /// What was wished for last, for the tests.
    last: ?Wish = null,

    pub fn opened(s: *Sound) void {
        s.scroll = .{};
        s.level = 0;
    }

    /// Whether the microphone's level is wanted: only then is it listened to.
    pub fn listen(s: *Sound, on: bool) void {
        if (s.listening == on) return;
        s.listening = on;
        const l = s.line orelse return;
        l.lock.lock();
        l.listen = on;
        l.lock.unlock();
        l.go.ring();
    }

    /// Takes what the thread found out. True: something is different.
    pub fn take(s: *Sound) bool {
        const l = s.line orelse return false;
        _ = l.done.take();
        l.lock.lock();
        defer l.lock.unlock();
        s.level = l.level;
        // What was wished for since is more right than an older answer.
        if (l.state.heard == s.sent) s.now = l.state;
        return true;
    }

    pub fn wish(s: *Sound, w: Wish) void {
        s.last = w;
        const o = s.now.find(w.kind, w.key) orelse return;
        switch (w.what) {
            .volume => |v| o.volume = v,
            .muted => |m| o.muted = m,
            .choose => for (s.now.slice()) |*q| {
                if (q.kind == w.kind) q.chosen = q == o;
            },
        }
        if (s.line) |l| s.sent = l.put(w);
    }

    /// Setting it to something is wanting to hear it.
    pub fn set(s: *Sound, kind: Kind, key: u64, volume: u16) void {
        const o = s.now.find(kind, key) orelse return;
        if (o.muted) s.wish(.{ .kind = kind, .key = key, .what = .{ .muted = false } });
        if (o.volume != volume) s.wish(.{ .kind = kind, .key = key, .what = .{ .volume = volume } });
    }
    pub fn mute(s: *Sound, kind: Kind, key: u64) void {
        const o = s.now.find(kind, key) orelse return;
        s.wish(.{ .kind = kind, .key = key, .what = .{ .muted = !o.muted } });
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

/// Hundredths of what the server counts in.
pub fn percent(v: u32) u16 {
    return @intCast(@min(999, (@as(u64, v) * 100 + 0x8000) / 0x10000));
}

/// A device's name without what only a technician wants to know.
pub fn plain(words: []const u8, profile: []const u8) []const u8 {
    // The screen the sound goes to.
    if (std.mem.endsWith(u8, words, "]")) if (std.mem.findScalarLast(u8, words, '[')) |i| if (i + 2 < words.len) return words[i + 1 .. words.len - 1];
    var w = words;
    if (profile.len > 0 and std.mem.endsWith(u8, w, profile)) w = w[0 .. w.len - profile.len];
    for ([_][]const u8{ " Analog Stereo", " Digital Stereo (IEC958)", " Digital Stereo (HDMI)", " Mono", " Stereo" }) |end| if (std.mem.endsWith(u8, w, end)) {
        w = w[0 .. w.len - end.len];
    };
    w = std.mem.trimEnd(u8, w, " ");
    return if (w.len == 0) words else w;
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
        if (h.hit and !o.chosen) app.sound.wish(.{ .kind = kind, .key = o.key, .what = .choose });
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
    const n = o.key +% @backingInt(o.kind);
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

test "a device's name is what it says on the box" {
    try t.expectEqualStrings("BenQ GW2480L", plain("GA104 High Definition Audio Controller Digital Stereo (HDMI) [BenQ GW2480L]", "Digital Stereo (HDMI)"));
    try t.expectEqualStrings("IMMORTAL IM-300", plain("IMMORTAL IM-300 Digital Stereo (IEC958)", ""));
    try t.expectEqualStrings("Seiren Mini", plain("Seiren Mini Mono", "Mono"));
    try t.expectEqualStrings("Mono", plain("Mono", "Mono"));
    try t.expectEqualStrings("[]", plain("[]", ""));
    try t.expectEqualStrings("", plain("", ""));
}

test "hundredths" {
    try t.expectEqual(60, percent(39322));
    try t.expectEqual(100, percent(0x10000));
    try t.expectEqual(150, percent(0x18000));
    try t.expectEqual(999, percent(std.math.maxInt(u32)));
}

test "wishes: the newest counts, and older answers don't undo them" {
    var l: Line = try .init();
    defer l.deinit();
    var s: Sound = .{ .line = &l };
    l.state.add(.{ .kind = .out, .key = 7, .volume = 40, .chosen = true });
    l.state.add(.{ .kind = .out, .key = 9, .volume = 10 });
    try t.expect(s.take());
    s.set(.out, 7, 50);
    s.set(.out, 7, 60);
    s.set(.out, 9, 30);
    // Two are left of three, and the sum tells all of them.
    try t.expect(l.count == 2 and l.wishes[0].what.volume == 60 and l.sent == 3);
    // An answer from before.
    _ = s.take();
    try t.expectEqual(60, s.now.chosen(.out).?.volume);
    l.state.all[0].volume = 58;
    l.state.heard = 3;
    _ = s.take();
    try t.expectEqual(58, s.now.chosen(.out).?.volume);
    // Louder than it may be: it doesn't jump down, and doesn't go up.
    s.now.chosen(.out).?.volume = 120;
    try t.expect(s.louder(2, 100));
    try t.expectEqual(120, s.now.chosen(.out).?.volume);
    try t.expect(s.louder(-2, 100));
    try t.expectEqual(118, s.now.chosen(.out).?.volume);
    s.wish(.{ .kind = .out, .key = 9, .what = .choose });
    try t.expectEqual(9, s.now.chosen(.out).?.key);
    s.mute(.out, 9);
    try t.expectEqual(.sound_off, s.sign());
    s.set(.out, 9, 80);
    try t.expectEqual(.sound, s.sign());
}
