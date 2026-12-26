//! Tally's three looks, each light and dark. Two are the phone calculator's colours
//! (zroid-tools/apps/calculator/src/theme.zig) with the PC's own: the history column and the
//! science keys, as the design prototype has them (ryos/apps/tally/design/prototypes.html,
//! `.look-quiet` and `.look-dot`, `--tape` and `--sci`). The science keys are clearer than
//! the prototype's (2026-12-14, "why is it so muted"): Dot's look like the digit keys, and
//! Quiet's are as clear as AC, ( ) and %.
//!
//! - **Quiet**: keys without faces, only labels, regular (400) Inter Display; a solid round "="
//!   in papaya (#FF8000), the one thing that stands out.
//! - **Dot**: round keys with faces, JetBrains Mono digits, a red "=".
//! - **Glow** (2026-12-23): Watchtower's colours (its `src/look.zig`): a blue-grey night or a pale
//!   day, blue operators, one orange "=", and its grained light behind the keys (`zui.draw.glow`).
//!
//! Every label reads at 4.5:1 or better on what it sits on (WCAG AA), checked in the tests. WCAG
//! passes dark pairs that read poorly, so the dark looks' grey text and Quiet's dark operators
//! also reach APCA Lc 60, the level for UI labels (2026-12-14). Each colour kept its hue and was
//! only lightened. Quiet's "=" can't reach it with any ink: black on #FF8000 is Lc 55.

const std = @import("std");
const zui = @import("zui");
const Color = zui.draw.Color;

pub const Look = enum { glow, quiet, dot };
pub const looks = @typeInfo(Look).@"enum".field_names.len;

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
    .muted = hex(0xb2b2b2),
    .faint = hex(0x222222),
    .key = .transparent,
    .key_ink = hex(0xf4f4f4),
    .fn_face = .transparent,
    .fn_ink = hex(0xb1b1b1),
    .op = .transparent,
    .op_ink = hex(0xff9732),
    .eq = hex(0xff8000),
    .eq_ink = hex(0x1a0d00),
    .sci = .transparent,
    .sci_ink = hex(0xb1b1b1),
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
    .muted = hex(0xb2b2b2),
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

/// The key faces are solid: the light goes behind them, never through a label.
pub const glow_dark: Palette = .{
    .bg = hex(0x181b1d),
    .ink = hex(0xf3f5f6),
    .muted = hex(0xb5bcc1),
    .faint = hex(0x2b3033),
    .key = hex(0x202427),
    .key_ink = hex(0xf3f5f6),
    .fn_face = hex(0x2c3135),
    .fn_ink = hex(0xdbdfe2),
    .op = hex(0x272b2e),
    .op_ink = hex(0xa9b6ff),
    .eq = hex(0xff8045),
    .eq_ink = hex(0x1f0a02),
    .sci = hex(0x202427),
    .sci_ink = hex(0xdbdfe2),
    .err = hex(0xff8888),
    .tape = hex(0x1d2123),
    .sheet = hex(0x202427),
    .accent = hex(0xff8045),
};

pub const glow_light: Palette = .{
    .bg = hex(0xf2f4f5),
    .ink = hex(0x1a1e20),
    .muted = hex(0x5b6369),
    .faint = hex(0xd9dde0),
    .key = hex(0xffffff),
    .key_ink = hex(0x1a1e20),
    .fn_face = hex(0xe6e9eb),
    .fn_ink = hex(0x353b3f),
    .op = hex(0xfbfcfd),
    .op_ink = hex(0x364ddc),
    .eq = hex(0xff6c2e),
    .eq_ink = hex(0x1f0a02),
    .sci = hex(0xffffff),
    .sci_ink = hex(0x353b3f),
    .err = hex(0xb82236),
    .tape = hex(0xe9eced),
    .sheet = hex(0xfbfcfd),
    .accent = hex(0xb93c0c),
};

pub fn palette(look: Look, dark: bool) *const Palette {
    return switch (look) {
        .quiet => if (dark) &quiet_dark else &quiet_light,
        .dot => if (dark) &dot_dark else &dot_light,
        .glow => if (dark) &glow_dark else &glow_light,
    };
}

