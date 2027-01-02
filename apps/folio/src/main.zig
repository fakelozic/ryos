//! folio: a keyboard-first Markdown and text editor for Linux, on zui. `folio [FOLDER | FILE...]`.
//!
//! This file is the command line: it reads the arguments, opens the files (or starts an empty
//! buffer for a file that doesn't exist yet) or the folder, and runs the window
//! (`platform/Window.zig`) until it closes. Problems found before the window opens go to stderr,
//! with exit status 1.
//!
//! **Stopping with unsaved changes.** When the window fails for good (the compositor is gone)
//! or a stop signal comes (SIGTERM, SIGHUP, SIGINT: a session ending, a kill, Ctrl+C in the
//! terminal), unsaved changes go to their recovery copies first (`Recovery.zig`), and folio puts
//! them back when it starts again. When that can't be written, they go to a rescue copy
//! beside the file (`rescue.zig`), and stderr says where; the status bar says so on the next open.
//! Exit status 1 for a failed window, 128 + the signal for a signal.
//!
//! `FOLIO_TRACE=1` prints, on stderr, when the first frame went out and, at the end, how many
//! frames were drawn and how often the loop slept: for measuring on a real compositor.

const std = @import("std");
const builtin = @import("builtin");
const zui = @import("zui");
const core = @import("core");
const build_options = @import("build_options");
const App = @import("App.zig");
const Window = @import("platform/Window.zig");
const files = @import("files.zig");
const fonts_mod = @import("view/fonts.zig");
const rescue = @import("rescue.zig");
const ended = @import("shared").ended;

const Io = std.Io;
const surface = zui.surface;
const input = zui.input;
const sys = zui.os.sys;
const disk = core.disk;

/// Less memory in every thread (see `zui.os.signal_stack_size`).
pub const std_options: std.Options = .{ .enable_segfault_handler = false, .allow_stack_tracing = false, .signal_stack_size = zui.os.signal_stack_size };

const usage =
    \\Usage: folio [FOLDER | FILE...]
    \\
    \\Opens a folder of notes, or files (Markdown or plain text), for editing. Without
    \\either it opens the folder used last. A FILE that doesn't exist yet opens empty;
    \\saving creates it. F1 in the window shows the keys.
    \\
    \\  --version   show folio's and zui's versions
    \\  --licenses  show the licences of the fonts in it
    \\  --help      show this
    \\
;

const commit = @embedFile("commit");
const version_line = "folio " ++ build_options.version ++ (if (commit.len > 0) " (commit " ++ commit ++ ", zui " else " (zui ") ++ build_options.zui[0..7] ++ ")\n";

/// The fonts are in the program: so are the words that have to go with them.
const licenses = l: {
    var s: []const u8 = "The fonts in folio, unchanged from their releases, and their licences.\n";
    for ([_][2][]const u8{
        .{ "JetBrains Mono", @embedFile("OFL-JetBrainsMono") },
        .{ "Inter", @embedFile("OFL-Inter") },
        .{ "Geist", @embedFile("OFL-Geist") },
        .{ "Ubuntu", @embedFile("UFL-Ubuntu-copyright") ++ "\n" ++ @embedFile("UFL-Ubuntu") },
    }) |f| s = s ++ "\n==== " ++ f[0] ++ " ====\n\n" ++ f[1];
    break :l s;
};

/// What the command line asks for.
pub const Ask = union(enum) {
    version,
    licenses,
    help,
    /// The paths given. None: the last folder.
    open: []const []const u8,
    /// A mistake in the arguments: the message for stderr.
    wrong: []const u8,
};

/// `room` holds the paths, and is as long as `args`.
pub fn parseArgs(args: []const []const u8, room: [][]const u8) Ask {
    var n: usize = 0;
    var only_files = false;
    for (args[@min(args.len, 1)..]) |a| {
        if (!only_files and std.mem.eql(u8, a, "--")) {
            only_files = true;
            continue;
        }
        if (!only_files and (std.mem.eql(u8, a, "--version") or std.mem.eql(u8, a, "-V"))) return .version;
        if (!only_files and std.mem.eql(u8, a, "--licenses")) return .licenses;
        if (!only_files and (std.mem.eql(u8, a, "--help") or std.mem.eql(u8, a, "-h"))) return .help;
        if (!only_files and a.len > 1 and a[0] == '-') return .{ .wrong = "folio: unknown option (see folio --help)\n" };
        if (a.len == 0) return .{ .wrong = "folio: an empty name opens nothing\n" };
        room[n] = a;
        n += 1;
    }
    return .{ .open = room[0..n] };
}

