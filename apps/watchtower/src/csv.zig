//! "Export activity as CSV": every process that runs now, or ran at the pinned second, a line each,
//! for a spreadsheet. Of a second that was only recorded: every app. Everything stands in quotes. A
//! name that a spreadsheet would take for a sum to work out gets a ' before it.

const std = @import("std");
const zui = @import("zui");
const app_mod = @import("app.zig");
const columns = @import("columns.zig");
const model_mod = @import("model.zig");
const words = @import("words.zig");
const facts = @import("facts.zig");
const sys = zui.os.sys;
const App = app_mod.App;
const Column = columns.Column;
const Writer = std.Io.Writer;

/// Whether all is known that is only read when asked for, or it was waited for long enough.
pub fn ready(app: *const App) bool {
    const asked = app.export_asked orelse return false;
    if (app.model.now == 0) return false;
    if (app.pin != null or app.model.now >= asked + 2) return true;
    for (app.model.procs.items) |p| if (p.alive and p.extra.known) return true;
    return false;
}

fn title(c: Column) []const u8 {
    return switch (c) {
        inline .cpu, .gpu => |x| comptime x.title() ++ " (%)",
        inline .mem, .rss, .swap => |x| comptime x.title() ++ " (GB)",
        inline .disk, .net, .read, .write, .down, .up => |x| comptime x.title() ++ " (MB/s)",
        else => c.title(),
    };
}

/// Only kept of the newest second.
fn onlyNow(c: Column) bool {
    return switch (c) {
        .state, .nice, .rss, .swap, .fds, .wait => true,
        else => false,
    };
}

pub fn write(app: *const App, w: *Writer, a: std.mem.Allocator) (Writer.Error || error{OutOfMemory})!void {
    try quoted(w, "Time", false);
    for (std.enums.values(Column)) |c| {
        try w.writeByte(',');
        try quoted(w, title(c), false);
    }
    try w.writeAll("\r\n");

    var list: std.ArrayList(*model_mod.Item) = .empty;
    defer list.deinit(a);
    for (if (app.recorded()) app.model.apps.items else app.model.procs.items) |p| if (app.there(p) and !p.kind.bare()) try list.append(a, p);
    std.mem.sort(*model_mod.Item, list.items, app.recorded(), struct {
        fn before(recorded: bool, x: *model_mod.Item, y: *model_mod.Item) bool {
            // Their processes aren't told of, so neither is their order.
            if (recorded) return std.ascii.lessThanIgnoreCase(x.name, y.name);
            return if (x.pid != y.pid) x.pid < y.pid else x.id < y.id;
        }
    }.before);
    const eyes = app.eyes();
    var b: [48]u8 = undefined;
    var time: [24]u8 = undefined;
    const at = words.stamp(app.model.wall(app.at()), .full, &time);
    for (list.items) |p| {
        try quoted(w, at, false);
        for (std.enums.values(Column)) |c| {
            try w.writeByte(',');
            if (app.pin != null and onlyNow(c)) {
                try w.writeAll("\"\"");
                continue;
            }
            if (c.isText()) {
                // All of its group, where the list shows the end.
                try quoted(w, if (c == .group and !eyes.recorded) p.group else eyes.text(p, c), true);
                continue;
            }
            const v = eyes.number(p, c);
            try quoted(w, if (std.math.isNan(v)) "" else switch (c) {
                .started => words.stamp(p.started, .full, &b),
                .pid => std.fmt.bufPrint(&b, "{d}", .{p.pid}) catch "",
                .ppid => std.fmt.bufPrint(&b, "{d}", .{p.parent}) catch "",
                .threads, .nice, .fds => std.fmt.bufPrint(&b, "{d:.0}", .{v}) catch "",
                .cpu, .gpu => std.fmt.bufPrint(&b, "{d:.2}", .{v}) catch "",
                else => std.fmt.bufPrint(&b, "{d:.4}", .{v}) catch "",
            }, false);
        }
        try w.writeAll("\r\n");
    }
}

