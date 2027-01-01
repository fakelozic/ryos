//! What apps have inside that can be asked for from here, such as the switches in Settings. An app says so in a file, and
//! isn't started for it: `scout/things/NAME.things` in the folders for data, for the app in `NAME.desktop`. One line for
//! each thing, in four parts with a tab between them:
//!
//!   what the app is started with    its name    where in the app it is    other words people may know it by
//!
//! Nothing of an app that is hidden on this desktop is found either.

const std = @import("std");
const os = @import("os");
const match = @import("match.zig");
const search = @import("search.zig");
const App = @import("apps.zig").App;
const sys = os.sys;
const linux = std.os.linux;
const eql = std.mem.eql;

/// Behind an app that fits as well, before a file.
const extra = 150;
/// No more than these of all that fit.
pub const most = 4;
const ending = ".things";
/// Between the app's file and what it is started with.
pub const between = '#';

pub const Thing = struct {
    /// The app's file, `between`, and what it is started with.
    path: []const u8,
    app: *const App,
    name: []const u8,
    place: []const u8,
    words: []const u8,

    /// As with an app. The app's own name counts too, but never alone: "settings mouse" is one thing, "settings" is the app.
    pub fn score(t: *const Thing, w: *const match.Words, slips: bool) i32 {
        var sum: i32 = 0;
        var own = false;
        for (w.slice()) |word| {
            var got = match.place(t.name, word);
            if (got < match.inside) got = 0;
            if (got < match.front) {
                if (match.place(t.place, word) >= match.word_front) got = @max(got, 45);
                const more = match.place(t.words, word);
                if (more >= match.word_front) got = @max(got, @as(i32, if (more >= match.full_word) 42 else 30));
            }
            if (got == 0 and slips and (match.slip(t.name, word) or match.slip(t.words, word))) got = 40;
            if (got > 0) own = true else if (match.place(t.app.name, word) >= match.front) got = 30 else return 0;
            sum += got;
        }
        if (!own) return 0;
        return search.worth(sum, w.count) + extra - @as(i32, @intCast(@min(t.name.len, 60) / 2));
    }
};

/// The things in one file's words, which stay where they are.
pub fn parse(a: std.mem.Allocator, out: *std.ArrayList(Thing), app: *const App, text: []const u8) !void {
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    while (lines.next()) |line| {
        var parts = std.mem.splitScalar(u8, line, '\t');
        const with = parts.first();
        const name = parts.next() orelse continue;
        const place = parts.next() orelse continue;
        if (with.len == 0 or name.len == 0 or std.mem.findScalar(u8, with, 0) != null) continue;
        try out.append(a, .{ .path = try a.print("{s}{c}{s}", .{ app.path, between, with }), .app = app, .name = name, .place = place, .words = parts.next() orelse "" });
    }
}

pub fn read(a: std.mem.Allocator, env: sys.Environ, apps: []const App) ![]const Thing {
    var out: std.ArrayList(Thing) = .empty;
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    try folder(a, &out, &seen, env.get("XDG_DATA_HOME") orelse try a.print("{s}/.local/share", .{env.get("HOME") orelse ""}), apps);
    var others = std.mem.tokenizeScalar(u8, env.get("XDG_DATA_DIRS") orelse "/usr/local/share:/usr/share", ':');
    while (others.next()) |dir| try folder(a, &out, &seen, std.mem.trimEnd(u8, dir, "/"), apps);
    return out.items;
}

fn folder(a: std.mem.Allocator, out: *std.ArrayList(Thing), seen: *std.StringHashMapUnmanaged(void), data: []const u8, apps: []const App) !void {
    const dir = sys.Path.join(&.{ data, "scout/things" }) catch return;
    const fd = sys.open(dir.z(), .{ .ACCMODE = .RDONLY, .DIRECTORY = true }, 0) catch return;
    defer sys.close(fd);
    var buf: [4096]u8 align(@alignOf(linux.dirent64)) = undefined;
    while (true) {
        const n = sys.check(linux.getdents64(fd, &buf, buf.len)) catch return;
        if (n == 0) return;
        var at: usize = 0;
        while (at < n) {
            const e: *const linux.dirent64 = @ptrCast(@alignCast(buf[at..]));
            at += e.reclen;
            const name = std.mem.span(@as([*:0]const u8, @ptrCast(&e.name)));
            const id = if (std.mem.endsWith(u8, name, ending)) name[0 .. name.len - ending.len] else continue;
            const app = for (apps) |*x| {
                if (std.mem.cutSuffix(u8, std.fs.path.basename(x.path), ".desktop")) |own| if (eql(u8, own, id)) break x;
            } else continue;
            // As with the apps: the first one found counts.
            if ((try seen.getOrPut(a, app.path)).found_existing) continue;
            const file = sys.Path.join(&.{ dir.slice(), name }) catch continue;
            try parse(a, out, app, os.private_file.readAlloc(a, file.z(), 1 << 20, null) catch continue);
        }
    }
}
