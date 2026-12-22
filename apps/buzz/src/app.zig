//! The file manager itself, without a window around it: keys and clicks in, a picture out.

const std = @import("std");
const zui = @import("zui");
const fs = @import("fs.zig");
const jobs = @import("jobs.zig");
const list = @import("list.zig");
const trash_mod = @import("trash.zig");
const Types = @import("types.zig").Types;
const Icons = @import("icons.zig").Icons;
const Field = @import("field.zig").Field;
const draw_mod = @import("draw.zig");

const linux = std.os.linux;
const text = zui.text;
const input = zui.input;
const Anim = zui.ui.anim.Anim;
const ms = std.time.ns_per_ms;

pub const pad = 10;
pub const bar_h = 40;
pub const row_h = 30;
pub const icon_px = 22;
pub const strip_h = 34;
pub const menu_row = 28;
pub const foot_h = 48;

/// What the window has to do after an event. `menu`: look up what can open the files picked, then
/// `fileMenu` at the pointer.
pub const Want = enum { nothing, close, copy, cut, paste, open, open_with, terminal, window, copy_path, menu, choose, drag };

/// What a click on a menu line or a word in the strip does.
pub const Act = union(enum) {
    open,
    open_with: usize,
    terminal,
    window,
    cut,
    copy,
    paste,
    copy_path,
    rename,
    folder,
    discard,
    restore,
    erase,
    empty,
    hidden,
    sort: list.Sort,
    go: []const u8,
    undo,
    stop,
    answer: u8,
    accept,
    cancel,
    filter: usize,
};

pub const Line = struct { words: []const u8, act: Act, hint: []const u8 = "", icon: []const []const u8 = &.{}, on: bool = false, gap: bool = false };

pub const Menu = struct {
    arena: std.heap.ArenaAllocator,
    lines: []const Line,
    /// Where it was asked for: it grows from here.
    from: [2]f32,
    at: [2]f32,
    size: [2]f32,
    when: u64,
    hover: ?usize = null,
};

/// A question in the strip, with its answers.
pub const Ask = struct {
    words: [160]u8 = undefined,
    len: usize = 0,
    answers: []const []const u8,
    about: enum { clash, erase, empty, over },
};

/// Which files an app asked for: "Images" is *.png and image/jpeg and so on.
pub const Filter = struct { name: []const u8, globs: []const []const u8 = &.{}, kinds: []const []const u8 = &.{} };

/// When another app asks for a file: what it wants, and what is chosen so far.
pub const Choose = struct {
    kind: enum { open, many, folder, folders, save },
    /// The word on the button.
    accept: []const u8,
    name: Field = .{},
    filters: []const Filter = &.{},
    filter: usize = 0,
    /// Keys go into the name, not the list.
    typing: bool = false,

    fn one(c: *const Choose) bool {
        return c.kind != .many and c.kind != .folders;
    }
    fn wantsFolder(c: *const Choose) bool {
        return c.kind == .folder or c.kind == .folders;
    }
};

/// Where pasted text goes: a field being edited (the `opened`th), the name to save under, or the
/// search. Text that another app is slow to send goes only where it was asked for.
pub const Spot = struct { what: enum { field, name, find }, opened: u32 = 0 };

pub const Place = struct { name: []const u8, path: []const u8, icon: []const []const u8 };

const Kept = struct { r: jobs.Result };

