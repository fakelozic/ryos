//! `zig build bench -Doptimize=ReleaseSafe`: what each input costs Folio's own code while writing
//! (PLAN §6 "Typical writing": a warm 100 KiB note at 1080p, edits, cursor travel, scrolling
//! and reading measured apart). One sample is one input as the window handles it: the app takes it, the view
//! is painted into the draw list, zui's damage tracker compares it with the last list, and the
//! damaged pixels are drawn again, all at 1920×1080, 1×. Not measured here: the compositor, the
//! frame callback wait and the commit (a window test's work), so these are not displayed frames.
//!
//! Each workload warms up for 200 inputs, then runs three times for 1,000. It prints p50, p95,
//! p99 and the worst per run, the spread of p95 between runs (over 5% is worth a look, PLAN §6),
//! and the allocations per input (PLAN §6 wants none for cursor moves and warm redraws).
//!
//! The note is generated from a fixed seed, and the font is the embedded JetBrains Mono
//! (`test_fonts.zig`), so every machine measures the same text the same way.

const std = @import("std");
const zui = @import("zui");
const build_options = @import("build_options");
const builtin = @import("builtin");
const App = @import("App.zig");
const test_fonts = @import("test_fonts.zig");

const draw = zui.draw;
const sys = zui.os.sys;
const linux = std.os.linux;

const width = 1920;
const height = 1080;
const seed: u64 = 0xf0110;
const note_bytes = 100 * 1024;
const warmup = 200;
const runs = 3;
const samples = 1000;

const Workload = enum {
    edits,
    cursor,
    scroll,
    read,

    fn label(w: Workload) []const u8 {
        return switch (w) {
            .edits => "edits (Insert mode: letters, spaces, Enter)",
            .cursor => "cursor (j, l, k, h, on screen)",
            .scroll => "scroll (one wheel notch, down then up)",
            .read => "scroll in the reading view",
        };
    }
};

