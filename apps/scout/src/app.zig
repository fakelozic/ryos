//! What Search knows: what is typed, what was found, and which of it is picked.

const std = @import("std");
const zui = @import("zui");
const Field = zui.Field;
const engine = @import("engine.zig");
const glow = @import("glow.zig");
const Icons = @import("shared").icons.Icons;
const copies = @import("copies.zig");

pub const Row = engine.Row;

/// So many rows are in sight.
pub const shown = 8;
/// What was copied stands below the first few, and always in sight: files that are called the same are often many.
const few = 3;
const lowest = shown - copies.most;

/// Opening it, or showing it in the folder it is in.
pub const How = enum { open, show };
pub const Key = enum { up, down, page_up, page_down, enter, show };

/// Something picked to be opened. It has its own copy of the path: the rows can be others by the
/// time it opens.
pub const Pick = struct {
    how: How,
    kind: engine.Kind,
    buf: [4096]u8 = undefined,
    len: usize = 0,

    pub fn path(p: *const Pick) []const u8 {
        return p.buf[0..p.len];
    }
};

/// What was typed, up to as much as is asked for.
pub const Words = struct {
    buf: [1024]u8 = undefined,
    len: usize = 0,

    pub fn of(s: []const u8) Words {
        var w: Words = .{ .len = @min(s.len, 1024) };
        @memcpy(w.buf[0..w.len], s[0..w.len]);
        return w;
    }
    pub fn slice(w: *const Words) []const u8 {
        return w.buf[0..w.len];
    }
};

