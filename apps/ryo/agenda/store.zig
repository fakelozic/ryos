//! Where entries and reminders are kept: a folder for each list, in it a file for each entry, its colour and its name
//! ("vdir", as vdirsyncer, khal and others have it). Several programs may have them open. Each change is one file put in the
//! place of another, and who shows them hears of it and looks again at what is new.

const std = @import("std");
const zui = @import("zui");
const shared = @import("shared");
const ics = @import("ics.zig");
const times = @import("times.zig");
const entry_mod = @import("entry.zig");
const Entry = entry_mod.Entry;
const Kind = entry_mod.Kind;
const Zone = shared.zone.Zone;
const Allocator = std.mem.Allocator;
const sys = zui.os.sys;
const linux = std.os.linux;
const private_file = zui.os.private_file;

/// A larger one isn't an entry. Pictures can be in them, so it isn't small.
const most_bytes = 8 << 20;
const colour_file = "color";
const name_file = "displayname";

/// A list nobody gave a colour has the next of these that is free.
pub const Colour = enum {
    blue,
    green,
    orange,
    pink,
    violet,
    grey,

    /// As it is kept: other programs show just this one.
    pub fn hex(c: Colour) u24 {
        return switch (c) {
            .blue => 0x2a659b,
            .green => 0x2f7a3c,
            .orange => 0xa65a10,
            .pink => 0xa83a6a,
            .violet => 0x6a4fa3,
            .grey => 0x6b7379,
        };
    }
    /// The one of ours that looks most like it.
    pub fn nearest(rgb: u24) Colour {
        const r: f32 = @floatFromInt(rgb >> 16);
        const g: f32 = @floatFromInt(rgb >> 8 & 255);
        const b: f32 = @floatFromInt(rgb & 255);
        const top = @max(r, g, b);
        const wide = top - @min(r, g, b);
        if (wide < 24) return .grey;
        const sixth = if (top == r) @mod((g - b) / wide + 6, 6) else if (top == g) (b - r) / wide + 2 else (r - g) / wide + 4;
        return switch (@as(u32, @intFromFloat(sixth * 60))) {
            0...70 => if (sixth * 60 < 8) .pink else .orange,
            71...165 => .green,
            166...240 => .blue,
            241...290 => .violet,
            else => .pink,
        };
    }
};

pub const List = struct {
    /// Its folder's name.
    id: []const u8,
    name: []const u8,
    colour: u24,
    /// It is only somebody else's to change, such as holidays.
    fixed: bool = false,
    /// Its folder isn't there yet: it is made with the first entry.
    new: bool = false,
    files: std.ArrayList(*File) = .empty,

    pub fn look(l: *const List) Colour {
        return .nearest(l.colour);
    }
    fn deinit(l: *List, gpa: Allocator) void {
        for (l.files.items) |f| f.deinit(gpa);
        l.files.deinit(gpa);
        gpa.free(l.id);
        gpa.free(l.name);
        gpa.destroy(l);
    }
};

pub const File = struct {
    /// The tree and everything its entries point at.
    arena: std.heap.ArenaAllocator,
    list: *List,
    name: []const u8,
    seen: sys.Version = .unknown,
    /// Null: it can't be read as a calendar. It is left alone.
    root: ?*ics.Part = null,
    entries: []*Entry = &.{},
    /// It is still there, when all are looked at again.
    here: bool = true,

    fn deinit(f: *File, gpa: Allocator) void {
        f.arena.deinit();
        gpa.free(f.name);
        gpa.destroy(f);
    }
};

/// One file as it was before a change. Null: there was none.
const Before = struct { list: []const u8, name: []const u8, bytes: ?[]const u8 };

pub const Error = error{ Full, Denied, Failed, OutOfMemory };

/// Beside each other so that the second can point at the first, wherever the store lies.
const Here = struct { zone: Zone, name_buf: [128]u8, places: times.Places };

