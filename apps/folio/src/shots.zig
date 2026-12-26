//! `zig build shots -- DIR`: pictures of the writing view without a screen, as PNG files in DIR,
//! for comparing with design/write.html at the same sizes. Each shot opens the sample note
//! (fixtures/journal/binsar.md, read only), puts the editor in a state the reference can be put
//! in too, draws the view into a draw list and replays it onto a canvas, exactly as a frame is
//! drawn in the window. The font is the embedded JetBrains Mono (`test_fonts.zig`), so the shots
//! look the same on every machine. The window's own corners are left square, as a browser page's
//! are, so the two can be laid side by side.
//!
//!   write-1280x800   Normal mode, cursor at 5:1 (the reference's start)
//!   write-920x724    the same, narrower (the 960 px media query)
//!   write-728x724    under the 800 px query
//!   wrap-920x724     line 13 long enough to wrap, cursor on its second row
//!   insert-920x724   Insert mode at 5:7
//!   command-920x724  the `:` line with "w" typed
//!   prompt-920x724   the close prompt over a changed document
//!
//! Then the window as it floats, its corners cut by `platform/chrome.zig` the way the compositor
//! shows it, over a plain backdrop, at 1×, 1.25× and 2× (Insert mode at 920×724):
//!
//!   floating-920x724@S.png      the whole window
//!   corner-C@S.png              the corner C (tl, tr, bl, br): 40 logical px, each pixel blown up
//!   corners.txt                 the band around the tab (top left) and the badge (bottom left),
//!                               measured on the drawn pixels at 728, 920, 1000 and 1280 wide

const std = @import("std");
const zui = @import("zui");
const App = @import("App.zig");
const Shell = @import("view/Shell.zig");
const chrome = @import("platform/chrome.zig");
const test_fonts = @import("test_fonts.zig");

const draw = zui.draw;
const Io = std.Io;

/// The reference's long line for the wrap shot (ref/shoot.sh `long=12`).
pub const long_line = "Just past the stone wall, a narrow path cuts west through the oaks, then climbs past the forest rest house and the old water tank until the pines close in overhead and the ridge opens out.";

const Shot = struct {
    name: []const u8,
    size: [2]u32,
    setup: *const fn (a: *App) anyerror!void,
    /// With the sample folder open, not only the note.
    folder: bool = false,
};

