//! What the objects of an app stand for, and the pictures an app draws.

const std = @import("std");
const zui = @import("zui");
const sys = zui.os.sys;
const p = zui.wl.protocol;
const linux = std.os.linux;
const Rect = @import("region.zig").Rect;
const Region = @import("region.zig").Region;
const Surface = @import("surface.zig").Surface;
const Positioner = @import("popup.zig").Positioner;
const Source = @import("share.zig").Source;
const Hold = @import("hold.zig").Hold;
const foreign = @import("foreign.zig");
const Connection = @import("wire.zig").Connection;
const card_mod = @import("card.zig");
const Card = card_mod.Card;
const sync = @import("sync.zig");
const Allocator = std.mem.Allocator;

/// What is behind an object id.
pub const Data = union(enum) {
    /// Nothing, or something that is gone already: requests on it do nothing.
    none,
    region: *Region,
    pool: *Pool,
    buffer: *Buffer,
    /// A `wl_surface`, or an object that adds something to one (a window, a viewport, …).
    surface: *Surface,
    positioner: *Positioner,
    /// A `wl_data_source`, or a `wl_data_offer` that shows it to another app. Also the ones of the
    /// marked text and the panel.
    source: *Source,
    /// A picture in the card that is being described.
    params: *Params,
    timeline: *sync.Timeline,
    /// The mouse held in place or in a region.
    hold: *Hold,
    /// A word for a window, and what another app made of it.
    lent: *foreign.Lent,
    taken: *foreign.Taken,
    /// How far a lock of the screen is (lock.zig).
    lock: @import("lock.zig").Phase,
};

/// A file of shared memory. It is read with `pread`, never mapped: an app that makes its file
/// shorter would otherwise kill us with SIGBUS.
pub const Pool = struct {
    gpa: Allocator,
    fd: sys.fd_t,
    size: usize,
    refs: usize = 1,

    pub fn unref(pool: *Pool) void {
        pool.refs -= 1;
        if (pool.refs > 0) return;
        sys.close(pool.fd);
        pool.gpa.destroy(pool);
    }
};

/// What an app says about a picture in the card before it becomes a buffer.
pub const Params = struct {
    planes: card_mod.Planes = .{ .width = 0, .height = 0, .fourcc = 0, .modifier = 0 },
    /// It became a buffer already.
    used: bool = false,
};

/// A picture of an app: in shared memory, or in the card. It lives until the app destroyed it and
/// nothing needs it any more.
pub const Buffer = struct {
    gpa: Allocator,
    /// Its app. Only while it isn't `destroyed`.
    conn: *Connection,
    id: u32,
    width: u32,
    height: u32,
    /// The fourth byte means nothing: every pixel is solid.
    solid: bool,
    from: From,
    refs: usize = 1,
    /// How many commits and shown pictures use it. The app may draw in it again when none does.
    uses: usize = 0,
    /// The app destroyed it: its id may mean something else by now.
    destroyed: bool = false,

    pub const From = union(enum) {
        memory: struct { pool: *Pool, offset: usize, stride: usize },
        card: struct {
            card: *Card,
            planes: card_mod.Planes,
            texture: card_mod.Texture = .{},
            /// The app drew in it since the card last looked.
            fresh: bool = true,
        },
    };

    pub fn unref(b: *Buffer) void {
        b.refs -= 1;
        if (b.refs > 0) return;
        switch (b.from) {
            .memory => |m| m.pool.unref(),
            .card => |*c| {
                c.card.drop(&c.texture);
                c.planes.close();
            },
        }
        b.gpa.destroy(b);
    }

    /// One use less. After the last the app hears that it may draw in it again.
    pub fn finished(b: *Buffer) void {
        b.uses -= 1;
        if (b.uses == 0 and !b.destroyed) b.conn.send(p.wl_buffer, b.id, .{ .release = .{} });
        b.unref();
    }

    /// A file that is readable once the app's drawing is finished, for apps that say nothing about
    /// it themselves. Null: it is.
    pub fn unfinished(b: *const Buffer) ?sys.fd_t {
        if (b.from != .card) return null;
        const planes = &b.from.card.planes;
        for (planes.fds[0..planes.count]) |fd| if (!sync.done(fd)) return sync.dup(fd);
        return null;
    }
};

