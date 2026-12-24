//! Memory: how much is in use, and what opens from the panel to say more about it.

const std = @import("std");
const zui = @import("zui");
const kit = @import("kit.zig");
const look = @import("look.zig");
const light = @import("light.zig");
const App = @import("app.zig").App;
const Name = @import("app.zig").Name;
const Ui = zui.Ui;
const Rect = zui.draw.Rect;
const put = kit.put;
const style = kit.style;

pub const steps = 60;

pub fn gb(bytes: u64) f32 {
    return @floatCast(@as(f64, @floatFromInt(bytes)) / (1024 * 1024 * 1024));
}

pub const Top = struct {
    /// The app's id, or a program's name.
    id: Name = .{},
    bytes: u64 = 0,
};

/// What takes longer to find out, and only while somebody looks. NaN: this PC doesn't say.
pub const More = struct {
    tops: [5]Top = @splat(.{}),
    count: usize = 0,
    processor: f32 = nan,
    processor_heat: f32 = nan,
    card: f32 = nan,
    card_heat: f32 = nan,

    const nan = std.math.nan(f32);
};

pub const Memory = struct {
    total: u64 = 0,
    used: u64 = 0,
    /// Files kept ready in what is left. They go when an app needs the room.
    ready: u64 = 0,
    /// The part in use, once a second, the newest last.
    history: [steps]f32 = @splat(0),
    began: bool = false,
    more: More = .{},
    known: bool = false,
    light: light.Painter = .{},

    pub fn deinit(m: *Memory, gpa: std.mem.Allocator) void {
        m.light.deinit(gpa);
    }

    pub fn opened(m: *Memory) void {
        m.known = false;
        m.more = .{};
    }

    pub fn part(m: *const Memory) f32 {
        return if (m.total == 0) 0 else @as(f32, @floatFromInt(m.used)) / @as(f32, @floatFromInt(m.total));
    }
    /// It gets tight: an app may have to go soon.
    pub fn tight(m: *const Memory) bool {
        return m.part() >= 0.85;
    }

    /// A second went by. `text`: /proc/meminfo.
    pub fn second(m: *Memory, text: []const u8) void {
        const total = field(text, "MemTotal:");
        const free = field(text, "MemFree:");
        const can = field(text, "MemAvailable:");
        if (total == 0) return;
        m.total = total;
        m.used = total -| can;
        m.ready = can -| free;
        if (!m.began) @memset(&m.history, m.part());
        m.began = true;
        std.mem.copyForwards(f32, m.history[0 .. steps - 1], m.history[1..]);
        m.history[steps - 1] = m.part();
    }
};

fn field(text: []const u8, name: []const u8) u64 {
    const at = std.mem.find(u8, text, name) orelse return 0;
    var w = std.mem.tokenizeAny(u8, text[at + name.len ..], " \t\n");
    return (std.fmt.parseInt(u64, w.next() orelse return 0, 10) catch 0) * 1024;
}

const wide = 372;
pub fn sizeOf(app: *const App) [2]f32 {
    const rows: f32 = @floatFromInt(@max(app.memory.more.count, 1));
    return .{ wide, 46 + 92 + 10 + 30 + 33 + rows * 38 + 6 + 60 + 4 + 5 + 38 + 2 };
}

