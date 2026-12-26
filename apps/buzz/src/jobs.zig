//! What the window asks to have done with files, done one after another on a thread of its own,
//! and how to take each of them back.

const std = @import("std");
const zui = @import("zui");
const fs = @import("shared").fs;
const trash_mod = @import("shared").trash;

const linux = std.os.linux;
const sys = zui.os.sys;
const cwd = linux.AT.FDCWD;
const Gpa = std.mem.Allocator;
const Ref = trash_mod.Ref;

pub const Paths = []const [:0]const u8;

/// What to do about names that are taken.
pub const Clash = enum {
    /// Both stay; the new one gets another name.
    both,
    /// The old one goes to the trash first.
    replace,
};

pub const Job = union(enum) {
    copy: Transfer,
    move: Transfer,
    /// Into the trash.
    discard: Paths,
    /// Out of the trash, back to where they were.
    restore: []const Back,
    /// For good, out of the trash.
    erase: []const Ref,
    rename: struct { path: [:0]const u8, name: []const u8 },
    folder: struct { in: [:0]const u8, name: []const u8 },
    /// Takes back (or does again) what `steps` did.
    undo: struct { steps: []const Step, again: bool },

    pub const Transfer = struct { from: Paths, to: [:0]const u8, clash: Clash = .both };
    pub const Back = struct { ref: Ref, path: [:0]const u8 };
};

/// One thing that was done.
pub const Step = union(enum) {
    made: struct { path: [:0]const u8, id: ?fs.Id = null },
    /// `was`: which file it was before. On another disk it is a new one.
    moved: struct { from: [:0]const u8, to: [:0]const u8, id: ?fs.Id = null, was: ?fs.Id = null, folder: bool = false },
    discarded: struct { path: [:0]const u8, ref: Ref },

    /// Where the thing is now, if it isn't in the trash.
    fn place(s: *const Step) ?[:0]const u8 {
        return switch (s.*) {
            .made => |m| m.path,
            .moved => |m| m.to,
            .discarded => null,
        };
    }
    fn id(s: *Step) ?*?fs.Id {
        return switch (s.*) {
            .made => |*m| &m.id,
            .moved => |*m| &m.id,
            .discarded => null,
        };
    }
    /// Whether something else has the name of what it made or moved.
    fn taken(s: *const Step) bool {
        const want = switch (s.*) {
            .made => |m| m.id,
            .moved => |m| m.id,
            .discarded => null,
        } orelse return false;
        const now = fs.info(cwd, s.place().?) catch return false;
        return !now.id().eql(want);
    }

    fn dupe(a: Gpa, steps: []const Step) error{OutOfMemory}![]Step {
        const out = try a.alloc(Step, steps.len);
        for (out, steps) |*o, s| o.* = switch (s) {
            .made => |m| .{ .made = .{ .path = try a.dupeSentinel(u8, m.path, 0), .id = m.id } },
            .moved => |m| .{ .moved = .{ .from = try a.dupeSentinel(u8, m.from, 0), .to = try a.dupeSentinel(u8, m.to, 0), .id = m.id, .was = m.was, .folder = m.folder } },
            .discarded => |x| .{ .discarded = .{ .path = try a.dupeSentinel(u8, x.path, 0), .ref = try x.ref.dupe(a) } },
        };
        return out;
    }

    /// `done` made new files of some by moving them between disks. `steps`, from before, still
    /// mean those.
    pub fn follow(steps: []Step, done: []const Step) void {
        for (done) |d| {
            if (d != .moved) continue;
            const was = d.moved.was orelse continue;
            const now = d.moved.id orelse continue;
            if (was.eql(now)) continue;
            for (steps) |*s| {
                const have = s.id() orelse continue;
                const i = have.* orelse continue;
                if (i.eql(was)) have.* = now
                    // What was in the folder is new too, and any on that disk may have been in it.
                else if (d.moved.folder and i.dev == was.dev) have.* = null;
            }
        }
    }
};

