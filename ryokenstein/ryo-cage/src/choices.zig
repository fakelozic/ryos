//! What a person chose in Settings, as far as it is our work: `~/.config/ryo/settings.zon`. Settings
//! and the panel write it, we only read it, and again whenever it changes. The names and the numbers
//! are those of `prefs.zig` in the design's programs; the rest of the file is theirs.
//!
//! What the file leaves out stays null here, so that what this computer or the design says counts.

const std = @import("std");
const zui = @import("zui");
const Allocator = std.mem.Allocator;
const Style = @import("style.zig").Style;
const walls = @import("walls");
const Wish = @import("wallpaper.zig").Wish;
const Folder = @import("wallpaper.zig").Folder;

pub const Choices = struct {
    mode: ?enum { dark, light, auto } = null,
    color: Scheme = .orange,
    /// Thousandths of a second that things need to open. 0: nothing moves.
    motion: ?u16 = null,
    /// How windows open: slowly growing, at once but softly, or without any motion.
    open: enum { smooth, quick, instant } = .quick,
    wall: Wall = .{},
    /// Where a new window goes: where it was the last time, or into the middle.
    place: enum { last, middle } = .last,
    /// What gives a window the keys.
    focus: ?enum { click, hover } = null,
    /// A window dragged to a side of the screen fills half of it.
    snap: bool = true,
    mouse: Mouse = .{},
    touchpad: Touchpad = .{},
    keyboard: Keyboard = .{},
    keys: Keys = .{},
    rest: Rest = .{},
    lock: Lock = .{},
    displays: []const Display = &.{},
    /// Tried out for a moment: it counts more than the one with its name in `displays`.
    trial: ?Display = null,
    text: Text = .{},

    pub const Scheme = enum { orange, pink, mint };

    pub const Text = struct {
        font: []const u8 = "Inter",
        size: enum { small, normal, large } = .normal,

        /// How much larger all words are.
        pub fn factor(x: *const Text) f32 {
            return switch (x.size) {
                .small => 13.0 / 14.0,
                .normal => 1,
                .large => 16.0 / 14.0,
            };
        }
    };

    pub const Wall = struct {
        /// One we paint, or a file: "ryo:" and its name for a photo that comes with RyOS, "own:" for
        /// one of the person's own.
        name: []const u8 = "afterglow",
        plain: u24 = 0x222634,
    };

    pub const Mouse = struct {
        main: enum { left, right } = .left,
        pointer: enum { white, black } = .white,
        /// 0 to 100. 50: as the mouse says.
        speed: u8 = 50,
        constant: bool = true,
        double: u16 = 400,
        /// 0 to 100. 40: as the mouse says.
        scroll: u8 = 40,
        natural: bool = false,

        /// As libinput wants it, from -1 to 1.
        pub fn wish(m: *const Mouse) f64 {
            return (@as(f64, @floatFromInt(m.speed)) - 50) / 50;
        }

        /// The same at a constant speed: a quarter as far to four times as far.
        pub fn factor(m: *const Mouse) f64 {
            return std.math.pow(f64, 4, m.wish());
        }

        /// How much further the wheel goes: a quarter to two and a half times as far.
        pub fn turns(m: *const Mouse) f64 {
            const s = @as(f64, @floatFromInt(m.scroll));
            return if (s < 40) 0.25 + s / 40 * 0.75 else 1 + (s - 40) / 60 * 1.5;
        }
    };

    pub const Touchpad = struct { tap: bool = true, typing: bool = true };

    pub const Keyboard = struct {
        /// Null: the one of this computer.
        layout: ?[]const u8 = null,
        delay: u16 = 250,
        rate: u8 = 35,
    };

    /// "Super + Shift + S". Empty: none.
    pub const Keys = struct {
        search: []const u8 = "Super + Space",
        desktop: []const u8 = "Super + D",
        settings: []const u8 = "Super + I",
        clipboard: []const u8 = "Super + V",
        lock: []const u8 = "Super + L",
        capture: []const u8 = "Super + Shift + S",
    };

    /// In minutes that nobody was there. 0: never.
    pub const Rest = struct {
        dark: u16 = 10,
        sleep: u16 = 30,
        /// What the button on the computer does.
        button: enum { sleep, off, nothing } = .sleep,
    };

    /// When it locks by itself.
    pub const Lock = struct {
        /// So many minutes after the screen went dark. Null: never.
        dark: ?u16 = 0,
        /// Before the computer sleeps.
        sleep: bool = true,
    };

    pub const Display = struct {
        name: []const u8,
        /// 0: as the screen likes it best.
        width: u16 = 0,
        height: u16 = 0,
        rate: u32 = 0,
        /// In hundredths.
        scale: u16 = 100,
        brightness: u8 = 100,

        pub fn same(a: Display, b: Display) bool {
            return a.width == b.width and a.height == b.height and a.rate == b.rate and a.scale == b.scale and a.brightness == b.brightness;
        }
    };

    fn sane(c: *Choices) void {
        if (c.motion) |*m| m.* = @min(m.*, 1000);
        c.mouse.speed = @min(c.mouse.speed, 100);
        c.mouse.scroll = @min(c.mouse.scroll, 100);
        c.mouse.double = std.math.clamp(c.mouse.double, 200, 800);
        c.keyboard.delay = std.math.clamp(c.keyboard.delay, 150, 600);
        c.keyboard.rate = std.math.clamp(c.keyboard.rate, 10, 60);
    }

    /// The screen of this name, or null: nobody changed it.
    pub fn display(c: *const Choices, name: []const u8) ?Display {
        var found: ?Display = if (c.trial) |d| if (std.mem.eql(u8, d.name, name)) d else null else null;
        if (found == null) for (c.displays) |d| {
            if (std.mem.eql(u8, d.name, name)) found = d;
        };
        if (found) |*d| {
            d.scale = std.math.clamp(d.scale, 100, 200);
            d.brightness = std.math.clamp(d.brightness, 10, 100);
        }
        return found;
    }

    /// The light design, at this hour of the day.
    pub fn light(c: *const Choices, hour: u5) ?bool {
        return switch (c.mode orelse return null) {
            .dark => false,
            .light => true,
            .auto => hour >= 7 and hour < 19,
        };
    }

    /// The design with the person's wishes over it.
    pub fn over(c: *const Choices, style: *const Style, hour: u5) Style {
        var s = style.*;
        if (c.light(hour)) |yes| s.look = if (yes) .day else .night;
        if (c.motion) |millis| {
            // All that moves keeps its pace to the rest. To a design that opens nearly at once there is no pace.
            const moved = if (s.motion.open < 40) s.motion.move else @as(u32, s.motion.move) * millis / s.motion.open;
            s.motion.open = millis;
            s.motion.pop = millis;
            s.motion.move = @intCast(@min(2000, moved));
            if (millis == 0) s.motion.on = false;
        }
        switch (c.open) {
            .quick => {},
            .smooth => s.motion.open = @min(2000, s.motion.open / 5 * 8),
            .instant => s.motion.appear = false,
        }
        if (c.focus) |f| s.keys.follow_mouse = f == .hover;
        switch (c.color) {
            .orange => {},
            .pink => {
                s.night.hot = 0xff55a3;
                s.day.hot = 0xdb146d;
            },
            .mint => {
                s.night.hot = 0x4fe0a4;
                s.night.cool = 0x4fe0a4;
                s.day.hot = 0x007a55;
                s.day.cool = 0x0c776c;
            },
        }
        return s;
    }

    /// The wallpaper, in this look.
    pub fn wallpaper(c: *const Choices, light_look: bool) Wish {
        var w: Wish = .{ .name = walls.Name.of(c.wall.name) orelse .afterglow, .look = .{
            .light = light_look,
            .scheme = switch (c.color) {
                inline else => |s| @field(@FieldType(walls.Look, "scheme"), @tagName(s)),
            },
            .plain = c.wall.plain,
        } };
        for ([_]struct { []const u8, Folder }{ .{ "own:", .own }, .{ "ryo:", .ours } }) |m| {
            if (std.mem.startsWith(u8, c.wall.name, m[0])) w.fileNamed(m[1], c.wall.name[m[0].len..]);
        }
        return w;
    }
};

