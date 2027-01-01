//! Answers the window. It reads requests from its input and writes answers to its output:
//! four bytes with the length, then that many bytes, the first of them saying what it is.
//!
//!   Q id:u32 most:u16 words    look for this
//!   P path                     this was opened
//!   R                          there is a new file of names
//!
//!   A id:u32 micros:u32 rows:u16, for each row:
//!     kind:u8 time:i64 size:u64 path title icon place    (each text: its length in four bytes, then it)
//!
//! When several questions wait only the last is answered.

const std = @import("std");
const os = @import("os");
const names = @import("names.zig");
const pool = @import("pool.zig");
const match = @import("match.zig");
const search = @import("search.zig");
const apps = @import("apps.zig");
const things = @import("things.zig");
const Picks = @import("picks.zig").Picks;
const sys = os.sys;
const linux = std.os.linux;

const most_rows = 64;
/// No request is near this long.
const longest = 65_536;

/// A `thing` is inside an app (things.zig).
pub const Kind = enum(u8) { app, folder, file, thing };
pub const Row = struct {
    score: i32,
    kind: Kind,
    time: i64 = 0,
    size: u64 = 0,
    path: []const u8,
    title: []const u8,
    icon: []const u8 = "",
    /// Where in its app a thing is.
    place: []const u8 = "",

    fn better(_: void, a: Row, b: Row) bool {
        if (a.score != b.score) return a.score > b.score;
        if (a.path.len != b.path.len) return a.path.len < b.path.len;
        return std.mem.lessThan(u8, a.path, b.path);
    }
};

/// Newer things first among those that fit as well.
fn fresh(now: i64, time: i64) i32 {
    const days = @divTrunc(now - time, 86_400);
    return if (days < 1) 40 else if (days < 7) 32 else if (days < 30) 22 else if (days < 180) 8 else 0;
}

fn base(path: []const u8) []const u8 {
    return path[if (std.mem.findScalarLast(u8, path, '/')) |i| i + 1 else 0..];
}

/// A file to look at itself.
const Look = struct {
    path: [:0]const u8,
    score: i32,
    there: bool = false,
    folder: bool = false,
    time: i64 = 0,
    size: u64 = 0,

    /// How many are done in one go.
    const many = 8;

    fn some(all: *const []Look, part: usize) void {
        for (all.*[part * many .. @min(all.len, (part + 1) * many)]) |*k| k.now();
    }
    fn now(k: *Look) void {
        var s: linux.Statx = undefined;
        _ = sys.check(linux.statx(linux.AT.FDCWD, k.path, linux.AT.SYMLINK_NOFOLLOW, .{ .TYPE = true, .MODE = true, .SIZE = true, .MTIME = true }, &s)) catch return;
        k.there = true;
        k.folder = s.mode & linux.S.IFMT == linux.S.IFDIR;
        k.time = s.mtime.sec;
        k.size = s.size;
    }
    /// Nothing when it is gone.
    fn row(k: *const Look, at: i64) ?Row {
        if (!k.there) return null;
        return .{ .score = k.score + fresh(at, k.time), .kind = if (k.folder) .folder else .file, .time = k.time, .size = k.size, .path = k.path, .title = base(k.path) };
    }
};

