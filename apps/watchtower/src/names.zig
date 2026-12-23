//! From what Linux calls things to what people call them: which app a systemd unit is, by its
//! .desktop file, and what a process does, in a few plain words.

const std = @import("std");
const zui = @import("zui");
const sys = zui.os.sys;

/// What a .desktop file says.
pub const Entry = struct {
    name: []const u8,
    icon: []const u8,
    /// Not in the menu: a helper, not an app.
    hidden: bool,
};

/// The folders with .desktop files, the person's own first.
pub const Folders = struct {
    dirs: []const []const u8,

    pub fn fromEnv(a: std.mem.Allocator, env: sys.Environ) error{OutOfMemory}!Folders {
        var list: std.ArrayList([]const u8) = .empty;
        if (env.folder("XDG_DATA_HOME")) |d| {
            try list.append(a, try std.fs.path.join(a, &.{ d, "applications" }));
        } else if (env.folder("HOME")) |h| try list.append(a, try std.fs.path.join(a, &.{ h, ".local/share/applications" }));
        var dirs = std.mem.splitScalar(u8, env.get("XDG_DATA_DIRS") orelse "/usr/local/share:/usr/share", ':');
        while (dirs.next()) |d| if (d.len > 0 and d[0] == '/') {
            const path = try std.fs.path.join(a, &.{ std.mem.trimEnd(u8, d, "/"), "applications" });
            for (list.items) |have| {
                if (std.mem.eql(u8, have, path)) break;
            } else try list.append(a, path);
        };
        return .{ .dirs = list.items };
    }

    /// The .desktop file of `id`, its words in `a`.
    pub fn find(f: Folders, a: std.mem.Allocator, id: []const u8) ?Entry {
        if (id.len == 0 or std.mem.findScalar(u8, id, '/') != null) return null;
        var name: [300]u8 = undefined;
        const file = std.fmt.bufPrint(&name, "{s}.desktop", .{id}) catch return null;
        for (f.dirs) |d| {
            const path = sys.Path.join(&.{ d, file }) catch continue;
            const text = zui.os.private_file.readAlloc(a, path.z(), 256 << 10, null) catch continue;
            return parse(text) orelse continue;
        }
        return null;
    }
};

pub fn parse(text: []const u8) ?Entry {
    var e: Entry = .{ .name = "", .icon = "", .hidden = false };
    var ours = false;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0 or line[0] == '#') continue;
        if (line[0] == '[') {
            if (ours) break;
            ours = std.mem.eql(u8, line, "[Desktop Entry]");
            continue;
        }
        if (!ours) continue;
        const key, const value = std.mem.cutScalar(u8, line, '=') orelse continue;
        const k = std.mem.trim(u8, key, " \t");
        const v = std.mem.trim(u8, value, " \t");
        if (std.mem.eql(u8, k, "Name")) e.name = v;
        if (std.mem.eql(u8, k, "Icon")) e.icon = v;
        if (std.mem.eql(u8, k, "NoDisplay") or std.mem.eql(u8, k, "Hidden")) e.hidden = e.hidden or std.mem.eql(u8, v, "true");
    }
    return if (e.name.len > 0) e else null;
}

/// The names a unit may have as a .desktop file, the likeliest first: "app-flatpak-org.x.Y-123.scope"
/// is "flatpak-org.x.Y-123", then "flatpak-org.x.Y", then "org.x.Y". In `out`, pointing into `buf`.
pub fn candidates(unit: []const u8, buf: *[256]u8, out: *[8][]const u8) []const []const u8 {
    var id = unit;
    for ([_][]const u8{ ".service", ".scope", ".slice" }) |end| if (std.mem.endsWith(u8, id, end)) {
        id = id[0 .. id.len - end.len];
        break;
    };
    if (std.mem.cutPrefix(u8, id, "app-")) |rest| {
        id = rest;
    } else if (std.mem.cutPrefix(u8, id, "dbus-")) |rest| {
        // dbus-:1.2-org.x.Y@0: started because someone asked for it by name.
        const dash = std.mem.findScalar(u8, rest, '-') orelse return out[0..0];
        id = rest[dash + 1 ..];
    }
    if (std.mem.findScalar(u8, id, '@')) |i| id = id[0..i];
    id = unescape(id, buf);
    var n: usize = 0;
    out[n] = id;
    n += 1;
    // Numbers at the end tell two of the same apart.
    while (std.mem.findScalarLast(u8, id, '-')) |i| {
        const tail = id[i + 1 ..];
        if (tail.len == 0) break;
        for (tail) |c| if (!std.ascii.isDigit(c)) break;
        if (std.mem.trim(u8, tail, "0123456789").len > 0) break;
        id = id[0..i];
        if (n == out.len - 1) break;
        out[n] = id;
        n += 1;
    }
    // Then who started it ("flatpak-", "gnome-").
    if (std.mem.findScalar(u8, id, '-')) |i| {
        out[n] = id[i + 1 ..];
        n += 1;
    }
    return out[0..n];
}

