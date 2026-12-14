//! Two tally windows open at once share one file (`history.zig`). Each watches the data folder,
//! as `dark.zig` watches the config folder, and when another window replaces the file it takes
//! the answered sums from it, and the look and the colour mode. Its own sum being typed, keys,
//! zoom and Clear's undo stay its own. A window knows its own saves by the file's hash
//! (`App.known`): the bytes it last wrote or read are nothing new.
//!
//! Each window still writes the whole file when it saves. Two saves so close together that
//! neither window has seen the other's yet still lose the first one's newest sum.

const std = @import("std");
const zui = @import("zui");
const history = @import("history.zig");
const screen = @import("screen.zig");

const sys = zui.os.sys;
const linux = std.os.linux;

/// Watches the data folder for another window's saves.
pub const Watch = struct {
    fd: sys.fd_t = -1,

    /// Watches `dir`, the app's data folder, making it if it isn't there (as a save would).
    /// Without a folder, or if that fails, it watches nothing.
    pub fn init(dir: []const u8) Watch {
        if (dir.len == 0) return .{};
        const path = sys.Path.from(dir) catch return .{};
        sys.makePath(dir, 0o700) catch return .{};
        const fd = sys.check(linux.inotify_init1(linux.IN.NONBLOCK | linux.IN.CLOEXEC)) catch return .{};
        var w: Watch = .{ .fd = @intCast(fd) };
        // A save replaces the file (a rename into the folder); an editor may write it in place.
        _ = sys.check(linux.inotify_add_watch(w.fd, path.z(), linux.IN.MOVED_TO | linux.IN.CLOSE_WRITE | linux.IN.ONLYDIR)) catch {
            w.deinit();
            return .{};
        };
        return w;
    }

    pub fn deinit(w: *Watch) void {
        if (w.fd >= 0) sys.close(w.fd);
        w.fd = -1;
    }

    /// Something changed in the folder: if it was the file, and another window wrote it, takes
    /// it into `app`. True if `app` changed.
    pub fn again(w: *Watch, app: *screen.App) bool {
        if (!w.drain()) return false;
        const bytes = history.readIn(app.gpa, app.data_dir) orelse return false;
        defer app.gpa.free(bytes);
        return take(app, bytes);
    }

    /// Reads every event waiting: true if one was about the file (or some were lost).
    fn drain(w: *Watch) bool {
        if (w.fd < 0) return false;
        var buf: [4096]u8 align(@alignOf(linux.inotify_event)) = undefined;
        var hit = false;
        while (true) {
            const n = sys.read(w.fd, &buf) catch |err| switch (err) {
                error.Interrupted => continue,
                else => return hit,
            };
            if (n == 0) return hit;
            // The kernel pads each name so the next event starts aligned.
            var at: usize = 0;
            while (at + @sizeOf(linux.inotify_event) <= n) {
                const e: *const linux.inotify_event = @ptrCast(@alignCast(&buf[at]));
                if (e.mask & linux.IN.Q_OVERFLOW != 0) hit = true;
                if (e.getName()) |name| if (std.mem.eql(u8, name, history.file_name)) {
                    hit = true;
                };
                at += @sizeOf(linux.inotify_event) + e.len;
            }
        }
    }
};

/// Takes the file's `bytes` into `app` if they are new to it: the sums, the look and the mode.
/// True if they were.
pub fn take(app: *screen.App, bytes: []const u8) bool {
    const h = history.hashOf(bytes);
    if (app.known == h or !history.readable(bytes)) return false;
    // Read into a copy, of which only the sums, the look and the mode are kept.
    var saved = app.saved;
    var hist: history.History = .init(app.gpa);
    defer hist.deinit();
    history.parse(bytes, &saved, &hist);
    app.known = h;
    std.mem.swap(std.ArrayList(history.Entry), &app.hist.entries, &hist.entries);
    app.saved.settings.look = saved.settings.look;
    app.saved.settings.mode = saved.settings.mode;
    return true;
}

// ── tests ────────────────────────────────────────────────────────────────────────────────────

