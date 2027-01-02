//! Everything of the window but the text: the top bar with its tabs, the files at the left, the status
//! bar, the menus and the dialogs, as design/write.html has them. It only draws what it is told.
//!
//! **Clicks.** Each thing that can be clicked is noted with its place while it is drawn (`zones`). A
//! click is looked up in the zones of the frame on screen (`presented`), so it means what the person
//! saw, whatever changed since.
//!
//! **Nothing moves on hover.** A thing under the pointer changes its colours, never its size or place.
//! Numbers that change while typing sit in room enough for the next ones.

const std = @import("std");
const zui = @import("zui");
const core = @import("core");
const Field = @import("../Field.zig");
const Tree = @import("../workspace/Tree.zig");
const Kind = @import("../workspace/entries.zig").Kind;
const metrics = @import("metrics.zig");
const theme_mod = @import("theme.zig");
const icons = @import("icons.zig");
const lettering = @import("lettering.zig");
const fonts_mod = @import("fonts.zig");

const draw = zui.draw;
const text = zui.text;
const Rect = draw.Rect;
const Color = draw.Color;
const Theme = theme_mod.Theme;
const Metrics = metrics.Metrics;
const Family = fonts_mod.Family;
const Icon = icons.Icon;

const Shell = @This();

const regular = fonts_mod.controls;
const bold = fonts_mod.controls_strong;
/// The mode's: the one word of the bar that is about the text, and Vim's.
const badge_face: text.FaceId = Family.jb.face(.bold);

/// The reference's `--curve`, CSS `corner-shape: superellipse(1.55)`: the exponent 2^1.55. The window's
/// own corner runs parallel to it (`chrome.radius`).
pub const curve: f32 = 2.9282032;
/// The reference's `#0005`: black at 0x55 of 0xff.
const shade_alpha: f32 = 85.0 / 255.0;
/// The 43 px strip under the files.
const base_h = 43;

/// What can be clicked, or lies under the pointer.
pub const Target = union(enum) {
    none,
    /// The text.
    text,
    /// An empty part of the top bar or the files' header: a press there moves the window.
    bar,
    panel,
    home,
    find,
    open,
    new,
    help,
    add,
    theme,
    menu,
    /// By `Tab.id`.
    tab: u32,
    tab_close: u32,
    /// An empty part of the files.
    files,
    row: struct { version: u32, index: u32 },
    mode,
    font,
    kind,
    zen,
    /// "Undo", after what was said about the Trash.
    undo,
    /// Minimize, maximize or close.
    window: WindowButton,
    /// A line of the menu, picker, list or question that is up.
    item: u32,
    field,
    /// Inside a menu or dialog, on nothing.
    inside,
    /// Outside it.
    outside,
};

const window_buttons = zui.ui.window_buttons;
const WindowButton = window_buttons.Button;

const Zone = struct { target: Target, rect: Rect };

pub const Tab = struct {
    id: u32,
    name: []const u8,
    kind: Kind,
    unsaved: bool,
};

pub const Mode = enum { edit, normal, insert, command, visual, visual_line, read };

/// What is drawn.
pub const Scene = struct {
    theme: *const Theme,
    /// RyOS's own colours for Glow's light.
    accent: ?draw.glow.Accent = null,
    /// The folder, as its button says it ("~/notes").
    home: []const u8,
    /// Null while no folder is open.
    tree: ?*const Tree,
    /// The file in front, from the root; empty when it isn't in the folder.
    current: []const u8,
    tabs: []const Tab,
    front: usize,
    mode: Mode,
    /// The file in front as the status bar says it ("journal/binsar.md").
    label: []const u8,
    /// Said until the next key: beside the file's name where it fits, else on lines of its own over the text.
    message: []const u8 = "",
    trouble: bool = false,
    /// What went to the Trash, with "Undo" after it. Said while there is no message.
    gone: []const u8 = "",
    /// Where the link under the pointer goes. Said in the status bar only, as far as it fits: it comes and goes
    /// with the pointer, and must not cover the link.
    address: []const u8 = "",
    family: Family,
    /// Null while they are being counted.
    words: ?usize = null,
    kind: Kind,
    line: usize,
    column: usize,
    /// How many lines the file has: the position keeps room for their numbers.
    lines: usize,
    over: Over = .none,
    /// What the pointer is on.
    hover: Target = .none,
    /// Told about what the pointer rests on.
    tip: []const u8 = "",
    /// The window's scale: Glow's light is painted for it.
    scale: draw.Scale = .one,
    /// The window is the one in use, and as big as the screen.
    active: bool = true,
    maximized: bool = false,
};

/// What lies over the window.
pub const Over = union(enum) {
    none,
    menu: Menu,
    /// Of `theme_mod.all`.
    themes: struct { which: Picker, all: []const *const Theme },
    /// Of `Family`.
    fonts: Picker,
    new_notes: NewNotes,
    question: Question,
    help: []const [2][]const u8,
    list: List,

    pub const Menu = struct {
        items: []const Item,
        picked: ?usize,
        /// Where the click was; null: under the button at the right of the top bar.
        at: ?[2]f32 = null,
        pub const Item = struct { name: []const u8, hint: []const u8 = "" };
    };
    /// `initial` is in use and has the line in front, `picked` is shown now.
    pub const Picker = struct { initial: usize, picked: usize };
    /// `last` is the ending used last.
    pub const NewNotes = struct { which: Picker, last: []const u8 };
    pub const Question = struct {
        title: []const u8,
        labels: []const []const u8,
        picked: usize,
        /// The one its letter only picks.
        careful: ?usize = null,
    };
    /// A line to type in, and what it finds.
    pub const List = struct {
        text: []const u8,
        caret: usize,
        /// How far the text is moved to the left; the drawing changes it to keep the caret in view.
        scroll: *f32,
        placeholder: []const u8,
        /// At the right of the line, one of them `chosen`. Only for a list without `rows`: both are `item`s.
        choices: []const []const u8 = &.{},
        chosen: usize = 0,
        rows: []const Line = &.{},
        /// Of `rows`.
        picked: usize = 0,
        /// The first of `rows` in view.
        first: usize = 0,
        /// Under the line, when there is something to say.
        note: []const u8 = "",
        /// How much of the note's end stands out, in bytes.
        note_end: usize = 0,
        /// Under the rows.
        foot: []const u8 = "",
    };
    pub const Line = struct {
        icon: ?Icon = null,
        name: []const u8,
        /// After the name, a little apart, as far as there is room.
        more: []const u8 = "",
        /// At the right.
        hint: []const u8 = "",
    };
};

gpa: std.mem.Allocator,
/// Glow's light at the foot of the files; null while the theme has none.
glow: ?draw.glow.Painter = null,
fonts: *const text.Fonts,
/// Where things are in the frame being drawn, and in the one on screen.
drawing: std.ArrayList(Zone) = .empty,
painted: std.ArrayList(Zone) = .empty,
zones: std.ArrayList(Zone) = .empty,
/// How far the files are scrolled down and the tabs to the left, in pixels.
files_y: f32 = 0,
tabs_x: f32 = 0,
/// The furthest those go, as of the last frame drawn.
files_most: f32 = 0,
tabs_most: f32 = 0,
/// Bring the file in front, or its tab, into view with the next frame.
show_file: bool = true,
show_tab: bool = true,
/// The name of the row under the pointer doesn't fit, in the frame being drawn.
row_cut: bool = false,
/// Where the text of a dialog's line begins, in the frame drawn last and in the one on screen.
field_drawn: f32 = 0,
field_x: f32 = 0,

pub fn init(gpa: std.mem.Allocator, fonts: *const text.Fonts) Shell {
    return .{ .gpa = gpa, .fonts = fonts };
}

pub fn deinit(s: *Shell) void {
    s.drawing.deinit(s.gpa);
    s.painted.deinit(s.gpa);
    s.zones.deinit(s.gpa);
    if (s.glow) |*l| l.deinit();
    s.* = undefined;
}

