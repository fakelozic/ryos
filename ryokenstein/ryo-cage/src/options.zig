//! What the command line says.

const std = @import("std");
const Screen = @import("screen.zig").Options;
const Real = @import("real.zig").Options;

pub const max_apps = 16;

pub const usage =
    \\Usage: ryo-cage [OPTIONS] [-- APP [ARGS...]]...
    \\
    \\Shows apps on a screen in memory: nothing appears on your desktop. Each "--" starts one app.
    \\With --screen it takes the real screen instead, from a text screen (Ctrl+Alt+F3).
    \\Ctrl+Alt+Backspace always ends it.
    \\
    \\  --size WxH       the screen in pixels (2560x1440; a real one: its own)
    \\  --scale N        how much larger things are drawn, 0.5 to 4 (1)
    \\  --hz N           pictures a second (144; a real one: its fastest)
    \\  --after SECONDS  stop after this time (default: when all apps ended)
    \\  --picture FILE   write the screen to this PNG file at the end
    \\  --style FILE     the design (~/.config/ryo/style.zon); read again whenever it changes
    \\  --settings FILE  what the person chose (~/.config/ryo/settings.zon); read again as well
    \\  --panel FILE     the program for the panel; started again whenever it ends
    \\  --parts FILE     the program that starts the parts (parts/); started again whenever it ends
    \\  --lock FILE      the program that locks the screen; started again while it is locked
    \\  --hands FILE     in memory: pretend hands do what the file says (src/act.zig)
    \\  --timing FILE    write when each picture was drawn and shown to this file
    \\
    \\  --screen         the real screen
    \\  --plug NAME      which monitor, such as HDMI-A-1 (the first)
    \\  --card FILE      which graphics card, such as /dev/dri/card1 (the first with a monitor; in
    \\                   memory: /dev/dri/renderD128)
    \\  --draw WHAT      card or processor (on a real screen the card if it can, else the processor)
    \\  --drawn-cursor   draw the cursor into the picture, not on a layer of its own
    \\  --direct         don't ask the login service. Only for root, in a virtual machine
    \\
;

pub const Options = struct {
    screen: Screen = .{},
    /// Nanoseconds.
    after: ?u64 = null,
    picture: ?[*:0]const u8 = null,
    timing: ?[*:0]const u8 = null,
    style: ?[*:0]const u8 = null,
    settings: ?[*:0]const u8 = null,
    hands: ?[*:0]const u8 = null,
    panel: ?[]const u8 = null,
    parts: ?[]const u8 = null,
    lock: ?[]const u8 = null,
    /// Take the real screen.
    on_screen: bool = false,
    real: Real = .{},
    /// Null: a real screen takes the card if it can, one in memory the processor.
    draw: ?enum { card, processor } = null,
    apps: [max_apps][]const [*:0]const u8 = undefined,
    app_count: usize = 0,

    /// `args` starts with a "--"; so does each app.
    fn takeApps(start: Options, args: []const [:0]const u8, store: [][*:0]const u8) error{Bad}!Options {
        var o = start;
        for (args, store[0..args.len]) |arg, *into| into.* = arg.ptr;
        var from: usize = 1;
        for (1..args.len + 1) |i| if (i == args.len or is(args[i], "--")) {
            if (i == from or o.app_count == max_apps) return error.Bad;
            o.apps[o.app_count] = store[from..i];
            o.app_count += 1;
            from = i + 1;
        };
        return o;
    }
};

/// `store` is as long as `args`; the apps in the answer point into it.
pub fn parse(args: []const [:0]const u8, store: [][*:0]const u8) error{ Help, Bad }!Options {
    var o: Options = .{};
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        if (is(arg, "--")) return o.takeApps(args[i..], store);
        if (is(arg, "--help") or is(arg, "-h")) return error.Help;
        if (is(arg, "--screen")) {
            o.on_screen = true;
            continue;
        }
        if (is(arg, "--drawn-cursor")) {
            o.real.wish.layer = false;
            continue;
        }
        if (is(arg, "--direct")) {
            o.real.direct = true;
            continue;
        }
        i += 1;
        if (i == args.len) return error.Bad;
        const value = args[i];
        if (is(arg, "--size")) {
            const x = std.mem.findScalar(u8, value, 'x') orelse return error.Bad;
            o.screen.width = std.fmt.parseInt(u32, value[0..x], 10) catch return error.Bad;
            o.screen.height = std.fmt.parseInt(u32, value[x + 1 ..], 10) catch return error.Bad;
            if (@min(o.screen.width, o.screen.height) < 16 or @max(o.screen.width, o.screen.height) > 16384) return error.Bad;
            o.real.wish.size = .{ o.screen.width, o.screen.height };
        } else if (is(arg, "--scale")) {
            o.screen.scale = @intFromFloat(@round(try number(value, 0.5, 4) * 120));
        } else if (is(arg, "--hz")) {
            o.screen.mhz = @intFromFloat(@round(try number(value, 1, 1000) * 1000));
            o.real.wish.mhz = o.screen.mhz;
        } else if (is(arg, "--after")) {
            o.after = @intFromFloat(try number(value, 0, 1e6) * std.time.ns_per_s);
        } else if (is(arg, "--picture")) {
            o.picture = value.ptr;
        } else if (is(arg, "--style")) {
            o.style = value.ptr;
        } else if (is(arg, "--settings")) {
            o.settings = value.ptr;
        } else if (is(arg, "--panel")) {
            o.panel = value;
        } else if (is(arg, "--parts")) {
            o.parts = value;
        } else if (is(arg, "--lock")) {
            o.lock = value;
        } else if (is(arg, "--hands")) {
            o.hands = value.ptr;
        } else if (is(arg, "--timing")) {
            o.timing = value.ptr;
        } else if (is(arg, "--plug")) {
            o.real.wish.plug = value;
        } else if (is(arg, "--card")) {
            o.real.card = value.ptr;
        } else if (is(arg, "--draw")) {
            o.draw = std.meta.stringToEnum(@TypeOf(o.draw.?), value) orelse return error.Bad;
        } else return error.Bad;
    }
    return o;
}

fn number(text: []const u8, least: f64, most: f64) error{Bad}!f64 {
    const n = std.fmt.parseFloat(f64, text) catch return error.Bad;
    // Written so that NaN fails too.
    return if (n >= least and n <= most) n else error.Bad;
}

fn is(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

test "each -- starts an app" {
    var store: [16][*:0]const u8 = undefined;
    const o = try parse(&.{ "--size", "800x600", "--scale", "1.25", "--draw", "card", "--", "a", "-x", "--", "b" }, &store);
    try std.testing.expectEqual(@as(u32, 150), o.screen.scale);
    try std.testing.expect(o.draw.? == .card);
    try std.testing.expectEqual(@as(usize, 2), o.app_count);
    try std.testing.expectEqualStrings("-x", std.mem.span(o.apps[0][1]));
    try std.testing.expectEqualStrings("b", std.mem.span(o.apps[1][0]));
    for ([_][]const [:0]const u8{ &.{"--"}, &.{ "--", "--", "a" }, &.{"--size"}, &.{ "--size", "800" }, &.{ "--size", "0x5" }, &.{ "--scale", "nan" }, &.{ "--hz", "0" }, &.{ "--draw", "me" }, &.{"tally"} }) |bad| {
        try std.testing.expectError(error.Bad, parse(bad, &store));
    }
}
