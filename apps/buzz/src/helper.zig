//! Pictures are read in a process of its own, shut in by cage.zig: a file manager opens files nobody
//! chose to open, and a hostile one must cost no more than its own thumbnail. Buzz runs itself again
//! with `argument`, gives that process one open file at a time and finds the pixels in memory they share.

const std = @import("std");
const zui = @import("zui");
const decode = @import("decode");
const cage = @import("cage.zig");
const shrink = @import("shrink.zig");

const sys = zui.os.sys;
const load = zui.os.load;
const linux = std.os.linux;
const pages = decode.pages;
const resize = zui.draw.resize;

/// What Buzz is started with to be the helper.
pub const argument = "--read-pictures";

/// The longest side of a picture it hands over.
pub const most_side = 2048;
const most_bytes = most_side * most_side * 4;
/// The longest side of a picture whose shape it tells.
const most_long = 1 << 24;
/// The most pixels a file may unpack to.
const most_pixels = 120_000_000;
/// How long one picture may take.
const patience = 5 * std.time.ns_per_s;

pub const What = enum(u32) {
    /// A PNG out of the thumbnail cache. Counts only if it was made from a file of this age and size.
    cached,
    /// A PNG, JPEG, WebP or GIF.
    picture,
    /// An SVG, as big as it is wanted.
    drawing,
    /// Not the picture: only how wide and high the PNG, JPEG, WebP or GIF is.
    shape,
};

pub const Ask = extern struct { turn: u32, what: What, side: u32, unused: u32 = 0, mtime: i64, size: u64 };
/// No width: there is no picture.
const Answer = extern struct { turn: u32, width: u32 = 0, height: u32 = 0 };

// ── Buzz's side ──

pub const Picture = struct {
    /// In the shared memory: good until the next `read`, and the helper could still change them.
    pixels: []const u32,
    width: u32,
    height: u32,
};

