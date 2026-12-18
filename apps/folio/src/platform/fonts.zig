//! The editor's font: JetBrains Mono from the system, found with fontconfig's `fc-match` and
//! mapped read-only (the pages are shared with every other program using the file). Regular
//! is face 0, bold face 1, as `view/View.zig` expects.
//!
//! The order: "JetBrains Mono", then "JetBrainsMono Nerd Font" and "JetBrainsMono NF" (the same
//! letters with icons added), then whatever fontconfig gives for `monospace`. Without
//! fontconfig, a few common paths. All six first lookups run at once: `fc-match` takes about 10 ms, nearly all of it
//! its own start-up. The lookup is from ryos's tally (`desktop_fonts.zig`).
//!
//! All lookups share one second (`limit_ns`): a hung `fc-match` must not keep the window from
//! opening. One that is late is left running, not killed. It may be rebuilding fontconfig's
//! cache, and one killed part-way never finishes it: on this machine a rebuild with no cache took
//! 2.5 s, and killed at 0.5 s it stopped at the same folder on every run, so every start would be
//! late. Left alone, it writes the cache and the next start is quick (8 ms warm, about 100 ms
//! when only the user's fonts are rescanned). It stays a zombie until folio exits.
//!
//! Tests and shots never come here: they embed JetBrains Mono (`test_fonts.zig`), so they look
//! the same on every machine.

const std = @import("std");
const zui = @import("zui");

const text = zui.text;
const font_name = @import("font_name.zig");
const sys = zui.os.sys;
const spawn = zui.os.spawn;
const linux = std.os.linux;

/// The families tried, in order, before `monospace`. "JetBrainsMono NF" is the Nerd Fonts
/// build's short name (the copy in assets/fonts is one).
const families = [_][]const u8{ "JetBrains Mono", "JetBrainsMono Nerd Font", "JetBrainsMono NF" };

/// How long all the lookups may take together.
pub const limit_ns = std.time.ns_per_s;

/// What was loaded: the family as the status bar names it.
pub const Loaded = struct {
    name_buf: [64]u8 = undefined,
    name_len: u8 = 0,
    /// A lookup that could have changed the font didn't answer in time: this may not be the
    /// font fontconfig would give. (A late one for a family after the one used doesn't count.)
    unsure: bool = false,

    pub fn name(l: *const Loaded) []const u8 {
        return l.name_buf[0..l.name_len];
    }
};

/// The `fc-match` runs that didn't finish in time, still running (see the top of the file).
pub const Left = struct {
    /// Room for every lookup: the six first ones and the two for `monospace`.
    pids: [families.len * 2 + 2]linux.pid_t = undefined,
    count: u8 = 0,

    fn add(l: *Left, pid: linux.pid_t) void {
        l.pids[l.count] = pid;
        l.count += 1;
    }

    pub fn slice(l: *const Left) []const linux.pid_t {
        return l.pids[0..l.count];
    }
};

