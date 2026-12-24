//! A picture of the screen. A key freezes everything: what was on the screen is kept as one picture, and a
//! person chooses in that. A film goes on behind it, unseen, and nothing is lost by taking one's time.
//!
//! Three ways, as in GNOME: an area, one window, or all of the screen. How an area is drawn, pulled, moved
//! and looked at closely is KDE's. The bar with the choices belongs to the panel; so does what happens with
//! the picture. Here is only what has to follow the hand at once.
//!
//! All places are in pixels of the screen: a picture is cut between them.

const std = @import("std");
const zui = @import("zui");
const sys = zui.os.sys;
const linux = std.os.linux;
const Allocator = std.mem.Allocator;
const Track = zui.motion.Track;
const D = @import("more").ryo_desk_v1;
const Rect = @import("region.zig").Rect;
const Region = @import("region.zig").Region;
const paint = @import("paint.zig");
const Plate = @import("objects.zig").Plate;
const card_mod = @import("card.zig");
const Shot = card_mod.Shot;
const Server = @import("server.zig").Server;
const Window = @import("window.zig").Window;
const Hit = @import("focus.zig").Hit;
const Edges = @import("arrange.zig").Edges;
const cursor_mod = @import("cursor.zig");
const shortcuts = @import("shortcuts.zig");

pub const Error = card_mod.Error;
pub const Way = enum(u32) { none = D.Way.none, area = D.Way.area, window = D.Way.window, screen = D.Way.screen };

/// The name of the panel's layer that is seen beside the frozen picture.
const bar_name = "capture";

/// What the panel hears.
pub const Told = struct { way: Way = .none, ready: bool = false, busy: bool = false, pointer: bool = false };

/// A window as it was, also where others lay over it.
const Face = struct {
    place: Rect,
    /// Null without a graphics card: then only what was seen of it is there.
    shot: ?Shot,
    key: u64,
    round: bool,
};

const Drag = struct {
    /// None: a new area. All: the whole area moves.
    sides: Edges,
    from: [2]i32,
    start: Rect,
    moved: bool = false,
};
const every: Edges = .{ .left = true, .right = true, .top = true, .bottom = true };

/// So near a corner or an edge takes it, in units.
const near_corner = 11;
const near_edge = 7;
/// A hand that clicks may shake so far.
const shake = 3;
/// How far the arrow keys go.
const step = 10;
/// So many pixels are seen closely, each so much larger. An odd number: one is in the middle.
const close_count = 21;
const close_by = 6;

