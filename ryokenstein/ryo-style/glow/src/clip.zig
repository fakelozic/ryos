//! What was copied: the list of it, finding something in it, putting it back, and what is on the clipboard
//! now. Whatever takes long is done by the thread in clip_work.zig; clip_line.zig is the line to the window
//! program, and clip_view.zig draws the list.
//!
//! An app that copied something only promises it, and takes the promise with it when it ends. So each thing is
//! read at once, and when its app is gone the panel offers it in its place, also without a history.

const std = @import("std");
const zui = @import("zui");
const kit = @import("kit.zig");
const words_mod = @import("notify_words.zig");
const markup = @import("markup");
const file = @import("clip_file.zig");
const work_mod = @import("clip_work.zig");
const line_mod = @import("clip_line.zig");
const newId = @import("pictures").named.newId;
const App = @import("app.zig").App;
const Window = @import("desk.zig").Window;
const Work = work_mod.Work;
const Blob = work_mod.Blob;
const Made = work_mod.Made;
const Image = zui.draw.canvas.Image;
const Allocator = std.mem.Allocator;
const eql = std.mem.eql;
const second = std.time.ns_per_s;

/// So long after the last change it is written, and so long after the first one at the latest.
const rest = 3 * second;
const longest = 15 * second;
/// So much may wait for that; more is written at once.
const most_waiting = 32 << 20;
/// All together, on the disk or, if nothing is to stay, in memory. The oldest go first.
const most_on_disk = 256 << 20;
const most_in_memory = 64 << 20;
/// So much of a text the list may show: more than two lines ever hold.
const most_shown = 400;

pub const Item = struct {
    number: u64,
    /// When it was copied: seconds since 1970.
    at: i64,
    /// Which copy it was. It only grows, so that a slow one still finds its place.
    turn: u64,
    facts: file.Facts,
    /// All its bytes, until they are on the disk.
    blob: ?*Blob,
    disk: enum { no, asked, yes } = .no,
    /// What is searched and shown.
    words: []const u8,
    color: ?u24 = null,
    /// It is in the list. One that isn't is only on the clipboard.
    listed: bool = false,

    seen: markup.Words = .{},
    lay: words_mod.Lay = .{},
    /// The preview, while the list is open.
    preview: struct { state: enum { none, coming, there, broken } = .none, w: u32 = 0, h: u32 = 0, pixels: []const u32 = &.{}, id: u64 = 0 } = .{},

    fn from(i: *const Item) work_mod.From {
        return if (i.blob) |b| .{ .memory = b.hold() } else .{ .disk = i.number };
    }
};

