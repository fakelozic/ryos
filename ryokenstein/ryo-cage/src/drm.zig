//! The kernel's side of a screen: its ioctls and their structs, no libdrm. The numbers and sizes
//! are checked against the kernel's own headers by scripts/check-headers.sh.
//!
//! Words: a *connector* is a plug, a *CRTC* sends one stream of pictures to it, a *plane* is a
//! layer the card puts together by itself (the picture, and the cursor above it), a *framebuffer*
//! is a picture in the card's reach. Changes go in one *atomic commit*: all of them or none.

const std = @import("std");
const zui = @import("zui");
const sys = zui.os.sys;
const linux = std.os.linux;
const Allocator = std.mem.Allocator;

pub const Mode = extern struct {
    clock: u32,
    hdisplay: u16,
    hsync_start: u16,
    hsync_end: u16,
    htotal: u16,
    hskew: u16,
    vdisplay: u16,
    vsync_start: u16,
    vsync_end: u16,
    vtotal: u16,
    vscan: u16,
    vrefresh: u32,
    flags: u32,
    type: u32,
    name: [32]u8,

    const interlace = 1 << 4;
    const double_scan = 1 << 5;
    pub const preferred_type = 1 << 3;

    /// Pictures a second, times 1000.
    pub fn mhz(m: *const Mode) u32 {
        const total = @as(u64, m.htotal) * m.vtotal * @max(1, m.vscan);
        if (total == 0) return @max(1, m.vrefresh) * 1000;
        return @intCast(std.math.clamp((@as(u64, m.clock) * 1_000_000 + total / 2) / total, 1000, 10_000_000));
    }

    /// Whether we can use it.
    pub fn plain(m: *const Mode) bool {
        return m.flags & (interlace | double_scan) == 0 and m.hdisplay > 0 and m.vdisplay > 0;
    }
};

pub const Resources = extern struct { fbs: u64 = 0, crtcs: u64 = 0, connectors: u64 = 0, encoders: u64 = 0, count_fbs: u32 = 0, count_crtcs: u32 = 0, count_connectors: u32 = 0, count_encoders: u32 = 0, min_width: u32 = 0, max_width: u32 = 0, min_height: u32 = 0, max_height: u32 = 0 };
pub const GetConnector = extern struct { encoders: u64 = 0, modes: u64 = 0, props: u64 = 0, prop_values: u64 = 0, count_modes: u32 = 0, count_props: u32 = 0, count_encoders: u32 = 0, encoder_id: u32 = 0, connector_id: u32 = 0, connector_type: u32 = 0, connector_type_id: u32 = 0, connection: u32 = 0, mm_width: u32 = 0, mm_height: u32 = 0, subpixel: u32 = 0, pad: u32 = 0 };
pub const GetEncoder = extern struct { encoder_id: u32 = 0, encoder_type: u32 = 0, crtc_id: u32 = 0, possible_crtcs: u32 = 0, possible_clones: u32 = 0 };
pub const GetPlanes = extern struct { planes: u64 = 0, count: u32 = 0, pad: u32 = 0 };
pub const GetPlane = extern struct { plane_id: u32 = 0, crtc_id: u32 = 0, fb_id: u32 = 0, possible_crtcs: u32 = 0, gamma_size: u32 = 0, count_formats: u32 = 0, formats: u64 = 0 };
pub const GetProperties = extern struct { props: u64 = 0, values: u64 = 0, count: u32 = 0, object_id: u32 = 0, object_type: u32 = 0, pad: u32 = 0 };
pub const GetProperty = extern struct { values: u64 = 0, enums: u64 = 0, prop_id: u32 = 0, flags: u32 = 0, name: [32]u8 = @splat(0), count_values: u32 = 0, count_enums: u32 = 0 };
pub const Enum = extern struct { value: u64, name: [32]u8 };
pub const CreateDumb = extern struct { height: u32, width: u32, bpp: u32, flags: u32 = 0, handle: u32 = 0, pitch: u32 = 0, size: u64 = 0 };
pub const MapDumb = extern struct { handle: u32, pad: u32 = 0, offset: u64 = 0 };
pub const AddFb = extern struct { fb_id: u32 = 0, width: u32, height: u32, format: u32, flags: u32 = 0, handles: [4]u32, pitches: [4]u32, offsets: [4]u32 = @splat(0), modifiers: [4]u64 = @splat(0) };
pub const GetBlob = extern struct { id: u32, length: u32 = 0, data: u64 = 0 };
/// The start of what a plane's IN_FORMATS property holds.
pub const FormatBlob = extern struct { version: u32, flags: u32, count_formats: u32, formats: u32, count_modifiers: u32, modifiers: u32 };
/// `formats`: a bit for each of 64 formats from number `offset` on.
pub const FormatModifier = extern struct { formats: u64, offset: u32, pad: u32, modifier: u64 };
pub const Atomic = extern struct { flags: u32, count_objs: u32, objs: u64, count_props: u64, props: u64, values: u64, reserved: u64 = 0, user_data: u64 = 0 };
pub const CreateBlob = extern struct { data: u64, length: u32, blob_id: u32 = 0 };
pub const Cap = extern struct { capability: u64, value: u64 = 0 };
pub const Version = extern struct { major: i32 = 0, minor: i32 = 0, patch: i32 = 0, name_len: usize = 0, name: ?[*]u8 = null, date_len: usize = 0, date: ?[*]u8 = null, desc_len: usize = 0, desc: ?[*]u8 = null };
pub const Event = extern struct { type: u32, length: u32 };
pub const FlipEvent = extern struct { base: Event, user_data: u64, sec: u32, usec: u32, sequence: u32, crtc_id: u32 };

