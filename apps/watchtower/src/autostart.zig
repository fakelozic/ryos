//! The apps that open when the person signs in, from the .desktop files in the autostart folders,
//! and the switch for each. Only the person's own folder is ever written to.

const std = @import("std");
const zui = @import("zui");
const sys = zui.os.sys;
const private_file = zui.os.private_file;
const facts = @import("facts.zig");
const Allocator = std.mem.Allocator;

pub const Entry = struct {
    /// "notes.desktop".
    file: []const u8,
    name: []const u8,
    icon: []const u8 = "",
    /// What it runs, "notes", or "" when that can't be told from its line.
    program: []const u8 = "",
    on: bool,
};

/// The program in a command line, a .desktop file's or a running process's, without its folder. For
/// a script that is the script. "" where the line says too little: "sh -c …", "flatpak run …".
pub fn programOf(line: []const u8) []const u8 {
    var rest = std.mem.trimStart(u8, line, " ");
    var script = false;
    while (rest.len > 0) {
        const quoted = rest[0] == '"';
        const from = rest[@intFromBool(quoted)..];
        const end = std.mem.findScalar(u8, from, if (quoted) '"' else ' ') orelse from.len;
        const word = from[0..end];
        rest = std.mem.trimStart(u8, from[@min(from.len, end + 1)..], " ");
        const name = std.fs.path.basename(word);
        if (script) {
            if (word.len > 1 and word[0] == '-') {
                if (std.mem.eql(u8, word, "-c") or std.mem.eql(u8, word, "-m") or std.mem.eql(u8, word, "-e")) return "";
                continue;
            }
            return name;
        }
        if (std.mem.eql(u8, name, "env") or (!quoted and std.mem.findScalar(u8, word, '=') != null)) continue;
        if (std.mem.eql(u8, name, "flatpak")) return "";
        for ([_][]const u8{ "sh", "bash", "dash", "zsh", "perl", "ruby", "node" }) |w| script = script or std.mem.eql(u8, name, w);
        script = script or std.mem.startsWith(u8, name, "python");
        if (!script) return name;
    }
    return "";
}

