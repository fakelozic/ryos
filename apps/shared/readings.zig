//! What Linux says about this computer in small files: /proc, /sys, /run and /etc. All of it lands in one arena, so what
//! is read may be kept as long as that is. Tests give it a folder of their own instead of the real ones.

const std = @import("std");
const zui = @import("zui");
const sys = zui.os.sys;
const linux = std.os.linux;
const Allocator = std.mem.Allocator;

pub const Readings = struct {
    a: Allocator,
    /// Stands before every path.
    root: []const u8 = "",

    /// The list of all parts in the world is the largest that is read.
    const most = 8 << 20;

    fn path(r: Readings, comptime how: []const u8, args: anytype) ?[:0]const u8 {
        return std.fmt.allocPrintSentinel(r.a, "{s}" ++ how, .{r.root} ++ args, 0) catch null;
    }
    /// A file, whole. Null when it isn't there, or can't be read.
    pub fn text(r: Readings, comptime how: []const u8, args: anytype) ?[]const u8 {
        return zui.os.private_file.readAlloc(r.a, (r.path(how, args) orelse return null).ptr, most, null) catch null;
    }
    /// How a file begins, however long it is.
    pub fn start(r: Readings, buf: []u8, comptime how: []const u8, args: anytype) ?[]const u8 {
        const fd = sys.open((r.path(how, args) orelse return null).ptr, .{ .CLOEXEC = true, .NONBLOCK = true }, 0) catch return null;
        defer sys.close(fd);
        return buf[0 .. sys.read(fd, buf) catch return null];
    }
    /// The one line of a small file, without what is round it. Null when it is empty too.
    pub fn line(r: Readings, comptime how: []const u8, args: anytype) ?[]const u8 {
        const t = std.mem.trim(u8, r.text(how, args) orelse return null, " \n\t\x00");
        return if (t.len > 0) t else null;
    }
    pub fn number(r: Readings, comptime T: type, comptime how: []const u8, args: anytype) ?T {
        const t = r.line(how, args) orelse return null;
        return if (@typeInfo(T) == .float) std.fmt.parseFloat(T, t) catch null else std.fmt.parseInt(T, t, 10) catch null;
    }
    /// "0x10de", or "10de".
    pub fn hex(r: Readings, comptime how: []const u8, args: anytype) ?u32 {
        const t = r.line(how, args) orelse return null;
        return std.fmt.parseInt(u32, std.mem.cutPrefix(u8, t, "0x") orelse t, 16) catch null;
    }
    pub fn has(r: Readings, comptime how: []const u8, args: anytype) bool {
        const p = r.path(how, args) orelse return false;
        return linux.errno(linux.access(p.ptr, linux.F_OK)) == .SUCCESS;
    }
    /// Where a link points to, and below only the last name of that: a device's driver, a card's device.
    pub fn target(r: Readings, comptime how: []const u8, args: anytype) ?[]const u8 {
        const p = r.path(how, args) orelse return null;
        var buf: [1024]u8 = undefined;
        const n = sys.check(linux.readlink(p.ptr, &buf, buf.len)) catch return null;
        return r.a.dupe(u8, buf[0..n]) catch null;
    }
    pub fn link(r: Readings, comptime how: []const u8, args: anytype) ?[]const u8 {
        return std.fs.path.basename(r.target(how, args) orelse return null);
    }
    /// What lies in a folder, in order: "usb2" before "usb10". Nothing when it isn't there.
    pub fn names(r: Readings, comptime how: []const u8, args: anytype) []const []const u8 {
        const p = r.path(how, args) orelse return &.{};
        const fd = sys.open(p.ptr, .{ .DIRECTORY = true, .CLOEXEC = true }, 0) catch return &.{};
        defer sys.close(fd);
        var out: std.ArrayList([]const u8) = .empty;
        var buf: [4096]u8 align(8) = undefined;
        while (true) {
            const n = sys.check(linux.getdents64(fd, &buf, buf.len)) catch break;
            if (n == 0) break;
            var at: usize = 0;
            while (at < n) {
                const e: *align(1) linux.dirent64 = @ptrCast(&buf[at]);
                const name = std.mem.sliceTo(@as([*:0]const u8, @ptrCast(&buf[at + @offsetOf(linux.dirent64, "name")])), 0);
                at += e.reclen;
                if (name[0] == '.') continue;
                out.append(r.a, r.a.dupe(u8, name) catch break) catch break;
            }
        }
        std.mem.sort([]const u8, out.items, {}, before);
        return out.items;
    }

    /// Words for the arena.
    pub fn say(r: Readings, comptime how: []const u8, args: anytype) []const u8 {
        return std.fmt.allocPrint(r.a, how, args) catch "";
    }
};

