//! What the window asks to have done with files, done on threads beside it, and how to take each of them back.

const std = @import("std");
const zui = @import("zui");
const fs = @import("shared").fs;
const trash_mod = @import("shared").trash;
const drives = @import("drives.zig");
const phones = @import("phones.zig");
const archive = @import("archive.zig");
const unpack = @import("unpack.zig");
const Bus = @import("shared").bus.Bus;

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
    /// For good, where there is no trash: on a phone.
    destroy: Paths,
    rename: New,
    /// Many at once. Some may get names that others of them still have.
    rename_many: []const New,
    folder: struct { in: [:0]const u8, name: []const u8 },
    /// Takes back (or does again) what `steps` did.
    undo: struct { steps: []const Step, again: bool },
    /// Opens a drive.
    mount: Mount,
    /// Closes one, with everything written, so that it can be taken out.
    eject: Eject,
    /// Takes files out of an archive.
    extract: Extract,
    /// Makes a zip file of some.
    pack: Pack,

    pub const Extract = struct {
        from: [:0]const u8,
        sort: archive.Sort,
        /// What of it, by the paths in it; empty: everything.
        picks: Paths = &.{},
        /// How many bytes that is, where it is known.
        bytes: ?u64 = null,
        to: [:0]const u8,
        clash: Clash = .both,
        password: ?[]const u8 = null,
        /// One file, only to be looked at: it goes to the cache, and can't be changed there.
        look: bool = false,
    };
    pub const Pack = struct { from: Paths, to: [:0]const u8, name: []const u8 };
    pub const Mount = struct { block: []const u8, name: []const u8, password: ?[]const u8 = null };
    /// `path`: where it is open.
    pub const Eject = struct { block: []const u8, name: []const u8, path: [:0]const u8 };
    pub const Transfer = struct { from: Paths, to: [:0]const u8, clash: Clash = .both };
    pub const Back = struct { ref: Ref, path: [:0]const u8 };
    pub const New = struct { path: [:0]const u8, name: []const u8 };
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
    /// Why a drive couldn't be opened or closed, and what still uses it.
    why: ?drives.Why = null,
    out: drives.Out = .{},
    /// Which drive that was, or which archive.
    block: []const u8 = "",
    /// The archive has a password: this is what to ask for once more with it. `wrong`: there was one, but not that.
    locked: ?Job.Extract = null,
    wrong: bool = false,
    /// A file was taken out only to be looked at, and is to be opened now.
    look: bool = false,

    pub fn deinit(r: *Result) void {
        r.arena.deinit();
    }
};

/// Does one job here and now. `env` is for the services it may need.
pub fn run(gpa: Gpa, trash: *const trash_mod.Trash, env: sys.Environ, job: Job, progress: *fs.Progress) Result {
    var r: Result = .{ .kind = job, .arena = .init(gpa) };
    var doing: Doing = .{ .a = undefined, .trash = trash, .env = env, .r = &r, .work = undefined };
    doing.a = r.arena.allocator();
    const buffer = gpa.alloc(u8, 1 << 20) catch {
        r.trouble.add("", error.OutOfMemory);
        return r;
    };
    defer gpa.free(buffer);
    doing.work = .{ .progress = progress, .trouble = &r.trouble, .buffer = buffer };
    // It may have been stopped before its turn came.
    if (!progress.stop.load(.monotonic)) doing.all(job);
    r.steps = doing.steps.items;
    r.places = doing.places.items;
    r.stopped = progress.stop.load(.monotonic);
    return r;
}

/// Where what is only looked at lies, and what is on its way to a phone.
pub fn cache(env: sys.Environ) ?sys.Path {
    return sys.appFolder(env, "XDG_CACHE_HOME", ".cache", "buzz/opened") catch null;
}
fn openCache(env: sys.Environ) fs.Error!linux.fd_t {
    const path = cache(env) orelse return error.Failed;
    sys.makePath(path.slice(), 0o700) catch return error.Failed;
    return fs.openDir(cwd, path.z(), true);
}
/// Deletes there what is older than a day: whatever opened it has read it by then.
pub fn tidy(env: sys.Environ) void {
    const path = cache(env) orelse return;
    const dir = fs.openDir(cwd, path.z(), true) catch return;
    defer fs.close(dir);
    var now: linux.timespec = undefined;
    _ = linux.clock_gettime(.REALTIME, &now);
    var names: fs.Names = .{ .fd = dir };
    while (names.next() catch null) |e| {
        const i = fs.info(dir, e.name) catch continue;
        if (now.sec - i.mtime.sec > std.time.s_per_day) fs.dropTemp(dir, e.name);
    }
}