pub const request = struct {
    pub const version = rw(0x00, Version);
    pub const get_cap = rw(0x0c, Cap);
    pub const set_client_cap = linux.IOCTL.IOW('d', 0x0d, Cap);
    pub const set_master = linux.IOCTL.IO('d', 0x1e);
    pub const resources = rw(0xa0, Resources);
    pub const encoder = rw(0xa6, GetEncoder);
    pub const connector = rw(0xa7, GetConnector);
    pub const property = rw(0xaa, GetProperty);
    pub const get_blob = rw(0xac, GetBlob);
    pub const remove_fb = rw(0xaf, u32);
    pub const create_dumb = rw(0xb2, CreateDumb);
    pub const map_dumb = rw(0xb3, MapDumb);
    pub const destroy_dumb = rw(0xb4, u32);
    pub const planes = rw(0xb5, GetPlanes);
    pub const plane = rw(0xb6, GetPlane);
    pub const add_fb = rw(0xb8, AddFb);
    pub const properties = rw(0xb9, GetProperties);
    pub const atomic = rw(0xbc, Atomic);
    pub const create_blob = rw(0xbd, CreateBlob);
    pub const destroy_blob = rw(0xbe, u32);

    fn rw(comptime nr: u8, comptime T: type) u32 {
        return linux.IOCTL.IOWR('d', nr, T);
    }
};

pub const cap = struct {
    pub const dumb_buffer = 0x1;
    pub const timestamp_monotonic = 0x6;
    pub const cursor_width = 0x8;
    pub const cursor_height = 0x9;
    pub const modifiers = 0x10;
    // For the client.
    pub const universal_planes = 2;
    pub const atomic = 3;
};

pub const object = struct {
    pub const crtc = 0xcccccccc;
    pub const connector = 0xc0c0c0c0;
    pub const plane = 0xeeeeeeee;
};

pub const atomic_flag = struct {
    pub const event = 0x01;
    pub const test_only = 0x0100;
    pub const nonblock = 0x0200;
    pub const allow_modeset = 0x0400;
};

/// In `AddFb.flags`: its modifiers count.
pub const fb_modifiers = 0x2;

