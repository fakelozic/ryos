//! Test tool: moves a virtual pointer to (x, y) in the output's logical pixels and clicks
//! (or scrolls), through zwlr_virtual_pointer_v1. For checking the panel in the nested
//! session, never for the real one.
//!
//!   ryos-click X Y            left click
//!   ryos-click X Y scroll N   move there, then scroll by N (positive = down)
//!   ryos-click X Y move       only move
//!   ryos-click X Y drag X2 Y2 press at (X, Y), move to (X2, Y2) in small steps, release
//!   ryos-click type TEXT      types TEXT (a-z, A-Z, 0-9, space, - . /) on a US keyboard
//!   ryos-click key NAME       presses one key: enter escape backspace up down tab

const std = @import("std");
const sys = @import("ryos").sys;
const wire = @import("ryos").wire;
const p = wire.p;

const btn_left = 0x110;

pub fn main(init: std.process.Init.Minimal) u8 {
    sys.environ = init.environ.block.slice;
    var args = init.args.iterate();
    _ = args.next();
    const first = args.next() orelse return usage();
    if (std.mem.eql(u8, first, "type") or std.mem.eql(u8, first, "key")) {
        const text = args.next() orelse return usage();
        keyboard(std.mem.eql(u8, first, "type"), text) catch |err| {
            sys.writeAll(2, @errorName(err)) catch {};
            sys.writeAll(2, "\n") catch {};
            return 1;
        };
        return 0;
    }
    args = init.args.iterate();
    _ = args.next();
    const x = std.fmt.parseInt(u32, args.next() orelse return usage(), 10) catch return usage();
    const y = std.fmt.parseInt(u32, args.next() orelse return usage(), 10) catch return usage();
    const what = args.next() orelse "click";
    const amount = if (args.next()) |a| std.fmt.parseInt(i32, a, 10) catch return usage() else 0;
    const y2 = if (args.next()) |a| std.fmt.parseInt(i32, a, 10) catch return usage() else 0;
    run(x, y, what, amount, y2) catch |err| {
        sys.writeAll(2, @errorName(err)) catch {};
        sys.writeAll(2, "\n") catch {};
        return 1;
    };
    return 0;
}

fn usage() u8 {
    sys.writeAll(2, "usage: ryos-click X Y [click|move|scroll N|drag X2 Y2] | type TEXT | key NAME\n") catch {};
    return 2;
}

const Collect = struct {
    seat: u32 = 0,
    seat_version: u32 = 0,
    vp: u32 = 0,
    vp_version: u32 = 0,
    vk: u32 = 0,
    output: u32 = 0,
    output_version: u32 = 0,
    output_w: i32 = 0,
    output_h: i32 = 0,
    pub const HandleError = wire.Error;
    pub fn handle(self: *Collect, m: wire.Message) wire.Error!void {
        switch (m.interface) {
            .wl_registry => switch (try m.decode(p.wl_registry)) {
                .global => |g| {
                    if (std.mem.eql(u8, g.interface, "wl_seat")) {
                        self.seat = g.name;
                        self.seat_version = g.version;
                    }
                    if (std.mem.eql(u8, g.interface, "zwp_virtual_keyboard_manager_v1")) self.vk = g.name;
                    if (std.mem.eql(u8, g.interface, "wl_output") and self.output == 0) {
                        self.output = g.name;
                        self.output_version = g.version;
                    }
                    if (std.mem.eql(u8, g.interface, "zwlr_virtual_pointer_manager_v1")) {
                        self.vp = g.name;
                        self.vp_version = g.version;
                    }
                },
                else => {},
            },
            .wl_output => switch (try m.decode(p.wl_output)) {
                .mode => |e| if (e.flags & p.wl_output.Mode.current != 0) {
                    self.output_w = e.width;
                    self.output_h = e.height;
                },
                else => {},
            },
            else => {},
        }
    }
};

