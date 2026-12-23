//! Reading a file instead of writing it: going there and back, the keys while there, and where links
//! lead. `view/Reader.zig` shows it. A tab that is read stays so until the person goes back to writing.

const std = @import("std");
const zui = @import("zui");
const core = @import("core");
const App = @import("App.zig");
const Reader = @import("view/Reader.zig");
const Tab = @import("Tab.zig");
const entries = @import("workspace/entries.zig");
const escape = @import("workspace/escape.zig");
const files = @import("files.zig");

const sys = zui.os.sys;

/// Between reading and writing the file in front.
pub fn toggle(a: *App) void {
    if (a.tab.reading) leave(a) else enter(a);
}

/// Shows the file in front to be read, at the passage the writing view shows.
pub fn enter(a: *App) void {
    if (!a.finishPaste()) return;
    const t = a.tab;
    if (t.reading) return;
    // What is half typed doesn't wait there.
    for (0..3) |_| {
        if (t.ed.idle()) break;
        _ = t.ed.input(.named(.escape)) catch break;
    }
    a.after(false);
    const at = a.view.passage(&t.doc, t.ed.cursor);
    t.reading = true;
    a.drag = null;
    a.link = null;
    sync(a);
    if (at) |p| a.reader.show(.{ .at = p.at, .y = p.y }) else _ = a.reader.scrollTo(false);
    a.reader.moved = false;
    a.changed = true;
}

/// Back to writing, at the passage that was read. When nothing was scrolled or clicked, everything is as it was
/// left.
pub fn leave(a: *App) void {
    const t = a.tab;
    if (!t.reading) return;
    sync(a);
    const r = &a.reader;
    const v = &a.view;
    const d = &t.doc;
    const at = r.place();
    const clicked = r.clicked;
    const moved = r.moved;
    t.reading = false;
    t.read_at = null;
    t.read_moved = false;
    a.drag = null;
    a.link = null;
    if (moved) {
        v.showAt(d, if (at) |p| .{ .at = d.floorBoundary(@min(p.at, d.len())), .y = p.y } else null);
        // The cursor comes along: to what was clicked, else to the first line there unless it is in view.
        const click = if (clicked) |c| d.floorBoundary(@min(c, d.len())) else null;
        if (click != null and v.rowTop(d, click.?) != null) {
            t.ed.place(click.?);
        } else if (v.rowTop(d, t.ed.cursor) == null) {
            t.ed.place(if (at) |p| firstWhole(a, d.floorBoundary(@min(p.at, d.len()))) else 0);
        }
    }
    // A big file's parts aren't kept for nothing.
    if (d.len() > 1 << 20) r.close();
    a.after(false);
}

/// `at`, or the row below when that one isn't all in view.
fn firstWhole(a: *App, at: usize) usize {
    const d = &a.tab.doc;
    if (a.view.rowTop(d, at) != null) return at;
    var x: ?f32 = 0;
    return a.view.rowMove(d, at, 1, &x);
}

/// Gets the reader ready for the file in front.
pub fn sync(a: *App) void {
    const t = a.tab;
    const again = a.reader.tab != t.id;
    a.reader.sync(&a.view, &t.doc, t.id, t.kind == .markdown);
    if (!again) return;
    a.reader.moved = t.read_moved;
    if (t.read_at) |p| a.reader.show(p);
}

/// Another tab comes in front: this one's place is kept.
pub fn pause(a: *App) void {
    const t = a.tab;
    if (!t.reading) return;
    sync(a);
    t.read_at = a.reader.place();
    t.read_moved = a.reader.moved;
    a.link = null;
}

// ── Keys ──

/// How far an arrow key goes, as in browsers.
const arrow = 40;

/// A key or text while the file in front is read.
pub fn input(a: *App, in: core.Input) void {
    sync(a);
    const r = &a.reader;
    const page = @max(r.area_h - 2 * a.view.m.doc * 1.8, 40);
    switch (in) {
        .text => |words| {
            for (words) |c| switch (c) {
                ' ', 'f' => _ = r.scrollBy(page),
                'b' => _ = r.scrollBy(-page),
                'j' => _ = r.scrollBy(arrow),
                'k' => _ = r.scrollBy(-arrow),
                'd' => _ = r.scrollBy(page / 2),
                'u' => _ = r.scrollBy(-page / 2),
                'g' => _ = r.scrollTo(false),
                'G' => _ = r.scrollTo(true),
                'y' => copy(a),
                else => return a.say(.info, "Alt R goes back to writing", .{}),
            };
        },
        .key => |k| {
            const ctrl = k.mods.ctrl and !k.mods.alt and !k.mods.super;
            const plain = !k.mods.ctrl and !k.mods.alt and !k.mods.super;
            if (k.named) |n| switch (n) {
                .up => _ = r.scrollBy(-arrow),
                .down => _ = r.scrollBy(arrow),
                .page_up => _ = r.scrollBy(-page),
                .page_down => _ = r.scrollBy(page),
                .home => _ = r.scrollTo(false),
                .end => _ = r.scrollTo(true),
                .tab => if (plain) r.stepLink(k.mods.shift),
                .enter => if (plain) if (r.focus) |f| return open(a, f),
                // One press does one thing.
                .escape => if (r.selection() != null or r.focus != null) {
                    r.marked = null;
                    r.focus = null;
                } else return leave(a),
                else => {},
            } else if (ctrl) switch (k.char) {
                'c' => copy(a),
                'a' => r.markAll(),
                's' => files.saveCommand(a, false, false, null),
                'd' => _ = r.scrollBy(page / 2),
                'u' => _ = r.scrollBy(-page / 2),
                'f' => _ = r.scrollBy(page),
                else => {},
            };
        },
    }
    a.changed = true;
}