pub const flip_complete = 2;
pub const connected = 1;

pub const format = struct {
    pub const xrgb8888: u32 = 0x34325258;
    pub const argb8888: u32 = 0x34325241;
};

/// What an ioctl can fail with. `Busy`: a picture is still on its way. `NoAccess`: the screen
/// belongs to someone else right now (another text screen is shown).
pub const Error = error{ Busy, NoAccess, Refused, Gone, OutOfMemory };

/// The last refusal, for the log.
pub threadlocal var last: linux.E = .SUCCESS;

/// The kernel of the tests.
pub threadlocal var pretend: ?*const fn (u32, *anyopaque) Error!void = null;

pub fn call(fd: sys.fd_t, req: u32, arg: anytype) Error!void {
    if (@import("builtin").is_test) if (pretend) |answer| return answer(req, @ptrCast(@constCast(arg)));
    while (true) {
        const e = linux.errno(linux.ioctl(fd, req, @intFromPtr(arg)));
        switch (e) {
            .SUCCESS => return,
            .INTR, .AGAIN => continue,
            else => {},
        }
        last = e;
        return switch (e) {
            .BUSY => error.Busy,
            .ACCES, .PERM => error.NoAccess,
            .NODEV, .BADF => error.Gone,
            .NOMEM => error.OutOfMemory,
            else => error.Refused,
        };
    }
}

/// The numbers of one object's properties, by name.
pub const Properties = struct {
    ids: []u32,
    values: []u64,

    pub fn read(gpa: Allocator, fd: sys.fd_t, id: u32, kind: u32) Error!Properties {
        while (true) {
            var q: GetProperties = .{ .object_id = id, .object_type = kind };
            try call(fd, request.properties, &q);
            const n = q.count;
            const ids = try gpa.alloc(u32, n);
            errdefer gpa.free(ids);
            const values = try gpa.alloc(u64, n);
            errdefer gpa.free(values);
            q.props = @intFromPtr(ids.ptr);
            q.values = @intFromPtr(values.ptr);
            try call(fd, request.properties, &q);
            if (q.count == n) return .{ .ids = ids, .values = values };
            gpa.free(ids);
            gpa.free(values);
        }
    }

    pub fn deinit(p: Properties, gpa: Allocator) void {
        gpa.free(p.ids);
        gpa.free(p.values);
    }

    pub const Found = struct { id: u32, value: u64 };

    pub fn find(p: Properties, fd: sys.fd_t, name: []const u8) ?Found {
        for (p.ids, p.values) |id, value| {
            var q: GetProperty = .{ .prop_id = id };
            call(fd, request.property, &q) catch continue;
            if (std.mem.eql(u8, std.mem.sliceTo(&q.name, 0), name)) return .{ .id = id, .value = value };
        }
        return null;
    }

    /// Sets these to 0 where they are something else.
    pub fn reset(p: Properties, fd: sys.fd_t, c: *Commit, id: u32, names: []const []const u8) void {
        for (names) |name| {
            const found = p.find(fd, name) orelse continue;
            if (found.value != 0) c.set(id, found.id, 0);
        }
    }
};

/// The number an enum property uses for a name.
pub fn enumValue(gpa: Allocator, fd: sys.fd_t, prop: u32, name: []const u8) Error!?u64 {
    var q: GetProperty = .{ .prop_id = prop };
    try call(fd, request.property, &q);
    const enums = try gpa.alloc(Enum, q.count_enums);
    defer gpa.free(enums);
    q.enums = @intFromPtr(enums.ptr);
    // Only the names are wanted, not the plain values beside them.
    q.count_values = 0;
    try call(fd, request.property, &q);
    for (enums[0..@min(enums.len, q.count_enums)]) |e| {
        if (std.mem.eql(u8, std.mem.sliceTo(&e.name, 0), name)) return e.value;
    }
    return null;
}

