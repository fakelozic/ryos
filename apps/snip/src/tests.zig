//! Every unit test, and the whole of it by hand: mouse and keys go in, the picture that is taken comes out.

const std = @import("std");
const zui = @import("zui");
const cut = @import("cut.zig");
const ink = @import("ink.zig");
const moment_mod = @import("moment.zig");
const scenes = @import("scenes.zig");
const Cut = cut.Cut;
const Play = scenes.Play;
const Scene = scenes.Scene;
const sys = zui.os.sys;
const wl = zui.wl;
const t = std.testing;

test {
    _ = @import("main.zig");
}

fn play(comptime s: Scene, comptime body: fn (*Play) anyerror!void) !void {
    try scenes.play(t.allocator, &s, false, {}, struct {
        fn f(_: void, p: *Play) anyerror!void {
            try body(p);
        }
    }.f);
}
fn nothing(_: *Play) !void {}
const begin: Scene = .{ .name = "begin", .run = nothing };
const with_area: Scene = .{ .name = "area", .run = scenes.area };
const with_all: Scene = .{ .name = "drawn", .run = scenes.drawn };

fn taken(p: *Play) !Cut {
    return cut.of(p.app, &p.h.renderer);
}
/// How many pixels are other than on the frozen screen, the cut lying there at x, y.
fn changed(p: *Play, c: Cut, x: u32, y: u32) usize {
    const g = p.app.ground.?;
    var n: usize = 0;
    for (0..c.height) |row| {
        for (c.pixels[row * c.width ..][0..c.width], g.pixels[(y + row) * g.width + x ..][0..c.width]) |a, b| n += @intFromBool(a != b);
    }
    return n;
}
const ctrl: zui.input.Mods = .{ .ctrl = true };

test "what is seen is right in every scene, also where only a part was painted again" {
    for (&scenes.scenes) |*s| {
        errdefer std.debug.print("in {s}\n", .{s.name});
        // Checking every frame at two pixels to a unit takes long.
        try scenes.play(t.allocator, s, s.scale < 240, {}, struct {
            fn f(_: void, p: *Play) anyerror!void {
                try p.h.expectFullRedraw();
            }
        }.f);
    }
}

test "the first picture is the finished one: nothing begins to come in with it" {
    try play(.{ .name = "first", .run = nothing }, struct {
        fn f(p: *Play) !void {
            const a = p.app;
            for ([_]@TypeOf(a.choose.way){ .area, .window, .screen, .colour }) |way| {
                // As they are before there is anything to see.
                a.shade = .{};
                a.bar = .{};
                a.freeze(a.moment.?, way);
                for ([_]zui.motion.Track{ a.shade, a.bar }, [_]f32{ a.darkness(), 1 }) |track, is| {
                    const now = track.sample(p.h.now);
                    try t.expectEqual(is, now.value);
                    try t.expect(now.next == .rest);
                }
            }
        }
    }.f);
}

test "an area without anything drawn is the screen's own pixels: no bar, no shade, no frame" {
    try play(with_area, struct {
        fn f(p: *Play) !void {
            try p.press(.enter);
            try t.expect(p.app.end == .take);
            const c = try taken(p);
            defer c.deinit();
            try t.expectEqual([2]u32{ 561, 311 }, .{ c.width, c.height });
            try t.expectEqual(0, changed(p, c, 300, 160));
        }
    }.f);
}

