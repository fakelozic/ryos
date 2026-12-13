//! The file manager without a window, for tests and pictures.

const std = @import("std");
const zui = @import("zui");
const app_mod = @import("app.zig");
const jobs = @import("jobs.zig");
const list = @import("list.zig");
const fs = @import("fs.zig");
const trash_mod = @import("trash.zig");
const Types = @import("types.zig").Types;
const Icons = @import("icons.zig").Icons;

const input = zui.input;
const text = zui.text;

pub const Bench = struct {
    gpa: std.mem.Allocator,
    io: std.Io.Threaded,
    fonts: text.Fonts,
    cache: text.GlyphCache,
    renderer: text.Renderer,
    types: Types,
    icons: Icons,
    trash: trash_mod.Trash,
    trash_home: [:0]u8,
    worker: jobs.Worker,
    app: app_mod.App,

    pub fn init(b: *Bench, gpa: std.mem.Allocator, path: []const u8, icons: []const []const u8, home: []const u8) !void {
        b.gpa = gpa;
        b.io = .init_single_threaded;
        b.fonts = .{};
        // zui's Inter: the same on every machine, whatever its desktop's fonts.
        _ = try b.fonts.add(@embedFile("test_font"));
        b.cache = try .init(gpa, .{});
        b.renderer = .{ .fonts = &b.fonts, .cache = &b.cache };
        b.types = .load(gpa, &.{"/usr/share"});
        b.icons = .init(gpa, .{ .dirs = icons }, "Papirus-Dark", null);
        b.trash_home = try fs.joinPath(gpa, home, ".local/share/Trash");
        b.trash = .{ .gpa = gpa, .home = b.trash_home };
        b.worker = .{ .gpa = gpa, .trash = &b.trash, .wake = try zui.os.sys.eventFd(), .io = b.io.io() };
        b.app = .{ .gpa = gpa, .fonts = &b.fonts, .renderer = &b.renderer, .icons = &b.icons, .types = &b.types, .trash = &b.trash, .worker = &b.worker, .home = home, .listing = .{ .arena = .init(gpa), .path = "" }, .now = 1 };
        b.app.go(path, .new);
    }
    pub fn deinit(b: *Bench) void {
        b.worker.deinit();
        b.app.deinit();
        fs.close(b.worker.wake);
        b.icons.deinit();
        b.types.deinit();
        b.cache.deinit();
        b.gpa.free(b.trash_home);
    }

    pub fn press(b: *Bench, button: u32, x: f32, y: f32) void {
        _ = b.click(button, x, y);
    }
    pub fn click(b: *Bench, button: u32, x: f32, y: f32) app_mod.Want {
        b.move(x, y);
        var f: input.Frame = .{ .surface = 1, .x = x, .y = y, .button_count = 1 };
        f.buttons_buf[0] = .{ .code = button, .pressed = true, .serial = 1 };
        const w = b.app.mouse(&f, b.app.now);
        f.buttons_buf[0].pressed = false;
        _ = b.app.mouse(&f, b.app.now);
        return w;
    }
    pub fn move(b: *Bench, x: f32, y: f32) void {
        _ = b.app.mouse(&.{ .surface = 1, .x = x, .y = y, .moved = true }, b.app.now);
    }
    pub fn write(b: *Bench, s: []const u8) void {
        for (s) |c| {
            var e: input.KeyEvent = .{ .key = .a, .state = .pressed, .text_len = 1 };
            e.text_buf[0] = c;
            _ = b.app.key(&e, b.app.now);
        }
    }
    pub fn key(b: *Bench, k: input.Key, ctrl: bool) void {
        _ = b.app.key(&.{ .key = k, .state = .pressed, .mods = .{ .ctrl = ctrl } }, b.app.now);
    }
    /// Waits until the thread has done everything.
    pub fn settle(b: *Bench) void {
        for (0..20_000) |_| {
            b.worker.mutex.lockUncancelable(b.worker.io);
            const busy = b.worker.busy != null or b.worker.queue.items.len > 0;
            b.worker.mutex.unlock(b.worker.io);
            if (!busy) break;
            zui.os.sys.sleepNs(std.time.ns_per_ms / 4);
        }
        b.app.finished();
    }
};
