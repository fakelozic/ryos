//! The recorded sound of an alarm: the one the sound theme of RyOS has for it. Where that theme isn't installed there is
//! none, and the bells made in sound.zig ring instead.

const std = @import("std");
const zui = @import("zui");
const sys = zui.os.sys;
const Allocator = std.mem.Allocator;

/// The name freedesktop's list of sounds has for it.
const place = "sounds/ryos/stereo/alarm-clock-elapsed.wav";
/// Larger than any sound that goes round and round.
const most_bytes = 32 << 20;
pub const rate = 48_000;

pub const Clip = struct {
    file: []u8,
    /// Two samples of 16 bits for each frame, left and right in turn.
    frames: []const u8,

    /// Null: it isn't there, or isn't what it says it is.
    pub fn find(gpa: Allocator, env: sys.Environ) ?Clip {
        if (sys.appFolder(env, "XDG_DATA_HOME", ".local/share", "") catch null) |own| if (at(gpa, own.slice())) |c| return c;
        var all = std.mem.tokenizeScalar(u8, env.get("XDG_DATA_DIRS") orelse "/usr/local/share:/usr/share", ':');
        while (all.next()) |dir| if (std.fs.path.isAbsolute(dir)) if (at(gpa, dir)) |c| return c;
        return null;
    }
    fn at(gpa: Allocator, dir: []const u8) ?Clip {
        const path = sys.Path.join(&.{ dir, place }) catch return null;
        const file = read(gpa, path) catch return null;
        return .{ .file = file, .frames = framesOf(file) orelse {
            gpa.free(file);
            return null;
        } };
    }
    pub fn deinit(c: *const Clip, gpa: Allocator) void {
        gpa.free(c.file);
    }

    pub fn len(c: *const Clip) usize {
        return c.frames.len / 4;
    }
    /// Left and right of one frame, from -1 to 1.
    pub fn frame(c: *const Clip, i: usize) [2]f32 {
        const f = c.frames[i * 4 ..][0..4];
        return .{ sample(f[0..2]), sample(f[2..4]) };
    }
    fn sample(b: *const [2]u8) f32 {
        return @as(f32, @floatFromInt(std.mem.readInt(i16, b, .little))) / 32768;
    }
};

fn read(gpa: Allocator, path: sys.Path) ![]u8 {
    const fd = try sys.open(path.z(), .{ .NONBLOCK = true }, 0);
    defer sys.close(fd);
    const is = try sys.fstat(fd);
    if (is.kind != .file or is.size > most_bytes) return error.Failed;
    const all = try gpa.alloc(u8, @intCast(is.size));
    errdefer gpa.free(all);
    var n: usize = 0;
    while (n < all.len) {
        const got = try sys.read(fd, all[n..]);
        if (got == 0) return error.Failed;
        n += got;
    }
    return all;
}

/// The sound in a WAV file, if it is of the one kind we play: stereo, 48 000 frames a second, 16 bits.
fn framesOf(file: []const u8) ?[]const u8 {
    if (file.len < 12 or !std.mem.eql(u8, file[0..4], "RIFF") or !std.mem.eql(u8, file[8..12], "WAVE")) return null;
    var rest = file[12..];
    var ours = false;
    while (rest.len >= 8) {
        const size = std.mem.readInt(u32, rest[4..8], .little);
        const body = rest[8..][0..@min(size, rest.len - 8)];
        if (std.mem.eql(u8, rest[0..4], "fmt ")) {
            if (body.len < 16) return null;
            ours = std.mem.readInt(u16, body[0..2], .little) == 1 and std.mem.readInt(u16, body[2..4], .little) == 2 and
                std.mem.readInt(u32, body[4..8], .little) == rate and std.mem.readInt(u16, body[14..16], .little) == 16;
        } else if (std.mem.eql(u8, rest[0..4], "data")) {
            // Cut short, it isn't the sound it was.
            return if (ours and body.len == size and size >= 4) body[0 .. body.len / 4 * 4] else null;
        }
        // Each piece begins at an even place.
        rest = rest[@min(rest.len, 8 + body.len + (body.len & 1))..];
    }
    return null;
}