pub const Helper = struct {
    /// The program that calls `serve` when it is started with `argument`.
    program: [:0]const u8,
    running: ?Running = null,
    turn: u32 = 0,

    const Running = struct { socket: sys.fd_t, process: sys.fd_t, memory: []align(std.heap.page_size_min) u8 };

    /// Has `file` read, at most `side` pixels long. Null: there is no picture in it, or reading it
    /// crashed, took too long or gave nonsense. Rung `quit` ends the wait.
    pub fn read(h: *Helper, file: sys.fd_t, what: What, side: u32, mtime: i64, size: u64, quit: sys.fd_t) ?Picture {
        const answer = h.answered(file, .{ .turn = 0, .what = what, .side = @min(side, most_side), .mtime = mtime, .size = size }, quit) orelse return null;
        const count = @as(usize, answer.width) * answer.height;
        return .{ .pixels = std.mem.bytesAsSlice(u32, h.running.?.memory)[0..count], .width = answer.width, .height = answer.height };
    }

    /// How wide and high the picture in `file` is, as it lies there: a photo may be shown turned.
    pub fn shape(h: *Helper, file: sys.fd_t, quit: sys.fd_t) ?[2]u32 {
        const answer = h.answered(file, .{ .turn = 0, .what = .shape, .side = most_long, .mtime = 0, .size = 0 }, quit) orelse return null;
        return .{ answer.width, answer.height };
    }

    /// Null where there is no picture.
    fn answered(h: *Helper, file: sys.fd_t, question: Ask, quit: sys.fd_t) ?Answer {
        const until = sys.monoNs() + patience;
        // One that ended since the last file, for want of memory say: this file did nothing to it.
        if (h.running) |r| if (ended(r.process)) h.stop();
        if (h.running == null) h.running = h.start() catch return null;
        const r = &h.running.?;
        h.turn +%= 1;
        var mine = question;
        mine.turn = h.turn;
        const answer = ask(r, file, mine, until, quit) catch {
            h.stop();
            return null;
        };
        return if (answer.width == 0) null else answer;
    }

    fn ended(process: sys.fd_t) bool {
        var fds = [1]linux.pollfd{.{ .fd = process, .events = linux.POLL.IN, .revents = 0 }};
        sys.poll(&fds, 0) catch {};
        return fds[0].revents != 0;
    }

    fn ask(r: *const Running, file: sys.fd_t, question: Ask, until: u64, quit: sys.fd_t) !Answer {
        try send(r.socket, std.mem.asBytes(&question), file);
        while (true) {
            const now = sys.monoNs();
            if (now >= until) return error.TooSlow;
            var fds = [_]linux.pollfd{ .{ .fd = r.socket, .events = linux.POLL.IN, .revents = 0 }, .{ .fd = quit, .events = linux.POLL.IN, .revents = 0 } };
            try sys.poll(&fds, until - now);
            if (fds[1].revents != 0) return error.Quit;
            if (fds[0].revents != 0) break;
        }
        // One byte more than an answer has, to notice a longer one.
        var buf: [@sizeOf(Answer) + 1]u8 align(@alignOf(Answer)) = undefined;
        return trusted(buf[0..try sys.read(r.socket, &buf)], &question);
    }

    /// An answer to `question` that can be gone by, whatever the helper has become.
    fn trusted(bytes: []const u8, question: *const Ask) error{Nonsense}!Answer {
        if (bytes.len != @sizeOf(Answer)) return error.Nonsense;
        const answer = std.mem.bytesToValue(Answer, bytes[0..@sizeOf(Answer)]);
        if (answer.turn != question.turn or (answer.width == 0) != (answer.height == 0)) return error.Nonsense;
        if (@max(answer.width, answer.height) > question.side) return error.Nonsense;
        return answer;
    }

    fn start(h: *Helper) !Running {
        if (h.program.len == 0) return error.NoHelper;
        const fd: sys.fd_t = @intCast(try sys.check(linux.memfd_create("buzz-pictures", linux.MFD.CLOEXEC | linux.MFD.ALLOW_SEALING)));
        defer sys.close(fd);
        _ = try sys.check(linux.ftruncate(fd, most_bytes));
        // Cut short by the helper, it would crash whoever reads it here.
        _ = try sys.check(linux.fcntl(fd, linux.F.ADD_SEALS, linux.F.SEAL_SHRINK | linux.F.SEAL_GROW | linux.F.SEAL_SEAL));
        const memory = try sys.mapShared(fd, most_bytes);
        errdefer sys.unmap(memory);
        var ends: [2]linux.fd_t = undefined;
        _ = try sys.check(linux.socketpair(linux.AF.UNIX, linux.SOCK.SEQPACKET | linux.SOCK.CLOEXEC, 0, &ends));
        defer sys.close(ends[1]);
        errdefer sys.close(ends[0]);
        // Nothing of the environment: it may hold secrets, and the helper needs none of it.
        const pid = try zui.os.spawn.spawn(h.program, &.{ "buzz", argument }, .{ .environ = .empty, .stdin = ends[1], .stdout = fd, .stderr = 2 });
        // Whoever collects every child of Buzz's may collect this one too, so it goes by a
        // descriptor from here on, not by a number that could be another's by then.
        const process = zui.os.spawn.exitFd(pid) catch |err| {
            zui.os.spawn.kill(pid);
            _ = zui.os.spawn.wait(pid) catch {};
            return err;
        };
        return .{ .socket = ends[0], .process = process, .memory = memory };
    }

    /// Ends the process, whatever it is doing.
    pub fn stop(h: *Helper) void {
        const r = h.running orelse return;
        h.running = null;
        _ = linux.pidfd_send_signal(r.process, .KILL, null, 0);
        var info: linux.siginfo_t = undefined;
        while (linux.errno(linux.waitid(.PIDFD, r.process, &info, linux.W.EXITED, null)) == .INTR) {}
        sys.close(r.process);
        sys.close(r.socket);
        sys.unmap(r.memory);
    }
};

const Control = extern struct { header: linux.cmsghdr, fd: sys.fd_t };

pub fn send(socket: sys.fd_t, bytes: []const u8, file: sys.fd_t) sys.Error!void {
    var iov = [_]std.posix.iovec_const{.{ .base = bytes.ptr, .len = bytes.len }};
    var control: Control = .{ .header = .{ .len = @offsetOf(Control, "fd") + @sizeOf(sys.fd_t), .level = linux.SOL.SOCKET, .type = linux.SCM.RIGHTS }, .fd = file };
    const msg: linux.msghdr_const = .{ .name = null, .namelen = 0, .iov = &iov, .iovlen = 1, .control = &control, .controllen = @sizeOf(Control), .flags = 0 };
    _ = try sys.check(linux.sendmsg(socket, &msg, linux.MSG.NOSIGNAL | linux.MSG.DONTWAIT));
}