/// Counts the allocations made through it (new blocks and moves), for "allocations per input".
const Counting = struct {
    child: std.mem.Allocator,
    count: u64 = 0,

    fn allocator(c: *Counting) std.mem.Allocator {
        return .{ .ptr = c, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ret: usize) ?[*]u8 {
        const c: *Counting = @ptrCast(@alignCast(ctx));
        c.count += 1;
        return c.child.rawAlloc(len, alignment, ret);
    }

    fn resize(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret: usize) bool {
        const c: *Counting = @ptrCast(@alignCast(ctx));
        return c.child.rawResize(memory, alignment, new_len, ret);
    }

    fn remap(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret: usize) ?[*]u8 {
        const c: *Counting = @ptrCast(@alignCast(ctx));
        const moved = c.child.rawRemap(memory, alignment, new_len, ret);
        if (moved) |p| if (p != memory.ptr) {
            c.count += 1;
        };
        return moved;
    }

    fn free(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ret: usize) void {
        const c: *Counting = @ptrCast(@alignCast(ctx));
        c.child.rawFree(memory, alignment, ret);
    }
};

const words = [_][]const u8{
    "the",  "pines", "ridge",  "morning", "light", "walked", "past",   "a",      "stone", "wall",
    "and",  "then",  "water",  "tank",    "cold",  "air",    "slowly", "toward", "old",   "house",
    "rain", "of",    "path",   "narrow",  "oaks",  "west",   "under",  "clouds", "with",  "notes",
    "écrire",
    "naïve",
    "café",
    "over", "into",  "forest", "quiet",   "dog",   "bell",   "far",
};

/// The note: paragraphs of one to four lines (some long enough to wrap at 1080p), a heading now
/// and then, blank lines between; `note_bytes` or a little more.
fn makeNote(gpa: std.mem.Allocator) ![]u8 {
    var prng: std.Random.DefaultPrng = .init(seed);
    const r = prng.random();
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    while (out.items.len < note_bytes) {
        if (r.uintLessThan(u8, 6) == 0) try out.appendSlice(gpa, "## ");
        const lines = 1 + r.uintLessThan(u8, 4);
        for (0..lines) |_| {
            const n = 4 + r.uintLessThan(u16, 60);
            for (0..n) |i| {
                if (i > 0) try out.append(gpa, ' ');
                try out.appendSlice(gpa, words[r.uintLessThan(usize, words.len)]);
            }
            try out.appendSlice(gpa, ".\n");
        }
        try out.append(gpa, '\n');
    }
    return out.toOwnedSlice(gpa);
}

/// The window's work for one frame: paint, compare, draw the damaged pixels.
const Screen = struct {
    list: draw.List,
    damage: draw.Damage,
    pixels: []u32,
    canvas: draw.Canvas,
    renderer: zui.text.Renderer,
    frames: usize = 0,

    fn frame(s: *Screen, a: *App) !void {
        if (!a.changed) return;
        try a.paint(&s.list);
        const region = try s.damage.compute(&s.list, .one, width, height);
        draw.replay(&s.canvas, &s.list, region.items(), .{ .text = s.renderer.textRenderer() });
        a.changed = false;
        a.presented();
        s.frames += 1;
    }
};

/// Input `i` of workload `w`.
fn input(a: *App, w: Workload, i: usize) void {
    switch (w) {
        // A word of five letters, a space, and a new line every 60 characters, as prose is
        // typed: the line being written stays as long as a real one.
        .edits => a.typed(if (i % 60 == 59) "\n" else if (i % 6 == 5) " " else "e", 0),
        .cursor => a.typed(switch (i / 10 % 4) {
            0 => "j",
            1 => "l",
            2 => "k",
            else => "h",
        }, 0),
        .scroll, .read => {
            const r = a.view.editorRect();
            a.wheel(r.x + r.w / 2, r.y + r.h / 2, if (i / 20 % 2 == 0) 120 else -120, 0);
        },
    }
}

/// Puts the app in the state workload `w` starts from: the cursor on screen, Normal mode, or
/// Insert mode for edits.
fn begin(a: *App, w: Workload) void {
    const esc: zui.input.KeyEvent = .{ .key = .escape, .state = .pressed, .sym = zui.input.keys.keysym.escape };
    a.key(&esc);
    a.tab.ed.place(a.tab.doc.lineRange(a.view.top_line + 3).start);
    a.after(true);
    if (w == .edits) a.typed("i", 0);
    if (w == .read) a.key(&.{ .key = .r, .state = .pressed, .sym = 'r', .mods = .{ .alt = true } });
}

const Run = struct { p50: f64, p95: f64, p99: f64, max: f64, allocs: f64 };

fn measure(a: *App, s: *Screen, counting: *Counting, w: Workload, times: []u64) !Run {
    const before = counting.count;
    for (times, 0..) |*t, i| {
        const t0 = sys.monoNs();
        input(a, w, i);
        try s.frame(a);
        t.* = sys.monoNs() - t0;
    }
    const allocs = counting.count - before;
    std.mem.sort(u64, times, {}, std.sort.asc(u64));
    const ms = struct {
        fn at(ts: []const u64, q: f64) f64 {
            const idx: usize = @intFromFloat(@ceil(q * @as(f64, @floatFromInt(ts.len))) - 1);
            return @as(f64, @floatFromInt(ts[idx])) / 1e6;
        }
    }.at;
    return .{
        .p50 = ms(times, 0.50),
        .p95 = ms(times, 0.95),
        .p99 = ms(times, 0.99),
        .max = ms(times, 1.0),
        .allocs = @as(f64, @floatFromInt(allocs)) / @as(f64, @floatFromInt(times.len)),
    };
}

/// The first line of file `path` (what git said), or "unknown".
fn commitFrom(io: std.Io, path: []const u8, buf: []u8) []const u8 {
    const got = std.Io.Dir.cwd().readFile(io, path, buf) catch return "unknown";
    const line = std.mem.trim(u8, got, " \n");
    return if (line.len > 0) line else "unknown";
}

/// The CPU's model name, from /proc/cpuinfo (or "unknown").
fn cpuModel(buf: []u8) []const u8 {
    const fd = sys.open("/proc/cpuinfo", .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0) catch return "unknown";
    defer sys.close(fd);
    var len: usize = 0;
    while (len < buf.len) {
        const n = sys.read(fd, buf[len..]) catch break;
        if (n == 0) break;
        len += n;
    }
    const at = std.mem.indexOf(u8, buf[0..len], "model name") orelse return "unknown";
    const line = buf[at..len];
    const colon = std.mem.indexOfScalar(u8, line, ':') orelse return "unknown";
    const end = std.mem.indexOfScalar(u8, line, '\n') orelse line.len;
    return std.mem.trim(u8, line[colon + 1 .. end], " \t");
}

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    var counting: Counting = .{ .child = std.heap.c_allocator };
    const gpa = counting.allocator();
    var out_buf: [4096]u8 = undefined;
    var out_w: std.Io.File.Writer = .initStreaming(.stdout(), io, &out_buf);
    const out = &out_w.interface;

    // The commit measured, from `zig build bench` (git, run only then).
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    var commit_buf: [128]u8 = undefined;
    const commit = if (args.len > 1) commitFrom(io, args[1], &commit_buf) else "unknown";
    var uts: linux.utsname = undefined;
    _ = linux.uname(&uts);
    var cpu_buf: [8192]u8 = undefined;
    try out.print("folio bench: folio {s} ({s}), zui {s}, -O{s}\n", .{ build_options.version, commit, build_options.zui[0..12], @tagName(builtin.mode) });
    try out.print("machine: {s}, Linux {s}, {s}\n", .{ std.mem.sliceTo(&uts.machine, 0), std.mem.sliceTo(&uts.release, 0), cpuModel(&cpu_buf) });
    if (builtin.mode == .debug) try out.writeAll("(a Debug build: use -Doptimize=ReleaseSafe for numbers worth keeping)\n");

    const note = try makeNote(gpa);
    defer gpa.free(note);
    var fonts = test_fonts.fonts();
    var cache: zui.text.GlyphCache = try .init(gpa, .{});
    defer cache.deinit();
    var app: App = undefined;
    try app.init(gpa, io, std.Io.Dir.cwd(), "bench.md", note, null, &fonts);
    defer app.deinit();
    app.resize(width, height);
    try out.print("note: {d:.1} KiB, {d} lines, seed 0x{x}; {d}x{d} at 1x, the embedded JetBrains Mono\n", .{ @as(f64, @floatFromInt(note.len)) / 1024, app.tab.doc.lineCount(), seed, width, height });
    try out.writeAll("one input: the app takes it, paints the view, zui finds the damage, the damaged pixels are drawn\n" ++
        "(Folio's CPU work only: no compositor, no frame wait, no commit; not displayed frames)\n\n");

    const pixels = try gpa.alloc(u32, width * height);
    defer gpa.free(pixels);
    @memset(pixels, 0);
    var screen: Screen = .{
        .list = .init(gpa),
        .damage = .init(gpa),
        .pixels = pixels,
        .canvas = .init(pixels, width, height, .argb8888, .one),
        .renderer = .{ .fonts = &fonts, .cache = &cache },
    };
    defer screen.list.deinit();
    defer screen.damage.deinit();
    try screen.frame(&app);

    const times = try gpa.alloc(u64, samples);
    defer gpa.free(times);
    try out.print("{s:<44} {s:>3} {s:>8} {s:>8} {s:>8} {s:>8} {s:>12}\n", .{ "workload", "run", "p50 ms", "p95 ms", "p99 ms", "max ms", "allocs/input" });
    for (std.enums.values(Workload)) |w| {
        begin(&app, w);
        try screen.frame(&app);
        const frames = screen.frames;
        _ = try measure(&app, &screen, &counting, w, times[0..warmup]);
        // An input that draws nothing measures nothing.
        if (screen.frames - frames < warmup / 2) return error.NothingDrawn;
        var p95: [runs]f64 = @splat(0);
        for (0..runs) |r| {
            const got = try measure(&app, &screen, &counting, w, times);
            p95[r] = got.p95;
            try out.print("{s:<44} {d:>3} {d:>8.3} {d:>8.3} {d:>8.3} {d:>8.3} {d:>12.2}\n", .{ w.label(), r + 1, got.p50, got.p95, got.p99, got.max, got.allocs });
        }
        const lo = std.mem.min(f64, &p95);
        const hi = std.mem.max(f64, &p95);
        const spread = if (lo > 0) (hi / lo - 1) * 100 else 0;
        try out.print("{s:<44} p95 spread between runs {d:.1}%{s}\n", .{ "", spread, if (spread > 5) " (over 5%: worth a look)" else "" });
        try out.flush();
    }
    try out.writeAll("\nPLAN §6 target for input to client commit, which includes this work: p95 <= 2 ms, p99 <= 3.5 ms;\n" ++
        "no allocations for cursor moves and warm redraws.\n");
    try out.flush();
}
