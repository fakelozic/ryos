//! What is being copied, moved or thrown away, as the window tells it: how much of each is done, how fast it goes and how
//! long it still takes. The bottom bar shows it in short, the card "Transfers" over it in full.

const std = @import("std");
const jobs = @import("jobs.zig");
const list = @import("list.zig");

const Now = jobs.Worker.Now;
const ms = std.time.ns_per_ms;

/// The steps in the picture of the speed, and how long each is.
pub const steps = 48;
const step_ns = 500 * ms;
/// A job that takes less isn't worth a word.
const short_ns = 250 * ms;

pub const Transfers = struct {
    /// The card is open.
    open: bool = false,
    buf: [jobs.Worker.most]Now = undefined,
    n: usize = 0,
    paces: [jobs.Worker.most]Pace = @splat(.{}),
    /// Bytes a second in each step, the newest last: of all, and of the first job alone.
    all: [steps]f32 = @splat(0),
    first: [steps]f32 = @splat(0),
    known: u32 = 0,
    stepped: u64 = 0,

    /// How fast one job goes.
    const Pace = struct { id: u32 = 0, done: u64 = 0, rate: f64 = 0, seen: u32 = 0 };

    pub fn jobsNow(t: *const Transfers) []const Now {
        return t.buf[0..t.n];
    }

    /// Asks how far they are. Call it for each frame, and when a job came or went.
    pub fn look(t: *Transfers, worker: *jobs.Worker, now: u64) void {
        t.n = worker.list(&t.buf).len;
        if (t.n == 0) {
            t.open = false;
            t.known = 0;
            t.stepped = 0;
            t.paces = @splat(.{});
            return;
        }
        if (t.stepped == 0) t.stepped = now;
        const gone = now -| t.stepped;
        if (gone < step_ns) return;
        t.stepped = now;
        var paces: [jobs.Worker.most]Pace = @splat(.{});
        var sum: f64 = 0;
        var first: ?f64 = null;
        var told = false;
        for (t.jobsNow(), paces[0..t.n]) |*j, *p| {
            p.* = for (t.paces) |x| {
                if (x.id == j.id) break x;
            } else {
                // What it did before anybody looked says nothing about how fast it is.
                p.* = .{ .id = j.id, .done = j.done };
                continue;
            };
            const more = j.done -| p.done;
            p.done = j.done;
            if (!j.bytes() or j.since == null or j.paused) continue;
            const rate = @as(f64, @floatFromInt(more)) * std.time.ns_per_s / @as(f64, @floatFromInt(gone));
            // Single steps jump about: what is told follows them slowly.
            p.rate = if (p.seen == 0) rate else p.rate * 0.8 + rate * 0.2;
            p.seen +|= 1;
            sum += rate;
            told = true;
            if (first == null) first = rate;
        }
        t.paces = paces;
        if (!told and t.known == 0) return;
        for ([_]*[steps]f32{ &t.all, &t.first }, [_]f64{ sum, first orelse 0 }) |ring, v| {
            std.mem.copyForwards(f32, ring[0 .. steps - 1], ring[1..]);
            ring[steps - 1] = @floatCast(v);
        }
        t.known = @min(steps, t.known + 1);
    }

    /// Whether the bottom bar says anything: not for what is over in a moment.
    pub fn shown(t: *const Transfers, now: u64) bool {
        if (t.open) return true;
        for (t.jobsNow()) |*j| if (j.since) |s| if (now -| s > short_ns) return true;
        return false;
    }

    /// Bytes a second, of all together.
    pub fn speed(t: *const Transfers) f64 {
        var sum: f64 = 0;
        for (t.jobsNow()) |*j| if (t.pace(j)) |p| {
            sum += p.rate;
        };
        return sum;
    }
    fn pace(t: *const Transfers, j: *const Now) ?*const Pace {
        if (j.paused or j.since == null) return null;
        for (&t.paces) |*p| if (p.id == j.id and p.seen > 0) return p;
        return null;
    }
    /// Seconds until `j` is done; null while that would be a guess.
    pub fn left(t: *const Transfers, j: *const Now) ?u64 {
        const p = t.pace(j) orelse return null;
        if (p.seen < 4 or p.rate < 1 or j.total == 0) return null;
        return @trunc(@min(1e9, @ceil(@as(f64, @floatFromInt(j.total -| j.done)) / p.rate)));
    }

    /// How much of everything is done, 0 to 1: bytes where any are copied, else things.
    pub fn part(t: *const Transfers) ?f32 {
        const copies = for (t.jobsNow()) |*j| {
            if (j.bytes()) break true;
        } else false;
        var done: f64 = 0;
        var total: f64 = 0;
        for (t.jobsNow()) |*j| if (j.bytes() == copies) {
            done += @floatFromInt(@min(j.done, j.total));
            total += @floatFromInt(j.total);
        };
        return if (total == 0) null else @floatCast(done / total);
    }
};

