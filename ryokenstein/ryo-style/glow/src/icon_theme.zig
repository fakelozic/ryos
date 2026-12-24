//! Finding an icon file by name, as the freedesktop Icon Theme spec (0.13) says: the theme's
//! index.theme lists its folders with a size, scale and type; a theme inherits from others
//! (Inherits=), hicolor comes after all of them, and loose files in the base folders
//! (/usr/share/pixmaps too) come last.
//!
//! Base folders, in order: ~/.icons, $XDG_DATA_HOME/icons, then each $XDG_DATA_DIRS/icons.
//! Flatpak's exports are found because Flatpak puts them in XDG_DATA_DIRS
//! (/var/lib/flatpak/exports/share and ~/.local/share/flatpak/exports/share).
//!
//! Sizes are buffer pixels: a 26-logical-pixel icon at scale 2 asks for 52. A folder's pixel
//! size is Size * Scale. Within a theme the best folder wins: exactly the size, then a
//! scalable folder that covers it, then the nearest size (bigger preferred: shrinking looks
//! better than blowing up). The file found is drawn at exactly the size asked for anyway
//! (SVG rendered at it, PNG resampled), so the folder choice only picks the best source.
//!
//! Folders that index.theme lists but that don't exist are dropped once, when the theme is
//! loaded, so a lookup only stats files in folders that are really there.

const std = @import("std");
const sys = @import("zui").os.sys;
const linux = sys.linux;

pub const DirKind = enum { fixed, scalable, threshold };

/// One of a theme's folders, from its own [section] in index.theme.
pub const Dir = struct {
    /// "48x48/apps", relative to the theme's folder.
    path: []const u8,
    size: u16,
    scale: u8 = 1,
    min: u16,
    max: u16,
    threshold: u16 = 2,
    kind: DirKind = .threshold,
    /// Context=Applications.
    apps: bool = false,

    /// How well this folder fits `px` buffer pixels: lower is better, 0 is exact.
    pub fn score(d: Dir, px: u32) u32 {
        const k: u32 = d.scale;
        switch (d.kind) {
            .scalable => {
                const lo = @as(u32, d.min) * k;
                const hi = @as(u32, d.max) * k;
                if (px >= lo and px <= hi) return if (@as(u32, d.size) * k == px) 0 else 1;
                // Outside its range: as far as the nearest end.
                return 2 + if (px < lo) lo - px else (px - hi) * 2;
            },
            .fixed, .threshold => {
                const have = @as(u32, d.size) * k;
                if (have == px) return 0;
                return 2 + if (have > px) have - px else (px - have) * 2;
            },
        }
    }
};

/// What index.theme says.
pub const Index = struct {
    /// Name=, for people.
    name: []const u8 = "",
    /// Inherits=, comma-separated theme ids.
    inherits: []const u8 = "",
    hidden: bool = false,
    dirs: []const Dir = &.{},

    pub fn hasApps(ix: Index) bool {
        for (ix.dirs) |d| if (d.apps) return true;
        return false;
    }
};

/// The longest index.theme read (Papirus' is about 60 KB).
const max_index = 1024 * 1024;
/// Folders kept per theme.
const max_dirs = 4096;

