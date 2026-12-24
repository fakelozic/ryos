//! The clipboard's own thread. All that can take long happens here: reading what an app copied, looking at
//! pictures, the disk, and handing out what is asked for. The other apps are at the far ends of the pipes,
//! and any of them may be slow, stop or end in the middle, so nothing here waits for one alone.

const std = @import("std");
const zui = @import("zui");
const file = @import("clip_file.zig");
const picture = @import("clip_picture.zig");
const sys = zui.os.sys;
const linux = std.os.linux;
const Allocator = std.mem.Allocator;
const POLL = linux.POLL;
const second = std.time.ns_per_s;

pub const most_text = 16 << 20;
pub const most_picture = 64 << 20;
/// What only comes along with something else.
const most_beside = 4 << 20;

/// So long an app may give nothing, and so long it may take in all.
const patience = 10 * second;
const longest = 60 * second;
/// So long the rest may take when what counts is there.
const patience_beside = 2 * second;

/// So many things are read at the same time (clip.zig sees to it), each in so many forms.
pub const most_reads = 8;
pub const most_ends = 3;
/// So many apps can be given something at the same time.
const most_gives = 16;

/// The bytes of a thing, as in its file. More than one holds them.
pub const Blob = struct {
    gpa: Allocator,
    users: std.atomic.Value(u32) = .init(1),
    bytes: []const u8,

    pub fn make(gpa: Allocator, bytes: []const u8) error{OutOfMemory}!*Blob {
        const b = try gpa.create(Blob);
        b.* = .{ .gpa = gpa, .bytes = bytes };
        return b;
    }
    pub fn hold(b: *Blob) *Blob {
        _ = b.users.fetchAdd(1, .monotonic);
        return b;
    }
    pub fn drop(b: *Blob) void {
        if (b.users.fetchSub(1, .acq_rel) > 1) return;
        roomFor(b.gpa, b.bytes.len).free(b.bytes);
        b.gpa.destroy(b);
    }
};
/// Large things have memory of their own, which goes back to the system with them.
pub fn roomFor(gpa: Allocator, size: usize) Allocator {
    return if (size >= 64 << 10) std.heap.page_allocator else gpa;
}

/// Where the bytes of a thing are now.
pub const From = union(enum) { memory: *Blob, disk: u64 };

pub const End = struct { kind: file.Kind, fd: sys.fd_t };

pub const Job = union(enum) {
    load,
    /// The first end is what it is.
    read: struct { turn: u64, what: file.What, ends: [most_ends]End, count: usize },
    /// Whether a password manager marked it.
    hint: struct { turn: u64, fd: sys.fd_t },
    give: struct { from: From, form: file.Form, fd: sys.fd_t },
    look: struct { from: From, form: file.Form, number: u64, w: u32, h: u32 },
    keep: struct { number: u64, blob: *Blob },
    /// The index, as bytes.
    order: []u8,
    remove: u64,
    wipe,

    fn deinit(j: Job, gpa: Allocator) void {
        switch (j) {
            .read => |r| for (r.ends[0..r.count]) |e| sys.close(e.fd),
            .hint => |h| sys.close(h.fd),
            .give => |g| {
                sys.close(g.fd);
                if (g.from == .memory) g.from.memory.drop();
            },
            .look => |l| if (l.from == .memory) l.from.memory.drop(),
            .keep => |k| k.blob.drop(),
            .order => |b| gpa.free(b),
            else => {},
        }
    }
};

pub const Made = struct {
    facts: file.Facts,
    blob: *Blob,
    words: []const u8,

    pub fn deinit(m: Made, gpa: Allocator) void {
        gpa.free(m.words);
        m.blob.drop();
    }
};

