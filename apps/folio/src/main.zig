//! folio: a keyboard-first Markdown and text editor for Linux, on zui. `folio FILE`.
//!
//! This file is the command line: it reads the arguments, opens the file (or starts an empty
//! buffer for a file that doesn't exist yet), loads the font, and runs the window
//! (`platform/Window.zig`) until it closes. Problems found before the window opens go to stderr:
//! exit 1, or 2 for a folder (folders come later).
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
const fonts_mod = @import("platform/fonts.zig");

const Io = std.Io;
const surface = zui.surface;
const input = zui.input;
const sys = zui.os.sys;
const disk = core.disk;

/// See zui's examples/hello: less resident thread-local memory.
pub const std_options: std.Options = .{ .signal_stack_size = 1 << 17 };

const usage =
    \\Usage: folio FILE
    \\
    \\Opens FILE (Markdown or plain text) for editing, with Vim keys. A FILE that
    \\doesn't exist yet opens empty; :w creates it.
    \\
    \\  --version   show folio's and zui's versions
    \\  --help      show this
    \\
;

/// What the command line asks for.
pub const Ask = union(enum) {
    version,
    help,
    open: []const u8,
    /// A mistake in the arguments: the message for stderr.
    wrong: []const u8,
};

pub fn parseArgs(args: []const []const u8) Ask {
    if (args.len < 2) return .{ .wrong = "folio: which file? (folio FILE)\n" };
    var file: ?[]const u8 = null;
    var only_files = false;
    for (args[1..]) |a| {
        if (!only_files and std.mem.eql(u8, a, "--")) {
            only_files = true;
            continue;
        }
        if (!only_files and (std.mem.eql(u8, a, "--version") or std.mem.eql(u8, a, "-V"))) return .version;
        if (!only_files and (std.mem.eql(u8, a, "--help") or std.mem.eql(u8, a, "-h"))) return .help;
        if (!only_files and a.len > 1 and a[0] == '-') return .{ .wrong = "folio: unknown option (see folio --help)\n" };
        if (file != null) return .{ .wrong = "folio: one file at a time for now (folders and tabs come later)\n" };
        file = a;
    }
    return .{ .open = file orelse return .{ .wrong = "folio: which file? (folio FILE)\n" } };
}

/// What opening a path found.
pub const Found = union(enum) {
    /// The file, read (free its bytes).
    file: disk.Opened,
    /// No such file: an empty buffer that `:w` creates.
    new,
    folder,
    /// A file folio only shows, which F1 doesn't open.
    problem: disk.Problem,
    failed: anyerror,
};

pub fn find(io: Io, gpa: std.mem.Allocator, dir: Io.Dir, path: []const u8) Found {
    const st = dir.statFile(io, path, .{}) catch |err| return switch (err) {
        error.FileNotFound => .new,
        else => .{ .failed = err },
    };
    if (st.kind == .directory) return .folder;
    const opened = disk.load(io, gpa, dir, path) catch |err| return .{ .failed = err };
    if (opened.problem) |problem| {
        gpa.free(opened.bytes);
        return .{ .problem = problem };
    }
    return .{ .file = opened };
}

/// The line stderr gets for what `find` found, and the exit status; null to go on.
fn refusal(found: Found, path: []const u8, buf: []u8) ?struct { []const u8, u8 } {
    const line = switch (found) {
        .file, .new => return null,
        .folder => std.fmt.bufPrint(buf, "folio: {s} is a folder. Folders come later; open a file in it.\n", .{path}),
        .problem => |p| switch (p) {
            .binary => std.fmt.bufPrint(buf, "folio: {s} looks binary (it has NUL bytes). folio opens text only.\n", .{path}),
            .not_utf8 => std.fmt.bufPrint(buf, "folio: {s} isn't UTF-8 text. folio opens UTF-8 only.\n", .{path}),
            .too_big => std.fmt.bufPrint(buf, "folio: {s} is over {d} MiB, more than folio opens.\n", .{ path, disk.max_bytes >> 20 }),
        },
        .failed => |err| std.fmt.bufPrint(buf, "folio: can't open {s}: {s}\n", .{ path, @errorName(err) }),
    } catch "folio: can't open that file\n";
    return .{ line, if (found == .folder) 2 else 1 };
}

pub fn main(init: std.process.Init) !void {
    const started = sys.monoNs();
    const io = init.io;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    switch (parseArgs(args)) {
        .version => return say(io, .stdout(), "folio " ++ build_options.version ++ " (zui " ++ build_options.zui[0..7] ++ ")\n"),
        .help => return say(io, .stdout(), usage),
        .wrong => |line| {
            say(io, .stderr(), line);
            std.process.exit(1);
        },
        .open => |path| std.process.exit(run(io, init.minimal.environ, path, started)),
    }
}

/// Writes `line` to `file`, or nothing if it can't.
fn say(io: Io, file: Io.File, line: []const u8) void {
    var buf: [256]u8 = undefined;
    var w: Io.File.Writer = .init(file, io, &buf);
    w.interface.writeAll(line) catch {};
    w.interface.flush() catch {};
}

var debug_allocator: std.heap.DebugAllocator(.{}) = .init;

