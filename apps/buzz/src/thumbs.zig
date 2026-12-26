//! Small pictures of files, made away from the window's thread: from the cache every desktop shares
//! (https://specifications.freedesktop.org/thumbnail-spec/), or by helper.zig, and then kept there.

const std = @import("std");
const builtin = @import("builtin");
const zui = @import("zui");
const decode = @import("decode");
const Away = @import("away.zig").Away;
const far = @import("away.zig").far;
const fs = @import("shared").fs;
const helper_mod = @import("helper.zig");
const shrink = @import("shrink.zig");

const sys = zui.os.sys;
const linux = std.os.linux;
const flate = std.compress.flate;
const cwd = linux.AT.FDCWD;
const pages = decode.pages;
const resize = zui.draw.resize;
const Image = zui.draw.canvas.Image;

/// Buzz started with `argument` calls `helper` before anything else.
pub const argument = helper_mod.argument;
pub fn helper() noreturn {
    helper_mod.serve(helper_mod.picture);
}

/// The most the pictures held may take, in bytes.
const most_held = 32 << 20;
/// Files bigger than this don't get a picture made.
const most_file = 256 << 20;

/// What came of asking for a file's picture at one size.
const Made = struct {
    /// The size asked for.
    px: u32,
    /// Null: there is none, or there was no room for its `bytes`.
    image: ?Image,
    bytes: usize,
    /// The frame that last drew it.
    used: u64,
};

/// What is known of a file.
const Known = struct {
    made: std.ArrayList(Made) = .empty,
    /// How wide and high it is, whatever sizes there are pictures of: those are whole pixels, so each
    /// is a little wider or narrower than the next. 0 × 0 until it is known, and then it stays.
    whole: [2]u32 = .{ 0, 0 },
};

