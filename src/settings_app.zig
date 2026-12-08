//! `ryos settings`: the Settings window (design/prototype.src.html, `.set` and `settingsHTML`).
//!
//! A plain xdg_toplevel drawn on the CPU like the shell's surfaces. Left: the page list
//! (Appearance, Panel, Windows, Display, Shortcuts). Right: the page. Display is not in the
//! prototype: each monitor's modes and scale from Hyprland, drawn with the prototype's rows,
//! segmented buttons and theme cells. A display change has to be kept within 15 s, or it
//! goes back by itself (a mode the monitor can't show leaves the screen black). Appearance ends with the icon
//! themes (not in the prototype): each installed theme with app icons, previewed with the
//! pinned apps' icons from it. Every change is written at once
//! (~/.config/ryos/settings, or ~/.config/ryos/theme for the theme grid); `ryos shell` watches
//! those files and applies them, so a slider changes the desktop while it is dragged.
//!
//! The layout is `View`: plain numbers from the prototype's CSS, in logical pixels, built
//! once per frame and used both to draw and to find what a click hit.

const std = @import("std");
const sys = @import("sys.zig");
const wire = @import("wayland/wire.zig");
const draw = @import("draw.zig");
const font = @import("font.zig");
const theme = @import("theme.zig");
const ui = @import("ui.zig");
const config = @import("config.zig");
const settings = @import("settings.zig");
const hypr = @import("hypr.zig");
const image = @import("image.zig");
const wallgen = @import("wallgen.zig");
const clock = @import("clock.zig");
const appicon = @import("appicon.zig");
const icon_theme = @import("icon_theme.zig");
const apps_mod = @import("apps.zig");
const display = @import("display.zig");
const Shm = @import("shm.zig").Shm;

const p = wire.p;
const linux = sys.linux;
const Box = draw.Box;
const Color = draw.Color;

pub const app_id = "io.github.fakelozic.ryos.settings";
/// The prototype's window (APPS: settings, w 640, h 560).
pub const default_w = 640;
pub const default_h = 560;

pub const Error = wire.Error || sys.Error || error{ Missing, OutOfMemory, BadFont, Closed };

// ---- the prototype's CSS, logical px ----

const nav_w: f32 = 150;
const nav_pad_y: f32 = 14;
const nav_pad_x: f32 = 10;
/// 12px text at line-height 1.5, padding 6px above and below.
const nav_item_h: f32 = 30;
const nav_px: f32 = 12;
const pg_pad_x: f32 = 18;
const pg_pad_y: f32 = 16;
/// h3: 600 15px, line-height normal (Inter: 1.21), margin-bottom 12.
const h3_px: f32 = 15;
const h3_h: f32 = 15 * 1.21;
const h3_gap: f32 = 12;
/// The theme grid: 4 columns, 8 apart; each cell has 1.5 border, 6 padding, a 46 high
/// preview, 5 under it, an 11px label at line-height 1.5.
const grid_gap: f32 = 8;
const th_h: f32 = 1.5 + 6 + 46 + 5 + 16.5 + 6 + 1.5;
const th_px: f32 = 11;
const grid_after: f32 = 14;
/// .row: padding 10px 12px, 6 apart, 12.5px at line-height 1.5; small: 11px, 2 above.
const row_pad_y: f32 = 10;
const row_pad_x: f32 = 12;
const row_gap: f32 = 6;
const row_px: f32 = 12.5;
const row_line: f32 = 12.5 * 1.5;
const small_px: f32 = 11;
const small_h: f32 = 2 + 11 * 1.5;
/// .seg: 3 padding and gap; buttons 500 11.5px, padding 5px 10px, line-height normal.
const seg_pad: f32 = 3;
const btn_px: f32 = 11.5;
const btn_h: f32 = 11.5 * 1.21 + 10;
const seg_h: f32 = btn_h + 2 * seg_pad;
/// input[type=range]: 140 wide, 16 high, Chrome's 2px margin.
const slider_w: f32 = 140;
const slider_h: f32 = 16;
const slider_margin: f32 = 2;
const thumb: f32 = 16;
const track_h: f32 = 8;
/// .sw: 38x22, knob 16.
const sw_w: f32 = 38;
const sw_h: f32 = 22;
/// .keys: 11.5px mono, line-height 2.
/// The icon theme rows: the name on the left, preview icons on the right.
const icon_row_h: f32 = 24 + 2 * row_pad_y;
const icon_preview: f32 = 24;
const icon_preview_gap: f32 = 6;
pub const max_icon_themes = 32;
pub const max_preview_icons = 5;

const keys_px: f32 = 11.5;
const keys_line: f32 = 23;

pub const Page = enum { look, panel, windows, display, keys };
const page_names = [_][]const u8{ "Appearance", "Panel", "Windows", "Display", "Shortcuts" };

/// Display page: monitors shown (settings keeps as many), modes listed for each, the mode
/// grid (3 columns, 8 apart, the theme cells' look), the scales offered (hundredths).
pub const max_monitors = settings.max_displays;
pub const max_modes = 60;
const mode_cols = 3;
const mode_h: f32 = 8 + 18 + 16.5 + 8;
/// The mode cell index that means "the monitor's preferred mode".
pub const auto_mode: u8 = 255;
const scale_choices = [_]struct { pct: u16, label: []const u8 }{
    .{ .pct = 100, .label = "100%" },
    .{ .pct = 125, .label = "125%" },
    .{ .pct = 150, .label = "150%" },
    .{ .pct = 200, .label = "200%" },
};
/// How long a display change waits to be kept.
pub const confirm_s = 15;

pub const Slider = enum {
    radius,
    frost,
    glass,

    fn range(sl: Slider) settings.Range {
        return switch (sl) {
            .radius => settings.radius_range,
            .frost => settings.frost_range,
            .glass => settings.glass_range,
        };
    }

    fn get(sl: Slider, s: settings.Settings) u8 {
        return switch (sl) {
            .radius => s.radius,
            .frost => s.frost,
            .glass => s.glass,
        };
    }

    fn set(sl: Slider, s: *settings.Settings, v: u8) void {
        switch (sl) {
            .radius => s.radius = v,
            .frost => s.frost = v,
            .glass => s.glass = v,
        }
    }
};

/// What a click can change.
pub const Target = union(enum) {
    page: Page,
    theme: u8,
    corners: settings.Corners,
    panel: settings.Panel,
    slider: Slider,
    follow_mouse,
    /// Index into View.icon_themes.
    icon_theme: u8,
    /// A mode cell: index into View.monitors, and into its modes (auto_mode: preferred).
    mode: ModeCell,
    scale: struct { mon: u8, pct: u16 },
    /// Keep the display change / go back now.
    keep,
    revert,
};

pub const ModeCell = struct { mon: u8, index: u8 };

const Kind = union(enum) {
    nav: Page,
    heading: []const u8,
    theme: u8,
    /// A row's background and its left text.
    row: struct { title: []const u8, small: []const u8 = "" },
    seg,
    button: struct { label: []const u8, on: bool, target: Target },
    slider: Slider,
    toggle: bool,
    /// Text on a row's right, `box` is where it goes (right-aligned).
    value: struct { text: []const u8, mono: bool },
    keys: u8,
    note: []const u8,
    /// A row of the icon theme list (index into View.icon_themes).
    icon_theme: u8,
    mode: ModeCell,
};

const Item = struct { box: Box, kind: Kind };

/// One line of the Shortcuts page: keys (Super, Shift, a key or a range of digits) and what
/// they do.
pub const Shortcut = struct {
    mods: u32 = 0,
    key: [32]u8 = undefined,
    key_len: u8 = 0,
    /// A run of digit keys with the same meaning ("1-6"): first and last.
    first: u8 = 0,
    last: u8 = 0,
    mouse: bool = false,
    desc: [64]u8 = undefined,
    desc_len: u8 = 0,

    pub fn keyName(sc: *const Shortcut, buf: []u8) []const u8 {
        if (sc.first != sc.last) return std.fmt.bufPrint(buf, "{c}-{c}", .{ sc.first, sc.last }) catch "";
        return sc.key[0..sc.key_len];
    }

    pub fn description(sc: *const Shortcut) []const u8 {
        return sc.desc[0..sc.desc_len];
    }
};

/// Hyprland's modifier bits (`j/binds` modmask), in the order they are shown.
const mod_names = [_]struct { bit: u32, name: []const u8 }{
    .{ .bit = 64, .name = "Super" },
    .{ .bit = 4, .name = "Ctrl" },
    .{ .bit = 8, .name = "Alt" },
    .{ .bit = 1, .name = "Shift" },
};

/// A bind as `hyprctl -j binds` lists it (only what the page uses).
pub const Bind = struct {
    modmask: u32 = 0,
    key: []const u8 = "",
    description: []const u8 = "",
    mouse: bool = false,
    dispatcher: []const u8 = "",
    submap: []const u8 = "",
};

/// Turns Hyprland's binds into lines: digit keys that do the same thing become one "1-6"
/// line, key names become readable. Returns the number of lines.
pub fn shortcutLines(binds: []const Bind, out: []Shortcut) usize {
    var n: usize = 0;
    for (binds) |b| {
        if (b.submap.len > 0) continue;
        const desc = if (b.description.len > 0) b.description else dispatcherName(b.dispatcher);
        const digit = b.key.len == 1 and b.key[0] >= '0' and b.key[0] <= '9';
        // Hyprland lists a loop's binds interleaved (Super+1, Super+Shift+1, Super+2, ...),
        // so look at every earlier line, not only the last.
        if (digit) {
            var merged = false;
            for (out[0..n]) |*prev| {
                if (prev.mods == b.modmask and prev.mouse == b.mouse and prev.first != 0 and prev.last + 1 == b.key[0] and std.mem.eql(u8, prev.description(), desc)) {
                    prev.last = b.key[0];
                    merged = true;
                    break;
                }
            }
            if (merged) continue;
        }
        if (n == out.len) break;
        var sc: Shortcut = .{ .mods = b.modmask, .mouse = b.mouse };
        const name = keyLabel(b.key, b.mouse);
        const kl = @min(name.len, sc.key.len);
        @memcpy(sc.key[0..kl], name[0..kl]);
        sc.key_len = @intCast(kl);
        if (digit) {
            sc.first = b.key[0];
            sc.last = b.key[0];
        }
        const dl = @min(desc.len, sc.desc.len);
        @memcpy(sc.desc[0..dl], desc[0..dl]);
        sc.desc_len = @intCast(dl);
        out[n] = sc;
        n += 1;
    }
    return n;
}

