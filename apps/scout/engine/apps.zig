//! The programs on this PC, from their `.desktop` files.

const std = @import("std");
const os = @import("os");
const match = @import("match.zig");
const pool = @import("pool.zig");
const search = @import("search.zig");
const sys = os.sys;
const linux = std.os.linux;
const eql = std.mem.eql;

/// Apps go before files that fit as well.
pub const extra = 250;

pub const App = struct {
    path: []const u8,
    name: []const u8 = "",
    generic: []const u8 = "",
    words: []const u8 = "",
    icon: []const u8 = "",
    /// The program it starts, without its folder.
    program: []const u8 = "",

    /// The app a file describes; null when it says that it is to stay hidden. It points into `text`.
    pub fn parse(path: []const u8, text: []const u8, desktop: []const u8) ?App {
        var a: App = .{ .path = path };
        var in, var runs, var is_app = .{ false, false, false };
        var lines = std.mem.tokenizeScalar(u8, text, '\n');
        while (lines.next()) |line| {
            if (line[0] == '#') continue;
            if (line[0] == '[') {
                if (in) break;
                in = std.mem.startsWith(u8, line, "[Desktop Entry]");
                continue;
            }
            if (!in) continue;
            const k, const v = std.mem.cutScalar(u8, line, '=') orelse continue;
            const Key = enum { Name, GenericName, Keywords, Icon, Exec, Type, NoDisplay, Hidden, OnlyShowIn, NotShowIn };
            const value = trimmed(v);
            switch (std.meta.stringToEnum(Key, trimmed(k)) orelse continue) {
                .Name => a.name = value,
                .GenericName => a.generic = value,
                .Keywords => a.words = value,
                .Icon => a.icon = value,
                .Exec => {
                    runs = value.len > 0;
                    a.program = programOf(value);
                },
                .Type => is_app = eql(u8, value, "Application"),
                .NoDisplay, .Hidden => if (eql(u8, value, "true")) return null,
                .OnlyShowIn => if (!lists(value, desktop)) return null,
                .NotShowIn => if (lists(value, desktop)) return null,
            }
        }
        return if (is_app and runs and a.name.len > 0) a else null;
    }

    /// How well an app fits, 0 when it doesn't. Each word may be in another of its texts, and counts
    /// most in its name. `slips`: a word may also be written a little wrong.
    pub fn score(a: *const App, w: *const match.Words, slips: bool) i32 {
        var sum: i32 = 0;
        for (w.slice()) |word| {
            var got = match.place(a.name, word);
            // One letter in the middle of a name says nothing.
            if (got < match.inside) got = 0;
            if (got < match.front) {
                if (match.initials(a.name, word)) got = @max(got, 65);
                if (match.place(a.generic, word) >= match.word_front) got = @max(got, 45);
                const third = match.place(a.words, word);
                if (third >= match.word_front) got = @max(got, @as(i32, if (third >= match.full_word) 42 else 30));
                if (match.place(a.program, word) >= match.front) got = @max(got, 50);
            }
            if (got == 0 and slips and match.slip(a.name, word)) got = 40;
            if (got == 0) return 0;
            sum += got;
        }
        return search.worth(sum, w.count) + extra - @as(i32, @intCast(@min(a.name.len, 60) / 2));
    }
};

fn trimmed(s: []const u8) []const u8 {
    var a: usize = 0;
    var z = s.len;
    while (a < z and s[a] <= ' ') a += 1;
    while (z > a and s[z - 1] <= ' ') z -= 1;
    return s[a..z];
}

/// Whether a ";" list holds one of the desktops in `mine` (a ":" list).
fn lists(list: []const u8, mine: []const u8) bool {
    var each = std.mem.tokenizeScalar(u8, mine, ':');
    while (each.next()) |m| {
        var there = std.mem.tokenizeScalar(u8, list, ';');
        while (there.next()) |t| if (eql(u8, t, m)) return true;
    }
    return false;
}

/// The name of the program in an `Exec` line: "/usr/bin/foo-bar %U" is "foo-bar". One run by
/// something else (env, flatpak) has none that would help.
fn programOf(line: []const u8) []const u8 {
    const word = std.fs.path.basename(std.mem.sliceTo(line, ' '));
    for ([_][]const u8{ "env", "flatpak", "sh", "bash", "python3" }) |x| if (eql(u8, word, x)) return "";
    return word;
}

