//! What a person can choose: `~/.config/ryo/settings.zon`. The panel reads it when it starts and each
//! time it changes, and writes it when apps are dragged about; Settings writes it, and the window program
//! reads it too. What the file leaves out stays as built in.

const std = @import("std");
const zui = @import("zui");
const entries = @import("entries.zig");
const sys = zui.os.sys;
const linux = std.os.linux;

pub const Scheme = enum { orange, pink, mint };
pub const Mode = enum { dark, light, auto };
/// Where the panel is. `dock`: a thin bar at the top, and the apps in a dock at the bottom.
pub const Side = enum { dock, bottom, top };
pub const Ground = enum { adaptive, glass, solid };

pub const Prefs = struct {
    mode: Mode = .dark,
    color: Scheme = .orange,
    /// What opens: frosted glass, or solid.
    windows: enum { glass, solid } = .glass,
    /// Thousandths of a second. 0: nothing moves.
    motion: u16 = 130,
    panel: Panel = .{},
    spaces: struct { on: bool = true, count: u8 = 6 } = .{},
    launcher: enum { grid, list } = .grid,
    text: Text = .{},
    /// The sound may go up to 150.
    loud: bool = false,
    /// Kept on the panel, in this order. The names of their .desktop files, without the ending.
    pins: []const []const u8 = &.{ "buzz", "folio", "tally", "watchtower", "tape", "lull", "firefox", "com.mitchellh.ghostty", "ryo-settings" },
    /// Null: the first twelve of `pins`.
    favourites: ?[]const []const u8 = null,
    notify: Notify = .{},
    /// Which background apps stay on the panel, the rest waits behind the arrow.
    tray: struct { keep: []const []const u8 = &.{} } = .{},

    // What the window program does. `ryo-style/briefs/CAGE.md` says how each is meant.
    /// How windows open: slowly growing, at once but softly, or without any motion.
    open: enum { smooth, quick, instant } = .quick,
    wall: Wall = .{},
    /// Where a new window goes: where it was the last time, or into the middle.
    place: enum { last, middle } = .last,
    focus: enum { click, hover } = .hover,
    /// A window dragged to a side of the screen fills half of it.
    snap: bool = true,
    mouse: Mouse = .{},
    touchpad: struct {
        tap: bool = true,
        /// It is quiet while somebody types.
        typing: bool = true,
    } = .{},
    keyboard: Keyboard = .{},
    keys: Keys = .{},
    rest: Rest = .{},
    /// The screens that were changed; others are as they like it best.
    displays: []const Display = &.{},
    /// Tried out for a moment: it counts more than the one with its name in `displays`.
    trial: ?Display = null,
    clip: Clip = .{},

    pub const Wall = struct {
        /// One of ours (walls.zig), or of the person's own: "own:" and the file's name.
        name: []const u8 = "afterglow",
        /// The colour of the one called "plain".
        plain: u24 = 0x222634,
        /// Those that were used, the last one first.
        used: []const []const u8 = &.{},

        pub const most_used = 12;
    };

    /// How words look: in our own programs, and in every other that asks what the desktop likes.
    pub const Text = struct {
        /// The family for words.
        font: []const u8 = "Inter",
        /// The one whose letters are all as wide as each other.
        mono: []const u8 = "JetBrains Mono",
        size: enum { small, normal, large } = .normal,

        /// Longer names than this no program here can hold.
        pub const most = 64;

        /// How much larger words are than they were designed.
        pub fn factor(t_: *const Text) f32 {
            return switch (t_.size) {
                .small => 13.0 / 14.0,
                .normal => 1,
                .large => 16.0 / 14.0,
            };
        }
        fn sane(t_: *Text) void {
            const built_in: Text = .{};
            if (!good(t_.font)) t_.font = built_in.font;
            if (!good(t_.mono)) t_.mono = built_in.mono;
        }
        /// It is told to other programs, so it is a name and nothing else.
        fn good(name: []const u8) bool {
            if (name.len == 0 or name.len > most or !std.unicode.utf8ValidateSlice(name)) return false;
            for (name) |c| if (c < ' ' or c == '\'' or c == '"' or c == '\\' or c == 0x7f) return false;
            return true;
        }
    };

    pub const Mouse = struct {
        /// Which button is the first one.
        main: enum { left, right } = .left,
        /// What the pointer is made of; the line around it is the other one.
        pointer: enum { white, black } = .white,
        /// 0 to 100. 50: as the mouse says.
        speed: u8 = 50,
        /// The pointer goes as far as the hand, however fast that is.
        constant: bool = true,
        /// Thousandths of a second between two clicks that count as one double click.
        double: u16 = 400,
        /// 0 to 100. 40: as the mouse says.
        scroll: u8 = 40,
        /// What is seen moves with the fingers.
        natural: bool = false,
    };

    pub const Keyboard = struct {
        /// The name XKB knows it by: "us", "de".
        layout: []const u8 = "us",
        /// Thousandths of a second a key is held before it counts again.
        delay: u16 = 250,
        /// So often a second from then on.
        rate: u8 = 35,
    };

    /// "Super + Shift + S". Empty: none.
    pub const Keys = struct {
        search: []const u8 = "Super + Space",
        desktop: []const u8 = "Super + D",
        settings: []const u8 = "Super + I",
        clipboard: []const u8 = "Super + V",
        capture: []const u8 = "Super + Shift + S",
    };

    /// When nobody is there, in minutes. 0: never.
    pub const Rest = struct {
        dark: u16 = 10,
        sleep: u16 = 30,
        /// What the button on the computer does.
        button: enum { sleep, off, nothing } = .sleep,
    };

    pub const Display = struct {
        /// What the screen is called: "DP-1".
        name: []const u8,
        /// Its dots. 0: as many as it likes best.
        width: u16 = 0,
        height: u16 = 0,
        /// Pictures in a thousand seconds: 59940. 0: as it likes best.
        rate: u32 = 0,
        /// In hundredths: 100, 125, 150, 175 or 200.
        scale: u16 = 100,
        brightness: u8 = 100,

        fn sane(d: *Display) void {
            d.scale = std.math.clamp((d.scale +| 12) / 25 * 25, 100, 200);
            d.brightness = std.math.clamp(d.brightness, 10, 100);
        }
    };

    pub const Clip = struct {
        on: bool = true,
        /// So many things are kept: 50, 100 or 500.
        most: u16 = 100,
        pictures: bool = true,
        /// They are still there after a restart.
        stay: bool = true,
        /// What an app marks as secret is kept too.
        secrets: bool = false,
        /// Another number each time somebody empties it in Settings: then the panel does it.
        cleared: u64 = 0,
    };

    pub const Notify = struct {
        /// Nothing pops up; messages are still kept.
        quiet: bool = false,
        /// The messages of one app lie together.
        group: bool = true,
        /// What a message says may be seen while it pops up.
        words: bool = true,
        /// Seconds a message stays: 4, 6 or 10.
        stay: u8 = 6,
        /// The apps that stay silent.
        muted: []const []const u8 = &.{},
        /// Where messages come up. Until it is chosen: at the panel's side of the screen.
        place: ?enum { bottom_right, top_right } = null,
    };

    pub const Panel = struct {
        side: Side = .dock,
        dock: Dock = .{},
        ground: Ground = .adaptive,
        /// How large the apps are.
        icons: u8 = 24,
        memory: Memory = .meter,
        /// How it was before it was turned off, and will be again.
        memory_as: Memory = .meter,
        date: bool = true,
        seconds: bool = true,
        /// Twelve hours, with AM and PM.
        twelve: bool = false,

        pub const Memory = enum { meter, graph, number, off };

        pub const Dock = struct {
            /// Always there; out of the way while a window lies on its place; or only when it is called.
            show: enum { always, adaptive, hidden } = .adaptive,
            /// How large its icons are.
            size: u8 = 40,
            /// How much they grow under the mouse, in hundredths. 0: they don't.
            grow: u8 = 50,
        };
    };

    /// Whatever the file said, these are numbers that work.
    fn sane(p: *Prefs) void {
        p.motion = @min(p.motion, 1000);
        p.panel.dock.size = std.math.clamp(p.panel.dock.size, 28, 64);
        p.panel.dock.grow = @min(p.panel.dock.grow, 100);
        p.panel.icons = std.math.clamp(p.panel.icons, 16, 32);
        p.spaces.count = std.math.clamp(p.spaces.count, 1, 10);
        p.notify.stay = if (p.notify.stay < 5) 4 else if (p.notify.stay < 8) 6 else 10;
        if (p.panel.memory != .off) p.panel.memory_as = p.panel.memory;
        if (p.panel.memory_as == .off) p.panel.memory_as = .meter;
        p.mouse.speed = @min(p.mouse.speed, 100);
        p.mouse.scroll = @min(p.mouse.scroll, 100);
        p.mouse.double = std.math.clamp(p.mouse.double, 200, 800);
        p.keyboard.delay = std.math.clamp(p.keyboard.delay, 150, 600);
        p.keyboard.rate = std.math.clamp(p.keyboard.rate, 10, 60);
        p.clip.most = if (p.clip.most < 75) 50 else if (p.clip.most < 300) 100 else 500;
        p.wall.used = p.wall.used[0..@min(p.wall.used.len, Wall.most_used)];
        p.text.sane();
        if (p.trial) |*d| d.sane();
    }
};

