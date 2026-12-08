//! Installed apps, from `.desktop` files (the freedesktop Desktop Entry spec), and the
//! pinned list. Used to name and colour the panel's icons, match windows to apps, and start
//! pinned apps that aren't running.
//!
//! Folders searched, first wins for a given desktop id: $XDG_DATA_HOME/applications
//! (~/.local/share), then each of $XDG_DATA_DIRS (/usr/local/share:/usr/share) + /applications.

const std = @import("std");
const sys = @import("sys.zig");
const linux = sys.linux;

pub const Entry = struct {
    /// File name without ".desktop", e.g. "com.mitchellh.ghostty".
    id: []const u8,
    name: []const u8,
    exec: []const u8,
    wm_class: []const u8 = "",
    /// What kind of app it is: GenericName, else Comment ("Web Browser"). Shown in the launcher.
    generic: []const u8 = "",
    /// Keywords=, searched by the launcher too.
    keywords: []const u8 = "",
    /// Icon=: a theme icon name ("brave-browser") or an absolute path.
    icon: []const u8 = "",
    /// Runs in a terminal (Terminal=true).
    terminal: bool = false,
    hidden: bool = false,
};

pub const Apps = struct {
    arena: std.heap.ArenaAllocator,
    entries: std.ArrayList(Entry) = .empty,
    /// Indexes into `entries`, in the user's order.
    pinned: std.ArrayList(usize) = .empty,

    pub fn init() Apps {
        return .{ .arena = .init(std.heap.page_allocator) };
    }

    pub fn deinit(a: *Apps) void {
        a.arena.deinit();
    }

    pub fn load(a: *Apps) void {
        const gpa = a.arena.allocator();
        var data_home: sys.Path = undefined;
        if (sys.getenv("XDG_DATA_HOME")) |d| {
            data_home = sys.Path.from(d) catch return;
        } else {
            data_home = sys.Path.join(&.{ sys.getenv("HOME") orelse "/", ".local/share" }) catch return;
        }
        a.scan(gpa, data_home.slice());
        var dirs = std.mem.splitScalar(u8, sys.getenv("XDG_DATA_DIRS") orelse "/usr/local/share:/usr/share", ':');
        while (dirs.next()) |d| if (d.len > 0) a.scan(gpa, d);
        a.loadPinned(gpa);
    }

    fn scan(a: *Apps, gpa: std.mem.Allocator, data_dir: []const u8) void {
        const folder = sys.Path.join(&.{ data_dir, "applications" }) catch return;
        const dir = sys.open(folder.z(), .{ .ACCMODE = .RDONLY, .DIRECTORY = true, .CLOEXEC = true }, 0) catch return;
        defer sys.close(dir);
        var buf: [8192]u8 align(8) = undefined;
        while (true) {
            const n = sys.check(linux.getdents64(dir, &buf, buf.len)) catch return;
            if (n == 0) break;
            var at: usize = 0;
            while (at < n) {
                const entry: *align(1) linux.dirent64 = @ptrCast(&buf[at]);
                const name = std.mem.sliceTo(@as([*:0]const u8, @ptrCast(&buf[at + @offsetOf(linux.dirent64, "name")])), 0);
                at += entry.reclen;
                if (!std.mem.endsWith(u8, name, ".desktop")) continue;
                const id = name[0 .. name.len - ".desktop".len];
                if (a.find(id) != null) continue;
                const path = sys.Path.join(&.{ folder.slice(), name }) catch continue;
                var text_buf: [32 * 1024]u8 = undefined;
                const text = readSmall(path.z(), &text_buf) orelse continue;
                var e = parse(text) orelse continue;
                e.id = gpa.dupe(u8, id) catch return;
                e.name = gpa.dupe(u8, e.name) catch return;
                e.exec = gpa.dupe(u8, e.exec) catch return;
                e.wm_class = gpa.dupe(u8, e.wm_class) catch return;
                e.generic = gpa.dupe(u8, e.generic) catch return;
                e.keywords = gpa.dupe(u8, e.keywords) catch return;
                e.icon = gpa.dupe(u8, e.icon) catch return;
                a.entries.append(gpa, e) catch return;
            }
        }
    }

    fn loadPinned(a: *Apps, gpa: std.mem.Allocator) void {
        var config: sys.Path = undefined;
        if (sys.getenv("XDG_CONFIG_HOME")) |d| {
            config = sys.Path.join(&.{ d, "ryos/pinned" }) catch return;
        } else {
            config = sys.Path.join(&.{ sys.getenv("HOME") orelse "/", ".config/ryos/pinned" }) catch return;
        }
        var buf: [4096]u8 = undefined;
        const text = readSmall(config.z(), &buf) orelse default_pinned;
        var lines = std.mem.splitScalar(u8, text, '\n');
        while (lines.next()) |raw| {
            const line = std.mem.trim(u8, raw, " \t\r");
            if (line.len == 0 or line[0] == '#') continue;
            const id = if (std.mem.endsWith(u8, line, ".desktop")) line[0 .. line.len - 8] else line;
            if (a.find(id)) |i| a.pinned.append(gpa, i) catch return;
        }
    }

    /// The entry with this desktop id.
    pub fn find(a: *const Apps, id: []const u8) ?usize {
        for (a.entries.items, 0..) |e, i| if (std.mem.eql(u8, e.id, id)) return i;
        return null;
    }

    /// The entry a window with this class (Wayland app id) belongs to, if any. In order:
    /// StartupWMClass, then the desktop file id, each exactly and then ignoring case, then the
    /// id's last part ("org.kde.dolphin" for "dolphin").
    pub fn forAppId(a: *const Apps, app_id: []const u8) ?usize {
        if (app_id.len == 0) return null;
        if (a.byClass(app_id, false)) |i| return i;
        if (a.find(app_id)) |i| return i;
        if (a.byClass(app_id, true)) |i| return i;
        for (a.entries.items, 0..) |e, i| if (std.ascii.eqlIgnoreCase(e.id, app_id)) return i;
        for (a.entries.items, 0..) |e, i| {
            const last = if (std.mem.lastIndexOfScalar(u8, e.id, '.')) |dot| e.id[dot + 1 ..] else e.id;
            if (std.ascii.eqlIgnoreCase(last, app_id)) return i;
        }
        return null;
    }

    /// The entry whose StartupWMClass is `class`. Several can say the same (Brave ships
    /// brave-browser.desktop and com.brave.Browser.desktop): a pinned one wins, then the one
    /// whose id is the class, then the first found.
    fn byClass(a: *const Apps, class: []const u8, ignore_case: bool) ?usize {
        var first: ?usize = null;
        for (a.entries.items, 0..) |e, i| {
            if (e.wm_class.len == 0) continue;
            const same = if (ignore_case) std.ascii.eqlIgnoreCase(e.wm_class, class) else std.mem.eql(u8, e.wm_class, class);
            if (!same) continue;
            if (std.mem.findScalar(usize, a.pinned.items, i) != null) return i;
            if (std.ascii.eqlIgnoreCase(e.id, class)) first = i else if (first == null) first = i;
        }
        return first;
    }

    /// The entry for a Hyprland window: its class, else its initial class.
    pub fn forWindow(a: *const Apps, class: []const u8, initial_class: []const u8) ?usize {
        return a.forAppId(class) orelse a.forAppId(initial_class);
    }

    /// The icon name to draw for a window's app: the entry's Icon=, else the class itself
    /// (many apps name their icon after it).
    pub fn iconFor(a: *const Apps, entry: ?usize, app_id: []const u8) []const u8 {
        if (entry) |i| {
            const e = &a.entries.items[i];
            return if (e.icon.len > 0) e.icon else e.id;
        }
        return app_id;
    }
};

