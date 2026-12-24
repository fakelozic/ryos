//! What a question for root says. The title alone tells what will happen: "Change the time zone?". A small line comes
//! only where it isn't enough: a program from an unusual place, or one that is told more than its name.

const std = @import("std");

const eql = std.mem.eql;
const starts = std.mem.startsWith;

pub const Said = struct { title: []const u8, words: []const u8 = "", yes: []const u8 = "Allow" };

/// By how the name of the action begins; the longer one comes first. Then the title, and the button: that one still says
/// what it is about when the title makes room for "Wrong password". What isn't here is said in polkit's own words.
const known = [_][3][]const u8{
    .{ "org.freedesktop.timedate1.set-timezone", "Change the time zone?", "Change time zone" },
    .{ "org.freedesktop.timedate1.set-ntp", "Change how the time is set?", "Change" },
    .{ "org.freedesktop.timedate1.set-", "Change the time?", "Change time" },
    .{ "org.freedesktop.hostname1.set-", "Change the device name?", "Change name" },
    .{ "org.freedesktop.locale1.set-locale", "Change the language?", "Change language" },
    .{ "org.freedesktop.locale1.set-keyboard", "Change the keyboard layout?", "Change layout" },
    .{ "org.freedesktop.login1.reboot", "Restart?", "Restart" },
    .{ "org.freedesktop.login1.power-off", "Shut down?", "Shut down" },
    .{ "org.freedesktop.login1.suspend", "Put it to sleep?", "Sleep" },
    .{ "org.freedesktop.NetworkManager.settings.modify", "Change network settings?", "Change network" },
    .{ "org.freedesktop.NetworkManager.", "Change the network?", "Change network" },
    .{ "org.freedesktop.Flatpak.app-install", "Install an app?", "Install app" },
    .{ "org.freedesktop.Flatpak.install-bundle", "Install an app?", "Install app" },
    .{ "org.freedesktop.Flatpak.runtime-install", "Install what an app needs?", "Install" },
    .{ "org.freedesktop.Flatpak.app-uninstall", "Remove an app?", "Remove app" },
    .{ "org.freedesktop.Flatpak.app-update", "Update apps?", "Update apps" },
    .{ "org.freedesktop.Flatpak.runtime-update", "Update apps?", "Update apps" },
    .{ "org.freedesktop.udisks2.filesystem-mount", "Open a drive?", "Open drive" },
    .{ "org.freedesktop.udisks2.filesystem-unmount", "Eject a drive?", "Eject drive" },
    .{ "org.freedesktop.udisks2.eject-media", "Eject a drive?", "Eject drive" },
    .{ "org.freedesktop.udisks2.power-off-drive", "Eject a drive?", "Eject drive" },
    .{ "org.freedesktop.udisks2.encrypted-unlock", "Unlock an encrypted drive?", "Unlock drive" },
    .{ "org.freedesktop.udisks2.ata-secure-erase", "Erase a drive?", "Erase drive" },
    .{ "org.freedesktop.udisks2.nvme-sanitize", "Erase a drive?", "Erase drive" },
    .{ "org.freedesktop.udisks2.nvme-format-namespace", "Erase a drive?", "Erase drive" },
    // Formatting is one of these.
    .{ "org.freedesktop.udisks2.modify-device", "Change or erase a drive?", "Change drive" },
    .{ "org.freedesktop.accounts.", "Change a user account?", "Change account" },
};

/// Programs from here came with the system or a package.
const usual = [_][]const u8{ "/usr/bin/", "/usr/sbin/", "/bin/", "/sbin/" };

/// So long a title may be: two lines beside an app's icon.
const long = 46;

/// `line`: how a program was started, if polkit says so. `buf` holds what it gives back.
pub fn say(buf: []u8, action: []const u8, message: []const u8, line: []const u8) Said {
    for (known) |k| if (starts(u8, action, k[0])) return .{ .title = k[1], .yes = k[2] };
    var w: std.Io.Writer = .fixed(buf);
    if (program(message)) |path| {
        const name = path[if (std.mem.findScalarLast(u8, path, '/')) |i| i + 1 else 0..];
        const plain = for (usual) |u| {
            if (eql(u8, path[0 .. path.len - name.len], u)) break true;
        } else false;
        // Its name alone would hide what else it is told.
        const more = if (line.len > 0 and !eql(u8, line, path) and !eql(u8, line, name)) line else if (!plain) path else "";
        if (name.len > 0 and name.len + 13 <= long) {
            w.print("Run {s} as root?", .{name}) catch return whole(buf, message);
            return .{ .title = w.buffered(), .words = more, .yes = "Run as root" };
        }
        return .{ .title = "Run this as root?", .words = if (line.len > 0) line else path, .yes = "Run as root" };
    }
    const rest = task(message) orelse return whole(buf, message);
    if (rest.len + 1 > long or rest.len == 0) return whole(buf, message);
    w.print("{c}{s}?", .{ std.ascii.toUpper(rest[0]), rest[1..] }) catch return whole(buf, message);
    return .{ .title = w.buffered() };
}