/// The frame drawn last is on screen: clicks go by it from now on.
pub fn presented(s: *Shell) void {
    std.mem.swap(std.ArrayList(Zone), &s.zones, &s.painted);
    s.field_x = s.field_drawn;
}

/// The place in `words`, a dialog's line, nearest to `x` in the frame on screen.
pub fn placeInField(s: *const Shell, m: *const Metrics, words: []const u8, x: f32) usize {
    const style: text.Style = .{ .face = regular, .size = m.small };
    // Every place a caret can be.
    var stops: [Field.most + 1]u16 = undefined;
    var n: usize = 0;
    var i: usize = 0;
    while (i < words.len) : (n += 1) {
        stops[n] = @intCast(i);
        i = core.grapheme.next(core.grapheme.Flat{ .text = words }, i);
    }
    stops[n] = @intCast(words.len);
    var lo: usize = 0;
    var hi = n;
    // The last one that isn't right of `x`.
    while (lo < hi) {
        const mid = (lo + hi + 1) / 2;
        if (s.field_x + text.measure(s.fonts, style, words[0..stops[mid]]) <= x) lo = mid else hi = mid - 1;
    }
    if (lo == n) return words.len;
    const left = s.field_x + text.measure(s.fonts, style, words[0..stops[lo]]);
    const right = s.field_x + text.measure(s.fonts, style, words[0..stops[lo + 1]]);
    return stops[if (x - left < right - x) lo else lo + 1];
}

/// What is at window point (`x`, `y`) in the frame on screen.
pub fn at(s: *const Shell, x: f32, y: f32) Target {
    var i = s.zones.items.len;
    while (i > 0) {
        i -= 1;
        if (s.zones.items[i].rect.contains(x, y)) return s.zones.items[i].target;
    }
    return .none;
}

/// Where `target` is on screen, for tests and pictures.
pub fn rectOf(s: *const Shell, target: Target) ?Rect {
    for (s.zones.items) |z| if (std.meta.eql(z.target, target)) return z.rect;
    return null;
}

fn zone(s: *Shell, target: Target, rect: Rect) error{OutOfMemory}!void {
    if (rect.w <= 0 or rect.h <= 0) return;
    try s.drawing.append(s.gpa, .{ .target = target, .rect = rect });
}

// ── Elements ──

/// The parts of a frame, for the damage tracker: a part with the same key is compared with its last self.
const Part = enum(u16) { ground = 1, bar, tab, theme, side, light, home, base, row, mode, file, right, over, item, field, tip, message, undo };

fn element(list: *draw.List, part: Part, n: usize) error{OutOfMemory}!void {
    try list.element(@as(u64, @backingInt(part)) << 40 | @min(n, (1 << 40) - 1));
}

/// What drawing one frame needs everywhere.
const Pen = struct {
    s: *Shell,
    list: *draw.List,
    m: *const Metrics,
    t: *const Theme,
    scene: *const Scene,

    fn hot(p: *const Pen, target: Target) bool {
        return std.meta.eql(p.scene.hover, target);
    }

    fn width(p: *const Pen, face: text.FaceId, size: f32, words: []const u8) f32 {
        return text.measure(p.s.fonts, .{ .face = face, .size = size }, words);
    }

    /// `words` in the middle of a box `h` high at `y`, as in a button. Returns the width drawn.
    fn put(p: *const Pen, face: text.FaceId, size: f32, x: f32, y: f32, h: f32, color: Color, words: []const u8, most: ?f32) !f32 {
        if (most) |w| if (w <= 0) return 0;
        return text.addText(p.list, p.s.fonts, .{ .face = face, .size = size }, x, lettering.inButton(p.s.fonts, face, size, y, h), color, words, most);
    }

    /// `width` and `put` for numbers that change while typing: every digit is as wide as the others, so nothing
    /// beside them moves.
    fn figures(p: *const Pen, face: text.FaceId, size: f32, words: []const u8) f32 {
        return text.measure(p.s.fonts, .{ .face = face, .size = size, .tabular = true }, words);
    }

    fn putFigures(p: *const Pen, face: text.FaceId, size: f32, x: f32, y: f32, h: f32, color: Color, words: []const u8) !void {
        _ = try text.addText(p.list, p.s.fonts, .{ .face = face, .size = size, .tabular = true }, x, lettering.inButton(p.s.fonts, face, size, y, h), color, words, null);
    }

    /// `put` for a path or a name with one: when it is too long its beginning goes ("\u{2026}/deep/note.md"), for the
    /// name at its end says the most.
    fn putPath(p: *const Pen, face: text.FaceId, size: f32, x: f32, y: f32, h: f32, color: Color, path: []const u8, most: f32) !f32 {
        const style: text.Style = .{ .face = face, .size = size };
        if (most <= 0) return 0;
        if (p.width(face, size, path) <= most) return p.put(face, size, x, y, h, color, path, null);
        const dots = p.width(face, size, "\u{2026}");
        var rest = path;
        while (std.mem.findScalarPos(u8, rest, @min(1, rest.len), '/')) |i| {
            rest = rest[i..];
            if (dots + text.measure(p.s.fonts, style, rest) > most) continue;
            _ = try p.put(face, size, x, y, h, color, "\u{2026}", null);
            return dots + try p.put(face, size, x + dots, y, h, color, rest, null);
        }
        // Not even the name fits.
        return p.put(face, size, x, y, h, color, std.fs.path.basename(path), most);
    }

    fn icon(p: *const Pen, which: Icon, x: f32, y: f32, h: f32, size: f32, color: Color) !void {
        try icons.add(p.list, which, .{ .x = x, .y = y + (h - size) / 2, .w = size, .h = size }, color);
    }

    fn curved(p: *const Pen, rect: Rect, radius: f32, fill: Color) !void {
        try p.list.box(rect, .{ .radius = radius, .exponent = curve, .fill = fill }, null);
    }

    /// A button with only an icon, `x` from the left. Returns its width.
    fn button(p: *const Pen, target: Target, which: Icon, x: f32, y: f32, pad: f32) !f32 {
        const size = icon_em * p.m.small;
        const r: Rect = .{ .x = x, .y = y, .w = size + 2 * pad, .h = p.m.slot };
        const on = p.hot(target);
        if (on) try p.curved(r, p.m.tab_radius, p.t.picked);
        try p.icon(which, x + pad, y, r.h, size, if (on) p.t.accent else p.t.muted);
        try p.s.zone(target, r);
        return r.w;
    }
};

/// The reference's icons are this much of the text beside them.
const icon_em = 1.26;

/// Draws everything around the text into `list`, which it empties first. `drawText` puts the text in
/// between, under what lies over it.
pub fn paint(s: *Shell, list: *draw.List, m: *const Metrics, scene: *const Scene, context: anytype, comptime drawText: fn (@TypeOf(context), *draw.List) error{OutOfMemory}!void) error{OutOfMemory}!void {
    s.drawing.clearRetainingCapacity();
    s.row_cut = false;
    const p: Pen = .{ .s = s, .list = list, .m = m, .t = scene.theme, .scene = scene };
    list.reset();
    try element(list, .ground, 0);
    const whole: Rect = .{ .x = 0, .y = 0, .w = m.width, .h = m.height };
    const focus = m.parts.focus;
    try list.box(whole, .{ .fill = if (focus) p.t.bg else p.t.strip }, null);
    const area: Rect = .{ .x = m.main_x, .y = m.editorTop(), .w = m.main_w, .h = m.editorHeight() };
    if (!focus) try list.box(area, .{ .fill = p.t.bg }, null);
    if (m.covered()) {
        try paintSide(&p);
        try list.box(.{ .x = m.main_x, .y = 0, .w = m.main_w, .h = m.bar_h }, .{ .fill = p.t.strip }, null);
        try list.box(area, .{ .fill = p.t.bg }, null);
    }
    try s.zone(.bar, .{ .x = 0, .y = 0, .w = m.width, .h = m.bar_h });
    try s.zone(.text, area);
    if (!focus) try paintBar(&p);
    try drawText(context, list);
    if (focus) {
        if (scene.message.len > 0 or scene.gone.len > 0) try paintMessage(&p);
    } else try paintStatus(&p);
    if (m.side_w > 0 and !m.covered()) try paintSide(&p);
    switch (scene.over) {
        .none => {},
        .menu => |*menu| try paintMenu(&p, menu),
        .themes => |k| try paintThemes(&p, k.which, k.all),
        .fonts => |k| try paintFonts(&p, k),
        .new_notes => |*k| try paintNewNotes(&p, k),
        .question => |*q| try paintQuestion(&p, q),
        .help => |rows| try paintHelp(&p, rows),
        .list => |*l| try paintList(&p, l),
    }
    if (scene.tip.len > 0) try paintTip(&p);
    std.mem.swap(std.ArrayList(Zone), &s.painted, &s.drawing);
}

