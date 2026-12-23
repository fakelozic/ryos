//! Every size of the writing view, as design/write.html works it out for a window `width` logical
//! pixels wide: its `clamp()`s on the viewport width and its `max-width` media queries at 960
//! 800 and 610 px. CSS lengths in `em` are worked out against the font size they belong to, the way
//! the browser does.

const std = @import("std");

/// What of the window is shown besides the text.
pub const Parts = struct {
    /// The files at the left. Under 610 px they lie over the text instead of beside it.
    side: bool = false,
    /// Focus mode: nothing but the text, in a column in the middle.
    focus: bool = false,
    numbers: bool = true,
};

/// Up to here the window is so narrow that the files lie over the text.
pub const narrow = 610;

pub const Metrics = struct {
    /// The window's logical size.
    width: f32,
    height: f32,
    parts: Parts,

    /// The files' width; 0 when they aren't shown.
    side_w: f32,
    /// Where the text's part of the window (`main`) starts, and its width.
    main_x: f32,
    main_w: f32,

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
    /// Space left of the text when there are no line numbers.
    pad_left: f32,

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

    /// The sizes the reference's boxes stack by (the bar, a line, the editor's top padding) are
    /// in Blink's layout units, so rows land where Chromium puts them (review A15).
    pub fn forSize(width: f32, height: f32, parts: Parts) Metrics {
        const vw = width / 100;
        const doc: f32 = if (width > 960) clamp(15, 1.21 * vw, 18) else if (width > 800) 14 else 13;
        const small: f32 = if (width > 960) clamp(13, vw, 15) else if (width > 800) 12 else 11.5;
        const bar_h = clamp(36, 3.3 * vw, 44);
        const num_size = 0.93 * doc;
        const pads: [2]f32 = if (width > 960) .{ 1.2, 1.5 } else if (width > 800) .{ 0.6, 1.05 } else .{ 0.45, 0.94 };
        const foot = 0.94 * small;
        const gap_em: f32 = if (width > 960) 1.4 else if (width > narrow) 1 else 0.7;
        const over = width <= narrow;
        const side_w: f32 = if (!parts.side or parts.focus) 0 else if (over) 208 else if (width <= 800) 180 else if (width <= 960) 198 else clamp(227, 19 * vw, 300);
        const beside = if (over) 0 else side_w;
        const main_w = if (parts.focus) @min(width, 84 * doc * 0.6) else width - beside;
        // The reference gives focus mode the looser lines it had before they were made compact.
        const line: f32 = if (!parts.focus) 1.56 else if (width > 800) 1.69 else 1.73;
        return .{
            .width = width,
            .height = height,
            .parts = parts,
            .side_w = side_w,
            .main_x = if (parts.focus) @floor((width - main_w) / 2) else beside,
            .main_w = main_w,
            .doc = doc,
            .small = small,
            .bar_h = if (parts.focus) focus_top else layoutUnit(bar_h),
            .slot = bar_h - 10,
            .footer_h = if (parts.focus) 0 else clamp(30, 2.55 * vw, 36),
            .line_h = lineHeight(doc, line),
            .pad_top = layoutUnit(0.82 * doc),
            .pad_bottom = 10 * doc,
            .pad_right = (if (width > 960) @as(f32, 1) else 0.7) * doc,
            .num_size = num_size,
            .num_pad_left = pads[0] * num_size,
            .num_pad_right = pads[1] * num_size,
            .num_min = 1.6 * num_size,
            // The reference puts the text right at the edge then. That is only right in a column.
            .pad_left = if (parts.focus and main_w < width) 0 else doc,
            .foot = foot,
            .foot_gap = gap_em * foot,
            .tab_icon = 1.26 * small,
            .tab_gap_in = 0.65 * small,
            .tab_gap = 0.7 * small,
            .cmd_pad_v = 0.4 * doc,
            .cmd_pad_h = doc,
        };
    }

    /// Above the text in focus mode.
    const focus_top = 28;

    /// The files lie over the text.
    pub fn overlay(m: *const Metrics) bool {
        return m.side_w > 0 and m.width <= narrow;
    }

    /// The editor's area: under the top bar, over the status bar.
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
        if (m.parts.focus or !m.parts.numbers) return .{ .width = m.pad_left, .numbers_right = 0 };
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
    const wide: Metrics = .forSize(1280, 800, .{});
    try std.testing.expectApproxEqAbs(@as(f32, 15.488), wide.doc, 0.001);
    // 42.23 in the reference: 3.3vw in layout units.
    try std.testing.expectEqual(@as(f32, 42.234375), wide.bar_h);
    try std.testing.expectApproxEqAbs(@as(f32, 32.64), wide.footer_h, 0.01);
    // The reference's line rects: 24.14 tall, stepping by 1545/64 (review A15).
    try std.testing.expectEqual(@as(f32, 1545.0 / 64.0), wide.line_h);
    try std.testing.expectEqual(@as(f32, 63), wide.gutter(0).width);

    const mid: Metrics = .forSize(920, 724, .{});
    try std.testing.expectEqual(@as(f32, 14), mid.doc);
    try std.testing.expectEqual(@as(f32, 36), mid.bar_h);
    try std.testing.expectEqual(@as(f32, 30), mid.footer_h);
    try std.testing.expectEqual(@as(f32, 43), mid.gutter(0).width);
    try std.testing.expectApproxEqAbs(@as(f32, 11.28), mid.foot, 0.001);
    // 34.02 in the reference (its line in layout units, review A15).
    try std.testing.expectApproxEqAbs(@as(f32, 34.02), mid.cmdHeight(), 0.01);

    const small: Metrics = .forSize(728, 724, .{});
    try std.testing.expectEqual(@as(f32, 13), small.doc);
    try std.testing.expectEqual(@as(f32, 37), small.gutter(0).width);
    // 20.27 tall in the reference: 1297/64.
    try std.testing.expectEqual(@as(f32, 1297.0 / 64.0), small.line_h);
}

