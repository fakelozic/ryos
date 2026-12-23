//! What tally keeps when it is closed: the answered sums, the sum being typed (with Deg or Rad),
//! the look, the keys and the zoom. One small text file, `$XDG_DATA_HOME/tally/tally.txt`, replaced whole
//! (`zui.os.private_file.replace`: a power cut leaves the old file or the new one, never half).
//! It is the phone calculator's file (zroid-tools/apps/calculator/src/history.zig) with the
//! PC's settings.
//!
//! The file, line by line:
//!
//!     tally 1
//!     look quiet            quiet | dot | glow
//!     mode system           system | dark | light
//!     keys basic            basic | science
//!     angle deg             deg | rad
//!     zoom 1                0.5 to 3
//!     done 0                1: the sum is an answer = just gave
//!     sum 12+#3.5;          the tokens (see `writeTokens`)
//!     e 1765704000000 42 6×7
//!
//! An `e` line is one answered sum: when (wall-clock ms), its value (Zig's shortest exact
//! decimal, so it reads back to the same f64), then the sum as it was shown. A line that doesn't
//! read is skipped; a file from a newer version is not read at all.

const std = @import("std");
const zui = @import("zui");
const engine = @import("engine.zig");
const theme = @import("theme.zig");

const sys = zui.os.sys;

/// The most sums kept: the oldest go first.
pub const max_entries = 500;
/// The longest sum kept, in bytes (a longer one is cut to this).
pub const max_sum = 512;
/// The largest file read.
const max_file = 2 << 20;
/// The file's name in the folder.
pub const file_name = "tally.txt";
const header = "tally 1";

pub const Mode = enum { system, dark, light };

/// Which keys show, as KCalc's modes: the twenty everyday ones, or those and the fifteen
/// science keys to their left.
pub const Keys = enum { basic, science };

pub const Settings = struct {
    look: theme.Look = .quiet,
    mode: Mode = .system,
    keys: Keys = .basic,
    /// How much bigger than designed the window shows (Ctrl + and −).
    zoom: f32 = 1,
};

/// The zoom's steps, as a browser's.
pub const zooms = [_]f32{ 0.8, 0.9, 1, 1.1, 1.15, 1.25, 1.5, 1.75, 2 };

pub const Entry = struct {
    /// The sum as it was shown; owned by the history.
    sum: []u8,
    value: f64,
    /// Wall-clock ms since 1970.
    ms: i64,
};

pub const History = struct {
    gpa: std.mem.Allocator,
    entries: std.ArrayList(Entry) = .empty,

    pub fn init(gpa: std.mem.Allocator) History {
        return .{ .gpa = gpa };
    }

    pub fn deinit(h: *History) void {
        h.clear();
        h.entries.deinit(h.gpa);
    }

    pub fn items(h: *const History) []const Entry {
        return h.entries.items;
    }

    /// Adds an answered sum, dropping the oldest past `max_entries`.
    pub fn add(h: *History, sum: []const u8, value: f64, ms: i64) error{OutOfMemory}!void {
        const kept = try h.gpa.dupe(u8, zui.text.graphemePrefix(sum, max_sum));
        errdefer h.gpa.free(kept);
        if (h.entries.items.len == max_entries) {
            h.gpa.free(h.entries.items[0].sum);
            _ = h.entries.orderedRemove(0);
        }
        try h.entries.append(h.gpa, .{ .sum = kept, .value = value, .ms = ms });
    }

    /// Empties it.
    pub fn clear(h: *History) void {
        for (h.entries.items) |e| h.gpa.free(e.sum);
        h.entries.clearRetainingCapacity();
    }

    /// Hands every sum over to `into` (emptied first) and leaves this one empty: for clearing
    /// with an undo.
    pub fn moveTo(h: *History, into: *History) void {
        into.clear();
        std.mem.swap(std.ArrayList(Entry), &h.entries, &into.entries);
    }

    /// Takes every sum of `older` back, before the ones added since, oldest first, and leaves
    /// `older` empty: for the undo of a clear. Past `max_entries` the oldest go. Out of memory,
    /// nothing changes.
    pub fn putBefore(h: *History, older: *History) error{OutOfMemory}!void {
        // One allocator for both: the same vtable (`ptr` is undefined in `std.heap.c_allocator`,
        // and comparing undefined values can come out false in a release build).
        std.debug.assert(h.gpa.vtable == older.gpa.vtable);
        try older.entries.appendSlice(older.gpa, h.entries.items);
        // The sums are `older`'s now.
        h.entries.clearRetainingCapacity();
        std.mem.swap(std.ArrayList(Entry), &h.entries, &older.entries);
        const extra = h.entries.items.len -| max_entries;
        if (extra == 0) return;
        for (h.entries.items[0..extra]) |e| h.gpa.free(e.sum);
        const kept = h.entries.items.len - extra;
        std.mem.copyForwards(Entry, h.entries.items[0..kept], h.entries.items[extra..]);
        h.entries.shrinkRetainingCapacity(kept);
    }
};