pub const Folders = struct {
    /// ~/.config/autostart.
    mine: []const u8,
    /// Those of the whole PC, the first counts.
    others: []const []const u8,
    /// "KDE", or more of them with ":" between.
    desktop: []const u8 = "",
    /// Watchtower's own .desktop file, "" when it has none.
    own: []const u8 = "",

    pub fn fromEnv(a: Allocator, env: sys.Environ) error{OutOfMemory}!Folders {
        const mine = if (env.folder("XDG_CONFIG_HOME")) |c| try std.fs.path.join(a, &.{ c, "autostart" }) else try std.fs.path.join(a, &.{ env.folder("HOME") orelse "/nonexistent", ".config/autostart" });
        var others: std.ArrayList([]const u8) = .empty;
        var dirs = std.mem.splitScalar(u8, env.get("XDG_CONFIG_DIRS") orelse "/etc/xdg", ':');
        while (dirs.next()) |d| if (d.len > 0 and d[0] == '/') try others.append(a, try std.fs.path.join(a, &.{ d, "autostart" }));
        const own = for ((try @import("names.zig").Folders.fromEnv(a, env)).dirs) |d| {
            const p = try std.fs.path.join(a, &.{ d, own_file });
            if (read(a, p) != null) break p;
        } else "";
        return .{ .mine = mine, .others = others.items, .desktop = env.get("XDG_CURRENT_DESKTOP") orelse "", .own = own };
    }

    /// All a person would call an app, by name.
    pub fn list(f: *const Folders, a: Allocator) error{OutOfMemory}![]Entry {
        var names: std.StringArrayHashMapUnmanaged(void) = .empty;
        for (0..f.others.len + 1) |i| {
            var dir = facts.Folder.at(if (i == 0) f.mine else f.others[i - 1]) orelse continue;
            defer dir.close();
            while (dir.next()) |n| if (std.mem.endsWith(u8, n, ".desktop") and !names.contains(n)) try names.put(a, try a.dupe(u8, n), {});
        }
        var out: std.ArrayList(Entry) = .empty;
        var own = false;
        for (names.keys()) |n| {
            const mine: ?Desktop = if (try f.text(a, f.mine, n)) |t| parse(t) else null;
            const theirs: ?Desktop = if (try f.shared(a, n)) |t| parse(t) else null;
            // A link that leads nowhere, a folder, or what may not be read.
            const base = theirs orelse mine orelse continue;
            const top = mine orelse base;
            // One that only says "not this" of something no longer there.
            const full = if (top.exec) top else base;
            if (!full.exec or full.name.len == 0) continue;
            if (base.quiet or !base.fits(f.desktop)) continue;
            own = own or std.mem.eql(u8, n, own_file);
            try out.append(a, .{ .file = n, .name = full.name, .icon = full.icon, .program = programOf(full.line), .on = !top.off });
        }
        if (!own and f.own.len > 0) if (read(a, f.own)) |t| {
            const d = parse(t);
            try out.append(a, .{ .file = own_file, .name = d.name, .icon = d.icon, .program = programOf(d.line), .on = false });
        };
        std.mem.sort(Entry, out.items, {}, struct {
            fn before(_: void, x: Entry, y: Entry) bool {
                const c = std.ascii.orderIgnoreCase(x.name, y.name);
                return if (c != .eq) c == .lt else std.mem.lessThan(u8, x.file, y.file);
            }
        }.before);
        return out.items;
    }

    fn text(f: *const Folders, a: Allocator, dir: []const u8, name: []const u8) error{OutOfMemory}!?[]const u8 {
        _ = f;
        return read(a, try std.fs.path.join(a, &.{ dir, name }));
    }
    fn shared(f: *const Folders, a: Allocator, name: []const u8) error{OutOfMemory}!?[]const u8 {
        for (f.others) |d| if (try f.text(a, d, name)) |t| return t;
        return null;
    }

    /// Turns `file` on or off, for this person only.
    pub fn set(f: *const Folders, gpa: Allocator, file: []const u8, on: bool) !void {
        if (std.mem.findScalar(u8, file, '/') != null) return error.BadName;
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const mine = try f.text(a, f.mine, file);
        const theirs = try f.shared(a, file);
        const path = try sys.Path.join(&.{ f.mine, file });
        // What can't be read, but is there, would be lost.
        if (mine == null) if (sys.stat(path.z(), true)) |_| return error.Unreadable else |_| {};
        const now = if (mine) |m| parse(m) else null;
        if (on) {
            // One that is off for everybody needs a file of the person's own that says yes.
            if (theirs) |t| if (!parse(t).off) {
                // Nothing of the person's own in it but the "no": the PC's counts again.
                if (mine == null) return;
                if (!now.?.exec or std.mem.eql(u8, try with(a, mine.?, true), try with(a, t, true))) return sys.unlink(path.z());
            };
        }
        const from = if (mine != null and (now.?.exec or theirs == null)) mine.? else theirs orelse blk: {
            if (!std.mem.eql(u8, file, own_file) or f.own.len == 0) return error.Gone;
            break :blk read(a, f.own) orelse return error.Gone;
        };
        // For one of the PC's a short "no" is enough: what it says otherwise stays the PC's.
        const out = if (!on and theirs != null and (mine == null or !now.?.exec)) try a.print("[Desktop Entry]\nType=Application\nName={s}\nHidden=true\n", .{parse(theirs.?).name}) else try with(a, from, on);
        try sys.makePath(f.mine, 0o755);
        try private_file.replace(path.slice(), out);
    }
};

const own_file = "watchtower.desktop";