/// systemd writes a "-" in a name as "\x2d".
fn unescape(s: []const u8, buf: *[256]u8) []const u8 {
    var n: usize = 0;
    var i: usize = 0;
    while (i < s.len and n < buf.len) : (n += 1) {
        if (i + 4 <= s.len and s[i] == '\\' and s[i + 1] == 'x') if (std.fmt.parseInt(u8, s[i + 2 ..][0..2], 16) catch null) |c| {
            buf[n] = c;
            i += 4;
            continue;
        };
        buf[n] = s[i];
        i += 1;
    }
    return buf[0..n];
}

/// Services that belong to what you see: windows, panel, wallpaper.
pub fn isDesktop(unit: []const u8) bool {
    for ([_][]const u8{ "plasma-kwin", "plasma-plasmashell", "plasma-kded", "plasma-ksmserver", "plasma-xdg", "xdg-desktop-portal", "org.gnome.Shell", "gnome-shell" }) |p| {
        if (std.mem.startsWith(u8, unit, p)) return true;
    }
    return false;
}

const Known = struct { []const u8, []const u8 };

/// By the name in /proc/PID/stat, which holds 15 letters at most.
const known = [_]Known{
    // Firefox and its family.
    .{ "Web Content", "Ready for a new tab" },
    .{ "Isolated Web Co", "One website" },
    .{ "Isolated Servic", "Helps a website" },
    .{ "WebExtensions", "Add-ons" },
    .{ "Privileged Cont", "Browser's own page" },
    .{ "RDD Process", "Plays video" },
    .{ "Utility Process", "Plays sound" },
    .{ "Socket Process", "Goes online" },
    .{ "GPU Process", "Draws pages" },
    .{ "forkserver", "Starts tabs" },
    // The desktop.
    .{ "kwin_wayland", "Draws windows" },
    .{ "kwin_wayland_wr", "Starts windows" },
    .{ "plasmashell", "Panel, wallpaper" },
    .{ "Xwayland", "Runs older apps" },
    .{ "kded6", "Small desktop jobs" },
    .{ "ksmserver", "Login and logout" },
    .{ "xdg-desktop-por", "File windows" },
    .{ "gnome-shell", "Draws windows" },
    .{ "xsettingsd", "Look of older apps" },
    // Behind the scenes.
    .{ "systemd", "Starts everything" },
    .{ "systemd-journal", "Notes what happens" },
    .{ "systemd-logind", "Who is logged in" },
    .{ "systemd-resolve", "Finds websites" },
    .{ "systemd-udevd", "What you plug in" },
    .{ "systemd-oomd", "Guards the memory" },
    .{ "dbus-broker", "Apps talk through it" },
    .{ "dbus-broker-lau", "Starts dbus-broker" },
    .{ "dbus-daemon", "Apps talk through it" },
    .{ "NetworkManager", "Keeps you online" },
    .{ "wpa_supplicant", "Wi-Fi" },
    .{ "bluetoothd", "Bluetooth" },
    .{ "pipewire", "All sound" },
    .{ "pipewire-pulse", "Sound for older apps" },
    .{ "wireplumber", "Picks the speakers" },
    .{ "rtkit-daemon", "Keeps sound smooth" },
    .{ "baloo_file", "Finds files" },
    .{ "baloorunner", "Finds files" },
    .{ "org_kde_powerde", "Sleep, brightness" },
    .{ "upowerd", "Battery" },
    .{ "polkitd", "Asks for passwords" },
    .{ "polkit-kde-auth", "Asks for passwords" },
    .{ "kwalletd6", "Keeps passwords" },
    .{ "ksecretd", "Keeps passwords" },
    .{ "kactivitymanage", "Recent files" },
    .{ "ksystemstats", "System Monitor" },
    .{ "udisksd", "Disks" },
    .{ "smartd", "Checks the disks" },
    .{ "firewalld", "Firewall" },
    .{ "chronyd", "The right time" },
    .{ "cupsd", "Printing" },
    .{ "avahi-daemon", "Finds printers" },
    .{ "crond", "Timed jobs" },
    .{ "thermald", "Keeps it cool" },
    .{ "tuned", "Speed and power" },
    .{ "irqbalance", "Shares the work" },
    .{ "dockerd", "Docker" },
    .{ "containerd", "Docker" },
    .{ "gvfsd", "Folders far away" },
    .{ "ssh-agent", "Keeps your keys" },
    .{ "gcr-ssh-agent", "Keeps your keys" },
    .{ "auditd", "Security notes" },
    .{ "accounts-daemon", "User accounts" },
    // In a terminal.
    .{ "bash", "Runs commands" },
    .{ "zsh", "Runs commands" },
    .{ "fish", "Runs commands" },
    .{ "sh", "Runs commands" },
    .{ "zig", "Builds programs" },
    .{ "cargo", "Builds programs" },
    .{ "rustc", "Builds programs" },
    .{ "ffmpeg", "Converts video" },
    .{ "bwrap", "Keeps it apart" },
    .{ "xdg-dbus-proxy", "Keeps it apart" },
    .{ "chrome_crashpad", "Notes crashes" },
};

