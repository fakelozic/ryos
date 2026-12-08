//! The keyboard, read the way the user's layout says: wl_keyboard's keymap goes to libxkbcommon,
//! which turns key codes into keysyms and text. Also holds key repeat (Wayland leaves it to the
//! client): the held key, when it next fires, and the rate.

const std = @import("std");
const sys = @import("sys.zig");
const linux = sys.linux;

const Context = opaque {};
const Keymap = opaque {};
const State = opaque {};

extern "c" fn xkb_context_new(flags: c_int) ?*Context;
extern "c" fn xkb_context_unref(ctx: *Context) void;
extern "c" fn xkb_keymap_new_from_string(ctx: *Context, text: [*:0]const u8, format: c_int, flags: c_int) ?*Keymap;
extern "c" fn xkb_keymap_unref(km: *Keymap) void;
extern "c" fn xkb_keymap_key_repeats(km: *Keymap, key: u32) c_int;
extern "c" fn xkb_state_new(km: *Keymap) ?*State;
extern "c" fn xkb_state_unref(st: *State) void;
extern "c" fn xkb_state_update_mask(st: *State, depressed: u32, latched: u32, locked: u32, d_layout: u32, l_layout: u32, k_layout: u32) c_int;
extern "c" fn xkb_state_key_get_one_sym(st: *State, key: u32) u32;
extern "c" fn xkb_state_key_get_utf8(st: *State, key: u32, buf: [*]u8, size: usize) c_int;
extern "c" fn xkb_state_mod_name_is_active(st: *State, name: [*:0]const u8, kind: c_int) c_int;

const keymap_format_text_v1 = 1;
const state_mods_effective = 1 << 3;

/// The keysyms the shell acts on (xkbcommon-keysyms.h).
pub const sym = struct {
    pub const escape = 0xff1b;
    pub const enter = 0xff0d;
    pub const kp_enter = 0xff8d;
    pub const backspace = 0xff08;
    pub const delete = 0xffff;
    pub const tab = 0xff09;
    pub const left_tab = 0xfe20;
    pub const up = 0xff52;
    pub const down = 0xff54;
    pub const left = 0xff51;
    pub const right = 0xff53;
    pub const home = 0xff50;
    pub const end = 0xff57;
};

pub const Key = struct {
    sym: u32,
    /// What the key types, if anything printable.
    text: [8]u8 = undefined,
    text_len: usize = 0,
    ctrl: bool = false,

    pub fn typed(k: *const Key) []const u8 {
        return k.text[0..k.text_len];
    }
};