// ── The top bar ──

fn padBar(m: *const Metrics) f32 {
    return if (m.width > 960) 9 else 8;
}

fn paintBar(p: *const Pen) !void {
    const m = p.m;
    const t = p.t;
    const thin = m.width <= metrics.narrow;
    const y: f32 = 5;
    const gap: f32 = 2;
    const pad = padBar(m);
    const icon_w = icon_em * m.small + 2 * pad;
    try element(p.list, .bar, 0);
    const left = m.main_x + if (m.side_w > 0 and !m.overlay()) m.inset * (1 - m.main_x / m.side_w) else m.inset;
    const panel_w = try p.button(.panel, .panel, left, y, pad);

    // From the right: the window's three, more, theme, search.
    const own: zui.ui.WindowButtons = .{ .width = m.width, .high = m.bar_h };
    for (std.enums.values(WindowButton), 10..) |which, i| {
        const r = own.at(which) orelse continue;
        try element(p.list, .bar, i);
        try window_buttons.draw(p.list, which, r, .{ .ink = t.muted, .lit = t.accent, .plate = t.picked, .active = p.scene.active, .maximized = p.scene.maximized, .over = if (p.hot(.{ .window = which })) 1 else 0 });
        try p.s.zone(.{ .window = which }, own.reach(which).?);
    }
    var right = m.width - own.room() - metrics.tools_gap - icon_w;
    try element(p.list, .bar, 3);
    _ = try p.button(.menu, .more, right, y, pad);
    {
        const size = 0.95 * m.small;
        const icon_w2 = icon_em * size;
        const pad2: f32 = if (m.width > 960) 10 else 6;
        const in = 0.6 * size;
        const name_w = p.width(regular, size, t.name);
        const short = m.width <= metrics.short_theme;
        const w = 2 * pad2 + icon_w2 + if (short) 0 else 2 * in + name_w + size;
        right -= gap + w;
        const r: Rect = .{ .x = right, .y = y, .w = w, .h = m.slot };
        try element(p.list, .theme, 0);
        const on = p.hot(.theme) or p.scene.over == .themes;
        if (on) try p.curved(r, m.tab_radius, t.picked);
        const sun = t == theme_mod.gruvbox or t.light;
        try p.icon(if (sun) .sun else .moon, r.x + pad2, y, r.h, icon_w2, t.accent);
        if (!short) {
            const x = r.x + pad2 + icon_w2 + in;
            const color = if (on) t.accent else t.muted;
            _ = try p.put(regular, size, x, y, r.h, color, t.name, null);
            try p.icon(.down, x + name_w + in, y, r.h, size, color);
        }
        try p.s.zone(.theme, r);
    }
    if (m.side_w == 0 or thin) {
        right -= gap + icon_w;
        try element(p.list, .bar, 1);
        _ = try p.button(.find, .search, right, y, pad);
    }

    // The tabs have what is left, and scroll in it.
    const from = left + panel_w + gap;
    const add_w = if (thin) 0 else gap + icon_w;
    const room = @max(right - gap - add_w - from, 0);
    const all = tabsWidth(p, gap);
    const w = @min(all, room);
    p.s.tabs_most = @max(all - room, 0);
    if (p.s.show_tab) {
        var x: f32 = 0;
        for (p.scene.tabs, 0..) |*tab, i| {
            const each = tabWidth(p, tab, i);
            if (i == p.scene.front) {
                if (x + each > p.s.tabs_x + room) p.s.tabs_x = x + each - room;
                if (x < p.s.tabs_x) p.s.tabs_x = x;
            }
            if (each > 0) x += each + gap;
        }
        p.s.show_tab = false;
    }
    p.s.tabs_x = std.math.clamp(p.s.tabs_x, 0, p.s.tabs_most);
    const clip: Rect = .{ .x = from, .y = 0, .w = w, .h = m.bar_h };
    var x = from - p.s.tabs_x;
    for (p.scene.tabs, 0..) |*tab, i| {
        const each = tabWidth(p, tab, i);
        if (each == 0) continue;
        defer x += each + gap;
        if (x + each <= clip.x or x >= clip.right()) continue;
        try paintTab(p, tab, i, .{ .x = x, .y = y, .w = each, .h = m.slot }, clip);
    }
    if (!thin) {
        try element(p.list, .bar, 2);
        _ = try p.button(.add, .plus, from + w + gap, y, pad);
    }
}

fn tabsWidth(p: *const Pen, gap: f32) f32 {
    var all: f32 = 0;
    for (p.scene.tabs, 0..) |*tab, i| {
        const w = tabWidth(p, tab, i);
        if (w > 0) all += w + if (all > 0) gap else 0;
    }
    return all;
}

/// 0 for one that isn't shown: up to 800 px only the one in front is.
fn tabWidth(p: *const Pen, tab: *const Tab, i: usize) f32 {
    const m = p.m;
    if (m.width <= 800 and i != p.scene.front) return 0;
    const buttons = (zui.ui.WindowButtons{ .width = m.width }).room();
    const most = if (m.width <= metrics.narrow) 0.47 * (m.width - buttons) else 0.3 * m.width;
    return @min(2 * m.tab_pad + 2 * m.tab_icon + m.tab_gap_in + m.tab_gap + p.width(regular, m.small, tab.name), most);
}

fn paintTab(p: *const Pen, tab: *const Tab, i: usize, r: Rect, clip: Rect) !void {
    const m = p.m;
    const t = p.t;
    const front = i == p.scene.front;
    const on_close = p.hot(.{ .tab_close = tab.id });
    const on = on_close or p.hot(.{ .tab = tab.id });
    try element(p.list, .tab, tab.id);
    try p.list.pushClip(clip);
    if (front or on) try p.curved(r, m.tab_radius, if (front) t.picked else t.hover);
    const color = if (front) t.text else t.muted;
    try p.icon(kindIcon(tab.kind), r.x + m.tab_pad, r.y, r.h, m.tab_icon, if (front) t.accent else kindColor(t, tab.kind));
    const name_x = r.x + m.tab_pad + m.tab_icon + m.tab_gap_in;
    const close_x = r.right() - m.tab_pad - m.tab_icon;
    _ = try p.put(regular, m.small, name_x, r.y, r.h, if (on and !on_close) t.accent else color, tab.name, close_x - m.tab_gap - name_x + 0.5);
    if (tab.unsaved and !on) {
        // Unsaved: a dot where the × comes when the pointer is there.
        const d = 0.5 * m.small;
        try p.list.box(.{ .x = close_x + (m.tab_icon - d) / 2, .y = r.y + (r.h - d) / 2, .w = d, .h = d }, .{ .radius = d / 2, .exponent = draw.circle_exponent, .fill = color }, null);
    } else try p.icon(.close, close_x, r.y, r.h, m.tab_icon, if (on_close) t.accent else color);
    try p.list.popClip();
    try p.s.zone(.{ .tab = tab.id }, r.intersect(clip));
    // The × is easier to hit than it looks.
    try p.s.zone(.{ .tab_close = tab.id }, (Rect{ .x = close_x - m.tab_gap / 2, .y = r.y, .w = m.tab_icon + m.tab_gap / 2 + m.tab_pad, .h = r.h }).intersect(clip));
}