const shots = [_]Shot{
    .{ .name = "write-1280x800", .size = .{ 1280, 800 }, .setup = start },
    .{ .name = "write-920x724", .size = .{ 920, 724 }, .setup = start },
    .{ .name = "write-728x724", .size = .{ 728, 724 }, .setup = start },
    .{ .name = "wrap-920x724", .size = .{ 920, 724 }, .setup = wrap },
    .{ .name = "insert-920x724", .size = .{ 920, 724 }, .setup = insert },
    .{ .name = "command-920x724", .size = .{ 920, 724 }, .setup = command },
    .{ .name = "visual-920x724", .size = .{ 920, 724 }, .setup = visual },
    .{ .name = "lines-920x724", .size = .{ 920, 724 }, .setup = visualLines },
    .{ .name = "find-920x724", .size = .{ 920, 724 }, .setup = find },
    .{ .name = "edit-920x724", .size = .{ 920, 724 }, .setup = editing },
    .{ .name = "prompt-920x724", .size = .{ 920, 724 }, .setup = prompt },
    .{ .name = "files-1280x800", .size = .{ 1280, 800 }, .setup = tabs, .folder = true },
    .{ .name = "files-920x724", .size = .{ 920, 724 }, .setup = tabs, .folder = true },
    .{ .name = "files-728x724", .size = .{ 728, 724 }, .setup = tabs, .folder = true },
    .{ .name = "files-500x724", .size = .{ 500, 724 }, .setup = sideOver, .folder = true },
    .{ .name = "hover-forest-900x500", .size = .{ 900, 500 }, .setup = hoverIn("forest"), .folder = true },
    .{ .name = "hover-dawn-900x500", .size = .{ 900, 500 }, .setup = hoverIn("dawn"), .folder = true },
    .{ .name = "hover-night-900x500", .size = .{ 900, 500 }, .setup = hoverIn("night"), .folder = true },
    .{ .name = "hover-glow-900x500", .size = .{ 900, 500 }, .setup = hoverIn("glow"), .folder = true },
    .{ .name = "hover-glow-light-900x500", .size = .{ 900, 500 }, .setup = hoverIn("glow-light"), .folder = true },
    .{ .name = "glow-1280x800", .size = .{ 1280, 800 }, .setup = hoverIn("glow"), .folder = true },
    .{ .name = "glow-light-1280x800", .size = .{ 1280, 800 }, .setup = hoverIn("glow-light"), .folder = true },
    .{ .name = "ryos-1280x800", .size = .{ 1280, 800 }, .setup = inRyos(true), .folder = true },
    .{ .name = "ryos-light-1280x800", .size = .{ 1280, 800 }, .setup = inRyos(false), .folder = true },
    .{ .name = "ryos-themes-1280x800", .size = .{ 1280, 800 }, .setup = ryosThemes, .folder = true },
    .{ .name = "menu-1280x800", .size = .{ 1280, 800 }, .setup = menu, .folder = true },
    .{ .name = "themes-1280x800", .size = .{ 1280, 800 }, .setup = pickTheme, .folder = true },
    .{ .name = "fonts-1280x800", .size = .{ 1280, 800 }, .setup = pickFont, .folder = true },
    .{ .name = "help-1280x800", .size = .{ 1280, 800 }, .setup = help, .folder = true },
    .{ .name = "open-1280x800", .size = .{ 1280, 800 }, .setup = browse, .folder = true },
    .{ .name = "themes-first-1280x800", .size = .{ 1280, 800 }, .setup = themes, .folder = true },
    .{ .name = "new-1280x800", .size = .{ 1280, 800 }, .setup = newNote, .folder = true },
    .{ .name = "search-1280x800", .size = .{ 1280, 800 }, .setup = search, .folder = true },
    .{ .name = "tags-1280x800", .size = .{ 1280, 800 }, .setup = tagList, .folder = true },
    .{ .name = "search-500x724", .size = .{ 500, 724 }, .setup = search, .folder = true },
    .{ .name = "found-1280x800", .size = .{ 1280, 800 }, .setup = foundPlace, .folder = true },
    .{ .name = "read-1280x800", .size = .{ 1280, 800 }, .setup = read, .folder = true },
    .{ .name = "read-920x724", .size = .{ 920, 724 }, .setup = read },
    .{ .name = "read-500x724", .size = .{ 500, 724 }, .setup = read, .folder = true },
    .{ .name = "read-728x724", .size = .{ 728, 724 }, .setup = read },
    .{ .name = "kinds-1280x1500", .size = .{ 1280, 1500 }, .setup = kinds },
    .{ .name = "light-1280x1500", .size = .{ 1280, 1500 }, .setup = kindsLight },
    .{ .name = "source-1280x1500", .size = .{ 1280, 1500 }, .setup = kindsSource },
    .{ .name = "save-1280x800", .size = .{ 1280, 800 }, .setup = saveNew, .folder = true },
    .{ .name = "save-first-900x620", .size = .{ 900, 620 }, .setup = saveFirst, .folder = true },
    .{ .name = "save-text-900x620", .size = .{ 900, 620 }, .setup = saveText, .folder = true },
    .{ .name = "save-long-420x400", .size = .{ 420, 400 }, .setup = saveLong, .folder = true },
    .{ .name = "new-notes-1280x800", .size = .{ 1280, 800 }, .setup = newNotes, .folder = true },
    .{ .name = "trash-900x620", .size = .{ 900, 620 }, .setup = askTrash, .folder = true },
    .{ .name = "row-menu-900x620", .size = .{ 900, 620 }, .setup = rowMenu, .folder = true },
    .{ .name = "gone-1280x800", .size = .{ 1280, 800 }, .setup = gone, .folder = true },
    .{ .name = "gone-728x500", .size = .{ 728, 500 }, .setup = goneNarrow, .folder = true },
    .{ .name = "gone-focus-900x620", .size = .{ 900, 620 }, .setup = goneFocus, .folder = true },
    .{ .name = "focus-1280x800", .size = .{ 1280, 800 }, .setup = focus, .folder = true },
};

