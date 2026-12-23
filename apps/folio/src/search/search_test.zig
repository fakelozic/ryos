//! The search on real folders: what it finds, in which order, and what it doesn't look at.

const std = @import("std");
const zui = @import("zui");
const Search = @import("Search.zig");
const entries = @import("../workspace/entries.zig");

const testing = std.testing;
const gpa = testing.allocator;
const io = testing.io;
const sys = zui.os.sys;

/// `s` `n` times.
fn times(comptime s: []const u8, comptime n: usize) *const [s.len * n]u8 {
    const Made = struct {
        const all: [s.len * n]u8 = made: {
            @setEvalBranchQuota(100_000);
            var out: [s.len * n]u8 = undefined;
            for (0..n) |i| @memcpy(out[i * s.len ..][0..s.len], s);
            break :made out;
        };
    };
    return &Made.all;
}

const Bench = struct {
    tmp: testing.TmpDir,
    buf: [4096]u8 = undefined,
    root: []const u8 = "",
    search: Search,

    fn init(b: *Bench, files: []const [2][]const u8) !void {
        b.* = .{ .tmp = testing.tmpDir(.{}), .search = .init(gpa) };
        b.root = b.buf[0..try b.tmp.dir.realPath(io, &b.buf)];
        for (files) |f| try b.write(f[0], f[1]);
    }

    fn deinit(b: *Bench) void {
        b.search.deinit();
        b.tmp.cleanup();
    }

    fn write(b: *Bench, name: []const u8, text: []const u8) !void {
        if (std.fs.path.dirname(name)) |d| try b.tmp.dir.createDirPath(io, d);
        try b.tmp.dir.writeFile(io, .{ .sub_path = name, .data = text });
    }

    fn open(b: *Bench, texts: []const Search.Space.Open) !void {
        const space: *Search.Space = try .create(gpa);
        const a = space.arena.allocator();
        space.root = try a.dupe(u8, b.root);
        const mine = try a.alloc(Search.Space.Open, texts.len);
        for (texts, mine) |t, *m| m.* = .{
            .tab = t.tab,
            .full = if (t.full.len > 0 and t.full[0] != '/') try std.fs.path.join(a, &.{ b.root, t.full }) else try a.dupe(u8, t.full),
            .shown = try a.dupe(u8, t.shown),
            .kind = t.kind,
            .text = if (t.text) |x| try a.dupe(u8, x) else null,
        };
        space.open = mine;
        try b.search.open(space);
    }

    /// All answers, one a line: "path", "path:line snippet" or "#tag files".
    fn ask(b: *Bench, what: Search.What, words: []const u8, last: *Search.Batch) ![]u8 {
        const n = try b.search.ask(what, words);
        var out: std.Io.Writer.Allocating = .init(gpa);
        errdefer out.deinit();
        const until = sys.monoNs() + 20 * std.time.ns_per_s;
        while (sys.monoNs() < until) {
            const batch = b.search.take(n) orelse {
                sys.sleepNs(100 * std.time.ns_per_us);
                continue;
            };
            defer batch.destroy();
            for (batch.hits) |h| {
                try out.writer.writeAll(h.shown);
                if (h.tab != 0) try out.writer.print("({d})", .{h.tab});
                if (h.place) |p| try out.writer.print(":{d} {s}", .{ p.line + 1, p.snippet });
                try out.writer.writeAll("\n");
            }
            for (batch.tags) |t| try out.writer.print("{s} {d}\n", .{ t.name, t.files });
            if (!batch.last) continue;
            last.* = batch.*;
            last.hits = &.{};
            last.tags = &.{};
            return out.toOwnedSlice();
        }
        return error.NoAnswer;
    }

    fn expect(b: *Bench, what: Search.What, words: []const u8, want: []const u8) !Search.Batch {
        var last: Search.Batch = undefined;
        const got = try b.ask(what, words, &last);
        defer gpa.free(got);
        try testing.expectEqualStrings(want, got);
        return last;
    }
};

