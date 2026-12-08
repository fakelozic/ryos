//! `ryos lock`: the lock screen (prototype `.lock`): the wallpaper blurred under the theme's
//! glass, a big clock, the date, and a frosted field for the password.
//!
//! It locks through ext-session-lock-v1, so the compositor guarantees the safety part: nothing
//! else is drawn or gets input while locked, and if this program dies the session stays locked
//! (Hyprland then shows its own notice; `ryos lock` again takes over, see hyprland.lua).
//! The password is checked with PAM on a second thread, then wiped.

const std = @import("std");
const sys = @import("sys.zig");
const wire = @import("wayland/wire.zig");
const draw = @import("draw.zig");
const font = @import("font.zig");
const theme = @import("theme.zig");
const ui = @import("ui.zig");
const kbd = @import("kbd.zig");
const pam = @import("pam.zig");
const config = @import("config.zig");
const image = @import("image.zig");
const wallgen = @import("wallgen.zig");
const clock = @import("clock.zig");
const Shm = @import("shm.zig").Shm;

const p = wire.p;
const linux = sys.linux;

pub const Error = wire.Error || sys.Error || error{ Missing, NoSessionLock, NotLocked, OutOfMemory, BadFont, Closed };

const max_outputs = 8;

const Output = struct {
    global: u32 = 0,
    output: u32 = 0,
    surface: u32 = 0,
    lock_surface: u32 = 0,
    size: [2]u32 = .{ 0, 0 },
    shm: ?Shm = null,
    /// The blurred wallpaper at this size, drawn once.
    bg: []u32 = &.{},
    dirty: bool = false,
};

const State = enum { typing, checking, wrong };

/// What the PAM thread tells the main loop.
const Check = struct {
    secret: [257]u8 = @splat(0),
    user: [64]u8 = undefined,
    user_z: [:0]const u8 = "",
    result: std.atomic.Value(u8) = .init(0),
    pipe: [2]sys.fd_t = .{ -1, -1 },

    fn run(c: *Check) void {
        const r = pam.check(c.user_z, @ptrCast(&c.secret), pam.service(), null);
        std.crypto.secureZero(u8, &c.secret);
        c.result.store(@intFromEnum(r) + 1, .release);
        _ = linux.write(c.pipe[1], "x", 1);
    }
};