// ── The helper's side ──

/// Puts a picture of `file` into `out` and says how big it is.
const Read = fn (file: sys.fd_t, question: *const Ask, out: []u32) anyerror![2]u32;

/// What the process does: answers on descriptor 0, with the shared memory as 1, until Buzz has gone.
/// `read_file` is `picture`, but in tests.
pub fn serve(comptime read_file: Read) noreturn {
    work(read_file) catch linux.exit_group(1);
    linux.exit_group(0);
}

fn work(comptime read_file: Read) !void {
    const memory = try sys.mapShared(1, most_bytes);
    try cage.lock("buzz-pictures", 1 << 30);
    while (true) {
        var question: Ask = undefined;
        const file = try receive(0, std.mem.asBytes(&question)) orelse return;
        var answer: Answer = .{ .turn = question.turn };
        if (read_file(file, &question, std.mem.bytesAsSlice(u32, memory))) |size| {
            answer.width, answer.height = size;
        } else |_| {}
        sys.close(file);
        _ = try sys.check(linux.sendto(0, std.mem.asBytes(&answer), @sizeOf(Answer), linux.MSG.NOSIGNAL, null, 0));
    }
}

/// Null when the other side has gone.
pub fn receive(socket: sys.fd_t, bytes: []u8) !?sys.fd_t {
    var iov = [_]std.posix.iovec{.{ .base = bytes.ptr, .len = bytes.len }};
    var control: Control = undefined;
    var msg: linux.msghdr = .{ .name = null, .namelen = 0, .iov = &iov, .iovlen = 1, .control = &control, .controllen = @sizeOf(Control), .flags = 0 };
    const n = try sys.check(linux.recvmsg(socket, &msg, linux.MSG.CMSG_CLOEXEC));
    if (n == 0) return null;
    if (n != bytes.len or msg.controllen < @offsetOf(Control, "fd") + @sizeOf(sys.fd_t)) return error.Nonsense;
    return control.fd;
}

pub fn picture(file: sys.fd_t, q: *const Ask, out: []u32) anyerror![2]u32 {
    if (q.what == .shape) return shapeOf(file);
    const data = try decode.slurp(file);
    defer pages.free(data);
    const side = @min(q.side, most_side);
    if (q.what == .drawing) return drawing(data, side, out);
    if (q.what == .cached and !current(data, q.mtime, q.size)) return error.Stale;
    var p = try decode.small(data, side, most_pixels);
    defer p.deinit();
    const w, const h = shrink.fit(p.width, p.height, side);
    try resize.resize(pages, out[0 .. w * h], w, h, .{ .pixels = p.frames[0].pixels, .width = p.width, .height = p.height }, resize.crisp);
    return .{ w, h };
}

/// How wide and high the picture is, by its first bytes: far quicker than reading it.
fn shapeOf(file: sys.fd_t) ![2]u32 {
    var b: [30]u8 = @splat(0);
    _ = try sys.check(linux.pread(file, &b, b.len, 0));
    const read = std.mem.readInt;
    const size: [2]u32 = switch (decode.Format.of(&b) orelse return error.Unknown) {
        .png => .{ read(u32, b[16..20], .big), read(u32, b[20..24], .big) },
        .gif => .{ read(u16, b[6..8], .little), read(u16, b[8..10], .little) },
        .webp => switch (b[15]) {
            ' ' => .{ read(u16, b[26..28], .little) & 0x3fff, read(u16, b[28..30], .little) & 0x3fff },
            'L' => .{ 1 + (read(u32, b[21..25], .little) & 0x3fff), 1 + (read(u32, b[21..25], .little) >> 14 & 0x3fff) },
            'X' => .{ 1 + @as(u32, read(u24, b[24..27], .little)), 1 + @as(u32, read(u24, b[27..30], .little)) },
            else => return error.Unknown,
        },
        .jpeg => try jpegShape(file),
    };
    if (@min(size[0], size[1]) == 0 or @max(size[0], size[1]) > most_long) return error.Broken;
    return size;
}

