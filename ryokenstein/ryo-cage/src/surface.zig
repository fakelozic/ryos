//! A `wl_surface`: something an app shows. An app changes it in steps (a new picture, a new size,
//! which parts changed) and then says "commit"; only then do all the changes count, together.
//!
//! A surface can have parts of its own (subsurfaces) above and below it. A part in step with its
//! parent ("sync") keeps its commits back until the parent commits, so a video and the window
//! around it never move apart.
//!
//! An app's pixels are copied at commit, so it gets its memory back at once and can't change or
//! take away what is on the screen. A picture in the graphics card is borrowed instead, and the card
//! may still be drawing it when the commit comes. Then the commit waits in a line (`waiting`), with
//! all that belongs to it, and the old picture stays: a slow app never holds up the screen.

const std = @import("std");
const zui = @import("zui");
const wl = zui.wl;
const p = wl.protocol;
const sys = zui.os.sys;
const Allocator = std.mem.Allocator;
const objects = @import("objects.zig");
const Buffer = objects.Buffer;
const Picture = objects.Picture;
const region_mod = @import("region.zig");
const Rect = region_mod.Rect;
const Region = region_mod.Region;
const Client = @import("client.zig").Client;
const Frost = @import("frost.zig").Frost;
const Window = @import("window.zig").Window;
const paint = @import("paint.zig");
const Hit = @import("focus.zig").Hit;
const Hold = @import("hold.zig").Hold;
const sync = @import("sync.zig");
const Pair = @import("pair.zig").Pair;
const more = @import("more");
const unitsOfPixels = @import("x11_wm.zig").unitsOf;

/// The most parts one surface may have, and how deep they may nest.
const max_parts = 256;
const max_depth = 16;
/// Damage is kept in at most this many rectangles.
const damage_parts = 16;
/// The most commits that may wait for the card.
const max_waiting = 1024;

/// Which part of the picture is shown, and how large (`wp_viewport`).
pub const View = struct {
    /// x, y, width, height in surface units, or null for all of it.
    source: ?[4]f64 = null,
    /// Null: as large as the source.
    size: ?[2]i32 = null,
};

/// The changes since the last commit. What is null or `.keep` stays as it was.
pub const Changes = struct {
    picture: union(enum) {
        keep,
        /// Hidden from now on.
        none,
        /// In the app's memory, not looked at yet.
        buffer: *Buffer,
        /// Copied or borrowed already.
        taken: Picture,
    } = .keep,
    /// In the picture's pixels, and in surface units.
    damage: Region = .{},
    damage_units: Region = .{},
    scale: ?i32 = null,
    transform: ?u32 = null,
    source: ?@FieldType(View, "source") = null,
    size: ?@FieldType(View, "size") = null,
    /// The glass below it.
    frost: ?Frost = null,
    content: ?Content = null,
    /// How much of it is seen, from 0 to 1 (`wp_alpha_modifier_surface_v1`).
    opacity: ?f32 = null,
    /// Where what lies below is to be seen soft (`ext_background_effect_surface_v1`), in surface units.
    blur: ?Region = null,
    /// `.everywhere` or a region.
    input: ?Input = null,
    /// The box around what the app calls solid, in surface units.
    solid: ?Rect = null,
    callbacks: std.ArrayList(u32) = .empty,
    /// Asked to be told when exactly this picture was shown.
    feedbacks: std.ArrayList(u32) = .empty,
    /// When the app's picture is finished, and where to say that we are done with it.
    acquire: ?sync.Point = null,
    release: ?sync.Point = null,

    // The rest is filled in at the commit.
    /// Readable once the picture is finished. Null: it is.
    unfinished: ?sys.fd_t = null,
    /// The order of its parts, and their new places.
    stack: ?std.ArrayList(?*Surface) = null,
    places: std.ArrayList(Place) = .empty,
    /// What its parts in step committed, to count together with this.
    parts: std.ArrayList(OfPart) = .empty,
    window: ?Window.Commit = null,

    const Place = struct { part: *Surface, at: [2]i32 };
    const OfPart = struct { part: *Surface, changes: Changes };

    pub fn deinit(ch: *Changes, c: *Client) void {
        const gpa = c.gpa();
        ch.dropPicture(gpa);
        ch.damage.deinit(gpa);
        ch.damage_units.deinit(gpa);
        if (ch.input) |*i| i.deinit(gpa);
        if (ch.blur) |*g| g.deinit(gpa);
        for ([_]*?sync.Point{ &ch.acquire, &ch.release }) |point| if (point.*) |it| it.deinit();
        if (ch.stack) |*list| list.deinit(gpa);
        ch.places.deinit(gpa);
        for (ch.parts.items) |*of| of.changes.deinit(c);
        ch.parts.deinit(gpa);
        for (ch.callbacks.items) |id| c.conn.delete(id);
        ch.callbacks.deinit(gpa);
        discard(c, &ch.feedbacks);
        ch.feedbacks.deinit(gpa);
        ch.* = .{};
    }

    fn dropPicture(ch: *Changes, gpa: Allocator) void {
        switch (ch.picture) {
            .keep, .none => {},
            .buffer => |b| b.unref(),
            .taken => |*pic| pic.deinit(gpa),
        }
        ch.picture = .keep;
        if (ch.unfinished) |fd| sys.close(fd);
        ch.unfinished = null;
    }

    /// Adds newer changes on top. `newer` is empty afterwards.
    pub fn merge(ch: *Changes, c: *Client, newer: *Changes) Allocator.Error!void {
        const gpa = c.gpa();
        for (newer.damage.rects()) |r| try ch.damage.add(gpa, r);
        for (newer.damage_units.rects()) |r| try ch.damage_units.add(gpa, r);
        ch.damage.roughen(damage_parts);
        ch.damage_units.roughen(damage_parts);
        try ch.callbacks.appendSlice(gpa, newer.callbacks.items);
        newer.callbacks.clearRetainingCapacity();
        for (newer.places.items) |place| {
            for (ch.places.items) |*old| {
                if (old.part != place.part) continue;
                old.* = place;
                break;
            } else try ch.places.append(gpa, place);
        }
        try ch.parts.appendSlice(gpa, newer.parts.items);
        newer.parts.clearRetainingCapacity();
        discard(c, &ch.feedbacks);
        std.mem.swap(std.ArrayList(u32), &ch.feedbacks, &newer.feedbacks);
        if (newer.picture != .keep) {
            ch.dropPicture(gpa);
            ch.picture = newer.picture;
            ch.unfinished = newer.unfinished;
            newer.picture = .keep;
            newer.unfinished = null;
        }
        // The place of the window in its picture stays until the app names another.
        if (newer.window) |*what| if (what.frame == null) if (ch.window) |old| {
            what.frame = old.frame;
        };
        inline for (.{ "scale", "transform", "source", "size", "frost", "content", "solid", "window" }) |name| if (@field(newer, name)) |v| {
            @field(ch, name) = v;
        };
        inline for (.{ "input", "stack", "blur" }) |name| if (@field(newer, name)) |v| {
            if (@field(ch, name)) |*old| old.deinit(gpa);
            @field(ch, name) = v;
            @field(newer, name) = null;
        };
        newer.deinit(c);
    }

    /// What it still waits for, or null when all pictures are finished.
    pub fn waitsFor(ch: *Changes) ?sys.fd_t {
        if (ch.unfinished) |fd| {
            if (!sync.done(fd)) return fd;
            sys.close(fd);
            ch.unfinished = null;
        }
        for (ch.parts.items) |*of| if (of.changes.waitsFor()) |fd| return fd;
        return null;
    }

    /// `part` and what is in it leave the tree.
    fn forget(ch: *Changes, c: *Client, part: *Surface) void {
        if (ch.stack) |*list| if (std.mem.findScalar(?*Surface, list.items, part)) |i| {
            _ = list.orderedRemove(i);
        };
        var i: usize = 0;
        while (i < ch.places.items.len) if (ch.places.items[i].part == part) {
            _ = ch.places.orderedRemove(i);
        } else {
            i += 1;
        };
        i = 0;
        while (i < ch.parts.items.len) if (ch.parts.items[i].part.within(part)) {
            var of = ch.parts.orderedRemove(i);
            of.changes.deinit(c);
        } else {
            ch.parts.items[i].changes.forget(c, part);
            i += 1;
        };
    }
};

