//! The sound cards themselves, asked over the kernel's own way (ALSA), without any sound server. It knows how loud a card
//! is and whether it is muted. What single apps play and how loud a microphone hears, only a server knows.

const std = @import("std");
const zui = @import("zui");
const words = @import("words.zig");
const Name = @import("line").Name;
const Kind = words.Kind;
const Wish = @import("pulse.zig").Wish;
const sys = zui.os.sys;
const linux = std.os.linux;

/// As in the kernel's `sound/asound.h`.
const abi = struct {
    const CardInfo = extern struct {
        card: c_int,
        pad: c_int,
        id: [16]u8,
        driver: [16]u8,
        name: [32]u8,
        longname: [80]u8,
        reserved: [16]u8,
        mixername: [80]u8,
        components: [128]u8,
    };
    const Id = extern struct {
        numid: u32 = 0,
        iface: c_int = 0,
        device: u32 = 0,
        subdevice: u32 = 0,
        name: [44]u8 = @splat(0),
        index: u32 = 0,
    };
    const List = extern struct {
        offset: u32 = 0,
        space: u32 = 0,
        used: u32 = 0,
        count: u32 = 0,
        ids: ?[*]Id = null,
        reserved: [50]u8 = @splat(0),
    };
    const Info = extern struct {
        id: Id,
        type: c_int = 0,
        access: u32 = 0,
        count: u32 = 0,
        owner: c_int = 0,
        range: extern struct { min: c_long = 0, max: c_long = 0, step: c_long = 0, rest: [104]u8 = @splat(0) } = .{},
        reserved: [64]u8 = @splat(0),
    };
    const Value = extern struct {
        id: Id,
        indirect: u32 = 0,
        values: [128]c_long = @splat(0),
        reserved: [128]u8 = @splat(0),
    };
    const mixer = 2;
    const boolean = 1;
    const integer = 2;
    const read_write = 3;

    const card_info = linux.IOCTL.IOR('U', 0x01, CardInfo);
    const elem_list = linux.IOCTL.IOWR('U', 0x10, List);
    const elem_info = linux.IOCTL.IOWR('U', 0x11, Info);
    const elem_read = linux.IOCTL.IOWR('U', 0x12, Value);
    const elem_write = linux.IOCTL.IOWR('U', 0x13, Value);
    const subscribe = linux.IOCTL.IOWR('U', 0x16, c_int);

    comptime {
        std.debug.assert(@sizeOf(CardInfo) == 376 and @sizeOf(Id) == 64 and @sizeOf(Info) == 272 and @sizeOf(Value) == 1224);
    }
};

/// One thing of a card that can be set.
const Control = struct {
    id: u32,
    channels: u32,
    min: c_long = 0,
    max: c_long = 1,

    fn percent(c: Control, is: c_long) u16 {
        const span = c.max - c.min;
        if (span <= 0) return 0;
        return @intCast(@divTrunc((std.math.clamp(is, c.min, c.max) - c.min) * 100 + @divTrunc(span, 2), span));
    }
    fn raw(c: Control, hundredths: u16) c_long {
        return c.min + @divTrunc((c.max - c.min) * @min(100, hundredths) + 50, 100);
    }
};

const Side = struct { volume: ?Control = null, mute: ?Control = null };

const Card = struct {
    fd: sys.fd_t,
    number: u8,
    name: Name,
    sides: std.enums.EnumArray(Kind, Side),
};

const most_cards = 8;
const most_controls = 512;