pub const App = struct {
    gpa: std.mem.Allocator,
    fonts: *const text.Fonts,
    renderer: *text.Renderer,
    icons: *Icons,
    types: *const Types,
    trash: *const trash_mod.Trash,
    worker: *jobs.Worker,
    home: []const u8,
    /// Home and the folders in it that have a name of their own.
    places: []const Place = &.{},
    size: [2]f32 = .{ 660, 460 },

    listing: list.Listing,
    order: std.ArrayList(u32) = .empty,
    /// The row the keyboard is at, and where a row of picks began.
    cursor: ?usize = null,
    anchor: usize = 0,
    find: std.ArrayList(u8) = .empty,
    sort: list.Sort = .name,
    hidden: bool = false,
    behind: std.ArrayList([]u8) = .empty,
    ahead: std.ArrayList([]u8) = .empty,
    scroll: Anim = .at(0),
    target: f32 = 0,

    choosing: ?Choose = null,
    field: Field = .{},
    editing: enum { no, name, path } = .no,
    /// How many times `field` has been closed, which tells one editing from the next.
    closed: u32 = 0,
    menu: ?Menu = null,
    ask: ?Ask = null,
    /// What the question is about: files to bring here, once their names are settled.
    pending: ?struct { arena: std.heap.ArenaAllocator, from: jobs.Paths, to: [:0]const u8, move: bool } = null,
    note: [200]u8 = undefined,
    note_len: usize = 0,
    note_until: u64 = 0,
    note_undo: bool = false,
    undo: std.ArrayList(Kept) = .empty,
    redo: std.ArrayList(Kept) = .empty,
    /// Names cut from a folder, shown paler until they are pasted.
    cut: ?struct { arena: std.heap.ArenaAllocator, in: []const u8, names: []const []const u8 } = null,
    /// Picked once the folder shows them.
    coming: ?struct { arena: std.heap.ArenaAllocator, paths: []const [:0]const u8, edit: bool } = null,

    pointer: ?[2]f32 = null,
    hover: ?usize = null,
    mods: input.Mods = .{},
    last_click: struct { row: usize = 0, when: u64 = 0 } = .{},
    /// A box being drawn around rows with the mouse, from here (y in the list, not the window).
    sweep: ?[2]f32 = null,
    grab: ?f32 = null,
    enter: struct { when: u64 = 0, y: f32 = 0 } = .{},
    choice: usize = 0,
    dirty: bool = true,
    awake_until: u64 = 0,
    now: u64 = 0,

    pub fn deinit(app: *App) void {
        app.closeMenu();
        app.dropPending();
        app.dropCut();
        app.dropComing();
        app.listing.deinit();
        app.order.deinit(app.gpa);
        app.find.deinit(app.gpa);
        app.field.deinit(app.gpa);
        if (app.choosing) |*c| c.name.deinit(app.gpa);
        for ([_]*std.ArrayList([]u8){ &app.behind, &app.ahead }) |l| {
            for (l.items) |p| app.gpa.free(p);
            l.deinit(app.gpa);
        }
        for ([_]*std.ArrayList(Kept){ &app.undo, &app.redo }) |l| {
            for (l.items) |*k| k.r.deinit();
            l.deinit(app.gpa);
        }
    }

    pub fn animate(app: *App, until: u64) void {
        app.awake_until = @max(app.awake_until, until);
        app.dirty = true;
    }
    pub fn moving(app: *const App, now: u64) bool {
        return now < app.awake_until or app.scroll.moving(now);
    }
    /// When the window should look again though nothing happened.
    pub fn wake(app: *App, now: u64) ?u64 {
        if (app.worker.now() != null) return now + 60 * ms;
        return if (app.note_len > 0) @max(app.note_until, now) else null;
    }

    pub fn inTrash(app: *const App) bool {
        return app.listing.isTrash();
    }
    pub fn item(app: *const App, row: usize) *list.Item {
        return &app.listing.items[app.order.items[row]];
    }

    // ── Where we are ──

    /// Shows the folder `path`; its rows come in from `from` (a height in the window).
    pub fn go(app: *App, path_in: []const u8, how: enum { new, history, same }) void {
        const path = app.gpa.dupe(u8, path_in) catch return;
        defer app.gpa.free(path);
        const was = app.gpa.dupe(u8, app.listing.path) catch return;
        var held = false;
        defer if (!held) app.gpa.free(was);
        var new = list.read(app.gpa, path, app.types, app.trash) catch return;
        const other = !std.mem.eql(u8, was, path);
        if (new.err) |err| if (other and how != .same) {
            new.deinit();
            return app.say("Can't open {s}: {s}", .{ fs.baseName(path), fs.say(err) }, false);
        };
        if (how == .same) {
            // The same folder again: what was picked stays picked.
            for (new.items) |*n| for (app.listing.items) |o| if (o.picked and std.mem.eql(u8, n.name, o.name) and (n.ref == null or std.mem.eql(u8, n.ref.?.name, o.ref.?.name))) {
                n.picked = true;
                break;
            };
        }
        const at: ?[]u8 = if (how == .same) if (app.cursor) |c| if (c < app.order.items.len) app.gpa.dupe(u8, app.item(c).name) catch null else null else null else null;
        defer if (at) |a| app.gpa.free(a);
        app.stopEditing();
        app.listing.deinit();
        app.listing = new;
        app.dirty = true;
        if (how == .same) {
            app.arrange();
            app.cursor = if (at) |a| app.rowOf(a) else null;
        } else {
            if (how == .new and other and was.len > 0) {
                app.behind.append(app.gpa, was) catch return;
                held = true;
                for (app.ahead.items) |p| app.gpa.free(p);
                app.ahead.clearRetainingCapacity();
            }
            app.closeMenu();
            app.find.clearRetainingCapacity();
            app.cursor = null;
            app.anchor = 0;
            app.target = 0;
            app.scroll.jump(0);
            app.sort = if (app.inTrash() or std.mem.endsWith(u8, path, "/Downloads")) .newest else .name;
            app.arrange();
            app.enter = .{ .when = app.now, .y = if (app.pointer) |p| p[1] else bar_h + row_h / 2 };
            app.animate(app.now + 320 * ms);
            // Coming up from a folder: it is the one the eye is on.
            if (std.mem.startsWith(u8, was, path) and was.len > path.len) {
                const rest = std.mem.trimStart(u8, was[path.len..], "/");
                if (app.rowOf(std.mem.sliceTo(rest, '/'))) |r| app.pickOnly(r);
            }
        }
        app.point();
    }

    pub fn reload(app: *App) void {
        const path = app.gpa.dupe(u8, app.listing.path) catch return;
        defer app.gpa.free(path);
        const editing = app.editing;
        if (editing == .name) return;
        // Gone: the nearest folder above that is still there.
        var at: []const u8 = path;
        if (!app.inTrash()) while (true) {
            const z = app.gpa.dupeSentinel(u8, at, 0) catch return;
            defer app.gpa.free(z);
            if (fs.infoAt(linux.AT.FDCWD, z, 0)) |_| break else |err| if (err != error.NotFound) break;
            at = fs.parentPath(at) orelse break;
        };
        if (at.len != path.len) return app.go(at, .history);
        app.go(path, .same);
        app.pickComing();
    }

    fn rowOf(app: *const App, name: []const u8) ?usize {
        for (app.order.items, 0..) |i, r| if (std.mem.eql(u8, app.listing.items[i].name, name)) return r;
        return null;
    }

    fn arrange(app: *App) void {
        list.arrange(app.gpa, &app.order, app.listing.items, app.find.items, app.sort, app.hidden) catch {};
        if (app.choosing) |*c| if (c.kind != .save) {
            var n: usize = 0;
            for (app.order.items) |o| if (app.suits(c, &app.listing.items[o])) {
                app.order.items[n] = o;
                n += 1;
            };
            app.order.shrinkRetainingCapacity(n);
        };
        // What can't be seen isn't picked: deleting must never surprise.
        for (app.listing.items) |*i| if (i.picked) {
            i.picked = for (app.order.items) |o| {
                if (&app.listing.items[o] == i) break true;
            } else false;
        };
        app.target = std.math.clamp(app.target, 0, app.deepest());
        app.scroll.jump(app.target);
        app.dirty = true;
    }

    /// Whether an app that asks for files wants to see this one.
    fn suits(app: *const App, c: *const Choose, i: *const list.Item) bool {
        if (i.folder) return true;
        if (c.wantsFolder()) return false;
        if (c.filter >= c.filters.len) return true;
        const f = c.filters[c.filter];
        for (f.globs) |g| if (globs(g, i.name)) return true;
        var kind = i.kind orelse return false;
        for (0..3) |_| {
            for (f.kinds) |k| if (std.ascii.eqlIgnoreCase(k, kind) or std.mem.endsWith(u8, k, "/*") and std.mem.startsWith(u8, kind, k[0 .. k.len - 1])) return true;
            kind = app.types.parent(kind, 0) orelse break;
        }
        return false;
    }

    /// The bottom of the list: the window's, or the top of the buttons when something is asked.
    pub fn floor(app: *const App) f32 {
        return app.size[1] - @as(f32, if (app.choosing != null) foot_h else 0);
    }

    pub fn up(app: *App) void {
        if (app.inTrash()) return app.go(app.home, .new);
        if (fs.parentPath(app.listing.path)) |p| app.go(p, .new);
    }

    fn travel(app: *App, from: *std.ArrayList([]u8), to: *std.ArrayList([]u8)) void {
        const path = from.pop() orelse return;
        defer app.gpa.free(path);
        const was = app.gpa.dupe(u8, app.listing.path) catch return;
        app.go(path, .history);
        to.append(app.gpa, was) catch app.gpa.free(was);
    }

    // ── Picking ──

    pub fn picked(app: *const App) usize {
        var n: usize = 0;
        for (app.listing.items) |i| n += @intFromBool(i.picked);
        return n;
    }

    /// The paths of what is picked, in the order shown.
    pub fn pickedPaths(app: *const App, a: std.mem.Allocator) ![]const [:0]const u8 {
        var out: std.ArrayList([:0]const u8) = .empty;
        for (app.order.items) |o| {
            const i = &app.listing.items[o];
            if (i.picked) try out.append(a, if (i.ref) |r| try fs.joinPath(a, try fs.joinPath(a, r.trash, "files"), r.name) else try fs.joinPath(a, app.listing.path, i.name));
        }
        return out.items;
    }

    fn pickNone(app: *App) void {
        for (app.listing.items) |*i| i.picked = false;
        app.dirty = true;
    }

    fn pickOnly(app: *App, row: usize) void {
        app.pickNone();
        app.item(row).picked = true;
        app.cursor = row;
        app.anchor = row;
        app.show(row);
    }

    pub fn pickName(app: *App, name: []const u8) void {
        if (app.rowOf(name)) |r| app.pickOnly(r);
    }

    fn pickTo(app: *App, row: usize) void {
        app.pickNone();
        for (@min(app.anchor, row)..@max(app.anchor, row) + 1) |r| if (r < app.order.items.len) {
            app.item(r).picked = true;
        };
        app.cursor = row;
        app.show(row);
    }

    fn step(app: *App, to: isize, more: bool) void {
        const n: isize = @intCast(app.order.items.len);
        if (n == 0) return;
        const r: usize = @intCast(std.math.clamp(to, 0, n - 1));
        if (more and app.cursor != null and !app.oneOnly()) app.pickTo(r) else app.pickOnly(r);
    }

    fn oneOnly(app: *const App) bool {
        return if (app.choosing) |*c| c.one() else false;
    }

    fn deepest(app: *const App) f32 {
        const all = @as(f32, @floatFromInt(app.order.items.len)) * row_h + pad + @as(f32, if (app.strip() != .none) strip_h + pad else 0);
        return @max(0, all - (app.floor() - bar_h));
    }

    fn scrollTo(app: *App, to: f32, smooth: bool) void {
        app.target = std.math.clamp(to, 0, app.deepest());
        if (smooth) app.scroll.set(app.target, app.now, 130 * ms) else app.scroll.jump(app.target);
        app.dirty = true;
    }

    fn show(app: *App, row: usize) void {
        const y = @as(f32, @floatFromInt(row)) * row_h;
        const room = app.floor() - bar_h - pad - @as(f32, if (app.strip() != .none) strip_h + pad else 0);
        if (y < app.target) app.scrollTo(y, true) else if (y + row_h > app.target + room) app.scrollTo(y + row_h - room, true);
    }

    pub fn top(app: *const App) f32 {
        return app.scroll.value(app.now);
    }

    fn rowAt(app: *const App, p: [2]f32) ?usize {
        if (p[1] < bar_h or p[1] >= app.floor()) return null;
        const r: usize = @trunc((p[1] - bar_h + app.top()) / row_h);
        return if (r < app.order.items.len and p[0] < app.size[0] - 8) r else null;
    }

    // ── Doing ──

    pub fn say(app: *App, comptime f: []const u8, args: anytype, undo: bool) void {
        const s = std.fmt.bufPrint(&app.note, f, args) catch app.note[0..0];
        app.note_len = s.len;
        app.note_until = app.now + 6000 * ms;
        app.note_undo = undo;
        app.dirty = true;
    }

    fn do(app: *App, job: jobs.Job) void {
        app.worker.add(job) catch app.say("The computer ran out of memory", .{}, false);
        app.dirty = true;
    }

    fn act(app: *App, a: Act) Want {
        switch (a) {
            .open => return app.open(),
            .accept => return app.accept(),
            .cancel => return .close,
            .filter => |n| {
                app.choosing.?.filter = n;
                app.arrange();
            },
            .open_with => |n| {
                app.choice = n;
                return .open_with;
            },
            .terminal => return .terminal,
            .window => return .window,
            .cut => return if (app.picked() > 0 and !app.inTrash()) .cut else .nothing,
            .copy => return if (app.picked() > 0 and !app.inTrash()) .copy else .nothing,
            .paste => return .paste,
            .copy_path => return .copy_path,
            .rename => app.rename(),
            .folder => if (!app.inTrash()) app.do(.{ .folder = .{ .in = app.pathZ() orelse return .nothing, .name = "New folder" } }),
            .discard => app.discard(),
            .restore => app.bringBack(),
            .erase => app.askErase(false),
            .empty => app.askErase(true),
            .hidden => {
                app.hidden = !app.hidden;
                app.arrange();
            },
            .sort => |s| {
                app.sort = s;
                app.arrange();
            },
            .go => |p| app.go(p, .new),
            .undo => app.takeBack(),
            .stop => app.worker.stop(),
            .answer => |n| return app.answer(n),
        }
        return .nothing;
    }

    var path_buf: [linux.PATH_MAX]u8 = undefined;
    fn pathZ(app: *const App) ?[:0]const u8 {
        return std.fmt.bufPrintSentinel(&path_buf, "{s}", .{app.listing.path}, 0) catch null;
    }

    fn discard(app: *App) void {
        if (app.picked() == 0) return;
        if (app.inTrash()) return app.askErase(false);
        var arena: std.heap.ArenaAllocator = .init(app.gpa);
        defer arena.deinit();
        app.do(.{ .discard = app.pickedPaths(arena.allocator()) catch return });
    }

    fn bringBack(app: *App) void {
        var arena: std.heap.ArenaAllocator = .init(app.gpa);
        defer arena.deinit();
        var backs: std.ArrayList(jobs.Job.Back) = .empty;
        for (app.listing.items) |i| if (i.picked and i.ref != null) backs.append(arena.allocator(), .{ .ref = i.ref.?, .path = i.from }) catch return;
        if (backs.items.len > 0) app.do(.{ .restore = backs.items });
    }

    fn askErase(app: *App, all: bool) void {
        const n = if (all) app.listing.items.len else app.picked();
        if (n == 0 or !app.inTrash()) return;
        var ask: Ask = .{ .answers = if (all) &.{ "Empty trash", "Cancel" } else &.{ "Delete", "Cancel" }, .about = if (all) .empty else .erase };
        const s = (if (all) std.fmt.bufPrint(&ask.words, "Delete everything in the trash for good?", .{}) else if (n == 1) std.fmt.bufPrint(&ask.words, "Delete it for good?", .{}) else std.fmt.bufPrint(&ask.words, "Delete {d} things for good?", .{n})) catch return;
        ask.len = s.len;
        app.ask = ask;
        app.dirty = true;
    }

    fn answer(app: *App, n: u8) Want {
        const ask = app.ask orelse return .nothing;
        app.ask = null;
        app.dirty = true;
        switch (ask.about) {
            .clash => {
                if (app.pending) |p| if (n < 2) {
                    const t: jobs.Job.Transfer = .{ .from = p.from, .to = p.to, .clash = if (n == 0) .both else .replace };
                    app.do(if (p.move) .{ .move = t } else .{ .copy = t });
                };
                app.dropPending();
            },
            .erase, .empty => if (n == 0) {
                var arena: std.heap.ArenaAllocator = .init(app.gpa);
                defer arena.deinit();
                var refs: std.ArrayList(trash_mod.Ref) = .empty;
                for (app.listing.items) |i| if ((ask.about == .empty or i.picked) and i.ref != null) refs.append(arena.allocator(), i.ref.?) catch return .nothing;
                app.do(.{ .erase = refs.items });
            },
            .over => if (n == 0) return .choose,
        }
        return .nothing;
    }

    // ── Choosing for another app ──

    /// Enter, a double click, or Open in the menu.
    fn open(app: *App) Want {
        const c = &(app.choosing orelse return .open);
        // A folder is gone into, whatever is asked for.
        if (app.picked() == 1) for (app.listing.items) |i| if (i.picked and i.folder) {
            const path = fs.joinPath(app.gpa, app.listing.path, i.name) catch return .nothing;
            defer app.gpa.free(path);
            app.go(path, .new);
            return .nothing;
        };
        if (c.wantsFolder()) return .nothing;
        return app.accept();
    }

    /// The button: whether what is chosen can be handed over.
    fn accept(app: *App) Want {
        const c = &(app.choosing orelse return .nothing);
        if (app.inTrash()) {
            app.say("Not in the trash", .{}, false);
            return .nothing;
        }
        if (c.wantsFolder()) return .choose;
        if (c.kind != .save) {
            if (app.picked() == 0) return .nothing;
            for (app.listing.items) |i| if (i.picked and i.folder) return app.open();
            return .choose;
        }
        const name = std.mem.trim(u8, c.name.words.items, " ");
        if (name.len == 0) return .nothing;
        if (name[0] == '/' or name[0] == '~') {
            app.field.set(app.gpa, name, name.len);
            app.editing = .path;
            app.typed();
            return .nothing;
        }
        if (!fs.goodName(name)) {
            app.say("A name can't have / in it", .{}, false);
            return .nothing;
        }
        const dir = app.pathZ() orelse return .nothing;
        if (linux.errno(linux.faccessat(linux.AT.FDCWD, dir, 2, 0)) != .SUCCESS) {
            app.say("You can't save in this folder", .{}, false);
            return .nothing;
        }
        const path = fs.joinPath(app.gpa, app.listing.path, name) catch return .nothing;
        defer app.gpa.free(path);
        const there = fs.infoAt(linux.AT.FDCWD, path, 0) catch return .choose;
        if (there.isDir()) {
            app.go(path, .new);
            return .nothing;
        }
        var ask: Ask = .{ .answers = &.{ "Replace", "Cancel" }, .about = .over };
        const s = std.fmt.bufPrint(&ask.words, "{s} is already here", .{short(name)}) catch return .nothing;
        ask.len = s.len;
        app.ask = ask;
        app.dirty = true;
        return .nothing;
    }

    /// What was chosen, as paths.
    pub fn chosen(app: *const App, a: std.mem.Allocator) ![]const [:0]const u8 {
        const c = &(app.choosing orelse return &.{});
        const here: []const [:0]const u8 = try a.dupe([:0]const u8, &.{if (c.kind == .save) try fs.joinPath(a, app.listing.path, std.mem.trim(u8, c.name.words.items, " ")) else try a.dupeSentinel(u8, app.listing.path, 0)});
        if (c.kind == .save) return here;
        const paths = try app.pickedPaths(a);
        return if (paths.len == 0 and c.wantsFolder()) here else paths;
    }

    /// Brings files from the clipboard into the folder `into`, the one shown when it was asked for.
    pub fn bring(app: *App, into: []const u8, paths: jobs.Paths, move: bool) void {
        if (paths.len == 0 or std.mem.eql(u8, into, list.trash_path)) return;
        app.dropPending();
        var arena: std.heap.ArenaAllocator = .init(app.gpa);
        const a = arena.allocator();
        var clashes: usize = 0;
        var one: []const u8 = "";
        const from = a.alloc([:0]const u8, paths.len) catch return arena.deinit();
        for (from, paths) |*o, p| {
            o.* = a.dupeSentinel(u8, p, 0) catch return arena.deinit();
            const here = std.mem.eql(u8, fs.parentPath(p) orelse "", into);
            const there = fs.joinPath(a, into, fs.baseName(p)) catch return arena.deinit();
            if (!here and fs.exists(linux.AT.FDCWD, there)) {
                clashes += 1;
                one = fs.baseName(p);
            }
        }
        const to = a.dupeSentinel(u8, into, 0) catch return arena.deinit();
        if (clashes == 0) {
            app.do(if (move) .{ .move = .{ .from = from, .to = to } } else .{ .copy = .{ .from = from, .to = to } });
            return arena.deinit();
        }
        var ask: Ask = .{ .answers = &.{ "Keep both", "Replace", "Cancel" }, .about = .clash };
        // "here" only while that is the folder they see.
        const seen = std.mem.eql(u8, into, app.listing.path);
        const in = if (seen) "" else "in ";
        const where = if (seen) "here" else short(fs.baseName(into));
        const s = (if (clashes == 1) std.fmt.bufPrint(&ask.words, "{s} is already {s}{s}", .{ short(one), in, where }) else std.fmt.bufPrint(&ask.words, "{d} of these are already {s}{s}", .{ clashes, in, where })) catch return arena.deinit();
        ask.len = s.len;
        app.ask = ask;
        app.pending = .{ .arena = arena, .from = from, .to = to, .move = move };
        app.dirty = true;
    }

    fn takeBack(app: *App) void {
        app.again(&app.undo, false);
    }
    fn again(app: *App, from: *std.ArrayList(Kept), redo: bool) void {
        if (app.worker.now() != null) return;
        var k = from.pop() orelse return app.say("{s}", .{@as([]const u8, if (redo) "Nothing to do again" else "Nothing to undo")}, false);
        defer k.r.deinit();
        app.note_len = 0;
        app.do(.{ .undo = .{ .steps = k.r.steps, .again = redo } });
    }

    /// Takes in what the thread has finished. Call it when it wakes us.
    pub fn finished(app: *App) void {
        while (app.worker.take()) |r_in| {
            var r = r_in;
            app.tell(&r);
            if (r.places.len > 0) {
                app.dropComing();
                var arena: std.heap.ArenaAllocator = .init(app.gpa);
                const a = arena.allocator();
                if (a.alloc([:0]const u8, r.places.len)) |paths| {
                    for (paths, r.places) |*o, p| o.* = a.dupeSentinel(u8, p, 0) catch "";
                    app.coming = .{ .arena = arena, .paths = paths, .edit = r.kind == .folder };
                } else |_| arena.deinit();
            }
            if (r.steps.len > 0) {
                if (r.kind != .undo or r.again) app.keep(&app.undo, r) else app.keep(&app.redo, r);
                if (r.kind != .undo) {
                    for (app.redo.items) |*k| k.r.deinit();
                    app.redo.clearRetainingCapacity();
                }
            } else r.deinit();
            app.reload();
        }
    }

    fn keep(app: *App, to: *std.ArrayList(Kept), r: jobs.Result) void {
        if (to.items.len >= 50) {
            var old = to.orderedRemove(0);
            old.r.deinit();
        }
        var mine = r;
        to.append(app.gpa, .{ .r = r }) catch mine.deinit();
    }

    fn tell(app: *App, r: *const jobs.Result) void {
        if (r.trouble.count > 0) {
            const what = switch (r.kind) {
                .copy => "copy",
                .move => "move",
                .discard => "throw away",
                .restore => "restore",
                .erase => "delete",
                .rename => "rename",
                .folder => "make",
                .undo => "undo",
            };
            if (r.trouble.count == 1) return app.say("Couldn't {s} {s}: {s}", .{ what, r.trouble.name(), fs.say(r.trouble.err) }, r.steps.len > 0);
            return app.say("Couldn't {s} {s} and {d} more: {s}", .{ what, r.trouble.name(), r.trouble.count - 1, fs.say(r.trouble.err) }, r.steps.len > 0);
        }
        if (r.stopped) return app.say("Stopped", .{}, r.steps.len > 0);
        switch (r.kind) {
            .discard => if (r.worked == 1) app.say("{s} is in the trash", .{r.name}, true) else app.say("{d} things are in the trash", .{r.worked}, true),
            .restore => if (r.worked == 1) app.say("{s} is back where it was", .{r.name}, true) else app.say("{d} things are back where they were", .{r.worked}, true),
            .undo => app.say("{s}", .{@as([]const u8, if (r.again) "Done again" else "Undone")}, false),
            else => {},
        }
    }

    /// Picks what a job brought, when it is in this folder.
    fn pickComing(app: *App) void {
        const c = app.coming orelse return;
        var first: ?usize = null;
        for (c.paths) |p| if (std.mem.eql(u8, fs.parentPath(p) orelse "", app.listing.path)) if (app.rowOf(fs.baseName(p))) |r| {
            if (first == null) {
                app.pickNone();
                first = r;
            }
            app.item(r).picked = true;
        };
        const edit = c.edit;
        app.dropComing();
        if (first) |r| {
            app.cursor = r;
            app.anchor = r;
            app.show(r);
            if (edit) app.rename();
        }
    }

    fn dropPending(app: *App) void {
        if (app.pending) |*p| p.arena.deinit();
        app.pending = null;
    }
    pub fn dropCut(app: *App) void {
        if (app.cut) |*c| c.arena.deinit();
        app.cut = null;
        app.dirty = true;
    }
    fn dropComing(app: *App) void {
        if (app.coming) |*c| c.arena.deinit();
        app.coming = null;
    }
    /// Remembers what is picked as cut.
    pub fn markCut(app: *App) void {
        app.dropCut();
        var arena: std.heap.ArenaAllocator = .init(app.gpa);
        const a = arena.allocator();
        var names: std.ArrayList([]const u8) = .empty;
        for (app.listing.items) |i| if (i.picked) names.append(a, a.dupe(u8, i.name) catch "") catch {};
        app.cut = .{ .arena = arena, .in = a.dupe(u8, app.listing.path) catch "", .names = names.items };
        app.cut.?.arena = arena;
    }
    pub fn isCut(app: *const App, i: *const list.Item) bool {
        const c = app.cut orelse return false;
        if (!std.mem.eql(u8, c.in, app.listing.path)) return false;
        for (c.names) |n| if (std.mem.eql(u8, n, i.name)) return true;
        return false;
    }

    // ── Typing names ──

    fn rename(app: *App) void {
        const c = app.cursor orelse return;
        if (app.inTrash() or c >= app.order.items.len or app.picked() != 1 or !app.item(c).picked) return;
        const i = app.item(c);
        if (!std.unicode.utf8ValidateSlice(i.name)) return app.say("That name has signs in it I can't type", .{}, false);
        app.editing = .name;
        app.field.set(app.gpa, i.name, if (i.folder) i.name.len else fs.stemEnd(i.name));
        app.dirty = true;
    }

    fn stopEditing(app: *App) void {
        if (app.editing == .no) return;
        app.dirty = true;
        app.closed +%= 1;
        app.editing = .no;
    }

    fn typed(app: *App) void {
        const what = app.editing;
        app.stopEditing();
        const words = std.mem.trim(u8, app.field.words.items, " ");
        switch (what) {
            .name => {
                const c = app.cursor orelse return;
                if (c >= app.order.items.len or words.len == 0 or std.mem.eql(u8, words, app.item(c).name)) return;
                const path = fs.joinPath(app.gpa, app.listing.path, app.item(c).name) catch return;
                defer app.gpa.free(path);
                app.do(.{ .rename = .{ .path = path, .name = words } });
            },
            .path => {
                if (words.len == 0) return;
                var buf: [linux.PATH_MAX]u8 = undefined;
                const full = (if (words[0] == '~') std.fmt.bufPrint(&buf, "{s}{s}", .{ app.home, words[1..] }) else if (words[0] == '/') std.fmt.bufPrint(&buf, "{s}", .{words}) else std.fmt.bufPrint(&buf, "{s}/{s}", .{ app.listing.path, words })) catch return;
                const clean = std.fs.path.resolvePosix(app.gpa, &.{full}) catch return;
                defer app.gpa.free(clean);
                app.go(clean, .new);
            },
            .no => {},
        }
    }

    /// Where `pasteText` would put it now.
    pub fn spot(app: *const App) Spot {
        if (app.editing != .no) return .{ .what = .field, .opened = app.closed };
        return .{ .what = if (app.choosing != null and app.choosing.?.typing) .name else .find };
    }

    /// Text from the clipboard.
    pub fn pasteText(app: *App, s: []const u8) void {
        const one = std.mem.sliceTo(std.mem.trim(u8, s, " \r\n\t"), '\n');
        switch (app.spot().what) {
            .field => app.field.put(app.gpa, one),
            .name => app.choosing.?.name.put(app.gpa, one),
            .find => if (one.len > 0 and one.len < 200 and std.unicode.utf8ValidateSlice(one)) app.seek(one),
        }
        app.dirty = true;
    }

    fn seek(app: *App, s: []const u8) void {
        app.find.appendSlice(app.gpa, s) catch {};
        app.found();
    }
    fn found(app: *App) void {
        app.target = 0;
        app.pickNone();
        app.arrange();
        app.cursor = null;
        if (app.find.items.len > 0 and app.order.items.len > 0) app.pickOnly(0);
        app.hover = null;
    }

    pub fn key(app: *App, e: *const input.KeyEvent, now: u64) Want {
        app.now = now;
        app.mods = e.mods;
        if (!e.down()) return .nothing;
        const held = e.state == .repeated;
        app.dirty = true;
        if (app.menu) |*m| {
            switch (e.key) {
                .escape => app.closeMenu(),
                .down, .up, .tab => {
                    const n = m.lines.len;
                    const back = e.key == .up or e.key == .tab and e.mods.shift;
                    m.hover = if (m.hover) |h| (h + (if (back) n - 1 else 1)) % n else if (back) n - 1 else 0;
                },
                .enter, .kp_enter, .space => if (m.hover) |h| return app.choose(h),
                else => {},
            }
            return .nothing;
        }
        if (app.editing != .no) {
            switch (e.key) {
                .escape => app.stopEditing(),
                .enter, .kp_enter => app.typed(),
                else => if (e.mods.ctrl and e.isKey(.v)) return .paste else {
                    _ = app.field.key(app.gpa, e);
                },
            }
            return .nothing;
        }
        if (app.ask) |a| {
            switch (e.key) {
                // The safe answer is the last one, or keeping both.
                .escape => return app.answer(@intCast(a.answers.len - 1)),
                .enter, .kp_enter => if (!held) return app.answer(0),
                else => {},
            }
            return .nothing;
        }
        if (app.choosing) |*c| if (c.typing and !e.mods.alt and !e.mods.super) {
            switch (e.key) {
                .escape => return .close,
                .enter, .kp_enter => return if (held) .nothing else app.accept(),
                // Over to the list, where typing looks for names instead.
                .tab => c.typing = false,
                .down, .up, .page_down, .page_up => c.typing = false,
                else => {},
            }
            if (e.key == .tab) return .nothing;
            if (c.typing and (c.name.key(app.gpa, e) or !e.mods.ctrl)) return .nothing;
        } else if (c.kind == .save and e.key == .tab) {
            c.typing = true;
            return .nothing;
        };
        if (e.mods.ctrl and !e.mods.alt) {
            if (held and !e.isKey(.z)) return .nothing;
            if (e.isKey(.c)) return if (e.mods.shift) .copy_path else app.act(.copy);
            if (e.isKey(.x)) return app.act(.cut);
            if (e.isKey(.v)) return .paste;
            if (e.isKey(.a)) {
                if (app.oneOnly()) return .nothing;
                for (app.order.items) |o| app.listing.items[o].picked = true;
                return .nothing;
            }
            if (e.isKey(.z)) {
                if (e.mods.shift) app.again(&app.redo, true) else app.takeBack();
            } else if (e.isKey(.y)) app.again(&app.redo, true) else if (e.isKey(.h)) _ = app.act(.hidden) else if (e.isKey(.n)) return if (e.mods.shift) app.act(.folder) else .window else if (e.isKey(.l)) {
                app.editing = .path;
                app.field.set(app.gpa, if (app.inTrash()) "" else app.listing.path, std.math.maxInt(usize));
            } else if (e.isKey(.q) or e.isKey(.w)) return .close else if (e.isKey(.r)) app.reload();
            return .nothing;
        }
        if (e.mods.alt) {
            switch (e.key) {
                .left => app.travel(&app.behind, &app.ahead),
                .right => app.travel(&app.ahead, &app.behind),
                .up => app.up(),
                .down => return app.open(),
                else => {},
            }
            return .nothing;
        }
        if (e.mods.super) return .nothing;
        const c: isize = if (app.cursor) |x| @intCast(x) else -1;
        const page: isize = @trunc((app.floor() - bar_h) / row_h - 1);
        switch (e.key) {
            .down => app.step(c + 1, e.mods.shift),
            .up => app.step(if (c < 0) @as(isize, @intCast(app.order.items.len)) - 1 else c - 1, e.mods.shift),
            .page_down => app.step(c + page, e.mods.shift),
            .page_up => app.step(c - page, e.mods.shift),
            .home => app.step(0, e.mods.shift),
            .end => app.step(std.math.maxInt(isize) - 1, e.mods.shift),
            .enter, .kp_enter => if (!held) return if (app.choosing != null and app.picked() == 0) app.accept() else app.open(),
            .f2 => app.rename(),
            .f5 => app.reload(),
            .delete => if (!held) app.discard(),
            .backspace => if (app.find.items.len > 0) {
                var n = app.find.items.len - 1;
                while (n > 0 and app.find.items[n] & 0xc0 == 0x80) n -= 1;
                app.find.shrinkRetainingCapacity(n);
                app.found();
            } else if (!held) app.up(),
            .escape => if (app.worker.now() != null) app.worker.stop() else if (app.note_len > 0) {
                app.note_len = 0;
            } else if (app.find.items.len > 0) {
                app.find.clearRetainingCapacity();
                app.found();
            } else if (app.picked() > 0) {
                app.pickNone();
                app.cursor = null;
            } else if (!held) return .close,
            else => {
                const s = e.text();
                if (s.len == 0 or s[0] == ' ' and app.find.items.len == 0) return .nothing;
                app.seek(s);
            },
        }
        return .nothing;
    }

    // ── The menu ──

    pub fn closeMenu(app: *App) void {
        if (app.menu) |*m| m.arena.deinit();
        app.menu = null;
        app.dirty = true;
    }

    fn choose(app: *App, n: usize) Want {
        const a = app.menu.?.lines[n].act;
        // A path in it lives in the menu: copied before that goes.
        if (a == .go) {
            const p = app.gpa.dupe(u8, a.go) catch return .nothing;
            defer app.gpa.free(p);
            app.closeMenu();
            app.go(p, .new);
            return .nothing;
        }
        app.closeMenu();
        return app.act(a);
    }

    /// Opens a menu that grows from `from`.
    pub fn openMenu(app: *App, arena: std.heap.ArenaAllocator, lines: []const Line, from: [2]f32) void {
        app.closeMenu();
        var w: f32 = 120;
        var h: f32 = 10;
        for (lines) |l| {
            const left: f32 = if (l.icon.len > 0) 30 else 0;
            const right: f32 = if (l.hint.len > 0) 28 + text.measure(app.fonts, draw_mod.hint_style, l.hint) else if (l.on) 24 else 0;
            w = @max(w, 34 + left + text.measure(app.fonts, draw_mod.menu_style, l.words) + right);
            h += menu_row + @as(f32, if (l.gap) 9 else 0);
        }
        w = @min(@ceil(w), app.size[0] - 8);
        const x = std.math.clamp(from[0], 4, @max(4, app.size[0] - w - 4));
        const y = std.math.clamp(from[1], 4, @max(4, app.size[1] - h - 4));
        app.menu = .{ .arena = arena, .lines = lines, .from = from, .at = .{ @round(x), @round(y) }, .size = .{ w, h }, .when = app.now };
        app.animate(app.now + 160 * ms);
        app.hover = null;
    }

    /// The menu for what is picked, or for the folder. `openers` are programs that can open it.
    pub fn fileMenu(app: *App, openers: []const []const u8, from: [2]f32) void {
        var arena: std.heap.ArenaAllocator = .init(app.gpa);
        const a = arena.allocator();
        var l: std.ArrayList(Line) = .empty;
        const n = app.picked();
        build: {
            if (app.inTrash()) {
                if (n > 0) {
                    l.append(a, .{ .words = "Put back", .act = .restore }) catch break :build;
                    l.append(a, .{ .words = "Delete for good", .act = .erase, .hint = "Del" }) catch break :build;
                }
                l.append(a, .{ .words = "Empty trash", .act = .empty, .gap = n > 0 }) catch break :build;
            } else if (n > 0) {
                l.append(a, .{ .words = "Open", .act = .open, .hint = "Enter" }) catch break :build;
                if (app.choosing == null) for (openers, 0..) |o, i| l.append(a, .{ .words = a.print("Open with {s}", .{o}) catch break :build, .act = .{ .open_with = i } }) catch break :build;
                l.append(a, .{ .words = "Cut", .act = .cut, .hint = "Ctrl X", .gap = true }) catch break :build;
                l.append(a, .{ .words = "Copy", .act = .copy, .hint = "Ctrl C" }) catch break :build;
                l.append(a, .{ .words = "Copy path", .act = .copy_path, .hint = "Ctrl Shift C" }) catch break :build;
                if (n == 1) l.append(a, .{ .words = "Rename", .act = .rename, .hint = "F2", .gap = true }) catch break :build;
                l.append(a, .{ .words = "Move to trash", .act = .discard, .hint = "Del", .gap = n > 1 }) catch break :build;
            } else {
                l.append(a, .{ .words = "New folder", .act = .folder, .hint = "Ctrl Shift N" }) catch break :build;
                l.append(a, .{ .words = "Paste", .act = .paste, .hint = "Ctrl V" }) catch break :build;
                if (app.choosing == null) l.append(a, .{ .words = "Open a terminal here", .act = .terminal, .gap = true }) catch break :build;
                if (app.choosing == null) l.append(a, .{ .words = "New window", .act = .window, .hint = "Ctrl N" }) catch break :build;
            }
        }
        app.openMenu(arena, l.items, from);
    }

    fn sortMenu(app: *App, from: [2]f32) void {
        var arena: std.heap.ArenaAllocator = .init(app.gpa);
        const lines = arena.allocator().dupe(Line, &.{
            .{ .words = "A to Z", .act = .{ .sort = .name }, .on = app.sort == .name },
            .{ .words = "Newest first", .act = .{ .sort = .newest }, .on = app.sort == .newest },
            .{ .words = "Largest first", .act = .{ .sort = .largest }, .on = app.sort == .largest },
            .{ .words = "Hidden files", .act = .hidden, .on = app.hidden, .gap = true },
        }) catch return;
        app.openMenu(arena, lines, from);
    }

    fn filterMenu(app: *App, from: [2]f32) void {
        const c = &(app.choosing orelse return);
        var arena: std.heap.ArenaAllocator = .init(app.gpa);
        var l: std.ArrayList(Line) = .empty;
        for (c.filters[0..@min(c.filters.len, 12)], 0..) |f, i| l.append(arena.allocator(), .{ .words = f.name, .act = .{ .filter = i }, .on = i == c.filter }) catch return;
        app.openMenu(arena, l.items, from);
    }

    fn placesMenu(app: *App, from: [2]f32) void {
        var arena: std.heap.ArenaAllocator = .init(app.gpa);
        const a = arena.allocator();
        var l: std.ArrayList(Line) = .empty;
        for (app.places) |p| l.append(a, .{ .words = p.name, .act = .{ .go = p.path }, .icon = p.icon }) catch return;
        var gap = true;
        const mounts = trash_mod.mounts(a) catch &.{};
        for (mounts) |m| for ([_][]const u8{ "/run/media/", "/media/", "/mnt/" }) |p| if (std.mem.startsWith(u8, m, p)) {
            l.append(a, .{ .words = fs.baseName(m), .act = .{ .go = m }, .icon = &.{ "drive-removable-media", "drive-harddisk" }, .gap = gap }) catch return;
            gap = false;
        };
        l.append(a, .{ .words = "Computer", .act = .{ .go = "/" }, .icon = &.{ "computer", "drive-harddisk" }, .gap = gap }) catch return;
        l.append(a, .{ .words = "Trash", .act = .{ .go = list.trash_path }, .icon = &.{"user-trash"} }) catch return;
        app.openMenu(arena, l.items, from);
    }

    pub fn menuLineAt(app: *const App, p: [2]f32) ?usize {
        const m = app.menu orelse return null;
        if (p[0] < m.at[0] or p[0] >= m.at[0] + m.size[0]) return null;
        var y = m.at[1] + 5;
        for (m.lines, 0..) |l, i| {
            if (l.gap) y += 9;
            if (p[1] >= y and p[1] < y + menu_row) return i;
            y += menu_row;
        }
        return null;
    }

    // ── The strip at the bottom ──

    pub const Strip = enum { none, ask, busy, note, picked };
    pub fn strip(app: *const App) Strip {
        if (app.ask != null) return .ask;
        if (app.worker.now()) |n| if (app.now -| n.since > 250 * ms) return .busy;
        if (app.note_len > 0 and app.note_until > app.now) return .note;
        if (app.picked() > 1) return .picked;
        return .none;
    }

    // ── The pointer ──

    fn point(app: *App) void {
        const p = app.pointer;
        var row: ?usize = null;
        if (app.menu) |*m| {
            const h = if (p) |x| app.menuLineAt(x) else null;
            if (h != null and h != m.hover) {
                m.hover = h;
                app.dirty = true;
            }
        } else if (p) |x| row = if (draw_mod.stripAt(app, x)) null else app.rowAt(x);
        if (row != app.hover) app.dirty = true;
        app.hover = row;
    }

    pub fn shape(app: *const App) input.Shape {
        const p = app.pointer orelse return .default;
        if (app.menu == null and (draw_mod.barAt(app, p) != null or draw_mod.stripAct(app, p) != null)) return .pointer;
        if (app.menu == null) if (draw_mod.footAt(app, p)) |h| return if (h == .name) .text else .pointer;
        return .default;
    }

    pub fn mouse(app: *App, f: *const input.Frame, now: u64) Want {
        app.now = now;
        const b = input.pointer.button;
        if (f.left != 0) app.pointer = null;
        if (f.surface != 0) app.pointer = .{ f.x, f.y };
        if (f.scroll.any() and app.menu == null) {
            const steps: f32 = @floatFromInt(f.scroll.steps120[1]);
            if (steps != 0) app.scrollTo(app.target + steps / 120 * row_h * 3, true) else if (f.scroll.dy != 0) app.scrollTo(app.target + f.scroll.dy, false);
        }
        app.point();
        if (f.pressed(b.side) or f.pressed(b.back)) app.travel(&app.behind, &app.ahead);
        if (f.pressed(b.extra) or f.pressed(b.forward)) app.travel(&app.ahead, &app.behind);
        const p = app.pointer orelse return .nothing;
        if (f.released(b.left) or f.cancelled) {
            if (app.sweep != null) app.dirty = true;
            app.sweep = null;
            app.grab = null;
        }
        if (app.grab) |g| {
            const s = draw_mod.thumb(app) orelse return .nothing;
            const room = app.floor() - bar_h - 6 - s.h;
            app.scrollTo((p[1] - g - bar_h - 3) / @max(room, 1) * app.deepest(), false);
            return .nothing;
        }
        if (app.sweep) |from| if (f.moved) app.sweepTo(from, p);
        const left = f.pressed(b.left);
        const right = f.pressed(b.right);
        if (!left and !right) return .nothing;
        app.dirty = true;
        if (app.menu != null) {
            if (left) if (app.menuLineAt(p)) |n| return app.choose(n);
            const m = app.menu.?;
            const inside = p[0] >= m.at[0] and p[0] < m.at[0] + m.size[0] and p[1] >= m.at[1] and p[1] < m.at[1] + m.size[1];
            if (!inside) app.closeMenu();
            if (left or inside) return .nothing;
            app.point();
        }
        if (app.editing != .no) {
            if (app.editing == .name) app.typed() else app.stopEditing();
        }
        if (p[1] >= app.floor()) {
            if (left) if (draw_mod.footAt(app, p)) |h| switch (h) {
                .accept => return app.accept(),
                .cancel => return .close,
                .filter => app.filterMenu(p),
                .name => {
                    const c = &app.choosing.?;
                    c.typing = true;
                    c.name.caret = draw_mod.nameCaret(app, p[0]);
                    if (!app.mods.shift) c.name.mark = c.name.caret;
                },
            };
            return .nothing;
        }
        if (app.choosing) |*c| c.typing = false;
        if (left) if (draw_mod.stripAct(app, p)) |a| return app.act(a);
        if (draw_mod.stripAt(app, p)) return .nothing;
        if (draw_mod.barAt(app, p)) |hit| switch (hit) {
            .places => {
                app.placesMenu(p);
                return .nothing;
            },
            .new_folder => return app.act(.folder),
            .sort => {
                app.sortMenu(p);
                return .nothing;
            },
            .crumb => |n| if (left) {
                var buf: [linux.PATH_MAX]u8 = undefined;
                const path = app.listing.path[0..n];
                @memcpy(buf[0..n], path);
                if (n < app.listing.path.len) app.go(buf[0..n], .new) else {
                    app.target = 0;
                    app.scrollTo(0, true);
                }
                return .nothing;
            },
        };
        if (left) if (draw_mod.thumb(app)) |t| if (p[0] >= app.size[0] - 12 and p[1] > bar_h) {
            app.grab = if (p[1] >= t.y and p[1] < t.y + t.h) p[1] - t.y else t.h / 2;
            return .nothing;
        };
        const row = app.hover orelse {
            if (p[1] < bar_h) return if (left) .drag else .nothing; // the bar moves the window
            if (!app.mods.ctrl and !app.mods.shift) {
                app.pickNone();
                app.cursor = null;
            }
            if (right) return .menu;
            if (app.oneOnly()) return .nothing;
            app.sweep = .{ p[0], p[1] + app.top() };
            return .nothing;
        };
        if (right) {
            if (!app.item(row).picked) app.pickOnly(row);
            app.cursor = row;
            return .menu;
        }
        const twice = app.last_click.row == row and now -| app.last_click.when < 400 * ms;
        app.last_click = .{ .row = row, .when = if (twice) 0 else now };
        const alone = app.oneOnly();
        if (app.mods.shift and !alone) app.pickTo(row) else if (app.mods.ctrl and !alone) {
            app.item(row).picked = !app.item(row).picked;
            app.cursor = row;
            app.anchor = row;
        } else {
            if (twice) return app.open();
            app.pickOnly(row);
            // Saving over a file, or under nearly its name.
            if (app.choosing) |*c| if (c.kind == .save and !app.item(row).folder) c.name.set(app.gpa, app.item(row).shown, fs.stemEnd(app.item(row).shown));
        }
        return .nothing;
    }

    fn sweepTo(app: *App, from: [2]f32, p: [2]f32) void {
        const a = from[1] - bar_h;
        const b = p[1] + app.top() - bar_h;
        if (@abs(a - b) < 4) return;
        // Past the edge: the list moves along.
        if (p[1] > app.floor() - 12) app.scrollTo(app.target + 8, false);
        if (p[1] < bar_h + 6) app.scrollTo(app.target - 8, false);
        for (app.order.items, 0..) |o, r| {
            const y = @as(f32, @floatFromInt(r)) * row_h;
            app.listing.items[o].picked = y < @max(a, b) and y + row_h > @min(a, b);
        }
        app.dirty = true;
    }

    pub fn paint(app: *App, canvas: *zui.draw.Canvas, now: u64) void {
        app.now = now;
        if (app.note_len > 0 and now >= app.note_until) app.note_len = 0;
        // The strip came or went, or the window changed size.
        if (app.target > app.deepest()) app.scrollTo(app.target, false);
        draw_mod.paint(app, canvas, now);
    }
};

