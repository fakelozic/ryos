//! Pictures of the screen. The window program freezes everything and lets the person choose; here is what the
//! bar says and does meanwhile (shot_view.zig draws it), and what becomes of the picture: it goes onto the
//! clipboard, into the folder for screenshots, and a message tells of it. A thread of its own does what takes
//! long, and is gone again afterwards.

const std = @import("std");
const zui = @import("zui");
const kit = @import("kit.zig");
const clock = @import("clock.zig");
const clip_file = @import("clip_file.zig");
const clip_picture = @import("clip_picture.zig");
const clip_work = @import("clip_work.zig");
const shot_png = @import("shot_png.zig");
const notify = @import("notify.zig");
const words_mod = @import("notify_words.zig");
const newId = @import("notify_pictures.zig").newId;
const App = @import("app.zig").App;
const sys = zui.os.sys;
const linux = std.os.linux;
const Allocator = std.mem.Allocator;

pub const Way = enum(u32) { none, area, window, screen };

/// How far the choosing is, as the window program says it.
pub const Told = struct {
    way: Way = .none,
    /// Something is chosen.
    ready: bool = false,
    /// Something is being pulled.
    busy: bool = false,
    /// The mouse pointer is in the picture.
    pointer: bool = false,
};

/// The picture itself. The file is the receiver's.
pub const Taken = struct { fd: sys.fd_t, width: u32, height: u32 };

/// The window program never sends a larger one.
const most_dots = 256 << 20;
/// So many may be on their way at the same time: each holds a whole screen in memory.
const most_jobs = 8;

pub const Shots = struct {
    gpa: Allocator,
    now: Told = .{},
    slide: kit.Slide = .{},
    knob: zui.motion.Track = .{},
    jobs: std.ArrayList(*Job) = .empty,
    /// Where they are saved. Null: in the person's folder for pictures.
    folder: ?sys.Path = null,
    /// Rings when a thread is done with something. -1: not there yet.
    done: zui.os.sync.Bell = .{ .fd = -1 },

    pub fn start(s: *Shots) !void {
        s.done = try .open();
    }
    /// Those on their way are still written.
    pub fn deinit(s: *Shots) void {
        for (s.jobs.items) |j| s.finish(j);
        s.jobs.deinit(s.gpa);
        if (s.done.fd >= 0) s.done.close();
    }
    fn finish(s: *Shots, j: *Job) void {
        if (j.thread) |thread| thread.join();
        if (j.made) |m| m.deinit(s.gpa);
        s.gpa.free(j.small);
        s.gpa.destroy(j);
    }

    /// The window program says how far it is.
    pub fn told(s: *Shots, app: *App, new: Told) void {
        if (s.now.way == .none and new.way != .none) {
            // What was open is in the frozen picture. It doesn't come back.
            app.close();
            s.slide = .{};
            s.knob.jump(if (new.pointer) 1 else 0) catch {};
        }
        s.now = new;
        app.stir();
    }

    /// Here is the picture.
    pub fn take(s: *Shots, app: *App, p: Taken) void {
        s.accept(app, p) catch {
            sys.close(p.fd);
            s.tell(app, "Screenshot failed", "There was not enough memory for it.", null) catch {};
        };
    }
    fn accept(s: *Shots, app: *App, p: Taken) !void {
        if (p.width == 0 or p.height == 0 or @as(u64, p.width) * p.height > most_dots or s.jobs.items.len >= most_jobs) return error.Refused;
        try s.jobs.ensureUnusedCapacity(s.gpa, 1);
        const j = try s.gpa.create(Job);
        errdefer s.gpa.destroy(j);
        j.* = .{
            .gpa = s.gpa,
            .taken = p,
            .done = s.done,
            .folder = s.folder orelse folderOf(s.gpa, app.env),
            .when = clock.local(@intCast(sys.wallNs() / std.time.ns_per_s)),
            .small_px = app.pixels(notify.picture_size),
            // Whatever is copied after this moment is newer.
            .turn = app.clip.reserve(),
        };
        j.thread = try std.Thread.spawn(.{ .stack_size = 4 << 20 }, Job.run, .{j});
        s.jobs.appendAssumeCapacity(j);
    }

    /// Takes in what the threads have done.
    pub fn step(s: *Shots, app: *App) void {
        _ = s.done.take();
        var i: usize = 0;
        while (i < s.jobs.items.len) {
            const j = s.jobs.items[i];
            const state = j.state.load(.acquire);
            if (state != .works and !j.given) {
                j.given = true;
                if (j.made) |m| {
                    j.made = null;
                    j.copied = app.clip.given(app, j.turn, m);
                }
            }
            if (state != .over) {
                i += 1;
                continue;
            }
            _ = s.jobs.orderedRemove(i);
            s.report(app, j) catch {};
            s.finish(j);
        }
    }

    fn report(s: *Shots, app: *App, j: *Job) !void {
        var b: [300]u8 = undefined;
        if (j.saved == null) {
            const why = switch (j.wrong) {
                .none => return s.tell(app, "Screenshot failed", "There was not enough memory for it.", null),
                .full => "The disk is full.",
                .folder => "The Screenshots folder can't be written to.",
            };
            return s.tell(app, "Screenshot not saved", try std.fmt.bufPrint(&b, "{s}{s}", .{ why, if (j.copied) " It's copied, so you can still paste it." else "" }), null);
        }
        const above = std.fs.path.basename(std.fs.path.dirname(j.folder.?.slice()) orelse "");
        try s.tell(app, "Screenshot taken", try std.fmt.bufPrint(&b, "{s} in {s}.", .{ if (j.copied) "Copied and saved" else "Saved", above }), j);
    }
    /// With a picture: a click opens it. It isn't kept in the list then, since it is in the folder.
    fn tell(s: *Shots, app: *App, title: []const u8, body: []const u8, job: ?*Job) !void {
        const n = try notify.Note.make(s.gpa);
        fill(n, app, title, body, job) catch |err| {
            n.destroy(s.gpa);
            return err;
        };
        app.notes.take(app, n);
    }
    fn fill(n: *notify.Note, app: *App, title: []const u8, body: []const u8, job: ?*Job) !void {
        const a = n.arena.allocator();
        n.id = app.notes.newId();
        n.app = "Screenshots";
        n.name = n.app;
        n.said = n.app;
        n.sign = .shot;
        n.title = try words_mod.bold(a, try a.dupe(u8, title));
        n.body = .{ .text = try a.dupe(u8, body) };
        n.at = app.wall;
        const j = job orelse return;
        n.transient = true;
        n.file = try a.dupeSentinel(u8, j.saved.?.slice(), 0);
        n.actions = &.{.{ .key = "folder", .label = "Show in folder" }};
        if (j.small.len > 0) n.picture = .{ .pixels = try a.dupe(u32, j.small), .width = j.small_px, .height = j.small_px, .id = newId() };
    }
};

