//! What `buzz` was asked for with words after it, in a terminal or by another program: folders are
//! shown, files are opened with their usual program, and neither keeps the terminal waiting.
//!
//!     buzz                 the home folder
//!     buzz FOLDER...       a window for each; an archive is one too
//!     buzz FILE...         opens them, as Enter in Buzz does; without a window
//!     buzz --pick PATH     shows it in the folder it is in
//!
//! A program is never run from here: a slip of the keyboard shouldn't start something. It is shown
//! in its folder instead.

const std = @import("std");
const zui = @import("zui");
const apps = @import("apps.zig");
const archive = @import("archive.zig");
const facts = @import("facts.zig");
const fs = @import("shared").fs;
const list = @import("list.zig");
const Types = @import("types.zig").Types;

const linux = std.os.linux;
const sys = zui.os.sys;

/// The most things opened at once.
pub const most = 20;

/// Where a window begins: a folder, and what is picked in it.
pub const Place = struct { path: []const u8, pick: ?[]const u8 = null };

pub const Plan = struct {
    /// A window for each; this process has the first.
    windows: []const Place = &.{},
    /// Opened with their programs.
    files: []const File = &.{},
    /// Nothing is there. As it was typed.
    missing: []const [:0]const u8 = &.{},

    pub const File = struct { path: [:0]const u8, kind: []const u8 };
};

/// Sorts what was asked for. `here` is the current folder. `types` is asked for once a file turns up.
pub fn plan(a: std.mem.Allocator, asked: []const [:0]const u8, here: []const u8, types: anytype) !Plan {
    var windows: std.ArrayList(Place) = .empty;
    var files: std.ArrayList(Plan.File) = .empty;
    var missing: std.ArrayList([:0]const u8) = .empty;
    for (asked) |arg| {
        const given: []const u8 = try apps.fromUri(a, arg) orelse arg;
        if (virtual(given)) |path| {
            try windows.append(a, .{ .path = path });
            continue;
        }
        const path = try a.dupeSentinel(u8, try std.fs.path.resolvePosix(a, &.{ here, given }), 0);
        const info = fs.infoAt(linux.AT.FDCWD, path, 0) catch {
            try missing.append(a, arg);
            continue;
        };
        if (info.isDir()) {
            try windows.append(a, .{ .path = path });
            continue;
        }
        const kind = types.get().of(fs.baseName(path)) orelse facts.sniffed(path);
        if (archive.sortOf(kind) != .no) {
            try windows.append(a, .{ .path = path });
        } else if (info.mode & 0o111 != 0 and apps.runs(kind)) {
            try windows.append(a, pickedIn(path));
        } else try files.append(a, .{ .path = path, .kind = kind });
    }
    return .{ .windows = windows.items, .files = files.items, .missing = missing.items };
}

/// The folder `path` is in, with it picked.
pub fn pickedIn(path: []const u8) Place {
    return .{ .path = fs.parentPath(path) orelse "/", .pick = fs.baseName(path) };
}

/// The lists that aren't folders, by their address.
pub fn virtual(path: []const u8) ?[]const u8 {
    if (std.mem.startsWith(u8, path, "trash:")) return list.trash_path;
    for ([_][]const u8{ list.recent_path, list.starred_path }) |v| if (std.mem.eql(u8, path, v)) return v;
    return null;
}

/// Opens `files`, those of one kind together, and returns the ones nothing opened, with why.
pub fn open(gpa: std.mem.Allocator, a: std.mem.Allocator, env: sys.Environ, known: *const apps.Apps, types: *const Types, files: []const Plan.File, here: [:0]const u8) ![]const Failed {
    var failed: std.ArrayList(Failed) = .empty;
    next: for (files, 0..) |f, i| {
        // With the first of its kind.
        for (files[0..i]) |g| if (std.mem.eql(u8, g.kind, f.kind)) continue :next;
        var same: std.ArrayList([:0]const u8) = .empty;
        for (files[i..]) |g| if (std.mem.eql(u8, g.kind, f.kind)) try same.append(a, g.path);
        // Set to be opened with Buzz itself: that would come back here for ever.
        if (ours(known, types, f.kind)) {
            for (same.items, 0..) |path, k| try failed.append(a, .{ .path = path, .why = if (k == 0) try a.print("Buzz only shows {s}, it can't open it", .{fs.baseName(f.path)}) else "" });
            continue;
        }
        const why = switch (apps.openKind(gpa, a, env, known, types, f.kind, same.items, here)) {
            .opened => continue,
            .silent => |name| try a.print("{s} didn't start", .{name}),
            .nobody => try a.print("No program here opens {s}", .{fs.baseName(f.path)}),
        };
        for (same.items, 0..) |path, k| try failed.append(a, .{ .path = path, .why = if (k == 0) why else "" });
    }
    return failed.items;
}

fn ours(known: *const apps.Apps, types: *const Types, kind: []const u8) bool {
    var found: [1]*const apps.App = undefined;
    const all = known.openers(types, kind, &found);
    if (all.len == 0) return false;
    return isBuzz(all[0]);
}
pub fn isBuzz(app: *const apps.App) bool {
    var words = std.mem.tokenizeAny(u8, app.exec, " \"");
    return std.mem.eql(u8, fs.baseName(words.next() orelse return false), "buzz");
}

pub const Failed = struct { path: [:0]const u8, why: []const u8 };

