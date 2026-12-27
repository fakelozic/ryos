//! Phones, tablets and cameras on a USB cable. Android speaks MTP, which is no disk: nothing can be mounted by the kernel.
//! GVfs, which GNOME and Cinnamon use too, speaks it and shows the files as folders under `$XDG_RUNTIME_DIR/gvfs`, where
//! every program can open them. Reading works there as anywhere. Writing doesn't: a phone wants to know how large a file is
//! before it comes, so files go there with `gio copy`.
//!
//! Everything here waits for the phone, and belongs on a thread of its own.

const builtin = @import("builtin");
const std = @import("std");
const zui = @import("zui");
const child = @import("child.zig");
const drives = @import("drives.zig");
const fs = @import("shared").fs;

const Gpa = std.mem.Allocator;
const linux = std.os.linux;
const sys = zui.os.sys;
const cwd = linux.AT.FDCWD;

/// What a phone is called among the drives: this, and its address for GVfs, `mtp://Google_Pixel_8_…/`.
const prefix = "/phone/";
/// A folder that is taken for a phone's, for tests.
pub var made_up: []const u8 = "";

pub fn isPhone(block: []const u8) bool {
    return std.mem.startsWith(u8, block, prefix);
}
/// Whether `path` is on a phone, or anything else that GVfs shows.
pub fn on(path: []const u8) bool {
    if (builtin.is_test and made_up.len > 0 and fs.isIn(path, made_up)) return path.len > made_up.len;
    const rest = std.mem.cutPrefix(u8, path, "/run/user/") orelse return false;
    const user = std.mem.findScalar(u8, rest, '/') orelse return false;
    return std.mem.startsWith(u8, rest[user..], "/gvfs/");
}

/// The folder that has only the phones in it, which stand at the side anyway.
pub fn isRoot(path: []const u8) bool {
    var buf: [linux.PATH_MAX]u8 = undefined;
    return !on(path) and on(std.fmt.bufPrint(&buf, "{s}/x", .{path}) catch return false);
}

// ── Which there are ──

/// The kernel's news of what is plugged in, or -1.
pub fn news() linux.fd_t {
    const uevent = 15;
    const fd: linux.fd_t = @intCast(sys.check(linux.socket(linux.AF.NETLINK, linux.SOCK.DGRAM | linux.SOCK.CLOEXEC | linux.SOCK.NONBLOCK, uevent)) catch return -1);
    const address: linux.sockaddr.nl = .{ .pid = 0, .groups = 1 };
    _ = sys.check(linux.bind(fd, @ptrCast(&address), @sizeOf(linux.sockaddr.nl))) catch {
        sys.close(fd);
        return -1;
    };
    return fd;
}
/// Reads all news. True: something on USB came or went.
pub fn heard(fd: linux.fd_t) bool {
    var any = false;
    var buf: [8192]u8 = undefined;
    while (true) {
        const n = fs.ok(linux.read(fd, &buf, buf.len)) catch return any;
        if (n == 0) return any;
        any = any or isUsb(buf[0..n]);
    }
}
/// "add@/devices/…", and then its properties, each with a zero after it.
fn isUsb(text: []const u8) bool {
    const what = std.mem.sliceTo(text, '@');
    for ([_][]const u8{ "add", "remove", "bind" }) |w| {
        if (std.mem.eql(u8, w, what)) break;
    } else return false;
    var parts = std.mem.splitScalar(u8, text, 0);
    while (parts.next()) |p| if (std.mem.eql(u8, p, "SUBSYSTEM=usb")) return true;
    return false;
}

/// Whether anything on USB says that it is a phone or a camera, by what the kernel read of it. Only then is GVfs asked,
/// which starts programs of its own.
pub fn near(devices: [:0]const u8) bool {
    const dir = fs.openDir(cwd, devices, true) catch return false;
    defer fs.close(dir);
    var names: fs.Names = .{ .fd = dir };
    while (names.next() catch null) |e| {
        // "1-3:1.0" is one of the things a device can do.
        if (std.mem.findScalar(u8, e.name, ':') == null) continue;
        var buf: [3][64]u8 = undefined;
        const word = struct {
            fn of(d: linux.fd_t, name: []const u8, file: []const u8, out: *[64]u8) []const u8 {
                var path: [300]u8 = undefined;
                const z = std.fmt.bufPrintSentinel(&path, "{s}/{s}", .{ name, file }, 0) catch return "";
                const fd: linux.fd_t = @intCast(fs.ok(linux.openat(d, z, .{ .CLOEXEC = true }, 0)) catch return "");
                defer fs.close(fd);
                return std.mem.trim(u8, out[0 .. fs.ok(linux.read(fd, out, out.len)) catch 0], " \n");
            }
        }.of;
        // Still pictures, which MTP came from; and what Android calls it.
        if (std.mem.eql(u8, word(dir, e.name, "bInterfaceClass", &buf[0]), "06") and std.mem.eql(u8, word(dir, e.name, "bInterfaceSubClass", &buf[1]), "01")) return true;
        if (std.mem.eql(u8, word(dir, e.name, "interface", &buf[2]), "MTP")) return true;
    }
    return false;
}

