//! What the pages beside "Activity" share: their name at the top, and the rest under it, scrolled.
//! A page fills a `Body` from the top down with the helpers of `flow.zig`.

const std = @import("std");
const zui = @import("zui");
const app_mod = @import("app.zig");
const look = @import("look.zig");
const flow = @import("flow.zig");
const view_mod = @import("view.zig");

const Ui = zui.Ui;
const Rect = zui.draw.Rect;
const App = app_mod.App;
const Pal = look.Pal;

/// How far a page is scrolled, how far it can be, and where that part of it is.
pub const Scroll = struct {
    at: f32 = 0,
    most: f32 = 0,
    body: Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 },
};

pub const Body = struct {
    ui: *Ui,
    app: *App,
    pal: *const Pal,
    x: f32,
    right: f32,
    y: f32,
    clip: Rect,
    n: u64 = 0,
    comptime called: []const u8 = "page",

    pub const shows = flow.shows;
    pub const element = flow.element;
    pub const touch = flow.touch;
    pub const plate = flow.plate;
    pub const key = flow.key;
    pub const specs = flow.specs;
    pub const title = flow.title;
    pub const say = flow.say;
    pub const rule = flow.rule;
    pub const line = flow.line;
    pub const place = flow.place;
    pub const path = flow.path;
    pub const tail = flow.tail;
    pub const stripe = flow.stripe;

    /// Begins the part that scrolls, from `top` to `bottom` of the window. `end` closes it. What is
    /// above it has to be pressed first or lie outside: `touch` stops at the edge.
    pub fn begin(ui: *Ui, app: *App, pal: *const Pal, W: f32, top: f32, bottom: f32) Body {
        const s = app.scrolled();
        const edge = view_mod.edgeOf(W);
        s.body = .{ .x = 0, .y = top, .w = W, .h = @max(0, bottom - top) };
        s.at = look.onPixel(ui.info.scale, std.math.clamp(s.at, 0, s.most));
        ui.list.pushClip(s.body) catch |e| ui.fail(e);
        return .{ .ui = ui, .app = app, .pal = pal, .x = edge, .right = W - edge, .y = top - s.at, .clip = s.body };
    }

    /// The part above that, which stays.
    pub fn still(ui: *Ui, app: *App, pal: *const Pal, W: f32, top: f32, bottom: f32) Body {
        const edge = view_mod.edgeOf(W);
        return .{ .ui = ui, .app = app, .pal = pal, .x = edge, .right = W - edge, .y = top, .clip = .{ .x = 0, .y = top, .w = W, .h = @max(0, bottom - top) } };
    }

    pub fn end(b: *Body) void {
        b.ui.list.popClip() catch |e| b.ui.fail(e);
        const s = b.app.scrolled();
        const tall = b.y + s.at - b.clip.y + 22;
        const most = @max(0, tall - b.clip.h);
        if (most != s.most) {
            s.most = most;
            if (s.at > most) b.ui.refresh();
        }
        flow.bar(b.ui, b.pal, "page bar", b.clip, tall, &s.at, s.most);
    }

    /// The page's name, and small words under it.
    pub fn heading(b: *Body, name: []const u8, words: []const u8) void {
        if (b.shows(100)) {
            b.element();
            _ = look.put(b.ui, .{ .face = look.Face.display.id(), .size = 32, .spacing = -1.3 }, name, b.x, b.y + 45, .left, null, b.pal.ink);
            _ = look.put(b.ui, look.style(.text, 13), words, b.x, b.y + 79.5, .left, b.right - b.x, b.pal.sub);
        }
        b.y += 100;
    }
};
