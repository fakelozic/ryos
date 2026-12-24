//! The locked screen (`ext_session_lock_manager_v1`, the standard for it): any lock program works, ours is one.
//!
//! The lock is ours, not the program's. From the moment somebody asks for it nothing of the desktop can be reached,
//! and as soon as there is something to cover it with it isn't seen either: the program's picture, or after a while a
//! plain ground. If the program ends, however it does, all stays locked. Only two things open it: the program that
//! holds the lock says so, or the login service does (`loginctl unlock-session`, the way back in from a text screen).
//!
//! While it is locked `Scene.collect` asks `collect` here first, `Server.under` finds nothing but the lock's surface,
//! and `Focus` gives the keys to nobody else.

const std = @import("std");
const p = @import("zui").wl.protocol;
const Allocator = std.mem.Allocator;
const Server = @import("server.zig").Server;
const Client = @import("client.zig").Client;
const Window = @import("window.zig").Window;
const Goal = @import("window.zig").Goal;
const Request = @import("wire.zig").Request;
const op = @import("wire.zig").op;
const Plate = @import("objects.zig").Plate;
const paint = @import("paint.zig");
const Choices = @import("choices.zig").Choices;
const Rect = @import("region.zig").Rect;

const Manager = p.ext_session_lock_manager_v1;
const L = p.ext_session_lock_v1;
const S = p.ext_session_lock_surface_v1;

/// So long the last picture of the desktop may stay while the program makes its first one, in milliseconds.
pub const patience = 1000;
/// Behind the program's picture, or instead of it.
const ground = 0x0b0c10;

/// How far a program's lock is.
pub const Phase = enum {
    /// It waits to hear that all is covered.
    asked,
    /// It heard so, and may open it.
    locked,
    /// It heard "finished" instead: it never had it.
    refused,
    /// It had it, until it was opened another way.
    over,
};