const t = std.testing;

/// A file with these frames, and one odd piece of something else before them.
pub fn testFile(comptime samples: []const i16) [12 + 24 + 12 + 8 + samples.len * 2]u8 {
    var b: [12 + 24 + 12 + 8 + samples.len * 2]u8 = undefined;
    @memcpy(b[0..12], "RIFF\x00\x00\x00\x00WAVE");
    @memcpy(b[12..36], "fmt \x10\x00\x00\x00\x01\x00\x02\x00\x80\xbb\x00\x00\x00\xee\x02\x00\x04\x00\x10\x00");
    @memcpy(b[36..48], "LIST\x03\x00\x00\x00abc\x00");
    @memcpy(b[48..52], "data");
    std.mem.writeInt(u32, b[52..56], samples.len * 2, .little);
    for (samples, 0..) |v, i| std.mem.writeInt(i16, b[56 + i * 2 ..][0..2], v, .little);
    return b;
}

test "a WAV file of our kind, and all that isn't" {
    const good = testFile(&.{ 0, 16384, -32768, 32767 });
    const frames = framesOf(&good).?;
    const c: Clip = .{ .file = undefined, .frames = frames };
    try t.expectEqual(2, c.len());
    try t.expectEqual([2]f32{ 0, 0.5 }, c.frame(0));
    try t.expectEqual(-1, c.frame(1)[0]);
    // Cut anywhere, it is none and nothing breaks.
    for (0..good.len) |n| try t.expect(framesOf(good[0..n]) == null);
    // Another kind of sound: one channel, another speed, 24 bits, packed.
    for ([_]usize{ 20, 22, 25, 34 }) |i| {
        var bad = good;
        bad[i] +%= 1;
        try t.expect(framesOf(&bad) == null);
    }
    // A piece that says it is endless.
    var long = good;
    @memset(long[40..44], 0xff);
    try t.expect(framesOf(&long) == null);
    var random: std.Random.DefaultPrng = .init(7);
    for (0..20_000) |_| {
        var noise = good;
        for (0..4) |_| noise[random.random().uintLessThan(usize, noise.len)] = random.random().int(u8);
        if (framesOf(&noise)) |f| try t.expect(f.len % 4 == 0 and f.len > 0);
    }
}

test "it is found where sounds are installed, the person's own first" {
    const dir = zui.os.private_file.testing_dir;
    const root = try dir.make("noon-clip");
    defer dir.removeTree(root.slice()) catch {};
    var lines: [2][4096]u8 = undefined;
    const block = [_:null]?[*:0]const u8{
        (try std.fmt.bufPrintSentinel(&lines[0], "XDG_DATA_HOME={s}/home", .{root.slice()}, 0)).ptr,
        (try std.fmt.bufPrintSentinel(&lines[1], "XDG_DATA_DIRS=relative:{s}/none:{s}/usr", .{ root.slice(), root.slice() }, 0)).ptr,
    };
    const env: sys.Environ = .{ .block = &block };
    try t.expect(Clip.find(t.allocator, env) == null);
    const put = struct {
        fn at(r: sys.Path, sub: []const u8, bytes: []const u8) !void {
            const p = try sys.Path.join(&.{ r.slice(), sub, place });
            try sys.makePath(p.parent().?, 0o700);
            try zui.os.private_file.replace(p.slice(), bytes);
        }
    }.at;
    try put(root, "usr", &testFile(&.{ 1, 1 }));
    {
        const c = Clip.find(t.allocator, env).?;
        defer c.deinit(t.allocator);
        try t.expectEqual(1, c.len());
    }
    // One that is broken doesn't hide the good one.
    try put(root, "home", "RIFF");
    {
        const c = Clip.find(t.allocator, env).?;
        defer c.deinit(t.allocator);
        try t.expectEqual(1, c.len());
    }
    try put(root, "home", &testFile(&.{ 1, 1, 2, 2 }));
    const c = Clip.find(t.allocator, env).?;
    defer c.deinit(t.allocator);
    try t.expectEqual(2, c.len());
}