/// Line `line` (0-based) column `col` (bytes, ASCII lines), as the reference's `cur=` puts it.
fn at(a: *App, line: usize, col: usize) void {
    a.tab.ed.place(a.tab.doc.lineRange(line).start + col);
    a.after(true);
}

fn start(a: *App) !void {
    at(a, 4, 0);
}

fn wrap(a: *App) !void {
    try a.tab.doc.replace(a.tab.doc.lineRange(12), long_line);
    a.after(false);
    at(a, 12, 30);
    // The reference was measured before any edit: the file is as on disk there.
    a.tab.doc.markSaved(a.tab.doc.state);
    a.after(false);
}

fn visual(a: *App) !void {
    try wrap(a);
    a.typed("v3je", 0);
}

fn visualLines(a: *App) !void {
    at(a, 4, 3);
    a.typed("V5j", 0);
}

fn find(a: *App) !void {
    at(a, 0, 0);
    a.typed("/the", 0);
    a.key(&.{ .key = .enter, .state = .pressed, .sym = zui.input.keys.keysym.enter, .serial = 1 });
    a.typed("/pines", 0);
}

fn editing(a: *App) !void {
    a.toggleVim();
    at(a, 4, 6);
    a.tab.ed.dragTo(a.tab.doc.lineRange(6).start + 9);
    a.after(true);
}

fn insert(a: *App) !void {
    at(a, 4, 6);
    a.typed("i", 0);
}

fn command(a: *App) !void {
    at(a, 4, 0);
    a.typed(":", 0);
    a.typed("w", 0);
}

fn prompt(a: *App) !void {
    at(a, 4, 0);
    a.typed("i", 0);
    a.typed("Early. ", 0);
    const esc: zui.input.KeyEvent = .{ .key = .escape, .state = .pressed, .sym = zui.input.keys.keysym.escape };
    a.key(&esc);
    a.closeAsked();
}

fn tabs(a: *App) !void {
    for ([_][]const u8{ ":e todo.md", ":e journal/monsoon.md", ":e scratch.txt", ":bp", ":bp", ":bp" }) |line| try enter(a, line);
    at(a, 4, 0);
    a.typed("ix", 0);
    a.key(&.{ .key = .escape, .state = .pressed, .sym = zui.input.keys.keysym.escape });
    try rest(a, .{ .tab = a.tabs.items[1].id });
}

/// As it is in RyOS in Pond, before a theme was chosen.
fn inRyos(comptime dark: bool) *const fn (*App) anyerror!void {
    return struct {
        fn setup(a: *App) !void {
            a.follow(zui.dbus.look.sample(dark));
            try hoverIn("system")(a);
        }
    }.setup;
}

fn ryosThemes(a: *App) !void {
    try inRyos(false)(a);
    try pickTheme(a);
}

/// In a scheme, the pointer on the file under the one in front.
fn hoverIn(comptime scheme: []const u8) *const fn (*App) anyerror!void {
    return struct {
        fn setup(a: *App) !void {
            try enter(a, ":colo " ++ scheme);
            for ([_][]const u8{ ":e journal/monsoon.md", ":e todo.md", ":e README.md" }) |line| try enter(a, line);
            const tree = &a.tree.?;
            try rest(a, .{ .row = .{ .version = tree.version, .index = @intCast(tree.rowOf("scratch.txt").?) } });
        }
    }.setup;
}

fn enter(a: *App, line: []const u8) !void {
    a.typed(line, 0);
    a.key(&.{ .key = .enter, .state = .pressed, .sym = zui.input.keys.keysym.enter, .serial = 1 });
}

/// The pointer on something.
fn rest(a: *App, target: Shell.Target) !void {
    var list: draw.List = .init(a.gpa);
    defer list.deinit();
    try a.paint(&list);
    a.presented();
    const r = a.shell.rectOf(target) orelse return;
    a.pointTo(r.x + r.w / 2, r.y + r.h / 2);
}

fn click(a: *App, target: Shell.Target) !void {
    try rest(a, target);
    _ = a.press(a.pointer.?[0], a.pointer.?[1], .{});
}