/// "HL.Dispatcher(exec_cmd)" -> "exec_cmd".
fn dispatcherName(d: []const u8) []const u8 {
    const open = std.mem.indexOfScalar(u8, d, '(') orelse return d;
    const close = std.mem.lastIndexOfScalar(u8, d, ')') orelse return d;
    return if (close > open) d[open + 1 .. close] else d;
}

fn keyLabel(key: []const u8, mouse: bool) []const u8 {
    if (mouse) {
        if (std.mem.eql(u8, key, "mouse:272")) return "drag";
        if (std.mem.eql(u8, key, "mouse:273")) return "right-drag";
        return key;
    }
    const names = [_][2][]const u8{
        .{ "Return", "Enter" },
        .{ "XF86AudioRaiseVolume", "Volume up" },
        .{ "XF86AudioLowerVolume", "Volume down" },
        .{ "XF86AudioMute", "Mute" },
        .{ "left", "←" },
        .{ "right", "→" },
        .{ "up", "↑" },
        .{ "down", "↓" },
    };
    for (names) |nm| if (std.ascii.eqlIgnoreCase(key, nm[0])) return nm[1];
    return key;
}

/// Everything that decides what the window shows.
pub const View = struct {
    w: f32 = default_w,
    h: f32 = default_h,
    page: Page = .look,
    scroll: f32 = 0,
    s: settings.Settings = .{},
    /// Index into theme.all.
    theme_index: u8 = 0,
    fonts: *const ui.Fonts,
    shortcuts: []const Shortcut = &.{},
    /// The clock row's text (Panel page).
    clock_text: []const u8 = "",
    /// Installed icon themes with app icons, and the one used when none is chosen.
    icon_themes: []const icon_theme.Info = &.{},
    icon_default: []const u8 = "",
    /// Hyprland's monitors (Display page), disabled ones left out.
    monitors: []const display.Monitor = &.{},
    /// Seconds before a display change goes back; 0 when nothing waits to be kept.
    confirm_left: u8 = 0,

    items: [320]Item = undefined,
    count: usize = 0,
    /// The page's content height, padding included (for scrolling).
    content_h: f32 = 0,
    radius_buf: [16]u8 = undefined,
    confirm_buf: [32]u8 = undefined,
    now_buf: [max_monitors][64]u8 = undefined,

    fn add(v: *View, box: Box, kind: Kind) void {
        if (v.count == v.items.len) return;
        v.items[v.count] = .{ .box = box, .kind = kind };
        v.count += 1;
    }

    fn textWidth(v: *const View, f: *const font.Font, text: []const u8, px: f32) f32 {
        _ = v;
        return font.textWidth(f, text, px / f.units_per_em);
    }

    pub fn maxScroll(v: *const View) f32 {
        return @max(v.content_h - v.h, 0);
    }

    /// Lays the window out.
    pub fn build(v: *View) void {
        v.count = 0;
        for (0..page_names.len) |i| {
            const y = nav_pad_y + @as(f32, @floatFromInt(i)) * nav_item_h;
            v.add(.{ .x = nav_pad_x, .y = y, .w = nav_w - 1 - 2 * nav_pad_x, .h = nav_item_h }, .{ .nav = @enumFromInt(i) });
        }
        const x0 = nav_w + pg_pad_x;
        const cw = @max(v.w - nav_w - 2 * pg_pad_x, 60);
        var y = pg_pad_y - v.scroll;
        const top = y;
        switch (v.page) {
            .look => {
                y = v.heading(x0, y, cw, "Theme");
                const col = (cw - 3 * grid_gap) / 4;
                for (theme.all, 0..) |_, i| {
                    const r: f32 = @floatFromInt(i / 4);
                    const c: f32 = @floatFromInt(i % 4);
                    v.add(.{ .x = x0 + c * (col + grid_gap), .y = y + r * (th_h + grid_gap), .w = col, .h = th_h }, .{ .theme = @intCast(i) });
                }
                const rows: f32 = @floatFromInt((theme.all.len + 3) / 4);
                y += rows * th_h + (rows - 1) * grid_gap + grid_after;
                y = v.heading(x0, y, cw, "Corners");
                y = v.segRow(x0, y, cw, "Corner shape", "G2 flows into the edge; G1 is a plain circle arc", &.{
                    .{ .label = "G2", .on = v.s.corners == .g2, .target = .{ .corners = .g2 } },
                    .{ .label = "G1", .on = v.s.corners == .g1, .target = .{ .corners = .g1 } },
                    .{ .label = "Square", .on = v.s.corners == .square, .target = .{ .corners = .square } },
                });
                const px_text = std.fmt.bufPrint(&v.radius_buf, "{d}px", .{v.s.radius}) catch "";
                y = v.sliderRow(x0, y, cw, "Window corner size", px_text, .radius);
                // h3 margin-top 14 collapses with the row's margin-bottom 6.
                y += 14 - row_gap;
                y = v.heading(x0, y, cw, "Glass");
                y = v.sliderRow(x0, y, cw, "Frost", "blur behind the panel, launcher and terminals", .frost);
                y = v.sliderRow(x0, y, cw, "Glass darkness", "", .glass);
                if (v.icon_themes.len > 0) {
                    y += 14 - row_gap;
                    y = v.heading(x0, y, cw, "Icons");
                    for (v.icon_themes, 0..) |_, i| {
                        if (i >= max_icon_themes) break;
                        v.add(.{ .x = x0, .y = y, .w = cw, .h = icon_row_h }, .{ .icon_theme = @intCast(i) });
                        y += icon_row_h + row_gap;
                    }
                }
            },
            .panel => {
                y = v.heading(x0, y, cw, "Panel");
                y = v.segRow(x0, y, cw, "Position", "", &.{
                    .{ .label = "Bottom", .on = v.s.panel == .bottom, .target = .{ .panel = .bottom } },
                    .{ .label = "Top", .on = v.s.panel == .top, .target = .{ .panel = .top } },
                });
                y = v.valueRow(x0, y, cw, "Clock", "shows seconds", v.clock_text, true);
            },
            .windows => {
                y = v.heading(x0, y, cw, "Windows");
                const h = rowHeight(true, sw_h);
                v.add(.{ .x = x0, .y = y, .w = cw, .h = h }, .{ .row = .{ .title = "Focus follows the mouse", .small = "pointing at a window focuses it; click raises it" } });
                v.add(.{ .x = x0 + cw - row_pad_x - sw_w, .y = y + (h - sw_h) / 2, .w = sw_w, .h = sw_h }, .{ .toggle = v.s.follow_mouse });
                y += h + row_gap;
                y = v.valueRow(x0, y, cw, "Desktops", "switch with Super+1-6 or scroll over the numbers", "6", false);
            },
            .display => y = v.buildDisplay(x0, y, cw),
            .keys => {
                y = v.heading(x0, y, cw, "Shortcuts");
                for (v.shortcuts, 0..) |_, i| {
                    if (i > std.math.maxInt(u8)) break;
                    v.add(.{ .x = x0, .y = y, .w = cw, .h = keys_line }, .{ .keys = @intCast(i) });
                    y += keys_line;
                }
                if (v.shortcuts.len == 0) {
                    v.add(.{ .x = x0, .y = y, .w = cw, .h = keys_line }, .{ .note = "Hyprland didn't list its key bindings." });
                    y += keys_line;
                }
                v.add(.{ .x = x0, .y = y, .w = cw, .h = keys_line }, .{ .note = "From the running Hyprland (config/hypr/hyprland.lua)." });
                y += keys_line + row_gap;
            },
        }
        // The last row's gap is the bottom padding's start.
        v.content_h = y - top - row_gap + 2 * pg_pad_y;
    }

    fn buildDisplay(v: *View, x0: f32, start: f32, cw: f32) f32 {
        var y = start;
        if (v.confirm_left > 0) {
            const left = std.fmt.bufPrint(&v.confirm_buf, "going back in {d} s", .{v.confirm_left}) catch "";
            y = v.segRow(x0, y, cw, "Keep this display setting?", left, &.{
                .{ .label = "Keep", .on = true, .target = .keep },
                .{ .label = "Go back", .on = false, .target = .revert },
            });
            y += 14 - row_gap;
        }
        if (v.monitors.len == 0) {
            y = v.heading(x0, y, cw, "Display");
            v.add(.{ .x = x0, .y = y, .w = cw, .h = keys_line }, .{ .note = "Hyprland didn't list its monitors." });
            return y + keys_line + row_gap;
        }
        for (v.monitors, 0..) |*m, mi| {
            if (mi >= max_monitors) break;
            if (mi > 0) y += 14 - row_gap;
            y = v.heading(x0, y, cw, m.name);
            const now = display.Mode{ .w = @intCast(std.math.clamp(m.width, 0, 99999)), .h = @intCast(std.math.clamp(m.height, 0, 99999)), .hz = @intFromFloat(@round(std.math.clamp(m.refreshRate, 0, 999) * 100)) };
            var size_buf: [24]u8 = undefined;
            var rate_buf: [16]u8 = undefined;
            var scale_buf: [8]u8 = undefined;
            const now_text = std.fmt.bufPrint(&v.now_buf[mi], "{s}, {s}, scale {s}", .{ now.size(&size_buf), now.rate(&rate_buf), settings.formatScale(m.scalePct(), &scale_buf) }) catch "";
            y = v.valueRow(x0, y, cw, "Now", m.description, now_text, false);
            const chosen = v.s.display(m.name);
            const scale_on = if (chosen) |d| d.scale else m.scalePct();
            var buttons: [scale_choices.len]Btn = undefined;
            for (scale_choices, &buttons) |c, *b| b.* = .{ .label = c.label, .on = c.pct == scale_on, .target = .{ .scale = .{ .mon = @intCast(mi), .pct = c.pct } } };
            y = v.segRow(x0, y, cw, "Scale", "bigger text and windows", &buttons);
            // The modes: "Automatic" (preferred), then each listed one, biggest first.
            y += 14 - row_gap;
            y = v.heading(x0, y, cw, "Resolution");
            const n = @min(m.availableModes.len, max_modes) + 1;
            const col = (cw - (mode_cols - 1) * grid_gap) / mode_cols;
            for (0..n) |k| {
                const r: f32 = @floatFromInt(k / mode_cols);
                const c: f32 = @floatFromInt(k % mode_cols);
                const index: u8 = if (k == 0) auto_mode else @intCast(k - 1);
                v.add(.{ .x = x0 + c * (col + grid_gap), .y = y + r * (mode_h + grid_gap), .w = col, .h = mode_h }, .{ .mode = .{ .mon = @intCast(mi), .index = index } });
            }
            const rows: f32 = @floatFromInt((n + mode_cols - 1) / mode_cols);
            y += rows * mode_h + (rows - 1) * grid_gap + row_gap;
        }
        return y;
    }

    /// Whether a mode cell is the monitor's choice. Automatic is on when nothing (or
    /// "preferred") is chosen.
    pub fn modeOn(v: *const View, cell: ModeCell) bool {
        if (cell.mon >= v.monitors.len) return false;
        const m = &v.monitors[cell.mon];
        const d = v.s.display(m.name) orelse return cell.index == auto_mode;
        if (cell.index == auto_mode) return d.isPreferred();
        return display.chosenIndex(m, &v.s) == cell.index;
    }

    fn heading(v: *View, x: f32, y: f32, w: f32, text: []const u8) f32 {
        v.add(.{ .x = x, .y = y, .w = w, .h = h3_h }, .{ .heading = text });
        return y + h3_h + h3_gap;
    }

    fn rowHeight(small: bool, control_h: f32) f32 {
        const left = if (small) row_line + small_h else row_line;
        return @max(left, control_h) + 2 * row_pad_y;
    }

    const Btn = struct { label: []const u8, on: bool, target: Target };

    fn segRow(v: *View, x: f32, y: f32, w: f32, title: []const u8, small: []const u8, buttons: []const Btn) f32 {
        const h = rowHeight(small.len > 0, seg_h);
        v.add(.{ .x = x, .y = y, .w = w, .h = h }, .{ .row = .{ .title = title, .small = small } });
        var total: f32 = 2 * seg_pad + @as(f32, @floatFromInt(buttons.len - 1)) * seg_pad;
        for (buttons) |b| total += v.textWidth(&v.fonts.ui, b.label, btn_px) + 20;
        const sx = x + w - row_pad_x - total;
        const sy = y + (h - seg_h) / 2;
        v.add(.{ .x = sx, .y = sy, .w = total, .h = seg_h }, .seg);
        var bx = sx + seg_pad;
        for (buttons) |b| {
            const bw = v.textWidth(&v.fonts.ui, b.label, btn_px) + 20;
            v.add(.{ .x = bx, .y = sy + seg_pad, .w = bw, .h = btn_h }, .{ .button = .{ .label = b.label, .on = b.on, .target = b.target } });
            bx += bw + seg_pad;
        }
        return y + h + row_gap;
    }

    fn sliderRow(v: *View, x: f32, y: f32, w: f32, title: []const u8, small: []const u8, which: Slider) f32 {
        const h = rowHeight(small.len > 0, slider_h + 2 * slider_margin);
        v.add(.{ .x = x, .y = y, .w = w, .h = h }, .{ .row = .{ .title = title, .small = small } });
        v.add(.{ .x = x + w - row_pad_x - slider_margin - slider_w, .y = y + (h - slider_h) / 2, .w = slider_w, .h = slider_h }, .{ .slider = which });
        return y + h + row_gap;
    }

    fn valueRow(v: *View, x: f32, y: f32, w: f32, title: []const u8, small: []const u8, text: []const u8, mono: bool) f32 {
        const h = rowHeight(small.len > 0, row_line);
        v.add(.{ .x = x, .y = y, .w = w, .h = h }, .{ .row = .{ .title = title, .small = small } });
        v.add(.{ .x = x + row_pad_x, .y = y, .w = w - 2 * row_pad_x, .h = h }, .{ .value = .{ .text = text, .mono = mono } });
        return y + h + row_gap;
    }

    /// What is under (x, y), logical pixels.
    pub fn hit(v: *const View, x: f32, y: f32) ?Target {
        for (v.items[0..v.count]) |it| {
            const b = it.box;
            // Page items scrolled under the top edge are not clickable there.
            if (x < b.x or x >= b.x + b.w or y < b.y or y >= b.y + b.h) continue;
            switch (it.kind) {
                .nav => |pg| return .{ .page = pg },
                .theme => |i| return .{ .theme = i },
                .button => |bt| return bt.target,
                .slider => |sl| return .{ .slider = sl },
                .toggle => return .follow_mouse,
                .icon_theme => |i| return .{ .icon_theme = i },
                .mode => |cell| return .{ .mode = cell },
                else => {},
            }
        }
        return null;
    }

    /// The icon theme in use: the one chosen, else the default.
    pub fn iconThemeId(v: *const View) []const u8 {
        const chosen = v.s.iconTheme();
        return if (chosen.len > 0) chosen else v.icon_default;
    }

    pub fn sliderBox(v: *const View, which: Slider) ?Box {
        for (v.items[0..v.count]) |it| switch (it.kind) {
            .slider => |sl| if (sl == which) return it.box,
            else => {},
        };
        return null;
    }
};