fn kindIcon(kind: Kind) Icon {
    return if (kind == .markdown) .markdown else .plain;
}

fn kindColor(t: *const Theme, kind: Kind) Color {
    return if (kind == .markdown) t.blue else t.aqua;
}

// ── The files ──

const over_radius = 8;

fn paintSide(p: *const Pen) !void {
    const m = p.m;
    const t = p.t;
    const s = p.s;
    const w = m.side_w;
    const over = m.overlay();
    const h = if (over) m.height else m.height - m.footer_h;
    try element(p.list, .side, 0);
    if (over) {
        // Over the text, which is dimmed: a click there puts the files away.
        try p.list.box(.{ .x = 0, .y = 0, .w = m.width, .h = m.height }, .{ .fill = Color.black.withAlpha(0.4) }, null);
        try s.zone(.outside, everywhere);
        // Round on the right only: the other corners lie outside the window.
        try p.curved(.{ .x = -over_radius, .y = 0, .w = w + over_radius, .h = m.height }, over_radius, t.strip);
    }
    try s.zone(.files, .{ .x = 0, .y = 0, .w = w, .h = h });
    try s.zone(.bar, .{ .x = 0, .y = 0, .w = w, .h = m.bar_h });

    // The folder's button and the search.
    const y: f32 = 5;
    const pad = padBar(m);
    const icon_w = icon_em * m.small;
    const find_x = w - m.inset - icon_w - 2 * pad;
    {
        try element(p.list, .home, 0);
        const most = find_x - m.inset;
        const gap = 0.65 * m.small;
        const words = homeName(p, p.scene.home, most - 2 * pad - icon_w - gap);
        const name_w = @min(p.width(bold, m.small, words), most - 2 * pad - icon_w - gap);
        const r: Rect = .{ .x = m.inset, .y = y, .w = 2 * pad + icon_w + gap + name_w, .h = m.slot };
        const on = p.hot(.home);
        if (on) try p.curved(r, m.tab_radius, t.picked);
        try p.icon(.opened, r.x + pad, y, r.h, icon_w, t.accent);
        _ = try p.put(bold, m.small, r.x + pad + icon_w + gap, y, r.h, if (on) t.accent else t.text, words, name_w + 0.5);
        try s.zone(.home, r);
        _ = try p.button(.find, .search, find_x, y, pad);
    }

    // Open, new, help.
    const lit = try paintLight(p, w, h);
    {
        try element(p.list, .base, 0);
        const by = h - base_h + (base_h - m.slot) / 2;
        const bw = icon_w + 18;
        // The three share a solid plate where the light is behind them.
        if (lit) try p.curved(.{ .x = m.inset, .y = by, .w = 3 * bw, .h = m.slot }, m.tab_radius, draw.glow.colors(!t.light).flat);
        _ = try p.button(.open, .open, m.inset, by, 9);
        _ = try p.button(.new, .new, m.inset + bw, by, 9);
        _ = try p.button(.help, .help, m.inset + 2 * bw, by, 9);
    }

    const area: Rect = .{ .x = 0, .y = m.bar_h, .w = w, .h = h - base_h - m.bar_h };
    const tree = p.scene.tree orelse return;
    try paintRows(p, tree, area);
}

/// Glow's light at the foot of the files, `w` wide and down to `h`: only below the last of them, where nothing
/// is read. False when there is none.
fn paintLight(p: *const Pen, w: f32, h: f32) !bool {
    const s = p.s;
    if (!p.t.glow) {
        if (s.glow) |*l| l.deinit();
        s.glow = null;
        return false;
    }
    const rows: f32 = if (p.scene.tree) |tree| @floatFromInt(@max(tree.rows.items.len, 1)) else 0;
    const left = h - base_h - p.m.bar_h - 8 - rows * rowHeight(p.m);
    // It needs this much to look like light, and as much again to be all there.
    const seen = @min(1, left / 24 - 1);
    if (seen <= 0) return false;
    if (s.glow == null) s.glow = .{ .gpa = s.gpa };
    const painter = &s.glow.?;
    const size = 0.5;
    const high = draw.glow.Picture.tall * size;
    const box = (Rect{ .x = 0, .y = h - high, .w = w, .h = high }).snapped(p.scene.scale);
    const d = box.snap(p.scene.scale);
    try painter.want(.{ .width = d.width(), .height = d.height(), .scale = p.scene.scale.factor(), .dark = !p.t.light, .accent = p.scene.accent, .size = size });
    try element(p.list, .light, 0);
    try p.list.image(.{ .rect = box, .image = painter.image(), .opacity = seen });
    return true;
}

/// Where the frame being drawn has `target` already.
fn drawingRect(s: *const Shell, target: Target) Rect {
    for (s.drawing.items) |z| if (std.meta.eql(z.target, target)) return z.rect;
    return .{ .x = 0, .y = 0, .w = 0, .h = 0 };
}

/// The folder's name as it fits: the whole path, else its last part, which says the most.
fn homeName(p: *const Pen, words: []const u8, most: f32) []const u8 {
    if (p.width(bold, p.m.small, words) <= most) return words;
    const slash = std.mem.findScalarLast(u8, words, '/') orelse return words;
    return if (slash + 1 < words.len) words[slash + 1 ..] else words;
}

pub fn rowHeight(m: *const Metrics) f32 {
    return @max(24, 2 * m.small);
}

