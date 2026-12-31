//! What the window shows, written down as a list of zui's instead of painted at once: compared with
//! the last one it says what changed, and only that is drawn. Where the files scrolled, their pixels
//! are moved (`zui.draw.Damage.changes`).

const std = @import("std");
const zui = @import("zui");
const App = @import("app.zig").App;
const draw = zui.draw;
const text = zui.text;
const Color = draw.Color;
const Image = draw.canvas.Image;
const Rect = draw.Rect;

/// Where draw.zig's pen writes.
pub const Sheet = struct {
    /// None: nothing is drawn, only measured.
    list: ?*draw.List,
    scale: draw.Scale,
    /// There was no memory for all of it: the list lacks something.
    short: bool = false,

    fn done(s: *Sheet, r: error{OutOfMemory}!void) void {
        r catch {
            s.short = true;
        };
    }
    /// What comes now, until the next one, is one thing: it is drawn again when any of it changed.
    /// `key` tells it from the others, in this picture and the next.
    pub fn part(s: *Sheet, key: anytype) void {
        // A name written as `.side`.
        if (@TypeOf(key) == @TypeOf(.enum_literal)) return s.part(@as([]const u8, @tagName(key)));
        const l = s.list orelse return;
        var h: std.hash.Wyhash = .init(0);
        std.hash.autoHashStrat(&h, key, .Deep);
        s.done(l.element(h.final()));
    }
    pub fn box(s: *Sheet, r: Rect, style: draw.BoxStyle) void {
        if (s.list) |l| s.done(l.box(r, style, null));
    }
    /// One that lies over the rest, on its shadow.
    pub fn card(s: *Sheet, r: Rect, style: draw.BoxStyle, shadow: draw.Shadow) void {
        if (s.list) |l| s.done(l.box(r, .{ .radius = style.radius, .exponent = style.exponent }, shadow));
        s.box(r, style);
    }
    /// Whole pixels in one colour.
    pub fn pixels(s: *Sheet, d: draw.DeviceRect, color: Color) void {
        if (d.isEmpty()) return;
        const k = s.scale.factor();
        s.box(.{ .x = @as(f32, @floatFromInt(d.x0)) / k, .y = @as(f32, @floatFromInt(d.y0)) / k, .w = @as(f32, @floatFromInt(d.x1 - d.x0)) / k, .h = @as(f32, @floatFromInt(d.y1 - d.y0)) / k }, .{ .fill = color });
    }
    /// The picture must stay until the next sheet is written.
    pub fn image(s: *Sheet, r: Rect, radius: f32, exponent: f32, i: Image, opacity: f32) void {
        if (s.list) |l| s.done(l.image(.{ .rect = r, .radius = radius, .exponent = exponent, .image = i, .opacity = opacity }));
    }
    pub fn path(s: *Sheet, r: Rect, view: [2]f32, contours: []const []const [2]f32, style: draw.canvas.PathStyle) void {
        if (s.list) |l| s.done(l.path(r, view, contours, style));
    }
    pub fn write(s: *Sheet, fonts: *const text.Fonts, style: text.Style, x: f32, top: f32, color: Color, words: []const u8, room: ?f32) f32 {
        if (s.list) |l| return text.addText(l, fonts, style, x, top, color, words, room) catch {
            s.short = true;
            return 0;
        };
        const most = room orelse return text.measure(fonts, style, words);
        const shown = text.fit(fonts, style, words, most);
        return if (shown.cut and !shown.dots) 0 else shown.total;
    }
    /// Until `unclip`, only what is inside `r` shows.
    pub fn clip(s: *Sheet, r: Rect) void {
        if (s.list) |l| s.done(l.pushClip(r));
    }
    pub fn unclip(s: *Sheet) void {
        if (s.list) |l| s.done(l.popClip());
    }
};

/// The window's sheet, and what it takes to see what is new on it.
pub const Scene = struct {
    list: draw.List,
    damage: draw.Damage,

    pub fn init(gpa: std.mem.Allocator) Scene {
        return .{ .list = .init(gpa), .damage = .init(gpa) };
    }
    pub fn deinit(s: *Scene) void {
        s.list.deinit();
        s.damage.deinit();
    }

    /// Whether it was written for a window like this.
    pub fn fits(s: *const Scene, scale: draw.Scale, size: [2]usize) bool {
        const d = &s.damage;
        return d.have_prev and !d.everything and d.scale.per120 == scale.per120 and d.width == size[0] and d.height == size[1];
    }

    /// Writes down what `app` shows now, for a window of `size` device pixels: what that changed. After
    /// a failure the next one says that everything did.
    pub fn next(s: *Scene, app: *App, scale: draw.Scale, size: [2]usize, now: u64) error{OutOfMemory}!draw.Change {
        errdefer s.damage.invalidate();
        try app.record(&s.list, scale, now);
        return s.damage.changes(&s.list, scale, size[0], size[1]);
    }

    /// Draws `parts` of it. Only while what it was written from is still there: right after `next`,
    /// or as long as nothing new came for the app.
    pub fn paint(s: *const Scene, app: *App, canvas: *draw.Canvas, parts: []const draw.DeviceRect) void {
        draw.replay(canvas, &s.list, parts, .{ .text = app.renderer.textRenderer() });
    }
};