/// Adds the regular and the bold face to `fonts`. `NoFont` when nothing at all is found; `Late`
/// when nothing is found but some lookup didn't answer within `limit`. `left` gets the late ones.
pub fn load(fonts: *text.Fonts, env: sys.Environ, limit: u64, left: *Left) !Loaded {
    const deadline = sys.monoNs() + limit;
    var asks: [families.len][2]Ask = undefined;
    for (families, 0..) |family, i| {
        asks[i][0] = .start(env, family, 400);
        asks[i][1] = .start(env, family, 700);
    }
    var found: ?[2]Found = null;
    var unsure = false;
    for (families, 0..) |family, i| {
        const before = left.count;
        const regular = asks[i][0].finish(family, deadline, left);
        const bold = asks[i][1].finish(family, deadline, left);
        if (found != null) {
            if (regular) |r| r.release();
            if (bold) |b| b.release();
            continue;
        }
        if (left.count > before) unsure = true;
        found = pair(regular, bold);
    }
    // Once the time is up fontconfig isn't asked again: it would be late too.
    if (found == null) {
        if (sys.monoNs() < deadline) {
            const before = left.count;
            const asked = [2]Ask{ .start(env, "monospace", 400), .start(env, "monospace", 700) };
            const regular = asked[0].finish(null, deadline, left);
            const bold = asked[1].finish(null, deadline, left);
            if (left.count > before) unsure = true;
            found = pair(regular, bold);
        } else unsure = true;
    }
    if (found == null) {
        const data = fallback() orelse return if (unsure) error.Late else error.NoFont;
        // The file's own family name: nothing else names it here.
        var buf: [64]u8 = undefined;
        const named = font_name.family(data, &buf) orelse "monospace";
        found = .{ .of(data, named), .of(data, named) };
    }
    const f = &found.?;
    // The bold may be the regular's own mapping (none found, or the fallback file).
    const same = f[1].data.ptr == f[0].data.ptr;
    // A face that couldn't be added is unmapped; one in `fonts` stays, as `fonts` points into it.
    add(fonts, f[0].data, 400) catch |err| {
        f[0].release();
        if (!same) f[1].release();
        return err;
    };
    add(fonts, f[1].data, 700) catch |err| {
        if (!same) f[1].release();
        return err;
    };
    var loaded: Loaded = .{ .unsure = unsure };
    const shown = if (std.mem.indexOf(u8, f[0].family(), "JetBrains") != null) "JetBrains Mono" else f[0].family();
    const n = @min(shown.len, loaded.name_buf.len);
    @memcpy(loaded.name_buf[0..n], shown[0..n]);
    loaded.name_len = @intCast(n);
    return loaded;
}

/// A family's regular and bold, or null without a regular: then its bold is unmapped (review
/// A11). Without a bold, the regular serves as both.
fn pair(regular: ?Found, bold: ?Found) ?[2]Found {
    const r = regular orelse {
        if (bold) |b| b.release();
        return null;
    };
    return .{ r, bold orelse r };
}

/// A face from a mapped file: a variable font at the weight, a static one as it is.
fn add(fonts: *text.Fonts, data: []const u8, weight: u16) !void {
    if (fonts.addVariable(data, &.{.{ .tag = "wght".*, .value = @floatFromInt(weight) }})) |_| return else |_| {}
    _ = try fonts.add(data);
}

const Found = struct {
    data: []const u8,
    /// The family fontconfig named.
    family_buf: [64]u8 = undefined,
    family_len: u8 = 0,

    fn of(data: []const u8, name: []const u8) Found {
        var f: Found = .{ .data = data };
        const n = @min(name.len, f.family_buf.len);
        @memcpy(f.family_buf[0..n], name[0..n]);
        f.family_len = @intCast(n);
        return f;
    }

    fn family(f: *const Found) []const u8 {
        return f.family_buf[0..f.family_len];
    }

    fn release(f: Found) void {
        const mapped: text.system.Mapped = .{ .data = f.data };
        mapped.unmap();
    }
};

