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

/// The most one search may take; then its letters stay empty boxes.
const patience_ns = 250 * std.time.ns_per_ms;
/// So long a picture waits for a font that is being looked for, so that no holes are seen that fill in at once.
const hold_ns = 40 * std.time.ns_per_ms;
/// And then for so long none waits again: a program that prints every script there is doesn't stop the window.
const rest_ns = std.time.ns_per_s;
/// A file bigger than this is no font.
const most_bytes = 64 << 20;

pub const Letters = struct {
    env: sys.Environ,
    fonts: text.Fonts = .{},
    late: text.desktop.Late = .{},
    /// Letters that no font here had, one of each group. The first `sought` of them have been looked for.
    asked: [64]u21 = undefined,
    asked_len: usize = 0,
    sought: usize = 0,
    search: ?Search = null,
    /// Until when pictures wait, and when they may wait again.
    held: u64 = 0,
    rested: u64 = 0,
    name_buf: [64]u8 = undefined,
    name_len: usize = 0,

    /// `family` may be empty: the desktop's.
    /// `weight`: how thick, 100 to 900; null for the desktop's. Bold is always thicker than that.
    pub fn load(env: sys.Environ, family: []const u8, weight: ?u16) !Letters {
        var l: Letters = .{ .env = env };
        errdefer l.close();
        const own = [_][]const u8{family};
        const families: []const []const u8 = if (family.len > 0) &own else &.{};
        const loaded = try text.desktop.load(&l.fonts, env, &.{
            .{ .kind = .mono, .weight = weight, .families = families },
            .{ .kind = .mono, .weight = @min(@max(700, (weight orelse 400) + 200), 900), .families = families },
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

    /// The face to draw `c` with: `face`, or if it hasn't got the letter, one that has. Null: one is being
    /// looked for (`step`).
    pub fn faceFor(l: *Letters, face: Face, c: u21) ?text.FaceId {
        const id = @backingInt(face);
        if (c < 0x80) return id;
        // Pictures come from the emoji font by themselves. Asked first only where most are pictures.
        if (c >= 0x1f000 and l.pictured(face, c)) return id;
        if (l.fonts.get(id).font.glyphIndex(c) != 0) return id;
        if (l.whoHas(c)) |other| return other;
        if (l.pictured(face, c)) return id;
        const group = groupOf(c);
        for (l.asked[0..l.asked_len], 0..) |a, i| if (groupOf(a) == group) return if (i < l.sought) id else null;
        if (l.asked_len == l.asked.len) return id;
        l.asked[l.asked_len] = c;
        l.asked_len += 1;
        return null;
    }

    /// Whether the emoji font has a picture for `c`, and that is what is drawn.
    fn pictured(l: *const Letters, face: Face, c: u21) bool {
        var words: [4]u8 = undefined;
        const n = std.unicode.utf8Encode(c, &words) catch return false;
        const from = l.fonts.get(@backingInt(face));
        const first: text.layout.Char = .{ .code = c, .start = 0, .end = n };
        if (!text.emoji.maybe(from, words[0..n], first, false)) return false;
        const pictures = (l.fonts.emoji orelse return false).open() orelse return false;
        return pictures.find(from, words[0..n], first, false) != null;
    }

    fn whoHas(l: *const Letters, c: u21) ?text.FaceId {
        for (0..l.fonts.count) |i| if (l.fonts.get(@intCast(i)).font.glyphIndex(c) != 0) return @intCast(i);
        return null;
    }

    /// Goes on looking for fonts, one letter after the other, and never waits. True when that brought
    /// something to an end, so that letters look different now. Call it again when `search.fd` can be read.
    pub fn step(l: *Letters, now: u64) bool {
        var ended = false;
        while (true) {
            if (l.search) |*s| {
                if (!s.hear(now)) return ended;
                l.take(s);
            } else {
                if (l.sought == l.asked_len) return ended;
                const c = l.asked[l.sought];
                // The font found for the one before may have it.
                if (l.whoHas(c) == null) {
                    l.search = .begin(l.env, c, now);
                    if (l.search != null) {
                        if (now >= l.rested) {
                            l.held = now + hold_ns;
                            l.rested = l.held + rest_ns;
                        }
                        continue;
                    }
                }
            }
            l.sought += 1;
            ended = true;
        }
    }

    /// Until when a picture is to wait for what is looked for; null: it isn't.
    pub fn waits(l: *const Letters, now: u64) ?u64 {
        return if (l.search != null and now < l.held) l.held else null;
    }

    /// Looks for nothing any more, and gives the font files back. Nothing may be drawn with them afterwards.
    /// Who still answers for them (`late`) is the caller's.
    pub fn close(l: *Letters) void {
        if (l.search) |*s| s.end();
        l.search = null;
        const faces = l.fonts.faces[0..l.fonts.count];
        for (faces, 0..) |*face, i| {
            const data = face.font.data;
            // Two faces of one file may share it.
            for (faces[0..i]) |*before| {
                if (before.font.data.ptr == data.ptr) break;
            } else (text.system.Mapped{ .data = data }).unmap();
        }
        l.fonts.count = 0;
    }

    /// Adds the first font of the list that zui can read and that has the letter.
    fn take(l: *Letters, s: *Search) void {
        s.end();
        defer l.search = null;
        var lines = std.mem.splitScalar(u8, s.buf[0..s.len], '\n');
        while (lines.next()) |line| {
            const index, const rest = std.mem.cutScalar(u8, line, ':') orelse continue;
            const format, const path = std.mem.cutScalar(u8, rest, ':') orelse continue;
            if (!std.mem.eql(u8, format, "TrueType")) continue;
            if (l.add(path, (std.fmt.parseInt(u32, index, 10) catch continue) & 0xffff, s.letter)) |_| return;
        }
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

/// fontconfig, asked which fonts have a letter.
const Search = struct {
    letter: u21,
    pid: spawn.pid_t,
    /// Its answer comes here.
    fd: sys.fd_t,
    until: u64,
    /// The best are first; the rest of a long list isn't needed.
    buf: [8 << 10]u8 = undefined,
    len: usize = 0,

    /// Null: there is nobody to ask.
    fn begin(env: sys.Environ, c: u21, now: u64) ?Search {
        const program = spawn.onPath(env, "fc-match") orelse return null;
        var pattern_buf: [48]u8 = undefined;
        const pattern = std.fmt.bufPrintSentinel(&pattern_buf, "monospace:charset={x}", .{c}, 0) catch return null;
        var fds: [2]sys.fd_t = undefined;
        _ = sys.check(linux.pipe2(&fds, .{ .CLOEXEC = true })) catch return null;
        defer sys.close(fds[1]);
        sys.setNonblocking(fds[0], true) catch {};
        const pid = spawn.spawn(program.z(), &.{ "fc-match", "-s", "-f", "%{index}:%{fontformat}:%{file}\n", pattern }, .{ .environ = env, .stdout = fds[1] }) catch {
            sys.close(fds[0]);
            return null;
        };
        return .{ .letter = c, .pid = pid, .fd = fds[0], .until = now + patience_ns };
    }

    /// Takes what it has said. True once that is all of it, or enough.
    fn hear(s: *Search, now: u64) bool {
        while (s.len < s.buf.len) {
            const n = sys.read(s.fd, s.buf[s.len..]) catch |err| switch (err) {
                error.Interrupted => continue,
                error.WouldBlock => return now >= s.until,
                else => return true,
            };
            if (n == 0) return true;
            s.len += n;
        }
        return true;
    }

    fn end(s: *Search) void {
        sys.close(s.fd);
        spawn.kill(s.pid);
        if (spawn.wait(s.pid)) |_| {} else |_| {}
    }
};

/// Looks until there is nothing more to look for.
fn untilFound(l: *Letters) !usize {
    var turns: usize = 0;
    while (true) : (turns += 1) {
        _ = l.step(sys.monoNs());
        const s = if (l.search) |*s| s else return turns;
        var p = [_]linux.pollfd{.{ .fd = s.fd, .events = linux.POLL.IN, .revents = 0 }};
        try sys.poll(&p, patience_ns);
    }
}

test "a letter no font here has is looked for beside the window, and found or given up" {
    const t = std.testing;
    var l: Letters = try .load(.of(t.environ), "", null);
    defer l.close();
    const c = 'अ';
    if (l.fonts.get(0).font.glyphIndex(c) != 0) return error.SkipZigTest;
    // Nothing waits: it is asked for, and until then there is no letter.
    try t.expectEqual(null, l.faceFor(.mono, c));
    try t.expectEqual(null, l.faceFor(.bold, c + 1));
    try t.expectEqual(1, l.asked_len);
    try t.expect(!l.step(0) and l.search != null);
    // A picture waits for it a moment, and the next one doesn't wait again.
    try t.expect(l.waits(1) != null and l.waits(hold_ns) == null);
    _ = try untilFound(&l);
    const id = l.faceFor(.mono, c).?;
    try t.expect(id == 0 or l.fonts.get(id).font.glyphIndex(c) != 0);
    try t.expect(l.search == null and l.waits(1) == null and l.sought == 1);

    // Nobody answers: it is given up in time. And with nobody to ask, at once.
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(t.io, .{ .sub_path = "fc-match", .data = "#!/bin/sh\nexec sleep 30\n" });
    var dir_buf: [4096]u8 = undefined;
    const dir = dir_buf[0..try tmp.dir.realPath(t.io, &dir_buf)];
    var path_buf: [4200]u8 = undefined;
    _ = try sys.check(linux.chmod(try std.fmt.bufPrintSentinel(&path_buf, "{s}/fc-match", .{dir}, 0), 0o755));
    var var_buf: [4200]u8 = undefined;
    const block = [_:null]?[*:0]const u8{try std.fmt.bufPrintSentinel(&var_buf, "PATH={s}:/usr/bin:/bin", .{dir}, 0)};
    l.env = .{ .block = &block };
    // As if it had never been found.
    while (l.fonts.count > 3) {
        l.fonts.count -= 1;
        (text.system.Mapped{ .data = l.fonts.faces[l.fonts.count].font.data }).unmap();
    }
    l.asked_len = 0;
    l.sought = 0;
    try t.expectEqual(null, l.faceFor(.mono, c));
    try t.expect(!l.step(5));
    try t.expect(!l.step(patience_ns));
    try t.expect(l.step(5 + patience_ns) and l.search == null);
    try t.expectEqual(0, l.faceFor(.mono, c));
    l.env = .empty;
    try t.expectEqual(null, l.faceFor(.mono, 'ก'));
    try t.expect(l.step(9) and l.search == null);
    try t.expectEqual(0, l.faceFor(.mono, 'ก'));
}

/// How many font files this program has in its memory. The emoji font is one for the whole program.
fn mapped() !usize {
    var room: [1 << 20]u8 = undefined;
    const fd = try sys.open("/proc/self/maps", .{ .CLOEXEC = true }, 0);
    defer sys.close(fd);
    var len: usize = 0;
    while (true) {
        const n = try sys.read(fd, room[len..]);
        if (n == 0) break;
        len += n;
    }
    var n: usize = 0;
    var lines = std.mem.splitScalar(u8, room[0..len], '\n');
    while (lines.next()) |line| for ([_][]const u8{ ".ttf", ".otf", ".ttc" }) |end| {
        n += @intFromBool(std.mem.endsWith(u8, line, end));
    };
    return n;
}

test "another font takes the place of the one before, and nothing of that stays behind" {
    const t = std.testing;
    const before = try mapped();
    for (0..6) |i| {
        var l: Letters = try .load(.of(t.environ), if (i % 2 == 0) "DejaVu Sans Mono" else "Noto Sans Mono", null);
        // One of another font too, if there is one that can be read.
        _ = l.faceFor(.mono, 'अ');
        _ = try untilFound(&l);
        try t.expect(try mapped() >= before + 3);
        l.close();
        _ = l.late.reap();
        try t.expectEqual(before, try mapped());
    }
}

test "a rare Chinese letter is looked for, and an emoji isn't" {
    const t = std.testing;
    var l: Letters = try .load(.of(t.environ), "", null);
    defer l.close();
    const rare = 0x20000;
    if (l.whoHas(rare) != null) return error.SkipZigTest;
    try t.expectEqual(null, l.faceFor(.mono, rare));
    try t.expectEqual(1, l.asked_len);
    if (l.fonts.emoji.?.open() == null) return error.SkipZigTest;
    try t.expectEqual(0, l.faceFor(.mono, 0x1f600));
    try t.expectEqual(1, l.asked_len);
}
