//! Arithmetic as people write it. 34-digit numbers inside, 15 shown, so 0.1 + 0.2 is 0.3.
//!
//! `340 + 15%` is 391, `20% of 340` is 68, `2(3+4)` is 14, `2pi` works, and a bracket left open
//! closes itself. Angles are degrees, except in multiples of pi: sin(90) and sin(pi/2) are both 1.

const std = @import("std");

pub const Error = error{
    /// It stops too early: `12 +`.
    Unfinished,
    /// It can't be read.
    Unclear,
    DividedByZero,
    /// The square root of -1, the logarithm of 0.
    NotReal,
    TooBig,
};

pub const Angle = enum { none, degrees, radians };

pub const Answer = struct {
    value: f128,
    /// How an angle in it was taken, when there was one.
    angle: Angle = .none,
};

/// `last` is what `ans` stands for.
pub fn eval(words: []const u8, last: ?f128) Error!Answer {
    var p: Parser = .{ .s = words, .last = last };
    p.space();
    if (p.i == p.s.len) return error.Unfinished;
    const n = try p.sum();
    p.space();
    if (p.i != p.s.len) return error.Unclear;
    return .{ .value = try finite(n.v), .angle = p.angle };
}

/// What is there so far: `12 +` is 12, `3 × (` is 3. For the answer shown while typing.
pub fn partly(words: []const u8, last: ?f128) Error!Answer {
    var s = words;
    while (true) {
        const err = if (eval(s, last)) |a| return a else |e| e;
        if (err != error.Unfinished) return err;
        s = std.mem.trimEnd(u8, s, " ");
        if (s.len == 0) return err;
        // Take the last sign or word off and look again.
        if (std.ascii.isAlphabetic(s[s.len - 1])) {
            while (s.len > 0 and std.ascii.isAlphabetic(s[s.len - 1])) s.len -= 1;
        } else s.len -= 1;
    }
}

fn finite(v: f128) Error!f128 {
    return if (std.math.isNan(v)) error.NotReal else if (std.math.isInf(v)) error.TooBig else v;
}

const Num = struct {
    v: f128,
    /// A bare `15%`, which + and - take of the left side.
    percent: bool = false,
    /// A multiple of pi.
    pi: bool = false,
};

const Func = enum { sqrt, cbrt, sin, cos, tan, asin, acos, atan, ln, log, exp, abs, round, floor, ceil };

