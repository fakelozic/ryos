//! How loud alarms and timers may get: what was chosen for them in RyOS's Settings. Anywhere else nobody chose anything,
//! and they get as loud as they were made.

const std = @import("std");
const zui = @import("zui");
const sys = zui.os.sys;

/// Nobody is woken by less, whatever the file says.
const least = 10;
const most = 100;
const most_bytes = 256 << 10;

/// What each sample is multiplied by.
pub fn find(gpa: std.mem.Allocator, env: sys.Environ) f32 {
    return gain(chosen(gpa, env) catch null orelse most);
}
/// The scale of the sound server, so half here is half on any other slider.
fn gain(percent: u32) f32 {
    const v = @as(f32, @floatFromInt(std.math.clamp(percent, least, most))) / most;
    return v * v * v;
}

fn chosen(gpa: std.mem.Allocator, env: sys.Environ) !?u32 {
    const folder = try sys.appFolder(env, "XDG_CONFIG_HOME", ".config", "ryo") orelse return null;
    const path = try sys.Path.join(&.{ folder.slice(), "settings.zon" });
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    return inFile(a, try zui.os.private_file.readAlloc(a, path.z(), most_bytes, null));
}
fn inFile(a: std.mem.Allocator, text: []const u8) !?u32 {
    // Only this one entry of a file that is another program's.
    const File = struct { sounds: struct { loud: struct { alarm: ?u32 = null } = .{} } = .{} };
    const source = try a.dupeSentinel(u8, text, 0);
    if (!zui.os.zon.readable(source)) return error.Broken;
    var diagnostics: std.zon.parse.Diagnostics = undefined;
    const file = try std.zon.parse.fromSlice(File, .{
        .gpa = a,
        .arena = a,
        .source = source,
        .diagnostics = &diagnostics,
        .ignore_unknown_fields = true,
    });
    return file.sounds.loud.alarm;
}

const t = std.testing;

test "the scale of a volume slider, and never nothing" {
    try t.expectEqual(1, gain(100));
    try t.expectEqual(1, gain(4000));
    try t.expectApproxEqAbs(0.125, gain(50), 1e-6);
    try t.expectEqual(gain(10), gain(0));
}

test "it is read from RyOS's settings, and without them it is as it was made" {
    const dir = zui.os.private_file.testing_dir;
    const root = try dir.make("noon-level");
    defer dir.removeTree(root.slice()) catch {};
    var line: [4096]u8 = undefined;
    const block = [_:null]?[*:0]const u8{(try std.fmt.bufPrintSentinel(&line, "XDG_CONFIG_HOME={s}", .{root.slice()}, 0)).ptr};
    const env: sys.Environ = .{ .block = &block };
    try t.expectEqual(1, find(t.allocator, env));
    const folder = try sys.Path.join(&.{ root.slice(), "ryo" });
    try sys.makePath(folder.slice(), 0o700);
    const file = try sys.Path.join(&.{ folder.slice(), "settings.zon" });
    const cases = [_]struct { []const u8, f32 }{
        .{ ".{ .mode = .dark, .pins = .{ \"a\", \"b\" }, .sounds = .{ .messages = false, .loud = .{ .messages = 3, .alarm = 50 } } }", 0.125 },
        .{ ".{ .sounds = .{ .loud = .{ .alarm = 0 } } }", 0.001 },
        .{ ".{ .sounds = .{ .messages = true } }", 1 },
        .{ ".{ .mode = .light }", 1 },
        .{ ".{}", 1 },
        .{ ".{ .sounds = .{ .loud = .{ .alarm = -4 } } }", 1 },
        .{ ".{ .sounds = ", 1 },
        .{ "", 1 },
    };
    for (cases) |c| {
        try zui.os.private_file.replace(file.slice(), c[0]);
        try t.expectApproxEqAbs(c[1], find(t.allocator, env), 1e-6);
    }
}
