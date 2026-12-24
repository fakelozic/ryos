//! The columns of the list, what each says about an app or a process, and the search: plain words,
//! and terms such as `cpu>5`, `user:root`, `state:running`.

const std = @import("std");
const zui = @import("zui");
const model = @import("model.zig");
const words = @import("words.zig");
const Item = model.Item;
const Part = model.Part;
const Metric = model.Metric;

pub const Column = enum {
    name,
    pid,
    ppid,
    user,
    state,
    cpu,
    mem,
    gpu,
    disk,
    net,
    threads,
    started,
    nice,
    read,
    write,
    down,
    up,
    rss,
    swap,
    fds,
    group,
    wait,
    cmd,

    pub fn title(c: Column) []const u8 {
        return switch (c) {
            .name => "Name",
            .pid => "PID",
            .ppid => "Parent PID",
            .user => "User",
            .state => "Status",
            .cpu => "CPU",
            .mem => "Memory",
            .gpu => "GPU",
            .disk => "Disk",
            .net => "Network",
            .threads => "Threads",
            .started => "Started",
            .nice => "Nice",
            .read => "Read",
            .write => "Write",
            .down => "Download",
            .up => "Upload",
            .rss => "RSS",
            .swap => "Swap",
            .fds => "Open files",
            .group => "Control group",
            .wait => "Waits for",
            .cmd => "Command",
        };
    }

    pub fn width(c: Column) f32 {
        return switch (c) {
            .name => 184,
            .pid => 72,
            .ppid => 92,
            .user => 80,
            .state => 90,
            .cpu => 72,
            .mem => 87,
            .gpu => 70,
            .disk => 100,
            .net => 106,
            .threads => 86,
            .started => 93,
            .nice => 64,
            .read, .write, .up => 94,
            .down => 104,
            .rss => 85,
            .swap => 83,
            .fds => 95,
            .group => 210,
            .wait => 150,
            .cmd => 230,
        };
    }

    pub fn metric(c: Column) ?Metric {
        return switch (c) {
            .cpu => .cpu,
            .mem => .mem,
            .gpu => .gpu,
            .disk => .disk,
            .net => .net,
            else => null,
        };
    }
    pub fn of(m: Metric) Column {
        return switch (m) {
            .cpu => .cpu,
            .mem => .mem,
            .gpu => .gpu,
            .disk => .disk,
            .net => .net,
        };
    }

    /// Small ones first, when a click sorts by it.
    pub fn rises(c: Column) bool {
        return switch (c) {
            .name, .user, .state, .cmd, .pid, .group, .wait => true,
            else => false,
        };
    }
    /// Told only when asked for (`read.Extra`).
    pub fn isExtra(c: Column) bool {
        return switch (c) {
            .swap, .fds, .wait => true,
            else => false,
        };
    }
    pub fn isText(c: Column) bool {
        return switch (c) {
            .name, .user, .state, .group, .wait, .cmd => true,
            else => false,
        };
    }
};

pub const Set = std.enums.EnumSet(Column);

