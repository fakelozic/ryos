//! The letters: the font of the settings or the desktop's, and for letters it doesn't have, another one
//! that is installed.

const std = @import("std");
const zui = @import("zui");

const text = zui.text;
const sys = zui.os.sys;
const spawn = zui.os.spawn;
const linux = std.os.linux;

pub const Face = enum(text.FaceId) { mono, bold, sans };

/// Letters that are found in one go. The many thousand of Chinese, Japanese and Korean are one group: a font
/// has them all or none.
fn groupOf(c: u21) u32 {
    return if (c >= 0x2e80 and c < 0xa4d0 or c >= 0xac00 and c < 0xd7b0 or c >= 0xf900 and c < 0xfb00 or c >= 0x20000) 0 else c >> 5;
}

/// The most a letter may wait for another font to be found; then it stays an empty box.
const patience_ns = 250 * std.time.ns_per_ms;
/// A file bigger than this is no font.
const most_bytes = 64 << 20;

pub const Letters = struct {
    env: sys.Environ,
    fonts: text.Fonts = .{},
    late: text.desktop.Late = .{},
    /// Which letters were asked for already, 32 at a time.
    asked: [64]u32 = undefined,
    asked_len: usize = 0,
    name_buf: [64]u8 = undefined,
    name_len: usize = 0,

    /// `family` may be empty: the desktop's.
    pub fn load(env: sys.Environ, family: []const u8) !Letters {
        var l: Letters = .{ .env = env };
        const own = [_][]const u8{family};
        const families: []const []const u8 = if (family.len > 0) &own else &.{};
        const loaded = try text.desktop.load(&l.fonts, env, &.{
            .{ .kind = .mono, .families = families },
            .{ .kind = .mono, .weight = 700, .families = families },
            .{ .kind = .sans },
        }, text.desktop.limit_ns);
        l.late = loaded.late;
        const got = loaded.family(0);
        l.name_len = @min(got.len, l.name_buf.len);
        @memcpy(l.name_buf[0..l.name_len], got[0..l.name_len]);
        l.fonts.emoji = text.desktop.emoji(env);
        return l;
    }

    /// The family it is, as fontconfig names it.
    pub fn name(l: *const Letters) []const u8 {
        return l.name_buf[0..l.name_len];
    }

    /// The face to draw `c` with: `face`, or if it hasn't got the letter, one that has.
    pub fn faceFor(l: *Letters, face: Face, c: u21) text.FaceId {
        const id = @backingInt(face);
        // Pictures come from the emoji font by themselves.
        if (c < 0x80 or c >= 0x1f000) return id;
        if (l.fonts.get(id).font.glyphIndex(c) != 0) return id;
        for (0..l.fonts.count) |i| if (l.fonts.get(@intCast(i)).font.glyphIndex(c) != 0) return @intCast(i);
        const group = groupOf(c);
        if (std.mem.findScalar(u32, l.asked[0..l.asked_len], group) != null or l.asked_len == l.asked.len) return id;
        l.asked[l.asked_len] = group;
        l.asked_len += 1;
        return l.find(c) orelse id;
    }

    /// Asks fontconfig which fonts have it, and takes the first that zui can read.
    fn find(l: *Letters, c: u21) ?text.FaceId {
        const program = spawn.onPath(l.env, "fc-match") orelse return null;
        var pattern_buf: [48]u8 = undefined;
        const pattern = std.fmt.bufPrintSentinel(&pattern_buf, "monospace:charset={x}", .{c}, 0) catch return null;
        var fds: [2]sys.fd_t = undefined;
        _ = sys.check(linux.pipe2(&fds, .{ .CLOEXEC = true })) catch return null;
        defer sys.close(fds[0]);
        const pid = spawn.spawn(program.z(), &.{ "fc-match", "-s", "-f", "%{index}:%{fontformat}:%{file}\n", pattern }, .{ .environ = l.env, .stdout = fds[1] }) catch {
            sys.close(fds[1]);
            return null;
        };
        sys.close(fds[1]);
        // The best are first; the rest of a long list isn't needed.
        var buf: [16 << 10]u8 = undefined;
        var n: usize = 0;
        const end = sys.monoNs() + patience_ns;
        while (n < buf.len) {
            var p = [_]linux.pollfd{.{ .fd = fds[0], .events = linux.POLL.IN, .revents = 0 }};
            const now = sys.monoNs();
            if (now >= end) break;
            sys.poll(&p, end - now) catch break;
            if (p[0].revents == 0) break;
            const got = sys.read(fds[0], buf[n..]) catch break;
            if (got == 0) break;
            n += got;
        }
        spawn.kill(pid);
        if (spawn.wait(pid)) |_| {} else |_| {}
        var lines = std.mem.splitScalar(u8, buf[0..n], '\n');
        while (lines.next()) |line| {
            const index, const rest = std.mem.cutScalar(u8, line, ':') orelse continue;
            const format, const path = std.mem.cutScalar(u8, rest, ':') orelse continue;
            if (!std.mem.eql(u8, format, "TrueType")) continue;
            if (l.add(path, (std.fmt.parseInt(u32, index, 10) catch continue) & 0xffff, c)) |id| return id;
        }
        return null;
    }

    fn add(l: *Letters, path: []const u8, index: u32, c: u21) ?text.FaceId {
        const p = sys.Path.from(path) catch return null;
        const fd = sys.open(p.z(), .{ .CLOEXEC = true }, 0) catch return null;
        defer sys.close(fd);
        const size = (sys.fstat(fd) catch return null).size;
        if (size == 0 or size > most_bytes) return null;
        const at = sys.check(linux.mmap(null, @intCast(size), .{ .READ = true }, .{ .TYPE = .PRIVATE }, fd, 0)) catch return null;
        const data = @as([*]align(std.heap.page_size_min) const u8, @ptrFromInt(at))[0..@intCast(size)];
        if (l.fonts.addFace(data, @intCast(index))) |id| {
            if (l.fonts.get(id).font.glyphIndex(c) != 0) return id;
            l.fonts.count -= 1;
        } else |_| {}
        _ = linux.munmap(data.ptr, data.len);
        return null;
    }
};