/// Everything kept.
pub const Saved = struct {
    settings: Settings = .{},
    calc: engine.Calc = .{},
};

/// Where the file is: `$XDG_DATA_HOME/tally`, else `~/.local/share/tally`. Null without either.
pub fn folder(env: sys.Environ) ?sys.Path {
    return sys.appFolder(env, "XDG_DATA_HOME", ".local/share", "tally") catch null;
}

fn pathIn(dir: []const u8, buf: []u8) ?[]const u8 {
    return std.fmt.bufPrint(buf, "{s}/{s}", .{ dir, file_name }) catch null;
}

/// Reads what was kept in `dir` into `saved` and `hist`. Nothing there, or a file that doesn't
/// read, leaves them as they are.
pub fn load(gpa: std.mem.Allocator, dir: []const u8, saved: *Saved, hist: *History) void {
    _ = loadSeen(gpa, dir, saved, hist);
}

/// `load`, and the `hashOf` of the bytes read; null when there was no file to read.
pub fn loadSeen(gpa: std.mem.Allocator, dir: []const u8, saved: *Saved, hist: *History) ?u64 {
    const bytes = readIn(gpa, dir) orelse return null;
    defer gpa.free(bytes);
    parse(bytes, saved, hist);
    return hashOf(bytes);
}

/// The file in `dir`, as it is now; the caller frees it. Null when it isn't there or doesn't
/// read.
pub fn readIn(gpa: std.mem.Allocator, dir: []const u8) ?[]u8 {
    if (dir.len == 0) return null;
    var buf: [4096]u8 = undefined;
    const path = sys.Path.from(pathIn(dir, &buf) orelse return null) catch return null;
    return zui.os.private_file.readAlloc(gpa, path.z(), max_file, null) catch |err| {
        if (err != error.NotFound) std.log.warn("tally: history not read: {s}", .{sys.describe(err)});
        return null;
    };
}

/// What tells one version of the file from another: two windows sharing it know their own
/// saves by it (`shared.zig`).
pub fn hashOf(bytes: []const u8) u64 {
    return std.hash.Wyhash.hash(0, bytes);
}

/// Whether `bytes` is a file this version reads: `parse` leaves everything as it was otherwise.
pub fn readable(bytes: []const u8) bool {
    const first = std.mem.cutScalar(u8, bytes, '\n') orelse return std.mem.eql(u8, bytes, header);
    return std.mem.eql(u8, first[0], header);
}

