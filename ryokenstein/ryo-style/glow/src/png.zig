//! Reads the pictures that apps bring as their icons: every kind of PNG there is. zui's own reader is for
//! the ones zui writes; about one in five of the app icons on a PC has a palette instead of plain colours.

const std = @import("std");
const flate = std.compress.flate;

pub const Picture = struct {
    width: u32,
    height: u32,
    /// Straight alpha, the top row first.
    rgba: []u8,

    pub fn deinit(p: *Picture, gpa: std.mem.Allocator) void {
        gpa.free(p.rgba);
        p.* = undefined;
    }
};

pub const Error = error{ Corrupt, TooLarge, OutOfMemory };

const signature = "\x89PNG\r\n\x1a\n";
const largest = 4096;

const Head = struct {
    w: u32,
    h: u32,
    bits: u8,
    kind: enum(u8) { gray = 0, rgb = 2, palette = 3, gray_alpha = 4, rgba = 6 },
    woven: bool,

    fn read(b: []const u8, side: u32) Error!Head {
        if (b.len != 13 or b[10] != 0 or b[11] != 0 or b[12] > 1) return error.Corrupt;
        const w = std.mem.readInt(u32, b[0..4], .big);
        const h = std.mem.readInt(u32, b[4..8], .big);
        if (w == 0 or h == 0) return error.Corrupt;
        if (w > side or h > side) return error.TooLarge;
        const r: Head = .{ .w = w, .h = h, .bits = b[8], .woven = b[12] == 1, .kind = switch (b[9]) {
            0 => .gray,
            2 => .rgb,
            3 => .palette,
            4 => .gray_alpha,
            6 => .rgba,
            else => return error.Corrupt,
        } };
        const good = switch (r.bits) {
            8 => true,
            16 => r.kind != .palette,
            1, 2, 4 => r.kind == .gray or r.kind == .palette,
            else => false,
        };
        return if (good) r else error.Corrupt;
    }
    /// The bits of one pixel.
    fn deep(h: Head) usize {
        const each: usize = switch (h.kind) {
            .gray, .palette => 1,
            .gray_alpha => 2,
            .rgb => 3,
            .rgba => 4,
        };
        return each * h.bits;
    }
    fn stride(h: Head, w: usize) usize {
        return (w * h.deep() + 7) / 8;
    }
};

/// The part of a woven picture that comes in one go: where it starts, and its steps.
const Pass = struct { x: u32 = 0, y: u32 = 0, dx: u32 = 1, dy: u32 = 1 };
const whole = [1]Pass{.{}};
const weave = [7]Pass{
    .{ .dx = 8, .dy = 8 },
    .{ .x = 4, .dx = 8, .dy = 8 },
    .{ .y = 4, .dx = 4, .dy = 8 },
    .{ .x = 2, .dx = 4, .dy = 4 },
    .{ .y = 2, .dx = 2, .dy = 4 },
    .{ .x = 1, .dx = 2, .dy = 2 },
    .{ .y = 1, .dy = 2 },
};

/// How many there are from `from` up to `end`, in steps of `by`.
fn count(end: u32, from: u32, by: u32) usize {
    return if (end <= from) 0 else (end - from + by - 1) / by;
}

pub fn decode(gpa: std.mem.Allocator, data: []const u8) Error!Picture {
    return decodeUpTo(gpa, data, largest);
}

/// As `decode`, for a picture that may be larger: up to `side` in both directions.
pub fn decodeUpTo(gpa: std.mem.Allocator, data: []const u8, side: u32) Error!Picture {
    if (!std.mem.startsWith(u8, data, signature)) return error.Corrupt;
    var head: ?Head = null;
    // What a pixel's number stands for. A number beyond the palette is black.
    var palette: [256][4]u8 = @splat(.{ 0, 0, 0, 255 });
    // The one colour that is see-through, if the picture has one.
    var clear: ?[3]u16 = null;
    var idat: std.ArrayList(u8) = .empty;
    defer idat.deinit(gpa);

    var at: usize = signature.len;
    while (data.len - at >= 12) {
        const len = std.mem.readInt(u32, data[at..][0..4], .big);
        const kind = data[at + 4 ..][0..4];
        if (len > data.len - at - 12) return error.Corrupt;
        const body = data[at + 8 ..][0..len];
        at += 12 + len;
        const is = struct {
            fn is(a: *const [4]u8, b: *const [4]u8) bool {
                return std.mem.eql(u8, a, b);
            }
        }.is;
        if (is(kind, "IHDR")) {
            if (head != null) return error.Corrupt;
            head = try .read(body, side);
        } else if (is(kind, "PLTE")) {
            if (body.len % 3 != 0 or body.len > 768) return error.Corrupt;
            for (0..body.len / 3) |i| palette[i][0..3].* = body[i * 3 ..][0..3].*;
        } else if (is(kind, "tRNS")) {
            const h = head orelse return error.Corrupt;
            switch (h.kind) {
                .palette => for (body[0..@min(256, body.len)], 0..) |a, i| {
                    palette[i][3] = a;
                },
                .gray => if (body.len >= 2) {
                    clear = @splat(std.mem.readInt(u16, body[0..2], .big));
                },
                .rgb => if (body.len >= 6) {
                    clear = .{ std.mem.readInt(u16, body[0..2], .big), std.mem.readInt(u16, body[2..4], .big), std.mem.readInt(u16, body[4..6], .big) };
                },
                else => {},
            }
        } else if (is(kind, "IDAT")) {
            try idat.appendSlice(gpa, body);
        } else if (is(kind, "IEND")) break;
    }
    const h = head orelse return error.Corrupt;

    const passes: []const Pass = if (h.woven) &weave else &whole;
    var bytes: usize = 0;
    for (passes) |p| {
        const w = count(h.w, p.x, p.dx);
        if (w > 0) bytes += (h.stride(w) + 1) * count(h.h, p.y, p.dy);
    }
    const raw = try gpa.alloc(u8, bytes);
    defer gpa.free(raw);
    const window = try gpa.alloc(u8, flate.max_window_len);
    defer gpa.free(window);
    var in: std.Io.Reader = .fixed(idat.items);
    var d: flate.Decompress = .init(&in, .zlib, window);
    d.reader.readSliceAll(raw) catch return error.Corrupt;

    const rgba = try gpa.alloc(u8, @as(usize, h.w) * h.h * 4);
    errdefer gpa.free(rgba);
    const nothing = try gpa.alloc(u8, h.stride(h.w));
    defer gpa.free(nothing);
    @memset(nothing, 0);

    const back = @max(1, h.deep() / 8);
    var rest = raw;
    for (passes) |p| {
        const w = count(h.w, p.x, p.dx);
        if (w == 0) continue;
        const stride = h.stride(w);
        var above: []const u8 = nothing[0..stride];
        for (0..count(h.h, p.y, p.dy)) |j| {
            const row = rest[1 .. stride + 1];
            try unfilter(rest[0], row, above, back);
            above = row;
            rest = rest[stride + 1 ..];
            const y = p.y + j * p.dy;
            for (0..w) |i| rgba[(y * h.w + p.x + i * p.dx) * 4 ..][0..4].* = pixel(h, row, i, &palette, clear);
        }
    }
    return .{ .width = h.w, .height = h.h, .rgba = rgba };
}

fn unfilter(kind: u8, row: []u8, above: []const u8, back: usize) Error!void {
    if (kind > 4) return error.Corrupt;
    for (row, above, 0..) |*v, up, i| {
        const a: u8 = if (i >= back) row[i - back] else 0;
        const c: u8 = if (i >= back) above[i - back] else 0;
        v.* +%= switch (kind) {
            0 => 0,
            1 => a,
            2 => up,
            3 => @intCast((@as(u16, a) + up) / 2),
            else => nearest(a, up, c),
        };
    }
}

/// Of the three neighbours the one nearest to a + b - c.
fn nearest(a: u8, b: u8, c: u8) u8 {
    const p = @as(i16, a) + b - c;
    const pa = @abs(p - a);
    const pb = @abs(p - b);
    const pc = @abs(p - c);
    return if (pa <= pb and pa <= pc) a else if (pb <= pc) b else c;
}

fn pixel(h: Head, row: []const u8, i: usize, palette: *const [256][4]u8, clear: ?[3]u16) [4]u8 {
    if (h.kind == .palette) return palette[part(h, row, i)];
    const each = h.deep() / h.bits;
    var v: [4]u16 = undefined;
    for (v[0..each], 0..) |*o, n| o.* = part(h, row, i * each + n);
    const color: [3]u16 = if (each >= 3) v[0..3].* else @splat(v[0]);
    var out: [4]u8 = undefined;
    for (out[0..3], color) |*o, c| o.* = eight(c, h.bits);
    out[3] = switch (h.kind) {
        .gray_alpha, .rgba => eight(v[each - 1], h.bits),
        else => if (clear != null and std.mem.eql(u16, &clear.?, &color)) 0 else 255,
    };
    return out;
}

