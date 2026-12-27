//! Files being dragged: what is held, what is under the pointer, and whether that can take them.
//! All of it is made when a drag begins and goes when it ends.

const std = @import("std");
const zui = @import("zui");
const fs = @import("shared").fs;
const list = @import("list.zig");
const trash_mod = @import("shared").trash;

const linux = std.os.linux;
const Rect = zui.draw.Rect;
const ms = std.time.ns_per_ms;

/// A press on a file that moves further than this, and has lasted so long, is a drag. A shaky click,
/// or one made while the hand still moves, is shorter or quicker.
pub const least_px = 8;
pub const least_ns = 120 * ms;
/// A folder must have been lit so long, for the same thing to be done, before letting go does it. A
/// hand that slips over to the next folder as the button comes up puts nothing there.
pub const seen_ns = 80 * ms;

/// This near the end of the list, or past it, the list scrolls, after the pointer has been there
/// so long. From the zone's inner side to the list's end it gets quicker, in pixels a second.
pub const zone_px = 28;
pub const wait_ns = 300 * ms;
const slow = 150;
const quick = 1200;

pub const fade_ns = 80 * ms;

/// What letting go does.
pub const Kind = enum { move, copy, trash, restore, pin };

/// Why a folder can't take what is held.
pub const No = enum {
    /// All of it is there already.
    here,
    /// It is one of the things held.
    itself,
    /// It is somewhere in one of them.
    inside,
    /// Nothing can be put into it.
    shut,
    /// One of the places is held, and would be gone from the side pane.
    place,
};

pub const Answer = union(enum) { yes: Kind, no: No };

/// One thing held.
pub const Thing = struct {
    path: [:0]const u8,
    /// The same without links on the way there.
    real: []const u8,
    folder: bool,
    /// In the trash: which one, and its name there.
    ref: ?trash_mod.Ref = null,
    name: []const u8 = "",
};

/// A folder under the pointer, or a place between the pinned ones at the side.
pub const Over = struct {
    buf: [linux.PATH_MAX]u8 = undefined,
    len: usize = 0,
    /// Its row, or its button; or it is the folder shown, for what comes from another window. Or they
    /// would be pinned, before so many of the pinned ones.
    at: At,
    /// Which folder it is on the disk, to see that it still is when the button comes up.
    id: [2]u64 = .{ 0, 0 },
    /// Why it can't take them, whatever keys are held.
    no: ?No = null,
    trash: bool = false,
    /// What it was last drawn lit for: letting go does this, or nothing.
    lit: ?Kind = null,
    /// Since when.
    seen: u64 = 0,

    pub const At = union(enum) { row: usize, button: Rect, shown, pin: usize };

    pub fn path(o: *const Over) []const u8 {
        return o.buf[0..o.len];
    }
};

/// Who carries what is held. The desktop does where it can: only it knows which window is under the
/// pointer, and only it can give files to other apps.
pub const Carrier = enum {
    /// The desktop hasn't been asked yet.
    new,
    /// It can't: they go no further than this window.
    us,
    /// It was asked, and hasn't taken the pointer yet. If the button came up before, it never does.
    asked,
    /// It has the pointer, and says where that is.
    desktop,
};

pub const Edge = enum { list_up, list_down, side_up, side_down };

