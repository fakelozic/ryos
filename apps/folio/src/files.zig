//! What the app does with files and tabs: opening, saving, naming, closing, the open folder and its
//! memory, and files other programs change. All of it on an `App`.
//!
//! **Closing never loses a text, and rarely asks.** Closing the window keeps every unsaved text in its
//! recovery copy, and it is in its tab again the next time (`putBack`). Closing the tab of a text without
//! a name makes it a file in the open folder, called after its first line. Only the tab of a file with
//! unsaved changes asks, and so does opening another folder: Save, Discard, Cancel, and nothing is dropped
//! before the last answer. When a copy can't be written, the window asks too. `:q!` drops without asking,
//! as in Vim.
//!
//! **A file has one tab.** Opening it again, by any path that leads to it, brings that in front.
//!
//! **A file another program changed** is loaded again when nobody changed it here (`u` brings the old
//! text back). With changes here both stay as they are, the person is told, and saving asks which to
//! keep. Files are looked at when their folder says something changed, when the window gets the
//! keyboard, when their tab comes in front, and always again by the save itself.

const std = @import("std");
const zui = @import("zui");
const core = @import("core");
const App = @import("App.zig");
const reading = @import("reading.zig");
const Tab = @import("Tab.zig");
const Recovery = @import("Recovery.zig");
const Browser = @import("Browser.zig");
const Finder = @import("Finder.zig");
const Search = @import("search/Search.zig");
const State = @import("workspace/State.zig");
const Tree = @import("workspace/Tree.zig");
const entries = @import("workspace/entries.zig");
const rescue = @import("rescue.zig");
const fs = @import("shared").fs;
const bin = @import("shared").trash;
const recent = @import("shared").recent;

const Io = std.Io;
const linux = std.os.linux;
const sys = zui.os.sys;
const disk = core.disk;

/// How long after a change in a folder its files are looked at.
const settle_ns: u64 = 120 * std.time.ns_per_ms;
/// How long after a change of the tabs they are written down.
const session_ns: u64 = 500 * std.time.ns_per_ms;

/// What is being closed.
pub const Closing = union(enum) {
    tab: u32,
    window,
    /// The open folder, for this one. Owned.
    folder: []u8,

    pub fn deinit(c: *Closing, gpa: std.mem.Allocator) void {
        if (c.* == .folder) gpa.free(c.folder);
        c.* = undefined;
    }
};

// ── Reading ──

/// What opening a path found.
pub const Found = union(enum) {
    /// The file, read (free its bytes).
    file: disk.Opened,
    /// No such file.
    new,
    folder,
    /// A file folio can't edit.
    problem: disk.Problem,
    failed: anyerror,
};

pub fn find(io: Io, gpa: std.mem.Allocator, dir: Io.Dir, path: []const u8) Found {
    const opened = disk.load(io, gpa, dir, path) catch |err| return switch (err) {
        error.FileNotFound => .new,
        error.IsDir => .folder,
        else => .{ .failed = err },
    };
    if (opened.problem) |problem| {
        gpa.free(opened.bytes);
        return .{ .problem = problem };
    }
    return .{ .file = opened };
}

fn sayProblem(a: *App, name: []const u8, found: Found) void {
    switch (found) {
        .file => {},
        .new => a.say(.err, "{s} isn't there any more", .{name}),
        .folder => a.say(.err, "{s} is a folder", .{name}),
        .problem => |p| switch (p) {
            .binary => a.say(.err, "{s} isn't text", .{name}),
            .not_utf8 => a.say(.err, "{s} isn't UTF-8 text, the only kind folio opens", .{name}),
            .too_big => a.say(.err, "{s} is over {d} MiB, more than folio opens", .{ name, disk.max_bytes >> 20 }),
        },
        .failed => |err| a.say(.err, "{s} can't be opened: {s}", .{ name, disk.describe(err) }),
    }
}

// ── Tabs ──

pub fn tabOf(a: *const App, id: u32) ?*Tab {
    for (a.tabs.items) |t| if (t.id == id) return t;
    return null;
}

fn indexOf(a: *const App, t: *const Tab) usize {
    return std.mem.findScalar(*Tab, a.tabs.items, @constCast(t)).?;
}

fn byPath(a: *const App, full: []const u8) ?*Tab {
    if (full.len == 0) return null;
    for (a.tabs.items) |t| if (std.mem.eql(u8, t.full, full)) return t;
    return null;
}

/// The tab of the file itself, whatever it was called when it was opened.
fn byIdentity(a: *const App, id: *const disk.Identity) ?*Tab {
    for (a.tabs.items) |t| if (t.identity) |*own| if (own.device == id.device and own.inode == id.inode) return t;
    return null;
}

/// The folder paths are relative to.
pub fn base(a: *const App, buf: *[4096]u8) []const u8 {
    return (if (a.dir.handle == std.posix.AT.FDCWD) sys.currentFolder(buf) else sys.pathOf(a.dir.handle, buf)) catch "";
}

/// Makes a tab at the end, in the look its file had the last time. It doesn't come in front.
pub fn addTab(a: *App, path: []const u8, bytes: []const u8, identity: ?disk.Identity) !*Tab {
    try a.tabs.ensureUnusedCapacity(a.gpa, 1);
    const t = try a.gpa.create(Tab);
    errdefer a.gpa.destroy(t);
    var buf: [4096]u8 = undefined;
    try t.init(a.gpa, a.next_id, &a.shared, base(a, &buf), path, bytes, identity);
    a.next_id +%= 1;
    t.ed.rows = .{ .ctx = a, .move = App.rowMove, .edge = App.rowEdge };
    if (path.len == 0) t.kind = a.state.settings.ending().as();
    applyLook(a, t);
    relabel(a, t);
    a.tabs.appendAssumeCapacity(t);
    a.watch_stale = true;
    a.session_stale = true;
    return t;
}

/// What a file is remembered by: its path in the open folder, else the whole one.
fn keyOf(a: *const App, full: []const u8) []const u8 {
    const tree = if (a.tree) |*tree| tree else return full;
    return tree.inside(full) orelse full;
}

fn applyLook(a: *App, t: *Tab) void {
    if (t.full.len == 0) return;
    const was = a.memory.look(keyOf(a, t.full));
    t.family = was.font;
    if (t.asleep) return;
    t.ed.place(t.doc.floorBoundary(@min(was.cursor, t.doc.len())));
    t.scrolled = if (was.top == 0) .{} else .{ .line = was.top, .y = 0 };
}

/// Notes how `t`'s file is shown and where, for the next time.
pub fn remember(a: *App, t: *const Tab) void {
    if (t.asleep or t.full.len == 0 or a.tree == null) return;
    const top = if (t == a.tab) a.view.top_line else t.scrolled.line;
    a.memory.remember(keyOf(a, t.full), .{ .font = t.family, .cursor = t.ed.cursor, .top = top }) catch {};
    a.session_stale = true;
}

fn relabel(a: *App, t: *Tab) void {
    const tree = if (a.tree) |*tree| tree else return;
    if (t.full.len == 0) return;
    var buf: [4100]u8 = undefined;
    t.setLabel(tree.inside(t.full) orelse a.shortPath(t.full, &buf)) catch {};
}

/// Brings tab `id` in front. False when its file can't be read any more: then it is gone, and why is
/// said.
pub fn bring(a: *App, id: u32) bool {
    return a.finishPaste() and front(a, id);
}

/// `bring`, also when a dialog came up: the tab in front goes, or the caller asked already.
fn front(a: *App, id: u32) bool {
    _ = a.finishPaste();
    const t = tabOf(a, id) orelse return false;
    if (t.asleep and !wake(a, t)) return false;
    if (t != a.tab) {
        const old = a.tab;
        a.view.sync(&old.doc);
        reading.pause(a);
        old.scrolled = a.view.scrolled();
        remember(a, old);
        // A command half typed or a selection doesn't wait there: coming back begins afresh.
        for (0..3) |_| {
            if (old.ed.idle()) break;
            _ = old.ed.input(.named(.escape)) catch break;
        }
        // That may have changed its text.
        a.note(old);
        a.drag = null;
        a.tab = t;
        a.view.show(&t.doc, t.family, t.kind == .markdown, t.scrolled);
        a.session_stale = true;
        look(a, t);
    }
    if (a.tree) |*tree| if (tree.inside(t.full)) |sub| if (std.fs.path.dirname(sub)) |folder| {
        const version = tree.version;
        _ = tree.open(folder) catch {};
        if (tree.version != version) a.watch_stale = true;
    };
    a.shell.show_tab = true;
    a.shell.show_file = true;
    if (a.side_over) {
        a.side_over = false;
        a.relay();
    }
    a.after(false);
    return true;
}