/// The `n`th number in a row.
fn part(h: Head, row: []const u8, n: usize) u16 {
    return switch (h.bits) {
        16 => std.mem.readInt(u16, row[n * 2 ..][0..2], .big),
        8 => row[n],
        else => {
            const each = 8 / @as(usize, h.bits);
            const down: u3 = @intCast((each - 1 - n % each) * h.bits);
            return (row[n / each] >> down) & ((@as(u8, 1) << @intCast(h.bits)) - 1);
        },
    };
}

fn eight(v: u16, bits: u8) u8 {
    return switch (bits) {
        16 => @intCast(v >> 8),
        8 => @intCast(v),
        4 => @intCast(v * 17),
        2 => @intCast(v * 85),
        else => @intCast(v * 255),
    };
}

/// Small ones of every kind, made by a script, and the CRC of what they show. Pillow reads them the same, except
/// see-through grey and 16 bit ones, where it goes ways of its own.
const samples = [_]struct { []const u8, []const u8, u32 }{
    .{ "1 bits, kind 0", "iVBORw0KGgoAAAANSUhEUgAAAAkAAAAKAQAAAABOfkkTAAAAFElEQVR42mNYxMBoeJ7pfgNzZwVLXwNDewKJXPwAAAATSURBVAPj1NdMKxuYN0iyTJUBAJwjCk9nd3BAAAAAAElFTkSuQmCC", 0x3f7ebdaa },
    .{ "1 bits, kind 0, woven", "iVBORw0KGgoAAAANSUhEUgAAAAkAAAAKAQAAAAE5eXmFAAAAFElEQVR42mNwYGxgaABhIHmAqYFBgjGCIVNl6ZwAAAAeSURBVICRgekB8wQWBYZ9DIxznjB1NDBf5WVJ2QoA6z0LrNNkg+MAAAAASUVORK5CYII=", 0x31f6cbc1 },
    .{ "1 bits, kind 0, see-through", "iVBORw0KGgoAAAANSUhEUgAAAAkAAAAKAQAAAABOfkkTAAAAAnRSTlMAAHaTzTgAAAAUSURBVHjaY1jEwHhuE5NwA7ONFst6VQam75YrswAAABJJREFUBsbGeqZVDczKKixnPAB5UggLmTBd8gAAAABJRU5ErkJggg==", 0x0d93f49d },
    .{ "1 bits, kind 0, woven, see-through", "iVBORw0KGgoAAAANSUhEUgAAAAkAAAAKAQAAAAE5eXmFAAAAAnRSTlMAAHaTzTgAAAAUSURBVHjaYzjA6MDAwNjAAASMDkwHGH4wHapAeQAAACBJREFUajAoMAowHWDuYGFgMGdgVIlhkmRgTq1nOc4AAKmEB66FUlBIAAAAAElFTkSuQmCC", 0xb2d7936f },
    .{ "2 bits, kind 0", "iVBORw0KGgoAAAANSUhEUgAAAAkAAAAKAgAAAAAJ3jPDAAAAFElEQVR42mNo6WlgfJK0i6lMvYE5uvcviyXltbIAAAAdSURBVHvsbIY4gQbGC2JSTGxPGpjVt/Gx2OyTAQAjIA0/9pp48QAAAABJRU5ErkJggg==", 0x4d2ac590 },
    .{ "2 bits, kind 0, woven", "iVBORw0KGgoAAAANSUhEUgAAAAkAAAAKAgAAAAF+2QNVAAAAFElEQVR42mMQYHzAcICxgeELwwNGBiYDhk0JLf4AAAApSURBVAMNjJHpDE6MgUw7mZVZVjDI3WRgtHn0iEl5AwMz5/dmlmlsOgBzuQ57zV0B/gAAAABJRU5ErkJggg==", 0xa63fe7e7 },
    .{ "2 bits, kind 0, see-through", "iVBORw0KGgoAAAANSUhEUgAAAAkAAAAKAgAAAAAJ3jPDAAAAAnRSTlMAAQGU/a4AAAAUSURBVHjaY8jsPMD40c+RqcuTgbmkbzWLdkr/jQAAAB1JREFU4w45BtWdDYxnnQyZnuQ7MAff7mRZ1hsIABpQDkqs6e3oAAAAAElFTkSuQmCC", 0xba88de8a },
    .{ "2 bits, kind 0, woven, see-through", "iVBORw0KGgoAAAANSUhEUgAAAAkAAAAKAgAAAAF+2QNVAAAAAnRSTlMAA++anIIAAAAUSURBVHjaY3jAKMDAwNjAUMOQwHiAyYDhnrLJ3wAAAClJREFUnQOj4HqGEMZOplXMjCzdDJn2Dozq15mYVoUyMM/yP8JitowBADqGDMipy3yMAAAAAElFTkSuQmCC", 0x3208ee94 },
    .{ "4 bits, kind 0", "iVBORw0KGgoAAAANSUhEUgAAAAkAAAAKBAAAAACGnsZjAAAAFElEQVR42gE8AMP/AIfbfxrQAbykMt3xAtPNZ1gAAAAzSURBVNoe5iSQAwyTWm6IBK3UAQ1AADJaZeGQAcvjpa9+AmAlGbdQAwx8Da8TBM/hA1cf/0AXl4vIUN4AAAAASUVORK5CYII=", 0x881f381c },
    .{ "4 bits, kind 0, woven", "iVBORw0KGgoAAAANSUhEUgAAAAkAAAAKBAAAAAHxmfb1AAAAFElEQVR42gFGALn/ACoB6gAgAXAAJ/AAiyO0NfYAAAA9SURBVAHCApcAPo/wAd6f8wAWqAH82AJp/QPDawSC+AAYqJAgcAFQROY0AgJVP654gAPnEiswBATz7+xuT2yxGjQ44AxbAAAAAElFTkSuQmCC", 0x318acfd4 },
    .{ "4 bits, kind 0, see-through", "iVBORw0KGgoAAAANSUhEUgAAAAkAAAAKBAAAAACGnsZjAAAAAnRSTlMAAHaTzTgAAAAUSURBVHjaATwAw/8AD36xlzABFkxTMxgCSOkP2AAAADNJREFUJf8FWWADZO8gPgYEpfmS4QsAQlyNmdABGaQT5goCrVCNfAADW++pM5oE9/eUvRBWxxY40uXt/wAAAABJRU5ErkJggg==", 0x4553dc3c },
    .{ "4 bits, kind 0, woven, see-through", "iVBORw0KGgoAAAANSUhEUgAAAAkAAAAKBAAAAAHxmfb1AAAAAnRSTlMAA++anIIAAAAUSURBVHjaAUYAuf8AwQE7AEABkAB+AABvyGnYxwAAAD1JREFUAcUCggAVtGABK5NSAPkaAcxrAg+pA+CLBCIFAMJXxvVgARGSK8/zAu3bF1+gA8NCWbToBEMGyKvR7MIZEZgfY30AAAAASUVORK5CYII=", 0xb59169c8 },
    .{ "8 bits, kind 0", "iVBORw0KGgoAAAANSUhEUgAAAAkAAAAKCAAAAABDbitiAAAAFElEQVR42gFkAJv/AIZ5o74SZV3OUgGOGSScF84AAABbSURBVBmWMbPeoC8Cp9oJaACGpJLRA4+UaaXciy0RAgT31y9g8nxG+OUAGEP6dBcLGwG1AZubgLxhx6okUwJYG46VqbKiyWUD0T1mHYT0MnF7BDXKdhYa7Rx8GmXZKjhWyO+WAAAAAElFTkSuQmCC", 0x7ed9a07f },
    .{ "8 bits, kind 0, woven", "iVBORw0KGgoAAAANSUhEUgAAAAkAAAAKCAAAAAE0aRv0AAAAFElEQVR42gFuAJH/AFHUARUhAGQBugAreMkeXEEAAABlSURBVGIANdMBVvsCwdAA7udzhRMBd/W7I8MAHQZIZgEpMNxBAt4sMjEDmjfAkQSF/0W0AFmeIJkY9APA3wE/bNuUbleoENgCiP30qGgSfHZwA9bG+iZ4cgcHzARF6/+J2AMbZ2HlLiyDUSGYbQAAAABJRU5ErkJggg==", 0x628fb619 },
    .{ "8 bits, kind 0, see-through", "iVBORw0KGgoAAAANSUhEUgAAAAkAAAAKCAAAAABDbitiAAAAAnRSTlMA32D/An0AAAAUSURBVHjaAWQAm/8AM0MyaJajrNiFAQqpLb8XKgAAAFtJREFU0A2IpOhPoAIFIIxPGvVMJdsDJxMGRHgP6Ma+BIRJnRxelrRqzACRbXb/VDgp+zUBpw96nf1irDSyAsLlVg6Nlp/fggPdXAuOk9HITUoEcsTKawbUDJsSJ7wrB+gZeN0AAAAASUVORK5CYII=", 0x41f8fb3e },
    .{ "8 bits, kind 0, woven, see-through", "iVBORw0KGgoAAAANSUhEUgAAAAkAAAAKCAAAAAE0aRv0AAAAAnRSTlMAzORBQ6MAAAAUSURBVHjaAW4Akf8AT2ABZkkAsgFoAEh8CMJZ4QAAAGVJREFUdQB+eAHPCAJkMQCYjDePxgHMtHcTUwBPp1KnAd6G0jMCpZ6mDAMPrw8iBGIRCuwAhDRUNGTETUuaAe0k9cYTkiZWHgJvLuIRwRSb6XEDeZJRKGm2XsTdBCvkgpeSdjZmZRhxKLI7qs6mAAAAAElFTkSuQmCC", 0xae9b7109 },
    .{ "16 bits, kind 0", "iVBORw0KGgoAAAANSUhEUgAAAAkAAAAKEAAAAAAT/vchAAAAFElEQVR42gG+AEH/AIx4w4DMox99BtAmfokWrCwAAAC1SURBVNZQ11G0SQGHwrAuO/gpezKoowpYmiTrgPICzXsLQ7Fex4QjKgOfgjTIM2cOA8WM/kbkmJ/XxVzhVCn7Irq4OQTrgMkCtnsL0Y5ZQkrGJNocIzAA9Yf4R9tjK7y5kE41mzjFLR03ASupe5aho2nVV/X+NGaEuXlyJgJVWo26AjLH6Fhj4odG/SpO1MIDjhHVc9/DRqLq+1fwltbLHZcMBG3SAalZIj5D31lKcqv1jyghXzWrWdCpBUjyAAAAAElFTkSuQmCC", 0xe8163d28 },
    .{ "16 bits, kind 0, woven", "iVBORw0KGgoAAAANSUhEUgAAAAkAAAAKEAAAAAFk+ce3AAAAFElEQVR42gHIADf/APf/UhoBHssVGgB+PZ798coAAAC/SURBVAFszADy9q8UlAsASfFUSAGRfO9SArrOaqEAXGwOmxd8MB34JwE8YSYVN72To6BjAO8m+5X/EANhAbiDUgOfq060ArNh1EsvEiMZA3T537yEAufaBBcdahTqtkW5AKQw75j+xpf47ni/+toE1m8mmgFJ+shgXONni2wxbWSDAIsc80cCTPqkf4+N+u1q5N6+gC2tvE5AA4VpV5RCZ8xxlrii2r5lIsRFGwSN8Pl8C2aaqtNduU+LJz1fkba3+lu/OieCYgAAAABJRU5ErkJggg==", 0xbb2ccaff },
    .{ "16 bits, kind 0, see-through", "iVBORw0KGgoAAAANSUhEUgAAAAkAAAAKEAAAAAAT/vchAAAAAnRSTlMtIG3Xtx8AAAAUSURBVHjaAb4AQf8AmqVem9f0EYijDwpw66wH8wAAALVJREFU3IEb9v7bARQpKLCbvfiYFWk+0+XSv/uJSwLfRJdPXalbRw0sSkVGeEG8ix0DiTyaeSLJ+cDgTNFr/Z7NWCRgBIuV75hqwnkoqreiMo/QOlON/AD/BuvRghIa9hBeBdYfAAeKKMsBxyTYHwC8tf6lAyWbg1QbQiRvAilltvirMufDwP01YDQQOAPl3wNvi+28QLoj2uh3rmYwfDjV56gEtzFQbKMPQtkGBKGSt2DgD6oBw8ZY9LzBEHgAAAAASUVORK5CYII=", 0x43928b8b },
    .{ "16 bits, kind 0, woven, see-through", "iVBORw0KGgoAAAANSUhEUgAAAAkAAAAKEAAAAAFk+ce3AAAAAnRSTlN3OtDh+7sAAAAUSURBVHjaAcgAN/8AANxIBQETY/5vANhR2UfhOQAAAL9JREFUAcGjAGDYXIPOEwCGrRWnAWJ2V04CBHJVUwCecsp+acUEzOtgAU/zwJiAGKGIOJwApJ+JOlCHk7kBHXjRxpQuQ68CT25B9RL08qUDazxIKGgMsY0EDM2sDSBN8JQAS0OMNf/8sZYrjfgyw3NmnnfTASznielrQVcpVKW5AyB3UKpzWAIgY8lL9sSFU/SjsnMa8vlEwn4D0tmyzkRZz4czs6mDbUpbfEycBMVCfWMPUieaPJsMrUqpVakggBrfV+Jtsca8AAAAAElFTkSuQmCC", 0x35fc2e84 },
    .{ "1 bits, kind 3", "iVBORw0KGgoAAAANSUhEUgAAAAkAAAAKAQMAAABcy+b9AAAABlBMVEX0kj2DZ7pgmLTnAAAAFElEQVR42mPWes3C3sAgzMD4u5XJs4GZ4+wXQkMAAAASSURBVDXLgWkMog2MfZ+YtBoAf0AJFReWIUoAAAAASUVORK5CYII=", 0x01101ee5 },
    .{ "1 bits, kind 3, woven", "iVBORw0KGgoAAAANSUhEUgAAAAkAAAAKAQMAAAErzNZrAAAABlBMVEVjhQnteuNi4NUeAAAAFElEQVR42mNuYGFgZgDiBGYHlgMMDcwHWEvxGHQAAAAfSURBVBKYNwBZDIwTmDYw+95i2dLAUNnAeNqUyZEBANZUCvmcMw8NAAAAAElFTkSuQmCC", 0x40102168 },
    .{ "1 bits, kind 3, see-through", "iVBORw0KGgoAAAANSUhEUgAAAAkAAAAKAQMAAABcy+b9AAAABlBMVEVxxWe765vxQb6gAAAAAXRSTlP0+jbuYwAAABRJREFUeNpjdo1jca5gOMvA+F6QaTcDM083NGHIAAAAEklEQVQAi/YXBtUGRtHXTCkNAHMIB/8d7WsoAAAAAElFTkSuQmCC", 0x09b20308 },
    .{ "1 bits, kind 3, woven, see-through", "iVBORw0KGgoAAAANSUhEUgAAAAkAAAAKAQMAAAErzNZrAAAABlBMVEXcx+23FLMDbBVDAAAAAXRSTlPnfoivvQAAABRJREFUeNpjPsBygLmBhYHZgZmBpYGBgVkDOeEsAAAAIklEQVSA5QXzBBYGBgPGD0wHmP0jWabMZYhmYNzrzHSpAQDZ2QrijbcniQAAAABJRU5ErkJggg==", 0x25bb5d42 },
    .{ "2 bits, kind 3", "iVBORw0KGgoAAAANSUhEUgAAAAkAAAAKAgMAAAAba5wtAAAADFBMVEUWUVihA+mb1oH9InxJu+/JAAAAFElEQVR42mNmeX2K5Xe7A0OntgPj9NX7mCoI1goAAAAdSURBVLRfMTBvK9vKYllwgOFQlAOjQn0i0x81BwA0XA6h57zmOAAAAABJRU5ErkJggg==", 0x2d55e81b },
    .{ "2 bits, kind 3, woven", "iVBORw0KGgoAAAANSUhEUgAAAAkAAAAKAgMAAAFsbKy7AAAADFBMVEUtc5NAzJC2zu1DjVorlJ+ZAAAAFElEQVR42mM+wCLAfIDFgXkGkDzA4MBskzzbwjQAAAAoSURBVMSyeiZzLosZgyhjKdMO5mi5aBYZn0iG2swDjM8zDZhWhjAAAF5RDduWMHnSAAAAAElFTkSuQmCC", 0x0d71f0ee },
    .{ "2 bits, kind 3, see-through", "iVBORw0KGgoAAAANSUhEUgAAAAkAAAAKAgMAAAAba5wtAAAADFBMVEU82VZP7M9pOpQGuPkRa+VEAAAAAnRSTlNpFjZ4qIcAAAAUSURBVHjaY9ZWSmV5m5HLUFbkwFjNXsc03FEvGgAAAB1JREFUVewA8wU2RhbXrXkMkVIHGCVTDjPJSjgAAOsQC0Me6bssAAAAAElFTkSuQmCC", 0xf235ee6f },
    .{ "2 bits, kind 3, woven, see-through", "iVBORw0KGgoAAAANSUhEUgAAAAkAAAAKAgMAAAFsbKy7AAAADFBMVEXXrSDgBFpUwZcC4rJ4/uO1AAAAAnRSTlNk8Mq/kYcAAAAUSURBVHjaATQAy/8DEARAAwAEAANUA7AEOJRwWQAAACtJREFUcADwA8tbBJWgA5gESwA5AZMC4AO+MbgEpMcAACtpgAF/4t8C4XfATtsQUFAT3YAAAAAASUVORK5CYII=", 0xa6afb61e },
    .{ "4 bits, kind 3", "iVBORw0KGgoAAAANSUhEUgAAAAkAAAAKBAMAAACUK2mNAAAAMFBMVEWnORF8grVi5ArhOgr5OCWEXkyUwkmAieMHDK9N+fcQEiZdyPNR5cl1Jriobp9DFmyhpYk0AAAAFElEQVR42gE8AMP/AyrY1vuQBHPS/X/AAFi0KVYAAAAzSURBVH4kvbfgAchvH+FJAm5YKDygA7c0gpnKBJ21jdvAALEG6TTQASYVIEXgAhGAlhMwYeoaETmF2EcAAAAASUVORK5CYII=", 0x66f5760f },
    .{ "4 bits, kind 3, woven", "iVBORw0KGgoAAAANSUhEUgAAAAkAAAAKBAMAAAHjLFkbAAAAMFBMVEXlZpAyZHsdQhgoJa5FAmCKB6UObKSnDfjPrFkd1Bcsq/3Mg+0GDaKgHNSoUC8JT2sLT7I/AAAAFElEQVR42gFGALn/A1AEaAPgBEADm1MD63toTHsAAAA9SURBVATPALoDTAX7BMC5ewO6bQTO/ACnwQHupAL/YwOvULTe0ASHnbKT4ACvt3tEYAGZ8Zz/awLnzko8MOQFHyUW4tnZAAAAAElFTkSuQmCC", 0x43d7964e },
    .{ "4 bits, kind 3, see-through", "iVBORw0KGgoAAAANSUhEUgAAAAkAAAAKBAMAAACUK2mNAAAAMFBMVEVsGmu4F+Bd3keYDDlNBESaTbQxVu3LLtSty6sQeGcHE0V23DUKGKIhOD35RdsBW3KAE49zAAAACHRSTlNLObX+J7Jucv2i66EAAAAUSURBVHjaATwAw/8DQpp+3UsETV7PbogA3d1P5gAAADNJREFUgPO0fCABBC00JrUCUdoZa3ADpP6PhmcE4xLZlMAACNd7atABiW1pJQwCCaqY1lDSwhf+hdi0dwAAAABJRU5ErkJggg==", 0x44183f98 },
    .{ "4 bits, kind 3, woven, see-through", "iVBORw0KGgoAAAANSUhEUgAAAAkAAAAKBAMAAAHjLFkbAAAAMFBMVEWa5y2MypTkOeb0WUwDQrv6eb2uw4EJZgCEHVucjKWCe4fgLvwtZ0HYlL4W4sC7FZdYL3p6AAAACHRSTlPQ3IO0esVCYlLvvI4AAAAUSURBVHjaAUYAuf8DJgRVA4AE0ANhcANSgfLSTQAAAD1JREFUBNgASgOoidIEgADIA4BBBFzQADHOAcquApSkAx2qrhmBBK8I/W7gAOD/rHywAb+1tzpLAhRgYdYAPngaTu1WtpMAAAAASUVORK5CYII=", 0x81235f64 },
    .{ "8 bits, kind 3", "iVBORw0KGgoAAAANSUhEUgAAAAkAAAAKCAMAAABR24SMAAADAFBMVEUi0aUSjHDglWZr6M/jaGgdXN4/GUYk/lwHVP9xlmxRSmkz7jBnLhnUcoPi2U8dRBVR5JZ3o06ehKZtTXbIEKfCT5VyL2XtTF7cqs06E7Q+ayWU+rIJ/i9m+I+bLWdH8Ip0mRAzALBjTZkZWKqz5vZ+qLpbOJgj6DA5UsnsEhEUMdND1LQnv1O4Vi6pAvWbTIUwNno7Tv6KPKbvfVMVg7tlkc5oQXp6MAc2G/prdSxXTocP2ck4lT0rb3d8H30lrDIVblmbryvsXQWi0tAQLX1LVU2wR2hlcKkiAfUT/qgjIGUZu9IvslP8/kWEmxvuVN7FmTsigXZ6Zep5/BnIyq/Czyx0rdqcApn6CDjz1tKZ6kqrbSq1ye4Qlastil/i0Hs9bhXAXseKqk25VXKzyZ3/o2BTyAQAWTV96IC0M8BFgdUmqeOIl7mcwB7//LoJHTzB5Z9N6hGm90YDiklgF8hYj3uVDdfQK8L8uI6lUv0YsUdmH1OdV58bmMS4X4ue82Wk4M43hbnJo8XxiDlo5tFRoRZNjvDSJ4zIucqTPoTmBhWctbiHfCMx0zidVFo8zsmuzMj/rLNfSdOTRG2tIdMiAXjdzm2MQ01xej+QEcOTQ8SMIottcp4wuCi4CyQ+pm8B6kfkjB7kEBTvOPdylq6pdW9qkA9yWA6J2b8gjC05zMfRcxy+qIAk9ETc6OhhrmE5zlSQYycI4GVkh2eXCwggtWnVBoe1U6G1nDUWWbXXD+g0rzZOuvH4Kqyj80E3gMdrtYAKYo7fxFLfREYGOG3CDgQs7RZoJKWt7PhpA3xotcM1MkBm4enhIhvwVsx68PFIPP7DIHp1AshyE3wwZgAT7hjNe3AW04YVTu8J9TUxX0lTpTbDASQPKycblOrLA2oMX+pqPmrbOCy0MCx6My28jJqel0v8q2IDKCYWOm3F6dBrKAseD0XcHFyW4oJEgZmyDqbDMFPiU/KmjH8G0wqudraoAHqvKFI1EqDZrLsgPupSbBt90C1sb5MGhdw8WuA6qpiHAAAAFElEQVR42gFkAJv/A77BWHTQFtBQaAQW3qegwyAAAABbSURBVA/PyADzEh4AWiHhy/tFBHZmAc1HghMdJVHyQwJa855VZ4Os7vUDmJ6HSMZ2PTBMBABq54pFthNWIACCmMrXGp2bf8IB36QZy9zXUFUuAhvFH0cjz7DhF3GKK3CR5DTwAAAAAElFTkSuQmCC", 0x5f7761d9 },
    .{ "8 bits, kind 3, woven", "iVBORw0KGgoAAAANSUhEUgAAAAkAAAAKCAMAAAEm3LQaAAADAFBMVEW7e/GGAxkywb14kA/x4Pk7OOv7L888+PVYdtrhHzxhIoi44/B6rR0kcfduwDge3Rx6V6FsMyr0h+/rQybnojJpj7giPfP2g1wFDPAQd/9HukrGpBW8XXQI6inmbxKS4Edim6BmIc0MVAa493ch9L/7bG5i8Gee6YpzpBDQWq/TC79SegBPhOjzxUaFez2M1UxGRaQdVXfYVSnn0YFyTYnQMBrfNQiUJJNZRtclwJk75Hz/vWLfJoHDXIJ50ruDJR3xbKcE4/OuXO6md9wtatHNRHe9uML9ukFxbog5EkXP1yfw6Kq2sN+hWfYJUsm9O5Vof2S9moJTIegXZQfTiw4jAlgrfwJYdVmHeQkMOiotZUzwqyWyo5XV9YSqHCqHU4cuIBqGQ6iu+0hgGk7YxZcIdZ8k8TAhTWHn73Yv8d5GBmJuN+p7hNipHQ91DHGUbOhiXmifhUNQH3PtrZ7LoZwcoS2WGaZ5TVl97A9lpD25858mNiPG3/cigXHmovTWvuShGjXpLI5EE0Ig7hGZI67fK0rJMBoQk0U2JKFT0FZ6WMbarbk/fOo7LoTF8nNek+7JZ0Jj+zatfg6C8EykoFiuYNYcAHawBYIUE6d0ooi7mr+0ycGROHQG0n0aV02dgabC351EeqwcsFijRxjprfDsba64fyAzPKcNDXS9JCL+GmXszZ/0wZ7wo7CftDYj9+TVBnRqarm5PxHs3QxD2y9elLYzcR1wu91QwifVZ6eaqF/7BUnBVF0IObkbHGoLbuxPbUlO4A/ZRYSNd9du7xsvAq5UeYJ2WXZZZzjsbovZGvoA4iwj1Eij61durNF9ZXRS0bbfm55Sb+QrSGKhP5de1fXh+PKN8WXxSlZ3JbTEI84ztdmrtMhN7gMV9LXN3ZhQAkq7zKdwrlDOXZI7RQ2l9eH9jLoKs6b0O6qCxoUIvcYiuQaNqpP9UsELJmJrHkdLn3RwHd+HPjZJLUzeYhT+xdgvW0CaEyscUj8TC6dWOe1SNlxlt2W4Pd6myNGB5Hd2K39BAAAAFElEQVR42gFuAJH/A1VBBGV/A64E0gPrmrnlIhMAAABlSURBVGMDyKoE3WUARrsDB7bs2GgEf17fIWUDkTdE7QSUARNeAK9pxjYBXO3okwL+dIyRA4QG/xG3N9oNEgTX618ZAjYxi00As6uOBWElLVCfAS1FrQJ2cIK5cwJS4nOheGvaLg88LyriPWF3XQAAAABJRU5ErkJggg==", 0x38c8a756 },
    .{ "8 bits, kind 3, see-through", "iVBORw0KGgoAAAANSUhEUgAAAAkAAAAKCAMAAABR24SMAAADAFBMVEVDtMB/hBHj9A0sKRFu7fAplK9eRT1fhaxUU3LycoCEH3FSmiDE42wy1fCgHsR27fZkhFI9os9VRvDw/Im8Mv6oU68wvMI5R/+QqcVboA6iaOo/kem9ufZlWbhgYZmWfSDXBWskaTx5OJIzYgCIGdosj6AE1LNcBmdbcjRrPoilxM8NItk4ikvbugsNG9rFUr67RLe9gkhTUE1MOD9RnjH+0+0HHXjYR3kCe7Z7L/TG26vzFXEZ53oTXGUjhSqpLa0o2J0l5H1PWJzdpjbbVBf+PlAdkRSrGDRhz1Z1a92E6C567wFyyzNl0CyTuqt/iKlxE83V3CNPKyQdYoYzw/qBYzL95ZUg8kBIIvffQQxeFyY5pHobcYmyV7vQjVLg4FsBQy7ceE+FOzrCL3EBThW1K5yi4mSfaPesQL+1cY5BC9bcXhaWjTzkv/N/wJSWzRCD96Rt57ec6LgsuGp33YK7CIsfrrjREN+cda6s8Tdf+TS9ZIr5FkOt1+CT10+gTl1QtI8ffakSWBva2WJNvz05i+HLggrIx1/CBb46pKpAEWBpCnaWMmZ7d/GkPhKmLus+eWzhn9W5B3Q7qcx72Hyqe8ETm4nw9e8GG8LsdFnwxlE1heEun+xsASIvLl68At3S6ZSyvFYz/Dq+lGtwxrerjJErvTq7p0aoOq1S1Qu4cc0BUmXkuM+Ed1jqVL8dDsBwpM0V/vFlWCJZX4RFV6CURPc4RIyemmZx4qNAuvzlVB42KRBLiCNaCwh14Szoel1noK0NQ6y+ISQLPRlRlY6ZLGjhjwIeknSdLvdJw+3A6WRwj4p+RJzKF3Iwb+G87LL4DbbNa1Gx/s9QTtle8Wtlf7Qwh42yPvaQwG+h3wCagkZAV5Uw3u/f32AzT9JYTKJx3saOTDNdYVLzYuH4Mghm4xM03m+cdFixvjX1IVCdToEzHhllf2krgoEshvpdgACZ7HK+fNM6cgQ6qDfn+wtza7MSoMbSyHKf1SXh3/OMW9DQbBlu7H08KLzcBAaE+VDz0js9AAAAgHRSTlNi8EOZ3mhJyQGXC8PipnasIkEYKJIWl5xTOy4imQy8W8rUPjztmfnjxDbedMJmpPXByY44FeWGZ07hx425TlfZTIt5PgjVKRHjm+EgNDfPmgnAukDyLQgNTXEpLmMkRpTV4YB7oBgx0ZwdOTPbIG6O/pRf3wqQ6aaZjCsw/a51vJpg1lQAAAAUSURBVHjaAWQAm/8D95FTKDIfjcXVBBrVN7YOtQAAAFtJREFUJuD5K1+sZwAYSP5ZxFACArkB1IxiD9lLXU8fAo0pqjH9rTQLkQPKy67lRvByZ5cEnE52MS3o5WNmAN7igynlvDES/AGZ1LRjCi+scbQCUDWsbq5a4b2NjtUtPAhqGvoAAAAASUVORK5CYII=", 0x40c2527f },
    .{ "8 bits, kind 3, woven, see-through", "iVBORw0KGgoAAAANSUhEUgAAAAkAAAAKCAMAAAEm3LQaAAADAFBMVEWBewwy7NYufuWSbR2+ED8K+ErMT+yIscxSYS6r3mOUphi+NBOqgoWM3OTm7O+iOFk6f0FrRWv8q2Cq5PYXWB1Z5CYi5w8J9tIs03ZGGdJ5rZz71ModBKUT3GdxqwYNMBzY+vy/MsGhBsSF0SH/wDX7Ms80/t0MO/CbF9eNAfJ+s+/BNJcaqZ14zA7c60r0mxeUB0ukHn0PVIZ5w3OmSDN+4MWxTuVZk70JivwaPlMAyyCnqCRPwkSbFD7rSfk9bk6ddQAbhDFd4KdCXqDJSuWNgF1Fvk18Cj5nnAOcpTKQ7lHiNi+yzVxSaiUDLs0qQH7oGtHmOw/LrmZ737HouUHFIpXWkJU8bd+m45Bg9pvCLTzmIOPag/2EyjR2UN1hA/bDr8A/K8hPndJBk6bk75P0R1iCCNMMjP6/bdoK79JkLy1xnsBn1L7o3bvHN3MjnTrk07PWV3raqIDFofzkE/9pG1EcsZgobnn/mOLRJxUhWGovwk6auSJIpttyPxYo+aYRzo6+5HeIX+9cUeixRMkhYZu5jHgzq8R2owYE49y+mv92cJhqs/S2wSoFD8ah/mrea/oS8G+n8QCElUbiaZH7XmWfy68LMZeyYktY05I7v0sxm4DTiuiRr4IGcal1pGXchq8MnpAGi0Zsuzu8rz1c2oAs5P+cuxWv14Zc8/+oRH2EMnh+fhFkeUL9s/+/HWJ22fNgF68VK4yyPPhMWTFMwECbb6vwKPWty2qwCvv6ZmU863IzrEw0YaK5KNI1FpjE7PGKr5oMYPpaKGiw2WAgKhZACPnggYwO0ooVikXsamt8Sw6KQ/nTuQHe1h01/xXPRfz7WUrOQ9eOiCt6O+u6Ml1uRggvqHagdD8Y1lwRL/T3bNCaaUnt8FUVsGqrPGvhNjyrSxiJA/zXG0Ko2tci3Xq5yEvahb6YLuEIpTrK/eVZPbsSegdNGpLupR14e+WC8OPGO3dfuzqy60oe2W4j4/JCMwTX0X8+deGvb6Yu4V2pIacJOIDSWa8R5T+kaVcbtkA/AAAAgHRSTlOcTIiCjeRPlobgbFRi40NtqljKnM7zyk+6GNmAWqppw4tFQbjraUZarIcB3V8jhS5sN5f/p3+Vj7EbOhYLVIQo3GJ7+q7oF5yDPMu2mDNlpZCMiyx3FivDs1/frYl+VJdbOFkPe7zzRdbvVBW+LAmiSQ0eXkGbljdQ0U+Xo1lE5UUrop0AAAAUSURBVHjaAW4Akf8DOl4EWd0DvwSqA2SaJFrvmQAAAGVJREFU4gOViQT9jQAqBgNZWIrzbQSSv/ABlAOiTDBNBBariUUAv87KxwHzrL/5AqfpbIcD3n8MJxEf5yVvBFcpleNAS4cAEQCs7hIpeyZYuIkBTx2IuIgb+ik2AnOCEjWMsecCJl8dKxt2tGnqAAAAAElFTkSuQmCC", 0xe3046791 },
    .{ "8 bits, kind 2", "iVBORw0KGgoAAAANSUhEUgAAAAkAAAAKCAIAAADpZ+PpAAAAFElEQVR42gEYAef+AlTkzlxAm8VFpXrOvSHpF0wAAAEPSURBVCyo6TA8gjFNqKTQCTIzXAOtEzuD6O7PdxlTiDJ+m8QOe5w7pEcsQFtmGLwETReJR5LpsbRII+CTlB4DY1xGOHNRX5i80wKFAPWOAnahm/kRut9A5kKpA/pMBKz0y74O/Bc/8AEnLcx9SrlBsV7+dc4W0istZGOKbZm6OpkR9z0C5KDA7qWC8XHktrlA7362p0HyPmWHpIDo+xkPAzNCvU9QwXQI4z8be5JHs1mRSEhfWE1U+DfUbQTu37VxPL3k7lJk+zr8sdHEvXoSrDoU4Q6gpt0A5nhbjK7ygNFlKwwdSuCvXtHSl9tiAS9DQYLiAVkCDWGh/GQ5fVufsG3w8I/MT/37a8d0/mhNdZrXiRIJxNyEAAAAAElFTkSuQmCC", 0x1b4229e3 },
    .{ "8 bits, kind 2, woven", "iVBORw0KGgoAAAANSUhEUgAAAAkAAAAKCAIAAAGeYNN/AAAAFElEQVR42gEiAd3+As3xUF/tkwPfxsB9prPQglAAAAEZSURBVBgCJXu9A4bp3QJ4ynFzWaYDZ6wCXjMx8fHBA6U77M883wSKDb3diAICEt1gsNOmhmcCEpkH1+C2A3EbgMM33ADOsgCfu8d72wKlwuXn/DVBKtNG2P4Du9/18RkUKTSD1U46BDBmmb+jd4RuAX9Z1ABMreruHpqauwBxQwoBPAKj5wbBNNtNN4LUAjBRqL5yeX7kyP3fSWh0sKkhJJw881zs7wDOJAPwv/SvpI1Y7hU84BJ5hnN4zd91qnuWq5fvQtkEy4Keo04oDShgxv+yXigUel3WQ/MYUeYwRhCbAAOEu8Np9wGFfKZF1Ia4p6VLCZ78AXcp8epp9wF3gcNbshaMIGww+QPdsA7+fwjiTcml63w8vX37kI4Y4/yccQAAAABJRU5ErkJggg==", 0xf10dfe27 },
    .{ "8 bits, kind 2, see-through", "iVBORw0KGgoAAAANSUhEUgAAAAkAAAAKCAIAAADpZ+PpAAAABnRSTlMAvABnAI1lAMC8AAAAFElEQVR42gEYAef+AgkNMCk1vXvXrr/K2LH+/WIAAAEPSURBVFMWmWhuVMvhdtzwcST62gPPg4JhKFJpNSlNNgXOjNTYdYGmN6FfWU5yn+cE87tQNui+h8X57JcfqV60R8wkPqhS5V8uNDbLABJJIp2/1fqRwLxnjXdx+Ipb+Ttr8CbUgiQ8MwG2/HI7LILLW1lCvcxVJ+X6C/c7fQ6v3INBxrAC3x0OY1JSL8GjBghSXTeUzTD4m4bDSxvJC6kQAzRipuzBCklp+ebpuAlQlqN4qJ2G3xxWJP7hSASuuOCJDHFXjeGkdeHDXjfVCm/woNqmdS4nSMgA+jxtbkICRAUFJ1mGh2s5MKx6A1xk1xI6M3FbARkoNnpYizk2MkTEMNejmffQB/pvV8yW7KgYfwXAg8CS27A9AAAAAElFTkSuQmCC", 0x77f0c69b },
    .{ "8 bits, kind 2, woven, see-through", "iVBORw0KGgoAAAANSUhEUgAAAAkAAAAKCAIAAAGeYNN/AAAABnRSTlMAPAAgAOHlN8YYAAAAFElEQVR42gEiAd3+AqD/75ms4gMcha90DiEDDnwAAAEZSURBVBACeraoA2b17gKkWEl0UlCcNisCg0IOvn6eA1hQ5BerxgQhgRyeflQCpLVlt39Sv8M05wlLLVRiA6ghXrAZARoN1BTC4pbDRgIvkzpyxf+BRZokDA0DFcDW3WEWwIxw+aHXBNCej5EPjgrl9l0nSQDgOlGCBdKI+t63JUoB/CZgZ0S/WtuW8N7xAoaYUsG6dS3rNDtvgxCa+vjX8Am0kBDtG/nJAQPpPcRcDZje68XwjZ4PSnATjUe+7ooieZAhhMgEBG9f0iCSmVKCL9FgeaT5RbBUrQ9y/wnCYcIoAHIfrgutjWc1MreUJj7tfLqNGn0jbcfZnr26pwH2Hhopz40IbBCfYmylJsgiFF3cVeNmk+tP8zBIuIXGSmx4vAAAAABJRU5ErkJggg==", 0x39805d2b },
    .{ "16 bits, kind 2", "iVBORw0KGgoAAAANSUhEUgAAAAkAAAAKEAIAAAC59z+qAAAAFElEQVR42gEmAtn9AhciSsiFS9fSN5LtEEn/Ry8AAAIdSURBVN7Q1iqnVs4Ej7ofWGF6Q9+z32MAsc0UObGjuotc65mp3apt+aKJPaeP1gPwxK1cZ/Ksbe7fHrH8uzdXD29q1uK9vsyw7d50PC+yzN9zS/vwVuwQ+BvV+ENu1AkBE5WFuZsEAbMJujipma1IKQrAkUhgMzw6AkaR6fuLycoIHwwFIyhrxK35wB4XXQ7sfv9yWgxVHt/ipB01AGJHv+CSxYm5oIbfZUaU2YBKnvyPjK5nnz5nj+bbd5aCjbsVVyYNawNP1aa5HQoo90/g+TFoAwHAwF7rnGijibrz2nUMyS70mpC7/biXpywPpfTA7ESPkiH0NFdO6bKu2oQAx8zRrgyry4oIB8ACUUDmzLfkpXyvMZVR5fwrLCk7tShc+08jmAgIHHKjpUfgj1MzWM55rx4yEIFc3xFkVAzOhvJqA7/Z1DgBOXO0uejVsn8cR8koKgC384Obz3qKfXXCWWdtcJO+DFskqKKye1a5k22OD41N0MG5VARq+0u5A8PhXTL9QFMyvSggo9OTyzN2PIvIjGeDJ7v9sXI/QXH64GXHvtjXp4/DnA0pUZ+gzKAA7w9ncPW7ShrwSl+YaeqrzXu+5crUcpq0/tvIqAb21tnMYXJ+907exvDfuTX8lQYTbYWyaZN9AZPtVP1p1Y3P2wQAVZaTH0/FHJMyxy9dy1xiRMQRzLtsilrbi9hPViCO0vXOq0iZNi9cea00ckMKG1e/BES3AAAAAElFTkSuQmCC", 0x4f06d776 },
    .{ "16 bits, kind 2, woven", "iVBORw0KGgoAAAANSUhEUgAAAAkAAAAKEAIAAAHO8A88AAAAFElEQVR42gEwAs/9Al77K59NJmbmJaER5HY9yREAAAInSURBVANk7YYv2dqbLt1bMrgChyfy0CZ8A+tzzeArWAKC3n8iEAP9slEIrfDvWB9YJ7ACkNHvTgrOUnEFvqBIA11p3pnHhIgftmnh+gRiAywbJjd2d7ZdbFcCZGOrAwxnuV4sxbhfz+eGHEfATHeIoiou9CQlWU+UA0vkWQZufr+I146ZpnOOsWUAPRh9YTlvEPtZNIVfRQIgBtV0E2eOKiMLwBNNwlY39Im7xhMqQgQDlhy4grOu+GuS8ryaBH8UrVHeEfetwM8dBL23zK4NHJyMgCILlo4TuaZU2TdAZgO/uABBYaZ64Id7Q/M3KP7mUESKiEUavsY3hPMBIg5/0W8QLRjAPzoI5arWzFMQmYMU0/VbAhz/UqNjGocSA5g/c2zdtw+gris68TlCfrEx4yA5EfxdJRJXof0wITl4RVBwVwFvFqRWPy1wsgN2aluFyOHkEg/42uSE/jbHdkD9NLNU48icNEgv0mz6p1MAgo6P9HyW9KxIjt3K4GUtxqem0DoEDj7+uO/UyKe+NyIY5MjvMILEVQ190WMeKGsIK0jUe7P9J2JDp+Y0SaARrAMsEHvWi4QLdYnBAKGdPXNdMDbuk6C89rZ2IAo2RPTviZ3LN6b+6WdDQOOBkHWQtYy3Xm45nA5Cez9AdLh0CGqjywFxUUDOF/u/B5lTM8Zn9x/8LMA1Zvzk9gX5K2Q5s6fnJRIu3d7boiTJcwHmv1wtk3lb/2KhaZGd3QMjXwJsqQAAAABJRU5ErkJggg==", 0x3bd57241 },
    .{ "16 bits, kind 2, see-through", "iVBORw0KGgoAAAANSUhEUgAAAAkAAAAKEAIAAAC59z+qAAAABnRSTlPDNZqPMn7yQglKAAAAFElEQVR42gEmAtn9Ah9+64rqHQONBFcWRB8/8poAAAIdSURBVNt/PTiEpNIVoI6SlrVTbiL7eJbL7Xl9cJ8qvguiPVG5lbzALjg+o9VJ6QPjTl96a4E5yE3ocg4Nrk3aAMyH6wmvojd8X4fAxSRWbyqN6S1TrEZLxf8wsqvm/RwdlngSREoEmwM4eYuuCRx75xSvHFLD0YHtsPArpRqPJgR1M5FbqA95zJz8ru6uLiVSKxLJ65VOrpppukz+AFkhE34s15JMTkgiUVGiR/EsU8M1mo8yfgDZkuasTRWRE1oyqUCNZcrA5Y7+bE06hU9KQF0T1wHu1IOqUT4ec+JYMK8JrY3nOFjS/hLXmpPRCz5jgsIyXritOzl29QREwxUK/62F9uilvcak1uECgIRmByGuNPnG6+3zHXjUWy5kbgv6D9yX+Sf3wzryczjVYovk6mxGfHc92Ze2hWXWeNARMVqSA2ScWdL0PitAoOC5/j2xtJkap1vbmZHIF3iCfrJPa/7Bm2PumIzc+oZWQtApbj1q9I86hhPt8QSEZz6CDoYkfVTwNF5WK0bU6lo5G5MfO2VUPiDPqnnMKJteqkVCUGc7anYOaUpiofI5S25j7i0AgQAMoO+/g13fkJlPwdocjcmtLh7XYUMgNgfMXY9Fy2YF+sMyHfdmNHzbdkAIK2KUWaGeULRGATzTCqou8/Yrqcn0f7NRWyrvY3tPmeCSu+zQXpSHGLqsxeqsWVWa6J+YwCbcreE8HGDed7BFh7TDCvoFewjQAAAAAElFTkSuQmCC", 0x57788ac6 },
    .{ "16 bits, kind 2, woven, see-through", "iVBORw0KGgoAAAANSUhEUgAAAAkAAAAKEAIAAAHO8A88AAAABnRSTlN50i0Cnp9vEP1tAAAAFElEQVR42gEwAs/9Aj/cd/0mNmUf+IyrSy7XkNsAAAInSURBVAO1Po2fCRiUzm1DcOMCn5hpLxXgA27RH5jtVgKSQESgIcpldBnSoR+BF2P3/LYCuW/3ueWa1xhLoLblA4k/7nUQ6VgO7by+RQQrcEZUIFe5CBnTb2kC+p6rwGKQpAz73LkvcxYGoPuW/fQk3jXC3ztilYvVA2DsIFGGuthwtn2vAMrWbm06YFQd3MROqqpA4nJqKwKPN1jg9KX8N3zLAo3Naq2YhhLWwUrut60DZw0wV/sqKoPQapvKVe90vCGkLjq8Y1INBEOvsNXYV2IfjwEYRse0MWgKFSYT83MJ9ACsDx+ixl0ECFkhjQwgBKRcR9KMbcFkTWABcY0drqReUtR87mNdAALxm4vBjLIlcuN+AtOkreUSoWyaQxbrER/5LnxcfMKvRTDewLlVHriDx3Tlb1l4BaZHBvc1rvlP17yqeQWxtBnQTQOLA2WLUROWhwns/7J6KE3yi/PCabe1K+wOjQ/21GDxr8iQiUxFeWDLxl9W60Bf+cm1Mneuir8Euav18dqXRi8mWcaics7LEBVQmR5Eda/BcUojjpoOyOmr8g1qSdsY8OLQTeLLQNHFCdVAjGvvAC+aywTlbQjbSBxCLglhf/CKxVa0dILy1AHW+XsShPjzI4bMyqsFdkhJdt2GO5xO0Tyoo5+JNAEN94i9xWohTg1DpLy9xA1vpZc4ZtzJnvEobtvsyPOtfOyNFvmtu17AvpHokodfjYhqEHQk8Kp3BBPNsj2PnAAAAABJRU5ErkJggg==", 0x9da8cef8 },
    .{ "8 bits, kind 4", "iVBORw0KGgoAAAANSUhEUgAAAAkAAAAKCAQAAADMDLw1AAAAFElEQVR42gG+AEH/BLQKwfGNAlLnlBrWOtwOCP4AAAC1SURBVLe0+L2u7QCKyJDzliQXvlDKQrtzwVfjkSQBDQks1mUYplGZLt13auofGgoZAoM+HG53K1PDWiPqtd2+7KZungMpplfm/pFkfhOJT/q4SlcmGP8E1/3rklMt02KwE/6dZB4k/PX1AC5P9FLZ/aDz+PWra8DBAjbDswHdEbQP3JliXRbBV4wTDLB9uw4CDcpoWe3BRq3CwidarcaQiUikA5W58XaTKEAfxvtm2NJLqUBAZ8pyXj7oJkv2AAAAAElFTkSuQmCC", 0xe27da100 },
    .{ "8 bits, kind 4, woven", "iVBORw0KGgoAAAANSUhEUgAAAAkAAAAKCAQAAAG7C4yjAAAAFElEQVR42gHIADf/BF0ovX4A5RpwDgQ/5MH7mWMAAAC/SURBVAA/OwTO0TD6z6AEw//zkAC0EbCwAWDlxsUE00PMIHTTjyJ+ZgDJ6voumvnL/4CRBJlF1zvugQAXAPVtgDabieeTARwszHWyLhIOAku/4cOAkdogA9UA6cI41do3BIa42wgDUMPEsTD+zN6pHeAz+AAmorVMlRbZ/zVEGKOrIYxPMlIBKrU2PxCdyOsDfSWBEX0FpDL0Au/KnMW3lAS2tfByujNyt0uM8gMnBsIiqUtblpNEhaaZCra8bei8OV5X8cYJsAAAAABJRU5ErkJggg==", 0x6e0cb234 },
    .{ "8 bits, kind 6", "iVBORw0KGgoAAAANSUhEUgAAAAkAAAAKCAYAAABmBXS+AAAAFElEQVR42gFyAY3+ATulJCsMUicQYujFv5XmONwAAAFpSURBVJrjCYjvTmnmFUYcA20fjXOBRma2FBz5hAJcgSDwSsOQAfuxJsb4I/JJJ1OuY9tGmDYPX0H91aJJHV1AgYEDyDxsM94dovAy9oqBfmIuE/cosZGzWBXFSHtzcm/QFOBv+MROBFGaqxTjqrmZjjDfSh8Muqewixw6BHukxpoThsITzWW0g9PgPADcATbolc7n/BrYKcukZKJIJ4SisWOkFkT5QsgbHI3QX5s8BqsBJbzVrYV0hz/ZKe7GiWOijCUetpm8+qt6LKn/N4evcfxKfMlRAh6hmSugJ/6og7+uGB82vMwg3aNgXu1jpxDpgCxZldEktIr7YgPkooxjvE+ke5UvBegvUS7zJpvqqw+4uxxILfeTCMFNkdtwNTAE1raaTXcs5lq9RHhEdz09vhUa4YhJ8HMZ0PmCw/mVIh4KZSc1AO7oOKjzJJj8X9eJzPXa0yGvWoPg+uLjD3QMz+ueAZzN4BsUTvKVs59fhRrzAAAAAElFTkSuQmCC", 0x800e2c3a },
    .{ "8 bits, kind 6, woven", "iVBORw0KGgoAAAANSUhEUgAAAAkAAAAKCAYAAAERAkQoAAAAFElEQVR42gF8AYP+AUw1isMfgubNAtYLimI0Go8AAAFzSURBVCIyputCAQG6+7ACtUJ7JwE2Kia0DcK19e2I9jcB4SkG2NT53egCScYJLWByVlIDwjjXuAzvBKoBykRHLtp49+o63NmkZnLbEIrID24CfVaYIe7EoFS/9Lr7UkfuQaxPyJkB7pThV0jeJDn9wirz/8FZoAIpB/0gjjYCQDZ9v1VO6C10A5ywgiSl/VdV60h8c0PsOd8EVVsJZ8M5BIuWdkhp8f/EDwDbomDQb+wMuek0fHcLfH2eAd7INBRjcTfBZU2q2wtLswz/pxrvpnbZEQTtKc5hed0kq9ixxAJjPq/grqkqOo564GhJ0ypiwSCXMdmpeSI6nImF1Dgvp6bve2cDG+zF0yTCDBwR6i1KoXBPGrmIGXcWvPUNcs5rMd/KDtCZk9aOBHayKKJ/PBeGF5cDyEkE/lmwZ9NRtf9/EIeh3POCW0JuBEVeIAAjWnayzi2XvF5K2nWZeXpHBlH2bXZrwTVvpd42dbD7YXxc+uJ+OLWvx4ThLQAAAABJRU5ErkJggg==", 0x491f55fe },
    .{ "16 bits, kind 4", "iVBORw0KGgoAAAANSUhEUgAAAAkAAAAKEAQAAACcnGB2AAAAFElEQVR42gFyAY3+BEn1kz4wh3tNkBHOI64a5w8AAAFpSURBVGSM9Cpho7Sl/jpwfSsqeQ1S5JsL6yqdmAC7qJcg2vS9fsx+cV1H+yQu0s2Mv9Vsdixirhrdc6FCo8zRvQsBdAcN4fyU2axlCjVjcr88Ixf9AF+BVJG3Pi+A0Sp8O/KjvRrsApsGCBRM1aLA/Uc4h/bufuV/RfeuMAxmvZQdDWA2mq2KBSWDhwMI2VXDesNkuAcBFY2ikpciAAUcMEdbMFF9PMbDi6UQ67wJO2IEbnKrSFbsDWmg5RhXUSkCs5YhghiPLecJJJZsg7+2O0WTfG/iAIr27BV+ktTIJ2K0EnEB7isUdpw+MDYWPzzEwnHUFEuj/diVPAGlJ9HVlvNrNo6hSlHTSlgethQYkeYK4LB6n+i9V88cu8udnU8CZ8YLKCbNIcjezr8vBnSUEYE3JuKeKHZOzHMEulJVjeNDYzn+A61/XF1AnCQ52oY6wPc+ZvDQbmU17VVxMNcRehipFhalLYd6usvDqH2e5ix+AAAAAElFTkSuQmCC", 0x58684b31 },
    .{ "16 bits, kind 4, woven", "iVBORw0KGgoAAAANSUhEUgAAAAkAAAAKEAQAAAHrm1DgAAAAFElEQVR42gF8AYP+BKy+G4NxZsqwANxEnPS8ggcAAAFzSURBVEOb+92eBHIz2kYAuqURSAQHtPHttZo5XyqiN28EF2CsAYfRQ90A6h5TuCsTVhABRxvGZzmd/0gEhdBZrhW4SilMzfDM+xcpsLEJen4A2DO0DDMhJLSohJBzILC+ac0NBe8EALM52Y0c8+dmXvd9O1fg+gAlDd3LAMA8Xwo9j3SVjpgVAW6v+6+nq/VAXCbj7gJyzxsCTy18Zf8YZzQdqMV7YlBdjwPfc0yAlRQDYEDgt3U9xTV3BL+Ks+jAY4i0DY0JkeHyhEl+Gef48m7/Awhw3OJwUjTHN8nPpgCtal2lNCGGzmJFzbChFG5YvK0BmgTRDzJdm9a5DRxid/BNpucBq/uqY1cFHDcvEaYUV8k72zl3oxMTeGOqz0kL0jd1qZ/qccNLAktvCV4u+5g9PPzXRaXdfKjQVsZFQPwniYlQgpqhEIaU0MHneQMnVyZmjqY1XXkHAPNCzlxLgxAuAj/Ko6b3cDrkM4f9D0Umbx55BKxKRlBCWQAAAABJRU5ErkJggg==", 0x20ab32e0 },
    .{ "16 bits, kind 6", "iVBORw0KGgoAAAANSUhEUgAAAAkAAAAKEAYAAAA2laj9AAAAFElEQVR42gHaAiX9ASThVKEcyW9E+cutk9bO68UAAALRSURBVHZGJOzv9dJ5HUtlntKinAv+uza8okt8pnfyx+I6hwud2P+DquI1wdcBG/5O/4Pg+15OXo8/gsF4gvBs/QJfNKJrETzF/UZTfi2LSYBjS50ex2QB2gUstLXbaZwY8JvxyVPALI+G8y9Ni80XM1KPZfIokLv8UDwpa8VxhaacrCRvQngJzCMD51TtwrEqWxnnq1uoIFyGubUb0Ha6eEd11M1XYnZRMX/ZpbjeaBHqOkEOHrpi2+yPUNCSFqATO8XTYW9DYu63ZnY5mrTVyg9lBHebXD2f4C9fJ7Pl1XlZMPzm6pCg/BN8e2SBFe/gvPLYDxLPPxnkE6wESjSCDEtnFYzWmFwq8LPKAvT8sa8vMupO0fhLY4+ppABcMGPhb1j5yzj0IBB01fcFBah8t87e5O2Ncl6ksQtxQSuhE1nWwpo/3qlAiPNmo4p04BRoZ2vnjzJvLaWoxq10e47Awt2bi7wBtx2Y2dmHXuWESgFmt8CKzbIaScUC2F5mr0dKsgDDhjMub0kcbhPDVvpHGb4XDhpWF4l+dLLhpfBABvGNQKQ/DhVro7O3ssW+AsiTq4EWPFeeL96gqp1hxhZRtPKavPTuJMTUwYLbECW4rzhgB8l5NTuoqV89VMHp0IB8k9StmueZqoDqTXi5PySV1S40HsJbBwOrjqqi+okZF6SIarmiEODV8AwTVZkWBmJlAJRO2sMrxRSjFwmu5Bwi4lTXhP1qFRl+wBSie28m5+guG8NL4CVkD60HS1D7QKwEBgr/8SXb4kjaPxPjA3aCP0U9dOrMAOz0CCFZfuoI4GnNM7AbM0Pf6qj9EoqGxzE4f+t2iGou6G3phL3kQ7bRgH0X5RrxBjFiAFnjyV2YOhuLLNYyP5tea+TmqHONRvQ988VfLd7th6A/dEG8ppr+s1GLp2C2m7aW/sIIF0RQKuNKqLdOhQ//A1fBSknbHvUg8Gt9bfVLQ+p4AAAAAElFTkSuQmCC", 0x1904bad2 },
    .{ "16 bits, kind 6, woven", "iVBORw0KGgoAAAANSUhEUgAAAAkAAAAKEAYAAAFBkphrAAAAFElEQVR42gHkAhv9AbO4r6GsEQFAYj2wnEGrtQkAAALbSURBVOXoG8EChYRl02A2LQZcoy2WRm/qRwEJc50Ed52NUALdSeNqxjBFbwFuLNqjWOC/8tiSj1ftkUD2VkKKPv/0ZyEB4dckxuAF3K8FiaFfu3AyeQJPzVwottwbqUCoY7nxkDWIA15Ofko8d8em+URg1IJjk5gB/guexHt85V0sIy3HoEEtNS2VYgOH0C/4xf//fZK+8G9wVcMR7BuQ0gLsWbrZuFNwa4Gp6k5U+RmNp5H914g0ByqZvGKpCWoxd/F9MnSKNnVTAUv/LPw/oP/KJ3Lt0j7u0DTUX3tFGYUX79tnKl4+umEJArdgBj3teXkq912VnmF9CyYTTz1v4NYu3meC9A9/ovjKA73jVKFt0DvLy3t3t43TbSgDwJt3Y22p/+omOhxzx3pWBPS6gXwam8AAow5TL4SdLcoDnd49EcedkUZ10UFZISkRAMXkFQNr1eH5Kj5nO2ph4qe2kGLa1K3ctztCwd7mnROrAVbFK919eyh5PJ1gJhdFauMTQx821mZHqpI7VucBAOvyTsFgbnhuPqsCzRVrXKg8FWKvaEB0sVXV6qI/RBNeEsBte8h6wauDZALfskU6UtahcOX+/su/c0lgGotwZ+L0Ftw823T3F/XrAaAzzLRkS7c8hRDWbRKZcOSz9bg7jzVLhaoUYvivTi8WODdkt1OzVBoD1BoFaEXZiZg5px9NPyuV7CWIuTmb1SDeRC48JnkiBOjhwvThgIS/bqAnCies9euGQx08t78cClYZwkrULFYuSrsKFa28iCRsBMNB6mqA9VsARfAimDH3r6+s+Cf8+xInXkCwFpL+kDAP8AHz7fUE+myH+kGArBsPzwDKiZqxuQxtdh4IqVcvZdVCPMkAS8DzhABxlE2PBuJcQGjB4pJjNpKP91jIWK8vfClShMSySUSZlFw6pz41qB57YnKoV4TXtMMVibvSm3MfDXqZXS31VsyUZHWuCKwYQCwbuGDR2JWj5AAAAABJRU5ErkJggg==", 0xead867d8 },
};