fn paintRows(p: *const Pen, tree: *const Tree, area: Rect) !void {
    const m = p.m;
    const t = p.t;
    const s = p.s;
    const row_h = rowHeight(m);
    const pad: f32 = 8;
    const all = 2 * pad + row_h * @as(f32, @floatFromInt(tree.rows.items.len));
    s.files_most = @max(all - area.h, 0);
    if (s.show_file) {
        s.show_file = false;
        if (p.scene.current.len > 0) if (tree.rowOf(p.scene.current)) |i| {
            const top = pad + row_h * @as(f32, @floatFromInt(i));
            if (top - pad < s.files_y) s.files_y = top - pad;
            if (top + row_h + pad > s.files_y + area.h) s.files_y = top + row_h + pad - area.h;
        };
    }
    s.files_y = std.math.clamp(s.files_y, 0, s.files_most);
    const em = m.small;
    const x0 = m.inset + 6;
    const icon_w = icon_em * em;
    const step = 1.12 * em;
    // Very deep rows go in by less, and no further than leaves room for some of their names.
    const deepest: usize = @intFromFloat(@max(@floor((area.w - 8 - m.inset - x0 - 3.3 * em - 7 * em) / step), 1));
    const slash = std.mem.findScalarLast(u8, p.scene.current, '/');
    const folder = if (slash) |i| p.scene.current[0..i] else "";
    const name = if (slash) |i| p.scene.current[i + 1 ..] else p.scene.current;

    if (tree.rows.items.len == 0) {
        try element(p.list, .row, 0);
        _ = try p.put(regular, em, x0, area.y + pad, row_h, t.dim, if (tree.top.problem != null) "Can't be read" else "No notes here", area.w - 2 * x0);
        return;
    }
    var i: usize = @intFromFloat(@max(@floor((s.files_y - pad) / row_h), 0));
    while (i < tree.rows.items.len) : (i += 1) {
        const y = area.y + pad - s.files_y + row_h * @as(f32, @floatFromInt(i));
        if (y >= area.bottom()) break;
        const row = tree.rows.items[i];
        const item = row.item();
        const target: Target = .{ .row = .{ .version = tree.version, .index = @intCast(i) } };
        const on = p.hot(target);
        // By their place on screen: scrolling moves rows through the same elements.
        try element(p.list, .row, i);
        try p.list.pushClip(area);
        // Not up to the rows above and below, so that no two marks touch.
        if (on) try p.curved((Rect{ .x = m.inset, .y = y, .w = area.w - 2 * m.inset, .h = row_h }).inset(1), m.tab_radius, t.hover);
        const depth = @min(row.depth, deepest);
        const beyond = @min(@as(f32, @floatFromInt(row.depth - depth)) * 3, 2 * em);
        for (0..depth) |d| {
            const lx = x0 + 0.46 * em + @as(f32, @floatFromInt(d)) * step;
            try p.list.box(.{ .x = @floor(lx), .y = y, .w = 1, .h = row_h }, .{ .fill = t.line }, null);
        }
        const x = x0 + @as(f32, @floatFromInt(depth)) * step + beyond;
        if (item.kind) |kind| {
            const picked = name.len > 0 and std.mem.eql(u8, item.name, name) and std.mem.eql(u8, row.folder.path, folder);
            const ix = x + 1.44 * em;
            try p.icon(kindIcon(kind), ix, y, row_h, icon_w, if (picked) t.accent else kindColor(t, kind));
            const nx = ix + icon_w + 0.52 * em;
            const most = area.w - 8 - m.inset - nx;
            if (on) s.row_cut = p.width(if (picked) bold else regular, em, item.name) > most;
            if (picked) {
                const nw = @min(p.width(bold, em, item.name), most);
                const lh = 1.3 * em + 2;
                try p.list.box(.{ .x = nx - 0.32 * em, .y = y + (row_h - lh) / 2, .w = nw + 0.64 * em, .h = lh }, .{ .radius = 2, .fill = t.accent }, null);
                _ = try p.put(bold, em, nx, y, row_h, t.on, item.name, most);
            } else _ = try p.put(regular, em, nx, y, row_h, if (on) t.text else t.muted, item.name, most);
        } else {
            const open = if (item.folder) |f| f.open else false;
            const gap = 0.44 * em;
            try p.icon(if (open) .down else .right, x, y, row_h, em, t.muted);
            try p.icon(if (open) .opened else .folder, x + em + gap, y, row_h, icon_w, t.accent);
            const nx = x + em + gap + icon_w + gap;
            const problem = if (item.folder) |f| f.problem != null else false;
            const most = area.w - 8 - m.inset - nx;
            if (on) s.row_cut = p.width(regular, em, item.name) > most;
            _ = try p.put(regular, em, nx, y, row_h, if (problem) t.dim else t.text, item.name, most);
        }
        try p.list.popClip();
        try s.zone(target, (Rect{ .x = m.inset, .y = y, .w = area.w - 2 * m.inset, .h = row_h }).intersect(area));
    }
}

/// How many rows of files a wheel's notch moves by.
pub fn scrollFiles(s: *Shell, dy: f32) bool {
    const before = s.files_y;
    s.files_y = std.math.clamp(s.files_y + dy, 0, s.files_most);
    return s.files_y != before;
}

pub fn scrollTabs(s: *Shell, dx: f32) bool {
    const before = s.tabs_x;
    s.tabs_x = std.math.clamp(s.tabs_x + dx, 0, s.tabs_most);
    return s.tabs_x != before;
}

// ── The status bar ──

fn modeName(mode: Mode) []const u8 {
    return switch (mode) {
        .edit => "EDIT",
        .normal => "NORMAL",
        .insert => "INSERT",
        .command => "COMMAND",
        .visual => "VISUAL",
        .visual_line => "VISUAL LINE",
        .read => "READ",
    };
}

fn paintStatus(p: *const Pen) !void {
    const m = p.m;
    const t = p.t;
    const s = p.s;
    const sc = p.scene;
    const y = m.footerTop();
    const h = m.footer_h;
    const f = m.foot;
    const thin = m.width <= metrics.narrow;
    const icon_w = icon_em * f;

    // The mode: only its name, with as much room on the left as on the right.
    const name = modeName(sc.mode);
    const pad = @round(0.76 * f);
    const bh = m.badgeH();
    const badge: Rect = .{ .x = m.inset, .y = y + (h - bh) / 2, .w = 2 * pad + @round(p.width(badge_face, f, name)), .h = bh };
    try element(p.list, .mode, 0);
    try p.curved(badge, m.badge_radius, t.badgeFor(switch (sc.mode) {
        .insert => .insert,
        .visual, .visual_line => .visual,
        .edit, .normal, .command, .read => .edit,
    }));
    _ = try p.put(badge_face, f, badge.x + pad, badge.y, bh, t.on, name, null);
    try s.zone(.mode, badge);

    // From the right: focus mode, the position, the kind of file, the words, the font.
    try element(p.list, .right, 0);
    var x = m.width - m.inset - 0.65 * f - icon_w;
    try p.icon(.zen, x, y, h, icon_w, if (p.hot(.zen)) t.accent else t.muted);
    try s.zone(.zen, .{ .x = x - m.foot_gap / 2, .y = y, .w = m.width - x + m.foot_gap / 2, .h = h });
    var buf: [48]u8 = undefined;
    {
        const pos = std.fmt.bufPrint(&buf, "{d}:{d}", .{ sc.line, sc.column }) catch unreachable;
        var room_buf: [48]u8 = undefined;
        const room = std.fmt.bufPrint(&room_buf, "{d}:99", .{sc.lines}) catch unreachable;
        const w = @max(p.figures(bold, f, pos), p.figures(bold, f, room));
        x -= m.foot_gap + w;
        try p.putFigures(bold, f, x + w - p.figures(bold, f, pos), y, h, t.text, pos);
    }
    if (!thin) {
        const kind = if (sc.mode == .read) "source" else if (sc.kind == .markdown) "markdown" else "text";
        const w = p.width(regular, f, kind);
        x -= m.foot_gap + w;
        _ = try p.put(regular, f, x, y, h, if (p.hot(.kind)) t.accent else t.muted, kind, null);
        try s.zone(.kind, .{ .x = x, .y = y, .w = w, .h = h });

        const words: []const u8 = if (sc.words) |n| std.fmt.bufPrint(&buf, "{d} {s}", .{ n, if (n == 1) "word" else "words" }) catch unreachable else "";
        const w2 = @max(p.figures(regular, f, words), p.figures(regular, f, "999 words"));
        x -= m.foot_gap + w2;
        try p.putFigures(regular, f, x + w2 - p.figures(regular, f, words), y, h, t.muted, words);
    }
    {
        const words = if (thin) "Aa" else sc.family.name();
        // Written in itself, so it shows what the file is written in.
        const face = sc.family.face(.regular);
        const w = p.width(face, f, words) + 0.38 * f + f;
        x -= m.foot_gap + w;
        const color = if (p.hot(.font) or sc.over == .fonts) t.accent else t.muted;
        _ = try p.put(face, f, x, y, h, color, words, null);
        try p.icon(.up, x + w - f, y, h, f, color);
        try s.zone(.font, .{ .x = x, .y = y, .w = w, .h = h });
    }

    // The file, then what there is to say, in what room is left.
    try element(p.list, .file, 0);
    const from = badge.right() + m.foot_gap - 0.35 * f;
    const most = if (thin) 0.38 * m.width else if (m.width <= 800) 0.25 * m.width else m.width;
    const room = x - m.foot_gap - from;
    if (sc.address.len > 0) {
        // It gets at least half of the room.
        const for_label = @max(room / 2, room - m.foot_gap - p.width(regular, f, sc.address));
        const w = if (thin) 0 else m.foot_gap + try p.putPath(regular, f, from, y, h, t.text, sc.label, @min(most, for_label));
        _ = try p.put(regular, f, from + w, y, h, t.aqua, sc.address, room - w);
        return;
    }
    const w = try p.putPath(regular, f, from, y, h, t.text, sc.label, @min(most, room));
    const left = room - w - m.foot_gap;
    if (sc.message.len == 0) {
        if (sc.gone.len == 0) return;
        const said = p.width(regular, f, sc.gone);
        if (said + m.foot_gap + p.width(bold, f, undo_word) > left) return paintMessage(p);
        const sx = from + w + m.foot_gap;
        _ = try p.put(regular, f, sx, y, h, t.aqua, sc.gone, null);
        return putUndo(p, f, sx + said + m.foot_gap, lettering.inButton(p.s.fonts, bold, f, y, h), y, h);
    }
    if (p.width(regular, f, sc.message) <= left) {
        _ = try p.put(regular, f, from + w + m.foot_gap, y, h, if (sc.trouble) t.red else t.aqua, sc.message, null);
    } else try paintMessage(p);
}