fn whole(buf: []u8, message: []const u8) Said {
    const title = "Run this task as root?";
    const rest = task(message) orelse return .{ .title = title, .words = message };
    if (rest.len == 0) return .{ .title = title };
    const words = std.fmt.bufPrint(buf, "{c}{s}.", .{ std.ascii.toUpper(rest[0]), rest[1..] }) catch return .{ .title = title, .words = message };
    return .{ .title = title, .words = words };
}

/// What comes after polkit's usual beginning.
fn task(message: []const u8) ?[]const u8 {
    for ([_][]const u8{ "Authentication is required to ", "Authentication is needed to " }) |p| {
        if (starts(u8, message, p)) return std.mem.trimEnd(u8, message[p.len..], ".");
    }
    return null;
}

/// The program that pkexec would run as root. It names it between a ` and a '.
fn program(message: []const u8) ?[]const u8 {
    const rest = task(message) orelse return null;
    const user = "' as the super user";
    if (!starts(u8, rest, "run `") or !std.mem.endsWith(u8, rest, user)) return null;
    return rest["run `".len .. rest.len - user.len];
}

const t = std.testing;

fn is(title: []const u8, words: []const u8, action: []const u8, message: []const u8, line: []const u8) !void {
    var b: [300]u8 = undefined;
    const s = say(&b, action, message, line);
    try t.expectEqualStrings(title, s.title);
    try t.expectEqualStrings(words, s.words);
}

test "the title says what will happen" {
    try is("Change the time zone?", "", "org.freedesktop.timedate1.set-timezone", "Ein Passwort ist nötig.", "");
    try is("Change the time?", "", "org.freedesktop.timedate1.set-time", "", "");
    try is("Start 'cups.service'?", "", "org.freedesktop.systemd1.manage-units", "Authentication is required to start 'cups.service'.", "");
    // What is too long for a title is the line below it. Another language stays as it is.
    const much = "o a great many things to a great many files and drives.";
    try is("Run this task as root?", "D" ++ much, "org.example", "Authentication is required to d" ++ much, "");
    // Nor is anything cut off that doesn't fit.
    const endless = "Authentication is required to " ++ @as([400]u8, @splat('a'));
    try is("Run this task as root?", endless, "org.example", endless, "");
    try is("Run this task as root?", "Ein Passwort ist nötig.", "org.example", "Ein Passwort ist nötig.", "");
    try is("Run this task as root?", "", "org.example", "Authentication is required to ", "");
}

test "a program that would run as root is named, and nothing of it is hidden" {
    const a = "org.freedesktop.policykit.exec";
    const id = "Authentication is needed to run `/usr/bin/id' as the super user";
    try is("Run id as root?", "", a, id, "");
    try is("Run id as root?", "", a, id, "/usr/bin/id");
    try is("Run id as root?", "/usr/bin/id -u root", a, id, "/usr/bin/id -u root");
    try is("Run id as root?", "/tmp/id", a, "Authentication is needed to run `/tmp/id' as the super user", "");
    try is("Run id as root?", "/usr/bin/../../tmp/id", a, "Authentication is needed to run `/usr/bin/../../tmp/id' as the super user", "");
    try is("Run it's `me` id as root?", "", a, "Authentication is needed to run `/usr/bin/it's `me` id' as the super user", "");
    var b: [300]u8 = undefined;
    try t.expectEqualStrings("Run as root", say(&b, a, id, "").yes);
    try t.expectEqualStrings("Restart", say(&b, "org.freedesktop.login1.reboot", "", "").yes);
    try t.expectEqualStrings("Allow", say(&b, "org.example", "Authentication is required to do it.", "").yes);
    // For somebody else than root it isn't said to be for root.
    try is("Run `/usr/bin/id' as mia?", "", a, "Authentication is needed to run `/usr/bin/id' as mia", "");
    const name = "a-program-with-a-name-that-is-much-too-long-for-this";
    try is("Run this as root?", "/usr/bin/" ++ name, a, "Authentication is needed to run `/usr/bin/" ++ name ++ "' as the super user", "");
}
