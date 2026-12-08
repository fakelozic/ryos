//! A wl_shm pool cut into one or two buffers of one size, for drawing on the CPU.

const std = @import("std");
const sys = @import("sys.zig");
const wire = @import("wayland/wire.zig");
const p = wire.p;
const linux = sys.linux;

/// A wl_shm pool cut into `count` buffers of one size.
pub const Shm = struct {
    memory: []align(std.heap.page_size_min) u8,
    ids: [2]u32 = .{ 0, 0 },
    busy: [2]bool = .{ false, false },
    count: usize,
    width: usize,
    height: usize,

    pub fn create(c: *wire.Conn, shm: u32, name: [*:0]const u8, w: usize, h: usize, count: usize) (wire.Error || sys.Error)!Shm {
        const bytes = w * h * 4;
        const fd = try wire.sharedMemory(name, bytes * count);
        const addr = sys.check(linux.mmap(null, bytes * count, .{ .READ = true, .WRITE = true }, .{ .TYPE = .SHARED }, fd, 0)) catch |err| {
            sys.close(fd);
            return err;
        };
        const memory = @as([*]align(std.heap.page_size_min) u8, @ptrFromInt(addr))[0 .. bytes * count];
        // The connection closes the descriptor once it is sent; the mapping stays.
        const pool = try p.wl_shm.create_pool(c, shm, @fromBackingInt(@intCast(fd)), @intCast(bytes * count));
        var out: Shm = .{ .memory = memory, .count = count, .width = w, .height = h };
        for (0..count) |i| {
            out.ids[i] = try p.wl_shm_pool.create_buffer(c, pool, @intCast(i * bytes), @intCast(w), @intCast(h), @intCast(w * 4), p.wl_shm.Format.argb8888);
        }
        try p.wl_shm_pool.destroy(c, pool);
        return out;
    }

    pub fn deinit(s: *Shm, c: *wire.Conn) void {
        for (s.ids[0..s.count]) |id| p.wl_buffer.destroy(c, id) catch {};
        _ = linux.munmap(s.memory.ptr, s.memory.len);
    }

    pub fn pixels(s: *const Shm, i: usize) []u32 {
        const bytes = s.width * s.height * 4;
        return @alignCast(std.mem.bytesAsSlice(u32, s.memory[i * bytes ..][0..bytes]));
    }

    pub fn release(s: *Shm, id: u32) void {
        for (s.ids[0..s.count], 0..) |b, i| if (b == id) {
            s.busy[i] = false;
        };
    }
};