/// The file, and the folder watched for changes to it.
pub const Store = struct {
    gpa: std.mem.Allocator,
    folder: ?sys.Path,
    fd: sys.fd_t = -1,
    /// What the words of `now` lie in.
    arena: std.heap.ArenaAllocator,
    now: Prefs = .{},
    /// What the file held when it was last read or written.
    seen: u64 = 0,

    const name = "settings.zon";
    const most = 256 << 10;

    pub fn init(gpa: std.mem.Allocator, env: sys.Environ) Store {
        var s: Store = .{ .gpa = gpa, .folder = sys.appFolder(env, "XDG_CONFIG_HOME", ".config", "ryo") catch null, .arena = .init(gpa) };
        const folder = &(s.folder orelse return s);
        sys.makePath(folder.slice(), 0o700) catch {};
        // Watched before it is read, so a change in between isn't missed.
        if (sys.check(linux.inotify_init1(linux.IN.NONBLOCK | linux.IN.CLOEXEC))) |fd| {
            s.fd = @intCast(fd);
            _ = linux.inotify_add_watch(s.fd, folder.z(), linux.IN.MOVED_TO | linux.IN.CLOSE_WRITE | linux.IN.ONLYDIR);
        } else |_| {}
        _ = s.read();
        return s;
    }

    pub fn deinit(s: *Store) void {
        if (s.fd >= 0) sys.close(s.fd);
        s.arena.deinit();
    }

    /// Something changed in the folder. True: the choices are others now.
    pub fn again(s: *Store) bool {
        var buf: [4096]u8 align(8) = undefined;
        while ((sys.read(s.fd, &buf) catch 0) > 0) {}
        return s.read();
    }

    fn read(s: *Store) bool {
        const text = s.words(s.gpa) orelse return false;
        defer s.gpa.free(text);
        const print = std.hash.Wyhash.hash(0, text) | 1;
        if (print == s.seen) return false;
        s.seen = print;
        var arena: std.heap.ArenaAllocator = .init(s.gpa);
        const got = parse(arena.allocator(), text) orelse {
            // A mistake in the file: what was chosen before stays.
            arena.deinit();
            return false;
        };
        s.arena.deinit();
        s.arena = arena;
        s.now = got;
        return true;
    }

    /// What the file says now.
    fn words(s: *const Store, a: std.mem.Allocator) ?[]const u8 {
        const folder = &(s.folder orelse return null);
        const path = sys.Path.join(&.{ folder.slice(), name }) catch return null;
        return zui.os.private_file.readAlloc(a, path.z(), most, null) catch null;
    }

    /// Changes something, and keeps it. The lists may lie anywhere. Another program may have changed
    /// something else a moment ago: only what is different in `next` is changed in the file.
    pub fn set(s: *Store, next: Prefs) void {
        // One after the other, whoever writes.
        const lock = s.wait();
        defer if (lock) |fd| sys.close(fd);
        var arena: std.heap.ArenaAllocator = .init(s.gpa);
        const kept, const text = s.changed(arena.allocator(), next) catch {
            arena.deinit();
            return;
        };
        s.arena.deinit();
        s.arena = arena;
        s.now = kept;
        s.seen = std.hash.Wyhash.hash(0, text) | 1;
        const folder = &(s.folder orelse return);
        const path = sys.Path.join(&.{ folder.slice(), name }) catch return;
        zui.os.private_file.replace(path.slice(), text) catch {};
    }

    fn changed(s: *Store, a: std.mem.Allocator, next: Prefs) !struct { Prefs, []const u8 } {
        const none: Prefs = .{};
        const text = whole: {
            const old = s.words(a) orelse break :whole try entries.change(Prefs, a, ".{}\n", &none, &next);
            const there = try a.dupeSentinel(u8, old, 0);
            var was = s.now;
            // This one follows from another entry, so the file may not say it yet, and won't be able to tell later.
            if (entries.read(Prefs, a, there)) |raw| was.panel.memory_as = raw.panel.memory_as else |_| {}
            break :whole entries.change(Prefs, a, there, &was, &next) catch |err| {
                if (err != error.Broken) return err;
                // Nobody can read it, but a person may still want what is in it.
                s.aside(old);
                break :whole try entries.change(Prefs, a, ".{}\n", &none, &next);
            };
        };
        return .{ parse(a, text) orelse return error.Broken, text };
    }
    fn aside(s: *const Store, text: []const u8) void {
        const folder = &(s.folder orelse return);
        const path = sys.Path.join(&.{ folder.slice(), name ++ ".broken" }) catch return;
        zui.os.private_file.replace(path.slice(), text) catch {};
    }

    fn wait(s: *const Store) ?sys.fd_t {
        const folder = &(s.folder orelse return null);
        const path = sys.Path.join(&.{ folder.slice(), ".settings.lock" }) catch return null;
        const fd = zui.os.private_file.forLock(path.z()) catch return null;
        const alone = 2; // LOCK_EX
        while (linux.errno(linux.flock(fd, alone)) == .INTR) {}
        return fd;
    }
};

