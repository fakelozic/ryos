//! Files, tabs, folders and what lies over the text, driven as the window drives the app: keys with
//! serials, clicks on what the last frame showed, a clock that is told.

const std = @import("std");
const zui = @import("zui");
const core = @import("core");
const App = @import("App.zig");
const files_mod = @import("files.zig");
const Shell = @import("view/Shell.zig");
const themes = @import("view/theme.zig");
const Family = @import("view/fonts.zig").Family;
const test_fonts = @import("test_fonts.zig");

const Io = std.Io;
const testing = std.testing;
const gpa = testing.allocator;
const input = zui.input;
const ks = input.keys.keysym;
const sys = zui.os.sys;
const disk = core.disk;

/// A home folder with notes in it, and folios started in it one after the other.
pub const World = struct {
    fonts: zui.text.Fonts,
    tmp: testing.TmpDir,
    root_buf: [4096]u8 = undefined,
    root: []const u8 = "",
    env_buf: [2][4200]u8 = undefined,
    block: [2:null]?[*:0]const u8 = .{ null, null },
    app: App = undefined,
    list: zui.draw.List = undefined,
    running: bool = false,
    serial: u32 = 100,
    now: u64 = 0,

    pub fn init(w: *World, files: []const [2][]const u8) !void {
        w.* = .{ .fonts = test_fonts.fonts(), .tmp = testing.tmpDir(.{}) };
        w.root = w.root_buf[0..try w.tmp.dir.realPath(testing.io, &w.root_buf)];
        w.block[0] = try std.fmt.bufPrintSentinel(&w.env_buf[0], "HOME={s}/home", .{w.root}, 0);
        w.block[1] = try std.fmt.bufPrintSentinel(&w.env_buf[1], "XDG_STATE_HOME={s}/state", .{w.root}, 0);
        try w.tmp.dir.createDirPath(testing.io, "home");
        for (files) |f| try w.write(f[0], f[1]);
        w.list = .init(gpa);
        w.now = sys.monoNs();
    }

    pub fn deinit(w: *World) void {
        w.stop();
        w.list.deinit();
        w.tmp.cleanup();
    }

    pub fn write(w: *World, name: []const u8, bytes: []const u8) !void {
        var buf: [300]u8 = undefined;
        const sub = try std.fmt.bufPrint(&buf, "home/{s}", .{name});
        try w.tmp.dir.createDirPath(testing.io, std.fs.path.dirname(sub).?);
        try w.tmp.dir.writeFile(testing.io, .{ .sub_path = sub, .data = bytes });
    }

    pub fn path(w: *World, buf: []u8, name: []const u8) []const u8 {
        return std.fmt.bufPrint(buf, "{s}/home/{s}", .{ w.root, name }) catch unreachable;
    }

    /// Ends the one before it without a word, as if it died: what isn't saved is only in its copy.
    pub fn stop(w: *World) void {
        if (w.running) w.app.deinit();
        w.running = false;
    }

    const How = union(enum) { folder: []const u8, files: []const []const u8, last };

    pub fn start(w: *World, how: How) !void {
        w.stop();
        const a = &w.app;
        try a.init(gpa, testing.io, w.tmp.dir, "", "", null, &w.fonts);
        w.running = true;
        if (how == .files) {
            // As main does it: the first one is the first document.
            a.deinit();
            w.running = false;
            var buf: [4200]u8 = undefined;
            const first = w.path(&buf, how.files[0]);
            const got = disk.load(testing.io, gpa, w.tmp.dir, first) catch null;
            defer if (got) |g| gpa.free(g.bytes);
            try a.init(gpa, testing.io, w.tmp.dir, first, if (got) |g| g.bytes else "", if (got) |g| g.identity else null, &w.fonts);
            w.running = true;
        }
        a.resize(1280, 800);
        a.useState(.{ .block = &w.block });
        switch (how) {
            .last => a.openLast(),
            .folder => |f| {
                var buf: [4200]u8 = undefined;
                a.openFolder(w.path(&buf, f));
            },
            .files => |all| {
                a.openBeside();
                const front = a.tab.id;
                for (all[1..]) |f| {
                    var buf: [4200]u8 = undefined;
                    _ = a.openOrNew(w.path(&buf, f));
                }
                _ = a.bring(front);
            },
        }
        a.useRecovery(.{ .block = &w.block });
        try w.frame();
    }

    pub fn frame(w: *World) !void {
        try w.app.paint(&w.list);
        w.app.presented();
        w.app.changed = false;
    }

    pub fn click(w: *World, target: Shell.Target) !void {
        try w.frame();
        const r = w.app.shell.rectOf(target) orelse return error.NotOnScreen;
        _ = w.app.press(r.x + r.w / 2, r.y + r.h / 2, .{});
        try w.frame();
    }

    /// Whether `words` are on screen, as one piece of text drawn whole.
    pub fn shows(w: *World, words: []const u8) bool {
        for (w.list.commands.items) |*c| if (c.* == .text and std.mem.eql(u8, w.list.textOf(&c.text), words)) return true;
        return false;
    }

    /// Clicks file or folder `sub` in the tree.
    pub fn clickFile(w: *World, sub: []const u8) !void {
        const tree = &w.app.tree.?;
        try w.click(.{ .row = .{ .version = tree.version, .index = @intCast(tree.rowOf(sub) orelse return error.NotInTree) } });
    }

    pub fn down(w: *World, sym: u32, at: input.keys.Key, mods: input.keys.Mods) void {
        w.serial += 2;
        w.app.key(&.{ .key = at, .state = .pressed, .sym = sym, .label = if (sym < 0x80) sym else 0, .mods = mods, .serial = w.serial });
    }

    pub fn repeat(w: *World, sym: u32, at: input.keys.Key) void {
        w.app.key(&.{ .key = at, .state = .repeated, .sym = sym, .label = if (sym < 0x80) sym else 0, .serial = w.serial });
    }

    pub fn ctrl(w: *World, comptime c: u8) void {
        w.down(c, @field(input.keys.Key, &.{c}), .{ .ctrl = true });
    }

    pub fn alt(w: *World, comptime c: u8) void {
        w.down(c, @field(input.keys.Key, &.{c}), .{ .alt = true });
    }

    /// Types as a keyboard does: each key an event, then its text. `\r` is Enter, `\x1b` Escape.
    pub fn keys(w: *World, words: []const u8) void {
        for (words) |c| switch (c) {
            '\r' => w.down(ks.enter, .enter, .{}),
            0x1b => w.down(ks.escape, .escape, .{}),
            else => {
                w.down(c, std.meta.stringToEnum(input.keys.Key, &.{std.ascii.toLower(c)}) orelse @fromBackingInt(0), .{});
                w.app.typed(&.{c}, w.serial);
            },
        };
    }

    /// Time passes: everything that was due is done.
    pub fn wait(w: *World) void {
        for (0..20) |_| {
            w.now += std.time.ns_per_s;
            if (w.app.watch) |*watch| if (watch.fd != null) w.app.watchTold(w.now);
            _ = w.app.tick(w.now);
            for (w.app.tabs.items) |t| if (w.app.recovery) |*r| r.done.waitFor(t.copy.ticket);
        }
    }

    /// Waits until the finder has all it finds.
    pub fn search(w: *World) !void {
        const until = sys.monoNs() + 20 * std.time.ns_per_s;
        while (sys.monoNs() < until) {
            _ = w.app.tick(w.now);
            if (w.app.over != .find) return;
            const f = &w.app.over.find;
            if (f.done and !f.old) return w.frame();
            sys.sleepNs(100 * std.time.ns_per_us);
        }
        return error.NoAnswer;
    }

    /// The finder's rows, one a line: name, snippet and what is at the right.
    pub fn expectRows(w: *World, want: []const u8) !void {
        var out: std.Io.Writer.Allocating = .init(gpa);
        defer out.deinit();
        for (w.app.over.find.rows.items.items) |r| {
            try out.writer.print("{s}{s}{s}{s}{s}\n", .{ r.name, if (r.more.len > 0) " | " else "", r.more, if (r.hint.len > 0) " | " else "", r.hint });
        }
        try testing.expectEqualStrings(want, out.written());
    }

    /// The text that is marked as found.
    pub fn marked(w: *World) []const u8 {
        const f = w.app.found orelse return "";
        return w.app.tab.doc.slice(.{ .start = f.place.start, .end = f.place.end });
    }

    pub fn expectTabs(w: *World, want: []const u8) !void {
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(gpa);
        for (w.app.tabs.items) |t| {
            if (out.items.len > 0) try out.append(gpa, ' ');
            if (t == w.app.tab) try out.append(gpa, '>');
            try out.appendSlice(gpa, t.label);
            if (t.doc.dirty()) try out.append(gpa, '*');
        }
        try testing.expectEqualStrings(want, out.items);
    }

    pub fn expectText(w: *World, want: []const u8) !void {
        const d = &w.app.tab.doc;
        try testing.expectEqualStrings(want, d.slice(.{ .start = 0, .end = d.len() }));
    }

    pub fn expectFile(w: *World, name: []const u8, want: ?[]const u8) !void {
        var buf: [4200]u8 = undefined;
        const got = w.tmp.dir.readFileAlloc(testing.io, w.path(&buf, name), gpa, .limited(1 << 20)) catch |err| {
            if (err == error.FileNotFound and want == null) return;
            return err;
        };
        defer gpa.free(got);
        try testing.expectEqualStrings(want orelse return error.FileIsThere, got);
    }

    pub fn expectSaid(w: *World, want: []const u8) !void {
        try testing.expectEqualStrings(want, w.app.tab.ed.message.text());
    }

    pub fn expectAsked(w: *World, want: []const u8) !void {
        var buf: [600]u8 = undefined;
        try testing.expectEqualStrings(want, w.app.asking(&buf));
    }
};

const two = [_][2][]const u8{
    .{ "one/notes.md", "# One\n\nfirst folder\n" },
    .{ "two/notes.md", "# Two\n\nsecond folder\n" },
    .{ "one/sub/deep.md", "deep\n" },
    .{ "one/todo.txt", "plain\n" },
};

test "two folders with a file of the same name keep their own tabs, fonts and places over a restart" {
    var w: World = undefined;
    try w.init(&two);
    defer w.deinit();
    try w.start(.{ .folder = "one" });
    try w.expectTabs(">untitled");
    try w.clickFile("notes.md");
    try w.clickFile("sub");
    try w.clickFile("sub/deep.md");
    try w.expectTabs("notes.md >sub/deep.md");
    try w.click(.{ .tab = w.app.tabs.items[0].id });
    w.keys(":font inter\rG");
    w.wait();
    try w.start(.{ .folder = "two" });
    try w.clickFile("notes.md");
    w.keys(":font ubuntu\rjl");
    try w.expectTabs(">notes.md");
    w.wait();
    // The first folder again, in the same window: its tabs come back, with both looks.
    var buf: [4200]u8 = undefined;
    w.app.openFolder(w.path(&buf, "one"));
    try w.expectTabs(">notes.md sub/deep.md");
    try testing.expectEqual(Family.inter, w.app.tab.family);
    try testing.expectEqual(w.app.tab.doc.len(), w.app.tab.ed.cursor);
    try testing.expect(w.app.tabs.items[1].asleep);
    try testing.expect(w.app.tree.?.rowOf("sub/deep.md") != null);
    try w.start(.{ .folder = "two" });
    try w.expectTabs(">notes.md");
    try testing.expectEqual(Family.ubuntu, w.app.tab.family);
    try testing.expectEqual(1, w.app.tab.doc.lineOf(w.app.tab.ed.cursor));
    try w.expectText("# Two\n\nsecond folder\n");
    // Without a word it is the folder used last.
    try w.start(.last);
    try w.expectText("# Two\n\nsecond folder\n");
    w.down(ks.tab, .tab, .{ .ctrl = true });
    try w.expectTabs(">notes.md");
}

test "a file has one tab, whatever path leads to it" {
    var w: World = undefined;
    try w.init(&two);
    defer w.deinit();
    try w.tmp.dir.symLink(testing.io, "notes.md", "home/one/link.md", .{});
    try w.start(.{ .folder = "one" });
    try w.clickFile("notes.md");
    w.keys("x");
    try w.clickFile("todo.txt");
    try w.clickFile("link.md");
    try w.expectTabs(">notes.md* todo.txt");
    w.keys(":e sub/../notes.md\r");
    w.keys(":e ~/one/notes.md\r");
    try w.expectTabs(">notes.md* todo.txt");
    try w.expectText(" One\n\nfirst folder\n");
    // Ctrl+Tab goes around, and so do :bn and :bp.
    w.down(ks.tab, .tab, .{ .ctrl = true });
    try w.expectTabs("notes.md* >todo.txt");
    w.keys(":bn\r");
    try w.expectTabs(">notes.md* todo.txt");
    w.down(ks.left_tab, .tab, .{ .ctrl = true, .shift = true });
    try w.expectTabs("notes.md* >todo.txt");
    w.keys(":bp\r");
    try w.expectTabs(">notes.md* todo.txt");
}

/// No copies can be written: `keepAll` fails, and closing has to ask.
fn withoutCopies(w: *World) void {
    w.app.recovery.?.deinit();
    w.app.recovery = null;
}

test "closing the window without copies asks about every unsaved text, and a Cancel at the last one drops nothing" {
    var w: World = undefined;
    try w.init(&.{ .{ "n/a.md", "a\n" }, .{ "n/b.md", "b\n" }, .{ "n/c.md", "c\n" } });
    defer w.deinit();
    try w.start(.{ .files = &.{ "n/a.md", "n/b.md", "n/c.md" } });
    for (0..3) |_| {
        w.keys("iX\x1b");
        w.keys(":bn\r");
    }
    try w.expectTabs(">a.md* b.md* c.md*");
    withoutCopies(&w);
    w.app.closeAsked();
    try w.expectAsked("Save changes to a.md?");
    w.keys("d");
    try w.expectAsked("Save changes to b.md?");
    w.keys("s");
    try w.expectAsked("Save changes to c.md?");
    w.keys("\x1b");
    try testing.expect(!w.app.quit);
    try w.expectTabs("a.md* b.md >c.md*");
    try w.expectFile("n/b.md", "Xb\n");
    try w.expectFile("n/a.md", "a\n");
    // The Discard from before doesn't count any more.
    w.ctrl('q');
    try w.expectAsked("Save changes to c.md?");
    w.keys("d");
    try w.expectAsked("Save changes to a.md?");
    w.keys("d");
    try testing.expect(w.app.quit);
    try w.expectFile("n/a.md", "a\n");
    try w.expectFile("n/c.md", "c\n");
}