const Job = struct {
    gpa: Allocator,
    taken: Taken,
    done: zui.os.sync.Bell,
    folder: ?sys.Path,
    when: clock.Local,
    small_px: u32,
    turn: u64,
    thread: ?std.Thread = null,
    /// Of what follows, `made` and `small` can be looked at when it is `ready`, all of it when it is `over`.
    state: std.atomic.Value(enum(u8) { works, ready, over }) = .init(.works),
    made: ?clip_work.Made = null,
    small: []u32 = &.{},
    saved: ?sys.Path = null,
    wrong: enum { none, full, folder } = .none,
    // Only the panel's own thread.
    given: bool = false,
    copied: bool = false,

    fn run(j: *Job) void {
        var blob: ?*clip_work.Blob = null;
        defer if (blob) |b| b.drop();
        if (j.pack()) |m| {
            blob = m.blob.hold();
            j.made = m;
        } else |_| {}
        const png: []const u8 = if (j.made) |m| blk: {
            const f = m.facts.form(.png).?;
            break :blk m.blob.bytes[@intCast(f.at)..][0..@intCast(f.len)];
        } else "";
        // It can be pasted before it is on the disk.
        j.state.store(.ready, .release);
        j.done.ring();
        if (png.len > 0) j.save(png);
        j.state.store(.over, .release);
        j.done.ring();
    }

    fn pack(j: *Job) !clip_work.Made {
        defer sys.close(j.taken.fd);
        const w = j.taken.width;
        const h = j.taken.height;
        const size = @as(usize, w) * h * 4;
        // Shorter than it was said to be, reading it would end us.
        if ((try sys.fstat(j.taken.fd)).size < size) return error.Refused;
        const rgba = try sys.mapShared(j.taken.fd, size);
        defer sys.unmap(rgba);
        const solid = straighten(std.mem.bytesAsSlice([4]u8, rgba));
        const pages = std.heap.page_allocator;
        const png = try shot_png.encode(pages, pages, w, h, rgba, solid);
        defer pages.free(png);
        const beside: ?[]u8 = clip_picture.small(j.gpa, rgba, .{ w, h }) catch null;
        defer if (beside) |b| j.gpa.free(b);
        j.small = j.gpa.alloc(u32, @as(usize, j.small_px) * j.small_px) catch &.{};
        if (j.small.len > 0) clip_picture.fit(rgba, w, h, j.small, j.small_px, j.small_px, 1);
        const parts = [2]clip_file.Part{ .{ .kind = .png, .bytes = png }, .{ .kind = .preview, .bytes = beside orelse "" } };
        return clip_work.assemble(j.gpa, .picture, .{ w, h }, parts[0..if (beside == null) 1 else 2]);
    }

    fn save(j: *Job, png: []const u8) void {
        const folder = &(j.folder orelse {
            j.wrong = .folder;
            return;
        });
        j.saved = write(folder, j.when, png) catch {
            j.wrong = if (sys.last == .NOSPC or sys.last == .DQUOT) .full else .folder;
            return;
        };
    }
};

