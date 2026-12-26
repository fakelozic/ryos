//! Recovery copies: the unsaved text of every changed file, kept in folio's own folder while it is
//! being written, so a crash, a kill or a dead session loses at most the last moments of typing.
//!
//! **Where.** `$XDG_STATE_HOME/folio/recovery/<pid>-<random>/`, one folder per running folio, made
//! at the first unsaved edit, private to its owner. `lock` in it is locked (flock) for as long as
//! that folio lives, however it ends. So a folder whose lock is free belongs to one that is gone:
//! its texts are put back when folio starts next (`scan`).
//!
//! **When.** `delay` after the first edit a copy lacks (a second for a note, more for a very big
//! text), then again as long as edits come. The text is copied on the UI thread, which takes far
//! less than a frame for a note, and written by one worker thread: a slow disk never holds up
//! typing. The thread starts with the first copy.
//!
//! **Whole or not at all.** A copy is written under another name, synced, then renamed. Its first
//! lines say how long the text is and give its hash, so a damaged one is never offered as good.
//!
//! **Gone** when the file is saved, undone to what is saved, or thrown away. Closing the window keeps it. Folio can die just
//! after a save and before that, so each save first notes beside the copy what the file will hold (`saving`).

const std = @import("std");
const zui = @import("zui");
const core = @import("core");
const Entries = @import("workspace/entries.zig").Entries;
const escape = @import("workspace/escape.zig");

const linux = std.os.linux;
const os = zui.os;
const sys = os.sys;
const Document = core.Document;

const Recovery = @This();

const magic = "folio recovery 1";
const mark_magic = "folio saved 1";
/// After a copy that couldn't be written, the next try.
const again_ns: u64 = 5 * std.time.ns_per_s;

/// How long an edit may be without a copy: a second, and one more for each 8 MiB of text, which has
/// to be written whole each time.
pub fn delay(len: usize) u64 {
    return std.time.ns_per_s * (1 + len / (8 << 20));
}

/// What a file was when its unsaved text began. If it is another at the start, folio asks.
pub const Base = union(enum) {
    /// A copy of a folio that didn't write it down.
    unknown,
    /// There was no file.
    none,
    hash: u64,
};

/// What one document's copy is. It lives in the tab.
pub const Slot = struct {
    /// Names the copy; 0: there has been none.
    id: u32 = 0,
    /// The document's version in the copy (written, or on its way); null: it has to be written again.
    version: ?u64 = null,
    /// There may be a copy on the disk, of whatever version and name.
    there: bool = false,
    /// Since when there are edits the copy lacks (monotonic ns).
    since: ?u64 = null,
    /// The worker is done with this slot once it has done this many jobs.
    ticket: u32 = 0,
    /// How often the text was about to be saved. A copy says after how many of these it was made.
    saves: u32 = 0,
    /// For the next copy.
    base: Base = .unknown,
};

/// A failed write, for the app to show.
pub const Trouble = struct { ticket: u32, name: []const u8 };

const Job = union(enum) {
    write: Text,
    remove: u32,
    stop,

    const Text = struct {
        id: u32,
        /// The header's own part (`headerOf`), then the text; both from `gpa`.
        head: []u8,
        text: []u8,

        fn free(t: Text, gpa: std.mem.Allocator) void {
            gpa.free(t.head);
            gpa.free(t.text);
        }
    };
};

/// Failure injection for tests: the call that fails, or at which the process is taken to have died.
pub const Faults = struct {
    calls: u32 = 0,
    fail: ?u32 = null,
    crash: ?u32 = null,
    crashed: bool = false,
};

gpa: std.mem.Allocator,
/// `folio/recovery`; null without a home folder, and then there are no copies.
root: ?sys.Path,
/// This process's folder in it, once made, and its lock.
folder: ?sys.Path = null,
lock: sys.fd_t = -1,
next_id: u32 = 1,
thread: ?std.Thread = null,
jobs: os.Queue(Job, 256) = .{},
bell: os.sync.Bell = .{ .fd = -1 },
/// Jobs given out, and done.
given: u32 = 0,
done: os.sync.Counter = .{},
/// What went wrong with writes, and a wake for the loop when one ends.
troubles: os.Queue(Trouble, 16) = .{},
faults: ?*Faults = null,

pub fn init(gpa: std.mem.Allocator, env: sys.Environ) Recovery {
    const base = sys.appFolder(env, "XDG_STATE_HOME", ".local/state", "folio") catch null;
    return .{
        .gpa = gpa,
        .root = if (base) |b| sys.Path.join(&.{ b.slice(), "recovery" }) catch null else null,
    };
}

/// Ends the worker once it has done everything. The folder goes with it when no copy is left.
pub fn deinit(r: *Recovery) void {
    if (r.thread) |t| {
        r.push(.stop);
        t.join();
        r.bell.close();
    }
    r.troubles.closeWake();
    if (r.folder) |*f| removeFolder(f.slice());
    if (r.lock >= 0) sys.close(r.lock);
    r.* = undefined;
}

// ── While editing ──