pub const Clip = struct {
    gpa: Allocator,
    line: line_mod.Line = .{},
    /// Null until the window program offers its line, and in tests.
    work: ?*Work = null,
    folder: ?zui.os.sys.Path = null,
    /// The newest first.
    items: std.ArrayList(*Item) = .empty,
    /// What was kept is in the list. Until then nothing is written.
    ready: bool = false,
    next: u64 = 1,
    /// Counts what is copied.
    turn: u64 = 0,

    // What is on the clipboard.
    /// An app has something there.
    theirs: bool = false,
    /// The last thing that was copied, if it may be offered again.
    current: ?*Item = null,
    /// Of which copy that is.
    current_turn: u64 = 0,
    /// Up to here nothing may be offered again: it was a password, or somebody emptied the clipboard.
    gone_turn: u64 = 0,
    /// Up to here nothing comes into the list any more: it was emptied.
    cleared_turn: u64 = 0,
    /// The copy that is there now.
    there_turn: u64 = 0,
    /// What we put there.
    offered: ?*Item = null,
    /// The window program said that an app emptied it.
    emptied: bool = false,
    /// The copies that are being read.
    reads: std.ArrayList(u64) = .empty,
    /// What is there waits until one of those is done.
    waits: bool = false,

    /// What Settings asked for last (`Prefs.clip.cleared`), and what it was then.
    cleared: u64 = 0,
    stay: bool = false,
    save_at: ?u64 = null,
    save_from: u64 = 0,
    /// So many are in the list, as Settings was last told.
    told: ?usize = null,

    // The window.
    field: zui.Field = .{},
    found: std.ArrayList(*Item) = .empty,
    pick: ?usize = null,
    scroll: kit.Scroll = .{},
    /// Pixels that may still be in a picture that is shown.
    dead: std.ArrayList([]const u32) = .empty,
    /// What was done last, for the tests.
    pasted: enum { no, usual, terminal, only_copied } = .no,

    pub fn init(gpa: Allocator, choices: anytype) Clip {
        return .{ .gpa = gpa, .cleared = choices.clip.cleared, .stay = choices.clip.stay };
    }
    /// With the line there, the history begins.
    pub fn start(c: *Clip, folder: ?zui.os.sys.Path, line: line_mod.Line) !void {
        c.folder = folder;
        c.line = line;
        const w = try Work.start(c.gpa, folder);
        c.work = w;
        if (c.stay) return w.ask(.load);
        w.ask(.wipe) catch {};
        c.ready = true;
    }
    /// What isn't on the disk yet is written first.
    pub fn deinit(c: *Clip) void {
        if (c.save_at != null) c.save();
        if (c.work) |w| w.stop();
        c.work = null;
        if (c.offered) |i| if (!i.listed and c.current != i) c.free(i);
        if (c.current) |i| if (!i.listed) c.free(i);
        for (c.items.items) |i| c.free(i);
        c.items.deinit(c.gpa);
        c.found.deinit(c.gpa);
        c.reads.deinit(c.gpa);
        c.field.deinit(c.gpa);
        c.bury();
        c.dead.deinit(c.gpa);
    }
    fn free(c: *Clip, i: *Item) void {
        c.gpa.free(i.preview.pixels);
        c.gpa.free(i.words);
        if (i.blob) |b| b.drop();
        c.gpa.destroy(i);
    }
    /// Nobody has it any more: its file goes too.
    fn release(c: *Clip, i: *Item) void {
        if (i.listed or c.current == i or c.offered == i) return;
        if (i.disk != .no) c.ask(.{ .remove = i.number });
        c.dropPreview(i);
        c.free(i);
    }
    fn ask(c: *Clip, j: work_mod.Job) void {
        if (c.work) |w| w.ask(j) catch {};
    }
    /// Between two pictures: nothing shows them any more.
    pub fn bury(c: *Clip) void {
        for (c.dead.items) |p| c.gpa.free(p);
        c.dead.clearRetainingCapacity();
    }
    fn dropPreview(c: *Clip, i: *Item) void {
        if (i.preview.pixels.len > 0) c.dead.append(c.gpa, i.preview.pixels) catch return;
        i.preview = .{};
    }

    // ── what the window program says ─────────────────────────────────────────────────────────

    pub fn heard(c: *Clip, app: *App, e: line_mod.Event) void {
        switch (e) {
            .there => {
                c.emptied = false;
                c.theirs = true;
                c.turn += 1;
                c.there_turn = c.turn;
                c.waits = true;
                c.fetch(app);
            },
            .ours => {
                c.emptied = false;
                c.theirs = false;
            },
            .nothing => {
                c.theirs = false;
                c.waits = false;
                if (c.emptied) c.forget();
                c.emptied = false;
                c.settle();
            },
            .send => |s| {
                const i = c.offered orelse return zui.os.sys.close(s.fd);
                const form = i.facts.form(s.kind) orelse return zui.os.sys.close(s.fd);
                if (c.work == null) return zui.os.sys.close(s.fd);
                c.ask(.{ .give = .{ .from = i.from(), .form = form, .fd = s.fd } });
            },
            .cancelled => c.unoffer(),
        }
    }
    fn unoffer(c: *Clip) void {
        const i = c.offered orelse return;
        c.offered = null;
        c.release(i);
    }
    /// What was there up to now doesn't come back.
    fn forget(c: *Clip) void {
        c.gone_turn = c.turn;
        const i = c.current orelse return;
        c.current = null;
        c.later(false);
        c.release(i);
    }
    fn setCurrent(c: *Clip, i: *Item, turn: u64) void {
        const was = c.current;
        c.current = i;
        c.current_turn = turn;
        if (was) |w| if (w != i) c.release(w);
    }

    /// Reads what is there, as soon as there is room for it.
    fn fetch(c: *Clip, app: *App) void {
        if (!c.waits or c.reads.items.len >= work_mod.most_reads) return;
        c.waits = false;
        if (c.work == null) return;
        c.reads.ensureUnusedCapacity(c.gpa, 1) catch return;
        const o = &c.line.there;
        if (o.hint != .none and !app.choices().clip.secrets) {
            const fd = c.line.askHint() catch return c.forget();
            c.work.?.ask(.{ .hint = .{ .turn = c.there_turn, .fd = fd } }) catch return c.forget();
            return c.reads.appendAssumeCapacity(c.there_turn);
        }
        c.read(o);
    }
    fn read(c: *Clip, o: *const line_mod.Offer) void {
        const main: file.Kind, const beside: [2]file.Kind, const what: file.What = if (o.comes(.uris))
            .{ .uris, .{ .files, .text }, .files }
        else if (o.comes(.text))
            .{ .text, .{ .html, .html }, .text }
        else if (o.comes(.png))
            .{ .png, .{ .html, .html }, .picture }
        else if (o.comes(.jpeg))
            .{ .jpeg, .{ .html, .html }, .picture }
        else
            // Something only its app knows how to paste.
            return;
        var ends: [work_mod.most_ends]work_mod.End = undefined;
        ends[0] = .{ .kind = main, .fd = c.line.ask(main) catch return };
        var n: usize = 1;
        for (beside[0..if (beside[0] == beside[1]) 1 else 2]) |k| if (o.comes(k)) {
            ends[n] = .{ .kind = k, .fd = c.line.ask(k) catch break };
            n += 1;
        };
        c.work.?.ask(.{ .read = .{ .turn = c.there_turn, .what = what, .ends = ends, .count = n } }) catch return;
        c.reads.appendAssumeCapacity(c.there_turn);
    }

    /// The app is gone: what it had is offered by us.
    pub fn settle(c: *Clip) void {
        if (c.theirs or !c.ready or c.waits) return;
        // The last one is still on its way.
        for (c.reads.items) |t| if (t == c.there_turn) return;
        const i = c.current orelse return;
        if (c.offered != i) c.offer(i, false);
    }
    fn offer(c: *Clip, i: *Item, picked: bool) void {
        const was = c.offered;
        c.line.put(i.facts.forms[0..i.facts.count], if (picked) .instead else .if_empty) catch return;
        c.offered = i;
        if (was) |w| if (w != i) c.release(w);
    }

    // ── what the thread says ─────────────────────────────────────────────────────────────────

    /// True: there is something new to see.
    pub fn take(c: *Clip, app: *App) bool {
        const w = c.work orelse return false;
        _ = w.done.take();
        var any = false;
        while (w.next()) |n| {
            any = true;
            switch (n) {
                .loaded => |l| c.loaded(app, l),
                .made => |m| {
                    c.answered(m.turn);
                    if (m.thing) |thing| c.made(app, m.turn, thing);
                    c.fetch(app);
                    c.settle();
                },
                .hint => |h| {
                    c.answered(h.turn);
                    if (h.secret) {
                        if (h.turn == c.there_turn) c.forget() else c.gone_turn = @max(c.gone_turn, h.turn);
                    } else if (h.turn == c.there_turn and c.theirs) {
                        c.reads.ensureUnusedCapacity(c.gpa, 1) catch continue;
                        c.read(&c.line.there);
                    }
                    c.fetch(app);
                    c.settle();
                },
                .looked => |l| {
                    const i = c.find(l.number) orelse {
                        c.gpa.free(l.pixels);
                        continue;
                    };
                    if (i.preview.state != .coming or i.preview.w != l.w or i.preview.h != l.h) {
                        c.gpa.free(l.pixels);
                        continue;
                    }
                    i.preview.state = if (l.pixels.len > 0) .there else .broken;
                    i.preview.pixels = l.pixels;
                    i.preview.id = newId();
                },
                .kept => |k| {
                    const i = c.find(k.number) orelse continue;
                    // It may be asked to stay in memory again by now.
                    if (i.disk != .asked) continue;
                    i.disk = if (k.good) .yes else .no;
                    if (!k.good) continue;
                    if (i.blob) |b| b.drop();
                    i.blob = null;
                },
            }
        }
        return any;
    }
    pub fn answered(c: *Clip, turn: u64) void {
        for (c.reads.items, 0..) |t, k| if (t == turn) {
            _ = c.reads.orderedRemove(k);
            return;
        };
    }
    fn find(c: *Clip, number: u64) ?*Item {
        for (c.items.items) |i| if (i.number == number) return i;
        for ([_]?*Item{ c.current, c.offered }) |q| if (q) |i| if (i.number == number) return i;
        return null;
    }

    fn loaded(c: *Clip, app: *App, l: file.Loaded) void {
        var mine = l;
        defer mine.deinit(c.gpa);
        c.ready = true;
        const cleared = app.choices().clip.cleared;
        // It was emptied while there was no panel.
        const old = if (mine.cleared) |n| n != cleared else false;
        c.cleared = cleared;
        for (mine.list) |*o| {
            c.next = @max(c.next, o.number +| 1);
            if (old) {
                c.ask(.{ .remove = o.number });
                continue;
            }
            const i = c.gpa.create(Item) catch continue;
            i.* = .{ .number = o.number, .at = if (o.at == 0) app.wall else o.at, .turn = 0, .facts = o.facts, .blob = null, .disk = .yes, .words = o.words, .listed = true };
            c.items.append(c.gpa, i) catch {
                c.gpa.destroy(i);
                continue;
            };
            o.words = &.{};
            dress(i);
        }
        if (old) c.later(true);
        if (!old and mine.there and c.current == null and c.gone_turn == 0 and c.items.items.len > 0 and c.turn <= 1) c.setCurrent(c.items.items[0], 0);
        c.changed(app);
        c.settle();
    }
    fn dress(i: *Item) void {
        var n = @min(i.words.len, most_shown);
        while (n < i.words.len and n > 0 and i.words[n] & 0xc0 == 0x80) n -= 1;
        i.seen = .{ .text = i.words[0..n] };
        i.color = if (i.facts.what == .text) file.colorOf(i.words) else null;
    }

    /// An app copied this. Takes what it is given.
    pub fn made(c: *Clip, app: *App, turn: u64, m: Made) void {
        const p = &app.choices().clip;
        const fresh = turn > c.current_turn and turn > c.gone_turn;
        const shows = p.on and turn > c.cleared_turn and (m.facts.what != .picture or p.pictures) and (m.facts.what == .picture or m.words.len > 0);
        if (!fresh and !shows) return m.deinit(c.gpa);
        const same = for (c.items.items) |q| {
            if (q.facts.same(&m.facts)) break q;
        } else null;
        const i = same orelse blk: {
            const i = c.gpa.create(Item) catch return m.deinit(c.gpa);
            i.* = .{ .number = c.next, .at = app.wall, .turn = turn, .facts = m.facts, .blob = m.blob, .words = m.words };
            c.next += 1;
            dress(i);
            break :blk i;
        };
        if (same != null) {
            // The first thing we hear of was there before us: that is no new copy.
            const again = turn > 1 or i.turn > 0;
            // It may come with other forms now, from another app.
            const other = !eqlForms(&i.facts, &m.facts);
            if (other) {
                if (i.disk != .no) c.ask(.{ .remove = i.number });
                c.dropPreview(i);
                if (i.blob) |b| b.drop();
                c.gpa.free(i.words);
                i.number = c.next;
                c.next += 1;
                i.disk = .no;
                i.facts = m.facts;
                i.blob = m.blob;
                i.words = m.words;
                i.lay = .{};
                dress(i);
            } else m.deinit(c.gpa);
            if (shows and again and turn > i.turn) {
                i.turn = turn;
                i.at = app.wall;
                c.place(i);
            }
            if (other or again) c.later(i.blob != null);
        }
        if (fresh) c.setCurrent(i, turn);
        if (same == null and shows) {
            c.items.ensureUnusedCapacity(c.gpa, 1) catch return c.release(i);
            i.listed = true;
            c.items.insertAssumeCapacity(0, i);
            c.place(i);
            // It may be the oldest of too many itself, and is gone then.
            c.trim(p.most);
            c.later(true);
        }
        c.changed(app);
    }
    fn eqlForms(a: *const file.Facts, b: *const file.Facts) bool {
        if (a.count != b.count) return false;
        for (a.forms[0..a.count], b.forms[0..b.count]) |x, y| if (x.kind != y.kind or x.len != y.len) return false;
        return true;
    }
    /// Among the others by its turn.
    fn place(c: *Clip, i: *Item) void {
        const k = std.mem.findScalar(*Item, c.items.items, i) orelse return;
        _ = c.items.orderedRemove(k);
        const at = for (c.items.items, 0..) |q, n| {
            if (q.turn <= i.turn) break n;
        } else c.items.items.len;
        c.items.insertAssumeCapacity(at, i);
    }
    /// Lets the oldest go, when there are too many or they are too large together. Never the newest.
    fn trim(c: *Clip, most: usize) void {
        var sum: u64 = 0;
        const all: u64 = if (c.stay) most_on_disk else most_in_memory;
        var n: usize = 0;
        for (c.items.items) |i| {
            sum += i.facts.size;
            if (n > 0 and (n >= most or sum > all)) break;
            n += 1;
        }
        while (c.items.items.len > n) c.unlist(c.items.items[c.items.items.len - 1]);
    }
    fn unlist(c: *Clip, i: *Item) void {
        const k = std.mem.findScalar(*Item, c.items.items, i) orelse return;
        _ = c.items.orderedRemove(k);
        for (c.found.items, 0..) |q, n| if (q == i) {
            _ = c.found.orderedRemove(n);
            break;
        };
        i.listed = false;
        c.release(i);
    }

    // ── what the person does ─────────────────────────────────────────────────────────────────

    /// Puts it on the clipboard, and into the app in use.
    pub fn choose(c: *Clip, app: *App, i: *Item) void {
        if (!(c.theirs and c.current == i and c.current_turn == c.there_turn)) {
            c.turn += 1;
            c.setCurrent(i, c.turn);
            c.waits = false;
            c.theirs = false;
            c.offer(i, true);
        } else c.turn += 1;
        i.turn = c.turn;
        i.at = app.wall;
        c.place(i);
        c.later(false);
        const w = app.desk.active();
        const how: Paste = if (w) |q| pasteOf(app, q) else .nothing;
        app.close();
        c.pasted = switch (how) {
            .usual => .usual,
            .terminal => .terminal,
            .nothing => .only_copied,
        };
        if (how != .nothing) app.desk.paste(w.?.number, how == .terminal);
        app.note("copy", i.words[0..@min(i.words.len, 200)]);
    }

    /// A copy of our own is on its way (shot.zig). Its number: what is copied from now on is newer.
    pub fn reserve(c: *Clip) u64 {
        c.turn += 1;
        return c.turn;
    }
    /// Here it is. It goes onto the clipboard, unless something newer was copied. True: it can be pasted.
    pub fn given(c: *Clip, app: *App, turn: u64, m: Made) bool {
        c.made(app, turn, m);
        const i = c.current orelse return false;
        if (c.current_turn != turn or c.turn != turn) return false;
        c.waits = false;
        c.theirs = false;
        c.offer(i, true);
        return c.offered == i and (c.line.conn != null or !app.live);
    }

    /// What is taken out of the list isn't offered by us any more either.
    pub fn remove(c: *Clip, app: *App, i: *Item) void {
        const n = std.mem.findScalar(*Item, c.found.items, i);
        c.disown(i);
        c.unlist(i);
        c.later(false);
        if (c.pick) |p| if (n) |k| {
            c.pick = if (c.found.items.len == 0) null else @min(c.found.items.len - 1, if (k < p) p - 1 else p);
        };
        app.stir();
    }
    fn disown(c: *Clip, i: *Item) void {
        if (c.offered == i) {
            c.line.clear() catch {};
            c.offered = null;
        }
        if (c.current == i) c.current = null;
        c.release(i);
    }

    /// Everything goes, and what an app has on the clipboard right now with it.
    pub fn clear(c: *Clip, app: *App) void {
        c.line.empty() catch {};
        if (c.current) |i| c.disown(i);
        if (c.offered) |i| c.disown(i);
        c.gone_turn = c.turn;
        c.cleared_turn = c.turn;
        while (c.items.items.len > 0) c.unlist(c.items.items[c.items.items.len - 1]);
        c.later(true);
        c.changed(app);
    }

    /// The choices are others now.
    pub fn chosen(c: *Clip, app: *App) void {
        const p = &app.choices().clip;
        if (p.stay != c.stay and c.ready) {
            c.stay = p.stay;
            if (!c.stay) c.recall();
            c.later(true);
        }
        if (p.cleared != c.cleared and c.ready) {
            c.cleared = p.cleared;
            c.clear(app);
        }
        c.changed(app);
    }
    /// From the disk into memory, the newest first, as much as may be there.
    fn recall(c: *Clip) void {
        var sum: u64 = 0;
        var full = false;
        var k: usize = 0;
        while (k < c.items.items.len) {
            const i = c.items.items[k];
            sum += i.facts.size;
            full = full or (k > 0 and sum > most_in_memory);
            if (full or !c.bring(i)) {
                if (c.current == i) c.current = null;
                i.disk = .no;
                c.unlist(i);
            } else k += 1;
        }
        for ([_]?*Item{ c.current, c.offered }) |q| if (q) |i| if (!i.listed) {
            _ = c.bring(i);
        };
        c.ask(.wipe);
    }
    fn bring(c: *Clip, i: *Item) bool {
        i.disk = .no;
        if (i.blob != null) return true;
        const size: usize = @intCast(i.facts.size);
        const room = work_mod.roomFor(c.gpa, size);
        const fd = file.openThing(&(c.folder orelse return false), i.number) catch return false;
        defer zui.os.sys.close(fd);
        const bytes = room.alloc(u8, size) catch return false;
        const n = file.readAt(fd, bytes, 0) catch 0;
        i.blob = if (n == size) Blob.make(c.gpa, bytes) catch null else null;
        if (i.blob == null) room.free(bytes);
        return i.blob != null;
    }

    // ── the disk ─────────────────────────────────────────────────────────────────────────────

    /// Something is to be written. `more`: there is more than before.
    fn later(c: *Clip, more: bool) void {
        if (!c.stay or c.work == null) return;
        const now = zui.os.sys.monoNs();
        if (c.save_at == null) c.save_from = now;
        c.save_at = @min(now + rest, c.save_from + longest);
        if (!more) return;
        var waiting: u64 = 0;
        for (c.items.items) |i| if (i.disk == .no) {
            waiting += i.facts.size;
        };
        if (waiting > most_waiting) c.save_at = now;
    }
    pub fn save(c: *Clip) void {
        c.save_at = null;
        if (!c.stay or !c.ready) return;
        const list = c.gpa.alloc(file.Entry, c.items.items.len) catch return;
        defer c.gpa.free(list);
        for (c.items.items, list) |i, *e| {
            e.* = .{ .number = i.number, .at = i.at };
            if (i.disk == .no) if (i.blob) |b| {
                i.disk = .asked;
                c.ask(.{ .keep = .{ .number = i.number, .blob = b.hold() } });
            };
        }
        const there = c.current != null and list.len > 0 and c.current == c.items.items[0];
        c.ask(.{ .order = file.packIndex(c.gpa, .{ .there = there, .cleared = c.cleared, .list = list }) catch return });
    }
    /// Gives back when it wants to be called again.
    pub fn step(c: *Clip, app: *App) ?u64 {
        if (c.save_at) |at| if (app.time >= at) c.save();
        if (c.told != c.items.items.len) c.tell(app);
        return c.save_at;
    }
    /// For Settings: how many there are.
    fn tell(c: *Clip, app: *App) void {
        if (!c.ready) return;
        c.told = c.items.items.len;
        if (!app.live) return;
        const path = countPath(app.env) orelse return;
        var b: [16]u8 = undefined;
        zui.os.private_file.replaceQuick(path.slice(), std.fmt.bufPrint(&b, "{d}\n", .{c.items.items.len}) catch return) catch {};
    }

    // ── the window ───────────────────────────────────────────────────────────────────────────

    pub fn opened(c: *Clip, app: *App) void {
        c.field.set(c.gpa, "", 0);
        c.scroll = .{};
        c.search(app);
    }
    /// The large pixels are only there while somebody looks.
    pub fn closed(c: *Clip) void {
        for (c.items.items) |i| c.dropPreview(i);
        c.found.clearRetainingCapacity();
        c.pick = null;
    }
    /// The list is another one.
    fn changed(c: *Clip, app: *App) void {
        if (app.open != .clipboard) return;
        const was = if (c.pick) |p| (if (p < c.found.items.len) c.found.items[p] else null) else null;
        c.look(app);
        c.pick = if (was) |w| std.mem.findScalar(*Item, c.found.items, w) else null;
        app.stir();
    }
    /// Something was typed.
    pub fn search(c: *Clip, app: *App) void {
        c.look(app);
        c.pick = null;
        c.scroll.to = 0;
        c.scroll.at.jump(0) catch {};
        app.stir();
    }
    pub fn searching(c: *const Clip) bool {
        return std.mem.trim(u8, c.field.text(), " ").len > 0;
    }
    fn look(c: *Clip, app: *const App) void {
        c.found.clearRetainingCapacity();
        const p = &app.choices().clip;
        if (!p.on) return;
        const words = std.mem.trim(u8, c.field.text(), " ");
        var n: usize = 0;
        for (c.items.items) |i| {
            if (i.facts.what == .picture and !p.pictures) continue;
            if (n == p.most) break;
            n += 1;
            if (words.len == 0 or has(if (i.facts.what == .picture) "screenshot picture" else i.words, words)) c.found.append(c.gpa, i) catch return;
        }
    }

    pub const Key = enum { up, down, page_up, page_down, enter, delete };

    /// True: it was for the list, not for the field.
    pub fn key(c: *Clip, app: *App, k: Key) bool {
        const n = c.found.items.len;
        if (k == .delete) {
            const p = c.pick orelse return false;
            if (p < n) c.remove(app, c.found.items[p]);
            c.reveal(app);
            return true;
        }
        if (n == 0) return true;
        if (k == .enter) {
            c.choose(app, c.found.items[@min(n - 1, c.pick orelse 0)]);
            return true;
        }
        c.pick = if (c.pick) |p| switch (k) {
            .up => p -| 1,
            .down => @min(n - 1, p + 1),
            .page_up => p -| 8,
            .page_down => @min(n - 1, p + 8),
            else => unreachable,
        } else 0;
        c.reveal(app);
        app.stir();
        return true;
    }
    /// The picked one comes into sight.
    fn reveal(c: *Clip, app: *App) void {
        const p = c.pick orelse return;
        const s = &c.scroll;
        const y = @import("clip_view.zig").placeOf(app, p);
        s.to = if (y[0] < s.to) y[0] else if (y[1] > s.to + s.area.h) y[1] - s.area.h else s.to;
    }

    /// The preview at this size, if it is there already.
    pub fn previewOf(c: *Clip, i: *Item, w: u32, h: u32) ?Image {
        const q = &i.preview;
        if (q.state != .none and (q.w != w or q.h != h)) c.dropPreview(i);
        switch (q.state) {
            .there => return .{ .pixels = q.pixels, .width = w, .height = h, .id = q.id },
            .coming, .broken => return null,
            .none => {},
        }
        const form = i.facts.form(.preview) orelse return null;
        const work = c.work orelse return null;
        work.ask(.{ .look = .{ .from = i.from(), .form = form, .number = i.number, .w = w, .h = h } }) catch return null;
        q.* = .{ .state = .coming, .w = w, .h = h };
        return null;
    }
};

