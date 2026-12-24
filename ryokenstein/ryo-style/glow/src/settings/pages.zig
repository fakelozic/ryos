//! What there is to choose: every page, its groups and its rows, as plain data. The view draws them, the
//! search looks through them, and the tests press them.
//!
//! A row may be grey and stay where it is (`off`): it hangs under the switch that wakes it (`sub`). One that
//! isn't there now (`gone`) is still found by the search, which points to that switch.

const std = @import("std");
const kit = @import("../kit.zig");
const prefs = @import("../prefs.zig");
const internet = @import("../internet.zig");
const sound = @import("../sound.zig");
const files = @import("files.zig");
const screens = @import("screens.zig");
const walls = @import("walls.zig");
const fonts = @import("../fonts.zig");
const Families = @import("families.zig").Families;
const state = @import("state.zig");
const Settings = state.Settings;
const Id = state.Id;
const Allocator = std.mem.Allocator;

pub const Page = enum { look, effects, type, panel, tray, wins, apps, startup, net, wired, wireless, bt, sound, screen, power, bell, clip, keys, shortcuts, mouse, time, info };

pub fn title(p: Page) []const u8 {
    return switch (p) {
        .look => "Appearance",
        .effects => "Motion",
        .type => "Text & icons",
        .panel => "Panel",
        .tray => "Background apps",
        .wins => "Windows",
        .apps => "Apps",
        .startup => "Open at login",
        .net => "Network",
        .wired => "Ethernet",
        .wireless => "Wi-Fi",
        .bt => "Bluetooth",
        .sound => "Sound",
        .screen => "Displays",
        .power => "Power",
        .bell => "Notifications",
        .clip => "Clipboard",
        .keys => "Keyboard",
        .shortcuts => "Keyboard shortcuts",
        .mouse => "Mouse & Touchpad",
        .time => "Time",
        .info => "About",
    };
}
pub fn sign(p: Page) kit.Sign {
    return switch (p) {
        .look => .look,
        .effects => .gear,
        .type => .words,
        .panel => .panel,
        .tray, .apps, .startup => .apps,
        .wins => .windows,
        .net, .wired => .net,
        .wireless => .wifi,
        .bt => .bluetooth,
        .sound => .sound,
        .screen => .screen,
        .power => .battery,
        .bell => .bell,
        .clip => .clipboard,
        .keys, .shortcuts => .keyboard,
        .mouse => .mouse,
        .time => .time,
        .info => .info,
    };
}
pub fn parent(p: Page) ?Page {
    return switch (p) {
        .effects, .type => .look,
        .tray => .panel,
        .startup => .apps,
        .wired, .wireless => .net,
        .shortcuts => .keys,
        else => null,
    };
}
/// The list at the left. A line lies before some.
pub const list = [_]struct { page: Page, line: bool = false }{
    .{ .page = .look },              .{ .page = .panel },
    .{ .page = .wins },              .{ .page = .apps },
    .{ .page = .net, .line = true }, .{ .page = .bt },
    .{ .page = .sound },             .{ .page = .screen },
    .{ .page = .power },             .{ .page = .bell, .line = true },
    .{ .page = .clip },              .{ .page = .keys },
    .{ .page = .mouse },             .{ .page = .time, .line = true },
    .{ .page = .info },
};
/// Whether this PC, as it is now, has anything on it.
pub fn there(s: *const Settings, p: Page) bool {
    return switch (parent(p) orelse p) {
        .bt => s.bus.there(),
        else => p != .tray or s.heard.tray.len > 0,
    };
}

pub const What = enum {
    // Appearance
    mode,
    color,
    windows,
    wall,
    plain,
    motion,
    open,
    demo,
    icons,
    font,
    mono,
    text_size,
    add,
    remove,
    large,
    all,
    undo,
    // Panel
    side,
    dock_show,
    dock_size,
    dock_grow,
    ground,
    memory,
    memory_as,
    date,
    seconds,
    twelve,
    keep,
    // Windows and apps
    place,
    forget,
    focus,
    snap,
    spaces_on,
    spaces,
    launcher,
    web,
    files,
    pics,
    film,
    write,
    term,
    starts,
    // Network
    radio,
    dns,
    metered,
    known,
    network,
    bluetooth,
    device,
    find,
    // Sound and displays
    out_device,
    in_device,
    out,
    in,
    volume,
    loud,
    monitor,
    size,
    rate,
    scale,
    brightness,
    power,
    dark,
    sleep,
    button,
    // Notifications and the clipboard
    quiet,
    group,
    words,
    stay,
    corner,
    note,
    mute,
    clip_on,
    clip_most,
    clip_pictures,
    clip_stay,
    clip_secrets,
    clip_clear,
    // Keyboard and mouse
    layout,
    delay,
    repeat,
    trying,
    keys,
    reset_keys,
    main,
    pointer,
    speed,
    constant,
    double,
    wheel,
    natural,
    tap,
    typing,
    // Time and about
    zone,
    name,
    value,
    // The window's own
    jump,
    hush,
    search,
    nav,
    back,
    forward,
    clear,
    crumb,
    minimize,
    maximize,
    close,
    yes,
    no,
    before,
    after,
    done,
};

