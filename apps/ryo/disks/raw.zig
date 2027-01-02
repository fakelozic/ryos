//! Every byte of a disk, one after the other: an image written onto it and read back, or only read, to see whether that
//! works. It goes past the memory Linux keeps files in, so what it says was really on the disk.

const std = @import("std");
const zui = @import("zui");
const frame = @import("frame");
const sys = zui.os.sys;
const linux = std.os.linux;
const Progress = frame.shared.fs.Progress;

/// Read and written at once. Less makes sticks slow, more makes the progress jump.
const piece = 4 << 20;
/// Disks only take whole blocks, from memory that begins at one.
const block = 4096;

pub const Error = error{ Stopped, OutOfMemory, Image, Disk, Full };

fn memory(n: usize) Error![]align(block) u8 {
    return std.heap.page_allocator.alignedAlloc(u8, .fromByteUnits(block), n) catch error.OutOfMemory;
}
/// As much as there is, up to the length of `into`.
fn readAt(fd: sys.fd_t, into: []u8, at: u64) !usize {
    var n: usize = 0;
    while (n < into.len) {
        const rc = linux.pread(fd, into[n..].ptr, into.len - n, @intCast(at + n));
        switch (linux.errno(rc)) {
            .SUCCESS => {},
            .INTR => continue,
            else => return error.Disk,
        }
        if (rc == 0) break;
        n += rc;
    }
    return n;
}
fn writeAt(fd: sys.fd_t, from: []const u8, at: u64) Error!void {
    var n: usize = 0;
    while (n < from.len) {
        const rc = linux.pwrite(fd, from[n..].ptr, from.len - n, @intCast(at + n));
        switch (linux.errno(rc)) {
            .SUCCESS => {},
            .INTR => continue,
            .NOSPC, .FBIG => return error.Full,
            else => return error.Disk,
        }
        if (rc == 0) return error.Full;
        n += rc;
    }
}

/// Writes all of `image`, which is `size` long, onto `disk`.
pub fn write(image: sys.fd_t, disk: sys.fd_t, size: u64, p: *Progress) Error!void {
    const buf = try memory(piece);
    defer std.heap.page_allocator.free(buf);
    p.done.store(0, .monotonic);
    p.total.store(size, .monotonic);
    var at: u64 = 0;
    while (at < size) {
        p.check() catch return error.Stopped;
        const n = readAt(image, buf[0..@min(piece, size - at)], at) catch return error.Image;
        if (n == 0) return error.Image;
        // The last block is filled with nothing.
        const whole = std.mem.alignForward(usize, n, block);
        @memset(buf[n..whole], 0);
        try writeAt(disk, buf[0..whole], at);
        at += n;
        p.done.store(at, .monotonic);
    }
    // A disk says "done" when it has it in its own memory. This asks for the rest.
    if (linux.errno(linux.fsync(disk)) != .SUCCESS) return error.Disk;
}
/// Whether `disk` begins with all of `image`.
pub fn same(image: sys.fd_t, disk: sys.fd_t, size: u64, p: *Progress) Error!bool {
    const buf = try memory(2 * piece);
    defer std.heap.page_allocator.free(buf);
    p.done.store(0, .monotonic);
    p.total.store(size, .monotonic);
    var at: u64 = 0;
    while (at < size) {
        p.check() catch return error.Stopped;
        const n = readAt(image, buf[0..@min(piece, size - at)], at) catch return error.Image;
        if (n == 0) return error.Image;
        const got = readAt(disk, buf[piece..][0..std.mem.alignForward(usize, n, block)], at) catch return false;
        if (got < n or !std.mem.eql(u8, buf[0..n], buf[piece..][0..n])) return false;
        at += n;
        p.done.store(at, .monotonic);
    }
    return true;
}
/// Reads all of it, and gives how many of its bytes couldn't be read.
pub fn read(disk: sys.fd_t, size: u64, p: *Progress) Error!u64 {
    const buf = try memory(piece);
    defer std.heap.page_allocator.free(buf);
    p.done.store(0, .monotonic);
    p.total.store(size, .monotonic);
    var lost: u64 = 0;
    var at: u64 = 0;
    while (at < size) {
        p.check() catch return error.Stopped;
        const want: usize = @intCast(@min(piece, size - at));
        if (readAt(disk, buf[0..want], at)) |n| {
            // It ends before it should.
            if (n < want) return lost + size - at - n;
        } else |_| {
            // Somewhere in here: it is looked at in small steps, and given up on when the disk isn't there any more.
            var i: usize = 0;
            var good = false;
            while (i < want) : (i += small) {
                p.check() catch return error.Stopped;
                const n = @min(small, want - i);
                if (readAt(disk, buf[0..n], at + i)) |_| good = true else |_| lost += n;
            }
            if (!good and lost > 64 << 20) return error.Disk;
        }
        at += want;
        p.done.store(at, .monotonic);
    }
    return lost;
}
const small = 64 << 10;

/// Whether a computer could start from an image: its first block ends as every such disk's does.
pub fn starts(image: sys.fd_t) bool {
    var b: [512]u8 = undefined;
    const n = readAt(image, &b, 0) catch return false;
    return n == b.len and b[510] == 0x55 and b[511] == 0xaa;
}

const t = std.testing;
fn made(name: [*:0]const u8) !sys.fd_t {
    return @intCast(try sys.check(linux.memfd_create(name, linux.MFD.CLOEXEC)));
}
test "an image is written whole and read back, its last block too, and a broken one is noticed" {
    const image = try made("image");
    defer sys.close(image);
    const disk = try made("disk");
    defer sys.close(disk);
    const size = piece + 5 * block + 123;
    const all = try t.allocator.alloc(u8, size);
    defer t.allocator.free(all);
    for (all, 0..) |*b, i| b.* = @truncate(i *% 31 >> 3);
    all[510] = 0x55;
    all[511] = 0xaa;
    try sys.writeAll(image, all);
    var p: Progress = .{};
    try write(image, disk, size, &p);
    try t.expectEqual(size, p.done.load(.monotonic));
    try t.expect(starts(image));
    try t.expect(try same(image, disk, size, &p));
    try t.expectEqual(0, try read(disk, size, &p));
    // One wrong byte, far at the end.
    try writeAt(disk, "x", size - 2);
    try t.expect(!try same(image, disk, size, &p));
    // A disk that ends before the image does.
    _ = linux.ftruncate(disk, piece);
    try t.expect(!try same(image, disk, size, &p));
    try t.expectEqual(size - piece, try read(disk, size, &p));
    // An image that got shorter meanwhile.
    try t.expectError(error.Image, write(image, disk, size + block, &p));
    p.stop.store(true, .monotonic);
    try t.expectError(error.Stopped, write(image, disk, size, &p));
    try t.expectError(error.Stopped, read(disk, piece, &p));
}
test "a disk that is full says so, and one that can't be read is no image" {
    const full: sys.fd_t = @intCast(try sys.check(linux.open("/dev/full", .{ .ACCMODE = .WRONLY, .CLOEXEC = true }, 0)));
    defer sys.close(full);
    const image = try made("image");
    defer sys.close(image);
    try sys.writeAll(image, "abc");
    var p: Progress = .{};
    try t.expectError(error.Full, write(image, full, 3, &p));
    try t.expectError(error.Image, write(full, image, 3, &p));
    try t.expect(!starts(image));
}