pub const Thumbs = struct {
    /// Readable when a picture has arrived: put it in the loop, then call `take`.
    fd: sys.fd_t,
    gpa: std.mem.Allocator,
    away: *Away(Hand),
    /// By `fileKey`.
    files: std.AutoHashMapUnmanaged(u64, Known) = .empty,
    held: usize = 0,
    frame: u64 = 1,
    /// The bytes of what this frame has drawn, and the last one had.
    drawn: usize = 0,
    drawn_before: usize = 0,
    /// Asked for in this frame and not there. Its paths live in `words`.
    asked: std.ArrayList(Hand.Job) = .empty,
    words: std.heap.ArenaAllocator,
    waiting: bool = false,
    results: std.ArrayList(Away(Hand).Result) = .empty,

    /// Cheap: no thread, process or library yet.
    pub fn init(gpa: std.mem.Allocator, env: sys.Environ) !Thumbs {
        const cache = sys.appFolder(env, "XDG_CACHE_HOME", ".cache", "thumbnails") catch null;
        // A test's own program doesn't know `argument`; thumbs_tests.zig gives another.
        return open(gpa, cache, if (builtin.is_test) "" else "/proc/self/exe");
    }

    pub fn open(gpa: std.mem.Allocator, cache: ?sys.Path, program: [:0]const u8) !Thumbs {
        const away: *Away(Hand) = try .open(gpa, .{ .cache = cache, .helper = .{ .program = program } });
        return .{ .fd = away.done.fd, .gpa = gpa, .away = away, .words = .init(gpa) };
    }

    pub fn deinit(t: *Thumbs) void {
        t.away.close();
        var files = t.files.valueIterator();
        while (files.next()) |f| {
            for (f.made.items) |m| if (m.image) |i| pages.free(i.pixels);
            f.made.deinit(t.gpa);
        }
        t.files.deinit(t.gpa);
        t.asked.deinit(t.gpa);
        t.words.deinit();
        t.results.deinit(t.gpa);
    }

    /// Call before and after drawing. What wasn't asked for between them is no longer wanted.
    pub fn begin(t: *Thumbs) void {
        t.frame += 1;
        t.drawn = 0;
        t.asked.clearRetainingCapacity();
        _ = t.words.reset(.retain_capacity);
    }

    pub fn end(t: *Thumbs) void {
        t.drawn_before = t.drawn;
        if (t.asked.items.len == 0 and !t.waiting) return;
        t.waiting = t.asked.items.len > 0;
        t.away.want(t.asked.items) catch {};
    }

    /// Whether a file of this name or type can have a picture at all.
    pub fn can(name: []const u8, kind: ?[]const u8) bool {
        const k = kind orelse return decode.known(name) or std.ascii.endsWithIgnoreCase(name, ".svg");
        for ([_][]const u8{ "image/", "video/", "audio/", "font/" }) |media| if (std.mem.startsWith(u8, k, media)) return true;
        if (!std.mem.startsWith(u8, k, "application/")) return false;
        // Documents that other programs put pictures of in the cache.
        for ([_][]const u8{ "pdf", "postscript", "epub", "mobipocket", "djvu", "opendocument", "openxmlformats", "msword", "ms-excel", "ms-powerpoint", "comicbook", "x-cb", "krita", "blender", "illustrator" }) |word| if (std.mem.find(u8, k, word) != null) return true;
        return false;
    }

    /// The picture of `path`, its longest side `px` device pixels at most (its own shape kept), or
    /// null: not here yet, or there is none. While the right one is made, what there is in another
    /// size, larger or smaller. Never waits. The pixels stay valid until `end`.
    pub fn get(t: *Thumbs, path: [:0]const u8, mtime: i64, size: u64, px: u32) ?Image {
        if (px == 0) return null;
        // The biggest ones aren't in the cache, so a window being resized would have each made anew.
        const side = if (px > sides[sides.len - 1].px) @min(px - px % 64, helper_mod.most_side) else px;
        const key = fileKey(path, mtime, size);
        // What stands in until the right one is there.
        var nearest: ?*Made = null;
        var useless = false;
        var none = false;
        const known = t.files.getPtr(key);
        if (known) |k| for (k.made.items) |*m| {
            const image = m.image orelse {
                m.used = t.frame;
                if (m.bytes == 0) none = true;
                if (m.px == side and (m.bytes == 0 or t.drawn_before + m.bytes > most_held)) useless = true;
                continue;
            };
            const long = @max(image.width, image.height);
            // One that came out smaller than it was asked for is all there is of the file.
            if (m.px == side or (long < m.px and long <= side)) return t.use(m);
            const n = nearest orelse {
                nearest = m;
                continue;
            };
            if (farFrom(side, m.px) < farFrom(side, n.px)) nearest = m;
        };
        // What failed at one size isn't tried at others.
        if (!useless and !(none and nearest == null)) if (t.words.allocator().dupeSentinel(u8, path, 0)) |mine| {
            t.asked.append(t.gpa, .{ .key = key +% side, .path = mine, .file = key, .mtime = mtime, .size = size, .px = side, .whole = if (known) |k| k.whole else .{ 0, 0 } }) catch {};
        } else |_| {};
        return if (nearest) |m| t.use(m) else null;
    }

    /// The smallest that is larger looks best in place of one of `px`; then the largest that is
    /// smaller. One more than twice as large comes last: it takes long to draw.
    fn farFrom(px: u32, other: u32) u32 {
        return if (other > 2 * px) other else if (other < px) 2 * px - other else other - px;
    }

    /// How wide and high the picture is in its file, as it is shown; null until one of any size has
    /// come. One it can't be told of (a film's, a drawing's) is as large as its largest, or larger.
    pub fn shape(t: *const Thumbs, path: [:0]const u8, mtime: i64, size: u64) ?[2]u32 {
        const known = t.files.get(fileKey(path, mtime, size)) orelse return null;
        return if (known.whole[0] == 0) null else known.whole;
    }

    /// Whether it is known that there is no picture of it.
    pub fn hopeless(t: *const Thumbs, path: [:0]const u8, mtime: i64, size: u64) bool {
        const known = t.files.get(fileKey(path, mtime, size)) orelse return false;
        for (known.made.items) |m| if (m.image != null or m.bytes > 0) return false;
        return known.made.items.len > 0;
    }

    fn use(t: *Thumbs, m: *Made) ?Image {
        if (m.used != t.frame) t.drawn += m.bytes;
        m.used = t.frame;
        return m.image;
    }

    /// After `fd` was readable. True when something new can be drawn.
    pub fn take(t: *Thumbs) bool {
        t.away.take(&t.results);
        var new = false;
        for (t.results.items) |r| {
            const got = r.got;
            var made: Made = .{ .px = got.px, .image = got.image, .bytes = 0, .used = t.frame };
            if (got.image) |image| {
                made.bytes = std.mem.alignForward(usize, image.pixels.len * 4, std.heap.pageSize());
                if (!t.makeRoom(made.bytes)) {
                    pages.free(image.pixels);
                    made.image = null;
                }
            }
            t.keep(got.file, made, got.whole) catch {
                if (made.image) |image| pages.free(image.pixels);
                continue;
            };
            if (made.image == null) continue;
            t.held += made.bytes;
            new = true;
        }
        return new;
    }

    fn keep(t: *Thumbs, file: u64, made: Made, whole: [2]u32) !void {
        if (t.files.count() > 5000) t.forget();
        const known = (try t.files.getOrPutValue(t.gpa, file, .{})).value_ptr;
        if (known.whole[0] == 0) known.whole = whole;
        for (known.made.items, 0..) |m, i| if (m.px == made.px) {
            t.drop(m);
            _ = known.made.swapRemove(i);
            break;
        };
        try known.made.append(t.gpa, made);
    }

    fn drop(t: *Thumbs, m: Made) void {
        const image = m.image orelse return;
        pages.free(image.pixels);
        t.held -= m.bytes;
    }

    /// Lets go of what was drawn longest ago until `bytes` more fit. False when the last frame drew
    /// all there is: letting go of that would only have it made again, for ever.
    fn makeRoom(t: *Thumbs, bytes: usize) bool {
        while (t.held + bytes > most_held) {
            var oldest: ?struct { *std.ArrayList(Made), usize } = null;
            var when = t.frame;
            var files = t.files.valueIterator();
            while (files.next()) |f| for (f.made.items, 0..) |m, i| if (m.image != null and m.used < when) {
                when = m.used;
                oldest = .{ &f.made, i };
            };
            const list, const i = oldest orelse return false;
            t.drop(list.swapRemove(i));
        }
        return true;
    }

    /// Lets go of every file the last frame didn't draw.
    fn forget(t: *Thumbs) void {
        var old: std.ArrayList(u64) = .empty;
        defer old.deinit(t.gpa);
        var files = t.files.iterator();
        while (files.next()) |f| for (f.value_ptr.made.items) |m| {
            if (m.used == t.frame) break;
        } else old.append(t.gpa, f.key_ptr.*) catch return;
        for (old.items) |key| {
            var f = t.files.fetchRemove(key).?.value;
            for (f.made.items) |m| t.drop(m);
            f.made.deinit(t.gpa);
        }
    }
};