/// After anything that may have changed `doc`: starts the clock for a new edit, and drops the copy
/// of a text that is saved.
pub fn note(r: *Recovery, s: *Slot, doc: *const Document, now: u64) void {
    if (r.root == null) return;
    if (!doc.dirty()) return r.forget(s);
    if (s.version == doc.version) {
        s.since = null;
    } else if (s.since == null) s.since = now;
}

/// Writes the copy if it is time. Returns when it will be, or null. `path` is the file's, absolute,
/// or empty for a text that has none yet.
pub fn tick(r: *Recovery, s: *Slot, doc: *const Document, path: []const u8, now: u64) ?u64 {
    const since = s.since orelse return null;
    if (!doc.dirty()) {
        s.since = null;
        return null;
    }
    const due = since +| delay(doc.len());
    if (now < due) return due;
    // One at a time: a slow disk gets the newest text next, not every one between.
    if (r.busy(s)) return now + 100 * std.time.ns_per_ms;
    r.store(s, doc, path) catch |err| {
        _ = r.troubles.push(.{ .ticket = s.ticket, .name = @errorName(err) });
        s.since = now +| again_ns;
        return s.since.? +| delay(doc.len());
    };
    return null;
}

/// A write that failed, once each. `retry` puts it off for the slot it was for.
pub fn trouble(r: *Recovery) ?Trouble {
    return r.troubles.pop();
}

/// Tries the copy of `s` again later if `t` was about it.
pub fn retry(s: *Slot, t: Trouble, now: u64) void {
    if (s.id == 0 or t.ticket != s.ticket) return;
    s.version = null;
    s.since = now +| again_ns;
}

/// The file has another name now: the copy has to say so.
pub fn renamed(s: *Slot, now: u64) void {
    if (s.version == null) return;
    s.version = null;
    s.since = now;
}

pub fn busy(r: *const Recovery, s: *const Slot) bool {
    return s.id != 0 and !os.sync.Counter.reached(r.done.get(), s.ticket);
}

/// `doc` is about to be written to `path`: notes beside its copy what that file will hold then. If folio dies
/// before `forget`, the copy from before the save isn't offered: restoring it would take newer words away.
/// Without the note it is, which only asks once too often.
pub fn saving(r: *Recovery, s: *Slot, doc: *const Document, path: []const u8) void {
    // Also when a copy is only about to go.
    if (!s.there and !r.busy(s)) return;
    r.mark(s, doc, path) catch return;
    s.saves += 1;
}

fn mark(r: *Recovery, s: *const Slot, doc: *const Document, path: []const u8) !void {
    const parts = doc.bytes(.{ .start = 0, .end = doc.len() });
    const text = try std.fmt.allocPrint(r.gpa, mark_magic ++ "\nsaves {d}\nhash {x:0>16}\npath {f}\n", .{ s.saves + 1, core.disk.hash(&.{ if (doc.bom) "\xEF\xBB\xBF" else "", parts[0], parts[1] }), escape.Escaped{ .bytes = path } });
    defer r.gpa.free(text);
    const folder = r.folder.?;
    const new = try sys.Path.join(&.{ folder.slice(), "saved.new" });
    try sys.removeIfThere(new.z());
    {
        const fd = try sys.open(new.z(), .{ .ACCMODE = .WRONLY, .CREAT = true, .EXCL = true, .NOFOLLOW = true }, 0o600);
        defer sys.close(fd);
        try sys.writeAll(fd, text);
    }
    var buf: [24]u8 = undefined;
    const to = try sys.Path.join(&.{ folder.slice(), std.fmt.bufPrint(&buf, "{d}.saved", .{s.id}) catch unreachable });
    try sys.rename(new.z(), to.z());
}

/// The text is safe elsewhere, or not wanted: its copy goes.
pub fn forget(r: *Recovery, s: *Slot) void {
    s.since = null;
    s.version = null;
    // Also one with the file's old name, or older than a write that failed.
    if (!s.there) return;
    s.there = false;
    // By the worker: a busy disk can take seconds for it, and this may be a key's answer.
    r.push(.{ .remove = s.id });
    s.ticket = r.given;
}

/// Folio has to stop: makes sure `s`'s text is in its copy, on the disk. False when it couldn't be
/// kept.
pub fn keepNow(r: *Recovery, s: *Slot, doc: *const Document, path: []const u8) bool {
    if (r.root == null) return false;
    for (0..2) |_| {
        if (s.version != doc.version) r.store(s, doc, path) catch return false;
        r.done.waitFor(s.ticket);
        if (r.holds(s, doc)) return true;
        s.version = null;
    }
    return false;
}

/// Whether the copy of `s` is there with exactly the text of `doc`.
fn holds(r: *Recovery, s: *const Slot, doc: *const Document) bool {
    const path = copyPath(r.folder.?.slice(), s.id) catch return false;
    const found = (r.look(path) catch return false) orelse return false;
    defer {
        r.gpa.free(found.copy);
        r.gpa.free(found.path);
    }
    const parts = doc.bytes(.{ .start = 0, .end = doc.len() });
    return found.hash == core.disk.hash(&.{ if (doc.bom) "\xEF\xBB\xBF" else "", parts[0], parts[1] });
}

