//! Keys, mice and touchpads, through libinput: it knows the devices, and makes scrolling, tapping
//! and speeding up feel right. logind opens the devices for it (`seat.zig`).
//!
//! Which keys were pressed is never kept or written anywhere.

const std = @import("std");
const zui = @import("zui");
const sys = zui.os.sys;
const linux = std.os.linux;
const Seat = @import("seat.zig").Seat;
const Choices = @import("choices.zig").Choices;
const Scroll = @import("focus.zig").Scroll;

const Library = opaque {};
const Udev = opaque {};
const LibEvent = opaque {};
const Device = opaque {};
const KeyEvent = opaque {};
const PointerEvent = opaque {};
pub const Interface = extern struct {
    open: *const fn (path: [*:0]const u8, flags: c_int, seat: ?*anyopaque) callconv(.c) c_int,
    close: *const fn (fd: c_int, seat: ?*anyopaque) callconv(.c) void,
};

extern fn udev_new() ?*Udev;
extern fn udev_unref(u: *Udev) ?*Udev;
extern fn libinput_udev_create_context(i: *const Interface, data: ?*anyopaque, u: *Udev) ?*Library;
extern fn libinput_udev_assign_seat(l: *Library, name: [*:0]const u8) c_int;
extern fn libinput_unref(l: *Library) ?*Library;
extern fn libinput_get_fd(l: *Library) c_int;
extern fn libinput_dispatch(l: *Library) c_int;
extern fn libinput_get_event(l: *Library) ?*LibEvent;
extern fn libinput_suspend(l: *Library) void;
extern fn libinput_resume(l: *Library) c_int;
extern fn libinput_event_destroy(e: *LibEvent) void;
extern fn libinput_event_get_type(e: *LibEvent) c_uint;
extern fn libinput_event_get_device(e: *LibEvent) *Device;
extern fn libinput_event_get_keyboard_event(e: *LibEvent) *KeyEvent;
extern fn libinput_event_get_pointer_event(e: *LibEvent) *PointerEvent;
extern fn libinput_event_keyboard_get_time(e: *KeyEvent) u32;
extern fn libinput_event_keyboard_get_key(e: *KeyEvent) u32;
extern fn libinput_event_keyboard_get_key_state(e: *KeyEvent) c_uint;
extern fn libinput_event_pointer_get_time(e: *PointerEvent) u32;
extern fn libinput_event_pointer_get_dx(e: *PointerEvent) f64;
extern fn libinput_event_pointer_get_dy(e: *PointerEvent) f64;
extern fn libinput_event_pointer_get_absolute_x_transformed(e: *PointerEvent, width: u32) f64;
extern fn libinput_event_pointer_get_absolute_y_transformed(e: *PointerEvent, height: u32) f64;
extern fn libinput_event_pointer_get_button(e: *PointerEvent) u32;
extern fn libinput_event_pointer_get_button_state(e: *PointerEvent) c_uint;
extern fn libinput_event_pointer_has_axis(e: *PointerEvent, axis: c_uint) c_int;
extern fn libinput_event_pointer_get_scroll_value(e: *PointerEvent, axis: c_uint) f64;
extern fn libinput_event_pointer_get_scroll_value_v120(e: *PointerEvent, axis: c_uint) f64;
extern fn libinput_device_ref(d: *Device) *Device;
extern fn libinput_device_unref(d: *Device) ?*Device;
extern fn libinput_device_keyboard_has_key(d: *Device, code: u32) c_int;
extern fn libinput_device_led_update(d: *Device, lights: c_uint) void;
extern fn libinput_device_config_tap_get_finger_count(d: *Device) c_int;
extern fn libinput_device_config_tap_set_enabled(d: *Device, on: c_uint) c_uint;
extern fn libinput_device_config_scroll_set_natural_scroll_enabled(d: *Device, on: c_int) c_uint;
extern fn libinput_device_config_accel_set_profile(d: *Device, profile: c_uint) c_uint;
extern fn libinput_device_config_accel_set_speed(d: *Device, speed: f64) c_uint;
extern fn libinput_device_config_accel_get_profile(d: *Device) c_uint;
extern fn libinput_device_config_left_handed_set(d: *Device, on: c_int) c_uint;
extern fn libinput_device_config_dwt_set_enabled(d: *Device, on: c_uint) c_uint;
extern fn libinput_device_config_scroll_get_natural_scroll_enabled(d: *Device) c_int;

