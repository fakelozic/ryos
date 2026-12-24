//! A real screen: which plug, which mode, and handing pictures to the card.
//!
//! When the card draws, the screen shows its two canvases in turn, just as they are. When the
//! processor draws, it does so in ordinary memory, and what changed is copied to one of two *sheets*
//! the card can reach. An atomic commit asks the card to show a picture at its next beat, as soon as
//! its fence says it is drawn; the card says when it did. The cursor is its own layer above the
//! picture, so moving it costs nothing. A card that refuses the layer gets the cursor drawn into the
//! picture instead.
//!
//! A refusal is never the end: first without the fence, then without the cursor layer, then with
//! everything set up from the start.

const std = @import("std");
const zui = @import("zui");
const sys = zui.os.sys;
const Allocator = std.mem.Allocator;
const drm = @import("drm.zig");
const Rect = @import("region.zig").Rect;
const Region = @import("region.zig").Region;
const Image = @import("cursor.zig").Image;
const paint = @import("paint.zig");
const Card = @import("card.zig").Card;
const sync = @import("sync.zig");

pub const Wish = struct {
    /// A plug's name such as "HDMI-A-1", or null for the first with a monitor.
    plug: ?[]const u8 = null,
    size: ?[2]u32 = null,
    mhz: ?u32 = null,
    /// The cursor as its own layer, if the card can.
    layer: bool = true,
};

pub const Error = drm.Error || error{ NoAtomic, NoMonitor, NoMode, NoPath };

const Plane = struct {
    id: u32,
    fb: u32 = 0,
    crtc: u32 = 0,
    src: [4]u32 = @splat(0),
    dst: [4]u32 = @splat(0),
    /// "Wait for this fence first."
    fence: u32 = 0,
    /// "COLOR_RANGE" and its value for all 256 steps. It is for films, but people see washed-out
    /// colours on NVIDIA with what another desktop left there.
    range: ?struct { prop: u32, full: u64 } = null,

    fn init(fd: sys.fd_t, id: u32, p: drm.Properties) Plane {
        const get = struct {
            fn get(f: sys.fd_t, props: drm.Properties, name: []const u8) u32 {
                return if (props.find(f, name)) |found| found.id else 0;
            }
        }.get;
        return .{
            .id = id,
            .fb = get(fd, p, "FB_ID"),
            .crtc = get(fd, p, "CRTC_ID"),
            .fence = get(fd, p, "IN_FENCE_FD"),
            .src = .{ get(fd, p, "SRC_X"), get(fd, p, "SRC_Y"), get(fd, p, "SRC_W"), get(fd, p, "SRC_H") },
            .dst = .{ get(fd, p, "CRTC_X"), get(fd, p, "CRTC_Y"), get(fd, p, "CRTC_W"), get(fd, p, "CRTC_H") },
        };
    }

    /// Shows a whole framebuffer with its corner at (x, y).
    fn show(p: Plane, c: *drm.Commit, crtc: u32, fb: u32, x: i32, y: i32, w: u32, h: u32) void {
        c.set(p.id, p.fb, fb);
        c.set(p.id, p.crtc, crtc);
        for (p.src, [4]u64{ 0, 0, @as(u64, w) << 16, @as(u64, h) << 16 }) |prop, v| c.set(p.id, prop, v);
        for (p.dst, [4]u64{ @bitCast(@as(i64, x)), @bitCast(@as(i64, y)), w, h }) |prop, v| c.set(p.id, prop, v);
    }

    fn hide(p: Plane, c: *drm.Commit) void {
        c.set(p.id, p.fb, 0);
        c.set(p.id, p.crtc, 0);
    }

    /// What only needs saying when the screen is taken over.
    fn setUp(p: Plane, c: *drm.Commit) void {
        if (p.range) |r| c.set(p.id, r.prop, r.full);
    }
};

/// When a picture was shown, by what the driver says. NVIDIA's has been seen to give times that can't be
/// (Hyprland keeps a rule for it): then it was just now.
fn timeOf(e: drm.FlipEvent, now: u64) u64 {
    const at = @as(u64, e.sec) * std.time.ns_per_s + @as(u64, e.usec) * std.time.ns_per_us;
    return if (at > now or now - at > std.time.ns_per_s) now else at;
}

/// One of the two pictures the processor's work is copied to.
const Sheet = struct {
    dumb: drm.Dumb,
    /// What changed since it was drawn last.
    behind: Region = .{},
    /// All of it is old: at the start, and when there was no memory to note what changed.
    stale: bool = true,
    /// Where a cursor is drawn into it.
    cursor: Rect = .{},
};