/// What a property points at, as bytes.
pub fn readBlob(gpa: Allocator, fd: sys.fd_t, id: u32) Error![]align(8) u8 {
    var q: GetBlob = .{ .id = id };
    try call(fd, request.get_blob, &q);
    const bytes = try gpa.alignedAlloc(u8, .@"8", q.length);
    errdefer gpa.free(bytes);
    q.data = @intFromPtr(bytes.ptr);
    try call(fd, request.get_blob, &q);
    // A blob never changes, so its size is the same.
    return if (q.length == bytes.len) bytes else error.Refused;
}

/// The modifiers an IN_FORMATS blob names for one format.
pub fn modifiersOf(gpa: Allocator, blob: []align(8) const u8, fourcc: u32) error{ OutOfMemory, Refused }![]u64 {
    if (blob.len < @sizeOf(FormatBlob)) return error.Refused;
    const head: *const FormatBlob = @ptrCast(blob.ptr);
    const formats_end = @as(u64, head.formats) + @as(u64, head.count_formats) * 4;
    const modifiers_end = @as(u64, head.modifiers) + @as(u64, head.count_modifiers) * @sizeOf(FormatModifier);
    if (@max(formats_end, modifiers_end) > blob.len) return error.Refused;
    var list: std.ArrayList(u64) = .empty;
    errdefer list.deinit(gpa);
    const index = for (0..head.count_formats) |i| {
        if (std.mem.readInt(u32, blob[head.formats + i * 4 ..][0..4], .native) == fourcc) break i;
    } else return list.toOwnedSlice(gpa);
    for (0..head.count_modifiers) |i| {
        const m = std.mem.bytesToValue(FormatModifier, blob[head.modifiers + i * @sizeOf(FormatModifier) ..][0..@sizeOf(FormatModifier)]);
        if (index < m.offset or index - m.offset >= 64) continue;
        if (m.formats >> @intCast(index - m.offset) & 1 != 0) try list.append(gpa, m.modifier);
    }
    return list.toOwnedSlice(gpa);
}

test "which modifiers a layer takes for a format" {
    const gpa = std.testing.allocator;
    const Blob = extern struct { head: FormatBlob, formats: [70]u32, modifiers: [3]FormatModifier };
    var b: Blob align(8) = .{
        .head = .{ .version = 1, .flags = 0, .count_formats = 70, .formats = @offsetOf(Blob, "formats"), .count_modifiers = 3, .modifiers = @offsetOf(Blob, "modifiers") },
        .formats = undefined,
        .modifiers = .{
            .{ .formats = 0b10, .offset = 0, .pad = 0, .modifier = 7 },
            .{ .formats = 0b10, .offset = 64, .pad = 0, .modifier = 8 },
            .{ .formats = 0b11, .offset = 0, .pad = 0, .modifier = 9 },
        },
    };
    for (&b.formats, 100..) |*f, i| f.* = @intCast(i);
    for ([_]u32{ 101, 165, 164, 5 }, [_][]const u64{ &.{ 7, 9 }, &.{8}, &.{}, &.{} }) |fourcc, want| {
        const got = try modifiersOf(gpa, std.mem.asBytes(&b), fourcc);
        defer gpa.free(got);
        try std.testing.expectEqualSlices(u64, want, got);
    }
    b.head.count_modifiers = 4;
    try std.testing.expectError(error.Refused, modifiersOf(gpa, std.mem.asBytes(&b), 101));
}

