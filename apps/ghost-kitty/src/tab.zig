//! One tab: a program behind a pseudo terminal, and what it has printed. What the bytes mean is
//! Ghostty's part (libghostty-vt); this file only carries them back and forth.

const std = @import("std");
const zui = @import("zui");
const vt = @import("vt");
const config = @import("config.zig");
const theme = @import("theme.zig");
const Helper = @import("helper.zig").Helper;
const find = @import("find.zig");

const sys = zui.os.sys;
const linux = std.os.linux;

const Size = extern struct { rows: u16, cols: u16, x: u16 = 0, y: u16 = 0 };
extern "c" fn forkpty(fd: *c_int, name: ?[*]u8, termios: ?*const anyopaque, size: *const Size) c_int;
extern "c" fn execvp(file: [*:0]const u8, argv: [*:null]const ?[*:0]const u8) c_int;
extern "c" fn _exit(code: c_int) noreturn;
extern "c" fn chdir(path: [*:0]const u8) c_int;

/// The most taken from one program before the window is looked after again.
const most_at_once = 1 << 20;
/// Nor for longer than this: what was printed so far is to be seen meanwhile.
const longest_ns = 4 * std.time.ns_per_ms;
/// This much in one go is worth a helper.
const a_lot = 32 << 10;

/// A prompt is whole once its shell reads keys itself and has said nothing for so long. zsh, bash and fish do
/// (all programs that edit what is typed), and that moment is exact: no guess at how long a shell takes.
const pause_ns = 3 * std.time.ns_per_ms;
/// Others never say so: they had their say after this.
const long_pause_ns = 60 * std.time.ns_per_ms;
/// And nobody waits longer than this for a slow one.
const patience_ns = 300 * std.time.ns_per_ms;
/// A program is named in its tab once it has run for so long: `ls` would only make it flicker.
const named_ns = 300 * std.time.ns_per_ms;
/// A program that draws in one go says when it begins and when it is done. Nobody waits longer than this
/// for its end.
const drawing_ns = 150 * std.time.ns_per_ms;
/// So long a picture waits for a search.
const find_ns = std.time.ns_per_ms;

/// A window's size in letters, and one letter's in pixels.
pub const Grid = struct { cols: u16, rows: u16, w: u16, h: u16 };

/// What a tab starts with.
pub const Start = struct {
    argv: [:null]const ?[*:0]const u8,
    /// Whether that is a shell, which other programs run in; else it is the program itself.
    shell: bool,
    scrollback: usize,
    cursor: config.Cursor,
};