/// "214 MB/s", in two parts. Tenths only where they matter.
pub fn speedWords(t: *const Transfers, buf: *[32]u8) [2][]const u8 {
    const s = list.size(buf, @trunc(t.speed()));
    const cut = std.mem.findScalar(u8, s, ' ') orelse return .{ s, "" };
    const point = std.mem.findScalar(u8, s[0..cut], '.') orelse cut;
    return .{ s[0..if (point >= 2) point else cut], s[cut + 1 ..] };
}

/// What a job is called: its one file, or how many.
pub fn name(j: *const Now, buf: []u8) []const u8 {
    return if (j.count == 1) j.name.text() else std.fmt.bufPrint(buf, "{d} items", .{j.count}) catch "";
}

/// What there is to say about it now.
pub fn state(t: *const Transfers, j: *const Now, buf: []u8) []const u8 {
    if (j.since == null) return if (j.kind == .eject) "Goes when the copying is done" else if (j.paused) "Paused" else if (j.for_disk) "Waits for the disk" else "Waits for its turn";
    if (j.paused) return "Paused";
    if (t.left(j)) |s| return leftWords(buf, s);
    return switch (j.kind) {
        .copy => "Copying",
        .move => "Moving",
        .extract => "Extracting",
        .pack => "Compressing",
        .discard => "Moving to the trash",
        .erase, .destroy => "Deleting",
        .restore => "Putting back",
        .undo => "Undoing",
        .rename, .rename_many => "Renaming",
        .folder => "Making a folder",
        .mount => "Opening",
        .eject => if (j.done >= j.total) "Ejecting" else blk: {
            var size: [32]u8 = undefined;
            const much = list.size(&size, j.total - j.done);
            const cut = std.mem.findScalar(u8, much, ' ') orelse much.len;
            // Tenths only where they matter.
            const point = std.mem.findScalar(u8, much[0..cut], '.') orelse cut;
            break :blk std.fmt.bufPrint(buf, "Writing the last {s}{s}", .{ much[0..if (point >= 2) point else cut], much[cut..] }) catch "";
        },
    };
}

fn leftWords(buf: []u8, s: u64) []const u8 {
    return (if (s < 60)
        std.fmt.bufPrint(buf, "{d} s left", .{@max(1, s)})
    else if (s < 3600)
        std.fmt.bufPrint(buf, "{d} min left", .{(s + 59) / 60})
    else
        std.fmt.bufPrint(buf, "{d} h {d} min left", .{ s / 3600, s % 3600 / 60 })) catch "";
}

/// "12.4 of 19.3 GB"; only the whole where it hasn't begun.
pub fn amount(j: *const Now, buf: []u8) []const u8 {
    if (j.total == 0 or j.kind == .eject) return "";
    if (!j.bytes()) return std.fmt.bufPrint(buf, "{d} of {d}", .{ @min(j.done, j.total), j.total }) catch "";
    var a: [32]u8 = undefined;
    var b: [32]u8 = undefined;
    const whole = list.size(&b, j.total);
    if (j.since == null) return std.fmt.bufPrint(buf, "{s}", .{whole}) catch "";
    var done = list.size(&a, @min(j.done, j.total));
    // One unit is enough where both have the same.
    if (std.mem.findScalar(u8, done, ' ')) |i| if (std.mem.endsWith(u8, whole, done[i..])) {
        done = done[0..i];
    };
    return std.fmt.bufPrint(buf, "{s} of {s}", .{ done, whole }) catch "";
}

const testing = std.testing;

fn made(id: u32, done: u64, total: u64) Now {
    return .{ .id = id, .kind = .copy, .since = 1, .done = done, .total = total, .paused = false, .for_disk = false, .name = .{}, .to = .{}, .count = 1 };
}

