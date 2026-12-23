//! Looks through the names on all cores and keeps the best.

const std = @import("std");
const os = @import("os");
const names = @import("names.zig");
const match = @import("match.zig");
const pool = @import("pool.zig");
const Layout = names.Layout;
const Words = match.Words;

/// How many are looked at more closely.
const keep = 96;
/// About as many parts as this are done one by one, each by whoever is free.
const parts = 64;

/// One entry that fits. The better one is the greater number: first its score, then how early in
/// the file it is.
pub const Hit = enum(i64) {
    none = std.math.minInt(i64),
    _,

    inline fn of(points: i32, where: usize) Hit {
        return @fromBackingInt((@as(i64, points) << 32) | (0xffff_ffff - @as(i64, @intCast(where))));
    }
    pub inline fn score(h: Hit) i32 {
        return @intCast(@backingInt(h) >> 32);
    }
    /// Where its first byte (the one before the name) is, counted from the first name.
    pub inline fn at(h: Hit) usize {
        return @intCast(0xffff_ffff - (@backingInt(h) & 0xffff_ffff));
    }
    inline fn beats(a: Hit, b: Hit) bool {
        return @backingInt(a) > @backingInt(b);
    }
    fn before(_: void, a: Hit, b: Hit) bool {
        return a.beats(b);
    }
};

/// Folders that are next to each other and equally good places.
const Part = struct {
    first: u32,
    last: u32,
    /// What being there adds to a score.
    weight: i32,

    fn before(_: void, a: Part, b: Part) bool {
        return if (a.weight != b.weight) a.weight > b.weight else a.first < b.first;
    }
};

/// The names, ready to be searched.
pub const Names = struct {
    l: Layout,
    /// The best places first.
    parts: []const Part,

    pub fn of(a: std.mem.Allocator, b: []const u8) !?Names {
        const l = Layout.of(b) orelse return null;
        const most = l.names_len / parts + 1;
        var all: std.ArrayList(Part) = .empty;
        var from: usize = 0;
        for (0..l.folders) |i| {
            const f = l.folder(i);
            const w = weight(f);
            if (all.items.len > 0) {
                const p = &all.items[all.items.len - 1];
                if (p.weight == w and f.start - from < most) {
                    p.last = @intCast(i + 1);
                    continue;
                }
            }
            from = f.start;
            try all.append(a, .{ .first = @intCast(i), .last = @intCast(i + 1), .weight = w });
        }
        std.sort.pdq(Part, all.items, {}, Part.before);
        return .{ .l = l, .parts = all.items };
    }
};

fn weight(f: names.Folder) i32 {
    var s: i32 = -12 * @as(i32, @min(f.depth, 10));
    if (f.flags.in_project) s -= 10;
    if (f.flags.low) s -= 120;
    if (f.flags.settings) s -= 50;
    return s;
}

/// A folder goes before a file.
const is_folder = 25;

/// What a name's length and first letter take away.
inline fn manner(name: []const u8, dotted: bool) i32 {
    var s: i32 = if (name.len > 60) -30 else -@as(i32, @intCast(name.len / 2));
    if (name.len > 0 and name[0] == '.' and !dotted) s -= 80;
    return s;
}

/// The words found, brought to 0..400.
pub fn worth(sum: i32, words: usize) i32 {
    return @divTrunc(sum * 4, @as(i32, @intCast(words)));
}

/// The most that the words can be worth. Only one can be at a name's front, unless another begins with
/// it.
fn highest(w: *const Words) i32 {
    const n = w.count;
    for (w.slice(), 0..) |x, i| for (w.slice(), 0..) |y, k| {
        if (i != k and std.mem.startsWith(u8, y, x)) return match.whole * 4;
    };
    return worth(match.whole + match.full_word * (@as(i32, @intCast(n)) - 1), n);
}

/// Which words are in the name of a folder or the names above it, and which are all of such a name.
const Mask = packed struct(u16) { some: u8 = 0, whole: u8 = 0 };

const V = @Vector(32, u8);