/// Reads the file of a tab that slept. If that fails the tab goes.
fn wake(a: *App, t: *Tab) bool {
    const found = find(a.io, a.gpa, a.dir, t.path);
    if (found == .file) {
        defer a.gpa.free(found.file.bytes);
        if (t.wake(found.file.bytes, found.file.identity)) {
            applyLook(a, t);
            tellRescued(a, t);
            return true;
        } else |_| {}
        a.say(.err, "{s} can't be opened: there isn't enough memory", .{t.name});
    } else sayProblem(a, t.name, found);
    removeTab(a, t);
    return false;
}

/// The tab `by` further, around the ends.
pub fn step(a: *App, by: isize) void {
    const n: isize = @intCast(a.tabs.items.len);
    if (n < 2) return;
    const i: isize = @intCast(indexOf(a, a.tab));
    _ = bring(a, a.tabs.items[@intCast(@mod(i + by, n))].id);
}

/// Takes `t` away, whatever is in it. The one beside it comes in front; there is always one.
fn removeTab(a: *App, t: *Tab) void {
    if (t == a.tab) {
        remember(a, t);
        while (t == a.tab and a.tabs.items.len > 1) {
            const i = indexOf(a, t);
            // One that can't be read goes by this too.
            _ = front(a, a.tabs.items[if (i + 1 < a.tabs.items.len) i + 1 else i - 1].id);
        }
        if (t == a.tab) {
            const blank = addTab(a, "", "", null) catch return;
            _ = front(a, blank.id);
        }
    }
    if (a.recovery) |*rec| rec.forget(&t.copy);
    _ = a.tabs.orderedRemove(indexOf(a, t));
    t.deinit();
    a.gpa.destroy(t);
    a.watch_stale = true;
    a.session_stale = true;
    a.shell.show_tab = true;
    a.changed = true;
}

// ── Opening ──

/// Opens the file at `path` in a tab, or brings the one it has in front. False when it can't be.
pub fn openFile(a: *App, path: []const u8) bool {
    return openAs(a, path, false);
}

/// The same, and one that doesn't exist opens empty.
pub fn openOrNew(a: *App, path: []const u8) bool {
    return openAs(a, path, true);
}

/// `may_be_new`: a file that doesn't exist opens empty, and saving makes it.
fn openAs(a: *App, path: []const u8, may_be_new: bool) bool {
    if (!a.finishPaste()) return false;
    var buf: [4096]u8 = undefined;
    const full = std.fs.path.resolvePosix(a.gpa, &.{ base(a, &buf), path }) catch return noMemory(a);
    defer a.gpa.free(full);
    if (byPath(a, full)) |t| return bring(a, t.id);
    const found = find(a.io, a.gpa, a.dir, full);
    defer if (found == .file) a.gpa.free(found.file.bytes);
    switch (found) {
        .file => |o| if (byIdentity(a, &o.identity)) |t| return bring(a, t.id),
        .new => if (!may_be_new) {
            sayProblem(a, std.fs.path.basename(full), found);
            refreshAround(a, full);
            return false;
        },
        else => {
            sayProblem(a, std.fs.path.basename(full), found);
            return false;
        },
    }
    const old = a.tab;
    const t = addTab(a, full, if (found == .file) found.file.bytes else "", if (found == .file) found.file.identity else null) catch return noMemory(a);
    if (!front(a, t.id)) return false;
    if (old.blank()) removeTab(a, old);
    if (found == .new) a.say(.info, "\"{s}\" [New]", .{t.name}) else noteOpened(a, full);
    tellRescued(a, t);
    return true;
}

/// What the finder looks through: the folder, and the open texts as they are here.
pub fn searchSpace(a: *App) error{OutOfMemory}!*Search.Space {
    const space: *Search.Space = try .create(a.gpa);
    errdefer space.destroy();
    const mem = space.arena.allocator();
    if (a.tree) |*tree| space.root = try mem.dupe(u8, tree.root);
    var open: std.ArrayList(Search.Space.Open) = .empty;
    for (a.tabs.items) |t| {
        const own = !t.asleep and (t.doc.dirty() or (t.full.len == 0 and t.doc.len() > 0));
        if (!own and (t.full.len == 0 or (a.tree != null and a.tree.?.inside(t.full) != null))) continue;
        try open.append(mem, .{
            .tab = t.id,
            .full = try mem.dupe(u8, t.full),
            .shown = try mem.dupe(u8, t.label),
            .kind = t.kind,
            .text = if (own) text: {
                const parts = t.doc.bytes(.{ .start = 0, .end = t.doc.len() });
                break :text try std.mem.concat(mem, u8, &parts);
            } else null,
        });
    }
    space.open = open.items;
    return space;
}

/// Goes to what the finder found, wherever it is by now. `words` were asked for; empty when it was
/// found for others.
pub fn openHit(a: *App, hit: *const Search.Hit, words: []const u8) void {
    if (hit.tab != 0 and tabOf(a, hit.tab) != null) {
        if (!bring(a, hit.tab)) return;
    } else if (hit.full.len == 0 or !openFile(a, hit.full)) return;
    const place = if (hit.place) |*p| p else return;
    const t = a.tab;
    // It is marked where it is written.
    reading.leave(a);
    // Leaving a line that has only its own indent takes that away: first, so that what is found stays put.
    t.ed.place(t.ed.cursor);
    const found = Finder.locate(&t.doc, place, words) orelse {
        a.say(.info, "That line isn't in {s} any more", .{t.name});
        return a.after(false);
    };
    t.ed.place(found.start);
    a.after(true);
    a.markFound(found);
}

fn noMemory(a: *App) bool {
    a.say(.err, "E342: Out of memory", .{});
    return false;
}

/// `words` as someone typed them, from "/": seen from the open folder.
fn resolveName(a: *App, words: []const u8) ![]u8 {
    if (words.len == 0) return error.NoName;
    if (words[words.len - 1] == '/' or std.mem.endsWith(u8, words, "/..") or std.mem.eql(u8, words, "..")) return error.NameIsFolder;
    var buf: [4096]u8 = undefined;
    const from = if (a.tree) |*tree| tree.root else base(a, &buf);
    if (std.mem.findScalar(u8, words, 0) != null) return error.BadPathName;
    return Browser.resolve(a.gpa, a.home, from, words);
}

/// `resolveName`, with `ending` when it has none.
fn resolveWith(a: *App, words: []const u8, ending: []const u8) ![]u8 {
    if (std.fs.path.extension(words).len > 0 or ending.len == 0) return resolveName(a, words);
    const longer = try std.mem.concat(a.gpa, u8, &.{ words, ending });
    defer a.gpa.free(longer);
    if (words.len == 0 or words[words.len - 1] == '/') return resolveName(a, words);
    return resolveName(a, longer);
}

/// A note's name always ends so that folio shows it: with `ending` when it says nothing itself.
fn resolveNote(a: *App, words: []const u8, ending: entries.Ending) ![]u8 {
    if (words.len == 0 or words[words.len - 1] == '/' or entries.kindOf(words) != null) return resolveName(a, words);
    const longer = try std.mem.concat(a.gpa, u8, &.{ words, ending.name() });
    defer a.gpa.free(longer);
    return resolveName(a, longer);
}

/// Which file Enter makes of the name being typed, or null while it is none.
pub fn savesAs(a: *App, x: *const App.Ask, buf: []u8) ?[]const u8 {
    const full = resolveNote(a, x.words(), x.chosen) catch return null;
    defer a.gpa.free(full);
    var short: [4100]u8 = undefined;
    return std.fmt.bufPrint(buf, "Saves as {s}", .{a.shortPath(full, &short)}) catch null;
}

/// A note got a new name: the next one ends like it, unless the settings say otherwise.
fn endedAs(a: *App, ending: entries.Ending) void {
    if (a.state.settings.last_ending == ending) return;
    a.state.set(.last_ending, ending);
    endingChanged(a);
}

/// Texts without a name are shown as what they will be saved as.
pub fn endingChanged(a: *App) void {
    for (a.tabs.items) |t| if (t.path.len == 0) {
        t.kind = a.state.settings.ending().as();
    };
}

/// `:e NAME`.
pub fn edit(a: *App, words: []const u8) void {
    const full = resolveName(a, words) catch |err| return a.say(.err, "{s}", .{nameTrouble(err)});
    defer a.gpa.free(full);
    _ = openAs(a, full, true);
}

/// `:e`: the text as it is on the disk. With changes here only when forced.
pub fn reload(a: *App, force: bool) void {
    const t = a.tab;
    if (t.path.len == 0) return a.say(.err, "E32: No file name", .{});
    if (t.doc.dirty() and !force) return a.say(.err, "E37: No write since last change (add ! to override)", .{});
    if (loadTheirs(a, t)) a.say(.info, "\"{s}\" {d}L, {d}B", .{ t.name, t.doc.lineCount(), t.doc.len() });
}

/// Puts what is on the disk in place of the text, as one step to undo.
fn loadTheirs(a: *App, t: *Tab) bool {
    const found = find(a.io, a.gpa, a.dir, t.path);
    if (found != .file) {
        sayProblem(a, t.name, found);
        return false;
    }
    defer a.gpa.free(found.file.bytes);
    return takeTheirs(a, t, &found.file);
}