/// Parses index.theme. The slices point into `text` and into memory from `arena`.
pub fn parseIndex(arena: std.mem.Allocator, text: []const u8) error{OutOfMemory}!Index {
    var ix: Index = .{};
    var listed: std.ArrayList([]const u8) = .empty;
    const Section = struct { size: ?u16 = null, scale: u8 = 1, min: ?u16 = null, max: ?u16 = null, threshold: u16 = 2, kind: DirKind = .threshold, apps: bool = false };
    var sections: std.StringHashMapUnmanaged(Section) = .empty;
    var group: []const u8 = "";
    var current: ?*Section = null;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0 or line[0] == '#') continue;
        if (line[0] == '[') {
            if (line[line.len - 1] != ']') continue;
            group = line[1 .. line.len - 1];
            current = null;
            if (!std.mem.eql(u8, group, "Icon Theme")) {
                const got = try sections.getOrPut(arena, group);
                if (!got.found_existing) got.value_ptr.* = .{};
                current = got.value_ptr;
            }
            continue;
        }
        const kv = std.mem.cutScalar(u8, line, '=') orelse continue;
        const key = std.mem.trim(u8, kv[0], " \t");
        const value = std.mem.trim(u8, kv[1], " \t");
        if (current) |s| {
            if (std.mem.eql(u8, key, "Size")) s.size = num(u16, value);
            if (std.mem.eql(u8, key, "Scale")) s.scale = num(u8, value) orelse 1;
            if (std.mem.eql(u8, key, "MinSize")) s.min = num(u16, value);
            if (std.mem.eql(u8, key, "MaxSize")) s.max = num(u16, value);
            if (std.mem.eql(u8, key, "Threshold")) s.threshold = num(u16, value) orelse 2;
            if (std.mem.eql(u8, key, "Context")) s.apps = std.mem.eql(u8, value, "Applications");
            if (std.mem.eql(u8, key, "Type")) {
                if (std.mem.eql(u8, value, "Fixed")) s.kind = .fixed;
                if (std.mem.eql(u8, value, "Scalable")) s.kind = .scalable;
                if (std.mem.eql(u8, value, "Threshold")) s.kind = .threshold;
            }
        } else if (std.mem.eql(u8, group, "Icon Theme")) {
            if (std.mem.eql(u8, key, "Name")) ix.name = value;
            if (std.mem.eql(u8, key, "Inherits")) ix.inherits = value;
            if (std.mem.eql(u8, key, "Hidden")) ix.hidden = std.mem.eql(u8, value, "true");
            if (std.mem.eql(u8, key, "Directories") or std.mem.eql(u8, key, "ScaledDirectories")) {
                var parts = std.mem.splitScalar(u8, value, ',');
                while (parts.next()) |part| {
                    const d = std.mem.trim(u8, part, " \t");
                    if (d.len > 0 and listed.items.len < max_dirs) try listed.append(arena, d);
                }
            }
        }
    }
    var dirs: std.ArrayList(Dir) = .empty;
    for (listed.items) |path| {
        // Listed in both Directories and ScaledDirectories: once is enough.
        var dup = false;
        for (dirs.items) |d| dup = dup or std.mem.eql(u8, d.path, path);
        if (dup) continue;
        // A folder must be a plain relative path: no "..", nothing absolute.
        if (!safeRelative(path)) continue;
        const s = sections.get(path) orelse continue;
        const size = s.size orelse continue;
        if (size == 0) continue;
        try dirs.append(arena, .{
            .path = path,
            .size = size,
            .scale = @max(s.scale, 1),
            .kind = s.kind,
            .min = s.min orelse size,
            .max = s.max orelse size,
            .threshold = s.threshold,
            .apps = s.apps,
        });
    }
    ix.dirs = dirs.items;
    return ix;
}

fn num(comptime T: type, text: []const u8) ?T {
    if (text.len == 0 or text.len > 5) return null;
    for (text) |ch| if (ch < '0' or ch > '9') return null;
    return std.fmt.parseInt(T, text, 10) catch null;
}

fn safeRelative(path: []const u8) bool {
    if (path.len == 0 or path[0] == '/') return false;
    var parts = std.mem.splitScalar(u8, path, '/');
    while (parts.next()) |p| if (p.len == 0 or std.mem.eql(u8, p, "..") or std.mem.eql(u8, p, ".")) return false;
    return true;
}

/// A theme id or an icon name: one path component, nothing that walks out of its folder.
pub fn validName(name: []const u8) bool {
    if (name.len == 0 or name.len > 200) return false;
    if (std.mem.eql(u8, name, ".") or std.mem.eql(u8, name, "..")) return false;
    for (name) |ch| if (ch == '/' or ch == 0 or ch == '\n') return false;
    return true;
}

/// Where icons are looked for.
pub const Bases = struct {
    /// Icon base folders in order; themes live in them as <base>/<theme>.
    dirs: []const []const u8,
    /// More folders for loose icons only, after `dirs` (/usr/share/pixmaps).
    pixmaps: []const []const u8 = &.{},

    /// From the environment, the spec's order. Copies into `arena`. Repeats are dropped.
    pub fn fromEnv(arena: std.mem.Allocator, home: ?[]const u8, data_home: ?[]const u8, data_dirs: ?[]const u8) error{OutOfMemory}!Bases {
        var list: std.ArrayList([]const u8) = .empty;
        if (home) |h| if (h.len > 0) try addUnique(arena, &list, try std.fs.path.join(arena, &.{ h, ".icons" }));
        if (data_home) |d| {
            if (d.len > 0) try addUnique(arena, &list, try std.fs.path.join(arena, &.{ d, "icons" }));
        } else if (home) |h| {
            if (h.len > 0) try addUnique(arena, &list, try std.fs.path.join(arena, &.{ h, ".local/share/icons" }));
        }
        var dirs = std.mem.splitScalar(u8, data_dirs orelse "/usr/local/share:/usr/share", ':');
        while (dirs.next()) |d| if (d.len > 0 and d[0] == '/') try addUnique(arena, &list, try std.fs.path.join(arena, &.{ d, "icons" }));
        const pix = try arena.alloc([]const u8, 1);
        pix[0] = "/usr/share/pixmaps";
        return .{ .dirs = list.items, .pixmaps = pix };
    }

    /// From the process environment (sys.environ: empty in tests).
    pub fn fromProcess(arena: std.mem.Allocator) error{OutOfMemory}!Bases {
        return fromEnv(arena, sys.getenv("HOME"), sys.getenv("XDG_DATA_HOME"), sys.getenv("XDG_DATA_DIRS"));
    }
};