pub const Monitor = struct {
    gpa: Allocator,
    fd: sys.fd_t,
    name_buf: [32]u8 = undefined,
    name_len: usize = 0,
    driver_buf: [32]u8 = undefined,
    driver_len: usize = 0,
    /// What the monitor calls itself, if it says.
    label_buf: [16]u8 = undefined,
    label_len: usize = 0,
    connector: u32,
    crtc: u32,
    /// All it can show.
    modes: []drm.Mode = &.{},
    mode: drm.Mode,
    mode_blob: u32,
    /// A table for the card that makes all colours darker: its property, its length, the table in
    /// use (0: none), and whether the card has yet to hear of it.
    dim: struct { prop: u32 = 0, len: usize = 0, blob: u32 = 0, news: bool = false } = .{},
    connector_crtc: u32,
    /// "Broadcast RGB" and its value for all 256 steps: without it some monitors get washed-out
    /// colours on NVIDIA.
    range: ?struct { prop: u32, full: u64 },
    crtc_mode: u32,
    crtc_active: u32,
    picture: Plane,
    layer: ?Plane,
    /// What the picture layer can show, of the kind we use. Null: the driver doesn't say.
    modifiers: ?[]u64 = null,
    /// Who draws: the card, with a framebuffer for each of its canvases, or the processor.
    from: union(enum) {
        nobody,
        card: struct { card: *Card, fbs: [2]u32 },
        /// `last` is on the screen or on its way there.
        sheets: struct { both: [2]Sheet, last: usize = 0 },
    } = .nobody,
    /// The cursor's picture for the layer, in the size the card wants. Two, used in turn: the card
    /// may still show the last one.
    arrows: ?[2]drm.Dumb = null,
    /// The one with the newest picture, and the one the card got last.
    arrow: usize = 0,
    arrow_shown: usize = 0,

    /// Null while there is none to see.
    cursor: ?*const Image = null,
    x: i32 = 0,
    y: i32 = 0,

    /// Everything is set up the way we want it.
    ready: bool = false,
    /// How often the card said no, for the log.
    refusals: usize = 0,

    /// Finds the monitor and prepares it. Nothing changes on the screen yet. `useCard` or
    /// `useProcessor` comes next.
    pub fn init(gpa: Allocator, fd: sys.fd_t, wish: Wish) Error!Monitor {
        var c: drm.Cap = .{ .capability = drm.cap.universal_planes, .value = 1 };
        drm.call(fd, drm.request.set_client_cap, &c) catch return error.NoAtomic;
        c = .{ .capability = drm.cap.atomic, .value = 1 };
        drm.call(fd, drm.request.set_client_cap, &c) catch return error.NoAtomic;
        c = .{ .capability = drm.cap.dumb_buffer };
        try drm.call(fd, drm.request.get_cap, &c);
        if (c.value == 0) return error.Refused;

        var arena_state: std.heap.ArenaAllocator = .init(gpa);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        const all = try readAll(arena, fd);

        var m: Monitor = undefined;
        m = .{
            .gpa = gpa,
            .fd = fd,
            .connector = 0,
            .crtc = 0,
            .mode = undefined,
            .mode_blob = 0,
            .connector_crtc = 0,
            .range = null,
            .crtc_mode = 0,
            .crtc_active = 0,
            .picture = undefined,
            .layer = null,
        };
        var version: drm.Version = .{ .name = &m.driver_buf, .name_len = m.driver_buf.len };
        try drm.call(fd, drm.request.version, &version);
        m.driver_len = @min(version.name_len, m.driver_buf.len);

        errdefer if (m.modifiers) |list| gpa.free(list);
        errdefer gpa.free(m.modes);
        const plug = for (all.plugs) |*p| {
            if (p.info.connection != drm.connected or p.modes.len == 0) continue;
            const called = plugName(&m.name_buf, p.info);
            if (wish.plug) |want| if (!std.mem.eql(u8, want, called)) continue;
            m.name_len = called.len;
            break p;
        } else return error.NoMonitor;
        m.connector = plug.info.connector_id;
        m.mode = pickMode(plug.modes, wish) orelse return error.NoMode;
        m.modes = try gpa.dupe(drm.Mode, plug.modes);
        if (plug.props.find(fd, "EDID")) |found| if (found.value != 0) {
            const called_so = labelIn(drm.readBlob(arena, fd, @truncate(found.value)) catch "");
            m.label_len = @min(called_so.len, m.label_buf.len);
            @memcpy(m.label_buf[0..m.label_len], called_so[0..m.label_len]);
        };
        m.connector_crtc = (plug.props.find(fd, "CRTC_ID") orelse return error.NoAtomic).id;
        if (plug.props.find(fd, "Broadcast RGB")) |found| {
            if (try drm.enumValue(gpa, fd, found.id, "Full")) |full| m.range = .{ .prop = found.id, .full = full };
        }

        // The CRTC that feeds this plug already, if any: then the picture can change without the
        // monitor going dark.
        const now = (plug.props.find(fd, "CRTC_ID") orelse return error.NoAtomic).value;
        var chosen: ?usize = null;
        for (all.crtcs, 0..) |id, i| {
            if (plug.crtcs >> @intCast(i) & 1 == 0) continue;
            if (chosen == null or id == now) chosen = i;
        }
        const index = chosen orelse return error.NoPath;
        m.crtc = all.crtcs[index];
        const crtc_props: drm.Properties = try .read(arena, fd, m.crtc, drm.object.crtc);
        m.crtc_mode = (crtc_props.find(fd, "MODE_ID") orelse return error.NoAtomic).id;
        m.crtc_active = (crtc_props.find(fd, "ACTIVE") orelse return error.NoAtomic).id;
        if (crtc_props.find(fd, "GAMMA_LUT")) |lut| if (crtc_props.find(fd, "GAMMA_LUT_SIZE")) |len| if (len.value >= 2 and len.value <= 1 << 16) {
            m.dim = .{ .prop = lut.id, .len = @intCast(len.value) };
        };

        var picture: ?Plane = null;
        for (all.planes) |p| {
            if (p.info.possible_crtcs >> @intCast(index) & 1 == 0) continue;
            const kind = p.props.find(fd, "type") orelse continue;
            // 1 is the main picture, 2 the cursor.
            if (kind.value == 1 and picture == null and has(p.formats, drm.format.xrgb8888)) {
                picture = .init(fd, p.info.plane_id, p.props);
                if (p.props.find(fd, "IN_FORMATS")) |found| if (found.value != 0) {
                    const bytes = try drm.readBlob(arena, fd, @truncate(found.value));
                    m.modifiers = try drm.modifiersOf(gpa, bytes, drm.format.xrgb8888);
                };
            }
            if (kind.value == 2 and m.layer == null and wish.layer and has(p.formats, drm.format.argb8888)) m.layer = .init(fd, p.info.plane_id, p.props);
        }
        m.picture = picture orelse return error.NoPath;
        for (all.planes) |p| {
            const own = if (p.info.plane_id == m.picture.id) &m.picture else if (m.layer != null and p.info.plane_id == m.layer.?.id) &m.layer.? else continue;
            const found = p.props.find(fd, "COLOR_RANGE") orelse continue;
            if (try drm.enumValue(gpa, fd, found.id, "YCbCr full range")) |full| own.range = .{ .prop = found.id, .full = full };
        }

        try m.setMode(m.mode);
        return m;
    }

    fn setMode(m: *Monitor, mode: drm.Mode) drm.Error!void {
        const blob = try m.makeBlob(std.mem.asBytes(&mode));
        m.dropBlob(m.mode_blob);
        m.mode_blob = blob;
        m.mode = mode;
    }

    fn makeBlob(m: *Monitor, bytes: []const u8) drm.Error!u32 {
        var blob: drm.CreateBlob = .{ .data = @intFromPtr(bytes.ptr), .length = @intCast(bytes.len) };
        try drm.call(m.fd, drm.request.create_blob, &blob);
        return blob.blob_id;
    }

    fn dropBlob(m: *Monitor, id: u32) void {
        var it = id;
        if (it != 0) drm.call(m.fd, drm.request.destroy_blob, &it) catch {};
    }

    /// What it would show for a wish; its own best if it can't do that.
    pub fn modeFor(m: *const Monitor, wish: Wish) drm.Mode {
        return pickMode(m.modes, wish) orelse pickMode(m.modes, .{}) orelse m.mode;
    }

    /// Another size or beat. The screen is dark for a moment. False: the card can't, and all is as before.
    /// After an error there is no picture any more.
    pub fn change(m: *Monitor, mode: drm.Mode, card: ?*Card) !bool {
        const old = m.mode;
        m.off();
        m.dropPictures();
        // What the card says of the old pictures is no news.
        _ = m.read() catch null;
        if (m.take(mode, card)) return true else |_| {}
        m.refusals += 1;
        try m.take(old, card);
        return false;
    }

    /// New pictures of the same size, the cursor's too: `setCursor` has to follow. Some cards lose the old ones
    /// while the computer sleeps. After an error there is no picture; it may be tried again.
    pub fn renew(m: *Monitor, card: ?*Card) !void {
        m.off();
        m.dropPictures();
        if (m.arrows) |*both| for (both) |*a| a.deinit(m.fd);
        m.arrows = null;
        m.arrow = 0;
        m.arrow_shown = 0;
        m.cursor = null;
        _ = m.read() catch null;
        if (m.layer != null) try m.makeArrows();
        try m.take(m.mode, card);
    }

    fn take(m: *Monitor, mode: drm.Mode, card: ?*Card) !void {
        try m.setMode(mode);
        if (card) |it| try m.useCard(it) else try m.useProcessor();
    }

    /// 100 is as bright as the monitor is.
    pub fn setBrightness(m: *Monitor, percent: u8) void {
        if (m.dim.prop == 0) return;
        var blob: u32 = 0;
        if (percent < 100) {
            const table = m.gpa.alloc([4]u16, m.dim.len) catch return;
            defer m.gpa.free(table);
            for (table, 0..) |*o, i| {
                const v = dimmed(@as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(m.dim.len - 1)), percent);
                o.* = .{ v, v, v, 0 };
            }
            blob = m.makeBlob(std.mem.sliceAsBytes(table)) catch return;
        }
        if (blob == 0 and m.dim.blob == 0) return;
        // The card keeps the old one as long as it needs it.
        m.dropBlob(m.dim.blob);
        m.dim.blob = blob;
        m.dim.news = true;
    }

    /// Never so dark that nothing can be read.
    fn dimmed(v: f32, percent: u8) u16 {
        const much = 0.25 + 0.75 * @as(f32, @floatFromInt(percent)) / 100;
        return @intFromFloat(@round(v * much * 65535));
    }

    /// The card's canvases go on the screen as they are. The card is asked whether it can show them;
    /// nothing changes yet. After an error, `useProcessor`.
    pub fn useCard(m: *Monitor, card: *Card) (drm.Error || @import("card.zig").Error)!void {
        std.debug.assert(m.from == .nobody);
        var can: drm.Cap = .{ .capability = drm.cap.modifiers };
        drm.call(m.fd, drm.request.get_cap, &can) catch {};
        try card.makeCanvases(2, m.mode.hdisplay, m.mode.vdisplay, m.modifiers orelse &.{});
        errdefer card.dropCanvases();
        var fbs: [2]u32 = @splat(0);
        errdefer for (fbs) |fb| if (fb != 0) drm.removeFb(m.fd, fb);
        for (&fbs, &card.canvases) |*fb, *c| {
            const planes = &c.planes;
            var q: drm.AddFb = .{ .width = planes.width, .height = planes.height, .format = planes.fourcc, .handles = @splat(0), .pitches = @splat(0) };
            for (0..planes.count) |i| {
                q.handles[i] = card.kernelHandle(c, i);
                q.pitches[i] = planes.strides[i];
                q.offsets[i] = planes.offsets[i];
                if (can.value != 0 and planes.modifier != @import("card.zig").unknown_modifier) {
                    q.modifiers[i] = planes.modifier;
                    q.flags = drm.fb_modifiers;
                }
            }
            try drm.call(m.fd, drm.request.add_fb, &q);
            fb.* = q.fb_id;
        }
        var c: drm.Commit = .{};
        try m.setUp(&c);
        m.picture.show(&c, m.crtc, fbs[0], 0, 0, m.mode.hdisplay, m.mode.vdisplay);
        if (m.layer) |l| l.hide(&c);
        try c.send(m.fd, drm.atomic_flag.test_only | drm.atomic_flag.allow_modeset);
        m.from = .{ .card = .{ .card = card, .fbs = fbs } };
    }

    /// The processor's pictures are copied to where the card can reach them.
    pub fn useProcessor(m: *Monitor) drm.Error!void {
        std.debug.assert(m.from == .nobody);
        const w = m.mode.hdisplay;
        const h = m.mode.vdisplay;
        var first: drm.Dumb = try .init(m.fd, w, h, drm.format.xrgb8888);
        errdefer first.deinit(m.fd);
        // Only when both are there: a refusal in the middle would leave half a pair behind.
        const second: drm.Dumb = try .init(m.fd, w, h, drm.format.xrgb8888);
        m.from = .{ .sheets = .{ .both = .{ .{ .dumb = first }, .{ .dumb = second } } } };
    }

    /// Lets go of everything. The screen goes back to whoever comes next.
    pub fn deinit(m: *Monitor) void {
        m.off();
        if (m.arrows) |*both| for (both) |*a| a.deinit(m.fd);
        m.dropPictures();
        if (m.modifiers) |list| m.gpa.free(list);
        m.gpa.free(m.modes);
        m.dropBlob(m.mode_blob);
        m.dropBlob(m.dim.blob);
        m.* = undefined;
    }

    /// Nobody looks: the monitor may sleep. The next picture turns it on again. False: the card won't, and the
    /// last picture stays.
    pub fn rest(m: *Monitor) bool {
        if (!m.ready) return true;
        var c: drm.Commit = .{};
        c.set(m.crtc, m.crtc_active, 0);
        const flag = drm.atomic_flag;
        c.send(m.fd, flag.test_only | flag.allow_modeset) catch return false;
        c.send(m.fd, flag.allow_modeset) catch return false;
        m.ready = false;
        return true;
    }

    /// Off, in order, so no picture of ours is still being read when it is freed.
    fn off(m: *Monitor) void {
        if (!m.ready) return;
        m.ready = false;
        var c: drm.Commit = .{};
        m.picture.hide(&c);
        if (m.layer) |l| l.hide(&c);
        c.set(m.connector, m.connector_crtc, 0);
        c.set(m.crtc, m.crtc_active, 0);
        c.set(m.crtc, m.crtc_mode, 0);
        // Whoever comes next starts with the colours as they are.
        if (m.dim.blob != 0) c.set(m.crtc, m.dim.prop, 0);
        c.send(m.fd, drm.atomic_flag.allow_modeset) catch {};
    }

    fn dropPictures(m: *Monitor) void {
        switch (m.from) {
            .nobody => {},
            .card => |*it| {
                for (it.fbs) |fb| drm.removeFb(m.fd, fb);
                it.card.dropCanvases();
            },
            .sheets => |*it| for (&it.both) |*s| {
                s.behind.deinit(m.gpa);
                s.dumb.deinit(m.fd);
            },
        }
        m.from = .nobody;
    }

    /// What people know it by.
    pub fn label(m: *const Monitor) []const u8 {
        return m.label_buf[0..m.label_len];
    }

    pub fn name(m: *const Monitor) []const u8 {
        return m.name_buf[0..m.name_len];
    }

    pub fn driver(m: *const Monitor) []const u8 {
        return m.driver_buf[0..m.driver_len];
    }

    pub fn bounds(m: *const Monitor) Rect {
        return .of(0, 0, m.mode.hdisplay, m.mode.vdisplay);
    }

    /// The cursor's picture, or null for none. It must stay as it is until the next call.
    pub fn setCursor(m: *Monitor, cursor: ?*const Image) void {
        m.cursor = cursor;
        const image = cursor orelse return;
        if (m.layer == null) return;
        if (m.arrows == null) m.makeArrows() catch {
            m.refusals += 1;
            m.layer = null;
            return;
        };
        if (!m.fits(image)) return;
        m.arrow = 1 - m.arrow_shown;
        const a = &m.arrows.?[m.arrow];
        for (0..a.height) |y| {
            const row = a.row(y)[0..a.width];
            @memset(row, 0);
            if (y < image.height) @memcpy(row[0..image.width], image.pixels[y * image.width ..][0..image.width]);
        }
    }

    fn makeArrows(m: *Monitor) drm.Error!void {
        // Cards take only the size they name.
        var w: drm.Cap = .{ .capability = drm.cap.cursor_width };
        var h: drm.Cap = .{ .capability = drm.cap.cursor_height };
        drm.call(m.fd, drm.request.get_cap, &w) catch {};
        drm.call(m.fd, drm.request.get_cap, &h) catch {};
        if (w.value == 0) w.value = 64;
        if (h.value == 0) h.value = 64;
        if (w.value > 1024 or h.value > 1024) return error.Refused;
        var a: drm.Dumb = try .init(m.fd, @intCast(w.value), @intCast(h.value), drm.format.argb8888);
        errdefer a.deinit(m.fd);
        const b: drm.Dumb = try .init(m.fd, @intCast(w.value), @intCast(h.value), drm.format.argb8888);
        m.arrows = .{ a, b };
    }

    fn fits(m: *const Monitor, image: *const Image) bool {
        const a = (m.arrows orelse return false)[0];
        return image.width <= a.width and image.height <= a.height;
    }

    /// The cursor has to be drawn into the picture: there is no layer, or it is too large for it.
    pub fn inPicture(m: *const Monitor) bool {
        const image = m.cursor orelse return false;
        return m.layer == null or !m.fits(image);
    }

    /// Someone else had the screen: set everything up again at the next picture.
    pub fn lost(m: *Monitor) void {
        m.ready = false;
    }

    /// Hands over the newest picture: the card's own, or the painter's pixels. The card answers with
    /// an event once it is shown. After an error, call it again later.
    pub fn present(m: *Monitor, painter: *const paint.Painter) drm.Error!void {
        if (m.from == .sheets) for (&m.from.sheets.both) |*s| {
            for (painter.damage.rects()) |r| m.changed(s, r);
            s.behind.roughen(64);
        };
        while (true) {
            var sheet: usize = 0;
            var fence: ?sys.fd_t = null;
            const fb = switch (m.from) {
                .nobody => unreachable,
                .card => |*it| fb: {
                    if (it.card.fence) |fd| if (!sync.done(fd)) {
                        if (m.picture.fence != 0) fence = fd else sync.wait(fd, std.time.ns_per_s);
                    };
                    break :fb it.fbs[it.card.newest];
                },
                .sheets => |*it| fb: {
                    // A moved cursor alone needs no new picture.
                    const now = &it.both[it.last];
                    const same = m.ready and !m.inPicture() and now.cursor.empty() and now.behind.empty() and !now.stale;
                    sheet = if (same) it.last else 1 - it.last;
                    if (!same) m.copy(&it.both[sheet], painter.pixels);
                    break :fb it.both[sheet].dumb.fb;
                },
            };
            m.commit(fb, fence) catch |err| {
                if (err != error.Refused) return err;
                m.refusals += 1;
                if (m.dim.news and m.ready) {
                    // It stays as bright as it is.
                    m.dim.prop = 0;
                    m.dim.news = false;
                    continue;
                }
                if (fence != null) {
                    // Older drivers have the property and fail. Then we wait ourselves.
                    m.picture.fence = 0;
                    continue;
                }
                if (m.layer != null) {
                    // Perhaps it is only the cursor.
                    m.layer = null;
                    m.ready = false;
                    continue;
                }
                if (m.ready) {
                    m.ready = false;
                    continue;
                }
                return err;
            };
            if (m.from == .sheets) m.from.sheets.last = sheet;
            m.arrow_shown = m.arrow;
            m.dim.news = false;
            m.ready = true;
            return;
        }
    }

    fn changed(m: *Monitor, s: *Sheet, r: Rect) void {
        s.behind.add(m.gpa, r) catch {
            s.stale = true;
        };
    }

    fn copy(m: *Monitor, s: *Sheet, pixels: []const u32) void {
        const width: usize = m.mode.hdisplay;
        // A cursor drawn into it last time goes.
        m.changed(s, s.cursor);
        s.cursor = .{};
        for (if (s.stale) &[_]Rect{m.bounds()} else s.behind.rects()) |r| {
            const x: usize = @intCast(r.x0);
            const n: usize = @intCast(r.width());
            for (@intCast(r.y0)..@intCast(r.y1)) |y| @memcpy(s.dumb.row(y)[x..][0..n], pixels[y * width + x ..][0..n]);
        }
        s.behind.clear();
        s.stale = false;
        if (!m.inPicture()) return;
        const cursor = m.cursor.?;
        const at: Rect = .of(m.x - cursor.tip[0], m.y - cursor.tip[1], @intCast(cursor.width), @intCast(cursor.height));
        s.cursor = at.intersect(m.bounds());
        const r = s.cursor;
        if (r.empty()) return;
        for (@intCast(r.y0)..@intCast(r.y1)) |y| for (@intCast(r.x0)..@intCast(r.x1)) |x| {
            // The cursor's corner may lie outside the screen, so its place can be negative.
            const cx: usize = @intCast(@as(i64, @intCast(x)) - at.x0);
            const cy: usize = @intCast(@as(i64, @intCast(y)) - at.y0);
            const from = cursor.pixels[cy * cursor.width + cx];
            s.dumb.row(y)[x] = paint.over(from, pixels[y * width + x]);
        };
    }

    fn commit(m: *Monitor, fb: u32, fence: ?sys.fd_t) drm.Error!void {
        var c: drm.Commit = .{};
        if (!m.ready) try m.setUp(&c) else if (m.dim.news) c.set(m.crtc, m.dim.prop, m.dim.blob);
        m.picture.show(&c, m.crtc, fb, 0, 0, m.mode.hdisplay, m.mode.vdisplay);
        if (!m.ready) m.picture.setUp(&c);
        if (fence) |fd| c.set(m.picture.id, m.picture.fence, @intCast(fd));
        if (m.layer) |l| if (m.cursor != null and !m.inPicture()) {
            const a = &m.arrows.?[m.arrow];
            const tip = m.cursor.?.tip;
            l.show(&c, m.crtc, a.fb, m.x - tip[0], m.y - tip[1], a.width, a.height);
        } else l.hide(&c);
        if (!m.ready) if (m.layer) |l| l.setUp(&c);
        const flag = drm.atomic_flag;
        if (!m.ready) {
            // Asked first: a refusal here changes nothing on the screen.
            try c.send(m.fd, flag.test_only | flag.allow_modeset);
            return c.send(m.fd, flag.event | flag.allow_modeset);
        }
        return c.send(m.fd, flag.event | flag.nonblock);
    }

    /// Everything that only changes when the screen is taken over. Other monitors and layers go off:
    /// what the last desktop left there would stay.
    fn setUp(m: *Monitor, c: *drm.Commit) drm.Error!void {
        var arena_state: std.heap.ArenaAllocator = .init(m.gpa);
        defer arena_state.deinit();
        const all = try readAll(arena_state.allocator(), m.fd);
        // Every object's changes stay together, as `Commit` wants.
        for (all.planes) |p| {
            if (p.info.plane_id == m.picture.id or (m.layer != null and p.info.plane_id == m.layer.?.id)) continue;
            if (p.info.fb_id == 0 or !c.room(16)) continue;
            Plane.init(m.fd, p.info.plane_id, p.props).hide(c);
        }
        for (all.plugs) |p| {
            if (p.info.connector_id == m.connector or !c.room(16)) continue;
            const crtc = p.props.find(m.fd, "CRTC_ID") orelse continue;
            if (crtc.value != 0) c.set(p.info.connector_id, crtc.id, 0);
        }
        for (all.crtcs) |id| {
            if (id == m.crtc or !c.room(16)) continue;
            const props: drm.Properties = try .read(arena_state.allocator(), m.fd, id, drm.object.crtc);
            const active = props.find(m.fd, "ACTIVE") orelse continue;
            if (active.value == 0) continue;
            c.set(id, active.id, 0);
            if (props.find(m.fd, "MODE_ID")) |mode| c.set(id, mode.id, 0);
        }
        c.set(m.connector, m.connector_crtc, m.crtc);
        if (m.range) |r| c.set(m.connector, r.prop, r.full);
        // "link-status" says the cable's connection was lost, as after sleep. 0 asks for a new one.
        for (all.plugs) |p| if (p.info.connector_id == m.connector) p.props.reset(m.fd, c, m.connector, &.{ "HDR_OUTPUT_METADATA", "Colorspace", "link-status" });
        c.set(m.crtc, m.crtc_mode, m.mode_blob);
        c.set(m.crtc, m.crtc_active, 1);
        // The last desktop's night colours and changing refresh rate stay behind too.
        const own: drm.Properties = try .read(arena_state.allocator(), m.fd, m.crtc, drm.object.crtc);
        own.reset(m.fd, c, m.crtc, &.{ "DEGAMMA_LUT", "CTM", "VRR_ENABLED" });
        if (m.dim.blob != 0) c.set(m.crtc, m.dim.prop, m.dim.blob) else own.reset(m.fd, c, m.crtc, &.{"GAMMA_LUT"});
    }

    /// When a picture of ours was shown, in nanoseconds of the monotonic clock. Null: no news.
    pub fn read(m: *Monitor) drm.Error!?u64 {
        var shown: ?u64 = null;
        var buf: [1024]u8 align(8) = undefined;
        while (true) {
            const got = sys.read(m.fd, &buf) catch |err| switch (err) {
                error.Interrupted => continue,
                error.WouldBlock => return shown,
                else => return error.Gone,
            };
            var at: usize = 0;
            while (got - at >= @sizeOf(drm.Event)) {
                const base = std.mem.bytesToValue(drm.Event, buf[at..][0..@sizeOf(drm.Event)]);
                if (base.length < @sizeOf(drm.Event) or base.length > got - at) break;
                if (base.type == drm.flip_complete and base.length >= @sizeOf(drm.FlipEvent)) {
                    const e = std.mem.bytesToValue(drm.FlipEvent, buf[at..][0..@sizeOf(drm.FlipEvent)]);
                    if (e.crtc_id == m.crtc or e.crtc_id == 0) shown = timeOf(e, sys.monoNs());
                }
                at += base.length;
            }
            if (got == 0) return shown;
        }
    }
};