pub const Store = struct {
    gpa: Allocator,
    /// Null: there is no home folder, and nothing can be kept.
    folder: ?sys.Path,
    here: *Here,
    lists: std.ArrayList(*List) = .empty,
    /// The last change, to be taken back: every file it touched.
    before: std.ArrayList(Before) = .empty,
    before_arena: std.heap.ArenaAllocator,
    /// Each save waits until it is on the disk. A window has that done beside it, for it takes up to some hundredths of a
    /// second.
    sure: bool = true,
    /// Goes up with each change of what is shown.
    version: u32 = 0,
    notify: sys.fd_t = -1,

    /// Reads all of them. Those are some thousand files for who has had a calendar for years.
    pub fn open(gpa: Allocator, env: sys.Environ) Allocator.Error!Store {
        const here = try gpa.create(Here);
        here.* = .{ .zone = Zone.at(gpa, shared.zone.home_path) catch .utc, .name_buf = undefined, .places = undefined };
        here.places = .{ .gpa = gpa, .home = &here.zone };
        const name = times.hereName(&here.name_buf);
        // One that other computers don't know would be read wrongly there.
        if (name.len > 0 and here.zone.bytes.len > 0) here.places.name = name;
        var s: Store = .{
            .gpa = gpa,
            .folder = sys.appFolder(env, "XDG_DATA_HOME", ".local/share", "calendars") catch null,
            .here = here,
            .before_arena = .init(gpa),
        };
        errdefer s.deinit();
        _ = try s.refresh();
        return s;
    }
    pub fn deinit(s: *Store) void {
        if (s.notify >= 0) sys.close(s.notify);
        for (s.lists.items) |l| l.deinit(s.gpa);
        s.lists.deinit(s.gpa);
        s.before_arena.deinit();
        s.here.places.deinit();
        s.here.zone.deinit(s.gpa);
        s.gpa.destroy(s.here);
    }
    pub fn home(s: *const Store) *const Zone {
        return &s.here.zone;
    }
    /// For what has to keep its hour here, wherever it is looked at.
    pub fn fixed(s: *const Store) ?entry_mod.Fixed {
        const n = s.here.places.name;
        return if (n.len == 0) null else .{ .name = n, .zone = &s.here.zone };
    }

    // ── reading ──────────────────────────────────────────────────────────────────────────────

    /// Looks at every list and every file, and reads what is new. True when something is.
    pub fn refresh(s: *Store) Allocator.Error!bool {
        var changed = false;
        var found: std.ArrayList([]const u8) = .empty;
        defer {
            for (found.items) |n| s.gpa.free(n);
            found.deinit(s.gpa);
        }
        if (s.folder) |*f| try names(s.gpa, f, .folder, &found);
        std.mem.sort([]const u8, found.items, {}, struct {
            fn f(_: void, a: []const u8, b: []const u8) bool {
                return std.mem.lessThan(u8, a, b);
            }
        }.f);
        var i: usize = 0;
        while (i < s.lists.items.len) {
            const l = s.lists.items[i];
            const is = for (found.items) |n| {
                if (std.mem.eql(u8, n, l.id)) break true;
            } else false;
            if (is or l.new) {
                i += 1;
                continue;
            }
            _ = s.lists.orderedRemove(i);
            l.deinit(s.gpa);
            changed = true;
        }
        for (found.items) |n| {
            const l = s.list(n) orelse blk: {
                changed = true;
                break :blk try s.addList(n, "", 0);
            };
            l.new = false;
            if (try s.readList(l)) changed = true;
        }
        if (s.lists.items.len == 0) {
            // Who never kept anything has one to begin with.
            const l = try s.addList("mine", "Mine", Colour.blue.hex());
            l.new = true;
            changed = true;
        }
        if (changed) s.version +%= 1;
        if (s.notify >= 0) s.watch();
        return changed;
    }
    fn addList(s: *Store, id: []const u8, name: []const u8, colour: u24) Allocator.Error!*List {
        const l = try s.gpa.create(List);
        l.* = .{ .id = try s.gpa.dupe(u8, id), .name = try s.gpa.dupe(u8, name), .colour = colour };
        try s.lists.append(s.gpa, l);
        return l;
    }
    fn readList(s: *Store, l: *List) Allocator.Error!bool {
        const folder = s.pathOf(l, "") orelse return false;
        var changed = false;
        // Its name and its colour are a line each.
        var buf: [256]u8 = undefined;
        const name = wordsIn(&folder, name_file, &buf) orelse l.id;
        if (!std.mem.eql(u8, name, l.name)) {
            const new = try s.gpa.dupe(u8, name);
            s.gpa.free(l.name);
            l.name = new;
            changed = true;
        }
        const colour = if (wordsIn(&folder, colour_file, &buf)) |w| colourOf(w) else null;
        const is = colour orelse if (l.colour != 0) l.colour else s.freeColour().hex();
        if (is != l.colour) changed = true;
        l.colour = is;
        l.fixed = linux.errno(linux.access(folder.z(), linux.W_OK)) != .SUCCESS;

        var found: std.ArrayList([]const u8) = .empty;
        defer {
            for (found.items) |n| s.gpa.free(n);
            found.deinit(s.gpa);
        }
        try names(s.gpa, &folder, .entries, &found);
        var known: std.array_hash_map.String(*File) = .empty;
        defer known.deinit(s.gpa);
        for (l.files.items) |f| {
            f.here = false;
            try known.put(s.gpa, f.name, f);
        }
        for (found.items) |n| {
            const path = sys.Path.join(&.{ folder.slice(), n }) catch continue;
            const old = known.get(n);
            if (old) |f| {
                f.here = true;
                if (sys.versionAt(path.z()).same(f.seen)) continue;
                try s.read(f, &path);
            } else {
                const f = try s.addFile(l, n);
                try s.read(f, &path);
            }
            changed = true;
        }
        var i: usize = 0;
        while (i < l.files.items.len) {
            const f = l.files.items[i];
            if (f.here) {
                i += 1;
                continue;
            }
            _ = l.files.swapRemove(i);
            f.deinit(s.gpa);
            changed = true;
        }
        return changed;
    }
    fn addFile(s: *Store, l: *List, name: []const u8) Allocator.Error!*File {
        const f = try s.gpa.create(File);
        errdefer s.gpa.destroy(f);
        f.* = .{ .arena = .init(s.gpa), .list = l, .name = try s.gpa.dupe(u8, name) };
        try l.files.append(s.gpa, f);
        return f;
    }
    fn read(s: *Store, f: *File, path: *const sys.Path) Allocator.Error!void {
        var arena: std.heap.ArenaAllocator = .init(s.gpa);
        errdefer arena.deinit();
        const a = arena.allocator();
        var seen: sys.Version = .unknown;
        var root: ?*ics.Part = null;
        var entries: []*Entry = &.{};
        if (private_file.readAlloc(s.gpa, path.z(), most_bytes, &seen)) |bytes| {
            defer s.gpa.free(bytes);
            root = ics.parse(a, bytes) catch |e| switch (e) {
                error.OutOfMemory => return error.OutOfMemory,
                error.NotACalendar => null,
            };
            if (root) |r| entries = try entry_mod.read(a, &s.here.places, r);
        } else |e| if (e == error.OutOfMemory) return error.OutOfMemory;
        for (entries) |e| {
            e.file = f;
            for (e.changed) |*c| c.file = f;
        }
        f.arena.deinit();
        f.arena = arena;
        f.root = root;
        f.entries = entries;
        f.seen = seen;
    }

    // ── finding ──────────────────────────────────────────────────────────────────────────────

    pub fn list(s: *const Store, id: []const u8) ?*List {
        for (s.lists.items) |l| if (std.mem.eql(u8, l.id, id)) return l;
        return null;
    }
    pub fn find(s: *const Store, uid: []const u8) ?*Entry {
        for (s.lists.items) |l| for (l.files.items) |f| for (f.entries) |e| if (std.mem.eql(u8, e.uid, uid)) return e;
        return null;
    }
    pub const Walk = struct {
        s: *const Store,
        list: usize = 0,
        file: usize = 0,
        entry: usize = 0,
        pub fn next(w: *Walk) ?*Entry {
            while (w.list < w.s.lists.items.len) {
                const l = w.s.lists.items[w.list];
                while (w.file < l.files.items.len) {
                    const f = l.files.items[w.file];
                    if (w.entry < f.entries.len) {
                        w.entry += 1;
                        return f.entries[w.entry - 1];
                    }
                    w.entry = 0;
                    w.file += 1;
                }
                w.file = 0;
                w.list += 1;
            }
            return null;
        }
    };
    /// Every entry of every list.
    pub fn all(s: *const Store) Walk {
        return .{ .s = s };
    }

    // ── changing ─────────────────────────────────────────────────────────────────────────────

    /// What is changed from here on can be taken back as one.
    pub fn begin(s: *Store) void {
        _ = s.before_arena.reset(.retain_capacity);
        s.before = .empty;
    }
    fn remember(s: *Store, l: *const List, name: []const u8) Error!void {
        for (s.before.items) |*b| if (std.mem.eql(u8, b.list, l.id) and std.mem.eql(u8, b.name, name)) return;
        const a = s.before_arena.allocator();
        const path = s.pathOf(l, name) orelse return error.Failed;
        const bytes: ?[]const u8 = private_file.readAlloc(a, path.z(), most_bytes, null) catch |e| switch (e) {
            error.NotFound => null,
            error.OutOfMemory => return error.OutOfMemory,
            // What can't be kept isn't written over.
            else => return error.Failed,
        };
        try s.before.append(a, .{ .list = try a.dupe(u8, l.id), .name = try a.dupe(u8, name), .bytes = bytes });
    }

    /// The tree of `f` was changed: it is written, and read again. All entries of it are new ones after this. When it can't be
    /// written it is again what it was.
    pub fn save(s: *Store, f: *File) Error!void {
        const path = s.pathOf(f.list, f.name) orelse return error.Failed;
        s.put(f, &path) catch |e| {
            try s.read(f, &path);
            s.version +%= 1;
            return e;
        };
        try s.read(f, &path);
        s.version +%= 1;
    }
    fn put(s: *Store, f: *File, path: *const sys.Path) Error!void {
        try s.ensure(f.list);
        try s.remember(f.list, f.name);
        var w: std.Io.Writer.Allocating = .init(s.gpa);
        defer w.deinit();
        ics.write(&w.writer, f.root orelse return error.Failed) catch return error.OutOfMemory;
        try s.writeTo(path, w.written());
    }
    fn writeTo(s: *Store, path: *const sys.Path, what: []const u8) Error!void {
        (if (s.sure) private_file.replace(path.slice(), what) else private_file.replaceQuick(path.slice(), what)) catch |e| return why(e);
        if (!s.sure) settle(path);
    }
    /// The list's folder, with its name and colour, if it isn't there yet.
    fn ensure(s: *Store, l: *List) Error!void {
        if (!l.new) return;
        const p = s.pathOf(l, "") orelse return error.Failed;
        sys.makePath(p.slice(), 0o700) catch |e| return why(e);
        l.new = false;
        try s.writeLook(l);
        if (s.notify >= 0) s.watch();
    }
    fn writeLook(s: *Store, l: *const List) Error!void {
        var b: [8]u8 = undefined;
        const colour = std.fmt.bufPrint(&b, "#{x:0>6}", .{l.colour}) catch unreachable;
        private_file.replaceQuick((s.pathOf(l, colour_file) orelse return error.Failed).slice(), colour) catch |e| return why(e);
        private_file.replaceQuick((s.pathOf(l, name_file) orelse return error.Failed).slice(), l.name) catch |e| return why(e);
    }

    pub const New = struct { file: *File, part: *ics.Part, calendar: *ics.Part };
    /// An empty entry in a file of its own, which is there once it is saved. `drop` it otherwise.
    pub fn make(s: *Store, l: *List, kind: Kind) Error!New {
        var id: [40]u8 = undefined;
        const uid = try newId(&id);
        var name: [48]u8 = undefined;
        const f = try s.addFile(l, std.fmt.bufPrint(&name, "{s}.ics", .{uid}) catch unreachable);
        const a = f.arena.allocator();
        const it = try entry_mod.make(a, kind, try a.dupe(u8, uid));
        f.root = it.root;
        return .{ .file = f, .part = it.part, .calendar = it.root.parts.items[0] };
    }
    /// Puts an entry that came from elsewhere into `l`: `calendar` has it with all that belongs to it. One that is here already
    /// under its name is replaced where it is.
    pub fn bring(s: *Store, l: *List, uid: []const u8, calendar: *const ics.Part) Error!void {
        const old = if (s.find(uid)) |e| (if (e.file.?.entries.len == 1) e.file.? else return error.Failed) else null;
        const f = old orelse blk: {
            var id: [40]u8 = undefined;
            var name: [48]u8 = undefined;
            break :blk try s.addFile(l, std.fmt.bufPrint(&name, "{s}.ics", .{try newId(&id)}) catch unreachable);
        };
        errdefer if (old == null) s.drop(f);
        const a = f.arena.allocator();
        const root = try a.create(ics.Part);
        root.* = .{};
        try root.parts.append(a, try calendar.copy(a));
        f.root = root;
        try s.save(f);
    }
    /// The file goes, and is no longer shown.
    pub fn remove(s: *Store, f: *File) Error!void {
        try s.remember(f.list, f.name);
        const path = s.pathOf(f.list, f.name) orelse return error.Failed;
        sys.removeIfThere(path.z()) catch |e| return why(e);
        s.drop(f);
    }
    pub fn drop(s: *Store, f: *File) void {
        const files = &f.list.files;
        for (files.items, 0..) |x, i| if (x == f) {
            _ = files.swapRemove(i);
            break;
        };
        f.deinit(s.gpa);
        s.version +%= 1;
    }
    /// Into another list. Gives the file there.
    pub fn move(s: *Store, f: *File, to: *List) Error!*File {
        if (f.list == to) return f;
        try s.ensure(to);
        const new = for (to.files.items) |x| {
            if (std.mem.eql(u8, x.name, f.name)) return error.Failed;
        } else try s.addFile(to, f.name);
        errdefer s.drop(new);
        try s.remember(f.list, f.name);
        try s.remember(to, f.name);
        const from = s.pathOf(f.list, f.name) orelse return error.Failed;
        const path = s.pathOf(to, f.name) orelse return error.Failed;
        // As it is, letter by letter.
        const text = private_file.readAlloc(s.gpa, from.z(), most_bytes, null) catch |e| return why(e);
        defer s.gpa.free(text);
        try s.writeTo(&path, text);
        try s.read(new, &path);
        sys.removeIfThere(from.z()) catch |e| {
            sys.removeIfThere(path.z()) catch {};
            return why(e);
        };
        s.drop(f);
        return new;
    }
    pub fn canUndo(s: *const Store) bool {
        return s.before.items.len > 0;
    }
    /// The last change never happened.
    pub fn undo(s: *Store) Error!void {
        for (s.before.items) |*b| {
            const l = s.list(b.list) orelse continue;
            try s.ensure(l);
            const path = s.pathOf(l, b.name) orelse continue;
            if (b.bytes) |x| try s.writeTo(&path, x) else sys.removeIfThere(path.z()) catch |e| return why(e);
        }
        s.begin();
        _ = try s.refresh();
    }

    /// A new list with the first colour that is free. Its folder is there at once.
    pub fn newList(s: *Store, name: []const u8, colour: ?Colour) Error!*List {
        var id: [40]u8 = undefined;
        const l = try s.addList(try s.folderName(name, &id), name, (colour orelse s.freeColour()).hex());
        l.new = true;
        errdefer {
            _ = s.lists.pop();
            l.deinit(s.gpa);
        }
        try s.ensure(l);
        s.version +%= 1;
        return l;
    }
    /// What it can be called on the disk: its name in small letters, if that can be read, or one nobody has.
    fn folderName(s: *const Store, name: []const u8, buf: *[40]u8) Error![]const u8 {
        var n: usize = 0;
        for (name) |c| {
            if (n == 32) break;
            if (!std.ascii.isAlphanumeric(c) and !(c == ' ' and n > 0 and buf[n - 1] != '-')) continue;
            buf[n] = if (c == ' ') '-' else std.ascii.toLower(c);
            n += 1;
        }
        const plain = std.mem.trimEnd(u8, buf[0..n], "-");
        if (plain.len > 0 and s.list(plain) == null) return plain;
        return newId(buf);
    }
    pub fn change(s: *Store, l: *List, name: []const u8, colour: Colour) Error!void {
        const new = try s.gpa.dupe(u8, name);
        const old = .{ l.name, l.colour };
        l.name = new;
        // Somebody else's own shade stays when it is the same colour for us.
        if (colour != l.look()) l.colour = colour.hex();
        if (!l.new) s.writeLook(l) catch |e| {
            l.name = old[0];
            l.colour = old[1];
            s.gpa.free(new);
            return e;
        };
        s.gpa.free(old[0]);
        s.version +%= 1;
    }
    pub fn freeColour(s: *const Store) Colour {
        for (std.enums.values(Colour)) |c| {
            for (s.lists.items) |l| {
                if (l.colour != 0 and l.look() == c) break;
            } else return c;
        }
        return .blue;
    }
    /// The whole list, as a folder: what throws it away takes that.
    pub fn pathOf(s: *const Store, l: *const List, name: []const u8) ?sys.Path {
        const f = &(s.folder orelse return null);
        return (if (name.len == 0) sys.Path.join(&.{ f.slice(), l.id }) else sys.Path.join(&.{ f.slice(), l.id, name })) catch null;
    }

    // ── hearing of changes ───────────────────────────────────────────────────────────────────

    /// From now on `notify` can be read when somebody changed something. Then `heard`.
    pub fn listen(s: *Store) void {
        const fd = sys.check(linux.inotify_init1(linux.IN.NONBLOCK | linux.IN.CLOEXEC)) catch return;
        s.notify = @intCast(fd);
        // Where the file with this place's clocks lies: on a journey another is put there.
        _ = linux.inotify_add_watch(s.notify, comptime std.fs.path.dirname(shared.zone.home_path).? ++ "", linux.IN.MOVED_TO | linux.IN.CREATE | linux.IN.ONLYDIR);
        s.watch();
    }
    /// This computer is in another time zone now.
    fn travel(s: *Store) bool {
        const h = s.here;
        var now = Zone.at(s.gpa, shared.zone.home_path) catch return false;
        if (std.mem.eql(u8, now.bytes, h.zone.bytes)) {
            now.deinit(s.gpa);
            return false;
        }
        h.zone.deinit(s.gpa);
        h.zone = now;
        h.places.name = times.hereName(&h.name_buf);
        s.version +%= 1;
        return true;
    }
    /// The same folder twice is the same watch.
    fn watch(s: *Store) void {
        const f = &(s.folder orelse return);
        const what = linux.IN.MOVED_TO | linux.IN.MOVED_FROM | linux.IN.CLOSE_WRITE | linux.IN.DELETE | linux.IN.CREATE | linux.IN.ONLYDIR;
        _ = linux.inotify_add_watch(s.notify, f.z(), what);
        for (s.lists.items) |l| if (!l.new) if (s.pathOf(l, "")) |p| {
            _ = linux.inotify_add_watch(s.notify, p.z(), what);
        };
    }
    pub fn heard(s: *Store) Allocator.Error!bool {
        var buf: [4096]u8 align(@alignOf(linux.inotify_event)) = undefined;
        while ((sys.read(s.notify, &buf) catch 0) > 0) {}
        const elsewhere = s.travel();
        return try s.refresh() or elsewhere;
    }
};

