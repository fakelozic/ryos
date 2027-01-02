//! What the disks of this computer are, in the words of a person: made from what the system's disk service says.

const std = @import("std");
const frame = @import("frame");
const zui = @import("zui");
const udisks = frame.shared.udisks;
const readings = frame.shared.readings;
const System = udisks.System;
const Block = udisks.Block;
const Gpa = std.mem.Allocator;

pub const Kind = enum {
    ssd,
    hard,
    stick,
    card,
    disc,

    pub fn words(k: Kind) []const u8 {
        return switch (k) {
            .ssd => "SSD",
            .hard => "hard disk",
            .stick => "USB drive",
            .card => "memory card",
            .disc => "disc",
        };
    }
};

/// What a part of a disk is for.
pub const What = enum {
    /// To start the computer from.
    start,
    /// The system that runs now.
    system,
    /// Files, or a system that doesn't run.
    files,
    /// For Windows to mend itself, or kept free by it.
    windows,
    /// Memory on the disk.
    swap,
    /// It is encrypted, and locked.
    locked,
    /// A part of something larger, or nobody knows.
    other,
    /// Nobody has it.
    free,
};

pub const Part = struct {
    /// What the service calls it. Empty for what is free.
    block: []const u8 = "",
    what: What,
    name: []const u8,
    size: u64,
    /// Of its files: "ext4", "btrfs", …
    format: []const u8 = "",
    /// Where its files are; null: it isn't open.
    path: ?[]const u8 = null,
    /// The person's own, and not a place of the system.
    theirs: bool = false,
    /// How much of `room` is taken. Null: nobody knows as long as it isn't open.
    used: ?u64 = null,
    room: u64 = 0,

    /// Whether the person can look into it.
    pub fn opens(p: *const Part) bool {
        return p.what == .files and (p.path == null or p.theirs);
    }
};

/// How a disk is doing.
pub const Health = struct {
    how: How = .unknown,
    /// In per cent: what it may write in its life, of that so much is gone. Null: it doesn't say.
    used_up: ?u32 = null,
    /// Degrees Celsius.
    heat: ?f64 = null,
    /// Bytes, in its whole life.
    written: ?u64 = null,
    seconds: u64 = 0,
    /// Places that can't be used any more, and times something could not be read.
    bad: u64 = 0,

    pub const How = enum { unknown, good, worn, bad };
};

pub const Disk = struct {
    /// What the service calls the thing itself, and what is on it as a whole.
    unit: []const u8,
    block: []const u8,
    /// "/dev/sda".
    device: []const u8,
    name: []const u8,
    kind: Kind,
    size: u64,
    /// It can be taken away from the computer.
    leaves: bool,
    /// The system that runs now needs it.
    system: bool,
    read_only: bool,
    health: Health,
    /// It tells how it is doing, and can test itself.
    watch: udisks.Watch,
    parts: []const Part,
    /// It holds something the parts don't show: a set of several disks, for example.
    whole: bool = false,

    /// Nothing can be lost by it, and nothing stands in the way.
    pub fn erases(d: *const Disk) bool {
        return !d.system and !d.read_only and d.kind != .disc;
    }
    /// The files that are open on it, in bytes. Null: some part isn't open, so nobody knows.
    pub fn taken(d: *const Disk) ?u64 {
        var sum: u64 = 0;
        for (d.parts) |*p| if (p.what == .files) {
            sum += p.used orelse return null;
        };
        return sum;
    }
};

/// How full the files at a place are.
pub const Room = struct { used: u64, room: u64 };
pub const Full = *const fn (path: []const u8) ?Room;

/// What isn't in `s`: the system's own name, and what disks say of themselves only when asked.
pub const More = struct {
    os: []const u8 = "RyOS",
    full: Full = full,
    /// By the names of the units.
    lives: []const Life = &.{},

    pub const Life = struct { unit: []const u8, used_up: ?u32 = null, written: ?u64 = null, faults: u64 = 0 };
};