fn takeTheirs(a: *App, t: *Tab, o: *const disk.Opened) bool {
    t.ed.takeFile(o.bytes) catch return noMemory(a);
    t.identity = o.identity;
    t.told_changed = false;
    t.doc.markSaved(t.doc.state);
    a.note(t);
    if (t == a.tab) a.after(false);
    a.changed = true;
    return true;
}

// ── New files and names ──

/// What to say about a name that won't do.
pub fn nameTrouble(err: anyerror) []const u8 {
    return switch (err) {
        error.NoName => "Type a name",
        error.NameIsFolder => "That is a folder's name",
        error.AlreadyExists => "There is a file of that name already",
        error.OpenElsewhere => "That file is open in another tab",
        error.NotOnDisk => "The file isn't on the disk any more",
        error.Failed => switch (sys.last) {
            .ACCES, .PERM => "That folder can't be written to",
            .ROFS => "That disk is read-only",
            .NOTDIR => "A part of the path is a file, not a folder",
            .NAMETOOLONG => "The name is too long",
            .NOSPC, .DQUOT => "The disk is full",
            .XDEV => "It can't move to another disk",
            .INVAL => "That name isn't possible on this disk",
            else => "It couldn't be done",
        },
        else => disk.describe(err),
    };
}

/// A name was given in a dialog. On an error the dialog stays.
pub fn named(a: *App, what: App.Ask.What, words: []const u8) !void {
    switch (what) {
        .save_as => try nameIt(a, words, a.over.ask.chosen, .{}),
        .@"export" => try exportCopy(a, words, .{}),
        .rename => if (a.over.ask.file.len > 0) try renameFile(a, a.over.ask.file, words) else try rename(a, words),
    }
    if (a.over == .ask) a.closeOver();
    if (what == .save_as) closeOn(a);
}

/// Without a name: a text that has no file yet, to write in at once. With one (`:new NAME`): makes the
/// file, with the folders it is in, and opens it.
pub fn newNote(a: *App, words: []const u8) !void {
    if (words.len == 0) {
        if (!a.finishPaste()) return;
        if (!a.tab.blank()) {
            const t = try addTab(a, "", "", null);
            _ = bring(a, t.id);
        }
        return startWriting(a);
    }
    if (!a.finishPaste()) return;
    const full = try resolveNote(a, words, a.state.settings.ending());
    defer a.gpa.free(full);
    if (byPath(a, full)) |t| {
        _ = bring(a, t.id);
        return;
    }
    try makeParent(full);
    const path = try sys.Path.from(full);
    sys.close(try sys.open(path.z(), .{ .ACCMODE = .WRONLY, .CREAT = true, .EXCL = true }, 0o666));
    endedAs(a, .of(entries.kindOf(full).?));
    refreshAround(a, full);
    if (openAs(a, full, true)) startWriting(a);
}

/// The text in front, which has no name, becomes a file in the open folder, called after its first line.
/// Never one that is there already. On an error it is as it was.
fn nameByItself(a: *App) !void {
    const ending = a.state.settings.ending();
    var first: [name_most + 4]u8 = undefined;
    const name = nameFrom(&a.tab.doc, ending, &first);
    var buf: [name_most + 16]u8 = undefined;
    for (1..1000) |n| {
        const words = if (n == 1) std.fmt.bufPrint(&buf, "{s}{s}", .{ name, ending.name() }) catch unreachable else std.fmt.bufPrint(&buf, "{s} {d}{s}", .{ name, n, ending.name() }) catch unreachable;
        nameIt(a, words, ending, .{}) catch |err| switch (err) {
            // A folder can be called so too.
            error.AlreadyExists, error.OpenElsewhere, error.IsDir => continue,
            else => return err,
        };
        return;
    }
    return error.AlreadyExists;
}

const name_most = 60;
/// With an ending, and a number.
pub const name_room = name_most + 16;

/// The first line with something in it, without the signs of a heading, a list or a task, and without what a
/// file's name can't have.
fn nameFrom(doc: *core.Document, ending: entries.Ending, buf: *[name_most + 4]u8) []const u8 {
    for (0..doc.lineCount()) |i| {
        const range = doc.lineRange(i);
        var n: usize = 0;
        var it = doc.slice(.{ .start = range.start, .end = doc.floorBoundary(@min(range.end, range.start + 400)) });
        for ([_][]const u8{ " \t", "#>-*+", " \t" }) |signs| it = std.mem.trimStart(u8, it, signs);
        for ([_][]const u8{ "[ ]", "[x]" }) |task| if (std.mem.startsWith(u8, it, task)) {
            it = it[task.len..];
        };
        // A dot in front would hide it.
        it = std.mem.trimStart(u8, it, " \t.");
        for (it) |c| {
            if (n == buf.len) break;
            const good = switch (c) {
                0...0x1f, 0x7f => ' ',
                '/' => '-',
                else => c,
            };
            if (good == ' ' and (n == 0 or buf[n - 1] == ' ')) continue;
            buf[n] = good;
            n += 1;
        }
        const name = std.mem.trimEnd(u8, zui.text.graphemePrefix(buf[0..n], name_most), " .");
        // "list.md" as a first line: the ending comes by itself.
        const end = ending.name();
        const stem = if (std.ascii.endsWithIgnoreCase(name, end)) std.mem.trimEnd(u8, name[0 .. name.len - end.len], " .") else name;
        if (stem.len > 0) return stem;
    }
    return "Note";
}

/// Nothing in it but blanks.
fn nothingIn(doc: *const core.Document) bool {
    for (doc.bytes(.{ .start = 0, .end = doc.len() })) |part| if (std.mem.trim(u8, part, " \t\r\n").len > 0) return false;
    return true;
}

fn startWriting(a: *App) void {
    // The key that asked for it, held a little long, isn't for the text.
    a.taken = a.serial;
    if (a.shared.vim_keys and a.tab.ed.mode == .normal) _ = a.tab.ed.input(.{ .text = "i" }) catch {};
    a.after(true);
}

fn makeParent(full: []const u8) !void {
    if (std.fs.path.dirname(full)) |folder| try sys.makePath(folder, 0o777);
}

/// The text in front gets a file. One that is there is only replaced when forced.
fn nameIt(a: *App, words: []const u8, ending: entries.Ending, options: disk.SaveOptions) !void {
    const t = a.tab;
    const full = try resolveNote(a, words, ending);
    defer a.gpa.free(full);
    if (byPath(a, full)) |other| if (other != t) return error.OpenElsewhere;
    try makeParent(full);
    const state = t.doc.state;
    var own: disk.Report = .{};
    const report = options.report orelse &own;
    if (a.recovery) |*rec| rec.saving(&t.copy, &t.doc, full);
    const id = a.save_fn(a.io, a.gpa, a.dir, full, &t.doc, null, .{ .force = options.force, .report = report }) catch |err| return switch (err) {
        error.ChangedOnDisk => error.AlreadyExists,
        else => err,
    };
    var buf: [4096]u8 = undefined;
    // Written: from here on it must count as such even if there is no memory for its name.
    t.setPath(base(a, &buf), full) catch return error.OutOfMemory;
    saved(a, t, id, state, true, report);
    endedAs(a, .of(t.kind));
    relabel(a, t);
    remember(a, t);
    refreshAround(a, full);
    a.shell.show_file = true;
}

/// Writes the text in front to another file. The tab stays with its own.
pub fn exportCopy(a: *App, words: []const u8, options: disk.SaveOptions) !void {
    const t = a.tab;
    const full = try resolveWith(a, words, if (t.path.len == 0) a.state.settings.ending().name() else std.fs.path.extension(t.name));
    defer a.gpa.free(full);
    if (byPath(a, full)) |other| {
        if (other == t) return error.AlreadyExists;
        if (other.doc.dirty()) return error.OpenElsewhere;
    }
    try makeParent(full);
    const id = a.save_fn(a.io, a.gpa, a.dir, full, &t.doc, null, options) catch |err| return switch (err) {
        error.ChangedOnDisk => error.AlreadyExists,
        else => err,
    };
    refreshAround(a, full);
    if (byPath(a, full)) |other| look(a, other);
    var buf: [4100]u8 = undefined;
    a.say(.info, "Copied to {s}, {d}B", .{ a.shortPath(full, &buf), id.size });
}

/// Gives the file in front another name or place. Nothing is ever replaced by it.
pub fn rename(a: *App, words: []const u8) !void {
    const t = a.tab;
    if (t.path.len == 0) return nameIt(a, words, a.state.settings.ending(), .{});
    return renameFile(a, t.full, words);
}

