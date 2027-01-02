//! What broke in the last month, as `ryo-faults` tells it (ryo-cage/parts/faults in Ryokenstein; words.zig is the same file
//! there), and what it means in words that help somebody who doesn't write programs. Nothing of it is kept or sent.

const std = @import("std");
const shared = @import("frame").shared;
pub const words = @import("words.zig");
const line = shared.line_words;
const Allocator = std.mem.Allocator;
pub const Fault = words.Fault;
const eql = std.mem.eql;

/// A month has fewer. Beyond it they are only counted.
const most = 400;

pub const Broken = struct {
    arena: std.heap.ArenaAllocator,
    /// The newest first. Null: nothing is known yet, or the log can't be read.
    all: ?[]const Fault = null,
    /// What didn't fit in.
    more: u32 = 0,

    pub fn deinit(b: *Broken) void {
        b.arena.deinit();
    }

    /// Takes the place of what was known. Only the whole of it counts.
    pub fn hear(b: *Broken, said: []const u8) Allocator.Error!void {
        _ = b.arena.reset(.free_all);
        b.all = null;
        b.more = 0;
        const a = b.arena.allocator();
        var all: std.ArrayList(Fault) = .empty;
        // Reading a line writes over it.
        var lines = std.mem.splitScalar(u8, try a.dupe(u8, said), '\n');
        const whole = while (lines.next()) |l| {
            switch (line.read(words.Said, @constCast(l)) catch continue) {
                .from => {},
                .fault => |f| if (all.items.len < most) try all.append(a, f) else {
                    b.more +|= 1;
                },
                .more => |m| b.more +|= m.count,
                .done => break true,
            }
        } else false;
        if (!whole) return;
        std.mem.sort(Fault, all.items, {}, struct {
            fn before(_: void, x: Fault, y: Fault) bool {
                return x.last > y.last;
            }
        }.before);
        b.all = all.items;
    }
};

/// How often it was in each week, the last one first.
pub fn weeksOf(f: *const Fault) [words.weeks]u32 {
    var n: [words.weeks]u32 = @splat(0);
    var it = std.mem.splitScalar(u8, f.by_week, ',');
    for (&n) |*x| x.* = std.fmt.parseInt(u32, it.next() orelse break, 10) catch 0;
    return n;
}

/// Why it ended, in plain words. What Linux calls it comes first in `Fault.text`.
pub fn reason(f: *const Fault) []const u8 {
    if (f.kind == .said) return "Something went wrong, and it went on";
    const own = ownWords(f);
    for ([_][2][]const u8{
        .{ "index out of bounds", "It looked for something that isn’t there" },
        .{ "attempt to use null value", "It looked for something that isn’t there" },
        .{ "reached unreachable code", "Something happened that it wasn’t made for" },
        .{ "integer overflow", "A number became too large for it" },
        .{ "integer part of floating point", "A number became too large for it" },
        .{ "cast truncated bits", "A number became too large for it" },
        .{ "negative value to unsigned", "A number became too small for it" },
        .{ "division by zero", "It divided by nothing" },
        .{ "OutOfMemory", "There was no memory left for it" },
        .{ "incorrect alignment", "It read its memory wrongly" },
    }) |k| if (std.mem.find(u8, own, k[0]) != null) return k[1];
    const signal = f.text[0 .. std.mem.findScalar(u8, f.text, ':') orelse f.text.len];
    for ([_][2][]const u8{
        .{ "SIGSEGV", "It read memory that isn’t its own" },
        .{ "SIGBUS", "A file it was reading went away" },
        .{ "SIGABRT", "It noticed a mistake of its own, and stopped" },
        .{ "SIGILL", "It did something this processor can’t do" },
        .{ "SIGTRAP", "It noticed a mistake of its own, and stopped" },
        .{ "SIGFPE", "It divided by nothing" },
        .{ "SIGSYS", "It did something it isn’t allowed to" },
        .{ "SIGXCPU", "It took too much of the processor" },
    }) |k| if (std.mem.startsWith(u8, signal, k[0])) return k[1];
    return "Linux doesn’t say";
}
/// What it said itself: what comes after the signal.
pub fn ownWords(f: *const Fault) []const u8 {
    if (f.kind == .said) return f.text;
    const at = std.mem.findScalar(u8, f.text, ':') orelse return "";
    return std.mem.trim(u8, f.text[at + 1 ..], " ");
}
/// The names of the functions, without where in them: "Lines.at, view.draw".
pub fn places(f: *const Fault, buf: []u8) []const u8 {
    var w: std.Io.Writer = .fixed(buf);
    var it = std.mem.tokenizeSequence(u8, f.where, ", ");
    var n: usize = 0;
    while (it.next()) |p| {
        if (n == 3) break;
        const name = p[0 .. std.mem.findScalar(u8, p, '+') orelse p.len];
        if (name.len == 0 or std.mem.endsWith(u8, w.buffered(), name)) continue;
        w.print("{s}{s}", .{ if (n == 0) "" else ", ", name }) catch break;
        n += 1;
    }
    return w.buffered();
}