pub fn of(a: Gpa, s: *const System, more: More) ![]const Disk {
    var out: std.ArrayList(Disk) = .empty;
    for (s.units) |*u| {
        // The thing as a whole: it isn't a part of anything, nor the inside of something locked.
        const b = for (s.blocks) |*x| {
            if (std.mem.eql(u8, x.drive, u.path) and x.part_of.len == 0) break x;
        } else continue;
        // An empty card reader.
        if (b.size == 0) continue;
        const leaves = s.leaves(u);
        var d: Disk = .{
            .unit = u.path,
            .block = b.path,
            .device = b.device,
            .name = try nameOf(a, u),
            .kind = if (u.optical) .disc else if (std.mem.eql(u8, u.bus, "sdio")) .card else if (u.turns > 0) .hard else if (std.mem.eql(u8, u.bus, "usb")) .stick else .ssd,
            .size = b.size,
            .leaves = leaves,
            .system = false,
            .read_only = b.read_only,
            .health = healthOf(u, more),
            .watch = u.watch,
            .parts = &.{},
        };
        var parts: std.ArrayList(*const Block) = .empty;
        if (b.parts) {
            for (s.blocks) |*x| if (std.mem.eql(u8, x.part_of, b.path)) try parts.append(a, x);
            std.mem.sort(*const Block, parts.items, {}, struct {
                fn before(_: void, x: *const Block, y: *const Block) bool {
                    return x.offset < y.offset;
                }
            }.before);
        } else if (b.files or b.usage.len > 0) try parts.append(a, b);
        const windows = for (parts.items) |x| {
            if (purposeIs(x, .reserved)) break true;
        } else false;
        var list: std.ArrayList(Part) = .empty;
        var end: u64 = 0;
        for (parts.items) |x| {
            // One that holds others lies around them.
            if (purposeIs(x, .extended)) continue;
            if (b.parts and x.offset > end) try gap(a, &list, x.offset - end, d.size);
            const p = try partOf(a, s, x, windows, leaves, more);
            if (p.what == .system or (p.path != null and !p.theirs) or x.swap) d.system = true;
            if (p.what == .other and x.usage.len > 0) d.whole = true;
            try list.append(a, p);
            end = @max(end, x.offset + x.size);
        }
        if (b.parts and d.size > end) try gap(a, &list, d.size - end, d.size);
        d.parts = list.items;
        try out.append(a, d);
    }
    std.mem.sort(Disk, out.items, {}, struct {
        fn before(_: void, x: Disk, y: Disk) bool {
            if (x.leaves != y.leaves) return y.leaves;
            if (x.system != y.system) return x.system;
            return std.mem.lessThan(u8, x.device, y.device);
        }
    }.before);
    return out.items;
}

/// Free room worth a word: the little between two parts is only there so that they begin at round numbers.
fn gap(a: Gpa, list: *std.ArrayList(Part), size: u64, all: u64) !void {
    if (size < @max(64 << 20, all / 200)) return;
    try list.append(a, .{ .what = .free, .name = "Not used", .size = size });
}