/// Reads the file's text.
pub fn parse(bytes: []const u8, saved: *Saved, hist: *History) void {
    var lines = std.mem.splitScalar(u8, bytes, '\n');
    if (!std.mem.eql(u8, lines.first(), header)) return;
    while (lines.next()) |line| {
        const word, const rest = cut(line);
        if (std.mem.eql(u8, word, "look")) {
            saved.settings.look = std.meta.stringToEnum(theme.Look, rest) orelse saved.settings.look;
        } else if (std.mem.eql(u8, word, "mode")) {
            saved.settings.mode = std.meta.stringToEnum(Mode, rest) orelse saved.settings.mode;
        } else if (std.mem.eql(u8, word, "keys")) {
            saved.settings.keys = std.meta.stringToEnum(Keys, rest) orelse saved.settings.keys;
        } else if (std.mem.eql(u8, word, "angle")) {
            saved.calc.angle = std.meta.stringToEnum(engine.Angle, rest) orelse saved.calc.angle;
        } else if (std.mem.eql(u8, word, "zoom")) {
            const z = std.fmt.parseFloat(f32, rest) catch continue;
            if (z >= zooms[0] and z <= zooms[zooms.len - 1]) saved.settings.zoom = z;
        } else if (std.mem.eql(u8, word, "done")) {
            saved.calc.done = std.mem.eql(u8, rest, "1");
        } else if (std.mem.eql(u8, word, "sum")) {
            saved.calc.len = readTokens(rest, &saved.calc.tokens) orelse 0;
        } else if (std.mem.eql(u8, word, "e")) {
            const when, const after = cut(rest);
            const value, const sum = cut(after);
            const ms = std.fmt.parseInt(i64, when, 10) catch continue;
            const v = std.fmt.parseFloat(f64, value) catch continue;
            if (!std.math.isFinite(v) or sum.len == 0) continue;
            hist.add(sum, v, ms) catch return;
        }
    }
    // An answer is a single number; anything else isn't one.
    if (saved.calc.done and !(saved.calc.len == 1 and saved.calc.tokens[0] == .num)) saved.calc.done = false;
}

fn cut(line: []const u8) struct { []const u8, []const u8 } {
    const i = std.mem.indexOfScalar(u8, line, ' ') orelse return .{ line, "" };
    return .{ line[0..i], line[i + 1 ..] };
}

/// Writes the file's text into `out`.
pub fn write(out: *std.Io.Writer, saved: *const Saved, hist: *const History) std.Io.Writer.Error!void {
    try out.print("{s}\nlook {t}\nmode {t}\nkeys {t}\nangle {t}\nzoom {d}\ndone {d}\nsum ", .{
        header,
        saved.settings.look,
        saved.settings.mode,
        saved.settings.keys,
        saved.calc.angle,
        saved.settings.zoom,
        @intFromBool(saved.calc.done),
    });
    try writeTokens(out, saved.calc.sum());
    try out.writeByte('\n');
    for (hist.items()) |e| {
        try out.print("e {d} {d} ", .{ e.ms, e.value });
        // A sum is one line.
        for (e.sum) |b| try out.writeByte(if (b == '\n') ' ' else b);
        try out.writeByte('\n');
    }
}

/// Keeps everything in `dir` (made if it isn't there), replacing the file whole.
pub fn save(gpa: std.mem.Allocator, dir: []const u8, saved: *const Saved, hist: *const History) void {
    _ = saveSeen(gpa, dir, saved, hist);
}

/// `save`, and the `hashOf` of the bytes written; null when nothing was.
pub fn saveSeen(gpa: std.mem.Allocator, dir: []const u8, saved: *const Saved, hist: *const History) ?u64 {
    if (dir.len == 0) return null;
    var w: std.Io.Writer.Allocating = .init(gpa);
    defer w.deinit();
    write(&w.writer, saved, hist) catch {
        std.log.warn("tally: out of memory saving", .{});
        return null;
    };
    sys.makePath(dir, 0o700) catch |err| {
        std.log.warn("tally: history not saved: {s}", .{sys.describe(err)});
        return null;
    };
    var buf: [4096]u8 = undefined;
    const path = pathIn(dir, &buf) orelse return null;
    zui.os.private_file.replace(path, w.written()) catch |err| {
        std.log.warn("tally: history not saved: {s}", .{sys.describe(err)});
        return null;
    };
    return hashOf(w.written());
}

