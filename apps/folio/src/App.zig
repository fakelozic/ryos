//! One open file: its document, editor and view, and what keys, typed text, clicks, the wheel
//! and the window's close button do to them. No Wayland here: platform/window.zig feeds it, and
//! tests drive it directly or through a scripted seat.
//!
//! **Saving** runs here, on the UI thread, and waits for the disk. A worker thread comes later
//! (PLAN.md §3, "Disk, conflicts and recovery"); for one small note a save takes well under a
//! frame. The save function is a field so tests can make every save error happen.
//!
//! **Closing** is never silent while the document has unsaved changes: the compositor's close
//! button and the tab's × ask "Save changes to binsar.md?" (Save, Discard, Cancel; keys s, d, c
//! and Escape). `:q!` is the one way to close without asking, as in Vim.

const std = @import("std");
const zui = @import("zui");
const core = @import("core");
const View = @import("view/View.zig");
const keys = @import("platform/keys.zig");

const Io = std.Io;
const input = zui.input;
const draw = zui.draw;
const Document = core.Document;
const Editor = core.Editor;
const disk = core.disk;

const App = @This();

/// What saves the document: `core.disk.save`, or a test's stand-in.
pub const SaveFn = *const fn (io: Io, gpa: std.mem.Allocator, dir: Io.Dir, sub_path: []const u8, doc: *const Document, expected: ?disk.Identity, options: disk.SaveOptions) disk.SaveError!disk.Identity;

/// How far one notch of a mouse wheel scrolls, in rows (GTK and Chromium scroll about three
/// lines of text per notch).
pub const rows_per_notch: f32 = 3;

gpa: std.mem.Allocator,
io: Io,
/// The folder `path` is relative to.
dir: Io.Dir,
/// The file as given, owned.
path: []u8,
/// Its last part ("binsar.md").
name: []const u8,
/// Its folder and name ("journal/binsar.md"), for the status bar.
label: []const u8,
doc: Document,
ed: Editor,
view: View,
/// What the file was when read or last written; null while it doesn't exist yet.
identity: ?disk.Identity,
save_fn: SaveFn = disk.save,
/// The close prompt, when up: the answer selected.
prompt: ?View.Choice = null,
/// Set when the window should close.
quit: bool = false,
/// Set when the view must be drawn again; the window clears it.
changed: bool = true,
/// The serial of the last key the prompt took. What that press types never reaches the editor,
/// nor, once the prompt has gone, its repeats: holding Enter on Cancel must not type newlines
/// afterwards. A repeat and its text carry the press's serial; the next press has its own.
taken: ?u32 = null,

/// Opens a document holding `bytes` (a whole file, copied) in place. `identity` is null for a
/// file that doesn't exist yet. `fonts` hold the regular and the bold face.
pub fn init(a: *App, gpa: std.mem.Allocator, io: Io, dir: Io.Dir, path: []const u8, bytes: []const u8, identity: ?disk.Identity, fonts: *const zui.text.Fonts, font_name: []const u8) !void {
    const owned = try gpa.dupe(u8, path);
    errdefer gpa.free(owned);
    a.* = .{
        .gpa = gpa,
        .io = io,
        .dir = dir,
        .path = owned,
        .name = baseName(owned),
        .label = labelOf(owned),
        .doc = try .init(gpa, bytes),
        .ed = undefined,
        .view = .init(gpa, fonts, font_name),
        .identity = identity,
    };
    a.ed = .init(gpa, &a.doc);
}

pub fn deinit(a: *App) void {
    a.view.deinit();
    a.ed.deinit();
    a.doc.deinit();
    a.gpa.free(a.path);
    a.* = undefined;
}

/// The window's title: "binsar.md — folio", and "binsar.md * — folio" while there are unsaved
/// changes, as KDE's apps show it (KXmlGui's caption ends in "[*]", which Qt turns into "*" for
/// a modified window: "notes.txt * — KWrite"). Review A13.
pub fn title(a: *const App, buf: []u8) []const u8 {
    const mark = if (a.doc.dirty()) " *" else "";
    return std.fmt.bufPrint(buf, "{s}{s} \u{2014} folio", .{ a.name, mark }) catch "folio";
}

