//! ryos: the desktop shell. One binary, subcommands:
//!
//!   ryos shell         wallpaper, panel, launcher, notifications
//!   ryos launcher      opens or closes the running shell's launcher (a key binding runs it)
//!   ryos show-desktop  hides this desktop's windows, or brings them back
//!   ryos lock          locks the session until the user's password is typed
//!   ryos settings      the Settings window (theme, corners, frost, glass, panel, focus)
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
        settings_app.run() catch |err| {
            say("ryos settings: {s}\n", .{@errorName(err)});
            return 1;
        };
        return 0;
    }
    if (std.mem.eql(u8, command, "theme")) return themeCommand(args.next());
    if (std.meta.stringToEnum(ctl.Command, command)) |c| {
        if (ctl.send(c)) return 0;
        say("ryos {s}: the shell isn't running\n", .{command});
        return 1;
    }
    if (std.mem.eql(u8, command, "version") or std.mem.eql(u8, command, "--version")) {
        say("ryos {s}\n", .{version});
        return 0;
    }
    say("usage: ryos [shell | launcher | show-desktop | lock | settings | theme [next|list|<id>] | version]\n", .{});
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
    _ = @import("dbus/wire.zig");
    _ = @import("dbus/conn.zig");
}