pub const Tab = struct {
    id: u64,
    gpa: std.mem.Allocator,
    fd: sys.fd_t,
    pid: linux.pid_t,
    name: []const u8,
    shell: bool,
    /// What its tab says: the folder the shell is in, or the program that runs in it.
    label_buf: [64]u8 = undefined,
    label_len: u8 = 0,
    /// The program seen in front of the shell, and since when.
    seen: ?struct { pid: linux.pid_t, at: u64 } = null,
    /// When to look for one again.
    look_at: ?u64 = null,
    t: vt.Terminal,
    stream: vt.TerminalStream,
    state: vt.RenderState = .empty,
    /// What the program hasn't taken yet.
    out: std.ArrayList(u8) = .empty,
    slot: ?usize = null,
    /// Where the slot waits for room to write too.
    writing: bool = false,
    /// When it was started, and when it last printed something.
    born: u64,
    said: u64 = 0,
    /// What it prints at its start is there. Until then nothing of it is shown: a prompt that fills in
    /// while one looks is unrest.
    settled: bool = false,
    /// Since when the program is in the middle of a picture.
    drawing: ?u64 = null,
    /// It is to be closed.
    closing: bool = false,
    /// What the library said of its lines when all that could be was pressed together (`press`).
    pressed: u64 = 0,
    /// Its colours are those of a light window.
    light: bool = false,
    /// While something is looked for in it.
    find: ?find.Find = null,

    /// Starts `argv` in `place`. The tab keeps its place in memory: the stream points into it.
    pub fn open(gpa: std.mem.Allocator, io: std.Io, id: u64, start: Start, place: ?[*:0]const u8, grid: Grid, scheme: *const theme.Scheme) !*Tab {
        const tab = try gpa.create(Tab);
        errdefer gpa.destroy(tab);
        var t: vt.Terminal = try .init(io, gpa, .{ .cols = grid.cols, .rows = grid.rows, .max_scrollback_bytes = start.scrollback, .default_cursor_style = switch (start.cursor) {
            .block => .block,
            .bar => .bar,
            .underline => .underline,
        } });
        errdefer t.deinit(gpa);
        var fd: c_int = -1;
        const pid = forkpty(&fd, null, null, &.{ .rows = grid.rows, .cols = grid.cols, .x = grid.w *| grid.cols, .y = grid.h *| grid.rows });
        if (pid < 0) return error.NoTerminal;
        if (pid == 0) {
            if (place) |f| _ = chdir(f);
            _ = execvp(start.argv[0].?, start.argv);
            _exit(127);
        }
        _ = linux.fcntl(fd, linux.F.SETFD, linux.FD_CLOEXEC);
        try sys.setNonblocking(fd, true);
        tab.* = .{ .id = id, .gpa = gpa, .fd = fd, .pid = pid, .name = std.fs.path.basename(std.mem.span(start.argv[0].?)), .shell = start.shell, .t = t, .stream = undefined, .born = sys.monoNs() };
        tab.stream = tab.t.vtStream();
        tab.stream.handler.effects.write_pty = answer;
        tab.stream.handler.effects.color_scheme = lightness;
        tab.dress(scheme);
        tab.say(tab.name);
        if (place) |f| if (tab.shell) tab.say(ending(std.mem.span(f)));
        return tab;
    }

    /// Closing its terminal ends the program (SIGHUP). Who waits for it is the caller's.
    pub fn close(tab: *Tab) void {
        sys.close(tab.fd);
        tab.endFind();
        tab.stream.deinit();
        tab.state.deinit(tab.gpa);
        tab.t.deinit(tab.gpa);
        tab.out.deinit(tab.gpa);
        tab.gpa.destroy(tab);
    }

    /// Gives it a scheme's colours. What a program changed of them stays changed.
    pub fn dress(tab: *Tab, scheme: *const theme.Scheme) void {
        const c = &tab.t.colors;
        var palette = vt.color.default;
        for (scheme.ansi, 0..) |n, i| palette[i] = rgb(n);
        c.palette.changeDefault(tab.gpa, palette) catch {};
        c.background.default = rgb(scheme.background);
        c.foreground.default = rgb(scheme.foreground);
        c.cursor.default = if (scheme.cursor) |n| rgb(n) else null;
        tab.t.flags.dirty.palette = true;
        if (tab.light == scheme.light()) return;
        tab.light = scheme.light();
        // Editors ask to be told, and change their own colours with it.
        if (tab.t.modes.get(.report_color_scheme)) tab.send(if (tab.light) "\x1b[?997;2n" else "\x1b[?997;1n");
    }

    /// For a program that asks.
    fn lightness(h: *vt.TerminalStream.Handler) ?vt.device_status.ColorScheme {
        const tab: *Tab = @alignCast(@fieldParentPtr("t", h.terminal));
        return if (tab.light) .light else .dark;
    }

    // ── What its tab says ──

    /// The window's title: the program's own, if it gave itself one.
    pub fn title(tab: *const Tab) []const u8 {
        const own = tab.t.getTitle() orelse return tab.label();
        return if (own.len == 0) tab.label() else own;
    }

    pub fn label(tab: *const Tab) []const u8 {
        return tab.label_buf[0..tab.label_len];
    }

    fn say(tab: *Tab, words: []const u8) void {
        var n = @min(words.len, tab.label_buf.len);
        // Never half a letter.
        while (n < words.len and n > 0 and words[n] & 0xc0 == 0x80) n -= 1;
        @memcpy(tab.label_buf[0..n], words[0..n]);
        tab.label_len = @intCast(n);
    }

    /// The program that has the terminal, if it isn't the shell. A program started without a shell always has.
    pub fn running(tab: *const Tab) ?linux.pid_t {
        if (!tab.shell) return tab.pid;
        var front: linux.pid_t = 0;
        _ = sys.check(linux.tcgetpgrp(tab.fd, &front)) catch return null;
        return if (front > 0 and front != tab.pid) front else null;
    }

    /// Its name, as the system knows it.
    pub fn nameOf(pid: linux.pid_t, buf: *[32]u8) ?[]const u8 {
        var path: [40]u8 = undefined;
        const file = std.fmt.bufPrintSentinel(&path, "/proc/{d}/comm", .{pid}, 0) catch return null;
        const fd = sys.open(file, .{ .CLOEXEC = true }, 0) catch return null;
        defer sys.close(fd);
        const n = sys.read(fd, buf) catch return null;
        const name = std.mem.trimEnd(u8, buf[0..n], "\n");
        return if (name.len > 0) name else null;
    }

    /// Looks what runs in it. Only asked after it printed something, so a tab at rest costs nothing.
    fn look(tab: *Tab, now: u64) void {
        const pid = tab.running() orelse {
            tab.seen = null;
            var buf: [4096]u8 = undefined;
            return tab.say(if (tab.folder(&buf)) |f| ending(std.mem.span(f)) else tab.name);
        };
        if (tab.seen == null or tab.seen.?.pid != pid) tab.seen = .{ .pid = pid, .at = now };
        if (tab.shell and now < tab.seen.?.at + named_ns) return;
        var buf: [32]u8 = undefined;
        tab.say(nameOf(pid, &buf) orelse tab.name);
    }

    /// Looks again if that is due, and says when it will be next. A program may start without a word, so
    /// it is looked once more a little after something was printed.
    pub fn named(tab: *Tab, now: u64) ?u64 {
        const at = tab.look_at orelse return null;
        if (now < at) return at;
        tab.look(now);
        const later = if (tab.seen) |s| s.at + named_ns else 0;
        tab.look_at = if (later > now) later else null;
        return tab.look_at;
    }

    /// Where its shell is, for a new tab to start in.
    pub fn folder(tab: *const Tab, buf: *[4096]u8) ?[*:0]const u8 {
        var path: [40]u8 = undefined;
        const link = std.fmt.bufPrintSentinel(&path, "/proc/{d}/cwd", .{tab.pid}, 0) catch return null;
        const n = sys.check(linux.readlink(link, buf, buf.len - 1)) catch return null;
        buf[n] = 0;
        return buf[0..n :0];
    }

    /// Takes what it printed, if there is a lot with `helper`. False: the program is gone.
    pub fn take(tab: *Tab, helper: *Helper) bool {
        // One read of a pseudo terminal never brings more.
        var buf: [4096]u8 = undefined;
        var all: usize = 0;
        const began = sys.monoNs();
        defer if (all > 0) {
            tab.look(tab.said);
            if (tab.look_at == null) tab.look_at = tab.said + named_ns;
        };
        while (all < most_at_once and tab.said < began + longest_ns) {
            var piece: []const u8 = if (helper.tab == tab.id) helper.next() else &.{};
            if (piece.len == 0) {
                const n = sys.read(tab.fd, &buf) catch |err| return err == error.WouldBlock;
                if (n == 0) return false;
                piece = buf[0..n];
            }
            tab.stream.nextSlice(piece);
            all += piece.len;
            if (all >= a_lot and helper.tab == 0) helper.start(tab.id, tab.fd);
            tab.said = sys.monoNs();
            if (!tab.t.modes.get(.synchronized_output)) tab.drawing = null else if (tab.drawing == null) tab.drawing = tab.said;
        }
        return true;
    }

    /// Whether lines went out of sight since they were last pressed together.
    pub fn loose(tab: *const Tab) bool {
        return tab.t.compressionActivity() != tab.pressed;
    }

    /// Presses the lines out of sight together, a page at a time: they take a small part of the memory then, and
    /// are as they were once somebody looks. True: there is more to do.
    pub fn press(tab: *Tab) bool {
        const now = tab.t.compressionActivity();
        if (tab.t.compress(.incremental) == .pending) return true;
        tab.pressed = now;
        return false;
    }

    /// Null once what it prints at its start is there; else when to ask again.
    pub fn settle(tab: *Tab, now: u64) ?u64 {
        if (tab.settled) return null;
        const end = tab.born + patience_ns;
        const at = if (tab.said == 0) end else @min(end, tab.said + @as(u64, if (tab.reads()) pause_ns else long_pause_ns));
        if (now < at) return at;
        tab.settled = true;
        return null;
    }

    /// While the program is in the middle of a picture: when that is shown all the same.
    pub fn unfinished(tab: *const Tab, now: u64) ?u64 {
        const end = (tab.drawing orelse return null) + drawing_ns;
        return if (now < end) end else null;
    }

    /// Whether the program takes each key by itself instead of whole lines.
    fn reads(tab: *const Tab) bool {
        var mode: linux.termios = undefined;
        _ = sys.check(linux.tcgetattr(tab.fd, &mode)) catch return false;
        return !mode.lflag.ICANON;
    }

    fn answer(h: *vt.TerminalStream.Handler, bytes: []const u8) void {
        const tab: *Tab = @alignCast(@fieldParentPtr("t", h.terminal));
        tab.send(bytes);
    }

    /// Types `bytes` into the program.
    pub fn send(tab: *Tab, bytes: []const u8) void {
        tab.out.appendSlice(tab.gpa, bytes) catch return;
        tab.flush();
    }

    pub fn flush(tab: *Tab) void {
        while (tab.out.items.len > 0) {
            const n = sys.write(tab.fd, tab.out.items) catch |err| {
                // It takes the rest later; when it is gone, nobody does.
                if (err != error.WouldBlock) tab.out.clearRetainingCapacity();
                return;
            };
            tab.out.replaceRangeAssumeCapacity(0, n, &.{});
        }
    }

    pub fn paste(tab: *Tab, words: []const u8) void {
        const copy = tab.gpa.dupe(u8, words) catch return;
        defer tab.gpa.free(copy);
        for (vt.input.encodePaste(copy, .fromTerminal(&tab.t))) |part| tab.send(part);
        tab.t.scrollViewport(.bottom);
    }

    pub fn resize(tab: *Tab, grid: Grid) void {
        tab.stream.handler.resize(.{ .cols = grid.cols, .rows = grid.rows, .cell_size_px = .{ .width = grid.w, .height = grid.h } }) catch return;
        const size: Size = .{ .rows = grid.rows, .cols = grid.cols, .x = grid.w *| grid.cols, .y = grid.h *| grid.rows };
        _ = linux.ioctl(tab.fd, linux.T.IOCSWINSZ, @intFromPtr(&size));
    }

    /// What is seen of it, for the next picture.
    pub fn picture(tab: *Tab) !void {
        // Hits just printed are marked at once; the rest is found beside the pictures.
        if (tab.find) |*f| f.step(&tab.t, find_ns);
        try tab.state.update(tab.gpa, &tab.t);
        for (tab.state.row_data.items(.highlights)) |*marks| marks.clearRetainingCapacity();
        if (tab.find) |*f| f.mark(tab.gpa, &tab.state);
    }

    pub fn endFind(tab: *Tab) void {
        if (tab.find) |*f| f.deinit(tab.gpa, &tab.t);
        tab.find = null;
    }

    // ── Selecting ──

    pub const Spot = struct { x: u16, y: u16 };

    /// Whether these words would run at once, or end the paste themselves, if they were pasted.
    pub fn wouldRun(tab: *const Tab, words: []const u8) bool {
        return !vt.input.isSafePasteWith(words, .fromTerminal(&tab.t));
    }

    fn pin(tab: *Tab, at: Spot) ?vt.Pin {
        return tab.t.screens.active.pages.pin(.{ .viewport = .{ .x = at.x, .y = at.y } });
    }

    /// Selects from where the selection began (at first: `from`) to `to`.
    pub fn selectTo(tab: *Tab, from: ?Spot, to: Spot) void {
        const s = tab.t.screens.active;
        const end = tab.pin(to) orelse return;
        const start = if (from) |f| tab.pin(f) orelse return else if (s.selection) |*sel| sel.start() else return;
        s.select(.init(start, end, false)) catch {};
    }

    /// The word there, or with `line` the whole line.
    pub fn selectAt(tab: *Tab, at: Spot, line: bool) void {
        const s = tab.t.screens.active;
        const p = tab.pin(at) orelse return;
        s.select((if (line) s.selectLine(.{ .pin = p }) else s.selectWord(p, &between_words)) orelse return) catch {};
    }

    pub fn selectNone(tab: *Tab) bool {
        const s = tab.t.screens.active;
        if (s.selection == null) return false;
        s.clearSelection();
        return true;
    }

    /// What is selected; the caller frees it.
    pub fn selected(tab: *Tab) ?[:0]const u8 {
        const s = tab.t.screens.active;
        const words = s.selectionString(tab.gpa, .{ .sel = s.selection orelse return null }) catch return null;
        if (words.len > 0) return words;
        tab.gpa.free(words);
        return null;
    }
};

fn rgb(c: u24) vt.color.RGB {
    return .{ .r = @truncate(c >> 16), .g = @truncate(c >> 8), .b = @truncate(c) };
}

extern "c" fn getenv(name: [*:0]const u8) ?[*:0]const u8;

/// A folder's own name, and "~" for the person's.
fn ending(path: []const u8) []const u8 {
    if (getenv("HOME")) |home| if (std.mem.eql(u8, std.mem.span(home), path)) return "~";
    const name = std.fs.path.basename(path);
    return if (name.len > 0) name else "/";
}

const between_words = blk: {
    const all = " \t'\"`|:;,()[]{}<>$";
    var out: [all.len + 2]u21 = undefined;
    out[0] = 0;
    out[1] = '│';
    for (all, 2..) |c, i| out[i] = c;
    break :blk out;
};