fn store(r: *Recovery, s: *Slot, doc: *const Document, path: []const u8) !void {
    try r.start();
    var buf: [32]u8 = undefined;
    const base = if (path.len == 0) "" else switch (s.base) {
        .unknown => "",
        .none => "base none\n",
        .hash => |h| std.fmt.bufPrint(&buf, "base {x:0>16}\n", .{h}) catch unreachable,
    };
    const head = try std.fmt.allocPrint(r.gpa, magic ++ "\npath {f}\n{s}saves {d}\n", .{ escape.Escaped{ .bytes = path }, base, s.saves });
    errdefer r.gpa.free(head);
    const bom: []const u8 = if (doc.bom) "\xEF\xBB\xBF" else "";
    const parts = doc.bytes(.{ .start = 0, .end = doc.len() });
    const text = try r.gpa.alloc(u8, bom.len + parts[0].len + parts[1].len);
    @memcpy(text[0..bom.len], bom);
    @memcpy(text[bom.len..][0..parts[0].len], parts[0]);
    @memcpy(text[bom.len + parts[0].len ..], parts[1]);
    if (s.id == 0) {
        s.id = r.next_id;
        r.next_id += 1;
    }
    r.push(.{ .write = .{ .id = s.id, .head = head, .text = text } });
    s.ticket = r.given;
    s.version = doc.version;
    s.there = true;
    s.since = null;
}

fn push(r: *Recovery, job: Job) void {
    // Full only with hundreds of files closed at once: the worker takes one soon.
    while (!r.jobs.push(job)) sys.sleepNs(std.time.ns_per_ms);
    r.given +%= 1;
    r.bell.ring();
}

/// The folder and the worker, at the first copy.
fn start(r: *Recovery) !void {
    if (r.folder == null) try r.makeFolder();
    if (r.thread != null) return;
    r.bell = try .open();
    errdefer {
        r.bell.close();
        r.bell.fd = -1;
    }
    r.thread = try .spawn(.{ .stack_size = 1 << 20 }, work, .{r});
}

fn makeFolder(r: *Recovery) !void {
    const root = r.root orelse return error.NoHome;
    try sys.makePath(root.slice(), 0o700);
    // Its folder's name has to outlast a power cut too, not only what is in it.
    defer if (sys.open(root.z(), .{ .ACCMODE = .RDONLY, .DIRECTORY = true }, 0)) |fd| {
        sys.fsync(fd) catch {};
        sys.close(fd);
    } else |_| {};
    var tries: u32 = 0;
    while (tries < 8) : (tries += 1) {
        var name_buf: [40]u8 = undefined;
        var seed: u64 = 0;
        _ = linux.getrandom(std.mem.asBytes(&seed), 8, 0);
        const name = std.fmt.bufPrint(&name_buf, "{d}-{x:0>8}", .{ linux.getpid(), @as(u32, @truncate(seed ^ sys.monoNs())) }) catch unreachable;
        const folder = try sys.Path.join(&.{ root.slice(), name });
        try sys.makePath(folder.slice(), 0o700);
        const path = try sys.Path.join(&.{ folder.slice(), "lock" });
        const fd = os.private_file.forLock(path.z()) catch |err| switch (err) {
            // Another folio, starting now, took the empty folder for an old one.
            error.NotFound => continue,
            else => return err,
        };
        // It may have done so between this open and this lock, too: then the name is gone.
        if ((sys.tryLock(fd) catch false) and sys.versionAt(path.z()).same(.{ .file = (sys.fstatFingerprint(fd) catch break)[1] })) {
            r.folder = folder;
            r.lock = fd;
            return;
        }
        sys.close(fd);
    }
    return error.NoFolder;
}

fn copyPath(folder: []const u8, id: u32) !sys.Path {
    var buf: [24]u8 = undefined;
    return sys.Path.join(&.{ folder, std.fmt.bufPrint(&buf, "{d}.copy", .{id}) catch unreachable });
}

fn removeCopy(r: *Recovery, id: u32) void {
    const folder = r.folder orelse return;
    const path = copyPath(folder.slice(), id) catch return;
    // Not its note: a save may just have made it, for a copy that is still to be written. An old one does nothing.
    sys.removeIfThere(path.z()) catch {};
}

/// Where the note `saving` makes for the copy at `copy` is.
fn markPath(copy: []const u8) !sys.Path {
    var buf: [4200]u8 = undefined;
    return .from(try std.fmt.bufPrint(&buf, "{s}.saved", .{copy[0 .. copy.len - ".copy".len]}));
}

fn removeWithMark(copy: sys.Path) void {
    sys.removeIfThere(copy.z()) catch return;
    const path = markPath(copy.slice()) catch return;
    sys.removeIfThere(path.z()) catch {};
}

// ── The worker ──

