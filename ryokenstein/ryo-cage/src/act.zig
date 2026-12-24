//! Pretend hands, for a screen in memory: a file says when the mouse goes where, which keys are
//! pressed, and when to take a picture. So real apps and the real card can be tried unseen. Each
//! line is a time in seconds and what to do:
//!
//!     1.0  move 400 300        the mouse goes there, in units
//!     1.1  glide 800 300 0.5   … there in half a second, a step for each picture
//!     1.6  push 30 -10         the hand moves it so far, as a real one does: games hear that too
//!     1.7  press left          press, release, click, twice: left, right, middle
//!     2.0  down meta           down, up, tap: a key's name or the kernel's number
//!     2.0  wheel -3            so many notches, up is less than 0
//!     2.1  picture /out/a.png  the screen as it is
//!     2.2  film /out/f 0.4     every picture for so long, half as large, as PPM; the names say when

const std = @import("std");
const Allocator = std.mem.Allocator;
const Server = @import("server.zig").Server;

const ns = std.time.ns_per_s;

const Do = union(enum) {
    move: [2]f64,
    push: [2]f64,
    glide: struct { to: [2]f64, over: u64 },
    button: struct { code: u32, down: bool },
    key: struct { code: u32, down: bool },
    wheel: f64,
    picture: []const u8,
    film: struct { name: []const u8, over: u64 },
};

const Step = struct { at: u64, what: Do };