fn read(a: Allocator, path: []const u8) ?[]const u8 {
    const p = sys.Path.from(path) catch return null;
    return private_file.readAlloc(a, p.z(), 256 << 10, null) catch null;
}

const Desktop = struct {
    name: []const u8 = "",
    icon: []const u8 = "",
    exec: bool = false,
    line: []const u8 = "",
    off: bool = false,
    /// Part of the desktop, not an app.
    quiet: bool = false,
    only: []const u8 = "",
    never: []const u8 = "",

    fn fits(d: *const Desktop, desktop: []const u8) bool {
        if (d.never.len > 0 and shares(d.never, desktop)) return false;
        return d.only.len == 0 or shares(d.only, desktop);
    }
    fn shares(list: []const u8, desktop: []const u8) bool {
        var x = std.mem.tokenizeScalar(u8, list, ';');
        while (x.next()) |w| {
            var y = std.mem.tokenizeScalar(u8, desktop, ':');
            while (y.next()) |v| if (std.ascii.eqlIgnoreCase(w, v)) return true;
        }
        return false;
    }
};

/// The lines of the one part that counts, each with its key and value.
const Lines = struct {
    it: std.mem.SplitIterator(u8, .scalar),
    ours: bool = false,

    fn of(t: []const u8) Lines {
        return .{ .it = std.mem.splitScalar(u8, t, '\n') };
    }
    const Line = struct { raw: []const u8, key: []const u8 = "", value: []const u8 = "", head: bool = false };
    fn next(l: *Lines) ?Line {
        const raw = l.it.next() orelse return null;
        const t = std.mem.trim(u8, raw, " \t\r");
        if (t.len > 0 and t[0] == '[') {
            l.ours = std.mem.eql(u8, t, "[Desktop Entry]");
            return .{ .raw = raw, .head = l.ours };
        }
        if (!l.ours or t.len == 0 or t[0] == '#') return .{ .raw = raw };
        const k, const v = std.mem.cutScalar(u8, t, '=') orelse return .{ .raw = raw };
        return .{ .raw = raw, .key = std.mem.trim(u8, k, " \t"), .value = std.mem.trim(u8, v, " \t") };
    }
};

fn parse(t: []const u8) Desktop {
    var d: Desktop = .{};
    var lines: Lines = .of(t);
    while (lines.next()) |l| {
        const yes = std.ascii.eqlIgnoreCase(l.value, "true");
        if (std.mem.eql(u8, l.key, "Name")) d.name = l.value;
        if (std.mem.eql(u8, l.key, "Icon")) d.icon = l.value;
        if (std.mem.eql(u8, l.key, "Exec")) {
            d.exec = l.value.len > 0;
            d.line = l.value;
        }
        if (std.mem.eql(u8, l.key, "Hidden")) d.off = d.off or yes;
        if (std.mem.eql(u8, l.key, gnome)) d.off = d.off or std.ascii.eqlIgnoreCase(l.value, "false");
        if (std.mem.eql(u8, l.key, "NoDisplay")) d.quiet = yes;
        if (std.mem.eql(u8, l.key, "OnlyShowIn")) d.only = l.value;
        if (std.mem.eql(u8, l.key, "NotShowIn")) d.never = l.value;
    }
    return d;
}
const gnome = "X-GNOME-Autostart-enabled";

/// The same text, turned on or off; all else in it stays.
fn with(a: Allocator, t: []const u8, on: bool) error{OutOfMemory}![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var lines: Lines = .of(std.mem.trimEnd(u8, t, "\n"));
    while (lines.next()) |l| {
        if (std.mem.eql(u8, l.key, "Hidden") or std.mem.eql(u8, l.key, gnome)) continue;
        try out.appendSlice(a, l.raw);
        try out.append(a, '\n');
        if (l.head and !on) try out.appendSlice(a, "Hidden=true\n");
    }
    return out.items;
}

const testing = std.testing;

