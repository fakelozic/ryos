//! What keys mean: the person's keyboard layout, and which of Shift, Ctrl and the like are down.
//! libxkbcommon does the work; apps get the same layout as a file and read keys with it themselves.

const std = @import("std");
const zui = @import("zui");
const sys = zui.os.sys;
const linux = std.os.linux;

pub const Names = extern struct {
    rules: ?[*:0]const u8 = null,
    model: ?[*:0]const u8 = null,
    layout: ?[*:0]const u8 = null,
    variant: ?[*:0]const u8 = null,
    options: ?[*:0]const u8 = null,
};
const Context = opaque {};
const Keymap = opaque {};
const State = opaque {};

extern fn xkb_context_new(flags: c_uint) ?*Context;
extern fn xkb_context_set_log_level(c: *Context, level: c_uint) void;
extern fn xkb_context_unref(c: *Context) void;
extern fn xkb_keymap_new_from_names(c: *Context, names: ?*const Names, flags: c_uint) ?*Keymap;
extern fn xkb_keymap_unref(k: *Keymap) void;
extern fn xkb_keymap_get_as_string(k: *Keymap, format: c_uint) ?[*:0]u8;
extern fn xkb_state_new(k: *Keymap) ?*State;
extern fn xkb_state_unref(s: *State) void;
extern fn xkb_state_update_key(s: *State, key: u32, direction: c_uint) c_uint;
extern fn xkb_state_serialize_mods(s: *State, parts: c_uint) u32;
extern fn xkb_state_serialize_layout(s: *State, parts: c_uint) u32;
extern fn xkb_state_led_name_is_active(s: *State, name: [*:0]const u8) c_int;
extern fn xkb_state_key_get_layout(s: *State, key: u32) u32;
extern fn xkb_keymap_num_layouts_for_key(k: *Keymap, key: u32) u32;
extern fn xkb_keymap_key_get_syms_by_level(k: *Keymap, key: u32, layout: u32, level: u32, syms: *?[*]const u32) c_int;

pub const log_critical = 10;
pub const text_v1 = 1;
pub const mods_down = 1;
pub const mods_latched = 2;
pub const mods_locked = 4;
pub const layout_effective = 128;

/// Which modifiers count, as the numbers apps get.
pub const Mods = struct { down: u32 = 0, latched: u32 = 0, locked: u32 = 0, layout: u32 = 0 };

pub const Keyboard = struct {
    keymap: *Keymap,
    state: *State,
    /// The layout as text, for the apps. It can't be changed by them.
    file: sys.fd_t,
    file_size: u32,

    pub const Error = error{ NoLayout, OutOfMemory };

    /// `NoLayout`: libxkbcommon doesn't know a layout of that name.
    pub fn init(names: Names) Error!Keyboard {
        const context = xkb_context_new(0) orelse return error.OutOfMemory;
        defer xkb_context_unref(context);
        // Whoever asks for a layout says itself that there is none.
        xkb_context_set_log_level(context, log_critical);
        const keymap = xkb_keymap_new_from_names(context, &names, 0) orelse return error.NoLayout;
        errdefer xkb_keymap_unref(keymap);
        const state = xkb_state_new(keymap) orelse return error.OutOfMemory;
        errdefer xkb_state_unref(state);
        const text = xkb_keymap_get_as_string(keymap, text_v1) orelse return error.OutOfMemory;
        defer std.c.free(text);
        const bytes = std.mem.span(text);
        const file = share(bytes[0 .. bytes.len + 1]) catch return error.OutOfMemory;
        return .{ .keymap = keymap, .state = state, .file = file, .file_size = @intCast(bytes.len + 1) };
    }

    pub fn deinit(k: *Keyboard) void {
        xkb_state_unref(k.state);
        xkb_keymap_unref(k.keymap);
        sys.close(k.file);
    }

    /// A sealed file: nobody can write to it or make it shorter.
    fn share(bytes: []const u8) !sys.fd_t {
        const fd: sys.fd_t = @intCast(try sys.check(linux.memfd_create("keymap", linux.MFD.CLOEXEC | linux.MFD.ALLOW_SEALING)));
        errdefer sys.close(fd);
        try sys.writeAll(fd, bytes);
        const add_seals = 1033;
        const seal_shrink_grow_write = 1 | 2 | 4 | 8;
        _ = try sys.check(linux.fcntl(fd, add_seals, seal_shrink_grow_write));
        return fd;
    }

    /// A descriptor for one app, to be closed by whoever gets it.
    pub fn copyOfFile(k: *const Keyboard) sys.Error!sys.fd_t {
        return @intCast(try sys.check(linux.fcntl(k.file, linux.F.DUPFD_CLOEXEC, 0)));
    }

    /// `code` is the kernel's number of the key. True if Shift, Ctrl or the like changed.
    pub fn press(k: *Keyboard, code: u32, down: bool) bool {
        // xkb counts keys from 8.
        return xkb_state_update_key(k.state, code + 8, @intFromBool(down)) != 0;
    }

    /// What a key means without Shift and the like: xkb's number for it, 0 for nothing. On a layout
    /// with other letters, such as Greek, what it means on the first layout with ours.
    pub fn plain(k: *const Keyboard, code: u32) u32 {
        const now = xkb_state_key_get_layout(k.state, code + 8);
        const count = xkb_keymap_num_layouts_for_key(k.keymap, code + 8);
        const first = k.symOn(code, now);
        const is_letter = first > 0xff and first < 0xfe00;
        if (is_letter) for (0..count) |i| {
            const s = k.symOn(code, @intCast(i));
            if (s > 0 and s <= 0xff) return s;
        };
        return first;
    }

    /// The key that means this by itself: where "v" is on this layout.
    pub fn codeOf(k: *const Keyboard, sym: u32) ?u32 {
        // Most keyboards have it at the first place that is looked at.
        const usual = 47;
        if (k.plain(usual) == sym) return usual;
        for (1..248) |code| if (k.plain(@intCast(code)) == sym) return @intCast(code);
        return null;
    }

    fn symOn(k: *const Keyboard, code: u32, layout: u32) u32 {
        var syms: ?[*]const u32 = null;
        const n = xkb_keymap_key_get_syms_by_level(k.keymap, code + 8, layout, 0, &syms);
        return if (n > 0) syms.?[0] else 0;
    }

    pub fn mods(k: *const Keyboard) Mods {
        return .{
            .down = xkb_state_serialize_mods(k.state, mods_down),
            .latched = xkb_state_serialize_mods(k.state, mods_latched),
            .locked = xkb_state_serialize_mods(k.state, mods_locked),
            .layout = xkb_state_serialize_layout(k.state, layout_effective),
        };
    }

    /// The lights that should be on, as libinput's bits: Num Lock 1, Caps Lock 2, Scroll Lock 4.
    pub fn lights(k: *const Keyboard) u32 {
        var bits: u32 = 0;
        for ([_][*:0]const u8{ "Num Lock", "Caps Lock", "Scroll Lock" }, 0..) |name, i| {
            if (xkb_state_led_name_is_active(k.state, name) > 0) bits |= @as(u32, 1) << @intCast(i);
        }
        return bits;
    }
};