fn unitsOf(pixels: [2]u32, scale: i32, transform: u32) [2]f64 {
    const w = @as(f64, @floatFromInt(pixels[0])) / @as(f64, @floatFromInt(scale));
    const h = @as(f64, @floatFromInt(pixels[1])) / @as(f64, @floatFromInt(scale));
    return if (transform & 1 == 1) .{ h, w } else .{ w, h };
}

/// How large a surface with a picture of so many pixels is, in units.
pub fn sizeOf(pixels: [2]u32, scale: i32, transform: u32, view: View) [2]i32 {
    if (view.size) |v| return v;
    const wh: [2]f64 = if (view.source) |src| .{ src[2], src[3] } else unitsOf(pixels, scale, transform);
    return .{ @intFromFloat(@ceil(wh[0])), @intFromFloat(@ceil(wh[1])) };
}

/// These pictures were never shown.
fn discard(c: *Client, feedbacks: *std.ArrayList(u32)) void {
    for (feedbacks.items) |id| {
        c.conn.send(more.wp_presentation_feedback, id, .{ .discarded = .{} });
        c.conn.delete(id);
    }
    feedbacks.clearRetainingCapacity();
}

/// What an app says it shows (`wp_content_type_v1`).
pub const Content = enum(u32) { none, photo, video, game };

pub const Input = union(enum) {
    everywhere,
    region: Region,

    fn deinit(i: *Input, gpa: Allocator) void {
        if (i.* == .region) i.region.deinit(gpa);
        i.* = .everywhere;
    }
};

pub const Role = enum { none, window, popup, layer, lock, part, cursor, x11 };

/// What makes a surface a part of another one.
const Part = struct {
    /// Null once the parent is gone: it is never shown again.
    parent: ?*Surface,
    x: i32 = 0,
    y: i32 = 0,
    next_place: ?[2]i32 = null,
    sync: bool = true,
};