const Plug = struct {
    info: drm.GetConnector,
    modes: []drm.Mode,
    props: drm.Properties,
    /// A bit for each CRTC that can feed it.
    crtcs: u32,
};
const PlaneInfo = struct { info: drm.GetPlane, props: drm.Properties, formats: []u32 };
const Everything = struct { crtcs: []u32, plugs: []Plug, planes: []PlaneInfo };

/// All the card has. Asked again each time: monitors come and go.
fn readAll(arena: Allocator, fd: sys.fd_t) drm.Error!Everything {
    var res: drm.Resources = .{};
    try drm.call(fd, drm.request.resources, &res);
    const crtcs = try arena.alloc(u32, res.count_crtcs);
    const connectors = try arena.alloc(u32, res.count_connectors);
    res.crtcs = @intFromPtr(crtcs.ptr);
    res.connectors = @intFromPtr(connectors.ptr);
    res.count_fbs = 0;
    res.count_encoders = 0;
    try drm.call(fd, drm.request.resources, &res);

    var plugs: std.ArrayList(Plug) = .empty;
    for (connectors[0..@min(connectors.len, res.count_connectors)]) |id| {
        // With room for no modes, the kernel asks the monitor what it can do.
        var q: drm.GetConnector = .{ .connector_id = id };
        drm.call(fd, drm.request.connector, &q) catch continue;
        // A list may grow between the two questions, so there is room to spare.
        const modes = try arena.alloc(drm.Mode, q.count_modes + 16);
        const encoders = try arena.alloc(u32, q.count_encoders + 4);
        q.modes = @intFromPtr(modes.ptr);
        q.encoders = @intFromPtr(encoders.ptr);
        q.count_modes = @intCast(modes.len);
        q.count_encoders = @intCast(encoders.len);
        q.count_props = 0;
        drm.call(fd, drm.request.connector, &q) catch continue;
        var mask: u32 = 0;
        for (encoders[0..@min(encoders.len, q.count_encoders)]) |e| {
            var enc: drm.GetEncoder = .{ .encoder_id = e };
            drm.call(fd, drm.request.encoder, &enc) catch continue;
            mask |= enc.possible_crtcs;
        }
        try plugs.append(arena, .{
            .info = q,
            .modes = modes[0..@min(modes.len, q.count_modes)],
            .props = try .read(arena, fd, id, drm.object.connector),
            .crtcs = mask,
        });
    }

    var count: drm.GetPlanes = .{};
    try drm.call(fd, drm.request.planes, &count);
    const ids = try arena.alloc(u32, count.count);
    count.planes = @intFromPtr(ids.ptr);
    try drm.call(fd, drm.request.planes, &count);
    var planes: std.ArrayList(PlaneInfo) = .empty;
    for (ids[0..@min(ids.len, count.count)]) |id| {
        var q: drm.GetPlane = .{ .plane_id = id };
        drm.call(fd, drm.request.plane, &q) catch continue;
        const formats = try arena.alloc(u32, q.count_formats);
        q.formats = @intFromPtr(formats.ptr);
        drm.call(fd, drm.request.plane, &q) catch continue;
        try planes.append(arena, .{ .info = q, .props = try .read(arena, fd, id, drm.object.plane), .formats = formats });
    }
    return .{ .crtcs = crtcs[0..@min(crtcs.len, res.count_crtcs)], .plugs = plugs.items, .planes = planes.items };
}

