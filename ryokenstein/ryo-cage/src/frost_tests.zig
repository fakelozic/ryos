//! Glass and haze: compared with the same sums done slowly, and what happens when something below moves.

const std = @import("std");
const zui = @import("zui");
const p = zui.wl.protocol;
const more = @import("more");
const testing = std.testing;
const t = @import("tests.zig");
const Desk = t.Desk;
const App = t.App;
const Win = t.Win;
const Paper = t.Paper;
const Person = @import("input_tests.zig").Person;
const Plate = @import("layer_tests.zig").Plate;
const Shop = @import("card_tests.zig").Shop;
const Card = @import("card.zig").Card;
const Rect = @import("region.zig").Rect;
const frost = @import("frost.zig");
const windowOf = @import("window_tests.zig").windowOf;
const F = more.ryo_frost_v1;
const A = p.zwlr_layer_surface_v1.Anchor;
const Fixed = zui.wl.Fixed;

fn fixed(v: f64) Fixed {
    return .fromFloat(v);
}

/// The glass of a surface.
pub const Pane = struct {
    id: u32,

    pub fn init(a: *App, surface: u32) !Pane {
        const m = try a.bind(more.ryo_frost_manager_v1, 2);
        return .{ .id = try more.ryo_frost_manager_v1.get_frost(&a.conn, m, surface) };
    }

    fn shape(g: Pane, a: *App, r: Rect, radius: f64) !void {
        try F.set_shape(&a.conn, g.id, r.x0, r.y0, r.width(), r.height(), fixed(radius), fixed(2));
    }

    fn glass(g: Pane, a: *App, blur: f64, saturation: f64, brightness: f64, source: u32) !void {
        try F.set_glass(&a.conn, g.id, fixed(blur), fixed(saturation), fixed(brightness), source);
    }
};

/// The screen, soft, as the glass should show it at one pixel. The slow way, after the definition.
fn expected(screen: []const u32, w: i32, h: i32, x: i32, y: i32, blur: f64, saturation: f64, brightness: f64) [3]f64 {
    const far: i32 = @intFromFloat(@ceil(blur * 3.5));
    var sum: [3]f64 = @splat(0);
    var all: f64 = 0;
    var j = -far;
    while (j <= far) : (j += 1) {
        const wy = @exp(-@as(f64, @floatFromInt(j * j)) / (2 * blur * blur));
        const row: usize = @intCast(std.math.clamp(y + j, 0, h - 1) * w);
        var i = -far;
        while (i <= far) : (i += 1) {
            const much = wy * @exp(-@as(f64, @floatFromInt(i * i)) / (2 * blur * blur));
            const c = screen[row + @as(usize, @intCast(std.math.clamp(x + i, 0, w - 1)))];
            for (&sum, [_]u5{ 16, 8, 0 }) |*to, shift| to.* += much * @as(f64, @floatFromInt(c >> shift & 0xff));
            all += much;
        }
    }
    for (&sum) |*v| v.* /= all;
    const grey = 0.213 * sum[0] + 0.715 * sum[1] + 0.072 * sum[2];
    for (&sum) |*v| v.* = std.math.clamp(grey + (v.* - grey) * saturation, 0, 255) * brightness;
    return sum;
}

/// What a bound makes of it, after the definition: up to 55 % of the way nothing, then less and less.
fn held(v: f64, most: f64) f64 {
    const from = most * 0.55;
    return if (v <= from) v else from + (most - from) * (1 - @exp((from - v) / (most - from)));
}