/// What tells one state of a file from another. 64 bits, so no path need be kept: with thousands of
/// files, the chance that two share one is less than one in a million million.
pub fn fileKey(path: []const u8, mtime: i64, size: u64) u64 {
    var h: std.hash.Wyhash = .init(size);
    h.update(std.mem.asBytes(&mtime));
    h.update(path);
    return h.final();
}

/// The cache's folders and the longest side of what is in them.
const sides = [_]struct { px: u32, folder: []const u8 }{
    .{ .px = 128, .folder = "normal" },
    .{ .px = 256, .folder = "large" },
    .{ .px = 512, .folder = "x-large" },
    .{ .px = 1024, .folder = "xx-large" },
};

pub const Hand = struct {
    /// `whole`: how wide and high the picture is in its file, where that is known.
    pub const Job = struct { key: u64, path: [:0]const u8, file: u64, mtime: i64, size: u64, px: u32, whole: [2]u32 = .{ 0, 0 } };
    pub const Got = struct { file: u64, px: u32, image: ?Image, whole: [2]u32 = .{ 0, 0 } };
    pub const hands = 3;
    pub const rest_after = 10 * std.time.ns_per_s;

    /// ~/.cache/thumbnails, if there is one.
    cache: ?sys.Path,
    helper: helper_mod.Helper,

    pub fn rest(h: *Hand) void {
        h.helper.stop();
    }

    pub fn drop(got: Got) void {
        if (got.image) |i| pages.free(i.pixels);
    }

    pub fn do(h: *Hand, away: *Away(Hand), job: Job) void {
        var file: File = .open(job);
        defer file.close();
        const uri = Uri.of(if (file.real) |*r| r.slice() else job.path);
        const quit = away.quit.fd;
        const what = file.what(job.path);
        // First of all: a picture is good only until the helper is asked again.
        const whole = if (job.whole[0] > 0) job.whole else h.shape(&file, what, &uri, job, quit);
        // The smallest that is big enough.
        var from: usize = 0;
        while (from < sides.len and sides[from].px < job.px) from += 1;
        for (from..sides.len) |n| if (h.cached(&uri, n, job, quit)) |p| return finish(away, job, p, whole);
        if (what) |w| if (h.make(&file, w, job, from, quit)) |p| {
            finish(away, job, p, whole);
            // Only now, so that nobody waits for it.
            if (from < sides.len and file.settled()) h.store(&uri, @max(from, 1), job, p) catch {};
            return;
        };
        // Too small, but better than none.
        var n = from;
        while (n > 0) {
            n -= 1;
            if (h.cached(&uri, n, job, quit)) |p| return finish(away, job, p, whole);
        }
        away.give(job.key, .{ .file = job.file, .px = job.px, .image = null });
    }

    /// Hands over `p`, no longer than the job wants it.
    fn finish(away: *Away(Hand), job: Job, p: helper_mod.Picture, says: ?[2]u32) void {
        // Without a size of its own it can be made as large as there is room.
        const whole = (if (says) |s| lying(s, p) else null) orelse shrink.scaled(p.width, p.height, helper_mod.most_side);
        away.give(job.key, .{ .file = job.file, .px = job.px, .image = copy(p, job.px, whole, job.key) catch null, .whole = whole });
    }

    /// `whole` turned the way `p` is, or null where `p` can't be a picture of that: a camera turns a
    /// photo by a word beside it, and the file's own size is no more to be trusted than the rest.
    fn lying(whole: [2]u32, p: helper_mod.Picture) ?[2]u32 {
        for ([_][2]u32{ whole, .{ whole[1], whole[0] } }) |size| {
            const w, const h = shrink.scaled(size[0], size[1], @max(p.width, p.height));
            if (@max(w, p.width) - @min(w, p.width) <= 1 and @max(h, p.height) - @min(h, p.height) <= 1) return size;
        }
        return null;
    }

    fn shape(h: *Hand, file: *const File, what: ?helper_mod.What, uri: *const Uri, job: Job, quit: sys.fd_t) ?[2]u32 {
        if (what) |w| return if (w == .picture) h.helper.shape(file.fd, quit) else null;
        // Not one that Buzz can read: what others made of it is all there is.
        var n = sides.len;
        while (n > 0) {
            n -= 1;
            if (h.cached(uri, n, job, quit)) |p| return .{ p.width, p.height };
        }
        return null;
    }

    fn copy(p: helper_mod.Picture, px: u32, whole: [2]u32, id: u64) !Image {
        const small = shrink.scaled(whole[0], whole[1], px);
        const w, const h = if (@max(p.width, p.height) <= px) .{ p.width, p.height } else .{ @min(small[0], p.width), @min(small[1], p.height) };
        const pixels = try pages.alloc(u32, w * h);
        errdefer pages.free(pixels);
        try resize.resize(pages, pixels, w, h, .{ .pixels = p.pixels, .width = p.width, .height = p.height }, resize.crisp);
        return .{ .pixels = pixels, .width = w, .height = h, .id = id };
    }

    fn cached(h: *Hand, uri: *const Uri, n: usize, job: Job, quit: sys.fd_t) ?helper_mod.Picture {
        const path = h.place(uri, n) orelse return null;
        const fd = sys.open(path.z(), .{ .NONBLOCK = true }, 0) catch return null;
        defer sys.close(fd);
        const s = sys.fstat(fd) catch return null;
        if (s.kind != .file or s.size > 32 << 20) return null;
        return h.helper.read(fd, .cached, sides[n].px, job.mtime, job.size, quit);
    }

    fn place(h: *const Hand, uri: *const Uri, n: usize) ?sys.Path {
        const cache = h.cache orelse return null;
        return sys.Path.join(&.{ cache.slice(), sides[n].folder, &uri.name }) catch null;
    }

    fn make(h: *Hand, file: *const File, what: helper_mod.What, job: Job, from: usize, quit: sys.fd_t) ?helper_mod.Picture {
        if (h.ours(file)) return null;
        // 256 at least: then the list, the grid and most screens share one.
        const side = if (from < sides.len) sides[@max(from, 1)].px else job.px;
        const p = h.helper.read(file.fd, what, side, 0, 0, quit) orelse return null;
        // Written to meanwhile: that was no picture of what is there now.
        return if (file.same()) p else null;
    }

    /// Whether the file is a thumbnail itself.
    fn ours(h: *const Hand, file: *const File) bool {
        const cache = h.cache orelse return false;
        const root = sys.open(cache.z(), .{ .PATH = true, .DIRECTORY = true }, 0) catch return false;
        defer sys.close(root);
        var a: [4096]u8 = undefined;
        var b: [4096]u8 = undefined;
        const inside = std.mem.cutPrefix(u8, sys.pathOf(file.fd, &a) catch return true, sys.pathOf(root, &b) catch return true) orelse return false;
        return inside.len > 0 and inside[0] == '/';
    }

    /// Keeps `p` for every program that looks in the cache.
    pub fn store(h: *Hand, uri: *const Uri, n: usize, job: Job, p: helper_mod.Picture) !void {
        const path = h.place(uri, n) orelse return;
        try sys.makePath(path.parent().?, 0o700);
        const bytes = try png(pages, p, uri.text(), job.mtime, job.size);
        defer pages.free(bytes);
        var buf: [4200]u8 = undefined;
        const temp = try std.fmt.bufPrintSentinel(&buf, "{s}.buzz-{d}-{d}", .{ path.slice(), linux.getpid(), linux.gettid() }, 0);
        const fd = try sys.open(temp, .{ .ACCMODE = .WRONLY, .CREAT = true, .EXCL = true }, 0o600);
        errdefer sys.unlink(temp) catch {};
        defer sys.close(fd);
        try sys.writeAll(fd, bytes);
        try sys.rename(temp, path.z());
    }
};