/// One `fc-match` under way.
const Ask = struct {
    pid: ?linux.pid_t = null,
    out: sys.fd_t = -1,
    /// Readable once it has exited; -1 where pidfds are refused (a seccomp filter).
    exited: sys.fd_t = -1,

    fn start(env: sys.Environ, family: []const u8, weight: u16) Ask {
        const program = spawn.onPath(env, "fc-match") orelse return .{};
        var buf: [256]u8 = undefined;
        const pat = pattern(family, weight, &buf) orelse return .{};
        var fds: [2]sys.fd_t = undefined;
        _ = sys.check(linux.pipe2(&fds, .{ .CLOEXEC = true })) catch return .{};
        defer sys.close(fds[1]);
        // The face's index and its file: an index above 0 is a face of a collection, which
        // zui's parser doesn't read.
        const pid = spawn.spawn(program.z(), &.{ "fc-match", "-f", "%{index}:%{family[0]}:%{file}", pat }, .{ .environ = env, .stdout = fds[1] }) catch {
            sys.close(fds[0]);
            return .{};
        };
        return .{ .pid = pid, .out = fds[0], .exited = spawn.exitFd(pid) catch -1 };
    }

    /// The file, mapped and parsed, or null. With `family`, null too when fontconfig found
    /// another family instead (it always finds something). One not done by `deadline` (its
    /// answer read and its exit seen) is added to `left` and still running.
    fn finish(a: Ask, family: ?[]const u8, deadline: u64, left: *Left) ?Found {
        const pid = a.pid orelse return null;
        defer sys.close(a.out);
        defer if (a.exited >= 0) sys.close(a.exited);
        var buf: [4200]u8 = undefined;
        var len: usize = 0;
        var reading = true;
        const exit = while (true) {
            if (!reading) if (spawn.tryWait(pid) catch return null) |e| break e;
            // Past the deadline the poll doesn't wait, but what is already there is still taken:
            // the lookups are read one after another, and a later one has often answered by then.
            const remaining = deadline -| sys.monoNs();
            var fds = [2]linux.pollfd{
                .{ .fd = if (reading) a.out else -1, .events = linux.POLL.IN, .revents = 0 },
                .{ .fd = if (reading) -1 else a.exited, .events = linux.POLL.IN, .revents = 0 },
            };
            // Its exit wakes the poll; without a pidfd, a 1 ms poll instead.
            const wait = if (!reading and a.exited < 0) @min(remaining, std.time.ns_per_ms) else remaining;
            sys.poll(&fds, wait) catch {
                left.add(pid);
                return null;
            };
            if (reading and fds[0].revents != 0) {
                const n = sys.read(a.out, buf[len..]) catch |err| switch (err) {
                    error.Interrupted => continue,
                    else => 0,
                };
                len += n;
                // The end, or more than an answer holds: either way, nothing more is read.
                if (n == 0 or len == buf.len) reading = false;
                continue;
            }
            if (!reading and fds[1].revents != 0) continue;
            if (sys.monoNs() >= deadline) {
                left.add(pid);
                return null;
            }
        };
        if (!exit.success()) return null;
        const line = std.mem.trim(u8, buf[0..len], " \n");
        const index, const rest = std.mem.cutScalar(u8, line, ':') orelse return null;
        if (!std.mem.eql(u8, index, "0")) return null;
        const got, const file = std.mem.cutScalar(u8, rest, ':') orelse return null;
        if (family) |f| if (!std.ascii.eqlIgnoreCase(f, got)) return null;
        const path = sys.Path.from(file) catch return null;
        const data = mapFont(path.z()) orelse return null;
        return .of(data, got);
    }
};

/// `family:weight=name` with fontconfig's special characters escaped.
fn pattern(family: []const u8, weight: u16, buf: []u8) ?[:0]const u8 {
    var w: std.Io.Writer = .fixed(buf);
    for (family) |c| {
        if (c == '\\' or c == '-' or c == ':' or c == ',') w.writeByte('\\') catch return null;
        w.writeByte(c) catch return null;
    }
    w.print(":weight={s}", .{if (weight >= 650) "bold" else "regular"}) catch return null;
    w.writeByte(0) catch return null;
    const out = w.buffered();
    return out[0 .. out.len - 1 :0];
}

fn mapFont(path: [*:0]const u8) ?[]const u8 {
    const mapped = text.system.map(path) orelse return null;
    _ = text.Font.init(mapped.data) catch {
        mapped.unmap();
        return null;
    };
    return mapped.data;
}