fn sideOver(a: *App) !void {
    try click(a, .panel);
}

fn menu(a: *App) !void {
    try click(a, .menu);
    try rest(a, .{ .item = 3 });
}

fn themes(a: *App) !void {
    try enter(a, ":colo");
}

fn saveFirst(a: *App) !void {
    try enter(a, ":new");
    a.typed("Milk, tea, a new notebook", 0);
    a.ask(.save_as, "");
}

fn saveNew(a: *App) !void {
    try saveFirst(a);
    a.typed("hello", 3);
}

fn saveText(a: *App) !void {
    try enter(a, ":colo glow");
    try saveNew(a);
    try click(a, .{ .item = 1 });
}

fn saveLong(a: *App) !void {
    try saveFirst(a);
    a.typed("journal/2026/december/what we ate on the way to the old water tank", 3);
    try rest(a, .{ .item = 1 });
}

fn askTrash(a: *App) !void {
    try enter(a, ":trash");
}

fn rowMenu(a: *App) !void {
    const tree = &a.tree.?;
    try rest(a, .{ .row = .{ .version = tree.version, .index = @intCast(tree.rowOf("journal/binsar.md").?) } });
    a.pressRight(a.pointer.?[0], a.pointer.?[1]);
    try rest(a, .{ .item = 0 });
}

/// What is said after a file went to the Trash. None does: only the words are there.
fn gone(a: *App) !void {
    const path = try a.gpa.dupe(u8, "/notes/first-light.md");
    a.gone = .{
        .ref = .{ .trash = try a.gpa.dupeSentinel(u8, "", 0), .name = try a.gpa.dupeSentinel(u8, "", 0) },
        .path = path,
        .open = true,
        .front = true,
        .tab = a.tab.id,
        .version = a.tab.doc.version,
    };
}

fn goneNarrow(a: *App) !void {
    try gone(a);
    try rest(a, .undo);
}

fn goneFocus(a: *App) !void {
    try gone(a);
    try focus(a);
}

fn newNotes(a: *App) !void {
    try click(a, .menu);
    try click(a, .{ .item = 10 });
    try rest(a, .{ .item = 1 });
}

fn pickTheme(a: *App) !void {
    try themes(a);
    for (0..5) |_| a.key(&.{ .key = .down, .state = .pressed, .sym = zui.input.keys.keysym.down, .serial = 2 });
}

fn pickFont(a: *App) !void {
    try enter(a, ":font");
    a.key(&.{ .key = .down, .state = .pressed, .sym = zui.input.keys.keysym.down, .serial = 2 });
}

fn help(a: *App) !void {
    try enter(a, ":help");
}

fn browse(a: *App) !void {
    try click(a, .open);
}

fn answers(a: *App) !void {
    while (!a.over.find.done or a.over.find.old) {
        _ = a.tick(zui.os.sys.monoNs());
        zui.os.sys.sleepNs(std.time.ns_per_ms);
    }
}

fn search(a: *App) !void {
    a.openFinder(.notes);
    a.typed("light", 1);
    try answers(a);
}

fn tagList(a: *App) !void {
    a.openFinder(.tag);
    a.typed("tr", 1);
    try answers(a);
}

fn foundPlace(a: *App) !void {
    a.openFinder(.notes);
    a.typed("ridge", 1);
    try answers(a);
    a.key(&.{ .key = .enter, .state = .pressed, .sym = zui.input.keys.keysym.enter, .serial = 3 });
}

fn newNote(a: *App) !void {
    try click(a, .new);
}

fn read(a: *App) !void {
    at(a, 4, 0);
    a.key(&.{ .key = .r, .state = .pressed, .sym = 'r', .mods = .{ .alt = true }, .serial = 2 });
}