const notes = [_][2][]const u8{
    .{ "journal/binsar.md", "# Into the pines\n\n12 Oct 2026  \u{b7}  #travel #journal\n\nthe first light had caught\nmore light here\n" },
    .{ "journal/first-light.md", "# First light\n\n#travel #film\n\nFirst bus out of Almora.\n" },
    .{ "ideas/darkroom.md", "\xEF\xBB\xBF# Darkroom\r\n\r\n#film\r\n\r\n- [ ] Find a red bulb\r\n" },
    .{ "light.txt", "nothing\n" },
    .{ "reading.md", "`#film` and #films, not C#film\n" },
};

test "names first, then every place in the texts, in the order of the folder" {
    var b: Bench = undefined;
    try b.init(&notes);
    defer b.deinit();
    try b.open(&.{});
    _ = try b.expect(.text, "light",
        \\light.txt
        \\journal/first-light.md:1 # First light
        \\journal/binsar.md:5 the first light had caught
        \\journal/binsar.md:6 more light here
        \\
    );
    // Any case; one row for a line; not across lines.
    _ = try b.expect(.text, "FIRST",
        \\journal/first-light.md:1 # First light
        \\journal/first-light.md:5 First bus out of Almora.
        \\journal/binsar.md:5 the first light had caught
        \\
    );
    _ = try b.expect(.text, "no such words", "");
    // The path, too.
    _ = try b.expect(.text, "ideas/", "ideas/darkroom.md\n");
    _ = try b.expect(.text, "bulb", "ideas/darkroom.md:5 - [ ] Find a red bulb\n");
    // Nothing asked: every file.
    const all = try b.expect(.text, "", "ideas/darkroom.md\njournal/binsar.md\njournal/first-light.md\nlight.txt\nreading.md\n");
    try testing.expect(!all.skipped.any() and !all.more);
}

test "names by their words in any order, with or without accents; mistakes only when there is nothing else" {
    var b: Bench = undefined;
    try b.init(&.{
        .{ "travel/Trip to Lisbon.md", "tram 28\n" },
        .{ "travel/Lisbon.md", "a trip in May\n" },
        .{ "travel/École de surf.md", "boards\n" },
        .{ "Cooking.md", "for the Lisbon trip: cod\n" },
        .{ "code/cpp.md", "I like C++ and C#\n" },
        .{ "todo/São Paulo, 2026.txt", "- [ ] visa\n" },
    });
    defer b.deinit();
    try b.open(&.{});
    // The name before the text that has the words as they stand.
    _ = try b.expect(.text, "lisbon trip", "travel/Trip to Lisbon.md\nCooking.md:1 for the Lisbon trip: cod\n");
    _ = try b.expect(.text, "LISBON  to", "travel/Trip to Lisbon.md\n");
    // The name as it was typed is still first; a folder is a word like any other.
    _ = try b.expect(.text, "lisbon", "travel/Lisbon.md\ntravel/Trip to Lisbon.md\nCooking.md:1 for the Lisbon trip: cod\n");
    _ = try b.expect(.text, "lisbon travel", "travel/Lisbon.md\ntravel/Trip to Lisbon.md\n");
    _ = try b.expect(.text, "ecole", "travel/École de surf.md\n");
    _ = try b.expect(.text, "surf école", "travel/École de surf.md\n");
    _ = try b.expect(.text, "2026 sao paulo", "todo/São Paulo, 2026.txt\n");
    // Mistakes in a name, and not when some text has the words.
    _ = try b.expect(.text, "lisbno trip", "travel/Trip to Lisbon.md\n");
    _ = try b.expect(.text, "cokking", "Cooking.md\n");
    _ = try b.expect(.text, "cod", "code/cpp.md\nCooking.md:1 for the Lisbon trip: cod\n");
    _ = try b.expect(.text, "board", "travel/École de surf.md:1 boards\n");
    _ = try b.expect(.text, "lisbon porto", "");
    // Signs are for the texts: these don't list every name with a C, or every name.
    _ = try b.expect(.text, "C#", "code/cpp.md:1 I like C++ and C#\n");
    _ = try b.expect(.text, "- [ ]", "todo/São Paulo, 2026.txt:1 - [ ] visa\n");
    _ = try b.expect(.text, "[x]", "");
}

