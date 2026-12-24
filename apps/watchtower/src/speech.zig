//! What the pages say about numbers: `words.zig`, kept for as long as the picture is drawn. "—" stands
//! for what isn't known.

const std = @import("std");
const app_mod = @import("app.zig");
const board = @import("board.zig");
const words = @import("words.zig");
const Metric = @import("model.zig").Metric;

pub const Speech = struct {
    app: *app_mod.App,

    pub fn known(w: []const u8) []const u8 {
        return if (w.len > 0) w else "—";
    }
    pub fn amount(s: Speech, m: Metric, v: f32) []const u8 {
        var b: [32]u8 = undefined;
        return s.app.hold(words.amount(m, v, &b));
    }
    /// The number in `f`, "{d:.0} °C".
    pub fn plain(s: Speech, comptime f: []const u8, v: f32) []const u8 {
        return if (std.math.isNan(v)) "—" else s.app.fmt(f, .{v});
    }
    /// "12,345".
    pub fn whole(s: Speech, v: f32) []const u8 {
        var b: [32]u8 = undefined;
        return if (std.math.isNan(v)) "—" else s.app.hold(words.whole(std.math.lossyCast(u64, @round(v)), &b));
    }
    pub fn count(s: Speech, v: ?u32) []const u8 {
        return if (v) |n| s.app.fmt("{d}", .{n}) else "—";
    }
    pub fn pair(s: Speech, v: ?[2]u64) []const u8 {
        var b: [2][32]u8 = undefined;
        const x = v orelse return "—";
        return s.app.fmt("{s} / {s}", .{ words.whole(x[0], &b[0]), words.whole(x[1], &b[1]) });
    }
    /// "4 apps".
    pub fn many(s: Speech, n: u64, comptime word: []const u8) []const u8 {
        var b: [40]u8 = undefined;
        return s.app.hold(words.many(n, word, &b));
    }
    /// Those that say something, with dots between.
    pub fn join(s: Speech, list: []const []const u8) []const u8 {
        const from = s.app.said_len;
        for (list) |w| if (w.len > 0) {
            _ = s.app.fmt("{s}{s}", .{ if (s.app.said_len > from) " · " else "", w });
        };
        return s.app.said[from..s.app.said_len];
    }

    /// "518 GB", "1.9 GB": of a disk nobody needs the tenths.
    pub fn size(s: Speech, gb: f32) []const u8 {
        return if (gb >= 99.95 and gb < 999.5) s.app.fmt("{d:.0} GB", .{gb}) else s.amount(.mem, gb);
    }
    pub fn bytes(s: Speech, n: u64) []const u8 {
        return s.size(@floatCast(@as(f64, @floatFromInt(n)) / (1024.0 * 1024 * 1024)));
    }
    /// A line's speed from million bits a second: "1 Gbit/s".
    pub fn bits(s: Speech, speed: u32) []const u8 {
        return if (speed < 1000) s.app.fmt("{d} Mbit/s", .{speed}) else s.app.fmt("{d} Gbit/s", .{@as(f32, @floatFromInt(speed)) / 1000});
    }
    pub fn mhz(s: Speech, v: f32) []const u8 {
        return if (std.math.isNan(v)) "—" else s.app.fmt("{s} MHz", .{s.whole(v)});
    }

    /// The processor's watts. Linux keeps them to itself until the numbers are unlocked (`locked`).
    pub fn power(s: Speech, watts: f32) []const u8 {
        return if (s.locked(watts)) "Locked" else s.plain("{d:.0} W", watts);
    }
    pub fn locked(s: Speech, watts: f32) bool {
        return std.math.isNan(watts) and s.app.pin == null and (s.app.rights == .off or s.app.rights == .refused);
    }
    pub fn health(s: Speech, h: board.Health) []const u8 {
        return switch (h.state) {
            .unknown => "—",
            .failing => "Failing",
            .good => if (h.left) |n| s.app.fmt("{d}%", .{n}) else "Good",
        };
    }
    /// How much of a disk is free. `sold` is its size on the box, GB of a thousand million bytes.
    pub fn room(s: Speech, r: board.Room, sold: f32) []const u8 {
        if (r.all > 0) return s.app.fmt("{s} of {s} free", .{ s.size(r.all - r.used), s.size(r.all) });
        return s.app.fmt("{s}, not mounted", .{if (sold < 999.5) s.app.fmt("{d:.0} GB", .{sold}) else s.app.fmt("{d:.1} TB", .{sold / 1000})});
    }
};