fn work(r: *Recovery) void {
    while (true) {
        r.bell.wait() catch return;
        while (r.jobs.pop()) |job| {
            defer r.done.add();
            switch (job) {
                .stop => return,
                .remove => |id| r.removeCopy(id),
                .write => |t| {
                    defer t.free(r.gpa);
                    r.write(t) catch |err| {
                        _ = r.troubles.push(.{ .ticket = r.done.get() +% 1, .name = if (err == error.Failed) @tagName(sys.last) else @errorName(err) });
                    };
                },
            }
        }
    }
}

fn step(r: *Recovery) sys.Error!void {
    const f = r.faults orelse return;
    defer f.calls += 1;
    if (f.crashed) return error.Failed;
    if (f.crash == f.calls) f.crashed = true;
    if (f.crashed or f.fail == f.calls) {
        sys.last = .IO;
        return error.Failed;
    }
}

fn write(r: *Recovery, t: Job.Text) !void {
    const folder = r.folder.?;
    const path = try copyPath(folder.slice(), t.id);
    const new = try sys.Path.join(&.{ folder.slice(), "new" });
    try r.step();
    try sys.removeIfThere(new.z());
    const fd = try sys.open(new.z(), .{ .ACCMODE = .WRONLY, .CREAT = true, .EXCL = true, .NOFOLLOW = true }, 0o600);
    defer sys.close(fd);
    errdefer if (r.faults == null or !r.faults.?.crashed) {
        // What went wrong stays the last error.
        const last = sys.last;
        sys.removeIfThere(new.z()) catch {};
        sys.last = last;
    };
    var buf: [80]u8 = undefined;
    const rest = std.fmt.bufPrint(&buf, "size {d}\nhash {x:0>16}\n\n", .{ t.text.len, core.disk.hash(&.{t.text}) }) catch unreachable;
    try sys.writeAll(fd, t.head);
    try r.step();
    try sys.writeAll(fd, rest);
    try r.step();
    try sys.writeAll(fd, t.text[0 .. t.text.len / 2]);
    try r.step();
    try sys.writeAll(fd, t.text[t.text.len / 2 ..]);
    try r.step();
    try sys.fsync(fd);
    try r.step();
    try sys.rename(new.z(), path.z());
    try r.step();
    const dir = sys.open(folder.z(), .{ .ACCMODE = .RDONLY, .DIRECTORY = true }, 0) catch return;
    defer sys.close(dir);
    sys.fsync(dir) catch {};
}

// ── When folio starts ──

/// A copy left by a folio that is gone.
pub const Found = struct {
    /// Where it is.
    copy: []u8,
    /// The file it is the text of, absolute; empty for one that never had a name.
    path: []u8,
    hash: u64,
    size: u64,
    /// When it was written (wall clock, ns).
    time: i64,
    /// Its text was about to be saved after this copy was made: if this file has this hash, it was.
    saved: ?struct { path: []u8, hash: u64 } = null,
    saves: u32,
    base: Base = .unknown,
    /// Someone was asked about it, and wants to decide later.
    asked: bool = false,
    /// The file isn't the one this text began with.
    changed: bool = false,

    /// Its text, whole, or an error when it isn't there or was damaged since. From `gpa`.
    pub fn read(f: *const Found, gpa: std.mem.Allocator) ![]u8 {
        const all = try readFile(gpa, f.copy);
        errdefer gpa.free(all);
        const h = try Header.parse(all);
        if (all.len - h.end != h.size or core.disk.hash(&.{all[h.end..]}) != h.hash) return error.Damaged;
        std.mem.copyForwards(u8, all[0..h.size], all[h.end..]);
        return gpa.realloc(all, h.size);
    }
};

/// The copies left behind. Their folders stay locked until `deinit`, so two folios never offer the
/// same ones.
pub const Left = struct {
    gpa: std.mem.Allocator,
    items: std.ArrayList(Found) = .empty,
    folders: std.ArrayList(Folder) = .empty,

    const Folder = struct { path: []u8, lock: sys.fd_t };

    pub fn deinit(l: *Left) void {
        for (l.items.items) |f| l.freeItem(f);
        l.items.deinit(l.gpa);
        for (l.folders.items) |f| {
            removeFolder(f.path);
            sys.close(f.lock);
            l.gpa.free(f.path);
        }
        l.folders.deinit(l.gpa);
        l.* = undefined;
    }

    fn freeItem(l: *Left, f: Found) void {
        l.gpa.free(f.copy);
        l.gpa.free(f.path);
        if (f.saved) |m| l.gpa.free(m.path);
    }

    /// The newest copy of the file at `path` that nobody was asked about.
    pub fn of(l: *const Left, path: []const u8) ?usize {
        var best: ?usize = null;
        for (l.items.items, 0..) |f, i| {
            if (f.asked or !std.mem.eql(u8, f.path, path)) continue;
            if (best == null or f.time > l.items.items[best.?].time) best = i;
        }
        return best;
    }

    /// Deletes copy `i`: it isn't wanted, or its text is what the file holds.
    pub fn discard(l: *Left, i: usize) void {
        const f = l.items.orderedRemove(i);
        if (sys.Path.from(f.copy)) |p| removeWithMark(p) else |_| {}
        l.freeItem(f);
    }
};