pub const News = union(enum) {
    loaded: file.Loaded,
    /// Null: nothing came, or nothing that can be kept.
    made: struct { turn: u64, thing: ?Made },
    hint: struct { turn: u64, secret: bool },
    looked: struct { number: u64, w: u32, h: u32, pixels: []u32 },
    kept: struct { number: u64, good: bool },

    pub fn deinit(n: News, gpa: Allocator) void {
        switch (n) {
            .loaded => |l| {
                var mine = l;
                mine.deinit(gpa);
            },
            .made => |m| if (m.thing) |q| q.deinit(gpa),
            .looked => |l| gpa.free(l.pixels),
            else => {},
        }
    }
};

const Pipe = struct {
    kind: file.Kind,
    fd: sys.fd_t,
    got: std.ArrayList(u8) = .empty,
    most: usize,
    /// All of it is here.
    whole: bool = false,

    /// True: something came.
    fn step(p: *Pipe) bool {
        const pages = std.heap.page_allocator;
        var any = false;
        // A little at a time: others wait too.
        for (0..16) |_| {
            p.got.ensureUnusedCapacity(pages, 64 << 10) catch return p.end(false);
            const n = sys.read(p.fd, p.got.unusedCapacitySlice()) catch |e| switch (e) {
                error.Interrupted => continue,
                error.WouldBlock => return any,
                else => return p.end(false),
            };
            if (n == 0) return p.end(true);
            any = true;
            p.got.items.len += n;
            if (p.got.items.len > p.most) return p.end(false);
        }
        return true;
    }
    fn end(p: *Pipe, whole: bool) bool {
        sys.close(p.fd);
        p.fd = -1;
        p.whole = whole;
        if (!whole) p.got.clearAndFree(std.heap.page_allocator);
        return true;
    }
    fn deinit(p: *Pipe) void {
        if (p.fd >= 0) sys.close(p.fd);
        p.got.deinit(std.heap.page_allocator);
    }
};

const Reading = struct {
    turn: u64,
    /// Null: only the hint of a password manager is read.
    what: ?file.What,
    pipes: [most_ends]Pipe = undefined,
    count: usize = 0,
    until: u64,
    end: u64,

    /// True: it is over, one way or another.
    fn step(r: *Reading, now: u64) bool {
        const first = &r.pipes[0];
        var open = false;
        for (r.pipes[0..r.count]) |*p| if (p.fd >= 0) {
            if (p.step()) r.until = now + patience;
            open = open or p.fd >= 0;
        };
        if (first.fd < 0 and !first.whole or !open) return true;
        // What counts is there: the rest is only waited for a little.
        if (first.fd < 0) r.end = @min(r.end, now + patience_beside);
        return now >= @min(r.until, r.end);
    }
    fn deinit(r: *Reading) void {
        for (r.pipes[0..r.count]) |*p| p.deinit();
    }
};

const Giving = struct {
    from: union(enum) { memory: *Blob, disk: sys.fd_t },
    form: file.Form,
    done: u64 = 0,
    fd: sys.fd_t,
    /// When it last took something.
    moved: u64,

    /// True: it is over.
    fn step(g: *Giving, now: u64, buf: []u8) bool {
        for (0..16) |_| {
            if (g.done == g.form.len) return true;
            const rest = g.form.len - g.done;
            const next: []const u8 = switch (g.from) {
                .memory => |b| b.bytes[@intCast(g.form.at + g.done)..][0..@intCast(rest)],
                .disk => |fd| buf[0 .. file.readAt(fd, buf[0..@intCast(@min(rest, buf.len))], g.form.at + g.done) catch return true],
            };
            if (next.len == 0) return true;
            g.done += sys.write(g.fd, next) catch |e| switch (e) {
                error.Interrupted => continue,
                error.WouldBlock => return false,
                else => return true,
            };
            g.moved = now;
        }
        return false;
    }
    fn deinit(g: *Giving) void {
        sys.close(g.fd);
        switch (g.from) {
            .memory => |b| b.drop(),
            .disk => |fd| sys.close(fd),
        }
    }
};