pub const same = entries.same;

fn parse(a: std.mem.Allocator, text: []const u8) ?Prefs {
    const source = a.dupeSentinel(u8, text, 0) catch return null;
    var p = entries.read(Prefs, a, source) catch return null;
    p.sane();
    const displays = a.dupe(Prefs.Display, p.displays) catch return null;
    for (displays) |*d| d.sane();
    p.displays = displays;
    return p;
}

const t = std.testing;

test "what is chosen is kept, and another's change is seen once" {
    const testing_dir = zui.os.private_file.testing_dir;
    const dir = try testing_dir.make("ryo-prefs");
    defer testing_dir.removeTree(dir.slice()) catch {};
    var line: [300]u8 = undefined;
    const block = [_:null]?[*:0]const u8{(try std.fmt.bufPrintSentinel(&line, "XDG_CONFIG_HOME={s}", .{dir.slice()}, 0)).ptr};
    const env: sys.Environ = .{ .block = &block };
    var a: Store = .init(t.allocator, env);
    defer a.deinit();
    var b: Store = .init(t.allocator, env);
    defer b.deinit();
    try t.expectEqual(Side.dock, a.now.panel.side);

    var next = a.now;
    next.panel.side = .top;
    next.pins = &.{ "one", "tw\"o" };
    a.set(next);
    try t.expectEqualStrings("tw\"o", a.now.pins[1]);
    // Its own change is no news.
    try t.expect(!a.again());
    try t.expect(b.again());
    try t.expect(!b.again());
    try t.expectEqual(Side.top, b.now.panel.side);
    try t.expectEqual(2, b.now.pins.len);
    try t.expectEqual(null, b.now.favourites);

    // What is left out is as built in; numbers that make no sense are pulled in; a mistake changes nothing.
    const file = try sys.Path.join(&.{ dir.slice(), "ryo", "settings.zon" });
    try zui.os.private_file.replace(file.slice(), ".{ .spaces = .{ .count = 99 }, .motion = 60000, .color = .mint }");
    try t.expect(b.again());
    try t.expect(b.now.spaces.count == 10 and b.now.motion == 1000 and b.now.color == .mint and b.now.panel.side == .dock);
    try zui.os.private_file.replace(file.slice(), ".{ .color = .mint, ");
    try t.expect(!b.again());
    try t.expect(b.now.color == .mint and b.now.motion == 1000);
    // One that nobody can read is put aside, and what was chosen before stays with what is chosen now.
    next = b.now;
    next.pins = &.{"one"};
    b.set(next);
    try t.expect(b.now.color == .mint and b.now.motion == 1000 and b.now.pins.len == 1);
    const aside = try zui.os.private_file.readAlloc(t.allocator, (try sys.Path.join(&.{ dir.slice(), "ryo", "settings.zon.broken" })).z(), 1000, null);
    defer t.allocator.free(aside);
    try t.expectEqualStrings(".{ .color = .mint, ", aside);
    // A word this version doesn't know costs only itself, and stays.
    try zui.os.private_file.replace(file.slice(), ".{ .color = .violet, .motion = 200 }");
    try t.expect(b.again());
    try t.expect(b.now.color == (Prefs{}).color and b.now.motion == 200);
}