/// Finds the files.
const Finder = struct {
    a: std.mem.Allocator,
    seen: std.StringHashMapUnmanaged(void) = .empty,
    files: std.ArrayList([:0]const u8) = .empty,

    fn folder(r: *Finder, dir: []const u8, prefix: []const u8, deep: usize) !void {
        const p = sys.Path.from(dir) catch return;
        const fd = sys.open(p.z(), .{ .ACCMODE = .RDONLY, .DIRECTORY = true }, 0) catch return;
        defer sys.close(fd);
        const buf = try r.a.alignedAlloc(u8, .of(linux.dirent64), 16 << 10);
        while (true) {
            const n = sys.check(linux.getdents64(fd, buf.ptr, @intCast(buf.len))) catch return;
            if (n == 0) return;
            var at: usize = 0;
            while (at < n) {
                const e: *const linux.dirent64 = @ptrCast(@alignCast(buf[at..]));
                at += e.reclen;
                const name = std.mem.span(@as([*:0]const u8, @ptrCast(&e.name)));
                if (eql(u8, name, ".") or eql(u8, name, "..")) continue;
                const full = try r.a.printSentinel("{s}/{s}", .{ dir, name }, 0);
                const id = try r.a.print("{s}{s}", .{ prefix, name });
                if (!std.mem.endsWith(u8, name, ".desktop")) {
                    if (deep < 3 and sys.entryKind(fd, @ptrCast(&e.name), e.type) == .directory) try r.folder(full, try r.a.print("{s}-", .{id}), deep + 1);
                    continue;
                }
                // The first one found counts, even when all it says is that the app is hidden.
                if ((try r.seen.getOrPut(r.a, id)).found_existing) continue;
                try r.files.append(r.a, full);
            }
        }
    }
};

/// Reads them, several at a time: that is most of what a start takes.
const Reader = struct {
    gpa: std.mem.Allocator,
    a: std.mem.Allocator,
    desktop: []const u8,
    files: []const [:0]const u8,
    apps: []?App,
    lock: os.Mutex = .{},

    const many = 8;

    fn some(r: *Reader, part: usize) void {
        var text: std.ArrayList(u8) = .empty;
        defer text.deinit(r.gpa);
        for (part * many..@min(r.files.len, (part + 1) * many)) |i| r.apps[i] = r.one(r.files[i], &text) catch null;
    }
    fn one(r: *Reader, file: [:0]const u8, text: *std.ArrayList(u8)) !?App {
        const fd = try sys.open(file, .{ .ACCMODE = .RDONLY, .NONBLOCK = true }, 0);
        defer sys.close(fd);
        text.clearRetainingCapacity();
        while (true) {
            try text.ensureUnusedCapacity(r.gpa, 32 << 10);
            const room = text.unusedCapacitySlice();
            const n = try sys.read(fd, room);
            text.items.len += n;
            // Less than there was room for: that was all of it.
            if (n < room.len) break;
            if (text.items.len > 1 << 20) return null;
        }
        var app = App.parse(file, text.items, r.desktop) orelse return null;
        r.lock.lock();
        defer r.lock.unlock();
        inline for (.{ "name", "generic", "words", "icon", "program" }) |k| @field(app, k) = try r.a.dupe(u8, @field(app, k));
        return app;
    }
};

pub fn read(gpa: std.mem.Allocator, a: std.mem.Allocator, env: sys.Environ) ![]const App {
    var r: Finder = .{ .a = a };
    const own = env.get("XDG_DATA_HOME") orelse try a.print("{s}/.local/share", .{env.get("HOME") orelse ""});
    try r.folder(try a.print("{s}/applications", .{own}), "", 0);
    var others = std.mem.tokenizeScalar(u8, env.get("XDG_DATA_DIRS") orelse "/usr/local/share:/usr/share", ':');
    while (others.next()) |dir| try r.folder(try a.print("{s}/applications", .{std.mem.trimEnd(u8, dir, "/")}), "", 0);
    const all = try a.alloc(?App, r.files.items.len);
    var reader: Reader = .{ .gpa = gpa, .a = a, .desktop = env.get("XDG_CURRENT_DESKTOP") orelse "", .files = r.files.items, .apps = all };
    pool.each((all.len + Reader.many - 1) / Reader.many, &reader, Reader.some);
    var out: std.ArrayList(App) = try .initCapacity(a, all.len);
    for (all) |x| if (x) |app| out.appendAssumeCapacity(app);
    return out.items;
}