pub const Work = struct {
    gpa: Allocator,
    folder: ?sys.Path,
    thread: std.Thread = undefined,
    lock: zui.os.Mutex = .{},
    jobs: std.ArrayList(Job) = .empty,
    news: std.ArrayList(News) = .empty,
    /// So many more pieces of news may come of what was asked for: there is always room for them.
    owed: usize = 0,
    quit: bool = false,
    more: zui.os.sync.Bell,
    done: zui.os.sync.Bell,

    // Only the thread's.
    reads: std.ArrayList(Reading) = .empty,
    gives: std.ArrayList(Giving) = .empty,

    pub fn start(gpa: Allocator, folder: ?sys.Path) !*Work {
        zui.os.signals.ignorePipe();
        const w = try gpa.create(Work);
        errdefer gpa.destroy(w);
        const more: zui.os.sync.Bell = try .open();
        errdefer more.close();
        const done: zui.os.sync.Bell = try .open();
        errdefer done.close();
        w.* = .{ .gpa = gpa, .folder = folder, .more = more, .done = done };
        try w.reads.ensureTotalCapacity(gpa, most_reads + 1);
        errdefer w.reads.deinit(gpa);
        try w.gives.ensureTotalCapacity(gpa, most_gives);
        errdefer w.gives.deinit(gpa);
        w.thread = try std.Thread.spawn(.{ .stack_size = 2 << 20 }, run, .{w});
        return w;
    }
    /// What was asked of the disk is still done; an app that is still reading has bad luck.
    pub fn stop(w: *Work) void {
        w.lock.lock();
        w.quit = true;
        w.lock.unlock();
        w.more.ring();
        w.thread.join();
        for (w.jobs.items) |j| j.deinit(w.gpa);
        for (w.news.items) |n| n.deinit(w.gpa);
        w.jobs.deinit(w.gpa);
        w.news.deinit(w.gpa);
        w.reads.deinit(w.gpa);
        w.gives.deinit(w.gpa);
        w.more.close();
        w.done.close();
        w.gpa.destroy(w);
    }

    /// They are done in the order they are asked for. The job's things are the thread's from here on, or
    /// gone when this fails.
    pub fn ask(w: *Work, j: Job) error{OutOfMemory}!void {
        errdefer j.deinit(w.gpa);
        w.lock.lock();
        defer w.lock.unlock();
        const answered: usize = switch (j) {
            .load, .read, .hint, .look, .keep => 1,
            else => 0,
        };
        try w.news.ensureTotalCapacity(w.gpa, w.news.items.len + w.owed + answered);
        try w.jobs.append(w.gpa, j);
        w.owed += answered;
        w.more.ring();
    }
    /// The next piece of news, the oldest first. It is the caller's.
    pub fn next(w: *Work) ?News {
        w.lock.lock();
        defer w.lock.unlock();
        return if (w.news.items.len > 0) w.news.orderedRemove(0) else null;
    }
    fn tell(w: *Work, n: News) void {
        w.lock.lock();
        w.news.appendAssumeCapacity(n);
        w.owed -= 1;
        w.lock.unlock();
        w.done.ring();
    }

    fn run(w: *Work) void {
        while (true) {
            while (true) {
                w.lock.lock();
                const j: ?Job = if (w.jobs.items.len > 0) w.jobs.orderedRemove(0) else null;
                const quit = w.quit;
                w.lock.unlock();
                if (j) |q| w.do(q, quit) else if (quit) return w.end() else break;
            }
            w.watch();
        }
    }
    fn end(w: *Work) void {
        for (w.reads.items) |*r| r.deinit();
        for (w.gives.items) |*g| g.deinit();
    }

    fn do(w: *Work, j: Job, quit: bool) void {
        switch (j) {
            .load => w.tell(.{ .loaded = if (w.folder) |*f| file.load(w.gpa, f) catch .{} else .{} }),
            .read => |q| {
                const now = sys.monoNs();
                var r: Reading = .{ .turn = q.turn, .what = q.what, .count = q.count, .until = now + patience, .end = now + longest };
                for (r.pipes[0..q.count], q.ends[0..q.count], 0..) |*p, e, i| p.* = .{ .kind = e.kind, .fd = e.fd, .most = if (i > 0) most_beside else if (q.what == .picture) most_picture else most_text };
                w.reads.appendAssumeCapacity(r);
            },
            .hint => |h| {
                const now = sys.monoNs();
                var r: Reading = .{ .turn = h.turn, .what = null, .count = 1, .until = now + patience, .end = now + patience };
                r.pipes[0] = .{ .kind = .text, .fd = h.fd, .most = 64 };
                w.reads.appendAssumeCapacity(r);
            },
            .give => |g| if (quit) j.deinit(w.gpa) else w.give(g.from, g.form, g.fd),
            .look => |l| {
                defer j.deinit(w.gpa);
                w.tell(.{ .looked = .{ .number = l.number, .w = l.w, .h = l.h, .pixels = (if (quit) null else w.draw(l.from, l.form, l.w, l.h)) orelse &.{} } });
            },
            .keep => |k| {
                defer k.blob.drop();
                const good = if (w.folder) |*f| (if (file.writeThing(f, k.number, k.blob.bytes)) true else |_| false) else false;
                w.tell(.{ .kept = .{ .number = k.number, .good = good } });
            },
            .order => |b| {
                defer w.gpa.free(b);
                if (w.folder) |*f| file.writeIndex(f, b) catch {};
            },
            .remove => |n| if (w.folder) |*f| file.removeThing(f, n),
            .wipe => if (w.folder) |*f| file.wipe(w.gpa, f),
        }
    }

    /// The bytes of one form. From `gpa`.
    fn fetch(w: *Work, from: From, form: file.Form) ![]u8 {
        switch (from) {
            .memory => |b| return w.gpa.dupe(u8, b.bytes[@intCast(form.at)..][0..@intCast(form.len)]),
            .disk => |n| {
                const fd = try file.openThing(&(w.folder orelse return error.NotFound), n);
                defer sys.close(fd);
                const out = try w.gpa.alloc(u8, @intCast(form.len));
                errdefer w.gpa.free(out);
                if (try file.readAt(fd, out, form.at) != out.len) return error.Broken;
                return out;
            },
        }
    }
    fn draw(w: *Work, from: From, form: file.Form, wide: u32, high: u32) ?[]u32 {
        const b = w.fetch(from, form) catch return null;
        defer w.gpa.free(b);
        return picture.drawn(w.gpa, b, wide, high);
    }

    fn give(w: *Work, from: From, form: file.Form, fd: sys.fd_t) void {
        const now = sys.monoNs();
        if (w.gives.items.len == most_gives) {
            // Whoever took nothing for longest gives up its place.
            var idle: usize = 0;
            for (w.gives.items, 0..) |*g, i| if (g.moved < w.gives.items[idle].moved) {
                idle = i;
            };
            var g = w.gives.swapRemove(idle);
            g.deinit();
        }
        var g: Giving = .{ .from = undefined, .form = form, .fd = fd, .moved = now };
        switch (from) {
            .memory => |b| g.from = .{ .memory = b },
            .disk => |n| g.from = .{ .disk = blk: {
                if (w.folder) |*f| if (file.openThing(f, n)) |at| break :blk at else |_| {};
                return sys.close(fd);
            } },
        }
        // One that doesn't read can't hold us up.
        sys.setNonblocking(fd, true) catch return g.deinit();
        w.gives.appendAssumeCapacity(g);
    }

    /// Sleeps until something happens, and carries on with the pipes.
    fn watch(w: *Work) void {
        var fds: [1 + (most_reads + 1) * most_ends + most_gives]linux.pollfd = undefined;
        fds[0] = .{ .fd = w.more.fd, .events = POLL.IN, .revents = 0 };
        var n: usize = 1;
        var until: ?u64 = null;
        for (w.reads.items) |*r| {
            const at = @min(r.until, r.end);
            until = @min(until orelse at, at);
            for (r.pipes[0..r.count]) |*p| if (p.fd >= 0) {
                fds[n] = .{ .fd = p.fd, .events = POLL.IN, .revents = 0 };
                n += 1;
            };
        }
        for (w.gives.items) |*g| {
            fds[n] = .{ .fd = g.fd, .events = POLL.OUT, .revents = 0 };
            n += 1;
        }
        const before = sys.monoNs();
        sys.poll(fds[0..n], if (until) |at| at -| before else null) catch {};
        _ = w.more.take();
        const now = sys.monoNs();
        var i: usize = 0;
        while (i < w.reads.items.len) {
            if (!w.reads.items[i].step(now)) {
                i += 1;
                continue;
            }
            var r = w.reads.orderedRemove(i);
            defer r.deinit();
            if (r.what) |what| {
                w.tell(.{ .made = .{ .turn = r.turn, .thing = w.make(what, r.pipes[0..r.count]) catch null } });
            } else {
                // One that can't be read, or says nothing, counts as secret: better one thing too few.
                const p = &r.pipes[0];
                const word = std.mem.trim(u8, p.got.items, " \r\n\x00");
                w.tell(.{ .hint = .{ .turn = r.turn, .secret = !p.whole or word.len == 0 or std.ascii.eqlIgnoreCase(word, "secret") } });
            }
        }
        var buf: [64 << 10]u8 = undefined;
        i = 0;
        while (i < w.gives.items.len) {
            if (w.gives.items[i].step(now, &buf)) {
                var g = w.gives.swapRemove(i);
                g.deinit();
            } else i += 1;
        }
    }

    /// Makes one thing of what came.
    fn make(w: *Work, given: file.What, pipes: []const Pipe) !?Made {
        var what = given;
        var parts: [file.most_forms]file.Part = undefined;
        var n: usize = 0;
        for (pipes) |*p| if (p.whole and p.got.items.len > 0) {
            parts[n] = .{ .kind = p.kind, .bytes = p.got.items };
            n += 1;
        } else if (n == 0) return null;
        // An address of something that is no file: then it is the text that counts.
        if (what == .files and std.mem.find(u8, parts[0].bytes, "file://") == null) for (parts[1..n]) |q| if (q.kind == .text) {
            what = .text;
            parts[0] = q;
            n = 1;
            break;
        };
        if (what == .files) for (parts[1..n]) |*q| if (q.kind == .files and std.mem.startsWith(u8, q.bytes, "cut\n")) {
            // Pasted later, the files are copied: they may be cut only once.
            const b = try w.gpa.alloc(u8, q.bytes.len + 1);
            defer w.gpa.free(b);
            @memcpy(b[0..4], "copy");
            @memcpy(b[4..], q.bytes[3..]);
            q.bytes = b;
            return try assemble(w.gpa, what, .{ 0, 0 }, parts[0..n]);
        };
        if (what != .picture) return try assemble(w.gpa, what, .{ 0, 0 }, parts[0..n]);
        const seen = picture.read(w.gpa, parts[0].kind, parts[0].bytes) orelse return null;
        defer if (seen.preview) |b| w.gpa.free(b);
        if (seen.preview) |b| {
            parts[n] = .{ .kind = .preview, .bytes = b };
            n += 1;
        }
        return try assemble(w.gpa, what, seen.px, parts[0..n]);
    }
};