pub const Result = struct {
    kind: std.meta.Tag(Job),
    /// Everything in here lives until `deinit`.
    arena: std.heap.ArenaAllocator,
    steps: []Step = &.{},
    /// How many things were asked for, and how many worked.
    asked: usize = 0,
    worked: usize = 0,
    /// The last thing it was done to, for a message.
    name: []const u8 = "",
    /// Where things are now, to select them.
    places: []const [:0]const u8 = &.{},
    trouble: fs.Trouble = .{},
    stopped: bool = false,
    /// An undo: this was the undo of an undo.
    again: bool = false,
    /// An undo that did nothing yet: something else has the name of what it would take back
    /// (`name`), and only they know if it is still the same thing to them, as after an app saved
    /// it. `steps` are the same steps, and asked for once more they are done.
    unsure: bool = false,

    pub fn deinit(r: *Result) void {
        r.arena.deinit();
    }
};

/// Does one job here and now.
pub fn run(gpa: Gpa, trash: *const trash_mod.Trash, job: Job, progress: *fs.Progress) Result {
    var r: Result = .{ .kind = job, .arena = .init(gpa) };
    var doing: Doing = .{ .a = undefined, .trash = trash, .r = &r, .work = undefined };
    doing.a = r.arena.allocator();
    const buffer = gpa.alloc(u8, 1 << 20) catch {
        r.trouble.add("", error.OutOfMemory);
        return r;
    };
    defer gpa.free(buffer);
    doing.work = .{ .progress = progress, .trouble = &r.trouble, .buffer = buffer };
    doing.all(job);
    r.steps = doing.steps.items;
    r.places = doing.places.items;
    r.stopped = progress.stop.load(.monotonic);
    return r;
}