/// A JPEG says it in the part that starts a frame (SOF), after words and a small picture perhaps.
fn jpegShape(file: sys.fd_t) ![2]u32 {
    var at: i64 = 2;
    // Far more parts than there ever are.
    for (0..1000) |_| {
        var b: [9]u8 = undefined;
        if (try sys.check(linux.pread(file, &b, b.len, at)) < b.len or b[0] != 0xff) break;
        switch (b[1]) {
            // The picture itself starts, or there is none.
            0xd9, 0xda => break,
            0xc0...0xc3, 0xc5...0xc7, 0xc9...0xcb, 0xcd...0xcf => return .{ std.mem.readInt(u16, b[7..9], .big), std.mem.readInt(u16, b[5..7], .big) },
            else => {},
        }
        at += 2 + @as(i64, std.mem.readInt(u16, b[2..4], .big));
    }
    return error.Broken;
}

/// Whether a thumbnail's own words say it was made from a file of this age and, if it says, size.
fn current(data: []const u8, mtime: i64, size: u64) bool {
    var right = false;
    var at: usize = 8;
    while (at + 12 <= data.len) {
        const len = std.mem.readInt(u32, data[at..][0..4], .big);
        if (len > data.len - at - 12) break;
        const body = data[at + 8 ..][0..len];
        if (std.mem.eql(u8, data[at + 4 ..][0..4], "tEXt")) if (std.mem.cutScalar(u8, body, 0)) |kv| {
            if (std.mem.eql(u8, kv[0], "Thumb::MTime")) {
                // Some write a fraction as well.
                right = (std.fmt.parseInt(i64, std.mem.sliceTo(kv[1], '.'), 10) catch return false) == mtime;
                if (!right) return false;
            } else if (std.mem.eql(u8, kv[0], "Thumb::Size")) {
                if ((std.fmt.parseInt(u64, kv[1], 10) catch return false) != size) return false;
            }
        };
        at += 12 + len;
    }
    return right;
}

// ── SVG, through librsvg ──

const Box = extern struct { x: f64 = 0, y: f64 = 0, w: f64 = 0, h: f64 = 0 };
const Length = extern struct { length: f64 = 0, unit: c_int = 0 };
const rsvg_lib = load.Library(struct {
    rsvg_handle_new_from_data: *const fn ([*]const u8, usize, ?*?*anyopaque) callconv(.c) ?*anyopaque,
    rsvg_handle_get_intrinsic_size_in_pixels: *const fn (*anyopaque, *f64, *f64) callconv(.c) c_int,
    rsvg_handle_get_intrinsic_dimensions: *const fn (*anyopaque, *c_int, *Length, *c_int, *Length, *c_int, *Box) callconv(.c) void,
    rsvg_handle_render_document: *const fn (*anyopaque, *anyopaque, *const Box, ?*?*anyopaque) callconv(.c) c_int,
}, "librsvg-2.so.2");
const cairo_lib = load.Library(struct {
    cairo_image_surface_create_for_data: *const fn ([*]u32, c_int, c_int, c_int, c_int) callconv(.c) *anyopaque,
    cairo_create: *const fn (*anyopaque) callconv(.c) *anyopaque,
    cairo_destroy: *const fn (*anyopaque) callconv(.c) void,
    cairo_surface_flush: *const fn (*anyopaque) callconv(.c) void,
    cairo_surface_destroy: *const fn (*anyopaque) callconv(.c) void,
}, "libcairo.so.2");
const gobject_lib = load.Library(struct {
    g_object_unref: *const fn (*anyopaque) callconv(.c) void,
}, "libgobject-2.0.so.0");

