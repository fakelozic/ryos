//! Whether what somebody asked for did start. A program that is missing, or that ends badly before any window of it was
//! there, is told once: "Couldn't open Files", and why. One that ends later isn't our business.

const std = @import("std");
const zui = @import("zui");
const app_mod = @import("app.zig");
const App = app_mod.App;
const Name = app_mod.Name;
const spawn = zui.os.spawn;

/// So long after its start a bad end means that it never opened.
const young = 5 * std.time.ns_per_s;
/// How often it is looked at in that time.
const often = 500 * std.time.ns_per_ms;

pub const One = struct {
    pid: spawn.pid_t,
    id: Name,
    /// What somebody wanted to open, for the words. Empty: nobody waits for it.
    name: Name = .{},
    at: u64 = 0,
    kind: Kind = .app,
};
pub const Kind = enum { app, file };

pub const Starts = struct {
    all: std.ArrayList(One) = .empty,

    pub fn deinit(s: *Starts, gpa: std.mem.Allocator) void {
        s.all.deinit(gpa);
    }

    /// Lets go of those that ended.
    pub fn step(s: *Starts, app: *App) void {
        var i = s.all.items.len;
        while (i > 0) {
            i -= 1;
            const o = &s.all.items[i];
            // It has a window, or it runs for a while: it opened, however it ends.
            if (o.name.len > 0 and (app.time > o.at + young or app.windowOf(o.id.slice()) != null)) o.name = .{};
            const end: ?spawn.Exit = if (spawn.tryWait(o.pid)) |exit| exit orelse continue else |_| null;
            const was = s.all.swapRemove(i);
            if (was.name.len > 0) if (end) |e| if (!e.success()) failed(app, was.name.slice(), why(was.kind, e));
        }
    }
    /// When to look again.
    pub fn next(s: *const Starts, now: u64) ?u64 {
        for (s.all.items) |*o| if (o.name.len > 0) return now + often;
        return null;
    }
};

pub fn failed(app: *App, name: []const u8, words: []const u8) void {
    var b: [240]u8 = undefined;
    app.tell(.info, std.fmt.bufPrint(&b, "Couldn’t open {s}", .{name}) catch "Couldn’t open it", words);
}
pub const missing = "The program for it isn’t installed.";

fn why(kind: Kind, e: spawn.Exit) []const u8 {
    if (e == .code) switch (e.code) {
        126, 127 => return missing,
        // What xdg-open means by it.
        2 => if (kind == .file) return "It isn’t there any more.",
        3, 4 => if (kind == .file) return "No app could open it.",
        else => {},
    };
    return if (kind == .file) "The app for it ended at once." else "It ended right after it was started.";
}

test "why something didn't open" {
    const t = std.testing;
    try t.expectEqualStrings(missing, why(.app, .{ .code = 127 }));
    try t.expectEqualStrings("It isn’t there any more.", why(.file, .{ .code = 2 }));
    try t.expectEqualStrings("It ended right after it was started.", why(.app, .{ .code = 2 }));
    try t.expectEqualStrings("It ended right after it was started.", why(.app, .{ .signal = 11 }));
}