fn copy(a: *App) void {
    const words = a.reader.copy() catch return a.say(.err, "Nothing was copied: there isn't enough memory", .{});
    const mine = words orelse return;
    defer a.gpa.free(mine);
    copyWords(a, mine);
}

fn copyWords(a: *App, words: []const u8) void {
    const c = a.clip orelse return;
    c.copy(c.ctx, words) catch |err| return a.say(.err, "The text couldn't be copied for other apps ({s})", .{@errorName(err)});
}

// ── The pointer ──

pub fn press(a: *App, x: f32, y: f32, how: App.How) void {
    sync(a);
    const r = &a.reader;
    a.link = if (how.count <= 1 and !how.shift) r.linkAt(&a.view, x, y) else null;
    r.press(r.hit(&a.view, x, y), how.count, how.shift);
    a.drag = .{ .x = x, .y = y };
    a.changed = true;
}

/// The pointer moved with the button down.
pub fn drag(a: *App, x: f32, y: f32) void {
    sync(a);
    if (a.reader.dragTo(a.reader.hit(&a.view, x, y))) a.changed = true;
}

/// The button came up at (`x`, `y`): on the link it went down on, and nothing was marked, that opens.
pub fn release(a: *App, x: f32, y: f32) void {
    const pressed = a.link orelse return;
    a.link = null;
    if (a.quit or a.over != .none or !a.tab.reading) return;
    sync(a);
    if (a.reader.selection() != null) return;
    const at = a.reader.linkAt(&a.view, x, y) orelse return;
    if (std.meta.eql(at, pressed)) open(a, at);
}

// ── Links ──

/// Where a link that has to be asked about goes. Both owned by the app.
pub const Asked = struct {
    /// To a page or a mailbox: another program opens it. Otherwise a file.
    web: bool,
    /// The address, or the file from the root.
    to: []u8,
    /// Of a file: the heading.
    heading: []u8,

    pub fn deinit(l: *Asked, gpa: std.mem.Allocator) void {
        gpa.free(l.to);
        gpa.free(l.heading);
        l.* = undefined;
    }
};

fn open(a: *App, ref: Reader.LinkRef) void {
    // The reader's own copy goes when it shows something else.
    const to = a.gpa.dupe(u8, a.reader.linkTo(ref)) catch return noMemory(a);
    defer a.gpa.free(to);
    follow(a, to) catch noMemory(a);
}

fn noMemory(a: *App) void {
    a.say(.err, "E342: Out of memory", .{});
}

/// Goes where a link says. A page is only opened, and a file outside the folder only shown, once the person
/// agreed.
pub fn follow(a: *App, to: []const u8) error{OutOfMemory}!void {
    if (schemeOf(to)) |scheme| {
        for ([_][]const u8{ "http", "https", "mailto" }) |s| {
            if (!std.ascii.eqlIgnoreCase(scheme, s)) continue;
            // A line break or the like in it could show something else than it opens.
            for (to) |c| if (c <= ' ' or c == 0x7f) return a.say(.err, "That link isn't a proper address", .{});
            return ask(a, .{ .web = true, .to = try a.gpa.dupe(u8, to), .heading = &.{} });
        }
        return a.say(.err, "folio doesn't open {s}: links", .{scheme[0..@min(scheme.len, 20)]});
    }
    const hash = std.mem.findScalar(u8, to, '#');
    const heading = try decode(a.gpa, if (hash) |h| to[h + 1 ..] else "");
    var mine: ?[]u8 = heading;
    defer if (mine) |m| a.gpa.free(m);
    const path = try decode(a.gpa, to[0 .. hash orelse to.len]);
    defer a.gpa.free(path);
    if (path.len == 0) {
        if (!a.reader.toHeading(heading)) a.say(.err, "There is no heading for this link", .{});
        a.changed = true;
        return;
    }
    if (std.mem.findScalar(u8, path, 0) != null) return a.say(.err, "That link isn't a proper address", .{});
    var buf: [4100]u8 = undefined;
    const folder = std.fs.path.dirname(a.tab.full) orelse if (a.tree) |*tree| tree.root else return a.say(.err, "Save this note first: its links start at its folder", .{});
    const full = try std.fs.path.resolvePosix(a.gpa, &.{ folder, path });
    defer a.gpa.free(full);
    const name = a.shortPath(full, &buf);
    const p = sys.Path.from(full) catch return a.say(.err, "That link isn't a proper address", .{});
    const st = sys.stat(p.z(), true) catch return a.say(.err, "There is no file {s}", .{name});
    if (st.kind == .directory) return a.say(.info, "{s} is a folder", .{name});
    if (entries.kindOf(full) == null) return a.say(.info, "folio opens .md, .markdown and .txt files, not {s}", .{std.fs.path.basename(full)});
    const inside = if (a.tree) |*tree| tree.inside(full) != null else std.mem.eql(u8, std.fs.path.dirname(full) orelse "", folder);
    if (!inside) {
        const file = try a.gpa.dupe(u8, full);
        mine = null;
        return ask(a, .{ .web = false, .to = file, .heading = heading });
    }
    show(a, full, heading);
}