pub const Kind = union(enum) {
    toggle: bool,
    /// Beside each other. The first page has some with pictures.
    choice: struct { names: []const []const u8, now: ?usize, style: enum { plain, colors } = .plain },
    /// One of many, in a list that opens.
    select: struct { names: []const []const u8, now: ?usize },
    range: struct { low: f32, high: f32, step: f32 = 1, now: f32, unit: []const u8 = "%", zero: ?[]const u8 = null },
    /// How loud something is.
    volume: struct { now: u16, most: u16, muted: bool, mic: bool = false },
    button: struct { words: []const u8, ready: bool = true },
    value: []const u8,
    jump: struct { page: Page, value: []const u8 = "", good: bool = false },
    head,
    field: struct { words: []const u8, hint: []const u8 = "" },
    count: struct { now: u8 },
    keys: []const u8,
    /// How well it is heard, 1 to 4, and what can be done.
    network: struct { bars: u8, words: []const u8 },
    walls,
    /// Two or three small pictures to choose from. `corner`: with a button that sends a message there.
    minis: struct { names: []const []const u8, now: usize, of: enum { mode, side, place, corner } },
    monitors,
    brand,
    /// Some words, as they look now.
    sample,
    note: []const u8,
};

pub const Row = struct {
    label: []const u8,
    id: Id,
    kind: Kind,
    help: []const u8 = "",
    /// Other words it is found by.
    words: []const u8 = "",
    /// Its name where it stands alone, among what was found.
    full: ?[]const u8 = null,
    sub: bool = false,
    off: bool = false,
    gone: bool = false,
    sign: ?kit.Sign = null,
    /// An app: its picture stands before the name.
    app: ?struct { icon: []const u8, name: []const u8 } = null,

    pub fn alone(r: *const Row) []const u8 {
        return r.full orelse r.label;
    }
};

pub const Group = struct {
    name: []const u8 = "",
    rows: []const Row,
    /// How far under the one before.
    gap: f32 = 24,
    /// Its rows are lower: only what the first page ends with.
    low: bool = false,
};

pub const speeds = [_]u16{ 0, 220, 130, 70 };
const speed_names = [_][]const u8{ "Off", "Slow", "Normal", "Fast" };

pub const shortcuts = [_]struct { field: []const u8, title: []const u8 }{
    .{ .field = "search", .title = "Open search" },
    .{ .field = "clipboard", .title = "Clipboard history" },
    .{ .field = "capture", .title = "Take a screenshot" },
    .{ .field = "desktop", .title = "Show desktop" },
    .{ .field = "settings", .title = "Open Settings" },
};

fn nearest(all: []const u16, v: u16) usize {
    var best: usize = 0;
    for (all, 0..) |a, i| if (@abs(@as(i32, a) - v) < @abs(@as(i32, all[best]) - v)) {
        best = i;
    };
    return best;
}
/// After how many minutes, to choose from. 0: never.
pub const darks = [_]u16{ 1, 2, 5, 10, 15, 30, 60, 0 };
pub const sleeps = [_]u16{ 5, 10, 15, 30, 60, 120, 0 };

fn minutes(m: *Maker, label: []const u8, what: What, all: []const u16, now: u16, help: []const u8, words: []const u8) !void {
    const names = try m.a.alloc([]const u8, all.len);
    var is: ?usize = null;
    for (names, all, 0..) |*o, n, i| {
        o.* = switch (n) {
            0 => "Never",
            1 => "After 1 minute",
            60 => "After 1 hour",
            120 => "After 2 hours",
            else => try std.fmt.allocPrint(m.a, "After {d} minutes", .{n}),
        };
        if (n == now) is = i;
    }
    try m.row(.{ .label = label, .id = .{ .what = what }, .kind = .{ .select = .{ .names = names, .now = is } }, .help = help, .words = words });
}

fn at(v: anytype) usize {
    return @backingInt(v);
}