const Parser = struct {
    s: []const u8,
    i: usize = 0,
    last: ?f128,
    depth: u8 = 0,
    angle: Angle = .none,

    fn space(p: *Parser) void {
        while (p.i < p.s.len and p.s[p.i] == ' ') p.i += 1;
    }

    fn peek(p: *Parser) u8 {
        p.space();
        return if (p.i < p.s.len) p.s[p.i] else 0;
    }

    fn take(p: *Parser, c: u8) bool {
        if (p.peek() != c) return false;
        p.i += 1;
        return true;
    }

    fn word(p: *Parser) []const u8 {
        p.space();
        var e = p.i;
        while (e < p.s.len and std.ascii.isAlphabetic(p.s[e])) e += 1;
        return p.s[p.i..e];
    }

    fn takeWord(p: *Parser, w: []const u8) bool {
        if (!std.ascii.eqlIgnoreCase(p.word(), w)) return false;
        p.i += w.len;
        return true;
    }

    fn sum(p: *Parser) Error!Num {
        var a = try p.product();
        while (true) {
            const minus = if (p.take('+')) false else if (p.take('-')) true else return a;
            const b = try p.product();
            // 15% more than 340; but 10% + 5% is 15%.
            const by = if (b.percent and !a.percent) a.v * b.v else b.v;
            const v = if (minus) a.v - by else a.v + by;
            // What is left below the 30th digit of both sides is rounding, not an answer.
            a = .{ .v = if (@abs(v) < @max(@abs(a.v), @abs(by)) * 1e-30) 0 else v, .percent = a.percent and b.percent, .pi = a.pi or b.pi };
        }
    }

    fn product(p: *Parser) Error!Num {
        var a = try p.signed();
        while (true) {
            const op: enum { times, over, rest } = if (p.take('*')) .times else if (p.take('/')) .over else switch (p.peek()) {
                // 2(3+4), 2pi, 20% of 340.
                '(', 'a'...'z', 'A'...'Z' => if (p.takeWord("mod")) .rest else blk: {
                    _ = p.takeWord("of");
                    break :blk .times;
                },
                // (2)3 and 4!2 too, but not 1 2: that is two numbers, not one sum.
                '0'...'9', '.' => if (p.s[p.i - 1] == ' ' and std.ascii.isDigit(std.mem.trimEnd(u8, p.s[0..p.i], " ")[std.mem.trimEnd(u8, p.s[0..p.i], " ").len - 1])) return error.Unclear else .times,
                else => return a,
            };
            const b = try p.signed();
            switch (op) {
                .times => a = .{ .v = a.v * b.v, .pi = a.pi or b.pi },
                .over => {
                    if (b.v == 0) return error.DividedByZero;
                    a = .{ .v = a.v / b.v, .pi = a.pi and !b.pi };
                },
                .rest => a = try remainder(a.v, b.v),
            }
            _ = try finite(a.v);
        }
    }

    fn remainder(a: f128, b: f128) Error!Num {
        if (b == 0) return error.DividedByZero;
        // Like a clock: -1 mod 12 is 11.
        const r = @rem(a, b);
        return .{ .v = if (r != 0 and (r < 0) != (b < 0)) r + b else r };
    }

    fn signed(p: *Parser) Error!Num {
        p.depth += 1;
        defer p.depth -= 1;
        if (p.depth > 100) return error.Unclear;
        if (p.take('-')) {
            const n = try p.signed();
            return .{ .v = -n.v, .percent = n.percent, .pi = n.pi };
        }
        if (p.take('+')) return p.signed();
        const a = try p.after();
        if (!p.take('^')) return a;
        const b = try p.signed();
        return .{ .v = try power(a.v, b.v) };
    }

    fn after(p: *Parser) Error!Num {
        var n = try p.one();
        while (true) {
            if (p.take('!')) {
                n = .{ .v = try factorial(n.v) };
            } else if (p.peek() == '%') {
                p.i += 1;
                // 17 % 5 is what is left over; 17% alone is 0.17.
                if (std.ascii.isDigit(p.peek())) {
                    n = try remainder(n.v, (try p.after()).v);
                } else n = .{ .v = n.v / 100, .percent = true };
            } else return n;
        }
    }

    fn one(p: *Parser) Error!Num {
        switch (p.peek()) {
            0 => return error.Unfinished,
            '(' => {
                p.i += 1;
                const n = try p.sum();
                // One left open at the end closes itself.
                if (!p.take(')') and p.peek() != 0) return error.Unclear;
                return .{ .v = n.v, .pi = n.pi };
            },
            '0'...'9', '.' => return .{ .v = try p.number() },
            else => {},
        }
        const w = p.word();
        if (w.len == 0) return error.Unclear;
        p.i += w.len;
        if (std.ascii.eqlIgnoreCase(w, "pi")) return .{ .v = std.math.pi, .pi = true };
        if (std.ascii.eqlIgnoreCase(w, "e")) return .{ .v = std.math.e };
        if (std.ascii.eqlIgnoreCase(w, "ans")) return .{ .v = p.last orelse return error.Unclear };
        var low: [8]u8 = undefined;
        if (w.len > low.len) return error.Unclear;
        const f = std.meta.stringToEnum(Func, std.ascii.lowerString(&low, w)) orelse
            return if (p.i == p.s.len) error.Unfinished else error.Unclear;
        return p.call(f);
    }

    fn call(p: *Parser, f: Func) Error!Num {
        // sin 30, sqrt 9 ^ 2: without brackets it takes the next thing only.
        const a = if (p.peek() == '(') try p.one() else try p.signed();
        const x = a.v;
        return .{ .v = try finite(switch (f) {
            .sqrt => if (x < 0) return error.NotReal else @sqrt(x),
            .cbrt => cube: {
                const r = std.math.cbrt(@as(f64, @floatCast(x)));
                break :cube if (r * r * r == @as(f64, @floatCast(x))) @round(r * 1e6) / 1e6 else r;
            },
            .sin, .cos, .tan => return .{ .v = try p.turn(f, a) },
            .asin, .acos => blk: {
                if (@abs(x) > 1) return error.NotReal;
                p.angle = .degrees;
                const n: f64 = @floatCast(x);
                break :blk degrees(if (f == .asin) std.math.asin(n) else std.math.acos(n));
            },
            .atan => blk: {
                p.angle = .degrees;
                break :blk degrees(std.math.atan(@as(f64, @floatCast(x))));
            },
            .ln, .log => blk: {
                if (x <= 0) return error.NotReal;
                const n: f64 = @floatCast(x);
                break :blk if (f == .ln) @log(n) else @log10(n);
            },
            .exp => @exp(@as(f64, @floatCast(x))),
            .abs => @abs(x),
            .round => @round(x),
            .floor => @floor(x),
            .ceil => @ceil(x),
        }) };
    }

    fn turn(p: *Parser, f: Func, a: Num) Error!f128 {
        p.angle = if (a.pi) .radians else .degrees;
        const deg = if (a.pi) a.v / (std.math.pi / @as(f128, 180)) else a.v;
        if (@abs(deg) > 1e15) return error.TooBig;
        // Within one turn, so sin(180) is 0 and not a hair beside it.
        var d = @rem(deg, 360);
        if (d < 0) d += 360;
        const right = @round(d / 90);
        if (@abs(d - right * 90) < 1e-20) {
            const q: u3 = @trunc(@rem(right, 4));
            const s = [4]f128{ 0, 1, 0, -1 };
            return switch (f) {
                .sin => s[q],
                .cos => s[(q + 1) % 4],
                else => if (q % 2 == 1) error.NotReal else 0,
            };
        }
        const r: f64 = @floatCast(d * (std.math.pi / @as(f128, 180)));
        return switch (f) {
            .sin => @sin(r),
            .cos => @cos(r),
            else => @tan(r),
        };
    }

    fn number(p: *Parser) Error!f128 {
        const s = p.s[p.i..];
        if (s.len > 2 and s[0] == '0' and (s[1] | 32 == 'x' or s[1] | 32 == 'b')) {
            const base: u8 = if (s[1] | 32 == 'x') 16 else 2;
            var e: usize = 2;
            while (e < s.len and std.ascii.isAlphanumeric(s[e])) e += 1;
            p.i += e;
            return @floatFromInt(std.fmt.parseInt(u128, s[2..e], base) catch return error.Unclear);
        }
        var buf: [400]u8 = undefined;
        var n: usize = 0;
        var e: usize = 0;
        var point = false;
        while (e < s.len) : (e += 1) {
            var c = s[e];
            if (c == ',') {
                // 1,234 but 3,5 and 0,125: a comma before exactly three digits only groups.
                var d: usize = 0;
                while (e + 1 + d < s.len and std.ascii.isDigit(s[e + 1 + d])) d += 1;
                if (d == 0) break;
                if (d == 3 and !point and !(n == 1 and buf[0] == '0')) continue;
                c = '.';
            }
            if (c == '.') {
                if (point) return error.Unclear;
                point = true;
            } else if (!std.ascii.isDigit(c)) break;
            if (n == buf.len - 8) return error.TooBig;
            buf[n] = c;
            n += 1;
        }
        if (n == 1 and buf[0] == '.') return if (e == s.len) error.Unfinished else error.Unclear;
        // 2.5e6, 1e-3; but 2e is twice e.
        if (e < s.len and s[e] | 32 == 'e') {
            var d = e + 1;
            if (d < s.len and (s[d] == '-' or s[d] == '+')) d += 1;
            const digits = d;
            while (d < s.len and std.ascii.isDigit(s[d])) d += 1;
            if (d > digits) {
                if (d - digits > 5) return error.TooBig;
                @memcpy(buf[n..][0 .. d - e], s[e..d]);
                n += d - e;
                e = d;
            }
        }
        p.i += e;
        return finite(std.fmt.parseFloat(f128, buf[0..n]) catch return error.Unclear);
    }
};