const testing = std.testing;
const testing_dir = zui.os.private_file.testing_dir;

test "two windows on one folder keep each other's sums" {
    const gpa = testing.allocator;
    const dir = try testing_dir.make("tally-shared");
    defer testing_dir.removeTree(dir.slice()) catch {};

    var a: screen.App = .init(gpa);
    defer a.deinit();
    var b: screen.App = .init(gpa);
    defer b.deinit();
    a.load(dir.slice());
    b.load(dir.slice());
    var wa: Watch = .init(dir.slice());
    defer wa.deinit();
    var wb: Watch = .init(dir.slice());
    defer wb.deinit();
    try testing.expect(wa.fd >= 0 and wb.fd >= 0);

    // B is typing a sum of its own, at its own zoom.
    b.saved.settings.zoom = 1.5;
    b.saved.calc.tokens[0] = .{ .digit = '7' };
    b.saved.calc.len = 1;

    try a.hist.add("2+3", 5, 1);
    a.saved.settings.look = .dot;
    a.saved.settings.mode = .light;
    a.save();
    try testing.expect(wb.again(&b));
    try testing.expectEqual(@as(usize, 1), b.hist.items().len);
    try testing.expectEqualStrings("2+3", b.hist.items()[0].sum);
    try testing.expectEqual(.dot, b.saved.settings.look);
    try testing.expectEqual(history.Mode.light, b.saved.settings.mode);
    try testing.expectEqual(@as(f32, 1.5), b.saved.settings.zoom);
    try testing.expectEqual(@as(usize, 1), b.saved.calc.len);

    try b.hist.add("4+5", 9, 2);
    b.save();
    try testing.expect(wa.again(&a));
    try testing.expectEqual(@as(usize, 2), a.hist.items().len);
    try testing.expectEqual(@as(usize, 0), a.saved.calc.len);
    try testing.expectEqual(@as(f32, 1), a.saved.settings.zoom);

    // A closes, saving what it has: both sums are still in the file.
    a.save();
    var back: history.History = .init(gpa);
    defer back.deinit();
    var saved: history.Saved = .{};
    history.load(gpa, dir.slice(), &saved, &back);
    try testing.expectEqual(@as(usize, 2), back.items().len);
    try testing.expectEqualStrings("2+3", back.items()[0].sum);
    try testing.expectEqualStrings("4+5", back.items()[1].sum);
    // B sees A's closing save, and keeps its own sum and zoom.
    try testing.expect(wb.again(&b));
    try testing.expectEqual(@as(usize, 2), b.hist.items().len);
    try testing.expectEqual(@as(usize, 1), b.saved.calc.len);
    try testing.expectEqual(@as(f32, 1.5), b.saved.settings.zoom);
}

test "a window's own saves aren't read back" {
    const gpa = testing.allocator;
    const dir = try testing_dir.make("tally-own");
    defer testing_dir.removeTree(dir.slice()) catch {};
    var a: screen.App = .init(gpa);
    defer a.deinit();
    a.load(dir.slice());
    var w: Watch = .init(dir.slice());
    defer w.deinit();

    try a.hist.add("1+1", 2, 1);
    a.save();
    // A sum only in memory, which reading the file back would lose.
    try a.hist.add("2+2", 4, 2);
    try testing.expect(!w.again(&a));
    try testing.expectEqual(@as(usize, 2), a.hist.items().len);

    // The save was seen, it just wasn't new.
    a.save();
    try testing.expect(w.drain());
    const bytes = history.readIn(gpa, dir.slice()).?;
    defer gpa.free(bytes);
    try testing.expect(!take(&a, bytes));
    // Other files in the folder aren't the file.
    const other = try sys.Path.join(&.{ dir.slice(), "notes.txt" });
    try zui.os.private_file.replace(other.slice(), "x");
    try testing.expect(!w.drain());
    // Nor is a file from a newer tally taken.
    try testing.expect(!take(&a, "tally 2\ne 1 3 1+2\n"));
    try testing.expectEqual(@as(usize, 2), a.hist.items().len);
}