pub const Alsa = struct {
    now: words.State = .{},
    /// Counts up whenever `now` is new.
    version: u32 = 0,
    /// Wishes come true at once: the last one is always in `now`.
    heard: u32 = 0,
    /// A socket to wait for, too.
    also: sys.fd_t = -1,
    listening: bool = false,
    level: f32 = 0,
    levels: u32 = 0,

    cards: [most_cards]Card = undefined,
    len: usize = 0,
    /// Cards that come and go.
    watch: sys.fd_t = -1,
    /// The number of the card in use.
    chosen: std.enums.EnumArray(Kind, ?u8) = .initFill(null),

    pub fn init() Alsa {
        var a: Alsa = .{};
        if (sys.check(linux.inotify_init1(linux.IN.NONBLOCK | linux.IN.CLOEXEC))) |fd| {
            a.watch = @intCast(fd);
            // The rights come after the file.
            _ = linux.inotify_add_watch(a.watch, "/dev/snd", linux.IN.CREATE | linux.IN.DELETE | linux.IN.ATTRIB | linux.IN.ONLYDIR);
        } else |_| {}
        a.find();
        a.learn();
        return a;
    }
    pub fn deinit(a: *Alsa) void {
        for (a.cards[0..a.len]) |*c| sys.close(c.fd);
        if (a.watch >= 0) sys.close(a.watch);
    }

    /// Waits until something is new, or somebody wants something.
    pub fn turn(a: *Alsa) void {
        var fds: [most_cards + 2]linux.pollfd = undefined;
        fds[0] = .{ .fd = a.also, .events = linux.POLL.IN, .revents = 0 };
        fds[1] = .{ .fd = a.watch, .events = linux.POLL.IN, .revents = 0 };
        for (a.cards[0..a.len], fds[2..][0..a.len]) |*c, *p| p.* = .{ .fd = c.fd, .events = linux.POLL.IN, .revents = 0 };
        sys.poll(fds[0 .. 2 + a.len], null) catch return;
        var buf: [4096]u8 align(8) = undefined;
        var news = fds[1].revents != 0;
        for (fds[2..][0..a.len]) |p| if (p.revents != 0) {
            news = true;
            // Unplugged: its file says so for ever.
            if (p.revents & (linux.POLL.ERR | linux.POLL.HUP | linux.POLL.NVAL) != 0) fds[1].revents = linux.POLL.IN;
            _ = sys.read(p.fd, &buf) catch {};
        };
        if (fds[1].revents != 0) {
            while ((sys.read(a.watch, &buf) catch 0) != 0) {}
            a.find();
        }
        if (news) a.learn();
    }

    pub fn wish(a: *Alsa, w: Wish) u32 {
        a.heard +%= 1;
        a.grant(w);
        a.learn();
        return a.heard;
    }

    fn grant(a: *Alsa, w: Wish) void {
        const one = (if (w.key) |k| a.now.find(w.kind, k) else a.now.chosen(w.kind)) orelse return;
        const card = for (a.cards[0..a.len]) |*c| {
            if (c.number == one.key) break c;
        } else return;
        const side = card.sides.get(w.kind);
        switch (w.what) {
            .choose => a.chosen.set(w.kind, card.number),
            .volume => |v| if (side.volume) |c| {
                var is = get(card.fd, c) orelse return;
                const values = is.values[0..c.channels];
                const to = c.raw(v) - c.min;
                // The louder side gets there, and the other one stays as far below it.
                const top = std.mem.max(c_long, values) - c.min;
                for (values) |*n| n.* = c.min + (if (top <= 0) to else @divTrunc((@max(n.*, c.min) - c.min) * to, top));
                set(card.fd, &is);
            },
            .muted => |on| if (side.mute) |c| {
                var is = get(card.fd, c) orelse return;
                @memset(is.values[0..c.channels], @intFromBool(!on));
                set(card.fd, &is);
            },
        }
    }

    /// How everything is now.
    fn learn(a: *Alsa) void {
        a.now = .{};
        a.version +%= 1;
        for ([_]Kind{ .out, .in }) |kind| {
            const wanted = a.chosen.get(kind);
            const there = for (a.cards[0..a.len]) |*c| {
                const s = c.sides.get(kind);
                if (c.number == wanted and (s.volume != null or s.mute != null)) break true;
            } else false;
            var first = true;
            for (a.cards[0..a.len]) |*c| {
                const s = c.sides.get(kind);
                if (s.volume == null and s.mute == null) continue;
                a.now.add(.{
                    .kind = kind,
                    .key = c.number,
                    .name = c.name,
                    .volume = if (s.volume) |v| (if (get(c.fd, v)) |is| v.percent(std.mem.max(c_long, is.values[0..v.channels])) else 0) else 100,
                    .muted = if (s.mute) |m| (if (get(c.fd, m)) |is| std.mem.max(c_long, is.values[0..m.channels]) == 0 else false) else false,
                    .chosen = if (there) c.number == wanted else first,
                });
                first = false;
            }
        }
    }

    /// The cards that are there.
    fn find(a: *Alsa) void {
        for (a.cards[0..a.len]) |*c| sys.close(c.fd);
        a.len = 0;
        for (0..32) |i| {
            if (a.len == most_cards) return;
            var buf: [32]u8 = undefined;
            const path = std.fmt.bufPrintSentinel(&buf, "/dev/snd/controlC{d}", .{i}, 0) catch unreachable;
            const fd = sys.open(path.ptr, .{ .ACCMODE = .RDWR, .NONBLOCK = true, .CLOEXEC = true }, 0) catch continue;
            var info: abi.CardInfo = undefined;
            if (!does(fd, abi.card_info, &info)) {
                sys.close(fd);
                continue;
            }
            a.cards[a.len] = .{ .fd = fd, .number = @intCast(i), .name = .of(std.mem.sliceTo(&info.name, 0)), .sides = sidesOf(fd) };
            a.len += 1;
            var on: c_int = 1;
            _ = does(fd, abi.subscribe, &on);
        }
    }
};

