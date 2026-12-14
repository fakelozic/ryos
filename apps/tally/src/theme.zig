//! Tally's two looks, each light and dark: the phone calculator's colours
//! (zroid-tools/apps/calculator/src/theme.zig) with the PC's own: the history column and the
//! science keys, as the design prototype has them (ryos/apps/tally/design/prototypes.html,
//! `.look-quiet` and `.look-dot`, `--tape` and `--sci`). The science keys are clearer than
//! the prototype's (2026-12-14, "why is it so muted"): Dot's look like the digit keys, and
//! Quiet's are as clear as AC, ( ) and %.
//!
//! - **Quiet**: keys without faces, only labels, light (300) Inter; a solid round "=" in
//!   papaya (#FF8000), the one thing that stands out.
//! - **Dot**: round keys with faces, JetBrains Mono digits, a red "=".
//!
//! Every label reads at 4.5:1 or better on what it sits on (WCAG AA), checked in the tests.

const std = @import("std");
const zui = @import("zui");
const Color = zui.draw.Color;

pub const Look = enum { quiet, dot };

pub const Palette = struct {
    bg: Color,
    ink: Color,
    muted: Color,
    faint: Color,
    /// Key faces (clear in Quiet) and their labels.
    key: Color,
    key_ink: Color,
    fn_face: Color,
    fn_ink: Color,
    op: Color,
    op_ink: Color,
    eq: Color,
    eq_ink: Color,
    /// The science keys.
    sci: Color,
    sci_ink: Color,
    err: Color,
    /// The history column.
    tape: Color,
    /// The look card's background.
    sheet: Color,
    /// The card's own accent (Clear): the same light and dark.
    accent: Color,
};

fn hex(v: u24) Color {
    return .hex(v);
}

pub const quiet_dark: Palette = .{
    .bg = hex(0x050505),
    .ink = hex(0xf4f4f4),
    .muted = hex(0x8c8c8c),
    .faint = hex(0x222222),
    .key = .transparent,
    .key_ink = hex(0xf4f4f4),
    .fn_face = .transparent,
    .fn_ink = hex(0xa6a6a6),
    .op = .transparent,
    .op_ink = hex(0xff8000),
    .eq = hex(0xff8000),
    .eq_ink = hex(0x1a0d00),
    .sci = .transparent,
    .sci_ink = hex(0xa6a6a6),
    .err = hex(0xff8000),
    .tape = hex(0x0b0b0b),
    .sheet = hex(0x1a1a1a),
    .accent = hex(0xff8000),
};

/// Light Quiet: the operators darken to #B35900 to read on white (4.67:1); "=" keeps papaya.
pub const quiet_light: Palette = .{
    .bg = hex(0xfbfbfb),
    .ink = hex(0x141414),
    .muted = hex(0x666666),
    .faint = hex(0xe4e4e4),
    .key = .transparent,
    .key_ink = hex(0x141414),
    .fn_face = .transparent,
    .fn_ink = hex(0x5a5a5a),
    .op = .transparent,
    .op_ink = hex(0xb35900),
    .eq = hex(0xff8000),
    .eq_ink = hex(0x1a0d00),
    .sci = .transparent,
    .sci_ink = hex(0x5a5a5a),
    .err = hex(0xb35900),
    .tape = hex(0xf3f3f3),
    .sheet = hex(0xf4f4f4),
    // Darker than the operators: it sits on the history column's grey (5.3:1).
    .accent = hex(0x9e4f00),
};

pub const dot_dark: Palette = .{
    .bg = hex(0x000000),
    .ink = hex(0xffffff),
    .muted = hex(0x8e8e8e),
    .faint = hex(0x262626),
    .key = hex(0x1c1c1c),
    .key_ink = hex(0xffffff),
    .fn_face = hex(0x2e2e2e),
    .fn_ink = hex(0xffffff),
    .op = hex(0xf1f1f1),
    .op_ink = hex(0x000000),
    .eq = hex(0xd71921),
    .eq_ink = hex(0xffffff),
    .sci = hex(0x1c1c1c),
    .sci_ink = hex(0xffffff),
    .err = hex(0xff4b52),
    .tape = hex(0x0d0d0d),
    .sheet = hex(0x121212),
    .accent = hex(0xff4b52),
};

