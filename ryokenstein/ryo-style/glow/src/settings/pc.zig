//! What this PC is made of, for the page "About".

const std = @import("std");
const zui = @import("zui");
const Name = @import("../app.zig").Name;
const read = @import("files.zig").read;
const sys = zui.os.sys;
const linux = std.os.linux;
const Allocator = std.mem.Allocator;

pub const Pc = struct {
    ready: bool = false,
    name: Name = .{},
    processor: Name = .{},
    memory: Name = .{},
    graphics: Name = .{},
    storage: Name = .{},
    kind: Name = .{},

    pub fn look(p: *Pc, gpa: Allocator, env: sys.Environ) void {
        if (p.ready) return;
        p.ready = true;
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        p.name = nameNow(a);
        if (field(read(a, "/proc/cpuinfo") orelse "", "model name")) |m| p.processor = processor(m);
        if (field(read(a, "/proc/meminfo") orelse "", "MemTotal")) |m| p.memory = memory(m);
        p.graphics = card(a);
        p.storage = room(env.folder("HOME") orelse "/");
        var u: linux.utsname = undefined;
        if (sys.check(linux.uname(&u))) |_| {
            const m = std.mem.sliceTo(&u.machine, 0);
            p.kind = print("{s}-bit · {s}", .{ if (@sizeOf(usize) == 8) "64" else "32", m });
        } else |_| {}
    }
};

fn print(comptime f: []const u8, args: anytype) Name {
    var b: [256]u8 = undefined;
    return .of(std.fmt.bufPrint(&b, f, args) catch "");
}

/// The name for people, or else the one for the network.
fn nameNow(a: Allocator) Name {
    var lines = std.mem.tokenizeScalar(u8, read(a, "/etc/machine-info") orelse "", '\n');
    while (lines.next()) |l| if (std.mem.startsWith(u8, l, "PRETTY_HOSTNAME=")) return .of(std.mem.trim(u8, l["PRETTY_HOSTNAME=".len..], "\"' "));
    var u: linux.utsname = undefined;
    _ = sys.check(linux.uname(&u)) catch return .{};
    return .of(std.mem.sliceTo(&u.nodename, 0));
}

fn field(text: []const u8, key: []const u8) ?[]const u8 {
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    while (lines.next()) |l| {
        const k, const v = std.mem.cutScalar(u8, l, ':') orelse continue;
        if (std.mem.eql(u8, std.mem.trim(u8, k, " \t"), key)) return std.mem.trim(u8, v, " \t");
    }
    return null;
}

/// "AMD Ryzen 5 7600 6-Core Processor": without what goes without saying.
fn processor(words: []const u8) Name {
    var out: Name = .{};
    var w = words;
    if (std.mem.find(u8, w, " @ ")) |i| w = w[0..i];
    if (std.mem.find(u8, w, " with ")) |i| w = w[0..i];
    var parts = std.mem.tokenizeScalar(u8, w, ' ');
    while (parts.next()) |p| {
        if (std.mem.endsWith(u8, p, "-Core") or std.mem.eql(u8, p, "Processor") or std.mem.eql(u8, p, "CPU")) continue;
        var clean = p;
        for ([_][]const u8{ "(R)", "(TM)", "(tm)" }) |mark| if (std.mem.endsWith(u8, clean, mark)) {
            clean = clean[0 .. clean.len - mark.len];
        };
        if (out.len + clean.len + 1 > out.buf.len) break;
        if (out.len > 0) {
            out.buf[out.len] = ' ';
            out.len += 1;
        }
        @memcpy(out.buf[out.len..][0..clean.len], clean);
        out.len += clean.len;
    }
    return out;
}

/// What is built in: Linux keeps some of it for itself and counts the rest.
fn memory(words: []const u8) Name {
    const kb = std.fmt.parseInt(u64, words[0 .. std.mem.findScalar(u8, words, ' ') orelse words.len], 10) catch return .{};
    const gb = @as(f64, @floatFromInt(kb)) / (1 << 20);
    const step: f64 = if (gb > 48) 8 else if (gb > 12) 4 else if (gb > 6) 2 else 1;
    return print("{d:.0} GB", .{@ceil(gb / step) * step});
}