/// The terminal Buzz was started in, if any.
pub const Terminal = struct {
    /// Where messages go.
    fd: sys.fd_t = -1,

    pub fn find() Terminal {
        for ([_]sys.fd_t{ 2, 1, 0 }) |fd| if (sys.isTerminal(fd)) {
            // One of our own, that programs we start don't get.
            const own = sys.check(linux.fcntl(fd, linux.F.DUPFD_CLOEXEC, 3)) catch return .{};
            return .{ .fd = @intCast(own) };
        };
        return .{};
    }

    pub fn here(t: Terminal) bool {
        return t.fd >= 0;
    }

    pub fn say(t: Terminal, comptime fmt: []const u8, args: anytype) void {
        var buf: [5000]u8 = undefined;
        const text = std.fmt.bufPrint(&buf, "buzz: " ++ fmt ++ "\n", args) catch return;
        if (t.here()) sys.writeAll(t.fd, text) catch {};
    }

    /// Lets go of the terminal's streams, so what we or a program we start says later doesn't land
    /// in what is typed there.
    pub fn quiet(t: Terminal) void {
        if (!t.here()) return;
        const null_fd = sys.open("/dev/null", .{ .ACCMODE = .RDWR }, 0) catch return;
        defer sys.close(null_fd);
        for ([_]sys.fd_t{ 0, 1, 2 }) |fd| if (sys.isTerminal(fd)) {
            _ = linux.dup3(null_fd, fd, 0);
        };
    }

    /// Carries on in a process of its own, and the one the terminal waits for ends with `code`. Only
    /// while there is one thread. In the new process there is no terminal.
    pub fn leave(t: *Terminal, code: u8) void {
        if (!t.here()) return;
        t.quiet();
        var ready: [2]sys.fd_t = undefined;
        _ = sys.check(linux.pipe2(&ready, .{ .CLOEXEC = true })) catch return;
        const pid = std.c.fork();
        if (pid != 0) {
            sys.close(ready[1]);
            defer sys.close(ready[0]);
            // When it can't, the terminal waits, as it used to.
            if (pid < 0) return;
            // Until the new one is out of the terminal's reach: if this is all the terminal runs, it
            // closes with us, and what is still in it ends too.
            var none: [1]u8 = undefined;
            while (linux.errno(linux.read(ready[0], &none, 1)) == .INTR) {}
            std.c._exit(code);
        }
        _ = linux.setsid();
        for (ready) |fd| sys.close(fd);
        sys.close(t.fd);
        t.fd = -1;
    }
};

const testing = std.testing;
const Fixture = @import("shared").icon_theme.Fixture;

/// Types that count how often they were wanted.
const Counted = struct {
    types: Types,
    asked: usize = 0,

    fn get(c: *Counted) *const Types {
        c.asked += 1;
        return &c.types;
    }
};

test "folders are shown, files opened, programs only shown, and what isn't there is said" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: Fixture = try .create("arguments");
    defer f.destroy();
    try f.file("a folder/in.txt", "hello");
    try f.file("notes.txt", "hello");
    try f.file("run.sh", "#!/bin/sh\n");
    try f.file("tool", "\x7fELF\x02\x01\x01" ++ @as([57]u8, @splat(0)));
    const root = f.root.slice();
    for ([_][]const u8{ "tool", "run.sh" }) |n| _ = try sys.check(linux.chmod((try sys.Path.join(&.{ root, n })).z(), 0o755));
    var types: Counted = .{ .types = .load(testing.allocator, &.{"/usr/share"}) };
    defer types.types.deinit();
    if (types.types.endings.count() == 0) return error.SkipZigTest;

    var p = try plan(a, &.{ "a folder", ".", "a folder/..", "trash:///" }, root, &types);
    try testing.expectEqual(4, p.windows.len);
    try testing.expectEqualStrings(try a.print("{s}/a folder", .{root}), p.windows[0].path);
    try testing.expectEqualStrings(root, p.windows[1].path);
    try testing.expectEqualStrings(root, p.windows[2].path);
    try testing.expectEqualStrings(list.trash_path, p.windows[3].path);
    // Reading the types costs time, and folders don't need them.
    try testing.expectEqual(0, types.asked);

    const address = try apps.uri(a, try a.print("{s}/a folder/in.txt", .{root}));
    p = try plan(a, &.{ "notes.txt", address, "run.sh", "tool", "wrong name", "file://elsewhere/x" }, root, &types);
    try testing.expectEqual(3, p.files.len);
    try testing.expectEqualStrings("text/plain", p.files[1].kind);
    try testing.expect(std.mem.endsWith(u8, p.files[1].path, "/a folder/in.txt"));
    try testing.expect(std.mem.endsWith(u8, p.files[2].path, "/run.sh"));
    try testing.expectEqual(1, p.windows.len);
    try testing.expectEqualStrings(root, p.windows[0].path);
    try testing.expectEqualStrings("tool", p.windows[0].pick.?);
    try testing.expectEqual(2, p.missing.len);
    try testing.expectEqualStrings("wrong name", p.missing[0]);
    try testing.expectEqualStrings("/", pickedIn("/etc").path);
}

test "a file that is set to be opened with Buzz isn't handed to Buzz again" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var f: Fixture = try .create("arguments-own");
    defer f.destroy();
    try f.file("applications/files.desktop", "[Desktop Entry]\nType=Application\nName=Files\nExec=\"/opt/x/buzz\" %u\nMimeType=text/plain;\n");
    const root = f.root.slice();
    var known: apps.Apps = .load(testing.allocator, &.{root}, &.{}, "");
    defer known.deinit();
    var types: Types = .load(testing.allocator, &.{root});
    defer types.deinit();
    const failed = try open(testing.allocator, arena.allocator(), undefined, &known, &types, &.{ .{ .path = "/a.txt", .kind = "text/plain" }, .{ .path = "/b.txt", .kind = "text/plain" } }, "/");
    try testing.expectEqual(2, failed.len);
    try testing.expectEqualStrings("Buzz only shows a.txt, it can't open it", failed[0].why);
    try testing.expectEqualStrings("", failed[1].why);
}
