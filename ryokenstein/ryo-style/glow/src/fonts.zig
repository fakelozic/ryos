//! The faces: the family that was chosen, in the weights the design uses, and the monospace one for the
//! clock. While a chosen one isn't installed: Inter and JetBrains Mono. Settings loads its own, in
//! settings/fonts.zig, with what is here.

const std = @import("std");
const zui = @import("zui");
const Text = @import("prefs.zig").Prefs.Text;
const kit = @import("kit.zig");
const Job = @import("job.zig").Job;
const text = zui.text;
const sys = zui.os.sys;

pub const Face = enum(u8) {
    text,
    medium,
    bold,
    big,
    mono,
    /// The hours and minutes.
    mono_bold,
    /// For parts of a message. Without a file of it, it looks as `text`.
    italic,

    pub fn id(f: Face) text.FaceId {
        return @backingInt(f);
    }
};

const weights = [_]u16{ 400, 500, 600, 500 };
pub const inter = [_][]const u8{ "Inter Variable", "Inter" };
pub const mono = [_][]const u8{ "JetBrains Mono", "JetBrainsMono Nerd Font" };
/// The font with every weight in one file goes by a longer name in some places.
pub const variable = " Variable";

/// Where to look, the best first: what was chosen, then what we were drawn with.
pub const Families = struct {
    names: [2][Text.most + variable.len]u8 = undefined,
    sans: [2 + inter.len][]const u8 = undefined,
    mono: [2 + mono.len][]const u8 = undefined,

    /// In place: the lists point into it, and to the names in `chosen`.
    pub fn init(f: *Families, chosen: *const Text) void {
        fill(&f.names[0], chosen.font, &f.sans, &inter);
        fill(&f.names[1], chosen.mono, &f.mono, &mono);
    }
    fn fill(buf: []u8, name: []const u8, list: [][]const u8, rest: []const []const u8) void {
        list[0] = std.fmt.bufPrint(buf, "{s}" ++ variable, .{name}) catch name;
        list[1] = name;
        @memcpy(list[2..], rest);
    }
};

pub fn desktop(fonts: *text.Fonts, env: sys.Environ, chosen: *const Text) text.desktop.Error!text.desktop.Loaded {
    var f: Families = .{};
    f.init(chosen);
    const roles = [_]text.desktop.Role{
        .{ .weight = weights[0], .families = &f.sans },
        .{ .weight = weights[1], .families = &f.sans },
        .{ .weight = weights[2], .families = &f.sans },
        .{ .weight = weights[3], .families = &f.sans, .display = true },
        .{ .kind = .mono, .weight = 400, .families = &f.mono },
        .{ .kind = .mono, .weight = 600, .families = &f.mono },
    };
    const loaded = try text.desktop.load(fonts, env, &roles, text.desktop.limit_ns);
    addItalic(fonts, env, chosen.font);
    return loaded;
}

/// Which ones are loaded now.
pub const Loaded = struct {
    print: u64 = 0,

    pub fn of(chosen: *const Text) Loaded {
        var h: std.hash.Wyhash = .init(0);
        h.update(chosen.font);
        h.update("\n");
        h.update(chosen.mono);
        return .{ .print = h.final() };
    }
};

/// Takes other faces in the place of the old ones. Between two pictures only: afterwards everything is
/// to be drawn anew. `how` is `desktop` here, or the one of Settings.
pub fn exchange(fonts: *text.Fonts, cache: *text.GlyphCache, env: sys.Environ, chosen: *const Text, how: *const fn (*text.Fonts, sys.Environ, *const Text) text.desktop.Error!text.desktop.Loaded) ?text.desktop.Late {
    var fresh: text.Fonts = .{ .emoji = fonts.emoji };
    // The old ones stay when there is nothing better.
    const loaded = how(&fresh, env, chosen) catch return null;
    const old = fonts.*;
    fonts.* = fresh;
    cache.clear();
    kit.type_now.version +%= 1;
    for (old.faces[0..old.count], 0..) |*f, i| {
        // The italic one may be the plain one once more.
        const again = for (old.faces[0..i]) |*g| {
            if (g.font.data.ptr == f.font.data.ptr) break true;
        } else false;
        if (!again) (text.system.Mapped{ .data = f.font.data }).unmap();
    }
    return loaded.late;
}