test "a tag: itself first, then longer ones, then the letters elsewhere" {
    var b: Bench = undefined;
    try b.init(&notes);
    defer b.deinit();
    try b.open(&.{});
    _ = try b.expect(.text, "#film",
        \\ideas/darkroom.md:3 #film
        \\journal/first-light.md:3 #travel #film
        \\reading.md:1 `#film` and #films, not C#film
        \\reading.md:1 `#film` and #films, not C#film
        \\reading.md:1 `#film` and #films, not C#film
        \\
    );
    _ = try b.expect(.text, "#JOURNAL", "journal/binsar.md:3 12 Oct 2026  \u{b7}  #travel #journal\n");
    // A heading is found as text.
    _ = try b.expect(.text, "# first", "journal/first-light.md:1 # First light\n");
    _ = try b.expect(.tags, "", "#film 2\n#travel 2\n#films 1\n#journal 1\n");
    _ = try b.expect(.tags, "fil", "#film 2\n#films 1\n");
    _ = try b.expect(.tags, "#films", "#films 1\n");
    _ = try b.expect(.tags, "vel", "#travel 2\n");
}

test "unsaved text is searched in place of the file's, and once" {
    var b: Bench = undefined;
    try b.init(&notes);
    defer b.deinit();
    try b.tmp.dir.createDirPath(io, "../elsewhere-of-the-search-test");
    defer b.tmp.dir.deleteTree(io, "../elsewhere-of-the-search-test") catch {};
    try b.tmp.dir.writeFile(io, .{ .sub_path = "../elsewhere-of-the-search-test/far.md", .data = "a light far away\n" });
    const far = try std.fs.path.join(gpa, &.{ std.fs.path.dirname(b.root).?, "elsewhere-of-the-search-test/far.md" });
    defer gpa.free(far);
    try b.open(&.{
        .{ .tab = 3, .full = "journal/binsar.md", .shown = "journal/binsar.md", .kind = .markdown, .text = "one light\n" },
        .{ .tab = 4, .full = "", .shown = "untitled", .kind = .markdown, .text = "light #new\n" },
        .{ .tab = 5, .full = "new.md", .shown = "new.md", .kind = .markdown, .text = "a new light\n" },
        .{ .tab = 6, .full = far, .shown = "~/far.md", .kind = .markdown, .text = null },
    });
    _ = try b.expect(.text, "light",
        \\light.txt
        \\journal/first-light.md:1 # First light
        \\untitled(4):1 light #new
        \\~/far.md:1 a light far away
        \\journal/binsar.md(3):1 one light
        \\new.md(5):1 a new light
        \\
    );
    _ = try b.expect(.tags, "", "#film 2\n#films 1\n#new 1\n#travel 1\n");
}

test "hidden folders, links to folders and what isn't text are left out, and counted" {
    var b: Bench = undefined;
    try b.init(&.{
        .{ ".git/light.md", "light" },
        .{ ".hidden.md", "light" },
        .{ "a/one.md", "light" },
        .{ "picture.png", "light" },
        .{ "bin.md", "light\x00" },
        .{ "latin.txt", "light \xe9" },
        .{ "shut/two.md", "light" },
        .{ "secret.md", "light" },
    });
    defer b.deinit();
    try b.tmp.dir.symLink(io, "a", "again", .{});
    try b.tmp.dir.symLink(io, "..", "a/loop", .{});
    try b.tmp.dir.symLink(io, "a/one.md", "link.md", .{});
    try b.tmp.dir.symLink(io, "nowhere", "broken.md", .{});
    const root = std.os.linux.geteuid() == 0;
    if (!root) {
        try b.tmp.dir.setFilePermissions(io, "secret.md", .fromMode(0), .{});
        try b.tmp.dir.setFilePermissions(io, "shut", .fromMode(0), .{});
    }
    defer if (!root) b.tmp.dir.setFilePermissions(io, "shut", .fromMode(0o755), .{}) catch {};
    try b.open(&.{});
    if (root) return;
    for (0..2) |_| {
        const last = try b.expect(.text, "light", "a/one.md:1 light\nlink.md:1 light\n");
        try testing.expectEqual(Search.Skipped{ .unreadable = 2, .not_text = 2, .links = 2 }, last.skipped);
    }
}