/// Tokens as text: digits and '.' as they are, + - * / ^ % ! ( ) for the operators and brackets,
/// `m` for mod, `s` √(, `S` sin(, `C` cos(, `T` tan(, `L` ln(, `G` log(, `p` π, `E` e, and a
/// whole number as `#value;`.
pub fn writeTokens(out: *std.Io.Writer, tokens: []const engine.Token) std.Io.Writer.Error!void {
    for (tokens) |t| switch (t) {
        .digit => |d| try out.writeByte(d),
        .op => |o| try out.writeByte(switch (o) {
            .add => '+',
            .sub => '-',
            .mul => '*',
            .div => '/',
            .pow => '^',
            .mod => 'm',
        }),
        .pct => try out.writeByte('%'),
        .fact => try out.writeByte('!'),
        .open => try out.writeByte('('),
        .close => try out.writeByte(')'),
        .func => |f| try out.writeByte(switch (f) {
            .sqrt => 's',
            .sin => 'S',
            .cos => 'C',
            .tan => 'T',
            .ln => 'L',
            .log => 'G',
        }),
        .pi => try out.writeByte('p'),
        .e => try out.writeByte('E'),
        .num => |v| try out.print("#{d};", .{v}),
    };
}

/// Reads `writeTokens`' text; null if it doesn't read or is too long.
pub fn readTokens(s: []const u8, out: *[engine.max_tokens]engine.Token) ?usize {
    var n: usize = 0;
    var i: usize = 0;
    while (i < s.len) : (n += 1) {
        if (n == out.len) return null;
        const b = s[i];
        i += 1;
        out[n] = switch (b) {
            '0'...'9', '.' => .{ .digit = b },
            '+' => .{ .op = .add },
            '-' => .{ .op = .sub },
            '*' => .{ .op = .mul },
            '/' => .{ .op = .div },
            '^' => .{ .op = .pow },
            'm' => .{ .op = .mod },
            '%' => .pct,
            '!' => .fact,
            '(' => .open,
            ')' => .close,
            's' => .{ .func = .sqrt },
            'S' => .{ .func = .sin },
            'C' => .{ .func = .cos },
            'T' => .{ .func = .tan },
            'L' => .{ .func = .ln },
            'G' => .{ .func = .log },
            'p' => .pi,
            'E' => .e,
            '#' => blk: {
                const end = std.mem.indexOfScalarPos(u8, s, i, ';') orelse return null;
                const v = std.fmt.parseFloat(f64, s[i..end]) catch return null;
                if (!std.math.isFinite(v)) return null;
                i = end + 1;
                break :blk .{ .num = v };
            },
            else => return null,
        };
    }
    return n;
}

// ── days ─────────────────────────────────────────────────────────────────────────────────────

/// glibc's `struct tm` on 64-bit Linux.
const Tm = extern struct {
    sec: c_int,
    min: c_int,
    hour: c_int,
    mday: c_int,
    mon: c_int,
    year: c_int,
    wday: c_int,
    yday: c_int,
    isdst: c_int,
    gmtoff: c_long,
    zone: ?[*:0]const u8,
};
extern "c" fn localtime_r(t: *const i64, out: *Tm) ?*Tm;