test "under an app's own colour enough grain is left to hide every step" {
    var r: Scene = undefined;
    try r.init(120);
    defer r.deinit();
    const d = &r.d;
    var q: Plate = try .ask(&r.a, r.shell, .{ .size = .{ 120, 110 }, .on = A.top | A.left, .color = 0xa3000000 });
    const g: Pane = try .init(&r.a, q.surface);
    try g.shape(&r.a, .of(0, 0, 120, 110), 0);
    try g.glass(&r.a, 3, 1, 1, 0);
    try q.draw(&r.a, d);
    const under = @import("window_tests.zig").windowOf(&r.k);
    under.x = 0;
    under.y = 0;
    // One even colour after another: none may come out as one flat colour.
    for (0..6) |i| {
        const c: u32 = @intCast(0x50 + i);
        r.k.paper.fill(.of(0, 0, 130, 120), c << 16 | c << 8 | c);
        try t.present(&r.k.app, r.k.win.surface, &r.k.paper);
        try r.k.app.sync(d);
        d.server.changed();
        d.turn();
        const after = try r.screen();
        defer testing.allocator.free(after);
        var most: usize = 0;
        var counts: [256]usize = @splat(0);
        for (40..70) |y| for (40..70) |x| {
            const v = after[y * wide + x] & 0xff;
            counts[v] += 1;
            most = @max(most, counts[v]);
        };
        // At the best place between two steps half are one of them, at the worst three quarters.
        try testing.expect(most < 900 * 85 / 100);
    }
}

test "a white window is no bright patch in dark glass, nor a black one a hole in light glass" {
    // Nothing, dark glass, light glass, both.
    for ([_][2]f64{ .{ 0, 1 }, .{ 0, 0.4 }, .{ 0.6, 1 }, .{ 0.2, 0.8 } }) |bounds| for ([_]u32{ 0x00ffffff, 0x00000000, 0x00ff8020, 0x00303840 }) |color| {
        var r: Scene = undefined;
        try r.init(120);
        defer r.deinit();
        const d = &r.d;
        r.k.paper.fill(.of(0, 0, 130, 120), color);
        try t.present(&r.k.app, r.k.win.surface, &r.k.paper);
        try r.k.app.sync(d);
        const under = @import("window_tests.zig").windowOf(&r.k);
        under.x = 0;
        under.y = d.server.screen.logical().height() - 120;
        d.server.changed();
        d.turn();
        var q: Plate = try .ask(&r.a, r.shell, .{ .size = .{ 130, 120 }, .on = A.bottom | A.left, .color = 0 });
        const g: Pane = try .init(&r.a, q.surface);
        try g.shape(&r.a, .of(0, 0, 130, 120), 0);
        // In this order too the bounds stay.
        try F.set_bounds(&r.a.conn, g.id, fixed(bounds[0]), fixed(bounds[1]));
        try g.glass(&r.a, 3, 1, 1, 0);
        try q.draw(&r.a, d);
        const after = try r.screen();
        defer testing.allocator.free(after);
        var want: [3]f64 = .{ @floatFromInt(color >> 16 & 0xff), @floatFromInt(color >> 8 & 0xff), @floatFromInt(color & 0xff) };
        const grey = (0.213 * want[0] + 0.715 * want[1] + 0.072 * want[2]) / 255;
        if (bounds[1] < 1) for (&want) |*v| {
            v.* *= held(grey, bounds[1]) / @max(grey, 0.0001);
        };
        if (bounds[0] > 0) for (&want) |*v| {
            v.* += 255 * (1 - held(1 - grey, 1 - bounds[0]) - grey);
        };
        try close(want, after[(330 - 60) * wide + 60], 3.5);
    };
}

fn close(want: [3]f64, got: u32, most: f64) !void {
    for (want, [_]u5{ 16, 8, 0 }) |w, shift| {
        const g: f64 = @floatFromInt(got >> shift & 0xff);
        if (@abs(@min(w, 255) - g) <= most) continue;
        std.debug.print("wanted {d:.1} {d:.1} {d:.1}, got {x}\n", .{ want[0], want[1], want[2], got });
        return error.TestUnexpectedResult;
    }
}

/// Of the screen. No number that can be halved often, and neither is its height.
const wide = 470;

const Scene = struct {
    d: Desk,
    a: App,
    shell: u32,
    k: Person,

    /// Two windows of strong colours on a dark ground.
    fn init(r: *Scene, scale: u32) !void {
        const card = try Shop.card();
        r.d = try .initWith(testing.allocator, wide, 330, scale, card);
        r.a = try .init(&r.d);
        r.shell = try r.a.bind(p.zwlr_layer_shell_v1, 3);
        try r.k.init(&r.d, 60, 40, 130, 120, 0x00ff8020);
        r.k.paper.fill(.of(40, 30, 50, 60), 0x002040ff);
        try t.present(&r.k.app, r.k.win.surface, &r.k.paper);
        try r.k.app.sync(&r.d);
    }

    fn deinit(r: *Scene) void {
        r.k.deinit();
        r.a.deinit();
        r.d.deinit();
    }

    fn screen(r: *Scene) ![]u32 {
        return r.d.server.screen.card.?.read(testing.allocator);
    }
};