/// How many bytes a copy or a move will take. Only what is really copied takes time.
fn weigh(job: Job, progress: *const fs.Progress) u64 {
    const t = switch (job) {
        .copy, .move => |t| t,
        .pack => |p| {
            var sum: u64 = 0;
            for (p.from) |f| sum +|= fs.weigh(progress, cwd, f);
            return sum;
        },
        else => return 0,
    };
    const to = fs.infoAt(cwd, t.to, 0) catch null;
    var sum: u64 = 0;
    for (t.from) |p| {
        const i = fs.info(cwd, p) catch continue;
        if (job == .copy or (to != null and i.dev != to.?.dev)) sum +|= fs.weigh(progress, cwd, p);
    }
    return sum;
}

const Doing = struct {
    a: Gpa,
    trash: *const trash_mod.Trash,
    env: sys.Environ,
    r: *Result,
    work: fs.Work,
    steps: std.ArrayList(Step) = .empty,
    places: std.ArrayList([:0]const u8) = .empty,

    fn all(d: *Doing, job: Job) void {
        switch (job) {
            .copy, .move => |t| {
                d.r.asked = t.from.len;
                d.work.progress.total.store(weigh(job, d.work.progress), .monotonic);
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
            .destroy => |paths| {
                d.r.asked = paths.len;
                d.work.progress.total.store(paths.len, .monotonic);
                for (paths) |p| if (!d.one(p, d.destroy(p))) return;
            },
            .rename => |x| {
                d.r.asked = 1;
                _ = d.one(x.path, d.rename(x.path, x.name));
            },
            .rename_many => |all_| {
                d.r.asked = all_.len;
                d.work.progress.total.store(all_.len, .monotonic);
                d.renameMany(all_) catch |err| d.r.trouble.add("", err);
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
            .extract => |*x| {
                d.r.asked = 1;
                d.r.look = x.look;
                d.r.block = d.a.dupe(u8, x.from) catch "";
                const how = d.extract(x);
                how catch |err| if (err == error.Password) {
                    d.r.wrong = x.password != null;
                    var again = x.*;
                    again.password = null;
                    d.r.locked = (dupeJob(d.a, .{ .extract = again }) catch return d.r.trouble.add(x.from, error.OutOfMemory)).extract;
                    return;
                };
                _ = d.one(if (x.picks.len == 1) x.picks[0] else x.from, how);
            },
            .pack => |*p| {
                d.r.asked = 1;
                d.work.progress.total.store(weigh(job, d.work.progress), .monotonic);
                _ = d.one(p.name, d.pack(p));
            },
            .mount => |m| {
                d.drive(m.name, m.block);
                if (phones.isPhone(m.block)) {
                    if (phones.mount(d.a, d.env, m.block, d.work.progress)) |path| {
                        d.r.worked = 1;
                        d.places.append(d.a, path) catch {};
                    } else |err| d.r.why = drives.why(err);
                    return;
                }
                var bus: Bus = .{ .gpa = d.trash.gpa, .env = d.env, .which = .system, .stop = &d.work.progress.stop };
                defer bus.close();
                if (drives.mount(d.a, &bus, m.block, m.password)) |path| {
                    d.r.worked = 1;
                    d.places.append(d.a, path) catch {};
                } else |err| d.r.why = drives.why(err);
            },
            .eject => |e| {
                d.drive(e.name, e.block);
                if (phones.isPhone(e.block)) {
                    d.r.out.leaves = true;
                    if (phones.unmount(d.a, d.env, e.block, d.work.progress)) |_| {
                        d.r.worked = 1;
                    } else |err| d.r.why = drives.why(err);
                    return;
                }
                var bus: Bus = .{ .gpa = d.trash.gpa, .env = d.env, .which = .system, .patience = 60 * std.time.ns_per_s };
                defer bus.close();
                if (drives.eject(d.a, &bus, e.block, d.work.progress, &d.r.out)) |_| {
                    d.r.worked = 1;
                } else |err| d.r.why = drives.why(err);
            },
        }
    }
    /// What goes wrong leaves nothing behind: it all goes to a folder of its own first, beside where it is to be.
    fn extract(d: *Doing, x: *const Job.Extract) fs.Error!void {
        const phone = phones.on(x.to);
        const to = if (x.look or phone) try openCache(d.env) else try fs.openDir(cwd, x.to, true);
        defer fs.close(to);
        var temp_buf: [32]u8 = undefined;
        const temp = fs.tempName(&temp_buf);
        _ = try fs.ok(linux.mkdirat(to, temp, 0o700));
        var kept = false;
        defer if (!kept) fs.dropTemp(to, temp);
        var in = try fs.openDir(to, temp, false);
        defer fs.close(in);
        const stem = archive.stem(fs.baseName(x.from));
        if (x.look) {
            // Its program may show the folder it is in: that is called like the archive.
            const z = try d.a.dupeSentinel(u8, stem, 0);
            _ = try fs.ok(linux.mkdirat(in, z, 0o700));
            const inner = try fs.openDir(in, z, false);
            fs.close(in);
            in = inner;
        }
        const had = d.r.trouble.count;
        try unpack.extract(d.trash.gpa, &d.work, .{ .file = x.from, .sort = x.sort, .picks = x.picks, .password = x.password, .bytes = x.bytes }, in);

        var out: std.ArrayList([:0]const u8) = .empty;
        // Opened once more: btrfs lists only what was there when a folder was opened.
        const full = try fs.openDir(in, ".", false);
        defer fs.close(full);
        var names: fs.Names = .{ .fd = full };
        while (try names.next()) |e| try out.append(d.a, try d.a.dupeSentinel(u8, e.name, 0));
        if (out.items.len == 0 and d.r.trouble.count != had) return error.Failed;
        if (x.look) {
            for (out.items) |name| {
                if (!(try fs.info(in, name)).is(linux.S.IFREG)) continue;
                // What they changed here would be lost: only a copy of their own can be.
                _ = linux.fchmodat(in, name, 0o444);
                try d.places.append(d.a, try fs.joinPath(d.a, try d.pathTo(in, ""), name));
            }
            if (d.places.items.len == 0) return error.NotFound;
            kept = true;
            return;
        }
        // Many things from the top of an archive would lie among those that are there: they get a folder.
        const folder_ = x.picks.len == 0 and out.items.len != 1;
        if (phone) {
            const w = d.writer();
            if (folder_) {
                if (!fs.goodName(stem)) return error.BadName;
                try fs.rename(to, temp, to, try d.a.dupeSentinel(u8, stem, 0));
            }
            const from = try d.pathTo(to, if (folder_) stem else temp);
            defer if (folder_) fs.erase(&d.work, cwd, from) catch {};
            if (folder_) return d.places.append(d.a, try w.copy(from, x.to));
            for (out.items) |name| {
                const new = try w.copy(try fs.joinPath(d.a, from, name), x.to);
                try d.places.append(d.a, new);
            }
            return;
        }
        if (folder_) {
            _ = linux.fchmod(in, 0o755);
            try d.put(to, temp, x.to, stem, true, .both);
            kept = true;
            return;
        }
        for (out.items) |name| try d.put(in, name, x.to, name, (try fs.info(in, name)).isDir(), x.clash);
    }
    fn pathTo(d: *Doing, dir: linux.fd_t, name: []const u8) fs.Error![:0]const u8 {
        var link: [40]u8 = undefined;
        var buf: [linux.PATH_MAX]u8 = undefined;
        const n = try fs.ok(linux.readlinkat(cwd, std.fmt.bufPrintSentinel(&link, "/proc/self/fd/{d}", .{dir}, 0) catch unreachable, &buf, buf.len));
        return if (name.len == 0) d.a.dupeSentinel(u8, buf[0..n], 0) else fs.joinPath(d.a, buf[0..n], name);
    }
    /// Gives what lies ready as `name` in `from` its place in `folder_path`.
    fn put(d: *Doing, from: linux.fd_t, name: [:0]const u8, folder_path: [:0]const u8, want: []const u8, is_folder: bool, clash: Clash) fs.Error!void {
        const to = try fs.openDir(cwd, folder_path, true);
        defer fs.close(to);
        var buf: [256]u8 = undefined;
        var got: []const u8 = try fs.settle(from, name, to, want, is_folder, true, &buf);
        if (clash == .replace and !std.mem.eql(u8, got, want)) {
            if (d.discard(try fs.joinPath(d.a, folder_path, want))) {
                if (fs.rename(to, try d.a.dupeSentinel(u8, got, 0), to, try d.a.dupeSentinel(u8, want, 0))) {
                    got = want;
                } else |_| {}
            } else |err| d.r.trouble.add(want, err);
        }
        const new = try fs.joinPath(d.a, folder_path, got);
        try d.steps.append(d.a, .{ .made = .{ .path = new, .id = idOf(new) } });
        try d.places.append(d.a, new);
    }
    fn pack(d: *Doing, p: *const Job.Pack) fs.Error!void {
        if (!fs.goodName(p.name)) return error.BadName;
        const to = try fs.openDir(cwd, p.to, true);
        defer fs.close(to);
        var temp_buf: [32]u8 = undefined;
        const temp = fs.tempName(&temp_buf);
        const out: linux.fd_t = @intCast(try fs.ok(linux.openat(to, temp, .{ .ACCMODE = .WRONLY, .CREAT = true, .EXCL = true, .CLOEXEC = true }, 0o666)));
        defer fs.close(out);
        errdefer _ = linux.unlinkat(to, temp, 0);
        const had = d.r.trouble.count;
        try unpack.pack(d.trash.gpa, &d.work, p.from, out);
        // An archive that lacks something would be trusted as if it had all.
        if (d.r.trouble.count != had) return error.Failed;
        try d.put(to, temp, p.to, p.name, false, .both);
    }

    fn drive(d: *Doing, name: []const u8, block: []const u8) void {
        d.r.asked = 1;
        d.r.name = d.a.dupe(u8, name) catch "";
        d.r.block = d.a.dupe(u8, block) catch "";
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

    fn writer(d: *Doing) phones.Writer {
        return .{ .a = d.a, .env = d.env, .work = &d.work };
    }
    /// Onto a phone. A phone has no trash, so none of this can be taken back.
    fn send(d: *Doing, moving: bool, path: [:0]const u8, t: Job.Transfer) fs.Error!void {
        const w = d.writer();
        const there = try fs.joinPath(d.a, t.to, fs.baseName(path));
        const here = std.mem.eql(u8, there, path);
        if (here and moving) return d.places.append(d.a, try d.a.dupeSentinel(u8, path, 0));
        const old = t.clash == .replace and !here and fs.exists(cwd, there);
        // Not a folder that the thing itself is in.
        if (old and fs.isIn(path, there)) return error.IntoItself;
        const had = d.r.trouble.count;
        var new = try w.copy(path, t.to);
        // What didn't all arrive stays where it was, and so does the old one.
        if (d.r.trouble.count != had) return error.Failed;
        if (old) {
            try fs.erase(&d.work, cwd, there);
            new = w.rename(new, fs.baseName(path)) catch new;
        }
        try d.places.append(d.a, new);
        if (moving) try fs.erase(&d.work, cwd, path);
    }

    fn transfer(d: *Doing, moving: bool, path: [:0]const u8, t: Job.Transfer) fs.Error!void {
        if (phones.on(t.to)) return d.send(moving, path, t);
        const from = try d.place(path);
        defer fs.close(from.dir);
        const to = try fs.openDir(cwd, t.to, true);
        defer fs.close(to);
        const a = try fs.infoAt(from.dir, "", linux.AT.EMPTY_PATH);
        const b = try fs.infoAt(to, "", linux.AT.EMPTY_PATH);
        const here = a.dev == b.dev and a.ino == b.ino;
        // Moved to where it is already: done.
        if (here and moving) return d.places.append(d.a, try d.a.dupeSentinel(u8, path, 0));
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
        // Taken off a phone, it can't go back there the same way.
        if (!moving or !phones.on(path)) try d.steps.append(d.a, if (moving) .{ .moved = .{ .from = try d.a.dupeSentinel(u8, path, 0), .to = new, .id = idOf(new), .was = was, .folder = isFolder(new) } } else .{ .made = .{ .path = new, .id = idOf(new) } });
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

    fn destroy(d: *Doing, path: [:0]const u8) fs.Error!void {
        try d.stopped();
        const had = d.r.trouble.count;
        fs.erase(&d.work, cwd, path) catch |err| return if (d.r.trouble.count != had) error.Failed else err;
        _ = d.work.progress.done.fetchAdd(1, .monotonic);
    }

    fn rename(d: *Doing, path: [:0]const u8, name: []const u8) fs.Error!void {
        if (!fs.goodName(name)) return error.BadName;
        if (phones.on(path)) return d.places.append(d.a, try d.writer().rename(path, name));
        const at = try d.place(path);
        defer fs.close(at.dir);
        if (std.mem.eql(u8, at.name, name)) return;
        const z = try d.a.dupeSentinel(u8, name, 0);
        try fs.rename(at.dir, at.name, at.dir, z);
        const new = try fs.joinPath(d.a, at.parent, name);
        try d.steps.append(d.a, .{ .moved = .{ .from = try d.a.dupeSentinel(u8, path, 0), .to = new, .id = idOf(new) } });
        try d.places.append(d.a, new);
    }

    /// Each file whose new name another one of them still has waits for that one. Where they wait for each other in a
    /// ring, one of them steps aside, under a name that can be read, should it all end there.
    fn renameMany(d: *Doing, all_: []const Job.New) error{OutOfMemory}!void {
        const n = all_.len;
        const from = try d.a.alloc([:0]const u8, n);
        const to = try d.a.alloc([]const u8, n);
        var at: std.StringHashMapUnmanaged(usize) = .empty;
        for (all_, from, to, 0..) |x, *f, *t, i| {
            f.* = x.path;
            t.* = try fs.joinPath(d.a, fs.parentPath(x.path) orelse "/", x.name);
            try at.put(d.a, f.*, i);
        }
        const state = try d.a.alloc(enum { ahead, waits, done }, n);
        @memset(state, .ahead);
        // What is deepest goes first: a folder's new name changes the path of all that is in it.
        const order = try d.a.alloc(usize, n);
        for (order, 0..) |*o, i| o.* = i;
        std.mem.sort(usize, order, from, struct {
            fn deeper(paths: []const [:0]const u8, x: usize, y: usize) bool {
                return std.mem.countScalar(u8, paths[x], '/') > std.mem.countScalar(u8, paths[y], '/');
            }
        }.deeper);
        var chain: std.ArrayList(usize) = .empty;
        for (order) |first| {
            if (state[first] != .ahead) continue;
            d.stopped() catch return;
            state[first] = .waits;
            try chain.append(d.a, first);
            while (true) {
                const last = chain.items[chain.items.len - 1];
                const j = at.get(to[last]) orelse break;
                if (j == last or state[j] == .done) break;
                if (state[j] == .waits) {
                    if (d.aside(from[j])) |new| from[j] = new else |err| d.r.trouble.add(from[j], err);
                    break;
                }
                state[j] = .waits;
                try chain.append(d.a, j);
            }
            while (chain.pop()) |i| {
                state[i] = .done;
                if (!d.one(from[i], d.rename(from[i], all_[i].name))) return;
                _ = d.work.progress.done.fetchAdd(1, .monotonic);
            }
        }
    }
    fn aside(d: *Doing, path: [:0]const u8) fs.Error![:0]const u8 {
        if (phones.on(path)) {
            const w = d.writer();
            return w.rename(path, fs.baseName(try w.free(fs.parentPath(path).?, fs.baseName(path), isFolder(path))));
        }
        const place_ = try d.place(path);
        defer fs.close(place_.dir);
        const is_folder = isFolder(path);
        var buf: [256]u8 = undefined;
        var want: [:0]const u8 = place_.name;
        while (true) {
            want = try d.a.dupeSentinel(u8, fs.nextName(&buf, want, is_folder), 0);
            if (fs.rename(place_.dir, place_.name, place_.dir, want)) |_| break else |err| if (err != error.Exists) return err;
        }
        const new = try fs.joinPath(d.a, place_.parent, want);
        try d.steps.append(d.a, .{ .moved = .{ .from = try d.a.dupeSentinel(u8, path, 0), .to = new, .id = idOf(new) } });
        return new;
    }

    fn folder(d: *Doing, in: [:0]const u8, name: []const u8) fs.Error!void {
        if (!fs.goodName(name)) return error.BadName;
        const dir = try fs.openDir(cwd, in, true);
        defer fs.close(dir);
        var buf: [256]u8 = undefined;
        var want: [:0]const u8 = try d.a.dupeSentinel(u8, name, 0);
        // A phone would make a second one of that name.
        if (phones.on(in)) want = try d.a.dupeSentinel(u8, fs.baseName(try d.writer().free(in, name, true)), 0);
        while (true) {
            if (fs.ok(linux.mkdirat(dir, want, 0o777))) |_| break else |err| if (err != error.Exists) return err;
            want = try d.a.dupeSentinel(u8, fs.nextName(&buf, want, true), 0);
        }
        const new = try fs.joinPath(d.a, in, want);
        if (!phones.on(in)) try d.steps.append(d.a, .{ .made = .{ .path = new, .id = idOf(new) } });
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
        .destroy => |p| return .{ .destroy = try dupePaths(a, p) },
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
        .rename_many => |all| {
            const out = try a.alloc(Job.New, all.len);
            for (out, all) |*o, x| o.* = .{ .path = try a.dupeSentinel(u8, x.path, 0), .name = try a.dupe(u8, x.name) };
            return .{ .rename_many = out };
        },
        .folder => |x| return .{ .folder = .{ .in = try a.dupeSentinel(u8, x.in, 0), .name = try a.dupe(u8, x.name) } },
        .undo => |u| return .{ .undo = .{ .steps = try Step.dupe(a, u.steps), .again = u.again } },
        .mount => |m| return .{ .mount = .{ .block = try a.dupe(u8, m.block), .name = try a.dupe(u8, m.name), .password = if (m.password) |p| try a.dupe(u8, p) else null } },
        .extract => |x| return .{ .extract = .{
            .from = try a.dupeSentinel(u8, x.from, 0),
            .sort = x.sort,
            .picks = try dupePaths(a, x.picks),
            .bytes = x.bytes,
            .to = try a.dupeSentinel(u8, x.to, 0),
            .clash = x.clash,
            .password = if (x.password) |p| try a.dupe(u8, p) else null,
            .look = x.look,
        } },
        .pack => |p| return .{ .pack = .{ .from = try dupePaths(a, p.from), .to = try a.dupeSentinel(u8, p.to, 0), .name = try a.dupe(u8, p.name) } },
        .eject => |e| return .{ .eject = .{ .block = try a.dupe(u8, e.block), .name = try a.dupe(u8, e.name), .path = try a.dupeSentinel(u8, e.path, 0) } },
    }
}

/// Does jobs, each on a thread of its own, and writes `wake` (an eventfd) after each. They begin in the order they came,
/// and several go on at once where they don't get in each other's way (`Worker.may`).
pub const Worker = struct {
    gpa: Gpa,
    trash: *const trash_mod.Trash,
    env: sys.Environ = .empty,
    wake: linux.fd_t,
    io: std.Io,

    mutex: std.Io.Mutex = .init,
    /// A job came or went, or may go on.
    more: std.Io.Condition = .init,
    /// Those that aren't done, the oldest first.
    held: std.ArrayList(*Held) = .empty,
    results: std.ArrayList(Result) = .empty,
    last: u32 = 0,

    pub const Held = struct {
        id: u32,
        arena: std.heap.ArenaAllocator,
        job: Job,
        /// What it touches, and would have to itself.
        paths: []const []const u8,
        /// So many of them, the first ones, it only reads.
        reads: usize = 0,
        /// The disks it keeps busy: none for one that only changes names, null while nobody has looked.
        disks: ?[]const u64 = null,
        /// They don't want to wait for the disk.
        eager: bool = false,
        /// When it began; null: it waits.
        since: ?u64 = null,
        progress: fs.Progress = .{},
        thread: ?std.Thread = null,

        fn drives(h: *const Held) bool {
            return h.job == .mount or h.job == .eject;
        }
        fn long(h: *const Held) bool {
            return if (h.disks) |d| d.len > 0 else copies(h.job);
        }
    };

    /// Gives it a job to do.
    pub fn add(w: *Worker, job: Job) !void {
        const h = try w.gpa.create(Held);
        errdefer w.gpa.destroy(h);
        h.* = .{ .id = undefined, .arena = .init(w.gpa), .job = undefined, .paths = &.{} };
        errdefer h.arena.deinit();
        const a = h.arena.allocator();
        h.job = try dupeJob(a, job);
        h.paths = try pathsOf(a, h.job);
        h.reads = switch (h.job) {
            .copy => |t| t.from.len,
            .pack => |p| p.from.len,
            .extract => 1,
            else => 0,
        };
        if (!copies(h.job)) h.disks = &.{};
        w.mutex.lockUncancelable(w.io);
        defer w.mutex.unlock(w.io);
        w.last +%= 1;
        h.id = w.last;
        // There is room for its result, so that none is lost.
        try w.results.ensureUnusedCapacity(w.gpa, w.held.items.len + 1);
        try w.held.append(w.gpa, h);
        errdefer _ = w.held.pop();
        h.thread = try std.Thread.spawn(.{ .stack_size = 8 << 20 }, go, .{ w, h });
    }

    fn go(w: *Worker, h: *Held) void {
        // A disk that doesn't answer keeps only this thread.
        if (h.disks == null) {
            const disks = disksOf(h.arena.allocator(), h.job);
            // How much it is can be told while it waits.
            h.progress.total.store(weigh(h.job, &h.progress), .monotonic);
            w.mutex.lockUncancelable(w.io);
            h.disks = disks;
            w.more.broadcast(w.io);
            w.mutex.unlock(w.io);
        }
        w.mutex.lockUncancelable(w.io);
        while (!w.may(h) and !h.progress.stop.load(.monotonic)) w.more.waitUncancelable(w.io, &w.mutex);
        h.since = sys.monoNs();
        w.mutex.unlock(w.io);

        const r = run(w.gpa, w.trash, w.env, h.job, &h.progress);
        if (switch (h.job) {
            .mount => |m| m.password,
            .extract => |x| x.password,
            else => null,
        }) |p| std.crypto.secureZero(u8, @constCast(p));

        w.mutex.lockUncancelable(w.io);
        for (w.held.items, 0..) |x, i| if (x == h) {
            _ = w.held.orderedRemove(i);
            break;
        };
        w.results.appendAssumeCapacity(r);
        w.more.broadcast(w.io);
        // Nobody else has it any more. The window never waits for the thread itself.
        h.thread.?.detach();
        h.arena.deinit();
        w.gpa.destroy(h);
        sys.wake(w.wake);
        w.mutex.unlock(w.io);
    }

    /// Whether `h` can begin: nothing that came before it touches the same files; of those that only change names, one goes
    /// after the other; and a disk copies one thing at a time, as two at once are slower than one after the other.
    pub fn may(w: *const Worker, h: *const Held) bool {
        for (w.held.items) |x| {
            if (x == h) return true;
            if (overlap(x, h)) return false;
            // A drive may take as long as somebody needs to type a password.
            if (x.long() != h.long() or x.drives() or h.drives()) continue;
            if (!h.long()) return false;
            if (h.eager or x.progress.pause.load(.monotonic) != 0) continue;
            const mine = h.disks orelse return false;
            for (x.disks orelse return false) |d| if (std.mem.findScalar(u64, mine, d) != null) return false;
        }
        return true;
    }
    fn overlap(a: *const Held, b: *const Held) bool {
        for (a.paths, 0..) |x, i| for (b.paths, 0..) |y, j| {
            if (i < a.reads and j < b.reads) continue;
            if (fs.isIn(x, y) or fs.isIn(y, x)) return true;
        };
        return false;
    }

    /// A finished job's result, oldest first. The caller deinits it.
    pub fn take(w: *Worker) ?Result {
        w.mutex.lockUncancelable(w.io);
        defer w.mutex.unlock(w.io);
        return if (w.results.items.len > 0) w.results.orderedRemove(0) else null;
    }

    /// A job as it is now.
    pub const Now = struct {
        id: u32,
        kind: std.meta.Tag(Job),
        since: ?u64,
        done: u64,
        total: u64,
        paused: bool,
        /// It waits only for a disk that is busy: they may have it begin all the same.
        for_disk: bool,
        /// What it is called: the one thing, or how many.
        name: Name,
        /// The folder it goes to.
        to: Name,
        /// The drive it opens or lets go of.
        drive: Name = .{},
        count: usize,

        pub const Name = struct {
            buf: [256]u8 = undefined,
            len: usize = 0,

            fn of(s: []const u8) Name {
                var n: Name = .{ .len = @min(s.len, 256) };
                @memcpy(n.buf[0..n.len], s[0..n.len]);
                return n;
            }
            pub fn text(n: *const Name) []const u8 {
                return n.buf[0..n.len];
            }
        };

        /// How much of it is done, 0 to 1; null while that isn't known.
        pub fn part(n: *const Now) ?f32 {
            return if (n.total == 0) null else @floatCast(@min(1, @as(f64, @floatFromInt(n.done)) / @as(f64, @floatFromInt(n.total))));
        }
        /// Whether it is counted in bytes, and there is a speed to tell.
        pub fn bytes(n: *const Now) bool {
            return switch (n.kind) {
                .copy, .move, .extract, .pack => true,
                else => false,
            };
        }
    };
    /// So many are told of at most.
    pub const most = 24;

    /// The jobs that aren't done, the oldest first.
    pub fn list(w: *Worker, out: *[most]Now) []const Now {
        w.mutex.lockUncancelable(w.io);
        defer w.mutex.unlock(w.io);
        const n = @min(out.len, w.held.items.len);
        for (w.held.items[0..n], out[0..n]) |h, *o| {
            const from: []const []const u8 = switch (h.job) {
                .copy, .move, .rename_many => h.paths[0 .. h.paths.len / 2],
                .extract, .pack => h.paths[0..h.reads],
                else => h.paths,
            };
            o.* = .{
                .id = h.id,
                .kind = h.job,
                .since = h.since,
                .done = h.progress.done.load(.monotonic),
                .total = h.progress.total.load(.monotonic),
                .paused = h.progress.pause.load(.monotonic) != 0,
                .for_disk = h.since == null and h.long() and for (w.held.items) |x| {
                    if (x == h) break true;
                    if (overlap(x, h)) break false;
                } else true,
                .name = switch (h.job) {
                    .mount => |m| .of(m.name),
                    .eject => |e| .of(e.name),
                    else => if (from.len > 0) .of(fs.baseName(from[0])) else .{},
                },
                .to = switch (h.job) {
                    .copy, .move => |t| .of(t.to),
                    .extract => |x| .of(x.to),
                    .pack => |p| .of(p.to),
                    else => .{},
                },
                .drive = switch (h.job) {
                    .mount => |m| .of(m.block),
                    .eject => |e| .of(e.block),
                    else => .{},
                },
                .count = if (h.drives()) 1 else from.len,
            };
        }
        return out[0..n];
    }
    /// Whether anything is going on, or waits.
    pub fn busy(w: *Worker) bool {
        w.mutex.lockUncancelable(w.io);
        defer w.mutex.unlock(w.io);
        return w.held.items.len > 0;
    }

    /// Stops job `id`; what it had finished stays, and can be undone.
    pub fn stop(w: *Worker, id: u32) void {
        w.mutex.lockUncancelable(w.io);
        defer w.mutex.unlock(w.io);
        if (w.find(id)) |h| h.progress.end();
        w.more.broadcast(w.io);
    }
    /// Has job `id` wait, or go on. While it waits, the next one on its disk may begin.
    pub fn pause(w: *Worker, id: u32, wait: bool) void {
        w.mutex.lockUncancelable(w.io);
        defer w.mutex.unlock(w.io);
        if (w.find(id)) |h| h.progress.hold(wait);
        w.more.broadcast(w.io);
    }
    /// Job `id` no longer waits for its disk.
    pub fn hurry(w: *Worker, id: u32) void {
        w.mutex.lockUncancelable(w.io);
        defer w.mutex.unlock(w.io);
        if (w.find(id)) |h| h.eager = true;
        w.more.broadcast(w.io);
    }
    fn find(w: *const Worker, id: u32) ?*Held {
        for (w.held.items) |h| if (h.id == id) return h;
        return null;
    }

    /// Waits until everything asked for is done, also what was paused: closing the window must not cut a copy short.
    pub fn deinit(w: *Worker) void {
        w.mutex.lockUncancelable(w.io);
        for (w.held.items) |h| if (h.job == .mount) h.progress.end() else h.progress.hold(false);
        while (w.held.items.len > 0) w.more.waitUncancelable(w.io, &w.mutex);
        w.mutex.unlock(w.io);
        w.held.deinit(w.gpa);
        for (w.results.items) |*r| r.deinit();
        w.results.deinit(w.gpa);
    }
};

/// Whether it reads and writes whole files, or may have to.
fn copies(job: Job) bool {
    return switch (job) {
        .copy, .move, .extract, .pack => true,
        else => false,
    };
}

/// The files a job touches, and where it puts them: for a copy or a move the ones it takes, and then as many it makes.
fn pathsOf(a: Gpa, job: Job) error{OutOfMemory}![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    switch (job) {
        .copy, .move => |t| {
            for (t.from) |p| try out.append(a, p);
            for (t.from) |p| try out.append(a, try fs.joinPath(a, t.to, fs.baseName(p)));
        },
        .discard, .destroy => |paths| for (paths) |p| try out.append(a, p),
        .restore => |backs| for (backs) |b| try out.append(a, b.path),
        .erase => |refs| for (refs) |r| try out.append(a, r.name),
        .rename => |x| {
            try out.append(a, x.path);
            try out.append(a, try fs.joinPath(a, fs.parentPath(x.path) orelse "/", x.name));
        },
        .rename_many => |all| {
            for (all) |x| try out.append(a, x.path);
            for (all) |x| try out.append(a, try fs.joinPath(a, fs.parentPath(x.path) orelse "/", x.name));
        },
        .folder => |x| try out.append(a, try fs.joinPath(a, x.in, x.name)),
        .undo => |u| for (u.steps) |s| switch (s) {
            .made => |m| try out.append(a, m.path),
            .moved => |m| for ([_][]const u8{ m.from, m.to }) |p| try out.append(a, p),
            .discarded => |d| try out.append(a, d.path),
        },
        .mount => {},
        .eject => |e| try out.append(a, e.path),
        .extract => |x| {
            try out.append(a, x.from);
            for (x.picks) |p| try out.append(a, try fs.joinPath(a, x.to, fs.baseName(p)));
            if (x.picks.len == 0) try out.append(a, try fs.joinPath(a, x.to, archive.stem(fs.baseName(x.from))));
        },
        .pack => |p| {
            for (p.from) |f| try out.append(a, f);
            try out.append(a, try fs.joinPath(a, p.to, p.name));
        },
    }
    return out.items;
}

/// The disks a job reads and writes; none where it only changes names.
fn disksOf(a: Gpa, job: Job) []const u64 {
    const t: Job.Transfer = switch (job) {
        .copy, .move => |t| t,
        .extract => |x| .{ .from = a.dupe([:0]const u8, &.{x.from}) catch return &.{}, .to = x.to },
        .pack => |p| .{ .from = p.from, .to = p.to },
        else => return &.{},
    };
    var out: std.ArrayList(u64) = .empty;
    const to = (fs.infoAt(cwd, t.to, 0) catch return &.{}).dev;
    for (t.from) |p| {
        const from = (fs.info(cwd, p) catch continue).dev;
        if (job == .move and from == to) continue;
        for ([_]u64{ to, from }) |d| if (std.mem.findScalar(u64, out.items, d) == null) out.append(a, d) catch {};
    }
    return out.items;
}