const Doing = struct {
    a: Gpa,
    trash: *const trash_mod.Trash,
    r: *Result,
    work: fs.Work,
    steps: std.ArrayList(Step) = .empty,
    places: std.ArrayList([:0]const u8) = .empty,

    fn all(d: *Doing, job: Job) void {
        switch (job) {
            .copy, .move => |t| {
                d.r.asked = t.from.len;
                // Only what is really copied takes time.
                const to = fs.infoAt(cwd, t.to, 0) catch null;
                var sum: u64 = 0;
                for (t.from) |p| {
                    const i = fs.info(cwd, p) catch continue;
                    if (job == .copy or (to != null and i.dev != to.?.dev)) sum +|= fs.weigh(d.work.progress, cwd, p);
                }
                d.work.progress.total.store(sum, .monotonic);
                for (t.from) |p| if (!d.one(p, d.transfer(job == .move, p, t))) return;
            },
            .discard => |paths| {
                d.r.asked = paths.len;
                d.work.progress.total.store(paths.len, .monotonic);
                for (paths) |p| if (!d.one(p, d.discard(p))) return;
            },
            .restore => |backs| {
                d.r.asked = backs.len;
                for (backs) |b| if (!d.one(b.path, d.restore(b))) return;
            },
            .erase => |refs| {
                d.r.asked = refs.len;
                d.work.progress.total.store(refs.len, .monotonic);
                for (refs) |ref| if (!d.one(ref.name, d.erase(ref))) return;
            },
            .rename => |x| {
                d.r.asked = 1;
                _ = d.one(x.path, d.rename(x.path, x.name));
            },
            .folder => |x| {
                d.r.asked = 1;
                _ = d.one(x.name, d.folder(x.in, x.name));
            },
            .undo => |u| {
                d.r.asked = u.steps.len;
                d.r.again = u.again;
                if (d.stranger(u.steps)) |path| return d.hold(u.steps, path) catch |err| d.r.trouble.add(path, err);
                const steps = Step.dupe(d.a, u.steps) catch |err| return d.r.trouble.add("", err);
                var i = steps.len;
                while (i > 0) {
                    i -= 1;
                    const s = &steps[i];
                    const had = d.steps.items.len;
                    const more = d.one(s.place() orelse s.discarded.path, d.back(s));
                    // What just went to another disk is a new file there, and that is the one meant
                    // by the steps still to come and by those done, for when this is undone.
                    Step.follow(steps[0..i], d.steps.items[had..]);
                    Step.follow(d.steps.items[0..had], d.steps.items[had..]);
                    if (!more) return;
                }
            },
        }
    }

    /// The first of what `steps` would take back that has something else in its place.
    fn stranger(d: *Doing, steps: []const Step) ?[]const u8 {
        // One job may use a name more than once: only the last thing under it is there now.
        var used: std.StringHashMapUnmanaged(void) = .empty;
        var i = steps.len;
        while (i > 0) {
            i -= 1;
            const s = &steps[i];
            const path = s.place() orelse s.discarded.path;
            const known = used.getOrPut(d.a, path) catch return null;
            if (!known.found_existing and s.taken()) return path;
        }
        return null;
    }

    /// Gives the steps of an undo back undone, because of what is at `path` now.
    fn hold(d: *Doing, steps: []const Step, path: []const u8) fs.Error!void {
        d.r.name = try d.a.dupe(u8, fs.baseName(path));
        const mine = try Step.dupe(d.a, steps);
        // They are asked once.
        for (mine) |*s| if (s.id()) |id| {
            id.* = null;
        };
        d.steps = .fromOwnedSlice(mine);
        d.r.unsure = true;
    }

    /// Which file is at `path`.
    fn idOf(path: [:0]const u8) ?fs.Id {
        return (fs.info(cwd, path) catch return null).id();
    }
    fn isFolder(path: [:0]const u8) bool {
        return (fs.info(cwd, path) catch return false).isDir();
    }

    /// Notes how `path` went. False: the job ends here.
    fn one(d: *Doing, path: []const u8, how: fs.Error!void) bool {
        if (how) {
            d.r.worked += 1;
            d.r.name = d.a.dupe(u8, fs.baseName(path)) catch "";
            return true;
        } else |err| {
            if (err == error.Stopped) return false;
            // Trouble inside a folder was noted where it happened.
            if (err != error.Failed or d.r.trouble.count == 0) d.r.trouble.add(path, err);
            return switch (err) {
                error.NoRoom, error.OutOfMemory, error.ReadOnly => false,
                else => true,
            };
        }
    }

    const Place = struct { dir: linux.fd_t, name: [:0]const u8, parent: []const u8 };

    fn place(d: *Doing, path: []const u8) fs.Error!Place {
        const parent = fs.parentPath(path) orelse return error.Denied;
        const z = try d.a.dupeSentinel(u8, parent, 0);
        return .{ .dir = try fs.openDir(cwd, z, true), .name = try d.a.dupeSentinel(u8, fs.baseName(path), 0), .parent = z };
    }

    fn transfer(d: *Doing, moving: bool, path: [:0]const u8, t: Job.Transfer) fs.Error!void {
        const from = try d.place(path);
        defer fs.close(from.dir);
        const to = try fs.openDir(cwd, t.to, true);
        defer fs.close(to);
        const a = try fs.infoAt(from.dir, "", linux.AT.EMPTY_PATH);
        const b = try fs.infoAt(to, "", linux.AT.EMPTY_PATH);
        const here = a.dev == b.dev and a.ino == b.ino;
        // Moved to where it is already: done.
        if (here and moving) return d.places.append(d.a, path);
        const replace = t.clash == .replace and !here and fs.exists(to, from.name);
        if (replace) {
            const there = try fs.info(to, from.name);
            // Not a folder that the thing itself is in.
            if (there.isDir() and try fs.within(from.dir, there)) return error.IntoItself;
        }
        const was = idOf(path);
        var buf: [256]u8 = undefined;
        var got: []const u8 = if (moving)
            try fs.move(&d.work, from.dir, from.name, to, from.name, true, &buf)
        else
            try fs.copy(&d.work, from.dir, from.name, to, from.name, true, &buf);
        // The new one is safely there; only now does the old one make room.
        if (replace and !std.mem.eql(u8, got, from.name)) {
            if (d.discard(try fs.joinPath(d.a, t.to, from.name))) {
                if (fs.rename(to, try d.a.dupeSentinel(u8, got, 0), to, from.name)) {
                    got = from.name;
                } else |_| {}
            } else |err| d.r.trouble.add(from.name, err);
        }
        const new = try fs.joinPath(d.a, t.to, got);
        try d.steps.append(d.a, if (moving) .{ .moved = .{ .from = try d.a.dupeSentinel(u8, path, 0), .to = new, .id = idOf(new), .was = was, .folder = isFolder(new) } } else .{ .made = .{ .path = new, .id = idOf(new) } });
        try d.places.append(d.a, new);
    }

    fn discard(d: *Doing, path: [:0]const u8) fs.Error!void {
        try d.stopped();
        const ref = try d.trash.put(path);
        defer ref.free(d.trash.gpa);
        try d.steps.append(d.a, .{ .discarded = .{ .path = try d.a.dupeSentinel(u8, path, 0), .ref = try ref.dupe(d.a) } });
        _ = d.work.progress.done.fetchAdd(1, .monotonic);
    }

    fn stopped(d: *Doing) fs.Error!void {
        if (d.work.progress.stop.load(.monotonic)) return error.Stopped;
    }

    fn restore(d: *Doing, b: Job.Back) fs.Error!void {
        try d.stopped();
        const new = try d.trash.restore(&d.work, b.ref, b.path);
        defer d.trash.gpa.free(new);
        const kept = try d.a.dupeSentinel(u8, new, 0);
        // Undoing it puts it back in the trash, as if it had just been made.
        try d.steps.append(d.a, .{ .made = .{ .path = kept, .id = idOf(kept) } });
        try d.places.append(d.a, kept);
    }

    fn erase(d: *Doing, ref: Ref) fs.Error!void {
        try d.stopped();
        const had = d.r.trouble.count;
        d.trash.erase(&d.work, ref) catch |err| return if (d.r.trouble.count != had) error.Failed else err;
        _ = d.work.progress.done.fetchAdd(1, .monotonic);
    }

    fn rename(d: *Doing, path: [:0]const u8, name: []const u8) fs.Error!void {
        if (!fs.goodName(name)) return error.BadName;
        const at = try d.place(path);
        defer fs.close(at.dir);
        if (std.mem.eql(u8, at.name, name)) return;
        const z = try d.a.dupeSentinel(u8, name, 0);
        try fs.rename(at.dir, at.name, at.dir, z);
        const new = try fs.joinPath(d.a, at.parent, name);
        try d.steps.append(d.a, .{ .moved = .{ .from = try d.a.dupeSentinel(u8, path, 0), .to = new, .id = idOf(new) } });
        try d.places.append(d.a, new);
    }

    fn folder(d: *Doing, in: [:0]const u8, name: []const u8) fs.Error!void {
        if (!fs.goodName(name)) return error.BadName;
        const dir = try fs.openDir(cwd, in, true);
        defer fs.close(dir);
        var buf: [256]u8 = undefined;
        var want: [:0]const u8 = try d.a.dupeSentinel(u8, name, 0);
        while (true) {
            if (fs.ok(linux.mkdirat(dir, want, 0o777))) |_| break else |err| if (err != error.Exists) return err;
            want = try d.a.dupeSentinel(u8, fs.nextName(&buf, want, true), 0);
        }
        const new = try fs.joinPath(d.a, in, want);
        try d.steps.append(d.a, .{ .made = .{ .path = new, .id = idOf(new) } });
        try d.places.append(d.a, new);
    }

    fn back(d: *Doing, step: *const Step) fs.Error!void {
        if (step.taken()) return error.Changed;
        switch (step.*) {
            .made => |m| try d.discard(m.path),
            .discarded => |x| try d.restore(.{ .ref = x.ref, .path = x.path }),
            .moved => |m| {
                const from = try d.place(m.to);
                defer fs.close(from.dir);
                const to = try d.place(m.from);
                defer fs.close(to.dir);
                const was = idOf(m.to);
                var buf: [256]u8 = undefined;
                const got = try fs.move(&d.work, from.dir, from.name, to.dir, to.name, true, &buf);
                const new = try fs.joinPath(d.a, to.parent, got);
                try d.steps.append(d.a, .{ .moved = .{ .from = try d.a.dupeSentinel(u8, m.to, 0), .to = new, .id = idOf(new), .was = was, .folder = isFolder(new) } });
                try d.places.append(d.a, new);
            },
        }
    }
};