/// The value a slider takes with the pointer at `x`: as Chrome's range input, the thumb's
/// centre runs from 8 px inside the left end to 8 px inside the right one.
pub fn sliderValue(box: Box, r: settings.Range, x: f32) u8 {
    const travel = box.w - thumb;
    const f = std.math.clamp((x - box.x - thumb / 2) / travel, 0, 1);
    const span: f32 = @floatFromInt(r.max - r.min);
    return r.clamp(@as(i64, r.min) + @as(i64, @intFromFloat(@round(f * span))));
}

/// Where the thumb's centre is for `value`.
pub fn thumbX(box: Box, r: settings.Range, value: u8) f32 {
    const span: f32 = @floatFromInt(r.max - r.min);
    const f = @as(f32, @floatFromInt(value - r.min)) / span;
    return box.x + thumb / 2 + f * (box.w - thumb);
}

// ---- drawing ----

fn rgb(c: [3]u8) Color {
    return theme.Theme.c(c, 1);
}

fn scaled(b: Box, sc: f32) Box {
    return .{ .x = b.x * sc, .y = b.y * sc, .w = b.w * sc, .h = b.h * sc };
}

/// The baseline that centres `px`-sized Inter text in a line box from `top`, `line` high
/// (CSS: half-leading above, then the ascender).
fn baseline(top: f32, line: f32, px: f32) f32 {
    return top + line / 2 + px * 0.364;
}

/// Each theme's wallpaper at preview size, drawn once per size.
const Previews = struct {
    w: usize = 0,
    h: usize = 0,
    pixels: [theme.all.len][]u32 = @splat(&.{}),

    fn ensure(pv: *Previews, w: usize, h: usize) void {
        if (w == pv.w and h == pv.h) return;
        pv.free();
        if (w == 0 or h == 0) return;
        const gpa = std.heap.page_allocator;
        for (theme.all, 0..) |t, i| {
            const px = gpa.alloc(u32, w * h) catch return;
            var canvas: draw.Canvas = .{ .pixels = px, .width = w, .height = h, .mask = &.{}, .acc = &.{} };
            @memset(px, 0xff000000 | (@as(u32, t.base[0]) << 16) | (@as(u32, t.base[1]) << 8) | t.base[2]);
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
            pv.pixels[i] = px;
        }
        pv.w = w;
        pv.h = h;
    }

    fn free(pv: *Previews) void {
        for (&pv.pixels) |*px| {
            if (px.len > 0) std.heap.page_allocator.free(px.*);
            px.* = &.{};
        }
        pv.w = 0;
        pv.h = 0;
    }
};

/// Each listed icon theme's lookups and icons, made when its row is first drawn.
pub const IconPreviews = struct {
    gpa: std.mem.Allocator = std.heap.c_allocator,
    bases: icon_theme.Bases = .{ .dirs = &.{} },
    /// The icons each row shows (the pinned apps' icons).
    names: []const []const u8 = &.{},
    sets: [max_icon_themes]?appicon.Set = @splat(null),

    fn set(ip: *IconPreviews, i: usize, id: []const u8) ?*appicon.Set {
        if (i >= max_icon_themes) return null;
        if (ip.sets[i] == null) ip.sets[i] = .init(ip.gpa, ip.bases, id);
        return &ip.sets[i].?;
    }

    pub fn free(ip: *IconPreviews) void {
        for (&ip.sets) |*s| if (s.*) |*set_| {
            set_.deinit();
            s.* = null;
        };
    }
};

/// Draws `src` (w x h, opaque) into `box` on the canvas, cut to a rounded box.
fn blit(canvas: *draw.Canvas, src: []const u32, w: usize, h: usize, box: Box, radius: f32) void {
    const area = canvas.clip(box);
    const ox: f32 = @floor(box.x);
    const oy: f32 = @floor(box.y);
    for (area.y0..area.y1) |y| for (area.x0..area.x1) |x| {
        const sx: usize = @intFromFloat(@as(f32, @floatFromInt(x)) - ox);
        const sy: usize = @intFromFloat(@as(f32, @floatFromInt(y)) - oy);
        if (sx >= w or sy >= h) continue;
        const cover = draw.coverage(box, radius, x, y);
        if (cover <= 0) continue;
        const v = src[sy * w + sx];
        canvas.blend(x, y, .{
            .r = @as(f32, @floatFromInt((v >> 16) & 0xff)) / 255,
            .g = @as(f32, @floatFromInt((v >> 8) & 0xff)) / 255,
            .b = @as(f32, @floatFromInt(v & 0xff)) / 255,
        }, cover);
    };
}

