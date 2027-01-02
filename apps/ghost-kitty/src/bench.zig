//! How long each step takes, without a window: `zig build bench -- FILE...`. The bytes go through the library,
//! and after each 4 MB of them (or `BENCH_EVERY` bytes) a picture is painted, as in the window.
//!
//! What it says of a file, and the last picture of it, come from a terminal that got the file once and nothing
//! else. Short steps are measured a few more times on a second one.
//!
//! - `BENCH_FIND=WORDS` looks for them in the end, and paints pictures with the hits marked.
//! - `BENCH_SIZE=1600x900` is the window's size, `BENCH_SCALE=180` its scale in 120ths.
//! - `BENCH_PICTURES=FOLDER` gets the last picture of each file, to compare two versions.

const std = @import("std");
const zui = @import("zui");
const vt = @import("vt");
const Look = @import("look.zig").Look;
const tab_mod = @import("tab.zig");
const Find = @import("find.zig").Find;
const fonts_mod = @import("fonts.zig");
const theme = @import("theme.zig");
const draw = zui.draw;
const sys = zui.os.sys;

pub const std_options: std.Options = .{ .signal_stack_size = zui.os.signal_stack_size, .log_level = .err };

/// The end of what was printed is painted so many times more.
const again = 3;
const again_bytes = 6000;

/// How long each step of a picture took, all pictures together.
const Spent = struct {
    state: u64 = 0,
    list: u64 = 0,
    damage: u64 = 0,
    pixels: u64 = 0,
    pictures: u64 = 0,
};

/// A terminal and its pictures, without a window or a program.
const Screen = struct {
    gpa: std.mem.Allocator,
    look: *Look,
    renderer: *zui.text.Renderer,
    size: [2]u32,
    scale: draw.Scale,
    tab: tab_mod.Tab,
    list: draw.List,
    damage: draw.Damage,
    pixels: []u32,
    wide: u32,
    high: u32,

    /// It keeps its place in memory: the stream points into it.
    fn open(s: *Screen, gpa: std.mem.Allocator, io: std.Io, look: *Look, renderer: *zui.text.Renderer, size: [2]u32, scale: draw.Scale) !void {
        const grid = look.grid(size);
        const wide = size[0] * scale.per120 / 120;
        const high = size[1] * scale.per120 / 120;
        s.* = .{
            .gpa = gpa,
            .look = look,
            .renderer = renderer,
            .size = size,
            .scale = scale,
            .tab = .{ .id = 1, .gpa = gpa, .fd = -1, .pid = 0, .name = "bench", .shell = false, .stream = undefined, .born = 0, .t = try .init(io, gpa, .{ .cols = grid.cols, .rows = grid.rows, .max_scrollback_bytes = 10_000_000 }) },
            .list = .init(gpa),
            .damage = .init(gpa),
            .pixels = try gpa.alloc(u32, wide * high),
            .wide = wide,
            .high = high,
        };
        s.tab.stream = s.tab.t.vtStream();
        s.tab.dress(&theme.glow);
    }

    fn close(s: *Screen) void {
        s.tab.endFind();
        s.tab.stream.deinit();
        s.tab.state.deinit(s.gpa);
        s.tab.t.deinit(s.gpa);
        s.list.deinit();
        s.damage.deinit();
        s.gpa.free(s.pixels);
    }

    fn print(s: *Screen, bytes: []const u8) void {
        var at: usize = 0;
        while (at < bytes.len) {
            const n = @min(at + (1 << 16), bytes.len);
            s.tab.stream.nextSlice(bytes[at..n]);
            at = n;
        }
        if (s.tab.find) |*f| f.fresh = true;
    }

    fn picture(s: *Screen, spent: *Spent) !void {
        var clock = sys.monoNs();
        try s.tab.picture();
        lap(&clock, &spent.state);
        var tabs = [_]*tab_mod.Tab{&s.tab};
        try s.look.paint(&s.list, s.size, &.{ .tabs = &tabs, .front = 0, .shown = &s.tab, .over = .none, .above = .{}, .active = true, .maximized = false, .now = clock });
        lap(&clock, &spent.list);
        while (s.look.letters.step(sys.monoNs()) or s.look.letters.search != null) {}
        clock = sys.monoNs();
        const change = try s.damage.changes(&s.list, s.scale, s.wide, s.high);
        lap(&clock, &spent.damage);
        var canvas: draw.Canvas = .init(s.pixels, s.wide, s.high, .argb8888, s.scale);
        if (change.todo.move) |mv| draw.movePixels(s.pixels, s.wide, mv);
        draw.replay(&canvas, &s.list, change.todo.redraw.items(), .{ .background = .hex(0x181b1d), .text = s.renderer.textRenderer() });
        lap(&clock, &spent.pixels);
        spent.pictures += 1;
    }
};