// ── The thread ──

fn dupePaths(a: Gpa, paths: Paths) error{OutOfMemory}!Paths {
    const out = try a.alloc([:0]const u8, paths.len);
    for (out, paths) |*o, p| o.* = try a.dupeSentinel(u8, p, 0);
    return out;
}

/// A copy of the job that needs nothing of the window's.
fn dupeJob(a: Gpa, job: Job) error{OutOfMemory}!Job {
    switch (job) {
        inline .copy, .move => |t, tag| return @unionInit(Job, @tagName(tag), .{ .from = try dupePaths(a, t.from), .to = try a.dupeSentinel(u8, t.to, 0), .clash = t.clash }),
        .discard => |p| return .{ .discard = try dupePaths(a, p) },
        .restore => |backs| {
            const out = try a.alloc(Job.Back, backs.len);
            for (out, backs) |*o, b| o.* = .{ .ref = try b.ref.dupe(a), .path = try a.dupeSentinel(u8, b.path, 0) };
            return .{ .restore = out };
        },
        .erase => |refs| {
            const out = try a.alloc(Ref, refs.len);
            for (out, refs) |*o, r| o.* = try r.dupe(a);
            return .{ .erase = out };
        },
        .rename => |x| return .{ .rename = .{ .path = try a.dupeSentinel(u8, x.path, 0), .name = try a.dupe(u8, x.name) } },
        .folder => |x| return .{ .folder = .{ .in = try a.dupeSentinel(u8, x.in, 0), .name = try a.dupe(u8, x.name) } },
        .undo => |u| return .{ .undo = .{ .steps = try Step.dupe(a, u.steps), .again = u.again } },
    }
}