pub fn paint(v: *const View, canvas: *draw.Canvas, sc: f32, previews: *Previews, icons: ?*IconPreviews) void {
    const t = theme.all[v.theme_index];
    const f = v.fonts;
    // .set: background bg1; .nav: the glass at .55 over it, a line on its right.
    @memset(canvas.pixels, 0xff000000 | (@as(u32, t.bg1[0]) << 16) | (@as(u32, t.bg1[1]) << 8) | t.bg1[2]);
    const nav_box: Box = .{ .x = 0, .y = 0, .w = (nav_w - 1) * sc, .h = v.h * sc };
    canvas.box(nav_box, 0, theme.Theme.c(t.glass, 0.55), null, 0);
    canvas.box(.{ .x = (nav_w - 1) * sc, .y = 0, .w = sc, .h = v.h * sc }, 0, rgb(t.line), null, 0);

    for (v.items[0..v.count]) |it| {
        const b = scaled(it.box, sc);
        switch (it.kind) {
            .nav => |pg| {
                const on = pg == v.page;
                if (on) canvas.box(b, 8 * sc, rgb(t.sel), null, 0);
                _ = canvas.text(&f.ui, page_names[@intFromEnum(pg)], b.x + 9 * sc, baseline(b.y, b.h, nav_px * sc), nav_px * sc, rgb(if (on) t.ink else t.ink2));
            },
            .heading => |text| _ = canvas.text(&f.bold, text, b.x, baseline(b.y, b.h, h3_px * sc), h3_px * sc, rgb(t.ink)),
            .theme => |i| {
                const on = i == v.theme_index;
                canvas.box(b, 12 * sc, rgb(t.bg2), if (on) rgb(t.accent) else null, 1.5 * sc);
                const inner: Box = .{ .x = b.x + 7.5 * sc, .y = b.y + 7.5 * sc, .w = b.w - 15 * sc, .h = 46 * sc };
                const pw: usize = @intFromFloat(@ceil(inner.w) + 1);
                const ph: usize = @intFromFloat(@ceil(inner.h) + 1);
                previews.ensure(pw, ph);
                if (previews.w == pw and previews.pixels[i].len > 0) blit(canvas, previews.pixels[i], pw, ph, inner, 8 * sc);
                const name = theme.all[i].name;
                const px = th_px * sc;
                const tw = font.textWidth(&f.ui, name, px / f.ui.units_per_em);
                _ = canvas.text(&f.ui, name, b.x + (b.w - tw) / 2, baseline(inner.y + inner.h + 5 * sc, 16.5 * sc, px), px, rgb(if (on) t.ink else t.ink2));
            },
            .row => |r| {
                canvas.box(b, 11 * sc, rgb(t.bg2), null, 0);
                const px = row_px * sc;
                const left = row_line + if (r.small.len > 0) small_h else 0;
                const top = b.y + (b.h - left * sc) / 2;
                const right_room = b.w - 2 * row_pad_x * sc - 160 * sc;
                _ = ui.label(canvas, &f.ui, r.title, b.x + row_pad_x * sc, baseline(top, row_line * sc, px), px, @max(right_room, 40 * sc), rgb(t.ink));
                if (r.small.len > 0) {
                    const spx = small_px * sc;
                    _ = ui.label(canvas, &f.ui, r.small, b.x + row_pad_x * sc, baseline(top + (row_line + 2) * sc, (small_h - 2) * sc, spx), spx, @max(right_room, 40 * sc), rgb(t.ink2));
                }
            },
            .seg => canvas.box(b, 9 * sc, rgb(t.bg1), null, 0),
            .button => |bt| {
                if (bt.on) canvas.box(b, 7 * sc, rgb(t.accent), null, 0);
                const px = btn_px * sc;
                const tw = font.textWidth(&f.ui, bt.label, px / f.ui.units_per_em);
                _ = canvas.text(&f.ui, bt.label, b.x + (b.w - tw) / 2, baseline(b.y, b.h, px), px, rgb(if (bt.on) t.base else t.ink2));
            },
            .slider => |sl| {
                const r = sl.range();
                const value = sl.get(v.s);
                const cx = thumbX(it.box, r, value) * sc;
                const track: Box = .{ .x = b.x, .y = b.y + (b.h - track_h * sc) / 2, .w = b.w, .h = track_h * sc };
                // Chrome's range with accent-color: the unfilled track dark grey with a grey
                // edge; the filled part and the thumb in the accent.
                canvas.box(track, 4 * sc, Color.rgba(0x3b, 0x3b, 0x3b, 1), Color.rgba(0x85, 0x85, 0x85, 1), sc);
                const filled: Box = .{ .x = track.x, .y = track.y, .w = @max(cx - track.x, track.h), .h = track.h };
                canvas.box(filled, 4 * sc, rgb(t.accent), null, 0);
                canvas.circle(.{ .x = cx - thumb / 2 * sc, .y = b.y + (b.h - thumb * sc) / 2, .w = thumb * sc, .h = thumb * sc }, rgb(t.accent));
            },
            .toggle => |on| {
                canvas.box(b, 11 * sc, rgb(if (on) t.accent else t.line), null, 0);
                const kx: f32 = if (on) 19 else 3;
                canvas.circle(.{ .x = b.x + kx * sc, .y = b.y + 3 * sc, .w = 16 * sc, .h = 16 * sc }, rgb(if (on) t.base else t.ink));
            },
            // The clock (the only mono value) is drawn by paintClock, over this frame.
            .value => |val| if (!val.mono) valueText(canvas, f, t, val.text, false, b, sc),
            .keys => |i| paintKeys(canvas, f, t, &v.shortcuts[i], b, sc),
            .note => |text| _ = canvas.text(&f.mono, text, b.x, baseline(b.y, b.h, keys_px * sc), keys_px * sc, theme.Theme.c(t.ink2, 0.7)),
            .icon_theme => |i| paintIconTheme(v, canvas, sc, b, i, icons),
            .mode => |cell| paintMode(v, canvas, sc, b, cell),
        }
    }
}

/// One icon theme row: its name (and "default" for the default), a border when it is in use,
/// and the preview icons from it on the right.
fn paintIconTheme(v: *const View, canvas: *draw.Canvas, sc: f32, b: Box, i: u8, icons: ?*IconPreviews) void {
    const t = theme.all[v.theme_index];
    const f = v.fonts;
    const info = v.icon_themes[i];
    const on = std.mem.eql(u8, info.id, v.iconThemeId());
    canvas.box(b, 11 * sc, rgb(t.bg2), if (on) rgb(t.accent) else null, 1.5 * sc);
    const px = row_px * sc;
    const room = b.w - 2 * row_pad_x * sc - @as(f32, max_preview_icons) * (icon_preview + icon_preview_gap) * sc;
    const base = baseline(b.y, b.h, px);
    var x = ui.label(canvas, &f.ui, info.name, b.x + row_pad_x * sc, base, px, @max(room - 60 * sc, 40 * sc), rgb(if (on) t.ink else t.ink2));
    if (std.mem.eql(u8, info.id, v.icon_default)) {
        x += 8 * sc;
        _ = canvas.text(&f.ui, "default", x, base, small_px * sc, rgb(t.ink2));
    }
    const ip = icons orelse return;
    const set = ip.set(i, info.id) orelse return;
    const size = icon_preview * sc;
    const n = @min(ip.names.len, max_preview_icons);
    var ix = b.x + b.w - row_pad_x * sc - @as(f32, @floatFromInt(n)) * size - @as(f32, @floatFromInt(n -| 1)) * icon_preview_gap * sc;
    const iy = b.y + (b.h - size) / 2;
    for (ip.names[0..n]) |name| {
        if (set.get(name, @intFromFloat(@round(size)))) |icon| appicon.blit(canvas, icon, ix, iy);
        ix += size + icon_preview_gap * sc;
    }
}

/// One mode cell (the theme cells' look): "1920 × 1080" over "60 Hz", a border when chosen.
fn paintMode(v: *const View, canvas: *draw.Canvas, sc: f32, b: Box, cell: ModeCell) void {
    const t = theme.all[v.theme_index];
    const f = v.fonts;
    const on = v.modeOn(cell);
    canvas.box(b, 12 * sc, rgb(t.bg2), if (on) rgb(t.accent) else null, 1.5 * sc);
    var size_buf: [24]u8 = undefined;
    var rate_buf: [16]u8 = undefined;
    var top: []const u8 = "Automatic";
    var bottom: []const u8 = "the monitor's own";
    if (cell.index != auto_mode) {
        const m = &v.monitors[cell.mon];
        const mode = display.Mode.parse(m.availableModes[cell.index]) orelse return;
        top = mode.size(&size_buf);
        bottom = mode.rate(&rate_buf);
    }
    const px = row_px * sc;
    const spx = small_px * sc;
    const tw = font.textWidth(&f.ui, top, px / f.ui.units_per_em);
    _ = canvas.text(&f.ui, top, b.x + (b.w - tw) / 2, baseline(b.y + 8 * sc, 18 * sc, px), px, rgb(if (on) t.ink else t.ink2));
    const bw = font.textWidth(&f.ui, bottom, spx / f.ui.units_per_em);
    _ = canvas.text(&f.ui, bottom, b.x + (b.w - bw) / 2, baseline(b.y + 26 * sc, 16.5 * sc, spx), spx, rgb(t.ink2));
}

/// A row's right-aligned value: "6", or the clock (13px JetBrains Mono).
fn valueText(canvas: *draw.Canvas, f: *const ui.Fonts, t: *const theme.Theme, text: []const u8, mono: bool, b: Box, sc: f32) void {
    const face = if (mono) &f.mono else &f.ui;
    const px = (if (mono) 13 else row_px) * sc;
    const tw = font.textWidth(face, text, px / face.units_per_em);
    _ = canvas.text(face, text, b.x + b.w - tw, baseline(b.y, b.h, px), px, rgb(t.ink));
}

/// Draws the Panel page's clock over a frame drawn without it. Returns the box it may
/// cover (buffer pixels), or null when this page has no clock.
pub fn paintClock(v: *const View, canvas: *draw.Canvas, sc: f32) ?Box {
    for (v.items[0..v.count]) |it| switch (it.kind) {
        .value => |val| if (val.mono) {
            const b = scaled(it.box, sc);
            const t = theme.all[v.theme_index];
            valueText(canvas, v.fonts, t, v.clock_text, true, b, sc);
            // The time's own columns: the right end of the row, line height around it.
            const w = 80 * sc;
            return .{ .x = b.x + b.w - w, .y = b.y, .w = w, .h = b.h };
        },
        else => {},
    };
    return null;
}

