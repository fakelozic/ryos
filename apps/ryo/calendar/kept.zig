//! How the calendar was left: week, month or year, and which calendars aren't shown. A line each, in a file of its own.

const std = @import("std");
const zui = @import("zui");
const sys = zui.os.sys;
const private_file = zui.os.private_file;

pub const View = enum { week, month, year };

pub const Kept = struct {
    gpa: std.mem.Allocator,
    path: ?sys.Path,
    view: View = .month,
    reminders: bool = true,
    hidden: std.ArrayList([]const u8) = .empty,

    pub fn open(gpa: std.mem.Allocator, env: sys.Environ) Kept {
        var k: Kept = .{ .gpa = gpa, .path = sys.appFolder(env, "XDG_STATE_HOME", ".local/state", "ryo-calendar/view") catch null };
        var buf: [16 << 10]u8 = undefined;
        const got = private_file.read((k.path orelse return k).z(), &buf) catch return k;
        var it = std.mem.splitScalar(u8, got, '\n');
        while (it.next()) |line| {
            const two = std.mem.cutScalar(u8, line, ' ') orelse continue;
            if (std.mem.eql(u8, two[0], "view")) k.view = std.meta.stringToEnum(View, two[1]) orelse k.view;
            if (std.mem.eql(u8, two[0], "reminders")) k.reminders = !std.mem.eql(u8, two[1], "no");
            if (std.mem.eql(u8, two[0], "hide")) k.add(two[1]);
        }
        return k;
    }
    pub fn deinit(k: *Kept) void {
        for (k.hidden.items) |x| k.gpa.free(x);
        k.hidden.deinit(k.gpa);
    }
    fn add(k: *Kept, id: []const u8) void {
        const mine = k.gpa.dupe(u8, id) catch return;
        k.hidden.append(k.gpa, mine) catch k.gpa.free(mine);
    }
    fn at(k: *const Kept, id: []const u8) ?usize {
        for (k.hidden.items, 0..) |x, i| if (std.mem.eql(u8, x, id)) return i;
        return null;
    }
    pub fn shows(k: *const Kept, id: []const u8) bool {
        return k.at(id) == null;
    }
    pub fn turn(k: *Kept, id: []const u8) void {
        if (k.at(id)) |i| k.gpa.free(k.hidden.swapRemove(i)) else k.add(id);
        k.save();
    }
    pub fn save(k: *const Kept) void {
        const p = &(k.path orelse return);
        var out: std.Io.Writer.Allocating = .init(k.gpa);
        defer out.deinit();
        out.writer.print("view {t}\nreminders {s}\n", .{ k.view, if (k.reminders) "yes" else "no" }) catch return;
        for (k.hidden.items) |x| out.writer.print("hide {s}\n", .{x}) catch return;
        sys.makePath(p.parent().?, 0o700) catch {};
        private_file.replaceQuick(p.slice(), out.written()) catch |e| std.log.warn("can't write down how the calendar was left: {t}", .{e});
    }
};