/// Changes for one atomic commit. Properties of one object must be set one after the other.
pub const Commit = struct {
    objects: [max_objects]u32 = undefined,
    counts: [max_objects]u32 = undefined,
    object_count: usize = 0,
    props: [max_props]u32 = undefined,
    values: [max_props]u64 = undefined,
    prop_count: usize = 0,

    const max_objects = 128;
    const max_props = 512;

    pub fn set(c: *Commit, id: u32, prop: u32, value: u64) void {
        // No such property on this card: nothing to set.
        if (prop == 0) return;
        if (c.object_count == 0 or c.objects[c.object_count - 1] != id) {
            c.objects[c.object_count] = id;
            c.counts[c.object_count] = 0;
            c.object_count += 1;
        }
        c.props[c.prop_count] = prop;
        c.values[c.prop_count] = value;
        c.prop_count += 1;
        c.counts[c.object_count - 1] += 1;
    }

    /// Room for one more object with `props` properties.
    pub fn room(c: *const Commit, props: usize) bool {
        return c.object_count < max_objects and c.prop_count + props <= max_props;
    }

    pub fn send(c: *const Commit, fd: sys.fd_t, flags: u32) Error!void {
        var q: Atomic = .{
            .flags = flags,
            .count_objs = @intCast(c.object_count),
            .objs = @intFromPtr(&c.objects),
            .count_props = @intFromPtr(&c.counts),
            .props = @intFromPtr(&c.props),
            .values = @intFromPtr(&c.values),
        };
        return call(fd, request.atomic, &q);
    }
};

/// A picture both the processor and the screen can reach. Writing is fine, reading is very slow.
pub const Dumb = struct {
    handle: u32,
    fb: u32,
    width: u32,
    height: u32,
    /// Pixels from one row to the next.
    stride: usize,
    memory: []align(std.heap.page_size_min) u8,

    pub fn init(fd: sys.fd_t, width: u32, height: u32, fourcc: u32) Error!Dumb {
        var made: CreateDumb = .{ .width = width, .height = height, .bpp = 32 };
        try call(fd, request.create_dumb, &made);
        errdefer drop(fd, made.handle);
        if (made.pitch % 4 != 0 or made.pitch < width * 4 or made.size < @as(u64, made.pitch) * height) return error.Refused;
        var fb: AddFb = .{ .width = width, .height = height, .format = fourcc, .handles = .{ made.handle, 0, 0, 0 }, .pitches = .{ made.pitch, 0, 0, 0 } };
        try call(fd, request.add_fb, &fb);
        errdefer removeFb(fd, fb.fb_id);
        var map: MapDumb = .{ .handle = made.handle };
        try call(fd, request.map_dumb, &map);
        const at = linux.mmap(null, made.size, .{ .READ = true, .WRITE = true }, .{ .TYPE = .SHARED }, fd, @intCast(map.offset));
        if (linux.errno(at) != .SUCCESS) {
            last = linux.errno(at);
            return error.Refused;
        }
        const memory = @as([*]align(std.heap.page_size_min) u8, @ptrFromInt(at))[0..made.size];
        @memset(memory, 0);
        return .{ .handle = made.handle, .fb = fb.fb_id, .width = width, .height = height, .stride = made.pitch / 4, .memory = memory };
    }

    pub fn deinit(d: *Dumb, fd: sys.fd_t) void {
        sys.unmap(d.memory);
        removeFb(fd, d.fb);
        drop(fd, d.handle);
        d.* = undefined;
    }

    pub fn row(d: *Dumb, y: usize) []u32 {
        const pixels: []u32 = @ptrCast(d.memory[0 .. d.stride * d.height * 4]);
        return pixels[y * d.stride ..][0..d.width];
    }

    fn drop(fd: sys.fd_t, handle: u32) void {
        var h = handle;
        call(fd, request.destroy_dumb, &h) catch {};
    }
};

pub fn removeFb(fd: sys.fd_t, id: u32) void {
    var i = id;
    call(fd, request.remove_fb, &i) catch {};
}

test "refresh rates are exact" {
    var m = std.mem.zeroes(Mode);
    m.clock = 148500;
    m.htotal = 2200;
    m.vtotal = 1125;
    try std.testing.expectEqual(@as(u32, 60000), m.mhz());
    m.clock = 148352;
    try std.testing.expectEqual(@as(u32, 59940), m.mhz());
}
