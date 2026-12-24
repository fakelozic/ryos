//! Tickets from the window program: with one, an app that was clicked at in a message may bring its window
//! to the front.

const std = @import("std");
const zui = @import("zui");
const wl = zui.wl;
const p = wl.protocol;

const most = 8;

pub const Tickets = struct {
    display: *zui.surface.Display,
    seat: *zui.input.Seat,
    open: [most]One = @splat(.{}),
    count: u32 = 0,

    const One = struct { object: u32 = 0, number: u32 = 0, words: [256]u8 = undefined, len: usize = 0, done: bool = false };

    /// Asks for one, and gives back its number; 0: there are none.
    pub fn ask(s: *Tickets, app: []const u8) u32 {
        const d = s.display;
        if (d.activation == 0) return 0;
        const one = for (&s.open) |*o| {
            if (o.number == 0) break o;
        } else return 0;
        const c = &d.conn;
        const id = p.xdg_activation_v1.get_activation_token(c, d.activation) catch return 0;
        const serial = s.seat.lastSerial();
        if (serial != 0) p.xdg_activation_token_v1.set_serial(c, id, serial, s.seat.id) catch return 0;
        if (app.len > 0 and app.len <= 200) p.xdg_activation_token_v1.set_app_id(c, id, app) catch return 0;
        p.xdg_activation_token_v1.commit(c, id) catch return 0;
        s.count = if (s.count == std.math.maxInt(u32)) 1 else s.count + 1;
        one.* = .{ .object = id, .number = s.count };
        return s.count;
    }

    pub fn handle(s: *Tickets, m: wl.Message) !void {
        for (&s.open) |*o| if (o.object != 0 and m.id == o.object) {
            switch (try m.decode(p.xdg_activation_token_v1)) {
                .done => |e| {
                    o.len = @min(e.token.len, o.words.len);
                    @memcpy(o.words[0..o.len], e.token[0..o.len]);
                    o.done = true;
                    try p.xdg_activation_token_v1.destroy(&s.display.conn, o.object);
                    o.object = 0;
                },
            }
            return;
        };
    }

    /// The ticket, once it is there. It is good until `drop`.
    pub fn get(s: *const Tickets, number: u32) ?[]const u8 {
        for (&s.open) |*o| if (o.number == number and number != 0 and o.done) return o.words[0..o.len];
        return null;
    }
    pub fn drop(s: *Tickets, number: u32) void {
        for (&s.open) |*o| if (o.number == number and number != 0) {
            if (o.object != 0) p.xdg_activation_token_v1.destroy(&s.display.conn, o.object) catch {};
            o.* = .{};
        };
    }
};