fn why(e: anyerror) Error {
    return switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        error.Failed => switch (sys.last) {
            .NOSPC, .DQUOT => error.Full,
            .ACCES, .PERM, .ROFS => error.Denied,
            else => error.Failed,
        },
        else => error.Failed,
    };
}

/// What is in a folder: folders, or files of entries. Hidden ones aren't ours.
fn names(gpa: Allocator, folder: *const sys.Path, which: enum { folder, entries }, out: *std.ArrayList([]const u8)) Allocator.Error!void {
    const dir = shared.fs.openDir(linux.AT.FDCWD, folder.z(), true) catch return;
    defer shared.fs.close(dir);
    var it: shared.fs.Names = .{ .fd = dir };
    while (it.next() catch null) |e| {
        const n = e.name;
        if (n[0] == '.') continue;
        const is = sys.entryKind(dir, n.ptr, e.type);
        const fits = switch (which) {
            .folder => is == .directory,
            .entries => is == .file and std.ascii.endsWithIgnoreCase(n, ".ics"),
        };
        if (fits) try out.append(gpa, try gpa.dupe(u8, n));
    }
}
/// The one line a small file has.
fn wordsIn(folder: *const sys.Path, name: []const u8, buf: []u8) ?[]const u8 {
    const p = sys.Path.join(&.{ folder.slice(), name }) catch return null;
    const got = private_file.read(p.z(), buf) catch return null;
    const line = std.mem.trim(u8, if (std.mem.findScalar(u8, got, '\n')) |i| got[0..i] else got, " \t\r");
    return if (line.len == 0 or !std.unicode.utf8ValidateSlice(line)) null else line;
}
/// "#2a659b", and "#2a659bff" as Apple's server says it.
fn colourOf(w: []const u8) ?u24 {
    if (w.len < 7 or w[0] != '#') return null;
    return std.fmt.parseInt(u24, w[1..7], 16) catch null;
}