test "glass shows what a slow sum of the same blur says" {
    for ([_]u32{ 120, 180 }) |scale| for ([_]f64{ 1.5, 6, 20 }) |blur| for ([_]bool{ false, true }) |at_right| {
        var r: Scene = undefined;
        try r.init(scale);
        defer r.deinit();
        const d = &r.d;
        // Strong colours up to the end of the screen.
        const under = @import("window_tests.zig").windowOf(&r.k);
        under.x = if (at_right) d.server.screen.logical().width() - 130 else 60;
        under.y = d.server.screen.logical().height() - 120;
        d.server.changed();
        d.turn();
        const before = try r.screen();
        defer testing.allocator.free(before);
        // It reaches the lower left end of the screen.
        const size = d.server.screen.logical();
        const high: i32 = size.height() - 60;
        var q: Plate = try .ask(&r.a, r.shell, .{ .size = .{ 160, @intCast(high) }, .on = A.bottom | if (at_right) A.right else A.left, .color = 0 });
        const g: Pane = try .init(&r.a, q.surface);
        try g.shape(&r.a, .of(0, 0, 160, high), 12);
        try g.glass(&r.a, blur, 1.6, 0.8, 0);
        try q.draw(&r.a, d);
        const after = try r.screen();
        defer testing.allocator.free(after);
        const per = @as(f64, @floatFromInt(scale)) / 120;
        const bottom = 330;
        const top: i32 = bottom - @as(i32, @intFromFloat(@round(@as(f64, @floatFromInt(high)) * per)));
        const right: i32 = @intFromFloat(@round(160 * per));
        const from: i32 = if (at_right) wide - right else 0;
        // 1.5 of it is the grain.
        const n = @as(f64, if (blur * per < 5.2) 3.3 else 5);
        for ([_][2]i32{ .{ 0, bottom - 20 }, .{ 20, bottom - 1 }, .{ 70, top + 30 }, .{ 100, top + 10 }, .{ 111, top + 60 }, .{ 133, top + 41 }, .{ right - 1, top + 50 }, .{ 90, bottom - 80 } }) |spot| {
            const at = [2]i32{ spot[0] + from, spot[1] };
            const i: usize = @intCast(at[1] * wide + at[0]);
            close(expected(before, wide, 330, at[0], at[1], blur * per, 1.6, 0.8), after[i], n) catch |err| {
                std.debug.print("at {d}, {d}, blur {d}, scale {d}\n", .{ at[0], at[1], blur, scale });
                return err;
            };
        }
        // Its round corner, and what is beside it, stay as they were.
        for ([_][2]i32{ .{ 0, top }, .{ right - 1, top }, .{ right, top + 40 }, .{ 100, top - 1 } }) |spot| {
            const at = [2]i32{ if (at_right and spot[0] == right) from - 1 else spot[0] + from, spot[1] };
            const i: usize = @intCast(at[1] * wide + at[0]);
            try testing.expectEqual(before[i], after[i]);
        }
        try d.checkRedraw();
        try q.close(&r.a, d);
        const gone = try r.screen();
        defer testing.allocator.free(gone);
        try testing.expectEqualSlices(u32, before, gone);
    };
}