const Lock = struct {
    conn: wire.Conn = undefined,
    registry: u32 = 0,
    compositor: u32 = 0,
    shm: u32 = 0,
    seat: u32 = 0,
    manager: u32 = 0,
    lock: u32 = 0,
    keyboard: u32 = 0,
    pointer: u32 = 0,
    cursor_shapes: u32 = 0,
    cursor: u32 = 0,
    locked: bool = false,
    finished: bool = false,
    unlocked: bool = false,

    outputs: [max_outputs]Output = @splat(.{}),
    keys: kbd.Keyboard = .{},
    password: kbd.Line(256) = .{},
    state: State = .typing,
    fonts: ui.Fonts,
    t: *const theme.Theme,
    check: Check = .{},
    thread: ?std.Thread = null,
    minute: i64 = -1,
    mask: []f32 = &.{},
    acc: []f32 = &.{},

    pub const HandleError = Error;

    pub fn handle(self: *Lock, m: wire.Message) Error!void {
        const c = &self.conn;
        switch (m.interface) {
            .wl_registry => switch (try m.decode(p.wl_registry)) {
                .global => |g| if (std.mem.eql(u8, g.interface, "wl_output")) try self.addOutput(g.name, g.version),
                .global_remove => |g| for (&self.outputs) |*o| if (o.global == g.name) self.removeOutput(o),
            },
            .ext_session_lock_v1 => switch (try m.decode(p.ext_session_lock_v1)) {
                .locked => self.locked = true,
                .finished => self.finished = true,
            },
            .ext_session_lock_surface_v1 => switch (try m.decode(p.ext_session_lock_surface_v1)) {
                .configure => |e| {
                    try p.ext_session_lock_surface_v1.ack_configure(c, m.id, e.serial);
                    for (&self.outputs) |*o| if (o.lock_surface == m.id) {
                        if (o.size[0] != e.width or o.size[1] != e.height) {
                            o.size = .{ e.width, e.height };
                            freeBg(o);
                        }
                        o.dirty = true;
                    };
                },
            },
            .wl_buffer => switch (try m.decode(p.wl_buffer)) {
                .release => for (&self.outputs) |*o| if (o.shm) |*s| s.release(m.id),
            },
            .wl_seat => switch (try m.decode(p.wl_seat)) {
                .capabilities => |e| {
                    if (e.capabilities & p.wl_seat.Capability.keyboard != 0 and self.keyboard == 0) {
                        self.keyboard = try p.wl_seat.get_keyboard(c, self.seat);
                    }
                    if (e.capabilities & p.wl_seat.Capability.pointer != 0 and self.pointer == 0) {
                        self.pointer = try p.wl_seat.get_pointer(c, self.seat);
                        if (self.cursor_shapes != 0) self.cursor = try p.wp_cursor_shape_manager_v1.get_pointer(c, self.cursor_shapes, self.pointer);
                    }
                },
                else => {},
            },
            .wl_pointer => switch (try m.decode(p.wl_pointer)) {
                .enter => |e| if (self.cursor != 0) try p.wp_cursor_shape_device_v1.set_shape(c, self.cursor, e.serial, p.wp_cursor_shape_device_v1.Shape.default),
                else => {},
            },
            .wl_keyboard => switch (try m.decode(p.wl_keyboard)) {
                .keymap => |e| self.keys.setKeymap(@backingInt(e.fd), e.size),
                .repeat_info => |e| self.keys.setRepeat(e.rate, e.delay),
                .modifiers => |e| self.keys.setModifiers(e.mods_depressed, e.mods_latched, e.mods_locked, e.group),
                .leave => self.keys.release(),
                .key => |e| if (self.keys.key(e.key, e.state == p.wl_keyboard.KeyState.pressed)) |k| self.typed(k),
                else => {},
            },
            else => {},
        }
    }

    fn addOutput(self: *Lock, global: u32, version: u32) Error!void {
        for (&self.outputs) |*o| {
            if (o.global != 0) continue;
            const c = &self.conn;
            o.* = .{ .global = global };
            o.output = try p.wl_registry.bind(c, self.registry, p.wl_output, @min(version, 4), global);
            if (self.lock != 0) try self.cover(o);
            return;
        }
    }

    /// Puts a lock surface on the output.
    fn cover(self: *Lock, o: *Output) Error!void {
        const c = &self.conn;
        o.surface = try p.wl_compositor.create_surface(c, self.compositor);
        o.lock_surface = try p.ext_session_lock_v1.get_lock_surface(c, self.lock, o.surface, o.output);
    }

    fn removeOutput(self: *Lock, o: *Output) void {
        const c = &self.conn;
        if (o.shm) |*s| s.deinit(c);
        freeBg(o);
        if (o.lock_surface != 0) p.ext_session_lock_surface_v1.destroy(c, o.lock_surface) catch {};
        if (o.surface != 0) p.wl_surface.destroy(c, o.surface) catch {};
        if (o.output != 0) p.wl_output.release(c, o.output) catch {};
        o.* = .{};
    }

    fn freeBg(o: *Output) void {
        if (o.bg.len > 0) std.heap.page_allocator.free(o.bg);
        o.bg = &.{};
    }

    fn typed(self: *Lock, k: kbd.Key) void {
        if (self.state == .checking) return;
        switch (k.sym) {
            kbd.sym.enter, kbd.sym.kp_enter => if (self.password.len > 0) self.submit(),
            kbd.sym.escape => self.password.clear(),
            kbd.sym.backspace => _ = if (k.ctrl) blk: {
                self.password.clear();
                break :blk true;
            } else self.password.backspace(),
            else => {
                const text = k.typed();
                if (text.len == 0 or k.ctrl) return;
                _ = self.password.append(text);
            },
        }
        self.state = .typing;
        self.redraw();
    }

    fn submit(self: *Lock) void {
        @memcpy(self.check.secret[0..self.password.len], self.password.text());
        self.check.secret[self.password.len] = 0;
        self.password.clear();
        self.check.result.store(0, .release);
        self.thread = std.Thread.spawn(.{}, Check.run, .{&self.check}) catch {
            std.crypto.secureZero(u8, &self.check.secret);
            self.state = .wrong;
            self.redraw();
            return;
        };
        self.state = .checking;
        self.redraw();
    }

    /// The PAM thread finished.
    fn checked(self: *Lock) Error!void {
        sys.drain(self.check.pipe[0]);
        if (self.thread) |t| t.join();
        self.thread = null;
        const r = self.check.result.load(.acquire);
        if (r == @intFromEnum(pam.Result.ok) + 1) {
            try p.ext_session_lock_v1.unlock_and_destroy(&self.conn, self.lock);
            self.lock = 0;
            self.unlocked = true;
            return;
        }
        self.state = .wrong;
        self.redraw();
    }

    fn redraw(self: *Lock) void {
        for (&self.outputs) |*o| if (o.lock_surface != 0) {
            o.dirty = true;
        };
    }

    fn paint(self: *Lock, o: *Output) Error!void {
        if (o.size[0] == 0 or o.size[1] == 0) return;
        const c = &self.conn;
        const w: usize = o.size[0];
        const h: usize = o.size[1];
        if (o.shm == null or o.shm.?.width != w or o.shm.?.height != h) {
            if (o.shm) |*old| old.deinit(c);
            o.shm = null;
            o.shm = try Shm.create(c, self.shm, "ryos-lock", w, h, 2);
        }
        const shm = &o.shm.?;
        const i: usize = if (!shm.busy[0]) 0 else if (!shm.busy[1]) 1 else return;
        const gpa = std.heap.page_allocator;
        if (o.bg.len != w * h) {
            freeBg(o);
            o.bg = try gpa.alloc(u32, w * h);
            background(o.bg, w, h, self.t);
        }
        if (self.mask.len < w * h) {
            if (self.mask.len > 0) gpa.free(self.mask);
            if (self.acc.len > 0) gpa.free(self.acc);
            self.mask = &.{};
            self.acc = &.{};
            self.mask = try gpa.alloc(f32, w * h);
            self.acc = try gpa.alloc(f32, (w + 2) * h);
        }
        const pixels = shm.pixels(i);
        @memcpy(pixels, o.bg);
        var canvas: draw.Canvas = .{ .pixels = pixels, .width = w, .height = h, .mask = self.mask[0 .. w * h], .acc = self.acc[0 .. (w + 2) * h] };
        self.foreground(&canvas);
        try p.wl_surface.attach(c, o.surface, shm.ids[i], 0, 0);
        try p.wl_surface.damage_buffer(c, o.surface, 0, 0, @intCast(w), @intCast(h));
        try p.wl_surface.commit(c, o.surface);
        shm.busy[i] = true;
        o.dirty = false;
    }

    /// Clock, date and the password field, centred (prototype .lock .big, .sub, .pw).
    fn foreground(self: *Lock, canvas: *draw.Canvas) void {
        const t = self.t;
        const w: f32 = @floatFromInt(canvas.width);
        const h: f32 = @floatFromInt(canvas.height);
        const now = clock.now();
        var buf: [48]u8 = undefined;
        const big = 96.0;
        const time = now.hourMinute(&buf);
        const tw = font.textWidth(&self.fonts.ui, time, big / self.fonts.ui.units_per_em);
        const mid = h * 0.42;
        _ = canvas.text(&self.fonts.ui, time, (w - tw) / 2, mid, big, theme.Theme.c(t.ink, 1));
        var dbuf: [48]u8 = undefined;
        const date = now.longDate(&dbuf);
        const dpx = 15.0;
        const dw = font.textWidth(&self.fonts.ui, date, dpx / self.fonts.ui.units_per_em);
        _ = canvas.text(&self.fonts.ui, date, (w - dw) / 2, mid + 34, dpx, theme.Theme.c(t.ink2, 1));

        const field: draw.Box = .{ .x = @round((w - 240) / 2), .y = @round(mid + 34 + 28), .w = 240, .h = 40 };
        ui.glass(canvas, field, 12, 1, t, t.glass_alpha);
        const px = 12.0;
        const base = field.y + field.h / 2 + px * 0.36;
        switch (self.state) {
            .checking => centred(canvas, &self.fonts.ui, "Checking…", field, base, px, theme.Theme.c(t.ink2, 1)),
            .wrong => if (self.password.len == 0)
                centred(canvas, &self.fonts.ui, "Wrong password", field, base, px, theme.Theme.c(t.accent, 1))
            else
                self.dots(canvas, field),
            .typing => if (self.password.len == 0)
                centred(canvas, &self.fonts.ui, "Type your password", field, base, px, theme.Theme.c(t.ink2, 1))
            else
                self.dots(canvas, field),
        }
    }

    fn dots(self: *Lock, canvas: *draw.Canvas, field: draw.Box) void {
        const n = @min(self.password.count(), 18);
        const step: f32 = 12;
        const total = @as(f32, @floatFromInt(n)) * step - (step - 7);
        var x = field.x + (field.w - total) / 2;
        for (0..n) |_| {
            canvas.circle(.{ .x = x, .y = field.y + field.h / 2 - 3.5, .w = 7, .h = 7 }, theme.Theme.c(self.t.ink, 1));
            x += step;
        }
    }
};