/// From blue, green, red and alpha, multiplied, to red, green, blue and alpha, not multiplied. True: nothing
/// in it is see-through.
fn straighten(dots: [][4]u8) bool {
    var solid = true;
    for (dots) |*d| {
        const p = d.*;
        if (p[3] == 255) {
            d.* = .{ p[2], p[1], p[0], 255 };
            continue;
        }
        solid = false;
        const a: u32 = p[3];
        d.* = if (a == 0) @splat(0) else .{ back(p[2], a), back(p[1], a), back(p[0], a), p[3] };
    }
    return solid;
}
fn back(v: u32, a: u32) u8 {
    return @intCast(@min(255, (v * 255 + a / 2) / a));
}

/// Under a name nothing else has. Half a picture is never left behind.
fn write(folder: *const sys.Path, when: clock.Local, png: []const u8) !sys.Path {
    try sys.makePath(folder.slice(), 0o755);
    var b: [80]u8 = undefined;
    for (1..100) |n| {
        const name = try nameOf(&b, when, n);
        const path = sys.Path.join(&.{ folder.slice(), name }) catch {
            sys.last = .NAMETOOLONG;
            return error.Failed;
        };
        const fd = sys.open(path.z(), .{ .ACCMODE = .WRONLY, .CREAT = true, .EXCL = true }, 0o644) catch |err| switch (err) {
            error.AlreadyExists => continue,
            else => return err,
        };
        defer sys.close(fd);
        sys.writeAll(fd, png) catch |err| {
            const why = sys.last;
            sys.unlink(path.z()) catch {};
            sys.last = why;
            return err;
        };
        return path;
    }
    return error.AlreadyExists;
}
fn nameOf(b: []u8, w: clock.Local, n: usize) ![]const u8 {
    var end: [8]u8 = undefined;
    return std.fmt.bufPrint(b, "Screenshot {d:0>4}-{d:0>2}-{d:0>2} {d:0>2}-{d:0>2}-{d:0>2}{s}.png", .{
        @as(u32, @intCast(@max(0, w.year))),                          w.month, w.day, w.hour, w.minute, w.second,
        if (n == 1) "" else try std.fmt.bufPrint(&end, "-{d}", .{n}),
    });
}

/// "Screenshots" in the person's folder for pictures.
fn folderOf(gpa: Allocator, env: sys.Environ) ?sys.Path {
    const home = env.folder("HOME") orelse return null;
    const said: ?sys.Path = blk: {
        const file = (sys.appFolder(env, "XDG_CONFIG_HOME", ".config", "user-dirs.dirs") catch break :blk null) orelse break :blk null;
        const bytes = zui.os.private_file.readAlloc(gpa, file.z(), 64 << 10, null) catch break :blk null;
        defer gpa.free(bytes);
        break :blk picturesIn(bytes, home);
    };
    if (said) |*p| return sys.Path.join(&.{ p.slice(), "Screenshots" }) catch null;
    return sys.Path.join(&.{ home, "Pictures", "Screenshots" }) catch null;
}
/// What the file with the person's folders says of pictures. Null: nothing, or the home folder, which means
/// that there is none.
fn picturesIn(bytes: []const u8, home: []const u8) ?sys.Path {
    var lines = std.mem.splitScalar(u8, bytes, '\n');
    var got: ?sys.Path = null;
    while (lines.next()) |l| {
        const line = std.mem.trim(u8, l, " \t\r");
        const key = "XDG_PICTURES_DIR=\"";
        if (!std.mem.startsWith(u8, line, key) or line.len < key.len + 1 or line[line.len - 1] != '"') continue;
        const said = std.mem.trimEnd(u8, line[key.len .. line.len - 1], "/");
        got = if (std.mem.startsWith(u8, said, "$HOME/"))
            sys.Path.join(&.{ home, said[6..] }) catch null
        else if (std.mem.startsWith(u8, said, "/") and !std.mem.eql(u8, said, std.mem.trimEnd(u8, home, "/")))
            sys.Path.from(said) catch null
        else
            null;
    }
    return got;
}