test "what is drawn is in the picture, at a screen of any scale in the same places" {
    inline for (.{ 120, 150, 240 }) |scale| try play(.{ .name = "drawn", .scale = scale, .run = scenes.drawn }, struct {
        fn f(p: *Play) !void {
            try t.expectEqual(8, p.app.sketch.things.items.len);
            const c = try taken(p);
            defer c.deinit();
            const per = p.app.scale;
            const Spot = struct { [2]f32, u24 };
            // On the box's line, on the number's disc beside the digit, on the arrow.
            for ([_]Spot{ .{ .{ 490, 262 }, 0xf2793d }, .{ .{ 320, 190 }, 0xf2793d }, .{ .{ 734, 344 }, 0xf2793d } }) |q| {
                const x: usize = @intFromFloat(@round(q[0][0] * per) - @as(f32, @floatFromInt(p.app.choose.area.?.x0)));
                const y: usize = @intFromFloat(@round(q[0][1] * per) - @as(f32, @floatFromInt(p.app.choose.area.?.y0)));
                try t.expectEqual(0xff000000 | @as(u32, q[1]), c.pixels[y * c.width + x]);
            }
            // The marker lets what is under it through: brighter than the window there, and no plain yellow.
            const x: usize = @intFromFloat(@round(640 * per) - @as(f32, @floatFromInt(p.app.choose.area.?.x0)));
            const y: usize = @intFromFloat(@round(345 * per) - @as(f32, @floatFromInt(p.app.choose.area.?.y0)));
            const v = c.pixels[y * c.width + x] & 0xffffff;
            try t.expect(v != 0x22262a and v != 0xf5c542 and v >> 16 > 0x50);
        }
    }.f);
}

test "what is hidden can't be found out: whatever lay there, the picture is the same" {
    try play(with_area, struct {
        fn f(p: *Play) !void {
            try p.press(.h);
            try p.drag(&.{ .{ 490, 282 }, .{ 704, 314 } });
            inline for (.{ 0, 1 }) |way| {
                p.app.sketch.things.items[0].way = way;
                const first = try taken(p);
                defer first.deinit();
                // Other words there, that is to say: nonsense in every pixel well inside.
                const m = p.app.moment.?;
                const was = try t.allocator.dupe(u32, m.screen.?.pixels());
                defer t.allocator.free(was);
                const bytes = m.screen.?.bytes;
                _ = try sys.check(std.os.linux.mprotect(bytes.ptr, bytes.len, .{ .READ = true, .WRITE = true }));
                const pixels = std.mem.bytesAsSlice(u32, bytes);
                var random: std.Random.DefaultPrng = .init(7);
                for (284..312) |y| for (492..702) |x| {
                    pixels[y * m.width + x] = 0xff000000 | random.random().int(u32);
                };
                const second = try taken(p);
                defer second.deinit();
                @memcpy(pixels, was);
                try t.expectEqualSlices(u32, first.pixels, second.pixels);
            }
        }
    }.f);
}

test "undo goes back to the bare screen, redo to all that was drawn" {
    try play(with_all, struct {
        fn f(p: *Play) !void {
            const all = try taken(p);
            defer all.deinit();
            try t.expect(changed(p, all, 300, 160) > 1000);
            for (0..20) |_| _ = p.keyOf(.z, ctrl, "");
            try p.look();
            const bare = try taken(p);
            defer bare.deinit();
            try t.expectEqual(0, changed(p, bare, 300, 160));
            for (0..20) |_| _ = p.keyOf(.z, .{ .ctrl = true, .shift = true }, "");
            try p.look();
            const again = try taken(p);
            defer again.deinit();
            try t.expectEqualSlices(u32, all.pixels, again.pixels);
        }
    }.f);
}

test "Escape takes one thing back after the other, and drawings go only with a press of their own" {
    try play(with_area, struct {
        fn f(p: *Play) !void {
            const s = &p.app.sketch;
            try p.press(.b);
            try p.drag(&.{ .{ 400, 300 }, .{ 500, 400 } });
            try p.press(.t);
            try p.press(.escape);
            try p.press(.t);
            try p.click(700, 400);
            try p.types("hello");
            try t.expect(s.typing != null);
            var steps: usize = 0;
            while (p.app.end == .no) : (steps += 1) {
                if (steps == 10) return error.NeverLeaves;
                try p.press(.escape);
                // The words stay when only the typing ends.
                if (p.app.end == .no) try t.expectEqual(2, s.things.items.len);
            }
            // The typing, the tool, a warning, and out.
            try t.expectEqual(4, steps);
            try t.expect(p.app.end == .leave);
        }
    }.f);
}