fn has(formats: []const u32, want: u32) bool {
    return std.mem.findScalar(u32, formats, want) != null;
}

fn plugName(buf: []u8, info: drm.GetConnector) []const u8 {
    // The kernel's names, by type number.
    const names = [_][]const u8{ "Unknown", "VGA", "DVI-I", "DVI-D", "DVI-A", "Composite", "SVIDEO", "LVDS", "Component", "DIN", "DP", "HDMI-A", "HDMI-B", "TV", "eDP", "Virtual", "DSI", "DPI", "Writeback", "SPI", "USB" };
    const kind = if (info.connector_type < names.len) names[info.connector_type] else names[0];
    return std.fmt.bufPrint(buf, "{s}-{d}", .{ kind, info.connector_type_id }) catch unreachable;
}

/// The monitor's own size (or the one asked for), as fast as it goes (or closest to what was asked).
fn pickMode(modes: []const drm.Mode, wish: Wish) ?drm.Mode {
    const size: [2]u32 = wish.size orelse for (modes) |m| {
        if (m.plain() and m.type & drm.Mode.preferred_type != 0) break .{ m.hdisplay, m.vdisplay };
    } else for (modes) |m| {
        if (m.plain()) break .{ m.hdisplay, m.vdisplay };
    } else return null;
    var best: ?drm.Mode = null;
    for (modes) |m| {
        if (!m.plain() or m.hdisplay != size[0] or m.vdisplay != size[1]) continue;
        const b = best orelse {
            best = m;
            continue;
        };
        const better = if (wish.mhz) |want| away(m.mhz(), want) < away(b.mhz(), want) else m.mhz() > b.mhz();
        if (better) best = m;
    }
    return best;
}