const undo_word = "Undo";

/// `top` is where its letters begin, in a line `h` high at `y`.
fn putUndo(p: *const Pen, size: f32, x: f32, top: f32, y: f32, h: f32) !void {
    try element(p.list, .undo, 0);
    const w = p.width(bold, size, undo_word);
    // A little larger than the word, so that it is easy to hit.
    const chip: Rect = .{ .x = x - 0.5 * size, .y = y + 3, .w = w + size, .h = h - 6 };
    if (p.hot(.undo)) try p.curved(chip, p.m.tab_radius, p.t.hover);
    _ = try text.addText(p.list, p.s.fonts, .{ .face = bold, .size = size }, x, top, p.t.accent, undo_word, null);
    try p.s.zone(.undo, chip);
}

/// The message on lines of its own, where the `:` line is: over the text, so that nothing moves.
fn paintMessage(p: *const Pen) !void {
    const m = p.m;
    const t = p.t;
    const sc = p.scene;
    const style: text.Style = .{ .face = regular, .size = m.doc };
    var buf: [message_lines][]const u8 = undefined;
    const undo = sc.message.len == 0;
    const undo_w = if (undo) p.width(bold, m.doc, undo_word) else 0;
    const words = if (undo) sc.gone else sc.message;
    const n = text.wrap(p.s.fonts, style, words, @max(m.main_w - 2 * m.cmd_pad_h - if (undo) undo_w + m.foot_gap else 0, 1), &buf);
    const h = m.cmdHeight() + @as(f32, @floatFromInt(n -| 1)) * m.line_h;
    // A `:` line being typed stays in view.
    const bottom = m.footerTop() - if (sc.mode == .command) m.cmdHeight() else 0;
    const y = bottom - h;
    try element(p.list, .message, 0);
    try p.list.box(.{ .x = m.main_x, .y = y, .w = m.main_w, .h = h }, .{ .fill = t.side }, null);
    try p.list.box(.{ .x = m.main_x, .y = y, .w = m.main_w, .h = 1 }, .{ .fill = t.line }, null);
    for (buf[0..n], 0..) |line, i| {
        const top = lettering.top(p.s.fonts, regular, m.doc, y + 1 + m.cmd_pad_v + @as(f32, @floatFromInt(i)) * m.line_h, m.line_h);
        _ = try text.addText(p.list, p.s.fonts, style, m.main_x + m.cmd_pad_h, top, if (sc.trouble and !undo) t.red else t.text, line, m.main_w - 2 * m.cmd_pad_h);
    }
    // Beside the last line, at the right edge, and its letters at the same height.
    if (undo) {
        const last = y + 1 + @as(f32, @floatFromInt(n -| 1)) * m.line_h;
        try putUndo(p, m.doc, m.main_x + m.main_w - m.cmd_pad_h - undo_w, lettering.top(p.s.fonts, bold, m.doc, last + m.cmd_pad_v, m.line_h), last, m.line_h + 2 * m.cmd_pad_v);
    }
}

/// More lines than any message has in the narrowest window.
const message_lines = 8;

// ── Menus ──

/// What an overlay covers: also what sticks out of a window too small for it.
const everywhere: Rect = .{ .x = -1e6, .y = -1e6, .w = 2e6, .h = 2e6 };

/// A box over the window with the shape all of them share.
fn sheet(p: *const Pen, r: Rect, shadow: draw.canvas.Shadow) !void {
    try p.s.zone(.outside, everywhere);
    try p.s.zone(.inside, r);
    try element(p.list, .over, 0);
    try p.list.box(r, .{
        .radius = 9,
        .exponent = curve,
        .fill = p.t.side,
        .border = .{ .width = 1, .color = p.t.dialogBorder() },
    }, shadow);
}

const deep: draw.canvas.Shadow = .{ .dy = 8, .blur = 24, .color = Color.black.withAlpha(shade_alpha) };
const light: draw.canvas.Shadow = .{ .dy = 2, .blur = 7, .color = Color.black.withAlpha(0.09) };

fn lineH(em: f32) f32 {
    return metrics.lineHeight(em, 1.3);
}

fn menuTop(m: *const Metrics) f32 {
    return if (m.parts.focus) 8 else m.bar_h - 2;
}

fn paintMenu(p: *const Pen, it: *const Over.Menu) !void {
    const m = p.m;
    const t = p.t;
    const em = m.small;
    const row_h = 2 * 0.48 * em + lineH(em);
    const n: f32 = @floatFromInt(it.items.len);
    const w: f32 = 240;
    const h = n * row_h + 10;
    const right = m.width - m.inset - w;
    // Where the click was, but all of it in the window.
    const box: Rect = if (it.at) |from|
        .{ .x = @max(@min(@round(from[0]), right), 0), .y = @max(@min(@round(from[1]), m.height - m.inset - h), 0), .w = w, .h = h }
    else
        .{ .x = right, .y = menuTop(m), .w = w, .h = h };
    try sheet(p, box, deep);
    for (it.items, 0..) |item, i| {
        const r: Rect = .{ .x = box.x + 5, .y = box.y + 5 + @as(f32, @floatFromInt(i)) * row_h, .w = w - 10, .h = row_h };
        const on = it.picked == i;
        try element(p.list, .item, i);
        if (on) try p.curved(r, 4, t.hover);
        _ = try p.put(regular, em, r.x + 0.9 * em, r.y, row_h, if (on) t.accent else t.text, item.name, null);
        const size = 0.93 * em;
        _ = try p.put(regular, size, r.right() - 0.9 * em - p.width(regular, size, item.hint), r.y, row_h, t.muted, item.hint, null);
        try p.s.zone(.{ .item = @intCast(i) }, r);
    }
}

const PickerRow = struct { r: Rect, x: f32, color: Color };

fn pickerRow(p: *const Pen, box: Rect, k: Over.Picker, i: usize) !PickerRow {
    const em = p.m.small;
    const h = 2 * 0.56 * em + lineH(em);
    const r: Rect = .{ .x = box.x + 5, .y = box.y + 5 + @as(f32, @floatFromInt(i)) * h, .w = box.w - 10, .h = h };
    try element(p.list, .item, i);
    if (k.picked == i) try p.curved(r, 4, p.t.hover);
    if (k.initial == i) try p.list.box(.{ .x = r.x, .y = r.y + 0.21 * h, .w = 2, .h = 0.58 * h }, .{ .radius = 1, .fill = p.t.accent }, null);
    try p.s.zone(.{ .item = @intCast(i) }, r);
    return .{ .r = r, .x = r.x + 0.9 * em, .color = if (k.initial == i) p.t.accent else p.t.text };
}

fn pickerHeight(em: f32, n: usize) f32 {
    return 10 + @as(f32, @floatFromInt(n)) * (2 * 0.56 * em + lineH(em));
}

