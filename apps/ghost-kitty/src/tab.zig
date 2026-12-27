//! One tab: a program behind a pseudo terminal, and what it has printed. What the bytes mean is
//! Ghostty's part (libghostty-vt); this file only carries them back and forth.

const std = @import("std");
const zui = @import("zui");
const vt = @import("vt");
const config = @import("config.zig");
const theme = @import("theme.zig");
const Helper = @import("helper.zig").Helper;
const find = @import("find.zig");
const queue = @import("queue.zig");

const sys = zui.os.sys;
const spawn = zui.os.spawn;
const linux = std.os.linux;

const Size = extern struct { rows: u16, cols: u16, x: u16 = 0, y: u16 = 0 };
extern "c" fn forkpty(fd: *c_int, name: ?[*]u8, termios: ?*const anyopaque, size: *const Size) c_int;
extern "c" fn execvp(file: [*:0]const u8, argv: [*:null]const ?[*:0]const u8) c_int;
extern "c" fn _exit(code: c_int) noreturn;
extern "c" fn chdir(path: [*:0]const u8) c_int;

/// The most taken from one program before the window is looked after again.
const most_at_once = 1 << 20;
/// This much is written to a program in one go; then the keys and the picture have their turn.
const most_written = 64 << 10;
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
    /// That changed since the window last asked.
    renamed: bool = false,
    /// The program seen in front of the shell, and since when.
    seen: ?struct { pid: linux.pid_t, at: u64 } = null,
    /// When to look for one again.
    look_at: ?u64 = null,
    t: vt.Terminal,
    stream: vt.TerminalStream,
    state: vt.RenderState = .empty,
    /// What the program hasn't taken yet.
    out: queue.Queue = .{},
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
    /// Hits are marked in `state`.
    marked: bool = false,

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
        errdefer {
            sys.close(fd);
            spawn.kill(pid);
            _ = spawn.wait(pid) catch {};
        }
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
        if (std.mem.eql(u8, words[0..n], tab.label())) return;
        tab.renamed = true;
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

    /// Takes what it printed, for so long at most, and if there is a lot with `helper`. False: the program is gone.
    pub fn take(tab: *Tab, helper: *Helper, longest_ns: u64) bool {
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
            if (tab.find) |*f| f.fresh = true;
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
        if (tab.find) |*f| f.fresh = true;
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

    /// Types `bytes` into the program. One that has taken nothing for a long time gets no more.
    pub fn send(tab: *Tab, bytes: []const u8) void {
        tab.put(&.{bytes}, queue.most) catch {};
    }

    /// All `parts`, or nothing of them.
    fn put(tab: *Tab, parts: []const []const u8, limit: usize) !void {
        const behind = tab.out.len() > 0;
        try tab.out.put(tab.gpa, parts, limit);
        // What is behind something else waits for its turn (`flush`).
        if (!behind) tab.flush();
    }

    /// Writes what the program has room for, up to a point: the rest once there is room again.
    pub fn flush(tab: *Tab) void {
        var left: usize = most_written;
        while (tab.out.len() > 0 and left > 0) {
            const all = tab.out.waiting();
            const n = sys.write(tab.fd, all[0..@min(all.len, left)]) catch |err| switch (err) {
                error.Interrupted => continue,
                error.WouldBlock => return,
                // When it is gone, nobody takes the rest.
                else => return tab.out.clear(tab.gpa),
            };
            tab.out.took(tab.gpa, n);
            left -= n;
        }
    }

    /// Pastes `words`, whole or not at all. `error.Full`: the program hasn't taken what was pasted before.
    pub fn paste(tab: *Tab, words: []const u8) error{ Full, OutOfMemory }!void {
        const copy = try tab.gpa.dupe(u8, words);
        defer tab.gpa.free(copy);
        try tab.put(&vt.input.encodePaste(copy, .fromTerminal(&tab.t)), queue.most_pasted);
        tab.t.scrollViewport(.bottom);
    }

    pub fn resize(tab: *Tab, grid: Grid) void {
        if (tab.find) |*f| f.fresh = true;
        tab.stream.handler.resize(.{ .cols = grid.cols, .rows = grid.rows, .cell_size_px = .{ .width = grid.w, .height = grid.h } }) catch return;
        const size: Size = .{ .rows = grid.rows, .cols = grid.cols, .x = grid.w *| grid.cols, .y = grid.h *| grid.rows };
        _ = linux.ioctl(tab.fd, linux.T.IOCSWINSZ, @intFromPtr(&size));
    }

    /// What is seen of it, for the next picture.
    pub fn picture(tab: *Tab) !void {
        // Hits just printed are marked at once; the rest is found beside the pictures.
        if (tab.find) |*f| f.step(&tab.t, find_ns);
        try tab.state.update(tab.gpa, &tab.t);
        const same = tab.state.dirty == .false;
        // Marking hits says that something changed too.
        defer tab.state.dirty = .false;
        // The marks stay as long as neither the letters nor the hits are others: only the mouse moved, say.
        if (tab.marked and same and tab.find != null and !tab.find.?.moved) return;
        if (tab.marked) for (tab.state.row_data.items(.highlights)) |*marks| marks.clearRetainingCapacity();
        tab.marked = tab.find != null;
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

const testing = std.testing;

/// A tab without a program: what is typed goes into a pipe, and is read from the other end.
fn piped(tab: *Tab) !sys.fd_t {
    var fds: [2]sys.fd_t = undefined;
    _ = try sys.check(linux.pipe2(&fds, .{ .CLOEXEC = true }));
    try sys.setNonblocking(fds[1], true);
    tab.* = .{ .id = 1, .gpa = testing.allocator, .fd = fds[1], .pid = 0, .name = "test", .shell = false, .born = 0, .stream = undefined, .t = try .init(testing.io, testing.allocator, .{ .cols = 40, .rows = 12, .max_scrollback_bytes = 1 << 20 }) };
    tab.stream = tab.t.vtStream();
    return fds[0];
}

fn unpipe(tab: *Tab) void {
    sys.close(tab.fd);
    tab.endFind();
    tab.stream.deinit();
    tab.state.deinit(tab.gpa);
    tab.t.deinit(tab.gpa);
    tab.out.deinit(tab.gpa);
}

test "a large paste reaches a slow program whole, between its marks, and the next key after it" {
    const gpa = testing.allocator;
    var tab: Tab = undefined;
    const program = try piped(&tab);
    defer unpipe(&tab);
    tab.stream.nextSlice("\x1b[?2004h");
    const words = try gpa.alloc(u8, 6 << 20);
    defer gpa.free(words);
    for (words, 0..) |*b, i| b.* = 'a' + @as(u8, @intCast((i *% 31 +% (i >> 8)) % 26));
    try tab.paste(words);
    tab.send("\x03");
    // Another one as large as may be has no room, and not half of it goes in.
    const largest = try gpa.alloc(u8, 1 << 24);
    defer gpa.free(largest);
    @memset(largest, 'z');
    const before = tab.out.len();
    try testing.expectError(error.Full, tab.paste(largest));
    try testing.expectEqual(before, tab.out.len());

    const got = try gpa.alloc(u8, words.len + 13);
    defer gpa.free(got);
    var at: usize = 0;
    while (at < got.len) {
        // As the window does it: it writes once the program has made room.
        const n = try sys.read(program, got[at..][0..@min(4096, got.len - at)]);
        at += n;
        const behind = tab.out.len();
        tab.flush();
        try testing.expect(behind - tab.out.len() <= most_written);
    }
    try testing.expectEqualStrings("\x1b[200~", got[0..6]);
    try testing.expect(std.mem.eql(u8, words, got[6..][0..words.len]));
    try testing.expectEqualStrings("\x1b[201~\x03", got[6 + words.len ..]);
    try testing.expectEqual(0, tab.out.len());
    try testing.expectEqual(0, tab.out.buf.len);

    // The program is gone: nobody takes what is left, and nothing waits for that.
    try tab.paste(words);
    try testing.expect(tab.out.len() > 0);
    sys.close(program);
    tab.flush();
    try testing.expectEqual(0, tab.out.len());
    tab.send("k");
    try testing.expectEqual(0, tab.out.len());
}

test "hits stay marked while nothing changes, and follow what does" {
    var tab: Tab = undefined;
    const program = try piped(&tab);
    defer sys.close(program);
    defer unpipe(&tab);
    const Marks = struct {
        /// How many hits are marked in each of the first rows.
        fn expect(of: *Tab, want: []const u8) !void {
            for (0..200) |_| {
                try of.picture();
                if (of.find == null or !of.find.?.busy) break;
            }
            // Once more: it is the same picture then.
            for (0..2) |_| {
                var got: [12]u8 = undefined;
                for (of.state.row_data.items(.highlights), &got) |marks, *g| {
                    var n: u8 = 0;
                    for (marks.items) |h| n += @intFromBool(h.tag == @backingInt(find.Mark.hit));
                    g.* = '0' + n;
                }
                try testing.expectEqualStrings(want, got[0..want.len]);
                try of.picture();
            }
        }
    };
    const print = struct {
        fn print(of: *Tab, bytes: []const u8) void {
            of.stream.nextSlice(bytes);
            of.find.?.fresh = true;
        }
    }.print;
    tab.stream.nextSlice("ab ab\r\n\r\nab\r\n");
    tab.find = .{};
    tab.find.?.words.put(tab.gpa, "ab");
    tab.find.?.begin(tab.gpa, &tab.t, null);
    try Marks.expect(&tab, "201000");
    // One more, one gone, and all of it moved up by the lines after it.
    print(&tab, "ab\r\n");
    try Marks.expect(&tab, "201100");
    print(&tab, "\x1b[Hxx\x1b[4;1H\r\n");
    try Marks.expect(&tab, "101100");
    for (0..9) |_| print(&tab, "\r\n");
    try Marks.expect(&tab, "110000");
    // Scrolling back alone, without a word from the program.
    tab.t.scrollViewport(.{ .delta = -2 });
    try Marks.expect(&tab, "101100");
    // A program that takes the window over, and leaves it.
    print(&tab, "\x1b[?1049h\x1b[H ab");
    try Marks.expect(&tab, "100000");
    print(&tab, "\x1b[?1049l");
    tab.t.scrollViewport(.bottom);
    try Marks.expect(&tab, "110000");
    // Another size.
    tab.t.scrollViewport(.top);
    tab.resize(.{ .cols = 20, .rows = 12, .w = 8, .h = 16 });
    try Marks.expect(&tab, "101100");
    // Going to a hit moves only the one it is at.
    tab.find.?.go(.older);
    try Marks.expect(&tab, "101100");
    var current: usize = 0;
    for (tab.state.row_data.items(.highlights)) |marks| for (marks.items) |h| {
        current += @intFromBool(h.tag == @backingInt(find.Mark.current));
    };
    try testing.expectEqual(1, current);
    tab.endFind();
    try Marks.expect(&tab, "000000");
}

test "a tab whose name changes says so once" {
    var tab: Tab = undefined;
    const program = try piped(&tab);
    defer sys.close(program);
    defer unpipe(&tab);
    tab.say("music");
    try testing.expect(tab.renamed);
    tab.renamed = false;
    tab.say("music");
    try testing.expect(!tab.renamed);
    tab.say("musik");
    try testing.expect(tab.renamed);
}