fn addUnique(arena: std.mem.Allocator, list: *std.ArrayList([]const u8), path: []const u8) error{OutOfMemory}!void {
    const trimmed = std.mem.trimEnd(u8, path, "/");
    for (list.items) |p| if (std.mem.eql(u8, p, trimmed)) return;
    try list.append(arena, trimmed);
}

/// A loaded theme: its folders that exist, in index.theme's order.
const Loaded = struct {
    id: []const u8,
    index: Index,
    /// <base>/<id> folders that exist, in base order.
    roots: []const []const u8,
    /// Existing (root, dir) pairs, dir-major (the spec's order).
    places: []const Place,
};

const Place = struct { root: u16, dir: u16 };

/// What a lookup found.
pub const Found = struct {
    path: sys.Path,
    format: Format,
};

pub const Format = enum { png, svg, other };

/// The icon file extensions tried, in the spec's order (png, svg), plus KDE's svgz. XPM is
/// not drawn, so it is not looked for.
const extensions = [_][]const u8{ ".png", ".svg", ".svgz" };

/// A theme with everything it inherits, ready for lookups.
pub const Lookup = struct {
    arena: std.heap.ArenaAllocator,
    bases: Bases,
    /// The theme, what it inherits (depth first, as the spec's FindIconHelper recurses), then
    /// hicolor. Each theme once.
    chain: []const Loaded = &.{},
    scratch: std.ArrayList(Scored) = .empty,

    const Scored = struct { score: u32, place: u16 };

    /// `bases` must outlive the Lookup. An unknown theme leaves just hicolor.
    pub fn init(backing: std.mem.Allocator, bases: Bases, theme: []const u8) Lookup {
        var l: Lookup = .{ .arena = .init(backing), .bases = bases };
        var chain: std.ArrayList(Loaded) = .empty;
        const a = l.arena.allocator();
        l.visit(a, &chain, theme, 0) catch {};
        l.visit(a, &chain, "hicolor", 0) catch {};
        l.chain = chain.items;
        return l;
    }

    pub fn deinit(l: *Lookup) void {
        l.arena.deinit();
    }

    /// The ids in lookup order (for tests and the log).
    pub fn themeIds(l: *const Lookup, out: [][]const u8) [][]const u8 {
        const n = @min(out.len, l.chain.len);
        for (l.chain[0..n], 0..) |t, i| out[i] = t.id;
        return out[0..n];
    }

    /// The paths that change when a theme or its icons do, each ended by a 0: the folders themes are
    /// in, and each theme's own folder, index.theme and icon-theme.cache.
    pub fn watched(l: *const Lookup, a: std.mem.Allocator) error{OutOfMemory}![]const u8 {
        var out: std.ArrayList(u8) = .empty;
        for ([_][]const []const u8{ l.bases.dirs, l.bases.pixmaps }) |group| for (group) |dir| try out.print(a, "{s}\x00", .{dir});
        for (l.chain) |t| for (t.roots) |root| try out.print(a, "{0s}\x00{0s}/index.theme\x00{0s}/icon-theme.cache\x00", .{root});
        return out.items;
    }

    fn visit(l: *Lookup, a: std.mem.Allocator, chain: *std.ArrayList(Loaded), id: []const u8, depth: u8) error{OutOfMemory}!void {
        if (depth > 8 or chain.items.len >= 16 or !validName(id)) return;
        for (chain.items) |t| if (std.mem.eql(u8, t.id, id)) return;
        const loaded = (try load(a, l.bases, id)) orelse return;
        try chain.append(a, loaded);
        var parents = std.mem.splitScalar(u8, loaded.index.inherits, ',');
        while (parents.next()) |p| {
            const parent = std.mem.trim(u8, p, " \t");
            if (parent.len > 0) try l.visit(a, chain, parent, depth + 1);
        }
    }

    /// The best file for icon `name` at `px` buffer pixels, or null. `name` may be an absolute
    /// path (a .desktop file's Icon=/path/to/file.png).
    pub fn find(l: *Lookup, name_in: []const u8, px: u32) ?Found {
        if (name_in.len == 0) return null;
        if (name_in[0] == '/') {
            const path = sys.Path.from(name_in) catch return null;
            if (!isFile(path.z())) return null;
            return .{ .path = path, .format = formatOf(name_in) };
        }
        // Icon=foo.png isn't what the spec allows, but apps write it.
        var name = name_in;
        for (extensions) |ext| if (std.mem.endsWith(u8, name, ext) and name.len > ext.len) {
            name = name[0 .. name.len - ext.len];
        };
        if (!validName(name)) return null;
        for (l.chain) |*t| if (l.findIn(t, name, px)) |f| return f;
        // Loose files in the base folders, then the pixmaps folders.
        for ([_][]const []const u8{ l.bases.dirs, l.bases.pixmaps }) |group| for (group) |base| {
            for (extensions) |ext| {
                var path = sys.Path.join(&.{ base, name }) catch continue;
                if (!appendExt(&path, ext)) continue;
                if (isFile(path.z())) return .{ .path = path, .format = formatOf(ext) };
            }
        };
        return null;
    }

    fn findIn(l: *Lookup, t: *const Loaded, name: []const u8, px: u32) ?Found {
        const a = l.arena.allocator();
        l.scratch.clearRetainingCapacity();
        for (t.places, 0..) |pl, i| {
            l.scratch.append(a, .{ .score = t.index.dirs[pl.dir].score(px), .place = @intCast(i) }) catch return null;
        }
        // Stable: equal scores keep index.theme's order.
        std.mem.sort(Scored, l.scratch.items, {}, struct {
            fn less(_: void, x: Scored, y: Scored) bool {
                return x.score < y.score;
            }
        }.less);
        var near: ?Found = null;
        for (l.scratch.items) |s| {
            const pl = t.places[s.place];
            const d = &t.index.dirs[pl.dir];
            const have = @as(u32, d.size) * d.scale;
            if (near != null and have < 2 * px) continue;
            for (extensions) |ext| {
                var path = sys.Path.join(&.{ t.roots[pl.root], d.path, name }) catch continue;
                if (!appendExt(&path, ext)) continue;
                if (!isFile(path.z())) continue;
                const f: Found = .{ .path = path, .format = formatOf(ext) };
                // 48 pixels can't be put on 40 without getting soft. From twice as many or more they can.
                if (s.score > 1 and f.format == .png and have < 2 * px) {
                    near = near orelse f;
                    break;
                }
                return f;
            }
        }
        return near;
    }
};