// ── tests ────────────────────────────────────────────────────────────────────────────────────

const t = std.testing;
const private_file = zui.os.private_file;

/// A picture as the window program sends it: a slope of colours, see-through at its first dot if it is that
/// of a window.
pub fn sent(w: u32, h: u32, window: bool) !Taken {
    const size = @as(usize, w) * h * 4;
    const fd = try sys.sharedMemory("test", size);
    errdefer sys.close(fd);
    const bytes = try sys.mapShared(fd, size);
    defer sys.unmap(bytes);
    for (std.mem.bytesAsSlice([4]u8, bytes), 0..) |*d, i| d.* = .{ @intCast(i % w * 255 / w), @intCast(i / w * 255 / h), 40, 255 };
    if (window) bytes[0..4].* = .{ 0, 50, 100, 100 };
    return .{ .fd = fd, .width = w, .height = h };
}
/// Until every picture is dealt with, five seconds at the most.
pub fn settle(app: *App) !void {
    const end = sys.monoNs() + 5 * std.time.ns_per_s;
    while (app.shots.jobs.items.len > 0) {
        if (sys.monoNs() > end) return error.NeverDone;
        var fds = [1]linux.pollfd{.{ .fd = app.shots.done.fd, .events = linux.POLL.IN, .revents = 0 }};
        try sys.poll(&fds, 100 * std.time.ns_per_ms);
        app.shots.step(app);
    }
}

const Desk = struct {
    app: App,
    home: sys.Path,

    fn init(d: *Desk, name: []const u8) !void {
        d.home = try private_file.testing_dir.make(name);
        d.app = try .init(t.allocator, .empty);
        d.app.store.now = .{};
        d.app.clip = .init(t.allocator, d.app.choices());
        try d.app.shots.start();
        d.app.shots.folder = try .join(&.{ d.home.slice(), "Pictures", "Screenshots" });
    }
    fn deinit(d: *Desk) void {
        d.app.deinit();
        private_file.testing_dir.removeTree(d.home.slice()) catch {};
    }
};

test "a picture is copied, saved and told of" {
    var d: Desk = undefined;
    try d.init("shot-usual");
    defer d.deinit();
    const app = &d.app;
    const c = &app.clip;
    for ([_]bool{ false, true }) |window| {
        app.shots.take(app, try sent(300, 200, window));
        try settle(app);
        const i = c.offered.?;
        try t.expect(i == c.items.items[0] and i.facts.what == .picture and i.facts.form(.preview) != null);
        try t.expectEqual([2]u32{ 300, 200 }, i.facts.px);
        const n = app.notes.all.items[0];
        try t.expectEqualStrings("Screenshot taken", n.title.text);
        try t.expectEqualStrings("Copied and saved in Pictures.", n.body.text);
        try t.expect(n.picture != null and app.notes.shown == 1 and !app.notes.dot);
        // What is saved is what is copied, and what was sent.
        const saved = try private_file.readAlloc(t.allocator, n.file, 1 << 20, null);
        defer t.allocator.free(saved);
        const f = i.facts.form(.png).?;
        try t.expectEqualSlices(u8, i.blob.?.bytes[@intCast(f.at)..][0..@intCast(f.len)], saved);
        var p = try @import("png.zig").decode(t.allocator, saved);
        defer p.deinit(t.allocator);
        try t.expectEqual([4]u8{ 40, 0, 100 * 255 / 300, 255 }, p.rgba[100 * 4 ..][0..4].*);
        try t.expectEqual(if (window) [4]u8{ 255, 128, 0, 100 } else [4]u8{ 40, 0, 0, 255 }, p.rgba[0..4].*);
        try t.expectEqual(@as(u8, if (window) 6 else 2), saved[25]);
    }
    try t.expectEqual(2, app.notes.all.items.len);
    try t.expectEqual(2, c.items.items.len);
    // Both in the same second or not: two files.
    try t.expect(!std.mem.eql(u8, app.notes.all.items[0].file, app.notes.all.items[1].file));
}