/// One Shortcuts line (prototype .keys): <kbd>Super</kbd>+<kbd>T</kbd> next theme.
fn paintKeys(canvas: *draw.Canvas, f: *const ui.Fonts, t: *const theme.Theme, sc_line: *const Shortcut, b: Box, sc: f32) void {
    const px = keys_px * sc;
    const base_y = baseline(b.y, b.h, px);
    var x = b.x;
    var first = true;
    for (mod_names) |m| if (sc_line.mods & m.bit != 0) {
        if (!first) x = canvas.text(&f.mono, "+", x, base_y, px, rgb(t.ink2));
        x = kbd(canvas, f, t, m.name, x, b, sc);
        first = false;
    };
    var kb: [16]u8 = undefined;
    const key = sc_line.keyName(&kb);
    if (sc_line.mouse) {
        x = canvas.text(&f.mono, "+", x, base_y, px, rgb(t.ink2));
        x = canvas.text(&f.mono, key, x, base_y, px, rgb(t.ink2));
    } else {
        if (!first) x = canvas.text(&f.mono, "+", x, base_y, px, rgb(t.ink2));
        x = kbd(canvas, f, t, key, x, b, sc);
    }
    x += font.textWidth(&f.mono, " ", px / f.mono.units_per_em);
    _ = ui.label(canvas, &f.mono, sc_line.description(), x, base_y, px, @max(b.x + b.w - x, 10 * sc), rgb(t.ink2));
}

/// A <kbd>: bg3, 1px 6px padding, 5px corners. Returns the x after it.
fn kbd(canvas: *draw.Canvas, f: *const ui.Fonts, t: *const theme.Theme, text: []const u8, x: f32, line: Box, sc: f32) f32 {
    const px = keys_px * sc;
    const tw = font.textWidth(&f.mono, text, px / f.mono.units_per_em);
    const h = (keys_px * 1.32 + 2) * sc;
    const box: Box = .{ .x = x, .y = line.y + (line.h - h) / 2, .w = tw + 12 * sc, .h = h };
    canvas.box(box, 5 * sc, rgb(t.bg3), null, 0);
    _ = canvas.text(&f.mono, text, x + 6 * sc, baseline(line.y, line.h, px), px, rgb(t.ink));
    return box.x + box.w;
}

// ---- the window ----

const App = struct {
    conn: wire.Conn = undefined,
    registry: u32 = 0,
    compositor: u32 = 0,
    compositor_version: u32 = 0,
    shm: u32 = 0,
    wm_base: u32 = 0,
    seat: u32 = 0,
    cursor_shapes: u32 = 0,
    pointer: u32 = 0,
    cursor: u32 = 0,

    surface: u32 = 0,
    xdg_surface: u32 = 0,
    toplevel: u32 = 0,
    /// Logical size; 0 until the first configure says.
    size: [2]u32 = .{ 0, 0 },
    pending_size: [2]u32 = .{ 0, 0 },
    configured: bool = false,
    scale: u32 = 1,
    buffers: ?Shm = null,
    dirty: bool = true,
    /// Only the clock's text changed.
    clock_dirty: bool = false,
    /// The last full frame without the clock (see paintFrame).
    base: []u32 = &.{},
    closed: bool = false,
    mask: []f32 = &.{},
    acc: []f32 = &.{},

    view: View,
    previews: Previews = .{},
    icons: IconPreviews = .{},
    shortcuts: [64]Shortcut = undefined,
    clock_buf: [16]u8 = undefined,

    pointer_x: f32 = -1,
    pointer_y: f32 = -1,
    pointer_in: bool = false,
    dragging: ?Slider = null,
    /// Settings changed and not written yet (writes are spaced while a slider moves).
    unsaved: bool = false,
    saved_at: u64 = 0,
    /// Hyprland's monitors for the Display page; the arena is reset on each reload.
    monitors_arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator),
    /// A display change waiting to be kept: the displays before it, and when it goes back.
    confirm: ?Confirm = null,

    pub const HandleError = Error;

    pub const Confirm = struct {
        before: settings.Settings,
        /// Monotonic ns.
        until: u64,

        /// Whole seconds left, rounded up; 0 when the time is up.
        pub fn secondsLeft(cf: Confirm, now: u64) u8 {
            if (now >= cf.until) return 0;
            const left = (cf.until - now + std.time.ns_per_s - 1) / std.time.ns_per_s;
            return @intCast(@min(left, 255));
        }

        /// `current` with the displays from before the change.
        pub fn restore(cf: Confirm, current: settings.Settings) settings.Settings {
            var back = current;
            back.displays = cf.before.displays;
            back.display_count = cf.before.display_count;
            return back;
        }
    };

    pub fn handle(self: *App, m: wire.Message) Error!void {
        const c = &self.conn;
        switch (m.interface) {
            .xdg_wm_base => switch (try m.decode(p.xdg_wm_base)) {
                .ping => |e| try p.xdg_wm_base.pong(c, self.wm_base, e.serial),
            },
            .xdg_surface => switch (try m.decode(p.xdg_surface)) {
                .configure => |e| {
                    try p.xdg_surface.ack_configure(c, self.xdg_surface, e.serial);
                    const w = if (self.pending_size[0] > 0) self.pending_size[0] else if (self.size[0] > 0) self.size[0] else default_w;
                    const h = if (self.pending_size[1] > 0) self.pending_size[1] else if (self.size[1] > 0) self.size[1] else default_h;
                    self.size = .{ w, h };
                    self.configured = true;
                    self.dirty = true;
                },
            },
            .xdg_toplevel => switch (try m.decode(p.xdg_toplevel)) {
                .configure => |e| self.pending_size = .{ @intCast(@max(e.width, 0)), @intCast(@max(e.height, 0)) },
                .close => self.closed = true,
                else => {},
            },
            .wl_surface => switch (try m.decode(p.wl_surface)) {
                .preferred_buffer_scale => |e| if (e.factor >= 1 and e.factor <= 4 and e.factor != self.scale) {
                    self.scale = @intCast(e.factor);
                    self.dirty = true;
                },
                else => {},
            },
            .wl_buffer => switch (try m.decode(p.wl_buffer)) {
                .release => if (self.buffers) |*b| b.release(m.id),
            },
            .wl_seat => switch (try m.decode(p.wl_seat)) {
                .capabilities => |e| if (e.capabilities & p.wl_seat.Capability.pointer != 0 and self.pointer == 0) {
                    self.pointer = try p.wl_seat.get_pointer(c, self.seat);
                    if (self.cursor_shapes != 0) self.cursor = try p.wp_cursor_shape_manager_v1.get_pointer(c, self.cursor_shapes, self.pointer);
                },
                else => {},
            },
            .wl_pointer => try self.pointerEvent(try m.decode(p.wl_pointer)),
            else => {},
        }
    }

    fn pointerEvent(self: *App, e: p.wl_pointer.Event) Error!void {
        switch (e) {
            .enter => |v| {
                self.pointer_in = v.surface == self.surface;
                if (self.cursor != 0) try p.wp_cursor_shape_device_v1.set_shape(&self.conn, self.cursor, v.serial, p.wp_cursor_shape_device_v1.Shape.default);
                self.moved(@floatCast(v.surface_x.toFloat()), @floatCast(v.surface_y.toFloat()));
            },
            .leave => self.pointer_in = false,
            .motion => |v| self.moved(@floatCast(v.surface_x.toFloat()), @floatCast(v.surface_y.toFloat())),
            .button => |v| if (v.button == 0x110) {
                if (v.state == p.wl_pointer.ButtonState.pressed) {
                    self.press();
                } else if (self.dragging != null) {
                    self.dragging = null;
                    self.save();
                }
            },
            .axis => |v| if (v.axis == p.wl_pointer.Axis.vertical_scroll and self.dragging == null) {
                const max = self.view.maxScroll();
                const next = std.math.clamp(self.view.scroll + @as(f32, @floatCast(v.value.toFloat())) * 2, 0, max);
                if (next != self.view.scroll) {
                    self.view.scroll = next;
                    self.dirty = true;
                }
            },
            else => {},
        }
    }

    fn moved(self: *App, x: f32, y: f32) void {
        self.pointer_x = x;
        self.pointer_y = y;
        if (self.dragging) |sl| self.slideTo(sl, x);
    }

    fn press(self: *App) void {
        if (!self.pointer_in) return;
        self.view.build();
        const target = self.view.hit(self.pointer_x, self.pointer_y) orelse return;
        var s = self.view.s;
        switch (target) {
            .page => |pg| {
                if (pg == self.view.page) return;
                self.view.page = pg;
                self.view.scroll = 0;
                if (pg == .keys) self.loadShortcuts();
                if (pg == .display) self.loadMonitors();
                if (pg == .panel) self.tickClock();
                self.dirty = true;
                return;
            },
            .theme => |i| {
                if (i == self.view.theme_index) return;
                self.view.theme_index = i;
                config.writeTheme(theme.all[i]) catch |err| say("ryos settings: can't save the theme: {s}\n", .{@errorName(err)});
                self.dirty = true;
                return;
            },
            .corners => |cn| s.corners = cn,
            .panel => |pn| s.panel = pn,
            .follow_mouse => s.follow_mouse = !s.follow_mouse,
            .icon_theme => |i| {
                if (i >= self.view.icon_themes.len) return;
                s.setIconTheme(self.view.icon_themes[i].id);
            },
            .slider => |sl| {
                self.dragging = sl;
                self.slideTo(sl, self.pointer_x);
                return;
            },
            .mode => |cell| {
                if (cell.mon >= self.view.monitors.len) return;
                const m = &self.view.monitors[cell.mon];
                if (cell.index != auto_mode and cell.index >= m.availableModes.len) return;
                self.changeDisplay(display.withMode(s, m, if (cell.index == auto_mode) null else cell.index));
                return;
            },
            .scale => |sv| {
                if (sv.mon >= self.view.monitors.len) return;
                self.changeDisplay(display.withScale(s, &self.view.monitors[sv.mon], sv.pct));
                return;
            },
            .keep => {
                self.confirm = null;
                self.view.confirm_left = 0;
                self.dirty = true;
                return;
            },
            .revert => {
                self.revertDisplay();
                return;
            },
        }
        self.change(s);
        self.save();
    }

    /// Applies a display change at once (`ryos shell` sends it to Hyprland), to be kept
    /// within confirm_s seconds. A second change while one waits keeps the first "before".
    fn changeDisplay(self: *App, s: settings.Settings) void {
        if (s.eql(self.view.s)) return;
        const now = sys.monoNs();
        if (self.confirm) |*cf| {
            cf.until = now + confirm_s * std.time.ns_per_s;
        } else {
            self.confirm = .{ .before = self.view.s, .until = now + confirm_s * std.time.ns_per_s };
        }
        self.change(s);
        self.save();
        self.tickConfirm(now);
    }

    /// Puts the displays back as they were before the change (other settings stay).
    fn revertDisplay(self: *App) void {
        const cf = self.confirm orelse return;
        self.confirm = null;
        self.view.confirm_left = 0;
        self.change(cf.restore(self.view.s));
        self.save();
        self.dirty = true;
        self.refreshMonitors();
    }

    /// Counts down; goes back when the time is up. Reads the monitors again each second, so
    /// "Now" shows what Hyprland made of the change.
    fn tickConfirm(self: *App, now: u64) void {
        const cf = self.confirm orelse return;
        const left = cf.secondsLeft(now);
        if (left == 0) {
            self.revertDisplay();
            return;
        }
        if (left != self.view.confirm_left) {
            self.view.confirm_left = left;
            self.refreshMonitors();
            self.dirty = true;
        }
    }

    fn refreshMonitors(self: *App) void {
        if (self.view.page == .display) self.loadMonitors();
    }

    fn loadMonitors(self: *App) void {
        _ = self.monitors_arena.reset(.retain_capacity);
        const a = self.monitors_arena.allocator();
        const all = display.list(a) orelse {
            self.view.monitors = &.{};
            return;
        };
        var n: usize = 0;
        for (all) |m| if (!m.disabled) {
            all[n] = m;
            n += 1;
        };
        self.view.monitors = all[0..n];
        self.dirty = true;
    }

    fn slideTo(self: *App, sl: Slider, x: f32) void {
        const box = self.view.sliderBox(sl) orelse return;
        var s = self.view.s;
        sl.set(&s, sliderValue(box, sl.range(), x));
        self.change(s);
    }

    fn change(self: *App, s: settings.Settings) void {
        if (s.eql(self.view.s)) return;
        self.view.s = s;
        draw.corner_exponent = s.cornerExponent();
        self.unsaved = true;
        self.dirty = true;
    }

    /// Writes the settings if they changed. While a slider is dragged, at most every 40 ms.
    fn save(self: *App) void {
        if (!self.unsaved) return;
        settings.write(self.view.s) catch |err| {
            say("ryos settings: can't save: {s}\n", .{@errorName(err)});
            return;
        };
        self.unsaved = false;
        self.saved_at = sys.monoNs();
    }

    fn tickClock(self: *App) void {
        var buf: [16]u8 = undefined;
        const text = clock.now().time(&buf);
        if (std.mem.eql(u8, text, self.view.clock_text)) return;
        @memcpy(self.clock_buf[0..text.len], text);
        self.view.clock_text = self.clock_buf[0..text.len];
        if (self.view.page == .panel) self.clock_dirty = true;
    }

    fn loadShortcuts(self: *App) void {
        var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
        defer arena.deinit();
        const a = arena.allocator();
        const buf = a.alloc(u8, 256 * 1024) catch return;
        const text = hypr.request("j/binds", buf) orelse return;
        if (text.len == buf.len) return;
        const binds = std.json.parseFromSliceLeaky([]Bind, a, text, .{ .ignore_unknown_fields = true, .allocate = .alloc_always }) catch return;
        const n = shortcutLines(binds, &self.shortcuts);
        self.view.shortcuts = self.shortcuts[0..n];
    }

    /// The files changed: someone else (Super+T, `ryos theme`, another Settings window) wrote.
    fn reread(self: *App, what: u32) void {
        if (what & 1 != 0) {
            const t = config.readTheme();
            for (theme.all, 0..) |x, i| if (x == t and i != self.view.theme_index) {
                self.view.theme_index = @intCast(i);
                self.dirty = true;
            };
        }
        if (what & 2 != 0 and self.dragging == null and !self.unsaved) {
            const s = settings.read();
            if (!s.eql(self.view.s)) {
                self.view.s = s;
                draw.corner_exponent = s.cornerExponent();
                self.dirty = true;
            }
        }
    }

    fn paintFrame(self: *App) Error!void {
        if (!self.configured or self.size[0] == 0) return;
        const c = &self.conn;
        const w: usize = self.size[0] * self.scale;
        const h: usize = self.size[1] * self.scale;
        if (self.buffers == null or self.buffers.?.width != w or self.buffers.?.height != h) {
            if (self.buffers) |*old| old.deinit(c);
            self.buffers = null;
            self.buffers = try Shm.create(c, self.shm, "ryos-settings", w, h, 2);
            const gpa = std.heap.page_allocator;
            if (self.mask.len > 0) gpa.free(self.mask);
            if (self.acc.len > 0) gpa.free(self.acc);
            self.mask = &.{};
            self.acc = &.{};
            self.mask = try gpa.alloc(f32, w * h);
            self.acc = try gpa.alloc(f32, (w + 2) * h);
        }
        const shm = &self.buffers.?;
        const i: usize = if (!shm.busy[0]) 0 else if (!shm.busy[1]) 1 else return;
        self.view.w = @floatFromInt(self.size[0]);
        self.view.h = @floatFromInt(self.size[1]);
        self.view.build();
        // A resize can leave the scroll past the end.
        const max = self.view.maxScroll();
        if (self.view.scroll > max) {
            self.view.scroll = max;
            self.view.build();
        }
        const sc: f32 = @floatFromInt(self.scale);
        // Everything but the clock goes into `base`, drawn again only when something else
        // changed; a clock tick copies it and draws the time (1% CPU -> about 0.1%).
        const full = self.dirty or self.base.len != w * h;
        if (full) {
            const gpa = std.heap.page_allocator;
            if (self.base.len != w * h) {
                if (self.base.len > 0) gpa.free(self.base);
                self.base = &.{};
                self.base = try gpa.alloc(u32, w * h);
            }
            var base: draw.Canvas = .{ .pixels = self.base, .width = w, .height = h, .mask = self.mask, .acc = self.acc };
            paint(&self.view, &base, sc, &self.previews, &self.icons);
        }
        const pixels = shm.pixels(i);
        @memcpy(pixels, self.base);
        var canvas: draw.Canvas = .{ .pixels = pixels, .width = w, .height = h, .mask = self.mask, .acc = self.acc };
        const clock_box = paintClock(&self.view, &canvas, sc);
        if (self.compositor_version >= 3) try p.wl_surface.set_buffer_scale(c, self.surface, @intCast(self.scale));
        try p.wl_surface.attach(c, self.surface, shm.ids[i], 0, 0);
        if (!full and clock_box != null) {
            // The frame on screen has the same base: only the time changed.
            const b = clock_box.?;
            const x0: i32 = @intFromFloat(@max(@floor(b.x), 0));
            const y0: i32 = @intFromFloat(@max(@floor(b.y), 0));
            try p.wl_surface.damage_buffer(c, self.surface, x0, y0, @intFromFloat(@ceil(b.w) + 2), @intFromFloat(@ceil(b.h) + 2));
        } else {
            try p.wl_surface.damage_buffer(c, self.surface, 0, 0, @intCast(w), @intCast(h));
        }
        try p.wl_surface.commit(c, self.surface);
        shm.busy[i] = true;
        self.dirty = false;
        self.clock_dirty = false;
    }
};