fn centred(canvas: *draw.Canvas, f: *const font.Font, text: []const u8, box: draw.Box, baseline: f32, px: f32, color: draw.Color) void {
    const w = font.textWidth(f, text, px / f.units_per_em);
    _ = canvas.text(f, text, box.x + (box.w - w) / 2, baseline, px, color);
}

/// The wallpaper, blurred (prototype: blur 40px) under the theme's glass at .35, and a little
/// darker still so white text reads on any wallpaper.
fn background(out: []u32, w: usize, h: usize, t: *const theme.Theme) void {
    var canvas: draw.Canvas = .{ .pixels = out, .width = w, .height = h, .mask = &.{}, .acc = &.{} };
    @memset(out, 0xff000000 | (@as(u32, t.base[0]) << 16) | (@as(u32, t.base[1]) << 8) | t.base[2]);
    switch (t.wall) {
        .layers => |layers| wallgen.render(&canvas, layers, t.base),
        .image => if (config.file("wallpaper")) |path| {
            if (image.load(path.z(), @intCast(w), @intCast(h))) |img_| {
                var img = img_;
                defer img.deinit();
                image.cover(&canvas, &img);
            } else |_| {}
        },
    }
    blur(out, w, h);
    const glass = theme.Theme.c(t.glass, 0.45);
    for (out) |*px| px.* = over(px.*, glass);
}