fn partOf(a: Gpa, s: *const System, outer: *const Block, windows: bool, leaves: bool, more: More) !Part {
    // What was unlocked of it is what counts.
    const b = if (outer.crypt) s.block(outer.inside) orelse outer else outer;
    var p: Part = .{ .block = b.path, .what = .files, .name = "", .size = outer.size, .format = b.kind };
    for (b.mounts) |m| {
        const theirs = s.theirs(m);
        // The shortest one is where it begins: "/" and not "/home".
        if (p.path == null or (theirs == p.theirs and m.len < p.path.?.len) or (p.theirs and !theirs)) {
            p.path = try a.dupe(u8, m);
            p.theirs = theirs;
        }
    }
    const open = p.path orelse "";
    const label = if (b.label.len > 0) b.label else if (usual(outer.part_name)) "" else outer.part_name;
    const is = std.mem.eql;
    if (outer.crypt and b == outer) {
        p.what = .locked;
        p.name = "Locked with a password";
    } else if (purposeIs(outer, .efi) or is(u8, open, "/boot") or is(u8, open, "/boot/efi") or is(u8, open, "/efi")) {
        p.what = .start;
        p.name = "Start-up";
    } else if (purposeIs(outer, .reserved)) {
        p.what = .windows;
        p.name = "Kept free by Windows";
    } else if (purposeIs(outer, .recovery)) {
        p.what = .windows;
        p.name = "To repair Windows";
    } else if (is(u8, b.kind, "swap") or b.swap) {
        p.what = .swap;
        p.name = "Memory on the disk";
    } else if (is(u8, open, "/")) {
        p.what = .system;
        const home = for (b.mounts) |m| {
            if (is(u8, m, "/home")) break true;
        } else for (s.blocks) |*x| {
            const other = for (x.mounts) |m| {
                if (is(u8, m, "/home")) break true;
            } else false;
            if (other) break false;
        } else true;
        p.name = if (home) try a.print("{s} and your files", .{more.os}) else more.os;
    } else if (b.files) {
        p.name = if (p.path != null and !p.theirs)
            if (is(u8, open, "/home")) "Your files" else try a.print("Open at {s}", .{open})
        else if (label.len > 0) try a.dupe(u8, label) else if (windows and is(u8, b.kind, "ntfs")) "Windows" else if (leaves) "Files" else "Without a name";
    } else {
        p.what = .other;
        p.name = if (is(u8, b.kind, "LVM2_member") or is(u8, b.usage, "raid")) "Part of a group of disks" else if (is(u8, b.kind, "BitLocker")) "Locked by Windows (BitLocker)" else if (label.len > 0) try a.dupe(u8, label) else "Not ready for files";
    }
    if (p.path) |m| if (more.full(m)) |r| {
        p.used = r.used;
        p.room = r.room;
    };
    return p;
}
/// Names nobody gave: programs write them when they divide a disk.
fn usual(name: []const u8) bool {
    for ([_][]const u8{ "", "Basic data partition", "EFI System Partition", "EFI system partition", "Microsoft reserved partition", "primary", "Linux filesystem" }) |x| if (std.mem.eql(u8, name, x)) return true;
    return false;
}
const Purpose = enum { efi, reserved, recovery, extended };
fn purposeIs(b: *const Block, p: Purpose) bool {
    const all: []const []const u8 = switch (p) {
        .efi => &.{ "c12a7328-f81f-11d2-ba4b-00a0c93ec93b", "0xef" },
        .reserved => &.{"e3c9e316-0b5c-4db8-817d-f92df00215ae"},
        .recovery => &.{ "de94bba4-06d1-4d40-a16a-bfd50179d6ac", "0x27" },
        .extended => &.{ "0x05", "0x0f", "0x85" },
    };
    for (all) |x| if (std.ascii.eqlIgnoreCase(b.purpose, x)) return true;
    return false;
}

/// "Samsung SSD 980 1TB" → "Samsung SSD 980": how large it is stands beside it. Makers write numbers of their own behind that.
fn nameOf(a: Gpa, u: *const udisks.Unit) ![]const u8 {
    const model = std.mem.trim(u8, u.model, " _");
    const vendor = std.mem.trim(u8, u.vendor, " _");
    const both = if (vendor.len == 0 or std.ascii.startsWithIgnoreCase(model, vendor)) try a.dupe(u8, model) else std.mem.trim(u8, try a.print("{s} {s}", .{ vendor, model }), " ");
    if (both.len == 0) return if (u.optical) "Disc drive" else "Disk without a name";
    var end = both.len;
    var words = std.mem.tokenizeScalar(u8, both, ' ');
    while (words.next()) |w| {
        const digits = std.mem.findNone(u8, w, "0123456789.") orelse continue;
        const unit = w[digits..];
        if (digits > 0 and (std.ascii.eqlIgnoreCase(unit, "GB") or std.ascii.eqlIgnoreCase(unit, "TB"))) {
            end = words.index - w.len;
            break;
        }
    }
    var out = std.mem.trim(u8, both[0..end], " ");
    for ([_][]const u8{ " SATA SSD", " NVMe SSD", " USB Device" }) |x| out = std.mem.cutSuffix(u8, out, x) orelse out;
    return if (out.len < 3) both else out;
}