/// Opens `path` and runs the window until it closes; the exit status.
fn run(io: Io, environ: std.process.Environ, path: []const u8, started: u64) u8 {
    const gpa = if (builtin.mode == .debug) debug_allocator.allocator() else std.heap.c_allocator;
    defer if (builtin.mode == .debug) {
        _ = debug_allocator.deinit();
    };
    const env: sys.Environ = .of(environ);
    const trace = env.get("FOLIO_TRACE") != null;
    var line: [600]u8 = undefined;
    const dir = Io.Dir.cwd();
    const found = find(io, gpa, dir, path);
    if (refusal(found, path, &line)) |r| {
        say(io, .stderr(), r[0]);
        return r[1];
    }
    const bytes: []const u8, const identity: ?disk.Identity = switch (found) {
        .file => |f| .{ f.bytes, f.identity },
        else => .{ "", null },
    };
    defer if (found == .file) gpa.free(found.file.bytes);

    var fonts: zui.text.Fonts = .{};
    const font = fonts_mod.load(&fonts, env) catch {
        say(io, .stderr(), "folio: no monospace font found (fontconfig's fc-match found none)\n");
        return 1;
    };
    if (trace) std.debug.print("folio: font {s}\n", .{font.name()});
    var cache: zui.text.GlyphCache = zui.text.GlyphCache.init(gpa, .{}) catch return oom(io);
    defer cache.deinit();

    var app: App = undefined;
    app.init(gpa, io, dir, path, bytes, identity, &fonts, font.name()) catch return oom(io);
    defer app.deinit();

    var display: surface.Display = undefined;
    display.init(env) catch |err| {
        say(io, .stderr(), std.fmt.bufPrint(&line, "folio: can't reach the Wayland display ({s}). Is WAYLAND_DISPLAY set?\n", .{@errorName(err)}) catch "folio: can't reach the Wayland display\n");
        return 1;
    };
    defer display.deinit();
    var seat: input.Seat = undefined;
    seat.init(&display.conn, &display.globals, .{ .compose = .of(env) }) catch |err| return failed(io, "the seat", err);
    defer seat.deinit();
    var window: Window = undefined;
    window.init(gpa, &display, &seat, &app, &cache, .{}) catch |err| return failed(io, "the window", err);
    defer window.deinit();
    var loop: surface.Loop = .init(&display.conn);
    window.trace = if (trace) started else null;
    loop.run(&window) catch |err| return failed(io, "the window", err);
    if (trace) std.debug.print("folio: {d} frames, {d} sleeps ({d} without a deadline), {d} keys, {d} commits, focused {}, keyboard {s}\n", .{ window.frames, loop.sleeps, loop.endless_sleeps, window.keys_seen, window.commits_seen, window.focused, @tagName(seat.keyMode()) });
    return 0;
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

test "the command line: a file, --version, --help, and mistakes" {
    try std.testing.expectEqualStrings("a.md", parseArgs(&.{ "folio", "a.md" }).open);
    try std.testing.expect(parseArgs(&.{ "folio", "--version" }) == .version);
    try std.testing.expect(parseArgs(&.{ "folio", "-h" }) == .help);
    try std.testing.expect(parseArgs(&.{"folio"}) == .wrong);
    try std.testing.expect(parseArgs(&.{ "folio", "--frobnicate" }) == .wrong);
    try std.testing.expect(parseArgs(&.{ "folio", "a.md", "b.md" }) == .wrong);
    try std.testing.expectEqualStrings("-odd.md", parseArgs(&.{ "folio", "--", "-odd.md" }).open);
}

test "opening: a missing file is new, a folder is refused with 2, a binary file with 1" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [600]u8 = undefined;
    try std.testing.expect(find(io, gpa, tmp.dir, "nope.md") == .new);
    try tmp.dir.createDir(io, "notes", .default_dir);
    const folder = find(io, gpa, tmp.dir, "notes");
    try std.testing.expect(folder == .folder);
    try std.testing.expectEqual(@as(u8, 2), refusal(folder, "notes", &buf).?[1]);
    try tmp.dir.writeFile(io, .{ .sub_path = "x.bin", .data = "a\x00b" });
    const bin = find(io, gpa, tmp.dir, "x.bin");
    try std.testing.expectEqual(disk.Problem.binary, bin.problem);
    const r = refusal(bin, "x.bin", &buf).?;
    try std.testing.expectEqual(@as(u8, 1), r[1]);
    try std.testing.expect(std.mem.indexOf(u8, r[0], "binary") != null);
    try tmp.dir.writeFile(io, .{ .sub_path = "bad.txt", .data = "caf\xe9" });
    try std.testing.expectEqual(disk.Problem.not_utf8, find(io, gpa, tmp.dir, "bad.txt").problem);
    try tmp.dir.writeFile(io, .{ .sub_path = "ok.md", .data = "# hi\n" });
    const ok = find(io, gpa, tmp.dir, "ok.md");
    defer gpa.free(ok.file.bytes);
    try std.testing.expectEqualStrings("# hi\n", ok.file.bytes);
    try std.testing.expect(refusal(ok, "ok.md", &buf) == null);
}

test {
    _ = core;
    _ = zui;
    _ = @import("view/theme.zig");
    _ = @import("view/metrics.zig");
    _ = @import("view/layout.zig");
    _ = @import("view/icons.zig");
    _ = @import("view/View.zig");
    _ = @import("platform/keys.zig");
    _ = @import("platform/chrome.zig");
    _ = @import("platform/fonts.zig");
    _ = @import("platform/Window.zig");
    _ = @import("App.zig");
}