/// The line stderr gets for what `files.find` found, or null to go on.
fn refusal(found: files.Found, path: []const u8, buf: []u8) ?[]const u8 {
    return switch (found) {
        .file, .new => return null,
        .folder => std.fmt.bufPrint(buf, "folio: {s} is a folder: open it by itself, without files.\n", .{path}),
        .problem => |p| switch (p) {
            .binary => std.fmt.bufPrint(buf, "folio: {s} looks binary (it has NUL bytes). folio opens text only.\n", .{path}),
            .not_utf8 => std.fmt.bufPrint(buf, "folio: {s} isn't UTF-8 text. folio opens UTF-8 only.\n", .{path}),
            .too_big => std.fmt.bufPrint(buf, "folio: {s} is over {d} MiB, more than folio opens.\n", .{ path, disk.max_bytes >> 20 }),
        },
        .failed => |err| std.fmt.bufPrint(buf, "folio: can't open {s}: {s}\n", .{ path, @errorName(err) }),
    } catch "folio: can't open that file\n";
}

pub fn main(init: std.process.Init) !void {
    const started = sys.monoNs();
    const io = init.io;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    switch (parseArgs(args, try init.arena.allocator().alloc([]const u8, args.len))) {
        .version => return say(io, .stdout(), version_line),
        .licenses => return say(io, .stdout(), licenses),
        .help => return say(io, .stdout(), usage),
        .wrong => |line| {
            say(io, .stderr(), line);
            std.process.exit(1);
        },
        .open => |paths| std.process.exit(run(io, init.minimal.environ, paths, started)),
    }
}

/// Writes `line` to `file`, or nothing if it can't. At the file's own offset: a positional
/// writer (`Writer.init`) would start at 0 and, with `2> log`, write over the trace lines before.
fn say(io: Io, file: Io.File, line: []const u8) void {
    var buf: [256]u8 = undefined;
    var w: Io.File.Writer = .initStreaming(file, io, &buf);
    w.interface.writeAll(line) catch {};
    w.interface.flush() catch {};
}

var debug_allocator: std.heap.DebugAllocator(.{}) = .init;

/// Opens the window's document from the file's bytes (`held`; null for a new file), then lets
/// them go: the document has its own copy, and keeping both held a file twice for the whole
/// session (review A8). On an error `held` is left to the caller.
fn openDocument(app: *App, gpa: std.mem.Allocator, io: Io, dir: Io.Dir, path: []const u8, held: *?[]const u8, identity: ?disk.Identity, fonts: *const zui.text.Fonts) !void {
    try app.init(gpa, io, dir, path, held.* orelse "", identity, fonts);
    if (held.*) |b| gpa.free(b);
    held.* = null;
}