test "without a history it can still be pasted, and what was copied since stays" {
    var d: Desk = undefined;
    try d.init("shot-clip");
    defer d.deinit();
    const app = &d.app;
    const c = &app.clip;
    app.store.now.clip.on = false;
    app.shots.take(app, try sent(20, 20, false));
    try settle(app);
    try t.expect(c.offered != null and c.items.items.len == 0);
    // A picture that takes its time: another thing is copied meanwhile.
    app.store.now.clip.on = true;
    app.shots.take(app, try sent(30, 30, false));
    const clip_tests = @import("clip_tests.zig");
    try clip_tests.copy(app, "newer");
    c.heard(app, .cancelled);
    try settle(app);
    try t.expectEqualStrings("newer", c.current.?.words);
    try t.expect(c.offered == null and c.items.items.len == 2);
    try t.expectEqualStrings("newer", c.items.items[0].words);
    try t.expectEqualStrings("Saved in Pictures.", app.notes.all.items[0].body.text);
}

test "a folder nobody can write to, a picture that is too short, and one that is nonsense" {
    var d: Desk = undefined;
    try d.init("shot-wrong");
    defer d.deinit();
    const app = &d.app;
    // A file is where the folder should be.
    const in_way = try sys.Path.join(&.{ d.home.slice(), "Pictures" });
    try private_file.replace(in_way.slice(), "x");
    app.shots.take(app, try sent(20, 20, false));
    try settle(app);
    const n = app.notes.all.items[0];
    try t.expectEqualStrings("Screenshot not saved", n.title.text);
    try t.expectEqualStrings("The Screenshots folder can't be written to. It's copied, so you can still paste it.", n.body.text);
    // This one stays in the list.
    try t.expect(!n.transient and app.notes.dot and app.clip.offered != null and n.file.len == 0);
    var short = try sent(20, 20, false);
    short.height = 2000;
    app.shots.take(app, short);
    try settle(app);
    try t.expectEqualStrings("Screenshot failed", app.notes.all.items[0].title.text);
    var none = try sent(20, 20, false);
    none.width = 0;
    app.shots.take(app, none);
    try t.expect(app.shots.jobs.items.len == 0 and app.notes.all.items.len == 3);
}

test "a full disk leaves no half of a picture" {
    const dir = try private_file.testing_dir.make("shot-full");
    defer private_file.testing_dir.removeTree(dir.slice()) catch {};
    // As if it was full: no file may grow beyond this.
    var old: linux.rlimit = undefined;
    _ = try sys.check(linux.getrlimit(.FSIZE, &old));
    const ignored: linux.Sigaction = .{ .handler = .{ .handler = linux.SIG.IGN }, .mask = linux.sigemptyset(), .flags = 0 };
    var before: linux.Sigaction = undefined;
    _ = linux.sigaction(.XFSZ, &ignored, &before);
    defer _ = linux.sigaction(.XFSZ, &before, null);
    const w = clock.local(1_700_000_000);
    {
        _ = try sys.check(linux.setrlimit(.FSIZE, &.{ .cur = 1000, .max = old.max }));
        defer _ = linux.setrlimit(.FSIZE, &old);
        try t.expectError(error.Failed, write(&dir, w, &@as([5000]u8, @splat(1))));
        try t.expectEqual(.FBIG, sys.last);
    }
    const p = try write(&dir, w, "all");
    const q = try write(&dir, w, "again");
    var b: [80]u8 = undefined;
    try t.expectEqualStrings(try nameOf(&b, w, 1), std.fs.path.basename(p.slice()));
    try t.expectEqualStrings(try nameOf(&b, w, 2), std.fs.path.basename(q.slice()));
    try t.expect(std.mem.endsWith(u8, q.slice(), "-2.png"));
}

test "the person's folder for pictures" {
    const Case = struct { []const u8, ?[]const u8 };
    for ([_]Case{
        .{ "XDG_PICTURES_DIR=\"$HOME/Pictures\"", "/home/a/Pictures" },
        .{ "# x\nXDG_MUSIC_DIR=\"$HOME/Music\"\n XDG_PICTURES_DIR=\"$HOME/Bilder/\"\n", "/home/a/Bilder" },
        .{ "XDG_PICTURES_DIR=\"/data/pictures\"", "/data/pictures" },
        .{ "XDG_PICTURES_DIR=\"$HOME/\"", null },
        .{ "XDG_PICTURES_DIR=\"/home/a\"", null },
        .{ "XDG_PICTURES_DIR=\"", null },
        .{ "XDG_PICTURES_DIR=\"relative\"", null },
        .{ "", null },
    }) |c| {
        const got = picturesIn(c[0], "/home/a");
        if (c[1]) |want| try t.expectEqualStrings(want, got.?.slice()) else try t.expect(got == null);
    }
}
