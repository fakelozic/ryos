//! The cities of the world: about 2,000 of them, the biggest first, from GeoNames
//! (`tools/cities.py`). The list lies in the program's file and is read where it is.

const std = @import("std");

const list = @embedFile("cities.txt");

pub const City = struct {
    id: u32,
    name: []const u8,
    /// The same in plain letters.
    plain: []const u8,
    country: []const u8,
    zone: []const u8,
    lat: f32,
    lon: f32,

    fn parse(line: []const u8) City {
        var it = std.mem.splitScalar(u8, line, ';');
        const id = std.fmt.parseInt(u32, it.first(), 10) catch unreachable;
        const name = it.next().?;
        const plain = it.next().?;
        return .{
            .id = id,
            .name = name,
            .plain = if (plain.len > 0) plain else name,
            .country = it.next().?,
            .zone = it.next().?,
            .lat = std.fmt.parseFloat(f32, it.next().?) catch unreachable,
            .lon = std.fmt.parseFloat(f32, it.next().?) catch unreachable,
        };
    }
};

pub fn byId(id: u32) ?City {
    var b: [16]u8 = undefined;
    const start = std.fmt.bufPrint(&b, "{d};", .{id}) catch unreachable;
    var lines = std.mem.tokenizeScalar(u8, list, '\n');
    while (lines.next()) |l| if (std.mem.startsWith(u8, l, start)) return .parse(l);
    return null;
}

/// The biggest city of a zone, which knows where the sun stands there. A zone's own city, when it
/// is on the list: the zone "Europe/Berlin" is Berlin's.
pub fn ofZone(zone: []const u8) ?City {
    const own = zone[if (std.mem.findScalarLast(u8, zone, '/')) |i| i + 1 else 0..];
    var best: ?City = null;
    var lines = std.mem.tokenizeScalar(u8, list, '\n');
    while (lines.next()) |l| {
        if (std.mem.find(u8, l, zone) == null) continue;
        const c: City = .parse(l);
        if (!std.mem.eql(u8, c.zone, zone)) continue;
        if (best == null) best = c;
        if (same(c.plain, own)) return c;
    }
    return best;
}
fn same(plain: []const u8, own: []const u8) bool {
    if (plain.len != own.len) return false;
    for (plain, own) |a, b| if (a != b and !(a == ' ' and b == '_')) return false;
    return true;
}

/// The cities `words` may mean, the best first: those whose name begins so, then those with a word
/// that does, then those of a country that does. Gives back how many it put into `out`.
pub fn find(words: []const u8, out: []City) usize {
    const w = std.mem.trim(u8, words, " ");
    if (w.len == 0) return 0;
    var n: usize = 0;
    var level: u8 = 0;
    while (level < 4 and n < out.len) : (level += 1) {
        var lines = std.mem.tokenizeScalar(u8, list, '\n');
        while (lines.next()) |l| {
            if (n == out.len) break;
            if (levelOf(l, w) != level) continue;
            out[n] = .parse(l);
            n += 1;
        }
    }
    return n;
}

fn levelOf(line: []const u8, w: []const u8) u8 {
    var it = std.mem.splitScalar(u8, line, ';');
    _ = it.next();
    const name = it.next().?;
    const plain = it.next().?;
    if (std.ascii.eqlIgnoreCase(name, w) or std.ascii.eqlIgnoreCase(plain, w)) return 0;
    if (begins(name, w) or begins(plain, w)) return 1;
    if (within(name, w) or within(plain, w)) return 2;
    const country = it.next().?;
    if (begins(country, w) or within(country, w)) return 3;
    return 255;
}
fn begins(s: []const u8, w: []const u8) bool {
    return s.len >= w.len and std.ascii.eqlIgnoreCase(s[0..w.len], w);
}
/// One of the later words of `s` begins with `w`.
fn within(s: []const u8, w: []const u8) bool {
    for (s, 0..) |c, i| if ((c == ' ' or c == '-' or c == '\'') and begins(s[i + 1 ..], w)) return true;
    return false;
}

const testing = std.testing;

test "every line is a city with a zone Linux has" {
    const gpa = testing.allocator;
    var n: usize = 0;
    var ids: std.AutoHashMapUnmanaged(u32, void) = .empty;
    defer ids.deinit(gpa);
    var lines = std.mem.tokenizeScalar(u8, list, '\n');
    while (lines.next()) |l| {
        const c: City = .parse(l);
        n += 1;
        try testing.expect(!(try ids.getOrPut(gpa, c.id)).found_existing);
        try testing.expect(std.unicode.utf8ValidateSlice(l));
        try testing.expect(c.name.len > 0 and c.name.len < 48 and c.country.len > 0);
        try testing.expect(@abs(c.lat) <= 90 and @abs(c.lon) <= 180);
        for (c.plain) |x| try testing.expect(x < 0x80);
        var z = @import("zone.zig").Zone.named(gpa, c.zone) catch |e| {
            std.debug.print("{s}: {t}\n", .{ c.zone, e });
            return e;
        };
        z.deinit(gpa);
    }
    try testing.expect(n > 1500 and n < 4000);
}

test "finding one" {
    var out: [8]City = undefined;
    const first = struct {
        fn f(w: []const u8, o: []City) []const u8 {
            return if (find(w, o) > 0) o[0].name else "";
        }
    }.f;
    try testing.expectEqualStrings("London", first("london", &out));
    try testing.expectEqualStrings("United Kingdom", out[0].country);
    try testing.expectEqualStrings("São Paulo", first("sao", &out));
    try testing.expectEqualStrings("São Paulo", first("São P", &out));
    try testing.expectEqualStrings("New York", first("york", &out));
    try testing.expectEqualStrings("Reykjavík", first("iceland", &out));
    try testing.expectEqualStrings("Rio de Janeiro", first(" Janeiro ", &out));
    try testing.expectEqualStrings("", first("zzzz", &out));
    try testing.expectEqualStrings("", first("  ", &out));
    try testing.expectEqual(@as(usize, 8), find("a", &out));
    for ([_]u32{ 2643743, 5128581, 1850147, 5391959 }) |id| try testing.expect(byId(id) != null);
    try testing.expect(byId(1) == null);
    try testing.expectEqualStrings("Berlin", ofZone("Europe/Berlin").?.name);
    try testing.expectEqualStrings("São Paulo", ofZone("America/Sao_Paulo").?.name);
    try testing.expect(ofZone("UTC") == null);
}