pub const Capture = struct {
    gpa: Allocator,
    /// The next picture of the screen is kept.
    wanted: ?struct { way: Way, at_once: bool } = null,
    on: bool = false,
    way: Way = .area,
    /// Whether the mouse pointer is in the picture. It stays as it was chosen.
    pointer: bool = false,

    shot: ?Shot = null,
    /// The same without a card.
    plate: ?Plate = null,
    fresh: Region = .{},
    faces: std.ArrayList(Face) = .empty,
    arrow: ?struct { plate: Plate, at: [2]i32 } = null,
    size: [2]i32 = .{ 0, 0 },
    per: f32 = 1,

    area: ?Rect = null,
    drag: ?Drag = null,
    /// The window that would be taken: its number in `faces`.
    face: ?usize = null,
    clicked: ?struct { at: u32, spot: [2]i32 } = null,
    close: bool = false,
    /// An arrow key that is held.
    again: ?struct { sym: u32, code: u32, at: u32 } = null,

    dark: ?Plate = null,
    light: ?Plate = null,
    cool: ?Plate = null,
    dots_are: u32 = 0,
    label: ?Plate = null,
    label_is: [2]i32 = .{ 0, 0 },
    /// How dark it is around what is chosen, whether the bar is there, and the end of it all.
    shade: Track = .{},
    bar: Track = .{ .target = 1, .from = 1 },
    bar_shot: ?Shot = null,
    going: ?Track = null,
    flash: ?Track = null,
    keys: u64 = 0,

    const Key = enum(u8) { still, arrow, shade, face_edge = 6, edge, dot = 12, label = 28, bar, flash, close, close_dark, close_edge, close_middle, count };

    pub fn deinit(c: *Capture) void {
        c.drop();
        c.faces.deinit(c.gpa);
        c.fresh.deinit(c.gpa);
        for ([_]*?Plate{ &c.dark, &c.light, &c.cool, &c.label }) |to| if (to.*) |*p| p.deinit(c.gpa);
        c.* = undefined;
    }

    /// Lets go of all pictures, and it is over at once.
    pub fn drop(c: *Capture) void {
        c.on = false;
        c.wanted = null;
        c.going = null;
        c.flash = null;
        c.drag = null;
        c.again = null;
        c.area = null;
        c.face = null;
        c.clicked = null;
        c.close = false;
        for ([_]*?Shot{ &c.shot, &c.bar_shot }) |to| {
            if (to.*) |*s| s.deinit();
            to.* = null;
        }
        if (c.plate) |*p| p.deinit(c.gpa);
        c.plate = null;
        if (c.arrow) |*a| a.plate.deinit(c.gpa);
        c.arrow = null;
        c.dropFaces();
    }
    fn dropFaces(c: *Capture) void {
        for (c.faces.items) |*f| if (f.shot) |*s| s.deinit();
        c.faces.clearRetainingCapacity();
    }

    // ── beginning and ending ─────────────────────────────────────────────────────────────────

    /// False: nobody is there to take the picture. `at_once`: nothing is asked, it is taken as it is.
    pub fn begin(c: *Capture, v: *Server, way: Way, at_once: bool) bool {
        const shell = if (v.shell) |*s| s else return false;
        if (!shell.captures()) return false;
        if (v.lock.on) return true;
        if (way == .none) {
            c.end(v);
            return true;
        }
        if (c.on) {
            if (!at_once) c.choose(v, way);
            return true;
        }
        // A window in the hand, or a choice that is open, comes first.
        if (v.focus.drag != null or v.focus.walking != null or v.focus.killing or c.wanted != null) return true;
        c.wanted = .{ .way = way, .at_once = at_once };
        // Also when nothing is new on it.
        v.changed();
        return true;
    }

    /// Goes over to another way.
    fn choose(c: *Capture, v: *Server, way: Way) void {
        if (c.way == way or c.drag != null) return;
        c.way = way;
        c.again = null;
        if (way == .window) c.face = c.faceAt(at(v)) orelse if (c.faces.items.len > 0) c.faces.items.len - 1 else null;
        v.changed();
    }

    pub fn end(c: *Capture, v: *Server) void {
        c.wanted = null;
        if (!c.on) return;
        const card = v.screen.card;
        const moves = v.scene.style.motion.on;
        if (!moves or card == null or c.shot == null or !c.shot.?.usable()) {
            c.drop();
        } else {
            c.on = false;
            c.drag = null;
            c.again = null;
            c.dropFaces();
            if (c.bar_shot) |*s| s.deinit();
            c.bar_shot = null;
            var t: Track = .{ .target = 1, .from = 1, .spring = spring(110) };
            t.to(0, v.scene.now) catch {};
            c.going = t;
        }
        v.focus.captureEnded(v);
        v.changed();
    }

    fn spring(millis: u32) zui.motion.Spring {
        return .{ .duration = @as(u64, millis) * std.time.ns_per_ms };
    }

    /// The picture of the screen that was asked for was drawn just now: this is it.
    pub fn drew(c: *Capture, v: *Server) Error!void {
        const want = c.wanted orelse return;
        c.wanted = null;
        c.drop();
        errdefer c.drop();
        const painter = &v.screen.painter;
        const all = painter.bounds();
        c.size = .{ all.width(), all.height() };
        c.per = @as(f32, @floatFromInt(v.screen.scale)) / 120;
        if (c.keys == 0) {
            c.keys = v.keys + 1;
            v.keys += @backingInt(Key.count);
        }
        try c.keepArrow(v);
        if (v.screen.card) |card| {
            c.shot = try card.makeShot(@intCast(c.size[0]), @intCast(c.size[1]), false);
            try card.shootOn(&c.shot.?, &painter.list, all, true, painter.background | 0xff000000);
        } else {
            c.plate = try .init(c.gpa, &v.scene.pen.total, painter.width, painter.height, true);
            @memcpy(c.plate.?.picture.pixels, painter.pixels);
        }
        for (v.windows.items) |w| if (v.visible(w)) {
            const f = try v.scene.portrait(v, w) orelse continue;
            c.faces.append(c.gpa, .{ .place = f.place, .shot = f.shot, .key = v.nextKey(), .round = f.round }) catch |err| {
                var lost = f;
                if (lost.shot) |*s| s.deinit();
                return err;
            };
            if (v.in_use == w) c.face = c.faces.items.len - 1;
        };
        c.way = want.way;
        if (want.at_once) {
            // Without a window it is the whole screen.
            if (c.way == .window and c.face == null) c.way = .screen;
            try c.give(v);
            c.drop();
            if (v.scene.style.motion.on) {
                var t: Track = .{ .target = 1, .from = 1, .spring = spring(220) };
                t.to(0, v.scene.now) catch {};
                c.flash = t;
            }
            return v.changed();
        }
        c.on = true;
        c.shade.jump(0) catch {};
        c.bar.jump(1) catch {};
        if (c.way == .window) c.face = c.faceAt(at(v)) orelse c.face;
        v.focus.captureBegan(v);
        v.changed();
    }

    fn keepArrow(c: *Capture, v: *Server) Allocator.Error!void {
        const image = try v.cursorImage() orelse return;
        const p: Plate = try .init(c.gpa, &v.scene.pen.total, image.width, image.height, false);
        @memcpy(p.picture.pixels, image.pixels);
        const spot = at(v);
        c.arrow = .{ .plate = p, .at = .{ spot[0] - image.tip[0], spot[1] - image.tip[1] } };
    }

    // ── taking it ────────────────────────────────────────────────────────────────────────────

    fn chosen(c: *const Capture) ?Rect {
        return switch (c.way) {
            .none => null,
            .area => c.area,
            .window => if (c.face) |i| c.faces.items[i].place else null,
            .screen => .of(0, 0, c.size[0], c.size[1]),
        };
    }

    /// What is chosen goes to the panel, and it is over.
    pub fn take(c: *Capture, v: *Server) void {
        if (!c.on or c.drag != null or c.chosen() == null) return;
        c.give(v) catch |err| if (v.log) |log| log(if (err == error.OutOfMemory) "no memory for a picture of the screen" else "the graphics card gave no picture of the screen");
        c.end(v);
    }

    fn give(c: *Capture, v: *Server) Error!void {
        const shell = if (v.shell) |*s| s else return;
        const r = c.chosen() orelse return;
        const w: u32 = @intCast(r.width());
        const h: u32 = @intCast(r.height());
        const count = @as(usize, w) * h;
        const fd: sys.fd_t = @intCast(sys.check(linux.memfd_create("ryo-picture", linux.MFD.CLOEXEC)) catch return error.OutOfMemory);
        errdefer sys.close(fd);
        _ = sys.check(linux.ftruncate(fd, @intCast(count * 4))) catch return error.OutOfMemory;
        const got = linux.mmap(null, count * 4, .{ .READ = true, .WRITE = true }, .{ .TYPE = .SHARED }, fd, 0);
        _ = sys.check(got) catch return error.OutOfMemory;
        const bytes = @as([*]align(4) u8, @ptrFromInt(got))[0 .. count * 4];
        defer _ = linux.munmap(bytes.ptr, bytes.len);
        try c.draw(v, r, std.mem.bytesAsSlice(u32, bytes));
        shell.captured(fd, w, h, c.way);
    }

    /// Those pixels of the frozen picture, or the window alone, into `out`.
    fn draw(c: *Capture, v: *Server, r: Rect, out: []u32) Error!void {
        const solid = c.way != .window;
        if (v.screen.card) |card| {
            var list: paint.List = .{ .gpa = c.gpa, .scale = v.screen.scale };
            defer list.items.deinit(c.gpa);
            if (solid) {
                try list.addShot(&c.shot.?, .{ .key = 1, .rect = .of(0, 0, c.size[0], c.size[1]), .solid = true });
            } else try list.addShot(&c.faces.items[c.face.?].shot.?, .{ .key = 1, .rect = r });
            if (c.pointer) if (c.arrow) |*a| try list.addPlate(&a.plate, .{ .key = 2, .rect = arrowAt(a) });
            var part = try card.makeShot(@intCast(r.width()), @intCast(r.height()), false);
            defer part.deinit();
            try card.shoot(&part, &list, r, false);
            try card.readShot(&part, out);
        } else {
            const from = &c.plate.?.picture;
            const wide: usize = @intCast(r.width());
            const seen = r.intersect(from.bounds());
            @memset(out, 0xff000000);
            var y = seen.y0;
            while (y < seen.y1) : (y += 1) {
                const row = from.pixels[@as(usize, @intCast(y)) * from.width ..][0..from.width][@intCast(seen.x0)..@intCast(seen.x1)];
                @memcpy(out[@as(usize, @intCast(y - r.y0)) * wide + @as(usize, @intCast(seen.x0 - r.x0)) ..][0..row.len], row);
            }
            if (c.pointer) if (c.arrow) |*a| over(out, r, &a.plate, a.at);
        }
        if (solid) for (out) |*pixel| {
            pixel.* |= 0xff000000;
        };
    }

    /// Lays one picture over a part of the screen.
    fn over(out: []u32, r: Rect, plate: *const Plate, corner: [2]i32) void {
        const pic = &plate.picture;
        const spot: Rect = .of(corner[0], corner[1], @intCast(pic.width), @intCast(pic.height));
        const part = spot.intersect(r);
        var y = part.y0;
        while (y < part.y1) : (y += 1) {
            var x = part.x0;
            while (x < part.x1) : (x += 1) {
                const top = pic.pixels[@as(usize, @intCast(y - spot.y0)) * pic.width + @as(usize, @intCast(x - spot.x0))];
                const to = &out[@as(usize, @intCast(y - r.y0)) * @as(usize, @intCast(r.width())) + @as(usize, @intCast(x - r.x0))];
                const left = 255 - (top >> 24);
                var sum: u32 = 0;
                for ([_]u5{ 0, 8, 16, 24 }) |by| sum |= @as(u32, @min(255, (top >> by & 0xff) + ((to.* >> by & 0xff) * left + 127) / 255)) << by;
                to.* = sum;
            }
        }
    }

    fn arrowAt(a: anytype) Rect {
        return .of(a.at[0], a.at[1], @intCast(a.plate.picture.width), @intCast(a.plate.picture.height));
    }

    // ── the hand ─────────────────────────────────────────────────────────────────────────────

    fn at(v: *const Server) [2]i32 {
        return .{ @intFromFloat(v.pointer[0]), @intFromFloat(v.pointer[1]) };
    }
    fn px(c: *const Capture, units: f32) i32 {
        return @max(1, @as(i32, @intFromFloat(@round(units * c.per))));
    }

    fn faceAt(c: *const Capture, p: [2]i32) ?usize {
        var i = c.faces.items.len;
        while (i > 0) {
            i -= 1;
            if (holds(c.faces.items[i].place, p)) return i;
        }
        return null;
    }
    fn holds(r: Rect, p: [2]i32) bool {
        return p[0] >= r.x0 and p[0] < r.x1 and p[1] >= r.y0 and p[1] < r.y1;
    }

    /// The sides of the area that a press there would take, all of them to move it, or none.
    fn gripAt(c: *const Capture, p: [2]i32) Edges {
        const r = c.area orelse return .{};
        const corner = c.px(near_corner);
        const edge = c.px(near_edge);
        // The inside of a small one stays free, so that it can still be moved.
        const in = [2]i32{ @divFloor(r.width(), 4), @divFloor(r.height(), 4) };
        for ([_]i32{ corner, edge }, [_]bool{ true, false }) |far, both| {
            const left = p[0] >= r.x0 - far and p[0] <= r.x0 + @min(far, in[0]);
            const right = p[0] >= r.x1 - 1 - @min(far, in[0]) and p[0] <= r.x1 - 1 + far;
            const top = p[1] >= r.y0 - far and p[1] <= r.y0 + @min(far, in[1]);
            const bottom = p[1] >= r.y1 - 1 - @min(far, in[1]) and p[1] <= r.y1 - 1 + far;
            const across = p[0] >= r.x0 and p[0] < r.x1;
            const down = p[1] >= r.y0 and p[1] < r.y1;
            const g: Edges = .{ .left = left and !right, .right = right, .top = top and !bottom, .bottom = bottom };
            if ((left or right) and (top or bottom)) return g;
            if (!both and ((left or right) and down or (top or bottom) and across)) return g;
        }
        return if (holds(r, p)) every else .{};
    }

    pub fn dragging(c: *const Capture) bool {
        return c.drag != null;
    }

    /// What the mouse looks like where nothing of the panel is.
    pub fn cursor(c: *const Capture, v: *const Server) cursor_mod.Kind {
        if (c.way != .area) return .hand;
        const sides = if (c.drag) |d| d.sides else c.gripAt(at(v));
        if (sides.none()) return .cross;
        if (sides == every) return .move;
        return if (!sides.top and !sides.bottom) .ew else if (!sides.left and !sides.right) .ns else if (sides.top == sides.left) .nwse else .nesw;
    }

    /// The mouse went somewhere.
    pub fn moved(c: *Capture, v: *Server, beside: bool) void {
        const p = at(v);
        if (c.close) v.changed();
        const d = if (c.drag) |*d| d else {
            if (c.way == .window and beside) if (c.faceAt(p)) |i| if (c.face != i) {
                c.face = i;
                v.changed();
            };
            return;
        };
        const by = [2]i32{ p[0] - d.from[0], p[1] - d.from[1] };
        if (!d.moved and @max(@abs(by[0]), @abs(by[1])) < @as(u32, @intCast(c.px(shake)))) return;
        d.moved = true;
        const new = if (d.sides.none()) between(d.from, p) else if (d.sides == every) c.inside(d.start.moved(by[0], by[1])) else c.pulled(d.start, d.sides, by);
        if (c.area != null and std.meta.eql(c.area.?, new)) return;
        c.area = new;
        v.changed();
    }

    /// All pixels from the one to the other.
    fn between(a: [2]i32, b: [2]i32) Rect {
        return .{ .x0 = @min(a[0], b[0]), .y0 = @min(a[1], b[1]), .x1 = @max(a[0], b[0]) + 1, .y1 = @max(a[1], b[1]) + 1 };
    }
    /// Pushed back onto the screen.
    fn inside(c: *const Capture, r: Rect) Rect {
        return r.moved(@max(0, -r.x0) + @min(0, c.size[0] - r.x1), @max(0, -r.y0) + @min(0, c.size[1] - r.y1));
    }
    fn pulled(c: *const Capture, r: Rect, sides: Edges, by: [2]i32) Rect {
        const x = along(r.x0, r.x1, sides.left, sides.right, by[0], c.size[0]);
        const y = along(r.y0, r.y1, sides.top, sides.bottom, by[1], c.size[1]);
        return .{ .x0 = x[0], .y0 = y[0], .x1 = x[1], .y1 = y[1] };
    }
    /// One side goes, and may go past the other one.
    fn along(from: i32, to: i32, first: bool, last: bool, by: i32, size: i32) [2]i32 {
        if (!first and !last) return .{ from, to };
        const stays = if (first) to else from;
        const goes = std.math.clamp((if (first) from else to) + by, 0, size);
        if (goes == stays) return if (stays == size) .{ size - 1, size } else .{ stays, stays + 1 };
        return .{ @min(stays, goes), @max(stays, goes) };
    }

    pub const Click = enum { left, right, other };

    /// Pressed where nothing of the panel is.
    pub fn press(c: *Capture, v: *Server, which: Click) void {
        const p = at(v);
        const last = c.clicked;
        c.clicked = null;
        switch (which) {
            .other => {},
            .right => if (c.way == .area and c.drag == null and c.area != null) {
                c.area = null;
                v.changed();
            },
            .left => switch (c.way) {
                .area => {
                    const sides = c.gripAt(p);
                    if (sides == every) {
                        const far: u32 = @intCast(c.px(5));
                        if (last) |l| if (v.time -% l.at < v.focus.double_after and @abs(p[0] - l.spot[0]) <= far and @abs(p[1] - l.spot[1]) <= far) return c.take(v);
                        c.clicked = .{ .at = v.time, .spot = p };
                    }
                    c.again = null;
                    c.drag = .{ .sides = sides, .from = p, .start = c.area orelse .{} };
                    v.changed();
                },
                .window => if (c.faceAt(p)) |i| {
                    c.face = i;
                    c.take(v);
                },
                .screen => c.take(v),
                .none => {},
            },
        }
    }

    pub fn release(c: *Capture, v: *Server) void {
        const d = c.drag orelse return;
        c.drag = null;
        // A click beside the area lets go of it.
        if (!d.moved and d.sides.none()) c.area = null;
        v.changed();
    }

    // ── the keys ─────────────────────────────────────────────────────────────────────────────

    const sym = struct {
        const tab = 0xff09;
        const back_tab = 0xfe20;
        const enter = 0xff0d;
        const pad_enter = 0xff8d;
        const left = 0xff51;
        const up = 0xff52;
        const right = 0xff53;
        const down = 0xff54;
    };

    pub fn key(c: *Capture, v: *Server, s: u32, code: u32, m: shortcuts.Mods) void {
        if (s == shortcuts.escape) {
            const d = c.drag orelse return c.end(v);
            // Only what the hand is doing is taken back.
            c.drag = null;
            c.area = if (d.start.empty()) null else d.start;
            return v.changed();
        }
        if (c.drag != null) return;
        switch (s) {
            sym.enter, sym.pad_enter, ' ' => return c.take(v),
            'c' => if (m.ctrl) return c.take(v),
            sym.left, sym.right, sym.up, sym.down => {
                c.arrowed(v, s, m);
                c.again = .{ .sym = s, .code = code, .at = v.time +% @as(u32, @intCast(@max(0, v.focus.repeat.delay))) };
                return;
            },
            sym.tab, sym.back_tab => return c.nextFace(v, m.shift or s == sym.back_tab),
            else => {},
        }
        if (m.ctrl or m.alt or m.meta) return;
        switch (s) {
            'a' => c.choose(v, .area),
            'w' => c.choose(v, .window),
            's' => c.choose(v, .screen),
            'p' => c.setPointer(v, !c.pointer),
            else => {},
        }
    }
    pub fn keyUp(c: *Capture, code: u32) void {
        if (c.again) |a| if (a.code == code) {
            c.again = null;
        };
    }
    /// Shift is held, or not any more: it shows closely what the mouse is on.
    pub fn look(c: *Capture, v: *Server, shift: bool) void {
        if (c.close == shift) return;
        c.close = shift;
        v.changed();
    }
    pub fn setPointer(c: *Capture, v: *Server, on: bool) void {
        if (c.pointer == on) return;
        c.pointer = on;
        v.changed();
    }

    fn nextFace(c: *Capture, v: *Server, back: bool) void {
        const n = c.faces.items.len;
        if (c.way != .window or n == 0) return;
        // From the front to the back.
        const now = c.face orelse 0;
        c.face = if (back) (now + 1) % n else (now + n - 1) % n;
        v.changed();
    }

    fn arrowed(c: *Capture, v: *Server, s: u32, m: shortcuts.Mods) void {
        if (c.way == .window) return c.nextFace(v, s == sym.left or s == sym.up);
        if (c.way != .area) return;
        const far = if (m.shift) 1 else c.px(step);
        const by: [2]i32 = switch (s) {
            sym.left => .{ -far, 0 },
            sym.right => .{ far, 0 },
            sym.up => .{ 0, -far },
            else => .{ 0, far },
        };
        const r = c.area orelse {
            // For those without a mouse: something to begin with.
            const w = @divFloor(c.size[0], 4);
            const h = @divFloor(c.size[1], 4);
            c.area = .of(@divFloor(c.size[0] - w, 2), @divFloor(c.size[1] - h, 2), w, h);
            return v.changed();
        };
        c.area = if (m.alt) sized: {
            break :sized .of(r.x0, r.y0, std.math.clamp(r.width() + by[0], 1, c.size[0] - r.x0), std.math.clamp(r.height() + by[1], 1, c.size[1] - r.y0));
        } else c.inside(r.moved(by[0], by[1]));
        v.changed();
    }

    /// How long until an arrow key counts again, in milliseconds.
    pub fn due(c: *const Capture, now: u32) ?u32 {
        const a = c.again orelse return null;
        const left = a.at -% now;
        return if (left > 1 << 31) 0 else left;
    }
    pub fn repeat(c: *Capture, v: *Server, m: shortcuts.Mods) void {
        if (c.due(v.time) != 0) return;
        c.again.?.at = v.time +% @divFloor(1000, @as(u32, @intCast(@max(1, v.focus.repeat.rate))));
        c.arrowed(v, c.again.?.sym, m);
    }

    // ── the panel's bar ──────────────────────────────────────────────────────────────────────

    pub fn barOf(v: *const Server) ?*Window {
        for (v.layers.items) |w| if (w.shown and w.surface.client.is_panel and std.mem.eql(u8, w.app_id, bar_name)) return w;
        return null;
    }
    pub fn pick(v: *const Server, x: f64, y: f64) ?Hit {
        return (barOf(v) orelse return null).pick(x, y);
    }
    pub fn state(c: *const Capture) Told {
        if (!c.on) return .{ .pointer = c.pointer };
        return .{ .way = c.way, .ready = c.chosen() != null, .busy = c.drag != null, .pointer = c.pointer };
    }

    // ── what is seen ─────────────────────────────────────────────────────────────────────────

    fn id(c: *const Capture, k: Key) u64 {
        return c.keys + @backingInt(k);
    }

    /// Everything on the screen while it is on.
    pub fn collect(c: *Capture, v: *Server, list: *paint.List) Error!void {
        const s = &v.scene;
        const pen = &s.pen;
        if (c.dots_are != s.version) {
            try pen.dot(&c.dark, 0);
            try pen.dot(&c.light, 0xffffff);
            try pen.dot(&c.cool, s.style.colors().cool);
            c.label_is = .{ 0, 0 };
            c.dots_are = s.version;
        }
        const all: Rect = .of(0, 0, c.size[0], c.size[1]);
        if (c.shot) |*shot| {
            try list.addShot(shot, .{ .key = c.id(.still), .rect = all, .solid = true, .fresh = &c.fresh });
        } else try list.addPlate(&c.plate.?, .{ .key = c.id(.still), .rect = all });
        if (c.pointer) if (c.arrow) |*a| try list.addPlate(&a.plate, .{ .key = c.id(.arrow), .rect = arrowAt(a) });

        const dark: f32 = switch (c.way) {
            .none, .screen => 0,
            .area => if (c.area == null) 0.28 else 0.5,
            .window => if (c.face == null) 0.28 else 0.5,
        };
        c.shade.spring = spring(140);
        c.shade.to(dark, s.now) catch {};
        if (!s.style.motion.on) c.shade.finish();
        const now = std.math.clamp(c.shade.value(s.now), 0, 1);
        if (c.shade.sample(s.now).next != .rest) s.moving = true;
        try c.addShade(list, all, if (c.way == .area) c.area else null, now);
        switch (c.way) {
            .area => if (c.area) |r| try c.addArea(v, list, all, r),
            .window => if (c.face) |i| try c.addFace(v, list, &c.faces.items[i]),
            .screen => try c.addEdge(list, .{ .x0 = all.x0 + c.px(3), .y0 = all.y0 + c.px(3), .x1 = all.x1 - c.px(3), .y1 = all.y1 - c.px(3) }, c.px(3)),
            .none => {},
        }
        try c.addBar(v, list);
        if (c.close and c.way == .area) try c.addClose(v, list, all);
    }

    /// Dark over all but the hole.
    fn addShade(c: *Capture, list: *paint.List, all: Rect, hole: ?Rect, much: f32) Error!void {
        const h = hole orelse Rect{ .x0 = all.x0, .y0 = all.y1, .x1 = all.x1, .y1 = all.y1 };
        for ([_]Rect{
            .{ .x0 = all.x0, .y0 = all.y0, .x1 = all.x1, .y1 = h.y0 },
            .{ .x0 = all.x0, .y0 = h.y1, .x1 = all.x1, .y1 = all.y1 },
            .{ .x0 = all.x0, .y0 = h.y0, .x1 = h.x0, .y1 = h.y1 },
            .{ .x0 = h.x1, .y0 = h.y0, .x1 = all.x1, .y1 = h.y1 },
        }, 0..) |r, i| try list.addPlate(&c.dark.?, .{ .key = c.id(.shade) + i, .rect = r, .opacity = much });
    }

    /// Four lines around it, so thick.
    fn addEdge(c: *Capture, list: *paint.List, r: Rect, thick: i32) Error!void {
        const o: Rect = .{ .x0 = r.x0 - thick, .y0 = r.y0 - thick, .x1 = r.x1 + thick, .y1 = r.y1 + thick };
        for ([_]Rect{
            .{ .x0 = o.x0, .y0 = o.y0, .x1 = o.x1, .y1 = r.y0 },
            .{ .x0 = o.x0, .y0 = r.y1, .x1 = o.x1, .y1 = o.y1 },
            .{ .x0 = o.x0, .y0 = r.y0, .x1 = r.x0, .y1 = r.y1 },
            .{ .x0 = r.x1, .y0 = r.y0, .x1 = o.x1, .y1 = r.y1 },
        }, 0..) |q, i| try list.addPlate(&c.cool.?, .{ .key = c.id(.edge) + i, .rect = q });
    }

    fn addArea(c: *Capture, v: *Server, list: *paint.List, all: Rect, r: Rect) Error!void {
        try c.addEdge(list, r, c.px(1));
        // Not while a new one is drawn: they would only be in the way.
        const new = if (c.drag) |d| d.sides.none() else false;
        if (!new) {
            const x = [3]f32{ @floatFromInt(r.x0), @as(f32, @floatFromInt(r.x0 + r.x1)) / 2, @floatFromInt(r.x1) };
            const y = [3]f32{ @floatFromInt(r.y0), @as(f32, @floatFromInt(r.y0 + r.y1)) / 2, @floatFromInt(r.y1) };
            var n: u64 = 0;
            for (y, 0..) |cy, j| for (x, 0..) |cx, i| {
                if (i == 1 and j == 1) continue;
                defer n += 2;
                // Those between two corners only where there is room.
                if (i == 1 and r.width() < c.px(90) or j == 1 and r.height() < c.px(90)) continue;
                for ([_]*Plate{ &c.cool.?, &c.light.? }, [_]f32{ 5.5, 3.5 }, 0..) |plate, radius, k| {
                    const q = radius * c.per;
                    try list.addPlate(plate, .{
                        .key = c.id(.dot) + n + k,
                        .pose = .{ cx - q, cy - q, 2 * q, 2 * q },
                        .clip = .{ .x0 = cx - q, .y0 = cy - q, .x1 = cx + q, .y1 = cy + q, .radius = q, .exponent = 2 },
                    });
                }
            };
        }
        const size = [2]i32{ r.width(), r.height() };
        if (c.label == null or !std.meta.eql(c.label_is, size)) {
            var buf: [48]u8 = undefined;
            try v.scene.pen.tag(&c.label, std.fmt.bufPrint(&buf, "{d} \u{d7} {d}", .{ size[0], size[1] }) catch unreachable, &v.scene.style, list.scale);
            c.label_is = size;
        }
        const pic = &c.label.?.picture;
        const w: i32 = @intCast(pic.width);
        const h: i32 = @intCast(pic.height);
        const gap = c.px(9);
        const x = std.math.clamp(r.x0, all.x0 + gap, @max(all.x0 + gap, all.x1 - gap - w));
        // Above it, or below, or in it.
        const y = if (r.y0 - gap - h >= all.y0 + gap) r.y0 - gap - h else if (r.y1 + gap + h <= all.y1 - gap) r.y1 + gap else r.y0 + gap;
        try list.addPlate(&c.label.?, .{ .key = c.id(.label), .rect = .of(if (y == r.y0 + gap) @max(x, r.x0 + gap) else x, y, w, h) });
    }

    /// All of the window, in front of everything else.
    fn addFace(c: *Capture, v: *Server, list: *paint.List, f: *Face) Error!void {
        const s = &v.scene.style.corner;
        const radius = if (f.round) s.radius * c.per else 0;
        if (f.shot) |*shot| {
            try list.addShot(shot, .{ .key = f.key, .rect = f.place, .fresh = &c.fresh });
        } else {
            const r = f.place.intersect(.of(0, 0, c.size[0], c.size[1]));
            try list.addPlate(&c.plate.?, .{
                .key = f.key,
                .rect = r,
                .source = .{ @floatFromInt(r.x0), @floatFromInt(r.y0), @floatFromInt(r.width()), @floatFromInt(r.height()) },
                .clip = .of(f.place, radius, s.exponent),
            });
        }
        const thick: f32 = @floatFromInt(c.px(2));
        const p = f.place;
        const o = [4]f32{ @as(f32, @floatFromInt(p.x0)) - thick, @as(f32, @floatFromInt(p.y0)) - thick, @as(f32, @floatFromInt(p.width())) + 2 * thick, @as(f32, @floatFromInt(p.height())) + 2 * thick };
        try list.addPlate(&c.cool.?, .{
            .key = c.id(.face_edge),
            .pose = o,
            .clip = .{ .x0 = o[0], .y0 = o[1], .x1 = o[0] + o[2], .y1 = o[1] + o[3], .radius = if (radius > 0) radius + thick else 0, .exponent = s.exponent, .ring = thick },
        });
    }

    /// The panel's bar goes while something is pulled: it may be in the way.
    fn addBar(c: *Capture, v: *Server, list: *paint.List) Error!void {
        const s = &v.scene;
        const w = barOf(v) orelse return;
        c.bar.spring = spring(130);
        c.bar.to(if (c.drag != null and c.drag.?.moved) 0 else 1, s.now) catch {};
        if (!s.style.motion.on) c.bar.finish();
        const seen = std.math.clamp(c.bar.value(s.now), 0, 1);
        if (c.bar.sample(s.now).next != .rest) s.moving = true;
        if (seen == 1) {
            if (c.bar_shot) |*shot| shot.deinit();
            c.bar_shot = null;
            return s.addPart(v, w, list);
        }
        if (seen == 0 or v.screen.card == null) return;
        if (c.bar_shot == null or !c.bar_shot.?.usable()) {
            if (c.bar_shot) |*shot| shot.deinit();
            c.bar_shot = null;
            c.bar_shot = s.picture(v, w) catch |err| return if (err == error.Refused) {} else err;
        }
        try list.addShot(&c.bar_shot.?, .{ .key = c.id(.bar), .rect = c.bar_shot.?.area, .opacity = seen, .fresh = &c.fresh });
    }

    /// What is under the mouse, much larger, with one pixel marked.
    fn addClose(c: *Capture, v: *Server, list: *paint.List, all: Rect) Error!void {
        const p = at(v);
        const by = c.px(close_by);
        const side = close_count * by;
        const half = close_count / 2;
        const gap = c.px(22);
        const x = if (p[0] + gap + side <= all.x1) p[0] + gap else p[0] - gap - side;
        const y = if (p[1] + gap + side <= all.y1) p[1] + gap else p[1] - gap - side;
        const box: Rect = .of(x, y, side, side);
        const corner = &v.scene.style.corner;
        const clip: paint.Clip = .of(box, corner.radius * c.per, corner.exponent);
        try list.addPlate(&c.dark.?, .{ .key = c.id(.close_dark), .rect = box, .clip = clip });
        const from = Rect.of(p[0] - half, p[1] - half, close_count, close_count).intersect(all);
        const own: paint.List.Own = .{
            .key = c.id(.close),
            .rect = .of(x + (from.x0 - p[0] + half) * by, y + (from.y0 - p[1] + half) * by, from.width() * by, from.height() * by),
            .source = .{ @floatFromInt(from.x0), @floatFromInt(from.y0), @floatFromInt(from.width()), @floatFromInt(from.height()) },
            .clip = clip,
            .solid = true,
            .fresh = &c.fresh,
            .crisp = true,
        };
        if (c.shot) |*shot| try list.addShot(shot, own) else try list.addPlate(&c.plate.?, own);
        var ring = clip;
        ring.ring = @floatFromInt(c.px(1.5));
        try list.addPlate(&c.cool.?, .{ .key = c.id(.close_edge), .rect = box, .clip = ring });
        const thin = c.px(1);
        const one: Rect = .of(x + half * by - thin, y + half * by - thin, by + 2 * thin, by + 2 * thin);
        var mark: paint.Clip = .of(one, 0, 2);
        mark.ring = @floatFromInt(thin);
        try list.addPlate(&c.cool.?, .{ .key = c.id(.close_middle), .rect = one, .clip = mark });
    }

    /// What is left of it over the living screen, for a moment.
    pub fn collectRest(c: *Capture, v: *Server, list: *paint.List) Error!void {
        const s = &v.scene;
        const all: Rect = .of(0, 0, c.size[0], c.size[1]);
        if (c.going) |*t| {
            const left = std.math.clamp(t.value(s.now), 0, 1);
            if (t.sample(s.now).next == .rest or left == 0 or c.shot == null or !c.shot.?.usable()) {
                c.drop();
                return;
            }
            s.moving = true;
            try list.addShot(&c.shot.?, .{ .key = c.id(.still), .rect = all, .opacity = left, .fresh = &c.fresh });
            const dark = std.math.clamp(c.shade.value(s.now), 0, 1) * left;
            // Not there if it ended before it was seen once.
            if (c.dark) |*plate| try list.addPlate(plate, .{ .key = c.id(.shade), .rect = all, .opacity = dark });
        }
        if (c.flash) |*t| {
            const left = std.math.clamp(t.value(s.now), 0, 1);
            if (t.sample(s.now).next == .rest or left == 0) {
                c.flash = null;
                return;
            }
            s.moving = true;
            if (c.light == null) try s.pen.dot(&c.light, 0xffffff);
            try list.addPlate(&c.light.?, .{ .key = c.id(.flash), .rect = all, .opacity = left * 0.3 });
        }
    }

    /// The picture of the screen was drawn.
    pub fn drawn(c: *Capture) void {
        c.fresh.clear();
        for ([_]*?Plate{ &c.plate, &c.dark, &c.light, &c.cool, &c.label }) |to| if (to.*) |*p| p.fresh.clear();
        if (c.arrow) |*a| a.plate.fresh.clear();
    }
};