test "glass is made again when something near below it changes, and only then" {
    var r: Scene = undefined;
    try r.init(120);
    defer r.deinit();
    const d = &r.d;
    const kit = &d.server.screen.card.?.kit;
    var q: Plate = try .ask(&r.a, r.shell, .{ .size = .{ wide, 40 }, .on = A.bottom, .color = 0x20000020 });
    const g: Pane = try .init(&r.a, q.surface);
    try g.shape(&r.a, .of(0, 0, wide, 40), 0);
    try g.glass(&r.a, 10, 1, 1, 0);
    try q.draw(&r.a, d);
    const made = kit.poured;
    const calm = d.at(100, 291);
    // Its own picture, and one far away: nothing to do.
    q.paper.?.fill(.of(10, 10, 5, 5), 0xffffffff);
    try t.present(&r.a, q.surface, &q.paper.?);
    try r.a.sync(d);
    r.k.paper.fill(.of(0, 0, 130, 120), 0x00ffffff);
    try t.present(&r.k.app, r.k.win.surface, &r.k.paper);
    try r.k.app.sync(d);
    try testing.expectEqual(made, kit.poured);
    try testing.expectEqual(calm, d.at(100, 291));
    try d.checkRedraw();
    // The window comes near.
    @import("window_tests.zig").windowOf(&r.k).y = 165;
    d.server.changed();
    d.turn();
    try testing.expect(kit.poured > made);
    const near = d.at(100, 291);
    try testing.expect(near != calm);
    try d.checkRedraw();
    const now = kit.poured;
    // It draws, but far from the glass: only the part near it counts.
    r.k.paper.fill(.of(0, 0, 130, 20), 0x000000ff);
    try p.wl_surface.attach(&r.k.app.conn, r.k.win.surface, r.k.paper.buffer, 0, 0);
    try p.wl_surface.damage_buffer(&r.k.app.conn, r.k.win.surface, 0, 0, 130, 20);
    try p.wl_surface.commit(&r.k.app.conn, r.k.win.surface);
    try r.k.app.sync(d);
    try testing.expectEqual(now, kit.poured);
    r.k.paper.fill(.of(0, 100, 130, 20), 0x000000ff);
    try t.present(&r.k.app, r.k.win.surface, &r.k.paper);
    try r.k.app.sync(d);
    try testing.expect(kit.poured > now);
    try testing.expect(d.at(100, 291) != near);
    try d.checkRedraw();
    // The card crashes: all is made again and looks the same.
    const whole = try r.screen();
    defer testing.allocator.free(whole);
    d.server.screen.card.?.crash = true;
    d.server.changed();
    r.k.paper.fill(.of(0, 0, 1, 1), 0x000000ff);
    try t.present(&r.k.app, r.k.win.surface, &r.k.paper);
    try r.k.app.sync(d);
    const again = try r.screen();
    defer testing.allocator.free(again);
    try testing.expectEqualSlices(u32, whole, again);
    // Nothing happened: nothing is drawn.
    d.server.changed();
    d.turn();
    try testing.expect(d.server.screen.painter.damage.empty());
    // The window goes, and with it its light.
    const lit = d.at(100, 291);
    try p.wl_surface.attach(&r.k.app.conn, r.k.win.surface, 0, 0, 0);
    try p.wl_surface.commit(&r.k.app.conn, r.k.win.surface);
    try r.k.app.sync(d);
    try testing.expect(d.at(100, 291) != lit);
    try testing.expectEqual(calm, d.at(100, 291));
    try d.checkRedraw();
    // What was needed on the way is let go after some pictures, without a clock.
    for (0..6) |i| {
        q.paper.?.fill(.of(0, 0, 5, 5), @intCast(i));
        try t.present(&r.a, q.surface, &q.paper.?);
        try r.a.sync(d);
    }
    try testing.expectEqual(@as(usize, 0), kit.pots.items.len);
    // Without glass the ground is back.
    try F.destroy(&r.a.conn, g.id);
    try p.wl_surface.commit(&r.a.conn, q.surface);
    try r.a.sync(d);
    try testing.expectEqual(@as(usize, 0), d.server.screen.card.?.shots);
    try d.checkRedraw();
    try q.close(&r.a, d);
}