/// Who asks: at which second, and what this PC can tell.
pub const Look = struct {
    /// Not now but `Model.then`.
    back: bool = false,
    gpu: bool = true,
    net: bool = true,
    /// That second was only recorded: of the apps their processor and memory, no more.
    recorded: bool = false,

    pub fn part(l: Look, i: *const Item, p: Part) f32 {
        const nan = std.math.nan(f32);
        switch (p) {
            .gpu => if (!l.gpu) return nan,
            .net, .down => if (!l.net) return nan,
            else => {},
        }
        return if (l.back) i.then[@backingInt(p)] else i.v[@backingInt(p)];
    }

    /// The number in a column; NaN when it isn't known, or is no number.
    pub fn number(l: Look, i: *const Item, c: Column) f32 {
        const nan = std.math.nan(f32);
        if (i.kind.bare() and c != .mem) return nan;
        if (l.recorded and c != .cpu and c != .mem) return nan;
        return switch (c) {
            .pid => @floatFromInt(i.pid),
            .ppid => if (i.app == null) nan else @floatFromInt(i.parent),
            .cpu => l.part(i, .cpu),
            .mem => l.part(i, .mem),
            .gpu => l.part(i, .gpu),
            .disk => l.part(i, .disk),
            .net => l.part(i, .net),
            .read => l.part(i, .read),
            .write => @max(0, l.part(i, .disk) - l.part(i, .read)) + 0 * l.part(i, .disk),
            .down => l.part(i, .down),
            .up => @max(0, l.part(i, .net) - l.part(i, .down)) + 0 * l.part(i, .net),
            .threads => l.part(i, .threads),
            // Too many seconds for this: `App.Order` looks at them itself.
            .started => if (i.started == std.math.maxInt(i64)) nan else @floatFromInt(i.started),
            .nice => @floatFromInt(i.nice),
            .rss => i.extra.rss,
            .swap => i.extra.swap,
            .fds => if (i.extra.fds < 0) nan else @floatFromInt(i.extra.fds),
            .name, .user, .state, .group, .wait, .cmd => nan,
        };
    }

    pub fn text(l: Look, i: *const Item, c: Column) []const u8 {
        if (l.recorded and c != .name) return "";
        return switch (c) {
            .name => i.name,
            .user => i.user,
            .state => if (i.kind.bare()) "" else i.state.words(),
            .group => shortGroup(i.group),
            .wait => i.extra.wait(),
            .cmd => i.cmd,
            else => "",
        };
    }

    /// What stands in the list.
    pub fn cell(l: Look, i: *const Item, c: Column, now: i64, twelve: bool, buf: []u8) []const u8 {
        if (c.isText()) {
            const t = l.text(i, c);
            return if (t.len > 0) t else "—";
        }
        const v = l.number(i, c);
        if (std.math.isNan(v)) return "—";
        return switch (c) {
            .started => words.clock(i.started, now, twelve, buf),
            .cpu, .gpu => words.amount(.cpu, v, buf),
            .mem, .rss, .swap => words.amount(.mem, v, buf),
            .disk, .net, .read, .write, .down, .up => words.amount(.net, v, buf),
            else => std.fmt.bufPrint(buf, "{d:.0}", .{v}) catch "",
        };
    }
};

/// "/user.slice/…/app.slice/app-x.scope" is known by its last two parts.
pub fn shortGroup(path: []const u8) []const u8 {
    var at = path.len;
    for (0..2) |_| at = std.mem.findScalarLast(u8, path[0..at], '/') orelse return path;
    return path[at + 1 ..];
}