/// Names with numbers in them as people order them.
pub fn before(_: void, x: []const u8, y: []const u8) bool {
    var i: usize = 0;
    var j: usize = 0;
    while (i < x.len and j < y.len) {
        if (std.ascii.isDigit(x[i]) and std.ascii.isDigit(y[j])) {
            const a = digits(x[i..]);
            const b = digits(y[j..]);
            if (a.value != b.value) return a.value < b.value;
            i += a.len;
            j += b.len;
            continue;
        }
        if (x[i] != y[j]) return x[i] < y[j];
        i += 1;
        j += 1;
    }
    return x.len - i < y.len - j;
}
fn digits(t: []const u8) struct { value: u64, len: usize } {
    var n: usize = 0;
    var v: u64 = 0;
    while (n < t.len and std.ascii.isDigit(t[n])) : (n += 1) v = v *| 10 +| (t[n] - '0');
    return .{ .value = v, .len = n };
}

/// The value of `key` in lines such as "model name : Intel" or "ID=ryos", without quotation marks.
pub fn value(text: []const u8, between: u8, key: []const u8) ?[]const u8 {
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    while (lines.next()) |l| {
        const k, const v = std.mem.cutScalar(u8, l, between) orelse continue;
        if (!std.mem.eql(u8, std.mem.trim(u8, k, " \t"), key)) continue;
        const t = std.mem.trim(u8, v, " \t\"'\r");
        return if (t.len > 0) t else null;
    }
    return null;
}
/// The number a value begins with: "15806000 kB".
pub fn count(t: []const u8) ?u64 {
    const d = digits(t);
    return if (d.len == 0) null else d.value;
}

const testing = std.testing;
const files = zui.os.private_file;

test "files, numbers, links and folders, and nothing where there is nothing" {
    const dir = try files.testing_dir.make("ryo-readings");
    defer files.testing_dir.removeTree(dir.slice()) catch {};
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const r: Readings = .{ .a = arena.allocator(), .root = dir.slice() };
    try zui.os.sys.makePath((try sys.Path.join(&.{ dir.slice(), "sys/a10" })).slice(), 0o700);
    try zui.os.sys.makePath((try sys.Path.join(&.{ dir.slice(), "sys/a9" })).slice(), 0o700);
    try files.replace((try sys.Path.join(&.{ dir.slice(), "sys/a9/vendor" })).slice(), "0x10de\n");
    try files.replace((try sys.Path.join(&.{ dir.slice(), "sys/a9/size" })).slice(), " 42\n");
    try testing.expectEqual(0x10de, r.hex("/sys/{s}/vendor", .{"a9"}));
    try testing.expectEqual(42, r.number(u8, "/sys/a9/size", .{}));
    try testing.expectEqual(null, r.number(u8, "/sys/a9/vendor", .{}));
    try testing.expectEqual(null, r.line("/sys/none", .{}));
    try testing.expectEqual(null, r.link("/sys/a9", .{}));
    try testing.expect(r.has("/sys/a9", .{}) and !r.has("/sys/a8", .{}));
    const n = r.names("/sys", .{});
    try testing.expectEqual(2, n.len);
    try testing.expectEqualStrings("a9", n[0]);
    try testing.expectEqual(0, r.names("/none", .{}).len);
}
test "a value by its name" {
    try testing.expectEqualStrings("Intel i5", value("a\t: b\nmodel name\t: Intel i5\n", ':', "model name").?);
    try testing.expectEqualStrings("RyOS", value("NAME=\"RyOS\"\n", '=', "NAME").?);
    try testing.expectEqual(null, value("NAME=\n", '=', "NAME"));
    try testing.expectEqual(158, count("158 kB"));
    try testing.expectEqual(null, count("kB"));
}
