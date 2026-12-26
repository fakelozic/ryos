//! The four families a file can be written in, embedded so that they look the same everywhere, and the
//! desktop's own font for the controls, as in every other app. Line numbers, the `:` line and code are
//! always JetBrains Mono.
//!
//! Faces are in one fixed order: a family's regular, bold and italic, family after family, then the
//! controls' two. Only the parts of a file that are drawn are ever read from the disk. The licences are
//! beside the files, in assets/fonts.

const std = @import("std");
const zui = @import("zui");

const text = zui.text;

pub const Family = enum {
    jb,
    inter,
    geist,
    ubuntu,

    pub const count = std.enums.values(Family).len;

    pub fn name(f: Family) []const u8 {
        return switch (f) {
            .jb => "JetBrains Mono",
            .inter => "Inter",
            .geist => "Geist",
            .ubuntu => "Ubuntu",
        };
    }

    /// The family `:font` was given, by its id or its name, in any case and with or without spaces.
    pub fn from(words: []const u8) ?Family {
        for (std.enums.values(Family)) |f| {
            if (alike(words, @tagName(f)) or alike(words, f.name())) return f;
        }
        return null;
    }

    pub fn face(f: Family, style: Style) text.FaceId {
        return @as(text.FaceId, @backingInt(f)) * 3 + @backingInt(style);
    }
};

pub const Style = enum(u8) { regular, bold, italic };

const files = [Family.count][3][]const u8{
    .{ @embedFile("font_jb_regular"), @embedFile("font_jb_bold"), @embedFile("font_jb_italic") },
    .{ @embedFile("font_inter_regular"), @embedFile("font_inter_bold"), @embedFile("font_inter_italic") },
    .{ @embedFile("font_geist_regular"), @embedFile("font_geist_bold"), @embedFile("font_geist_italic") },
    .{ @embedFile("font_ubuntu_regular"), @embedFile("font_ubuntu_bold"), @embedFile("font_ubuntu_italic") },
};

/// The bar's, the files', the menus' and the dialogs'.
pub const controls: text.FaceId = Family.count * 3;
pub const controls_strong: text.FaceId = controls + 1;

const roles = [_]text.desktop.Role{ .{ .weight = 430 }, .{ .weight = 600 } };

/// The families, and for the controls the desktop's font. Without one, Inter.
pub fn load(env: zui.os.sys.Environ) text.Fonts {
    var fonts = families();
    // A lookup that takes longer is left alone: a common font is there instead.
    _ = text.desktop.load(&fonts, env, &roles, text.desktop.limit_ns) catch {
        fonts.count = controls;
        addInter(&fonts);
    };
    return fonts;
}

/// The families, and Inter for the controls: the same on every computer.
pub fn same() text.Fonts {
    var fonts = families();
    addInter(&fonts);
    return fonts;
}

fn addInter(fonts: *text.Fonts) void {
    const inter = files[@backingInt(Family.inter)];
    for (inter[0..roles.len]) |file| _ = fonts.add(file) catch unreachable; // They are in `families` already.
}

fn families() text.Fonts {
    var fonts: text.Fonts = .{};
    for (files) |family| for (family) |file| {
        _ = fonts.add(file) catch unreachable; // They are the ones the test below adds.
    };
    return fonts;
}

fn alike(a: []const u8, b: []const u8) bool {
    var i: usize = 0;
    for (a) |c| {
        if (c == ' ') continue;
        while (i < b.len and b[i] == ' ') i += 1;
        if (i == b.len or std.ascii.toLower(c) != std.ascii.toLower(b[i])) return false;
        i += 1;
    }
    return i == b.len;
}

test "every family has its three faces, in order" {
    const fonts = same();
    try std.testing.expectEqual(controls_strong + 1, fonts.count);
    try std.testing.expectEqual(0, Family.jb.face(.regular));
    try std.testing.expectEqual(1, Family.jb.face(.bold));
    try std.testing.expectEqual(11, Family.ubuntu.face(.italic));
    for (std.enums.values(Family)) |f| {
        const face = fonts.get(f.face(.bold));
        try std.testing.expect(face.font.weight >= 600);
        try std.testing.expect(face.font.glyphIndex('g') != 0);
        const mono = face.font.advance(face.font.glyphIndex('i')) == face.font.advance(face.font.glyphIndex('m'));
        try std.testing.expectEqual(f == .jb, mono);
    }
}

test "the controls have a regular and a strong face, on any computer" {
    // Nothing to look fonts up with: a common file, or the embedded one.
    for ([_]text.Fonts{ same(), load(.empty) }) |fonts| {
        try std.testing.expectEqual(controls_strong + 1, fonts.count);
        for ([_]text.FaceId{ controls, controls_strong }) |face| try std.testing.expect(fonts.get(face).font.glyphIndex('g') != 0);
    }
}

test "a family by what people type" {
    try std.testing.expectEqual(Family.jb, Family.from("jb").?);
    try std.testing.expectEqual(Family.jb, Family.from("JetBrains Mono").?);
    try std.testing.expectEqual(Family.jb, Family.from("jetbrainsmono").?);
    try std.testing.expectEqual(Family.inter, Family.from("Inter").?);
    try std.testing.expect(Family.from("int") == null);
    try std.testing.expect(Family.from("inters") == null);
    try std.testing.expect(Family.from("") == null);
}