/// Makes copy `i` of `left` the one of `s`, whose document now holds its text at `version`. If it
/// can't be moved it stays where it is and `s` gets one of its own.
pub fn adopt(r: *Recovery, left: *Left, i: usize, s: *Slot, version: u64) void {
    r.start() catch return;
    if (s.id == 0) {
        s.id = r.next_id;
        r.next_id += 1;
    }
    r.done.waitFor(s.ticket);
    const f = left.items.items[i];
    const from = sys.Path.from(f.copy) catch return;
    const to = copyPath(r.folder.?.slice(), s.id) catch return;
    sys.rename(from.z(), to.z()) catch return;
    s.version = version;
    s.there = true;
    s.since = null;
    s.saves = f.saves;
    left.freeItem(left.items.orderedRemove(i));
}

/// Every copy left by a folio that is gone. Empty when there are none, or on any error: starting
/// matters more.
pub fn scan(r: *Recovery) Left {
    var left: Left = .{ .gpa = r.gpa };
    const root = r.root orelse return left;
    r.scanInto(&left, root) catch {};
    return left;
}

fn scanInto(r: *Recovery, left: *Left, root: sys.Path) !void {
    var it: Entries = try .open(root.z(), false);
    defer it.close();
    while (it.next()) |e| {
        const name = e.name;
        if (r.folder) |f| if (std.mem.eql(u8, std.fs.path.basename(f.slice()), name)) continue;
        const folder = sys.Path.join(&.{ root.slice(), name }) catch continue;
        r.scanFolder(left, folder) catch continue;
    }
}

fn scanFolder(r: *Recovery, left: *Left, folder: sys.Path) !void {
    const lock_path = try sys.Path.join(&.{ folder.slice(), "lock" });
    // Not made when missing: a folder without one is being made right now, or was half removed.
    const fd = sys.open(lock_path.z(), .{ .ACCMODE = .WRONLY, .NOFOLLOW = true, .NONBLOCK = true }, 0) catch |err| {
        if (err == error.NotFound) _ = linux.unlinkat(linux.AT.FDCWD, folder.z(), linux.AT.REMOVEDIR);
        return err;
    };
    var kept = false;
    defer if (!kept) sys.close(fd);
    if (!try sys.tryLock(fd)) return;
    var any = false;
    {
        var it: Entries = try .open(folder.z(), false);
        defer it.close();
        while (it.next()) |e| {
            const name = e.name;
            if (!std.mem.endsWith(u8, name, ".copy")) continue;
            any = true;
            const path = sys.Path.join(&.{ folder.slice(), name }) catch continue;
            var found = r.look(path) catch continue orelse continue;
            r.lookForMark(&found) catch {};
            left.items.append(r.gpa, found) catch {
                left.freeItem(found);
                return error.OutOfMemory;
            };
        }
    }
    if (!any) return removeFolder(folder.slice());
    const path = try r.gpa.dupe(u8, folder.slice());
    left.folders.append(r.gpa, .{ .path = path, .lock = fd }) catch |err| {
        r.gpa.free(path);
        return err;
    };
    kept = true;
}

/// Reads a copy's first lines. Null for one that isn't whole: it stays, but isn't offered.
fn look(r: *Recovery, path: sys.Path) !?Found {
    const fd = try sys.open(path.z(), .{ .ACCMODE = .RDONLY, .NOFOLLOW = true, .NONBLOCK = true }, 0);
    defer sys.close(fd);
    const st, const print = try sys.fstatFingerprint(fd);
    if (st.kind != .file) return null;
    var buf: [4 * 4096 + 200]u8 = undefined;
    var n: usize = 0;
    while (n < buf.len) {
        const got = try sys.read(fd, buf[n..]);
        if (got == 0) break;
        n += got;
    }
    const h = Header.parse(buf[0..n]) catch return null;
    if (st.size < h.end or st.size - h.end != h.size) return null;
    const file = try escape.unescape(r.gpa, h.path);
    errdefer r.gpa.free(file);
    return .{ .copy = try r.gpa.dupe(u8, path.slice()), .path = file, .hash = h.hash, .size = h.size, .time = print.mtime_ns, .saves = h.saves, .base = h.base };
}

/// Reads what `saving` noted beside a copy, if that was after the copy.
fn lookForMark(r: *Recovery, f: *Found) !void {
    const path = try markPath(f.copy);
    const all = try os.private_file.readAlloc(r.gpa, path.z(), 1 << 16, null);
    defer r.gpa.free(all);
    var lines = std.mem.splitScalar(u8, all, '\n');
    var values: [4][]const u8 = undefined;
    for (&values, [_][]const u8{ mark_magic, "saves ", "hash ", "path " }) |*v, start_text| {
        const line = lines.next() orelse return;
        if (!std.mem.startsWith(u8, line, start_text)) return;
        v.* = line[start_text.len..];
    }
    if (try std.fmt.parseInt(u32, values[1], 10) <= f.saves) return;
    const hash = try std.fmt.parseInt(u64, values[2], 16);
    // Made first: Zig writes such a value in place, and one that fails halfway would count as there.
    const its = try escape.unescape(r.gpa, values[3]);
    f.saved = .{ .path = its, .hash = hash };
}