fn does(fd: sys.fd_t, what: u32, with: anytype) bool {
    return linux.errno(linux.ioctl(fd, what, @intFromPtr(with))) == .SUCCESS;
}

fn get(fd: sys.fd_t, c: Control) ?abi.Value {
    var v: abi.Value = .{ .id = .{ .numid = c.id } };
    return if (does(fd, abi.elem_read, &v)) v else null;
}

fn set(fd: sys.fd_t, v: *abi.Value) void {
    _ = does(fd, abi.elem_write, v);
}

/// What a control of a card is for, by its name, and how well it stands for the whole card: the less the better.
fn meaning(name: []const u8) ?struct { kind: Kind, what: enum { volume, mute }, rank: u8 } {
    const ends = [_]struct { []const u8, Kind, []const []const u8 }{
        .{ "Playback ", .out, &.{ "Master ", "PCM ", "Speaker ", "Headphone ", "Headset ", "Line Out ", "Digital " } },
        .{ "Capture ", .in, &.{ "", "Mic ", "Headset ", "Internal Mic ", "Digital " } },
    };
    const what: @FieldType(@typeInfo(@typeInfo(@TypeOf(meaning)).@"fn".return_type.?).optional.child, "what"), const rest = if (std.mem.cutSuffix(u8, name, "Volume")) |r| .{ .volume, r } else if (std.mem.cutSuffix(u8, name, "Switch")) |r| .{ .mute, r } else return null;
    for (ends) |e| if (std.mem.cutSuffix(u8, rest, e[0])) |head| {
        for (e[2], 0..) |known, i| if (std.mem.eql(u8, head, known)) return .{ .kind = e[1], .what = what, .rank = @intCast(i) };
        // One's own voice in the headphones, and beeps, are not how loud the card is.
        return if (e[1] == .out) null else .{ .kind = e[1], .what = what, .rank = 100 };
    };
    return null;
}

fn sidesOf(fd: sys.fd_t) std.enums.EnumArray(Kind, Side) {
    var out: std.enums.EnumArray(Kind, Side) = .initFill(.{});
    var ranks: std.enums.EnumArray(Kind, [2]u8) = .initFill(.{ 255, 255 });
    var ids: [most_controls]abi.Id = undefined;
    var all: abi.List = .{ .space = most_controls, .ids = &ids };
    if (!does(fd, abi.elem_list, &all)) return out;
    for (ids[0..@min(all.used, most_controls)]) |id| {
        if (id.iface != abi.mixer or id.index != 0) continue;
        const m = meaning(std.mem.sliceTo(&id.name, 0)) orelse continue;
        const best = &ranks.getPtr(m.kind)[@intFromEnum(m.what)];
        if (m.rank >= best.*) continue;
        var info: abi.Info = .{ .id = .{ .numid = id.numid } };
        if (!does(fd, abi.elem_info, &info)) continue;
        if (info.access & abi.read_write != abi.read_write or info.count == 0 or info.count > 128) continue;
        if (info.type != @as(c_int, if (m.what == .volume) abi.integer else abi.boolean)) continue;
        const c: Control = .{ .id = id.numid, .channels = info.count, .min = info.range.min, .max = info.range.max };
        const side = out.getPtr(m.kind);
        switch (m.what) {
            .volume => side.volume = c,
            .mute => side.mute = .{ .id = c.id, .channels = c.channels },
        }
        best.* = m.rank;
    }
    return out;
}

const t = std.testing;

test "what a card's controls are for" {
    const m = meaning("Master Playback Volume").?;
    try t.expect(m.kind == .out and m.what == .volume and m.rank == 0);
    try t.expect(meaning("PCM Playback Switch").?.what == .mute);
    try t.expect(meaning("Capture Volume").?.kind == .in and meaning("Capture Volume").?.rank < meaning("Mic Capture Volume").?.rank);
    for ([_][]const u8{ "Mic Playback Volume", "Beep Playback Switch", "Auto-Mute Mode", "", "Volume", "Master Playback" }) |name| try t.expect(meaning(name) == null);
}

test "hundredths of what a card counts in, and back" {
    const c: Control = .{ .id = 1, .channels = 2, .min = -20, .max = 54 };
    for ([_]u16{ 0, 1, 50, 99, 100 }) |n| try t.expect(@abs(@as(i32, c.percent(c.raw(n))) - n) <= 1);
    try t.expectEqual(54, c.raw(150));
    try t.expectEqual(0, c.percent(-9999));
    try t.expectEqual(100, c.percent(9999));
    try t.expectEqual(0, (Control{ .id = 1, .channels = 1, .min = 0, .max = 0 }).percent(0));
}