const Collect = struct {
    app: *App,
    pub const HandleError = Error;
    pub fn handle(self: *Collect, m: wire.Message) Error!void {
        const a = self.app;
        const c = &a.conn;
        if (m.interface != .wl_registry) return a.handle(m);
        switch (try m.decode(p.wl_registry)) {
            .global => |g| {
                const name = g.interface;
                if (std.mem.eql(u8, name, "wl_compositor")) {
                    a.compositor_version = @min(g.version, 6);
                    a.compositor = try p.wl_registry.bind(c, a.registry, p.wl_compositor, a.compositor_version, g.name);
                }
                if (std.mem.eql(u8, name, "wl_shm")) a.shm = try p.wl_registry.bind(c, a.registry, p.wl_shm, 1, g.name);
                if (std.mem.eql(u8, name, "xdg_wm_base")) a.wm_base = try p.wl_registry.bind(c, a.registry, p.xdg_wm_base, @min(g.version, 6), g.name);
                if (std.mem.eql(u8, name, "wl_seat") and a.seat == 0) a.seat = try p.wl_registry.bind(c, a.registry, p.wl_seat, @min(g.version, 7), g.name);
                if (std.mem.eql(u8, name, "wp_cursor_shape_manager_v1")) a.cursor_shapes = try p.wl_registry.bind(c, a.registry, p.wp_cursor_shape_manager_v1, 1, g.name);
            },
            .global_remove => {},
        }
    }
};

/// If a Settings window is already open, focuses it. True when it did.
fn focusOpen() bool {
    var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    defer arena.deinit();
    const list = hypr.clients(arena.allocator()) orelse return false;
    for (list) |cl| if (std.mem.eql(u8, cl.class, app_id) and hypr.validAddress(cl.address)) {
        hypr.focusWindow(cl.address);
        return true;
    };
    return false;
}

/// The pinned apps' icons (what the icon theme rows show), topped up with common ones.
fn previewNames(arena: std.mem.Allocator) []const []const u8 {
    var apps: apps_mod.Apps = .init();
    apps.load();
    var names: std.ArrayList([]const u8) = .empty;
    for (apps.pinned.items) |e| {
        if (names.items.len == max_preview_icons) break;
        const name = arena.dupe(u8, apps.iconFor(e, "")) catch break;
        names.append(arena, name) catch break;
    }
    apps.deinit();
    for ([_][]const u8{ "utilities-terminal", "web-browser", "system-file-manager", "preferences-system", "accessories-text-editor" }) |name| {
        if (names.items.len == max_preview_icons) break;
        names.append(arena, name) catch break;
    }
    return names.items;
}

