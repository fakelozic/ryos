//! The cities of the world: about 2,000 of them, the biggest first, from GeoNames
//! (`tools/cities.py`). The list lies in the program's file and is read where it is.

const std = @import("std");
const Question = @import("zui").find.Question;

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

/// Names people still type that aren't on the list, by the city's number.
const old_names = [_]struct { u32, []const u8 }{
    .{ 703448, "Kiev" },          .{ 698740, "Odessa" },         .{ 706483, "Kharkov" },
    .{ 702550, "Lvov Lemberg" },  .{ 709930, "Dnepropetrovsk" }, .{ 498817, "St Petersburg Leningrad" },
    .{ 472757, "Stalingrad" },
    .{ 554234, "Königsberg" },
    .{ 1275339, "Bombay" },       .{ 1275004, "Calcutta" },      .{ 1264527, "Madras" },
    .{ 1277333, "Bangalore" },    .{ 1259229, "Poona" },         .{ 1262321, "Mysore" },
    .{ 1273874, "Cochin" },       .{ 1254163, "Trivandrum" },    .{ 1253405, "Benares Banaras" },
    .{ 1253573, "Baroda" },       .{ 1278994, "Allahabad" },     .{ 1253102, "Vizag" },
    .{ 1270642, "Gurgaon" },      .{ 1263780, "Mangalore" },     .{ 1265873, "Calicut" },
    .{ 1259425, "Pondicherry" },  .{ 1185241, "Dacca" },         .{ 1205733, "Chittagong" },
    .{ 1566083, "Saigon" },       .{ 1298824, "Rangoon" },       .{ 1816670, "Peking" },
    .{ 1809858, "Canton" },       .{ 1799962, "Nanking" },       .{ 1792947, "Tientsin" },
    .{ 1797929, "Tsingtao" },     .{ 1642911, "Batavia" },       .{ 745044, "Constantinople" },
    .{ 311046, "Smyrna" },        .{ 734077, "Salonica" },       .{ 611717, "Tiflis" },
    .{ 1526273, "Nur-Sultan" },   .{ 1526384, "Alma-Ata" },      .{ 2028462, "Ulaanbaatar" },
    .{ 3099434, "Danzig" },       .{ 3081368, "Breslau" },       .{ 2886242, "Cologne" },
    .{ 2314302, "Leopoldville" }, .{ 964420, "Port Elizabeth" }, .{ 5128581, "New York City NYC" },
};

fn oldName(id: u32) []const u8 {
    for (old_names) |o| if (o[0] == id) return o[1];
    return "";
}

/// The most cities `find` gives.
pub const most_found = 64;

/// The cities `q` may mean, the best first, and among equals the biggest: the list has them in that
/// order. Gives back how many it put into `out`; none when nothing was typed.
pub fn find(q: *const Question, out: []City) usize {
    if (q.empty()) return 0;
    std.debug.assert(out.len <= most_found);
    var best: [most_found]struct { points: u32, line: []const u8 } = undefined;
    // Mistakes are forgiven only when nothing fits without them.
    for ([_]bool{ false, true }) |slips| {
        var n: usize = 0;
        var lines = std.mem.tokenizeScalar(u8, list, '\n');
        while (lines.next()) |l| {
            const points = pointsOf(q, l, slips);
            if (points == 0) continue;
            var at = n;
            while (at > 0 and best[at - 1].points < points) at -= 1;
            if (at == out.len) continue;
            n = @min(n + 1, out.len);
            @memmove(best[at + 1 .. n], best[at .. n - 1]);
            best[at] = .{ .points = points, .line = l };
        }
        for (best[0..n], out[0..n]) |b, *o| o.* = .parse(b.line);
        if (n > 0) return n;
    }
    return 0;
}

fn pointsOf(q: *const Question, line: []const u8, slips: bool) u32 {
    var it = std.mem.splitScalar(u8, line, ';');
    const id = std.fmt.parseInt(u32, it.first(), 10) catch unreachable;
    const name = it.next().?;
    const plain = it.next().?;
    const country = it.next().?;
    return q.score(&.{ name, plain, country, oldName(id) }, .{ .slips = slips, .shorter = false });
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
        var z = @import("shared").zone.Zone.named(gpa, c.zone) catch |e| {
            std.debug.print("{s}: {t}\n", .{ c.zone, e });
            return e;
        };
        z.deinit(gpa);
    }
    try testing.expect(n > 1500 and n < 4000);
}