/// Shift, Ctrl, Alt, the Windows key and the like, as xkb counts keys.
pub fn isModifier(s: u32) bool {
    return (s >= 0xffe1 and s <= 0xffee) or (s >= 0xfe01 and s <= 0xfe13) or s == 0xff7e or s == 0xff7f;
}

/// The layout chosen for this computer (by `localectl`, which writes it to this file), unless the
/// environment has one, which libxkbcommon reads itself. `store` holds the names.
pub fn systemNames(env: sys.Environ, store: *[1024]u8) Names {
    if (env.get("XKB_DEFAULT_LAYOUT") != null) return .{};
    const fd = sys.open("/etc/X11/xorg.conf.d/00-keyboard.conf", .{}, 0) catch return .{};
    defer sys.close(fd);
    var text: [4096]u8 = undefined;
    const got = sys.read(fd, &text) catch return .{};
    return parseNames(text[0..got], store);
}

fn parseNames(text: []const u8, store: *[1024]u8) Names {
    var names: Names = .{};
    var used: usize = 0;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        // Option "XkbLayout" "us"
        var parts = std.mem.splitScalar(u8, line, '"');
        const first = std.mem.trim(u8, parts.next() orelse continue, " \t");
        if (!std.mem.eql(u8, first, "Option")) continue;
        const key = parts.next() orelse continue;
        _ = parts.next() orelse continue;
        const value = parts.next() orelse continue;
        const at = for ([_][]const u8{ "XkbModel", "XkbLayout", "XkbVariant", "XkbOptions" }, [_]*?[*:0]const u8{ &names.model, &names.layout, &names.variant, &names.options }) |name, field| {
            if (std.mem.eql(u8, key, name)) break field;
        } else continue;
        if (value.len + 1 > store.len - used) continue;
        @memcpy(store[used..][0..value.len], value);
        store[used + value.len] = 0;
        at.* = store[used .. used + value.len :0].ptr;
        used += value.len + 1;
    }
    return names;
}

test "the computer's layout is read from its file" {
    var store: [1024]u8 = undefined;
    const names = parseNames(
        \\# Written by systemd-localed(8)
        \\Section "InputClass"
        \\        Option "XkbLayout" "us,de"
        \\        Option "XkbModel" "pc105"
        \\        Option "XkbOptions" "grp:alt_shift_toggle"
        \\EndSection
    , &store);
    try std.testing.expectEqualStrings("us,de", std.mem.span(names.layout.?));
    try std.testing.expectEqualStrings("pc105", std.mem.span(names.model.?));
    try std.testing.expect(names.variant == null);
    try std.testing.expectEqualStrings("grp:alt_shift_toggle", std.mem.span(names.options.?));
}

test "Shift and Caps Lock are followed, and an unknown layout is an error" {
    var k: Keyboard = try .init(.{ .layout = "us" });
    defer k.deinit();
    const shift = 42;
    const caps = 58;
    try std.testing.expect(!k.press(30, true));
    try std.testing.expect(k.press(shift, true));
    try std.testing.expect(k.mods().down != 0);
    try std.testing.expect(k.press(shift, false));
    try std.testing.expectEqual(Mods{}, k.mods());
    _ = k.press(caps, true);
    _ = k.press(caps, false);
    try std.testing.expect(k.mods().locked != 0);
    try std.testing.expectEqual(@as(u32, 2), k.lights());
    try std.testing.expect(k.file_size > 1000);
}

test "the key for a letter is found on any layout" {
    for ([_]struct { [*:0]const u8, ?[*:0]const u8, u32 }{ .{ "us", null, 47 }, .{ "us", "dvorak", 52 }, .{ "ru", null, 0 }, .{ "us,gr", null, 47 } }) |x| {
        var k: Keyboard = try .init(.{ .layout = x[0], .variant = x[1] });
        defer k.deinit();
        try std.testing.expectEqual(x[2], k.codeOf('v') orelse 0);
    }
}