const Header = struct {
    /// As written: with its odd bytes escaped.
    path: []const u8,
    base: Base = .unknown,
    saves: u32,
    size: usize,
    hash: u64,
    /// Where the text starts.
    end: usize,

    fn parse(all: []const u8) error{Damaged}!Header {
        var h: Header = .{ .path = "", .saves = 0, .size = 0, .hash = 0, .end = 0 };
        const starts = [_][]const u8{ magic, "path ", "saves ", "size ", "hash ", "" };
        for (starts, 0..) |start_text, i| {
            var line = try h.next(all);
            // An older folio didn't write this one.
            if (i == 2 and std.mem.startsWith(u8, line, "base ")) {
                h.base = if (std.mem.eql(u8, line[5..], "none")) .none else .{ .hash = std.fmt.parseInt(u64, line[5..], 16) catch return error.Damaged };
                line = try h.next(all);
            }
            if (!std.mem.startsWith(u8, line, start_text)) return error.Damaged;
            const value = line[start_text.len..];
            switch (i) {
                1 => h.path = value,
                2 => h.saves = std.fmt.parseInt(u32, value, 10) catch return error.Damaged,
                3 => h.size = std.fmt.parseInt(usize, value, 10) catch return error.Damaged,
                4 => h.hash = std.fmt.parseInt(u64, value, 16) catch return error.Damaged,
                else => if (value.len > 0) return error.Damaged,
            }
        }
        return h;
    }

    fn next(h: *Header, all: []const u8) error{Damaged}![]const u8 {
        const nl = std.mem.findScalarPos(u8, all, h.end, '\n') orelse return error.Damaged;
        defer h.end = nl + 1;
        return all[h.end..nl];
    }
};

fn readFile(gpa: std.mem.Allocator, path: []const u8) ![]u8 {
    const p = try sys.Path.from(path);
    // The text, and more header than there can be.
    return os.private_file.readAlloc(gpa, p.z(), core.disk.max_bytes * 2, null);
}

/// Removes what a folio leaves besides copies, then the folder, which stays if a copy is in it.
fn removeFolder(folder: []const u8) void {
    var it: Entries = Entries.open((sys.Path.from(folder) catch return).z(), false) catch return;
    while (it.next()) |e| if (std.mem.endsWith(u8, e.name, ".copy")) return it.close();
    it.close();
    // Notes whose copy is gone.
    it = Entries.open((sys.Path.from(folder) catch return).z(), false) catch return;
    while (it.next()) |e| if (std.mem.endsWith(u8, e.name, ".saved")) {
        const p = sys.Path.join(&.{ folder, e.name }) catch continue;
        sys.removeIfThere(p.z()) catch {};
    };
    it.close();
    for ([_][]const u8{ "new", "saved.new", "lock" }) |name| {
        const p = sys.Path.join(&.{ folder, name }) catch return;
        sys.removeIfThere(p.z()) catch return;
    }
    _ = linux.unlinkat(linux.AT.FDCWD, (sys.Path.from(folder) catch return).z(), linux.AT.REMOVEDIR);
}

// ── Tests ──

const testing = std.testing;

/// A state folder of its own, and what a person does there.
const Bench = struct {
    tmp: testing.TmpDir,
    path: [4096]u8 = undefined,
    var_buf: [4200:0]u8 = undefined,
    block: [1:null]?[*:0]const u8 = .{null},
    r: Recovery = undefined,

    fn init(b: *Bench) !void {
        b.* = .{ .tmp = testing.tmpDir(.{ .iterate = true }) };
        const n = try b.tmp.dir.realPath(testing.io, &b.path);
        b.block[0] = try std.fmt.bufPrintSentinel(&b.var_buf, "XDG_STATE_HOME={s}", .{b.path[0..n]}, 0);
        b.r = .init(testing.allocator, b.env());
    }

    fn env(b: *Bench) sys.Environ {
        return .{ .block = &b.block };
    }

    fn deinit(b: *Bench) void {
        b.r.deinit();
        b.tmp.cleanup();
    }

    /// This folio dies: nothing is cleaned up, only its lock goes.
    fn die(b: *Bench) void {
        b.r.push(.stop);
        b.r.thread.?.join();
        b.r.bell.close();
        while (b.r.jobs.pop()) |j| if (j == .write) j.write.free(testing.allocator);
        sys.close(b.r.lock);
        b.r = .init(testing.allocator, b.env());
    }

    fn folders(b: *Bench) !usize {
        var dir = b.tmp.dir.openDir(testing.io, "folio/recovery", .{ .iterate = true }) catch return 0;
        defer dir.close(testing.io);
        var it = dir.iterate();
        var n: usize = 0;
        while (try it.next(testing.io)) |_| n += 1;
        return n;
    }
};