/// What was typed into the search.
pub const Filter = struct {
    terms: [12]Term = undefined,
    count: usize = 0,

    const Term = union(enum) {
        plain: Plain,
        number: struct { column: Column, above: bool, same: bool = false, v: f32 },
        /// Not finished being typed: "cpu>". All fit.
        any,
        words: struct { column: Column, w: []const u8, whole: bool = false },
    };

    /// A word looked for in everything an app or a process is called: accents, signs and capitals don't
    /// count, and typing mistakes aren't forgiven. In a list this long something is always one letter away.
    pub const Plain = struct {
        /// As it was typed.
        w: []const u8,
        q: zui.find.Question,

        pub fn in(p: *const Plain, name: []const u8) bool {
            return p.q.fits(&.{name});
        }
        /// A command is no name: as a whole "ub" would be the first letters of every "/usr/bin/…", and
        /// only its first half would be looked at.
        fn inCommand(p: *const Plain, cmd: []const u8) bool {
            var it = std.mem.tokenizeAny(u8, cmd, " /");
            while (it.next()) |x| if (p.in(x)) return true;
            return false;
        }
    };

    const names = .{
        .{ "cpu", .cpu },      .{ "mem", .mem },         .{ "memory", .mem }, .{ "gpu", .gpu },     .{ "disk", .disk },
        .{ "net", .net },      .{ "network", .net },     .{ "read", .read },  .{ "write", .write }, .{ "down", .down },
        .{ "up", .up },        .{ "threads", .threads }, .{ "rss", .rss },    .{ "swap", .swap },   .{ "files", .fds },
        .{ "fds", .fds },      .{ "nice", .nice },       .{ "pid", .pid },    .{ "user", .user },   .{ "state", .state },
        .{ "status", .state }, .{ "name", .name },       .{ "cmd", .cmd },    .{ "command", .cmd }, .{ "group", .group },
        .{ "wait", .wait },
    };
    const table: std.StaticStringMap(Column) = .initComptime(names);

    /// The words stay `q`'s.
    pub fn of(q: []const u8) Filter {
        var f: Filter = .{};
        var it = std.mem.tokenizeScalar(u8, q, ' ');
        while (it.next()) |w| {
            if (term(w)) |t| {
                f.add(t);
                continue;
            }
            // A path's parts are words of their own. Only signs ask for nothing.
            var parts = std.mem.tokenizeScalar(u8, w, '/');
            while (parts.next()) |x| {
                const plain: Plain = .{ .w = x, .q = .init(x) };
                if (!plain.q.empty()) f.add(.{ .plain = plain });
            }
        }
        return f;
    }
    fn add(f: *Filter, t: Term) void {
        if (f.count == f.terms.len) return;
        f.terms[f.count] = t;
        f.count += 1;
    }

    /// Null for a plain word.
    fn term(w: []const u8) ?Term {
        if (std.mem.findAny(u8, w, "<>:")) |i| {
            var low: [12]u8 = undefined;
            if (i <= low.len) if (table.get(std.ascii.lowerString(&low, w[0..i]))) |c| {
                const rest = w[i + 1 ..];
                if (w[i] == ':') {
                    return if (rest.len > 0) .{ .words = .{ .column = c, .w = rest } } else .any;
                } else if (!c.isText()) {
                    const same = std.mem.startsWith(u8, rest, "=");
                    const digits = std.mem.trimEnd(u8, rest[@intFromBool(same)..], "%");
                    if (digits.len == 0) return .any;
                    if (std.fmt.parseFloat(f32, digits)) |v| return .{ .number = .{ .column = c, .above = w[i] == '>', .same = same, .v = v } } else |_| {}
                }
            };
        }
        return null;
    }

    /// `user:sam` is only sam where there is one, not samuel too. Where nobody is called that, as
    /// while it is being typed, a part of the name does.
    pub fn knowUsers(f: *Filter, procs: []const *Item) void {
        for (f.terms[0..f.count]) |*t| switch (t.*) {
            .words => |*x| if (x.column == .user) {
                x.whole = for (procs) |p| {
                    if (std.ascii.eqlIgnoreCase(p.user, x.w)) break true;
                } else false;
            },
            else => {},
        };
    }

    /// "cpu" on the way to "cpu>5" would empty the list. A column's name that is in nothing of its own
    /// asks for nothing yet.
    pub fn forgive(f: *Filter, l: Look, procs: []const *Item, apps: []const *Item) void {
        for (f.terms[0..f.count]) |*t| switch (t.*) {
            .plain => |x| {
                var low: [12]u8 = undefined;
                if (x.w.len > low.len or table.get(std.ascii.lowerString(&low, x.w)) == null) continue;
                var one: Filter = .{ .count = 1 };
                one.terms[0] = t.*;
                const there = for ([_][]const *Item{ procs, apps }) |list| {
                    if (for (list) |i| {
                        if (one.matches(l, i)) break true;
                    } else false) break true;
                } else false;
                if (!there) t.* = .any;
            },
            else => {},
        };
    }

    /// Something asks for what is only read when it is wanted.
    pub fn wantsExtra(f: *const Filter) bool {
        for (f.terms[0..f.count]) |*t| switch (t.*) {
            .number => |x| if (x.column.isExtra()) return true,
            .words => |x| if (x.column.isExtra()) return true,
            .plain, .any => {},
        };
        return false;
    }

    pub fn matches(f: *const Filter, l: Look, i: *const Item) bool {
        for (f.terms[0..f.count]) |*t| switch (t.*) {
            .number => |x| {
                const v = l.number(i, x.column);
                if (std.math.isNan(v) or !((if (x.above) v > x.v else v < x.v) or (x.same and v == x.v))) return false;
            },
            .words => |x| {
                var b: [24]u8 = undefined;
                const v = if (x.column == .pid) std.fmt.bufPrint(&b, "{d}", .{i.pid}) catch "" else if (x.column == .group) i.group else l.text(i, x.column);
                if (!(if (x.whole) std.ascii.eqlIgnoreCase(v, x.w) else has(v, x.w))) return false;
            },
            .plain => |*x| {
                var b: [24]u8 = undefined;
                const pid = std.fmt.bufPrint(&b, "{d}", .{i.pid}) catch "";
                const there = x.in(i.name) or x.in(i.user) or x.in(i.words) or std.mem.eql(u8, pid, x.w) or (if (i.app) |a| x.in(a.name) else false) or x.inCommand(i.cmd);
                if (!there) return false;
            },
            .any => {},
        };
        return true;
    }

    pub fn has(in: []const u8, w: []const u8) bool {
        return std.ascii.findIgnoreCase(in, w) != null;
    }
};