fn paintThemes(p: *const Pen, k: Over.Picker, all: []const *const Theme) !void {
    const m = p.m;
    const em = m.small;
    const w = @min(240, 0.94 * m.width);
    const box: Rect = .{ .x = m.width - m.inset - w, .y = menuTop(m), .w = w, .h = pickerHeight(em, all.len) };
    try sheet(p, box, light);
    for (all, 0..) |t, i| {
        const row = try pickerRow(p, box, k, i);
        _ = try p.put(regular, em, row.x, row.r.y, row.r.h, row.color, if (i == 0) theme_mod.follows_name else t.name, null);
        const colors = [_]Color{ t.accent, t.pink, t.aqua, t.blue };
        const sw = 0.55 * em;
        const sh = 0.8 * em;
        var x = row.r.right() - 0.8 * em - 4 * sw - 6;
        for (colors) |c| {
            try p.list.box(.{ .x = x, .y = row.r.y + (row.r.h - sh) / 2, .w = sw, .h = sh }, .{ .radius = 1, .fill = c }, null);
            x += sw + 2;
        }
    }
}

fn paintFonts(p: *const Pen, k: Over.Picker) !void {
    const m = p.m;
    const em = m.small;
    const w = std.math.clamp(14 * em, 165, 220);
    const h = pickerHeight(em, Family.count);
    const focus = m.parts.focus;
    const right: f32 = if (focus) 8 else if (m.width <= metrics.narrow) 6 else std.math.clamp(0.16 * m.width, 6, 11 * em);
    const box: Rect = .{ .x = m.width - right - w, .y = m.height - (if (focus) 8 else m.footer_h) - h, .w = w, .h = h };
    try sheet(p, box, light);
    for (std.enums.values(Family), 0..) |f, i| {
        const row = try pickerRow(p, box, k, i);
        _ = try p.put(f.face(.regular), 1.08 * em, row.x, row.r.y, row.r.h, row.color, f.name(), null);
    }
}

fn paintNewNotes(p: *const Pen, k: *const Over.NewNotes) !void {
    const m = p.m;
    const em = m.small;
    const w = @min(240, 0.94 * m.width);
    const head = lineH(em) + 0.9 * em;
    const names = [_][]const u8{ "Last used", ".md", ".txt" };
    const box: Rect = .{ .x = m.width - m.inset - w, .y = menuTop(m), .w = w, .h = head + pickerHeight(em, names.len) };
    try sheet(p, box, light);
    _ = try p.put(regular, em, box.x + 5 + 0.9 * em, box.y + 5, head, p.t.muted, "New notes are saved as", null);
    var rows = box;
    rows.y += head;
    for (names, 0..) |name, i| {
        const row = try pickerRow(p, rows, k.which, i);
        _ = try p.put(regular, em, row.x, row.r.y, row.r.h, row.color, name, null);
        if (i > 0) continue;
        const size = 0.93 * em;
        _ = try p.put(regular, size, row.r.right() - 0.9 * em - p.width(regular, size, k.last), row.r.y, row.r.h, p.t.muted, k.last, null);
    }
}

// ── Dialogs ──

fn shade(p: *const Pen) !void {
    try element(p.list, .over, 1);
    try p.list.box(.{ .x = 0, .y = 0, .w = p.m.width, .h = p.m.height }, .{ .fill = Color.black.withAlpha(shade_alpha) }, null);
}

/// A dialog's border and padding.
const dialog_pad: f32 = 1 + 6;

/// The reference's `#dialog`: `min(94%, 555px)` wide, 14% from the top, in the middle.
fn dialog(p: *const Pen, h: f32) !Rect {
    const w = dialogWidth(p.m);
    const r: Rect = .{ .x = @round((p.m.width - w) / 2), .y = @round(@min(0.14 * p.m.height, @max(p.m.height - h, 0))), .w = w, .h = h };
    try shade(p);
    try sheet(p, r, deep);
    return r;
}

/// What a dialog says, on as many lines as it takes.
const Words = struct {
    buf: [6][]const u8,
    n: usize,

    fn init(p: *const Pen, words: []const u8) Words {
        var w: Words = .{ .buf = undefined, .n = 0 };
        w.n = text.wrap(p.s.fonts, .{ .face = regular, .size = p.m.small }, words, width(p.m), &w.buf);
        return w;
    }

    fn width(m: *const Metrics) f32 {
        return @max(dialogWidth(m) - 2 * (dialog_pad + m.small), 1);
    }

    fn lines(w: *const Words) f32 {
        return @floatFromInt(w.n);
    }

    fn put(w: *const Words, p: *const Pen, x: f32, y: f32, line_h: f32) !void {
        for (w.buf[0..w.n], 0..) |line, i|
            _ = try text.addText(p.list, p.s.fonts, .{ .face = regular, .size = p.m.small }, x, y + @as(f32, @floatFromInt(i)) * line_h, p.t.muted, line, width(p.m));
    }
};

fn dialogWidth(m: *const Metrics) f32 {
    return @min(0.94 * m.width, 555);
}

/// Text with buttons under it.
fn paintQuestion(p: *const Pen, q: *const Over.Question) !void {
    const t = p.t;
    const em = p.m.small;
    const text_h = 1.3 * em;
    const row_h = 2 * 0.48 * em + text_h;
    const pad = dialog_pad;
    const title: Words = .init(p, q.title);
    const title_h = 2 * em + text_h * title.lines();
    const box = try dialog(p, 2 * pad + title_h + @as(f32, @floatFromInt(q.labels.len)) * row_h);
    try title.put(p, box.x + pad + em, box.y + pad + em, text_h);
    for (q.labels, 0..) |label, i| {
        const r: Rect = .{ .x = box.x + pad, .y = box.y + pad + title_h + @as(f32, @floatFromInt(i)) * row_h, .w = box.w - 2 * pad, .h = row_h };
        try element(p.list, .item, i);
        const on = q.picked == i;
        if (on) try p.list.box(r, .{ .radius = 4, .exponent = draw.circle_exponent, .fill = t.sel }, null);
        _ = try p.put(regular, em, r.x + 0.9 * em, r.y, r.h, if (on) t.accent else t.text, label, null);
        var buf: [12]u8 = undefined;
        const hint = std.fmt.bufPrint(&buf, "{c}{s}", .{ std.ascii.toLower(label[0]), if (i + 1 == q.labels.len) "  Esc" else if (q.careful == i) "  Enter" else "" }) catch unreachable;
        const size = 0.93 * em;
        _ = try p.put(regular, size, r.right() - 0.9 * em - p.width(regular, size, hint), r.y, r.h, t.muted, hint, null);
        try p.s.zone(.{ .item = @intCast(i) }, r);
    }
}

fn paintHelp(p: *const Pen, all: []const [2][]const u8) !void {
    const t = p.t;
    const em = p.m.small;
    // The reference's lines are 2em; a low window gets closer ones, so that all of them fit.
    const n: f32 = @floatFromInt(all.len + 1);
    const line_h = @min(2 * em, (0.9 * p.m.height - 28) / n);
    const box = try dialog(p, 28 + n * line_h);
    const x = box.x + 26;
    const right = box.right() - 26;
    var y = box.y + 14;
    const w = try p.put(bold, em, x, y, line_h, t.accent, "Folio", null);
    _ = try p.put(regular, em, x + w, y, line_h, t.text, "  /  Keys & commands", null);
    for (all) |row| {
        y += line_h;
        const kw = p.width(bold, em, row[1]);
        _ = try p.put(regular, em, x, y, line_h, t.text, row[0], right - kw - em - x);
        _ = try p.put(bold, em, right - kw, y, line_h, t.accent, row[1], null);
    }
}

/// How high a list's lines are.
fn listRow(em: f32) f32 {
    return 2 * 0.48 * em + lineH(em);
}

/// How many lines of a list fit in the window, with one under them.
pub fn listRoom(m: *const Metrics) usize {
    const em = m.small;
    const room = 0.85 * m.height - 2 * dialog_pad - labelH(em) - 4;
    return @intFromFloat(@max(@floor(room / listRow(em)) - 1, 1));
}