/// Where GVfs shows what it has open.
fn folder(a: Gpa, env: sys.Environ) ![]const u8 {
    return a.print("{s}/gvfs", .{env.get("XDG_RUNTIME_DIR") orelse return error.NotFound});
}

/// The phones GVfs knows.
pub fn all(a: Gpa, env: sys.Environ, stop: *const std.atomic.Value(bool)) ![]const drives.Drive {
    const text = try child.output(a, env, stop, "gio", &.{ "mount", "-li" });
    const home = try folder(a, env);
    var out: std.ArrayList(drives.Drive) = .empty;
    var v: Volumes = .{ .lines = std.mem.splitScalar(u8, text, '\n') };
    while (v.next()) |p| {
        const path = try placeOf(a, home, p.uri) orelse continue;
        const open = if (fs.infoAt(cwd, path, 0)) |i| i.isDir() else |_| false;
        try out.append(a, .{ .block = try a.print(prefix ++ "{s}", .{p.uri}), .name = p.name, .kind = .phone, .path = if (open) path else null, .leaves = true });
    }
    return out.items;
}
/// `mtp://host/` is shown in the folder `mtp:host=host`.
fn placeOf(a: Gpa, home: []const u8, uri: []const u8) !?[:0]const u8 {
    const scheme, const rest = std.mem.cut(u8, uri, "://") orelse return null;
    const host = std.mem.trimEnd(u8, rest, "/");
    if (host.len == 0 or std.mem.findScalar(u8, host, '/') != null) return null;
    return try a.printSentinel("{s}/{s}:host={s}", .{ home, scheme, host }, 0);
}

/// Goes through what `gio mount -li` says: "Volume(0): Pixel 8", and below it what is known of it.
const Volumes = struct {
    lines: std.mem.SplitIterator(u8, .scalar),
    name: []const u8 = "",

    fn next(v: *Volumes) ?struct { name: []const u8, uri: []const u8 } {
        while (v.lines.next()) |raw| {
            const line = std.mem.trim(u8, raw, " \t");
            for ([_][]const u8{ "Volume(", "Mount(", "Drive(" }) |w| if (std.mem.startsWith(u8, line, w)) {
                const named = std.mem.cut(u8, line, "): ") orelse break;
                v.name = if (w[0] == 'V') named[1] else "";
            };
            const uri = std.mem.cutPrefix(u8, line, "activation_root=") orelse continue;
            if (v.name.len == 0) continue;
            for ([_][]const u8{ "mtp://", "gphoto2://", "afc://" }) |s| if (std.mem.startsWith(u8, uri, s)) return .{ .name = v.name, .uri = uri };
        }
        return null;
    }
};

// ── Opening and letting go ──

const Quiet = struct {
    stop: *const std.atomic.Value(bool),
    until: u64,
    fn hear(ctx: *anyopaque, _: []const u8) bool {
        const q: *Quiet = @ptrCast(@alignCast(ctx));
        return !q.stop.load(.monotonic) and sys.monoNs() < q.until;
    }
};
fn ask(a: Gpa, env: sys.Environ, progress: *const fs.Progress, args: []const []const u8) drives.Error!void {
    var z: [8][:0]const u8 = undefined;
    for (args, z[0..args.len]) |x, *o| o.* = try a.dupeSentinel(u8, x, 0);
    var q: Quiet = .{ .stop = &progress.stop, .until = sys.monoNs() + 60 * std.time.ns_per_s };
    child.run(env, "gio", z[0..args.len], .{ .ctx = &q, .hear = Quiet.hear }) catch |e| return if (progress.stop.load(.monotonic)) error.GivenUp else if (e == error.NotFound) error.NoService else error.Refused;
}