/// Every kind of thing Markdown has.
const every_kind =
    \\# Kinds of things
    \\
    \\A paragraph with **bold**, *italic*, `code`, ~~gone~~ and a [link](a.md), that goes
    \\on for long enough to wrap in the window, with a hard break\
    \\here &mdash; and <https://example.org/a_b>.
    \\
    \\1. First
    \\2. Second, with more in it:
    \\
    \\   - a circle
    \\     - a square, and a line that is long enough to go on in a second row under its own start, not under the sign
    \\   - [x] done
    \\   - [ ] not done, and long enough to wrap: the second row starts under the words of the first and not under the box
    \\3. Third
    \\
    \\> A quote, *with some* **weight** in it.
    \\>
    \\> > One in it.
    \\>
    \\> - and a list
    \\
    \\```zig
    \\const a = 1;
    \\
    \\  if (a) b();
    \\```
    \\
    \\| Film | Speed | Notes |
    \\|:-----|:-----:|------:|
    \\| HP5 | 400 | the one for *everything* |
    \\| Portra | 160 | people |
    \\| Ektar | 100 | [reds](x) |
    \\
    \\---
    \\
    \\### Smaller
    \\
    \\<div class="x">
    \\  raw & inert
    \\</div>
    \\
    \\![a picture](pines.png) stays as it is written.
    \\
;

fn kindsLight(a: *App) !void {
    try kindsSource(a);
    try enter(a, ":colo dawn");
    try enter(a, ":font ubuntu");
    try read(a);
}

fn kindsSource(a: *App) !void {
    const d = &a.tab.doc;
    try d.replace(.{ .start = 0, .end = d.len() }, every_kind);
    at(a, 0, 0);
}

fn kinds(a: *App) !void {
    try kindsSource(a);
    try read(a);
}

fn focus(a: *App) !void {
    try enter(a, ":Zen");
    at(a, 4, 0);
}

pub fn main(init: std.process.Init) !void {
    const gpa = std.heap.c_allocator;
    const io = init.io;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len < 3) {
        std.debug.print("usage: folio-shots NOTE DIR (zig build shots -- DIR)\n", .{});
        std.process.exit(1);
    }
    const cwd = Io.Dir.cwd();
    const note = try cwd.readFileAlloc(io, args[1], gpa, .limited(1 << 20));
    defer gpa.free(note);
    try cwd.createDirPath(io, args[2]);
    var out = try cwd.openDir(io, args[2], .{});
    defer out.close(io);

    var fonts = test_fonts.fonts();
    var cache: zui.text.GlyphCache = try .init(gpa, .{});
    defer cache.deinit();
    var renderer: zui.text.Renderer = .{ .fonts = &fonts, .cache = &cache };

    for (shots) |shot| {
        var app: App = undefined;
        // The status bar shows the folder and the name, as the reference does.
        if (shot.folder) {
            try app.init(gpa, io, cwd, "", "", null, &fonts);
        } else try app.init(gpa, io, cwd, "journal/binsar.md", note, null, &fonts);
        defer app.deinit();
        app.resize(@floatFromInt(shot.size[0]), @floatFromInt(shot.size[1]));
        if (shot.folder) {
            const root = std.fs.path.dirname(std.fs.path.dirname(args[1]).?).?;
            app.openFolder(root);
            app.home = try gpa.dupe(u8, std.fs.path.dirname(app.tree.?.root).?);
            _ = app.openFile(args[1]);
        }
        try shot.setup(&app);
        // The words are counted between frames.
        for (0..100) |_| _ = app.tick(1);
        var list: draw.List = .init(gpa);
        defer list.deinit();
        try app.paint(&list);

        const w = shot.size[0];
        const h = shot.size[1];
        const pixels = try gpa.alloc(u32, w * h);
        defer gpa.free(pixels);
        @memset(pixels, 0);
        var canvas: draw.Canvas = .init(pixels, w, h, .argb8888, .whole(1));
        draw.replay(&canvas, &list, &.{draw.DeviceRect.whole(w, h)}, .{ .text = renderer.textRenderer() });
        const rgba = try draw.golden.toRgba(gpa, &canvas);
        defer gpa.free(rgba);
        const png = try draw.png.encode(gpa, w, h, rgba);
        defer gpa.free(png);
        var name_buf: [64]u8 = undefined;
        const file = try std.fmt.bufPrint(&name_buf, "{s}.png", .{shot.name});
        try out.writeFile(io, .{ .sub_path = file, .data = png });
        std.debug.print("{s}/{s}\n", .{ args[2], file });
    }

    try floating(gpa, io, out, args[2], note, &fonts, &renderer);
}