fn away(a: u32, b: u32) u32 {
    return if (a > b) a - b else b - a;
}

/// The name in what a monitor says about itself (EDID), or nothing.
fn labelIn(edid: []const u8) []const u8 {
    if (edid.len < 128) return "";
    for ([_]usize{ 54, 72, 90, 108 }) |at| {
        const d = edid[at..][0..18];
        if (d[0] != 0 or d[1] != 0 or d[2] != 0 or d[3] != 0xfc) continue;
        const end = std.mem.findScalar(u8, d[5..], '\n') orelse 13;
        const name = std.mem.trim(u8, d[5..][0..end], " ");
        // It goes to apps as text.
        for (name) |c| if (c < 0x20 or c > 0x7e) return "";
        return name;
    }
    return "";
}

test "a monitor's name is read, and nonsense isn't" {
    var edid: [128]u8 = @splat(0);
    edid[72 + 3] = 0xfc;
    @memcpy(edid[72 + 5 ..][0..13], "LG ULTRA\n    ");
    try std.testing.expectEqualStrings("LG ULTRA", labelIn(&edid));
    edid[72 + 6] = 7;
    try std.testing.expectEqualStrings("", labelIn(&edid));
    try std.testing.expectEqualStrings("", labelIn(edid[0..100]));
}