pub fn countPath(env: zui.os.sys.Environ) ?zui.os.sys.Path {
    return zui.os.sys.Path.join(&.{ env.folder("XDG_RUNTIME_DIR") orelse return null, "ryo-clipboard" }) catch null;
}

/// Whether `words` are in there, large or small.
pub fn has(all: []const u8, words: []const u8) bool {
    for (words) |b| {
        if (b >= 0x80) break;
    } else return std.ascii.findIgnoreCase(all, words) != null;
    var i: usize = 0;
    while (i < all.len) : (i += std.unicode.utf8ByteSequenceLength(all[i]) catch 1) if (starts(all[i..], words)) return true;
    return false;
}
fn starts(all: []const u8, words: []const u8) bool {
    var a: std.unicode.Utf8Iterator = .{ .bytes = all, .i = 0 };
    var b: std.unicode.Utf8Iterator = .{ .bytes = words, .i = 0 };
    while (b.nextCodepoint()) |x| if (small(a.nextCodepoint() orelse return false) != small(x)) return false;
    return true;
}
/// The small letter of a large one, in the alphabets that have them.
fn small(c: u21) u21 {
    return switch (c) {
        'A'...'Z', 0xc0...0xd6, 0xd8...0xde, 0x391...0x3a1, 0x3a3...0x3ab, 0x410...0x42f => c + 32,
        0x400...0x40f => c + 80,
        0x100...0x12f, 0x132...0x137, 0x14a...0x177, 0x460...0x481, 0x48a...0x4bf, 0x4d0...0x52f, 0x1e00...0x1e95, 0x1ea0...0x1eff => c | 1,
        0x139...0x148, 0x179...0x17e => if (c & 1 == 1) c + 1 else c,
        0x178 => 0xff,
        0x386 => 0x3ac,
        0x388...0x38a => c + 37,
        0x38c => 0x3cc,
        0x38e, 0x38f => c + 63,
        else => c,
    };
}

pub const Paste = enum { usual, terminal, nothing };

/// How a window takes what is pasted. A terminal wants Shift too; and where Ctrl+V means something else,
/// it is only copied.
fn pasteOf(app: *const App, w: *const Window) Paste {
    const known = app.apps.owner(w.app);
    if (known) |a| if (a.emulator) return .terminal;
    for ([_][]const u8{ w.app, if (known) |a| a.id else w.app }) |id| {
        const name = id[if (std.mem.findScalarLast(u8, id, '.')) |i| i + 1 else 0..];
        for (terminals) |n| if (std.ascii.eqlIgnoreCase(n, name)) return .terminal;
        for ([_][]const u8{ "emacs", "gvim", "neovide" }) |n| if (std.ascii.startsWithIgnoreCase(name, n)) return .nothing;
    }
    return .usual;
}
/// Those that don't always say so themselves.
const terminals = [_][]const u8{ "ghostty", "konsole", "kitty", "foot", "footclient", "alacritty", "wezterm", "ptyxis", "console", "terminal", "gnome-terminal", "gnome-terminal-server", "xfce4-terminal", "terminator", "tilix", "yakuake", "blackbox", "rio", "contour", "st", "urxvt" };

test {
    _ = @import("clip_tests.zig");
}