fn run(x: u32, y: u32, what: []const u8, amount: i32, y2: i32) !void {
    var c: wire.Conn = undefined;
    try c.connect();
    defer c.deinit();
    const registry = try p.wl_display.get_registry(&c, 1);
    var g: Collect = .{};
    try c.roundtrip(&g);
    if (g.seat == 0 or g.vp == 0) return error.NoVirtualPointer;
    const seat = try p.wl_registry.bind(&c, registry, p.wl_seat, @min(g.seat_version, 5), g.seat);
    const manager = try p.wl_registry.bind(&c, registry, p.zwlr_virtual_pointer_manager_v1, 1, g.vp);
    const vp = try p.zwlr_virtual_pointer_manager_v1.create_virtual_pointer(&c, manager, seat);
    // Logical extent: the output's mode (the nested session runs at scale 1).
    if (g.output != 0) {
        _ = try p.wl_registry.bind(&c, registry, p.wl_output, @min(g.output_version, 2), g.output);
        try c.roundtrip(&g);
    }
    const extent_w: u32 = if (g.output_w > 0) @intCast(g.output_w) else 1280;
    const extent_h: u32 = if (g.output_h > 0) @intCast(g.output_h) else 720;
    try p.zwlr_virtual_pointer_v1.motion_absolute(&c, vp, 0, x, y, extent_w, extent_h);
    try p.zwlr_virtual_pointer_v1.frame(&c, vp);
    try c.roundtrip(&g);
    if (std.mem.eql(u8, what, "drag")) {
        // Press, then move to (amount, y2) 4 px at a time, one frame each, then release.
        const x2 = std.math.clamp(amount, 0, @as(i32, @intCast(extent_w)) - 1);
        const ty = std.math.clamp(y2, 0, @as(i32, @intCast(extent_h)) - 1);
        try p.zwlr_virtual_pointer_v1.button(&c, vp, 1, btn_left, p.wl_pointer.ButtonState.pressed);
        try p.zwlr_virtual_pointer_v1.frame(&c, vp);
        try c.roundtrip(&g);
        const fx: f32 = @floatFromInt(x);
        const fy: f32 = @floatFromInt(y);
        const dx = @as(f32, @floatFromInt(x2)) - fx;
        const dy = @as(f32, @floatFromInt(ty)) - fy;
        const steps: u32 = @max(1, @as(u32, @intFromFloat(@ceil(@max(@abs(dx), @abs(dy)) / 4))));
        var i: u32 = 1;
        while (i <= steps) : (i += 1) {
            const k = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(steps));
            const px: u32 = @intFromFloat(@round(fx + dx * k));
            const py: u32 = @intFromFloat(@round(fy + dy * k));
            try p.zwlr_virtual_pointer_v1.motion_absolute(&c, vp, 10 + i, px, py, extent_w, extent_h);
            try p.zwlr_virtual_pointer_v1.frame(&c, vp);
            try c.roundtrip(&g);
            sys.sleepNs(8 * std.time.ns_per_ms);
        }
        try p.zwlr_virtual_pointer_v1.button(&c, vp, 20 + steps, btn_left, p.wl_pointer.ButtonState.released);
        try p.zwlr_virtual_pointer_v1.frame(&c, vp);
    } else if (std.mem.eql(u8, what, "click")) {
        try p.zwlr_virtual_pointer_v1.button(&c, vp, 1, btn_left, p.wl_pointer.ButtonState.pressed);
        try p.zwlr_virtual_pointer_v1.frame(&c, vp);
        try p.zwlr_virtual_pointer_v1.button(&c, vp, 2, btn_left, p.wl_pointer.ButtonState.released);
        try p.zwlr_virtual_pointer_v1.frame(&c, vp);
    } else if (std.mem.eql(u8, what, "scroll")) {
        try p.zwlr_virtual_pointer_v1.axis(&c, vp, 1, p.wl_pointer.Axis.vertical_scroll, p.Fixed.fromInt(amount));
        try p.zwlr_virtual_pointer_v1.frame(&c, vp);
    }
    try c.roundtrip(&g);
    try p.zwlr_virtual_pointer_v1.destroy(&c, vp);
    try c.roundtrip(&g);
}

// ---- keyboard ----

const XkbNames = extern struct {
    rules: ?[*:0]const u8 = null,
    model: ?[*:0]const u8 = null,
    layout: ?[*:0]const u8 = null,
    variant: ?[*:0]const u8 = null,
    options: ?[*:0]const u8 = null,
};
extern "c" fn xkb_context_new(flags: c_int) ?*anyopaque;
extern "c" fn xkb_keymap_new_from_names(ctx: *anyopaque, names: *const XkbNames, flags: c_int) ?*anyopaque;
extern "c" fn xkb_keymap_get_as_string(km: *anyopaque, format: c_int) ?[*:0]u8;