/// Finds what `typed` means.
fn ask(typed: []const u8, out: []City) usize {
    return find(&.init(typed), out);
}
fn expectFirst(want: []const u8, typed: []const u8) !void {
    var out: [8]City = undefined;
    const got = if (ask(typed, &out) > 0) out[0].name else "";
    testing.expectEqualStrings(want, got) catch |e| {
        std.debug.print("typed: \"{s}\"\n", .{typed});
        return e;
    };
}

test "finding one" {
    var out: [8]City = undefined;
    for ([_][2][]const u8{
        .{ "London", "london" },
        .{ "São Paulo", "sao" },
        .{ "São Paulo", "São P" },
        .{ "New York", "york" },
        .{ "Reykjavík", "iceland" },
        .{ "Rio de Janeiro", " Janeiro " },
        .{ "", "zzzz" },
        .{ "", "  " },
        // Any order of words, the country too; capitals, accents, signs and blanks don't count.
        .{ "Paris", "paris france" },
        .{ "Paris", "france paris" },
        .{ "São Paulo", "SÃO PAULO" },
        .{ "São Paulo", "sao  paulo" },
        .{ "Xi'an", "xian" },
        .{ "Xi'an", "Xi’an" },
        .{ "Kyiv", "kiev" },
        .{ "Ho Chi Minh City", "saigon vietnam" },
        .{ "Üsküdar", "uskudar" },
        .{ "Üsküdar", "ueskuedar" },
        // A letter wrong or two swapped, when nothing fits.
        .{ "Reykjavík", "reykjavk" },
        .{ "Singapore", "signapore" },
        .{ "Bucharest", "bucharset" },
        .{ "Buenos Aires", "buenos aries" },
    }) |c| try expectFirst(c[0], c[1]);
    _ = ask("london", &out);
    try testing.expectEqualStrings("United Kingdom", out[0].country);
    try testing.expectEqual(@as(usize, 8), ask("a", &out));
    for ([_]u32{ 2643743, 5128581, 1850147, 5391959 }) |id| try testing.expect(byId(id) != null);
    try testing.expect(byId(1) == null);
    try testing.expectEqualStrings("Berlin", ofZone("Europe/Berlin").?.name);
    try testing.expectEqualStrings("São Paulo", ofZone("America/Sao_Paulo").?.name);
    try testing.expect(ofZone("UTC") == null);
}

test "among cities that fit equally well the biggest comes first" {
    // The ones of a country, in the list's own order.
    var out: [most_found]City = undefined;
    const n = ask("germany", &out);
    try testing.expect(n > 10 and n < out.len);
    var lines = std.mem.tokenizeScalar(u8, list, '\n');
    for (out[0..n]) |c| while (lines.next()) |l| {
        const next: City = .parse(l);
        if (!std.mem.eql(u8, next.country, "Germany")) continue;
        try testing.expectEqual(next.id, c.id);
        break;
    } else return error.TestUnexpectedResult;
    // Two of one name: Argentina's is the bigger. The country's own word asks for the other.
    try testing.expect(ask("cordoba", &out) >= 2);
    try testing.expectEqualStrings("Argentina", out[0].country);
    try testing.expectEqualStrings("Spain", out[1].country);
    try testing.expectEqual(@as(usize, 1), ask("cordoba spain", &out));
    // One that fits as it is typed keeps those with a mistake away.
    for (out[0..ask("paris", &out)]) |c| try testing.expect(std.mem.find(u8, c.name, "Paris") != null);
}

test "every old name finds its city" {
    var out: [8]City = undefined;
    for (old_names) |o| {
        const city = byId(o[0]) orelse return error.NotOnTheList;
        try testing.expect(ask(o[1], &out) > 0);
        try testing.expectEqual(city.id, out[0].id);
        // One word of it is enough.
        var it = std.mem.tokenizeScalar(u8, o[1], ' ');
        while (it.next()) |w| if (w.len > 4) {
            const n = ask(w, &out);
            for (out[0..n]) |c| {
                if (c.id == city.id) break;
            } else {
                std.debug.print("{s} doesn't find {s}\n", .{ w, city.name });
                return error.TestUnexpectedResult;
            }
        };
    }
}