fn appendExt(p: *sys.Path, ext: []const u8) bool {
    if (p.len + ext.len >= p.buf.len) return false;
    @memcpy(p.buf[p.len..][0..ext.len], ext);
    p.len += ext.len;
    p.buf[p.len] = 0;
    return true;
}

pub fn formatOf(path: []const u8) Format {
    if (std.ascii.endsWithIgnoreCase(path, ".png")) return .png;
    if (std.ascii.endsWithIgnoreCase(path, ".svg") or std.ascii.endsWithIgnoreCase(path, ".svgz")) return .svg;
    return .other;
}

fn isFile(path: [*:0]const u8) bool {
    const s = sys.stat(path, true) catch return false;
    return s.kind == .file;
}

fn isDir(path: [*:0]const u8) bool {
    const s = sys.stat(path, true) catch return false;
    return s.kind == .directory;
}

/// Loads theme `id`: the first index.theme found in the base folders, and every base where
/// the theme has a folder (hicolor is spread over many). Null if no index.theme.
fn load(a: std.mem.Allocator, bases: Bases, id: []const u8) error{OutOfMemory}!?Loaded {
    var index: ?Index = null;
    var roots: std.ArrayList([]const u8) = .empty;
    for (bases.dirs) |base| {
        const root = sys.Path.join(&.{ base, id }) catch continue;
        if (!isDir(root.z())) continue;
        try roots.append(a, try a.dupe(u8, root.slice()));
        if (index == null) {
            const file = sys.Path.join(&.{ root.slice(), "index.theme" }) catch continue;
            if (readAlloc(a, file.z(), max_index)) |text| index = try parseIndex(a, text);
        }
    }
    const ix = index orelse return null;
    var places: std.ArrayList(Place) = .empty;
    for (ix.dirs, 0..) |d, di| for (roots.items, 0..) |root, ri| {
        if (di > std.math.maxInt(u16) or ri > std.math.maxInt(u16)) break;
        const path = sys.Path.join(&.{ root, d.path }) catch continue;
        if (isDir(path.z())) try places.append(a, .{ .root = @intCast(ri), .dir = @intCast(di) });
    };
    return .{ .id = try a.dupe(u8, id), .index = ix, .roots = roots.items, .places = places.items };
}

/// A whole small file, or null (missing, not a file, bigger than `max`).
pub fn readAlloc(a: std.mem.Allocator, path: [*:0]const u8, max: usize) ?[]u8 {
    const fd = sys.open(path, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0) catch return null;
    defer sys.close(fd);
    const st = sys.fstat(fd) catch return null;
    if (st.kind != .file or st.size > max) return null;
    const buf = a.alloc(u8, @intCast(st.size)) catch return null;
    var got: usize = 0;
    while (got < buf.len) {
        const n = sys.read(fd, buf[got..]) catch {
            a.free(buf);
            return null;
        };
        if (n == 0) break;
        got += n;
    }
    return buf[0..got];
}

/// An installed theme, for the Settings app's list.
pub const Info = struct {
    /// The folder name, what settings store ("Papirus-Dark").
    id: []const u8,
    /// Name= ("Papirus-Dark", "Breeze Dark").
    name: []const u8,
};