test "the glass of windows shows only the desktop, and they share it" {
    var r: Scene = undefined;
    try r.init(120);
    defer r.deinit();
    const d = &r.d;
    d.server.scene.with_wall = true;
    d.server.changed();
    d.turn();
    const kit = &d.server.screen.card.?.kit;
    const wall = try d.server.screen.card.?.read(testing.allocator);
    defer testing.allocator.free(wall);
    var people: [2]Person = undefined;
    for (&people, 0..) |*k, i| {
        try k.init(d, 30 + 60 * @as(i32, @intCast(i)), 30, 200, 150, 0);
        k.paper.deinit();
        k.paper = try .init(&k.app, 200, 150, t.argb, 0);
        const g: Pane = try .init(&k.app, k.win.surface);
        try g.shape(&k.app, .of(0, 0, 200, 150), 10);
        try g.glass(&k.app, 30, 1.9, 0.7, 1);
        try k.win.show(&k.app, d, &k.paper);
    }
    defer for (&people) |*k| k.deinit();
    const card = d.server.screen.card.?;
    try testing.expectEqual(@as(usize, 1), card.shots);
    const made = kit.poured;
    // The bright window right below isn't seen in it.
    const seen = d.at(120, 100);
    r.k.paper.fill(.of(0, 0, 130, 120), 0x00ffffff);
    try t.present(&r.k.app, r.k.win.surface, &r.k.paper);
    try r.k.app.sync(d);
    try testing.expectEqual(seen, d.at(120, 100));
    // Moving costs nothing, and also half outside of the screen it is right.
    const w = @import("window_tests.zig").windowOf(&people[1]);
    for ([_]i32{ 200, -100, 400 }) |x| {
        w.x = x;
        d.server.changed();
        d.turn();
        try d.checkRedraw();
    }
    try testing.expectEqual(made, kit.poured);
    try testing.expectEqual(@as(usize, 1), card.shots);
    d.server.changed();
    d.turn();
    try testing.expect(d.server.screen.painter.damage.empty());
    // The last one hides: nobody needs it any more.
    for (&people) |*k| {
        try p.wl_surface.attach(&k.app.conn, k.win.surface, 0, 0, 0);
        try p.wl_surface.commit(&k.app.conn, k.win.surface);
        try k.app.sync(d);
    }
    try testing.expectEqual(@as(usize, 0), card.shots);
}

const E = p.ext_background_effect_surface_v1;

test "an app that only asks for a blur gets the same glass, and only in the pieces it names" {
    for ([_]u32{ 120, 150 }) |scale| {
        var r: Scene = undefined;
        try r.init(scale);
        defer r.deinit();
        const d = &r.d;
        d.server.scene.with_wall = true;
        d.server.changed();
        d.turn();
        var k: Person = undefined;
        try k.init(d, 60, 40, 200, 150, 0);
        defer k.deinit();
        const a = &k.app;
        k.paper.deinit();
        k.paper = try .init(a, 200, 150, t.argb, 0);
        try k.win.show(a, d, &k.paper);
        const card = d.server.screen.card.?;
        const bare = try card.read(testing.allocator);
        defer testing.allocator.free(bare);
        // As one of ours says it.
        const g: Pane = try .init(a, k.win.surface);
        try g.shape(a, .of(0, 0, 200, 150), 0);
        try g.glass(a, d.server.scene.style.glass.blur, d.server.scene.style.glass.saturation, 1, 1);
        try t.present(a, k.win.surface, &k.paper);
        try a.sync(d);
        const ours = try card.read(testing.allocator);
        defer testing.allocator.free(ours);
        try F.destroy(&a.conn, g.id);
        // And as everybody does: the corners are left out, line by line, and it may reach too far.
        const effects = try a.bind(p.ext_background_effect_manager_v1, 1);
        const e = try p.ext_background_effect_manager_v1.get_background_effect(&a.conn, effects, k.win.surface);
        const region = try p.wl_compositor.create_region(&a.conn, a.compositor);
        const pieces = [_]Rect{ .of(3, 0, 194, 1), .of(1, 1, 198, 1), .of(0, 2, 200, 500) };
        for (pieces) |q| try p.wl_region.add(&a.conn, region, q.x0, q.y0, q.width(), q.height());
        try E.set_blur_region(&a.conn, e, region);
        try p.wl_region.destroy(&a.conn, region);
        try a.sync(d);
        try testing.expectEqual(@as(?bool, true), a.can_blur);
        // It counts with the next picture.
        try testing.expect(windowOf(&k).surface.blur.empty());
        try t.present(a, k.win.surface, &k.paper);
        try a.sync(d);
        try d.checkRedraw();
        const theirs = try card.read(testing.allocator);
        defer testing.allocator.free(theirs);
        const row = d.server.screen.width;
        const px = struct {
            fn px(v: i32, of: u32) i32 {
                return @divFloor(v * @as(i32, @intCast(of)) + 60, 120);
            }
        }.px;
        const at = windowOf(&k).origin();
        var glass: usize = 0;
        for (theirs, ours, bare, 0..) |is, soft, sharp, i| {
            const x: i32 = @intCast(i % row);
            const y: i32 = @intCast(i / row);
            const in = for (pieces) |q| {
                const cut = q.intersect(.of(0, 0, 200, 150));
                if (x >= px(at[0] + cut.x0, scale) and x < px(at[0] + cut.x1, scale) and y >= px(at[1] + cut.y0, scale) and y < px(at[1] + cut.y1, scale)) break true;
            } else false;
            glass += @intFromBool(in);
            // Ours is cut to a shape, which may round a colour the other way.
            for ([_]u5{ 0, 8, 16 }) |shift| {
                const off = @as(i32, @intCast(is >> shift & 0xff)) - @as(i32, @intCast((if (in) soft else sharp) >> shift & 0xff));
                try testing.expect(@abs(off) <= @intFromBool(in));
            }
        }
        try testing.expect(glass > 200 * 140);
        // Without a region, without the object, and without the surface there is none.
        try E.set_blur_region(&a.conn, e, 0);
        try t.present(a, k.win.surface, &k.paper);
        try a.sync(d);
        try testing.expect(windowOf(&k).surface.blur.empty() and card.shots == 0);
        const again = try p.wl_compositor.create_region(&a.conn, a.compositor);
        // More pieces than anybody needs: the largest count.
        for (0..200) |i| try p.wl_region.add(&a.conn, again, @intCast(i % 2), @intCast(2 * i), 10 + @as(i32, @intCast(i)), 1);
        try E.set_blur_region(&a.conn, e, again);
        try t.present(a, k.win.surface, &k.paper);
        try a.sync(d);
        const kept = windowOf(&k).surface.blur.rects();
        try testing.expectEqual(@import("surface.zig").Surface.most_blurs, kept.len);
        for (kept) |q| try testing.expect(q.width() >= 10 + 200 - 64);
        try E.destroy(&a.conn, e);
        try t.present(a, k.win.surface, &k.paper);
        try a.sync(d);
        try testing.expect(windowOf(&k).surface.blur.empty() and windowOf(&k).surface.effect_id == 0);
    }
}

