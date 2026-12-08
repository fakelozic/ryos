//! `ryos shell`: the wallpaper and the panel, as the prototype (design/prototype.src.html)
//! draws them. One thread, one poll: the Wayland socket, Hyprland's event socket, and a
//! timeout just after each new second.
//!
//! Panel, left to right: clock (seconds), launcher button, desktops 1-6 | pinned and running
//! apps, centred | RAM, network, sound, notifications, show-desktop strip.

const std = @import("std");
const sys = @import("sys.zig");
const wire = @import("wayland/wire.zig");
const font = @import("font.zig");
const draw = @import("draw.zig");
const hypr = @import("hypr.zig");
const clock = @import("clock.zig");
const theme = @import("theme.zig");
const apps_mod = @import("apps.zig");
const windows_mod = @import("windows.zig");
const icons = @import("icons.zig");
const image = @import("image.zig");
const wallgen = @import("wallgen.zig");
const config = @import("config.zig");
const Shm = @import("shm.zig").Shm;
const ui = @import("ui.zig");
const kbd = @import("kbd.zig");
const ctl = @import("ctl.zig");
const launcher_mod = @import("launcher.zig");
const tray = @import("tray.zig");
const notify = @import("notify.zig");
const notes_ui = @import("notes_ui.zig");
const settings = @import("settings.zig");
const appicon = @import("appicon.zig");
const icon_theme = @import("icon_theme.zig");

const p = wire.p;
const linux = sys.linux;
const Color = draw.Color;
/// The theme in use; changed when ~/.config/ryos/theme is rewritten.
var T: *const theme.Theme = &theme.doomsday;
/// The Settings app's choices; changed when ~/.config/ryos/settings is rewritten.
var S: settings.Settings = .{};

/// The glass darkness every panel and pop-up uses (Settings: Glass darkness).
fn glassAlpha() f32 {
    return S.glassAlpha();
}

pub const panel_namespace = "ryos-panel";
pub const wallpaper_namespace = "ryos-wallpaper";
pub const osd_namespace = "ryos-osd";
pub const tip_namespace = "ryos-tip";

/// How long the theme-name pop-up stays.
const osd_ns = 1200 * std.time.ns_per_ms;

/// The prototype's panel, in logical pixels.
const bar_h = 44;
const bar_gap = 8;
const bar_radius = 14;
const bar_pad = 8;
const group_gap = 10;
const desks = 6;
const desk_size = 26;
const task_size = 36;
const task_gap = 3;
const btn_size = 30;
const clock_size = 14;
const osd_size = 22;
const osd_h = 22 + 28;
const ram_size = 11;
const tip_size = 11;
const tip_h = 11 + 14;

pub const Error = wire.Error || error{ NoLayerShell, Missing, OutOfMemory, BadFont, Closed };

/// A layer surface and what it needs to draw.
const Surface = struct {
    surface: u32 = 0,
    layer: u32 = 0,
    /// Logical size from configure; 0 until the first one.
    size: [2]u32 = .{ 0, 0 },
    scale: u32 = 1,
    shm: ?Shm = null,
    dirty: bool = true,
    /// Created and not yet destroyed (pop-ups come and go).
    open: bool = false,

    fn pixelSize(s: *const Surface) [2]usize {
        return .{ s.size[0] * s.scale, s.size[1] * s.scale };
    }
};

/// How a pop-up sits on the screen.
const PopupSpec = struct {
    namespace: []const u8,
    anchor: u32 = 0,
    /// top, right, bottom, left
    margin: [4]i32 = .{ 0, 0, 0, 0 },
    size: [2]u32,
    keyboard: u32 = 0,
    /// False: clicks go through it.
    input: bool = true,
};

const Hit = union(enum) {
    none,
    launcher,
    desk: u8,
    task: u8,
    tray: Tray,
    show_desktop,

    fn eql(a: Hit, b: Hit) bool {
        return std.meta.eql(a, b);
    }
};

const Region = struct { x0: f32, x1: f32, hit: Hit };

/// The three buttons left of the show-desktop strip.
const Tray = enum { network, sound, bell };

const max_tasks = 24;

/// A window the panel put away: hidden by show-desktop, or minimised from its icon.
const Stashed = struct {
    address: [20]u8 = undefined,
    address_len: u8 = 0,
    /// The desktop it came from.
    from: i64 = 1,
    /// Its task key (minimised windows come back when their icon is clicked).
    key: [96]u8 = undefined,
    key_len: u8 = 0,

    fn addr(st: *const Stashed) []const u8 {
        return st.address[0..st.address_len];
    }

    fn keyText(st: *const Stashed) []const u8 {
        return st.key[0..st.key_len];
    }
};

/// A window class with no .desktop match, looked up again by its initial class once.
const Initial = struct {
    class: [96]u8 = undefined,
    class_len: usize = 0,
    entry: ?usize = null,
};

const hide_workspace = "special:ryos-desktop";
const minimize_workspace = "special:ryos-minimized";

/// One icon in the middle of the panel: a pinned app, or an app with open windows.
const Task = struct {
    entry: ?usize,
    /// For windows of an app with no .desktop file.
    app_id: [96]u8 = undefined,
    app_id_len: usize = 0,
    windows: u8 = 0,
    active: bool = false,

    fn key(t: *const Task, a: *const apps_mod.Apps) []const u8 {
        return if (t.entry) |e| a.entries.items[e].id else t.app_id[0..t.app_id_len];
    }
};