pub const Server = struct {
    gpa: std.mem.Allocator,
    apps: []const apps.App,
    things: []const things.Thing = &.{},
    picks: Picks,
    picks_path: []const u8 = "",

    const Asked = struct { a: std.mem.Allocator, rows: std.ArrayList(Row) = .empty, now: i64 };

    fn addFile(q: *Asked, path: []const u8, score: i32) !void {
        var k: Look = .{ .path = try q.a.dupeSentinel(u8, path, 0), .score = score };
        k.now();
        if (k.row(q.now)) |row| try q.rows.append(q.a, row);
    }

    fn addApp(q: *Asked, app: *const apps.App, score: i32) !void {
        try q.rows.append(q.a, .{ .score = score, .kind = .app, .path = app.path, .title = app.name, .icon = app.icon });
    }

    fn appAt(s: *const Server, path: []const u8) ?*const apps.App {
        for (s.apps) |*a| if (std.mem.eql(u8, a.path, path)) return a;
        return null;
    }

    fn addApps(s: *const Server, q: *Asked, w: *const match.Words, slips: bool) !void {
        for (s.apps) |*app| {
            const score = app.score(w, slips);
            if (score > 0) try addApp(q, app, score + if (s.picks.of(app.path)) |p| p.bonus(q.now) else 0);
        }
    }

    fn addThing(q: *Asked, x: *const things.Thing, score: i32) !void {
        try q.rows.append(q.a, .{ .score = score, .kind = .thing, .path = x.path, .title = x.name, .icon = x.app.icon, .place = if (x.place.len == 0) x.app.name else try q.a.print("{s} · {s}", .{ x.app.name, x.place }) });
    }
    fn thingAt(s: *const Server, path: []const u8) ?*const things.Thing {
        for (s.things) |*x| if (std.mem.eql(u8, x.path, path)) return x;
        return null;
    }
    /// Only the best few: one word can fit dozens of switches.
    fn addThings(s: *const Server, q: *Asked, w: *const match.Words, slips: bool) !void {
        const from = q.rows.items.len;
        for (s.things) |*x| {
            const score = x.score(w, slips);
            if (score > 0) try addThing(q, x, score + if (s.picks.of(x.path)) |p| p.bonus(q.now) else 0);
        }
        const mine = q.rows.items[from..];
        // Those as good as each other stay in the order the app has them in.
        std.mem.sort(Row, mine, {}, struct {
            fn less(_: void, x: Row, y: Row) bool {
                return x.score > y.score;
            }
        }.less);
        q.rows.shrinkRetainingCapacity(from + @min(mine.len, things.most));
    }

    /// The rows for what was typed, best first.
    pub fn answer(s: *const Server, a: std.mem.Allocator, n: ?*const search.Names, typed: []const u8, most: usize, now: i64) ![]const Row {
        const w: match.Words = try .of(a, typed);
        var q: Asked = .{ .a = a, .now = now };
        if (w.count == 0) {
            // Nothing is typed yet: what was opened last.
            for (s.picks.all.items) |*p| {
                if (q.rows.items.len == most) break;
                if (s.appAt(p.path)) |app| try addApp(&q, app, 0) else if (s.thingAt(p.path)) |x| try addThing(&q, x, 0) else if (!std.mem.endsWith(u8, p.path, ".desktop")) try addFile(&q, p.path, 0);
            }
            return q.rows.items;
        }
        try s.addApps(&q, &w, false);
        try s.addThings(&q, &w, false);
        if (n) |x| {
            const hits = try search.best(a, x, &w);
            const looks = try a.alloc(Look, hits.len);
            for (hits, looks) |h, *k| k.* = .{ .path = try x.l.path(a, x.l.folderOf(h.at()), x.l.nameAt(h.at())), .score = h.score() };
            // The disk may have to be asked for each of them.
            pool.each((looks.len + Look.many - 1) / Look.many, &looks, Look.some);
            for (looks) |*k| if (k.row(now)) |row| {
                try q.rows.append(a, row);
                if (s.picks.of(row.path)) |p| q.rows.items[q.rows.items.len - 1].score += p.bonus(now);
            };
        }
        // Something picked before may be too far down among the names, or not be among them at all.
        for (s.picks.all.items) |*p| {
            if (s.appAt(p.path) != null or s.thingAt(p.path) != null) continue;
            const name = base(p.path);
            const bits, const sum = match.places(name, &w);
            if (bits == 0) continue;
            const far, _ = match.places(p.path[0 .. p.path.len - name.len], &w);
            if (bits | far != w.bits()) continue;
            for (q.rows.items) |r| {
                if (std.mem.eql(u8, r.path, p.path)) break;
            } else try addFile(&q, p.path, search.worth(sum + @as(i32, @popCount(w.bits() & ~bits)) * match.above, w.count) + p.bonus(now) - 60);
        }
        if (q.rows.items.len == 0) {
            try s.addApps(&q, &w, true);
            try s.addThings(&q, &w, true);
        }
        std.sort.pdq(Row, q.rows.items, {}, Row.better);
        return q.rows.items[0..@min(most, q.rows.items.len)];
    }

    const Why = enum { ended, again };

    /// Answers with one file of names, until there is a new one or the window is gone.
    fn talk(s: *Server, l: ?*const search.Names, inbox: *std.ArrayList(u8)) !Why {
        var arena: std.heap.ArenaAllocator = .init(s.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        while (true) {
            // Everything that came in whole, first; of the questions only the last counts.
            defer _ = arena.reset(.retain_capacity);
            var question: ?[]const u8 = null;
            var again = false;
            var rest: []const u8 = inbox.items;
            while (rest.len >= 4) {
                const n = std.mem.readInt(u32, rest[0..4], .little);
                if (n == 0 or n > longest) return .ended;
                if (rest.len - 4 < n) break;
                const m = rest[4..][0..n];
                rest = rest[4 + n ..];
                switch (m[0]) {
                    'Q' => if (n >= 7) {
                        question = m[1..];
                    },
                    'P' => {
                        try s.picks.remember(m[1..], seconds());
                        // Search still works when it can't be kept.
                        os.private_file.replace(s.picks_path, try s.picks.text(a)) catch {};
                    },
                    'R' => again = true,
                    else => {},
                }
            }
            if (question) |q| {
                const t0 = sys.monoNs();
                const most = @min(std.mem.readInt(u16, q[4..6], .little), most_rows);
                const rows = try s.answer(a, l, q[6..], most, seconds());
                const out = try packedAnswer(a, q[0..4], rows, t0);
                sys.writeAll(1, out) catch return .ended;
            }
            inbox.replaceRangeAssumeCapacity(0, inbox.items.len - rest.len, "");
            if (again) return .again;
            try inbox.ensureUnusedCapacity(s.gpa, 8 << 10);
            const n = sys.read(0, inbox.unusedCapacitySlice()) catch |e| if (e == error.Interrupted) continue else 0;
            if (n == 0) return .ended;
            inbox.items.len += n;
        }
    }
};

fn packedAnswer(a: std.mem.Allocator, id: []const u8, rows: []const Row, since: u64) ![]const u8 {
    var all: std.Io.Writer.Allocating = try .initCapacity(a, 16 << 10);
    write(&all.writer, id, rows, since) catch return error.OutOfMemory;
    const out = all.written();
    std.mem.writeInt(u32, out[0..4], @intCast(out.len - 4), .little);
    return out;
}
fn write(o: *std.Io.Writer, id: []const u8, rows: []const Row, since: u64) !void {
    try o.writeAll("....A");
    try o.writeAll(id);
    try o.writeInt(u32, std.math.lossyCast(u32, (sys.monoNs() - since) / 1000), .little);
    try o.writeInt(u16, @intCast(rows.len), .little);
    for (rows) |r| {
        try o.writeByte(@backingInt(r.kind));
        try o.writeInt(i64, r.time, .little);
        try o.writeInt(u64, r.size, .little);
        for ([_][]const u8{ r.path, r.title, r.icon, r.place }) |t| {
            try o.writeInt(u32, @intCast(t.len), .little);
            try o.writeAll(t);
        }
    }
}

fn seconds() i64 {
    return @intCast(sys.wallNs() / std.time.ns_per_s);
}

pub fn serve(gpa: std.mem.Allocator, env: sys.Environ, file: [:0]const u8, picks_path: [:0]const u8) !void {
    // The apps stay for as long as it runs.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const old = os.private_file.readAlloc(a, picks_path, 4 << 20, null) catch "";
    var s: Server = .{ .gpa = gpa, .apps = try apps.read(gpa, a, env), .picks = try .parse(gpa, old), .picks_path = picks_path };
    defer s.picks.deinit();
    s.things = try things.read(a, env, s.apps);
    var inbox: std.ArrayList(u8) = .empty;
    defer inbox.deinit(gpa);
    while (true) {
        var own: std.heap.ArenaAllocator = .init(gpa);
        defer own.deinit();
        const b = names.mapped(file);
        defer sys.unmap(@constCast(b));
        const n: ?search.Names = try .of(own.allocator(), b);
        if (try s.talk(if (n) |*x| x else null, &inbox) == .ended) return;
    }
}