test "a text is copied a second after its first unsaved edit, once per edit, and offered when folio died" {
    var b: Bench = undefined;
    try b.init();
    defer b.deinit();
    var doc: Document = try .init(testing.allocator, "\xEF\xBB\xBFone\r\n");
    defer doc.deinit();
    var s: Slot = .{};
    const path = "/no te/ü%\n.md";
    b.r.note(&s, &doc, 5);
    try testing.expectEqual(null, b.r.tick(&s, &doc, path, 10 * std.time.ns_per_s));
    try testing.expectEqual(0, try b.folders());
    try doc.replace(.{ .start = 0, .end = 0 }, "new ");
    b.r.note(&s, &doc, 5);
    b.r.note(&s, &doc, 700);
    try testing.expectEqual(5 + std.time.ns_per_s, b.r.tick(&s, &doc, path, 6));
    try testing.expectEqual(null, b.r.tick(&s, &doc, path, 5 + std.time.ns_per_s));
    b.r.note(&s, &doc, 5 + std.time.ns_per_s);
    try testing.expectEqual(null, b.r.tick(&s, &doc, path, 9 * std.time.ns_per_s));
    b.r.done.waitFor(s.ticket);
    // While it lives another folio leaves it alone.
    {
        var other: Recovery = .init(testing.allocator, b.env());
        defer other.deinit();
        var left = other.scan();
        defer left.deinit();
        try testing.expectEqual(0, left.items.items.len);
    }
    b.die();
    var left = b.r.scan();
    defer left.deinit();
    try testing.expectEqual(1, left.items.items.len);
    const i = left.of(path).?;
    const text = try left.items.items[i].read(testing.allocator);
    defer testing.allocator.free(text);
    try testing.expectEqualStrings("\xEF\xBB\xBFnew one\r\n", text);
    // Two folios starting at once don't both offer it.
    var second = b.r.scan();
    defer second.deinit();
    try testing.expectEqual(0, second.items.items.len);
    left.discard(i);
}

test "saving, undoing and leaving take the copy away; nothing stays behind" {
    var b: Bench = undefined;
    try b.init();
    defer b.tmp.cleanup();
    var doc: Document = try .init(testing.allocator, "one\n");
    defer doc.deinit();
    var s: Slot = .{};
    const sec = std.time.ns_per_s;
    for (0..3) |round| {
        try doc.replace(.{ .start = 0, .end = 0 }, "x");
        b.r.note(&s, &doc, 1);
        try testing.expectEqual(null, b.r.tick(&s, &doc, "/a", 2 * sec));
        if (round != 1) b.r.done.waitFor(s.ticket);
        if (round == 0) _ = try doc.undo() else doc.markSaved(doc.state);
        const given = b.r.given;
        b.r.note(&s, &doc, 3 * sec);
        // By the worker: this may be a key's answer, and a busy disk can take seconds.
        try testing.expectEqual(given + 1, b.r.given);
        b.r.done.waitFor(s.ticket);
        const p = try copyPath(b.r.folder.?.slice(), s.id);
        try testing.expectError(error.NotFound, sys.stat(p.z(), false));
        try testing.expectEqual(null, b.r.tick(&s, &doc, "/a", 9 * sec));
    }
    try testing.expectEqual(1, try b.folders());
    b.r.deinit();
    try testing.expectEqual(0, try b.folders());
}

test "a text saved right after its file got another name, or after a copy failed, leaves no copy behind" {
    for (0..2) |n| {
        var b: Bench = undefined;
        try b.init();
        defer b.deinit();
        var doc: Document = try .init(testing.allocator, "one\n");
        defer doc.deinit();
        var s: Slot = .{};
        try doc.replace(.{ .start = 0, .end = 0 }, "new ");
        b.r.note(&s, &doc, 5);
        try testing.expect(b.r.keepNow(&s, &doc, "/a.md"));
        if (n == 0) renamed(&s, 6) else {
            try doc.replace(.{ .start = 0, .end = 0 }, "more ");
            b.r.note(&s, &doc, 6);
            retry(&s, .{ .ticket = s.ticket, .name = "NOSPC" }, 7);
        }
        doc.markSaved(doc.state);
        b.r.note(&s, &doc, 8);
        try testing.expectEqual(null, b.r.tick(&s, &doc, "/b.md", 1000 * std.time.ns_per_s));
        b.die();
        var left = b.r.scan();
        defer left.deinit();
        try testing.expectEqual(0, left.items.items.len);
    }
}

test "restored text keeps its copy until it is saved" {
    var b: Bench = undefined;
    try b.init();
    defer b.deinit();
    var doc: Document = try .init(testing.allocator, "");
    defer doc.deinit();
    var s: Slot = .{};
    try doc.replace(.{ .start = 0, .end = 0 }, "typed");
    try testing.expect(b.r.keepNow(&s, &doc, ""));
    b.die();
    var left = b.r.scan();
    defer left.deinit();
    var again: Slot = .{};
    b.r.adopt(&left, left.of("").?, &again, doc.version);
    try testing.expectEqual(0, left.items.items.len);
    try testing.expect(b.r.holds(&again, &doc));
    // Dying once more loses nothing.
    b.die();
    var more = b.r.scan();
    defer more.deinit();
    try testing.expectEqual(1, more.items.items.len);
    more.discard(0);
}

