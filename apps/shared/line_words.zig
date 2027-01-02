//! One message is one line of text: a word, and what belongs to it.
//!
//!     device kind=out name="Built-in Audio" volume=80 muted=no
//!
//! In Zig it is one case of a union, so both sides are held to the same words by the compiler, and a person
//! can read along and answer by hand (`ryo-ask`). Two programs of different age understand each other: what
//! one doesn't know it leaves out, and what it isn't told is as it was declared.

const std = @import("std");
const Writer = std.Io.Writer;

/// Words of a bounded length, kept where they are: a name, a title.
pub fn Short(comptime most: usize) type {
    return struct {
        buf: [most]u8 = undefined,
        len: usize = 0,

        const Self = @This();

        /// What is too long is cut, but never in the middle of a letter.
        pub fn of(words: []const u8) Self {
            var s: Self = .{};
            s.len = cut(words, most);
            @memcpy(s.buf[0..s.len], words[0..s.len]);
            return s;
        }
        pub fn slice(s: *const Self) []const u8 {
            return s.buf[0..s.len];
        }
    };
}
pub const Name = Short(256);

fn cut(words: []const u8, most: usize) usize {
    if (words.len <= most) return words.len;
    var n = most;
    while (n > 0 and most - n < 4 and words[n] & 0xc0 == 0x80) n -= 1;
    return if (words[n] & 0xc0 == 0x80) most else n;
}

fn isShort(comptime T: type) bool {
    return @typeInfo(T) == .@"struct" and @hasDecl(T, "of") and @hasDecl(T, "slice");
}

// ── saying ───────────────────────────────────────────────────────────────────────────────────

pub fn write(w: *Writer, message: anytype) Writer.Error!void {
    switch (message) {
        inline else => |its, tag| {
            try w.writeAll(@tagName(tag));
            if (@TypeOf(its) != void) {
                inline for (@typeInfo(@TypeOf(its)).@"struct".field_names) |name| try field(w, name, @field(its, name));
            }
            try w.writeByte('\n');
        },
    }
}

fn field(w: *Writer, comptime name: []const u8, v: anytype) Writer.Error!void {
    if (@typeInfo(@TypeOf(v)) == .optional) return field(w, name, v orelse return);
    try w.writeAll(" " ++ name ++ "=");
    try value(w, v);
}

fn value(w: *Writer, v: anytype) Writer.Error!void {
    const T = @TypeOf(v);
    if (T == []const u8) return text(w, v);
    if (comptime isShort(T)) return text(w, v.slice());
    switch (@typeInfo(T)) {
        .bool => try w.writeAll(if (v) "yes" else "no"),
        .int, .float => try w.print("{d}", .{v}),
        .@"enum" => try w.writeAll(@tagName(v)),
        else => @compileError("a line can't say " ++ @typeName(T)),
    }
}

fn plain(c: u8) bool {
    return switch (c) {
        'a'...'z', 'A'...'Z', '0'...'9', '-', '_', '.', ',', ':', '/', '@', '+', '%' => true,
        else => false,
    };
}

fn text(w: *Writer, s: []const u8) Writer.Error!void {
    const bare = s.len > 0 and for (s) |c| {
        if (!plain(c)) break false;
    } else true;
    if (bare) return w.writeAll(s);
    try w.writeByte('"');
    var from: usize = 0;
    for (s, 0..) |c, i| {
        const say: []const u8 = switch (c) {
            '"' => "\\\"",
            '\\' => "\\\\",
            '\n' => "\\n",
            0...9, 11...31, 127 => "",
            else => continue,
        };
        try w.writeAll(s[from..i]);
        if (say.len > 0) try w.writeAll(say) else try w.print("\\x{x:0>2}", .{c});
        from = i + 1;
    }
    try w.writeAll(s[from..]);
    try w.writeByte('"');
}

// ── hearing ──────────────────────────────────────────────────────────────────────────────────

/// `Unknown`: a word this side doesn't have. `Nonsense`: one it has, with something wrong in it.
pub const Error = error{ Unknown, Nonsense };

/// What a line says, without its end. Words in it point into `line`, which is written over.
pub fn read(comptime T: type, line: []u8) Error!T {
    var rest: Rest = .{ .all = line };
    const word = rest.word();
    const info = @typeInfo(T).@"union";
    inline for (info.field_names, info.field_types) |name, Body| if (std.mem.eql(u8, word, name)) {
        if (Body == void) return @unionInit(T, name, {});
        return @unionInit(T, name, try body(Body, &rest));
    };
    return error.Unknown;
}

