//! A window and its page. Firefox draws the page inside its window as a part that commits on its
//! own, and when the window changes its size it does so in steps: first the frame is new, then the
//! old page is stretched into it, and only then the page is drawn for the new size. Each step would
//! be seen as a jump, or as a black strip.
//!
//! So a commit that changes the size of such a window waits here until the page fits it. Both count
//! together, in one picture. An app that never draws a fitting page is waited for only so long.

const std = @import("std");
const zui = @import("zui");
const sys = zui.os.sys;
const objects = @import("objects.zig");
const surface_mod = @import("surface.zig");
const Surface = surface_mod.Surface;
const Changes = surface_mod.Changes;
const Window = @import("window.zig").Window;

pub const Pair = struct {
    page: *Surface,
    /// The size the page must get, in units.
    want: [2]i32,
    /// The window itself said that this is its size. Until then the page was first, and it is only
    /// expected to follow.
    framed: bool = false,
    /// In milliseconds, on the clock of `Server.time`.
    until: u32,
    /// What the window committed, and the page.
    frame: Changes = .{},
    inside: Changes = .{},
    /// The page committed something since.
    spoke: bool = false,

    /// An app gets so long, in milliseconds.
    pub const patience = 150;

    pub const Wait = union(enum) { go, fd: sys.fd_t, millis: u32 };

    /// The pair for a commit that changes the size of a window or of its page, or null: it needs none.
    pub fn of(s: *Surface, ch: *const Changes) ?Pair {
        if (s.window) |w| {
            const frame = (ch.window orelse return null).frame orelse return null;
            const want = [2]i32{ frame.width(), frame.height() };
            return .begin(pageOf(w, want) orelse return null, want);
        }
        const w = ((s.part orelse return null).parent orelse return null).window orelse return null;
        if (w.leads == s) return ofLeader(s, ch);
        // Firefox makes its page larger before it says so of the window. Only when it was asked to.
        if (w.agreed.serial == w.goal.serial or s.waiting.items.len > 0) return null;
        const want = after(s, ch) orelse return null;
        if (pageOf(w, want) != s) return null;
        return .begin(s, want);
    }

    /// The same for a page that leads its window: it is only never seen stretched.
    fn ofLeader(s: *Surface, ch: *const Changes) ?Pair {
        const want = after(s, ch) orelse return null;
        if (s.waiting.items.len > 0 or std.meta.eql(s.size(), want)) return null;
        var pair: Pair = .begin(s, want);
        pair.framed = true;
        return pair;
    }

    fn begin(page: *Surface, want: [2]i32) Pair {
        return .{ .page = page, .want = want, .until = page.client.server.time +% patience };
    }

    /// The window committed, and maybe named its size.
    pub fn frameCame(pair: *Pair, ch: *const Changes) void {
        const frame = (ch.window orelse return).frame orelse return;
        pair.framed = true;
        pair.want = .{ frame.width(), frame.height() };
    }

    /// The page committed, and `inside` has it. As long as it is first, or leads, it says what the size will be.
    pub fn pageCame(pair: *Pair, w: *const Window) void {
        pair.spoke = true;
        if (!pair.framed or w.leads == pair.page) pair.want = after(pair.page, &pair.inside) orelse return;
    }

    /// The part that fills this window as a page does, if the window is about to get the size `want`.
    fn pageOf(w: *const Window, want: [2]i32) ?*Surface {
        const in = w.inner();
        return if (std.meta.eql([2]i32{ in.width(), in.height() }, want)) null else pageIn(w);
    }

    /// The part that fills this window as a page does.
    pub fn pageIn(w: *const Window) ?*Surface {
        const s = w.surface;
        if (w.kind != .window or !w.shown or s.waiting.items.len > 0 or s.picture == null) return null;
        const in = w.inner();
        const now = [2]i32{ in.width(), in.height() };
        for (s.order.items) |child| if (child) |page| {
            if (!page.part.?.sync and std.meta.eql(page.size(), now)) return page;
        };
        return null;
    }

    /// The page may have been in step with its window until now: what it committed then came with the
    /// window's commit. It goes to the rest of the page's, so that everything counts in its order.
    pub fn takePage(pair: *Pair, w: *const Window, ch: *Changes) std.mem.Allocator.Error!void {
        const c = pair.page.client;
        var i: usize = 0;
        while (i < ch.parts.items.len) {
            if (!ch.parts.items[i].part.within(pair.page)) {
                i += 1;
                continue;
            }
            var one = ch.parts.orderedRemove(i);
            pair.spoke = true;
            errdefer one.changes.deinit(c);
            if (one.part != pair.page) {
                try pair.inside.parts.append(c.gpa(), one);
                continue;
            }
            try pair.inside.merge(c, &one.changes);
            pair.pageCame(w);
        }
    }

    /// What it still waits for.
    pub fn waitsFor(pair: *Pair, time: u32) Wait {
        const left = pair.until -% time;
        if (left == 0 or left > 1 << 31) return .go;
        // An older picture of the page isn't finished: it waits in its own line.
        // (That it still fits is asked again: with a slow card it may have drawn another size meanwhile.)
        if (!pair.framed or pair.page.waiting.items.len > 0 or !fits(pair.page, &pair.inside, pair.want)) return .{ .millis = left };
        for ([_]*Changes{ &pair.inside, &pair.frame }) |ch| if (ch.waitsFor()) |fd| return .{ .fd = fd };
        return .go;
    }

    /// The page has the right size.
    pub fn fitted(pair: *const Pair) bool {
        return pair.framed and pair.page.waiting.items.len == 0 and fits(pair.page, &pair.inside, pair.want);
    }

    /// The page's size in units once these changes count.
    fn after(page: *const Surface, ch: *const Changes) ?[2]i32 {
        const view: surface_mod.View = .{ .source = ch.source orelse page.view.source, .size = ch.size orelse page.view.size };
        const pixels: [2]u32 = switch (ch.picture) {
            .taken => |pic| .{ pic.width, pic.height },
            .buffer => |b| .{ b.width, b.height },
            .keep => if (page.picture) |pic| .{ pic.width, pic.height } else return null,
            .none => return null,
        };
        return surface_mod.sizeOf(pixels, ch.scale orelse page.scale, ch.transform orelse page.transform, view);
    }

    fn pictureOf(page: *const Surface, ch: *const Changes) ?*const objects.Picture {
        return switch (ch.picture) {
            .taken => |*it| it,
            .keep => if (page.picture) |*it| it else null,
            else => null,
        };
    }

    /// Whether the page gets another size with these changes.
    pub fn grows(pair: *const Pair, ch: *const Changes) bool {
        return ch.size != null and !std.meta.eql(ch.size.?, @as(@TypeOf(ch.size.?), .{ pair.want[0], pair.want[1] }));
    }

    /// Whether the page, with these changes, is this large, and was drawn for that and not stretched.
    fn fits(page: *const Surface, ch: *const Changes, want: [2]i32) bool {
        const pic = pictureOf(page, ch) orelse return false;
        if (!std.meta.eql(after(page, ch), want)) return false;
        const scale = ch.scale orelse page.scale;
        const transform = ch.transform orelse page.transform;
        const turned = transform & 1 == 1;
        const pixels = [2]f64{ @floatFromInt(if (turned) pic.height else pic.width), @floatFromInt(if (turned) pic.width else pic.height) };
        const of_screen = @as(f64, @floatFromInt(page.client.server.screen.scale)) / 120;
        for ([_]f64{ @floatFromInt(scale), of_screen, @ceil(of_screen) }) |per| {
            for (pixels, want) |have, units| {
                if (@abs(have - @as(f64, @floatFromInt(units)) * per) > 1.5) break;
            } else return true;
        }
        return false;
    }
};
