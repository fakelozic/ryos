//! Shuts this process in before it reads files nobody vouches for. After `lock` it can use what it
//! has open, memory, threads of its own and the libraries under /usr. It can't write a file, start
//! a program, reach the network or another process.

const std = @import("std");
const zui = @import("zui");

const sys = zui.os.sys;
const linux = std.os.linux;

/// Fails when the kernel can't: then no file is to be read. `name` is what the process is called in lists, and
/// `most_memory` everything it may use, code and all.
pub fn lock(name: [:0]const u8, most_memory: u64) sys.Error!void {
    // Its own file is /proc/self/exe, and it would be called "exe" in lists.
    _ = linux.prctl(@backingInt(linux.PR.SET_NAME), @intFromPtr(name.ptr), 0, 0, 0);
    // Dies with the thread that started it.
    try control(.SET_PDEATHSIG, @backingInt(linux.SIG.KILL));
    // No crash dumps, and no other process of the user's may look inside.
    try control(.SET_DUMPABLE, 0);
    try control(.SET_NO_NEW_PRIVS, 1);
    const limits = [_]struct { linux.rlimit_resource, u64 }{ .{ .AS, most_memory }, .{ .FSIZE, 0 }, .{ .NOFILE, 64 } };
    for (limits) |l| _ = try sys.check(linux.setrlimit(l[0], &.{ .cur = l[1], .max = l[1] }));
    // A crash ends it at once, without std's search for a stack trace.
    for ([_]linux.SIG{ .SEGV, .BUS, .ILL, .FPE }) |s| _ = linux.sigaction(s, &.{ .handler = .{ .handler = linux.SIG.DFL }, .mask = linux.sigemptyset(), .flags = 0 }, null);
    files() catch |err| switch (sys.last) {
        // A kernel without Landlock: the filter below still keeps everything in.
        .NOSYS, .OPNOTSUPP => {},
        else => return err,
    };
    _ = try sys.check(linux.seccomp(linux.SECCOMP.SET_MODE_FILTER, 0, &Program{ .len = filter.len, .filter = &filter }));
}

fn control(what: linux.PR, value: usize) sys.Error!void {
    _ = try sys.check(linux.prctl(@backingInt(what), value, 0, 0, 0));
}

/// What librsvg and the loader read: libraries, fonts, their settings and caches.
const readable = [_][*:0]const u8{ "/usr", "/lib", "/lib64", "/etc/ld.so.cache", "/etc/fonts", "/var/cache/fontconfig" };

/// Landlock: files can be opened under `readable` only, and only to be read.
fn files() sys.Error!void {
    const read_file: u64 = 1 << 2;
    const read_folder: u64 = 1 << 3;
    // The 13 rights of its first version: running, reading, writing, making and removing.
    const handled: u64 = (1 << 13) - 1;
    const Rule = extern struct { allowed: u64 align(4), parent: linux.fd_t };
    const rules: linux.fd_t = @intCast(try sys.check(linux.syscall3(.landlock_create_ruleset, @intFromPtr(&handled), 8, 0)));
    defer sys.close(rules);
    for (readable) |path| {
        const fd = sys.open(path, .{ .PATH = true }, 0) catch continue;
        defer sys.close(fd);
        const folder = (try sys.fstat(fd)).kind == .directory;
        const rule: Rule = .{ .allowed = if (folder) read_file | read_folder else read_file, .parent = fd };
        _ = try sys.check(linux.syscall4(.landlock_add_rule, @bitCast(@as(isize, rules)), 1, @intFromPtr(&rule), 0));
    }
    _ = try sys.check(linux.syscall2(.landlock_restrict_self, @bitCast(@as(isize, rules)), 0));
}

// ── The filter: seccomp's classic BPF ──

const Line = extern struct { code: u16, yes: u8 = 0, no: u8 = 0, k: u32 };
const Program = extern struct { len: u16, filter: [*]const Line };

/// The processor as the kernel tells the filter (`std.os.linux.AUDIT` doesn't compile in Zig 0.17.1).
const arch = switch (@import("builtin").cpu.arch) {
    .x86_64 => 0xc000003e,
    .aarch64 => 0xc00000b7,
    else => @compileError("not tried on this processor"),
};

const load = 0x20;
const jump_equal = 0x15;
const jump_any = 0x45;
const end = 0x06;
const allow: Line = .{ .code = end, .k = linux.SECCOMP.RET.ALLOW };
/// As if the kernel didn't know the call: glibc then takes another way where it has one.
const refuse: Line = .{ .code = end, .k = linux.SECCOMP.RET.ERRNO | @as(u32, @backingInt(linux.E.NOSYS)) };

const filter = make: {
    @setEvalBranchQuota(10_000);
    var lines: []const Line = &.{
        .{ .code = load, .k = @offsetOf(linux.SECCOMP.data, "arch") },
        .{ .code = jump_equal, .yes = 1, .k = arch },
        refuse,
        .{ .code = load, .k = @offsetOf(linux.SECCOMP.data, "nr") },
    };
    for (allowed) |name| {
        // Not every processor has every one of them.
        if (!@hasField(linux.SYS, name)) continue;
        lines = lines ++ [_]Line{ .{ .code = jump_equal, .no = 1, .k = @backingInt(@field(linux.SYS, name)) }, allow };
    }
    // Opening, but nothing that writes or makes a file.
    const writes = @as(u32, @bitCast(linux.O{ .ACCMODE = .RDWR, .CREAT = true, .TRUNC = true })) | @as(u32, @bitCast(linux.O{ .ACCMODE = .WRONLY }));
    lines = lines ++ [_]Line{
        .{ .code = jump_equal, .no = 4, .k = @backingInt(linux.SYS.openat) },
        .{ .code = load, .k = @offsetOf(linux.SECCOMP.data, "arg2") },
        .{ .code = jump_any, .no = 1, .k = writes },
        refuse,
        allow,
        // Threads, not processes. (clone3 can't be looked into, so it is refused above.)
        .{ .code = jump_equal, .no = 3, .k = @backingInt(linux.SYS.clone) },
        .{ .code = load, .k = @offsetOf(linux.SECCOMP.data, "arg0") },
        .{ .code = jump_any, .no = 1, .k = linux.CLONE.THREAD },
        allow,
        refuse,
    };
    break :make lines[0..lines.len].*;
};

const allowed = [_][]const u8{
    // What is open already, and looking at files.
    "read",            "readv",         "pread64",      "write",             "writev",          "close",          "lseek",        "fstat",
    "newfstatat",      "fstatat64",     "statx",        "access",            "faccessat",       "faccessat2",     "readlink",     "readlinkat",
    "getdents64",      "statfs",        "fstatfs",      "fcntl",             "dup",             "poll",           "ppoll",        "recvmsg",
    "sendto",          "eventfd2",      "pipe2",
    // Memory.
           "mmap",              "munmap",          "mprotect",       "mremap",       "madvise",
    "brk",
    // Threads, time and chance.
                "futex",         "sched_yield",  "sched_getaffinity", "set_robust_list", "rseq",           "gettid",       "getpid",
    "getuid",          "geteuid",       "getgid",       "getegid",           "rt_sigaction",    "rt_sigprocmask", "rt_sigreturn", "sigaltstack",
    "restart_syscall", "clock_gettime", "clock_getres", "clock_nanosleep",   "nanosleep",       "gettimeofday",   "getrandom",    "uname",
    "sysinfo",         "exit",          "exit_group",
};