/// The same for any file, open or not. `file` is its whole path.
pub fn renameFile(a: *App, file: []const u8, words: []const u8) !void {
    const old = try a.gpa.dupe(u8, file);
    defer a.gpa.free(old);
    const tab = byPath(a, old);
    const to = try resolveWith(a, words, std.fs.path.extension(old));
    defer a.gpa.free(to);
    if (std.mem.eql(u8, to, old)) return;
    if (byPath(a, to) != null) return error.OpenElsewhere;
    const to_z = try sys.Path.from(to);
    try makeParent(to);
    if (tab == null or tab.?.identity != null) {
        const from_z = try sys.Path.from(old);
        moveOver(from_z.z(), to_z.z()) catch |err| return if (err == error.NotFound) error.NotOnDisk else err;
    } else if (sys.stat(to_z.z(), false)) |_| return error.AlreadyExists else |err| if (err != error.NotFound) return err;
    if (tab) |t| {
        var buf: [4096]u8 = undefined;
        try t.setPath(base(a, &buf), to);
        relabel(a, t);
    }
    a.memory.renamed(keyOf(a, old), keyOf(a, to)) catch {};
    if (tab) |t| {
        remember(a, t);
        Recovery.renamed(&t.copy, sys.monoNs());
    }
    refreshAround(a, old);
    refreshAround(a, to);
    a.watch_stale = true;
    if (tab == a.tab) a.shell.show_file = true;
    a.shell.show_tab = true;
    var short: [4100]u8 = undefined;
    a.say(.info, "Renamed to {s}", .{if (a.tree) |*tree| tree.inside(to) orelse a.shortPath(to, &short) else a.shortPath(to, &short)});
}

// ── The Trash ──
//
// It is the one Files shows, and every other program: `shared.trash`. Nothing is ever deleted for good here.

/// What went to the Trash last, for as long as the status bar offers to undo it.
pub const Gone = struct {
    ref: bin.Ref,
    /// Where it was.
    path: []u8,
    /// It had a tab, and that was in front.
    open: bool,
    front: bool,
    /// From when on it isn't offered any more; null: it wasn't seen yet.
    until: ?u64 = null,
    /// The text in front since. Once something is written there, Ctrl Z is for that.
    tab: u32,
    version: u64,

    pub fn deinit(g: *Gone, gpa: std.mem.Allocator) void {
        g.ref.free(gpa);
        gpa.free(g.path);
        g.* = undefined;
    }
};

/// Where the Trash of the home folder is, or null without a home folder.
fn trashOf(a: *App) !?bin.Trash {
    const dir = (try sys.appFolder(a.env, "XDG_DATA_HOME", ".local/share", "Trash")) orelse return null;
    return .{ .gpa = a.gpa, .home = try a.gpa.dupeSentinel(u8, dir.slice(), 0) };
}

/// Asks before the file at the whole path `file` goes to the Trash; null: the text in front, which may have no file yet.
pub fn askTrash(a: *App, file: ?[]const u8) void {
    if (!a.finishPaste()) return;
    const full = file orelse a.tab.full;
    if (full.len == 0 and nothingIn(&a.tab.doc)) return a.say(.info, "This note is empty", .{});
    const mine = a.gpa.dupe(u8, full) catch {
        _ = noMemory(a);
        return;
    };
    a.gpa.free(a.trashing);
    a.trashing = mine;
    a.askQuestion(.trash);
}

/// What the question calls it: a note without a file by the name it gets, which is its first line.
pub fn trashName(a: *const App, buf: *[name_room]u8) []const u8 {
    if (a.trashing.len > 0) return std.fs.path.basename(a.trashing);
    const ending = a.state.settings.ending();
    var first: [name_most + 4]u8 = undefined;
    return std.fmt.bufPrint(buf, "{s}{s}", .{ nameFrom(&a.tab.doc, ending, &first), ending.name() }) catch unreachable;
}

/// Whether what goes to the Trash has changes that aren't saved.
pub fn trashUnsaved(a: *const App) bool {
    return a.trashing.len > 0 and if (byPath(a, a.trashing)) |t| t.doc.dirty() else false;
}

/// The answer was yes. The file goes as the person saw it last, and its tab is closed. When anything fails, both stay.
fn trash(a: *App) void {
    // What isn't in a file would be gone for good: a note that has none gets one first.
    if (a.trashing.len == 0) {
        nameByItself(a) catch |err| return a.say(.err, "The note couldn't be saved, so it stays here: {s}", .{nameTrouble(err)});
        a.trashing = a.gpa.dupe(u8, a.tab.full) catch {
            _ = noMemory(a);
            return;
        };
    }
    const full = a.trashing;
    a.trashing = &.{};
    defer a.gpa.free(full);
    if (byPath(a, full)) |t| if (t.doc.dirty()) {
        if (!bring(a, t.id)) return;
        // Coming in front it was looked at, and may have been loaded again.
        if (t.doc.dirty() and write(a, t, false) != .yes) return;
    };
    const tab = byPath(a, full);
    const in_front = tab == a.tab;
    const name = std.fs.path.basename(full);
    const ref = toTrash(a, full) catch |err| {
        // Something wasn't found, but the file is there: then it is the Trash.
        const there = if (sys.Path.from(full)) |p| sys.stat(p.z(), false) else |e| e;
        const its_own = err == error.NotFound and there != error.NotFound;
        return a.say(.err, "Couldn't move {s} to the Trash: {s}", .{ name, if (its_own) "its folder can't be used" else fs.say(err) });
    };
    if (tab) |t| removeTab(a, t);
    refreshAround(a, full);
    a.tab.ed.message.kind = .none;
    a.tab.ed.message.len = 0;
    forgetGone(a);
    a.gone = .{
        .ref = ref,
        .path = a.gpa.dupe(u8, full) catch {
            ref.free(a.gpa);
            return a.say(.info, "{s} is in the Trash", .{name});
        },
        .open = tab != null,
        .front = in_front,
        .tab = a.tab.id,
        .version = a.tab.doc.version,
    };
    a.changed = true;
}

fn toTrash(a: *App, full: []const u8) !bin.Ref {
    const t = (try trashOf(a)) orelse return error.Denied;
    defer a.gpa.free(t.home);
    return t.put(full);
}

/// Nothing is offered any more.
pub fn forgetGone(a: *App) void {
    if (a.gone) |*g| g.deinit(a.gpa);
    a.gone = null;
    a.changed = true;
}

/// Undoes the last move to the Trash: the file is where it was, and in its tab. If the name is taken by now it gets one
/// beside it.
pub fn untrash(a: *App) void {
    var g = a.gone orelse return;
    a.gone = null;
    defer g.deinit(a.gpa);
    a.changed = true;
    if (!a.finishPaste()) return;
    const back = fromTrash(a, &g) catch |err| return a.say(.err, "Couldn't take {s} out of the Trash: {s}", .{ std.fs.path.basename(g.path), fs.say(err) });
    defer a.gpa.free(back);
    refreshAround(a, back);
    const before = a.tab;
    // A text nothing was written in goes when the file opens.
    const stays = !before.blank();
    if (g.open and openFile(a, back) and !g.front and stays) _ = bring(a, before.id);
    a.say(.info, "{s} is back", .{std.fs.path.basename(back)});
}

fn fromTrash(a: *App, g: *const Gone) ![:0]u8 {
    const t = (try trashOf(a)) orelse return error.Denied;
    defer a.gpa.free(t.home);
    var progress: fs.Progress = .{};
    var trouble: fs.Trouble = .{};
    // It is on the same disk: nothing is copied, and no buffer needed.
    var work: fs.Work = .{ .progress = &progress, .trouble = &trouble, .buffer = &.{} };
    return t.restore(&work, g.ref, g.path);
}

/// Until when undoing is offered. The time stands still while the pointer is on it.
pub fn goneDue(a: *App, now: u64) ?u64 {
    const g = if (a.gone) |*g| g else return null;
    const until = if (a.hover == .undo) now + undo_ns else g.until orelse now + undo_ns;
    g.until = until;
    if (now < until) return until;
    forgetGone(a);
    return null;
}

/// As long as in Files.
const undo_ns: u64 = 6 * std.time.ns_per_s;

/// A right click on row `index` of the files.
pub fn menuRow(a: *App, version: u32, index: usize, x: f32, y: f32) void {
    const tree = if (a.tree) |*tree| tree else return;
    if (tree.version != version or index >= tree.rows.items.len or tree.rows.items[index].item().kind == null) return;
    var buf: [4096]u8 = undefined;
    const p = tree.full(tree.pathOf(index, &buf)) catch return;
    const file = a.gpa.dupe(u8, p.slice()) catch {
        _ = noMemory(a);
        return;
    };
    a.openOver(.{ .row = .{ .file = file, .at = .{ x, y } } });
}

/// `rename(2)` that never replaces a file.
fn moveOver(from: [*:0]const u8, to: [*:0]const u8) sys.Error!void {
    _ = sys.check(linux.renameat2(linux.AT.FDCWD, from, linux.AT.FDCWD, to, .{ .NOREPLACE = true })) catch |err| {
        if (err != error.Failed or (sys.last != .INVAL and sys.last != .NOSYS)) return err;
        // A disk that can't do it in one step: look first.
        if (sys.stat(to, false)) |_| return error.AlreadyExists else |e| if (e != error.NotFound) return e;
        return sys.rename(from, to);
    };
}

