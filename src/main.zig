//! ryos: the desktop shell. One binary, subcommands:
//!
//!   ryos shell         wallpaper, panel, launcher, notifications
//!   ryos launcher      opens or closes the running shell's launcher (a key binding runs it)
//!   ryos show-desktop  hides this desktop's windows, or brings them back
//!   ryos lock          locks the session until the user's password is typed
//!   ryos settings      the Settings window (theme, corners, frost, glass, panel, focus, icons);
//!                      `--new` opens another one even when one is open
//!   ryos icon NAME [PX [OUT.pam]]  where the icon theme in use finds icon NAME at PX pixels
//!                      (default 48); with OUT, also the pixels the panel draws, as a PAM image
//!   ryos theme         print the theme; `theme next`, `theme list`, `theme nord` change it
//!   ryos version

const std = @import("std");
const sys = @import("sys.zig");
const shell = @import("shell.zig");
const theme = @import("theme.zig");
const config = @import("config.zig");
const ctl = @import("ctl.zig");
const lock = @import("lock.zig");
const settings_app = @import("settings_app.zig");
const settings = @import("settings.zig");
const icon_theme = @import("icon_theme.zig");
const appicon = @import("appicon.zig");

const version = "0.0.1";

pub fn main(init: std.process.Init.Minimal) u8 {
    sys.environ = init.environ.block.slice;
    var args = init.args.iterate();
    _ = args.next();
    const command = args.next() orelse "shell";
    if (std.mem.eql(u8, command, "shell")) {
        shell.run() catch |err| {
            say("ryos shell: {s}\n", .{@errorName(err)});
            return 1;
        };
        return 0;
    }
    if (std.mem.eql(u8, command, "lock")) {
        lock.run() catch |err| {
            say("ryos lock: {s}\n", .{@errorName(err)});
            return 1;
        };
        return 0;
    }
    if (std.mem.eql(u8, command, "settings")) {
        const new_window = if (args.next()) |a| std.mem.eql(u8, a, "--new") else false;
        settings_app.run(new_window) catch |err| {
            say("ryos settings: {s}\n", .{@errorName(err)});
            return 1;
        };
        return 0;
    }
    if (std.mem.eql(u8, command, "theme")) return themeCommand(args.next());
    if (std.mem.eql(u8, command, "icon")) return iconCommand(args.next(), args.next(), args.next());
    if (std.meta.stringToEnum(ctl.Command, command)) |c| {
        if (ctl.send(c)) return 0;
        say("ryos {s}: the shell isn't running\n", .{command});
        return 1;
    }
    if (std.mem.eql(u8, command, "version") or std.mem.eql(u8, command, "--version")) {
        say("ryos {s}\n", .{version});
        return 0;
    }
    say("usage: ryos [shell | launcher | show-desktop | lock | settings [--new] | theme [next|list|<id>] | icon NAME [PX] | version]\n", .{});
    return 2;
}

/// `ryos theme`: shows or changes the theme. The running shell sees the file change.
fn themeCommand(arg: ?[]const u8) u8 {
    const current = config.readTheme();
    const want = arg orelse {
        say("{s}\n", .{current.id});
        return 0;
    };
    if (std.mem.eql(u8, want, "list")) {
        for (theme.all) |t| say("{s} {s}  ({s})\n", .{ if (t == current) "*" else " ", t.id, t.name });
        return 0;
    }
    const t = if (std.mem.eql(u8, want, "next")) theme.next(current) else theme.byId(want) orelse {
        say("ryos theme: no theme \"{s}\". Try: ryos theme list\n", .{want});
        return 2;
    };
    config.writeTheme(t) catch |err| {
        say("ryos theme: can't save it: {s}\n", .{@errorName(err)});
        return 1;
    };
    say("{s}\n", .{t.name});
    return 0;
}

