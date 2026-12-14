//! The desktop's own fonts: the ones KDE's settings name (`font=` for text, `fixed=` for
//! monospace, in `kdeglobals`), found with fontconfig's `fc-match` and mapped read-only, so
//! nothing is embedded and the pages are shared with every other program using the same file.
//!
//! Without KDE's settings it asks fontconfig for `sans-serif` and `monospace`; without
//! fontconfig it takes the first of a list of common paths. The same file is in buzz, glance
//! and tally (tally's also has `loadRoles`, for several weights); it belongs in zui
//! (`text.system`) once zui is pinned past `037b6e0`.

const std = @import("std");
const zui = @import("zui");

const text = zui.text;
const sys = zui.os.sys;
const spawn = zui.os.spawn;
const linux = std.os.linux;

pub const Kind = enum { sans, mono };

/// The most `kdeglobals` read. Its `[General]` group is near the top; the file is a few KB.
const max_config = 64 * 1024;

/// Adds one face per entry of `kinds`, in that order (face 0 is the first), from the desktop's
/// fonts. The files stay mapped for the rest of the run. `NoFont` when nothing at all is found.
pub fn load(fonts: *text.Fonts, env: sys.Environ, kinds: []const Kind) !void {
    var config: [max_config]u8 = undefined;
    const settings = readConfig(env, &config);

    // Both lookups at once: fc-match takes about 10 ms, nearly all of it its own start-up.
    std.debug.assert(kinds.len <= 2);
    var asks: [2]Ask = undefined;
    for (kinds, 0..) |kind, i| {
        const want = settings.of(kind);
        asks[i] = .start(env, want);
    }
    for (kinds, 0..) |kind, i| {
        const found = asks[i].finish(null) orelse fallback(kind) orelse return error.NoFont;
        try add(fonts, found, settings.of(kind).weight);
    }
}

/// One face an app wants from the desktop's fonts: the text or the monospace font, at a weight
/// of its own (null: the desktop's), and for `display` the family's display cut if it has one
/// ("Inter Display" for Inter: tighter, for big sizes).
pub const Role = struct {
    kind: Kind,
    weight: ?u16 = null,
    display: bool = false,
};

/// Adds one face per role, in that order (face 0 is the first). Every lookup runs at once, so
/// six cost about what one does. A display cut the desktop doesn't have is the family itself.
pub fn loadRoles(fonts: *text.Fonts, env: sys.Environ, roles: []const Role) !void {
    var config: [max_config]u8 = undefined;
    const settings = readConfig(env, &config);
    const most = text.Fonts.max_faces;
    std.debug.assert(roles.len <= most);
    var asks: [most]Ask = undefined;
    var names: [most][96]u8 = undefined;
    var display: [most]?[]const u8 = @splat(null);
    for (roles, 0..) |r, i| {
        var want = wantFor(settings, r);
        if (r.display) display[i] = std.fmt.bufPrint(&names[i], "{s} Display", .{want.family}) catch null;
        if (display[i]) |d| want.family = d;
        asks[i] = .start(env, want);
    }
    for (roles, 0..) |r, i| {
        const want = wantFor(settings, r);
        const found = if (display[i]) |d|
            asks[i].finish(d) orelse Ask.start(env, want).finish(null)
        else
            asks[i].finish(null);
        try add(fonts, found orelse fallback(r.kind) orelse return error.NoFont, want.weight);
    }
}

fn wantFor(settings: Settings, r: Role) Want {
    var want = settings.of(r.kind);
    if (r.weight) |w| want.weight = w;
    return want;
}

/// A face from a mapped file: a variable font at the asked weight, a static one as it is.
fn add(fonts: *text.Fonts, data: []const u8, weight: u16) !void {
    if (fonts.addVariable(data, &.{.{ .tag = "wght".*, .value = @floatFromInt(weight) }})) |_| return else |_| {}
    _ = try fonts.add(data);
}

/// A family and a weight (100 to 900, as CSS and OpenType count).
pub const Want = struct {
    family: []const u8,
    weight: u16 = 400,
};