// ── Saving ──

/// `:w` in its forms.
pub fn saveCommand(a: *App, force: bool, then_quit: bool, to: ?[]const u8) void {
    if (to) |words| {
        const full = resolveName(a, words) catch |err| return a.say(.err, "{s}", .{nameTrouble(err)});
        defer a.gpa.free(full);
        if (a.tab.path.len == 0 or !std.mem.eql(u8, full, a.tab.full)) {
            writeTo(a, words, force) catch return;
            if (then_quit) startClosing(a, .{ .tab = a.tab.id }, false);
            return;
        }
    }
    if (then_quit) setClosing(a, .{ .tab = a.tab.id });
    afterSave(a, save(a, force));
}

/// The text in front to file `words`: its own from now on if it has none, else a copy. An error is said.
fn writeTo(a: *App, words: []const u8, force: bool) !void {
    var report: disk.Report = .{};
    const options: disk.SaveOptions = .{ .force = force, .report = &report };
    (if (a.tab.path.len == 0) nameIt(a, words, a.state.settings.ending(), options) else exportCopy(a, words, options)) catch |err| {
        // A write in place that failed and couldn't put the old text back: say where it is.
        if (report.backup()) |b|
            a.say(.err, "E667: Write failed, and the old text couldn't be put back. It is in {s}, beside the file", .{b})
        else if (err == error.AlreadyExists)
            a.say(.err, "E13: File exists (add ! to override)", .{})
        else
            a.say(.err, "{s}", .{nameTrouble(err)});
        return err;
    };
}

/// `:export NAME`.
pub fn exportTo(a: *App, words: []const u8, force: bool) void {
    writeTo(a, words, force) catch {};
}

/// How a save went. `asks`: a question or a name decides about it.
pub const Wrote = enum { yes, no, asks };

/// Writes the text in front, or asks for what that needs.
pub fn save(a: *App, force: bool) Wrote {
    if (a.tab.path.len == 0) {
        a.ask(.save_as, "");
        return .asks;
    }
    return write(a, a.tab, force);
}

/// Goes on closing after a save that worked. One that waits for an answer waits with it.
fn afterSave(a: *App, wrote: Wrote) void {
    switch (wrote) {
        .yes => closeOn(a),
        .asks => {},
        .no => giveUpClosing(a),
    }
}

/// Writes the document. On success it is clean and the status bar says what was written, as
/// Vim does; on failure the buffer is kept as it was and the status bar says why.
fn write(a: *App, t: *Tab, force: bool) Wrote {
    const state = t.doc.state;
    const new = t.identity == null;
    var report: disk.Report = .{};
    if (a.recovery) |*rec| rec.saving(&t.copy, &t.doc, t.full);
    const id = a.save_fn(a.io, a.gpa, a.dir, t.path, &t.doc, t.identity, .{ .force = force, .report = &report }) catch |err| {
        if (err == error.ChangedOnDisk) {
            // Deleted: there is nothing of anyone's to lose.
            if (!new and gone(a, t)) {
                lost(a, t);
                return write(a, t, force);
            }
            // The other program wrote the very same text: there is nothing to choose.
            const now = disk.identify(a.io, a.gpa, a.dir, t.path) catch null;
            if (now) |id| if (id.hash == hashOf(t)) {
                saved(a, t, id, state, false, &report);
                return .yes;
            };
            a.say(.err, "\"{s}\" was not written", .{t.name});
            a.askQuestion(.changed);
            return .asks;
        }
        sayError(a, t, err, force);
        // A write in place that failed and couldn't put the old text back: say where it is.
        if (report.backup()) |b| t.ed.say(.err, "\"{s}\" E667: Write failed, and the old text couldn't be put back. It is in {s}, beside the file", .{ t.name, b });
        // Who has no `:w!` is asked instead.
        if (!force and !a.shared.vim_keys) switch (err) {
            error.HardLinked, error.ReadOnlyFile, error.FolderNotWritable, error.NotSupported, error.NoSpaceLeft, error.DiskQuota => {
                a.askQuestion(.{ .stuck = err });
                return .asks;
            },
            else => {},
        };
        return .no;
    };
    saved(a, t, id, state, new, &report);
    if (new) {
        refreshAround(a, t.full);
        noteOpened(a, t.full);
    }
    return .yes;
}

fn saved(a: *App, t: *Tab, id: disk.Identity, state: u64, new: bool, report: *const disk.Report) void {
    t.identity = id;
    t.told_changed = false;
    t.doc.markSaved(state);
    a.note(t);
    t.ed.wrote(t.name, new, id.size);
    if (report.bare) t.ed.say(.err, "\"{s}\" written, but not all of its tags and access rules could be kept", .{t.name});
    if (report.unsynced) t.ed.say(.err, "\"{s}\" written, but the disk didn't confirm it: it may not survive a power cut", .{t.name});
    a.changed = true;
}

fn sayError(a: *App, t: *Tab, err: anyerror, forced: bool) void {
    const n = t.name;
    const ed = &t.ed;
    switch (err) {
        error.HardLinked => ed.say(.err, "\"{s}\" has other hard links: a safe save would split them. Use :w! to write in place", .{n}),
        error.ReadOnlyFile => ed.say(.err, "\"{s}\" E505: is read-only (add ! to override)", .{n}),
        error.FolderNotWritable => ed.say(.err, "\"{s}\": its folder is read-only, so it can't be replaced safely. Use :w! to write in place", .{n}),
        error.AccessDenied, error.PermissionDenied, error.ReadOnlyFileSystem => ed.say(.err, "\"{s}\" E212: Can't open file for writing", .{n}),
        error.FileNotFound => ed.say(.err, "\"{s}\" E212: its folder isn't there any more. Use :w NAME to save it elsewhere", .{n}),
        // `:w!` writes in place, which needs room only for what the text grew by.
        error.NoSpaceLeft, error.DiskQuota => if (forced)
            ed.say(.err, "\"{s}\" E514: Write error (file system full?)", .{n})
        else
            ed.say(.err, "\"{s}\" E514: Write error (file system full?). Use :w! to write in place", .{n}),
        error.IsDir => ed.say(.err, "\"{s}\" E502: is a directory", .{n}),
        error.NotSupported => ed.say(.err, "\"{s}\" can't be saved safely here (no replace by rename). Use :w! to write in place", .{n}),
        error.OutOfMemory => ed.say(.err, "E342: Out of memory! The file was not written", .{}),
        else => ed.say(.err, "\"{s}\" E667: Write failed ({s})", .{ n, @errorName(err) }),
    }
    a.changed = true;
}

/// Writes every text that isn't saved. False when one couldn't be: it is in front then.
pub fn saveAll(a: *App) bool {
    const back = a.tab.id;
    var n: usize = 0;
    var i: usize = 0;
    while (i < a.tabs.items.len) : (i += 1) {
        const t = a.tabs.items[i];
        if (!t.doc.dirty()) continue;
        if (!bring(a, t.id)) continue;
        // Coming in front it was looked at, and may have been loaded again.
        if (!t.doc.dirty()) continue;
        if (t.path.len == 0) {
            a.say(.err, "E141: No file name for this text", .{});
            return false;
        }
        if (write(a, t, false) != .yes) return false;
        n += 1;
    }
    _ = bring(a, back);
    a.say(.info, "{d} {s} written", .{ n, if (n == 1) "file" else "files" });
    return true;
}

// ── Closing ──

/// The compositor's close button: closes the window. What isn't saved is kept for the next time.
pub fn closeAsked(a: *App) void {
    // What an earlier folio left stays until someone has the time.
    while (a.over == .question and a.over.question.about == .restore) a.answer(.cancel);
    if (a.over == .question) return;
    startClosing(a, .window, false);
}

/// The × of tab `id`.
pub fn closeTab(a: *App, id: u32) void {
    startClosing(a, .{ .tab = id }, false);
}

/// `:q!`, or `:q` with nothing to lose.
pub fn closeForced(a: *App) void {
    startClosing(a, .{ .tab = a.tab.id }, true);
}

pub fn quitAll(a: *App, force: bool) void {
    if (!force) for (a.tabs.items) |t| if (t.doc.dirty()) {
        _ = bring(a, t.id);
        return a.say(.err, "E162: No write since last change for {s}", .{t.name});
    };
    startClosing(a, .window, force);
}

/// Opens another folder in this window, once the texts here are dealt with.
pub fn changeFolder(a: *App, path: []const u8) void {
    if (a.tree) |*tree| if (a.session and std.mem.eql(u8, tree.root, path)) return;
    const mine = a.gpa.dupe(u8, path) catch {
        _ = noMemory(a);
        return;
    };
    startClosing(a, .{ .folder = mine }, false);
}

fn setClosing(a: *App, c: Closing) void {
    giveUpClosing(a);
    a.closing = c;
}

