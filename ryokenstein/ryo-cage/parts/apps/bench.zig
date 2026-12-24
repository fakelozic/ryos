//! How fast the apps are known. `zig build bench-apps -Doptimize=safe`

const std = @import("std");
const zui = @import("zui");
const apps = @import("apps");
const sys = zui.os.sys;

fn per(began: u64, n: usize) u64 {
    return (sys.monoNs() - began) / n;
}

pub fn main() !void {
    const gpa = std.heap.c_allocator;
    const dirs = zui.os.private_file.testing_dir;
    const dir = try dirs.make("ryo-bench-apps");
    defer dirs.removeTree(dir.slice()) catch {};
    const at = try sys.Path.join(&.{ dir.slice(), "applications" });
    try sys.makePath(at.slice(), 0o700);
    for (0..300) |i| {
        var name: [40]u8 = undefined;
        var text: [600]u8 = undefined;
        const file = try sys.Path.join(&.{ at.slice(), try std.fmt.bufPrint(&name, "org.made.App{d}.desktop", .{i}) });
        try zui.os.private_file.replace(file.slice(), try std.fmt.bufPrint(&text, "[Desktop Entry]\nType=Application\nName=Made {d}\nGenericName=Made Up\nKeywords=one;two;three;\nIcon=made-{d}\nExec=made --number={d} %U\nStartupWMClass=Made{d}\nCategories=Utility;\n", .{ i, i, i, i }));
    }
    var line: [2][300]u8 = undefined;
    const block = [_:null]?[*:0]const u8{
        (try std.fmt.bufPrintSentinel(&line[0], "XDG_DATA_HOME={s}", .{dir.slice()}, 0)).ptr,
        (try std.fmt.bufPrintSentinel(&line[1], "XDG_DATA_DIRS={s}/none", .{dir.slice()}, 0)).ptr,
    };
    var s: apps.Apps = try .init(gpa, .{ .block = &block });
    defer s.deinit();
    var n: usize = 50;
    var began = sys.monoNs();
    for (0..n) |_| s.load();
    std.debug.print("{d} apps read from their files: {d} µs\n", .{ s.all.len, per(began, n) / 1000 });
    n = 100_000;
    began = sys.monoNs();
    for (0..n) |_| std.mem.doNotOptimizeAway(s.find("org.made.App150"));
    std.debug.print("one found by its id: {d} ns\n", .{per(began, n)});
    n = 2000;
    const me: u32 = @intCast(std.os.linux.getpid());
    began = sys.monoNs();
    for (0..n) |_| {
        const process: apps.who.Process = .look(me);
        std.mem.doNotOptimizeAway(apps.who.app(&s, "", &process, ""));
    }
    std.debug.print("which app a process is: {d} µs\n", .{per(began, n) / 1000});
}
