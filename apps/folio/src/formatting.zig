//! Bold, italic, code and tasks by keys, for Markdown: plain edits of the text, each one step to undo.

const std = @import("std");
const core = @import("core");
const App = @import("App.zig");
const format = @import("markdown/format.zig");
const inl = @import("markdown/inline.zig");

const Rewrite = core.Editor.Rewrite;

/// More lines than anyone makes bold at once.
const most_lines = 100_000;

pub fn toggle(a: *App, kind: format.Kind) void {
    if (!ready(a)) return;
    words(a, kind) catch return a.say(.err, "E342: OutOfMemory", .{});
    a.after(true);
}

pub fn toggleTask(a: *App) void {
    if (!ready(a)) return;
    tasks(a) catch return a.say(.err, "E342: OutOfMemory", .{});
    a.after(true);
}

fn ready(a: *App) bool {
    a.finishPaste();
    if (a.quit) return false;
    if (a.tab.reading) {
        a.say(.info, "Alt R goes back to writing", .{});
        return false;
    }
    if (a.tab.kind == .markdown) return true;
    a.say(.info, "{s} is plain text", .{a.tab.name});
    return false;
}

fn words(a: *App, kind: format.Kind) error{OutOfMemory}!void {
    const ed = &a.tab.ed;
    const d = &a.tab.doc;
    const sel = ed.hold();
    var parser: inl.Parser = .{};
    defer parser.deinit(a.gpa);
    var edits: std.ArrayList(format.Edit) = .empty;
    defer edits.deinit(a.gpa);
    const first = d.lineOf(if (sel) |s| s.start else ed.cursor);
    const last = if (sel) |s| d.lineOf(if (s.end > s.start) s.end - 1 else s.end) else first;
    if (last - first > most_lines) return a.say(.err, "That is too much text at once", .{});
    // Away again only when all of it is that already.
    var all = true;
    var any = false;
    for ([_]bool{ false, true }) |act| for (first..last + 1) |line| {
        const own = d.lineRange(line);
        const bytes = d.slice(own);
        const r = (if (sel) |s| format.wordsIn(bytes, s.start -| own.start, @min(s.end, own.end) -| own.start) else format.wordAt(bytes, ed.cursor - own.start)) orelse continue;
        any = true;
        const nodes = try parser.parse(a.gpa, bytes, null);
        if (!act) {
            if (!format.is(nodes, r, kind)) all = false;
        } else if (all) {
            try format.off(a.gpa, &edits, nodes, r, kind, own.start);
        } else if (!format.is(nodes, r, kind)) try format.on(a.gpa, &edits, bytes, nodes, r, kind, own.start);
    };
    if (!any) {
        if (sel != null or ed.mode != .insert) return a.say(.info, "Put the cursor on a word, or select some", .{});
        // Between the signs, for what is typed next.
        const signs: []const u8 = switch (kind) {
            .bold => "****",
            .italic => "**",
            .code => "``",
        };
        const at = ed.cursor;
        try carryOut(a, &.{.{ .start = at, .end = at, .with = signs }});
        ed.place(at + signs.len / 2);
        return;
    }
    try carryOut(a, edits.items);
}

fn tasks(a: *App) error{OutOfMemory}!void {
    const ed = &a.tab.ed;
    const d = &a.tab.doc;
    const sel = ed.hold();
    var edits: std.ArrayList(format.Edit) = .empty;
    defer edits.deinit(a.gpa);
    const first = d.lineOf(if (sel) |s| s.start else ed.cursor);
    const last = if (sel) |s| d.lineOf(if (s.end > s.start) s.end - 1 else s.end) else first;
    if (last - first > most_lines) return a.say(.err, "That is too much text at once", .{});
    // Something new is open; what is all open gets done, and the other way round.
    var open = false;
    var none = false;
    for (first..last + 1) |line| {
        const bytes = d.slice(d.lineRange(line));
        if (first != last and std.mem.trim(u8, bytes, " \t").len == 0) continue;
        switch (format.taskOf(bytes)) {
            .none => none = true,
            .open => open = true,
            .done => {},
        }
    }
    for (first..last + 1) |line| {
        const own = d.lineRange(line);
        const bytes = d.slice(own);
        if (first != last and std.mem.trim(u8, bytes, " \t").len == 0) continue;
        if (none and format.taskOf(bytes) != .none) continue;
        try edits.append(a.gpa, format.task(bytes, open and !none, own.start));
    }
    try carryOut(a, edits.items);
}

fn carryOut(a: *App, edits: []const format.Edit) error{OutOfMemory}!void {
    const mine = try a.gpa.alloc(Rewrite, edits.len);
    defer a.gpa.free(mine);
    for (edits, mine) |e, *m| m.* = .{ .start = e.start, .end = e.end, .with = e.with };
    a.tab.ed.rewrite(mine) catch return error.OutOfMemory;
}
