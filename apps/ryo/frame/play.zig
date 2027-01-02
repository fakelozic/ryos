//! An app played without a window, on made-up facts: its tests press and type as a person would, each picture checked
//! against a whole new one, and `zig build shots-NAME -- FOLDER` writes each scene as a picture to look at.

const std = @import("std");
const zui = @import("zui");
const shared = @import("shared");
const frame_mod = @import("frame.zig");
const look = @import("look.zig");
const Frame = frame_mod.Frame;
const Harness = zui.ui.testing.Harness;
const input = zui.input;

pub fn Play(comptime App: type) type {
    return struct {
        const Self = @This();
        h: Harness,
        f: Frame,
        app: App,
        logo: ?shared.logo.Logo,

        pub const Scene = struct {
            name: []const u8,
            dark: bool = true,
            size: ?[2]u32 = null,
            scale: u32 = 120,
            run: ?*const fn (*Self) anyerror!void = null,
        };
        pub const Options = struct { name: []const u8, rail: f32, size: [2]u32, logo: []const u8 = "", clock: i64 = 0 };

        fn draw(ui: *zui.Ui, p: *Self) void {
            p.f.ui = ui;
            p.app.view(&p.f);
        }
        /// `app` is taken over: `App.deinit(*App)` is called in the end, if there is one.
        pub fn init(p: *Self, gpa: std.mem.Allocator, fonts: *const zui.text.Fonts, app: App, o: Options, scene: Scene) !void {
            p.app = app;
            p.f = .init(gpa, o.name, o.rail);
            p.f.clock = o.clock;
            p.f.pal = .of(zui.dbus.look.sample(scene.dark));
            p.logo = if (o.logo.len > 0) try shared.logo.Logo.init(gpa, o.logo) else null;
            if (p.logo) |*l| p.f.logo = l;
            try p.h.init(gpa, .{ .size = scene.size orelse o.size, .scale = .{ .per120 = scene.scale }, .fonts = fonts, .format = .argb8888 });
            p.f.ui = &p.h.ui;
            try p.look_();
            if (scene.run) |r| try r(p);
            _ = try p.h.settle(draw, p);
        }
        pub fn deinit(p: *Self) void {
            p.h.deinit();
            p.f.deinit();
            if (p.logo) |*l| l.deinit();
            if (@hasDecl(App, "deinit")) p.app.deinit();
        }
        /// The next picture.
        pub fn look_(p: *Self) !void {
            _ = try p.h.frame(draw, p);
            for (0..8) |_| if (p.h.ui.needsFrame()) {
                _ = try p.h.frame(draw, p);
            };
        }
        /// Until nothing moves.
        pub fn rest(p: *Self) !void {
            _ = try p.h.settle(draw, p);
        }
        pub fn place(p: *Self, name: []const u8, n: u64) !zui.ui.Node {
            var b: [80]u8 = undefined;
            return p.h.handle(try std.fmt.bufPrint(&b, "{s} {x}", .{ name, n }));
        }
        pub fn over(p: *Self, name: []const u8, n: u64) !void {
            const at = (try p.place(name, n)).target();
            p.h.move(at[0], at[1]);
            try p.look_();
        }
        /// As `f.press(name, n, …)` is pressed.
        pub fn click(p: *Self, name: []const u8, n: u64) !void {
            try p.over(name, n);
            const at = (try p.place(name, n)).target();
            p.h.press(at[0], at[1]);
            try p.look_();
            p.h.release(at[0], at[1]);
            try p.look_();
        }
        /// Into a field.
        pub fn clickField(p: *Self, name: []const u8) !void {
            const at = (try p.h.handle(name)).target();
            p.h.press(at[0], at[1]);
            p.h.release(at[0], at[1]);
            try p.look_();
        }
        pub fn write(p: *Self, words: []const u8) !void {
            var c: input.Commit = .{};
            @memcpy(c.buf[0..words.len], words);
            c.len = @intCast(words.len);
            p.f.put_(.{ .text = c });
            p.h.ui.refresh();
            try p.look_();
        }
        pub fn key(p: *Self, k: input.Key, mods: input.Mods) !void {
            p.f.put_(.{ .key = .{ .key = k, .state = .pressed, .mods = mods } });
            p.h.ui.refresh();
            try p.look_();
        }
    };
}

/// Each scene as a picture in the folder named on the command line, or only those whose name has one of the other words in it.
pub fn shots(comptime App: type, init: std.process.Init, comptime make: fn (std.mem.Allocator) anyerror!App, o: Play(App).Options, scenes: []const Play(App).Scene) !void {
    const gpa = init.gpa;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const dir = if (args.len > 1) args[1] else return error.NoFolder;
    try std.Io.Dir.cwd().createDirPath(init.io, dir);
    var fonts: zui.text.Fonts = .{};
    if (look.fontsOf(&fonts, .of(init.minimal.environ))) |_| {} else |_| fonts = look.fontsForTests();
    var chrome: zui.surface.Chrome = .{ .radius = shared.shape.window, .exponent = shared.shape.curve };
    var icons: ?shared.icons.Icons = shared.icons.Icons.init(gpa, .of(init.minimal.environ), "ryo-shots") catch null;
    defer if (icons) |*i| i.deinit();
    for (scenes) |scene| {
        if (args.len > 2) for (args[2..]) |w| {
            if (std.mem.find(u8, scene.name, w) != null) break;
        } else continue;
        const p = try gpa.create(Play(App));
        defer gpa.destroy(p);
        p.init(gpa, &fonts, try make(gpa), o, scene) catch |e| {
            std.debug.print("scene {s}: {t}\n", .{ scene.name, e });
            return e;
        };
        defer p.deinit();
        p.f.icons = if (icons) |*i| i else null;
        p.h.ui.invalidate();
        try p.look_();
        while (icons) |*i| {
            if (i.coming == 0) break;
            zui.os.sys.sleepNs(5 * std.time.ns_per_ms);
            if (i.take()) {
                p.h.ui.refresh();
                try p.look_();
            }
        }
        try p.rest();
        chrome.cutCorners(p.h.pixels, p.h.width, p.h.height, .{ .per120 = scene.scale }, p.h.size, &.{zui.draw.DeviceRect.whole(p.h.width, p.h.height)});
        const png = try p.h.png(gpa);
        defer gpa.free(png);
        try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = try std.fmt.allocPrint(init.arena.allocator(), "{s}/{s}.png", .{ dir, scene.name }), .data = png });
    }
}

/// For a test: every scene can be drawn, and pieces give what the whole gives.
pub fn all(comptime App: type, comptime make: fn (std.mem.Allocator) anyerror!App, o: Play(App).Options, scenes: []const Play(App).Scene) !void {
    const gpa = std.testing.allocator;
    const fonts = look.fontsForTests();
    for (scenes) |scene| {
        const p = try gpa.create(Play(App));
        defer gpa.destroy(p);
        errdefer std.debug.print("scene {s}\n", .{scene.name});
        try p.init(gpa, &fonts, try make(gpa), o, scene);
        p.deinit();
    }
}