/// The line one types in, and the one under it.
fn labelH(em: f32) f32 {
    return 2 * 0.5 * em + metrics.lineHeight(em, 1.56) + 0.5 * em + 1;
}

/// A line to type in, and what it finds under it.
fn paintList(p: *const Pen, l: *const Over.List) !void {
    const t = p.t;
    const em = p.m.small;
    const pad = dialog_pad;
    const row_h = listRow(em);
    const room = listRoom(p.m);
    const shown = @min(l.rows.len - l.first, room);
    const note: Words = .init(p, l.note);
    const note_h = if (note.n > 0) 2 * em + lineH(em) * note.lines() else 0;
    const label_h = labelH(em);
    const list_h = if (shown > 0) 4 + @as(f32, @floatFromInt(shown)) * row_h else 0;
    const foot_h = if (l.foot.len > 0) row_h else 0;
    const box = try dialog(p, 2 * pad + label_h + note_h + list_h + foot_h);
    {
        try element(p.list, .field, 0);
        const h = label_h - 0.5 * em - 1;
        const y = box.y + pad;
        const x = box.x + pad + 1.1 * em;
        const icon_w = icon_em * em;
        try p.icon(.right, x, y, h, icon_w, t.accent);
        const tx = x + icon_w + 0.5 * em + 0.35 * em;
        var right = box.right() - pad;
        if (l.choices.len > 0) {
            var i = l.choices.len;
            while (i > 0) {
                i -= 1;
                const cw = p.width(regular, em, l.choices[i]) + 1.8 * em;
                right -= cw;
                const r: Rect = .{ .x = right, .y = y, .w = cw, .h = h };
                try element(p.list, .item, i);
                const on = l.chosen == i;
                if (on) try p.list.box(.{ .x = r.x + 0.15 * em, .y = y + (h - 1.1 * em) / 2, .w = 2, .h = 1.1 * em }, .{ .radius = 1, .fill = t.accent }, null);
                _ = try p.put(regular, em, r.x + 0.9 * em, y, h, if (on) t.accent else if (p.hot(.{ .item = @intCast(i) })) t.text else t.muted, l.choices[i], null);
                try p.s.zone(.{ .item = @intCast(i) }, r);
            }
            try element(p.list, .field, 1);
        }
        const w = right - (if (l.choices.len > 0) 0.8 * em else 1.45 * em) - tx;
        try p.list.box(.{ .x = box.x + pad, .y = y + h + 0.5 * em, .w = box.w - 2 * pad, .h = 1 }, .{ .fill = t.line }, null);
        const before = p.width(regular, em, l.text[0..l.caret]);
        // The caret stays in view, and the text moves only for that.
        const over = @max(@min(l.scroll.*, before, p.width(regular, em, l.text) - w + 1), before - w + 1, 0);
        l.scroll.* = over;
        p.s.field_drawn = tx - over;
        const field: Rect = .{ .x = tx, .y = y, .w = w + 1, .h = h };
        try p.list.pushClip(field);
        if (l.text.len == 0) {
            _ = try p.put(regular, em, tx, y, h, t.dim, l.placeholder, w);
        } else _ = try p.put(regular, em, tx - over, y, h, t.text, l.text, null);
        try p.list.box(.{ .x = @round(tx - over + before), .y = y + (h - 1.2 * em) / 2, .w = 1, .h = 1.2 * em }, .{ .fill = t.text }, null);
        try p.list.popClip();
        try p.s.zone(.field, field);
    }
    var y = box.y + pad + label_h;
    if (l.note.len > 0) {
        for (note.buf[0..note.n], 0..) |line, i| {
            const x = box.x + pad + em;
            const ly = y + em + @as(f32, @floatFromInt(i)) * lineH(em);
            const end = if (i + 1 == note.n and std.mem.endsWith(u8, l.note, line)) @min(l.note_end, line.len) else 0;
            const w = try p.put(regular, em, x, ly, lineH(em), t.muted, line[0 .. line.len - end], Words.width(p.m));
            if (end > 0) _ = try p.put(regular, em, x + w, ly, lineH(em), t.accent, line[line.len - end ..], null);
        }
        y += note_h;
    }
    y += 4;
    for (l.rows[l.first..][0..shown], l.first..) |*row, i| {
        defer y += row_h;
        const r: Rect = .{ .x = box.x + pad, .y = y, .w = box.w - 2 * pad, .h = row_h };
        const on = l.picked == i;
        try element(p.list, .item, i - l.first);
        if (on) try p.list.box(r, .{ .radius = 4, .exponent = draw.circle_exponent, .fill = t.sel }, null);
        const color = if (on) t.accent else t.text;
        var x = r.x + 0.9 * em;
        if (row.icon) |which| {
            const icon_w = icon_em * em;
            try p.icon(which, x, y, row_h, icon_w, switch (which) {
                .markdown => t.blue,
                .plain => t.aqua,
                else => t.accent,
            });
            x += icon_w + 0.65 * em;
        }
        const size = 0.93 * em;
        const hint_w = p.width(regular, size, row.hint);
        const end = r.right() - 0.9 * em - if (hint_w > 0) hint_w + em else 0;
        const gap = p.width(regular, em, "   ");
        // What was found in a note is what one looks for: a long path leaves it half of the line.
        const for_more = if (row.more.len > 0) @min(gap + p.width(regular, em, row.more), (end - x) / 2) else 0;
        x += try p.putPath(regular, em, x, y, row_h, color, row.name, end - x - for_more);
        if (row.more.len > 0 and end - x > 2 * gap) _ = try p.put(regular, em, x + gap, y, row_h, color, row.more, end - x - gap);
        _ = try p.put(regular, size, r.right() - 0.9 * em - hint_w, y, row_h, t.muted, row.hint, null);
        try p.s.zone(.{ .item = @intCast(i) }, r);
    }
    if (l.foot.len > 0) {
        try element(p.list, .field, 1);
        const size = 0.93 * em;
        _ = try p.put(regular, size, box.x + pad + 0.9 * em, y, row_h, t.muted, l.foot, box.w - 2 * (pad + 0.9 * em));
    }
}

// ── Tips ──

/// A few words about what the pointer rests on, under it, or over it at the bottom of the window.
fn paintTip(p: *const Pen) !void {
    const m = p.m;
    const about = p.s.drawingRect(p.scene.hover);
    if (about.w == 0) return;
    // A row says its name itself where there is room.
    if (p.scene.hover == .row and !p.s.row_cut) return;
    const size = 0.95 * m.small;
    const style: text.Style = .{ .face = regular, .size = size };
    var lines: [6][]const u8 = undefined;
    const n = text.wrap(p.s.fonts, style, p.scene.tip, @max(m.width - 8 - 1.4 * size, 1), &lines);
    const h = 2 * 0.4 * size + lineH(size) * @as(f32, @floatFromInt(n));
    var w: f32 = 0;
    for (lines[0..n]) |line| w = @max(w, @min(p.width(regular, size, line) + 1.4 * size, m.width - 8));
    const below = about.bottom() + 4 + h <= m.height;
    const r: Rect = .{
        .x = @round(std.math.clamp(about.x + (about.w - w) / 2, 4, @max(m.width - w - 4, 4))),
        .y = @round(if (below) about.bottom() + 4 else about.y - 4 - h),
        .w = w,
        .h = h,
    };
    try element(p.list, .tip, 0);
    try p.list.box(r, .{ .radius = 5, .exponent = curve, .fill = p.t.side, .border = .{ .width = 1, .color = p.t.dialogBorder() } }, light);
    for (lines[0..n], 0..) |line, i|
        _ = try p.put(regular, size, r.x + 0.7 * size, r.y + 0.4 * size + @as(f32, @floatFromInt(i)) * lineH(size), lineH(size), p.t.text, line, w - 1.4 * size + 0.5);
}