fn over(dst: u32, c: draw.Color) u32 {
    const k = 1 - c.a;
    const r = @as(f32, @floatFromInt((dst >> 16) & 0xff)) / 255 * k + c.r * c.a;
    const g = @as(f32, @floatFromInt((dst >> 8) & 0xff)) / 255 * k + c.g * c.a;
    const b = @as(f32, @floatFromInt(dst & 0xff)) / 255 * k + c.b * c.a;
    return 0xff000000 | (@as(u32, @intFromFloat(r * 255)) << 16) | (@as(u32, @intFromFloat(g * 255)) << 8) | @as(u32, @intFromFloat(b * 255));
}

/// A strong, cheap blur: shrink by 8 (averaging), box-blur the small image three times, and
/// stretch it back smoothly.
pub fn blur(px: []u32, w: usize, h: usize) void {
    const f = 8;
    const sw = @max(w / f, 1);
    const sh = @max(h / f, 1);
    const gpa = std.heap.page_allocator;
    const small = gpa.alloc([3]f32, sw * sh) catch return;
    defer gpa.free(small);
    const tmp = gpa.alloc([3]f32, sw * sh) catch return;
    defer gpa.free(tmp);
    for (0..sh) |sy| for (0..sw) |sx| {
        var sum: [3]f32 = .{ 0, 0, 0 };
        var n: f32 = 0;
        for (sy * f..@min(sy * f + f, h)) |y| for (sx * f..@min(sx * f + f, w)) |x| {
            const v = px[y * w + x];
            sum[0] += @floatFromInt((v >> 16) & 0xff);
            sum[1] += @floatFromInt((v >> 8) & 0xff);
            sum[2] += @floatFromInt(v & 0xff);
            n += 1;
        };
        small[sy * sw + sx] = .{ sum[0] / n, sum[1] / n, sum[2] / n };
    };
    const r = 3;
    for (0..3) |_| {
        boxPass(small, tmp, sw, sh, r, true);
        boxPass(tmp, small, sw, sh, r, false);
    }
    for (0..h) |y| for (0..w) |x| {
        const fx = std.math.clamp((@as(f32, @floatFromInt(x)) + 0.5) / f - 0.5, 0, @as(f32, @floatFromInt(sw - 1)));
        const fy = std.math.clamp((@as(f32, @floatFromInt(y)) + 0.5) / f - 0.5, 0, @as(f32, @floatFromInt(sh - 1)));
        const x0: usize = @intFromFloat(@floor(fx));
        const y0: usize = @intFromFloat(@floor(fy));
        const x1 = @min(x0 + 1, sw - 1);
        const y1 = @min(y0 + 1, sh - 1);
        const ax = fx - @as(f32, @floatFromInt(x0));
        const ay = fy - @as(f32, @floatFromInt(y0));
        var out: u32 = 0xff000000;
        inline for (0..3) |ch| {
            const top = small[y0 * sw + x0][ch] * (1 - ax) + small[y0 * sw + x1][ch] * ax;
            const bot = small[y1 * sw + x0][ch] * (1 - ax) + small[y1 * sw + x1][ch] * ax;
            const v: u32 = @intFromFloat(std.math.clamp(top * (1 - ay) + bot * ay, 0, 255));
            out |= v << (16 - 8 * ch);
        }
        px[y * w + x] = out;
    };
}