/// `new_window`: open another window even when one is already open (`ryos settings --new`).
pub fn run(new_window: bool) Error!void {
    if (!new_window and focusOpen()) return;
    const fonts = try ui.Fonts.init();
    var self: App = .{ .view = .{ .fonts = &fonts } };
    const s = settings.read();
    self.view.s = s;
    draw.corner_exponent = s.cornerExponent();
    const t = config.readTheme();
    for (theme.all, 0..) |x, i| if (x == t) {
        self.view.theme_index = @intCast(i);
    };
    self.tickClock();

    // The icon themes: listed once; their previews are drawn when first shown.
    var icon_arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    defer icon_arena.deinit();
    const ia = icon_arena.allocator();
    if (icon_theme.Bases.fromProcess(ia)) |bases| {
        self.icons.bases = bases;
        self.view.icon_themes = icon_theme.listThemes(ia, bases) catch &.{};
        self.view.icon_default = icon_theme.defaultTheme(bases);
        self.icons.names = previewNames(ia);
    } else |_| {}
    defer self.icons.free();

    const c = &self.conn;
    try c.connect();
    defer c.deinit();
    self.registry = try p.wl_display.get_registry(c, 1);
    var collect: Collect = .{ .app = &self };
    try c.roundtrip(&collect);
    if (self.compositor == 0 or self.shm == 0 or self.wm_base == 0) return error.Missing;

    self.surface = try p.wl_compositor.create_surface(c, self.compositor);
    self.xdg_surface = try p.xdg_wm_base.get_xdg_surface(c, self.wm_base, self.surface);
    self.toplevel = try p.xdg_surface.get_toplevel(c, self.xdg_surface);
    try p.xdg_toplevel.set_title(c, self.toplevel, "Settings");
    try p.xdg_toplevel.set_app_id(c, self.toplevel, app_id);
    try p.xdg_toplevel.set_min_size(c, self.toplevel, 520, 400);
    try p.wl_surface.commit(c, self.surface);

    var watch = config.Watch.open();
    defer if (watch) |*w| w.close();

    while (!self.closed) {
        while (try c.next()) |m| try self.handle(m);
        if (self.closed) break;
        const now = sys.monoNs();
        if (self.unsaved and (self.dragging == null or now -| self.saved_at >= 40 * std.time.ns_per_ms)) self.save();
        if (self.view.page == .panel) self.tickClock();
        self.tickConfirm(now);
        if (self.dirty or self.clock_dirty) try self.paintFrame();
        try c.flushBlocking();

        var fds = [_]linux.pollfd{
            .{ .fd = c.fd, .events = linux.POLL.IN, .revents = 0 },
            .{ .fd = if (watch) |w| w.fd else -1, .events = linux.POLL.IN, .revents = 0 },
        };
        var wait: u64 = 60 * std.time.ns_per_s;
        if (self.view.page == .panel) {
            const wall = sys.wallNs();
            wait = std.time.ns_per_s - wall % std.time.ns_per_s + std.time.ns_per_ms;
        }
        if (self.unsaved) wait = @min(wait, 40 * std.time.ns_per_ms);
        if (self.confirm) |cf| {
            // Wake when the shown number of seconds changes.
            const to_end = cf.until -| sys.monoNs();
            wait = @min(wait, to_end % std.time.ns_per_s + std.time.ns_per_ms);
        }
        try sys.poll(&fds, wait);
        if (fds[1].revents & linux.POLL.IN != 0) if (watch) |*w| self.reread(w.changes(&.{ "theme", settings.file_name }));
        if (fds[0].revents & (linux.POLL.HUP | linux.POLL.ERR) != 0 and fds[0].revents & linux.POLL.IN == 0) return error.Closed;
        if (fds[0].revents & linux.POLL.IN != 0) while (try c.fill()) {};
    }
    self.dragging = null;
    // Closed while a display change waited: it wasn't kept.
    self.revertDisplay();
    self.save();
    self.previews.free();
    self.monitors_arena.deinit();
}

fn say(comptime fmt: []const u8, args: anytype) void {
    var buf: [256]u8 = undefined;
    const text = std.fmt.bufPrint(&buf, fmt, args) catch return;
    sys.writeAll(2, text) catch {};
}

test "the Appearance page lays out as the prototype and clicks find their control" {
    const fonts = try ui.Fonts.init();
    var v: View = .{ .fonts = &fonts };
    v.build();
    // Nav: Appearance at 10,14; Shortcuts the fourth, 30 apart.
    try std.testing.expectEqual(Target{ .page = .look }, v.hit(20, 20).?);
    try std.testing.expectEqual(Target{ .page = .display }, v.hit(20, 14 + 3 * 30 + 5).?);
    try std.testing.expectEqual(Target{ .page = .keys }, v.hit(20, 14 + 4 * 30 + 5).?);
    try std.testing.expect(v.hit(145, 20) == null);
    // Theme grid: 4 columns of (454 - 24) / 4 = 107.5 from x 168, first row at y 46.15.
    try std.testing.expectEqual(Target{ .theme = 0 }, v.hit(170, 50).?);
    try std.testing.expectEqual(Target{ .theme = 3 }, v.hit(168 + 3 * 115.5 + 50, 60).?);
    try std.testing.expectEqual(Target{ .theme = 4 }, v.hit(170, 46.15 + 82.5 + 8 + 10).?);
    try std.testing.expect(v.hit(168 + 107.5 + 4, 60) == null); // the gap
    // The segmented control and the sliders are on the right of their rows.
    var seen_g1 = false;
    var seen_radius = false;
    var y: f32 = 0;
    while (y < 560) : (y += 1) {
        if (v.hit(560, y)) |tg| switch (tg) {
            .slider => |sl| if (sl == .radius) {
                seen_radius = true;
            },
            else => {},
        };
        if (v.hit(530, y)) |tg| if (std.meta.eql(tg, Target{ .corners = .g1 })) {
            seen_g1 = true;
        };
    }
    try std.testing.expect(seen_g1 and seen_radius);
    // Rows where Chrome draws them (a headless screenshot of the prototype): the radius row
    // 326..383, the Glass darkness row 492..531 with its 140x16 input at x 468.
    const radius = v.sliderBox(.radius).?;
    try std.testing.expectApproxEqAbs(@as(f32, 326.55 + (57.25 - 16.0) / 2.0), radius.y, 0.01);
    const glass = v.sliderBox(.glass).?;
    try std.testing.expectApproxEqAbs(@as(f32, 468), glass.x, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 491.2 + 12), glass.y, 0.01);
    // Without icon themes it all fits the 560 high window: no scrolling.
    try std.testing.expect(v.content_h <= 560);
    try std.testing.expectEqual(@as(f32, 0), v.maxScroll());
}

test "the icon themes are listed under Appearance, clicks pick one, the default is marked" {
    const fonts = try ui.Fonts.init();
    const themes = [_]icon_theme.Info{
        .{ .id = "breeze-dark", .name = "Breeze Dark" },
        .{ .id = "Papirus-Dark", .name = "Papirus-Dark" },
        .{ .id = "Papirus-Dark-Doom", .name = "Papirus-Dark-Doom" },
        .{ .id = "hicolor", .name = "Hicolor (no theme)" },
    };
    var v: View = .{ .fonts = &fonts, .icon_themes = &themes, .icon_default = "Papirus-Dark" };
    v.build();
    // Below the prototype's last row (Glass darkness ends at 531): now the page scrolls.
    try std.testing.expect(v.content_h > 560);
    const glass = v.sliderBox(.glass).?;
    var rows: [4]f32 = undefined;
    var n: usize = 0;
    for (v.items[0..v.count]) |it| switch (it.kind) {
        .icon_theme => |i| {
            rows[i] = it.box.y;
            n += 1;
        },
        else => {},
    };
    try std.testing.expectEqual(@as(usize, 4), n);
    try std.testing.expect(rows[0] > glass.y + 20);
    try std.testing.expectApproxEqAbs(icon_row_h + row_gap, rows[1] - rows[0], 0.01);
    try std.testing.expectEqual(Target{ .icon_theme = 2 }, v.hit(300, rows[2] + 5).?);
    // In use: the chosen one, else the default.
    try std.testing.expectEqualStrings("Papirus-Dark", v.iconThemeId());
    v.s.setIconTheme("Papirus-Dark-Doom");
    try std.testing.expectEqualStrings("Papirus-Dark-Doom", v.iconThemeId());
    // Scrolled to the end, the last row is in the window.
    v.scroll = v.maxScroll();
    v.build();
    try std.testing.expect(rows[3] - v.scroll + icon_row_h <= 560);
}

test "sliders map the pointer like Chrome's range input" {
    const box: Box = .{ .x = 100, .y = 0, .w = 140, .h = 16 };
    const r = settings.radius_range;
    try std.testing.expectEqual(@as(u8, 0), sliderValue(box, r, 90));
    try std.testing.expectEqual(@as(u8, 0), sliderValue(box, r, 108));
    try std.testing.expectEqual(@as(u8, 32), sliderValue(box, r, 232));
    try std.testing.expectEqual(@as(u8, 32), sliderValue(box, r, 400));
    try std.testing.expectEqual(@as(u8, 16), sliderValue(box, r, 170));
    // The thumb sits where a click on it would set the same value.
    for ([_]u8{ 0, 7, 14, 31, 32 }) |val| try std.testing.expectEqual(val, sliderValue(box, r, thumbX(box, r, val)));
    const g = settings.glass_range;
    try std.testing.expectEqual(@as(u8, 20), sliderValue(box, g, 0));
    try std.testing.expectEqual(@as(u8, 95), sliderValue(box, g, 1000));
}

test "every page's controls are hit where they are drawn" {
    const fonts = try ui.Fonts.init();
    var v: View = .{ .fonts = &fonts, .page = .panel };
    v.build();
    var top = false;
    var y: f32 = 0;
    while (y < 200) : (y += 1) {
        var x: f32 = 400;
        while (x < 640) : (x += 2) if (v.hit(x, y)) |tg| if (std.meta.eql(tg, Target{ .panel = .top })) {
            top = true;
        };
    }
    try std.testing.expect(top);
    v.page = .windows;
    v.build();
    // The switch: 38x22 at the right of the first row.
    try std.testing.expectEqual(Target.follow_mouse, v.hit(640 - 18 - 12 - 5, 46.15 + 28).?);
    try std.testing.expect(v.hit(300, 46.15 + 28) == null);
    // Scrolled: everything moves up.
    v.scroll = 10;
    v.build();
    try std.testing.expect(v.hit(640 - 18 - 12 - 5, 46.15 + 28 + 10 - 11 - 10) != null);
}

