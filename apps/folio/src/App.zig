//! The open files, the view, and what keys, typed text, clicks, the wheel and the window's close
//! button do to them. No Wayland here: platform/Window.zig feeds it, and tests drive it directly or
//! through a scripted seat. What opens, saves and closes files is in files.zig.
//!
//! **What lies over the text** (a menu, a picker, a question, a dialog: `over`) has the keyboard while
//! it is up: nothing typed then reaches the document, nor does what the key that opened or closed it
//! still repeats. A click only counts on what the person saw: one that comes before the frame that
//! shows a dialog does nothing.
//!
//! **Pasting** never waits: another app's text can take a moment to come. Until it is here, what is
//! typed is kept and given to the editor after it, so everything lands in the order it was typed.
//! Escape drops the paste, and so does going to another tab.
//!
//! **Saving** runs here, on the UI thread, and waits for the disk: for a small note that takes well
//! under a frame. The save function is a field so tests can make every save error happen.
//!
//! **Unsaved text** is copied to folio's own folder while it is typed (Recovery.zig). What was
//! unsaved when folio closed or died is in its tab again the next time, as one step to undo. Only when its
//! file changed since, folio asks: Restore, Discard, or Later. Nothing on the disk changes by it.

const std = @import("std");
const zui = @import("zui");
const core = @import("core");
const Tab = @import("Tab.zig");
const Recovery = @import("Recovery.zig");
const Field = @import("Field.zig");
const Rows = @import("Rows.zig");
const Browser = @import("Browser.zig");
const Finder = @import("Finder.zig");
const Search = @import("search/Search.zig");
const files = @import("files.zig");
const reading = @import("reading.zig");
const formatting = @import("formatting.zig");
const Reader = @import("view/Reader.zig");
const State = @import("workspace/State.zig");
const entries = @import("workspace/entries.zig");
const Ending = entries.Ending;
const tags = @import("markdown/tags.zig");
const Tree = @import("workspace/Tree.zig");
const Watch = @import("workspace/Watch.zig");
const View = @import("view/View.zig");
const Shell = @import("view/Shell.zig");
const metrics = @import("view/metrics.zig");
const themes = @import("view/theme.zig");
const Family = @import("view/fonts.zig").Family;
const keys = @import("platform/keys.zig");

const Io = std.Io;
const input = zui.input;
const draw = zui.draw;
const Document = core.Document;
const Editor = core.Editor;
const Shared = core.Shared;
const disk = core.disk;
const sys = zui.os.sys;

const App = @This();

/// What saves the document: `core.disk.save`, or a test's stand-in.
pub const SaveFn = *const fn (io: Io, gpa: std.mem.Allocator, dir: Io.Dir, sub_path: []const u8, doc: *const Document, expected: ?disk.Identity, options: disk.SaveOptions) disk.SaveError!disk.Identity;

/// How far one notch of a mouse wheel scrolls, in rows (GTK and Chromium scroll about three
/// lines of text per notch).
pub const rows_per_notch: f32 = 3;

/// The clipboard, as the window has it. Tests have one of their own.
pub const Clip = struct {
    ctx: *anyopaque,
    copy: *const fn (ctx: *anyopaque, text: []const u8) anyerror!void,
    /// Asks for the text there. `later`: it comes through `pasteArrived` or `pasteFailed`.
    paste: *const fn (ctx: *anyopaque) anyerror!Pasted,
    /// The text asked for isn't wanted any more.
    drop: *const fn (ctx: *anyopaque) void,

    /// `now` belongs to the app, which frees it with its `gpa`.
    pub const Pasted = union(enum) { none, now: []u8, later };
};

/// The answers to a question, in the order its lines have.
pub const Choice = enum(u8) { yes, no, cancel };

pub const Question = struct {
    about: About,
    picked: Choice = .yes,

    pub const About = union(enum) {
        /// Save before closing?
        close,
        /// Put back what an earlier folio didn't save? The copy in `left`.
        restore: usize,
        /// Another program changed the file: which text stays?
        changed,
        /// It can't be saved the safe way.
        stuck: disk.SaveError,
        /// Go where a link says? It is `asked_link`.
        link,
        /// Move the file `trashing` to the Trash?
        trash,
    };

    /// Which answer line `i` is. Of two, the second is Cancel.
    fn at(q: Question, i: usize) Choice {
        return if (i + 1 >= q.labels().len) .cancel else @fromBackingInt(@intCast(i));
    }

    fn line(q: Question, c: Choice) usize {
        return if (c == .cancel) q.labels().len - 1 else @backingInt(c);
    }

    fn labels(q: Question) []const []const u8 {
        return switch (q.about) {
            .close => &.{ "Save", "Discard", "Cancel" },
            .restore => &.{ "Restore", "Discard", "Later" },
            .changed => &.{ "Save mine", "Load theirs", "Cancel" },
            .stuck => &.{ "Save anyway", "Export copy", "Cancel" },
            .link => &.{ "Open", "Copy address", "Back" },
            .trash => &.{ "Move to Trash", "Cancel" },
        };
    }
};

/// A line that asks for a file's name.
pub const Ask = struct {
    what: What,
    /// `rename`: the whole path of the file it is about, from `gpa`; empty: the one in front.
    file: []const u8 = "",
    field: Field = .{},
    /// Why the name won't do. From `gpa`.
    problem: []const u8 = "",
    /// `save_as`: what was chosen beside the name. One typed at its end goes before it.
    chosen: Ending = .md,

    pub const What = enum { save_as, @"export", rename };

    /// The name as it counts.
    pub fn words(x: *const Ask) []const u8 {
        return std.mem.trim(u8, x.field.text.items, " ");
    }

    /// How the note's name ends.
    pub fn ending(x: *const Ask) Ending {
        return if (entries.kindOf(x.words())) |kind| .of(kind) else x.chosen;
    }

    /// Chooses an ending. One that was typed goes: it said something else.
    fn choose(x: *Ask, e: Ending) void {
        x.chosen = e;
        const typed_name = std.mem.trimEnd(u8, x.field.text.items, " ");
        if (entries.kindOf(typed_name) != null) x.field.keep(std.mem.findScalarLast(u8, typed_name, '.').?);
    }
};

/// A list to pick from: what was in use when it opened, and what is shown now.
pub const Picker = struct { initial: usize, picked: usize };

/// The menu of a file in the list: its whole path, from `gpa`, and where the click was.
pub const RowMenu = struct { file: []const u8, at: [2]f32, picked: ?usize = null };

/// What lies over the window and has the keyboard.
pub const Over = union(enum) {
    none,
    menu: ?usize,
    row: RowMenu,
    themes: Picker,
    fonts: Picker,
    /// What new notes are saved as: one of `State.Settings.NewNotes`.
    new_notes: Picker,
    help,
    question: Question,
    ask: Ask,
    browse: Browser,
    find: Finder,
};

/// Which overlay a frame shows: how many were opened before it, and how often its lines changed.
const Seen = struct { opened: u32 = 0, lines: u32 = 0 };

const Found = struct {
    tab: u32,
    /// Only while the text is this one.
    version: u64,
    place: Finder.Found,
    /// From when it is seen; null: it isn't drawn yet.
    until: ?u64 = null,
};

const Waiting = union(enum) {
    /// The paste of the editor in front.
    editor: Editor.Paste,
    /// One into the dialog that was `opened`th.
    field: u32,
};

/// How often the text scrolls while a selection is dragged past the editor's edge.
const autoscroll_ns: u64 = 16 * std.time.ns_per_ms;
/// How long the place found stays marked.
const found_ns: u64 = 2500 * std.time.ns_per_ms;
/// How long the pointer rests on something before a few words about it show.
const tip_ns: u64 = 600 * std.time.ns_per_ms;

gpa: std.mem.Allocator,
io: Io,
/// The folder the tabs' paths are relative to.
dir: Io.Dir,
/// Registers, the last search and the Vim switch, for every tab.
shared: Shared,
/// Never empty.
tabs: std.ArrayList(*Tab) = .empty,
/// The one in front. Always awake.
tab: *Tab,
next_id: u32 = 1,
view: View,
/// Shows a file to be read. The tabs share it, as they do `view`.
reader: Reader,
shell: Shell,
save_fn: SaveFn = disk.save,
/// Which file the question about the Trash is about, from `gpa`; empty: the text in front, which has none.
trashing: []const u8 = "",
/// What went there last, while that can be undone with a click.
gone: ?files.Gone = null,
/// The window's logical size.
size: [2]f32 = .{ 0, 0 },
/// Only the text is shown.
focus: bool = false,
/// In a narrow window the files lie over the text, and only while they are asked for.
side_over: bool = false,
/// The window has shown a picture: from then on its inside doesn't jump when its size changes.
shown: bool = false,
/// The window went past the width where the files stand beside the text, and what changes there is on its way: from how
/// much of it, and since when. Null for the time until the clock is asked.
folding: ?struct { from: f32, since: ?u64 = null, now: f32 } = null,

/// The process's variables, for where folio's own folders are.
env: sys.Environ = .empty,
/// How the desktop looks, and Glow like it.
desk: zui.dbus.look.Look = .{},
glow: themes.Theme = themes.glowOf(.{}),
/// The settings, and what is remembered of folders.
state: State,
/// The open folder, and what is remembered of its files.
tree: ?Tree = null,
memory: State.Folder,
/// The tabs are the folder's, to come back with it. Not when folio was started with files.
session: bool = false,
session_stale: bool = false,
session_due: ?u64 = null,
/// The home folder, which "~" stands for. Owned.
home: []const u8 = "",

watch: ?Watch = null,
/// The folders to watch may be others now.
watch_stale: bool = true,
/// Where something changed, and when to look: programs often write a file in several steps.
touched: std.StringArrayHashMapUnmanaged(void) = .empty,
look_due: ?u64 = null,
/// Files that were opened, and when that is written down (files.zig).
opened: std.ArrayList([]const u8) = .empty,
opened_due: ?u64 = null,