test "two clicks on the × of a tab close that one only, never the window with the other's text" {
    var w: World = undefined;
    try w.init(&.{ .{ "n/a.md", "a\n" }, .{ "n/b.md", "b\n" } });
    defer w.deinit();
    for ([_]bool{ false, true }) |middle| {
        try w.start(.{ .files = &.{ "n/a.md", "n/b.md" } });
        w.keys("iX\x1b");
        try w.frame();
        const r = w.app.shell.rectOf(.{ .tab_close = w.app.tabs.items[1].id }).?;
        // Both before a frame without that tab is on screen.
        for (0..2) |_| if (middle) w.app.pressMiddle(r.x + 5, r.y + 5) else {
            _ = w.app.press(r.x + 5, r.y + 5, .{});
            w.app.release();
        };
        try testing.expect(!w.app.quit);
        try w.expectTabs(">a.md*");
        w.keys(":q!\r");
    }
}

test "undo brings the file's byte mark back with its text: what counts as saved is what the file holds" {
    var w: World = undefined;
    try w.init(&.{.{ "n/a.md", "\xEF\xBB\xBFa\n" }});
    defer w.deinit();
    try w.start(.{ .files = &.{"n/a.md"} });
    // Its unsaved text from before the file had the mark.
    try w.app.tab.ed.takeFile("a and more\n");
    try testing.expect(w.app.tab.doc.dirty() and !w.app.tab.doc.bom);
    w.keys("u");
    try testing.expect(!w.app.tab.doc.dirty() and w.app.tab.doc.bom);
    w.down('r', .r, .{ .ctrl = true });
    try testing.expect(w.app.tab.doc.dirty() and !w.app.tab.doc.bom);
    // Only the mark differs: that is a change too.
    w.keys("u");
    try w.app.tab.ed.takeFile("a\n");
    try testing.expect(w.app.tab.doc.dirty());
    w.keys(":w\r");
    try w.expectFile("n/a.md", "a\n");
    try testing.expect(!w.app.tab.doc.dirty());
}

test "closing one tab asks about that one; the last tab closes the window" {
    var w: World = undefined;
    try w.init(&.{ .{ "n/a.md", "a\n" }, .{ "n/b.md", "b\n" } });
    defer w.deinit();
    try w.start(.{ .files = &.{ "n/a.md", "n/b.md" } });
    w.keys("iX\x1b");
    try w.click(.{ .tab = w.app.tabs.items[1].id });
    // The × of a tab that isn't in front.
    try w.click(.{ .tab_close = w.app.tabs.items[0].id });
    try w.expectAsked("Save changes to a.md?");
    try w.click(.{ .item = 2 });
    try w.expectTabs(">a.md* b.md");
    try w.click(.{ .tab_close = w.app.tabs.items[0].id });
    try w.click(.{ .item = 1 });
    try w.expectTabs(">b.md");
    try w.expectFile("n/a.md", "a\n");
    w.keys("iY\x1b:q\r");
    try w.expectSaid("E37: No write since last change (add ! to override)");
    w.keys(":wq\r");
    try testing.expect(w.app.quit);
    try w.expectFile("n/b.md", "Yb\n");
}

test ":qa refuses, :wa writes all, :wqa and :qa! close all" {
    var w: World = undefined;
    try w.init(&.{ .{ "n/a.md", "a\n" }, .{ "n/b.md", "b\n" } });
    defer w.deinit();
    try w.start(.{ .files = &.{ "n/a.md", "n/b.md" } });
    w.keys(":bn\riX\x1b:bp\r");
    w.keys(":qa\r");
    try w.expectSaid("E162: No write since last change for b.md");
    try w.expectTabs("a.md >b.md*");
    w.keys(":bp\r:wa\r");
    try w.expectSaid("1 file written");
    try w.expectTabs(">a.md b.md");
    try w.expectFile("n/b.md", "Xb\n");
    w.keys("iZ\x1b:qa!\r");
    try testing.expect(w.app.quit);
    try w.expectFile("n/a.md", "a\n");
    try w.start(.{ .files = &.{ "n/a.md", "n/b.md" } });
    w.keys("iZ\x1b:bn\riZ\x1b:wqa\r");
    try testing.expect(w.app.quit);
    try w.expectFile("n/a.md", "Za\n");
    try w.expectFile("n/b.md", "ZXb\n");
}

test "a new note opens at once: no name is asked for, and what is typed goes into it" {
    var w: World = undefined;
    try w.init(&two);
    defer w.deinit();
    try w.start(.{ .folder = "one" });
    try w.clickFile("notes.md");
    w.alt('n');
    try testing.expect(w.app.over == .none);
    try w.expectTabs("notes.md >untitled");
    try testing.expectEqual(core.Editor.Mode.insert, w.app.tab.ed.mode);
    // The key that opened it repeats: that isn't for the text.
    w.repeat('n', .n);
    w.app.typed("n", w.serial);
    w.keys("milk");
    try w.expectText("milk");
    // Another one, by the buttons and as a command. One with nothing in it is used again.
    try w.click(.new);
    try w.expectTabs("notes.md untitled* >untitled");
    try w.click(.add);
    w.keys("\x1b:new\r");
    w.repeat(ks.enter, .enter);
    try testing.expect(w.app.over == .none);
    try w.expectText("");
    try w.expectTabs("notes.md untitled* >untitled");
}

test ":new NAME: its folders and ending are made, and nothing is ever replaced" {
    var w: World = undefined;
    try w.init(&two);
    defer w.deinit();
    try w.start(.{ .folder = "one" });
    try w.clickFile("notes.md");
    w.keys(":new journal/day\r");
    try w.expectTabs("notes.md >journal/day.md");
    try testing.expectEqual(core.Editor.Mode.insert, w.app.tab.ed.mode);
    try w.expectFile("one/journal/day.md", "");
    try testing.expect(w.app.tree.?.rowOf("journal/day.md") != null);
    // Enter was held a little long.
    w.repeat(ks.enter, .enter);
    try w.expectText("");
    w.keys("\x1b:new todo.txt\r");
    try w.expectSaid("There is a file of that name already");
    try w.expectFile("one/todo.txt", "plain\n");
    // Outside names, and ones that can't be.
    w.keys(":new notes.md/x\r");
    try w.expectSaid("A part of the path is a file, not a folder");
    w.keys(":new sub/\r");
    try w.expectSaid("That is a folder's name");
    w.keys(":new ~/two/other.txt\r");
    try w.expectTabs("notes.md journal/day.md >~/two/other.txt");
    try w.expectFile("two/other.txt", "");
}

test "closing the window keeps every unsaved text without a question, and all is as it was the next time" {
    var w: World = undefined;
    try w.init(&two);
    defer w.deinit();
    try w.start(.{ .folder = "one" });
    try w.clickFile("notes.md");
    w.keys("iA\x1b");
    try w.clickFile("todo.txt");
    w.alt('n');
    w.keys("first thought\x1b");
    w.alt('n');
    w.keys("second thought\x1b");
    // One with only blanks in it isn't worth keeping.
    w.alt('n');
    w.keys("  \r \x1b");
    try w.click(.{ .tab = w.app.tabs.items[2].id });
    w.app.closeAsked();
    try testing.expect(w.app.quit and w.app.over == .none);
    try w.expectFile("one/notes.md", two[0][1]);
    for (0..2) |_| {
        try w.start(.last);
        try testing.expect(w.app.over == .none);
        try w.expectTabs("notes.md* todo.txt untitled* >untitled*");
        try w.expectText("second thought");
        try w.click(.{ .tab = w.app.tabs.items[2].id });
        try w.expectText("first thought");
        try w.click(.{ .tab = w.app.tabs.items[0].id });
        try w.expectText("A# One\n\nfirst folder\n");
        // One in front that has a file is in front again.
        try w.click(.{ .tab = w.app.tabs.items[3].id });
        w.keys("a\x1b");
        w.app.closeAsked();
        try testing.expect(w.app.quit);
    }
    try w.start(.last);
    try w.click(.{ .tab = w.app.tabs.items[1].id });
    w.app.closeAsked();
    try w.start(.last);
    try w.expectTabs("notes.md* >todo.txt untitled* untitled*");
    // Thrown away is thrown away.
    try w.click(.{ .tab = w.app.tabs.items[2].id });
    w.keys(":q!\r");
    w.app.closeAsked();
    try w.start(.last);
    try testing.expectEqual(3, w.app.tabs.items.len);
}

test "closing the tab of a text without a name keeps it as a file, called after its first line" {
    var w: World = undefined;
    try w.init(&two);
    defer w.deinit();
    try w.start(.{ .folder = "one" });
    try w.clickFile("notes.md");
    const Case = struct { []const u8, []const u8 };
    for ([_]Case{
        .{ "# Shopping list\r\rmilk", "Shopping list.md" },
        .{ "Shopping list", "Shopping list 2.md" },
        .{ "\r\r- [ ] ../a/b:  c ", "-a-b: c.md" },
        .{ "###\r. .", "Note.md" },
        .{ "todo.txt", "todo.txt.md" },
        .{ "# Bread.MD", "Bread.md" },
        .{ "one two three four five six seven eight nine ten eleven twelve thirteen", "one two three four five six seven eight nine ten eleven twel.md" },
    }) |c| {
        w.alt('n');
        w.keys(c[0]);
        w.keys("\x1b");
        try w.click(.{ .tab_close = w.app.tab.id });
        try testing.expect(w.app.over == .none and !w.app.quit);
        try w.expectTabs(">notes.md");
        var buf: [200]u8 = undefined;
        try w.expectSaid(try std.fmt.bufPrint(&buf, "Kept as {s}", .{c[1]}));
        try testing.expect(w.app.tree.?.rowOf(c[1]) != null);
    }
    try w.expectFile("one/Shopping list.md", "# Shopping list\n\nmilk");
    try w.expectFile("one/Shopping list 2.md", "Shopping list");
    try w.expectFile("one/todo.txt", "plain\n");
    // One that isn't in front: the one in front stays there.
    w.alt('n');
    w.keys("behind\x1b");
    const id = w.app.tab.id;
    try w.click(.{ .tab = w.app.tabs.items[0].id });
    try w.click(.{ .tab_close = id });
    try w.expectTabs(">notes.md");
    try w.expectFile("one/behind.md", "behind");
    // Nothing in it: nothing is made.
    w.alt('n');
    w.keys("   \x1b");
    try w.click(.{ .tab_close = w.app.tab.id });
    try w.expectTabs(">notes.md");
    try w.expectFile("one/Note 2.md", null);
}

test "when the folder can't be written to, closing the tab of a text without a name asks" {
    if (std.os.linux.geteuid() == 0) return error.SkipZigTest;
    var w: World = undefined;
    try w.init(&two);
    defer w.deinit();
    try w.start(.{ .folder = "one" });
    try w.clickFile("notes.md");
    w.alt('n');
    w.keys("words\x1b");
    w.app.save_fn = Dying.before;
    try w.click(.{ .tab_close = w.app.tab.id });
    try w.expectAsked("Save changes to untitled?");
    w.keys("\x1b");
    try w.expectTabs("notes.md >untitled*");
    try w.expectText("words");
}

test "a text without a name: saving asks for one, never replaces a file with it, and closing goes on after it" {
    var w: World = undefined;
    try w.init(&two);
    defer w.deinit();
    try w.start(.{ .folder = "one" });
    w.alt('n');
    w.keys("hello\x1b");
    try w.expectTabs(">untitled*");
    w.keys(":w\r");
    w.keys("notes.md\r");
    try testing.expectEqualStrings("There is a file of that name already", w.app.over.ask.problem);
    try w.expectFile("one/notes.md", two[0][1]);
    w.keys("\x1b:w notes.md\r");
    try w.expectSaid("E13: File exists (add ! to override)");
    // Closing when no copy can be made: Save, a name, and it is closed. Giving no name closes nothing.
    withoutCopies(&w);
    w.app.closeAsked();
    w.keys("s");
    try testing.expect(w.app.over == .ask and w.app.closing != null);
    w.keys("\x1b");
    try testing.expect(!w.app.quit and w.app.closing == null);
    try w.expectTabs(">untitled*");
    w.app.closeAsked();
    w.keys("s");
    w.keys("fresh\r");
    try testing.expect(w.app.quit);
    try w.expectFile("one/fresh.md", "hello");
}

/// What the window that asks for a name says, and which ending has the line in front.
fn expectAsk(w: *World, chosen: usize, note: []const u8) !void {
    var buf: [4200]u8 = undefined;
    const x = &w.app.over.ask;
    try testing.expectEqual(chosen, @backingInt(x.ending()));
    try testing.expectEqualStrings(note, files_mod.savesAs(&w.app, x, &buf) orelse "");
}