/// Opens `paths` and runs the window until it closes; the exit status.
fn run(io: Io, environ: std.process.Environ, paths: []const []const u8, started: u64) u8 {
    const gpa = if (builtin.mode == .debug) debug_allocator.allocator() else std.heap.c_allocator;
    defer if (builtin.mode == .debug) {
        _ = debug_allocator.deinit();
    };
    const env: sys.Environ = .of(environ);
    const trace = env.get("FOLIO_TRACE") != null;
    var line: [600]u8 = undefined;
    const dir = Io.Dir.cwd();
    // One folder, or files.
    const first = if (paths.len > 0) paths[0] else "";
    const found: files.Found = if (paths.len > 0) files.find(io, gpa, dir, first) else .folder;
    // The first file's bytes, until the document has its own copy (`openDocument`).
    var held: ?[]const u8 = if (found == .file) found.file.bytes else null;
    defer if (held) |b| gpa.free(b);
    if (paths.len != 1 or found != .folder) for (paths, 0..) |path, i| {
        const its = if (i == 0) found else files.find(io, gpa, dir, path);
        defer if (i > 0 and its == .file) gpa.free(its.file.bytes);
        if (refusal(its, path, &line)) |words| {
            say(io, .stderr(), words);
            return 1;
        }
    };
    const identity: ?disk.Identity = if (found == .file) found.file.identity else null;

    // Without a chosen theme it looks like the desktop. Asked first, so the answer is there when the fonts are.
    var desk: zui.dbus.look.Follow = .init(gpa, env);
    defer desk.deinit();
    var fonts = fonts_mod.load(env);
    fonts.emoji = zui.text.desktop.emoji(env);
    var cache: zui.text.GlyphCache = zui.text.GlyphCache.init(gpa, .{}) catch return oom(io);
    defer cache.deinit();

    // From here a stop signal waits for the loop, which keeps unsaved changes first. Before the app: a text that is put
    // back starts the thread that writes copies, and a thread started earlier would let the signal end folio at once.
    const stops: ?sys.fd_t = zui.os.signals.block() catch null;
    defer if (stops) |fd| sys.close(fd);

    var app: App = undefined;
    openDocument(&app, gpa, io, dir, if (found == .folder) "" else first, &held, identity, &fonts) catch return oom(io);
    defer app.deinit();
    app.open_fn = &@import("reading.zig").openAddress;
    desk.settle(zui.dbus.look.limit_ns);
    app.follow(desk.now);
    app.useState(env);
    if (paths.len == 0) {
        app.openLast();
    } else if (found == .folder) {
        app.openFolder(first);
    } else {
        app.openBeside();
        const front = app.tab.id;
        for (paths[1..]) |path| _ = app.openOrNew(path);
        _ = app.bring(front);
    }
    app.useRecovery(env);

    var display: surface.Display = undefined;
    display.init(env) catch |err| {
        say(io, .stderr(), std.fmt.bufPrint(&line, "folio: can't reach the Wayland display ({s}). Is WAYLAND_DISPLAY set?\n", .{@errorName(err)}) catch "folio: can't reach the Wayland display\n");
        return 1;
    };
    defer display.deinit();
    var seat: input.Seat = undefined;
    seat.init(&display.conn, &display.globals, .{ .compose = .of(env), .keymap = .on_focus }) catch |err| return failed(io, "the seat", err);
    defer seat.deinit();
    var window: Window = undefined;
    window.init(gpa, &display, &seat, &app, &cache, .{}) catch |err| return failed(io, "the window", err);
    defer window.deinit();
    var loop: surface.Loop = .init(&display.conn);
    if (stops) |fd| window.watchStops(&loop, fd) catch {};
    window.watchFiles(&loop) catch {};
    window.watchDesk(&loop, &desk) catch {};
    if (app.recovery) |*rec| _ = loop.addQueue(&rec.troubles) catch {};
    _ = loop.addQueue(&app.search.batches) catch {};
    // Without a clipboard folio still works: only pasting says there is nothing.
    var clipboard: ?input.Clipboard = input.Clipboard.init(gpa, &display.conn, &display.globals, seat.id) catch null;
    defer if (clipboard) |*c| c.deinit();
    if (clipboard) |*c| window.useClipboard(&loop, c) catch {};
    window.trace = if (trace) started else null;
    const ran = loop.run(&window);
    if (window.stopped_by) |sig| {
        var why_buf: [40]u8 = undefined;
        const why = std.fmt.bufPrint(&why_buf, "stopped by signal {d}", .{sig}) catch "stopped by a signal";
        return stopNow(io, env, &app, why, true, @intCast(128 + @as(u32, @min(sig, 127))));
    }
    ran catch |err| {
        var why_buf: [100]u8 = undefined;
        const why = std.fmt.bufPrint(&why_buf, "the window failed: {s}", .{@errorName(err)}) catch "the window failed";
        return stopNow(io, env, &app, why, ended.gone(env, err), 1);
    };
    const times = &window.times;
    if (trace) std.debug.print("folio: from the wake to the commit, {d} frames: p50 {d:.2}, p95 {d:.2}, p99 {d:.2}, max {d:.2} ms\n", .{ times.n, times.within(0.5), times.within(0.95), times.within(0.99), @as(f64, @floatFromInt(times.max)) / 1e6 });
    if (trace) std.debug.print("folio: {d} frames, {d} builds, {d} sleeps ({d} without a deadline), {d} keys, {d} commits, focused {}, keyboard {s}\n", .{ window.frames, window.builds, loop.sleeps, loop.endless_sleeps, window.keys_seen, window.commits_seen, window.focused, @tagName(seat.keyMode()) });
    return 0;
}

/// folio must stop now, saying `why` on stderr: unsaved changes are kept first. Returns `status`. `usual`: it was told to, or the
/// desktop closed, and so it is no fault as long as nothing is lost.
fn stopNow(io: Io, env: sys.Environ, app: *App, why: []const u8, usual: bool, status: u8) u8 {
    var buf: [4400]u8 = undefined;
    var w: Io.Writer = .fixed(&buf);
    const safe = keepLine(io, env, app, why, &w) catch false;
    var marked: [4400]u8 = undefined;
    say(io, .stderr(), ended.marked(usual and safe and ended.toLog(env, 2), w.buffered(), &marked));
    return status;
}

