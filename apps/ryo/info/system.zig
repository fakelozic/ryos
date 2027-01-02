//! What runs on this computer, and the board everything is on.

const std = @import("std");
const zui = @import("zui");
const things = @import("things.zig");
const readings = @import("frame").shared.readings;
const Readings = things.Readings;
const Thing = things.Thing;
const dmi = "/sys/class/dmi/id/";

/// For the top of the first page.
pub const Name = struct {
    /// "RyOS 0.1.467"
    system: []const u8,
    /// "Desktop computer"
    kind: []const u8,
    /// Seconds since it was started.
    up: u64,
};
pub fn name(r: Readings) Name {
    const os = release(r);
    return .{
        .system = readings.value(os, '=', "PRETTY_NAME") orelse readings.value(os, '=', "NAME") orelse "Linux",
        .kind = kindOf(r),
        .up = readings.count(r.line("/proc/uptime", .{}) orelse "") orelse 0,
    };
}
fn release(r: Readings) []const u8 {
    return r.text("/etc/os-release", .{}) orelse r.text("/usr/lib/os-release", .{}) orelse "";
}
fn kindOf(r: Readings) []const u8 {
    const maker = r.line(dmi ++ "sys_vendor", .{}) orelse "";
    const model = r.line(dmi ++ "product_name", .{}) orelse "";
    for ([_][]const u8{ "QEMU", "innotek", "VMware", "Xen", "Bochs", "Parallels" }) |v| if (std.mem.startsWith(u8, maker, v)) return "Virtual machine";
    if (std.mem.find(u8, model, "Virtual Machine") != null or std.mem.find(u8, model, "VirtualBox") != null) return "Virtual machine";
    // The numbers are those of the standard every mainboard follows (SMBIOS 3.9, 7.4.1).
    return switch (r.number(u8, dmi ++ "chassis_type", .{}) orelse 0) {
        3...7, 15, 16, 24 => "Desktop computer",
        8...10, 14, 31, 32 => "Laptop",
        11, 30 => "Tablet",
        13 => "All-in-one computer",
        17, 23, 28, 29 => "Server",
        35, 36 => "Small computer",
        else => "Computer",
    };
}

/// "3 hours ago"
pub fn ago(r: Readings, seconds: u64) []const u8 {
    for ([_]struct { u64, []const u8 }{ .{ 86400, "day" }, .{ 3600, "hour" }, .{ 60, "minute" } }) |u| {
        const n = seconds / u[0];
        if (n > 0) return r.say("{d} {s}{s} ago", .{ n, u[1], if (n == 1) "" else "s" });
    }
    return "just now";
}

pub fn read(r: Readings, desktop: []const u8) []const Thing {
    var out: std.ArrayList(Thing) = .empty;
    const n = name(r);
    const os = release(r);
    var f: things.Facts = .{ .r = r };
    f.add("Linux", r.line("/proc/sys/kernel/osrelease", .{}));
    f.add("Desktop", desktop);
    f.add("Started", ago(r, n.up));
    f.add("Installed", installed(r));
    const packages = r.names("/var/lib/pacman/local", .{}).len;
    // One of them is the list's own version.
    if (packages > 1) f.add("Packages", r.say("{d}", .{packages - 1}));
    f.add("Build", readings.value(os, '=', "BUILD_ID"));
    out.append(r.a, .{ .name = n.system, .sign = .chip, .facts = f.list.items }) catch {};

    var g: things.Facts = .{ .r = r };
    const maker = r.line(dmi ++ "sys_vendor", .{});
    const model = r.line(dmi ++ "product_name", .{});
    const board = r.line(dmi ++ "board_name", .{});
    g.add("Kind", n.kind);
    g.add("Made by", maker);
    g.add("Model", r.line(dmi ++ "product_family", .{}));
    g.add("Mainboard", if (board) |b| (if (model != null and things.said(model.?) and !std.mem.eql(u8, b, model.?)) b else null) else null);
    g.private("Serial number", r.line(dmi ++ "product_serial", .{}));
    out.append(r.a, .{ .name = if (model != null and things.said(model.?)) model.? else if (board != null and things.said(board.?)) board.? else n.kind, .sign = .desktop, .facts = g.list.items }) catch {};

    var h: things.Facts = .{ .r = r };
    const date = r.line(dmi ++ "bios_date", .{});
    h.add("Version", if (r.line(dmi ++ "bios_version", .{})) |v| (if (date) |d| r.say("{s}, from {s}", .{ v, day(r, d) }) else v) else null);
    h.add("Made by", r.line(dmi ++ "bios_vendor", .{}));
    const efi = r.has("/sys/firmware/efi", .{});
    h.add("Starts with", if (efi) "UEFI" else "BIOS, the old way");
    if (efi) {
        // Four bytes say how it is kept, the fifth what it is.
        const t = r.text("/sys/firmware/efi/efivars/SecureBoot-8be4df61-93ca-11d2-aa0d-00e098032b8c", .{}) orelse "";
        h.add("Secure Boot", if (t.len < 5) "Not there" else if (t[4] == 1) "On" else "Off");
    }
    h.add("Safe for keys", if (r.number(u8, "/sys/class/tpm/tpm0/tpm_version_major", .{})) |v| r.say("TPM {d}", .{v}) else "None, or turned off (TPM)");
    out.append(r.a, .{ .name = "Firmware", .sign = .memory, .facts = h.list.items }) catch {};
    return out.items;
}
/// "03/15/2024" as people write it.
fn day(r: Readings, american: []const u8) []const u8 {
    var w = std.mem.splitScalar(u8, american, '/');
    const m = std.fmt.parseInt(usize, w.next() orelse return american, 10) catch return american;
    const d = std.fmt.parseInt(u8, w.next() orelse return american, 10) catch return american;
    if (m < 1 or m > 12) return american;
    return r.say("{d} {s} {s}", .{ d, @import("frame").shared.civil.month_names[m - 1], w.next() orelse return american });
}
/// The log of what was installed begins with the first day: "[2026-12-27T10:11:12+0000] …".
fn installed(r: Readings) ?[]const u8 {
    var buf: [16]u8 = undefined;
    const t = r.start(&buf, "/var/log/pacman.log", .{}) orelse return null;
    if (t.len < 11 or t[0] != '[') return null;
    const m = std.fmt.parseInt(usize, t[6..8], 10) catch return null;
    const d = std.fmt.parseInt(u8, t[9..11], 10) catch return null;
    if (m < 1 or m > 12) return null;
    return r.say("{d} {s} {s}", .{ d, @import("frame").shared.civil.month_names[m - 1], t[1..5] });
}

test "how long ago, and a day" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const r: Readings = .{ .a = arena.allocator() };
    const eq = std.testing.expectEqualStrings;
    try eq("3 hours ago", ago(r, 3 * 3600 + 59));
    try eq("1 day ago", ago(r, 86400));
    try eq("just now", ago(r, 59));
    try eq("15 March 2024", day(r, "03/15/2024"));
    try eq("soon", day(r, "soon"));
}