fn startClosing(a: *App, c: Closing, force: bool) void {
    _ = a.finishPaste();
    // What was typed since the paste may have closed the window, or this tab.
    if (a.quit) {
        var mine = c;
        return mine.deinit(a.gpa);
    }
    // A picker shows what it would do: back to what is.
    if (a.over != .none) a.dismiss();
    // With the last tab goes the window.
    setClosing(a, if (c == .tab and !force and a.tabs.items.len == 1 and tabOf(a, c.tab) != null) .window else c);
    if (force) for (a.tabs.items) |t| {
        if (c != .tab or t.id == c.tab) t.unwanted = true;
    };
    closeOn(a);
}

/// Nothing closes: the answers given so far don't count.
pub fn giveUpClosing(a: *App) void {
    if (a.closing) |*c| c.deinit(a.gpa);
    a.closing = null;
    for (a.tabs.items) |t| t.unwanted = false;
}

fn toAsk(a: *App, c: *const Closing) ?*Tab {
    if (c.* == .tab) {
        const t = tabOf(a, c.tab) orelse return null;
        return if (t.doc.dirty() and !t.unwanted) t else null;
    }
    // The one in front first: that is what the person sees.
    if (matters(a.tab, c)) return a.tab;
    for (a.tabs.items) |t| if (matters(t, c)) return t;
    return null;
}

fn matters(t: *const Tab, c: *const Closing) bool {
    // One without a name goes along to the other folder.
    return t.doc.dirty() and !t.unwanted and !(c.* == .folder and t.path.len == 0);
}

/// Closes without a question where nothing gets lost by it. False when there is something to ask.
fn closeQuietly(a: *App) bool {
    for (a.tabs.items) |t| if (t.path.len == 0 and t.doc.dirty() and nothingIn(&t.doc)) {
        if (a.closing.? != .tab or a.closing.?.tab == t.id) t.unwanted = true;
    };
    switch (a.closing.?) {
        .window => {
            for (a.tabs.items) |t| {
                // A question was answered already, or another program changed the file: only a person can say what counts.
                if (t.doc.dirty() and (t.told_changed or (t.unwanted and t.path.len > 0))) return false;
            }
            if (keepAll(a) != null) return false;
            // First: it goes by what isn't wanted.
            leave(a);
            giveUpClosing(a);
            return true;
        },
        .tab => |id| {
            const t = tabOf(a, id) orelse return false;
            if (t.path.len > 0 or !t.doc.dirty() or t.unwanted or a.tree == null) return false;
            const back = a.tab.id;
            _ = front(a, id);
            nameByItself(a) catch return false;
            var buf: [600]u8 = undefined;
            const name = std.fmt.bufPrint(&buf, "{s}", .{t.name}) catch "a file";
            giveUpClosing(a);
            removeTab(a, t);
            _ = front(a, back);
            a.say(.info, "Kept as {s}", .{name});
            return true;
        },
        .folder => return false,
    }
}

/// Asks about the next text that isn't saved, or closes when there is none.
fn closeOn(a: *App) void {
    if (a.closing == null or closeQuietly(a)) return;
    while (toAsk(a, &a.closing.?)) |t| {
        if (t != a.tab) {
            _ = front(a, t.id);
            // Coming in front it was looked at, and may have been loaded again.
            if (!t.doc.dirty()) continue;
        }
        return a.askQuestion(.close);
    }
    var c = a.closing.?;
    a.closing = null;
    defer c.deinit(a.gpa);
    // The answers were for this closing only.
    defer for (a.tabs.items) |t| {
        t.unwanted = false;
    };
    switch (c) {
        // One that is gone (a second click on its ×, before a frame without it was seen) closes nothing:
        // least of all the window, with the text that is left.
        .tab => |id| if (tabOf(a, id)) |t| if (a.tabs.items.len == 1) leave(a) else removeTab(a, t),
        .window => leave(a),
        .folder => |path| enterFolder(a, path),
    }
}

/// Closes the window. The copy of a text that isn't saved stays, unless it isn't wanted.
fn leave(a: *App) void {
    saveSession(a);
    if (a.recovery) |*rec| for (a.tabs.items) |t| if (t.unwanted or !t.doc.dirty()) rec.forget(&t.copy);
    a.quit = true;
}

/// Carries out the answer to a question about the text in front. Save closes only when the write
/// succeeds; otherwise the status bar says why.
pub fn answered(a: *App, q: App.Question, choice: App.Choice) void {
    const t = a.tab;
    switch (q.about) {
        .close => switch (choice) {
            .yes => afterSave(a, save(a, false)),
            .no => {
                t.unwanted = true;
                closeOn(a);
            },
            .cancel => giveUpClosing(a),
        },
        .changed => switch (choice) {
            .yes => afterSave(a, write(a, t, true)),
            .no => {
                giveUpClosing(a);
                if (loadTheirs(a, t)) a.say(.info, "Loaded. {s} brings your text back", .{if (a.shared.vim_keys) "u" else "Ctrl Z"});
            },
            .cancel => giveUpClosing(a),
        },
        .stuck => switch (choice) {
            .yes => afterSave(a, write(a, t, true)),
            .no => {
                giveUpClosing(a);
                var buf: [600]u8 = undefined;
                a.ask(.@"export", std.fmt.bufPrint(&buf, "~/{s}", .{t.name}) catch "~/");
            },
            .cancel => giveUpClosing(a),
        },
        .restore => |i| {
            switch (choice) {
                .yes => _ = restore(a, i),
                .no => a.left.?.discard(i),
                .cancel => {
                    markAsked(a, i);
                    a.say(.info, "The unsaved text is kept, and offered the next time", .{});
                },
            }
            offer(a);
        },
        .link => reading.answered(a, choice),
        .trash => if (choice == .yes) trash(a),
    }
}

/// Folio has to stop now: what was typed while a paste was on its way goes into the text, and a Discard in
/// a closing that wasn't done yet doesn't count.
pub fn stopping(a: *App) void {
    if (a.quit) return;
    _ = a.finishPaste();
    if (!a.quit) giveUpClosing(a);
}

/// Every text that isn't saved goes into its copy. Returns the first tab whose text couldn't be kept there.
pub fn keepAll(a: *App) ?*Tab {
    // The window was closed: what is to be kept is.
    if (a.quit) return null;
    var none_for: ?*Tab = null;
    for (a.tabs.items) |t| {
        if (!t.doc.dirty() or t.unwanted) continue;
        t.copy.base = baseOf(t);
        if (a.recovery) |*rec| if (rec.keepNow(&t.copy, &t.doc, t.full)) continue;
        if (none_for == null) none_for = t;
    }
    return none_for;
}

/// What the file of `t` was when its unsaved text began.
pub fn baseOf(t: *const Tab) Recovery.Base {
    return if (t.identity) |id| .{ .hash = id.hash } else .none;
}

// ── The open folder ──

/// Opens folder `path` with the tabs it had. For the start: nothing is asked.
pub fn openFolder(a: *App, path: []const u8) void {
    var buf: [4096]u8 = undefined;
    const full = std.fs.path.resolvePosix(a.gpa, &.{ base(a, &buf), path }) catch {
        _ = noMemory(a);
        return;
    };
    defer a.gpa.free(full);
    enterFolder(a, full);
}

/// Shows the folder the file in front is in, beside it. The tabs stay the ones asked for, and those the
/// folder had the last time are left alone.
pub fn openBeside(a: *App) void {
    const folder = std.fs.path.dirname(a.tab.full) orelse return;
    const mine = a.gpa.dupe(u8, folder) catch return;
    defer a.gpa.free(mine);
    setRoot(a, mine, false) catch return;
    for (a.tabs.items) |t| {
        applyLook(a, t);
        relabel(a, t);
    }
    const t = a.tab;
    a.view.show(&t.doc, t.family, t.kind == .markdown, t.scrolled);
    a.shell.show_file = true;
    a.relay();
    a.after(false);
    tellRescued(a, t);
    if (t.identity != null) noteOpened(a, t.full);
}

/// Opens the folder used last. Without one, asks for a folder, once `offer` has nothing to ask.
pub fn openLast(a: *App) void {
    if (isFolder(a.state.settings.folder)) {
        // The settings let go of it when it is set again.
        const mine = a.gpa.dupe(u8, a.state.settings.folder) catch return;
        defer a.gpa.free(mine);
        return enterFolder(a, mine);
    }
    a.asks_folder = true;
}

fn isFolder(path: []const u8) bool {
    if (path.len == 0) return false;
    const p = sys.Path.from(path) catch return false;
    const st = sys.stat(p.z(), true) catch return false;
    return st.kind == .directory;
}

fn setRoot(a: *App, path: []const u8, session: bool) !void {
    var tree: Tree = try .init(a.gpa, path);
    errdefer tree.deinit();
    const memory = try a.state.folder(path);
    if (a.tree) |*old| old.deinit();
    a.tree = tree;
    a.memory.deinit();
    a.memory = memory;
    a.session = session;
    a.session_stale = false;
    a.session_due = null;
    a.watch_stale = true;
    a.shell.files_y = 0;
    for (a.memory.open.items) |sub| _ = a.tree.?.open(sub) catch break;
}