/// What stderr gets when folio must stop: `why`, then where unsaved changes went, if any. False: some are lost, or lie beside
/// their file instead of where folio keeps them.
fn keepLine(io: Io, env: sys.Environ, app: *App, why: []const u8, w: *Io.Writer) !bool {
    files.stopping(app);
    // The window was closed just before.
    if (app.quit) {
        try w.print("folio: {s}\n", .{why});
        return true;
    }
    var kept: usize = 0;
    for (app.tabs.items) |t| kept += @intFromBool(t.doc.dirty());
    const lost = app.keepAll();
    app.saveSession();
    try w.print("folio: {s}", .{why});
    if (kept > 0 and lost == null) try w.writeAll(". Unsaved changes are kept: they are back when folio opens again");
    if (lost != null) for (app.tabs.items) |t| {
        if (!t.doc.dirty()) continue;
        // One too many is better than one too few: all of them go beside their files.
        var copy: rescue.Copy = .{};
        const path = if (t.full.len > 0) t.full else if (t.path.len > 0) t.path else "untitled.md";
        switch (rescue.save(io, path, &t.doc, env, &copy)) {
            .written => try w.print(". Unsaved changes are in {s}", .{copy.path()}),
            .lost => |l| try w.print(". Unsaved changes of {s} could not be written anywhere ({s} beside the file, {s} in folio's folder): they are lost", .{ t.name, @errorName(l.beside), @errorName(l.state) }),
        }
    };
    try w.writeAll("\n");
    return lost == null;
}

fn oom(io: Io) u8 {
    say(io, .stderr(), "folio: out of memory\n");
    return 1;
}

fn failed(io: Io, what: []const u8, err: anyerror) u8 {
    var line: [200]u8 = undefined;
    say(io, .stderr(), std.fmt.bufPrint(&line, "folio: {s} failed: {s}\n", .{ what, @errorName(err) }) catch "folio: the window failed\n");
    return 1;
}

test "the command line: files, a folder, nothing, --version, --licenses, --help, and mistakes" {
    var room: [5][]const u8 = undefined;
    const files_given = parseArgs(&.{ "folio", "a.md", "b.md" }, &room).open;
    try std.testing.expectEqual(2, files_given.len);
    try std.testing.expectEqualStrings("b.md", files_given[1]);
    try std.testing.expectEqual(0, parseArgs(&.{"folio"}, &room).open.len);
    try std.testing.expectEqual(0, parseArgs(&.{}, &room).open.len);
    try std.testing.expect(parseArgs(&.{ "folio", "--version" }, &room) == .version);
    try std.testing.expect(parseArgs(&.{ "folio", "--licenses" }, &room) == .licenses);
    try std.testing.expect(parseArgs(&.{ "folio", "-h" }, &room) == .help);
    try std.testing.expect(parseArgs(&.{ "folio", "--frobnicate" }, &room) == .wrong);
    try std.testing.expect(parseArgs(&.{ "folio", "" }, &room) == .wrong);
    try std.testing.expectEqualStrings("-odd.md", parseArgs(&.{ "folio", "--", "-odd.md" }, &room).open[0]);
}

test "--version names both versions, --licenses every font" {
    try std.testing.expect(std.mem.startsWith(u8, version_line, "folio " ++ build_options.version ++ " ("));
    try std.testing.expect(std.mem.endsWith(u8, version_line, "zui " ++ build_options.zui[0..7] ++ ")\n"));
    for ([_][]const u8{ "JetBrains Mono Project Authors", "Inter Project Authors", "Geist Project Authors", "Canonical Ltd", "UBUNTU FONT LICENCE", "SIL OPEN FONT LICENSE" }) |s| {
        try std.testing.expect(std.mem.find(u8, licenses, s) != null);
    }
}