fn card(a: Allocator) Name {
    // NVIDIA's driver says it itself.
    for (0..32) |i| {
        const text = read(a, a.print("/proc/driver/nvidia/gpus/0000:{x:0>2}:00.0/information", .{i}) catch return .{}) orelse continue;
        const m = field(text, "Model") orelse continue;
        return if (std.mem.startsWith(u8, m, "NVIDIA")) .of(m) else print("NVIDIA {s}", .{m});
    }
    for (0..4) |i| {
        const vendor = read(a, a.print("/sys/class/drm/card{d}/device/vendor", .{i}) catch return .{}) orelse continue;
        const device = read(a, a.print("/sys/class/drm/card{d}/device/device", .{i}) catch return .{}) orelse continue;
        const v = std.mem.trim(u8, vendor, " \n");
        const d = std.mem.trim(u8, device, " \n");
        if (v.len < 6 or d.len < 6) continue;
        // Larger than any other file that is read here, and only for a moment.
        const list = zui.os.private_file.readAlloc(std.heap.page_allocator, "/usr/share/hwdata/pci.ids", 16 << 20, null) catch null;
        defer if (list) |l| std.heap.page_allocator.free(l);
        if (inList(list orelse "", v[2..], d[2..])) |n| return n;
        return .of(if (std.mem.eql(u8, v, "0x1002")) "AMD" else if (std.mem.eql(u8, v, "0x8086")) "Intel" else "Unknown");
    }
    return .{};
}
/// From the list of all parts there are: a maker's line, then its parts, each a tab further in.
fn inList(text: []const u8, vendor: []const u8, device: []const u8) ?Name {
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    var in = false;
    while (lines.next()) |l| {
        if (l[0] == '#') continue;
        if (l[0] != '\t') {
            if (in) return null;
            in = std.mem.startsWith(u8, l, vendor);
            continue;
        }
        if (!in or l.len < 7 or l[1] == '\t' or !std.mem.startsWith(u8, l[1..], device)) continue;
        var n = std.mem.trim(u8, l[5..], " ");
        // The name it is sold under stands in brackets.
        if (std.mem.findScalar(u8, n, '[')) |i| if (std.mem.findScalarLast(u8, n, ']')) |j| if (j > i) {
            n = n[i + 1 .. j];
        };
        const maker = if (std.mem.eql(u8, vendor, "1002")) "AMD " else if (std.mem.eql(u8, vendor, "8086")) "Intel " else "";
        return print("{s}{s}", .{ maker, n });
    }
    return null;
}

const Statfs = extern struct { type: c_long, bsize: c_long, blocks: u64, bfree: u64, bavail: u64, rest: [10]c_long };
fn room(path: []const u8) Name {
    const p = sys.Path.from(path) catch return .{};
    var s: Statfs = undefined;
    _ = sys.check(linux.syscall2(.statfs, @intFromPtr(p.z()), @intFromPtr(&s))) catch return .{};
    const one: u64 = @intCast(s.bsize);
    const gb = 1_000_000_000;
    return print("{d} GB free of {d} GB", .{ s.bavail * one / gb, (s.blocks * one + gb / 2) / gb });
}

test "names without what goes without saying" {
    const t = std.testing;
    try t.expectEqualStrings("AMD Ryzen 5 7600", processor("AMD Ryzen 5 7600 6-Core Processor").slice());
    try t.expectEqualStrings("Intel Core i7-8550U", processor("Intel(R) Core(TM) i7-8550U CPU @ 1.80GHz").slice());
    try t.expectEqualStrings("AMD Ryzen 7 7840U", processor("AMD Ryzen 7 7840U w/ Radeon 780M Graphics"[0..17]).slice());
    for ([_][2][]const u8{ .{ "15806000 kB", "16 GB" }, .{ "7900000 kB", "8 GB" }, .{ "32600000 kB", "32 GB" }, .{ "65600000 kB", "64 GB" }, .{ "3900000 kB", "4 GB" } }) |c| try t.expectEqualStrings(c[1], memory(c[0]).slice());
    const ids = "# x\n1001  Other\n\t73df  Wrong\n1002  Advanced Micro Devices\n\t73de  No\n\t73df  Navi 22 [Radeon RX 6700 XT]\n\t\t1002 0000  Sub\n8086  Intel\n\t0001  Thing\n";
    try t.expectEqualStrings("AMD Radeon RX 6700 XT", inList(ids, "1002", "73df").?.slice());
    try t.expectEqualStrings("Intel Thing", inList(ids, "8086", "0001").?.slice());
    try t.expectEqual(null, inList(ids, "1002", "0001"));
}

test "this PC says something" {
    var p: Pc = .{};
    p.look(std.testing.allocator, .{ .block = &[_:null]?[*:0]const u8{} });
    try std.testing.expect(p.name.len > 0 and p.memory.len > 0 and p.storage.len > 0 and p.kind.len > 0);
}