/// The local calendar day of a wall-clock time, as a number that goes up by one a day, and its
/// day of the month and month (0–11).
pub const Day = struct {
    n: i64,
    mday: u8,
    mon: u8,

    /// Days already asked for. The C library reads the time zone's rules anew for each time, a
    /// microsecond or so, and the history's length needs the day of every sum in every frame.
    /// A quarter of an hour is always within one day, and clocks change only between two.
    const Known = struct { quarter: i32 = 0, day: i32 = 0, mday: u8 = 0, mon: u8 = 0 };
    threadlocal var known: [512]Known = @splat(.{});

    pub fn of(ms: i64) Day {
        const quarter = std.math.cast(i32, @divFloor(ms, 15 * std.time.ms_per_min)) orelse return ask(ms);
        const k = &known[@as(u32, @bitCast(quarter)) % known.len];
        // An unused place says quarter 0, the first of 1970: that one is always asked.
        if (k.quarter == quarter and quarter != 0) return .{ .n = k.day, .mday = k.mday, .mon = k.mon };
        const d = ask(ms);
        k.* = .{ .quarter = quarter, .day = @intCast(d.n), .mday = d.mday, .mon = d.mon };
        return d;
    }

    fn ask(ms: i64) Day {
        const s: i64 = @divFloor(ms, 1000);
        var tm: Tm = undefined;
        if (localtime_r(&s, &tm) == null) return .{ .n = @divFloor(s, 86400), .mday = 1, .mon = 0 };
        return .{
            .n = @divFloor(s + tm.gmtoff, 86400),
            .mday = @intCast(std.math.clamp(tm.mday, 1, 31)),
            .mon = @intCast(std.math.clamp(tm.mon, 0, 11)),
        };
    }

    const months = [_][]const u8{ "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" };

    /// "TODAY", "YESTERDAY" or "14 DEC", as the header over its sums (they are shown in capitals).
    pub fn name(d: Day, today: Day, buf: *[16]u8) []const u8 {
        if (d.n == today.n) return "TODAY";
        if (d.n == today.n - 1) return "YESTERDAY";
        const m = months[d.mon];
        return std.fmt.bufPrint(buf, "{d} {c}{c}{c}", .{
            d.mday, std.ascii.toUpper(m[0]), std.ascii.toUpper(m[1]), std.ascii.toUpper(m[2]),
        }) catch "";
    }
};

/// Now, wall-clock ms since 1970.
pub fn nowMs() i64 {
    return @intCast(sys.wallNs() / std.time.ns_per_ms);
}

// ── tests ────────────────────────────────────────────────────────────────────────────────────

const testing = std.testing;

test "a day remembered is the day asked for, across years and changes of the clock" {
    var prng: std.Random.DefaultPrng = .init(20261223);
    const r = prng.random();
    for (0..4000) |i| {
        // Steps of minutes to months from 2020 on, and some before 1970.
        const ms: i64 = if (i % 50 == 0) -r.intRangeAtMost(i64, 1, 1 << 40) else 1577836800000 + r.intRangeAtMost(i64, 0, 1 << 38);
        for ([_]i64{ ms, ms + 60_000, ms + 86_400_000, ms }) |at| try testing.expectEqual(Day.ask(at), Day.of(at));
    }
    try testing.expectEqual(Day.ask(5), Day.of(5));
}

test "the file reads back as it was written" {
    var hist: History = .init(testing.allocator);
    defer hist.deinit();
    try hist.add("6×7", 42, 1765704000000);
    try hist.add("7 mod 3", 1.0 / 3.0, 1765704000001);
    var saved: Saved = .{ .settings = .{ .look = .dot, .mode = .light, .keys = .science, .zoom = 1.25 } };
    saved.calc.angle = .rad;
    for ([_]engine.Token{ .{ .digit = '1' }, .{ .op = .mod }, .{ .num = 0.1 + 0.2 }, .{ .func = .sin }, .pi, .pct, .fact, .e, .{ .func = .log }, .close }) |t| {
        saved.calc.tokens[saved.calc.len] = t;
        saved.calc.len += 1;
    }

    var w: std.Io.Writer.Allocating = .init(testing.allocator);
    defer w.deinit();
    try write(&w.writer, &saved, &hist);

    var back_hist: History = .init(testing.allocator);
    defer back_hist.deinit();
    var back: Saved = .{};
    parse(w.written(), &back, &back_hist);
    try testing.expectEqual(saved.settings, back.settings);
    try testing.expectEqual(engine.Angle.rad, back.calc.angle);
    try testing.expectEqualSlices(engine.Token, saved.calc.sum(), back.calc.sum());
    try testing.expectEqual(@as(usize, 2), back_hist.items().len);
    try testing.expectEqualStrings("7 mod 3", back_hist.items()[1].sum);
    // Exactly the same number, not one close to it.
    try testing.expectEqual(1.0 / 3.0, back_hist.items()[1].value);
    try testing.expectEqual(@as(i64, 1765704000001), back_hist.items()[1].ms);
}

