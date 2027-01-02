//! The app driven by keys, typed text and the pointer, without a window. Files and tabs are in
//! files_test.zig.

const std = @import("std");
const zui = @import("zui");
const core = @import("core");
const App = @import("App.zig");
const keys = @import("platform/keys.zig");
const Shell = @import("view/Shell.zig");
const test_fonts = @import("test_fonts.zig");

const Io = std.Io;
const testing = std.testing;
const input = zui.input;
const draw = zui.draw;
const Document = core.Document;
const Editor = core.Editor;
const disk = core.disk;
const Recovery = @import("Recovery.zig");
const sys = zui.os.sys;
const Clip = App.Clip;
const Press = App.Press;

/// An app on one file, "binsar.md", in a folder of its own.
pub const Fixture = struct {
    fonts: zui.text.Fonts,
    tmp: testing.TmpDir,
    app: App,
    list: draw.List,

    pub fn init(f: *Fixture, bytes: []const u8) !void {
        f.fonts = test_fonts.fonts();
        f.tmp = testing.tmpDir(.{});
        errdefer f.tmp.cleanup();
        const io = testing.io;
        try f.tmp.dir.writeFile(io, .{ .sub_path = "binsar.md", .data = bytes });
        const opened = try disk.load(io, testing.allocator, f.tmp.dir, "binsar.md");
        defer testing.allocator.free(opened.bytes);
        try f.app.init(testing.allocator, io, f.tmp.dir, "binsar.md", opened.bytes, opened.identity, &f.fonts);
        f.app.resize(920, 724);
        f.list = .init(testing.allocator);
        try f.frame();
    }

    /// Draws the window and shows it: clicks go by what was seen.
    pub fn frame(f: *Fixture) !void {
        try f.app.paint(&f.list);
        f.app.presented();
        f.app.changed = false;
    }

    /// Clicks the middle of `target`, as it is on screen.
    pub fn click(f: *Fixture, target: Shell.Target) !void {
        const r = f.app.shell.rectOf(target) orelse return error.NotOnScreen;
        _ = f.app.press(r.x + r.w / 2, r.y + r.h / 2, .{});
    }

    pub fn deinit(f: *Fixture) void {
        f.list.deinit();
        f.app.deinit();
        f.tmp.cleanup();
    }

    pub fn onDisk(f: *Fixture) ![]u8 {
        return f.tmp.dir.readFileAlloc(testing.io, "binsar.md", testing.allocator, .limited(1 << 20));
    }

    pub fn keyDown(f: *Fixture, sym: u32, key_pos: input.keys.Key, mods: input.keys.Mods, serial: u32) void {
        const k: input.KeyEvent = .{ .key = key_pos, .state = .pressed, .sym = sym, .label = if (sym < 0x80) sym else 0, .mods = mods, .serial = serial };
        f.app.key(&k);
    }

    /// The document's text (the caller frees it).
    pub fn text(f: *Fixture) ![]u8 {
        return f.app.tab.doc.copy(testing.allocator, .{ .start = 0, .end = f.app.tab.doc.len() });
    }

    pub fn typeText(f: *Fixture, words: []const u8) void {
        f.app.typed(words, 0);
    }

    /// The wheel (or a touchpad) with the pointer in the middle of the editor.
    pub fn wheel(f: *Fixture, steps120: i32, dy: f32) void {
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
    try testing.expect(f.app.quit and f.app.asked() == null);
}

test "close guard: Cancel keeps the window and the changes" {
    var f: Fixture = undefined;
    try f.init("abc\n");
    defer f.deinit();
    f.typeText("i");
    f.typeText("x");
    f.app.closeAsked();
    try testing.expectEqual(App.Choice.yes, f.app.asked().?);
    // "c" cancels; the text "c" that the same key commits is dropped.
    f.keyDown('c', .c, .{}, 9);
    f.app.typed("c", 9);
    try testing.expect(!f.app.quit and f.app.asked() == null);
    try testing.expect(f.app.tab.doc.dirty());
    try testing.expectEqual(@as(usize, 5), f.app.tab.doc.len());
    // Escape cancels too.
    f.app.closeAsked();
    f.keyDown(input.keys.keysym.escape, .escape, .{}, 10);
    try testing.expect(!f.app.quit and f.app.asked() == null);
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
    try testing.expectEqual(App.Choice.cancel, f.app.asked().?);
    f.keyDown(ks.enter, .enter, .{}, 21);
    try testing.expect(f.app.asked() == null and !f.app.quit);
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
    try testing.expect(f.app.asked() == null);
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
    try testing.expectEqual(App.Choice.no, f.app.asked().?);
    const r: input.KeyEvent = .{ .key = .down, .state = .repeated, .sym = ks.down, .serial = 40 };
    f.app.key(&r);
    try testing.expectEqual(App.Choice.cancel, f.app.asked().?);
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
    try f.frame();
    try f.click(.{ .item = 0 });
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
    try testing.expect(!f.app.quit and f.app.asked() == null);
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
        f.app.save_fn = Reporting(.{ .bare = true }, {}).save;
        f.typeText("x");
        f.typeText(":");
        f.typeText("w");
        f.keyDown(input.keys.keysym.enter, .enter, .{}, 2);
        try testing.expectEqualStrings("\"binsar.md\" written, but not all of its tags and access rules could be kept", f.app.tab.ed.message.text());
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
        .{ error.ChangedOnDisk, "\"binsar.md\" was not written" },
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
    // It asks; Cancel leaves both as they are.
    try testing.expectEqual(App.Choice.cancel, f.app.asked().?);
    f.keyDown(input.keys.keysym.enter, .enter, .{}, 20);
    try testing.expect(f.app.tab.doc.dirty() and f.app.asked() == null);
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
    const down = struct {
        fn of(v: anytype) f32 {
            return v.m.pad_top + @as(f32, @floatFromInt(v.top_line)) * v.m.line_h - v.top_y;
        }
    }.of;
    // Three rows down from the top's padding.
    try testing.expectEqual(3 * lh, down(&f.app.view));
    // To a whole pixel, so that every line moves by as many.
    f.wheel(0, 12.4);
    try testing.expectEqual(3 * lh + 12, down(&f.app.view));
    // What is left of a pixel isn't lost: a slow finger gets there too.
    for (0..40) |_| f.wheel(0, 0.3);
    try testing.expectApproxEqAbs(3 * lh + 24, down(&f.app.view), 1.01);
    try testing.expectEqual(cursor, f.app.tab.ed.cursor);
    // A key move brings the cursor's row back into view.
    f.typeText("j");
    try testing.expect(f.app.view.top_line <= 1);
}

test "the column shown is the count of characters, in a very long line too" {
    var prng: std.Random.DefaultPrng = .init(5);
    const r = prng.random();
    const parts = [_][]const u8{ "words ", "a", "e\u{301}", "\u{65E5}\u{672C}", "\u{1F468}\u{200D}\u{1F469}", "\u{1F1EE}\u{1F1F3}", "\t", "  ", "\u{628}\u{64E}", "**x**", "\u{1F44D}\u{1F3FD}", "\u{915}\u{94D}\u{937}", "x\u{200B}y", "\u{7F}\u{85}" };
    var line: std.ArrayList(u8) = .empty;
    defer line.deinit(std.testing.allocator);
    while (line.items.len < 150_000) try line.appendSlice(std.testing.allocator, parts[r.uintLessThan(usize, parts.len)]);
    var f: Fixture = undefined;
    try f.init(line.items);
    defer f.deinit();
    const t = f.app.tab;
    for (0..80) |i| {
        t.ed.place(r.uintAtMost(usize, t.doc.len()));
        if (i % 9 == 8) f.app.typed("ie\u{301}x", 0);
        f.app.after(true);
        try testing.expectEqual(t.ed.column(), f.app.columnShown());
        if (t.ed.mode == .insert) _ = try t.ed.input(.named(.escape));
    }
}

test "a click places the cursor where the view drew that character" {
    var f: Fixture = undefined;
    try f.init("first line\nsecond line\n");
    defer f.deinit();
    const v = &f.app.view;
    const l = v.lineLayout(&f.app.tab.doc, 1);
    const s = l.pieces.items[0].stops.items[3];
    const y = v.m.editorTop() + v.top_y + v.m.line_h * 1.5;
    try testing.expectEqual(Press.none, f.app.press(v.textX() + s.x + 1, y, .{}));
    try testing.expectEqual(f.app.tab.doc.lineRange(1).start + 3, f.app.tab.ed.cursor);
    // The top bar's empty part drags the window.
    try testing.expectEqual(Press.move, f.app.press(v.m.width / 2, v.m.bar_h / 2, .{}));
    // Twice makes the window as big as the screen, or as it was; a third press is a first one.
    try testing.expectEqual(Press.maximize, f.app.press(v.m.width / 2, v.m.bar_h / 2, .{ .count = 2 }));
    try testing.expectEqual(Press.move, f.app.press(v.m.width / 2, v.m.bar_h / 2, .{ .count = 3 }));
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
    try testing.expectEqual(Press.none, f.app.press(v.textX() + 20, text_y, .{}));
    try testing.expectEqual(@as(usize, 0), f.app.tab.ed.cursor);
    try testing.expectEqual(Editor.Mode.command, f.app.tab.ed.mode);
    try testing.expectEqualStrings("w", f.app.tab.ed.command.items);
    // Escape, and the same click places the cursor again.
    f.keyDown(input.keys.keysym.escape, .escape, .{}, 1);
    try testing.expect(f.app.placesCursor(v.textX() + 20, text_y));
    _ = f.app.press(v.textX() + 20, text_y, .{});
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
    const x = v.textX() + 1;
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
    const x = v.textX() + 1;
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
    const x = v.textX() + 1;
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
    const first = f.app.asked().?;
    // In the middle, where Discard will be.
    const cx: f32 = 460;
    const cy: f32 = 0.14 * 724 + 6 + 2 * 12 + 1.3 * 12 + 1.5 * (0.96 * 12 + 1.3 * 12);
    // Unseen Discard: hovering and clicking where it will be do nothing.
    f.app.pointTo(cx, cy);
    try testing.expectEqual(first, f.app.asked().?);
    try testing.expectEqual(Press.none, f.app.press(cx, cy, .{}));
    try testing.expect(!f.app.quit and f.app.asked() != null and f.app.tab.doc.dirty());

    // Shown: the same click discards.
    try f.app.paint(&list);
    f.app.presented();
    f.app.pointTo(cx, cy);
    try testing.expectEqual(App.Choice.no, f.app.asked().?);

    // Cancelled by key, but still on screen: a click on the second line hits the prompt's
    // shade, not the text.
    f.keyDown(input.keys.keysym.escape, .escape, .{}, 9);
    try testing.expect(f.app.asked() == null);
    const line2 = v.m.editorTop() + v.top_y + v.m.line_h * 1.5;
    _ = f.app.press(v.textX() + 1, line2, .{});
    try testing.expectEqual(@as(usize, 0), f.app.tab.doc.lineOf(f.app.tab.ed.cursor));
    // Once the frame without it is up, the click places the cursor.
    try f.app.paint(&list);
    f.app.presented();
    _ = f.app.press(v.textX() + 1, line2, .{});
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
    try testing.expectEqualStrings("binsar.md \u{2014} Text Editor", f.app.title(&buf));
    f.typeText("i");
    f.typeText("x");
    try testing.expectEqualStrings("binsar.md * \u{2014} Text Editor", f.app.title(&buf));
    f.keyDown(input.keys.keysym.escape, .escape, .{}, 1);
    f.typeText(":");
    f.typeText("w");
    f.keyDown(input.keys.keysym.enter, .enter, .{}, 2);
    try testing.expectEqualStrings("binsar.md \u{2014} Text Editor", f.app.title(&buf));
    // Undone past the save: unsaved again.
    f.typeText("u");
    try testing.expectEqualStrings("binsar.md * \u{2014} Text Editor", f.app.title(&buf));
    // No room: just the app's name.
    var small: [8]u8 = undefined;
    try testing.expectEqualStrings("Text Editor", f.app.title(&small));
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
    _ = f.app.press(f.app.view.textX() + 1, 60, .{});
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
    return .{ v.textX() + c.x + 0.5, y + (@as(f32, @floatFromInt(c.row)) + 0.5) * v.m.line_h };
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

test "a drag goes on by words after a double click and by lines after a triple one, to both sides" {
    for ([_]bool{ true, false }) |vim| {
        var f: Fixture = undefined;
        try f.init("one two, three\n\nfour five\nsix\n");
        defer f.deinit();
        if (!vim) f.app.toggleVim();
        // In "two".
        const a = pointAt(&f, 0, 5);
        _ = f.app.press(a[0], a[1], .{ .count = 2 });
        const Drag = struct { usize, u32, []const u8 };
        for ([_]Drag{
            .{ 0, 5, "two" },
            .{ 0, 11, "two, three" },
            .{ 2, 6, "two, three\n\nfour five" },
            .{ 1, 0, "two, three\n" },
            .{ 0, 1, "one two" },
            .{ 0, 6, "two" },
        }) |d| {
            const to = pointAt(&f, d[0], d[1]);
            f.app.dragTo(to[0], to[1]);
            try testing.expectEqualStrings(d[2], selected(&f));
        }
        const end = if (vim) "" else "\n";
        const b = pointAt(&f, 2, 5);
        _ = f.app.press(b[0], b[1], .{ .count = 3 });
        for ([_]struct { usize, u32, []const u8, bool }{
            .{ 2, 7, "four five", true },
            .{ 3, 1, "four five\nsix", true },
            .{ 0, 9, "one two, three\n\nfour five", true },
        }) |d| {
            const to = pointAt(&f, d[0], d[1]);
            f.app.dragTo(to[0], to[1]);
            const got = selected(&f);
            try testing.expect(std.mem.endsWith(u8, got, end));
            try testing.expectEqualStrings(d[2], got[0 .. got.len - end.len]);
        }
        // Text typed with the button still down took the line away: letters from there.
        f.app.typed(if (vim) "d" else "x", 0);
        f.app.dragTo(a[0], a[1]);
        try testing.expect(f.app.tab.ed.cursor <= f.app.tab.doc.len());
        f.app.release();
    }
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
    try f.click(.mode);
    try testing.expect(!f.app.shared.vim_keys);
    f.typeText("dd");
    try expectText(&f, "ddabc\n");
    try f.frame();
    try f.click(.mode);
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

    pub fn init(l: *Lives, bytes: []const u8) !void {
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
        try l.app.init(testing.allocator, testing.io, l.tmp.dir, "binsar.md", opened.bytes, opened.identity, &l.fonts);
        l.app.resize(920, 724);
        l.app.useRecovery(.{ .block = &l.block });
    }

    pub fn deinit(l: *Lives) void {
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
        // An old copy may still be on its way out.
        l.app.recovery.?.done.waitFor(l.app.tab.copy.ticket);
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
        return l.app.asking(buf);
    }
};

test "unsaved text of a folio that died is back: one u takes it out, :w keeps it" {
    var l: Lives = undefined;
    try l.init("one\n");
    defer l.deinit();
    l.keys("ggOzero\x1b");
    try testing.expect(l.app.tick(sys.monoNs()) != null);
    try l.later();
    try l.die();
    try testing.expectEqual(null, l.app.asked());
    try l.expect("zero\none\n");
    try testing.expect(l.app.tab.doc.dirty());
    try l.file("one\n");
    // Dying once more before anything is saved or typed loses nothing.
    try l.die();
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
    try testing.expectEqual(null, l.app.asked());
}

test "unsaved text offered: Later asks again the next time, Discard never" {
    var l: Lives = undefined;
    try l.init("one\n");
    defer l.deinit();
    l.keys("x");
    try l.later();
    // Somebody wrote the file since.
    l.app.deinit();
    try l.tmp.dir.writeFile(testing.io, .{ .sub_path = "binsar.md", .data = "two\n" });
    try l.start();
    l.press(input.keys.keysym.escape, .escape);
    try testing.expectEqual(null, l.app.asked());
    try l.expect("two\n");
    try l.die();
    try testing.expectEqual(App.Choice.yes, l.app.asked().?);
    l.press('d', .d);
    l.press(input.keys.keysym.enter, .enter);
    try l.expect("two\n");
    try l.die();
    try testing.expectEqual(null, l.app.asked());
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
    try testing.expectEqual(null, l.app.asked());
    try testing.expectEqual(0, l.app.left.?.items.items.len);
}

test "leaving leaves no copy after :q! and a save" {
    for ([_][]const u8{ ":q!\r", ":wq\r" }) |how| {
        var l: Lives = undefined;
        try l.init("one\n");
        defer l.deinit();
        l.keys("x");
        try l.later();
        l.keys(how);
        try testing.expect(l.app.quit);
        try l.die();
        try testing.expectEqual(null, l.app.asked());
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

test "a cursor move redraws only the rows it left and entered and the status bar's position" {
    var f: Fixture = undefined;
    try f.init("one\ntwo\nthree\nfour\nfive\n");
    defer f.deinit();
    const gpa = testing.allocator;
    var list: draw.List = .init(gpa);
    defer list.deinit();
    var damage: draw.Damage = .init(gpa);
    defer damage.deinit();
    const scale: draw.Scale = .whole(1);
    list.reset();
    try f.app.paint(&list);
    _ = try damage.compute(&list, scale, 920, 724);
    // Nothing changed: nothing to redraw.
    list.reset();
    try f.app.paint(&list);
    try testing.expect((try damage.compute(&list, scale, 920, 724)).isEmpty());
    // Down one line.
    f.typeText("j");
    list.reset();
    try f.app.paint(&list);
    const region = try damage.compute(&list, scale, 920, 724);
    const b = region.bounds();
    const row_top: i32 = @intFromFloat(@floor(f.app.view.m.editorTop() + f.app.view.top_y));
    const lh = f.app.view.m.line_h;
    // The two rows, and the footer: nothing from rows three to five. The tracker pads each
    // element's bounds by a few pixels for antialiasing and ink.
    const slack = 4;
    for (region.items()) |r| {
        const in_rows = r.y0 >= row_top - slack and r.y1 <= row_top + @as(i32, @intFromFloat(@ceil(2 * lh))) + slack;
        const in_footer = r.y0 >= @as(i32, @intFromFloat(@floor(f.app.view.m.footerTop())));
        if (!(in_rows or in_footer)) std.debug.print("damaged {any}, rows from {d}\n", .{ r, row_top });
        try testing.expect(in_rows or in_footer);
    }
    try testing.expect(b.y1 > @as(i32, @intFromFloat(f.app.view.m.footerTop())));
}

test "the tab's name is drawn in the middle of the bar" {
    var f: Fixture = undefined;
    try f.init("abc\n");
    defer f.deinit();
    const gpa = testing.allocator;
    var list: draw.List = .init(gpa);
    defer list.deinit();
    try f.app.paint(&list);
    var cache: zui.text.GlyphCache = try .init(gpa, .{});
    defer cache.deinit();
    var renderer: zui.text.Renderer = .{ .fonts = f.app.view.fonts, .cache = &cache };
    const w = 920;
    const h = 724;
    const pixels = try gpa.alloc(u32, w * h);
    defer gpa.free(pixels);
    @memset(pixels, 0);
    var canvas: draw.Canvas = .init(pixels, w, h, .argb8888, .whole(1));
    draw.replay(&canvas, &list, &.{draw.DeviceRect.whole(w, h)}, .{ .text = renderer.textRenderer() });
    // The name's columns; rows with a bright pixel (the text is light on a dark tab).
    const vm = &f.app.view.m;
    const tab = f.app.shell.rectOf(.{ .tab = f.app.tab.id }).?;
    const x0: usize = @intFromFloat(@ceil(tab.x + vm.tab_pad + vm.tab_icon + vm.tab_gap_in));
    const x1: usize = x0 + 60;
    var first: ?usize = null;
    var last: usize = 0;
    for (0..40) |y| {
        for (x0..x1) |x| {
            const px = pixels[y * w + x];
            const bright = @max(px >> 16 & 0xff, px >> 8 & 0xff, px & 0xff);
            if (bright > 150) {
                if (first == null) first = y;
                last = y;
                break;
            }
        }
    }
    try testing.expectEqual(@as(?usize, 13), first);
    try testing.expectEqual(@as(usize, 21), last);
}

test "the close prompt has the reference's --curve corners; its buttons stay round (review A16)" {
    var f: Fixture = undefined;
    try f.init("abc\n");
    defer f.deinit();
    var list: draw.List = .init(testing.allocator);
    defer list.deinit();
    f.typeText("x");
    f.app.closeAsked();
    f.keyDown(input.keys.keysym.down, .down, .{}, 1);
    try f.app.paint(&list);
    f.app.presented();
    const box = f.app.shell.rectOf(.inside).?;
    const line = f.app.shell.rectOf(.{ .item = 1 }).?;
    var dialog: ?draw.canvas.BoxStyle = null;
    var picked: ?draw.canvas.BoxStyle = null;
    for (list.commands.items) |c| switch (c) {
        .box => |b| {
            if (std.meta.eql(b.rect, box)) {
                dialog = b.style;
                // The shadow is drawn from the same box, so it takes the same corners.
                try testing.expect(b.shadow != null);
            }
            if (std.meta.eql(b.rect, line)) picked = b.style;
        },
        else => {},
    };
    try testing.expectEqual(@as(f32, 9), dialog.?.radius);
    try testing.expectEqual(Shell.curve, dialog.?.exponent);
    try testing.expectEqual(@as(f32, 4), picked.?.radius);
    try testing.expectEqual(draw.circle_exponent, picked.?.exponent);
}