test "the words for the time left and the amount" {
    var buf: [64]u8 = undefined;
    for ([_]struct { u64, []const u8 }{ .{ 0, "1 s left" }, .{ 38, "38 s left" }, .{ 60, "1 min left" }, .{ 61, "2 min left" }, .{ 3600, "1 h 0 min left" }, .{ 7805, "2 h 10 min left" } }) |c| try testing.expectEqualStrings(c[1], leftWords(&buf, c[0]));
    var j = made(1, 12_400_000_000, 19_300_000_000);
    try testing.expectEqualStrings("12.4 of 19.3 GB", amount(&j, &buf));
    j.done = 700_000_000;
    try testing.expectEqualStrings("700.0 MB of 19.3 GB", amount(&j, &buf));
    j.since = null;
    try testing.expectEqualStrings("19.3 GB", amount(&j, &buf));
    j.kind = .discard;
    j.done = 3;
    j.total = 12;
    try testing.expectEqualStrings("3 of 12", amount(&j, &buf));
}

test "what is said of a drive that is let go of" {
    var buf: [64]u8 = undefined;
    var t: Transfers = .{};
    var j = made(1, 1_460_000_000, 1_800_000_000);
    j.kind = .eject;
    try testing.expectEqualStrings("Writing the last 340 MB", state(&t, &j, &buf));
    try testing.expectEqualStrings("", amount(&j, &buf));
    j.done = 300_000_000;
    try testing.expectEqualStrings("Writing the last 1.5 GB", state(&t, &j, &buf));
    j.done = j.total;
    try testing.expectEqualStrings("Ejecting", state(&t, &j, &buf));
    j.since = null;
    try testing.expectEqualStrings("Goes when the copying is done", state(&t, &j, &buf));
}

test "how fast it goes: no spike at the start, a stop when it is paused, and few digits" {
    var worker: jobs.Worker = .{ .gpa = testing.allocator, .trash = undefined, .wake = -1, .io = std.testing.io };
    defer worker.held.deinit(testing.allocator);
    var h: jobs.Worker.Held = .{ .id = 7, .arena = .init(testing.allocator), .job = .{ .copy = .{ .from = &.{}, .to = "/mnt" } }, .paths = &.{ "/a/film", "/mnt/film" }, .reads = 1, .disks = &.{1}, .since = 1 };
    try worker.held.append(testing.allocator, &h);
    var t: Transfers = .{};
    h.progress.total.raw = 100_000_000_000;
    h.progress.done.raw = 40_000_000_000;
    var now: u64 = 1000 * ms;
    t.look(&worker, now);
    try testing.expect(!t.shown(1) and t.shown(now));
    for (0..6) |_| {
        now += 500 * ms;
        h.progress.done.raw += 107_000_000;
        t.look(&worker, now);
    }
    try testing.expectEqual(5, t.known);
    for (t.all[steps - 5 ..]) |v| try testing.expectApproxEqRel(214_000_000, v, 0.001);
    var buf: [32]u8 = undefined;
    const said = speedWords(&t, &buf);
    try testing.expectEqualStrings("214", said[0]);
    try testing.expectEqualStrings("MB", said[1]);
    try testing.expectEqual(278, t.left(&t.buf[0]).?);
    h.progress.pause.raw = 1;
    now += 500 * ms;
    t.look(&worker, now);
    try testing.expectEqual(0, t.speed());
    try testing.expectEqual(0, t.all[steps - 1]);
    // Nothing is left: the card goes.
    t.open = true;
    worker.held.clearRetainingCapacity();
    t.look(&worker, now);
    try testing.expect(!t.open and !t.shown(now) and t.known == 0);
}

test "all of it together, and nothing is guessed" {
    var t: Transfers = .{};
    try testing.expectEqual(null, t.part());
    t.buf[0] = made(1, 50, 100);
    t.buf[1] = made(2, 0, 300);
    t.n = 2;
    try testing.expectApproxEqAbs(0.125, t.part().?, 0.001);
    try testing.expectEqual(null, t.left(&t.buf[0]));
    t.paces[0] = .{ .id = 1, .done = 50, .rate = 10, .seen = 4 };
    try testing.expectEqual(5, t.left(&t.buf[0]).?);
    // Paused it has no speed, and no end.
    t.buf[0].paused = true;
    try testing.expectEqual(null, t.left(&t.buf[0]));
    try testing.expectEqual(0, t.speed());
}