pub const dot_light: Palette = .{
    .bg = hex(0xececec),
    .ink = hex(0x000000),
    .muted = hex(0x606060),
    .faint = hex(0xd4d4d4),
    .key = hex(0xffffff),
    .key_ink = hex(0x000000),
    .fn_face = hex(0xd6d6d6),
    .fn_ink = hex(0x000000),
    .op = hex(0x111111),
    .op_ink = hex(0xffffff),
    .eq = hex(0xd71921),
    .eq_ink = hex(0xffffff),
    .sci = hex(0xffffff),
    .sci_ink = hex(0x000000),
    .err = hex(0xc4141c),
    .tape = hex(0xe2e2e2),
    .sheet = hex(0xf7f7f7),
    .accent = hex(0xc4141c),
};

pub fn palette(look: Look, dark: bool) *const Palette {
    return switch (look) {
        .quiet => if (dark) &quiet_dark else &quiet_light,
        .dot => if (dark) &dot_dark else &dot_light,
    };
}

/// Every colour of two palettes mixed: `t` 0 is `a`, 1 is `b`. For fading from one look or mode
/// to the other.
pub fn mixed(a: *const Palette, b: *const Palette, t: f32) Palette {
    var out: Palette = undefined;
    inline for (@typeInfo(Palette).@"struct".field_names) |name| @field(out, name) = @field(a, name).mix(@field(b, name), t);
    return out;
}

/// The mode switch: a square, sky-coloured for the mode it is in, with the sun or the moon.
pub const ModeTile = struct { top: Color, bottom: Color, ink: Color };
pub const mode_light: ModeTile = .{ .top = hex(0xffe7b3), .bottom = hex(0xffd27a), .ink = hex(0xb4560a) };
pub const mode_dark: ModeTile = .{ .top = hex(0x23264a), .bottom = hex(0x11132a), .ink = hex(0xe8e6ff) };

// ── tests ────────────────────────────────────────────────────────────────────────────────────

/// WCAG's relative luminance of an opaque colour.
fn luminance(c: Color) f64 {
    const parts = [3]f32{ c.r, c.g, c.b };
    var lin: [3]f64 = undefined;
    for (parts, &lin) |v, *l| {
        const x: f64 = v;
        l.* = if (x <= 0.04045) x / 12.92 else std.math.pow(f64, (x + 0.055) / 1.055, 2.4);
    }
    return 0.2126 * lin[0] + 0.7152 * lin[1] + 0.0722 * lin[2];
}

fn contrast(a: Color, b: Color) f64 {
    const la = luminance(a);
    const lb = luminance(b);
    return (@max(la, lb) + 0.05) / (@min(la, lb) + 0.05);
}

/// `face` over `under` where the face is clear.
fn over(face: Color, under: Color) Color {
    return if (face.a == 0) under else face;
}

test "every label reads at 4.5:1 or better" {
    for ([_]*const Palette{ &quiet_dark, &quiet_light, &dot_dark, &dot_light }) |p| {
        const pairs = [_][2]Color{
            .{ p.ink, p.bg },
            .{ p.muted, p.bg },
            .{ p.muted, p.tape },
            .{ p.ink, p.tape },
            .{ p.key_ink, over(p.key, p.bg) },
            .{ p.fn_ink, over(p.fn_face, p.bg) },
            .{ p.op_ink, over(p.op, p.bg) },
            .{ p.sci_ink, over(p.sci, p.bg) },
            .{ p.err, p.bg },
            .{ p.accent, p.tape },
        };
        for (pairs) |pair| {
            const r = contrast(pair[0], pair[1]);
            if (r < 4.5) {
                std.debug.print("{any} on {any}: {d:.2}\n", .{ pair[0], pair[1], r });
                return error.TestUnexpectedResult;
            }
        }
    }
}