/// The window's logical size changed.
pub fn resize(a: *App, width: f32, height: f32) void {
    a.view.resize(&a.doc, width, height);
    a.after(true);
}

/// Fills `list` with the view.
pub fn paint(a: *App, list: *draw.List) !void {
    try a.view.paint(list, .{ .doc = &a.doc, .ed = &a.ed, .name = a.name, .label = a.label, .prompt = a.prompt });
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

fn run(a: *App, in: core.Input) void {
    const effect = a.ed.input(in) catch |err| {
        a.ed.say(.err, "E342: {s}", .{@errorName(err)});
        return a.after(true);
    };
    switch (effect) {
        .none => {},
        .save => |s| if (a.save(s.force) and s.then_quit) {
            a.quit = true;
        },
        .quit => a.quit = true,
    }
    a.after(true);
}

/// Brings the view up to date after the document or the cursor may have moved; with `reveal`,
/// scrolls the cursor into view.
pub fn after(a: *App, reveal: bool) void {
    a.view.sync(&a.doc);
    if (reveal) a.view.reveal(&a.doc, a.ed.cursor);
    a.ed.view_rows = a.view.rowsShown();
    a.changed = true;
}

// ── Pointer ──

/// What a press asks of the window.
pub const Press = enum { none, move };

/// The left button went down at window point (`x`, `y`).
pub fn press(a: *App, x: f32, y: f32) Press {
    switch (a.target(x, y)) {
        .none => {},
        .choice => |c| a.answer(c),
        .close => a.closeAsked(),
        .bar => return .move,
        .text => |at| {
            a.ed.place(at);
            a.after(true);
        },
    }
    return .none;
}

/// What a press lands on.
const Target = union(enum) { none, choice: View.Choice, close, bar, text: usize };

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
    if (a.view.onTabClose(a.name, x, y)) return .close;
    if (a.view.onBar(a.name, x, y)) return .bar;
    if (a.placesCursorNow(x, y)) return .{ .text = a.view.hit(&a.doc, x, y) };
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
    return a.prompt == null and a.ed.mode != .command and a.view.editorRect().contains(x, y);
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
    a.view.scrollBy(&a.doc, px);
    if (before[0] != a.view.top_line or before[1] != a.view.top_y) a.changed = true;
}

// ── Closing ──

/// The compositor's close button (or the tab's ×): closes a clean document, asks about a dirty
/// one.
pub fn closeAsked(a: *App) void {
    if (a.prompt != null) return;
    if (!a.doc.dirty()) {
        a.quit = true;
        return;
    }
    a.prompt = .save;
    a.changed = true;
}

fn promptKey(a: *App, k: *const input.KeyEvent, choice: View.Choice) void {
    // Whatever the key types, and its repeats, belong to the prompt.
    a.taken = k.serial;
    if (k.mods.ctrl or k.mods.alt or k.mods.super) return;
    const sym = k.sym;
    const ks = input.keys.keysym;
    if (k.isKey(.s)) return a.answer(.save);
    if (k.isKey(.d)) return a.answer(.discard);
    if (k.isKey(.c) or sym == ks.escape or k.key == .escape) return a.answer(.cancel);
    if (sym == ks.enter or sym == ks.kp_enter or k.key == .enter) return a.answer(choice);
    const i: u8 = @backingInt(choice);
    const back = (sym == ks.left_tab) or (sym == ks.tab and k.mods.shift) or sym == ks.up or k.isKey(.k);
    const on = (sym == ks.tab and !k.mods.shift) or sym == ks.down or k.isKey(.j);
    if (back) a.prompt = @fromBackingInt(@intCast(if (i == 0) 2 else i - 1));
    if (on) a.prompt = @fromBackingInt(@intCast(if (i == 2) 0 else i + 1));
    if (back or on) a.changed = true;
}

