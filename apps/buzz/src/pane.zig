//! A folder as it is shown: what is in it, in which order, what is picked, how far it is scrolled, and where one was
//! before. A window has one in hand (`App.here`); its other tabs, and the folder at the other side, keep theirs.

const std = @import("std");
const zui = @import("zui");
const layout = @import("layout.zig");
const list = @import("list.zig");
const archive = @import("archive.zig");
const Fetch = @import("fetch.zig").Fetch;
const Search = @import("seek.zig").Search;
const Space = @import("extras.zig").Space;

const Anim = zui.ui.anim.Anim;
const Gpa = std.mem.Allocator;

pub const Pane = struct {
    listing: list.Listing,
    order: std.ArrayList(u32) = .empty,
    /// The row the keyboard is at, and where a row of picks began.
    cursor: ?usize = null,
    anchor: usize = 0,
    find: zui.Field = .{},
    /// The search field is open, though nothing may be in it.
    searching: bool = false,
    /// Only files of this kind are looked for.
    kind: list.Kind = .any,
    /// The search in the folders below, how much of what it found is here, and the things of the folder itself.
    search: ?*Search = null,
    taken: usize = 0,
    own: []list.Item = &.{},
    /// The things of the folder and what was found below it: `listing.items` while there is a search.
    mixed: std.ArrayList(list.Item) = .empty,
    /// The picked item is the search's own guess: nobody pointed at it or went to it. Keys that would
    /// change it, or leave the folder, wait until somebody does.
    guessed: bool = false,
    /// How the folder is shown: that of the one in hand is kept for the next window.
    view: layout.View = .list,
    sort: list.Sort = .{},
    /// Recent and the trash start with the newest, whatever other folders are sorted by.
    sort_here: ?list.Sort = null,
    /// The folder is this one of `App.places`, so they stand beside it.
    place: ?usize = null,
    /// The folders beside this one, where it is no place.
    beside: ?struct { arena: std.heap.ArenaAllocator, names: []const [:0]const u8 } = null,
    /// The side panes are hidden, for as long as this folder is shown.
    alone: bool = false,
    /// A file picked in one of the places brought the preview, which stays for as long as this folder is shown.
    looking: bool = false,
    /// What is left on a disk, while its top folder is shown.
    space: ?Space = null,
    /// The folder takes its time (`Extras.slow`): it is only ever read by a thread.
    slow: bool = false,
    /// The archive this folder is in, or is the top of.
    index: ?*archive.Index = null,
    /// The one that is just being read, and will be shown.
    fetch: ?*Fetch = null,
    /// When this one was last read.
    read_at: u64 = 0,
    behind: std.ArrayList([]u8) = .empty,
    ahead: std.ArrayList([]u8) = .empty,
    scroll: Anim = .at(0),
    target: f32 = 0,
    /// How far the side panes are scrolled.
    side_top: f32 = 0,
    info_top: f32 = 0,

    /// One that shows nothing yet.
    pub fn create(gpa: Gpa) Gpa.Error!*Pane {
        const p = try gpa.create(Pane);
        p.* = .{ .listing = .{ .arena = .init(gpa), .path = "" } };
        return p;
    }

    pub fn dropFetch(p: *Pane) void {
        if (p.fetch) |f| f.end();
        p.fetch = null;
    }
    pub fn destroy(p: *Pane, gpa: Gpa) void {
        if (p.beside) |*b| b.arena.deinit();
        if (p.search) |s| s.end();
        p.dropFetch();
        if (p.index) |x| x.release();
        p.mixed.deinit(gpa);
        p.listing.deinit();
        p.order.deinit(gpa);
        p.find.deinit(gpa);
        for ([_]*std.ArrayList([]u8){ &p.behind, &p.ahead }) |l| {
            for (l.items) |path| gpa.free(path);
            l.deinit(gpa);
        }
        gpa.destroy(p);
    }
};

/// One folder, or two side by side.
pub const Tab = struct {
    sides: [2]?*Pane,
    /// Which of them is in hand.
    at: u1 = 0,

    pub fn here(t: *const Tab) *Pane {
        return t.sides[t.at].?;
    }
    pub fn other(t: *const Tab) ?*Pane {
        return t.sides[t.at ^ 1];
    }
};
