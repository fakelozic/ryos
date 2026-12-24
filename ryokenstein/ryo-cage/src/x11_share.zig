//! Copy and paste between X11 apps and all others.
//!
//! In X11 whoever copied owns a "selection". Others ask the owner for it: for the list of kinds first
//! (`TARGETS`), then for one of them. The answer is put into a property of the one who asks, and what is
//! too large comes in parts, each when the one before was taken away (`INCR`).
//!
//! What a Wayland app copied we own towards the X11 server, and what an X11 app copied is a `Source` like
//! any other towards the rest. The marked text is the same once more under another name.
//!
//! An X11 app can only ask, and only what it copies counts, while an X11 window has the keyboard. So what
//! is copied in one Wayland app and pasted in another is seen by none of them.
//!
//! Nothing here waits for an app: each copy on its way has a pipe and a time after which it is given up.

const std = @import("std");
const zui = @import("zui");
const sys = zui.os.sys;
const linux = std.os.linux;
const Allocator = std.mem.Allocator;
const x11 = @import("x11.zig");
const op = x11.op;
const ev = x11.ev;
const Bytes = x11.Bytes;
const Property = x11.Property;
const share = @import("share.zig");
const Source = share.Source;
const Kind = share.Kind;
const Manager = @import("x11_wm.zig").Manager;
const Conn = @import("x11_wm.zig").Conn;

/// The longest part that is handed over at once.
const part = 1 << 16;
/// The most copies on their way in each direction.
const most_moves = 16;
/// The most kinds of data of one copy that are looked at.
const most_kinds = 64;
/// One that doesn't move for so long is given up, in milliseconds.
const patience = 10_000;

const utf8_text = "text/plain;charset=utf-8";
const plain_text = "text/plain";

/// A kind of data, and its name in X11.
const Pair = struct { name: []u8, atom: u32 };

const Half = struct {
    /// What an X11 app copied. We hold a reference.
    theirs: ?*Source = null,
    /// Who has it in X11, if that isn't us.
    owner: u32 = 0,
    /// Counts the owners, so that late answers are told from new ones.
    turn: u32 = 0,
    /// Its kinds are being found out: so many answers are missing.
    missing: usize = 0,
    /// The names the X11 owner has for them.
    kinds: std.ArrayList(Pair) = .empty,

    /// What was copied before the X11 owner came, until we know what that one has. We hold a reference.
    before: ?*Source = null,

    /// What we own in X11 for a Wayland app. We hold a reference.
    ours: ?*Source = null,
    /// Its kinds, with their names in X11. Not all are known at first: 0.
    offered: std.ArrayList(u32) = .empty,
    unknown: usize = 0,
    /// Apps that asked for the list before it was known.
    early: std.ArrayList(Request) = .empty,
    /// When we got it, in the server's time.
    since: u32 = 0,

    fn add(h: *Half, gpa: Allocator, name: []const u8, atom: u32) Allocator.Error!void {
        for (h.kinds.items) |k| if (std.mem.eql(u8, k.name, name)) return;
        const copy = try gpa.dupe(u8, name);
        errdefer gpa.free(copy);
        try h.kinds.append(gpa, .{ .name = copy, .atom = atom });
    }

    fn setBefore(h: *Half, to: ?*Source) void {
        if (to) |it| it.refs += 1;
        if (h.before) |it| it.unref();
        h.before = to;
    }

    fn clearKinds(h: *Half, gpa: Allocator) void {
        for (h.kinds.items) |k| gpa.free(k.name);
        h.kinds.clearRetainingCapacity();
    }
};

/// An X11 app asks for something.
const Request = struct { time: u32, window: u32, selection: u32, target: u32, property: u32 };

/// From an X11 app into a pipe.
const In = struct {
    /// A window of ours, only for this.
    window: u32,
    which: Kind,
    fd: sys.fd_t,
    until: u32,
    /// It comes in parts.
    parts: bool = false,
    /// What the pipe hasn't taken yet.
    rest: std.ArrayList(u8) = .empty,
    /// Bytes of the property that were taken, and whether there are more.
    offset: u32 = 0,
    more: bool = false,
    /// Nothing comes after `rest`.
    last: bool = false,
    asked: bool = false,
};