/// 128 random bits, as everybody makes names nobody else has.
fn newId(buf: *[40]u8) Error![]const u8 {
    var r: u128 = undefined;
    _ = sys.check(linux.getrandom(std.mem.asBytes(&r), @sizeOf(u128), 0)) catch return error.Failed;
    return std.fmt.bufPrint(buf, "{x:0>32}", .{r}) catch unreachable;
}

/// Has it written to the disk while the window goes on. Without this a power cut in the next half minute could take it.
fn settle(path: *const sys.Path) void {
    const run = struct {
        fn f(p: sys.Path) void {
            for ([_]sys.Path{ p, sys.Path.from(p.parent() orelse return) catch return }) |x| {
                const fd = sys.open(x.z(), .{ .ACCMODE = .RDONLY }, 0) catch continue;
                defer sys.close(fd);
                sys.fsync(fd) catch {};
            }
        }
    }.f;
    const thread = std.Thread.spawn(.{ .stack_size = 1 << 20 }, run, .{path.*}) catch return;
    thread.detach();
}

const t = std.testing;

/// A home folder of its own for one test.
pub const testing = struct {
    pub const Room = struct {
        dir: sys.Path,
        buf: [2][300]u8 = undefined,
        block: [3:null]?[*:0]const u8 = undefined,

        pub fn init(r: *Room) !void {
            r.dir = try private_file.testing_dir.make("agenda");
            r.block = .{ try std.fmt.bufPrintSentinel(&r.buf[0], "XDG_DATA_HOME={s}", .{r.dir.slice()}, 0), try std.fmt.bufPrintSentinel(&r.buf[1], "XDG_STATE_HOME={s}/state", .{r.dir.slice()}, 0), "PATH=/nowhere" };
        }
        pub fn deinit(r: *Room) void {
            private_file.testing_dir.removeTree(r.dir.slice()) catch {};
        }
        pub fn env(r: *const Room) sys.Environ {
            return .{ .block = &r.block };
        }
        pub fn put(r: *const Room, name: []const u8, what: []const u8) !void {
            const p = try sys.Path.join(&.{ r.dir.slice(), "calendars", name });
            try sys.makePath(p.parent().?, 0o700);
            try private_file.replaceQuick(p.slice(), what);
        }
    };
};

