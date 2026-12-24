//! ryo-start: starts the parts when they are asked for, and again when they break.

const std = @import("std");
const zui = @import("zui");
const start = @import("start");
const sys = zui.os.sys;

const parts = [_]start.Part{
    .{ .name = "sound" },
    .{ .name = "tray" },
};

pub fn main(init: std.process.Init.Minimal) u8 {
    const stop = zui.os.signals.block() catch return fail("can't listen for signals");
    zui.os.signals.ignorePipe();
    // 0, 1 and 2 are taken, so that no socket of ours gets one of these numbers.
    while (true) {
        const fd = sys.open("/dev/null", .{ .ACCMODE = .RDWR }, 0) catch return fail("can't open /dev/null");
        if (fd > 2) {
            sys.close(fd);
            break;
        }
    }
    const env: sys.Environ = .of(init.environ);
    if (!start.staysWith(env)) return 0;
    var buf: [4096]u8 = undefined;
    const dir = env.folder("RYO_PARTS") orelse own: {
        const n = sys.check(std.os.linux.readlink("/proc/self/exe", &buf, buf.len)) catch return fail("can't find its own folder");
        break :own std.fs.path.dirname(buf[0..n]) orelse "/";
    };
    const own = start.ownFolder(env);
    var all: start.Start = undefined;
    // The compositor gives us a second to end, so a part gets less.
    all.init(std.heap.c_allocator, env, dir, &parts, .{ .grace = 700, .own = if (own) |*o| o.slice() else null }) catch |err| return fail(switch (err) {
        error.Taken => "it runs already",
        error.NoFolder => "XDG_RUNTIME_DIR isn't set",
        else => sys.describe(err),
    });
    defer all.deinit();
    all.run(stop) catch |err| return fail(sys.describe(err));
    return 0;
}

fn fail(why: []const u8) u8 {
    std.debug.print("ryo-start: {s}\n", .{why});
    return 1;
}