/// Used when ~/.config/ryos/pinned does not exist. Ids that aren't installed are skipped.
const default_pinned =
    \\com.mitchellh.ghostty
    \\brave-browser
    \\librewolf
    \\t3code
    \\com.microsoft.VSCode
    \\tape
    \\lull
    \\org.kde.dolphin
    \\io.github.fakelozic.ryos.settings
;

fn readSmall(path: [*:0]const u8, buf: []u8) ?[]const u8 {
    const fd = sys.open(path, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0) catch return null;
    defer sys.close(fd);
    var len: usize = 0;
    while (len < buf.len) {
        const n = sys.read(fd, buf[len..]) catch return null;
        if (n == 0) break;
        len += n;
    }
    return buf[0..len];
}

/// Reads the [Desktop Entry] group. Null for anything that isn't a launchable application.
/// The returned slices point into `text`.
pub fn parse(text: []const u8) ?Entry {
    var e: Entry = .{ .id = "", .name = "", .exec = "" };
    var in_entry = false;
    var is_app = false;
    var comment: []const u8 = "";
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0 or line[0] == '#') continue;
        if (line[0] == '[') {
            in_entry = std.mem.eql(u8, line, "[Desktop Entry]");
            continue;
        }
        if (!in_entry) continue;
        const eq = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        const key = std.mem.trim(u8, line[0..eq], " \t");
        const value = std.mem.trim(u8, line[eq + 1 ..], " \t");
        if (std.mem.eql(u8, key, "Type")) is_app = std.mem.eql(u8, value, "Application");
        if (std.mem.eql(u8, key, "Name")) e.name = value;
        if (std.mem.eql(u8, key, "Exec")) e.exec = value;
        if (std.mem.eql(u8, key, "StartupWMClass")) e.wm_class = value;
        if (std.mem.eql(u8, key, "GenericName")) e.generic = value;
        if (std.mem.eql(u8, key, "Comment")) comment = value;
        if (std.mem.eql(u8, key, "Keywords")) e.keywords = value;
        if (std.mem.eql(u8, key, "Icon")) e.icon = value;
        if (std.mem.eql(u8, key, "Terminal")) e.terminal = std.mem.eql(u8, value, "true");
        if (std.mem.eql(u8, key, "NoDisplay") or std.mem.eql(u8, key, "Hidden")) {
            if (std.mem.eql(u8, value, "true")) e.hidden = true;
        }
    }
    if (!is_app or e.name.len == 0 or e.exec.len == 0) return null;
    if (e.generic.len == 0) e.generic = comment;
    return e;
}

