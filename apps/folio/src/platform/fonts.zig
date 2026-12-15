//! The editor's font: JetBrains Mono from the system, found with fontconfig's `fc-match` and
//! mapped read-only (the pages are shared with every other program using the file). Regular
//! is face 0, bold face 1, as `view/View.zig` expects.
//!
//! The order: "JetBrains Mono", then "JetBrainsMono Nerd Font" and "JetBrainsMono NF" (the same
//! letters with icons added), then whatever fontconfig gives for `monospace`. Without
//! fontconfig, a few common paths. All six first lookups run at once: `fc-match` takes about 10 ms, nearly all of it
//! its own start-up. The lookup is from ryos's tally (`desktop_fonts.zig`).
//!
//! Tests and shots never come here: they embed JetBrains Mono (`test_fonts.zig`), so they look
//! the same on every machine.

const std = @import("std");
const zui = @import("zui");

const text = zui.text;
const sys = zui.os.sys;
const spawn = zui.os.spawn;
const linux = std.os.linux;

/// The families tried, in order, before `monospace`. "JetBrainsMono NF" is the Nerd Fonts
/// build's short name (the copy in assets/fonts is one).
const families = [_][]const u8{ "JetBrains Mono", "JetBrainsMono Nerd Font", "JetBrainsMono NF" };

/// What was loaded: the family as the status bar names it.
pub const Loaded = struct {
    name_buf: [64]u8 = undefined,
    name_len: u8 = 0,

    pub fn name(l: *const Loaded) []const u8 {
        return l.name_buf[0..l.name_len];
    }
};

/// Adds the regular and the bold face to `fonts`. `NoFont` when nothing at all is found.
pub fn load(fonts: *text.Fonts, env: sys.Environ) !Loaded {
    var asks: [families.len][2]Ask = undefined;
    for (families, 0..) |family, i| {
        asks[i][0] = .start(env, family, 400);
        asks[i][1] = .start(env, family, 700);
    }
    var found: ?[2]Found = null;
    for (families, 0..) |family, i| {
        const regular = asks[i][0].finish(family);
        const bold = asks[i][1].finish(family);
        if (found != null) {
            if (regular) |r| r.release();
            if (bold) |b| b.release();
            continue;
        }
        if (regular) |r| found = .{ r, bold orelse r };
    }
    if (found == null) {
        const regular = Ask.start(env, "monospace", 400).finish(null);
        const bold = Ask.start(env, "monospace", 700).finish(null);
        if (regular) |r| found = .{ r, bold orelse r };
    }
    if (found == null) {
        const data = fallback() orelse return error.NoFont;
        found = .{ .of(data, "monospace"), .of(data, "monospace") };
    }
    const f = &found.?;
    try add(fonts, f[0].data, 400);
    try add(fonts, f[1].data, 700);
    var loaded: Loaded = .{};
    const shown = if (std.mem.indexOf(u8, f[0].family(), "JetBrains") != null) "JetBrains Mono" else f[0].family();
    const n = @min(shown.len, loaded.name_buf.len);
    @memcpy(loaded.name_buf[0..n], shown[0..n]);
    loaded.name_len = @intCast(n);
    return loaded;
}

/// A face from a mapped file: a variable font at the weight, a static one as it is.
fn add(fonts: *text.Fonts, data: []const u8, weight: u16) !void {
    if (fonts.addVariable(data, &.{.{ .tag = "wght".*, .value = @floatFromInt(weight) }})) |_| return else |_| {}
    _ = try fonts.add(data);
}

const Found = struct {
    data: []const u8,
    /// The family fontconfig named.
    family_buf: [64]u8 = undefined,
    family_len: u8 = 0,

    fn of(data: []const u8, name: []const u8) Found {
        var f: Found = .{ .data = data };
        const n = @min(name.len, f.family_buf.len);
        @memcpy(f.family_buf[0..n], name[0..n]);
        f.family_len = @intCast(n);
        return f;
    }

    fn family(f: *const Found) []const u8 {
        return f.family_buf[0..f.family_len];
    }

    fn release(f: Found) void {
        const mapped: text.system.Mapped = .{ .data = f.data };
        mapped.unmap();
    }
};