test "the parts of the window, as the reference measures them" {
    const expectEqual = std.testing.expectEqual;
    const wide: Metrics = .forSize(1280, 800, .{ .side = true });
    try std.testing.expectApproxEqAbs(@as(f32, 243.2), wide.side_w, 0.01);
    try expectEqual(wide.side_w, wide.main_x);
    try expectEqual(1280 - wide.side_w, wide.main_w);
    try expectEqual(@as(f32, 198), Metrics.forSize(920, 724, .{ .side = true }).side_w);
    try expectEqual(@as(f32, 180), Metrics.forSize(728, 724, .{ .side = true }).side_w);
    // Over the text, which keeps its place.
    const thin: Metrics = .forSize(500, 700, .{ .side = true });
    try std.testing.expect(thin.overlay());
    try expectEqual(@as(f32, 208), thin.side_w);
    try expectEqual(@as(f32, 500), thin.main_w);
    try expectEqual(@as(f32, 0), thin.main_x);
    // Focus mode hides the files and the bars, whatever is on.
    const focus: Metrics = .forSize(1280, 800, .{ .side = true, .focus = true });
    try expectEqual(@as(f32, 0), focus.side_w);
    try expectEqual(@as(f32, 0), focus.footer_h);
    try std.testing.expectApproxEqAbs(@as(f32, 84 * 15.488 * 0.6), focus.main_w, 0.01);
    try expectEqual(@as(f32, 0), focus.gutter(20).width);
    try expectEqual(@as(f32, 13), Metrics.forSize(500, 700, .{ .numbers = false }).gutter(20).width);
}

/// A CSS length as Blink lays it out: in layout units of 1/64 px, cut toward zero
/// (`LayoutUnit(float)`). The reference's line boxes step by 1397/64 px for 21.84 px, which its
/// rects show: 47.47, 69.30, 91.13, 112.95.
pub fn layoutUnit(px: f32) f32 {
    return @trunc(px * 64) / 64;
}

/// A unitless CSS `line-height` (`number`) at font size `size`, as Blink resolves it: a
/// percentage of the font size cut to layout units, the result cut again. The reference steps
/// its lines by 1545/64 px at 1280 wide (15.488 px text: 15.484 × 1.56 = 24.156), not by 1546/64.
pub fn lineHeight(size: f32, number: f32) f32 {
    return layoutUnit(number * layoutUnit(size));
}

test "lengths in Blink's layout units, as the reference's rects show them (review A15)" {
    // 21.84 px lines step by 1397/64: 47.47, 69.30, 91.13, 112.95 in the 920 reference.
    try std.testing.expectEqual(@as(f32, 1397.0 / 64.0), lineHeight(14, 1.56));
    // A percentage of the font size cut first: 15.488 px text is 15.484 for its line height.
    try std.testing.expectEqual(@as(f32, 1545.0 / 64.0), lineHeight(15.488, 1.56));
    // The tab's 12 px name in a button (line-height 1.3): 15.59 tall in the reference.
    try std.testing.expectEqual(@as(f32, 998.0 / 64.0), lineHeight(12, 1.3));
    try std.testing.expectEqual(@as(f32, 42.234375), layoutUnit(42.24));
    try std.testing.expectEqual(@as(f32, 36), layoutUnit(36));
    // At 920 the editor's text starts at 47.47 (36 + 0.82 em).
    const mid = Metrics.forSize(920, 724, .{});
    try std.testing.expectEqual(@as(f32, 3038.0 / 64.0), mid.editorTop() + mid.pad_top);
}
