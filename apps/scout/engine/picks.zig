//! What was opened from Search before: it comes first the next time.

const std = @import("std");

const most = 300;

pub const Pick = struct {
    count: u64,
    /// Seconds since 1970.
    last: i64,
    path: []const u8,

    /// What it adds that something was picked before: more the more often and the more recently.
    pub fn bonus(p: *const Pick, now: i64) i32 {
        const days = @divTrunc(@max(0, now - p.last), 86_400);
        const fresh: i32 = if (days < 1) 80 else if (days < 7) 60 else if (days < 30) 35 else 10;
        return 60 + @as(i32, @intCast(@min(p.count, 10))) * 12 + fresh;
    }
};

pub const Picks = struct {
    gpa: std.mem.Allocator,
    all: std.ArrayList(Pick) = .empty,

    pub fn deinit(s: *Picks) void {
        for (s.all.items) |p| s.gpa.free(p.path);
        s.all.deinit(s.gpa);
    }

    pub fn parse(gpa: std.mem.Allocator, given: []const u8) !Picks {
        var s: Picks = .{ .gpa = gpa };
        errdefer s.deinit();
        var lines = std.mem.splitScalar(u8, given, '\n');
        while (lines.next()) |line| {
            if (s.all.items.len == most) break;
            const a, const more = std.mem.cutScalar(u8, line, ' ') orelse continue;
            const b, const path = std.mem.cutScalar(u8, more, ' ') orelse continue;
            if (path.len == 0 or path[0] != '/') continue;
            const count = whole(a);
            const last = whole(b);
            if (count == 0 or count >= 1_000_000 or last >= 100_000_000_000) continue;
            try s.add(s.all.items.len, .{ .count = count, .last = @intCast(last), .path = path });
        }
        return s;
    }

    fn add(s: *Picks, at: usize, p: Pick) !void {
        try s.all.ensureUnusedCapacity(s.gpa, 1);
        s.all.insertAssumeCapacity(at, .{ .count = p.count, .last = p.last, .path = try s.gpa.dupe(u8, p.path) });
    }

    pub fn text(s: *const Picks, a: std.mem.Allocator) ![]const u8 {
        var w: std.Io.Writer.Allocating = .init(a);
        for (s.all.items) |p| w.writer.print("{d} {d} {s}\n", .{ p.count, p.last, p.path }) catch return error.OutOfMemory;
        return w.written();
    }

    /// Remembers that `path` was opened at `now`. The newest is first.
    pub fn remember(s: *Picks, path: []const u8, now: i64) !void {
        if (path.len == 0 or path[0] != '/' or std.mem.findScalar(u8, path, '\n') != null) return;
        var count: u64 = 1;
        var i: usize = 0;
        while (i < s.all.items.len) {
            if (std.mem.eql(u8, s.all.items[i].path, path)) {
                const p = s.all.orderedRemove(i);
                count = p.count + 1;
                s.gpa.free(p.path);
            } else i += 1;
        }
        if (s.all.items.len == most) s.gpa.free(s.all.pop().?.path);
        try s.add(0, .{ .count = count, .last = now, .path = path });
    }

    pub fn of(s: *const Picks, path: []const u8) ?*const Pick {
        for (s.all.items) |*p| if (std.mem.eql(u8, p.path, path)) return p;
        return null;
    }
};

/// A number written in digits; 0 for anything else.
fn whole(t: []const u8) u64 {
    if (t.len > 15) return 0;
    for (t) |c| if (!std.ascii.isDigit(c)) return 0;
    return std.fmt.parseInt(u64, t, 10) catch 0;
}