/// Copies of unsaved text (`useRecovery`), and the ones a folio before this left.
recovery: ?Recovery = null,
left: ?Recovery.Left = null,
/// Looks through the notes while the finder is open.
search: Search,
/// The link the button went down on, and the one under the pointer.
link: ?Reader.LinkRef = null,
over_link: ?Reader.LinkRef = null,
/// The column last shown, and of what.
column: usize = 0,
column_of: struct { tab: u32 = 0, version: u64 = 0, cursor: usize = std.math.maxInt(usize) } = .{},
/// The link a question is about.
asked_link: ?reading.Asked = null,
/// Opens an address in another program. Null in tests: nothing does.
open_fn: ?*const fn (env: sys.Environ, address: []const u8) anyerror!void = null,
/// The place the finder jumped to, marked for a moment.
found: ?Found = null,
/// There is no folder to show: one is asked for once nothing is left to offer.
asks_folder: bool = false,
/// A copy couldn't be written, and the person was told.
troubled: bool = false,

over: Over = .none,
/// The overlay up now, and those in the frame being shown next and on screen.
seen_now: Seen = .{},
seen_painted: Seen = .{},
seen: Seen = .{},
/// The frame drawn next to last had an overlay, and the one on screen has.
over_painted: bool = false,
over_shown: bool = false,
/// What closes once every unsaved text in it was asked about.
closing: ?files.Closing = null,

/// The serial of the key being handled; null for anything else.
serial: ?u32 = null,
/// The serial of the last key an overlay took, or that opened a new note. What that press types never reaches the editor, nor,
/// once the overlay has gone, its repeats: holding Enter on Cancel must not type newlines afterwards. A
/// repeat and its text carry the press's serial; the next press has its own.
taken: ?u32 = null,
/// The serial of the key that opened the overlay: its text and repeats aren't for that either.
opener: ?u32 = null,

/// Where the pointer is, what it is on in the frame on screen, and when to say what that is.
pointer: ?[2]f32 = null,
hover: Shell.Target = .none,
tip_due: ?u64 = null,
tip: bool = false,

/// Set when the window should close. Nothing typed or clicked counts after that.
quit: bool = false,
/// Set when the view must be drawn again; the window clears it.
changed: bool = true,
/// The window's scale, and what the text still has to scroll: less than a device pixel.
scale: draw.Scale = .one,
active: bool = true,
maximized: bool = false,
scroll_rest: f32 = 0,
clip: ?Clip = null,
/// A paste whose text is on its way.
waiting: ?Waiting = null,
/// What was typed since, in order.
queue: std.ArrayList(core.Input) = .empty,
/// It is being given to the editor now.
going_on: bool = false,
/// The last overlay the person opened, not something in `queue`: that isn't for it.
own_over: u32 = 0,
drag: ?Drag = null,
/// The tabs as the shell draws them.
drawn_tabs: std.ArrayList(Shell.Tab) = .empty,

pub const openFile = files.openFile;
pub const openOrNew = files.openOrNew;
pub const openBeside = files.openBeside;
pub const openFolder = files.openFolder;
pub const openLast = files.openLast;
pub const bring = files.bring;
pub const save = files.save;
pub const closeAsked = files.closeAsked;
pub const closeTab = files.closeTab;
pub const keepAll = files.keepAll;
pub const saveSession = files.saveSession;
pub const lookAround = files.lookAround;
pub const watchTold = files.watchTold;

/// Opens a document holding `bytes` (a whole file, copied) in place; with an empty `path`, a text that
/// has no file yet. `identity` is null for a file that doesn't exist yet. `fonts` are `view/fonts.zig`'s.
pub fn init(a: *App, gpa: std.mem.Allocator, io: Io, dir: Io.Dir, path: []const u8, bytes: []const u8, identity: ?disk.Identity, fonts: *const zui.text.Fonts) !void {
    a.* = .{
        .gpa = gpa,
        .io = io,
        .dir = dir,
        .shared = .init(gpa),
        .tab = undefined,
        .view = .init(gpa, fonts),
        .reader = .init(gpa, fonts),
        .shell = .init(gpa, fonts),
        .state = .{ .gpa = gpa, .base = null },
        .search = .init(gpa),
        .memory = .init(gpa),
    };
    errdefer {
        a.tabs.deinit(gpa);
        a.shared.deinit();
        a.view.deinit();
        a.reader.deinit();
        a.shell.deinit();
        a.memory.deinit();
        a.search.deinit();
    }
    a.tab = try files.addTab(a, path, bytes, identity);
}

pub fn deinit(a: *App) void {
    if (a.opened.items.len > 0) files.tellOpened(a);
    a.opened.deinit(a.gpa);
    a.closeOver();
    a.gpa.free(a.trashing);
    if (a.gone) |*g| g.deinit(a.gpa);
    if (a.asked_link) |*l| l.deinit(a.gpa);
    a.reader.deinit();
    a.search.deinit();
    if (a.closing) |*c| c.deinit(a.gpa);
    // Copies of text that is still unsaved stay.
    if (a.left) |*l| l.deinit();
    if (a.recovery) |*rec| rec.deinit();
    a.dropQueue();
    a.queue.deinit(a.gpa);
    for (a.tabs.items) |t| {
        t.deinit();
        a.gpa.destroy(t);
    }
    a.tabs.deinit(a.gpa);
    a.drawn_tabs.deinit(a.gpa);
    if (a.watch) |*w| w.deinit();
    files.clearTouched(a);
    a.touched.deinit(a.gpa);
    if (a.tree) |*t| t.deinit();
    a.memory.deinit();
    a.state.deinit();
    a.gpa.free(a.home);
    a.view.deinit();
    a.shell.deinit();
    a.shared.deinit();
    a.* = undefined;
}

/// Reads the settings, and keeps them and the folders' memory from now on. Once, after `init`.
pub fn useState(a: *App, env: sys.Environ) void {
    a.env = env;
    a.state.deinit();
    a.state = .init(a.gpa, env);
    if (env.folder("HOME")) |h| {
        const trimmed = std.mem.trimEnd(u8, h, "/");
        a.home = a.gpa.dupe(u8, trimmed) catch "";
    }
    a.view.theme = a.themeList()[a.chosen()];
    if (a.shared.vim_keys != a.state.settings.vim) {
        a.shared.vim_keys = a.state.settings.vim;
        for (a.tabs.items) |t| t.ed.vimChanged() catch {};
    }
    files.endingChanged(a);
    a.watch = .init(a.gpa);
    a.relay();
}

/// The window's title: "binsar.md — Text Editor", and "binsar.md * — Text Editor" while there are unsaved
/// changes, as KDE's apps show it (KXmlGui's caption ends in "[*]", which Qt turns into "*" for
/// a modified window: "notes.txt * — KWrite"). Review A13.
pub fn title(a: *const App, buf: []u8) []const u8 {
    const mark = if (a.tab.doc.dirty()) " *" else "";
    return std.fmt.bufPrint(buf, "{f}{s} \u{2014} Text Editor", .{ std.unicode.fmtUtf8(a.tab.name), mark }) catch "Text Editor";
}

/// Says something in the status bar.
pub fn say(a: *App, kind: Editor.Message.Kind, comptime fmt: []const u8, args: anytype) void {
    a.tab.ed.say(kind, fmt, args);
    a.changed = true;
}

// ── The rows of the text are the view's ──

pub fn rowMove(ctx: *anyopaque, at: usize, by: isize, x: *?f32) usize {
    const a: *App = @ptrCast(@alignCast(ctx));
    a.view.sync(&a.tab.doc);
    return a.view.rowMove(&a.tab.doc, at, by, x);
}

pub fn rowEdge(ctx: *anyopaque, at: usize, end: bool) usize {
    const a: *App = @ptrCast(@alignCast(ctx));
    a.view.sync(&a.tab.doc);
    return a.view.rowEdge(&a.tab.doc, at, end);
}

// ── What is shown ──

/// The window's logical size changed.
pub fn resize(a: *App, width: f32, height: f32) void {
    const was = a.narrow();
    a.size = .{ width, height };
    if (a.shown and !a.focus and !a.desk.still and a.narrow() != was) {
        const now: f32 = if (a.folding) |f| f.now else if (was) 0 else 1;
        a.folding = .{ .from = now, .now = now };
    }
    a.shell.show_tab = true;
    a.relay();
}

/// The window is so narrow that the files lie over the text.
pub fn narrow(a: *const App) bool {
    return a.size[0] <= metrics.narrow;
}

/// The files are on screen.
pub fn sideShown(a: *const App) bool {
    if (a.tree == null or a.focus) return false;
    return if (a.narrow()) a.side_over else a.state.settings.files;
}

/// What is shown beside the text changed: the same text stays in the same place.
pub fn relay(a: *App) void {
    a.view.setMarkdown(&a.tab.doc, a.tab.ed.cursor, a.tab.kind == .markdown);
    a.view.resize(&a.tab.doc, a.tab.ed.cursor, a.size[0], a.size[1], .{
        .side = if (a.folding != null) a.tree != null and a.state.settings.files else a.sideShown(),
        .focus = a.focus,
        .numbers = a.state.settings.numbers,
        .folding = if (a.folding) |f| f.now else null,
    });
    a.after(true);
}

pub fn toggleFiles(a: *App) void {
    if (a.tree == null) return a.say(.info, "Open a folder first: the menu has it", .{});
    // Someone who asks for the files in focus mode wants to see them.
    if (a.focus) {
        a.focus = false;
        if (a.sideShown()) return a.relay();
    }
    if (a.narrow()) a.side_over = !a.side_over else a.state.set(.files, !a.state.settings.files);
    if (a.sideShown()) a.shell.show_file = true;
    a.relay();
}

pub fn toggleFocus(a: *App) void {
    a.focus = !a.focus;
    a.relay();
}

fn setNumbers(a: *App, on: bool) void {
    if (on == a.state.settings.numbers) return;
    a.state.set(.numbers, on);
    a.relay();
}

/// Turns the Vim keys on or off, for every tab.
pub fn toggleVim(a: *App) void {
    a.shared.vim_keys = !a.shared.vim_keys;
    a.state.set(.vim, a.shared.vim_keys);
    for (a.tabs.items) |t| t.ed.vimChanged() catch {};
    a.after(true);
}

/// The desktop looks like this now: Glow is dark or light with it, as long as no theme was chosen.
pub fn follow(a: *App, look: zui.dbus.look.Look) void {
    a.desk = look;
    a.glow = themes.glowOf(look);
    a.changed = true;
}

/// How many there are to choose from: the one that looks like the desktop, then every theme.
const theme_count = 1 + themes.all.len;

fn themeList(a: *const App) [theme_count]*const themes.Theme {
    return .{&a.glow} ++ themes.all;
}

/// The one chosen, in `themeList`.
fn chosen(a: *const App) usize {
    return if (a.state.settings.theme) |i| 1 + @as(usize, i) else 0;
}