pub fn mount(a: Gpa, env: sys.Environ, block: []const u8, progress: *const fs.Progress) drives.Error![:0]const u8 {
    const uri = block[prefix.len..];
    const home = folder(a, env) catch return error.NoService;
    const path = try placeOf(a, home, uri) orelse return error.Gone;
    // It says no when it is open already, and that is as good.
    const said = ask(a, env, progress, &.{ "mount", uri });
    // It is there a moment after `gio` is done.
    for (0..20) |_| {
        if (fs.infoAt(cwd, path, 0)) |_| return path else |_| sys.sleepNs(50 * std.time.ns_per_ms);
        if (std.meta.isError(said)) break;
    }
    try said;
    return error.Refused;
}
pub fn unmount(a: Gpa, env: sys.Environ, block: []const u8, progress: *const fs.Progress) drives.Error!void {
    return ask(a, env, progress, &.{ "mount", "-u", block[prefix.len..] });
}

// ── Writing ──

/// Puts files on a phone.
pub const Writer = struct {
    a: Gpa,
    env: sys.Environ,
    work: *fs.Work,

    /// Copies what is at `path` into the folder `to`, under its name or the next free one. Returns where it is.
    pub fn copy(w: Writer, path: [:0]const u8, to: []const u8) fs.Error![:0]const u8 {
        const i = try fs.infoAt(cwd, path, 0);
        if (i.isDir() and fs.isIn(to, path)) return error.IntoItself;
        const new = try w.free(to, fs.baseName(path), i.isDir());
        w.tree(path, new) catch |err| {
            w.drop(new);
            return err;
        };
        return new;
    }
    /// The next name in `to` that nothing has. A phone would take two things of one name, or write over the first.
    pub fn free(w: Writer, to: []const u8, name: []const u8, is_folder: bool) fs.Error![:0]const u8 {
        if (!fs.goodName(name)) return error.BadName;
        var buf: [256]u8 = undefined;
        var got = try fs.joinPath(w.a, to, name);
        while (fs.exists(cwd, got)) got = try fs.joinPath(w.a, to, fs.nextName(&buf, fs.baseName(got), is_folder));
        return got;
    }
    fn drop(w: Writer, path: [:0]const u8) void {
        var p: fs.Progress = .{};
        var trouble: fs.Trouble = .{};
        var work: fs.Work = .{ .progress = &p, .trouble = &trouble, .buffer = &.{} };
        _ = w;
        fs.erase(&work, cwd, path) catch {};
    }

    fn tree(w: Writer, from: [:0]const u8, to: [:0]const u8) fs.Error!void {
        try w.work.progress.check();
        // A phone has no links: what they lead to is copied, but no folder, which may lead round in a ring.
        const own = try fs.info(cwd, from);
        const i = if (own.is(linux.S.IFLNK)) try fs.infoAt(cwd, from, 0) else own;
        if (i.is(linux.S.IFREG)) return w.file(from, to, i.size);
        if (!own.isDir()) return error.Special;
        _ = try fs.ok(linux.mkdir(to, 0o755));
        const dir = try fs.openDir(cwd, from, false);
        defer fs.close(dir);
        var names: fs.Names = .{ .fd = dir };
        while (try names.next()) |e| w.tree(try fs.joinPath(w.a, from, e.name), try fs.joinPath(w.a, to, e.name)) catch |err| {
            if (fs.Work.ends(err)) return err;
            w.work.trouble.add(e.name, err);
        };
    }
    fn file(w: Writer, from: [:0]const u8, to: [:0]const u8, size: u64) fs.Error!void {
        if (room(to)) |free_| if (size > free_) return error.NoRoom;
        const p = w.work.progress;
        var push: Push = .{ .progress = p, .before = p.done.load(.monotonic), .size = size };
        child.run(w.env, "gio", &.{ "copy", "-p", "--", from, to }, .{ .ctx = &push, .hear = Push.hear }) catch {
            try p.check();
            return error.Refused;
        };
        const i = fs.infoAt(cwd, to, 0) catch return error.Refused;
        if (i.size != size) return error.Refused;
        p.done.store(push.before + size, .monotonic);
    }
    /// Gives it another name in its folder. Not every phone can.
    pub fn rename(w: Writer, path: [:0]const u8, name: []const u8) fs.Error![:0]const u8 {
        if (!fs.goodName(name)) return error.BadName;
        const new = try fs.joinPath(w.a, fs.parentPath(path) orelse return error.Denied, name);
        if (std.mem.eql(u8, new, path)) return new;
        if (fs.exists(cwd, new) and !std.ascii.eqlIgnoreCase(new, path)) return error.Exists;
        var none: Push = .{ .progress = w.work.progress, .before = 0, .size = 0 };
        child.run(w.env, "gio", &.{ "rename", "--", path, try w.a.dupeSentinel(u8, name, 0) }, .{ .ctx = &none, .hear = Push.hear }) catch return error.Refused;
        return new;
    }
};

