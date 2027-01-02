//! What the pages are made of. Everything in a computer is a thing with a name and facts about it, whatever it is: so every
//! page is shown, searched and copied in one way, and whoever reads the computer needs to know nothing about windows.

const std = @import("std");
const frame = @import("frame");
pub const Readings = frame.shared.readings.Readings;
pub const Sign = frame.Sign;

pub const Page = enum {
    overview,
    processor,
    memory,
    graphics,
    displays,
    disks,
    usb,
    network,
    bluetooth,
    sound,
    power,
    system,
    drivers,

    pub fn words(p: Page) []const u8 {
        return switch (p) {
            .overview => "Overview",
            .processor => "Processor",
            .memory => "Memory",
            .graphics => "Graphics",
            .displays => "Displays",
            .disks => "Disks",
            .usb => "USB",
            .network => "Network",
            .bluetooth => "Bluetooth",
            .sound => "Sound",
            .power => "Power",
            .system => "System",
            .drivers => "Drivers",
        };
    }
    pub fn sign(p: Page) Sign {
        return switch (p) {
            .overview => .star,
            .processor => .processor,
            .memory => .memory,
            .graphics => .graphics,
            .displays => .desktop,
            .disks => .disk,
            .usb => .ports,
            .network => .network,
            .bluetooth => .bluetooth,
            .sound => .sound,
            .power => .power,
            .system => .chip,
            .drivers => .copy,
        };
    }
    /// What it says when there is nothing to show.
    pub fn nothing(p: Page) [2][]const u8 {
        return switch (p) {
            .overview, .processor, .memory, .system, .drivers => .{ "Nothing was found", "Linux says nothing about it here." },
            .graphics => .{ "No graphics card", "Pictures are made by the processor." },
            .displays => .{ "No display", "None is plugged in, or it doesn’t say what it is." },
            .disks => .{ "No disks", "Linux sees none." },
            .usb => .{ "No USB", "This computer has no USB ports, or they are off." },
            .network => .{ "No network", "There is no network card, or it has no driver. Drivers shows what has none." },
            .bluetooth => .{ "No Bluetooth", "There is no Bluetooth in this computer, or it is off." },
            .sound => .{ "No sound", "Linux sees nothing that plays or records." },
            .power => .{ "No battery", "This computer runs on the mains." },
        };
    }
};

pub const Fact = struct {
    what: []const u8,
    is: []const u8,
    /// It tells this computer from every other: it is shown when asked for, and is in no report.
    private: bool = false,
    /// On the first page too.
    brief: bool = false,
};
pub const Thing = struct {
    name: []const u8,
    sign: Sign,
    /// At the end of its line.
    right: []const u8 = "",
    /// How far in: what hangs on the one before.
    depth: u8 = 0,
    /// Over it, where a new part begins.
    head: []const u8 = "",
    /// Something is wrong with it.
    bad: bool = false,
    facts: []const Fact = &.{},
};

/// Gathers the facts of one thing. What isn't known is left out.
pub const Facts = struct {
    r: Readings,
    list: std.ArrayList(Fact) = .empty,

    pub fn add(f: *Facts, what: []const u8, is: ?[]const u8) void {
        f.put(.{ .what = what, .is = is orelse return });
    }
    pub fn brief(f: *Facts, what: []const u8, is: ?[]const u8) void {
        f.put(.{ .what = what, .is = is orelse return, .brief = true });
    }
    pub fn private(f: *Facts, what: []const u8, is: ?[]const u8) void {
        f.put(.{ .what = what, .is = is orelse return, .private = true });
    }
    fn put(f: *Facts, x: Fact) void {
        const t = std.mem.trim(u8, x.is, " \n\t");
        if (!said(t)) return;
        var y = x;
        y.is = t;
        f.list.append(f.r.a, y) catch {};
    }
};
/// Makers leave such words in where a name should be.
pub fn said(t: []const u8) bool {
    if (t.len == 0) return false;
    for ([_][]const u8{ "Not Specified", "Not Available", "Unknown", "None", "Default string", "To be filled by O.E.M.", "To Be Filled By O.E.M.", "System Product Name", "System manufacturer", "Undefined", "N/A", "0123456789", "0x0000" }) |x| if (std.ascii.eqlIgnoreCase(t, x)) return false;
    return std.mem.findNone(u8, t, "0 .-x") != null;
}

/// As it stands on the box of a disk: "1 TB", "240 GB", "1.9 TB".
pub fn disk(r: Readings, bytes: u64) []const u8 {
    var v: f64 = @floatFromInt(bytes);
    for ([_][]const u8{ "bytes", "kB", "MB", "GB", "TB", "PB" }, 0..) |unit, i| {
        if (v < 999.5 or i == 5) return if (v < 9.95 and i > 1 and @abs(v - @round(v)) > 0.05) r.say("{d:.1} {s}", .{ v, unit }) else r.say("{d:.0} {s}", .{ v, unit });
        v /= 1000;
    }
    unreachable;
}
/// Memory is counted in powers of two: 8589934592 bytes are "8 GB".
pub fn memory(r: Readings, bytes: u64) []const u8 {
    var v: f64 = @floatFromInt(bytes);
    for ([_][]const u8{ "bytes", "KB", "MB", "GB", "TB" }, 0..) |unit, i| {
        if (v < 1023.5 or i == 4) return if (v < 9.95 and i > 1 and @abs(v - @round(v)) > 0.05) r.say("{d:.1} {s}", .{ v, unit }) else r.say("{d:.0} {s}", .{ v, unit });
        v /= 1024;
    }
    unreachable;
}
/// "a, b and c"
pub fn join(r: Readings, words: []const []const u8) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (words, 0..) |w, i| {
        if (i > 0) out.appendSlice(r.a, if (i + 1 == words.len) " and " else ", ") catch return "";
        out.appendSlice(r.a, w) catch return "";
    }
    return out.items;
}

test "sizes as on the box" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const r: Readings = .{ .a = arena.allocator() };
    const eq = std.testing.expectEqualStrings;
    try eq("1 TB", disk(r, 1_000_204_886_016));
    try eq("240 GB", disk(r, 240_057_409_536));
    try eq("1.9 TB", disk(r, 1_920_383_410_176));
    try eq("32 GB", disk(r, 31_999_999_999));
    try eq("512 bytes", disk(r, 512));
    try eq("8 GB", memory(r, 8 << 30));
    try eq("1.5 GB", memory(r, 1536 << 20));
    try eq("18 MB", memory(r, 18 << 20));
    try eq("a, b and c", join(r, &.{ "a", "b", "c" }));
    try eq("a", join(r, &.{"a"}));
}
test "a maker's empty words aren't facts" {
    for ([_][]const u8{ "", "Default string", "to be filled by o.e.m.", "0000000", "0x0000" }) |x| try std.testing.expect(!said(x));
    for ([_][]const u8{ "AMD", "0781:5581", "10" }) |x| try std.testing.expect(said(x));
}