test "at every step of writing a copy, a crash or an error leaves the last whole one" {
    var crash = false;
    while (true) : (crash = true) {
        for (0..9) |n| {
            var b: Bench = undefined;
            try b.init();
            defer b.deinit();
            var doc: Document = try .init(testing.allocator, "");
            defer doc.deinit();
            var s: Slot = .{};
            try doc.replace(.{ .start = 0, .end = 0 }, "first text");
            try testing.expect(b.r.keepNow(&s, &doc, "/a"));
            var faults: Faults = .{};
            if (crash) faults.crash = @intCast(n) else faults.fail = @intCast(n);
            b.r.faults = &faults;
            try doc.replace(.{ .start = 0, .end = 0 }, "a second, longer ");
            b.r.note(&s, &doc, 0);
            _ = b.r.tick(&s, &doc, "/a", 3 * std.time.ns_per_s);
            b.r.done.waitFor(s.ticket);
            if (!crash and n < 7) {
                const t = b.r.trouble() orelse return error.NothingSaid;
                try testing.expectEqualStrings("IO", t.name);
                retry(&s, t, 100);
                try testing.expect(s.since.? > 100 and s.version == null);
            }
            b.r.faults = null;
            b.die();
            var left = b.r.scan();
            defer left.deinit();
            try testing.expectEqual(1, left.items.items.len);
            const text = try left.items.items[0].read(testing.allocator);
            defer testing.allocator.free(text);
            const first = std.mem.eql(u8, text, "first text");
            try testing.expect(first or std.mem.eql(u8, text, "a second, longer first text"));
            // The sixth is after the rename: the new one is there, whole.
            try testing.expectEqual(n < 6, first);
            left.discard(0);
        }
        if (crash) break;
    }
}

test "damaged copies and odd names in the folder are left out" {
    var b: Bench = undefined;
    try b.init();
    defer b.deinit();
    const dir = b.tmp.dir;
    const io = testing.io;
    try dir.createDirPath(io, "folio/recovery/1-x");
    try dir.createDirPath(io, "folio/recovery/empty");
    try dir.writeFile(io, .{ .sub_path = "folio/recovery/file", .data = "" });
    const good = "folio recovery 1\npath /a%20b\nsaves 0\nsize 3\nhash " ++ comptime std.fmt.comptimePrint("{x:0>16}", .{std.hash.Wyhash.hash(0, "abc")}) ++ "\n\nabc";
    const files = [_][2][]const u8{
        .{ "lock", "" },
        .{ "1.copy", good },
        .{ "2.copy", good[0 .. good.len - 1] },
        .{ "3.copy", "" },
        .{ "4.copy", "folio recovery 1\npath %4\nsaves 0\nsize 0\nhash 0\n\n" },
        .{ "5.copy", "folio recovery 1\npath /\nsaves 0\nsize 99999999999999999999999\nhash 0\n\n" },
        .{ "6.copy", good[0 .. good.len - 3] ++ "abd" },
        .{ "7.txt", "?" },
        // The note beside a copy that is fine, broken off in the middle of an escaped byte.
        .{ "1.saved", "folio saved 1\nsaves 1\nhash 0000000000000001\npath /a%2" },
        .{ "8.copy", "folio recovery 1\npath /\nsaves 0\nsize 18446744073709551615\nhash 0\n\nabc" },
    };
    for (files) |f| {
        var buf: [100]u8 = undefined;
        try dir.writeFile(io, .{ .sub_path = try std.fmt.bufPrint(&buf, "folio/recovery/1-x/{s}", .{f[0]}), .data = f[1] });
    }
    var left = b.r.scan();
    defer left.deinit();
    // The one with other bytes shows only when it is read.
    try testing.expectEqual(2, left.items.items.len);
    var damaged: usize = 0;
    for (left.items.items) |*f| {
        try testing.expectEqualStrings("/a b", f.path);
        try testing.expect(f.saved == null);
        if (f.read(testing.allocator)) |t| testing.allocator.free(t) else |err| {
            try testing.expectEqual(error.Damaged, err);
            damaged += 1;
        }
    }
    try testing.expectEqual(1, damaged);
    try testing.expectError(error.FileNotFound, dir.statFile(io, "folio/recovery/empty", .{}));
}

test "without a home folder there are no copies, and folio is told so" {
    var r: Recovery = .init(testing.allocator, .empty);
    defer r.deinit();
    var doc: Document = try .init(testing.allocator, "");
    defer doc.deinit();
    try doc.replace(.{ .start = 0, .end = 0 }, "x");
    var s: Slot = .{};
    r.note(&s, &doc, 1);
    try testing.expectEqual(null, r.tick(&s, &doc, "", 1 << 40));
    try testing.expect(!r.keepNow(&s, &doc, ""));
}