/// How much room there is where `path` will be; null when nobody knows.
fn room(path: []const u8) ?u64 {
    const s = @import("details.zig").spaceOf(&(std.posix.toPosixPath(fs.parentPath(path) orelse return null) catch return null)) orelse return null;
    return if (s.total == 0) null else s.free;
}

/// How far one file is: "Copied 73.7 MB out of 200.0 MB (…)", over and over in one line.
const Push = struct {
    progress: *fs.Progress,
    before: u64,
    size: u64,

    fn hear(ctx: *anyopaque, new: []const u8) bool {
        const p: *Push = @ptrCast(@alignCast(ctx));
        if (p.progress.stop.load(.monotonic)) return false;
        const last = std.mem.findLast(u8, new, "ed ") orelse return true;
        if (amount(new[last + 3 ..])) |n| if (p.size > 0) p.progress.done.store(p.before + @min(n, p.size), .monotonic);
        return true;
    }
    fn amount(s: []const u8) ?u64 {
        var end: usize = 0;
        while (end < s.len and (std.ascii.isDigit(s[end]) or s[end] == '.')) end += 1;
        const n = std.fmt.parseFloat(f64, s[0..end]) catch return null;
        // A space that doesn't break lines stands before the unit.
        const unit = std.mem.trimStart(u8, s[end..], " \xc2\xa0\xe2\x80\xaf");
        const Unit = struct { []const u8, f64 };
        for ([_]Unit{ .{ "byte", 1 }, .{ "kB", 1e3 }, .{ "MB", 1e6 }, .{ "GB", 1e9 }, .{ "TB", 1e12 } }) |u| if (std.mem.startsWith(u8, unit, u[0])) return @trunc(n * u[1]);
        return null;
    }
};

// ── Tests ──

const t = std.testing;

test "phones: what gio says of them is read, and nothing else" {
    const text =
        \\Drive(0): QEMU DVD
        \\  Type: GProxyDrive (GProxyVolumeMonitorUDisks2)
        \\  Volume(0): Backup
        \\    activation_root=file:///x
        \\Volume(0): Pixel 8
        \\  Type: GProxyVolume (GProxyVolumeMonitorMTP)
        \\  ids:
        \\   unix-device: '/dev/bus/usb/001/003'
        \\  activation_root=mtp://Google_Pixel%3A8/
        \\  can_mount=1
        \\  Mount(0): mtp -> mtp://Google_Pixel%3A8/
        \\    Type: GProxyShadowMount (GProxyVolumeMonitorMTP)
        \\Volume(1): Camera: old
        \\  activation_root=gphoto2://Canon/
        \\
    ;
    var v: Volumes = .{ .lines = std.mem.splitScalar(u8, text, '\n') };
    const first = v.next().?;
    try t.expectEqualStrings("Pixel 8", first.name);
    const second = v.next().?;
    try t.expectEqualStrings("Camera: old", second.name);
    try t.expectEqual(null, v.next());
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const path = (try placeOf(a, "/run/user/1000/gvfs", first.uri)).?;
    try t.expectEqualStrings("/run/user/1000/gvfs/mtp:host=Google_Pixel%3A8", path);
    try t.expect(on(path) and !on("/run/user/1000/gvfs") and !on("/home/gvfs/x"));
    for ([_][]const u8{ "mtp:///", "mtp:", "mtp://a/b/" }) |bad| try t.expectEqual(null, try placeOf(a, "/x", bad));
}

test "phones: how far gio is with a file" {
    for ([_]struct { []const u8, ?u64 }{ .{ "73.7\u{a0}MB out of 200.0\u{a0}MB (3 MB/s)", 73_700_000 }, .{ "12 bytes out", 12 }, .{ "1.5\u{202f}GB", 1_500_000_000 }, .{ "2.0 kB", 2000 }, .{ "x", null }, .{ "", null }, .{ "3 apples", null } }) |c| try t.expectEqual(c[1], Push.amount(c[0]));
    var p: fs.Progress = .{};
    var push: Push = .{ .progress = &p, .before = 100, .size = 1000 };
    try t.expect(Push.hear(&push, "\r\x1b[KCopied 12 bytes out of 1.0\u{a0}kB\r\x1b[KTransferred 0.5\u{a0}kB out of 1.0\u{a0}kB (9 kB/s)"));
    try t.expectEqual(600, p.done.raw);
    // More than there is can only be rounding.
    try t.expect(Push.hear(&push, "Copied 9.9\u{a0}MB"));
    try t.expectEqual(1100, p.done.raw);
    p.end();
    try t.expect(!Push.hear(&push, ""));
}