test "saving a new note: its ending is chosen beside its name, and the next one ends like it" {
    var w: World = undefined;
    try w.init(&two);
    defer w.deinit();
    try w.start(.{ .folder = "one" });
    w.alt('n');
    w.keys("milk\x1b:w\r");
    try expectAsk(&w, 0, "");
    w.keys("hello");
    try expectAsk(&w, 0, "Saves as ~/one/hello.md");
    // By a click, by Tab, and by typing it. What is typed by accident is only a part of the name.
    try w.click(.{ .item = 1 });
    try expectAsk(&w, 1, "Saves as ~/one/hello.txt");
    w.down(ks.tab, .tab, .{});
    try expectAsk(&w, 0, "Saves as ~/one/hello.md");
    w.keys(".tx");
    try expectAsk(&w, 0, "Saves as ~/one/hello.tx.md");
    w.keys("t");
    try expectAsk(&w, 1, "Saves as ~/one/hello.txt");
    // Chosen after it was typed: the typed one goes, and the caret stays in the name.
    try w.click(.{ .item = 0 });
    try expectAsk(&w, 0, "Saves as ~/one/hello.md");
    try testing.expectEqualStrings("hello", w.app.over.ask.field.text.items);
    w.down(ks.tab, .tab, .{});
    w.keys("\r");
    try w.expectFile("one/hello.txt", "milk");
    try w.expectFile("one/hello.md", null);
    try w.expectTabs(">hello.txt");
    // The next one is a text from the start, and Enter alone saves it so; also in the next folio.
    w.alt('n');
    try testing.expect(w.app.tab.kind == .plain);
    w.keys("# sun\x1b:w\renvironment\r");
    try w.expectFile("one/environment.txt", "# sun");
    try w.start(.{ .folder = "one" });
    w.alt('n');
    try testing.expect(w.app.tab.kind == .plain);
    w.keys("rain\x1b:w\r");
    try expectAsk(&w, 1, "");
    w.keys("sub/day.markdown");
    try expectAsk(&w, 0, "Saves as ~/one/sub/day.markdown");
    w.keys("\r");
    try w.expectFile("one/sub/day.markdown", "rain");
    // Saved as Markdown last: so is the next, by whatever way it gets its name.
    w.keys(":new list\r");
    try w.expectFile("one/list.md", "");
    w.keys("\x1b:new other.txt\r\x1b");
    w.alt('n');
    w.keys("snow\x1b");
    try w.click(.{ .tab_close = w.app.tab.id });
    try w.expectFile("one/snow.txt", "snow");
}

test "new notes always as .md or .txt: a setting, and the other one can be chosen for a single note" {
    var w: World = undefined;
    try w.init(&two);
    defer w.deinit();
    try w.start(.{ .folder = "one" });
    w.alt('n');
    w.keys("a\x1b:w\ra.txt\r");
    w.alt('n');
    try testing.expect(w.app.tab.kind == .plain);
    // The menu's last line but one; its list has "Last used", ".md" and ".txt".
    try w.click(.menu);
    w.down(ks.up, .up, .{});
    w.down(ks.up, .up, .{});
    w.keys("\r");
    try testing.expectEqual(0, w.app.over.new_notes.initial);
    w.down(ks.down, .down, .{});
    // Escape changes nothing.
    w.keys("\x1b");
    try testing.expect(w.app.over == .none and w.app.state.settings.new_notes == .last);
    try w.click(.menu);
    try w.click(.{ .item = 10 });
    try w.click(.{ .item = 1 });
    try testing.expect(w.app.over == .none and w.app.state.settings.new_notes == .md);
    // The text without a name follows at once.
    try testing.expect(w.app.tab.kind == .markdown);
    w.keys("b\x1b:w\rhello");
    try expectAsk(&w, 0, "Saves as ~/one/hello.md");
    w.keys("\r");
    // One quick .txt: the one after it is .md again, now and in the next folio.
    w.alt('n');
    w.keys("c\x1b:w\rquick");
    w.down(ks.tab, .tab, .{});
    w.keys("\r");
    try w.expectFile("one/quick.txt", "c");
    try w.start(.{ .folder = "one" });
    w.alt('n');
    w.keys("d\x1b:w\r");
    try expectAsk(&w, 0, "");
    w.keys("\x1b");
    // Back to the last one used.
    try w.click(.menu);
    try w.click(.{ .item = 10 });
    w.down(ks.home, .home, .{});
    w.keys("\r:w\rlast");
    try expectAsk(&w, 1, "Saves as ~/one/last.txt");
}

/// Where the tests' Trash keeps `NAME`, seen from the home folder.
const in_trash = ".local/share/Trash/files/";

test "a note goes to the Trash only after a yes, with what wasn't saved yet, and its tab closes" {
    var w: World = undefined;
    try w.init(&two);
    defer w.deinit();
    try w.start(.{ .folder = "one" });
    try w.clickFile("todo.txt");
    try w.clickFile("notes.md");
    // Every no: Escape, its line, its letter. A click beside it is no answer.
    for ([_][]const u8{ "\x1b", "c" }) |no| {
        w.keys(":trash\r");
        try w.expectAsked("Move notes.md to the Trash?");
        w.keys(no);
        try testing.expect(w.app.over == .none);
    }
    w.keys(":trash\r");
    w.repeat(ks.enter, .enter);
    try w.click(.{ .item = 1 });
    try testing.expect(w.app.over == .none);
    w.keys(":trash\r");
    w.down(ks.down, .down, .{});
    try testing.expectEqual(App.Choice.cancel, w.app.asked().?);
    w.down(ks.down, .down, .{});
    try testing.expectEqual(App.Choice.yes, w.app.asked().?);
    w.keys("\x1b");
    try w.expectTabs("todo.txt >notes.md");
    try w.expectFile("one/notes.md", two[0][1]);
    // It can't be done, for there is a file where the Trash should be: all stays.
    try w.write(".local", "in the way");
    w.keys(":trash\r\r");
    try w.expectSaid("Couldn't move notes.md to the Trash: its folder can't be used");
    try w.expectTabs("todo.txt >notes.md");
    try w.expectFile("one/notes.md", two[0][1]);
    try testing.expect(w.app.gone == null);
    try w.tmp.dir.deleteFile(testing.io, "home/.local");
    // By the menu and a click, with something typed that isn't saved.
    w.keys("iX\x1b");
    try w.click(.menu);
    try w.click(.{ .item = 4 });
    try w.expectAsked("Move notes.md to the Trash? Your unsaved changes are saved in it first.");
    try w.click(.{ .item = 0 });
    try testing.expect(w.shows("notes.md is in the Trash"));
    try w.expectTabs(">todo.txt");
    try w.expectFile("one/notes.md", null);
    try w.expectFile(in_trash ++ "notes.md", "X" ++ two[0][1]);
    try testing.expect(w.app.tree.?.rowOf("notes.md") == null);
    // The last one leaves an empty text, and that is nothing to throw away.
    w.keys(":trash\r\r");
    try w.expectTabs(">untitled");
    w.keys(":trash\r");
    try w.expectSaid("This note is empty");
    try testing.expect(w.app.over == .none);
}

test "undoing brings a file back from the Trash into its tab, by a click or Ctrl Z, for six seconds" {
    var w: World = undefined;
    try w.init(&two);
    defer w.deinit();
    try w.start(.{ .folder = "one" });
    try w.clickFile("todo.txt");
    try w.clickFile("notes.md");
    w.keys("iX\x1b:trash\r\r");
    try w.click(.undo);
    try w.expectSaid("notes.md is back");
    try w.expectTabs("todo.txt >notes.md");
    try w.expectText("X" ++ two[0][1]);
    try w.expectFile("one/notes.md", "X" ++ two[0][1]);
    try w.expectFile(in_trash ++ "notes.md", null);
    try testing.expect(w.app.tree.?.rowOf("notes.md") != null);
    try testing.expect(w.app.shell.rectOf(.undo) == null);
    // One that wasn't in front, and Ctrl Z. What is in front stays there.
    try menuOf(&w, "todo.txt");
    try w.click(.{ .item = 1 });
    try w.expectAsked("Move todo.txt to the Trash?");
    w.keys("\r");
    try w.expectTabs(">notes.md");
    w.ctrl('z');
    try w.expectTabs(">notes.md todo.txt");
    try w.expectText("X" ++ two[0][1]);
    // Its name was taken meanwhile: it comes back beside the other.
    w.keys(":trash\r\r");
    try w.write("one/notes.md", "another");
    try w.click(.undo);
    try w.expectFile("one/notes.md", "another");
    try w.expectSaid("notes (2).md is back");
    try w.expectFile("one/notes (2).md", "X" ++ two[0][1]);
    // Once something is written Ctrl Z is for that; the click still works.
    w.keys(":trash\r\r");
    try w.expectTabs(">todo.txt");
    w.keys("iab");
    w.ctrl('z');
    try w.expectFile("one/notes (2).md", null);
    w.keys("\x1b");
    try w.frame();
    // Time passes, but not while the pointer is on it.
    const r = w.app.shell.rectOf(.undo).?;
    w.app.pointTo(r.x + r.w / 2, r.y + r.h / 2);
    w.wait();
    try testing.expect(w.app.gone != null);
    w.app.pointAway();
    w.wait();
    try w.frame();
    try testing.expect(w.app.gone == null and w.app.shell.rectOf(.undo) == null);
    try w.expectFile(in_trash ++ "notes (2).md", "X" ++ two[0][1]);
}

test "a note that was never saved becomes a file by its first line, and goes to the Trash as that" {
    var w: World = undefined;
    try w.init(&two);
    defer w.deinit();
    try w.start(.{ .folder = "one" });
    try w.clickFile("todo.txt");
    w.alt('n');
    w.keys("# A thought\rand more\x1b:trash\r");
    try w.expectAsked("Move A thought.md to the Trash?");
    w.keys("\r");
    try w.expectTabs(">todo.txt");
    try w.expectFile("one/A thought.md", null);
    try w.expectFile(in_trash ++ "A thought.md", "# A thought\nand more");
    try w.click(.undo);
    try w.expectTabs("todo.txt >A thought.md");
    try w.expectText("# A thought\nand more");
}

/// A right click on file `sub` in the list.
fn menuOf(w: *World, sub: []const u8) !void {
    try w.frame();
    const tree = &w.app.tree.?;
    const row = tree.rowOf(sub) orelse return error.NoRow;
    const r = w.app.shell.rectOf(.{ .row = .{ .version = tree.version, .index = @intCast(row) } }) orelse return error.NotOnScreen;
    w.app.pressRight(r.x + r.w / 2, r.y + r.h / 2);
    try w.frame();
}

test "a right click on a file in the list renames it or moves it to the Trash, open or not" {
    var w: World = undefined;
    try w.init(&two);
    defer w.deinit();
    try w.start(.{ .folder = "one" });
    try w.clickFile("notes.md");
    // On a folder, and on the text: nothing.
    try menuOf(&w, "sub");
    try testing.expect(w.app.over == .none);
    w.app.pressRight(900, 400);
    try testing.expect(w.app.over == .none);
    // Escape, a click beside it, and another right click close it.
    for (0..3) |way| {
        try menuOf(&w, "todo.txt");
        try testing.expect(w.app.over == .row and w.shows("Rename\u{2026}"));
        switch (way) {
            0 => w.keys("\x1b"),
            1 => _ = w.app.press(900, 400, .{}),
            else => w.app.pressRight(900, 400),
        }
        try testing.expect(w.app.over == .none);
        try w.frame();
    }
    // One that isn't open, by keys.
    try menuOf(&w, "todo.txt");
    w.down(ks.down, .down, .{});
    w.keys("\r");
    try testing.expect(w.app.over == .ask);
    w.keys("ay\r");
    try w.expectFile("one/todo.txt", null);
    try w.expectFile("one/todoay.txt", "plain\n");
    try w.expectSaid("Renamed to todoay.txt");
    try w.expectTabs(">notes.md");
    // A name that is taken: it says so, and the dialog stays.
    try menuOf(&w, "todoay.txt");
    try w.click(.{ .item = 0 });
    for (0..20) |_| w.down(ks.backspace, .backspace, .{});
    for (0..20) |_| w.down(ks.delete, .delete, .{});
    w.keys("notes.md\r");
    try testing.expect(w.app.over == .ask);
    try w.expectFile("one/notes.md", two[0][1]);
    w.keys("\x1b");
    // The open one: its tab goes along.
    try menuOf(&w, "notes.md");
    try w.click(.{ .item = 0 });
    w.keys("2\r");
    try w.expectTabs(">notes2.md");
    try w.expectFile("one/notes2.md", two[0][1]);
    // Away, without a tab.
    try menuOf(&w, "todoay.txt");
    try w.click(.{ .item = 1 });
    w.keys("m");
    try w.expectFile(in_trash ++ "todoay.txt", "plain\n");
    try w.expectTabs(">notes2.md");
    w.ctrl('z');
    try w.expectFile("one/todoay.txt", "plain\n");
    try w.expectTabs(">notes2.md");
}

test ":w NAME makes a copy, :rename moves the file with its unsaved text, its font and its copy" {
    var w: World = undefined;
    try w.init(&two);
    defer w.deinit();
    try w.start(.{ .folder = "one" });
    try w.clickFile("notes.md");
    w.keys(":font geist\riX\x1b:w copy.md\r");
    try w.expectFile("one/copy.md", "X# One\n\nfirst folder\n");
    try w.expectFile("one/notes.md", two[0][1]);
    try w.expectTabs(">notes.md*");
    w.keys(":w copy.md\r");
    try w.expectSaid("E13: File exists (add ! to override)");
    w.keys(":rename todo.txt\r");
    try w.expectSaid("There is a file of that name already");
    try w.expectFile("one/todo.txt", "plain\n");
    w.wait();
    w.keys(":rename sub/moved\r");
    try w.expectSaid("Renamed to sub/moved.md");
    try w.expectTabs(">sub/moved.md*");
    try w.expectFile("one/notes.md", null);
    try w.expectFile("one/sub/moved.md", two[0][1]);
    w.wait();
    // It dies: the unsaved text comes back under the new name, in its font.
    try w.start(.{ .folder = "one" });
    try w.expectTabs(">sub/moved.md*");
    try w.expectText("X# One\n\nfirst folder\n");
    try testing.expectEqual(Family.geist, w.app.tab.family);
    w.keys(":w\r");
    try w.expectFile("one/sub/moved.md", "X# One\n\nfirst folder\n");
}

