//! What Buzz shows beside a file's name, size and age: its picture, how many things are in a
//! folder, the files used last and the starred ones, and the words of the preview. The app asks
//! for them all here, so that tests can give it a `Fake` with answers of their own.

const std = @import("std");
const zui = @import("zui");
const details = @import("details.zig");
const list = @import("list.zig");
const recent = @import("recent.zig");
const away = @import("away.zig");
const phones = @import("phones.zig");
const Counts = @import("counts.zig").Counts;
const Starred = @import("starred.zig").Starred;
const Pinned = @import("pinned.zig").Pinned;
const Pin = @import("pinned.zig").Pin;
const Thumbs = @import("thumbs.zig").Thumbs;

const sys = zui.os.sys;
const Gpa = std.mem.Allocator;
const Image = zui.draw.canvas.Image;

pub const Space = details.Space;

/// Answers for tests, by a file's name.
pub const Fake = struct {
    pictures: std.StringHashMapUnmanaged(Image) = .empty,
    /// How large a picture is in its file, where that isn't what `pictures` has.
    shapes: std.StringHashMapUnmanaged([2]u32) = .empty,
    counts: std.StringHashMapUnmanaged(u32) = .empty,
    openings: std.StringHashMapUnmanaged([]const u8) = .empty,
    kinds: std.StringHashMapUnmanaged([]const u8) = .empty,
    recents: []const list.Entry = &.{},
    /// Whole paths.
    starred: std.StringArrayHashMapUnmanaged(void) = .empty,
    pinned: std.StringArrayHashMapUnmanaged(void) = .empty,
    space: ?Space = null,
    /// How many pictures were asked for since `begin`, and how large the largest.
    asked: usize = 0,
    largest: u32 = 0,

    pub fn deinit(f: *Fake, gpa: Gpa) void {
        f.pictures.deinit(gpa);
        f.shapes.deinit(gpa);
        f.counts.deinit(gpa);
        f.openings.deinit(gpa);
        f.kinds.deinit(gpa);
        for (f.starred.keys()) |k| gpa.free(k);
        f.starred.deinit(gpa);
        for (f.pinned.keys()) |k| gpa.free(k);
        f.pinned.deinit(gpa);
    }
};