test "what nobody chose isn't written, and what a newer version wrote stays" {
    const testing_dir = zui.os.private_file.testing_dir;
    const dir = try testing_dir.make("ryo-prefs-only");
    defer testing_dir.removeTree(dir.slice()) catch {};
    var line: [300]u8 = undefined;
    const block = [_:null]?[*:0]const u8{(try std.fmt.bufPrintSentinel(&line, "XDG_CONFIG_HOME={s}", .{dir.slice()}, 0)).ptr};
    var s: Store = .init(t.allocator, .{ .block = &block });
    defer s.deinit();
    var next = s.now;
    next.pins = &.{"folio"};
    s.set(next);
    const file = try sys.Path.join(&.{ dir.slice(), "ryo", "settings.zon" });
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var text = try zui.os.private_file.readAlloc(a, file.z(), 4000, null);
    // The compositor takes "us" for a choice, and a German keyboard would type English.
    try t.expect(std.mem.find(u8, text, "folio") != null and std.mem.find(u8, text, "layout") == null and std.mem.find(u8, text, "motion") == null);
    try zui.os.private_file.replace(file.slice(), ".{ .tomorrow = .{ .x = 3 }, .color = .violet, .displays = .{.{ .name = \"A\", .scale = 65530 }} }");
    try t.expect(s.again());
    try t.expectEqual(200, s.now.displays[0].scale);
    next = s.now;
    next.keyboard.layout = "de";
    s.set(next);
    text = try zui.os.private_file.readAlloc(a, file.z(), 4000, null);
    for ([_][]const u8{ ".tomorrow = .{ .x = 3 }", ".color = .violet", "\"de\"" }) |w| try t.expect(std.mem.find(u8, text, w) != null);
}