const Shell = struct {
    conn: wire.Conn,
    compositor: u32 = 0,
    shm: u32 = 0,
    layers: u32 = 0,
    seat: u32 = 0,
    cursor_shapes: u32 = 0,
    toplevels: u32 = 0,
    pointer: u32 = 0,
    cursor: u32 = 0,
    keyboard: u32 = 0,
    viewporter: u32 = 0,
    /// The chosen displays have been sent to Hyprland once (see useTheme).
    applied_monitors: bool = false,

    wall: Surface = .{},
    bar: Surface = .{},
    /// The pop-up naming a theme just switched to, or a volume (prototype .osd).
    osd: Surface = .{},
    osd_text: [64]u8 = undefined,
    osd_len: usize = 0,
    osd_until: u64 = 0,
    /// The launcher (prototype .launcher).
    launch: Surface = .{},
    launcher: launcher_mod.Launcher = .{},
    /// The launcher has had keyboard focus since it opened.
    launch_focused: bool = false,
    /// The tooltip over the panel (prototype .tip).
    tip: Surface = .{},
    tip_text: [160]u8 = undefined,
    tip_len: usize = 0,
    /// Notifications: the server, the pop-ups, and the bell's list.
    notes: notify.Center = .{},
    toast: Surface = .{},
    menu: Surface = .{},
    menu_focused: bool = false,
    menu_hover: notes_ui.MenuHit = .none,
    /// Under the launcher and the bell's list, the whole screen, invisible: a click outside
    /// them lands here and closes them. One transparent pixel, stretched (wp_viewporter).
    catcher: Surface = .{},
    catcher_viewport: u32 = 0,

    /// The panel without its clock and RAM, redrawn only when something else changes.
    base: []u32 = &.{},
    base_size: [2]usize = .{ 0, 0 },
    base_valid: bool = false,
    /// Which base each of the bar's buffers holds: when it is the current one, a tick only
    /// redraws the clock and RAM.
    drawn: [2]u32 = .{ 0, 0 },
    gen: u32 = 1,
    mask: []f32 = &.{},
    acc: []f32 = &.{},
    /// Scratch for pop-ups, grown to the biggest.
    pop_mask: []f32 = &.{},
    pop_acc: []f32 = &.{},

    fonts: ui.Fonts,
    keys: kbd.Keyboard = .{},

    workspaces: hypr.Workspaces = .{},
    windows: windows_mod.Windows = .{},
    apps: apps_mod.Apps,
    /// App icons from the icon theme (Settings: Icons), drawn at the size they are shown.
    icons: appicon.Set,
    /// Windows whose class matched no app, and what their Hyprland initial class matched.
    initial: [16]Initial = undefined,
    initial_count: usize = 0,
    tasks: [max_tasks]Task = undefined,
    task_count: usize = 0,

    /// Show desktop: what it hid (empty when nothing is hidden).
    hidden: [64]Stashed = undefined,
    hidden_count: usize = 0,
    minimized: [32]Stashed = undefined,
    minimized_count: usize = 0,

    sound: tray.Sound = .{},
    network: tray.Network = .{},
    /// When sound and network were last asked (monotonic ns); they're re-read every half minute.
    tray_read: u64 = 0,

    regions: [48]Region = undefined,
    region_count: usize = 0,
    hovered: Hit = .none,
    /// The surface the pointer is over, and where (logical pixels).
    pointer_on: u32 = 0,
    pointer_x: f32 = -1,
    pointer_y: f32 = -1,
    scroll: f32 = 0,
    last_second: i64 = -1,

    pub const HandleError = Error;

    fn restyle(self: *Shell) void {
        self.gen +%= 1;
        if (self.gen == 0) self.gen = 1;
        self.base_valid = false;
        self.bar.dirty = true;
    }

    fn surfaces(self: *Shell) [8]*Surface {
        return .{ &self.wall, &self.bar, &self.osd, &self.launch, &self.tip, &self.toast, &self.menu, &self.catcher };
    }

    pub fn handle(self: *Shell, m: wire.Message) Error!void {
        const c = &self.conn;
        switch (m.interface) {
            .zwlr_layer_surface_v1 => switch (try m.decode(p.zwlr_layer_surface_v1)) {
                .configure => |e| {
                    try p.zwlr_layer_surface_v1.ack_configure(c, m.id, e.serial);
                    const s = self.surfaceByLayer(m.id) orelse return;
                    if (e.width != s.size[0] or e.height != s.size[1]) {
                        s.size = .{ e.width, e.height };
                        if (s == &self.bar) self.restyle();
                    }
                    // A pop-up re-placed (same size) still needs a new frame committed.
                    s.dirty = true;
                },
                .closed => {
                    const s = self.surfaceByLayer(m.id) orelse return;
                    if (s == &self.bar or s == &self.wall) return error.Closed;
                    self.closePopup(s);
                },
            },
            .wl_surface => switch (try m.decode(p.wl_surface)) {
                .preferred_buffer_scale => |e| if (e.factor >= 1 and e.factor <= 4) {
                    const s = self.surfaceById(m.id) orelse return;
                    if (s.scale != e.factor) {
                        s.scale = @intCast(e.factor);
                        s.dirty = true;
                        if (s == &self.bar) self.restyle();
                    }
                },
                else => {},
            },
            .wl_buffer => switch (try m.decode(p.wl_buffer)) {
                .release => for (self.surfaces()) |s| {
                    if (s.shm) |*shm| shm.release(m.id);
                },
            },
            .wl_seat => switch (try m.decode(p.wl_seat)) {
                .capabilities => |e| {
                    if (e.capabilities & p.wl_seat.Capability.pointer != 0 and self.pointer == 0) {
                        self.pointer = try p.wl_seat.get_pointer(c, self.seat);
                        if (self.cursor_shapes != 0) self.cursor = try p.wp_cursor_shape_manager_v1.get_pointer(c, self.cursor_shapes, self.pointer);
                    }
                    if (e.capabilities & p.wl_seat.Capability.keyboard != 0 and self.keyboard == 0) {
                        self.keyboard = try p.wl_seat.get_keyboard(c, self.seat);
                    }
                },
                else => {},
            },
            .wl_pointer => try self.pointerEvent(try m.decode(p.wl_pointer)),
            .wl_keyboard => switch (try m.decode(p.wl_keyboard)) {
                .keymap => |e| self.keys.setKeymap(@backingInt(e.fd), e.size),
                .repeat_info => |e| self.keys.setRepeat(e.rate, e.delay),
                .modifiers => |e| self.keys.setModifiers(e.mods_depressed, e.mods_latched, e.mods_locked, e.group),
                .enter => |e| {
                    if (self.launch.open and e.surface == self.launch.surface) self.launch_focused = true;
                    if (self.menu.open and e.surface == self.menu.surface) self.menu_focused = true;
                },
                .leave => |e| {
                    self.keys.release();
                    // Focus went elsewhere (a click on a window): the pop-up closes. Only after
                    // it had focus, so a late leave for an earlier one can't close this one.
                    if (self.launch_focused and e.surface == self.launch.surface) self.closePopup(&self.launch);
                    if (self.menu_focused and e.surface == self.menu.surface) self.closePopup(&self.menu);
                },
                .key => |e| if (self.keys.key(e.key, e.state == p.wl_keyboard.KeyState.pressed)) |k| self.keyPressed(k),
            },
            .zwlr_foreign_toplevel_manager_v1, .zwlr_foreign_toplevel_handle_v1 => {
                if (try self.windows.handle(c, m)) self.rebuildTasks();
            },
            else => {},
        }
    }

    fn surfaceByLayer(self: *Shell, layer: u32) ?*Surface {
        if (layer == 0) return null;
        for (self.surfaces()) |s| if (s.layer == layer) return s;
        return null;
    }

    fn surfaceById(self: *Shell, surface: u32) ?*Surface {
        if (surface == 0) return null;
        for (self.surfaces()) |s| if (s.surface == surface) return s;
        return null;
    }

    // ---- pop-ups ----

    fn openPopup(self: *Shell, s: *Surface, spec: PopupSpec) Error!void {
        const c = &self.conn;
        const ls = p.zwlr_layer_surface_v1;
        if (s.open) {
            try ls.set_size(c, s.layer, spec.size[0], spec.size[1]);
            try ls.set_margin(c, s.layer, spec.margin[0], spec.margin[1], spec.margin[2], spec.margin[3]);
            try p.wl_surface.commit(c, s.surface);
            s.dirty = true;
            return;
        }
        s.* = .{ .scale = self.bar.scale, .open = true };
        try makeLayer(self, s, p.zwlr_layer_shell_v1.Layer.overlay, spec.namespace);
        try ls.set_size(c, s.layer, spec.size[0], spec.size[1]);
        try ls.set_anchor(c, s.layer, spec.anchor);
        try ls.set_margin(c, s.layer, spec.margin[0], spec.margin[1], spec.margin[2], spec.margin[3]);
        try ls.set_exclusive_zone(c, s.layer, -1);
        try ls.set_keyboard_interactivity(c, s.layer, spec.keyboard);
        if (!spec.input) {
            const region = try p.wl_compositor.create_region(c, self.compositor);
            try p.wl_surface.set_input_region(c, s.surface, region);
            try p.wl_region.destroy(c, region);
        }
        try p.wl_surface.commit(c, s.surface);
    }

    fn closePopup(self: *Shell, s: *Surface) void {
        if (!s.open) return;
        const c = &self.conn;
        if (s.shm) |*shm| shm.deinit(c);
        p.zwlr_layer_surface_v1.destroy(c, s.layer) catch {};
        p.wl_surface.destroy(c, s.surface) catch {};
        if (self.pointer_on == s.surface) self.pointer_on = 0;
        if (s == &self.launch) {
            self.keys.release();
            self.launch_focused = false;
        }
        if (s == &self.menu) {
            self.keys.release();
            self.menu_focused = false;
            self.menu_hover = .none;
        }
        if (s == &self.catcher and self.catcher_viewport != 0) {
            p.wp_viewport.destroy(c, self.catcher_viewport) catch {};
            self.catcher_viewport = 0;
        }
        s.* = .{};
        if ((s == &self.launch or s == &self.menu) and !self.launch.open and !self.menu.open) self.closePopup(&self.catcher);
    }

    /// Draws a pop-up with `render` into a free buffer and shows it.
    fn paintPopup(self: *Shell, s: *Surface, name: [*:0]const u8, comptime render: fn (*Shell, *draw.Canvas, f32) void) Error!void {
        if (!s.open or s.size[0] == 0 or s.size[1] == 0) return;
        const c = &self.conn;
        const px = s.pixelSize();
        if (s.shm == null or s.shm.?.width != px[0] or s.shm.?.height != px[1]) {
            if (s.shm) |*old| old.deinit(c);
            s.shm = null;
            s.shm = try Shm.create(c, self.shm, name, px[0], px[1], 2);
        }
        const shm = &s.shm.?;
        const i: usize = if (!shm.busy[0]) 0 else if (!shm.busy[1]) 1 else return;
        const gpa = std.heap.page_allocator;
        if (self.pop_mask.len < px[0] * px[1]) {
            if (self.pop_mask.len > 0) gpa.free(self.pop_mask);
            if (self.pop_acc.len > 0) gpa.free(self.pop_acc);
            self.pop_mask = &.{};
            self.pop_acc = &.{};
            self.pop_mask = try gpa.alloc(f32, px[0] * px[1]);
            self.pop_acc = try gpa.alloc(f32, (px[0] + 2) * px[1]);
        }
        var canvas: draw.Canvas = .{ .pixels = shm.pixels(i), .width = px[0], .height = px[1], .mask = self.pop_mask[0 .. px[0] * px[1]], .acc = self.pop_acc[0 .. (px[0] + 2) * px[1]] };
        canvas.clear();
        render(self, &canvas, @floatFromInt(s.scale));
        try p.wl_surface.set_buffer_scale(c, s.surface, @intCast(s.scale));
        try p.wl_surface.attach(c, s.surface, shm.ids[i], 0, 0);
        try p.wl_surface.damage_buffer(c, s.surface, 0, 0, @intCast(px[0]), @intCast(px[1]));
        try p.wl_surface.commit(c, s.surface);
        shm.busy[i] = true;
        s.dirty = false;
    }

    /// Switches to `t`: panel, wallpaper, Hyprland's borders, and a pop-up with its name.
    fn useTheme(self: *Shell, t: *const theme.Theme, announce: bool) Error!void {
        const changed = t != T;
        T = t;
        // Monitors only the first time: Hyprland's config already ran the saved file, this
        // catches a choice saved while the shell wasn't running.
        _ = settings.applyHypr(S, t, true, !self.applied_monitors);
        self.applied_monitors = true;
        if (!changed) return;
        self.restyle();
        self.wall.dirty = true;
        self.repaintPopups();
        if (announce) try self.showOsd(t.name);
    }

    fn repaintPopups(self: *Shell) void {
        self.launch.dirty = true;
        self.tip.dirty = true;
        self.toast.dirty = true;
        self.menu.dirty = true;
        self.osd.dirty = true;
    }

    /// Applies the Settings app's choices: Hyprland's options, the glass, the corner shape
    /// and where the panel is.
    fn useSettings(self: *Shell, s: settings.Settings) Error!void {
        const moved = s.panel != S.panel;
        const monitors = !s.sameDisplays(&S);
        const dropped = s.droppedDisplay(&S);
        const icons_changed = !std.mem.eql(u8, s.iconTheme(), S.iconTheme());
        S = s;
        if (icons_changed) {
            // Every icon is looked up and drawn again from the new theme.
            self.icons.setTheme(s.iconTheme());
            say("ryos shell: icon theme {s}\n", .{self.icons.themeName()});
        }
        draw.corner_exponent = s.cornerExponent();
        if (!settings.applyHypr(s, T, true, monitors)) say("ryos shell: Hyprland didn't take the settings\n", .{});
        if (dropped) {
            // A monitor's choice was taken away (a display change went back): its hl.monitor
            // stays in Hyprland until the config runs again, now without it.
            var answer: [64]u8 = undefined;
            _ = hypr.request("reload", &answer);
        }
        self.restyle();
        self.repaintPopups();
        if (moved) {
            // The pop-ups that sit on the panel's side are placed again when next shown.
            self.closePopup(&self.tip);
            self.closePopup(&self.menu);
            try self.placeBar();
            try self.syncToasts();
        }
    }

    /// Anchors the panel to the bottom or the top edge (Settings: Panel position).
    fn placeBar(self: *Shell) Error!void {
        const c = &self.conn;
        const surface = p.zwlr_layer_surface_v1;
        const anchor = surface.Anchor;
        if (S.panel == .top) {
            try surface.set_anchor(c, self.bar.layer, anchor.top | anchor.left | anchor.right);
            try surface.set_margin(c, self.bar.layer, bar_gap, bar_gap, 0, bar_gap);
        } else {
            try surface.set_anchor(c, self.bar.layer, anchor.bottom | anchor.left | anchor.right);
            try surface.set_margin(c, self.bar.layer, 0, bar_gap, bar_gap, bar_gap);
        }
        try p.wl_surface.commit(c, self.bar.surface);
    }

    /// Pop-ups that open from the panel: anchored to its edge, `away` from it.
    fn fromPanel(away: i32) struct { edge: u32, margin_top: i32, margin_bottom: i32 } {
        const a = p.zwlr_layer_surface_v1.Anchor;
        return if (S.panel == .top)
            .{ .edge = a.top, .margin_top = away, .margin_bottom = 0 }
        else
            .{ .edge = a.bottom, .margin_top = 0, .margin_bottom = away };
    }

    fn showOsd(self: *Shell, text: []const u8) Error!void {
        const len = @min(text.len, self.osd_text.len);
        @memcpy(self.osd_text[0..len], text[0..len]);
        self.osd_len = len;
        self.osd_until = sys.monoNs() + osd_ns;
        const w = font.textWidth(&self.fonts.mono, self.osd_text[0..len], osd_size / self.fonts.mono.units_per_em);
        // No anchor: the compositor centres it on the screen.
        try self.openPopup(&self.osd, .{ .namespace = osd_namespace, .size = .{ @intFromFloat(@ceil(w + 40)), osd_h }, .input = false });
    }

    fn renderOsd(self: *Shell, canvas: *draw.Canvas, s: f32) void {
        const frame: draw.Box = .{ .x = 0, .y = 0, .w = @floatFromInt(canvas.width), .h = @floatFromInt(canvas.height) };
        ui.glass(canvas, frame, 16 * s, s, T, glassAlpha());
        const size = osd_size * s;
        const text = self.osd_text[0..self.osd_len];
        const tw = font.textWidth(&self.fonts.mono, text, size / self.fonts.mono.units_per_em);
        _ = canvas.text(&self.fonts.mono, text, (frame.w - tw) / 2, frame.h / 2 + size * 0.36, size, theme.Theme.c(T.ink, 1));
    }

    /// Puts the catcher up (before the pop-up, so the pop-up is above it).
    fn openCatcher(self: *Shell) Error!void {
        if (self.catcher.open or self.viewporter == 0) return;
        const a = p.zwlr_layer_surface_v1.Anchor;
        try self.openPopup(&self.catcher, .{
            .namespace = "ryos-catcher",
            .anchor = a.top | a.bottom | a.left | a.right,
            .size = .{ 0, 0 },
        });
        self.catcher_viewport = try p.wp_viewporter.get_viewport(&self.conn, self.viewporter, self.catcher.surface);
    }

    fn paintCatcher(self: *Shell) Error!void {
        const s = &self.catcher;
        if (!s.open or s.size[0] == 0 or s.size[1] == 0) return;
        const c = &self.conn;
        if (s.shm == null) s.shm = try Shm.create(c, self.shm, "ryos-catcher", 1, 1, 1);
        const shm = &s.shm.?;
        shm.pixels(0)[0] = 0;
        try p.wp_viewport.set_destination(c, self.catcher_viewport, @intCast(s.size[0]), @intCast(s.size[1]));
        try p.wl_surface.attach(c, s.surface, shm.ids[0], 0, 0);
        try p.wl_surface.damage_buffer(c, s.surface, 0, 0, 1, 1);
        try p.wl_surface.commit(c, s.surface);
        s.dirty = false;
    }

    // ---- launcher ----

    fn toggleLauncher(self: *Shell) Error!void {
        if (self.launch.open) {
            self.closePopup(&self.launch);
            return;
        }
        self.launcher.reset(&self.apps);
        if (self.menu.open) self.closePopup(&self.menu);
        self.closePopup(&self.tip);
        try self.openCatcher();
        // Exclusive: Hyprland gives an on-demand layer's focus back to the window under the
        // pointer at once. A click outside lands on the catcher instead.
        try self.openPopup(&self.launch, .{
            .namespace = launcher_mod.namespace,
            .anchor = p.zwlr_layer_surface_v1.Anchor.top,
            .margin = .{ launcher_mod.top, 0, 0, 0 },
            .size = .{ launcher_mod.width, self.launcher.height() },
            .keyboard = p.zwlr_layer_surface_v1.KeyboardInteractivity.exclusive,
        });
    }

    fn keyPressed(self: *Shell, k: kbd.Key) void {
        if (self.menu.open) {
            if (k.sym == kbd.sym.escape) self.closePopup(&self.menu);
            return;
        }
        self.launcherKey(k);
    }

    fn launcherKey(self: *Shell, k: kbd.Key) void {
        if (!self.launch.open) return;
        const before = self.launcher.height();
        switch (self.launcher.key(k, &self.apps)) {
            .none => {},
            .redraw => {
                self.launch.dirty = true;
                if (self.launcher.height() != before) {
                    p.zwlr_layer_surface_v1.set_size(&self.conn, self.launch.layer, launcher_mod.width, self.launcher.height()) catch {};
                    p.wl_surface.commit(&self.conn, self.launch.surface) catch {};
                }
            },
            .close => self.closePopup(&self.launch),
            .open => |entry| {
                self.closePopup(&self.launch);
                self.startApp(entry);
            },
        }
    }

    fn renderLauncher(self: *Shell, canvas: *draw.Canvas, s: f32) void {
        self.launcher.paint(canvas, s, &self.fonts, T, glassAlpha(), &self.apps, &self.icons);
    }

    // ---- notifications ----

    /// Opens, resizes or closes the pop-ups to match what's showing.
    fn syncToasts(self: *Shell) Error!void {
        var shown: [notify.max_toasts]*const notify.Note = undefined;
        const n = self.notes.toasts(&shown);
        if (n == 0) {
            self.closePopup(&self.toast);
            return;
        }
        const a = p.zwlr_layer_surface_v1.Anchor;
        try self.openPopup(&self.toast, .{
            .namespace = notes_ui.toast_namespace,
            .anchor = a.top | a.right,
            // Under the panel when it is at the top.
            .margin = .{ notes_ui.toast_margin + @as(i32, if (S.panel == .top) bar_gap + bar_h else 0), notes_ui.toast_margin, 0, 0 },
            .size = .{ notes_ui.toast_w, notes_ui.toastsHeight(&self.fonts, shown[0..n]) },
        });
        self.toast.dirty = true;
    }

    fn renderToasts(self: *Shell, canvas: *draw.Canvas, s: f32) void {
        var shown: [notify.max_toasts]*const notify.Note = undefined;
        const n = self.notes.toasts(&shown);
        notes_ui.paintToasts(canvas, s, &self.fonts, T, glassAlpha(), shown[0..n], self.noteIcons());
    }

    fn toggleMenu(self: *Shell) Error!void {
        if (self.menu.open) {
            self.closePopup(&self.menu);
            return;
        }
        if (self.notes.unread) {
            self.notes.unread = false;
            self.restyle();
        }
        self.closePopup(&self.tip);
        if (self.launch.open) self.closePopup(&self.launch);
        try self.openCatcher();
        try self.placeMenu();
    }

    fn placeMenu(self: *Shell) Error!void {
        var items: [notes_ui.menu_items]*const notify.Note = undefined;
        const n = notes_ui.recent(&self.notes, &items);
        const a = p.zwlr_layer_surface_v1.Anchor;
        const side = fromPanel(bar_gap + bar_h + 6);
        try self.openPopup(&self.menu, .{
            .namespace = notes_ui.menu_namespace,
            .anchor = side.edge | a.right,
            .margin = .{ side.margin_top, bar_gap, side.margin_bottom, 0 },
            .size = .{ notes_ui.menu_w, notes_ui.menuHeight(&self.fonts, items[0..n]) },
            .keyboard = p.zwlr_layer_surface_v1.KeyboardInteractivity.exclusive,
        });
        self.menu.dirty = true;
    }

    fn renderMenu(self: *Shell, canvas: *draw.Canvas, s: f32) void {
        var items: [notes_ui.menu_items]*const notify.Note = undefined;
        const n = notes_ui.recent(&self.notes, &items);
        notes_ui.paintMenu(canvas, s, &self.fonts, T, glassAlpha(), items[0..n], self.menu_hover, @intCast(@divTrunc(sys.wallNs(), std.time.ns_per_s)), self.noteIcons());
    }

    fn noteIcons(self: *Shell) notes_ui.Icons {
        return .{ .set = &self.icons, .center = &self.notes, .apps = &self.apps };
    }

    fn menuItems(self: *Shell, out: *[notes_ui.menu_items]*const notify.Note) []const *const notify.Note {
        return out[0..notes_ui.recent(&self.notes, out)];
    }

    /// Something about the notifications changed: pop-ups, the list, the bell's dot.
    fn notesChanged(self: *Shell) Error!void {
        try self.syncToasts();
        if (self.menu.open) {
            // Seen as they come while the list is open.
            self.notes.unread = false;
            try self.placeMenu();
        }
        self.restyle();
    }

    // ---- tooltip ----

    /// Shows the tooltip for what the pointer is over on the panel, or hides it.
    fn updateTip(self: *Shell) Error!void {
        var buf: [160]u8 = undefined;
        const text = self.tipFor(self.hovered, &buf);
        if (text.len == 0 or self.launch.open) {
            self.closePopup(&self.tip);
            return;
        }
        const r = self.regionOf(self.hovered) orelse {
            self.closePopup(&self.tip);
            return;
        };
        @memcpy(self.tip_text[0..text.len], text);
        self.tip_len = text.len;
        const w: u32 = @intFromFloat(@ceil(font.textWidth(&self.fonts.ui, text, tip_size / self.fonts.ui.units_per_em) + 18));
        const centre = bar_gap + (r.x0 + r.x1) / 2;
        const screen_w: f32 = @floatFromInt(self.bar.size[0] + 2 * bar_gap);
        const left = std.math.clamp(centre - @as(f32, @floatFromInt(w)) / 2, 4, @max(screen_w - @as(f32, @floatFromInt(w)) - 4, 4));
        const a = p.zwlr_layer_surface_v1.Anchor;
        const side = fromPanel(bar_gap + bar_h + 6);
        try self.openPopup(&self.tip, .{
            .namespace = tip_namespace,
            .anchor = side.edge | a.left,
            .margin = .{ side.margin_top, 0, side.margin_bottom, @intFromFloat(left) },
            .size = .{ w, tip_h },
            .input = false,
        });
    }

    fn tipFor(self: *Shell, hit: Hit, buf: []u8) []const u8 {
        return switch (hit) {
            .none => "",
            .launcher => "Launcher (Super+Space)",
            .desk => |n| std.fmt.bufPrint(buf, "Desktop {d}", .{n}) catch "",
            .task => |i| if (i < self.task_count) self.taskTip(&self.tasks[i], buf) else "",
            .tray => |slot| switch (slot) {
                .network => switch (self.network.kind) {
                    .unknown => "Network",
                    .offline => "Offline",
                    .wired => std.fmt.bufPrint(buf, "Wired: {s}", .{self.network.nameText()}) catch "Wired",
                    .wifi => std.fmt.bufPrint(buf, "Wi-Fi: {s}", .{self.network.nameText()}) catch "Wi-Fi",
                },
                .sound => if (!self.sound.known)
                    "Sound"
                else if (self.sound.muted)
                    "Sound: muted · click to unmute"
                else
                    std.fmt.bufPrint(buf, "Sound: {d}% · scroll to change, click to mute", .{self.sound.volume}) catch "Sound",
                .bell => "Notifications",
            },
            .show_desktop => "Show desktop",
        };
    }

    /// "Ghostty — click to open", or the desktops its windows are on.
    fn taskTip(self: *Shell, t: *const Task, buf: []u8) []const u8 {
        const name = self.taskName(t);
        if (t.windows == 0) return std.fmt.bufPrint(buf, "{s} — click to open", .{name}) catch name;
        if (t.windows == 1) return name;
        return std.fmt.bufPrint(buf, "{s} · {d} windows", .{ name, t.windows }) catch name;
    }

    fn taskName(self: *const Shell, t: *const Task) []const u8 {
        const key = t.key(&self.apps);
        return if (t.entry) |e| self.apps.entries.items[e].name else ui.lastPart(key);
    }

    fn renderTip(self: *Shell, canvas: *draw.Canvas, s: f32) void {
        const frame: draw.Box = .{ .x = 0, .y = 0, .w = @floatFromInt(canvas.width), .h = @floatFromInt(canvas.height) };
        ui.glass(canvas, frame, 8 * s, s, T, glassAlpha());
        const px = tip_size * s;
        _ = canvas.text(&self.fonts.ui, self.tip_text[0..self.tip_len], 9 * s, frame.h / 2 + px * 0.36, px, theme.Theme.c(T.ink, 1));
    }

    // ---- pointer ----

    fn pointerEvent(self: *Shell, e: p.wl_pointer.Event) Error!void {
        const c = &self.conn;
        switch (e) {
            .enter => |v| {
                self.pointer_on = v.surface;
                if (self.cursor != 0) try p.wp_cursor_shape_device_v1.set_shape(c, self.cursor, v.serial, p.wp_cursor_shape_device_v1.Shape.default);
                try self.pointerAt(@floatCast(v.surface_x.toFloat()), @floatCast(v.surface_y.toFloat()));
            },
            .leave => {
                self.pointer_on = 0;
                try self.pointerAt(-1, -1);
            },
            .motion => |v| try self.pointerAt(@floatCast(v.surface_x.toFloat()), @floatCast(v.surface_y.toFloat())),
            .button => |v| if (v.state == p.wl_pointer.ButtonState.pressed) try self.click(),
            .axis => |v| if (self.pointer_on == self.bar.surface and v.axis == p.wl_pointer.Axis.vertical_scroll) {
                if (self.hovered.eql(.{ .tray = .sound })) {
                    self.scroll += @floatCast(v.value.toFloat());
                    if (@abs(self.scroll) >= 10) {
                        const up = self.scroll < 0;
                        self.scroll = 0;
                        try self.volume(tray.changeVolume(up, 5));
                    }
                    return;
                }
                if (self.hovered != .desk) return;
                self.scroll += @floatCast(v.value.toFloat());
                if (@abs(self.scroll) >= 10) {
                    const step: i32 = if (self.scroll > 0) 1 else -1;
                    self.scroll = 0;
                    const next = std.math.clamp(@as(i32, self.workspaces.active) + step, 1, desks);
                    focusWorkspace(@intCast(next));
                }
            },
            else => {},
        }
    }

    fn pointerAt(self: *Shell, x: f32, y: f32) Error!void {
        self.pointer_x = x;
        self.pointer_y = y;
        if (self.launch.open and self.pointer_on == self.launch.surface) {
            if (self.launcher.rowAt(y)) |row| if (row != self.launcher.sel) {
                self.launcher.sel = row;
                self.launch.dirty = true;
            };
        }
        if (self.menu.open) {
            var items: [notes_ui.menu_items]*const notify.Note = undefined;
            const hit: notes_ui.MenuHit = if (self.pointer_on == self.menu.surface) notes_ui.menuAt(&self.fonts, self.menuItems(&items), x, y) else .none;
            if (!std.meta.eql(hit, self.menu_hover)) {
                self.menu_hover = hit;
                self.menu.dirty = true;
            }
        }
        try self.hover(if (self.pointer_on == self.bar.surface) x else -1);
    }

    fn hover(self: *Shell, x: f32) Error!void {
        var hit: Hit = .none;
        if (x >= 0) for (self.regions[0..self.region_count]) |r| {
            if (x >= r.x0 and x < r.x1) {
                hit = r.hit;
                break;
            }
        };
        if (!hit.eql(self.hovered)) {
            self.hovered = hit;
            self.restyle();
            try self.updateTip();
        }
    }

    fn click(self: *Shell) Error!void {
        if (self.launch.open and self.pointer_on == self.launch.surface) {
            if (self.launcher.rowAt(self.pointer_y)) |row| {
                const entry = self.launcher.results[row];
                self.closePopup(&self.launch);
                self.startApp(entry);
            }
            return;
        }
        if (self.catcher.open and self.pointer_on == self.catcher.surface) {
            self.closePopup(&self.launch);
            self.closePopup(&self.menu);
            return;
        }
        if (self.toast.open and self.pointer_on == self.toast.surface) {
            var shown: [notify.max_toasts]*const notify.Note = undefined;
            const n = self.notes.toasts(&shown);
            if (notes_ui.toastAt(&self.fonts, shown[0..n], self.pointer_y)) |id| {
                self.notes.activate(id);
                try self.notesChanged();
            }
            return;
        }
        if (self.menu.open and self.pointer_on == self.menu.surface) {
            var items: [notes_ui.menu_items]*const notify.Note = undefined;
            switch (notes_ui.menuAt(&self.fonts, self.menuItems(&items), self.pointer_x, self.pointer_y)) {
                .none => {},
                .clear => {
                    self.notes.clear();
                    try self.notesChanged();
                },
                .note => |id| {
                    self.notes.activate(id);
                    self.closePopup(&self.menu);
                    try self.notesChanged();
                },
            }
            return;
        }
        if (self.pointer_on != self.bar.surface) return;
        self.closePopup(&self.tip);
        switch (self.hovered) {
            .desk => |n| focusWorkspace(n),
            .task => |i| if (i < self.task_count) self.openTask(&self.tasks[i]),
            .launcher => try self.toggleLauncher(),
            .show_desktop => self.showDesktop(),
            .tray => |slot| try self.trayClick(slot),
            .none => {},
        }
    }

    fn trayClick(self: *Shell, slot: Tray) Error!void {
        switch (slot) {
            .network => {
                self.network = tray.readNetwork();
                self.restyle();
                var buf: [96]u8 = undefined;
                try self.showOsd(self.tipFor(.{ .tray = .network }, &buf));
            },
            .sound => try self.volume(tray.toggleMute()),
            .bell => try self.toggleMenu(),
        }
    }

    /// Shows a new sound state: the icon, and the level in the pop-up.
    fn volume(self: *Shell, now: tray.Sound) Error!void {
        const was_muted = self.sound.muted;
        self.sound = now;
        if (was_muted != now.muted) self.restyle();
        if (!now.known) return self.showOsd("No sound device");
        if (now.muted) return self.showOsd("Muted");
        var buf: [32]u8 = undefined;
        try self.showOsd(std.fmt.bufPrint(&buf, "Volume {d}%", .{now.volume}) catch "Volume");
        // A tooltip open over the icon shows the new level too.
        if (self.tip.open) try self.updateTip();
    }

    fn readTray(self: *Shell) void {
        const sound = tray.readSound();
        const net = tray.readNetwork();
        if (sound.muted != self.sound.muted or sound.known != self.sound.known or net.kind != self.network.kind) self.restyle();
        self.sound = sound;
        self.network = net;
        self.tray_read = sys.monoNs();
    }

    /// Hides every window on this desktop, or brings back what the last click hid.
    fn showDesktop(self: *Shell) void {
        if (self.hidden_count > 0) {
            var ws: [24]u8 = undefined;
            for (self.hidden[0..self.hidden_count]) |*st| {
                const name = std.fmt.bufPrint(&ws, "{d}", .{st.from}) catch continue;
                hypr.moveWindow(st.addr(), name, false);
            }
            self.hidden_count = 0;
            return;
        }
        var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
        defer arena.deinit();
        const list = hypr.clients(arena.allocator()) orelse return;
        for (list) |cl| {
            if (cl.workspace.id != self.workspaces.active or self.hidden_count == self.hidden.len) continue;
            if (!hypr.validAddress(cl.address)) continue;
            var st: Stashed = .{ .from = cl.workspace.id };
            @memcpy(st.address[0..cl.address.len], cl.address);
            st.address_len = @intCast(cl.address.len);
            self.hidden[self.hidden_count] = st;
            self.hidden_count += 1;
            hypr.moveWindow(cl.address, hide_workspace, true);
        }
    }

    /// Puts the focused window away (KDE: clicking the icon of the window that has focus).
    fn minimizeFocused(self: *Shell, key: []const u8) void {
        if (self.minimized_count == self.minimized.len) return;
        var buf: [20]u8 = undefined;
        const address = hypr.activeAddress(&buf) orelse return;
        var st: Stashed = .{ .from = self.workspaces.active };
        @memcpy(st.address[0..address.len], address);
        st.address_len = @intCast(address.len);
        const k = @min(key.len, st.key.len);
        @memcpy(st.key[0..k], key[0..k]);
        st.key_len = @intCast(k);
        self.minimized[self.minimized_count] = st;
        self.minimized_count += 1;
        hypr.moveWindow(address, minimize_workspace, true);
    }

    /// Brings back the app's last minimised window onto this desktop. False if it has none.
    fn restoreMinimized(self: *Shell, key: []const u8) bool {
        var i = self.minimized_count;
        while (i > 0) {
            i -= 1;
            const st = self.minimized[i];
            if (!std.mem.eql(u8, st.keyText(), key)) continue;
            std.mem.copyForwards(Stashed, self.minimized[i .. self.minimized_count - 1], self.minimized[i + 1 .. self.minimized_count]);
            self.minimized_count -= 1;
            // Gone since? Then try an older one.
            if (!self.windowExists(st.addr())) continue;
            var ws: [24]u8 = undefined;
            const name = std.fmt.bufPrint(&ws, "{d}", .{self.workspaces.active}) catch return false;
            hypr.moveWindow(st.addr(), name, false);
            hypr.focusWindow(st.addr());
            return true;
        }
        return false;
    }

    fn windowExists(self: *Shell, address: []const u8) bool {
        _ = self;
        var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
        defer arena.deinit();
        const list = hypr.clients(arena.allocator()) orelse return false;
        for (list) |cl| if (std.mem.eql(u8, cl.address, address)) return true;
        return false;
    }

    /// Raises the app's window (the next one if it already has focus), or starts the app.
    /// Its only window, already focused, is minimised; a minimised one comes back.
    fn openTask(self: *Shell, t: *const Task) void {
        const key = t.key(&self.apps);
        if (self.restoreMinimized(key)) return;
        var newest: ?usize = null;
        var oldest: ?usize = null;
        var focused = false;
        for (self.windows.list[0..self.windows.count], 0..) |*w, i| {
            if (!std.mem.eql(u8, self.taskKeyFor(w.appId()), key)) continue;
            if (w.activated) {
                focused = true;
                continue;
            }
            const serial = self.windows.focus_serial[i];
            if (newest == null or serial > self.windows.focus_serial[newest.?]) newest = i;
            if (oldest == null or serial < self.windows.focus_serial[oldest.?]) oldest = i;
        }
        const pick = if (focused) oldest else newest;
        if (pick) |i| {
            if (self.seat != 0) p.zwlr_foreign_toplevel_handle_v1.activate(&self.conn, self.windows.list[i].handle, self.seat) catch {};
            return;
        }
        if (focused) {
            // Its only window already has focus.
            self.minimizeFocused(key);
            return;
        }
        self.startApp(t.entry orelse return);
    }

    /// Starts an app through Hyprland (so it isn't our child). Terminal apps open in Ghostty.
    fn startApp(self: *Shell, entry: usize) void {
        const e = &self.apps.entries.items[entry];
        var cmd: [512]u8 = undefined;
        const line = apps_mod.command(e.exec, &cmd);
        if (line.len == 0 or std.mem.indexOf(u8, line, "]==]") != null) return;
        var buf: [600]u8 = undefined;
        const request = (if (e.terminal)
            std.fmt.bufPrint(&buf, "dispatch hl.dsp.exec_cmd([==[ghostty -e {s}]==])", .{line})
        else
            std.fmt.bufPrint(&buf, "dispatch hl.dsp.exec_cmd([==[{s}]==])", .{line})) catch return;
        var answer: [128]u8 = undefined;
        _ = hypr.request(request, &answer);
    }

    /// The task key a window's app id groups under: its .desktop id, or the app id itself.
    fn taskKeyFor(self: *Shell, app_id: []const u8) []const u8 {
        return if (self.entryFor(app_id)) |e| self.apps.entries.items[e].id else app_id;
    }

    /// The app a window belongs to: by its class (the Wayland app id), else by the initial
    /// class Hyprland remembers for it (asked once per unknown class).
    fn entryFor(self: *Shell, class: []const u8) ?usize {
        if (self.apps.forAppId(class)) |e| return e;
        if (class.len == 0 or class.len > 96) return null;
        for (self.initial[0..self.initial_count]) |*known| {
            if (std.mem.eql(u8, known.class[0..known.class_len], class)) return known.entry;
        }
        var entry: ?usize = null;
        var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
        defer arena.deinit();
        if (hypr.clients(arena.allocator())) |list| for (list) |cl| {
            if (std.mem.eql(u8, cl.class, class) and cl.initialClass.len > 0) {
                entry = self.apps.forWindow(class, cl.initialClass);
                break;
            }
        };
        if (self.initial_count == self.initial.len) self.initial_count = 0;
        var known: Initial = .{ .entry = entry, .class_len = class.len };
        @memcpy(known.class[0..class.len], class);
        self.initial[self.initial_count] = known;
        self.initial_count += 1;
        return entry;
    }

    fn rebuildTasks(self: *Shell) void {
        var n: usize = 0;
        for (self.apps.pinned.items) |e| {
            if (n == max_tasks) break;
            self.tasks[n] = .{ .entry = e };
            n += 1;
        }
        for (self.windows.list[0..self.windows.count]) |*w| {
            if (!w.ready) continue;
            const key = self.taskKeyFor(w.appId());
            var found: ?usize = null;
            for (self.tasks[0..n], 0..) |*t, i| if (std.mem.eql(u8, t.key(&self.apps), key)) {
                found = i;
                break;
            };
            const i = found orelse blk: {
                if (n == max_tasks) continue;
                var t: Task = .{ .entry = self.entryFor(w.appId()) };
                if (t.entry == null) {
                    const len = @min(w.app_id_len, t.app_id.len);
                    @memcpy(t.app_id[0..len], w.app_id[0..len]);
                    t.app_id_len = len;
                }
                self.tasks[n] = t;
                n += 1;
                break :blk n - 1;
            };
            self.tasks[i].windows +|= 1;
            if (w.activated) self.tasks[i].active = true;
        }
        self.task_count = n;
        self.restyle();
    }

    // ---- drawing ----

    fn monoAdvance(self: *const Shell, size: f32) f32 {
        return self.fonts.mono.advance(self.fonts.mono.glyphIndex('0')) * size / self.fonts.mono.units_per_em;
    }

    fn clockWidth(self: *const Shell) f32 {
        return 4 + 8 * self.monoAdvance(clock_size) + 4;
    }

    fn ramTextWidth(self: *const Shell) f32 {
        return 5 * self.monoAdvance(ram_size);
    }

    /// Lays out the panel (logical pixels) and records where each control is.
    fn layout(self: *Shell) void {
        const w: f32 = @floatFromInt(self.bar.size[0]);
        var n: usize = 0;
        var x: f32 = bar_pad + self.clockWidth() + group_gap;
        self.regions[n] = .{ .x0 = x, .x1 = x + btn_size, .hit = .launcher };
        n += 1;
        x += btn_size + group_gap + 1 + group_gap;
        for (1..desks + 1) |d| {
            self.regions[n] = .{ .x0 = x, .x1 = x + desk_size, .hit = .{ .desk = @intCast(d) } };
            n += 1;
            x += desk_size + 2;
        }
        const count: f32 = @floatFromInt(self.task_count);
        const total = count * task_size + @max(count - 1, 0) * task_gap;
        x = @round((w - total) / 2);
        for (0..self.task_count) |i| {
            self.regions[n] = .{ .x0 = x, .x1 = x + task_size, .hit = .{ .task = @intCast(i) } };
            n += 1;
            x += task_size + task_gap;
        }
        var r = w - bar_pad;
        self.regions[n] = .{ .x0 = r - 8, .x1 = r, .hit = .show_desktop };
        n += 1;
        r -= 8 + 2 + group_gap;
        const slots = [_]Tray{ .bell, .sound, .network };
        for (slots) |slot| {
            self.regions[n] = .{ .x0 = r - btn_size, .x1 = r, .hit = .{ .tray = slot } };
            n += 1;
            r -= btn_size + 2;
        }
        self.region_count = n;
    }

    fn regionOf(self: *const Shell, hit: Hit) ?Region {
        for (self.regions[0..self.region_count]) |r| if (r.hit.eql(hit)) return r;
        return null;
    }

    fn renderBase(self: *Shell, canvas: *draw.Canvas) void {
        const s: f32 = @floatFromInt(self.bar.scale);
        const w: f32 = @floatFromInt(self.bar.size[0]);
        const h: f32 = bar_h;
        canvas.clear();
        const frame: draw.Box = .{ .x = 0, .y = 0, .w = w * s, .h = h * s };
        canvas.box(frame, bar_radius * s, theme.Theme.c(T.glass, glassAlpha()), theme.Theme.c(T.hl, 0.10), s);
        ui.frost(canvas, frame, bar_radius * s, T);

        // Launcher button: four rounded squares.
        if (self.regionOf(.launcher)) |r| {
            const bx = r.x0 * s;
            const by = (h - btn_size) / 2 * s;
            if (self.hovered.eql(.launcher)) canvas.box(.{ .x = bx, .y = by, .w = btn_size * s, .h = btn_size * s }, 10 * s, theme.Theme.c(T.hl, 0.08), null, 0);
            const ox = bx + (btn_size - 16) / 2 * s;
            const oy = by + (btn_size - 16) / 2 * s;
            for ([_][2]f32{ .{ 1, 1 }, .{ 9, 1 }, .{ 1, 9 }, .{ 9, 9 } }) |at| {
                canvas.box(.{ .x = ox + at[0] * s, .y = oy + at[1] * s, .w = 6 * s, .h = 6 * s }, 2 * s, theme.Theme.c(T.ink, 1), null, 0);
            }
            // The separator after it.
            const sx = (r.x1 + group_gap) * s;
            canvas.box(.{ .x = sx, .y = (h - 22) / 2 * s, .w = s, .h = 22 * s }, 0, theme.Theme.c(T.hl, 0.12), null, 0);
        }

        // Desktops.
        const desk_px = clock_size * s;
        for (1..desks + 1) |d| {
            const r = self.regionOf(.{ .desk = @intCast(d) }) orelse continue;
            const box: draw.Box = .{ .x = r.x0 * s, .y = (h - desk_size) / 2 * s, .w = desk_size * s, .h = desk_size * s };
            const on = d == self.workspaces.active;
            const bg: f32 = if (on) 0.16 else if (self.hovered.eql(.{ .desk = @intCast(d) })) 0.08 else 0;
            if (bg > 0) canvas.box(box, 5 * s, theme.Theme.c(T.ink, bg), null, 0);
            const alpha: f32 = if (on) 1 else if (self.workspaces.open[d]) 0.75 else 0.35;
            var label: [2]u8 = undefined;
            const text = std.fmt.bufPrint(&label, "{d}", .{d}) catch unreachable;
            const tw = self.monoAdvance(desk_px);
            _ = canvas.text(&self.fonts.mono, text, box.x + (box.w - tw) / 2, box.y + box.h / 2 + desk_px * 0.36, desk_px, theme.Theme.c(T.ink, alpha));
        }

        // Apps.
        for (self.tasks[0..self.task_count], 0..) |*t, i| {
            const r = self.regionOf(.{ .task = @intCast(i) }) orelse continue;
            const box: draw.Box = .{ .x = r.x0 * s, .y = (h - task_size) / 2 * s, .w = task_size * s, .h = task_size * s };
            if (t.active) {
                canvas.box(box, 10 * s, theme.Theme.c(T.accent, 0.16), null, 0);
            } else if (self.hovered.eql(.{ .task = @intCast(i) })) {
                canvas.box(box, 10 * s, theme.Theme.c(T.hl, 0.08), null, 0);
            }
            const key = t.key(&self.apps);
            const ic: draw.Box = .{ .x = box.x + 5 * s, .y = box.y + 5 * s, .w = 26 * s, .h = 26 * s };
            ui.appIcon(canvas, &self.fonts, T, &self.icons, ic, key, self.taskName(t), self.apps.iconFor(t.entry, t.app_id[0..t.app_id_len]), 11 * s);
            if (t.windows > 0) {
                const mw: f32 = if (t.active) 14 else 5;
                const mark: draw.Box = .{ .x = box.x + (box.w - mw * s) / 2, .y = box.y + box.h - 4 * s, .w = mw * s, .h = 3 * s };
                canvas.box(mark, 2 * s, if (t.active) theme.Theme.c(T.accent, 1) else theme.Theme.c(T.ink2, 1), null, 0);
            }
        }

        // Tray icons.
        for ([_]Tray{ .network, .sound, .bell }) |slot| {
            const r = self.regionOf(.{ .tray = slot }) orelse continue;
            const icon: icons.Icon = switch (slot) {
                .network => switch (self.network.kind) {
                    .unknown, .wifi => .wifi,
                    .wired => .wired,
                    .offline => .offline,
                },
                .sound => if (self.sound.known and self.sound.muted) .sound_off else .sound,
                .bell => .bell,
            };
            const box: draw.Box = .{ .x = r.x0 * s, .y = (h - btn_size) / 2 * s, .w = btn_size * s, .h = btn_size * s };
            if (self.hovered.eql(.{ .tray = slot })) canvas.box(box, 10 * s, theme.Theme.c(T.hl, 0.08), null, 0);
            icons.stroke(canvas, icon, box.x + (btn_size - 15) / 2 * s, box.y + (btn_size - 15) / 2 * s, 15 * s, theme.Theme.c(T.ink2, 1));
            if (slot == .bell and self.notes.unread) {
                canvas.circle(.{ .x = box.x + 18 * s, .y = box.y + 6 * s, .w = 7 * s, .h = 7 * s }, theme.Theme.c(T.accent, 1));
            }
        }

        // Show-desktop strip: a line on its left, lit on hover.
        if (self.regionOf(.show_desktop)) |r| {
            const box: draw.Box = .{ .x = r.x0 * s, .y = (h - 30) / 2 * s, .w = 8 * s, .h = 30 * s };
            if (self.hovered.eql(.show_desktop)) canvas.box(box, 0, theme.Theme.c(T.hl, 0.10), null, 0);
            canvas.box(.{ .x = box.x, .y = box.y, .w = s, .h = box.h }, 0, theme.Theme.c(T.hl, 0.12), null, 0);
        }

        // The RAM bar's empty track (its fill and number change, so they are drawn per tick).
        const track = self.ramTrack();
        canvas.box(.{ .x = track.x * s, .y = track.y * s, .w = track.w * s, .h = track.h * s }, 3 * s, theme.Theme.c(T.hl, 0.12), null, 0);
    }

    /// The RAM bar, logical pixels: right of it the number, then the tray.
    fn ramTrack(self: *const Shell) draw.Box {
        const tray_left = if (self.regionOf(.{ .tray = .network })) |r| r.x0 else 0;
        const right = tray_left - group_gap;
        const x = right - self.ramTextWidth() - 6 - 46;
        return .{ .x = x, .y = (bar_h - 6) / 2, .w = 46, .h = 6 };
    }

    /// Clock and RAM, over the base. Returns their two spans, buffer pixels, for damage.
    fn renderTick(self: *Shell, canvas: *draw.Canvas) [2][2]i32 {
        const s: f32 = @floatFromInt(self.bar.scale);
        const h: f32 = bar_h;
        var buf: [16]u8 = undefined;
        const now = clock.now();
        const time = now.time(&buf);
        const cpx = clock_size * s;
        const cx = (bar_pad + 4) * s;
        _ = canvas.text(&self.fonts.mono, time, cx, (h / 2) * s + cpx * 0.36, cpx, theme.Theme.c(T.ink, 1));

        const track = self.ramTrack();
        const ram = readRam();
        if (ram.total > 0) {
            const frac = std.math.clamp(@as(f32, @floatFromInt(ram.used)) / @as(f32, @floatFromInt(ram.total)), 0, 1);
            if (frac > 0) canvas.box(.{ .x = track.x * s, .y = track.y * s, .w = @max(track.w * frac, 6) * s, .h = track.h * s }, 3 * s, theme.Theme.c(T.accent, 1), null, 0);
            var t: [16]u8 = undefined;
            const gib = @as(f32, @floatFromInt(ram.used)) / (1024 * 1024);
            const text = std.fmt.bufPrint(&t, "{d:.1}G", .{gib}) catch "";
            const rpx = ram_size * s;
            _ = canvas.text(&self.fonts.mono, text, (track.x + track.w + 6) * s, (h / 2) * s + rpx * 0.36, rpx, theme.Theme.c(T.ink2, 1));
        }
        const clock_span: [2]i32 = .{ @intFromFloat(@floor(bar_pad * s)), @intFromFloat(@ceil(self.clockWidth() * s)) };
        const ram_x: i32 = @intFromFloat(@floor((track.x - 1) * s));
        const ram_span: [2]i32 = .{ ram_x, @intFromFloat(@ceil((track.w + 6 + self.ramTextWidth() + 2) * s)) };
        return .{ clock_span, ram_span };
    }

    fn paintBar(self: *Shell) Error!void {
        const b = &self.bar;
        if (b.size[0] == 0 or b.size[1] == 0) return;
        const c = &self.conn;
        const px = b.pixelSize();
        if (b.shm == null or b.shm.?.width != px[0] or b.shm.?.height != px[1]) {
            if (b.shm) |*old| old.deinit(c);
            b.shm = try Shm.create(c, self.shm, "ryos-panel", px[0], px[1], 2);
            const gpa = std.heap.page_allocator;
            if (self.base.len > 0) gpa.free(self.base);
            if (self.mask.len > 0) gpa.free(self.mask);
            if (self.acc.len > 0) gpa.free(self.acc);
            self.base = try gpa.alloc(u32, px[0] * px[1]);
            self.mask = try gpa.alloc(f32, px[0] * px[1]);
            self.acc = try gpa.alloc(f32, (px[0] + 2) * px[1]);
            self.drawn = .{ 0, 0 };
            self.base_valid = false;
        }
        const shm = &b.shm.?;
        const i: usize = if (!shm.busy[0]) 0 else if (!shm.busy[1]) 1 else return;
        if (!self.base_valid) {
            self.layout();
            var base: draw.Canvas = .{ .pixels = self.base, .width = px[0], .height = px[1], .mask = self.mask, .acc = self.acc };
            self.renderBase(&base);
            self.base_valid = true;
        }
        const pixels = shm.pixels(i);
        @memcpy(pixels, self.base);
        var canvas: draw.Canvas = .{ .pixels = pixels, .width = px[0], .height = px[1], .mask = self.mask, .acc = self.acc };
        const spans = self.renderTick(&canvas);
        try p.wl_surface.set_buffer_scale(c, b.surface, @intCast(b.scale));
        try p.wl_surface.attach(c, b.surface, shm.ids[i], 0, 0);
        if (self.drawn[i] == self.gen) {
            for (spans) |span| try p.wl_surface.damage_buffer(c, b.surface, span[0], 0, span[1], @intCast(px[1]));
        } else {
            try p.wl_surface.damage_buffer(c, b.surface, 0, 0, @intCast(px[0]), @intCast(px[1]));
        }
        try p.wl_surface.commit(c, b.surface);
        shm.busy[i] = true;
        self.drawn[i] = self.gen;
        b.dirty = false;
    }

    fn paintWall(self: *Shell) Error!void {
        const wl = &self.wall;
        if (wl.size[0] == 0 or wl.size[1] == 0) return;
        const c = &self.conn;
        const px = wl.pixelSize();
        if (wl.shm) |*old| old.deinit(c);
        wl.shm = try Shm.create(c, self.shm, "ryos-wallpaper", px[0], px[1], 1);
        const shm = &wl.shm.?;
        var canvas: draw.Canvas = .{ .pixels = shm.pixels(0), .width = px[0], .height = px[1], .mask = &.{}, .acc = &.{} };
        const fill: u32 = 0xff000000 | (@as(u32, T.base[0]) << 16) | (@as(u32, T.base[1]) << 8) | T.base[2];
        @memset(canvas.pixels, fill);
        if (T.wall == .layers) {
            wallgen.render(&canvas, T.wall.layers, T.base);
        } else if (config.file("wallpaper")) |path| {
            if (image.load(path.z(), @intCast(px[0]), @intCast(px[1]))) |img_| {
                var img = img_;
                defer img.deinit();
                image.cover(&canvas, &img);
            } else |err| say("ryos shell: wallpaper {s}: {s}\n", .{ path.slice(), @errorName(err) });
            // The decode's big buffers go back to the system, not into malloc's free lists.
            _ = malloc_trim(0);
        }
        try p.wl_surface.set_buffer_scale(c, wl.surface, @intCast(wl.scale));
        try p.wl_surface.attach(c, wl.surface, shm.ids[0], 0, 0);
        try p.wl_surface.damage_buffer(c, wl.surface, 0, 0, @intCast(px[0]), @intCast(px[1]));
        try p.wl_surface.commit(c, wl.surface);
        wl.dirty = false;
    }
};