/// What was read, and the words in it.
pub const Kept = struct {
    arena: std.heap.ArenaAllocator,
    now: Choices = .{},

    pub fn init(gpa: Allocator) Kept {
        return .{ .arena = .init(gpa) };
    }

    pub fn deinit(k: *Kept) void {
        k.arena.deinit();
    }

    /// Takes the choices in `text`. `Bad`: there is a mistake in it (`why`), and the old ones stay.
    pub fn take(k: *Kept, text: [:0]const u8, why: *std.Io.Writer) error{ OutOfMemory, Bad }!void {
        @setEvalBranchQuota(4000);
        var arena: std.heap.ArenaAllocator = .init(k.arena.child_allocator);
        errdefer arena.deinit();
        const a = arena.allocator();
        var notes: std.zon.parse.Diagnostics = undefined;
        var c = std.zon.parse.fromSlice(Choices, .{ .gpa = a, .arena = a, .source = text, .diagnostics = &notes, .ignore_unknown_fields = true }) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.ParseZon => {
                why.print("{f}", .{notes.fmt("settings.zon")}) catch {};
                return error.Bad;
            },
        };
        c.sane();
        k.arena.deinit();
        k.arena = arena;
        k.now = c;
    }
};

const t = std.testing;

test "the file of Settings is read, what isn't ours is passed over, and a mistake changes nothing" {
    var k: Kept = .init(t.allocator);
    defer k.deinit();
    var buf: [1000]u8 = undefined;
    var why: std.Io.Writer = .fixed(&buf);
    try k.take(
        \\.{
        \\    .mode = .light, .color = .mint, .windows = .glass, .motion = 9999, .panel = .{ .icons = 24 },
        \\    .pins = .{ "buzz", "folio" }, .favourites = null, .focus = .hover, .place = .middle,
        \\    .mouse = .{ .speed = 200, .double = 1 },
        \\    .displays = .{ .{ .name = "DP-1", .scale = 150 }, .{ .name = "HDMI-A-1", .width = 1920, .height = 1080, .rate = 60000, .scale = 900, .brightness = 0 } },
        \\    .trial = .{ .name = "DP-1", .scale = 125 },
        \\}
    , &why);
    try t.expectEqual(.hover, k.now.focus.?);
    try t.expectEqual(@as(u16, 1000), k.now.motion.?);
    try t.expectEqual(@as(u8, 100), k.now.mouse.speed);
    try t.expectEqual(@as(u16, 200), k.now.mouse.double);
    try t.expectEqual(null, k.now.keyboard.layout);
    try t.expectEqual(@as(u16, 125), k.now.display("DP-1").?.scale);
    try t.expectEqual(@as(u16, 200), k.now.display("HDMI-A-1").?.scale);
    try t.expectEqual(@as(u8, 10), k.now.display("HDMI-A-1").?.brightness);
    try t.expectEqual(null, k.now.display("DP-2"));
    for ([_][:0]const u8{ "", ".{", ".{ .focus = .wink }", ".{ .motion = -1 }" }) |bad| {
        try t.expectError(error.Bad, k.take(bad, &why));
        try t.expectEqual(.hover, k.now.focus.?);
    }
    try t.expect(why.buffered().len > 20);
}