const t = std.testing;

fn unpacked(gpa: std.mem.Allocator, words: []const u8) ![]u8 {
    const d = std.base64.standard.Decoder;
    const out = try gpa.alloc(u8, try d.calcSizeForSlice(words));
    try d.decode(out, words);
    return out;
}

test "every kind of picture is read" {
    for (samples) |s| {
        errdefer std.debug.print("{s}\n", .{s[0]});
        const data = try unpacked(t.allocator, s[1]);
        defer t.allocator.free(data);
        var p = try decode(t.allocator, data);
        defer p.deinit(t.allocator);
        try t.expectEqual([2]u32{ 9, 10 }, [2]u32{ p.width, p.height });
        try t.expectEqual(s[2], std.hash.Crc32.hash(p.rgba));
    }
}

test "a broken picture is refused and nothing else happens" {
    var random: std.Random.DefaultPrng = .init(t.random_seed);
    const r = random.random();
    for (samples) |s| {
        const data = try unpacked(t.allocator, s[1]);
        defer t.allocator.free(data);
        for (0..data.len) |n| if (decode(t.allocator, data[0..n])) |p| {
            // Only what comes after the picture may be missing.
            var q = p;
            q.deinit(t.allocator);
            try t.expect(n >= data.len - 12);
        } else |_| {};
        for (0..60) |_| {
            const i = r.uintLessThan(usize, data.len);
            const was = data[i];
            data[i] = r.int(u8);
            if (decode(t.allocator, data)) |p| {
                var q = p;
                q.deinit(t.allocator);
            } else |_| {}
            data[i] = was;
        }
    }
}