pub const Keyboard = struct {
    ctx: ?*Context = null,
    keymap: ?*Keymap = null,
    state: ?*State = null,
    /// Key repeat: the held key (Linux code) and when it fires next.
    held: ?u32 = null,
    next_repeat: u64 = 0,
    rate: u32 = 25,
    delay: u32 = 600,

    pub fn deinit(k: *Keyboard) void {
        if (k.state) |s| xkb_state_unref(s);
        if (k.keymap) |m| xkb_keymap_unref(m);
        if (k.ctx) |c| xkb_context_unref(c);
        k.* = .{};
    }

    /// wl_keyboard.keymap: reads the map the compositor sent and closes its descriptor.
    pub fn setKeymap(k: *Keyboard, fd: sys.fd_t, size: u32) void {
        defer sys.close(fd);
        if (size == 0) return;
        const addr = sys.check(linux.mmap(null, size, .{ .READ = true }, .{ .TYPE = .PRIVATE }, fd, 0)) catch return;
        defer _ = linux.munmap(@ptrFromInt(addr), size);
        const text: [*]const u8 = @ptrFromInt(addr);
        // The map is NUL-terminated within `size`; refuse one that isn't.
        if (text[size - 1] != 0) return;
        if (k.ctx == null) k.ctx = xkb_context_new(0);
        const ctx = k.ctx orelse return;
        const km = xkb_keymap_new_from_string(ctx, @ptrCast(text), keymap_format_text_v1, 0) orelse return;
        const st = xkb_state_new(km) orelse {
            xkb_keymap_unref(km);
            return;
        };
        if (k.state) |s| xkb_state_unref(s);
        if (k.keymap) |m| xkb_keymap_unref(m);
        k.keymap = km;
        k.state = st;
    }

    pub fn setModifiers(k: *Keyboard, depressed: u32, latched: u32, locked: u32, group: u32) void {
        if (k.state) |s| _ = xkb_state_update_mask(s, depressed, latched, locked, 0, 0, group);
    }

    pub fn setRepeat(k: *Keyboard, rate: i32, delay: i32) void {
        k.rate = @intCast(std.math.clamp(rate, 0, 100));
        k.delay = @intCast(std.math.clamp(delay, 0, 5000));
    }

    /// A key press or release (Linux key code). Returns the key when pressed.
    pub fn key(k: *Keyboard, code: u32, pressed: bool) ?Key {
        if (!pressed) {
            if (k.held == code) k.held = null;
            return null;
        }
        const out = k.translate(code) orelse return null;
        if (k.keymap) |m| if (k.rate > 0 and xkb_keymap_key_repeats(m, code + 8) != 0) {
            k.held = code;
            k.next_repeat = sys.monoNs() + @as(u64, k.delay) * std.time.ns_per_ms;
        };
        return out;
    }

    /// The held key again, if its repeat is due.
    pub fn repeat(k: *Keyboard) ?Key {
        const code = k.held orelse return null;
        const now = sys.monoNs();
        if (now < k.next_repeat) return null;
        k.next_repeat = now + std.time.ns_per_s / @max(k.rate, 1);
        return k.translate(code);
    }

    /// Nanoseconds until the next repeat, or null when no key is held.
    pub fn untilRepeat(k: *const Keyboard) ?u64 {
        if (k.held == null) return null;
        return k.next_repeat -| sys.monoNs();
    }

    pub fn release(k: *Keyboard) void {
        k.held = null;
    }

    fn translate(k: *Keyboard, code: u32) ?Key {
        const st = k.state orelse return null;
        const xkb_code = code + 8;
        var out: Key = .{ .sym = xkb_state_key_get_one_sym(st, xkb_code) };
        out.ctrl = xkb_state_mod_name_is_active(st, "Control", state_mods_effective) > 0;
        var buf: [16]u8 = undefined;
        const n = xkb_state_key_get_utf8(st, xkb_code, &buf, buf.len);
        if (n > 0 and n < out.text.len) {
            const len: usize = @intCast(n);
            // Only printable text: no control characters (Enter gives "\r", Escape "\x1b").
            if (buf[0] >= 0x20 and buf[0] != 0x7f) {
                @memcpy(out.text[0..len], buf[0..len]);
                out.text_len = len;
            }
        }
        return out;
    }
};

/// A line of typed text: insert at the end, delete the last character (UTF-8 aware).
pub fn Line(comptime size: usize) type {
    return struct {
        buf: [size]u8 = undefined,
        len: usize = 0,

        const Self = @This();

        pub fn text(l: *const Self) []const u8 {
            return l.buf[0..l.len];
        }

        pub fn append(l: *Self, s: []const u8) bool {
            if (l.len + s.len > size) return false;
            @memcpy(l.buf[l.len..][0..s.len], s);
            l.len += s.len;
            return true;
        }

        pub fn backspace(l: *Self) bool {
            if (l.len == 0) return false;
            var i = l.len - 1;
            while (i > 0 and l.buf[i] & 0xc0 == 0x80) i -= 1;
            l.len = i;
            return true;
        }

        /// Zeroes the bytes (a password must not linger), then empties the line.
        pub fn clear(l: *Self) void {
            std.crypto.secureZero(u8, &l.buf);
            l.len = 0;
        }

        /// Characters, not bytes: how many dots a password shows.
        pub fn count(l: *const Self) usize {
            var n: usize = 0;
            for (l.buf[0..l.len]) |b| {
                if (b & 0xc0 != 0x80) n += 1;
            }
            return n;
        }
    };
}

test "a line deletes whole characters and counts them" {
    var l: Line(16) = .{};
    try std.testing.expect(l.append("a"));
    try std.testing.expect(l.append("é"));
    try std.testing.expect(l.append("€"));
    try std.testing.expectEqual(@as(usize, 3), l.count());
    try std.testing.expect(l.backspace());
    try std.testing.expectEqualStrings("aé", l.text());
    try std.testing.expect(l.backspace());
    try std.testing.expectEqualStrings("a", l.text());
    try std.testing.expect(!l.append("0123456789abcdefg"));
    l.clear();
    try std.testing.expectEqual(@as(usize, 0), l.len);
    try std.testing.expect(!l.backspace());
}