const mono_paths = [_][*:0]const u8{
    "/usr/share/fonts/jetbrains-mono-fonts/JetBrainsMono-Regular.ttf",
    "/usr/share/fonts/google-noto/NotoSansMono-Regular.ttf",
    "/usr/share/fonts/noto/NotoSansMono-Regular.ttf",
    "/usr/share/fonts/truetype/noto/NotoSansMono-Regular.ttf",
    "/usr/share/fonts/dejavu-sans-mono-fonts/DejaVuSansMono.ttf",
    "/usr/share/fonts/TTF/DejaVuSansMono.ttf",
    "/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf",
};

/// Without fontconfig: a common monospace file.
fn fallback() ?[]const u8 {
    for (mono_paths) |p| if (mapFont(p)) |data| return data;
    return null;
}

test "a pattern escapes fontconfig's special characters" {
    var buf: [64]u8 = undefined;
    try std.testing.expectEqualStrings("A\\-B\\:C\\,D:weight=bold", pattern("A-B:C,D", 700, &buf).?);
    var small: [8]u8 = undefined;
    try std.testing.expect(pattern("JetBrains Mono", 400, &small) == null);
}

test "this machine's monospace font loads as two faces, or there is none" {
    var fonts: text.Fonts = .{};
    var left: Left = .{};
    defer stopAll(&left);
    const loaded = load(&fonts, .of(std.testing.environ), limit_ns, &left) catch |err| {
        try std.testing.expectEqual(error.NoFont, err);
        return;
    };
    try std.testing.expectEqual(2, fonts.count);
    try std.testing.expect(loaded.name().len > 0);
    try std.testing.expect(!loaded.unsure);
    try std.testing.expectEqual(0, left.count);
    try std.testing.expect(fonts.faces[0].font.glyphIndex('0') != 0);
}

test "without fontconfig, the font found is named by its own name table, not \"monospace\" (review A7)" {
    var fonts: text.Fonts = .{};
    var left: Left = .{};
    defer stopAll(&left);
    // No PATH: no fc-match, so a common file is used.
    const loaded = load(&fonts, .empty, limit_ns, &left) catch |err| {
        try std.testing.expectEqual(error.NoFont, err);
        return;
    };
    try std.testing.expect(!loaded.unsure);
    var buf: [64]u8 = undefined;
    const own = font_name.family(fonts.faces[0].font.data, &buf).?;
    const want = if (std.mem.indexOf(u8, own, "JetBrains") != null) "JetBrains Mono" else own;
    try std.testing.expectEqualStrings(want, loaded.name());
    try std.testing.expect(!std.mem.eql(u8, loaded.name(), "monospace"));
}

const testing = std.testing;
const test_fonts = @import("../test_fonts.zig");

/// A fake `fc-match`, alone on PATH, with JetBrains Mono beside it as `R.ttf` and `B.ttf`. In
/// `body` (shell), `$3` is the pattern, `$D` the folder and `answer` prints a match for the
/// family asked.
const Fake = struct {
    tmp: testing.TmpDir,
    dir_buf: [4096]u8 = undefined,
    dir_len: usize = 0,
    path_var: [4200]u8 = undefined,
    block: [1:null]?[*:0]const u8 = undefined,
    left: Left = .{},

    fn init(f: *Fake, body: []const u8) !void {
        const io = testing.io;
        f.* = .{ .tmp = testing.tmpDir(.{ .iterate = true }) };
        errdefer f.tmp.cleanup();
        f.dir_len = try f.tmp.dir.realPath(io, &f.dir_buf);
        try f.tmp.dir.writeFile(io, .{ .sub_path = "R.ttf", .data = test_fonts.regular });
        try f.tmp.dir.writeFile(io, .{ .sub_path = "B.ttf", .data = test_fonts.bold });
        var script_buf: [2000]u8 = undefined;
        const script = try std.fmt.bufPrint(&script_buf,
            \\#!/bin/sh
            \\PATH=/usr/bin:/bin
            \\D='{s}'
            \\answer() {{ case "$3" in *bold) f=B;; *) f=R;; esac; printf '0:%s:%s' "${{3%%:*}}" "$D/$f.ttf"; }}
            \\{s}
            \\
        , .{ f.dir(), body });
        try f.tmp.dir.writeFile(io, .{ .sub_path = "fc-match", .data = script });
        var path_buf: [4200]u8 = undefined;
        const program = try std.fmt.bufPrintSentinel(&path_buf, "{s}/fc-match", .{f.dir()}, 0);
        _ = try sys.check(linux.chmod(program, 0o755));
        const path_var = try std.fmt.bufPrintSentinel(&f.path_var, "PATH={s}", .{f.dir()}, 0);
        f.block = .{path_var.ptr};
    }

    fn dir(f: *const Fake) []const u8 {
        return f.dir_buf[0..f.dir_len];
    }

    fn env(f: *const Fake) sys.Environ {
        return .{ .block = &f.block };
    }

    fn deinit(f: *Fake) void {
        stopAll(&f.left);
        f.tmp.cleanup();
    }
};

