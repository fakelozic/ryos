//! Which pictures there are: the ones given, or every one in the folder of the one given.

const std = @import("std");
const zui = @import("zui");
const decode = @import("decode.zig");

const linux = std.os.linux;
const sys = zui.os.sys;

pub const Files = struct {
    arena: std.heap.ArenaAllocator,
    paths: std.ArrayList([:0]const u8) = .empty,
    /// The one to open first.
    first: usize = 0,

    pub fn init() Files {
        return .{ .arena = .init(std.heap.page_allocator) };
    }

    pub fn deinit(f: *Files) void {
        f.arena.deinit();
    }

    /// From the command line: one file (its whole folder comes along), one folder, or several
    /// files (just those).
    pub fn take(f: *Files, args: []const [:0]const u8) !void {
        if (args.len == 1) {
            const path = args[0];
            const kind = if (sys.stat(path, true)) |s| s.kind else |_| .file;
            if (kind == .directory) return f.folder(path, null);
            const slash = std.mem.lastIndexOfScalar(u8, path, '/');
            return f.folder(if (slash) |s| path[0..@max(s, 1)] else ".", path);
        }
        for (args) |a| try f.paths.append(f.arena.allocator(), a);
    }

    fn folder(f: *Files, dir: []const u8, open: ?[:0]const u8) !void {
        const a = f.arena.allocator();
        const name = if (open) |o| baseName(o) else "";
        list: {
            const fd = sys.open(try a.dupeSentinel(u8, dir, 0), .{ .ACCMODE = .RDONLY, .DIRECTORY = true, .CLOEXEC = true }, 0) catch break :list;
            defer sys.close(fd);
            var buf: [16 << 10]u8 align(8) = undefined;
            while (true) {
                const n = sys.check(linux.getdents64(fd, &buf, buf.len)) catch break;
                if (n == 0) break;
                var at: usize = 0;
                while (at < n) {
                    const len = std.mem.readInt(u16, buf[at + 16 ..][0..2], .native);
                    const dtype = buf[at + 18];
                    const entry = std.mem.sliceTo(buf[at + 19 .. at + len], 0);
                    at += len;
                    if (entry[0] == '.' or dtype == linux.DT.DIR or !decode.known(entry) or std.mem.eql(u8, entry, name)) continue;
                    try f.paths.append(a, try std.mem.joinZ(a, if (dir.len > 0 and dir[dir.len - 1] == '/') "" else "/", &.{ dir, entry }));
                }
            }
        }
        // The asked-for one is there whatever it is called, and whether the folder can be read.
        if (open) |o| try f.paths.append(a, o);
        std.mem.sort([:0]const u8, f.paths.items, {}, before);
        if (open) |o| for (f.paths.items, 0..) |p, i| {
            if (p.ptr == o.ptr) f.first = i;
        };
    }
};

pub fn baseName(path: []const u8) []const u8 {
    return path[if (std.mem.lastIndexOfScalar(u8, path, '/')) |s| s + 1 else 0..];
}

fn before(_: void, a: [:0]const u8, b: [:0]const u8) bool {
    const x = baseName(a);
    const y = baseName(b);
    return switch (natural(x, y)) {
        .lt => true,
        .gt => false,
        .eq => std.mem.lessThan(u8, x, y),
    };
}

/// As people sort names: letter case ignored, numbers by value (2 before 10).
pub fn natural(a: []const u8, b: []const u8) std.math.Order {
    var i: usize = 0;
    var j: usize = 0;
    while (i < a.len and j < b.len) {
        if (std.ascii.isDigit(a[i]) and std.ascii.isDigit(b[j])) {
            while (i < a.len and a[i] == '0') i += 1;
            while (j < b.len and b[j] == '0') j += 1;
            const x = digits(a[i..]);
            const y = digits(b[j..]);
            if (x.len != y.len) return std.math.order(x.len, y.len);
            const o = std.mem.order(u8, x, y);
            if (o != .eq) return o;
            i += x.len;
            j += y.len;
            continue;
        }
        const o = std.math.order(std.ascii.toLower(a[i]), std.ascii.toLower(b[j]));
        if (o != .eq) return o;
        i += 1;
        j += 1;
    }
    return std.math.order(a.len - i, b.len - j);
}

fn digits(s: []const u8) []const u8 {
    for (s, 0..) |c, i| if (!std.ascii.isDigit(c)) return s[0..i];
    return s;
}

test "names sort as people expect" {
    const names = [_][]const u8{ "IMG_2.png", "img_10.png", "img_010b.png", "Zoo.png" };
    for (names[0 .. names.len - 1], names[1..]) |a, b| {
        try std.testing.expectEqual(.lt, natural(a, b));
        try std.testing.expectEqual(.gt, natural(b, a));
    }
    try std.testing.expectEqual(.eq, natural("a01", "A1"));
}