fn drawing(data: []const u8, side: u32, out: []u32) ![2]u32 {
    const rsvg = try rsvg_lib.get();
    const cairo = try cairo_lib.get();
    const gobject = try gobject_lib.get();
    const handle = rsvg.rsvg_handle_new_from_data(data.ptr, data.len, null) orelse return error.Broken;
    defer gobject.g_object_unref(handle);
    var box: Box = .{};
    if (rsvg.rsvg_handle_get_intrinsic_size_in_pixels(handle, &box.w, &box.h) == 0) {
        // Its size is a share of the page's: only its shape counts.
        var ignored: [2]Length = undefined;
        var has: [3]c_int = undefined;
        rsvg.rsvg_handle_get_intrinsic_dimensions(handle, &has[0], &ignored[0], &has[1], &ignored[1], &has[2], &box);
        if (has[2] == 0) box = .{ .w = 1, .h = 1 };
    }
    const long = @max(box.w, box.h);
    if (!(box.w > 0 and box.h > 0 and std.math.isFinite(long))) return error.Broken;
    const s: f64 = @floatFromInt(side);
    const w: u32 = @max(1, @as(u32, @round(box.w / long * s)));
    const h: u32 = @max(1, @as(u32, @round(box.h / long * s)));
    @memset(out[0 .. w * h], 0);
    const surface = cairo.cairo_image_surface_create_for_data(out.ptr, 0, @intCast(w), @intCast(h), @intCast(w * 4));
    defer cairo.cairo_surface_destroy(surface);
    const cr = cairo.cairo_create(surface);
    defer cairo.cairo_destroy(cr);
    if (rsvg.rsvg_handle_render_document(handle, cr, &.{ .w = @floatFromInt(w), .h = @floatFromInt(h) }, null) == 0) return error.Broken;
    cairo.cairo_surface_flush(surface);
    return .{ w, h };
}

test "whatever the helper says, no more is read than there is" {
    var rnd = std.Random.DefaultPrng.init(11);
    const random = rnd.random();
    for (0..200_000) |_| {
        const question: Ask = .{ .turn = random.int(u8), .what = .picture, .side = random.uintAtMost(u32, most_side), .mtime = 0, .size = 0 };
        var bytes: [@sizeOf(Answer) + 1]u8 = undefined;
        for (std.mem.bytesAsSlice(u32, bytes[0..@sizeOf(Answer)])) |*n| n.* = switch (random.uintAtMost(u8, 4)) {
            0 => 0,
            1 => question.turn,
            2 => question.side +% random.int(u2) -% 1,
            3 => random.uintAtMost(u32, 4096),
            else => random.int(u32),
        };
        const len = if (random.int(u8) == 0) random.uintAtMost(usize, bytes.len) else @sizeOf(Answer);
        const a = Helper.trusted(bytes[0..len], &question) catch continue;
        try std.testing.expect(len == @sizeOf(Answer) and a.turn == question.turn and a.width <= question.side);
        try std.testing.expect(@as(u64, a.width) * a.height * 4 <= most_bytes and (a.width == 0) == (a.height == 0));
    }
}

inline fn chunk(comptime kind: []const u8, comptime body: []const u8) []const u8 {
    const len: [4]u8 = .{ 0, 0, 0, body.len };
    return comptime len ++ kind ++ body ++ "crc!";
}

test "a thumbnail counts only for the file it was made from, and damaged ones never crash" {
    const start = "\x89PNG\r\n\x1a\n" ++ chunk("IHDR", "0123456789abc");
    const right = start ++ chunk("tEXt", "Thumb::URI\x00file:///a") ++ chunk("tEXt", "Thumb::MTime\x001700000000") ++ chunk("IDAT", "x") ++ chunk("IEND", "");
    try std.testing.expect(current(right, 1_700_000_000, 5));
    try std.testing.expect(!current(right, 1_700_000_001, 5));
    try std.testing.expect(!current(start ++ chunk("IEND", ""), 0, 0));
    const sized = start ++ chunk("tEXt", "Thumb::Size\x0077") ++ chunk("tEXt", "Thumb::MTime\x00-3.25") ++ chunk("IEND", "");
    try std.testing.expect(current(sized, -3, 77) and !current(sized, -3, 78));
    try std.testing.expect(!current(start ++ chunk("tEXt", "Thumb::MTime\x00soon"), 0, 0));
    var rnd = std.Random.DefaultPrng.init(5);
    for (0..right.len) |n| _ = current(right[0..n], 1_700_000_000, 5);
    for (0..100_000) |_| {
        var bad = sized[0..sized.len].*;
        for (0..rnd.random().uintAtMost(usize, 4)) |_| bad[rnd.random().uintLessThan(usize, bad.len)] = rnd.random().int(u8);
        _ = current(&bad, -3, 77);
    }
}