test "two effects for one surface, two kinds of content, or a blur for one that is gone end the app" {
    const more_ = more.wp_content_type_manager_v1;
    var d: Desk = try .init(testing.allocator, 100, 80, 120);
    defer d.deinit();
    for ([_][]const u8{ "has one already", "has one already", "its surface is gone" }, 0..) |words, which| {
        var a: App = try .init(&d);
        defer a.deinit();
        const s = try p.wl_compositor.create_surface(&a.conn, a.compositor);
        const effects = try a.bind(p.ext_background_effect_manager_v1, 1);
        const kinds = try a.bind(more_, 1);
        const e = try p.ext_background_effect_manager_v1.get_background_effect(&a.conn, effects, s);
        _ = try more_.get_surface_content_type(&a.conn, kinds, s);
        try a.sync(&d);
        try testing.expect(!a.broken);
        try testing.expectEqual(@as(?bool, false), a.can_blur);
        t.reason_len = 0;
        switch (which) {
            0 => _ = try p.ext_background_effect_manager_v1.get_background_effect(&a.conn, effects, s),
            1 => _ = try more_.get_surface_content_type(&a.conn, kinds, s),
            else => {
                try p.wl_surface.destroy(&a.conn, s);
                try E.set_blur_region(&a.conn, e, 0);
            },
        }
        try a.sync(&d);
        try testing.expect(std.mem.find(u8, t.reason_buf[0..t.reason_len], words) != null);
    }
}

