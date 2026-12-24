//! Holding the mouse for a game (`zwp_pointer_constraints_v1`).
//!
//! A game that turns the view with the mouse asks for it to stay in place (a lock): the cursor
//! stands still, and only how far the hand moved is told. Others only want it to stay inside their
//! window (a confinement). A hold is in force while the mouse is on the surface, in the part the
//! app named, and the window is the one in use; whatever ends that gives the mouse back.

const std = @import("std");
const more = @import("more");
const Allocator = std.mem.Allocator;
const Surface = @import("surface.zig").Surface;
const Region = @import("region.zig").Region;
const Rect = @import("region.zig").Rect;

/// More parts than this are held as one rectangle around them.
const max_parts = 64;

const Locked = more.zwp_locked_pointer_v1;
const Confined = more.zwp_confined_pointer_v1;

pub const Hold = struct {
    /// Null once the surface is gone: nothing happens any more.
    surface: ?*Surface,
    id: u32,
    lock: bool,
    /// It ends for good the first time it stops being in force.
    once: bool,
    over: bool = false,
    active: bool = false,
    /// Where on the surface, in its units. Null: everywhere it takes the mouse.
    region: ?Region = null,
    /// Where the app shows its own cursor: the real one goes there afterwards.
    hint: ?[2]f64 = null,
    // From the next commit on.
    next_region: ??Region = null,
    next_hint: ?[2]f64 = null,

    pub fn create(s: *Surface, id: u32, lock: bool, once: bool, region: ?Region) Allocator.Error!*Hold {
        const h = try s.client.gpa().create(Hold);
        h.* = .{ .surface = s, .id = id, .lock = lock, .once = once, .region = region };
        if (h.region) |*r| r.roughen(max_parts);
        s.hold = h;
        return h;
    }

    /// Its surface must know nothing of it any more.
    pub fn destroy(h: *Hold, gpa: Allocator) void {
        std.debug.assert(h.surface == null or h.surface.?.hold != h);
        if (h.region) |*r| r.deinit(gpa);
        if (h.next_region) |*maybe| if (maybe.*) |*r| r.deinit(gpa);
        gpa.destroy(h);
    }

    /// Takes the region.
    pub fn setRegion(h: *Hold, gpa: Allocator, region: ?Region) void {
        if (h.next_region) |*maybe| if (maybe.*) |*r| r.deinit(gpa);
        h.next_region = region;
        if (h.next_region.?) |*r| r.roughen(max_parts);
    }

    pub fn commit(h: *Hold, gpa: Allocator) void {
        if (h.next_region) |next| {
            if (h.region) |*r| r.deinit(gpa);
            h.region = next;
            h.next_region = null;
        }
        if (h.next_hint) |hint| h.hint = hint;
        h.next_hint = null;
    }

    /// Whether the mouse may be held at (x, y) on the surface.
    pub fn covers(h: *const Hold, x: f64, y: f64) bool {
        const s = h.surface orelse return false;
        if (!s.takesMouse(x, y)) return false;
        const r = h.region orelse return true;
        return r.has(whole(x), whole(y));
    }

    /// The place closest to (x, y) that the mouse may go to.
    pub fn closest(h: *const Hold, x: f64, y: f64) ?[2]f64 {
        if (h.covers(x, y)) return .{ x, y };
        const s = h.surface orelse return null;
        const size = s.size() orelse return null;
        const all: Rect = .of(0, 0, size[0], size[1]);
        const parts = if (h.region) |*r| r.rects() else &[_]Rect{all};
        const allowed = switch (s.input) {
            .everywhere => &[_]Rect{all},
            .region => |*r| r.rects(),
        };
        var best: ?[2]f64 = null;
        var least: f64 = std.math.inf(f64);
        for (parts) |part| for (allowed) |other| {
            const r = part.intersect(other).intersect(all);
            if (r.empty()) continue;
            // The last place that is still inside.
            const edge = 1.0 / 256.0;
            const at = [2]f64{
                std.math.clamp(x, @as(f64, @floatFromInt(r.x0)), @as(f64, @floatFromInt(r.x1)) - edge),
                std.math.clamp(y, @as(f64, @floatFromInt(r.y0)), @as(f64, @floatFromInt(r.y1)) - edge),
            };
            const far = std.math.hypot(at[0] - x, at[1] - y);
            if (far < least) {
                least = far;
                best = at;
            }
        };
        return best;
    }

    /// Puts it in force, or ends that, and tells the app.
    pub fn set(h: *Hold, on: bool) void {
        if (h.active == on) return;
        h.active = on;
        if (!on and h.once) h.over = true;
        const s = h.surface orelse return;
        const conn = &s.client.conn;
        if (h.lock) {
            conn.send(Locked, h.id, if (on) .{ .locked = .{} } else .{ .unlocked = .{} });
        } else conn.send(Confined, h.id, if (on) .{ .confined = .{} } else .{ .unconfined = .{} });
    }
};

fn whole(x: f64) i32 {
    return @intFromFloat(@floor(std.math.clamp(x, -1e9, 1e9)));
}