pub const Extras = struct {
    gpa: Gpa,
    env: sys.Environ = .empty,
    thumbs: *Thumbs = undefined,
    counts: *Counts = undefined,
    stars: *Starred = undefined,
    pins: *Pinned = undefined,
    fake: ?*Fake = null,

    /// Before drawing, and after.
    pub fn begin(x: Extras) void {
        if (x.fake) |f| {
            f.asked = 0;
            f.largest = 0;
            return;
        }
        x.thumbs.begin();
        x.counts.begin();
    }
    pub fn end(x: Extras) void {
        if (x.fake != null) return;
        x.thumbs.end();
        x.counts.end();
    }

    /// Whether a file can have a picture at all.
    pub fn pictured(x: Extras, i: *const list.Item) bool {
        if (!i.plain) return false;
        return if (x.fake) |f| f.pictures.contains(i.name) else Thumbs.can(i.name, i.kind);
    }

    /// The picture of `i`, which is at `path`, its longest side at most `px` pixels; null: not
    /// here yet, or none.
    pub fn picture(x: Extras, i: *const list.Item, path: [:0]const u8, px: u32) ?Image {
        if (!x.pictured(i)) return null;
        const f = x.fake orelse return x.thumbs.get(path, i.mtime, i.size, px);
        f.asked += 1;
        f.largest = @max(f.largest, px);
        return f.pictures.get(i.name);
    }

    /// How wide and high the picture of `i` is in its file; null until one of any size is here.
    pub fn shape(x: Extras, i: *const list.Item, path: [:0]const u8) ?[2]u32 {
        if (!x.pictured(i)) return null;
        const f = x.fake orelse return x.thumbs.shape(path, i.mtime, i.size);
        const image = f.pictures.get(i.name).?;
        return f.shapes.get(i.name) orelse .{ image.width, image.height };
    }

    /// How many things are in the folder at `path`; null: not known yet.
    pub fn count(x: Extras, path: [:0]const u8, mtime: i64, hidden: bool) ?u32 {
        if (x.fake) |f| return f.counts.get(std.fs.path.basenamePosix(path));
        return x.counts.get(path, mtime, hidden);
    }

    /// The files used last, or the starred ones.
    pub fn entries(x: Extras, a: Gpa, path: []const u8) ![]const list.Entry {
        var out: std.ArrayList(list.Entry) = .empty;
        if (std.mem.eql(u8, path, list.recent_path)) {
            if (x.fake) |f| return f.recents;
            for (try recent.read(a, x.env)) |e| try out.append(a, .{ .path = e.path, .when = e.when });
        } else if (x.fake) |f| {
            for (f.starred.keys()) |k| try out.append(a, .{ .path = try a.dupeSentinel(u8, k, 0) });
        } else {
            x.stars.reload();
            for (x.stars.paths()) |p| try out.append(a, .{ .path = p });
        }
        return out.items;
    }

    pub fn isPinned(x: Extras, path: []const u8) bool {
        return if (x.fake) |f| f.pinned.contains(path) else x.pins.has(path);
    }
    pub fn pin(x: Extras, path: []const u8, on: bool) void {
        const f = x.fake orelse return x.pins.set(path, on);
        if (on and !f.pinned.contains(path)) {
            f.pinned.put(x.gpa, x.gpa.dupe(u8, path) catch return, {}) catch {};
        } else if (!on) if (f.pinned.fetchOrderedRemove(path)) |kv| x.gpa.free(kv.key);
    }

    /// Pins the folder at `path`, or moves it, so that it stands before the one at `next`, or last.
    pub fn putPin(x: Extras, path: []const u8, next: ?[]const u8) void {
        const f = x.fake orelse return x.pins.put(path, next);
        if (next) |n| if (std.mem.eql(u8, n, path)) return;
        var keys: std.ArrayList([]const u8) = .empty;
        defer keys.deinit(x.gpa);
        x.pin(path, true);
        for (f.pinned.keys()) |k| if (!std.mem.eql(u8, k, path)) {
            if (next) |n| if (std.mem.eql(u8, k, n)) keys.append(x.gpa, f.pinned.getKey(path).?) catch return;
            keys.append(x.gpa, k) catch return;
        };
        if (keys.items.len < f.pinned.count()) keys.append(x.gpa, f.pinned.getKey(path).?) catch return;
        f.pinned.clearRetainingCapacity();
        for (keys.items) |k| f.pinned.put(x.gpa, k, {}) catch return;
    }

    pub fn pinned(x: Extras, a: std.mem.Allocator) []const Pin {
        const f = x.fake orelse return x.pins.all(a) catch &.{};
        var out: std.ArrayList(Pin) = .empty;
        for (f.pinned.keys()) |k| out.append(a, .{ .path = a.dupeSentinel(u8, k, 0) catch break, .name = std.fs.path.basenamePosix(k) }) catch break;
        return out.items;
    }
    /// Another app may have pinned something. True if so.
    pub fn pinsChanged(x: Extras) bool {
        return x.fake == null and x.pins.reload();
    }

    pub fn isStarred(x: Extras, path: []const u8) bool {
        return if (x.fake) |f| f.starred.contains(path) else x.stars.has(path);
    }
    pub fn star(x: Extras, path: []const u8, on: bool) void {
        const f = x.fake orelse return x.stars.set(path, on);
        if (on and !f.starred.contains(path)) {
            f.starred.put(x.gpa, x.gpa.dupe(u8, path) catch return, {}) catch {};
        } else if (!on) if (f.starred.fetchOrderedRemove(path)) |kv| x.gpa.free(kv.key);
    }
    /// Buzz moved or renamed something.
    pub fn moved(x: Extras, from: []const u8, to: []const u8) void {
        if (x.fake == null) {
            x.stars.moved(from, to);
            return x.pins.moved(from, to);
        }
        if (!x.isStarred(from)) return;
        x.star(from, false);
        x.star(to, true);
    }

    /// "PNG image", "Folder".
    pub fn kind(x: Extras, buf: []u8, i: *const list.Item) []const u8 {
        if (x.fake) |f| if (f.kinds.get(i.name)) |k| return k;
        return details.kind(buf, i.kind, i.folder);
    }
    /// The first words of the text file at `path`; null when it isn't text.
    pub fn opening(x: Extras, path: [:0]const u8, buf: []u8) ?[]const u8 {
        if (x.fake) |f| return f.openings.get(std.fs.path.basenamePosix(path));
        return details.opening(path, buf);
    }
    /// Whether what is at `path` may take its time: on a phone, or on another computer.
    pub fn slow(x: Extras, path: []const u8) bool {
        if (list.isVirtual(path)) return false;
        return phones.on(path) or x.fake == null and away.far(path);
    }
    pub fn space(x: Extras, path: [:0]const u8) ?Space {
        if (x.fake) |f| return f.space;
        return details.space(path);
    }
};
