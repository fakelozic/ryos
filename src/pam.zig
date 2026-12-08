//! Checking the user's password with PAM, the way the system's own login does. Used by the
//! lock screen. The password is handed to PAM's conversation once and the caller wipes its copy.
//!
//! Service: /etc/pam.d/ryos-lock when installed, else password-auth (Fedora's plain password
//! stack: pam_unix through unix_chkpwd, which works for a non-root user checking itself).

const std = @import("std");
const sys = @import("sys.zig");

const Handle = opaque {};
const Message = extern struct { style: c_int, msg: ?[*:0]const u8 };
const Response = extern struct { resp: ?[*:0]u8, retcode: c_int };
const Conv = extern struct {
    conv: *const fn (c_int, [*]?*const Message, *?[*]Response, ?*anyopaque) callconv(.c) c_int,
    data: ?*anyopaque,
};

extern "c" fn pam_start_confdir(service: [*:0]const u8, user: [*:0]const u8, conv: *const Conv, confdir: ?[*:0]const u8, handle: *?*Handle) c_int;
extern "c" fn pam_authenticate(handle: *Handle, flags: c_int) c_int;
extern "c" fn pam_end(handle: *Handle, status: c_int) c_int;
extern "c" fn calloc(n: usize, size: usize) ?*anyopaque;
extern "c" fn strdup(s: [*:0]const u8) ?[*:0]u8;
extern "c" fn getuid() u32;
extern "c" fn getenv(name: [*:0]const u8) ?[*:0]const u8;
const c_getenv = getenv;
const Passwd = extern struct { name: ?[*:0]const u8, passwd: ?[*:0]const u8, uid: u32, gid: u32, gecos: ?[*:0]const u8, dir: ?[*:0]const u8, shell: ?[*:0]const u8 };
extern "c" fn getpwuid_r(uid: u32, pwd: *Passwd, buf: [*]u8, len: usize, result: *?*Passwd) c_int;

const success = 0;
const buf_err = 5;
const conv_err = 19;
const prompt_echo_off = 1;
const prompt_echo_on = 2;

pub const Result = enum { ok, wrong, failed };

/// The user name this process runs as.
pub fn userName(out: []u8) ?[:0]const u8 {
    var pw: Passwd = undefined;
    var buf: [2048]u8 = undefined;
    var found: ?*Passwd = null;
    if (getpwuid_r(getuid(), &pw, &buf, buf.len, &found) != 0 or found == null) return null;
    const n = std.mem.span(pw.name orelse return null);
    if (n.len + 1 > out.len) return null;
    @memcpy(out[0..n.len], n);
    out[n.len] = 0;
    return out[0..n.len :0];
}

pub fn service() [*:0]const u8 {
    return if (sys.linux.access("/etc/pam.d/ryos-lock", sys.linux.F_OK) == 0) "ryos-lock" else "password-auth";
}

/// Answers PAM's prompts: the password for hidden ones, nothing else.
fn converse(count: c_int, messages: [*]?*const Message, out: *?[*]Response, data: ?*anyopaque) callconv(.c) c_int {
    if (count <= 0 or count > 32) return conv_err;
    const n: usize = @intCast(count);
    const raw = calloc(n, @sizeOf(Response)) orelse return buf_err;
    const replies: [*]Response = @ptrCast(@alignCast(raw));
    const password: [*:0]const u8 = @ptrCast(data orelse return conv_err);
    for (0..n) |i| {
        replies[i] = .{ .resp = null, .retcode = 0 };
        const m = messages[i] orelse continue;
        if (m.style == prompt_echo_off or m.style == prompt_echo_on) {
            // PAM frees what it is given, so it gets its own copy.
            replies[i].resp = strdup(password);
            if (replies[i].resp == null) return buf_err;
        }
    }
    out.* = replies;
    return success;
}

/// Checks `password` for `user`. Blocks (pam_unix waits two seconds after a wrong one).
/// `confdir` is for tests only: a folder of PAM service files instead of /etc/pam.d.
pub fn check(user: [*:0]const u8, password: [*:0]const u8, svc: [*:0]const u8, confdir: ?[*:0]const u8) Result {
    const conv: Conv = .{ .conv = converse, .data = @ptrCast(@constCast(password)) };
    var handle: ?*Handle = null;
    if (pam_start_confdir(svc, user, &conv, confdir, &handle) != success) return .failed;
    const h = handle orelse return .failed;
    const rc = pam_authenticate(h, 0);
    _ = pam_end(h, rc);
    return if (rc == success) .ok else .wrong;
}

test "PAM says yes for a permit stack and no for a deny stack, through a private folder" {
    // Never the user's real password: services from a temporary folder.
    var dir_buf: [128]u8 = undefined;
    // Tests run without main, so sys.environ is empty: ask libc.
    const home = std.mem.span(c_getenv("HOME") orelse return error.SkipZigTest);
    const dir = try std.fmt.bufPrintSentinel(&dir_buf, "{s}/.cache/ryos-pam-test", .{home}, 0);
    try sys.makePath(dir, 0o700);
    inline for (.{ .{ "yes", "auth required pam_permit.so\n" }, .{ "no", "auth required pam_deny.so\n" } }) |svc| {
        var path_buf: [192]u8 = undefined;
        const path = try std.fmt.bufPrintSentinel(&path_buf, "{s}/{s}", .{ dir, svc[0] }, 0);
        const fd = try sys.open(path, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true, .CLOEXEC = true }, 0o600);
        defer sys.close(fd);
        try sys.writeAll(fd, svc[1]);
    }
    var name_buf: [64]u8 = undefined;
    const user = userName(&name_buf) orelse return error.SkipZigTest;
    try std.testing.expectEqual(Result.ok, check(user, "anything", "yes", dir));
    try std.testing.expectEqual(Result.wrong, check(user, "anything", "no", dir));
}
