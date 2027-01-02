//! The file manager itself, without a window around it: keys and clicks in, a picture out.

const std = @import("std");
const zui = @import("zui");
const Logo = @import("shared").logo.Logo;
const fs = @import("shared").fs;
const jobs = @import("jobs.zig");
const layout_mod = @import("layout.zig");
const list = @import("list.zig");
const look_mod = @import("look.zig");
const places_mod = @import("places.zig");
const seek_mod = @import("seek.zig");
const Search = seek_mod.Search;
const transfers_mod = @import("transfers.zig");
const trash_mod = @import("shared").trash;
const pane_mod = @import("pane.zig");
const Fetch = fetch_mod.Fetch;
const How = fetch_mod.How;
const Pane = pane_mod.Pane;
const Tab = pane_mod.Tab;
const Extras = @import("extras.zig").Extras;
const Types = @import("types.zig").Types;
const Icons = @import("icons.zig").Icons;
const scene = @import("scene.zig");
const Field = zui.Field;
const fieldKey = zui.runner.fieldKey;
const Space = @import("extras.zig").Space;
const Symbol = @import("shared").signs.Name;
const draw_mod = @import("draw.zig");
const drag_mod = @import("drag.zig");

const linux = std.os.linux;
const text = zui.text;
const input = zui.input;
const Anim = zui.ui.anim.Anim;
const Rect = zui.draw.Rect;
const ms = std.time.ns_per_ms;

/// A second click this soon after the first is a double click.
const twice_ns = 400 * ms;
/// A press that moves further than this is a drag.
const still_px = 5;
/// How wide the strip is where the preview's edge is taken hold of.
const edge_px = 8;

/// What the window has to do after an event. `menu`: look up what can open the files picked, then
/// `fileMenu` at the pointer.
pub const Want = enum { nothing, close, old_tabs, copy, cut, paste, open, open_with, terminal, window, details, copy_path, copy_text, cut_text, menu, choose, drag, maximize, minimize };

const WindowButton = zui.ui.window_buttons.Button;

/// What a click on a menu line or a button does.
pub const Act = union(enum) {
    open,
    open_with: usize,
    /// Opens the menu of the programs that can open it, beside its line.
    openers,
    terminal,
    window,
    /// A window with everything there is to know of what is picked, or of the folder.
    details,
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
    star: bool,
    /// Pins what is picked, or the folder.
    pin: bool,
    /// The same for one of the places.
    pin_place: struct { path: []const u8, on: bool },
    /// Shows the folder that a file in recent or starred is in.
    reveal,
    hidden,
    sort: list.Sort.Key,
    view: layout_mod.View,
    go: []const u8,
    /// Item `pick` of the folder is picked.
    pick: usize,
    /// One of the folders beside this one, from 1; 0 is the folder they are in.
    beside: usize,
    back,
    forward,
    up,
    /// Hides the side panes, or brings them back.
    panes,
    /// A second folder beside this one, or this one alone again.
    split,
    new_tab,
    tab: usize,
    close_tab: usize,
    /// Brings back the tab closed last, or those of the last window.
    old_tab,
    /// Opens the folder at this path in a tab of its own.
    in_tab: []const u8,
    /// The same for the folders picked.
    in_tabs,
    /// Copies or moves what is picked to the folder at the other side.
    across: enum { copy, move },
    /// Shows a preview beside the places when a file is picked, or no more.
    preview,
    /// The slider that makes the icons larger and smaller.
    art,
    search,
    /// Opens a menu under its button.
    more,
    /// Minimize, maximize or close the window. It works once it is let go of there.
    win: WindowButton,
    places,
    sorting,
    /// Which sort of files is looked for: the menu with them, and one of them.
    kinds,
    kind: list.Kind,
    filters,
    /// The first folders of the path, which had no room.
    fold: usize,
    undo,
    /// The card with what is going on.
    transfers,
    /// Ends a job, has it wait or go on, or begin though its disk is busy.
    stop: u32,
    pause: u32,
    carry_on: u32,
    hurry: u32,
    answer: u8,
    accept,
    cancel,
    filter: usize,
    close_peek,
    /// New names for many files: puts in what stands for something, goes over to replacing, counts from one more or
    /// less, and does it or not.
    many_add: renames_mod.Token,
    many_replace,
    many_from: i2,
    many_go,
    many_close,
    /// Takes a place away from the side, and brings all of those back.
    hide_place: places_mod.Own,
    show_places,
    /// Lets go of a drive, by what the disk service calls it.
    eject: []const u8,
    /// Unlocks one with the password typed, or doesn't.
    unlock_go,
    unlock_close,
    /// Takes what is picked in an archive out of it, or everything; or unpacks the archives picked.
    extract,
    /// Makes a zip file of what is picked.
    compress,
};

pub const Line = struct { words: []const u8, act: Act, hint: []const u8 = "", symbol: ?Symbol = null, on: ?Symbol = null, picked: bool = false, gap: bool = false, more: bool = false };

pub const Menu = struct {
    arena: std.heap.ArenaAllocator,
    lines: []const Line,
    /// What it was opened from: a button, or the pointer. It grows from here.
    from: Rect,
    box: Rect,
    when: u64,
    hover: ?usize = null,
    /// How far it is scrolled, where the window is too low for all of it.
    scroll: f32 = 0,
    /// The programs that can open what is picked, for the menu beside the line `openers`.
    openers: []const Line = &.{},
    beside: ?Beside = null,

    pub const Beside = struct {
        line: usize,
        box: Rect,
        when: u64,
        hover: ?usize = null,
        /// Since when the pointer has been on another line of the first menu; 0 when it isn't. On
        /// its way over here it may cross one.
        left: u64 = 0,
    };
};

/// What a button or a menu's line does, in words, and the keys for it.
pub const Said = struct { words: []const u8, hint: []const u8 = "" };

/// The words beside a button that has only a symbol: they come when the pointer rests on it.
pub const Tip = struct {
    /// The button, or null.
    of: ?Rect = null,
    /// Since when they show, or from when on they will; null: not on this button any more.
    from: ?u64 = null,
    /// They are out.
    out: bool = false,
    /// When the pointer last took them away by going off their button.
    left: ?u64 = null,

    /// The pointer rests this long before they come.
    const rest_ns = 500 * ms;
    /// On its way from one button to the next it takes no longer than this, and the next one's
    /// words come at once.
    const next_ns = 300 * ms;
    pub const fade_ns = 80 * ms;
};

/// The menu beside another one stays this long after the pointer went to another line.
const linger_ns = 220 * ms;
/// How long what goes or comes at some widths of the window takes: as the list in Settings does.
const fold_ns = 180 * ms;
/// A folder that takes longer to read is told of.
const slow_ns = 200 * ms;
/// Between the two.
const beside_gap = 4;

/// A question in the bottom bar, with its answers.
pub const Ask = struct {
    words: [160]u8 = undefined,
    len: usize = 0,
    /// The line under it, on a card.
    more: [64]u8 = undefined,
    more_len: usize = 0,
    answers: []const []const u8,
    about: enum { clash, erase, empty, over, destroy },

    /// Whether it stands on a card in the middle of the window: what is deleted for good can't come back, so
    /// the question may not be missed. The others are asked at the bottom.
    pub fn onCard(a: *const Ask) bool {
        return switch (a.about) {
            .erase, .empty, .destroy => true,
            .clash, .over => false,
        };
    }
    fn put(a: *Ask, comptime title: []const u8, args: anytype, comptime more: []const u8, more_args: anytype) !void {
        a.len = (try std.fmt.bufPrint(&a.words, title, args)).len;
        a.more_len = (try std.fmt.bufPrint(&a.more, more, more_args)).len;
    }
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
    pub fn wantsFolder(c: *const Choose) bool {
        return c.kind == .folder or c.kind == .folders;
    }
};

/// Where pasted text goes: a field being edited (the `opened`th), the name to save under, or the
/// search. Text that another app is slow to send goes only where it was asked for.
pub const Spot = struct { what: enum { field, name, find, many, password }, opened: u32 = 0 };

const renames_mod = @import("renames.zig");
const Renames = renames_mod.Renames;
const Kept = struct { r: jobs.Result };
const archive = @import("archive.zig");
const drives = @import("drives.zig");
const fetch_mod = @import("fetch.zig");
const phones = @import("phones.zig");
const Unlock = @import("unlock.zig").Unlock;

/// What a closed tab showed.
pub const Gone = struct {
    paths: [2]?[]const u8,
    at: u1,

    fn free(g: Gone, gpa: std.mem.Allocator) void {
        for (g.paths) |path| if (path) |x| gpa.free(x);
    }
};
/// More would be too narrow to read.
pub const most_tabs = 16;

/// An item with the button down on it, and what happens when that comes up there and nothing was
/// dragged: it is picked alone and a file's preview comes; with Ctrl, it is no longer picked; or it
/// is only scrolled into view.
pub const Pressed = struct {
    row: usize,
    then: enum { look, unpick, show },
    /// The pointer has been off the item: letting go does nothing, also back on it.
    strayed: bool = false,
};