test "who has nothing has one list, and it is on the disk with the first entry" {
    var r: testing.Room = undefined;
    try r.init();
    defer r.deinit();
    var s: Store = try .open(t.allocator, r.env());
    defer s.deinit();
    try t.expectEqual(1, s.lists.items.len);
    try t.expectEqualStrings("Mine", s.lists.items[0].name);
    const new = try s.make(s.lists.items[0], .todo);
    try new.part.setText(new.file.arena.allocator(), "SUMMARY", "Milk");
    s.begin();
    try s.save(new.file);
    // Another program sees it, and that it is called so.
    var other: Store = try .open(t.allocator, r.env());
    defer other.deinit();
    try t.expectEqual(1, other.lists.items.len);
    try t.expectEqualStrings("Mine", other.lists.items[0].name);
    try t.expectEqual(Colour.blue, other.lists.items[0].look());
    var it = other.all();
    const e = it.next().?;
    try t.expectEqualStrings("Milk", e.title);
    try t.expect(it.next() == null);
    try t.expect(other.find(e.uid) == e and other.find("x") == null);
    // Taken back, it was never there.
    try s.undo();
    try t.expect(try other.refresh());
    it = other.all();
    try t.expect(it.next() == null and !s.canUndo());
}

test "a change by another program is heard, and only what is new is read" {
    var r: testing.Room = undefined;
    try r.init();
    defer r.deinit();
    const todo = "BEGIN:VCALENDAR\nBEGIN:VTODO\nUID:{s}\nSUMMARY:{s}\nEND:VTODO\nEND:VCALENDAR\n";
    try r.put("work/a.ics", std.fmt.comptimePrint(todo, .{ "a", "One" }));
    try r.put("work/b.ics", std.fmt.comptimePrint(todo, .{ "b", "Two" }));
    try r.put("work/color", "#9ad29cff\n");
    try r.put("work/displayname", "At work\n");
    try r.put("work/notes.txt", "no");
    try r.put(".hidden/a.ics", std.fmt.comptimePrint(todo, .{ "h", "No" }));
    try r.put("home/broken.ics", "hello");
    var s: Store = try .open(t.allocator, r.env());
    defer s.deinit();
    s.listen();
    try t.expectEqual(2, s.lists.items.len);
    try t.expect(!try s.heard());
    const work = s.list("work").?;
    try t.expectEqualStrings("At work", work.name);
    try t.expectEqual(Colour.green, work.look());
    try t.expectEqual(0x9ad29c, work.colour);
    const kept = s.find("a").?;
    try r.put("work/b.ics", std.fmt.comptimePrint(todo, .{ "b", "Three" }));
    try r.put("new/c.ics", std.fmt.comptimePrint(todo, .{ "c", "Four" }));
    var fds = [1]linux.pollfd{.{ .fd = s.notify, .events = linux.POLL.IN, .revents = 0 }};
    try sys.poll(&fds, std.time.ns_per_s);
    try t.expect(fds[0].revents != 0);
    try t.expect(try s.heard());
    try t.expect(s.find("a").? == kept);
    try t.expectEqualStrings("Three", s.find("b").?.title);
    try t.expectEqualStrings("Four", s.find("c").?.title);
    // The list that came is heard too.
    try r.put("new/c.ics", std.fmt.comptimePrint(todo, .{ "c", "Five" }));
    try t.expect(try s.heard());
    try private_file.testing_dir.removeTree((s.pathOf(work, "").?).slice());
    try t.expect(try s.heard());
    try t.expect(s.list("work") == null and s.find("a") == null);
}