/// Installed themes that have app icons (a folder with Context=Applications), not Hidden,
/// sorted by name; hicolor always (it is the fallback every lookup ends in). Into `arena`.
pub fn listThemes(arena: std.mem.Allocator, bases: Bases) error{OutOfMemory}![]Info {
    var out: std.ArrayList(Info) = .empty;
    for (bases.dirs) |base| {
        const bz = sys.Path.from(base) catch continue;
        const dir = sys.open(bz.z(), .{ .ACCMODE = .RDONLY, .DIRECTORY = true, .CLOEXEC = true }, 0) catch continue;
        defer sys.close(dir);
        var buf: [8192]u8 align(8) = undefined;
        while (true) {
            const n = sys.check(linux.getdents64(dir, &buf, buf.len)) catch break;
            if (n == 0) break;
            var at: usize = 0;
            while (at < n) {
                const entry: *align(1) linux.dirent64 = @ptrCast(&buf[at]);
                const name = std.mem.sliceTo(@as([*:0]const u8, @ptrCast(&buf[at + @offsetOf(linux.dirent64, "name")])), 0);
                at += entry.reclen;
                if (name.len == 0 or name[0] == '.' or !validName(name)) continue;
                var seen = false;
                for (out.items) |o| seen = seen or std.mem.eql(u8, o.id, name);
                if (seen) continue;
                // The first index.theme decides, as in a lookup.
                if (firstIndex(arena, bases, name)) |text| {
                    const ix = try parseIndex(arena, text);
                    const is_hicolor = std.mem.eql(u8, name, "hicolor");
                    if (!is_hicolor and (ix.hidden or !ix.hasApps())) continue;
                    const id = try arena.dupe(u8, name);
                    const shown = if (is_hicolor) "Hicolor (no theme)" else if (ix.name.len > 0) try arena.dupe(u8, ix.name) else id;
                    try out.append(arena, .{ .id = id, .name = shown });
                }
            }
        }
    }
    std.mem.sort(Info, out.items, {}, struct {
        fn less(_: void, x: Info, y: Info) bool {
            // hicolor last: it is the "no theme" choice.
            const xh = std.mem.eql(u8, x.id, "hicolor");
            const yh = std.mem.eql(u8, y.id, "hicolor");
            if (xh != yh) return yh;
            return std.ascii.lessThanIgnoreCase(x.id, y.id);
        }
    }.less);
    return out.items;
}

fn firstIndex(arena: std.mem.Allocator, bases: Bases, id: []const u8) ?[]u8 {
    for (bases.dirs) |base| {
        const file = sys.Path.join(&.{ base, id, "index.theme" }) catch continue;
        if (readAlloc(arena, file.z(), max_index)) |text| return text;
    }
    return null;
}

/// Whether theme `id` has an index.theme in a base folder.
pub fn installed(bases: Bases, id: []const u8) bool {
    if (!validName(id)) return false;
    for (bases.dirs) |base| {
        const file = sys.Path.join(&.{ base, id, "index.theme" }) catch continue;
        if (isFile(file.z())) return true;
    }
    return false;
}

/// What the makers of KDE's and GNOME's apps draw them with: some of those bring no picture of their own.
const makers = [_][]const u8{ "breeze", "Adwaita" };

/// The picture an app's makers meant for it. No theme somebody chose is ever asked: an app looks the way its
/// makers want it to.
pub const Own = struct {
    backing: std.mem.Allocator,
    bases: Bases,
    /// What apps bring themselves, then `makers`.
    lookups: [1 + makers.len]?Lookup = @splat(null),

    pub fn init(backing: std.mem.Allocator, bases: Bases) Own {
        return .{ .backing = backing, .bases = bases };
    }
    pub fn deinit(o: *Own) void {
        for (&o.lookups) |*l| if (l.*) |*q| q.deinit();
    }
    pub fn find(o: *Own, name: []const u8, px: u32) ?Found {
        for (&o.lookups, 0..) |*l, i| {
            const id = if (i == 0) "hicolor" else makers[i - 1];
            if (l.* == null) {
                if (i > 0 and !installed(o.bases, id)) continue;
                l.* = .init(o.backing, o.bases, id);
            }
            if (l.*.?.find(name, px)) |f| return f;
        }
        return null;
    }
};

// ---- tests ----