/// `ryos icon NAME [PX [OUT]]`: the file the icon theme in use (Settings) gives for NAME, and
/// the themes looked in. With OUT, the decoded pixels too (straight RGBA, PAM), to compare
/// with other renderers.
fn iconCommand(name: ?[]const u8, size: ?[]const u8, out: ?[]const u8) u8 {
    const icon = name orelse {
        say("usage: ryos icon NAME [PX]\n", .{});
        return 2;
    };
    const px = std.fmt.parseInt(u32, size orelse "48", 10) catch 48;
    var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    defer arena.deinit();
    const bases = icon_theme.Bases.fromProcess(arena.allocator()) catch return 1;
    const s = settings.read();
    const id = if (s.iconTheme().len > 0) s.iconTheme() else icon_theme.defaultTheme(bases);
    var lookup: icon_theme.Lookup = .init(arena.allocator(), bases, id);
    defer lookup.deinit();
    var ids: [16][]const u8 = undefined;
    for (lookup.themeIds(&ids)) |t| say("theme {s}\n", .{t});
    const found = lookup.find(icon, px) orelse {
        say("{s}: not found\n", .{icon});
        return 1;
    };
    say("{s}\n", .{found.path.slice()});
    const out_path = out orelse return 0;
    const pixels = appicon.load(arena.allocator(), found.path.z(), px) catch |err| {
        say("{s}: {s}\n", .{ found.path.slice(), @errorName(err) });
        return 1;
    };
    var aw: std.Io.Writer.Allocating = .init(arena.allocator());
    aw.writer.print("P7\nWIDTH {d}\nHEIGHT {d}\nDEPTH 4\nMAXVAL 255\nTUPLTYPE RGB_ALPHA\nENDHDR\n", .{ px, px }) catch return 1;
    for (pixels.pixels) |v| {
        const a = v >> 24;
        var rgba: [4]u8 = .{ 0, 0, 0, @intCast(a) };
        // Straight alpha, as other tools write it.
        if (a > 0) for (0..3) |c| {
            const ch = (v >> @intCast(16 - 8 * c)) & 0xff;
            rgba[c] = @intCast(@min((ch * 255 + a / 2) / a, 255));
        };
        aw.writer.writeAll(&rgba) catch return 1;
    }
    const path = sys.Path.from(out_path) catch return 1;
    const fd = sys.open(path.z(), .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true }, 0o644) catch {
        say("can't write {s}\n", .{out_path});
        return 1;
    };
    defer sys.close(fd);
    sys.writeAll(fd, aw.written()) catch return 1;
    return 0;
}

fn say(comptime fmt: []const u8, args: anytype) void {
    var buf: [256]u8 = undefined;
    const text = std.fmt.bufPrint(&buf, fmt, args) catch return;
    sys.writeAll(2, text) catch {};
}

test {
    _ = @import("font.zig");
    _ = @import("sys.zig");
    _ = @import("draw.zig");
    _ = @import("hypr.zig");
    _ = @import("clock.zig");
    _ = @import("shell.zig");
    _ = @import("icons.zig");
    _ = @import("windows.zig");
    _ = @import("wayland/wire.zig");
    _ = @import("image.zig");
    _ = @import("apps.zig");
    _ = @import("theme.zig");
    _ = @import("wallgen.zig");
    _ = @import("config.zig");
    _ = @import("kbd.zig");
    _ = @import("ui.zig");
    _ = @import("ctl.zig");
    _ = @import("launcher.zig");
    _ = @import("run.zig");
    _ = @import("tray.zig");
    _ = @import("notify.zig");
    _ = @import("notes_ui.zig");
    _ = @import("pam.zig");
    _ = @import("lock.zig");
    _ = @import("shm.zig");
    _ = @import("settings.zig");
    _ = @import("settings_app.zig");
    _ = @import("display.zig");
    _ = @import("dbus/wire.zig");
    _ = @import("dbus/conn.zig");
    _ = @import("icon_theme.zig");
    _ = @import("appicon.zig");
}
