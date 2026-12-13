//! tally: a small calculator. Type or click; the answer is there as you go.

const std = @import("std");
const zui = @import("zui");
const app_mod = @import("app.zig");
const clip_mod = @import("clip.zig");
const eval = @import("eval.zig");
const look = @import("look.zig");
const chrome = @import("chrome.zig");
const desktop_fonts = @import("desktop_fonts.zig");

const text = zui.text;
const surface = zui.surface;
const input = zui.input;
const sys = zui.os.sys;

/// See zui's examples/hello: less resident thread-local memory.
pub const std_options: std.Options = .{ .signal_stack_size = 1 << 17 };

const zoom = app_mod.zoom;

fn zoomed(comptime v: comptime_int) u32 {
    return @intFromFloat(@round(@as(f32, v) * zoom));
}

const Main = struct {
    app: app_mod.App,
    display: *surface.Display,
    seat: *input.Seat,
    clip: clip_mod.Clip,
    window: surface.Toplevel = undefined,
    closing: bool = false,
    look: look.Watch,
    /// Its place in the loop.
    looked: ?usize = null,
    /// The window edge under the pointer (`xdg_toplevel.ResizeEdge`), or 0.
    edge: u32 = 0,
    /// What the blur behind the window was last cut to.
    shown: chrome.Shown = .{},

    pub fn handle(m: *Main, msg: zui.wl.Message) !void {
        _ = try m.display.handle(msg);
        if (try m.window.handle(msg)) |event| switch (event) {
            .close => m.closing = true,
            else => {},
        };
        if (try m.clip.handle(msg)) |_| {}
        if (try m.seat.handle(msg)) |event| try m.take(event);
    }

    fn take(m: *Main, event: input.Event) !void {
        const now = sys.monoNs();
        switch (event) {
            .key => |*e| try m.want(m.app.key(e, now)),
            .pointer => |*f| {
                if (f.left != 0) m.edge = 0;
                if (f.surface != 0) m.edge = chrome.edgeAt(&m.window, f.x, f.y);
                if (m.edge != 0 and f.pressed(input.pointer.button.left)) {
                    return m.window.resize(m.seat.id, m.seat.lastSerial(), m.edge);
                }
                var g = f.*;
                g.x /= zoom;
                g.y /= zoom;
                try m.want(m.app.mouse(&g, now));
                _ = try m.seat.setCursor(chrome.cursor(m.edge) orelse m.app.shape());
            },
            else => {},
        }
    }

    fn want(m: *Main, w: app_mod.Want) !void {
        switch (w) {
            .nothing => {},
            .close => m.closing = true,
            .drag => try m.window.move(m.seat.id, m.seat.lastSerial()),
            .copy => {
                var buf: [eval.longest]u8 = undefined;
                const s = m.app.copyText(&buf) orelse return;
                m.clip.copy(.{ null, null, s }, m.seat.lastSerial()) catch {};
            },
            .paste => {
                const s = (m.clip.read(.clipboard, .text, 1 << 16) catch null) orelse return;
                defer m.app.gpa.free(s);
                m.app.put(std.mem.trim(u8, s, " \t\r\n"));
            },
        }
    }

    pub fn update(m: *Main, loop: *surface.Loop) !void {
        if (m.closing) return loop.stop();
        const at = sys.monoNs();
        if (m.looked) |i| if (loop.ready(i) != 0) {
            m.look.again();
            m.app.dirty = true;
        };
        _ = m.window.surface.check(at);
        while (m.seat.repeat(at)) |event| try m.take(event);
        if (try chrome.blur(&m.window, &m.shown)) m.app.dirty = true;
        const size = m.window.size();
        const now_size = [2]f32{ @as(f32, @floatFromInt(size[0])) / zoom, @as(f32, @floatFromInt(size[1])) / zoom };
        if (!std.meta.eql(now_size, m.app.size)) {
            m.app.size = now_size;
            m.app.dirty = true;
        }
        const s = &m.window.surface;
        if (m.app.copied != 0) {
            if (at >= m.app.copied) {
                m.app.copied = 0;
                m.app.dirty = true;
            } else loop.wakeAt(m.app.copied);
        }
        if (m.app.dirty or m.app.moving(at)) s.damageAll();
        m.app.dirty = false;
        if (m.window.wantsFrame()) if (try m.window.begin()) |frame| {
            var canvas = frame.canvas();
            canvas.scale = .{ .per120 = @intFromFloat(@round(@as(f32, @floatFromInt(frame.scale.per120)) * zoom)) };
            m.app.paint(&canvas, at);
            // It painted every pixel, so every corner is cut, not only the damaged ones.
            chrome.finish(&m.window, frame.pixels, frame.width, frame.height, frame.scale, &.{zui.draw.DeviceRect.whole(frame.width, frame.height)});
            try m.window.present(&frame);
            // What moved gets one more frame, to land exactly where it is going.
            if (m.app.moving(at)) s.damageAll();
        };
        loop.wakeAt(m.seat.deadline());
        loop.wakeAt(s.deadline());
    }
};

pub fn main(init: std.process.Init.Minimal) !void {
    const gpa = std.heap.c_allocator;
    var fonts: text.Fonts = .{};
    try desktop_fonts.load(&fonts, .of(init.environ), &.{ .sans, .mono });
    var cache: text.GlyphCache = try .init(gpa, .{});
    var renderer: text.Renderer = .{ .fonts = &fonts, .cache = &cache };

    var display: surface.Display = undefined;
    try display.init(.of(init.environ));
    defer display.deinit();
    var seat: input.Seat = undefined;
    try seat.init(&display.conn, &display.globals, .{});
    defer seat.deinit();

    var m: Main = .{
        .app = .{ .gpa = gpa, .fonts = &fonts, .renderer = &renderer },
        .display = &display,
        .seat = &seat,
        .clip = try .init(gpa, &display.conn, &display.globals, seat.id),
        .look = .init(.of(init.environ)),
    };
    defer m.clip.deinit();
    defer m.app.deinit();

    // tally "340 + 15%" opens with that already in it.
    var args = init.args.iterate();
    _ = args.skip();
    while (args.next()) |a| {
        if (m.app.entry.items.len > 0) m.app.put(" ");
        m.app.put(a);
    }

    try m.window.init(&display, .{
        .title = "Calculator",
        .app_id = "tally",
        .size = .{ zoomed(app_mod.width), zoomed(app_mod.height) },
        .min_size = .{ zoomed(app_mod.width), zoomed(app_mod.min_height) },
        .decorations = chrome.decorations,
        .surface = .{ .format = .argb8888 },
    });
    defer m.window.deinit();
    var loop: surface.Loop = .init(&display.conn);
    if (m.look.fd >= 0) m.looked = try loop.add(m.look.fd, std.os.linux.POLL.IN);
    try loop.run(&m);
}

test {
    _ = chrome;
    _ = desktop_fonts;
    _ = app_mod;
    _ = clip_mod;
    _ = eval;
    _ = look;
    _ = @import("dots.zig");
}
