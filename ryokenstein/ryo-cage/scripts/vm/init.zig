//! The first program in the test machine: loads drivers, borrows the host's /usr (read-only), and
//! hands over to the test script, or to systemd when the kernel was told "ryo.systemd".
//! When the script ends, the machine switches off.

const std = @import("std");
const linux = std.os.linux;

fn must(what: []const u8, rc: usize) void {
    const e = linux.errno(rc);
    if (e != .SUCCESS) std.debug.print("init: {s}: {t}\n", .{ what, e });
}

fn mount(source: [*:0]const u8, target: [*:0]const u8, kind: ?[*:0]const u8, flags: u32) void {
    _ = linux.mkdir(target, 0o755);
    must(std.mem.span(target), linux.mount(source, target, kind, flags, 0));
}

pub fn main() void {
    mount("devtmpfs", "/dev", "devtmpfs", 0);
    const console: i32 = @intCast(linux.open("/dev/console", .{ .ACCMODE = .RDWR }, 0));
    for (0..3) |fd| _ = linux.dup2(console, @intCast(fd));
    mount("proc", "/proc", "proc", 0);
    mount("sysfs", "/sys", "sysfs", 0);
    mount("debugfs", "/sys/kernel/debug", "debugfs", 0);
    // Named 0.ko, 1.ko and so on, in the order they need each other.
    for (0..10) |i| {
        const path = [_:0]u8{ '/', 'm', '/', @intCast('0' + i), '.', 'k', 'o' };
        const file = linux.open(&path, .{}, 0);
        if (linux.errno(file) != .SUCCESS) break;
        must(&path, linux.syscall3(.finit_module, file, @intFromPtr(""), 0));
    }
    mount("tmpfs", "/root", "tmpfs", 0);
    // A disk of its own (disk.sh) for a machine that sleeps.
    if (linux.errno(linux.access("/dev/vda", 0)) == .SUCCESS) {
        mount("/dev/vda", "/root/disk", "ext4", 0);
        mount("/root/disk/usr", "/root/usr", null, linux.MS.BIND);
        mount("/root/disk/out", "/root/out", null, linux.MS.BIND);
    } else {
        mount("usr", "/root/usr", "virtiofs", linux.MS.RDONLY);
        mount("out", "/root/out", "virtiofs", 0);
    }
    for ([_][2][*:0]const u8{ .{ "usr/bin", "/root/bin" }, .{ "usr/sbin", "/root/sbin" }, .{ "usr/lib", "/root/lib" }, .{ "usr/lib64", "/root/lib64" }, .{ "/run", "/root/var-run" } }) |l| _ = linux.symlink(l[0], l[1]);
    for ([_][*:0]const u8{ "/root/etc", "/root/tmp", "/root/run", "/root/var", "/root/home", "/root/mnt" }) |d| _ = linux.mkdir(d, 0o755);
    for ([_][2][*:0]const u8{ .{ "/dev", "/root/dev" }, .{ "/proc", "/root/proc" }, .{ "/sys", "/root/sys" } }) |m| {
        _ = linux.mkdir(m[1], 0o755);
        must("move", linux.mount(m[0], m[1], null, linux.MS.MOVE, 0));
    }
    must("chdir", linux.chdir("/root"));
    must("move root", linux.mount(".", "/", null, linux.MS.MOVE, 0));
    must("chroot", linux.chroot("."));
    must("chdir", linux.chdir("/"));

    var line: [4096]u8 = undefined;
    const fd: i32 = @intCast(linux.open("/proc/cmdline", .{}, 0));
    const got = linux.read(fd, &line, line.len);
    _ = linux.close(fd);
    const env = [_:null]?[*:0]const u8{ "PATH=/out/bin:/usr/bin:/usr/sbin", "HOME=/run/home", "LANG=C.UTF-8", "TERM=linux" };
    if (std.mem.find(u8, line[0..got], "ryo.systemd") != null) {
        // Its /etc first; then systemd stays the first program.
        run(&.{ "/usr/bin/bash", "/out/etc.sh", null }, &env);
        const argv = [_:null]?[*:0]const u8{"/usr/lib/systemd/systemd"};
        must("systemd", linux.execve(argv[0].?, &argv, &env));
    }
    run(&.{ "/usr/bin/bash", "/out/run.sh", null }, &env);
    linux.sync();
    _ = linux.reboot(.MAGIC1, .MAGIC2, .POWER_OFF, null);
}

fn run(argv: [*:null]const ?[*:0]const u8, env: [*:null]const ?[*:0]const u8) void {
    const pid = linux.fork();
    if (pid == 0) {
        _ = linux.setsid();
        must("exec", linux.execve(argv[0].?, argv, env));
        linux.exit(1);
    }
    var status: u32 = 0;
    // Also buries what others leave behind.
    while (true) {
        const rc = linux.wait4(-1, @ptrCast(&status), 0, null);
        if (rc == pid or linux.errno(rc) == .CHILD) return;
    }
}