test "phones: one is near when USB has something that says so" {
    var tmp = t.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    var buf: [linux.PATH_MAX]u8 = undefined;
    const n = try tmp.dir.realPathFile(t.io, ".", &buf);
    buf[n] = 0;
    const dir = buf[0..n :0];
    try tmp.dir.createDirPath(t.io, "1-3:1.0");
    try tmp.dir.createDirPath(t.io, "1-3");
    try tmp.dir.writeFile(t.io, .{ .sub_path = "1-3:1.0/bInterfaceClass", .data = "08\n" });
    try t.expect(!near(dir) and !near("/nowhere"));
    try tmp.dir.writeFile(t.io, .{ .sub_path = "1-3:1.0/interface", .data = "MTP\n" });
    try t.expect(near(dir));
    try tmp.dir.deleteFile(t.io, "1-3:1.0/interface");
    try tmp.dir.writeFile(t.io, .{ .sub_path = "1-3:1.0/bInterfaceClass", .data = "06\n" });
    try t.expect(!near(dir));
    try tmp.dir.writeFile(t.io, .{ .sub_path = "1-3:1.0/bInterfaceSubClass", .data = "01\n" });
    try t.expect(near(dir));
}

test "phones: only news of USB counts" {
    try t.expect(isUsb("add@/devices/pci/usb1/1-3\x00ACTION=add\x00SUBSYSTEM=usb\x00"));
    try t.expect(!isUsb("change@/devices/x\x00SUBSYSTEM=usb\x00"));
    try t.expect(!isUsb("add@/devices/x\x00SUBSYSTEM=block\x00"));
    const fd = news();
    if (fd >= 0) {
        _ = heard(fd);
        sys.close(fd);
    }
}

test "phones: files go there by gio, under a free name, and never half" {
    // A made-up gio: copies at once, or does what its name says it does badly.
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [linux.PATH_MAX]u8 = undefined;
    const home = buf[0..try tmp.dir.realPathFile(t.io, ".", &buf)];
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_][]const u8{ "bin", "phone", "own/deep" }) |x| try tmp.dir.createDirPath(t.io, x);
    try tmp.dir.writeFile(t.io, .{ .sub_path = "bin/gio", .data =
        \\#!/bin/sh
        \\case $1 in
        \\copy) case $4 in *bad*) printf x > "$5"; exit 1;; *short*) printf x > "$5";; *) cp "$4" "$5";; esac;;
        \\rename) mv "$3" "$(dirname "$3")/$4";;
        \\esac
    , .flags = .{ .permissions = .executable_file } });
    for ([_][2][]const u8{ .{ "own/a.txt", "hello" }, .{ "own/deep/b.txt", "deeper" }, .{ "own/deep/bad", "never" }, .{ "short", "cut off" } }) |f| try tmp.dir.writeFile(t.io, .{ .sub_path = f[0], .data = f[1] });
    const path_var = try a.printSentinel("PATH={s}/bin:/usr/bin:/bin", .{home}, 0);
    const vars = [_:null]?[*:0]const u8{path_var};
    var p: fs.Progress = .{};
    var trouble: fs.Trouble = .{};
    var work: fs.Work = .{ .progress = &p, .trouble = &trouble, .buffer = &.{} };
    const w: Writer = .{ .a = a, .env = .{ .block = &vars }, .work = &work };
    const phone = try a.print("{s}/phone", .{home});
    const own = try a.printSentinel("{s}/own", .{home}, 0);
    try t.expectEqualStrings(try a.print("{s}/own", .{phone}), try w.copy(own, phone));
    try t.expectEqual(1, trouble.count);
    try t.expectEqualStrings("bad", trouble.name());
    try t.expectEqual(11, p.done.raw);
    try t.expectEqualStrings("deeper", try tmp.dir.readFileAlloc(t.io, "phone/own/deep/b.txt", a, .unlimited));
    // The same once more gets the next name.
    trouble = .{};
    try t.expectEqualStrings(try a.print("{s}/own (2)", .{phone}), try w.copy(own, phone));
    // One that didn't come whole is taken away again.
    try t.expectError(error.Refused, w.copy(try a.printSentinel("{s}/short", .{home}, 0), phone));
    try t.expect(!fs.exists(cwd, try a.printSentinel("{s}/short", .{phone}, 0)));
    try t.expectError(error.IntoItself, w.copy(own, try a.print("{s}/deep", .{own})));
    const one = try a.printSentinel("{s}/own/a.txt", .{phone}, 0);
    try t.expectError(error.Exists, w.rename(one, "deep"));
    try t.expect(fs.exists(cwd, try w.rename(one, "c.txt")));
    p.end();
    try t.expectError(error.Stopped, w.copy(own, phone));
}
