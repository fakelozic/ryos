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
/// A key the prompt used: the text it typed (a commit with the same serial) is dropped.
swallow: ?u32 = null,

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

/// The window's title: "binsar.md — folio".
pub fn title(a: *const App, buf: []u8) []const u8 {
    return std.fmt.bufPrint(buf, "{s} \u{2014} folio", .{a.name}) catch "folio";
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

// ── Keyboard ──

/// Text the seat committed (typed, composed or repeated), with the serial of the key that typed
/// it.
pub fn typed(a: *App, words: []const u8, serial: u32) void {
    if (a.swallow) |s| if (s == serial) {
        a.swallow = null;
        return;
    };
    // The prompt takes keys, not text.
    if (a.prompt != null) return;
    a.run(.{ .text = words });
}

/// A key pressed, repeated or released.
pub fn key(a: *App, k: *const input.KeyEvent) void {
    if (!k.down()) return;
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
    if (a.prompt != null) {
        if (a.view.promptAt(x, y)) |choice| a.answer(choice);
        return .none;
    }
    if (a.view.onTabClose(a.name, x, y)) {
        a.closeAsked();
        return .none;
    }
    if (a.view.onBar(a.name, x, y)) return .move;
    if (a.view.editorRect().contains(x, y)) {
        a.ed.place(a.view.hit(&a.doc, x, y));
        a.after(true);
    }
    return .none;
}

/// The pointer moved to window point (`x`, `y`): the prompt's buttons follow it, as the
/// reference's do on hover.
pub fn hover(a: *App, x: f32, y: f32) void {
    if (a.prompt == null) return;
    const choice = a.view.promptAt(x, y) orelse return;
    if (a.prompt.? == choice) return;
    a.prompt = choice;
    a.changed = true;
}

/// A wheel or a touchpad scrolled over the editor: `steps120` from a wheel (120 a notch), else
/// `dy` in logical pixels. Scrolling never moves the cursor.
pub fn wheel(a: *App, steps120: i32, dy: f32) void {
    if (a.prompt != null) return;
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
    // Whatever the key typed belongs to the prompt.
    a.swallow = k.serial;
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
    const id = a.save_fn(a.io, a.gpa, a.dir, a.path, &a.doc, a.identity, .{ .force = force }) catch |err| {
        a.sayError(err);
        return false;
    };
    a.identity = id;
    a.doc.markSaved(state);
    a.ed.wrote(a.name, new, id.size);
    a.changed = true;
    return true;
}

fn sayError(a: *App, err: anyerror) void {
    const n = a.name;
    switch (err) {
        error.ChangedOnDisk => a.ed.say(.err, "WARNING: The file has been changed since reading it!!! Use :w! to write anyway", .{}),
        error.HardLinked => a.ed.say(.err, "\"{s}\" has other hard links: a safe save would split them. Use :w! to write in place", .{n}),
        error.AccessDenied, error.PermissionDenied, error.ReadOnlyFileSystem => a.ed.say(.err, "\"{s}\" E212: Can't open file for writing", .{n}),
        error.NoSpaceLeft, error.DiskQuota => a.ed.say(.err, "\"{s}\" E514: Write error (file system full?)", .{n}),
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
    try testing.expectEqualStrings("\"binsar.md\" E514: Write error (file system full?)", f.app.ed.message.text());
}

fn Failing(comptime e: disk.SaveError) type {
    return struct {
        fn save(io: Io, gpa: std.mem.Allocator, dir: Io.Dir, sub_path: []const u8, doc: *const Document, expected: ?disk.Identity, options: disk.SaveOptions) disk.SaveError!disk.Identity {
            _ = .{ io, gpa, dir, sub_path, doc, expected, options };
            return e;
        }
    };
}

test "each save error shows its message, keeps the buffer, and :wq doesn't quit" {
    const cases = .{
        .{ error.ChangedOnDisk, "WARNING: The file has been changed since reading it!!! Use :w! to write anyway" },
        .{ error.HardLinked, "\"binsar.md\" has other hard links: a safe save would split them. Use :w! to write in place" },
        .{ error.AccessDenied, "\"binsar.md\" E212: Can't open file for writing" },
        .{ error.NoSpaceLeft, "\"binsar.md\" E514: Write error (file system full?)" },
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
    f.app.wheel(120, 0);
    const lh = f.app.view.m.line_h;
    // Three rows down from the top's padding.
    try testing.expectEqual(@as(usize, 2), f.app.view.top_line);
    try testing.expectApproxEqAbs(f.app.view.m.pad_top - 3 * lh + 2 * lh, f.app.view.top_y, 0.01);
    f.app.wheel(0, lh / 2);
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
    const s = l.stops.items[3];
    const y = v.m.editorTop() + v.top_y + v.m.line_h * 1.5;
    try testing.expectEqual(Press.none, f.app.press(v.gutter.width + s.x + 1, y));
    try testing.expectEqual(f.app.doc.lineRange(1).start + 3, f.app.ed.cursor);
    // The top bar's empty part drags the window.
    try testing.expectEqual(Press.move, f.app.press(v.m.width / 2, v.m.bar_h / 2));
}