pub const Settings = struct {
    sans: Want = .{ .family = "sans-serif" },
    mono: Want = .{ .family = "monospace" },

    pub fn of(s: Settings, kind: Kind) Want {
        return switch (kind) {
            .sans => s.sans,
            .mono => s.mono,
        };
    }
};

/// KDE's choices from `$XDG_CONFIG_HOME/kdeglobals` (or `~/.config/kdeglobals`), read into `buf`.
fn readConfig(env: sys.Environ, buf: []u8) Settings {
    const path = if (env.folder("XDG_CONFIG_HOME")) |dir|
        sys.Path.join(&.{ dir, "kdeglobals" })
    else if (env.folder("HOME")) |home|
        sys.Path.join(&.{ home, ".config/kdeglobals" })
    else
        return .{};
    const p = path catch return .{};
    const fd = sys.open(p.z(), .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0) catch return .{};
    defer sys.close(fd);
    var len: usize = 0;
    while (len < buf.len) {
        const n = sys.read(fd, buf[len..]) catch |err| switch (err) {
            error.Interrupted => continue,
            else => return .{},
        };
        if (n == 0) break;
        len += n;
    }
    return parse(buf[0..len]);
}

/// The `font=` and `fixed=` keys of the `[General]` group.
pub fn parse(config: []const u8) Settings {
    var s: Settings = .{};
    var in_general = false;
    var lines = std.mem.splitScalar(u8, config, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0 or line[0] == '#') continue;
        if (line[0] == '[') {
            in_general = std.mem.eql(u8, line, "[General]");
            continue;
        }
        if (!in_general) continue;
        const eq = std.mem.findScalar(u8, line, '=') orelse continue;
        // A key may carry flags, as in `font[$e]=`.
        var key = std.mem.trim(u8, line[0..eq], " \t");
        if (std.mem.findScalar(u8, key, '[')) |b| key = key[0..b];
        const want = qtFont(line[eq + 1 ..]) orelse continue;
        if (std.mem.eql(u8, key, "font")) s.sans = want;
        if (std.mem.eql(u8, key, "fixed")) s.mono = want;
    }
    return s;
}

/// A font as Qt writes it: `Family,size,pixels,hint,weight,...`. Qt 6 counts the weight 1 to
/// 1000 as CSS does and writes 16 fields or more; Qt 5 counted it 0 to 99 (50 regular, 75 bold)
/// in 10 or 11 fields.
fn qtFont(value: []const u8) ?Want {
    var fields = std.mem.splitScalar(u8, value, ',');
    const family = std.mem.trim(u8, fields.next() orelse return null, " \t");
    if (family.len == 0) return null;
    var count: usize = 1;
    var raw_weight: ?u16 = null;
    while (fields.next()) |field| : (count += 1) {
        if (count == 4) raw_weight = std.fmt.parseInt(u16, std.mem.trim(u8, field, " "), 10) catch null;
    }
    var want: Want = .{ .family = family };
    if (raw_weight) |w| want.weight = if (count >= 16) std.math.clamp(w, 100, 900) else qt5Weight(w);
    return want;
}

/// Qt 5's weights (QFont::Weight before Qt 6) to CSS's.
fn qt5Weight(w: u16) u16 {
    const steps = [_][2]u16{ .{ 0, 100 }, .{ 12, 200 }, .{ 25, 300 }, .{ 50, 400 }, .{ 57, 500 }, .{ 63, 600 }, .{ 75, 700 }, .{ 81, 800 }, .{ 87, 900 } };
    var best = steps[0];
    for (steps) |s| {
        if (@abs(@as(i32, s[0]) - w) < @abs(@as(i32, best[0]) - w)) best = s;
    }
    return best[1];
}

/// fontconfig's name for a weight, for a pattern.
fn weightName(w: u16) []const u8 {
    return switch (w) {
        0...149 => "thin",
        150...249 => "extralight",
        250...349 => "light",
        350...449 => "regular",
        450...549 => "medium",
        550...649 => "semibold",
        650...749 => "bold",
        750...849 => "extrabold",
        else => "black",
    };
}