/// Where Linuxes put it.
const italics = [_][*:0]const u8{
    "/usr/share/fonts/rsms-inter-fonts/Inter-Italic.ttf",
    "/usr/share/fonts/inter/Inter-Italic.ttf",
    "/usr/share/fonts/inter/InterVariable-Italic.ttf",
    "/usr/share/fonts/TTF/Inter-Italic.ttf",
    "/usr/share/fonts/truetype/inter/Inter-Italic.ttf",
};

fn addItalic(fonts: *text.Fonts, env: sys.Environ, family: []const u8) void {
    const file = if (std.mem.eql(u8, family, inter[1])) (if (text.system.first(&italics)) |f| f.mapped else null) else ask(env, family);
    if (file) |m| if (fonts.add(m.data)) |_| return else |_| m.unmap();
    fonts.faces[fonts.count] = fonts.faces[Face.text.id()];
    fonts.count += 1;
}
/// The slanted file of another family.
fn ask(env: sys.Environ, family: []const u8) ?text.system.Mapped {
    var room: [8192]u8 = undefined;
    var fixed: std.heap.FixedBufferAllocator = .init(&room);
    var b: [2 * Text.most + 40]u8 = undefined;
    var w: std.Io.Writer = .fixed(&b);
    for (family) |c| {
        if (std.mem.findScalar(u8, "\\-:,", c) != null) w.writeByte('\\') catch return null;
        w.writeByte(c) catch return null;
    }
    w.writeAll(":weight=regular:slant=italic\x00") catch return null;
    var job: Job = .{};
    defer job.stop();
    if (!job.start(env, &.{ "fc-match", "-f", "%{family[0]}\n%{slant}\n%{file}", w.buffer[0 .. w.end - 1 :0] }, "")) return null;
    const until = sys.monoNs() + 200 * std.time.ns_per_ms;
    while (true) {
        if (job.step(fixed.allocator())) |good| if (good) break else return null;
        const now = sys.monoNs();
        if (now >= until) return null;
        var fds = [1]std.os.linux.pollfd{.{ .fd = job.fd, .events = std.os.linux.POLL.IN, .revents = 0 }};
        sys.poll(&fds, until - now) catch return null;
    }
    var lines = std.mem.splitScalar(u8, job.said.items, '\n');
    const name = lines.next() orelse return null;
    if (!std.mem.startsWith(u8, name, family)) return null;
    // One that stands upright is what there is already.
    if (std.mem.eql(u8, lines.next() orelse "0", "0")) return null;
    const path = sys.Path.from(lines.rest()) catch return null;
    return text.system.map(path.z());
}

/// zui's own Inter, the same everywhere, for the tests: for the clock too.
pub fn forTests() text.Fonts {
    var f: text.Fonts = .{};
    for (weights, 0..) |w, i| {
        _ = f.addVariable(zui.ui.fonts.inter_variable, &.{ .wght(@floatFromInt(w)), .opsz(if (i == 3) 32 else 14) }) catch unreachable;
    }
    for ([_]f32{ 400, 600, 400 }) |w| _ = f.addVariable(zui.ui.fonts.inter_variable, &.{ .wght(w), .opsz(14) }) catch unreachable;
    return f;
}

test "what was chosen comes first, and then what we were drawn with" {
    const t = std.testing;
    var f: Families = .{};
    f.init(&.{ .font = "Noto Sans", .mono = "Hack" });
    try t.expectEqualStrings("Noto Sans Variable", f.sans[0]);
    try t.expectEqualStrings("Noto Sans", f.sans[1]);
    try t.expectEqualStrings("Inter Variable", f.sans[2]);
    try t.expectEqualStrings("Hack", f.mono[1]);
    try t.expectEqualStrings("JetBrains Mono", f.mono[2]);
    // The longest one that can be chosen still fits.
    const long = &@as([Text.most]u8, @splat('x'));
    f.init(&.{ .font = long });
    try t.expectEqualStrings(long ++ variable, f.sans[0]);
    try t.expect(!std.meta.eql(Loaded.of(&.{ .font = "ab" }), Loaded.of(&.{ .font = "a" })));
}