/// Ends and collects every `fc-match` still running, as the tests mustn't leave any.
fn stopAll(left: *Left) void {
    for (left.slice()) |pid| {
        spawn.kill(pid);
        _ = spawn.wait(pid) catch {};
    }
    left.count = 0;
}

fn openFds() !usize {
    var d = try std.Io.Dir.openDirAbsolute(testing.io, "/proc/self/fd", .{ .iterate = true });
    defer d.close(testing.io);
    var it = d.iterate();
    var n: usize = 0;
    while (try it.next(testing.io)) |_| n += 1;
    return n;
}

/// `load` with the fake, timed: what it gave, and how long it took.
fn loadTimed(f: *Fake, fonts: *text.Fonts, limit: u64) struct { anyerror!Loaded, u64 } {
    const start = sys.monoNs();
    const result = load(fonts, f.env(), limit, &f.left);
    return .{ result, sys.monoNs() - start };
}

const ms = std.time.ns_per_ms;

test "a quick fc-match is used: its regular and bold, nothing left running, no fd kept (review A6)" {
    var f: Fake = undefined;
    try f.init("answer \"$@\"");
    defer f.deinit();
    const fds = try openFds();
    var fonts: text.Fonts = .{};
    const loaded, const took = loadTimed(&f, &fonts, limit_ns);
    const l = try loaded;
    try testing.expectEqualStrings("JetBrains Mono", l.name());
    try testing.expect(!l.unsure);
    try testing.expectEqual(0, f.left.count);
    try testing.expect(took < limit_ns / 2);
    try testing.expectEqual(2, fonts.count);
    // Bold is the bold file: its advance for "m" differs from regular's at one size? Not in a
    // monospace font, so compare the files' own bytes instead.
    try testing.expectEqualSlices(u8, test_fonts.regular, fonts.faces[0].font.data);
    try testing.expectEqualSlices(u8, test_fonts.bold, fonts.faces[1].font.data);
    try testing.expectEqual(fds, try openFds());
}

test "a hung fc-match costs the limit and no more; fontconfig isn't asked again (review A6)" {
    var f: Fake = undefined;
    try f.init("exec sleep 30");
    defer f.deinit();
    const fds = try openFds();
    var fonts: text.Fonts = .{};
    const loaded, const took = loadTimed(&f, &fonts, 200 * ms);
    if (loaded) |l| try testing.expect(l.unsure) else |err| try testing.expectEqual(error.Late, err);
    try testing.expect(took >= 200 * ms);
    try testing.expect(took < 600 * ms);
    // The six first lookups; not the two for monospace.
    try testing.expectEqual(6, f.left.count);
    try testing.expectEqual(fds, try openFds());
}

test "one that answers but doesn't exit is late too (review A6)" {
    var f: Fake = undefined;
    try f.init("answer \"$@\"; exec >&-; exec sleep 30");
    defer f.deinit();
    var fonts: text.Fonts = .{};
    const loaded, const took = loadTimed(&f, &fonts, 200 * ms);
    if (loaded) |l| try testing.expect(l.unsure) else |err| try testing.expectEqual(error.Late, err);
    try testing.expect(took < 600 * ms);
    try testing.expectEqual(6, f.left.count);
}

