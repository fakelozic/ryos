//! The file manager without a window, for tests and pictures.

const std = @import("std");
const zui = @import("zui");
const app_mod = @import("app.zig");
const draw_mod = @import("draw.zig");
const jobs = @import("jobs.zig");
const list = @import("list.zig");
const extras = @import("extras.zig");
const fs = @import("shared").fs;
const places = @import("places.zig");
const trash_mod = @import("shared").trash;
const Types = @import("types.zig").Types;
const Icons = @import("icons.zig").Icons;

const Scene = @import("scene.zig").Scene;
const draw = zui.draw;
const input = zui.input;
const text = zui.text;

/// The window's pixels, drawn as the window draws them: only what is new, and what scrolled is moved.
pub const Screen = struct {
    gpa: std.mem.Allocator,
    scene: Scene,
    px: []u32 = &.{},
    size: [2]usize = .{ 0, 0 },

    pub fn init(gpa: std.mem.Allocator) Screen {
        return .{ .gpa = gpa, .scene = .init(gpa) };
    }
    pub fn deinit(s: *Screen) void {
        s.scene.deinit();
        s.gpa.free(s.px);
    }
    /// Shows what the app shows now; returns how many pixels were drawn for it.
    pub fn show(s: *Screen, app: *app_mod.App, scale: draw.Scale) !u64 {
        const size = scale.bufferSize(@trunc(app.size[0]), @trunc(app.size[1]));
        if (s.px.len != size[0] * size[1]) s.px = try s.gpa.realloc(s.px, size[0] * size[1]);
        s.size = .{ size[0], size[1] };
        const change = try s.scene.next(app, scale, s.size, app.now);
        if (change.todo.move) |m| draw.movePixels(s.px, size[0], m);
        var canvas: draw.Canvas = .init(s.px, size[0], size[1], .argb8888, scale);
        s.scene.paint(app, &canvas, change.todo.redraw.items());
        app.wasSeen(app.now);
        return change.todo.redraw.area();
    }
    /// It shows the same, in every pixel, as a window drawn afresh.
    pub fn check(s: *const Screen, app: *app_mod.App, scale: draw.Scale) !void {
        const other = try s.gpa.alloc(u32, s.px.len);
        defer s.gpa.free(other);
        @memset(other, 0);
        var canvas: draw.Canvas = .init(other, s.size[0], s.size[1], .argb8888, scale);
        s.scene.paint(app, &canvas, &.{canvas.whole()});
        if (std.mem.findDiff(u32, other, s.px)) |i| {
            std.debug.print("pixel {d}, {d} of {d} x {d}: {x}, not {x}\n", .{ i % s.size[0], i / s.size[0], s.size[0], s.size[1], s.px[i], other[i] });
            return error.OldPixels;
        }
    }
};

