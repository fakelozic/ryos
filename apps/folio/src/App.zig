//! The open files, the view, and what keys, typed text, clicks, the wheel and the window's close
//! button do to them. No Wayland here: platform/Window.zig feeds it, and tests drive it directly or
//! through a scripted seat.
//!
//! **Pasting** never waits: another app's text can take a moment to come. Until it is here, what is
//! typed is kept and given to the editor after it, so everything lands in the order it was typed.
//! Escape drops the paste.
//!
//! **Saving** runs here, on the UI thread, and waits for the disk. A worker thread comes later
//! (PLAN.md §3, "Disk, conflicts and recovery"); for one small note a save takes well under a
//! frame. The save function is a field so tests can make every save error happen.
//!
//! **Closing** is never silent while the document has unsaved changes: the compositor's close
//! button and the tab's × ask "Save changes to binsar.md?" (Save, Discard, Cancel; keys s, d, c
//! and Escape). `:q!` is the one way to close without asking, as in Vim.
//!
//! **Unsaved text** is copied to folio's own folder while it is typed (Recovery.zig). A copy left by
//! a folio that died is offered when its file is opened: Restore puts it in as one step to undo,
//! Later leaves it for the next time. Nothing on the disk changes by it.

const std = @import("std");
const zui = @import("zui");
const core = @import("core");
const Tab = @import("Tab.zig");
const Recovery = @import("Recovery.zig");
const View = @import("view/View.zig");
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

pub const Question = enum {
    /// Save before closing?
    close,
    /// Put back what an earlier folio didn't save?
    restore,

    fn labels(q: Question) *const [3][]const u8 {
        return switch (q) {
            .close => &.{ "Save", "Discard", "Cancel" },
            .restore => &.{ "Restore", "Discard", "Later" },
        };
    }
};

/// How often the text scrolls while a selection is dragged past the editor's edge.
const autoscroll_ns: u64 = 16 * std.time.ns_per_ms;

gpa: std.mem.Allocator,
io: Io,
/// The folder the tabs' paths are relative to.
dir: Io.Dir,
/// Registers, the last search and the Vim switch, for every tab.
shared: Shared,
tabs: std.ArrayList(*Tab) = .empty,
/// The one in front.
tab: *Tab,
view: View,
save_fn: SaveFn = disk.save,
/// A question, when one is up: the answer selected, and what it is about.
prompt: ?View.Choice = null,
question: Question = .close,
/// Copies of unsaved text (`useRecovery`), and the ones a folio before this left.
recovery: ?Recovery = null,
left: ?Recovery.Left = null,
/// A copy couldn't be written, and the person was told.
troubled: bool = false,
/// Set when the window should close.
quit: bool = false,
/// Set when the view must be drawn again; the window clears it.
changed: bool = true,
/// The serial of the last key the prompt took. What that press types never reaches the editor,
/// nor, once the prompt has gone, its repeats: holding Enter on Cancel must not type newlines
/// afterwards. A repeat and its text carry the press's serial; the next press has its own.
taken: ?u32 = null,
clip: ?Clip = null,
/// A paste whose text is on its way.
waiting: ?Editor.Paste = null,
/// What was typed since, in order.
queue: std.ArrayList(core.Input) = .empty,
/// A selection being dragged: where the pointer is, and when the text scrolls on.
drag: ?struct { x: f32, y: f32, due: ?u64 = null } = null,

/// Opens a document holding `bytes` (a whole file, copied) in place. `identity` is null for a
/// file that doesn't exist yet. `fonts` hold the regular and the bold face.
pub fn init(a: *App, gpa: std.mem.Allocator, io: Io, dir: Io.Dir, path: []const u8, bytes: []const u8, identity: ?disk.Identity, fonts: *const zui.text.Fonts, font_name: []const u8) !void {
    a.* = .{
        .gpa = gpa,
        .io = io,
        .dir = dir,
        .shared = .init(gpa),
        .tab = undefined,
        .view = .init(gpa, fonts, font_name),
    };
    errdefer {
        a.tabs.deinit(gpa);
        a.shared.deinit();
        a.view.deinit();
    }
    a.tab = try a.addTab(path, bytes, identity);
}

pub fn deinit(a: *App) void {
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
    a.view.deinit();
    a.shared.deinit();
    a.* = undefined;
}

fn addTab(a: *App, path: []const u8, bytes: []const u8, identity: ?disk.Identity) !*Tab {
    try a.tabs.ensureUnusedCapacity(a.gpa, 1);
    const t = try a.gpa.create(Tab);
    errdefer a.gpa.destroy(t);
    var buf: [4096]u8 = undefined;
    const folder = (if (a.dir.handle == std.posix.AT.FDCWD) sys.currentFolder(&buf) else sys.pathOf(a.dir.handle, &buf)) catch "";
    try t.init(a.gpa, &a.shared, folder, path, bytes, identity);
    t.ed.rows = .{ .ctx = a, .move = rowMove, .edge = rowEdge };
    a.tabs.appendAssumeCapacity(t);
    return t;
}

// The rows of the text are the view's.

fn rowMove(ctx: *anyopaque, at: usize, by: isize, x: *?f32) usize {
    const a: *App = @ptrCast(@alignCast(ctx));
    a.view.sync(&a.tab.doc);
    return a.view.rowMove(&a.tab.doc, at, by, x);
}

fn rowEdge(ctx: *anyopaque, at: usize, end: bool) usize {
    const a: *App = @ptrCast(@alignCast(ctx));
    a.view.sync(&a.tab.doc);
    return a.view.rowEdge(&a.tab.doc, at, end);
}

/// The window's title: "binsar.md — folio", and "binsar.md * — folio" while there are unsaved
/// changes, as KDE's apps show it (KXmlGui's caption ends in "[*]", which Qt turns into "*" for
/// a modified window: "notes.txt * — KWrite"). Review A13.
pub fn title(a: *const App, buf: []u8) []const u8 {
    const mark = if (a.tab.doc.dirty()) " *" else "";
    return std.fmt.bufPrint(buf, "{s}{s} \u{2014} folio", .{ a.tab.name, mark }) catch "folio";
}

/// The window's logical size changed.
pub fn resize(a: *App, width: f32, height: f32) void {
    a.view.resize(&a.tab.doc, width, height);
    a.after(true);
}

/// Fills `list` with the view.
pub fn paint(a: *App, list: *draw.List) !void {
    var buf: [300]u8 = undefined;
    const prompt: ?View.Prompt = if (a.prompt) |picked| .{ .title = a.questionText(&buf), .labels = a.question.labels(), .picked = picked } else null;
    try a.view.paint(list, .{ .doc = &a.tab.doc, .ed = &a.tab.ed, .name = a.tab.name, .label = a.tab.label, .prompt = prompt });
}

/// The last list painted is on screen now: clicks and the pointer go by it (`View.presented`).
pub fn presented(a: *App) void {
    a.view.presented();
}

// ── Keyboard ──

/// Text the seat committed (typed, composed or repeated), with the serial of the key that typed
/// it.
pub fn typed(a: *App, words: []const u8, serial: u32) void {
    if (a.taken == serial) return;
    // The prompt takes keys, not text.
    if (a.prompt != null) return;
    a.run(.{ .text = words });
}

/// A key pressed, repeated or released.
pub fn key(a: *App, k: *const input.KeyEvent) void {
    if (!k.down()) return;
    // The prompt's key repeats: for the prompt while it is up (holding Tab moves on), for nobody
    // once it has gone.
    if (k.state == .repeated and a.taken == k.serial and a.prompt == null) return;
    if (a.prompt) |choice| return a.promptKey(k, choice);
    const in = keys.translate(k) orelse return;
    a.run(in);
}

/// Gives the editor an input, or keeps it for after the paste that is on its way.
fn run(a: *App, in: core.Input) void {
    if (a.waiting == null) return a.give(in);
    if (in == .key and in.key.named == .escape) {
        if (a.clip) |c| c.drop(c.ctx);
        a.waiting = null;
        return a.goOn();
    }
    a.hold(in);
}