test "index.theme: folders in listed order, defaults from the spec, unsafe ones dropped" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const ix = try parseIndex(arena.allocator(),
        \\[Icon Theme]
        \\Name=Test Theme
        \\Name[de]=Testthema
        \\Inherits=Parent,hicolor
        \\Directories=16x16/apps,scalable/apps,../evil,missing-section,48x48/apps
        \\ScaledDirectories=16x16@2/apps,16x16/apps
        \\
        \\[16x16/apps]
        \\Size=16
        \\Context=Applications
        \\Type=Fixed
        \\
        \\[16x16@2/apps]
        \\Size=16
        \\Scale=2
        \\Context=Applications
        \\
        \\[scalable/apps]
        \\Size=128
        \\MinSize=8
        \\MaxSize=512
        \\Type=Scalable
        \\Context=Applications
        \\
        \\[../evil]
        \\Size=16
        \\
        \\[48x48/apps]
        \\Size=48
        \\Context=Status
    );
    try std.testing.expectEqualStrings("Test Theme", ix.name);
    try std.testing.expectEqualStrings("Parent,hicolor", ix.inherits);
    try std.testing.expectEqual(@as(usize, 4), ix.dirs.len);
    try std.testing.expectEqualStrings("16x16/apps", ix.dirs[0].path);
    try std.testing.expectEqual(DirKind.fixed, ix.dirs[0].kind);
    try std.testing.expectEqual(DirKind.scalable, ix.dirs[1].kind);
    try std.testing.expectEqual(@as(u16, 8), ix.dirs[1].min);
    try std.testing.expectEqual(@as(u16, 512), ix.dirs[1].max);
    try std.testing.expectEqual(DirKind.threshold, ix.dirs[2].kind); // the default type
    try std.testing.expect(!ix.dirs[2].apps);
    try std.testing.expectEqual(@as(u8, 2), ix.dirs[3].scale);
    try std.testing.expect(ix.hasApps());
}

test "folder scores: exact, then scalable in range, then nearest with bigger preferred" {
    const fixed24: Dir = .{ .path = "", .size = 24, .min = 24, .max = 24, .kind = .fixed };
    const fixed32: Dir = .{ .path = "", .size = 32, .min = 32, .max = 32, .kind = .fixed };
    const at2: Dir = .{ .path = "", .size = 24, .scale = 2, .min = 24, .max = 24, .kind = .fixed };
    const svg: Dir = .{ .path = "", .size = 128, .min = 8, .max = 512, .kind = .scalable };
    try std.testing.expectEqual(@as(u32, 0), fixed24.score(24));
    try std.testing.expectEqual(@as(u32, 0), at2.score(48)); // HiDPI: 24@2 is 48 pixels
    try std.testing.expectEqual(@as(u32, 1), svg.score(26));
    // For 26: 32 is 6 bigger (8), 24 is 2 smaller (6): still the closer one wins.
    try std.testing.expect(fixed24.score(26) < fixed32.score(26));
    // For 28: 32 is 4 bigger (6), 24 is 4 smaller (10): bigger wins a tie in distance.
    try std.testing.expect(fixed32.score(28) < fixed24.score(28));
}

// A fake tree under ~/.cache (not /tmp: RAM), torn down afterwards. Other files' tests use it.
extern "c" fn getenv(name: [*:0]const u8) ?[*:0]const u8;

pub const Fixture = struct {
    root: sys.Path,

    pub fn create(tag: []const u8) !Fixture {
        const home = std.mem.span(getenv("HOME") orelse return error.SkipZigTest);
        var buf: [64]u8 = undefined;
        const leaf = try std.fmt.bufPrint(&buf, "{s}-{d}", .{ tag, linux.getpid() });
        const root = try sys.Path.join(&.{ home, ".cache/ryos-tests", leaf });
        std.Io.Dir.cwd().deleteTree(std.testing.io, root.slice()) catch {};
        try sys.makePath(root.slice(), 0o700);
        return .{ .root = root };
    }

    pub fn file(f: *const Fixture, rel: []const u8, data: []const u8) !void {
        const path = try sys.Path.join(&.{ f.root.slice(), rel });
        try sys.makePath(path.parent().?, 0o700);
        const fd = try sys.open(path.z(), .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true }, 0o600);
        defer sys.close(fd);
        try sys.writeAll(fd, data);
    }

    /// The absolute path of `rel`, allocated with std.testing.allocator.
    pub fn abs(f: *const Fixture, rel: []const u8) []const u8 {
        const p = sys.Path.join(&.{ f.root.slice(), rel }) catch unreachable;
        return std.testing.allocator.dupe(u8, p.slice()) catch unreachable;
    }

    pub fn destroy(f: *Fixture) void {
        std.Io.Dir.cwd().deleteTree(std.testing.io, f.root.slice()) catch {};
    }
};

pub const test_index =
    \\[Icon Theme]
    \\Name=Test
    \\Inherits=Parent
    \\Directories=16x16/apps,32x32/apps,scalable/apps,24x24@2/apps,empty/apps
    \\
    \\[16x16/apps]
    \\Size=16
    \\Type=Fixed
    \\Context=Applications
    \\[32x32/apps]
    \\Size=32
    \\Type=Fixed
    \\Context=Applications
    \\[scalable/apps]
    \\Size=64
    \\MinSize=48
    \\MaxSize=256
    \\Type=Scalable
    \\Context=Applications
    \\[24x24@2/apps]
    \\Size=24
    \\Scale=2
    \\Type=Fixed
    \\Context=Applications
    \\[empty/apps]
    \\Size=16