/// Finds a word's first two letters and its last one, 32 places at a time.
const Finder = struct {
    c: [3]V,
    bit: [3]V,
    last: usize,

    fn of(word: []const u8) Finder {
        // Names are read a little too far, so the last letter may not be far away.
        const last = @min(word.len - 1, names.pad - 65);
        var f: Finder = .{ .c = undefined, .bit = undefined, .last = last };
        for ([_]u8{ word[0], word[@min(1, last)], word[last] }, &f.c, &f.bit) |c, *x, *b| {
            x.* = @splat(c);
            // A letter's big and small form differ in one bit. Setting it lets a few signs through
            // too; `match` looks properly.
            b.* = @splat(if (c >= 'a' and c <= 'z') 32 else 0);
        }
        return f;
    }
    /// Which of the 32 places from `at` (0 or 32) on the word may be at.
    inline fn in(f: *const Finder, v: *const [view]u8, comptime at: usize) u32 {
        var hits = (load(v, at) | f.bit[0]) == f.c[0];
        if (f.last > 0) hits &= (load(v, at + 1) | f.bit[1]) == f.c[1];
        // The "&" changes nothing. It shows the compiler that this stays inside.
        if (f.last > 1) hits &= (load(v, at + (f.last & 63)) | f.bit[2]) == f.c[2];
        return @bitCast(hits);
    }
};

/// How far a step of the search looks: 64 places, and from the last one to the end of the word.
const view = 128;

inline fn load(b: []const u8, at: usize) V {
    return b[at..][0..32].*;
}
/// Where one of the bytes before names is.
inline fn gaps(v: V) u32 {
    return @bitCast((v == @as(V, @splat(0))) | (v == @as(V, @splat('/'))));
}

const Job = struct {
    n: *const Names,
    w: *const Words,
    finders: [match.max_words]Finder,
    /// The most a name can get.
    most: i32,
    masks: []Mask = &.{},
    lock: os.Mutex = .{},
    /// The best so far. An entry has to beat the last of `keep`, `floor`, to get in.
    best: [keep * 2]Hit = undefined,
    len: usize = 0,
    floor: i64 = @backingInt(Hit.none),

    inline fn beaten(j: *const Job) Hit {
        return @fromBackingInt(@atomicLoad(i64, &j.floor, .monotonic));
    }

    fn add(j: *Job, hits: []const Hit) void {
        if (hits.len == 0) return;
        j.lock.lock();
        defer j.lock.unlock();
        for (hits) |h| {
            if (!h.beats(j.beaten())) continue;
            j.best[j.len] = h;
            j.len += 1;
            if (j.len == j.best.len) j.cut();
        }
        if (j.len >= keep) j.cut();
    }
    fn cut(j: *Job) void {
        std.sort.pdq(Hit, j.best[0..j.len], {}, Hit.before);
        if (j.len < keep) return;
        j.len = keep;
        @atomicStore(i64, &j.floor, @backingInt(j.best[keep - 1]), .monotonic);
    }

    /// Which words are in the names of a part's folders themselves.
    fn above(j: *Job, part: usize) void {
        const p = j.n.parts[part];
        const l = &j.n.l;
        for (@max(1, p.first)..@max(1, p.last)) |i| {
            const f = l.folder(i);
            const name = l.nameOf(f);
            const v = l.b[l.names_at + f.name ..][0..view];
            const inside = if (f.name_len < 32) (@as(u32, 1) << @intCast(f.name_len)) - 1 else ~@as(u32, 0);
            var m: Mask = .{};
            for (j.w.slice(), 0..) |word, k| {
                if (f.name_len <= 32 and j.finders[k].in(v, 0) & inside == 0) continue;
                const got = match.place(name, word);
                const bit = @as(u8, 1) << @intCast(k);
                if (got > 0) m.some |= bit;
                if (got == match.whole) m.whole |= bit;
            }
            j.masks[i] = m;
        }
    }

    fn look(j: *Job, part: usize) void {
        const p = j.n.parts[part];
        // Not even the best name there would get in.
        if (j.most + p.weight < j.beaten().score()) return;
        var few: Few = .{ .j = j };
        if (j.masks.len == 0) {
            j.scan(p.first, p.last, p.weight, .{}, &few);
        } else {
            // Folders below the same words are done together.
            var first: usize = p.first;
            while (first < p.last) {
                const m = j.masks[first];
                var last = first + 1;
                while (last < p.last and j.masks[last] == m) last += 1;
                j.scan(first, last, p.weight, m, &few);
                first = last;
            }
        }
        few.empty();
    }

    /// Looks at the entries of folders `first..last`, which are all below the words `far`.
    fn scan(j: *Job, first: usize, last: usize, place: i32, far: Mask, few: *Few) void {
        const l = &j.n.l;
        const from = l.names_at + l.folder(first).start;
        const to = l.names_at + l.end(last - 1);
        // One of the words that must be in the name itself, the longest. When there is none, any of
        // the words will do.
        const must = j.w.bits() & ~far.some;
        var one: ?usize = null;
        for (j.w.slice(), 0..) |word, k| if (must >> @intCast(k) & 1 != 0 and (one == null or word.len > j.w.all[one.?].len)) {
            one = k;
        };
        const s: Scan = .{ .j = j, .from = from, .to = to, .place = place, .far = far, .few = few };
        if (one) |k| s.run(j.finders[k..][0..1], j.w.all[k]) else s.run(j.finders[0..j.w.count], "");
    }
};