pub const App = struct {
    /// What the bar shows of the window: it is the one in use, and as big as the screen.
    pub const WindowNow = struct { active: bool = true, maximized: bool = false };

    gpa: std.mem.Allocator,
    fonts: *const text.Fonts,
    renderer: *text.Renderer,
    icons: *Icons,
    scaled: zui.draw.Fitted,
    /// Made when it is first drawn.
    logo: ?Logo = null,
    types: *const Types,
    trash: *const trash_mod.Trash,
    worker: *jobs.Worker,
    /// An eventfd that says some search found more (`hear`); without it only the folder itself is looked through.
    seek_fd: linux.fd_t = -1,
    /// What it is doing, as last asked.
    transfers: transfers_mod.Transfers = .{},
    stopped_at: u64 = 0,
    /// The light in their card.
    wave: ?@import("shared").light.Painter = null,
    home: []const u8,
    extras: Extras,
    /// What the side pane lists.
    places: []const places_mod.Place = &.{},
    /// They have to be looked up again.
    places_old: bool = false,
    /// Those that were hidden, kept for the next window.
    hidden_places: places_mod.Hidden = .empty,
    /// The places as they would be if none were hidden or pinned: what a folder is does not depend on that. Empty: `places`.
    known: []const places_mod.Place = &.{},
    /// One of the pinned places the button is down on: it opens when that comes up, or goes between two others when it
    /// was carried there.
    lift: ?struct { place: usize, at: [2]f32, out: bool = false, spot: ?usize = null } = null,
    size: [2]f32 = .{ 958, 600 },
    /// Device pixels in a unit, as it was last drawn.
    scale: zui.draw.Scale = .one,
    look: look_mod.Look = .{},

    /// The folder in hand: keys, the bar and the menus are about it.
    here: *Pane = undefined,
    /// All tabs: at least one, from `addTab` on. `here` is in the one shown.
    tabs: std.ArrayList(Tab) = .empty,
    tab: usize = 0,
    /// The paths of tabs that were closed, the last one last.
    gone: std.ArrayList(Gone) = .empty,
    /// The last window had tabs, and left word of them.
    old_tabs: bool = false,
    /// As last asked for: kept for the next window, and what a new tab begins with.
    view: layout_mod.View = .list,
    sort: list.Sort = .{},
    hidden: bool = false,
    /// A file picked in one of the places brings the preview: kept for the next window.
    previews: bool = true,
    /// How large a grid's icons are, and a list's, kept too.
    art: f32 = layout_mod.usual,
    row_art: f32 = layout_mod.usual_row,
    /// How wide the preview was made by its edge, kept too; null: as it usually is.
    wide: ?f32 = null,
    /// The large preview is open.
    peek: bool = false,
    /// The card with new names for many files is open.
    many: ?*Renames = null,
    /// The card for the password of a drive or an archive is open.
    unlock: ?*Unlock = null,
    /// What is to be done with the archive once its password is known.
    sealed: ?jobs.Result = null,
    /// Files taken out of an archive to be looked at: the window opens them, and frees them.
    looks: std.ArrayList([:0]u8) = .empty,
    /// The disk service has told of the drives once.
    drives_told: bool = false,
    /// The folder that was shown when a drive was last asked for.
    waiting_at: []const u8 = "",
    /// The phone that was just opened: it is gone into once the places know where it is.
    entering: []const u8 = "",
    /// A phone was opened or let go of: whoever watches them has to look again.
    phones_old: bool = false,
    /// How large its card is, as last drawn.
    card: [2]f32 = .{ 0, 0 },
    /// The beginning of the text file last looked at, and which one it was.
    words: struct { key: u64 = 0, buf: [2048]u8 = undefined, len: ?usize = null } = .{},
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
    /// There are files on the clipboard.
    can_paste: bool = false,
    undo: std.ArrayList(Kept) = .empty,
    redo: std.ArrayList(Kept) = .empty,
    /// Files that were cut, shown paler until they are pasted.
    cut: ?struct { arena: std.heap.ArenaAllocator, paths: []const [:0]const u8 } = null,
    /// Picked once the folder shows them.
    coming: ?struct { arena: std.heap.ArenaAllocator, paths: []const [:0]const u8, edit: bool } = null,

    pointer: ?[2]f32 = null,
    hover: ?usize = null,
    /// The folder under the pointer: `here`, unless it is over the other side.
    under: ?*Pane = null,
    /// The button under the pointer, and whether it has only a symbol.
    hot: ?Rect = null,
    bare: bool = false,
    tip: Tip = .{},
    /// The left button is down.
    down: bool = false,
    mods: input.Mods = .{},
    last_click: struct { row: usize = 0, when: u64 = 0, at: [2]f32 = .{ 0, 0 } } = .{},
    /// The left button is down here: on an item, or on the bar.
    /// One of the window's own buttons is held down.
    held_button: ?WindowButton = null,
    window: WindowNow = .{},
    held: ?struct { on: union(enum) { item: Pressed, bar }, at: [2]f32, when: u64 = 0 } = null,
    /// Files being dragged. While there are any the list stands still (`holding`).
    drag: ?drag_mod.Drag = null,
    /// The folder is to be read again once nothing is held.
    late: bool = false,
    /// The last click that went to another folder or pressed the bar, and where: one right after it
    /// belongs to the same double click.
    went: ?struct { at: [2]f32, when: u64, bar: bool = false } = null,
    /// A box being drawn around rows with the mouse, from here (y in the list, not the window).
    sweep: ?[2]f32 = null,
    grab: ?f32 = null,
    /// The slider is held; it is here.
    sliding: ?Rect = null,
    /// The preview's edge is held, this far right of its line.
    edging: ?struct { off: f32, was: ?Standing } = null,
    /// When the edge was last pressed, and where: again right after is a double click.
    edged: struct { at: f32 = 0, when: u64 = 0 } = .{},
    /// When the side panes last changed.
    swapped: u64 = 0,
    choice: usize = 0,
    dirty: bool = true,
    awake_until: u64 = 0,
    /// A picture of the window has been shown: from then on nothing in it jumps when its size changes.
    shown: bool = false,
    /// What changes at some widths of the window, on its way since `since` from `from`.
    folding: ?struct { from: layout_mod.Amounts, since: u64 } = null,
    now: u64 = 0,

    pub fn deinit(app: *App) void {
        app.closeMenu();
        app.forget();
        app.dropPending();
        app.dropCut();
        app.dropComing();
        app.scaled.deinit();
        if (app.logo) |*l| l.deinit();
        if (app.wave) |*x| x.deinit();
        for (app.tabs.items) |t| for (t.sides) |side| if (side) |p| p.destroy(app.gpa);
        app.tabs.deinit(app.gpa);
        seek_mod.settle();
        for (app.gone.items) |g| g.free(app.gpa);
        app.gone.deinit(app.gpa);
        app.field.deinit(app.gpa);
        app.gpa.free(app.waiting_at);
        app.gpa.free(app.entering);
        app.closeMany();
        app.closeUnlock();
        for (app.looks.items) |p| app.gpa.free(p);
        app.looks.deinit(app.gpa);
        if (app.choosing) |*c| c.name.deinit(app.gpa);
        for ([_]*std.ArrayList(Kept){ &app.undo, &app.redo }) |l| {
            for (l.items) |*k| k.r.deinit();
            l.deinit(app.gpa);
        }
    }

    /// Asks for frames for the next `long` ns, unless nothing is to move.
    fn animate(app: *App, long: u64) void {
        app.dirty = true;
        if (!app.look.still) app.awake_until = @max(app.awake_until, app.now + long);
    }
    /// How far something that began at `from` and takes `long` ns has come, 0 to 1.
    pub fn progress(app: *const App, from: u64, long: u64) f32 {
        if (app.look.still) return 1;
        return zui.ui.anim.easeOut(std.math.clamp(@as(f32, @floatFromInt(app.now -| from)) / @as(f32, @floatFromInt(long)), 0, 1));
    }
    pub fn moving(app: *const App, now: u64) bool {
        return now < app.awake_until or app.here.scroll.moving(now) or (if (app.other()) |o| o.scroll.moving(now) else false) or app.pulling(now);
    }
    /// When the window should look again though nothing happened.
    pub fn wake(app: *App, now: u64) ?u64 {
        // What goes on is told four times a second.
        var first: ?u64 = if (app.worker.busy()) now + 250 * ms else null;
        for ([_]?u64{
            if (app.menu) |*m| (if (m.beside) |b| (if (b.left > 0) b.left + linger_ns else null) else null) else null,
            if (app.note_len > 0) app.note_until else null,
            if (app.tip.out) null else app.tip.from,
            app.due(),
            app.lateWord(),
            app.lookAgain(),
            if (app.many) |m| (if (m.waits()) now else null) else null,
            if (app.drag) |*d| (if (d.edge) |e| (if (now < e.since + drag_mod.wait_ns) e.since + drag_mod.wait_ns else null) else null) else null,
        }) |at| if (at) |t| {
            first = @max(now, @min(t, first orelse t));
        };
        return first;
    }

    pub fn inTrash(app: *const App) bool {
        return app.here.listing.isTrash();
    }
    /// Not a folder on a disk: nothing can be put in it.
    pub fn isVirtual(app: *const App) bool {
        return app.here.index != null or list.isVirtual(app.here.listing.path);
    }
    pub fn inArchive(app: *const App) bool {
        return app.here.index != null;
    }
    pub fn item(app: *const App, row: usize) *list.Item {
        return &app.here.listing.items[app.here.order.items[row]];
    }

    // ── Tabs, and two folders side by side ──

    /// Adds a tab after the one shown, and takes it in hand: it shows nothing yet.
    pub fn addTab(app: *App) !void {
        const p = try app.newPane();
        errdefer p.destroy(app.gpa);
        const at = if (app.tabs.items.len == 0) 0 else app.tab + 1;
        try app.tabs.insert(app.gpa, at, .{ .sides = .{ p, null } });
        app.tab = at;
        app.here = p;
        app.under = null;
    }
    fn newPane(app: *App) !*Pane {
        const p = try Pane.create(app.gpa);
        p.view = app.view;
        p.sort = app.sort;
        return p;
    }

    /// The folder at the other side, where there are two.
    pub fn other(app: *const App) ?*Pane {
        if (app.tabs.items.len == 0 or !layout_mod.roomy(app.size[0])) return null;
        const t = &app.tabs.items[app.tab];
        return t.sides[if (t.sides[0] == app.here) 1 else 0];
    }
    /// Tabs and a second folder are for a window of one's own, not for one that chooses a file for another app.
    fn several(app: *const App) bool {
        return app.choosing == null;
    }
    /// Whether what `here` is now is really in hand: some things are done to the other side in its place.
    pub fn inHand(app: *const App) bool {
        return app.tabs.items[app.tab].here() == app.here;
    }

    /// Opens `path` in a tab beside this one, and shows it when `show_it`.
    pub fn openTab(app: *App, path_in: []const u8, show_it: bool) void {
        if (drives.isAddress(path_in)) return app.openDrive(path_in);
        if (!app.several()) return;
        if (app.tabs.items.len >= most_tabs) return app.say("There are {d} tabs already. Close one first", .{most_tabs}, false);
        const path = app.gpa.dupe(u8, path_in) catch return;
        defer app.gpa.free(path);
        app.leaveHand();
        const was = app.tab;
        app.addTab() catch return app.say("The computer ran out of memory", .{}, false);
        app.go(path, .new);
        // It can't be opened, which `go` has said.
        if (app.here.listing.path.len == 0) {
            app.dropTab(app.tab);
            app.takeTab(was);
        } else if (!show_it) app.takeTab(was);
        app.dirty = true;
        app.point();
    }
    /// Shows tab `n`, as it is now.
    pub fn showTab(app: *App, n: usize) void {
        if (n == app.tab or n >= app.tabs.items.len) return;
        app.leaveHand();
        app.takeTab(n);
        app.reloadAll();
        app.point();
    }
    /// Closes tab `n`; the last one is the window.
    fn closeTab(app: *App, n: usize) Want {
        if (app.tabs.items.len == 1) return .close;
        app.leaveHand();
        app.remember(&app.tabs.items[n]);
        const to = if (n < app.tab or app.tab + 1 == app.tabs.items.len) app.tab -| 1 else app.tab;
        const shown = n == app.tab;
        app.dropTab(n);
        app.takeTab(to);
        if (shown) app.reloadAll();
        app.point();
        return .nothing;
    }
    fn dropTab(app: *App, n: usize) void {
        const t = app.tabs.orderedRemove(n);
        for (t.sides) |side| if (side) |p| p.destroy(app.gpa);
    }
    /// Takes the folder of tab `n` in hand.
    fn takeTab(app: *App, n: usize) void {
        app.tab = n;
        app.here = app.tabs.items[n].here();
        app.under = null;
        app.hover = null;
        app.dirty = true;
    }
    /// Another folder is about to be in hand: what is being done to this one ends.
    fn leaveHand(app: *App) void {
        if (app.editing == .name) app.typed() else app.stopEditing();
        app.closeMenu();
        app.forget();
        app.hush();
        app.peek = false;
        app.closeMany();
        app.closeUnlock();
        app.sweep = null;
        app.grab = null;
        app.last_click.when = 0;
    }

    fn remember(app: *App, t: *const Tab) void {
        var g: Gone = .{ .paths = .{ null, null }, .at = t.at };
        for (t.sides, &g.paths) |side, *path| if (side) |p| {
            path.* = app.gpa.dupe(u8, p.listing.path) catch null;
        };
        if (app.gone.items.len >= 20) app.gone.orderedRemove(0).free(app.gpa);
        app.gone.append(app.gpa, g) catch g.free(app.gpa);
    }
    /// Opens what a tab showed again.
    pub fn openGone(app: *App, g: Gone) void {
        const first = g.paths[0] orelse return;
        const had = app.tabs.items.len;
        app.openTab(first, true);
        if (app.tabs.items.len == had) return;
        const second = g.paths[1] orelse return;
        app.toggleSplit();
        app.go(second, .history);
        if (g.at == 0) app.turn();
    }

    /// Shows a second folder at the right, the same one at first; or only the one in hand again.
    fn toggleSplit(app: *App) void {
        if (!app.several()) return;
        if (!layout_mod.roomy(app.size[0])) return app.say("Make the window wider for two folders", .{}, false);
        app.leaveHand();
        const t = &app.tabs.items[app.tab];
        if (t.other()) |o| {
            o.destroy(app.gpa);
            t.* = .{ .sides = .{ app.here, null } };
            app.under = null;
            app.arrange();
        } else {
            const p = app.newPane() catch return;
            const from = app.here;
            p.view = from.view;
            p.sort = from.sort;
            p.alone = from.alone;
            t.sides[1] = p;
            app.arrange();
            t.at = 1;
            app.here = p;
            app.go(from.listing.path, .new);
        }
        app.swapped = app.now;
        app.animate(115 * ms);
        app.point();
    }
    /// Takes the other side in hand.
    pub fn turn(app: *App) void {
        const o = app.other() orelse return;
        app.leaveHand();
        const t = &app.tabs.items[app.tab];
        t.at ^= 1;
        // The places stay where they are.
        o.side_top = app.here.side_top;
        app.here = o;
        app.dirty = true;
        app.point();
    }
    /// The window is this large now. The second folder goes while there is no room for it, and comes back.
    pub fn sized(app: *App, size: [2]f32) void {
        const had = app.other();
        const from = app.amounts();
        const crossed = !std.meta.eql(layout_mod.Amounts.settled(size), layout_mod.Amounts.settled(app.size));
        app.size = size;
        if (app.shown and crossed) {
            app.folding = .{ .from = from, .since = app.now };
            app.animate(fold_ns);
        }
        app.closeMenu();
        if (app.other() == had) return;
        app.under = null;
        app.hover = null;
        app.sweep = null;
        app.grab = null;
        app.reloadAll();
    }
    /// How much of what only wider windows have is there now.
    fn amounts(app: *const App) layout_mod.Amounts {
        const to: layout_mod.Amounts = .settled(app.size);
        const f = app.folding orelse return to;
        return f.from.mix(to, app.progress(f.since, fold_ns));
    }
    /// The side the pointer is at: the one in hand, unless it is over the other's files.
    fn sideAt(app: *const App, p: [2]f32) *Pane {
        const o = app.other() orelse return app.here;
        return if (app.layoutOf(o).pane.contains(p[0], p[1])) o else app.here;
    }

    /// Whether the pointer is over the other side.
    fn elsewhere(app: *const App) bool {
        return if (app.other()) |o| app.under == o else false;
    }

    /// Copies or moves what is picked to the other side.
    fn toOther(app: *App, move: bool) void {
        const o = app.other() orelse return;
        var arena: std.heap.ArenaAllocator = .init(app.gpa);
        defer arena.deinit();
        app.bring(o.listing.path, app.pickedPaths(arena.allocator()) catch return, move);
    }
    /// Whether files of this folder can go to the other side.
    fn crosses(app: *const App) bool {
        const o = app.other() orelse return false;
        return !app.inTrash() and o.index == null and !list.isVirtual(o.listing.path) and !std.mem.eql(u8, o.listing.path, app.here.listing.path);
    }

    // ── Where we are ──

    /// Shows the folder `path`.
    pub fn go(app: *App, path_in: []const u8, how: How) void {
        if (drives.isAddress(path_in)) return app.openDrive(path_in);
        const path = app.gpa.dupe(u8, path_in) catch return;
        defer app.gpa.free(path);
        if (app.here.fetch) |f| {
            // It is on its way.
            if (how == .same) f.stale = true;
            if (how == .same or f.how != .same and std.mem.eql(u8, f.path, path)) return;
            app.here.dropFetch();
        }
        const slow = app.extras.slow(path);
        const at = if (slow or list.isVirtual(path)) null else archive.split(app.types, path);
        if (at) |s| if (app.known_(s.file)) |x| return app.arrive(path, x.listing(app.gpa, app.types, s.in) catch return, how, null, x.hold());
        if (app.seek_fd < 0 or !slow and at == null) return app.arrive(path, app.read(path) catch return, how, null, null);
        var way = how;
        if (app.here.listing.path.len == 0) {
            app.go(if (at) |s| fs.parentPath(s.file) orelse "/" else app.home, .history);
            if (at == null) way = .history;
        }
        app.here.fetch = Fetch.begin(path, way, at, if (at) |s| archive.sortOf(app.types.of(fs.baseName(s.file))) else .no, app.now, app.seek_fd) catch return app.say("The computer ran out of memory", .{}, false);
        app.dirty = true;
    }
    /// What is in the archive `file`, if some folder shown has it, and it is still the same.
    fn known_(app: *const App, file: []const u8) ?*archive.Index {
        for (app.tabs.items) |t| for (t.sides) |side| if (side) |p| if (p.index) |x| if (std.mem.eql(u8, x.path, file)) return if (x.fresh()) x else null;
        return null;
    }
    /// The folder `path` has been read: shows it. `space` is given for a slow one, and is what is left there; `index`
    /// for one in an archive, and is the pane's from now on.
    fn arrive(app: *App, path: []const u8, new_in: list.Listing, how: How, space: ??Space, index_: ?*archive.Index) void {
        var new = new_in;
        var index = index_;
        defer if (index) |x| x.release();
        const was = app.gpa.dupe(u8, app.here.listing.path) catch return new.deinit();
        var held = false;
        defer if (!held) app.gpa.free(was);
        const changed = !std.mem.eql(u8, was, path);
        // The one gone back to is no longer behind.
        const from = switch (how) {
            .back => app.here.behind.pop(),
            .forward => app.here.ahead.pop(),
            else => null,
        };
        defer if (from) |p| app.gpa.free(p);
        if (new.err) |err| if (changed and how != .same) {
            new.deinit();
            return app.say("Can't open {s}: {s}", .{ fs.baseName(path), fs.say(err) }, false);
        };
        // What the rows show until the new ones stand.
        var mixed: std.ArrayList(list.Item) = .empty;
        defer mixed.deinit(app.gpa);
        if (how == .same) {
            app.addFound(&new, &mixed);
            // The same folder again: what was picked stays picked.
            var had: std.StringHashMapUnmanaged(*const list.Item) = .empty;
            defer had.deinit(app.gpa);
            for (app.here.listing.items) |*o| if (o.picked) had.put(app.gpa, o.full orelse if (o.ref) |r| r.name else o.name, o) catch {};
            if (had.count() > 0) for (new.items) |*n| if (had.get(n.full orelse if (n.ref) |r| r.name else n.name)) |o| {
                n.picked = n.same(o);
            };
        }
        // The row the keyboard is at, found again by its thing: the old reading goes only then.
        const at: ?*const list.Item = if (how == .same) if (app.here.cursor) |c| if (c < app.here.order.items.len) app.item(c) else null else null else null;
        if (app.inHand()) app.stopEditing();
        if (how != .same) {
            app.endSearch();
            app.here.kind = .any;
        }
        var old = app.here.listing;
        defer old.deinit();
        app.here.listing = new;
        std.mem.swap(?*archive.Index, &app.here.index, &index);
        if (app.here.search != null) std.mem.swap(std.ArrayList(list.Item), &app.here.mixed, &mixed);
        app.dirty = true;
        const panes_were = app.panes();
        app.here.slow = space != null;
        app.here.read_at = app.now;
        app.here.place = if (app.here.slow) places_mod.named(app.places, path) else places_mod.find(app.places, path);
        app.readBeside();
        app.here.space = if (app.here.place) |p| if (app.places[p].group == .disks) if (space) |s| s else if (app.pathZ()) |z| app.extras.space(z) else null else null else null;
        if (how == .same) {
            app.arrange();
            app.here.cursor = if (at) |a| app.rowOf(a) else null;
            if (app.here.cursor == null and app.inHand()) app.peek = false;
        } else {
            if (how == .new and changed and was.len > 0) {
                // The new folder is open already: without memory it only can't be gone back from.
                if (app.here.behind.append(app.gpa, was)) {
                    held = true;
                } else |_| {}
                for (app.here.ahead.items) |p| app.gpa.free(p);
                app.here.ahead.clearRetainingCapacity();
            }
            if (from != null) if ((if (how == .back) &app.here.ahead else &app.here.behind).append(app.gpa, was)) {
                held = true;
            } else |_| {};
            app.closeMenu();
            app.here.find.set(app.gpa, "", 0);
            app.here.searching = false;
            app.peek = false;
            if (app.inHand()) app.closeMany();
            // Beside another folder it is a matter of the window, not of this folder.
            if (app.tabs.items[app.tab].other() == null) app.here.alone = false;
            app.here.looking = false;
            app.here.cursor = null;
            app.here.anchor = 0;
            app.here.target = 0;
            app.here.scroll.jump(0);
            app.here.info_top = 0;
            app.here.sort_here = if (app.inTrash() or std.mem.eql(u8, path, list.recent_path)) .{ .key = .when } else null;
            app.arrange();
            // Coming up from a folder: it is the one the eye is on.
            if (std.mem.startsWith(u8, was, path) and was.len > path.len) {
                const rest = std.mem.trimStart(u8, was[path.len..], "/");
                app.pickName(std.mem.sliceTo(rest, '/'));
            }
            app.showBeside();
        }
        if (app.panes() != panes_were) {
            app.swapped = app.now;
            app.animate(115 * ms);
        }
        app.point();
    }

    // ── What is found in the folders below ──

    /// Looks for what is typed below this folder as well. What is in it shows at once.
    fn searchBelow(app: *App) void {
        app.endSearch();
        const p = app.here;
        const typed_ = std.mem.trim(u8, p.find.text(), " ");
        if (app.seek_fd < 0 or app.isVirtual() or typed_.len == 0 and p.kind == .any) return;
        p.search = Search.begin(app.types, p.listing.path, .{ .text = typed_, .kind = p.kind, .hidden = app.hidden }, app.seek_fd) catch return;
        p.own = p.listing.items;
    }
    fn endSearch(app: *App) void {
        const p = app.here;
        const s = p.search orelse return;
        p.listing.items = p.own;
        p.order.clearRetainingCapacity();
        p.mixed.clearRetainingCapacity();
        p.taken = 0;
        p.search = null;
        s.end();
    }
    /// Some search found more, or is over, or a slow folder is here. Call it when `seek_fd` wakes us.
    pub fn hear(app: *App) void {
        app.takeFetched();
        const hand = app.here;
        defer app.here = hand;
        for (app.tabs.items) |t| for (t.sides) |side| if (side) |p| if (p.search) |s| {
            app.here = p;
            // Its rows are under somebody's hand: it is asked again when they let go.
            if (app.holding() or app.drag != null) {
                app.late = true;
                continue;
            }
            const had = p.mixed.items.len;
            if (had == 0) p.mixed.appendSlice(app.gpa, p.own) catch continue;
            const from = p.mixed.items.len;
            s.take(app.gpa, p.taken, &p.mixed) catch continue;
            p.taken += p.mixed.items.len - from;
            // It may have moved to more room.
            p.listing.items = p.mixed.items;
            app.dirty = true;
            if (p.mixed.items.len == from) continue;
            app.arrange();
            if (p.guessed and p.cursor == null and p.order.items.len > 0 and p.find.text().len > 0) {
                app.pickOnly(0);
                p.guessed = true;
            }
        };
        app.here = hand;
        app.point();
    }
    /// Shows the slow folders that have been read.
    fn takeFetched(app: *App) void {
        const hand = app.here;
        defer app.here = hand;
        for (app.tabs.items) |t| for (t.sides) |side| if (side) |p| {
            const f = p.fetch orelse continue;
            // What is held must stay under the hand: `catchUp` comes back to it.
            if (!f.done.load(.acquire) or app.holding()) continue;
            app.here = p;
            p.fetch = null;
            defer f.end();
            var l = f.take(app.types);
            if (f.how == .same) {
                // They are typing a name in it, or went elsewhere.
                if (!std.mem.eql(u8, f.path, p.listing.path) or app.editing == .name and app.inHand()) {
                    l.deinit();
                    continue;
                }
                // The phone went, or only this folder.
                if (f.sort != .no and l.err != null) {
                    l.deinit();
                    app.go(f.above orelse app.home, .history);
                    continue;
                }
                if (l.err) |e| if (e == error.NotFound) {
                    l.deinit();
                    app.go(if (f.above != null and app.extras.slow(f.above.?) and !drives.between(f.above.?)) f.above.? else app.home, .history);
                    continue;
                };
            }
            app.arrive(f.path, l, f.how, if (f.sort != .no) null else f.space, f.takeIndex());
            if (f.pick.len > 0) app.pickName(f.pick);
            if (f.how == .same and f.stale) app.reload() else app.pickComing();
        };
    }
    /// The name of the folder that is on its way, if it takes so long that it is worth a word.
    pub fn coming_(app: *const App) ?[]const u8 {
        const f = app.here.fetch orelse return null;
        return if (f.how != .same and app.now -| f.since >= slow_ns) app.called(f.path) else null;
    }
    fn lateWord(app: *const App) ?u64 {
        const f = app.here.fetch orelse return null;
        return if (f.how != .same and app.now -| f.since < slow_ns) f.since + slow_ns else null;
    }
    /// Whether this is a phone that shows nothing yet: it does once it is unlocked.
    pub fn shut(app: *const App) bool {
        const p = app.here.place orelse return false;
        return app.places[p].drive != null and app.places[p].drive.?.kind == .phone and app.here.listing.items.len == 0 and app.here.listing.err == null;
    }
    /// When to look whether it was unlocked.
    fn lookAgain(app: *const App) ?u64 {
        return if (app.here.fetch == null and app.shut()) app.here.read_at + 2 * std.time.ns_per_s else null;
    }

    /// The folder was read again as `new`: what was found below it is still there, but for what has gone.
    fn addFound(app: *App, new: *list.Listing, mixed: *std.ArrayList(list.Item)) void {
        const p = app.here;
        const s = p.search orelse return;
        const own = new.items;
        mixed.appendSlice(app.gpa, own) catch return app.endSearch();
        s.take(app.gpa, 0, mixed) catch return app.endSearch();
        p.taken = mixed.items.len - own.len;
        var n = own.len;
        for (mixed.items[own.len..]) |i| if (fs.exists(linux.AT.FDCWD, i.full.?)) {
            mixed.items[n] = i;
            n += 1;
        };
        mixed.items.len = n;
        p.own = own;
        new.items = mixed.items;
    }
    /// Whether some folders haven't been looked through yet, or there is too much to show all of it.
    pub fn looking(app: *const App) enum { no, on, most } {
        const s = app.here.search orelse return .no;
        return if (!s.over()) .on else if (app.here.taken >= seek_mod.most) .most else .no;
    }

    fn read(app: *App, path: []const u8) !list.Listing {
        if (!list.isVirtual(path) or std.mem.eql(u8, path, list.trash_path)) return list.read(app.gpa, path, app.types, app.trash);
        var arena: std.heap.ArenaAllocator = .init(app.gpa);
        defer arena.deinit();
        return list.gather(app.gpa, path, app.types, try app.extras.entries(arena.allocator(), path));
    }

    /// Which panes stand beside the files. A folder that is one of the places shows the places; any
    /// other shows the folder it is in, and a preview.
    fn panes(app: *const App) layout_mod.Panes {
        return app.panesOf(app.here);
    }
    fn panesOf(app: *const App, p: *const Pane) layout_mod.Panes {
        // Two folders leave no room for a third.
        if (app.other() != null) return if (app.tabs.items[app.tab].sides[0].?.alone) .none else .places;
        if (p.alone) return .none;
        if (p.place != null or p.slow or p.index != null or list.isVirtual(p.listing.path)) return .places;
        return if (p.beside != null) .columns else .none;
    }

    pub fn layout(app: *const App) layout_mod.Layout {
        return app.layoutOf(app.here);
    }
    /// Whether `p` shows the trash with something in it.
    pub fn emptiable(app: *const App, p: *const Pane) bool {
        return app.choosing == null and std.mem.eql(u8, p.listing.path, list.trash_path) and p.listing.items.len > 0;
    }
    /// The boxes while `p` is the folder shown, or one of the two.
    pub fn layoutOf(app: *const App, p: *const Pane) layout_mod.Layout {
        const now = app.showing();
        const two = app.other() != null;
        return layout_mod.of(.{
            .size = app.size,
            .amounts = app.amounts(),
            .panes = app.panesOf(p),
            .view = p.view,
            .art = app.art,
            .row_art = app.row_art,
            .info = app.wide,
            .preview = app.previews and p.looking and !two,
            .makes = p.index == null and !list.isVirtual(p.listing.path),
            .word = if (p.index != null) draw_mod.wordWide(app, "Extract") else 0,
            .over = if (app.emptiable(p)) draw_mod.overWide(app, "Empty trash") else 0,
            .splits = app.several(),
            .tabs = app.tabs.items.len > 1,
            .side = if (two) @intFromBool(app.tabs.items[app.tab].sides[1] == p) else null,
            .notes = app.choosing != null and now == .note,
            .own = app.choosing == null,
        });
    }

    /// Reads the folders beside this one, where they are shown.
    fn readBeside(app: *App) void {
        app.dropBeside();
        if (app.here.place != null or app.isVirtual() or app.here.slow) return;
        const above = fs.parentPath(app.here.listing.path) orelse return;
        var arena: std.heap.ArenaAllocator = .init(app.gpa);
        const names = list.folders(arena.allocator(), above, app.hidden) catch return arena.deinit();
        app.here.beside = .{ .arena = arena, .names = names };
    }
    fn dropBeside(app: *App) void {
        if (app.here.beside) |*b| b.arena.deinit();
        app.here.beside = null;
    }
    /// Scrolls the pane so that this folder is seen among the others.
    fn showBeside(app: *App) void {
        app.here.side_top = 0;
        const b = app.here.beside orelse return;
        const l = app.layout();
        for (b.names, 1..) |n, i| if (std.mem.eql(u8, n, fs.baseName(app.here.listing.path))) {
            const r = l.siblingAt(i);
            if (r.bottom() > l.side.bottom()) app.here.side_top = @min(r.y - l.side.y - r.h, app.sideDeepest(&l));
        };
    }

    /// The group of each place, for the layout.
    pub fn groups(app: *const App, buf: *[places_mod.most]layout_mod.Group) []const layout_mod.Group {
        for (app.places, buf[0..app.places.len]) |p, *g| g.* = p.group;
        return buf[0..app.places.len];
    }

    /// Takes in the places as they are now. A drive that was just plugged in is brought into view: it is why they look.
    pub fn placesNow(app: *App, all: []const places_mod.Place) void {
        const new: ?usize = if (app.drives_told) for (all, 0..) |*p, i| {
            if (p.drive) |*d| if (d.leaves and app.driveOf(d.block) == null) break i;
        } else null else null;
        for (all) |*p| if (p.drive != null) {
            app.drives_told = true;
        };
        app.places = all;
        if (app.entering.len > 0) if (app.driveOf(app.entering)) |d| if (d.path) |path| {
            app.gpa.free(app.entering);
            app.entering = "";
            app.goneIn(path, d.name);
        };
        const l = app.layout();
        const i = new orelse return;
        if (l.panes != .places or l.side.h <= 0) return;
        var buf: [places_mod.most]layout_mod.Group = undefined;
        const r = l.placeAt(app.groups(&buf), i);
        app.here.side_top = std.math.clamp(app.here.side_top, @max(0, r.bottom() + 8 - l.side.bottom()), @max(0, r.y - l.side.y));
        app.dirty = true;
    }

    /// The most the side pane can be scrolled.
    fn sideDeepest(app: *const App, l: *const layout_mod.Layout) f32 {
        var buf: [places_mod.most]layout_mod.Group = undefined;
        const tall = switch (l.panes) {
            .none => 0,
            .places => if (app.places.len == 0) 0 else l.placesTall(app.groups(&buf)),
            .columns => l.siblingAt(app.here.beside.?.names.len).bottom() + 7 - l.side.y,
        };
        return @max(0, tall - l.side.h);
    }

    /// Reads the folder shown again, and the one beside it.
    pub fn reloadAll(app: *App) void {
        if (app.other()) |o| {
            const hand = app.here;
            app.here = o;
            defer app.here = hand;
            app.reload();
        }
        app.reload();
    }
    pub fn reload(app: *App) void {
        // What is held must stay under the hand.
        if (app.holding()) {
            app.late = true;
            return;
        }
        app.late = false;
        const path = app.gpa.dupe(u8, app.here.listing.path) catch return;
        defer app.gpa.free(path);
        if (app.editing == .name and app.inHand()) return;
        // An archive is read again only when it is another one now.
        if (app.here.index) |x| if (x.fresh()) return app.pickComing();
        // Gone: the nearest folder above that is still there.
        var at: []const u8 = path;
        if (app.here.index) |x| at = x.path;
        const from = at;
        if (!list.isVirtual(path) and !app.here.slow) while (true) {
            const z = app.gpa.dupeSentinel(u8, at, 0) catch return;
            defer app.gpa.free(z);
            if (fs.infoAt(linux.AT.FDCWD, z, 0)) |_| break else |err| if (err != error.NotFound) break;
            at = fs.parentPath(at) orelse break;
        };
        // The drive went, and the folder where drives are opened has nothing to see.
        if (at.len != from.len and drives.between(at)) at = app.home;
        if (at.len != from.len) return app.go(at, .history);
        app.go(path, .same);
        if (app.here.fetch == null) app.pickComing();
    }

    fn rowOf(app: *const App, what: *const list.Item) ?usize {
        for (app.here.order.items, 0..) |i, r| if (app.here.listing.items[i].same(what)) return r;
        return null;
    }
    pub fn rowNamed(app: *const App, name: []const u8) ?usize {
        for (app.here.order.items, 0..) |i, r| if (std.mem.eql(u8, app.here.listing.items[i].name, name)) return r;
        return null;
    }

    fn arrange(app: *App) void {
        // Rows are about to be others: nothing is held any more.
        app.forget();
        const at: ?u32 = if (app.here.cursor) |c| if (c < app.here.order.items.len) app.here.order.items[c] else null else null;
        list.arrange(app.gpa, &app.here.order, app.here.listing.items, app.here.find.text(), app.here.kind, app.sorted(), app.hidden) catch {};
        if (app.choosing) |*c| if (c.kind != .save) {
            var n: usize = 0;
            for (app.here.order.items) |o| if (app.suits(c, &app.here.listing.items[o])) {
                app.here.order.items[n] = o;
                n += 1;
            };
            app.here.order.shrinkRetainingCapacity(n);
        };
        // What can't be seen isn't picked: deleting must never surprise.
        for (app.here.listing.items) |*i| i.listed = false;
        for (app.here.order.items) |o| app.here.listing.items[o].listed = true;
        for (app.here.listing.items) |*i| i.picked = i.picked and i.listed;
        app.here.cursor = if (at) |a| std.mem.findScalar(u32, app.here.order.items, a) else null;
        app.here.anchor = app.here.cursor orelse 0;
        app.here.target = std.math.clamp(app.here.target, 0, app.deepest());
        app.here.scroll.jump(app.here.target);
        app.dirty = true;
        app.point();
    }

    /// What this folder is sorted by.
    pub fn sorted(app: *const App) list.Sort {
        return app.here.sort_here orelse app.here.sort;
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

    pub fn up(app: *App) void {
        if (list.isVirtual(app.here.listing.path)) return app.go(app.home, .new);
        if (fs.parentPath(app.here.listing.path)) |p| app.go(p, .new);
    }

    fn travel(app: *App, from: *const std.ArrayList([]u8), how: How) void {
        // One that takes long is given up first.
        if (app.here.fetch) |f| if (f.how != .same) {
            app.here.dropFetch();
            app.dirty = true;
            return;
        };
        if (from.items.len > 0) app.go(from.items[from.items.len - 1], how);
    }

    // ── Picking ──

    pub fn picked(app: *const App) usize {
        var n: usize = 0;
        for (app.here.listing.items) |i| n += @intFromBool(i.picked);
        return n;
    }

    /// The paths of what is picked, in the order shown.
    pub fn pickedPaths(app: *const App, a: std.mem.Allocator) ![]const [:0]const u8 {
        var out: std.ArrayList([:0]const u8) = .empty;
        for (app.here.order.items) |o| {
            const i = &app.here.listing.items[o];
            if (i.picked) try out.append(a, try app.pathOf(a, i));
        }
        return out.items;
    }

    /// Where `i` is on the disk.
    pub fn pathOf(app: *const App, a: std.mem.Allocator, i: *const list.Item) ![:0]const u8 {
        if (i.full) |f| return a.dupeSentinel(u8, f, 0);
        const r = i.ref orelse return fs.joinPath(a, app.here.listing.path, i.name);
        return a.printSentinel("{s}/files/{s}", .{ r.trash, r.name }, 0);
    }

    /// The one thing the preview is of, or null: nothing or several are picked.
    pub fn looked(app: *const App) ?*list.Item {
        const c = app.here.cursor orelse return null;
        return if (c < app.here.order.items.len and app.item(c).picked and app.picked() == 1) app.item(c) else null;
    }

    /// The beginning of `i` where it is a text file, read when it is first looked at.
    pub fn opening(app: *App, i: *const list.Item) ?[]const u8 {
        if (!i.plain) return null;
        var buf: [linux.PATH_MAX]u8 = undefined;
        var fixed: std.heap.FixedBufferAllocator = .init(&buf);
        const path = app.pathOf(fixed.allocator(), i) catch return null;
        const w = &app.words;
        const key_ = std.hash.Wyhash.hash(@bitCast(i.mtime), path) | 1;
        if (w.key != key_) {
            w.key = key_;
            const s = app.extras.opening(path, &w.buf);
            w.len = if (s) |x| x.len else null;
            if (s) |x| if (x.ptr != &w.buf) std.mem.copyForwards(u8, &w.buf, x);
        }
        return w.buf[0 .. w.len orelse return null];
    }

    pub fn pickNone(app: *App) void {
        for (app.here.listing.items) |*i| i.picked = false;
        app.dirty = true;
    }

    fn pickOnly(app: *App, row: usize) void {
        app.pickAlone(row);
        app.show(row);
    }
    /// The same, where nothing may move yet: the button is still down.
    fn pickAlone(app: *App, row: usize) void {
        app.here.guessed = false;
        app.pickNone();
        app.item(row).picked = true;
        app.here.info_top = 0;
        app.here.cursor = row;
        app.here.anchor = row;
    }

    /// Where an item stands in the window, to bring it back there when everything around it moves.
    const Standing = struct { row: usize, y: f32 };
    fn standing(app: *const App, row_: ?usize) ?Standing {
        const n = app.here.order.items.len;
        if (n == 0) return null;
        const l = app.layout();
        const seen = l.items.y + app.here.target;
        const row = row_ orelse for ([_]?usize{app.here.cursor}) |c| {
            if (c) |x| if (x < n and l.item(x).bottom() > seen and l.item(x).y < seen + l.items.h) break x;
        } else @min(n - 1, (l.lineAt(l.items.y, app.here.target) orelse 0) * l.across);
        return .{ .row = row, .y = l.item(row).y - seen };
    }
    fn putBack(app: *App, was: ?Standing) void {
        const l = app.layout();
        if (was) |s| app.scrollTo(l.item(s.row).y - l.items.y - s.y, false);
        app.dirty = true;
        app.point();
    }

    /// A file was picked in one of the places: its preview comes, unless they are switched off.
    fn bringPreview(app: *App, row: usize) void {
        if (app.here.looking or app.peek or app.other() != null or app.panes() != .places or app.item(row).folder) return;
        const was = app.standing(row);
        app.here.looking = true;
        if (app.layout().info.w == 0) return;
        app.putBack(was);
        app.swapped = app.now;
        app.animate(115 * ms);
    }

    /// Whether the preview's edge is taken hold of at `p`: a little to both sides of its line, but
    /// not where the files' scroll bar is.
    fn onEdge(app: *const App, l: *const layout_mod.Layout, p: [2]f32) bool {
        const from = l.info.x - @as(f32, if (app.barOf(l) == null) edge_px / 2 else 0);
        return l.info.w > 0 and !app.covered() and (Rect{ .x = from, .y = l.info.y, .w = edge_px, .h = l.info.h }).contains(p[0], p[1]);
    }
    fn takeEdge(app: *App, l: *const layout_mod.Layout, x: f32) void {
        const twice = app.now -| app.edged.when < twice_ns and @abs(x - app.edged.at) <= still_px;
        app.edged = .{ .at = x, .when = if (twice) 0 else app.now };
        const was = app.standing(null);
        if (twice) app.widen(null, was) else app.edging = .{ .off = x - l.info.x, .was = was };
    }
    /// Makes the preview this wide, or as wide as it usually is.
    fn widen(app: *App, to: ?f32, was: ?Standing) void {
        const before = app.layout().info.w;
        app.wide = to;
        const now = app.layout().info.w;
        if (to != null) app.wide = now;
        if (now == before) return;
        app.putBack(was);
        const l = app.layout();
        app.here.info_top = @min(app.here.info_top, draw_mod.infoDeepest(app, &l));
    }

    /// Which of its stops the slider is at.
    pub fn stop(app: *const App, view: layout_mod.View) usize {
        return std.mem.findScalar(f32, layout_mod.stopsOf(view), if (view == .grid) app.art else app.row_art).?;
    }
    /// Makes the icons as large as stop `n` says.
    fn resize(app: *App, n: usize) void {
        const view = app.layout().view;
        const to = layout_mod.stopsOf(view)[n];
        const art = if (view == .grid) &app.art else &app.row_art;
        if (to == art.*) return;
        const was = app.standing(null);
        art.* = to;
        app.putBack(was);
    }
    /// To where the slider at `r` was taken to.
    fn slide(app: *App, r: Rect, x: f32) void {
        const last: f32 = @floatFromInt(layout_mod.stopsOf(app.layout().view).len - 1);
        const at = (x - r.x - draw_mod.knob / 2) / (r.w - draw_mod.knob);
        app.resize(@trunc(@round(std.math.clamp(at, 0, 1) * last)));
    }

    pub fn pickName(app: *App, name: []const u8) void {
        if (app.here.fetch) |f| if (f.how != .same) return f.setPick(name);
        if (app.rowNamed(name)) |r| app.pickOnly(r);
    }

    fn pickTo(app: *App, row: usize) void {
        app.here.guessed = false;
        app.pickNone();
        for (@min(app.here.anchor, row)..@max(app.here.anchor, row) + 1) |r| if (r < app.here.order.items.len) {
            app.item(r).picked = true;
        };
        app.here.cursor = row;
    }

    fn step(app: *App, to: isize, more: bool) void {
        const n: isize = @intCast(app.here.order.items.len);
        if (n == 0) return;
        const r: usize = @intCast(std.math.clamp(to, 0, n - 1));
        if (more and app.here.cursor != null and !app.oneOnly()) {
            app.pickTo(r);
            app.show(r);
        } else {
            app.bringPreview(r);
            app.pickOnly(r);
        }
    }

    fn oneOnly(app: *const App) bool {
        return if (app.choosing) |*c| c.one() else false;
    }

    fn deepest(app: *const App) f32 {
        return app.layout().deepest(app.here.order.items.len);
    }

    pub fn scrollTo(app: *App, to: f32, smooth: bool) void {
        app.here.target = std.math.clamp(to, 0, app.deepest());
        if (smooth) app.here.scroll.set(app.here.target, app.now, if (app.look.still) 0 else 130 * ms) else app.here.scroll.jump(app.here.target);
        app.dirty = true;
    }

    pub fn show(app: *App, row: usize) void {
        const l = app.layout();
        const r = l.item(row);
        const above = r.y - l.item(0).y;
        // The first row and the last bring the empty space beside them along.
        const below = if (row / l.across == (app.here.order.items.len - 1) / l.across) app.deepest() else r.bottom() - l.items.bottom();
        if (above < app.here.target) app.scrollTo(above, true) else if (below > app.here.target) app.scrollTo(below, true);
    }

    pub fn top(app: *const App) f32 {
        // On whole pixels: every row then moves by the same, and what was drawn can move along.
        return app.scale.snap(app.here.scroll.value(app.now)) / app.scale.factor();
    }

    fn rowAt(app: *const App, p: [2]f32) ?usize {
        const l = app.layout();
        if (app.barOf(&l)) |b| if (p[0] >= b.x) return null;
        return l.itemAt(p, app.top(), app.here.order.items.len);
    }

    /// Where the scroll bar is taken hold of, or null where everything fits.
    pub fn barOf(app: *const App, l: *const layout_mod.Layout) ?Rect {
        const all = l.tall(app.here.order.items.len);
        if (all <= l.items.h) return null;
        const track = l.items.h - 6;
        const h = @min(track, @max(28, track * l.items.h / all));
        return .{ .x = l.items.right() - 7, .y = l.items.y + 3 + (track - h) * @min(1, app.top() / (all - l.items.h)), .w = 7, .h = h };
    }

    // ── Doing ──

    pub fn say(app: *App, comptime f: []const u8, args: anytype, undo: bool) void {
        const s = std.fmt.bufPrint(&app.note, f, args) catch app.note[0..0];
        app.note_len = s.len;
        app.note_until = app.now + 6000 * ms;
        app.note_undo = undo;
        app.dirty = true;
    }

    pub fn do(app: *App, job: jobs.Job) void {
        app.worker.add(job) catch app.say("The computer ran out of memory", .{}, false);
        app.transfers.look(app.worker, app.now);
        app.dirty = true;
    }

    pub fn act(app: *App, a: Act) Want {
        if (app.inArchive()) switch (a) {
            .cut, .rename, .discard, .folder, .star, .pin => {
                app.say("Extract it first: nothing can be changed in an archive", .{}, false);
                return .nothing;
            },
            .copy_path, .details, .terminal => return .nothing,
            else => {},
        };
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
            .details => return if (app.told()) .details else .nothing,
            .cut => return if (app.picked() > 0 and !app.inTrash()) .cut else .nothing,
            .copy => return if (app.picked() > 0 and !app.inTrash()) .copy else .nothing,
            .paste => return .paste,
            .copy_path => return .copy_path,
            .rename => app.rename(),
            .folder => if (!app.isVirtual()) app.do(.{ .folder = .{ .in = app.pathZ() orelse return .nothing, .name = "New folder" } }),
            .discard => app.discard(),
            .restore => app.bringBack(),
            .erase => app.askErase(false),
            .empty => app.askErase(true),
            .star => |on| {
                var arena: std.heap.ArenaAllocator = .init(app.gpa);
                defer arena.deinit();
                for (app.pickedPaths(arena.allocator()) catch return .nothing) |p| app.extras.star(p, on);
                if (std.mem.eql(u8, app.here.listing.path, list.starred_path)) app.reloadAll();
            },
            .pin => |on| {
                var arena: std.heap.ArenaAllocator = .init(app.gpa);
                defer arena.deinit();
                if (app.picked() == 0) app.extras.pin(app.here.listing.path, on) else for (app.pickedPaths(arena.allocator()) catch return .nothing) |p| app.extras.pin(p, on);
                app.places_old = true;
            },
            .pin_place => |p| {
                app.extras.pin(p.path, p.on);
                app.places_old = true;
            },
            .reveal => {
                const i = app.looked() orelse return .nothing;
                const path = app.gpa.dupe(u8, i.full orelse return .nothing) catch return .nothing;
                defer app.gpa.free(path);
                app.go(fs.parentPath(path) orelse "/", .new);
                app.pickName(fs.baseName(path));
            },
            .hidden => {
                app.hidden = !app.hidden;
                app.readBeside();
                app.arrange();
                if (app.other()) |o| {
                    const hand = app.here;
                    app.here = o;
                    defer app.here = hand;
                    app.readBeside();
                    app.arrange();
                }
            },
            .sort => |k| {
                const s = if (app.here.sort_here) |*h| h else &app.here.sort;
                const back = s.key == k and !s.back;
                s.* = .{ .key = k, .back = back };
                if (app.here.sort_here == null) app.sort = s.*;
                app.arrange();
                if (app.here.cursor) |c| app.show(c);
            },
            .view => |v| {
                app.here.view = v;
                app.view = v;
                app.arrange();
                if (app.here.cursor) |c| app.show(c);
            },
            .go => |p| app.go(p, .new),
            .beside => |n| {
                const above = fs.parentPath(app.here.listing.path) orelse return .nothing;
                const path = (if (n == 0) app.gpa.dupeSentinel(u8, above, 0) else fs.joinPath(app.gpa, above, app.here.beside.?.names[n - 1])) catch return .nothing;
                defer app.gpa.free(path);
                if (n == 0 or !std.mem.eql(u8, path, app.here.listing.path)) app.go(path, .new);
            },
            .pick => |n| for (app.here.order.items, 0..) |o, r| if (o == n) app.pickOnly(r),
            .back => app.travel(&app.here.behind, .back),
            .forward => app.travel(&app.here.ahead, .forward),
            .up => app.up(),
            .panes => {
                const alone = app.panes() != .none;
                for (app.tabs.items[app.tab].sides) |side| if (side) |x| {
                    x.alone = alone;
                };
                app.arrange();
                app.showBeside();
                app.swapped = app.now;
                app.animate(115 * ms);
            },
            .preview => {
                const was = app.standing(null);
                const shown = app.previews and app.here.looking;
                app.previews = !shown;
                app.here.looking = !shown;
                app.putBack(was);
                app.swapped = app.now;
                app.animate(115 * ms);
            },
            .search => {
                const open_ = app.seeking();
                app.here.find.set(app.gpa, "", 0);
                app.here.kind = .any;
                if (open_) app.found();
                app.here.searching = !open_;
                // The caret is there now: a file picked before is safe from Delete.
                app.here.guessed = true;
            },
            .kind => |k| {
                app.here.kind = k;
                app.here.searching = true;
                app.found();
            },
            .split => app.toggleSplit(),
            .new_tab => app.openTab(app.here.listing.path, true),
            .tab => |n| app.showTab(n),
            .close_tab => |n| return app.closeTab(n),
            .old_tab => if (app.gone.pop()) |g| {
                defer g.free(app.gpa);
                app.openGone(g);
            } else if (app.old_tabs) return .old_tabs,
            .in_tab => |path| app.openTab(path, true),
            .in_tabs => {
                var arena: std.heap.ArenaAllocator = .init(app.gpa);
                defer arena.deinit();
                const paths = app.pickedPaths(arena.allocator()) catch return .nothing;
                for (paths) |path| app.openTab(path, paths.len == 1);
            },
            .across => |how| app.toOther(how == .move),
            .art, .openers => unreachable, // `mouse`, `choose`
            .more, .places, .sorting, .kinds, .filters, .fold => unreachable, // menus: `press`
            .close_peek => app.peek = false,
            .many_add => |t| if (app.many) |m| m.add(t),
            .many_replace => if (app.many) |m| m.swap(),
            .many_from => |by| if (app.many) |m| m.from(by),
            .many_go => app.renameMany(),
            .many_close => app.closeMany(),
            .hide_place => |own| {
                const name = for (app.places) |p| {
                    if (p.own == own) break p.name;
                } else "It";
                app.say("{s} is hidden. Right click at the side to show it again", .{name}, false);
                app.hidden_places.insert(own);
                app.places_old = true;
            },
            .show_places => {
                app.hidden_places = .empty;
                app.places_old = true;
            },
            // Once it is let go of (`mouse`).
            .win => {},
            .eject => |block| app.eject(block),
            .unlock_go => app.unlockIt(),
            .unlock_close => app.closeUnlock(),
            .extract => app.extract(),
            .compress => app.compress(),
            .undo => app.takeBack(),
            .transfers => app.transfers.open = !app.transfers.open,
            // Its line goes, and another one may come under the pointer: the second click of two was not for that.
            .stop => |id| if (app.now -| app.stopped_at > twice_ns) {
                app.stopped_at = app.now;
                app.worker.stop(id);
            },
            .pause => |id| app.worker.pause(id, true),
            .carry_on => |id| app.worker.pause(id, false),
            .hurry => |id| app.worker.hurry(id),
            .answer => |n| return app.answer(n),
        }
        return .nothing;
    }

    var path_buf: [linux.PATH_MAX]u8 = undefined;
    fn pathZ(app: *const App) ?[:0]const u8 {
        return std.fmt.bufPrintSentinel(&path_buf, "{s}", .{app.here.listing.path}, 0) catch null;
    }

    /// Where programs are started: this folder, or home where it isn't one on a disk.
    pub fn base(app: *const App) []const u8 {
        if (app.here.index) |x| return fs.parentPath(x.path) orelse "/";
        return if (app.isVirtual()) app.home else app.here.listing.path;
    }

    fn discard(app: *App) void {
        if (app.picked() == 0) return;
        if (app.inTrash()) return app.askErase(false);
        var arena: std.heap.ArenaAllocator = .init(app.gpa);
        defer arena.deinit();
        app.throwAway(app.pickedPaths(arena.allocator()) catch return);
    }
    /// Into the trash, or, where there is none, away for good once they said so.
    fn throwAway(app: *App, paths: jobs.Paths) void {
        if (paths.len == 0) return;
        if (!phones.on(paths[0])) return app.do(.{ .discard = paths });
        app.dropPending();
        var arena: std.heap.ArenaAllocator = .init(app.gpa);
        const mine = arena.allocator().alloc([:0]const u8, paths.len) catch return arena.deinit();
        for (mine, paths) |*o, p| o.* = arena.allocator().dupeSentinel(u8, p, 0) catch return arena.deinit();
        var ask: Ask = .{ .answers = &.{ "Delete", "Cancel" }, .about = .destroy };
        var name: [brief_most]u8 = undefined;
        const why = "Phones have no trash.";
        (if (paths.len == 1) ask.put("Delete {s} for good?", .{brief(&name, fs.baseName(paths[0]))}, why, .{}) else ask.put("Delete {d} things for good?", .{paths.len}, why, .{})) catch return arena.deinit();
        app.ask = ask;
        app.pending = .{ .arena = arena, .from = mine, .to = "", .move = false };
        app.dirty = true;
    }

    fn bringBack(app: *App) void {
        var arena: std.heap.ArenaAllocator = .init(app.gpa);
        defer arena.deinit();
        var backs: std.ArrayList(jobs.Job.Back) = .empty;
        for (app.here.listing.items) |i| if (i.picked and i.ref != null) backs.append(arena.allocator(), .{ .ref = i.ref.?, .path = i.from }) catch return;
        if (backs.items.len > 0) app.do(.{ .restore = backs.items });
    }

    fn askErase(app: *App, all: bool) void {
        const n = if (all) app.here.listing.items.len else app.picked();
        if (n == 0 or !app.inTrash()) return;
        var ask: Ask = .{ .answers = if (all) &.{ "Empty trash", "Cancel" } else &.{ "Delete", "Cancel" }, .about = if (all) .empty else .erase };
        var name: [brief_most]u8 = undefined;
        const one = for (app.here.listing.items) |*i| {
            if (all or i.picked) break i.shown;
        } else return;
        (if (all)
            if (n == 1) ask.put("Empty the trash?", .{}, "The one thing in it is deleted for good.", .{}) else ask.put("Empty the trash?", .{}, "All {d} things in it are deleted for good.", .{n})
        else if (n == 1)
            ask.put("Delete {s} for good?", .{brief(&name, one)}, "It can’t be brought back.", .{})
        else
            ask.put("Delete {d} things for good?", .{n}, "They can’t be brought back.", .{})) catch return;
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
                    app.send(p.from, p.to, p.move, if (n == 0) .both else .replace);
                };
                app.dropPending();
            },
            .erase, .empty => if (n == 0) {
                var arena: std.heap.ArenaAllocator = .init(app.gpa);
                defer arena.deinit();
                var refs: std.ArrayList(trash_mod.Ref) = .empty;
                for (app.here.listing.items) |i| if ((ask.about == .empty or i.picked) and i.ref != null) refs.append(arena.allocator(), i.ref.?) catch return .nothing;
                app.do(.{ .erase = refs.items });
            },
            .destroy => {
                if (app.pending) |p| if (n == 0) app.do(.{ .destroy = p.from });
                app.dropPending();
            },
            .over => if (n == 0) return .choose,
        }
        return .nothing;
    }

    // ── Choosing for another app ──

    /// Enter, a double click, or Open in the menu.
    fn open(app: *App) Want {
        // A folder is gone into, whatever is asked for.
        if (app.picked() == 1) for (app.here.listing.items) |*i| if (i.picked and (opens(i) or app.unpacks(i))) {
            app.enter(i);
            return .nothing;
        };
        if (app.inArchive()) {
            app.lookInside();
            return .nothing;
        }
        const c = &(app.choosing orelse return .open);
        if (c.wantsFolder()) return .nothing;
        return app.accept();
    }

    /// The second click of two, at `p`.
    fn openAt(app: *App, p: [2]f32) Want {
        if (app.looked()) |i| if (opens(i) or app.unpacks(i)) {
            app.went = .{ .at = p, .when = app.now };
        };
        return app.open();
    }

    /// Whether `i` can be gone into here: a folder, but not one in the trash.
    fn opens(i: *const list.Item) bool {
        return i.folder and i.ref == null;
    }

    /// Whether `i` is an archive that can be gone into: one on a disk that is quick to read, and not for another app,
    /// which wants the file.
    fn unpacks(app: *const App, i: *const list.Item) bool {
        return !i.folder and i.ref == null and app.choosing == null and !app.here.slow and app.here.index == null and archive.sortOf(i.kind) != .no;
    }

    fn enter(app: *App, i: *const list.Item) void {
        const path = app.pathOf(app.gpa, i) catch return;
        defer app.gpa.free(path);
        app.go(path, .new);
    }

    /// The button: whether what is chosen can be handed over.
    fn accept(app: *App) Want {
        const c = &(app.choosing orelse return .nothing);
        if (app.inTrash()) {
            app.say("Not in the trash", .{}, false);
            return .nothing;
        }
        // Recent and starred have files to hand over, but are no folder themselves.
        if (app.isVirtual() and (c.kind == .save or c.wantsFolder() and app.picked() == 0)) {
            app.say("Open a folder first", .{}, false);
            return .nothing;
        }
        if (c.wantsFolder()) return .choose;
        if (c.kind != .save) {
            if (app.picked() == 0) return .nothing;
            for (app.here.listing.items) |i| if (i.picked and i.folder) return app.open();
            return .choose;
        }
        const name = std.mem.trim(u8, c.name.text(), " ");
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
        const path = fs.joinPath(app.gpa, app.here.listing.path, name) catch return .nothing;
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
        const here: []const [:0]const u8 = try a.dupe([:0]const u8, &.{if (c.kind == .save) try fs.joinPath(a, app.here.listing.path, std.mem.trim(u8, c.name.text(), " ")) else try a.dupeSentinel(u8, app.here.listing.path, 0)});
        if (c.kind == .save) return here;
        const paths = try app.pickedPaths(a);
        return if (paths.len == 0 and c.wantsFolder()) here else paths;
    }

    /// Brings files from the clipboard into the folder `into`, the one shown when it was asked for.
    pub fn bring(app: *App, into: []const u8, paths: jobs.Paths, move: bool) void {
        if (paths.len == 0 or list.isVirtual(into) or !app.extras.slow(into) and archive.split(app.types, into) != null) return;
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
            app.send(from, to, move, .both);
            return arena.deinit();
        }
        var ask: Ask = .{ .answers = &.{ "Keep both", "Replace", "Cancel" }, .about = .clash };
        // "here" only while that is the folder they see.
        const seen = std.mem.eql(u8, into, app.here.listing.path);
        const in = if (seen) "" else "in ";
        const where = if (seen) "here" else app.called(into);
        const s = (if (clashes == 1) std.fmt.bufPrint(&ask.words, "{s} is already {s}{s}", .{ short(one), in, where }) else std.fmt.bufPrint(&ask.words, "{d} of these are already {s}{s}", .{ clashes, in, where })) catch return arena.deinit();
        ask.len = s.len;
        app.ask = ask;
        app.pending = .{ .arena = arena, .from = from, .to = to, .move = move };
        app.dirty = true;
    }

    /// Has files copied or moved; those in an archive come out of it.
    fn send(app: *App, from: jobs.Paths, to: [:0]const u8, move: bool, clash: jobs.Clash) void {
        if (from.len > 0 and !app.extras.slow(from[0])) if (archive.split(app.types, from[0])) |s| if (s.in.len > 0) return app.unpack(s.file, from, to, clash, false);
        const t: jobs.Job.Transfer = .{ .from = from, .to = to, .clash = clash };
        app.do(if (move) .{ .move = t } else .{ .copy = t });
    }

    // ── Archives ──

    /// Takes `paths`, all in the archive `file`, out to the folder `to`; without any, everything.
    fn unpack(app: *App, file: []const u8, paths: jobs.Paths, to: [:0]const u8, clash: jobs.Clash, look: bool) void {
        var arena: std.heap.ArenaAllocator = .init(app.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        var picks: std.ArrayList([:0]const u8) = .empty;
        for (paths) |p| if (fs.isIn(p, file) and p.len > file.len + 1) picks.append(a, p[file.len + 1 ..]) catch return;
        if (paths.len > 0 and picks.items.len == 0) return;
        app.do(.{ .extract = .{
            .from = a.dupeSentinel(u8, file, 0) catch return,
            .sort = archive.sortOf(app.types.of(fs.baseName(file))),
            .picks = picks.items,
            .bytes = if (picks.items.len == 0) null else if (app.known_(file)) |x| x.weigh(@ptrCast(picks.items)) else null,
            .to = to,
            .clash = clash,
            .look = look,
        } });
    }
    /// The button and the menu: out of the archive that is shown, or the ones picked, each to the folder it is in.
    fn extract(app: *App) void {
        var arena: std.heap.ArenaAllocator = .init(app.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const paths = app.pickedPaths(a) catch return;
        const x = app.here.index orelse {
            for (app.here.order.items) |o| {
                const i = &app.here.listing.items[o];
                if (!i.picked or !app.unpacks(i)) continue;
                const path = app.pathOf(a, i) catch return;
                app.unpack(path, &.{}, a.dupeSentinel(u8, fs.parentPath(path) orelse continue, 0) catch return, .both, false);
            }
            return;
        };
        const to = a.dupeSentinel(u8, app.outside(x.path), 0) catch return;
        // As when they are brought there: they are asked about names that are taken.
        if (paths.len > 0) return app.bring(to, paths, false);
        app.unpack(x.path, &.{}, to, .both, false);
    }
    /// Where what is in the archive `file` goes: beside it. One that came out of another archive lies in the cache, where
    /// nobody would find it again.
    fn outside(app: *const App, file: []const u8) []const u8 {
        if (jobs.cache(app.worker.env)) |c| if (fs.isIn(file, c.slice())) return for (app.ownPlaces()) |p| {
            if (p.own == .downloads) break p.path;
        } else app.home;
        return fs.parentPath(file) orelse "/";
    }
    /// The files picked in the archive are taken out for their programs to open.
    fn lookInside(app: *App) void {
        var arena: std.heap.ArenaAllocator = .init(app.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        var files: std.ArrayList([:0]const u8) = .empty;
        for (app.here.order.items) |o| {
            const i = &app.here.listing.items[o];
            if (i.picked and !i.folder) files.append(a, app.pathOf(a, i) catch return) catch return;
        }
        if (files.items.len > 20) return app.say("Extract them to open so many", .{}, false);
        if (files.items.len > 0) app.unpack(app.here.index.?.path, files.items, "", .both, true);
    }
    fn compress(app: *App) void {
        if (!app.packable()) return;
        var arena: std.heap.ArenaAllocator = .init(app.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const paths = app.pickedPaths(a) catch return;
        const one = if (app.looked()) |i| (if (i.folder) i.name else i.name[0..fs.stemEnd(i.name)]) else "Archive";
        // Its ending may leave no room for so long a name.
        const name = a.print("{s}.zip", .{if (one.len > 250) "Archive" else one}) catch return;
        app.do(.{ .pack = .{ .from = paths, .to = a.dupeSentinel(u8, app.here.listing.path, 0) catch return, .name = name } });
    }
    /// Whether a zip file of what is picked can be made here.
    fn packable(app: *const App) bool {
        return app.picked() > 0 and !app.isVirtual() and !app.here.slow and app.choosing == null;
    }
    /// An archive has a password: it is asked for, or asked for once more.
    fn seal(app: *App, r: jobs.Result) void {
        var mine = r;
        const name = fs.baseName(r.locked.?.from);
        if (app.covered() or app.ask != null or app.choosing != null) {
            var buf: [brief_most]u8 = undefined;
            app.say("{s} needs a password", .{brief(&buf, name)}, false);
            return mine.deinit();
        }
        app.closeMenu();
        app.unlock = Unlock.create(app.gpa, r.locked.?.from, name) catch {
            app.say("The computer ran out of memory", .{}, false);
            return mine.deinit();
        };
        if (r.wrong) app.unlock.?.state = .wrong;
        app.sealed = mine;
        app.dirty = true;
    }

    fn takeBack(app: *App) void {
        app.again(&app.undo, false);
    }
    fn again(app: *App, from: *std.ArrayList(Kept), redo: bool) void {
        // Another one may be under way that this would have to come after.
        app.transfers.look(app.worker, app.now);
        for (app.transfers.jobsNow()) |*j| if (!j.bytes()) return;
        var k = from.pop() orelse return app.say("{s}", .{@as([]const u8, if (redo) "Nothing to do again" else "Nothing to undo")}, false);
        defer k.r.deinit();
        app.note_len = 0;
        app.do(.{ .undo = .{ .steps = k.r.steps, .again = redo } });
    }

    /// Takes in what the thread has finished. Call it when it wakes us.
    pub fn finished(app: *App) void {
        defer app.transfers.look(app.worker, app.now);
        while (app.worker.take()) |r_in| {
            var r = r_in;
            if (r.kind == .mount or r.kind == .eject) {
                app.driven(&r);
                r.deinit();
                continue;
            }
            if (r.locked != null) {
                app.seal(r);
                continue;
            }
            app.tell(&r);
            if (r.look) {
                for (r.places) |p| app.looks.append(app.gpa, app.gpa.dupeSentinel(u8, p, 0) catch continue) catch {};
                r.deinit();
                continue;
            }
            if (r.unsure) {
                // Nothing happened. It stays the next to undo, or to do again.
                app.keep(if (r.again) &app.redo else &app.undo, r);
                app.reloadAll();
                continue;
            }
            for (r.steps) |s| if (s == .moved) {
                app.extras.moved(s.moved.from, s.moved.to);
                for (app.tabs.items) |t| for (t.sides) |side| if (side) |p| if (p.search) |x| {
                    _ = x.moved(s.moved.from, s.moved.to);
                };
                app.places_old = true;
            };
            for ([_]*std.ArrayList(Kept){ &app.undo, &app.redo }) |l| for (l.items) |*k| jobs.Step.follow(k.r.steps, r.steps);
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
            app.reloadAll();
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

    /// What the folder `path` is called on the screen.
    pub fn called(app: *const App, path: []const u8) []const u8 {
        for ([_][]const places_mod.Place{ app.places, app.known }) |all| for (all) |p| if (std.mem.eql(u8, p.path, path)) return p.name;
        return short(fs.baseName(path));
    }

    fn tell(app: *App, r: *const jobs.Result) void {
        var name: [brief_most]u8 = undefined;
        if (r.trouble.count > 0) {
            const what = switch (r.kind) {
                .copy => "copy",
                .move => "move",
                .discard => "throw away",
                .restore => "restore",
                .erase, .destroy => "delete",
                .rename, .rename_many => "rename",
                .folder => "make",
                .undo => "undo",
                .mount => "open",
                .eject => "eject",
                .extract => "extract",
                .pack => "compress",
            };
            if (r.trouble.count == 1) return app.say("Couldn't {s} {s}: {s}", .{ what, brief(&name, r.trouble.name()), fs.say(r.trouble.err) }, r.steps.len > 0);
            return app.say("Couldn't {s} {s} and {d} more: {s}", .{ what, brief(&name, r.trouble.name()), r.trouble.count - 1, fs.say(r.trouble.err) }, r.steps.len > 0);
        }
        if (r.unsure) {
            const n = brief(&name, r.name);
            return if (r.again) app.say("{s} is another item now. Ctrl+Y does it again anyway", .{n}, false) else app.say("{s} is another item now. Undo anyway?", .{n}, true);
        }
        if (r.stopped) return app.say("Stopped", .{}, r.steps.len > 0);
        // The folder they are all in now.
        const into: ?[]const u8 = for (r.places, 0..) |p, n| {
            const in = fs.parentPath(p) orelse break null;
            if (!std.mem.eql(u8, in, fs.parentPath(r.places[0]).?)) break null;
            if (n + 1 == r.places.len) break in;
        } else null;
        switch (r.kind) {
            .discard => if (r.worked == 1) app.say("{s} is in the trash", .{brief(&name, r.name)}, true) else app.say("{d} things are in the trash", .{r.worked}, true),
            // To where they were, or where they were dragged to.
            .restore => if (r.worked == 1) app.say("{s} is back in {s}", .{ brief(&name, r.name), app.called(into orelse return) }, true) else if (into) |in| app.say("{d} things are back in {s}", .{ r.worked, app.called(in) }, true) else app.say("{d} things are back where they were", .{r.worked}, true),
            // Only what went somewhere they don't see needs a word.
            .copy, .move, .extract => if (into) |in| if (!std.mem.eql(u8, in, app.here.listing.path) and (app.other() == null or !std.mem.eql(u8, in, app.other().?.listing.path))) {
                const verb = switch (r.kind) {
                    .copy => "Copied",
                    .move => "Moved",
                    else => "Extracted",
                };
                if (r.worked == 1) app.say("{s} {s} to {s}", .{ verb, brief(&name, r.name), app.called(in) }, r.steps.len > 0) else app.say("{s} {d} things to {s}", .{ verb, r.worked, app.called(in) }, r.steps.len > 0);
            },
            .rename_many => if (r.worked == 1) app.say("{s} has a new name", .{brief(&name, r.name)}, true) else app.say("{d} things have new names", .{r.worked}, true),
            .undo => app.say("{s}", .{@as([]const u8, if (r.again) "Done again" else "Undone")}, false),
            else => {},
        }
    }

    /// Picks what a job brought, when it is in this folder.
    fn pickComing(app: *App) void {
        const c = app.coming orelse return;
        // It may be at the other side, which is read first.
        if (!app.inHand()) for (c.paths) |p| {
            if (app.rowAtPath(p) != null) break;
        } else return;
        var first: ?usize = null;
        for (c.paths) |p| if (app.rowAtPath(p)) |r| {
            if (first == null) {
                app.pickNone();
                first = r;
            }
            app.item(r).picked = true;
        };
        const edit = c.edit;
        app.dropComing();
        if (first) |r| {
            app.here.cursor = r;
            app.here.anchor = r;
            app.show(r);
            if (edit) app.rename();
        }
    }

    fn rowAtPath(app: *const App, path: []const u8) ?usize {
        for (app.here.order.items, 0..) |o, r| if (app.isAt(&app.here.listing.items[o], path)) return r;
        return null;
    }
    fn isAt(app: *const App, i: *const list.Item, path: []const u8) bool {
        if (i.full) |f| return std.mem.eql(u8, f, path);
        return i.ref == null and std.mem.eql(u8, i.name, fs.baseName(path)) and std.mem.eql(u8, fs.parentPath(path) orelse "", app.here.listing.path);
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
        const paths = app.pickedPaths(arena.allocator()) catch return arena.deinit();
        app.cut = .{ .arena = arena, .paths = paths };
    }
    pub fn isCut(app: *const App, i: *const list.Item) bool {
        const c = app.cut orelse return false;
        for (c.paths) |p| if (app.isAt(i, p)) return true;
        return false;
    }

    // ── Typing names ──

    fn rename(app: *App) void {
        if (app.picked() > 1) return app.openMany();
        const c = app.here.cursor orelse return;
        if (app.inTrash() or c >= app.here.order.items.len or app.picked() != 1 or !app.item(c).picked) return;
        const i = app.item(c);
        if (!std.unicode.utf8ValidateSlice(i.name)) return app.say("That name has signs in it I can't type", .{}, false);
        app.editing = .name;
        app.field.set(app.gpa, i.name, if (i.folder) i.name.len else fs.stemEnd(i.name));
        app.dirty = true;
    }

    pub fn asksOnCard(app: *const App) bool {
        return if (app.ask) |*a| a.onCard() else false;
    }

    /// Whether a card lies over the window, and nothing under it can be reached.
    pub fn covered(app: *const App) bool {
        return app.peek or app.many != null or app.unlock != null or app.asksOnCard();
    }

    // ── Drives ──

    fn driveOf(app: *const App, block: []const u8) ?*const drives.Drive {
        for (app.places) |*p| if (p.drive) |*d| if (std.mem.eql(u8, d.block, block)) return d;
        return null;
    }
    /// Whether drive `block` is just being opened or let go of.
    pub fn driving(app: *const App, block: []const u8) bool {
        for (app.transfers.jobsNow()) |*j| if (std.mem.eql(u8, j.drive.text(), block)) return true;
        return false;
    }
    fn openDrive(app: *App, address: []const u8) void {
        const d = app.driveOf(drives.blockOf(address)) orelse return;
        if (app.driving(d.block)) return;
        if (!d.locked) return app.mount(d, null);
        app.closeMenu();
        app.closeUnlock();
        app.unlock = Unlock.create(app.gpa, d.block, d.name) catch return app.say("The computer ran out of memory", .{}, false);
        app.dirty = true;
    }
    fn mount(app: *App, d: *const drives.Drive, password: ?[]const u8) void {
        app.gpa.free(app.waiting_at);
        app.waiting_at = app.gpa.dupe(u8, app.here.listing.path) catch "";
        app.do(.{ .mount = .{ .block = d.block, .name = d.name, .password = password } });
    }
    fn eject(app: *App, block: []const u8) void {
        const d = app.driveOf(block) orelse return;
        const path = d.path orelse return;
        if (app.driving(block)) return;
        // Our own searches would keep it busy.
        const hand = app.here;
        for (app.tabs.items) |t| for (t.sides) |side| if (side) |p| if (p.search != null and fs.isIn(p.listing.path, path)) {
            app.here = p;
            app.endSearch();
            app.arrange();
        };
        app.here = hand;
        app.note_len = 0;
        app.do(.{ .eject = .{ .block = d.block, .name = d.name, .path = path } });
    }
    fn unlockIt(app: *App) void {
        const u = app.unlock orelse return;
        if (u.state == .opening or u.len == 0) return;
        if (app.sealed) |*s| {
            var again_ = s.locked.?;
            again_.password = u.text();
            app.do(.{ .extract = again_ });
            // It comes back should it be wrong: what is in there may take long.
            return app.closeUnlock();
        }
        const d = app.driveOf(u.block) orelse return app.closeUnlock();
        u.state = .opening;
        app.mount(d, u.text());
    }
    pub fn closeUnlock(app: *App) void {
        const u = app.unlock orelse return;
        app.unlock = null;
        if (app.sealed) |*s| s.deinit();
        app.sealed = null;
        app.closed +%= 1;
        app.dirty = true;
        u.destroy();
    }
    fn unlockKey(app: *App, u: *Unlock, e: *const input.KeyEvent) Want {
        app.dirty = true;
        switch (e.key) {
            .escape => app.closeUnlock(),
            .enter, .kp_enter => if (e.state != .repeated) app.unlockIt(),
            .backspace => if (e.mods.ctrl) u.clear() else u.back(),
            else => if (e.mods.ctrl and !e.mods.alt) {
                if (e.isKey(.v)) return .paste;
            } else u.add(e.text()),
        }
        return .nothing;
    }
    /// The drive they asked for is open at `path`. They may have gone on meanwhile: then they stay where they are.
    fn goneIn(app: *App, path: []const u8, name: []const u8) void {
        if (!app.covered() and std.mem.eql(u8, app.waiting_at, app.here.listing.path)) app.go(path, .new) else app.say("{s} is open now", .{name}, false);
    }
    /// A drive was opened or let go of, or wasn't.
    fn driven(app: *App, r: *const jobs.Result) void {
        app.places_old = true;
        app.dirty = true;
        const phone = phones.isPhone(r.block);
        if (phone) app.phones_old = true;
        const asked = if (app.unlock) |u| std.mem.eql(u8, u.block, r.block) else false;
        var buf: [brief_most]u8 = undefined;
        const name = brief(&buf, r.name);
        const why = r.why orelse {
            if (r.worked == 0) return; // stopped before its turn came
            if (r.kind == .eject) {
                app.reloadAll();
                return if (phone) app.say("{s} can be unplugged now", .{name}, false) else if (r.out.leaves) app.say("{s} can be taken out now", .{name}, false) else app.say("{s} is closed", .{name}, false);
            }
            if (asked) app.closeUnlock();
            if (!phone) return app.goneIn(r.places[0], name);
            app.gpa.free(app.entering);
            app.entering = app.gpa.dupe(u8, r.block) catch "";
            return;
        };
        if (asked) {
            if (why == .password) {
                app.unlock.?.clear();
                app.unlock.?.state = .wrong;
                return;
            }
            app.closeUnlock();
        }
        const verb: []const u8 = if (r.kind == .mount) "open" else "eject";
        switch (why) {
            .given_up => {},
            .busy => if (r.out.who.len > 0) app.say("Couldn't eject {s}: {s} still uses it", .{ name, r.out.who }, false) else app.say("Couldn't {s} {s}: something still uses it", .{ verb, name }, false),
            .denied => app.say("Couldn't {s} {s}: you don't have permission", .{ verb, name }, false),
            .password => app.say("Couldn't open {s}: the password is wrong", .{name}, false),
            .gone => app.say("{s} isn't there any more", .{name}, false),
            .phone => if (r.kind == .mount) app.say("Couldn't open {s}: unlock it, and choose File transfer on it", .{name}, false) else app.say("Couldn't eject {s}: something still uses it", .{name}, false),
            .service => app.say("Couldn't {s} {s}: {s} isn't there", .{ verb, name, @as([]const u8, if (phone) "what reads phones (gvfs-mtp)" else "the disk service (udisks2)") }, false),
            .unreadable => if (r.kind == .mount) app.say("Couldn't open {s}: Linux can't read it", .{name}, false) else app.say("Couldn't eject {s}: the disk service gave up", .{name}, false),
        }
    }
    fn openMany(app: *App) void {
        if (app.inTrash() or app.many != null) return;
        var arena: std.heap.ArenaAllocator = .init(app.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        var picks: std.ArrayList(*const list.Item) = .empty;
        const paths = app.pickedPaths(a) catch return;
        for (app.here.order.items) |o| if (app.here.listing.items[o].picked) picks.append(a, &app.here.listing.items[o]) catch return;
        app.closeMenu();
        app.peek = false;
        app.many = Renames.create(app.gpa, picks.items, paths) catch return app.say("The computer ran out of memory", .{}, false);
        app.dirty = true;
    }
    pub fn closeMany(app: *App) void {
        const m = app.many orelse return;
        app.many = null;
        app.closed +%= 1;
        app.dirty = true;
        m.destroy();
    }
    fn renameMany(app: *App) void {
        const m = app.many orelse return;
        if (!m.ready()) return;
        var new: std.ArrayList(jobs.Job.New) = .empty;
        defer new.deinit(app.gpa);
        for (m.rows) |*row| if (row.fate == .free) new.append(app.gpa, .{ .path = row.path, .name = row.new }) catch return app.say("The computer ran out of memory", .{}, false);
        app.do(.{ .rename_many = new.items });
        app.closeMany();
        app.closeUnlock();
    }
    fn manyKey(app: *App, m: *Renames, e: *const input.KeyEvent) Want {
        const held = e.state == .repeated;
        switch (e.key) {
            .escape => app.closeMany(),
            .enter, .kp_enter => if (!held) app.renameMany(),
            .tab => if (m.how == .replace) {
                m.second = !m.second;
                m.hand().pickAll();
            },
            .up, .down => app.wheelMany(m, if (e.key == .up) -draw_mod.many_row else draw_mod.many_row),
            .page_up, .page_down => app.wheelMany(m, @as(f32, if (e.key == .page_up) -8 else 8) * draw_mod.many_row),
            else => {
                const s = m.hand().picked();
                if (e.mods.ctrl and !e.mods.alt) {
                    if (e.isKey(.v)) return .paste;
                    if (e.isKey(.c) and s.len > 0) return .copy_text;
                    if (e.isKey(.x) and s.len > 0) return .cut_text;
                }
                const was = m.hand().changes;
                if (fieldKey(m.hand(), app.gpa, e) and m.hand().changes != was) m.work();
            },
        }
        return .nothing;
    }
    fn wheelMany(app: *App, m: *Renames, by: f32) void {
        m.top = std.math.clamp(m.top + by, 0, draw_mod.manyDeepest(app));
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
        const words = std.mem.trim(u8, app.field.text(), " ");
        switch (what) {
            .name => {
                const c = app.here.cursor orelse return;
                if (c >= app.here.order.items.len or words.len == 0 or std.mem.eql(u8, words, app.item(c).name)) return;
                const path = app.pathOf(app.gpa, app.item(c)) catch return;
                defer app.gpa.free(path);
                app.do(.{ .rename = .{ .path = path, .name = words } });
            },
            .path => {
                if (words.len == 0) return;
                var buf: [linux.PATH_MAX]u8 = undefined;
                const full = (if (words[0] == '~') std.fmt.bufPrint(&buf, "{s}{s}", .{ app.home, words[1..] }) else if (words[0] == '/') std.fmt.bufPrint(&buf, "{s}", .{words}) else std.fmt.bufPrint(&buf, "{s}/{s}", .{ app.base(), words })) catch return;
                const clean = std.fs.path.resolvePosix(app.gpa, &.{full}) catch return;
                defer app.gpa.free(clean);
                app.go(clean, .new);
            },
            .no => {},
        }
    }

    /// Where `pasteText` would put it now.
    pub fn spot(app: *const App) Spot {
        if (app.unlock != null) return .{ .what = .password, .opened = app.closed };
        if (app.many != null) return .{ .what = .many, .opened = app.closed };
        if (app.editing != .no) return .{ .what = .field, .opened = app.closed };
        return .{ .what = if (app.choosing != null and app.choosing.?.typing) .name else .find };
    }

    /// Text from the clipboard.
    pub fn pasteText(app: *App, s: []const u8) void {
        app.dirty = true;
        // As it is: a password may begin with a space.
        if (app.unlock) |u| return u.add(std.mem.trimEnd(u8, s, "\r\n"));
        const one = std.mem.sliceTo(std.mem.trim(u8, s, " \r\n\t"), '\n');
        switch (app.spot().what) {
            .field => app.field.paste(app.gpa, one),
            .name => app.choosing.?.name.paste(app.gpa, one),
            .find => if (one.len > 0) app.seek(one),
            .many => {
                app.many.?.hand().paste(app.gpa, one);
                app.many.?.work();
            },
            .password => {},
        }
    }

    /// Whether the search field shows.
    pub fn seeking(app: *const App) bool {
        return app.here.searching or app.here.find.text().len > 0;
    }
    /// The search is being typed, and nothing it found has been chosen yet: the keys are the text's.
    fn typingFind(app: *const App) bool {
        return app.here.guessed and app.seeking();
    }
    pub fn seek(app: *App, s: []const u8) void {
        app.here.find.paste(app.gpa, s);
        app.found();
    }
    /// Gives the search a key. False: it means something else.
    fn findKey(app: *App, e: *const input.KeyEvent) bool {
        const was = app.here.find.changes;
        if (!fieldKey(&app.here.find, app.gpa, e)) return false;
        // Only another text finds other files: the caret may move without anything else moving.
        if (app.here.find.changes != was) app.retyped();
        return true;
    }
    fn retyped(app: *App) void {
        // Emptied, it stays open: the next Ctrl+Z is still the text's, not the files'.
        app.here.searching = true;
        app.found();
    }
    /// The words selected in the field that has the keys, for the clipboard.
    pub fn pickedText(app: *const App) []const u8 {
        return if (app.many) |m| m.hand().picked() else app.here.find.picked();
    }
    /// Takes away the words of the search that `cut_text` asked to have copied.
    pub fn cutText(app: *App) void {
        if (app.many) |m| {
            m.hand().erase(app.gpa, .back, .letter);
            return m.work();
        }
        app.here.find.erase(app.gpa, .back, .letter);
        app.retyped();
    }
    fn found(app: *App) void {
        app.here.target = 0;
        app.pickNone();
        app.searchBelow();
        app.arrange();
        app.here.cursor = null;
        if (app.here.find.text().len > 0 and app.here.order.items.len > 0) app.pickOnly(0);
        app.here.guessed = true;
        app.point();
    }

    pub fn key(app: *App, e: *const input.KeyEvent, now: u64) Want {
        app.now = now;
        app.mods = e.mods;
        defer app.catchUp();
        if (app.drag != null) {
            // Ctrl may have changed what letting go does.
            app.dirty = true;
            if (e.down() and e.key == .escape) app.letGo();
            return .nothing;
        }
        if (!e.down()) return .nothing;
        if (app.lift != null) {
            if (e.key == .escape) app.lift = null;
            app.dirty = true;
            return .nothing;
        }
        app.hush();
        const held = e.state == .repeated;
        app.dirty = true;
        if (app.menu) |*m| {
            if (m.beside) |*b| if (b.hover) |h| {
                const n = m.openers.len;
                switch (e.key) {
                    .escape, .left => m.beside = null,
                    .down, .tab => b.hover = (h + 1) % n,
                    .up => b.hover = (h + n - 1) % n,
                    .enter, .kp_enter, .space => if (!held) return app.chooseBeside(h),
                    else => {},
                }
                return .nothing;
            };
            if (e.key == .right) if (m.hover) |h| if (m.lines[h].act == .openers) return app.choose(h);
            switch (e.key) {
                .escape => app.closeMenu(),
                .down, .up, .tab => {
                    const n = m.lines.len;
                    const back = e.key == .up or e.key == .tab and e.mods.shift;
                    m.beside = null;
                    m.hover = if (m.hover) |h| (h + (if (back) n - 1 else 1)) % n else if (back) n - 1 else 0;
                },
                .enter, .kp_enter, .space => if (m.hover) |h| return app.choose(h),
                else => {},
            }
            app.showLine();
            return .nothing;
        }
        if (app.unlock) |u| return app.unlockKey(u, e);
        if (app.many) |m| return app.manyKey(m, e);
        if (app.editing != .no) {
            switch (e.key) {
                .escape => app.stopEditing(),
                .enter, .kp_enter => app.typed(),
                else => if (e.mods.ctrl and e.isKey(.v)) return .paste else {
                    _ = fieldKey(&app.field, app.gpa, e);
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
        if (app.peek) {
            switch (e.key) {
                .escape => app.peek = false,
                .space => if (!held) {
                    app.peek = false;
                },
                .enter, .kp_enter => if (!held) {
                    app.peek = false;
                    return app.open();
                },
                else => _ = app.arrow(e, true),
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
            if (c.typing and (fieldKey(&c.name, app.gpa, e) or !e.mods.ctrl)) return .nothing;
        } else if (c.kind == .save and e.key == .tab) {
            c.typing = true;
            return .nothing;
        };
        // An empty box has no use for these two: they look closer, and close it.
        const spare = app.here.find.text().len == 0 and (e.key == .backspace or std.mem.eql(u8, e.text(), " "));
        if (app.typingFind() and !spare) {
            const len = app.here.find.text().len;
            if (app.findKey(e)) {
                if (e.key == .delete and !held and len == app.here.find.text().len and app.picked() > 0) app.say("Click a file or press Down to choose it first", .{}, false);
                return .nothing;
            }
            if (e.mods.ctrl and !e.mods.alt and !e.mods.shift and app.here.find.picked().len > 0) {
                if (e.isKey(.c)) return .copy_text;
                if (e.isKey(.x)) return .cut_text;
            }
        }
        if (e.mods.ctrl and !e.mods.alt) {
            if (held and !e.isKey(.z)) return .nothing;
            if (e.isKey(.c)) return if (e.mods.shift) .copy_path else app.act(.copy);
            if (e.isKey(.x)) return app.act(.cut);
            if (e.isKey(.v)) return .paste;
            if (e.isKey(.a)) {
                if (app.oneOnly() or app.typingFind()) return .nothing;
                for (app.here.order.items) |o| app.here.listing.items[o].picked = true;
                return .nothing;
            }
            if (e.isKey(.z)) {
                if (e.mods.shift) app.again(&app.redo, true) else app.takeBack();
            } else if (e.isKey(.y)) app.again(&app.redo, true) else if (e.isKey(.h)) _ = app.act(.hidden) else if (e.isKey(.n)) return if (e.mods.shift) app.act(.folder) else .window else if (e.isKey(.l)) {
                app.editing = .path;
                app.field.set(app.gpa, if (list.isVirtual(app.here.listing.path)) "" else app.here.listing.path, std.math.maxInt(usize));
            } else if (e.isKey(.f)) {
                if (!app.seeking()) return app.act(.search);
                app.here.guessed = true;
            } else if (e.isKey(.digit_1) or e.isKey(.digit_2)) {
                // Beside the folder above there are only names, whatever the view.
                if (app.panes() != .columns) return app.act(.{ .view = if (e.isKey(.digit_1)) .list else .grid });
            } else if (e.isKey(.q)) return .close else if (e.isKey(.w)) return app.closeTab(app.tab) else if (e.isKey(.t)) {
                return if (!app.several()) .nothing else app.act(if (e.mods.shift) .old_tab else .new_tab);
            } else if (e.key == .tab or e.key == .page_down or e.key == .page_up) {
                const n = app.tabs.items.len;
                app.showTab((app.tab + (if (e.key == .page_up or e.key == .tab and e.mods.shift) n - 1 else 1)) % n);
            } else if (e.key == .enter or e.key == .kp_enter) {
                if (app.several() and app.foldersOnly() and !app.inTrash()) return app.act(.in_tabs);
            } else if (e.isKey(.r)) app.reloadAll();
            return .nothing;
        }
        if (e.mods.alt) {
            switch (e.key) {
                .left => app.travel(&app.here.behind, .back),
                .right => app.travel(&app.here.ahead, .forward),
                .up => app.up(),
                .down => return app.open(),
                .enter, .kp_enter => return if (held) .nothing else app.act(.details),
                else => for ([_]input.Key{ .digit_1, .digit_2, .digit_3, .digit_4, .digit_5, .digit_6, .digit_7, .digit_8, .digit_9 }, 0..) |k, n| if (e.isKey(k)) app.showTab(n),
            }
            return .nothing;
        }
        if (e.mods.super) return .nothing;
        if (app.arrow(e, false)) return .nothing;
        switch (e.key) {
            .enter, .kp_enter => if (!held) return if (app.choosing != null and app.picked() == 0) app.accept() else app.open(),
            .f2 => return app.act(.rename),
            .f3 => if (!held) app.toggleSplit(),
            .tab => if (!held) app.turn(),
            .f5 => app.reloadAll(),
            .f9 => if (!held) return app.act(.panes),
            .f11 => if (!held and app.panes() == .places and app.other() == null) return app.act(.preview),
            // Up and down in a list; in a grid these two only move.
            .left => if (!held) app.up(),
            .right => if (!held) if (app.looked()) |i| if (opens(i) or app.unpacks(i)) app.enter(i),
            .delete => if (!held) return app.act(.discard),
            .backspace => if (app.here.find.text().len > 0) {
                _ = app.findKey(e);
            } else if (app.here.searching) {
                app.here.searching = false;
            } else if (!held) app.up(),
            .escape => if (app.transfers.open) {
                app.transfers.open = false;
            } else if (app.note_len > 0) {
                app.note_len = 0;
            } else if (app.seeking()) {
                _ = app.act(.search);
            } else if (app.picked() > 0) {
                app.pickNone();
                app.here.cursor = null;
                // One key too many doesn't cost them their tabs.
            } else if (!held and app.tabs.items.len == 1 and app.tabs.items[0].other() == null) return .close,
            else => {
                const s = e.text();
                if (s.len == 0) return .nothing;
                // A space belongs to what is being looked for, or else asks to look closer.
                if (s[0] == ' ' and app.here.find.text().len == 0) app.peek = !held and app.looked() != null else _ = app.findKey(e);
            },
        }
        return .nothing;
    }

    /// Moves to another item, if `e` is a key for that. `all`: left and right move in a list too.
    fn arrow(app: *App, e: *const input.KeyEvent, all: bool) bool {
        const l = app.layout();
        const n: isize = @intCast(app.here.order.items.len);
        const c: isize = if (app.here.cursor) |x| @intCast(x) else -1;
        const across: isize = @intCast(l.across);
        const page: isize = @trunc(@max(1, l.items.h / l.pitch() - 1));
        app.step(switch (e.key) {
            .down => if (c < 0) 0 else c + across,
            .up => if (c < 0) n - 1 else c - across,
            .left => if (l.view == .grid or all) c - 1 else return false,
            .right => if (l.view == .grid or all) c + 1 else return false,
            .page_down => c + page * across,
            .page_up => c - page * across,
            .home => 0,
            .end => n,
            else => return false,
        }, e.mods.shift);
        return true;
    }

    // ── Words ──

    /// What `a` does, for menus and for buttons that have only a symbol.
    pub fn said(app: *const App, a: Act) Said {
        return switch (a) {
            .cut => .{ .words = "Cut", .hint = "Ctrl X" },
            .copy => .{ .words = "Copy", .hint = "Ctrl C" },
            .copy_path => .{ .words = "Copy path", .hint = "Ctrl Shift C" },
            .paste => .{ .words = "Paste", .hint = "Ctrl V" },
            .rename => .{ .words = "Rename", .hint = "F2" },
            .discard => .{ .words = if (phones.on(app.here.listing.path)) "Delete for good" else "Move to Trash", .hint = "Del" },
            .restore => .{ .words = "Put back" },
            .details => .{ .words = "Details", .hint = "Alt Enter" },
            .folder => .{ .words = "New folder", .hint = "Ctrl Shift N" },
            .back => .{ .words = "Back", .hint = "Alt Left" },
            .forward => .{ .words = "Forward", .hint = "Alt Right" },
            .up => .{ .words = "Up", .hint = "Alt Up" },
            .panes => .{ .words = if (app.here.place != null or app.isVirtual()) (if (app.here.alone) "Show sidebar" else "Hide sidebar") else if (app.here.alone) "Show columns" else "Hide side panes", .hint = "F9" },
            .split => if (app.other() != null) .{ .words = "One folder", .hint = "F3" } else .{ .words = "Two folders", .hint = "F3" },
            .new_tab => .{ .words = "New tab", .hint = "Ctrl T" },
            .close_tab => .{ .words = "Close tab", .hint = "Ctrl W" },
            .old_tab => .{ .words = if (app.gone.items.len > 0) "Reopen closed tab" else "Reopen last tabs", .hint = "Ctrl Shift T" },
            .in_tabs => .{ .words = "Open in new tab", .hint = "Ctrl Enter" },
            .extract => .{ .words = if (app.inArchive()) "Extract" else "Extract here" },
            .compress => .{ .words = "Compress" },
            .search => if (app.seeking()) .{ .words = "Close search", .hint = "Esc" } else .{ .words = "Search here", .hint = "Ctrl F" },
            .view => |v| if (v == .list) .{ .words = "List", .hint = "Ctrl 1" } else .{ .words = "Grid", .hint = "Ctrl 2" },
            .art => .{ .words = "Icon size" },
            .sorting => .{ .words = "Sort by" },
            .more => .{ .words = "More" },
            .eject => |block| .{ .words = if (app.driveOf(block)) |d| (if (d.leaves) "Eject" else "Unmount") else "" },
            .fold => .{ .words = "More folders" },
            else => .{ .words = "" },
        };
    }
    fn line(app: *const App, a: Act, symbol: Symbol) Line {
        const s = app.said(a);
        return .{ .words = s.words, .hint = s.hint, .act = a, .symbol = symbol };
    }

    /// The words beside a button go, and stay away until the pointer has been elsewhere.
    pub fn hush(app: *App) void {
        if (app.tip.out) app.dirty = true;
        app.tip = .{ .of = app.signed() };
    }
    /// The button under the pointer, if it has only a symbol.
    fn signed(app: *const App) ?Rect {
        return if (app.bare) app.hot else null;
    }
    /// What the pointer did, for the words beside a button.
    fn rests(app: *App, f: *const input.Frame) void {
        if (f.pressed(input.pointer.button.left)) app.down = true;
        if (f.released(input.pointer.button.left) or f.cancelled or f.left != 0) app.down = false;
        for (f.buttons()) |b| if (b.pressed) return app.hush();
        if (f.scroll.any()) return app.hush();
        // What comes under a pointer that lies still isn't asked about.
        if (app.down or !f.moved and !f.entered and f.left == 0) return;
        const t = &app.tip;
        const of = app.signed();
        if (std.meta.eql(of, t.of)) {
            if (t.from != null and !t.out) t.from = app.now + Tip.rest_ns;
            return;
        }
        if (t.out) {
            t.left = app.now;
            app.dirty = true;
        }
        const soon = if (t.left) |at| app.now - at < Tip.next_ns else false;
        t.* = .{ .of = of, .left = t.left, .from = if (of == null) null else if (soon) app.now -| Tip.fade_ns else app.now + Tip.rest_ns };
    }

    // ── The menu ──

    pub fn closeMenu(app: *App) void {
        if (app.menu) |*m| m.arena.deinit();
        app.menu = null;
        app.dirty = true;
    }

    fn choose(app: *App, n: usize) Want {
        const m = &app.menu.?;
        const a = m.lines[n].act;
        if (a == .places) {
            app.press(a, m.from);
            return .nothing;
        }
        if (a == .openers) {
            if (m.beside == null) app.openBeside(n);
            m.beside.?.hover = 0;
            return .nothing;
        }
        // A path in it lives in the menu: copied before that goes.
        if (a == .go or a == .in_tab) {
            const p = app.gpa.dupe(u8, if (a == .go) a.go else a.in_tab) catch return .nothing;
            defer app.gpa.free(p);
            app.closeMenu();
            if (a == .go) app.go(p, .new) else app.openTab(p, true);
            return .nothing;
        }
        if (a == .pin_place) {
            defer app.closeMenu();
            return app.act(a);
        }
        app.closeMenu();
        return app.act(a);
    }

    fn chooseBeside(app: *App, n: usize) Want {
        const a = app.menu.?.openers[n].act;
        app.closeMenu();
        return app.act(a);
    }

    /// Opens the menu of the programs beside line `n`, on the side that has room.
    fn openBeside(app: *App, n: usize) void {
        const m = &app.menu.?;
        const w, const h = draw_mod.menuSize(app, m.openers);
        var x = m.box.right() + beside_gap;
        if (x + w + 6 > app.size[0]) x = m.box.x - w - beside_gap;
        if (x < 6) x = @max(6, app.size[0] - w - 6);
        const y = std.math.clamp(draw_mod.lineAt(m, n).y - 6, 6, @max(6, app.size[1] - h - 6));
        m.beside = .{ .line = n, .box = .{ .x = x, .y = y, .w = w, .h = h }, .when = app.now };
        app.animate(95 * ms);
    }

    /// Opens a menu that grows from `from`: under it, or above where there is no room. Without
    /// lines there is none: in recent, say, when another app asks for a file.
    pub fn openMenu(app: *App, arena: std.heap.ArenaAllocator, lines: []const Line, openers: []const Line, from: Rect) void {
        app.closeMenu();
        if (lines.len == 0) return arena.deinit();
        const size = draw_mod.menuSize(app, lines);
        const w = @min(size[0], app.size[0] - 14);
        const h = @min(size[1], app.size[1] - 12);
        const below = @max(6, from.bottom() + 3);
        const y = if (below + h + 6 <= app.size[1]) below else @max(6, @min(from.y - 3, app.size[1] - 6) - h);
        app.menu = .{ .arena = arena, .lines = lines, .openers = openers, .from = from, .box = .{ .x = std.math.clamp(from.x, 6, @max(6, app.size[0] - w - 6)), .y = y, .w = w, .h = h }, .when = app.now };
        app.animate(95 * ms);
        app.point();
    }

    /// Scrolls the menu to the line the keys are at.
    fn showLine(app: *App) void {
        const m = if (app.menu) |*m| m else return;
        const r = draw_mod.lineAt(m, m.hover orelse return);
        if (r.y < m.box.y + 6) m.scroll -= m.box.y + 6 - r.y;
        if (r.bottom() > m.box.bottom() - 6) m.scroll += r.bottom() - m.box.bottom() + 6;
    }

    fn scrollMenu(app: *App, by: f32) void {
        const m = if (app.menu) |*m| m else return;
        m.beside = null;
        m.scroll = std.math.clamp(m.scroll + by, 0, draw_mod.menuSize(app, m.lines)[1] - m.box.h);
        app.dirty = true;
    }

    /// The menu for what is picked, or for the folder. `openers` are programs that can open it.
    pub fn fileMenu(app: *App, openers: []const []const u8, at: [2]f32) void {
        var arena: std.heap.ArenaAllocator = .init(app.gpa);
        var l: std.ArrayList(Line) = .empty;
        const a = arena.allocator();
        var able: std.ArrayList(Line) = .empty;
        for (openers, 0..) |o, i| able.append(a, .{ .words = a.dupe(u8, o) catch return arena.deinit(), .act = .{ .open_with = i } }) catch return arena.deinit();
        (if (app.picked() > 0) app.fileLines(a, &l, able.items) else app.folderLines(a, &l)) catch return arena.deinit();
        app.openMenu(arena, l.items, able.items, .{ .x = at[0], .y = at[1] });
    }

    fn fileLines(app: *App, a: std.mem.Allocator, l: *std.ArrayList(Line), openers: []const Line) !void {
        const n = app.picked();
        if (app.inTrash()) {
            try l.append(a, app.line(.restore, .restore));
            try l.append(a, .{ .words = "Delete for good", .act = .erase, .symbol = .trash, .hint = "Del" });
            return l.append(a, .{ .words = "Empty trash", .act = .empty, .symbol = .trash, .gap = true });
        }
        const one = app.looked();
        try l.append(a, .{ .words = "Open", .act = .open, .symbol = if (one != null and one.?.folder) .folder else .show, .hint = "Enter" });
        // One program is said at once; more have a menu of their own.
        if (app.choosing == null and openers.len == 1) try l.append(a, .{ .words = try a.print("Open with {s}", .{openers[0].words}), .act = openers[0].act, .symbol = .outside });
        if (app.choosing == null and openers.len > 1) try l.append(a, .{ .words = "Open with", .act = .openers, .symbol = .outside, .more = true });
        if (app.several() and app.foldersOnly()) try l.append(a, app.line(.in_tabs, .plus));
        if (app.inArchive()) {
            try l.append(a, app.line(.extract, .extract));
            try l.append(a, app.line(.copy, .copy));
            l.items[l.items.len - 2].gap = true;
            return;
        }
        if (one != null and one.?.full != null) try l.append(a, .{ .words = "Show in folder", .act = .reveal, .symbol = .forward });
        const starred = for (try app.pickedPaths(a)) |p| {
            if (!app.extras.isStarred(p)) break false;
        } else true;
        try l.append(a, .{ .words = if (starred) "Remove star" else "Star", .act = .{ .star = !starred }, .symbol = .star });
        if (app.foldersOnly()) {
            const pinned = for (try app.pickedPaths(a)) |p| {
                if (!app.extras.isPinned(p)) break false;
            } else true;
            try l.append(a, pinLine(.{ .pin = !pinned }, pinned));
        }
        const cut = l.items.len;
        try l.append(a, app.line(.cut, .cut));
        l.items[cut].gap = true;
        try l.append(a, app.line(.copy, .copy));
        try l.append(a, app.line(.copy_path, .copy_path));
        if (app.crosses()) for ([_]@FieldType(Act, "across"){ .copy, .move }) |how| {
            const to = app.called(app.other().?.listing.path);
            try l.append(a, .{ .words = try a.print("{s} to {s}", .{ if (how == .copy) "Copy" else "Move", to }), .act = .{ .across = how }, .symbol = .split });
        };
        const archives = for (app.here.listing.items) |*i| {
            if (i.picked and !app.unpacks(i)) break false;
        } else true;
        if (archives) try l.append(a, app.line(.extract, .extract)) else if (app.packable()) try l.append(a, app.line(.compress, .compress));
        try l.append(a, app.line(.rename, .edit));
        if (n > 1) l.items[l.items.len - 1].words = try a.print("Rename {d} {s}", .{ n, app.these() });
        try l.append(a, app.line(.discard, .trash));
        l.items[l.items.len - 1].gap = true;
        if (app.told()) {
            try l.append(a, app.line(.details, .info));
            l.items[l.items.len - 1].gap = true;
        }
    }

    /// What the picked ones are called together.
    pub fn these(app: *const App) []const u8 {
        var any: [2]bool = .{ false, false };
        for (app.here.order.items) |o| {
            const i = &app.here.listing.items[o];
            if (i.picked) any[@intFromBool(i.folder)] = true;
        }
        return if (any[0] and any[1]) "items" else if (any[1]) "folders" else "files";
    }

    fn pinLine(act_: Act, pinned: bool) Line {
        return .{ .words = if (pinned) "Unpin" else "Pin", .act = act_, .symbol = .pin };
    }
    /// Also one that stands at the side by itself: the app menu shows the pinned ones too. But home and the whole disk
    /// are always near.
    fn pinnable(app: *const App, path: []const u8) bool {
        return !list.isVirtual(path) and path.len > 1 and !std.mem.eql(u8, path, app.home);
    }
    /// All that is picked are folders.
    fn foldersOnly(app: *const App) bool {
        for (app.here.listing.items) |*i| if (i.picked and !i.folder) return false;
        return app.picked() > 0;
    }

    /// The menu of a place at the side.
    fn placeMenu(app: *App, path: []const u8, at: [2]f32) void {
        const p = for (app.places) |p| {
            if (std.mem.eql(u8, p.path, path)) break p;
        } else return;
        var arena: std.heap.ArenaAllocator = .init(app.gpa);
        const a = arena.allocator();
        var l: std.ArrayList(Line) = .empty;
        const mine = a.dupe(u8, path) catch return arena.deinit();
        const locked = if (p.drive) |*d| d.locked else false;
        l.append(a, .{ .words = if (locked) "Unlock" else "Open", .act = .{ .go = mine }, .symbol = if (locked) .lock else p.symbol }) catch return arena.deinit();
        if (app.several() and !list.isVirtual(path)) l.append(a, .{ .words = "Open in new tab", .act = .{ .in_tab = mine }, .symbol = .plus }) catch return arena.deinit();
        const pinned = app.extras.isPinned(path);
        if (app.pinnable(path)) l.append(a, pinLine(.{ .pin_place = .{ .path = mine, .on = !pinned } }, pinned)) catch return arena.deinit();
        if (p.own) |own| l.append(a, .{ .words = "Hide", .act = .{ .hide_place = own }, .symbol = .close }) catch return arena.deinit();
        if (p.drive) |*d| if (d.path != null and !app.driving(d.block)) l.append(a, .{ .words = if (d.leaves) "Eject" else "Unmount", .act = .{ .eject = a.dupe(u8, d.block) catch return arena.deinit() }, .symbol = .eject, .gap = true }) catch return arena.deinit();
        app.hiddenLine(a, &l) catch return arena.deinit();
        app.openMenu(arena, l.items, &.{}, .{ .x = at[0], .y = at[1] });
    }

    /// Whether there is a file or folder here to give the details of.
    fn told(app: *const App) bool {
        return app.choosing == null and !app.inTrash() and !app.inArchive() and (app.picked() > 0 or !app.isVirtual());
    }

    fn folderLines(app: *App, a: std.mem.Allocator, l: *std.ArrayList(Line)) !void {
        if (app.inTrash()) return l.append(a, .{ .words = "Empty trash", .act = .empty, .symbol = .trash, .gap = l.items.len > 0 });
        const from = l.items.len;
        if (app.inArchive() and app.picked() == 0) try l.append(a, app.line(.extract, .extract));
        if (!app.isVirtual()) {
            try l.append(a, app.line(.folder, .new_folder));
            if (app.can_paste) try l.append(a, app.line(.paste, .paste));
        }
        if (app.choosing == null) {
            const gap = l.items.len > from;
            if (!app.isVirtual()) try l.append(a, .{ .words = "Open a terminal here", .act = .terminal, .symbol = .terminal, .gap = gap });
            if (!app.inArchive() and app.pinnable(app.here.listing.path) and app.picked() == 0) {
                const pinned = app.extras.isPinned(app.here.listing.path);
                try l.append(a, pinLine(.{ .pin = !pinned }, pinned));
            }
            try l.append(a, app.line(.new_tab, .plus));
            if (app.gone.items.len > 0 or app.old_tabs) try l.append(a, app.line(.old_tab, .restore));
            try l.append(a, .{ .words = "New window", .act = .window, .symbol = .window, .hint = "Ctrl N" });
        }
        if (app.told() and app.picked() == 0) {
            try l.append(a, app.line(.details, .info));
            l.items[l.items.len - 1].gap = true;
        }
        if (from < l.items.len) l.items[from].gap = from > 0;
    }

    fn hiddenLine(app: *const App, a: std.mem.Allocator, l: *std.ArrayList(Line)) !void {
        if (app.hidden_places.count() > 0) try l.append(a, .{ .words = "Show hidden places", .act = .show_places, .symbol = .show, .gap = l.items.len > 0 });
    }

    /// Whether a folder is one of the desktop's own is asked of these: hidden from the side it still is.
    pub fn ownPlaces(app: *const App) []const places_mod.Place {
        return if (app.known.len > 0) app.known else app.places;
    }
    /// Where the pinned places are among the places: the first one, and how many.
    fn pinRange(app: *const App) [2]usize {
        var first: usize = 0;
        while (first < app.places.len and app.places[first].group == .mine) first += 1;
        var n: usize = 0;
        while (first + n < app.places.len and app.places[first + n].group == .pinned) n += 1;
        return .{ first, n };
    }
    /// The line before the `n`th of the pinned places, or after the last. Without any it is under the first group.
    pub fn pinEdge(app: *const App, l: *const layout_mod.Layout, n: usize) Rect {
        var buf: [places_mod.most]layout_mod.Group = undefined;
        const all = app.groups(&buf);
        const first, const many = app.pinRange();
        var r = l.placeAt(all, if (many == 0) first -| 1 else first + @min(n, many - 1)).offset(0, -app.here.side_top);
        if (many == 0) r.y = r.bottom() + 9 else if (n >= many) r.y = r.bottom();
        r.h = 0;
        return r;
    }
    /// Which of these lines the pointer at `p` means. A row in the middle is the folder itself, unless `near` is wide.
    fn pinSpot(app: *const App, l: *const layout_mod.Layout, p: [2]f32, near: f32) ?usize {
        if (l.panes != .places or app.places.len == 0 or !l.side.contains(p[0], p[1])) return null;
        var best: ?usize = null;
        var least = near;
        for (0..app.pinRange()[1] + 1) |n| {
            const d = @abs(app.pinEdge(l, n).y - p[1]);
            if (d < least) {
                least = d;
                best = n;
            }
        }
        return best;
    }
    /// The folder that is the `n`th of the pinned ones; null: after the last.
    fn pinAt(app: *const App, n: usize) ?[]const u8 {
        const first, const many = app.pinRange();
        return if (n < many) app.places[first + n].path else null;
    }
    /// Whether what is dragged could be pinned: folders, none of which has a place that isn't a pinned one.
    fn pinsAll(app: *const App, d: *const drag_mod.Drag) bool {
        if (d.trashed or d.inside or app.choosing != null) return false;
        for (d.things) |*t| {
            if (!t.folder or !app.pinnable(t.path)) return false;
            for (app.places) |q| if (q.group != .pinned and std.mem.eql(u8, q.path, t.path)) return false;
        }
        return d.things.len > 0;
    }
    fn goPlace(app: *App, to: []const u8, p: [2]f32) void {
        app.went = .{ .at = p, .when = app.now };
        if (std.mem.eql(u8, to, app.here.listing.path)) app.scrollTo(0, true) else app.go(to, .new);
    }
    /// The pointer moves, or lets go, while the button went down on a pinned place.
    fn lifted(app: *App, f: *const input.Frame, p: [2]f32) void {
        const h = &app.lift.?;
        app.dirty = true;
        if (@max(@abs(p[0] - h.at[0]), @abs(p[1] - h.at[1])) > drag_mod.least_px) h.out = true;
        const l = app.layout();
        h.spot = if (h.out) app.pinSpot(&l, p, l.place) else null;
        if (!f.cancelled and !f.released(input.pointer.button.left)) return;
        const done = h.*;
        app.lift = null;
        if (f.cancelled) return;
        const path = app.places[done.place].path;
        if (!done.out) return app.goPlace(path, p);
        app.extras.putPin(path, app.pinAt(done.spot orelse return));
        app.places_old = true;
    }

    /// The menu of a button in the window, at `from`.
    fn press(app: *App, a: Act, from: Rect) void {
        var arena: std.heap.ArenaAllocator = .init(app.gpa);
        var l: std.ArrayList(Line) = .empty;
        app.menuLines(arena.allocator(), &l, a) catch return arena.deinit();
        app.openMenu(arena, l.items, &.{}, from);
    }

    fn menuLines(app: *App, a: std.mem.Allocator, l: *std.ArrayList(Line), what: Act) !void {
        switch (what) {
            .more => {
                try l.append(a, app.line(.panes, .sidebar));
                const at = app.layout();
                if (at.panes == .places and at.over(.w655) and app.other() == null) try l.append(a, .{ .words = if (at.info.w > 0) "Hide preview" else "Show preview", .act = .preview, .symbol = .show, .hint = "F11" });
                if (app.panes() != .places) try l.append(a, .{ .words = "Places", .act = .places, .symbol = .home });
                try l.append(a, app.line(.search, .search));
                try app.folderLines(a, l);
                if (app.picked() > 0) {
                    if (app.inTrash()) l.items.len -= 1; // the picked ones' lines have it too
                    const from = l.items.len;
                    try app.fileLines(a, l, &.{});
                    l.items[from].gap = true;
                    // With one line more it would cover its own button in a window of the usual height. A right click has it.
                    for (l.items[from..], from..) |x, i| if (x.act == .compress) {
                        _ = l.orderedRemove(i);
                        break;
                    };
                }
            },
            .places => for (app.places, 0..) |p, i| try l.append(a, .{ .words = p.name, .act = .{ .go = p.path }, .symbol = p.symbol, .gap = i > 0 and p.group != app.places[i - 1].group, .picked = app.here.place == i }),
            .sorting => {
                const s = app.sorted();
                for ([_]list.Sort.Key{ .name, .size, .when }) |k| try l.append(a, .{ .words = draw_mod.heading(app, k), .act = .{ .sort = k }, .on = if (s.key == k) (if ((k == .name) == !s.back) .up else .down) else null });
                try l.append(a, .{ .words = "Hidden files", .act = .hidden, .hint = "Ctrl H", .on = if (app.hidden) .check else null, .gap = true });
            },
            .kinds => for (std.enums.values(list.Kind)) |k| {
                try l.append(a, .{ .words = k.words(), .act = .{ .kind = k }, .picked = k == app.here.kind, .gap = k == .folders });
            },
            .filters => {
                const c = app.choosing.?;
                for (c.filters[0..@min(c.filters.len, 12)], 0..) |f, i| try l.append(a, .{ .words = f.name, .act = .{ .filter = i }, .picked = i == c.filter });
            },
            .fold => |n| {
                var buf: [draw_mod.max_crumbs]draw_mod.Crumb = undefined;
                for (draw_mod.trail(app, &buf)[1 .. n + 1]) |c| try l.append(a, .{ .words = c.words, .act = .{ .go = try a.dupe(u8, app.here.listing.path[0..c.end]) }, .symbol = .folder });
            },
            else => unreachable,
        }
    }

    fn besideLineAt(m: *const Menu, p: [2]f32) ?usize {
        const b = m.beside orelse return null;
        if (!b.box.inset(1).contains(p[0], p[1])) return null;
        for (0..m.openers.len) |i| if (draw_mod.besideLine(m, i).contains(p[0], p[1])) return i;
        return null;
    }

    /// What the pointer at `p` does to an open menu.
    fn pointMenu(app: *App, m: *Menu, p: [2]f32) void {
        if (m.beside) |*b| if (b.box.contains(p[0], p[1])) {
            const h = besideLineAt(m, p) orelse b.hover;
            if (h != b.hover or m.hover != b.line) app.dirty = true;
            b.hover = h;
            b.left = 0;
            m.hover = b.line;
            return;
        };
        const h = app.menuLineAt(p) orelse return;
        if (h != m.hover) app.dirty = true;
        m.hover = h;
        if (m.beside) |*b| {
            if (h != b.line) {
                if (b.left == 0) b.left = @max(1, app.now);
            } else b.left = 0;
            if (b.hover != null) app.dirty = true;
            b.hover = null;
        } else if (m.lines[h].act == .openers) app.openBeside(h);
    }

    pub fn menuLineAt(app: *const App, p: [2]f32) ?usize {
        const m = if (app.menu) |*m| m else return null;
        if (!m.box.inset(1).contains(p[0], p[1])) return null;
        for (0..m.lines.len) |i| if (draw_mod.lineAt(m, i).contains(p[0], p[1])) return i;
        return null;
    }

    // ── The bottom bar ──

    /// What the bottom bar is about.
    pub const Showing = enum { ask, note, files };
    pub fn showing(app: *const App) Showing {
        if (app.ask != null and !app.asksOnCard()) return .ask;
        // What is dragged, and where to.
        if (app.drag != null) return .files;
        if (app.note_len > 0 and app.note_until > app.now) return .note;
        return .files;
    }

    // ── The pointer ──

    /// Finds what is under the pointer.
    fn point(app: *App) void {
        if (app.drag != null) return app.aim();
        const p = app.pointer;
        const hand = app.here;
        app.here = app.tabs.items[app.tab].here();
        defer app.here = hand;
        const under = if (p) |x| app.sideAt(x) else app.here;
        var row: ?usize = null;
        var hot: ?Rect = null;
        app.bare = false;
        if (app.menu) |*m| {
            if (p) |x| app.pointMenu(m, x);
        } else if (p) |x| if (app.edging == null and !(app.lift != null and app.lift.?.out)) {
            if (draw_mod.hit(app, x)) |b| {
                hot = b.r;
                app.bare = draw_mod.tipOf(app, &b) != null;
            } else if (!app.covered() and !draw_mod.inCard(app, x)) {
                const mine = app.here;
                app.here = under;
                defer app.here = mine;
                row = app.rowAt(x);
            }
        };
        if (row != app.hover or app.under != under or !std.meta.eql(hot, app.hot)) app.dirty = true;
        app.hover = row;
        app.under = under;
        app.hot = hot;
    }

    pub fn shape(app: *App) input.Shape {
        if (app.edging != null) return .col_resize;
        // Our own sign says whether they are copied: the pointer would bring a second one.
        if (app.drag) |*d| return if (d.answer(app.mods.ctrl)) |a| switch (a) {
            .yes => .grabbing,
            .no => |n| if (n == .here or n == .itself) .grabbing else .no_drop,
        } else .grabbing;
        const p = app.pointer orelse return .default;
        const l = app.layout();
        if (app.menu == null and !app.down and app.onEdge(&l, p)) return .col_resize;
        return if (app.menu == null and draw_mod.fieldAt(app, p) != null) .text else .default;
    }

    pub fn mouse(app: *App, f: *const input.Frame, now: u64) Want {
        app.now = now;
        const b = input.pointer.button;
        if (f.left != 0) app.pointer = null;
        if (f.surface != 0) app.pointer = .{ f.x, f.y };
        defer app.catchUp();
        if (app.drag != null) if (app.dragOn(f)) return .nothing;
        if (f.scroll.any()) app.wheel(f);
        app.point();
        app.rests(f);
        if (f.pressed(b.side) or f.pressed(b.back)) app.travel(&app.here.behind, .back);
        if (f.pressed(b.extra) or f.pressed(b.forward)) app.travel(&app.here.ahead, .forward);
        if (f.released(b.left) or f.cancelled) {
            if (app.sweep != null or app.held != null) app.dirty = true;
            app.sweep = null;
            app.grab = null;
            if (app.sliding != null or app.edging != null) app.dirty = true;
            app.sliding = null;
            app.edging = null;
            const held = app.held;
            app.held = null;
            if (held) |h| if (h.on == .item and !h.on.item.strayed and !f.cancelled and app.hover == h.on.item.row) {
                app.clicked(h.on.item);
                return .nothing;
            };
        }
        const p = app.pointer orelse return .nothing;
        if (app.held_button) |which| {
            if (!f.released(b.left) and !f.cancelled) return .nothing;
            app.held_button = null;
            app.dirty = true;
            const hit = draw_mod.hit(app, p) orelse return .nothing;
            if (f.cancelled or !std.meta.eql(hit.act, Act{ .win = which })) return .nothing;
            return switch (which) {
                .minimize => .minimize,
                .maximize => .maximize,
                .close => .close,
            };
        }
        if (app.lift != null) {
            app.lifted(f, p);
            return .nothing;
        }
        if (app.held) |*h| {
            if (h.on == .bar) {
                if (@max(@abs(p[0] - h.at[0]), @abs(p[1] - h.at[1])) > still_px) {
                    app.held = null;
                    app.dirty = true;
                    return .drag;
                }
            } else if (app.due()) |t| {
                if (app.hover != h.on.item.row) h.on.item.strayed = true;
                if (now >= t) app.begin();
                if (app.drag != null) return .nothing;
            }
        }
        if (app.sliding) |r| {
            app.slide(r, p[0]);
            return .nothing;
        }
        if (app.edging) |e| {
            if (app.layout().info.w == 0) app.edging = null else app.widen(app.size[0] - p[0] + e.off, e.was);
            return .nothing;
        }
        if (app.grab) |g| {
            const l = app.layout();
            const s = app.barOf(&l) orelse return .nothing;
            app.scrollTo((p[1] - g - l.items.y - 3) / @max(l.items.h - 6 - s.h, 1) * app.deepest(), false);
            return .nothing;
        }
        if (app.sweep) |from| if (f.moved) app.sweepTo(from, p);
        const left = f.pressed(b.left);
        const right = f.pressed(b.right);
        if (f.pressed(b.middle)) return app.middle(p);
        if (!left and !right) return .nothing;
        app.dirty = true;
        if (app.menu == null and !app.covered() and !draw_mod.inCard(app, p) and app.elsewhere()) {
            app.turn();
            // Its name is not a button yet: this press only took it in hand.
            if (!app.layout().items.contains(p[0], p[1])) return .nothing;
        }
        const again_ = if (app.went) |w| left and now -| w.when < twice_ns and @max(@abs(p[0] - w.at[0]), @abs(p[1] - w.at[1])) <= still_px else false;
        const on_bar = again_ and app.went.?.bar;
        app.went = null;
        if (app.menu) |*m| {
            if (left) if (besideLineAt(m, p)) |n| return app.chooseBeside(n);
            const over = if (m.beside) |side| side.box.inset(-beside_gap).contains(p[0], p[1]) else false;
            if (left and !over) if (app.menuLineAt(p)) |n| return app.choose(n);
            const inside = over or m.box.contains(p[0], p[1]);
            if (!inside) app.closeMenu();
            if (left or inside) return .nothing;
            app.point();
        }
        // One click more than it took to open a folder: not for what is in there.
        if (again_ and !on_bar) return .nothing;
        if (app.peek) {
            app.peek = false;
            return .nothing;
        }
        if (app.unlock != null or app.asksOnCard()) {
            if (left) if (draw_mod.hit(app, p)) |hit| if (!hit.off) return app.act(hit.act);
            return .nothing;
        }
        if (app.many) |m| {
            if (!left) return .nothing;
            if (draw_mod.fieldAt(app, p)) |at| {
                m.second = at.field == &m.with;
                at.field.place(draw_mod.caretIn(app, at, p[0]), app.mods.shift);
            } else if (draw_mod.hit(app, p)) |hit| if (!hit.off) return app.act(hit.act);
            return .nothing;
        }
        // Nothing under the card is meant.
        if (draw_mod.inCard(app, p) and (right or draw_mod.hit(app, p) == null)) return .nothing;
        const l = app.layout();
        if (left and app.onEdge(&l, p)) {
            app.takeEdge(&l, p[0]);
            return .nothing;
        }
        // The second click on an item opens it, also where the first brought the preview and moved it.
        const first = app.last_click;
        if (left and app.editing == .no and !app.mods.ctrl and !app.mods.shift and now -| first.when < twice_ns and @max(@abs(p[0] - first.at[0]), @abs(p[1] - first.at[1])) <= still_px) {
            if (app.looked()) |i| if (first.row < app.here.order.items.len and i == app.item(first.row)) {
                app.last_click.when = 0;
                return app.openAt(p);
            };
        }
        if (left) if (draw_mod.fieldAt(app, p)) |at| {
            at.field.place(draw_mod.caretIn(app, at, p[0]), app.mods.shift);
            if (at.field == &app.here.find) {
                if (app.editing == .name) app.typed();
                app.here.guessed = true;
            }
            if (app.choosing) |*c| c.typing = at.field == &c.name;
            return .nothing;
        };
        if (app.editing == .name) app.typed() else app.stopEditing();
        if (app.choosing) |*c| c.typing = false;
        if (draw_mod.hit(app, p)) |hit| {
            if (right and hit.how == .place and hit.act == .go) {
                app.placeMenu(hit.act.go, p);
                return .nothing;
            }
            if (!left or hit.off) return .nothing;
            switch (hit.act) {
                .win => |which| app.held_button = which,
                .more, .places, .sorting, .kinds, .filters, .fold => app.press(hit.act, hit.r),
                .art => {
                    app.sliding = hit.r;
                    app.slide(hit.r, p[0]);
                },
                .beside => {
                    app.went = .{ .at = p, .when = now };
                    return app.act(hit.act);
                },
                .go => |to| {
                    if (hit.how == .place) for (app.places, 0..) |q, n| if (q.group == .pinned and q.path.ptr == to.ptr) {
                        app.lift = .{ .place = n, .at = p };
                        return .nothing;
                    };
                    app.goPlace(to, p);
                },
                else => return app.act(hit.act),
            }
            return .nothing;
        }
        if (right and l.panes == .places and l.side.contains(p[0], p[1])) {
            var arena: std.heap.ArenaAllocator = .init(app.gpa);
            var lines: std.ArrayList(Line) = .empty;
            app.hiddenLine(arena.allocator(), &lines) catch return .nothing;
            app.openMenu(arena, lines.items, &.{}, .{ .x = p[0], .y = p[1] });
            return .nothing;
        }
        if (l.bar.contains(p[0], p[1])) {
            if (!left) return .nothing;
            if (on_bar) return .maximize;
            app.went = .{ .at = p, .when = now, .bar = true };
            app.held = .{ .on = .bar, .at = p };
            return .nothing;
        }
        if (!l.items.contains(p[0], p[1])) return .nothing;
        if (left) if (app.barOf(&l)) |t| if (p[0] >= t.x) {
            app.grab = if (p[1] >= t.y and p[1] < t.bottom()) p[1] - t.y else t.h / 2;
            return .nothing;
        };
        const row = app.hover orelse {
            if (!app.mods.ctrl and !app.mods.shift) {
                app.pickNone();
                app.here.cursor = null;
            }
            if (right) return .menu;
            if (app.oneOnly()) return .nothing;
            app.sweep = .{ p[0], p[1] + app.top() };
            return .nothing;
        };
        app.here.guessed = false;
        if (right) {
            if (!app.item(row).picked) app.pickOnly(row);
            app.here.cursor = row;
            return .menu;
        }
        const twice = app.last_click.row == row and now -| app.last_click.when < twice_ns;
        app.last_click = .{ .row = row, .when = if (twice) 0 else now, .at = p };
        const alone = app.oneOnly();
        const i = app.item(row);
        // Nothing opens, comes or moves while the button is down: this may become a drag, and the
        // folder it is for must stay where they see it.
        var pressed: Pressed = .{ .row = row, .then = .show };
        if (app.mods.shift and !alone) app.pickTo(row) else if (app.mods.ctrl and !alone) {
            if (i.picked) pressed.then = .unpick else {
                i.picked = true;
                app.here.cursor = row;
                app.here.anchor = row;
            }
        } else {
            if (twice) return app.openAt(p);
            pressed.then = .look;
            // One of several: all of them may be about to be dragged.
            if (!i.picked or app.picked() == 1) app.pickAlone(row);
            // Saving over a file, or under nearly its name.
            if (app.choosing) |*c| if (c.kind == .save and !app.item(row).folder) c.name.set(app.gpa, i.shown, fs.stemEnd(i.shown));
        }
        app.held = .{ .on = .{ .item = pressed }, .at = p, .when = now };
        return .nothing;
    }

    /// The middle button: a folder opens in a tab of its own, and a tab closes.
    fn middle(app: *App, p: [2]f32) Want {
        if (app.menu != null or app.covered() or !app.several()) return .nothing;
        app.stopEditing();
        if (draw_mod.hit(app, p)) |hit| switch (hit.act) {
            .tab, .close_tab => |n| return app.closeTab(n),
            .go => |path| app.openTab(path, false),
            .beside => |n| {
                const above = fs.parentPath(app.here.listing.path) orelse return .nothing;
                const path = (if (n == 0) app.gpa.dupeSentinel(u8, above, 0) else fs.joinPath(app.gpa, above, app.here.beside.?.names[n - 1])) catch return .nothing;
                defer app.gpa.free(path);
                app.openTab(path, false);
            },
            else => {},
        } else if (app.hover) |row| {
            if (app.elsewhere()) app.turn();
            if (!opens(app.item(row))) return .nothing;
            const path = app.pathOf(app.gpa, app.item(row)) catch return .nothing;
            defer app.gpa.free(path);
            app.openTab(path, false);
        }
        return .nothing;
    }

    /// The button came up on the item it went down on, and nothing was dragged.
    fn clicked(app: *App, on: Pressed) void {
        app.dirty = true;
        switch (on.then) {
            .look => {
                app.bringPreview(on.row);
                app.pickAlone(on.row);
            },
            .unpick => {
                app.item(on.row).picked = false;
                app.here.cursor = on.row;
                app.here.anchor = on.row;
            },
            .show => {},
        }
        app.show(on.row);
    }

    // ── Dragging ──

    /// Whether the button is down on an item, or files are being dragged.
    pub fn holding(app: *const App) bool {
        return app.drag != null or app.lift != null or if (app.held) |h| h.on == .item else false;
    }
    /// Lets go of it all: nothing is opened, moved or copied.
    pub fn letGo(app: *App) void {
        if (!app.holding()) return;
        app.forget();
        app.point();
    }
    fn forget(app: *App) void {
        if (!app.holding()) return;
        if (app.drag) |*d| d.deinit();
        app.drag = null;
        app.held = null;
        app.dirty = true;
    }
    /// Reads the folder again if that had to wait.
    pub fn catchUp(app: *App) void {
        if (app.holding()) return;
        app.takeFetched();
        if (app.late) app.reloadAll();
        if (app.lookAgain()) |t| if (app.now >= t) app.reload();
    }

    /// When the press on an item becomes a drag, now that the pointer is far enough from there; null:
    /// it isn't. The hand may lie still by then, so `wake` asks for that moment.
    fn due(app: *const App) ?u64 {
        const h = app.held orelse return null;
        const p = app.pointer orelse return null;
        if (h.on != .item or @max(@abs(p[0] - h.at[0]), @abs(p[1] - h.at[1])) <= drag_mod.least_px) return null;
        return h.when + drag_mod.least_ns;
    }
    fn begin(app: *App) void {
        const row = app.held.?.on.item.row;
        app.held = null;
        app.dirty = true;
        app.take(row);
    }

    /// Takes what is picked, or the item at `row` alone when that isn't, along with the pointer.
    fn take(app: *App, row: usize) void {
        if (!app.free()) return;
        if (!app.item(row).picked) app.pickAlone(row);
        var arena: std.heap.ArenaAllocator = .init(app.gpa);
        const drag = app.gather(arena.allocator(), row) catch return arena.deinit();
        app.drag = drag;
        app.drag.?.arena = arena;
        app.last_click.when = 0;
        app.went = null;
        app.hush();
        app.animate(drag_mod.fade_ns);
        app.point();
    }
    /// Files from another window or app are over this one: `paths` are what they are. False: there is
    /// nothing to be done with them, or this is no moment for it.
    pub fn welcome(app: *App, paths: jobs.Paths, now: u64) bool {
        if (app.drag != null or !app.free()) return false;
        app.now = now;
        var arena: std.heap.ArenaAllocator = .init(app.gpa);
        const drag = app.gatherGuests(arena.allocator(), paths) catch {
            arena.deinit();
            return false;
        };
        app.letGo();
        app.closeMenu();
        app.drag = drag;
        app.drag.?.arena = arena;
        app.hush();
        return true;
    }
    /// Whether files can be brought by the pointer now: no question or name waits for an answer.
    pub fn free(app: *const App) bool {
        return app.choosing == null and app.ask == null and app.editing == .no and !app.covered();
    }
    fn gatherGuests(app: *const App, a: std.mem.Allocator, paths: jobs.Paths) !drag_mod.Drag {
        var things: std.ArrayList(drag_mod.Thing) = .empty;
        var d: drag_mod.Drag = .{ .arena = undefined, .things = &.{}, .row = null, .size = app.size, .since = app.now, .carrier = .desktop, .sure = false };
        var in: Folder = .{};
        for (paths) |path| {
            const info = fs.infoAt(linux.AT.FDCWD, path, linux.AT.SYMLINK_NOFOLLOW) catch continue;
            const folder = info.isDir() or if (fs.infoAt(linux.AT.FDCWD, path, 0)) |i| i.isDir() else |_| false;
            const mine = try a.dupeSentinel(u8, path, 0);
            if (try in.enter(a, mine)) d.stuck = true;
            try things.append(a, .{ .path = mine, .real = try fs.joinPath(a, in.real, fs.baseName(mine)), .folder = folder });
            if (folder and app.placeIn(mine)) d.place = try a.dupe(u8, fs.baseName(mine));
        }
        if (things.items.len == 0) return error.NotFound;
        d.things = things.items;
        return d;
    }
    /// The folder things are in, looked at once: most often they are all in one.
    const Folder = struct {
        path: []const u8 = "",
        real: []const u8 = "",

        /// Goes to the folder `path` is in. True when that is another one, and can't be written to.
        fn enter(f: *Folder, a: std.mem.Allocator, path: []const u8) !bool {
            const parent = fs.parentPath(path) orelse return error.NotFound;
            if (std.mem.eql(u8, f.path, parent)) return false;
            f.path = parent;
            f.real = drag_mod.realPath(a, parent) orelse parent;
            return !drag_mod.writable(try a.dupeSentinel(u8, parent, 0));
        }
    };
    /// Whether one of the places is at `path` or in it.
    fn placeIn(app: *const App, path: []const u8) bool {
        for (app.ownPlaces()) |p| if (fs.isIn(p.path, path)) return true;
        return false;
    }
    fn gather(app: *const App, a: std.mem.Allocator, row: usize) !drag_mod.Drag {
        var things: std.ArrayList(drag_mod.Thing) = .empty;
        var d: drag_mod.Drag = .{ .arena = undefined, .things = &.{}, .row = row, .size = app.size, .since = app.now, .trashed = app.inTrash(), .inside = app.inArchive() };
        var in: Folder = .{};
        for (app.here.order.items) |o| {
            const i = &app.here.listing.items[o];
            if (!i.picked) continue;
            const path = try app.pathOf(a, i);
            if (try in.enter(a, path) and !d.trashed) d.stuck = true;
            try things.append(a, .{ .path = path, .real = try fs.joinPath(a, in.real, fs.baseName(path)), .folder = i.folder, .ref = if (i.ref) |r| try r.dupe(a) else null, .name = try a.dupe(u8, if (i.from.len > 0) fs.baseName(i.from) else i.name) });
            if (i.folder and app.placeIn(path)) d.place = try a.dupe(u8, i.shown);
        }
        if (things.items.len == 0) return error.NotFound;
        d.things = things.items;
        return d;
    }

    /// The pointer did something while files are dragged. False: it is no longer about them.
    fn dragOn(app: *App, f: *const input.Frame) bool {
        const b = input.pointer.button;
        app.dirty = true;
        if (f.released(b.left) or f.cancelled or f.left != 0) app.down = false;
        // A release that never came: this press is one of its own.
        if (f.pressed(b.left)) {
            app.letGo();
            return false;
        }
        if (f.cancelled or f.left != 0) {
            app.letGo();
            return true;
        }
        // Any other button is a change of mind.
        for (f.buttons()) |x| if (x.pressed) {
            app.letGo();
            return true;
        };
        if (f.scroll.any()) app.wheel(f);
        app.point();
        if (f.released(b.left)) _ = app.drop();
        return true;
    }

    /// The desktop took the pointer to carry what is dragged; or that left the window.
    pub fn carriedOff(app: *App) void {
        const d = &app.drag.?;
        if (d.carrier != .desktop) {
            d.copy = app.mods.ctrl;
            d.carrier = .desktop;
            app.dirty = true;
        }
        app.pointer = null;
        app.down = false;
        app.point();
    }
    /// The desktop carries it over the window, at `p`.
    pub fn carriedTo(app: *App, p: [2]f32, now: u64) void {
        app.now = now;
        if (app.drag.?.carrier != .desktop) app.carriedOff();
        app.pointer = p;
        app.point();
    }
    /// Whether the window takes it where it is. Over what is no folder it does too, and nothing
    /// comes of that: a pointer that says no all the way there would say too much.
    pub fn takes(app: *const App) bool {
        const d = &(app.drag orelse return false);
        const a = d.answer(app.mods.ctrl) orelse return true;
        return a == .yes or switch (a.no) {
            .here, .itself => true,
            .shut, .inside, .place => false,
        };
    }
    /// It was let go over the window: `took`, where the window takes it. If not, or when it was
    /// given up, nothing is done, and a folder that can't take it says why. True: something was
    /// begun.
    pub fn carriedIn(app: *App, took: bool, now: u64) bool {
        app.now = now;
        const d = &(app.drag orelse return false);
        if (!took) if (d.over) |*o| if (o.lit != null) {
            d.over = null;
        };
        defer app.catchUp();
        return app.drop();
    }

    /// Finds the folder under what is dragged. The window is painted again only if that is another one, or
    /// a list begins to move: a mouse says where it is up to a thousand times a second.
    fn aim(app: *App) void {
        const d = &app.drag.?;
        const was = d.visible();
        app.lookUnder();
        if (!std.meta.eql(was, d.visible())) app.dirty = true;
    }
    fn lookUnder(app: *App) void {
        const d = &app.drag.?;
        app.hover = null;
        app.hot = null;
        app.bare = false;
        const p = (if (app.pointer) |x| (if (draw_mod.inCard(app, x)) null else x) else null) orelse {
            d.over = null;
            d.edge = null;
            return;
        };
        const hand = app.here;
        app.under = app.sideAt(p);
        app.here = app.under.?;
        defer app.here = hand;
        const l = app.layout();
        const now_ = app.pull(&l, p);
        if (now_) |e| {
            if (d.edge == null or d.edge.?.which != e.which) d.edge = .{ .which = e.which, .since = app.now, .last = app.now + drag_mod.wait_ns };
        } else d.edge = null;
        // While the list moves by, no folder in it is meant.
        const still = !app.pulling(app.now) and !app.here.scroll.moving(app.now);
        if (still and app.pinsAll(d)) if (app.pinSpot(&l, p, 8)) |n| return d.setPin(n);
        if (still) if (if (app.here == hand) draw_mod.hit(app, p) else null) |b| switch (b.act) {
            .tab => |n| return d.set(app.tabs.items[n].here().listing.path, .{ .button = b.r }),
            .go => |path| return d.set(path, .{ .button = b.r }),
            .beside => |n| if (fs.parentPath(app.here.listing.path)) |above| {
                var buf: [linux.PATH_MAX]u8 = undefined;
                const path = if (n == 0) above else std.fmt.bufPrint(&buf, "{s}/{s}", .{ if (above.len == 1) "" else above, app.here.beside.?.names[n - 1] }) catch above;
                return d.set(path, .{ .button = b.r });
            },
            else => {},
        } else if (app.rowAt(p)) |row| if (opens(app.item(row))) {
            var buf: [2 * linux.PATH_MAX]u8 = undefined;
            var fixed: std.heap.FixedBufferAllocator = .init(&buf);
            if (app.pathOf(fixed.allocator(), app.item(row))) |path| return d.set(path, .{ .row = row }) else |_| {}
        };
        // What comes from elsewhere can be let go anywhere in the list, for the folder shown.
        if ((d.row == null or app.here != hand) and l.items.contains(p[0], p[1])) return d.set(app.here.listing.path, .shown);
        d.over = null;
    }

    const Pull = struct { which: drag_mod.Edge, speed: f32 };
    /// Which list the pointer at `p` makes scroll, and how quickly; null: none, or it is at its end.
    fn pull(app: *const App, l: *const layout_mod.Layout, p: [2]f32) ?Pull {
        if (p[0] < 0 or p[0] >= app.size[0] or p[1] < l.bar.bottom() or p[1] >= app.size[1]) return null;
        const side = l.side.contains(p[0], l.side.y);
        if (!side and (p[0] < l.items.x or p[0] >= l.items.right())) return null;
        const r = if (side) l.side else l.items;
        const at = if (side) app.here.side_top else app.here.target;
        const up_ = r.y + drag_mod.zone_px - p[1];
        const down_ = p[1] - (r.bottom() - drag_mod.zone_px);
        if (up_ > 0) return if (at <= 0) null else .{ .which = if (side) .side_up else .list_up, .speed = -drag_mod.speed(up_) };
        if (down_ > 0) return if (at >= if (side) app.sideDeepest(l) else app.deepest()) null else .{ .which = if (side) .side_down else .list_down, .speed = drag_mod.speed(down_) };
        return null;
    }
    /// Whether a list is scrolling because files are held at its end.
    fn pulling(app: *const App, now: u64) bool {
        const d = &(app.drag orelse return false);
        return if (d.edge) |e| now >= e.since + drag_mod.wait_ns else false;
    }
    /// Before every picture: begins a drag whose time has come, or scrolls and finds what is under
    /// the files now.
    fn carry(app: *App) void {
        if (app.due()) |t| if (app.now >= t) app.begin();
        const d = &(app.drag orelse return);
        if (!std.meta.eql(d.size, app.size)) return app.letGo();
        if (app.pulling(app.now)) {
            const e = &d.edge.?;
            const hand = app.here;
            if (app.pointer) |p| app.here = app.sideAt(p);
            defer app.here = hand;
            const l = app.layout();
            if (app.pointer) |p| if (app.pull(&l, p)) |x| {
                // However long the last picture took.
                const by = x.speed * @as(f32, @floatFromInt(@min(app.now -| e.last, 50 * ms))) / std.time.ns_per_s;
                e.last = app.now;
                if (e.which == .list_up or e.which == .list_down) app.scrollTo(app.here.target + by, false) else app.here.side_top = std.math.clamp(app.here.side_top + by, 0, app.sideDeepest(&l));
            };
        }
        app.point();
    }

    /// The button came up: what was last drawn is done, or nothing. True: something was begun.
    fn drop(app: *App) bool {
        defer app.letGo();
        const d = &app.drag.?;
        const o = &(d.over orelse return false);
        const kind = o.lit orelse {
            if (d.answer(app.mods.ctrl)) |a| if (a == .no) switch (a.no) {
                .shut => app.say("Nothing can be put into {s}", .{app.called(o.path())}, false),
                .place => app.say("{s} is one of the places, so it stays. Ctrl copies it", .{short(d.place.?)}, false),
                .inside => app.say("A folder can't go into itself", .{}, false),
                .here, .itself => {},
            };
            return false;
        };
        if (app.now -| o.seen < drag_mod.seen_ns) return false;
        if (!d.still()) {
            app.say("{s} has changed, so nothing was moved", .{app.called(o.path())}, false);
            return false;
        }
        if (kind == .pin) {
            const next = app.pinAt(o.at.pin);
            for (d.things) |*t| app.extras.putPin(t.path, next);
            app.places_old = true;
            return false;
        }
        const paths = d.paths() catch return false;
        if (paths.len == 0) return false;
        switch (kind) {
            .move, .copy => app.bring(o.path(), paths, kind == .move),
            .trash => app.throwAway(paths),
            .pin => unreachable,
            .restore => {
                const a = d.arena.allocator();
                var backs: std.ArrayList(jobs.Job.Back) = .empty;
                for (d.things) |*t| backs.append(a, .{ .ref = t.ref orelse return false, .path = fs.joinPath(a, o.path(), t.name) catch return false }) catch return false;
                app.do(.{ .restore = backs.items });
            },
        }
        return true;
    }

    /// Scrolls what is under the pointer.
    fn wheel(app: *App, f: *const input.Frame) void {
        const p = app.pointer orelse return;
        const l = app.layout();
        const steps: f32 = @floatFromInt(f.scroll.steps120[1]);
        const by = if (steps != 0) steps / 120 * l.usual_high * 3 else f.scroll.dy;
        if (app.menu != null) return app.scrollMenu(by);
        if (app.many) |m| return app.wheelMany(m, if (steps != 0) steps / 120 * draw_mod.many_row * 3 else f.scroll.dy);
        if (app.covered() or draw_mod.inCard(app, p)) return;
        if (l.foot.contains(p[0], p[1])) {
            const over = draw_mod.hit(app, p) orelse return;
            if (over.act != .art or steps == 0) return;
            const n = app.stop(l.view);
            return app.resize(if (steps < 0) @min(n + 1, layout_mod.stopsOf(l.view).len - 1) else n -| 1);
        }
        if (l.side.contains(p[0], p[1])) {
            app.here.side_top = std.math.clamp(app.here.side_top + by, 0, app.sideDeepest(&l));
        } else if (l.info.contains(p[0], p[1])) {
            app.here.info_top = std.math.clamp(app.here.info_top + by, 0, draw_mod.infoDeepest(app, &l));
        } else {
            const hand = app.here;
            app.here = app.sideAt(p);
            defer app.here = hand;
            return app.scrollTo(app.here.target + by, steps != 0);
        }
        app.dirty = true;
    }

    fn sweepTo(app: *App, from: [2]f32, p: [2]f32) void {
        const y = p[1] + app.top();
        if (@max(@abs(from[0] - p[0]), @abs(from[1] - y)) < still_px) return;
        const l = app.layout();
        // Past the edge: the list moves along.
        if (p[1] > l.items.bottom() - 12) app.scrollTo(app.here.target + 8, false);
        if (p[1] < l.items.y + 6) app.scrollTo(app.here.target - 8, false);
        const box: Rect = .fromCorners(@min(from[0], p[0]), @min(from[1], y), @max(from[0], p[0]), @max(from[1], y));
        for (app.here.order.items, 0..) |o, r| {
            const it = l.item(r);
            // In a list the box may be drawn beside the names.
            const hit = it.y < box.bottom() and it.bottom() > box.y and (l.view == .list or it.x < box.right() and it.right() > box.x);
            app.here.listing.items[o].picked = hit;
        }
        app.dirty = true;
    }

    /// Draws the whole window as it is `now`, for tests and pictures. The window itself draws only
    /// what is new (scene.zig).
    pub fn paint(app: *App, canvas: *zui.draw.Canvas, now: u64) void {
        var l: zui.draw.List = .init(app.gpa);
        defer l.deinit();
        app.record(&l, canvas.scale, now) catch return;
        zui.draw.replayAll(canvas, &l, .{ .text = app.renderer.textRenderer() });
        app.wasSeen(now);
    }

    /// Writes down in `list_` what the window shows `now`, drawn at `scale`. The pictures in it stay
    /// until new ones come or the next time.
    pub fn record(app: *App, list_: *zui.draw.List, scale: zui.draw.Scale, now: u64) error{OutOfMemory}!void {
        app.now = now;
        app.scale = scale;
        app.transfers.look(app.worker, now);
        if (app.many) |m| if (m.waits()) {
            m.readDates(6 * ms);
        };
        if (app.note_len > 0 and now >= app.note_until) app.note_len = 0;
        if (app.menu) |*m| if (m.beside) |b| if (b.left > 0 and now >= b.left + linger_ns) {
            m.beside = null;
        };
        if (app.tip.from) |t| if (!app.tip.out and now >= t) {
            app.tip.out = true;
            if (now - t < Tip.fade_ns) app.animate(Tip.fade_ns);
        };
        // The window changed size, or a line at the bottom came or went.
        if (app.here.target > app.deepest()) app.scrollTo(app.here.target, false);
        if (app.other()) |o| if (o.target > app.layoutOf(o).deepest(o.order.items.len)) {
            const hand = app.here;
            app.here = o;
            defer app.here = hand;
            app.scrollTo(o.target, false);
        };
        const l = app.layout();
        app.here.side_top = @min(app.here.side_top, app.sideDeepest(&l));
        app.carry();
        list_.reset();
        var sheet: scene.Sheet = .{ .list = list_, .scale = scale };
        draw_mod.write(app, &sheet);
        if (sheet.short) return error.OutOfMemory;
    }

    /// What was written down is in the window since `now`.
    pub fn wasSeen(app: *App, now: u64) void {
        // They have seen it now: letting go may do it.
        if (app.drag) |*d| if (d.over) |*o| {
            const lit = if (d.answer(app.mods.ctrl)) |a| (if (a == .yes) a.yes else null) else null;
            if (lit != o.lit) o.seen = now;
            o.lit = lit;
        };
    }
};

/// As much of a file's name as fits in a question.
fn short(name: []const u8) []const u8 {
    var s = name[0..@min(name.len, 60)];
    while (s.len > 0 and !std.unicode.utf8ValidateSlice(s)) s = s[0 .. s.len - 1];
    return s;
}

const brief_most = 80;
/// `name` for a message: a long one without its middle, so that what comes after it is still read.
pub fn brief(buf: *[brief_most]u8, name: []const u8) []const u8 {
    if (name.len <= 40) return name;
    var a: usize = 24;
    while (a > 0 and name[a] & 0xc0 == 0x80) a -= 1;
    var b: usize = name.len - 12;
    while (b < name.len and name[b] & 0xc0 == 0x80) b += 1;
    return std.fmt.bufPrint(buf, "{s}…{s}", .{ name[0..a], name[b..] }) catch name[0..a];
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
