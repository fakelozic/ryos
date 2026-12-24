//! One app, and what each of its requests does. `Connection` has checked the form of a request
//! before it gets here; here the meaning is checked.

const std = @import("std");
const zui = @import("zui");
const wl = zui.wl;
const p = wl.protocol;
const sys = zui.os.sys;
const linux = std.os.linux;
const Allocator = std.mem.Allocator;
const wire = @import("wire.zig");
const op = wire.op;
const Request = wire.Request;
const objects = @import("objects.zig");
const Rect = @import("region.zig").Rect;
const Region = @import("region.zig").Region;
const Surface = @import("surface.zig").Surface;
const Window = @import("window.zig").Window;
const Edges = @import("arrange.zig").Edges;
const Server = @import("server.zig").Server;
const popup = @import("popup.zig");
const Positioner = popup.Positioner;
const Source = @import("share.zig").Source;
const cursor = @import("cursor.zig");
const more = @import("more");
const card_mod = @import("card.zig");
const sync = @import("sync.zig");
const Rest = @import("rest.zig").Rest;
const Hold = @import("hold.zig").Hold;
const Lock = @import("lock.zig").Lock;
const foreign = @import("foreign.zig");
const layer_mod = @import("layer.zig");
const Shell = @import("shell.zig").Shell;
const X11 = @import("x11_wm.zig").Manager;

/// The most surfaces one app may have.
const max_surfaces = 4096;
/// The most times one app may ask for the screen, the mouse, the keyboard or the clipboard.
const max_same = 64;
/// The largest side of a picture.
const max_side = 16384;
/// What one app may cost before the others get their turn: about this many copied pixels.
const turn_budget = 1 << 22;
/// What a request costs beside its pixels.
const request_cost = 256;

/// What apps may use, in the order of the registry: number i + 1 is `globals[i]`.
pub const globals = [_]struct { *const wl.Interface, u32 }{
    .{ &p.wl_compositor.interface, 6 },
    .{ &p.wl_subcompositor.interface, 1 },
    .{ &p.wl_shm.interface, 2 },
    .{ &p.wl_output.interface, 4 },
    .{ &p.xdg_wm_base.interface, 6 },
    .{ &p.zxdg_decoration_manager_v1.interface, 1 },
    .{ &p.wp_viewporter.interface, 1 },
    .{ &p.wp_fractional_scale_manager_v1.interface, 1 },
    .{ &p.zxdg_output_manager_v1.interface, 3 },
    .{ &p.xdg_activation_v1.interface, 1 },
    .{ &p.wl_seat.interface, 9 },
    .{ &p.wp_cursor_shape_manager_v1.interface, 1 },
    .{ &p.wl_data_device_manager.interface, 3 },
    .{ &more.zwp_primary_selection_device_manager_v1.interface, 1 },
    .{ &more.zwp_relative_pointer_manager_v1.interface, 1 },
    .{ &more.zwp_pointer_constraints_v1.interface, 1 },
    .{ &more.wp_presentation.interface, 2 },
    .{ &p.zwlr_layer_shell_v1.interface, 3 },
    .{ &more.ryo_frost_manager_v1.interface, 2 },
    .{ &more.zwp_keyboard_shortcuts_inhibit_manager_v1.interface, 1 },
    .{ &more.ext_idle_notifier_v1.interface, 2 },
    .{ &more.zwp_idle_inhibit_manager_v1.interface, 1 },
    .{ &more.zxdg_exporter_v2.interface, 1 },
    .{ &more.zxdg_importer_v2.interface, 1 },
    .{ &more.wp_content_type_manager_v1.interface, 1 },
    .{ &more.wp_alpha_modifier_v1.interface, 1 },
    .{ &p.ext_background_effect_manager_v1.interface, 1 },
    .{ &p.ext_session_lock_manager_v1.interface, 1 },
    // Only for the panel.
    .{ &more.ryo_desk_v1.interface, 5 },
    .{ &more.ext_data_control_manager_v1.interface, 1 },
    // Only while the card draws.
    .{ &more.zwp_linux_dmabuf_v1.interface, 5 },
    .{ &more.wp_linux_drm_syncobj_manager_v1.interface, 1 },
    // Only for the X11 server.
    .{ &more.xwayland_shell_v1.interface, 1 },
};

/// Whether this app may see it, and the screen can do what it promises.
pub fn offeredTo(c: *const Client, interface: *const wl.Interface) bool {
    if (interface == &more.ryo_desk_v1.interface or interface == &more.ext_data_control_manager_v1.interface) return c.is_panel;
    if (interface == &more.xwayland_shell_v1.interface) return c.is_x11;
    return offered(c.server, interface);
}

/// Whether this screen can do what the global promises.
pub fn offered(server: *const Server, interface: *const wl.Interface) bool {
    if (interface == &more.zwp_linux_dmabuf_v1.interface) return server.formats >= 0;
    if (interface == &more.wp_linux_drm_syncobj_manager_v1.interface) return server.formats >= 0 and server.screen.card.?.timelines;
    return true;
}