// ── The floating window's corners ──

/// What a cut corner shows through: a plain desktop.
const backdrop: u32 = 0xff6c7a89;

const scales = [_]struct { scale: draw.Scale, name: []const u8 }{
    .{ .scale = .one, .name = "1x" },
    .{ .scale = .{ .per120 = 150 }, .name = "1.25x" },
    .{ .scale = .whole(2), .name = "2x" },
};

/// A whole frame at `scale`, as the window draws it while it floats.
const Frame = struct {
    pixels: []u32,
    w: usize,
    h: usize,

    fn render(gpa: std.mem.Allocator, a: *App, renderer: *zui.text.Renderer, size: [2]u32, scale: draw.Scale) !Frame {
        var list: draw.List = .init(gpa);
        defer list.deinit();
        try a.paint(&list);
        const dev = scale.bufferSize(size[0], size[1]);
        const w: usize = dev[0];
        const h: usize = dev[1];
        const pixels = try gpa.alloc(u32, w * h);
        @memset(pixels, 0);
        var canvas: draw.Canvas = .init(pixels, w, h, .argb8888, scale);
        const whole = draw.DeviceRect.whole(w, h);
        draw.replay(&canvas, &list, &.{whole}, .{ .text = renderer.textRenderer() });
        chrome.cutCorners(pixels, w, h, scale, size, &.{whole});
        return .{ .pixels = pixels, .w = w, .h = h };
    }

    fn at(f: Frame, x: i64, y: i64) u32 {
        if (x < 0 or y < 0 or x >= f.w or y >= f.h) return 0;
        return f.pixels[@as(usize, @intCast(y)) * f.w + @as(usize, @intCast(x))];
    }
};

/// Premultiplied `px` over the backdrop.
fn over(px: u32) u32 {
    const a = px >> 24;
    var out: u32 = 0xff000000;
    for ([_]u5{ 0, 8, 16 }) |sh| {
        const s = px >> sh & 0xff;
        const b = backdrop >> sh & 0xff;
        out |= @as(u32, @min(255, s + (b * (255 - a) + 127) / 255)) << sh;
    }
    return out;
}

fn writePng(gpa: std.mem.Allocator, io: Io, out: Io.Dir, dir_name: []const u8, name: []const u8, pixels: []u32, w: usize, h: usize) !void {
    var canvas: draw.Canvas = .init(pixels, w, h, .argb8888, .one);
    const rgba = try draw.golden.toRgba(gpa, &canvas);
    defer gpa.free(rgba);
    const png = try draw.png.encode(gpa, @intCast(w), @intCast(h), rgba);
    defer gpa.free(png);
    try out.writeFile(io, .{ .sub_path = name, .data = png });
    std.debug.print("{s}/{s}\n", .{ dir_name, name });
}

/// How far along a run of values the first crossing of one half lies, in pixels from the run's
/// start edge (pixel i's centre is at i + 0.5); 0 when the first value already reaches it.
fn crossing(values: []const f32) ?f32 {
    if (values.len == 0) return null;
    if (values[0] >= 0.5) return 0;
    for (values[0 .. values.len - 1], values[1..], 0..) |a, b, i| {
        if (a < 0.5 and b >= 0.5) return @as(f32, @floatFromInt(i)) + 0.5 + (0.5 - a) / (b - a);
    }
    return null;
}

/// How much of the way from `from` to `to` a pixel's colour is (both opaque).
fn toward(px: u32, from: draw.Color, to: draw.Color) f32 {
    const f = from.premultiplied();
    const t = to.premultiplied();
    const p = [3]f32{ @floatFromInt(px >> 16 & 0xff), @floatFromInt(px >> 8 & 0xff), @floatFromInt(px & 0xff) };
    const a = [3]f32{ @floatFromInt(f.r), @floatFromInt(f.g), @floatFromInt(f.b) };
    const b = [3]f32{ @floatFromInt(t.r), @floatFromInt(t.g), @floatFromInt(t.b) };
    var num: f32 = 0;
    var den: f32 = 0;
    for (p, a, b) |pc, ac, bc| {
        num += (pc - ac) * (bc - ac);
        den += (bc - ac) * (bc - ac);
    }
    return num / den;
}