test "a file another program changed: loaded when nobody changed it here, asked about when saving otherwise" {
    var w: World = undefined;
    try w.init(&two);
    defer w.deinit();
    try w.start(.{ .files = &.{ "one/notes.md", "one/todo.txt" } });
    w.wait();
    try w.write("one/todo.txt", "plain and more\n");
    try w.write("one/notes.md", "theirs\n");
    w.wait();
    try w.expectText("theirs\n");
    try w.expectSaid("notes.md was changed by another program and is loaded again");
    try testing.expect(!w.app.tab.doc.dirty());
    w.keys("u");
    try w.expectText(two[0][1]);
    try testing.expect(w.app.tab.doc.dirty());
    w.keys(":bn\r");
    try w.expectText("plain and more\n");
    // With changes here nothing moves; it is said once.
    w.keys("iX\x1b");
    try w.write("one/todo.txt", "theirs again\n");
    w.wait();
    try w.expectText("Xplain and more\n");
    try w.expectSaid("todo.txt was changed by another program. Your changes are still here: saving asks which to keep");
    w.keys("l");
    w.app.lookAround();
    try w.expectSaid("");
    w.keys(":w\r");
    try w.expectAsked("todo.txt was changed by another program.");
    // Enter alone changes nothing.
    w.keys("\r");
    try w.expectFile("one/todo.txt", "theirs again\n");
    try w.expectText("Xplain and more\n");
    w.keys(":w\rl");
    try w.expectText("theirs again\n");
    try testing.expect(!w.app.tab.doc.dirty());
    w.keys("u");
    try w.expectText("Xplain and more\n");
    try w.write("one/todo.txt", "and once more\n");
    w.keys(":wq\rs");
    try w.expectFile("one/todo.txt", "Xplain and more\n");
    try w.expectTabs(">notes.md*");
}

test "a file that is gone: its text stays, counts as unsaved, and a save writes it again" {
    var w: World = undefined;
    try w.init(&two);
    defer w.deinit();
    try w.start(.{ .files = &.{"one/notes.md"} });
    w.wait();
    try w.tmp.dir.deleteFile(testing.io, "home/one/notes.md");
    w.wait();
    try w.expectSaid("notes.md is gone from the disk. Its text is still here: save to write it again");
    try w.expectTabs(">notes.md*");
    // It dies: the text is in the copy.
    try w.start(.{ .files = &.{"one/notes.md"} });
    try testing.expect(w.app.over == .none);
    try w.expectText(two[0][1]);
    try w.expectTabs(">notes.md*");
    w.keys(":w\r");
    try w.expectFile("one/notes.md", two[0][1]);
    try w.expectTabs(">notes.md");
    // Gone, and back before anyone wrote here: it is just loaded.
    w.wait();
    try w.tmp.dir.deleteFile(testing.io, "home/one/notes.md");
    w.app.lookAround();
    try w.write("one/notes.md", "back\n");
    w.app.lookAround();
    try w.expectText("back\n");
    try w.expectTabs(">notes.md");
    // Gone just before a save nobody warned about: it is written.
    w.keys("gg0iX\x1b");
    try w.tmp.dir.deleteFile(testing.io, "home/one/notes.md");
    w.keys(":w\r");
    try testing.expect(w.app.over == .none);
    try w.expectFile("one/notes.md", "Xback\n");
}

test "a new file someone else makes meanwhile is never written over without a question" {
    var w: World = undefined;
    try w.init(&two);
    defer w.deinit();
    try w.start(.{ .files = &.{"one/later.md"} });
    w.keys("imine\x1b");
    try w.write("one/later.md", "theirs\n");
    w.keys(":w\r");
    try w.expectAsked("later.md was changed by another program.");
    w.keys("c");
    try w.expectFile("one/later.md", "theirs\n");
    try w.expectText("mine");
}

test "after a crash every unsaved text is back in its tab, also ones without a name" {
    var w: World = undefined;
    try w.init(&two);
    defer w.deinit();
    try w.start(.{ .folder = "one" });
    try w.clickFile("notes.md");
    w.keys("iA\x1b");
    try w.clickFile("todo.txt");
    w.keys("iB\x1b");
    w.alt('n');
    w.keys("no name\x1b");
    try w.expectTabs("notes.md* todo.txt* >untitled*");
    w.wait();
    try w.start(.{ .folder = "one" });
    try testing.expect(w.app.over == .none);
    try w.expectTabs("notes.md* todo.txt* >untitled*");
    try testing.expectEqual(3, w.app.tabs.items.len);
    var found: usize = 0;
    for (w.app.tabs.items) |t| {
        const d = &t.doc;
        const text = d.slice(.{ .start = 0, .end = d.len() });
        for ([_][]const u8{ "A# One\n\nfirst folder\n", "Bplain\n", "no name" }) |want| found += @intFromBool(std.mem.eql(u8, text, want));
        try testing.expect(d.dirty());
    }
    try testing.expectEqual(3, found);
    // Dying again before any of it is saved or typed in loses nothing.
    for (0..2) |_| {
        try w.start(.{ .folder = "one" });
        try w.expectTabs("notes.md* todo.txt* >untitled*");
        try w.expectText("no name");
    }
}

test "a file another program ruined: its text counts as unsaved until the file is whole again" {
    var w: World = undefined;
    try w.init(&two);
    defer w.deinit();
    try w.start(.{ .folder = "one" });
    try w.clickFile("notes.md");
    try testing.expect(!w.app.tab.doc.dirty());
    try w.write("one/notes.md", "\x00\x01");
    w.app.lookAround();
    try testing.expect(w.app.tab.doc.dirty());
    try w.expectSaid("notes.md was changed by another program into something that isn't text. Your text is still here");
    try w.expectText("# One\n\nfirst folder\n");
    try w.write("one/notes.md", "# One\n\nfirst folder\n");
    w.app.lookAround();
    try testing.expect(!w.app.tab.doc.dirty());
    // Closing asks about what somebody else changed, and a crash brings it back, in a tab of its own: its file
    // can't be opened.
    try w.write("one/notes.md", "\x00\x01");
    w.app.lookAround();
    w.app.closeAsked();
    try testing.expect(w.app.asked() != null);
    w.keys("\x1b");
    w.wait();
    try w.start(.last);
    if (w.app.asked() != null) w.keys("r");
    try w.expectText("# One\n\nfirst folder\n");
    try testing.expect(w.app.tab.doc.dirty() and w.app.tab.path.len == 0);
}

test "switching tabs in Insert keeps the copy of what that changed" {
    var w: World = undefined;
    try w.init(&two);
    defer w.deinit();
    try w.start(.{ .folder = "one" });
    try w.clickFile("todo.txt");
    try w.clickFile("notes.md");
    // The count's other two come when Insert ends.
    w.keys("3ix");
    w.wait();
    const t = w.app.tab;
    const before = t.doc.version;
    try w.clickFile("todo.txt");
    if (t.doc.version == before) return error.NothingChanged;
    w.wait();
    try testing.expectEqual(t.doc.version, t.copy.version.?);
}

test "what is typed after :q while a paste is on its way is never carried out" {
    var w: World = undefined;
    try w.init(&two);
    defer w.deinit();
    try w.start(.{ .folder = "one" });
    try w.clickFile("todo.txt");
    var nothing: u8 = 0;
    w.app.clip = .{ .ctx = &nothing, .copy = undefined, .paste = Later.paste, .drop = Later.drop };
    w.keys("\"+p:q!\r:e notes.md\rdd:w\r");
    try testing.expect(!w.app.quit);
    w.app.pasteFailed(error.TimedOut);
    try testing.expect(w.app.quit);
    w.keys(":e notes.md\rdd:w\r");
    const got = try w.tmp.dir.readFileAlloc(testing.io, "home/one/notes.md", gpa, .unlimited);
    defer gpa.free(got);
    try testing.expectEqualStrings("# One\n\nfirst folder\n", got);
}

test "another folder, asked for while keys that close the window wait for a paste, leaves nothing behind" {
    var w: World = undefined;
    try w.init(&two);
    defer w.deinit();
    try w.start(.{ .folder = "one" });
    try w.clickFile("todo.txt");
    var nothing: u8 = 0;
    w.app.clip = .{ .ctx = &nothing, .copy = undefined, .paste = Later.paste, .drop = Later.drop };
    w.keys("\"+p:q!\r");
    // The path is the app's own copy: the test's memory would tell if it stayed.
    @import("files.zig").changeFolder(&w.app, "/somewhere/else");
    try testing.expect(w.app.quit);
}

const Later = struct {
    fn paste(_: *anyopaque) anyerror!App.Clip.Pasted {
        return .later;
    }
    fn drop(_: *anyopaque) void {}
};

test "unsaved text is back before a folder is asked for, and the folder isn't asked for over it" {
    var w: World = undefined;
    try w.init(&two);
    defer w.deinit();
    try w.start(.{ .folder = "one" });
    try w.clickFile("notes.md");
    w.keys("iA\x1b");
    w.wait();
    // The folder of the last time is gone.
    w.stop();
    try w.tmp.dir.rename("home/one", w.tmp.dir, "home/moved", testing.io);
    try w.start(.last);
    try w.expectText("A# One\n\nfirst folder\n");
    try testing.expect(w.app.over == .none and w.app.tab.doc.dirty());
    // Without any, it is.
    w.keys(":q!\r");
    try w.start(.last);
    try testing.expect(w.app.over == .browse);
}

test "tabs of the last time: a file that is gone is left out and named, one that can't be read goes when it is looked at" {
    var w: World = undefined;
    try w.init(&two);
    defer w.deinit();
    try w.start(.{ .folder = "one" });
    try w.clickFile("notes.md");
    try w.clickFile("todo.txt");
    w.keys(":e sub/deep.md\r");
    w.wait();
    try w.tmp.dir.deleteFile(testing.io, "home/one/sub/deep.md");
    try w.write("one/notes.md", "\x00\x01");
    try w.start(.{ .folder = "one" });
    try w.expectTabs(">todo.txt");
    try w.expectText("plain\n");
    try w.expectSaid("deep.md isn't there any more");
}

test "folio FILE leaves the tabs its folder had alone" {
    var w: World = undefined;
    try w.init(&two);
    defer w.deinit();
    try w.start(.{ .folder = "one" });
    try w.clickFile("notes.md");
    try w.clickFile("todo.txt");
    w.wait();
    try w.start(.{ .files = &.{"one/sub/deep.md"} });
    try w.expectTabs(">deep.md");
    try testing.expect(w.app.sideShown());
    w.keys(":font inter\r:q\r");
    try testing.expect(w.app.quit);
    try w.start(.{ .files = &.{"one/todo.txt"} });
    w.keys(":q\r");
    try w.start(.{ .folder = "one" });
    try w.expectTabs("notes.md >todo.txt");
}

test "a text without a name comes along to another folder" {
    var w: World = undefined;
    try w.init(&two);
    defer w.deinit();
    try w.start(.{ .folder = "one" });
    try w.clickFile("notes.md");
    w.alt('n');
    w.keys("mine\x1b");
    try w.click(.home);
    w.keys("../two/\r");
    try testing.expect(w.app.over == .none and std.mem.endsWith(u8, w.app.tree.?.root, "/home/two"));
    try w.expectTabs(">untitled*");
    try w.expectText("mine");
}

test "opening another folder asks about unsaved texts first" {
    var w: World = undefined;
    try w.init(&two);
    defer w.deinit();
    try w.start(.{ .folder = "one" });
    try w.clickFile("notes.md");
    w.keys("iX\x1b");
    try w.click(.home);
    try testing.expect(w.app.over == .browse);
    // Up into the home folder, into "two", and open it.
    w.keys("../two/\r");
    try w.expectAsked("Save changes to notes.md?");
    w.keys("c");
    try w.expectTabs(">notes.md*");
    try w.click(.home);
    w.keys("../two/\r");
    w.keys("s");
    try testing.expect(std.mem.endsWith(u8, w.app.tree.?.root, "/home/two"));
    try w.expectTabs(">untitled");
    try w.expectFile("one/notes.md", "X# One\n\nfirst folder\n");
}

test "opening a file by its path with the keyboard alone" {
    var w: World = undefined;
    try w.init(&two);
    defer w.deinit();
    try w.start(.{ .folder = "one" });
    w.ctrl('o');
    w.keys("no\r");
    try w.expectTabs(">notes.md");
    try w.expectText(two[0][1]);
    // Down to the folder, in, and the file in it.
    w.ctrl('o');
    w.keys("su\r\r");
    try w.expectTabs("notes.md >sub/deep.md");
    // The same key puts it away again.
    w.ctrl('o');
    w.ctrl('o');
    try testing.expect(w.app.over == .none);
}

test "a click beside a question is no answer" {
    var w: World = undefined;
    try w.init(&two);
    defer w.deinit();
    try w.start(.{ .folder = "one" });
    try w.clickFile("notes.md");
    w.keys("iA\x1b");
    withoutCopies(&w);
    w.app.closeAsked();
    try w.frame();
    _ = w.app.press(4, 600, .{});
    try w.frame();
    try testing.expect(w.app.asked() != null and w.app.closing != null);
    w.keys("\x1b");
    try testing.expect(w.app.asked() == null and w.app.closing == null and !w.app.quit);
}

test "a menu has the keyboard while it is up: nothing reaches the text, and a click beside it only closes it" {
    var w: World = undefined;
    try w.init(&two);
    defer w.deinit();
    try w.start(.{ .files = &.{"one/notes.md"} });
    w.keys("i");
    try w.click(.menu);
    w.keys("abc");
    w.ctrl('v');
    w.down(ks.backspace, .backspace, .{});
    try w.expectText(two[0][1]);
    const cursor = w.app.tab.ed.cursor;
    _ = w.app.press(700, 300, .{});
    try testing.expect(w.app.over == .none);
    try testing.expectEqual(cursor, w.app.tab.ed.cursor);
    // Down to "Hide numbers" by keys.
    try w.click(.menu);
    for (0..9) |_| w.down(ks.down, .down, .{});
    w.keys("\r");
    try testing.expect(!w.app.state.settings.numbers);
    try testing.expectEqual(w.app.view.m.pad_left, w.app.view.gutter.width);
    // The Enter that chose it, held, types nothing.
    w.repeat(ks.enter, .enter);
    try w.expectText(two[0][1]);
    // Escape put away the menu, not Insert mode.
    try w.click(.menu);
    w.keys("\x1b");
    try testing.expectEqual(core.Editor.Mode.insert, w.app.tab.ed.mode);
}