/// One thing, of these forms. The first is what it is.
pub fn assemble(gpa: Allocator, what: file.What, px: [2]u32, parts: []const file.Part) error{OutOfMemory}!Made {
    var size: usize = file.head_size;
    for (parts) |p| size += p.bytes.len;
    const words = try file.wordsOf(gpa, what, parts[0].bytes);
    errdefer gpa.free(words);
    const room = roomFor(gpa, size);
    const bytes = try file.pack(room, what, px, parts);
    errdefer room.free(bytes);
    return .{ .facts = file.facts(bytes, bytes.len).?, .blob = try .make(gpa, bytes), .words = words };
}

// ── tests ────────────────────────────────────────────────────────────────────────────────────

const t = std.testing;

pub fn pipe() ![2]sys.fd_t {
    var ends: [2]sys.fd_t = undefined;
    _ = try sys.check(linux.pipe2(&ends, .{ .CLOEXEC = true }));
    try sys.setNonblocking(ends[0], true);
    return ends;
}
/// Waits for the next piece of news, five seconds at the most.
pub fn wait(w: *Work) !News {
    const end = sys.monoNs() + 5 * second;
    while (true) {
        if (w.next()) |n| return n;
        const now = sys.monoNs();
        if (now >= end) return error.NothingCame;
        var fds = [1]linux.pollfd{.{ .fd = w.done.fd, .events = POLL.IN, .revents = 0 }};
        try sys.poll(&fds, end - now);
        _ = w.done.take();
    }
}
fn readOf(w: *Work, turn: u64, what: file.What, kinds: []const file.Kind) ![most_ends]sys.fd_t {
    var ends: [most_ends]End = undefined;
    var far: [most_ends]sys.fd_t = undefined;
    for (kinds, 0..) |k, i| {
        const p = try pipe();
        ends[i] = .{ .kind = k, .fd = p[0] };
        far[i] = p[1];
    }
    try w.ask(.{ .read = .{ .turn = turn, .what = what, .ends = ends, .count = kinds.len } });
    return far;
}
fn say(fd: sys.fd_t, bytes: []const u8) !void {
    try sys.writeAll(fd, bytes);
    sys.close(fd);
}
fn all(fd: sys.fd_t, out: []u8) ![]u8 {
    var n: usize = 0;
    const end = sys.monoNs() + 5 * second;
    while (n < out.len) {
        var fds = [1]linux.pollfd{.{ .fd = fd, .events = POLL.IN, .revents = 0 }};
        try sys.poll(&fds, end -| sys.monoNs());
        const got = sys.read(fd, out[n..]) catch |e| if (e == error.WouldBlock and sys.monoNs() < end) continue else return e;
        if (got == 0) break;
        n += got;
    }
    return out[0..n];
}