test "into another list and back, a new name, and one that can't be written stays as it was" {
    var r: testing.Room = undefined;
    try r.init();
    defer r.deinit();
    const text = "BEGIN:VCALENDAR\r\nX-KEEP:me\r\nBEGIN:VTODO\r\nUID:a\r\nSUMMARY:One\r\nEND:VTODO\r\nEND:VCALENDAR\r\n";
    try r.put("mine/a.ics", text);
    var s: Store = try .open(t.allocator, r.env());
    defer s.deinit();
    const other = try s.newList("Home & garden", null);
    try t.expectEqualStrings("home-garden", other.id);
    try t.expectEqual(Colour.green, other.look());
    s.begin();
    _ = try s.move(s.find("a").?.file.?, other);
    try t.expect(s.find("a").?.file.?.list == other);
    try s.undo();
    try t.expectEqualStrings("mine", s.find("a").?.file.?.list.id);
    const same = try s.newList("Home & garden", .pink);
    try t.expect(!std.mem.eql(u8, same.id, other.id));
    try s.change(same, "Garden", .violet);
    var b: [20]u8 = undefined;
    try t.expectEqualStrings("#6a4fa3", wordsIn(&s.pathOf(same, "").?, colour_file, &b).?);
    // A folder nobody may write into. Root may everywhere.
    if (linux.geteuid() == 0) return;
    const mine = s.list("mine").?;
    _ = linux.chmod(s.pathOf(mine, "").?.z(), 0o500);
    defer _ = linux.chmod(s.pathOf(mine, "").?.z(), 0o700);
    const f = s.find("a").?.file.?;
    try f.entries[0].part.setText(f.arena.allocator(), "SUMMARY", "Two");
    s.begin();
    try t.expectError(error.Denied, s.save(f));
    try t.expectEqualStrings("One", s.find("a").?.title);
    _ = try s.refresh();
    try t.expect(mine.fixed);
}

test "colours of others are the nearest of ours" {
    for ([_]struct { u24, Colour }{ .{ 0x000000, .grey }, .{ 0xffffff, .grey }, .{ 0x4285f4, .blue }, .{ 0x0b8043, .green }, .{ 0xf4511e, .orange }, .{ 0xf6bf26, .orange }, .{ 0x8e24aa, .violet }, .{ 0xd81b60, .pink }, .{ 0xd50000, .pink }, .{ 0x039be5, .blue } }) |x| try t.expectEqual(x[1], Colour.nearest(x[0]));
    for (std.enums.values(Colour)) |c| try t.expectEqual(c, Colour.nearest(c.hex()));
}