fn degrees(r: f64) f128 {
    return @as(f128, r) * 180 / std.math.pi;
}

fn power(a: f128, b: f128) Error!f128 {
    if (a == 0 and b < 0) return error.DividedByZero;
    if (b == @round(b) and @abs(b) <= 100_000) {
        // Whole powers stay exact as long as they fit.
        var n: u32 = @trunc(@abs(b));
        var r: f128 = 1;
        var x = a;
        while (n > 0) : (n >>= 1) {
            if (n & 1 == 1) r *= x;
            x *= x;
        }
        return finite(if (b < 0) 1 / r else r);
    }
    if (a < 0) return error.NotReal;
    if (b == 0.5) return @sqrt(a);
    return finite(std.math.pow(f64, @floatCast(a), @floatCast(b)));
}

fn factorial(x: f128) Error!f128 {
    if (x < 0 or x != @round(x)) return error.NotReal;
    if (x > 1700) return error.TooBig;
    var r: f128 = 1;
    var i: f128 = 2;
    while (i <= x) : (i += 1) r *= i;
    return r;
}

/// The longest `write` makes.
pub const longest = 48;

/// `v` to 15 digits: 1,234.5 or 1.2e30. `grouped` puts the commas in.
pub fn write(buf: *[longest]u8, v: f128, grouped: bool) []const u8 {
    if (v == 0) return "0";
    var whole: [24]u8 = undefined;
    var fraction: []const u8 = "";
    var digits: []const u8 = undefined;
    var raw: [160]u8 = undefined;
    if (v == @round(v) and @abs(v) < 1e21) {
        // Whole numbers keep every digit.
        digits = std.fmt.bufPrint(&whole, "{d}", .{@as(u128, @trunc(@abs(v)))}) catch unreachable;
    } else {
        const s = std.fmt.float.render(&raw, @abs(v), .{ .mode = .scientific, .precision = 14 }) catch unreachable;
        const at = std.mem.findScalar(u8, s, 'e').?;
        const ten = std.fmt.parseInt(i32, s[at + 1 ..], 10) catch unreachable;
        var d: [15]u8 = undefined;
        d[0] = s[0];
        @memcpy(d[1..], s[2..16]);
        const n = @max(std.mem.trimEnd(u8, &d, "0").len, 1);
        if (ten < -7 or ten >= 21) {
            var w: std.Io.Writer = .fixed(buf);
            if (v < 0) w.writeByte('-') catch unreachable;
            w.writeByte(d[0]) catch unreachable;
            if (n > 1) w.print(".{s}", .{d[1..n]}) catch unreachable;
            w.print("e{d}", .{ten}) catch unreachable;
            return w.buffered();
        }
        if (ten < 0) {
            const zeros: usize = @intCast(-ten - 1);
            @memset(raw[100..][0..zeros], '0');
            @memcpy(raw[100 + zeros ..][0..n], d[0..n]);
            fraction = raw[100..][0 .. zeros + n];
            digits = "0";
        } else {
            const before: usize = @intCast(ten + 1);
            @memset(&whole, '0');
            @memcpy(whole[0..@min(n, before)], d[0..@min(n, before)]);
            digits = whole[0..before];
            if (n > before) {
                @memcpy(raw[100..][0 .. n - before], d[before..n]);
                fraction = raw[100..][0 .. n - before];
            }
        }
    }
    var w: std.Io.Writer = .fixed(buf);
    if (v < 0) w.writeByte('-') catch unreachable;
    for (digits, 0..) |c, i| {
        if (grouped and i > 0 and (digits.len - i) % 3 == 0) w.writeByte(',') catch unreachable;
        w.writeByte(c) catch unreachable;
    }
    if (fraction.len > 0) w.print(".{s}", .{fraction}) catch unreachable;
    return w.buffered();
}