extern "c" fn malloc_trim(pad: usize) c_int;

fn focusWorkspace(n: u8) void {
    var command: [64]u8 = undefined;
    var answer: [64]u8 = undefined;
    const text = std.fmt.bufPrint(&command, "dispatch hl.dsp.focus({{ workspace = {d} }})", .{n}) catch return;
    _ = hypr.request(text, &answer);
}

const Ram = struct { used: u64 = 0, total: u64 = 0 };

/// Used and total memory in KiB, as `free` counts it: total minus available.
fn readRam() Ram {
    const fd = sys.open("/proc/meminfo", .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0) catch return .{};
    defer sys.close(fd);
    var buf: [512]u8 = undefined;
    const n = sys.read(fd, &buf) catch return .{};
    return parseMeminfo(buf[0..n]);
}

fn parseMeminfo(text: []const u8) Ram {
    var total: u64 = 0;
    var avail: u64 = 0;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        const colon = std.mem.indexOfScalar(u8, line, ':') orelse continue;
        const rest = std.mem.trim(u8, line[colon + 1 ..], " kB\t");
        const v = std.fmt.parseInt(u64, rest, 10) catch continue;
        if (std.mem.eql(u8, line[0..colon], "MemTotal")) total = v;
        if (std.mem.eql(u8, line[0..colon], "MemAvailable")) avail = v;
    }
    if (total == 0 or avail > total) return .{};
    return .{ .used = total - avail, .total = total };
}