test "two programs change different things, and nothing is lost" {
    const testing_dir = zui.os.private_file.testing_dir;
    const dir = try testing_dir.make("ryo-prefs-two");
    defer testing_dir.removeTree(dir.slice()) catch {};
    var line: [300]u8 = undefined;
    const block = [_:null]?[*:0]const u8{(try std.fmt.bufPrintSentinel(&line, "XDG_CONFIG_HOME={s}", .{dir.slice()}, 0)).ptr};
    const env: sys.Environ = .{ .block = &block };
    var panel: Store = .init(t.allocator, env);
    defer panel.deinit();
    var settings: Store = .init(t.allocator, env);
    defer settings.deinit();

    var a = panel.now;
    a.pins = &.{ "folio", "tape" };
    panel.set(a);
    // It hasn't heard of the other's change yet.
    var b = settings.now;
    b.panel.seconds = false;
    b.keyboard.layout = "de";
    settings.set(b);
    try t.expectEqual(2, settings.now.pins.len);
    a = panel.now;
    a.panel.side = .top;
    a.displays = &.{.{ .name = "DP-1", .scale = 130 }};
    panel.set(a);
    try t.expect(!panel.now.panel.seconds and panel.now.panel.side == .top);
    try t.expectEqualStrings("de", panel.now.keyboard.layout);
    try t.expectEqual(125, panel.now.displays[0].scale);
    _ = settings.again();
    try t.expect(settings.now.panel.side == .top and !settings.now.panel.seconds and settings.now.pins.len == 2);
    try t.expect(same(Prefs, settings.now, panel.now));

    // One that is newer than this program may say more than it knows.
    const file = try sys.Path.join(&.{ dir.slice(), "ryo", "settings.zon" });
    try zui.os.private_file.replace(file.slice(), ".{ .color = .pink, .tomorrow = 3, .notify = .{ .stay = 7 }, .panel = .{ .memory = .graph }, .mouse = .{ .double = 9000 } }");
    try t.expect(panel.again());
    try t.expect(panel.now.color == .pink and panel.now.notify.stay == 6 and panel.now.panel.memory_as == .graph and panel.now.mouse.double == 800);
    // Turned off, it is remembered how it was.
    a = panel.now;
    a.panel.memory = .off;
    panel.set(a);
    try t.expect(panel.now.panel.memory == .off and panel.now.panel.memory_as == .graph);
}

