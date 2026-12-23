//! `&amp;` and the like: the ones people write, and any character by its number.

const std = @import("std");

pub const Found = struct {
    /// How much of the source it takes.
    len: usize,
    bytes: [4]u8,
    n: u3,

    pub fn text(f: *const Found) []const u8 {
        return f.bytes[0..f.n];
    }
};

const names = std.StaticStringMap(u21).initComptime(.{
    .{ "amp", '&' },      .{ "lt", '<' },        .{ "gt", '>' },        .{ "quot", '"' },     .{ "apos", '\'' },
    .{ "nbsp", 0xa0 },    .{ "copy", 0xa9 },     .{ "reg", 0xae },      .{ "trade", 0x2122 }, .{ "deg", 0xb0 },
    .{ "plusmn", 0xb1 },  .{ "middot", 0xb7 },   .{ "frac12", 0xbd },   .{ "frac14", 0xbc },  .{ "frac34", 0xbe },
    .{ "times", 0xd7 },   .{ "divide", 0xf7 },   .{ "sect", 0xa7 },     .{ "para", 0xb6 },    .{ "euro", 0x20ac },
    .{ "pound", 0xa3 },   .{ "yen", 0xa5 },      .{ "cent", 0xa2 },     .{ "laquo", 0xab },   .{ "raquo", 0xbb },
    .{ "ndash", 0x2013 }, .{ "mdash", 0x2014 },  .{ "lsquo", 0x2018 },  .{ "rsquo", 0x2019 }, .{ "sbquo", 0x201a },
    .{ "ldquo", 0x201c }, .{ "rdquo", 0x201d },  .{ "bdquo", 0x201e },  .{ "bull", 0x2022 },  .{ "hellip", 0x2026 },
    .{ "larr", 0x2190 },  .{ "uarr", 0x2191 },   .{ "rarr", 0x2192 },   .{ "darr", 0x2193 },  .{ "harr", 0x2194 },
    .{ "ne", 0x2260 },    .{ "le", 0x2264 },     .{ "ge", 0x2265 },     .{ "asymp", 0x2248 }, .{ "infin", 0x221e },
    .{ "minus", 0x2212 }, .{ "check", 0x2713 },  .{ "hearts", 0x2665 }, .{ "shy", 0xad },     .{ "ensp", 0x2002 },
    .{ "emsp", 0x2003 },  .{ "thinsp", 0x2009 }, .{ "auml", 0xe4 },     .{ "ouml", 0xf6 },    .{ "uuml", 0xfc },
    .{ "Auml", 0xc4 },    .{ "Ouml", 0xd6 },     .{ "Uuml", 0xdc },     .{ "szlig", 0xdf },   .{ "eacute", 0xe9 },
    .{ "egrave", 0xe8 },  .{ "agrave", 0xe0 },   .{ "aacute", 0xe1 },   .{ "ccedil", 0xe7 },  .{ "ntilde", 0xf1 },
});

/// The one that starts at `s[0]`, a `&`.
pub fn at(s: []const u8) ?Found {
    const end = std.mem.findScalar(u8, s[0..@min(s.len, 12)], ';') orelse return null;
    const name = s[1..end];
    if (name.len < 2) return null;
    const c: u21 = if (name[0] != '#') names.get(name) orelse return null else c: {
        const hex = name[1] == 'x' or name[1] == 'X';
        const digits = if (hex) name[2..] else name[1..];
        if (digits.len == 0 or digits.len > @as(usize, if (hex) 6 else 7)) return null;
        for (digits) |d| if (!(if (hex) std.ascii.isHex(d) else std.ascii.isDigit(d))) return null;
        const n = std.fmt.parseInt(u32, digits, if (hex) 16 else 10) catch return null;
        // No control characters into the text; those and what is no character at all are U+FFFD.
        break :c if (n < 0x20 or (n >= 0x7f and n < 0xa0) or n > 0x10ffff) 0xfffd else @intCast(n);
    };
    var f: Found = .{ .len = end + 1, .bytes = undefined, .n = 0 };
    f.n = std.unicode.utf8Encode(c, &f.bytes) catch n: {
        f.bytes[0..3].* = "\u{fffd}".*;
        break :n 3;
    };
    return f;
}

test "names, numbers, and what is neither" {
    try std.testing.expectEqualStrings("&", at("&amp; b").?.text());
    try std.testing.expectEqualStrings("\u{e9}", at("&#233;").?.text());
    try std.testing.expectEqualStrings("\u{1F332}", at("&#x1F332;").?.text());
    try std.testing.expectEqualStrings("\u{fffd}", at("&#0;").?.text());
    try std.testing.expectEqualStrings("\u{fffd}", at("&#xD800;").?.text());
    for ([_][]const u8{ "&", "&;", "& b;", "&nothing;", "&#;", "&#x;", "&#xzz;", "&amp", "&#99999999;" }) |s| try std.testing.expect(at(s) == null);
}