pub const Client = struct {
    server: *Server,
    conn: wire.Connection,
    /// Callbacks to answer when the picture that was drawn is on the screen.
    due: std.ArrayList(u32) = .empty,
    /// The same for those who want to know exactly when.
    due_feedbacks: std.ArrayList(u32) = .empty,
    /// Its `wl_output` objects.
    outputs: std.ArrayList(u32) = .empty,
    /// Its `wl_pointer`, `wl_keyboard` and `wl_data_device` objects.
    pointers: std.ArrayList(u32) = .empty,
    keyboards: std.ArrayList(u32) = .empty,
    data_devices: std.ArrayList(u32) = .empty,
    /// Its objects for the marked text, and for how far the mouse went.
    marked_devices: std.ArrayList(u32) = .empty,
    /// The panel's objects that hear of every copy.
    watching: std.ArrayList(u32) = .empty,
    relatives: std.ArrayList(u32) = .empty,
    /// One of its windows has news for it.
    news: bool = false,
    surfaces: usize = 0,
    pixels: usize = 0,
    /// It has more to do than one turn allows.
    busy: bool = false,
    /// What it cost this turn.
    spent: u64 = 0,
    /// We started it to be the panel.
    is_panel: bool = false,
    /// We started it to lock the screen.
    is_lock: bool = false,
    /// It is the X11 server that shows the windows of older apps, and this is their window manager.
    x11: ?*X11 = null,
    is_x11: bool = false,
    /// So many of its units are 120 of ours: X11 apps count in the screen's pixels.
    own: u32 = 120,

    /// How many of its units are one of ours.
    pub fn per(c: *const Client) f64 {
        return @as(f64, @floatFromInt(c.own)) / 120;
    }

    fn inUnits(c: *const Client, n: i32) i32 {
        return if (c.own == 120) n else @intFromFloat(@round(@as(f64, @floatFromInt(n)) / c.per()));
    }

    pub fn gpa(c: *Client) Allocator {
        return c.server.gpa;
    }

    /// Frees all it had. The others don't notice.
    pub fn destroy(c: *Client) void {
        const g = c.gpa();
        c.conn.ended = true;
        if (c.x11) |m| m.client = null;
        c.server.focus.forgetClient(c);
        c.server.rest.forget(c, null);
        c.server.lock.gone(c);
        if (c.server.shell) |s| if (s.client == c) {
            c.server.shell = null;
            // What it kept awake for other apps went with it.
            c.server.rest.kept = .{};
        };
        for (c.server.windows.items) |w| if (w.surface.client == c) c.server.scene.vanish(c.server, w, .closed);
        for (c.server.layers.items) |w| if (w.surface.client == c) c.server.scene.vanish(c.server, w, .closed);
        for (c.conn.own.items) |*o| {
            switch (o.data) {
                .source => |s| s.unref(),
                .buffer => |b| {
                    b.destroyed = true;
                    b.unref();
                },
                else => {},
            }
            o.data = .none;
        }
        for (0..c.conn.objects.items.len) |id| {
            const o = &c.conn.objects.items[id];
            const data = o.data;
            switch (data) {
                .none, .lock => {},
                .region => |r| {
                    r.deinit(g);
                    g.destroy(r);
                },
                .positioner => |r| g.destroy(r),
                .source => |s| {
                    c.clipboardOf(s).gone(c.server, s);
                    s.unref();
                },
                .params => |it| {
                    it.planes.close();
                    g.destroy(it);
                },
                .timeline => |t| t.unref(),
                .lent => |e| e.destroy(),
                .taken => |i| i.destroy(),
                .hold => |h| {
                    c.server.focus.dropHold(c.server, h);
                    h.destroy(g);
                },
                .pool => |pool| pool.unref(),
                .buffer => |b| {
                    b.destroyed = true;
                    b.unref();
                },
                // Its other objects point at it too; only the surface itself counts.
                .surface => |s| if (s.id == id) s.destroy(),
            }
            o.data = .none;
        }
        std.debug.assert(c.surfaces == 0 and c.pixels == 0);
        for ([_]*std.ArrayList(u32){ &c.due, &c.due_feedbacks, &c.outputs, &c.pointers, &c.keyboards, &c.data_devices, &c.marked_devices, &c.watching, &c.relatives }) |list| list.deinit(g);
        c.conn.deinit();
        g.destroy(c);
    }

    /// Reads and does what the app asks, up to a limit, so a busy app can't hold up the others.
    /// True if there is more to do at once.
    pub fn work(c: *Client) bool {
        c.spent = 0;
        while (c.spent < turn_budget) {
            var r = c.conn.next() orelse {
                if (!c.conn.fill()) return false;
                // A picture must not come before what was said about its window.
                if (c.x11) |m| _ = m.work();
                continue;
            };
            defer r.done();
            c.spent += request_cost;
            c.handle(&r) catch |err| switch (err) {
                error.OutOfMemory => c.conn.outOfMemory(),
            };
        }
        return true;
    }

    /// Tells the app that a surface is on the screen, once.
    pub fn enter(c: *Client, s: *Surface) void {
        if (s.entered) return;
        s.entered = true;
        for (c.outputs.items) |id| c.conn.send(p.wl_surface, s.id, .{ .enter = .{ .output = id } });
    }

    fn handle(c: *Client, r: *Request) Allocator.Error!void {
        const conn = &c.conn;
        inline for (.{
            .{ p.wl_surface, onSurface },
            .{ p.wl_buffer, onBuffer },
            .{ p.wl_shm_pool, onPool },
            .{ p.wl_shm, onShm },
            .{ p.wl_region, onRegion },
            .{ p.wl_display, onDisplay },
            .{ p.wl_registry, onRegistry },
            .{ p.wl_compositor, onCompositor },
            .{ p.wl_subcompositor, onSubcompositor },
            .{ p.wl_subsurface, onSubsurface },
            .{ p.wl_output, onOutput },
            .{ p.xdg_wm_base, onWmBase },
            .{ p.xdg_surface, onXdgSurface },
            .{ p.xdg_toplevel, onToplevel },
            .{ p.xdg_popup, onPopup },
            .{ p.zwlr_layer_shell_v1, onLayers },
            .{ p.zwlr_layer_surface_v1, onLayer },
            .{ p.zxdg_decoration_manager_v1, onDecorations },
            .{ p.zxdg_toplevel_decoration_v1, onDecoration },
            .{ p.wp_viewporter, onViewporter },
            .{ p.wp_viewport, onViewport },
            .{ p.wp_fractional_scale_manager_v1, onFractionalManager },
            .{ p.wp_fractional_scale_v1, onFractional },
            .{ p.zxdg_output_manager_v1, onXdgOutputs },
            .{ more.ryo_desk_v1, Shell.onDesk },
            .{ more.xwayland_shell_v1, onX11Shell },
            .{ more.xwayland_surface_v1, onX11Surface },
            .{ more.ryo_frost_v1, onFrost },
            .{ more.zwp_keyboard_shortcuts_inhibit_manager_v1, onAllKeys },
            .{ more.zwp_keyboard_shortcuts_inhibitor_v1, onInhibitor },
            .{ more.ext_idle_notifier_v1, Rest.onNotifier },
            .{ more.ext_idle_notification_v1, Rest.onWatch },
            .{ more.zwp_idle_inhibit_manager_v1, Rest.onInhibitManager },
            .{ more.zwp_idle_inhibitor_v1, Rest.onInhibitor },
            .{ p.ext_session_lock_manager_v1, Lock.onManager },
            .{ p.ext_session_lock_v1, Lock.onLock },
            .{ p.ext_session_lock_surface_v1, Lock.onSurface },
            .{ more.ryo_frost_manager_v1, onFrostManager },
            .{ more.wp_content_type_manager_v1, onContents },
            .{ more.wp_content_type_v1, onContent },
            .{ more.wp_alpha_modifier_v1, onOpacities },
            .{ more.wp_alpha_modifier_surface_v1, onOpacity },
            .{ p.ext_background_effect_manager_v1, onEffects },
            .{ p.ext_background_effect_surface_v1, onEffect },
            .{ more.zxdg_exporter_v2, onExporter },
            .{ more.zxdg_exported_v2, onExported },
            .{ more.zxdg_importer_v2, onImporter },
            .{ more.zxdg_imported_v2, onImported },
            .{ p.xdg_activation_v1, onActivation },
            .{ p.xdg_activation_token_v1, onToken },
            .{ p.xdg_positioner, onPositioner },
            .{ p.wl_seat, onSeat },
            .{ p.wl_pointer, onPointer },
            .{ p.wl_keyboard, onKeyboard },
            .{ p.wp_cursor_shape_device_v1, onShape },
            .{ p.wl_data_device_manager, onDataManager },
            .{ p.wl_data_source, onSource },
            .{ p.wl_data_device, onDataDevice },
            .{ p.wl_data_offer, onOffer },
            .{ more.zwp_linux_buffer_params_v1, onParams },
            .{ more.wp_linux_drm_syncobj_surface_v1, onSyncSurface },
            .{ more.wp_linux_drm_syncobj_timeline_v1, onTimeline },
            .{ more.wp_linux_drm_syncobj_manager_v1, onSyncManager },
            .{ more.zwp_linux_dmabuf_v1, onDmabuf },
            .{ more.wp_presentation, onPresentation },
            .{ more.zwp_locked_pointer_v1, onHold },
            .{ more.zwp_confined_pointer_v1, onHold },
            .{ more.zwp_pointer_constraints_v1, onConstraints },
            .{ more.zwp_relative_pointer_manager_v1, onRelativeManager },
            .{ more.zwp_relative_pointer_v1, onRelative },
            .{ more.zwp_primary_selection_device_manager_v1, onMarkedManager },
            .{ more.zwp_primary_selection_source_v1, onMarkedSource },
            .{ more.zwp_primary_selection_device_v1, onMarkedDevice },
            .{ more.zwp_primary_selection_offer_v1, onMarkedOffer },
            .{ more.ext_data_control_manager_v1, onControl },
            .{ more.ext_data_control_source_v1, onKept },
            .{ more.ext_data_control_device_v1, onWatching },
            .{ more.ext_data_control_offer_v1, onSeen },
        }) |entry| if (r.is(entry[0])) {
            try entry[1](c, r);
            break;
        };
        if (r.info.destructor and !conn.ended) conn.delete(r.id);
    }

    // ── the display and the list of globals ──────────────────────────────────────────────────

    fn onDisplay(c: *Client, r: *Request) Allocator.Error!void {
        const id = r.newId(0);
        switch (r.opcode) {
            op(p.wl_display, "sync") => {
                c.conn.send(p.wl_callback, id, .{ .done = .{ .callback_data = c.server.serial } });
                c.conn.delete(id);
            },
            op(p.wl_display, "get_registry") => for (globals, 1..) |g, name| if (offeredTo(c, g[0])) {
                c.conn.send(p.wl_registry, id, .{ .global = .{ .name = @intCast(name), .interface = g[0].name, .version = g[1] } });
            },
            else => {},
        }
    }

    fn onRegistry(c: *Client, r: *Request) Allocator.Error!void {
        const name = r.uint(0);
        const version = r.uint(2);
        const known = name >= 1 and name <= globals.len and offeredTo(c, globals[name - 1][0]);
        if (!known or !std.mem.eql(u8, globals[name - 1][0].name, r.string(1)) or version == 0 or version > globals[name - 1][1]) {
            return c.conn.fail(r.id, p.wl_display.Error.invalid_object, "there is no global {d} with version {d}", .{ name, version });
        }
        const id = r.newId(3);
        const interface = globals[name - 1][0];
        if (!c.conn.adopt(id, interface, version)) return;
        if (interface == &p.wl_shm.interface) {
            for ([_]u32{ p.wl_shm.Format.argb8888, p.wl_shm.Format.xrgb8888 }) |f| c.conn.send(p.wl_shm, id, .{ .format = .{ .format = f } });
        }
        if (interface == &p.wl_output.interface) try c.newOutput(id);
        if (interface == &p.wl_seat.interface) {
            c.conn.send(p.wl_seat, id, .{ .capabilities = .{ .capabilities = p.wl_seat.Capability.pointer | p.wl_seat.Capability.keyboard } });
            c.conn.send(p.wl_seat, id, .{ .name = .{ .name = "seat0" } });
        }
        if (interface == &more.ryo_desk_v1.interface) Shell.begin(c, id);
        if (interface == &more.ryo_frost_manager_v1.interface) {
            c.conn.send(more.ryo_frost_manager_v1, id, .{ .can = .{ .on = @intFromBool(c.server.screen.card != null) } });
        }
        if (interface == &p.ext_background_effect_manager_v1.interface) {
            const I = p.ext_background_effect_manager_v1;
            c.conn.send(I, id, .{ .capabilities = .{ .flags = if (c.server.screen.card != null) I.Capability.blur else 0 } });
        }
        if (interface == &more.wp_presentation.interface) {
            c.conn.send(more.wp_presentation, id, .{ .clock_id = .{ .clk_id = @backingInt(linux.CLOCK.MONOTONIC) } });
        }
        if (interface == &more.zwp_linux_dmabuf_v1.interface and version < 4) c.oldFormats(id, version);
    }

    /// Notes an object that events go to. False: there are too many.
    fn note(c: *Client, list: *std.ArrayList(u32), id: u32) Allocator.Error!bool {
        if (list.items.len == max_same) {
            c.conn.outOfMemory();
            return false;
        }
        try list.append(c.gpa(), id);
        return true;
    }

    fn unnote(list: *std.ArrayList(u32), id: u32) void {
        if (std.mem.findScalar(u32, list.items, id)) |i| _ = list.swapRemove(i);
    }

    // ── the screen ───────────────────────────────────────────────────────────────────────────

    fn newOutput(c: *Client, id: u32) Allocator.Error!void {
        const screen = &c.server.screen;
        const conn = &c.conn;
        if (!try c.note(&c.outputs, id)) return;
        const O = p.wl_output;
        conn.send(O, id, .{ .geometry = .{ .x = 0, .y = 0, .physical_width = 0, .physical_height = 0, .subpixel = O.Subpixel.unknown, .make = "ryo-cage", .model = screen.name, .transform = O.Transform.normal } });
        c.sayModes(id);
        conn.send(O, id, .{ .name = .{ .name = screen.name } });
        conn.send(O, id, .{ .description = .{ .description = screen.about } });
        conn.send(O, id, .{ .done = .{} });
        for (conn.objects.items) |o| if (o.interface == &p.wl_surface.interface and o.data == .surface and o.data.surface.entered) {
            conn.send(p.wl_surface, o.data.surface.id, .{ .enter = .{ .output = id } });
        };
    }

    /// All it can show, and last what it shows now: some apps believe the last one.
    fn sayModes(c: *Client, id: u32) void {
        const screen = &c.server.screen;
        const O = p.wl_output;
        var best = screen.modes.len == 0;
        for (screen.modes) |m| {
            if (m.width == screen.width and m.height == screen.height and m.mhz == screen.mhz) {
                best = best or m.best;
                continue;
            }
            c.conn.send(O, id, .{ .mode = .{ .flags = if (m.best) O.Mode.preferred else 0, .width = @intCast(m.width), .height = @intCast(m.height), .refresh = @intCast(m.mhz) } });
        }
        c.conn.send(O, id, .{ .mode = .{ .flags = if (best) O.Mode.current | O.Mode.preferred else O.Mode.current, .width = @intCast(screen.width), .height = @intCast(screen.height), .refresh = @intCast(screen.mhz) } });
        c.conn.send(O, id, .{ .scale = .{ .factor = c.wholeScale() } });
    }

    /// X11 apps make themselves larger.
    fn wholeScale(c: *const Client) i32 {
        return if (c.is_x11) 1 else c.server.screen.wholeScale();
    }

    /// The screen has another size or scale: the app hears of it, and which pictures are sharp now.
    pub fn screenChanged(c: *Client) void {
        const screen = &c.server.screen;
        if (c.x11) |m| m.rescale();
        for (c.conn.objects.items, 0..) |o, id| if (o.interface == &p.zxdg_output_v1.interface) c.saySize(@intCast(id));
        for (c.outputs.items) |id| {
            c.sayModes(id);
            c.conn.send(p.wl_output, id, .{ .done = .{} });
        }
        for (c.conn.objects.items) |o| if (o.interface == &p.wl_surface.interface and o.data == .surface) {
            const s = o.data.surface;
            c.conn.send(p.wl_surface, s.id, .{ .preferred_buffer_scale = .{ .factor = c.wholeScale() } });
            if (s.fractional_id != 0) c.conn.send(p.wp_fractional_scale_v1, s.fractional_id, .{ .preferred_scale = .{ .scale = screen.scale } });
        };
    }

    fn saySize(c: *Client, id: u32) void {
        const area: Rect = if (c.is_x11) .of(0, 0, @intCast(c.server.screen.width), @intCast(c.server.screen.height)) else c.server.screen.logical();
        c.conn.send(p.zxdg_output_v1, id, .{ .logical_size = .{ .width = area.width(), .height = area.height() } });
    }

    fn onOutput(c: *Client, r: *Request) Allocator.Error!void {
        // `release` is all there is.
        unnote(&c.outputs, r.id);
    }

    fn onXdgOutputs(c: *Client, r: *Request) Allocator.Error!void {
        if (r.opcode != op(p.zxdg_output_manager_v1, "get_xdg_output")) return;
        const screen = &c.server.screen;
        const area = screen.logical();
        const id = r.newId(0);
        const X = p.zxdg_output_v1;
        c.conn.send(X, id, .{ .logical_position = .{ .x = area.x0, .y = area.y0 } });
        c.saySize(id);
        c.conn.send(X, id, .{ .name = .{ .name = screen.name } });
        c.conn.send(X, id, .{ .description = .{ .description = screen.about } });
        if (r.version < 3) c.conn.send(X, id, .{ .done = .{} }) else c.conn.send(p.wl_output, r.object(1), .{ .done = .{} });
    }

    // ── memory ───────────────────────────────────────────────────────────────────────────────

    fn onShm(c: *Client, r: *Request) Allocator.Error!void {
        if (r.opcode != op(p.wl_shm, "create_pool")) return;
        const E = p.wl_shm.Error;
        const size = r.int(2);
        if (size <= 0) return c.conn.fail(r.id, E.invalid_stride, "a pool of {d} bytes", .{size});
        const fd = r.takeFd(1);
        // Only files that live in memory can be sealed. Any other could make a read wait, and with
        // it everybody's windows.
        const get_seals = 1034;
        _ = sys.check(linux.fcntl(fd, get_seals, 0)) catch {
            sys.close(fd);
            return c.conn.fail(r.id, E.invalid_fd, "a pool must be a file in memory (memfd or tmpfs)", .{});
        };
        const pool = c.gpa().create(objects.Pool) catch |err| {
            sys.close(fd);
            return err;
        };
        pool.* = .{ .gpa = c.gpa(), .fd = fd, .size = @intCast(size) };
        c.conn.setData(r.newId(0), .{ .pool = pool });
    }

    fn onPool(c: *Client, r: *Request) Allocator.Error!void {
        const E = p.wl_shm.Error;
        const pool = r.data.pool;
        switch (r.opcode) {
            op(p.wl_shm_pool, "create_buffer") => {
                const offset = r.int(1);
                const width = r.int(2);
                const height = r.int(3);
                const stride = r.int(4);
                const format = r.uint(5);
                if (format != p.wl_shm.Format.argb8888 and format != p.wl_shm.Format.xrgb8888) {
                    return c.conn.fail(r.id, E.invalid_format, "format {x} isn't known", .{format});
                }
                const fits = offset >= 0 and width > 0 and height > 0 and @as(i64, stride) >= @as(i64, width) * 4 and
                    @as(i64, offset) + @as(i64, stride) * height <= pool.size;
                if (!fits or width > max_side or height > max_side) {
                    return c.conn.fail(r.id, E.invalid_stride, "a {d}x{d} buffer with stride {d} at {d} in {d} bytes", .{ width, height, stride, offset, pool.size });
                }
                const b = try c.gpa().create(objects.Buffer);
                const id = r.newId(0);
                b.* = .{
                    .gpa = c.gpa(),
                    .conn = &c.conn,
                    .id = id,
                    .from = .{ .memory = .{ .pool = pool, .offset = @intCast(offset), .stride = @intCast(stride) } },
                    .width = @intCast(width),
                    .height = @intCast(height),
                    .solid = format == p.wl_shm.Format.xrgb8888,
                };
                pool.refs += 1;
                c.conn.setData(id, .{ .buffer = b });
            },
            op(p.wl_shm_pool, "resize") => {
                const size = r.int(0);
                if (size < 0 or size < pool.size) return c.conn.fail(r.id, E.invalid_fd, "a pool can't get smaller", .{});
                pool.size = @intCast(size);
            },
            op(p.wl_shm_pool, "destroy") => pool.unref(),
            else => {},
        }
    }

    fn onBuffer(_: *Client, r: *Request) Allocator.Error!void {
        // `destroy` is all there is.
        r.data.buffer.destroyed = true;
        r.data.buffer.unref();
    }

    // ── surfaces ─────────────────────────────────────────────────────────────────────────────

    fn onCompositor(c: *Client, r: *Request) Allocator.Error!void {
        const id = r.newId(0);
        switch (r.opcode) {
            op(p.wl_compositor, "create_surface") => {
                if (c.surfaces == max_surfaces) return c.conn.outOfMemory();
                const s: *Surface = try .create(c, id);
                c.conn.setData(id, .{ .surface = s });
                c.conn.send(p.wl_surface, id, .{ .preferred_buffer_scale = .{ .factor = c.wholeScale() } });
                c.conn.send(p.wl_surface, id, .{ .preferred_buffer_transform = .{ .transform = 0 } });
            },
            op(p.wl_compositor, "create_region") => {
                const g = try c.gpa().create(Region);
                g.* = .{};
                c.conn.setData(id, .{ .region = g });
            },
            else => {},
        }
    }

    fn onRegion(c: *Client, r: *Request) Allocator.Error!void {
        const g = r.data.region;
        const add = r.opcode == op(p.wl_region, "add");
        if (add or r.opcode == op(p.wl_region, "subtract")) {
            const rect: Rect = .of(r.int(0), r.int(1), r.int(2), r.int(3));
            if (add) try g.add(c.gpa(), rect) else try g.subtract(c.gpa(), rect);
            if (g.rects().len > Region.max_rects) c.conn.fail(r.id, p.wl_display.Error.no_memory, "a region of too many parts", .{});
        } else {
            g.deinit(c.gpa());
            c.gpa().destroy(g);
        }
    }

    fn onSurface(c: *Client, r: *Request) Allocator.Error!void {
        const I = p.wl_surface;
        const s = r.data.surface;
        const conn = &c.conn;
        const g = c.gpa();
        switch (r.opcode) {
            op(I, "destroy") => s.destroy(),
            op(I, "attach") => {
                if ((r.int(1) != 0 or r.int(2) != 0) and r.version >= 5) {
                    return conn.fail(r.id, I.Error.invalid_offset, "attach with an offset", .{});
                }
                // Room for "none" and for a buffer that was destroyed right before.
                s.attach(if (conn.get(r.object(0))) |o| (if (o.data == .buffer) o.data.buffer else null) else null);
            },
            op(I, "damage") => try s.damage(.units, .of(r.int(0), r.int(1), r.int(2), r.int(3))),
            op(I, "damage_buffer") => try s.damage(.pixels, .of(r.int(0), r.int(1), r.int(2), r.int(3))),
            op(I, "frame") => try s.pending.callbacks.append(g, r.newId(0)),
            // Only meant to save work, and not always true: `paint.zig` says why it isn't used.
            op(I, "set_opaque_region") => s.pending.solid = if (c.regionOf(r.object(0))) |of| of.bounds() else .{},
            op(I, "set_input_region") => {
                const from = c.regionOf(r.object(0)) orelse return s.setInput(.everywhere);
                var copy: Region = .{};
                errdefer copy.deinit(g);
                try copy.copyFrom(g, from);
                s.setInput(.{ .region = copy });
            },
            op(I, "commit") => s.commit(),
            op(I, "set_buffer_transform") => {
                const t = r.int(0);
                if (t < 0 or t > 7) return conn.fail(r.id, I.Error.invalid_transform, "transform {d}", .{t});
                s.pending.transform = @intCast(t);
            },
            op(I, "set_buffer_scale") => {
                const scale = r.int(0);
                if (scale < 1) return conn.fail(r.id, I.Error.invalid_scale, "scale {d}", .{scale});
                s.pending.scale = scale;
            },
            // Moves the point of a cursor that clicks. No app we know does that.
            op(I, "offset") => {},
            else => {},
        }
    }

    fn regionOf(c: *Client, id: u32) ?*const Region {
        const o = c.conn.get(id) orelse return null;
        return if (o.data == .region) o.data.region else null;
    }

    /// The surface behind an argument. It is always there: an object of a dead surface has no data,
    /// and a `wl_surface` id dies with it.
    pub fn surfaceOf(c: *Client, id: u32) ?*Surface {
        const o = c.conn.get(id) orelse return null;
        return if (o.data == .surface) o.data.surface else null;
    }

    fn onSubcompositor(c: *Client, r: *Request) Allocator.Error!void {
        const I = p.wl_subcompositor;
        if (r.opcode != op(I, "get_subsurface")) return;
        const s = c.surfaceOf(r.object(1)) orelse return;
        const parent = c.surfaceOf(r.object(2)) orelse return;
        if (s.part != null) return c.conn.fail(r.id, I.Error.bad_surface, "wl_surface#{d} already is a part", .{s.id});
        if (parent.within(s)) return c.conn.fail(r.id, I.Error.bad_parent, "a surface can't be a part of itself", .{});
        if (!s.take(.part, r.id, I.Error.bad_surface)) return;
        parent.addPart(s) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.TooMany => return c.conn.fail(r.id, I.Error.bad_parent, "too many parts", .{}),
        };
        s.part_id = r.newId(0);
        c.conn.setData(s.part_id, .{ .surface = s });
    }

    fn onSubsurface(c: *Client, r: *Request) Allocator.Error!void {
        const I = p.wl_subsurface;
        if (r.data != .surface) return;
        const s = r.data.surface;
        const part = &s.part.?;
        switch (r.opcode) {
            op(I, "destroy") => {
                s.leaveParent();
                s.part = null;
                s.part_id = 0;
            },
            op(I, "set_position") => part.next_place = .{ r.int(0), r.int(1) },
            op(I, "place_above"), op(I, "place_below") => {
                const parent = part.parent orelse return;
                const other = c.surfaceOf(r.object(0)) orelse return;
                if (!parent.restack(s, other, if (r.opcode == op(I, "place_above")) .above else .below)) {
                    c.conn.fail(r.id, I.Error.bad_surface, "wl_surface#{d} isn't beside this part", .{other.id});
                }
            },
            op(I, "set_sync") => s.setSync(true),
            op(I, "set_desync") => s.setSync(false),
            else => {},
        }
    }

    // ── windows ──────────────────────────────────────────────────────────────────────────────

    /// Asks the app to answer once it has seen everything until now. False: it can't be asked.
    pub fn ping(c: *Client, serial: u32) bool {
        for (c.conn.objects.items, 0..) |o, id| if (o.interface == &p.xdg_wm_base.interface) {
            c.conn.send(p.xdg_wm_base, @intCast(id), .{ .ping = .{ .serial = serial } });
            return true;
        };
        return false;
    }

    fn onWmBase(c: *Client, r: *Request) Allocator.Error!void {
        const I = p.xdg_wm_base;
        if (r.opcode == op(I, "pong")) return c.server.focus.answered(c.server, c, r.uint(0));
        if (r.opcode == op(I, "create_positioner")) {
            const rules = try c.gpa().create(Positioner);
            rules.* = .{};
            return c.conn.setData(r.newId(0), .{ .positioner = rules });
        }
        if (r.opcode != op(I, "get_xdg_surface")) return;
        const s = c.surfaceOf(r.object(1)) orelse return;
        if (s.xdg_id != 0 or s.role == .part or s.role == .layer or s.role == .lock or s.role == .x11) return c.conn.fail(r.id, I.Error.role, "wl_surface#{d} already is something else", .{s.id});
        if (s.picture != null or s.pending.picture == .buffer) {
            return c.conn.fail(r.id, I.Error.invalid_surface_state, "wl_surface#{d} already has a picture", .{s.id});
        }
        _ = try Window.create(s);
        s.xdg_id = r.newId(0);
        c.conn.setData(s.xdg_id, .{ .surface = s });
    }

    fn onX11Shell(c: *Client, r: *Request) Allocator.Error!void {
        const I = more.xwayland_shell_v1;
        if (r.opcode != op(I, "get_xwayland_surface")) return;
        const s = c.surfaceOf(r.object(1)) orelse return;
        if (s.x11_id != 0) return c.conn.fail(r.id, I.Error.role, "wl_surface#{d} already is an X11 window", .{s.id});
        if (!s.take(.x11, r.id, I.Error.role)) return;
        s.x11_id = r.newId(0);
        c.conn.setData(s.x11_id, .{ .surface = s });
    }

    fn onX11Surface(c: *Client, r: *Request) Allocator.Error!void {
        const I = more.xwayland_surface_v1;
        if (r.data != .surface) return;
        const s = r.data.surface;
        if (r.opcode != op(I, "set_serial")) {
            s.x11_id = 0;
            return;
        }
        const serial = @as(u64, r.uint(1)) << 32 | r.uint(0);
        if (serial == 0) return c.conn.fail(r.id, I.Error.invalid_serial, "a window with the number 0", .{});
        if (s.x11_serial != 0 or s.window != null) return c.conn.fail(r.id, I.Error.already_associated, "wl_surface#{d} has its window already", .{s.id});
        s.x11_serial = serial;
    }

    fn onXdgSurface(c: *Client, r: *Request) Allocator.Error!void {
        const I = p.xdg_surface;
        if (r.data != .surface) return;
        const s = r.data.surface;
        const w = s.window.?;
        const conn = &c.conn;
        switch (r.opcode) {
            op(I, "destroy") => {
                if (w.toplevel_id != 0) return conn.fail(r.id, I.Error.defunct_role_object, "the window must be destroyed first", .{});
                w.destroy();
                s.xdg_id = 0;
            },
            op(I, "get_toplevel") => {
                if (w.toplevel_id != 0) return conn.fail(r.id, I.Error.already_constructed, "it is a window already", .{});
                if (!s.take(.window, r.id, I.Error.already_constructed)) return;
                w.kind = .window;
                w.toplevel_id = r.newId(0);
                conn.setData(w.toplevel_id, .{ .surface = s });
                const C = p.xdg_toplevel.WmCapabilities;
                const can = [_]u32{ std.mem.nativeToLittle(u32, C.maximize), std.mem.nativeToLittle(u32, C.fullscreen), std.mem.nativeToLittle(u32, C.minimize) };
                conn.send(p.xdg_toplevel, w.toplevel_id, .{ .wm_capabilities = .{ .capabilities = .{ .bytes = std.mem.sliceAsBytes(&can) } } });
            },
            op(I, "get_popup") => {
                if (w.toplevel_id != 0) return conn.fail(r.id, I.Error.already_constructed, "it is a menu already", .{});
                const W = p.xdg_wm_base.Error;
                const rules = conn.get(r.object(2)).?.data.positioner;
                if (!rules.complete()) return conn.fail(r.id, W.invalid_positioner, "the menu's place has no size or no rectangle", .{});
                const parent = c.surfaceOf(r.object(1)) orelse return conn.fail(r.id, W.invalid_popup_parent, "a menu without a window", .{});
                if (parent.window.?.kind == .none) return conn.fail(r.id, W.invalid_popup_parent, "a menu of something that is no window yet", .{});
                if (!s.take(.popup, r.id, I.Error.already_constructed)) return;
                if (!try w.joinParent(parent.window.?, rules.*)) return conn.fail(r.id, W.invalid_popup_parent, "too many menus inside each other", .{});
                w.toplevel_id = r.newId(0);
                conn.setData(w.toplevel_id, .{ .surface = s });
            },
            op(I, "set_window_geometry") => {
                if (w.kind == .none) return conn.fail(r.id, I.Error.not_constructed, "it is no window yet", .{});
                const rect: Rect = .of(r.int(0), r.int(1), r.int(2), r.int(3));
                if (rect.empty()) return conn.fail(r.id, I.Error.invalid_size, "a window of {d}x{d}", .{ r.int(2), r.int(3) });
                w.next_frame = rect;
            },
            op(I, "ack_configure") => {
                if (w.kind == .none) return conn.fail(r.id, I.Error.not_constructed, "it is no window yet", .{});
                if (!w.ack(r.uint(0))) conn.fail(r.id, I.Error.invalid_serial, "serial {d} was never sent", .{r.uint(0)});
            },
            else => {},
        }
    }

    fn onToplevel(c: *Client, r: *Request) Allocator.Error!void {
        const I = p.xdg_toplevel;
        if (r.data != .surface) return;
        const w = r.data.surface.window.?;
        switch (r.opcode) {
            op(I, "destroy") => {
                w.surface.dropWaiting();
                w.reset();
                c.conn.setData(w.decoration_id, .none);
                w.decoration_id = 0;
                w.wants_frame = false;
                w.toplevel_id = 0;
                w.kind = .none;
            },
            op(I, "set_title") => try w.setText(.title, r.string(0)),
            op(I, "set_app_id") => try w.setText(.app_id, r.string(0)),
            op(I, "set_max_size"), op(I, "set_min_size") => {
                if (r.int(0) < 0 or r.int(1) < 0) return c.conn.fail(r.id, I.Error.invalid_size, "a size of {d}x{d}", .{ r.int(0), r.int(1) });
                const it = if (r.opcode == op(I, "set_max_size")) &w.next_limits.max else &w.next_limits.min;
                it.* = .{ r.int(0), r.int(1) };
            },
            op(I, "set_parent") => {
                const to: ?*Window = if (c.surfaceOf(r.object(0))) |s| s.window.? else null;
                if (to) |up| if (up.isUnder(w)) return c.conn.fail(r.id, I.Error.invalid_parent, "a window that is its own dialog", .{});
                w.over = to;
                w.by = null;
                c.server.join(w);
                c.server.changed();
            },
            op(I, "set_maximized"), op(I, "unset_maximized") => {
                var to = w.want;
                to.maximized = r.opcode == op(I, "set_maximized");
                // In KDE it is one or the other.
                to.tile = .{};
                if (to.maximized == w.want.maximized) to = w.want;
                w.become(to, null);
            },
            op(I, "set_fullscreen"), op(I, "unset_fullscreen") => {
                var to = w.want;
                to.fullscreen = r.opcode == op(I, "set_fullscreen");
                w.become(to, null);
            },
            op(I, "set_minimized") => c.server.minimize(w),
            op(I, "move") => c.server.focus.startMove(c.server, w),
            op(I, "resize") => {
                const E = I.ResizeEdge;
                const sides: Edges = switch (r.uint(2)) {
                    E.none => return,
                    E.top => .{ .top = true },
                    E.bottom => .{ .bottom = true },
                    E.left => .{ .left = true },
                    E.right => .{ .right = true },
                    E.top_left => .{ .top = true, .left = true },
                    E.top_right => .{ .top = true, .right = true },
                    E.bottom_left => .{ .bottom = true, .left = true },
                    E.bottom_right => .{ .bottom = true, .right = true },
                    else => return c.conn.fail(r.id, I.Error.invalid_resize_edge, "no side has the number {d}", .{r.uint(2)}),
                };
                c.server.focus.startPull(c.server, w, sides);
            },
            // The window's own menu comes with the title bars.
            else => {},
        }
    }

    fn onPopup(c: *Client, r: *Request) Allocator.Error!void {
        const I = p.xdg_popup;
        if (r.data != .surface) return;
        const w = r.data.surface.window.?;
        switch (r.opcode) {
            op(I, "destroy") => {
                w.surface.dropWaiting();
                w.reset();
                w.leaveParent();
                w.toplevel_id = 0;
                w.kind = .none;
            },
            op(I, "grab") => {
                if (w.shown) return c.conn.fail(r.id, I.Error.invalid_grab, "it is shown already", .{});
                if (!w.closed and !try c.server.focus.addMenu(c.server, w)) w.dismiss();
            },
            op(I, "reposition") => {
                const rules = c.conn.get(r.object(0)).?.data.positioner;
                if (!rules.complete()) return c.conn.fail(r.id, p.xdg_wm_base.Error.invalid_positioner, "the menu's place has no size or no rectangle", .{});
                w.rules = rules.*;
                w.token = r.uint(1);
                w.tell();
            },
            else => {},
        }
    }

    fn onPositioner(c: *Client, r: *Request) Allocator.Error!void {
        const I = p.xdg_positioner;
        const rules = r.data.positioner;
        const bad = I.Error.invalid_input;
        switch (r.opcode) {
            op(I, "destroy") => c.gpa().destroy(rules),
            op(I, "set_size") => {
                if (r.int(0) <= 0 or r.int(1) <= 0) return c.conn.fail(r.id, bad, "a size of {d}x{d}", .{ r.int(0), r.int(1) });
                rules.size = .{ r.int(0), r.int(1) };
            },
            op(I, "set_anchor_rect") => {
                if (r.int(2) < 0 or r.int(3) < 0) return c.conn.fail(r.id, bad, "a rectangle of {d}x{d}", .{ r.int(2), r.int(3) });
                rules.anchor_rect = .{ r.int(0), r.int(1), r.int(2), r.int(3) };
            },
            op(I, "set_anchor") => rules.anchor = popup.directions(r.uint(0)) orelse return c.conn.fail(r.id, bad, "anchor {d}", .{r.uint(0)}),
            op(I, "set_gravity") => rules.gravity = popup.directions(r.uint(0)) orelse return c.conn.fail(r.id, bad, "gravity {d}", .{r.uint(0)}),
            op(I, "set_constraint_adjustment") => rules.adjust = r.uint(0),
            op(I, "set_offset") => rules.offset = .{ r.int(0), r.int(1) },
            // A menu is placed again only when its app asks.
            else => {},
        }
    }

    // ── layers ───────────────────────────────────────────────────────────────────────────────

    fn onLayers(c: *Client, r: *Request) Allocator.Error!void {
        const I = p.zwlr_layer_shell_v1;
        if (r.opcode != op(I, "get_layer_surface")) return;
        const s = c.surfaceOf(r.object(1)) orelse return;
        if (s.xdg_id != 0 or s.window != null) return c.conn.fail(r.id, I.Error.role, "wl_surface#{d} already is something else", .{s.id});
        if (!s.take(.layer, r.id, I.Error.role)) return;
        if (s.picture != null or s.pending.picture == .buffer) {
            return c.conn.fail(r.id, I.Error.already_constructed, "wl_surface#{d} already has a picture", .{s.id});
        }
        const level = std.enums.fromInt(layer_mod.Level, r.uint(3)) orelse return c.conn.fail(r.id, I.Error.invalid_layer, "layer {d}", .{r.uint(3)});
        const w: *Window = try .create(s);
        w.kind = .layer;
        w.layer.next.level = level;
        w.toplevel_id = r.newId(0);
        c.conn.setData(w.toplevel_id, .{ .surface = s });
        try w.setText(.app_id, r.string(4));
    }

    fn onLayer(c: *Client, r: *Request) Allocator.Error!void {
        const I = p.zwlr_layer_surface_v1;
        const E = I.Error;
        if (r.data != .surface) return;
        const w = r.data.surface.window.?;
        const next = &w.layer.next;
        const conn = &c.conn;
        switch (r.opcode) {
            op(I, "destroy") => w.destroy(),
            op(I, "set_size") => {
                if (r.uint(0) > max_side or r.uint(1) > max_side) return conn.fail(r.id, E.invalid_size, "a size of {d}x{d}", .{ r.uint(0), r.uint(1) });
                next.size = .{ @intCast(r.uint(0)), @intCast(r.uint(1)) };
            },
            op(I, "set_anchor") => {
                const A = I.Anchor;
                const on = r.uint(0);
                if (on & ~@as(u32, A.top | A.bottom | A.left | A.right) != 0) return conn.fail(r.id, E.invalid_anchor, "anchor {d}", .{on});
                next.on = .{ .top = on & A.top != 0, .bottom = on & A.bottom != 0, .left = on & A.left != 0, .right = on & A.right != 0 };
            },
            op(I, "set_exclusive_zone") => next.zone = r.int(0),
            op(I, "set_margin") => next.margin = .{ r.int(0), r.int(1), r.int(2), r.int(3) },
            op(I, "set_keyboard_interactivity") => {
                if (r.uint(0) > I.KeyboardInteractivity.exclusive) return conn.fail(r.id, E.invalid_keyboard_interactivity, "keyboard interactivity {d}", .{r.uint(0)});
                next.keys = r.uint(0) == I.KeyboardInteractivity.exclusive;
            },
            op(I, "set_layer") => next.level = std.enums.fromInt(layer_mod.Level, r.uint(0)) orelse return conn.fail(r.id, p.zwlr_layer_shell_v1.Error.invalid_layer, "layer {d}", .{r.uint(0)}),
            op(I, "ack_configure") => if (!w.ack(r.uint(0))) conn.fail(r.id, E.invalid_surface_state, "serial {d} was never sent", .{r.uint(0)}),
            // Its menus are layers too, in all programs of ours. A menu without a window ends its app before this.
            else => {},
        }
    }

    // ── mouse and keyboard ───────────────────────────────────────────────────────────────────

    fn onSeat(c: *Client, r: *Request) Allocator.Error!void {
        const I = p.wl_seat;
        switch (r.opcode) {
            op(I, "get_pointer") => if (try c.note(&c.pointers, r.newId(0))) c.server.focus.newPointer(c, r.newId(0)),
            op(I, "get_keyboard") => if (try c.note(&c.keyboards, r.newId(0))) c.server.focus.newKeyboard(c.server, c, r.newId(0)),
            op(I, "get_touch") => c.conn.fail(r.id, I.Error.missing_capability, "there is no touch screen", .{}),
            else => {},
        }
    }

    fn onPointer(c: *Client, r: *Request) Allocator.Error!void {
        const I = p.wl_pointer;
        if (r.opcode == op(I, "release")) return unnote(&c.pointers, r.id);
        const f = &c.server.focus;
        const s = c.surfaceOf(r.object(1));
        if (s) |surface| {
            if (surface.xdg_id != 0 or !surface.take(.cursor, r.id, I.Error.role)) {
                return c.conn.fail(r.id, I.Error.role, "wl_surface#{d} already is something else", .{surface.id});
            }
        }
        if (!f.mayPoint(c, r.uint(0))) return;
        f.setCursor(c.server, if (s) |surface| .{ .surface = .{ .surface = surface, .tip = .{ c.inUnits(r.int(2)), c.inUnits(r.int(3)) } } } else .hidden);
    }

    fn onKeyboard(c: *Client, r: *Request) Allocator.Error!void {
        // `release` is all there is.
        unnote(&c.keyboards, r.id);
    }

    fn onShape(c: *Client, r: *Request) Allocator.Error!void {
        const I = p.wp_cursor_shape_device_v1;
        if (r.opcode != op(I, "set_shape")) return;
        const kind = cursor.kindOf(r.uint(1)) orelse return c.conn.fail(r.id, I.Error.invalid_shape, "shape {d}", .{r.uint(1)});
        if (c.server.focus.mayPoint(c, r.uint(0))) c.server.focus.setCursor(c.server, .{ .kind = kind });
    }

    // ── copy and paste ───────────────────────────────────────────────────────────────────────

    fn onDataManager(c: *Client, r: *Request) Allocator.Error!void {
        const I = p.wl_data_device_manager;
        const id = r.newId(0);
        if (r.opcode == op(I, "create_data_source")) return c.conn.setData(id, .{ .source = try .create(c.gpa(), .{ .app = .{ .client = c, .id = id } }, .copied) });
        if (r.opcode != op(I, "get_data_device") or !try c.note(&c.data_devices, id)) return;
        if (c.server.focus.keyClient() == c) c.server.clipboard.tellDevice(c, id);
    }

    fn onSource(c: *Client, r: *Request) Allocator.Error!void {
        const I = p.wl_data_source;
        const s = r.data.source;
        if (r.opcode == op(I, "offer")) try s.add(r.string(0));
        if (r.opcode == op(I, "destroy")) {
            c.server.clipboard.gone(c.server, s);
            s.unref();
        }
    }

    fn clipboardOf(c: *Client, s: *const Source) *@import("share.zig").Clipboard {
        return if (s.kind == .copied) &c.server.clipboard else &c.server.marked;
    }

    // ── the marked text ──────────────────────────────────────────────────────────────────────

    fn onMarkedManager(c: *Client, r: *Request) Allocator.Error!void {
        const I = more.zwp_primary_selection_device_manager_v1;
        if (r.opcode == op(I, "create_source")) return c.conn.setData(r.newId(0), .{ .source = try .create(c.gpa(), .{ .app = .{ .client = c, .id = r.newId(0) } }, .marked) });
        if (r.opcode != op(I, "get_device") or !try c.note(&c.marked_devices, r.newId(0))) return;
        if (c.server.focus.keyClient() == c) c.server.marked.tellDevice(c, r.newId(0));
    }

    fn onMarkedSource(c: *Client, r: *Request) Allocator.Error!void {
        const I = more.zwp_primary_selection_source_v1;
        const s = r.data.source;
        if (r.opcode == op(I, "offer")) try s.add(r.string(0));
        if (r.opcode == op(I, "destroy")) {
            c.server.marked.gone(c.server, s);
            s.unref();
        }
    }

    fn onMarkedDevice(c: *Client, r: *Request) Allocator.Error!void {
        const I = more.zwp_primary_selection_device_v1;
        if (r.opcode == op(I, "destroy")) return unnote(&c.marked_devices, r.id);
        const source: ?*Source = if (c.conn.get(r.object(0))) |o| o.data.source else null;
        if (c.server.focus.keyClient() == c) return c.server.marked.set(c.server, source);
        if (source) |s| s.cancel();
    }

    fn onMarkedOffer(c: *Client, r: *Request) Allocator.Error!void {
        const I = more.zwp_primary_selection_offer_v1;
        const s = r.data.source;
        if (r.opcode == op(I, "receive")) {
            if (c.server.focus.keyClient() == c) s.ask(r.string(0), r.takeFd(1));
        } else s.unref();
    }

    // ── what the panel remembers ─────────────────────────────────────────────────────────────

    // Only the panel ever has one of these (`offeredTo`), so nobody asks here who has the keyboard.

    fn onControl(c: *Client, r: *Request) Allocator.Error!void {
        const I = more.ext_data_control_manager_v1;
        if (r.opcode == op(I, "create_data_source")) return c.conn.setData(r.newId(0), .{ .source = try .create(c.gpa(), .{ .panel = .{ .client = c, .id = r.newId(0) } }, .copied) });
        if (r.opcode != op(I, "get_data_device") or !try c.note(&c.watching, r.newId(0))) return;
        c.server.clipboard.tellPanel(c, r.newId(0));
    }

    fn onKept(c: *Client, r: *Request) Allocator.Error!void {
        const I = more.ext_data_control_source_v1;
        const s = r.data.source;
        if (r.opcode == op(I, "offer")) {
            if (s.used) return c.conn.fail(r.id, I.Error.invalid_offer, "it is on the clipboard already", .{});
            try s.add(r.string(0));
        }
        if (r.opcode == op(I, "destroy")) {
            c.server.clipboard.gone(c.server, s);
            s.unref();
        }
    }

    fn onWatching(c: *Client, r: *Request) Allocator.Error!void {
        const I = more.ext_data_control_device_v1;
        if (r.opcode == op(I, "destroy")) return unnote(&c.watching, r.id);
        // The marked text stays between the apps.
        if (r.opcode != op(I, "set_selection")) return;
        const source: ?*Source = if (c.conn.get(r.object(0))) |o| o.data.source else null;
        if (source) |s| if (s.used) return c.conn.fail(r.id, I.Error.used_source, "it was on the clipboard before", .{});
        const v = c.server;
        if (v.shell) |*shell| if (shell.filling) {
            shell.filling = false;
            // Something was copied while it was on its way: that is newer.
            if (v.clipboard.source) |now| if (now.from != .panel) {
                const s = source orelse return;
                s.used = true;
                return s.cancel();
            };
        };
        v.clipboard.set(v, source);
    }

    fn onSeen(_: *Client, r: *Request) Allocator.Error!void {
        const I = more.ext_data_control_offer_v1;
        const s = r.data.source;
        if (r.opcode == op(I, "receive")) s.ask(r.string(0), r.takeFd(1)) else s.unref();
    }

    // ── pictures in the graphics card ────────────────────────────────────────────────────────

    /// Apps with an old version get the list as events.
    fn oldFormats(c: *Client, id: u32, version: u32) void {
        const I = more.zwp_linux_dmabuf_v1;
        var last: u32 = 0;
        for (c.server.screen.card.?.formats.items) |x| {
            if (x.fourcc != last) c.conn.send(I, id, .{ .format = .{ .format = x.fourcc } });
            last = x.fourcc;
            if (version >= 3) c.conn.send(I, id, .{ .modifier = .{ .format = x.fourcc, .modifier_hi = @truncate(x.modifier >> 32), .modifier_lo = @truncate(x.modifier) } });
        }
    }

    fn onDmabuf(c: *Client, r: *Request) Allocator.Error!void {
        const I = more.zwp_linux_dmabuf_v1;
        switch (r.opcode) {
            op(I, "create_params") => {
                const it = try c.gpa().create(objects.Params);
                it.* = .{};
                c.conn.setData(r.newId(0), .{ .params = it });
            },
            op(I, "get_default_feedback"), op(I, "get_surface_feedback") => try c.tellFormats(r.newId(0)),
            else => {},
        }
    }

    /// Which card, and which kinds of pictures. It never changes.
    fn tellFormats(c: *Client, id: u32) Allocator.Error!void {
        const I = more.zwp_linux_dmabuf_feedback_v1;
        const card = c.server.screen.card.?;
        const conn = &c.conn;
        const fd = sync.dup(c.server.formats) orelse return conn.outOfMemory();
        const count = card.formats.items.len;
        conn.send(I, id, .{ .format_table = .{ .fd = @fromBackingInt(fd), .size = @intCast(count * 16) } });
        const number: wl.Array = .{ .bytes = std.mem.asBytes(&card.number) };
        conn.send(I, id, .{ .main_device = .{ .device = number } });
        conn.send(I, id, .{ .tranche_target_device = .{ .device = number } });
        conn.send(I, id, .{ .tranche_flags = .{ .flags = 0 } });
        // All of them, in as many messages as it takes.
        var some: [1024]u16 = undefined;
        var from: usize = 0;
        while (from < count) {
            const n = @min(count - from, some.len);
            for (some[0..n], from..) |*index, i| index.* = @intCast(i);
            conn.send(I, id, .{ .tranche_formats = .{ .indices = .{ .bytes = std.mem.sliceAsBytes(some[0..n]) } } });
            from += n;
        }
        conn.send(I, id, .{ .tranche_done = .{} });
        conn.send(I, id, .{ .done = .{} });
    }

    fn onParams(c: *Client, r: *Request) Allocator.Error!void {
        const I = more.zwp_linux_buffer_params_v1;
        const E = I.Error;
        const it = r.data.params;
        const conn = &c.conn;
        if (r.opcode == op(I, "destroy")) {
            it.planes.close();
            return c.gpa().destroy(it);
        }
        if (it.used) return conn.fail(r.id, E.already_used, "it became a buffer already", .{});
        if (r.opcode == op(I, "add")) {
            const i = r.uint(1);
            if (i >= it.planes.fds.len) return conn.fail(r.id, E.plane_idx, "plane {d}", .{i});
            if (it.planes.fds[i] >= 0) return conn.fail(r.id, E.plane_set, "plane {d} for the second time", .{i});
            const modifier = @as(u64, r.uint(4)) << 32 | r.uint(5);
            if (it.planes.count > 0 and it.planes.modifier != modifier) return conn.fail(r.id, E.invalid_format, "planes with different modifiers", .{});
            it.planes.modifier = modifier;
            it.planes.fds[i] = r.takeFd(0);
            it.planes.offsets[i] = r.uint(2);
            it.planes.strides[i] = r.uint(3);
            it.planes.count += 1;
            return;
        }
        const now = r.opcode == op(I, "create_immed");
        const first: usize = @intFromBool(now);
        const width = r.int(first);
        const height = r.int(first + 1);
        const fourcc = r.uint(first + 2);
        const card = c.server.screen.card.?;
        for (it.planes.fds[0..it.planes.count]) |fd| if (fd < 0) return conn.fail(r.id, E.incomplete, "a plane is missing", .{});
        if (it.planes.count == 0) return conn.fail(r.id, E.incomplete, "no planes", .{});
        if (width <= 0 or height <= 0) return conn.fail(r.id, E.invalid_dimensions, "a picture of {d}x{d}", .{ width, height });
        const solid = card_mod.isSolid(fourcc) orelse return conn.fail(r.id, E.invalid_format, "format {x} isn't known", .{fourcc});
        if (!card.takes(fourcc, it.planes.modifier)) return conn.fail(r.id, E.invalid_format, "format {x} doesn't come with modifier {x}", .{ fourcc, it.planes.modifier });
        for (it.planes.fds[0..it.planes.count], it.planes.offsets[0..it.planes.count], it.planes.strides[0..it.planes.count], 0..) |fd, offset, stride, i| {
            const end = @as(u64, offset) + @as(u64, stride) * @as(u64, if (i == 0) @intCast(height) else 1);
            // Some files can't say how large they are.
            const size = sys.check(linux.lseek(fd, 0, linux.SEEK.END)) catch std.math.maxInt(u32);
            // In tiled pictures a row's length doesn't say where the last row ends.
            const least = if (it.planes.modifier == 0) end else @as(u64, offset) + stride;
            if (least > size) return conn.fail(r.id, E.out_of_bounds, "plane {d} ends at {d} of {d}", .{ i, least, size });
        }
        it.used = true;
        it.planes.width = @intCast(width);
        it.planes.height = @intCast(height);
        it.planes.fourcc = fourcc;
        // Upside down or in half pictures: nobody does that any more.
        const flags = r.uint(first + 3);
        const b = (if (flags == 0) try c.newBuffer(card, it, solid) else null) orelse {
            if (now) return conn.fail(r.id, E.invalid_wl_buffer, "the card can't use this picture", .{});
            return conn.send(I, r.id, .{ .failed = .{} });
        };
        if (now) {
            b.id = r.newId(0);
            return conn.setData(b.id, .{ .buffer = b });
        }
        b.id = conn.create(&p.wl_buffer.interface, 1, .{ .buffer = b }) orelse {
            b.destroyed = true;
            b.unref();
            return conn.outOfMemory();
        };
        conn.send(I, r.id, .{ .created = .{ .buffer = b.id } });
    }

    /// Null: the card doesn't take it.
    fn newBuffer(c: *Client, card: *card_mod.Card, it: *objects.Params, solid: bool) Allocator.Error!?*objects.Buffer {
        var texture: card_mod.Texture = .{};
        card.take(&texture, &it.planes) catch return null;
        const b = c.gpa().create(objects.Buffer) catch |err| {
            card.drop(&texture);
            return err;
        };
        b.* = .{
            .gpa = c.gpa(),
            .conn = &c.conn,
            .id = 0,
            .width = it.planes.width,
            .height = it.planes.height,
            .solid = solid,
            .from = .{ .card = .{ .card = card, .planes = it.planes, .texture = texture } },
        };
        // They are the buffer's now.
        it.planes.fds = @splat(-1);
        it.planes.count = 0;
        return b;
    }

    // ── "wait until this is finished" ────────────────────────────────────────────────────────

    fn onSyncManager(c: *Client, r: *Request) Allocator.Error!void {
        const I = more.wp_linux_drm_syncobj_manager_v1;
        switch (r.opcode) {
            op(I, "get_surface") => {
                const s = c.surfaceOf(r.object(1)) orelse return;
                if (s.sync_id != 0) return c.conn.fail(r.id, I.Error.surface_exists, "wl_surface#{d} has one already", .{s.id});
                s.sync_id = r.newId(0);
                c.conn.setData(s.sync_id, .{ .surface = s });
            },
            op(I, "import_timeline") => {
                const fd = r.takeFd(1);
                defer sys.close(fd);
                const card = c.server.screen.card.?;
                const t = sync.Timeline.import(c.gpa(), card.fd, fd) catch |err| {
                    if (err == error.OutOfMemory) return error.OutOfMemory;
                    return c.conn.fail(r.id, I.Error.invalid_timeline, "that is no timeline", .{});
                };
                c.conn.setData(r.newId(0), .{ .timeline = t });
            },
            else => {},
        }
    }

    fn onTimeline(_: *Client, r: *Request) Allocator.Error!void {
        // `destroy` is all there is. Points set before keep the timeline.
        r.data.timeline.unref();
    }

    fn onSyncSurface(c: *Client, r: *Request) Allocator.Error!void {
        const I = more.wp_linux_drm_syncobj_surface_v1;
        if (r.data != .surface) {
            if (!r.info.destructor) c.conn.fail(r.id, I.Error.no_surface, "its surface is gone", .{});
            return;
        }
        const s = r.data.surface;
        const at = if (r.opcode == op(I, "set_acquire_point")) &s.pending.acquire else &s.pending.release;
        if (r.info.destructor) {
            s.sync_id = 0;
            for ([_]*?sync.Point{ &s.pending.acquire, &s.pending.release }) |point| {
                if (point.*) |it| it.deinit();
                point.* = null;
            }
            return;
        }
        const t = c.conn.get(r.object(0)).?.data.timeline;
        const point: sync.Point = .init(t, @as(u64, r.uint(1)) << 32 | r.uint(2));
        if (at.*) |old| old.deinit();
        at.* = point;
    }

    // ── when exactly a picture was shown ─────────────────────────────────────────────────────

    fn onPresentation(c: *Client, r: *Request) Allocator.Error!void {
        if (r.opcode != op(more.wp_presentation, "feedback")) return;
        const s = c.surfaceOf(r.object(0)) orelse return;
        try s.pending.feedbacks.append(c.gpa(), r.newId(1));
    }

    // ── holding the mouse ────────────────────────────────────────────────────────────────────

    fn onConstraints(c: *Client, r: *Request) Allocator.Error!void {
        const I = more.zwp_pointer_constraints_v1;
        const lock = r.opcode == op(I, "lock_pointer");
        if (!lock and r.opcode != op(I, "confine_pointer")) return;
        const s = c.surfaceOf(r.object(1)) orelse return;
        if (s.hold != null) return c.conn.fail(r.id, I.Error.already_constrained, "wl_surface#{d} holds the mouse already", .{s.id});
        var region = try c.copyOfRegion(r.object(3));
        errdefer if (region) |*g| g.deinit(c.gpa());
        const once = r.uint(4) != I.Lifetime.persistent;
        c.conn.setData(r.newId(0), .{ .hold = try .create(s, r.newId(0), lock, once, region) });
    }

    fn copyOfRegion(c: *Client, id: u32) Allocator.Error!?Region {
        const from = c.regionOf(id) orelse return null;
        var copy: Region = .{};
        errdefer copy.deinit(c.gpa());
        try copy.copyFrom(c.gpa(), from);
        return copy;
    }

    fn onHold(c: *Client, r: *Request) Allocator.Error!void {
        const h = r.data.hold;
        if (r.info.destructor) {
            c.server.focus.dropHold(c.server, h);
            return h.destroy(c.gpa());
        }
        if (h.lock and r.opcode == op(more.zwp_locked_pointer_v1, "set_cursor_position_hint")) {
            h.next_hint = .{ r.args[0].fixed.toFloat() / c.per(), r.args[1].fixed.toFloat() / c.per() };
        } else h.setRegion(c.gpa(), try c.copyOfRegion(r.object(0)));
    }

    fn onRelativeManager(c: *Client, r: *Request) Allocator.Error!void {
        if (r.opcode != op(more.zwp_relative_pointer_manager_v1, "get_relative_pointer")) return;
        _ = try c.note(&c.relatives, r.newId(0));
    }

    fn onRelative(c: *Client, r: *Request) Allocator.Error!void {
        // `destroy` is all there is.
        unnote(&c.relatives, r.id);
    }

    fn onDataDevice(c: *Client, r: *Request) Allocator.Error!void {
        const I = p.wl_data_device;
        if (r.opcode == op(I, "release")) return unnote(&c.data_devices, r.id);
        const source: ?*Source = if (c.conn.get(r.object(0))) |o| o.data.source else null;
        // Copying the same thing twice breaks a rule, but Firefox does it, and nobody forbids it.
        // Only the app in use may copy. Dragging to other apps isn't there yet.
        if (r.opcode == op(I, "set_selection") and c.server.focus.keyClient() == c) return c.server.clipboard.set(c.server, source);
        if (source) |s| s.cancel();
    }

    fn onOffer(c: *Client, r: *Request) Allocator.Error!void {
        const I = p.wl_data_offer;
        const s = r.data.source;
        switch (r.opcode) {
            // An app that isn't in use any more gets nothing.
            op(I, "receive") => if (c.server.focus.keyClient() == c) s.ask(r.string(0), r.takeFd(1)),
            op(I, "destroy") => s.unref(),
            else => {},
        }
    }

    fn onDecorations(c: *Client, r: *Request) Allocator.Error!void {
        if (r.opcode != op(p.zxdg_decoration_manager_v1, "get_toplevel_decoration")) return;
        const s = c.surfaceOf(r.object(1)) orelse return;
        const w = s.window.?;
        if (w.decoration_id != 0) {
            return c.conn.fail(r.id, p.zxdg_toplevel_decoration_v1.Error.already_constructed, "it has a decoration object already", .{});
        }
        w.decoration_id = r.newId(0);
        c.conn.setData(w.decoration_id, .{ .surface = s });
        w.wants_frame = true;
        w.tell();
    }

    fn onDecoration(_: *Client, r: *Request) Allocator.Error!void {
        if (r.data != .surface) return;
        const w = r.data.surface.window.?;
        const I = p.zxdg_toplevel_decoration_v1;
        switch (r.opcode) {
            op(I, "destroy") => {
                w.decoration_id = 0;
                w.wants_frame = false;
            },
            // Who doesn't care gets ours, as in KDE.
            op(I, "set_mode") => w.wants_frame = r.uint(0) != I.Mode.client_side,
            op(I, "unset_mode") => w.wants_frame = true,
            else => {},
        }
        w.tell();
    }

    // ── size and scale ───────────────────────────────────────────────────────────────────────

    fn onViewporter(c: *Client, r: *Request) Allocator.Error!void {
        const I = p.wp_viewporter;
        if (r.opcode != op(I, "get_viewport")) return;
        const s = c.surfaceOf(r.object(1)) orelse return;
        if (s.viewport_id != 0) return c.conn.fail(r.id, I.Error.viewport_exists, "wl_surface#{d} has a viewport already", .{s.id});
        s.viewport_id = r.newId(0);
        c.conn.setData(s.viewport_id, .{ .surface = s });
    }

    fn onViewport(c: *Client, r: *Request) Allocator.Error!void {
        const I = p.wp_viewport;
        const destroy_it = r.info.destructor;
        if (r.data != .surface) {
            if (!destroy_it) c.conn.fail(r.id, I.Error.no_surface, "its surface is gone", .{});
            return;
        }
        const s = r.data.surface;
        if (destroy_it) {
            s.viewport_id = 0;
            s.pending.source = @as(?[4]f64, null);
            s.pending.size = @as(?[2]i32, null);
        } else if (r.opcode == op(I, "set_source")) {
            var v: [4]f64 = undefined;
            var unset = true;
            for (&v, 0..) |*n, i| {
                n.* = r.args[i].fixed.toFloat();
                unset = unset and n.* == -1;
            }
            if (!unset and (v[0] < 0 or v[1] < 0 or v[2] <= 0 or v[3] <= 0)) {
                return c.conn.fail(r.id, I.Error.bad_value, "a source of {d}x{d} at {d}, {d}", .{ v[2], v[3], v[0], v[1] });
            }
            s.pending.source = if (unset) @as(?[4]f64, null) else v;
        } else {
            const w = r.int(0);
            const h = r.int(1);
            const unset = w == -1 and h == -1;
            if (!unset and (w <= 0 or h <= 0)) return c.conn.fail(r.id, I.Error.bad_value, "a size of {d}x{d}", .{ w, h });
            s.pending.size = if (unset) @as(?[2]i32, null) else .{ w, h };
        }
    }

    // ── glass ────────────────────────────────────────────────────────────────────────────────

    /// The app wants our keys as well while it is in use: a remote desktop, or Settings waiting for a new shortcut.
    fn onAllKeys(c: *Client, r: *Request) Allocator.Error!void {
        const I = more.zwp_keyboard_shortcuts_inhibit_manager_v1;
        if (r.opcode != op(I, "inhibit_shortcuts")) return;
        const on = c.surfaceOf(r.object(1)) orelse return;
        if (on.all_keys_id != 0) return c.conn.fail(r.id, I.Error.already_inhibited, "wl_surface#{d} has all keys already", .{on.id});
        on.all_keys_id = r.newId(0);
        c.conn.setData(on.all_keys_id, .{ .surface = on });
        c.conn.send(more.zwp_keyboard_shortcuts_inhibitor_v1, on.all_keys_id, .{ .active = .{} });
    }

    fn onInhibitor(_: *Client, r: *Request) Allocator.Error!void {
        // `destroy` is all there is.
        if (r.data == .surface) r.data.surface.all_keys_id = 0;
    }

    // ── dialogs of another app's window ──────────────────────────────────────────────────────

    fn onExporter(c: *Client, r: *Request) Allocator.Error!void {
        const I = more.zxdg_exporter_v2;
        if (r.opcode != op(I, "export_toplevel")) return;
        const s = c.surfaceOf(r.object(1)) orelse return;
        if (s.window == null or s.window.?.kind != .window) return c.conn.fail(r.id, I.Error.invalid_surface, "wl_surface#{d} is no window", .{s.id});
        const e: *foreign.Lent = try .create(s);
        c.conn.setData(r.newId(0), .{ .lent = e });
        c.conn.send(more.zxdg_exported_v2, r.newId(0), .{ .handle = .{ .handle = &e.word } });
    }

    fn onExported(c: *Client, r: *Request) Allocator.Error!void {
        // `destroy` is all there is.
        if (r.data != .lent) return;
        c.conn.setData(r.id, .none);
        r.data.lent.destroy();
    }

    fn onImporter(c: *Client, r: *Request) Allocator.Error!void {
        if (r.opcode != op(more.zxdg_importer_v2, "import_toplevel")) return;
        const i: *foreign.Taken = try .create(c, r.newId(0), r.string(1));
        c.conn.setData(i.id, .{ .taken = i });
        if (i.from == null) c.conn.send(more.zxdg_imported_v2, i.id, .{ .destroyed = .{} });
    }

    fn onImported(c: *Client, r: *Request) Allocator.Error!void {
        const I = more.zxdg_imported_v2;
        if (r.data != .taken) return;
        if (r.opcode == op(I, "destroy")) {
            c.conn.setData(r.id, .none);
            return r.data.taken.destroy();
        }
        const s = c.surfaceOf(r.object(0)) orelse return;
        if (s.window == null or s.window.?.kind != .window) return c.conn.fail(r.id, I.Error.invalid_surface, "wl_surface#{d} is no window", .{s.id});
        r.data.taken.hang(s.window.?);
    }

    fn onFrostManager(c: *Client, r: *Request) Allocator.Error!void {
        const I = more.ryo_frost_manager_v1;
        if (r.opcode != op(I, "get_frost")) return;
        const s = c.surfaceOf(r.object(1)) orelse return;
        if (s.frost_id != 0) return c.conn.fail(r.id, I.Error.taken, "wl_surface#{d} has glass already", .{s.id});
        s.frost_id = r.newId(0);
        c.conn.setData(s.frost_id, .{ .surface = s });
    }

    fn onFrost(c: *Client, r: *Request) Allocator.Error!void {
        const I = more.ryo_frost_v1;
        if (r.data != .surface) return;
        const s = r.data.surface;
        const next = &s.next_frost;
        const number = struct {
            /// More than any screen needs is as good as that.
            fn number(q: *Request, i: usize, most: f32) ?f32 {
                const v: f32 = @floatCast(q.args[i].fixed.toFloat());
                return if (v < 0) null else @min(v, most);
            }
        }.number;
        const bad = struct {
            fn bad(q: *Request, of: *Client) void {
                of.conn.fail(q.id, I.Error.bad_value, "glass with a number that makes no sense", .{});
            }
        }.bad;
        switch (r.opcode) {
            op(I, "destroy") => {
                s.frost_id = 0;
                next.* = .{};
            },
            op(I, "set_shape") => {
                const size = [2]i32{ r.int(2), r.int(3) };
                if (@min(size[0], size[1]) < 0 or @max(size[0], size[1]) > max_side) return bad(r, c);
                for ([_]i32{ r.int(0), r.int(1) }) |v| if (@abs(v) > max_side) return bad(r, c);
                next.radius = number(r, 4, max_side) orelse return bad(r, c);
                next.exponent = number(r, 5, 64) orelse return bad(r, c);
                if (next.exponent < 1) return bad(r, c);
                next.shape = .of(r.int(0), r.int(1), size[0], size[1]);
            },
            op(I, "set_bounds") => {
                const least = number(r, 0, 1) orelse return bad(r, c);
                const most = number(r, 1, 1) orelse return bad(r, c);
                if (most - least < 0.05) return bad(r, c);
                next.glass.least = least;
                next.glass.most = most;
            },
            op(I, "set_glass") => next.glass = .{
                .least = next.glass.least,
                .most = next.glass.most,
                .blur = number(r, 0, 200) orelse return bad(r, c),
                .saturation = number(r, 1, 10) orelse return bad(r, c),
                .brightness = number(r, 2, 10) orelse return bad(r, c),
                .from = switch (r.uint(3)) {
                    I.Source.below => .below,
                    I.Source.desktop => .desktop,
                    else => return bad(r, c),
                },
            },
            else => {},
        }
        s.pending.frost = next.*;
    }

    fn onFractionalManager(c: *Client, r: *Request) Allocator.Error!void {
        const I = p.wp_fractional_scale_manager_v1;
        if (r.opcode != op(I, "get_fractional_scale")) return;
        const s = c.surfaceOf(r.object(1)) orelse return;
        if (s.fractional_id != 0) return c.conn.fail(r.id, I.Error.fractional_scale_exists, "wl_surface#{d} has one already", .{s.id});
        s.fractional_id = r.newId(0);
        c.conn.setData(s.fractional_id, .{ .surface = s });
        c.conn.send(p.wp_fractional_scale_v1, s.fractional_id, .{ .preferred_scale = .{ .scale = c.server.screen.scale } });
    }

    fn onFractional(_: *Client, r: *Request) Allocator.Error!void {
        if (r.data == .surface) r.data.surface.fractional_id = 0;
    }

    fn onEffects(c: *Client, r: *Request) Allocator.Error!void {
        const I = p.ext_background_effect_manager_v1;
        if (r.opcode != op(I, "get_background_effect")) return;
        const s = c.surfaceOf(r.object(1)) orelse return;
        if (s.effect_id != 0) return c.conn.fail(r.id, I.Error.background_effect_exists, "wl_surface#{d} has one already", .{s.id});
        s.effect_id = r.newId(0);
        c.conn.setData(s.effect_id, .{ .surface = s });
    }

    fn onEffect(c: *Client, r: *Request) Allocator.Error!void {
        const I = p.ext_background_effect_surface_v1;
        const set = r.opcode == op(I, "set_blur_region");
        if (r.data != .surface) return if (set) c.conn.fail(r.id, I.Error.surface_destroyed, "its surface is gone", .{});
        const s = r.data.surface;
        if (!set) s.effect_id = 0;
        var blur: Region = .{};
        errdefer blur.deinit(c.gpa());
        if (set) if (c.regionOf(r.object(0))) |from| try blur.copyFrom(c.gpa(), from);
        // They are drawn one by one.
        blur.thin(Surface.most_blurs);
        if (s.pending.blur) |*old| old.deinit(c.gpa());
        s.pending.blur = blur;
    }

    fn onContents(c: *Client, r: *Request) Allocator.Error!void {
        const I = more.wp_content_type_manager_v1;
        if (r.opcode != op(I, "get_surface_content_type")) return;
        const s = c.surfaceOf(r.object(1)) orelse return;
        if (s.content_id != 0) return c.conn.fail(r.id, I.Error.already_constructed, "wl_surface#{d} has one already", .{s.id});
        s.content_id = r.newId(0);
        c.conn.setData(s.content_id, .{ .surface = s });
    }

    fn onContent(_: *Client, r: *Request) Allocator.Error!void {
        const I = more.wp_content_type_v1;
        if (r.data != .surface) return;
        const s = r.data.surface;
        if (r.opcode == op(I, "destroy")) {
            s.content_id = 0;
            s.pending.content = .none;
        } else if (r.opcode == op(I, "set_content_type")) {
            // It is a hint: a kind we don't know is none.
            s.pending.content = std.enums.fromInt(@import("surface.zig").Content, r.uint(0)) orelse .none;
        }
    }

    fn onOpacities(c: *Client, r: *Request) Allocator.Error!void {
        const I = more.wp_alpha_modifier_v1;
        if (r.opcode != op(I, "get_surface")) return;
        const s = c.surfaceOf(r.object(1)) orelse return;
        if (s.opacity_id != 0) return c.conn.fail(r.id, I.Error.already_constructed, "wl_surface#{d} has one already", .{s.id});
        s.opacity_id = r.newId(0);
        c.conn.setData(s.opacity_id, .{ .surface = s });
    }

    fn onOpacity(c: *Client, r: *Request) Allocator.Error!void {
        const I = more.wp_alpha_modifier_surface_v1;
        if (r.data != .surface) {
            if (r.opcode == op(I, "set_multiplier")) c.conn.fail(r.id, I.Error.no_surface, "its wl_surface is gone", .{});
            return;
        }
        const s = r.data.surface;
        if (r.opcode == op(I, "destroy")) {
            s.opacity_id = 0;
            s.pending.opacity = 1;
        } else if (r.opcode == op(I, "set_multiplier")) {
            s.pending.opacity = @floatCast(@as(f64, @floatFromInt(r.uint(0))) / std.math.maxInt(u32));
        }
    }

    // ── "please bring me to the front" ───────────────────────────────────────────────────────

    fn onActivation(c: *Client, r: *Request) Allocator.Error!void {
        const I = p.xdg_activation_v1;
        if (r.opcode != op(I, "activate")) return;
        const s = c.surfaceOf(r.object(1)) orelse return;
        // Only with a ticket from the app that was in use, and each ticket once.
        if (!c.server.useTicket(r.string(0))) return;
        if (s.topWindow()) |w| c.server.raise(w);
    }

    fn onToken(c: *Client, r: *Request) Allocator.Error!void {
        if (r.opcode != op(p.xdg_activation_token_v1, "commit")) return;
        var buf: [32]u8 = undefined;
        // Any app gets one, so it never waits in vain. It counts only if the app is in use, or was the last
        // one clicked: a panel starts apps and never has the keys.
        const f = &c.server.focus;
        const token = c.server.ticket(&buf, f.keyClient() == c or f.press.client == c);
        c.conn.send(p.xdg_activation_token_v1, r.id, .{ .done = .{ .token = token } });
    }
};