pub const Script = struct {
    /// Owned; the names in `steps` point into it.
    text: []const u8,
    steps: []const Step,
    next: usize = 0,
    glide: ?struct { from: [2]f64, to: [2]f64, start: u64, over: u64 } = null,
    film: ?struct { name: []const u8, until: u64 } = null,
    /// The pictures it took, those of a film half as wide and high. They are written at the end:
    /// writing one takes much longer than a picture lasts.
    shots: std.ArrayList(Shot) = .empty,

    /// One of a film has the time it was taken.
    pub const Shot = struct { name: []const u8, at: ?u64, width: u32, height: u32, pixels: []u32 };

    /// Reads it. `text` must come from `gpa` and is taken, also on an error. `Bad`: `line` says where.
    pub fn read(gpa: Allocator, text: []const u8, line: *usize) error{ OutOfMemory, Bad }!Script {
        errdefer gpa.free(text);
        var steps: std.ArrayList(Step) = .empty;
        errdefer steps.deinit(gpa);
        var lines = std.mem.splitScalar(u8, text, '\n');
        line.* = 0;
        var last: u64 = 0;
        while (lines.next()) |all| {
            line.* += 1;
            const cut = if (std.mem.findScalar(u8, all, '#')) |i| all[0..i] else all;
            var words = std.mem.tokenizeAny(u8, cut, " \t\r");
            const at = nanos(words.next() orelse continue) orelse return error.Bad;
            if (at < last) return error.Bad;
            last = at;
            const verb = words.next() orelse return error.Bad;
            var both: ?Do = null;
            const what: Do = if (is(verb, "move")) .{
                .move = .{ number(words.next()) orelse return error.Bad, number(words.next()) orelse return error.Bad },
            } else if (is(verb, "push")) .{
                .push = .{ number(words.next()) orelse return error.Bad, number(words.next()) orelse return error.Bad },
            } else if (is(verb, "glide")) .{ .glide = .{
                .to = .{ number(words.next()) orelse return error.Bad, number(words.next()) orelse return error.Bad },
                .over = nanos(words.next() orelse return error.Bad) orelse return error.Bad,
            } } else if (is(verb, "picture")) .{
                .picture = words.next() orelse return error.Bad,
            } else if (is(verb, "wheel")) .{
                .wheel = number(words.next()) orelse return error.Bad,
            } else if (is(verb, "film")) .{ .film = .{
                .name = words.next() orelse return error.Bad,
                .over = nanos(words.next() orelse return error.Bad) orelse return error.Bad,
            } } else hand: {
                const name = words.next() orelse return error.Bad;
                const mouse = std.meta.stringToEnum(enum { press, release, click, twice }, verb);
                if (mouse) |how| {
                    const code: u32 = if (is(name, "left")) 0x110 else if (is(name, "right")) 0x111 else if (is(name, "middle")) 0x112 else return error.Bad;
                    if (how == .click or how == .twice) both = .{ .button = .{ .code = code, .down = false } };
                    if (how == .twice) for ([_]bool{ true, false }) |down| try steps.append(gpa, .{ .at = at, .what = .{ .button = .{ .code = code, .down = down } } });
                    break :hand .{ .button = .{ .code = code, .down = how != .release } };
                }
                const how = std.meta.stringToEnum(enum { down, up, tap }, verb) orelse return error.Bad;
                const code = keyOf(name) orelse return error.Bad;
                if (how == .tap) both = .{ .key = .{ .code = code, .down = false } };
                break :hand .{ .key = .{ .code = code, .down = how != .up } };
            };
            if (words.next() != null) return error.Bad;
            try steps.append(gpa, .{ .at = at, .what = what });
            if (both) |second| try steps.append(gpa, .{ .at = at, .what = second });
        }
        return .{ .text = text, .steps = try steps.toOwnedSlice(gpa) };
    }

    pub fn deinit(s: *Script, gpa: Allocator) void {
        for (s.shots.items) |shot| gpa.free(shot.pixels);
        s.shots.deinit(gpa);
        gpa.free(s.steps);
        gpa.free(s.text);
    }

    /// Does what is due `since` the start, in nanoseconds. A picture that is wanted comes back; call
    /// again until none does.
    pub fn work(s: *Script, v: *Server, since: u64) ?[]const u8 {
        if (s.glide) |g| {
            const much = @min(1, @as(f64, @floatFromInt(since - g.start)) / @as(f64, @floatFromInt(g.over)));
            put(v, .{ g.from[0] + (g.to[0] - g.from[0]) * much, g.from[1] + (g.to[1] - g.from[1]) * much });
            if (much == 1) s.glide = null;
        }
        while (s.next < s.steps.len and s.steps[s.next].at <= since) {
            const step = s.steps[s.next];
            s.next += 1;
            switch (step.what) {
                .move => |to| put(v, to),
                .push => |by| v.movePointer(v.time, by),
                .glide => |g| s.glide = .{ .from = v.pointerUnits(), .to = g.to, .start = since, .over = @max(1, g.over) },
                .button => |b| v.focus.button(v, v.time, b.code, b.down),
                .key => |k| v.focus.key(v, v.time, k.code, k.down),
                .wheel => |n| v.scroll(v.time, .{ .source = .wheel, .axes = .{ null, .{ .value = n * 15, .v120 = @trunc(n * 120) } } }),
                .picture => |name| return name,
                .film => |f| s.film = .{ .name = f.name, .until = since + f.over },
            }
        }
        return null;
    }

    /// A picture was drawn; it is kept if a film is wanted.
    pub fn frame(s: *Script, gpa: Allocator, v: *const Server, since: u64) !void {
        const f = s.film orelse return;
        if (since > f.until) {
            s.film = null;
            return;
        }
        const screen = &v.screen;
        const all = try see(gpa, v);
        defer gpa.free(all);
        const w = screen.width / 2;
        const h = screen.height / 2;
        const pixels = try gpa.alloc(u32, w * h);
        errdefer gpa.free(pixels);
        for (0..h) |y| for (0..w) |x| {
            var sum: [3]u32 = @splat(0);
            for ([_]usize{ 0, 1, screen.width, screen.width + 1 }) |i| {
                const pixel = all[2 * y * screen.width + 2 * x + i];
                for (&sum, [_]u5{ 16, 8, 0 }) |*n, shift| n.* += pixel >> shift & 0xff;
            }
            pixels[y * w + x] = 0xff000000 | sum[0] / 4 << 16 | sum[1] / 4 << 8 | sum[2] / 4;
        };
        try s.shots.append(gpa, .{ .name = f.name, .at = since, .width = w, .height = h, .pixels = pixels });
    }

    /// Keeps the screen as it is now under `name`, which must be one that `work` gave.
    pub fn keep(s: *Script, gpa: Allocator, v: *const Server, name: []const u8) !void {
        const pixels = try see(gpa, v);
        errdefer gpa.free(pixels);
        try s.shots.append(gpa, .{ .name = name, .at = null, .width = v.screen.width, .height = v.screen.height, .pixels = pixels });
    }

    /// When `work` must be called next, since the start.
    pub fn due(s: *const Script, since: u64, period: u64) ?u64 {
        if (s.glide != null) return since + period;
        return if (s.next < s.steps.len) s.steps[s.next].at else null;
    }

    fn put(v: *Server, to: [2]f64) void {
        const per = @as(f64, @floatFromInt(v.screen.scale)) / 120;
        v.setPointer(v.time, .{ to[0] * per, to[1] * per });
    }
};