test "a late fc-match is left to finish, as one rebuilding the cache must be (review A6)" {
    var f: Fake = undefined;
    // As fontconfig writes its cache before it answers.
    try f.init("sleep 0.3; : > \"$D/done.$$\"; answer \"$@\"");
    defer f.deinit();
    var fonts: text.Fonts = .{};
    const loaded, _ = loadTimed(&f, &fonts, 100 * ms);
    if (loaded) |l| try testing.expect(l.unsure) else |err| try testing.expectEqual(error.Late, err);
    try testing.expectEqual(6, f.left.count);
    for (f.left.slice()) |pid| _ = try spawn.wait(pid);
    f.left.count = 0;
    var done: usize = 0;
    var it = f.tmp.dir.iterate();
    while (try it.next(testing.io)) |e| {
        if (std.mem.startsWith(u8, e.name, "done.")) done += 1;
    }
    try testing.expectEqual(6, done);
}

test "only a late lookup that could change the font makes it unsure (review A6)" {
    // The first family answers; the two after it hang. The font is right, just not quick.
    {
        var f: Fake = undefined;
        try f.init("case \"$3\" in 'JetBrains Mono:'*) answer \"$@\";; *) exec sleep 30;; esac");
        defer f.deinit();
        var fonts: text.Fonts = .{};
        const loaded, _ = loadTimed(&f, &fonts, 200 * ms);
        const l = try loaded;
        try testing.expect(!l.unsure);
        try testing.expectEqualStrings("JetBrains Mono", l.name());
        try testing.expectEqual(4, f.left.count);
    }
    // The first family hangs; the next one answers. It may not be the font fontconfig gives.
    {
        var f: Fake = undefined;
        try f.init("case \"$3\" in 'JetBrains Mono:'*) exec sleep 30;; *) answer \"$@\";; esac");
        defer f.deinit();
        var fonts: text.Fonts = .{};
        const loaded, _ = loadTimed(&f, &fonts, 200 * ms);
        const l = try loaded;
        try testing.expect(l.unsure);
        try testing.expectEqualStrings("JetBrains Mono", l.name());
        try testing.expectEqual(2, f.left.count);
    }
    // Only the bold of the first family hangs: bold would fall back to regular.
    {
        var f: Fake = undefined;
        try f.init("case \"$3\" in 'JetBrains Mono:weight=bold') exec sleep 30;; *) answer \"$@\";; esac");
        defer f.deinit();
        var fonts: text.Fonts = .{};
        const loaded, _ = loadTimed(&f, &fonts, 200 * ms);
        const l = try loaded;
        try testing.expect(l.unsure);
        try testing.expectEqual(1, f.left.count);
    }
}

test "without a pidfd, the exit is still seen, and a hung one is still late (review A6)" {
    var f: Fake = undefined;
    try f.init("case \"$3\" in *bold) exec >&-; exec sleep 30;; *) answer \"$@\";; esac");
    defer f.deinit();
    var regular = Ask.start(f.env(), "JetBrains Mono", 400);
    var bold = Ask.start(f.env(), "JetBrains Mono", 700);
    try testing.expect(regular.exited >= 0 and bold.exited >= 0);
    sys.close(regular.exited);
    regular.exited = -1;
    sys.close(bold.exited);
    bold.exited = -1;
    const deadline = sys.monoNs() + 200 * ms;
    const found = regular.finish("JetBrains Mono", deadline, &f.left) orelse return error.TestExpectedFound;
    defer found.release();
    try testing.expect(sys.monoNs() < deadline);
    try testing.expectEqual(0, f.left.count);
    try testing.expect(bold.finish("JetBrains Mono", deadline, &f.left) == null);
    try testing.expect(sys.monoNs() >= deadline);
    try testing.expectEqual(1, f.left.count);
}