test "themes: the picker shows each at once, Escape takes it back, Enter keeps it, also for the next time" {
    var w: World = undefined;
    try w.init(&two);
    defer w.deinit();
    try w.start(.{ .files = &.{"one/notes.md"} });
    w.keys(":colo\r");
    w.down(ks.down, .down, .{});
    w.down(ks.down, .down, .{});
    try testing.expectEqual(themes.all[1], w.app.view.theme);
    w.keys("\x1b");
    try testing.expectEqual(&w.app.glow, w.app.view.theme);
    w.keys(":colo\r");
    w.down(ks.up, .up, .{});
    try testing.expectEqual(themes.glow_light, w.app.view.theme);
    w.keys("\r");
    try testing.expectEqual(themes.glow_light, w.app.view.theme);
    w.alt('t');
    try testing.expectEqual(&w.app.glow, w.app.view.theme);
    w.down('t', .t, .{ .alt = true, .shift = true });
    try testing.expectEqual(themes.glow_light, w.app.view.theme);
    w.keys(":colo nope\r");
    try w.expectSaid("E185: Cannot find color scheme 'nope'");
    try w.start(.{ .files = &.{"two/notes.md"} });
    try testing.expectEqual(themes.glow_light, w.app.view.theme);
    w.keys(":colo nord\r");
    try testing.expectEqualStrings("nord", w.app.view.theme.id);
}

test "until somebody chooses a theme it is Glow and looks like the desktop; a chosen one stays" {
    var w: World = undefined;
    try w.init(&two);
    defer w.deinit();
    try w.start(.{ .files = &.{"one/notes.md"} });
    try testing.expectEqual(null, w.app.state.settings.theme);
    const day = zui.dbus.look.sample(false);
    w.app.changed = false;
    w.app.follow(day);
    try testing.expect(w.app.changed and w.app.view.theme.light);
    try testing.expectEqualStrings("Glow Light", w.app.view.theme.name);
    try testing.expectEqual(zui.draw.Color.hex(day.colors.?.hot), w.app.view.theme.accent);
    w.app.follow(zui.dbus.look.sample(true));
    try testing.expectEqualStrings("Glow", w.app.view.theme.name);
    // Chosen, it is itself, whatever the desktop does, and the next time too.
    w.keys(":colo glow light\r");
    try testing.expectEqual(themes.glow_light, w.app.view.theme);
    w.app.follow(zui.dbus.look.sample(true));
    try testing.expectEqual(themes.glow_light, w.app.view.theme);
    try w.start(.{ .files = &.{"one/notes.md"} });
    try testing.expectEqual(themes.glow_light, w.app.view.theme);
    // The first line of the list goes back.
    w.keys(":colo system\r");
    try testing.expectEqual(&w.app.glow, w.app.view.theme);
    try w.start(.{ .files = &.{"one/notes.md"} });
    try testing.expectEqual(&w.app.glow, w.app.view.theme);
}

test "the font's name at the bottom is written in that font, the bar's other words are not" {
    var w: World = undefined;
    try w.init(&two);
    defer w.deinit();
    try w.start(.{ .files = &.{"one/notes.md"} });
    for ([_][:0]const u8{ ":font ubuntu\r", ":font jb\r" }, [_]Family{ .ubuntu, .jb }) |keys, family| {
        w.keys(keys);
        try w.frame();
        var names: usize = 0;
        for (w.list.commands.items) |*c| if (c.* == .text) {
            const words = w.list.textOf(&c.text);
            if (std.mem.eql(u8, words, family.name())) {
                names += 1;
                try testing.expectEqual(family.face(.regular), c.text.face);
            }
            // The mode is about the text.
            if (std.mem.eql(u8, words, "NORMAL")) try testing.expectEqual(Family.jb.face(.bold), c.text.face);
            if (std.mem.eql(u8, words, "markdown")) try testing.expectEqual(@import("view/fonts.zig").controls, c.text.face);
        };
        try testing.expectEqual(1, names);
    }
}

test "fonts: another one keeps the selected character, and where the text is on screen" {
    var w: World = undefined;
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(gpa);
    for (0..80) |i| try text.print(gpa, "Paragraph {d}: just past the stone wall a narrow path cuts west through the oaks, then climbs past the forest rest house and the old water tank until the pines close in overhead and the ridge opens out.\n\n", .{i});
    try w.init(&.{.{ "n/long.md", text.items }});
    defer w.deinit();
    try w.start(.{ .files = &.{"n/long.md"} });
    const v = &w.app.view;
    const d = &w.app.tab.doc;
    w.keys("81G60lviw");
    const at = w.app.tab.ed.selection().?;
    const y = v.rowTop(d, w.app.tab.ed.cursor).?;
    w.alt('j');
    for (0..3) |_| {
        w.down(ks.down, .down, .{});
        try testing.expectEqual(at, w.app.tab.ed.selection().?);
        try testing.expectApproxEqAbs(y, v.rowTop(d, w.app.tab.ed.cursor).?, 0.01);
    }
    try testing.expectEqual(Family.ubuntu, v.family);
    // Escape: as before. Enter: kept, by this file alone.
    w.keys("\x1b");
    try testing.expectEqual(Family.jb, v.family);
    try testing.expectApproxEqAbs(y, v.rowTop(d, w.app.tab.ed.cursor).?, 0.01);
    try testing.expectEqual(at, w.app.tab.ed.selection().?);
    w.alt('j');
    w.down(ks.end, .end, .{});
    w.keys("\r");
    try testing.expectEqual(Family.ubuntu, w.app.tab.family);
    try testing.expect(!d.dirty());
    w.keys("\x1b:font nope\r");
    try w.expectSaid("There is no font nope: jb, inter, geist or ubuntu");
    // The files beside it, focus mode and another width leave the row where it is too.
    w.ctrl('b');
    try testing.expectApproxEqAbs(y, v.rowTop(d, w.app.tab.ed.cursor).?, 0.01);
    w.app.resize(1000, 800);
    try testing.expectApproxEqAbs(y, v.rowTop(d, w.app.tab.ed.cursor).?, 0.01);
}

test "Escape does one thing a press: the picker, then Visual, then focus mode" {
    var w: World = undefined;
    try w.init(&two);
    defer w.deinit();
    try w.start(.{ .files = &.{"one/notes.md"} });
    w.alt('z');
    try testing.expect(w.app.focus and !w.app.sideShown());
    w.keys("v");
    w.alt('j');
    w.keys("\x1b");
    try testing.expectEqual(core.Editor.Mode.visual, w.app.tab.ed.mode);
    w.keys("\x1b");
    try testing.expectEqual(core.Editor.Mode.normal, w.app.tab.ed.mode);
    try testing.expect(w.app.focus);
    w.keys("\x1b");
    try testing.expect(!w.app.focus and w.app.sideShown());
    // Asking for the files leaves focus mode.
    w.keys(":Zen\r");
    w.ctrl('b');
    try testing.expect(!w.app.focus and w.app.sideShown());
    w.keys(":Ex\r");
    try testing.expect(!w.app.sideShown());
    // And that is remembered.
    try w.start(.{ .files = &.{"one/notes.md"} });
    try testing.expect(!w.app.sideShown());
}

test "Alt and a number go to that tab, 9 to the last, and nowhere where there is none" {
    var w: World = undefined;
    try w.init(&.{ .{ "n/a.md", "" }, .{ "n/b.md", "" }, .{ "n/c.md", "" } });
    defer w.deinit();
    try w.start(.{ .folder = "n" });
    for ([_][]const u8{ "a.md", "b.md", "c.md" }) |f| try w.clickFile(f);
    try w.expectTabs("a.md b.md >c.md");
    w.down('1', .digit_1, .{ .alt = true });
    try w.expectTabs(">a.md b.md c.md");
    w.down('2', .digit_2, .{ .alt = true });
    try w.expectTabs("a.md >b.md c.md");
    w.down('7', .digit_7, .{ .alt = true });
    try w.expectTabs("a.md >b.md c.md");
    w.down('9', .digit_9, .{ .alt = true });
    try w.expectTabs("a.md b.md >c.md");
    // On a French keyboard the key with the 1 types an ampersand.
    w.down('&', .digit_1, .{ .alt = true });
    try w.expectTabs(">a.md b.md c.md");
    // With Ctrl it is another key.
    w.down('2', .digit_2, .{ .alt = true, .ctrl = true });
    try w.expectTabs(">a.md b.md c.md");
}

test "a double click on the empty part of the files makes a new note, one click nothing" {
    var w: World = undefined;
    try w.init(&two);
    defer w.deinit();
    try w.start(.{ .folder = "one" });
    try w.clickFile("notes.md");
    for ([_][2]f32{ .{ 1280, 800 }, .{ 500, 700 } }) |size| {
        w.app.resize(size[0], size[1]);
        if (!w.app.sideShown()) w.ctrl('b');
        try w.frame();
        const many = w.app.tabs.items.len;
        const at: [2]f32 = .{ 60, 500 };
        try testing.expectEqual(Shell.Target.files, w.app.shell.at(at[0], at[1]));
        _ = w.app.press(at[0], at[1], .{});
        try testing.expectEqual(many, w.app.tabs.items.len);
        _ = w.app.press(at[0], at[1], .{ .count = 2 });
        try testing.expectEqual(many + 1, w.app.tabs.items.len);
        try testing.expectEqual(0, w.app.tab.path.len);
        // In a narrow window the files lay over the text that is written now.
        try testing.expectEqual(size[0] > 600, w.app.sideShown());
        // Another one is not made while this one is empty.
        w.keys("x");
        try w.frame();
    }
}

test "a narrow window: the files lie over the text, and go when a file is picked, with Escape, or a click beside them" {
    var w: World = undefined;
    try w.init(&two);
    defer w.deinit();
    try w.start(.{ .folder = "one" });
    w.app.resize(500, 700);
    try testing.expect(!w.app.sideShown());
    const text_w = w.app.view.m.main_w;
    w.ctrl('b');
    try testing.expect(w.app.sideShown());
    try testing.expectEqual(text_w, w.app.view.m.main_w);
    try w.clickFile("notes.md");
    try w.expectTabs(">notes.md");
    try testing.expect(!w.app.sideShown());
    try w.click(.panel);
    try testing.expect(w.app.sideShown());
    w.keys("\x1b");
    try testing.expect(!w.app.sideShown());
    try w.click(.panel);
    const cursor = w.app.tab.ed.cursor;
    _ = w.app.press(400, 300, .{});
    try testing.expect(!w.app.sideShown());
    try testing.expectEqual(cursor, w.app.tab.ed.cursor);
    // The wide window's setting is its own.
    w.app.resize(1280, 800);
    try testing.expect(w.app.sideShown());
}

test "made narrow by its edge, the files beside the text close over several pictures, and open again" {
    var w: World = undefined;
    try w.init(&two);
    defer w.deinit();
    try w.start(.{ .folder = "one" });
    const a = &w.app;
    a.resize(700, 700);
    a.shown = true;
    const ms = std.time.ns_per_ms;
    try testing.expectEqual(240, a.view.m.main_x);
    for ([_]struct { f32, f32 }{ .{ 600, 0 }, .{ 700, 240 } }) |c| {
        const from = a.view.m.main_x;
        a.resize(c[0], 700);
        // The window goes past the width: nothing in it has moved yet.
        try testing.expectEqual(from, a.view.m.main_x);
        var last = from;
        var steps: usize = 0;
        for (0..40) |i| {
            a.changed = false;
            const again = a.tick(5000 * ms + i * 8 * ms);
            const x = a.view.m.main_x;
            try testing.expect(@abs(x - c[1]) <= @abs(last - c[1]));
            try testing.expect(@abs(x - last) <= 40);
            try testing.expectEqual(c[0], x + a.view.m.main_w);
            if (x != last) steps += 1;
            last = x;
            if (a.folding == null) break;
            try testing.expect(again != null);
            try w.frame();
        }
        try testing.expectEqual(null, a.folding);
        try testing.expectEqual(c[1], last);
        try testing.expect(steps >= 8);
    }
    // Who wants nothing to move has it at once.
    a.desk.still = true;
    a.resize(600, 700);
    try testing.expectEqual(0, a.view.m.main_x);
}

test "the files and tabs scroll, and a click on a row that has moved since does nothing" {
    var w: World = undefined;
    try w.init(&.{.{ "n/a.md", "" }});
    defer w.deinit();
    var buf: [40]u8 = undefined;
    for (0..60) |i| try w.write(try std.fmt.bufPrint(&buf, "n/note {d}.md", .{i}), "");
    try w.start(.{ .folder = "n" });
    try testing.expectEqual(0, w.app.shell.files_y);
    w.app.wheel(100, 400, 120, 0);
    try testing.expect(w.app.shell.files_y > 0);
    // Seen before the scroll: the row that was there then.
    const row: Shell.Target = .{ .row = .{ .version = w.app.tree.?.version, .index = 3 } };
    const r = w.app.shell.rectOf(row).?;
    _ = w.app.press(r.x + 5, r.y + 5, .{});
    try w.expectTabs(">note 2.md");
    // The rows are others now, and no frame has shown them.
    try w.write("n/A first.md", "");
    _ = try w.app.tree.?.refresh("");
    _ = w.app.press(r.x + 5, r.y + r.h + 5, .{});
    try w.expectTabs(">note 2.md");
    for (0..12) |i| {
        const p = try std.fmt.bufPrint(&buf, ":e note {d}.md\r", .{i + 20});
        w.keys(p);
    }
    try w.frame();
    try testing.expect(w.app.shell.tabs_x > 0);
    const most = w.app.shell.tabs_x;
    const t = w.app.shell.rectOf(.{ .tab = w.app.tab.id }).?;
    w.app.wheel(t.x + 5, t.y + 5, -240, 0);
    try testing.expect(w.app.shell.tabs_x < most);
}