;

test "lookup in a fake theme tree: sizes, HiDPI, scalable, Inherits, hicolor, pixmaps, paths" {
    const gpa = std.testing.allocator;
    var fx = try Fixture.create("icon-lookup");
    defer fx.destroy();
    // Base 1 has Test; base 2 has Parent and hicolor; pixmaps last.
    try fx.file("icons/Test/index.theme", test_index);
    try fx.file("icons/Test/16x16/apps/a.png", "x");
    try fx.file("icons/Test/32x32/apps/a.png", "x");
    try fx.file("icons/Test/scalable/apps/a.svg", "x");
    try fx.file("icons/Test/24x24@2/apps/a.png", "x");
    try fx.file("share/icons/Parent/index.theme", "[Icon Theme]\nName=Parent\nDirectories=22x22/apps\n[22x22/apps]\nSize=22\n");
    try fx.file("share/icons/Parent/22x22/apps/b.svg", "x");
    try fx.file("share/icons/hicolor/index.theme", "[Icon Theme]\nName=Hicolor\nHidden=true\nDirectories=48x48/apps,256x256/apps\n[48x48/apps]\nSize=48\nContext=Applications\n[256x256/apps]\nSize=256\nContext=Applications\n");
    for ([_][:0]const u8{ "48x48", "256x256" }) |size| {
        var b: [100]u8 = undefined;
        try fx.file(try std.fmt.bufPrint(&b, "share/icons/hicolor/{s}/apps/e.png", .{size}), "x");
    }
    try fx.file("share/icons/hicolor/48x48/apps/c.png", "x");
    // hicolor's folders in another base count too (as ~/.local/share/icons/hicolor does).
    try fx.file("icons/hicolor/48x48/apps/c2.png", "x");
    try fx.file("icons/loose.png", "x");
    try fx.file("pixmaps/d.png", "x");
    try fx.file("pixmaps/b.png", "x");

    const dirs = [_][]const u8{ fx.abs("icons"), fx.abs("share/icons") };
    defer for (dirs) |d| gpa.free(d);
    const pix = [_][]const u8{fx.abs("pixmaps")};
    defer gpa.free(pix[0]);
    const bases: Bases = .{ .dirs = &dirs, .pixmaps = &pix };

    var l: Lookup = .init(gpa, bases, "Test");
    defer l.deinit();
    var ids: [8][]const u8 = undefined;
    const chain = l.themeIds(&ids);
    try std.testing.expectEqual(@as(usize, 3), chain.len);
    try std.testing.expectEqualStrings("Parent", chain[1]);
    try std.testing.expectEqualStrings("hicolor", chain[2]);

    try std.testing.expect(std.mem.endsWith(u8, l.find("a", 16).?.path.slice(), "/16x16/apps/a.png"));
    try std.testing.expect(std.mem.endsWith(u8, l.find("a", 32).?.path.slice(), "/32x32/apps/a.png"));
    // None is right for 30 or 20, and 32 or 16 pixels would get soft on them: the drawing doesn't.
    for ([_]u32{ 30, 20 }) |px| try std.testing.expect(std.mem.endsWith(u8, l.find("a", px).?.path.slice(), "/scalable/apps/a.svg"));
    // 48 at scale 2 is exactly 24x24@2.
    try std.testing.expect(std.mem.endsWith(u8, l.find("a", 48).?.path.slice(), "/24x24@2/apps/a.png"));
    // 100 is in the scalable folder's range.
    const big = l.find("a", 100).?;
    try std.testing.expect(std.mem.endsWith(u8, big.path.slice(), "/scalable/apps/a.svg"));
    try std.testing.expectEqual(Format.svg, big.format);
    // Not in Test: from Parent (before pixmaps' b.png), then from hicolor in either base.
    try std.testing.expect(std.mem.endsWith(u8, l.find("b", 16).?.path.slice(), "/Parent/22x22/apps/b.svg"));
    try std.testing.expect(std.mem.endsWith(u8, l.find("c", 16).?.path.slice(), "share/icons/hicolor/48x48/apps/c.png"));
    try std.testing.expect(std.mem.endsWith(u8, l.find("c2", 16).?.path.slice(), "/icons/hicolor/48x48/apps/c2.png"));
    // 48 as it is, and for 40 the one that is large enough to be made smaller. With only one, that one.
    try std.testing.expect(std.mem.endsWith(u8, l.find("e", 48).?.path.slice(), "/48x48/apps/e.png"));
    try std.testing.expect(std.mem.endsWith(u8, l.find("e", 40).?.path.slice(), "/256x256/apps/e.png"));
    try std.testing.expect(std.mem.endsWith(u8, l.find("c", 40).?.path.slice(), "/48x48/apps/c.png"));
    // Loose files: a base folder's, then pixmaps'.
    try std.testing.expect(std.mem.endsWith(u8, l.find("loose", 16).?.path.slice(), "/icons/loose.png"));
    try std.testing.expect(std.mem.endsWith(u8, l.find("d", 16).?.path.slice(), "/pixmaps/d.png"));
    try std.testing.expect(std.mem.endsWith(u8, l.find("d.png", 16).?.path.slice(), "/pixmaps/d.png"));
    // Missing, and names that try to leave their folder.
    try std.testing.expect(l.find("nothing", 16) == null);
    try std.testing.expect(l.find("../Test/16x16/apps/a", 16) == null);
    try std.testing.expect(l.find("", 16) == null);
    // An absolute path is used as it is, when it is a file.
    const abs = fx.abs("pixmaps/d.png");
    defer gpa.free(abs);
    try std.testing.expectEqualStrings(abs, l.find(abs, 16).?.path.slice());
    try std.testing.expect(l.find("/nonexistent/x.png", 16) == null);

    // An unknown theme still finds hicolor's icons.
    var u: Lookup = .init(gpa, bases, "NoSuchTheme");
    defer u.deinit();
    try std.testing.expect(u.find("c", 48) != null);
    try std.testing.expect(u.find("a", 48) == null);

    // A cycle in Inherits ends.
    try fx.file("icons/Loop/index.theme", "[Icon Theme]\nName=Loop\nInherits=Loop,Test\nDirectories=\n");
    var cyc: Lookup = .init(gpa, bases, "Loop");
    defer cyc.deinit();
    try std.testing.expectEqual(@as(usize, 4), cyc.themeIds(&ids).len);

    // The Settings list: themes with app icons, not hidden; hicolor last.
    try fx.file("icons/Hide/index.theme", "[Icon Theme]\nName=Hide\nHidden=true\nDirectories=a\n[a]\nSize=16\nContext=Applications\n");
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const themes = try listThemes(arena.allocator(), bases);
    try std.testing.expectEqual(@as(usize, 2), themes.len);
    try std.testing.expectEqualStrings("Test", themes[0].id);
    try std.testing.expectEqualStrings("hicolor", themes[1].id);
    try std.testing.expect(installed(bases, "Parent"));
}