/// libinput's numbers. `scripts/check-headers.sh` compares them with its header.
pub const kind = struct {
    pub const device_added = 1;
    pub const device_removed = 2;
    pub const key = 300;
    pub const motion = 400;
    pub const motion_absolute = 401;
    pub const button = 402;
    pub const scroll_wheel = 404;
    pub const scroll_finger = 405;
    pub const scroll_continuous = 406;
};
pub const axis_down = 0;
pub const axis_sideways = 1;
pub const pressed = 1;
pub const constant_speed = 1;
pub const quicker_when_fast = 2;

pub const key_backspace = 14;
const key_left_ctrl = 29;
const key_left_alt = 56;
const key_right_ctrl = 97;
pub const key_right_alt = 100;

/// Times are milliseconds of the monotonic clock.
pub const Event = union(enum) {
    quit,
    /// Ctrl+Alt+F1 to F12.
    text_screen: u32,
    /// The mouse moved, in units.
    move: struct { time: u32, by: [2]f64 },
    /// A tablet (virtual machines have one): a place from 0 to 1.
    place: struct { time: u32, at: [2]f64 },
    /// The kernel's numbers for keys and buttons.
    key: struct { time: u32, code: u32, down: bool },
    button: struct { time: u32, code: u32, down: bool },
    scroll: struct { time: u32, how: Scroll },
};

/// Which of the keys that matter are down.
pub const Held = struct {
    ctrl: u2 = 0,
    alt: u2 = 0,

    /// An event if this key is for us and not for the apps.
    pub fn key(h: *Held, code: u32, down: bool) ?Event {
        switch (code) {
            key_left_ctrl => set(&h.ctrl, 1, down),
            key_right_ctrl => set(&h.ctrl, 2, down),
            key_left_alt => set(&h.alt, 1, down),
            key_right_alt => set(&h.alt, 2, down),
            else => if (down and h.ctrl != 0 and h.alt != 0) return switch (code) {
                key_backspace => .quit,
                59...68 => .{ .text_screen = code - 58 },
                87, 88 => .{ .text_screen = code - 76 },
                else => null,
            },
        }
        return null;
    }

    fn set(bits: *u2, bit: u2, on: bool) void {
        bits.* = if (on) bits.* | bit else bits.* & ~bit;
    }
};