test "the desktop's own glass, such as a panel on the wallpaper, has a picture of its own" {
    var r: Scene = undefined;
    try r.init(120);
    defer r.deinit();
    const d = &r.d;
    d.server.scene.with_wall = true;
    var panes: [2]Plate = undefined;
    for (&panes, [_]u32{ p.zwlr_layer_shell_v1.Layer.background, p.zwlr_layer_shell_v1.Layer.top }) |*q, level| {
        q.* = try .ask(&r.a, r.shell, .{ .level = level, .size = .{ 120, 80 }, .on = A.left | A.top, .color = 0 });
        const g: Pane = try .init(&r.a, q.surface);
        try g.shape(&r.a, .of(0, 0, 120, 80), 10);
        try g.glass(&r.a, 8, 1.9, 0.7, 1);
        try q.draw(&r.a, d);
        for (0..3) |_| {
            d.server.changed();
            d.turn();
            try d.checkRedraw();
        }
    }
    try testing.expectEqual(@as(usize, 2), d.server.screen.card.?.shots);
}

test "a menu has glass too" {
    var r: Scene = undefined;
    try r.init(120);
    defer r.deinit();
    const d = &r.d;
    const m = try r.k.menu(r.k.win.xdg, 10, 10, 80, 60);
    var paper: Paper = try .init(&r.k.app, 80, 60, t.argb, 0);
    defer paper.deinit();
    const g: Pane = try .init(&r.k.app, m.surface);
    try g.shape(&r.k.app, .of(0, 0, 80, 60), 0);
    try g.glass(&r.k.app, 10, 1, 0.5, 0);
    const before = try r.screen();
    defer testing.allocator.free(before);
    try r.k.showMenu(d, m, &paper);
    const w = r.k.app.client.conn.get(m.popup).?.data.surface.window.?;
    const at = w.place();
    try close(expected(before, wide, 330, at.x0 + 40, at.y0 + 5, 10, 1, 0.5), d.at(@intCast(at.x0 + 40), @intCast(at.y0 + 5)), 3);
    try d.checkRedraw();
    d.server.changed();
    d.turn();
    try testing.expect(d.server.screen.painter.damage.empty());
}

/// Time goes by, picture by picture.
fn wait(d: *Desk, millis: u64) void {
    const until = d.now + millis * std.time.ns_per_ms;
    while (d.now < until) {
        d.now += 7 * std.time.ns_per_ms;
        d.server.scene.now = d.now;
        d.server.time = @truncate(d.now / std.time.ns_per_ms);
        _ = d.server.settle(true);
        d.server.shown(d.now);
    }
}

test "around a pop-up the rest steps back, and comes again" {
    var r: Scene = undefined;
    try r.init(120);
    defer r.deinit();
    const d = &r.d;
    const card = d.server.screen.card.?;
    d.dress();
    d.server.scene.with_wall = false;
    d.server.changed();
    d.rest();
    const before = try r.screen();
    defer testing.allocator.free(before);
    var bar: Plate = try .show(&r.a, d, r.shell, .{ .size = .{ 0, 20 }, .on = A.left | A.right | A.bottom, .zone = 20 });
    var q: Plate = try .ask(&r.a, r.shell, .{ .size = .{ 60, 60 }, .on = A.left | A.top, .margin = .{ 60, 0, 0, 200 }, .color = 0xff00ff00 });
    const g: Pane = try .init(&r.a, q.surface);
    try g.shape(&r.a, .of(0, 0, 60, 60), 8);
    try g.glass(&r.a, 8, 1, 1, 0);
    try F.set_haze(&r.a.conn, g.id, fixed(12), fixed(60), 0x80000010);
    try q.draw(&r.a, d);
    wait(d, 40);
    const half = d.at(150, 100);
    d.rest();
    wait(d, 400);
    const full = d.at(150, 100);
    try testing.expect(half != full and full != before[100 * wide + 150]);
    // Far away nothing changed, and the panel lies over it.
    for ([_][2]usize{ .{ 5, 5 }, .{ 20, 250 }, .{ 470, 290 } }) |at| try testing.expectEqual(before[at[1] * wide + at[0]], d.at(at[0], at[1]));
    try testing.expectEqual(@as(u32, 0xff0000ff), d.at(210, 320));
    try testing.expectEqual(@as(u32, 0xff00ff00), d.at(230, 90));
    // Only the two results are kept.
    try testing.expectEqual(@as(usize, 2), card.shots);
    d.now += 2 * std.time.ns_per_s;
    wait(d, 20);
    try testing.expectEqual(@as(usize, 0), card.kit.pots.items.len);
    try d.checkRedraw();
    d.server.changed();
    d.turn();
    try testing.expect(d.server.screen.painter.damage.empty());
    // Something below changes. More than once: the first picture after a check is drawn whole.
    for ([_]u32{ 0, 0x00ff00ff, 0x00ffffff }) |color| {
        r.k.paper.fill(.of(0, 0, 130, 120), color);
        try t.present(&r.k.app, r.k.win.surface, &r.k.paper);
        try r.k.app.sync(d);
    }
    try testing.expect(d.at(150, 100) != full);
    try d.checkRedraw();
    try q.close(&r.a, d);
    wait(d, 40);
    try testing.expect(card.shots > 0);
    wait(d, 600);
    try testing.expectEqual(@as(usize, 0), card.shots);
    try testing.expectEqual(@as(u32, 0xffffffff), d.at(150, 100));
    try bar.close(&r.a, d);
    try d.checkRedraw();
}