test "a time the driver can't mean isn't believed" {
    const s = std.time.ns_per_s;
    var e = std.mem.zeroes(drm.FlipEvent);
    e.sec = 100;
    e.usec = 5;
    try std.testing.expectEqual(100 * s + 5000, timeOf(e, 100 * s + 9000));
    try std.testing.expectEqual(100 * s + 5000, timeOf(e, 100 * s + 5000));
    // Not yet, long ago, or none at all.
    try std.testing.expectEqual(99 * s, timeOf(e, 99 * s));
    try std.testing.expectEqual(102 * s, timeOf(e, 102 * s));
    e.sec = 0;
    e.usec = 0;
    try std.testing.expectEqual(500 * s, timeOf(e, 500 * s));
}

test "dimmed, black stays black, and the darkest can still be read" {
    try std.testing.expectEqual(0, Monitor.dimmed(0, 10));
    try std.testing.expectEqual(65535, Monitor.dimmed(1, 100));
    try std.testing.expect(Monitor.dimmed(1, 10) > 20000);
    try std.testing.expect(Monitor.dimmed(1, 50) < Monitor.dimmed(1, 60));
}

test "the monitor's own size at its fastest, or what was asked for" {
    const make = struct {
        fn make(w: u16, h: u16, hz: u32, flags: u32, kind: u32) drm.Mode {
            var m = std.mem.zeroes(drm.Mode);
            m.hdisplay = w;
            m.vdisplay = h;
            m.htotal = 1000;
            m.vtotal = 1000;
            m.clock = hz * 1000;
            m.flags = flags;
            m.type = kind;
            return m;
        }
    }.make;
    const modes = [_]drm.Mode{ make(2560, 1440, 60, 0, 8), make(2560, 1440, 144, 0, 0), make(2560, 1440, 240, 1 << 4, 0), make(1920, 1080, 240, 0, 0), make(1920, 1080, 60, 0, 0) };
    try std.testing.expectEqual(@as(u32, 144_000), pickMode(&modes, .{}).?.mhz());
    try std.testing.expectEqual(@as(u32, 240_000), pickMode(&modes, .{ .size = .{ 1920, 1080 } }).?.mhz());
    try std.testing.expectEqual(@as(u32, 60_000), pickMode(&modes, .{ .size = .{ 1920, 1080 }, .mhz = 59_940 }).?.mhz());
    try std.testing.expect(pickMode(&modes, .{ .size = .{ 800, 600 } }) == null);
}