/// A look `dark` of the way from its light colours to its dark ones, and Glow in the desktop's own colours
/// where it has some. Quiet's orange and Dot's red are theirs, whatever the desktop is.
pub fn at(look: Look, dark: f32, own: ?zui.draw.glow.Accent) Palette {
    var p = mixed(palette(look, false), palette(look, true), dark);
    if (look == .glow) if (own) |a| dress(&p, a);
    return p;
}

fn dress(p: *Palette, a: zui.draw.glow.Accent) void {
    p.eq = .hex(a.hot);
    p.eq_ink = .hex(a.hot_ink);
    p.op_ink = .hex(a.cool);
    p.accent = .hex(a.hot);
}

/// The looks mixed by their weights: for fading from one to another, also when a third is picked
/// on the way. At least one weight is more than 0.
pub fn blend(from: *const [looks]Palette, weights: [looks]f32) Palette {
    var out = from[0];
    var sum = weights[0];
    for (from[1..], weights[1..]) |*p, w| if (w > 0) {
        sum += w;
        out = mixed(&out, p, w / sum);
    };
    return out;
}

/// Every colour of two palettes mixed: `t` 0 is `a`, 1 is `b`. For fading from one look or mode
/// to the other.
pub fn mixed(a: *const Palette, b: *const Palette, t: f32) Palette {
    var out: Palette = undefined;
    inline for (@typeInfo(Palette).@"struct".field_names) |name| @field(out, name) = @field(a, name).mix(@field(b, name), t);
    return out;
}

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

/// APCA 0.0.98G-4g lightness contrast (Lc) of `text` on `bg`: positive for dark text on light,
/// negative for light on dark. The constants are apca-w3's.
fn apca(text: Color, bg: Color) f64 {
    const y = struct {
        fn of(c: Color) f64 {
            const parts = [3]f64{ c.r, c.g, c.b };
            const k = [3]f64{ 0.2126729, 0.7151522, 0.0721750 };
            var sum: f64 = 0;
            for (parts, k) |v, w| sum += w * std.math.pow(f64, v, 2.4);
            return if (sum > 0.022) sum else sum + std.math.pow(f64, 0.022 - sum, 1.414);
        }
    };
    const t = y.of(text);
    const b = y.of(bg);
    if (@abs(b - t) < 0.0005) return 0;
    if (b > t) {
        const s = (std.math.pow(f64, b, 0.56) - std.math.pow(f64, t, 0.57)) * 1.14;
        return if (s < 0.1) 0 else (s - 0.027) * 100;
    }
    const s = (std.math.pow(f64, b, 0.65) - std.math.pow(f64, t, 0.62)) * 1.14;
    return if (s > -0.1) 0 else (s + 0.027) * 100;
}

test "apca matches apca-w3's own figures" {
    // From apca-w3's README: #888 on #fff is Lc 63.06, #fff on #888 is Lc -68.54.
    try std.testing.expectApproxEqAbs(63.06, apca(.hex(0x888888), .hex(0xffffff)), 0.01);
    try std.testing.expectApproxEqAbs(-68.54, apca(.hex(0xffffff), .hex(0x888888)), 0.01);
}

test "the dark looks' grey text and labels reach APCA Lc 60" {
    for ([_]*const Palette{ &quiet_dark, &dot_dark, &glow_dark }) |p| {
        const pairs = [_][2]Color{
            .{ p.muted, p.bg },
            .{ p.muted, p.tape },
            .{ p.fn_ink, over(p.fn_face, p.bg) },
            .{ p.op_ink, over(p.op, p.bg) },
            .{ p.sci_ink, over(p.sci, p.bg) },
        };
        for (pairs) |pair| {
            const lc = @abs(apca(pair[0], pair[1]));
            if (lc < 60) {
                std.debug.print("{any} on {any}: Lc {d:.1}\n", .{ pair[0], pair[1], lc });
                return error.TestUnexpectedResult;
            }
        }
    }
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
    for ([_]*const Palette{ &quiet_dark, &quiet_light, &dot_dark, &dot_light, &glow_dark, &glow_light }) |p| {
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
            .{ p.accent, p.sheet },
            .{ p.eq_ink, p.eq },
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