test "without a card there is no glass, and the app is told" {
    var d: Desk = try .init(testing.allocator, 100, 80, 120);
    defer d.deinit();
    var a: App = try .init(&d);
    defer a.deinit();
    const w: Win = try .init(&a, &d);
    var paper: Paper = try .init(&a, 100, 80, t.argb, 0x40000040);
    defer paper.deinit();
    const g: Pane = try .init(&a, w.surface);
    try g.shape(&a, .of(0, 0, 100, 80), 0);
    try g.glass(&a, 20, 1, 1, 1);
    try F.set_haze(&a.conn, g.id, fixed(12), fixed(60), 0x80000010);
    try w.show(&a, &d, &paper);
    try testing.expectEqual(@as(?bool, false), a.can_frost);
    try testing.expectEqual(@as(u32, 0xff0c0c4c), d.at(50, 40));
    try testing.expect(!a.broken);
    const card = try Shop.card();
    var e: Desk = try .initWith(testing.allocator, 100, 80, 120, card);
    defer e.deinit();
    var b: App = try .init(&e);
    defer b.deinit();
    _ = try b.bind(more.ryo_frost_manager_v1, 1);
    try b.sync(&e);
    try testing.expectEqual(@as(?bool, true), b.can_frost);
}

test "glass with numbers that make no sense ends its app" {
    const Case = struct { []const u8, *const fn (*App, Pane, u32) anyerror!void };
    var d: Desk = try .init(testing.allocator, 100, 80, 120);
    defer d.deinit();
    for ([_]Case{
        .{ "makes no sense", struct {
            fn f(a: *App, g: Pane, _: u32) !void {
                try g.shape(a, .of(0, 0, 10, 10), -1);
            }
        }.f },
        .{ "makes no sense", struct {
            fn f(a: *App, g: Pane, _: u32) !void {
                try F.set_shape(&a.conn, g.id, 0, 0, -5, 5, fixed(1), fixed(2));
            }
        }.f },
        .{ "makes no sense", struct {
            fn f(a: *App, g: Pane, _: u32) !void {
                try F.set_shape(&a.conn, g.id, 0, 0, 5, 5, fixed(1), fixed(0));
            }
        }.f },
        .{ "makes no sense", struct {
            fn f(a: *App, g: Pane, _: u32) !void {
                try g.glass(a, 5, 1, 1, 7);
            }
        }.f },
        .{ "makes no sense", struct {
            fn f(a: *App, g: Pane, _: u32) !void {
                try F.set_bounds(&a.conn, g.id, fixed(0.6), fixed(0.5));
            }
        }.f },
        .{ "has glass already", struct {
            fn f(a: *App, _: Pane, s: u32) !void {
                _ = try Pane.init(a, s);
            }
        }.f },
    }) |case| {
        var a: App = try .init(&d);
        defer a.deinit();
        const s = try p.wl_compositor.create_surface(&a.conn, a.compositor);
        const g: Pane = try .init(&a, s);
        t.reason_len = 0;
        try case[1](&a, g, s);
        try a.sync(&d);
        try testing.expect(std.mem.find(u8, t.reason_buf[0..t.reason_len], case[0]) != null);
    }
}
