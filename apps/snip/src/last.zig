//! What the tool looks like the next time: the pointer in the picture or not, and how was drawn last. A few words in a file
//! in the person's folder for such things. Without it, or with nonsense in it, all is as at first.

const std = @import("std");
const zui = @import("zui");
const ink = @import("ink.zig");
const App = @import("app.zig").App;
const sys = zui.os.sys;
const private_file = zui.os.private_file;

fn path(env: sys.Environ) ?sys.Path {
    return sys.appFolder(env, "XDG_STATE_HOME", ".local/state", "snip/last") catch null;
}

pub fn read(app: *App, env: sys.Environ) void {
    const p = path(env) orelse return;
    var b: [1024]u8 = undefined;
    take(app, private_file.read(p.z(), &b) catch return);
}
fn take(app: *App, text: []const u8) void {
    const s = &app.sketch;
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    while (lines.next()) |line| {
        const name, const value = std.mem.cutScalar(u8, line, ' ') orelse continue;
        if (std.mem.eql(u8, name, "pointer")) app.pointer = std.mem.eql(u8, value, "yes");
        if (std.mem.eql(u8, name, "colour")) s.colour = std.fmt.parseInt(u24, value, 16) catch continue;
        if (std.mem.eql(u8, name, "marker_colour")) s.marker = std.fmt.parseInt(u24, value, 16) catch continue;
        if (std.mem.eql(u8, name, "thick")) s.thick = @floatFromInt(std.math.clamp(std.fmt.parseInt(u8, value, 10) catch continue, ink.thinnest, ink.thickest));
        inline for (comptime std.enums.values(ink.Tool)) |tool| if (std.mem.eql(u8, name, @tagName(tool))) {
            if (std.meta.stringToEnum(@field(ink.ways, @tagName(tool)), value)) |way| s.ways.set(tool, @backingInt(way));
        };
    }
}

pub fn write(app: *const App, env: sys.Environ) void {
    const p = path(env) orelse return;
    var b: [1024]u8 = undefined;
    const now = put(app, &b);
    // Mostly nothing is other than before, and then the disk has rest.
    var old: [1024]u8 = undefined;
    if (private_file.read(p.z(), &old)) |was| {
        if (std.mem.eql(u8, was, now)) return;
    } else |_| {}
    sys.makePath(p.parent().?, 0o700) catch return;
    private_file.replaceQuick(p.slice(), now) catch {};
}
fn put(app: *const App, b: []u8) []const u8 {
    const s = &app.sketch;
    var w: std.Io.Writer = .fixed(b);
    w.print("pointer {s}\ncolour {x:0>6}\nmarker_colour {x:0>6}\nthick {d}\n", .{ if (app.pointer) "yes" else "no", s.colour, s.marker, @round(s.thick) }) catch unreachable;
    inline for (comptime std.enums.values(ink.Tool)) |tool| {
        const way: @field(ink.ways, @tagName(tool)) = @fromBackingInt(s.ways.get(tool));
        w.print("{s} {s}\n", .{ @tagName(tool), @tagName(way) }) catch unreachable;
    }
    return w.buffered();
}

test "the next time it is as it was, and nonsense changes nothing" {
    const t = std.testing;
    const fonts = @import("fonts.zig").forTests();
    var a: App = .init(t.allocator, &fonts);
    defer a.deinit();
    a.pointer = true;
    a.sketch.colour = 0x0a0b0c;
    a.sketch.thick = 9;
    a.sketch.ways.set(.cover, 1);
    var b: [1024]u8 = undefined;
    const text = put(&a, &b);
    var c: App = .init(t.allocator, &fonts);
    defer c.deinit();
    take(&c, "thick 200\ncolour zz\narrow nothing\npen\n\n \xff\nbox oval");
    try t.expect(c.sketch.thick == 12 and c.sketch.colour == @import("sketch.zig").colours[0] and c.sketch.ways.get(.arrow) == 0 and c.sketch.ways.get(.box) == 1);
    take(&c, text);
    try t.expect(c.pointer and c.sketch.colour == 0x0a0b0c and c.sketch.thick == 9 and c.sketch.ways.get(.cover) == 1 and c.sketch.ways.get(.box) == 0);
}
