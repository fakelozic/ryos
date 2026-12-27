//! How long each step takes, without a window: `zig build bench -- FILE...`. The bytes go through the library,
//! and after each 4 MB of them (or `BENCH_EVERY` bytes) a picture is painted, as in the window.

const std = @import("std");
const zui = @import("zui");
const vt = @import("vt");
const Look = @import("look.zig").Look;
const tab_mod = @import("tab.zig");
const fonts_mod = @import("fonts.zig");
const theme = @import("theme.zig");
const draw = zui.draw;
const sys = zui.os.sys;

pub const std_options: std.Options = .{ .signal_stack_size = zui.os.signal_stack_size, .log_level = .err };

pub fn main(init: std.process.Init) !void {
    const gpa = std.heap.c_allocator;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    var letters: fonts_mod.Letters = try .load(.of(init.minimal.environ), "");
    var cache: zui.text.GlyphCache = try .init(gpa, .{});
    var renderer: zui.text.Renderer = .{ .fonts = &letters.fonts, .cache = &cache };
    var look: Look = .init(&letters, theme.glow, 14);
    const size: [2]u32 = .{ 900, 560 };
    const grid = look.grid(size);
    const scale: draw.Scale = .{ .per120 = if (std.c.getenv("BENCH_SCALE")) |n| try std.fmt.parseInt(u32, std.mem.span(n), 10) else 120 };
    const every: usize = if (std.c.getenv("BENCH_EVERY")) |n| try std.fmt.parseInt(usize, std.mem.span(n), 10) else 4 << 20;
    const w: u32 = size[0] * scale.per120 / 120;
    const h: u32 = size[1] * scale.per120 / 120;
    const pixels = try gpa.alloc(u32, w * h);
    var list: draw.List = .init(gpa);
    var damage: draw.Damage = .init(gpa);
    std.debug.print("{d}x{d}  {s:>10} {s:>8} {s:>8} | a picture: {s:>7} {s:>7} {s:>7} {s:>7}\n", .{ grid.cols, grid.rows, "file", "MB/s", "ms", "state", "list", "damage", "pixels" });
    for (args[1..]) |path| {
        const io = init.io;
        const bytes = try std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(1 << 30));
        defer gpa.free(bytes);
        var t: tab_mod.Tab = .{ .id = 1, .gpa = gpa, .fd = -1, .pid = 0, .name = "bench", .shell = false, .t = try .init(io, gpa, .{ .cols = grid.cols, .rows = grid.rows, .max_scrollback_bytes = 10_000_000 }), .stream = undefined, .born = 0 };
        t.stream = t.t.vtStream();
        t.dress(&theme.glow);
        var spent: [5]u64 = @splat(0);
        var pictures: u64 = 0;
        var at: usize = 0;
        while (at < bytes.len) {
            const end = @min(at + every, bytes.len);
            var clock = sys.monoNs();
            while (at < end) {
                const n = @min(at + (1 << 16), end);
                t.stream.nextSlice(bytes[at..n]);
                at = n;
            }
            lap(&clock, &spent[0]);
            // A few, so that the short steps can be measured.
            for (0..4) |i| {
                if (i > 0) t.stream.nextSlice(bytes[end -| 6000..end]);
                clock = sys.monoNs();
                try t.picture();
                lap(&clock, &spent[1]);
                var tabs = [_]*tab_mod.Tab{&t};
                try look.paint(&list, size, &.{ .tabs = &tabs, .front = 0, .shown = &t, .over = .none, .above = .{}, .active = true, .maximized = false, .now = clock });
                lap(&clock, &spent[2]);
                while (letters.step(sys.monoNs()) or letters.search != null) {}
                clock = sys.monoNs();
                const change = try damage.changes(&list, scale, w, h);
                lap(&clock, &spent[3]);
                var canvas: draw.Canvas = .init(pixels, w, h, .argb8888, scale);
                if (change.todo.move) |mv| draw.movePixels(pixels, w, mv);
                draw.replay(&canvas, &list, change.todo.redraw.items(), .{ .background = .hex(0x181b1d), .text = renderer.textRenderer() });
                lap(&clock, &spent[4]);
                pictures += 1;
            }
        }
        const total = ms(spent[0]);
        std.debug.print("       {s:>10} {d:>8.0} {d:>8.1} |            {d:>7.3} {d:>7.3} {d:>7.3} {d:>7.3}\n", .{ std.fs.path.basename(path), @as(f64, @floatFromInt(bytes.len)) / 1e3 / total, total, per(spent[1], pictures), per(spent[2], pictures), per(spent[3], pictures), per(spent[4], pictures) });
        // Looking for a word in what is still there: how long until all hits are known, and the longest piece.
        if (std.c.getenv("BENCH_FIND")) |words| {
            var find: @import("find.zig").Find = .{ .clear = look.clear() };
            defer find.deinit(gpa, &t.t);
            find.words.put(gpa, std.mem.span(words));
            find.begin(gpa, &t.t, .older);
            var all: u64 = 0;
            var longest: u64 = 0;
            while (find.busy) {
                var one: u64 = 0;
                var clock = sys.monoNs();
                find.step(&t.t, 0);
                lap(&clock, &one);
                all += one;
                longest = @max(longest, one);
            }
            var buf: [48]u8 = undefined;
            std.debug.print("       finding \"{s}\": {s}, {d:.1} ms, the longest piece {d:.2} ms\n", .{ words, find.count(&buf), ms(all), ms(longest) });
        }
        damage.invalidate();
        // To compare two versions: the last picture of each file.
        if (std.c.getenv("BENCH_PICTURES")) |folder| {
            var path_buf: [512]u8 = undefined;
            const out = try std.fmt.bufPrintSentinel(&path_buf, "{s}/{s}.raw", .{ folder, std.fs.path.basename(path) }, 0);
            const fd = try sys.open(out, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true, .CLOEXEC = true }, 0o644);
            defer sys.close(fd);
            try sys.writeAll(fd, std.mem.sliceAsBytes(pixels));
        }
    }
}

fn lap(clock: *u64, to: *u64) void {
    const now = sys.monoNs();
    to.* += now - clock.*;
    clock.* = now;
}
fn ms(ns: u64) f64 {
    return @as(f64, @floatFromInt(ns)) / 1e6;
}
fn per(ns: u64, n: u64) f64 {
    return ms(ns) / @as(f64, @floatFromInt(n));
}