fn setTheme(a: *App, i: usize) void {
    a.view.theme = a.themeList()[i];
    a.state.set(.theme, if (i == 0) null else @intCast(i - 1));
    a.changed = true;
}

/// Writes the file in front in `family`.
fn setFont(a: *App, family: Family) void {
    a.tab.family = family;
    a.view.setFamily(&a.tab.doc, a.tab.ed.cursor, family);
    files.remember(a, a.tab);
    a.after(true);
}

/// Brings the view up to date after the document or the cursor may have moved; with `reveal`,
/// scrolls the cursor into view.
pub fn after(a: *App, reveal: bool) void {
    const t = a.tab;
    a.view.sync(&t.doc);
    // A new name can make it Markdown, or plain text.
    a.view.setMarkdown(&t.doc, t.ed.cursor, t.kind == .markdown);
    if (t.ed.place_row) |where| {
        t.ed.place_row = null;
        a.view.placeRow(&t.doc, t.ed.cursor, where);
    } else if (reveal) {
        // While a search is typed, the match it finds so far.
        a.view.reveal(&t.doc, if (t.ed.preview) |p| p.start else t.ed.cursor);
    }
    t.ed.view_rows = a.view.rowsShown();
    if (t.reading) reading.sync(a);
    a.note(t);
    a.changed = true;
}

/// Tells the recovery copies that `t` may have changed.
pub fn note(a: *App, t: *Tab) void {
    if (a.quit) return;
    if (a.recovery) |*rec| rec.note(&t.copy, &t.doc, sys.monoNs());
}

/// `Editor.column` of the cursor, for the status bar. A long line isn't counted from its start for every
/// frame: its layout knows.
pub fn columnShown(a: *App) usize {
    const t = a.tab;
    const now: @TypeOf(a.column_of) = .{ .tab = t.id, .version = t.doc.version, .cursor = t.ed.cursor };
    if (std.meta.eql(now, a.column_of)) return a.column;
    const line = t.doc.lineOf(t.ed.cursor);
    const at = t.ed.cursor - t.doc.lineStart(line);
    a.column = if (at < 1 << 15 or t.reading) t.ed.column() else a.view.lineLayout(&t.doc, line).column(@intCast(at));
    a.column_of = now;
    return a.column;
}

/// Fills `list` with the window.
pub fn paint(a: *App, list: *draw.List) !void {
    const t = a.tab;
    const ed = &t.ed;
    a.drawn_tabs.clearRetainingCapacity();
    var front: usize = 0;
    for (a.tabs.items, 0..) |it, i| {
        if (it == t) front = i;
        try a.drawn_tabs.append(a.gpa, .{ .id = it.id, .name = it.name, .kind = it.kind, .unsaved = it.doc.dirty() });
    }
    var home_buf: [4100]u8 = undefined;
    var over_buf: [600]u8 = undefined;
    var name_buf: [4200]u8 = undefined;
    var items: [menu_order.len]Shell.Over.Menu.Item = undefined;
    var notice_buf: [600]u8 = undefined;
    const theme_list = a.themeList();
    const address = if (t.reading and a.over == .none) if (a.over_link orelse a.reader.focus) |k| a.reader.linkTo(k) else "" else "";
    const scene: Shell.Scene = .{
        .theme = a.view.theme,
        .accent = if (a.view.theme == &a.glow) if (a.desk.colors) |c| .from(c) else zui.draw.glow.softBlue(a.desk.dark) else null,
        .active = a.active,
        .maximized = a.maximized,
        .home = if (a.tree) |*tree| a.shortPath(tree.root, &home_buf) else "Open folder\u{2026}",
        .tree = if (a.tree) |*tree| tree else null,
        .current = if (a.tree) |*tree| tree.inside(t.full) orelse "" else "",
        .tabs = a.drawn_tabs.items,
        .front = front,
        .mode = if (t.reading) .read else if (!a.shared.vim_keys) .edit else switch (ed.mode) {
            .normal => .normal,
            .insert => .insert,
            .command => .command,
            .visual => .visual,
            .visual_line => .visual_line,
        },
        .label = t.label,
        // As in a browser: where the link under the pointer goes.
        .address = address,
        .message = ed.message.text(),
        .trouble = ed.message.kind == .err,
        .gone = if (a.gone) |*g| std.fmt.bufPrint(&notice_buf, "{s} is in the Trash", .{std.fs.path.basename(g.path)}) catch "It is in the Trash" else "",
        .family = t.family,
        .words = t.words.count(),
        .kind = t.kind,
        .line = t.doc.lineOf(ed.cursor) + 1,
        .column = a.columnShown() + 1,
        .lines = t.doc.lineCount(),
        .over = switch (a.over) {
            .none => .none,
            .menu => |picked| .{ .menu = .{ .items = a.menuItems(&items), .picked = picked } },
            .row => |*r| .{ .menu = .{ .items = &row_items, .picked = r.picked, .at = r.at } },
            .themes => |p| .{ .themes = .{ .which = .{ .initial = p.initial, .picked = p.picked }, .all = &theme_list } },
            .fonts => |p| .{ .fonts = .{ .initial = p.initial, .picked = p.picked } },
            .new_notes => |p| .{ .new_notes = .{ .which = .{ .initial = p.initial, .picked = p.picked }, .last = a.state.settings.last_ending.name() } },
            .help => .{ .help = &help },
            .question => |q| .{ .question = .{ .title = a.questionText(q, &over_buf), .labels = q.labels(), .picked = q.line(q.picked), .careful = if (q.about == .restore) @backingInt(Choice.no) else null } },
            .ask => |*x| ask: {
                var l: Shell.Over.List = .{
                    .text = x.field.text.items,
                    .caret = x.field.caret,
                    .scroll = &x.field.scroll,
                    .placeholder = askPlaceholder(x.what),
                    .note = askNote(x.what),
                };
                if (x.what == .save_as) {
                    l.choices = &Ending.names;
                    l.chosen = @backingInt(x.ending());
                    if (files.savesAs(a, x, &name_buf)) |it| {
                        l.note = it;
                        l.note_end = std.fs.path.extension(it).len;
                    }
                }
                if (x.problem.len > 0) {
                    l.note = x.problem;
                    l.note_end = 0;
                }
                break :ask .{ .list = l };
            },
            .browse => |*b| .{ .list = .{
                .text = b.field.text.items,
                .caret = b.field.caret,
                .scroll = &b.field.scroll,
                .placeholder = "Path",
                .rows = b.rows.items.items,
                .picked = b.rows.picked,
                .first = b.rows.first,
                .note = b.note(),
            } },
            .find => |*f| .{ .list = .{
                .text = f.field.text.items,
                .caret = f.field.caret,
                .scroll = &f.field.scroll,
                .placeholder = if (f.what == .notes) "Find a file, phrase or #tag" else "Insert a tag",
                .rows = f.rows.items.items,
                .picked = f.rows.picked,
                .first = f.rows.first,
                .note = f.note(),
                .foot = f.foot(),
            } },
        },
        // The file a menu is about stays marked.
        .hover = if (a.over == .row) a.rowOf(a.over.row.file) else a.hover,
        .tip = if (a.tip) a.tipText() else "",
        .scale = a.scale,
    };
    try a.shell.paint(list, &a.view.m, &scene, a, paintText);
    a.seen_painted = a.seen_now;
    a.over_painted = a.over != .none;
}

fn paintText(a: *App, list: *draw.List) error{OutOfMemory}!void {
    if (a.tab.reading) return a.reader.paint(&a.view, list);
    return a.view.paint(list, .{ .doc = &a.tab.doc, .ed = &a.tab.ed, .covered = a.over != .none, .found = a.foundHere() });
}

/// `path` with "~" for the home folder.
pub fn shortPath(a: *const App, path: []const u8, buf: []u8) []const u8 {
    const rest = Browser.shorten(a.home, path) orelse return path;
    return std.fmt.bufPrint(buf, "~{s}", .{rest}) catch path;
}

/// The last list painted is on screen now: clicks and the pointer go by it (`View.presented`).
pub fn presented(a: *App) void {
    a.view.presented();
    a.reader.presented();
    a.shell.presented();
    a.seen = a.seen_painted;
    a.over_shown = a.over_painted;
    // Something else may lie under the pointer now.
    if (a.drag == null) if (a.pointer) |p| {
        a.setHover(a.shell.at(p[0], p[1]));
        const link = a.linkUnder(p[0], p[1]);
        if (!std.meta.eql(link, a.over_link)) {
            a.over_link = link;
            a.changed = true;
        }
    };
}

// ── Keyboard ──

/// Text the seat committed (typed, composed or repeated), with the serial of the key that typed
/// it.
pub fn typed(a: *App, words: []const u8, serial: u32) void {
    if (a.quit) return;
    a.serial = serial;
    if (a.over != .none) {
        if (a.opener != serial) a.overText(words);
        return;
    }
    if (a.taken == serial) return;
    a.run(.{ .text = words });
}

/// A key pressed, repeated or released.
pub fn key(a: *App, k: *const input.KeyEvent) void {
    if (!k.down() or a.quit) return;
    a.serial = k.serial;
    a.hideTip();
    if (a.over != .none) return a.overKey(k);
    // The overlay's key repeats: for nobody once that has gone.
    if (k.state == .repeated and a.taken == k.serial) return;
    const m = k.mods;
    if (m.alt and !m.ctrl and !m.super and !m.shift) if (tabOf(k, a.tabs.items.len)) |i| {
        if (i < a.tabs.items.len) _ = a.bring(a.tabs.items[i].id);
        return;
    };
    const in = keys.translate(k) orelse return;
    if (in == .key and a.shortcut(in.key)) return;
    a.run(in);
}

/// The tab that Alt and a number go to, as in browsers and in Ghost Kitty: 1 to 8, and 9 is the last one. It may be one that
/// isn't there. Null: it is another key.
fn tabOf(k: *const input.KeyEvent, many: usize) ?usize {
    if (k.isKey(.digit_9)) return many - 1;
    for ([_]input.Key{ .digit_1, .digit_2, .digit_3, .digit_4, .digit_5, .digit_6, .digit_7, .digit_8 }, 0..) |one, i| if (k.isKey(one)) return i;
    return null;
}