fn say(comptime fmt: []const u8, args: anytype) void {
    var buf: [512]u8 = undefined;
    const text = std.fmt.bufPrint(&buf, fmt, args) catch return;
    sys.writeAll(2, text) catch {};
}

const Global = struct { name: u32, interface: p.Interface, version: u32 };

const Collect = struct {
    list: [64]Global = undefined,
    count: usize = 0,

    pub const HandleError = wire.Error;

    pub fn handle(self: *Collect, m: wire.Message) wire.Error!void {
        if (m.interface != .wl_registry) return;
        switch (try m.decode(p.wl_registry)) {
            .global => |g| {
                if (self.count == self.list.len) return;
                const interface = std.meta.stringToEnum(p.Interface, g.interface) orelse return;
                self.list[self.count] = .{ .name = g.name, .interface = interface, .version = g.version };
                self.count += 1;
            },
            .global_remove => {},
        }
    }

    /// Binds `I` with the highest version up to `most`. 0 if missing or older than `least`.
    fn bind(self: *const Collect, c: *wire.Conn, registry: u32, comptime I: type, least: u32, most: u32) wire.Error!u32 {
        for (self.list[0..self.count]) |g| {
            if (g.interface != @field(p.Interface, I.name)) continue;
            if (g.version < least) return 0;
            return try p.wl_registry.bind(c, registry, I, @min(g.version, most), g.name);
        }
        return 0;
    }
};