test "a letter is a tool while an area is chosen, a letter while words are typed, and a way before both" {
    try play(begin, struct {
        fn f(p: *Play) !void {
            try p.press(.p);
            try t.expect(p.app.pointer);
            try p.press(.w);
            try t.expect(p.app.choose.way == .window);
            try p.press(.a);
            try scenes.area(p);
            try p.press(.p);
            try t.expect(p.app.pointer and p.app.sketch.tool == .pen);
            try p.press(.t);
            try p.click(400, 400);
            try p.types("map");
            try t.expect(p.app.sketch.tool == .words);
            try p.press(.enter);
            try t.expectEqualStrings("map", p.app.sketch.things.items[0].words);
            // The first Enter ends the words, the second takes the picture.
            try t.expect(p.app.end == .no);
            try p.press(.enter);
            try t.expect(p.app.end == .take);
        }
    }.f);
}

test "a click on a bar presses its button, and draws nothing under it" {
    try play(with_area, struct {
        fn f(p: *Play) !void {
            const s = &p.app.sketch;
            try p.press(.n);
            const row = s.row(p.app);
            try p.click(row.x + 22 + 28, row.y + 20);
            try t.expect(s.tool == .box);
            try p.drag(&.{ .{ row.x + 300, row.y + 20 }, .{ 500, 300 } });
            try t.expectEqual(0, s.things.items.len);
            const foot = p.app.foot();
            try p.click(foot.x + foot.w - 80, foot.y + foot.h / 2);
            try t.expect(p.app.end == .take);
        }
    }.f);
}

test "with something drawn a click beside the area keeps it, without it another area begins" {
    try play(with_area, struct {
        fn f(p: *Play) !void {
            const before = p.app.choose.area.?;
            try p.press(.b);
            try p.drag(&.{ .{ 400, 300 }, .{ 500, 400 } });
            try p.press(.escape);
            try t.expect(p.app.sketch.tool == null and p.app.end == .no);
            try p.drag(&.{ .{ 1100, 100 }, .{ 1200, 150 } });
            try t.expectEqual(before, p.app.choose.area.?);
            // Its edge is pulled all the same, and what is drawn stays where it was on the screen.
            try p.drag(&.{ .{ 860, 300 }, .{ 950, 300 } });
            try t.expectEqual(before.width() + 90, p.app.choose.area.?.width());
            try t.expectEqual([2]f32{ 400, 300 }, p.app.sketch.things.items[0].a);
            try p.press(.delete);
            for (0..3) |_| _ = p.keyOf(.z, ctrl, "");
            try t.expect(!p.app.sketch.any());
        }
    }.f);
}

test "an area of one pixel and one as large as the screen can be drawn on too" {
    try play(begin, struct {
        fn f(p: *Play) !void {
            try p.drag(&.{ .{ 0, 0 }, .{ 640, 300 }, .{ 1279, 799 } });
            try t.expectEqual([2]i32{ 1280, 800 }, .{ p.app.choose.area.?.width(), p.app.choose.area.?.height() });
            const row = p.app.sketch.row(p.app);
            try t.expect(row.x >= 0 and row.y >= 0 and row.x + row.w <= 1280 and row.y + row.h <= p.app.foot().y);
            try p.press(.a);
            try p.drag(&.{ .{ 100, 100 }, .{ 300, 300 } });
            const c = try taken(p);
            defer c.deinit();
            try t.expect(changed(p, c, 0, 0) > 100);
        }
    }.f);
    try play(begin, struct {
        fn f(p: *Play) !void {
            p.app.choose.area = .of(700, 400, 1, 1);
            try p.move(20, 20);
            try p.press(.n);
            try p.click(700.5, 400.5);
            const c = try taken(p);
            defer c.deinit();
            try t.expectEqual([2]u32{ 1, 1 }, .{ c.width, c.height });
        }
    }.f);
}

test "a window is whole, also where another lies over it or the screen ends" {
    try play(.{ .name = "window", .way = .window, .run = nothing }, struct {
        fn f(p: *Play) !void {
            const m = p.app.moment.?;
            try p.click(120, 120);
            try t.expect(p.app.end == .take);
            const c = try taken(p);
            defer c.deinit();
            try t.expectEqualSlices(u32, m.faces.items[0].here.pixels(), c.pixels);
            // Without its own picture it is what was seen of it.
            m.faces.items[0].here.deinit();
            m.faces.items[0] = .none;
            m.windows.items[0].place = .of(-100, 70, 620, 430);
            const d = try taken(p);
            defer d.deinit();
            try t.expectEqual([2]u32{ 520, 430 }, .{ d.width, d.height });
            try t.expectEqual(0, changed(p, d, 0, 70));
        }
    }.f);
}