/// The app's own keys. They don't wait for a paste.
fn shortcut(a: *App, k: core.Input.Key) bool {
    const m = k.mods;
    const none = !m.ctrl and !m.alt and !m.super;
    // The last thing done was to throw a file away, and that is still offered.
    if (k.named == null and k.char == 'z' and m.ctrl and !m.alt and !m.super and !m.shift) if (a.gone) |*g| {
        if (g.tab == a.tab.id and g.version == a.tab.doc.version) {
            files.untrash(a);
            return true;
        }
    };
    if (k.named) |n| switch (n) {
        .f1 => if (none) a.openHelp() else return false,
        .tab => if (m.ctrl and !m.alt) files.step(a, if (m.shift) -1 else 1) else return false,
        .page_up, .page_down => if (m.ctrl and !m.alt) files.step(a, if (n == .page_up) -1 else 1) else return false,
        // One press does one thing: first what the editor has to end, then this.
        .escape => {
            if (!none or a.tab.reading or a.waiting != null or !a.tab.ed.idle()) return false;
            if (a.side_over and a.sideShown()) {
                a.side_over = false;
                a.relay();
            } else if (a.focus) a.toggleFocus() else return false;
        },
        else => return false,
    } else if (m.super) return false else if (m.ctrl and !m.alt) switch (k.char) {
        'b' => a.toggleFiles(),
        'o' => a.browse(.file),
        'p' => a.openFinder(.notes),
        'q' => a.closeAsked(),
        'w' => if (a.shared.vim_keys) return false else a.closeTab(a.tab.id),
        'n' => if (a.shared.vim_keys) return false else a.newNote(),
        else => return false,
    } else if (m.alt and !m.ctrl) switch (k.char) {
        'j' => a.openFonts(),
        't' => a.nextTheme(m.shift),
        'z' => a.toggleFocus(),
        'r' => reading.toggle(a),
        'b' => formatting.toggle(a, .bold),
        'i' => formatting.toggle(a, .italic),
        'c' => formatting.toggle(a, .code),
        'x' => formatting.toggleTask(a),
        'n' => a.newNote(),
        '#' => a.openFinder(.tag),
        else => return false,
    } else return false;
    return true;
}

/// Gives the editor an input, or keeps it for after the paste that is on its way.
fn run(a: *App, in: core.Input) void {
    if (a.waiting == null) return a.give(in);
    if (in == .key and in.key.named == .escape) {
        a.dropPaste();
        return a.goOn();
    }
    a.hold(in);
}

fn hold(a: *App, in: core.Input) void {
    a.holdAt(a.queue.items.len, in);
}

fn holdAt(a: *App, at: usize, in: core.Input) void {
    const mine: core.Input = switch (in) {
        .text => |t| .{ .text = a.gpa.dupe(u8, t) catch return a.noMemory() },
        .key => in,
    };
    a.queue.insert(a.gpa, at, mine) catch {
        if (mine == .text) a.gpa.free(mine.text);
        a.noMemory();
    };
}

fn dropQueue(a: *App) void {
    for (a.queue.items) |in| if (in == .text) a.gpa.free(in.text);
    a.queue.clearRetainingCapacity();
}

/// What was typed while a paste was on its way, up to the next one that has to wait.
fn goOn(a: *App) void {
    const outer = a.going_on;
    a.going_on = true;
    defer a.going_on = outer;
    while (a.waiting == null and !a.quit and a.queue.items.len > 0) {
        const in = a.queue.orderedRemove(0);
        defer if (in == .text) a.gpa.free(in.text);
        if (a.over == .none or a.seen_now.opened == a.own_over) {
            a.give(in);
        } else if (in == .text) switch (a.over) {
            // A command opened a dialog, and what came after it is for that. A question is not
            // answered by what was typed before it was seen.
            .ask, .browse, .find => a.overText(in.text),
            else => {},
        };
    }
    a.after(true);
}

fn dropPaste(a: *App) void {
    if (a.waiting == null) return;
    if (a.clip) |c| c.drop(c.ctx);
    a.waiting = null;
}

/// Gives up the paste that is on its way and does what was typed since: another text comes in front.
/// False when that closed the window or opened a dialog: then the caller doesn't go on, as if it had been
/// asked for with the dialog open. The dialog is about the text in front now.
pub fn finishPaste(a: *App) bool {
    const opened = a.seen_now.opened;
    while (a.waiting != null) {
        a.dropPaste();
        a.goOn();
    }
    return !a.quit and (a.over == .none or a.seen_now.opened == opened);
}

fn noMemory(a: *App) void {
    a.say(.err, "E342: Out of memory", .{});
    a.after(true);
}

fn give(a: *App, in: core.Input) void {
    if (a.tab.reading) return reading.input(a, in);
    a.stampSteps();
    var left = in;
    const opened = a.seen_now.opened;
    while (true) {
        const ed = &a.tab.ed;
        const got = ed.step(left) catch {
            ed.say(.err, "E342: Out of memory", .{});
            break;
        };
        switch (got.effect) {
            .none => {},
            .save => |s| files.saveCommand(a, s.force, s.then_quit, s.to),
            .quit => files.closeForced(a),
            .command => |c| a.command(c),
            .copy => |text| if (a.clip) |c| c.copy(c.ctx, text) catch |err| ed.say(.err, "The text couldn't be copied for other apps ({s})", .{@errorName(err)}),
            .paste => |p| a.paste(.{ .editor = p }),
        }
        if (got.rest.len == 0 or a.seen_now.opened != opened or a.quit) break;
        left = .{ .text = got.rest };
        if (a.waiting != null) {
            // Ahead of anything else that waits.
            a.holdAt(0, left);
            break;
        }
    }
    a.after(true);
}

/// A `:` command that is about more than the text.
fn command(a: *App, c: Editor.Command) void {
    // The editor it came from may be closed by it.
    var buf: [4096]u8 = undefined;
    if (c.argument.len > buf.len) return a.say(.err, "E75: Too long a name", .{});
    @memcpy(buf[0..c.argument.len], c.argument);
    const words = buf[0..c.argument.len];
    switch (c.name) {
        .write_all => _ = files.saveAll(a),
        .quit_all => files.quitAll(a, c.force),
        .write_quit_all => if (files.saveAll(a)) files.quitAll(a, false),
        .edit => if (words.len == 0) files.reload(a, c.force) else files.edit(a, words),
        .new => files.newNote(a, words) catch |err| a.say(.err, "{s}", .{files.nameTrouble(err)}),
        .next => files.step(a, 1),
        .previous => files.step(a, -1),
        .rename => if (words.len == 0) a.askRename() else files.rename(a, words) catch |err| a.say(.err, "{s}", .{files.nameTrouble(err)}),
        .trash => files.askTrash(a, null),
        .@"export" => if (words.len == 0) a.askExport() else files.exportTo(a, words, c.force),
        .font => if (words.len == 0) a.openFonts() else if (Family.from(words)) |f| a.setFont(f) else a.say(.err, "There is no font {s}: jb, inter, geist or ubuntu", .{words}),
        .theme => if (words.len == 0) a.openThemes() else if (std.ascii.eqlIgnoreCase(words, themes.follows) or std.ascii.eqlIgnoreCase(words, themes.follows_name)) a.setTheme(0) else if (themes.indexOf(words)) |i| a.setTheme(1 + @as(usize, i)) else a.say(.err, "E185: Cannot find color scheme '{s}'", .{words}),
        .zen => a.toggleFocus(),
        .explore => a.toggleFiles(),
        .files => a.openFinder(.notes),
        .tag => if (words.len == 0) a.openFinder(.tag) else a.insertTag(words),
        .help => a.openHelp(),
        .set => a.setOption(words),
    }
}

fn setOption(a: *App, words: []const u8) void {
    const eql = std.mem.eql;
    if (eql(u8, words, "nu") or eql(u8, words, "number")) return a.setNumbers(true);
    if (eql(u8, words, "nonu") or eql(u8, words, "nonumber")) return a.setNumbers(false);
    if (eql(u8, words, "nu!") or eql(u8, words, "number!") or eql(u8, words, "invnumber")) return a.setNumbers(!a.state.settings.numbers);
    a.say(.err, "E518: Unknown option: {s}", .{words});
}

fn paste(a: *App, p: Waiting) void {
    const c = a.clip orelse return a.pasteNone();
    switch (c.paste(c.ctx) catch |err| return a.pasteError(err)) {
        .none => a.pasteNone(),
        .now => |text| {
            defer a.gpa.free(text);
            a.putPaste(text, p);
        },
        .later => a.waiting = p,
    }
}

/// Undo steps that end from here on have this time.
fn stampSteps(a: *App) void {
    a.tab.doc.now = Io.Timestamp.now(a.io, .real).toSeconds();
}

fn putPaste(a: *App, text: []const u8, p: Waiting) void {
    a.stampSteps();
    switch (p) {
        .editor => |how| a.tab.ed.pasted(text, how) catch |err| a.pasteError(err),
        .field => |opened| if (a.over != .none and a.seen_now.opened == opened) a.overText(text),
    }
}

fn pasteNone(a: *App) void {
    a.say(.info, "There is no text to paste", .{});
}

fn pasteError(a: *App, err: anyerror) void {
    switch (err) {
        error.TooBig => a.say(.err, "Nothing was pasted: it is over {d} MiB, more than folio opens", .{disk.max_bytes >> 20}),
        error.TimedOut => a.say(.err, "Nothing was pasted: the other app didn't send it", .{}),
        error.OutOfMemory => a.say(.err, "Nothing was pasted: there isn't enough memory", .{}),
        else => a.say(.err, "Nothing was pasted ({s})", .{@errorName(err)}),
    }
}

/// The text a paste waited for is here.
pub fn pasteArrived(a: *App, text: []const u8) void {
    const p = a.waiting orelse return;
    a.waiting = null;
    a.putPaste(text, p);
    const said = a.tab.ed.message;
    a.goOn();
    if (a.tab.ed.message.kind == .none) a.tab.ed.message = said;
}

pub fn pasteFailed(a: *App, err: anyerror) void {
    if (a.waiting == null) return;
    a.waiting = null;
    a.goOn();
    a.pasteError(err);
}

// ── What lies over the window ──

/// Puts `over` up in place of what is there. Its parts are the app's from now on.
pub fn openOver(a: *App, over: Over) void {
    a.closeOver();
    a.over = over;
    a.seen_now.opened +%= 1;
    if (!a.going_on) a.own_over = a.seen_now.opened;
    a.opener = a.serial;
    a.drag = null;
    a.tip = false;
    a.changed = true;
}