test "an app that stops halfway is given up, and one that is slow isn't" {
    const ends = try pipe();
    defer sys.close(ends[1]);
    var r: Reading = .{ .turn = 1, .what = .text, .count = 1, .until = patience, .end = longest };
    defer r.deinit();
    r.pipes[0] = .{ .kind = .text, .fd = ends[0], .most = most_text };
    // Something comes every nine seconds.
    var now: u64 = 0;
    for (0..5) |_| {
        try sys.writeAll(ends[1], "x");
        try t.expect(!r.step(now));
        now += 9 * second;
        try t.expect(!r.step(now));
    }
    // Then nothing: ten seconds after the last piece it is over.
    try t.expect(!r.step(now));
    try t.expect(r.step(now + second));
    try t.expect(!r.pipes[0].whole);
    // And one that never ends isn't waited for longer than a minute.
    try sys.writeAll(ends[1], "x");
    try t.expect(r.step(60 * second));
}

test "what apps copy is read, whatever they do, and handed out again" {
    const gpa = t.allocator;
    var home = try zui.os.private_file.testing_dir.make("clip-work");
    defer zui.os.private_file.testing_dir.removeTree(home.slice()) catch {};
    const w = try Work.start(gpa, home);
    var stopped = false;
    defer if (!stopped) w.stop();
    // One says nothing at all, another is quicker than it.
    const silent = try readOf(w, 1, .text, &.{.text});
    const quick = try readOf(w, 2, .text, &.{ .text, .html });
    try say(quick[0], "hello  there\n");
    try say(quick[1], "<b>hello</b>");
    const m = (try wait(w)).made;
    try t.expectEqual(2, m.turn);
    defer m.thing.?.deinit(gpa);
    try t.expectEqualStrings("hello there", m.thing.?.words);
    try t.expectEqual(2, m.thing.?.facts.count);
    // It ends without a word: nothing came.
    sys.close(silent[0]);
    try t.expect((try wait(w)).made.thing == null);
    // A picture that ends in the middle is none; the words beside a good one don't have to come.
    const data = try picture.made(gpa, 300, 200);
    defer gpa.free(data);
    const half = try readOf(w, 3, .picture, &.{.png});
    try say(half[0], data[0 .. data.len / 2]);
    try t.expect((try wait(w)).made.thing == null);
    const good = try readOf(w, 4, .picture, &.{ .png, .html });
    try say(good[0], data);
    const began = sys.monoNs();
    const q = (try wait(w)).made.thing.?;
    defer q.deinit(gpa);
    sys.close(good[1]);
    try t.expect(sys.monoNs() - began > second);
    try t.expect(q.facts.count == 2 and q.facts.form(.preview) != null);
    try t.expectEqual([2]u32{ 300, 200 }, q.facts.px);
    // Cut files are copied when they are pasted later.
    const cut = try readOf(w, 5, .files, &.{ .uris, .files, .text });
    try say(cut[0], "file:///a/b\r\n");
    try say(cut[1], "cut\nfile:///a/b");
    try say(cut[2], "/a/b");
    const f = (try wait(w)).made.thing.?;
    defer f.deinit(gpa);
    const g = f.facts.form(.files).?;
    try t.expectEqualStrings("copy\nfile:///a/b", f.blob.bytes[@intCast(g.at)..][0..@intCast(g.len)]);
    // An address isn't a file.
    const link = try readOf(w, 6, .files, &.{ .uris, .text });
    try say(link[0], "https://example.org/");
    try say(link[1], "https://example.org/");
    const l = (try wait(w)).made.thing.?;
    defer l.deinit(gpa);
    try t.expect(l.facts.what == .text and l.facts.forms[0].kind == .text);
    // The word of a password manager.
    for ([_]struct { []const u8, bool }{ .{ "secret", true }, .{ "secret\n", true }, .{ "Secret", true }, .{ "public", false }, .{ "", true } }) |c| {
        const p = try pipe();
        try w.ask(.{ .hint = .{ .turn = 7, .fd = p[0] } });
        try say(p[1], c[0]);
        try t.expectEqual(c[1], (try wait(w)).hint.secret);
    }
    // Out of memory, then from the disk, to two at once; a third takes nothing and holds nobody up.
    try w.ask(.{ .keep = .{ .number = 9, .blob = q.blob.hold() } });
    try t.expect((try wait(w)).kept.good);
    const stuck = try pipe();
    defer sys.close(stuck[0]);
    const long = try gpa.alloc(u8, 1 << 20);
    @memset(long, 'x');
    {
        errdefer gpa.free(long);
        const b = try file.pack(std.heap.page_allocator, .text, .{ 0, 0 }, &.{.{ .kind = .text, .bytes = long }});
        const blob: *Blob = try .make(gpa, b);
        try w.ask(.{ .give = .{ .from = .{ .memory = blob }, .form = file.facts(b, b.len).?.forms[0], .fd = stuck[1] } });
    }
    defer gpa.free(long);
    for ([_]From{ .{ .memory = q.blob.hold() }, .{ .disk = 9 } }) |from| {
        const p = try pipe();
        defer sys.close(p[0]);
        try w.ask(.{ .give = .{ .from = from, .form = q.facts.forms[0], .fd = p[1] } });
        try t.expectEqualSlices(u8, data, try all(p[0], long));
    }
    // One that isn't there any more: the app gets nothing, at once.
    const none = try pipe();
    defer sys.close(none[0]);
    try w.ask(.{ .give = .{ .from = .{ .disk = 99 }, .form = q.facts.forms[0], .fd = none[1] } });
    try t.expectEqual(0, (try all(none[0], long)).len);
    // The preview.
    try w.ask(.{ .look = .{ .from = .{ .disk = 9 }, .form = q.facts.form(.preview).?, .number = 9, .w = picture.wide, .h = picture.high } });
    const seen = (try wait(w)).looked;
    defer gpa.free(seen.pixels);
    try t.expectEqual(picture.wide * picture.high, seen.pixels.len);
    // What is asked of the disk last is still done.
    const x = try file.packIndex(gpa, .{ .there = true, .list = &.{.{ .number = 9, .at = 5 }} });
    try w.ask(.{ .order = x });
    w.stop();
    stopped = true;
    var loaded = try file.load(gpa, &home);
    defer loaded.deinit(gpa);
    try t.expect(loaded.there and loaded.list.len == 1 and loaded.list[0].number == 9);
}