test "a long line shows the words around the match, and signs that aren't text show as blanks" {
    var b: Bench = undefined;
    try b.init(&.{});
    defer b.deinit();
    const long = times("\u{e9}", 5000);
    const text = try std.fmt.allocPrint(gpa, "{s} some words before the needle\tand\x01after {s}\n", .{ long, long });
    defer gpa.free(text);
    try b.write("a.md", text);
    try b.open(&.{});
    var last: Search.Batch = undefined;
    const got = try b.ask(.text, "needle", &last);
    defer gpa.free(got);
    try testing.expect(std.mem.startsWith(u8, got, "a.md:1 \u{2026}some words before the needle and after \u{e9}\u{e9}"));
    try testing.expect(std.unicode.utf8ValidateSlice(got));
    try testing.expect(got.len < 260);
}

test "a search ends at its limits and says so" {
    var b: Bench = undefined;
    try b.init(&.{});
    defer b.deinit();
    try b.write("a.md", times("x\n", 60));
    var buf: [30]u8 = undefined;
    for (0..70) |i| try b.write(try std.fmt.bufPrint(&buf, "b{d}.md", .{i}), times("x\n", 30));
    try b.open(&.{});
    var last: Search.Batch = undefined;
    const got = try b.ask(.text, "x", &last);
    defer gpa.free(got);
    try testing.expectEqual(Search.most_hits, std.mem.countScalar(u8, got, '\n'));
    try testing.expect(last.more and last.more_in_file);
}

test "asking again and again while it searches: only the last question is answered, and nothing leaks" {
    var b: Bench = undefined;
    try b.init(&notes);
    defer b.deinit();
    var buf: [40]u8 = undefined;
    for (0..200) |i| try b.write(try std.fmt.bufPrint(&buf, "many/{d}.md", .{i}), times("the light #tag\n", 40));
    var prng: std.Random.DefaultPrng = .init(3);
    const r = prng.random();
    for (0..300) |_| {
        switch (r.uintLessThan(u8, 12)) {
            0 => try b.open(&.{}),
            1 => b.search.close(),
            else => {},
        }
        const words = ([_][]const u8{ "", "l", "light", "#tag", "#", "zz" })[r.uintLessThan(usize, 6)];
        const n = try b.search.ask(if (r.boolean()) .text else .tags, words);
        if (r.uintLessThan(u8, 3) == 0) sys.sleepNs(r.uintLessThan(u64, 3 * std.time.ns_per_ms));
        if (b.search.take(n)) |batch| batch.destroy();
    }
    try b.open(&.{});
    _ = try b.expect(.text, "bulb", "ideas/darkroom.md:5 - [ ] Find a red bulb\n");
}

test "without a folder only the open texts are searched" {
    var s: Search = .init(gpa);
    defer s.deinit();
    const space: *Search.Space = try .create(gpa);
    const a = space.arena.allocator();
    space.open = try a.dupe(Search.Space.Open, &.{.{ .tab = 1, .full = "", .shown = "untitled", .kind = entries.Kind.markdown, .text = "words" }});
    try s.open(space);
    const n = try s.ask(.text, "word");
    while (true) if (s.take(n)) |batch| {
        defer batch.destroy();
        if (batch.hits.len > 0) try testing.expectEqualStrings("words", batch.hits[0].place.?.snippet);
        if (batch.last) break;
    };
}