pub const App = struct {
    gpa: std.mem.Allocator,
    home: []const u8,
    painter: glow.Painter,
    painted: u64 = 0,
    icons: ?*Icons = null,
    field: Field = .{},
    rows: []const Row = &.{},
    /// What the engine found, and what was copied, which `rows` has among it.
    found: []const Row = &.{},
    copied: []const Row = &.{},
    mixed: [engine.most + copies.most]Row = undefined,
    pick: usize = 0,
    /// The row at the top.
    first: usize = 0,
    slide: zui.motion.Track = .{},
    /// Counts the answers.
    turn: u32 = 0,
    /// What `rows` were found for, and what is being looked for now.
    found_for: Words = .{},
    asking: Words = .{},
    /// `rows` are for what is typed now.
    current: bool = false,
    /// There was an answer at all.
    heard: bool = false,
    /// What is typed changed: somebody has to be asked.
    changed: bool = true,
    /// The answer a press was on.
    pressed: u32 = 0,
    /// Enter came before the answer.
    waiting: ?How = null,
    /// This one, please.
    want: ?Pick = null,
    close_asked: bool = false,
    state: enum { fine, first_time, broken } = .fine,
    /// What went wrong, in words.
    said: []const u8 = "",
    /// How the desktop looks.
    desk: zui.dbus.look.Look = .{},
    /// It stands on the desktop by itself, with a shadow; or it is a window's whole inside.
    floats: bool = true,
    /// Seconds since 1970.
    now: i64 = 0,
    kept: [4096]u8 = undefined,
    kept_len: usize = 0,

    pub fn init(gpa: std.mem.Allocator, home: []const u8) App {
        return .{ .gpa = gpa, .home = home, .painter = .{ .gpa = gpa } };
    }
    pub fn deinit(a: *App) void {
        a.field.deinit(a.gpa);
        a.painter.deinit();
    }

    /// A key for what is being typed. True when that is something else now: `typed` comes next.
    pub fn fieldKey(a: *App, k: *const zui.input.KeyEvent) bool {
        const was = a.field.changes;
        return zui.runner.fieldKey(&a.field, a.gpa, k) and a.field.changes != was;
    }

    /// What was typed is not what it was.
    pub fn typed(a: *App) void {
        a.changed = true;
        a.current = false;
        a.waiting = null;
        a.said = "";
        a.kept_len = 0;
    }

    /// What to ask, once somebody can answer.
    pub fn question(a: *App) ?[]const u8 {
        if (!a.changed) return null;
        a.changed = false;
        a.asking = .of(a.field.text());
        return a.asking.slice();
    }

    /// The same question is asked again (there are new names): the picked one stays picked.
    pub fn again(a: *App) void {
        a.changed = true;
        a.kept_len = 0;
        if (a.pick == 0 or a.pick >= a.rows.len) return;
        const path = a.rows[a.pick].path;
        if (path.len > a.kept.len) return;
        @memcpy(a.kept[0..path.len], path);
        a.kept_len = path.len;
    }

    /// The old rows are gone from memory once these are there. `copied`: what was copied that has the same words in it.
    pub fn answered(a: *App, rows: []const Row, copied: []const Row) void {
        a.found = rows;
        a.copied = copied;
        a.mix();
        a.current = !a.changed;
        a.heard = true;
        a.turn +%= 1;
        a.found_for = a.asking;
        a.pick = 0;
        if (a.kept_len > 0) for (rows, 0..) |r, i| if (std.mem.eql(u8, r.path, a.kept[0..a.kept_len])) {
            a.pick = i;
        };
        a.kept_len = 0;
        if (a.pick == 0) a.first = 0;
        a.inSight();
        a.slide.jump(@floatFromInt(a.first)) catch {};
        const how = a.waiting orelse return;
        a.waiting = null;
        a.ask(how, 0);
    }

    /// What was copied comes later than all else. The picked row stays the same one.
    pub fn late(a: *App, copied: []const Row) void {
        const at = if (a.pick < a.rows.len) a.rows[a.pick].path else "";
        const was = a.pick;
        a.copied = copied;
        a.mix();
        a.pick = for (a.rows, 0..) |r, i| {
            if (std.mem.eql(u8, r.path, at)) break if (was == 0) 0 else i;
        } else 0;
        a.inSight();
    }
    fn mix(a: *App) void {
        if (a.copied.len == 0) {
            a.rows = a.found;
            return;
        }
        const n = @min(a.found.len, engine.most);
        const c = @min(a.copied.len, copies.most);
        var at: usize = 0;
        while (at < n and (a.found[at].kind == .app or a.found[at].kind == .thing)) at += 1;
        at = @min(at + few, lowest, n);
        @memcpy(a.mixed[0..at], a.found[0..at]);
        @memcpy(a.mixed[at..][0..c], a.copied[0..c]);
        @memcpy(a.mixed[at + c ..][0 .. n - at], a.found[at..n]);
        a.rows = a.mixed[0 .. n + c];
    }

    fn ask(a: *App, how: How, row: usize) void {
        if (row >= a.rows.len) return;
        const r = &a.rows[row];
        var p: Pick = .{ .how = how, .kind = r.kind, .len = r.path.len };
        // Nothing has a path this long, so nothing could open it.
        if (r.path.len > p.buf.len) return;
        @memcpy(p.buf[0..p.len], r.path);
        a.want = p;
    }

    pub fn clicked(a: *App, row: usize, how: How) void {
        a.pick = row;
        a.ask(how, row);
    }

    pub fn key(a: *App, k: Key) void {
        const last = a.rows.len -| 1;
        switch (k) {
            .up => a.pick = if (a.pick == 0) last else a.pick - 1,
            .down => a.pick = if (a.pick >= last) 0 else a.pick + 1,
            .page_up => a.pick -|= shown - 1,
            .page_down => a.pick = @min(last, a.pick + shown - 1),
            .enter, .show => {
                const how: How = if (k == .enter) .open else .show;
                if (a.current) a.ask(how, a.pick) else a.waiting = how;
                return;
            },
        }
        a.inSight();
    }

    /// `rows` down, or up. False: it is there already.
    pub fn wheel(a: *App, rows: isize) bool {
        const most: isize = @intCast(a.rows.len -| shown);
        const to: usize = @intCast(std.math.clamp(@as(isize, @intCast(a.first)) + rows, 0, most));
        if (to == a.first) return false;
        a.first = to;
        return true;
    }

    fn inSight(a: *App) void {
        if (a.pick < a.first) a.first = a.pick;
        if (a.pick >= a.first + shown) a.first = a.pick + 1 - shown;
        a.first = @min(a.first, a.rows.len -| shown);
    }
};