test "the program in a line" {
    for ([_][2][]const u8{
        .{ "notes", "notes" },
        .{ "/usr/bin/notes --hidden %U", "notes" },
        .{ "\"/opt/My Notes/notes\" --hidden", "notes" },
        .{ "env LANG=C GDK_SCALE=2 notes", "notes" },
        .{ "/usr/bin/python3 -Es /usr/bin/firewall-applet", "firewall-applet" },
        .{ "bash /home/sam/start.sh", "start.sh" },
        .{ "sh -c \"sleep 5; notes\"", "" },
        .{ "python3 -m notes", "" },
        .{ "/usr/bin/flatpak run --command=notes org.made.Up", "" },
        .{ "python3", "" },
        .{ "  ", "" },
        .{ "", "" },
        .{ "\"", "" },
    }) |c| try testing.expectEqualStrings(c[1], programOf(c[0]));
}

test "the list: the PC's and the person's own, without parts of the desktop" {
    const dir = private_file.testing_dir;
    const root = try dir.make("watchtower-autostart");
    defer dir.removeTree(root.slice()) catch {};
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const f: Folders = .{ .mine = try a.print("{s}/mine/autostart", .{root.slice()}), .others = &.{try a.print("{s}/pc", .{root.slice()})}, .desktop = "KDE", .own = try a.print("{s}/apps/watchtower.desktop", .{root.slice()}) };
    const files = [_][2][]const u8{
        .{ "pc/applet.desktop", "[Desktop Entry]\nName=Applet\nName[de]=Kleines\nExec=applet\nIcon=ap\n" },
        .{ "pc/panel.desktop", "[Desktop Entry]\nName=Panel\nExec=panel\nNoDisplay=true\n" },
        .{ "pc/other.desktop", "[Desktop Entry]\nName=Other\nExec=other\nOnlyShowIn=GNOME;XFCE;\n" },
        .{ "pc/here.desktop", "[Desktop Entry]\nName=Here\nExec=here\nOnlyShowIn=GNOME;KDE;\n" },
        .{ "mine/autostart/chat.desktop", "[Desktop Entry]\nName=Chat\nExec=chat --quiet\nX-GNOME-Autostart-enabled=false\n[Desktop Action new]\nName=New\nHidden=true\n" },
        .{ "mine/autostart/old.desktop", "[Desktop Entry]\nName=Old\nHidden=true\n" },
        .{ "mine/autostart/here.desktop", "[Desktop Entry]\nHidden=true\n" },
        .{ "apps/watchtower.desktop", "[Desktop Entry]\nName=Watchtower\nExec=watchtower\n" },
    };
    for (files) |x| {
        const p = try sys.Path.join(&.{ root.slice(), x[0] });
        try sys.makePath(p.parent().?, 0o700);
        try private_file.replaceQuick(p.slice(), x[1]);
    }
    const Check = struct {
        fn is(g: *const Folders, al: Allocator, comptime want: []const u8) !void {
            var out: std.ArrayList(u8) = .empty;
            for (try g.list(al)) |e| try out.appendSlice(al, try al.print("{s}{s} ", .{ e.name, if (e.on) "+" else "-" }));
            try testing.expectEqualStrings(want, out.items);
        }
        fn text(g: *const Folders, al: Allocator, name: []const u8) !?[]const u8 {
            return g.text(al, g.mine, name);
        }
    };
    try Check.is(&f, a, "Applet+ Chat- Here- Watchtower- ");
    // Off and on again: nothing is left behind.
    try f.set(testing.allocator, "applet.desktop", false);
    try testing.expectEqualStrings("[Desktop Entry]\nType=Application\nName=Applet\nHidden=true\n", (try Check.text(&f, a, "applet.desktop")).?);
    try Check.is(&f, a, "Applet- Chat- Here- Watchtower- ");
    try f.set(testing.allocator, "applet.desktop", true);
    try testing.expect(try Check.text(&f, a, "applet.desktop") == null);
    try f.set(testing.allocator, "applet.desktop", true);
    try f.set(testing.allocator, "here.desktop", true);
    try f.set(testing.allocator, "watchtower.desktop", true);
    // The person's own keeps all else it says, also in its other parts.
    try f.set(testing.allocator, "chat.desktop", true);
    try testing.expectEqualStrings("[Desktop Entry]\nName=Chat\nExec=chat --quiet\n[Desktop Action new]\nName=New\nHidden=true\n", (try Check.text(&f, a, "chat.desktop")).?);
    try Check.is(&f, a, "Applet+ Chat+ Here+ Watchtower+ ");
    try f.set(testing.allocator, "chat.desktop", false);
    try testing.expectEqualStrings("[Desktop Entry]\nHidden=true\nName=Chat\nExec=chat --quiet\n[Desktop Action new]\nName=New\nHidden=true\n", (try Check.text(&f, a, "chat.desktop")).?);
    try f.set(testing.allocator, "watchtower.desktop", false);
    try Check.is(&f, a, "Applet+ Chat- Here+ Watchtower- ");
    try testing.expectError(error.BadName, f.set(testing.allocator, "../x.desktop", true));
    try testing.expectError(error.Gone, f.set(testing.allocator, "nobody.desktop", true));
}