test "a paste on its way to one tab never lands in another" {
    var w: World = undefined;
    try w.init(&two);
    defer w.deinit();
    try w.start(.{ .files = &.{ "one/notes.md", "one/todo.txt" } });
    const Slow = struct {
        fn copy(_: *anyopaque, _: []const u8) anyerror!void {}
        fn paste(_: *anyopaque) anyerror!App.Clip.Pasted {
            return .later;
        }
        fn drop(_: *anyopaque) void {}
    };
    w.app.clip = .{ .ctx = &w, .copy = Slow.copy, .paste = Slow.paste, .drop = Slow.drop };
    w.keys("i");
    w.ctrl('v');
    w.keys("typed");
    w.down(ks.tab, .tab, .{ .ctrl = true });
    try w.expectText("plain\n");
    w.app.pasteArrived("late");
    try w.expectText("plain\n");
    w.keys(":bp\r");
    try w.expectText("typed# One\n\nfirst folder\n");
    // Into a dialog that is gone by then.
    w.ctrl('o');
    w.ctrl('v');
    w.keys("\x1b");
    w.app.pasteArrived("late");
    try w.expectText("typed# One\n\nfirst folder\n");
    w.alt('n');
    w.keys("x\x1b:w\r");
    w.ctrl('v');
    w.app.pasteArrived("sub/pasted\nand more");
    w.keys("\r");
    try w.expectTabs("notes.md* todo.txt >sub/pasted.md");
}

test "without the Vim keys: a save that can't be done the safe way asks, Ctrl+N and Ctrl+W work, and it is remembered" {
    var w: World = undefined;
    try w.init(&two);
    defer w.deinit();
    try w.start(.{ .files = &.{"one/notes.md"} });
    try w.click(.mode);
    w.keys("X");
    try w.tmp.dir.hardLink("home/one/notes.md", w.tmp.dir, "home/one/twin.md", testing.io, .{});
    w.ctrl('s');
    try w.expectAsked("notes.md is a file with several names.");
    w.keys("\x1b");
    try w.expectFile("one/twin.md", two[0][1]);
    w.ctrl('s');
    w.keys("s");
    try w.expectFile("one/twin.md", "X# One\n\nfirst folder\n");
    w.ctrl('n');
    w.keys("text");
    try w.expectTabs("notes.md >untitled*");
    w.ctrl('w');
    try w.expectTabs(">notes.md");
    try w.expectFile("one/text.md", "text");
    try w.start(.{ .files = &.{"one/notes.md"} });
    try testing.expect(!w.app.shared.vim_keys);
}

test "the theme's name goes first when the window is made smaller, and the tabs get its room" {
    var w: World = undefined;
    try w.init(&two);
    defer w.deinit();
    try w.start(.{ .files = &.{"one/notes.md"} });
    var widths: [3]f32 = undefined;
    for ([_]f32{ 961, 960, 611 }, &widths) |width, *got| {
        w.app.resize(width, 700);
        try w.frame();
        got.* = w.app.shell.rectOf(.theme).?.w;
    }
    try testing.expect(widths[0] > 2 * widths[1]);
    try testing.expect(widths[1] < 40 and widths[2] == widths[1]);
}

test "words about what the pointer rests on come after a while, move nothing, and go with a key" {
    var w: World = undefined;
    try w.init(&two);
    defer w.deinit();
    try w.start(.{ .files = &.{"one/notes.md"} });
    const before = w.app.shell.rectOf(.theme).?;
    const r = w.app.shell.rectOf(.menu).?;
    w.app.pointTo(r.x + 5, r.y + 5);
    try w.frame();
    _ = w.app.tick(w.now);
    try testing.expect(!w.app.tip);
    _ = w.app.tick(w.now + std.time.ns_per_s);
    try testing.expect(w.app.tip);
    try w.frame();
    try testing.expectEqual(before, w.app.shell.rectOf(.theme).?);
    try testing.expectEqual(r, w.app.shell.rectOf(.menu).?);
    w.keys("j");
    try testing.expect(!w.app.tip);
}

test "every overlay fits into the smallest window, and what it shows can be clicked" {
    var w: World = undefined;
    try w.init(&two);
    defer w.deinit();
    try w.start(.{ .files = &.{"one/notes.md"} });
    for ([_][2]f32{ .{ 420, 280 }, .{ 611, 400 }, .{ 920, 724 }, .{ 2560, 1440 } }) |size| {
        w.app.resize(size[0], size[1]);
        for ([_][]const u8{ ":colo\r", ":font\r", ":h\r", ":rename\r", ":export\r", ":trash\r" }) |how| {
            w.keys(how);
            try w.frame();
            const box = w.app.shell.rectOf(.inside) orelse return error.NotOnScreen;
            try testing.expect(box.x >= 0 and box.right() <= size[0]);
            if (size[1] >= 400) try testing.expect(box.y >= 0 and box.bottom() <= size[1]);
            w.keys("\x1b");
            try testing.expect(w.app.over == .none);
        }
        for ([_]Shell.Target{ .menu, .{ .item = 10 } }) |at| {
            try w.click(at);
            try w.frame();
            const box = w.app.shell.rectOf(.inside) orelse return error.NotOnScreen;
            try testing.expect(box.x >= 0 and box.right() <= size[0]);
            if (size[1] >= 400) try testing.expect(box.y >= 0 and box.bottom() <= size[1]);
        }
        w.keys("\x1b");
        // The endings stay beside the name, however long it is.
        w.alt('n');
        w.keys("x\x1b:w\r");
        for (0..30) |_| w.keys("a long name ");
        try w.frame();
        const box = w.app.shell.rectOf(.inside) orelse return error.NotOnScreen;
        const field = w.app.shell.rectOf(.field) orelse return error.NotOnScreen;
        const md = w.app.shell.rectOf(.{ .item = 0 }) orelse return error.NotOnScreen;
        const txt = w.app.shell.rectOf(.{ .item = 1 }) orelse return error.NotOnScreen;
        try testing.expect(field.w > 100 and field.right() <= md.x and md.right() <= txt.x and txt.right() <= box.right());
        w.keys("\x1b:q!\r");
    }
}

test "F1 opens the help, and closes it" {
    var w: World = undefined;
    try w.init(&two);
    defer w.deinit();
    try w.start(.{ .files = &.{"one/notes.md"} });
    w.down(0xffbe, .f1, .{});
    try testing.expect(w.app.over == .help);
    w.down(0xffbe, .f1, .{});
    try testing.expect(w.app.over == .none);
}

test "a message is never cut: beside the file's name where it fits, else on lines over the text; nothing moves" {
    var w: World = undefined;
    try w.init(&two);
    defer w.deinit();
    try w.start(.{ .files = &.{"one/notes.md"} });
    const long = "this can't be said in a few words because it names quite a number of things that went wrong, one after the other";
    for ([_][2]f32{ .{ 420, 280 }, .{ 728, 724 }, .{ 1280, 800 } }) |size| for ([_]bool{ false, true }) |focus| {
        w.app.resize(size[0], size[1]);
        if (focus) w.alt('z');
        try w.frame();
        const area = w.app.shell.rectOf(.text).?;
        w.app.say(.err, "short", .{});
        try w.frame();
        try testing.expect(w.shows("short"));
        w.app.say(.err, long, .{});
        try w.frame();
        // All of its words are there, in their order.
        var rest: []const u8 = long;
        for (w.list.commands.items) |*c| if (c.* == .text) {
            const line = w.list.textOf(&c.text);
            if (line.len == 0 or !std.mem.startsWith(u8, rest, line)) continue;
            rest = std.mem.trimStart(u8, rest[line.len..], " ");
            const right = c.text.x + zui.text.measure(&w.fonts, .{ .face = c.text.face, .size = c.text.size }, line);
            try testing.expect(c.text.x >= 0 and right <= size[0]);
        };
        try testing.expectEqualStrings("", rest);
        try testing.expectEqual(area, w.app.shell.rectOf(.text).?);
        // Gone with the next key.
        w.keys("j");
        try w.frame();
        try testing.expect(w.app.tab.ed.message.text().len == 0);
        if (focus) w.alt('z');
    };
}

test "long names: a question says all of its words, and a tip has the whole name of a row that is cut" {
    const long = "a very long name that somebody gave to a note about everything that happened in the summer.md";
    var w: World = undefined;
    try w.init(&.{ .{ long, "one\n" }, .{ "a/b/c/d/e/f/g/h/i/deep-note.md", "deep\n" }, .{ "x.md", "" } });
    defer w.deinit();
    try w.start(.{ .files = &.{long} });
    w.app.resize(728, 724);
    w.keys("ix\x1b:q\r");
    w.keys("\x1b");
    withoutCopies(&w);
    w.app.closeAsked();
    try w.frame();
    try testing.expect(w.app.over == .question);
    var said: std.ArrayList(u8) = .empty;
    defer said.deinit(gpa);
    for (w.list.commands.items) |*c| if (c.* == .text) {
        try said.appendSlice(gpa, w.list.textOf(&c.text));
        try said.append(gpa, ' ');
    };
    try testing.expect(std.mem.find(u8, said.items, "Save changes to " ++ long ++ "?") != null);
    w.keys("\x1b");

    // The tip, only where the name is cut.
    const tree = &w.app.tree.?;
    for ([_][]const u8{ long, "x.md" }, [_]bool{ true, false }) |name, cut| {
        try w.frame();
        const r = w.app.shell.rectOf(.{ .row = .{ .version = tree.version, .index = @intCast(tree.rowOf(name).?) } }).?;
        w.app.pointTo(r.x + 5, r.y + 5);
        _ = w.app.tick(w.now);
        w.now += std.time.ns_per_s;
        _ = w.app.tick(w.now);
        const before = w.list.commands.items.len;
        try w.frame();
        try testing.expect((w.list.commands.items.len > before) == cut);
    }
}

test "a path too long for the finder is cut at its beginning, so that the note's name is seen" {
    var w: World = undefined;
    const deep = "the first folder/the second folder/the third folder/the fourth folder/the fifth folder/bottom.md";
    try w.init(&.{.{ deep, "deep down\n" }});
    defer w.deinit();
    try w.start(.{ .folder = "" });
    w.app.resize(728, 724);
    w.ctrl('p');
    try w.search();
    try testing.expect(!w.shows(deep));
    try testing.expect(w.shows("/the second folder/the third folder/the fourth folder/the fifth folder/bottom.md"));
    // What was found keeps its half of the line.
    w.keys("deep");
    try w.search();
    try testing.expect(w.shows("deep down"));
}

test "a folder without notes says so in the finder" {
    var w: World = undefined;
    try w.init(&.{});
    defer w.deinit();
    try w.start(.{ .folder = "" });
    w.ctrl('p');
    try w.search();
    try testing.expectEqualStrings("There are no notes here yet", w.app.over.find.note());
    w.keys("x");
    try w.search();
    try testing.expectEqualStrings("No matches", w.app.over.find.note());
}

// ── The finder ──

const pines = [_][2][]const u8{
    .{ "journal/binsar.md", "# Into the pines\n\n#travel #journal\n\nthe light caught the pines\n" },
    .{ "journal/first-light.md", "# First light\n\n#travel #film\n" },
    .{ "ideas/darkroom.md", "# Darkroom\n\n#film\n\nred bulb\nred again\n" },
    .{ "todo.txt", "nothing yet\n" },
};

test "the finder finds words in files that aren't open, both places in one, unsaved words, and tags" {
    var w: World = undefined;
    try w.init(&pines);
    defer w.deinit();
    try w.start(.{ .folder = "" });
    _ = w.app.openFile("home/todo.txt");
    w.keys("iunsaved #errand \x1b");
    w.ctrl('p');
    try w.search();
    try w.expectRows("ideas/darkroom.md\njournal/binsar.md\njournal/first-light.md\ntodo.txt\n");
    w.keys("red");
    try w.search();
    try w.expectRows("ideas/darkroom.md | red bulb | L5\nideas/darkroom.md | red again | L6\n");
    w.down(ks.down, .down, .{});
    w.keys("\r");
    try testing.expect(w.app.over == .none);
    try testing.expectEqualStrings("ideas/darkroom.md", w.app.tab.label);
    try testing.expectEqual(5, w.app.tab.doc.lineOf(w.app.tab.ed.cursor));
    try testing.expectEqualStrings("red", w.marked());
    // The mark stays for a moment, and nothing was typed.
    _ = w.app.tick(w.now);
    _ = w.app.tick(w.now + 2 * std.time.ns_per_s);
    try testing.expectEqualStrings("red", w.marked());
    _ = w.app.tick(w.now + 3 * std.time.ns_per_s);
    try testing.expectEqualStrings("", w.marked());
    try w.expectText(pines[2][1]);

    w.keys(":Files\runsaved");
    try w.search();
    try w.expectRows("todo.txt | unsaved #errand nothing yet | L1\n");
    w.keys("\r");
    try testing.expectEqualStrings("todo.txt", w.app.tab.label);
    try testing.expect(w.app.tab.doc.dirty());
    w.ctrl('p');
    w.keys("#travel");
    try w.search();
    try w.expectRows("journal/binsar.md | #travel #journal | L3\njournal/first-light.md | #travel #film | L3\n");
    w.down(ks.down, .down, .{});
    w.keys("\r");
    try testing.expectEqualStrings("journal/first-light.md", w.app.tab.label);
    try testing.expectEqualStrings("#travel", w.marked());
}

