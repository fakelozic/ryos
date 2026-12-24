//! The design, as plain data: colours, sizes and motion. It is read from a file, so another look
//! needs no other program. Whatever the file leaves out is as here. A file with a mistake in it
//! changes nothing; the old design stays, and `read` says what is wrong and where.

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Style = struct {
    look: enum { night, day } = .night,
    corner: Corner = .{},
    bar: Bar = .{},
    shadow: Shadow = .{},
    glass: Glass = .{},
    motion: Motion = .{},
    keys: Keys = .{},
    night: Colors = .{},
    day: Day = .{},

    /// The corners of windows, in units. All of our own round things follow from it.
    pub const Corner = struct {
        radius: f32 = 13,
        /// 2 is a part of a circle, more bends earlier and softer. 3.3 is Apple's curve.
        exponent: f32 = 3.3,
    };

    /// What lies below apps that only ask for it to be soft. Their own colours are made for a plain blur, so it is
    /// made neither darker nor brighter.
    pub const Glass = struct {
        blur: f32 = 60,
        saturation: f32 = 1.4,
    };

    pub const Bar = struct {
        height: u8 = 34,
        text: f32 = 13,
    };

    pub const Shadow = struct {
        /// How far it reaches, and how far it hangs down, in units.
        size: f32 = 40,
        down: f32 = 12,
        /// 0 to 1.
        strength: f32 = 0.42,
        /// The fine line around windows, in the cool colour around the one in use.
        line: bool = true,
    };

    pub const Motion = struct {
        on: bool = true,
        /// How long opening and closing takes, and moving to a place, in thousandths of a second.
        open: u16 = 130,
        move: u16 = 170,
        /// The same for what opens from the panel.
        pop: u16 = 130,
        /// How long the lock's picture takes to fade once it is opened.
        unlock: u16 = 360,
        /// Without it windows open and close at once, and only the rest moves.
        appear: bool = true,
    };

    pub const Keys = struct {
        /// The keys go to the window under the mouse, after so many thousandths of a second. Without
        /// it only a click counts.
        follow_mouse: bool = true,
        after: u16 = 300,
    };

    pub const Colors = struct {
        paper: u24 = 0x101116,
        bar: u24 = 0x1a1c25,
        bar_idle: u24 = 0x15161d,
        ink: u24 = 0xf4f5fb,
        ink_idle: u24 = 0x858a9e,
        /// The fine line around windows, and what lies under a button with the mouse on it. Both
        /// are mostly see-through.
        hair: u24 = 0xffffff,
        /// Behind the windows to choose from.
        panel: u24 = 0x1a1c25,
        cool: u24 = 0x8697ff,
        hot: u24 = 0xff8045,
    };

    /// The same names with the day's own values: a file that changes one of them keeps the others.
    pub const Day = struct {
        paper: u24 = 0xf1f3f8,
        bar: u24 = 0xffffff,
        bar_idle: u24 = 0xf4f5fa,
        ink: u24 = 0x151720,
        ink_idle: u24 = 0x858a9e,
        hair: u24 = 0x151720,
        panel: u24 = 0xffffff,
        cool: u24 = 0x364ddc,
        hot: u24 = 0xd0440f,
    };

    pub fn colors(s: *const Style) Colors {
        if (s.look == .night) return s.night;
        var c: Colors = undefined;
        inline for (@typeInfo(Colors).@"struct".field_names) |name| @field(c, name) = @field(s.day, name);
        return c;
    }

    /// What is out of bounds, or null.
    fn wrong(s: *const Style) ?[]const u8 {
        const R = struct { f32, f32, f32, []const u8 };
        const all = [_]R{
            .{ s.corner.radius, 0, 40, "corner.radius must be 0 to 40" },
            .{ s.corner.exponent, 1, 20, "corner.exponent must be 1 to 20" },
            .{ @floatFromInt(s.bar.height), 20, 80, "bar.height must be 20 to 80" },
            .{ s.bar.text, 6, 40, "bar.text must be 6 to 40" },
            .{ s.shadow.size, 0, 120, "shadow.size must be 0 to 120" },
            .{ s.shadow.down, 0, 60, "shadow.down must be 0 to 60" },
            .{ s.shadow.strength, 0, 1, "shadow.strength must be 0 to 1" },
            .{ s.glass.blur, 1, 200, "glass.blur must be 1 to 200" },
            .{ s.glass.saturation, 0, 4, "glass.saturation must be 0 to 4" },
            .{ @floatFromInt(s.motion.open), 0, 2000, "motion.open must be 0 to 2000" },
            .{ @floatFromInt(s.motion.move), 0, 2000, "motion.move must be 0 to 2000" },
            .{ @floatFromInt(s.motion.pop), 0, 2000, "motion.pop must be 0 to 2000" },
            .{ @floatFromInt(s.keys.after), 0, 5000, "keys.after must be 0 to 5000" },
        };
        // Written so that NaN is wrong too.
        for (all) |r| if (!(r[0] >= r[1] and r[0] <= r[2])) return r[3];
        return null;
    }
};

/// Reads a design. `Bad`: `why` says what is wrong with it.
pub fn read(gpa: Allocator, text: [:0]const u8, why: *std.Io.Writer) error{ OutOfMemory, Bad }!Style {
    @setEvalBranchQuota(4000);
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var notes: std.zon.parse.Diagnostics = undefined;
    const s = std.zon.parse.fromSliceNoAlloc(Style, .{ .gpa = gpa, .arena = arena.allocator(), .source = text, .diagnostics = &notes }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.ParseZon => {
            why.print("{f}", .{notes.fmt("style.zon")}) catch {};
            return error.Bad;
        },
    };
    if (s.wrong()) |what| {
        why.print("style.zon: {s}\n", .{what}) catch {};
        return error.Bad;
    }
    return s;
}

test "a design is read, and what it leaves out stays" {
    const gpa = std.testing.allocator;
    var buf: [1000]u8 = undefined;
    var why: std.Io.Writer = .fixed(&buf);
    try std.testing.expectEqualDeep(Style{}, try read(gpa, ".{}", &why));
    const s = try read(gpa,
        \\// A comment.
        \\.{
        \\    .look = .day,
        \\    .corner = .{ .radius = 0 },
        \\    .motion = .{ .on = false },
        \\    .day = .{ .hot = 0x00ff00 },
        \\}
    , &why);
    try std.testing.expectEqual(@as(f32, 0), s.corner.radius);
    try std.testing.expectEqual((Style{}).corner.exponent, s.corner.exponent);
    try std.testing.expect(!s.motion.on);
    try std.testing.expectEqual(@as(u24, 0x00ff00), s.colors().hot);
    try std.testing.expectEqual((Style.Day{}).bar, s.colors().bar);
    // The example shows what is built in.
    try std.testing.expectEqualDeep(Style{}, try read(gpa, @embedFile("style.zon"), &why));
    try std.testing.expectEqualStrings("", why.buffered());
}

test "a design with a mistake is refused, with the place" {
    const gpa = std.testing.allocator;
    var buf: [1000]u8 = undefined;
    for ([_][:0]const u8{ "", ".{", ".{ .loook = .day }", ".{ .look = .dawn }", ".{\n .bar = .{ .height = 300 } }", ".{ .bar = .{ .height = 2 } }", ".{ .corner = .{ .radius = nan } }", ".{ .day = .{ .hot = 0x1000000 } }" }) |bad| {
        var why: std.Io.Writer = .fixed(&buf);
        try std.testing.expectError(error.Bad, read(gpa, bad, &why));
        try std.testing.expect(std.mem.startsWith(u8, why.buffered(), "style.zon"));
    }
}