fn makeLayer(self: *Shell, s: *Surface, layer: u32, namespace: []const u8) Error!void {
    const c = &self.conn;
    s.surface = try p.wl_compositor.create_surface(c, self.compositor);
    s.layer = try p.zwlr_layer_shell_v1.get_layer_surface(c, self.layers, s.surface, 0, layer, namespace);
}

pub fn run() Error!void {
    var bases_arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    defer bases_arena.deinit();
    const bases = icon_theme.Bases.fromProcess(bases_arena.allocator()) catch return error.OutOfMemory;
    const first_settings = settings.read();
    var self: Shell = .{
        .conn = undefined,
        .fonts = try ui.Fonts.init(),
        .apps = .init(),
        .icons = .init(std.heap.c_allocator, bases, first_settings.iconTheme()),
    };
    defer self.apps.deinit();
    defer self.icons.deinit();
    self.apps.load();
    const c = &self.conn;
    try c.connect();
    defer c.deinit();

    const registry = try p.wl_display.get_registry(c, 1);
    var globals: Collect = .{};
    try c.roundtrip(&globals);
    self.compositor = try globals.bind(c, registry, p.wl_compositor, 4, 6);
    self.shm = try globals.bind(c, registry, p.wl_shm, 1, 1);
    self.layers = try globals.bind(c, registry, p.zwlr_layer_shell_v1, 1, 4);
    self.seat = try globals.bind(c, registry, p.wl_seat, 1, 7);
    self.cursor_shapes = try globals.bind(c, registry, p.wp_cursor_shape_manager_v1, 1, 1);
    self.toplevels = try globals.bind(c, registry, p.zwlr_foreign_toplevel_manager_v1, 1, 3);
    self.viewporter = try globals.bind(c, registry, p.wp_viewporter, 1, 1);
    if (self.compositor == 0 or self.shm == 0) return error.Missing;
    if (self.layers == 0) return error.NoLayerShell;

    const layer_shell = p.zwlr_layer_shell_v1.Layer;
    const surface = p.zwlr_layer_surface_v1;
    const anchor = surface.Anchor;

    try makeLayer(&self, &self.wall, layer_shell.background, wallpaper_namespace);
    try surface.set_anchor(c, self.wall.layer, anchor.top | anchor.bottom | anchor.left | anchor.right);
    try surface.set_exclusive_zone(c, self.wall.layer, -1);
    try surface.set_keyboard_interactivity(c, self.wall.layer, surface.KeyboardInteractivity.none);
    try p.wl_surface.commit(c, self.wall.surface);

    S = settings.read();
    draw.corner_exponent = S.cornerExponent();
    try makeLayer(&self, &self.bar, layer_shell.top, panel_namespace);
    try surface.set_size(c, self.bar.layer, 0, bar_h);
    try surface.set_exclusive_zone(c, self.bar.layer, bar_h);
    try surface.set_keyboard_interactivity(c, self.bar.layer, surface.KeyboardInteractivity.none);
    try self.placeBar();

    var answer: [8192]u8 = undefined;
    if (hypr.request("workspaces", &answer)) |a| self.workspaces.readList(a);
    if (hypr.request("activeworkspace", &answer)) |a| self.workspaces.readActive(a);
    var events = hypr.Events.open();
    defer if (events) |*e| e.close();
    self.rebuildTasks();
    var watch = config.Watch.open();
    defer if (watch) |*w| w.close();
    var control = ctl.Server.open();
    defer if (control) |*s| s.close();
    self.notes.open();
    defer self.notes.close();
    try self.useTheme(config.readTheme(), false);

    while (true) {
        // Events already read must be handled before drawing, or a configure sits unseen.
        while (try c.next()) |m| try self.handle(m);
        if (events) |*e| {
            const changed = e.pump(&self.workspaces) catch blk: {
                e.close();
                events = null;
                break :blk false;
            };
            if (changed) self.restyle();
            // `hyprctl reload` ran the config file again; put our options back over it
            // (config/hypr/hyprland.lua also runs ~/.config/ryos/hyprland.lua for this).
            if (self.workspaces.reloaded) {
                self.workspaces.reloaded = false;
                _ = settings.applyHypr(S, T, false, false);
            }
        }
        if (control) |*s| while (s.next()) |command| switch (command) {
            .launcher => try self.toggleLauncher(),
            .@"show-desktop" => self.showDesktop(),
            .notifications => try self.toggleMenu(),
            .@"volume-up" => try self.volume(tray.changeVolume(true, 5)),
            .@"volume-down" => try self.volume(tray.changeVolume(false, 5)),
            .mute => try self.volume(tray.toggleMute()),
        };
        while (self.keys.repeat()) |k| self.keyPressed(k);
        {
            const now = sys.monoNs();
            const wall_s: i64 = @intCast(@divTrunc(sys.wallNs(), std.time.ns_per_s));
            const came = self.notes.pump(now, wall_s);
            const went = self.notes.expire(now);
            if (came or went) try self.notesChanged();
        }
        const wall = sys.wallNs();
        const second: i64 = @intCast(wall / std.time.ns_per_s);
        if (second != self.last_second) {
            self.last_second = second;
            self.bar.dirty = true;
            if (sys.monoNs() -| self.tray_read >= 30 * std.time.ns_per_s) self.readTray();
        }
        if (self.osd.open and sys.monoNs() >= self.osd_until) self.closePopup(&self.osd);
        if (self.wall.dirty) try self.paintWall();
        if (self.bar.dirty) try self.paintBar();
        if (self.osd.dirty) try self.paintPopup(&self.osd, "ryos-osd", Shell.renderOsd);
        if (self.launch.dirty) try self.paintPopup(&self.launch, "ryos-launcher", Shell.renderLauncher);
        if (self.tip.dirty) try self.paintPopup(&self.tip, "ryos-tip", Shell.renderTip);
        if (self.toast.dirty) try self.paintPopup(&self.toast, "ryos-toast", Shell.renderToasts);
        if (self.menu.dirty) try self.paintPopup(&self.menu, "ryos-menu", Shell.renderMenu);
        if (self.catcher.dirty) try self.paintCatcher();
        try c.flushBlocking();

        var fds = [_]linux.pollfd{
            .{ .fd = c.fd, .events = linux.POLL.IN, .revents = 0 },
            .{ .fd = if (events) |e| e.fd else -1, .events = linux.POLL.IN, .revents = 0 },
            .{ .fd = if (watch) |w| w.fd else -1, .events = linux.POLL.IN, .revents = 0 },
            .{ .fd = if (control) |s| s.fd else -1, .events = linux.POLL.IN, .revents = 0 },
            .{ .fd = self.notes.fd(), .events = linux.POLL.IN | if (self.notes.wantsWrite()) @as(i16, linux.POLL.OUT) else 0, .revents = 0 },
        };
        var to_next = std.time.ns_per_s - wall % std.time.ns_per_s + std.time.ns_per_ms;
        if (self.osd.open) to_next = @min(to_next, self.osd_until -| sys.monoNs() + std.time.ns_per_ms);
        if (self.keys.untilRepeat()) |r| to_next = @min(to_next, r + std.time.ns_per_ms);
        if (self.notes.nextExpiry()) |at| to_next = @min(to_next, at -| sys.monoNs() + std.time.ns_per_ms);
        try sys.poll(&fds, to_next);
        if (fds[2].revents & linux.POLL.IN != 0) if (watch) |*w| {
            const what = w.changes(&.{ "theme", settings.file_name });
            if (what & 2 != 0) {
                const s = settings.read();
                if (!s.eql(S)) try self.useSettings(s);
            }
            if (what & 1 != 0) try self.useTheme(config.readTheme(), true);
        };
        if (fds[0].revents & (linux.POLL.HUP | linux.POLL.ERR) != 0 and fds[0].revents & linux.POLL.IN == 0) return error.Closed;
        if (fds[0].revents & linux.POLL.IN != 0) while (try c.fill()) {};
    }
}

test "meminfo gives used as total minus available" {
    const r = parseMeminfo("MemTotal:       16000000 kB\nMemFree:  100 kB\nMemAvailable:   10000000 kB\n");
    try std.testing.expectEqual(@as(u64, 6000000), r.used);
    try std.testing.expectEqual(@as(u64, 16000000), r.total);
}