pub fn closeOver(a: *App) void {
    switch (a.over) {
        .ask => |*x| {
            x.field.deinit(a.gpa);
            a.gpa.free(x.problem);
            a.gpa.free(x.file);
        },
        .row => |r| a.gpa.free(r.file),
        .browse => |*b| b.deinit(),
        .find => |*f| {
            a.search.close();
            f.deinit();
        },
        else => {},
    }
    a.over = .none;
    a.changed = true;
}

/// Its lines are others now: a click meant for the old ones must not hit them.
fn linesChanged(a: *App) void {
    a.seen_now.lines +%= 1;
    a.changed = true;
}

/// The answer picked of a question that is up.
pub fn asked(a: *const App) ?Choice {
    return if (a.over == .question) a.over.question.picked else null;
}

/// What it asks.
pub fn asking(a: *const App, buf: []u8) []const u8 {
    return if (a.over == .question) a.questionText(a.over.question, buf) else "";
}

fn openHelp(a: *App) void {
    a.openOver(.help);
}

fn openMenu(a: *App) void {
    a.openOver(.{ .menu = null });
}

fn openThemes(a: *App) void {
    const now = a.chosen();
    a.openOver(.{ .themes = .{ .initial = now, .picked = now } });
}

fn openFonts(a: *App) void {
    const now = @backingInt(a.tab.family);
    a.openOver(.{ .fonts = .{ .initial = now, .picked = now } });
}

fn openNewNotes(a: *App) void {
    const now = @backingInt(a.state.settings.new_notes);
    a.openOver(.{ .new_notes = .{ .initial = now, .picked = now } });
}

fn setNewNotes(a: *App, how: State.Settings.NewNotes) void {
    a.state.set(.new_notes, how);
    files.endingChanged(a);
    a.after(false);
}

fn nextTheme(a: *App, back: bool) void {
    a.setTheme((a.chosen() + @as(usize, if (back) theme_count - 1 else 1)) % theme_count);
    a.say(.info, "{s}", .{if (a.chosen() == 0) themes.follows_name else a.view.theme.name});
}

pub fn askQuestion(a: *App, about: Question.About) void {
    a.openOver(.{ .question = .{ .about = about, .picked = if (about == .changed) .cancel else .yes } });
}

/// Asks for a name; `words` are there to begin with.
pub fn ask(a: *App, what: Ask.What, words: []const u8) void {
    var field: Field = .{};
    field.set(a.gpa, words) catch return a.noMemory();
    a.openOver(.{ .ask = .{ .what = what, .field = field, .chosen = a.state.settings.ending() } });
}

/// A text without a name, to write in at once. It asks for one when it is saved.
fn newNote(a: *App) void {
    files.newNote(a, "") catch a.noMemory();
}

fn askRename(a: *App) void {
    const t = a.tab;
    if (t.path.len == 0) return a.ask(.save_as, "");
    a.askRenameOf(if (t.full.len > 0) t.full else t.path);
}

fn askRenameOf(a: *App, file: []const u8) void {
    var buf: [4100]u8 = undefined;
    const inside = if (a.tree) |*tree| tree.inside(file) else null;
    a.ask(.rename, inside orelse a.shortPath(file, &buf));
    // The name is what changes most: the caret goes before its ending.
    if (a.over == .ask) {
        const f = &a.over.ask.field;
        f.caret = f.text.items.len - std.fs.path.extension(f.text.items).len;
    }
}

/// The row of a file, as something the pointer can be on.
fn rowOf(a: *const App, file: []const u8) Shell.Target {
    const tree = if (a.tree) |*tree| tree else return .none;
    const i = tree.rowOf(tree.inside(file) orelse return .none) orelse return .none;
    return .{ .row = .{ .version = tree.version, .index = @intCast(i) } };
}

fn askExport(a: *App) void {
    var buf: [600]u8 = undefined;
    a.ask(.@"export", std.fmt.bufPrint(&buf, "~/{s}", .{a.tab.name}) catch "~/");
}

pub fn browse(a: *App, what: Browser.For) void {
    var buf: [4096]u8 = undefined;
    const from = if (a.tab.full.len > 0)
        std.fs.path.dirname(a.tab.full) orelse "/"
    else if (a.tree) |*tree|
        tree.root
    else if (a.home.len > 0) a.home else files.base(a, &buf);
    const b = Browser.init(a.gpa, what, a.home, from) catch return a.noMemory();
    a.openOver(.{ .browse = b });
}

/// Opens the search through all notes, or the list of their tags.
pub fn openFinder(a: *App, what: Finder.For) void {
    if (what == .tag and a.tab.reading) reading.leave(a);
    const space = files.searchSpace(a) catch return a.noMemory();
    a.openOver(.{ .find = .init(a.gpa, what) });
    a.search.open(space) catch |err| {
        a.closeOver();
        return a.say(.err, "Searching doesn't work now: {s}", .{@errorName(err)});
    };
    a.over.find.ask(&a.search, sys.monoNs()) catch a.noMemory();
}

/// Row `i` of the finder: goes to that place, or puts that tag in the text.
fn pickFound(a: *App, i: usize) void {
    const f = &a.over.find;
    switch (f.what) {
        .tag => {
            if (i >= f.names.items.len) return;
            const name = a.gpa.dupe(u8, f.names.items[i]) catch return a.noMemory();
            defer a.gpa.free(name);
            a.closeOver();
            a.insertTag(name);
        },
        .notes => {
            if (i >= f.hits.items.len) return;
            // Its texts stay while the file is opened.
            var mine = f.*;
            a.over.find = .init(a.gpa, .notes);
            defer mine.deinit();
            a.closeOver();
            files.openHit(a, &mine.hits.items[i], if (mine.old) "" else mine.words());
        },
    }
}

/// Puts a tag in the text. It is text like any other: undo takes it out again.
fn insertTag(a: *App, words: []const u8) void {
    var buf: [256]u8 = undefined;
    const name = if (words[0] == '#') words else std.fmt.bufPrint(&buf, "#{s}", .{words}) catch words;
    if (!tags.isTag(name)) return a.say(.err, "A tag is one word with a letter in it: #travel", .{});
    a.tab.ed.insertWord(name) catch return a.noMemory();
    a.after(true);
}

/// Marks a place for a moment.
pub fn markFound(a: *App, place: Finder.Found) void {
    a.found = .{ .tab = a.tab.id, .version = a.tab.doc.version, .place = place };
    a.changed = true;
}

fn foundHere(a: *const App) ?core.Document.Range {
    const f = a.found orelse return null;
    if (f.tab != a.tab.id or f.version != a.tab.doc.version) return null;
    return .{ .start = f.place.start, .end = f.place.end };
}

fn askPlaceholder(what: Ask.What) []const u8 {
    return switch (what) {
        .save_as => "Name   e.g. journal/day",
        .@"export" => "Where to   e.g. ~/Documents/day.md",
        .rename => "New name",
    };
}

fn askNote(what: Ask.What) []const u8 {
    return switch (what) {
        .save_as => "Give it a name. Tab switches between .md and .txt.",
        .@"export" => "Enter writes a copy there, and this note stays open.",
        .rename => "Enter gives the file this name.",
    };
}

fn questionText(a: *const App, q: Question, buf: []u8) []const u8 {
    const name = a.tab.name;
    return (switch (q.about) {
        .close => std.fmt.bufPrint(buf, "Save changes to {s}?", .{name}),
        .trash => t: {
            var its: [80]u8 = undefined;
            break :t std.fmt.bufPrint(buf, "Move {s} to the Trash?{s}", .{ files.trashName(a, its[0..files.name_room]), if (files.trashUnsaved(a)) " Your unsaved changes are saved in it first." else "" });
        },
        .changed => std.fmt.bufPrint(buf, "{s} was changed by another program.", .{name}),
        .stuck => |err| switch (err) {
            error.ReadOnlyFile => std.fmt.bufPrint(buf, "{s} is read-only.", .{name}),
            error.HardLinked => std.fmt.bufPrint(buf, "{s} is a file with several names.", .{name}),
            error.FolderNotWritable => std.fmt.bufPrint(buf, "The folder of {s} is read-only.", .{name}),
            error.NoSpaceLeft, error.DiskQuota => std.fmt.bufPrint(buf, "The disk is full.", .{}),
            else => std.fmt.bufPrint(buf, "{s} can't be saved the safe way here.", .{name}),
        },
        .link => t: {
            const l = a.asked_link orelse break :t "";
            var short: [4100]u8 = undefined;
            // The end of a long one is cut, not the part that says whose it is.
            const to = if (l.web) l.to else a.shortPath(l.to, &short);
            var cut = @min(to.len, 160);
            while (cut > 0 and cut < to.len and to[cut] & 0xc0 == 0x80) cut -= 1;
            break :t std.fmt.bufPrint(buf, "{s} {s}{s}?", .{ if (l.web) "Open" else "Outside this folder: open", to[0..cut], if (cut < to.len) "\u{2026}" else "" });
        },
        .restore => |i| t: {
            const found = &a.left.?.items.items[i];
            if (found.path.len == 0) break :t std.fmt.bufPrint(buf, "Restore an unsaved text without a name?", .{});
            const its = std.fs.path.basename(found.path);
            break :t if (found.changed)
                std.fmt.bufPrint(buf, "{s} was changed after folio stopped. Restore its unsaved text?", .{its})
            else
                std.fmt.bufPrint(buf, "Restore unsaved text of {s}?", .{its});
        },
    }) catch "";
}