test "many write at the same time" {
    const testing_dir = zui.os.private_file.testing_dir;
    const dir = try testing_dir.make("ryo-prefs-many");
    defer testing_dir.removeTree(dir.slice()) catch {};
    var line: [300]u8 = undefined;
    const block = [_:null]?[*:0]const u8{(try std.fmt.bufPrintSentinel(&line, "XDG_CONFIG_HOME={s}", .{dir.slice()}, 0)).ptr};
    const env: sys.Environ = .{ .block = &block };
    const Writer = struct {
        fn mouse(e: sys.Environ) void {
            var s: Store = .init(std.heap.page_allocator, e);
            defer s.deinit();
            for (0..40) |i| {
                var n = s.now;
                n.mouse.speed = @intCast(i + 1);
                s.set(n);
            }
        }
        fn keys(e: sys.Environ) void {
            var s: Store = .init(std.heap.page_allocator, e);
            defer s.deinit();
            for (0..40) |i| {
                var n = s.now;
                n.keyboard.rate = @intCast(i + 11);
                s.set(n);
            }
        }
    };
    const one = try std.Thread.spawn(.{}, Writer.mouse, .{env});
    const two = try std.Thread.spawn(.{}, Writer.keys, .{env});
    one.join();
    two.join();
    var s: Store = .init(t.allocator, env);
    defer s.deinit();
    try t.expect(s.now.mouse.speed == 40 and s.now.keyboard.rate == 50);
}

test "a font is a name and nothing else, or it is ours" {
    const long = @as([Prefs.Text.most + 1]u8, @splat('x'));
    for ([_][]const u8{ "", "a'b", "a\"b", "a\\b", "a\nb", "\xff", &long }) |bad| {
        var x: Prefs.Text = .{ .font = bad, .mono = bad };
        x.sane();
        try t.expectEqualStrings("Inter", x.font);
        try t.expectEqualStrings("JetBrains Mono", x.mono);
    }
    var x: Prefs.Text = .{ .font = "Noto Sans", .mono = long[1..] };
    x.sane();
    try t.expectEqualStrings("Noto Sans", x.font);
    try t.expectEqualStrings(long[1..], x.mono);
}