fn healthOf(u: *const udisks.Unit, more: More) Health {
    const w = &u.watch;
    if (w.kind == .none or !w.on) return .{};
    var h: Health = .{ .how = .good, .seconds = w.seconds, .bad = w.bad };
    // Below zero and above what metal and glue can stand nobody has measured anything.
    const heat = w.heat - 273.15;
    if (w.heat > 0 and heat > 0 and heat < 120) h.heat = heat;
    for (more.lives) |l| if (std.mem.eql(u8, l.unit, u.path)) {
        h.used_up = l.used_up;
        h.written = l.written;
        h.bad += l.faults;
    };
    // Being warm is no fault of the disk.
    const warned = for (w.warnings) |x| {
        if (!std.mem.eql(u8, x, "temperature")) break true;
    } else false;
    const test_failed = for ([_][]const u8{ "error_unknown", "error_electrical", "error_servo", "error_read", "error_handling", "fatal_error", "ctrl_error", "known_seg_fail", "unknown_seg_fail" }) |x| {
        if (std.mem.eql(u8, w.tested, x)) break true;
    } else false;
    if (w.failing or warned or test_failed) h.how = .bad else if ((h.used_up orelse 0) >= 90 or h.bad > 0) h.how = .worn;
    return h;
}

/// What an NVMe disk answers to `SmartGetAttributes` (a{sv}), or an ATA one (a(ysqiiixia{sv})).
pub fn life(unit: []const u8, m: *const zui.dbus.wire.Message) !More.Life {
    var r = m.body();
    var l: More.Life = .{ .unit = unit };
    if (std.mem.eql(u8, m.signature, "a{sv}")) {
        const end = try r.arrayEnd(8);
        while (r.pos < end) {
            try r.alignTo(8);
            const key = try r.string();
            const sig = try r.variant();
            if (std.mem.eql(u8, key, "percent_used") and std.mem.eql(u8, sig, "y")) l.used_up = try r.byte() else if (std.mem.eql(u8, key, "total_data_written") and std.mem.eql(u8, sig, "t")) l.written = try r.uint64() else if (std.mem.eql(u8, key, "media_errors") and std.mem.eql(u8, sig, "t")) l.faults = try r.uint64() else try r.skip(sig);
        }
        return l;
    }
    if (!std.mem.eql(u8, m.signature, "a(ysqiiixia{sv})")) return l;
    const end = try r.arrayEnd(8);
    while (r.pos < end) {
        try r.alignTo(8);
        _ = try r.byte();
        const key = try r.string();
        _ = try r.uint16();
        const value = try r.int32();
        _ = try r.int32();
        _ = try r.int32();
        _ = try r.int64();
        _ = try r.int32();
        try r.skip("a{sv}");
        // How much was written, too, each maker counts in another unit, and the disk doesn't say which. So that isn't told.
        for ([_][]const u8{ "wear-leveling-count", "ssd-life-left", "media-wearout-indicator" }) |x| if (std.mem.eql(u8, key, x) and value >= 0 and value <= 100) {
            l.used_up = @intCast(100 - value);
        };
    }
    return l;
}

/// How full the files at `path` are.
pub fn full(path: []const u8) ?Room {
    var b: [std.os.linux.PATH_MAX]u8 = undefined;
    const r = frame.shared.amount.space(std.fmt.bufPrintSentinel(&b, "{s}", .{path}, 0) catch return null) orelse return null;
    return .{ .used = r.used, .room = r.total };
}
/// For who doesn't need that.
pub fn nobody(_: []const u8) ?Room {
    return null;
}