/// `foreign`: words from somebody else, which a spreadsheet mustn't work out.
fn quoted(w: *Writer, s: []const u8, foreign: bool) Writer.Error!void {
    try w.writeByte('"');
    if (foreign and s.len > 0 and std.mem.findScalar(u8, "=+-@\t\r", s[0]) != null) try w.writeByte('\'');
    var i: usize = 0;
    while (i < s.len) {
        const len = std.unicode.utf8ByteSequenceLength(s[i]) catch 1;
        const letter = s[i..@min(s.len, i + len)];
        if (letter[0] == '"') {
            try w.writeAll("\"\"");
        } else if (std.unicode.utf8ValidateSlice(letter)) {
            try w.writeAll(letter);
        } else {
            try w.writeAll("\u{fffd}");
            i += 1;
            continue;
        }
        i += letter.len;
    }
    try w.writeByte('"');
}

/// Writes it into the person's downloads, and says how that went.
pub fn save(app: *App, env: sys.Environ) void {
    app.export_asked = null;
    const folder = downloads(env) orelse return app.say(6, "The file couldn’t be saved.", .{});
    var out: Writer.Allocating = .init(app.gpa);
    defer out.deinit();
    if (write(app, &out.writer, app.gpa)) |_| {} else |_| return app.say(6, "There isn’t enough memory to save it.", .{});
    put(&folder, app.model.wall(app.at()), out.written()) catch return app.say(6, "The file couldn’t be saved.", .{});
    const home = env.folder("HOME") orelse "";
    if (std.mem.eql(u8, folder.slice(), std.mem.trimEnd(u8, home, "/"))) return app.say(5, "Saved to your home folder", .{});
    app.say(5, "Saved to {s}", .{std.fs.path.basename(folder.slice())});
}

/// Into a new file, never one that is there.
fn put(folder: *const sys.Path, wall: i64, all: []const u8) !void {
    var at: [24]u8 = undefined;
    var name: [64]u8 = undefined;
    for (1..1000) |n| {
        const stamp = words.stamp(wall, .file, &at);
        const file = if (n == 1) try std.fmt.bufPrint(&name, "watchtower-{s}.csv", .{stamp}) else try std.fmt.bufPrint(&name, "watchtower-{s} {d}.csv", .{ stamp, n });
        const path = try sys.Path.join(&.{ folder.slice(), file });
        // It names what the person runs: only they may read it.
        const fd = sys.open(path.z(), .{ .ACCMODE = .WRONLY, .CREAT = true, .EXCL = true }, 0o600) catch |e| if (e == error.AlreadyExists) continue else return e;
        defer sys.close(fd);
        errdefer sys.unlink(path.z()) catch {};
        return sys.writeAll(fd, all);
    }
    return error.TooMany;
}

/// The folder for downloads as the desktop has it, else ~/Downloads, else the home folder.
fn downloads(env: sys.Environ) ?sys.Path {
    const home = env.folder("HOME") orelse return null;
    if (named(env, home)) |p| if (isFolder(&p)) return p;
    const usual = sys.Path.join(&.{ home, "Downloads" }) catch return null;
    if (isFolder(&usual)) return usual;
    const p = sys.Path.from(std.mem.trimEnd(u8, home, "/")) catch return null;
    return if (isFolder(&p)) p else null;
}
fn isFolder(p: *const sys.Path) bool {
    const s = sys.stat(p.z(), true) catch return false;
    return s.kind == .directory;
}

fn named(env: sys.Environ, home: []const u8) ?sys.Path {
    var buf: [16 << 10]u8 = undefined;
    const text = if (env.folder("XDG_CONFIG_HOME")) |c| facts.slurp(&buf, "{s}/user-dirs.dirs", .{c}) else facts.slurp(&buf, "{s}/.config/user-dirs.dirs", .{home});
    var lines = std.mem.splitScalar(u8, text orelse return null, '\n');
    var found: ?sys.Path = null;
    while (lines.next()) |raw| {
        const l = std.mem.trim(u8, raw, " \t\r");
        const v = std.mem.cutPrefix(u8, l, "XDG_DOWNLOAD_DIR=") orelse continue;
        if (v.len < 2 or v[0] != '"' or v[v.len - 1] != '"') continue;
        // Quotes and such have a \ before them.
        var out: [1024]u8 = undefined;
        var n: usize = 0;
        var i: usize = 1;
        while (i < v.len - 1 and n < out.len) : (i += 1) {
            if (v[i] == '\\' and i + 1 < v.len - 1) i += 1;
            out[n] = v[i];
            n += 1;
        }
        const s = std.mem.trimEnd(u8, out[0..n], "/");
        found = if (std.mem.eql(u8, s, "$HOME")) null else if (std.mem.cutPrefix(u8, s, "$HOME/")) |rest| sys.Path.join(&.{ home, rest }) catch null else if (s.len > 0 and s[0] == '/') sys.Path.from(s) catch null else null;
    }
    return found;
}