/// One `fc-match` under way.
const Ask = struct {
    pid: ?linux.pid_t = null,
    out: sys.fd_t = -1,

    fn start(env: sys.Environ, family: []const u8, weight: u16) Ask {
        const program = spawn.onPath(env, "fc-match") orelse return .{};
        var buf: [256]u8 = undefined;
        const pat = pattern(family, weight, &buf) orelse return .{};
        var fds: [2]sys.fd_t = undefined;
        _ = sys.check(linux.pipe2(&fds, .{ .CLOEXEC = true })) catch return .{};
        defer sys.close(fds[1]);
        // The face's index and its file: an index above 0 is a face of a collection, which
        // zui's parser doesn't read.
        const pid = spawn.spawn(program.z(), &.{ "fc-match", "-f", "%{index}:%{family[0]}:%{file}", pat }, .{ .environ = env, .stdout = fds[1] }) catch {
            sys.close(fds[0]);
            return .{};
        };
        return .{ .pid = pid, .out = fds[0] };
    }

    /// The file, mapped and parsed, or null. With `family`, null too when fontconfig found
    /// another family instead (it always finds something).
    fn finish(a: Ask, family: ?[]const u8) ?Found {
        const pid = a.pid orelse return null;
        defer sys.close(a.out);
        var buf: [4200]u8 = undefined;
        var len: usize = 0;
        while (len < buf.len) {
            const n = sys.read(a.out, buf[len..]) catch |err| switch (err) {
                error.Interrupted => continue,
                else => break,
            };
            if (n == 0) break;
            len += n;
        }
        const exit = spawn.wait(pid) catch return null;
        if (!exit.success()) return null;
        const line = std.mem.trim(u8, buf[0..len], " \n");
        const index, const rest = std.mem.cutScalar(u8, line, ':') orelse return null;
        if (!std.mem.eql(u8, index, "0")) return null;
        const got, const file = std.mem.cutScalar(u8, rest, ':') orelse return null;
        if (family) |f| if (!std.ascii.eqlIgnoreCase(f, got)) return null;
        const path = sys.Path.from(file) catch return null;
        const data = mapFont(path.z()) orelse return null;
        return .of(data, got);
    }
};

/// `family:weight=name` with fontconfig's special characters escaped.
fn pattern(family: []const u8, weight: u16, buf: []u8) ?[:0]const u8 {
    var w: std.Io.Writer = .fixed(buf);
    for (family) |c| {
        if (c == '\\' or c == '-' or c == ':' or c == ',') w.writeByte('\\') catch return null;
        w.writeByte(c) catch return null;
    }
    w.print(":weight={s}", .{if (weight >= 650) "bold" else "regular"}) catch return null;
    w.writeByte(0) catch return null;
    const out = w.buffered();
    return out[0 .. out.len - 1 :0];
}

fn mapFont(path: [*:0]const u8) ?[]const u8 {
    const mapped = text.system.map(path) orelse return null;
    _ = text.Font.init(mapped.data) catch {
        mapped.unmap();
        return null;
    };
    return mapped.data;
}

const mono_paths = [_][*:0]const u8{
    "/usr/share/fonts/jetbrains-mono-fonts/JetBrainsMono-Regular.ttf",
    "/usr/share/fonts/google-noto/NotoSansMono-Regular.ttf",
    "/usr/share/fonts/noto/NotoSansMono-Regular.ttf",
    "/usr/share/fonts/truetype/noto/NotoSansMono-Regular.ttf",
    "/usr/share/fonts/dejavu-sans-mono-fonts/DejaVuSansMono.ttf",
    "/usr/share/fonts/TTF/DejaVuSansMono.ttf",
    "/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf",
};

/// Without fontconfig: a common monospace file.
fn fallback() ?[]const u8 {
    for (mono_paths) |p| if (mapFont(p)) |data| return data;
    return null;
}

test "a pattern escapes fontconfig's special characters" {
    var buf: [64]u8 = undefined;
    try std.testing.expectEqualStrings("A\\-B\\:C\\,D:weight=bold", pattern("A-B:C,D", 700, &buf).?);
    var small: [8]u8 = undefined;
    try std.testing.expect(pattern("JetBrains Mono", 400, &small) == null);
}

test "this machine's monospace font loads as two faces, or there is none" {
    var fonts: text.Fonts = .{};
    const loaded = load(&fonts, .of(std.testing.environ)) catch |err| {
        try std.testing.expectEqual(error.NoFont, err);
        return;
    };
    try std.testing.expectEqual(2, fonts.count);
    try std.testing.expect(loaded.name().len > 0);
    try std.testing.expect(fonts.faces[0].font.glyphIndex('0') != 0);
}