/// The screen as it is. The caller frees it.
pub fn see(gpa: Allocator, v: *const Server) ![]u32 {
    return if (v.screen.card) |card| card.read(gpa) else gpa.dupe(u32, v.screen.painter.pixels);
}

fn is(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

fn number(text: ?[]const u8) ?f64 {
    const n = std.fmt.parseFloat(f64, text orelse return null) catch return null;
    return if (@abs(n) < 1e6) n else null;
}

fn nanos(text: []const u8) ?u64 {
    const n = number(text) orelse return null;
    return if (n >= 0) @intFromFloat(n * ns) else null;
}

fn keyOf(name: []const u8) ?u32 {
    const rows = [_]struct { []const u8, u32 }{ .{ "1234567890", 2 }, .{ "qwertyuiop", 16 }, .{ "asdfghjkl", 30 }, .{ "zxcvbnm", 44 } };
    if (name.len == 1) for (rows) |row| if (std.mem.findScalar(u8, row[0], name[0])) |i| return row[1] + @as(u32, @intCast(i));
    const Key = enum(u32) { esc = 1, backspace = 14, tab = 15, enter = 28, ctrl = 29, shift = 42, alt = 56, space = 57, f4 = 62, up = 103, left = 105, right = 106, down = 108, page_up = 104, page_down = 109, meta = 125 };
    if (std.meta.stringToEnum(Key, name)) |k| return @backingInt(k);
    const n = std.fmt.parseInt(u32, name, 10) catch return null;
    return if (n >= 10 and n < 0x100) n else null;
}

test "a script is read, and mistakes are found" {
    const gpa = std.testing.allocator;
    var line: usize = 0;
    var s: Script = try .read(gpa, try gpa.dupe(u8, "# hello\n0.5 move 1 2\n\n1 twice left # two\n1 tap q\n2 wheel -1\n2.5 film /x 0.1\n"), &line);
    defer s.deinit(gpa);
    try std.testing.expectEqual(@as(usize, 9), s.steps.len);
    try std.testing.expectEqual(@as(u64, ns / 2), s.steps[0].at);
    try std.testing.expectEqual(@as(u32, 16), s.steps[5].what.key.code);
    try std.testing.expect(!s.steps[6].what.key.down);
    for ([_][]const u8{ "1", "x move 1 2", "1 move 1", "1 move 1 2 3", "2 tap q\n1 tap q", "1 tap qq", "1 press up", "1 jump 3", "1 move nan 2", "-1 tap q" }) |bad| {
        try std.testing.expectError(error.Bad, Script.read(gpa, try gpa.dupe(u8, bad), &line));
        try std.testing.expect(line >= 1);
    }
}