/// Carries out the prompt's answer. Save closes only when the write succeeds; otherwise the
/// prompt goes and the status bar says why.
pub fn answer(a: *App, choice: View.Choice) void {
    a.prompt = null;
    a.changed = true;
    switch (choice) {
        .save => if (a.save(false)) {
            a.quit = true;
        },
        .discard => a.quit = true,
        .cancel => {},
    }
    a.after(false);
}

// ── Saving ──

/// Writes the document. On success it is clean and the status bar says what was written, as
/// Vim does; on failure the buffer is kept as it was and the status bar says why.
pub fn save(a: *App, force: bool) bool {
    const state = a.doc.state;
    const new = a.identity == null;
    var report: disk.Report = .{};
    const id = a.save_fn(a.io, a.gpa, a.dir, a.path, &a.doc, a.identity, .{ .force = force, .report = &report }) catch |err| {
        a.sayError(err, force);
        // A write in place that failed and couldn't put the old text back: say where it is.
        if (report.backup()) |b| a.ed.say(.err, "\"{s}\" E667: Write failed, and the old text couldn't be put back. It is in {s}, beside the file", .{ a.name, b });
        return false;
    };
    a.identity = id;
    a.doc.markSaved(state);
    a.ed.wrote(a.name, new, id.size);
    if (report.unsynced) a.ed.say(.err, "\"{s}\" written, but the disk didn't confirm it: it may not survive a power cut", .{a.name});
    a.changed = true;
    return true;
}

fn sayError(a: *App, err: anyerror, forced: bool) void {
    const n = a.name;
    switch (err) {
        error.ChangedOnDisk => a.ed.say(.err, "WARNING: The file has been changed since reading it!!! Use :w! to write anyway", .{}),
        error.HardLinked => a.ed.say(.err, "\"{s}\" has other hard links: a safe save would split them. Use :w! to write in place", .{n}),
        error.ReadOnlyFile => a.ed.say(.err, "\"{s}\" E505: is read-only (add ! to override)", .{n}),
        error.FolderNotWritable => a.ed.say(.err, "\"{s}\": its folder is read-only, so it can't be replaced safely. Use :w! to write in place", .{n}),
        error.AccessDenied, error.PermissionDenied, error.ReadOnlyFileSystem => a.ed.say(.err, "\"{s}\" E212: Can't open file for writing", .{n}),
        // `:w!` writes in place, which needs room only for what the text grew by.
        error.NoSpaceLeft, error.DiskQuota => if (forced)
            a.ed.say(.err, "\"{s}\" E514: Write error (file system full?)", .{n})
        else
            a.ed.say(.err, "\"{s}\" E514: Write error (file system full?). Use :w! to write in place", .{n}),
        error.IsDir => a.ed.say(.err, "\"{s}\" E502: is a directory", .{n}),
        error.NotSupported => a.ed.say(.err, "\"{s}\" can't be saved safely here (no replace by rename). Use :w! to write in place", .{n}),
        error.OutOfMemory => a.ed.say(.err, "E342: Out of memory! The file was not written", .{}),
        else => a.ed.say(.err, "\"{s}\" E667: Write failed ({s})", .{ n, @errorName(err) }),
    }
    a.changed = true;
}

fn baseName(path: []const u8) []const u8 {
    const trimmed = std.mem.trimEnd(u8, path, "/");
    const slash = std.mem.findScalarLast(u8, trimmed, '/') orelse return trimmed;
    return trimmed[slash + 1 ..];
}

