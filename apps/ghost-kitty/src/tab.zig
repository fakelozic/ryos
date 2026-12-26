//! One tab: a program behind a pseudo terminal, and what it has printed. What the bytes mean is
//! Ghostty's part (libghostty-vt); this file only carries them back and forth.

const std = @import("std");
const zui = @import("zui");
const vt = @import("vt");

const sys = zui.os.sys;
const linux = std.os.linux;

const Size = extern struct { rows: u16, cols: u16, x: u16 = 0, y: u16 = 0 };
extern "c" fn forkpty(fd: *c_int, name: ?[*]u8, termios: ?*const anyopaque, size: *const Size) c_int;
extern "c" fn execvp(file: [*:0]const u8, argv: [*:null]const ?[*:0]const u8) c_int;
extern "c" fn _exit(code: c_int) noreturn;
extern "c" fn chdir(path: [*:0]const u8) c_int;

/// How much of what was printed is kept to scroll back to.
const most_kept = 10_000_000;
/// The most taken from one program before the window is looked after again.
const most_at_once = 1 << 20;

/// A window's size in letters, and one letter's in pixels.
pub const Grid = struct { cols: u16, rows: u16, w: u16, h: u16 };

pub const Tab = struct {
    id: u64,
    gpa: std.mem.Allocator,
    fd: sys.fd_t,
    pid: linux.pid_t,
    /// The program's name, until it gives itself a title.
    name: []const u8,
    t: vt.Terminal,
    stream: vt.TerminalStream,
    state: vt.RenderState = .empty,
    /// What the program hasn't taken yet.
    out: std.ArrayList(u8) = .empty,
    slot: ?usize = null,
    /// Where the slot waits for room to write too.
    writing: bool = false,
    /// It is to be closed.
    closing: bool = false,

    /// Starts `argv` in `place`. The tab keeps its place in memory: the stream points into it.
    pub fn open(gpa: std.mem.Allocator, io: std.Io, id: u64, argv: [:null]const ?[*:0]const u8, place: ?[*:0]const u8, grid: Grid, colors: vt.Terminal.Colors) !*Tab {
        const tab = try gpa.create(Tab);
        errdefer gpa.destroy(tab);
        var t: vt.Terminal = try .init(io, gpa, .{ .cols = grid.cols, .rows = grid.rows, .max_scrollback_bytes = most_kept, .colors = colors });
        errdefer t.deinit(gpa);
        var fd: c_int = -1;
        const pid = forkpty(&fd, null, null, &.{ .rows = grid.rows, .cols = grid.cols, .x = grid.w *| grid.cols, .y = grid.h *| grid.rows });
        if (pid < 0) return error.NoTerminal;
        if (pid == 0) {
            if (place) |f| _ = chdir(f);
            _ = execvp(argv[0].?, argv);
            _exit(127);
        }
        _ = linux.fcntl(fd, linux.F.SETFD, linux.FD_CLOEXEC);
        try sys.setNonblocking(fd, true);
        tab.* = .{ .id = id, .gpa = gpa, .fd = fd, .pid = pid, .name = std.fs.path.basename(std.mem.span(argv[0].?)), .t = t, .stream = undefined };
        tab.stream = tab.t.vtStream();
        tab.stream.handler.effects.write_pty = answer;
        return tab;
    }

    /// Closing its terminal ends the program (SIGHUP). Who waits for it is the caller's.
    pub fn close(tab: *Tab) void {
        sys.close(tab.fd);
        tab.stream.deinit();
        tab.state.deinit(tab.gpa);
        tab.t.deinit(tab.gpa);
        tab.out.deinit(tab.gpa);
        tab.gpa.destroy(tab);
    }

    pub fn title(tab: *const Tab) []const u8 {
        const own = tab.t.getTitle() orelse return tab.name;
        return if (own.len == 0) tab.name else own;
    }

    /// Where its shell is, for a new tab to start in.
    pub fn folder(tab: *const Tab, buf: *[4096]u8) ?[*:0]const u8 {
        var path: [40]u8 = undefined;
        const link = std.fmt.bufPrintSentinel(&path, "/proc/{d}/cwd", .{tab.pid}, 0) catch return null;
        const n = sys.check(linux.readlink(link, buf, buf.len - 1)) catch return null;
        buf[n] = 0;
        return buf[0..n :0];
    }

    /// Takes what it printed. False: the program is gone.
    pub fn take(tab: *Tab) bool {
        var buf: [1 << 16]u8 = undefined;
        var all: usize = 0;
        while (all < most_at_once) {
            const n = sys.read(tab.fd, &buf) catch |err| return err == error.WouldBlock;
            if (n == 0) return false;
            tab.stream.nextSlice(buf[0..n]);
            all += n;
        }
        return true;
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

    // ── Selecting ──

    pub const Spot = struct { x: u16, y: u16 };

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

const between_words = blk: {
    const all = " \t'\"`|:;,()[]{}<>$";
    var out: [all.len + 2]u21 = undefined;
    out[0] = 0;
    out[1] = '│';
    for (all, 2..) |c, i| out[i] = c;
    break :blk out;
};
