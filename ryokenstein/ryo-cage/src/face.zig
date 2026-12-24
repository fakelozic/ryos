//! The font of our own words, on title bars above all: the one that was chosen for the panel, as soon as
//! fontconfig has said where it is. Asking takes ten milliseconds, or much longer when fonts were just
//! installed, so it is done beside all else. Until then, and without it, the words are in Inter, which is
//! built in.

const std = @import("std");
const zui = @import("zui");
const text = zui.text;
const sys = zui.os.sys;
const Bell = zui.os.sync.Bell;

pub const Name = [64]u8;

pub const Faces = struct {
    fonts: text.Fonts = .{},
    /// The font of the person's own that is in `fonts`; null: ours.
    file: ?text.system.Mapped = null,
    /// What was asked for last, or empty: ours.
    wanted: Name = @splat(0),
    env: sys.Environ = .empty,
    done: ?Bell = null,
    job: ?*Job = null,

    const Job = struct {
        name: Name,
        env: sys.Environ,
        done: Bell,
        found: ?text.system.Mapped = null,
        ready: std.atomic.Value(bool) = .init(false),
        thread: std.Thread = undefined,

        fn work(job: *Job) void {
            job.found = find(job.env, std.mem.sliceTo(&job.name, 0));
            job.ready.store(true, .release);
            job.done.ring();
        }
    };
    /// There is one at a time. It isn't kept in `Faces`, which moves while the server is being made.
    var the_job: Job = undefined;

    pub const id: text.FaceId = 0;

    pub fn init() Faces {
        var f: Faces = .{};
        f.fonts = ours();
        return f;
    }

    fn ours() text.Fonts {
        var fonts: text.Fonts = .{};
        // It is built in and known to be good.
        _ = fonts.addVariable(zui.ui.fonts.inter_variable, &.{ .wght(520), .opsz(14) }) catch unreachable;
        return fonts;
    }

    /// From now on other fonts are looked for. Without this there is only ours, as in tests.
    pub fn aside(f: *Faces, env: sys.Environ) void {
        f.env = env;
        f.done = Bell.open() catch null;
    }

    pub fn deinit(f: *Faces) void {
        if (f.job) |job| {
            job.thread.join();
            if (job.found) |m| m.unmap();
            f.job = null;
        }
        if (f.file) |m| m.unmap();
        if (f.done) |b| b.close();
    }

    /// Rings when `heard` has something to say; -1: never.
    pub fn bell(f: *const Faces) sys.fd_t {
        return if (f.done) |b| b.fd else -1;
    }

    /// The font of this name, or ours if there is none. True: ours is back, and all words are to be drawn anew.
    pub fn wish(f: *Faces, family: []const u8) bool {
        var name: Name = @splat(0);
        const fits = family.len < name.len and std.mem.findScalar(u8, family, 0) == null;
        if (fits and !std.mem.eql(u8, family, "Inter")) @memcpy(name[0..family.len], family);
        if (std.mem.eql(u8, &name, &f.wanted)) return false;
        f.wanted = name;
        if (name[0] == 0) return f.wear(null);
        f.start();
        return false;
    }

    /// Looks for the one that was asked for.
    pub fn start(f: *Faces) void {
        // The one under way ends first; `heard` goes on with the newest wish.
        if (f.job != null or f.wanted[0] == 0) return;
        const done = f.done orelse return;
        the_job = .{ .name = f.wanted, .env = f.env, .done = done };
        the_job.thread = std.Thread.spawn(.{ .stack_size = 1 << 20 }, Job.work, .{&the_job}) catch return;
        f.job = &the_job;
    }

    /// The bell rang. True: all words are to be drawn anew.
    pub fn heard(f: *Faces) bool {
        _ = (f.done orelse return false).take();
        const job = f.job orelse return false;
        if (!job.ready.load(.acquire)) return false;
        job.thread.join();
        f.job = null;
        if (!std.mem.eql(u8, &job.name, &f.wanted)) {
            if (job.found) |m| m.unmap();
            f.start();
            return false;
        }
        return f.wear(job.found);
    }

    fn wear(f: *Faces, file: ?text.system.Mapped) bool {
        if (file == null and f.file == null) return false;
        const old = f.file;
        f.file = null;
        f.fonts = ours();
        if (file) |m| {
            var fresh: text.Fonts = .{};
            const good = if (fresh.addVariable(m.data, &.{.wght(500)})) |_| true else |_| if (fresh.add(m.data)) |_| true else |_| false;
            if (good) {
                f.fonts = fresh;
                f.file = m;
            } else m.unmap();
        }
        if (old) |m| m.unmap();
        return true;
    }
};