/// Does jobs in the order they come. `wake` (an eventfd) is written after each.
pub const Worker = struct {
    gpa: Gpa,
    trash: *const trash_mod.Trash,
    wake: linux.fd_t,
    io: std.Io,

    mutex: std.Io.Mutex = .init,
    more: std.Io.Condition = .init,
    queue: std.ArrayList(Held) = .empty,
    results: std.ArrayList(Result) = .empty,
    /// The job going on, for `progress`.
    busy: ?std.meta.Tag(Job) = null,
    since: u64 = 0,
    progress: fs.Progress = .{},
    quit: bool = false,
    thread: ?std.Thread = null,

    const Held = struct { arena: std.heap.ArenaAllocator, job: Job };

    /// Gives it a job to do. The thread starts with the first one.
    pub fn add(w: *Worker, job: Job) !void {
        var arena: std.heap.ArenaAllocator = .init(w.gpa);
        errdefer arena.deinit();
        const mine = try dupeJob(arena.allocator(), job);
        w.mutex.lockUncancelable(w.io);
        defer w.mutex.unlock(w.io);
        try w.queue.append(w.gpa, .{ .arena = arena, .job = mine });
        errdefer _ = w.queue.pop();
        if (w.thread == null) w.thread = try std.Thread.spawn(.{ .stack_size = 8 << 20 }, loop, .{w});
        w.more.signal(w.io);
    }

    fn loop(w: *Worker) void {
        while (true) {
            w.mutex.lockUncancelable(w.io);
            while (w.queue.items.len == 0 and !w.quit) w.more.waitUncancelable(w.io, &w.mutex);
            if (w.queue.items.len == 0) return w.mutex.unlock(w.io);
            var held = w.queue.orderedRemove(0);
            w.busy = held.job;
            w.since = sys.monoNs();
            w.progress = .{};
            w.mutex.unlock(w.io);

            var r = run(w.gpa, w.trash, held.job, &w.progress);
            held.arena.deinit();

            w.mutex.lockUncancelable(w.io);
            w.busy = null;
            w.results.append(w.gpa, r) catch r.deinit();
            w.mutex.unlock(w.io);
            sys.wake(w.wake);
        }
    }

    /// A finished job's result, oldest first. The caller deinits it.
    pub fn take(w: *Worker) ?Result {
        w.mutex.lockUncancelable(w.io);
        defer w.mutex.unlock(w.io);
        return if (w.results.items.len > 0) w.results.orderedRemove(0) else null;
    }

    pub const Now = struct { kind: std.meta.Tag(Job), since: u64, done: u64, total: u64, waiting: usize };

    /// What it is doing, if anything.
    pub fn now(w: *Worker) ?Now {
        w.mutex.lockUncancelable(w.io);
        defer w.mutex.unlock(w.io);
        return .{ .kind = w.busy orelse return null, .since = w.since, .done = w.progress.done.load(.monotonic), .total = w.progress.total.load(.monotonic), .waiting = w.queue.items.len };
    }

    /// Stops the job going on; what it had finished stays, and can be undone.
    pub fn stop(w: *Worker) void {
        w.progress.stop.store(true, .monotonic);
    }

    /// Waits until everything asked for is done: closing the window must not cut a copy short.
    pub fn deinit(w: *Worker) void {
        w.mutex.lockUncancelable(w.io);
        w.quit = true;
        w.more.signal(w.io);
        w.mutex.unlock(w.io);
        if (w.thread) |t| t.join();
        w.queue.deinit(w.gpa);
        for (w.results.items) |*r| r.deinit();
        w.results.deinit(w.gpa);
    }
};