fn hold(a: *App, in: core.Input) void {
    const mine: core.Input = switch (in) {
        .text => |t| .{ .text = a.gpa.dupe(u8, t) catch return a.noMemory() },
        .key => in,
    };
    a.queue.append(a.gpa, mine) catch {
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
    while (a.waiting == null and a.queue.items.len > 0) {
        const in = a.queue.orderedRemove(0);
        defer if (in == .text) a.gpa.free(in.text);
        a.give(in);
    }
    a.after(true);
}

fn noMemory(a: *App) void {
    a.tab.ed.say(.err, "E342: OutOfMemory", .{});
    a.after(true);
}

fn give(a: *App, in: core.Input) void {
    var left = in;
    while (true) {
        const ed = &a.tab.ed;
        const got = ed.step(left) catch |err| {
            ed.say(.err, "E342: {s}", .{@errorName(err)});
            break;
        };
        switch (got.effect) {
            .none => {},
            .save => |s| if (a.save(s.force) and s.then_quit) a.leave(),
            .quit => a.leave(),
            .copy => |text| if (a.clip) |c| c.copy(c.ctx, text) catch |err| ed.say(.err, "The text couldn't be copied for other apps ({s})", .{@errorName(err)}),
            .paste => |p| a.paste(p),
        }
        if (got.rest.len == 0) break;
        left = .{ .text = got.rest };
        if (a.waiting != null) {
            // Ahead of anything else that waits: there is nothing yet.
            a.hold(left);
            break;
        }
    }
    a.after(true);
}

fn paste(a: *App, p: Editor.Paste) void {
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

fn putPaste(a: *App, text: []const u8, p: Editor.Paste) void {
    a.tab.ed.pasted(text, p) catch |err| a.pasteError(err);
}

fn pasteNone(a: *App) void {
    a.tab.ed.say(.info, "There is no text to paste", .{});
}

fn pasteError(a: *App, err: anyerror) void {
    switch (err) {
        error.TooBig => a.tab.ed.say(.err, "Nothing was pasted: it is over {d} MiB, more than folio opens", .{disk.max_bytes >> 20}),
        error.TimedOut => a.tab.ed.say(.err, "Nothing was pasted: the other app didn't send it", .{}),
        error.OutOfMemory => a.tab.ed.say(.err, "Nothing was pasted: there isn't enough memory", .{}),
        else => a.tab.ed.say(.err, "Nothing was pasted ({s})", .{@errorName(err)}),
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
    a.changed = true;
}

/// Turns the Vim keys on or off, for every tab.
pub fn toggleVim(a: *App) void {
    a.shared.vim_keys = !a.shared.vim_keys;
    for (a.tabs.items) |t| t.ed.vimChanged() catch {};
    a.after(true);
}

/// Brings the view up to date after the document or the cursor may have moved; with `reveal`,
/// scrolls the cursor into view.
pub fn after(a: *App, reveal: bool) void {
    const t = a.tab;
    a.view.sync(&t.doc);
    if (t.ed.place_row) |where| {
        t.ed.place_row = null;
        a.view.placeRow(&t.doc, t.ed.cursor, where);
    } else if (reveal) {
        // While a search is typed, the match it finds so far.
        a.view.reveal(&t.doc, if (t.ed.preview) |p| p.start else t.ed.cursor);
    }
    t.ed.view_rows = a.view.rowsShown();
    a.note(t);
    a.changed = true;
}

/// Tells the recovery copies that `t` may have changed.
fn note(a: *App, t: *Tab) void {
    if (a.quit) return;
    if (a.recovery) |*rec| rec.note(&t.copy, &t.doc, sys.monoNs());
}

// ── Pointer ──

/// What a press asks of the window.
pub const Press = enum { none, move };

/// How it was pressed: 2 for a double click, 3 for a triple one, and whether Shift was held.
pub const How = struct { count: u8 = 1, shift: bool = false };

/// The left button went down at window point (`x`, `y`).
pub fn press(a: *App, x: f32, y: f32, how: How) Press {
    a.drag = null;
    switch (a.target(x, y)) {
        .none => {},
        .choice => |c| a.answer(c),
        .close => a.closeAsked(),
        .bar => return .move,
        .badge => a.toggleVim(),
        // While a paste is on its way the cursor stays where that goes.
        .text => |at| if (a.waiting == null) {
            const ed = &a.tab.ed;
            switch (how.count) {
                0, 1 => ed.click(at, how.shift),
                2 => ed.selectAt(at, .word),
                else => ed.selectAt(at, .line),
            }
            a.drag = .{ .x = x, .y = y };
            // A click doesn't scroll: what was clicked is in view.
            a.after(false);
        },
    }
    return .none;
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
    const at = a.view.hit(&a.tab.doc, d.x, y);
    const before = .{ a.tab.ed.cursor, a.tab.ed.anchor };
    a.tab.ed.dragTo(at);
    if (before[0] != a.tab.ed.cursor or !std.meta.eql(before[1], a.tab.ed.anchor)) a.after(false);
}

/// The button came up, or the drag was taken away.
pub fn release(a: *App) void {
    a.drag = null;
}

/// Work that is due by the clock. Returns when to call again, or null.
pub fn tick(a: *App, now: u64) ?u64 {
    var next: ?u64 = null;
    for ([_]?u64{ a.scrollOn(now), a.keepCopies(now) }) |t| if (t) |at| {
        next = @min(next orelse at, at);
    };
    return next;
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
        a.tab.ed.say(.err, "Unsaved text can't be kept safe: {s}. Save your work", .{if (full) "the disk is full" else t.name});
        a.changed = true;
    }
    var all_kept = !failed;
    for (a.tabs.items) |tab| {
        if (rec.tick(&tab.copy, &tab.doc, tab.full, now)) |at| next = @min(next orelse at, at);
        if (rec.busy(&tab.copy) or tab.copy.since != null) all_kept = false;
    }
    if (all_kept) a.troubled = false;
    return next;
}

/// While a selection is dragged past the edge the text scrolls.
fn scrollOn(a: *App, now: u64) ?u64 {
    if (a.drag) |*d| if (d.due) |due| {
        if (now < due) return due;
        const r = a.view.editorRect();
        // Faster the farther out the pointer is.
        const out = if (d.y < r.y) d.y - r.y else @max(d.y - (r.y + r.h), 1);
        const most = 1.5 * a.view.m.line_h;
        a.view.scrollBy(&a.tab.doc, std.math.clamp(out * 0.2, -most, most));
        a.changed = true;
        a.selectToPointer();
        d.due = now + autoscroll_ns;
        return d.due;
    };
    return null;
}

/// What a press lands on.
const Target = union(enum) { none, choice: View.Choice, close, bar, badge, text: usize };

/// What is at window point (`x`, `y`) in the frame on screen (`View.onScreen`): what the person
/// saw when they clicked, even if a key has scrolled the view since (review A10).
fn target(a: *App, x: f32, y: f32) Target {
    const live = a.view.onScreen();
    defer a.view.back(live);
    // A close prompt not drawn yet can't be what the click was for (its Discard, unseen), and
    // one still on screen covers the text even once it is answered.
    if (a.prompt != null or a.view.promptOnScreen()) {
        if (a.prompt == null or !a.view.promptShown()) return .none;
        return if (a.view.promptAt(x, y)) |c| .{ .choice = c } else .none;
    }
    if (a.view.onTabClose(a.tab.name, x, y)) return .close;
    if (a.view.onBar(a.tab.name, x, y)) return .bar;
    if (a.view.badgeRect(a.tab.ed.mode, a.shared.vim_keys).contains(x, y)) return .badge;
    if (a.placesCursorNow(x, y)) return .{ .text = a.view.hit(&a.tab.doc, x, y) };
    return .none;
}

/// Whether a click at window point (`x`, `y`) places the cursor, in the frame on screen: on the
/// editor, with no prompt up and no `:` command being typed. Neovim ignores clicks while a
/// command is typed, on the text and on the command line alike (headless Neovim 0.13,
/// 2026-12-17).
pub fn placesCursor(a: *App, x: f32, y: f32) bool {
    const live = a.view.onScreen();
    defer a.view.back(live);
    return a.placesCursorNow(x, y);
}

/// Whether window point (`x`, `y`) is on the editor in the frame on screen.
fn overEditor(a: *App, x: f32, y: f32) bool {
    const live = a.view.onScreen();
    defer a.view.back(live);
    return a.view.editorRect().contains(x, y);
}

/// `placesCursor` in the layout in place.
fn placesCursorNow(a: *const App, x: f32, y: f32) bool {
    return a.prompt == null and a.tab.ed.mode != .command and a.view.editorRect().contains(x, y);
}

/// The pointer moved to window point (`x`, `y`): the prompt's buttons follow it, as the
/// reference's do on hover.
pub fn hover(a: *App, x: f32, y: f32) void {
    if (a.prompt == null or !a.view.promptShown()) return;
    const choice = c: {
        const live = a.view.onScreen();
        defer a.view.back(live);
        break :c a.view.promptAt(x, y) orelse return;
    };
    if (a.prompt.? == choice) return;
    a.prompt = choice;
    a.changed = true;
}

/// A wheel or a touchpad scrolled with the pointer at window point (`x`, `y`): `steps120` from a
/// wheel (120 a notch), else `dy` in logical pixels. Only over the editor, in the frame on
/// screen: the reference's scroller is the editor alone, not the bars (review A12). Scrolling
/// never moves the cursor.
pub fn wheel(a: *App, x: f32, y: f32, steps120: i32, dy: f32) void {
    if (a.prompt != null) return;
    if (!a.overEditor(x, y)) return;
    const px = if (steps120 != 0)
        @as(f32, @floatFromInt(steps120)) / 120 * rows_per_notch * a.view.m.line_h
    else
        dy;
    if (px == 0) return;
    const before = .{ a.view.top_line, a.view.top_y };
    a.view.scrollBy(&a.tab.doc, px);
    if (before[0] != a.view.top_line or before[1] != a.view.top_y) a.changed = true;
}

// ── Unsaved text of an earlier folio ──

/// Starts keeping copies of unsaved text, and looks for ones left behind. A copy of the open file
/// is offered. Once, after `init`; the app must not move after it.
pub fn useRecovery(a: *App, env: sys.Environ) void {
    a.recovery = .init(a.gpa, env);
    a.left = a.recovery.?.scan();
    a.offer();
}

/// Asks about the copy left of the file in front, unless it holds just what the file does.
fn offer(a: *App) void {
    const left = if (a.left) |*l| l else return;
    const t = a.tab;
    if (t.full.len == 0) return;
    while (left.of(t.full)) |i| {
        const id = t.identity orelse break;
        if (left.items.items[i].hash != id.hash) break;
        left.discard(i);
    } else return;
    a.question = .restore;
    a.prompt = .yes;
    a.changed = true;
}

fn restore(a: *App) void {
    const left = if (a.left) |*l| l else return;
    const t = a.tab;
    const i = left.of(t.full) orelse return;
    const found = &left.items.items[i];
    const text = found.read(a.gpa) catch |err| return t.ed.say(.err, "The unsaved text can't be read ({s}). It is still in {s}", .{ @errorName(err), found.copy });
    defer a.gpa.free(text);
    t.ed.takeFile(text) catch |err| return t.ed.say(.err, "The unsaved text couldn't be put back ({s})", .{@errorName(err)});
    a.recovery.?.adopt(left, i, &t.copy, t.doc.version);
    t.ed.say(.info, "Your unsaved text is back. Save to keep it", .{});
}

/// Folio has to stop: every text that isn't saved goes into its copy. Returns the first tab whose
/// text couldn't be kept there.
pub fn keepAll(a: *App) ?*Tab {
    var lost: ?*Tab = null;
    for (a.tabs.items) |t| {
        if (!t.doc.dirty()) continue;
        if (a.recovery) |*rec| if (rec.keepNow(&t.copy, &t.doc, t.full)) continue;
        if (lost == null) lost = t;
    }
    return lost;
}

// ── Questions ──

fn questionText(a: *const App, buf: []u8) []const u8 {
    const name = a.tab.name;
    return switch (a.question) {
        .close => std.fmt.bufPrint(buf, "Save changes to {s}?", .{name}) catch "Save changes?",
        .restore => t: {
            const i = a.left.?.of(a.tab.full) orelse break :t "";
            const newer = if (a.tab.identity) |id| id.mtime_ns > a.left.?.items.items[i].time else false;
            break :t (if (newer)
                std.fmt.bufPrint(buf, "{s} was changed after folio stopped. Restore its unsaved text?", .{name})
            else
                std.fmt.bufPrint(buf, "Restore unsaved text of {s}?", .{name})) catch "Restore the unsaved text?";
        },
    };
}

// ── Closing ──

/// Closes the window. What isn't saved now isn't wanted.
fn leave(a: *App) void {
    if (a.recovery) |*rec| for (a.tabs.items) |t| rec.forget(&t.copy);
    a.quit = true;
}

/// The compositor's close button (or the tab's ×): closes a clean document, asks about a dirty
/// one.
pub fn closeAsked(a: *App) void {
    if (a.prompt != null) return;
    if (!a.tab.doc.dirty()) return a.leave();
    a.question = .close;
    a.prompt = .yes;
    a.changed = true;
}

fn promptKey(a: *App, k: *const input.KeyEvent, choice: View.Choice) void {
    // Whatever the key types, and its repeats, belong to the prompt.
    a.taken = k.serial;
    if (k.mods.ctrl or k.mods.alt or k.mods.super) return;
    const sym = k.sym;
    const ks = input.keys.keysym;
    if (sym == ks.escape or k.key == .escape) return a.answer(.cancel);
    if (sym == ks.enter or sym == ks.kp_enter or k.key == .enter) return a.answer(choice);
    const i: u8 = @backingInt(choice);
    const back = (sym == ks.left_tab) or (sym == ks.tab and k.mods.shift) or sym == ks.up or k.isKey(.k);
    const on = (sym == ks.tab and !k.mods.shift) or sym == ks.down or k.isKey(.j);
    if (back) a.prompt = @fromBackingInt(@intCast(if (i == 0) 2 else i - 1));
    if (on) a.prompt = @fromBackingInt(@intCast(if (i == 2) 0 else i + 1));
    if (back or on) {
        a.changed = true;
        return;
    }
    for (a.question.labels(), 0..) |label, n| {
        const letter = std.meta.stringToEnum(input.keys.Key, &.{std.ascii.toLower(label[0])}) orelse continue;
        if (k.isKey(letter)) return a.answer(@fromBackingInt(@intCast(n)));
    }
}

/// Carries out the prompt's answer. Save closes only when the write succeeds; otherwise the
/// prompt goes and the status bar says why.
pub fn answer(a: *App, choice: View.Choice) void {
    a.prompt = null;
    a.changed = true;
    switch (a.question) {
        .close => switch (choice) {
            .yes => if (a.save(false)) a.leave(),
            .no => a.leave(),
            .cancel => {},
        },
        .restore => switch (choice) {
            .yes => a.restore(),
            .no => if (a.left) |*l| if (l.of(a.tab.full)) |i| l.discard(i),
            .cancel => a.tab.ed.say(.info, "The unsaved text is kept, and offered the next time", .{}),
        },
    }
    a.after(false);
}

// ── Saving ──

/// Writes the document. On success it is clean and the status bar says what was written, as
/// Vim does; on failure the buffer is kept as it was and the status bar says why.
pub fn save(a: *App, force: bool) bool {
    const state = a.tab.doc.state;
    const new = a.tab.identity == null;
    var report: disk.Report = .{};
    const id = a.save_fn(a.io, a.gpa, a.dir, a.tab.path, &a.tab.doc, a.tab.identity, .{ .force = force, .report = &report }) catch |err| {
        a.sayError(err, force);
        // A write in place that failed and couldn't put the old text back: say where it is.
        if (report.backup()) |b| a.tab.ed.say(.err, "\"{s}\" E667: Write failed, and the old text couldn't be put back. It is in {s}, beside the file", .{ a.tab.name, b });
        return false;
    };
    a.tab.identity = id;
    a.tab.doc.markSaved(state);
    a.note(a.tab);
    a.tab.ed.wrote(a.tab.name, new, id.size);
    if (report.unsynced) a.tab.ed.say(.err, "\"{s}\" written, but the disk didn't confirm it: it may not survive a power cut", .{a.tab.name});
    a.changed = true;
    return true;
}

fn sayError(a: *App, err: anyerror, forced: bool) void {
    const n = a.tab.name;
    switch (err) {
        error.ChangedOnDisk => a.tab.ed.say(.err, "WARNING: The file has been changed since reading it!!! Use :w! to write anyway", .{}),
        error.HardLinked => a.tab.ed.say(.err, "\"{s}\" has other hard links: a safe save would split them. Use :w! to write in place", .{n}),
        error.ReadOnlyFile => a.tab.ed.say(.err, "\"{s}\" E505: is read-only (add ! to override)", .{n}),
        error.FolderNotWritable => a.tab.ed.say(.err, "\"{s}\": its folder is read-only, so it can't be replaced safely. Use :w! to write in place", .{n}),
        error.AccessDenied, error.PermissionDenied, error.ReadOnlyFileSystem => a.tab.ed.say(.err, "\"{s}\" E212: Can't open file for writing", .{n}),
        // `:w!` writes in place, which needs room only for what the text grew by.
        error.NoSpaceLeft, error.DiskQuota => if (forced)
            a.tab.ed.say(.err, "\"{s}\" E514: Write error (file system full?)", .{n})
        else
            a.tab.ed.say(.err, "\"{s}\" E514: Write error (file system full?). Use :w! to write in place", .{n}),
        error.IsDir => a.tab.ed.say(.err, "\"{s}\" E502: is a directory", .{n}),
        error.NotSupported => a.tab.ed.say(.err, "\"{s}\" can't be saved safely here (no replace by rename). Use :w! to write in place", .{n}),
        error.OutOfMemory => a.tab.ed.say(.err, "E342: Out of memory! The file was not written", .{}),
        else => a.tab.ed.say(.err, "\"{s}\" E667: Write failed ({s})", .{ n, @errorName(err) }),
    }
    a.changed = true;
}

// ── Tests ──

const test_fonts = @import("test_fonts.zig");
const testing = std.testing;

const Fixture = struct {
    fonts: zui.text.Fonts,
    tmp: testing.TmpDir,
    app: App,

    fn init(f: *Fixture, bytes: []const u8) !void {
        f.fonts = test_fonts.fonts();
        f.tmp = testing.tmpDir(.{});
        errdefer f.tmp.cleanup();
        const io = testing.io;
        try f.tmp.dir.writeFile(io, .{ .sub_path = "binsar.md", .data = bytes });
        const opened = try disk.load(io, testing.allocator, f.tmp.dir, "binsar.md");
        defer testing.allocator.free(opened.bytes);
        try f.app.init(testing.allocator, io, f.tmp.dir, "binsar.md", opened.bytes, opened.identity, &f.fonts, "JetBrains Mono");
        f.app.resize(920, 724);
    }

    fn deinit(f: *Fixture) void {
        f.app.deinit();
        f.tmp.cleanup();
    }

    fn onDisk(f: *Fixture) ![]u8 {
        return f.tmp.dir.readFileAlloc(testing.io, "binsar.md", testing.allocator, .limited(1 << 20));
    }

    fn keyDown(f: *Fixture, sym: u32, key_pos: input.keys.Key, mods: input.keys.Mods, serial: u32) void {
        const k: input.KeyEvent = .{ .key = key_pos, .state = .pressed, .sym = sym, .label = if (sym < 0x80) sym else 0, .mods = mods, .serial = serial };
        f.app.key(&k);
    }

    /// The document's text (the caller frees it).
    fn text(f: *Fixture) ![]u8 {
        return f.app.tab.doc.copy(testing.allocator, .{ .start = 0, .end = f.app.tab.doc.len() });
    }

    fn typeText(f: *Fixture, words: []const u8) void {
        f.app.typed(words, 0);
    }

    /// The wheel (or a touchpad) with the pointer in the middle of the editor.
    fn wheel(f: *Fixture, steps120: i32, dy: f32) void {
        const r = f.app.view.editorRect();
        f.app.wheel(r.x + r.w / 2, r.y + r.h / 2, steps120, dy);
    }
};

test "type, :w, and the disk has exactly the new bytes; the status bar says what was written" {
    var f: Fixture = undefined;
    try f.init("Into the pines\n");
    defer f.deinit();
    f.typeText("i");
    f.typeText("A walk. ");
    f.keyDown(input.keys.keysym.escape, .escape, .{}, 1);
    try testing.expect(f.app.tab.doc.dirty());
    f.typeText(":");
    f.typeText("w");
    f.keyDown(input.keys.keysym.enter, .enter, .{}, 2);
    const back = try f.onDisk();
    defer testing.allocator.free(back);
    try testing.expectEqualStrings("A walk. Into the pines\n", back);
    try testing.expect(!f.app.tab.doc.dirty());
    try testing.expectEqualStrings("\"binsar.md\" 1L, 23B written", f.app.tab.ed.message.text());
    try testing.expect(!f.app.quit);
}

test "a Ctrl chord reaches the editor as a chord, never as its letter" {
    var f: Fixture = undefined;
    try f.init("abc\n");
    defer f.deinit();
    f.typeText("i");
    // Ctrl+R in Insert mode: a chord the editor reads, never the letter r.
    f.keyDown('r', .r, .{ .ctrl = true }, 5);
    const k: input.KeyEvent = .{ .key = .r, .state = .pressed, .sym = 'r', .label = 'r', .mods = .{ .ctrl = true } };
    const in = keys.translate(&k).?;
    try testing.expect(in == .key and in.key.char == 'r' and in.key.mods.ctrl);
    const now = try f.text();
    defer testing.allocator.free(now);
    try testing.expectEqualStrings("abc\n", now);
}

test "close guard: a clean document closes at once" {
    var f: Fixture = undefined;
    try f.init("abc\n");
    defer f.deinit();
    f.app.closeAsked();
    try testing.expect(f.app.quit and f.app.prompt == null);
}

test "close guard: Cancel keeps the window and the changes" {
    var f: Fixture = undefined;
    try f.init("abc\n");
    defer f.deinit();
    f.typeText("i");
    f.typeText("x");
    f.app.closeAsked();
    try testing.expectEqual(View.Choice.yes, f.app.prompt.?);
    // "c" cancels; the text "c" that the same key commits is dropped.
    f.keyDown('c', .c, .{}, 9);
    f.app.typed("c", 9);
    try testing.expect(!f.app.quit and f.app.prompt == null);
    try testing.expect(f.app.tab.doc.dirty());
    try testing.expectEqual(@as(usize, 5), f.app.tab.doc.len());
    // Escape cancels too.
    f.app.closeAsked();
    f.keyDown(input.keys.keysym.escape, .escape, .{}, 10);
    try testing.expect(!f.app.quit and f.app.prompt == null);
}

test "close guard: a key held on the prompt types nothing after it closes (review A4)" {
    var f: Fixture = undefined;
    try f.init("abc\n");
    defer f.deinit();
    f.typeText("i");
    f.typeText("x");
    f.app.closeAsked();
    const ks = input.keys.keysym;
    // Up to Cancel, then Enter held: the press answers, its repeats and their text must go nowhere.
    f.keyDown(ks.up, .up, .{}, 20);
    try testing.expectEqual(View.Choice.cancel, f.app.prompt.?);
    f.keyDown(ks.enter, .enter, .{}, 21);
    try testing.expect(f.app.prompt == null and !f.app.quit);
    for (0..5) |_| {
        const r: input.KeyEvent = .{ .key = .enter, .state = .repeated, .sym = ks.enter, .serial = 21 };
        f.app.key(&r);
        f.app.typed("\n", 21);
    }
    // The Up key coming up doesn't end what Enter holds.
    const up_off: input.KeyEvent = .{ .key = .up, .state = .released, .sym = ks.up, .serial = 22 };
    f.app.key(&up_off);
    const more: input.KeyEvent = .{ .key = .enter, .state = .repeated, .sym = ks.enter, .serial = 21 };
    f.app.key(&more);
    var t = try f.text();
    try testing.expectEqualStrings("xabc\n", t);
    testing.allocator.free(t);
    // Enter comes up; the next Enter is an Enter again.
    const off: input.KeyEvent = .{ .key = .enter, .state = .released, .sym = ks.enter, .serial = 23 };
    f.app.key(&off);
    f.keyDown(ks.enter, .enter, .{}, 24);
    t = try f.text();
    try testing.expectEqualStrings("x\nabc\n", t);
    testing.allocator.free(t);

    // Escape held on the prompt: still in Insert mode afterwards.
    f.app.closeAsked();
    f.keyDown(ks.escape, .escape, .{}, 30);
    try testing.expect(f.app.prompt == null);
    const esc: input.KeyEvent = .{ .key = .escape, .state = .repeated, .sym = ks.escape, .serial = 30 };
    f.app.key(&esc);
    try testing.expectEqual(Editor.Mode.insert, f.app.tab.ed.mode);
    // A new press of it is an Escape again.
    f.keyDown(ks.escape, .escape, .{}, 31);
    try testing.expectEqual(Editor.Mode.normal, f.app.tab.ed.mode);
    // Other keys held later repeat as ever: Enter in Insert mode, pressed once, repeated twice.
    f.typeText("i");
    f.keyDown(ks.enter, .enter, .{}, 50);
    for (0..2) |_| {
        const rep: input.KeyEvent = .{ .key = .enter, .state = .repeated, .sym = ks.enter, .serial = 50 };
        f.app.key(&rep);
    }
    t = try f.text();
    try testing.expectEqualStrings("x\n\n\n\nabc\n", t);
    testing.allocator.free(t);
}

test "close guard: holding Down on the prompt moves through the choices (review A4)" {
    var f: Fixture = undefined;
    try f.init("abc\n");
    defer f.deinit();
    f.typeText("i");
    f.typeText("x");
    f.app.closeAsked();
    const ks = input.keys.keysym;
    f.keyDown(ks.down, .down, .{}, 40);
    try testing.expectEqual(View.Choice.no, f.app.prompt.?);
    const r: input.KeyEvent = .{ .key = .down, .state = .repeated, .sym = ks.down, .serial = 40 };
    f.app.key(&r);
    try testing.expectEqual(View.Choice.cancel, f.app.prompt.?);
}

test "close guard: Discard closes without writing" {
    var f: Fixture = undefined;
    try f.init("abc\n");
    defer f.deinit();
    f.typeText("i");
    f.typeText("x");
    f.app.closeAsked();
    f.keyDown('d', .d, .{}, 3);
    try testing.expect(f.app.quit);
    const back = try f.onDisk();
    defer testing.allocator.free(back);
    try testing.expectEqualStrings("abc\n", back);
}

test "close guard: Save writes, then closes; clicking the button does the same" {
    var f: Fixture = undefined;
    try f.init("abc\n");
    defer f.deinit();
    f.typeText("i");
    f.typeText("x");
    f.app.closeAsked();
    // Click the first button (Save).
    const g = f.app.view.promptGeometry();
    const r = g.button(0);
    _ = f.app.press(r.x + 4, r.y + r.h / 2, .{});
    try testing.expect(f.app.quit);
    const back = try f.onDisk();
    defer testing.allocator.free(back);
    try testing.expectEqualStrings("xabc\n", back);
}

test "close guard: a Save that fails keeps the window, the buffer and says why" {
    var f: Fixture = undefined;
    try f.init("abc\n");
    defer f.deinit();
    f.app.save_fn = Failing(error.NoSpaceLeft).save;
    f.typeText("i");
    f.typeText("x");
    f.app.closeAsked();
    f.keyDown('s', .s, .{}, 4);
    try testing.expect(!f.app.quit and f.app.prompt == null);
    try testing.expect(f.app.tab.doc.dirty());
    try testing.expectEqualStrings("\"binsar.md\" E514: Write error (file system full?). Use :w! to write in place", f.app.tab.ed.message.text());
}

fn Failing(comptime e: disk.SaveError) type {
    return struct {
        fn save(io: Io, gpa: std.mem.Allocator, dir: Io.Dir, sub_path: []const u8, doc: *const Document, expected: ?disk.Identity, options: disk.SaveOptions) disk.SaveError!disk.Identity {
            _ = .{ io, gpa, dir, sub_path, doc, expected, options };
            return e;
        }
    };
}

/// A save that writes nothing and reports what `report` holds, with `result`.
fn Reporting(comptime report: disk.Report, comptime result: disk.SaveError!void) type {
    return struct {
        fn save(io: Io, gpa: std.mem.Allocator, dir: Io.Dir, sub_path: []const u8, doc: *const Document, expected: ?disk.Identity, options: disk.SaveOptions) disk.SaveError!disk.Identity {
            _ = .{ io, gpa, dir, sub_path, expected };
            if (options.report) |r| r.* = report;
            try result;
            return .{ .inode = 1, .size = doc.len(), .mtime_ns = 0, .hash = 0 };
        }
    };
}

test "a save the disk didn't confirm is clean, and says so; a kept backup is named (review C8, C11)" {
    {
        var f: Fixture = undefined;
        try f.init("abc\n");
        defer f.deinit();
        f.app.save_fn = Reporting(.{ .unsynced = true }, {}).save;
        f.typeText("x");
        f.typeText(":");
        f.typeText("w");
        f.keyDown(input.keys.keysym.enter, .enter, .{}, 2);
        try testing.expect(!f.app.tab.doc.dirty());
        try testing.expectEqualStrings("\"binsar.md\" written, but the disk didn't confirm it: it may not survive a power cut", f.app.tab.ed.message.text());
    }
    {
        comptime var kept: disk.Report = .{};
        const name = ".folio-0123456789abcdef.bak";
        comptime {
            @memcpy(kept.backup_buf[0..name.len], name);
            kept.backup_len = name.len;
        }
        var f: Fixture = undefined;
        try f.init("abc\n");
        defer f.deinit();
        f.app.save_fn = Reporting(kept, error.NoSpaceLeft).save;
        f.typeText("x");
        f.typeText(":");
        f.typeText("w!");
        f.keyDown(input.keys.keysym.enter, .enter, .{}, 2);
        try testing.expect(f.app.tab.doc.dirty());
        try testing.expectEqualStrings("\"binsar.md\" E667: Write failed, and the old text couldn't be put back. It is in .folio-0123456789abcdef.bak, beside the file", f.app.tab.ed.message.text());
    }
}

test "each save error shows its message, keeps the buffer, and :wq doesn't quit" {
    const cases = .{
        .{ error.ChangedOnDisk, "WARNING: The file has been changed since reading it!!! Use :w! to write anyway" },
        .{ error.HardLinked, "\"binsar.md\" has other hard links: a safe save would split them. Use :w! to write in place" },
        .{ error.ReadOnlyFile, "\"binsar.md\" E505: is read-only (add ! to override)" },
        .{ error.FolderNotWritable, "\"binsar.md\": its folder is read-only, so it can't be replaced safely. Use :w! to write in place" },
        .{ error.AccessDenied, "\"binsar.md\" E212: Can't open file for writing" },
        .{ error.NoSpaceLeft, "\"binsar.md\" E514: Write error (file system full?). Use :w! to write in place" },
        .{ error.IsDir, "\"binsar.md\" E502: is a directory" },
        .{ error.NotSupported, "\"binsar.md\" can't be saved safely here (no replace by rename). Use :w! to write in place" },
        .{ error.InputOutput, "\"binsar.md\" E667: Write failed (InputOutput)" },
    };
    inline for (cases) |c| {
        var f: Fixture = undefined;
        try f.init("abc\n");
        defer f.deinit();
        f.app.save_fn = Failing(c[0]).save;
        f.typeText("i");
        f.typeText("x");
        f.keyDown(input.keys.keysym.escape, .escape, .{}, 1);
        f.typeText(":");
        f.typeText("wq");
        f.keyDown(input.keys.keysym.enter, .enter, .{}, 2);
        try testing.expectEqualStrings(c[1], f.app.tab.ed.message.text());
        try testing.expectEqual(Editor.Message.Kind.err, f.app.tab.ed.message.kind);
        try testing.expect(!f.app.quit);
        try testing.expect(f.app.tab.doc.dirty());
        const now = try f.text();
        defer testing.allocator.free(now);
        try testing.expectEqualStrings("xabc\n", now);
        // The file is as it was.
        const back = try f.onDisk();
        defer testing.allocator.free(back);
        try testing.expectEqualStrings("abc\n", back);
    }
}

test "a full disk: :w points to :w!, which writes in place; when that fails too, no hint (review F1-final 2)" {
    var f: Fixture = undefined;
    try f.init("abc\n");
    defer f.deinit();
    f.app.save_fn = Failing(error.NoSpaceLeft).save;
    f.typeText("i");
    f.typeText("x");
    f.keyDown(input.keys.keysym.escape, .escape, .{}, 1);
    f.typeText(":");
    f.typeText("w!");
    f.keyDown(input.keys.keysym.enter, .enter, .{}, 2);
    try testing.expectEqualStrings("\"binsar.md\" E514: Write error (file system full?)", f.app.tab.ed.message.text());
    try testing.expect(f.app.tab.doc.dirty());
}

test ":w! after the disk changed writes anyway" {
    var f: Fixture = undefined;
    try f.init("abc\n");
    defer f.deinit();
    try f.tmp.dir.writeFile(testing.io, .{ .sub_path = "binsar.md", .data = "someone else\n" });
    f.typeText("i");
    f.typeText("x");
    f.keyDown(input.keys.keysym.escape, .escape, .{}, 1);
    f.typeText(":");
    f.typeText("w");
    f.keyDown(input.keys.keysym.enter, .enter, .{}, 2);
    try testing.expect(f.app.tab.doc.dirty());
    try testing.expect(std.mem.startsWith(u8, f.app.tab.ed.message.text(), "WARNING"));
    f.typeText(":");
    f.typeText("w!");
    f.keyDown(input.keys.keysym.enter, .enter, .{}, 3);
    try testing.expect(!f.app.tab.doc.dirty());
    const back = try f.onDisk();
    defer testing.allocator.free(back);
    try testing.expectEqualStrings("xabc\n", back);
}

test "a new file: :w creates it and says [New]" {
    var f: Fixture = undefined;
    try f.init("");
    defer f.deinit();
    try f.tmp.dir.deleteFile(testing.io, "binsar.md");
    f.app.tab.identity = null;
    f.typeText("i");
    f.typeText("hello");
    f.keyDown(input.keys.keysym.enter, .enter, .{}, 1);
    f.keyDown(input.keys.keysym.escape, .escape, .{}, 2);
    f.typeText(":");
    f.typeText("w");
    f.keyDown(input.keys.keysym.enter, .enter, .{}, 3);
    try testing.expectEqualStrings("\"binsar.md\" [New] 1L, 6B written", f.app.tab.ed.message.text());
    const back = try f.onDisk();
    defer testing.allocator.free(back);
    try testing.expectEqualStrings("hello\n", back);
}

test "the wheel scrolls by rows, a touchpad by pixels, and neither moves the cursor" {
    var f: Fixture = undefined;
    var big: [3000]u8 = undefined;
    for (0..600) |i| @memcpy(big[i * 5 ..][0..5], "line\n");
    try f.init(&big);
    defer f.deinit();
    const cursor = f.app.tab.ed.cursor;
    f.wheel(120, 0);
    const lh = f.app.view.m.line_h;
    // Three rows down from the top's padding.
    try testing.expectEqual(@as(usize, 2), f.app.view.top_line);
    try testing.expectApproxEqAbs(f.app.view.m.pad_top - 3 * lh + 2 * lh, f.app.view.top_y, 0.01);
    f.wheel(0, lh / 2);
    try testing.expectApproxEqAbs(f.app.view.m.pad_top - 3.5 * lh + 2 * lh, f.app.view.top_y, 0.01);
    try testing.expectEqual(cursor, f.app.tab.ed.cursor);
    // A key move brings the cursor's row back into view.
    f.typeText("j");
    try testing.expect(f.app.view.top_line <= 1);
}

test "a click places the cursor where the view drew that character" {
    var f: Fixture = undefined;
    try f.init("first line\nsecond line\n");
    defer f.deinit();
    const v = &f.app.view;
    const l = v.lineLayout(&f.app.tab.doc, 1);
    const s = l.pieces.items[0].stops.items[3];
    const y = v.m.editorTop() + v.top_y + v.m.line_h * 1.5;
    try testing.expectEqual(Press.none, f.app.press(v.gutter.width + s.x + 1, y, .{}));
    try testing.expectEqual(f.app.tab.doc.lineRange(1).start + 3, f.app.tab.ed.cursor);
    // The top bar's empty part drags the window.
    try testing.expectEqual(Press.move, f.app.press(v.m.width / 2, v.m.bar_h / 2, .{}));
}

test "while a : command is typed, a click on it or on the text changes nothing, as in Neovim (review A5)" {
    var f: Fixture = undefined;
    try f.init("first line\nsecond line\n");
    defer f.deinit();
    const v = &f.app.view;
    f.typeText(":");
    f.typeText("w");
    try testing.expectEqual(Editor.Mode.command, f.app.tab.ed.mode);
    // On the command line, drawn over the bottom of the editor.
    const cmd_y = v.m.footerTop() - v.m.cmdHeight() / 2;
    try testing.expect(v.editorRect().contains(v.m.width / 2, cmd_y));
    try testing.expect(!f.app.placesCursor(v.m.width / 2, cmd_y));
    try testing.expectEqual(Press.none, f.app.press(v.m.width / 2, cmd_y, .{}));
    // On the second line's text.
    const text_y = v.m.editorTop() + v.top_y + v.m.line_h * 1.5;
    try testing.expectEqual(Press.none, f.app.press(v.gutter.width + 20, text_y, .{}));
    try testing.expectEqual(@as(usize, 0), f.app.tab.ed.cursor);
    try testing.expectEqual(Editor.Mode.command, f.app.tab.ed.mode);
    try testing.expectEqualStrings("w", f.app.tab.ed.command.items);
    // Escape, and the same click places the cursor again.
    f.keyDown(input.keys.keysym.escape, .escape, .{}, 1);
    try testing.expect(f.app.placesCursor(v.gutter.width + 20, text_y));
    _ = f.app.press(v.gutter.width + 20, text_y, .{});
    try testing.expectEqual(@as(usize, 1), f.app.tab.doc.lineOf(f.app.tab.ed.cursor));
}

/// 300 numbered lines, "L000\n" to "L299\n".
fn numbered() [300 * 5]u8 {
    var b: [300 * 5]u8 = undefined;
    for (0..300) |i| _ = std.fmt.bufPrint(b[i * 5 ..][0..5], "L{d:0>3}\n", .{i}) catch unreachable;
    return b;
}

/// The line the cursor is on, as text without its newline (the caller frees it).
fn cursorLine(f: *Fixture) ![]u8 {
    return f.app.tab.doc.copy(testing.allocator, f.app.tab.doc.lineRange(f.app.tab.doc.lineOf(f.app.tab.ed.cursor)));
}

test "a click goes by the frame on screen, not by a scroll no frame has shown yet (review A10)" {
    var f: Fixture = undefined;
    const bytes = numbered();
    try f.init(&bytes);
    defer f.deinit();
    var list: draw.List = .init(testing.allocator);
    defer list.deinit();
    const v = &f.app.view;
    try f.app.paint(&list);
    f.app.presented();
    // The third line on screen, where L002 is drawn.
    const x = v.gutter.width + 1;
    const y = v.m.editorTop() + v.top_y + v.m.line_h * 2.5;

    // The wheel scrolls 30 rows; the frame showing that is painted but never goes up (a
    // failed or skipped frame): the click still means L002.
    f.wheel(120 * 10, 0);
    try testing.expect(v.top_line > 20);
    try f.app.paint(&list);
    try testing.expectEqual(Press.none, f.app.press(x, y, .{}));
    const t = try cursorLine(&f);
    defer testing.allocator.free(t);
    try testing.expectEqualStrings("L002", t);

    // Scrolled again, and this time the frame goes up: the same click means what it shows now.
    f.wheel(120 * 10, 0);
    try f.app.paint(&list);
    f.app.presented();
    const want = f.app.tab.doc.lineOf(v.hit(&f.app.tab.doc, x, y));
    try testing.expect(want > 20);
    _ = f.app.press(x, y, .{});
    try testing.expectEqual(want, f.app.tab.doc.lineOf(f.app.tab.ed.cursor));

    // The pointer's I-beam goes by the frame on screen too: a shrink not shown yet leaves the
    // old editor's bottom where it was.
    const low = v.m.footerTop() - 1;
    f.app.resize(920, 400);
    try testing.expect(!v.editorRect().contains(x, low));
    try testing.expect(f.app.placesCursor(x, low));
    try f.app.paint(&list);
    f.app.presented();
    try testing.expect(!f.app.placesCursor(x, low));
}

test "a click lands on the text that was drawn there, after lines came in above it (review A10)" {
    var f: Fixture = undefined;
    const bytes = numbered();
    try f.init(&bytes);
    defer f.deinit();
    var list: draw.List = .init(testing.allocator);
    defer list.deinit();
    const v = &f.app.view;
    f.wheel(120 * 10, 0);
    try f.app.paint(&list);
    f.app.presented();
    const x = v.gutter.width + 1;
    const y = v.m.editorTop() + v.top_y + v.m.line_h * 4.5;
    const drawn = f.app.tab.doc.lineOf(v.hit(&f.app.tab.doc, x, y));
    var buf: [4]u8 = undefined;
    const label = try std.fmt.bufPrint(&buf, "L{d:0>3}", .{drawn});
    // Five new lines at the top (Folio has no `dd`), one Enter at a time, no frame since.
    f.typeText("i");
    for (0..5) |i| f.keyDown(input.keys.keysym.enter, .enter, .{}, @intCast(60 + i));
    try testing.expectEqual(@as(usize, 306), f.app.tab.doc.lineCount());
    _ = f.app.press(x, y, .{});
    const t = try cursorLine(&f);
    defer testing.allocator.free(t);
    try testing.expectEqualStrings(label, t);
}

test "a click after more changes than the view can follow, with the frame's lines gone, is safe (review A10)" {
    var f: Fixture = undefined;
    const bytes = numbered();
    try f.init(&bytes);
    defer f.deinit();
    var list: draw.List = .init(testing.allocator);
    defer list.deinit();
    const v = &f.app.view;
    f.wheel(120 * 90, 0);
    try f.app.paint(&list);
    f.app.presented();
    try testing.expect(v.shown.?.top_line > 200);
    const x = v.gutter.width + 1;
    const y = v.m.editorTop() + v.top_y + v.m.line_h * 2.5;
    // All but the first ten lines go, then more small changes than the document keeps track
    // of, all before the view looks: it can't tell which lines moved where.
    const doc = &f.app.tab.doc;
    try doc.replace(.{ .start = 50, .end = doc.len() }, "");
    for (0..70) |_| {
        try doc.replace(.{ .start = 0, .end = 0 }, "a");
        try doc.replace(.{ .start = 0, .end = 1 }, "");
    }
    try testing.expect(doc.changedSince(v.version) == null);
    f.app.after(false);
    try testing.expect(v.shown.?.top_line <= 10);
    _ = f.app.press(x, y, .{});
    try testing.expect(doc.lineOf(f.app.tab.ed.cursor) <= 10);
}

test "a close prompt no frame has shown takes no click; one still shown covers the text (review A10)" {
    var f: Fixture = undefined;
    try f.init("abc\ndef\n");
    defer f.deinit();
    var list: draw.List = .init(testing.allocator);
    defer list.deinit();
    const v = &f.app.view;
    f.typeText("i");
    f.typeText("x");
    try f.app.paint(&list);
    f.app.presented();
    f.app.closeAsked();
    const first = f.app.prompt.?;
    const r = v.promptGeometry().button(@backingInt(View.Choice.no));
    const cx = r.x + r.w / 2;
    const cy = r.y + r.h / 2;
    // Unseen Discard: hovering and clicking where it will be do nothing.
    f.app.hover(cx, cy);
    try testing.expectEqual(first, f.app.prompt.?);
    try testing.expectEqual(Press.none, f.app.press(cx, cy, .{}));
    try testing.expect(!f.app.quit and f.app.prompt != null and f.app.tab.doc.dirty());

    // Shown: the same click discards.
    try f.app.paint(&list);
    f.app.presented();
    f.app.hover(cx, cy);
    try testing.expectEqual(View.Choice.no, f.app.prompt.?);

    // Cancelled by key, but still on screen: a click on the second line hits the prompt's
    // shade, not the text.
    f.keyDown(input.keys.keysym.escape, .escape, .{}, 9);
    try testing.expect(f.app.prompt == null);
    const line2 = v.m.editorTop() + v.top_y + v.m.line_h * 1.5;
    _ = f.app.press(v.gutter.width + 1, line2, .{});
    try testing.expectEqual(@as(usize, 0), f.app.tab.doc.lineOf(f.app.tab.ed.cursor));
    // Once the frame without it is up, the click places the cursor.
    try f.app.paint(&list);
    f.app.presented();
    _ = f.app.press(v.gutter.width + 1, line2, .{});
    try testing.expectEqual(@as(usize, 1), f.app.tab.doc.lineOf(f.app.tab.ed.cursor));

    // Asked again and shown: a click on Discard closes.
    f.app.closeAsked();
    try f.app.paint(&list);
    f.app.presented();
    _ = f.app.press(cx, cy, .{});
    try testing.expect(f.app.quit);
}

test "the wheel scrolls the editor only with the pointer over it, as on screen (review A12)" {
    var f: Fixture = undefined;
    const bytes = numbered();
    try f.init(&bytes);
    defer f.deinit();
    var list: draw.List = .init(testing.allocator);
    defer list.deinit();
    const v = &f.app.view;
    try f.app.paint(&list);
    f.app.presented();
    const x = v.m.width / 2;
    const top = .{ v.top_line, v.top_y };
    // Over the top bar, and over the status bar: nothing moves.
    f.app.changed = false;
    f.app.wheel(x, v.m.bar_h / 2, 120 * 3, 0);
    f.app.wheel(x, (v.m.footerTop() + v.m.height) / 2, 120 * 3, 0);
    f.app.wheel(x, v.m.bar_h / 2, 0, 40);
    try testing.expectEqual(top, .{ v.top_line, v.top_y });
    try testing.expect(!f.app.changed);
    // Over the editor's last pixel row: it scrolls.
    f.app.wheel(x, v.m.footerTop() - 0.5, 120, 0);
    try testing.expect(v.top_line > top[0]);
    try testing.expect(f.app.changed);

    // Shrunk, no frame since: the bottom of the old editor still scrolls; once the frame is up,
    // that is the status bar and it doesn't.
    const low = v.m.footerTop() - 2;
    f.app.resize(920, 400);
    const before = v.top_line;
    f.app.wheel(x, low, 120 * 3, 0);
    try testing.expect(v.top_line > before);
    try f.app.paint(&list);
    f.app.presented();
    const shown = .{ v.top_line, v.top_y };
    f.app.wheel(x, low, 120 * 3, 0);
    try testing.expectEqual(shown, .{ v.top_line, v.top_y });
}

test "the title shows unsaved changes as KDE's apps do, and not once saved (review A13)" {
    var f: Fixture = undefined;
    try f.init("abc\n");
    defer f.deinit();
    var buf: [300]u8 = undefined;
    try testing.expectEqualStrings("binsar.md \u{2014} folio", f.app.title(&buf));
    f.typeText("i");
    f.typeText("x");
    try testing.expectEqualStrings("binsar.md * \u{2014} folio", f.app.title(&buf));
    f.keyDown(input.keys.keysym.escape, .escape, .{}, 1);
    f.typeText(":");
    f.typeText("w");
    f.keyDown(input.keys.keysym.enter, .enter, .{}, 2);
    try testing.expectEqualStrings("binsar.md \u{2014} folio", f.app.title(&buf));
    // Undone past the save: unsaved again.
    f.typeText("u");
    try testing.expectEqualStrings("binsar.md * \u{2014} folio", f.app.title(&buf));
    // No room: just the app's name.
    var small: [8]u8 = undefined;
    try testing.expectEqualStrings("folio", f.app.title(&small));
}

/// A clipboard that holds a text, and answers at once or when told to.
const FakeClip = struct {
    text: std.ArrayList(u8) = .empty,
    slow: bool = false,
    asked: usize = 0,
    dropped: usize = 0,

    fn clip(c: *FakeClip) Clip {
        return .{ .ctx = c, .copy = copy, .paste = pasteNow, .drop = drop };
    }

    fn copy(ctx: *anyopaque, words: []const u8) anyerror!void {
        const c: *FakeClip = @ptrCast(@alignCast(ctx));
        c.text.clearRetainingCapacity();
        try c.text.appendSlice(testing.allocator, words);
    }

    fn pasteNow(ctx: *anyopaque) anyerror!Clip.Pasted {
        const c: *FakeClip = @ptrCast(@alignCast(ctx));
        c.asked += 1;
        if (c.slow) return .later;
        if (c.text.items.len == 0) return .none;
        return .{ .now = try testing.allocator.dupe(u8, c.text.items) };
    }

    fn drop(ctx: *anyopaque) void {
        const c: *FakeClip = @ptrCast(@alignCast(ctx));
        c.dropped += 1;
    }
};

fn expectText(f: *Fixture, want: []const u8) !void {
    const got = try f.text();
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(want, got);
}

test "copy, cut and paste through the clipboard, with the Vim keys and without" {
    var f: Fixture = undefined;
    try f.init("one two\n");
    defer f.deinit();
    var c: FakeClip = .{};
    defer c.text.deinit(testing.allocator);
    f.app.clip = c.clip();
    f.typeText("\"+yw");
    try testing.expectEqualStrings("one ", c.text.items);
    f.typeText("$\"+p");
    try expectText(&f, "one twoone \n");
    // The keys other programs have: select with Shift, cut, paste twice.
    f.app.toggleVim();
    f.keyDown(input.keys.keysym.home, .home, .{}, 1);
    for (0..4) |i| f.keyDown(input.keys.keysym.right, .right, .{ .shift = true }, @intCast(2 + i));
    f.keyDown('x', .x, .{ .ctrl = true }, 9);
    try testing.expectEqualStrings("one ", c.text.items);
    try expectText(&f, "twoone \n");
    f.keyDown('v', .v, .{ .ctrl = true }, 10);
    f.keyDown('v', .v, .{ .ctrl = true }, 11);
    try expectText(&f, "one one twoone \n");
}

test "a slow paste: what is typed meanwhile comes after it, a second paste waits its turn, a click changes nothing" {
    var f: Fixture = undefined;
    try f.init("[]\n");
    defer f.deinit();
    var c: FakeClip = .{ .slow = true };
    defer c.text.deinit(testing.allocator);
    f.app.clip = c.clip();
    f.typeText("a");
    f.keyDown('v', .v, .{ .ctrl = true }, 1);
    f.typeText("one");
    f.keyDown('v', .v, .{ .ctrl = true }, 2);
    f.typeText("two");
    // Escape drops the first; what came after it goes on, up to the second.
    f.keyDown(input.keys.keysym.escape, .escape, .{}, 3);
    try testing.expectEqual(1, c.dropped);
    try testing.expectEqual(2, c.asked);
    try testing.expect(f.app.waiting != null);
    try expectText(&f, "[one]\n");
    f.keyDown(input.keys.keysym.escape, .escape, .{}, 4);
    try testing.expect(f.app.waiting == null and c.dropped == 2);
    try expectText(&f, "[onetwo]\n");
    try testing.expectEqual(Editor.Mode.insert, f.app.tab.ed.mode);
}

test "a paste that arrives, one that fails, and one with nothing there" {
    var f: Fixture = undefined;
    try f.init("[]\n");
    defer f.deinit();
    var c: FakeClip = .{ .slow = true };
    defer c.text.deinit(testing.allocator);
    f.app.clip = c.clip();
    f.typeText("a");
    f.keyDown('v', .v, .{ .ctrl = true }, 1);
    f.typeText("!");
    f.keyDown('v', .v, .{ .ctrl = true }, 2);
    f.typeText("?");
    _ = f.app.press(f.app.view.gutter.width + 1, 60, .{});
    try expectText(&f, "[]\n");
    f.app.pasteArrived("first\r\n");
    try expectText(&f, "[first\n!]\n");
    f.app.pasteFailed(error.TooBig);
    try expectText(&f, "[first\n!?]\n");
    try testing.expectEqualStrings("Nothing was pasted: it is over 64 MiB, more than folio opens", f.app.tab.ed.message.text());
    // Late or unasked: nothing.
    f.app.pasteArrived("no");
    try expectText(&f, "[first\n!?]\n");
    c.slow = false;
    f.keyDown('v', .v, .{ .ctrl = true }, 3);
    try testing.expectEqualStrings("There is no text to paste", f.app.tab.ed.message.text());
}

/// Where the view draws byte `at` of line `line`, in the middle of its row.
fn pointAt(f: *Fixture, line: usize, at: u32) [2]f32 {
    const v = &f.app.view;
    var y = v.m.editorTop() + v.top_y;
    for (v.top_line..line) |l| y += @as(f32, @floatFromInt(v.lineLayout(&f.app.tab.doc, l).rows.items.len)) * v.m.line_h;
    const c = v.lineLayout(&f.app.tab.doc, line).caret(at);
    return .{ v.gutter.width + c.x + 0.5, y + (@as(f32, @floatFromInt(c.row)) + 0.5) * v.m.line_h };
}

fn selected(f: *Fixture) []const u8 {
    const r = f.app.tab.ed.selection() orelse return "";
    return f.app.tab.doc.slice(r);
}

test "dragging selects, two clicks take a word, three a line, Shift goes on from the cursor" {
    var f: Fixture = undefined;
    try f.init("one two three\nfour five\n");
    defer f.deinit();
    const a = pointAt(&f, 0, 4);
    const b = pointAt(&f, 1, 3);
    _ = f.app.press(a[0], a[1], .{});
    try testing.expectEqualStrings("", selected(&f));
    f.app.dragTo(b[0], b[1]);
    try testing.expectEqual(Editor.Mode.visual, f.app.tab.ed.mode);
    try testing.expectEqualStrings("two three\nfour", selected(&f));
    f.app.release();
    // Without the button the pointer selects nothing.
    f.app.dragTo(a[0], a[1]);
    try testing.expectEqualStrings("two three\nfour", selected(&f));
    _ = f.app.press(a[0], a[1], .{ .count = 2 });
    try testing.expectEqualStrings("two", selected(&f));
    _ = f.app.press(a[0], a[1], .{ .count = 3 });
    try testing.expectEqualStrings("one two three", selected(&f));
    _ = f.app.press(a[0], a[1], .{});
    f.app.release();
    try testing.expectEqualStrings("", selected(&f));
    _ = f.app.press(b[0], b[1], .{ .shift = true });
    try testing.expectEqualStrings("two three\nfour", selected(&f));
}

test "a selection dragged past the edge scrolls on by the clock, and stops with the button" {
    var f: Fixture = undefined;
    const bytes = numbered();
    try f.init(&bytes);
    defer f.deinit();
    const a = pointAt(&f, 2, 0);
    _ = f.app.press(a[0], a[1], .{});
    try testing.expectEqual(null, f.app.tick(0));
    const r = f.app.view.editorRect();
    f.app.dragTo(a[0], r.y + r.h + 30);
    var now: u64 = 1;
    for (0..200) |_| now = f.app.tick(now).?;
    try testing.expect(f.app.view.top_line > 30);
    try testing.expect(f.app.tab.doc.lineOf(f.app.tab.ed.cursor) > 50);
    try testing.expectEqual(2, f.app.tab.doc.lineOf(f.app.tab.ed.anchor.?));
    // Up again, over the top edge.
    f.app.dragTo(a[0], r.y - 40);
    for (0..400) |_| now = f.app.tick(now).?;
    try testing.expectEqual(0, f.app.view.top_line);
    // Back inside it stands still.
    f.app.dragTo(a[0], a[1]);
    try testing.expectEqual(null, f.app.tick(now));
    f.app.dragTo(a[0], r.y - 40);
    f.app.release();
    try testing.expectEqual(null, f.app.tick(now + 1));
}

test "gj and gk go by the rows on screen; without the Vim keys the arrows, Home and End do" {
    var f: Fixture = undefined;
    var long: [240]u8 = undefined;
    for (&long, 0..) |*c, i| c.* = if (i % 6 == 5) ' ' else 'w';
    try f.init(&(long ++ "\nend\n".*));
    defer f.deinit();
    const ed = &f.app.tab.ed;
    const l = f.app.view.lineLayout(&f.app.tab.doc, 0);
    try testing.expect(l.rows.items.len == 3 or l.rows.items.len == 2);
    const second = l.rowBytes(l.rows.items[1]);
    const rows = l.rows.items.len;
    f.typeText("ll");
    f.typeText("gj");
    try testing.expectEqual(second[0] + 2, ed.cursor);
    f.typeText("gk");
    try testing.expectEqual(2, ed.cursor);
    f.typeText("9gj");
    try testing.expectEqual(f.app.tab.doc.len(), ed.cursor);
    f.typeText("gg");
    f.app.toggleVim();
    const ks = input.keys.keysym;
    for (0..rows) |_| f.keyDown(ks.down, .down, .{}, 1);
    try testing.expectEqual(1, f.app.tab.doc.lineOf(ed.cursor));
    f.keyDown(ks.up, .up, .{}, 1);
    f.keyDown(ks.home, .home, .{}, 1);
    try testing.expectEqual(l.rowBytes(l.rows.items[rows - 1])[0], ed.cursor);
    f.keyDown(ks.end, .end, .{}, 1);
    try testing.expectEqual(240, ed.cursor);
    // The end of a row that goes on stays in that row.
    f.keyDown(ks.home, .home, .{ .ctrl = true }, 1);
    f.keyDown(ks.end, .end, .{}, 1);
    try testing.expectEqual(second[0] - 1, ed.cursor);
}

test "zt, zz and zb put the cursor's row at the top, in the middle, at the bottom" {
    var f: Fixture = undefined;
    const bytes = numbered();
    try f.init(&bytes);
    defer f.deinit();
    const v = &f.app.view;
    f.typeText("100Gzt");
    try testing.expectEqual(99, v.top_line);
    try testing.expectEqual(0, v.top_y);
    f.typeText("zb");
    const shown = v.m.editorHeight() / v.m.line_h;
    try testing.expectApproxEqAbs(@as(f32, 100) - shown, @as(f32, @floatFromInt(v.top_line)) - v.top_y / v.m.line_h, 0.02);
    f.typeText("zz");
    try testing.expectApproxEqAbs(@as(f32, 99.5) - shown / 2, @as(f32, @floatFromInt(v.top_line)) - v.top_y / v.m.line_h, 0.05);
}

test "a click on the mode badge turns the Vim keys off and on" {
    var f: Fixture = undefined;
    try f.init("abc\n");
    defer f.deinit();
    var r = f.app.view.badgeRect(.normal, true);
    try testing.expectEqual(Press.none, f.app.press(r.x + 5, r.y + 5, .{}));
    try testing.expect(!f.app.shared.vim_keys);
    f.typeText("dd");
    try expectText(&f, "ddabc\n");
    r = f.app.view.badgeRect(.insert, false);
    _ = f.app.press(r.x + 5, r.y + 5, .{});
    try testing.expect(f.app.shared.vim_keys);
    f.typeText("dd");
    try expectText(&f, "");
}

test "what is marked in two rows never touches, at any scale" {
    var f: Fixture = undefined;
    try f.init("pines pines\npines pines\n\npines pines pines\npines\n");
    defer f.deinit();
    var list: draw.List = .init(testing.allocator);
    defer list.deinit();
    for ([_][]const u8{ "ggvG", "\x1bggVG", "\x1b/pines\r" }) |keys_| {
        for (keys_) |c| if (c == 0x1b) f.keyDown(input.keys.keysym.escape, .escape, .{}, 1) else if (c == '\r') f.keyDown(input.keys.keysym.enter, .enter, .{}, 1) else f.typeText(&.{c});
        try f.app.paint(&list);
        for ([_]draw.Scale{ .one, .{ .per120 = 150 }, .{ .per120 = 180 }, .{ .per120 = 210 }, .whole(2) }) |scale| {
            var boxes: std.ArrayList(draw.DeviceRect) = .empty;
            defer boxes.deinit(testing.allocator);
            for (list.commands.items) |c| if (c == .box and c.box.style.radius == 2) try boxes.append(testing.allocator, c.box.rect.snap(scale));
            try testing.expect(boxes.items.len >= 5);
            for (boxes.items, 0..) |p, i| for (boxes.items[i + 1 ..]) |q| {
                if (p.y0 == q.y0) continue;
                try testing.expect(q.y0 > p.y1 or p.y0 > q.y1);
            };
        }
    }
}

/// Folios that share a home folder, one after the other, on "binsar.md" in it.
const Lives = struct {
    fonts: zui.text.Fonts,
    tmp: testing.TmpDir,
    buf: [4200]u8 = undefined,
    block: [1:null]?[*:0]const u8 = .{null},
    app: App = undefined,

    fn init(l: *Lives, bytes: []const u8) !void {
        l.* = .{ .fonts = test_fonts.fonts(), .tmp = testing.tmpDir(.{}) };
        try l.tmp.dir.writeFile(testing.io, .{ .sub_path = "binsar.md", .data = bytes });
        var dir_buf: [4096]u8 = undefined;
        const dir = dir_buf[0..try l.tmp.dir.realPath(testing.io, &dir_buf)];
        l.block[0] = try std.fmt.bufPrintSentinel(&l.buf, "XDG_STATE_HOME={s}/state", .{dir}, 0);
        try l.start();
    }

    fn start(l: *Lives) !void {
        const opened = try disk.load(testing.io, testing.allocator, l.tmp.dir, "binsar.md");
        defer testing.allocator.free(opened.bytes);
        try l.app.init(testing.allocator, testing.io, l.tmp.dir, "binsar.md", opened.bytes, opened.identity, &l.fonts, "JetBrains Mono");
        l.app.resize(920, 724);
        l.app.useRecovery(.{ .block = &l.block });
    }

    fn deinit(l: *Lives) void {
        l.app.deinit();
        l.tmp.cleanup();
    }

    fn keys(l: *Lives, words: []const u8) void {
        for (words) |c| if (c == 0x1b) l.press(input.keys.keysym.escape, .escape) else if (c == '\r') l.press(input.keys.keysym.enter, .enter) else l.app.typed(&.{c}, 0);
    }

    fn press(l: *Lives, sym: u32, at: input.keys.Key) void {
        l.app.key(&.{ .key = at, .state = .pressed, .sym = sym, .label = if (sym < 0x80) sym else 0, .serial = 7 });
    }

    /// The clock moves on past the delay, and the copy is written.
    fn later(l: *Lives) !void {
        const now = sys.monoNs() + 3 * std.time.ns_per_s;
        try testing.expectEqual(null, l.app.tick(now));
        l.app.recovery.?.done.waitFor(l.app.tab.copy.ticket);
        // What went wrong is heard on the next pass.
        _ = l.app.tick(now);
    }

    /// It dies and a new one starts. What dying skips is only the wish to leave: `deinit` writes
    /// nothing and keeps the copies of unsaved text.
    fn die(l: *Lives) !void {
        l.app.deinit();
        try l.start();
    }

    fn expect(l: *Lives, want: []const u8) !void {
        const d = &l.app.tab.doc;
        try testing.expectEqualStrings(want, d.slice(.{ .start = 0, .end = d.len() }));
    }

    fn file(l: *Lives, want: []const u8) !void {
        var buf: [200]u8 = undefined;
        try testing.expectEqualStrings(want, try l.tmp.dir.readFile(testing.io, "binsar.md", &buf));
    }

    fn title(l: *Lives, buf: []u8) []const u8 {
        return l.app.questionText(buf);
    }
};

test "unsaved text of a folio that died is offered: Restore puts it in, one u takes it out, :w keeps it" {
    var l: Lives = undefined;
    try l.init("one\n");
    defer l.deinit();
    var buf: [300]u8 = undefined;
    l.keys("ggOzero\x1b");
    try testing.expect(l.app.tick(sys.monoNs()) != null);
    try l.later();
    try l.die();
    try l.expect("one\n");
    try testing.expectEqualStrings("Restore unsaved text of binsar.md?", l.title(&buf));
    l.press('r', .r);
    try testing.expectEqual(null, l.app.prompt);
    try l.expect("zero\none\n");
    try testing.expect(l.app.tab.doc.dirty());
    try l.file("one\n");
    // Dying once more before anything is saved or typed loses nothing.
    try l.die();
    l.press(input.keys.keysym.enter, .enter);
    try l.expect("zero\none\n");
    l.keys("u");
    try l.expect("one\n");
    try testing.expect(!l.app.tab.doc.dirty());
    l.press('r', .r);
    l.app.key(&.{ .key = .r, .state = .pressed, .sym = 'r', .label = 'r', .mods = .{ .ctrl = true }, .serial = 9 });
    try l.expect("zero\none\n");
    try l.later();
    l.keys(":w\r");
    try l.file("zero\none\n");
    try l.die();
    try testing.expectEqual(null, l.app.prompt);
}

test "unsaved text offered: Later asks again the next time, Discard never" {
    var l: Lives = undefined;
    try l.init("one\n");
    defer l.deinit();
    l.keys("x");
    try l.later();
    try l.die();
    l.press(input.keys.keysym.escape, .escape);
    try testing.expectEqual(null, l.app.prompt);
    try l.expect("one\n");
    try l.die();
    try testing.expectEqual(View.Choice.yes, l.app.prompt.?);
    l.press('d', .d);
    try l.expect("one\n");
    try l.die();
    try testing.expectEqual(null, l.app.prompt);
}

test "unsaved text offered: silent when the file has it, and says so when the file changed since" {
    var l: Lives = undefined;
    try l.init("one\n");
    defer l.deinit();
    var buf: [300]u8 = undefined;
    l.keys("x");
    try l.later();
    l.app.deinit();
    try l.tmp.dir.writeFile(testing.io, .{ .sub_path = "binsar.md", .data = "other\n" });
    const soon: Io.Timestamp = .{ .nanoseconds = Io.Timestamp.now(testing.io, .real).nanoseconds + std.time.ns_per_s };
    try l.tmp.dir.setTimestamps(testing.io, "binsar.md", .{ .modify_timestamp = .{ .new = soon } });
    try l.start();
    try testing.expectEqualStrings("binsar.md was changed after folio stopped. Restore its unsaved text?", l.title(&buf));
    l.app.deinit();
    try l.tmp.dir.writeFile(testing.io, .{ .sub_path = "binsar.md", .data = "ne\n" });
    try l.start();
    try testing.expectEqual(null, l.app.prompt);
    try testing.expectEqual(0, l.app.left.?.items.items.len);
}

test "leaving on purpose leaves no copy: Discard, :q!, and a save" {
    for ([_][]const u8{ "", ":q!\r", ":wq\r" }) |how| {
        var l: Lives = undefined;
        try l.init("one\n");
        defer l.deinit();
        l.keys("x");
        try l.later();
        if (how.len == 0) {
            l.app.closeAsked();
            l.press('d', .d);
        } else l.keys(how);
        try testing.expect(l.app.quit);
        try l.die();
        try testing.expectEqual(null, l.app.prompt);
        try testing.expectEqual(0, l.app.left.?.items.items.len);
    }
}

test "a copy that can't be written is said once, tried again, and forgotten once it works" {
    var l: Lives = undefined;
    try l.init("one\n");
    defer l.deinit();
    var faults: Recovery.Faults = .{ .fail = 2 };
    l.keys("x");
    l.app.recovery.?.faults = &faults;
    try l.later();
    try testing.expectEqualStrings("Unsaved text can't be kept safe: IO. Save your work", l.app.tab.ed.message.text());
    // It isn't said again while it goes on.
    faults = .{ .fail = 2 };
    l.keys("i");
    var now = sys.monoNs() + 20 * std.time.ns_per_s;
    _ = l.app.tick(now);
    l.app.recovery.?.done.waitFor(l.app.tab.copy.ticket);
    _ = l.app.tick(now);
    try testing.expectEqual(.none, l.app.tab.ed.message.kind);
    try testing.expect(l.app.troubled);
    now += 20 * std.time.ns_per_s;
    _ = l.app.tick(now);
    l.app.recovery.?.done.waitFor(l.app.tab.copy.ticket);
    _ = l.app.tick(now);
    try testing.expect(!l.app.troubled);
    l.app.recovery.?.faults = null;
    try l.die();
    l.press('r', .r);
    try l.expect("ne\n");
}