/// What a process does, or "". `args` is its command line, the words ended by zeros.
pub fn describe(comm: []const u8, args: []const u8) []const u8 {
    for (known) |k| if (std.mem.eql(u8, k[0], comm)) return k[1];
    // Chrome's family (Slack, Discord, VS Code) says it in a word of its command line.
    if (has(args, "--type=renderer")) return "A window or tab";
    if (has(args, "--type=gpu-process")) return "Draws the window";
    if (has(args, "--type=zygote")) return "Starts the others";
    if (has(args, "network.mojom")) return "Goes online";
    if (has(args, "audio.mojom")) return "Plays sound";
    if (has(args, "video_capture.mojom")) return "Camera and screen";
    if (has(args, "--type=")) return "Small helper";
    return "";
}

fn has(args: []const u8, word: []const u8) bool {
    return std.mem.find(u8, args, word) != null;
}

/// A process's whole name: /proc cuts it at 15 letters, its command line doesn't.
pub fn whole(comm: []const u8, args: []const u8) []const u8 {
    if (comm.len < 15) return comm;
    // Firefox names these itself, so its command line doesn't have them.
    for ([_][]const u8{ "Isolated Web Content", "Isolated Service Worker", "Privileged Content" }) |n| if (std.mem.startsWith(u8, n, comm)) return n;
    const first = args[0 .. std.mem.findScalar(u8, args, 0) orelse args.len];
    const base = first[if (std.mem.findScalarLast(u8, first, '/')) |i| i + 1 else 0..];
    return if (base.len < 60 and std.mem.startsWith(u8, base, comm)) base else comm;
}

const testing = std.testing;

fn expectCandidates(unit: []const u8, want: []const []const u8) !void {
    var buf: [256]u8 = undefined;
    var out: [8][]const u8 = undefined;
    const got = candidates(unit, &buf, &out);
    try testing.expectEqual(want.len, got.len);
    for (want, got) |w, g| try testing.expectEqualStrings(w, g);
}

test "a unit's name gives the .desktop files to try" {
    try expectCandidates("app-flatpak-org.example.Chat-465254463.scope", &.{ "flatpak-org.example.Chat-465254463", "flatpak-org.example.Chat", "org.example.Chat" });
    try expectCandidates("app-org.example.Paint@f9aa199b8ff4.service", &.{"org.example.Paint"});
    try expectCandidates("app-demo\\x2dagent@autostart.service", &.{ "demo-agent", "agent" });
    try expectCandidates("dbus-:1.1-org.example.Chat@0.service", &.{"org.example.Chat"});
    try expectCandidates("term-276784-0.scope", &.{ "term-276784-0", "term-276784", "term" });
    try expectCandidates("app-note.slice", &.{"note"});
}

test "a .desktop file: its own name, not an action's or a translation" {
    const e = parse("# x\n[Desktop Entry]\nName[de]=Notizen\nName=Notes\nIcon = notes\nNoDisplay=true\n[Desktop Action new]\nName=New note\n").?;
    try testing.expectEqualStrings("Notes", e.name);
    try testing.expectEqualStrings("notes", e.icon);
    try testing.expect(e.hidden);
    try testing.expectEqual(@as(?Entry, null), parse("[Other]\nName=x\n"));
}

test "processes: whole names and plain words" {
    try testing.expectEqualStrings("a-very-long-helper-name", whole("a-very-long-hel", "/usr/bin/a-very-long-helper-name\x00-x"));
    try testing.expectEqualStrings("Isolated Web Content", whole("Isolated Web Co", "/app/browser\x00"));
    try testing.expectEqualStrings("One website", describe("Isolated Web Co", ""));
    try testing.expectEqualStrings("A window or tab", describe("chat", "/x/chat\x00--type=renderer\x00"));
    try testing.expectEqualStrings("", describe("chat", "/x/chat\x00"));
    // Two words each: they stand beside the name in a narrow column.
    for (known) |k| try testing.expect(k[0].len <= 15 and k[1].len <= 20);
}