test "the pointer is in the picture when the person wants it, and where it was" {
    try play(.{ .name = "screen", .way = .screen, .run = nothing }, struct {
        fn f(p: *Play) !void {
            const without = try taken(p);
            defer without.deinit();
            try t.expectEqual(0, changed(p, without, 0, 0));
            try p.press(.p);
            const with = try taken(p);
            defer with.deinit();
            try t.expectEqual(0xffffffff, with.pixels[311 * 1280 + 300]);
            const n = changed(p, with, 0, 0);
            try t.expect(n > 0 and n <= 12 * 12);
        }
    }.f);
}

test "a picture that was opened keeps its size, and isn't saved again without anything new" {
    try play(.{ .name = "page", .page = .{ 2000, 1500 }, .run = nothing }, struct {
        fn f(p: *Play) !void {
            try p.press(.enter);
            try t.expect(p.app.end == .no);
            // Somebody who wants to draw can begin at once.
            try t.expectEqual(.arrow, p.app.sketch.tool);
            const before = try t.allocator.dupe(u32, p.app.page.?.pixels);
            defer t.allocator.free(before);
            const r = p.app.sketch.place();
            try p.press(.b);
            try p.drag(&.{ .{ r.x + 20, r.y + 20 }, .{ r.x + r.w - 20, r.y + r.h - 20 } });
            const c = try taken(p);
            defer c.deinit();
            try t.expectEqual([2]u32{ 2000, 1500 }, .{ c.width, c.height });
            try t.expectEqualSlices(u32, before, p.app.page.?.pixels);
            try t.expect(changed(p, c, 0, 0) > 5000);
            _ = p.keyOf(.s, ctrl, "");
            try t.expect(p.app.end == .take);
        }
    }.f);
}

test "whatever a hand and a keyboard do, nothing breaks and the picture can be taken" {
    inline for (.{ begin, with_all, Scene{ .name = "page", .page = .{ 300, 200 }, .run = nothing } }, 0..) |s, seed| try play(s, struct {
        fn f(p: *Play) !void {
            var random: std.Random.DefaultPrng = .init(seed + 1);
            const r = random.random();
            const app = p.app;
            for (0..4000) |i| {
                const x = r.float(f32) * 1400 - 60;
                const y = r.float(f32) * 900 - 50;
                switch (r.uintLessThan(u8, 12)) {
                    0, 1, 2 => p.hand.move(app, &p.h.ui, x, y, p.h.now),
                    3, 4 => p.hand.press(app, &p.h.ui, x, y, p.h.now),
                    5, 6 => p.hand.release(app, &p.h.ui, x, y, p.h.now),
                    7 => p.hand.right(app, &p.h.ui, x, y, p.h.now),
                    8 => if (r.boolean()) p.hand.cancel(app, &p.h.ui, p.h.now) else p.hand.leave(app, &p.h.ui, p.h.now),
                    9 => app.sketch.wheel(app, r.intRangeAtMost(i32, -3, 3) * 120, 0),
                    else => {
                        const keys = [_]zui.input.Key{ .a, .b, .p, .m, .t, .n, .h, .w, .s, .c, .z, .y, .tab, .enter, .space, .escape, .delete, .backspace, .left, .right, .up, .down, .left_shift };
                        const mods: zui.input.Mods = .{ .ctrl = r.uintLessThan(u8, 5) == 0, .shift = r.boolean(), .alt = r.uintLessThan(u8, 9) == 0 };
                        _ = p.keyOf(keys[r.uintLessThan(usize, keys.len)], mods, if (r.boolean()) "é" else "x");
                    },
                }
                p.h.now += r.uintLessThan(u64, 400) * std.time.ns_per_ms;
                app.time = p.h.now;
                _ = app.step();
                // Giving up and taking would end it; here it goes on.
                app.end = .no;
                if (i % 16 == 0) try p.look();
                if (i % 200 == 0) if (app.page != null or app.choose.chosen() != null) {
                    const c = try taken(p);
                    c.deinit();
                };
            }
            try p.h.expectFullRedraw();
        }
    }.f);
}

