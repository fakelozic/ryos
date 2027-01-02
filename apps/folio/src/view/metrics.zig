//! Every size of the writing view. Letters, the top bar and the rows are the same in a window of any
//! size (2026-12-23: they used to follow the window's width, as design/write.html does, and grew and
//! shrank while it was resized). Only what has to fit changes: under 610 px the files lie over the
//! text, and margins get smaller. CSS lengths in `em` are worked out against the font size they
//! belong to, the way the browser does.

const std = @import("std");

/// What of the window is shown besides the text.
pub const Parts = struct {
    /// The files at the left. Under 610 px they lie over the text instead of beside it.
    side: bool = false,
    /// Focus mode: nothing but the text, in a column in the middle.
    focus: bool = false,
    numbers: bool = true,
    /// While the window goes past `narrow`: how much there is of the files beside the text and of the wider margins, from
    /// 0 to 1. Null when nothing is on its way.
    folding: ?f32 = null,
};

/// Exactly `a` at 0 and exactly `b` at 1.
fn blend(a: f32, b: f32, t: f32) f32 {
    return a * (1 - t) + b * t;
}

/// Up to here the window is so narrow that the files lie over the text.
pub const narrow = 610;
/// Between the bar's own buttons and the window's three.
pub const tools_gap = 8;
/// Up to here the theme's button is only its icon: the tabs need the room more than its name does.
pub const short_theme = 960;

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

    /// The document's letters and the controls'.
    const doc_size = 16;
    const small_size = 13;
    /// The top bar, the same height in every app: the window's buttons will go there.
    const bar_height = 36;
    const status_height = 30;

    pub fn forSize(width: f32, height: f32, parts: Parts) Metrics {
        const doc: f32 = doc_size;
        const small: f32 = small_size;
        const num_size = 0.93 * doc;
        const wide: f32 = parts.folding orelse if (width > narrow) 1 else 0;
        const pads: [2]f32 = .{ blend(0.45, 1.2, wide), blend(0.94, 1.5, wide) };
        const foot = 0.94 * small;
        const gap_em: f32 = if (width > 960) 1.4 else blend(0.7, 1, wide);
        const over = width <= narrow and parts.folding == null;
        const side_w: f32 = if (!parts.side or parts.focus) 0 else if (over) 208 else 240;
        const beside = if (over) 0 else @round(side_w * wide);
        const main_w = if (parts.focus) @min(width, 84 * doc * 0.6) else width - beside;
        // The reference gives focus mode the looser lines it had before they were made compact.
        const line: f32 = if (parts.focus) 1.69 else 1.56;
        return .{
            .width = width,
            .height = height,
            .parts = parts,
            .side_w = side_w,
            .main_x = if (parts.focus) @floor((width - main_w) / 2) else beside,
            .main_w = main_w,
            .doc = doc,
            .small = small,
            .bar_h = if (parts.focus) focus_top else bar_height,
            .slot = bar_height - 10,
            .footer_h = if (parts.focus) 0 else status_height,
            // Whole pixels, so that every row's letters sit alike.
            .line_h = @round(line * doc),
            .pad_top = @round(0.82 * doc),
            .pad_bottom = 10 * doc,
            .pad_right = blend(0.7, 1, wide) * doc,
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
        return m.side_w > 0 and m.width <= narrow and m.parts.folding == null;
    }
    /// The files stand beside the text and aren't all there: it lies over their right end.
    pub fn covered(m: *const Metrics) bool {
        return m.side_w > m.main_x and !m.overlay() and !m.parts.focus;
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

    /// The mode badge: as far from the bar's edges as a tab, with only its name in it.
    pub fn badgeH(m: *const Metrics) f32 {
        _ = m;
        return status_height - 10;
    }
};

pub const Gutter = struct {
    /// Where the text starts.
    width: f32,
    /// Where the numbers end (they are right-aligned).
    numbers_right: f32,
};

test "letters, bars and rows are the same in a window of any size" {
    const first: Metrics = .forSize(1280, 800, .{ .side = true });
    try std.testing.expectEqual(@as(f32, 36), first.bar_h);
    try std.testing.expectEqual(@as(f32, 16), first.doc);
    try std.testing.expectEqual(@as(f32, 25), first.line_h);
    var width: f32 = narrow + 1;
    while (width < 4000) : (width += 7) {
        const m: Metrics = .forSize(width, 300 + width / 3, .{ .side = true });
        inline for (.{ "doc", "small", "bar_h", "slot", "footer_h", "line_h", "side_w", "pad_top", "num_size", "foot", "tab_icon" }) |name| {
            try std.testing.expectEqual(@field(first, name), @field(m, name));
        }
        try std.testing.expectEqual(first.gutter(20).width, m.gutter(20).width);
    }
    const thin: Metrics = .forSize(400, 300, .{});
    try std.testing.expectEqual(first.bar_h, thin.bar_h);
    try std.testing.expectEqual(first.doc, thin.doc);
}

test "the parts of the window, as the reference measures them" {
    const expectEqual = std.testing.expectEqual;
    const wide: Metrics = .forSize(1280, 800, .{ .side = true });
    try expectEqual(@as(f32, 240), wide.side_w);
    try expectEqual(wide.side_w, wide.main_x);
    try expectEqual(1280 - wide.side_w, wide.main_w);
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
    try std.testing.expectApproxEqAbs(@as(f32, 84 * 16 * 0.6), focus.main_w, 0.01);
    try expectEqual(@as(f32, 0), focus.gutter(20).width);
    try expectEqual(@as(f32, 16), Metrics.forSize(500, 700, .{ .numbers = false }).gutter(20).width);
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
}