test "opening: a missing file is new; a folder among files, a binary file and one that isn't UTF-8 are refused" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [600]u8 = undefined;
    try std.testing.expect(files.find(io, gpa, tmp.dir, "nope.md") == .new);
    try tmp.dir.createDir(io, "notes", .default_dir);
    const folder = files.find(io, gpa, tmp.dir, "notes");
    try std.testing.expect(folder == .folder);
    try std.testing.expect(refusal(folder, "notes", &buf) != null);
    try tmp.dir.writeFile(io, .{ .sub_path = "x.bin", .data = "a\x00b" });
    const bin = files.find(io, gpa, tmp.dir, "x.bin");
    try std.testing.expectEqual(disk.Problem.binary, bin.problem);
    try std.testing.expect(std.mem.find(u8, refusal(bin, "x.bin", &buf).?, "binary") != null);
    try tmp.dir.writeFile(io, .{ .sub_path = "bad.txt", .data = "caf\xe9" });
    try std.testing.expectEqual(disk.Problem.not_utf8, files.find(io, gpa, tmp.dir, "bad.txt").problem);
    try tmp.dir.writeFile(io, .{ .sub_path = "ok.md", .data = "# hi\n" });
    const ok = files.find(io, gpa, tmp.dir, "ok.md");
    defer gpa.free(ok.file.bytes);
    try std.testing.expectEqualStrings("# hi\n", ok.file.bytes);
    try std.testing.expect(refusal(ok, "ok.md", &buf) == null);
}

test "a line said goes after what the file already holds, as with 2> log (review A6)" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const file = try tmp.dir.createFile(io, "log", .{ .read = true });
    defer file.close(io);
    _ = try sys.write(file.handle, "folio: first frame\n");
    say(io, file, "folio: stopped\n");
    var buf: [100]u8 = undefined;
    const got = try tmp.dir.readFile(io, "log", &buf);
    try std.testing.expectEqualStrings("folio: first frame\nfolio: stopped\n", got);
}

test "stopping: a clean file says why; unsaved changes are kept, or go beside the file, and stderr says so (review A1)" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var dir_buf: [4096]u8 = undefined;
    const dir = dir_buf[0..try tmp.dir.realPath(io, &dir_buf)];
    var path_buf: [4200]u8 = undefined;
    const path = try std.fmt.bufPrint(&path_buf, "{s}/note.md", .{dir});
    var var_buf: [4200]u8 = undefined;
    const block = [_:null]?[*:0]const u8{try std.fmt.bufPrintSentinel(&var_buf, "XDG_STATE_HOME={s}/state", .{dir}, 0)};
    const fonts = @import("test_fonts.zig").fonts();
    for ([_]sys.Environ{ .{ .block = &block }, .empty }, 0..) |env, n| {
        var app: App = undefined;
        try app.init(gpa, io, tmp.dir, path, "saved\n", null, &fonts);
        app.useRecovery(env);
        app.resize(920, 724);
        var buf: [4400]u8 = undefined;
        var w: Io.Writer = .fixed(&buf);
        try std.testing.expect(try keepLine(io, env, &app, "the window failed: ConnectionResetByPeer", &w));
        try std.testing.expectEqualStrings("folio: the window failed: ConnectionResetByPeer\n", w.buffered());
        app.typed("inot ", 1);
        w = .fixed(&buf);
        try std.testing.expectEqual(n == 0, try keepLine(io, env, &app, "stopped by signal 15", &w));
        if (n == 0) {
            try std.testing.expectEqualStrings("folio: stopped by signal 15. Unsaved changes are kept: they are back when folio opens again\n", w.buffered());
            app.deinit();
            // And it does.
            try app.init(gpa, io, tmp.dir, path, "saved\n", null, &fonts);
            app.useRecovery(env);
            try std.testing.expect(app.over == .none);
            const now = app.tab.doc.slice(.{ .start = 0, .end = app.tab.doc.len() });
            try std.testing.expectEqualStrings("not saved\n", now);
            try std.testing.expectError(error.FileNotFound, tmp.dir.statFile(io, "#note.md#", .{}));
        } else {
            var want_buf: [4400]u8 = undefined;
            try std.testing.expectEqualStrings(try std.fmt.bufPrint(&want_buf, "folio: stopped by signal 15. Unsaved changes are in {s}/#note.md#\n", .{dir}), w.buffered());
            const back = try tmp.dir.readFileAlloc(io, "#note.md#", gpa, .limited(100));
            defer gpa.free(back);
            try std.testing.expectEqualStrings("not saved\n", back);
        }
        app.deinit();
    }
}