/// The file a picture is wanted of, as long as it is the one the window saw.
pub const File = struct {
    fd: sys.fd_t = -1,
    was: ?sys.Fingerprint = null,
    /// For a link, what it leads to: the name the cache knows it by.
    real: ?sys.Path = null,

    pub fn open(job: Hand.Job) File {
        if (far(job.path)) return .{};
        const i = fs.infoAt(cwd, job.path, 0) catch return .{};
        // Opening something else than a file could do more than open it.
        if (!i.is(linux.S.IFREG) or i.mtime.sec != job.mtime or i.size != job.size) return .{};
        var f: File = .{ .fd = sys.open(job.path, .{ .NONBLOCK = true, .NOCTTY = true }, 0) catch return .{} };
        f.was = (sys.fstatFingerprint(f.fd) catch {
            f.close();
            return .{};
        })[1];
        const own = fs.info(cwd, job.path) catch return f;
        if (own.is(linux.S.IFLNK)) {
            var buf: [4096]u8 = undefined;
            f.real = sys.Path.from(sys.pathOf(f.fd, &buf) catch return f) catch null;
        }
        return f;
    }

    pub fn close(f: *File) void {
        if (f.fd >= 0) sys.close(f.fd);
    }

    /// How its picture is made; null when it isn't to be, or can't.
    fn what(f: *const File, path: []const u8) ?helper_mod.What {
        if (f.fd < 0 or f.was.?.size > most_file) return null;
        var buf: [4096]u8 = undefined;
        const head = buf[0 .. sys.check(linux.pread(f.fd, &buf, buf.len, 0)) catch return null];
        if (decode.Format.of(head) != null) return .picture;
        const svg = std.ascii.endsWithIgnoreCase(path, ".svg") or std.ascii.endsWithIgnoreCase(path, ".svgz");
        return if (svg or std.mem.find(u8, head, "<svg") != null) .drawing else null;
    }

    pub fn same(f: *const File) bool {
        const now = sys.fstatFingerprint(f.fd) catch return false;
        return now[1].size == f.was.?.size and now[1].mtime_ns == f.was.?.mtime_ns;
    }

    /// Whether it has been let alone for a while. The cache knows a file by its age in seconds, so
    /// a picture of half a download could pass for one of the whole.
    pub fn settled(f: *const File) bool {
        return f.was.?.mtime_ns +| 2 * std.time.ns_per_s < sys.wallNs();
    }
};