pub const Drag = struct {
    arena: std.heap.ArenaAllocator,
    things: []const Thing,
    /// The row that was pressed: its picture goes along. Null: another window or app brings them,
    /// and nothing of theirs is in the list.
    row: ?usize,
    /// How large the window was.
    size: [2]f32,
    since: u64,
    /// They come out of the trash.
    trashed: bool = false,
    /// They are in an archive.
    inside: bool = false,
    /// The folder they are in can't be written to: they can only be copied.
    stuck: bool = false,
    /// One of the places is held, or a folder that one is in.
    place: ?[]const u8 = null,
    over: ?Over = null,
    carrier: Carrier = .new,
    /// What the desktop makes of the keys held, while it has the pointer.
    copy: bool = false,
    /// It also knows what the app they come from allows. Until it has said so, nothing is lit.
    sure: bool = true,
    /// The end of a list that the pointer is at, and since when.
    edge: ?struct { which: Edge, since: u64, last: u64 } = null,

    pub fn deinit(d: *Drag) void {
        d.arena.deinit();
    }

    /// Whether they would be copied, with these keys held.
    pub fn copies(d: *const Drag, ctrl: bool) bool {
        return !d.trashed and (d.stuck or if (d.carrier == .desktop) d.copy else ctrl);
    }

    /// What the window shows of where the pointer is.
    pub fn visible(d: *const Drag) struct { at: ?Over.At, no: ?No, trash: bool, edge: ?Edge } {
        const o = if (d.over) |*o| o else null;
        return .{ .at = if (o) |x| x.at else null, .no = if (o) |x| x.no else null, .trash = o != null and o.?.trash, .edge = if (d.edge) |e| e.which else null };
    }

    /// What the folder under the pointer would do; null: there is none.
    pub fn answer(d: *const Drag, ctrl: bool) ?Answer {
        const a = d.would(ctrl) orelse return null;
        return if (a == .yes and !d.sure) null else a;
    }
    fn would(d: *const Drag, ctrl: bool) ?Answer {
        const o = &(d.over orelse return null);
        if (o.at == .pin) return .{ .yes = .pin };
        if (o.no) |n| return .{ .no = n };
        if (o.trash) return if (d.place != null) .{ .no = .place } else if (d.stuck) .{ .no = .shut } else .{ .yes = .trash };
        if (d.trashed) return .{ .yes = .restore };
        if (d.copies(ctrl)) return .{ .yes = .copy };
        return if (d.place != null) .{ .no = .place } else .{ .yes = .move };
    }

    /// How the folder under the pointer takes what another window or app brings; null: it doesn't.
    pub fn takes(d: *const Drag) ?zui.input.clipboard.Take {
        const all: zui.input.clipboard.Take = .{ .kind = .uris, .move = !d.stuck };
        return switch (d.would(false) orelse return null) {
            .yes => |k| if (k == .pin) .{ .kind = .uris, .move = false } else if (k == .trash) .{ .kind = .uris, .copy = false, .move = true } else all,
            // Nothing comes of these, but letting go says why, or there is no need to.
            .no => |n| switch (n) {
                .here, .itself, .place => all,
                .shut, .inside => null,
            },
        };
    }

    /// The folder `path` is under the pointer, at `at`; asks the disk about it only when it wasn't.
    pub fn set(d: *Drag, path: []const u8, at: Over.At) void {
        if (d.over) |*o| if (std.mem.eql(u8, o.path(), path)) {
            o.at = at;
            return;
        };
        if (path.len >= linux.PATH_MAX) {
            d.over = null;
            return;
        }
        d.over = .{ .at = at, .len = path.len };
        const o = &d.over.?;
        @memcpy(o.buf[0..path.len], path);
        o.buf[path.len] = 0;
        d.ask(o);
    }

    /// Between the pinned ones.
    pub fn setPin(d: *Drag, n: usize) void {
        if (d.over) |*o| if (o.at == .pin and o.at.pin == n) return;
        d.over = .{ .at = .{ .pin = n } };
    }

    /// Whether the folder under the pointer is still what it was when it was lit.
    pub fn still(d: *Drag) bool {
        const o = &d.over.?;
        if (o.at == .pin) return true;
        const id = o.id;
        d.ask(o);
        return o.no == null and std.meta.eql(id, o.id);
    }

    fn ask(d: *const Drag, o: *Over) void {
        o.no = null;
        o.trash = std.mem.eql(u8, o.path(), list.trash_path);
        if (o.trash) {
            if (d.trashed) o.no = .here;
            return;
        }
        o.no = .shut;
        if (list.isVirtual(o.path())) return;
        const z = o.buf[0..o.len :0];
        const dir = fs.openDir(linux.AT.FDCWD, z, true) catch return;
        defer fs.close(dir);
        const i = fs.infoAt(dir, "", linux.AT.EMPTY_PATH) catch return;
        o.id = .{ i.dev, i.ino };
        var buf: [linux.PATH_MAX]u8 = undefined;
        const where = realOf(dir, &buf) orelse return;
        // What it is comes before what it lets one do.
        var elsewhere = false;
        for (d.things) |*t| {
            if (t.folder) {
                if (std.mem.eql(u8, t.path, o.path()) or std.mem.eql(u8, t.real, where)) {
                    o.no = .itself;
                    return;
                }
                if (fs.isIn(where, t.real)) {
                    o.no = .inside;
                    return;
                }
            }
            if (!std.mem.eql(u8, fs.parentPath(t.real) orelse "", where)) elsewhere = true;
        }
        o.no = if (!elsewhere) .here else if (writable(z)) null else .shut;
    }

    /// The paths of what isn't in the folder under the pointer already.
    pub fn paths(d: *Drag) ![]const [:0]const u8 {
        const a = d.arena.allocator();
        var buf: [linux.PATH_MAX]u8 = undefined;
        const o = &d.over.?;
        const where = if (o.trash) "" else where: {
            const dir = try fs.openDir(linux.AT.FDCWD, o.buf[0..o.len :0], true);
            defer fs.close(dir);
            break :where realOf(dir, &buf) orelse return error.NotFound;
        };
        var out: std.ArrayList([:0]const u8) = .empty;
        for (d.things) |*t| if (!std.mem.eql(u8, fs.parentPath(t.real) orelse "", where)) try out.append(a, t.path);
        return out.items;
    }
};

/// Whether files can be put into the folder `path` and taken out.
pub fn writable(path: [*:0]const u8) bool {
    return linux.errno(linux.faccessat(linux.AT.FDCWD, path, linux.W_OK | linux.X_OK, 0)) == .SUCCESS;
}

/// The path of the open folder `dir`, without links.
fn realOf(dir: linux.fd_t, buf: *[linux.PATH_MAX]u8) ?[]const u8 {
    var name: [40]u8 = undefined;
    const z = std.fmt.bufPrintSentinel(&name, "/proc/self/fd/{d}", .{dir}, 0) catch return null;
    const n = fs.ok(linux.readlink(z, buf, buf.len)) catch return null;
    return if (n == 0 or n == buf.len or buf[0] != '/') null else buf[0..n];
}

/// The same for the folder at `path`, kept in `a`.
pub fn realPath(a: std.mem.Allocator, path: []const u8) ?[]const u8 {
    const z = a.dupeSentinel(u8, path, 0) catch return null;
    const dir = fs.openDir(linux.AT.FDCWD, z, true) catch return null;
    defer fs.close(dir);
    var buf: [linux.PATH_MAX]u8 = undefined;
    return a.dupe(u8, realOf(dir, &buf) orelse return null) catch null;
}

/// How quickly a list scrolls with the pointer `deep` pixels into the zone, in pixels a second.
pub fn speed(deep: f32) f32 {
    const part = std.math.clamp(deep / zone_px, 0, 1);
    return slow + (quick - slow) * part * part;
}