/// From a pipe to an X11 app.
const Out = struct {
    to: Request,
    kind: u32,
    fd: sys.fd_t,
    until: u32,
    parts: bool = false,
    /// The app took the last part away.
    taken: bool = true,
    /// The pipe has ended.
    ended: bool = false,
    /// It wants the letters of long ago.
    latin: bool = false,
    rest: std.ArrayList(u8) = .empty,

    /// Puts so many of its bytes where the app looks for them.
    fn put(it: *Out, c: *Conn, gpa: Allocator, count: usize) Allocator.Error!void {
        var n = count;
        if (!it.latin) c.setText(it.to.window, it.to.property, it.kind, it.rest.items[0..n]) else {
            // Only whole letters, but for one at the very end.
            while (n > 0 and n < it.rest.items.len and it.rest.items[n] & 0xc0 == 0x80) n -= 1;
            const old = try toLatin(gpa, it.rest.items[0..n]);
            defer gpa.free(old);
            c.setText(it.to.window, it.to.property, it.kind, old);
        }
        it.rest.replaceRangeAssumeCapacity(0, n, &.{});
    }
};

/// What it can't say becomes a question mark.
fn toLatin(gpa: Allocator, text: []const u8) Allocator.Error![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    var i: usize = 0;
    while (i < text.len) {
        const len = std.unicode.utf8ByteSequenceLength(text[i]) catch 0;
        defer i += @max(1, len);
        const letter: u21 = if (len > 0 and i + len <= text.len) std.unicode.utf8Decode(text[i..][0..len]) catch '?' else '?';
        try out.append(gpa, if (letter < 256) @intCast(letter) else '?');
    }
    return out.toOwnedSlice(gpa);
}

test "letters of long ago" {
    const gpa = std.testing.allocator;
    const out = try toLatin(gpa, "a\xc3\xa9\xe2\x82\xacz\xff\xc3");
    defer gpa.free(out);
    try std.testing.expectEqualStrings("a\xe9?z??", out);
}