test "a broken line is skipped, a newer file isn't read" {
    var hist: History = .init(testing.allocator);
    defer hist.deinit();
    var saved: Saved = .{};
    parse("tally 1\nlook glass\nzoom 40\ne x 1 2\ne 5 nan 1\ne 5 2 1+1\nsum 1+#oops\n", &saved, &hist);
    try testing.expectEqual(theme.Look.quiet, saved.settings.look);
    try testing.expectEqual(@as(f32, 1), saved.settings.zoom);
    try testing.expectEqual(@as(usize, 1), hist.items().len);
    try testing.expectEqual(@as(usize, 0), saved.calc.len);

    parse("tally 2\nlook dot\n", &saved, &hist);
    try testing.expectEqual(theme.Look.quiet, saved.settings.look);
}

test "the oldest sums go past the limit, and clearing can be undone" {
    var hist: History = .init(testing.allocator);
    defer hist.deinit();
    for (0..max_entries + 3) |i| try hist.add("1+1", @floatFromInt(i), 0);
    try testing.expectEqual(@as(usize, max_entries), hist.items().len);
    try testing.expectEqual(@as(f64, 3), hist.items()[0].value);

    var undo: History = .init(testing.allocator);
    defer undo.deinit();
    hist.moveTo(&undo);
    try testing.expectEqual(@as(usize, 0), hist.items().len);
    try hist.putBefore(&undo);
    try testing.expectEqual(@as(usize, max_entries), hist.items().len);
    try testing.expectEqual(@as(usize, 0), undo.items().len);
}

test "the undo puts the cleared sums back before the ones added since" {
    var hist: History = .init(testing.allocator);
    defer hist.deinit();
    var undo: History = .init(testing.allocator);
    defer undo.deinit();
    try hist.add("2+3", 5, 1);
    hist.moveTo(&undo);
    try hist.add("4+5", 9, 2);
    try hist.putBefore(&undo);
    try testing.expectEqual(@as(usize, 2), hist.items().len);
    try testing.expectEqual(@as(f64, 5), hist.items()[0].value);
    try testing.expectEqual(@as(f64, 9), hist.items()[1].value);
    try testing.expectEqualStrings("4+5", hist.items()[1].sum);
    try testing.expectEqual(@as(usize, 0), undo.items().len);

    // Past the limit, the oldest cleared ones go; every sum added since stays.
    for (0..max_entries) |i| try undo.add("1+1", @floatFromInt(i), 0);
    hist.clear();
    for (0..3) |i| try hist.add("2+2", 1000 + @as(f64, @floatFromInt(i)), 0);
    try hist.putBefore(&undo);
    try testing.expectEqual(@as(usize, max_entries), hist.items().len);
    try testing.expectEqual(@as(f64, 3), hist.items()[0].value);
    try testing.expectEqual(@as(f64, 1002), hist.items()[max_entries - 1].value);
}

test "saved where it says, read back from there" {
    const dir = try zui.os.private_file.testing_dir.make("tally-history");
    defer zui.os.private_file.testing_dir.removeTree(dir.slice()) catch {};
    const sub = try sys.Path.join(&.{ dir.slice(), "made", "here" });
    var hist: History = .init(testing.allocator);
    defer hist.deinit();
    try hist.add("2+2", 4, 7);
    const saved: Saved = .{ .settings = .{ .look = .dot } };
    save(testing.allocator, sub.slice(), &saved, &hist);
    var back_hist: History = .init(testing.allocator);
    defer back_hist.deinit();
    var back: Saved = .{};
    load(testing.allocator, sub.slice(), &back, &back_hist);
    try testing.expectEqual(theme.Look.dot, back.settings.look);
    try testing.expectEqual(@as(usize, 1), back_hist.items().len);
}

test "day names" {
    var buf: [16]u8 = undefined;
    const today: Day = .{ .n = 100, .mday = 14, .mon = 11 };
    try testing.expectEqualStrings("TODAY", today.name(today, &buf));
    try testing.expectEqualStrings("YESTERDAY", (Day{ .n = 99, .mday = 13, .mon = 11 }).name(today, &buf));
    try testing.expectEqualStrings("2 MAR", (Day{ .n = 3, .mday = 2, .mon = 2 }).name(today, &buf));
}