const Maker = struct {
    a: Allocator,
    groups: std.ArrayList(Group) = .empty,
    rows: std.ArrayList(Row) = .empty,
    /// What the rows since then belong to.
    name: []const u8 = "",
    gap: f32 = 24,
    low: bool = false,

    fn group(m: *Maker, name: []const u8) !void {
        try m.close();
        m.name = name;
    }
    fn close(m: *Maker) !void {
        if (m.rows.items.len > 0) try m.groups.append(m.a, .{ .name = m.name, .rows = try m.rows.toOwnedSlice(m.a), .gap = m.gap, .low = m.low });
        m.gap = 24;
        m.low = false;
    }
    fn row(m: *Maker, r: Row) !void {
        try m.rows.append(m.a, r);
    }
    fn toggle(m: *Maker, label: []const u8, what: What, on: bool, help: []const u8, words: []const u8) !void {
        try m.row(.{ .label = label, .id = .{ .what = what }, .kind = .{ .toggle = on }, .help = help, .words = words });
    }
    fn choice(m: *Maker, label: []const u8, what: What, names: []const []const u8, now: ?usize, words: []const u8) !void {
        try m.row(.{ .label = label, .id = .{ .what = what }, .kind = .{ .choice = .{ .names = names, .now = now } }, .words = words });
    }
    fn range(m: *Maker, label: []const u8, what: What, low: f32, high: f32, step: f32, now: f32, unit: []const u8, words: []const u8) !void {
        try m.row(.{ .label = label, .id = .{ .what = what }, .kind = .{ .range = .{ .low = low, .high = high, .step = step, .now = now, .unit = unit } }, .words = words });
    }
    fn jump(m: *Maker, label: []const u8, page: Page, value: []const u8, words: []const u8) !void {
        try m.row(.{ .label = label, .id = .{ .what = .jump, .n = at(page) }, .kind = .{ .jump = .{ .page = page, .value = value } }, .words = words, .sign = sign(page) });
    }
    fn fact(m: *Maker, label: []const u8, v: []const u8, words: []const u8) !void {
        if (v.len > 0) try m.row(.{ .label = label, .id = .{ .what = .value, .n = kit.hash(label) }, .kind = .{ .value = v }, .words = words });
    }
    fn button(m: *Maker, label: []const u8, what: What, words: []const u8, help: []const u8) !void {
        try m.row(.{ .label = label, .id = .{ .what = what }, .kind = .{ .button = .{ .words = words } }, .help = help });
    }
    /// The last row belongs to a switch above it.
    fn sub(m: *Maker, on: bool, full: ?[]const u8) void {
        const r = &m.rows.items[m.rows.items.len - 1];
        r.sub = true;
        r.off = !on;
        if (full) |f| r.full = f;
    }
    fn last(m: *Maker) *Row {
        return &m.rows.items[m.rows.items.len - 1];
    }
};

