//! Every size of the writing view, as design/write.html works it out for a window `width` logical
//! pixels wide: its `clamp()`s on the viewport width and its `max-width` media queries at 960
//! and 800 px. CSS lengths in `em` are worked out against the font size they belong to, the way
//! the browser does. The sidebar is closed in F1, so its rules (and the 610 px query, which only
//! moves it) never apply.

const std = @import("std");

pub const Metrics = struct {
    /// The window's logical size.
    width: f32,
    height: f32,

    /// `--f`: the document's font size.
    doc: f32,
    /// `--small`: the controls' font size.
    small: f32,
    /// `--h`: the top bar's height.
    bar_h: f32,
    /// `--slot`: a tab's height, `--h` − 10.
    slot: f32,
    /// The status bar's height.
    footer_h: f32,
    /// `--inset`: the bars' side margin.
    inset: f32 = 6,

    /// The editor's row height (`line-height: 1.56`).
    line_h: f32,
    /// Space above the first line (`padding-block-start: .82em`).
    pad_top: f32,
    /// Space after the last line (`padding: ... 10em`), so the end can be scrolled up.
    pad_bottom: f32,
    /// Space right of the text, where lines wrap (`.CodeMirror-line` padding-right).
    pad_right: f32,

    /// Line numbers: their size (`.93em`), padding left and right, and least width (`1.6em`).
    num_size: f32,
    num_pad_left: f32,
    num_pad_right: f32,
    num_min: f32,

    /// The status bar's font size (`.94em` of `--small`) and the gap between its items.
    foot: f32,
    foot_gap: f32,

    /// A tab: padding each side, corner radius, the icon's size and the two gaps (`.65em`
    /// inside a button, `.7em` between the tab's two buttons).
    tab_pad: f32 = 10,
    tab_radius: f32 = 5,
    /// The mode badge's corner radius (`#mode` `border-radius: 4px`).
    badge_radius: f32 = 4,
    tab_icon: f32,
    tab_gap_in: f32,
    tab_gap: f32,

    /// The `:` line: padding above and below (`.4em`) and on the left (`1em`), its 1 px rule.
    cmd_pad_v: f32,
    cmd_pad_h: f32,

    pub fn forSize(width: f32, height: f32) Metrics {
        const vw = width / 100;
        const doc: f32 = if (width > 960) clamp(15, 1.21 * vw, 18) else if (width > 800) 14 else 13;
        const small: f32 = if (width > 960) clamp(13, vw, 15) else if (width > 800) 12 else 11.5;
        const bar_h = clamp(36, 3.3 * vw, 44);
        const num_size = 0.93 * doc;
        const pads: [2]f32 = if (width > 960) .{ 1.2, 1.5 } else if (width > 800) .{ 0.6, 1.05 } else .{ 0.45, 0.94 };
        const foot = 0.94 * small;
        const gap_em: f32 = if (width > 960) 1.4 else 1;
        return .{
            .width = width,
            .height = height,
            .doc = doc,
            .small = small,
            .bar_h = bar_h,
            .slot = bar_h - 10,
            .footer_h = clamp(30, 2.55 * vw, 36),
            .line_h = 1.56 * doc,
            .pad_top = 0.82 * doc,
            .pad_bottom = 10 * doc,
            .pad_right = (if (width > 960) @as(f32, 1) else 0.7) * doc,
            .num_size = num_size,
            .num_pad_left = pads[0] * num_size,
            .num_pad_right = pads[1] * num_size,
            .num_min = 1.6 * num_size,
            .foot = foot,
            .foot_gap = gap_em * foot,
            .tab_icon = 1.26 * small,
            .tab_gap_in = 0.65 * small,
            .tab_gap = 0.7 * small,
            .cmd_pad_v = 0.4 * doc,
            .cmd_pad_h = doc,
        };
    }

    /// The editor's area: under the top bar, over the status bar, the window's full width.
    pub fn editorTop(m: *const Metrics) f32 {
        return m.bar_h;
    }

    pub fn editorHeight(m: *const Metrics) f32 {
        return @max(m.height - m.bar_h - m.footer_h, 0);
    }

    pub fn footerTop(m: *const Metrics) f32 {
        return m.height - m.footer_h;
    }

    /// The gutter's width for numbers `digits_w` wide. CodeMirror measures it in whole pixels:
    /// the number's box is its least width rounded, plus one, plus the padding, and the gutter
    /// is that rounded (43 px at 920 wide, 63 at 1280 and 37 at 728, as measured).
    pub fn gutter(m: *const Metrics, digits_w: f32) Gutter {
        const inner = @round(@max(m.num_min, digits_w)) + 1;
        const box = inner + m.num_pad_left + m.num_pad_right;
        return .{ .width = @round(box), .numbers_right = box - m.num_pad_right };
    }

    /// The `:` line's height: its padding, one row and the rule above it.
    pub fn cmdHeight(m: *const Metrics) f32 {
        return 2 * m.cmd_pad_v + m.line_h + 1;
    }

    /// The mode badge: height (`1.75em`), side padding (`.76em`), icon (`1.26em`), gap (`.55em`).
    pub fn badgeH(m: *const Metrics) f32 {
        return 1.75 * m.foot;
    }
};

pub const Gutter = struct {
    /// Where the text starts.
    width: f32,
    /// Where the numbers end (they are right-aligned).
    numbers_right: f32,
};

fn clamp(lo: f32, v: f32, hi: f32) f32 {
    return @max(lo, @min(v, hi));
}

test "sizes match the reference measured at 1280, 920 and 728 wide" {
    // Measured in headless Chromium with a fresh profile (zui-stress/folio-app/ref).
    const wide: Metrics = .forSize(1280, 800);
    try std.testing.expectApproxEqAbs(@as(f32, 15.488), wide.doc, 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 42.24), wide.bar_h, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 32.64), wide.footer_h, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 24.16), wide.line_h, 0.01);
    try std.testing.expectEqual(@as(f32, 63), wide.gutter(0).width);

    const mid: Metrics = .forSize(920, 724);
    try std.testing.expectEqual(@as(f32, 14), mid.doc);
    try std.testing.expectEqual(@as(f32, 36), mid.bar_h);
    try std.testing.expectEqual(@as(f32, 30), mid.footer_h);
    try std.testing.expectEqual(@as(f32, 43), mid.gutter(0).width);
    try std.testing.expectApproxEqAbs(@as(f32, 11.28), mid.foot, 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 34.04), mid.cmdHeight(), 0.01);

    const narrow: Metrics = .forSize(728, 724);
    try std.testing.expectEqual(@as(f32, 13), narrow.doc);
    try std.testing.expectEqual(@as(f32, 37), narrow.gutter(0).width);
    try std.testing.expectApproxEqAbs(@as(f32, 20.28), narrow.line_h, 0.001);
}
