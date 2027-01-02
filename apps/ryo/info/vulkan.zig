//! Asks Vulkan what the graphics cards can do and writes a line for each. It runs as a program of its own
//! (`ryo-info --cards`): a driver brings 50 MB and more with it, and if it breaks, only this ends.

const std = @import("std");
const frame = @import("frame");
const graphics = @import("graphics.zig");
const line = frame.shared.line_words;

const Result = c_int;
const Handle = ?*opaque {};
const Proc = *const fn () callconv(.c) void;
const AppInfo = extern struct { s: c_int = 0, next: ?*const anyopaque = null, name: ?[*:0]const u8 = null, version: u32 = 0, engine: ?[*:0]const u8 = null, engine_version: u32 = 0, api: u32 };
const Create = extern struct { s: c_int = 1, next: ?*const anyopaque = null, flags: u32 = 0, app: *const AppInfo, layers: u32 = 0, layer_names: ?*const anyopaque = null, extensions: u32 = 0, extension_names: ?*const anyopaque = null };
const Driver = extern struct { s: c_int = 1000196000, next: ?*anyopaque = null, id: c_int = 0, name: [256]u8 = @splat(0), info: [256]u8 = @splat(0), conformance: [4]u8 = @splat(0) };
/// Of its 504 bytes of limits we need none.
const Properties = extern struct { s: c_int = 1000059001, next: ?*anyopaque, api: u32 = 0, driver: u32 = 0, vendor: u32 = 0, device: u32 = 0, kind: c_int = 0, name: [256]u8 = @splat(0), cache: [16]u8 = @splat(0), limits: [504]u8 align(8) = @splat(0), sparse: [5]u32 = @splat(0) };
const Heap = extern struct { size: u64, flags: u32 };
const Memory = extern struct { types: u32 = 0, type: [32][2]u32 = @splat(@splat(0)), heaps: u32 = 0, heap: [16]Heap = @splat(.{ .size = 0, .flags = 0 }) };
const Extension = extern struct { name: [256]u8, version: u32 };

extern "c" fn dlopen(?[*:0]const u8, c_int) ?*anyopaque;
extern "c" fn dlsym(?*anyopaque, [*:0]const u8) ?*anyopaque;

pub fn write(w: *std.Io.Writer, gpa: std.mem.Allocator) !void {
    const lib = dlopen("libvulkan.so.1", 2) orelse return line.write(w, graphics.Said{ .done = {} });
    const find: *const fn (Handle, [*:0]const u8) callconv(.c) ?Proc = @ptrCast(@alignCast(dlsym(lib, "vkGetInstanceProcAddr") orelse return));
    const create: *const fn (*const Create, ?*const anyopaque, *Handle) callconv(.c) Result = @ptrCast(find(null, "vkCreateInstance") orelse return);
    var vk: Handle = null;
    // 1.1 is where it learnt to say who wrote the driver.
    if (create(&.{ .app = &.{ .api = 1 << 22 | 1 << 12 } }, null, &vk) != 0) return line.write(w, graphics.Said{ .done = {} });
    const list: *const fn (Handle, *u32, ?[*]Handle) callconv(.c) Result = @ptrCast(find(vk, "vkEnumeratePhysicalDevices") orelse return);
    const properties: *const fn (Handle, *Properties) callconv(.c) void = @ptrCast(find(vk, "vkGetPhysicalDeviceProperties2") orelse return);
    const memory: *const fn (Handle, *Memory) callconv(.c) void = @ptrCast(find(vk, "vkGetPhysicalDeviceMemoryProperties") orelse return);
    const extensions: *const fn (Handle, ?[*:0]const u8, *u32, ?[*]Extension) callconv(.c) Result = @ptrCast(find(vk, "vkEnumerateDeviceExtensionProperties") orelse return);
    var cards: [16]Handle = undefined;
    var n: u32 = cards.len;
    _ = list(vk, &n, &cards);
    for (cards[0..n]) |card| {
        var driver: Driver = .{};
        var p: Properties = .{ .next = &driver };
        properties(card, &p);
        // One made by the processor isn't a card.
        if (p.kind == 4) continue;
        var m: Memory = .{};
        memory(card, &m);
        var own: u64 = 0;
        // A card of its own has its own memory; one in the processor only calls ours so.
        if (p.kind == 2) for (m.heap[0..@min(m.heaps, 16)]) |h| {
            if (h.flags & 1 != 0) own = @max(own, h.size);
        };
        var count: u32 = 0;
        _ = extensions(card, null, &count, null);
        const all = try gpa.alloc(Extension, count);
        defer gpa.free(all);
        _ = extensions(card, null, &count, all.ptr);
        var b: [64]u8 = undefined;
        var videos: std.Io.Writer = .fixed(&b);
        for ([_][2][]const u8{ .{ "h264", "H.264" }, .{ "h265", "HEVC" }, .{ "vp9", "VP9" }, .{ "av1", "AV1" } }) |v| for (all[0..count]) |*x| {
            const name = std.mem.sliceTo(&x.name, 0);
            if (!std.mem.eql(u8, std.mem.cutPrefix(u8, name, "VK_KHR_video_decode_") orelse continue, v[0])) continue;
            try videos.print("{s}{s}", .{ if (videos.end > 0) "," else "", v[1] });
        };
        var v: [24]u8 = undefined;
        try line.write(w, graphics.Said{ .card = .{
            .vendor = p.vendor,
            .device = p.device,
            .name = std.mem.sliceTo(&p.name, 0),
            .driver = std.mem.sliceTo(&driver.name, 0),
            .version = std.mem.sliceTo(&driver.info, 0),
            .vulkan = std.fmt.bufPrint(&v, "{d}.{d}", .{ p.api >> 22 & 0x7f, p.api >> 12 & 0x3ff }) catch unreachable,
            .memory = own,
            .videos = videos.buffered(),
        } });
    }
    try line.write(w, graphics.Said{ .done = {} });
}

test "sizes as in Vulkan's own headers" {
    try std.testing.expectEqual(536, @sizeOf(Driver));
    try std.testing.expectEqual(840, @sizeOf(Properties));
    try std.testing.expectEqual(520, @sizeOf(Memory));
    try std.testing.expectEqual(260, @sizeOf(Extension));
}