pub fn of(s: *Settings, a: Allocator, page: Page) ![]const Group {
    var maker: Maker = .{ .a = a };
    const m = &maker;
    const c = s.choices();
    const i = &s.app.internet;
    switch (page) {
        .look => {
            try m.group("Mode");
            try m.row(.{ .label = "Mode", .id = .{ .what = .mode }, .words = "theme style day night automatic system light dark", .kind = .{ .minis = .{ .names = &.{ "Light", "Dark", "Auto" }, .of = .mode, .now = switch (c.mode) {
                .light => 0,
                .dark => 1,
                .auto => 2,
            } } } });
            try m.group("");
            m.gap = 26;
            try m.row(.{ .label = "Colours", .id = .{ .what = .color }, .words = "accent palette color pair theme", .kind = .{ .choice = .{ .names = &.{ "Blue & orange", "Blue & pink", "Mint" }, .style = .colors, .now = at(c.color) } } });
            try m.group("");
            m.gap = 26;
            try m.row(.{ .label = "Wallpaper", .id = .{ .what = .wall }, .kind = .walls, .words = "background desktop image photo picture color custom import add preview gallery collection solid colour" });
            try m.group("");
            m.gap = 26;
            m.low = true;
            try m.choice("Windows and menus", .windows, &.{ "See-through", "Solid" }, at(c.windows), "transparency transparent translucent blur glass effects");
            try m.jump("Motion", .effects, speed_names[nearest(&speeds, c.motion)], "animations effects reduce");
            try m.jump("Text & icons", .type, fontNow(s), "font size typeface letters");
        },
        .effects => {
            try m.choice("Animation speed", .motion, &speed_names, nearest(&speeds, c.motion), "turn off animations reduce movement");
            try m.choice("Open windows", .open, &.{ "Smooth", "Quick", "Instant" }, at(c.open), "");
            try m.button("Preview animation", .demo, "Try it", "");
        },
        .type => {
            try m.row(.{ .label = "", .id = .{ .what = .value }, .kind = .sample });
            try m.group("");
            m.gap = 25;
            const f = &s.families;
            if (f.sans.len > 0) try m.row(.{ .label = "System font", .id = .{ .what = .font }, .words = "typeface family interface letters", .kind = .{ .select = .{ .names = f.sans, .now = Families.now(f.sans, c.text.font, &fonts.inter) } } });
            if (f.mono.len > 0) try m.row(.{ .label = "Monospace font", .id = .{ .what = .mono }, .help = "For the terminal, code and numbers.", .words = "typeface family fixed width code", .kind = .{ .select = .{ .names = f.mono, .now = Families.now(f.mono, c.text.mono, &fonts.mono) } } });
            try m.choice("Text size", .text_size, &size_names, at(c.text.size), "larger smaller bigger scale letters read");
            // The dock has a slider of its own for that.
            if (c.panel.side != .dock) try m.choice("Panel icons", .icons, &size_names, nearest(&icon_sizes, c.panel.icons), "size large small apps");
        },
        .panel => {
            try m.group("Position");
            try m.row(.{ .label = "Panel position", .id = .{ .what = .side }, .kind = .{ .minis = .{ .names = &.{ "Bar and dock", "Bottom", "Top" }, .now = at(c.panel.side), .of = .side } }, .words = "taskbar top bottom dock macos" });
            if (c.panel.side == .dock) {
                const k = &c.panel.dock;
                try m.group("Dock");
                try m.choice("Visibility", .dock_show, &.{ "Always", "Adaptive", "Hidden" }, at(k.show), "dock hide show auto-hide intelligent taskbar");
                m.last().help = switch (k.show) {
                    .always => "Windows end above it.",
                    .adaptive => "It slides away when a window needs its place. Move the mouse to the lower edge to bring it back.",
                    .hidden => "Move the mouse to the lower edge to bring it up.",
                };
                try m.range("Size", .dock_size, 28, 64, 2, @floatFromInt(k.size), " px", "dock icons bigger smaller");
                try m.range("Magnification", .dock_grow, 0, 100, 5, @floatFromInt(k.grow), "%", "dock icons zoom grow hover");
                m.last().kind.range.zero = "Off";
                m.last().help = "Icons grow under the mouse.";
            }
            try m.group("");
            try m.choice("Background", .ground, &.{ "Adaptive", "See-through", "Solid" }, at(c.panel.ground), "blur taskbar transparency translucent");
            m.last().help = "Adaptive: see-through, but solid while an app fills the screen.";
            try m.group("Panel widgets");
            try m.toggle("RAM", .memory, c.panel.memory != .off, "", "memory usage widget taskbar");
            try m.choice("Show as", .memory_as, &.{ "Meter", "Graph", "Number" }, @min(2, at(c.panel.memory_as)), "memory widget");
            m.sub(c.panel.memory != .off, "Show RAM as");
            try m.row(.{ .label = "Time", .id = .{ .what = .value }, .kind = .head });
            try m.toggle("Show date", .date, c.panel.date, "", "calendar clock time");
            m.sub(true, null);
            try m.toggle("Show seconds", .seconds, c.panel.seconds, "", "clock time");
            m.sub(true, null);
            try m.choice("Format", .twelve, &.{ "12-hour", "24-hour" }, @intFromBool(!c.panel.twelve), "clock am pm");
            m.sub(true, "Time format");
            if (s.heard.tray.len > 0) {
                try m.group("Background apps");
                var kept: usize = 0;
                for (s.heard.tray) |id| kept += @intFromBool(has(c.tray.keep, id));
                try m.jump("Visible icons", .tray, try a.print("{d} of {d}", .{ kept, s.heard.tray.len }), "tray hidden taskbar");
            }
        },
        .tray => {
            try m.group("Keep on the panel");
            for (s.heard.tray) |id| try app(s, m, .keep, id, has(c.tray.keep, id));
        },
        .wins => {
            try m.group("Open new windows");
            try m.row(.{ .label = "Window placement", .id = .{ .what = .place }, .kind = .{ .minis = .{ .names = &.{ "Last position", "Centred" }, .now = at(c.place), .of = .place } }, .words = "position placement center remember" });
            try m.group("");
            try m.button("Remembered positions", .forget, "Forget all", try a.print("{d} saved", .{s.places}));
            m.last().kind.button.ready = s.places > 0;
            m.last().words = "size location";
            try m.choice("Focus windows", .focus, &.{ "On click", "On hover" }, at(c.focus), "focus follows mouse pointer");
            try m.toggle("Snap to edges", .snap, c.snap, "Drag a window to either side of the screen to fill half of it.", "tile tiling");
            try m.group("Workspaces");
            try m.toggle("Use workspaces", .spaces_on, c.spaces.on, "", "virtual desktops turn off");
            try m.row(.{ .label = "How many", .id = .{ .what = .spaces }, .kind = .{ .count = .{ .now = c.spaces.count } }, .words = "number virtual desktops" });
            m.sub(c.spaces.on, "Number of workspaces");
        },
        .apps => {
            s.starts.look(s.app.env, &s.app.apps);
            s.defaults.look(s.app.env, &s.app.apps);
            try m.choice("Launcher layout", .launcher, &.{ "Grid", "List" }, at(c.launcher), "menu start");
            const n = s.starts.on.count();
            try m.jump("Open at login", .startup, try a.print("{d} app{s}", .{ n, if (n == 1) "" else "s" }), "autostart startup");
            try m.group("Default apps");
            const uses = [_]struct { files.Use, []const u8, []const u8 }{ .{ .web, "Web browser", "internet links" }, .{ .files, "Folders", "file manager" }, .{ .pics, "Photos", "images pictures" }, .{ .film, "Videos", "films movies" }, .{ .write, "Text files", "editor" }, .{ .term, "Terminal", "console" } };
            for (uses) |u| {
                const can = s.defaults.can.get(u[0]);
                if (can.len == 0) continue;
                const names = try a.alloc([]const u8, can.len);
                for (names, can) |*o, x| o.* = x.name;
                try m.row(.{ .label = u[1], .words = u[2], .id = .{ .what = std.meta.stringToEnum(What, @tagName(u[0])).? }, .kind = .{ .select = .{ .names = names, .now = s.defaults.now.get(u[0]) } } });
            }
        },
        .startup => {
            s.starts.look(s.app.env, &s.app.apps);
            try m.group("Start these apps when you log in");
            for (s.app.apps.all[0..s.app.apps.shown]) |*x| try app(s, m, .starts, x.id, s.starts.on.contains(x.id));
        },
        .net => {
            const link = &i.net.link;
            if (link.way == .wired or link.way == .other) {
                try m.row(.{ .label = if (link.way == .wired) "Ethernet" else "Connection", .id = .{ .what = .jump, .n = at(Page.wired) }, .sign = .net, .help = try speed(a, link.speed), .words = "wired internet ip gateway", .kind = .{ .jump = .{ .page = .wired, .value = "Connected", .good = true } } });
            } else if (link.way == .wifi) {
                try m.row(.{ .label = "Connection details", .id = .{ .what = .jump, .n = at(Page.wired) }, .sign = .net, .words = "internet ip gateway", .kind = .{ .jump = .{ .page = .wired, .value = "Connected", .good = true } } });
            } else try m.row(.{ .label = "Internet", .id = .{ .what = .value }, .kind = .{ .value = "Not connected" }, .words = "ethernet wired" });
            if (i.radio) |on| {
                try m.toggle("Wi-Fi", .radio, on, "", "wireless wifi networks internet");
                try m.jump("Choose a network", .wireless, for (i.spots[0..i.count]) |*q| {
                    if (q.on) break q.name.slice();
                } else "Not connected", "wifi wireless");
                m.sub(on, null);
            }
            if (i.dns) |d| {
                try m.group("Connection settings");
                try m.row(.{ .label = "DNS provider", .id = .{ .what = .dns }, .words = "nameserver address", .kind = .{ .select = .{ .names = if (d == .own) &dns_names else dns_names[0..4], .now = at(d) } } });
            }
        },
        .wired => {
            const n = &i.net;
            try m.group("Connection details");
            try m.fact("IPv4 address", n.link.here.slice(), "ip");
            try m.fact("Router", n.link.router.slice(), "gateway");
            try m.fact("Link speed", try speed(a, n.link.speed), "");
            try m.fact("Received", try bytes(a, n.total[0]), "traffic");
            try m.fact("Sent", try bytes(a, n.total[1]), "traffic");
            if (n.link.way == .none) try m.row(.{ .label = "", .id = .{ .what = .value }, .kind = .{ .note = "There is no connection." } });
            if (s.net.metered) |on| {
                try m.group("");
                try m.toggle("Metered connection", .metered, on, "Asks apps to download less on this network.", "");
            }
        },
        .wireless => if (i.radio) |on| {
            try m.toggle("Wi-Fi", .radio, on, "", "");
            if (s.net.known) |k| try m.toggle("Join known networks", .known, k, "", "");
            try m.group("Available networks");
            if (on) for (i.spots[0..i.count]) |*q| {
                const joins = std.mem.eql(u8, i.joining.slice(), q.name.slice());
                try m.row(.{ .label = q.name.slice(), .id = .{ .what = .network, .n = kit.hash(q.name.slice()) }, .help = if (joins) "Connecting…" else if (q.on) "Connected" else if (q.open) "Open network" else "Secured", .kind = .{ .network = .{ .bars = q.bars, .words = if (q.on) "Disconnect" else "Connect" } } });
            };
            if (on and i.count == 0) try m.row(.{ .label = "", .id = .{ .what = .value }, .kind = .{ .note = "Looking for networks…" } });
        },
        .bt => if (s.bus.there()) {
            const b = &s.bus;
            try m.toggle("Bluetooth", .bluetooth, b.on, "Allow nearby devices to connect to this computer.", "pair wireless headphones");
            try m.group("My devices");
            for (b.devices[0..b.count]) |*d| if (d.paired or d.connected) try device(m, b.on, d);
            try m.group(if (b.finding != 0) "Nearby devices" else "");
            if (b.finding != 0) for (b.devices[0..b.count]) |*d| if (!d.paired and !d.connected and b.shown(d)) try device(m, b.on, d);
            try m.button(if (b.finding != 0) "Looking for devices…" else "Nearby devices", .find, "Find devices", "");
            m.last().off = !b.on;
            m.last().kind.button.ready = b.finding == 0;
            m.last().words = "pair new";
        },
        .sound => {
            const n = &s.app.sound.now;
            try sounds(m, n, .out, "Output", "Output device", "speaker playback");
            if (n.chosen(.out)) |o| try volume(m, "Volume", .out, o, if (c.loud) 150 else 100, "speaker mute");
            if (n.many(.out) == 0) try m.row(.{ .label = "", .id = .{ .what = .value }, .kind = .{ .note = "Nothing to hear sound with was found." } });
            try m.toggle("Allow volume above 100%", .loud, c.loud, "Higher levels can distort the sound.", "");
            if (n.many(.in) > 0) {
                try sounds(m, n, .in, "Input", "Input device", "record microphone");
                if (n.chosen(.in)) |o| try volume(m, "Microphone", .in, o, 100, "");
            }
            if (n.many(.app) > 0) {
                try m.group("Volume by app");
                for (n.slice()) |*o| if (o.kind == .app) {
                    const x = s.app.apps.owner(o.id.slice()) orelse s.app.apps.owner(o.name.slice());
                    const name = if (x) |q| q.name else o.name.slice();
                    try volume(m, name, .volume, o, 100, "");
                    m.last().id.n = o.key;
                    m.last().app = .{ .icon = if (x) |q| q.icon else o.id.slice(), .name = name };
                };
            }
        },
        .screen => {
            try m.row(.{ .label = "Displays", .id = .{ .what = .monitor }, .kind = .monitors, .words = "monitor external screen" });
            if (s.screenNow()) |o| {
                const d = s.displayNow().?;
                const mode = o.mode(&d);
                try m.group("");
                const sizes = o.sizes(a);
                const names = try a.alloc([]const u8, sizes.len);
                var now: ?usize = null;
                for (names, sizes, 0..) |*q, z, k| {
                    q.* = screens.dots(a, z);
                    if (z[0] == mode.width and z[1] == mode.height) now = k;
                }
                try m.row(.{ .label = "Resolution", .id = .{ .what = .size }, .words = "display picture size", .kind = .{ .select = .{ .names = names, .now = now } } });
                const rates = o.rates(a, .{ mode.width, mode.height });
                const words = try a.alloc([]const u8, rates.len);
                now = null;
                for (words, rates, 0..) |*q, r, k| {
                    q.* = screens.hertz(a, r, rates);
                    if (r == mode.rate) now = k;
                }
                try m.row(.{ .label = "Refresh rate", .id = .{ .what = .rate }, .words = "Hz frequency frames per second", .kind = .{ .select = .{ .names = words, .now = now } } });
                try m.choice("Scale", .scale, &.{ "100%", "125%", "150%", "175%", "200%" }, (d.scale - 100) / 25, "display size dpi");
                try m.range("Brightness", .brightness, 10, 100, 1, @floatFromInt(d.brightness), "%", "");
            }
        },
        .power => {
            if (s.bus.mode) |mode| {
                const names = [_][]const u8{ "Power saver", "Balanced", "Performance" };
                try m.row(.{ .label = "Power mode", .id = .{ .what = .power }, .words = "battery cpu energy profile", .kind = .{ .select = .{ .names = try a.dupe([]const u8, names[0..if (s.bus.fast) 3 else 2]), .now = at(mode) } } });
            }
            try m.group("When you are away");
            try minutes(m, "Turn off the screen", .dark, &darks, c.rest.dark, "The screen stays on while a video plays.", "display black idle dim timeout");
            try minutes(m, "Sleep", .sleep, &sleeps, c.rest.sleep, "The computer stays awake while music or a video plays.", "suspend standby idle");
            try m.group("");
            try m.choice("Power button", .button, &.{ "Sleep", "Shut down", "Nothing" }, at(c.rest.button), "press computer off suspend");
        },
        .bell => {
            const n = &c.notify;
            try m.toggle("Do not disturb", .quiet, n.quiet, "Save notifications in the list without showing banners.", "quiet silence dnd mute");
            try m.toggle("Group by app", .group, n.group, "", "stack");
            try m.toggle("Show message previews", .words, n.words, "When off, only the sender is shown.", "text words privacy");
            try m.choice("Banner duration", .stay, &.{ "4 s", "6 s", "10 s" }, switch (n.stay) {
                4 => 0,
                6 => 1,
                else => 2,
            }, "popup timeout");
            const top = if (n.place) |w| w == .top_right else c.panel.side != .bottom;
            try m.group("");
            try m.row(.{ .label = "Position", .id = .{ .what = .corner }, .kind = .{ .minis = .{ .names = &.{ "Bottom right", "Top right" }, .now = @intFromBool(top), .of = .corner } }, .words = "banner corner place where top bottom preview test notification" });
            try m.group("Allow banners from");
            for (s.heard.notify) |id| try app(s, m, .mute, id, !has(n.muted, id));
        },
        .clip => {
            const q = &c.clip;
            try m.toggle("Clipboard history", .clip_on, q.on, "Keep a list of items you copy.", "");
            try m.choice("Number of items", .clip_most, &.{ "50", "100", "500" }, switch (q.most) {
                50 => 0,
                100 => 1,
                else => 2,
            }, "history limit");
            m.sub(q.on, null);
            try m.toggle("Include images", .clip_pictures, q.pictures, "", "screenshots pictures");
            m.sub(q.on, null);
            try m.toggle("Keep after a restart", .clip_stay, q.stay, "", "");
            m.sub(q.on, null);
            try m.toggle("Exclude passwords", .clip_secrets, !q.secrets, "Skip items marked as sensitive by the source app.", "secrets");
            m.sub(q.on, null);
            try m.group("");
            try m.button("Clear clipboard and history", .clip_clear, "Clear…", try a.print("{d} item{s}", .{ s.copies, if (s.copies == 1) "" else "s" }));
            m.last().kind.button.ready = s.copies > 0;
            m.last().words = "delete copied";
        },
        .keys => {
            const k = &c.keyboard;
            const all = s.layoutsNow();
            const names = try a.alloc([]const u8, all.len);
            var now: ?usize = null;
            for (names, all, 0..) |*o, l, n| {
                o.* = l.title;
                if (std.mem.eql(u8, l.name, k.layout)) now = n;
            }
            try m.row(.{ .label = "Layout", .id = .{ .what = .layout }, .words = "language input", .kind = .{ .select = .{ .names = names, .now = now } } });
            try m.jump("Keyboard shortcuts", .shortcuts, "", "hotkeys bindings");
            try m.group("Key repeat");
            try m.range("Delay before repeat", .delay, 150, 600, 10, @floatFromInt(k.delay), " ms", "typing hold");
            try m.range("Repeats per second", .repeat, 10, 60, 1, @floatFromInt(k.rate), "", "typing speed");
            try m.row(.{ .label = "Try it", .id = .{ .what = .trying }, .kind = .{ .field = .{ .words = "", .hint = "Hold a key here" } }, .words = "test" });
        },
        .shortcuts => {
            inline for (shortcuts, 0..) |q, n| {
                const now = @field(c.keys, q.field);
                try m.row(.{ .label = q.title, .id = .{ .what = .keys, .n = n }, .kind = .{ .keys = now }, .words = try a.print("binding keys hotkey {s}", .{now}) });
            }
            try m.group("");
            try m.button("Restore default shortcuts", .reset_keys, "Reset…", "");
            m.last().kind.button.ready = !prefs.same(prefs.Prefs.Keys, c.keys, .{});
        },
        .mouse => {
            const q = &c.mouse;
            try m.group("Mouse");
            try m.choice("Primary button", .main, &.{ "Left", "Right" }, at(q.main), "left handed switch");
            try m.choice("Pointer colour", .pointer, &.{ "White", "Black" }, at(q.pointer), "cursor arrow theme color");
            try m.range("Pointer speed", .speed, 0, 100, 1, @floatFromInt(q.speed), "%", "sensitivity cursor dpi");
            try m.toggle("Constant pointer speed", .constant, q.constant, "Turn off acceleration for more precise movements.", "");
            try m.range("Double-click interval", .double, 200, 800, 50, @floatFromInt(q.double), " ms", "");
            try m.range("Scroll speed", .wheel, 0, 100, 1, @floatFromInt(q.scroll), "%", "");
            try m.toggle("Natural scrolling", .natural, q.natural, "", "reverse wheel direction");
            try m.group("Touchpad");
            try m.toggle("Tap to click", .tap, c.touchpad.tap, "", "trackpad");
            try m.toggle("Disable while typing", .typing, c.touchpad.typing, "", "trackpad accidental palm");
        },
        .time => {
            try m.group("Clock");
            try m.choice("Time format", .twelve, &.{ "12-hour", "24-hour" }, @intFromBool(!c.panel.twelve), "am pm");
            const all = s.zonesNow();
            const names = try a.alloc([]const u8, all.len);
            var now: ?usize = null;
            for (names, all, 0..) |*o, z, n| {
                o.* = files.town(a, z);
                if (std.mem.eql(u8, z, s.zone.slice())) now = n;
            }
            try m.row(.{ .label = "Time zone", .id = .{ .what = .zone }, .words = "clock region city", .kind = .{ .select = .{ .names = names, .now = now } } });
        },
        .info => {
            if (s.app.live) s.pc.look(s.app.gpa, s.app.env);
            const p = &s.pc;
            try m.row(.{ .label = "RyOS", .id = .{ .what = .value }, .kind = .brand });
            try m.group("Device");
            try m.row(.{ .label = "Device name", .id = .{ .what = .name }, .kind = .{ .field = .{ .words = p.name.slice() } }, .words = "hostname computer" });
            try m.fact("Processor", p.processor.slice(), "cpu");
            try m.fact("Memory", p.memory.slice(), "ram");
            try m.fact("Graphics", p.graphics.slice(), "gpu");
            try m.fact("Storage", p.storage.slice(), "disk space");
            try m.group("System");
            try m.fact("Desktop", "Ryokenstein", "ryo-cage ryo-style");
            try m.fact("Session", "Wayland", "");
            try m.fact("Architecture", p.kind.slice(), "");
        },
    }
    try m.close();
    return m.groups.items;
}