/// The Exec line without its field codes (%U, %f, ...), ready for `sh -c`.
pub fn command(exec: []const u8, out: []u8) []const u8 {
    var n: usize = 0;
    var i: usize = 0;
    while (i < exec.len and n < out.len) : (i += 1) {
        if (exec[i] == '%' and i + 1 < exec.len) {
            i += 1;
            if (exec[i] == '%') {
                out[n] = '%';
                n += 1;
            }
            continue;
        }
        out[n] = exec[i];
        n += 1;
    }
    return std.mem.trim(u8, out[0..n], " ");
}

test "a desktop entry is read from its own group only" {
    const text =
        \\[Desktop Entry]
        \\Type=Application
        \\Name=Ghostty
        \\Exec=ghostty --gtk-single-instance=true %U
        \\StartupWMClass=com.mitchellh.ghostty
        \\Comment=A terminal emulator
        \\Name[de]=Geist
        \\
        \\[Desktop Action new-window]
        \\Name=New Window
        \\Exec=ghostty --new
    ;
    const e = parse(text).?;
    try std.testing.expectEqualStrings("Ghostty", e.name);
    try std.testing.expectEqualStrings("A terminal emulator", e.generic);
    try std.testing.expectEqualStrings("ghostty --gtk-single-instance=true %U", e.exec);
    var buf: [64]u8 = undefined;
    try std.testing.expectEqualStrings("ghostty --gtk-single-instance=true", command(e.exec, &buf));
    try std.testing.expect(parse("[Desktop Entry]\nType=Link\nName=x\nExec=y\n") == null);
}

test "windows find their app: StartupWMClass, then file id, then ignoring case, then last part" {
    var a: Apps = .init();
    defer a.deinit();
    const gpa = a.arena.allocator();
    try a.entries.append(gpa, .{ .id = "com.mitchellh.ghostty", .name = "Ghostty", .exec = "ghostty", .icon = "com.mitchellh.ghostty" });
    try a.entries.append(gpa, .{ .id = "brave-browser", .name = "Brave", .exec = "brave", .wm_class = "brave-browser", .icon = "brave-browser" });
    try a.entries.append(gpa, .{ .id = "org.kde.dolphin", .name = "Dolphin", .exec = "dolphin" });
    // A second file for the same app (Brave ships two): StartupWMClass decides before ids.
    try a.entries.append(gpa, .{ .id = "com.brave.Browser", .name = "Brave", .exec = "brave", .wm_class = "brave-browser" });
    try std.testing.expectEqual(@as(?usize, 1), a.forAppId("brave-browser"));
    try a.pinned.append(gpa, 3);
    try std.testing.expectEqual(@as(?usize, 3), a.forAppId("brave-browser"));
    a.pinned.clearRetainingCapacity();
    // A class that is another entry's file id but this one's StartupWMClass.
    try a.entries.append(gpa, .{ .id = "discord", .name = "Old Discord", .exec = "discord" });
    try a.entries.append(gpa, .{ .id = "com.discordapp.Discord", .name = "Discord", .exec = "flatpak run com.discordapp.Discord", .wm_class = "discord", .icon = "com.discordapp.Discord" });
    try a.entries.append(gpa, .{ .id = "t3code", .name = "T3 Code", .exec = "t3", .wm_class = "t3code", .icon = "/home/u/.local/share/icons/t3.png" });
    try std.testing.expectEqual(@as(?usize, 0), a.forAppId("com.mitchellh.ghostty"));
    try std.testing.expectEqual(@as(?usize, 1), a.forAppId("brave-browser"));
    try std.testing.expectEqual(@as(?usize, 1), a.forAppId("Brave-browser"));
    try std.testing.expectEqual(@as(?usize, 5), a.forAppId("discord"));
    try std.testing.expectEqual(@as(?usize, 0), a.forAppId("COM.MITCHELLH.GHOSTTY"));
    try std.testing.expectEqual(@as(?usize, 2), a.forAppId("dolphin"));
    try std.testing.expectEqual(@as(?usize, null), a.forAppId("unknown"));
    try std.testing.expectEqual(@as(?usize, null), a.forAppId(""));
    // Hyprland's initial class when the class has changed since.
    try std.testing.expectEqual(@as(?usize, 6), a.forWindow("T3 Code - project", "t3code"));
    // Icons: Icon=, else the id; a window without an entry uses its class.
    try std.testing.expectEqualStrings("brave-browser", a.iconFor(1, "x"));
    try std.testing.expectEqualStrings("org.kde.dolphin", a.iconFor(2, "x"));
    try std.testing.expectEqualStrings("/home/u/.local/share/icons/t3.png", a.iconFor(6, "x"));
    try std.testing.expectEqualStrings("kdesystemsettings", a.iconFor(null, "kdesystemsettings"));
}

test "Icon= is read" {
    const e = parse("[Desktop Entry]\nType=Application\nName=Brave\nExec=brave\nIcon=brave-browser\nIcon[de]=nope\n").?;
    try std.testing.expectEqualStrings("brave-browser", e.icon);
}