pub fn main(init: std.process.Init) !void {
    const gpa = std.heap.c_allocator;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const env: sys.Environ = .of(init.minimal.environ);
    var letters: fonts_mod.Letters = try .load(env, "", null);
    defer letters.close();
    var cache: zui.text.GlyphCache = try .init(gpa, .{});
    defer cache.deinit();
    var renderer: zui.text.Renderer = .{ .fonts = &letters.fonts, .cache = &cache };
    var look: Look = .init(&letters, theme.glow, 14);
    const every = try number(env, "BENCH_EVERY", 4 << 20);
    const scale: draw.Scale = .{ .per120 = try number(env, "BENCH_SCALE", 120) };
    const size: [2]u32 = if (env.get("BENCH_SIZE")) |words| blk: {
        const wide, const high = std.mem.cutScalar(u8, words, 'x') orelse return error.SizeIsWidthXHeight;
        break :blk .{ try std.fmt.parseInt(u32, wide, 10), try std.fmt.parseInt(u32, high, 10) };
    } else .{ 900, 560 };
    const grid = look.grid(size);
    std.debug.print("{d}x{d}  {s:>10} {s:>8} {s:>8} | a picture: {s:>7} {s:>7} {s:>7} {s:>7}\n", .{ grid.cols, grid.rows, "file", "MB/s", "ms", "state", "list", "damage", "pixels" });
    for (args[1..]) |path| {
        const bytes = try std.Io.Dir.cwd().readFileAlloc(init.io, path, gpa, .limited(1 << 30));
        defer gpa.free(bytes);
        var screen: Screen = undefined;
        try screen.open(gpa, init.io, &look, &renderer, size, scale);
        defer screen.close();
        var other: Screen = undefined;
        try other.open(gpa, init.io, &look, &renderer, size, scale);
        defer other.close();

        var printing: u64 = 0;
        var spent: Spent = .{};
        var at: usize = 0;
        while (at < bytes.len) {
            const end = @min(at + every, bytes.len);
            var clock = sys.monoNs();
            screen.print(bytes[at..end]);
            lap(&clock, &printing);
            at = end;
            try screen.picture(&spent);
            for (0..again) |_| {
                other.print(bytes[end -| again_bytes..end]);
                try other.picture(&spent);
            }
        }
        const name = std.fs.path.basename(path);
        std.debug.print("       {s:>10} {d:>8.0} {d:>8.1} | ", .{ name, @as(f64, @floatFromInt(bytes.len)) / 1e3 / ms(printing), ms(printing) });
        say(&spent);
        // To compare two versions: the last picture of each file.
        if (env.get("BENCH_PICTURES")) |folder| {
            var path_buf: [512]u8 = undefined;
            const out = try std.fmt.bufPrintSentinel(&path_buf, "{s}/{s}.raw", .{ folder, name }, 0);
            const fd = try sys.open(out, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true, .CLOEXEC = true }, 0o644);
            defer sys.close(fd);
            try sys.writeAll(fd, std.mem.sliceAsBytes(screen.pixels));
        }
        if (env.get("BENCH_FIND")) |words| try seek(&screen, words);
    }
}

/// Looks for `words` in what is still there: how long until all hits are known, and the longest piece. Then
/// pictures with the hits in them, while nothing happens and while something is printed.
fn seek(s: *Screen, words: []const u8) !void {
    s.tab.find = .{ .clear = s.look.clear() };
    const find: *Find = &s.tab.find.?;
    find.words.put(s.gpa, words);
    find.begin(s.gpa, &s.tab.t, .older);
    var all: u64 = 0;
    var longest: u64 = 0;
    while (find.busy) {
        var one: u64 = 0;
        var clock = sys.monoNs();
        find.step(&s.tab.t, 0);
        lap(&clock, &one);
        all += one;
        longest = @max(longest, one);
    }
    var buf: [48]u8 = undefined;
    std.debug.print("       finding \"{s}\": {s}, {d:.1} ms, the longest piece {d:.2} ms\n", .{ words, find.count(&buf), ms(all), ms(longest) });
    for ([_][]const u8{ "at rest", "printing" }, [_][]const u8{ "", "\x1b[7m \x1b[m\x08" }) |name, bytes| {
        var spent: Spent = .{};
        s.print(bytes);
        try s.picture(&spent);
        spent = .{};
        for (0..40) |_| {
            if (bytes.len > 0) s.print(bytes);
            try s.picture(&spent);
        }
        std.debug.print("       {s:>28} | ", .{name});
        say(&spent);
    }
}

fn say(spent: *const Spent) void {
    const n: f64 = @floatFromInt(@max(spent.pictures, 1));
    std.debug.print("           {d:>7.3} {d:>7.3} {d:>7.3} {d:>7.3}\n", .{ ms(spent.state) / n, ms(spent.list) / n, ms(spent.damage) / n, ms(spent.pixels) / n });
}

/// A number from the surroundings, above 0.
fn number(env: sys.Environ, name: []const u8, usual: u32) !u32 {
    const n = try std.fmt.parseInt(u32, env.get(name) orelse return usual, 10);
    if (n == 0) return error.MustBeAboveZero;
    return n;
}

fn lap(clock: *u64, to: *u64) void {
    const now = sys.monoNs();
    to.* += now - clock.*;
    clock.* = now;
}

fn ms(ns: u64) f64 {
    return @as(f64, @floatFromInt(ns)) / 1e6;
}