fn body(comptime Body: type, rest: *Rest) Error!Body {
    const info = @typeInfo(Body).@"struct";
    var out: Body = undefined;
    var told: [info.field_names.len]bool = @splat(false);
    while (try rest.pair()) |p| {
        inline for (info.field_names, info.field_types, &told) |name, F, *t| if (std.mem.eql(u8, p.key, name)) {
            @field(out, name) = try parse(F, p.value);
            t.* = true;
        };
    }
    inline for (info.field_names, info.field_types, info.field_attrs, told) |name, F, attrs, t| if (!t) {
        if (attrs.default_value_ptr) |d| {
            @field(out, name) = @as(*const F, @ptrCast(@alignCast(d))).*;
        } else if (@typeInfo(F) == .optional) {
            @field(out, name) = null;
        } else return error.Nonsense;
    };
    return out;
}

fn parse(comptime F: type, v: []const u8) Error!F {
    if (F == []const u8) return v;
    if (comptime isShort(F)) return .of(v);
    switch (@typeInfo(F)) {
        .optional => |o| return try parse(o.child, v),
        .bool => return if (std.mem.eql(u8, v, "yes")) true else if (std.mem.eql(u8, v, "no")) false else error.Nonsense,
        .int => return std.fmt.parseInt(F, v, 10) catch error.Nonsense,
        .float => {
            const f = std.fmt.parseFloat(F, v) catch return error.Nonsense;
            return if (std.math.isFinite(f)) f else error.Nonsense;
        },
        .@"enum" => return std.meta.stringToEnum(F, v) orelse error.Nonsense,
        else => @compileError("a line can't say " ++ @typeName(F)),
    }
}

const Rest = struct {
    all: []u8,
    at: usize = 0,

    const Pair = struct { key: []const u8, value: []const u8 };

    fn space(r: *Rest) void {
        while (r.at < r.all.len and r.all[r.at] == ' ') r.at += 1;
    }
    fn word(r: *Rest) []const u8 {
        r.space();
        const from = r.at;
        while (r.at < r.all.len and r.all[r.at] != ' ') r.at += 1;
        return r.all[from..r.at];
    }
    fn pair(r: *Rest) Error!?Pair {
        r.space();
        if (r.at == r.all.len) return null;
        const from = r.at;
        while (r.at < r.all.len and r.all[r.at] != '=' and r.all[r.at] != ' ') r.at += 1;
        if (r.at == r.all.len or r.all[r.at] == ' ') return error.Nonsense;
        const key = r.all[from..r.at];
        r.at += 1;
        if (r.at == r.all.len or r.all[r.at] != '"') return .{ .key = key, .value = r.word() };
        r.at += 1;
        return .{ .key = key, .value = try r.quoted() };
    }
    /// In place: what is meant is never longer than how it is written.
    fn quoted(r: *Rest) Error![]const u8 {
        const from = r.at;
        var to = from;
        while (r.at < r.all.len) : (r.at += 1) {
            var c = r.all[r.at];
            if (c == '"') {
                r.at += 1;
                return r.all[from..to];
            }
            if (c == '\\') {
                r.at += 1;
                if (r.at == r.all.len) return error.Nonsense;
                c = switch (r.all[r.at]) {
                    'n' => '\n',
                    '"', '\\' => |same| same,
                    'x' => hex: {
                        if (r.at + 2 >= r.all.len) return error.Nonsense;
                        r.at += 2;
                        const high = std.fmt.charToDigit(r.all[r.at - 1], 16) catch return error.Nonsense;
                        break :hex high << 4 | (std.fmt.charToDigit(r.all[r.at], 16) catch return error.Nonsense);
                    },
                    else => return error.Nonsense,
                };
            }
            r.all[to] = c;
            to += 1;
        }
        return error.Nonsense;
    }
};

const Trial = union(enum) {
    done,
    level: struct { value: f32 },
    device: struct {
        kind: enum { out, in },
        key: u64,
        name: Name,
        volume: u16 = 40,
        muted: bool = false,
        port: ?[]const u8,
    },
};

fn there(message: Trial, buf: []u8) ![]u8 {
    var w: Writer = .fixed(buf);
    try write(&w, message);
    const line = w.buffered();
    try std.testing.expectEqual('\n', line[line.len - 1]);
    // One message is one line, whatever is in it.
    try std.testing.expectEqual(line.len - 1, std.mem.findScalar(u8, line, '\n').?);
    return line[0 .. line.len - 1];
}