test "binds become shortcut lines, digits merged into a range" {
    const binds = [_]Bind{
        .{ .modmask = 64, .key = "Return", .description = "Terminal" },
        .{ .modmask = 64, .key = "1", .description = "Go to desktop" },
        .{ .modmask = 64, .key = "2", .description = "Go to desktop" },
        .{ .modmask = 65, .key = "1", .description = "Send window" },
        .{ .modmask = 64, .key = "3", .description = "Go to desktop" },
        .{ .modmask = 65, .key = "2", .description = "Send window" },
        .{ .modmask = 64, .key = "mouse:272", .mouse = true, .description = "Move window" },
        .{ .modmask = 0, .key = "XF86AudioMute", .dispatcher = "HL.Dispatcher(exec_cmd)" },
        .{ .modmask = 64, .key = "X", .submap = "resize", .description = "hidden" },
    };
    var out: [16]Shortcut = undefined;
    const n = shortcutLines(&binds, &out);
    try std.testing.expectEqual(@as(usize, 5), n);
    var kb: [16]u8 = undefined;
    try std.testing.expectEqualStrings("Enter", out[0].keyName(&kb));
    // Interleaved, as Hyprland lists a loop's binds: still one line each.
    try std.testing.expectEqualStrings("1-3", out[1].keyName(&kb));
    try std.testing.expectEqualStrings("Send window", out[2].description());
    try std.testing.expectEqualStrings("1-2", out[2].keyName(&kb));
    try std.testing.expectEqual(@as(u32, 65), out[2].mods);
    try std.testing.expectEqualStrings("drag", out[3].keyName(&kb));
    try std.testing.expect(out[3].mouse);
    try std.testing.expectEqualStrings("exec_cmd", out[4].description());
    try std.testing.expectEqualStrings("Mute", out[4].keyName(&kb));
}

fn testCanvas(gpa: std.mem.Allocator, w: usize, h: usize) !draw.Canvas {
    return .{
        .pixels = try gpa.alloc(u32, w * h),
        .width = w,
        .height = h,
        .mask = try gpa.alloc(f32, w * h),
        .acc = try gpa.alloc(f32, (w + 2) * h),
    };
}

fn freeCanvas(gpa: std.mem.Allocator, c: *draw.Canvas) void {
    gpa.free(c.pixels);
    gpa.free(c.mask);
    gpa.free(c.acc);
}

test "every page paints, at scale 1 and 2" {
    const gpa = std.testing.allocator;
    const fonts = try ui.Fonts.init();
    var previews: Previews = .{};
    defer previews.free();
    const lines = [_]Shortcut{.{ .mods = 65, .key = @splat('x'), .key_len = 1, .first = '1', .last = '6', .desc = @splat('d'), .desc_len = 5 }};
    for ([_]u32{ 1, 2 }) |scale| {
        var c = try testCanvas(gpa, 640 * scale, 560 * scale);
        defer freeCanvas(gpa, &c);
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const mons = display.parse(arena.allocator(), test_monitors).?;
        for ([_]Page{ .look, .panel, .windows, .display, .keys }) |pg| {
            var v: View = .{ .fonts = &fonts, .page = pg, .shortcuts = &lines, .clock_text = "12:34:56", .monitors = mons, .confirm_left = 9 };
            v.build();
            paint(&v, &c, @floatFromInt(scale), &previews, null);
            // Opaque everywhere (the window has no see-through parts).
            try std.testing.expectEqual(@as(u32, 0xff), c.pixels[c.width * c.height / 2] >> 24);
        }
    }
}

test "the cached frame has no clock, so a tick never draws over an old time" {
    const gpa = std.testing.allocator;
    const fonts = try ui.Fonts.init();
    var previews: Previews = .{};
    defer previews.free();
    var a = try testCanvas(gpa, 640, 560);
    defer freeCanvas(gpa, &a);
    var b = try testCanvas(gpa, 640, 560);
    defer freeCanvas(gpa, &b);
    var v: View = .{ .fonts = &fonts, .page = .panel, .clock_text = "10:00:00" };
    v.build();
    paint(&v, &a, 1, &previews, null);
    v.clock_text = "11:11:11";
    v.build();
    paint(&v, &b, 1, &previews, null);
    try std.testing.expectEqualSlices(u32, a.pixels, b.pixels);
    // The clock goes on top, inside the box it reports.
    const box = paintClock(&v, &b, 1).?;
    var changed: usize = 0;
    for (0..560) |y| for (0..640) |x| if (a.pixels[y * 640 + x] != b.pixels[y * 640 + x]) {
        changed += 1;
        const fx: f32 = @floatFromInt(x);
        const fy: f32 = @floatFromInt(y);
        try std.testing.expect(fx >= box.x and fx < box.x + box.w and fy >= box.y and fy < box.y + box.h);
    };
    try std.testing.expect(changed > 0);
    v.page = .look;
    v.build();
    try std.testing.expect(paintClock(&v, &b, 1) == null);
}

const test_monitors =
    \\[{"name": "Virtual-1", "description": "Red Hat Inc. QEMU Monitor", "width": 1280, "height": 800,
    \\  "refreshRate": 74.994, "scale": 1, "disabled": false,
    \\  "availableModes": ["1920x1080@60.00Hz", "1280x800@74.99Hz", "3840x2160@60.00Hz", "1440x900@59.89Hz", "1024x768@60.00Hz"]},
    \\ {"name": "HDMI-A-1", "description": "", "width": 2560, "height": 1440, "refreshRate": 143.97, "scale": 1.25,
    \\  "availableModes": ["2560x1440@143.97Hz", "2560x1440@60.00Hz"]}]
;

/// Where the first item of `kind`'s tag is (for clicking it in a test).
fn findMode(v: *const View, cell: ModeCell) ?Box {
    for (v.items[0..v.count]) |it| switch (it.kind) {
        .mode => |c| if (c.mon == cell.mon and c.index == cell.index) return it.box,
        else => {},
    };
    return null;
}

fn centre(b: Box) [2]f32 {
    return .{ b.x + b.w / 2, b.y + b.h / 2 };
}

test "Display lists each monitor's modes and scales; clicks pick them" {
    const fonts = try ui.Fonts.init();
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const mons = display.parse(arena.allocator(), test_monitors).?;
    var v: View = .{ .fonts = &fonts, .page = .display, .monitors = mons };
    v.build();
    // Automatic plus five modes, three to a row; the second monitor below the first.
    const auto0 = findMode(&v, .{ .mon = 0, .index = auto_mode }).?;
    const m0 = findMode(&v, .{ .mon = 0, .index = 0 }).?;
    const m2 = findMode(&v, .{ .mon = 0, .index = 2 }).?;
    try std.testing.expectApproxEqAbs(auto0.y, m0.y, 0.01);
    try std.testing.expect(m2.y > m0.y + mode_h);
    try std.testing.expect(findMode(&v, .{ .mon = 0, .index = 5 }) == null);
    const hdmi = findMode(&v, .{ .mon = 1, .index = 1 }).?;
    try std.testing.expect(hdmi.y > m2.y);
    // The grid fills the page's width: 454 at the default size.
    const last_col = findMode(&v, .{ .mon = 0, .index = 1 }).?;
    try std.testing.expectApproxEqAbs(@as(f32, 640 - 18), last_col.x + last_col.w, 0.01);
    const c = centre(m2);
    try std.testing.expectEqual(Target{ .mode = .{ .mon = 0, .index = 2 } }, v.hit(c[0], c[1]).?);
    // Nothing chosen: Automatic is on; the scale shown is the monitor's own.
    try std.testing.expect(v.modeOn(.{ .mon = 0, .index = auto_mode }));
    try std.testing.expect(!v.modeOn(.{ .mon = 0, .index = 0 }));
    var scale_on: [2]?u16 = .{ null, null };
    for (v.items[0..v.count]) |it| switch (it.kind) {
        .button => |bt| switch (bt.target) {
            .scale => |sv| if (bt.on) {
                scale_on[sv.mon] = sv.pct;
            },
            else => {},
        },
        else => {},
    };
    try std.testing.expectEqual(@as(?u16, 100), scale_on[0]);
    try std.testing.expectEqual(@as(?u16, 125), scale_on[1]);
    // The page is taller than the window: it scrolls.
    try std.testing.expect(v.maxScroll() > 0);
    // A choice moves the mark.
    v.s = display.withMode(v.s, &mons[0], 2);
    v.build();
    try std.testing.expect(v.modeOn(.{ .mon = 0, .index = 2 }));
    try std.testing.expect(!v.modeOn(.{ .mon = 0, .index = auto_mode }));
    try std.testing.expect(v.modeOn(.{ .mon = 1, .index = auto_mode }));
}

test "a display change waiting to be kept shows Keep and Go back on top" {
    const fonts = try ui.Fonts.init();
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const mons = display.parse(arena.allocator(), test_monitors).?;
    var v: View = .{ .fonts = &fonts, .page = .display, .monitors = mons };
    v.build();
    const before = findMode(&v, .{ .mon = 0, .index = 0 }).?;
    v.confirm_left = 12;
    v.build();
    var keep: ?Box = null;
    var back: ?Box = null;
    for (v.items[0..v.count]) |it| switch (it.kind) {
        .button => |bt| switch (bt.target) {
            .keep => keep = it.box,
            .revert => back = it.box,
            else => {},
        },
        .row => |r| if (std.mem.eql(u8, r.title, "Keep this display setting?")) {
            try std.testing.expectEqualStrings("going back in 12 s", r.small);
        },
        else => {},
    };
    try std.testing.expect(keep.?.y < before.y);
    try std.testing.expectEqual(Target.keep, v.hit(centre(keep.?)[0], centre(keep.?)[1]).?);
    try std.testing.expectEqual(Target.revert, v.hit(centre(back.?)[0], centre(back.?)[1]).?);
    // Everything else moved down to make room.
    try std.testing.expect(findMode(&v, .{ .mon = 0, .index = 0 }).?.y > before.y);
    // No monitors (not in Hyprland): a note instead.
    var empty: View = .{ .fonts = &fonts, .page = .display };
    empty.build();
    try std.testing.expect(empty.hit(300, 60) == null);
}

test "the countdown rounds up, and going back restores only the displays" {
    const s0: settings.Settings = .{};
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const mons = display.parse(arena.allocator(), test_monitors).?;
    const cf: App.Confirm = .{ .before = s0, .until = 20 * std.time.ns_per_s };
    try std.testing.expectEqual(@as(u8, 15), cf.secondsLeft(5 * std.time.ns_per_s));
    try std.testing.expectEqual(@as(u8, 1), cf.secondsLeft(20 * std.time.ns_per_s - 1));
    try std.testing.expectEqual(@as(u8, 0), cf.secondsLeft(20 * std.time.ns_per_s));
    try std.testing.expectEqual(@as(u8, 0), cf.secondsLeft(30 * std.time.ns_per_s));
    // Changed a mode, then the panel while waiting: going back keeps the panel.
    var now = display.withMode(s0, &mons[0], 0);
    now.panel = .top;
    const back = cf.restore(now);
    try std.testing.expectEqual(settings.Panel.top, back.panel);
    try std.testing.expect(back.sameDisplays(&s0));
    try std.testing.expectEqual(@as(usize, 0), back.displayList().len);
}