const icon_sizes = [_]u16{ 20, 24, 28 };
const size_names = [_][]const u8{ "Small", "Default", "Large" };
/// The font that is really used.
fn fontNow(s: *const Settings) []const u8 {
    const f = &s.families;
    const name = s.choices().text.font;
    return f.sans[Families.now(f.sans, name, &fonts.inter) orelse return name];
}
const dns_names = [_][]const u8{ "Automatic", "Cloudflare", "Google", "Quad9", "Custom" };

pub fn has(all: []const []const u8, id: []const u8) bool {
    for (all) |o| if (std.mem.eql(u8, o, id)) return true;
    return false;
}

fn app(s: *const Settings, m: *Maker, what: What, id: []const u8, on: bool) !void {
    const x = s.app.apps.owner(id);
    const name = if (x) |q| q.name else id;
    try m.row(.{ .label = name, .id = .{ .what = what, .n = kit.hash(id) }, .kind = .{ .toggle = on }, .app = .{ .icon = if (x) |q| q.icon else id, .name = name } });
}
fn device(m: *Maker, on: bool, d: *const @import("bus.zig").Device) !void {
    const name = if (d.name.len > 0) d.name.slice() else "Unnamed device";
    const help = if (d.busy) (if (d.connected) "Disconnecting…" else "Connecting…") else if (d.connected) "Connected" else if (d.paired) "Paired" else "New";
    try m.row(.{ .label = name, .id = .{ .what = .device, .n = kit.hash(d.path.slice()) }, .help = help, .off = !on, .kind = .{ .button = .{ .words = if (d.connected) "Disconnect" else if (d.paired) "Connect" else "Pair", .ready = !d.busy } } });
}
fn sounds(m: *Maker, n: *sound.State, kind: sound.Kind, group: []const u8, label: []const u8, words: []const u8) !void {
    try m.group(group);
    const names = try m.a.alloc([]const u8, n.many(kind));
    if (names.len == 0) return;
    var k: usize = 0;
    var now: ?usize = null;
    for (n.slice()) |*o| if (o.kind == kind) {
        names[k] = o.name.slice();
        if (o.chosen) now = k;
        k += 1;
    };
    try m.row(.{ .label = label, .id = .{ .what = if (kind == .out) .out_device else .in_device }, .words = words, .kind = .{ .select = .{ .names = names, .now = now } } });
}
fn volume(m: *Maker, label: []const u8, what: What, o: *const sound.One, most: u16, words: []const u8) !void {
    try m.row(.{ .label = label, .id = .{ .what = what }, .words = words, .kind = .{ .volume = .{ .now = o.volume, .most = most, .muted = sound.quiet(o), .mic = o.kind == .in } } });
}