test "a message is a line, and the line that message" {
    const t = std.testing;
    var buf: [2000]u8 = undefined;
    const line = try there(.{ .device = .{ .kind = .out, .key = std.math.maxInt(u64), .name = .of("Built-in \"Audio\"\n"), .volume = 80, .muted = true, .port = null } }, &buf);
    try t.expectEqualStrings("device kind=out key=18446744073709551615 name=\"Built-in \\\"Audio\\\"\\n\" volume=80 muted=yes", line);
    const d = (try read(Trial, line)).device;
    try t.expectEqualStrings("Built-in \"Audio\"\n", d.name.slice());
    try t.expect(d.kind == .out and d.key == std.math.maxInt(u64) and d.volume == 80 and d.muted and d.port == null);
    try t.expectEqualStrings("done", try there(.done, &buf));
    try t.expect(try read(Trial, try there(.done, &buf)) == .done);
    try t.expectEqual(0.25, (try read(Trial, try there(.{ .level = .{ .value = 0.25 } }, &buf))).level.value);
}

test "every letter arrives as it was sent" {
    const t = std.testing;
    var all: [256]u8 = undefined;
    for (&all, 0..) |*c, i| c.* = @intCast(i);
    var buf: [2000]u8 = undefined;
    for ([_][]const u8{ "", " ", "=", "a=b c", "\\", "\"", "\\x41", "é ü 日本", &all }) |s| {
        const line = try there(.{ .device = .{ .kind = .in, .key = 1, .name = .{}, .port = s } }, &buf);
        try t.expectEqualSlices(u8, s, (try read(Trial, line)).device.port.?);
    }
}

test "what one side doesn't know it leaves out, and what is missing is as declared" {
    const t = std.testing;
    var a = "device key=3 colour=\"dark blue\" kind=in name=x since=9".*;
    const d = (try read(Trial, &a)).device;
    try t.expect(d.key == 3 and d.kind == .in and d.volume == 40 and !d.muted and d.port == null);
    var b = "battery level=3".*;
    try t.expectError(error.Unknown, read(Trial, &b));
    var c = "".*;
    try t.expectError(error.Unknown, read(Trial, &c));
    var e = "  done  ".*;
    try t.expect(try read(Trial, &e) == .done);
}

test "nonsense is refused" {
    for ([_][]const u8{
        "device kind=in name=x",               "device kind=up key=1 name=x",               "device kind=in key=-1 name=x",
        "device kind=in key=1 name=\"x",       "device kind=in key=1 name=\"x\\",           "device kind=in key=1 name=\"\\x4\"",
        "device kind=in key=1 name=\"\\q\"",   "device kind=in key=1 name=x volume=",       "device kind=in key=1 name=x volume=70000",
        "device kind=in key=1 name=x muted=1", "device kind=in key=1 name=x now muted=yes", "device kind",
        "level value=nan",                     "level value=inf",                           "level value=",
        "level",
    }) |s| {
        var buf: [200]u8 = undefined;
        @memcpy(buf[0..s.len], s);
        std.testing.expectError(error.Nonsense, read(Trial, buf[0..s.len])) catch |err| {
            std.debug.print("{s}\n", .{s});
            return err;
        };
    }
}

test "whatever comes, it is read or refused" {
    var random: std.Random.DefaultPrng = .init(7);
    const r = random.random();
    const good = "device kind=out key=5 name=\"a \\\"b\\\" \\x0a\" volume=80 muted=yes port=";
    var refused: usize = 0;
    for (0..20_000) |_| {
        var buf: [good.len]u8 = good.*;
        for (0..r.uintAtMost(usize, 4)) |_| buf[r.uintLessThan(usize, buf.len)] = r.int(u8);
        const line = buf[0..r.uintAtMost(usize, buf.len)];
        _ = read(Trial, line) catch {
            refused += 1;
        };
    }
    try std.testing.expect(refused > 5000 and refused < 20_000);
}

test "a long name is cut between two letters" {
    const t = std.testing;
    const S = Short(5);
    try t.expectEqualStrings("abcde", S.of("abcdef").slice());
    try t.expectEqualStrings("abcd", S.of("abcdé").slice());
    try t.expectEqualStrings("abé", S.of("abé日").slice());
    // Not letters at all: as much as there is room for.
    try t.expectEqual(5, S.of("\x80\x80\x80\x80\x80\x80\x80").len);
}