test "what can't be read in the folder is left out, and never written over" {
    const dir = private_file.testing_dir;
    const root = try dir.make("watchtower-autostart-odd");
    defer dir.removeTree(root.slice()) catch {};
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const f: Folders = .{ .mine = try a.print("{s}/mine", .{root.slice()}), .others = &.{try a.print("{s}/pc", .{root.slice()})} };
    try sys.makePath(try a.print("{s}/folder.desktop", .{f.mine}), 0o700);
    try sys.makePath(f.others[0], 0o700);
    _ = try sys.check(std.os.linux.symlink("/nowhere/at/all.desktop", try a.printSentinel("{s}/link.desktop", .{f.mine}, 0)));
    const big = try a.alloc(u8, 300 << 10);
    @memset(big, 'x');
    try private_file.replaceQuick(try a.print("{s}/big.desktop", .{f.mine}), big);
    try private_file.replaceQuick(try a.print("{s}/big.desktop", .{f.others[0]}), "[Desktop Entry]\nName=Big\nExec=big\n");
    try private_file.replaceQuick(try a.print("{s}/notes.desktop", .{f.mine}), "[Desktop Entry]\nName=Notes\nExec=notes\n");
    const list = try f.list(a);
    try testing.expectEqual(@as(usize, 2), list.len);
    try testing.expectEqualStrings("Big", list[0].name);
    try testing.expectEqualStrings("Notes", list[1].name);
    try testing.expectError(error.Unreadable, f.set(testing.allocator, "big.desktop", false));
}

test "one that is off for everybody can be switched on, and off again" {
    const dir = private_file.testing_dir;
    const root = try dir.make("watchtower-autostart-off");
    defer dir.removeTree(root.slice()) catch {};
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const f: Folders = .{ .mine = try a.print("{s}/mine", .{root.slice()}), .others = &.{try a.print("{s}/pc", .{root.slice()})} };
    try sys.makePath(f.others[0], 0o700);
    try private_file.replaceQuick(try a.print("{s}/sync.desktop", .{f.others[0]}), "[Desktop Entry]\nName=Sync\nExec=sync --all\nX-GNOME-Autostart-enabled=false\n");
    for ([_]bool{ true, false, true, false }) |on| {
        try testing.expectEqual(!on, (try f.list(a))[0].on);
        try f.set(testing.allocator, "sync.desktop", on);
        const now = (try f.list(a))[0];
        try testing.expectEqual(on, now.on);
        try testing.expectEqualStrings("Sync", now.name);
        try testing.expectEqualStrings("sync", now.program);
    }
}