/// A key while something is over the window.
fn overKey(a: *App, k: *const input.KeyEvent) void {
    // Whatever the key types, and its repeats, belong to it.
    a.taken = k.serial;
    if (k.state == .repeated and a.opener == k.serial) return;
    const in: core.Input.Key = if (keys.translate(k)) |i| i.key else .{};
    const plain = !in.mods.ctrl and !in.mods.alt and !in.mods.super;
    if (plain and in.named == .escape) return a.dismiss();
    // The key that opens it closes it too.
    const alt = in.mods.alt and !in.mods.ctrl and !in.mods.super;
    const ctrl = in.mods.ctrl and !in.mods.alt and !in.mods.super;
    switch (a.over) {
        .none => {},
        .help => if (plain and (in.named == .f1 or in.named == .enter)) a.dismiss(),
        .menu => |*picked| {
            const n = menu_order.len;
            const to = a.stepped(k, in, picked.* orelse if (goesBack(k, in)) 0 else n - 1, n);
            if (to) |i| {
                picked.* = i;
                a.changed = true;
            } else if (plain and in.named == .enter) if (picked.*) |i| a.pick(i);
        },
        .row => |*r| {
            if (a.stepped(k, in, r.picked orelse if (goesBack(k, in)) 0 else row_items.len - 1, row_items.len)) |i| {
                r.picked = i;
                a.changed = true;
            } else if (plain and in.named == .enter) if (r.picked) |i| a.pick(i);
        },
        .themes => |*p| if (alt and in.char == 't') {
            a.dismiss();
        } else if (plain and in.named == .tab) {
            a.dismiss();
        } else if (a.stepped(k, in, p.picked, theme_count)) |i| {
            a.preview(i);
        } else if (plain and in.named == .enter) a.pick(p.picked),
        .fonts => |*p| if (alt and in.char == 'j') {
            a.dismiss();
        } else if (plain and in.named == .tab) {
            a.dismiss();
        } else if (a.stepped(k, in, p.picked, Family.count)) |i| {
            a.preview(i);
        } else if (plain and in.named == .enter) a.pick(p.picked),
        .new_notes => |*p| if (plain and in.named == .tab) {
            a.dismiss();
        } else if (a.stepped(k, in, p.picked, std.enums.values(State.Settings.NewNotes).len)) |i| {
            a.preview(i);
        } else if (plain and in.named == .enter) a.pick(p.picked),
        .question => |*q| {
            if (!plain) return;
            if (in.named == .enter) return a.answer(q.picked);
            if (a.stepped(k, in, q.line(q.picked), q.labels().len)) |i| {
                q.picked = q.at(i);
                a.changed = true;
                return;
            }
            for (q.labels(), 0..) |label, n| {
                const letter = std.meta.stringToEnum(input.keys.Key, &.{std.ascii.toLower(label[0])}) orelse continue;
                if (!k.isKey(letter)) continue;
                // It can be there before the person has seen it, at the start: a letter on its way to the text
                // must not throw away what was never saved. Enter does.
                if (q.about == .restore and n == @backingInt(Choice.no)) {
                    q.picked = .no;
                    a.changed = true;
                    return;
                }
                return a.answer(q.at(n));
            }
        },
        .ask => |*x| {
            if (plain and in.named == .enter) return a.submit();
            if (ctrl and in.char == 'v') return a.pasteField();
            if (plain and in.named == .tab and x.what == .save_as) return a.pick(if (x.ending() == .md) 1 else 0);
            if (x.field.key(in)) a.fieldChanged();
            a.changed = true;
        },
        .browse => |*b| {
            if (ctrl and in.char == 'o') return a.dismiss();
            if (ctrl and in.char == 'v') return a.pasteField();
            if (a.moveRows(&b.rows, in)) return;
            // Tab goes into what is picked, as in a shell.
            if (plain and (in.named == .enter or in.named == .tab)) return a.pick(b.rows.picked);
            if (b.field.key(in)) a.fieldChanged();
            a.changed = true;
        },
        .find => |*f| {
            if (ctrl and in.char == 'p' and f.what == .notes) return a.dismiss();
            if (alt and in.char == '#' and f.what == .tag) return a.dismiss();
            if (ctrl and in.char == 'v') return a.pasteField();
            if (a.moveRows(&f.rows, in)) {
                f.enter = false;
                return;
            }
            if (plain and in.named == .enter) {
                // Not what was found for the words before these.
                if (f.old) f.enter = true else a.pick(f.rows.picked);
                return;
            }
            if (f.field.key(in)) a.fieldChanged();
            a.changed = true;
        },
    }
}

/// Up, Down and the page keys in a list. False for any other key.
fn moveRows(a: *App, rows: *Rows, in: core.Input.Key) bool {
    if (in.mods.alt or in.mods.super) return false;
    const room = Shell.listRoom(&a.view.m);
    const page: isize = @intCast(room);
    rows.move(switch (in.named orelse return false) {
        .up => -1,
        .down => 1,
        .page_up => -page,
        .page_down => page,
        else => return false,
    }, room);
    a.changed = true;
    return true;
}

fn pasteField(a: *App) void {
    if (!a.finishPaste()) return;
    a.paste(.{ .field = a.seen_now.opened });
}

fn goesBack(k: *const input.KeyEvent, in: core.Input.Key) bool {
    return in.named == .up or (in.named == .tab and in.mods.shift) or (in.named == null and k.isKey(.k));
}

/// Where a key moves to in a list of `n`, around its ends, or null when it isn't such a key.
fn stepped(a: *App, k: *const input.KeyEvent, in: core.Input.Key, from: usize, n: usize) ?usize {
    _ = a;
    if (in.mods.ctrl or in.mods.alt or in.mods.super) return null;
    if (goesBack(k, in)) return (from + n - 1) % n;
    if (in.named == .down or in.named == .tab or (in.named == null and k.isKey(.j))) return (from + 1) % n;
    if (in.named == .home) return 0;
    if (in.named == .end) return n - 1;
    return null;
}

/// The line of the dialog that is up.
fn typedIn(a: *App) ?*Field {
    return switch (a.over) {
        .ask => |*x| &x.field,
        .browse => |*b| &b.field,
        .find => |*f| &f.field,
        else => null,
    };
}

/// Text typed or pasted while something is over the window.
fn overText(a: *App, words: []const u8) void {
    const f = a.typedIn() orelse return;
    f.insert(a.gpa, words) catch return a.noMemory();
    a.fieldChanged();
}

fn fieldChanged(a: *App) void {
    switch (a.over) {
        .ask => |*x| {
            a.gpa.free(x.problem);
            x.problem = "";
        },
        .browse => |*b| b.changed() catch a.noMemory(),
        .find => |*f| f.ask(&a.search, sys.monoNs()) catch a.noMemory(),
        else => {},
    }
    a.linesChanged();
}

/// Shows theme or font `i` of the picker that is up.
fn preview(a: *App, i: usize) void {
    switch (a.over) {
        .themes => |*p| {
            if (p.picked == i) return;
            p.picked = i;
            a.view.theme = a.themeList()[i];
        },
        .fonts => |*p| {
            if (p.picked == i) return;
            p.picked = i;
            a.view.setFamily(&a.tab.doc, a.tab.ed.cursor, @fromBackingInt(@intCast(i)));
        },
        .new_notes => |*p| {
            if (p.picked == i) return;
            p.picked = i;
        },
        else => {},
    }
    a.changed = true;
}

/// Escape, or a click beside it: what was previewed goes back.
pub fn dismiss(a: *App) void {
    switch (a.over) {
        .themes => |p| a.preview(p.initial),
        .fonts => |p| a.preview(p.initial),
        .question => return a.answer(.cancel),
        .ask => files.giveUpClosing(a),
        else => {},
    }
    a.closeOver();
}

/// Line `i` of what is up was chosen.
fn pick(a: *App, i: usize) void {
    switch (a.over) {
        .menu => {
            if (i >= menu_order.len) return;
            a.closeOver();
            a.menuDo(menu_order[i]);
        },
        .row => |*r| {
            const file = r.file;
            r.file = "";
            a.closeOver();
            switch (i) {
                0 => {
                    a.askRenameOf(file);
                    if (a.over == .ask) a.over.ask.file = file else a.gpa.free(file);
                },
                else => {
                    defer a.gpa.free(file);
                    files.askTrash(a, file);
                },
            }
        },
        .themes => {
            a.closeOver();
            a.setTheme(i);
        },
        .fonts => {
            a.closeOver();
            a.setFont(@fromBackingInt(@intCast(i)));
        },
        .new_notes => {
            a.closeOver();
            a.setNewNotes(@fromBackingInt(@intCast(i)));
        },
        .question => |q| a.answer(q.at(i)),
        .browse => |*b| {
            const got = b.choose(i) catch return a.noMemory();
            const path = a.gpa.dupe(u8, switch (got) {
                .none => return a.linesChanged(),
                .file, .folder => |p| p,
            }) catch return a.noMemory();
            defer a.gpa.free(path);
            a.closeOver();
            if (got == .file) _ = a.openFile(path) else files.changeFolder(a, path);
        },
        .find => a.pickFound(i),
        .ask => |*x| {
            x.choose(@fromBackingInt(@intCast(i)));
            a.fieldChanged();
        },
        .none, .help => {},
    }
}

/// Carries out the answer to a question.
pub fn answer(a: *App, choice: Choice) void {
    if (a.over != .question) return;
    const q = a.over.question;
    a.closeOver();
    files.answered(a, q, choice);
    a.after(false);
}

/// Enter in a dialog that asks for a name.
fn submit(a: *App) void {
    // What was typed before the dialog comes first. It may close the window or go to another text: the name was
    // not meant for that.
    const about = a.tab.id;
    _ = a.finishPaste();
    if (a.quit or a.over != .ask) return;
    if (a.tab.id != about) return a.dismiss();
    const x = &a.over.ask;
    const what = x.what;
    const words = a.gpa.dupe(u8, x.words()) catch return a.noMemory();
    defer a.gpa.free(words);
    files.named(a, what, words) catch |err| {
        // It may have opened something else by now.
        if (a.over != .ask) return a.say(.err, "{s}", .{files.nameTrouble(err)});
        const y = &a.over.ask;
        const why = a.gpa.dupe(u8, files.nameTrouble(err)) catch return a.noMemory();
        a.gpa.free(y.problem);
        y.problem = why;
        a.linesChanged();
    };
}

// ── The menu ──

const MenuItem = enum { find, open_files, open_folder, @"export", trash, tag, read, focus, numbers, vim, new_notes, help };
const menu_order = std.enums.values(MenuItem);

fn menuItems(a: *const App, out: *[menu_order.len]Shell.Over.Menu.Item) []const Shell.Over.Menu.Item {
    for (menu_order, out) |item, *o| o.* = switch (item) {
        .find => .{ .name = "Find in notes", .hint = "Ctrl P" },
        .open_files => .{ .name = "Open files\u{2026}", .hint = "Ctrl O" },
        .open_folder => .{ .name = "Open folder\u{2026}" },
        .@"export" => .{ .name = "Export copy\u{2026}" },
        .trash => .{ .name = "Move to Trash\u{2026}" },
        .tag => .{ .name = "Insert tag\u{2026}", .hint = "Alt #" },
        .read => .{ .name = if (a.tab.reading) "Edit" else "Read", .hint = "Alt R" },
        .focus => .{ .name = "Focus", .hint = "Alt Z" },
        .numbers => .{ .name = if (a.state.settings.numbers) "Hide numbers" else "Show numbers" },
        .vim => .{ .name = if (a.shared.vim_keys) "Disable Vim" else "Enable Vim" },
        .new_notes => .{ .name = "New notes as\u{2026}", .hint = switch (a.state.settings.new_notes) {
            .last => "Last used",
            .md => ".md",
            .txt => ".txt",
        } },
        .help => .{ .name = "Keys & commands", .hint = "F1" },
    };
    return out;
}