test "the sliders begin at what the mouse says" {
    try t.expectEqual(1, (Choices.Mouse{}).factor());
    try t.expectEqual(1, (Choices.Mouse{}).turns());
    try t.expectEqual(0.25, (Choices.Mouse{ .speed = 0 }).factor());
    try t.expectEqual(4, (Choices.Mouse{ .speed = 100 }).factor());
    try t.expectEqual(0.25, (Choices.Mouse{ .scroll = 0 }).turns());
    try t.expectEqual(2.5, (Choices.Mouse{ .scroll = 100 }).turns());
}

test "a wish goes over the design, and what nobody wished for stays the design's" {
    const plain: Style = .{ .motion = .{ .open = 200, .move = 300 } };
    try t.expectEqualDeep(plain, (Choices{}).over(&plain, 12));
    const c: Choices = .{ .mode = .auto, .motion = 100, .open = .smooth, .focus = .click, .color = .mint };
    const day = c.over(&plain, 7);
    try t.expectEqual(.day, day.look);
    try t.expectEqual(.night, c.over(&plain, 19).look);
    try t.expectEqual(@as(u16, 160), day.motion.open);
    try t.expectEqual(@as(u16, 150), day.motion.move);
    try t.expect(!day.keys.follow_mouse and day.motion.on and day.motion.appear);
    try t.expectEqual(@as(u24, 0x4fe0a4), c.over(&plain, 0).colors().hot);
    try t.expect(!(Choices{ .motion = 0 }).over(&plain, 0).motion.on);
    try t.expect(!(Choices{ .open = .instant }).over(&plain, 0).motion.appear);
}

test "a design that opens at once doesn't make every window glide for two seconds" {
    const c: Choices = .{ .motion = 130 };
    for ([_][3]u16{ .{ 130, 340, 340 }, .{ 65, 170, 340 }, .{ 40, 100, 325 }, .{ 10, 340, 340 }, .{ 0, 340, 340 } }) |q| {
        var style: Style = .{};
        style.motion.open = q[0];
        style.motion.move = q[1];
        try t.expectEqual(q[2], c.over(&style, 12).motion.move);
    }
}

test "a wallpaper is painted, a photo of ours, or the person's own" {
    for ([_]struct { []const u8, walls.Name, Folder, []const u8 }{
        .{ "dawn", .dawn, .own, "" },
        .{ "gone", .afterglow, .own, "" },
        .{ "own:a.png", .afterglow, .own, "a.png" },
        .{ "ryo:02-landscape-Blue hour.png", .afterglow, .ours, "02-landscape-Blue hour.png" },
        .{ "ryo:../a.png", .afterglow, .ours, "" },
    }) |x| {
        const w = (Choices{ .wall = .{ .name = x[0] }, .color = .mint }).wallpaper(true);
        try t.expectEqual(x[1], w.name);
        try t.expectEqual(x[2], w.from);
        try t.expectEqualStrings(x[3], std.mem.sliceTo(&w.file, 0));
        try t.expect(w.look.light and w.look.scheme == .mint);
    }
}