/// What one thread found and hasn't told the others.
const Few = struct {
    j: *Job,
    buf: [32]Hit = undefined,
    len: usize = 0,

    inline fn add(f: *Few, h: Hit) void {
        f.buf[f.len] = h;
        f.len += 1;
        if (f.len == f.buf.len) f.empty();
    }
    fn empty(f: *Few) void {
        f.j.add(f.buf[0..f.len]);
        f.len = 0;
    }
};

const Scan = struct {
    j: *Job,
    from: usize,
    to: usize,
    place: i32,
    far: Mask,
    few: *Few,

    /// `word`: the one that is looked for, or "" when there are several.
    fn run(s: *const Scan, finders: []const Finder, word: []const u8) void {
        const b = s.j.n.l.b;
        const single = s.j.w.count == 1;
        // Points a name gets that has the word at its front, and at most when it has it elsewhere.
        const elsewhere = match.full_word * 4 + is_folder + s.place;
        var done = s.from;
        var i = s.from;
        while (i < s.to) : (i += 64) {
            var hits: u64 = 0;
            const v = b[i..][0..view];
            for (finders) |*f| hits |= f.in(v, 0) | @as(u64, f.in(v, 32)) << 32;
            if (hits == 0) continue;
            // Only one at a name's front is good enough.
            if (single and elsewhere < s.j.beaten().score()) {
                hits &= gaps(load(b, i - 1)) | @as(u64, gaps(load(b, i + 31))) << 32;
            }
            while (hits != 0) {
                const here = i + @ctz(hits);
                hits &= hits - 1;
                if (here < done) continue;
                if (here >= s.to) return;
                if (here + word.len > s.to or !match.same(b[here..][0..word.len], word)) continue;
                done = s.look(here, word, single);
            }
        }
    }

    /// Looks at the name around `here`, and says from where to go on.
    inline fn look(s: *const Scan, here: usize, word: []const u8, single: bool) usize {
        const j = s.j;
        const b = j.n.l.b;
        // There is always one: "/" is typed as a gap, so a hit is never on the byte before a name.
        var at = here - 32;
        var g = gaps(load(b, at));
        while (g == 0) {
            at -= 32;
            g = gaps(load(b, at));
        }
        const start = at + 31 - @clz(g);
        const place = s.place + if (b[start] == '/') @as(i32, is_folder) else 0;
        const floor = j.beaten();
        if (single and here != start + 1) {
            const most: i32 = if (match.starts(b[start + 1 ..], here - start - 1)) match.full_word else if (word.len == 1) match.letter_inside else match.inside;
            if (most * 4 + place < floor.score()) return here + 1;
        }
        at = here;
        g = gaps(load(b, at));
        while (g == 0) {
            at += 32;
            g = gaps(load(b, at));
        }
        const end = at + @ctz(g);
        const name = b[start + 1 .. end];
        var missing: u8 = 0;
        var sum: i32 = 0;
        for (j.w.slice(), 0..) |x, k| {
            const got = match.place(name, x);
            sum += got;
            if (got > 0) continue;
            missing |= @as(u8, 1) << @intCast(k);
            if (missing & ~s.far.some != 0) return end;
        }
        if (missing == j.w.bits()) return end;
        const extra = @as(i32, @popCount(missing)) * match.above + @as(i32, @popCount(missing & s.far.whole)) * (match.above_whole - match.above);
        const h: Hit = .of(worth(sum + extra, j.w.count) + place + manner(name, j.w.dotted()), start - j.n.l.names_at);
        if (h.beats(floor)) s.few.add(h);
        return end;
    }
};

/// The best entries for `w`, best first.
pub fn best(a: std.mem.Allocator, n: *const Names, w: *const Words) ![]const Hit {
    const j = try a.create(Job);
    j.* = .{ .n = n, .w = w, .finders = undefined, .most = highest(w) + is_folder };
    for (w.slice(), j.finders[0..w.count]) |word, *f| f.* = .of(word);
    if (w.count > 1) {
        const l = &n.l;
        const masks = try a.alloc(Mask, l.folders);
        masks[0] = .{};
        j.masks = masks;
        pool.each(n.parts.len, j, Job.above);
        for (masks[1..], 1..) |*m, i| {
            const up = masks[l.folder(i).parent];
            m.* = .{ .some = m.some | up.some, .whole = m.whole | up.whole };
        }
    }
    pool.each(n.parts.len, j, Job.look);
    j.cut();
    return j.best[0..j.len];
}
