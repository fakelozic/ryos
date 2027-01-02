//! Names of parts. They carry only numbers; the lists of which number is whose come with every Linux (hwdata).

const std = @import("std");
const things = @import("things.zig");
const Readings = things.Readings;

/// The lists are long, and are kept apart from what was found in them: in `arena`, until `forget`.
pub const Ids = struct {
    arena: std.heap.ArenaAllocator,
    root: []const u8 = "",
    pci: ?[]const u8 = null,
    usb: ?[]const u8 = null,

    pub const Names = struct { maker: ?[]const u8 = null, part: ?[]const u8 = null };

    pub fn forget(i: *Ids) void {
        _ = i.arena.reset(.free_all);
        i.pci = null;
        i.usb = null;
    }
    pub fn ofPci(i: *Ids, r: Readings, vendor: u32, part: u32) Names {
        if (i.pci == null) i.pci = i.list("pci");
        return keep(r, find(i.pci.?, vendor, part));
    }
    pub fn ofUsb(i: *Ids, r: Readings, vendor: u32, part: u32) Names {
        if (i.usb == null) i.usb = i.list("usb");
        return keep(r, find(i.usb.?, vendor, part));
    }
    fn list(i: *Ids, name: []const u8) []const u8 {
        const l: Readings = .{ .a = i.arena.allocator(), .root = i.root };
        return l.text("/usr/share/hwdata/{s}.ids", .{name}) orelse "";
    }
    fn keep(r: Readings, n: Names) Names {
        return .{ .maker = if (n.maker) |m| r.a.dupe(u8, m) catch null else null, .part = if (n.part) |m| r.a.dupe(u8, m) catch null else null };
    }
    /// A maker's line, then its parts, each a tab further in.
    fn find(text: []const u8, vendor: u32, part: u32) Names {
        var b: [12]u8 = undefined;
        const own = std.fmt.bufPrint(&b, "\n{x:0>4}  ", .{vendor}) catch return .{};
        const at = std.mem.find(u8, text, own) orelse return .{};
        const from = at + own.len;
        const end = std.mem.findScalarPos(u8, text, from, '\n') orelse text.len;
        var out: Names = .{ .maker = std.mem.trim(u8, text[from..end], " \r") };
        var c: [8]u8 = undefined;
        const wanted = std.fmt.bufPrint(&c, "\t{x:0>4}  ", .{part}) catch return out;
        var lines = std.mem.splitScalar(u8, text[@min(end + 1, text.len)..], '\n');
        while (lines.next()) |l| {
            if (l.len == 0 or l[0] == '#') continue;
            if (l[0] != '\t') break;
            if (std.mem.cutPrefix(u8, l, wanted)) |n| {
                out.part = std.mem.trim(u8, n, " \r");
                break;
            }
        }
        return out;
    }
};

/// The name it is sold under stands in brackets: "AD107M [GeForce RTX 4060]".
pub fn sold(name: []const u8) []const u8 {
    const i = std.mem.findScalar(u8, name, '[') orelse return name;
    const j = std.mem.findScalarLast(u8, name, ']') orelse return name;
    return if (j > i + 1) name[i + 1 .. j] else name;
}
/// As people say it: "Advanced Micro Devices, Inc. [AMD/ATI]" is AMD.
pub fn madeBy(name: []const u8) []const u8 {
    for ([_][2][]const u8{
        .{ "Advanced Micro Devices", "AMD" }, .{ "Intel", "Intel" },       .{ "NVIDIA", "NVIDIA" },
        .{ "Realtek", "Realtek" },            .{ "Samsung", "Samsung" },   .{ "Qualcomm", "Qualcomm" },
        .{ "MEDIATEK", "MediaTek" },          .{ "Broadcom", "Broadcom" }, .{ "Sandisk", "SanDisk" },
        .{ "KIOXIA", "Kioxia" },              .{ "Logitech", "Logitech" }, .{ "Linux Foundation", "Linux" },
        .{ "Micron", "Micron" },              .{ "SK hynix", "SK hynix" }, .{ "Hewlett-Packard", "HP" },
    }) |x| if (std.ascii.startsWithIgnoreCase(name, x[0])) return x[1];
    var n = name;
    while (true) {
        const was = n;
        for ([_][]const u8{ ", Inc.", ", Inc", " Inc.", " Inc", " Co., Ltd.", " Co., Ltd", " Co.,Ltd.", " CO., LTD.", ", Ltd.", ", Ltd", " Ltd.", " Ltd", " Corp.", " Corp", " Corporation", " Technology", " GmbH", " AG", "," }) |end| n = std.mem.cutSuffix(u8, n, end) orelse n;
        if (n.len == was.len) return if (n.len > 0) n else name;
    }
}

test "a part by its numbers" {
    const list = "# x\n1001  Other\n\t73df  Wrong\n1002  Advanced Micro Devices, Inc. [AMD/ATI]\n\t73de  No\n\t73df  Navi 22 [Radeon RX 6700 XT]\n\t\t1002 0000  Sub\n8086  Intel Corporation\n\t0001  Thing\n";
    const t = std.testing;
    const n = Ids.find(list, 0x1002, 0x73df);
    try t.expectEqualStrings("Radeon RX 6700 XT", sold(n.part.?));
    try t.expectEqualStrings("AMD", madeBy(n.maker.?));
    try t.expectEqual(null, Ids.find(list, 0x1002, 1).part);
    try t.expectEqual(null, Ids.find(list, 0x8087, 1).maker);
    try t.expectEqualStrings("Thing", Ids.find(list, 0x8086, 1).part.?);
    try t.expectEqualStrings("Keychron", madeBy("Keychron Co., Ltd."));
    try t.expectEqualStrings("Gigabyte", madeBy("Gigabyte Technology Co., Ltd."));
}