test "Escape leaves the finder with text, cursor and scrolling as they were; a click opens what is under it" {
    var w: World = undefined;
    try w.init(&pines);
    defer w.deinit();
    try w.start(.{ .files = &.{"journal/binsar.md"} });
    w.keys("jjli");
    const cursor = w.app.tab.ed.cursor;
    try w.click(.find);
    w.keys("zz\x1b");
    try testing.expect(w.app.over == .none);
    try testing.expectEqual(cursor, w.app.tab.ed.cursor);
    try testing.expect(w.app.tab.ed.mode == .insert);
    try w.expectText(pines[0][1]);
    w.ctrl('p');
    w.keys("light");
    try w.search();
    try w.expectRows("first-light.md | # First light | L1\nbinsar.md | the light caught the pines | L5\n");
    try w.click(.{ .item = 1 });
    try testing.expectEqualStrings("binsar.md", w.app.tab.label);
    try testing.expectEqualStrings("light", w.marked());
    // Ctrl P closes it, too.
    w.ctrl('p');
    w.ctrl('p');
    try testing.expect(w.app.over == .none);
}

test "Enter before there is an answer waits for it, and never opens what other words found" {
    var w: World = undefined;
    try w.init(&pines);
    defer w.deinit();
    try w.start(.{ .folder = "" });
    w.ctrl('p');
    try w.search();
    w.keys("bulb\r");
    try testing.expect(w.app.over == .find);
    try w.search();
    try testing.expect(w.app.over == .none);
    try testing.expectEqualStrings("ideas/darkroom.md", w.app.tab.label);
    // Nothing found: nothing happens.
    w.ctrl('p');
    w.keys("nowhere at all\r");
    try w.search();
    try testing.expect(w.app.over == .find);
    try testing.expectEqualStrings("No matches", w.app.over.find.note());
    w.keys("\x1b");
}

test "what was found goes to the right line, or nowhere, when the file changed, moved or went" {
    var w: World = undefined;
    try w.init(&pines);
    defer w.deinit();
    try w.start(.{ .folder = "" });
    // Lines came before it.
    w.ctrl('p');
    w.keys("again");
    try w.search();
    try w.write("ideas/darkroom.md", "one\ntwo\nthree\nfour\nfive\nsix\nseven again\n# Darkroom\nred again\n");
    w.keys("\r");
    try testing.expectEqual(8, w.app.tab.doc.lineOf(w.app.tab.ed.cursor));
    try testing.expectEqualStrings("again", w.marked());
    // The line isn't there any more: another line with the word isn't it.
    w.ctrl('p');
    w.keys("red again");
    try w.search();
    try w.write("ideas/darkroom.md", "a red \nagain and red again\n");
    w.wait();
    w.app.found = null;
    const before = w.app.tab.ed.cursor;
    w.keys("\r");
    try testing.expectEqualStrings("", w.marked());
    try testing.expectEqual(before, w.app.tab.ed.cursor);
    try w.expectSaid("That line isn't in darkroom.md any more");
    // Gone.
    w.ctrl('p');
    w.keys("first light");
    try w.search();
    try w.tmp.dir.deleteFile(testing.io, "home/journal/first-light.md");
    w.keys("\r");
    try w.expectSaid("first-light.md isn't there any more");
    try testing.expectEqualStrings("ideas/darkroom.md", w.app.tab.label);
}

test "typing another question while answers come leaves only the last one's" {
    var w: World = undefined;
    try w.init(&pines);
    defer w.deinit();
    var buf: [40]u8 = undefined;
    for (0..60) |i| try w.write(try std.fmt.bufPrint(&buf, "many/{d}.md", .{i}), "light and pines\nlight\n");
    try w.start(.{ .folder = "" });
    w.ctrl('p');
    for ("light and p") |c| {
        w.keys(&.{c});
        _ = w.app.tick(w.now);
        try w.frame();
    }
    for (0..6) |_| w.down(ks.backspace, .backspace, .{});
    w.keys("x");
    w.down(ks.backspace, .backspace, .{});
    for (0..8) |_| w.down(ks.backspace, .backspace, .{});
    w.keys("bulb");
    try w.search();
    try w.expectRows("ideas/darkroom.md | red bulb | L5\n");
}

test "a tag from the list or typed goes in as a word, and one undo takes it out" {
    var w: World = undefined;
    try w.init(&pines);
    defer w.deinit();
    try w.start(.{ .folder = "" });
    _ = w.app.openFile("home/todo.txt");
    w.keys(":tag trip\r");
    try w.expectText("nothing #trip yet\n");
    w.keys("u");
    try w.expectText(pines[3][1]);
    w.keys(":tag\r");
    try w.search();
    try w.expectRows("#film | 2 notes\n#travel | 2 notes\n#journal | 1 note\n");
    w.keys("tr");
    try w.search();
    try w.expectRows("#travel | 2 notes\n#tr | new\n");
    w.keys("\r");
    try w.expectText("nothing #travel yet\n");
    w.keys("u$:tag #new-one\r");
    try w.expectText("nothing yet #new-one\n");
    w.keys("u:tag 12\r");
    try w.expectText(pines[3][1]);
    try w.expectSaid("A tag is one word with a letter in it: #travel");
    // While typing, at the cursor; the others keep their tags.
    w.keys("0ia\x1bi");
    w.down('#', .digit_3, .{ .alt = true, .shift = true });
    w.keys("film\r");
    try w.search();
    try w.expectText("#film anothing yet\n");
    try testing.expect(w.app.tab.ed.mode == .insert);
    try w.expectFile("ideas/darkroom.md", pines[2][1]);
}

test "what was typed while a paste is on its way goes into the text, not into a dialog opened after it" {
    var w: World = undefined;
    try w.init(&pines);
    defer w.deinit();
    try w.start(.{ .folder = "" });
    _ = w.app.openFile("home/todo.txt");
    var nothing: u8 = 0;
    w.app.clip = .{ .ctx = &nothing, .copy = undefined, .paste = Later.paste, .drop = Later.drop };
    w.keys("O\x1b\"+pahello");
    w.ctrl('p');
    w.keys("red");
    w.app.pasteArrived("they said ");
    try w.expectText("they said hello\nnothing yet\n");
    try testing.expectEqualStrings("red", w.app.over.find.words());
    w.keys("\x1b");
    // A question that comes from what was typed is asked, and stays.
    w.keys("\x1b\"+p:w\r");
    w.ctrl('p');
    try w.write("todo.txt", "theirs\n");
    w.app.pasteFailed(error.TimedOut);
    try w.expectAsked("todo.txt was changed by another program.");
    w.ctrl('p');
    w.down('#', .digit_3, .{ .alt = true, .shift = true });
    try w.expectAsked("todo.txt was changed by another program.");
}

test "a dialog that comes from what was typed during a paste is for the text it was typed in" {
    var w: World = undefined;
    try w.init(&pines);
    defer w.deinit();
    try w.start(.{ .folder = "" });
    _ = w.app.openFile("home/todo.txt");
    var nothing: u8 = 0;
    w.app.clip = .{ .ctx = &nothing, .copy = undefined, .paste = Later.paste, .drop = Later.drop };
    // Not to be read under the list of tags: the one picked would go into a text that is only read.
    w.keys("\"+p:tag\r");
    w.alt('r');
    try testing.expect(!w.app.tab.reading);
    try testing.expect(w.app.over.find.what == .tag);
    w.keys("\x1b");
    // And another text doesn't come under the question what this one is called.
    w.alt('n');
    const mine = w.app.tab.id;
    try testing.expectEqualStrings("", w.app.tab.path);
    w.keys("new\x1b\"+p:w\r");
    w.down(zui.input.keys.keysym.tab, .tab, .{ .ctrl = true });
    try testing.expectEqual(mine, w.app.tab.id);
    try testing.expect(w.app.over == .ask);
    w.keys("mine.md\r");
    try w.expectFile("mine.md", "new");
    try w.expectFile("todo.txt", "nothing yet\n");
}

test "a click in the line of a dialog puts its caret there, and moves nothing" {
    var w: World = undefined;
    try w.init(&pines);
    defer w.deinit();
    try w.start(.{ .folder = "" });
    w.ctrl('p');
    w.keys("red lb");
    try w.frame();
    const f = w.app.shell.rectOf(.field).?;
    const y = f.y + f.h / 2;
    const at = struct {
        fn at(world: *World, words: []const u8) f32 {
            return world.app.shell.field_x + zui.text.measure(world.app.shell.fonts, .{ .face = @import("view/fonts.zig").controls, .size = world.app.view.m.small }, words);
        }
    }.at;
    try testing.expect(w.app.placesCursor(f.x + 5, y));
    _ = w.app.press(at(&w, "red "), y, .{});
    w.keys("bu");
    try testing.expectEqualStrings("red bulb", w.app.over.find.words());
    // Right of a letter's middle is behind it; beside the text is an end of it.
    try w.frame();
    _ = w.app.press(at(&w, "re") - 1, y, .{});
    try testing.expectEqual(2, w.app.over.find.field.caret);
    _ = w.app.press(f.right() - 2, y, .{});
    try testing.expectEqual(8, w.app.over.find.field.caret);
    // One that is longer than the line: a click in it doesn't scroll it.
    for (0..40) |_| w.keys(" and more");
    try w.frame();
    const x = w.app.shell.field_x;
    try testing.expect(x < f.x);
    _ = w.app.press(f.x + f.w / 2, y, .{});
    const caret = w.app.over.find.field.caret;
    try testing.expect(caret > 300 and caret < 366);
    try w.frame();
    try testing.expectEqual(x, w.app.shell.field_x);
    // A caret that leaves on the left takes the text along, only as far as it has to.
    w.down(ks.home, .home, .{});
    try w.frame();
    try testing.expectEqual(f.x, w.app.shell.field_x);
    w.keys("\x1b");
    // And the same in a dialog that asks for a name.
    w.alt('n');
    w.keys("x\x1b:w\r");
    w.keys("one.md");
    try w.frame();
    const g = w.app.shell.rectOf(.field).?;
    _ = w.app.press(g.x, g.y + g.h / 2, .{});
    w.keys("no-");
    w.keys("\r");
    try testing.expectEqualStrings("no-one.md", w.app.tab.name);
}

test "a window that closes by what was typed during a paste makes no new note" {
    var w: World = undefined;
    try w.init(&pines);
    defer w.deinit();
    try w.start(.{ .folder = "" });
    _ = w.app.openFile("home/todo.txt");
    var nothing: u8 = 0;
    w.app.clip = .{ .ctx = &nothing, .copy = undefined, .paste = Later.paste, .drop = Later.drop };
    w.keys("\"+pZZ");
    w.alt('n');
    w.keys("late.md\r");
    try testing.expect(w.app.quit);
    try w.expectFile("late.md", null);
}

test "what is found is marked right when leaving Insert takes an indent away" {
    var w: World = undefined;
    try w.init(&.{.{ "a.md", "  one\ntwo\n" }});
    defer w.deinit();
    try w.start(.{ .files = &.{"a.md"} });
    w.keys("o");
    try w.expectText("  one\n  \ntwo\n");
    w.ctrl('p');
    w.keys("two\r");
    try w.search();
    try testing.expectEqualStrings("two", w.marked());
    try testing.expectEqualStrings("two", w.app.tab.doc.slice(.{ .start = w.app.tab.ed.cursor, .end = w.app.tab.ed.cursor + 3 }));
}

test "a paste asked for by what waited for one goes before what was typed after it" {
    var w: World = undefined;
    try w.init(&pines);
    defer w.deinit();
    try w.start(.{ .folder = "" });
    _ = w.app.openFile("home/todo.txt");
    var nothing: u8 = 0;
    w.app.clip = .{ .ctx = &nothing, .copy = undefined, .paste = Later.paste, .drop = Later.drop };
    w.keys("O\x1b\"+p");
    // One piece of text, as an input method gives it, and then another.
    w.app.typed("\"+pAx", 1);
    w.app.typed("y", 2);
    w.app.pasteArrived("1");
    w.app.pasteArrived("2");
    try w.expectText("12xy\nnothing yet\n");
}

test "a name that isn't UTF-8 opens, and the window's title is text all the same" {
    var w: World = undefined;
    try w.init(&pines);
    defer w.deinit();
    try w.write("caf\xe9.md", "x\n");
    try w.start(.{ .folder = "" });
    var path: [4200]u8 = undefined;
    try testing.expect(w.app.openFile(w.path(&path, "caf\xe9.md")));
    try w.expectText("x\n");
    var buf: [300]u8 = undefined;
    try testing.expectEqualStrings("caf\u{fffd}.md \u{2014} Text Editor", w.app.title(&buf));
    try w.frame();
}

/// Folio dies in the middle of a save: with the file written, or before that.
const Dying = struct {
    fn after(io: std.Io, g: std.mem.Allocator, dir: std.Io.Dir, path: []const u8, doc: *const core.Document, expected: ?disk.Identity, options: disk.SaveOptions) disk.SaveError!disk.Identity {
        _ = try disk.save(io, g, dir, path, doc, expected, options);
        return error.InputOutput;
    }
    fn before(_: std.Io, _: std.mem.Allocator, _: std.Io.Dir, _: []const u8, _: *const core.Document, _: ?disk.Identity, _: disk.SaveOptions) disk.SaveError!disk.Identity {
        return error.InputOutput;
    }
};

test "a copy older than a save isn't offered when folio died before it could take it away" {
    // A file, then a text that gets its name by the save.
    for ([_][]const u8{ ":w\r", ":w new.md\r" }, 0..) |line, i| {
        var w: World = undefined;
        try w.init(&pines);
        defer w.deinit();
        try w.start(.{ .folder = "" });
        if (i == 0) _ = w.app.openFile("home/todo.txt") else w.keys(":enew\r\x1b");
        w.keys("ione \x1b");
        w.wait();
        w.keys("itwo \x1b");
        w.app.save_fn = Dying.after;
        w.keys(line);
        try testing.expect(w.app.tab.doc.dirty());
        try w.start(.{ .folder = "" });
        try testing.expect(w.app.over == .none);
        try testing.expectEqual(0, w.app.left.?.items.items.len);
        _ = w.app.openFile(if (i == 0) "home/todo.txt" else "home/new.md");
        const text = w.app.tab.doc.slice(.{ .start = 0, .end = 8 });
        try testing.expectEqualStrings("onetwo  ", text);
    }
}

