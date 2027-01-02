//! Talks with the window program about the moment of the key press (`protocols/ryo-still-v1.xml`). Only RyOS's has it, and only
//! for the program it started itself.

const std = @import("std");
const zui = @import("zui");
const choose = @import("choose.zig");
const moment_mod = @import("moment.zig");
const Moment = moment_mod.Moment;
const Picture = moment_mod.Picture;
const P = @import("protocols").ryo_still_v1;
const wl = zui.wl;
const sys = zui.os.sys;

pub const News = union(enum) {
    /// A key was pressed. First of all, and again.
    wanted: struct { way: choose.Way, at_once: bool },
    /// The moment is complete.
    ready,
    /// A window's own picture came, or there is none.
    face,
    /// The pixels of the screen came, or there are none.
    screen,
    /// The screen is locked or gone.
    over,
};

pub const Still = struct {
    conn: *wl.Conn,
    id: u32,
    moment: Moment,
    /// The window program still keeps the moment for us.
    held: bool = true,
    /// The pixels of the screen were asked for.
    asked: bool = false,
    /// Without memory for a part of it there is no picture.
    failed: bool = false,

    pub fn init(gpa: std.mem.Allocator, conn: *wl.Conn, globals: *const wl.Globals) !?Still {
        // The window program of before an update speaks the older one until the computer is restarted: `turnDown`.
        if ((globals.find(P) orelse return null).version < P.version) return null;
        const id = try globals.bind(conn, P, P.version) orelse return null;
        return .{ .conn = conn, .id = id, .moment = .{ .gpa = gpa } };
    }
    /// Lets go of a moment that is offered in the older way. False: there is none.
    pub fn turnDown(conn: *wl.Conn, globals: *const wl.Globals) !bool {
        const id = try globals.bind(conn, P, 1) orelse return false;
        try P.destroy(conn, id);
        return true;
    }
    pub fn deinit(s: *Still) void {
        s.release();
        s.moment.deinit();
    }
    /// The window program forgets the moment: from here on the next picture can be taken.
    pub fn release(s: *Still) void {
        if (!s.held) return;
        s.held = false;
        P.destroy(s.conn, s.id) catch {};
    }

    pub fn ask(s: *Still, i: usize) void {
        const f = &s.moment.faces.items[i];
        if (f.* != .unknown) return;
        P.picture(s.conn, s.id, s.moment.windows.items[i].number) catch return;
        f.* = .asked;
    }

    /// Has the pixels of the screen brought. Only when something needs them: what is seen first doesn't wait for 14 MB.
    pub fn bring(s: *Still) void {
        if (s.asked) return;
        s.asked = true;
        P.screen(s.conn, s.id) catch {
            s.failed = true;
        };
    }

    pub fn handle(s: *Still, msg: wl.Message) !?News {
        if (msg.id != s.id or !msg.is(P)) return null;
        const m = &s.moment;
        switch (try msg.decode(P)) {
            .wanted => |e| return .{ .wanted = .{ .way = switch (e.way) {
                P.Way.window => .window,
                P.Way.screen => .screen,
                P.Way.colour => .colour,
                else => .area,
            }, .at_once = e.at_once != 0 } },
            .screen => |e| {
                if (s.take(@backingInt(e.picture), m.width, m.height)) |p| {
                    if (m.screen) |old| old.deinit();
                    m.screen = p;
                }
                return .screen;
            },
            .no_screen => {
                s.failed = true;
                return .screen;
            },
            .moment => |e| {
                if (e.width > moment_mod.longest or e.height > moment_mod.longest) return null;
                m.width = e.width;
                m.height = e.height;
                m.per120 = std.math.clamp(e.scale, 60, 960);
                m.room = .of(0, 0, @intCast(e.width), @intCast(e.height));
            },
            .room => |e| m.room = .of(e.x, e.y, @max(0, e.width), @max(0, e.height)),
            .pointer => |e| {
                const p = s.take(@backingInt(e.picture), e.width, e.height) orelse return null;
                if (m.pointer) |old| old.picture.deinit();
                m.pointer = .{ .place = .of(e.x, e.y, @intCast(e.width), @intCast(e.height)), .picture = p };
            },
            .window => |e| m.add(.{
                .number = e.number,
                .place = .of(e.x, e.y, @max(1, e.width), @max(1, e.height)),
                .in_use = e.flags & P.Flags.in_use != 0,
                .round = e.flags & P.Flags.round != 0,
            }) catch {
                s.failed = true;
            },
            .done => return .ready,
            .picture => |e| {
                const fd = @backingInt(e.picture);
                const i = m.indexOf(e.window) orelse {
                    sys.close(fd);
                    return null;
                };
                const w = m.windows.items[i].place;
                if (m.faces.items[i] == .here) m.faces.items[i].here.deinit();
                m.faces.items[i] = if (Picture.of(fd, @intCast(w.width()), @intCast(w.height()))) |p| .{ .here = p } else |_| .none;
                return .face;
            },
            .no_picture => |e| {
                if (m.indexOf(e.window)) |i| if (m.faces.items[i] == .asked) {
                    m.faces.items[i] = .none;
                };
                return .face;
            },
            .asks => P.here(s.conn, s.id) catch {},
            .over => return .over,
        }
        return null;
    }
    fn take(s: *Still, fd: sys.fd_t, w: u32, h: u32) ?Picture {
        return Picture.of(fd, w, h) catch {
            s.failed = true;
            return null;
        };
    }
};
