//! What the `.desktop` files of the apps on this computer say: their names and their icons.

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

const testing = std.testing;

test "a .desktop file: its own name, not an action's or a translation" {
    const e = parse("# x\n[Desktop Entry]\nName[de]=Notizen\nName=Notes\nIcon = notes\nNoDisplay=true\n[Desktop Action new]\nName=New note\n").?;
    try testing.expectEqualStrings("Notes", e.name);
    try testing.expectEqualStrings("notes", e.icon);
    try testing.expect(e.hidden);
    try testing.expectEqual(@as(?Entry, null), parse("[Other]\nName=x\n"));
}