const testing = std.testing;

fn is(want: []const u8, words: []const u8) !void {
    var buf: [longest]u8 = undefined;
    const got = if (eval(words, 42)) |a| write(&buf, a.value, true) else |e| @errorName(e);
    testing.expectEqualStrings(want, got) catch |err| {
        std.debug.print("in: {s}\n", .{words});
        return err;
    };
}

test "sums" {
    try is("0.3", "0.1 + 0.2");
    try is("0", "0.3 - 0.1 - 0.2");
    try is("14", "2 + 3 * 4");
    try is("-4", "-2^2");
    try is("512", "2^3^2");
    try is("0.125", "2^-3");
    try is("5", "2--3");
    try is("14", "2(3+4)");
    try is("21", "(1+2)(3+4)");
    try is("9", "(1+2)3");
    try is("6.28318530717959", "2pi");
    try is("84", "2ans");
    try is("7", "((3+4");
    try is("3.33333333333333", "10/3");
    try is("10", "10/3*3");
    try is("1.26765060022823e30", "2^100");
    try is("18,446,744,073,709,551,616", "2^64");
    try is("1,000,000", "1e6");
    try is("5.43656365691809", "2e");
    try is("0.0000001", "1e-7");
    try is("1e-8", "1e-8");
    try is("255", "0xff");
    try is("5", "0b101");
    try is("999,999,999,999.99", "999999999999.99");
    try is("0.1", "1-0.9");
    try is("1", "0.999999999999999999999");
    try is("-1,234.5", "-1234.5");
    try is("1", ".5 + .5");
}