/// The menu of a file in the list.
const row_items = [_]Shell.Over.Menu.Item{ .{ .name = "Rename\u{2026}" }, .{ .name = "Move to Trash\u{2026}" } };

fn menuDo(a: *App, item: MenuItem) void {
    switch (item) {
        .find => a.openFinder(.notes),
        .open_files => a.browse(.file),
        .open_folder => a.browse(.folder),
        .@"export" => a.askExport(),
        .trash => files.askTrash(a, null),
        .tag => a.openFinder(.tag),
        .read => reading.toggle(a),
        .focus => a.toggleFocus(),
        .numbers => a.setNumbers(!a.state.settings.numbers),
        .vim => a.toggleVim(),
        .new_notes => a.openNewNotes(),
        .help => a.openHelp(),
    }
}

const help = [_][2][]const u8{
    .{ "Insert \u{b7} normal \u{b7} visual", "i  Esc  v" },
    .{ "Move \u{b7} words", "hjkl  w b e" },
    .{ "Delete \u{b7} yank \u{b7} paste \u{b7} undo", "dd  yy  p  u" },
    .{ "Find in note \u{b7} next", "/  n" },
    .{ "Search all notes & tags", "Ctrl P" },
    .{ "Insert a tag", "Alt #  :tag" },
    .{ "Bold \u{b7} italic \u{b7} code \u{b7} task", "Alt B  Alt I  Alt C  Alt X" },
    .{ "Toggle file tree", "Ctrl B" },
    .{ "Next tab \u{b7} tab 1 to 8, last \u{b7} close tab", "Ctrl Tab  Alt 1\u{2026}9  :q" },
    .{ "File font", "Alt J  :font" },
    .{ "Cycle themes", "Alt T" },
    .{ "Preview themes", ":colo" },
    .{ "Read \u{b7} focus", "Alt R  Alt Z" },
    .{ "New note \u{b7} save", ":new  :w" },
    .{ "Rename \u{b7} export \u{b7} move to Trash", ":rename  :export  :trash" },
    .{ "Close this window", "Esc" },
};

// ── Pointer ──

/// What a press asks of the window.
pub const Press = union(enum) {
    none,
    move,
    maximize,
    /// One of the window's own buttons, which works once it is let go of there.
    button: WindowButton,
};
const WindowButton = zui.ui.window_buttons.Button;

/// A selection being dragged.
const Drag = struct {
    x: f32,
    y: f32,
    /// When the text scrolls on.
    due: ?u64 = null,
    /// After a double or triple click: what that selected. The drag goes on by words or lines.
    first: ?struct { range: core.Document.Range, by: core.Editor.Unit, version: u64 } = null,
};

/// How it was pressed: 2 for a double click, 3 for a triple one, and whether Shift was held.
pub const How = struct { count: u8 = 1, shift: bool = false };

/// What is at window point (`x`, `y`) for a click, in the frame on screen: what the person saw when
/// they clicked, even if a key has changed it since (review A10).
fn target(a: *const App, x: f32, y: f32) Shell.Target {
    // An overlay not drawn yet can't be what the click was for (its Discard, unseen), and one still
    // on screen covers the rest even once it is answered.
    if (a.over != .none or a.over_shown) {
        if (a.over == .none or !a.over_shown or !std.meta.eql(a.seen, a.seen_now)) return .none;
    }
    return a.shell.at(x, y);
}

/// The left button went down at window point (`x`, `y`).
pub fn press(a: *App, x: f32, y: f32, how: How) Press {
    if (a.quit) return .none;
    a.drag = null;
    a.hideTip();
    // Not a key's: no key's repeats belong to what this opens.
    a.serial = null;
    switch (a.target(x, y)) {
        .none, .inside => {},
        // On no file: a new one, as a double click on nothing makes one in many editors.
        .files => if (how.count == 2) {
            if (a.side_over) {
                a.side_over = false;
                a.relay();
            }
            a.newNote();
        },
        .bar => return if (how.count == 2) .maximize else .move,
        .outside => if (a.over == .none) {
            // Beside the files that lie over the text.
            a.side_over = false;
            a.relay();
        } else if (a.over != .question) a.dismiss(), // A stray click is no answer.
        .item => |i| a.pick(i),
        .field => if (a.typedIn()) |f| {
            f.caret = a.shell.placeInField(&a.view.m, f.text.items, x);
            a.changed = true;
        },
        .panel => a.toggleFiles(),
        .home => a.browse(.folder),
        .find => a.openFinder(.notes),
        .open => a.browse(.file),
        .new, .add => a.newNote(),
        .help => a.openHelp(),
        .theme => a.openThemes(),
        .menu => a.openMenu(),
        .mode => if (a.tab.reading) reading.leave(a) else a.toggleVim(),
        .font => a.openFonts(),
        .kind => reading.toggle(a),
        .zen => a.toggleFocus(),
        .window => |which| return .{ .button = which },
        .tab => |id| _ = a.bring(id),
        .tab_close => |id| a.closeTab(id),
        .row => |r| files.clickRow(a, r.version, r.index),
        .undo => files.untrash(a),
        .text => if (a.tab.reading) reading.press(a, x, y, how) else a.pressText(x, y, how),
    }
    return .none;
}

fn pressText(a: *App, x: f32, y: f32, how: How) void {
    // While a paste is on its way the cursor stays where that goes.
    if (a.waiting != null) return;
    const at = a.textAt(x, y) orelse return;
    const ed = &a.tab.ed;
    switch (how.count) {
        0, 1 => ed.click(at, how.shift),
        2 => ed.selectAt(at, .word),
        else => ed.selectAt(at, .line),
    }
    a.drag = .{ .x = x, .y = y };
    if (how.count > 1) a.drag.?.first = .{
        .range = ed.selection() orelse .{ .start = ed.cursor, .end = ed.cursor },
        .by = if (how.count == 2) .word else .line,
        .version = a.tab.doc.version,
    };
    // A click doesn't scroll: what was clicked is in view.
    a.after(false);
}

/// The place in the text at a point, as the frame on screen has it, or null where a click means
/// nothing. Neovim ignores clicks while a command is typed, on the text and on the command line alike
/// (headless Neovim 0.13, 2026-12-17).
fn textAt(a: *App, x: f32, y: f32) ?usize {
    if (a.tab.ed.mode == .command) return null;
    const live = a.view.onScreen();
    defer a.view.back(live);
    return a.view.hit(&a.tab.doc, x, y);
}

/// The middle button: closes a tab.
pub fn pressMiddle(a: *App, x: f32, y: f32) void {
    a.serial = null;
    switch (a.target(x, y)) {
        .tab, .tab_close => |id| a.closeTab(id),
        else => {},
    }
}

/// The right button: the menu of a file in the list. With a menu up it closes that.
pub fn pressRight(a: *App, x: f32, y: f32) void {
    if (a.quit) return;
    a.serial = null;
    a.hideTip();
    if (a.over == .menu or a.over == .row) return a.dismiss();
    switch (a.target(x, y)) {
        .row => |r| files.menuRow(a, r.version, r.index, x, y),
        else => {},
    }
}

/// The pointer moved with the button still down.
pub fn dragTo(a: *App, x: f32, y: f32) void {
    if (a.drag == null) return;
    a.drag.?.x = x;
    a.drag.?.y = y;
    const r = a.view.editorRect();
    if (y < r.y or y >= r.y + r.h) {
        if (a.drag.?.due == null) a.drag.?.due = 0;
    } else a.drag.?.due = null;
    a.selectToPointer();
}

fn selectToPointer(a: *App) void {
    const d = a.drag.?;
    const r = a.view.editorRect();
    const y = std.math.clamp(d.y, r.y, r.y + @max(r.h - 1, 0));
    if (a.tab.reading) return reading.drag(a, d.x, y);
    const at = a.view.hit(&a.tab.doc, d.x, y);
    const before = .{ a.tab.ed.cursor, a.tab.ed.anchor };
    // What was typed with the button down may have changed the word: then letter by letter.
    if (d.first) |f| if (f.version == a.tab.doc.version) a.tab.ed.dragUnits(f.range, at, f.by) else {
        a.drag.?.first = null;
        a.tab.ed.dragTo(at);
    } else a.tab.ed.dragTo(at);
    if (before[0] != a.tab.ed.cursor or !std.meta.eql(before[1], a.tab.ed.anchor)) a.after(false);
}

/// Whether one of the window's own buttons is at a point.
pub fn onButton(a: *const App, which: WindowButton, x: f32, y: f32) bool {
    return std.meta.eql(a.target(x, y), Shell.Target{ .window = which });
}

/// What the window looks like now: it is in use, and as big as the screen.
pub fn windowIs(a: *App, active: bool, maximized: bool) void {
    if (a.active == active and a.maximized == maximized) return;
    a.active = active;
    a.maximized = maximized;
    a.changed = true;
}

/// The button came up, or the drag was taken away.
pub fn release(a: *App) void {
    const d = a.drag;
    a.drag = null;
    if (d) |at| reading.release(a, at.x, at.y);
}

/// The press was taken away: it does nothing.
pub fn dropPress(a: *App) void {
    a.link = null;
    a.release();
}

/// Whether a click at window point (`x`, `y`) places the cursor, in the frame on screen: on the
/// text, with nothing over it and no `:` command being typed, or in the line of a dialog.
pub fn placesCursor(a: *App, x: f32, y: f32) bool {
    return switch (a.target(x, y)) {
        .text => a.tab.ed.mode != .command and a.linkUnder(x, y) == null,
        .field => true,
        else => false,
    };
}

/// Whether a click there opens a link.
pub fn opensLink(a: *App, x: f32, y: f32) bool {
    return a.linkUnder(x, y) != null;
}