/// How many mappings of `name` in the fake's folder this process has.
fn mappings(f: *const Fake, name: []const u8) !usize {
    // Read to the end: /proc files say their size is 0, so nothing sized by a stat works.
    var all: std.ArrayList(u8) = .empty;
    defer all.deinit(testing.allocator);
    const fd = try sys.open("/proc/self/maps", .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
    defer sys.close(fd);
    while (true) {
        try all.ensureUnusedCapacity(testing.allocator, 4096);
        const n = try sys.read(fd, all.unusedCapacitySlice());
        if (n == 0) break;
        all.items.len += n;
    }
    const maps = all.items;
    var buf: [4200]u8 = undefined;
    const path = try std.fmt.bufPrint(&buf, "{s}/{s}", .{ f.dir(), name });
    var n: usize = 0;
    var lines = std.mem.splitScalar(u8, maps, '\n');
    while (lines.next()) |l| {
        if (std.mem.endsWith(u8, l, path)) n += 1;
    }
    return n;
}

test "a family whose bold is found but not its regular keeps nothing mapped (review A11)" {
    var f: Fake = undefined;
    // Every family's regular comes back as another family; its bold is found. Then monospace
    // answers both.
    try f.init(
        \\case "$3" in
        \\  monospace:*) answer "$@";;
        \\  *:weight=regular) printf '0:Other:%s' "$D/R.ttf";;
        \\  *) answer "$@";;
        \\esac
    );
    defer f.deinit();
    var fonts: text.Fonts = .{};
    _ = try load(&fonts, f.env(), limit_ns, &f.left);
    try testing.expectEqual(2, fonts.count);
    // Only monospace's two faces, the ones in use: the three bolds without a regular are gone.
    try testing.expectEqual(1, try mappings(&f, "R.ttf"));
    try testing.expectEqual(1, try mappings(&f, "B.ttf"));
}

test "monospace's bold without its regular isn't kept either (review A11)" {
    var f: Fake = undefined;
    // No regular anywhere (monospace's fails outright); every bold is found. A common font file
    // is used, if this machine has one.
    try f.init(
        \\case "$3" in
        \\  monospace:weight=regular) exit 1;;
        \\  *:weight=regular) printf '0:Other:%s' "$D/R.ttf";;
        \\  *) answer "$@";;
        \\esac
    );
    defer f.deinit();
    var fonts: text.Fonts = .{};
    _ = load(&fonts, f.env(), limit_ns, &f.left) catch |err| try testing.expectEqual(error.NoFont, err);
    try testing.expectEqual(0, f.left.count);
    try testing.expectEqual(0, try mappings(&f, "R.ttf"));
    try testing.expectEqual(0, try mappings(&f, "B.ttf"));
}

test "a face that can't be added is unmapped; one added stays (review A11)" {
    var f: Fake = undefined;
    try f.init("answer \"$@\"");
    defer f.deinit();
    // No room at all: neither face is kept.
    {
        var fonts: text.Fonts = .{};
        fonts.count = text.Fonts.max_faces;
        try testing.expectError(error.TooManyFaces, load(&fonts, f.env(), limit_ns, &f.left));
        try testing.expectEqual(0, try mappings(&f, "R.ttf"));
        try testing.expectEqual(0, try mappings(&f, "B.ttf"));
    }
    // Room for the regular only: it stays mapped, as `fonts` uses it.
    {
        var fonts: text.Fonts = .{};
        fonts.count = text.Fonts.max_faces - 1;
        try testing.expectError(error.TooManyFaces, load(&fonts, f.env(), limit_ns, &f.left));
        try testing.expectEqual(1, try mappings(&f, "R.ttf"));
        try testing.expectEqual(0, try mappings(&f, "B.ttf"));
    }
}
