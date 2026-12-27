//! The helper of the tests in thumbs_tests.zig: Buzz's own, but a file that begins with "test:" says
//! what is to go wrong.

const std = @import("std");
const zui = @import("zui");
const archive = @import("archive.zig");
const helper = @import("helper.zig");

const sys = zui.os.sys;
const linux = std.os.linux;

pub const std_options: std.Options = .{ .signal_stack_size = 1 << 17 };

pub fn main(init: std.process.Init.Minimal) void {
    var args = init.args.iterate();
    _ = args.skip();
    if (args.next()) |a| if (std.mem.eql(u8, a, archive.argument)) archive.serve();
    helper.serve(read);
}

fn read(file: sys.fd_t, question: *const helper.Ask, out: []u32) anyerror![2]u32 {
    var buf: [64]u8 = undefined;
    const head = buf[0..try sys.check(linux.pread(file, &buf, buf.len, 0))];
    // As an SVG, so that Buzz lets it through.
    const word = std.mem.cutPrefix(u8, head, "<svg test:") orelse return helper.picture(file, question, out);
    const is = struct {
        fn is(w: []const u8, name: []const u8) bool {
            return std.mem.startsWith(u8, w, name);
        }
    }.is;
    if (is(word, "crash")) @as(*allowzero volatile u32, @ptrFromInt(0)).* = 1;
    if (is(word, "panic")) @panic("told to");
    if (is(word, "leave")) linux.exit_group(0);
    if (is(word, "hang")) while (true) sys.sleepNs(std.time.ns_per_s);
    if (is(word, "spin")) while (true) std.atomic.spinLoopHint();
    if (is(word, "slow")) {
        sys.sleepNs(500 * std.time.ns_per_ms);
        return .{ 8, 8 };
    }
    // How many times 16 MB there are for it, none of them touched.
    if (is(word, "memory")) {
        var n: u32 = 0;
        while (n < 200) : (n += 1) _ = std.heap.page_allocator.alloc(u8, 16 << 20) catch break;
        @memset(out[0..n], 0xffffffff);
        return .{ n, 1 };
    }
    // Sizes that would read past the shared memory, or make no sense.
    if (is(word, "wide")) return .{ 60_000, 1 };
    if (is(word, "tall")) return .{ 1, 1 << 31 };
    if (is(word, "flat")) return .{ 16, 0 };
    if (is(word, "short")) say("abc");
    if (is(word, "long")) say(&@as([400]u8, @splat(1)));
    if (is(word, "empty")) say("");
    if (is(word, "old")) say(std.mem.asBytes(&[3]u32{ question.turn -% 1, 8, 8 }));
    if (is(word, "short") or is(word, "long") or is(word, "old") or is(word, "empty")) return .{ 8, 8 };
    // Pixels brighter than their alpha lets them be.
    if (is(word, "bright")) {
        @memset(out[0..64], 0x10ffffff);
        return .{ 8, 8 };
    }
    // What the cage lets through: a bit for each thing that worked.
    if (is(word, "try")) return .{ 1 + tryAll(out), 1 };
    return error.Unknown;
}

fn say(bytes: []const u8) void {
    _ = linux.sendto(0, bytes.ptr, bytes.len, linux.MSG.NOSIGNAL, null, 0);
}

fn tryAll(out: []u32) u32 {
    @memset(out[0..256], 0xff000000);
    const at = linux.AT.FDCWD;
    const none: [1:null]?[*:0]const u8 = .{null};
    const tries = [_]usize{
        linux.openat(at, "/etc/passwd", .{}, 0),
        linux.openat(at, "/proc/self/environ", .{}, 0),
        linux.openat(at, "/", .{ .DIRECTORY = true }, 0),
        linux.openat(at, "/dev/shm/buzz-test-reader", .{ .ACCMODE = .WRONLY, .CREAT = true }, 0o600),
        linux.socket(linux.AF.INET, linux.SOCK.STREAM, 0),
        linux.socket(linux.AF.UNIX, linux.SOCK.STREAM, 0),
        // Signal 0 only asks whether it may.
        linux.kill(linux.getpid(), @fromBackingInt(0)),
        linux.ptrace(linux.PTRACE.TRACEME, 0, 0, 0, 0),
        linux.unlinkat(at, "/dev/shm/buzz-test-reader", 0),
        linux.ftruncate(1, 0),
        fork(),
        linux.execve("/usr/bin/true", &none, &none),
    };
    var worked: u32 = 0;
    for (tries, 0..) |rc, i| if (linux.errno(rc) == .SUCCESS) {
        // Which one, for whoever looks at the pixels.
        out[i] = 0xffffffff;
        worked += 1;
    };
    // This one has to work: librsvg is loaded only when it is needed.
    if (linux.errno(linux.openat(at, "/usr/lib/os-release", .{}, 0)) != .SUCCESS) worked += 100;
    return worked;
}

fn fork() usize {
    const rc = linux.fork();
    if (rc == 0) linux.exit_group(0);
    return rc;
}