/// What a surface shows: our own copy of an app's memory (rows of BGRA pixels, colours already
/// multiplied by alpha), or an app's picture in the card, which is only borrowed.
pub const Picture = struct {
    width: u32,
    height: u32,
    solid: bool,
    /// Empty for one in the card. Of a solid one that has a copy there, the fourth byte means nothing.
    pixels: []u32 = &.{},
    /// How many pixels its app has with us.
    total: *usize,
    /// The borrowed one.
    buffer: ?*Buffer = null,
    /// Where the app wants to read that we are done with it.
    release: ?sync.Point = null,
    /// The card's copy of `pixels`, and what changed since it got that.
    copy: ?struct { card: *Card, texture: card_mod.Texture = .{} } = null,
    unsent: Region = .{},
    /// The last frame the card drew it in; 0 for none.
    frame: u64 = 0,

    /// The most pixels we keep for one app (512 MB), so none can fill the PC's memory.
    const most = 1 << 27;

    pub fn init(gpa: Allocator, total: *usize, width: u32, height: u32, solid: bool) Allocator.Error!Picture {
        const count = std.math.mul(usize, width, height) catch return error.OutOfMemory;
        if (count > most - total.*) return error.OutOfMemory;
        const pixels = try gpa.alloc(u32, count);
        total.* += count;
        return .{ .width = width, .height = height, .solid = solid, .pixels = pixels, .total = total };
    }

    /// Borrows an app's picture in the card. Takes `release`.
    pub fn borrow(total: *usize, b: *Buffer, release: ?sync.Point) Picture {
        b.refs += 1;
        b.uses += 1;
        b.from.card.fresh = true;
        return .{ .width = b.width, .height = b.height, .solid = b.solid, .total = total, .buffer = b, .release = release };
    }

    pub fn deinit(pic: *Picture, gpa: Allocator) void {
        pic.total.* -= pic.pixels.len;
        gpa.free(pic.pixels);
        pic.unsent.deinit(gpa);
        if (pic.copy) |*c| c.card.drop(&c.texture);
        if (pic.buffer) |b| {
            const card = b.from.card.card;
            if (pic.release) |point| {
                point.reach(card.busyWith(pic.frame));
                point.deinit();
            }
            card.giveBack(b, pic.frame);
        }
        pic.* = undefined;
    }

    pub fn bounds(pic: *const Picture) Rect {
        return .of(0, 0, @intCast(pic.width), @intCast(pic.height));
    }

    /// Copies `part` out of the app's memory. `Failed` when the file is shorter than promised.
    pub fn read(pic: *Picture, gpa: Allocator, b: *const Buffer, part: Rect) error{ Failed, OutOfMemory }!void {
        const r = part.intersect(pic.bounds());
        if (r.empty()) return;
        const from = b.from.memory;
        const x: usize = @intCast(r.x0);
        const w: usize = @intCast(r.width());
        const top: usize = @intCast(r.y0);
        const rows: usize = @intCast(r.height());
        // Whole rows without gaps come in one go.
        const joined = w == pic.width and from.stride == w * 4;
        for (0..if (joined) 1 else rows) |i| {
            const y = top + i;
            const into = pic.pixels[y * pic.width + x ..][0..if (joined) w * rows else w];
            try readAll(from.pool.fd, std.mem.sliceAsBytes(into), from.offset + y * from.stride + x * 4);
            // The card knows by itself that there is nothing see-through in it. A full screen has 15 MB: going
            // over all of it once more took a quarter of the time.
            if (pic.solid and pic.copy == null) solidify(into);
        }
        if (pic.copy != null) {
            try pic.unsent.add(gpa, r);
            pic.unsent.roughen(16);
        }
    }

    /// Its texture, with the newest pixels.
    pub fn ready(pic: *Picture, card: *Card) card_mod.Error!*card_mod.Texture {
        if (pic.buffer) |b| {
            const from = &b.from.card;
            if (from.fresh or from.texture.generation != card.generation) try card.take(&from.texture, &from.planes);
            from.fresh = false;
            return &from.texture;
        }
        if (pic.copy == null) pic.copy = .{ .card = card };
        const texture = &pic.copy.?.texture;
        try card.upload(texture, pic.width, pic.height, pic.pixels, pic.solid, &pic.unsent);
        return texture;
    }

    /// Its pixels in ordinary memory. The caller frees them.
    pub fn toMemory(pic: *const Picture, gpa: Allocator) card_mod.Error![]u32 {
        const pixels = if (pic.buffer) |b| from: {
            const from = &b.from.card;
            break :from try from.card.readBack(gpa, &from.texture, &from.planes);
        } else try gpa.dupe(u32, pic.pixels);
        if (pic.solid) solidify(pixels);
        return pixels;
    }
};

/// A picture we draw ourselves: a title bar, a shadow, the desktop.
pub const Plate = struct {
    picture: Picture,
    /// What was drawn since the screen last looked.
    fresh: Region = .{},

    pub fn init(gpa: Allocator, total: *usize, width: u32, height: u32, solid: bool) Allocator.Error!Plate {
        var plate: Plate = .{ .picture = try .init(gpa, total, width, height, solid) };
        errdefer plate.deinit(gpa);
        try plate.fresh.add(gpa, plate.picture.bounds());
        @memset(plate.picture.pixels, if (solid) 0xff000000 else 0);
        return plate;
    }

    pub fn deinit(plate: *Plate, gpa: Allocator) void {
        plate.picture.deinit(gpa);
        plate.fresh.deinit(gpa);
    }

    /// All of it was drawn anew.
    pub fn changed(plate: *Plate, gpa: Allocator) Allocator.Error!void {
        const all = plate.picture.bounds();
        try plate.fresh.add(gpa, all);
        if (plate.picture.copy != null) try plate.picture.unsent.add(gpa, all);
    }
};

/// The fourth byte of such a picture means nothing, and an app may leave anything there.
fn solidify(pixels: []u32) void {
    for (pixels) |*pixel| pixel.* |= 0xff000000;
}

fn readAll(fd: sys.fd_t, into: []u8, from: usize) error{Failed}!void {
    var at: usize = 0;
    while (at < into.len) {
        const got = sys.check(linux.pread(fd, into[at..].ptr, into.len - at, @intCast(from + at))) catch |err| switch (err) {
            error.Interrupted => continue,
            else => return error.Failed,
        };
        if (got == 0) return error.Failed;
        at += got;
    }
}