/// What a part of the desktop is called by people. Apps have a name of their own in their `.desktop` file.
pub fn partName(program: []const u8) ?[]const u8 {
    for ([_][2][]const u8{
        .{ "ryo-cage", "Windows" },
        .{ "ryo-panel", "Panel and dock" },
        .{ "ryo-lock", "Lock screen" },
        .{ "ryo-board", "Desktop background" },
        .{ "ryo-sound", "Sound" },
        .{ "ryo-chime", "Alert sounds" },
        .{ "ryo-music", "Music controls" },
        .{ "ryo-lamp", "Brightness" },
        .{ "ryo-tray", "Apps in the background" },
        .{ "ryo-notify", "Notifications" },
        .{ "ryo-clipboard", "Clipboard" },
        .{ "ryo-uses", "Camera and microphone" },
        .{ "ryo-start", "Starting the desktop" },
        .{ "ryo-cast", "Screen sharing" },
        .{ "ryo-turn", "Changing wallpaper" },
        .{ "ryo-password", "Passwords" },
        .{ "ryo-passwd", "Changing a password" },
        .{ "ryo-greet", "Login screen" },
        .{ "ryo-site", "Websites as apps" },
        .{ "ryo-card", "Sound cards" },
        .{ "ryo-back", "Snapshots" },
        .{ "scout-engine", "Finding files" },
    }) |k| if (eql(u8, k[0], program)) return k[1];
    return null;
}

const t = std.testing;
const sample =
    \\from at=1
    \\fault program=buzz kind=crash ours=yes count=3 first=5 last=9 by_week="2,1,0,0" since=0.1.457 release=0.1.460 text="SIGABRT: index out of bounds: index 4, len 4" where="Lines.at+0x1, Lines.at+0x9, view.draw+0x2"
    \\fault program=firefox kind=crash ours=no count=8 first=5 last=19 by_week=8,0,0,0 since="" release="" text=SIGSEGV where=""
    \\word nobody knows
    \\more count=2
    \\
;

test "what ryo-faults says, the newest first, and all of it or nothing" {
    var b: Broken = .{ .arena = .init(t.allocator) };
    defer b.deinit();
    try b.hear(sample);
    try t.expect(b.all == null);
    try b.hear(sample ++ "done\n");
    try t.expectEqual(2, b.all.?.len);
    try t.expectEqualStrings("firefox", b.all.?[0].program);
    try t.expectEqual(2, b.more);
    try t.expectEqual([4]u32{ 2, 1, 0, 0 }, weeksOf(&b.all.?[1]));
}

test "why it ended is said in words that don't need a programmer" {
    var b: Broken = .{ .arena = .init(t.allocator) };
    defer b.deinit();
    try b.hear(sample ++ "done\n");
    const f = &b.all.?[1];
    try t.expectEqualStrings("It looked for something that isn’t there", reason(f));
    try t.expectEqualStrings("index out of bounds: index 4, len 4", ownWords(f));
    var buf: [200]u8 = undefined;
    try t.expectEqualStrings("Lines.at, view.draw", places(f, &buf));
    try t.expectEqualStrings("It read memory that isn’t its own", reason(&b.all.?[0]));
    try t.expectEqualStrings("", ownWords(&b.all.?[0]));
}

test "nonsense in place of the list" {
    var b: Broken = .{ .arena = .init(t.allocator) };
    defer b.deinit();
    try b.hear("fault program=x by_week=\"a,,9999999999999,1,2,3\" count=-4\ndone\n\x00\xff\n");
    for (b.all orelse &.{}) |*f| _ = weeksOf(f);
    try b.hear("fault program=x kind=crash ours=yes count=1 first=1 last=1 by_week=\"a,,99999999999,1,2\"\ndone\n");
    try t.expectEqual([4]u32{ 0, 0, 0, 1 }, weeksOf(&b.all.?[0]));
}