// ── what the window program says ─────────────────────────────────────────────────────────────

const still_mod = @import("still.zig");
const Still = still_mod.Still;
const S = @import("protocols").ryo_still_v1;
const Fake = wl.testing.Fake;

/// Hears what it says, as `main.zig` does.
const Ear = struct {
    pub const HandleError = anyerror;
    globals: wl.Globals = .{},
    still: ?Still = null,
    news: [16]still_mod.News = undefined,
    n: usize = 0,

    pub fn handle(e: *Ear, m: wl.Message) !void {
        if (try e.globals.handle(m)) return;
        if (e.still) |*s| if (try s.handle(m)) |news| {
            e.news[e.n] = news;
            e.n += 1;
        };
    }
};
fn memory(bytes: usize) !sys.fd_t {
    return sys.sharedMemory("snip", bytes);
}
fn says(comptime on_bind: fn (*Fake, u32) anyerror!void, comptime on_request: ?*const fn (*Fake, wl.Message) anyerror!bool, then: fn (*Ear, *wl.Conn) anyerror!void) !void {
    var server: Fake = .{ .globals = &.{.{ .interface = &S.interface, .version = S.version }}, .on_request = on_request, .on_bind = struct {
        fn f(s: *Fake, b: wl.testing.Bound) !void {
            if (b.interface == &S.interface) try on_bind(s, b.id);
        }
    }.f };
    var c = try server.start();
    errdefer std.debug.print("the window program ended with {any}\n", .{server.failure});
    {
        defer c.deinit();
        var e: Ear = .{};
        try e.globals.listen(&c);
        try c.roundtrip(&e);
        e.still = (try Still.init(t.allocator, &c, &e.globals)).?;
        defer e.still.?.deinit();
        try c.roundtrip(&e);
        try then(&e, &c);
    }
    try server.join();
}
fn sends(s: *Fake, id: u32, bytes: usize, w: u32, h: u32) !void {
    try s.post(S, id, .{ .moment = .{ .width = w, .height = h, .scale = 150 } });
    const fd = try memory(bytes);
    try s.post(S, id, .{ .screen = .{ .picture = @fromBackingInt(fd) } });
}

test "the moment comes as the window program says it, and a window's picture when it is asked for" {
    try says(struct {
        fn f(s: *Fake, id: u32) !void {
            try s.post(S, id, .{ .wanted = .{ .way = S.Way.window, .at_once = 0 } });
            try s.post(S, id, .{ .moment = .{ .width = 200, .height = 100, .scale = 150 } });
            try s.post(S, id, .{ .room = .{ .x = 0, .y = 10, .width = 200, .height = 80 } });
            try s.post(S, id, .{ .window = .{ .number = 7, .x = -5, .y = 10, .width = 50, .height = 40, .flags = S.Flags.round } });
            try s.post(S, id, .{ .window = .{ .number = 9, .x = 20, .y = 20, .width = 50, .height = 40, .flags = S.Flags.in_use } });
            try s.post(S, id, .{ .done = .{} });
        }
    }.f, struct {
        fn f(s: *Fake, m: wl.Message) !bool {
            if (!m.is(S)) return false;
            var args: [4]wl.Arg = undefined;
            if (std.mem.eql(u8, m.info().?.name, "screen")) {
                try s.post(S, m.id, .{ .screen = .{ .picture = @fromBackingInt(try memory(200 * 100 * 4)) } });
                return true;
            }
            if (!std.mem.eql(u8, m.info().?.name, "picture")) return false;
            const number = (try m.args(&args))[0].uint;
            if (number == 9) {
                try s.post(S, m.id, .{ .no_picture = .{ .window = 9 } });
                return true;
            }
            const fd = try memory(50 * 40 * 4);
            try s.post(S, m.id, .{ .picture = .{ .window = number, .picture = @fromBackingInt(fd) } });
            return true;
        }
    }.f, struct {
        fn f(e: *Ear, c: *wl.Conn) !void {
            const s = &e.still.?;
            try t.expectEqual(2, e.n);
            try t.expect(e.news[0].wanted.way == .window and !e.news[0].wanted.at_once and e.news[1] == .ready and !s.failed);
            try t.expectEqual([2]u32{ 200, 100 }, .{ s.moment.width, s.moment.height });
            try t.expectEqual(1.25, s.moment.scale());
            try t.expect(s.moment.windows.items[1].in_use and s.moment.windows.items[0].round and s.moment.pictureOf(0) == null);
            for (0..3) |_| for (0..2) |i| s.ask(i);
            try c.roundtrip(e);
            // Asked for once, however often it is wanted.
            try t.expectEqual(4, e.n);
            try t.expectEqual(50, s.moment.pictureOf(0).?.width);
            try t.expect(s.moment.faces.items[1] == .none and s.moment.pictureOf(1) == null);
            // The pixels of the screen only when they are wanted, and once.
            try t.expect(s.moment.ground() == null);
            for (0..2) |_| s.bring();
            try c.roundtrip(e);
            try t.expect(e.n == 5 and e.news[4] == .screen and !s.failed);
            try t.expectEqual(200 * 100, s.moment.ground().?.pixels.len);
        }
    }.f);
}