pub const Share = struct {
    halves: [2]Half = .{ .{}, .{} },
    ins: std.ArrayList(In) = .empty,
    outs: std.ArrayList(Out) = .empty,
    /// Our window that owns what Wayland apps copied.
    window: u32 = 0,

    pub const Ask = union(enum) {
        /// The number of a kind of ours, or the name of a kind of theirs.
        number: struct { which: Kind, turn: u32, at: u32 },
        name: struct { which: Kind, turn: u32, atom: u32 },
        /// The list of kinds, and a part of a copy, in the property of this window.
        kinds: struct { which: Kind, turn: u32, window: u32 },
        data: u32,
    };

    pub fn deinit(s: *Share, m: *Manager) void {
        const gpa = m.server.gpa;
        for (&s.halves, 0..) |*h, i| {
            s.dropTheirs(m, @fromBackingInt(@intCast(i)));
            if (h.ours) |it| it.unref();
            h.setBefore(null);
            h.clearKinds(gpa);
            h.kinds.deinit(gpa);
            h.offered.deinit(gpa);
            h.early.deinit(gpa);
        }
        for (s.ins.items) |*it| {
            sys.close(it.fd);
            it.rest.deinit(gpa);
        }
        for (s.outs.items) |*it| {
            sys.close(it.fd);
            it.rest.deinit(gpa);
        }
        s.ins.deinit(gpa);
        s.outs.deinit(gpa);
    }

    fn half(s: *Share, which: Kind) *Half {
        return &s.halves[@backingInt(which)];
    }

    fn board(m: *Manager, which: Kind) *share.Clipboard {
        return if (which == .copied) &m.server.clipboard else &m.server.marked;
    }

    fn atomOf(m: *const Manager, which: Kind) u32 {
        return if (which == .copied) m.a(.CLIPBOARD) else x11.atom.primary;
    }

    fn whichOf(m: *const Manager, atom: u32) ?Kind {
        return if (atom == x11.atom.primary) .marked else if (atom == m.a(.CLIPBOARD)) .copied else null;
    }

    pub fn begin(s: *Share, m: *Manager) void {
        const c = &m.conn;
        s.window = c.newId();
        openWindow(m, s.window);
        const fixes = m.has(.XFIXES) orelse return;
        for (std.enums.values(Kind)) |k| c.request(fixes.code, 2, &.{ s.window, atomOf(m, k), 7 });
    }

    /// A window that nobody sees, whose properties we hear of.
    fn openWindow(m: *Manager, id: u32) void {
        m.conn.request(op.create_window, 0, &.{ id, m.conn.root, x11.two(-10, -10), x11.two(1, 1), x11.two(0, 2), 0, 1 << 9 | 1 << 11, 1, x11.mask.property });
    }

    // ── what X11 apps copy ───────────────────────────────────────────────────────────────────

    fn dropTheirs(s: *Share, m: *Manager, which: Kind) void {
        const h = s.half(which);
        h.setBefore(null);
        const it = h.theirs orelse return;
        h.theirs = null;
        board(m, which).gone(m.server, it);
        it.unref();
    }

    /// Somebody else owns it now.
    pub fn moved(s: *Share, m: *Manager, b: Bytes) Allocator.Error!void {
        const which = whichOf(m, b.word(12)) orelse return;
        const h = s.half(which);
        const owner = if (b.byte(1) == 0) b.word(8) else 0;
        if (owner == s.window) {
            h.since = b.word(20);
            h.owner = 0;
            return;
        }
        // Not ours any more.
        if (h.ours) |it| {
            it.unref();
            h.ours = null;
        }
        h.turn +%= 1;
        h.owner = owner;
        h.missing = 0;
        h.clearKinds(m.server.gpa);
        h.setBefore(null);
        if (owner == 0) return s.dropTheirs(m, which);
        // An app that nobody uses may not change what the person copied.
        if (m.keys_on == null) return s.dropTheirs(m, which);
        h.setBefore(board(m, which).source);
        const c = &m.conn;
        const window = c.newId();
        openWindow(m, window);
        h.missing = 1;
        c.request(op.convert_selection, 0, &.{ window, atomOf(m, which), m.a(.TARGETS), m.a(._RYO_CAGE_COPIED), b.word(20) });
        // It is ended with its answer (`heard`), or when it was too slow.
        s.ins.append(m.server.gpa, .{ .window = window, .which = which, .fd = -1, .until = m.server.time +% patience, .offset = h.turn }) catch return m.outOfMemory();
    }

    fn learnKinds(s: *Share, m: *Manager, which: Kind, q: Property) Allocator.Error!void {
        const h = s.half(which);
        h.missing = 1;
        for (0..@min(q.count(), most_kinds)) |i| {
            const atom = q.word(i).?;
            if (atom == m.a(.UTF8_STRING)) {
                try h.add(m.server.gpa, utf8_text, atom);
            } else if (atom == x11.atom.string) {
                try h.add(m.server.gpa, plain_text, atom);
            } else if (atom > 68 and atom != m.a(.TARGETS) and atom != m.a(.MULTIPLE) and atom != m.a(.TIMESTAMP) and atom != m.a(.TEXT)) {
                m.conn.request(op.get_atom_name, 0, &.{atom});
                m.conn.expect(.{ .share = .{ .name = .{ .which = which, .turn = h.turn, .atom = atom } } });
                h.missing += 1;
            }
        }
        try s.found(m, which);
    }

    /// One more answer about its kinds is there. With the last one others hear of the copy.
    fn found(s: *Share, m: *Manager, which: Kind) Allocator.Error!void {
        const h = s.half(which);
        h.missing -= 1;
        if (h.missing > 0) return;
        if (h.kinds.items.len == 0) return s.dropTheirs(m, which);
        const new: *Source = try .create(m.server.gpa, .{ .other = .{ .data = m, .ask = if (which == .copied) &askCopied else &askMarked, .cancel = if (which == .copied) &cancelCopied else &cancelMarked } }, which);
        errdefer new.unref();
        for (h.kinds.items) |k| try new.add(k.name);
        const old = h.theirs;
        h.theirs = null;
        board(m, which).set(m.server, new);
        if (old) |it| {
            it.from = .nobody;
            it.unref();
        }
        h.theirs = new;
    }

    fn cancelCopied(data: *anyopaque) void {
        cancelled(@ptrCast(@alignCast(data)), .copied);
    }

    fn cancelMarked(data: *anyopaque) void {
        cancelled(@ptrCast(@alignCast(data)), .marked);
    }

    fn cancelled(m: *Manager, which: Kind) void {
        const h = m.share.half(which);
        const it = h.theirs orelse return;
        h.theirs = null;
        it.from = .nobody;
        it.unref();
    }

    fn askCopied(data: *anyopaque, kind: []const u8, fd: sys.fd_t) void {
        fetch(@ptrCast(@alignCast(data)), .copied, kind, fd);
    }

    fn askMarked(data: *anyopaque, kind: []const u8, fd: sys.fd_t) void {
        fetch(@ptrCast(@alignCast(data)), .marked, kind, fd);
    }

    /// Asks the X11 app for it, and writes it into the pipe as it comes.
    fn fetch(m: *Manager, which: Kind, kind: []const u8, fd: sys.fd_t) void {
        const s = &m.share;
        const h = s.half(which);
        const c = &m.conn;
        const atom = for (h.kinds.items) |k| {
            if (std.mem.eql(u8, k.name, kind)) break k.atom;
        } else 0;
        if (atom == 0 or h.owner == 0 or c.ended or s.ins.items.len >= most_moves) return sys.close(fd);
        unblock(fd);
        const window = c.newId();
        s.ins.append(m.server.gpa, .{ .window = window, .which = which, .fd = fd, .until = m.server.time +% patience }) catch {
            sys.close(fd);
            return m.outOfMemory();
        };
        openWindow(m, window);
        c.request(op.convert_selection, 0, &.{ window, atomOf(m, which), atom, m.a(._RYO_CAGE_COPIED), 0 });
        // It is sent at the end of the turn.
        m.server.changed();
    }

    fn unblock(fd: sys.fd_t) void {
        const now = linux.fcntl(fd, linux.F.GETFL, 0);
        if (linux.errno(now) != .SUCCESS) return;
        _ = linux.fcntl(fd, linux.F.SETFL, now | @as(usize, @as(u32, @bitCast(linux.O{ .NONBLOCK = true }))));
    }

    fn inOf(s: *Share, window: u32) ?usize {
        for (s.ins.items, 0..) |it, i| if (it.window == window) return i;
        return null;
    }

    fn dropIn(s: *Share, m: *Manager, i: usize) void {
        var it = s.ins.swapRemove(i);
        if (it.fd >= 0) sys.close(it.fd);
        it.rest.deinit(m.server.gpa);
        m.conn.request(op.destroy_window, 0, &.{it.window});
    }

    /// The next part of a copy, if there is room for it.
    fn askData(m: *Manager, it: *In) void {
        if (it.asked or it.rest.items.len > 0 or it.last) return;
        it.asked = true;
        m.conn.request(op.get_property, 0, &.{ it.window, m.a(._RYO_CAGE_COPIED), 0, it.offset / 4, part });
        m.conn.expect(.{ .share = .{ .data = it.window } });
    }

    fn dataCame(s: *Share, m: *Manager, i: usize, q: Property) Allocator.Error!void {
        const it = &s.ins.items[i];
        it.asked = false;
        it.until = m.server.time +% patience;
        if (q.kind == m.a(.INCR)) {
            // The rest comes in parts. Taking this away says that we are ready.
            it.parts = true;
            return m.conn.dropProperty(it.window, m.a(._RYO_CAGE_COPIED));
        }
        if (q.format == 0 and !it.parts) return s.dropIn(m, i);
        try it.rest.appendSlice(m.server.gpa, q.bytes);
        it.more = q.more > 0;
        it.offset += @intCast(q.bytes.len);
        if (!it.more) {
            // A part without anything ends it.
            it.last = !it.parts or (it.offset == 0);
            it.offset = 0;
        }
        s.pour(m, i);
    }

    /// Writes what the pipe takes.
    fn pour(s: *Share, m: *Manager, i: usize) void {
        const it = &s.ins.items[i];
        while (it.rest.items.len > 0) {
            const n = sys.check(linux.write(it.fd, it.rest.items.ptr, it.rest.items.len)) catch |err| switch (err) {
                error.Interrupted => continue,
                error.WouldBlock => return,
                // Nobody wants it any more.
                else => return s.dropIn(m, i),
            };
            it.until = m.server.time +% patience;
            it.rest.replaceRangeAssumeCapacity(0, n, &.{});
        }
        if (it.last) return s.dropIn(m, i);
        if (it.more) return askData(m, it);
        // The next part may come.
        if (it.parts and !it.asked) m.conn.dropProperty(it.window, m.a(._RYO_CAGE_COPIED));
    }

    // ── what X11 apps paste ──────────────────────────────────────────────────────────────────

    /// Owns it for what a Wayland app copied, while somebody may ask.
    fn claim(s: *Share, m: *Manager, which: Kind) Allocator.Error!void {
        const h = s.half(which);
        const now = board(m, which).source;
        const c = &m.conn;
        if (h.before) |it| {
            // An X11 app has just copied something newer.
            if (now == it) return;
            h.setBefore(null);
        }
        if (now == null or now == h.theirs) {
            if (h.ours) |it| {
                it.unref();
                h.ours = null;
                if (now == null) c.request(op.set_selection_owner, 0, &.{ 0, atomOf(m, which), 0 });
            }
            return;
        }
        if (h.ours == now) return;
        if (h.ours) |it| it.unref();
        const it = now.?;
        it.refs += 1;
        h.ours = it;
        h.turn +%= 1;
        h.owner = 0;
        h.offered.clearRetainingCapacity();
        h.early.clearRetainingCapacity();
        h.unknown = 0;
        for (it.kinds.items, 0..) |name, i| {
            try h.offered.append(m.server.gpa, 0);
            if (name.len > 255) continue;
            c.askAtom(name, .{ .share = .{ .number = .{ .which = which, .turn = h.turn, .at = @intCast(i) } } });
            h.unknown += 1;
        }
        c.request(op.set_selection_owner, 0, &.{ s.window, atomOf(m, which), 0 });
    }

    /// Which of our kinds an X11 app means.
    fn kindFor(h: *const Half, m: *const Manager, target: u32) ?[]const u8 {
        const it = h.ours orelse return null;
        if (target == m.a(.UTF8_STRING) or target == m.a(.TEXT) or target == x11.atom.string) {
            for ([_][]const u8{ utf8_text, "text/plain;charset=UTF-8", "UTF8_STRING", plain_text, "TEXT", "STRING" }) |name| if (it.has(name)) return name;
            return null;
        }
        for (h.offered.items, it.kinds.items) |atom, name| if (atom == target and atom != 0) return name;
        return null;
    }

    /// The answer to an app that asked: it is there, or (0) it won't come.
    fn say(m: *Manager, r: Request, property: u32) void {
        m.conn.sendEvent(r.window, 0, .{ ev.selection, r.time, r.window, r.selection, r.target, property, 0, 0 });
    }

    fn asks(s: *Share, m: *Manager, r: Request) Allocator.Error!void {
        const gpa = m.server.gpa;
        const c = &m.conn;
        const which = whichOf(m, r.selection) orelse return say(m, r, 0);
        const h = s.half(which);
        const it = h.ours orelse return say(m, r, 0);
        if (m.keys_on == null) return say(m, r, 0);
        if (r.target == m.a(.TIMESTAMP)) {
            c.setProperty(r.window, r.property, 19, &.{h.since});
            return say(m, r, r.property);
        }
        if (h.unknown > 0) {
            if (h.early.items.len >= most_moves) return say(m, r, 0);
            return h.early.append(gpa, r);
        }
        if (r.target == m.a(.TARGETS)) {
            var list: [most_kinds + 8]u32 = undefined;
            var n: usize = 0;
            for ([_]u32{ m.a(.TARGETS), m.a(.TIMESTAMP) }) |atom| {
                list[n] = atom;
                n += 1;
            }
            if (kindFor(h, m, m.a(.UTF8_STRING)) != null) for ([_]u32{ m.a(.UTF8_STRING), m.a(.TEXT), x11.atom.string }) |atom| {
                list[n] = atom;
                n += 1;
            };
            for (h.offered.items) |atom| if (atom != 0 and n < list.len and std.mem.findScalar(u32, list[0..n], atom) == null) {
                list[n] = atom;
                n += 1;
            };
            c.setProperty(r.window, r.property, x11.atom.atom, list[0..n]);
            return say(m, r, r.property);
        }
        const kind = kindFor(h, m, r.target) orelse return say(m, r, 0);
        if (s.outs.items.len >= most_moves) return say(m, r, 0);
        var pipe: [2]sys.fd_t = undefined;
        _ = sys.check(linux.pipe2(&pipe, .{ .CLOEXEC = true })) catch return say(m, r, 0);
        unblock(pipe[0]);
        const text = r.target == m.a(.TEXT);
        s.outs.append(gpa, .{ .to = r, .kind = if (text) m.a(.UTF8_STRING) else r.target, .fd = pipe[0], .until = m.server.time +% patience, .latin = r.target == x11.atom.string }) catch |err| {
            for (pipe) |fd| sys.close(fd);
            return err;
        };
        it.ask(kind, pipe[1]);
    }

    fn dropOut(s: *Share, m: *Manager, i: usize) void {
        var it = s.outs.swapRemove(i);
        sys.close(it.fd);
        it.rest.deinit(m.server.gpa);
    }

    /// Reads what the Wayland app has written, and hands on what is due. True: that was all of it.
    fn carry(m: *Manager, it: *Out) Allocator.Error!bool {
        const gpa = m.server.gpa;
        const c = &m.conn;
        // One part ahead is enough: the pipe waits then, and with it the app.
        while (!it.ended and it.rest.items.len <= part) {
            try it.rest.ensureUnusedCapacity(gpa, part);
            const into = it.rest.unusedCapacitySlice();
            const n = sys.check(linux.read(it.fd, into.ptr, into.len)) catch |err| switch (err) {
                error.Interrupted => continue,
                error.WouldBlock => break,
                else => 0,
            };
            it.until = m.server.time +% patience;
            if (n == 0) it.ended = true;
            it.rest.items.len += n;
        }
        if (!it.parts) {
            if (it.ended and it.rest.items.len <= part) {
                try it.put(c, gpa, it.rest.items.len);
                say(m, it.to, it.to.property);
                return true;
            }
            if (it.rest.items.len <= part) return false;
            it.parts = true;
            it.taken = false;
            // We hear when it takes a part away. Of its windows that we manage we do already.
            const watched = if (m.windows.get(it.to.window)) |x| x.watched else false;
            if (!watched) c.request(op.change_attributes, 0, &.{ it.to.window, 1 << 11, x11.mask.property });
            c.setProperty(it.to.window, it.to.property, m.a(.INCR), &.{@intCast(it.rest.items.len)});
            say(m, it.to, it.to.property);
            return false;
        }
        if (!it.taken) return false;
        const n = @min(part, it.rest.items.len);
        if (!it.ended and (n == 0 or (it.latin and n == it.rest.items.len))) return false;
        it.taken = false;
        it.until = m.server.time +% patience;
        try it.put(c, gpa, n);
        return n == 0;
    }

    pub fn settle(s: *Share, m: *Manager) void {
        const gone = m.server.time;
        if (m.keys_on != null) for (std.enums.values(Kind)) |k| s.claim(m, k) catch return m.outOfMemory();
        var i = s.outs.items.len;
        while (i > 0) {
            i -= 1;
            const it = &s.outs.items[i];
            const over = carry(m, it) catch return m.outOfMemory();
            if (over) {
                s.dropOut(m, i);
            } else if (left(it.until, gone) == 0) {
                if (!it.parts) say(m, it.to, 0);
                s.dropOut(m, i);
            }
        }
        i = s.ins.items.len;
        while (i > 0) {
            i -= 1;
            const it = &s.ins.items[i];
            if (left(it.until, gone) == 0) {
                const h = s.half(it.which);
                // An app that has the selection and doesn't say what it is has nothing.
                if (it.fd < 0 and it.offset == h.turn) s.dropTheirs(m, it.which);
                s.dropIn(m, i);
            } else if (it.rest.items.len > 0) s.pour(m, i);
        }
    }

    pub fn due(s: *const Share, now: u32) ?u32 {
        var least: ?u32 = null;
        for (s.ins.items) |it| least = @min(least orelse patience, left(it.until, now));
        for (s.outs.items) |it| least = @min(least orelse patience, left(it.until, now));
        return least;
    }

    fn left(until: u32, now: u32) u32 {
        const n = until -% now;
        return if (n > 1 << 31) 0 else n;
    }

    /// Adds the pipes that are waited for.
    pub fn polls(s: *const Share, gpa: Allocator, fds: *std.ArrayList(linux.pollfd)) Allocator.Error!void {
        for (s.ins.items) |it| if (it.rest.items.len > 0) try fds.append(gpa, .{ .fd = it.fd, .events = linux.POLL.OUT, .revents = 0 });
        for (s.outs.items) |it| if (!it.ended and it.rest.items.len <= part) try fds.append(gpa, .{ .fd = it.fd, .events = linux.POLL.IN, .revents = 0 });
    }

    // ── what the X11 server says ─────────────────────────────────────────────────────────────

    pub fn answered(s: *Share, m: *Manager, what: Ask, b: ?Bytes) Allocator.Error!void {
        switch (what) {
            .number => |q| {
                const h = s.half(q.which);
                if (q.turn != h.turn or q.at >= h.offered.items.len) return;
                if (b) |it| h.offered.items[q.at] = it.word(8);
                h.unknown -= 1;
                if (h.unknown > 0) return;
                for (h.early.items) |r| try s.asks(m, r);
                h.early.clearRetainingCapacity();
            },
            .name => |q| {
                const h = s.half(q.which);
                if (q.turn != h.turn or h.missing == 0) return;
                if (b) |it| {
                    const name = it.all[32..][0..@min(it.half(8), it.all.len - 32)];
                    // Names without a slash are X11's own business.
                    if (std.mem.findScalar(u8, name, '/') != null and std.mem.findScalar(u8, name, 0) == null and std.unicode.utf8ValidateSlice(name)) try h.add(m.server.gpa, name, q.atom);
                }
                try s.found(m, q.which);
            },
            .kinds => |q| {
                const i = s.inOf(q.window) orelse return;
                s.dropIn(m, i);
                if (q.turn == s.half(q.which).turn) try s.learnKinds(m, q.which, if (b) |it| .of(it) else .{});
            },
            .data => |window| if (s.inOf(window)) |i| try s.dataCame(m, i, if (b) |it| .of(it) else .{}),
        }
    }

    /// A property changed. True: it was about a copy.
    pub fn changed(s: *Share, m: *Manager, b: Bytes) bool {
        const window = b.word(4);
        const deleted = b.byte(16) != 0;
        for (s.outs.items) |*it| if (it.parts and it.to.window == window and it.to.property == b.word(8)) {
            if (deleted) it.taken = true;
            return true;
        };
        const i = s.inOf(window) orelse return false;
        const it = &s.ins.items[i];
        if (!deleted and it.parts and b.word(8) == m.a(._RYO_CAGE_COPIED)) askData(m, it);
        return true;
    }

    pub fn heard(s: *Share, m: *Manager, b: Bytes) Allocator.Error!void {
        switch (b.kind()) {
            ev.selection => {
                const i = s.inOf(b.word(8)) orelse return;
                const it = &s.ins.items[i];
                if (b.word(20) == 0) {
                    const of_kinds = it.fd < 0 and it.offset == s.half(it.which).turn;
                    const which = it.which;
                    s.dropIn(m, i);
                    if (of_kinds) s.dropTheirs(m, which);
                    return;
                }
                if (it.fd >= 0) return askData(m, it);
                if (it.asked) return;
                it.asked = true;
                m.conn.askProperty(it.window, m.a(._RYO_CAGE_COPIED), most_kinds, true, .{ .share = .{ .kinds = .{ .which = it.which, .turn = it.offset, .window = it.window } } });
            },
            ev.selection_request => {
                var r: Request = .{ .time = b.word(4), .window = b.word(12), .selection = b.word(16), .target = b.word(20), .property = b.word(24) };
                // Very old apps leave it out.
                if (r.property == 0) r.property = r.target;
                try s.asks(m, r);
            },
            else => {},
        }
    }
};