/// `crossing` for an edge seen from the far end: the last place the values rise through one half,
/// found by walking back from the end, so that nothing nearer the start (the window's outline)
/// can pass for the edge.
fn lastCrossing(values: []const f32) ?f32 {
    var i = values.len;
    while (i >= 2) : (i -= 1) {
        const a = values[i - 2];
        const b = values[i - 1];
        if (a < 0.5 and b >= 0.5) return @as(f32, @floatFromInt(i - 2)) + 0.5 + (0.5 - a) / (b - a);
    }
    return null;
}

const Measured = struct { side_x: f32, side_y: f32, diagonal: f32 };

/// The band between the window's edge and the box `box` (device pixels, corner radius `r`) of
/// colour `fill` on `ground`, at the top-left or bottom-left corner, read off the pixels: along a
/// row and a column just past the box's corner curve, and along the 45° line through the box's
/// corner, where the curve faces the window's corner.
fn measure(f: Frame, box: draw.DeviceRect, r: f32, ground: draw.Color, fill: draw.Color, top: bool) !Measured {
    var vals: [256]f32 = undefined;
    const h: i64 = @intCast(f.h);
    // Rows counted inward from the window's top or bottom edge.
    const row = struct {
        fn of(hh: i64, is_top: bool, j: i64) i64 {
            return if (is_top) j else hh - 1 - j;
        }
    }.of;
    const bx: i64 = box.x0;
    const by: i64 = if (top) box.y0 else h - box.y1; // the box's edge, from the window's
    const past: i64 = @intFromFloat(@ceil(r) + 1);
    // Along the row just past the corner curve: the window's edge is the buffer's.
    for (0..@intCast(bx + 4)) |i| vals[i] = toward(f.at(@intCast(i), row(h, top, by + past)), ground, fill);
    const side_x = (lastCrossing(vals[0..@intCast(bx + 4)]) orelse return error.NoEdge);
    for (0..@intCast(by + 4)) |j| vals[j] = toward(f.at(bx + past, row(h, top, @intCast(j))), ground, fill);
    const side_y = (lastCrossing(vals[0..@intCast(by + 4)]) orelse return error.NoEdge);
    // The 45° line through pixel centres that passes the box corner's diagonal point.
    const k = bx - by;
    const n: usize = @intCast(@min(by, bx) + past + 2);
    var alpha: [256]f32 = undefined;
    var j: usize = 0;
    var first: i64 = 0;
    if (k < 0) first = -k;
    while (j < n) : (j += 1) {
        const jj = first + @as(i64, @intCast(j));
        const px = f.at(jj + k, row(h, top, jj));
        alpha[j] = @as(f32, @floatFromInt(px >> 24)) / 255;
        vals[j] = toward(px, ground, fill);
    }
    const out_at = crossing(alpha[0..n]) orelse return error.NoEdge;
    const in_at = lastCrossing(vals[0..n]) orelse return error.NoEdge;
    return .{ .side_x = side_x, .side_y = side_y, .diagonal = (in_at - out_at) * std.math.sqrt2 };
}