test "the note on opening a file with rescue copies names the newest and counts them" {
    var doc: core.Document = try .init(std.testing.allocator, "");
    defer doc.deinit();
    var shared: core.Shared = .init(std.testing.allocator);
    defer shared.deinit();
    var ed: core.Editor = .init(std.testing.allocator, &doc, &shared);
    defer ed.deinit();
    files.sayRescued(&ed, 0, "/n/#a.md#");
    try std.testing.expectEqualStrings("", ed.message.text());
    files.sayRescued(&ed, 1, "/n/#a.md#");
    try std.testing.expectEqualStrings("/n/#a.md# holds text folio rescued when it last had to stop. Compare it with this file, then delete it", ed.message.text());
    files.sayRescued(&ed, 3, "/n/#a.md#.3");
    try std.testing.expectEqualStrings("/n/#a.md#.3 holds text folio rescued when it last had to stop, the newest of 3 rescue copies. Compare them with this file, then delete them", ed.message.text());
}

test "an opened file is held once, by its document, not twice for the session (review A8)" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    // 1 MiB in 16384 lines.
    const size = 1 << 20;
    const text = try std.testing.allocator.alloc(u8, size);
    defer std.testing.allocator.free(text);
    for (text, 0..) |*c, i| c.* = if (i % 64 == 63) '\n' else 'a' + @as(u8, @intCast(i % 26));
    try tmp.dir.writeFile(io, .{ .sub_path = "big.md", .data = text });
    const fonts = @import("test_fonts.zig").fonts();

    var counted: std.heap.DebugAllocator(.{ .enable_memory_limit = true }) = .init;
    const gpa = counted.allocator();
    {
        const found = files.find(io, gpa, tmp.dir, "big.md");
        try std.testing.expect(found == .file);
        var held: ?[]const u8 = found.file.bytes;
        defer if (held) |b| gpa.free(b);
        var app: App = undefined;
        try openDocument(&app, gpa, io, tmp.dir, "big.md", &held, found.file.identity, &fonts);
        defer app.deinit();
        try std.testing.expect(held == null);
        const whole = try app.tab.doc.copy(std.testing.allocator, .{ .start = 0, .end = app.tab.doc.len() });
        defer std.testing.allocator.free(whole);
        try std.testing.expectEqualSlices(u8, text, whole);
        // The document: the text with its gap (1/16 more) and the line starts (1/8 more here).
        // With the file's bytes kept too it was over twice the file.
        try std.testing.expect(counted.total_requested_bytes < size * 3 / 2);
    }
    // Out of memory while the document is made: nothing opened, and the bytes are still the
    // caller's to free (no leak, no double free).
    {
        const found = files.find(io, gpa, tmp.dir, "big.md");
        var held: ?[]const u8 = found.file.bytes;
        defer if (held) |b| gpa.free(b);
        counted.requested_memory_limit = counted.total_requested_bytes + size / 2;
        defer counted.requested_memory_limit = std.math.maxInt(usize);
        var app: App = undefined;
        try std.testing.expectError(error.OutOfMemory, openDocument(&app, gpa, io, tmp.dir, "big.md", &held, found.file.identity, &fonts));
        try std.testing.expect(held != null);
    }
    try std.testing.expectEqual(.ok, counted.deinit());
}

test {
    _ = core;
    _ = zui;
    _ = @import("workspace/entries.zig");
    _ = @import("workspace/escape.zig");
    _ = @import("workspace/Tree.zig");
    _ = @import("workspace/State.zig");
    _ = @import("workspace/Watch.zig");
    _ = @import("markdown/code.zig");
    _ = @import("markdown/tags.zig");
    _ = @import("markdown/inline.zig");
    _ = @import("markdown/blocks.zig");
    _ = @import("markdown/source.zig");
    _ = @import("markdown/entity.zig");
    _ = @import("markdown/format.zig");
    _ = @import("view/Reader.zig");
    _ = @import("reading.zig");
    _ = @import("reading_test.zig");
    _ = @import("Field.zig");
    _ = @import("Browser.zig");
    _ = @import("Finder.zig");
    _ = @import("search/Search.zig");
    _ = @import("Words.zig");
    _ = @import("files.zig");
    _ = @import("app_test.zig");
    _ = @import("files_test.zig");
    _ = @import("view/Shell.zig");
    _ = @import("view/lettering.zig");
    _ = @import("view/fonts.zig");
    _ = @import("view/theme.zig");
    _ = @import("view/metrics.zig");
    _ = @import("view/layout.zig");
    _ = @import("view/icons.zig");
    _ = @import("view/View.zig");
    _ = @import("platform/keys.zig");
    _ = @import("platform/chrome.zig");
    _ = @import("platform/Window.zig");
    _ = @import("platform/Times.zig");
    _ = @import("App.zig");
    _ = @import("rescue.zig");
    _ = @import("Tab.zig");
    _ = @import("Recovery.zig");
}