test "a copy is back when the save after it didn't get through, and offered when another program wrote the file since" {
    for (0..2) |i| {
        var w: World = undefined;
        try w.init(&pines);
        defer w.deinit();
        try w.start(.{ .folder = "" });
        _ = w.app.openFile("home/todo.txt");
        w.keys("ione \x1b");
        w.wait();
        w.app.save_fn = if (i == 0) Dying.before else Dying.after;
        w.keys(":w\r");
        w.stop();
        if (i == 1) try w.write("todo.txt", "theirs\n");
        try w.start(.{ .folder = "" });
        if (i == 1) {
            try testing.expect(w.app.over == .question and w.app.over.question.about == .restore);
            try w.expectAsked("todo.txt was changed after folio stopped. Restore its unsaved text?");
            w.keys("r");
        } else try testing.expect(w.app.over == .none);
        try testing.expectEqualStrings("one ", w.app.tab.doc.slice(.{ .start = 0, .end = 4 }));
        // Its copy came along, and the next save counts from there.
        w.keys("itwo \x1b");
        w.app.save_fn = Dying.after;
        w.keys(":w!\r");
        try w.start(.{ .folder = "" });
        try testing.expect(w.app.over == .none);
    }
}

test "saving over the very same text from another program asks nothing" {
    var w: World = undefined;
    try w.init(&pines);
    defer w.deinit();
    try w.start(.{ .folder = "" });
    try w.write("same.md", "a\n");
    _ = w.app.openFile("home/same.md");
    w.keys("ib\x1b");
    try w.write("same.md", "ba\n");
    w.keys(":w\r");
    try testing.expect(w.app.over == .none and !w.app.tab.doc.dirty());
    w.keys("ic\x1b:w\r");
    try testing.expect(w.app.over == .none and !w.app.tab.doc.dirty());
    // Another text is asked about, as before.
    try w.write("same.md", "other\n");
    w.keys("id\x1b:w\r");
    try testing.expect(w.app.over == .question and w.app.over.question.about == .changed);
}

test "when the newest copy of a file is damaged, the one before it is back at once" {
    var w: World = undefined;
    try w.init(&pines);
    defer w.deinit();
    try w.start(.{ .folder = "" });
    _ = w.app.openFile("home/todo.txt");
    w.keys("igood \x1b");
    w.wait();
    w.stop();
    const io = testing.io;
    var buf: [4200]u8 = undefined;
    const bad = try std.fmt.allocPrint(gpa, "folio recovery 1\npath {s}\nsaves 0\nsize 3\nhash 0\n\nabc", .{w.path(&buf, "todo.txt")});
    defer gpa.free(bad);
    try w.tmp.dir.createDirPath(io, "state/folio/recovery/1-bad");
    try w.tmp.dir.writeFile(io, .{ .sub_path = "state/folio/recovery/1-bad/lock", .data = "" });
    try w.tmp.dir.writeFile(io, .{ .sub_path = "state/folio/recovery/1-bad/1.copy", .data = bad });
    try w.start(.{ .folder = "" });
    try testing.expect(w.app.over == .none);
    try testing.expectEqualStrings("good ", w.app.tab.doc.slice(.{ .start = 0, .end = 5 }));
}

/// Folio is told to stop, as `main` does it.
fn stopSignal(w: *World) !void {
    files_mod.stopping(&w.app);
    try testing.expect(w.app.keepAll() == null);
    w.app.saveSession();
    w.stop();
}

test "what was thrown away, and blanks only, stay away after their copy was written" {
    var w: World = undefined;
    try w.init(&two);
    defer w.deinit();
    for ([_][]const u8{ "gone", "   " }) |words| {
        try w.start(.{ .folder = "one" });
        w.alt('n');
        w.keys(words);
        w.keys("\x1b");
        w.wait();
        if (words[0] == 'g') w.keys(":qa!\r") else w.app.closeAsked();
        try testing.expect(w.app.quit);
        try w.start(.last);
        try w.expectTabs(">untitled");
        try testing.expectEqual(0, w.app.left.?.items.items.len);
    }
}

test "closing one tab takes nothing from another that had only blanks in it then" {
    var w: World = undefined;
    try w.init(&two);
    defer w.deinit();
    try w.start(.{ .folder = "one" });
    try w.clickFile("notes.md");
    w.alt('n');
    w.keys("  \x1b");
    try w.click(.{ .tab_close = w.app.tabs.items[0].id });
    try w.expectTabs(">untitled*");
    w.keys("Awords\x1b");
    try stopSignal(&w);
    try w.start(.last);
    try w.expectText("  words");
}

test "a stop signal keeps every text: also what was typed during a paste, and a Discard before the last answer" {
    var w: World = undefined;
    try w.init(&two);
    defer w.deinit();
    try w.start(.{ .files = &.{ "one/notes.md", "one/todo.txt" } });
    w.keys("iA\x1b:bn\r");
    w.keys("iB\x1b:bp\r");
    w.wait();
    try w.write("one/notes.md", "theirs\n");
    try w.write("one/todo.txt", "theirs too\n");
    w.wait();
    w.app.closeAsked();
    try w.expectAsked("Save changes to notes.md?");
    w.keys("d");
    try w.expectAsked("Save changes to todo.txt?");
    try stopSignal(&w);
    try w.start(.{ .folder = "one" });
    for (0..2) |_| {
        try testing.expect(w.app.over == .question and w.app.over.question.about == .restore);
        w.keys("r");
    }
    try testing.expect(w.app.over == .none);
    try testing.expectEqual(2, w.app.tabs.items.len);
    w.keys(":qa!\r");

    try w.start(.{ .folder = "one" });
    var nothing: u8 = 0;
    w.app.clip = .{ .ctx = &nothing, .copy = undefined, .paste = Later.paste, .drop = Later.drop };
    w.alt('n');
    w.ctrl('v');
    w.keys("typed since");
    try stopSignal(&w);
    try w.start(.{ .folder = "one" });
    try w.expectText("typed since");
    // Thrown away by what was typed since: that counts.
    w.app.clip = .{ .ctx = &nothing, .copy = undefined, .paste = Later.paste, .drop = Later.drop };
    w.keys("\"+p:qa!\r");
    try stopSignal(&w);
    try w.start(.{ .folder = "one" });
    for (w.app.tabs.items) |t| try testing.expect(!t.doc.dirty());
}

test "a file another program wrote is asked about, whenever it did and whatever time the file has" {
    for (0..3) |i| {
        var w: World = undefined;
        try w.init(&two);
        defer w.deinit();
        try w.start(.{ .files = &.{"one/todo.txt"} });
        w.keys("imine \x1b");
        w.wait();
        if (i == 2) w.stop();
        try w.write("one/todo.txt", "theirs\n");
        if (i > 0) {
            // As a program that syncs folders does: with its time from before.
            var buf: [4200:0]u8 = undefined;
            const old: [2]std.os.linux.timespec = @splat(.{ .sec = 1_700_000_000, .nsec = 0 });
            const full = try std.fmt.bufPrintSentinel(&buf, "{s}/home/one/todo.txt", .{w.root}, 0);
            try testing.expectEqual(0, std.os.linux.utimensat(std.os.linux.AT.FDCWD, full, &old, 0));
        }
        if (i < 2) {
            // Told of it, and written on: the copy is newer than the file.
            w.wait();
            w.keys("imore \x1b");
            w.wait();
        }
        try w.start(.{ .files = &.{"one/todo.txt"} });
        try testing.expect(w.app.over == .question and w.app.over.question.about == .restore);
        try w.expectText("theirs\n");
        w.keys("r");
        // Once is enough.
        w.wait();
        try w.start(.{ .files = &.{"one/todo.txt"} });
        try testing.expect(w.app.over == .none and w.app.tab.doc.dirty());
        try w.expectFile("one/todo.txt", "theirs\n");
    }
}

test "a copy of an older folio, which didn't write down what its file was, goes by the file's time" {
    var w: World = undefined;
    try w.init(&two);
    defer w.deinit();
    var buf: [4200]u8 = undefined;
    const text = "kept long ago\n";
    const all = try std.fmt.allocPrint(gpa, "folio recovery 1\npath {s}\nsaves 0\nsize {d}\nhash {x:0>16}\n\n{s}", .{ w.path(&buf, "one/todo.txt"), text.len, disk.hash(&.{text}), text });
    defer gpa.free(all);
    try w.tmp.dir.createDirPath(testing.io, "state/folio/recovery/1-old");
    try w.tmp.dir.writeFile(testing.io, .{ .sub_path = "state/folio/recovery/1-old/lock", .data = "" });
    // Not in the same tick of the clock as the file.
    sys.sleepNs(20 * std.time.ns_per_ms);
    try w.tmp.dir.writeFile(testing.io, .{ .sub_path = "state/folio/recovery/1-old/1.copy", .data = all });
    try w.start(.{ .folder = "one" });
    try testing.expect(w.app.over == .none);
    try w.expectText(text);
}

test "unsaved texts of one file, left under two paths to it, are both back" {
    var w: World = undefined;
    try w.init(&two);
    defer w.deinit();
    const dir = w.tmp.dir;
    try dir.symLink(testing.io, "notes.md", "home/one/link.md", .{});
    for ([_][]const u8{ "one/notes.md", "one/link.md" }, [_][]const u8{ "ifirst \x1b", "isecond \x1b" }) |name, words| {
        try w.start(.{ .files = &.{name} });
        w.keys(words);
        w.wait();
        w.stop();
        // As from two windows: neither saw the other's.
        try dir.createDirPath(testing.io, "aside");
        var recovery = try dir.openDir(testing.io, "state/folio/recovery", .{ .iterate = true });
        defer recovery.close(testing.io);
        var it = recovery.iterate();
        const sub = (try it.next(testing.io)).?;
        var buf: [300]u8 = undefined;
        try recovery.rename(sub.name, dir, try std.fmt.bufPrint(&buf, "aside/{s}", .{name[4..8]}), testing.io);
    }
    for ([_][]const u8{ "aside/note", "aside/link" }, [_][]const u8{ "1-note", "2-link" }) |from, to| {
        var buf: [300]u8 = undefined;
        try dir.rename(from, dir, try std.fmt.bufPrint(&buf, "state/folio/recovery/{s}", .{to}), testing.io);
    }
    try w.start(.{ .folder = "one" });
    var found: usize = 0;
    for (w.app.tabs.items) |t| for ([_][]const u8{ "first ", "second " }) |want| {
        found += @intFromBool(std.mem.startsWith(u8, t.doc.slice(.{ .start = 0, .end = t.doc.len() }), want));
    };
    try testing.expectEqual(2, found);
}

test "a file opened by its name shows its unsaved text at once, also one much shorter than the file" {
    var w: World = undefined;
    try w.init(&two);
    defer w.deinit();
    try w.start(.{ .files = &.{"one/notes.md"} });
    w.keys("dGiab\x1b");
    w.wait();
    try w.start(.{ .files = &.{"one/notes.md"} });
    try w.expectText("ab");
    try testing.expect(w.shows("ab"));
}

test "a folder called like the first line of a note is no hindrance to keeping it" {
    var w: World = undefined;
    try w.init(&two);
    defer w.deinit();
    try w.tmp.dir.createDirPath(testing.io, "home/one/plans.md");
    try w.start(.{ .folder = "one" });
    try w.clickFile("notes.md");
    w.alt('n');
    w.keys("plans\x1b");
    try w.click(.{ .tab_close = w.app.tab.id });
    try testing.expect(w.app.over == .none);
    try w.expectTabs(">notes.md");
    try w.expectFile("one/plans 2.md", "plans");
}

test "Glow's light: only in its own themes, and only with room under the files" {
    var w: World = undefined;
    try w.init(&two);
    defer w.deinit();
    try w.start(.{ .folder = "one" });
    const looks = [_]struct { *const themes.Theme, f32, bool }{
        .{ themes.gruvbox, 800, false },   .{ themes.glow_dark, 800, true }, .{ themes.glow_dark, 150, false },
        .{ themes.glow_light, 800, true }, .{ themes.nord, 800, false },
    };
    for (looks) |x| {
        w.app.view.theme = x[0];
        w.app.resize(1280, x[1]);
        try w.frame();
        var pictures: usize = 0;
        for (w.list.commands.items) |c| if (c == .image) {
            pictures += 1;
        };
        try testing.expectEqual(x[2], pictures == 1);
        // Its pixels are given back when another theme is shown.
        if (!x[0].glow) try testing.expect(w.app.shell.glow == null);
    }
}

test "every file that is opened is among the files used lately, the first one and a new one too" {
    var w: World = undefined;
    try w.init(&.{ .{ "first.md", "a" }, .{ "second.md", "b" }, .{ "third.md", "c" } });
    defer w.deinit();
    try w.start(.{ .files = &.{ "first.md", "second.md", "missing.md" } });
    w.wait();
    var buf: [4200]u8 = undefined;
    try testing.expect(w.app.openFile(w.path(&buf, "third.md")));
    w.wait();
    const Lately = struct {
        fn has(world: *World, name: []const u8) !bool {
            const text = try world.tmp.dir.readFileAlloc(testing.io, "home/.local/share/recently-used.xbel", gpa, .limited(1 << 20));
            defer gpa.free(text);
            var b: [100]u8 = undefined;
            return std.mem.find(u8, text, try std.fmt.bufPrint(&b, "/home/{s}\"", .{name})) != null;
        }
    };
    for ([_][]const u8{ "first.md", "second.md", "third.md" }) |name| try testing.expect(try Lately.has(&w, name));
    try testing.expect(!try Lately.has(&w, "missing.md"));
    // Once it is saved, it is one.
    try testing.expect(w.app.openOrNew(w.path(&buf, "missing.md")));
    w.keys("\x1b:w\r");
    w.wait();
    try testing.expect(try Lately.has(&w, "missing.md"));
}