const testing = std.testing;

test "quotes, line ends, sums and broken letters" {
    var b: [200]u8 = undefined;
    for ([_][2][]const u8{
        .{ "plain", "\"plain\"" },
        .{ "a \"b\", c\nd", "\"a \"\"b\"\", c\nd\"" },
        .{ "=1+1", "\"'=1+1\"" },
        .{ "@x", "\"'@x\"" },
        .{ "-x", "\"'-x\"" },
        .{ "+x", "\"'+x\"" },
        .{ "a=1", "\"a=1\"" },
        .{ "\xffz\xc3", "\"\u{fffd}z\u{fffd}\"" },
        .{ "", "\"\"" },
    }) |c| {
        var w: Writer = .fixed(&b);
        try quoted(&w, c[0], true);
        try testing.expectEqualStrings(c[1], w.buffered());
    }
    var w: Writer = .fixed(&b);
    try quoted(&w, "-5", false);
    try testing.expectEqualStrings("\"-5\"", w.buffered());
}

test "where downloads go, and that no file is written over" {
    const dir = zui.os.private_file.testing_dir;
    const root = try dir.make("watchtower-csv");
    defer dir.removeTree(root.slice()) catch {};
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const S = struct {
        fn folder(al: std.mem.Allocator, home: []const u8, says: ?[]const u8) ![]const u8 {
            const env = [_:null]?[*:0]const u8{try al.printSentinel("HOME={s}", .{home}, 0)};
            try sys.makePath(try al.print("{s}/.config", .{home}), 0o700);
            const file = try al.print("{s}/.config/user-dirs.dirs", .{home});
            if (says) |t| try zui.os.private_file.replaceQuick(file, t);
            const p = downloads(.{ .block = &env }) orelse return "none";
            return al.dupe(u8, p.slice()[home.len..]);
        }
    };
    const home = root.slice();
    try testing.expectEqualStrings("", try S.folder(a, home, null));
    try sys.makePath(try a.print("{s}/Downloads", .{home}), 0o700);
    try sys.makePath(try a.print("{s}/My \"things\"/in", .{home}), 0o700);
    try testing.expectEqualStrings("/Downloads", try S.folder(a, home, null));
    try testing.expectEqualStrings("/My \"things\"/in", try S.folder(a, home, "# made up\nXDG_DESKTOP_DIR=\"$HOME/\"\nXDG_DOWNLOAD_DIR=\"$HOME/My \\\"things\\\"/in\"\n"));
    // Gone, or none of its own.
    try testing.expectEqualStrings("/Downloads", try S.folder(a, home, "XDG_DOWNLOAD_DIR=\"$HOME/gone\"\n"));
    try testing.expectEqualStrings("/Downloads", try S.folder(a, home, "XDG_DOWNLOAD_DIR=\"$HOME/\"\n"));
    try testing.expectEqualStrings("/Downloads", try S.folder(a, home, "XDG_DOWNLOAD_DIR=\"$HOME/Downloads\"\n"));

    for ([_][]const u8{ "one", "two", "three" }) |t| try put(&root, 1_800_000_000, t);
    var at: [24]u8 = undefined;
    const stamp = words.stamp(1_800_000_000, .file, &at);
    for ([_][]const u8{ "", " 2", " 3" }, [_][]const u8{ "one", "two", "three" }) |more, want| {
        var b: [16]u8 = undefined;
        try testing.expectEqualStrings(want, facts.slurp(&b, "{s}/watchtower-{s}{s}.csv", .{ home, stamp, more }).?);
    }
}