fn floating(gpa: std.mem.Allocator, io: Io, out: Io.Dir, dir_name: []const u8, note: []const u8, fonts: *const zui.text.Fonts, renderer: *zui.text.Renderer) !void {
    var report: Io.Writer.Allocating = .init(gpa);
    defer report.deinit();
    const rw = &report.writer;
    try rw.print("window corner: radius {d}, exponent {d:.4}\n", .{ chrome.radius, chrome.exponent });
    try rw.print("button: radius 5, exponent {d:.4}; badge: radius 4, exponent {d:.4}\n", .{ Shell.curve, Shell.curve });
    try rw.print("device px: sides x and y, diagonal (pixels | geometry); mean of sides\n", .{});

    const sizes = [_][2]u32{ .{ 728, 724 }, .{ 920, 724 }, .{ 1000, 724 }, .{ 1280, 800 } };
    for (sizes) |size| for (scales) |sc| {
        var app: App = undefined;
        try app.init(gpa, io, Io.Dir.cwd(), "journal/binsar.md", note, null, fonts);
        defer app.deinit();
        app.resize(@floatFromInt(size[0]), @floatFromInt(size[1]));
        try insert(&app);
        {
            // The pointer on the first button, so that its box shows.
            var list: draw.List = .init(gpa);
            defer list.deinit();
            try app.paint(&list);
            app.presented();
            const r = app.shell.rectOf(.panel).?;
            app.pointTo(r.x + 5, r.y + 5);
        }
        const frame = try Frame.render(gpa, &app, renderer, size, sc.scale);
        defer gpa.free(frame.pixels);
        const v = &app.view;
        const t = v.theme;
        const window = draw.canvas.Shape.init((draw.Rect{ .w = @floatFromInt(size[0]), .h = @floatFromInt(size[1]) }).snap(sc.scale), sc.scale.px(chrome.radius), chrome.exponent);
        const parts = [_]struct { name: []const u8, rect: draw.Rect, r: f32, e: f32, fill: draw.Color, corner: chrome.Corner }{
            .{ .name = "panel", .rect = app.shell.rectOf(.panel).?, .r = v.m.tab_radius, .e = Shell.curve, .fill = t.current, .corner = .top_left },
            .{ .name = "badge", .rect = app.shell.rectOf(.mode).?, .r = v.m.badge_radius, .e = Shell.curve, .fill = t.badgeFor(.insert), .corner = .bottom_left },
        };
        for (parts) |part| {
            const box = part.rect.snap(sc.scale);
            const r = sc.scale.px(part.r);
            const got = try measure(frame, box, r, t.strip, part.fill, part.corner == .top_left);
            const geo = chrome.band(window, draw.canvas.Shape.init(box, r, part.e), part.corner);
            try rw.print("{d}x{d} @{s: <5} {s}  x {d: >5.2}  y {d: >5.2}  diagonal {d: >5.2} | {d: >5.2}  mean {d: >5.2}  (diag - mean {d: >5.2}; band {d:.2}..{d:.2})\n", .{
                size[0], size[1], sc.name, part.name, got.side_x, got.side_y, got.diagonal, geo.diagonal, (got.side_x + got.side_y) / 2, got.diagonal - (got.side_x + got.side_y) / 2, geo.least, geo.most,
            });
        }
        if (size[0] != 920) continue;

        // The whole window over the backdrop, and its four corners blown up.
        const shown = try gpa.alloc(u32, frame.w * frame.h);
        defer gpa.free(shown);
        for (shown, frame.pixels) |*o, px| o.* = over(px);
        var name_buf: [64]u8 = undefined;
        try writePng(gpa, io, out, dir_name, try std.fmt.bufPrint(&name_buf, "floating-920x724@{s}.png", .{sc.name}), shown, frame.w, frame.h);
        const crop: usize = @intFromFloat(@round(sc.scale.px(40)));
        const zoom: usize = @max(1, 320 / crop);
        const big = try gpa.alloc(u32, crop * zoom * crop * zoom);
        defer gpa.free(big);
        const corners = [_]struct { name: []const u8, x: usize, y: usize }{
            .{ .name = "tl", .x = 0, .y = 0 },
            .{ .name = "tr", .x = frame.w - crop, .y = 0 },
            .{ .name = "bl", .x = 0, .y = frame.h - crop },
            .{ .name = "br", .x = frame.w - crop, .y = frame.h - crop },
        };
        for (corners) |c| {
            for (0..crop * zoom) |y| for (0..crop * zoom) |x| {
                big[y * crop * zoom + x] = shown[(c.y + y / zoom) * frame.w + c.x + x / zoom];
            };
            try writePng(gpa, io, out, dir_name, try std.fmt.bufPrint(&name_buf, "corner-{s}@{s}.png", .{ c.name, sc.name }), big, crop * zoom, crop * zoom);
        }
    };
    try out.writeFile(io, .{ .sub_path = "corners.txt", .data = report.written() });
    std.debug.print("{s}/corners.txt\n{s}", .{ dir_name, report.written() });
}