fn linkUnder(a: *App, x: f32, y: f32) ?Reader.LinkRef {
    if (!a.tab.reading or a.target(x, y) != .text) return null;
    reading.sync(a);
    return a.reader.linkAt(&a.view, x, y);
}

/// The pointer moved to window point (`x`, `y`): lines of a menu follow it, as the reference's do.
pub fn pointTo(a: *App, x: f32, y: f32) void {
    a.pointer = .{ x, y };
    if (a.drag != null) return;
    const at = a.target(x, y);
    a.setHover(at);
    const link = a.linkUnder(x, y);
    if (!std.meta.eql(link, a.over_link)) {
        a.over_link = link;
        a.changed = true;
    }
    if (at != .item) return;
    const i = at.item;
    switch (a.over) {
        .menu => |*picked| if (picked.* != i) {
            picked.* = i;
            a.changed = true;
        },
        .row => |*r| if (r.picked != i) {
            r.picked = i;
            a.changed = true;
        },
        .themes, .fonts, .new_notes => a.preview(i),
        .question => |*q| if (q.line(q.picked) != i) {
            q.picked = q.at(i);
            a.changed = true;
        },
        .browse => |*b| a.pointRow(&b.rows, i),
        .find => |*f| a.pointRow(&f.rows, i),
        .none, .help, .ask => {},
    }
}

fn pointRow(a: *App, rows: *Rows, i: usize) void {
    if (rows.picked == i or i >= rows.items.items.len) return;
    rows.picked = i;
    a.changed = true;
}

/// The pointer left the window.
pub fn pointAway(a: *App) void {
    a.pointer = null;
    if (a.over_link != null) a.changed = true;
    a.over_link = null;
    a.setHover(.none);
}

fn setHover(a: *App, at: Shell.Target) void {
    if (std.meta.eql(at, a.hover)) return;
    a.hover = at;
    a.hideTip();
    if (a.over == .none and a.tipText().len > 0) a.tip_due = 0;
    a.changed = true;
}

fn hideTip(a: *App) void {
    a.tip_due = null;
    if (!a.tip) return;
    a.tip = false;
    a.changed = true;
}

/// A few words about what the pointer is on.
fn tipText(a: *const App) []const u8 {
    return switch (a.hover) {
        .panel => if (a.sideShown()) "Hide files   Ctrl B" else "Show files   Ctrl B",
        .home => "Open folder",
        .find => "Find in notes   Ctrl P",
        .open => "Open files   Ctrl O",
        .new, .add => "New note   Alt N",
        .help => "Keys & commands   F1",
        .theme => "Theme   Alt T",
        .menu => "More",
        .mode => if (a.shared.vim_keys) "Turn off the Vim keys" else "Turn on the Vim keys",
        .font => "Font of this file   Alt J",
        .zen => "Focus   Alt Z",
        .tab => |id| if (files.tabOf(a, id)) |t| t.label else "",
        // Shown only where the name is cut.
        .row => |r| if (a.tree) |*tree| if (r.version == tree.version and r.index < tree.rows.items.len) tree.rows.items[r.index].item().name else "" else "",
        .tab_close => "Close",
        .undo => "Ctrl Z",
        else => "",
    };
}

/// A wheel or a touchpad scrolled with the pointer at window point (`x`, `y`): `steps120` from a
/// wheel (120 a notch), else `dy` in logical pixels. What lies under the pointer in the frame on
/// screen scrolls (review A12). Scrolling never moves the cursor.
pub fn wheel(a: *App, x: f32, y: f32, steps120: i32, dy: f32) void {
    const notches = @as(f32, @floatFromInt(steps120)) / 120;
    const m = &a.view.m;
    a.hideTip();
    switch (a.target(x, y)) {
        .text => {
            const px = a.wholePixels(if (steps120 != 0) notches * rows_per_notch * m.line_h else dy);
            if (px == 0) return;
            if (a.tab.reading) {
                reading.sync(a);
                if (a.reader.scrollBy(px)) a.changed = true;
                return;
            }
            const before = .{ a.view.top_line, a.view.top_y };
            a.view.scrollBy(&a.tab.doc, px);
            if (before[0] != a.view.top_line or before[1] != a.view.top_y) a.changed = true;
        },
        .files, .row => {
            const px = if (steps120 != 0) notches * rows_per_notch * Shell.rowHeight(m) else dy;
            if (a.shell.scrollFiles(px)) a.changed = true;
        },
        .tab, .tab_close => {
            const px = if (steps120 != 0) notches * 60 else dy;
            if (a.shell.scrollTabs(px)) a.changed = true;
        },
        .item, .inside, .field => switch (a.over) {
            .browse, .find => {
                const rows = if (a.over == .browse) &a.over.browse.rows else &a.over.find.rows;
                const by: f32 = if (steps120 != 0) notches * rows_per_notch else dy / Shell.rowHeight(m);
                if (rows.scroll(by, Shell.listRoom(m))) a.linesChanged();
            },
            else => {},
        },
        else => {},
    }
}

/// How much of a scroll by `dy` is done now: whole device pixels, so that every line moves by as
/// many and zui can move the picture (`draw.shift`). The rest waits for the next one.
fn wholePixels(a: *App, dy: f32) f32 {
    const all = dy + a.scroll_rest;
    const now = a.scale.snap(all) / a.scale.factor();
    a.scroll_rest = all - now;
    return now;
}

// ── The clock ──

/// Work that is due by the clock. Returns when to call again, or null.
pub fn tick(a: *App, now: u64) ?u64 {
    if (a.quit) return null;
    var next: ?u64 = null;
    for ([_]?u64{ a.scrollOn(now), a.foldOn(now), a.keepCopies(now), files.lookDue(a, now), files.sessionDue(a, now), a.tipDue(now), a.countWords(now), a.findOn(now), a.foundDue(now), files.goneDue(a, now) }) |t| if (t) |at| {
        next = @min(next orelse at, at);
    };
    return next;
}

/// Takes what the search found since.
fn findOn(a: *App, now: u64) ?u64 {
    if (a.over != .find) return null;
    const f = &a.over.find;
    if (f.update(&a.search) catch return blk: {
        a.noMemory();
        break :blk null;
    }) a.changed = true;
    if (f.enter and !f.old) {
        f.enter = false;
        a.pick(f.rows.picked);
        return null;
    }
    const due = f.due(now);
    if (due.changed) a.changed = true;
    return due.at;
}

/// The mark on what was found goes after a moment.
fn foundDue(a: *App, now: u64) ?u64 {
    const f = if (a.found) |*f| f else return null;
    if (a.foundHere() != null) {
        const until = f.until orelse now + found_ns;
        f.until = until;
        if (now < until) return until;
    }
    a.found = null;
    a.changed = true;
    return null;
}

fn tipDue(a: *App, now: u64) ?u64 {
    const due = a.tip_due orelse return null;
    if (due == 0) {
        a.tip_due = now + tip_ns;
    } else if (now >= due) {
        a.tip_due = null;
        a.tip = true;
        a.changed = true;
    }
    return a.tip_due;
}

/// A slice of the count, and again at once while there is more: keys are taken in between.
fn countWords(a: *App, now: u64) ?u64 {
    const w = &a.tab.words;
    const before = w.count();
    const more = w.step(a.gpa, &a.tab.doc) catch return null;
    if (!more and w.count() != before) a.changed = true;
    return if (more) now else null;
}

/// Writes the recovery copies that are due, and says so once when they can't be written.
fn keepCopies(a: *App, now: u64) ?u64 {
    const rec = if (a.recovery) |*rec| rec else return null;
    var next: ?u64 = null;
    var failed = false;
    while (rec.trouble()) |t| {
        failed = true;
        for (a.tabs.items) |tab| Recovery.retry(&tab.copy, t, now);
        if (a.troubled) continue;
        a.troubled = true;
        const full = std.mem.eql(u8, t.name, "NOSPC") or std.mem.eql(u8, t.name, "DQUOT");
        a.say(.err, "Unsaved text can't be kept safe: {s}. Save your work", .{if (full) "the disk is full" else t.name});
    }
    var all_kept = !failed;
    for (a.tabs.items) |tab| {
        tab.copy.base = files.baseOf(tab);
        if (rec.tick(&tab.copy, &tab.doc, tab.full, now)) |at| next = @min(next orelse at, at);
        if (rec.busy(&tab.copy) or tab.copy.since != null) all_kept = false;
    }
    if (all_kept) a.troubled = false;
    return next;
}

/// How long it takes: as the list in Settings does.
const fold_ns = 180 * std.time.ns_per_ms;
/// A step is asked for this often when no picture was needed for the last one.
const fold_step_ns = 16 * std.time.ns_per_ms;

/// What changes as the window gets narrow or wide, a step further with every picture.
fn foldOn(a: *App, now: u64) ?u64 {
    const f = if (a.folding) |*f| f else return null;
    const since = f.since orelse now;
    f.since = since;
    const t = @as(f32, @floatFromInt(now -| since)) / fold_ns;
    if (t >= 1) {
        a.folding = null;
        a.relay();
        return null;
    }
    // The last step is not on the screen yet: the next waits for it.
    if (!a.changed) {
        f.now = f.from + (@as(f32, if (a.narrow()) 0 else 1) - f.from) * zui.motion.curve.easeOut(f32, t);
        a.relay();
    }
    return now + fold_step_ns;
}

/// While a selection is dragged past the edge the text scrolls.
fn scrollOn(a: *App, now: u64) ?u64 {
    if (a.drag) |*d| if (d.due) |due| {
        if (now < due) return due;
        const r = a.view.editorRect();
        // Faster the farther out the pointer is.
        const out = if (d.y < r.y) d.y - r.y else @max(d.y - (r.y + r.h), 1);
        const most = 1.5 * a.view.m.line_h;
        const by = std.math.clamp(out * 0.2, -most, most);
        if (a.tab.reading) _ = a.reader.scrollBy(by) else a.view.scrollBy(&a.tab.doc, by);
        a.changed = true;
        a.selectToPointer();
        d.due = now + autoscroll_ns;
        return d.due;
    };
    return null;
}

// ── Unsaved text of an earlier folio ──

/// Starts keeping copies of unsaved text, and puts back what was left behind. What can't be without
/// a question is offered one after another, that of the file in front first. Once, after the files are open; the app must not move
/// after it.
pub fn useRecovery(a: *App, env: sys.Environ) void {
    a.recovery = .init(a.gpa, env);
    a.left = a.recovery.?.scan();
    files.putBack(a);
    files.offer(a);
}