/// "2.5 Gbit/s".
fn speed(a: Allocator, mbit: u32) ![]const u8 {
    if (mbit == 0) return "";
    if (mbit < 1000) return a.print("{d} Mbit/s", .{mbit});
    return if (mbit % 1000 == 0) a.print("{d} Gbit/s", .{mbit / 1000}) else a.print("{d}.{d} Gbit/s", .{ mbit / 1000, mbit % 1000 / 100 });
}
fn bytes(a: Allocator, n: u64) ![]const u8 {
    const f: f64 = @floatFromInt(n);
    if (n == 0) return "";
    return if (f >= 1e9) a.print("{d:.1} GB", .{f / 1e9}) else if (f >= 1e6) a.print("{d:.0} MB", .{f / 1e6}) else a.print("{d:.0} KB", .{@ceil(f / 1e3)});
}

test "numbers for people" {
    const t = std.testing;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("2.5 Gbit/s", try speed(a, 2500));
    try t.expectEqualStrings("1 Gbit/s", try speed(a, 1000));
    try t.expectEqualStrings("866 Mbit/s", try speed(a, 866));
    try t.expectEqualStrings("8.4 GB", try bytes(a, 8_400_000_000));
    try t.expectEqualStrings("12 MB", try bytes(a, 12_000_000));
}