fn ask(a: *App, link: Asked) void {
    if (a.asked_link) |*old| old.deinit(a.gpa);
    a.asked_link = link;
    a.askQuestion(.link);
}

/// Opens a file to be read, at a heading of it.
fn show(a: *App, full: []const u8, heading: []const u8) void {
    if (!a.openFile(full)) return;
    enter(a);
    if (heading.len == 0) return;
    sync(a);
    if (!a.reader.toHeading(heading)) a.say(.info, "There is no heading for this link", .{});
    a.changed = true;
}

/// The answer to whether a link may open.
pub fn answered(a: *App, choice: App.Choice) void {
    var link = a.asked_link orelse return;
    a.asked_link = null;
    defer link.deinit(a.gpa);
    switch (choice) {
        .yes => if (link.web) {
            const f = a.open_fn orelse return;
            f(a.env, link.to) catch |err| a.say(.err, "No program opened the link ({s})", .{@errorName(err)});
        } else show(a, link.to, link.heading),
        .no => copyWords(a, link.to),
        .cancel => {},
    }
}

/// Opens an address with the program the desktop has for it. It isn't waited for: `setsid -f` leaves at once.
/// zui starts it without the signals folio blocks for itself: a browser that had them blocked couldn't be stopped.
pub fn openAddress(env: sys.Environ, address: []const u8) anyerror!void {
    const spawn = zui.os.spawn;
    const setsid = spawn.onPath(env, "setsid") orelse return error.NoSetsid;
    const opener = spawn.onPath(env, "xdg-open") orelse return error.NoXdgOpen;
    var buf: [8192]u8 = undefined;
    const to = std.fmt.bufPrintSentinel(&buf, "{s}", .{address}, 0) catch return error.TooLong;
    const pid = try spawn.spawn(setsid.z(), &.{ "setsid", "-f", opener.z(), to }, .{ .environ = env });
    if (!(try spawn.wait(pid)).success()) return error.NotStarted;
}

/// "https" of "https://…". Null for a file.
fn schemeOf(to: []const u8) ?[]const u8 {
    for (to, 0..) |c, i| switch (c) {
        ':' => return if (i > 1) to[0..i] else null,
        'a'...'z', 'A'...'Z' => {},
        '0'...'9', '+', '-', '.' => if (i == 0) return null,
        else => return null,
    };
    return null;
}

/// `%20` and the like as the characters they stand for.
fn decode(gpa: std.mem.Allocator, s: []const u8) error{OutOfMemory}![]u8 {
    const out = try gpa.dupe(u8, s);
    var n: usize = 0;
    var i: usize = 0;
    while (i < s.len) : (n += 1) {
        out[n] = s[i];
        i += 1;
        if (out[n] == '%' and i + 1 < s.len) if (std.fmt.parseInt(u8, s[i..][0..2], 16)) |c| {
            if (std.ascii.isHex(s[i]) and std.ascii.isHex(s[i + 1])) {
                out[n] = c;
                i += 2;
            }
        } else |_| {};
    }
    return gpa.realloc(out, n) catch out: {
        // It can't shrink: then it stays as long, filled up with nothing that counts.
        gpa.free(out);
        break :out error.OutOfMemory;
    };
}

test "schemes and escapes in links" {
    try std.testing.expectEqualStrings("https", schemeOf("https://a.b").?);
    for ([_][]const u8{ "a.md", "x/y:z.md", "c:x", "", ":", "1a:b" }) |s| try std.testing.expect(schemeOf(s) == null);
    const gpa = std.testing.allocator;
    for ([_][2][]const u8{ .{ "a%20b.md", "a b.md" }, .{ "%C3%A9", "\u{e9}" }, .{ "100%", "100%" }, .{ "%zz%4", "%zz%4" }, .{ "%+1", "%+1" } }) |c| {
        const got = try decode(gpa, c[0]);
        defer gpa.free(got);
        try std.testing.expectEqualStrings(c[1], got);
    }
}