pub const Lock = struct {
    on: bool = false,
    /// The desktop itself is to be locked, whatever becomes of the program that asked first.
    ours: bool = false,
    /// A program of our own is started when nobody holds the lock. Then no other may take over from one that died: an
    /// app could wait for that, and open it.
    own_program: bool = false,
    /// When it locks by itself.
    wants: Choices.Lock = .{},
    /// Who may open it.
    holder: ?struct { client: *Client, id: u32 } = null,
    /// The holder's surface, once it has a picture.
    window: ?*Window = null,
    /// When it began, as `Server.time`.
    since: u32 = 0,
    /// Nothing of the desktop is drawn any more.
    covered: bool = false,
    /// Such a picture is the last that was drawn.
    drawn: bool = false,
    /// And one was on the screen, so nothing of the desktop is left there.
    safe: bool = false,
    plate: ?Plate = null,
    plate_is: u64 = 0,
    plate_key: u64 = 0,

    pub fn deinit(l: *Lock, gpa: Allocator) void {
        std.debug.assert(l.holder == null and l.window == null);
        if (l.plate) |*x| x.deinit(gpa);
    }

    // ── begin and end ────────────────────────────────────────────────────────────────────────

    /// The desktop is to be locked. Without a program of our own nobody could open it: false.
    pub fn want(l: *Lock, v: *Server) bool {
        if (!l.on and !l.own_program) return false;
        l.begin(v);
        l.ours = true;
        return true;
    }

    fn begin(l: *Lock, v: *Server) void {
        if (l.on) return;
        l.on = true;
        l.since = v.time;
        v.focus.lockBegan(v);
        v.changed();
        // If nobody sees the screen now, the next one to look finds it covered: also when that is before the next turn.
        l.work(v);
    }

    /// All is open again.
    fn end(l: *Lock, v: *Server) void {
        if (l.window != null and l.drawn and !v.rest.dark() and !v.rest.elsewhere) v.scene.unlock(v);
        l.* = .{ .own_program = l.own_program, .wants = l.wants, .plate = l.plate, .plate_is = l.plate_is, .plate_key = l.plate_key };
        // Whoever was in use may have ended meanwhile.
        v.focus.setCursor(v, .{ .kind = .arrow });
        v.changed();
    }

    /// The login service says that this person may come in.
    pub fn open(l: *Lock, v: *Server) void {
        if (!l.on) return;
        if (l.holder) |h| {
            h.client.conn.send(L, h.id, .{ .finished = .{} });
            // One that never heard "locked" is refused now.
            setPhase(h.client, h.id, if (phaseOf(h.client, h.id) == .locked) .over else .refused);
        }
        l.end(v);
    }

    /// Nobody holds it, so our own program is to be started.
    pub fn alone(l: *const Lock) bool {
        return l.on and l.own_program and l.holder == null;
    }

    /// The holder's program ended without a word.
    pub fn gone(l: *Lock, c: *const Client) void {
        const h = l.holder orelse return;
        if (h.client != c) return;
        l.holder = null;
        l.ours = true;
    }

    // ── each turn ────────────────────────────────────────────────────────────────────────────

    /// Before anything is drawn.
    pub fn work(l: *Lock, v: *Server) void {
        if (!l.on) return;
        // Nobody sees anything: a monitor that is off, or another text screen. What comes next is locked.
        const unseen = v.rest.dark() or v.rest.elsewhere;
        if (!l.covered and (unseen or l.window != null or v.time -% l.since >= patience)) {
            l.covered = true;
            v.changed();
        }
        if (unseen) l.safe = true;
        if (!l.safe) return;
        const h = l.holder orelse return;
        if (phaseOf(h.client, h.id) != .asked) return;
        setPhase(h.client, h.id, .locked);
        h.client.conn.send(L, h.id, .{ .locked = .{} });
    }

    /// In so many milliseconds the desktop is covered, whatever the program does.
    pub fn due(l: *const Lock, now: u32) ?u32 {
        if (!l.on or l.covered) return null;
        return patience -| (now -% l.since);
    }

    /// The last picture drawn is on the screen.
    pub fn shown(l: *Lock) void {
        if (l.drawn) l.safe = true;
    }

    /// All there is to see.
    pub fn collect(l: *Lock, v: *Server, list: *paint.List) !void {
        const s = &v.scene;
        if (l.plate == null or l.plate_is != s.version) {
            try s.pen.dot(&l.plate, ground);
            l.plate_is = s.version;
        }
        if (l.plate_key == 0) l.plate_key = v.nextKey();
        try list.addPlate(&l.plate.?, .{ .key = l.plate_key, .rect = .of(0, 0, @intCast(v.screen.width), @intCast(v.screen.height)) });
        if (l.window) |w| try w.collectOwn(list);
    }

    // ── what the program says ────────────────────────────────────────────────────────────────

    fn phaseOf(c: *Client, id: u32) Phase {
        const o = c.conn.get(id) orelse return .over;
        return if (o.data == .lock) o.data.lock else .over;
    }
    fn setPhase(c: *Client, id: u32, to: Phase) void {
        c.conn.setData(id, .{ .lock = to });
    }

    pub fn onManager(c: *Client, r: *Request) Allocator.Error!void {
        if (r.opcode != op(Manager, "lock")) return;
        const v = c.server;
        const l = &v.lock;
        const id = r.newId(0);
        // Ours comes only when it was called. Perhaps it isn't needed any more.
        const may = if (l.on) l.holder == null and (c.is_lock or !l.own_program) else !c.is_lock;
        setPhase(c, id, if (may) .asked else .refused);
        if (!may) return c.conn.send(L, id, .{ .finished = .{} });
        l.holder = .{ .client = c, .id = id };
        l.begin(v);
    }

    pub fn onLock(c: *Client, r: *Request) Allocator.Error!void {
        const v = c.server;
        const l = &v.lock;
        const phase = phaseOf(c, r.id);
        switch (r.opcode) {
            op(L, "get_lock_surface") => return newSurface(c, r),
            op(L, "destroy") => switch (phase) {
                .locked, .over => return c.conn.fail(r.id, L.Error.invalid_destroy, "it is locked: only unlock_and_destroy ends that", .{}),
                .refused => {},
                // It thought better of it before anything was covered.
                .asked => {
                    l.holder = null;
                    if (!l.ours) l.end(v);
                },
            },
            op(L, "unlock_and_destroy") => switch (phase) {
                .asked, .refused => return c.conn.fail(r.id, L.Error.invalid_unlock, "it was never locked", .{}),
                .over => {},
                .locked => l.end(v),
            },
            else => return,
        }
        // Its surfaces are never seen again, also not if a new lock gets the same number.
        for (c.conn.objects.items) |o| if (surfaceOf(o)) |w| if (w.lock_id == r.id) {
            w.lock_id = 0;
            l.drop(v, w);
        };
    }

    /// The window behind a `ext_session_lock_surface_v1`.
    fn surfaceOf(o: anytype) ?*Window {
        return if (o.interface == &S.interface and o.data == .surface) o.data.surface.window else null;
    }

    fn newSurface(c: *Client, r: *Request) Allocator.Error!void {
        const s = c.surfaceOf(r.object(1)) orelse return;
        if (s.xdg_id != 0 or s.window != null) return c.conn.fail(r.id, L.Error.role, "wl_surface#{d} already is something else", .{s.id});
        if (!s.take(.lock, r.id, L.Error.role)) return;
        if (s.picture != null or s.pending.picture == .buffer) return c.conn.fail(r.id, L.Error.already_constructed, "wl_surface#{d} already has a picture", .{s.id});
        // There is one screen.
        for (c.conn.objects.items) |o| if (surfaceOf(o)) |w| if (w.lock_id == r.id) return c.conn.fail(r.id, L.Error.duplicate_output, "this screen has a lock surface already", .{});
        const w: *Window = try .create(s);
        w.kind = .lock;
        w.lock_id = r.id;
        w.toplevel_id = r.newId(0);
        w.started = true;
        c.conn.setData(w.toplevel_id, .{ .surface = s });
        w.tell();
    }

    pub fn onSurface(c: *Client, r: *Request) Allocator.Error!void {
        if (r.data != .surface) return;
        const w = r.data.surface.window orelse return;
        switch (r.opcode) {
            op(S, "destroy") => w.destroy(),
            op(S, "ack_configure") => if (!w.ack(r.uint(0))) c.conn.fail(r.id, S.Error.invalid_serial, "serial {d} was never sent, or is older than the last", .{r.uint(0)}),
            else => {},
        }
    }

    // ── its surface ──────────────────────────────────────────────────────────────────────────

    /// The screen has another size.
    pub fn resized(l: *Lock, v: *Server) void {
        for (v.clients.items) |c| for (c.conn.objects.items) |o| if (surfaceOf(o)) |w| w.tell();
        _ = l;
    }

    /// Tells the program how large its picture must be: exactly the screen.
    pub fn configure(w: *Window) Allocator.Error!void {
        const c = w.surface.client;
        const all = c.server.screen.logical();
        const size = [2]i32{ all.width(), all.height() };
        if (w.layer.told) |told| if (std.meta.eql(told, size)) return;
        w.layer.told = size;
        const goal: Goal = .{ .serial = c.server.nextSerial(), .place = all };
        try w.noteSent(.{ .goal = goal });
        c.conn.send(S, w.toplevel_id, .{ .configure = .{ .serial = goal.serial, .width = @intCast(size[0]), .height = @intCast(size[1]) } });
    }

    /// `picture`: this commit brings one. False: it broke a rule, and was told.
    pub fn beforeCommit(w: *Window, picture: bool) bool {
        const conn = &w.surface.client.conn;
        if (!w.answered) {
            conn.fail(w.toplevel_id, S.Error.commit_before_first_ack, "a commit before the first configure was acked", .{});
        } else if (!picture and (w.surface.pending.picture == .none or !w.lock_seen)) {
            conn.fail(w.toplevel_id, S.Error.null_buffer, "a commit without a picture", .{});
        } else {
            w.lock_seen = true;
            return true;
        }
        return false;
    }

    /// Its commit counts. `agreed`: the size it had to have.
    pub fn came(l: *Lock, v: *Server, w: *Window, agreed: Goal) void {
        const size = w.surface.size() orelse return;
        if (size[0] != agreed.place.width() or size[1] != agreed.place.height()) {
            return w.surface.client.conn.fail(w.toplevel_id, S.Error.dimensions_mismatch, "a picture of {d}x{d} where {d}x{d} was asked for", .{ size[0], size[1], agreed.place.width(), agreed.place.height() });
        }
        const h = l.holder orelse return;
        if (h.client != w.surface.client or h.id != w.lock_id) return;
        w.shown = true;
        l.window = w;
        v.changed();
    }

    /// It ends, or its lock did.
    pub fn drop(l: *Lock, v: *Server, w: *Window) void {
        w.shown = false;
        if (l.window != w) return;
        l.window = null;
        v.changed();
    }
};