test "an app keeps its own picture, whatever theme is there" {
    var fx = try Fixture.create("own");
    defer fx.destroy();
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const dir = fx.abs("icons");
    defer std.testing.allocator.free(dir);
    const bases: Bases = .{ .dirs = &.{dir} };
    const index = "[Icon Theme]\nName=X\nInherits=hicolor\nDirectories=48x48/apps\n[48x48/apps]\nSize=48\nContext=Applications\n";
    for ([_][]const u8{ "hicolor", "Papirus-Dark", "breeze" }) |id| {
        var b: [64]u8 = undefined;
        try fx.file(try std.fmt.bufPrint(&b, "icons/{s}/index.theme", .{id}), index);
    }
    for ([_][]const u8{ "hicolor/48x48/apps/helium", "Papirus-Dark/48x48/apps/helium", "Papirus-Dark/48x48/apps/steam", "Papirus-Dark/48x48/apps/konsole", "breeze/48x48/apps/konsole", "breeze/48x48/apps/helium" }) |name| {
        var b: [96]u8 = undefined;
        try fx.file(try std.fmt.bufPrint(&b, "icons/{s}.png", .{name}), "x");
    }
    var own: Own = .init(std.testing.allocator, bases);
    defer own.deinit();
    // Its own; the one its makers use; and rather none than somebody else's.
    try std.testing.expect(std.mem.endsWith(u8, own.find("helium", 40).?.path.slice(), "hicolor/48x48/apps/helium.png"));
    try std.testing.expect(std.mem.endsWith(u8, own.find("konsole", 40).?.path.slice(), "breeze/48x48/apps/konsole.png"));
    try std.testing.expectEqual(null, own.find("steam", 40));
}

test "base folders come from the environment in the spec's order, once each" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const b = try Bases.fromEnv(arena.allocator(), "/home/u", null, "/home/u/.local/share:/var/lib/flatpak/exports/share:/usr/share/:relative");
    try std.testing.expectEqual(@as(usize, 4), b.dirs.len);
    try std.testing.expectEqualStrings("/home/u/.icons", b.dirs[0]);
    try std.testing.expectEqualStrings("/home/u/.local/share/icons", b.dirs[1]);
    try std.testing.expectEqualStrings("/var/lib/flatpak/exports/share/icons", b.dirs[2]);
    try std.testing.expectEqualStrings("/usr/share/icons", b.dirs[3]);
    try std.testing.expectEqualStrings("/usr/share/pixmaps", b.pixmaps[0]);
}