const testing = std.testing;

test "the search takes words and terms, all of which have to fit" {
    var app: Item = .{ .id = 1, .name = "Web browser", .user = "ari", .pid = 7 };
    var p: Item = .{ .id = 2, .name = "web-tab", .user = "ari", .cmd = "/usr/lib/web --type=tab", .pid = 812, .app = &app, .state = .running };
    p.v[0] = 12;
    p.v[1] = 0.4;
    p.v[3] = 5;
    p.v[5] = 2;
    const l: Look = .{};
    for ([_][]const u8{ "", "WEB", "browser", "812", "cpu>10", "cpu>10 mem<0.5 user:ari", "write>2", "state:run", "type=tab", "cmd:--type", "pid:81", "cpu>", "tab  ", "cpu>=12", "cpu<=12", "cpu>=", "cpu>5%", "user:", "web cpu<" }) |q| try testing.expect(Filter.of(q).matches(l, &p));
    // A column's name on the way to a term, but not where something is called that.
    const all = [_]*Item{ &app, &p };
    for ([_]struct { []const u8, bool }{ .{ "cpu", true }, .{ "web CPU", true }, .{ "films cpu", false }, .{ "cp", false } }) |c| {
        var f: Filter = .of(c[0]);
        f.forgive(l, all[1..], all[0..1]);
        try testing.expectEqual(c[1], f.matches(l, &p));
    }
    var called: Item = .{ .id = 3, .name = "cpu-watch", .user = "ari", .pid = 5 };
    var own: Filter = .of("cpu");
    own.forgive(l, &.{ &p, &called }, &.{&app});
    try testing.expect(own.matches(l, &called) and !own.matches(l, &p));
    for ([_][]const u8{ "films", "running", "81", "cpu<10", "cpu>=12.5", "cpu>x", "cpu>10 mem>1", "user:root", "write>4", "swap>0" }) |q| try testing.expect(!Filter.of(q).matches(l, &p));
    try testing.expect(Filter.of("Swap>0").wantsExtra());
    try testing.expect(!Filter.of("cpu>0 swap").wantsExtra());
}