/// As much of a file's name as fits in a question.
fn short(name: []const u8) []const u8 {
    var s = name[0..@min(name.len, 60)];
    while (s.len > 0 and !std.unicode.utf8ValidateSlice(s)) s = s[0 .. s.len - 1];
    return s;
}

/// Whether `name` is what `glob` says ("*.jp[e]g"), capitals or not.
fn globs(glob: []const u8, name: []const u8) bool {
    if (glob.len == 0) return name.len == 0;
    switch (glob[0]) {
        '*' => {
            var i: usize = 0;
            while (i <= name.len) : (i += 1) if (globs(glob[1..], name[i..])) return true;
            return false;
        },
        '?' => return name.len > 0 and globs(glob[1..], name[1..]),
        '[' => {
            const end = std.mem.findScalar(u8, glob, ']') orelse return false;
            if (name.len == 0) return false;
            const c = std.ascii.toLower(name[0]);
            const hit = for (glob[1..end]) |g| {
                if (std.ascii.toLower(g) == c) break true;
            } else false;
            return hit and globs(glob[end + 1 ..], name[1..]);
        },
        else => |c| return name.len > 0 and std.ascii.toLower(c) == std.ascii.toLower(name[0]) and globs(glob[1..], name[1..]),
    }
}

test "globs" {
    for ([_][2][]const u8{ .{ "*.jpg", "A.JPG" }, .{ "*.[jJ][pP]g", "x.jpg" }, .{ "*", "" }, .{ "a?c*", "abcd" } }) |c| try std.testing.expect(globs(c[0], c[1]));
    for ([_][2][]const u8{ .{ "*.jpg", "jpg" }, .{ "*.png", "a.png.txt" }, .{ "?", "" } }) |c| try std.testing.expect(!globs(c[0], c[1]));
}