/// A kernel that gives so many pictures and no more, to see what is left after a refusal.
const Few = struct {
    threadlocal var left: usize = 0;
    threadlocal var held: isize = 0;

    fn answer(req: u32, arg: *anyopaque) drm.Error!void {
        switch (req) {
            drm.request.create_dumb => {
                if (left == 0) return error.OutOfMemory;
                left -= 1;
                held += 1;
                const q: *drm.CreateDumb = @ptrCast(@alignCast(arg));
                q.handle = 1;
                q.pitch = q.width * 4;
                q.size = @as(u64, q.pitch) * q.height;
            },
            drm.request.destroy_dumb => held -= 1,
            else => {},
        }
    }
};

test "after a refusal in the middle there is no half pair of pictures or arrows" {
    const t = std.testing;
    const fd: sys.fd_t = @intCast(std.os.linux.memfd_create("few", 0));
    defer sys.close(fd);
    _ = std.os.linux.ftruncate(fd, 1 << 23);
    drm.pretend = &Few.answer;
    defer drm.pretend = null;
    var mode = std.mem.zeroes(drm.Mode);
    mode.hdisplay = 64;
    mode.vdisplay = 64;
    for (0..2) |given| {
        var m: Monitor = .{ .gpa = t.allocator, .fd = fd, .connector = 1, .crtc = 1, .mode = mode, .mode_blob = 0, .connector_crtc = 0, .range = null, .crtc_mode = 0, .crtc_active = 0, .picture = .{ .id = 1 }, .layer = null };
        Few.held = 0;
        Few.left = given;
        try t.expectError(error.OutOfMemory, m.useProcessor());
        try t.expect(m.from == .nobody);
        Few.left = given;
        try t.expectError(error.OutOfMemory, m.makeArrows());
        try t.expect(m.arrows == null);
        try t.expectEqual(0, Few.held);
    }
}