/// A file's address, and the name its pictures have in the cache.
pub const Uri = struct {
    buf: [3 * 4096 + 8]u8 = undefined,
    len: usize,
    name: [36]u8,

    /// As KDE writes it. GNOME differs only in making %3B of a semicolon.
    pub fn of(path: []const u8) Uri {
        var u: Uri = .{ .len = 0, .name = undefined };
        var w: std.Io.Writer = .fixed(&u.buf);
        w.writeAll("file://") catch unreachable;
        for (path) |c| {
            const plain = std.ascii.isAlphanumeric(c) or std.mem.findScalar(u8, "/-._~!$&'()*+,;=:@", c) != null;
            (if (plain) w.writeByte(c) else w.print("%{X:0>2}", .{c})) catch unreachable;
        }
        u.len = w.end;
        var sum: [16]u8 = undefined;
        std.crypto.hash.Md5.hash(u.text(), &sum, .{});
        u.name = (std.fmt.bytesToHex(sum, .lower) ++ ".png").*;
        return u;
    }

    pub fn text(u: *const Uri) []const u8 {
        return u.buf[0..u.len];
    }
};

/// `p` as a PNG with the words the cache wants in it. zui's own writer looks for the smallest file,
/// which takes as long as making the picture does.
pub fn png(gpa: std.mem.Allocator, p: helper_mod.Picture, uri: []const u8, mtime: i64, size: u64) ![]u8 {
    var z: std.Io.Writer.Allocating = try .initCapacity(gpa, 64 << 10);
    defer z.deinit();
    const window = try gpa.alloc(u8, flate.max_window_len);
    defer gpa.free(window);
    var c: flate.Compress = try .init(&z.writer, window, .zlib, .level_3);
    for (0..p.height) |y| {
        // Every row says how each colour differs from the one to its left.
        try c.writer.writeByte(1);
        var left: [4]u8 = @splat(0);
        for (p.pixels[y * p.width ..][0..p.width]) |pixel| {
            const b, const g, const r, const a = @as([4]u8, @bitCast(pixel));
            var now: [4]u8 = .{ r, g, b, a };
            if (a > 0 and a < 255) for (now[0..3]) |*x| {
                x.* = @intCast(@min((@as(u32, x.*) * 255 + a / 2) / a, 255));
            };
            try c.writer.writeAll(&@as([4]u8, @as(@Vector(4, u8), now) -% @as(@Vector(4, u8), left)));
            left = now;
        }
    }
    try c.finish();

    var out: std.Io.Writer.Allocating = try .initCapacity(gpa, z.written().len + uri.len + 256);
    errdefer out.deinit();
    const w = &out.writer;
    try w.writeAll("\x89PNG\r\n\x1a\n");
    var head: [13]u8 = undefined;
    std.mem.writeInt(u32, head[0..4], p.width, .big);
    std.mem.writeInt(u32, head[4..8], p.height, .big);
    // 8 bits a colour, RGBA, the usual packing and filters, not interlaced.
    head[8..].* = .{ 8, 6, 0, 0, 0 };
    try chunk(w, "IHDR", &.{&head});
    var buf: [24]u8 = undefined;
    try chunk(w, "tEXt", &.{ "Thumb::URI\x00", uri });
    try chunk(w, "tEXt", &.{ "Thumb::MTime\x00", std.fmt.bufPrint(&buf, "{d}", .{mtime}) catch unreachable });
    try chunk(w, "tEXt", &.{ "Thumb::Size\x00", std.fmt.bufPrint(&buf, "{d}", .{size}) catch unreachable });
    try chunk(w, "tEXt", &.{"Software\x00Buzz"});
    try chunk(w, "IDAT", &.{z.written()});
    try chunk(w, "IEND", &.{});
    return out.toOwnedSlice();
}

fn chunk(w: *std.Io.Writer, kind: *const [4]u8, parts: []const []const u8) !void {
    var len: usize = 0;
    for (parts) |part| len += part.len;
    try w.writeInt(u32, @intCast(len), .big);
    var crc: std.hash.Crc32 = .init();
    crc.update(kind);
    try w.writeAll(kind);
    for (parts) |part| {
        crc.update(part);
        try w.writeAll(part);
    }
    try w.writeInt(u32, crc.final(), .big);
}