fn enterFolder(a: *App, path: []const u8) void {
    saveSession(a);
    // One of its own first: there is always a tab.
    const blank = addTab(a, "", "", null) catch {
        _ = noMemory(a);
        return;
    };
    _ = front(a, blank.id);
    // What has no file yet belongs to no folder: it comes along.
    var n = a.tabs.items.len;
    while (n > 0) {
        n -= 1;
        const t = a.tabs.items[n];
        if (t != blank and (t.path.len > 0 or t.unwanted or !t.doc.dirty())) removeTab(a, t);
    }
    setRoot(a, path, true) catch {
        _ = noMemory(a);
        return;
    };
    a.state.set(.folder, path);
    // The tabs of the last time. Only the one in front is read now.
    var missing: usize = 0;
    var missing_name: []const u8 = "";
    var in_front: ?u32 = null;
    for (a.memory.tabs.items, 0..) |sub, i| {
        const full = if (sub.len > 0 and sub[0] == '/') sys.Path.from(sub) else a.tree.?.full(sub);
        const p = full catch continue;
        if (sys.stat(p.z(), true)) |_| {} else |err| if (err == error.NotFound) {
            missing += 1;
            missing_name = std.fs.path.basename(sub);
            continue;
        }
        if (byPath(a, p.slice()) != null) continue;
        const t = addTab(a, p.slice(), "", null) catch break;
        t.asleep = true;
        if (i == a.memory.front or in_front == null) in_front = t.id;
    }
    if (in_front) |id| _ = front(a, id);
    // It can't be read: another then.
    while (a.tab == blank and a.tabs.items.len > 1) _ = front(a, a.tabs.items[if (a.tabs.items[0] == blank) 1 else 0].id);
    if (a.tab != blank) removeTab(a, blank);
    if (missing == 1) a.say(.info, "{s} isn't there any more", .{missing_name}) else if (missing > 1) a.say(.info, "{d} files of the last time aren't there any more", .{missing});
    a.shell.show_file = true;
    a.session_stale = false;
    a.relay();
    a.after(false);
}

/// Writes down the tabs, the open folders, and how each file is shown.
pub fn saveSession(a: *App) void {
    a.session_stale = false;
    a.session_due = null;
    const tree = if (a.tree) |*tree| tree else return;
    remember(a, a.tab);
    a.session_stale = false;
    if (!a.session) return a.state.putFolder(tree.root, &a.memory, null);
    var open: std.ArrayList([]const u8) = .empty;
    defer open.deinit(a.gpa);
    tree.openFolders(a.gpa, &open) catch return;
    var tabs: std.ArrayList([]const u8) = .empty;
    defer tabs.deinit(a.gpa);
    // After the last one: a text without a name was in front.
    var in_front: usize = if (a.tab.full.len == 0 and a.tab.doc.dirty()) std.math.maxInt(usize) else 0;
    for (a.tabs.items) |t| {
        if (t.full.len == 0) continue;
        if (t == a.tab) in_front = tabs.items.len;
        tabs.append(a.gpa, keyOf(a, t.full)) catch return;
    }
    a.state.putFolder(tree.root, &a.memory, .{ .tabs = tabs.items, .front = @min(in_front, tabs.items.len), .open = open.items });
}

/// Writes the session down a little after it changed.
pub fn sessionDue(a: *App, now: u64) ?u64 {
    // The text is there first, and then it is written down that it was opened.
    if (a.opened.items.len > 0) {
        const due = a.opened_due orelse now + opened_ns;
        a.opened_due = due;
        if (now < due) return due;
        tellOpened(a);
    }
    if (a.tree == null) return null;
    if (a.session_stale) {
        a.session_stale = false;
        if (a.session_due == null) a.session_due = now + session_ns;
    }
    const due = a.session_due orelse return null;
    if (now < due) return due;
    saveSession(a);
    return null;
}

const opened_ns = 300 * std.time.ns_per_ms;
/// It was opened, or is there now: that is written down in a moment.
fn noteOpened(a: *App, full: []const u8) void {
    const mine = a.gpa.dupe(u8, full) catch return;
    a.opened.append(a.gpa, mine) catch a.gpa.free(mine);
}
/// What was opened goes into the list of files used lately, which all programs share.
pub fn tellOpened(a: *App) void {
    a.opened_due = null;
    defer {
        for (a.opened.items) |p| a.gpa.free(p);
        a.opened.clearRetainingCapacity();
    }
    recent.add(a.gpa, a.env, .{ .id = "folio", .exec = "folio" }, a.opened.items, "text/plain");
}

/// A click on row `index` of the files, as they were at `version`.
pub fn clickRow(a: *App, version: u32, index: usize) void {
    const tree = if (a.tree) |*tree| tree else return;
    if (tree.version != version or index >= tree.rows.items.len) return;
    if (tree.rows.items[index].item().kind == null) {
        tree.toggle(index) catch {
            _ = noMemory(a);
            return;
        };
        a.watch_stale = true;
        a.session_stale = true;
        a.changed = true;
        return;
    }
    var buf: [4096]u8 = undefined;
    const p = tree.full(tree.pathOf(index, &buf)) catch return;
    _ = openFile(a, p.slice());
}

/// Reads the shown folders on the way to `full` again.
fn refreshAround(a: *App, full: []const u8) void {
    const tree = if (a.tree) |*tree| tree else return;
    const sub = tree.inside(full) orelse return;
    var end: usize = 0;
    while (true) {
        _ = tree.refresh(sub[0..end]) catch return;
        const from = if (end == 0) 0 else end + 1;
        end = std.mem.findScalarPos(u8, sub, from, '/') orelse break;
    }
    a.changed = true;
}

// ── Files other programs change ──

/// The watch has something to say: `now` + a little later it is looked at.
pub fn watchTold(a: *App, now: u64) void {
    const w = if (a.watch) |*w| w else return;
    w.take(a.gpa, &a.touched);
    if (a.touched.count() > 0 and a.look_due == null) a.look_due = now + settle_ns;
}

pub fn clearTouched(a: *App) void {
    for (a.touched.keys()) |k| a.gpa.free(k);
    a.touched.clearRetainingCapacity();
}

pub fn lookDue(a: *App, now: u64) ?u64 {
    if (a.watch_stale) {
        a.watch_stale = false;
        rewatch(a) catch {};
    }
    const due = a.look_due orelse return null;
    if (now < due) return due;
    a.look_due = null;
    defer clearTouched(a);
    if (a.tree) |*tree| for (a.touched.keys()) |folder| {
        const sub = if (std.mem.eql(u8, folder, tree.root)) "" else tree.inside(folder) orelse continue;
        if (tree.refresh(sub) catch false) {
            a.changed = true;
            a.watch_stale = true;
        }
    };
    for (a.tabs.items) |t| {
        const folder = std.fs.path.dirname(t.full) orelse continue;
        if (a.touched.contains(folder)) look(a, t);
    }
    if (!a.watch_stale) return null;
    a.watch_stale = false;
    rewatch(a) catch {};
    return null;
}

/// Watches the folders that are shown, and the ones of the open files.
fn rewatch(a: *App) !void {
    const w = if (a.watch) |*w| w else return;
    var arena: std.heap.ArenaAllocator = .init(a.gpa);
    defer arena.deinit();
    const s = arena.allocator();
    var wanted: std.StringArrayHashMapUnmanaged(void) = .empty;
    if (a.tree) |*tree| {
        try wanted.put(s, tree.root, {});
        var open: std.ArrayList([]const u8) = .empty;
        try tree.openFolders(s, &open);
        for (open.items) |sub| {
            const p = tree.full(sub) catch continue;
            try wanted.put(s, try s.dupe(u8, p.slice()), {});
        }
    }
    for (a.tabs.items) |t| if (std.fs.path.dirname(t.full)) |folder| try wanted.put(s, folder, {});
    w.set(&wanted);
}

/// The window has the keyboard again: someone may have been busy elsewhere.
pub fn lookAround(a: *App) void {
    for (a.tabs.items) |t| look(a, t);
    if (a.watch != null and a.watch.?.fd != null) return;
    const tree = if (a.tree) |*tree| tree else return;
    var open: std.ArrayList([]const u8) = .empty;
    defer open.deinit(a.gpa);
    tree.openFolders(a.gpa, &open) catch return;
    _ = tree.refresh("") catch return;
    a.changed = true;
}

/// `t`'s file is gone from the disk: its text is only here now.
fn lost(a: *App, t: *Tab) void {
    t.identity = null;
    t.absent = t.doc.state;
    t.doc.markLost();
    a.note(t);
    a.changed = true;
}

fn gone(a: *App, t: *const Tab) bool {
    return if (disk.untouched(a.gpa, a.dir, t.path, &t.identity.?)) |_| false else |err| err == error.FileNotFound;
}