fn boxPass(src: []const [3]f32, dst: [][3]f32, w: usize, h: usize, r: usize, horizontal: bool) void {
    const len = if (horizontal) w else h;
    const lines = if (horizontal) h else w;
    for (0..lines) |line| {
        for (0..len) |i| {
            var sum: [3]f32 = .{ 0, 0, 0 };
            const from = i -| r;
            const to = @min(i + r, len - 1);
            for (from..to + 1) |k| {
                const v = if (horizontal) src[line * w + k] else src[k * w + line];
                sum[0] += v[0];
                sum[1] += v[1];
                sum[2] += v[2];
            }
            const n: f32 = @floatFromInt(to - from + 1);
            const at = if (horizontal) line * w + i else i * w + line;
            dst[at] = .{ sum[0] / n, sum[1] / n, sum[2] / n };
        }
    }
}

const Collect = struct {
    lock: *Lock,
    pub const HandleError = Error;
    pub fn handle(self: *Collect, m: wire.Message) Error!void {
        const l = self.lock;
        const c = &l.conn;
        if (m.interface != .wl_registry) return l.handle(m);
        switch (try m.decode(p.wl_registry)) {
            .global => |g| {
                const name = g.interface;
                if (std.mem.eql(u8, name, "wl_compositor")) l.compositor = try p.wl_registry.bind(c, l.registry, p.wl_compositor, @min(g.version, 4), g.name);
                if (std.mem.eql(u8, name, "wl_shm")) l.shm = try p.wl_registry.bind(c, l.registry, p.wl_shm, 1, g.name);
                if (std.mem.eql(u8, name, "wl_seat") and l.seat == 0) l.seat = try p.wl_registry.bind(c, l.registry, p.wl_seat, @min(g.version, 7), g.name);
                if (std.mem.eql(u8, name, "ext_session_lock_manager_v1")) l.manager = try p.wl_registry.bind(c, l.registry, p.ext_session_lock_manager_v1, 1, g.name);
                if (std.mem.eql(u8, name, "wp_cursor_shape_manager_v1")) l.cursor_shapes = try p.wl_registry.bind(c, l.registry, p.wp_cursor_shape_manager_v1, 1, g.name);
                if (std.mem.eql(u8, name, "wl_output")) try l.addOutput(g.name, g.version);
            },
            .global_remove => {},
        }
    }
};