test "a picture that is shorter than was said isn't touched, and it is told" {
    try says(struct {
        fn f(s: *Fake, id: u32) !void {
            try sends(s, id, 200 * 100 * 4 - 4096, 200, 100);
            try s.post(S, id, .{ .done = .{} });
        }
    }.f, null, struct {
        fn f(e: *Ear, _: *wl.Conn) !void {
            try t.expect(e.still.?.failed and e.still.?.moment.screen == null and e.news[0] == .screen and e.news[1] == .ready);
        }
    }.f);
    for ([_][2]u32{ .{ 0, 10 }, .{ 10, 0 }, .{ 40000, 10 }, .{ 10, 1 << 31 } }) |size| try t.expectError(error.Refused, moment_mod.Picture.of(try memory(4096), size[0], size[1]));
}

test "pictures of windows nobody knows are let go, and a lock in the middle ends it" {
    try says(struct {
        fn f(s: *Fake, id: u32) !void {
            const fd = try memory(64);
            try s.post(S, id, .{ .picture = .{ .window = 3, .picture = @fromBackingInt(fd) } });
            try s.post(S, id, .{ .no_picture = .{ .window = 4 } });
            try s.post(S, id, .{ .wanted = .{ .way = 99, .at_once = 1 } });
            try s.post(S, id, .{ .over = .{} });
        }
    }.f, null, struct {
        fn f(e: *Ear, _: *wl.Conn) !void {
            try t.expect(e.news[e.n - 1] == .over and e.news[e.n - 2].wanted.way == .area and e.still.?.moment.windows.items.len == 0);
        }
    }.f);
}

test "asked whether it is well it says so, and once it has let go of the moment it says nothing more" {
    try says(struct {
        fn f(s: *Fake, id: u32) !void {
            try s.post(S, id, .{ .asks = .{} });
        }
    }.f, struct {
        fn f(s: *Fake, m: wl.Message) !bool {
            if (!m.is(S)) return false;
            const name = m.info().?.name;
            // This is how the test hears of each.
            if (std.mem.eql(u8, name, "here")) try s.post(S, m.id, .{ .wanted = .{ .way = S.Way.colour, .at_once = 0 } });
            return std.mem.eql(u8, name, "here");
        }
    }.f, struct {
        fn f(e: *Ear, c: *wl.Conn) !void {
            try c.roundtrip(e);
            try t.expect(e.n == 1 and e.news[0].wanted.way == .colour);
            const s = &e.still.?;
            s.release();
            s.release();
            try c.roundtrip(e);
            try t.expectEqual(1, e.n);
        }
    }.f);
}