pub const Input = struct {
    library: *Library,
    devices: [max]*Device = undefined,
    count: usize = 0,
    held: Held = .{},
    /// The lights on every keyboard, as `Keyboard.lights` has them.
    lights: u32 = 0,
    mouse: Choices.Mouse = .{},
    touchpad: Choices.Touchpad = .{},

    const max = 64;
    const files: Interface = .{ .open = open, .close = close };

    /// Opens every keyboard, mouse and touchpad there is, now and when one is plugged in later.
    /// `seat` must stay where it is.
    pub fn init(in: *Input, seat: *Seat) error{Failed}!void {
        const udev = udev_new() orelse return error.Failed;
        defer _ = udev_unref(udev);
        const library = libinput_udev_create_context(&files, seat, udev) orelse return error.Failed;
        in.* = .{ .library = library };
        errdefer in.deinit();
        if (libinput_udev_assign_seat(library, "seat0") != 0) return error.Failed;
        // So the devices are known at once.
        in.read({});
    }

    pub fn deinit(in: *Input) void {
        for (in.devices[0..in.count]) |d| _ = libinput_device_unref(d);
        in.count = 0;
        _ = libinput_unref(in.library);
    }

    fn open(path: [*:0]const u8, _: c_int, data: ?*anyopaque) callconv(.c) c_int {
        const seat: *Seat = @ptrCast(@alignCast(data.?));
        const device = seat.open(path) catch return -@as(c_int, @backingInt(linux.E.ACCES));
        return device.fd;
    }

    fn close(fd: c_int, data: ?*anyopaque) callconv(.c) void {
        const seat: *Seat = @ptrCast(@alignCast(data.?));
        seat.release(seat.which(fd));
    }

    /// What to wait for. It stays the same.
    pub fn poll(in: *const Input) sys.fd_t {
        return libinput_get_fd(in.library);
    }

    /// Whether somebody can press the keys that leave.
    pub fn hasKeyboard(in: *const Input) bool {
        for (in.devices[0..in.count]) |d| if (libinput_device_keyboard_has_key(d, key_backspace) > 0) return true;
        return false;
    }

    /// Another text screen is shown: gives all devices back.
    pub fn pause(in: *Input) void {
        // Keys let go while we are away send nothing.
        in.held = .{};
        libinput_suspend(in.library);
        in.read({});
    }

    pub fn goOn(in: *Input) void {
        // What fails is tried again when a device is plugged in; there is nothing better to do.
        _ = libinput_resume(in.library);
        in.read({});
    }

    pub fn setLights(in: *Input, lights: u32) void {
        if (lights == in.lights) return;
        in.lights = lights;
        for (in.devices[0..in.count]) |d| libinput_device_led_update(d, lights);
    }

    /// Hands what happened to `sink.input(event)`. With `{}` for a sink only the devices count.
    pub fn read(in: *Input, sink: anytype) void {
        _ = libinput_dispatch(in.library);
        while (libinput_get_event(in.library)) |e| {
            defer libinput_event_destroy(e);
            const device = libinput_event_get_device(e);
            switch (libinput_event_get_type(e)) {
                kind.device_added => in.added(device),
                kind.device_removed => in.removed(device),
                else => |t| if (@TypeOf(sink) != void) {
                    if (in.translate(e, t, device)) |event| sink.input(event);
                },
            }
        }
    }

    /// How the mouse and the touchpad behave from now on.
    pub fn choose(in: *Input, c: *const Choices) void {
        if (std.meta.eql(in.mouse, c.mouse) and std.meta.eql(in.touchpad, c.touchpad)) return;
        in.mouse = c.mouse;
        in.touchpad = c.touchpad;
        for (in.devices[0..in.count]) |d| in.teach(d);
    }

    /// What a device can't do it refuses, and nothing is lost.
    fn teach(in: *const Input, d: *Device) void {
        const m = &in.mouse;
        if (libinput_device_config_tap_get_finger_count(d) > 0) {
            // A touchpad: the page follows the fingers, always.
            _ = libinput_device_config_tap_set_enabled(d, @intFromBool(in.touchpad.tap));
            _ = libinput_device_config_dwt_set_enabled(d, @intFromBool(in.touchpad.typing));
            _ = libinput_device_config_scroll_set_natural_scroll_enabled(d, 1);
            _ = libinput_device_config_accel_set_speed(d, m.wish());
            return;
        }
        _ = libinput_device_config_left_handed_set(d, @intFromBool(m.main == .right));
        _ = libinput_device_config_scroll_set_natural_scroll_enabled(d, @intFromBool(m.natural));
        // At a constant speed a mouse goes as far as the hand does; how far that is, `steps` says.
        _ = libinput_device_config_accel_set_profile(d, if (m.constant) constant_speed else quicker_when_fast);
        _ = libinput_device_config_accel_set_speed(d, if (m.constant) 0 else m.wish());
    }

    /// How much further the pointer goes than the device says.
    fn steps(in: *const Input, d: *Device) f64 {
        return if (in.mouse.constant and libinput_device_config_accel_get_profile(d) == constant_speed) in.mouse.factor() else 1;
    }

    fn added(in: *Input, d: *Device) void {
        in.teach(d);
        libinput_device_led_update(d, in.lights);
        if (in.count == max) return;
        in.devices[in.count] = libinput_device_ref(d);
        in.count += 1;
    }

    fn removed(in: *Input, d: *Device) void {
        const i = std.mem.findScalar(*Device, in.devices[0..in.count], d) orelse return;
        _ = libinput_device_unref(d);
        in.count -= 1;
        in.devices[i] = in.devices[in.count];
    }

    fn translate(in: *Input, e: *LibEvent, t: c_uint, device: *Device) ?Event {
        if (t == kind.key) {
            const k = libinput_event_get_keyboard_event(e);
            const code = libinput_event_keyboard_get_key(k);
            const down = libinput_event_keyboard_get_key_state(k) == pressed;
            return in.held.key(code, down) orelse .{ .key = .{ .time = libinput_event_keyboard_get_time(k), .code = code, .down = down } };
        }
        if (t < kind.motion or t > kind.scroll_continuous) return null;
        const p = libinput_event_get_pointer_event(e);
        const time = libinput_event_pointer_get_time(p);
        return switch (t) {
            kind.motion => far: {
                const k = in.steps(device);
                break :far .{ .move = .{ .time = time, .by = .{ libinput_event_pointer_get_dx(p) * k, libinput_event_pointer_get_dy(p) * k } } };
            },
            kind.motion_absolute => .{ .place = .{ .time = time, .at = .{
                libinput_event_pointer_get_absolute_x_transformed(p, 1),
                libinput_event_pointer_get_absolute_y_transformed(p, 1),
            } } },
            kind.button => .{ .button = .{ .time = time, .code = libinput_event_pointer_get_button(p), .down = libinput_event_pointer_get_button_state(p) == pressed } },
            kind.scroll_wheel, kind.scroll_finger, kind.scroll_continuous => in.scrolled(p, t, time, device),
            else => null,
        };
    }

    fn scrolled(in: *const Input, p: *PointerEvent, t: c_uint, time: u32, device: *Device) Event {
        var how: Scroll = .{ .source = switch (t) {
            kind.scroll_wheel => .wheel,
            kind.scroll_finger => .finger,
            else => .continuous,
        } };
        const k = in.mouse.turns();
        for (&how.axes, [_]c_uint{ axis_sideways, axis_down }) |*axis, number| {
            if (libinput_event_pointer_has_axis(p, number) == 0) continue;
            axis.* = .{
                .value = libinput_event_pointer_get_scroll_value(p, number) * k,
                .v120 = if (t == kind.scroll_wheel) std.math.lossyCast(i32, @round(libinput_event_pointer_get_scroll_value_v120(p, number) * k)) else 0,
                .inverted = libinput_device_config_scroll_get_natural_scroll_enabled(device) != 0,
            };
        }
        return .{ .scroll = .{ .time = time, .how = how } };
    }
};

test "only the whole combination counts, with either Ctrl and either Alt" {
    var h: Held = .{};
    try std.testing.expect(h.key(key_backspace, true) == null);
    try std.testing.expect(h.key(key_left_ctrl, true) == null);
    try std.testing.expect(h.key(key_backspace, true) == null);
    try std.testing.expect(h.key(key_right_alt, true) == null);
    try std.testing.expect(h.key(key_backspace, true).? == .quit);
    try std.testing.expect(h.key(key_backspace, false) == null);
    try std.testing.expectEqual(@as(u32, 3), h.key(61, true).?.text_screen);
    try std.testing.expectEqual(@as(u32, 11), h.key(87, true).?.text_screen);
    try std.testing.expect(h.key(key_right_alt, false) == null);
    try std.testing.expect(h.key(key_backspace, true) == null);
}