pub const Bench = struct {
    gpa: std.mem.Allocator,
    io: std.Io.Threaded,
    fonts: text.Fonts,
    cache: text.GlyphCache,
    renderer: text.Renderer,
    types: Types,
    icons: Icons,
    trash: trash_mod.Trash,
    trash_home: [:0]u8,
    worker: jobs.Worker,
    /// What the app hears of pictures, counts and stars.
    fake: extras.Fake,
    arena: std.heap.ArenaAllocator,
    app: app_mod.App,

    pub fn init(b: *Bench, gpa: std.mem.Allocator, path: []const u8, icons: []const []const u8, home: []const u8) !void {
        b.gpa = gpa;
        b.io = .init_single_threaded;
        b.fonts = .{};
        // zui's Inter: the same on every machine, whatever its desktop's fonts. The last stands in
        // for a monospace one.
        for ([_]f32{ 430, 450, 490, 560, 430 }) |w| _ = try b.fonts.addVariable(zui.ui.fonts.inter_variable, &.{.wght(w)});
        b.cache = try .init(gpa, .{});
        b.renderer = .{ .fonts = &b.fonts, .cache = &b.cache };
        b.types = .load(gpa, &.{"/usr/share"});
        b.icons = .init(gpa, .{ .dirs = icons }, "Papirus-Dark", null);
        b.trash_home = try fs.joinPath(gpa, home, ".local/share/Trash");
        b.trash = .{ .gpa = gpa, .home = b.trash_home, .alone = true };
        b.worker = .{ .gpa = gpa, .trash = &b.trash, .wake = try zui.os.sys.eventFd(), .io = b.io.io() };
        b.fake = .{};
        b.arena = .init(gpa);
        b.app = .{ .gpa = gpa, .fonts = &b.fonts, .renderer = &b.renderer, .icons = &b.icons, .scaled = .{ .gpa = gpa }, .types = &b.types, .trash = &b.trash, .worker = &b.worker, .extras = .{ .gpa = gpa, .fake = &b.fake }, .home = home, .now = 1 };
        b.app.seek_fd = try zui.os.sys.eventFd();
        try b.app.addTab();
        b.app.places = try places.all(b.arena.allocator(), home, home, &.{}, &.{}, &.{}, .empty);
        b.app.go(path, .new);
    }
    pub fn deinit(b: *Bench) void {
        b.worker.deinit();
        const seek_fd = b.app.seek_fd;
        b.app.deinit();
        fs.close(seek_fd);
        fs.close(b.worker.wake);
        b.fake.deinit(b.gpa);
        b.arena.deinit();
        b.icons.deinit();
        b.types.deinit();
        b.cache.deinit();
        b.gpa.free(b.trash_home);
    }

    pub fn press(b: *Bench, code: u32, x: f32, y: f32) void {
        _ = b.click(code, x, y);
    }
    pub fn click(b: *Bench, code: u32, x: f32, y: f32) app_mod.Want {
        const w = b.button(code, true, x, y);
        _ = b.button(code, false, x, y);
        return w;
    }
    /// Presses a mouse button at a place, or lets it go there.
    pub fn button(b: *Bench, code: u32, down: bool, x: f32, y: f32) app_mod.Want {
        var f: input.Frame = .{ .surface = 1, .x = x, .y = y, .moved = true, .button_count = 1 };
        f.buttons_buf[0] = .{ .code = code, .pressed = down, .serial = 1 };
        return b.app.mouse(&f, b.app.now);
    }
    /// No button lies on another or outside the window.
    pub fn apart(b: *const Bench) !void {
        const l = b.app.layout();
        var all: draw_mod.Buttons = .{};
        draw_mod.buttons(&b.app, &l, &all);
        const window: zui.draw.Rect = .{ .w = b.app.size[0], .h = b.app.size[1] };
        for (all.all(), 0..) |x, i| {
            const r = shown(x);
            if (r.w <= 0 or r.h <= 0) continue;
            const ok = r.x >= 0 and r.y >= 0 and r.right() <= window.w + 0.01 and r.bottom() <= window.h + 0.01;
            for (all.all()[i + 1 ..]) |y| {
                const o = shown(y);
                if (@min(r.right(), o.right()) - @max(r.x, o.x) <= 0.01 or @min(r.bottom(), o.bottom()) - @max(r.y, o.y) <= 0.01) continue;
                std.debug.print("at {any}: {t} {any} lies on {t} {any}\n", .{ b.app.size, x.act, r, y.act, o });
                return error.TestUnexpectedResult;
            }
            if (!ok) std.debug.print("at {any}: {t} {any} is outside\n", .{ b.app.size, x.act, r });
            try std.testing.expect(ok);
        }
    }
    /// What can be seen of a button.
    fn shown(b: draw_mod.Button) zui.draw.Rect {
        const in = b.in orelse return b.r;
        const x = @max(b.r.x, in.x);
        const y = @max(b.r.y, in.y);
        return .{ .x = x, .y = y, .w = @min(b.r.right(), in.right()) - x, .h = @min(b.r.bottom(), in.bottom()) - y };
    }
    /// The middle of item `row` as it is shown.
    pub fn row(b: *const Bench, n: usize) [2]f32 {
        const r = b.app.layout().item(n).offset(0, -b.app.top());
        return .{ r.x + r.w / 2, r.y + r.h / 2 };
    }
    /// Clicks item `n`.
    pub fn clickRow(b: *Bench, code: u32, n: usize) app_mod.Want {
        const p = b.row(n);
        return b.click(code, p[0], p[1]);
    }
    /// Clicks the button that does `act`.
    pub fn clickOn(b: *Bench, act: app_mod.Act) app_mod.Want {
        const r = draw_mod.find(&b.app, act) orelse std.debug.panic("no button for {any}", .{act});
        return b.click(0x110, r.x + r.w / 2, r.y + r.h / 2);
    }
    pub fn move(b: *Bench, x: f32, y: f32) void {
        _ = b.app.mouse(&.{ .surface = 1, .x = x, .y = y, .moved = true }, b.app.now);
    }
    pub fn write(b: *Bench, s: []const u8) void {
        for (s) |c| {
            var e: input.KeyEvent = .{ .key = .a, .state = .pressed, .text_len = 1 };
            e.text_buf[0] = c;
            _ = b.app.key(&e, b.app.now);
        }
    }
    pub fn key(b: *Bench, k: input.Key, ctrl: bool) void {
        _ = b.app.key(&.{ .key = k, .state = .pressed, .mods = .{ .ctrl = ctrl } }, b.app.now);
    }
    /// Waits until the thread has done everything.
    pub fn settle(b: *Bench) void {
        for (0..20_000) |_| {
            if (!b.worker.busy()) break;
            zui.os.sys.sleepNs(std.time.ns_per_ms / 4);
        }
        b.app.finished();
    }
};