pub fn view(ui: *Ui, app: *App, r: Rect) void {
    const m = &app.memory;
    const p = &app.pal;
    var buf: [48]u8 = undefined;
    kit.element(ui, "sum");
    const top = r.y + 12 + 17;
    var x = r.x + 16;
    x += put(ui, style(.big, 24), print(&buf, "{d:.1} GB", .{gb(m.used)}), x, top, .left, null, p.ink) + 7;
    _ = put(ui, style(.text, 14), print(&buf, "of {d} GB RAM in use", .{@ceil(gb(m.total))}), x, top + 3, .left, null, p.sub);
    _ = put(ui, style(.text, 14), print(&buf, "{d:.0}%", .{m.part() * 100}), r.right() - 16, top + 3, .right, null, if (m.tight()) p.hot else p.ink);

    var y = r.y + 46;
    // Small changes are to be seen, so it begins at half of the lowest and ends not far above the highest.
    const low = std.mem.min(f32, &m.history) / 2;
    const span = @max(0.36, (std.mem.max(f32, &m.history) - low) / 0.85);
    var all: [steps]f32 = undefined;
    for (&all, m.history) |*a, v| a.* = 0.1 + (v - low) / span;
    light.draw(ui, app, &m.light, "light", .{ .x = r.x, .y = y, .w = r.w, .h = 92 }, &all, .{ .base = 16, .top = 14, .side = 16 });
    y += 92 + 4;

    kit.element(ui, "parts");
    const room = r.w - 32 - 4;
    const total: f32 = @floatFromInt(@max(1, m.total));
    const parts = [_]f32{ @floatFromInt(m.used), @floatFromInt(m.ready), @floatFromInt(m.total -| m.used -| m.ready) };
    const inks = [_]zui.draw.Color{ if (m.tight()) p.hot else p.cool, p.dim.withAlpha(0.6), p.track };
    x = r.x + 16;
    for (parts, inks) |v, ink| {
        const w = room * v / total;
        kit.box(ui, .{ .x = x, .y = y, .w = w, .h = 6 }, .{ .radius = 2, .fill = ink });
        x += w + 2;
    }
    y += 6 + 8;
    x = r.x + 16;
    for ([_][]const u8{ "Apps", "Kept ready", "Free" }, parts, inks) |words, v, ink| {
        kit.box(ui, .{ .x = x, .y = y + 6, .w = 7, .h = 7 }, .{ .radius = 2, .fill = ink });
        x += 13;
        x += put(ui, style(.text, 13), words, x, y + 9.5, .left, null, p.sub) + 4;
        x += put(ui, style(.medium, 13), print(&buf, "{d:.1}", .{gb(@intFromFloat(v))}), x, y + 9.5, .left, null, p.ink) + 16;
    }
    y += 18 + 4;

    kit.element(ui, "most");
    _ = put(ui, style(.medium, 13), "Apps that use the most", r.x + 16, y + 10 + 9, .left, null, p.sub);
    y += 33;
    if (m.more.count == 0) y += 38;
    for (m.more.tops[0..m.more.count]) |*t| {
        const id = t.id.slice();
        const row: Rect = .{ .x = r.x + 4, .y = y, .w = r.w - 8, .h = 36 };
        const h = kit.row(ui, app, "top", kit.hash(id), row);
        const known = app.apps.owner(id);
        const middle = y + 18;
        kit.icon(ui, app, if (known) |a| a.icon else id, if (known) |a| a.name else id, row.x + 12 + 11, middle, 22, 1);
        const w = put(ui, style(.text, 13.5), if (t.bytes >= 100 << 20) print(&buf, "{d:.1} GB", .{gb(t.bytes)}) else print(&buf, "{d} MB", .{t.bytes >> 20}), row.right() - 12, middle, .right, null, p.sub);
        _ = put(ui, style(.text, 14), if (known) |a| a.name else id, row.x + 45, middle, .left, row.w - 45 - 12 - w - 11, if (h.over) p.ink else p.txt);
        if (h.hit) if (known) |a| return app.goTo(a.id);
        y += 38;
    }

    y += 6;
    kit.element(ui, "pair");
    kit.level(ui, r.x, y, r.w, p.hair);
    const half = r.w / 2;
    const v = &m.more;
    const pair = [_]struct { []const u8, f32, f32 }{ .{ "Processor", v.processor, v.processor_heat }, .{ "Graphics card", v.card, v.card_heat } };
    for (pair, 0..) |one, i| {
        const a = r.x + half * @as(f32, @floatFromInt(i));
        _ = put(ui, style(.text, 13.5), one[0], a + 16, y + 9 + 9.5, .left, null, p.sub);
        _ = put(ui, style(.medium, 13.5), if (std.math.isNan(one[1])) "\u{2013}" else print(&buf, "{d:.0}%", .{one[1]}), a + half - 16, y + 9 + 9.5, .right, null, p.ink);
        _ = put(ui, style(.text, 13.5), "Warmth", a + 16, y + 9 + 20 + 9.5, .left, null, p.sub);
        _ = put(ui, style(.medium, 13.5), if (std.math.isNan(one[2])) "\u{2013}" else print(&buf, "{d:.0}\u{b0}", .{one[2]}), a + half - 16, y + 9 + 20 + 9.5, .right, null, p.ink);
    }
    kit.box(ui, .{ .x = r.x + half, .y = y, .w = kit.thin(ui), .h = 60 }, .{ .fill = p.hair });
    y += 60 + 4;
    kit.level(ui, r.x, y, r.w, p.hair);
    y += 5;
    const row: Rect = .{ .x = r.x + 4, .y = y, .w = r.w - 8, .h = 36 };
    const h = kit.row(ui, app, "monitor", 0, row);
    const known = app.apps.find("watchtower");
    kit.icon(ui, app, if (known) |a| a.icon else "", "S", row.x + 23, y + 18, 22, 1);
    _ = put(ui, style(.text, 14), "Open System Monitor", row.x + 45, y + 18, .left, null, if (h.over) p.ink else p.txt);
    if (h.hit) app.goTo("watchtower");
}

fn print(buf: []u8, comptime words: []const u8, args: anytype) []const u8 {
    return std.fmt.bufPrint(buf, words, args) catch "";
}

test "what /proc/meminfo says" {
    const t = std.testing;
    var m: Memory = .{};
    m.second("MemTotal:       16000000 kB\nMemFree:         2000000 kB\nMemAvailable:    6000000 kB\nBuffers: 1 kB\n");
    try t.expectEqual(10_000_000 * 1024, m.used);
    try t.expectEqual(4_000_000 * 1024, m.ready);
    try t.expectApproxEqAbs(0.625, m.history[0], 1e-6);
    m.second("MemTotal: 16000000 kB\nMemFree: 9 kB\nMemAvailable: 1600000 kB\n");
    try t.expect(m.tight() and m.history[steps - 1] > 0.89 and m.history[0] < 0.63);
    m.second("nothing of use");
    try t.expect(m.tight());
}