/// Of the bytes a save writes.
fn hashOf(t: *const Tab) u64 {
    const body = t.doc.bytes(.{ .start = 0, .end = t.doc.len() });
    return disk.hash(&.{ if (t.doc.bom) "\xEF\xBB\xBF" else "", body[0], body[1] });
}

/// Looks whether another program changed `t`'s file, or took it away.
fn look(a: *App, t: *Tab) void {
    if (t.asleep or t.path.len == 0) return;
    if (t.identity) |*id| {
        if (disk.untouched(a.gpa, a.dir, t.path, id)) |same| {
            if (same) return;
        } else |err| {
            if (err != error.FileNotFound) return;
            lost(a, t);
            return t.ed.say(.err, "{s} is gone from the disk. Its text is still here: save to write it again", .{t.name});
        }
    }
    const found = find(a.io, a.gpa, a.dir, t.path);
    defer if (found == .file) a.gpa.free(found.file.bytes);
    if (found != .file) {
        // Nothing to load, or not yet. A save looks again.
        if (found == .new or found == .failed or t.told_changed) return;
        t.told_changed = true;
        // What was saved is only here now.
        t.doc.markLost();
        a.note(t);
        a.changed = true;
        return t.ed.say(.err, "{s} was changed by another program into something that isn't text. Your text is still here", .{t.name});
    }
    const o = &found.file;
    // Untouched since it was the same as the file, or since there was no file.
    const untouched = if (t.identity != null) !t.doc.dirty() else t.doc.state == t.absent;
    if (hashOf(t) == o.identity.hash) {
        t.identity = o.identity;
        t.told_changed = false;
        t.doc.markSaved(t.doc.state);
        a.note(t);
        a.changed = true;
    } else if (if (t.identity) |id| id.hash == o.identity.hash and id.size == o.identity.size else false) {
        // It is again what it was when the changes here began.
        t.identity = o.identity;
        t.told_changed = false;
    } else if (untouched) {
        if (takeTheirs(a, t, o)) t.ed.say(.info, "{s} was changed by another program and is loaded again", .{t.name});
    } else if (!t.told_changed) {
        t.told_changed = true;
        a.changed = true;
        t.ed.say(.err, "{s} was changed by another program. Your changes are still here: saving asks which to keep", .{t.name});
    }
}

// ── Unsaved text of an earlier folio ──

/// Puts every unsaved text of the last time back into its tab, as if folio had never been closed. The one
/// that was in front is again. What `offer` asks about stays: a file somebody changed since.
pub fn putBack(a: *App) void {
    const left = if (a.left) |*l| l else return;
    // In the order of their tabs.
    std.mem.sort(Recovery.Found, left.items.items, {}, struct {
        fn less(_: void, x: Recovery.Found, y: Recovery.Found) bool {
            const dir = std.mem.order(u8, std.fs.path.dirname(x.copy).?, std.fs.path.dirname(y.copy).?);
            if (dir != .eq) return dir == .lt;
            // "10.copy" comes after "9.copy".
            return if (x.copy.len != y.copy.len) x.copy.len < y.copy.len else std.mem.lessThan(u8, x.copy, y.copy);
        }
    }.less);
    const was = a.tab.id;
    const none = a.tab.blank();
    const unnamed_front = a.session and a.memory.unnamed_front;
    var newest: ?struct { id: u32, time: i64 } = null;
    var i: usize = 0;
    while (i < left.items.items.len) {
        const f = &left.items.items[i];
        const named_text = f.path.len > 0;
        if (isSaved(a, f)) {
            left.discard(i);
            continue;
        }
        f.changed = named_text and changedSince(a, f);
        if (f.asked or f.changed or (named_text and left.of(f.path) != i)) {
            i += 1;
            continue;
        }
        const time = f.time;
        const n = left.items.items.len;
        const back = restore(a, i);
        if (left.items.items.len == n) i += 1;
        if (back and (none or (unnamed_front and !named_text)) and (newest == null or time > newest.?.time)) newest = .{ .id = a.tab.id, .time = time };
    }
    if (newest) |x| _ = front(a, x.id) else if (tabOf(a, was) != null and a.tab.id != was) _ = front(a, was);
    // The one in front may have another text now: it is laid out anew before it is drawn.
    if (a.tab.doc.dirty()) a.after(true);
}

/// The file has what the copy holds, or got it by a save after the copy.
fn isSaved(a: *App, f: *const Recovery.Found) bool {
    return (f.path.len > 0 and holds(a, f.path, f.hash)) or (if (f.saved) |m| holds(a, m.path, m.hash) else false);
}

/// The file isn't the one the unsaved text began with: somebody else wrote it. Its time alone doesn't tell: they
/// may have done so before the copy was made, or with an older time, as programs that sync folders do.
fn changedSince(a: *App, f: *const Recovery.Found) bool {
    const id = disk.identify(a.io, a.gpa, a.dir, f.path) catch return false;
    return switch (f.base) {
        // An empty file has nothing to lose.
        .none => id.size > 0,
        .hash => |h| id.hash != h,
        .unknown => id.mtime_ns > f.time,
    };
}

/// Asks about the next copy that was left, unless it holds just what its file does. Unsaved text goes
/// before anything else there is to ask at the start.
pub fn offer(a: *App) void {
    const left = if (a.left) |*l| l else return;
    if (a.over != .none) return;
    while (true) {
        const i = i: {
            if (a.tab.full.len > 0) if (left.of(a.tab.full)) |i| break :i i;
            for (left.items.items, 0..) |f, i| if (!f.asked) break :i if (f.path.len > 0) left.of(f.path).? else i;
            break;
        };
        if (isSaved(a, &left.items.items[i])) {
            left.discard(i);
            continue;
        }
        return a.askQuestion(.{ .restore = i });
    }
    if (!a.asks_folder) return;
    a.asks_folder = false;
    // Not over a text that just came back.
    if (a.tab.blank()) a.browse(.folder);
}

/// Whether the file at `path` is the text with this hash.
fn holds(a: *App, path: []const u8, hash: u64) bool {
    return if (disk.identify(a.io, a.gpa, a.dir, path)) |id| id.hash == hash else |_| false;
}

/// Copy `i` was asked about, and with it older ones of the same file.
fn markAsked(a: *App, i: usize) void {
    const all = a.left.?.items.items;
    all[i].asked = true;
    if (all[i].path.len == 0) return;
    for (all) |*f| if (std.mem.eql(u8, f.path, all[i].path)) {
        f.asked = true;
    };
}

/// False when the text couldn't be put back; its copy is still there then.
fn restore(a: *App, i: usize) bool {
    const left = &a.left.?;
    const f = &left.items.items[i];
    // An older copy of the same file is offered next then.
    f.asked = true;
    const text = f.read(a.gpa) catch |err| {
        a.say(.err, "The unsaved text can't be read ({s}). It is still in {s}", .{ @errorName(err), f.copy });
        return false;
    };
    defer a.gpa.free(text);
    markAsked(a, i);
    // In its own tab; in one without a name when its file can't be opened now, or has unsaved text already, left
    // under another path to it.
    const has_place = f.path.len > 0 and (std.mem.eql(u8, f.path, a.tab.full) or openAs(a, f.path, true)) and !a.tab.doc.dirty();
    if (!has_place and !a.tab.blank()) {
        const t = addTab(a, "", "", null) catch return noMemory(a);
        // Never into another text. The copy is still there, for the next time.
        if (!bring(a, t.id)) return false;
    }
    const t = a.tab;
    const no_name = f.path.len == 0;
    const decided = f.changed;
    t.ed.takeFile(text) catch |err| {
        a.say(.err, "The unsaved text couldn't be put back ({s})", .{@errorName(err)});
        return false;
    };
    a.recovery.?.adopt(left, i, &t.copy, t.doc.version);
    // Asked and answered: a new copy says that it is for the file as it is now.
    if (decided) Recovery.renamed(&t.copy, sys.monoNs());
    // On from where it ends: that is where someone was writing.
    if (no_name) t.ed.place(t.doc.len());
    a.note(t);
    if (!no_name) a.say(.info, "Your unsaved text is back. Save to keep it", .{});
    return true;
}

/// Says so when there is text of `t`'s file that a folio could only write beside it when it had to stop.
fn tellRescued(a: *App, t: *Tab) void {
    if (t.full.len == 0) return;
    var newest: rescue.Copy = .{};
    sayRescued(&t.ed, rescue.find(a.io, t.full, a.env, &newest), newest.path());
}

/// The status bar's note on a file that has `count` rescue copies newer than it, the newest at `newest`.
pub fn sayRescued(ed: *core.Editor, count: usize, newest: []const u8) void {
    switch (count) {
        0 => {},
        1 => ed.say(.err, "{s} holds text folio rescued when it last had to stop. Compare it with this file, then delete it", .{newest}),
        else => ed.say(.err, "{s} holds text folio rescued when it last had to stop, the newest of {d} rescue copies. Compare them with this file, then delete them", .{ newest, count }),
    }
}