pub const Surface = struct {
    /// So many pieces at most of what is seen soft below it.
    pub const most_blurs = 64;

    client: *Client,
    id: u32,
    /// Its own number, never used again, so pictures of two frames can be compared.
    key: u64,
    role: Role = .none,

    pending: Changes = .{},
    /// Commits held back until the parent commits.
    held: ?Changes = null,
    /// Commits in line, the oldest first, because a picture isn't finished.
    waiting: std.ArrayList(Changes) = .empty,

    picture: ?Picture = null,
    scale: i32 = 1,
    transform: u32 = 0,
    view: View = .{},
    frost: Frost = .{},
    /// The same with what counts from the next commit on.
    next_frost: Frost = .{},
    content: Content = .none,
    opacity: f32 = 1,
    blur: Region = .{},
    input: Input = .everywhere,
    /// What the app calls solid, and what it did when it drew the picture that is seen. Only a hint, and some
    /// are wrong: `paint.zig` doesn't believe it.
    solid: Rect = .{},
    painted: Rect = .{},
    /// The app was told which screen it is on.
    entered: bool = false,
    /// What changed in the picture since the screen last looked, in the picture's pixels.
    fresh: Region = .{},
    /// Callbacks for the next frame.
    callbacks: std.ArrayList(u32) = .empty,
    feedbacks: std.ArrayList(u32) = .empty,

    part: ?Part = null,
    /// Its parts from the bottom to the top; null is the surface itself. Empty: only itself.
    stack: std.ArrayList(?*Surface) = .empty,
    /// The order the app asked for last, and whether a commit has carried it yet.
    order: std.ArrayList(?*Surface) = .empty,
    order_changed: bool = false,

    window: ?*Window = null,
    hold: ?*Hold = null,

    // The objects that add to it, or 0.
    xdg_id: u32 = 0,
    part_id: u32 = 0,
    viewport_id: u32 = 0,
    fractional_id: u32 = 0,
    sync_id: u32 = 0,
    frost_id: u32 = 0,
    content_id: u32 = 0,
    opacity_id: u32 = 0,
    effect_id: u32 = 0,
    /// Its `zwp_keyboard_shortcuts_inhibitor_v1`: with it, our keys are the app's.
    all_keys_id: u32 = 0,
    /// Its `xwayland_surface_v1`, and the number that says which X11 window it shows, from the next commit on.
    x11_id: u32 = 0,
    x11_serial: u64 = 0,

    pub fn create(client: *Client, id: u32) Allocator.Error!*Surface {
        const s = try client.gpa().create(Surface);
        s.* = .{ .client = client, .id = id, .key = client.server.nextKey() };
        client.surfaces += 1;
        return s;
    }

    pub fn destroy(s: *Surface) void {
        const c = s.client;
        const gpa = c.gpa();
        c.server.focus.forget(c.server, s);
        const conn = &c.conn;
        s.client.server.rest.gone(s);
        for ([_]u32{ s.xdg_id, s.part_id, s.viewport_id, s.fractional_id, s.sync_id, s.frost_id, s.content_id, s.opacity_id, s.effect_id, s.all_keys_id, s.x11_id }) |id| conn.setData(id, .none);
        if (s.hold) |h| h.surface = null;
        @import("foreign.zig").gone(s);
        if (c.x11) |m| m.surfaceGone(s);
        if (s.window) |w| w.destroy();
        s.leaveParent();
        s.dropWaiting();
        s.waiting.deinit(gpa);
        if (s.held) |*held| held.deinit(c);
        s.pending.deinit(c);
        // A part placed since the last commit is only in `order`.
        for ([_]*std.ArrayList(?*Surface){ &s.stack, &s.order }) |list| {
            for (list.items) |child| if (child) |part| {
                part.part.?.parent = null;
            };
            list.deinit(gpa);
        }
        for (s.callbacks.items) |cb| conn.delete(cb);
        s.callbacks.deinit(gpa);
        discard(c, &s.feedbacks);
        s.feedbacks.deinit(gpa);
        s.input.deinit(gpa);
        s.blur.deinit(gpa);
        s.fresh.deinit(gpa);
        if (s.picture) |*pic| pic.deinit(gpa);
        c.surfaces -= 1;
        c.server.changed();
        gpa.destroy(s);
    }

    /// Gives it a role, for good. False if it has another one; the app was told.
    pub fn take(s: *Surface, role: Role, id: u32, code: u32) bool {
        if (s.role != .none and s.role != role) {
            s.client.conn.fail(id, code, "wl_surface#{d} already is something else", .{s.id});
            return false;
        }
        s.role = role;
        return true;
    }

    // ── changes for the next commit ──────────────────────────────────────────────────────────

    /// Null hides it.
    pub fn attach(s: *Surface, buffer: ?*Buffer) void {
        if (buffer) |b| b.refs += 1;
        s.pending.dropPicture(s.client.gpa());
        s.pending.picture = if (buffer) |b| .{ .buffer = b } else .none;
    }

    pub fn damage(s: *Surface, of: enum { units, pixels }, r: Rect) Allocator.Error!void {
        const list = if (of == .units) &s.pending.damage_units else &s.pending.damage;
        try list.add(s.client.gpa(), r);
        list.roughen(4 * damage_parts);
    }

    /// Takes the region.
    pub fn setInput(s: *Surface, input: Input) void {
        if (s.pending.input) |*old| old.deinit(s.client.gpa());
        s.pending.input = input;
    }

    // ── parts ────────────────────────────────────────────────────────────────────────────────

    /// Whether `other` is this surface or lies above it in the tree of parts.
    pub fn within(s: *Surface, other: *Surface) bool {
        var at: ?*Surface = s;
        while (at) |now| : (at = if (now.part) |part| part.parent else null) if (now == other) return true;
        return false;
    }

    fn depth(s: *Surface) usize {
        var n: usize = 0;
        var at: ?*Surface = s;
        while (at) |now| : (at = if (now.part) |part| part.parent else null) n += 1;
        return n;
    }

    /// How deep the parts under it go.
    fn below(s: *Surface) usize {
        var most: usize = 0;
        for (s.order.items) |child| if (child) |c| {
            most = @max(most, 1 + c.below());
        };
        return most;
    }

    pub fn addPart(s: *Surface, child: *Surface) error{ OutOfMemory, TooMany }!void {
        if (s.order.items.len > max_parts or s.depth() + 1 + child.below() > max_depth) return error.TooMany;
        const gpa = s.client.gpa();
        try s.order.ensureUnusedCapacity(gpa, 2);
        if (s.order.items.len == 0) s.order.appendAssumeCapacity(null);
        s.order.appendAssumeCapacity(child);
        s.order_changed = true;
        child.part = .{ .parent = s };
    }

    /// Moves `child` right above or below `other` (a sibling, or the parent itself). False if
    /// `other` is neither.
    pub fn restack(s: *Surface, child: *Surface, other: *Surface, side: enum { above, below }) bool {
        const mark: ?*Surface = if (other == s) null else other;
        if (other == child) return false;
        const list = &s.order;
        if (std.mem.findScalar(?*Surface, list.items, mark) == null) return false;
        _ = list.orderedRemove(std.mem.findScalar(?*Surface, list.items, child) orelse return false);
        const at = std.mem.findScalar(?*Surface, list.items, mark).?;
        // Room for one is there: one was just taken out.
        list.insertAssumeCapacity(if (side == .above) at + 1 else at, child);
        s.order_changed = true;
        return true;
    }

    pub fn leaveParent(s: *Surface) void {
        if (s.part != null) s.leaves();
        const part = &(s.part orelse return);
        const parent = part.parent orelse return;
        // Commits that carry something of it are with the parent or further up.
        var above: ?*Surface = parent;
        while (above) |at| : (above = if (at.part) |up| up.parent else null) {
            if (at.held) |*held| held.forget(s.client, s);
            for (at.waiting.items) |*ch| ch.forget(s.client, s);
            if (at.window) |w| if (w.pair) |*pair| {
                pair.frame.forget(s.client, s);
                if (pair.page == s) w.letPairGo() else pair.inside.forget(s.client, s);
            };
            if (at.window) |w| if (w.leads == s) w.meet();
        }
        for ([_]*std.ArrayList(?*Surface){ &parent.stack, &parent.order }) |list| {
            if (std.mem.findScalar(?*Surface, list.items, s)) |i| _ = list.orderedRemove(i);
        }
        part.parent = null;
        s.client.server.changed();
    }

    /// Whether its commits wait for a parent.
    fn inStep(s: *Surface) bool {
        var at = s;
        while (at.part) |part| {
            if (part.sync) return true;
            at = part.parent orelse return false;
        }
        return false;
    }

    pub fn setSync(s: *Surface, on: bool) void {
        const part = &(s.part orelse return);
        part.sync = on;
        if (!on and !s.inStep()) s.letHeldGo() catch s.client.conn.outOfMemory();
    }

    // ── commit ───────────────────────────────────────────────────────────────────────────────

    pub fn commit(s: *Surface) void {
        s.tryCommit() catch |err| switch (err) {
            error.OutOfMemory => s.client.conn.outOfMemory(),
            error.Failed => s.client.conn.fail(s.id, p.wl_shm.Error.invalid_fd, "the memory is smaller than the pool it was given for", .{}),
        };
    }

    fn tryCommit(s: *Surface) error{ OutOfMemory, Failed }!void {
        const c = s.client;
        const gpa = c.gpa();
        const buffer: ?*Buffer = if (s.pending.picture == .buffer) s.pending.picture.buffer else null;
        if (buffer) |b| {
            const scale: u32 = @intCast(s.pending.scale orelse s.scale);
            if (s.role == .window and (b.width % scale != 0 or b.height % scale != 0)) {
                return c.conn.fail(s.id, p.wl_surface.Error.invalid_size, "a {d}x{d} buffer at scale {d}", .{ b.width, b.height, scale });
            }
        }
        if (!s.pointsAreRight(buffer)) return;
        if (s.window) |w| if (!w.beforeCommit(buffer != null)) return;

        var ch = s.pending;
        s.pending = .{};
        defer ch.deinit(c);
        const in_step = s.inStep();
        if (buffer) |b| {
            if (b.from == .card) {
                ch.unfinished = if (ch.acquire) |point| point.event() catch null else b.unfinished();
                ch.picture = .{ .taken = .borrow(&c.pixels, b, ch.release) };
                ch.release = null;
                b.unref();
            } else if (in_step or s.waiting.items.len > 0) {
                // Copied whole now: the app may draw in its memory again right after this.
                const pic = try s.copyOf(b);
                s.giveBack(b);
                ch.picture = .{ .taken = pic };
            }
        }
        if (s.order_changed) {
            var order: std.ArrayList(?*Surface) = .empty;
            errdefer order.deinit(gpa);
            try order.appendSlice(gpa, s.order.items);
            ch.stack = order;
            s.order_changed = false;
        }
        for (s.order.items) |child| if (child) |part| if (part.part.?.next_place) |at| {
            try ch.places.append(gpa, .{ .part = part, .at = at });
            part.part.?.next_place = null;
        };
        if (s.window) |w| {
            if (buffer) |b| if (w.xwin) |x| if (w.kind == .window) x.drew(.{ @intCast(b.width), @intCast(b.height) });
            ch.window = w.commit();
        }
        if (s.hold) |h| h.commit(gpa);
        if (s.x11_serial != 0) if (c.x11) |m| {
            const serial = s.x11_serial;
            s.x11_serial = 0;
            m.surfaceCame(s, serial);
        };
        if (in_step) {
            if (s.held == null) s.held = .{};
            return s.held.?.merge(c, &ch);
        }
        // Commits held back while it was in step with a parent come first.
        if (s.held) |*held| {
            try held.merge(c, &ch);
            std.mem.swap(Changes, held, &ch);
            s.held = null;
        }
        try s.enter(&ch);
    }

    /// An app that says when its pictures are finished must say it each time, and only then.
    fn pointsAreRight(s: *Surface, buffer: ?*Buffer) bool {
        const ch = &s.pending;
        const E = more.wp_linux_drm_syncobj_surface_v1.Error;
        const conn = &s.client.conn;
        if (s.sync_id == 0) return true;
        const b = buffer orelse {
            if (ch.acquire == null and ch.release == null) return true;
            conn.fail(s.sync_id, E.no_buffer, "a point on a timeline, and no picture", .{});
            return false;
        };
        const acquire = ch.acquire orelse {
            conn.fail(s.sync_id, E.no_acquire_point, "it isn't said when the picture is finished", .{});
            return false;
        };
        const release = ch.release orelse {
            conn.fail(s.sync_id, E.no_release_point, "it isn't said where to tell that the picture is free", .{});
            return false;
        };
        if (acquire.timeline == release.timeline and acquire.at >= release.at) {
            conn.fail(s.sync_id, E.conflicting_points, "free at {d}, finished only at {d}", .{ release.at, acquire.at });
            return false;
        }
        if (b.from != .card) {
            conn.fail(s.sync_id, E.unsupported_buffer, "timelines are for pictures in the card", .{});
            return false;
        }
        return true;
    }

    /// Collects what parts in step committed, so it counts together with `ch`. Then `ch` counts, at
    /// once or in line.
    fn enter(s: *Surface, ch: *Changes) error{ OutOfMemory, Failed }!void {
        try s.collectHeld(ch);
        if (!try s.joinPair(ch)) try s.line(ch);
    }

    /// Takes the commit if a window and its page wait for each other.
    fn joinPair(s: *Surface, ch: *Changes) error{ OutOfMemory, Failed }!bool {
        const w = s.window orelse if (s.part) |part| (part.parent orelse return false).window orelse return false else return false;
        // The next size comes already while the page of this one is there: that one is seen first.
        if (s == w.surface) if (w.pair) |*pair| if (ch.window) |what| if (what.frame) |f| {
            if (!std.meta.eql(pair.want, .{ f.width(), f.height() }) and pair.fitted()) w.letPairGo();
        };
        if (w.kind != .window) return false;
        w.follow();
        if (w.leads != null) if (s == w.surface) {
            // It counts at once. What came of the page alone comes first.
            for (ch.parts.items) |*one| if (one.part.within(w.leads.?)) {
                w.letPairGo();
                break;
            };
            return false;
        } else if (w.pair) |*pair| if (s == pair.page and pair.fitted() and pair.grows(ch)) w.letPairGo();
        if (w.pair == null) w.pair = Pair.of(s, ch) orelse return false;
        const pair = &w.pair.?;
        const with = if (s == w.surface) &pair.frame else if (s == pair.page) &pair.inside else return false;
        // One of them goes: nothing to wait for.
        if (ch.picture == .none) {
            w.letPairGo();
            return false;
        }
        try s.takeCopy(ch);
        // The app hears of the next picture on the screen all the same, or it might not go on.
        try s.callbacks.appendSlice(s.client.gpa(), ch.callbacks.items);
        ch.callbacks.clearRetainingCapacity();
        if (s == w.surface) {
            pair.frameCame(ch);
            try pair.takePage(w, ch);
        }
        try with.merge(s.client, ch);
        if (s == pair.page) pair.pageCame(w);
        s.client.server.changed();
        return true;
    }

    /// The commit counts, at once or in line.
    pub fn line(s: *Surface, ch: *Changes) error{ OutOfMemory, Failed }!void {
        const c = s.client;
        if (s.waiting.items.len == 0 and ch.waitsFor() == null) return s.apply(ch);
        if (s.waiting.items.len == max_waiting) return error.OutOfMemory;
        try s.takeCopy(ch);
        try s.waiting.ensureUnusedCapacity(c.gpa(), 1);
        if (s.waiting.items.len == 0) try c.server.in_line.append(c.gpa(), s);
        s.waiting.appendAssumeCapacity(ch.*);
        ch.* = .{};
    }

    fn collectHeld(s: *Surface, ch: *Changes) Allocator.Error!void {
        for (s.order.items) |child| if (child) |part| if (part.held != null and part.inStep()) {
            try ch.parts.append(s.client.gpa(), .{ .part = part, .changes = part.held.? });
            part.held = null;
            try part.collectHeld(ch);
        };
    }

    /// What the first commit in line waits for. Null: nothing.
    pub fn waitsFor(s: *Surface) ?sys.fd_t {
        return if (s.waiting.items.len > 0) s.waiting.items[0].waitsFor() else null;
    }

    /// Commits whose pictures are finished by now count. True if others still wait.
    pub fn advance(s: *Surface) bool {
        while (s.waiting.items.len > 0) {
            if (s.waiting.items[0].waitsFor() != null) return true;
            var ch = s.waiting.orderedRemove(0);
            defer ch.deinit(s.client);
            s.apply(&ch) catch |err| switch (err) {
                error.OutOfMemory => s.client.conn.outOfMemory(),
                error.Failed => unreachable, // Only reading an app's memory fails, and that is done.
            };
        }
        return false;
    }

    /// The window starts again from the beginning: what still waits was for the old one.
    pub fn dropWaiting(s: *Surface) void {
        for (s.waiting.items) |*ch| ch.deinit(s.client);
        s.waiting.clearRetainingCapacity();
        const list = &s.client.server.in_line;
        if (std.mem.findScalar(*Surface, list.items, s)) |i| _ = list.swapRemove(i);
    }

    /// It won't count at once, and the app gets its memory back now.
    fn takeCopy(s: *Surface, ch: *Changes) error{ OutOfMemory, Failed }!void {
        if (ch.picture != .buffer) return;
        const b = ch.picture.buffer;
        const pic = try s.copyOf(b);
        s.giveBack(b);
        ch.picture = .{ .taken = pic };
    }

    fn copyOf(s: *Surface, b: *Buffer) error{ OutOfMemory, Failed }!Picture {
        const gpa = s.client.gpa();
        var pic: Picture = try .init(gpa, &s.client.pixels, b.width, b.height, b.solid);
        errdefer pic.deinit(gpa);
        try s.read(&pic, b, pic.bounds());
        return pic;
    }

    fn read(s: *Surface, pic: *Picture, b: *const Buffer, part: Rect) error{ OutOfMemory, Failed }!void {
        s.client.spent +|= part.intersect(pic.bounds()).area();
        try pic.read(s.client.gpa(), b, part);
    }

    /// The app may use its memory again.
    fn giveBack(s: *Surface, b: *Buffer) void {
        if (!b.destroyed) s.client.conn.send(p.wl_buffer, b.id, .{ .release = .{} });
        b.unref();
    }

    fn letHeldGo(s: *Surface) error{OutOfMemory}!void {
        var held = s.held orelse return;
        s.held = null;
        defer held.deinit(s.client);
        s.enter(&held) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Failed => unreachable, // As in `advance`.
        };
    }

    /// Makes the changes count.
    fn apply(s: *Surface, ch: *Changes) error{ OutOfMemory, Failed }!void {
        const gpa = s.client.gpa();
        const same_view = ch.scale == null and ch.transform == null and ch.source == null and ch.size == null;
        if (ch.scale) |v| s.scale = v;
        if (ch.transform) |v| s.transform = v;
        if (ch.source) |v| s.view.source = v;
        if (ch.size) |v| s.view.size = v;
        if (ch.frost) |v| s.frost = v;
        if (ch.content) |v| s.content = v;
        if (ch.opacity) |v| s.opacity = v;
        if (ch.solid) |v| s.solid = v;
        // Surface units are the picture's pixels for most apps. Of one that is turned, or seen in
        // another way from now on, all of it changed.
        const next: ?[2]u32 = switch (ch.picture) {
            .keep, .none => null,
            .buffer => |b| .{ b.width, b.height },
            .taken => |pic| .{ pic.width, pic.height },
        };
        if (next != null) s.painted = s.solid;
        const all = !ch.damage_units.empty() and !(same_view and s.transform == 0);
        if (!all) if (next) |of| for (ch.damage_units.rects()) |r| try ch.damage.add(gpa, s.pixelsOf(r, of));
        ch.damage_units.clear();
        ch.damage.roughen(damage_parts);

        switch (ch.picture) {
            .keep => {},
            .none => {
                s.leaves();
                if (s.picture) |*pic| pic.deinit(gpa);
                s.picture = null;
            },
            .buffer => |b| {
                const fits = if (s.picture) |pic| pic.width == b.width and pic.height == b.height and pic.solid == b.solid and pic.buffer == null else false;
                if (!fits) {
                    const pic = try s.copyOf(b);
                    if (s.picture) |*old| old.deinit(gpa);
                    s.picture = pic;
                    try s.fresh.add(gpa, pic.bounds());
                } else if (all) {
                    try s.read(&s.picture.?, b, s.picture.?.bounds());
                    try s.fresh.add(gpa, s.picture.?.bounds());
                } else for (ch.damage.rects()) |r| {
                    try s.read(&s.picture.?, b, r);
                    try s.fresh.add(gpa, r.intersect(s.picture.?.bounds()));
                }
                ch.picture = .keep;
                s.giveBack(b);
            },
            .taken => |pic| {
                // Of a picture in the card only what the app names is new, like in its memory. A copy
                // was made whole, so there it doesn't matter what the app said.
                const part = pic.buffer != null and !all and if (s.picture) |old| old.width == pic.width and old.height == pic.height and old.solid == pic.solid else false;
                if (s.picture) |*old| old.deinit(gpa);
                s.picture = pic;
                ch.picture = .keep;
                if (part) {
                    for (ch.damage.rects()) |r| try s.fresh.add(gpa, r.intersect(pic.bounds()));
                } else try s.fresh.add(gpa, pic.bounds());
            },
        }
        const drew = if (next == null) Rect{} else if (ch.damage.empty()) s.picture.?.bounds() else ch.damage.bounds();
        ch.damage.clear();
        s.fresh.roughen(damage_parts);
        if (ch.blur) |g| {
            s.blur.deinit(gpa);
            s.blur = g;
            ch.blur = null;
        }
        if (ch.input) |i| {
            s.input.deinit(gpa);
            s.input = i;
            ch.input = null;
        }
        try s.callbacks.appendSlice(gpa, ch.callbacks.items);
        ch.callbacks.clearRetainingCapacity();
        // Those of a picture that nobody saw go with `ch`.
        std.mem.swap(std.ArrayList(u32), &s.feedbacks, &ch.feedbacks);
        if (!s.checkView()) return;

        if (ch.stack) |list| {
            s.stack.deinit(gpa);
            s.stack = list;
            ch.stack = null;
        }
        for (ch.places.items) |place| {
            place.part.part.?.x = place.at[0];
            place.part.part.?.y = place.at[1];
        }
        for (ch.parts.items) |*of| try of.part.apply(&of.changes);
        if (s.window) |w| if (ch.window) |what| w.afterCommit(what);
        if (s.part) |part| if (part.parent) |up| if (up.window) |w| if (w.leads == s) if (s.picture == null) w.meet() else w.pageCame();
        if (!drew.empty()) if (s.root()) |w| if (w.dress.swap) |*x| if (s.size()) |of| {
            // In units, near enough.
            const pic = &s.picture.?;
            const per = [2]f32{ @as(f32, @floatFromInt(of[0])) / @as(f32, @floatFromInt(pic.width)), @as(f32, @floatFromInt(of[1])) / @as(f32, @floatFromInt(pic.height)) };
            x.drew(.{
                .x0 = @intFromFloat(@as(f32, @floatFromInt(drew.x0)) * per[0]),
                .y0 = @intFromFloat(@as(f32, @floatFromInt(drew.y0)) * per[1]),
                .x1 = @intFromFloat(@as(f32, @floatFromInt(@min(drew.x1, 1 << 20))) * per[0]),
                .y1 = @intFromFloat(@as(f32, @floatFromInt(@min(drew.y1, 1 << 20))) * per[1]),
            }, w.size, s.client.server.scene.now);
        };
        if (s.role == .cursor) s.client.server.focus.cursorDrawn(s.client.server, s);
        s.client.server.changed();
    }

    fn checkView(s: *Surface) bool {
        const source = s.view.source orelse return true;
        const E = p.wp_viewport.Error;
        const conn = &s.client.conn;
        if (s.view.size == null and (@floor(source[2]) != source[2] or @floor(source[3]) != source[3])) {
            conn.fail(s.viewport_id, E.bad_size, "a source of {d}x{d} without a size", .{ source[2], source[3] });
            return false;
        }
        const full = s.unitsOfPicture() orelse return true;
        if (source[0] + source[2] > full[0] or source[1] + source[3] > full[1]) {
            conn.fail(s.viewport_id, E.out_of_buffer, "the source is outside the picture", .{});
            return false;
        }
        return true;
    }

    // ── what it looks like ───────────────────────────────────────────────────────────────────

    /// The whole picture's size in surface units, before a viewport cuts or stretches it.
    pub fn unitsOfPicture(s: *const Surface) ?[2]f64 {
        const pic = &(s.picture orelse return null);
        return unitsOf(.{ pic.width, pic.height }, s.scale, s.transform);
    }

    /// Its size in surface units, or null while it shows nothing.
    pub fn size(s: *const Surface) ?[2]i32 {
        const pic = &(s.picture orelse return null);
        const wh = sizeOf(.{ pic.width, pic.height }, s.scale, s.transform, s.view);
        const own = s.client.own;
        return if (own == 120) wh else .{ @max(1, unitsOfPixels(wh[0], own)), @max(1, unitsOfPixels(wh[1], own)) };
    }

    /// The smallest rectangle around it and its parts, in its own units.
    pub fn around(s: *const Surface) Rect {
        const wh = s.size() orelse return .{};
        var all: Rect = .of(0, 0, wh[0], wh[1]);
        for (s.stack.items) |child| if (child) |c| {
            const part = c.around();
            if (!part.empty()) all = all.around(.of(part.x0 +| c.part.?.x, part.y0 +| c.part.?.y, part.width(), part.height()));
        };
        return all;
    }

    /// The window it is in, also as a part of a part.
    fn root(s: *Surface) ?*Window {
        var at = s;
        while (at.part) |part| at = part.parent orelse return null;
        return at.window;
    }

    /// The window it is in, or the one whose menu it is in.
    pub fn topWindow(s: *Surface) ?*Window {
        var w = s.root() orelse return null;
        while (w.kind == .popup) w = w.parent orelse return null;
        return w;
    }

    /// Where its own corner is on the screen, or null while it isn't there.
    pub fn corner(s: *Surface) ?[2]i32 {
        const w = s.root() orelse return null;
        var at = w.origin();
        var now = s;
        while (now.part) |part| : (now = part.parent.?) {
            at[0] +|= part.x;
            at[1] +|= part.y;
        }
        return at;
    }

    /// Its picture is about to go. For a window that closes it is the last to be seen.
    fn leaves(s: *Surface) void {
        if (s.picture == null) return;
        const v = s.client.server;
        const w = s.root() orelse return;
        if ((w.kind != .window and w.kind != .layer) or !w.shown) return;
        if (w.surface == s) v.scene.vanish(v, w, .closed) else if (w.kind == .window) v.scene.keep(v, w);
    }

    /// Whether it or one of its parts drew something since it was on the screen.
    pub fn news(s: *const Surface) bool {
        if (!s.fresh.empty()) return true;
        for (s.stack.items) |child| if (child) |c| if (c.news()) return true;
        return false;
    }

    /// The part of a picture of this size that is seen in a part of the surface.
    fn pixelsOf(s: *const Surface, r: Rect, of: [2]u32) Rect {
        if (s.scale == 1 and s.view.source == null and s.view.size == null) return r;
        const scale: f64 = @floatFromInt(s.scale);
        const src: [4]f64 = s.view.source orelse .{ 0, 0, @as(f64, @floatFromInt(of[0])) / scale, @as(f64, @floatFromInt(of[1])) / scale };
        const seen: [2]f64 = if (s.view.size) |v| .{ @floatFromInt(v[0]), @floatFromInt(v[1]) } else .{ @ceil(src[2]), @ceil(src[3]) };
        var at: [4]i32 = undefined;
        for (&at, [4]i32{ r.x0, r.y0, r.x1, r.y1 }, 0..) |*to, end, i| {
            const k = i & 1;
            const most: f64 = @floatFromInt(of[k]);
            const px = (src[k] + @as(f64, @floatFromInt(end)) * src[k + 2] / seen[k]) * scale;
            // One pixel more on each side: stretching mixes neighbours.
            to.* = @intFromFloat(std.math.clamp(if (i < 2) @floor(px) - 1 else @ceil(px) + 1, 0, most));
        }
        return .{ .x0 = at[0], .y0 = at[1], .x1 = at[2], .y1 = at[3] };
    }

    /// Around everything that it and its parts drew since it was on the screen, in its own units.
    pub fn freshBox(s: *const Surface) Rect {
        const wh = s.size() orelse return .{};
        var all: Rect = .{};
        if (!s.fresh.empty()) {
            const box = s.fresh.bounds();
            const pic = &s.picture.?;
            const whole = unitsOf(.{ pic.width, pic.height }, s.scale, s.transform);
            const src: [4]f64 = s.view.source orelse .{ 0, 0, whole[0], whole[1] };
            // Turned or empty: it doesn't matter where in it.
            if (s.transform != 0 or !(src[2] > 0 and src[3] > 0)) all = .of(0, 0, wh[0], wh[1]) else {
                const ends = [4]i32{ box.x0, box.y0, box.x1, box.y1 };
                var at: [4]i32 = undefined;
                for (&at, ends, 0..) |*to, end, i| {
                    const k = i & 1;
                    const u = (@as(f64, @floatFromInt(end)) / @as(f64, @floatFromInt(s.scale)) - src[k]) * @as(f64, @floatFromInt(wh[k])) / src[k + 2];
                    to.* = @intFromFloat(std.math.clamp(u, 0, @as(f64, @floatFromInt(wh[k]))));
                }
                all = .{ .x0 = at[0], .y0 = at[1], .x1 = at[2], .y1 = at[3] };
            }
        }
        for (s.stack.items) |child| if (child) |c| {
            const box = c.freshBox();
            if (box.empty()) continue;
            const part = box.moved(c.part.?.x, c.part.?.y);
            all = if (all.empty()) part else all.around(part);
        };
        return all;
    }

    /// Which surface, it or one of its parts, takes the mouse at (x, y), counted from its corner.
    pub fn pick(s: *Surface, x: f64, y: f64) ?Hit {
        const wh = s.size() orelse return null;
        if (s.stack.items.len == 0) return s.pickSelf(x, y, wh);
        var i = s.stack.items.len;
        while (i > 0) {
            i -= 1;
            const hit = if (s.stack.items[i]) |c|
                c.pick(x - @as(f64, @floatFromInt(c.part.?.x)), y - @as(f64, @floatFromInt(c.part.?.y)))
            else
                s.pickSelf(x, y, wh);
            if (hit) |h| return h;
        }
        return null;
    }

    fn pickSelf(s: *Surface, x: f64, y: f64, wh: [2]i32) ?Hit {
        return if (s.inInput(x, y, wh)) .{ .surface = s, .x = x, .y = y } else null;
    }

    /// Whether it takes the mouse at (x, y), counted from its corner.
    pub fn takesMouse(s: *Surface, x: f64, y: f64) bool {
        return s.inInput(x, y, s.size() orelse return false);
    }

    fn inInput(s: *const Surface, x: f64, y: f64, wh: [2]i32) bool {
        if (x < 0 or y < 0 or x >= @as(f64, @floatFromInt(wh[0])) or y >= @as(f64, @floatFromInt(wh[1]))) return false;
        return switch (s.input) {
            .everywhere => true,
            .region => |*g| g.has(@intFromFloat(x * s.client.per()), @intFromFloat(y * s.client.per())),
        };
    }

    /// Adds it and its parts to the list, from the bottom to the top, with its corner at (x, y).
    pub fn collect(s: *Surface, list: *paint.List, x: i32, y: i32) Allocator.Error!void {
        // Without a picture its parts aren't shown either.
        const wh = s.size() orelse return;
        if (s.stack.items.len == 0) return list.add(s, x, y, wh);
        for (s.stack.items) |child| if (child) |c| {
            try c.collect(list, x +| c.part.?.x, y +| c.part.?.y);
        } else try list.add(s, x, y, wh);
    }

    /// The screen drew it: its app hears of it and its parts, hidden ones too, at the next showing.
    pub fn drawn(s: *Surface) void {
        s.client.due.appendSlice(s.client.gpa(), s.callbacks.items) catch return s.client.conn.outOfMemory();
        s.callbacks.clearRetainingCapacity();
        s.client.due_feedbacks.appendSlice(s.client.gpa(), s.feedbacks.items) catch return s.client.conn.outOfMemory();
        s.feedbacks.clearRetainingCapacity();
        s.fresh.clear();
        if (s.picture != null) s.client.enter(s);
        for (s.stack.items) |child| if (child) |c| c.drawn();
    }
};