pub fn run() Error!void {
    var self: Lock = .{ .fonts = try ui.Fonts.init(), .t = config.readTheme() };
    var name_buf: [64]u8 = undefined;
    const user = pam.userName(&name_buf) orelse return error.Missing;
    @memcpy(self.check.user[0 .. user.len + 1], user[0 .. user.len + 1]);
    self.check.user_z = self.check.user[0..user.len :0];
    _ = try sys.check(linux.pipe2(&self.check.pipe, .{ .CLOEXEC = true, .NONBLOCK = true }));

    const c = &self.conn;
    try c.connect();
    defer c.deinit();
    self.registry = try p.wl_display.get_registry(c, 1);
    var collect: Collect = .{ .lock = &self };
    try c.roundtrip(&collect);
    if (self.compositor == 0 or self.shm == 0) return error.Missing;
    if (self.manager == 0) return error.NoSessionLock;

    self.lock = try p.ext_session_lock_manager_v1.lock(c, self.manager);
    for (&self.outputs) |*o| if (o.global != 0) try self.cover(o);

    while (true) {
        while (try c.next()) |m| try self.handle(m);
        if (self.finished) {
            // Refused: another lock screen holds the session, or the compositor said no.
            return if (self.locked) error.Closed else error.NotLocked;
        }
        if (self.unlocked) {
            try c.roundtrip(&collect);
            return;
        }
        while (self.keys.repeat()) |k| self.typed(k);
        const minute: i64 = @intCast(sys.wallNs() / (60 * std.time.ns_per_s));
        if (minute != self.minute) {
            self.minute = minute;
            self.redraw();
        }
        for (&self.outputs) |*o| if (o.dirty and o.lock_surface != 0) try self.paint(o);
        try c.flushBlocking();

        var fds = [_]linux.pollfd{
            .{ .fd = c.fd, .events = linux.POLL.IN, .revents = 0 },
            .{ .fd = self.check.pipe[0], .events = linux.POLL.IN, .revents = 0 },
        };
        const wall = sys.wallNs();
        var wait = 60 * std.time.ns_per_s - wall % (60 * std.time.ns_per_s) + std.time.ns_per_ms;
        if (self.keys.untilRepeat()) |r| wait = @min(wait, r + std.time.ns_per_ms);
        try sys.poll(&fds, wait);
        if (fds[1].revents & linux.POLL.IN != 0) try self.checked();
        if (fds[0].revents & (linux.POLL.HUP | linux.POLL.ERR) != 0 and fds[0].revents & linux.POLL.IN == 0) return error.Closed;
        if (fds[0].revents & linux.POLL.IN != 0) while (try c.fill()) {};
    }
}

test "the blur keeps flat colour flat and spreads a dot" {
    var px: [64 * 48]u32 = @splat(0xff102030);
    blur(&px, 64, 48);
    for (px) |v| try std.testing.expectEqual(@as(u32, 0xff102030), v);
    @memset(&px, 0xff000000);
    for (24..32) |y| @memset(px[y * 64 + 32 ..][0..8], 0xffffffff);
    blur(&px, 64, 48);
    // The square is gone into a soft glow that reaches past its edges.
    try std.testing.expect(px[28 * 64 + 36] & 0xff < 0xc0);
    try std.testing.expect(px[28 * 64 + 44] & 0xff > 0);
}