test "percent, as people mean it" {
    try is("391", "340 + 15%");
    try is("289", "340 - 15%");
    try is("51", "340 * 15%");
    try is("68", "20% of 340");
    try is("68", "20%*340");
    try is("0.15", "10% + 5%");
    try is("2", "17 % 5");
    try is("2", "17 mod 5");
    try is("11", "-1 mod 12");
    try is("110", "(90+10) + 10%");
    try is("1,000", "100 / 10%");
}

test "commas group, or stand for the point" {
    try is("1,235.5", "1,234.5 + 1");
    try is("1,234,567", "1,234,567");
    try is("3.5", "3,5");
    try is("0.125", "0,125");
    try is("3.1415", "3,1415");
}

test "functions" {
    try is("3", "sqrt(9)");
    try is("4", "sqrt 9 + 1");
    try is("1.4142135623731", "sqrt 2");
    try is("0.5", "sin(30)");
    try is("1", "sin(pi/2)");
    try is("0", "sin(180)");
    try is("0", "sin(pi)");
    try is("-1", "cos(pi)");
    try is("0.5", "cos 60");
    try is("1", "tan(45)");
    try is("1", "tan(pi/4)");
    try is("NotReal", "tan(90)");
    try is("90", "asin(1)");
    try is("45", "atan 1");
    try is("3", "log(1000)");
    try is("1", "ln(e)");
    try is("3", "cbrt 27");
    try is("3", "27^(1/3)");
    try is("120", "5!");
    try is("1", "0!");
    try is("3", "ROUND(2.6)");
    try testing.expectEqual(Angle.degrees, (try eval("sin 1", null)).angle);
    try testing.expectEqual(Angle.radians, (try eval("sin(2pi/3)", null)).angle);
}

test "what can't be worked out says why" {
    try is("Unfinished", "");
    try is("Unfinished", "12 +");
    try is("Unfinished", "3 * (");
    try is("Unfinished", "sq");
    try is("DividedByZero", "1/0");
    try is("DividedByZero", "0^-1");
    try is("NotReal", "sqrt(-1)");
    try is("NotReal", "(-8)^0.3");
    try is("NotReal", "2.5!");
    try is("TooBig", "2000!");
    try is("TooBig", "10^10^10");
    try is("Unclear", "1 2");
    try is("Unclear", "1.2.3");
    try is("Unclear", "3 + * 4");
    try is("Unclear", "foo(3)");
    try is("Unclear", ")");
    try testing.expectError(error.Unclear, eval("ans", null));
}

test "while typing, what is there so far counts" {
    for ([_][]const u8{ "12 +", "12 + (", "12 * sq", "12 - sin(", "12 + .", "12^-" }) |s|
        try testing.expectEqual(12, (try partly(s, null)).value);
    try testing.expectError(error.Unfinished, partly("(", null));
    try testing.expectError(error.DividedByZero, partly("1/0", null));
}

test "nothing typed can break it, and every answer reads back as itself" {
    const bits = [_][]const u8{ "1", "2", "0", "9", ".", ",", "+", "-", "*", "/", "^", "%", "(", ")", "!", " ", "e", "pi", "ans", "sin", "sqrt", "of", "mod", "1e9", "0x", "ln" };
    var rng: std.Random.DefaultPrng = .init(7);
    const r = rng.random();
    var buf: [longest]u8 = undefined;
    var again: [longest]u8 = undefined;
    for (0..200_000) |_| {
        var s: [80]u8 = undefined;
        var n: usize = 0;
        for (0..r.uintLessThan(usize, 12)) |_| {
            const b = bits[r.uintLessThan(usize, bits.len)];
            @memcpy(s[n..][0..b.len], b);
            n += b.len;
        }
        _ = partly(s[0..n], 3) catch {};
        const a = eval(s[0..n], 3) catch continue;
        const shown = write(&buf, a.value, true);
        const back = try eval(shown, null);
        try testing.expectEqualStrings(shown, write(&again, back.value, true));
    }
}
