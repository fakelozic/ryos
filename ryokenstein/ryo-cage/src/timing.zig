//! What each picture cost and when it was seen. For measuring, so it does nothing slow meanwhile:
//! the file is written at the end.

const std = @import("std");
const zui = @import("zui");
const sys = zui.os.sys;
const Allocator = std.mem.Allocator;
const Late = @import("pace.zig").Late;

/// All in nanoseconds of the monotonic clock.
pub const Picture = struct {
    began: u64,
    /// The card had it.
    handed: u64,
    /// The card had drawn it. 0: the processor did it before `handed`, or nobody knows.
    finished: u64 = 0,
    /// The beat it was meant for, or 0 after a long rest.
    aim: u64,
    /// 0: never.
    shown: u64 = 0,
};

pub const Timing = struct {
    /// Keep each picture for the file.
    keep: bool,
    pictures: std.ArrayList(Picture) = .empty,
    last: Picture = .{ .began = 0, .handed = 0, .aim = 0 },
    count: u64 = 0,
    sum: u64 = 0,
    worst: u64 = 0,
    /// Until the card was done, too.
    card_count: u64 = 0,
    card_sum: u64 = 0,
    card_worst: u64 = 0,
    seen_count: u64 = 0,
    /// From the start of drawing until it was seen.
    seen_sum: u64 = 0,

    /// An hour at 144 Hz.
    const most = 520_000;

    pub fn deinit(t: *Timing, gpa: Allocator) void {
        t.pictures.deinit(gpa);
    }

    pub fn drawn(t: *Timing, gpa: Allocator, picture: Picture) void {
        const took = picture.handed - picture.began;
        t.last = picture;
        t.count += 1;
        t.sum += took;
        t.worst = @max(t.worst, took);
        if (t.keep and t.pictures.items.len < most) t.pictures.append(gpa, picture) catch {
            t.keep = false;
        };
    }

    pub fn finished(t: *Timing, at: u64) void {
        if (at <= t.last.began) return;
        const took = at - t.last.began;
        t.card_count += 1;
        t.card_sum += took;
        t.card_worst = @max(t.card_worst, took);
        if (t.keep and t.pictures.items.len > 0 and t.pictures.items.len == t.count) t.pictures.items[t.pictures.items.len - 1].finished = at;
    }

    pub fn seen(t: *Timing, at: u64) void {
        t.seen_count += 1;
        t.seen_sum += at -| t.last.began;
        if (t.keep and t.pictures.items.len > 0 and t.pictures.items.len == t.count) t.pictures.items[t.pictures.items.len - 1].shown = at;
    }

    pub fn tell(t: *const Timing, late: *const Late) void {
        if (t.card_count > 0) std.debug.print("ryo-cage: the card was done after {d:.2} ms, {d:.2} ms the slowest\n", .{ ms(t.card_sum / t.card_count), ms(t.card_worst) });
        const usage = std.posix.getrusage(std.os.linux.rusage.SELF);
        const cpu = (usage.utime.sec + usage.stime.sec) * 1000 + @divTrunc(usage.utime.usec + usage.stime.usec, 1000);
        std.debug.print(
            \\ryo-cage: {d} pictures, {d:.2} ms each, {d:.2} ms the slowest; {d} ms of processor time, {d} MB at most
            \\ryo-cage: on the screen {d:.2} ms after drawing began; {d} came late; room before the beat {d:.2} ms
            \\
        , .{
            t.count,                                ms(t.sum / @max(1, t.count)), ms(t.worst),     cpu, @divTrunc(usage.maxrss, 1024),
            ms(t.seen_sum / @max(1, t.seen_count)), late.late,                    ms(late.margin),
        });
    }

    /// One line for each picture, in milliseconds since the first.
    pub fn write(t: *const Timing, gpa: Allocator, path: [*:0]const u8) !void {
        var out: std.Io.Writer.Allocating = .init(gpa);
        defer out.deinit();
        const w = &out.writer;
        try w.writeAll("began,handed,finished,aim,shown\n");
        const items = t.pictures.items;
        const zero = if (items.len > 0) items[0].began else 0;
        for (items) |p| {
            try w.print("{d:.3},{d:.3},", .{ ms(p.began - zero), ms(p.handed - zero) });
            if (p.finished != 0) try w.print("{d:.3}", .{ms(p.finished - zero)});
            try w.writeAll(",");
            if (p.aim != 0) try w.print("{d:.3}", .{ms(p.aim -| zero)});
            try w.writeAll(",");
            if (p.shown != 0) try w.print("{d:.3}", .{ms(p.shown -| zero)});
            try w.writeAll("\n");
        }
        const file = try sys.open(path, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true }, 0o644);
        defer sys.close(file);
        try sys.writeAll(file, out.written());
    }

    fn ms(ns: u64) f64 {
        return @as(f64, @floatFromInt(ns)) / 1e6;
    }
};