/// `family:weight=name` with fontconfig's special characters escaped.
pub fn pattern(want: Want, buf: []u8) ?[:0]const u8 {
    var w: std.Io.Writer = .fixed(buf);
    for (want.family) |c| {
        if (c == '\\' or c == '-' or c == ':' or c == ',') w.writeByte('\\') catch return null;
        w.writeByte(c) catch return null;
    }
    w.print(":weight={s}", .{weightName(want.weight)}) catch return null;
    w.writeByte(0) catch return null;
    const out = w.buffered();
    return out[0 .. out.len - 1 :0];
}

/// One `fc-match` under way.
const Ask = struct {
    pid: ?linux.pid_t = null,
    out: sys.fd_t = -1,

    fn start(env: sys.Environ, want: Want) Ask {
        const program = spawn.onPath(env, "fc-match") orelse return .{};
        var buf: [512]u8 = undefined;
        const pat = pattern(want, &buf) orelse return .{};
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
    fn finish(a: Ask, family: ?[]const u8) ?[]const u8 {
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
        return mapFont(path.z());
    }
};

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

/// Without fontconfig: a common file, and for monospace the text font rather than nothing.
fn fallback(kind: Kind) ?[]const u8 {
    if (kind == .mono) {
        for (mono_paths) |p| if (mapFont(p)) |data| return data;
    }
    const found = text.system.first(&text.system.sans) orelse return null;
    return found.mapped.data;
}

test "KDE's font and fixed keys, Qt 6 and Qt 5 weights, only in [General]" {
    const s = parse(
        \\[Colors:View]
        \\font=Wrong,10,-1,5,700,0,0,0,0,0,0,0,0,0,0,1
        \\
        \\[General]
        \\fixed=JetBrainsMono Nerd Font,12,-1,5,400,0,0,0,0,0,0,0,0,0,0,1
        \\font[$e]=Inter,10,-1,5,57,0,0,0,0,0
        \\
        \\[KDE]
        \\fixed=Also Wrong,9
    );
    try std.testing.expectEqualStrings("Inter", s.sans.family);
    try std.testing.expectEqual(500, s.sans.weight);
    try std.testing.expectEqualStrings("JetBrainsMono Nerd Font", s.mono.family);
    try std.testing.expectEqual(400, s.mono.weight);
    const none = parse("[General]\nfont=\n");
    try std.testing.expectEqualStrings("sans-serif", none.sans.family);
    try std.testing.expectEqualStrings("monospace", none.mono.family);
}

test "a pattern escapes fontconfig's special characters" {
    var buf: [64]u8 = undefined;
    try std.testing.expectEqualStrings("A\\-B\\:C\\,D:weight=medium", pattern(.{ .family = "A-B:C,D", .weight = 500 }, &buf).?);
    var small: [8]u8 = undefined;
    try std.testing.expect(pattern(.{ .family = "Inter" }, &small) == null);
}

test "roles: a display cut when there is one, the family when there isn't" {
    var fonts: text.Fonts = .{};
    loadRoles(&fonts, .of(std.testing.environ), &.{
        .{ .kind = .sans, .weight = 300, .display = true },
        .{ .kind = .sans, .weight = 600 },
        .{ .kind = .mono },
    }) catch |err| {
        try std.testing.expectEqual(error.NoFont, err);
        return;
    };
    try std.testing.expectEqual(3, fonts.count);
    for (fonts.faces[0..3]) |f| try std.testing.expect(f.font.glyphIndex('7') != 0);
}

test "this machine's desktop fonts load, or there are none to load" {
    var fonts: text.Fonts = .{};
    load(&fonts, .of(std.testing.environ), &.{ .sans, .mono }) catch |err| {
        try std.testing.expectEqual(error.NoFont, err);
        return;
    };
    try std.testing.expectEqual(2, fonts.count);
    try std.testing.expect(fonts.faces[0].font.glyphIndex('a') != 0);
    try std.testing.expect(fonts.faces[1].font.glyphIndex('0') != 0);
}