test "whatever apps write, one answer comes for each copy, and it is sound" {
    const gpa = t.allocator;
    var random: std.Random.DefaultPrng = .init(t.random_seed);
    errdefer std.debug.print("seed {d}\n", .{t.random_seed});
    const r = random.random();
    const w = try Work.start(gpa, null);
    defer w.stop();
    const good = try picture.made(gpa, 40, 30);
    defer gpa.free(good);
    const words = [_][]const u8{ "", "\x00", "hello", "file:///a", "file:///%zz%\r\nfile://", "#comment\r\n", "cut\n", "copy\nfile:///x", "\xff\xfe", "\xed\xa0\x80", "#ff8800", "\u{202e}\u{200b}", "\x89PNG\r\n\x1a\n", "\xff\xd8\xff\xe0" };
    var turn: u64 = 0;
    for (0..150) |_| {
        var open: [4 * most_ends]sys.fd_t = undefined;
        var n: usize = 0;
        const first = turn;
        for (0..r.intRangeAtMost(usize, 1, 4)) |_| {
            turn += 1;
            const kinds = [_]file.Kind{ .text, .html, .uris, .files, .png, .jpeg };
            var some: [most_ends]file.Kind = undefined;
            const count = r.intRangeAtMost(usize, 1, most_ends);
            for (some[0..count]) |*k| k.* = kinds[r.uintLessThan(usize, kinds.len)];
            const far = try readOf(w, turn, r.enumValue(file.What), some[0..count]);
            @memcpy(open[n..][0..count], far[0..count]);
            n += count;
        }
        // In pieces, one here and one there, and each ends somewhere.
        while (n > 0) {
            const k = r.uintLessThan(usize, n);
            var junk: [300]u8 = undefined;
            r.bytes(&junk);
            const piece: []const u8 = switch (r.uintLessThan(u8, 6)) {
                0 => junk[0..r.uintLessThan(usize, junk.len)],
                1 => good,
                2 => good[0..r.uintLessThan(usize, good.len)],
                3, 4 => words[r.uintLessThan(usize, words.len)],
                else => {
                    sys.close(open[k]);
                    n -= 1;
                    open[k] = open[n];
                    continue;
                },
            };
            // It may have been given up already: then nobody reads.
            sys.writeAll(open[k], piece) catch {};
        }
        var seen: [4]bool = @splat(false);
        for (0..@intCast(turn - first)) |_| {
            const m = (try wait(w)).made;
            try t.expect(m.turn > first and m.turn <= turn and !seen[@intCast(m.turn - first - 1)]);
            seen[@intCast(m.turn - first - 1)] = true;
            const thing = m.thing orelse continue;
            defer thing.deinit(gpa);
            try t.expect(std.unicode.utf8ValidateSlice(thing.words));
            try t.expect(std.mem.findAny(u8, thing.words, "\n\r\t\x00") == null);
            try t.expectEqualDeep(thing.facts, file.facts(thing.blob.bytes, thing.blob.bytes.len).?);
        }
        try t.expectEqual(null, w.next());
    }
}