/// The font's file. Null: it isn't installed, or can't be drawn.
fn find(env: sys.Environ, family: []const u8) ?text.system.Mapped {
    var long: [80]u8 = undefined;
    // The font with every weight in one file goes by a longer name in some places. The panel asks the
    // same, and answers are kept for all.
    const families = [_][]const u8{ std.fmt.bufPrint(&long, "{s} Variable", .{family}) catch return null, family, "Inter Variable", "Inter" };
    var fonts: text.Fonts = .{};
    var loaded = text.desktop.load(&fonts, env, &.{.{ .weight = 500, .families = &families }}, 5 * std.time.ns_per_s) catch return null;
    _ = loaded.late.reap();
    const file: text.system.Mapped = .{ .data = fonts.faces[0].font.data };
    if (std.mem.eql(u8, loaded.family(0), families[0]) or std.mem.eql(u8, loaded.family(0), families[1])) return file;
    file.unmap();
    return null;
}

const t = std.testing;

fn waited(f: *Faces) !bool {
    var fds = [_]std.os.linux.pollfd{.{ .fd = f.bell(), .events = std.os.linux.POLL.IN, .revents = 0 }};
    try sys.poll(&fds, 8 * std.time.ns_per_s);
    try t.expect(fds[0].revents != 0);
    return f.heard();
}

/// A computer with one font, "Ours Too", which is Inter under another name: a program called fc-match says so.
const Pretend = struct {
    dir: sys.Path,
    vars: [3][:0]u8,
    block: [3:null]?[*:0]const u8,

    fn init(p: *Pretend) !void {
        const file = zui.os.private_file;
        p.dir = try file.testing_dir.make("ryo-face");
        const at = p.dir.slice();
        try file.replace((try sys.Path.join(&.{ at, "one.ttf" })).slice(), zui.ui.fonts.inter_variable);
        const script = try std.fmt.allocPrint(t.allocator, "#!/bin/sh\ncase \"$*\" in *'Ours Too,'*) f='Ours Too';; *) f=Other;; esac\nprintf '0:%s:{s}/one.ttf' \"$f\"\n", .{at});
        defer t.allocator.free(script);
        const program = try sys.Path.join(&.{ at, "fc-match" });
        try file.replace(program.slice(), script);
        _ = try sys.check(std.os.linux.chmod(program.z(), 0o700));
        p.vars = .{
            try std.fmt.allocPrintSentinel(t.allocator, "PATH={s}:/usr/bin", .{at}, 0),
            try std.fmt.allocPrintSentinel(t.allocator, "HOME={s}", .{at}, 0),
            try t.allocator.dupeSentinel(u8, "XDG_CONFIG_DIRS=/nowhere", 0),
        };
        for (p.vars, 0..) |v, i| p.block[i] = v.ptr;
        p.block[3] = null;
    }
    fn deinit(p: *Pretend) void {
        for (p.vars) |v| t.allocator.free(v);
        zui.os.private_file.testing_dir.removeTree(p.dir.slice()) catch {};
    }
};

test "another font comes a little later, the last wish wins, and one that isn't there leaves ours" {
    var p: Pretend = undefined;
    try p.init();
    defer p.deinit();
    var f: Faces = .init();
    defer f.deinit();
    f.aside(.{ .block = &p.block });
    try t.expect(!f.wish("Inter"));
    try t.expectEqual(null, f.job);

    try t.expect(!f.wish("Ours Too"));
    try t.expect(try waited(&f));
    try t.expect(f.file != null);
    try t.expectEqual(f.file.?.data.ptr, f.fonts.get(Faces.id).font.data.ptr);
    // The same again: nothing is done.
    try t.expect(!f.wish("Ours Too"));
    try t.expectEqual(null, f.job);

    // Ours needs no search.
    try t.expect(f.wish("Inter"));
    try t.expectEqual(null, f.file);
    try t.expect(!f.wish("Ours Too"));
    try t.expect(try waited(&f));

    // Two wishes one after the other: the first is found and put away.
    try t.expect(!f.wish("Nobody's"));
    try t.expect(!f.wish("Nobody's Either"));
    try t.expect(!try waited(&f));
    try t.expect(f.file != null);
    try t.expect(try waited(&f));
    try t.expectEqual(null, f.file);

    // Back to ours while another one is looked for.
    try t.expect(!f.wish("Ours Too"));
    try t.expect(!f.wish("Inter"));
    try t.expect(!try waited(&f));
    try t.expectEqual(null, f.job);
    try t.expectEqual(null, f.file);
    // A name that is too long for any font is none.
    try t.expect(!f.wish(&@as([200]u8, @splat('x'))));
}