/// The file's folder and name, as the reference's status bar shows it ("journal/binsar.md").
fn labelOf(path: []const u8) []const u8 {
    const trimmed = std.mem.trimEnd(u8, path, "/");
    const slash = std.mem.findScalarLast(u8, trimmed, '/') orelse return trimmed;
    const parent = std.mem.findScalarLast(u8, trimmed[0..slash], '/') orelse {
        // "./x.md": the folder is "." and says nothing.
        if (std.mem.eql(u8, trimmed[0..slash], ".")) return trimmed[slash + 1 ..];
        return trimmed;
    };
    if (std.mem.eql(u8, trimmed[parent + 1 .. slash], ".")) return trimmed[slash + 1 ..];
    return trimmed[parent + 1 ..];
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
        return f.app.doc.copy(testing.allocator, .{ .start = 0, .end = f.app.doc.len() });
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

test "names: the tab shows the file, the status bar its folder too" {
    try testing.expectEqualStrings("binsar.md", baseName("./fixtures/journal/binsar.md"));
    try testing.expectEqualStrings("journal/binsar.md", labelOf("./fixtures/journal/binsar.md"));
    try testing.expectEqualStrings("binsar.md", labelOf("./binsar.md"));
    try testing.expectEqualStrings("binsar.md", labelOf("binsar.md"));
    try testing.expectEqualStrings("journal/binsar.md", labelOf("journal/binsar.md"));
}

test "type, :w, and the disk has exactly the new bytes; the status bar says what was written" {
    var f: Fixture = undefined;
    try f.init("Into the pines\n");
    defer f.deinit();
    f.typeText("i");
    f.typeText("A walk. ");
    f.keyDown(input.keys.keysym.escape, .escape, .{}, 1);
    try testing.expect(f.app.doc.dirty());
    f.typeText(":");
    f.typeText("w");
    f.keyDown(input.keys.keysym.enter, .enter, .{}, 2);
    const back = try f.onDisk();
    defer testing.allocator.free(back);
    try testing.expectEqualStrings("A walk. Into the pines\n", back);
    try testing.expect(!f.app.doc.dirty());
    try testing.expectEqualStrings("\"binsar.md\" 1L, 23B written", f.app.ed.message.text());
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
    try testing.expectEqual(View.Choice.save, f.app.prompt.?);
    // "c" cancels; the text "c" that the same key commits is dropped.
    f.keyDown('c', .c, .{}, 9);
    f.app.typed("c", 9);
    try testing.expect(!f.app.quit and f.app.prompt == null);
    try testing.expect(f.app.doc.dirty());
    try testing.expectEqual(@as(usize, 5), f.app.doc.len());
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
    try testing.expectEqual(Editor.Mode.insert, f.app.ed.mode);
    // A new press of it is an Escape again.
    f.keyDown(ks.escape, .escape, .{}, 31);
    try testing.expectEqual(Editor.Mode.normal, f.app.ed.mode);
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
    try testing.expectEqual(View.Choice.discard, f.app.prompt.?);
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
    _ = f.app.press(r.x + 4, r.y + r.h / 2);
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
    try testing.expect(f.app.doc.dirty());
    try testing.expectEqualStrings("\"binsar.md\" E514: Write error (file system full?). Use :w! to write in place", f.app.ed.message.text());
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
        try testing.expect(!f.app.doc.dirty());
        try testing.expectEqualStrings("\"binsar.md\" written, but the disk didn't confirm it: it may not survive a power cut", f.app.ed.message.text());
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
        try testing.expect(f.app.doc.dirty());
        try testing.expectEqualStrings("\"binsar.md\" E667: Write failed, and the old text couldn't be put back. It is in .folio-0123456789abcdef.bak, beside the file", f.app.ed.message.text());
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
        try testing.expectEqualStrings(c[1], f.app.ed.message.text());
        try testing.expectEqual(Editor.Message.Kind.err, f.app.ed.message.kind);
        try testing.expect(!f.app.quit);
        try testing.expect(f.app.doc.dirty());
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
    try testing.expectEqualStrings("\"binsar.md\" E514: Write error (file system full?)", f.app.ed.message.text());
    try testing.expect(f.app.doc.dirty());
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
    try testing.expect(f.app.doc.dirty());
    try testing.expect(std.mem.startsWith(u8, f.app.ed.message.text(), "WARNING"));
    f.typeText(":");
    f.typeText("w!");
    f.keyDown(input.keys.keysym.enter, .enter, .{}, 3);
    try testing.expect(!f.app.doc.dirty());
    const back = try f.onDisk();
    defer testing.allocator.free(back);
    try testing.expectEqualStrings("xabc\n", back);
}

test "a new file: :w creates it and says [New]" {
    var f: Fixture = undefined;
    try f.init("");
    defer f.deinit();
    try f.tmp.dir.deleteFile(testing.io, "binsar.md");
    f.app.identity = null;
    f.typeText("i");
    f.typeText("hello");
    f.keyDown(input.keys.keysym.enter, .enter, .{}, 1);
    f.keyDown(input.keys.keysym.escape, .escape, .{}, 2);
    f.typeText(":");
    f.typeText("w");
    f.keyDown(input.keys.keysym.enter, .enter, .{}, 3);
    try testing.expectEqualStrings("\"binsar.md\" [New] 1L, 6B written", f.app.ed.message.text());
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
    const cursor = f.app.ed.cursor;
    f.wheel(120, 0);
    const lh = f.app.view.m.line_h;
    // Three rows down from the top's padding.
    try testing.expectEqual(@as(usize, 2), f.app.view.top_line);
    try testing.expectApproxEqAbs(f.app.view.m.pad_top - 3 * lh + 2 * lh, f.app.view.top_y, 0.01);
    f.wheel(0, lh / 2);
    try testing.expectApproxEqAbs(f.app.view.m.pad_top - 3.5 * lh + 2 * lh, f.app.view.top_y, 0.01);
    try testing.expectEqual(cursor, f.app.ed.cursor);
    // A key move brings the cursor's row back into view.
    f.typeText("j");
    try testing.expect(f.app.view.top_line <= 1);
}

test "a click places the cursor where the view drew that character" {
    var f: Fixture = undefined;
    try f.init("first line\nsecond line\n");
    defer f.deinit();
    const v = &f.app.view;
    const l = v.lineLayout(&f.app.doc, 1);
    const s = l.pieces.items[0].stops.items[3];
    const y = v.m.editorTop() + v.top_y + v.m.line_h * 1.5;
    try testing.expectEqual(Press.none, f.app.press(v.gutter.width + s.x + 1, y));
    try testing.expectEqual(f.app.doc.lineRange(1).start + 3, f.app.ed.cursor);
    // The top bar's empty part drags the window.
    try testing.expectEqual(Press.move, f.app.press(v.m.width / 2, v.m.bar_h / 2));
}

test "while a : command is typed, a click on it or on the text changes nothing, as in Neovim (review A5)" {
    var f: Fixture = undefined;
    try f.init("first line\nsecond line\n");
    defer f.deinit();
    const v = &f.app.view;
    f.typeText(":");
    f.typeText("w");
    try testing.expectEqual(Editor.Mode.command, f.app.ed.mode);
    // On the command line, drawn over the bottom of the editor.
    const cmd_y = v.m.footerTop() - v.m.cmdHeight() / 2;
    try testing.expect(v.editorRect().contains(v.m.width / 2, cmd_y));
    try testing.expect(!f.app.placesCursor(v.m.width / 2, cmd_y));
    try testing.expectEqual(Press.none, f.app.press(v.m.width / 2, cmd_y));
    // On the second line's text.
    const text_y = v.m.editorTop() + v.top_y + v.m.line_h * 1.5;
    try testing.expectEqual(Press.none, f.app.press(v.gutter.width + 20, text_y));
    try testing.expectEqual(@as(usize, 0), f.app.ed.cursor);
    try testing.expectEqual(Editor.Mode.command, f.app.ed.mode);
    try testing.expectEqualStrings("w", f.app.ed.command.items);
    // Escape, and the same click places the cursor again.
    f.keyDown(input.keys.keysym.escape, .escape, .{}, 1);
    try testing.expect(f.app.placesCursor(v.gutter.width + 20, text_y));
    _ = f.app.press(v.gutter.width + 20, text_y);
    try testing.expectEqual(@as(usize, 1), f.app.doc.lineOf(f.app.ed.cursor));
}

/// 300 numbered lines, "L000\n" to "L299\n".
fn numbered() [300 * 5]u8 {
    var b: [300 * 5]u8 = undefined;
    for (0..300) |i| _ = std.fmt.bufPrint(b[i * 5 ..][0..5], "L{d:0>3}\n", .{i}) catch unreachable;
    return b;
}

/// The line the cursor is on, as text without its newline (the caller frees it).
fn cursorLine(f: *Fixture) ![]u8 {
    return f.app.doc.copy(testing.allocator, f.app.doc.lineRange(f.app.doc.lineOf(f.app.ed.cursor)));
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
    try testing.expectEqual(Press.none, f.app.press(x, y));
    const t = try cursorLine(&f);
    defer testing.allocator.free(t);
    try testing.expectEqualStrings("L002", t);

    // Scrolled again, and this time the frame goes up: the same click means what it shows now.
    f.wheel(120 * 10, 0);
    try f.app.paint(&list);
    f.app.presented();
    const want = f.app.doc.lineOf(v.hit(&f.app.doc, x, y));
    try testing.expect(want > 20);
    _ = f.app.press(x, y);
    try testing.expectEqual(want, f.app.doc.lineOf(f.app.ed.cursor));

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
    const drawn = f.app.doc.lineOf(v.hit(&f.app.doc, x, y));
    var buf: [4]u8 = undefined;
    const label = try std.fmt.bufPrint(&buf, "L{d:0>3}", .{drawn});
    // Five new lines at the top (Folio has no `dd`), one Enter at a time, no frame since.
    f.typeText("i");
    for (0..5) |i| f.keyDown(input.keys.keysym.enter, .enter, .{}, @intCast(60 + i));
    try testing.expectEqual(@as(usize, 306), f.app.doc.lineCount());
    _ = f.app.press(x, y);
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
    const doc = &f.app.doc;
    try doc.replace(.{ .start = 50, .end = doc.len() }, "");
    for (0..70) |_| {
        try doc.replace(.{ .start = 0, .end = 0 }, "a");
        try doc.replace(.{ .start = 0, .end = 1 }, "");
    }
    try testing.expect(doc.changedSince(v.version) == null);
    f.app.after(false);
    try testing.expect(v.shown.?.top_line <= 10);
    _ = f.app.press(x, y);
    try testing.expect(doc.lineOf(f.app.ed.cursor) <= 10);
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
    const r = v.promptGeometry().button(@backingInt(View.Choice.discard));
    const cx = r.x + r.w / 2;
    const cy = r.y + r.h / 2;
    // Unseen Discard: hovering and clicking where it will be do nothing.
    f.app.hover(cx, cy);
    try testing.expectEqual(first, f.app.prompt.?);
    try testing.expectEqual(Press.none, f.app.press(cx, cy));
    try testing.expect(!f.app.quit and f.app.prompt != null and f.app.doc.dirty());

    // Shown: the same click discards.
    try f.app.paint(&list);
    f.app.presented();
    f.app.hover(cx, cy);
    try testing.expectEqual(View.Choice.discard, f.app.prompt.?);

    // Cancelled by key, but still on screen: a click on the second line hits the prompt's
    // shade, not the text.
    f.keyDown(input.keys.keysym.escape, .escape, .{}, 9);
    try testing.expect(f.app.prompt == null);
    const line2 = v.m.editorTop() + v.top_y + v.m.line_h * 1.5;
    _ = f.app.press(v.gutter.width + 1, line2);
    try testing.expectEqual(@as(usize, 0), f.app.doc.lineOf(f.app.ed.cursor));
    // Once the frame without it is up, the click places the cursor.
    try f.app.paint(&list);
    f.app.presented();
    _ = f.app.press(v.gutter.width + 1, line2);
    try testing.expectEqual(@as(usize, 1), f.app.doc.lineOf(f.app.ed.cursor));

    // Asked again and shown: a click on Discard closes.
    f.app.closeAsked();
    try f.app.paint(&list);
    f.app.presented();
    _ = f.app.press(cx, cy);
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