test "plain words: accents, signs and their order don't count, but every letter does" {
    var app: Item = .{ .id = 1, .name = "Éditeur de texte", .user = "ari", .pid = 7 };
    var p: Item = .{ .id = 2, .name = "WebKitWebProcess", .user = "ari", .words = "Wi-Fi settings", .cmd = "/usr/libexec/WebKitWebProcess --lang=fr /home/user/École/notes.txt", .pid = 812, .app = &app };
    const l: Look = .{};
    for ([_][]const u8{ "editeur", "ÉDITEUR", "texte editeur", "wifi", "wi-fi", "settings wifi 812", "webkit", "ecole", "École/notes", "libexec/webkit", "/usr", "lang=fr", "-- web", "--", "/" }) |q| testing.expect(Filter.of(q).matches(l, &p)) catch |e| {
        std.debug.print("typed: \"{s}\"\n", .{q});
        return e;
    };
    // One letter wrong, some left out, one in the middle of a word, and the first letters of a path.
    for ([_][]const u8{ "webkot", "wbkit", "itur", "x", "ul", "ulw", "81", "editeur films" }) |q| testing.expect(!Filter.of(q).matches(l, &p)) catch |e| {
        std.debug.print("typed: \"{s}\"\n", .{q});
        return e;
    };
    // Only signs are nothing typed.
    try testing.expectEqual(@as(usize, 0), Filter.of(" -- / ").count);
    // The end of a long command counts too.
    var long: [1000]u8 = @splat('a');
    for (0..long.len / 10) |i| long[i * 10] = ' ';
    @memcpy(long[long.len - 9 ..], "last=Word");
    var q: Item = .{ .id = 3, .name = "tool", .cmd = &long };
    try testing.expect(Filter.of("lastword tool").matches(l, &q));
    try testing.expect(Filter.of("word").matches(l, &q));
}

test "a user's whole name is only that user" {
    var sam: Item = .{ .id = 1, .name = "a", .user = "sam" };
    var samuel: Item = .{ .id = 2, .name = "b", .user = "samuel" };
    const l: Look = .{};
    const S = struct {
        fn finds(q: []const u8, i: *const Item, procs: []const *Item) bool {
            var f: Filter = .of(q);
            f.knowUsers(procs);
            return f.matches(l, i);
        }
    };
    const both = [_]*Item{ &sam, &samuel };
    for ([_][]const u8{ "user:sa", "user:sam", "USER:Sam" }) |q| try testing.expect(S.finds(q, &sam, &both));
    for ([_][]const u8{ "user:sa", "user:samu", "user:samuel", "sam" }) |q| try testing.expect(S.finds(q, &samuel, &both));
    try testing.expect(!S.finds("user:sam", &samuel, &both));
    try testing.expect(S.finds("user:sam", &samuel, both[1..]));
}

test "what can't be known has a dash" {
    var app: Item = .{ .id = 1, .name = "System services" };
    var p: Item = .{ .id = 2, .name = "daemon", .app = &app, .foreign = true };
    for ([_]Part{ .disk, .read, .net, .down }) |x| p.v[@backingInt(x)] = std.math.nan(f32);
    var b: [64]u8 = undefined;
    const l: Look = .{ .gpu = false };
    for ([_]Column{ .gpu, .disk, .net, .read, .write, .up, .fds, .user }) |c| try testing.expectEqualStrings("—", l.cell(&p, c, 0, true, &b));
    try testing.expectEqualStrings("0%", l.cell(&p, .cpu, 0, true, &b));
    try testing.expectEqualStrings("0 KB/s", l.cell(&app, .disk, 0, true, &b));
    // Of an app that was only recorded there is its processor and memory. The rest isn't 0.
    app.user = "sam";
    for (std.enums.values(Column)) |c| {
        const known = c == .name or c == .cpu or c == .mem;
        try testing.expectEqual(!known, std.mem.eql(u8, "—", (Look{ .back = true, .recorded = true }).cell(&app, c, 0, true, &b)));
    }
    try testing.expectEqualStrings("app.slice/app-x.scope", shortGroup("/user.slice/u/app.slice/app-x.scope"));
}