/// Linux key codes for a US layout.
fn code(ch: u8) ?struct { key: u32, shift: bool } {
    const row1 = "qwertyuiop";
    const row2 = "asdfghjkl";
    const row3 = "zxcvbnm";
    const lower = std.ascii.toLower(ch);
    const shift = std.ascii.isUpper(ch);
    if (std.mem.indexOfScalar(u8, row1, lower)) |i| return .{ .key = 16 + @as(u32, @intCast(i)), .shift = shift };
    if (std.mem.indexOfScalar(u8, row2, lower)) |i| return .{ .key = 30 + @as(u32, @intCast(i)), .shift = shift };
    if (std.mem.indexOfScalar(u8, row3, lower)) |i| return .{ .key = 44 + @as(u32, @intCast(i)), .shift = shift };
    if (ch >= '1' and ch <= '9') return .{ .key = 2 + @as(u32, ch - '1'), .shift = false };
    return switch (ch) {
        '0' => .{ .key = 11, .shift = false },
        ' ' => .{ .key = 57, .shift = false },
        '-' => .{ .key = 12, .shift = false },
        '.' => .{ .key = 52, .shift = false },
        '/' => .{ .key = 53, .shift = false },
        else => null,
    };
}

fn named(name: []const u8) ?u32 {
    const keys = .{ .{ "enter", 28 }, .{ "escape", 1 }, .{ "backspace", 14 }, .{ "up", 103 }, .{ "down", 108 }, .{ "tab", 15 } };
    inline for (keys) |k| if (std.mem.eql(u8, name, k[0])) return k[1];
    return null;
}

fn keyboard(typing: bool, text: []const u8) !void {
    var c: wire.Conn = undefined;
    try c.connect();
    defer c.deinit();
    const registry = try p.wl_display.get_registry(&c, 1);
    var g: Collect = .{};
    try c.roundtrip(&g);
    if (g.seat == 0 or g.vk == 0) return error.NoVirtualKeyboard;
    const seat = try p.wl_registry.bind(&c, registry, p.wl_seat, @min(g.seat_version, 5), g.seat);
    const manager = try p.wl_registry.bind(&c, registry, p.zwp_virtual_keyboard_manager_v1, 1, g.vk);
    const vk = try p.zwp_virtual_keyboard_manager_v1.create_virtual_keyboard(&c, manager, seat);
    const ctx = xkb_context_new(0) orelse return error.Xkb;
    const km = xkb_keymap_new_from_names(ctx, &.{ .layout = "us" }, 0) orelse return error.Xkb;
    const map = std.mem.span(xkb_keymap_get_as_string(km, 1) orelse return error.Xkb);
    const fd = try wire.sharedMemory("ryos-click-keymap", map.len + 1);
    const addr = try sys.check(sys.linux.mmap(null, map.len + 1, .{ .READ = true, .WRITE = true }, .{ .TYPE = .SHARED }, fd, 0));
    const mem = @as([*]u8, @ptrFromInt(addr))[0 .. map.len + 1];
    @memcpy(mem[0..map.len], map);
    mem[map.len] = 0;
    try p.zwp_virtual_keyboard_v1.keymap(&c, vk, 1, @fromBackingInt(@intCast(fd)), @intCast(map.len + 1));
    try c.roundtrip(&g);
    var time: u32 = 1;
    if (typing) {
        for (text) |ch| {
            const k = code(ch) orelse return error.CantType;
            if (k.shift) try p.zwp_virtual_keyboard_v1.modifiers(&c, vk, 1, 0, 0, 0);
            try press(&c, vk, k.key, &time);
            if (k.shift) try p.zwp_virtual_keyboard_v1.modifiers(&c, vk, 0, 0, 0, 0);
        }
    } else {
        try press(&c, vk, named(text) orelse return error.UnknownKey, &time);
    }
    try c.roundtrip(&g);
    try p.zwp_virtual_keyboard_v1.destroy(&c, vk);
    try c.roundtrip(&g);
}

fn press(c: *wire.Conn, vk: u32, key: u32, time: *u32) !void {
    try p.zwp_virtual_keyboard_v1.key(c, vk, time.*, key, 1);
    time.* += 10;
    try p.zwp_virtual_keyboard_v1.key(c, vk, time.*, key, 0);
    time.* += 10;
    var g: Collect = .{};
    try c.roundtrip(&g);
}
